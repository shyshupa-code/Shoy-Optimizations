using System;
using System.Collections.Generic;
using System.Text.RegularExpressions;
using Shoy.Core.Infrastructure;

namespace Shoy.Core.Services
{
    public sealed class PowerScheme
    {
        public string Guid { get; set; }
        public string Name { get; set; }
        public bool IsActive { get; set; }
    }

    /// <summary>Hülle um powercfg.exe.</summary>
    public static class PowerCfg
    {
        public static RunResult Run(string args) { return ProcessRunner.Run("powercfg.exe", args, 20000); }

        public static bool Query(string sub, string setting, out long ac, out long dc)
        {
            ac = 0; dc = 0;
            RunResult r = Run("/query SCHEME_CURRENT " + sub + " " + setting);
            if (!r.Ok) return false;
            MatchCollection m = Regex.Matches(r.Output, "0x([0-9a-fA-F]{8})");
            if (m.Count < 2) return false;
            ac = Convert.ToInt64(m[m.Count - 2].Groups[1].Value, 16);
            dc = Convert.ToInt64(m[m.Count - 1].Groups[1].Value, 16);
            return true;
        }

        public static bool SetAc(string scheme, string sub, string setting, long value)
        {
            return Run("/setacvalueindex " + scheme + " " + sub + " " + setting + " " + value).Ok;
        }

        public static bool SetDc(string scheme, string sub, string setting, long value)
        {
            return Run("/setdcvalueindex " + scheme + " " + sub + " " + setting + " " + value).Ok;
        }

        public static bool Activate(string scheme) { return Run("/setactive " + scheme).Ok; }

        public static string ActiveGuid()
        {
            RunResult r = Run("/getactivescheme");
            Match m = Regex.Match(r.Output ?? "", "[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}");
            return m.Success ? m.Value.ToLowerInvariant() : null;
        }

        public static List<PowerScheme> List()
        {
            List<PowerScheme> list = new List<PowerScheme>();
            RunResult r = Run("/list");
            if (!r.Ok) return list;
            foreach (string line in r.Output.Split('\n'))
            {
                Match m = Regex.Match(line, "([0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12})\\s+\\(([^)]*)\\)(\\s*\\*)?");
                if (!m.Success) continue;
                list.Add(new PowerScheme { Guid = m.Groups[1].Value.ToLowerInvariant(), Name = m.Groups[2].Value, IsActive = m.Groups[3].Success });
            }
            return list;
        }
    }

    /// <summary>nvidia-smi (liegt dem NVIDIA-Treiber bei).</summary>
    public static class NvidiaSmi
    {
        public static string FindExe()
        {
            string sys = System.IO.Path.Combine(Environment.GetEnvironmentVariable("SystemRoot") ?? @"C:\Windows", @"System32\nvidia-smi.exe");
            if (System.IO.File.Exists(sys)) return sys;
            string pf = System.IO.Path.Combine(Environment.GetEnvironmentVariable("ProgramFiles") ?? @"C:\Program Files", @"NVIDIA Corporation\NVSMI\nvidia-smi.exe");
            if (System.IO.File.Exists(pf)) return pf;
            return null;
        }

        public static double? QueryNumber(string exe, string field)
        {
            RunResult r = ProcessRunner.Run(exe, "-i 0 --query-gpu=" + field + " --format=csv,noheader,nounits", 8000);
            if (!r.Ok) return null;
            string first = (r.Output ?? "").Split('\n')[0].Trim();
            double d;
            if (double.TryParse(first, System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out d)) return d;
            return null;
        }
    }
}
