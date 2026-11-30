using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Phos.App.Services;
using Phos.Core.Models;
using Phos.Core.Services;
using System;
using System.Collections.Generic;
using System.Linq;
using Windows.UI;

namespace Phos.App.Controls;

public sealed class StudioInspectorPanel : Grid
{
    public HistogramControl Histogram { get; } = new();

    private readonly TextBlock _histHeaderLeft;
    private readonly Button _aiEditBtn;
    private readonly Button _resetAllBtn;
    private readonly Button _presetsBtn;
    private readonly Button _infoBtn;

    private readonly Dictionary<InspectorCategory, Button> _catButtons = new();
    private readonly StackPanel _groupsHost = new() { Spacing = 0 };
    private readonly Dictionary<string, (StackPanel Host, StackPanel Body, Ellipse Dot, Button ResetBtn, TextBlock Arrow, TextBlock Title)> _groups = new();
    private readonly Dictionary<string, SliderRow> _sliders = new();

    // Group-specific interactive controls
    private readonly TextBlock _aiBtnLabel = new() { FontSize = 11 };
    private readonly TextBlock _presetsBtnLabel = new() { FontSize = 11 };
    private readonly TextBlock _autoBtnLabel = new() { FontSize = 11.5, FontWeight = Microsoft.UI.Text.FontWeights.Medium };
    private readonly ToggleButton _wbPickerBtn = new()
    {
        Content = new FontIcon { FontFamily = new FontFamily("Segoe Fluent Icons"), Glyph = "\uEF3C", FontSize = 12 },
        Padding = new Thickness(6, 3, 6, 3),
        CornerRadius = new CornerRadius(6)
    };
    private readonly Button _autoToneBtn = new() { HorizontalAlignment = HorizontalAlignment.Stretch, Height = 28, CornerRadius = new CornerRadius(6) };
    private readonly Button _undoAutoBtn = new()
    {
        Content = new FontIcon { FontFamily = new FontFamily("Segoe Fluent Icons"), Glyph = "\uE7A7", FontSize = 11 },
        Padding = new Thickness(7, 4, 7, 4),
        CornerRadius = new CornerRadius(6),
        Visibility = Visibility.Collapsed
    };
    private readonly ComboBox _sceneCombo = new() { FontSize = 11, Visibility = Visibility.Collapsed };
    private readonly TextBlock _sceneConfidenceText = new() { FontFamily = new FontFamily("Consolas"), FontSize = 10, Opacity = 0.7, VerticalAlignment = VerticalAlignment.Center, Visibility = Visibility.Collapsed };
    private readonly StackPanel _sceneRow = new() { Orientation = Orientation.Horizontal, Spacing = 6, Visibility = Visibility.Collapsed };
    private readonly SliderRow _autoStrengthRow = new("autoStrength", "自动强度", 0, 100, 100, "%");
    private readonly ToggleSwitch _hdrToggle = new() { FontSize = 11 };

    private readonly ToneCurveEditor _curveEditor = new();
    private readonly ColorWheelControl _colorWheel = new();

    private readonly List<ToggleButton> _hslTabs = new();
    private int _hslBand;
    private readonly SliderRow _hslHue = new("hslHue", "色相", -60, 60, 0, "°");
    private readonly SliderRow _hslSat = new("hslSat", "饱和", -100, 100, 0);
    private readonly SliderRow _hslLum = new("hslLum", "明亮", -100, 100, 0);
    private readonly Button _hslClearBtn = new() { FontSize = 11 };
    private readonly PointColorPane _pointColorPane = new();

    private readonly ToggleSwitch _monoToggle = new() { FontSize = 11 };
    private readonly StackPanel _monoSlidersHost = new();

    private readonly List<ToggleButton> _calibTabs = new();
    private int _calibBand;
    private readonly SliderRow _calibHue = new("calibHue", "色相", -60, 60, 0, "°");
    private readonly SliderRow _calibSat = new("calibSat", "饱和", -100, 100, 0);
    private readonly Button _calibResetBtn = new() { FontSize = 11 };

    // v4.8.0 Camera DCP Profile & LibRaw Highlight Recovery (Windows native, no fake Apple RAW)
    private readonly TextBlock _dcpHeaderText = new() { FontSize = 11, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold };
    private readonly ComboBox _dcpCombo = new() { HorizontalAlignment = HorizontalAlignment.Stretch, FontSize = 11 };
    private readonly Button _dcpImportBtn = new() { FontSize = 10.5, Padding = new Thickness(7, 3, 7, 3), CornerRadius = new CornerRadius(5) };
    private SliderRow? _dcpAmountRow;
    private readonly StackPanel _rawDecodeHost = new() { Spacing = 3, Margin = new Thickness(0, 4, 0, 2) };
    private readonly TextBlock _rawHighlightLabel = new() { FontSize = 10.5, Opacity = 0.8 };
    private readonly ComboBox _rawHighlightCombo = new() { HorizontalAlignment = HorizontalAlignment.Stretch, FontSize = 11 };
    private List<(string id, string name, string subtitle, bool isDcp)> _dcpProfiles = new();
    private static readonly int[] LibRawHighlightModes = [0, 1, 2, 5];

    // v4.9.1 FilmPrint physical simulation + hierarchical CLUT popup button
    private readonly TextBlock _filmPrintTitleText = new() { FontSize = 11, FontWeight = Microsoft.UI.Text.FontWeights.Medium, Opacity = 0.8, Width = 56, VerticalAlignment = VerticalAlignment.Center };
    private readonly ComboBox _filmPrintCombo = new() { HorizontalAlignment = HorizontalAlignment.Stretch, FontSize = 11 };
    private readonly TextBlock _filmPrintSubtitleText = new() { FontSize = 9.5, Opacity = 0.68, TextWrapping = TextWrapping.Wrap };
    private readonly StackPanel _filmPrintSlidersHost = new() { Spacing = 2, Visibility = Visibility.Collapsed };
    private readonly TextBox _clutSearch = new() { FontSize = 11 };
    private readonly Button _clutImportBtn = new() { FontSize = 11, Padding = new Thickness(8, 3, 8, 3), CornerRadius = new CornerRadius(5) };
    private readonly Button _clutClearBtn = new() { FontSize = 11, Padding = new Thickness(8, 3, 8, 3), CornerRadius = new CornerRadius(5) };
    private readonly Button _clutRefreshBtn = new() { FontSize = 11, Padding = new Thickness(8, 3, 8, 3), CornerRadius = new CornerRadius(5) };
    private readonly ClutMenuButton _clutMenuBtn = new(compact: false, includeImport: true);
    private readonly TextBlock _clutCountText = new() { FontSize = 9.5, Opacity = 0.68, TextWrapping = TextWrapping.Wrap };
    private readonly ToggleSwitch _clutHighlightProtectToggle = new() { FontSize = 11, Visibility = Visibility.Collapsed };
    private List<string> _allCluts = new();

    // Neural Denoise + Super-Resolution inside Details group (matching Inspector.swift)
    private readonly ToggleSwitch _superResToggle = new() { FontSize = 11 };
    private readonly TextBlock _superResHintText = new() { FontSize = 9.5, Opacity = 0.68, TextWrapping = TextWrapping.Wrap };

    private readonly CheckBox _autoDepth = new();
    private readonly CheckBox _depthOverlay = new();
    private readonly ToggleButton _focusPicker = new();
    public bool IsPickingFocus
    {
        get => _focusPicker.IsChecked == true;
        set => _focusPicker.IsChecked = value;
    }
    public event Action? FocusPickerToggled;
    private bool _hasEmbeddedDepth;
    private readonly ComboBox _aperture = new() { HorizontalAlignment = HorizontalAlignment.Stretch };
    private static readonly int[] BladeCounts = [0, 5, 6, 7, 8];
    public bool ShowDepthOverlay => _depthOverlay.IsChecked == true;
    public event Action<Guid?>? PointColorSwatchSelected;
    public event Action? DepthOverlayToggled;
    private readonly ToggleSwitch _rawLensToggle = new() { FontSize = 11 };
    private readonly Button _lensConfigBtn = new() { FontSize = 11 };
    private readonly TextBlock _lensStatusText = new() { FontSize = 10.5, Opacity = 0.8, TextWrapping = TextWrapping.Wrap };
    private readonly StackPanel _lensSubControls = new() { Spacing = 4, Visibility = Visibility.Collapsed };
    private readonly ToggleButton _lensCompareBtn = new() { FontSize = 11 };
    private readonly ToggleButton _lensGridBtn = new() { FontSize = 11 };
    private readonly ToggleSwitch _lensEnableToggle = new() { FontSize = 11 };
    private readonly ToggleSwitch _lensDistToggle = new() { FontSize = 11 };
    private readonly ToggleSwitch _lensTcaToggle = new() { FontSize = 11 };
    private readonly ToggleSwitch _lensVigToggle = new() { FontSize = 11 };
    private readonly ToggleSwitch _lensCropToggle = new() { FontSize = 11 };
    private readonly Button _lensRemoveBtn = new() { FontSize = 11 };

    private readonly Button _enterCropBtn = new() { FontSize = 11 };
    private readonly Button _autoStraightenBtn = new() { FontSize = 11 };
    private readonly Button _rotLeftBtn = new() { Content = "↺ 90°", FontSize = 11 };
    private readonly Button _rotRightBtn = new() { Content = "↻ 90°", FontSize = 11 };
    private readonly Button _flipBtn = new() { Content = "⇋", FontSize = 11 };
    private readonly Button _geomResetBtn = new() { FontSize = 11 };
    private readonly LevelRulerControl _levelRuler = new();
    private readonly TextBlock _cropRatioHeaderText = new() { FontSize = 11, FontWeight = Microsoft.UI.Text.FontWeights.Medium, VerticalAlignment = VerticalAlignment.Center };
    private readonly TextBlock _cropDimsText = new() { FontFamily = new FontFamily("Consolas"), FontSize = 10.5, Opacity = 0.72, VerticalAlignment = VerticalAlignment.Center };
    private readonly Button _cropFlipAspectBtn = new() { Content = "⇄", FontSize = 10.5, Padding = new Thickness(6, 2, 6, 2), CornerRadius = new CornerRadius(5) };
    private readonly ToggleButton _cropLockAspectBtn = new() { FontSize = 10.5, Padding = new Thickness(6, 2, 6, 2), CornerRadius = new CornerRadius(5) };
    private readonly Dictionary<string, ToggleButton> _aspectPresetBtns = new();
    private readonly TextBlock _uprightHeaderText = new() { FontSize = 11, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold };
    private readonly ToggleButton _uprightDrawBtn = new() { FontSize = 10.5, Padding = new Thickness(8, 3, 8, 3), CornerRadius = new CornerRadius(6) };
    private readonly TextBlock _uprightCountText = new() { FontFamily = new FontFamily("Consolas"), FontSize = 10.5, Opacity = 0.75, VerticalAlignment = VerticalAlignment.Center };
    private readonly Button _uprightClearBtn = new() { FontSize = 10.5, Padding = new Thickness(7, 3, 7, 3), CornerRadius = new CornerRadius(6) };
    private readonly CheckBox _uprightConstrainChk = new() { FontSize = 10.5 };
    private readonly TextBlock _uprightActiveHint = new() { FontSize = 10, Opacity = 0.72, TextWrapping = TextWrapping.Wrap, Visibility = Visibility.Collapsed };
    private readonly ToggleSwitch _perspAutoToggle = new() { FontSize = 11 };
    private readonly StackPanel _manualPerspHost = new();
    private readonly StackPanel _halationSubHost = new();

    private readonly LocalMaskPanel _localMasks = new();
    private readonly RetouchPanel _retouch = new();
    private Action<Stroke>? _commitCanvasStroke;

    // ColorMatchMiniSection (matching ColorMatchPane.swift)
    private readonly Button _cmWorkbenchBtn = new() { FontSize = 10.5, Padding = new Thickness(6, 2, 6, 2), CornerRadius = new CornerRadius(5) };
    private readonly TextBlock _cmTitleText = new() { FontSize = 11, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, VerticalAlignment = VerticalAlignment.Center };
    private readonly TextBlock _cmRefText = new() { FontSize = 10, Opacity = 0.72, TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center };
    private readonly Button _cmPickRefBtn = new() { FontSize = 10.5, Padding = new Thickness(7, 2, 7, 2), CornerRadius = new CornerRadius(5) };
    private readonly CheckBox _cmProtectSkinChk = new() { IsChecked = true, FontSize = 11 };
    private readonly SliderRow _cmStrengthRow = new("cmMiniStrength", "对色强度", 0, 1.5, 1.0, "", 2, 0.05);
    private readonly StackPanel _cmPaletteBar = new() { Orientation = Orientation.Horizontal, Spacing = 3, Visibility = Visibility.Collapsed };
    private readonly TextBlock _cmDeltaText = new() { FontFamily = new FontFamily("Consolas"), FontSize = 10, Opacity = 0.78, Visibility = Visibility.Collapsed };
    private readonly Button _cmApplyBtn = new()
    {
        HorizontalAlignment = HorizontalAlignment.Stretch,
        Height = 27,
        FontSize = 11,
        FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
        CornerRadius = new CornerRadius(6),
        Background = new SolidColorBrush(ThemeService.BrandGold),
        Foreground = new SolidColorBrush(Colors.Black)
    };
    private string? _cmExternalRefPath;
    private string? _cmLockedRefPath;
    private double _cmStrength = 1.0;

    private InspectorCategory _category = InspectorCategory.Light;
    private readonly HashSet<string> _expanded = new() { "白平衡", "基本", "质感与饱和度", "曲线", "颜色分级", "HSL · 混色", "胶片 CLUT", "细节", "镜头校正", "变换与裁剪", "局部调整（蒙版）" };
    private bool _suppressEvents;
    private EditParams _params = new();

    public event Action<Action<EditParams>, bool>? EditRequested; // (mutator, commitToHistory)
    public event Action<string>? GroupResetRequested;
    public event Action? ResetAllRequested;
    public event Action? OpenPresetsRequested;
    public event Action? OpenPhotoInfoRequested;
    public event Action? OpenAiWorkspaceRequested;
    public event Action? OpenColorMatchWorkbenchRequested;
    public event Action? PickColorMatchReferenceRequested;
    public event Action<string, bool, double>? QuickColorMatchRequested;
    public event Action<bool>? WhiteBalancePickerToggled;
    public event Action<bool>? PointColorPickerToggled;
    public event Action<string>? AutoToneRequested;
    public event Action<double, bool>? AutoStrengthChanged;
    public event Action? AutoUndoRequested;
    public event Action? ClutRefreshRequested;
    public event Action? ClutImportRequested;
    public event Action<string>? ClutSelected;
    public event Action<FilmPrintPreset>? FilmPrintPresetSelected;
    public event Action<bool>? RetouchPaintingToggled;
    public event Action? DcpImportRequested;
    public event Action? LensConfigDialogRequested;
    public event Action<bool>? LensCompareToggled;
    public event Action<bool>? LensGridToggled;
    public event Action? ToggleCropModeRequested;
    public event Action? AutoStraightenRequested;
    public event Action<double, bool>? StraightenAngleChanged;
    public event Action<bool>? LevelDragStateChanged;
    public event Action<bool>? StraightenLineToolToggled;
    public event Action<bool>? ConstrainRotateToggled;
    public event Action<string, double?>? CropAspectPresetRequested;
    public event Action? CropAspectFlipRequested;
    public event Action<bool>? CropAspectLockToggled;
    public event Action<int>? CropRotateRequested;
    public event Action? CropFlipRequested;
    public event Action<bool>? UprightGuideModeToggled;
    public event Action<InspectorCategory>? CategoryChanged;

    public InspectorCategory ActiveCategory => _category;
    public LocalMaskPanel MaskPanel => _localMasks;
    public RetouchPanel Retouch => _retouch;
    public bool RetouchPainting
    {
        get => _retouch.IsPainting;
        set => _retouch.IsPainting = value;
    }

    public Stroke? BeginCanvasStroke()
    {
        _commitCanvasStroke = null;
        if (_retouch.IsPainting && _retouch.BeginStroke() is { } retouchStroke)
        {
            _commitCanvasStroke = _retouch.CommitStroke;
            return retouchStroke;
        }
        return null;
    }

    public void CommitCanvasStroke(Stroke stroke)
    {
        var commit = _commitCanvasStroke;
        _commitCanvasStroke = null;
        commit?.Invoke(stroke);
    }

    public bool TrySetRetouchSource(double x, double y) => _retouch.TrySetSource(x, y);
    public void ResetPhotoTools()
    {
        _depthOverlay.IsChecked = false;
        IsPickingFocus = false;
        _retouch.ResetTool();
    }

    public StudioInspectorPanel()
    {
        RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto }); // Histogram
        RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto }); // Action bar
        RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto }); // 5 Category Tabs
        RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) }); // Scrollable sections

        // 1. Histogram Header + Histogram
        var histCard = new StackPanel { Spacing = 4, Padding = new Thickness(12, 10, 12, 8) };
        var hh = new Grid();
        hh.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        hh.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        _histHeaderLeft = new TextBlock { FontSize = 10, Opacity = 0.7 };
        var rgbLbl = new TextBlock { Text = "RGB", FontFamily = new FontFamily("Consolas"), FontSize = 10, Opacity = 0.6 };
        Grid.SetColumn(rgbLbl, 1);
        hh.Children.Add(_histHeaderLeft);
        hh.Children.Add(rgbLbl);
        histCard.Children.Add(hh);
        histCard.Children.Add(Histogram);
        Grid.SetRow(histCard, 0);
        Children.Add(histCard);

        // 2. Action bar
        var actionBar = new Grid { Padding = new Thickness(10, 2, 10, 6), ColumnSpacing = 4 };
        actionBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        actionBar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        actionBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        actionBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        actionBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        _aiEditBtn = new Button
        {
            Padding = new Thickness(8, 4, 8, 4),
            CornerRadius = new CornerRadius(6),
            BorderThickness = new Thickness(0.8),
            Content = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 5,
                Children =
                {
                    new FontIcon { FontFamily = new FontFamily("Segoe Fluent Icons"), Glyph = "\uE734", FontSize = 11.5, Foreground = new SolidColorBrush(ThemeService.BrandGold) },
                    _aiBtnLabel
                }
            }
        };
        _aiEditBtn.Click += (_, _) => OpenAiWorkspaceRequested?.Invoke();
        _resetAllBtn = new Button
        {
            Content = new FontIcon { FontFamily = new FontFamily("Segoe Fluent Icons"), Glyph = "\uE777", FontSize = 12 },
            Padding = new Thickness(6, 4, 6, 4),
            CornerRadius = new CornerRadius(6),
            Background = new SolidColorBrush(Colors.Transparent),
            BorderThickness = new Thickness(0)
        };
        _resetAllBtn.Click += (_, _) => ResetAllRequested?.Invoke();
        _presetsBtn = new Button
        {
            Padding = new Thickness(8, 4, 8, 4),
            CornerRadius = new CornerRadius(6),
            BorderThickness = new Thickness(0.8),
            Content = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 5,
                Children =
                {
                    new FontIcon { FontFamily = new FontFamily("Segoe Fluent Icons"), Glyph = "\uF0E2", FontSize = 11.5 },
                    _presetsBtnLabel
                }
            }
        };
        _presetsBtn.Click += (_, _) => OpenPresetsRequested?.Invoke();
        _infoBtn = new Button
        {
            Content = new FontIcon { FontFamily = new FontFamily("Segoe Fluent Icons"), Glyph = "\uE946", FontSize = 12.5 },
            Padding = new Thickness(6, 4, 6, 4),
            CornerRadius = new CornerRadius(6),
            Background = new SolidColorBrush(Colors.Transparent),
            BorderThickness = new Thickness(0)
        };
        _infoBtn.Click += (_, _) => OpenPhotoInfoRequested?.Invoke();

        _autoToneBtn.Content = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 5,
            HorizontalAlignment = HorizontalAlignment.Center,
            Children =
            {
                new FontIcon { FontFamily = new FontFamily("Segoe Fluent Icons"), Glyph = "\uE734", FontSize = 11.5, Foreground = new SolidColorBrush(ThemeService.BrandGold) },
                _autoBtnLabel
            }
        };

        Grid.SetColumn(_aiEditBtn, 0);
        Grid.SetColumn(_resetAllBtn, 2);
        Grid.SetColumn(_presetsBtn, 3);
        Grid.SetColumn(_infoBtn, 4);
        actionBar.Children.Add(_aiEditBtn);
        actionBar.Children.Add(_resetAllBtn);
        actionBar.Children.Add(_presetsBtn);
        actionBar.Children.Add(_infoBtn);
        Grid.SetRow(actionBar, 1);
        Children.Add(actionBar);

        // 3. 5 Category Tabs (Segoe Fluent Icons matching macOS SF Symbols)
        var tabGrid = new Grid { Padding = new Thickness(8, 2, 8, 6), ColumnSpacing = 2 };
        InspectorCategory[] cats = { InspectorCategory.Light, InspectorCategory.Color, InspectorCategory.Detail, InspectorCategory.Geometry, InspectorCategory.Masks };
        string[] symbols = { "\uE706", "\uE9E9", "\uE793", "\uE7A8", "\uE81E" };
        for (int i = 0; i < cats.Length; i++)
        {
            tabGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            var cat = cats[i];
            var btn = new Button
            {
                HorizontalAlignment = HorizontalAlignment.Stretch,
                Padding = new Thickness(2, 5, 2, 5),
                BorderThickness = new Thickness(0.8),
                CornerRadius = new CornerRadius(6)
            };
            var sp = new StackPanel { Spacing = 2, HorizontalAlignment = HorizontalAlignment.Center };
            sp.Children.Add(new FontIcon { FontFamily = new FontFamily("Segoe Fluent Icons"), Glyph = symbols[i], FontSize = 13 });
            sp.Children.Add(new TextBlock { FontSize = 10, HorizontalAlignment = HorizontalAlignment.Center });
            btn.Content = sp;
            btn.Click += (_, _) => SelectCategory(cat);
            Grid.SetColumn(btn, i);
            tabGrid.Children.Add(btn);
            _catButtons[cat] = btn;
        }
        Grid.SetRow(tabGrid, 2);
        Children.Add(tabGrid);

        // 4. ScrollViewer with Sections
        BuildAllGroups();
        var scroll = new ScrollViewer
        {
            Content = _groupsHost,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            Padding = new Thickness(0, 0, 0, 18)
        };
        Grid.SetRow(scroll, 3);
        Children.Add(scroll);

        Loaded += (_, _) => { LocalizationService.Shared.LanguageChanged -= RefreshText; LocalizationService.Shared.LanguageChanged += RefreshText; };
        Unloaded += (_, _) => LocalizationService.Shared.LanguageChanged -= RefreshText;
        ActualThemeChanged += (_, _) => RefreshCategoryStyles();

        SelectCategory(InspectorCategory.Light);
        RefreshText();
    }

    public void SelectCategory(InspectorCategory cat)
    {
        bool changed = _category != cat;
        _category = cat;
        foreach (var (title, grp) in _groups)
        {
            grp.Host.Visibility = InspectorCategoryExtensions.CategoryForGroup(title) == cat
                ? Visibility.Visible
                : Visibility.Collapsed;
        }
        RefreshCategoryStyles();
        if (changed) CategoryChanged?.Invoke(cat);
    }

    private void RefreshCategoryStyles()
    {
        bool dark = ActualTheme != ElementTheme.Light;
        foreach (var (cat, btn) in _catButtons)
        {
            bool active = cat == _category;
            btn.Background = new SolidColorBrush(active ? Color.FromArgb(40, 201, 168, 118) : Colors.Transparent);
            btn.BorderBrush = new SolidColorBrush(active ? ThemeService.BrandGold : Colors.Transparent);
            btn.Foreground = new SolidColorBrush(active ? ThemeService.BrandGold : (dark ? Color.FromArgb(255, 165, 165, 165) : Color.FromArgb(255, 90, 90, 90)));
        }
    }

    private StackPanel CreateGroup(string zhTitle, Control? extraHeaderBtn = null)
    {
        var host = new StackPanel { Spacing = 0, Margin = new Thickness(12, 0, 12, 0) };
        var header = new Grid { Height = 34 };
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var arrow = new TextBlock { Text = _expanded.Contains(zhTitle) ? "▾" : "▸", FontSize = 10, VerticalAlignment = VerticalAlignment.Center, Width = 12 };
        var title = new TextBlock { FontSize = 12, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, VerticalAlignment = VerticalAlignment.Center };
        var dot = new Ellipse { Width = 4, Height = 4, Fill = new SolidColorBrush(ThemeService.BrandGold), Visibility = Visibility.Collapsed, VerticalAlignment = VerticalAlignment.Center };
        var leftSp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5 };
        leftSp.Children.Add(arrow);
        leftSp.Children.Add(title);
        leftSp.Children.Add(dot);

        var toggleBtn = new Button
        {
            Content = leftSp,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Left,
            Background = new SolidColorBrush(Colors.Transparent),
            BorderThickness = new Thickness(0),
            Padding = new Thickness(0, 4, 4, 4)
        };
        Grid.SetColumn(toggleBtn, 0);
        header.Children.Add(toggleBtn);

        if (extraHeaderBtn != null)
        {
            Grid.SetColumn(extraHeaderBtn, 1);
            header.Children.Add(extraHeaderBtn);
        }

        var resetBtn = new Button
        {
            Content = new FontIcon { FontFamily = new FontFamily("Segoe Fluent Icons"), Glyph = "\uE777", FontSize = 11 },
            Padding = new Thickness(6, 3, 6, 3),
            CornerRadius = new CornerRadius(5),
            Background = new SolidColorBrush(Colors.Transparent),
            BorderThickness = new Thickness(0)
        };
        resetBtn.Click += (_, _) => GroupResetRequested?.Invoke(zhTitle);
        Grid.SetColumn(resetBtn, 2);
        header.Children.Add(resetBtn);

        var body = new StackPanel
        {
            Spacing = 2,
            Padding = new Thickness(0, 2, 0, 10),
            Visibility = _expanded.Contains(zhTitle) ? Visibility.Visible : Visibility.Collapsed
        };

        toggleBtn.Click += (_, _) =>
        {
            if (_expanded.Contains(zhTitle)) _expanded.Remove(zhTitle);
            else _expanded.Add(zhTitle);
            bool open = _expanded.Contains(zhTitle);
            arrow.Text = open ? "▾" : "▸";
            body.Visibility = open ? Visibility.Visible : Visibility.Collapsed;
        };

        host.Children.Add(header);
        host.Children.Add(body);
        host.Children.Add(new Border { Height = 0.8, Background = new SolidColorBrush(Color.FromArgb(45, 128, 128, 128)) });

        _groupsHost.Children.Add(host);
        _groups[zhTitle] = (host, body, dot, resetBtn, arrow, title);
        return body;
    }

    private SliderRow AddDescriptorSlider(StackPanel host, string id)
    {
        var d = ParameterDescriptor.Named(id);
        var row = new SliderRow(d.Id, d.Label, d.Min, d.Max, d.DefaultValue, d.Unit, d.Decimals, d.Step, d.Response);
        row.ValueLiveChanged += val => { if (!_suppressEvents) EditRequested?.Invoke(p => d.Set(p, val), false); };
        row.ValueCommitted += val => { if (!_suppressEvents) EditRequested?.Invoke(p => d.Set(p, val), true); };
        _sliders[d.Id] = row;
        host.Children.Add(row);
        return row;
    }

    private void BuildAllGroups()
    {
        // --- Light ---
        _wbPickerBtn.Click += (_, _) => WhiteBalancePickerToggled?.Invoke(_wbPickerBtn.IsChecked == true);
        var wb = CreateGroup("白平衡", _wbPickerBtn);
        AddDescriptorSlider(wb, "temperature");
        AddDescriptorSlider(wb, "tint");

        var basic = CreateGroup("基本");
        var autoBar = new Grid { ColumnSpacing = 4, Margin = new Thickness(0, 0, 0, 4) };
        autoBar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        autoBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        _autoToneBtn.Click += (_, _) => AutoToneRequested?.Invoke("");
        _undoAutoBtn.Click += (_, _) => AutoUndoRequested?.Invoke();
        Grid.SetColumn(_autoToneBtn, 0);
        Grid.SetColumn(_undoAutoBtn, 1);
        autoBar.Children.Add(_autoToneBtn);
        autoBar.Children.Add(_undoAutoBtn);
        basic.Children.Add(autoBar);

        foreach (var (code, label) in new[] { ("portrait", "人像"), ("landscape", "风景"), ("night", "夜景"), ("snow", "雪景"), ("document", "文档"), ("other", "通用") })
            _sceneCombo.Items.Add(new ComboBoxItem { Content = LocalizationService.Tr(label), Tag = code });
        _sceneCombo.SelectionChanged += (_, _) =>
        {
            if (!_suppressEvents && _sceneCombo.SelectedItem is ComboBoxItem ci && ci.Tag is string sc)
                AutoToneRequested?.Invoke(sc);
        };
        _sceneCombo.Visibility = Visibility.Visible;
        _sceneRow.Children.Add(_sceneCombo);
        _sceneRow.Children.Add(_sceneConfidenceText);
        basic.Children.Add(_sceneRow);

        _autoStrengthRow.Visibility = Visibility.Collapsed;
        _autoStrengthRow.ValueLiveChanged += v => { if (!_suppressEvents) AutoStrengthChanged?.Invoke(v, false); };
        _autoStrengthRow.ValueCommitted += v => { if (!_suppressEvents) AutoStrengthChanged?.Invoke(v, true); };
        basic.Children.Add(_autoStrengthRow);

        AddDescriptorSlider(basic, "exposure");
        AddDescriptorSlider(basic, "contrast");
        AddDescriptorSlider(basic, "contrastPivot");
        AddDescriptorSlider(basic, "highlightRolloff");
        AddDescriptorSlider(basic, "highlights");
        AddDescriptorSlider(basic, "shadows");
        AddDescriptorSlider(basic, "whites");
        AddDescriptorSlider(basic, "blacks");

        var pres = CreateGroup("质感与饱和度");
        AddDescriptorSlider(pres, "texture");
        AddDescriptorSlider(pres, "clarity");
        AddDescriptorSlider(pres, "dehaze");
        AddDescriptorSlider(pres, "vibrance");
        AddDescriptorSlider(pres, "saturation");
        _hdrToggle.Toggled += (_, _) =>
        {
            if (_suppressEvents) return;
            bool on = _hdrToggle.IsOn;
            _sliders["hdrLimit"].Visibility = on ? Visibility.Visible : Visibility.Collapsed;
            EditRequested?.Invoke(p => p.HdrMode = on, true);
        };
        pres.Children.Add(_hdrToggle);
        var hdrLim = AddDescriptorSlider(pres, "hdrLimit");
        hdrLim.Visibility = Visibility.Collapsed;

        // --- Color ---
        var curveGrp = CreateGroup("曲线");
        _curveEditor.ChannelChanged += _ => { _suppressEvents = true; _curveEditor.BindParams(_params); _suppressEvents = false; };
        _curveEditor.CurveLiveChanged += (ch, c) => ApplyCurve(ch, c, false);
        _curveEditor.CurveCommitted += (ch, c) => ApplyCurve(ch, c, true);
        _curveEditor.RefineSatLiveChanged += v => EditRequested?.Invoke(p => p.RefineSat = v, false);
        _curveEditor.RefineSatCommitted += v => EditRequested?.Invoke(p => p.RefineSat = v, true);
        curveGrp.Children.Add(_curveEditor);

        var gradeGrp = CreateGroup("颜色分级");
        _colorWheel.BandChanged += _ => { _suppressEvents = true; _colorWheel.BindParams(_params); _suppressEvents = false; };
        _colorWheel.GradeLiveChanged += (b, g) => ApplyGrade(b, g, false);
        _colorWheel.GradeCommitted += (b, g) => ApplyGrade(b, g, true);
        _colorWheel.BlendLiveChanged += v => EditRequested?.Invoke(p => p.GradeBlend = v, false);
        _colorWheel.BlendCommitted += v => EditRequested?.Invoke(p => p.GradeBlend = v, true);
        _colorWheel.BalanceLiveChanged += v => EditRequested?.Invoke(p => p.GradeBalance = v, false);
        _colorWheel.BalanceCommitted += v => EditRequested?.Invoke(p => p.GradeBalance = v, true);
        gradeGrp.Children.Add(_colorWheel);

        // ColorMatchMiniSection inside Color Grading group (matching Inspector.swift line 283)
        gradeGrp.Children.Add(new Border { Height = 0.8, Background = new SolidColorBrush(Color.FromArgb(40, 128, 128, 128)), Margin = new Thickness(0, 8, 0, 6) });
        var cmHead = new Grid();
        cmHead.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        cmHead.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        _cmWorkbenchBtn.Click += (_, _) => OpenColorMatchWorkbenchRequested?.Invoke();
        Grid.SetColumn(_cmTitleText, 0);
        Grid.SetColumn(_cmWorkbenchBtn, 1);
        cmHead.Children.Add(_cmTitleText);
        cmHead.Children.Add(_cmWorkbenchBtn);
        gradeGrp.Children.Add(cmHead);

        var cmRefRow = new Grid { ColumnSpacing = 6, Margin = new Thickness(0, 4, 0, 2) };
        cmRefRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        cmRefRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        _cmPickRefBtn.Click += (_, _) => PickColorMatchReferenceRequested?.Invoke();
        Grid.SetColumn(_cmRefText, 0);
        Grid.SetColumn(_cmPickRefBtn, 1);
        cmRefRow.Children.Add(_cmRefText);
        cmRefRow.Children.Add(_cmPickRefBtn);
        gradeGrp.Children.Add(cmRefRow);

        gradeGrp.Children.Add(_cmProtectSkinChk);
        _cmStrengthRow.ValueLiveChanged += v => _cmStrength = v;
        _cmStrengthRow.ValueCommitted += v => _cmStrength = v;
        gradeGrp.Children.Add(_cmStrengthRow);
        gradeGrp.Children.Add(_cmPaletteBar);
        gradeGrp.Children.Add(_cmDeltaText);
        _cmApplyBtn.Click += (_, _) =>
        {
            var path = _cmExternalRefPath ?? _cmLockedRefPath;
            if (!string.IsNullOrEmpty(path))
                QuickColorMatchRequested?.Invoke(path, _cmProtectSkinChk.IsChecked == true, _cmStrength);
        };
        gradeGrp.Children.Add(_cmApplyBtn);
        SyncColorMatchRefUi();

        var hslGrp = CreateGroup("HSL · 混色");
        var hslBandGrid = new Grid { ColumnSpacing = 2, Margin = new Thickness(0, 0, 0, 4) };
        for (int i = 0; i < 8; i++)
        {
            hslBandGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            int idx = i;
            var tb = new ToggleButton { HorizontalAlignment = HorizontalAlignment.Stretch, FontSize = 10.5, Padding = new Thickness(1, 3, 1, 3), IsChecked = i == 0 };
            tb.Click += (_, _) =>
            {
                _hslBand = idx;
                for (int j = 0; j < 8; j++) _hslTabs[j].IsChecked = j == idx;
                SyncHslSliders();
            };
            Grid.SetColumn(tb, i);
            hslBandGrid.Children.Add(tb);
            _hslTabs.Add(tb);
        }
        hslGrp.Children.Add(hslBandGrid);
        _hslHue.ValueLiveChanged += v => EditRequested?.Invoke(p => { var b = p.Hsl[_hslBand]; b.Hue = v; p.Hsl[_hslBand] = b; }, false);
        _hslHue.ValueCommitted += v => EditRequested?.Invoke(p => { var b = p.Hsl[_hslBand]; b.Hue = v; p.Hsl[_hslBand] = b; }, true);
        _hslSat.ValueLiveChanged += v => EditRequested?.Invoke(p => { var b = p.Hsl[_hslBand]; b.Sat = v; p.Hsl[_hslBand] = b; }, false);
        _hslSat.ValueCommitted += v => EditRequested?.Invoke(p => { var b = p.Hsl[_hslBand]; b.Sat = v; p.Hsl[_hslBand] = b; }, true);
        _hslLum.ValueLiveChanged += v => EditRequested?.Invoke(p => { var b = p.Hsl[_hslBand]; b.Lum = v; p.Hsl[_hslBand] = b; }, false);
        _hslLum.ValueCommitted += v => EditRequested?.Invoke(p => { var b = p.Hsl[_hslBand]; b.Lum = v; p.Hsl[_hslBand] = b; }, true);
        hslGrp.Children.Add(_hslHue);
        hslGrp.Children.Add(_hslSat);
        hslGrp.Children.Add(_hslLum);
        _hslClearBtn.Click += (_, _) => EditRequested?.Invoke(p => p.Hsl = new HSLMix(), true);
        hslGrp.Children.Add(_hslClearBtn);
        hslGrp.Children.Add(new Border { Height = 0.8, Background = new SolidColorBrush(Color.FromArgb(40, 128, 128, 128)), Margin = new Thickness(0, 6, 0, 6) });

        _pointColorPane.PickerToggled += on => PointColorPickerToggled?.Invoke(on);
        _pointColorPane.SwatchSelected += id => PointColorSwatchSelected?.Invoke(id);
        _pointColorPane.SwatchAdded += sw => EditRequested?.Invoke(p => p.PointColors.Add(sw), true);
        _pointColorPane.SwatchDeleted += id => EditRequested?.Invoke(p => p.PointColors.RemoveAll(s => s.Id == id), true);
        _pointColorPane.SwatchesCleared += () => EditRequested?.Invoke(p => p.PointColors.Clear(), true);
        _pointColorPane.SwatchEdited += (id, mut, commit) => EditRequested?.Invoke(p =>
        {
            var found = p.PointColors.FirstOrDefault(s => s.Id == id);
            if (found != null) mut(found);
        }, commit);
        hslGrp.Children.Add(_pointColorPane);

        var monoGrp = CreateGroup("黑白");
        _monoToggle.Toggled += (_, _) =>
        {
            if (_suppressEvents) return;
            bool on = _monoToggle.IsOn;
            _monoSlidersHost.Visibility = on ? Visibility.Visible : Visibility.Collapsed;
            EditRequested?.Invoke(p => p.Mono = on, true);
        };
        monoGrp.Children.Add(_monoToggle);
        AddDescriptorSlider(_monoSlidersHost, "monoRed");
        AddDescriptorSlider(_monoSlidersHost, "monoGreen");
        AddDescriptorSlider(_monoSlidersHost, "monoBlue");
        _monoSlidersHost.Visibility = Visibility.Collapsed;
        monoGrp.Children.Add(_monoSlidersHost);

        var calGrp = CreateGroup("校准");
        // Camera DCP Profile & LibRaw Highlight Recovery (Windows native)
        var dcpHead = new Grid { ColumnSpacing = 4, Margin = new Thickness(0, 0, 0, 2) };
        dcpHead.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        dcpHead.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        _dcpHeaderText.VerticalAlignment = VerticalAlignment.Center;
        _dcpImportBtn.Click += (_, _) => DcpImportRequested?.Invoke();
        Grid.SetColumn(_dcpHeaderText, 0);
        Grid.SetColumn(_dcpImportBtn, 1);
        dcpHead.Children.Add(_dcpHeaderText);
        dcpHead.Children.Add(_dcpImportBtn);
        calGrp.Children.Add(dcpHead);

        _dcpCombo.SelectionChanged += (_, _) =>
        {
            if (_suppressEvents) return;
            if (_dcpCombo.SelectedItem is ComboBoxItem ci && ci.Tag is string id)
            {
                if (_dcpAmountRow != null) _dcpAmountRow.Visibility = string.IsNullOrEmpty(id) ? Visibility.Collapsed : Visibility.Visible;
                EditRequested?.Invoke(p => p.CameraProfileName = id, true);
            }
        };
        calGrp.Children.Add(_dcpCombo);
        _dcpAmountRow = AddDescriptorSlider(calGrp, "cameraProfileAmount");
        _dcpAmountRow.Visibility = Visibility.Collapsed;

        _rawHighlightCombo.SelectionChanged += (_, _) =>
        {
            if (_suppressEvents || _rawHighlightCombo.SelectedIndex is < 0 or >= 4) return;
            int mode = LibRawHighlightModes[_rawHighlightCombo.SelectedIndex];
            EditRequested?.Invoke(p => p.LibRawHighlightMode = mode, true);
        };
        _rawDecodeHost.Children.Add(_rawHighlightLabel);
        _rawDecodeHost.Children.Add(_rawHighlightCombo);
        calGrp.Children.Add(_rawDecodeHost);
        calGrp.Children.Add(new Border { Height = 0.8, Background = new SolidColorBrush(Color.FromArgb(40, 128, 128, 128)), Margin = new Thickness(0, 6, 0, 6) });

        var calGrid = new Grid { ColumnSpacing = 3, Margin = new Thickness(0, 0, 0, 4) };
        for (int i = 0; i < 3; i++)
        {
            calGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            int idx = i;
            var tb = new ToggleButton { HorizontalAlignment = HorizontalAlignment.Stretch, FontSize = 11, Padding = new Thickness(2, 3, 2, 3), IsChecked = i == 0 };
            tb.Click += (_, _) =>
            {
                _calibBand = idx;
                for (int j = 0; j < 3; j++) _calibTabs[j].IsChecked = j == idx;
                SyncCalibSliders();
            };
            Grid.SetColumn(tb, i);
            calGrid.Children.Add(tb);
            _calibTabs.Add(tb);
        }
        calGrp.Children.Add(calGrid);
        _calibHue.ValueLiveChanged += v => EditRequested?.Invoke(p => { var pr = GetPrimary(p, _calibBand); pr.Hue = v; }, false);
        _calibHue.ValueCommitted += v => EditRequested?.Invoke(p => { var pr = GetPrimary(p, _calibBand); pr.Hue = v; }, true);
        _calibSat.ValueLiveChanged += v => EditRequested?.Invoke(p => { var pr = GetPrimary(p, _calibBand); pr.Sat = v; }, false);
        _calibSat.ValueCommitted += v => EditRequested?.Invoke(p => { var pr = GetPrimary(p, _calibBand); pr.Sat = v; }, true);
        calGrp.Children.Add(_calibHue);
        calGrp.Children.Add(_calibSat);
        AddDescriptorSlider(calGrp, "calibShadowTint");
        _calibResetBtn.Click += (_, _) => EditRequested?.Invoke(p => { p.PrimRed = new(); p.PrimGreen = new(); p.PrimBlue = new(); p.CalibShadowTint = 0; }, true);
        calGrp.Children.Add(_calibResetBtn);

        var clutGrp = CreateGroup("胶片 CLUT");
        // FilmPrintPane — 1:1 parity with Inspector.swift lines 1017-1070
        var fpHeader = new Grid { ColumnSpacing = 6, Margin = new Thickness(0, 0, 0, 4) };
        fpHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        fpHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        Grid.SetColumn(_filmPrintTitleText, 0);
        Grid.SetColumn(_filmPrintCombo, 1);
        fpHeader.Children.Add(_filmPrintTitleText);
        fpHeader.Children.Add(_filmPrintCombo);
        _filmPrintCombo.SelectionChanged += (_, _) =>
        {
            if (_suppressEvents) return;
            if (_filmPrintCombo.SelectedItem is ComboBoxItem ci && ci.Tag is FilmPrintPreset preset)
            {
                _filmPrintSubtitleText.Visibility = preset == FilmPrintPreset.None ? Visibility.Visible : Visibility.Collapsed;
                _filmPrintSlidersHost.Visibility = preset != FilmPrintPreset.None ? Visibility.Visible : Visibility.Collapsed;
                if (FilmPrintPresetSelected != null)
                {
                    FilmPrintPresetSelected.Invoke(preset);
                }
                else
                {
                    EditRequested?.Invoke(p =>
                    {
                        p.FilmPrintPreset = preset;
                        if (preset != FilmPrintPreset.None && p.FilmPrintStrength <= 0.001)
                            p.FilmPrintStrength = 1.0;
                    }, true);
                }
            }
        };
        clutGrp.Children.Add(fpHeader);
        clutGrp.Children.Add(_filmPrintSubtitleText);
        AddDescriptorSlider(_filmPrintSlidersHost, "filmPrintStrength");
        AddDescriptorSlider(_filmPrintSlidersHost, "filmPrintLatitude");
        AddDescriptorSlider(_filmPrintSlidersHost, "filmPrintDIR");
        AddDescriptorSlider(_filmPrintSlidersHost, "filmPrintPreFlash");
        AddDescriptorSlider(_filmPrintSlidersHost, "filmPrintWarmth");
        clutGrp.Children.Add(_filmPrintSlidersHost);
        clutGrp.Children.Add(new Border { Height = 0.8, Background = new SolidColorBrush(Color.FromArgb(40, 128, 128, 128)), Margin = new Thickness(0, 6, 0, 6) });

        // ClutPicker — 1:1 parity with Inspector.swift lines 1073-1145 & CLUTPopupButton
        _clutSearch.TextChanged += (_, _) => UpdateClutMenuState();
        clutGrp.Children.Add(_clutSearch);

        var clutBtns = new Grid { ColumnSpacing = 4, Margin = new Thickness(0, 4, 0, 4) };
        clutBtns.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        clutBtns.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        clutBtns.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        clutBtns.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        _clutClearBtn.Click += (_, _) =>
        {
            if (ClutSelected != null) ClutSelected.Invoke(string.Empty);
            else EditRequested?.Invoke(p => p.ClutName = "", true);
        };
        _clutImportBtn.Click += (_, _) => ClutImportRequested?.Invoke();
        _clutRefreshBtn.Click += (_, _) => ClutRefreshRequested?.Invoke();
        Grid.SetColumn(_clutClearBtn, 0);
        Grid.SetColumn(_clutImportBtn, 1);
        Grid.SetColumn(_clutRefreshBtn, 3);
        clutBtns.Children.Add(_clutClearBtn);
        clutBtns.Children.Add(_clutImportBtn);
        clutBtns.Children.Add(_clutRefreshBtn);
        clutGrp.Children.Add(clutBtns);

        _clutMenuBtn.ClutSelected += name =>
        {
            if (_suppressEvents) return;
            if (ClutSelected != null)
            {
                ClutSelected.Invoke(name);
            }
            else
            {
                EditRequested?.Invoke(p =>
                {
                    p.ClutName = name;
                    if (!string.IsNullOrEmpty(name) && p.ClutStrength <= 0.001) p.ClutStrength = 1.0;
                }, true);
            }
        };
        _clutMenuBtn.ImportRequested += () => ClutImportRequested?.Invoke();
        clutGrp.Children.Add(_clutMenuBtn);
        clutGrp.Children.Add(_clutCountText);

        AddDescriptorSlider(clutGrp, "clutStrength");
        _clutHighlightProtectToggle.Toggled += (_, _) =>
        {
            if (!_suppressEvents) EditRequested?.Invoke(p => p.ClutHighlightProtect = _clutHighlightProtectToggle.IsOn, true);
        };
        clutGrp.Children.Add(_clutHighlightProtectToggle);

        // --- Detail (matching Inspector.swift lines 302-319: Sharpen, Denoise, Grain, NeuralDenoiseControls, RetouchPane) ---
        var detGrp = CreateGroup("细节");
        AddDescriptorSlider(detGrp, "sharpen");
        AddDescriptorSlider(detGrp, "sharpenRadius");
        AddDescriptorSlider(detGrp, "sharpenDetail");
        AddDescriptorSlider(detGrp, "sharpenMask");
        AddDescriptorSlider(detGrp, "denoise");
        AddDescriptorSlider(detGrp, "denoiseColor");
        AddDescriptorSlider(detGrp, "grain");
        AddDescriptorSlider(detGrp, "grainSize");
        AddDescriptorSlider(detGrp, "grainRoughness");

        detGrp.Children.Add(new Border { Height = 0.8, Background = new SolidColorBrush(Color.FromArgb(40, 128, 128, 128)), Margin = new Thickness(0, 6, 0, 6) });
        var aiDenoiseSlider = AddDescriptorSlider(detGrp, "aiDenoise");
        aiDenoiseSlider.ValueLiveChanged += v => _sliders["aiDenoiseDetail"].Visibility = v > 0 ? Visibility.Visible : Visibility.Collapsed;
        var aiDenoiseDetailSlider = AddDescriptorSlider(detGrp, "aiDenoiseDetail");
        aiDenoiseDetailSlider.Visibility = Visibility.Collapsed;
        _superResToggle.Toggled += (_, _) =>
        {
            if (!_suppressEvents) EditRequested?.Invoke(p => p.SuperResolution = _superResToggle.IsOn, true);
        };
        detGrp.Children.Add(_superResToggle);
        detGrp.Children.Add(_superResHintText);

        detGrp.Children.Add(new Border { Height = 0.8, Background = new SolidColorBrush(Color.FromArgb(40, 128, 128, 128)), Margin = new Thickness(0, 6, 0, 6) });
        _retouch.EditRequested += (edit, commit) => EditRequested?.Invoke(edit, commit);
        _retouch.PaintingToggled += on => RetouchPaintingToggled?.Invoke(on);
        detGrp.Children.Add(_retouch);

        var effGrp = CreateGroup("效果");
        AddDescriptorSlider(effGrp, "vignette");
        AddDescriptorSlider(effGrp, "vignetteStart");
        var hal = AddDescriptorSlider(effGrp, "halation");
        hal.ValueLiveChanged += v => _halationSubHost.Visibility = v > 0 ? Visibility.Visible : Visibility.Collapsed;
        AddDescriptorSlider(_halationSubHost, "halationThreshold");
        AddDescriptorSlider(_halationSubHost, "halationRadius");
        _halationSubHost.Visibility = Visibility.Collapsed;
        effGrp.Children.Add(_halationSubHost);

        var bokehGrp = CreateGroup("焦外散景");
        AddDescriptorSlider(bokehGrp, "bokehAmount");
        _autoDepth.Click += (_, _) => EditRequested?.Invoke(p => p.BokehAutoDepth = _autoDepth.IsChecked == true, true);
        bokehGrp.Children.Add(_autoDepth);
        foreach (string key in new[] { "bokehFocusDepth", "bokehFocusRange", "bokehHighlightBoost", "bokehCatEye" })
            AddDescriptorSlider(bokehGrp, key);
        _aperture.SelectionChanged += (_, _) =>
        {
            if (!_suppressEvents && _aperture.SelectedIndex is >= 0 and < 5)
            {
                int blades = BladeCounts[_aperture.SelectedIndex];
                EditRequested?.Invoke(p => p.BokehBlades = blades, true);
            }
        };
        bokehGrp.Children.Add(_aperture);
        _focusPicker.Click += (_, _) => FocusPickerToggled?.Invoke();
        bokehGrp.Children.Add(_focusPicker);
        _depthOverlay.Click += (_, _) => DepthOverlayToggled?.Invoke();
        bokehGrp.Children.Add(_depthOverlay);

        var lensGrp = CreateGroup("镜头校正");
        _rawLensToggle.Toggled += (_, _) => { if (!_suppressEvents) EditRequested?.Invoke(p => p.RawEmbeddedLensCorrection = _rawLensToggle.IsOn, true); };
        _lensConfigBtn.Click += (_, _) => LensConfigDialogRequested?.Invoke();
        lensGrp.Children.Add(_rawLensToggle);
        lensGrp.Children.Add(_lensConfigBtn);
        lensGrp.Children.Add(_lensStatusText);

        var lensBtns = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        _lensCompareBtn.Click += (_, _) => LensCompareToggled?.Invoke(_lensCompareBtn.IsChecked == true);
        _lensGridBtn.Click += (_, _) => LensGridToggled?.Invoke(_lensGridBtn.IsChecked == true);
        lensBtns.Children.Add(_lensCompareBtn);
        lensBtns.Children.Add(_lensGridBtn);
        _lensSubControls.Children.Add(lensBtns);

        _lensEnableToggle.Toggled += (_, _) => MutateLens(c => c.Enabled = _lensEnableToggle.IsOn);
        _lensDistToggle.Toggled += (_, _) => MutateLens(c => c.CorrectDistortion = _lensDistToggle.IsOn);
        _lensTcaToggle.Toggled += (_, _) => MutateLens(c => c.CorrectTCA = _lensTcaToggle.IsOn);
        _lensVigToggle.Toggled += (_, _) => MutateLens(c => c.CorrectVignetting = _lensVigToggle.IsOn);
        _lensCropToggle.Toggled += (_, _) => MutateLens(c => c.AutoCrop = _lensCropToggle.IsOn);
        _lensRemoveBtn.Click += (_, _) => EditRequested?.Invoke(p => p.LensCorrection = null, true);

        _lensSubControls.Children.Add(_lensEnableToggle);
        _lensSubControls.Children.Add(_lensDistToggle);
        _lensSubControls.Children.Add(_lensTcaToggle);
        _lensSubControls.Children.Add(_lensVigToggle);
        _lensSubControls.Children.Add(_lensCropToggle);
        _lensSubControls.Children.Add(_lensRemoveBtn);
        lensGrp.Children.Add(_lensSubControls);

        AddDescriptorSlider(lensGrp, "caAmount");
        AddDescriptorSlider(lensGrp, "purpleFringe");

        // --- Geometry (v4.8.0+ redesigned: LevelRuler + Aspect Ratio Grid + Guided Upright) ---
        var geomGrp = CreateGroup("变换与裁剪");
        var topGeom = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, Margin = new Thickness(0, 0, 0, 4) };
        _enterCropBtn.Click += (_, _) => ToggleCropModeRequested?.Invoke();
        _autoStraightenBtn.Click += (_, _) => AutoStraightenRequested?.Invoke();
        topGeom.Children.Add(_enterCropBtn);
        topGeom.Children.Add(_autoStraightenBtn);
        geomGrp.Children.Add(topGeom);

        var rotRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, Margin = new Thickness(0, 0, 0, 6) };
        _rotLeftBtn.Click += (_, _) => CropRotateRequested?.Invoke(270);
        _rotRightBtn.Click += (_, _) => CropRotateRequested?.Invoke(90);
        _flipBtn.Click += (_, _) => CropFlipRequested?.Invoke();
        _geomResetBtn.Click += (_, _) => GroupResetRequested?.Invoke("变换与裁剪");
        rotRow.Children.Add(_rotLeftBtn);
        rotRow.Children.Add(_rotRightBtn);
        rotRow.Children.Add(_flipBtn);
        rotRow.Children.Add(_geomResetBtn);
        geomGrp.Children.Add(rotRow);

        // Precision sliding level ruler (-45° .. +45°)
        _levelRuler.AngleChanged += (deg, commit) => StraightenAngleChanged?.Invoke(deg, commit);
        _levelRuler.DragStateChanged += dragging => LevelDragStateChanged?.Invoke(dragging);
        _levelRuler.StraightenLineToolToggled += on => StraightenLineToolToggled?.Invoke(on);
        _levelRuler.AutoStraightenRequested += () => AutoStraightenRequested?.Invoke();
        _levelRuler.ConstrainRotateToggled += on => ConstrainRotateToggled?.Invoke(on);
        geomGrp.Children.Add(_levelRuler);

        geomGrp.Children.Add(new Border { Height = 0.8, Background = new SolidColorBrush(Color.FromArgb(40, 128, 128, 128)), Margin = new Thickness(0, 6, 0, 6) });

        // Aspect Ratio Preset Grid + Flip/Lock + Live Pixel Readout
        var ratioHead = new Grid { ColumnSpacing = 4, Margin = new Thickness(0, 0, 0, 4) };
        ratioHead.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        ratioHead.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        ratioHead.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        ratioHead.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        _cropDimsText.HorizontalAlignment = HorizontalAlignment.Right;
        _cropFlipAspectBtn.Click += (_, _) => CropAspectFlipRequested?.Invoke();
        _cropLockAspectBtn.Click += (_, _) => { if (!_suppressEvents) CropAspectLockToggled?.Invoke(_cropLockAspectBtn.IsChecked == true); };
        Grid.SetColumn(_cropRatioHeaderText, 0);
        Grid.SetColumn(_cropDimsText, 1);
        Grid.SetColumn(_cropFlipAspectBtn, 2);
        Grid.SetColumn(_cropLockAspectBtn, 3);
        ratioHead.Children.Add(_cropRatioHeaderText);
        ratioHead.Children.Add(_cropDimsText);
        ratioHead.Children.Add(_cropFlipAspectBtn);
        ratioHead.Children.Add(_cropLockAspectBtn);
        geomGrp.Children.Add(ratioHead);

        var aspectGrid = new Grid { ColumnSpacing = 3, RowSpacing = 3, Margin = new Thickness(0, 0, 0, 4) };
        for (int c = 0; c < 4; c++) aspectGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        aspectGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        aspectGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        for (int i = 0; i < CropGeometryMath.Presets.Length; i++)
        {
            var preset = CropGeometryMath.Presets[i];
            var tb = new ToggleButton
            {
                HorizontalAlignment = HorizontalAlignment.Stretch,
                FontSize = 10.5,
                Padding = new Thickness(2, 3, 2, 3),
                CornerRadius = new CornerRadius(5),
                Content = LocalizationService.Tr(preset.Label),
                Tag = preset.Id
            };
            tb.Click += (_, _) =>
            {
                if (_suppressEvents) return;
                CropAspectPresetRequested?.Invoke(preset.Id, preset.Ratio);
            };
            Grid.SetRow(tb, i / 4);
            Grid.SetColumn(tb, i % 4);
            aspectGrid.Children.Add(tb);
            _aspectPresetBtns[preset.Id] = tb;
        }
        geomGrp.Children.Add(aspectGrid);

        geomGrp.Children.Add(new Border { Height = 0.8, Background = new SolidColorBrush(Color.FromArgb(40, 128, 128, 128)), Margin = new Thickness(0, 6, 0, 6) });

        // Guided Upright (2-4 interactive perspective guides)
        var upHead = new Grid { ColumnSpacing = 4, Margin = new Thickness(0, 0, 0, 4) };
        upHead.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        upHead.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(_uprightHeaderText, 0);
        Grid.SetColumn(_uprightCountText, 1);
        upHead.Children.Add(_uprightHeaderText);
        upHead.Children.Add(_uprightCountText);
        geomGrp.Children.Add(upHead);

        var upRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, Margin = new Thickness(0, 0, 0, 3) };
        _uprightDrawBtn.Click += (_, _) => { if (!_suppressEvents) UprightGuideModeToggled?.Invoke(_uprightDrawBtn.IsChecked == true); };
        _uprightClearBtn.Click += (_, _) => EditRequested?.Invoke(p => p.UprightGuides.Clear(), true);
        upRow.Children.Add(_uprightDrawBtn);
        upRow.Children.Add(_uprightClearBtn);
        geomGrp.Children.Add(upRow);

        _uprightConstrainChk.Click += (_, _) => { if (!_suppressEvents) EditRequested?.Invoke(p => p.UprightConstrainCrop = _uprightConstrainChk.IsChecked == true, true); };
        geomGrp.Children.Add(_uprightConstrainChk);
        geomGrp.Children.Add(_uprightActiveHint);

        _perspAutoToggle.Toggled += (_, _) =>
        {
            if (_suppressEvents) return;
            bool on = _perspAutoToggle.IsOn;
            _manualPerspHost.Visibility = (on || _params.UprightGuides.Count >= 2) ? Visibility.Collapsed : Visibility.Visible;
            EditRequested?.Invoke(p => p.PerspectiveAuto = on, true);
        };
        geomGrp.Children.Add(_perspAutoToggle);
        AddDescriptorSlider(_manualPerspHost, "perspectiveV");
        AddDescriptorSlider(_manualPerspHost, "perspectiveH");
        geomGrp.Children.Add(_manualPerspHost);

        var maskGrp = CreateGroup("局部调整（蒙版）");
        _localMasks.EditRequested += (apply, commit) => EditRequested?.Invoke(apply, commit);
        maskGrp.Children.Add(_localMasks);
    }

    private void MutateLens(Action<LensCorrection> mutate)
    {
        if (_suppressEvents) return;
        EditRequested?.Invoke(p => { if (p.LensCorrection != null) mutate(p.LensCorrection); }, true);
    }

    private static PrimaryAdj GetPrimary(EditParams p, int idx) => idx switch
    {
        1 => p.PrimGreen, 2 => p.PrimBlue, _ => p.PrimRed
    };

    private void ApplyCurve(int ch, ToneCurve c, bool commit)
    {
        EditRequested?.Invoke(p =>
        {
            switch (ch)
            {
                case 1: p.LumaCurve = c; break;
                case 2: p.CurveR = c; break;
                case 3: p.CurveG = c; break;
                case 4: p.CurveB = c; break;
                default: p.Curve = c; break;
            }
        }, commit);
    }

    private void ApplyGrade(int band, ColorGrade g, bool commit)
    {
        EditRequested?.Invoke(p =>
        {
            switch (band)
            {
                case 0: p.GradeShadow = g; break;
                case 2: p.GradeHigh = g; break;
                default: p.GradeMid = g; break;
            }
        }, commit);
    }

    public void BindState(EditParams p, bool showBefore, bool cropMode, bool wbPicker, bool pcPicker,
        Guid? activePointColorId, bool lensCompare, bool lensGrid, bool autoToneActive, string autoScene, double autoStrength, bool hasPhoto, bool hasEmbeddedDepth,
        bool isRaw = false, int sourceW = 0, int sourceH = 0, bool straightenLineMode = false, bool uprightGuideMode = false,
        bool constrainRotateCrop = true, string cropAspectPresetId = "free", bool cropAspectLocked = false)
    {
        _hasEmbeddedDepth = hasEmbeddedDepth;
        _params = p.Clone();
        _suppressEvents = true;
        try
        {
            _histHeaderLeft.Text = LocalizationService.Tr(showBefore ? "原图" : cropMode ? "裁剪参考" : "调整后");
            _wbPickerBtn.IsChecked = wbPicker;

            foreach (var d in ParameterDescriptor.All)
            {
                if (_sliders.TryGetValue(d.Id, out var row))
                    row.SetValue(d.Get(p));
            }

            _hdrToggle.IsOn = p.HdrMode;
            _sliders["hdrLimit"].Visibility = p.HdrMode ? Visibility.Visible : Visibility.Collapsed;

            _monoToggle.IsOn = p.Mono;
            _monoSlidersHost.Visibility = p.Mono ? Visibility.Visible : Visibility.Collapsed;

            _halationSubHost.Visibility = p.Halation > 0 ? Visibility.Visible : Visibility.Collapsed;
            _sliders["aiDenoiseDetail"].Visibility = p.AiDenoise > 0 ? Visibility.Visible : Visibility.Collapsed;
            _superResToggle.IsOn = p.SuperResolution;

            _focusPicker.IsEnabled = hasPhoto && !cropMode && !showBefore &&
                (p.BokehAutoDepth || p.Masks.Any(m => m.Enabled && m.Kind == MaskKind.Depth) || _hasEmbeddedDepth);
            if (!_focusPicker.IsEnabled) IsPickingFocus = false;
            _autoDepth.IsChecked = p.BokehAutoDepth;
            _aperture.SelectedIndex = Array.IndexOf(BladeCounts, p.BokehBlades);

            // Geometry: LevelRuler, Aspect Ratio Presets, Guided Upright
            _levelRuler.BindState(p.Straighten, straightenLineMode, constrainRotateCrop);
            _cropLockAspectBtn.IsChecked = cropAspectLocked;
            _cropFlipAspectBtn.IsEnabled = cropAspectPresetId != "free";
            foreach (var (pid, btn) in _aspectPresetBtns)
                btn.IsChecked = pid == cropAspectPresetId;
            if (hasPhoto && sourceW > 0 && sourceH > 0)
            {
                var (pw, ph) = CropGeometryMath.PreStraightenSize(sourceW, sourceH, p.Rotation);
                int cw = Math.Max(1, (int)Math.Round(pw * p.CropW));
                int ch = Math.Max(1, (int)Math.Round(ph * p.CropH));
                _cropDimsText.Text = $"{cw} × {ch} px";
            }
            else
            {
                _cropDimsText.Text = string.Empty;
            }

            bool hasActiveUpright = p.UprightGuides.Count >= 2;
            _uprightDrawBtn.IsChecked = uprightGuideMode;
            _uprightDrawBtn.Content = LocalizationService.Tr(uprightGuideMode ? "绘制参考线中" : "绘制参考线");
            _uprightCountText.Text = $"{p.UprightGuides.Count}/4";
            _uprightClearBtn.IsEnabled = p.UprightGuides.Count > 0;
            _uprightConstrainChk.IsChecked = p.UprightConstrainCrop;
            _uprightActiveHint.Visibility = hasActiveUpright ? Visibility.Visible : Visibility.Collapsed;
            _perspAutoToggle.IsOn = p.PerspectiveAuto;
            _perspAutoToggle.IsEnabled = !hasActiveUpright;
            _manualPerspHost.Visibility = (p.PerspectiveAuto || hasActiveUpright) ? Visibility.Collapsed : Visibility.Visible;

            // Camera DCP Profile & LibRaw Highlight Mode
            int dcpSel = 0;
            for (int i = 0; i < _dcpCombo.Items.Count; i++)
            {
                if (_dcpCombo.Items[i] is ComboBoxItem ci && ci.Tag as string == p.CameraProfileName)
                {
                    dcpSel = i;
                    break;
                }
            }
            if (_dcpCombo.Items.Count > 0) _dcpCombo.SelectedIndex = dcpSel;
            if (_dcpAmountRow != null) _dcpAmountRow.Visibility = string.IsNullOrEmpty(p.CameraProfileName) ? Visibility.Collapsed : Visibility.Visible;
            _rawDecodeHost.Visibility = isRaw ? Visibility.Visible : Visibility.Collapsed;
            int hlIdx = Array.IndexOf(LibRawHighlightModes, p.LibRawHighlightMode);
            _rawHighlightCombo.SelectedIndex = hlIdx >= 0 ? hlIdx : 3;

            // FilmPrint + CLUT Highlight Protect
            for (int i = 0; i < _filmPrintCombo.Items.Count; i++)
            {
                if (_filmPrintCombo.Items[i] is ComboBoxItem ci && ci.Tag is FilmPrintPreset fp && fp == p.FilmPrintPreset)
                {
                    if (_filmPrintCombo.SelectedIndex != i) _filmPrintCombo.SelectedIndex = i;
                    break;
                }
            }
            _filmPrintSubtitleText.Visibility = p.FilmPrintPreset == FilmPrintPreset.None ? Visibility.Visible : Visibility.Collapsed;
            _filmPrintSlidersHost.Visibility = p.FilmPrintPreset != FilmPrintPreset.None ? Visibility.Visible : Visibility.Collapsed;
            _clutClearBtn.IsEnabled = !string.IsNullOrEmpty(p.ClutName);
            _clutHighlightProtectToggle.IsOn = p.ClutHighlightProtect;
            _clutHighlightProtectToggle.Visibility = string.IsNullOrEmpty(p.ClutName) ? Visibility.Collapsed : Visibility.Visible;
            UpdateClutMenuState();

            _undoAutoBtn.Visibility = autoToneActive ? Visibility.Visible : Visibility.Collapsed;
            _sceneRow.Visibility = autoToneActive ? Visibility.Visible : Visibility.Collapsed;
            _autoStrengthRow.Visibility = autoToneActive ? Visibility.Visible : Visibility.Collapsed;
            if (autoToneActive)
            {
                _autoStrengthRow.SetValue(autoStrength * 100.0);
                foreach (var item in _sceneCombo.Items.OfType<ComboBoxItem>())
                {
                    if ((string?)item.Tag == autoScene) { _sceneCombo.SelectedItem = item; break; }
                }
            }

            _retouch.Bind(p.RetouchSpots, hasPhoto);
            _curveEditor.BindParams(p);
            _colorWheel.BindParams(p);
            SyncHslSliders();
            SyncCalibSliders();
            _pointColorPane.Bind(p.PointColors, activePointColorId, pcPicker);

            _rawLensToggle.IsOn = p.RawEmbeddedLensCorrection;
            if (p.LensCorrection is { } lc)
            {
                _lensStatusText.Text = lc.Name;
                _lensSubControls.Visibility = Visibility.Visible;
                _lensCompareBtn.IsChecked = lensCompare;
                _lensGridBtn.IsChecked = lensGrid;
                _lensEnableToggle.IsOn = lc.Enabled;
                _lensDistToggle.IsOn = lc.CorrectDistortion;
                _lensDistToggle.IsEnabled = lc.Distortion != null;
                _lensTcaToggle.IsOn = lc.CorrectTCA;
                _lensTcaToggle.IsEnabled = lc.Tca != null;
                _lensVigToggle.IsOn = lc.CorrectVignetting;
                _lensVigToggle.IsEnabled = lc.Vignetting != null;
                _lensCropToggle.IsOn = lc.AutoCrop;
            }
            else
            {
                _lensStatusText.Text = LocalizationService.Tr("选择或导入配置，校正畸变、暗角和色差。");
                _lensSubControls.Visibility = Visibility.Collapsed;
            }

            foreach (var (title, grp) in _groups)
            {
                bool mod = ParameterGroupSchema.IsModified(title, p);
                grp.Dot.Visibility = mod ? Visibility.Visible : Visibility.Collapsed;
                grp.ResetBtn.IsEnabled = mod;
                grp.ResetBtn.Opacity = mod ? 1.0 : 0.35;
            }
        }
        finally
        {
            _suppressEvents = false;
        }
    }

    public void SetQuickColorMatchReference(string? path, bool isLockedReference = false)
    {
        if (isLockedReference) _cmLockedRefPath = path;
        else _cmExternalRefPath = path;
        SyncColorMatchRefUi();
    }

    public void SetQuickColorMatchResult(double initialDeltaE, double finalDeltaE, double elapsedMs, IReadOnlyList<double[]> palette)
    {
        _cmPaletteBar.Children.Clear();
        foreach (var sw in palette)
        {
            if (sw.Length < 3) continue;
            byte cr = (byte)Math.Clamp(Math.Round(sw[0] * 255), 0, 255);
            byte cg = (byte)Math.Clamp(Math.Round(sw[1] * 255), 0, 255);
            byte cb = (byte)Math.Clamp(Math.Round(sw[2] * 255), 0, 255);
            _cmPaletteBar.Children.Add(new Border
            {
                Width = 24,
                Height = 10,
                CornerRadius = new CornerRadius(3),
                Background = new SolidColorBrush(Color.FromArgb(255, cr, cg, cb))
            });
        }
        _cmPaletteBar.Visibility = _cmPaletteBar.Children.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        _cmDeltaText.Text = $"ΔE {initialDeltaE:F1} → {finalDeltaE:F1} ({elapsedMs:F0} ms)";
        _cmDeltaText.Visibility = Visibility.Visible;
    }

    private void SyncColorMatchRefUi()
    {
        var active = _cmExternalRefPath ?? _cmLockedRefPath;
        _cmRefText.Text = string.IsNullOrEmpty(active)
            ? LocalizationService.Tr("未选参考图（默认用参考视图锁定图）")
            : System.IO.Path.GetFileName(active);
        _cmApplyBtn.IsEnabled = !string.IsNullOrEmpty(active);
    }

    public void SetAvailableDcpProfiles(IReadOnlyList<(string id, string name, string subtitle, bool isDcp)> profiles)
    {
        _dcpProfiles = profiles.ToList();
        RebuildDcpDropdown();
    }

    private void RebuildDcpDropdown()
    {
        bool prev = _suppressEvents;
        _suppressEvents = true;
        try
        {
            _dcpCombo.Items.Clear();
            var list = _dcpProfiles.Count > 0 ? _dcpProfiles : new List<(string id, string name, string subtitle, bool isDcp)>
            {
                ("", "默认（标准）", "", false),
                ("__flat__", "中性线性（Flat）", "", false),
                ("__vivid__", "鲜艳风光（Vivid）", "", false),
                ("__portrait__", "人像柔和（Portrait）", "", false)
            };
            int sel = 0;
            for (int i = 0; i < list.Count; i++)
            {
                var p = list[i];
                string label = p.isDcp ? $"{p.name} [DCP]" : LocalizationService.Tr(p.name);
                _dcpCombo.Items.Add(new ComboBoxItem { Content = label, Tag = p.id });
                if (p.id == _params.CameraProfileName) sel = i;
            }
            if (_dcpCombo.Items.Count > 0) _dcpCombo.SelectedIndex = sel;
        }
        finally { _suppressEvents = prev; }
    }

    public void SetAutoToneConfidence(double confidence)
    {
        if (confidence > 0.01)
        {
            _sceneConfidenceText.Text = $"{(int)Math.Round(Math.Clamp(confidence, 0, 1) * 100)}%";
            _sceneConfidenceText.Visibility = Visibility.Visible;
        }
        else
        {
            _sceneConfidenceText.Visibility = Visibility.Collapsed;
        }
    }

    public void SetAvailableCluts(IReadOnlyList<string> names)
    {
        _allCluts = names.ToList();
        _localMasks.SetAvailableCluts(_allCluts);
        UpdateClutMenuState();
    }

    private void UpdateClutMenuState()
    {
        var q = _clutSearch.Text.Trim();
        var shown = string.IsNullOrEmpty(q)
            ? _allCluts
            : _allCluts.Where(n => n.Contains(q, StringComparison.OrdinalIgnoreCase)).ToList();

        _clutMenuBtn.UpdateState(
            _params.ClutName,
            shown,
            flatList: !string.IsNullOrEmpty(q),
            emptyPlaceholder: "选择胶片…",
            noneTitle: "无（不使用 LUT）");

        _clutCountText.Text = _allCluts.Count == 0
            ? LocalizationService.Tr("暂无胶片 LUT，可添加 HALD 或 cube 文件后刷新")
            : shown.Count == 0
                ? LocalizationService.Tr("没有匹配的胶片")
                : string.Format(LocalizationService.Tr("共 {0} 个可用 · 搜索结果 {1} 个"), _allCluts.Count, shown.Count);
    }

    private void SyncHslSliders()
    {
        bool prev = _suppressEvents;
        _suppressEvents = true;
        var b = _params.Hsl[_hslBand];
        _hslHue.SetValue(b.Hue);
        _hslSat.SetValue(b.Sat);
        _hslLum.SetValue(b.Lum);
        _suppressEvents = prev;
    }

    private void SyncCalibSliders()
    {
        bool prev = _suppressEvents;
        _suppressEvents = true;
        var pr = GetPrimary(_params, _calibBand);
        _calibHue.SetValue(pr.Hue);
        _calibSat.SetValue(pr.Sat);
        _suppressEvents = prev;
    }

    public void RefreshText()
    {
        _aiBtnLabel.Text = LocalizationService.Tr("AI 修图");
        _presetsBtnLabel.Text = LocalizationService.Tr("预设");
        ToolTipService.SetToolTip(_resetAllBtn, LocalizationService.Tr("恢复所有默认参数"));
        ToolTipService.SetToolTip(_infoBtn, LocalizationService.Tr("照片信息"));

        foreach (var (cat, btn) in _catButtons)
        {
            if (btn.Content is StackPanel sp && sp.Children.Count >= 2 && sp.Children[1] is TextBlock tb)
                tb.Text = cat.LocalizedTitle();
            ToolTipService.SetToolTip(btn, LocalizationService.Tr(cat.Label()));
        }

        foreach (var (title, grp) in _groups)
        {
            grp.Title.Text = LocalizationService.Tr(title);
            ToolTipService.SetToolTip(grp.ResetBtn, LocalizationService.Tr("复位" + title));
        }

        foreach (var row in _sliders.Values) row.RefreshText();

        _autoBtnLabel.Text = LocalizationService.Tr("自动");
        _autoStrengthRow.RefreshText();
        var sceneLabels = new Dictionary<string, string>
        {
            ["portrait"] = "人像", ["landscape"] = "风景", ["night"] = "夜景",
            ["snow"] = "雪景", ["document"] = "文档", ["other"] = "通用"
        };
        foreach (var item in _sceneCombo.Items.OfType<ComboBoxItem>())
        {
            if (item.Tag is string code && sceneLabels.TryGetValue(code, out var lbl))
                item.Content = LocalizationService.Tr(lbl);
        }
        _hdrToggle.Header = LocalizationService.Tr("HDR（压高光、拉暗部）");
        _monoToggle.Header = LocalizationService.Tr("转为黑白");
        _hslClearBtn.Content = LocalizationService.Tr("清空 HSL");
        _calibResetBtn.Content = LocalizationService.Tr("全部复位");
        _clutSearch.PlaceholderText = LocalizationService.Tr("搜索胶片…");
        _clutImportBtn.Content = LocalizationService.Tr("导入…");
        ToolTipService.SetToolTip(_clutImportBtn, LocalizationService.Tr("从磁盘导入外部 .cube / HALD LUT 到「我的LUT/已导入」并立即应用"));
        _clutClearBtn.Content = LocalizationService.Tr("清除");
        _clutRefreshBtn.Content = LocalizationService.Tr("刷新");
        _filmPrintTitleText.Text = LocalizationService.Tr("胶片显影");
        _filmPrintSubtitleText.Text = LocalizationService.Tr("物理对数显影 + DIR 抑色 + OKLCH 色域保护");
        _clutHighlightProtectToggle.Header = LocalizationService.Tr("高光宽容度保护");
        ToolTipService.SetToolTip(_clutHighlightProtectToggle, LocalizationService.Tr("进入 .cube / HALD LUT 前平滑压缩 >1.0 线性高光，避免 RAW 亮部截断发死"));
        _clutMenuBtn.RefreshText();
        _superResToggle.Header = LocalizationService.Tr("AI 2x 超分辨率");
        _superResHintText.Text = LocalizationService.Tr("导出时 2× 超分辨率放大（有 Real-ESRGAN 模型优先用模型，否则 Lanczos + 锐化）");
        _dcpHeaderText.Text = LocalizationService.Tr("相机配置文件 (DCP)");
        _dcpImportBtn.Content = LocalizationService.Tr("导入 .dcp…");
        _rawHighlightLabel.Text = LocalizationService.Tr("RAW 高光恢复（LibRaw）");

        bool prevSup = _suppressEvents;
        _suppressEvents = true;
        try
        {
            _filmPrintCombo.Items.Clear();
            foreach (FilmPrintPreset fp in Enum.GetValues<FilmPrintPreset>())
                _filmPrintCombo.Items.Add(new ComboBoxItem { Content = LocalizationService.Tr(fp.Label()), Tag = fp });
            _filmPrintCombo.SelectedIndex = (int)_params.FilmPrintPreset;

            _rawHighlightCombo.Items.Clear();
            _rawHighlightCombo.Items.Add(LocalizationService.Tr("裁剪 (0 · Clip)"));
            _rawHighlightCombo.Items.Add(LocalizationService.Tr("保留无裁 (1 · Unclip)"));
            _rawHighlightCombo.Items.Add(LocalizationService.Tr("混合恢复 (2 · Blend)"));
            _rawHighlightCombo.Items.Add(LocalizationService.Tr("色彩重建 (5 · Rebuild，推荐)"));
            int hlIdx = Array.IndexOf(LibRawHighlightModes, _params.LibRawHighlightMode);
            _rawHighlightCombo.SelectedIndex = hlIdx >= 0 ? hlIdx : 3;

            RebuildDcpDropdown();
            UpdateClutMenuState();
        }
        finally { _suppressEvents = prevSup; }

        _cropRatioHeaderText.Text = LocalizationService.Tr("画面比例");
        _cropLockAspectBtn.Content = LocalizationService.Tr("锁定");
        ToolTipService.SetToolTip(_cropFlipAspectBtn, LocalizationService.Tr("横竖互换比例"));
        foreach (var preset in CropGeometryMath.Presets)
        {
            if (_aspectPresetBtns.TryGetValue(preset.Id, out var btn))
                btn.Content = LocalizationService.Tr(preset.Label);
        }
        _uprightHeaderText.Text = LocalizationService.Tr("参考线透视校正 (Guided Upright)");
        _uprightDrawBtn.Content = LocalizationService.Tr(_uprightDrawBtn.IsChecked == true ? "绘制参考线中" : "绘制参考线");
        _uprightClearBtn.Content = LocalizationService.Tr("清除");
        _uprightConstrainChk.Content = LocalizationService.Tr("防黑边自动裁切");
        _uprightActiveHint.Text = LocalizationService.Tr("已启用参考线透视校正（优先于手动垂直/水平滑块）");
        _levelRuler.RefreshText();
        _autoDepth.Content = LocalizationService.Tr("自动单目深度估计");
        _focusPicker.Content = LocalizationService.Tr("点击画布对焦");
        _depthOverlay.Content = LocalizationService.Tr("深度图");
        _aperture.Header = LocalizationService.Tr("光圈叶片");
        int selectedBlade = _aperture.SelectedIndex;
        bool previous = _suppressEvents;
        _suppressEvents = true;
        _aperture.ItemsSource = BladeCounts.Select(n => n == 0 ? LocalizationService.Tr("圆形") : n.ToString()).ToArray();
        _aperture.SelectedIndex = selectedBlade;
        _suppressEvents = previous;
        _rawLensToggle.Header = LocalizationService.Tr("内置 RAW 镜头校正");
        _lensConfigBtn.Content = LocalizationService.Tr("镜头配置与导入…");
        _lensCompareBtn.Content = LocalizationService.Tr("校正前后");
        _lensGridBtn.Content = LocalizationService.Tr("网格");
        _lensEnableToggle.Header = LocalizationService.Tr("启用配置校正");
        _lensDistToggle.Header = LocalizationService.Tr("畸变校正");
        _lensTcaToggle.Header = LocalizationService.Tr("横向色差校正");
        _lensVigToggle.Header = LocalizationService.Tr("暗角补偿");
        _lensCropToggle.Header = LocalizationService.Tr("自动裁边");
        _lensRemoveBtn.Content = LocalizationService.Tr("移除镜头配置");

        _enterCropBtn.Content = LocalizationService.Tr("裁剪");
        _autoStraightenBtn.Content = LocalizationService.Tr("自动水平");
        _geomResetBtn.Content = LocalizationService.Tr("复位");
        _perspAutoToggle.Header = LocalizationService.Tr("自动透视（检测四边形）");

        string[] hslShort = { "红", "橙", "黄", "绿", "青", "蓝", "紫", "洋红" };
        for (int i = 0; i < 8; i++) _hslTabs[i].Content = LocalizationService.Tr(hslShort[i]);

        string[] calShort = { "红原色", "绿原色", "蓝原色" };
        for (int i = 0; i < 3; i++) _calibTabs[i].Content = LocalizationService.Tr(calShort[i]);

        _hslHue.RefreshText(); _hslSat.RefreshText(); _hslLum.RefreshText();
        _calibHue.RefreshText(); _calibSat.RefreshText();

        _localMasks.RefreshText();
        _retouch.RefreshText();

        _curveEditor.RefreshText();
        _colorWheel.RefreshText();
        _pointColorPane.RefreshText();

        _cmTitleText.Text = LocalizationService.Tr("参考图智能对色");
        _cmWorkbenchBtn.Content = LocalizationService.Tr("工作台…");
        _cmPickRefBtn.Content = LocalizationService.Tr("选图…");
        _cmProtectSkinChk.Content = LocalizationService.Tr("保护肤色自然感");
        _cmStrengthRow.RefreshText();
        _cmApplyBtn.Content = LocalizationService.Tr("匹配参考色调（全可微调）");
        SyncColorMatchRefUi();
    }
}
