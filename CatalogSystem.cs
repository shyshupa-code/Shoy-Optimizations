using System;
using System.Collections.Generic;
using System.Linq;
using Shoy.Core.Infrastructure;
using Shoy.Core.Services;

namespace Shoy.Core.Tweaks
{
    public static partial class TweakCatalog
    {
        private static void AddSystem(List<Tweak> l)
        {
            l.Add(T("svcsafe", TweakCategory.Services, "Dienste – sichere Liste",
                    "Schaltet Telemetrie-, Karten-, Standort-, Fax- und Demo-Dienste aus. SysMain und Prefetch gehen nur auf einer SSD aus. Die Ursprungswerte werden gesichert.")
                .RiskLevel(TweakRisk.Moderate).InPresets(Standard, Gaming, Max, Lean)
                .Add(new ServiceOp(ServiceLists.Safe))
                .Add(new ServiceOp("SysMain (nur auf SSD)", ctx => SystemEnvironment.IsSystemDriveSsd ? new[] { "SysMain" } : new string[0]))
                .Custom("Nur auf SSD: Prefetch/Superfetch → 0 und TRIM sicherstellen (fsutil DisableDeleteNotify 0)", (ctx, d) =>
                {
                    if (!SystemEnvironment.IsSystemDriveSsd) { ctx.Info("   Systemlaufwerk ist keine SSD – SysMain und Prefetch bleiben an."); return OpOutcome.Skipped; }
                    d.CaptureReg(Prefetch, "EnablePrefetcher"); d.CaptureReg(Prefetch, "EnableSuperfetch");
                    Reg.SetDword(Prefetch, "EnablePrefetcher", 0); Reg.SetDword(Prefetch, "EnableSuperfetch", 0);
                    ProcessRunner.Run("fsutil.exe", "behavior set DisableDeleteNotify 0", 15000);
                    return OpOutcome.Applied;
                }, (ctx, d, h) =>
                {
                    if (h && d.RestoreRegs() > 0) return;
                    Reg.SetDword(Prefetch, "EnablePrefetcher", 3); Reg.SetDword(Prefetch, "EnableSuperfetch", 3);
                }));

            l.Add(T("svcextra", TweakCategory.Services, "Dienste – alles, was Windows nicht braucht",
                    "Suchindex, Drucken, UPnP, Xbox, Synchronisierung, Diagnose, Remotezugriff und mehr. Nicht vorhandene Hardware wird ebenfalls abgeschaltet. Die Ursprungswerte werden gesichert.")
                .RiskLevel(TweakRisk.Dangerous)
                .Warn("Deaktiviert u. a. Drucker-Spooler, Windows-Suche, Dateifreigabe (LanmanServer), Xbox- und Remote-Dienste. Programme und Funktionen können dadurch nicht mehr funktionieren.")
                .Add(new ServiceOp(ServiceLists.Extra))
                .Add(new ServiceOp("Hardware, die nicht vorhanden ist (Bluetooth, WLAN, Biometrie, Touch, Sensoren – nur Desktop-PC)", ctx => TweakActions.HardwareServices(ctx))));

            l.Add(T("svcultra", TweakCategory.Services, "Dienste – Ultra (nur was Windows und Spiele brauchen)",
                    "Schaltet jeden weiteren Dienst aus, der nicht zum Booten, Anmelden, für Ton, Netzwerk, Grafiktreiber oder Spiele nötig ist: Store, Sicherung, Smartcard, Unternehmensfunktionen, Hyper-V-Gast und mehr. Kerndienste, VPN, Defender, Windows Update, Wiederherstellung sowie Anti-Cheat- und Launcher-Dienste bleiben unangetastet. Microsoft-Store-Apps funktionieren danach nicht mehr. Eine Liste der noch laufenden Dienste wird gespeichert.")
                .RiskLevel(TweakRisk.Dangerous)
                .Warn("Sehr tiefer Eingriff. Microsoft-Store-Apps, Datensicherung und Unternehmensfunktionen funktionieren danach nicht mehr. In Domänen-PCs wird die Liste automatisch übersprungen.")
                .Add(new ServiceOp("Ultra-Liste (ca. 80 Dienste; Domäne/VM/Hardware werden berücksichtigt)", ctx => TweakActions.UltraServices(ctx)))
                .Custom("Liste der noch laufenden Dienste nach C:\\shoy\\services_left.txt schreiben", TweakActions.WriteServicesLeft, null));

            l.Add(T("svcvendor", TweakCategory.Services, "Dienste – Updater und selten genutzte Helfer",
                    "Update-Dienste von Edge, Chrome und Adobe, dazu Sprachassistent, Internetfreigabe, WMI-Adapter und SSH. Die Zwischenablage-Historie (Win+V) funktioniert danach nicht mehr. Die Ursprungswerte werden gesichert.")
                .RiskLevel(TweakRisk.Advanced).InPresets(Max, Lean)
                .Add(new ServiceOp(ServiceLists.Vendor)));

            l.Add(T("ntfsatime", TweakCategory.System, "NTFS: keine Zugriffszeitstempel, keine 8.3-Namen",
                    "Windows schreibt nicht mehr bei jedem Lesezugriff einen Zeitstempel auf die Platte. Weniger Datenträgerverkehr, äußerlich ändert sich nichts.")
                .RiskLevel(TweakRisk.Moderate).InPresets(Standard, Gaming, Max)
                .Custom("fsutil behavior set disablelastaccess 1 und disable8dot3 1 (vorherige Werte werden gesichert)", (ctx, d) =>
                {
                    const string fs = @"HKLM\SYSTEM\CurrentControlSet\Control\FileSystem";
                    d.CaptureReg(fs, "NtfsDisableLastAccessUpdate"); d.CaptureReg(fs, "NtfsDisable8dot3NameCreation");
                    ProcessRunner.Run("fsutil.exe", "behavior set disablelastaccess 1", 15000);
                    ProcessRunner.Run("fsutil.exe", "behavior set disable8dot3 1", 15000);
                    return OpOutcome.Applied;
                }, (ctx, d, h) =>
                {
                    int la = 2, d83 = 2;
                    if (h)
                    {
                        string a = d.Get(@"reg:HKLM\SYSTEM\CurrentControlSet\Control\FileSystem|NtfsDisableLastAccessUpdate");
                        string b = d.Get(@"reg:HKLM\SYSTEM\CurrentControlSet\Control\FileSystem|NtfsDisable8dot3NameCreation");
                        if (a != null && a.StartsWith("D:", StringComparison.Ordinal))
                        {
                            uint v = unchecked((uint)int.Parse(a.Substring(2)));
                            la = ((v & 0x80000000u) != 0 ? 2 : 0) + ((v & 1u) != 0 ? 1 : 0);
                        }
                        if (b != null && b.StartsWith("D:", StringComparison.Ordinal)) d83 = int.Parse(b.Substring(2));
                    }
                    ProcessRunner.Run("fsutil.exe", "behavior set disablelastaccess " + la, 15000);
                    ProcessRunner.Run("fsutil.exe", "behavior set disable8dot3 " + d83, 15000);
                }));

            l.Add(T("ndu", TweakCategory.System, "Netzwerk-Datennutzungsüberwachung aus",
                    "Schaltet den Windows-Treiber aus, der den Netzwerkverkehr pro App zählt. Er ist dafür bekannt, mit der Zeit Speicher zu fressen. Die Datennutzungsseite in den Einstellungen zeigt danach nichts mehr an.")
                .RiskLevel(TweakRisk.Advanced).Reboot().InPresets(Max, Lean)
                .Dword(@"HKLM\SYSTEM\CurrentControlSet\Services\Ndu", "Start", 4, 2));

            l.Add(T("tasks", TweakCategory.Services, "Geplante Aufgaben – Telemetrie",
                    "Schaltet die Datensammel- und Diagnoseaufgaben aus, die Windows im Hintergrund ausführt. Es wird nur der Status gesetzt, nichts gelöscht.")
                .InPresets(Standard, Gaming, Max, Lean)
                .Add(new TaskOp(ServiceLists.TasksTelemetry)));

            l.Add(T("taskswild", TweakCategory.Services, "Geplante Aufgaben – alles Weitere",
                    "Weitere Diagnoseaufgaben sowie die Updater-Aufgaben von NVIDIA, Google, Edge, Adobe, OneDrive und Office.")
                .RiskLevel(TweakRisk.Dangerous)
                .Warn("Auch Update-Aufgaben von Browsern, Treibern und Office werden deaktiviert. Diese Programme aktualisieren sich dann nicht mehr automatisch (Sicherheitsupdates!).")
                .Add(new TaskOp(ServiceLists.TasksExtra, ServiceLists.TaskLeafWildcards, new[] { @"\Microsoft\Office\" })));

            l.Add(T("startup", TweakCategory.Apps, "Autostart bereinigen",
                    "Entfernt OneDrive, Teams, Edge, Sicherheits-Tray, Spotify, Skype, Adobe, Java, CCleaner und Browser-Autostart-Einträge aus dem Windows-Start. Jeder entfernte Eintrag wird gesichert und beim Rückgängig wiederhergestellt.")
                .RiskLevel(TweakRisk.Moderate).InPresets(Max, Lean)
                .Custom("Autostart-Einträge (Run-Schlüssel, Startordner) entfernen, die zu bekannten Updatern/Launchern gehören – mit Sicherung", (ctx, d) =>
                {
                    int n = 0;
                    List<string> junk = ServiceLists.StartupJunk.Concat(new[] { "SecurityHealth" }).ToList();
                    foreach (StartupEntry e in StartupManager.GetAll())
                    {
                        if (!junk.Any(p => Wildcard.IsMatch(e.Name, p))) continue;
                        string backup = StartupManager.Remove(e);
                        if (backup == null) continue;
                        d.Set("startup:" + n, backup);
                        ctx.Info("   Autostart-Eintrag entfernt: " + e.Name);
                        n++;
                    }
                    ctx.Info("   " + n + " Autostart-Einträge entfernt");
                    return n > 0 ? OpOutcome.Applied : OpOutcome.Skipped;
                }, (ctx, d, h) =>
                {
                    int n = 0;
                    foreach (string key in d.Values.Keys.Where(k => k.StartsWith("startup:", StringComparison.Ordinal)).ToList())
                        if (StartupManager.Restore(d.Get(key))) n++;
                    ctx.Info("   " + n + " Autostart-Einträge wiederhergestellt");
                }));

            l.Add(T("svchost", TweakCategory.System, "Weniger Prozesse – svchost-Gruppierung",
                    "Dienste teilen sich wieder svchost-Prozesse. Nimmt nach einem Neustart etwa 50 Prozesse aus der Liste. Dafür sind Dienste weniger voneinander isoliert.")
                .RiskLevel(TweakRisk.Advanced).Reboot().InPresets(Max, Lean)
                .Dword(@"HKLM\SYSTEM\CurrentControlSet\Control", "SvcHostSplitThresholdInKB", -1, 3670016));

            l.Add(T("rmapps", TweakCategory.Apps, "Hintergrund-Apps entfernen",
                    "Entfernt Widgets, Teams, Phone Link, Copilot, Cortana und ähnliche Apps für alle Benutzer. Sie lassen sich über den Microsoft Store neu installieren.")
                .RiskLevel(TweakRisk.Dangerous).NotReversible()
                .Warn("Nicht umkehrbar durch shoy: Entfernte Apps können nur über den Microsoft Store neu installiert werden.")
                .Add(new AppxRemoveOp("*WebExperience*", "*MSTeams*", "*MicrosoftTeams*", "*YourPhone*", "*Copilot*", "*549981C3F5F10*", "*BingSearch*",
                    "*OutlookForWindows*", "*QuickAssist*", "*DevHome*", "*MixedReality*", "*PowerAutomate*", "*Clipchamp*")));

            l.Add(T("bloat", TweakCategory.Apps, "Vorinstallierte Apps entfernen",
                    "Entfernt News, Wetter, Hilfe, Tipps, Feedback-Hub, Office-Hub, Kontakte, Karten, Groove, Filme & TV, Skype, Solitaire und Mail für alle Benutzer.")
                .RiskLevel(TweakRisk.Dangerous).NotReversible()
                .Warn("Nicht umkehrbar durch shoy: Entfernte Apps können nur über den Microsoft Store neu installiert werden.")
                .Add(new AppxRemoveOp("*BingNews*", "*BingWeather*", "*GetHelp*", "*Getstarted*", "*FeedbackHub*", "*OfficeHub*", "*Microsoft.People*",
                    "*WindowsMaps*", "*ZuneMusic*", "*ZuneVideo*", "*SkypeApp*", "*3DBuilder*", "*Print3D*", "*MicrosoftSolitaireCollection*", "*WindowsCommunicationsApps*")));

            const string edge = @"HKLM\SOFTWARE\Policies\Microsoft\Edge";
            l.Add(T("edge", TweakCategory.Apps, "Ruhiger Edge",
                    "Edge startet nicht mehr vorab und läuft nicht im Hintergrund; Shopping-Assistent und Seitenleiste sind aus.")
                .InPresets(Max, Lean)
                .Dword(edge, "StartupBoostEnabled", 0, null).Dword(edge, "BackgroundModeEnabled", 0, null)
                .Dword(edge, "HubsSidebarEnabled", 0, null).Dword(edge, "EdgeShoppingAssistantEnabled", 0, null)
                .Dword(edge, "ShowRecommendationsEnabled", 0, null));

            l.Add(T("browserprocs", TweakCategory.Apps, "Weniger Browser-Prozesse (Chrome, Edge)",
                    "Chrome: kein Hintergrundmodus, kein Startup-Boost und kein eigener Prozess pro Website. Edge: kein eigener Prozess pro Website. Browser danach komplett schließen (auch im Tray).")
                .RiskLevel(TweakRisk.Dangerous)
                .Warn("„SitePerProcess = 0“ schaltet die Site-Isolation der Browser ab. Das senkt den Schutz vor Angriffen über Webseiten (u. a. Spectre).")
                .Dword(@"HKLM\SOFTWARE\Policies\Google\Chrome", "BackgroundModeEnabled", 0, null)
                .Dword(@"HKLM\SOFTWARE\Policies\Google\Chrome", "StartupBoostEnabled", 0, null)
                .Dword(@"HKLM\SOFTWARE\Policies\Google\Chrome", "SitePerProcess", 0, null)
                .Dword(@"HKLM\SOFTWARE\Policies\Microsoft\Edge", "SitePerProcess", 0, null));

            l.Add(T("onedrive", TweakCategory.Apps, "OneDrive-Synchronisierung ausschalten",
                    "Stoppt OneDrive beim Synchronisieren und beim Windows-Start. Deine Dateien bleiben, wo sie sind.")
                .RiskLevel(TweakRisk.Moderate).InPresets(Max, Lean)
                .Dword(@"HKLM\SOFTWARE\Policies\Microsoft\Windows\OneDrive", "DisableFileSyncNGSC", 1, null)
                .Custom("Autostart-Eintrag „OneDrive“ aus HKCU\\...\\Run entfernen (gesichert)", (ctx, d) =>
                {
                    const string run = @"HKCU\Software\Microsoft\Windows\CurrentVersion\Run";
                    d.CaptureReg(run, "OneDrive");
                    Reg.DeleteValue(run, "OneDrive");
                    return OpOutcome.Applied;
                }, (ctx, d, h) => { if (h) d.RestoreRegs(); }));
        }
    }
}
