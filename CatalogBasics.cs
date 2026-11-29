using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using Shoy.Core.Infrastructure;
using Shoy.Core.Services;

namespace Shoy.Core.Tweaks
{
    public static partial class TweakCatalog
    {
        private const string CdmKey = @"HKCU\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager";
        private const string Adv = @"HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced";

        private static void AddBasics(List<Tweak> l)
        {
            l.Add(T("restore", TweakCategory.Basics, "Wiederherstellungspunkt erstellen",
                    "Legt einen Windows-Wiederherstellungspunkt namens „shoy“ an, bevor du etwas änderst. Empfohlen als erster Schritt.")
                .OneShot().InPresets(Minimal, Standard, Gaming, Max, Lean)
                .Custom("Windows-Wiederherstellungspunkt „shoy“ erstellen (Computerschutz wird bei Bedarf aktiviert)", TweakActions.CreateRestorePoint, null));

            l.Add(T("temp", TweakCategory.Basics, "Temporäre Dateien löschen",
                    "Leert den Temp-Ordner des Benutzers und den Windows-Temp-Ordner. Dateien, die gerade in Benutzung sind, bleiben unberührt.")
                .OneShot().InPresets(Standard, Max)
                .Custom("Inhalt von %TEMP% und C:\\Windows\\Temp löschen (Dateien in Benutzung werden übersprungen)", (ctx, d) =>
                {
                    long freed = CleanupService.CleanDirectoryContents(Path.GetTempPath());
                    freed += CleanupService.CleanDirectoryContents(Path.Combine(Environment.GetEnvironmentVariable("SystemRoot") ?? @"C:\Windows", "Temp"));
                    ctx.Info("   " + CleanupService.FormatBytes(freed) + " freigegeben");
                    return OpOutcome.Applied;
                }, null));

            l.Add(T("telemetry", TweakCategory.Basics, "Telemetrie deaktivieren",
                    "Schaltet die Windows-Datensammlung, die Werbe-ID, Feedback-Abfragen und den Dienst „DiagTrack“ aus.")
                .InPresets(Minimal, Standard, Gaming, Max, Lean)
                .Dword(@"HKLM\SOFTWARE\Policies\Microsoft\Windows\DataCollection", "AllowTelemetry", 0, null)
                .Dword(@"HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\DataCollection", "AllowTelemetry", 0, null)
                .Dword(@"HKLM\SOFTWARE\Policies\Microsoft\Windows\DataCollection", "DoNotShowFeedbackNotifications", 1, null)
                .Dword(@"HKCU\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo", "Enabled", 0, 1)
                .Dword(@"HKLM\SOFTWARE\Policies\Microsoft\Windows\AdvertisingInfo", "DisabledByGroupPolicy", 1, null)
                .Dword(@"HKCU\Software\Microsoft\Siuf\Rules", "NumberOfSIUFInPeriod", 0, null)
                .Add(new ServiceOp("DiagTrack", "dmwappushservice")));

            l.Add(T("activity", TweakCategory.Basics, "Aktivitätsverlauf deaktivieren",
                    "Windows zeichnet nicht mehr auf, was du am PC tust, und lädt es nicht mehr hoch.")
                .InPresets(Minimal, Standard, Max, Lean)
                .Dword(@"HKLM\SOFTWARE\Policies\Microsoft\Windows\System", "EnableActivityFeed", 0, null)
                .Dword(@"HKLM\SOFTWARE\Policies\Microsoft\Windows\System", "PublishUserActivities", 0, null)
                .Dword(@"HKLM\SOFTWARE\Policies\Microsoft\Windows\System", "UploadUserActivities", 0, null));

            l.Add(T("gamedvr", TweakCategory.Basics, "Game DVR und Game Bar ausschalten",
                    "Beendet die Hintergrundaufnahme und das Game-Bar-Overlay, die Bilder pro Sekunde kosten.")
                .InPresets(Minimal, Standard, Gaming, Max, Lean)
                .Dword(@"HKCU\System\GameConfigStore", "GameDVR_Enabled", 0, 1)
                .Dword(@"HKCU\Software\Microsoft\Windows\CurrentVersion\GameDVR", "AppCaptureEnabled", 0, 1)
                .Dword(@"HKCU\Software\Microsoft\Windows\CurrentVersion\GameDVR", "HistoricalCaptureEnabled", 0, null)
                .Dword(@"HKLM\SOFTWARE\Policies\Microsoft\Windows\GameDVR", "AllowGameDVR", 0, null)
                .Dword(@"HKCU\Software\Microsoft\GameBar", "UseNexusForGameBarEnabled", 0, 1)
                .Dword(@"HKCU\Software\Microsoft\GameBar", "ShowStartupPanel", 0, 1));

            l.Add(T("location", TweakCategory.Basics, "Standortermittlung ausschalten",
                    "Verweigert Apps systemweit den Standortzugriff und stoppt den Standortdienst.")
                .InPresets(Standard, Max)
                .Str(@"HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\location", "Value", "Deny", "Allow")
                .Dword(@"HKLM\SYSTEM\CurrentControlSet\Services\lfsvc\Service\Configuration", "Status", 0, 1));

            l.Add(T("storage", TweakCategory.Basics, "Speicheroptimierung (Storage Sense) ausschalten",
                    "Windows räumt nicht mehr automatisch im Hintergrund Dateien auf.")
                .InPresets(Standard, Max)
                .Dword(@"HKCU\Software\Microsoft\Windows\CurrentVersion\StorageSense\Parameters\StoragePolicy", "01", 0, 1));

            l.Add(T("endtask", TweakCategory.Basics, "„Task beenden“ per Rechtsklick auf die Taskleiste",
                    "Fügt dem Rechtsklick-Menü der Taskleisten-Symbole den Eintrag „Task beenden“ hinzu (Windows 11).")
                .InPresets(Standard, Max)
                .Dword(@"HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced\TaskbarDeveloperSettings", "TaskbarEndTask", 1, 0));

            l.Add(T("consumer", TweakCategory.Basics, "Vorgeschlagene Apps und Werbung ausschalten",
                    "Windows installiert keine Vorschlags-Apps mehr und zeigt keine Tipps und Werbung in Start und Einstellungen.")
                .InPresets(Minimal, Standard, Gaming, Max, Lean)
                .Dword(@"HKLM\SOFTWARE\Policies\Microsoft\Windows\CloudContent", "DisableWindowsConsumerFeatures", 1, null)
                .Dword(CdmKey, "SubscribedContent-338388Enabled", 0, 1).Dword(CdmKey, "SubscribedContent-338389Enabled", 0, 1)
                .Dword(CdmKey, "SubscribedContent-353694Enabled", 0, 1).Dword(CdmKey, "SubscribedContent-353696Enabled", 0, 1)
                .Dword(CdmKey, "SubscribedContent-338393Enabled", 0, 1).Dword(CdmKey, "SilentInstalledAppsEnabled", 0, 1)
                .Dword(CdmKey, "SystemPaneSuggestionsEnabled", 0, 1).Dword(CdmKey, "OemPreInstalledAppsEnabled", 0, 1)
                .Dword(CdmKey, "PreInstalledAppsEnabled", 0, 1).Dword(CdmKey, "ContentDeliveryAllowed", 0, 1)
                .Dword(CdmKey, "SoftLandingEnabled", 0, 1).Dword(CdmKey, "RotatingLockScreenOverlayEnabled", 0, 1));

            l.Add(T("wer", TweakCategory.Basics, "Fehlerberichterstattung ausschalten",
                    "Die Windows-Fehlerberichterstattung sammelt und sendet keine Absturzdaten mehr.")
                .InPresets(Standard, Max, Lean)
                .Dword(@"HKLM\SOFTWARE\Microsoft\Windows\Windows Error Reporting", "Disabled", 1, null)
                .Add(new ServiceOp("WerSvc")));

            l.Add(T("bgapps", TweakCategory.Apps, "Hintergrund-Apps verbieten",
                    "Apps aus dem Microsoft Store dürfen nicht mehr im Hintergrund laufen.")
                .InPresets(Standard, Gaming, Max, Lean)
                .Dword(@"HKLM\SOFTWARE\Policies\Microsoft\Windows\AppPrivacy", "LetAppsRunInBackground", 2, null)
                .Dword(@"HKCU\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications", "GlobalUserDisabled", 1, 0));

            l.Add(T("copilot", TweakCategory.Apps, "Copilot und Recall deaktivieren",
                    "Schaltet Windows Copilot und die Recall-Datenanalyse per Richtlinie aus.")
                .InPresets(Standard, Max, Lean)
                .Dword(@"HKCU\Software\Policies\Microsoft\Windows\WindowsCopilot", "TurnOffWindowsCopilot", 1, null)
                .Dword(@"HKLM\SOFTWARE\Policies\Microsoft\Windows\WindowsCopilot", "TurnOffWindowsCopilot", 1, null)
                .Dword(@"HKLM\SOFTWARE\Policies\Microsoft\Windows\WindowsAI", "DisableAIDataAnalysis", 1, null));

            l.Add(T("widgets", TweakCategory.Apps, "Widgets und News ausschalten",
                    "Entfernt das Widgets-Board und den Nachrichtenfeed samt der dahinterliegenden Webprozesse.")
                .InPresets(Standard, Max, Lean)
                .Dword(@"HKLM\SOFTWARE\Policies\Microsoft\Dsh", "AllowNewsAndInterests", 0, null)
                .Dword(@"HKLM\SOFTWARE\Policies\Microsoft\Windows\Windows Feeds", "EnableFeeds", 0, null)
                .Dword(Adv, "TaskbarDa", 0, 1));

            l.Add(T("toasts", TweakCategory.Apps, "Alle Benachrichtigungen ausschalten",
                    "Keine Pop-ups mehr von Windows oder Apps, zum Beispiel während eines Spiels.")
                .RiskLevel(TweakRisk.Moderate).InPresets(Max, Lean)
                .Dword(@"HKCU\Software\Microsoft\Windows\CurrentVersion\PushNotifications", "ToastEnabled", 0, null));

            l.Add(T("searchlean", TweakCategory.Apps, "Windows-Suche ruhigstellen",
                    "Keine Websuchergebnisse, kein Cortana, keine Cloud-Suche und keine Suchhighlights. Das Suchfeld bleibt, tut aber im Hintergrund weniger.")
                .InPresets(Max, Lean)
                .Dword(@"HKLM\SOFTWARE\Policies\Microsoft\Windows\Windows Search", "AllowCortana", 0, null)
                .Dword(@"HKLM\SOFTWARE\Policies\Microsoft\Windows\Windows Search", "DisableWebSearch", 1, null)
                .Dword(@"HKLM\SOFTWARE\Policies\Microsoft\Windows\Windows Search", "ConnectedSearchUseWeb", 0, null)
                .Dword(@"HKLM\SOFTWARE\Policies\Microsoft\Windows\Windows Search", "AllowCloudSearch", 0, null)
                .Dword(@"HKCU\Software\Microsoft\Windows\CurrentVersion\SearchSettings", "IsDynamicSearchBoxEnabled", 0, 1)
                .Dword(@"HKCU\Software\Microsoft\Windows\CurrentVersion\Search", "BingSearchEnabled", 0, 1)
                .Dword(@"HKCU\Software\Policies\Microsoft\Windows\Explorer", "DisableSearchBoxSuggestions", 1, null));

            l.Add(T("dodl", TweakCategory.Network, "Windows Update: kein Upload an andere PCs",
                    "Die Übermittlungsoptimierung gibt heruntergeladene Updates nicht mehr an andere PCs weiter. Weniger Hintergrundverkehr und weniger Ping-Spitzen. Updates werden weiterhin installiert.")
                .InPresets(Standard, Gaming, Max)
                .Dword(@"HKLM\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization", "DODownloadMode", 0, null));

            // ---- Oberfläche ----
            l.Add(T("dark", TweakCategory.Interface, "Dunkles Windows-Design",
                    "Dunkler Modus für Windows und Apps.")
                .Dword(@"HKCU\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "AppsUseLightTheme", 0, 1)
                .Dword(@"HKCU\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "SystemUsesLightTheme", 0, 1));

            l.Add(T("fileext", TweakCategory.Interface, "Dateiendungen anzeigen",
                    "Zeigt .exe, .txt usw. im Explorer an. Hilft, getarnte Dateien zu erkennen.")
                .InPresets(Standard)
                .Dword(Adv, "HideFileExt", 0, 1));

            l.Add(T("hidden", TweakCategory.Interface, "Versteckte Dateien anzeigen",
                    "Zeigt versteckte Dateien und Ordner im Explorer an.")
                .Dword(Adv, "Hidden", 1, 2));

            l.Add(T("numlock", TweakCategory.Interface, "Num-Taste beim Start einschalten",
                    "Schaltet die Num-Taste beim Windows-Start ein.")
                .InPresets(Standard)
                .Str(@"HKCU\Control Panel\Keyboard", "InitialKeyboardIndicators", "2", "0")
                .Str(@"HKU\.DEFAULT\Control Panel\Keyboard", "InitialKeyboardIndicators", "2", "0"));

            l.Add(T("taskview", TweakCategory.Interface, "Taskansicht-Schaltfläche ausblenden",
                    "Entfernt die Schaltfläche „Taskansicht“ aus der Taskleiste.")
                .InPresets(Max).Dword(Adv, "ShowTaskViewButton", 0, 1));

            l.Add(T("searchbox", TweakCategory.Interface, "Suchfeld der Taskleiste ausblenden",
                    "Entfernt das Suchfeld aus der Taskleiste.")
                .InPresets(Max).Dword(@"HKCU\Software\Microsoft\Windows\CurrentVersion\Search", "SearchboxTaskbarMode", 0, 1));

            const string clsid = @"HKCU\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}";
            l.Add(T("classicmenu", TweakCategory.Interface, "Klassisches Rechtsklick-Menü",
                    "Zeigt unter Windows 11 sofort das vollständige Kontextmenü ohne „Weitere Optionen anzeigen“. Der Explorer wird dabei neu gestartet.")
                .Add(new RegValueOp(clsid + @"\InprocServer32", "", "", RegKind.String, null) { UndoDeleteKeyPath = clsid })
                .Custom("Explorer neu starten (die Taskleiste verschwindet kurz)", (ctx, d) => { RestartExplorer(); return OpOutcome.Applied; }, (ctx, d, h) => RestartExplorer()));

            l.Add(T("bsod", TweakCategory.Interface, "Detaillierter Bluescreen",
                    "Zeigt bei einem Bluescreen die technischen Details an. Hilft bei der Fehlersuche.")
                .Dword(@"HKLM\SYSTEM\CurrentControlSet\Control\CrashControl", "DisplayParameters", 1, 0));
        }

        private static void RestartExplorer()
        {
            foreach (Process p in Process.GetProcessesByName("explorer"))
            {
                try { p.Kill(); } catch (Exception) { }
                finally { p.Dispose(); }
            }
        }
    }
}
