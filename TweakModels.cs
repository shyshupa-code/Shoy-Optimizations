using System;
using System.Collections.Generic;
using System.Linq;
using Shoy.Core.Infrastructure;

namespace Shoy.Core.Tweaks
{
    public enum TweakRisk
    {
        /// <summary>Unkritisch und vollständig umkehrbar.</summary>
        Safe,
        /// <summary>Verändert Systemverhalten spürbar, ist aber umkehrbar.</summary>
        Moderate,
        /// <summary>Greift in Treiber, Energie, Boot oder Dienste ein. Nur mit Verständnis nutzen.</summary>
        Advanced,
        /// <summary>Kann Sicherheit, Stabilität oder Komfort deutlich beeinträchtigen. Standardmäßig gesperrt.</summary>
        Dangerous
    }

    public enum TweakCategory
    {
        Basics, Gaming, Network, Graphics, Input, Services, System, Apps, Interface, Experimental
    }

    public static class TweakCategoryNames
    {
        public static string Display(TweakCategory c)
        {
            switch (c)
            {
                case TweakCategory.Basics: return "Grundlagen & Datenschutz";
                case TweakCategory.Gaming: return "Gaming & Leistung";
                case TweakCategory.Network: return "Netzwerk";
                case TweakCategory.Graphics: return "Grafik";
                case TweakCategory.Input: return "Maus & Tastatur";
                case TweakCategory.Services: return "Dienste & Aufgaben";
                case TweakCategory.System: return "System & Speicher";
                case TweakCategory.Apps: return "Apps & Hintergrundprogramme";
                case TweakCategory.Interface: return "Oberfläche";
                default: return "Experimentell";
            }
        }

        public static string RiskText(TweakRisk r)
        {
            switch (r)
            {
                case TweakRisk.Safe: return "Sicher";
                case TweakRisk.Moderate: return "Moderat";
                case TweakRisk.Advanced: return "Erweitert";
                default: return "Gefährlich";
            }
        }
    }

    /// <summary>Gespeicherte Ausgangswerte einer einzelnen Operation (damit Rückgängig den echten Originalzustand wiederherstellt).</summary>
    public sealed class OpData
    {
        public Dictionary<string, string> Values { get; set; }

        public OpData() { Values = new Dictionary<string, string>(); }

        public bool Has(string key) { return Values.ContainsKey(key); }
        public string Get(string key) { string v; return Values.TryGetValue(key, out v) ? v : null; }
        public void Set(string key, string value) { Values[key] = value; }

        /// <summary>Merkt sich den aktuellen Registrywert, aber nur beim ersten Mal (Originalzustand bleibt erhalten).</summary>
        public void CaptureReg(string path, string name)
        {
            string key = "reg:" + path + "|" + name;
            if (!Values.ContainsKey(key)) Values[key] = Reg.Snapshot(path, name);
        }

        /// <summary>Stellt alle mit CaptureReg gemerkten Werte wieder her. Gibt die Anzahl zurück.</summary>
        public int RestoreRegs()
        {
            int n = 0;
            foreach (string key in Values.Keys.Where(k => k.StartsWith("reg:", StringComparison.Ordinal)).ToList())
            {
                string body = key.Substring(4);
                int bar = body.LastIndexOf('|');
                if (bar < 0) continue;
                try
                {
                    Reg.RestoreSnapshot(body.Substring(0, bar), body.Substring(bar + 1), Values[key]);
                    n++;
                }
                catch (Exception ex) { Infrastructure.Log.Warn("Wiederherstellung fehlgeschlagen: " + body + " (" + ex.Message + ")"); }
            }
            return n;
        }
    }

    public sealed class TweakRecord
    {
        public string TweakId { get; set; }
        public DateTime AppliedAt { get; set; }
        public List<OpData> Ops { get; set; }

        public TweakRecord() { Ops = new List<OpData>(); }
    }

    public sealed class TweakContext
    {
        public Action<string> Logger { get; set; }
        public bool? LaptopOverride { get; set; }

        public bool IsLaptop { get { return LaptopOverride.HasValue ? LaptopOverride.Value : SystemEnvironment.IsLaptop; } }

        public void Info(string message)
        {
            Infrastructure.Log.Info(message);
            Action<string> l = Logger;
            if (l != null) { try { l(message); } catch (Exception) { } }
        }

        public void Warn(string message)
        {
            Infrastructure.Log.Warn(message);
            Action<string> l = Logger;
            if (l != null) { try { l("! " + message); } catch (Exception) { } }
        }
    }

    public sealed class Tweak
    {
        public string Id { get; private set; }
        public TweakCategory Category { get; private set; }
        public string Name { get; private set; }
        public string Description { get; private set; }
        public TweakRisk Risk { get; private set; }
        public bool RequiresReboot { get; private set; }
        public bool Reversible { get; private set; }
        /// <summary>Einmalige Aktion (z. B. Wiederherstellungspunkt, Temp leeren): wird ausgeführt, hat aber keinen dauerhaften Zustand.</summary>
        public bool IsAction { get; private set; }
        public string Warning { get; private set; }
        public List<string> Presets { get; private set; }
        public List<TweakOp> Ops { get; private set; }

        public Tweak(string id, TweakCategory category, string name, string description)
        {
            Id = id; Category = category; Name = name; Description = description;
            Risk = TweakRisk.Safe; Reversible = true;
            Presets = new List<string>();
            Ops = new List<TweakOp>();
        }

        // ---- Fluent API ------------------------------------------------------------------------------------------
        public Tweak RiskLevel(TweakRisk r) { Risk = r; return this; }
        public Tweak Reboot() { RequiresReboot = true; return this; }
        public Tweak NotReversible() { Reversible = false; return this; }
        public Tweak OneShot() { IsAction = true; Reversible = false; return this; }
        public Tweak Warn(string text) { Warning = text; return this; }
        public Tweak InPresets(params string[] names) { Presets.AddRange(names); return this; }
        public Tweak Add(TweakOp op) { Ops.Add(op); return this; }

        public Tweak Dword(string path, string name, int value, int? undo)
        {
            Ops.Add(new RegValueOp(path, name, value, RegKind.DWord, undo.HasValue ? (object)undo.Value : null));
            return this;
        }

        public Tweak DwordShared(string path, string name, int value, int undo)
        {
            Ops.Add(new RegValueOp(path, name, value, RegKind.DWord, undo) { AlwaysResetToDefault = true });
            return this;
        }

        public Tweak Str(string path, string name, string value, string undo)
        {
            Ops.Add(new RegValueOp(path, name, value, RegKind.String, undo));
            return this;
        }

        public Tweak Bin(string path, string name, byte[] value, byte[] undo)
        {
            Ops.Add(new RegValueOp(path, name, value, RegKind.Binary, undo));
            return this;
        }

        public Tweak Custom(string describe, Func<TweakContext, OpData, OpOutcome> apply, Action<TweakContext, OpData, bool> undo)
        {
            Ops.Add(new CustomOp(describe, apply, undo));
            return this;
        }

        /// <summary>Menschenlesbare Liste aller Änderungen dieses Tweaks.</summary>
        public IEnumerable<string> DescribeChanges()
        {
            foreach (TweakOp op in Ops)
            {
                foreach (string line in op.Describe()) yield return line;
            }
        }
    }

    public sealed class TweakPreset
    {
        public string Id { get; set; }
        public string Title { get; set; }
        public string Description { get; set; }
    }
}
