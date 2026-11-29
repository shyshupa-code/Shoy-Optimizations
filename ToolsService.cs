using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using Shoy.Core.Infrastructure;

namespace Shoy.Core.Services
{
    public sealed class ToolResult
    {
        public bool Ok;
        public string Message = "";
        public ToolResult(bool ok, string message) { Ok = ok; Message = message; }
    }

    /// <summary>Wartungswerkzeuge: Netzwerk, Systemreparatur, Timer, Arbeitsspeicher.</summary>
    public static class ToolsService
    {
        public static ToolResult FlushDns()
        {
            RunResult r = ProcessRunner.Run("ipconfig.exe", "/flushdns", 15000);
            return new ToolResult(r.Ok, r.Ok ? "DNS-Cache geleert." : "DNS-Cache konnte nicht geleert werden.");
        }

        public static ToolResult ResetNetworkStack()
        {
            RunResult a = ProcessRunner.Run("netsh.exe", "winsock reset", 30000);
            RunResult b = ProcessRunner.Run("netsh.exe", "int ip reset", 30000);
            bool ok = a.Ok && b.Ok;
            return new ToolResult(ok, ok ? "Netzwerk-Stack zurückgesetzt. Bitte den PC neu starten." : "Zurücksetzen teilweise fehlgeschlagen (siehe Protokoll).");
        }

        public static ToolResult RunSfc()
        {
            RunResult r = ProcessRunner.Run("sfc.exe", "/scannow", 3600000, Encoding.Unicode);
            string text = (r.Output ?? "").Replace("\0", "");
            Log.Info("SFC: " + text.Trim().Replace("\r", " ").Replace("\n", " "));
            return new ToolResult(r.Ok, r.TimedOut ? "SFC dauerte zu lange und wurde abgebrochen." : (r.Ok ? "Systemdatei-Prüfung abgeschlossen. Details im Protokoll." : "SFC meldet Probleme (Exit-Code " + r.ExitCode + "). Details im Protokoll."));
        }

        public static ToolResult RunDism()
        {
            RunResult r = ProcessRunner.Run("dism.exe", "/Online /Cleanup-Image /RestoreHealth", 3600000);
            return new ToolResult(r.Ok, r.TimedOut ? "DISM dauerte zu lange und wurde abgebrochen." : (r.Ok ? "Windows-Abbild repariert bzw. in Ordnung." : "DISM meldet Probleme (Exit-Code " + r.ExitCode + ")."));
        }

        public static ToolResult OpenSystemRestore()
        {
            try { Process.Start(new ProcessStartInfo("rstrui.exe") { UseShellExecute = true }); return new ToolResult(true, "Systemwiederherstellung geöffnet."); }
            catch (Exception ex) { return new ToolResult(false, "Konnte nicht geöffnet werden: " + ex.Message); }
        }

        public static ToolResult OpenFolder(string path)
        {
            try { Directory.CreateDirectory(path); Process.Start(new ProcessStartInfo("explorer.exe", "\"" + path + "\"") { UseShellExecute = true }); return new ToolResult(true, ""); }
            catch (Exception ex) { return new ToolResult(false, ex.Message); }
        }

        public static ToolResult SetPowerScheme(string guid)
        {
            bool ok = PowerCfg.Activate(guid);
            return new ToolResult(ok, ok ? "Energieplan aktiviert." : "Energieplan konnte nicht aktiviert werden.");
        }


        // ---------------------------------------------------------------- Windows Update (aus der alten Seite "Updates")
        private const string WuPolicy = @"HKLM\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate";
        private static readonly string[] WuDeferValues = { "DeferFeatureUpdates", "DeferFeatureUpdatesPeriodInDays", "DeferQualityUpdates", "DeferQualityUpdatesPeriodInDays", "ExcludeWUDriversInQualityUpdate" };

        /// <summary>"default", "security" oder "off" – gelesen aus den Windows-Update-Richtlinien.</summary>
        public static string GetWindowsUpdateMode()
        {
            if (Reg.GetInt(WuPolicy + @"\AU", "NoAutoUpdate") == 1) return "off";
            if (Reg.GetInt(WuPolicy, "DeferQualityUpdates") == 1) return "security";
            return "default";
        }

        public static ToolResult SetWindowsUpdateMode(string mode)
        {
            try
            {
                // Zuerst immer auf Standard zurück: nur die Werte entfernen, die shoy selbst setzt (fremde Richtlinien bleiben).
                Reg.DeleteValue(WuPolicy + @"\AU", "NoAutoUpdate");
                foreach (string v in WuDeferValues) Reg.DeleteValue(WuPolicy, v);
                foreach (string svc in new[] { "wuauserv", "UsoSvc", "DoSvc" })
                {
                    int? start = ServiceControl.GetStart(svc);
                    if (start == 4) ServiceControl.SetStart(svc, svc == "wuauserv" ? 3 : 2, false);   // nur reparieren, wenn früher deaktiviert
                }
                if (mode == "off")
                {
                    Reg.SetDword(WuPolicy + @"\AU", "NoAutoUpdate", 1);
                    Log.Info("Windows Update: automatische Updates per Richtlinie aus");
                    return new ToolResult(true, "Automatische Updates sind aus. Denk daran, hin und wieder manuell zu aktualisieren. (Dienste bleiben unverändert.)");
                }
                if (mode == "security")
                {
                    Reg.SetDword(WuPolicy, "DeferFeatureUpdates", 1);
                    Reg.SetDword(WuPolicy, "DeferFeatureUpdatesPeriodInDays", 365);
                    Reg.SetDword(WuPolicy, "DeferQualityUpdates", 1);
                    Reg.SetDword(WuPolicy, "DeferQualityUpdatesPeriodInDays", 4);
                    Reg.SetDword(WuPolicy, "ExcludeWUDriversInQualityUpdate", 1);
                    Log.Info("Windows Update: nur Sicherheitsupdates (4 Tage verzögert)");
                    return new ToolResult(true, "Sicherheitsupdates werden nach 4 Tagen installiert, Funktionsupdates warten ein Jahr, Treiber bleiben unberührt.");
                }
                Log.Info("Windows Update: Standard");
                return new ToolResult(true, "Windows Update arbeitet wieder mit den Windows-Standardeinstellungen.");
            }
            catch (Exception ex) { return new ToolResult(false, "Konnte nicht umgestellt werden: " + ex.Message); }
        }

        public static ToolResult ResetWindowsUpdate()
        {
            string[] stopOrder = { "wuauserv", "bits", "cryptsvc", "msiserver" };
            string[] startOrder = { "cryptsvc", "bits", "wuauserv", "msiserver" };
            string stamp = DateTime.Now.ToString("yyyyMMddHHmmss");
            string sysRoot = Environment.GetEnvironmentVariable("SystemRoot") ?? @"C:\Windows";
            int renamed = 0;
            try
            {
                foreach (string svc in stopOrder) ServiceControl.Stop(svc, 15000);
                foreach (string dir in new[] { Path.Combine(sysRoot, "SoftwareDistribution"), Path.Combine(sysRoot, @"System32\catroot2") })
                {
                    try
                    {
                        if (Directory.Exists(dir)) { Directory.Move(dir, dir + ".old." + stamp); renamed++; }
                    }
                    catch (Exception ex) { Log.Warn("Ordner nicht umbenennbar: " + dir + " (" + ex.Message + ")"); }
                }
            }
            finally
            {
                foreach (string svc in startOrder) ServiceControl.Start(svc, 15000);
            }
            Log.Info("Windows-Update-Komponenten zurückgesetzt (" + renamed + " Ordner umbenannt)");
            return new ToolResult(renamed > 0, renamed > 0 ? "Update-Komponenten zurückgesetzt. Die alten Ordner heißen jetzt *.old." + stamp + " und können später gelöscht werden." : "Die Ordner konnten nicht umbenannt werden (siehe Protokoll).");
        }

        public static ToolResult RestartExplorer()
        {
            int n = 0;
            foreach (Process p in Process.GetProcessesByName("explorer"))
            {
                try { p.Kill(); n++; } catch (Exception) { }
                finally { p.Dispose(); }
            }
            return new ToolResult(n > 0, n > 0 ? "Explorer wurde neu gestartet." : "Explorer konnte nicht beendet werden.");
        }

        /// <summary>DNS-Server auf allen aktiven physischen Adaptern setzen. Leer = automatisch (DHCP). Es werden nur gültige IPv4-Adressen akzeptiert.</summary>
        public static ToolResult SetDns(string servers)
        {
            List<string> list = new List<string>();
            if (!string.IsNullOrWhiteSpace(servers))
            {
                foreach (string raw in servers.Split(','))
                {
                    string t = raw.Trim();
                    System.Net.IPAddress ip;
                    if (!System.Net.IPAddress.TryParse(t, out ip) || ip.AddressFamily != System.Net.Sockets.AddressFamily.InterNetwork) return new ToolResult(false, "Ungültige DNS-Adresse: " + t);
                    list.Add(t);
                }
            }
            string script = "foreach ($ad in @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' })) { " +
                (list.Count > 0
                    ? "Set-DnsClientServerAddress -InterfaceIndex $ad.ifIndex -ServerAddresses @(" + string.Join(",", list.Select(x => "'" + x + "'")) + ") -ErrorAction SilentlyContinue"
                    : "Set-DnsClientServerAddress -InterfaceIndex $ad.ifIndex -ResetServerAddresses -ErrorAction SilentlyContinue") +
                " }; ipconfig /flushdns | Out-Null";
            RunResult r = ProcessRunner.RunPowerShell(script, 60000);
            Log.Info("DNS " + (list.Count > 0 ? "gesetzt auf " + string.Join(", ", list) : "auf automatisch (DHCP) gestellt"));
            return new ToolResult(r.Started && !r.TimedOut, list.Count > 0 ? "DNS gesetzt auf " + string.Join(", ", list) + "." : "DNS auf automatisch (DHCP) zurückgestellt.");
        }

        // ---------------------------------------------------------------- Timer-Auflösung
        private static bool _timerHeld;

        public static bool TimerHeld { get { return _timerHeld; } }

        /// <summary>Hält die Windows-Timerauflösung auf 0,5 ms, solange shoy läuft (NtSetTimerResolution).</summary>
        public static bool SetTimerResolution(bool enable)
        {
            try
            {
                uint cur;
                int status = NativeMethods.NtSetTimerResolution(5000, enable, out cur);
                _timerHeld = enable && status == 0;
                Log.Info("Timer-Auflösung " + (enable ? "0,5 ms angefordert" : "freigegeben") + " (aktuell " + (cur / 10000.0).ToString("0.000") + " ms)");
                return status == 0;
            }
            catch (Exception ex) { Log.Warn("Timer-Auflösung: " + ex.Message); return false; }
        }

        // ---------------------------------------------------------------- Standby-Liste
        private static bool EnablePrivilege(string name)
        {
            IntPtr token;
            if (!NativeMethods.OpenProcessToken(Process.GetCurrentProcess().Handle, 0x28, out token)) return false;
            try
            {
                long luid;
                if (!NativeMethods.LookupPrivilegeValue(null, name, out luid)) return false;
                NativeMethods.TokenPrivileges tp = new NativeMethods.TokenPrivileges { PrivilegeCount = 1, Luid = luid, Attributes = 2 };
                return NativeMethods.AdjustTokenPrivileges(token, false, ref tp, 0, IntPtr.Zero, IntPtr.Zero) && Marshal.GetLastWin32Error() == 0;
            }
            finally { NativeMethods.CloseHandle(token); }
        }

        /// <summary>Leert die Standby-Liste des Arbeitsspeichers (zwischengespeicherte Daten, die Windows jederzeit neu laden kann).</summary>
        public static ToolResult PurgeStandbyList()
        {
            try
            {
                if (!EnablePrivilege("SeProfileSingleProcessPrivilege")) return new ToolResult(false, "Dafür sind Administratorrechte nötig.");
                IntPtr buf = Marshal.AllocHGlobal(4);
                try
                {
                    Marshal.WriteInt32(buf, 4);   // MemoryPurgeStandbyList
                    int status = NativeMethods.NtSetSystemInformation(80, buf, 4);
                    return status == 0 ? new ToolResult(true, "Standby-Liste geleert.") : new ToolResult(false, "Windows hat den Vorgang abgelehnt (Status 0x" + status.ToString("X8") + ").");
                }
                finally { Marshal.FreeHGlobal(buf); }
            }
            catch (Exception ex) { return new ToolResult(false, "Fehler: " + ex.Message); }
        }
    }

    public sealed class GameProfile
    {
        public string ExePath { get; set; }
        public bool HighCpuPriority { get; set; }
        public bool HighPerformanceGpu { get; set; }
        public string Name { get { return string.IsNullOrEmpty(ExePath) ? "" : Path.GetFileName(ExePath); } }
    }

    /// <summary>Spiele-Profile: pro EXE hohe CPU-Priorität (IFEO PerfOptions) und Hochleistungs-GPU. Beides lässt sich einzeln entfernen.</summary>
    public static class GameProfileService
    {
        private const string Ifeo = @"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\";
        private const string GpuPrefs = @"HKCU\Software\Microsoft\DirectX\UserGpuPreferences";
        private static string File_ { get { return Path.Combine(AppPaths.JournalDir, "gameprofiles.json"); } }

        public static List<GameProfile> Load()
        {
            try { if (File.Exists(File_)) return JsonSerializer.Deserialize<List<GameProfile>>(File.ReadAllText(File_)) ?? new List<GameProfile>(); }
            catch (Exception) { }
            return new List<GameProfile>();
        }

        private static void Save(List<GameProfile> l)
        {
            Directory.CreateDirectory(AppPaths.JournalDir);
            File.WriteAllText(File_, JsonSerializer.Serialize(l, new JsonSerializerOptions { WriteIndented = true }));
        }

        public static void Apply(GameProfile p)
        {
            string exe = Path.GetFileName(p.ExePath);
            if (p.HighCpuPriority)
            {
                Reg.SetDword(Ifeo + exe + @"\PerfOptions", "CpuPriorityClass", 3);
            }
            if (p.HighPerformanceGpu) Reg.SetString(GpuPrefs, p.ExePath, "GpuPreference=2;");
            List<GameProfile> l = Load().Where(x => !string.Equals(x.ExePath, p.ExePath, StringComparison.OrdinalIgnoreCase)).ToList();
            l.Add(p);
            Save(l);
            Log.Info("Spiele-Profil gesetzt: " + exe);
        }

        public static void Remove(GameProfile p)
        {
            string exe = Path.GetFileName(p.ExePath);
            Reg.DeleteKeyTree(Ifeo + exe + @"\PerfOptions");
            Reg.DeleteValue(GpuPrefs, p.ExePath);
            Save(Load().Where(x => !string.Equals(x.ExePath, p.ExePath, StringComparison.OrdinalIgnoreCase)).ToList());
            Log.Info("Spiele-Profil entfernt: " + exe);
        }
    }

    public sealed class AppSettings
    {
        public string AccentColor { get; set; }
        public bool UnlockDangerous { get; set; }
        public bool HoldTimerResolution { get; set; }
        public bool AutoPurgeStandby { get; set; }
        public int StandbyThresholdMb { get; set; }
        public int RefreshIntervalMs { get; set; }

        public AppSettings()
        {
            AccentColor = "#22D3EE"; RefreshIntervalMs = 1000; StandbyThresholdMb = 1024;
        }
    }

    public static class SettingsService
    {
        private static AppSettings _current;
        private static readonly object Gate = new object();

        public static AppSettings Current
        {
            get { lock (Gate) { if (_current == null) _current = Load(); return _current; } }
        }

        private static AppSettings Load()
        {
            try
            {
                if (File.Exists(AppPaths.SettingsFile))
                {
                    AppSettings s = JsonSerializer.Deserialize<AppSettings>(File.ReadAllText(AppPaths.SettingsFile));
                    if (s != null)
                    {
                        if (s.RefreshIntervalMs < 500) s.RefreshIntervalMs = 1000;
                        if (string.IsNullOrEmpty(s.AccentColor)) s.AccentColor = "#22D3EE";
                        return s;
                    }
                }
            }
            catch (Exception ex) { Log.Warn("Einstellungen nicht lesbar, Standardwerte werden verwendet: " + ex.Message); }
            return new AppSettings();
        }

        public static void Save()
        {
            lock (Gate)
            {
                try
                {
                    Directory.CreateDirectory(AppPaths.Root);
                    File.WriteAllText(AppPaths.SettingsFile, JsonSerializer.Serialize(Current, new JsonSerializerOptions { WriteIndented = true }));
                }
                catch (Exception ex) { Log.Warn("Einstellungen nicht speicherbar: " + ex.Message); }
            }
        }
    }
}
