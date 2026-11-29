using System;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Animation;

namespace Shoy.Controls
{
    /// <summary>Ringanzeige 0–100 % mit weicher Animation.</summary>
    public class RingGauge : FrameworkElement
    {
        public static readonly DependencyProperty ValueProperty = DependencyProperty.Register(
            "Value", typeof(double), typeof(RingGauge), new PropertyMetadata(0.0, OnValueChanged));
        private static readonly DependencyProperty DisplayValueProperty = DependencyProperty.Register(
            "DisplayValue", typeof(double), typeof(RingGauge), new FrameworkPropertyMetadata(0.0, FrameworkPropertyMetadataOptions.AffectsRender));
        public static readonly DependencyProperty BrushProperty = DependencyProperty.Register(
            "Brush", typeof(Brush), typeof(RingGauge), new FrameworkPropertyMetadata(Brushes.Cyan, FrameworkPropertyMetadataOptions.AffectsRender));
        public static readonly DependencyProperty TrackBrushProperty = DependencyProperty.Register(
            "TrackBrush", typeof(Brush), typeof(RingGauge), new FrameworkPropertyMetadata(new SolidColorBrush(Color.FromRgb(0x2A, 0x32, 0x40)), FrameworkPropertyMetadataOptions.AffectsRender));
        public static readonly DependencyProperty ThicknessProperty = DependencyProperty.Register(
            "Thickness", typeof(double), typeof(RingGauge), new FrameworkPropertyMetadata(9.0, FrameworkPropertyMetadataOptions.AffectsRender));

        public double Value { get { return (double)GetValue(ValueProperty); } set { SetValue(ValueProperty, value); } }
        public Brush Brush { get { return (Brush)GetValue(BrushProperty); } set { SetValue(BrushProperty, value); } }
        public Brush TrackBrush { get { return (Brush)GetValue(TrackBrushProperty); } set { SetValue(TrackBrushProperty, value); } }
        public double Thickness { get { return (double)GetValue(ThicknessProperty); } set { SetValue(ThicknessProperty, value); } }

        private static void OnValueChanged(DependencyObject d, DependencyPropertyChangedEventArgs e)
        {
            RingGauge g = (RingGauge)d;
            double target = Math.Max(0, Math.Min(100, (double)e.NewValue));
            DoubleAnimation anim = new DoubleAnimation(target, TimeSpan.FromMilliseconds(450)) { EasingFunction = new CubicEase { EasingMode = EasingMode.EaseOut } };
            g.BeginAnimation(DisplayValueProperty, anim);
        }

        protected override void OnRender(DrawingContext dc)
        {
            double size = Math.Min(ActualWidth, ActualHeight);
            if (size < 10) return;
            double t = Thickness;
            double r = (size - t) / 2.0;
            Point c = new Point(ActualWidth / 2.0, ActualHeight / 2.0);

            Pen track = new Pen(TrackBrush, t);
            dc.DrawEllipse(null, track, c, r, r);

            double v = (double)GetValue(DisplayValueProperty);
            if (v < 0.3) return;
            Pen pen = new Pen(Brush, t) { StartLineCap = PenLineCap.Round, EndLineCap = PenLineCap.Round };
            if (v >= 99.7)
            {
                dc.DrawEllipse(null, pen, c, r, r);
                return;
            }
            double angle = v / 100.0 * 360.0;
            double rad = (angle - 90) * Math.PI / 180.0;
            Point start = new Point(c.X, c.Y - r);
            Point end = new Point(c.X + r * Math.Cos(rad), c.Y + r * Math.Sin(rad));
            StreamGeometry g = new StreamGeometry();
            using (StreamGeometryContext ctx = g.Open())
            {
                ctx.BeginFigure(start, false, false);
                ctx.ArcTo(end, new Size(r, r), 0, angle > 180, SweepDirection.Clockwise, true, false);
            }
            g.Freeze();
            dc.DrawGeometry(null, pen, g);
        }
    }
}
