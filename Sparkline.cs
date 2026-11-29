using System;
using System.Collections.Generic;
using System.Linq;
using System.Windows;
using System.Windows.Media;

namespace Shoy.Controls
{
    /// <summary>Live-Diagramm (Linie mit Verlaufsfläche). Zeichnet direkt per DrawingContext, ohne externe Bibliothek.</summary>
    public class Sparkline : FrameworkElement
    {
        public static readonly DependencyProperty ValuesProperty = DependencyProperty.Register(
            "Values", typeof(IReadOnlyList<double>), typeof(Sparkline), new FrameworkPropertyMetadata(null, FrameworkPropertyMetadataOptions.AffectsRender));
        public static readonly DependencyProperty MaxValueProperty = DependencyProperty.Register(
            "MaxValue", typeof(double), typeof(Sparkline), new FrameworkPropertyMetadata(100.0, FrameworkPropertyMetadataOptions.AffectsRender));
        public static readonly DependencyProperty LineBrushProperty = DependencyProperty.Register(
            "LineBrush", typeof(Brush), typeof(Sparkline), new FrameworkPropertyMetadata(Brushes.Cyan, FrameworkPropertyMetadataOptions.AffectsRender));
        public static readonly DependencyProperty ThicknessProperty = DependencyProperty.Register(
            "Thickness", typeof(double), typeof(Sparkline), new FrameworkPropertyMetadata(2.0, FrameworkPropertyMetadataOptions.AffectsRender));

        public IReadOnlyList<double> Values { get { return (IReadOnlyList<double>)GetValue(ValuesProperty); } set { SetValue(ValuesProperty, value); } }
        /// <summary>Obergrenze der Skala. 0 oder weniger = automatisch aus den Daten.</summary>
        public double MaxValue { get { return (double)GetValue(MaxValueProperty); } set { SetValue(MaxValueProperty, value); } }
        public Brush LineBrush { get { return (Brush)GetValue(LineBrushProperty); } set { SetValue(LineBrushProperty, value); } }
        public double Thickness { get { return (double)GetValue(ThicknessProperty); } set { SetValue(ThicknessProperty, value); } }

        protected override void OnRender(DrawingContext dc)
        {
            double w = ActualWidth, h = ActualHeight;
            if (w < 4 || h < 4) return;

            Pen grid = new Pen(new SolidColorBrush(Color.FromArgb(34, 255, 255, 255)), 1);
            grid.Freeze();
            for (int i = 1; i < 4; i++)
            {
                double y = Math.Round(h * i / 4.0) + 0.5;
                dc.DrawLine(grid, new Point(0, y), new Point(w, y));
            }

            IReadOnlyList<double> vals = Values;
            if (vals == null || vals.Count < 2) return;

            double max = MaxValue;
            if (max <= 0)
            {
                max = Math.Max(1.0, vals.Max() * 1.2);
            }

            int n = vals.Count;
            double step = w / (n - 1);
            Point[] pts = new Point[n];
            for (int i = 0; i < n; i++)
            {
                double v = Math.Max(0, Math.Min(max, vals[i]));
                pts[i] = new Point(i * step, h - 1 - (v / max) * (h - 3));
            }

            StreamGeometry fill = new StreamGeometry();
            using (StreamGeometryContext c = fill.Open())
            {
                c.BeginFigure(new Point(0, h), true, true);
                c.LineTo(pts[0], false, false);
                for (int i = 1; i < n; i++) c.LineTo(pts[i], false, false);
                c.LineTo(new Point(w, h), false, false);
            }
            fill.Freeze();

            Color col = Colors.Cyan;
            SolidColorBrush scb = LineBrush as SolidColorBrush;
            if (scb != null) col = scb.Color;
            LinearGradientBrush gb = new LinearGradientBrush(Color.FromArgb(90, col.R, col.G, col.B), Color.FromArgb(0, col.R, col.G, col.B), 90);
            gb.Freeze();
            dc.DrawGeometry(gb, null, fill);

            StreamGeometry line = new StreamGeometry();
            using (StreamGeometryContext c = line.Open())
            {
                c.BeginFigure(pts[0], false, false);
                for (int i = 1; i < n; i++) c.LineTo(pts[i], true, true);
            }
            line.Freeze();
            Pen pen = new Pen(LineBrush, Thickness) { LineJoin = PenLineJoin.Round, StartLineCap = PenLineCap.Round, EndLineCap = PenLineCap.Round };
            dc.DrawGeometry(null, pen, line);
        }
    }
}
