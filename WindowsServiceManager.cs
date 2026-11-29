using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.ServiceProcess;
using System.Text.Json;
using Shoy.Core.Infrastructure;

namespace Shoy.Core.Services
{
    public enum ServiceStartType { Automatic = 2, AutomaticDelayed = 20, Manual = 3, Disabled = 4 }

    public sealed class ServiceEntry
    {
        public string Name { get; set; }
        public string DisplayName { get; set; }
        public string Status { get; set; }
        public int StartValue { get; set; }
        public bool Delayed { get; set; }
        public string StartText { get; set; }
        public bool IsProtected { get; set; }
        public bool CanStop { get; set; }
        public bool IsRunning { get { return Status == "Läuft"; } }
    }

    /// <summary>Listet, startet, stoppt und konfiguriert Windows-Dienste. Der erste Starttyp jedes geänderten Dienstes wird gesichert (Zurücksetzen möglich).</summary>
    public static class WindowsServiceManager
    {
        private static string JournalFile { get { return Path.Combine(AppPaths.JournalDir, "services.json"); } }
        private static readonly object Gate = new object();

        private static string StatusText(ServiceControllerStatus s)
        {
            switch (s)
            {
                case ServiceControllerStatus.Running: return "Läuft";
                case ServiceControllerStatus.Stopped: return "Gestoppt";
                case ServiceControllerStatus.Paused: return "Pausiert";
                case ServiceControllerStatus.StartPending: return "Startet …";
                case ServiceControllerStatus.StopPending: return "Stoppt …";
                default: return s.ToString();
            }
        }

        public static List<ServiceEntry> List()
        {
            List<ServiceEntry> list = new List<ServiceEntry>();
            ServiceController[] all;
            try { all = ServiceController.GetServices(); }
            catch (Exception ex) { Log.Error("Dienstliste", ex); return list; }
            foreach (ServiceController sc in all)
            {
                try
                {
                    int start = ServiceControl.GetStart(sc.ServiceName) ?? 3;
                    bool delayed = start == 2 && ServiceControl.GetDelayed(sc.ServiceName);
                    bool canStop = false;
                    try { canStop = sc.CanStop; } catch (Exception) { }
                    list.Add(new ServiceEntry
                    {
                        Name = sc.ServiceName,
                        DisplayName = sc.DisplayName,
                        Status = StatusText(sc.Status),
                        StartValue = start,
                        Delayed = delayed,
                        StartText = ServiceControl.StartText(start, delayed),
                        IsProtected = ServiceProtection.IsProtected(sc.ServiceName),
                        CanStop = canStop
                    });
                }
                catch (Exception) { }
                finally { sc.Dispose(); }
            }
            return list.OrderBy(e => e.DisplayName, StringComparer.CurrentCultureIgnoreCase).ToList();
        }

        private static Dictionary<string, string> LoadJournal()
        {
            try
            {
                if (File.Exists(JournalFile))
                    return JsonSerializer.Deserialize<Dictionary<string, string>>(File.ReadAllText(JournalFile)) ?? new Dictionary<string, string>();
            }
            catch (Exception) { }
            return new Dictionary<string, string>();
        }

        private static void SaveJournal(Dictionary<string, string> j)
        {
            try { Directory.CreateDirectory(AppPaths.JournalDir); File.WriteAllText(JournalFile, JsonSerializer.Serialize(j, new JsonSerializerOptions { WriteIndented = true })); }
            catch (Exception ex) { Log.Warn("Dienst-Journal: " + ex.Message); }
        }

        public static bool HasOriginal(string name) { lock (Gate) { return LoadJournal().ContainsKey(name); } }

        public static bool Start(string name, out string message)
        {
            bool ok = ServiceControl.Start(name);
            message = ok ? "Dienst gestartet." : "Dienst konnte nicht gestartet werden (siehe Protokoll).";
            return ok;
        }

        public static bool Stop(string name, out string message)
        {
            if (ServiceProtection.IsProtected(name)) { message = "Geschützter Dienst – wird von shoy nie gestoppt."; return false; }
            bool ok = ServiceControl.Stop(name);
            message = ok ? "Dienst gestoppt." : "Dienst konnte nicht gestoppt werden (abhängige oder geschützte Dienste?).";
            if (ok) Log.Info("Dienst gestoppt: " + name);
            return ok;
        }

        public static bool Restart(string name, out string message)
        {
            if (ServiceProtection.IsProtected(name)) { message = "Geschützter Dienst – wird von shoy nicht neu gestartet."; return false; }
            bool ok = ServiceControl.Stop(name) && ServiceControl.Start(name);
            message = ok ? "Dienst neu gestartet." : "Neustart fehlgeschlagen.";
            return ok;
        }

        public static bool SetStartType(string name, ServiceStartType type, out string message)
        {
            if (ServiceProtection.IsProtected(name) && type == ServiceStartType.Disabled) { message = "Geschützter Dienst – darf nicht deaktiviert werden."; return false; }
            int cur = ServiceControl.GetStart(name) ?? 3;
            bool curDelayed = ServiceControl.GetDelayed(name);
            lock (Gate)
            {
                Dictionary<string, string> j = LoadJournal();
                if (!j.ContainsKey(name)) { j[name] = cur + "|" + (curDelayed ? "1" : "0"); SaveJournal(j); }
            }
            int start = type == ServiceStartType.AutomaticDelayed ? 2 : (int)type;
            bool ok = ServiceControl.SetStart(name, start, type == ServiceStartType.AutomaticDelayed);
            message = ok ? "Starttyp geändert." : "Starttyp konnte nicht geändert werden.";
            if (ok) Log.Info("Starttyp " + name + " → " + type);
            return ok;
        }

        public static bool RestoreOriginal(string name, out string message)
        {
            Dictionary<string, string> j;
            lock (Gate) { j = LoadJournal(); }
            string v;
            if (!j.TryGetValue(name, out v)) { message = "Für diesen Dienst gibt es keine Sicherung."; return false; }
            string[] p = v.Split('|');
            bool ok = ServiceControl.SetStart(name, int.Parse(p[0]), p.Length > 1 && p[1] == "1");
            if (ok) { lock (Gate) { j.Remove(name); SaveJournal(j); } }
            message = ok ? "Ursprünglicher Starttyp wiederhergestellt." : "Wiederherstellung fehlgeschlagen.";
            return ok;
        }
    }
}
