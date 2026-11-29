using System;
using System.Linq;
using System.Threading;
using Shoy.Core.Infrastructure;

namespace Shoy.Core.Services
{
    /// <summary>
    /// Zentrale Messschleife: tastet das System regelmäßig ab (CPU, RAM, GPU, Datenträger, Netzwerk), hält die Verlaufsdaten
    /// für die Diagramme und erledigt optionale Hintergrundaufgaben (automatisches Leeren der Standby-Liste).
    /// </summary>
    public sealed class MonitorHub : IDisposable
    {
        public const int HistoryLength = 90;

        private readonly SystemMonitor _monitor = new SystemMonitor();
        private readonly object _gate = new object();
        private Timer _timer;
        private int _busy;
        private int _tick;
        private DateTime _lastPurge = DateTime.MinValue;
        private readonly double[] _cpu = new double[HistoryLength];
        private readonly double[] _ram = new double[HistoryLength];
        private readonly double[] _gpu = new double[HistoryLength];
        private readonly double[] _disk = new double[HistoryLength];
        private readonly double[] _down = new double[HistoryLength];
        private readonly double[] _up = new double[HistoryLength];
        private SystemSnapshot _last;

        public event Action<SystemSnapshot> Updated;

        public SystemSnapshot Last { get { lock (_gate) { return _last; } } }

        public void Start(int intervalMs)
        {
            Stop();
            _monitor.Sample(false);   // erste Messung als Referenz für Differenzen
            _timer = new Timer(OnTick, null, intervalMs, intervalMs);
        }

        public void Stop()
        {
            if (_timer != null) { _timer.Dispose(); _timer = null; }
        }

        public void Dispose() { Stop(); }

        public double[] CpuHistory { get { lock (_gate) { return (double[])_cpu.Clone(); } } }
        public double[] RamHistory { get { lock (_gate) { return (double[])_ram.Clone(); } } }
        public double[] GpuHistory { get { lock (_gate) { return (double[])_gpu.Clone(); } } }
        public double[] DiskHistory { get { lock (_gate) { return (double[])_disk.Clone(); } } }
        public double[] DownHistory { get { lock (_gate) { return (double[])_down.Clone(); } } }
        public double[] UpHistory { get { lock (_gate) { return (double[])_up.Clone(); } } }

        private static void Push(double[] arr, double v)
        {
            Array.Copy(arr, 1, arr, 0, arr.Length - 1);
            arr[arr.Length - 1] = v;
        }

        private void OnTick(object state)
        {
            if (Interlocked.Exchange(ref _busy, 1) == 1) return;
            try
            {
                _tick++;
                bool drives = _tick % 5 == 1;
                SystemSnapshot s = _monitor.Sample(drives);
                if (_tick % 2 == 0) _monitor.RefreshSlowCounters();
                lock (_gate)
                {
                    if (!drives && _last != null) s.Drives = _last.Drives;
                    Push(_cpu, s.CpuPercent); Push(_ram, s.RamPercent);
                    Push(_gpu, s.GpuPercent ?? 0); Push(_disk, s.DiskActivityPercent ?? 0);
                    Push(_down, s.NetDownBytesPerSec); Push(_up, s.NetUpBytesPerSec);
                    _last = s;
                }
                CheckStandbyPurge(s);
                Action<SystemSnapshot> h = Updated;
                if (h != null) h(s);
            }
            catch (Exception ex) { Log.Error("Messschleife", ex); }
            finally { Interlocked.Exchange(ref _busy, 0); }
        }

        private void CheckStandbyPurge(SystemSnapshot s)
        {
            AppSettings cfg = SettingsService.Current;
            if (!cfg.AutoPurgeStandby) return;
            if (s.RamAvailGb * 1024.0 >= cfg.StandbyThresholdMb) return;
            if ((DateTime.Now - _lastPurge).TotalSeconds < 60) return;
            _lastPurge = DateTime.Now;
            ToolResult r = ToolsService.PurgeStandbyList();
            Log.Info("Automatisches Leeren der Standby-Liste (frei < " + cfg.StandbyThresholdMb + " MB): " + r.Message);
        }
    }
}
