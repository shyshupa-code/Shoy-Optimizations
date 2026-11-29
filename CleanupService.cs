using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading;
using Shoy.Core.Infrastructure;

namespace Shoy.Core.Services
{
    public sealed class CleanupCategory
    {
        public string Id { get; set; }
        public string Name { get; set; }
        public string Description { get; set; }
        public List<string> Paths { get; set; }
        public string FilePattern { get; set; }          // nur Dateien mit diesem Muster direkt im Pfad (z. B. thumbcache_*.db)
        public bool StopsUpdateService { get; set; }
        public bool IsRecycleBin { get; set; }
        public bool SelectedByDefault { get; set; }

        public CleanupCategory() { Paths = new List<string>(); }
    }

    /// <summary>Bereinigt ausschließlich Zwischenspeicher und temporäre Dateien. Es werden keine Systemdateien und keine Benutzerdokumente gelöscht.</summary>
    public static class CleanupService
    {
        private static string Env(string n) { return Environment.GetEnvironmentVariable(n) ?? ""; }

        public static List<CleanupCategory> Categories()
        {
            string la = Env("LOCALAPPDATA"), sr = Env("SystemRoot"), pd = Env("ProgramData");
            return new List<CleanupCategory>
            {
                new CleanupCategory { Id = "usertemp", Name = "Temporäre Dateien (Benutzer)", Description = "Inhalt von %TEMP%. Dateien in Benutzung werden übersprungen.", SelectedByDefault = true,
                    Paths = { Path.GetTempPath() } },
                new CleanupCategory { Id = "wintemp", Name = "Temporäre Dateien (Windows)", Description = "Inhalt von C:\\Windows\\Temp.", SelectedByDefault = true,
                    Paths = { Path.Combine(sr, "Temp") } },
                new CleanupCategory { Id = "wucache", Name = "Windows-Update-Downloadcache", Description = "Bereits heruntergeladene Update-Dateien. Der Update-Dienst wird kurz gestoppt und danach wieder gestartet.", SelectedByDefault = false, StopsUpdateService = true,
                    Paths = { Path.Combine(sr, @"SoftwareDistribution\Download") } },
                new CleanupCategory { Id = "dodl", Name = "Übermittlungsoptimierung (Cache)", Description = "Zwischengespeicherte Update-Pakete für die Weitergabe an andere PCs.", SelectedByDefault = false,
                    Paths = { Path.Combine(sr, @"ServiceProfiles\NetworkService\AppData\Local\Microsoft\Windows\DeliveryOptimization\Cache") } },
                new CleanupCategory { Id = "thumbs", Name = "Miniaturansicht-Cache", Description = "Windows erstellt die Vorschaubilder bei Bedarf neu.", SelectedByDefault = true, FilePattern = "thumbcache_*.db",
                    Paths = { Path.Combine(la, @"Microsoft\Windows\Explorer") } },
                new CleanupCategory { Id = "shader", Name = "Shader-Caches (DirectX, NVIDIA, AMD)", Description = "Werden beim nächsten Spielstart neu aufgebaut. Der erste Start kann kurz ruckeln.", SelectedByDefault = false,
                    Paths = { Path.Combine(la, "D3DSCache"), Path.Combine(la, @"NVIDIA\DXCache"), Path.Combine(la, @"NVIDIA\GLCache"), Path.Combine(la, @"AMD\DxCache") } },
                new CleanupCategory { Id = "wer", Name = "Fehlerberichte", Description = "Archivierte und wartende Windows-Fehlerberichte.", SelectedByDefault = true,
                    Paths = { Path.Combine(pd, @"Microsoft\Windows\WER\ReportArchive"), Path.Combine(pd, @"Microsoft\Windows\WER\ReportQueue") } },
                new CleanupCategory { Id = "dumps", Name = "Absturzabbilder (Benutzer)", Description = "Speicherabbilder abgestürzter Programme aus %LOCALAPPDATA%\\CrashDumps.", SelectedByDefault = false,
                    Paths = { Path.Combine(la, "CrashDumps") } },
                new CleanupCategory { Id = "recycle", Name = "Papierkorb", Description = "Leert den Papierkorb aller Laufwerke. Das kann nicht rückgängig gemacht werden.", SelectedByDefault = false, IsRecycleBin = true }
            };
        }

        public static long Scan(CleanupCategory c, CancellationToken ct)
        {
            if (c.IsRecycleBin)
            {
                try
                {
                    NativeMethods.ShQueryRbInfo info = new NativeMethods.ShQueryRbInfo();
                    info.cbSize = (uint)Marshal.SizeOf(typeof(NativeMethods.ShQueryRbInfo));
                    return NativeMethods.SHQueryRecycleBin(null, ref info) == 0 ? info.i64Size : 0;
                }
                catch (Exception) { return 0; }
            }
            long total = 0;
            foreach (string p in c.Paths)
            {
                if (ct.IsCancellationRequested) break;
                total += c.FilePattern != null ? FilesSize(p, c.FilePattern) : DirectorySize(p, ct);
            }
            return total;
        }

        public static long Clean(CleanupCategory c)
        {
            if (c.IsRecycleBin)
            {
                long before = Scan(c, CancellationToken.None);
                try { NativeMethods.SHEmptyRecycleBin(IntPtr.Zero, null, 7); } catch (Exception) { }
                return before;
            }
            bool wasRunning = false;
            if (c.StopsUpdateService)
            {
                var st = ServiceControl.GetStatus("wuauserv");
                wasRunning = st.HasValue && st.Value == System.ServiceProcess.ServiceControllerStatus.Running;
                if (wasRunning) ServiceControl.Stop("wuauserv");
            }
            long freed = 0;
            try
            {
                foreach (string p in c.Paths)
                {
                    freed += c.FilePattern != null ? DeleteFiles(p, c.FilePattern) : CleanDirectoryContents(p);
                }
            }
            finally
            {
                if (wasRunning) ServiceControl.Start("wuauserv");
            }
            Log.Info("Bereinigung '" + c.Name + "': " + FormatBytes(freed) + " freigegeben");
            return freed;
        }

        private static string Norm(string p)
        {
            try { return Path.GetFullPath(p).TrimEnd('\\'); } catch (Exception) { return null; }
        }

        /// <summary>
        /// Sicherheitsnetz: Gelöscht wird nur innerhalb der bekannten Cache- und Temp-Ordner (Positivliste aus den Kategorien).
        /// Laufwerkswurzeln, Windows-, Programm- und Benutzerordner sind dadurch nie betroffen.
        /// </summary>
        public static bool IsAllowed(string path)
        {
            string full = Norm(path);
            if (string.IsNullOrWhiteSpace(full) || full.Length < 10) return false;
            string root = Path.GetPathRoot(full);
            if (root != null && root.TrimEnd('\\').Equals(full, StringComparison.OrdinalIgnoreCase)) return false;
            foreach (CleanupCategory c in Categories())
            {
                foreach (string allowed in c.Paths)
                {
                    string a = Norm(allowed);
                    if (a == null || a.Length < 10) continue;
                    if (full.Equals(a, StringComparison.OrdinalIgnoreCase) || full.StartsWith(a + "\\", StringComparison.OrdinalIgnoreCase)) return true;
                }
            }
            return false;
        }

        public static long DirectorySize(string path, CancellationToken ct)
        {
            long total = 0;
            try
            {
                if (!Directory.Exists(path)) return 0;
                DirectoryInfo di = new DirectoryInfo(path);
                if ((di.Attributes & FileAttributes.ReparsePoint) != 0) return 0;
                foreach (FileInfo f in SafeFiles(di)) { if (ct.IsCancellationRequested) return total; try { total += f.Length; } catch (Exception) { } }
                foreach (DirectoryInfo d in SafeDirs(di)) { if (ct.IsCancellationRequested) return total; if ((d.Attributes & FileAttributes.ReparsePoint) != 0) continue; total += DirectorySize(d.FullName, ct); }
            }
            catch (Exception) { }
            return total;
        }

        private static IEnumerable<FileInfo> SafeFiles(DirectoryInfo d) { try { return d.GetFiles(); } catch (Exception) { return new FileInfo[0]; } }
        private static IEnumerable<DirectoryInfo> SafeDirs(DirectoryInfo d) { try { return d.GetDirectories(); } catch (Exception) { return new DirectoryInfo[0]; } }

        private static long FilesSize(string dir, string pattern)
        {
            long total = 0;
            try { if (Directory.Exists(dir)) foreach (string f in Directory.GetFiles(dir, pattern)) { try { total += new FileInfo(f).Length; } catch (Exception) { } } }
            catch (Exception) { }
            return total;
        }

        private static long DeleteFiles(string dir, string pattern)
        {
            long freed = 0;
            try
            {
                if (!Directory.Exists(dir)) return 0;
                foreach (string f in Directory.GetFiles(dir, pattern))
                {
                    try { long len = new FileInfo(f).Length; File.SetAttributes(f, FileAttributes.Normal); File.Delete(f); freed += len; } catch (Exception) { }
                }
            }
            catch (Exception) { }
            return freed;
        }

        /// <summary>Löscht den Inhalt eines Ordners (nicht den Ordner selbst). Verknüpfungen (Junctions) werden nie verfolgt. Gibt die freigegebenen Bytes zurück.</summary>
        public static long CleanDirectoryContents(string path)
        {
            if (!IsAllowed(path) || !Directory.Exists(path)) return 0;
            long freed = 0;
            DirectoryInfo di = new DirectoryInfo(path);
            if ((di.Attributes & FileAttributes.ReparsePoint) != 0) return 0;
            foreach (FileInfo f in SafeFiles(di))
            {
                try { long len = f.Length; f.Attributes = FileAttributes.Normal; f.Delete(); freed += len; } catch (Exception) { }
            }
            foreach (DirectoryInfo d in SafeDirs(di))
            {
                if ((d.Attributes & FileAttributes.ReparsePoint) != 0) continue;
                freed += CleanDirectoryContents(d.FullName);
                try { d.Delete(false); } catch (Exception) { }
            }
            return freed;
        }

        public static string FormatBytes(long bytes)
        {
            string[] units = { "B", "KB", "MB", "GB", "TB" };
            double v = bytes; int i = 0;
            while (v >= 1024 && i < units.Length - 1) { v /= 1024; i++; }
            return v.ToString(i == 0 ? "0" : "0.0") + " " + units[i];
        }
    }

    public sealed class FolderUsage
    {
        public string Name { get; set; }
        public string Path { get; set; }
        public long Bytes { get; set; }
        public bool IsFile { get; set; }
    }

    /// <summary>Speicherplatz-Analyse: Größe der Unterordner eines Ordners.</summary>
    public static class DiskAnalyzer
    {
        public static List<FolderUsage> Analyze(string root, CancellationToken ct)
        {
            List<FolderUsage> list = new List<FolderUsage>();
            try
            {
                DirectoryInfo di = new DirectoryInfo(root);
                foreach (DirectoryInfo d in di.GetDirectories())
                {
                    if (ct.IsCancellationRequested) break;
                    if ((d.Attributes & FileAttributes.ReparsePoint) != 0) continue;
                    list.Add(new FolderUsage { Name = d.Name, Path = d.FullName, Bytes = CleanupService.DirectorySize(d.FullName, ct) });
                }
                long files = 0;
                foreach (FileInfo f in di.GetFiles()) { try { files += f.Length; } catch (Exception) { } }
                if (files > 0) list.Add(new FolderUsage { Name = "(Dateien in diesem Ordner)", Path = root, Bytes = files, IsFile = true });
            }
            catch (Exception ex) { Log.Warn("Speicheranalyse: " + ex.Message); }
            return list.OrderByDescending(x => x.Bytes).ToList();
        }
    }
}
