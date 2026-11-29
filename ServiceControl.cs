using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.ServiceProcess;
using System.Text.RegularExpressions;
using Shoy.Core.Infrastructure;

namespace Shoy.Core.Services
{
    /// <summary>Geschützte Dienste: werden von shoy nie gestoppt oder deaktiviert (Windows-Kern, Anmeldung, Audio, Netzwerk, Sicherheit, Updates, Anti-Cheat, Launcher).</summary>
    public static class ServiceProtection
    {
        private static readonly string[] Keep =
        {
            "RpcSs", "RpcEptMapper", "DcomLaunch", "LSM", "BrokerInfrastructure", "SystemEventsBroker", "TimeBrokerSvc", "CoreMessagingRegistrar",
            "EventLog", "EventSystem", "Winmgmt", "PlugPlay", "Power", "ProfSvc", "UserManager", "Schedule", "Themes", "SENS", "gpsvc", "Appinfo",
            "CryptSvc", "KeyIso", "SamSs", "StateRepository", "camsvc", "StorSvc", "ShellHWDetection", "hidserv", "DeviceInstall", "DsmSvc",
            "DispBrokerDesktopSvc", "TextInputManagementService", "NgcSvc", "NgcCtnrSvc", "W32Time", "VSS", "swprv", "TrustedInstaller",
            "FontCache", "FontCache3.0.0.0", "seclogon", "WpnService", "WpnUserService",
            "Audiosrv", "AudioEndpointBuilder", "Dhcp", "Dnscache", "nsi", "NlaSvc", "netprofm", "Netman", "Wcmsvc", "BFE", "mpssvc",
            "LanmanWorkstation", "WinHttpAutoProxySvc", "iphlpsvc", "IKEEXT", "RasMan", "SstpSvc", "PolicyAgent",
            "WinDefend", "WdNisSvc", "SecurityHealthService", "wscsvc", "Sense",
            "wuauserv", "UsoSvc", "BITS", "WaaSMedicSvc",
            "LxssManager", "WSLService", "vmcompute", "vmms", "hns", "docker",
            "NVDisplay.ContainerLocalSystem", "nvlddmkm", "AMD External Events Utility",
            "EasyAntiCheat*", "EpicOnlineServices*", "BEService*", "FACEIT*", "vgc", "vgk", "Steam*", "Rockstar*", "Discord*", "Roblox*"
        };

        public static bool IsProtected(string name)
        {
            if (string.IsNullOrEmpty(name)) return true;
            foreach (string pattern in Keep)
            {
                if (Wildcard.IsMatch(name, pattern)) return true;
            }
            return false;
        }
    }

    public static class Wildcard
    {
        public static bool IsMatch(string text, string pattern)
        {
            string rx = "^" + Regex.Escape(pattern).Replace("\\*", ".*").Replace("\\?", ".") + "$";
            return Regex.IsMatch(text ?? "", rx, RegexOptions.IgnoreCase);
        }
    }

    /// <summary>Lesen und Ändern von Windows-Diensten (Starttyp über sc.exe, damit die Änderung sofort gilt).</summary>
    public static class ServiceControl
    {
        private const string Base = @"HKLM\SYSTEM\CurrentControlSet\Services\";

        public static bool Exists(string name) { return Reg.KeyExists(Base + name); }
        public static int? GetStart(string name) { return Reg.GetInt(Base + name, "Start"); }
        public static bool GetDelayed(string name) { return (Reg.GetInt(Base + name, "DelayedAutostart") ?? 0) == 1; }

        public static string StartWord(int start, bool delayed)
        {
            switch (start)
            {
                case 0: return "boot";
                case 1: return "system";
                case 2: return delayed ? "delayed-auto" : "auto";
                case 3: return "demand";
                default: return "disabled";
            }
        }

        public static string StartText(int start, bool delayed)
        {
            switch (start)
            {
                case 0: return "Boot";
                case 1: return "System";
                case 2: return delayed ? "Automatisch (verzögert)" : "Automatisch";
                case 3: return "Manuell";
                default: return "Deaktiviert";
            }
        }

        public static bool SetStart(string name, int start, bool delayed)
        {
            RunResult r = ProcessRunner.Run("sc.exe", "config \"" + name + "\" start= " + StartWord(start, delayed), 15000);
            if (r.Ok) return true;
            try
            {
                Reg.SetDword(Base + name, "Start", start);
                if (start == 2) Reg.SetDword(Base + name, "DelayedAutostart", delayed ? 1 : 0);
                Log.Warn("sc.exe konnte " + name + " nicht ändern, Registry-Fallback verwendet (gilt ab dem nächsten Start).");
                return true;
            }
            catch (Exception ex)
            {
                Log.Warn("Starttyp von " + name + " nicht änderbar: " + ex.Message);
                return false;
            }
        }

        public static ServiceControllerStatus? GetStatus(string name)
        {
            try { using (ServiceController sc = new ServiceController(name)) { return sc.Status; } }
            catch (Exception) { return null; }
        }

        /// <summary>Stoppt einen Dienst samt laufender abhängiger Dienste. Geschützte abhängige Dienste verhindern das Stoppen.</summary>
        public static bool Stop(string name, int timeoutMs = 10000, int depth = 0)
        {
            if (depth > 4) return false;
            try
            {
                using (ServiceController sc = new ServiceController(name))
                {
                    if (sc.Status == ServiceControllerStatus.Stopped || sc.Status == ServiceControllerStatus.StopPending) return true;
                    if (!sc.CanStop) return false;
                    foreach (ServiceController dep in sc.DependentServices)
                    {
                        using (dep)
                        {
                            if (dep.Status == ServiceControllerStatus.Stopped) continue;
                            if (ServiceProtection.IsProtected(dep.ServiceName)) return false;
                            if (!Stop(dep.ServiceName, timeoutMs, depth + 1)) return false;
                        }
                    }
                    sc.Stop();
                    sc.WaitForStatus(ServiceControllerStatus.Stopped, TimeSpan.FromMilliseconds(timeoutMs));
                    return true;
                }
            }
            catch (Exception ex)
            {
                Log.Warn("Dienst " + name + " konnte nicht gestoppt werden: " + ex.Message);
                return false;
            }
        }

        public static bool Start(string name, int timeoutMs = 10000)
        {
            try
            {
                using (ServiceController sc = new ServiceController(name))
                {
                    if (sc.Status == ServiceControllerStatus.Running) return true;
                    sc.Start();
                    sc.WaitForStatus(ServiceControllerStatus.Running, TimeSpan.FromMilliseconds(timeoutMs));
                    return true;
                }
            }
            catch (Exception ex)
            {
                Log.Warn("Dienst " + name + " konnte nicht gestartet werden: " + ex.Message);
                return false;
            }
        }

        /// <summary>Alte shoy-Sicherung (C:\shoy\backup\services.txt, Format "Name=0xStart"). Nur als Rückfall für Rückgängig nach einem Umstieg von der PowerShell-Version.</summary>
        public static int? LegacyBackupStart(string name)
        {
            try
            {
                string file = Path.Combine(AppPaths.LegacyBackupDir, "services.txt");
                if (!File.Exists(file)) return null;
                foreach (string line in File.ReadAllLines(file))
                {
                    int eq = line.IndexOf('=');
                    if (eq <= 0) continue;
                    if (!string.Equals(line.Substring(0, eq), name, StringComparison.OrdinalIgnoreCase)) continue;
                    string hex = line.Substring(eq + 1).Trim();
                    if (hex.StartsWith("0x", StringComparison.OrdinalIgnoreCase)) hex = hex.Substring(2);
                    return Convert.ToInt32(hex, 16);
                }
            }
            catch (Exception) { }
            return null;
        }

        public static string ResolveDescription(string name)
        {
            string raw = Reg.GetString(Base + name, "Description");
            if (string.IsNullOrEmpty(raw)) return "";
            if (!raw.StartsWith("@", StringComparison.Ordinal)) return raw;
            try
            {
                System.Text.StringBuilder sb = new System.Text.StringBuilder(512);
                int hr = NativeMethods.SHLoadIndirectString(raw, sb, sb.Capacity, IntPtr.Zero);
                if (hr == 0) return sb.ToString();
            }
            catch (Exception) { }
            return "";
        }
    }
}
