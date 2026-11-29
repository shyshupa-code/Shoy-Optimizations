using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Diagnostics;
using System.Linq;
using System.Threading.Tasks;
using System.Windows.Data;
using System.Windows.Input;
using System.Windows.Threading;
using Shoy.Core.Services;
using Shoy.Views;

namespace Shoy.ViewModels
{
    public sealed class ProcessItem : ViewModelBase
    {
        private double _cpu, _mem, _io;
        private int _threads, _handles;
        private ProtectionLevel _protection;

        public int Pid { get; private set; }
        public string Name { get; private set; }
        public string Path { get; private set; }
        public string ProtectionReason { get; private set; }

        public double Cpu { get { return _cpu; } private set { Set(ref _cpu, value); } }
        public double MemoryMb { get { return _mem; } private set { Set(ref _mem, value); } }
        public double IoMbPerSec { get { return _io; } private set { Set(ref _io, value); } }
        public int Threads { get { return _threads; } private set { Set(ref _threads, value); } }
        public int Handles { get { return _handles; } private set { Set(ref _handles, value); } }
        public ProtectionLevel Protection { get { return _protection; } private set { Set(ref _protection, value); } }
        public bool IsProtected { get { return _protection == ProtectionLevel.Critical; } }
        public string ProtectionBadge { get { return _protection == ProtectionLevel.Critical ? "Geschützt" : (_protection == ProtectionLevel.Caution ? "Vorsicht" : ""); } }

        public ProcessItem(ProcessSample s) { Pid = s.Pid; Name = s.Name; Update(s); }

        public void Update(ProcessSample s)
        {
            Path = s.Path; ProtectionReason = s.ProtectionReason;
            Cpu = Math.Round(s.Cpu, 1);
            MemoryMb = Math.Round(s.WorkingSet / 1048576.0, 1);
            IoMbPerSec = Math.Round((s.IoReadBps + s.IoWriteBps) / 1048576.0, 2);
            Threads = s.Threads; Handles = s.Handles;
            if (Protection != s.Protection) { Protection = s.Protection; Raise("IsProtected"); Raise("ProtectionBadge"); }
        }
    }

    public sealed class TaskManagerViewModel : PageViewModel
    {
        private readonly ProcessService _procService = new ProcessService();
        private readonly Dictionary<int, ProcessItem> _map = new Dictionary<int, ProcessItem>();
        private readonly DispatcherTimer _timer;
        private bool _showProcesses = true;
        private bool _sampling;
        private bool _active;
        private string _search = "";
        private ProcessItem _selected;
        private string _summary = "";
        private string _statusMessage = "";
        private ProcessDetails _details;

        // Leistung
        private double _cpu, _ram, _gpu, _disk;
        private string _cpuText = "–", _ramText = "–", _gpuText = "n. v.", _diskText = "n. v.", _netText = "–", _cpuInfo = "", _ramInfo = "", _commitText = "", _uptime = "";
        private double[] _cpuH = new double[MonitorHub.HistoryLength], _ramH = new double[MonitorHub.HistoryLength], _gpuH = new double[MonitorHub.HistoryLength],
            _diskH = new double[MonitorHub.HistoryLength], _downH = new double[MonitorHub.HistoryLength], _upH = new double[MonitorHub.HistoryLength];

        public ObservableCollection<ProcessItem> Processes { get; private set; }
        public ICollectionView View { get; private set; }

        public bool ShowProcesses { get { return _showProcesses; } set { if (Set(ref _showProcesses, value)) { Raise("ShowPerformance"); if (value && _active) StartProcessSampling(); } } }
        public bool ShowPerformance { get { return !_showProcesses; } set { ShowProcesses = !value; } }
        public string Search { get { return _search; } set { if (Set(ref _search, value)) View.Refresh(); } }
        public string Summary { get { return _summary; } private set { Set(ref _summary, value); } }
        public string StatusMessage { get { return _statusMessage; } private set { Set(ref _statusMessage, value); } }

        public ProcessItem Selected
        {
            get { return _selected; }
            set { if (Set(ref _selected, value)) { Raise("HasSelection"); Raise("CanEnd"); LoadDetails(); } }
        }
        public bool HasSelection { get { return _selected != null; } }
        public bool CanEnd { get { return _selected != null && !_selected.IsProtected; } }
        public ProcessDetails Details { get { return _details; } private set { Set(ref _details, value); } }

        public double Cpu { get { return _cpu; } private set { Set(ref _cpu, value); } }
        public double Ram { get { return _ram; } private set { Set(ref _ram, value); } }
        public double Gpu { get { return _gpu; } private set { Set(ref _gpu, value); } }
        public double Disk { get { return _disk; } private set { Set(ref _disk, value); } }
        public string CpuText { get { return _cpuText; } private set { Set(ref _cpuText, value); } }
        public string RamText { get { return _ramText; } private set { Set(ref _ramText, value); } }
        public string GpuText { get { return _gpuText; } private set { Set(ref _gpuText, value); } }
        public string DiskText { get { return _diskText; } private set { Set(ref _diskText, value); } }
        public string NetText { get { return _netText; } private set { Set(ref _netText, value); } }
        public string CpuInfo { get { return _cpuInfo; } private set { Set(ref _cpuInfo, value); } }
        public string RamInfo { get { return _ramInfo; } private set { Set(ref _ramInfo, value); } }
        public string CommitText { get { return _commitText; } private set { Set(ref _commitText, value); } }
        public string UptimeText { get { return _uptime; } private set { Set(ref _uptime, value); } }
        public double[] CpuHistory { get { return _cpuH; } private set { Set(ref _cpuH, value); } }
        public double[] RamHistory { get { return _ramH; } private set { Set(ref _ramH, value); } }
        public double[] GpuHistory { get { return _gpuH; } private set { Set(ref _gpuH, value); } }
        public double[] DiskHistory { get { return _diskH; } private set { Set(ref _diskH, value); } }
        public double[] DownHistory { get { return _downH; } private set { Set(ref _downH, value); } }
        public double[] UpHistory { get { return _upH; } private set { Set(ref _upH, value); } }

        public ICommand EndProcessCommand { get; private set; }
        public ICommand EndTreeCommand { get; private set; }
        public ICommand OpenLocationCommand { get; private set; }
        public ICommand PriorityCommand { get; private set; }
        public ICommand RefreshCommand { get; private set; }

        public TaskManagerViewModel()
        {
            Processes = new ObservableCollection<ProcessItem>();
            View = CollectionViewSource.GetDefaultView(Processes);
            View.Filter = o =>
            {
                ProcessItem p = o as ProcessItem;
                if (p == null) return false;
                if (_search.Length == 0) return true;
                string s = _search.Trim();
                return p.Name.IndexOf(s, StringComparison.CurrentCultureIgnoreCase) >= 0 ||
                       p.Pid.ToString().Contains(s) ||
                       (p.Path != null && p.Path.IndexOf(s, StringComparison.CurrentCultureIgnoreCase) >= 0);
            };
            View.SortDescriptions.Add(new SortDescription("Cpu", ListSortDirection.Descending));
            View.SortDescriptions.Add(new SortDescription("MemoryMb", ListSortDirection.Descending));

            _timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(1500) };
            _timer.Tick += (s, e) => { var ignore = SampleProcessesAsync(); };

            EndProcessCommand = new AsyncCommand(o => EndAsync(false), o => CanEnd);
            EndTreeCommand = new AsyncCommand(o => EndAsync(true), o => CanEnd);
            OpenLocationCommand = new RelayCommand(o => OpenLocation(), o => _selected != null && !string.IsNullOrEmpty(_selected.Path));
            PriorityCommand = new RelayCommand(o => SetPriority(Convert.ToString(o)), o => _selected != null && _selected.Protection != ProtectionLevel.Critical);
            RefreshCommand = new AsyncCommand(o => SampleProcessesAsync());
        }

        public override void OnActivated()
        {
            _active = true;
            AppServices.Monitor.Updated += OnMonitor;
            SystemSnapshot last = AppServices.Monitor.Last;
            if (last != null) ApplyPerf(last);
            StartProcessSampling();
        }

        public override void OnDeactivated()
        {
            _active = false;
            AppServices.Monitor.Updated -= OnMonitor;
            _timer.Stop();
        }

        private void StartProcessSampling()
        {
            if (!_timer.IsEnabled) _timer.Start();
            var ignore = SampleProcessesAsync();
        }

        private void OnMonitor(SystemSnapshot s) { OnUi(() => { if (_active) ApplyPerf(s); }); }

        private static string Rate(double b) { return b >= 1048576 ? (b / 1048576.0).ToString("0.0") + " MB/s" : (b / 1024.0).ToString("0") + " KB/s"; }

        private void ApplyPerf(SystemSnapshot s)
        {
            Cpu = s.CpuPercent; CpuText = s.CpuPercent.ToString("0") + " %";
            Ram = s.RamPercent; RamText = s.RamUsedGb.ToString("0.0") + " / " + s.RamTotalGb.ToString("0.0") + " GB";
            Gpu = s.GpuPercent ?? 0; GpuText = s.GpuPercent.HasValue ? s.GpuPercent.Value.ToString("0") + " %" : "nicht verfügbar";
            Disk = s.DiskActivityPercent ?? 0; DiskText = s.DiskActivityPercent.HasValue ? s.DiskActivityPercent.Value.ToString("0") + " %" : "nicht verfügbar";
            NetText = "↓ " + Rate(s.NetDownBytesPerSec) + "   ↑ " + Rate(s.NetUpBytesPerSec);
            StaticSystemInfo info = AppServices.Summary;
            CpuInfo = (info != null && info.CpuName != "–" ? info.CpuName + "\n" : "") + s.ProcessCount + " Prozesse · " + s.ThreadCount.ToString("N0") + " Threads · " + s.HandleCount.ToString("N0") + " Handles";
            RamInfo = s.RamAvailGb.ToString("0.0") + " GB verfügbar";
            CommitText = "Zugesagt: " + s.CommitUsedGb.ToString("0.0") + " / " + s.CommitLimitGb.ToString("0.0") + " GB";
            TimeSpan up = s.Uptime;
            UptimeText = "Laufzeit: " + (up.Days > 0 ? up.Days + " Tg. " : "") + up.Hours + " Std. " + up.Minutes + " Min.";
            MonitorHub m = AppServices.Monitor;
            CpuHistory = m.CpuHistory; RamHistory = m.RamHistory; GpuHistory = m.GpuHistory;
            DiskHistory = m.DiskHistory; DownHistory = m.DownHistory; UpHistory = m.UpHistory;
        }

        // ---------------------------------------------------------------- Prozessliste
        private async Task SampleProcessesAsync()
        {
            if (_sampling || !_showProcesses) return;
            _sampling = true;
            try
            {
                List<ProcessSample> samples = await Task.Run(() => _procService.Sample());
                ApplySamples(samples);
            }
            finally { _sampling = false; }
        }

        private void ApplySamples(List<ProcessSample> samples)
        {
            HashSet<int> alive = new HashSet<int>();
            int selectedPid = _selected != null ? _selected.Pid : -1;
            foreach (ProcessSample s in samples)
            {
                alive.Add(s.Pid);
                ProcessItem item;
                if (_map.TryGetValue(s.Pid, out item)) item.Update(s);
                else { item = new ProcessItem(s); _map[s.Pid] = item; Processes.Add(item); }
            }
            foreach (int dead in _map.Keys.Where(k => !alive.Contains(k)).ToList())
            {
                Processes.Remove(_map[dead]);
                _map.Remove(dead);
            }
            View.Refresh();
            double cpu = samples.Where(x => x.Pid != 0).Sum(x => x.Cpu);
            double mem = samples.Sum(x => x.WorkingSet) / 1073741824.0;
            Summary = samples.Count + " Prozesse  ·  CPU " + Math.Min(100, cpu).ToString("0") + " %  ·  Arbeitsspeicher der Prozesse " + mem.ToString("0.0") + " GB";
            if (selectedPid >= 0 && !alive.Contains(selectedPid)) Selected = null;
        }

        private void LoadDetails()
        {
            if (_selected == null) { Details = null; return; }
            int pid = _selected.Pid;
            Task.Run(() => ProcessService.GetDetails(pid)).ContinueWith(t =>
            {
                if (t.Status == TaskStatus.RanToCompletion) OnUi(() => { if (_selected != null && _selected.Pid == pid) Details = t.Result; });
            });
        }

        // ---------------------------------------------------------------- Aktionen
        private async Task EndAsync(bool tree)
        {
            ProcessItem p = _selected;
            if (p == null) return;
            if (p.Protection == ProtectionLevel.Critical)
            {
                Dialogs.Info("Prozess geschützt", p.Name + " kann nicht beendet werden.\n" + p.ProtectionReason);
                return;
            }
            string warning = p.Protection == ProtectionLevel.Caution ? p.ProtectionReason : null;
            List<string> details = new List<string> { "Prozess: " + p.Name + " (PID " + p.Pid + ")", "Nicht gespeicherte Daten dieses Programms gehen verloren." };
            if (tree) details.Add("Alle von diesem Prozess gestarteten Unterprozesse werden ebenfalls beendet.");
            bool ok = Dialogs.Confirm(tree ? "Prozessbaum beenden?" : "Prozess beenden?", "Soll „" + p.Name + "“ sofort beendet werden?", details, "Beenden", true, warning);
            if (!ok) return;
            string msg = "";
            int pid = p.Pid;
            bool done = await Task.Run(() => ProcessService.Kill(pid, tree, out msg));
            AppServices.ShowToast(msg, !done);
            await SampleProcessesAsync();
        }

        private void OpenLocation()
        {
            if (_selected == null || string.IsNullOrEmpty(_selected.Path)) return;
            try { Process.Start(new ProcessStartInfo("explorer.exe", "/select,\"" + _selected.Path + "\"") { UseShellExecute = true }); }
            catch (Exception ex) { AppServices.ShowToast("Konnte den Ordner nicht öffnen: " + ex.Message, true); }
        }

        private void SetPriority(string level)
        {
            if (_selected == null) return;
            ProcessPriorityClass cls = level == "low" ? ProcessPriorityClass.BelowNormal : (level == "high" ? ProcessPriorityClass.High : ProcessPriorityClass.Normal);
            string msg;
            bool ok = ProcessService.SetPriority(_selected.Pid, cls, out msg);
            AppServices.ShowToast(msg, !ok);
            LoadDetails();
        }
    }
}
