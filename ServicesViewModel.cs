using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Linq;
using System.Threading.Tasks;
using System.Windows.Data;
using System.Windows.Input;
using Shoy.Core.Services;
using Shoy.Views;

namespace Shoy.ViewModels
{
    public sealed class ServiceItem : ViewModelBase
    {
        private string _status, _startText;
        private int _startValue;
        private bool _delayed;

        public string Name { get; private set; }
        public string DisplayName { get; private set; }
        public bool IsProtected { get; private set; }
        public bool CanStop { get; private set; }
        public string Status { get { return _status; } private set { if (Set(ref _status, value)) { Raise("IsRunning"); } } }
        public string StartText { get { return _startText; } private set { Set(ref _startText, value); } }
        public int StartValue { get { return _startValue; } private set { Set(ref _startValue, value); } }
        public bool IsRunning { get { return _status == "Läuft"; } }
        public bool IsDisabled { get { return _startValue == 4; } }
        public string Badge { get { return IsProtected ? "Geschützt" : ""; } }

        public ServiceItem(ServiceEntry e) { Name = e.Name; DisplayName = e.DisplayName; Update(e); }

        public void Update(ServiceEntry e)
        {
            IsProtected = e.IsProtected; CanStop = e.CanStop;
            Status = e.Status; StartText = e.StartText; StartValue = e.StartValue; _delayed = e.Delayed;
            Raise("IsDisabled"); Raise("Badge");
        }
    }

    public sealed class ServicesViewModel : PageViewModel
    {
        private readonly Dictionary<string, ServiceItem> _map = new Dictionary<string, ServiceItem>();
        private string _search = "";
        private string _filter = "all";
        private ServiceItem _selected;
        private string _description = "";
        private string _summary = "";
        private bool _busy, _loaded;

        public ObservableCollection<ServiceItem> Items { get; private set; }
        public ICollectionView View { get; private set; }

        public string Search { get { return _search; } set { if (Set(ref _search, value)) View.Refresh(); } }
        public bool FilterAll { get { return _filter == "all"; } set { if (value) SetFilter("all"); } }
        public bool FilterRunning { get { return _filter == "running"; } set { if (value) SetFilter("running"); } }
        public bool FilterStopped { get { return _filter == "stopped"; } set { if (value) SetFilter("stopped"); } }
        public bool FilterDisabled { get { return _filter == "disabled"; } set { if (value) SetFilter("disabled"); } }
        public string Summary { get { return _summary; } private set { Set(ref _summary, value); } }
        public bool IsBusy { get { return _busy; } private set { Set(ref _busy, value); } }
        public string Description { get { return _description; } private set { Set(ref _description, value); } }

        public ServiceItem Selected
        {
            get { return _selected; }
            set { if (Set(ref _selected, value)) { Raise("HasSelection"); LoadDescription(); } }
        }
        public bool HasSelection { get { return _selected != null; } }

        public ICommand StartCommand { get; private set; }
        public ICommand StopCommand { get; private set; }
        public ICommand RestartCommand { get; private set; }
        public ICommand StartTypeCommand { get; private set; }
        public ICommand RestoreCommand { get; private set; }
        public ICommand RefreshCommand { get; private set; }

        public ServicesViewModel()
        {
            Items = new ObservableCollection<ServiceItem>();
            View = CollectionViewSource.GetDefaultView(Items);
            View.Filter = FilterItem;
            View.SortDescriptions.Add(new SortDescription("DisplayName", ListSortDirection.Ascending));

            StartCommand = new AsyncCommand(o => RunAsync("start"), o => _selected != null && !_selected.IsRunning);
            StopCommand = new AsyncCommand(o => RunAsync("stop"), o => _selected != null && _selected.IsRunning && !_selected.IsProtected);
            RestartCommand = new AsyncCommand(o => RunAsync("restart"), o => _selected != null && _selected.IsRunning && !_selected.IsProtected);
            StartTypeCommand = new AsyncCommand(o => SetStartTypeAsync(Convert.ToString(o)), o => _selected != null);
            RestoreCommand = new AsyncCommand(o => RestoreAsync(), o => _selected != null && WindowsServiceManager.HasOriginal(_selected.Name));
            RefreshCommand = new AsyncCommand(o => LoadAsync());
        }

        private void SetFilter(string f)
        {
            _filter = f;
            Raise("FilterAll"); Raise("FilterRunning"); Raise("FilterStopped"); Raise("FilterDisabled");
            View.Refresh();
        }

        private bool FilterItem(object o)
        {
            ServiceItem s = o as ServiceItem;
            if (s == null) return false;
            if (_filter == "running" && !s.IsRunning) return false;
            if (_filter == "stopped" && s.IsRunning) return false;
            if (_filter == "disabled" && !s.IsDisabled) return false;
            if (_search.Length > 0)
            {
                string q = _search.Trim();
                if (s.DisplayName.IndexOf(q, StringComparison.CurrentCultureIgnoreCase) < 0 && s.Name.IndexOf(q, StringComparison.CurrentCultureIgnoreCase) < 0) return false;
            }
            return true;
        }

        public override void OnActivated() { if (!_loaded) { var ignore = LoadAsync(); } }

        private async Task LoadAsync()
        {
            IsBusy = true;
            try
            {
                List<ServiceEntry> list = await Task.Run(() => WindowsServiceManager.List());
                string keep = _selected != null ? _selected.Name : null;
                HashSet<string> names = new HashSet<string>();
                foreach (ServiceEntry e in list)
                {
                    names.Add(e.Name);
                    ServiceItem item;
                    if (_map.TryGetValue(e.Name, out item)) item.Update(e);
                    else { item = new ServiceItem(e); _map[e.Name] = item; Items.Add(item); }
                }
                foreach (string gone in _map.Keys.Where(k => !names.Contains(k)).ToList()) { Items.Remove(_map[gone]); _map.Remove(gone); }
                View.Refresh();
                _loaded = true;
                Summary = list.Count + " Dienste  ·  " + list.Count(x => x.Status == "Läuft") + " laufen  ·  " + list.Count(x => x.StartValue == 4) + " deaktiviert";
                if (keep != null && _map.ContainsKey(keep)) Selected = _map[keep];
            }
            finally { IsBusy = false; }
        }

        private void LoadDescription()
        {
            if (_selected == null) { Description = ""; return; }
            string name = _selected.Name;
            Task.Run(() => ServiceControl.ResolveDescription(name)).ContinueWith(t =>
            {
                if (t.Status == TaskStatus.RanToCompletion) OnUi(() => { if (_selected != null && _selected.Name == name) Description = string.IsNullOrEmpty(t.Result) ? "Keine Beschreibung hinterlegt." : t.Result; });
            });
        }

        private async Task RunAsync(string action)
        {
            ServiceItem s = _selected;
            if (s == null) return;
            if (action != "start")
            {
                bool ok = Dialogs.Confirm(action == "stop" ? "Dienst stoppen?" : "Dienst neu starten?",
                    "„" + s.DisplayName + "“ (" + s.Name + ") wird " + (action == "stop" ? "gestoppt" : "neu gestartet") + ". Programme, die ihn nutzen, können kurzzeitig nicht funktionieren.",
                    null, action == "stop" ? "Stoppen" : "Neu starten");
                if (!ok) return;
            }
            string msg = "";
            string name = s.Name;
            bool done = await Task.Run(() =>
            {
                if (action == "start") return WindowsServiceManager.Start(name, out msg);
                if (action == "stop") return WindowsServiceManager.Stop(name, out msg);
                return WindowsServiceManager.Restart(name, out msg);
            });
            AppServices.ShowToast(s.DisplayName + ": " + msg, !done);
            await LoadAsync();
        }

        private async Task SetStartTypeAsync(string type)
        {
            ServiceItem s = _selected;
            if (s == null) return;
            ServiceStartType t = type == "auto" ? ServiceStartType.Automatic : (type == "delayed" ? ServiceStartType.AutomaticDelayed : (type == "disabled" ? ServiceStartType.Disabled : ServiceStartType.Manual));
            if (s.IsProtected && t == ServiceStartType.Disabled)
            {
                Dialogs.Info("Dienst geschützt", "„" + s.DisplayName + "“ gehört zu Windows-Kern, Anmeldung, Audio, Netzwerk, Sicherheit oder Updates und kann von shoy nicht deaktiviert werden.");
                return;
            }
            string label = t == ServiceStartType.Automatic ? "Automatisch" : (t == ServiceStartType.AutomaticDelayed ? "Automatisch (verzögert)" : (t == ServiceStartType.Manual ? "Manuell" : "Deaktiviert"));
            List<string> details = new List<string> { "Aktueller Starttyp: " + s.StartText, "Neuer Starttyp: " + label, "Der ursprüngliche Starttyp wird gesichert – mit „Original“ stellst du ihn wieder her." };
            bool ok = Dialogs.Confirm("Starttyp ändern?", "„" + s.DisplayName + "“ (" + s.Name + ")", details, "Ändern", t == ServiceStartType.Disabled);
            if (!ok) return;
            string msg = "";
            string name = s.Name;
            bool done = await Task.Run(() => WindowsServiceManager.SetStartType(name, t, out msg));
            AppServices.ShowToast(s.DisplayName + ": " + msg, !done);
            await LoadAsync();
        }

        private async Task RestoreAsync()
        {
            ServiceItem s = _selected;
            if (s == null) return;
            string msg = "";
            string name = s.Name;
            bool done = await Task.Run(() => WindowsServiceManager.RestoreOriginal(name, out msg));
            AppServices.ShowToast(s.DisplayName + ": " + msg, !done);
            await LoadAsync();
        }
    }
}
