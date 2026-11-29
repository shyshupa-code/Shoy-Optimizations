using System;
using System.IO;
using System.Linq;
using Shoy.Core.Infrastructure;
using Shoy.Core.Services;
using Xunit;

namespace Shoy.Tests
{
    public class InfrastructureTests : IDisposable
    {
        private const string Key = @"HKCU\Software\shoy_unittest_reg";
        public InfrastructureTests() { Reg.DeleteKeyTree(Key); }
        public void Dispose() { Reg.DeleteKeyTree(Key); }

        [Fact]
        public void Registry_snapshot_roundtrip_for_all_types()
        {
            Reg.SetDword(Key, "D", -1);
            Reg.SetString(Key, "S", "text mit | Zeichen");
            Reg.SetValue(Key, "B", new byte[] { 1, 2, 3, 255 }, RegKind.Binary);
            Reg.SetValue(Key, "M", new[] { "a", "b" }, RegKind.MultiString);
            string d = Reg.Snapshot(Key, "D"), s = Reg.Snapshot(Key, "S"), b = Reg.Snapshot(Key, "B"), m = Reg.Snapshot(Key, "M"), n = Reg.Snapshot(Key, "Nope");
            Assert.Equal("-", n);
            Reg.SetDword(Key, "D", 1); Reg.SetString(Key, "S", "x"); Reg.SetValue(Key, "B", new byte[] { 0 }, RegKind.Binary); Reg.SetValue(Key, "M", new[] { "z" }, RegKind.MultiString);
            Reg.RestoreSnapshot(Key, "D", d); Reg.RestoreSnapshot(Key, "S", s); Reg.RestoreSnapshot(Key, "B", b); Reg.RestoreSnapshot(Key, "M", m);
            Assert.Equal(-1, Reg.GetInt(Key, "D"));
            Assert.Equal("text mit | Zeichen", Reg.GetString(Key, "S"));
            Assert.True(((byte[])Reg.GetValue(Key, "B")).SequenceEqual(new byte[] { 1, 2, 3, 255 }));
            Assert.True(((string[])Reg.GetValue(Key, "M")).SequenceEqual(new[] { "a", "b" }));
        }

        [Fact]
        public void Restoring_absent_snapshot_deletes_the_value()
        {
            Reg.SetDword(Key, "X", 3);
            Reg.RestoreSnapshot(Key, "X", "-");
            Assert.Null(Reg.GetValue(Key, "X"));
        }

        [Fact]
        public void Wildcard_matching_works()
        {
            Assert.True(Wildcard.IsMatch("EasyAntiCheat_EOS", "EasyAntiCheat*"));
            Assert.True(Wildcard.IsMatch("NvTmRep_CrashReport1", "NvTm*"));
            Assert.False(Wildcard.IsMatch("Spooler", "Spool"));
            Assert.True(Wildcard.IsMatch("abc", "a?c"));
        }

        [Theory]
        [InlineData("lsass", 700)] [InlineData("csrss", 600)] [InlineData("winlogon", 650)] [InlineData("svchost", 1200)] [InlineData("MsMpEng", 2000)]
        [InlineData("EasyAntiCheat_EOS", 3000)] [InlineData("System", 4)]
        public void Critical_processes_are_protected(string name, int pid)
        {
            Assert.Equal(ProtectionLevel.Critical, ProcessProtection.Evaluate(name, pid).Level);
        }

        [Fact]
        public void Explorer_needs_caution_and_normal_apps_are_free()
        {
            Assert.Equal(ProtectionLevel.Caution, ProcessProtection.Evaluate("explorer", 1000).Level);
            Assert.Equal(ProtectionLevel.None, ProcessProtection.Evaluate("notepad", 1000).Level);
        }

        [Fact]
        public void Kill_refuses_critical_processes_and_self()
        {
            string msg;
            Assert.False(ProcessService.Kill(4, false, out msg));
            Assert.False(ProcessService.Kill(System.Diagnostics.Process.GetCurrentProcess().Id, false, out msg));
        }

        [Theory]
        [InlineData("RpcSs")] [InlineData("EventLog")] [InlineData("Audiosrv")] [InlineData("WinDefend")] [InlineData("wuauserv")] [InlineData("EasyAntiCheat_EOS")]
        public void Core_services_are_protected(string name) { Assert.True(ServiceProtection.IsProtected(name)); }

        [Fact]
        public void Service_start_words_map_correctly()
        {
            Assert.Equal("disabled", ServiceControl.StartWord(4, false));
            Assert.Equal("demand", ServiceControl.StartWord(3, false));
            Assert.Equal("auto", ServiceControl.StartWord(2, false));
            Assert.Equal("delayed-auto", ServiceControl.StartWord(2, true));
        }

        [Fact]
        public void Cleanup_never_touches_system_folders()
        {
            Assert.False(CleanupService.IsAllowed(@"C:\"));
            Assert.False(CleanupService.IsAllowed(Environment.GetEnvironmentVariable("SystemRoot")));
            Assert.False(CleanupService.IsAllowed(Path.Combine(Environment.GetEnvironmentVariable("SystemRoot"), "System32")));
            Assert.False(CleanupService.IsAllowed(Environment.GetEnvironmentVariable("USERPROFILE")));
            Assert.False(CleanupService.IsAllowed(Environment.GetEnvironmentVariable("ProgramFiles")));
            Assert.Equal(0, CleanupService.CleanDirectoryContents(Environment.GetEnvironmentVariable("SystemRoot")));
        }

        [Fact]
        public void Cleanup_deletes_inside_temp_and_counts_bytes()
        {
            string dir = Path.Combine(Path.GetTempPath(), "shoy_ut_clean_" + Guid.NewGuid().ToString("N").Substring(0, 6));
            Directory.CreateDirectory(Path.Combine(dir, "sub"));
            File.WriteAllText(Path.Combine(dir, "a.txt"), "12345");
            File.WriteAllText(Path.Combine(dir, "sub", "b.txt"), "123");
            Assert.Equal(8, CleanupService.CleanDirectoryContents(dir));
            Assert.Empty(Directory.GetFiles(dir, "*", SearchOption.AllDirectories));
            Directory.Delete(dir, true);
        }

        [Fact]
        public void Format_bytes_is_readable()
        {
            Assert.Equal("0 B", CleanupService.FormatBytes(0));
            Assert.Equal("1.0 KB", CleanupService.FormatBytes(1024).Replace(",", "."));
            Assert.Equal("1.5 MB", CleanupService.FormatBytes(1572864).Replace(",", "."));
        }

        [Theory]
        [InlineData("\"C:\\Program Files\\App\\app.exe\" --silent", "C:\\Program Files\\App\\app.exe")]
        [InlineData("C:\\Tools\\run.exe /x", "C:\\Tools\\run.exe")]
        public void Startup_command_parsing(string command, string expected)
        {
            Assert.Equal(expected, StartupManager.ExtractExecutable(command));
        }

        [Fact]
        public void Live_system_data_is_real()
        {
            SystemMonitor m = new SystemMonitor();
            m.Sample(false);
            System.Threading.Thread.Sleep(500);
            SystemSnapshot s = m.Sample(true);
            Assert.InRange(s.CpuPercent, 0, 100);
            Assert.True(s.RamTotalGb > 0.5);
            Assert.True(s.ProcessCount > 5);
            Assert.NotEmpty(s.Drives);
        }

        [Fact]
        public void Process_list_contains_this_test_process()
        {
            ProcessService ps = new ProcessService();
            var list = ps.Sample();
            Assert.Contains(list, p => p.Pid == System.Diagnostics.Process.GetCurrentProcess().Id);
        }

        [Fact]
        public void Selftest_passes_on_this_machine()
        {
            var results = SelfTest.Run();
            var failed = results.Where(c => !c.Passed && !c.InfoOnly).Select(c => c.Name + ": " + c.Detail).ToList();
            Assert.True(failed.Count == 0, string.Join("\n", failed));
        }
    }
}
