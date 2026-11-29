using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.RegularExpressions;
using Shoy.Core.Infrastructure;

namespace Shoy.Core.Services
{
    /// <summary>Geplante Aufgaben über schtasks.exe (sprachunabhängig: nur CSV-Spalte 1 und der XML-Status werden ausgewertet).</summary>
    public static class ScheduledTaskControl
    {
        private static List<string> _cache;
        private static DateTime _cacheTime = DateTime.MinValue;

        public static List<string> ListAll(bool refresh = false)
        {
            if (!refresh && _cache != null && (DateTime.Now - _cacheTime).TotalSeconds < 60) return _cache;
            List<string> list = new List<string>();
            RunResult r = ProcessRunner.Run("schtasks.exe", "/Query /FO CSV /NH", 60000);
            if (r.Ok)
            {
                foreach (string line in r.Output.Split('\n'))
                {
                    Match m = Regex.Match(line, "^\"(\\\\[^\"]*)\"");
                    if (m.Success && !list.Contains(m.Groups[1].Value)) list.Add(m.Groups[1].Value);
                }
            }
            _cache = list;
            _cacheTime = DateTime.Now;
            return list;
        }

        /// <summary>true = aktiviert, false = deaktiviert, null = Aufgabe nicht lesbar/nicht vorhanden.</summary>
        public static bool? IsEnabled(string fullPath)
        {
            RunResult r = ProcessRunner.Run("schtasks.exe", "/Query /TN \"" + fullPath + "\" /XML", 20000);
            if (!r.Ok) return null;
            Match settings = Regex.Match(r.Output, "<Settings>.*?</Settings>", RegexOptions.Singleline | RegexOptions.IgnoreCase);
            string block = settings.Success ? settings.Value : "";
            return !Regex.IsMatch(block, "<Enabled>\\s*false\\s*</Enabled>", RegexOptions.IgnoreCase);
        }

        public static bool SetEnabled(string fullPath, bool enabled)
        {
            RunResult r = ProcessRunner.Run("schtasks.exe", "/Change /TN \"" + fullPath + "\" " + (enabled ? "/ENABLE" : "/DISABLE"), 20000);
            return r.Ok;
        }

        public static List<string> Match(string wildcardLeaf)
        {
            return ListAll().Where(p => Wildcard.IsMatch(p.Substring(p.LastIndexOf('\\') + 1), wildcardLeaf)).ToList();
        }
    }
}
