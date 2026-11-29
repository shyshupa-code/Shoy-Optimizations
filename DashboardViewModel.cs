using System;
using System.Collections.ObjectModel;
using System.Linq;
using System.Threading.Tasks;
using System.Windows.Input;
using Shoy.Core.Services;
using Shoy.Core.Tweaks;

namespace Shoy.ViewModels
{
    public sealed class DriveItem
    {
        public string Name { get; set; }
        public string Label { get; set; }
        public double UsedPercent { get; set; }
        public string Text { get; set; }
    }

    public sealed class DashboardViewModel : PageViewModel
    {
        private double _cpu, _ram, _gpu, _disk;
        private string _cpuText = "–", _ramText = "–", _ramAvail = "–", _gpuText = "–", _diskText = "–";
        private string _cpuModel = "wird gelesen …", _gpuModel = "wird gelesen …", _os = "wird gelesen …", _uptime = "–", _procs = "–", _threads = "–", _net = "–", _computer = Environment.MachineName;
        private bool _gpuAvailable;
        private double[] _cpuHistory = new double[MonitorHub.HistoryLength];
        private double[] _ramHistory = new double[MonitorHub.HistoryLength];
        private bool _active;

        public ObservableCollection<DriveItem> Drives { get; private set; }

        public double Cpu { get { return _cpu; } private set { Set(ref _cpu, value); } }
        public double Ram { get { return _ram; } private set { Set(ref _ram, value); } }
        public double Gpu { get { return _gpu; } private set { Set(ref _gpu, value); } }
        public double Disk { get { return _disk; } private set { Set(ref _disk, value); } }
        public string CpuText { get { return _cpuText; } private set { Set(ref _cpuText, value); } }
        public string RamText { get { return _ramText; } private set { Set(ref _ramText, value); } }
        public string RamAvail { get { return _ramAvail; } private set { Set(ref _ramAvail, value); } }
        public string GpuText { get { return _gpuText; } private set { Set(ref _gpuText, value); } }
        public string DiskText { get { return _diskText; } private set { Set(ref _diskText, value); } }
        public string CpuModel { get { return _cpuModel; } private set { Set(ref _cpuModel, value); } }
        public string GpuModel { get { return _gpuModel; } private set { Set(ref _gpuModel, value); } }
        public string Os { get { return _os; } private set { Set(ref _os, value); } }
        public string Uptime { get { return _uptime; } private set { Set(ref _uptime, value); } }
        public string Procs { get { return _procs; } private set { Set(ref _procs, value); } }
        public string Threads { get { return _threads; } private set { Set(ref _threads, value); } }
        public string Net { get { return _net; } private set { Set(ref _net, value); } }
        public string Computer { get { return _computer; } private set { Set(ref _computer, value); } }
        public bool GpuAvailable { get { return _gpuAvailable; } private set { Set(ref _gpuAvailable, value); } }
        public double[] CpuHistory { get { return _cpuHistory; } private set { Set(ref _cpuHistory, value); } }
        public double[] RamHistory { get { return _ramHistory; } private set { Set(ref _ramHistory, value); } }

        public ICommand RestorePointCommand { get; private set; }
        public ICommand CleanTempCommand { get; private set; }
        public ICommand OpenTaskManagerCommand { get; private set; }
        public ICommand OpenToolsCommand { get; private set; }

        public DashboardViewModel()
        {
            Drives = new ObservableCollection<DriveItem>();
            RestorePointCommand = new AsyncCommand(o => RunTweak("restore", "Wiederherstellungspunkt"));
            CleanTempCommand = new AsyncCommand(o => RunTweak("temp", "Temporäre Dateien"));
            OpenTaskManagerCommand = new RelayCommand(o => AppServices.Navigate("taskmanager"));
            OpenToolsCommand = new RelayCommand(o => AppServices.Navigate("tools"));
            AppServices.SummaryLoaded += () => OnUi(ApplySummary);
            ApplySummary();
        }

        private void ApplySummary()
        {
            StaticSystemInfo s = AppServices.Summary;
            if (s == null || s.CpuName == "–") return;
            CpuModel = s.CpuName + (s.Cores > 0 ? "  ·  " + s.Cores + " Kerne / " + s.LogicalProcessors + " Threads" : "");
            GpuModel = s.GpuName;
            Os = s.OsName + "  ·  " + s.OsVersion;
            Computer = s.ComputerName;
        }

        private static async Task RunTweak(string id, string label)
        {
            Tweak t = TweakCatalog.ById(id);
            TweakResult r = await Task.Run(() => AppServices.Engine.Apply(t));
            AppServices.ShowToast(label + ": " + r.Summary, !r.Success);
        }

        public override void OnActivated()
        {
            _active = true;
            AppServices.Monitor.Updated += OnUpdated;
            SystemSnapshot last = AppServices.Monitor.Last;
            if (last != null) Apply(last);
        }

        public override void OnDeactivated()
        {
            _active = false;
            AppServices.Monitor.Updated -= OnUpdated;
        }

        private void OnUpdated(SystemSnapshot s) { OnUi(() => { if (_active) Apply(s); }); }

        private static string Rate(double bytesPerSec)
        {
            if (bytesPerSec >= 1048576) return (bytesPerSec / 1048576.0).ToString("0.0") + " MB/s";
            return (bytesPerSec / 1024.0).ToString("0") + " KB/s";
        }

        private void Apply(SystemSnapshot s)
        {
            Cpu = s.CpuPercent; CpuText = s.CpuPercent.ToString("0") + " %";
            Ram = s.RamPercent; RamText = s.RamUsedGb.ToString("0.0") + " / " + s.RamTotalGb.ToString("0.0") + " GB";
            RamAvail = s.RamAvailGb.ToString("0.0") + " GB verfügbar";
            GpuAvailable = s.GpuPercent.HasValue;
            Gpu = s.GpuPercent ?? 0; GpuText = s.GpuPercent.HasValue ? s.GpuPercent.Value.ToString("0") + " %" : "n. v.";
            Disk = s.DiskActivityPercent ?? 0; DiskText = s.DiskActivityPercent.HasValue ? s.DiskActivityPercent.Value.ToString("0") + " %" : "n. v.";
            TimeSpan up = s.Uptime;
            Uptime = (up.Days > 0 ? up.Days + " Tg. " : "") + up.Hours + " Std. " + up.Minutes + " Min.";
            Procs = s.ProcessCount.ToString();
            Threads = s.ThreadCount.ToString("N0") + " Threads · " + s.HandleCount.ToString("N0") + " Handles";
            Net = "↓ " + Rate(s.NetDownBytesPerSec) + "   ↑ " + Rate(s.NetUpBytesPerSec);
            CpuHistory = AppServices.Monitor.CpuHistory;
            RamHistory = AppServices.Monitor.RamHistory;

            if (s.Drives != null && s.Drives.Count > 0)
            {
                Drives.Clear();
                foreach (DriveUsage d in s.Drives)
                    Drives.Add(new DriveItem
                    {
                        Name = d.Name, Label = string.IsNullOrEmpty(d.Label) ? "Lokaler Datenträger" : d.Label, UsedPercent = d.UsedPercent,
                        Text = d.FreeGb.ToString("0.0") + " GB frei von " + d.TotalGb.ToString("0.0") + " GB"
                    });
            }
        }
    }
}
