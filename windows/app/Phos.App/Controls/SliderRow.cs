using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Phos.App.Services;
using Phos.Core.Services;
using System;
using System.Globalization;
using Windows.System;
using Windows.UI;
using Windows.UI.Text;

namespace Phos.App.Controls;

public sealed class SliderRow : Grid
{
    private readonly TextBlock _labelBlock;
    private readonly Ellipse _modifiedDot;
    private readonly TextBlock _unitBlock;
    private readonly TextBox _readoutBox;
    private readonly Slider _slider;
    private readonly Rectangle _defaultTick;
    private readonly Grid _sliderHost;
    private readonly TextBlock _errorBlock;
    private readonly MenuFlyoutItem _resetMenuItem;

    private readonly string _zhLabel;
    private readonly string _zhUnit;
    private readonly double _min;
    private readonly double _max;
    private readonly double _defaultValue;
    private readonly double _response;
    private readonly int _decimals;
    private readonly double _step;

    private double _value;
    private double _dragStartValue;
    private bool _suppressSlider;
    private bool _editingText;
    private bool _sliderActive;
    private bool? _lastModVisual;
    private string _lastFormatted = string.Empty;
    private string _initialDraft = string.Empty;
    private readonly SolidColorBrush _goldBrush = new(ThemeService.BrandGold);
    private readonly SolidColorBrush _darkNormalFg = new(Color.FromArgb(255, 200, 200, 200));
    private readonly SolidColorBrush _lightNormalFg = new(Color.FromArgb(255, 62, 62, 62));

    public event Action<double>? ValueLiveChanged;
    public event Action<double>? ValueCommitted;

    public string ParameterId { get; }
    public bool IsDragging => _sliderActive;

    public bool IsEnabled
    {
        get => _slider.IsEnabled;
        set
        {
            _slider.IsEnabled = value;
            _readoutBox.IsEnabled = value;
            Opacity = value ? 1.0 : 0.45;
        }
    }

    public SliderRow(string id, string zhLabel, double min, double max, double defaultValue,
        string zhUnit = "", int decimals = 0, double step = 1.0, double response = 1.0)
    {
        ParameterId = id;
        _zhLabel = zhLabel;
        _zhUnit = zhUnit;
        _min = min;
        _max = max;
        _defaultValue = defaultValue;
        _response = response;
        _decimals = decimals;
        _step = step;
        _value = defaultValue;

        RowDefinitions.Add(new RowDefinition { Height = new GridLength(24) });
        RowDefinitions.Add(new RowDefinition { Height = new GridLength(20) });
        RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        Margin = new Thickness(0, 1, 0, 2);

        // Header row
        var header = new Grid { VerticalAlignment = VerticalAlignment.Center };
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var labelPanel = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
        _labelBlock = new TextBlock
        {
            FontSize = 12,
            VerticalAlignment = VerticalAlignment.Center,
            TextTrimming = TextTrimming.CharacterEllipsis
        };
        _modifiedDot = new Ellipse
        {
            Width = 4,
            Height = 4,
            Fill = new SolidColorBrush(ThemeService.BrandGold),
            VerticalAlignment = VerticalAlignment.Center,
            Visibility = Visibility.Collapsed
        };
        labelPanel.Children.Add(_labelBlock);
        labelPanel.Children.Add(_modifiedDot);
        Grid.SetColumn(labelPanel, 0);
        header.Children.Add(labelPanel);

        _unitBlock = new TextBlock
        {
            FontSize = 10,
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(4, 0, 4, 0),
            Opacity = 0.65,
            Visibility = string.IsNullOrEmpty(zhUnit) ? Visibility.Collapsed : Visibility.Visible
        };
        Grid.SetColumn(_unitBlock, 2);
        header.Children.Add(_unitBlock);

        _readoutBox = new TextBox
        {
            Width = 62,
            Height = 22,
            MinHeight = 22,
            MinWidth = 62,
            FontFamily = new FontFamily("Consolas"),
            FontSize = 11,
            TextAlignment = TextAlignment.Right,
            Padding = new Thickness(5, 2, 5, 2),
            CornerRadius = new CornerRadius(5),
            BorderThickness = new Thickness(0.8),
            VerticalContentAlignment = VerticalAlignment.Center
        };
        _readoutBox.GotFocus += OnBoxGotFocus;
        _readoutBox.LostFocus += OnBoxLostFocus;
        _readoutBox.KeyDown += OnBoxKeyDown;
        Grid.SetColumn(_readoutBox, 3);
        header.Children.Add(_readoutBox);

        header.DoubleTapped += (_, _) => ResetToDefault();

        Grid.SetRow(header, 0);
        Children.Add(header);

        // Slider track + default tick
        _sliderHost = new Grid { Height = 20 };
        _defaultTick = new Rectangle
        {
            Width = 1.5,
            Height = 5,
            Opacity = 0.55,
            HorizontalAlignment = HorizontalAlignment.Left,
            VerticalAlignment = VerticalAlignment.Center,
            IsHitTestVisible = false
        };
        _slider = new Slider
        {
            Minimum = 0.0,
            Maximum = 1.0,
            StepFrequency = 0.0005,
            SmallChange = 0.005,
            LargeChange = 0.05,
            IsThumbToolTipEnabled = false,
            Margin = new Thickness(0, -4, 0, -4)
        };
        _slider.ValueChanged += OnSliderValueChanged;
        _slider.AddHandler(PointerPressedEvent, new PointerEventHandler((_, _) => BeginDrag()), true);
        _slider.AddHandler(PointerReleasedEvent, new PointerEventHandler((_, _) => EndDrag()), true);
        _slider.AddHandler(PointerCaptureLostEvent, new PointerEventHandler((_, _) => EndDrag()), true);
        _slider.DoubleTapped += (_, _) => ResetToDefault();

        _sliderHost.Children.Add(_defaultTick);
        _sliderHost.Children.Add(_slider);
        _sliderHost.SizeChanged += (_, _) => PositionDefaultTick();

        Grid.SetRow(_sliderHost, 1);
        Children.Add(_sliderHost);

        _errorBlock = new TextBlock
        {
            FontSize = 10,
            Foreground = new SolidColorBrush(Color.FromArgb(255, 224, 82, 82)),
            HorizontalAlignment = HorizontalAlignment.Right,
            Visibility = Visibility.Collapsed
        };
        Grid.SetRow(_errorBlock, 2);
        Children.Add(_errorBlock);

        // Context Menu Reset
        var flyout = new MenuFlyout();
        _resetMenuItem = new MenuFlyoutItem();
        _resetMenuItem.Click += (_, _) => ResetToDefault();
        flyout.Items.Add(_resetMenuItem);
        ContextFlyout = flyout;

        ActualThemeChanged += (_, _) => RefreshThemeColors();

        RefreshText();
        RefreshThemeColors();
        SetValue(_value);
    }

    public double Value => _value;

    public void SetValue(double val)
    {
        if (_sliderActive) return;
        double clamped = Math.Clamp(val, _min, _max);
        _value = clamped;
        double pos = ParameterInputPolicy.ToSliderPosition(_value, _min, _max, _response);
        if (Math.Abs(_slider.Value - pos) > 1e-6)
        {
            _suppressSlider = true;
            _slider.Value = pos;
            _suppressSlider = false;
        }
        if (!_editingText)
        {
            string formatted = FormatValue(_value);
            if (formatted != _lastFormatted)
            {
                _lastFormatted = formatted;
                _readoutBox.Text = formatted;
            }
            if (_errorBlock.Visibility != Visibility.Collapsed)
                _errorBlock.Visibility = Visibility.Collapsed;
        }
        UpdateModifiedVisual();
    }

    public void RefreshText()
    {
        _labelBlock.Text = LocalizationService.Tr(_zhLabel);
        _unitBlock.Text = string.IsNullOrEmpty(_zhUnit) ? "" : LocalizationService.Tr(_zhUnit);
        _errorBlock.Text = LocalizationService.Tr("请输入有效数字");
        _resetMenuItem.Text = LocalizationService.Tr("复位" + _zhLabel);
        ToolTipService.SetToolTip(this, LocalizationService.Tr(_zhLabel));
    }

    private void RefreshThemeColors()
    {
        bool dark = ActualTheme != ElementTheme.Light;
        _defaultTick.Fill = new SolidColorBrush(dark ? Colors.White : Colors.Black);
        _readoutBox.Background = new SolidColorBrush(dark
            ? Color.FromArgb(255, 42, 42, 42)
            : Color.FromArgb(255, 248, 248, 248));
        _readoutBox.BorderBrush = new SolidColorBrush(dark
            ? Color.FromArgb(36, 255, 255, 255)
            : Color.FromArgb(30, 0, 0, 0));
        _slider.Foreground = _goldBrush;
        _lastModVisual = null;
        UpdateModifiedVisual();
    }

    private string FormatValue(double v) =>
        v.ToString("F" + _decimals, CultureInfo.InvariantCulture);

    private void UpdateModifiedVisual()
    {
        bool mod = Math.Abs(_value - _defaultValue) > 1e-6;
        if (_lastModVisual == mod) return;
        _lastModVisual = mod;
        _modifiedDot.Visibility = mod ? Visibility.Visible : Visibility.Collapsed;
        _resetMenuItem.IsEnabled = mod;
        bool dark = ActualTheme != ElementTheme.Light;
        _readoutBox.Foreground = mod ? _goldBrush : (dark ? _darkNormalFg : _lightNormalFg);
    }

    private void PositionDefaultTick()
    {
        if (_sliderHost.ActualWidth <= 12) return;
        double u = ParameterInputPolicy.ToSliderPosition(_defaultValue, _min, _max, _response);
        double x = 6.0 + u * (_sliderHost.ActualWidth - 12.0);
        _defaultTick.Margin = new Thickness(Math.Max(0, x - 0.75), 0, 0, 0);
    }

    private void BeginDrag()
    {
        if (_sliderActive) return;
        _sliderActive = true;
        _dragStartValue = _value;
    }

    private void EndDrag()
    {
        if (!_sliderActive) return;
        _sliderActive = false;
        if (Math.Abs(_value - _dragStartValue) > 1e-6)
        {
            double committed = _value;
            if (DispatcherQueue is { } dq)
                dq.TryEnqueue(() => ValueCommitted?.Invoke(committed));
            else
                ValueCommitted?.Invoke(committed);
        }
    }

    private void OnSliderValueChanged(object sender, Microsoft.UI.Xaml.Controls.Primitives.RangeBaseValueChangedEventArgs e)
    {
        if (_suppressSlider) return;
        double raw = ParameterInputPolicy.FromSliderPosition(e.NewValue, _min, _max, _response);
        double snapped = _step > 0 ? Math.Clamp(Math.Round(raw / _step) * _step, _min, _max) : raw;
        if (Math.Abs(snapped - _value) <= 1e-7) return;
        _value = snapped;
        if (!_editingText)
        {
            string formatted = FormatValue(_value);
            if (formatted != _lastFormatted)
            {
                _lastFormatted = formatted;
                _readoutBox.Text = formatted;
            }
        }
        UpdateModifiedVisual();
        ValueLiveChanged?.Invoke(_value);
        if (!_sliderActive)
        {
            double committed = _value;
            if (DispatcherQueue is { } dq)
                dq.TryEnqueue(() => ValueCommitted?.Invoke(committed));
            else
                ValueCommitted?.Invoke(committed);
        }
    }

    private void OnBoxGotFocus(object sender, RoutedEventArgs e)
    {
        _editingText = true;
        _initialDraft = _value.ToString(CultureInfo.InvariantCulture);
        _readoutBox.Text = _initialDraft;
        _readoutBox.SelectAll();
        _readoutBox.BorderBrush = new SolidColorBrush(ThemeService.BrandGold);
        _errorBlock.Visibility = Visibility.Collapsed;
    }

    private void OnBoxLostFocus(object sender, RoutedEventArgs e)
    {
        if (!_editingText) return;
        CommitBoxText(leaving: true);
    }

    private void OnBoxKeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key == VirtualKey.Enter)
        {
            CommitBoxText(leaving: false);
            e.Handled = true;
        }
        else if (e.Key == VirtualKey.Escape)
        {
            _editingText = false;
            _readoutBox.Text = FormatValue(_value);
            RefreshThemeColors();
            _errorBlock.Visibility = Visibility.Collapsed;
            e.Handled = true;
        }
    }

    private void CommitBoxText(bool leaving)
    {
        _editingText = false;
        RefreshThemeColors();
        var txt = _readoutBox.Text ?? string.Empty;
        if (txt == _initialDraft)
        {
            _readoutBox.Text = FormatValue(_value);
            _errorBlock.Visibility = Visibility.Collapsed;
            return;
        }
        var parsed = ParameterInputPolicy.Parse(txt, _min, _max);
        if (!parsed.HasValue)
        {
            if (leaving)
            {
                _readoutBox.Text = FormatValue(_value);
                _errorBlock.Visibility = Visibility.Collapsed;
            }
            else
            {
                _editingText = true;
                _readoutBox.BorderBrush = new SolidColorBrush(Color.FromArgb(255, 224, 82, 82));
                _errorBlock.Visibility = Visibility.Visible;
            }
            return;
        }
        _errorBlock.Visibility = Visibility.Collapsed;
        SetValue(parsed.Value);
        ValueLiveChanged?.Invoke(_value);
        ValueCommitted?.Invoke(_value);
    }

    public void ResetToDefault()
    {
        if (Math.Abs(_value - _defaultValue) <= 1e-7) return;
        SetValue(_defaultValue);
        ValueLiveChanged?.Invoke(_value);
        ValueCommitted?.Invoke(_value);
    }
}
