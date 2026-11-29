using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Data;
using System.Windows.Input;
using Shoy.Core.Infrastructure;
using Shoy.Core.Services;
using Shoy.Core.Tweaks;
using Shoy.Views;

namespace Shoy.ViewModels
{
    public sealed class TweakItem : ViewModelBase
    {
        private readonly OptimizationViewModel _owner;
        private TweakStatus _status;
        private bool _busy, _expanded;

        public Tweak Tweak { get; private set; }
        public string Id { get { return Tweak.Id; } }
        public string Name { get { return Tweak.Name; } }
        public string Description { get { return Tweak.Description; } }
        public string CategoryText { get { return TweakCategoryNames.Display(Tweak.Category); } }
        public TweakRisk Risk { get { return Tweak.Risk; } }
        public string RiskText { get { return TweakCategoryNames.RiskText(Tweak.Risk); } }
        public bool RequiresReboot { get { return Tweak.RequiresReboot; } }
        public bool IsAction { get { return Tweak.IsAction; } }
        public bool Reversible { get { return Tweak.Reversible; } }
        public string Warning { get { return Tweak.Warning; } }
        public bool HasWarning { get { return !string.IsNullOrEmpty(Tweak.Warning); } }
        public List<string> Changes { get; private set; }

        public bool IsLocked { get { return Tweak.Risk == TweakRisk.Dangerous && !SettingsService.Current.UnlockDangerous; } }
        public bool IsActive { get { return _status != TweakStatus.Inactive; } }
        public bool IsExternal { get { return _status == TweakStatus.ActiveExternal; } }
        public bool CanApply { get { return !_busy && !IsLocked && (!IsActive || IsAction); } }
        public bool CanUndo { get { return !_busy && IsActive && Tweak.Reversible && !IsAction; } }
        public bool ShowApply { get { return !IsActive || IsAction; } }
        public bool ShowUndo { get { return IsActive && Tweak.Reversible && !IsAction; } }
        public bool ShowIrreversibleNote { get { return IsActive && !Tweak.Reversible && !IsAction; } }

        public string StatusText
        {
            get
            {
                if (_busy) return "Wird ausgeführt …";
                if (IsLocked) return "Gesperrt";
                if (_status == TweakStatus.Active) return "Aktiv";
                if (_status == TweakStatus.ActiveExternal) return "Aktiv (bereits gesetzt)";
                return IsAction ? "Aktion" : "Inaktiv";
            }
        }

        public string ApplyText { get { return IsAction ? "Ausführen" : "Anwenden"; } }
        public string LockText { get { return "Gefährlicher Tweak – in den Einstellungen freischalten"; } }

        public TweakStatus Status { get { return _status; } set { if (Set(ref _status, value)) RaiseState(); } }
        public bool IsBusy { get { return _busy; } set { if (Set(ref _busy, value)) RaiseState(); } }
        public bool IsExpanded { get { return _expanded; } set { Set(ref _expanded, value); } }

        public ICommand ApplyCommand { get; private set; }
        public ICommand UndoCommand { get; private set; }
        public ICommand ToggleDetailsCommand { get; private set; }

        public TweakItem(Tweak t, OptimizationViewModel owner)
        {
            Tweak = t; _owner = owner;
            Changes = t.DescribeChanges().ToList();
            ApplyCommand = new AsyncCommand(o => _owner.ApplyAsync(this), o => CanApply);
            UndoCommand = new AsyncCommand(o => _owner.UndoAsync(this), o => CanUndo);
            ToggleDetailsCommand = new RelayCommand(o => IsExpanded = !IsExpanded);
        }

        public void RaiseState()
        {
            Raise("IsActive"); Raise("IsExternal"); Raise("CanApply"); Raise("CanUndo"); Raise("StatusText"); Raise("IsLocked"); Raise("ShowIrreversibleNote"); Raise("ShowApply"); Raise("ShowUndo");
        }
    }

    public sealed class CategoryChip : ViewModelBase
    {
        private bool _selected;
        private readonly Action<CategoryChip> _onSelected;
        public string Name { get; private set; }
        public string Key { get; private set; }
        public bool IsSelected { get { return _selected; } set { if (Set(ref _selected, value) && value) _onSelected(this); } }
        public CategoryChip(string name, string key, Action<CategoryChip> onSelected) { Name = name; Key = key; _onSelected = onSelected; }
    }

    public sealed class PresetItem
    {
        public string Id { get; set; }
        public string Title { get; set; }
        public string Description { get; set; }
        public string CountText { get; set; }
    }

    public sealed class OptimizationViewModel : PageViewModel
    {
        private string _search = "";
        private bool _onlyActive;
        private string _categoryKey = "";
        private bool _busy;
        private double _progress;
        private string _progressText = "";
        private string _summary = "";
        private bool _showLog;
        private bool _hooked;

        public ObservableCollection<TweakItem> Items { get; private set; }
        public ObservableCollection<CategoryChip> Categories { get; private set; }
        public ObservableCollection<PresetItem> Presets { get; private set; }
        public ObservableCollection<string> LogLines { get; private set; }
        public ICollectionView View { get; private set; }

        public string Search { get { return _search; } set { if (Set(ref _search, value)) View.Refresh(); } }
        public bool OnlyActive { get { return _onlyActive; } set { if (Set(ref _onlyActive, value)) View.Refresh(); } }
        public bool IsBusy { get { return _busy; } private set { Set(ref _busy, value); } }
        public double Progress { get { return _progress; } private set { Set(ref _progress, value); } }
        public string ProgressText { get { return _progressText; } private set { Set(ref _progressText, value); } }
        public string Summary { get { return _summary; } private set { Set(ref _summary, value); } }
        public bool ShowLog { get { return _showLog; } set { Set(ref _showLog, value); } }

        public ICommand ApplyPresetCommand { get; private set; }
        public ICommand UndoAllCommand { get; private set; }
        public ICommand OpenRestoreCommand { get; private set; }
        public ICommand RefreshCommand { get; private set; }
        public ICommand ClearLogCommand { get; private set; }

        public OptimizationViewModel()
        {
            Items = new ObservableCollection<TweakItem>();
            Categories = new ObservableCollection<CategoryChip>();
            Presets = new ObservableCollection<PresetItem>();
            LogLines = new ObservableCollection<string>();

            foreach (Tweak t in TweakCatalog.All) Items.Add(new TweakItem(t, this));

            View = CollectionViewSource.GetDefaultView(Items);
            View.GroupDescriptions.Add(new PropertyGroupDescription("CategoryText"));
            View.Filter = FilterItem;

            Categories.Add(new CategoryChip("Alle", "", OnCategory) { IsSelected = true });
            foreach (TweakCategory c in Enum.GetValues(typeof(TweakCategory)).Cast<TweakCategory>().Where(cat => TweakCatalog.All.Any(tw => tw.Category == cat)))
                Categories.Add(new CategoryChip(TweakCategoryNames.Display(c), c.ToString(), OnCategory));

            foreach (TweakPreset p in TweakCatalog.Presets)
            {
                int n = TweakCatalog.All.Count(t => t.Presets.Contains(p.Id) && t.Risk != TweakRisk.Dangerous);
                Presets.Add(new PresetItem { Id = p.Id, Title = p.Title, Description = p.Description, CountText = n + " Tweaks" });
            }

            ApplyPresetCommand = new AsyncCommand(o => ApplyPresetAsync(o as PresetItem), o => !IsBusy);
            UndoAllCommand = new AsyncCommand(o => UndoAllAsync(), o => !IsBusy);
            OpenRestoreCommand = new RelayCommand(o => ReportTool(ToolsService.OpenSystemRestore()));
            RefreshCommand = new AsyncCommand(o => RefreshStatusAsync());
            ClearLogCommand = new RelayCommand(o => LogLines.Clear());

            AppServices.SettingsChanged += () => OnUi(() => { foreach (TweakItem i in Items) i.RaiseState(); });
        }

        private void OnCategory(CategoryChip chip) { _categoryKey = chip.Key; View.Refresh(); }

        private bool FilterItem(object o)
        {
            TweakItem t = o as TweakItem;
            if (t == null) return false;
            if (_categoryKey.Length > 0 && t.Tweak.Category.ToString() != _categoryKey) return false;
            if (_onlyActive && !t.IsActive) return false;
            if (_search.Length > 0)
            {
                string s = _search.Trim();
                if (t.Name.IndexOf(s, StringComparison.CurrentCultureIgnoreCase) < 0 &&
                    t.Description.IndexOf(s, StringComparison.CurrentCultureIgnoreCase) < 0 &&
                    t.Id.IndexOf(s, StringComparison.CurrentCultureIgnoreCase) < 0) return false;
            }
            return true;
        }

        public override void OnActivated()
        {
            if (!_hooked) { Log.LineWritten += OnLogLine; _hooked = true; }
            var ignore = RefreshStatusAsync();
        }

        public override void OnDeactivated() { }

        private void OnLogLine(string line)
        {
            OnUi(() =>
            {
                LogLines.Add(line);
                while (LogLines.Count > 400) LogLines.RemoveAt(0);
            });
        }

        public async Task RefreshStatusAsync()
        {
            List<TweakItem> items = Items.ToList();
            Dictionary<string, TweakStatus> map = await Task.Run(() =>
            {
                Dictionary<string, TweakStatus> m = new Dictionary<string, TweakStatus>();
                foreach (TweakItem i in items) m[i.Id] = AppServices.Engine.GetStatus(i.Tweak);
                return m;
            });
            foreach (TweakItem i in items) i.Status = map[i.Id];
            UpdateSummary();
            View.Refresh();
        }

        private void UpdateSummary()
        {
            int active = Items.Count(i => i.IsActive && !i.IsAction);
            Summary = active + " von " + Items.Count(i => !i.IsAction) + " Tweaks aktiv";
        }

        private static void ReportTool(ToolResult r) { if (!r.Ok || r.Message.Length > 0) AppServices.ShowToast(r.Message, !r.Ok); }

        // ---------------------------------------------------------------- Anwenden / Rückgängig
        public async Task ApplyAsync(TweakItem item)
        {
            if (item.IsLocked) { AppServices.ShowToast("Dieser Tweak ist gesperrt. Schalte gefährliche Tweaks in den Einstellungen frei.", true); return; }

            List<string> details = new List<string>(item.Changes);
            if (item.Reversible && !item.IsAction) details.Add("Der Ursprungszustand wird vorher gesichert – du kannst den Tweak jederzeit rückgängig machen.");
            if (!item.Reversible && !item.IsAction) details.Add("Dieser Tweak kann von shoy NICHT rückgängig gemacht werden.");
            if (item.RequiresReboot) details.Add("Ein Neustart ist nötig, damit die Änderung wirkt.");

            string warning = item.Warning;
            if (string.IsNullOrEmpty(warning) && item.Risk == TweakRisk.Advanced) warning = "Erweiterter Tweak: Er greift in Treiber-, Energie- oder Systemeinstellungen ein. Lies die Beschreibung genau.";

            bool ok = Dialogs.Confirm(item.Name, item.Description, details, item.IsAction ? "Ausführen" : "Anwenden", item.Risk == TweakRisk.Dangerous, warning);
            if (!ok) return;
            if (item.Risk == TweakRisk.Dangerous)
            {
                ok = Dialogs.Confirm("Wirklich anwenden?", "„" + item.Name + "“ ist als gefährlich eingestuft. Lege vorher einen Wiederherstellungspunkt an (Dashboard).", null, "Ja, anwenden", true);
                if (!ok) return;
            }

            item.IsBusy = true;
            try
            {
                TweakResult r = await Task.Run(() => AppServices.Engine.Apply(item.Tweak));
                item.Status = await Task.Run(() => AppServices.Engine.GetStatus(item.Tweak));
                AppServices.ShowToast(item.Name + ": " + r.Summary + (r.Success && r.NeedsReboot ? " – Neustart nötig" : ""), !r.Success);
            }
            finally { item.IsBusy = false; UpdateSummary(); View.Refresh(); }
        }

        public async Task UndoAsync(TweakItem item)
        {
            bool ok = Dialogs.Confirm("„" + item.Name + "“ rückgängig machen?", "Der gesicherte Ursprungszustand wird wiederhergestellt.", null, "Rückgängig machen");
            if (!ok) return;
            item.IsBusy = true;
            try
            {
                TweakResult r = await Task.Run(() => AppServices.Engine.Undo(item.Tweak));
                item.Status = await Task.Run(() => AppServices.Engine.GetStatus(item.Tweak));
                AppServices.ShowToast(item.Name + ": " + r.Summary + (r.Success && r.NeedsReboot ? " – Neustart nötig" : ""), !r.Success);
            }
            finally { item.IsBusy = false; UpdateSummary(); View.Refresh(); }
        }

        public async Task ApplyPresetAsync(PresetItem preset)
        {
            if (preset == null) return;
            List<Tweak> todo = TweakCatalog.All.Where(t => t.Presets.Contains(preset.Id) && t.Risk != TweakRisk.Dangerous)
                .Where(t => AppServices.Engine.GetStatus(t) == TweakStatus.Inactive).ToList();
            if (todo.Count == 0) { AppServices.ShowToast("Alle Tweaks dieses Profils sind bereits aktiv.", false); return; }

            List<string> details = todo.Select(t => t.Name + (t.RequiresReboot ? "  (Neustart)" : "")).ToList();
            details.Add("Gefährliche Tweaks sind nie Teil eines Profils.");
            if (todo.Any(t => t.Id == "restore")) details.Insert(0, "Zuerst wird ein Wiederherstellungspunkt erstellt.");
            bool ok = Dialogs.Confirm("Profil „" + preset.Title + "“ anwenden?", preset.Description + "\n" + todo.Count + " Tweaks werden angewendet. Jeder Tweak sichert seinen Ursprungszustand und lässt sich einzeln zurücknehmen.", details, "Profil anwenden");
            if (!ok) return;

            IsBusy = true; Progress = 0; ProgressText = "Starte …"; ShowLog = true;
            try
            {
                int okCount = 0, failCount = 0;
                await Task.Run(() =>
                {
                    List<TweakResult> results = AppServices.Engine.RunPreset(preset.Id, TweakCatalog.All, p =>
                    {
                        OnUi(() => { Progress = p.Index * 100.0 / p.Total; ProgressText = p.Index + " / " + p.Total + "  ·  " + p.TweakName; });
                    }, CancellationToken.None);
                    okCount = results.Count(r => r.Success); failCount = results.Count(r => !r.Success);
                });
                await RefreshStatusAsync();
                AppServices.ShowToast("Profil „" + preset.Title + "“: " + okCount + " erfolgreich" + (failCount > 0 ? ", " + failCount + " übersprungen/fehlgeschlagen (siehe Protokoll)" : ""), failCount > 0 && okCount == 0);
            }
            finally { IsBusy = false; ProgressText = ""; Progress = 0; }
        }

        public async Task UndoAllAsync()
        {
            List<Tweak> active = Items.Where(i => i.IsActive && i.Reversible && !i.IsAction).Select(i => i.Tweak).ToList();
            if (active.Count == 0) { AppServices.ShowToast("Es sind keine rückgängig machbaren Tweaks aktiv.", false); return; }
            bool ok = Dialogs.Confirm("Alle Tweaks zurücksetzen?", active.Count + " aktive Tweaks werden auf ihren gesicherten Ursprungszustand zurückgesetzt.",
                active.Select(t => t.Name), "Alles zurücksetzen", true);
            if (!ok) return;
            IsBusy = true; Progress = 0; ShowLog = true;
            try
            {
                await Task.Run(() =>
                {
                    int i = 0;
                    foreach (Tweak t in active)
                    {
                        AppServices.Engine.Undo(t);
                        i++;
                        int n = i;
                        OnUi(() => { Progress = n * 100.0 / active.Count; ProgressText = n + " / " + active.Count + "  ·  " + t.Name; });
                    }
                });
                await RefreshStatusAsync();
                AppServices.ShowToast("Alle Tweaks wurden zurückgesetzt.", false);
            }
            finally { IsBusy = false; ProgressText = ""; Progress = 0; }
        }
    }
}
