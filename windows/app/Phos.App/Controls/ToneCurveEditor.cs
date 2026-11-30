using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Phos.App.Services;
using Phos.Core.Models;
using Phos.Core.Services;
using System;
using System.Collections.Generic;
using System.Linq;
using Windows.Foundation;
using Windows.UI;

namespace Phos.App.Controls;

public sealed class ToneCurveEditor : StackPanel
{
    private static readonly string[] ChannelNames = { "色调", "亮度", "R", "G", "B" };
    private static readonly Color[] ChannelColors =
    {
        ThemeService.BrandGold,
        Color.FromArgb(255, 230, 230, 230),
        Color.FromArgb(255, 242, 82, 82),
        Color.FromArgb(255, 89, 217, 102),
        Color.FromArgb(255, 102, 140, 255)
    };

    private readonly List<ToggleButton> _channelTabs = new();
    private readonly Border _plotBorder;
    private readonly Canvas _plotCanvas;
    private readonly Polyline _curveLine;
    private readonly TextBlock _ioLabel;
    private readonly Button _expandBtn;
    private readonly TextBlock _hintLabel;
    private readonly TextBlock _channelHint;
    private readonly Button _resetBtn;
    private readonly SliderRow _refineSatRow;
    private Flyout? _expandedFlyout;
    private Canvas? _popCanvas;
    private TextBlock? _popHeader;

    private int _channelIndex;
    private List<double[]> _points = new() { new[] { 0.0, 0.0 }, new[] { 1.0, 1.0 } };
    private int? _dragIndex;
    private int? _popDragIndex;
    private DateTime _lastClickTime = DateTime.MinValue;
    private int _lastClickIdx = -1;

    public event Action<int, ToneCurve>? CurveLiveChanged;
    public event Action<int, ToneCurve>? CurveCommitted;
    public event Action<double>? RefineSatLiveChanged;
    public event Action<double>? RefineSatCommitted;

    public ToneCurveEditor()
    {
        Spacing = 6;

        var tabsGrid = new Grid { ColumnSpacing = 3 };
        for (int i = 0; i < 5; i++)
        {
            tabsGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            int idx = i;
            var tb = new ToggleButton
            {
                HorizontalAlignment = HorizontalAlignment.Stretch,
                FontSize = 11,
                Padding = new Thickness(2, 3, 2, 3),
                IsChecked = i == 0
            };
            tb.Click += (_, _) => SelectChannel(idx);
            Grid.SetColumn(tb, i);
            tabsGrid.Children.Add(tb);
            _channelTabs.Add(tb);
        }
        Children.Add(tabsGrid);

        _plotCanvas = new Canvas { Height = 196 };
        _plotCanvas.SizeChanged += (_, e) => _plotCanvas.Clip = new RectangleGeometry { Rect = new Rect(0, 0, e.NewSize.Width, e.NewSize.Height) };
        _plotBorder = new Border
        {
            CornerRadius = new CornerRadius(6),
            BorderThickness = new Thickness(0.8),
            Child = _plotCanvas
        };

        _curveLine = new Polyline { StrokeThickness = 2.0 };
        _plotCanvas.PointerPressed += OnCanvasPressed;
        _plotCanvas.PointerMoved += OnCanvasMoved;
        _plotCanvas.PointerReleased += OnCanvasReleased;
        _plotCanvas.PointerCaptureLost += (_, _) => EndDrag();
        _plotCanvas.SizeChanged += (_, _) => Redraw();

        Children.Add(_plotBorder);

        var ioRow = new Grid { Padding = new Thickness(0, 2, 0, 2) };
        ioRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        ioRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        _ioLabel = new TextBlock { FontSize = 10, Opacity = 0.65, VerticalAlignment = VerticalAlignment.Center };
        _expandBtn = new Button { FontSize = 11, Padding = new Thickness(8, 2, 8, 2), CornerRadius = new CornerRadius(5) };
        _expandBtn.Click += (_, _) => OpenExpandedFlyout();
        Grid.SetColumn(_expandBtn, 1);
        ioRow.Children.Add(_ioLabel);
        ioRow.Children.Add(_expandBtn);
        Children.Add(ioRow);

        _refineSatRow = new SliderRow("refineSat", "饱和度补偿", 0, 100, 0);
        _refineSatRow.ValueLiveChanged += v => RefineSatLiveChanged?.Invoke(v);
        _refineSatRow.ValueCommitted += v => RefineSatCommitted?.Invoke(v);
        Children.Add(_refineSatRow);

        var footer = new Grid();
        footer.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        footer.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

        _resetBtn = new Button { FontSize = 11, Padding = new Thickness(8, 3, 8, 3) };
        _resetBtn.Click += (_, _) =>
        {
            var identity = new ToneCurve();
            _points = identity.Points.Select(p => (double[])p.Clone()).ToList();
            Redraw();
            CurveLiveChanged?.Invoke(_channelIndex, identity);
            CurveCommitted?.Invoke(_channelIndex, identity);
        };
        Grid.SetColumn(_resetBtn, 0);
        footer.Children.Add(_resetBtn);

        _hintLabel = new TextBlock
        {
            FontSize = 10,
            Opacity = 0.65,
            VerticalAlignment = VerticalAlignment.Center,
            HorizontalAlignment = HorizontalAlignment.Right,
            TextTrimming = TextTrimming.CharacterEllipsis
        };
        Grid.SetColumn(_hintLabel, 1);
        footer.Children.Add(_hintLabel);
        Children.Add(footer);

        _channelHint = new TextBlock { FontSize = 10, Opacity = 0.65, TextWrapping = TextWrapping.Wrap };
        Children.Add(_channelHint);

        ActualThemeChanged += (_, _) => Redraw();
        Loaded += (_, _) => { LocalizationService.Shared.LanguageChanged -= RefreshText; LocalizationService.Shared.LanguageChanged += RefreshText; };
        Unloaded += (_, _) => LocalizationService.Shared.LanguageChanged -= RefreshText;

        RefreshText();
        Redraw();
    }

    public int ActiveChannel => _channelIndex;

    public void BindParams(EditParams p)
    {
        var curve = _channelIndex switch
        {
            1 => p.LumaCurve,
            2 => p.CurveR,
            3 => p.CurveG,
            4 => p.CurveB,
            _ => p.Curve
        };
        _points = curve.Points.Select(pt => new[] { pt[0], pt[1] }).ToList();
        _refineSatRow.SetValue(p.RefineSat);
        Redraw();
    }

    public void RefreshText()
    {
        for (int i = 0; i < 5; i++)
        {
            _channelTabs[i].Content = LocalizationService.Shared.IsEnglish
                ? (i == 0 ? "RGB" : i == 1 ? "Luma" : ChannelNames[i])
                : ChannelNames[i];
        }
        _ioLabel.Text = LocalizationService.Tr("输入 → 输出");
        _expandBtn.Content = LocalizationService.Tr("展开曲线…");
        _resetBtn.Content = LocalizationService.Tr("复位");
        _hintLabel.Text = LocalizationService.Tr("单击加点 · 双击删除");
        string[] hints =
        {
            "RGB 合成曲线，三通道共用一条",
            "只动明暗，色调与饱和度基本不动（调曝光感最顺）",
            "红通道，往下压加青、往上提加红",
            "绿通道，往下压加洋红、往上提加绿",
            "蓝通道，往下压加黄、往上提加蓝"
        };
        _channelHint.Text = LocalizationService.Tr(hints[_channelIndex]);
        _refineSatRow.RefreshText();
    }

    private void SelectChannel(int idx)
    {
        _channelIndex = idx;
        for (int i = 0; i < 5; i++)
            _channelTabs[i].IsChecked = i == idx;
        RefreshText();
        ChannelChanged?.Invoke(idx);
    }

    public event Action<int>? ChannelChanged;

    private const double Inset = 10.0;

    private void OnCanvasPressed(object sender, PointerRoutedEventArgs e)
    {
        double w = _plotCanvas.ActualWidth - Inset * 2;
        double h = _plotCanvas.ActualHeight - Inset * 2;
        if (w <= 10 || h <= 10) return;

        var pos = e.GetCurrentPoint(_plotCanvas).Position;
        double nx = Math.Clamp((pos.X - Inset) / w, 0.0, 1.0);
        double ny = Math.Clamp(1.0 - (pos.Y - Inset) / h, 0.0, 1.0);

        int? hit = NearestPoint(nx, ny, w, h);
        if (hit.HasValue)
        {
            var now = DateTime.UtcNow;
            bool isDbl = _lastClickIdx == hit.Value && (now - _lastClickTime).TotalMilliseconds < 350;
            _lastClickIdx = hit.Value;
            _lastClickTime = now;

            if (isDbl && hit.Value > 0 && hit.Value < _points.Count - 1)
            {
                _points.RemoveAt(hit.Value);
                _dragIndex = null;
                Redraw();
                var curve = new ToneCurve(_points);
                CurveLiveChanged?.Invoke(_channelIndex, curve);
                CurveCommitted?.Invoke(_channelIndex, curve);
                return;
            }
            _dragIndex = hit.Value;
        }
        else
        {
            // Add control point in interior
            if (nx <= 0.01 || nx >= 0.99) return;
            _points.Add(new[] { nx, ny });
            _points.Sort((a, b) => a[0].CompareTo(b[0]));
            _dragIndex = _points.FindIndex(pt => Math.Abs(pt[0] - nx) < 1e-6);
            Redraw();
            CurveLiveChanged?.Invoke(_channelIndex, new ToneCurve(_points));
        }

        _plotCanvas.CapturePointer(e.Pointer);
    }

    private void OnCanvasMoved(object sender, PointerRoutedEventArgs e)
    {
        if (!_dragIndex.HasValue) return;
        double w = _plotCanvas.ActualWidth - Inset * 2;
        double h = _plotCanvas.ActualHeight - Inset * 2;
        if (w <= 10 || h <= 10) return;

        var pos = e.GetCurrentPoint(_plotCanvas).Position;
        double nx = Math.Clamp((pos.X - Inset) / w, 0.0, 1.0);
        double ny = Math.Clamp(1.0 - (pos.Y - Inset) / h, 0.0, 1.0);

        int idx = _dragIndex.Value;
        if (idx == 0) nx = 0.0;
        else if (idx == _points.Count - 1) nx = 1.0;
        else
        {
            double lo = _points[idx - 1][0] + 0.005;
            double hi = _points[idx + 1][0] - 0.005;
            nx = lo <= hi ? Math.Clamp(nx, lo, hi) : (_points[idx - 1][0] + _points[idx + 1][0]) * 0.5;
        }

        _points[idx] = new[] { nx, ny };
        Redraw();
        CurveLiveChanged?.Invoke(_channelIndex, new ToneCurve(_points));
    }

    private void OnCanvasReleased(object sender, PointerRoutedEventArgs e)
    {
        _plotCanvas.ReleasePointerCapture(e.Pointer);
        EndDrag();
    }

    private void EndDrag()
    {
        if (!_dragIndex.HasValue) return;
        _dragIndex = null;
        CurveCommitted?.Invoke(_channelIndex, new ToneCurve(_points));
    }

    private int? NearestPoint(double nx, double ny, double w, double h)
    {
        double tolPx = 14.0;
        int? best = null;
        double bestD = tolPx;
        for (int i = 0; i < _points.Count; i++)
        {
            double dx = (_points[i][0] - nx) * w;
            double dy = (_points[i][1] - ny) * h;
            double d = double.Hypot(dx, dy);
            if (d < bestD) { bestD = d; best = i; }
        }
        return best;
    }

    private void Redraw()
    {
        bool dark = ActualTheme != ElementTheme.Light;
        _plotBorder.Background = new SolidColorBrush(dark ? Color.FromArgb(255, 22, 22, 22) : Color.FromArgb(255, 244, 244, 244));
        _plotBorder.BorderBrush = new SolidColorBrush(dark ? Color.FromArgb(255, 48, 48, 48) : Color.FromArgb(255, 210, 210, 210));
        RedrawCanvas(_plotCanvas, _curveLine, dark);
        if (_popCanvas != null)
            RedrawCanvas(_popCanvas, new Polyline { StrokeThickness = 2.2 }, dark);
    }

    private void RedrawCanvas(Canvas canvas, Polyline line, bool dark)
    {
        canvas.Children.Clear();
        double cw = canvas.ActualWidth > 20 ? canvas.ActualWidth : (double.IsFinite(canvas.Width) ? canvas.Width : 0);
        double ch = canvas.ActualHeight > 20 ? canvas.ActualHeight : (double.IsFinite(canvas.Height) ? canvas.Height : 0);
        if (cw <= Inset * 2 || ch <= Inset * 2) return;

        double pw = cw - Inset * 2;
        double ph = ch - Inset * 2;

        // 4x4 grid + identity diagonal
        var gridBrush = new SolidColorBrush(dark ? Color.FromArgb(38, 255, 255, 255) : Color.FromArgb(38, 0, 0, 0));
        for (int i = 0; i <= 4; i++)
        {
            double x = Inset + pw * i / 4.0;
            double y = Inset + ph * i / 4.0;
            canvas.Children.Add(new Line { X1 = x, Y1 = Inset, X2 = x, Y2 = Inset + ph, Stroke = gridBrush, StrokeThickness = 1 });
            canvas.Children.Add(new Line { X1 = Inset, Y1 = y, X2 = Inset + pw, Y2 = y, Stroke = gridBrush, StrokeThickness = 1 });
        }
        canvas.Children.Add(new Line
        {
            X1 = Inset, Y1 = Inset + ph, X2 = Inset + pw, Y2 = Inset,
            Stroke = gridBrush, StrokeDashArray = new DoubleCollection { 4, 4 }, StrokeThickness = 1
        });

        var curve = new ToneCurve(_points);
        var color = _channelIndex == 1 && !dark ? Color.FromArgb(255, 30, 30, 30) : ChannelColors[_channelIndex];
        line.Stroke = new SolidColorBrush(color);
        var pts = new PointCollection();
        for (int i = 0; i <= 64; i++)
        {
            double x = i / 64.0;
            double y = curve.Evaluate(x);
            pts.Add(new Point(Inset + x * pw, Inset + (1.0 - y) * ph));
        }
        line.Points = pts;
        canvas.Children.Add(line);

        foreach (var pt in _points)
        {
            var dot = new Ellipse
            {
                Width = 9, Height = 9,
                Fill = new SolidColorBrush(Colors.White),
                Stroke = new SolidColorBrush(color),
                StrokeThickness = 2
            };
            Canvas.SetLeft(dot, Inset + pt[0] * pw - 4.5);
            Canvas.SetTop(dot, Inset + (1.0 - pt[1]) * ph - 4.5);
            canvas.Children.Add(dot);
        }
    }

    private void OpenExpandedFlyout()
    {
        bool dark = ActualTheme != ElementTheme.Light;
        var popCanvas = new Canvas { Width = 320, Height = 320, Background = new SolidColorBrush(Colors.Transparent) };
        popCanvas.Clip = new RectangleGeometry { Rect = new Rect(0, 0, 320, 320) };
        _popCanvas = popCanvas;

        var headerTxt = new TextBlock
        {
            Text = $"{LocalizationService.Tr("曲线")} · {LocalizationService.Tr(ChannelNames[_channelIndex])}",
            FontSize = 13,
            FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
            VerticalAlignment = VerticalAlignment.Center
        };
        _popHeader = headerTxt;

        var doneBtn = new Button
        {
            Content = LocalizationService.Tr("完成"),
            FontSize = 11.5,
            Padding = new Thickness(10, 4, 10, 4),
            CornerRadius = new CornerRadius(6)
        };
        doneBtn.Click += (_, _) => _expandedFlyout?.Hide();

        var header = new Grid();
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.Children.Add(headerTxt);
        Grid.SetColumn(doneBtn, 1);
        header.Children.Add(doneBtn);

        popCanvas.PointerPressed += (_, e) =>
        {
            double w = 320 - Inset * 2, h = 320 - Inset * 2;
            var pos = e.GetCurrentPoint(popCanvas).Position;
            double nx = Math.Clamp((pos.X - Inset) / w, 0.0, 1.0);
            double ny = Math.Clamp(1.0 - (pos.Y - Inset) / h, 0.0, 1.0);
            int? hit = NearestPoint(nx, ny, w, h);
            if (hit.HasValue)
            {
                var now = DateTime.UtcNow;
                bool dbl = _lastClickIdx == hit.Value && (now - _lastClickTime).TotalMilliseconds < 350;
                _lastClickIdx = hit.Value; _lastClickTime = now;
                if (dbl && hit.Value > 0 && hit.Value < _points.Count - 1)
                {
                    _points.RemoveAt(hit.Value);
                    _popDragIndex = null;
                    Redraw();
                    var c = new ToneCurve(_points);
                    CurveLiveChanged?.Invoke(_channelIndex, c);
                    CurveCommitted?.Invoke(_channelIndex, c);
                    return;
                }
                _popDragIndex = hit.Value;
            }
            else if (nx > 0.01 && nx < 0.99)
            {
                _points.Add(new[] { nx, ny });
                _points.Sort((a, b) => a[0].CompareTo(b[0]));
                _popDragIndex = _points.FindIndex(pt => Math.Abs(pt[0] - nx) < 1e-6);
                Redraw();
                CurveLiveChanged?.Invoke(_channelIndex, new ToneCurve(_points));
            }
            popCanvas.CapturePointer(e.Pointer);
        };
        popCanvas.PointerMoved += (_, e) =>
        {
            if (!_popDragIndex.HasValue) return;
            double w = 320 - Inset * 2, h = 320 - Inset * 2;
            var pos = e.GetCurrentPoint(popCanvas).Position;
            double nx = Math.Clamp((pos.X - Inset) / w, 0.0, 1.0);
            double ny = Math.Clamp(1.0 - (pos.Y - Inset) / h, 0.0, 1.0);
            int idx = _popDragIndex.Value;
            if (idx == 0) nx = 0.0;
            else if (idx == _points.Count - 1) nx = 1.0;
            else
            {
                double lo = _points[idx - 1][0] + 0.005;
                double hi = _points[idx + 1][0] - 0.005;
                nx = lo <= hi ? Math.Clamp(nx, lo, hi) : (_points[idx - 1][0] + _points[idx + 1][0]) * 0.5;
            }
            _points[idx] = new[] { nx, ny };
            Redraw();
            CurveLiveChanged?.Invoke(_channelIndex, new ToneCurve(_points));
        };
        popCanvas.PointerReleased += (_, e) =>
        {
            popCanvas.ReleasePointerCapture(e.Pointer);
            if (_popDragIndex.HasValue)
            {
                _popDragIndex = null;
                CurveCommitted?.Invoke(_channelIndex, new ToneCurve(_points));
            }
        };
        popCanvas.PointerCaptureLost += (_, _) =>
        {
            if (_popDragIndex.HasValue)
            {
                _popDragIndex = null;
                CurveCommitted?.Invoke(_channelIndex, new ToneCurve(_points));
            }
        };

        var popBorder = new Border
        {
            CornerRadius = new CornerRadius(8),
            BorderThickness = new Thickness(0.8),
            Background = new SolidColorBrush(dark ? Color.FromArgb(255, 22, 22, 22) : Color.FromArgb(255, 244, 244, 244)),
            BorderBrush = new SolidColorBrush(dark ? Color.FromArgb(255, 52, 52, 52) : Color.FromArgb(255, 210, 210, 210)),
            Child = popCanvas
        };

        var content = new StackPanel
        {
            Spacing = 10,
            Padding = new Thickness(4),
            Children = { header, popBorder }
        };
        var flyout = new Flyout { Content = content };
        flyout.Closed += (_, _) => { _popCanvas = null; _popDragIndex = null; };
        _expandedFlyout = flyout;
        Redraw();
        flyout.ShowAt(_expandBtn);
    }
}
