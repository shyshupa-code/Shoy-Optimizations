using System;
using System.Collections.Generic;
using System.Management;

namespace Shoy.Core.Infrastructure
{
    /// <summary>Kleiner WMI-Helfer: liefert Ergebniszeilen als Dictionary und schluckt Fehler (leere Liste + Log).</summary>
    public static class Wmi
    {
        public static List<Dictionary<string, object>> Query(string wql, string scope = @"root\cimv2")
        {
            List<Dictionary<string, object>> result = new List<Dictionary<string, object>>();
            try
            {
                using (ManagementObjectSearcher searcher = new ManagementObjectSearcher(scope, wql))
                using (ManagementObjectCollection collection = searcher.Get())
                {
                    foreach (ManagementBaseObject mo in collection)
                    {
                        Dictionary<string, object> row = new Dictionary<string, object>(StringComparer.OrdinalIgnoreCase);
                        foreach (PropertyData p in mo.Properties)
                        {
                            row[p.Name] = p.Value;
                        }
                        mo.Dispose();
                        result.Add(row);
                    }
                }
            }
            catch (Exception ex)
            {
                Log.Warn("WMI-Abfrage fehlgeschlagen (" + wql + "): " + ex.Message);
            }
            return result;
        }

        public static string Str(Dictionary<string, object> row, string key)
        {
            object v;
            if (row != null && row.TryGetValue(key, out v) && v != null) return Convert.ToString(v);
            return "";
        }

        public static long Long(Dictionary<string, object> row, string key)
        {
            object v;
            if (row != null && row.TryGetValue(key, out v) && v != null)
            {
                try { return Convert.ToInt64(v); } catch (Exception) { }
            }
            return 0;
        }
    }
}
