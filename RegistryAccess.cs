using System;
using System.Collections.Generic;
using System.Linq;
using Microsoft.Win32;

namespace Shoy.Core.Infrastructure
{
    public enum RegKind { DWord, QWord, String, ExpandString, MultiString, Binary }

    /// <summary>
    /// Registry-Zugriff über Textpfade wie "HKLM\SOFTWARE\...". Unterstützt HKLM, HKCU, HKCR, HKU.
    /// Schreibt immer in die 64-Bit-Ansicht (die Anwendung ist x64).
    /// </summary>
    public static class Reg
    {
        private static bool Split(string fullPath, out RegistryHive hive, out string sub)
        {
            hive = RegistryHive.LocalMachine;
            sub = "";
            if (string.IsNullOrEmpty(fullPath)) return false;
            int i = fullPath.IndexOf('\\');
            string head = i < 0 ? fullPath : fullPath.Substring(0, i);
            sub = i < 0 ? "" : fullPath.Substring(i + 1);
            switch (head.ToUpperInvariant())
            {
                case "HKLM": case "HKEY_LOCAL_MACHINE": hive = RegistryHive.LocalMachine; return true;
                case "HKCU": case "HKEY_CURRENT_USER": hive = RegistryHive.CurrentUser; return true;
                case "HKCR": case "HKEY_CLASSES_ROOT": hive = RegistryHive.ClassesRoot; return true;
                case "HKU": case "HKEY_USERS": hive = RegistryHive.Users; return true;
            }
            return false;
        }

        private static RegistryKey Open(string fullPath, bool writable, bool create)
        {
            RegistryHive hive; string sub;
            if (!Split(fullPath, out hive, out sub)) return null;
            RegistryKey baseKey = RegistryKey.OpenBaseKey(hive, RegistryView.Registry64);
            if (sub.Length == 0) return baseKey;
            RegistryKey key = create ? baseKey.CreateSubKey(sub, writable) : baseKey.OpenSubKey(sub, writable);
            if (key != null) baseKey.Dispose();
            return key;
        }

        public static bool KeyExists(string fullPath)
        {
            try { using (RegistryKey k = Open(fullPath, false, false)) { return k != null; } }
            catch (Exception) { return false; }
        }

        public static object GetValue(string fullPath, string name)
        {
            try
            {
                using (RegistryKey k = Open(fullPath, false, false))
                {
                    if (k == null) return null;
                    return k.GetValue(name, null, RegistryValueOptions.DoNotExpandEnvironmentNames);
                }
            }
            catch (Exception) { return null; }
        }

        public static int? GetInt(string fullPath, string name)
        {
            object v = GetValue(fullPath, name);
            if (v == null) return null;
            try { return Convert.ToInt32(v); } catch (Exception) { return null; }
        }

        public static string GetString(string fullPath, string name)
        {
            object v = GetValue(fullPath, name);
            return v == null ? null : Convert.ToString(v);
        }

        public static RegistryValueKind? GetKind(string fullPath, string name)
        {
            try
            {
                using (RegistryKey k = Open(fullPath, false, false))
                {
                    if (k == null) return null;
                    return k.GetValueKind(name);
                }
            }
            catch (Exception) { return null; }
        }

        public static string[] ValueNames(string fullPath)
        {
            try { using (RegistryKey k = Open(fullPath, false, false)) { return k == null ? new string[0] : k.GetValueNames(); } }
            catch (Exception) { return new string[0]; }
        }

        public static string[] SubKeyNames(string fullPath)
        {
            try { using (RegistryKey k = Open(fullPath, false, false)) { return k == null ? new string[0] : k.GetSubKeyNames(); } }
            catch (Exception) { return new string[0]; }
        }

        private static RegistryValueKind ToKind(RegKind kind)
        {
            switch (kind)
            {
                case RegKind.DWord: return RegistryValueKind.DWord;
                case RegKind.QWord: return RegistryValueKind.QWord;
                case RegKind.String: return RegistryValueKind.String;
                case RegKind.ExpandString: return RegistryValueKind.ExpandString;
                case RegKind.MultiString: return RegistryValueKind.MultiString;
                default: return RegistryValueKind.Binary;
            }
        }

        public static void SetValue(string fullPath, string name, object value, RegKind kind)
        {
            using (RegistryKey k = Open(fullPath, true, true))
            {
                if (k == null) throw new InvalidOperationException("Registrypfad nicht beschreibbar: " + fullPath);
                k.SetValue(name, value, ToKind(kind));
            }
        }

        public static void SetDword(string fullPath, string name, int value) { SetValue(fullPath, name, value, RegKind.DWord); }
        public static void SetString(string fullPath, string name, string value) { SetValue(fullPath, name, value, RegKind.String); }

        public static bool DeleteValue(string fullPath, string name)
        {
            try
            {
                using (RegistryKey k = Open(fullPath, true, false))
                {
                    if (k == null) return false;
                    k.DeleteValue(name, false);
                    return true;
                }
            }
            catch (Exception) { return false; }
        }

        public static bool DeleteKeyTree(string fullPath)
        {
            RegistryHive hive; string sub;
            if (!Split(fullPath, out hive, out sub) || sub.Length == 0) return false;
            try
            {
                using (RegistryKey baseKey = RegistryKey.OpenBaseKey(hive, RegistryView.Registry64))
                {
                    baseKey.DeleteSubKeyTree(sub, false);
                    return true;
                }
            }
            catch (Exception) { return false; }
        }

        // ---- Schnappschuss-Kodierung: "-" = nicht vorhanden, sonst "<Typ>:<Daten>" -------------------------------

        public static string Snapshot(string fullPath, string name)
        {
            object v = GetValue(fullPath, name);
            if (v == null) return "-";
            RegistryValueKind? kind = GetKind(fullPath, name);
            if (kind == null) return "-";
            switch (kind.Value)
            {
                case RegistryValueKind.DWord: return "D:" + Convert.ToInt32(v);
                case RegistryValueKind.QWord: return "Q:" + Convert.ToInt64(v);
                case RegistryValueKind.ExpandString: return "E:" + Convert.ToString(v);
                case RegistryValueKind.MultiString: return "M:" + string.Join("\u0001", (string[])v);
                case RegistryValueKind.Binary: return "B:" + Convert.ToBase64String((byte[])v);
                default: return "S:" + Convert.ToString(v);
            }
        }

        /// <summary>Stellt einen mit <see cref="Snapshot"/> gespeicherten Wert wieder her (nicht vorhanden = löschen).</summary>
        public static void RestoreSnapshot(string fullPath, string name, string snapshot)
        {
            if (string.IsNullOrEmpty(snapshot) || snapshot == "-")
            {
                DeleteValue(fullPath, name);
                return;
            }
            char tag = snapshot[0];
            string data = snapshot.Length > 2 ? snapshot.Substring(2) : "";
            switch (tag)
            {
                case 'D': SetValue(fullPath, name, int.Parse(data), RegKind.DWord); break;
                case 'Q': SetValue(fullPath, name, long.Parse(data), RegKind.QWord); break;
                case 'E': SetValue(fullPath, name, data, RegKind.ExpandString); break;
                case 'M': SetValue(fullPath, name, data.Split('\u0001'), RegKind.MultiString); break;
                case 'B': SetValue(fullPath, name, Convert.FromBase64String(data), RegKind.Binary); break;
                default: SetValue(fullPath, name, data, RegKind.String); break;
            }
        }

        public static bool ValueEquals(object current, object expected)
        {
            if (current == null || expected == null) return false;
            byte[] a = current as byte[];
            byte[] b = expected as byte[];
            if (a != null && b != null) return a.SequenceEqual(b);
            if (expected is string) return string.Equals(Convert.ToString(current), (string)expected, StringComparison.OrdinalIgnoreCase);
            try { return Convert.ToInt64(current) == Convert.ToInt64(expected); } catch (Exception) { return false; }
        }
    }
}
