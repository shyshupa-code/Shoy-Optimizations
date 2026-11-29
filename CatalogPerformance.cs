using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using Shoy.Core.Infrastructure;
using Shoy.Core.Services;

namespace Shoy.Core.Tweaks
{
    public static partial class TweakCatalog
    {
        private const string MultimediaProfile = @"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile";
        private const string Prefetch = @"HKLM\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management\PrefetchParameters";
        private const string MemMgmt = @"HKLM\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management";
        private const string Ifeo = @"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\FortniteClient-Win64-Shipping.exe";
        private const string GpuPrefs = @"HKCU\Software\Microsoft\DirectX\UserGpuPreferences";

        private static void AddPerformance(List<Tweak> l)
        {
            // ---------------------------------------------------------------- Maus & Tastatur
            byte[] xNew = { 0,0,0,0,0,0,0,0, 0xC0,0xCC,0x0C,0,0,0,0,0, 0x80,0x99,0x19,0,0,0,0,0, 0x40,0x66,0x26,0,0,0,0,0, 0x00,0x33,0x33,0,0,0,0,0 };
            byte[] yNew = { 0,0,0,0,0,0,0,0, 0,0,0x38,0,0,0,0,0, 0,0,0x70,0,0,0,0,0, 0,0,0xA8,0,0,0,0,0, 0,0,0xE0,0,0,0,0,0 };
            byte[] xOld = { 0,0,0,0,0,0,0,0, 0x15,0x6e,0,0,0,0,0,0, 0,0x40,0x01,0,0,0,0,0, 0x29,0xdc,0x03,0,0,0,0,0, 0,0,0x28,0,0,0,0,0 };
            byte[] yOld = { 0,0,0,0,0,0,0,0, 0xfd,0x11,0x01,0,0,0,0,0, 0,0x24,0x04,0,0,0,0,0, 0,0xfc,0x12,0,0,0,0,0, 0,0xc0,0xbb,0x01,0,0,0,0 };
            const string mouse = @"HKCU\Control Panel\Mouse";
            l.Add(T("input", TweakCategory.Input, "Input-Lag-Profil: Maus 1:1, kleine Eingabepuffer",
                    "Keine Mausbeschleunigung, flache 1:1-Zeigerkurve (exakt bei 100 % Anzeigeskalierung), Zeigergeschwindigkeit 6 von 11 und kleinere Treiberpuffer für Maus und Tastatur (24 statt 100). Der Mausteil wirkt sofort, die Puffer nach einem Neustart.")
                .RiskLevel(TweakRisk.Moderate).Reboot().InPresets(Gaming, Max)
                .Str(mouse, "MouseSpeed", "0", "1").Str(mouse, "MouseThreshold1", "0", "6").Str(mouse, "MouseThreshold2", "0", "10")
                .Str(mouse, "MouseSensitivity", "10", "10").Str(mouse, "SnapToDefaultButton", "0", "0")
                .Bin(mouse, "SmoothMouseXCurve", xNew, xOld).Bin(mouse, "SmoothMouseYCurve", yNew, yOld)
                .Dword(@"HKLM\SYSTEM\CurrentControlSet\Services\mouclass\Parameters", "MouseDataQueueSize", 24, null)
                .Dword(@"HKLM\SYSTEM\CurrentControlSet\Services\kbdclass\Parameters", "KeyboardDataQueueSize", 24, null)
                .Custom("Mauseinstellungen sofort übernehmen (SystemParametersInfo)", (ctx, d) => { TweakActions.ApplyMouseFromRegistry(); return OpOutcome.Applied; },
                        (ctx, d, h) => TweakActions.ApplyMouseFromRegistry()));

            l.Add(T("usbpower", TweakCategory.Input, "Kein USB-/Bluetooth-Energiesparen (Maus, Tastatur, Controller)",
                    "USB Selective Suspend wird im aktiven Energieplan ausgeschaltet, Windows darf USB- und Eingabegeräte nicht mehr abschalten, und Bluetooth-Sender bleiben wach. Der erste Klick nach einer Pause wird nie verzögert. Kostet am Laptop etwas Akku.")
                .RiskLevel(TweakRisk.Moderate).InPresets(Gaming, Max)
                .Add(new PowerSettingOp(new PowerSetting { Sub = "SUB_USB", Setting = "USBSELECTSUSPEND", Ac = 0, Dc = 0, UndoAc = 1, UndoDc = 1 }))
                .Custom("USB-/HID-/Bluetooth-Geräte: „Computer darf das Gerät ausschalten“ deaktivieren (WMI MSPower_DeviceEnable)", (ctx, d) =>
                {
                    int n = 0;
                    foreach (var r in Wmi.Query("SELECT InstanceName, Enable FROM MSPower_DeviceEnable", @"root\wmi"))
                    {
                        string name = Wmi.Str(r, "InstanceName");
                        bool hit = name.StartsWith("HID\\", StringComparison.OrdinalIgnoreCase) || (!ctx.IsLaptop && name.StartsWith("USB\\", StringComparison.OrdinalIgnoreCase));
                        object en; bool enabled = r.TryGetValue("Enable", out en) && en is bool && (bool)en;
                        if (!hit || !enabled) continue;
                        d.Set("pm:" + name, "1");
                        if (SetDevicePower(name, false)) n++;
                    }
                    ctx.Info("   Energiesparen aus bei " + n + " Gerät(en)");
                    return OpOutcome.Applied;
                }, (ctx, d, h) =>
                {
                    foreach (string key in d.Values.Keys.Where(k => k.StartsWith("pm:", StringComparison.Ordinal)).ToList()) SetDevicePower(key.Substring(3), true);
                }));

            l.Add(T("msiusb", TweakCategory.Input, "USB-Controller: MSI-Modus + hohe Interrupt-Priorität",
                    "Schaltet Message Signaled Interrupts ein und setzt die Interrupt-Priorität der USB-xHCI-Controller auf Hoch. Kann die Eingabelatenz senken; auf manchen Mainboards führt es zu USB-Aussetzern. Ursprungswerte werden gesichert.")
                .RiskLevel(TweakRisk.Dangerous).Reboot()
                .Warn("Auf manchen Mainboards verursacht das USB-Aussetzer oder Maus-/Tastaturausfälle. Mit einer USB-unabhängigen Eingabe (z. B. PS/2) oder Wiederherstellungspunkt absichern.")
                .Custom("Registry: Enum\\<USB-xHCI>\\Device Parameters\\Interrupt Management → MSISupported=1, DevicePriority=3 (Werte werden gesichert)", TweakActions.ApplyUsbMsi,
                        (ctx, d, h) => d.RestoreRegs()));

            l.Add(T("coreparking", TweakCategory.Gaming, "CPU-Core-Parking aus",
                    "Hält alle CPU-Kerne wach (Mindestkerne 100 %), damit kein Kern aus dem Tiefschlaf geweckt werden muss, wenn ein Spiel ihn braucht. Verbraucht im Leerlauf etwas mehr Strom.")
                .RiskLevel(TweakRisk.Advanced).InPresets(Gaming, Max)
                .Add(new PowerSettingOp(
                    new PowerSetting { Sub = "SUB_PROCESSOR", Setting = "CPMINCORES", Ac = 100, Dc = 100, DcOnlyOnPc = true, UndoAc = 10, UndoDc = 10 },
                    new PowerSetting { Sub = "SUB_PROCESSOR", Setting = "CPMINCORES1", Ac = 100, Dc = 100, DcOnlyOnPc = true })));

            l.Add(T("timer", TweakCategory.Gaming, "Timer und Scheduler (0,5-ms-Timer)",
                    "Dynamic Tick aus (nur am PC), kein erzwungener HPET-Timer, und jedes Programm, das einen schnellen Timer anfordert, zählt wieder (Windows 10 2004+).")
                .RiskLevel(TweakRisk.Advanced).Reboot().InPresets(Gaming, Max)
                .Custom("Boot-Konfiguration: disabledynamictick=yes (nur PC), useplatformclock entfernen (bcdedit; Ursprung wird gemerkt)", TweakActions.ApplyTimer, TweakActions.UndoTimer)
                .Dword(@"HKLM\SYSTEM\CurrentControlSet\Control\Session Manager\kernel", "GlobalTimerResolutionRequests", 1, null));

            l.Add(T("sysmain", TweakCategory.System, "SysMain (Superfetch) und Prefetch aus",
                    "Stoppt den Dienst SysMain und Windows Prefetch. Spart RAM-Bandbreite und Hintergrund-Lesezugriffe. Auf einer Festplatte können Programme etwas langsamer starten – deshalb vor allem für SSDs.")
                .RiskLevel(TweakRisk.Advanced).InPresets(Max)
                .Add(new ServiceOp("SysMain"))
                .Dword(Prefetch, "EnablePrefetcher", 0, 3).Dword(Prefetch, "EnableSuperfetch", 0, 3));

            l.Add(T("mitigations", TweakCategory.Experimental, "Spectre-/Meltdown-Schutz aus",
                    "Schaltet die CPU-Sicherheitspatches für Spectre und Meltdown aus. Kann in CPU-limitierten Spielen einige Prozent Einzelkernleistung bringen. Der PC ist dann weniger gegen Angriffe geschützt, die Code auf ihm ausführen.")
                .RiskLevel(TweakRisk.Dangerous).Reboot()
                .Warn("Senkt die Sicherheit des PCs. Nicht aktivieren, wenn du im Internet surfst, fremde Software installierst oder der PC mit anderen geteilt wird.")
                .Dword(MemMgmt, "FeatureSettingsOverride", 3, null).Dword(MemMgmt, "FeatureSettingsOverrideMask", 3, null));

            l.Add(T("pcieaspm", TweakCategory.System, "PCIe-Energiesparmodus (Link State) aus",
                    "Deaktiviert das PCIe-Link-State-Energiesparen im aktiven Energieplan. Kann Leerlaufverbrauch und Wärme erhöhen; am Laptop nur am Netzteil sinnvoll.")
                .RiskLevel(TweakRisk.Advanced)
                .Add(new PowerSettingOp(new PowerSetting { Sub = "SUB_PCIEXPRESS", Setting = "ASPM", Ac = 0, Dc = 0, UndoAc = 1, UndoDc = 1 })));

            // ---------------------------------------------------------------- Gaming
            l.Add(T("gamemode", TweakCategory.Gaming, "Spielmodus ein",
                    "Windows gibt dem laufenden Spiel Priorität und hält Updates und Treiberinstallationen zurück.")
                .InPresets(Standard, Gaming, Max)
                .Dword(@"HKCU\Software\Microsoft\GameBar", "AllowAutoGameMode", 1, null)
                .Dword(@"HKCU\Software\Microsoft\GameBar", "AutoGameModeEnabled", 1, null));

            l.Add(T("fso", TweakCategory.Gaming, "Vollbildoptimierungen aus",
                    "Nutzt für Spiele den klassischen exklusiven Vollbildmodus, was die Eingabeverzögerung senkt.")
                .InPresets(Gaming, Max)
                .Dword(@"HKCU\System\GameConfigStore", "GameDVR_FSEBehaviorMode", 2, 0)
                .Dword(@"HKCU\System\GameConfigStore", "GameDVR_HonorUserFSEBehaviorMode", 1, null)
                .Dword(@"HKCU\System\GameConfigStore", "GameDVR_DXGIHonorFSEWindowsCompatible", 1, null)
                .Dword(@"HKCU\System\GameConfigStore", "GameDVR_EFSEFeatureFlags", 0, null));

            l.Add(T("fortnite", TweakCategory.Gaming, "Fortnite-Prozess-Tweaks",
                    "Hohe CPU- und Datenträger-Priorität für Fortnite, Vollbildoptimierungen aus und die schnelle Grafikkarte dafür.")
                .RiskLevel(TweakRisk.Moderate).InPresets(Standard, Gaming, Max)
                .Add(new RegValueOp(Ifeo + @"\PerfOptions", "CpuPriorityClass", 3, RegKind.DWord, null) { UndoDeleteKeyPath = Ifeo })
                .Dword(Ifeo + @"\PerfOptions", "IoPriority", 3, null)
                .Custom("Fortnite-EXE: Kompatibilitäts-Flags (Vollbildoptimierung aus) und GPU-Präferenz „Hohe Leistung“ setzen", (ctx, d) =>
                {
                    string exe = GameLocator.FortniteExe();
                    if (exe == null) { ctx.Info("   Fortnite-Installation nicht gefunden – nur die Prioritäts-Einstellungen wurden gesetzt."); return OpOutcome.Skipped; }
                    d.Set("exe", exe);
                    d.CaptureReg(@"HKCU\Software\Microsoft\Windows NT\CurrentVersion\AppCompatFlags\Layers", exe);
                    d.CaptureReg(GpuPrefs, exe);
                    Reg.SetString(@"HKCU\Software\Microsoft\Windows NT\CurrentVersion\AppCompatFlags\Layers", exe, "~ DISABLEDXMAXIMIZEDWINDOWEDMODE HIGHDPIAWARE");
                    Reg.SetString(GpuPrefs, exe, "GpuPreference=2;");
                    ctx.Info("   Fortnite gefunden: " + exe);
                    return OpOutcome.Applied;
                }, (ctx, d, h) =>
                {
                    if (h && d.Values.Count > 0) { d.RestoreRegs(); return; }
                    string exe = GameLocator.FortniteExe();
                    if (exe == null) return;
                    Reg.DeleteValue(@"HKCU\Software\Microsoft\Windows NT\CurrentVersion\AppCompatFlags\Layers", exe);
                    Reg.DeleteValue(GpuPrefs, exe);
                }));

            l.Add(T("mmcss", TweakCategory.Gaming, "Spiele-Scheduling-Profil (Priorität 0x26)",
                    "Win32PrioritySeparation 0x26 (kurze, variable Zeitscheiben mit hohem Vordergrund-Bonus), höhere CPU- und GPU-Priorität für Spiele und keine Netzwerkdrosselung.")
                .RiskLevel(TweakRisk.Moderate).InPresets(Standard, Gaming, Max)
                .Dword(MultimediaProfile, "SystemResponsiveness", 0, 20)
                .DwordShared(MultimediaProfile, "NetworkThrottlingIndex", -1, 10)
                .Dword(MultimediaProfile + @"\Tasks\Games", "GPU Priority", 8, 2)
                .Dword(MultimediaProfile + @"\Tasks\Games", "Priority", 6, 2)
                .Str(MultimediaProfile + @"\Tasks\Games", "Scheduling Category", "High", "Medium")
                .Str(MultimediaProfile + @"\Tasks\Games", "SFIO Priority", "High", "Normal")
                .Dword(@"HKLM\SYSTEM\CurrentControlSet\Control\PriorityControl", "Win32PrioritySeparation", 38, 2));

            l.Add(T("faststart", TweakCategory.Gaming, "Schnellstart aus",
                    "Vollständige Herunterfahr-Vorgänge, damit Treiber und Spiele aus einem sauberen Zustand starten.")
                .InPresets(Standard, Gaming, Max)
                .Dword(@"HKLM\SYSTEM\CurrentControlSet\Control\Session Manager\Power", "HiberbootEnabled", 0, 1));

            l.Add(T("sticky", TweakCategory.Gaming, "Einrastfunktion-Popup aus",
                    "Fünfmal Shift drücken minimiert das Spiel nicht mehr.")
                .InPresets(Standard, Gaming, Max)
                .Str(@"HKCU\Control Panel\Accessibility\StickyKeys", "Flags", "506", "510")
                .Str(@"HKCU\Control Panel\Accessibility\Keyboard Response", "Flags", "122", "126")
                .Str(@"HKCU\Control Panel\Accessibility\ToggleKeys", "Flags", "58", "62"));

            l.Add(T("plan", TweakCategory.Gaming, "shoy-Energieplan",
                    "Ein eigener Plan auf Basis von „Ultimative Leistung“. PC: dauerhaft volle Leistung. Laptop: volle Leistung am Netz, ausgewogen im Akkubetrieb. Beim Rückgängigmachen wird der vorher aktive Plan wieder eingestellt.")
                .RiskLevel(TweakRisk.Moderate).InPresets(Standard, Gaming, Max)
                .Custom("Energieplan „shoy“ aus Ultimative Leistung erstellen und aktivieren (vorheriger Plan wird gemerkt)", TweakActions.CreatePowerPlan, TweakActions.RemovePowerPlan));

            l.Add(T("gameapps", TweakCategory.Graphics, "FiveM, Roblox und Discord: schnelle Grafikkarte",
                    "Stellt für FiveM (inkl. GTA-Prozess), Roblox und Discord die Hochleistungs-Grafikkarte ein. Nur relevant bei Systemen mit zwei Grafikchips.")
                .InPresets(Standard, Gaming, Max)
                .Custom("Registry: UserGpuPreferences → GpuPreference=2 für die gefundenen EXE-Dateien", (ctx, d) =>
                {
                    List<string> exes = GameLocator.GameExes();
                    foreach (string e in exes) { d.CaptureReg(GpuPrefs, e); Reg.SetString(GpuPrefs, e, "GpuPreference=2;"); }
                    if (exes.Count == 0) { ctx.Info("   FiveM, Roblox und Discord nicht gefunden – starte sie einmal und wende den Tweak erneut an."); return OpOutcome.Skipped; }
                    ctx.Info("   " + exes.Count + " Programme auf die schnelle Grafikkarte gestellt");
                    return OpOutcome.Applied;
                }, (ctx, d, h) =>
                {
                    if (h && d.RestoreRegs() > 0) return;
                    foreach (string e in GameLocator.GameExes()) Reg.DeleteValue(GpuPrefs, e);
                }));

            l.Add(T("ducking", TweakCategory.Gaming, "Audio: keine Lautstärke-Absenkung (Discord)",
                    "Windows senkt die Spiellautstärke nicht mehr ab, wenn Discord oder ein anderer Sprachchat aktiv ist.")
                .InPresets(Standard, Gaming, Max)
                .Dword(@"HKCU\Software\Microsoft\Multimedia\Audio", "UserDuckingPreference", 3, null));

            // ---------------------------------------------------------------- Tastatur
            l.Add(T("kbdrate", TweakCategory.Input, "Tastatur: kürzeste Wiederholverzögerung, schnellste Wiederholung",
                    "Tastenwiederholung startet nach der kürzesten Verzögerung (250 ms) und läuft mit höchster Rate. Wirkt sofort. Kann das Tippen hektisch machen.")
                .InPresets(Max)
                .Str(@"HKCU\Control Panel\Keyboard", "KeyboardDelay", "0", "1")
                .Str(@"HKCU\Control Panel\Keyboard", "KeyboardSpeed", "31", "31")
                .Custom("Tastatureinstellungen sofort übernehmen", (ctx, d) => { TweakActions.ApplyKeyboardFromRegistry(); return OpOutcome.Applied; },
                        (ctx, d, h) => TweakActions.ApplyKeyboardFromRegistry()));

            l.Add(T("kbdhotkey", TweakCategory.Input, "Tastatur: kein Hotkey zum Layout-Wechsel",
                    "Alt+Shift und Strg+Shift wechseln Tastaturlayout oder Sprache nicht mehr – auch nicht mitten im Spiel. Wirkt nach erneuter Anmeldung.")
                .InPresets(Max)
                .Str(@"HKCU\Keyboard Layout\Toggle", "Hotkey", "3", "1")
                .Str(@"HKCU\Keyboard Layout\Toggle", "Language Hotkey", "3", "1")
                .Str(@"HKCU\Keyboard Layout\Toggle", "Layout Hotkey", "3", "2"));

            // ---------------------------------------------------------------- Experimentell / System
            l.Add(T("pwrthrottle", TweakCategory.Experimental, "Windows-Energiedrosselung aus (PC)",
                    "Windows kann Threads von Hintergrund-Apps ausbremsen, um Strom zu sparen. Aus bedeutet, jeder Thread behält volle Geschwindigkeit. Nur Desktop-PC.")
                .RiskLevel(TweakRisk.Advanced)
                .Custom("Registry: Power\\PowerThrottling\\PowerThrottlingOff = 1 (nur Desktop-PC)", (ctx, d) =>
                {
                    if (ctx.IsLaptop) { ctx.Info("   Laptop: übersprungen, es würde Akkulaufzeit kosten."); return OpOutcome.Skipped; }
                    const string k = @"HKLM\SYSTEM\CurrentControlSet\Control\Power\PowerThrottling";
                    d.CaptureReg(k, "PowerThrottlingOff");
                    Reg.SetDword(k, "PowerThrottlingOff", 1);
                    return OpOutcome.Applied;
                }, (ctx, d, h) =>
                {
                    if (h && d.RestoreRegs() > 0) return;
                    Reg.DeleteValue(@"HKLM\SYSTEM\CurrentControlSet\Control\Power\PowerThrottling", "PowerThrottlingOff");
                }));

            l.Add(T("pagingexec", TweakCategory.System, "Windows-Kernel im RAM halten (ab 16 GB)",
                    "Windows lagert Kernel- und Treibercode nicht mehr in die Auslagerungsdatei aus. Etwas gleichmäßigere Frametimes bei viel RAM. Wird nur mit mindestens 16 GB RAM angewendet.")
                .RiskLevel(TweakRisk.Advanced).InPresets(Max)
                .Custom("Registry: Memory Management\\DisablePagingExecutive = 1 (nur bei ≥ 16 GB RAM)", (ctx, d) =>
                {
                    double gb = SystemEnvironment.TotalRamGb;
                    if (gb < 15.5) { ctx.Info("   Nur " + gb.ToString("N0") + " GB RAM – bleibt unverändert."); return OpOutcome.Skipped; }
                    d.CaptureReg(MemMgmt, "DisablePagingExecutive");
                    Reg.SetDword(MemMgmt, "DisablePagingExecutive", 1);
                    return OpOutcome.Applied;
                }, (ctx, d, h) =>
                {
                    if (h && d.RestoreRegs() > 0) return;
                    Reg.SetDword(MemMgmt, "DisablePagingExecutive", 0);
                }));

            l.Add(T("memint", TweakCategory.Experimental, "Speicherintegrität (Memory Integrity) aus",
                    "Ein paar Prozent mehr FPS, aber weniger Schutz vor Kernel-Malware. Nicht Teil eines Profils – nur aktivieren, wenn du das bewusst willst.")
                .RiskLevel(TweakRisk.Dangerous).Reboot()
                .Warn("Schaltet einen zentralen Windows-Schutz gegen Schadcode im Kernel ab.")
                .Dword(@"HKLM\SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity", "Enabled", 0, 1)
                .Dword(@"HKLM\SYSTEM\CurrentControlSet\Control\DeviceGuard", "EnableVirtualizationBasedSecurity", 0, 1));

            byte[] maskPerf = { 0x90, 0x12, 0x03, 0x80, 0x10, 0x00, 0x00, 0x00 };
            byte[] maskDefault = { 0x9E, 0x1E, 0x07, 0x80, 0x12, 0x00, 0x00, 0x00 };
            l.Add(T("visualfx", TweakCategory.Interface, "Visuelle Effekte für Leistung",
                    "Schaltet Animationen, Schatten und Transparenz aus. Die Textglättung bleibt. Wirkt nach erneuter Anmeldung.")
                .InPresets(Gaming, Max)
                .Bin(@"HKCU\Control Panel\Desktop", "UserPreferencesMask", maskPerf, maskDefault)
                .Str(@"HKCU\Control Panel\Desktop", "FontSmoothing", "2", "2")
                .Str(@"HKCU\Control Panel\Desktop\WindowMetrics", "MinAnimate", "0", "1")
                .Dword(@"HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects", "VisualFXSetting", 3, 0)
                .Dword(Adv, "TaskbarAnimations", 0, 1).Dword(Adv, "ListviewAlphaSelect", 0, 1).Dword(Adv, "ListviewShadow", 0, 1)
                .Dword(@"HKCU\Software\Microsoft\Windows\DWM", "EnableAeroPeek", 0, 1)
                .Dword(@"HKCU\Software\Microsoft\Windows\DWM", "AlwaysHibernateThumbnails", 0, null)
                .Dword(@"HKCU\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "EnableTransparency", 0, 1));

            l.Add(T("hibernate", TweakCategory.System, "Ruhezustand ausschalten (nur PC)",
                    "Gibt mehrere GB Speicherplatz frei. Ein Laptop behält den Ruhezustand; dort tut dieser Tweak nichts. Schaltet auch den Schnellstart ab, da er den Ruhezustand benötigt.")
                .RiskLevel(TweakRisk.Moderate).InPresets(Max)
                .Custom("powercfg /hibernate off (nur Desktop-PC; vorheriger Zustand wird gemerkt)", (ctx, d) =>
                {
                    if (ctx.IsLaptop) { ctx.Info("   Laptop: Ruhezustand bleibt an."); return OpOutcome.Skipped; }
                    d.CaptureReg(@"HKLM\SYSTEM\CurrentControlSet\Control\Power", "HibernateEnabled");
                    return PowerCfg.Run("/hibernate off").Ok ? OpOutcome.Applied : OpOutcome.Failed;
                }, (ctx, d, h) =>
                {
                    string snap = d.Get("reg:HKLM\\SYSTEM\\CurrentControlSet\\Control\\Power|HibernateEnabled");
                    if (!h || snap == null || snap == "-" || snap == "D:1") PowerCfg.Run("/hibernate on");
                }));
        }

        private static bool SetDevicePower(string instanceName, bool allow)
        {
            try
            {
                using (System.Management.ManagementObjectSearcher s = new System.Management.ManagementObjectSearcher(@"root\wmi", "SELECT * FROM MSPower_DeviceEnable"))
                using (System.Management.ManagementObjectCollection c = s.Get())
                {
                    foreach (System.Management.ManagementObject mo in c)
                    {
                        using (mo)
                        {
                            if (!string.Equals(Convert.ToString(mo["InstanceName"]), instanceName, StringComparison.OrdinalIgnoreCase)) continue;
                            mo["Enable"] = allow;
                            mo.Put();
                            return true;
                        }
                    }
                }
            }
            catch (Exception ex) { Log.Warn("Geräteenergie: " + ex.Message); }
            return false;
        }
    }
}
