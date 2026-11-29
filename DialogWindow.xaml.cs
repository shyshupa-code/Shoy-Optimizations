using System.Collections.Generic;
using System.Linq;
using System.Windows;

namespace Shoy.Views
{
    public partial class DialogWindow : Window
    {
        public DialogWindow()
        {
            InitializeComponent();
        }

        public static bool Show(string title, string message, IEnumerable<string> details, string warning, string confirmText, bool danger, bool infoOnly)
        {
            DialogWindow w = new DialogWindow();
            w.TitleText.Text = title;
            w.MessageText.Text = message ?? "";
            w.MessageText.Visibility = string.IsNullOrEmpty(message) ? Visibility.Collapsed : Visibility.Visible;
            if (!string.IsNullOrEmpty(warning)) { w.WarningText.Text = warning; w.WarningBox.Visibility = Visibility.Visible; }
            List<string> list = details == null ? new List<string>() : details.Where(d => !string.IsNullOrWhiteSpace(d)).ToList();
            if (list.Count > 0) { w.DetailsList.ItemsSource = list; w.DetailsBox.Visibility = Visibility.Visible; }
            w.OkButton.Content = confirmText ?? "OK";
            if (danger) w.OkButton.Style = (Style)Application.Current.FindResource("DangerButton");
            if (infoOnly) w.CancelButton.Visibility = Visibility.Collapsed;
            Window owner = Application.Current.MainWindow;
            if (owner != null && owner.IsVisible && owner != w) w.Owner = owner;
            bool? r = w.ShowDialog();
            return r == true;
        }

        private void OnOk(object sender, RoutedEventArgs e) { DialogResult = true; }
        private void OnCancel(object sender, RoutedEventArgs e) { DialogResult = false; }
    }

    /// <summary>Einheitliche, gestaltete Bestätigungs- und Hinweisdialoge.</summary>
    public static class Dialogs
    {
        public static bool Confirm(string title, string message, IEnumerable<string> details = null, string confirmText = "Fortfahren", bool danger = false, string warning = null)
        {
            return DialogWindow.Show(title, message, details, warning, confirmText, danger, false);
        }

        public static void Info(string title, string message, IEnumerable<string> details = null)
        {
            DialogWindow.Show(title, message, details, null, "OK", false, true);
        }
    }
}
