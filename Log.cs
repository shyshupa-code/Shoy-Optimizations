using System;
using System.IO;
using System.Text;

namespace Shoy.Core.Infrastructure
{
    /// <summary>Einfaches, threadsicheres Dateilog (%SystemDrive%\shoy\logs\shoy_yyyyMMdd.log) mit UI-Ereignis.</summary>
    public static class Log
    {
        private static readonly object Gate = new object();

        /// <summary>Wird für jede geschriebene Zeile ausgelöst (ggf. aus einem Hintergrundthread).</summary>
        public static event Action<string> LineWritten;

        public static void Info(string message) { Write("INFO ", message); }
        public static void Warn(string message) { Write("WARN ", message); }
        public static void Error(string message) { Write("ERROR", message); }

        public static void Error(string message, Exception ex)
        {
            Write("ERROR", message + " :: " + (ex == null ? "" : ex.GetType().Name + ": " + ex.Message));
            if (ex != null && ex.StackTrace != null) WriteFileOnly(ex.StackTrace);
        }

        private static void Write(string level, string message)
        {
            string line = DateTime.Now.ToString("HH:mm:ss") + " [" + level + "] " + message;
            WriteFileOnly(line);
            Action<string> handler = LineWritten;
            if (handler != null)
            {
                try { handler(line); } catch (Exception) { }
            }
        }

        private static void WriteFileOnly(string line)
        {
            try
            {
                lock (Gate)
                {
                    Directory.CreateDirectory(AppPaths.LogDir);
                    string file = Path.Combine(AppPaths.LogDir, "shoy_" + DateTime.Now.ToString("yyyyMMdd") + ".log");
                    File.AppendAllText(file, line + Environment.NewLine, Encoding.UTF8);
                }
            }
            catch (Exception)
            {
                // Logging darf die Anwendung niemals zum Absturz bringen.
            }
        }
    }
}
