using System;
using System.Collections.Generic;
using System.Linq;
using System.Text;
using Shoy.Core.Infrastructure;
using Shoy.Core.Services;

namespace Shoy.Core.Tweaks
{
    public enum OpOutcome { Applied, Skipped, Failed }

    /// <summary>Eine einzelne, dokumentierte und umkehrbare Änderung innerhalb eines Tweaks.</summary>
    public abstract class TweakOp
    {
        /// <summary>Was diese Operation am System ändert (für die Vorschau in der Oberfläche).</summary>
        public abstract IEnumerable<string> Describe();

        /// <summary>Originalzustand sichern (nur beim ersten Mal; bereits gesicherte Werte bleiben erhalten).</summary>
        public virtual void Capture(TweakContext ctx, OpData data) { }

        public abstract OpOutcome Apply(TweakContext ctx, OpData data);

        /// <summary>Rückgängig machen. hasSnapshot = es gibt eine gespeicherte Sicherung; sonst wird auf Windows-Standardwerte zurückgesetzt.</summary>
        public abstract bool Undo(TweakContext ctx, OpData data, bool hasSnapshot);

        /// <summary>true/false = erkennbar aktiv/inaktiv, null = nicht allein aus dem Systemzustand ableitbar.</summary>
        public virtual bool? IsApplied(TweakContext ctx) { return null; }
    }

    // =====================================================================================================================
    public sealed class RegValueOp : TweakOp
    {
        public string Path { get; private set; }
        public string Name { get; private set; }
        public object Value { get; private set; }
        public RegKind Kind { get; private set; }
        public object UndoDefault { get; private set; }
        /// <summary>Wenn gesetzt: dieser Schlüssel wird beim Rückgängig komplett entfernt, sofern er vorher nicht existierte.</summary>
        public string UndoDeleteKeyPath { get; set; }
        /// <summary>Für Werte, die mehrere Tweaks gemeinsam setzen: Rückgängig schreibt immer den Windows-Standard (kein Schnappschuss), damit sich Tweaks nicht gegenseitig falsch zurücksetzen.</summary>
        public bool AlwaysResetToDefault { get; set; }

        public RegValueOp(string path, string name, object value, RegKind kind, object undoDefault)
        {
            Path = path; Name = name; Value = value; Kind = kind; UndoDefault = undoDefault;
        }

        private string SnapKey { get { return "reg:" + Path + "|" + Name; } }

        public static string Format(object v)
        {
            byte[] b = v as byte[];
            if (b != null) return "Binärdaten (" + b.Length + " Bytes)";
            if (v == null) return "(gelöscht)";
            if (v is int && (int)v < 0) return "0x" + ((int)v).ToString("X8");
            return Convert.ToString(v);
        }

        public override IEnumerable<string> Describe()
        {
            string shown = Name.Length == 0 ? "(Standard)" : Name;
            yield return "Registry: " + Path + "\\" + shown + " = " + Format(Value);
        }

        public override void Capture(TweakContext ctx, OpData data)
        {
            data.CaptureReg(Path, Name);
            if (UndoDeleteKeyPath != null && !data.Has("keyexisted")) data.Set("keyexisted", Reg.KeyExists(UndoDeleteKeyPath) ? "1" : "0");
        }

        public override OpOutcome Apply(TweakContext ctx, OpData data)
        {
            try
            {
                Reg.SetValue(Path, Name, Value, Kind);
                return OpOutcome.Applied;
            }
            catch (Exception ex)
            {
                ctx.Warn("Registry nicht beschreibbar: " + Path + "\\" + Name + " (" + ex.Message + ")");
                return OpOutcome.Failed;
            }
        }

        public override bool Undo(TweakContext ctx, OpData data, bool hasSnapshot)
        {
            try
            {
                if (hasSnapshot && !AlwaysResetToDefault && data.Has(SnapKey))
                {
                    if (UndoDeleteKeyPath != null && data.Get("keyexisted") == "0") { Reg.DeleteKeyTree(UndoDeleteKeyPath); return true; }
                    Reg.RestoreSnapshot(Path, Name, data.Get(SnapKey));
                    return true;
                }
                if (UndoDeleteKeyPath != null) { Reg.DeleteKeyTree(UndoDeleteKeyPath); return true; }
                if (UndoDefault == null) Reg.DeleteValue(Path, Name);
                else Reg.SetValue(Path, Name, UndoDefault, Kind);
                return true;
            }
            catch (Exception ex)
            {
                ctx.Warn("Rückgängig fehlgeschlagen: " + Path + "\\" + Name + " (" + ex.Message + ")");
                return false;
            }
        }

        public override bool? IsApplied(TweakContext ctx)
        {
            return Reg.ValueEquals(Reg.GetValue(Path, Name), Value);
        }
    }

    // =====================================================================================================================
    public sealed class ServiceOp : TweakOp
    {
        private readonly string[] _names;
        private readonly Func<TweakContext, IEnumerable<string>> _provider;
        private readonly string _label;

        public ServiceOp(params string[] names) { _names = names; }

        public ServiceOp(string label, Func<TweakContext, IEnumerable<string>> provider)
        {
            _names = new string[0]; _provider = provider; _label = label;
        }

        private IEnumerable<string> Resolve(TweakContext ctx)
        {
            return _provider != null ? _provider(ctx).ToList() : (IEnumerable<string>)_names;
        }

        public override IEnumerable<string> Describe()
        {
            if (_provider != null) yield return "Dienste stoppen und deaktivieren: " + _label;
            else yield return "Dienste stoppen und deaktivieren (" + _names.Length + "): " + string.Join(", ", _names);
            yield return "Geschützte Dienste (Windows-Kern, Audio, Netzwerk, Defender, Update, Anti-Cheat) werden nie angetastet. Starttypen werden vorher gesichert.";
        }

        public override void Capture(TweakContext ctx, OpData data)
        {
            foreach (string n in Resolve(ctx))
            {
                string key = "svc:" + n;
                if (data.Has(key)) continue;
                int? start = ServiceControl.GetStart(n);
                data.Set(key, start.HasValue ? start.Value + "|" + (ServiceControl.GetDelayed(n) ? "1" : "0") : "-");
            }
        }

        public override OpOutcome Apply(TweakContext ctx, OpData data)
        {
            int done = 0, failed = 0;
            foreach (string key in data.Values.Keys.Where(k => k.StartsWith("svc:", StringComparison.Ordinal)).ToList())
            {
                string n = key.Substring(4);
                if (data.Get(key) == "-") continue;
                if (ServiceProtection.IsProtected(n)) { ctx.Info("   geschützt, bleibt unverändert: " + n); continue; }
                ServiceControl.Stop(n);
                if (ServiceControl.SetStart(n, 4, false)) { done++; ctx.Info("   Dienst deaktiviert: " + n); }
                else failed++;
            }
            if (done == 0 && failed > 0) return OpOutcome.Failed;
            return done > 0 ? OpOutcome.Applied : OpOutcome.Skipped;
        }

        public override bool Undo(TweakContext ctx, OpData data, bool hasSnapshot)
        {
            bool ok = true;
            if (hasSnapshot)
            {
                foreach (string key in data.Values.Keys.Where(k => k.StartsWith("svc:", StringComparison.Ordinal)).ToList())
                {
                    string v = data.Get(key);
                    if (v == "-") continue;
                    string[] parts = v.Split('|');
                    int start;
                    if (!int.TryParse(parts[0], out start)) continue;
                    bool delayed = parts.Length > 1 && parts[1] == "1";
                    if (!ServiceControl.SetStart(key.Substring(4), start, delayed)) ok = false;
                }
                return ok;
            }
            foreach (string n in Resolve(new TweakContext()))
            {
                int? legacy = ServiceControl.LegacyBackupStart(n);
                if (legacy.HasValue) ServiceControl.SetStart(n, legacy.Value, false);
            }
            return ok;
        }
    }

    // =====================================================================================================================
    public sealed class TaskOp : TweakOp
    {
        private readonly string[] _paths;
        private readonly string[] _wildcards;
        private readonly string[] _prefixes;

        public TaskOp(string[] paths, string[] wildcardLeafNames = null, string[] pathPrefixes = null)
        {
            _paths = paths ?? new string[0];
            _wildcards = wildcardLeafNames ?? new string[0];
            _prefixes = pathPrefixes ?? new string[0];
        }

        public override IEnumerable<string> Describe()
        {
            if (_paths.Length > 0) yield return "Geplante Aufgaben deaktivieren (" + _paths.Length + "), z. B. " + string.Join("; ", _paths.Take(3).Select(p => p.Substring(p.LastIndexOf('\\') + 1)));
            if (_wildcards.Length > 0) yield return "Aufgaben mit den Namen: " + string.Join(", ", _wildcards);
            if (_prefixes.Length > 0) yield return "Alle Aufgaben unter: " + string.Join(", ", _prefixes);
            yield return "Es wird nur der Status 'deaktiviert' gesetzt; keine Aufgabe wird gelöscht. Der vorherige Status wird gesichert.";
        }

        private List<string> Resolve()
        {
            List<string> all = ScheduledTaskControl.ListAll();
            HashSet<string> hit = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (string p in _paths) { string found = all.FirstOrDefault(a => string.Equals(a, p, StringComparison.OrdinalIgnoreCase)); if (found != null) hit.Add(found); }
            foreach (string w in _wildcards) { foreach (string m in ScheduledTaskControl.Match(w)) hit.Add(m); }
            foreach (string pre in _prefixes) { foreach (string a in all) { if (a.StartsWith(pre, StringComparison.OrdinalIgnoreCase)) hit.Add(a); } }
            return hit.ToList();
        }

        public override void Capture(TweakContext ctx, OpData data)
        {
            foreach (string t in Resolve())
            {
                string key = "task:" + t;
                if (data.Has(key)) continue;
                bool? en = ScheduledTaskControl.IsEnabled(t);
                data.Set(key, en == true ? "1" : (en == false ? "0" : "-"));
            }
        }

        public override OpOutcome Apply(TweakContext ctx, OpData data)
        {
            int done = 0, failed = 0;
            foreach (string key in data.Values.Keys.Where(k => k.StartsWith("task:", StringComparison.Ordinal)).ToList())
            {
                if (data.Get(key) != "1") continue;
                if (ScheduledTaskControl.SetEnabled(key.Substring(5), false)) done++; else failed++;
            }
            ctx.Info("   " + done + " Aufgaben deaktiviert" + (failed > 0 ? ", " + failed + " nicht änderbar" : ""));
            if (done == 0 && failed > 0) return OpOutcome.Failed;
            return done > 0 ? OpOutcome.Applied : OpOutcome.Skipped;
        }

        public override bool Undo(TweakContext ctx, OpData data, bool hasSnapshot)
        {
            int n = 0;
            if (hasSnapshot)
            {
                foreach (string key in data.Values.Keys.Where(k => k.StartsWith("task:", StringComparison.Ordinal)).ToList())
                {
                    if (data.Get(key) == "1" && ScheduledTaskControl.SetEnabled(key.Substring(5), true)) n++;
                }
            }
            else
            {
                try
                {
                    string file = System.IO.Path.Combine(AppPaths.LegacyBackupDir, "tasks.txt");
                    if (System.IO.File.Exists(file))
                    {
                        foreach (string line in System.IO.File.ReadAllLines(file))
                        {
                            string[] p = line.Split(new[] { '|' }, 2);
                            if (p.Length == 2 && ScheduledTaskControl.SetEnabled(p[0] + p[1], true)) n++;
                        }
                    }
                }
                catch (Exception) { }
            }
            ctx.Info("   " + n + " Aufgaben wieder aktiviert");
            return true;
        }
    }

    // =====================================================================================================================
    public sealed class PowerSetting
    {
        public string Sub;
        public string Setting;
        public long Ac;
        public long? Dc;
        public bool DcOnlyOnPc;
        public long? UndoAc;
        public long? UndoDc;
    }

    /// <summary>Einstellungen im aktiven Energieplan (powercfg). Originalwerte werden gesichert.</summary>
    public sealed class PowerSettingOp : TweakOp
    {
        private readonly List<PowerSetting> _settings;
        public PowerSettingOp(params PowerSetting[] settings) { _settings = settings.ToList(); }

        public override IEnumerable<string> Describe()
        {
            foreach (PowerSetting s in _settings)
            {
                yield return "Energieplan (aktiv): " + s.Sub + " / " + s.Setting + " → Netz " + s.Ac +
                    (s.DcOnlyOnPc ? ", Akku " + (s.Dc ?? s.Ac) + " (nur Desktop-PC)" : ", Akku " + (s.Dc ?? s.Ac));
            }
        }

        public override void Capture(TweakContext ctx, OpData data)
        {
            foreach (PowerSetting s in _settings)
            {
                string key = "pw:" + s.Sub + ":" + s.Setting;
                if (data.Has(key)) continue;
                long ac, dc;
                data.Set(key, PowerCfg.Query(s.Sub, s.Setting, out ac, out dc) ? ac + "|" + dc : "-");
            }
        }

        public override OpOutcome Apply(TweakContext ctx, OpData data)
        {
            int ok = 0, bad = 0;
            foreach (PowerSetting s in _settings)
            {
                if (PowerCfg.SetAc("SCHEME_CURRENT", s.Sub, s.Setting, s.Ac)) ok++; else { bad++; ctx.Warn("   Einstellung nicht verfügbar: " + s.Setting); continue; }
                if (s.DcOnlyOnPc && ctx.IsLaptop) continue;
                PowerCfg.SetDc("SCHEME_CURRENT", s.Sub, s.Setting, s.Dc ?? s.Ac);
            }
            PowerCfg.Activate("SCHEME_CURRENT");
            if (ok == 0) return bad > 0 ? OpOutcome.Failed : OpOutcome.Skipped;
            return OpOutcome.Applied;
        }

        public override bool Undo(TweakContext ctx, OpData data, bool hasSnapshot)
        {
            foreach (PowerSetting s in _settings)
            {
                string saved = data.Get("pw:" + s.Sub + ":" + s.Setting);
                if (hasSnapshot && saved != null && saved != "-")
                {
                    string[] p = saved.Split('|');
                    PowerCfg.SetAc("SCHEME_CURRENT", s.Sub, s.Setting, long.Parse(p[0]));
                    PowerCfg.SetDc("SCHEME_CURRENT", s.Sub, s.Setting, long.Parse(p[1]));
                }
                else
                {
                    if (s.UndoAc.HasValue) PowerCfg.SetAc("SCHEME_CURRENT", s.Sub, s.Setting, s.UndoAc.Value);
                    if (s.UndoDc.HasValue) PowerCfg.SetDc("SCHEME_CURRENT", s.Sub, s.Setting, s.UndoDc.Value);
                }
            }
            PowerCfg.Activate("SCHEME_CURRENT");
            return true;
        }
    }

    // =====================================================================================================================
    public sealed class CustomOp : TweakOp
    {
        private readonly string _describe;
        private readonly Func<TweakContext, OpData, OpOutcome> _apply;
        private readonly Action<TweakContext, OpData, bool> _undo;

        public CustomOp(string describe, Func<TweakContext, OpData, OpOutcome> apply, Action<TweakContext, OpData, bool> undo)
        {
            _describe = describe; _apply = apply; _undo = undo;
        }

        public override IEnumerable<string> Describe() { yield return _describe; }

        public override OpOutcome Apply(TweakContext ctx, OpData data)
        {
            try { return _apply(ctx, data); }
            catch (Exception ex) { ctx.Warn("Fehler: " + ex.Message); Log.Error("CustomOp", ex); return OpOutcome.Failed; }
        }

        public override bool Undo(TweakContext ctx, OpData data, bool hasSnapshot)
        {
            if (_undo == null) return true;
            try { _undo(ctx, data, hasSnapshot); return true; }
            catch (Exception ex) { ctx.Warn("Rückgängig-Fehler: " + ex.Message); Log.Error("CustomOp.Undo", ex); return false; }
        }
    }

    // =====================================================================================================================
    /// <summary>Entfernt vorinstallierte Store-Apps. NICHT umkehrbar durch shoy: Neuinstallation nur über den Microsoft Store.</summary>
    public sealed class AppxRemoveOp : TweakOp
    {
        private readonly string[] _patterns;
        public AppxRemoveOp(params string[] patterns) { _patterns = patterns; }

        public override IEnumerable<string> Describe()
        {
            yield return "Store-Apps für alle Benutzer entfernen: " + string.Join(", ", _patterns);
            yield return "Nicht umkehrbar durch shoy. Neuinstallation über den Microsoft Store möglich.";
        }

        private string PatternArray { get { return "@(" + string.Join(",", _patterns.Select(p => "'" + p.Replace("'", "''") + "'")) + ")"; } }

        public override void Capture(TweakContext ctx, OpData data)
        {
            if (data.Has("appx:found")) return;
            string script = "$pats = " + PatternArray + "; $n = @(); foreach ($p in $pats) { $n += @(Get-AppxPackage -AllUsers | Where-Object { $_.Name -like $p } | ForEach-Object { $_.Name }) }; $n | Sort-Object -Unique | Out-String";
            RunResult r = ProcessRunner.RunPowerShell(script, 90000);
            data.Set("appx:found", (r.Output ?? "").Trim().Replace("\r", "").Replace("\n", ", "));
        }

        public override OpOutcome Apply(TweakContext ctx, OpData data)
        {
            string found = data.Get("appx:found");
            if (string.IsNullOrWhiteSpace(found)) { ctx.Info("   keine passenden Apps installiert"); return OpOutcome.Skipped; }
            ctx.Info("   entferne: " + found);
            string script = "$pats = " + PatternArray + "; foreach ($p in $pats) { " +
                "Get-AppxPackage -AllUsers | Where-Object { $_.Name -like $p } | ForEach-Object { Remove-AppxPackage -Package $_.PackageFullName -AllUsers -ErrorAction SilentlyContinue }; " +
                "Get-AppxProvisionedPackage -Online | Where-Object { $_.DisplayName -like $p } | ForEach-Object { Remove-AppxProvisionedPackage -Online -PackageName $_.PackageName -ErrorAction SilentlyContinue | Out-Null } }";
            RunResult r = ProcessRunner.RunPowerShell(script, 300000);
            return r.Started && !r.TimedOut ? OpOutcome.Applied : OpOutcome.Failed;
        }

        public override bool Undo(TweakContext ctx, OpData data, bool hasSnapshot)
        {
            ctx.Warn("Entfernte Apps können nur über den Microsoft Store neu installiert werden.");
            return true;
        }
    }
}
