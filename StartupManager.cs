using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;
using Shoy.Core.Infrastructure;

namespace Shoy.Core.Services
{
    public enum StartupSource { HkcuRun, HklmRun, HklmRun32, UserFolder, CommonFolder }

    public sealed class StartupEntry
    {
        public string Name { get; set; }
        public string Command { get; set; }
        public StartupSource Source { get; set; }
        public bool IsEnabled { get; set; }
        public string FilePath { get; set; }      // nur bei Startordner: Pfad der .lnk/.exe
        public string Publisher { get; set; }
        public string TargetExe { get; set; }

        public string SourceText
        {
            get
            {
                switch (Source)
                {
                    case StartupSource.HkcuRun: return "Registry (Benutzer)";
                    case StartupSource.HklmRun: return "Registry (alle Benutzer)";
                    case StartupSource.HklmRun32: return "Registry (32-Bit)";
                    case StartupSource.UserFolder: return "Startordner (Benutzer)";
                    default: return "Startordner (alle Benutzer)";
                }
            }
        }
    }

    /// <summary>
    /// Autostart-Verwaltung wie im Windows-Task-Manager: Einträge aus den Run-Schlüsseln und Startordnern,
    /// Aktivieren/Deaktivieren über StartupApproved (reversibel), Entfernen mit Sicherung.
    /// Nicht erfasst: geplante Aufgaben mit Anmelde-Trigger und Dienste (siehe Dienste-Seite).
    /// </summary>
    public static class StartupManager
    {
        private const string RunHkcu = @"HKCU\Software\Microsoft\Windows\CurrentVersion\Run";
        private const string RunHklm = @"HKLM\Software\Microsoft\Windows\CurrentVersion\Run";
        private const string RunHklm32 = @"HKLM\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run";
        private const string ApprovedHkcuRun = @"HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run";
        private const string ApprovedHklmRun = @"HKLM\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run";
        private const string ApprovedHklmRun32 = @"HKLM\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run32";
        private const string ApprovedHkcuFolder = @"HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder";
        private const string ApprovedHklmFolder = @"HKLM\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder";

        private static string RunKey(StartupSource s)
        {
            return s == StartupSource.HkcuRun ? RunHkcu : (s == StartupSource.HklmRun ? RunHklm : RunHklm32);
        }

        private static string ApprovedKey(StartupSource s)
        {
            switch (s)
            {
                case StartupSource.HkcuRun: return ApprovedHkcuRun;
                case StartupSource.HklmRun: return ApprovedHklmRun;
                case StartupSource.HklmRun32: return ApprovedHklmRun32;
                case StartupSource.UserFolder: return ApprovedHkcuFolder;
                default: return ApprovedHklmFolder;
            }
        }

        private static string UserFolder { get { return Environment.GetFolderPath(Environment.SpecialFolder.Startup); } }
        private static string CommonFolder { get { return Environment.GetFolderPath(Environment.SpecialFolder.CommonStartup); } }

        public static bool IsApprovedEnabled(StartupSource source, string valueName)
        {
            object v = Reg.GetValue(ApprovedKey(source), valueName);
            byte[] b = v as byte[];
            if (b == null || b.Length == 0) return true;
            return (b[0] & 1) == 0;   // 02/06 = aktiviert, 03 = deaktiviert
        }

        public static string ExtractExecutable(string command)
        {
            if (string.IsNullOrWhiteSpace(command)) return null;
            string c = Environment.ExpandEnvironmentVariables(command.Trim());
            Match q = Regex.Match(c, "^\"([^\"]+)\"");
            if (q.Success) return q.Groups[1].Value;
            Match e = Regex.Match(c, "^(.+?\\.(exe|bat|cmd|com|lnk))(\\s|$)", RegexOptions.IgnoreCase);
            if (e.Success) return e.Groups[1].Value;
            return c.Split(' ')[0];
        }

        private static string PublisherOf(string exe)
        {
            try
            {
                if (!string.IsNullOrEmpty(exe) && File.Exists(exe))
                {
                    FileVersionInfo fvi = FileVersionInfo.GetVersionInfo(exe);
                    return string.IsNullOrWhiteSpace(fvi.CompanyName) ? "" : fvi.CompanyName.Trim();
                }
            }
            catch (Exception) { }
            return "";
        }

        public static List<StartupEntry> GetAll()
        {
            List<StartupEntry> list = new List<StartupEntry>();
            foreach (StartupSource s in new[] { StartupSource.HkcuRun, StartupSource.HklmRun, StartupSource.HklmRun32 })
            {
                foreach (string name in Reg.ValueNames(RunKey(s)))
                {
                    if (name.Length == 0) continue;
                    string cmd = Reg.GetString(RunKey(s), name) ?? "";
                    string exe = ExtractExecutable(cmd);
                    list.Add(new StartupEntry { Name = name, Command = cmd, Source = s, IsEnabled = IsApprovedEnabled(s, name), TargetExe = exe, Publisher = PublisherOf(exe) });
                }
            }
            foreach (var pair in new[] { new KeyValuePair<StartupSource, string>(StartupSource.UserFolder, UserFolder), new KeyValuePair<StartupSource, string>(StartupSource.CommonFolder, CommonFolder) })
            {
                try
                {
                    if (string.IsNullOrEmpty(pair.Value) || !Directory.Exists(pair.Value)) continue;
                    foreach (string f in Directory.GetFiles(pair.Value))
                    {
                        string file = Path.GetFileName(f);
                        if (file.Equals("desktop.ini", StringComparison.OrdinalIgnoreCase)) continue;
                        list.Add(new StartupEntry
                        {
                            Name = file, Command = f, Source = pair.Key, FilePath = f,
                            IsEnabled = IsApprovedEnabled(pair.Key, file), TargetExe = f, Publisher = ""
                        });
                    }
                }
                catch (Exception ex) { Log.Warn("Startordner nicht lesbar: " + ex.Message); }
            }
            return list.OrderBy(e => e.Name, StringComparer.OrdinalIgnoreCase).ToList();
        }

        public static bool SetEnabled(StartupEntry e, bool enabled)
        {
            try
            {
                byte[] data = new byte[12];
                if (enabled) data[0] = 2;
                else
                {
                    data[0] = 3;
                    BitConverter.GetBytes(DateTime.UtcNow.ToFileTimeUtc()).CopyTo(data, 4);
                }
                string valueName = e.Source == StartupSource.UserFolder || e.Source == StartupSource.CommonFolder ? Path.GetFileName(e.FilePath) : e.Name;
                Reg.SetValue(ApprovedKey(e.Source), valueName, data, RegKind.Binary);
                e.IsEnabled = enabled;
                Log.Info("Autostart " + (enabled ? "aktiviert" : "deaktiviert") + ": " + e.Name);
                return true;
            }
            catch (Exception ex)
            {
                Log.Warn("Autostart-Status nicht änderbar: " + ex.Message);
                return false;
            }
        }

        private static string BackupFolder { get { return Path.Combine(AppPaths.JournalDir, "startup_folder"); } }

        /// <summary>Entfernt den Eintrag und liefert eine Sicherungszeichenfolge zum Wiederherstellen (null bei Fehler).</summary>
        public static string Remove(StartupEntry e)
        {
            try
            {
                if (e.Source == StartupSource.UserFolder || e.Source == StartupSource.CommonFolder)
                {
                    Directory.CreateDirectory(BackupFolder);
                    string dest = Path.Combine(BackupFolder, (e.Source == StartupSource.UserFolder ? "user_" : "common_") + Guid.NewGuid().ToString("N").Substring(0, 6) + "_" + Path.GetFileName(e.FilePath));
                    File.Move(e.FilePath, dest);
                    return "F|" + (int)e.Source + "|" + e.FilePath + "|" + dest;
                }
                string snap = Reg.Snapshot(RunKey(e.Source), e.Name);
                if (snap == "-") return null;
                string approved = Reg.Snapshot(ApprovedKey(e.Source), e.Name);
                Reg.DeleteValue(RunKey(e.Source), e.Name);
                Reg.DeleteValue(ApprovedKey(e.Source), e.Name);
                return "R|" + (int)e.Source + "|" + e.Name + "|" + Convert.ToBase64String(System.Text.Encoding.UTF8.GetBytes(snap)) + "|" +
                       Convert.ToBase64String(System.Text.Encoding.UTF8.GetBytes(approved));
            }
            catch (Exception ex)
            {
                Log.Warn("Autostart-Eintrag nicht entfernbar (" + e.Name + "): " + ex.Message);
                return null;
            }
        }

        public static bool Restore(string serialized)
        {
            try
            {
                string[] f = serialized.Split('|');
                StartupSource src = (StartupSource)int.Parse(f[1]);
                if (f[0] == "F")
                {
                    if (!File.Exists(f[3])) return false;
                    Directory.CreateDirectory(Path.GetDirectoryName(f[2]));
                    File.Move(f[3], f[2]);
                    return true;
                }
                string snap = System.Text.Encoding.UTF8.GetString(Convert.FromBase64String(f[3]));
                string approved = f.Length > 4 ? System.Text.Encoding.UTF8.GetString(Convert.FromBase64String(f[4])) : "-";
                Reg.RestoreSnapshot(RunKey(src), f[2], snap);
                if (approved != "-") Reg.RestoreSnapshot(ApprovedKey(src), f[2], approved);
                return true;
            }
            catch (Exception ex)
            {
                Log.Warn("Autostart-Eintrag nicht wiederherstellbar: " + ex.Message);
                return false;
            }
        }

        // ---- Sicherungsliste für Einträge, die der Benutzer im Autostart-Bereich löscht --------------------------------
        private static string JournalFile { get { return Path.Combine(AppPaths.JournalDir, "startup_removed.txt"); } }

        public static void JournalAdd(string serialized)
        {
            try { Directory.CreateDirectory(AppPaths.JournalDir); File.AppendAllLines(JournalFile, new[] { serialized }); } catch (Exception) { }
        }

        public static List<string> JournalList()
        {
            try { return File.Exists(JournalFile) ? File.ReadAllLines(JournalFile).Where(s => s.Length > 0).ToList() : new List<string>(); }
            catch (Exception) { return new List<string>(); }
        }

        public static void JournalRemove(string serialized)
        {
            try { File.WriteAllLines(JournalFile, JournalList().Where(s => s != serialized)); } catch (Exception) { }
        }

        public static string DescribeSerialized(string s)
        {
            string[] f = s.Split('|');
            if (f.Length < 3) return s;
            return f[0] == "F" ? Path.GetFileName(f[2]) + " (Startordner)" : f[2] + " (Registry)";
        }
    }
}
