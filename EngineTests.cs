using System;
using System.IO;
using Shoy.Core.Infrastructure;
using Shoy.Core.Tweaks;
using Xunit;

namespace Shoy.Tests
{
    public class EngineTests : IDisposable
    {
        private const string Root = @"HKCU\Software\shoy_unittest";
        private readonly string _dir;
        private readonly TweakEngine _engine;

        public EngineTests()
        {
            Reg.DeleteKeyTree(Root);
            _dir = Path.Combine(Path.GetTempPath(), "shoy_ut_" + Guid.NewGuid().ToString("N").Substring(0, 8));
            _engine = new TweakEngine(new TweakContext { LaptopOverride = false }, new TweakStateStore(_dir));
        }

        public void Dispose()
        {
            Reg.DeleteKeyTree(Root);
            try { if (Directory.Exists(_dir)) Directory.Delete(_dir, true); } catch (Exception) { }
        }

        private static Tweak Sample()
        {
            return new Tweak("ut", TweakCategory.Basics, "UT", "Test-Tweak mit mehreren Werten")
                .Dword(Root + @"\a", "Existing", 1, 99)
                .Dword(Root + @"\a", "Fresh", 5, null)
                .Str(Root + @"\a", "Text", "neu", null);
        }

        [Fact]
        public void Apply_then_undo_restores_the_original_state_not_the_default()
        {
            Reg.SetDword(Root + @"\a", "Existing", 7);
            Tweak t = Sample();
            Assert.Equal(TweakStatus.Inactive, _engine.GetStatus(t));

            TweakResult r = _engine.Apply(t);
            Assert.True(r.Success);
            Assert.Equal(3, r.Applied);
            Assert.Equal(1, Reg.GetInt(Root + @"\a", "Existing"));
            Assert.Equal(TweakStatus.Active, _engine.GetStatus(t));

            TweakResult u = _engine.Undo(t);
            Assert.True(u.Success);
            Assert.Equal(7, Reg.GetInt(Root + @"\a", "Existing"));
            Assert.Null(Reg.GetValue(Root + @"\a", "Fresh"));
            Assert.Null(Reg.GetValue(Root + @"\a", "Text"));
            Assert.Equal(TweakStatus.Inactive, _engine.GetStatus(t));
        }

        [Fact]
        public void Applying_twice_keeps_the_first_original()
        {
            Reg.SetDword(Root + @"\a", "Existing", 7);
            Tweak t = Sample();
            _engine.Apply(t);
            _engine.Apply(t);
            _engine.Undo(t);
            Assert.Equal(7, Reg.GetInt(Root + @"\a", "Existing"));
        }

        [Fact]
        public void Undo_without_snapshot_falls_back_to_windows_default()
        {
            Tweak t = Sample();
            Reg.SetDword(Root + @"\a", "Existing", 1);
            Reg.SetDword(Root + @"\a", "Fresh", 5);
            TweakResult u = _engine.Undo(t);
            Assert.True(u.Success);
            Assert.Equal(99, Reg.GetInt(Root + @"\a", "Existing"));
            Assert.Null(Reg.GetValue(Root + @"\a", "Fresh"));
        }

        [Fact]
        public void Newly_created_key_is_removed_on_undo()
        {
            RegValueOp op = new RegValueOp(Root + @"\made\child", "", "", RegKind.String, null) { UndoDeleteKeyPath = Root + @"\made" };
            Tweak t = new Tweak("ut2", TweakCategory.Basics, "UT2", "Test mit Schlüssel").Add(op);
            _engine.Apply(t);
            Assert.True(Reg.KeyExists(Root + @"\made\child"));
            _engine.Undo(t);
            Assert.False(Reg.KeyExists(Root + @"\made"));
        }

        [Fact]
        public void Failed_operations_do_not_leave_a_state_file()
        {
            Tweak t = new Tweak("ut3", TweakCategory.Basics, "UT3", "Nicht schreibbar")
                .Dword(@"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\shoy_nonexistent\x\y", "Z", 1, null);
            TweakStateStore store = new TweakStateStore(_dir);
            TweakEngine e = new TweakEngine(new TweakContext(), store);
            TweakResult r = e.Apply(t);
            if (!r.Success) Assert.False(store.Exists("ut3"));
            else e.Undo(t);
        }

        [Fact]
        public void Irreversible_tweak_refuses_undo()
        {
            Tweak t = new Tweak("ut4", TweakCategory.Apps, "UT4", "Nicht umkehrbar").NotReversible().Dword(Root + @"\z", "A", 1, null);
            _engine.Apply(t);
            TweakResult u = _engine.Undo(t);
            Assert.False(u.Success);
        }

        [Fact]
        public void Action_tweaks_leave_no_persistent_state()
        {
            bool ran = false;
            Tweak t = new Tweak("ut5", TweakCategory.Basics, "UT5", "Einmalige Aktion").OneShot()
                .Custom("Aktion", (c, d) => { ran = true; return OpOutcome.Applied; }, null);
            TweakResult r = _engine.Apply(t);
            Assert.True(r.Success && ran);
            Assert.Equal(TweakStatus.Inactive, _engine.GetStatus(t));
        }

        [Fact]
        public void Preset_runner_skips_dangerous_tweaks()
        {
            Tweak safe = new Tweak("p1", TweakCategory.Basics, "P1", "Sicher").InPresets("X").Dword(Root + @"\p", "A", 1, null);
            Tweak danger = new Tweak("p2", TweakCategory.Basics, "P2", "Gefährlich").RiskLevel(TweakRisk.Dangerous).InPresets("X").Dword(Root + @"\p", "B", 1, null);
            var results = _engine.RunPreset("X", new[] { safe, danger }, null, System.Threading.CancellationToken.None);
            Assert.Single(results);
            Assert.Equal(1, Reg.GetInt(Root + @"\p", "A"));
            Assert.Null(Reg.GetValue(Root + @"\p", "B"));
        }
    }
}
