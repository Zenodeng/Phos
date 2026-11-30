using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using System;
using System.Linq;
using Windows.Foundation;
using Windows.UI;

namespace Phos.App.Controls;

public sealed class HistogramControl : Grid
{
    private readonly Canvas _canvas;
    private readonly Polygon _lumaPoly;
    private readonly Polygon _rPoly;
    private readonly Polygon _gPoly;
    private readonly Polygon _bPoly;

    private int[] _r = Array.Empty<int>();
    private int[] _g = Array.Empty<int>();
    private int[] _b = Array.Empty<int>();
    private int[] _l = Array.Empty<int>();

    public HistogramControl()
    {
        Height = 52;
        CornerRadius = new CornerRadius(6);
        BorderThickness = new Thickness(0.8);

        _canvas = new Canvas();
        _canvas.SizeChanged += (_, e) => _canvas.Clip = new RectangleGeometry { Rect = new Rect(0, 0, e.NewSize.Width, e.NewSize.Height) };
        _lumaPoly = MakePoly(Color.FromArgb(65, 200, 200, 200), Color.FromArgb(140, 220, 220, 220));
        _rPoly = MakePoly(Color.FromArgb(60, 235, 75, 75), Color.FromArgb(175, 240, 95, 95));
        _gPoly = MakePoly(Color.FromArgb(55, 75, 210, 95), Color.FromArgb(170, 95, 225, 115));
        _bPoly = MakePoly(Color.FromArgb(65, 75, 130, 245), Color.FromArgb(180, 95, 150, 250));

        _canvas.Children.Add(_lumaPoly);
        _canvas.Children.Add(_rPoly);
        _canvas.Children.Add(_gPoly);
        _canvas.Children.Add(_bPoly);
        Children.Add(_canvas);

        SizeChanged += (_, _) => Redraw();
        ActualThemeChanged += (_, _) => UpdateTheme();
        UpdateTheme();
    }

    private static Polygon MakePoly(Color fill, Color stroke) => new()
    {
        Fill = new SolidColorBrush(fill),
        Stroke = new SolidColorBrush(stroke),
        StrokeThickness = 1.0,
        StrokeLineJoin = PenLineJoin.Round
    };

    private void UpdateTheme()
    {
        bool dark = ActualTheme != ElementTheme.Light;
        Background = new SolidColorBrush(dark ? Color.FromArgb(255, 18, 18, 18) : Color.FromArgb(255, 238, 238, 238));
        BorderBrush = new SolidColorBrush(dark ? Color.FromArgb(255, 46, 46, 46) : Color.FromArgb(255, 214, 214, 214));
    }

    public void Update(int[] r, int[] g, int[] b, int[] l)
    {
        _r = r; _g = g; _b = b; _l = l;
        Redraw();
    }

    public void Clear()
    {
        _r = _g = _b = _l = Array.Empty<int>();
        _lumaPoly.Points.Clear();
        _rPoly.Points.Clear();
        _gPoly.Points.Clear();
        _bPoly.Points.Clear();
    }

    private void Redraw()
    {
        double w = _canvas.ActualWidth;
        double h = _canvas.ActualHeight;
        if (_r.Length < 256 || _g.Length < 256 || _b.Length < 256 || _l.Length < 256)
        {
            _lumaPoly.Points.Clear();
            _rPoly.Points.Clear();
            _gPoly.Points.Clear();
            _bPoly.Points.Clear();
            return;
        }
        if (w <= 4 || h <= 4) return; // Preserve histogram data while inspector is collapsed/hidden

        // Ignore extreme 0 and 255 spikes so chart remains readable
        int peak = 1;
        for (int i = 2; i < 254; i++)
        {
            peak = Math.Max(peak, _r[i]);
            peak = Math.Max(peak, _g[i]);
            peak = Math.Max(peak, _b[i]);
            peak = Math.Max(peak, _l[i]);
        }
        double invPeak = 1.0 / Math.Max(1, peak);

        FillPoly(_lumaPoly, _l, w, h, invPeak);
        FillPoly(_rPoly, _r, w, h, invPeak);
        FillPoly(_gPoly, _g, w, h, invPeak);
        FillPoly(_bPoly, _b, w, h, invPeak);
    }

    private static void FillPoly(Polygon poly, int[] bins, double w, double h, double invPeak)
    {
        var pts = new PointCollection();
        pts.Add(new Point(0, h));
        for (int i = 0; i < 256; i += 2)
        {
            double v = Math.Sqrt(Math.Clamp((bins[i] + bins[Math.Min(255, i + 1)]) * 0.5 * invPeak, 0.0, 1.0));
            double x = i / 255.0 * w;
            double y = h - v * (h - 4.0);
            pts.Add(new Point(x, y));
        }
        pts.Add(new Point(w, h));
        poly.Points = pts;
    }
}
