using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading;
using Shoy.Core.Infrastructure;

namespace Shoy.Core.Tweaks
{
    public enum TweakStatus { Inactive, Active, ActiveExternal }

    public sealed class TweakResult
    {
        public bool Success;
        public string Summary = "";
        public int Applied, Skipped, Failed;
        public bool NeedsReboot;
        public List<string> Details = new List<string>();
    }

    public sealed class PresetProgress
    {
        public int Index;
        public int Total;
        public string TweakName;
        public TweakResult Result;
    }

    /// <summary>Wendet Tweaks an und macht sie rückgängig. Vor jeder Änderung wird der Originalzustand gesichert und auf Platte gespeichert.</summary>
    public sealed class TweakEngine
    {
        private readonly TweakContext _ctx;
        private readonly TweakStateStore _store;
        private readonly object _runLock = new object();

        public TweakEngine(TweakContext ctx, TweakStateStore store)
        {
            _ctx = ctx; _store = store;
        }

        public TweakContext Context { get { return _ctx; } }

        public TweakStatus GetStatus(Tweak t)
        {
            if (_store.Exists(t.Id)) return TweakStatus.Active;
            if (t.Ops.Count > 0 && t.Ops.All(o => o is RegValueOp))
            {
                bool all = true;
                foreach (TweakOp op in t.Ops)
                {
                    bool? a = op.IsApplied(_ctx);
                    if (a != true) { all = false; break; }
                }
                if (all) return TweakStatus.ActiveExternal;
            }
            return TweakStatus.Inactive;
        }

        public TweakResult Apply(Tweak t)
        {
            lock (_runLock)
            {
                TweakResult res = new TweakResult { NeedsReboot = t.RequiresReboot };
                _ctx.Info("▶ " + t.Name);
                TweakRecord rec = _store.Load(t.Id) ?? new TweakRecord { TweakId = t.Id };
                bool existed = _store.Exists(t.Id);
                while (rec.Ops.Count < t.Ops.Count) rec.Ops.Add(new OpData());

                for (int i = 0; i < t.Ops.Count; i++)
                {
                    try { t.Ops[i].Capture(_ctx, rec.Ops[i]); }
                    catch (Exception ex) { Log.Error("Sicherung fehlgeschlagen (" + t.Id + ")", ex); }
                }
                rec.AppliedAt = DateTime.Now;
                _store.Save(rec);   // erst sichern, dann ändern: bei einem Absturz bleibt Rückgängig möglich

                for (int i = 0; i < t.Ops.Count; i++)
                {
                    OpOutcome o;
                    try { o = t.Ops[i].Apply(_ctx, rec.Ops[i]); }
                    catch (Exception ex)
                    {
                        o = OpOutcome.Failed;
                        Log.Error("Operation fehlgeschlagen (" + t.Id + ")", ex);
                        res.Details.Add(ex.Message);
                    }
                    if (o == OpOutcome.Applied) res.Applied++;
                    else if (o == OpOutcome.Skipped) res.Skipped++;
                    else res.Failed++;
                }

                try { _store.Save(rec); } catch (Exception ex) { Log.Error("Sicherung speichern", ex); }
                if ((res.Applied == 0 && !existed) || t.IsAction) _store.Delete(t.Id);

                if (res.Applied > 0 && res.Failed == 0) { res.Success = true; res.Summary = "Angewendet"; }
                else if (res.Applied > 0) { res.Success = true; res.Summary = "Teilweise angewendet (" + res.Failed + " Schritt(e) fehlgeschlagen)"; }
                else if (res.Failed > 0) { res.Success = false; res.Summary = "Fehlgeschlagen"; }
                else { res.Success = false; res.Summary = "Übersprungen – auf diesem System nicht anwendbar"; }

                _ctx.Info((res.Success ? "✔ " : "✖ ") + t.Name + ": " + res.Summary);
                return res;
            }
        }

        public TweakResult Undo(Tweak t)
        {
            lock (_runLock)
            {
                TweakResult res = new TweakResult { NeedsReboot = t.RequiresReboot };
                if (!t.Reversible)
                {
                    res.Success = false;
                    res.Summary = "Dieser Tweak ist durch shoy nicht umkehrbar.";
                    _ctx.Warn(t.Name + ": " + res.Summary);
                    return res;
                }
                _ctx.Info("◀ Rückgängig: " + t.Name);
                TweakRecord rec = _store.Load(t.Id);
                bool has = rec != null;
                for (int i = 0; i < t.Ops.Count; i++)
                {
                    OpData data = (has && i < rec.Ops.Count) ? rec.Ops[i] : new OpData();
                    bool ok;
                    try { ok = t.Ops[i].Undo(_ctx, data, has); }
                    catch (Exception ex) { ok = false; Log.Error("Rückgängig fehlgeschlagen (" + t.Id + ")", ex); }
                    if (ok) res.Applied++; else res.Failed++;
                }
                if (res.Failed == 0) _store.Delete(t.Id);
                res.Success = res.Failed == 0;
                res.Summary = res.Success ? (has ? "Ursprungszustand wiederhergestellt" : "Auf Windows-Standard zurückgesetzt (keine Sicherung vorhanden)") : "Teilweise zurückgesetzt";
                _ctx.Info((res.Success ? "✔ " : "✖ ") + t.Name + ": " + res.Summary);
                return res;
            }
        }

        /// <summary>Wendet alle Tweaks eines Profils an. Gefährliche Tweaks sind nie Teil eines Profils.</summary>
        public List<TweakResult> RunPreset(string presetId, IEnumerable<Tweak> catalog, Action<PresetProgress> progress, CancellationToken ct)
        {
            List<Tweak> list = catalog.Where(t => t.Presets.Contains(presetId) && t.Risk != TweakRisk.Dangerous).ToList();
            List<TweakResult> results = new List<TweakResult>();
            for (int i = 0; i < list.Count; i++)
            {
                if (ct.IsCancellationRequested) { _ctx.Warn("Profil abgebrochen."); break; }
                Tweak t = list[i];
                TweakResult r;
                if (GetStatus(t) != TweakStatus.Inactive)
                {
                    r = new TweakResult { Success = true, Summary = "Bereits aktiv" };
                }
                else
                {
                    r = Apply(t);
                }
                results.Add(r);
                if (progress != null) progress(new PresetProgress { Index = i + 1, Total = list.Count, TweakName = t.Name, Result = r });
            }
            return results;
        }
    }
}
