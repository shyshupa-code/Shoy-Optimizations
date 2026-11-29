using System;
using System.Globalization;
using System.Windows;
using System.Windows.Data;
using System.Windows.Media;
using Shoy.Core.Tweaks;

namespace Shoy.Converters
{
    /// <summary>true → sichtbar. Mit ConverterParameter "invert" umgekehrt.</summary>
    public sealed class BoolToVisibilityConverter : IValueConverter
    {
        public object Convert(object value, Type targetType, object parameter, CultureInfo culture)
        {
            bool b = value is bool && (bool)value;
            if (parameter as string == "invert") b = !b;
            return b ? Visibility.Visible : Visibility.Collapsed;
        }
        public object ConvertBack(object value, Type targetType, object parameter, CultureInfo culture) { throw new NotSupportedException(); }
    }

    /// <summary>Text vorhanden → sichtbar.</summary>
    public sealed class StringToVisibilityConverter : IValueConverter
    {
        public object Convert(object value, Type targetType, object parameter, CultureInfo culture)
        {
            return string.IsNullOrWhiteSpace(value as string) ? Visibility.Collapsed : Visibility.Visible;
        }
        public object ConvertBack(object value, Type targetType, object parameter, CultureInfo culture) { throw new NotSupportedException(); }
    }

    public sealed class InverseBoolConverter : IValueConverter
    {
        public object Convert(object value, Type targetType, object parameter, CultureInfo culture) { return !(value is bool && (bool)value); }
        public object ConvertBack(object value, Type targetType, object parameter, CultureInfo culture) { return !(value is bool && (bool)value); }
    }

    /// <summary>Risikostufe → Farbe (Sicher grün, Moderat türkis, Erweitert gelb, Gefährlich rot).</summary>
    public sealed class RiskBrushConverter : IValueConverter
    {
        public object Convert(object value, Type targetType, object parameter, CultureInfo culture)
        {
            string key = "SuccessBrush";
            if (value is TweakRisk)
            {
                switch ((TweakRisk)value)
                {
                    case TweakRisk.Moderate: key = "AccentBrush"; break;
                    case TweakRisk.Advanced: key = "WarningBrush"; break;
                    case TweakRisk.Dangerous: key = "DangerBrush"; break;
                }
            }
            return Application.Current.TryFindResource(key) as Brush ?? Brushes.Gray;
        }
        public object ConvertBack(object value, Type targetType, object parameter, CultureInfo culture) { throw new NotSupportedException(); }
    }

    public sealed class RiskDimBrushConverter : IValueConverter
    {
        public object Convert(object value, Type targetType, object parameter, CultureInfo culture)
        {
            string key = "SuccessDimBrush";
            if (value is TweakRisk)
            {
                switch ((TweakRisk)value)
                {
                    case TweakRisk.Moderate: key = "AccentDimBrush"; break;
                    case TweakRisk.Advanced: key = "WarningDimBrush"; break;
                    case TweakRisk.Dangerous: key = "DangerDimBrush"; break;
                }
            }
            return Application.Current.TryFindResource(key) as Brush ?? Brushes.Transparent;
        }
        public object ConvertBack(object value, Type targetType, object parameter, CultureInfo culture) { throw new NotSupportedException(); }
    }

    /// <summary>Auslastung in Prozent → Farbe (grün/gelb/rot) für Balken.</summary>
    public sealed class LoadBrushConverter : IValueConverter
    {
        public object Convert(object value, Type targetType, object parameter, CultureInfo culture)
        {
            double v = 0;
            try { v = System.Convert.ToDouble(value, CultureInfo.InvariantCulture); } catch (Exception) { }
            string key = v >= 90 ? "DangerBrush" : (v >= 75 ? "WarningBrush" : "AccentBrush");
            return Application.Current.TryFindResource(key) as Brush ?? Brushes.Cyan;
        }
        public object ConvertBack(object value, Type targetType, object parameter, CultureInfo culture) { throw new NotSupportedException(); }
    }
}
