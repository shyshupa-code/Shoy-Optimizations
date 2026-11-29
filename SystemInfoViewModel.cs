using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Input;
using Shoy.Core.Services;

namespace Shoy.ViewModels
{
    public sealed class SystemInfoViewModel : PageViewModel
    {
        private bool _busy, _loaded;
        private List<InfoSection> _raw = new List<InfoSection>();

        public ObservableCollection<InfoSection> Sections { get; private set; }
        public bool IsBusy { get { return _busy; } private set { Set(ref _busy, value); } }
        public ICommand RefreshCommand { get; private set; }
        public ICommand CopyCommand { get; private set; }

        public SystemInfoViewModel()
        {
            Sections = new ObservableCollection<InfoSection>();
            RefreshCommand = new AsyncCommand(o => LoadAsync());
            CopyCommand = new RelayCommand(o =>
            {
                if (_raw.Count == 0) return;
                Clipboard.SetText(SystemInfoService.ExportText(_raw));
                AppServices.ShowToast("Systeminformationen in die Zwischenablage kopiert.", false);
            });
        }

        public override void OnActivated() { if (!_loaded) { var ignore = LoadAsync(); } }

        private async Task LoadAsync()
        {
            IsBusy = true;
            try
            {
                _raw = await Task.Run(() => SystemInfoService.GetAll());
                Sections.Clear();
                foreach (InfoSection s in _raw) Sections.Add(s);
                _loaded = true;
            }
            finally { IsBusy = false; }
        }
    }
}
