using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows.Input;
using Shoy.Core.Services;
using Shoy.Views;

namespace Shoy.ViewModels
{
    public sealed class StartupItem : ViewModelBase
    {
        private bool _enabled;
        private bool _suppress;
        public StartupEntry Entry { get; private set; }
        public string Name { get { return Entry.Name; } }
        public string Command { get { return Entry.Command; } }
        public string SourceText { get { return Entry.SourceText; } }
        public string Publisher { get { return string.IsNullOrEmpty(Entry.Publisher) ? "–" : Entry.Publisher; } }

        public bool IsEnabled
        {
            get { return _enabled; }
            set
            {
                if (_enabled == value) return;
                if (_suppress) { _enabled = value; Raise(); return; }
                bool ok = StartupManager.SetEnabled(Entry, value);
                if (ok) { _enabled = value; Raise(); AppServices.ShowToast(Name + (value ? ": beim Start aktiviert" : ": beim Start deaktiviert"), false); }
                else { Raise(); AppServices.ShowToast("Status von " + Name + " konnte nicht geändert werden.", true); }
            }
        }

        public StartupItem(StartupEntry e) { Entry = e; _enabled = e.IsEnabled; }
    }

    public sealed class RemovedItem
    {
        public string Serialized { get; set; }
        public string Text { get; set; }
    }

    public sealed class StartupViewModel : PageViewModel
    {
        private StartupItem _selected;
        private string _summary = "";
        private bool _busy;

        public ObservableCollection<StartupItem> Items { get; private set; }
        public ObservableCollection<RemovedItem> Removed { get; private set; }
        public string Summary { get { return _summary; } private set { Set(ref _summary, value); } }
        public bool IsBusy { get { return _busy; } private set { Set(ref _busy, value); } }
        public bool HasRemoved { get { return Removed.Count > 0; } }
        public bool IsEmpty { get { return Items.Count == 0 && !_busy; } }

        public StartupItem Selected
        {
            get { return _selected; }
            set { if (Set(ref _selected, value)) Raise("HasSelection"); }
        }
        public bool HasSelection { get { return _selected != null; } }

        public ICommand RefreshCommand { get; private set; }
        public ICommand RemoveCommand { get; private set; }
        public ICommand RestoreCommand { get; private set; }
        public ICommand OpenLocationCommand { get; private set; }

        public StartupViewModel()
        {
            Items = new ObservableCollection<StartupItem>();
            Removed = new ObservableCollection<RemovedItem>();
            RefreshCommand = new AsyncCommand(o => LoadAsync());
            RemoveCommand = new AsyncCommand(o => RemoveAsync(), o => _selected != null);
            RestoreCommand = new RelayCommand(o => Restore(o as RemovedItem));
            OpenLocationCommand = new RelayCommand(o => OpenLocation(), o => _selected != null);
        }

        public override void OnActivated() { var ignore = LoadAsync(); }

        private async Task LoadAsync()
        {
            IsBusy = true;
            try
            {
                List<StartupEntry> list = await Task.Run(() => StartupManager.GetAll());
                string keep = _selected != null ? _selected.Name : null;
                Items.Clear();
                foreach (StartupEntry e in list) Items.Add(new StartupItem(e));
                Removed.Clear();
                foreach (string s in StartupManager.JournalList()) Removed.Add(new RemovedItem { Serialized = s, Text = StartupManager.DescribeSerialized(s) });
                Raise("HasRemoved");
                int on = list.Count(x => x.IsEnabled);
                Summary = list.Count + " Einträge  ·  " + on + " aktiv  ·  " + (list.Count - on) + " deaktiviert";
                if (keep != null) Selected = Items.FirstOrDefault(i => i.Name == keep);
            }
            finally { IsBusy = false; Raise("IsEmpty"); }
        }

        private async Task RemoveAsync()
        {
            StartupItem it = _selected;
            if (it == null) return;
            bool ok = Dialogs.Confirm("Autostart-Eintrag entfernen?", "„" + it.Name + "“ wird aus dem Windows-Start gelöscht.",
                new[] { "Befehl: " + it.Command, "Der Eintrag wird gesichert und lässt sich unten unter „Entfernte Einträge“ wiederherstellen.", "Tipp: Zum Ausprobieren reicht es meist, den Schalter auf „aus“ zu stellen." },
                "Entfernen", true);
            if (!ok) return;
            string backup = await Task.Run(() => StartupManager.Remove(it.Entry));
            if (backup == null) { AppServices.ShowToast("Eintrag konnte nicht entfernt werden.", true); return; }
            StartupManager.JournalAdd(backup);
            AppServices.ShowToast(it.Name + " entfernt (gesichert).", false);
            await LoadAsync();
        }

        private void Restore(RemovedItem r)
        {
            if (r == null) return;
            if (StartupManager.Restore(r.Serialized))
            {
                StartupManager.JournalRemove(r.Serialized);
                AppServices.ShowToast(r.Text + " wiederhergestellt.", false);
                var ignore = LoadAsync();
            }
            else AppServices.ShowToast("Wiederherstellung fehlgeschlagen.", true);
        }

        private void OpenLocation()
        {
            if (_selected == null) return;
            string exe = _selected.Entry.TargetExe;
            try
            {
                if (!string.IsNullOrEmpty(exe) && File.Exists(exe)) Process.Start(new ProcessStartInfo("explorer.exe", "/select,\"" + exe + "\"") { UseShellExecute = true });
                else AppServices.ShowToast("Die Datei wurde nicht gefunden.", true);
            }
            catch (Exception ex) { AppServices.ShowToast(ex.Message, true); }
        }
    }
}
