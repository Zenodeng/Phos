using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Microsoft.UI.Xaml.Shapes;
using Phos.Core.Models;
using Phos.Core.Services;
using System;
using System.IO;
using System.Runtime.InteropServices.WindowsRuntime;
using Windows.UI;

namespace Phos.App.Controls;

public sealed class ColorWheelControl : StackPanel
{
    private static readonly string[] BandNames = { "阴影", "中间调", "高光" };

    private readonly Ellipse[] _dots = new Ellipse[3];
    private readonly TextBlock _bandLabel;
    private readonly Image _wheelImg;
    private readonly Ellipse _selectorDot;
    private readonly Grid _wheelHost;
    private readonly Button _expandBtn;
    private readonly Button _resetBtn;
    private Flyout? _expandedFlyout;
    private Ellipse? _popDot;
    private bool _popDragging;
    private readonly SliderRow _hueSlider;
    private readonly SliderRow _satSlider;
    private readonly SliderRow _lumSlider;
    private readonly SliderRow _blendSlider;
    private readonly SliderRow _balanceSlider;

    private int _band = 1;
    private ColorGrade _current = new();
    private bool _dragging;

    public event Action<int, ColorGrade>? GradeLiveChanged;
    public event Action<int, ColorGrade>? GradeCommitted;
    public event Action<double>? BlendLiveChanged;
    public event Action<double>? BlendCommitted;
    public event Action<double>? BalanceLiveChanged;
    public event Action<double>? BalanceCommitted;

    public ColorWheelControl()
    {
        Spacing = 6;

        // 3 circular band selectors + reset button
        var topBar = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10 };
        for (int i = 0; i < 3; i++)
        {
            int idx = i;
            var el = new Ellipse
            {
                Width = 22, Height = 22,
                Fill = new SolidColorBrush(Color.FromArgb(255, 115, 115, 115)),
                StrokeThickness = i == 1 ? 2 : 1
            };
            el.Tapped += (_, _) => SelectBand(idx);
            _dots[i] = el;
            topBar.Children.Add(el);
        }

        _resetBtn = new Button { FontSize = 11, Padding = new Thickness(8, 3, 8, 3), Margin = new Thickness(16, 0, 0, 0) };
        _resetBtn.Click += (_, _) => ResetCurrentBand();
        topBar.Children.Add(_resetBtn);
        Children.Add(topBar);

        _bandLabel = new TextBlock { FontSize = 11, HorizontalAlignment = HorizontalAlignment.Center };
        Children.Add(_bandLabel);

        _wheelHost = new Grid { Width = 172, Height = 172, HorizontalAlignment = HorizontalAlignment.Center };
        _wheelImg = new Image { Width = 172, Height = 172, Source = BuildWheelBitmap(172) };
        _wheelHost.Children.Add(_wheelImg);

        var centerRing = new Ellipse
        {
            Width = 8, Height = 8,
            Stroke = new SolidColorBrush(Color.FromArgb(140, 255, 255, 255)),
            StrokeThickness = 1,
            IsHitTestVisible = false
        };
        _wheelHost.Children.Add(centerRing);

        _selectorDot = new Ellipse
        {
            Width = 12, Height = 12,
            Fill = new SolidColorBrush(Colors.White),
            Stroke = new SolidColorBrush(Color.FromArgb(190, 0, 0, 0)),
            StrokeThickness = 1.4,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
            IsHitTestVisible = false
        };
        _wheelHost.Children.Add(_selectorDot);

        _wheelHost.PointerPressed += OnWheelPressed;
        _wheelHost.PointerMoved += OnWheelMoved;
        _wheelHost.PointerReleased += OnWheelReleased;
        _wheelHost.PointerCaptureLost += (_, _) => EndWheelDrag();
        _wheelHost.DoubleTapped += (_, _) => ResetCurrentBand();
        Children.Add(_wheelHost);

        _expandBtn = new Button
        {
            FontSize = 11,
            Padding = new Thickness(10, 3, 10, 3),
            CornerRadius = new CornerRadius(5),
            HorizontalAlignment = HorizontalAlignment.Center
        };
        _expandBtn.Click += (_, _) => OpenExpandedFlyout();
        Children.Add(_expandBtn);

        _hueSlider = new SliderRow("gradeHue", "色相", 0, 360, 0, "°");
        _satSlider = new SliderRow("gradeSat", "饱和度", 0, 100, 0);
        _lumSlider = new SliderRow("gradeLum", "明亮", -100, 100, 0);
        _blendSlider = new SliderRow("gradeBlend", "混合", 0, 100, 50);
        _balanceSlider = new SliderRow("gradeBalance", "平衡", -100, 100, 0);

        _hueSlider.ValueLiveChanged += v => { _current.Hue = v; PositionDot(); GradeLiveChanged?.Invoke(_band, _current); };
        _hueSlider.ValueCommitted += v => { _current.Hue = v; PositionDot(); GradeCommitted?.Invoke(_band, _current); };
        _satSlider.ValueLiveChanged += v => { _current.Sat = v; PositionDot(); GradeLiveChanged?.Invoke(_band, _current); };
        _satSlider.ValueCommitted += v => { _current.Sat = v; PositionDot(); GradeCommitted?.Invoke(_band, _current); };
        _lumSlider.ValueLiveChanged += v => { _current.Lum = v; GradeLiveChanged?.Invoke(_band, _current); };
        _lumSlider.ValueCommitted += v => { _current.Lum = v; GradeCommitted?.Invoke(_band, _current); };
        _blendSlider.ValueLiveChanged += v => BlendLiveChanged?.Invoke(v);
        _blendSlider.ValueCommitted += v => BlendCommitted?.Invoke(v);
        _balanceSlider.ValueLiveChanged += v => BalanceLiveChanged?.Invoke(v);
        _balanceSlider.ValueCommitted += v => BalanceCommitted?.Invoke(v);

        Children.Add(_hueSlider);
        Children.Add(_satSlider);
        Children.Add(_lumSlider);
        Children.Add(_blendSlider);
        Children.Add(_balanceSlider);

        Loaded += (_, _) => { LocalizationService.Shared.LanguageChanged -= RefreshText; LocalizationService.Shared.LanguageChanged += RefreshText; };
        Unloaded += (_, _) => LocalizationService.Shared.LanguageChanged -= RefreshText;
        ActualThemeChanged += (_, _) => UpdateBandDots();
        RefreshText();
        UpdateBandDots();
    }

    public int SelectedBand => _band;
    public event Action<int>? BandChanged;

    public void BindParams(EditParams p)
    {
        _current = (_band switch { 0 => p.GradeShadow, 2 => p.GradeHigh, _ => p.GradeMid }).Clone();
        _hueSlider.SetValue(_current.Hue);
        _satSlider.SetValue(_current.Sat);
        _lumSlider.SetValue(_current.Lum);
        _blendSlider.SetValue(p.GradeBlend);
        _balanceSlider.SetValue(p.GradeBalance);
        PositionDot();
        UpdateBandDots(p);
    }

    public void RefreshText()
    {
        _bandLabel.Text = LocalizationService.Tr(BandNames[_band]);
        _expandBtn.Content = LocalizationService.Tr("展开色轮…");
        _resetBtn.Content = LocalizationService.Tr("复位");
        _hueSlider.RefreshText();
        _satSlider.RefreshText();
        _lumSlider.RefreshText();
        _blendSlider.RefreshText();
        _balanceSlider.RefreshText();
    }

    private void SelectBand(int idx)
    {
        _band = idx;
        RefreshText();
        UpdateBandDots();
        BandChanged?.Invoke(idx);
    }

    private void ResetCurrentBand()
    {
        _current = new ColorGrade();
        _hueSlider.SetValue(0);
        _satSlider.SetValue(0);
        _lumSlider.SetValue(0);
        PositionDot();
        GradeLiveChanged?.Invoke(_band, _current);
        GradeCommitted?.Invoke(_band, _current);
    }

    private void OnWheelPressed(object sender, PointerRoutedEventArgs e)
    {
        _dragging = true;
        _wheelHost.CapturePointer(e.Pointer);
        UpdateFromPointer(e.GetCurrentPoint(_wheelHost).Position, commit: false);
    }

    private void OnWheelMoved(object sender, PointerRoutedEventArgs e)
    {
        if (!_dragging) return;
        UpdateFromPointer(e.GetCurrentPoint(_wheelHost).Position, commit: false);
    }

    private void OnWheelReleased(object sender, PointerRoutedEventArgs e)
    {
        _wheelHost.ReleasePointerCapture(e.Pointer);
        if (!_dragging) return;
        _dragging = false;
        UpdateFromPointer(e.GetCurrentPoint(_wheelHost).Position, commit: true);
    }

    private void EndWheelDrag()
    {
        if (!_dragging) return;
        _dragging = false;
        GradeCommitted?.Invoke(_band, _current);
    }

    private void UpdateFromPointer(Windows.Foundation.Point pt, bool commit)
    {
        double r = _wheelHost.Width * 0.5;
        double dx = pt.X - r;
        double dy = pt.Y - r;
        double sat = Math.Min(double.Hypot(dx, dy) / r, 1.0) * 100.0;
        double hue = Math.Atan2(dx, -dy) * 180.0 / Math.PI; // 0 up, clockwise
        if (hue < 0) hue += 360.0;

        _current.Hue = hue;
        _current.Sat = sat;
        _hueSlider.SetValue(hue);
        _satSlider.SetValue(sat);
        PositionDot();

        GradeLiveChanged?.Invoke(_band, _current);
        if (commit) GradeCommitted?.Invoke(_band, _current);
    }

    private void PositionDot()
    {
        double r = _wheelHost.Width * 0.5;
        double rad = (_current.Sat / 100.0) * r * 0.96;
        double a = _current.Hue * Math.PI / 180.0;
        _selectorDot.RenderTransform = new TranslateTransform
        {
            X = rad * Math.Sin(a),
            Y = -rad * Math.Cos(a)
        };
        if (_popDot != null)
        {
            double pr = 140.0;
            double prad = (_current.Sat / 100.0) * pr * 0.96;
            _popDot.RenderTransform = new TranslateTransform
            {
                X = prad * Math.Sin(a),
                Y = -prad * Math.Cos(a)
            };
        }
    }

    private void OpenExpandedFlyout()
    {
        var popHost = new Grid { Width = 280, Height = 280, HorizontalAlignment = HorizontalAlignment.Center };
        popHost.Children.Add(new Image { Width = 280, Height = 280, Source = BuildWheelBitmap(280) });
        popHost.Children.Add(new Ellipse
        {
            Width = 9, Height = 9,
            Stroke = new SolidColorBrush(Color.FromArgb(140, 255, 255, 255)),
            StrokeThickness = 1,
            IsHitTestVisible = false
        });
        var popDot = new Ellipse
        {
            Width = 14, Height = 14,
            Fill = new SolidColorBrush(Colors.White),
            Stroke = new SolidColorBrush(Color.FromArgb(190, 0, 0, 0)),
            StrokeThickness = 1.5,
            IsHitTestVisible = false
        };
        popHost.Children.Add(popDot);
        _popDot = popDot;
        PositionDot();

        void UpdatePop(Windows.Foundation.Point pt, bool commit)
        {
            double r = 140.0;
            double dx = pt.X - r, dy = pt.Y - r;
            double sat = Math.Min(double.Hypot(dx, dy) / r, 1.0) * 100.0;
            double hue = Math.Atan2(dx, -dy) * 180.0 / Math.PI;
            if (hue < 0) hue += 360.0;
            _current.Hue = hue; _current.Sat = sat;
            _hueSlider.SetValue(hue); _satSlider.SetValue(sat);
            PositionDot();
            GradeLiveChanged?.Invoke(_band, _current);
            if (commit) GradeCommitted?.Invoke(_band, _current);
        }

        popHost.PointerPressed += (_, e) => { _popDragging = true; popHost.CapturePointer(e.Pointer); UpdatePop(e.GetCurrentPoint(popHost).Position, false); };
        popHost.PointerMoved += (_, e) => { if (_popDragging) UpdatePop(e.GetCurrentPoint(popHost).Position, false); };
        popHost.PointerReleased += (_, e) =>
        {
            popHost.ReleasePointerCapture(e.Pointer);
            if (_popDragging) { _popDragging = false; UpdatePop(e.GetCurrentPoint(popHost).Position, true); }
        };
        popHost.PointerCaptureLost += (_, _) =>
        {
            if (_popDragging) { _popDragging = false; GradeCommitted?.Invoke(_band, _current); }
        };
        popHost.DoubleTapped += (_, _) => ResetCurrentBand();

        var doneBtn = new Button { Content = LocalizationService.Tr("完成"), FontSize = 11.5, Padding = new Thickness(10, 4, 10, 4), CornerRadius = new CornerRadius(6) };
        doneBtn.Click += (_, _) => _expandedFlyout?.Hide();

        var header = new Grid();
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.Children.Add(new TextBlock
        {
            Text = $"{LocalizationService.Tr("颜色分级")} · {LocalizationService.Tr(BandNames[_band])}",
            FontSize = 13,
            FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
            VerticalAlignment = VerticalAlignment.Center
        });
        Grid.SetColumn(doneBtn, 1);
        header.Children.Add(doneBtn);

        var flyout = new Flyout
        {
            Content = new StackPanel
            {
                Spacing = 10,
                Padding = new Thickness(4),
                Children = { header, popHost }
            }
        };
        flyout.Closed += (_, _) => { _popDot = null; _popDragging = false; };
        _expandedFlyout = flyout;
        flyout.ShowAt(_expandBtn);
    }

    private void UpdateBandDots(EditParams? p = null)
    {
        bool dark = ActualTheme != ElementTheme.Light;
        for (int i = 0; i < 3; i++)
        {
            _dots[i].Stroke = new SolidColorBrush(i == _band
                ? Services.ThemeService.BrandGold
                : (dark ? Color.FromArgb(120, 200, 200, 200) : Color.FromArgb(120, 80, 80, 80)));
            _dots[i].StrokeThickness = i == _band ? 2.2 : 1.0;

            if (p != null)
            {
                var g = i == 0 ? p.GradeShadow : i == 2 ? p.GradeHigh : p.GradeMid;
                if (g.Sat <= 0.1)
                    _dots[i].Fill = new SolidColorBrush(Color.FromArgb(255, 115, 115, 115));
                else
                {
                    var rgb = HsvToRgb(g.Hue, Math.Max(g.Sat / 100.0, 0.2), 0.95);
                    _dots[i].Fill = new SolidColorBrush(Color.FromArgb(255, rgb.r, rgb.g, rgb.b));
                }
            }
        }
    }

    private static WriteableBitmap BuildWheelBitmap(int size)
    {
        var wb = new WriteableBitmap(size, size);
        var buf = new byte[size * size * 4];
        double r = size * 0.5;
        for (int y = 0; y < size; y++)
        {
            for (int x = 0; x < size; x++)
            {
                double dx = x + 0.5 - r;
                double dy = y + 0.5 - r;
                double dist = double.Hypot(dx, dy) / r;
                int off = (y * size + x) * 4;
                if (dist > 1.0)
                {
                    buf[off + 3] = 0;
                    continue;
                }
                double hue = Math.Atan2(dx, -dy) * 180.0 / Math.PI;
                if (hue < 0) hue += 360.0;
                var (rr, gg, bb) = HsvToRgb(hue, Math.Clamp(dist, 0.0, 1.0), 1.0);
                double edgeAlpha = dist > 0.985 ? Math.Clamp((1.0 - dist) / 0.015, 0.0, 1.0) : 1.0;
                buf[off + 0] = bb;
                buf[off + 1] = gg;
                buf[off + 2] = rr;
                buf[off + 3] = (byte)(edgeAlpha * 255);
            }
        }
        using var s = wb.PixelBuffer.AsStream();
        s.Write(buf, 0, buf.Length);
        return wb;
    }

    private static (byte r, byte g, byte b) HsvToRgb(double hDeg, double s, double v)
    {
        double h = ((hDeg % 360.0) + 360.0) % 360.0 / 60.0;
        double c = v * s;
        double x = c * (1.0 - Math.Abs((h % 2.0) - 1.0));
        double m = v - c;
        double r1 = 0, g1 = 0, b1 = 0;
        if (h < 1) { r1 = c; g1 = x; }
        else if (h < 2) { r1 = x; g1 = c; }
        else if (h < 3) { g1 = c; b1 = x; }
        else if (h < 4) { g1 = x; b1 = c; }
        else if (h < 5) { r1 = x; b1 = c; }
        else { r1 = c; b1 = x; }
        return ((byte)Math.Clamp((r1 + m) * 255, 0, 255),
                (byte)Math.Clamp((g1 + m) * 255, 0, 255),
                (byte)Math.Clamp((b1 + m) * 255, 0, 255));
    }
}
