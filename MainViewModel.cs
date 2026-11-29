using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Windows;
using System.Windows.Media;
using System.Windows.Threading;
using Shoy.Core.Infrastructure;

namespace Shoy.ViewModels
{
    public sealed class NavItem
    {
        public string Key { get; set; }
        public string Title { get; set; }
        public Geometry Icon { get; set; }
        public PageViewModel Page { get; set; }
    }

    public sealed class MainViewModel : ViewModelBase
    {
        private NavItem _selected;
        private PageViewModel _current;
        private string _toast = "";
        private bool _toastVisible, _toastError;
        private readonly DispatcherTimer _toastTimer;

        public ObservableCollection<NavItem> Items { get; private set; }
        public string AdminText { get; private set; }
        public bool IsAdmin { get; private set; }
        public string VersionText { get; private set; }

        public NavItem SelectedNav
        {
            get { return _selected; }
            set
            {
                if (value == null || value == _selected) return;
                if (_current != null) _current.OnDeactivated();
                _selected = value;
                _current = value.Page;
                Raise(); Raise("CurrentPage");
                _current.OnActivated();
            }
        }

        public PageViewModel CurrentPage { get { return _current; } }
        public string Toast { get { return _toast; } private set { Set(ref _toast, value); } }
        public bool ToastVisible { get { return _toastVisible; } private set { Set(ref _toastVisible, value); } }
        public bool ToastError { get { return _toastError; } private set { Set(ref _toastError, value); } }

        public MainViewModel()
        {
            Items = new ObservableCollection<NavItem>
            {
                new NavItem { Key = "dashboard", Title = "Dashboard", Icon = Res("IconDashboard"), Page = new DashboardViewModel() },
                new NavItem { Key = "optimize", Title = "Systemoptimierung", Icon = Res("IconOptimize"), Page = new OptimizationViewModel() },
                new NavItem { Key = "taskmanager", Title = "Task Manager", Icon = Res("IconTaskManager"), Page = new TaskManagerViewModel() },
                new NavItem { Key = "services", Title = "Dienste", Icon = Res("IconServices"), Page = new ServicesViewModel() },
                new NavItem { Key = "startup", Title = "Autostart", Icon = Res("IconStartup"), Page = new StartupViewModel() },
                new NavItem { Key = "sysinfo", Title = "Systeminformationen", Icon = Res("IconInfo"), Page = new SystemInfoViewModel() },
                new NavItem { Key = "tools", Title = "Tools", Icon = Res("IconTools"), Page = new ToolsViewModel() },
                new NavItem { Key = "settings", Title = "Einstellungen", Icon = Res("IconSettings"), Page = new SettingsViewModel() }
            };

            IsAdmin = SystemEnvironment.IsAdministrator();
            AdminText = IsAdmin ? "Administrator" : "Eingeschränkt";
            System.Version v = System.Reflection.Assembly.GetExecutingAssembly().GetName().Version;
            VersionText = "Version " + (v == null ? "9.0" : v.Major + "." + v.Minor + "." + v.Build);

            _toastTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(5) };
            _toastTimer.Tick += (s, e) => { _toastTimer.Stop(); ToastVisible = false; };
            AppServices.ToastRequested += ShowToast;
            AppServices.NavigateRequested += NavigateTo;

            SelectedNav = Items[0];
        }

        private static Geometry Res(string key)
        {
            return Application.Current.TryFindResource(key) as Geometry;
        }

        private void ShowToast(string message, bool error)
        {
            Toast = message; ToastError = error; ToastVisible = true;
            _toastTimer.Stop(); _toastTimer.Start();
        }

        private void NavigateTo(string key)
        {
            foreach (NavItem n in Items)
                if (n.Key == key) { SelectedNav = n; return; }
        }

        public void Shutdown()
        {
            if (_current != null) _current.OnDeactivated();
        }
    }
}
