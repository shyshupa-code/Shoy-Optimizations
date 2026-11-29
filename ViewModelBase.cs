using System;
using System.ComponentModel;
using System.Runtime.CompilerServices;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Input;

namespace Shoy.ViewModels
{
    public abstract class ViewModelBase : INotifyPropertyChanged
    {
        public event PropertyChangedEventHandler PropertyChanged;

        protected void Raise([CallerMemberName] string name = null)
        {
            PropertyChangedEventHandler h = PropertyChanged;
            if (h != null) h(this, new PropertyChangedEventArgs(name));
        }

        protected bool Set<T>(ref T field, T value, [CallerMemberName] string name = null)
        {
            if (Equals(field, value)) return false;
            field = value;
            Raise(name);
            return true;
        }

        /// <summary>Führt eine Aktion sicher im UI-Thread aus.</summary>
        protected static void OnUi(Action a)
        {
            Application app = Application.Current;
            if (app == null) return;
            if (app.Dispatcher.CheckAccess()) a();
            else app.Dispatcher.BeginInvoke(a);
        }
    }

    public sealed class RelayCommand : ICommand
    {
        private readonly Action<object> _execute;
        private readonly Predicate<object> _canExecute;

        public RelayCommand(Action<object> execute, Predicate<object> canExecute = null)
        {
            _execute = execute; _canExecute = canExecute;
        }

        public event EventHandler CanExecuteChanged
        {
            add { CommandManager.RequerySuggested += value; }
            remove { CommandManager.RequerySuggested -= value; }
        }

        public bool CanExecute(object parameter) { return _canExecute == null || _canExecute(parameter); }

        public void Execute(object parameter)
        {
            try { _execute(parameter); }
            catch (Exception ex)
            {
                Shoy.Core.Infrastructure.Log.Error("Befehl fehlgeschlagen", ex);
                AppServices.ShowToast("Fehler: " + ex.Message, true);
            }
        }
    }

    /// <summary>Asynchroner Befehl: deaktiviert sich während der Ausführung und fängt Ausnahmen ab (kein Absturz).</summary>
    public sealed class AsyncCommand : ICommand
    {
        private readonly Func<object, Task> _execute;
        private readonly Predicate<object> _canExecute;
        private bool _running;

        public AsyncCommand(Func<object, Task> execute, Predicate<object> canExecute = null)
        {
            _execute = execute; _canExecute = canExecute;
        }

        public event EventHandler CanExecuteChanged
        {
            add { CommandManager.RequerySuggested += value; }
            remove { CommandManager.RequerySuggested -= value; }
        }

        public bool CanExecute(object parameter) { return !_running && (_canExecute == null || _canExecute(parameter)); }

        public async void Execute(object parameter)
        {
            if (_running) return;
            _running = true;
            CommandManager.InvalidateRequerySuggested();
            try { await _execute(parameter); }
            catch (Exception ex)
            {
                Shoy.Core.Infrastructure.Log.Error("Befehl fehlgeschlagen", ex);
                AppServices.ShowToast("Fehler: " + ex.Message, true);
            }
            finally
            {
                _running = false;
                CommandManager.InvalidateRequerySuggested();
            }
        }
    }

    /// <summary>Basisklasse der Seiten; wird aktiviert, wenn sie sichtbar wird, und deaktiviert, wenn sie verlassen wird.</summary>
    public abstract class PageViewModel : ViewModelBase
    {
        public virtual void OnActivated() { }
        public virtual void OnDeactivated() { }
    }
}
