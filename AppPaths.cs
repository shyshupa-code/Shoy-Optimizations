using System;
using System.IO;

namespace Shoy.Core.Infrastructure
{
    /// <summary>
    /// Zentrale Ablageorte. Der Stammordner entspricht dem der alten PowerShell-Version
    /// (%SystemDrive%\shoy), damit vorhandene Einstellungen, Logs und Sicherungen erhalten bleiben.
    /// </summary>
    public static class AppPaths
    {
        private static string _root;

        public static string Root
        {
            get
            {
                if (_root == null)
                {
                    string drive = Environment.GetEnvironmentVariable("SystemDrive");
                    if (string.IsNullOrEmpty(drive)) drive = "C:";
                    _root = Path.Combine(drive + "\\", "shoy");
                }
                return _root;
            }
        }

        /// <summary>Nur für Tests: anderen Stammordner verwenden.</summary>
        public static void OverrideRoot(string root) { _root = root; }

        public static string LogDir { get { return Path.Combine(Root, "logs"); } }
        public static string StateDir { get { return Path.Combine(Root, "state"); } }
        public static string LegacyBackupDir { get { return Path.Combine(Root, "backup"); } }
        public static string SettingsFile { get { return Path.Combine(Root, "settings.json"); } }
        public static string JournalDir { get { return Path.Combine(Root, "journal"); } }

        public static void EnsureDirectories()
        {
            try
            {
                Directory.CreateDirectory(Root);
                Directory.CreateDirectory(LogDir);
                Directory.CreateDirectory(StateDir);
                Directory.CreateDirectory(JournalDir);
            }
            catch (Exception)
            {
                // Wird beim ersten Schreibzugriff erneut versucht und dort protokolliert.
            }
        }
    }
}
