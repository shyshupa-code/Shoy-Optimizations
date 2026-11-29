using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Management;
using System.Net.NetworkInformation;
using System.Text;
using System.Text.RegularExpressions;
using Shoy.Core.Infrastructure;
using Shoy.Core.Services;

namespace Shoy.Core.Tweaks
{
    /// <summary>Wiederverwendbare Bausteine für Tweaks, die mehr als einen Registrywert ändern.</summary>
    internal static class Ps
    {
        public static List<string> Lines(string script, int timeoutMs = 60000)
        {
            RunResult r = ProcessRunner.RunPowerShell(script, timeoutMs);
            return (r.Output ?? "").Split(new[] { '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries).Select(s => s.Trim()).Where(s => s.Length > 0).ToList();
        }

        public static string Q(string s) { return "'" + (s ?? "").Replace("'", "''") + "'"; }
    }

    internal static class TweakActions
    {
        // ------------------------------------------------------------------------------------------------ Eingabe
        public static void ApplyMouseFromRegistry()
        {
            const string m = @"HKCU\Control Panel\Mouse";
            int speed = ParseInt(Reg.GetString(m, "MouseSpeed"), 1);
            int t1 = ParseInt(Reg.GetString(m, "MouseThreshold1"), 6);
            int t2 = ParseInt(Reg.GetString(m, "MouseThreshold2"), 10);
            int sens = ParseInt(Reg.GetString(m, "MouseSensitivity"), 10);
            try
            {
                NativeMethods.SystemParametersInfo(0x0004, 0, new int[] { t1, t2, speed }, 3);
                NativeMethods.SystemParametersInfo(0x0071, 0, (IntPtr)sens, 3);
            }
            catch (Exception ex) { Log.Warn("Maus live: " + ex.Message); }
        }

        public static void ApplyKeyboardFromRegistry()
        {
            const string k = @"HKCU\Control Panel\Keyboard";
            int speed = ParseInt(Reg.GetString(k, "KeyboardSpeed"), 31);
            int delay = ParseInt(Reg.GetString(k, "KeyboardDelay"), 1);
            try
            {
                NativeMethods.SystemParametersInfo(0x000B, (uint)speed, IntPtr.Zero, 3);
                NativeMethods.SystemParametersInfo(0x0017, (uint)delay, IntPtr.Zero, 3);
            }
            catch (Exception ex) { Log.Warn("Tastatur live: " + ex.Message); }
        }

        public static int ParseInt(string s, int fallback)
        {
            int v;
            return int.TryParse(s, out v) ? v : fallback;
        }

        // ------------------------------------------------------------------------------------------------ USB MSI
        public static List<string> UsbControllerIds()
        {
            return Wmi.Query("SELECT DeviceID, Name FROM Win32_PnPEntity WHERE PNPClass = 'USB'")
                .Where(r => Wmi.Str(r, "DeviceID").StartsWith("PCI\\", StringComparison.OrdinalIgnoreCase) &&
                            Regex.IsMatch(Wmi.Str(r, "Name"), "xHCI|Extensible Host|USB 3", RegexOptions.IgnoreCase))
                .Select(r => Wmi.Str(r, "DeviceID")).ToList();
        }

        public static OpOutcome ApplyUsbMsi(TweakContext ctx, OpData data)
        {
            List<string> ids = UsbControllerIds();
            if (ids.Count == 0) { ctx.Info("   Kein PCI-USB-xHCI-Controller gefunden – nichts geändert."); return OpOutcome.Skipped; }
            foreach (string id in ids)
            {
                string b = @"HKLM\SYSTEM\CurrentControlSet\Enum\" + id + @"\Device Parameters\Interrupt Management";
                data.CaptureReg(b + @"\MessageSignalledInterruptProperties", "MSISupported");
                data.CaptureReg(b + @"\Affinity Policy", "DevicePriority");
                Reg.SetDword(b + @"\MessageSignalledInterruptProperties", "MSISupported", 1);
                Reg.SetDword(b + @"\Affinity Policy", "DevicePriority", 3);
                ctx.Info("   MSI-Modus und hohe Interrupt-Priorität: " + id);
            }
            return OpOutcome.Applied;
        }

        // ------------------------------------------------------------------------------------------------ Timer (bcdedit)
        private static bool BcdHas(string element)
        {
            RunResult r = ProcessRunner.Run("bcdedit.exe", "/enum {current}", 15000);
            if (!r.Ok) return false;
            return Regex.IsMatch(r.Output, "^\\s*" + Regex.Escape(element) + "\\s", RegexOptions.Multiline | RegexOptions.IgnoreCase);
        }

        public static OpOutcome ApplyTimer(TweakContext ctx, OpData data)
        {
            if (!data.Has("bcd:dyn")) data.Set("bcd:dyn", BcdHas("disabledynamictick") ? "1" : "0");
            if (!data.Has("bcd:hpet")) data.Set("bcd:hpet", BcdHas("useplatformclock") ? "1" : "0");
            if (!ctx.IsLaptop) ProcessRunner.Run("bcdedit.exe", "/set disabledynamictick yes", 15000);
            else ctx.Info("   Laptop: Dynamic Tick bleibt unverändert");
            ProcessRunner.Run("bcdedit.exe", "/deletevalue useplatformclock", 15000);
            return OpOutcome.Applied;
        }

        public static void UndoTimer(TweakContext ctx, OpData data, bool hasSnapshot)
        {
            if (!hasSnapshot || data.Get("bcd:dyn") != "1") ProcessRunner.Run("bcdedit.exe", "/deletevalue disabledynamictick", 15000);
            if (hasSnapshot && data.Get("bcd:hpet") == "1") ProcessRunner.Run("bcdedit.exe", "/set useplatformclock true", 15000);
        }

        // ------------------------------------------------------------------------------------------------ Wiederherstellungspunkt
        public static OpOutcome CreateRestorePoint(TweakContext ctx, OpData data)
        {
            const string key = @"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore";
            string previous = Reg.Snapshot(key, "SystemRestorePointCreationFrequency");
            try
            {
                Reg.SetDword(key, "SystemRestorePointCreationFrequency", 0);
                using (ManagementClass mc = new ManagementClass(@"\\.\root\default", "SystemRestore", null))
                {
                    try { mc.InvokeMethod("Enable", new object[] { SystemEnvironment.SystemDriveRoot }); } catch (Exception) { }
                    object result = mc.InvokeMethod("CreateRestorePoint", new object[] { "shoy", 12, 100 });
                    uint code = result == null ? 1u : Convert.ToUInt32(result);
                    if (code == 0) { ctx.Info("   Wiederherstellungspunkt 'shoy' erstellt."); return OpOutcome.Applied; }
                    ctx.Warn("Wiederherstellungspunkt nicht erstellt (Code " + code + "). Ist der Computerschutz aktiviert?");
                    return OpOutcome.Failed;
                }
            }
            catch (Exception ex)
            {
                ctx.Warn("Wiederherstellungspunkt nicht möglich: " + ex.Message);
                return OpOutcome.Failed;
            }
            finally
            {
                try { Reg.RestoreSnapshot(key, "SystemRestorePointCreationFrequency", previous); } catch (Exception) { }
            }
        }

        // ------------------------------------------------------------------------------------------------ Energieplan "shoy"
        private const string PlanGuid = "5a0c1d93-2b7e-4f38-9e6a-b1d4c7f20a85";

        private struct PlanValue
        {
            public string Sub, Setting; public long Ac, Dc;
            public PlanValue(string sub, string setting, long ac, long dc) { Sub = sub; Setting = setting; Ac = ac; Dc = dc; }
        }

        private static readonly PlanValue[] PlanValues =
        {
            new PlanValue("54533251-82be-4824-96c1-47b60b740d00", "893dee8e-2bef-41e0-89c6-b55d0929964c", 100, 10),
            new PlanValue("54533251-82be-4824-96c1-47b60b740d00", "bc5038f7-23e0-4960-96da-33abaf5935ec", 100, 100),
            new PlanValue("54533251-82be-4824-96c1-47b60b740d00", "be337238-0d82-4146-a960-4f3749d470c7", 2, 3),
            new PlanValue("54533251-82be-4824-96c1-47b60b740d00", "0cc5b647-c1df-4637-891a-dec35c318583", 100, 25),
            new PlanValue("54533251-82be-4824-96c1-47b60b740d00", "ea062031-0e34-4ff1-9b6d-eb1059334028", 100, 100),
            new PlanValue("54533251-82be-4824-96c1-47b60b740d00", "36687f9e-e3a5-4dbf-b1dc-15eb381c6863", 0, 30),
            new PlanValue("54533251-82be-4824-96c1-47b60b740d00", "3b04d4fd-1cc7-4f23-ab1c-d1337819c4bb", 0, 1),
            new PlanValue("54533251-82be-4824-96c1-47b60b740d00", "94d3a615-a899-4ac5-ae2b-e4d8f634367f", 1, 0),
            new PlanValue("0012ee47-9041-4b5d-9b77-535fba8b1442", "6738e2c4-e8a5-4a42-b16a-e040e769756e", 0, 600),
            new PlanValue("2a737441-1930-4402-8d77-b2bebba308a3", "48e6b7a6-50f5-4782-a5d4-53bb8f07e226", 0, 1),
            new PlanValue("2a737441-1930-4402-8d77-b2bebba308a3", "d4e98f31-5ffe-4ce1-be31-1b38b384c009", 0, 1),
            new PlanValue("501a4d13-42af-4429-9fd1-a8218c268e20", "ee12f906-d277-404b-b6da-e5fa1a576df5", 0, 1),
            new PlanValue("19cbb8fa-5279-450e-9fac-8a3d5fedd0c1", "12bbebe6-58d6-4636-95bb-3217ef867c1a", 0, 1),
            new PlanValue("44f3beca-a7c0-460e-9df2-bb8b99e0cba6", "3619c3f2-afb2-4afc-b0e9-e7fef372de36", 2, 1),
            new PlanValue("e276e160-7cb0-43c6-b20b-73f5dce39954", "a1662ab2-9d34-4e53-ba8b-2639b9e20857", 3, 2),
            new PlanValue("0d7dbae2-4294-402a-ba8e-26777e8488cd", "309dce9b-bef4-4119-9921-a851fb12f0f4", 1, 1),
            new PlanValue("54533251-82be-4824-96c1-47b60b740d00", "45bcc044-d885-43e2-8605-ee0ec6e96b59", 100, 60),
            new PlanValue("54533251-82be-4824-96c1-47b60b740d00", "be337239-0d82-4146-a960-4f3749d470c7", 2, 3),
            new PlanValue("54533251-82be-4824-96c1-47b60b740d00", "45bcc045-d885-43e2-8605-ee0ec6e96b59", 100, 60),
            new PlanValue("54533251-82be-4824-96c1-47b60b740d00", "36687f9e-e3a5-4dbf-b1dc-15eb381c6864", 0, 30),
            new PlanValue("5fb4938d-1ee8-4b0f-9a3c-5036b0ab995c", "dd848b2a-8a5d-4451-9ae2-39cd41658f6c", 3, 1),
            new PlanValue("7516b95f-f776-4464-8c53-06167f40cc99", "3c0bc021-c8a8-4e07-a973-6b14cbcb2b7e", 900, 300)
        };

        public static OpOutcome CreatePowerPlan(TweakContext ctx, OpData data)
        {
            if (!data.Has("plan:previous")) data.Set("plan:previous", PowerCfg.ActiveGuid() ?? "381b4222-f694-41f0-9685-ff5bb260df2e");
            string previous = data.Get("plan:previous");
            if (string.Equals(previous, PlanGuid, StringComparison.OrdinalIgnoreCase)) previous = "381b4222-f694-41f0-9685-ff5bb260df2e";
            PowerCfg.Activate(previous);
            PowerCfg.Run("/delete " + PlanGuid);
            RunResult dup = PowerCfg.Run("/duplicatescheme e9a42b02-d5df-448d-aa00-03f14749eb61 " + PlanGuid);
            if (!dup.Ok) dup = PowerCfg.Run("/duplicatescheme 8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c " + PlanGuid);
            if (!dup.Ok) dup = PowerCfg.Run("/duplicatescheme 381b4222-f694-41f0-9685-ff5bb260df2e " + PlanGuid);
            if (!PowerCfg.Run("/query " + PlanGuid).Ok) { ctx.Warn("Der Energieplan konnte auf diesem System nicht erstellt werden."); return OpOutcome.Failed; }
            PowerCfg.Run("/changename " + PlanGuid + " \"shoy\" \"shoy - Höchstleistungsplan\"");
            int skipped = 0;
            foreach (PlanValue v in PlanValues)
            {
                if (!PowerCfg.SetAc(PlanGuid, v.Sub, v.Setting, v.Ac)) { skipped++; continue; }
                PowerCfg.SetDc(PlanGuid, v.Sub, v.Setting, ctx.IsLaptop ? v.Dc : v.Ac);
            }
            if (skipped > 0) ctx.Info("   " + skipped + " Planeinstellungen existieren auf diesem PC nicht und wurden übersprungen.");
            PowerCfg.Activate(PlanGuid);
            ctx.Info(ctx.IsLaptop ? "   Laptop-Profil: volle Leistung am Netz, ausgewogen im Akkubetrieb" : "   PC-Profil: dauerhaft volle Leistung");
            return OpOutcome.Applied;
        }

        public static void RemovePowerPlan(TweakContext ctx, OpData data, bool hasSnapshot)
        {
            string prev = hasSnapshot ? data.Get("plan:previous") : null;
            bool exists = !string.IsNullOrEmpty(prev) && PowerCfg.List().Any(p => p.Guid == prev.ToLowerInvariant());
            PowerCfg.Activate(exists && !string.Equals(prev, PlanGuid, StringComparison.OrdinalIgnoreCase) ? prev : "381b4222-f694-41f0-9685-ff5bb260df2e");
            PowerCfg.Run("/delete " + PlanGuid);
        }

        // ------------------------------------------------------------------------------------------------ Netzwerk
        public static List<NetworkInterface> ActivePhysicalAdapters()
        {
            return NetworkInterface.GetAllNetworkInterfaces()
                .Where(n => n.OperationalStatus == OperationalStatus.Up &&
                            (n.NetworkInterfaceType == NetworkInterfaceType.Ethernet || n.NetworkInterfaceType == NetworkInterfaceType.Wireless80211 ||
                             n.NetworkInterfaceType == NetworkInterfaceType.GigabitEthernet) &&
                            !Regex.IsMatch(n.Description ?? "", "Virtual|VPN|Hyper-V|VMware|TAP|Loopback|Bluetooth", RegexOptions.IgnoreCase))
                .ToList();
        }

        public static OpOutcome ApplyNagle(TweakContext ctx, OpData data)
        {
            int n = 0;
            foreach (NetworkInterface ad in ActivePhysicalAdapters())
            {
                string k = @"HKLM\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\" + ad.Id;
                if (!Reg.KeyExists(k)) continue;
                data.CaptureReg(k, "TcpAckFrequency"); data.CaptureReg(k, "TCPNoDelay"); data.CaptureReg(k, "TcpDelAckTicks");
                Reg.SetDword(k, "TcpAckFrequency", 1); Reg.SetDword(k, "TCPNoDelay", 1); Reg.SetDword(k, "TcpDelAckTicks", 0);
                n++;
            }
            ctx.Info("   Nagle-Algorithmus aus auf " + n + " Adapter(n)");
            return n > 0 ? OpOutcome.Applied : OpOutcome.Skipped;
        }

        private static IEnumerable<string> AdapterClassKeys(string netCfgInstanceId)
        {
            const string cls = @"HKLM\SYSTEM\CurrentControlSet\Control\Class\{4d36e972-e325-11ce-bfc1-08002be10318}";
            foreach (string sub in Reg.SubKeyNames(cls))
            {
                if (!Regex.IsMatch(sub, "^\\d{4}$")) continue;
                string k = cls + "\\" + sub;
                string id = Reg.GetString(k, "NetCfgInstanceId");
                if (string.Equals(id, netCfgInstanceId, StringComparison.OrdinalIgnoreCase)) yield return k;
            }
        }

        public static OpOutcome ApplyEthernetTuning(TweakContext ctx, OpData data)
        {
            string[] keywords = { "*EEE", "EnableGreenEthernet", "AdvancedEEE", "*FlowControl", "*LsoV2IPv4", "*LsoV2IPv6", "*InterruptModeration" };
            int changed = 0;
            foreach (NetworkInterface ad in ActivePhysicalAdapters().Where(a => a.NetworkInterfaceType != NetworkInterfaceType.Wireless80211))
            {
                foreach (string k in AdapterClassKeys(ad.Id))
                {
                    foreach (string kw in keywords)
                    {
                        if (Reg.GetValue(k, kw) == null) continue;
                        data.CaptureReg(k, kw);
                        Reg.SetString(k, kw, "0");
                        changed++;
                    }
                }
            }
            ctx.Info("   Ethernet-Treiberoptionen angepasst: " + changed + " (wirksam nach Neustart des Adapters bzw. des PCs)");
            return changed > 0 ? OpOutcome.Applied : OpOutcome.Skipped;
        }

        public static OpOutcome ApplyWlanTuning(TweakContext ctx, OpData data)
        {
            List<string> names = ActivePhysicalAdapters().Where(a => a.NetworkInterfaceType == NetworkInterfaceType.Wireless80211).Select(a => a.Name).ToList();
            if (names.Count == 0) return OpOutcome.Skipped;
            int done = 0;
            foreach (string name in names)
            {
                string script =
                    "$n = " + Ps.Q(name) + "; foreach ($p in @(Get-NetAdapterAdvancedProperty -Name $n -ErrorAction SilentlyContinue)) { " +
                    "$dn = [string]$p.DisplayName; $valid = @($p.ValidDisplayValues); $want = $null; " +
                    "if ($dn -match 'Roaming') { foreach ($v in $valid) { if ($v -match 'Lowest|^1\\.|Minimum|Niedrig') { $want = $v; break } } } " +
                    "elseif ($dn -match 'MIMO') { foreach ($v in $valid) { if ($v -match 'No SMPS|Disabled|Aus|Kein') { $want = $v; break } } } " +
                    "elseif ($dn -match 'Background Scan|Scan When Associated|Hintergrund') { foreach ($v in $valid) { if ($v -match 'Disabled|Off|Aus') { $want = $v; break } } } " +
                    "if ($want) { try { Set-NetAdapterAdvancedProperty -Name $n -DisplayName $dn -DisplayValue $want -ErrorAction Stop; Write-Output ('CHG|' + $dn + '|' + [string]$p.DisplayValue) } catch { } } }";
                foreach (string line in Ps.Lines(script, 90000))
                {
                    string[] f = line.Split('|');
                    if (f.Length >= 3 && f[0] == "CHG")
                    {
                        string key = "wlan:" + name + "|" + f[1];
                        if (!data.Has(key)) data.Set(key, f[2]);
                        done++;
                    }
                }
            }
            ctx.Info(done > 0 ? "   WLAN-Optionen angepasst: " + done : "   WLAN-Treiber bietet keine Roaming-/MIMO-/Hintergrundscan-Optionen");
            return done > 0 ? OpOutcome.Applied : OpOutcome.Skipped;
        }

        public static void UndoWlanTuning(TweakContext ctx, OpData data, bool hasSnapshot)
        {
            foreach (string key in data.Values.Keys.Where(k => k.StartsWith("wlan:", StringComparison.Ordinal)).ToList())
            {
                string body = key.Substring(5);
                int bar = body.LastIndexOf('|');
                if (bar < 0) continue;
                Ps.Lines("Set-NetAdapterAdvancedProperty -Name " + Ps.Q(body.Substring(0, bar)) + " -DisplayName " + Ps.Q(body.Substring(bar + 1)) +
                         " -DisplayValue " + Ps.Q(data.Get(key)) + " -ErrorAction SilentlyContinue", 60000);
            }
        }

        public static void ApplyTcpGlobals(TweakContext ctx)
        {
            foreach (string a in new[] { "autotuninglevel=normal", "rss=enabled", "ecncapability=disabled", "timestamps=disabled" })
                ProcessRunner.Run("netsh.exe", "int tcp set global " + a, 15000);
            ProcessRunner.Run("netsh.exe", "int tcp set heuristics disabled", 15000);
        }

        // NIC-Energiesparen: Zustand pro Adapter sichern und wiederherstellen
        public static OpOutcome ApplyNicPowerOff(TweakContext ctx, OpData data, bool wifiToo)
        {
            string script =
                "foreach ($a in @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue)) { try { " +
                "$pm = Get-NetAdapterPowerManagement -Name $a.Name -ErrorAction Stop; Write-Output ('NIC|' + $a.Name + '|' + [string]$pm.AllowComputerToTurnOffDevice + '|' + [string]$a.PhysicalMediaType) } catch { } }";
            int n = 0;
            foreach (string line in Ps.Lines(script))
            {
                string[] f = line.Split('|');
                if (f.Length < 4 || f[0] != "NIC") continue;
                bool wifi = Regex.IsMatch(f[3], "802\\.11");
                if (wifi && !wifiToo) continue;
                if (f[2] != "Enabled" && f[2] != "Disabled") continue;
                if (!data.Has("nic:" + f[1])) data.Set("nic:" + f[1], f[2]);
                if (f[2] == "Enabled")
                {
                    Ps.Lines("Set-NetAdapterPowerManagement -Name " + Ps.Q(f[1]) + " -AllowComputerToTurnOffDevice Disabled -ErrorAction SilentlyContinue", 30000);
                }
                n++;
            }
            ctx.Info("   Netzwerkadapter ohne Energiesparen: " + n);
            return n > 0 ? OpOutcome.Applied : OpOutcome.Skipped;
        }

        public static void UndoNicPower(TweakContext ctx, OpData data, bool hasSnapshot)
        {
            foreach (string key in data.Values.Keys.Where(k => k.StartsWith("nic:", StringComparison.Ordinal)).ToList())
            {
                if (data.Get(key) == "Enabled")
                    Ps.Lines("Set-NetAdapterPowerManagement -Name " + Ps.Q(key.Substring(4)) + " -AllowComputerToTurnOffDevice Enabled -ErrorAction SilentlyContinue", 30000);
            }
            if (!hasSnapshot)
                Ps.Lines("foreach ($a in @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue)) { Set-NetAdapterPowerManagement -Name $a.Name -AllowComputerToTurnOffDevice Enabled -ErrorAction SilentlyContinue }", 60000);
        }

        public static OpOutcome ApplyRscOff(TweakContext ctx, OpData data)
        {
            List<string> before = Ps.Lines(
                "try { Write-Output ('GLOBAL|' + [string](Get-NetOffloadGlobalSetting -ErrorAction Stop).ReceiveSegmentCoalescing) } catch { }; " +
                "foreach ($r in @(Get-NetAdapterRsc -ErrorAction SilentlyContinue)) { Write-Output ('NIC|' + $r.Name + '|' + [string]$r.IPv4Enabled + '|' + [string]$r.IPv6Enabled) }");
            foreach (string line in before)
            {
                string[] f = line.Split('|');
                if (f[0] == "GLOBAL" && f.Length > 1 && !data.Has("rsc:global")) data.Set("rsc:global", f[1]);
                if (f[0] == "NIC" && f.Length > 3 && !data.Has("rsc:" + f[1])) data.Set("rsc:" + f[1], f[2] + "|" + f[3]);
            }
            Ps.Lines("try { Set-NetOffloadGlobalSetting -ReceiveSegmentCoalescing Disabled -ErrorAction Stop } catch { }; " +
                     "foreach ($a in @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue)) { try { Disable-NetAdapterRsc -Name $a.Name -ErrorAction Stop } catch { } }", 90000);
            return before.Count > 0 ? OpOutcome.Applied : OpOutcome.Skipped;
        }

        public static void UndoRscOff(TweakContext ctx, OpData data, bool hasSnapshot)
        {
            if (!hasSnapshot)
            {
                Ps.Lines("try { Set-NetOffloadGlobalSetting -ReceiveSegmentCoalescing Enabled -ErrorAction Stop } catch { }; " +
                         "foreach ($a in @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue)) { try { Enable-NetAdapterRsc -Name $a.Name -ErrorAction Stop } catch { } }", 90000);
                return;
            }
            if (data.Get("rsc:global") == "True" || data.Get("rsc:global") == "Enabled")
                Ps.Lines("try { Set-NetOffloadGlobalSetting -ReceiveSegmentCoalescing Enabled -ErrorAction Stop } catch { }", 60000);
            foreach (string key in data.Values.Keys.Where(k => k.StartsWith("rsc:", StringComparison.Ordinal) && k != "rsc:global").ToList())
            {
                string[] f = data.Get(key).Split('|');
                string name = key.Substring(4);
                if (f[0] == "True") Ps.Lines("try { Enable-NetAdapterRsc -Name " + Ps.Q(name) + " -IPv4 -ErrorAction Stop } catch { }", 30000);
                if (f.Length > 1 && f[1] == "True") Ps.Lines("try { Enable-NetAdapterRsc -Name " + Ps.Q(name) + " -IPv6 -ErrorAction Stop } catch { }", 30000);
            }
        }

        // ------------------------------------------------------------------------------------------------ Grafik
        public static List<string> GpuClassKeys(string pattern)
        {
            const string cls = @"HKLM\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}";
            List<string> keys = new List<string>();
            foreach (string sub in Reg.SubKeyNames(cls))
            {
                if (!Regex.IsMatch(sub, "^\\d{4}$")) continue;
                string k = cls + "\\" + sub;
                string desc = Reg.GetString(k, "DriverDesc") ?? "";
                if (Regex.IsMatch(desc, pattern, RegexOptions.IgnoreCase)) keys.Add(k);
            }
            return keys;
        }

        private const string DxKey = @"HKCU\Software\Microsoft\DirectX\UserGpuPreferences";

        public static void SetDxGlobalSetting(string name, string value)
        {
            string cur = Reg.GetString(DxKey, "DirectXUserGlobalSettings") ?? "";
            List<string> parts = new List<string>();
            foreach (string p in cur.Split(';'))
            {
                string t = p.Trim();
                if (t.Length > 0 && !t.StartsWith(name + "=", StringComparison.OrdinalIgnoreCase)) parts.Add(t);
            }
            if (!string.IsNullOrEmpty(value)) parts.Add(name + "=" + value);
            if (parts.Count == 0) Reg.DeleteValue(DxKey, "DirectXUserGlobalSettings");
            else Reg.SetString(DxKey, "DirectXUserGlobalSettings", string.Join(";", parts) + ";");
        }

        public static OpOutcome ApplyGpuPowerLimit(TweakContext ctx, OpData data, string mode)
        {
            if (ctx.IsLaptop) { ctx.Info("   Laptop: übersprungen, die Kühlung ist nicht dafür ausgelegt."); return OpOutcome.Skipped; }
            string smi = NvidiaSmi.FindExe();
            if (smi == null) { ctx.Info("   nvidia-smi nicht gefunden – erfordert NVIDIA-Karte mit Treiber."); return OpOutcome.Skipped; }
            double? max = NvidiaSmi.QueryNumber(smi, "power.max_limit");
            double? def = NvidiaSmi.QueryNumber(smi, "power.default_limit");
            double? min = NvidiaSmi.QueryNumber(smi, "power.min_limit");
            if (!max.HasValue || !def.HasValue) { ctx.Info("   Diese Karte erlaubt keine Power-Limit-Änderung."); return OpOutcome.Skipped; }
            double target = mode == "max" ? max.Value : def.Value;
            if (min.HasValue && target < min.Value) target = min.Value;
            if (target > max.Value) target = max.Value;
            int w = (int)Math.Floor(target);
            RunResult r = ProcessRunner.Run(smi, "-i 0 -pl " + w, 10000);
            if (r.Ok) { ctx.Info("   Power Limit " + w + " W (bis zum Neustart; Standard der Karte: " + (int)def.Value + " W)"); return OpOutcome.Applied; }
            ctx.Warn("nvidia-smi hat die Änderung abgelehnt.");
            return OpOutcome.Failed;
        }

        public static OpOutcome ApplyGpuClockLock(TweakContext ctx, OpData data)
        {
            if (ctx.IsLaptop) { ctx.Info("   Laptop: übersprungen."); return OpOutcome.Skipped; }
            string smi = NvidiaSmi.FindExe();
            if (smi == null) { ctx.Info("   nvidia-smi nicht gefunden."); return OpOutcome.Skipped; }
            double? max = NvidiaSmi.QueryNumber(smi, "clocks.max.graphics");
            if (!max.HasValue) { ctx.Info("   Maximaltakt nicht lesbar."); return OpOutcome.Skipped; }
            int hi = (int)max.Value;
            int lo = (int)(Math.Round(max.Value * 0.75 / 15.0) * 15);
            RunResult r = ProcessRunner.Run(smi, "-i 0 -lgc " + lo + "," + hi, 10000);
            if (r.Ok) { ctx.Info("   GPU-Takt gesperrt auf " + lo + "-" + hi + " MHz (bis zum Neustart)"); return OpOutcome.Applied; }
            ctx.Warn("nvidia-smi hat die Änderung abgelehnt (ältere Karten unterstützen das nicht).");
            return OpOutcome.Failed;
        }

        // ------------------------------------------------------------------------------------------------ Dienste: Hardware/Ultra
        public static IEnumerable<string> HardwareServices(TweakContext ctx)
        {
            List<string> list = new List<string>();
            if (ctx.IsLaptop) { ctx.Info("   Laptop: Bluetooth, WLAN, Sensoren und Anmelde-Dienste bleiben an."); return list; }
            SystemEnvironment.HardwareFlags hw = SystemEnvironment.Hardware;
            if (!hw.Bluetooth) list.AddRange(new[] { "bthserv", "BthAvctpSvc", "BTAGService", "BluetoothUserService", "DevicesFlowUserSvc" });
            if (!hw.WiFi) list.AddRange(new[] { "WlanSvc", "wcncsvc", "WFDSConMgrSvc" });
            if (!hw.Biometric) list.Add("WbioSrvc");
            if (!hw.Touch) list.Add("TabletInputService");
            list.AddRange(new[] { "SensorService", "SensrSvc", "SensorDataService", "WwanSvc" });
            return list;
        }

        public static IEnumerable<string> UltraServices(TweakContext ctx)
        {
            List<string> list = new List<string>();
            if (SystemEnvironment.IsDomainJoined) { ctx.Info("   Dieser PC ist in einer Domäne – die Ultra-Liste wird übersprungen."); return list; }
            list.AddRange(ServiceLists.Ultra);
            if (SystemEnvironment.IsVirtualMachine) ctx.Info("   Virtuelle Maschine: Hyper-V-Gastdienste bleiben an.");
            else list.AddRange(ServiceLists.UltraGuest);
            list.AddRange(HardwareServices(ctx));
            if (!ctx.IsLaptop && !SystemEnvironment.Hardware.Bluetooth && !SystemEnvironment.Hardware.WiFi) list.Add("RmSvc");
            return list;
        }

        public static OpOutcome WriteServicesLeft(TweakContext ctx, OpData data)
        {
            try
            {
                string file = Path.Combine(AppPaths.Root, "services_left.txt");
                List<string> lines = new List<string> { "Noch laufende Dienste   " + DateTime.Now.ToString("yyyy-MM-dd HH:mm"), "Name | Anzeigename | Starttyp" };
                foreach (var r in Wmi.Query("SELECT Name, DisplayName, StartMode FROM Win32_Service WHERE State = 'Running'").OrderBy(x => Wmi.Str(x, "Name")))
                    lines.Add(Wmi.Str(r, "Name") + " | " + Wmi.Str(r, "DisplayName") + " | " + Wmi.Str(r, "StartMode"));
                Directory.CreateDirectory(AppPaths.Root);
                File.WriteAllLines(file, lines, Encoding.UTF8);
                ctx.Info("   Liste der noch laufenden Dienste: " + file);
                return OpOutcome.Applied;
            }
            catch (Exception) { return OpOutcome.Skipped; }
        }

        // ------------------------------------------------------------------------------------------------ Defender
        public static OpOutcome ApplyDefenderGentle(TweakContext ctx, OpData data)
        {
            List<string> cur = Ps.Lines("try { $p = Get-MpPreference -ErrorAction Stop; Write-Output ('MP|' + [int]$p.ScanAvgCPULoadFactor + '|' + [bool]$p.EnableLowCpuPriority + '|' + [bool]$p.ScanOnlyIfIdleEnabled) } catch { }");
            string line = cur.FirstOrDefault(l => l.StartsWith("MP|", StringComparison.Ordinal));
            if (line == null) { ctx.Info("   Windows-Sicherheit nicht verfügbar (anderer Virenscanner?) – nichts geändert."); return OpOutcome.Skipped; }
            if (!data.Has("mp:orig")) data.Set("mp:orig", line.Substring(3));
            Ps.Lines("Set-MpPreference -ScanAvgCPULoadFactor 10 -EnableLowCpuPriority $true -ScanOnlyIfIdleEnabled $true -ErrorAction SilentlyContinue", 60000);
            return OpOutcome.Applied;
        }

        public static void UndoDefenderGentle(TweakContext ctx, OpData data, bool hasSnapshot)
        {
            int cpu = 50; bool low = false, idle = true;
            string orig = data.Get("mp:orig");
            if (hasSnapshot && orig != null)
            {
                string[] f = orig.Split('|');
                if (f.Length >= 3) { cpu = ParseInt(f[0], 50); low = f[1] == "True"; idle = f[2] == "True"; }
            }
            Ps.Lines("Set-MpPreference -ScanAvgCPULoadFactor " + cpu + " -EnableLowCpuPriority $" + low.ToString().ToLowerInvariant() +
                     " -ScanOnlyIfIdleEnabled $" + idle.ToString().ToLowerInvariant() + " -ErrorAction SilentlyContinue", 60000);
        }

        public static OpOutcome ApplyDefenderExclusions(TweakContext ctx, OpData data)
        {
            List<string> folders = GameLocator.GameFolders();
            if (folders.Count == 0) { ctx.Info("   Keine Spielordner gefunden."); return OpOutcome.Skipped; }
            List<string> existing = Ps.Lines("try { @((Get-MpPreference -ErrorAction Stop).ExclusionPath) | ForEach-Object { Write-Output $_ } } catch { Write-Output '#ERR' }");
            if (existing.Contains("#ERR")) { ctx.Info("   Windows-Sicherheit nicht verfügbar – nichts geändert."); return OpOutcome.Skipped; }
            int n = 0;
            foreach (string d in folders)
            {
                if (existing.Any(e => string.Equals(e, d, StringComparison.OrdinalIgnoreCase))) continue;
                Ps.Lines("Add-MpPreference -ExclusionPath " + Ps.Q(d) + " -ErrorAction SilentlyContinue", 30000);
                data.Set("excl:" + d, "1");
                ctx.Info("   ausgenommen: " + d);
                n++;
            }
            return n > 0 ? OpOutcome.Applied : OpOutcome.Skipped;
        }

        public static void UndoDefenderExclusions(TweakContext ctx, OpData data, bool hasSnapshot)
        {
            foreach (string key in data.Values.Keys.Where(k => k.StartsWith("excl:", StringComparison.Ordinal)).ToList())
                Ps.Lines("Remove-MpPreference -ExclusionPath " + Ps.Q(key.Substring(5)) + " -ErrorAction SilentlyContinue", 30000);
        }
    }
}
