using System;
using System.Windows;
using System.Windows.Media;
using Shoy.Core.Infrastructure;
using Shoy.Core.Services;
using Shoy.Core.Tweaks;

namespace Shoy
{
    /// <summary>Gemeinsame Dienste der Anwendung (eine Instanz pro Prozess).</summary>
    public static class AppServices
    {
        public static MonitorHub Monitor { get; private set; }
        public static TweakEngine Engine { get; private set; }
        public static StaticSystemInfo Summary { get; set; }

        public static event Action<string, bool> ToastRequested;
        public static event Action<string> NavigateRequested;
        public static event Action SettingsChanged;
        public static event Action SummaryLoaded;

        public static void Navigate(string key)
        {
            Action<string> h = NavigateRequested;
            if (h != null) h(key);
        }

        public static void RaiseSettingsChanged()
        {
            Action h = SettingsChanged;
            if (h != null) h();
        }

        public static void RaiseSummaryLoaded()
        {
            Action h = SummaryLoaded;
            if (h != null) h();
        }

        public static void Init()
        {
            Monitor = new MonitorHub();
            Engine = new TweakEngine(new TweakContext(), TweakStateStore.Default());
            Summary = new StaticSystemInfo();
        }

        public static void ShowToast(string message, bool isError = false)
        {
            Action<string, bool> h = ToastRequested;
            if (h == null) return;
            Application app = Application.Current;
            if (app == null) return;
            app.Dispatcher.BeginInvoke(new Action(() => h(message, isError)));
        }

        public static void ApplyAccent(string hex)
        {
            try
            {
                Color c = (Color)ColorConverter.ConvertFromString(hex);
                Application.Current.Resources["AccentBrush"] = new SolidColorBrush(c);
                Application.Current.Resources["AccentDimBrush"] = new SolidColorBrush(Color.FromArgb(0x26, c.R, c.G, c.B));
            }
            catch (Exception ex) { Log.Warn("Akzentfarbe ungültig: " + ex.Message); }
        }
    }
}
