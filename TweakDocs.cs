using System;
using System.Linq;
using System.Text;

namespace Shoy.Core.Tweaks
{
    /// <summary>Erzeugt aus dem Katalog eine Markdown-Dokumentation aller Tweaks (Beschreibung, Risiko, Änderungen, Profile).</summary>
    public static class TweakDocs
    {
        public static string Generate()
        {
            StringBuilder sb = new StringBuilder();
            sb.AppendLine("# shoy – alle Tweaks");
            sb.AppendLine();
            sb.AppendLine("Automatisch aus dem Quellcode erzeugt. Jeder Tweak sichert vor dem Anwenden den Ursprungszustand (Ausnahme: Aktionen und nicht umkehrbare Tweaks, siehe Spalte).");
            sb.AppendLine();
            sb.AppendLine("| | Anzahl |");
            sb.AppendLine("|---|---|");
            sb.AppendLine("| Tweaks gesamt | " + TweakCatalog.All.Count + " |");
            foreach (TweakRisk r in Enum.GetValues(typeof(TweakRisk)).Cast<TweakRisk>())
                sb.AppendLine("| " + TweakCategoryNames.RiskText(r) + " | " + TweakCatalog.All.Count(t => t.Risk == r) + " |");
            sb.AppendLine();
            foreach (var group in TweakCatalog.All.GroupBy(t => t.Category))
            {
                sb.AppendLine("## " + TweakCategoryNames.Display(group.Key));
                sb.AppendLine();
                foreach (Tweak t in group)
                {
                    sb.AppendLine("### " + t.Name + "  (`" + t.Id + "`)");
                    sb.AppendLine();
                    sb.AppendLine(t.Description);
                    sb.AppendLine();
                    sb.AppendLine("- **Risiko:** " + TweakCategoryNames.RiskText(t.Risk) + (t.Risk == TweakRisk.Dangerous ? " (standardmäßig gesperrt, nie Teil eines Profils)" : ""));
                    sb.AppendLine("- **Rückgängig:** " + (t.IsAction ? "Einmalige Aktion" : (t.Reversible ? "Ja – Ursprungszustand wird gesichert" : "Nein – nicht durch shoy umkehrbar")));
                    sb.AppendLine("- **Neustart nötig:** " + (t.RequiresReboot ? "Ja" : "Nein"));
                    sb.AppendLine("- **Profile:** " + (t.Presets.Count == 0 ? "keines" : string.Join(", ", t.Presets)));
                    if (!string.IsNullOrEmpty(t.Warning)) sb.AppendLine("- **Warnung:** " + t.Warning);
                    sb.AppendLine("- **Ändert:**");
                    foreach (string c in t.DescribeChanges()) sb.AppendLine("  - " + c);
                    sb.AppendLine();
                }
            }
            return sb.ToString();
        }
    }
}
