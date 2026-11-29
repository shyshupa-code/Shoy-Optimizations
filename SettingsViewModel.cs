using System;
using System.Collections.ObjectModel;
using System.Reflection;
using System.Windows.Input;
using Shoy.Core.Infrastructure;
using Shoy.Core.Services;
using Shoy.Views;

namespace Shoy.ViewModels
{
    public sealed class AccentOption : ViewModelBase
    {
        private bool _selected;
        private readonly Action<AccentOption> _onSelected;
        public string Name { get; private set; }
        public string Hex { get; private set; }
        public bool IsSelected { get { return _selected; } set { if (Set(ref _selected, value) && value) _onSelected(this); } }
        public AccentOption(string name, string hex, Action<AccentOption> onSelected) { Name = name; Hex = hex; _onSelected = onSelected; }
    }

    public sealed class SettingsViewModel : PageViewModel
    {
        public ObservableCollection<AccentOption> Accents { get; private set; }
        public string VersionText { get; private set; }
        public string AdminText { get; private set; }
        public string DataPath { get { return AppPaths.Root; } }

        public bool UnlockDangerous
        {
            get { return SettingsService.Current.UnlockDangerous; }
            set
            {
                if (value == SettingsService.Current.UnlockDangerous) return;
                if (value)
                {
                    bool ok = Dialogs.Confirm("Gefährliche Tweaks freischalten?",
                        "Diese Tweaks können Sicherheit, Stabilität oder Komfort deines PCs beeinträchtigen (z. B. Spectre-Schutz aus, Dienste in großer Zahl deaktivieren, Apps entfernen).",
                        new[] { "Jeder gefährliche Tweak verlangt weiterhin eine eigene, doppelte Bestätigung.", "Lege vorher einen Wiederherstellungspunkt an.", "Gefährliche Tweaks sind nie Teil eines Profils." },
                        "Freischalten", true, "Nur freischalten, wenn du genau weißt, was du tust.");
                    if (!ok) { Raise(); return; }
                }
                SettingsService.Current.UnlockDangerous = value;
                SettingsService.Save();
                Raise();
                AppServices.RaiseSettingsChanged();
            }
        }

        public bool HoldTimer
        {
            get { return SettingsService.Current.HoldTimerResolution; }
            set
            {
                SettingsService.Current.HoldTimerResolution = value;
                SettingsService.Save();
                bool ok = ToolsService.SetTimerResolution(value);
                if (value && !ok) AppServices.ShowToast("Die Timer-Auflösung konnte nicht gesetzt werden.", true);
                Raise();
            }
        }

        public bool AutoPurge
        {
            get { return SettingsService.Current.AutoPurgeStandby; }
            set { SettingsService.Current.AutoPurgeStandby = value; SettingsService.Save(); Raise(); }
        }

        public bool Interval500 { get { return SettingsService.Current.RefreshIntervalMs == 500; } set { if (value) SetInterval(500); } }
        public bool Interval1000 { get { return SettingsService.Current.RefreshIntervalMs == 1000; } set { if (value) SetInterval(1000); } }
        public bool Interval2000 { get { return SettingsService.Current.RefreshIntervalMs == 2000; } set { if (value) SetInterval(2000); } }

        public ICommand OpenLogsCommand { get; private set; }
        public ICommand OpenDataCommand { get; private set; }

        public SettingsViewModel()
        {
            Version v = Assembly.GetExecutingAssembly().GetName().Version;
            VersionText = "shoy " + (v == null ? "9.0" : v.Major + "." + v.Minor + "." + v.Build);
            AdminText = SystemEnvironment.IsAdministrator() ? "Mit Administratorrechten gestartet" : "Ohne Administratorrechte – viele Funktionen sind eingeschränkt";
            Accents = new ObservableCollection<AccentOption>();
            string current = SettingsService.Current.AccentColor;
            AddAccent("Cyan", "#22D3EE", current); AddAccent("Türkis", "#2DD4BF", current); AddAccent("Blau", "#60A5FA", current);
            AddAccent("Violett", "#A78BFA", current); AddAccent("Rosa", "#F472B6", current); AddAccent("Grün", "#4ADE80", current);
            OpenLogsCommand = new RelayCommand(o => ToolsService.OpenFolder(AppPaths.LogDir));
            OpenDataCommand = new RelayCommand(o => ToolsService.OpenFolder(AppPaths.Root));
        }

        private void AddAccent(string name, string hex, string current)
        {
            AccentOption a = new AccentOption(name, hex, OnAccent);
            Accents.Add(a);
            a.IsSelected = string.Equals(hex, current, StringComparison.OrdinalIgnoreCase);
        }

        private void OnAccent(AccentOption a)
        {
            if (string.Equals(SettingsService.Current.AccentColor, a.Hex, StringComparison.OrdinalIgnoreCase)) { AppServices.ApplyAccent(a.Hex); return; }
            SettingsService.Current.AccentColor = a.Hex;
            SettingsService.Save();
            AppServices.ApplyAccent(a.Hex);
        }

        private void SetInterval(int ms)
        {
            SettingsService.Current.RefreshIntervalMs = ms;
            SettingsService.Save();
            AppServices.Monitor.Start(ms);
            Raise("Interval500"); Raise("Interval1000"); Raise("Interval2000");
        }
    }
}
