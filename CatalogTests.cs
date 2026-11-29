using System;
using System.Collections.Generic;
using System.Linq;
using Shoy.Core.Tweaks;
using Xunit;

namespace Shoy.Tests
{
    public class CatalogTests
    {
        // Alle 82 Tweak-IDs aus shoy 8.1 (PowerShell). Jede muss im C#-Katalog vorhanden sein.
        private static readonly string[] OriginalIds = { "input", "usbpower", "msiusb", "coreparking", "timer", "sysmain", "mitigations", "pcieaspm", "restore", "temp", "telemetry", "activity", "gamedvr", "location", "storage", "endtask", "consumer", "wer", "gamemode", "fso", "fortnite", "mmcss", "network", "rscoff", "nicpower", "wifipower", "dobw", "llmnr", "dnsneg", "faststart", "sticky", "plan", "gameapps", "ducking", "nvtelemetry", "gpuperf", "amdulps", "hags", "windowedopt", "tdr", "mpo", "kbdrate", "kbdhotkey", "svcsafe", "svcextra", "svcultra", "ntfsatime", "ndu", "tasks", "taskswild", "startup", "svchost", "rmapps", "bloat", "bgapps", "copilot", "widgets", "edge", "browserprocs", "onedrive", "hibernate", "toasts", "visualfx", "memint", "gpupl", "gpulock", "pwrthrottle", "dark", "fileext", "hidden", "numlock", "taskview", "searchbox", "classicmenu", "bsod", "svcvendor", "searchlean", "vrr", "defcpu", "dodl", "pagingexec", "defexcl" };

        [Fact]
        public void Catalog_has_all_82_original_tweaks()
        {
            Assert.Equal(82, OriginalIds.Length);
            Assert.Equal(82, TweakCatalog.All.Count);
            foreach (string id in OriginalIds) Assert.NotNull(TweakCatalog.ById(id));
        }

        [Fact]
        public void Ids_are_unique()
        {
            Assert.Equal(TweakCatalog.All.Count, TweakCatalog.All.Select(t => t.Id).Distinct().Count());
        }

        [Fact]
        public void Every_tweak_has_description_changes_and_operations()
        {
            foreach (Tweak t in TweakCatalog.All)
            {
                Assert.False(string.IsNullOrWhiteSpace(t.Name), t.Id);
                Assert.True(t.Description.Length > 20, t.Id + ": Beschreibung zu kurz");
                Assert.NotEmpty(t.Ops);
                Assert.NotEmpty(t.DescribeChanges().ToList());
            }
        }

        [Fact]
        public void Dangerous_tweaks_are_never_in_presets_and_have_a_warning_or_are_documented()
        {
            foreach (Tweak t in TweakCatalog.All.Where(x => x.Risk == TweakRisk.Dangerous))
            {
                Assert.Empty(t.Presets);
                Assert.False(string.IsNullOrWhiteSpace(t.Warning), t.Id + ": gefährlicher Tweak ohne Warnhinweis");
            }
        }

        [Fact]
        public void Irreversible_tweaks_are_dangerous_or_actions()
        {
            foreach (Tweak t in TweakCatalog.All.Where(x => !x.Reversible))
                Assert.True(t.Risk == TweakRisk.Dangerous || t.IsAction, t.Id);
        }

        [Fact]
        public void Presets_exist_and_contain_only_non_dangerous_tweaks()
        {
            foreach (TweakPreset p in TweakCatalog.Presets)
            {
                var list = TweakCatalog.All.Where(t => t.Presets.Contains(p.Id)).ToList();
                Assert.NotEmpty(list);
                Assert.DoesNotContain(list, t => t.Risk == TweakRisk.Dangerous);
            }
        }

        [Fact]
        public void Registry_paths_use_known_hives()
        {
            foreach (Tweak t in TweakCatalog.All)
                foreach (RegValueOp op in t.Ops.OfType<RegValueOp>())
                {
                    string head = op.Path.Split('\\')[0];
                    Assert.Contains(head, new[] { "HKLM", "HKCU", "HKU", "HKCR" });
                    Assert.DoesNotContain("\\\\", op.Path);
                }
        }
    }
}
