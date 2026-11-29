using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading;
using Shoy.Core.Infrastructure;
using Shoy.Core.Tweaks;

namespace Shoy.Core.Services
{
    /// <summary>
    /// Kopfloser Selbsttest gegen das echte Windows (läuft im Build auf einem Windows-Runner: shoy.exe --selftest).
    /// Prüft Datenquellen, Schutzlogik und einen vollständigen Anwenden/Rückgängig-Durchlauf. Es werden keine Dienste oder Systemeinstellungen verändert.
    /// </summary>
    public static class SelfTest
    {
        public sealed class Check
        {
            public string Name;
            public bool Passed;
            public bool InfoOnly;
            public string Detail = "";
        }

        public static List<Check> Run()
        {
            List<Check> list = new List<Check>();
            Do(list, "Katalog: 82 Tweaks, eindeutige IDs, Beschreibungen", CheckCatalog);
            Do(list, "Katalog: gefährliche Tweaks sind nie in Profilen", CheckDangerousNotInPresets);
            Do(list, "Umgebung: Windows-Version und Rechte", CheckEnvironment);
            Do(list, "Systemdaten: CPU/RAM/Prozesse (echte Messwerte)", CheckMonitor);
            Do(list, "Prozesse: Liste, eigener Prozess, Schutz kritischer Prozesse", CheckProcesses);
            Do(list, "Dienste: Liste, Starttypen, Schutzliste", CheckServices);
            Do(list, "Autostart: Einträge lesbar", CheckStartup);
            Do(list, "Systeminformationen (WMI)", CheckSystemInfo);
            Do(list, "Registry: Sichern und Wiederherstellen", CheckRegistry);
            Do(list, "Tweak-Engine: Anwenden → Rückgängig (Test-Tweak)", CheckEngineRoundTrip);
            Do(list, "Tweak-Engine: echter Katalog-Tweak „fileext“ Anwenden → Rückgängig", CheckRealTweakRoundTrip);
            Do(list, "Bereinigung: Löschschutz für Systemordner", CheckCleanupSafety);
            Do(list, "Energiepläne (powercfg)", CheckPowerCfg);
            Do(list, "Geplante Aufgaben (schtasks)", CheckTasks);
            Do(list, "Netzwerktest (Loopback-Ping)", CheckNetwork);
            Do(list, "MonitorHub: Messschleife liefert Daten", CheckHub);
            return list;
        }

        public static int RunAndWriteReport(string path)
        {
            List<Check> results;
            try { results = Run(); }
            catch (Exception ex) { results = new List<Check> { new Check { Name = "Selbsttest abgestürzt", Passed = false, Detail = ex.ToString() } }; }
            StringBuilder sb = new StringBuilder();
            sb.AppendLine("shoy Selbsttest   " + DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + "   " + Environment.OSVersion);
            foreach (Check c in results)
                sb.AppendLine((c.InfoOnly ? "[INFO] " : (c.Passed ? "[PASS] " : "[FAIL] ")) + c.Name + (c.Detail.Length > 0 ? "  --  " + c.Detail : ""));
            int fails = results.Count(c => !c.Passed && !c.InfoOnly);
            sb.AppendLine(fails == 0 ? "ERGEBNIS: BESTANDEN" : "ERGEBNIS: " + fails + " FEHLER");
            try { File.WriteAllText(path, sb.ToString(), Encoding.UTF8); } catch (Exception) { }
            return fails == 0 ? 0 : 1;
        }

        private static void Do(List<Check> list, string name, Func<string> test)
        {
            Check c = new Check { Name = name };
            try
            {
                string detail = test();
                c.Passed = true; c.Detail = detail ?? "";
                if (c.Detail.StartsWith("INFO:", StringComparison.Ordinal)) { c.InfoOnly = true; c.Detail = c.Detail.Substring(5).Trim(); }
            }
            catch (Exception ex) { c.Passed = false; c.Detail = ex.GetType().Name + ": " + ex.Message; }
            list.Add(c);
        }

        private static void Assert(bool condition, string message) { if (!condition) throw new Exception(message); }

        // ------------------------------------------------------------------------------------------------------------
        private static string CheckCatalog()
        {
            var all = TweakCatalog.All;
            Assert(all.Count == 82, "Erwartet 82 Tweaks, gefunden: " + all.Count);
            Assert(all.Select(t => t.Id).Distinct(StringComparer.OrdinalIgnoreCase).Count() == 82, "IDs nicht eindeutig");
            foreach (Tweak t in all)
            {
                Assert(!string.IsNullOrWhiteSpace(t.Name) && !string.IsNullOrWhiteSpace(t.Description), t.Id + ": Name/Beschreibung fehlt");
                Assert(t.Ops.Count > 0, t.Id + ": keine Operationen");
                Assert(t.DescribeChanges().Any(), t.Id + ": keine Änderungsbeschreibung");
            }
            return "82 Tweaks, " + all.Count(t => t.Risk == TweakRisk.Dangerous) + " als gefährlich gesperrt";
        }

        private static string CheckDangerousNotInPresets()
        {
            foreach (Tweak t in TweakCatalog.All.Where(x => x.Risk == TweakRisk.Dangerous))
                Assert(t.Presets.Count == 0, t.Id + " ist gefährlich, steht aber in einem Profil");
            return "ok";
        }

        private static string CheckEnvironment()
        {
            return "INFO: " + Environment.OSVersion + ", Administrator=" + SystemEnvironment.IsAdministrator() + ", 64-Bit=" + Environment.Is64BitProcess;
        }

        private static string CheckMonitor()
        {
            SystemMonitor m = new SystemMonitor();
            m.Sample(false);
            Thread.Sleep(700);
            SystemSnapshot s = m.Sample(true);
            Assert(s.RamTotalGb > 0.5, "RAM-Gesamtgröße nicht lesbar");
            Assert(s.CpuPercent >= 0 && s.CpuPercent <= 100, "CPU-Wert außerhalb 0–100");
            Assert(s.ProcessCount > 5, "Prozessanzahl nicht lesbar");
            Assert(s.Uptime.TotalSeconds > 1, "Laufzeit nicht lesbar");
            Assert(s.Drives.Count > 0, "Keine Laufwerke gefunden");
            m.RefreshSlowCounters();
            return "CPU " + s.CpuPercent.ToString("0") + " %, RAM " + s.RamUsedGb.ToString("0.0") + "/" + s.RamTotalGb.ToString("0.0") + " GB, " + s.ProcessCount + " Prozesse";
        }

        private static string CheckProcesses()
        {
            ProcessService ps = new ProcessService();
            ps.Sample();
            Thread.Sleep(600);
            List<ProcessSample> list = ps.Sample();
            Assert(list.Count > 10, "Zu wenige Prozesse: " + list.Count);
            int me = System.Diagnostics.Process.GetCurrentProcess().Id;
            ProcessSample self = list.FirstOrDefault(p => p.Pid == me);
            Assert(self != null, "Eigener Prozess fehlt in der Liste");
            Assert(self.WorkingSet > 1024 * 1024, "Speicherwert des eigenen Prozesses fehlt");
            Assert(ProcessProtection.Evaluate("lsass", 700).Level == ProtectionLevel.Critical, "lsass nicht geschützt");
            Assert(ProcessProtection.Evaluate("csrss", 600).Level == ProtectionLevel.Critical, "csrss nicht geschützt");
            Assert(ProcessProtection.Evaluate("svchost", 1200).Level == ProtectionLevel.Critical, "svchost nicht geschützt");
            Assert(ProcessProtection.Evaluate("explorer", 1300).Level == ProtectionLevel.Caution, "explorer nicht als Vorsicht eingestuft");
            Assert(ProcessProtection.Evaluate("notepad", 1400).Level == ProtectionLevel.None, "notepad fälschlich geschützt");
            ProcessSample lsass = list.FirstOrDefault(p => p.Name.Equals("lsass", StringComparison.OrdinalIgnoreCase));
            if (lsass != null)
            {
                string msg;
                Assert(!ProcessService.Kill(lsass.Pid, false, out msg), "Beenden von lsass wurde NICHT verweigert!");
            }
            Assert(!ProcessService.Kill(me, false, out string m2), "Beenden von shoy selbst wurde nicht verweigert");
            return list.Count + " Prozesse gelesen, Schutz für lsass/csrss/svchost/shoy bestätigt";
        }

        private static string CheckServices()
        {
            List<ServiceEntry> list = WindowsServiceManager.List();
            Assert(list.Count > 20, "Zu wenige Dienste: " + list.Count);
            ServiceEntry ev = list.FirstOrDefault(s => s.Name == "EventLog");
            Assert(ev != null, "Dienst EventLog fehlt");
            Assert(ev.IsProtected, "EventLog sollte geschützt sein");
            string msg;
            Assert(!WindowsServiceManager.Stop("RpcSs", out msg), "Stoppen von RpcSs wurde nicht verweigert");
            Assert(!WindowsServiceManager.SetStartType("EventLog", ServiceStartType.Disabled, out msg), "Deaktivieren von EventLog wurde nicht verweigert");
            Assert(ServiceControl.GetStart("EventLog").HasValue, "Starttyp von EventLog nicht lesbar");
            return list.Count + " Dienste, " + list.Count(s => s.Status == "Läuft") + " laufen";
        }

        private static string CheckStartup()
        {
            List<StartupEntry> list = StartupManager.GetAll();
            return "INFO: " + list.Count + " Autostart-Einträge gelesen";
        }

        private static string CheckSystemInfo()
        {
            StaticSystemInfo i = SystemInfoService.GetSummary();
            Assert(i.CpuName != "–" && i.CpuName.Length > 2, "CPU-Name nicht lesbar");
            Assert(i.OsName != "–", "Windows-Name nicht lesbar");
            List<InfoSection> secs = SystemInfoService.GetAll();
            Assert(secs.Count >= 4, "Zu wenige Informationsbereiche");
            return i.CpuName + " | " + i.OsName + " | GPU: " + i.GpuName;
        }

        private static string CheckRegistry()
        {
            const string key = @"HKCU\Software\shoy_selftest\reg";
            try
            {
                Reg.DeleteKeyTree(@"HKCU\Software\shoy_selftest");
                Reg.SetDword(key, "A", 5);
                Reg.SetString(key, "B", "hallo");
                Reg.SetValue(key, "C", new byte[] { 1, 2, 3 }, RegKind.Binary);
                string a = Reg.Snapshot(key, "A"), b = Reg.Snapshot(key, "B"), c = Reg.Snapshot(key, "C"), d = Reg.Snapshot(key, "D");
                Assert(d == "-", "Nicht vorhandener Wert müsste '-' liefern");
                Reg.SetDword(key, "A", 9); Reg.SetString(key, "B", "x"); Reg.SetValue(key, "C", new byte[] { 9 }, RegKind.Binary); Reg.SetDword(key, "D", 1);
                Reg.RestoreSnapshot(key, "A", a); Reg.RestoreSnapshot(key, "B", b); Reg.RestoreSnapshot(key, "C", c); Reg.RestoreSnapshot(key, "D", d);
                Assert(Reg.GetInt(key, "A") == 5, "DWORD nicht wiederhergestellt");
                Assert(Reg.GetString(key, "B") == "hallo", "String nicht wiederhergestellt");
                Assert(((byte[])Reg.GetValue(key, "C")).SequenceEqual(new byte[] { 1, 2, 3 }), "Binärwert nicht wiederhergestellt");
                Assert(Reg.GetValue(key, "D") == null, "Neu angelegter Wert wurde nicht entfernt");
                Reg.SetDword(key, "Neg", -1);
                Assert(Reg.Snapshot(key, "Neg") == "D:-1", "0xFFFFFFFF Snapshot falsch");
                return "DWORD, String, Binär, nicht vorhanden, -1: ok";
            }
            finally { Reg.DeleteKeyTree(@"HKCU\Software\shoy_selftest"); }
        }

        private static TweakEngine TempEngine(out string dir)
        {
            dir = Path.Combine(Path.GetTempPath(), "shoy_selftest_" + Guid.NewGuid().ToString("N").Substring(0, 8));
            return new TweakEngine(new TweakContext { LaptopOverride = false }, new TweakStateStore(dir));
        }

        private static string CheckEngineRoundTrip()
        {
            const string root = @"HKCU\Software\shoy_selftest";
            string dir = null;
            try
            {
                Reg.DeleteKeyTree(root);
                Reg.SetDword(root + @"\k", "Existing", 7);
                TweakEngine engine = TempEngine(out dir);
                RegValueOp keyOp = new RegValueOp(root + @"\created\sub", "", "x", RegKind.String, null) { UndoDeleteKeyPath = root + @"\created" };
                Tweak t = new Tweak("selftest", TweakCategory.Basics, "Selbsttest", "Testtweak")
                    .Dword(root + @"\k", "Existing", 1, 99)
                    .Dword(root + @"\k", "Fresh", 2, null)
                    .Str(root + @"\k", "Text", "neu", null)
                    .Add(keyOp);
                Assert(engine.GetStatus(t) == TweakStatus.Inactive, "Ausgangsstatus müsste Inaktiv sein");
                TweakResult r = engine.Apply(t);
                Assert(r.Success && r.Applied == 4, "Anwenden fehlgeschlagen: " + r.Summary);
                Assert(Reg.GetInt(root + @"\k", "Existing") == 1 && Reg.GetInt(root + @"\k", "Fresh") == 2, "Werte nicht gesetzt");
                Assert(engine.GetStatus(t) == TweakStatus.Active, "Status müsste Aktiv sein");
                engine.Apply(t);   // zweites Anwenden darf den Originalzustand nicht überschreiben
                TweakResult u = engine.Undo(t);
                Assert(u.Success, "Rückgängig fehlgeschlagen");
                Assert(Reg.GetInt(root + @"\k", "Existing") == 7, "Originalwert (7) nicht wiederhergestellt – es wurde der Windows-Default 99 verwendet oder gar nichts");
                Assert(Reg.GetValue(root + @"\k", "Fresh") == null, "Neu angelegter Wert nicht entfernt");
                Assert(Reg.GetValue(root + @"\k", "Text") == null, "Neu angelegter String nicht entfernt");
                Assert(!Reg.KeyExists(root + @"\created"), "Neu angelegter Schlüssel nicht entfernt");
                Assert(engine.GetStatus(t) == TweakStatus.Inactive, "Status nach Rückgängig müsste Inaktiv sein");
                return "Originalwert 7 wiederhergestellt, neue Werte/Schlüssel entfernt, 2× Anwenden sicher";
            }
            finally
            {
                Reg.DeleteKeyTree(root);
                try { if (dir != null && Directory.Exists(dir)) Directory.Delete(dir, true); } catch (Exception) { }
            }
        }

        private static string CheckRealTweakRoundTrip()
        {
            const string adv = @"HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced";
            string dir = null;
            string before = Reg.Snapshot(adv, "HideFileExt");
            try
            {
                TweakEngine engine = TempEngine(out dir);
                Tweak t = TweakCatalog.ById("fileext");
                TweakResult r = engine.Apply(t);
                Assert(r.Success, "Anwenden: " + r.Summary);
                Assert(Reg.GetInt(adv, "HideFileExt") == 0, "HideFileExt nicht 0");
                TweakResult u = engine.Undo(t);
                Assert(u.Success, "Rückgängig: " + u.Summary);
                Assert(Reg.Snapshot(adv, "HideFileExt") == before, "Ursprungszustand nicht wiederhergestellt (" + before + " → " + Reg.Snapshot(adv, "HideFileExt") + ")");
                return "HideFileExt: " + before + " → 0 → " + before;
            }
            finally
            {
                try { Reg.RestoreSnapshot(adv, "HideFileExt", before); } catch (Exception) { }
                try { if (dir != null && Directory.Exists(dir)) Directory.Delete(dir, true); } catch (Exception) { }
            }
        }

        private static string CheckCleanupSafety()
        {
            Assert(!CleanupService.IsAllowed(@"C:\"), "Laufwerkswurzel erlaubt!");
            Assert(!CleanupService.IsAllowed(Environment.GetEnvironmentVariable("SystemRoot")), "Windows-Ordner erlaubt!");
            Assert(!CleanupService.IsAllowed(Environment.GetEnvironmentVariable("SystemRoot") + @"\System32"), "System32 erlaubt!");
            Assert(!CleanupService.IsAllowed(Environment.GetEnvironmentVariable("USERPROFILE")), "Benutzerordner erlaubt!");
            Assert(CleanupService.CleanDirectoryContents(@"C:\Windows") == 0, "Windows-Ordner wurde bereinigt!");
            string t = Path.Combine(Path.GetTempPath(), "shoy_clean_" + Guid.NewGuid().ToString("N").Substring(0, 6));
            Directory.CreateDirectory(Path.Combine(t, "sub"));
            File.WriteAllText(Path.Combine(t, "a.txt"), "12345");
            File.WriteAllText(Path.Combine(t, "sub", "b.txt"), "123");
            Assert(CleanupService.IsAllowed(t), "Unterordner von %TEMP% müsste erlaubt sein");
            long freed = CleanupService.CleanDirectoryContents(t);
            Assert(freed == 8, "Erwartet 8 Bytes freigegeben, war " + freed);
            Assert(Directory.GetFiles(t, "*", SearchOption.AllDirectories).Length == 0, "Dateien nicht gelöscht");
            Directory.Delete(t, true);
            return "System-/Benutzerordner abgelehnt, Temp-Test (8 Bytes) bereinigt";
        }

        private static string CheckPowerCfg()
        {
            var plans = PowerCfg.List();
            return "INFO: " + plans.Count + " Pläne, aktiv: " + (plans.FirstOrDefault(p => p.IsActive) != null ? plans.First(p => p.IsActive).Name : "?");
        }

        private static string CheckTasks()
        {
            var all = ScheduledTaskControl.ListAll(true);
            Assert(all.Count > 0, "Keine geplanten Aufgaben gelesen");
            string probe = all.FirstOrDefault(a => a.StartsWith(@"\Microsoft\Windows\", StringComparison.OrdinalIgnoreCase));
            bool? en = probe == null ? (bool?)null : ScheduledTaskControl.IsEnabled(probe);
            return "INFO: " + all.Count + " Aufgaben; Statusprobe " + probe + " = " + (en.HasValue ? en.Value.ToString() : "nicht lesbar");
        }

        private static string CheckNetwork()
        {
            NetworkTestResult r = NetworkTester.Run("127.0.0.1", 3, CancellationToken.None);
            Assert(r.Sent == 3 && r.Received >= 2, "Loopback-Ping fehlgeschlagen (" + r.Received + "/" + r.Sent + ")");
            return "Loopback " + r.Received + "/" + r.Sent + ", " + r.AvgMs.ToString("0.0") + " ms";
        }

        private static string CheckHub()
        {
            MonitorHub hub = new MonitorHub();
            int count = 0;
            hub.Updated += s => Interlocked.Increment(ref count);
            hub.Start(250);
            Thread.Sleep(1500);
            hub.Stop();
            Assert(count >= 3, "Zu wenige Messungen: " + count);
            Assert(hub.Last != null && hub.Last.RamTotalGb > 0, "Keine Daten im Hub");
            return count + " Messungen in 1,5 s";
        }
    }
}
