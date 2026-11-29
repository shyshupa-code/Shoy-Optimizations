using System;
using System.Diagnostics;
using System.Threading.Tasks;

namespace Shoy.Core.Infrastructure
{
    public sealed class RunResult
    {
        public bool Started;
        public bool TimedOut;
        public int ExitCode = -1;
        public string Output = "";
        public string Error = "";
        public bool Ok { get { return Started && !TimedOut && ExitCode == 0; } }
    }

    /// <summary>Startet Konsolenprogramme ohne sichtbares Fenster und mit Zeitlimit (nichts kann die UI blockieren).</summary>
    public static class ProcessRunner
    {
        public static RunResult Run(string exe, string arguments, int timeoutMs = 20000, System.Text.Encoding outputEncoding = null)
        {
            RunResult result = new RunResult();
            try
            {
                ProcessStartInfo psi = new ProcessStartInfo(exe, arguments ?? "");
                psi.UseShellExecute = false;
                psi.RedirectStandardOutput = true;
                psi.RedirectStandardError = true;
                psi.CreateNoWindow = true;
                if (outputEncoding != null) { psi.StandardOutputEncoding = outputEncoding; psi.StandardErrorEncoding = outputEncoding; }
                using (Process p = Process.Start(psi))
                {
                    if (p == null) return result;
                    result.Started = true;
                    Task<string> so = p.StandardOutput.ReadToEndAsync();
                    Task<string> se = p.StandardError.ReadToEndAsync();
                    if (!p.WaitForExit(timeoutMs))
                    {
                        result.TimedOut = true;
                        try { p.Kill(true); } catch (Exception) { }
                        return result;
                    }
                    p.WaitForExit();
                    result.ExitCode = p.ExitCode;
                    result.Output = so.Result ?? "";
                    result.Error = se.Result ?? "";
                }
            }
            catch (Exception ex)
            {
                Log.Warn("Programmstart fehlgeschlagen: " + exe + " (" + ex.Message + ")");
            }
            return result;
        }

        /// <summary>PowerShell versteckt ausführen (nur dort, wo es keine native .NET-Alternative gibt, z. B. Appx). Das Skript wird Base64-kodiert übergeben, es gibt also keine Quoting-Probleme.</summary>
        public static RunResult RunPowerShell(string script, int timeoutMs = 120000)
        {
            string encoded = Convert.ToBase64String(System.Text.Encoding.Unicode.GetBytes("[Console]::OutputEncoding = [System.Text.Encoding]::UTF8; " + script));
            string args = "-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -EncodedCommand " + encoded;
            return Run("powershell.exe", args, timeoutMs, System.Text.Encoding.UTF8);
        }
    }
}
