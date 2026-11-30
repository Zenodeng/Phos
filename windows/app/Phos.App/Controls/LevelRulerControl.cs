using Microsoft.UI;
using Microsoft.UI.Input;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Phos.App.Services;
using Phos.Core.Services;
using System;
using System.Globalization;
using Windows.Foundation;
using Windows.System;
using Windows.UI;
using Windows.UI.Core;

namespace Phos.App.Controls;

/// <summary>
/// Precision sliding level ruler (-45° to +45°) matching upstream LevelRulerControl:
/// horizontal drag with Alt fine 0.25x mode, 0° magnetic detent, double-click reset,
/// inline numeric entry, ±0.2° nudges, canvas straighten-line tool, auto-level, and auto-constrain toggle.
/// </summary>
public sealed class LevelRulerControl : StackPanel
{
    private readonly TextBlock _titleLabel = new() { FontSize = 11.5, FontWeight = FontWeights.Medium, VerticalAlignment = VerticalAlignment.Center };
    private readonly Button _readoutBtn = new()
    {
        Height = 22, MinHeight = 22, MinWidth = 52, Padding = new Thickness(6, 0, 6, 0),
        CornerRadius = new CornerRadius(5), FontFamily = new FontFamily("Consolas"), FontSize = 11
    };
    private readonly TextBox _readoutEdit = new()
    {
        Width = 58, Height = 24, MinHeight = 24, Padding = new Thickness(4, 1, 4, 1),
        FontFamily = new FontFamily("Consolas"), FontSize = 11, TextAlignment = TextAlignment.Center,
        Visibility = Visibility.Collapsed
    };
    private readonly Button _resetZeroBtn = new()
    {
        Content = "↺", FontSize = 11, Width = 22, MinWidth = 22, Height = 22, MinHeight = 22,
        Padding = new Thickness(0), CornerRadius = new CornerRadius(11), Visibility = Visibility.Collapsed
    };
    private readonly ToggleButton _lineToolBtn = new()
    {
        FontSize = 10.5, Height = 22, MinHeight = 22, Padding = new Thickness(7, 0, 7, 0), CornerRadius = new CornerRadius(11)
    };
    private readonly Button _autoLevelBtn = new()
    {
        FontSize = 10.5, Height = 22, MinHeight = 22, Padding = new Thickness(7, 0, 7, 0), CornerRadius = new CornerRadius(11)
    };
    private readonly Button _nudgeMinusBtn = new()
    {
        Content = "−", FontSize = 11, Width = 22, MinWidth = 22, Height = 30, MinHeight = 30,
        Padding = new Thickness(0), CornerRadius = new CornerRadius(6)
    };
    private readonly Button _nudgePlusBtn = new()
    {
        Content = "+", FontSize = 11, Width = 22, MinWidth = 22, Height = 30, MinHeight = 30,
        Padding = new Thickness(0), CornerRadius = new CornerRadius(6)
    };
    private readonly Border _trackBorder;
    private readonly Canvas _trackCanvas = new() { Height = 32, Background = new SolidColorBrush(Colors.Transparent) };
    private readonly CheckBox _constrainChk = new() { FontSize = 10.5, Margin = new Thickness(0, 2, 0, 0) };

    private readonly bool _compact;
    private double _angle;
    private bool _suppress;
    private bool _dragging;
    private double _dragStartX;
    private double _dragStartAngle;
    private const double PtsPerDeg = 7.5;

    public event Action<double, bool>? AngleChanged; // (angleDeg, commit)
    public event Action<bool>? DragStateChanged;
    public event Action<bool>? StraightenLineToolToggled;
    public event Action? AutoStraightenRequested;
    public event Action<bool>? ConstrainRotateToggled;

    public LevelRulerControl(bool compact = false)
    {
        _compact = compact;
        Spacing = compact ? 3 : 5;
        if (compact)
        {
            _titleLabel.Foreground = new SolidColorBrush(Color.FromArgb(225, 255, 255, 255));
            _trackCanvas.Height = 28;
            _nudgeMinusBtn.Height = _nudgeMinusBtn.MinHeight = 26;
            _nudgePlusBtn.Height = _nudgePlusBtn.MinHeight = 26;
        }

        var topRow = new Grid { ColumnSpacing = 4 };
        topRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        topRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        topRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        topRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        topRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        topRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var readoutSlot = new Grid { Children = { _readoutBtn, _readoutEdit } };
        Grid.SetColumn(_titleLabel, 0);
        Grid.SetColumn(readoutSlot, 1);
        Grid.SetColumn(_resetZeroBtn, 2);
        Grid.SetColumn(_lineToolBtn, 4);
        Grid.SetColumn(_autoLevelBtn, 5);
        topRow.Children.Add(_titleLabel);
        topRow.Children.Add(readoutSlot);
        topRow.Children.Add(_resetZeroBtn);
        topRow.Children.Add(_lineToolBtn);
        topRow.Children.Add(_autoLevelBtn);
        Children.Add(topRow);

        _trackBorder = new Border
        {
            Height = compact ? 30 : 34,
            CornerRadius = new CornerRadius(8),
            Background = new SolidColorBrush(Color.FromArgb(70, 0, 0, 0)),
            BorderBrush = new SolidColorBrush(Color.FromArgb(40, 255, 255, 255)),
            BorderThickness = new Thickness(0.7),
            Child = _trackCanvas
        };

        var trackRow = new Grid { ColumnSpacing = 4 };
        trackRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        trackRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        trackRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(_nudgeMinusBtn, 0);
        Grid.SetColumn(_trackBorder, 1);
        Grid.SetColumn(_nudgePlusBtn, 2);
        trackRow.Children.Add(_nudgeMinusBtn);
        trackRow.Children.Add(_trackBorder);
        trackRow.Children.Add(_nudgePlusBtn);
        Children.Add(trackRow);
        if (!compact)
            Children.Add(_constrainChk);

        _readoutBtn.Click += (_, _) =>
        {
            _readoutEdit.Text = _angle.ToString("0.0", CultureInfo.InvariantCulture);
            _readoutBtn.Visibility = Visibility.Collapsed;
            _readoutEdit.Visibility = Visibility.Visible;
            _readoutEdit.Focus(FocusState.Programmatic);
            _readoutEdit.SelectAll();
        };
        _readoutEdit.KeyDown += (_, e) =>
        {
            if (e.Key == VirtualKey.Enter) { CommitInlineEdit(); e.Handled = true; }
            else if (e.Key == VirtualKey.Escape) { CancelInlineEdit(); e.Handled = true; }
        };
        _readoutEdit.LostFocus += (_, _) => { if (_readoutEdit.Visibility == Visibility.Visible) CommitInlineEdit(); };

        _resetZeroBtn.Click += (_, _) => { SetAngle(0); AngleChanged?.Invoke(0, true); };
        _lineToolBtn.Click += (_, _) => { if (!_suppress) StraightenLineToolToggled?.Invoke(_lineToolBtn.IsChecked == true); };
        _autoLevelBtn.Click += (_, _) => AutoStraightenRequested?.Invoke();
        _nudgeMinusBtn.Click += (_, _) => Nudge(-0.2);
        _nudgePlusBtn.Click += (_, _) => Nudge(0.2);
        _constrainChk.Click += (_, _) => { if (!_suppress) ConstrainRotateToggled?.Invoke(_constrainChk.IsChecked == true); };

        _trackCanvas.SizeChanged += (_, e) =>
        {
            _trackCanvas.Clip = new RectangleGeometry { Rect = new Rect(0, 0, e.NewSize.Width, e.NewSize.Height) };
            RedrawTicks();
        };
        _trackCanvas.DoubleTapped += (_, _) =>
        {
            SetAngle(0);
            AngleChanged?.Invoke(0, true);
        };
        _trackCanvas.PointerPressed += OnTrackPointerPressed;
        _trackCanvas.PointerMoved += OnTrackPointerMoved;
        _trackCanvas.PointerReleased += OnTrackPointerReleased;
        _trackCanvas.PointerCaptureLost += (_, _) => FinishDrag(commit: true);

        RefreshText();
        SetAngle(0);
    }

    public void BindState(double angle, bool lineToolActive, bool constrainRotate)
    {
        _suppress = true;
        try
        {
            _lineToolBtn.IsChecked = lineToolActive;
            _lineToolBtn.Content = LocalizationService.Tr(lineToolActive ? "画线中" : "拉线");
            _constrainChk.IsChecked = constrainRotate;
            SetAngle(angle);
        }
        finally { _suppress = false; }
    }

    public void SetAngle(double angle)
    {
        _angle = Math.Clamp(angle, -45.0, 45.0);
        double rounded = Math.Round(_angle * 10.0) / 10.0;
        _readoutBtn.Content = Math.Abs(rounded) < 0.05
            ? "0.0°"
            : (rounded > 0 ? $"+{rounded:0.0}°" : $"{rounded:0.0}°");
        _readoutBtn.Foreground = Math.Abs(rounded) >= 0.05
            ? new SolidColorBrush(ThemeService.BrandGold)
            : new SolidColorBrush(Color.FromArgb(200, 210, 210, 210));
        _resetZeroBtn.Visibility = Math.Abs(rounded) >= 0.05 ? Visibility.Visible : Visibility.Collapsed;
        _nudgeMinusBtn.IsEnabled = _angle > -44.9;
        _nudgePlusBtn.IsEnabled = _angle < 44.9;
        RedrawTicks();
    }

    public void RefreshText()
    {
        _titleLabel.Text = LocalizationService.Tr("水平校正");
        _lineToolBtn.Content = LocalizationService.Tr(_lineToolBtn.IsChecked == true ? "画线中" : "拉线");
        _autoLevelBtn.Content = LocalizationService.Tr("自动");
        _constrainChk.Content = LocalizationService.Tr("旋转时自动裁边防黑角");
        ToolTipService.SetToolTip(_readoutBtn, LocalizationService.Tr("点击输入角度（-45° 至 +45°），双击刻度尺归零"));
        ToolTipService.SetToolTip(_resetZeroBtn, LocalizationService.Tr("水平角度归零"));
        ToolTipService.SetToolTip(_lineToolBtn, LocalizationService.Tr("在画布沿地平线或竖直边缘拖一条线，松手即自动校平"));
        ToolTipService.SetToolTip(_autoLevelBtn, LocalizationService.Tr("智能检测地平线与建筑直线，自动水平并防黑角裁切"));
        ToolTipService.SetToolTip(_nudgeMinusBtn, LocalizationService.Tr("逆时针微调 0.2°"));
        ToolTipService.SetToolTip(_nudgePlusBtn, LocalizationService.Tr("顺时针微调 0.2°"));
        ToolTipService.SetToolTip(_constrainChk, LocalizationService.Tr("开启后调整角度时自动贴合无黑角内接画面；回到 0° 时自动恢复全幅"));
    }

    private void Nudge(double delta)
    {
        double next = Math.Clamp(Math.Round((_angle + delta) * 10.0) / 10.0, -45.0, 45.0);
        SetAngle(next);
        AngleChanged?.Invoke(next, true);
    }

    private void CommitInlineEdit()
    {
        string raw = _readoutEdit.Text.Replace("°", "").Trim();
        CancelInlineEdit();
        if (double.TryParse(raw, NumberStyles.Float, CultureInfo.InvariantCulture, out double v) && double.IsFinite(v))
        {
            v = Math.Clamp(v, -45.0, 45.0);
            SetAngle(v);
            AngleChanged?.Invoke(v, true);
        }
    }

    private void CancelInlineEdit()
    {
        _readoutEdit.Visibility = Visibility.Collapsed;
        _readoutBtn.Visibility = Visibility.Visible;
    }

    private void OnTrackPointerPressed(object sender, PointerRoutedEventArgs e)
    {
        var pt = e.GetCurrentPoint(_trackCanvas);
        if (!pt.Properties.IsLeftButtonPressed) return;
        _dragging = true;
        _dragStartX = pt.Position.X;
        _dragStartAngle = _angle;
        _trackCanvas.CapturePointer(e.Pointer);
        DragStateChanged?.Invoke(true);
        e.Handled = true;
    }

    private void OnTrackPointerMoved(object sender, PointerRoutedEventArgs e)
    {
        if (!_dragging) return;
        var pt = e.GetCurrentPoint(_trackCanvas);
        bool fine = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Menu).HasFlag(CoreVirtualKeyStates.Down);
        double scale = fine ? 0.25 : 1.0;
        double delta = -((pt.Position.X - _dragStartX) / PtsPerDeg) * scale;
        double next = Math.Clamp(_dragStartAngle + delta, -45.0, 45.0);
        if (!fine && Math.Abs(next) < 0.28) next = 0.0;
        SetAngle(next);
        AngleChanged?.Invoke(next, false);
        e.Handled = true;
    }

    private void OnTrackPointerReleased(object sender, PointerRoutedEventArgs e)
    {
        _trackCanvas.ReleasePointerCapture(e.Pointer);
        FinishDrag(commit: true);
        e.Handled = true;
    }

    private void FinishDrag(bool commit)
    {
        if (!_dragging) return;
        _dragging = false;
        DragStateChanged?.Invoke(false);
        if (commit) AngleChanged?.Invoke(_angle, true);
    }

    private void RedrawTicks()
    {
        _trackCanvas.Children.Clear();
        double w = _trackCanvas.ActualWidth;
        double h = _trackCanvas.ActualHeight;
        if (w < 20 || h < 12) return;

        double midX = w * 0.5;
        double baseY = h - 2;
        var accent = ThemeService.BrandGold;

        for (int step = -90; step <= 90; step++)
        {
            double deg = step * 0.5;
            double x = midX + (deg - _angle) * PtsPerDeg;
            if (x < -12 || x > w + 12) continue;

            bool isMajor10 = step % 20 == 0;
            bool isMajor5 = step % 10 == 0;
            bool isWhole = step % 2 == 0;
            double edgeDist = Math.Min(x, w - x);
            double edgeAlpha = Math.Clamp(edgeDist / 18.0, 0.0, 1.0);
            if (edgeAlpha <= 0.02) continue;

            double tickH = isMajor5 ? 12 : (isWhole ? 7.5 : 4.2);
            double strokeW = step == 0 ? 1.6 : (isMajor5 ? 1.2 : 0.8);
            Color baseCol = step == 0
                ? accent
                : (isMajor5 ? Color.FromArgb(215, 255, 255, 255)
                    : (isWhole ? Color.FromArgb(120, 255, 255, 255) : Color.FromArgb(55, 255, 255, 255)));
            var col = Color.FromArgb((byte)(baseCol.A * edgeAlpha), baseCol.R, baseCol.G, baseCol.B);

            _trackCanvas.Children.Add(new Line
            {
                X1 = x, Y1 = baseY, X2 = x, Y2 = baseY - tickH,
                Stroke = new SolidColorBrush(col), StrokeThickness = strokeW, IsHitTestVisible = false
            });

            if (isMajor10)
            {
                var lbl = new TextBlock
                {
                    Text = step == 0 ? "0" : (step / 2).ToString(CultureInfo.InvariantCulture),
                    FontFamily = new FontFamily("Consolas"),
                    FontSize = 8.5,
                    FontWeight = step == 0 ? FontWeights.Bold : FontWeights.Normal,
                    Foreground = new SolidColorBrush(step == 0
                        ? Color.FromArgb((byte)(255 * edgeAlpha), accent.R, accent.G, accent.B)
                        : Color.FromArgb((byte)(170 * edgeAlpha), 255, 255, 255)),
                    IsHitTestVisible = false
                };
                Canvas.SetLeft(lbl, x - (step == 0 ? 3 : 7));
                Canvas.SetTop(lbl, 1);
                _trackCanvas.Children.Add(lbl);
            }
        }

        // Fixed center pointer + top triangle
        var tri = new Polygon
        {
            Fill = new SolidColorBrush(accent),
            Points = new PointCollection { new Point(midX - 3.5, 1), new Point(midX + 3.5, 1), new Point(midX, 5.5) },
            IsHitTestVisible = false
        };
        _trackCanvas.Children.Add(tri);
        _trackCanvas.Children.Add(new Line
        {
            X1 = midX, Y1 = 5.5, X2 = midX, Y2 = h - 1,
            Stroke = new SolidColorBrush(accent), StrokeThickness = 1.8, IsHitTestVisible = false
        });
    }
}
