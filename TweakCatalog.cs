using System;
using System.Collections.Generic;
using System.Linq;

namespace Shoy.Core.Tweaks
{
    /// <summary>
    /// Katalog aller 82 Tweaks aus shoy 8.1, portiert nach C#. Jeder Tweak hat eine Beschreibung, eine Risikostufe,
    /// eine Apply-Logik und eine Undo-Logik (Originalzustand wird vor dem Anwenden gesichert).
    /// Gefährliche Tweaks sind nie Teil eines Profils.
    /// </summary>
    public static partial class TweakCatalog
    {
        public const string Minimal = "Minimal";
        public const string Standard = "Standard";
        public const string Gaming = "Gaming";
        public const string Lean = "Lean";
        public const string Max = "Max";

        private static List<Tweak> _all;

        public static IReadOnlyList<Tweak> All
        {
            get
            {
                if (_all == null)
                {
                    List<Tweak> list = new List<Tweak>();
                    AddBasics(list);
                    AddPerformance(list);
                    AddNetworkAndGraphics(list);
                    AddSystem(list);
                    _all = list;
                }
                return _all;
            }
        }

        public static Tweak ById(string id)
        {
            return All.FirstOrDefault(t => string.Equals(t.Id, id, StringComparison.OrdinalIgnoreCase));
        }

        public static IReadOnlyList<TweakPreset> Presets
        {
            get
            {
                return new List<TweakPreset>
                {
                    new TweakPreset { Id = Minimal, Title = "Minimal", Description = "Nur Wiederherstellungspunkt, Telemetrie, Spielaufnahme und Werbung aus. Der sanfteste Einstieg." },
                    new TweakPreset { Id = Standard, Title = "Standard", Description = "Datenschutz, Aufräumen und sichere Spiele-Grundeinstellungen für jeden PC." },
                    new TweakPreset { Id = Gaming, Title = "Gaming", Description = "Niedrige Latenz, Spieleplan, Netzwerk und Grafik für Spiele. Ohne riskante Eingriffe." },
                    new TweakPreset { Id = Lean, Title = "Schlank", Description = "Weniger Hintergrundprozesse: Telemetrie, Hintergrund-Apps, Updater und Widgets aus." },
                    new TweakPreset { Id = Max, Title = "Maximal (sicher)", Description = "Alles aus den anderen Profilen, aber ohne gefährliche Tweaks. Diese bleiben einzeln und gesperrt." }
                };
            }
        }

        private static Tweak T(string id, TweakCategory cat, string name, string desc)
        {
            return new Tweak(id, cat, name, desc);
        }
    }
}
