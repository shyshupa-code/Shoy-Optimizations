using System;
using System.Collections.Generic;
using System.Linq;
using Shoy.Core.Infrastructure;
using Shoy.Core.Services;

namespace Shoy.Core.Tweaks
{
    public static partial class TweakCatalog
    {
        private const string GfxDrivers = @"HKLM\SYSTEM\CurrentControlSet\Control\GraphicsDrivers";
        private const string DoPolicy = @"HKLM\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization";

        private static void AddNetworkAndGraphics(List<Tweak> l)
        {
            // ---------------------------------------------------------------- Netzwerk
            l.Add(T("network", TweakCategory.Network, "Netzwerk- und Ping-Tuning (LAN und WLAN)",
                    "Erkennt den aktiven Adapter selbst. Beide: Nagle aus, keine Netzwerkdrosselung, keine 20-%-QoS-Reservierung. LAN: EEE, Green Ethernet, Flusssteuerung und Interrupt-Moderation aus. WLAN: niedrigstes Roaming, MIMO immer an, Hintergrundscan aus (soweit der Treiber es anbietet). Die Verbindung kann kurz abbrechen. Rückgängig setzt die TCP-Globalwerte auf den Windows-Standard (netsh int tcp reset).")
                .RiskLevel(TweakRisk.Moderate).InPresets(Gaming, Max)
                .Custom("TCP global: autotuning=normal, rss=enabled, ecn=disabled, timestamps=disabled, heuristics=disabled (netsh)", (ctx, d) => { TweakActions.ApplyTcpGlobals(ctx); return OpOutcome.Applied; },
                        (ctx, d, h) => ProcessRunner.Run("netsh.exe", "int tcp reset", 15000))
                .Dword(@"HKLM\SOFTWARE\Policies\Microsoft\Windows\Psched", "NonBestEffortLimit", 0, null)
                .DwordShared(MultimediaProfile, "NetworkThrottlingIndex", -1, 10)
                .Custom("Nagle-Algorithmus aus: TcpAckFrequency=1, TCPNoDelay=1, TcpDelAckTicks=0 auf aktiven Adaptern", TweakActions.ApplyNagle, (ctx, d, h) =>
                {
                    if (h) d.RestoreRegs();
                    else foreach (var ad in TweakActions.ActivePhysicalAdapters())
                    {
                        string k = @"HKLM\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\" + ad.Id;
                        Reg.DeleteValue(k, "TcpAckFrequency"); Reg.DeleteValue(k, "TCPNoDelay"); Reg.DeleteValue(k, "TcpDelAckTicks");
                    }
                })
                .Custom("Ethernet-Treiber: EEE, Green Ethernet, Flusssteuerung, LSO, Interrupt-Moderation → aus (Registry der Netzwerkkarte, gesichert)", TweakActions.ApplyEthernetTuning, (ctx, d, h) => d.RestoreRegs())
                .Custom("WLAN-Treiber: Roaming minimal, MIMO ohne Energiesparen, Hintergrundscan aus (nur wenn der Treiber die Optionen anbietet)", TweakActions.ApplyWlanTuning, TweakActions.UndoWlanTuning)
                .Custom("Netzwerkadapter: „Computer darf das Gerät ausschalten“ deaktivieren (WLAN nur am Desktop-PC)", (ctx, d) => TweakActions.ApplyNicPowerOff(ctx, d, !ctx.IsLaptop), TweakActions.UndoNicPower));

            l.Add(T("rscoff", TweakCategory.Network, "Receive Segment Coalescing aus",
                    "Windows fasst kleine eingehende Pakete nicht mehr zu großen zusammen. Pakete erreichen das Spiel etwas früher, auf Kosten von etwas mehr CPU-Last. Hilft am meisten bei schnellen Leitungen.")
                .RiskLevel(TweakRisk.Moderate).InPresets(Gaming, Max)
                .Custom("RSC global und je Netzwerkadapter ausschalten (PowerShell NetAdapter-Cmdlets; vorheriger Zustand wird gesichert)", TweakActions.ApplyRscOff, TweakActions.UndoRscOff));

            l.Add(T("nicpower", TweakCategory.Network, "Netzwerkkarte schläft nie",
                    "Windows darf die Netzwerkkarte nicht ausschalten, um Strom zu sparen. Keine Aufwachverzögerung nach einer ruhigen Phase und keine abgebrochene Verbindung mitten im Spiel.")
                .RiskLevel(TweakRisk.Moderate).InPresets(Standard, Gaming, Max)
                .Custom("Alle physischen Netzwerkadapter: AllowComputerToTurnOffDevice → Disabled (vorheriger Zustand wird gesichert)", (ctx, d) => TweakActions.ApplyNicPowerOff(ctx, d, true), TweakActions.UndoNicPower));

            l.Add(T("wifipower", TweakCategory.Network, "WLAN-Energiesparen aus",
                    "Stellt den WLAN-Adapter des aktuellen Energieplans auf maximale Leistung. Meist ist das am Netzteil schon Standard; wichtig nach einem Plan-Wechsel.")
                .RiskLevel(TweakRisk.Moderate).InPresets(Gaming, Max)
                .Add(new PowerSettingOp(new PowerSetting { Sub = "19cbb8fa-5279-450e-9fac-8a3d5fedd0c1", Setting = "12bbebe6-58d6-4636-95bb-3217ef867c1a", Ac = 0, Dc = 0, DcOnlyOnPc = true, UndoDc = 2 })));

            l.Add(T("dobw", TweakCategory.Network, "Windows Update nutzt wenig Bandbreite",
                    "Updates dürfen im Hintergrund nur 10 % und im Vordergrund 20 % deiner Leitung nutzen. Keine Ping-Spitzen mehr, wenn Windows mitten im Spiel lädt.")
                .InPresets(Standard, Gaming, Max)
                .Dword(DoPolicy, "DOPercentageMaxBackgroundBandwidth", 10, null)
                .Dword(DoPolicy, "DOPercentageMaxForegroundBandwidth", 20, null));

            l.Add(T("llmnr", TweakCategory.Network, "Keine LLMNR-Namensabfragen",
                    "Windows fragt nicht mehr das ganze Netzwerk nach Namen, die es nicht findet. Weniger Hintergrundrauschen und keine Wartezeit bei fehlgeschlagenen Abfragen. Geräte im Heimnetz sind dann evtl. nicht mehr per Name erreichbar.")
                .RiskLevel(TweakRisk.Moderate).InPresets(Gaming, Max)
                .Dword(@"HKLM\SOFTWARE\Policies\Microsoft\Windows NT\DNSClient", "EnableMulticast", 0, null));

            l.Add(T("dnsneg", TweakCategory.Network, "DNS: fehlgeschlagene Abfragen nicht merken",
                    "Eine fehlgeschlagene Namensabfrage wird nicht mehr zwischengespeichert. Ein kurz nicht erreichbarer Spieleserver funktioniert sofort wieder statt erst nach 15 Minuten.")
                .InPresets(Standard, Gaming, Max)
                .Dword(@"HKLM\SYSTEM\CurrentControlSet\Services\Dnscache\Parameters", "MaxNegativeCacheTtl", 0, null));

            // ---------------------------------------------------------------- Grafik
            l.Add(T("nvtelemetry", TweakCategory.Graphics, "NVIDIA-Telemetrie aus",
                    "Schaltet die vom NVIDIA-Treiber gesammelten Daten sowie die geplanten Telemetrie- und Update-Prüf-Aufgaben aus. Treiber und Systemsteuerung funktionieren weiter.")
                .InPresets(Standard, Gaming, Max, Lean)
                .Dword(@"HKLM\SOFTWARE\NVIDIA Corporation\NvControlPanel2\Client", "OptInOrOutPreference", 0, null)
                .Dword(@"HKLM\SOFTWARE\NVIDIA Corporation\Global\FTS", "EnableRID44231", 0, null)
                .Dword(@"HKLM\SOFTWARE\NVIDIA Corporation\Global\FTS", "EnableRID64640", 0, null)
                .Dword(@"HKLM\SOFTWARE\NVIDIA Corporation\Global\FTS", "EnableRID66610", 0, null)
                .Add(new TaskOp(new string[0], new[] { "NvTm*", "NvDriverUpdateCheck*" })));

            l.Add(T("gpuperf", TweakCategory.Graphics, "NVIDIA: maximale Leistung bevorzugen (Registry)",
                    "Hält die Karte aus den niedrigen Energiezuständen, wie „Energieverwaltungsmodus: Maximale Leistung bevorzugen“ in der NVIDIA-Systemsteuerung. Höherer Leerlaufverbrauch und mehr Wärme. Manche neuen Treiber ignorieren diesen Registry-Weg. Nur Desktop-PC.")
                .RiskLevel(TweakRisk.Advanced).Reboot()
                .Custom("Registry (Grafikklasse): PerfLevelSrc=8738, PowerMizerEnable=1, PowerMizerLevel=1, PowerMizerLevelAC=1 (nur NVIDIA, nur Desktop-PC)", (ctx, d) =>
                {
                    if (ctx.IsLaptop) { ctx.Info("   Laptop: übersprungen, es würde Akku und Wärme kosten."); return OpOutcome.Skipped; }
                    List<string> keys = TweakActions.GpuClassKeys("NVIDIA|GeForce");
                    if (keys.Count == 0) { ctx.Info("   Keine NVIDIA-Karte gefunden."); return OpOutcome.Skipped; }
                    foreach (string k in keys)
                    {
                        foreach (string n in new[] { "PerfLevelSrc", "PowerMizerEnable", "PowerMizerLevel", "PowerMizerLevelAC" }) d.CaptureReg(k, n);
                        Reg.SetDword(k, "PerfLevelSrc", 8738); Reg.SetDword(k, "PowerMizerEnable", 1);
                        Reg.SetDword(k, "PowerMizerLevel", 1); Reg.SetDword(k, "PowerMizerLevelAC", 1);
                    }
                    return OpOutcome.Applied;
                }, (ctx, d, h) =>
                {
                    if (h && d.RestoreRegs() > 0) return;
                    foreach (string k in TweakActions.GpuClassKeys("NVIDIA|GeForce"))
                        foreach (string n in new[] { "PerfLevelSrc", "PowerMizerEnable", "PowerMizerLevel", "PowerMizerLevelAC" }) Reg.DeleteValue(k, n);
                }));

            l.Add(T("amdulps", TweakCategory.Graphics, "AMD: Ultra Low Power State aus",
                    "Verhindert, dass die Radeon-Karte in ihren tiefsten Schlafzustand fällt, der Schwarzbilder und Ruckler nach Leerlauf verursachen kann. Nur Desktop-PC. Wirkt nach Neustart.")
                .RiskLevel(TweakRisk.Advanced).Reboot().InPresets(Max)
                .Custom("Registry (Grafikklasse): EnableUlps=0, EnableUlps_NA=0 (nur AMD, nur Desktop-PC)", (ctx, d) =>
                {
                    if (ctx.IsLaptop) { ctx.Info("   Laptop: übersprungen."); return OpOutcome.Skipped; }
                    List<string> keys = TweakActions.GpuClassKeys("AMD|Radeon|ATI");
                    if (keys.Count == 0) { ctx.Info("   Keine AMD-Karte gefunden."); return OpOutcome.Skipped; }
                    foreach (string k in keys)
                    {
                        d.CaptureReg(k, "EnableUlps"); d.CaptureReg(k, "EnableUlps_NA");
                        Reg.SetDword(k, "EnableUlps", 0); Reg.SetString(k, "EnableUlps_NA", "0");
                    }
                    return OpOutcome.Applied;
                }, (ctx, d, h) =>
                {
                    if (h && d.RestoreRegs() > 0) return;
                    foreach (string k in TweakActions.GpuClassKeys("AMD|Radeon|ATI")) { Reg.SetDword(k, "EnableUlps", 1); Reg.SetString(k, "EnableUlps_NA", "1"); }
                }));

            l.Add(T("hags", TweakCategory.Graphics, "Hardwarebeschleunigte GPU-Planung ein",
                    "Die Grafikkarte verwaltet ihre Speicherwarteschlange selbst. Nötig für DLSS Frame Generation. Hilft in manchen Spielen, schadet in wenigen. Neustart und kompatible Karte nötig.")
                .RiskLevel(TweakRisk.Advanced).Reboot()
                .Dword(GfxDrivers, "HwSchMode", 2, null));

            l.Add(T("windowedopt", TweakCategory.Graphics, "Optimierungen für Spiele im Fenstermodus",
                    "Windows nutzt die schnellere Flip-Darstellung für Spiele im Fenster- oder randlosen Modus (Einstellungen > Grafik). Geringere Latenz im randlosen Vollbild.")
                .InPresets(Gaming, Max)
                .Custom("Registry: UserGpuPreferences\\DirectXUserGlobalSettings → SwapEffectUpgradeEnable=1", (ctx, d) => { TweakActions.SetDxGlobalSetting("SwapEffectUpgradeEnable", "1"); return OpOutcome.Applied; },
                        (ctx, d, h) => TweakActions.SetDxGlobalSetting("SwapEffectUpgradeEnable", "")));

            l.Add(T("tdr", TweakCategory.Graphics, "Grafiktreiber-Timeout 10 Sekunden",
                    "Gibt dem Grafiktreiber 10 statt 2 Sekunden, bevor Windows ihn zurücksetzt. Weniger „Anzeigetreiber reagiert nicht mehr“-Abstürze, auch nach Übertaktung.")
                .RiskLevel(TweakRisk.Moderate).InPresets(Gaming, Max)
                .Dword(GfxDrivers, "TdrDelay", 10, null).Dword(GfxDrivers, "TdrDdiDelay", 10, null));

            l.Add(T("mpo", TweakCategory.Graphics, "Multiplane Overlay aus",
                    "Behebt Flackern, schwarze Blitze und Ruckler, die manche NVIDIA- und AMD-Treiber mit Overlays (Discord, Browser) verursachen. Wirkt nach Neustart.")
                .RiskLevel(TweakRisk.Moderate).Reboot()
                .Dword(@"HKLM\SOFTWARE\Microsoft\Windows\Dwm", "OverlayTestMode", 5, null));

            l.Add(T("vrr", TweakCategory.Graphics, "Variable Bildwiederholrate im Fenstermodus",
                    "G-Sync und FreeSync funktionieren auch in Fenster- und randlosen Spielen (Einstellungen > Grafik). Nur sinnvoll mit einem Monitor mit variabler Bildwiederholrate.")
                .InPresets(Gaming, Max)
                .Custom("Registry: UserGpuPreferences\\DirectXUserGlobalSettings → VRROptimizeEnable=1", (ctx, d) => { TweakActions.SetDxGlobalSetting("VRROptimizeEnable", "1"); return OpOutcome.Applied; },
                        (ctx, d, h) => TweakActions.SetDxGlobalSetting("VRROptimizeEnable", "")));

            l.Add(T("gpupl", TweakCategory.Experimental, "NVIDIA: Power Limit auf Maximum",
                    "Setzt das Power Limit der Grafikkarte auf den höchsten Wert, den die Karte erlaubt (nvidia-smi). Das gibt dem Boost-Takt mehr Spielraum. Kein echtes Übertakten, die Kartengrenzen bleiben eingehalten. Wird beim Neustart zurückgesetzt. Nur Desktop-PC mit NVIDIA-Karte.")
                .RiskLevel(TweakRisk.Dangerous)
                .Warn("Mehr Leistungsaufnahme und Hitze. Netzteil und Kühlung müssen das vertragen.")
                .Custom("nvidia-smi -pl <Maximum der Karte> (bis zum Neustart)", (ctx, d) => TweakActions.ApplyGpuPowerLimit(ctx, d, "max"), (ctx, d, h) => TweakActions.ApplyGpuPowerLimit(ctx, d, "default")));

            l.Add(T("gpulock", TweakCategory.Experimental, "NVIDIA: hohen Mindest-GPU-Takt halten",
                    "Sperrt den GPU-Takt auf 75–100 % des Maximums, damit er zwischen Szenen nicht absinkt. Kostet mehr Leerlaufverbrauch und Wärme. Benötigt GeForce RTX oder neuer. Wird beim Neustart zurückgesetzt. Nur Desktop-PC.")
                .RiskLevel(TweakRisk.Dangerous)
                .Warn("Hält die Karte dauerhaft auf hohem Takt: mehr Wärme und Verbrauch.")
                .Custom("nvidia-smi -lgc <75 %>,<100 %> (bis zum Neustart)", TweakActions.ApplyGpuClockLock, (ctx, d, h) =>
                {
                    string smi = NvidiaSmi.FindExe();
                    if (smi != null) ProcessRunner.Run(smi, "-i 0 -rgc", 10000);
                }));

            l.Add(T("defcpu", TweakCategory.System, "Defender: schonende Scans (wenig CPU)",
                    "Windows-Sicherheit schützt dich weiter. Die Scans laufen nur mit niedriger Priorität, nutzen höchstens 10 % CPU im Mittel und warten, bis der PC im Leerlauf ist. Weniger Ruckler durch Scans mitten im Spiel.")
                .InPresets(Standard, Gaming, Max)
                .Custom("Windows-Sicherheit: ScanAvgCPULoadFactor=10, EnableLowCpuPriority=true, ScanOnlyIfIdleEnabled=true (vorherige Werte werden gesichert)", TweakActions.ApplyDefenderGentle, TweakActions.UndoDefenderGentle));

            l.Add(T("defexcl", TweakCategory.Experimental, "Defender: Spielordner nicht scannen",
                    "Windows-Sicherheit scannt deine Steam-, Epic-, FiveM- und Roblox-Ordner nicht mehr in Echtzeit. Spiele laden schneller und ruckeln weniger. Ein Virus in einem Spielordner würde nicht gefunden – nur mit Spielen aus vertrauenswürdigen Quellen nutzen.")
                .RiskLevel(TweakRisk.Dangerous)
                .Warn("Ein Virus in einem Spielordner würde nicht mehr erkannt. Nur mit Spielen aus vertrauenswürdigen Stores verwenden.")
                .Custom("Defender-Ausschlüsse für gefundene Spielordner hinzufügen (nur die von shoy hinzugefügten werden beim Rückgängig entfernt)", TweakActions.ApplyDefenderExclusions, TweakActions.UndoDefenderExclusions));
        }
    }
}
