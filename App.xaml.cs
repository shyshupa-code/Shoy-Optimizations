using System;
using System.ComponentModel;
using System.Diagnostics;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Threading;
using Shoy.Core.Infrastructure;
using Shoy.Core.Services;
using Shoy.Views;

namespace Shoy
{
    public partial class App : Application
    {
        private static Mutex _singleInstance;

        protected override void OnStartup(StartupEventArgs e)
        {
            base.OnStartup(e);
            AppPaths.EnsureDirectories();

            // Globale Fehlerbehandlung: Fehler werden protokolliert und führen nicht zum Absturz.
            DispatcherUnhandledException += OnDispatcherException;
            AppDomain.CurrentDomain.UnhandledException += (s, a) => Log.Error("Unbehandelter Fehler: " + a.ExceptionObject);
            TaskScheduler.UnobservedTaskException += (s, a) => { Log.Error("Task-Fehler", a.Exception); a.SetObserved(); };

            if (e.Args.Any(a => a.Equals("--dump-tweaks", StringComparison.OrdinalIgnoreCase)))
            {
                string target = e.Args.SkipWhile(a => !a.Equals("--dump-tweaks", StringComparison.OrdinalIgnoreCase)).Skip(1).FirstOrDefault() ?? "tweaks.md";
                System.IO.File.WriteAllText(target, Shoy.Core.Tweaks.TweakDocs.Generate(), System.Text.Encoding.UTF8);
                Environment.Exit(0);
                return;
            }

            if (e.Args.Any(a => a.Equals("--selftest", StringComparison.OrdinalIgnoreCase)))
            {
                // Kopfloser Selbsttest (für die automatische Prüfung im Build): kein Fenster, Ergebnis in eine Datei.
                string report = e.Args.SkipWhile(a => !a.Equals("--selftest", StringComparison.OrdinalIgnoreCase)).Skip(1).FirstOrDefault();
                if (string.IsNullOrEmpty(report)) report = System.IO.Path.Combine(System.IO.Path.GetTempPath(), "shoy-selftest.txt");
                int code = SelfTest.RunAndWriteReport(report);
                Environment.Exit(code);
                return;
            }

            // Administratorrechte: Das Manifest löst die UAC-Abfrage aus. Falls das Programm trotzdem ohne Rechte läuft, wird neu gestartet.
            if (!SystemEnvironment.IsAdministrator())
            {
                if (TryRelaunchAsAdmin()) { Shutdown(); return; }
                MessageBox.Show("shoy benötigt Administratorrechte, um Systemeinstellungen ändern zu können.\n\nBitte starte shoy erneut und bestätige die Windows-Abfrage (UAC).",
                    "shoy", MessageBoxButton.OK, MessageBoxImage.Warning);
                Shutdown();
                return;
            }

            bool created;
            _singleInstance = new Mutex(true, @"Global\shoy-9-single-instance", out created);
            if (!created)
            {
                MessageBox.Show("shoy läuft bereits.", "shoy", MessageBoxButton.OK, MessageBoxImage.Information);
                Shutdown();
                return;
            }

            Log.Info("shoy gestartet (Administrator: " + SystemEnvironment.IsAdministrator() + ", .NET " + Environment.Version + ")");
            AppServices.Init();
            AppServices.ApplyAccent(SettingsService.Current.AccentColor);
            AppServices.Monitor.Start(SettingsService.Current.RefreshIntervalMs);
            if (SettingsService.Current.HoldTimerResolution) ToolsService.SetTimerResolution(true);

            // Statische Systemdaten im Hintergrund laden, damit das Fenster sofort erscheint.
            Task.Run(() =>
            {
                try
                {
                    AppServices.Summary = SystemInfoService.GetSummary();
                    AppServices.RaiseSummaryLoaded();
                }
                catch (Exception ex) { Log.Error("Systemübersicht", ex); }
            });

            MainWindow win = new MainWindow();
            MainWindow = win;
            win.Show();
        }

        private static bool TryRelaunchAsAdmin()
        {
            try
            {
                string exe = Environment.ProcessPath;
                if (string.IsNullOrEmpty(exe)) return false;
                Process.Start(new ProcessStartInfo(exe) { UseShellExecute = true, Verb = "runas" });
                return true;
            }
            catch (Win32Exception) { return false; }   // UAC abgelehnt
            catch (Exception ex) { Log.Error("Neustart mit Administratorrechten", ex); return false; }
        }

        private void OnDispatcherException(object sender, DispatcherUnhandledExceptionEventArgs e)
        {
            Log.Error("Unbehandelter UI-Fehler", e.Exception);
            e.Handled = true;
            try { AppServices.ShowToast("Unerwarteter Fehler: " + e.Exception.Message + " (siehe Protokoll)", true); } catch (Exception) { }
        }

        protected override void OnExit(ExitEventArgs e)
        {
            try
            {
                if (AppServices.Monitor != null) AppServices.Monitor.Dispose();
                if (ToolsService.TimerHeld) ToolsService.SetTimerResolution(false);
                if (_singleInstance != null) _singleInstance.ReleaseMutex();
            }
            catch (Exception) { }
            base.OnExit(e);
        }
    }
}
