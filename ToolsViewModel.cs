using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Input;
using Microsoft.Win32;
using Shoy.Core.Infrastructure;
using Shoy.Core.Services;
using Shoy.Core.Tweaks;
using Shoy.Views;

namespace Shoy.ViewModels
{
    public sealed class CleanupItem : ViewModelBase
    {
        private bool _selected;
        private string _size = "nicht gescannt";
        public CleanupCategory Category { get; private set; }
        public string Name { get { return Category.Name; } }
        public string Description { get { return Category.Description; } }
        public bool IsSelected { get { return _selected; } set { Set(ref _selected, value); } }
        public string SizeText { get { return _size; } set { Set(ref _size, value); } }
        public CleanupItem(CleanupCategory c) { Category = c; _selected = c.SelectedByDefault; }
    }

    public sealed class UsageItem
    {
        public string Name { get; set; }
        public string Path { get; set; }
        public string SizeText { get; set; }
        public double Percent { get; set; }
    }

    public sealed class PlanItem
    {
        public string Guid { get; set; }
        public string Name { get; set; }
        public bool IsActive { get; set; }
        public string ActiveText { get { return IsActive ? "Aktiv" : ""; } }
    }

    public sealed class ToolsViewModel : PageViewModel
    {
        private bool _busy;
        private string _status = "";
        private string _analyzePath = Environment.GetEnvironmentVariable("SystemDrive") + "\\";
        private string _netHost = "1.1.1.1";
        private string _netResult = "";
        private bool _timerHeld;
        private string _updateMode = "";

        public ObservableCollection<CleanupItem> Cleanup { get; private set; }
        public ObservableCollection<UsageItem> Usage { get; private set; }
        public ObservableCollection<PlanItem> Plans { get; private set; }
        public ObservableCollection<GameProfile> Games { get; private set; }

        public bool IsBusy { get { return _busy; } private set { Set(ref _busy, value); } }
        public string Status { get { return _status; } private set { Set(ref _status, value); } }
        public string AnalyzePath { get { return _analyzePath; } set { Set(ref _analyzePath, value); } }
        public string NetHost { get { return _netHost; } set { Set(ref _netHost, value); } }
        public string NetResult { get { return _netResult; } private set { Set(ref _netResult, value); } }
        public bool NewGameCpu { get; set; }
        public bool NewGameGpu { get; set; }

        public ICommand ScanCleanupCommand { get; private set; }
        public ICommand RunCleanupCommand { get; private set; }
        public ICommand AnalyzeCommand { get; private set; }
        public ICommand NetTestCommand { get; private set; }
        public ICommand FlushDnsCommand { get; private set; }
        public ICommand ResetNetCommand { get; private set; }
        public ICommand SfcCommand { get; private set; }
        public ICommand DismCommand { get; private set; }
        public ICommand RestorePointCommand { get; private set; }
        public ICommand OpenRestoreCommand { get; private set; }
        public ICommand ActivatePlanCommand { get; private set; }
        public ICommand RefreshPlansCommand { get; private set; }
        public ICommand PurgeStandbyCommand { get; private set; }
        public ICommand AddGameCommand { get; private set; }
        public ICommand RemoveGameCommand { get; private set; }
        public ICommand OpenLogsCommand { get; private set; }
        public ICommand UpdateModeCommand { get; private set; }
        public ICommand ResetWuCommand { get; private set; }
        public ICommand RestartExplorerCommand { get; private set; }
        public ICommand DnsCommand { get; private set; }
        public string UpdateModeText { get { return _updateMode; } private set { Set(ref _updateMode, value); } }

        public ToolsViewModel()
        {
            Cleanup = new ObservableCollection<CleanupItem>();
            Usage = new ObservableCollection<UsageItem>();
            Plans = new ObservableCollection<PlanItem>();
            Games = new ObservableCollection<GameProfile>();
            NewGameCpu = true; NewGameGpu = true;
            foreach (CleanupCategory c in CleanupService.Categories()) Cleanup.Add(new CleanupItem(c));

            ScanCleanupCommand = new AsyncCommand(o => ScanAsync(), o => !IsBusy);
            RunCleanupCommand = new AsyncCommand(o => CleanAsync(), o => !IsBusy);
            AnalyzeCommand = new AsyncCommand(o => AnalyzeAsync(), o => !IsBusy);
            NetTestCommand = new AsyncCommand(o => NetTestAsync(), o => !IsBusy);
            FlushDnsCommand = new AsyncCommand(o => Simple("DNS-Cache leeren", () => ToolsService.FlushDns()));
            ResetNetCommand = new AsyncCommand(o => ResetNetAsync());
            SfcCommand = new AsyncCommand(o => LongTool("Systemdateien prüfen (SFC)", "sfc /scannow prüft alle geschützten Windows-Dateien und repariert beschädigte. Das dauert oft 10–30 Minuten; shoy bleibt dabei bedienbar.", () => ToolsService.RunSfc()), o => !IsBusy);
            DismCommand = new AsyncCommand(o => LongTool("Windows-Abbild reparieren (DISM)", "DISM /RestoreHealth repariert den Windows-Komponentenspeicher und lädt dazu ggf. Dateien von Windows Update. Das kann 10–30 Minuten dauern.", () => ToolsService.RunDism()), o => !IsBusy);
            RestorePointCommand = new AsyncCommand(o => RestorePointAsync());
            OpenRestoreCommand = new RelayCommand(o => Report(ToolsService.OpenSystemRestore()));
            ActivatePlanCommand = new AsyncCommand(o => ActivatePlanAsync(o as PlanItem));
            RefreshPlansCommand = new AsyncCommand(o => LoadPlansAsync());
            PurgeStandbyCommand = new AsyncCommand(o => Simple("Standby-Liste leeren", () => ToolsService.PurgeStandbyList()));
            AddGameCommand = new RelayCommand(o => AddGame());
            RemoveGameCommand = new RelayCommand(o => RemoveGame(o as GameProfile));
            OpenLogsCommand = new RelayCommand(o => Report(ToolsService.OpenFolder(AppPaths.LogDir)));
            UpdateModeCommand = new AsyncCommand(o => UpdateModeAsync(Convert.ToString(o)));
            ResetWuCommand = new AsyncCommand(o => ResetWuAsync());
            RestartExplorerCommand = new AsyncCommand(o => RestartExplorerAsync());
            DnsCommand = new AsyncCommand(o => DnsAsync(Convert.ToString(o)));
        }

        public override void OnActivated()
        {
            var ignore = LoadPlansAsync();
            RefreshUpdateMode();
            Games.Clear();
            foreach (GameProfile g in GameProfileService.Load()) Games.Add(g);
        }

        private static void Report(ToolResult r) { if (r.Message.Length > 0) AppServices.ShowToast(r.Message, !r.Ok); }

        private async Task Simple(string title, Func<ToolResult> work)
        {
            ToolResult r = await Task.Run(work);
            AppServices.ShowToast(title + ": " + r.Message, !r.Ok);
        }

        private async Task LongTool(string title, string explanation, Func<ToolResult> work)
        {
            bool ok = Dialogs.Confirm(title, explanation, new[] { "Das Programm läuft im Hintergrund, es erscheint kein Konsolenfenster.", "Ergebnisse werden im Protokoll gespeichert." }, "Starten");
            if (!ok) return;
            IsBusy = true; Status = title + " läuft … bitte warten";
            try
            {
                ToolResult r = await Task.Run(work);
                Status = r.Message;
                AppServices.ShowToast(title + ": " + r.Message, !r.Ok);
            }
            finally { IsBusy = false; }
        }

        private async Task ResetNetAsync()
        {
            bool ok = Dialogs.Confirm("Netzwerk-Stack zurücksetzen?", "Setzt Winsock und die IP-Konfiguration auf Windows-Standard. Das hilft bei hartnäckigen Verbindungsproblemen.",
                new[] { "Befehle: netsh winsock reset, netsh int ip reset", "Eigene statische IP-Einstellungen können verloren gehen.", "Ein Neustart ist danach nötig." }, "Zurücksetzen", true);
            if (!ok) return;
            await Simple("Netzwerk zurücksetzen", () => ToolsService.ResetNetworkStack());
        }

        private async Task RestorePointAsync()
        {
            Tweak t = TweakCatalog.ById("restore");
            TweakResult r = await Task.Run(() => AppServices.Engine.Apply(t));
            AppServices.ShowToast("Wiederherstellungspunkt: " + r.Summary, !r.Success);
        }

        // ---------------------------------------------------------------- Bereinigung
        private async Task ScanAsync()
        {
            IsBusy = true; Status = "Suche nach bereinigbaren Dateien …";
            try
            {
                List<CleanupItem> items = Cleanup.ToList();
                long total = 0;
                foreach (CleanupItem i in items)
                {
                    long size = await Task.Run(() => CleanupService.Scan(i.Category, CancellationToken.None));
                    i.SizeText = CleanupService.FormatBytes(size);
                    total += size;
                }
                Status = "Insgesamt " + CleanupService.FormatBytes(total) + " bereinigbar.";
            }
            finally { IsBusy = false; }
        }

        private async Task CleanAsync()
        {
            List<CleanupItem> chosen = Cleanup.Where(c => c.IsSelected).ToList();
            if (chosen.Count == 0) { AppServices.ShowToast("Wähle mindestens eine Kategorie.", true); return; }
            bool ok = Dialogs.Confirm("Ausgewählte Dateien löschen?", "Es werden nur Zwischenspeicher und temporäre Dateien gelöscht – keine Systemdateien und keine Dokumente. Das Löschen kann nicht rückgängig gemacht werden.",
                chosen.Select(c => c.Name), "Löschen", true, chosen.Any(c => c.Category.IsRecycleBin) ? "Der Papierkorb wird endgültig geleert." : null);
            if (!ok) return;
            IsBusy = true; Status = "Bereinige …";
            long freed = 0;
            try
            {
                foreach (CleanupItem c in chosen)
                {
                    freed += await Task.Run(() => CleanupService.Clean(c.Category));
                    c.SizeText = "bereinigt";
                }
                Status = CleanupService.FormatBytes(freed) + " freigegeben.";
                AppServices.ShowToast(CleanupService.FormatBytes(freed) + " freigegeben.", false);
            }
            finally { IsBusy = false; }
        }

        // ---------------------------------------------------------------- Speicheranalyse
        private async Task AnalyzeAsync()
        {
            string path = AnalyzePath;
            if (string.IsNullOrWhiteSpace(path) || !Directory.Exists(path)) { AppServices.ShowToast("Der Ordner existiert nicht.", true); return; }
            IsBusy = true; Status = "Analysiere " + path + " …";
            try
            {
                List<FolderUsage> list = await Task.Run(() => DiskAnalyzer.Analyze(path, CancellationToken.None));
                long max = list.Count > 0 ? Math.Max(1, list.Max(x => x.Bytes)) : 1;
                Usage.Clear();
                foreach (FolderUsage u in list.Take(25))
                    Usage.Add(new UsageItem { Name = u.Name, Path = u.Path, SizeText = CleanupService.FormatBytes(u.Bytes), Percent = u.Bytes * 100.0 / max });
                Status = list.Count + " Einträge, gesamt " + CleanupService.FormatBytes(list.Sum(x => x.Bytes));
            }
            finally { IsBusy = false; }
        }

        // ---------------------------------------------------------------- Netzwerktest
        private async Task NetTestAsync()
        {
            string host = (NetHost ?? "").Trim();
            if (host.Length == 0) return;
            IsBusy = true; Status = "Netzwerktest läuft …"; NetResult = "";
            try
            {
                NetworkTestResult r = await Task.Run(() => NetworkTester.Run(host, 12, CancellationToken.None));
                NetResult = "Ziel: " + r.Target + "\n" +
                            "Gesendet / empfangen: " + r.Sent + " / " + r.Received + "  (Verlust " + r.LossPercent.ToString("0.#") + " %)\n" +
                            "Latenz Ø / min / max: " + r.AvgMs.ToString("0.#") + " / " + r.MinMs.ToString("0.#") + " / " + r.MaxMs.ToString("0.#") + " ms\n" +
                            "Jitter: " + r.JitterMs.ToString("0.#") + " ms" + (r.DnsMs.HasValue ? "\nDNS-Auflösung: " + r.DnsMs.Value.ToString("0") + " ms" : "") + "\n\n" + r.Verdict;
                Status = "Netzwerktest abgeschlossen.";
            }
            finally { IsBusy = false; }
        }

        // ---------------------------------------------------------------- Energiepläne
        private async Task LoadPlansAsync()
        {
            List<PowerScheme> list = await Task.Run(() => PowerCfg.List());
            Plans.Clear();
            foreach (PowerScheme p in list) Plans.Add(new PlanItem { Guid = p.Guid, Name = p.Name, IsActive = p.IsActive });
        }

        private async Task ActivatePlanAsync(PlanItem p)
        {
            if (p == null) return;
            ToolResult r = await Task.Run(() => ToolsService.SetPowerScheme(p.Guid));
            AppServices.ShowToast(p.Name + ": " + r.Message, !r.Ok);
            await LoadPlansAsync();
        }

        // ---------------------------------------------------------------- Spiele-Profile
        private void AddGame()
        {
            OpenFileDialog dlg = new OpenFileDialog { Title = "Spiel auswählen", Filter = "Programme (*.exe)|*.exe", CheckFileExists = true };
            if (dlg.ShowDialog() != true) return;
            if (!NewGameCpu && !NewGameGpu) { AppServices.ShowToast("Wähle mindestens eine Option (CPU-Priorität oder Grafikkarte).", true); return; }
            bool ok = Dialogs.Confirm("Spiele-Profil anlegen?", Path.GetFileName(dlg.FileName),
                new[] { NewGameCpu ? "CPU-Priorität „Hoch“ (Image File Execution Options → PerfOptions)" : null, NewGameGpu ? "Grafikkarte „Hohe Leistung“ für diese Datei" : null, "Beides lässt sich hier jederzeit wieder entfernen." }, "Anlegen");
            if (!ok) return;
            GameProfile p = new GameProfile { ExePath = dlg.FileName, HighCpuPriority = NewGameCpu, HighPerformanceGpu = NewGameGpu };
            try
            {
                GameProfileService.Apply(p);
                Games.Clear();
                foreach (GameProfile g in GameProfileService.Load()) Games.Add(g);
                AppServices.ShowToast("Profil für " + p.Name + " angelegt.", false);
            }
            catch (Exception ex) { AppServices.ShowToast("Profil konnte nicht angelegt werden: " + ex.Message, true); }
        }

        private void RemoveGame(GameProfile p)
        {
            if (p == null) return;
            try
            {
                GameProfileService.Remove(p);
                Games.Remove(p);
                AppServices.ShowToast("Profil für " + p.Name + " entfernt.", false);
            }
            catch (Exception ex) { AppServices.ShowToast("Entfernen fehlgeschlagen: " + ex.Message, true); }
        }

        // ---------------------------------------------------------------- Windows Update, Reparaturen, DNS
        private void RefreshUpdateMode()
        {
            string m = ToolsService.GetWindowsUpdateMode();
            UpdateModeText = "Aktuell: " + (m == "off" ? "Automatische Updates aus" : (m == "security" ? "Nur Sicherheitsupdates (verzögert)" : "Windows-Standard"));
        }

        private async Task UpdateModeAsync(string mode)
        {
            string label = mode == "off" ? "Automatische Updates ausschalten" : (mode == "security" ? "Nur Sicherheitsupdates" : "Windows-Standard");
            string[] details = mode == "off"
                ? new[] { "Setzt die Richtlinie „Automatische Updates deaktivieren“. Dienste bleiben unverändert.", "Du bekommst keine Sicherheitsupdates mehr automatisch – bitte regelmäßig manuell aktualisieren.", "Jederzeit mit „Standard“ umkehrbar." }
                : (mode == "security"
                    ? new[] { "Qualitäts-/Sicherheitsupdates nach 4 Tagen, Funktionsupdates nach 365 Tagen, keine Treiber über Windows Update.", "Jederzeit mit „Standard“ umkehrbar." }
                    : new[] { "Entfernt die von shoy gesetzten Update-Richtlinien. Fremde Richtlinien bleiben unberührt." });
            bool ok = Dialogs.Confirm("Windows Update: " + label, "Die Einstellung gilt sofort.", details, "Anwenden", mode == "off");
            if (!ok) return;
            ToolResult r = await Task.Run(() => ToolsService.SetWindowsUpdateMode(mode));
            RefreshUpdateMode();
            AppServices.ShowToast(r.Message, !r.Ok);
        }

        private async Task ResetWuAsync()
        {
            bool ok = Dialogs.Confirm("Windows-Update-Komponenten zurücksetzen?", "Hilft, wenn Windows Update hängt oder Fehler meldet.",
                new[] { "Stoppt kurz die Dienste wuauserv, bits, cryptsvc und msiserver.", "Benennt SoftwareDistribution und catroot2 in *.old.<Zeit> um (nichts wird gelöscht).", "Startet die Dienste wieder. Der Updateverlauf wird dabei neu aufgebaut." }, "Zurücksetzen", true);
            if (!ok) return;
            IsBusy = true; Status = "Windows-Update-Komponenten werden zurückgesetzt …";
            try
            {
                ToolResult r = await Task.Run(() => ToolsService.ResetWindowsUpdate());
                Status = r.Message;
                AppServices.ShowToast(r.Message, !r.Ok);
            }
            finally { IsBusy = false; }
        }

        private async Task RestartExplorerAsync()
        {
            bool ok = Dialogs.Confirm("Explorer neu starten?", "Taskleiste und Desktop verschwinden kurz und kommen von selbst wieder. Geöffnete Explorer-Fenster schließen sich.", null, "Neu starten");
            if (!ok) return;
            ToolResult r = await Task.Run(() => ToolsService.RestartExplorer());
            AppServices.ShowToast(r.Message, !r.Ok);
        }

        private async Task DnsAsync(string which)
        {
            string servers = which == "cloudflare" ? "1.1.1.1,1.0.0.1" : (which == "google" ? "8.8.8.8,8.8.4.4" : "");
            string label = which == "cloudflare" ? "Cloudflare (1.1.1.1)" : (which == "google" ? "Google (8.8.8.8)" : "Automatisch (DHCP)");
            bool ok = Dialogs.Confirm("DNS-Server ändern?", "Auf allen aktiven Netzwerkadaptern: " + label, new[] { "Die Änderung gilt sofort und lässt sich mit „Automatisch“ umkehren.", "Der DNS-Cache wird geleert." }, "Ändern");
            if (!ok) return;
            ToolResult r = await Task.Run(() => ToolsService.SetDns(servers));
            AppServices.ShowToast(r.Message, !r.Ok);
        }
    }
}