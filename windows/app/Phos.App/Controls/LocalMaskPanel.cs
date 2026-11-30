using Microsoft.UI;
using Microsoft.UI.Text;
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
using System.IO;
using System.Linq;
using Windows.Foundation;
using Windows.UI;

namespace Phos.App.Controls;

/// <summary>
/// Full 1:1 WinUI 3 restoration of macOS MaskPane + MaskEditingControls + MaskAdvancedControls + MaskLocalExtraControls.
/// CRITICAL STABILITY GUARANTEE: All SliderRow controls live inside a single persistent detail host
/// (_detailHost / _compDetailHost) and are updated in-place via SetValue(); dragging any slider NEVER
/// destroys or recreates the visual tree.
/// </summary>
public sealed class LocalMaskPanel : StackPanel
{
    private static readonly MaskKind[] AllKinds =
    [
        MaskKind.Linear, MaskKind.Radial, MaskKind.Brush, MaskKind.ColorRange, MaskKind.LuminanceRange,
        MaskKind.Subject, MaskKind.Person, MaskKind.Foreground, MaskKind.Sky, MaskKind.Background,
        MaskKind.FaceSkin, MaskKind.BodySkin, MaskKind.Eyes, MaskKind.Eyebrows,
        MaskKind.Lips, MaskKind.Teeth, MaskKind.Hair, MaskKind.Clothes,
        MaskKind.Depth
    ];

    private static readonly MaskKind[] CombinableKinds =
    [
        MaskKind.Linear, MaskKind.Radial, MaskKind.Brush, MaskKind.LuminanceRange, MaskKind.ColorRange,
        MaskKind.Sky, MaskKind.Background, MaskKind.Subject, MaskKind.Person, MaskKind.Foreground,
        MaskKind.FaceSkin, MaskKind.BodySkin, MaskKind.Eyes, MaskKind.Eyebrows,
        MaskKind.Lips, MaskKind.Teeth, MaskKind.Hair, MaskKind.Clothes
    ];

    private static readonly (string Name, double[][]? Pts)[] LocalCurvePresets =
    [
        ("线性（无）", null),
        ("柔和 S 曲线", [[0, 0], [0.25, 0.21], [0.75, 0.79], [1, 1]]),
        ("胶片褪色", [[0, 0.06], [0.25, 0.27], [0.75, 0.78], [1, 0.96]]),
        ("提亮中灰", [[0, 0], [0.5, 0.58], [1, 1]]),
        ("压暗高光", [[0, 0], [0.6, 0.56], [1, 0.90]])
    ];

    // Top bar & contextual hint
    private readonly Button _addMaskBtn;
    private readonly TextBlock _addMaskLabel = new() { FontSize = 11, FontWeight = FontWeights.Medium };
    private readonly MenuFlyout _addMaskFlyout = new();
    private readonly ToggleButton _toggleOverlayBtn;
    private readonly TextBlock _hintText = new() { FontSize = 9.5, Opacity = 0.72, TextWrapping = TextWrapping.Wrap };
    private readonly StackPanel _cardsHost = new() { Spacing = 6 };

    // Single persistent detail host attached inside the selected mask card
    private readonly StackPanel _detailHost = new() { Spacing = 6, Margin = new Thickness(0, 4, 0, 0) };
    private readonly Button _renameBtn = new() { FontSize = 10.5, Padding = new Thickness(7, 2, 7, 2), CornerRadius = new CornerRadius(5) };
    private readonly Button _resetAdjBtn = new() { FontSize = 10.5, Padding = new Thickness(7, 2, 7, 2), CornerRadius = new CornerRadius(5) };

    // MaskEditingControls (persistent)
    private readonly CheckBox _showOverlayChk = new() { FontSize = 11, MinWidth = 0 };
    private readonly ToggleButton _toolPosBtn = new() { Padding = new Thickness(7, 3, 7, 3), CornerRadius = new CornerRadius(5) };
    private readonly ToggleButton _toolPaintBtn = new() { Padding = new Thickness(7, 3, 7, 3), CornerRadius = new CornerRadius(5) };
    private readonly ToggleButton _toolEraseBtn = new() { Padding = new Thickness(7, 3, 7, 3), CornerRadius = new CornerRadius(5) };
    private readonly StackPanel _toolBrushHost = new() { Spacing = 2, Visibility = Visibility.Collapsed };
    private readonly SliderRow _toolBrushRadius = new("maskToolRadius", "笔刷", 0.005, 0.3, 0.05, "", 3, 0.005);
    private readonly SliderRow _toolBrushFeather = new("maskToolFeather", "软边", 0, 1, 0.5, "", 2, 0.01);
    private readonly CheckBox _toolAutoMaskChk = new() { FontSize = 11 };

    // MaskAdvancedControls (persistent)
    private readonly CheckBox _refineEdgesChk = new() { FontSize = 11, Visibility = Visibility.Collapsed };
    private readonly Grid _skyModelRow = new() { ColumnSpacing = 4, Visibility = Visibility.Collapsed };
    private readonly FontIcon _skyModelIcon = new() { FontFamily = new FontFamily("Segoe Fluent Icons"), Glyph = "\uE950", FontSize = 11, VerticalAlignment = VerticalAlignment.Center };
    private readonly TextBlock _skyModelText = new() { FontSize = 9.5, Opacity = 0.78, VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis };
    private readonly Button _skyRemoveBtn = new() { FontSize = 10, Padding = new Thickness(6, 2, 6, 2), CornerRadius = new CornerRadius(4), Visibility = Visibility.Collapsed };
    private readonly Button _skyImportBtn = new() { FontSize = 10, Padding = new Thickness(6, 2, 6, 2), CornerRadius = new CornerRadius(4) };
    private readonly TextBlock _boolTitleText = new() { FontSize = 10, FontWeight = FontWeights.SemiBold, Opacity = 0.75, VerticalAlignment = VerticalAlignment.Center };
    private readonly Button _boolAddBtn = new() { FontSize = 10.5, Padding = new Thickness(6, 2, 6, 2), CornerRadius = new CornerRadius(5) };
    private readonly Button _boolSubBtn = new() { FontSize = 10.5, Padding = new Thickness(6, 2, 6, 2), CornerRadius = new CornerRadius(5) };
    private readonly Button _boolIntBtn = new() { FontSize = 10.5, Padding = new Thickness(6, 2, 6, 2), CornerRadius = new CornerRadius(5) };
    private readonly StackPanel _componentsHost = new() { Spacing = 4 };

    // Single persistent component detail host attached inside selected component card
    private readonly StackPanel _compDetailHost = new() { Spacing = 3, Margin = new Thickness(0, 4, 0, 0) };
    private readonly TextBlock _compLinearHint = new() { FontSize = 9.5, Opacity = 0.72, TextWrapping = TextWrapping.Wrap, Visibility = Visibility.Collapsed };
    private readonly SliderRow _compRx = new("compRx", "横半径", 0.05, 1.5, 0.3, "", 2, 0.01);
    private readonly SliderRow _compRy = new("compRy", "纵半径", 0.05, 1.5, 0.3, "", 2, 0.01);
    private readonly SliderRow _compRot = new("compRot", "旋转", -180, 180, 0, "°", 0, 1);
    private readonly SliderRow _compFeather = new("compFeather", "羽化", 0, 1, 0.6, "", 2, 0.01);
    private readonly StackPanel _compColorRow = new() { Orientation = Orientation.Horizontal, Spacing = 6, Visibility = Visibility.Collapsed };
    private readonly Border _compColorSwatch = new() { Width = 24, Height = 15, CornerRadius = new CornerRadius(3), BorderThickness = new Thickness(0.8), BorderBrush = new SolidColorBrush(Color.FromArgb(90, 255, 255, 255)) };
    private readonly TextBlock _compColorHint = new() { FontSize = 9.5, Opacity = 0.72, VerticalAlignment = VerticalAlignment.Center };
    private readonly SliderRow _compTol = new("compTol", "容差", 0.02, 0.8, 0.25, "", 2, 0.01);
    private readonly SliderRow _compLumLow = new("compLumLow", "下限", 0, 1, 0, "", 2, 0.02);
    private readonly SliderRow _compLumHigh = new("compLumHigh", "上限", 0, 1, 0.55, "", 2, 0.02);
    private readonly SliderRow _compLumSoft = new("compLumSoft", "软边", 0.01, 0.5, 0.15, "", 2, 0.01);
    private readonly Grid _compBrushRow = new() { ColumnSpacing = 4, Visibility = Visibility.Collapsed };
    private readonly TextBlock _compBrushCountText = new() { FontSize = 9.5, Opacity = 0.72, VerticalAlignment = VerticalAlignment.Center };
    private readonly Button _compBrushClearBtn = new() { FontSize = 10, Padding = new Thickness(6, 2, 6, 2), CornerRadius = new CornerRadius(4) };
    private readonly SliderRow _compBrushRadius = new("compBrushRadius", "笔刷", 0.005, 0.3, 0.05, "", 3, 0.005);
    private readonly CheckBox _compAutoMaskChk = new() { FontSize = 10.5, Visibility = Visibility.Collapsed };
    private readonly Button _compRecomputeBtn = new() { FontSize = 10.5, Padding = new Thickness(8, 3, 8, 3), CornerRadius = new CornerRadius(5), Visibility = Visibility.Collapsed };

    // Base mask recompute + geometry controls (persistent)
    private readonly Button _recomputeAiBtn = new() { FontSize = 10.5, Padding = new Thickness(8, 3, 8, 3), CornerRadius = new CornerRadius(5), Visibility = Visibility.Collapsed };
    private readonly StackPanel _baseColorRow = new() { Orientation = Orientation.Horizontal, Spacing = 6, Visibility = Visibility.Collapsed };
    private readonly Border _baseColorSwatch = new() { Width = 30, Height = 18, CornerRadius = new CornerRadius(3), BorderThickness = new Thickness(1), BorderBrush = new SolidColorBrush(Color.FromArgb(90, 255, 255, 255)) };
    private readonly TextBlock _baseColorHint = new() { FontSize = 9.5, Opacity = 0.72, VerticalAlignment = VerticalAlignment.Center };
    private readonly SliderRow _baseTol = new("maskTol", "容差", 0.02, 0.8, 0.25, "", 2, 0.01);
    private readonly SliderRow _baseLumLow = new("maskLumLow", "下限", 0, 1, 0.2, "", 2, 0.01);
    private readonly SliderRow _baseLumHigh = new("maskLumHigh", "上限", 0, 1, 0.8, "", 2, 0.01);
    private readonly SliderRow _baseLumSoft = new("maskLumSoft", "软边", 0.01, 0.5, 0.15, "", 2, 0.01);
    private readonly SliderRow _baseBrushRadius = new("maskBaseBrushRadius", "笔刷", 0.005, 0.3, 0.05, "", 3, 0.005);
    private readonly SliderRow _baseRadialRx = new("maskRx", "横半径", 0.05, 1.5, 0.3, "", 2, 0.01);
    private readonly SliderRow _baseRadialRy = new("maskRy", "纵半径", 0.05, 1.5, 0.3, "", 2, 0.01);
    private readonly SliderRow _baseRadialRot = new("maskRot", "旋转", -180, 180, 0, "°", 0, 1);
    private readonly SliderRow _baseFeather = new("maskFeather", "蒙版羽化", 0, 1, 0.6, "", 2, 0.01);

    // Local adjustments (persistent, exact macOS 14 sliders)
    private readonly StackPanel _adjustmentsHost = new() { Spacing = 2 };
    private readonly Dictionary<string, SliderRow> _adjSliders = new();

    // MaskLocalExtraControls (persistent): HueShift, Local Curve, Local Point Color, Local LUT
    private readonly SliderRow _localHueShift = new("mask-hueShift", "色相偏移", -180, 180, 0, "°", 0, 1);
    private readonly TextBlock _localCurveTitle = new() { FontSize = 11, Opacity = 0.8, VerticalAlignment = VerticalAlignment.Center };
    private readonly Button _localCurvePresetBtn = new() { FontSize = 10.5, Padding = new Thickness(7, 2, 7, 2), CornerRadius = new CornerRadius(5) };
    private readonly MenuFlyout _localCurveFlyout = new();
    private readonly ToggleButton _localCurveExpandBtn = new() { Padding = new Thickness(6, 2, 6, 2), CornerRadius = new CornerRadius(5) };
    private readonly StackPanel _localCurveEditorHost = new() { Spacing = 4, Visibility = Visibility.Collapsed };
    private readonly Border _localCurveBorder;
    private readonly Canvas _localCurveCanvas = new() { Height = 144 };
    private readonly Button _localCurveResetBtn = new() { FontSize = 10, Padding = new Thickness(7, 2, 7, 2), CornerRadius = new CornerRadius(4), HorizontalAlignment = HorizontalAlignment.Right };
    private List<double[]> _localCurvePts = [[0.0, 0.0], [1.0, 1.0]];
    private int? _localCurveDragIdx;
    private DateTime _localCurveLastClick = DateTime.MinValue;
    private int _localCurveLastIdx = -1;

    private readonly TextBlock _localPcTitle = new() { FontSize = 11, Opacity = 0.8, VerticalAlignment = VerticalAlignment.Center };
    private readonly ToggleButton _localPcPickBtn = new() { FontSize = 10, Padding = new Thickness(7, 2, 7, 2), CornerRadius = new CornerRadius(5) };
    private readonly StackPanel _localPcDetailHost = new() { Spacing = 2, Visibility = Visibility.Collapsed };
    private readonly Ellipse _localPcSwatchDot = new() { Width = 14, Height = 14, StrokeThickness = 0.8, Stroke = new SolidColorBrush(Color.FromArgb(120, 255, 255, 255)) };
    private readonly CheckBox _localPcEnabledChk = new() { FontSize = 10.5, MinWidth = 0 };
    private readonly Button _localPcDeleteBtn = new() { Padding = new Thickness(5, 2, 5, 2), CornerRadius = new CornerRadius(4) };
    private readonly SliderRow _localPcHue = new("mask-pcHue", "色相偏移", -180, 180, 0, "°", 0, 1);
    private readonly SliderRow _localPcChroma = new("mask-pcChroma", "彩度偏移", -100, 100, 0);
    private readonly SliderRow _localPcLuma = new("mask-pcLuma", "明度偏移", -100, 100, 0);
    private readonly SliderRow _localPcRange = new("mask-pcRange", "总范围", 0.05, 1.0, 0.4, "", 2, 0.01);

    private readonly TextBlock _localLutTitle = new() { FontSize = 11, Opacity = 0.8, VerticalAlignment = VerticalAlignment.Center };
    private readonly ClutMenuButton _localLutMenu = new(compact: true, includeImport: false);
    private readonly SliderRow _localLutStrength = new("mask-lutStrength", "LUT 浓度", 0, 1, 1.0, "", 2, 0.05) { Visibility = Visibility.Collapsed };

    // Cached state
    private IReadOnlyList<Mask> _masks = Array.Empty<Mask>();
    private List<string> _availableCluts = new();
    private Guid? _selectedMaskId;
    private Guid? _selectedCompId;
    private MaskTool _maskTool = MaskTool.Position;
    private bool _showOverlay;
    private double _brushRadius = 0.05;
    private double _brushFeather = 0.5;
    private bool _brushAutoMask;
    private bool _pickingLocalPointColor;
    private Guid? _localPcMaskId;
    private bool _hasPhoto;
    private bool _cropMode;
    private bool _binding;
    private string _cardsSig = string.Empty;
    private string _compsSig = string.Empty;

    // Events
    public event Action<Action<EditParams>, bool>? EditRequested;
    public event Action<MaskKind>? CreateMaskRequested;
    public event Action<Guid?>? MaskSelected;
    public event Action<Guid?>? ComponentSelected;
    public event Action<Guid>? RenameMaskRequested;
    public event Action<Guid>? DuplicateMaskRequested;
    public event Action<Guid>? RemoveMaskRequested;
    public event Action<Guid>? RecomputeAiMaskRequested;
    public event Action<Guid, Guid>? RecomputeAiComponentRequested;
    public event Action<bool>? ShowOverlayToggled;
    public event Action<MaskTool>? MaskToolChanged;
    public event Action<double, double, bool>? BrushSettingsChanged;
    public event Action<Guid, bool>? LocalPointColorPickToggled;
    public event Action? ImportSkyModelRequested;
    public event Action? RemoveSkyModelRequested;

    public LocalMaskPanel()
    {
        Spacing = 8;

        // 1. Top action bar (+ 新建蒙版 | overlay toggle)
        var topBar = new Grid();
        topBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        topBar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        topBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        _addMaskBtn = new Button
        {
            Padding = new Thickness(8, 4, 8, 4),
            CornerRadius = new CornerRadius(6),
            Content = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 5,
                Children =
                {
                    new FontIcon { FontFamily = new FontFamily("Segoe Fluent Icons"), Glyph = "\uE710", FontSize = 11 },
                    _addMaskLabel
                }
            },
            Flyout = _addMaskFlyout
        };
        _addMaskFlyout.Opening += (_, _) => RebuildAddMaskFlyout();

        _toggleOverlayBtn = new ToggleButton
        {
            Padding = new Thickness(7, 4, 7, 4),
            CornerRadius = new CornerRadius(6),
            Content = new FontIcon { FontFamily = new FontFamily("Segoe Fluent Icons"), Glyph = "\uE81E", FontSize = 12 }
        };
        _toggleOverlayBtn.Click += (_, _) =>
        {
            if (!_binding) ShowOverlayToggled?.Invoke(_toggleOverlayBtn.IsChecked == true);
        };

        Grid.SetColumn(_addMaskBtn, 0);
        Grid.SetColumn(_toggleOverlayBtn, 2);
        topBar.Children.Add(_addMaskBtn);
        topBar.Children.Add(_toggleOverlayBtn);
        Children.Add(topBar);

        // 2. Hint banner
        var hintRow = new Grid { ColumnSpacing = 5 };
        hintRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        hintRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        var hintIcon = new FontIcon { FontFamily = new FontFamily("Segoe Fluent Icons"), Glyph = "\uE8BD", FontSize = 10, Opacity = 0.65, VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(0, 2, 0, 0) };
        Grid.SetColumn(hintIcon, 0);
        Grid.SetColumn(_hintText, 1);
        hintRow.Children.Add(hintIcon);
        hintRow.Children.Add(_hintText);
        Children.Add(hintRow);

        // 3. Mask Cards List
        Children.Add(_cardsHost);

        // 4. Build single persistent _detailHost
        _localCurveBorder = new Border
        {
            CornerRadius = new CornerRadius(6),
            BorderThickness = new Thickness(0.8),
            Child = _localCurveCanvas
        };
        BuildPersistentDetailHost();
        BuildPersistentComponentDetailHost();

        ActualThemeChanged += (_, _) => { RedrawLocalCurve(); _cardsSig = string.Empty; _compsSig = string.Empty; };
        RefreshText();
    }

    public void SetAvailableCluts(IReadOnlyList<string> names)
    {
        _availableCluts = names.ToList();
        var sel = _masks.FirstOrDefault(m => m.Id == _selectedMaskId);
        if (sel != null)
            _localLutMenu.UpdateState(sel.Adjust.ClutName, _availableCluts, flatList: false, emptyPlaceholder: "无", noneTitle: "无");
    }

    public void Bind(IReadOnlyList<Mask> masks, bool hasPhoto) =>
        BindState(masks, _selectedMaskId, _selectedCompId, _showOverlay, _maskTool, _brushRadius, _brushFeather, _brushAutoMask, _pickingLocalPointColor, _localPcMaskId, hasPhoto, _cropMode);

    public void BindState(
        IReadOnlyList<Mask> masks,
        Guid? selectedMaskId,
        Guid? selectedComponentId,
        bool showOverlay,
        MaskTool maskTool,
        double brushRadius,
        double brushFeather,
        bool brushAutoMask,
        bool pointColorPicker,
        Guid? localPointColorMaskId,
        bool hasPhoto,
        bool cropMode)
    {
        _masks = masks;
        _hasPhoto = hasPhoto;
        _cropMode = cropMode;
        _showOverlay = showOverlay;
        _maskTool = maskTool;
        _brushRadius = brushRadius;
        _brushFeather = brushFeather;
        _brushAutoMask = brushAutoMask;
        _pickingLocalPointColor = pointColorPicker;
        _localPcMaskId = localPointColorMaskId;

        var selectedMask = selectedMaskId.HasValue ? masks.FirstOrDefault(m => m.Id == selectedMaskId.Value) : null;
        _selectedMaskId = selectedMask?.Id;
        var selectedComp = selectedMask != null && selectedComponentId.HasValue
            ? selectedMask.Components.FirstOrDefault(c => c.Id == selectedComponentId.Value)
            : null;
        _selectedCompId = selectedComp?.Id;

        _binding = true;
        try
        {
            _addMaskBtn.IsEnabled = hasPhoto && !cropMode;
            _toggleOverlayBtn.IsEnabled = _selectedMaskId.HasValue && hasPhoto && !cropMode;
            _toggleOverlayBtn.IsChecked = _selectedMaskId.HasValue && showOverlay;
            _hintText.Text = LocalizationService.Tr(GetHintText(selectedMask));

            // Rebuild card list ONLY when structural mask list changes (never during slider drags!)
            string cardsSig = string.Join("|", masks.Select(m => $"{m.Id}:{m.Name}:{(int)m.Kind}:{m.Enabled}:{m.Inverted}")) + "::" + _selectedMaskId;
            if (cardsSig != _cardsSig)
            {
                _cardsSig = cardsSig;
                RebuildMaskCards(masks, selectedMask);
            }

            if (selectedMask != null)
            {
                SyncSelectedMaskDetail(selectedMask, selectedComp);
            }
        }
        finally
        {
            _binding = false;
        }
    }

    private void RebuildMaskCards(IReadOnlyList<Mask> masks, Mask? selectedMask)
    {
        DetachElement(_detailHost);
        _cardsHost.Children.Clear();
        bool dark = ActualTheme != ElementTheme.Light;

        foreach (var m in masks)
        {
            bool isSel = selectedMask?.Id == m.Id;
            Guid maskId = m.Id;

            var cardBody = new StackPanel { Spacing = 4 };
            var header = new Grid { ColumnSpacing = 4 };
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto }); // radio
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto }); // icon
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) }); // name
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto }); // toggle
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto }); // invert
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto }); // duplicate
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto }); // delete

            var radioBtn = new Button
            {
                Padding = new Thickness(2),
                Background = new SolidColorBrush(Colors.Transparent),
                BorderThickness = new Thickness(0),
                Content = new FontIcon
                {
                    FontFamily = new FontFamily("Segoe Fluent Icons"),
                    Glyph = isSel ? "\uEA3B" : "\uEA3A",
                    FontSize = 10,
                    Foreground = isSel ? new SolidColorBrush(ThemeService.BrandGold) : new SolidColorBrush(Color.FromArgb(160, 150, 150, 150))
                }
            };
            radioBtn.Click += (_, _) => MaskSelected?.Invoke(isSel ? null : maskId);

            var kindIcon = new FontIcon
            {
                FontFamily = new FontFamily("Segoe Fluent Icons"),
                Glyph = IconForKind(m.Kind),
                FontSize = 10.5,
                Opacity = 0.72,
                VerticalAlignment = VerticalAlignment.Center
            };

            string displayName = m.Name == m.Kind.Label() ? LocalizationService.Tr(m.Name) : m.Name;
            var nameBtn = new Button
            {
                Content = new TextBlock { Text = displayName, FontSize = 11, FontWeight = FontWeights.Medium, TextTrimming = TextTrimming.CharacterEllipsis },
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Left,
                Padding = new Thickness(2, 2, 2, 2),
                Background = new SolidColorBrush(Colors.Transparent),
                BorderThickness = new Thickness(0)
            };
            ToolTipService.SetToolTip(nameBtn, LocalizationService.Tr("选择蒙版；右键重命名"));
            nameBtn.Click += (_, _) => MaskSelected?.Invoke(isSel ? null : maskId);
            var nameCtx = new MenuFlyout();
            var renMi = new MenuFlyoutItem { Text = LocalizationService.Tr("重命名…") };
            renMi.Click += (_, _) => RenameMaskRequested?.Invoke(maskId);
            nameCtx.Items.Add(renMi);
            nameBtn.ContextFlyout = nameCtx;

            var enChk = new CheckBox
            {
                IsChecked = m.Enabled,
                MinWidth = 0,
                Padding = new Thickness(0),
                VerticalAlignment = VerticalAlignment.Center
            };
            ToolTipService.SetToolTip(enChk, LocalizationService.Tr("启用蒙版：") + displayName);
            enChk.Click += (_, _) =>
            {
                bool on = enChk.IsChecked == true;
                EditMaskById(maskId, x => x.Enabled = on, true);
            };

            var invBtn = new Button
            {
                Padding = new Thickness(4, 2, 4, 2),
                CornerRadius = new CornerRadius(4),
                Background = new SolidColorBrush(m.Inverted ? Color.FromArgb(55, 201, 168, 118) : Colors.Transparent),
                BorderThickness = new Thickness(0),
                Content = new FontIcon
                {
                    FontFamily = new FontFamily("Segoe Fluent Icons"),
                    Glyph = "\uE793",
                    FontSize = 10.5,
                    Foreground = m.Inverted ? new SolidColorBrush(ThemeService.BrandGold) : null
                }
            };
            ToolTipService.SetToolTip(invBtn, LocalizationService.Tr(m.Inverted ? "取消反转" : "反转蒙版"));
            invBtn.Click += (_, _) => EditMaskById(maskId, x => x.Inverted = !x.Inverted, true);

            var dupBtn = new Button
            {
                Padding = new Thickness(4, 2, 4, 2),
                CornerRadius = new CornerRadius(4),
                Background = new SolidColorBrush(Colors.Transparent),
                BorderThickness = new Thickness(0),
                Content = new FontIcon { FontFamily = new FontFamily("Segoe Fluent Icons"), Glyph = "\uE8C8", FontSize = 10 }
            };
            ToolTipService.SetToolTip(dupBtn, LocalizationService.Tr("复制蒙版"));
            dupBtn.Click += (_, _) => DuplicateMaskRequested?.Invoke(maskId);

            var delBtn = new Button
            {
                Padding = new Thickness(4, 2, 4, 2),
                CornerRadius = new CornerRadius(4),
                Background = new SolidColorBrush(Colors.Transparent),
                BorderThickness = new Thickness(0),
                Content = new FontIcon { FontFamily = new FontFamily("Segoe Fluent Icons"), Glyph = "\uE711", FontSize = 9.5 }
            };
            ToolTipService.SetToolTip(delBtn, LocalizationService.Tr("删除蒙版"));
            delBtn.Click += (_, _) => RemoveMaskRequested?.Invoke(maskId);

            Grid.SetColumn(radioBtn, 0);
            Grid.SetColumn(kindIcon, 1);
            Grid.SetColumn(nameBtn, 2);
            Grid.SetColumn(enChk, 3);
            Grid.SetColumn(invBtn, 4);
            Grid.SetColumn(dupBtn, 5);
            Grid.SetColumn(delBtn, 6);
            header.Children.Add(radioBtn);
            header.Children.Add(kindIcon);
            header.Children.Add(nameBtn);
            header.Children.Add(enChk);
            header.Children.Add(invBtn);
            header.Children.Add(dupBtn);
            header.Children.Add(delBtn);
            cardBody.Children.Add(header);

            if (isSel)
            {
                cardBody.Children.Add(_detailHost);
            }

            var card = new Border
            {
                CornerRadius = new CornerRadius(7),
                Padding = new Thickness(8),
                BorderThickness = new Thickness(isSel ? 1.0 : 0.6),
                BorderBrush = new SolidColorBrush(isSel
                    ? Color.FromArgb(140, ThemeService.BrandGold.R, ThemeService.BrandGold.G, ThemeService.BrandGold.B)
                    : (dark ? Color.FromArgb(45, 255, 255, 255) : Color.FromArgb(35, 0, 0, 0))),
                Background = new SolidColorBrush(isSel
                    ? Color.FromArgb(26, ThemeService.BrandGold.R, ThemeService.BrandGold.G, ThemeService.BrandGold.B)
                    : (dark ? Color.FromArgb(32, 255, 255, 255) : Color.FromArgb(22, 0, 0, 0))),
                Child = cardBody
            };
            _cardsHost.Children.Add(card);
        }
    }

    private void SyncSelectedMaskDetail(Mask m, MaskComponent? selectedComp)
    {
        // MaskEditingControls
        _showOverlayChk.IsChecked = _showOverlay;
        _toolPosBtn.IsChecked = _maskTool == MaskTool.Position;
        _toolPaintBtn.IsChecked = _maskTool == MaskTool.Paint;
        _toolEraseBtn.IsChecked = _maskTool == MaskTool.Erase;
        _toolBrushHost.Visibility = _maskTool != MaskTool.Position ? Visibility.Visible : Visibility.Collapsed;
        _toolBrushRadius.SetValue(_brushRadius);
        _toolBrushFeather.SetValue(_brushFeather);
        _toolAutoMaskChk.IsChecked = _brushAutoMask;

        // MaskAdvancedControls
        bool hasVision = m.Kind.UsesVision() || m.Components.Any(c => c.Enabled && c.Kind.UsesVision());
        _refineEdgesChk.Visibility = hasVision ? Visibility.Visible : Visibility.Collapsed;
        _refineEdgesChk.IsChecked = m.RefineEdges;

        bool hasSky = m.Kind == MaskKind.Sky || m.Components.Any(c => c.Kind == MaskKind.Sky);
        _skyModelRow.Visibility = hasSky ? Visibility.Visible : Visibility.Collapsed;
        if (hasSky) RefreshSkyModelStatus();

        // Components list (rebuild only if structural signature changed!)
        string compsSig = m.Id + "|" + string.Join(",", m.Components.Select(c => $"{c.Id}:{(int)c.Op}:{(int)c.Kind}:{c.Enabled}:{c.Inverted}:{c.Strokes.Count}")) + "::" + _selectedCompId;
        if (compsSig != _compsSig)
        {
            _compsSig = compsSig;
            RebuildComponentCards(m, selectedComp);
        }
        if (selectedComp != null)
        {
            SyncComponentDetail(selectedComp);
        }

        // Base recompute button
        _recomputeAiBtn.Visibility = m.Kind.UsesVision() ? Visibility.Visible : Visibility.Collapsed;

        // Base geometry controls
        bool isColor = m.Kind == MaskKind.ColorRange;
        bool isLuma = m.Kind == MaskKind.LuminanceRange;
        bool isBrushPos = (m.Kind is MaskKind.Brush or MaskKind.Depth) && _maskTool == MaskTool.Position;
        bool isRadial = m.Kind == MaskKind.Radial;
        bool showFeather = m.Kind != MaskKind.Linear && m.Kind != MaskKind.LuminanceRange;

        _baseColorRow.Visibility = _baseTol.Visibility = isColor ? Visibility.Visible : Visibility.Collapsed;
        if (isColor)
        {
            _baseColorSwatch.Background = BrushFromRgb(m.SampleRGB);
            _baseTol.SetValue(m.Tolerance);
        }

        _baseLumLow.Visibility = _baseLumHigh.Visibility = _baseLumSoft.Visibility = isLuma ? Visibility.Visible : Visibility.Collapsed;
        if (isLuma)
        {
            _baseLumLow.SetValue(m.LumLow);
            _baseLumHigh.SetValue(m.LumHigh);
            _baseLumSoft.SetValue(m.LumSoft);
        }

        _baseBrushRadius.Visibility = isBrushPos ? Visibility.Visible : Visibility.Collapsed;
        if (isBrushPos)
            _baseBrushRadius.SetValue(m.Strokes.LastOrDefault()?.Radius ?? 0.05);

        _baseRadialRx.Visibility = _baseRadialRy.Visibility = _baseRadialRot.Visibility = isRadial ? Visibility.Visible : Visibility.Collapsed;
        if (isRadial)
        {
            _baseRadialRx.SetValue(m.RadiusX ?? m.Radius);
            _baseRadialRy.SetValue(m.RadiusY ?? m.Radius);
            _baseRadialRot.SetValue(m.RadialAngle);
        }

        _baseFeather.Visibility = showFeather ? Visibility.Visible : Visibility.Collapsed;
        if (showFeather) _baseFeather.SetValue(m.Feather);

        // Local adjustments & extras (hidden for Depth mask)
        bool showAdj = m.Kind != MaskKind.Depth;
        _adjustmentsHost.Visibility = showAdj ? Visibility.Visible : Visibility.Collapsed;
        if (showAdj)
        {
            var a = m.Adjust;
            _adjSliders["exposure"].SetValue(a.Exposure);
            _adjSliders["contrast"].SetValue(a.Contrast);
            _adjSliders["saturation"].SetValue(a.Saturation);
            _adjSliders["temperature"].SetValue(a.Temperature);
            _adjSliders["tint"].SetValue(a.Tint);
            _adjSliders["clarity"].SetValue(a.Clarity);
            _adjSliders["sharpen"].SetValue(a.Sharpen);
            _adjSliders["highlights"].SetValue(a.Highlights);
            _adjSliders["shadows"].SetValue(a.Shadows);
            _adjSliders["whites"].SetValue(a.Whites);
            _adjSliders["blacks"].SetValue(a.Blacks);
            _adjSliders["texture"].SetValue(a.Texture);
            _adjSliders["dehaze"].SetValue(a.Dehaze);
            _adjSliders["denoise"].SetValue(a.Denoise);

            // Local extra controls
            _localHueShift.SetValue(a.HueShift);
            bool hasCurve = a.Curve != null && !a.Curve.IsIdentity;
            _localCurvePresetBtn.Content = LocalizationService.Tr(hasCurve ? "已启用曲线" : "线性（无）");
            _localCurveResetBtn.IsEnabled = hasCurve;
            if (_localCurveDragIdx == null)
            {
                _localCurvePts = (a.Curve?.Points ?? [[0.0, 0.0], [1.0, 1.0]]).Select(pt => new[] { pt[0], pt[1] }).ToList();
                if (_localCurveEditorHost.Visibility == Visibility.Visible) RedrawLocalCurve();
            }

            bool pickingThis = _pickingLocalPointColor && _localPcMaskId == m.Id;
            _localPcPickBtn.IsChecked = pickingThis;
            _localPcPickBtn.IsEnabled = _hasPhoto && !_cropMode;
            _localPcPickBtn.Content = LocalizationService.Tr(pickingThis ? "取色中…" : "局部取色");
            if (a.PointColor is { } pc)
            {
                _localPcDetailHost.Visibility = Visibility.Visible;
                _localPcSwatchDot.Fill = BrushFromRgb(pc.SampleRGB);
                _localPcEnabledChk.IsChecked = pc.Enabled;
                _localPcHue.SetValue(pc.HueShift);
                _localPcChroma.SetValue(pc.ChromaShift);
                _localPcLuma.SetValue(pc.LumaShift);
                _localPcRange.SetValue(pc.Range);
            }
            else
            {
                _localPcDetailHost.Visibility = Visibility.Collapsed;
            }

            _localLutMenu.UpdateState(a.ClutName, _availableCluts, flatList: false, emptyPlaceholder: "无", noneTitle: "无");
            _localLutStrength.Visibility = !string.IsNullOrEmpty(a.ClutName) ? Visibility.Visible : Visibility.Collapsed;
            _localLutStrength.SetValue(a.ClutStrength);
        }
    }

    private void RebuildComponentCards(Mask m, MaskComponent? selectedComp)
    {
        DetachElement(_compDetailHost);
        _componentsHost.Children.Clear();
        bool dark = ActualTheme != ElementTheme.Light;

        foreach (var comp in m.Components)
        {
            bool isSel = selectedComp?.Id == comp.Id;
            Guid compId = comp.Id;

            var body = new StackPanel { Spacing = 3 };
            var row = new Grid { ColumnSpacing = 4 };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto }); // op
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) }); // kind
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto }); // enabled
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto }); // invert
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto }); // delete

            var opFlyout = new MenuFlyout();
            foreach (MaskBoolOp op in Enum.GetValues<MaskBoolOp>())
            {
                MaskBoolOp capturedOp = op;
                var mi = new MenuFlyoutItem { Text = LocalizationService.Tr(OpLabel(op)) };
                mi.Click += (_, _) => EditComponentById(compId, c => c.Op = capturedOp, true);
                opFlyout.Items.Add(mi);
            }
            var opBtn = new Button
            {
                Content = OpSymbol(comp.Op),
                FontSize = 11,
                FontWeight = FontWeights.SemiBold,
                Foreground = new SolidColorBrush(ThemeService.BrandGold),
                Padding = new Thickness(5, 1, 5, 1),
                CornerRadius = new CornerRadius(4),
                Background = new SolidColorBrush(Colors.Transparent),
                BorderThickness = new Thickness(0),
                Flyout = opFlyout
            };
            ToolTipService.SetToolTip(opBtn, LocalizationService.Tr("切换布尔运算"));

            var kindBtn = new Button
            {
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Left,
                Padding = new Thickness(3, 2, 3, 2),
                Background = new SolidColorBrush(Colors.Transparent),
                BorderThickness = new Thickness(0),
                Content = new StackPanel
                {
                    Orientation = Orientation.Horizontal,
                    Spacing = 4,
                    Children =
                    {
                        new FontIcon
                        {
                            FontFamily = new FontFamily("Segoe Fluent Icons"),
                            Glyph = IconForKind(comp.Kind),
                            FontSize = 9.5,
                            Foreground = isSel ? new SolidColorBrush(ThemeService.BrandGold) : null
                        },
                        new TextBlock
                        {
                            Text = LocalizationService.Tr(comp.Kind.Label()),
                            FontSize = 10.5,
                            FontWeight = isSel ? FontWeights.SemiBold : FontWeights.Normal,
                            TextTrimming = TextTrimming.CharacterEllipsis
                        }
                    }
                }
            };
            kindBtn.Click += (_, _) => ComponentSelected?.Invoke(isSel ? null : compId);

            var enChk = new CheckBox { IsChecked = comp.Enabled, MinWidth = 0, Padding = new Thickness(0), VerticalAlignment = VerticalAlignment.Center };
            enChk.Click += (_, _) =>
            {
                bool on = enChk.IsChecked == true;
                EditComponentById(compId, c => c.Enabled = on, true);
            };

            var invBtn = new Button
            {
                Padding = new Thickness(3, 1, 3, 1),
                CornerRadius = new CornerRadius(4),
                Background = new SolidColorBrush(Colors.Transparent),
                BorderThickness = new Thickness(0),
                Content = new FontIcon
                {
                    FontFamily = new FontFamily("Segoe Fluent Icons"),
                    Glyph = "\uE793",
                    FontSize = 9.5,
                    Foreground = comp.Inverted ? new SolidColorBrush(ThemeService.BrandGold) : null
                }
            };
            ToolTipService.SetToolTip(invBtn, LocalizationService.Tr("反转子蒙版"));
            invBtn.Click += (_, _) => EditComponentById(compId, c => c.Inverted = !c.Inverted, true);

            var delBtn = new Button
            {
                Padding = new Thickness(3, 1, 3, 1),
                CornerRadius = new CornerRadius(4),
                Background = new SolidColorBrush(Colors.Transparent),
                BorderThickness = new Thickness(0),
                Content = new FontIcon { FontFamily = new FontFamily("Segoe Fluent Icons"), Glyph = "\uE711", FontSize = 8.5 }
            };
            delBtn.Click += (_, _) =>
            {
                if (_selectedCompId == compId) ComponentSelected?.Invoke(null);
                EditSelectedMask(mask => mask.Components.RemoveAll(c => c.Id == compId), true);
            };

            Grid.SetColumn(opBtn, 0);
            Grid.SetColumn(kindBtn, 1);
            Grid.SetColumn(enChk, 2);
            Grid.SetColumn(invBtn, 3);
            Grid.SetColumn(delBtn, 4);
            row.Children.Add(opBtn);
            row.Children.Add(kindBtn);
            row.Children.Add(enChk);
            row.Children.Add(invBtn);
            row.Children.Add(delBtn);
            body.Children.Add(row);

            if (isSel)
            {
                body.Children.Add(_compDetailHost);
            }

            var border = new Border
            {
                CornerRadius = new CornerRadius(5),
                Padding = new Thickness(6, 4, 6, 4),
                BorderThickness = new Thickness(isSel ? 0.8 : 0.4),
                BorderBrush = new SolidColorBrush(isSel
                    ? Color.FromArgb(125, ThemeService.BrandGold.R, ThemeService.BrandGold.G, ThemeService.BrandGold.B)
                    : Colors.Transparent),
                Background = new SolidColorBrush(isSel
                    ? Color.FromArgb(24, ThemeService.BrandGold.R, ThemeService.BrandGold.G, ThemeService.BrandGold.B)
                    : (dark ? Color.FromArgb(28, 255, 255, 255) : Color.FromArgb(18, 0, 0, 0))),
                Child = body
            };
            _componentsHost.Children.Add(border);
        }
    }

    private void SyncComponentDetail(MaskComponent comp)
    {
        bool isLin = comp.Kind == MaskKind.Linear;
        bool isRad = comp.Kind == MaskKind.Radial;
        bool isCol = comp.Kind == MaskKind.ColorRange;
        bool isLum = comp.Kind == MaskKind.LuminanceRange;
        bool isBrush = comp.Kind is MaskKind.Brush or MaskKind.Depth;
        bool isVision = comp.Kind.UsesVision();

        _compLinearHint.Visibility = isLin ? Visibility.Visible : Visibility.Collapsed;
        _compRx.Visibility = _compRy.Visibility = _compRot.Visibility = isRad ? Visibility.Visible : Visibility.Collapsed;
        _compColorRow.Visibility = _compTol.Visibility = isCol ? Visibility.Visible : Visibility.Collapsed;
        _compLumLow.Visibility = _compLumHigh.Visibility = _compLumSoft.Visibility = isLum ? Visibility.Visible : Visibility.Collapsed;
        _compBrushRow.Visibility = _compBrushRadius.Visibility = isBrush ? Visibility.Visible : Visibility.Collapsed;
        _compAutoMaskChk.Visibility = comp.Kind == MaskKind.Brush ? Visibility.Visible : Visibility.Collapsed;
        _compFeather.Visibility = (isRad || isCol || isBrush) ? Visibility.Visible : Visibility.Collapsed;
        _compRecomputeBtn.Visibility = isVision ? Visibility.Visible : Visibility.Collapsed;

        if (isRad)
        {
            _compRx.SetValue(comp.RadiusX ?? comp.Radius);
            _compRy.SetValue(comp.RadiusY ?? comp.Radius);
            _compRot.SetValue(comp.RadialAngle);
        }
        if (isCol)
        {
            _compColorSwatch.Background = BrushFromRgb(comp.SampleRGB);
            _compTol.SetValue(comp.Tolerance);
        }
        if (isLum)
        {
            _compLumLow.SetValue(comp.LumLow);
            _compLumHigh.SetValue(comp.LumHigh);
            _compLumSoft.SetValue(comp.LumSoft);
        }
        if (isBrush)
        {
            _compBrushCountText.Text = string.Format(LocalizationService.Tr("在画布涂抹子蒙版（{0} 笔）"), comp.Strokes.Count);
            _compBrushClearBtn.Visibility = comp.Strokes.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
            _compBrushRadius.SetValue(_brushRadius);
            _compAutoMaskChk.IsChecked = _brushAutoMask;
        }
        if (isRad || isCol || isBrush)
        {
            _compFeather.SetValue(comp.Feather);
        }
    }

    private void BuildPersistentDetailHost()
    {
        // 1. Rename / Reset row
        var topActions = new Grid();
        topActions.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        topActions.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        topActions.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        _renameBtn.Click += (_, _) => { if (_selectedMaskId is Guid id) RenameMaskRequested?.Invoke(id); };
        _resetAdjBtn.Click += (_, _) => EditSelectedMask(m => m.Adjust = new LocalAdjust(), true);
        Grid.SetColumn(_renameBtn, 0);
        Grid.SetColumn(_resetAdjBtn, 2);
        topActions.Children.Add(_renameBtn);
        topActions.Children.Add(_resetAdjBtn);
        _detailHost.Children.Add(topActions);

        // 2. MaskEditingControls
        var editRow = new Grid { ColumnSpacing = 4 };
        editRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        editRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        _showOverlayChk.Click += (_, _) => { if (!_binding) ShowOverlayToggled?.Invoke(_showOverlayChk.IsChecked == true); };
        _toolPosBtn.Content = new FontIcon { FontFamily = new FontFamily("Segoe Fluent Icons"), Glyph = "\uE7C2", FontSize = 11 };
        _toolPaintBtn.Content = new FontIcon { FontFamily = new FontFamily("Segoe Fluent Icons"), Glyph = "\uE70F", FontSize = 11 };
        _toolEraseBtn.Content = new FontIcon { FontFamily = new FontFamily("Segoe Fluent Icons"), Glyph = "\uE75C", FontSize = 11 };
        _toolPosBtn.Click += (_, _) => SelectMaskTool(MaskTool.Position);
        _toolPaintBtn.Click += (_, _) => SelectMaskTool(MaskTool.Paint);
        _toolEraseBtn.Click += (_, _) => SelectMaskTool(MaskTool.Erase);
        var toolSeg = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2, Children = { _toolPosBtn, _toolPaintBtn, _toolEraseBtn } };
        Grid.SetColumn(_showOverlayChk, 0);
        Grid.SetColumn(toolSeg, 1);
        editRow.Children.Add(_showOverlayChk);
        editRow.Children.Add(toolSeg);
        _detailHost.Children.Add(editRow);

        _toolBrushRadius.ValueLiveChanged += v => { _brushRadius = v; if (!_binding) BrushSettingsChanged?.Invoke(_brushRadius, _brushFeather, _brushAutoMask); };
        _toolBrushRadius.ValueCommitted += v => { _brushRadius = v; if (!_binding) BrushSettingsChanged?.Invoke(_brushRadius, _brushFeather, _brushAutoMask); };
        _toolBrushFeather.ValueLiveChanged += v => { _brushFeather = v; if (!_binding) BrushSettingsChanged?.Invoke(_brushRadius, _brushFeather, _brushAutoMask); };
        _toolBrushFeather.ValueCommitted += v => { _brushFeather = v; if (!_binding) BrushSettingsChanged?.Invoke(_brushRadius, _brushFeather, _brushAutoMask); };
        _toolAutoMaskChk.Click += (_, _) => { _brushAutoMask = _toolAutoMaskChk.IsChecked == true; if (!_binding) BrushSettingsChanged?.Invoke(_brushRadius, _brushFeather, _brushAutoMask); };
        _toolBrushHost.Children.Add(_toolBrushRadius);
        _toolBrushHost.Children.Add(_toolBrushFeather);
        _toolBrushHost.Children.Add(_toolAutoMaskChk);
        _detailHost.Children.Add(_toolBrushHost);

        // 3. MaskAdvancedControls
        _refineEdgesChk.Click += (_, _) =>
        {
            if (_binding) return;
            bool on = _refineEdgesChk.IsChecked == true;
            EditSelectedMask(m => m.RefineEdges = on, true);
        };
        _detailHost.Children.Add(_refineEdgesChk);

        _skyModelRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        _skyModelRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        _skyModelRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        _skyModelRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        _skyRemoveBtn.Click += (_, _) => RemoveSkyModelRequested?.Invoke();
        _skyImportBtn.Click += (_, _) => ImportSkyModelRequested?.Invoke();
        Grid.SetColumn(_skyModelIcon, 0);
        Grid.SetColumn(_skyModelText, 1);
        Grid.SetColumn(_skyRemoveBtn, 2);
        Grid.SetColumn(_skyImportBtn, 3);
        _skyModelRow.Children.Add(_skyModelIcon);
        _skyModelRow.Children.Add(_skyModelText);
        _skyModelRow.Children.Add(_skyRemoveBtn);
        _skyModelRow.Children.Add(_skyImportBtn);
        _detailHost.Children.Add(_skyModelRow);

        var boolRow = new Grid { ColumnSpacing = 4 };
        boolRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        boolRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        boolRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        boolRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        AttachBoolOpFlyout(_boolAddBtn, MaskBoolOp.Add, "+");
        AttachBoolOpFlyout(_boolSubBtn, MaskBoolOp.Subtract, "−");
        AttachBoolOpFlyout(_boolIntBtn, MaskBoolOp.Intersect, "∩");
        Grid.SetColumn(_boolTitleText, 0);
        Grid.SetColumn(_boolAddBtn, 1);
        Grid.SetColumn(_boolSubBtn, 2);
        Grid.SetColumn(_boolIntBtn, 3);
        boolRow.Children.Add(_boolTitleText);
        boolRow.Children.Add(_boolAddBtn);
        boolRow.Children.Add(_boolSubBtn);
        boolRow.Children.Add(_boolIntBtn);
        _detailHost.Children.Add(boolRow);
        _detailHost.Children.Add(_componentsHost);

        // 4. Recompute AI mask
        _recomputeAiBtn.Click += (_, _) => { if (_selectedMaskId is Guid id) RecomputeAiMaskRequested?.Invoke(id); };
        _detailHost.Children.Add(_recomputeAiBtn);

        // 5. Base geometry controls
        _baseColorRow.Children.Add(_baseColorSwatch);
        _baseColorRow.Children.Add(_baseColorHint);
        _detailHost.Children.Add(_baseColorRow);

        _baseTol.ValueLiveChanged += v => EditSelectedMask(m => m.Tolerance = v, false);
        _baseTol.ValueCommitted += v => EditSelectedMask(m => m.Tolerance = v, true);
        _detailHost.Children.Add(_baseTol);

        _baseLumLow.ValueLiveChanged += v => EditSelectedMask(m => m.LumLow = Math.Min(v, m.LumHigh), false);
        _baseLumLow.ValueCommitted += v => EditSelectedMask(m => m.LumLow = Math.Min(v, m.LumHigh), true);
        _baseLumHigh.ValueLiveChanged += v => EditSelectedMask(m => m.LumHigh = Math.Max(v, m.LumLow), false);
        _baseLumHigh.ValueCommitted += v => EditSelectedMask(m => m.LumHigh = Math.Max(v, m.LumLow), true);
        _baseLumSoft.ValueLiveChanged += v => EditSelectedMask(m => m.LumSoft = v, false);
        _baseLumSoft.ValueCommitted += v => EditSelectedMask(m => m.LumSoft = v, true);
        _detailHost.Children.Add(_baseLumLow);
        _detailHost.Children.Add(_baseLumHigh);
        _detailHost.Children.Add(_baseLumSoft);

        void SetBaseBrushRad(double v, bool commit)
        {
            EditSelectedMask(m =>
            {
                if (m.Strokes.Count > 0) m.Strokes[^1].Radius = v;
                else m.Strokes.Add(new Stroke { Radius = v, Feather = m.Feather });
            }, commit);
        }
        _baseBrushRadius.ValueLiveChanged += v => SetBaseBrushRad(v, false);
        _baseBrushRadius.ValueCommitted += v => SetBaseBrushRad(v, true);
        _detailHost.Children.Add(_baseBrushRadius);

        void SetBaseRadial(Action<Mask> mut, bool commit)
        {
            EditSelectedMask(m =>
            {
                var e = MaskGeometryMath.Ellipse(m);
                mut(e);
                m.GradientVersion = e.GradientVersion;
                m.RadiusX = e.RadiusX;
                m.RadiusY = e.RadiusY;
                m.RadialAngle = e.RadialAngle;
                m.Feather = e.Feather;
                if (m.RadiusX.HasValue && m.RadiusY.HasValue)
                    m.Radius = Math.Max(m.RadiusX.Value, m.RadiusY.Value);
            }, commit);
        }
        _baseRadialRx.ValueLiveChanged += v => SetBaseRadial(m => m.RadiusX = v, false);
        _baseRadialRx.ValueCommitted += v => SetBaseRadial(m => m.RadiusX = v, true);
        _baseRadialRy.ValueLiveChanged += v => SetBaseRadial(m => m.RadiusY = v, false);
        _baseRadialRy.ValueCommitted += v => SetBaseRadial(m => m.RadiusY = v, true);
        _baseRadialRot.ValueLiveChanged += v => SetBaseRadial(m => m.RadialAngle = v, false);
        _baseRadialRot.ValueCommitted += v => SetBaseRadial(m => m.RadialAngle = v, true);
        _detailHost.Children.Add(_baseRadialRx);
        _detailHost.Children.Add(_baseRadialRy);
        _detailHost.Children.Add(_baseRadialRot);

        _baseFeather.ValueLiveChanged += v => EditSelectedMask(m => m.Feather = v, false);
        _baseFeather.ValueCommitted += v => EditSelectedMask(m => m.Feather = v, true);
        _detailHost.Children.Add(_baseFeather);

        // 6. Local Adjustments (exact macOS 14 sliders + MaskLocalExtraControls)
        _adjustmentsHost.Children.Add(new Border { Height = 0.8, Background = new SolidColorBrush(Color.FromArgb(45, 128, 128, 128)), Margin = new Thickness(0, 4, 0, 4) });
        void AddAdj(string key, string label, double min, double max, double step, Action<LocalAdjust, double> set, double response = 1.0)
        {
            var row = new SliderRow("mask-" + key, label, min, max, 0, "", step < 1 ? 2 : 0, step, response);
            row.ValueLiveChanged += v => EditSelectedMask(m => set(m.Adjust, v), false);
            row.ValueCommitted += v => EditSelectedMask(m => set(m.Adjust, v), true);
            _adjSliders[key] = row;
            _adjustmentsHost.Children.Add(row);
        }

        AddAdj("exposure", "曝光", -4, 4, 0.01, (a, v) => a.Exposure = v);
        AddAdj("contrast", "对比", -100, 100, 1, (a, v) => a.Contrast = v, response: 1.8);
        AddAdj("saturation", "饱和", -100, 100, 1, (a, v) => a.Saturation = v);
        AddAdj("temperature", "色温", -100, 100, 1, (a, v) => a.Temperature = v);
        AddAdj("tint", "色调", -100, 100, 1, (a, v) => a.Tint = v);
        AddAdj("clarity", "清晰", 0, 100, 1, (a, v) => a.Clarity = v);
        AddAdj("sharpen", "锐化", 0, 100, 1, (a, v) => a.Sharpen = v);
        AddAdj("highlights", "高光", -100, 100, 1, (a, v) => a.Highlights = v);
        AddAdj("shadows", "阴影", -100, 100, 1, (a, v) => a.Shadows = v);
        AddAdj("whites", "白色", -100, 100, 1, (a, v) => a.Whites = v);
        AddAdj("blacks", "黑色", -100, 100, 1, (a, v) => a.Blacks = v);
        AddAdj("texture", "纹理", -100, 100, 1, (a, v) => a.Texture = v);
        AddAdj("dehaze", "去朦胧", -100, 100, 1, (a, v) => a.Dehaze = v);
        AddAdj("denoise", "降噪", 0, 100, 1, (a, v) => a.Denoise = v);

        // MaskLocalExtraControls
        _adjustmentsHost.Children.Add(new Border { Height = 0.8, Background = new SolidColorBrush(Color.FromArgb(45, 128, 128, 128)), Margin = new Thickness(0, 4, 0, 4) });

        _localHueShift.ValueLiveChanged += v => EditSelectedMask(m => m.Adjust.HueShift = v, false);
        _localHueShift.ValueCommitted += v => EditSelectedMask(m => m.Adjust.HueShift = v, true);
        _adjustmentsHost.Children.Add(_localHueShift);

        // Local Curve header + inline curve canvas
        var curveRow = new Grid { ColumnSpacing = 4, Margin = new Thickness(0, 2, 0, 2) };
        curveRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        curveRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        curveRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        _localCurvePresetBtn.Flyout = _localCurveFlyout;
        _localCurveFlyout.Opening += (_, _) => RebuildLocalCurveFlyout();
        _localCurveExpandBtn.Content = new FontIcon { FontFamily = new FontFamily("Segoe Fluent Icons"), Glyph = "\uE9D9", FontSize = 11 };
        _localCurveExpandBtn.Click += (_, _) =>
        {
            bool open = _localCurveExpandBtn.IsChecked == true;
            _localCurveEditorHost.Visibility = open ? Visibility.Visible : Visibility.Collapsed;
            if (open) RedrawLocalCurve();
        };
        Grid.SetColumn(_localCurveTitle, 0);
        Grid.SetColumn(_localCurvePresetBtn, 1);
        Grid.SetColumn(_localCurveExpandBtn, 2);
        curveRow.Children.Add(_localCurveTitle);
        curveRow.Children.Add(_localCurvePresetBtn);
        curveRow.Children.Add(_localCurveExpandBtn);
        _adjustmentsHost.Children.Add(curveRow);

        SetupLocalCurveCanvas();
        _localCurveResetBtn.Click += (_, _) =>
        {
            _localCurvePts = [[0.0, 0.0], [1.0, 1.0]];
            RedrawLocalCurve();
            EditSelectedMask(m => m.Adjust.Curve = null, true);
        };
        _localCurveEditorHost.Children.Add(_localCurveBorder);
        _localCurveEditorHost.Children.Add(_localCurveResetBtn);
        _adjustmentsHost.Children.Add(_localCurveEditorHost);

        // Local Point Color
        var pcHead = new Grid { ColumnSpacing = 4, Margin = new Thickness(0, 4, 0, 2) };
        pcHead.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        pcHead.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        _localPcPickBtn.Click += (_, _) =>
        {
            if (!_binding && _selectedMaskId is Guid id)
                LocalPointColorPickToggled?.Invoke(id, _localPcPickBtn.IsChecked == true);
        };
        Grid.SetColumn(_localPcTitle, 0);
        Grid.SetColumn(_localPcPickBtn, 1);
        pcHead.Children.Add(_localPcTitle);
        pcHead.Children.Add(_localPcPickBtn);
        _adjustmentsHost.Children.Add(pcHead);

        var pcTop = new Grid { ColumnSpacing = 6 };
        pcTop.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        pcTop.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        pcTop.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        _localPcEnabledChk.Click += (_, _) =>
        {
            if (_binding) return;
            bool on = _localPcEnabledChk.IsChecked == true;
            EditSelectedMask(m => { if (m.Adjust.PointColor != null) m.Adjust.PointColor.Enabled = on; }, true);
        };
        _localPcDeleteBtn.Content = new FontIcon { FontFamily = new FontFamily("Segoe Fluent Icons"), Glyph = "\uE74D", FontSize = 10.5 };
        _localPcDeleteBtn.Click += (_, _) => EditSelectedMask(m => m.Adjust.PointColor = null, true);
        Grid.SetColumn(_localPcSwatchDot, 0);
        Grid.SetColumn(_localPcEnabledChk, 1);
        Grid.SetColumn(_localPcDeleteBtn, 2);
        pcTop.Children.Add(_localPcSwatchDot);
        pcTop.Children.Add(_localPcEnabledChk);
        pcTop.Children.Add(_localPcDeleteBtn);
        _localPcDetailHost.Children.Add(pcTop);

        _localPcHue.ValueLiveChanged += v => EditSelectedMask(m => { if (m.Adjust.PointColor != null) m.Adjust.PointColor.HueShift = v; }, false);
        _localPcHue.ValueCommitted += v => EditSelectedMask(m => { if (m.Adjust.PointColor != null) m.Adjust.PointColor.HueShift = v; }, true);
        _localPcChroma.ValueLiveChanged += v => EditSelectedMask(m => { if (m.Adjust.PointColor != null) m.Adjust.PointColor.ChromaShift = v; }, false);
        _localPcChroma.ValueCommitted += v => EditSelectedMask(m => { if (m.Adjust.PointColor != null) m.Adjust.PointColor.ChromaShift = v; }, true);
        _localPcLuma.ValueLiveChanged += v => EditSelectedMask(m => { if (m.Adjust.PointColor != null) m.Adjust.PointColor.LumaShift = v; }, false);
        _localPcLuma.ValueCommitted += v => EditSelectedMask(m => { if (m.Adjust.PointColor != null) m.Adjust.PointColor.LumaShift = v; }, true);
        _localPcRange.ValueLiveChanged += v => EditSelectedMask(m => { if (m.Adjust.PointColor != null) m.Adjust.PointColor.Range = v; }, false);
        _localPcRange.ValueCommitted += v => EditSelectedMask(m => { if (m.Adjust.PointColor != null) m.Adjust.PointColor.Range = v; }, true);
        _localPcDetailHost.Children.Add(_localPcHue);
        _localPcDetailHost.Children.Add(_localPcChroma);
        _localPcDetailHost.Children.Add(_localPcLuma);
        _localPcDetailHost.Children.Add(_localPcRange);
        _adjustmentsHost.Children.Add(_localPcDetailHost);

        // Local LUT (cascading folder popup button!)
        var lutRow = new Grid { ColumnSpacing = 6, Margin = new Thickness(0, 4, 0, 2) };
        lutRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        lutRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        _localLutMenu.ClutSelected += name =>
        {
            EditSelectedMask(m =>
            {
                m.Adjust.ClutName = name;
                if (!string.IsNullOrEmpty(name) && m.Adjust.ClutStrength <= 0.001)
                    m.Adjust.ClutStrength = 1.0;
            }, true);
        };
        Grid.SetColumn(_localLutTitle, 0);
        Grid.SetColumn(_localLutMenu, 1);
        lutRow.Children.Add(_localLutTitle);
        lutRow.Children.Add(_localLutMenu);
        _adjustmentsHost.Children.Add(lutRow);

        _localLutStrength.ValueLiveChanged += v => EditSelectedMask(m => m.Adjust.ClutStrength = v, false);
        _localLutStrength.ValueCommitted += v => EditSelectedMask(m => m.Adjust.ClutStrength = v, true);
        _adjustmentsHost.Children.Add(_localLutStrength);

        _detailHost.Children.Add(_adjustmentsHost);
    }

    private void BuildPersistentComponentDetailHost()
    {
        _compDetailHost.Children.Add(_compLinearHint);

        void SetCompRadial(Action<Mask> mut, bool commit)
        {
            EditSelectedComponent(c =>
            {
                var sub = MaskGeometryMath.Ellipse(c.AsMask());
                mut(sub);
                c.ApplyGeometryFrom(sub);
                if (c.RadiusX.HasValue && c.RadiusY.HasValue)
                    c.Radius = Math.Max(c.RadiusX.Value, c.RadiusY.Value);
            }, commit);
        }
        _compRx.ValueLiveChanged += v => SetCompRadial(m => m.RadiusX = v, false);
        _compRx.ValueCommitted += v => SetCompRadial(m => m.RadiusX = v, true);
        _compRy.ValueLiveChanged += v => SetCompRadial(m => m.RadiusY = v, false);
        _compRy.ValueCommitted += v => SetCompRadial(m => m.RadiusY = v, true);
        _compRot.ValueLiveChanged += v => SetCompRadial(m => m.RadialAngle = v, false);
        _compRot.ValueCommitted += v => SetCompRadial(m => m.RadialAngle = v, true);
        _compDetailHost.Children.Add(_compRx);
        _compDetailHost.Children.Add(_compRy);
        _compDetailHost.Children.Add(_compRot);

        _compColorRow.Children.Add(_compColorSwatch);
        _compColorRow.Children.Add(_compColorHint);
        _compDetailHost.Children.Add(_compColorRow);
        _compTol.ValueLiveChanged += v => EditSelectedComponent(c => c.Tolerance = v, false);
        _compTol.ValueCommitted += v => EditSelectedComponent(c => c.Tolerance = v, true);
        _compDetailHost.Children.Add(_compTol);

        _compLumLow.ValueLiveChanged += v => EditSelectedComponent(c => c.LumLow = Math.Min(v, c.LumHigh), false);
        _compLumLow.ValueCommitted += v => EditSelectedComponent(c => c.LumLow = Math.Min(v, c.LumHigh), true);
        _compLumHigh.ValueLiveChanged += v => EditSelectedComponent(c => c.LumHigh = Math.Max(v, c.LumLow), false);
        _compLumHigh.ValueCommitted += v => EditSelectedComponent(c => c.LumHigh = Math.Max(v, c.LumLow), true);
        _compLumSoft.ValueLiveChanged += v => EditSelectedComponent(c => c.LumSoft = v, false);
        _compLumSoft.ValueCommitted += v => EditSelectedComponent(c => c.LumSoft = v, true);
        _compDetailHost.Children.Add(_compLumLow);
        _compDetailHost.Children.Add(_compLumHigh);
        _compDetailHost.Children.Add(_compLumSoft);

        _compBrushRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        _compBrushRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        _compBrushClearBtn.Click += (_, _) => EditSelectedComponent(c => c.Strokes.Clear(), true);
        Grid.SetColumn(_compBrushCountText, 0);
        Grid.SetColumn(_compBrushClearBtn, 1);
        _compBrushRow.Children.Add(_compBrushCountText);
        _compBrushRow.Children.Add(_compBrushClearBtn);
        _compDetailHost.Children.Add(_compBrushRow);

        _compBrushRadius.ValueLiveChanged += v => { _brushRadius = v; if (!_binding) BrushSettingsChanged?.Invoke(_brushRadius, _brushFeather, _brushAutoMask); };
        _compBrushRadius.ValueCommitted += v => { _brushRadius = v; if (!_binding) BrushSettingsChanged?.Invoke(_brushRadius, _brushFeather, _brushAutoMask); };
        _compDetailHost.Children.Add(_compBrushRadius);

        _compAutoMaskChk.Click += (_, _) => { _brushAutoMask = _compAutoMaskChk.IsChecked == true; if (!_binding) BrushSettingsChanged?.Invoke(_brushRadius, _brushFeather, _brushAutoMask); };
        _compDetailHost.Children.Add(_compAutoMaskChk);

        _compFeather.ValueLiveChanged += v => EditSelectedComponent(c => c.Feather = v, false);
        _compFeather.ValueCommitted += v => EditSelectedComponent(c => c.Feather = v, true);
        _compDetailHost.Children.Add(_compFeather);

        _compRecomputeBtn.Click += (_, _) =>
        {
            if (_selectedMaskId is Guid mid && _selectedCompId is Guid cid)
                RecomputeAiComponentRequested?.Invoke(mid, cid);
        };
        _compDetailHost.Children.Add(_compRecomputeBtn);
    }

    private void AttachBoolOpFlyout(Button btn, MaskBoolOp op, string symbol)
    {
        btn.Content = $"{symbol} ▾";
        var flyout = new MenuFlyout();
        flyout.Opening += (_, _) =>
        {
            flyout.Items.Clear();
            foreach (var kind in CombinableKinds)
            {
                MaskKind captured = kind;
                var mi = new MenuFlyoutItem
                {
                    Text = LocalizationService.Tr(kind.Label()),
                    Icon = new FontIcon { FontFamily = new FontFamily("Segoe Fluent Icons"), Glyph = IconForKind(kind) }
                };
                mi.Click += (_, _) =>
                {
                    var comp = new MaskComponent { Op = op, Kind = captured, GradientVersion = 1 };
                    if (captured == MaskKind.LuminanceRange) { comp.LumLow = 0.0; comp.LumHigh = 0.55; }
                    EditSelectedMask(m => m.Components.Add(comp), true);
                    ComponentSelected?.Invoke(comp.Id);
                };
                flyout.Items.Add(mi);
            }
        };
        btn.Flyout = flyout;
    }

    private void RebuildAddMaskFlyout()
    {
        _addMaskFlyout.Items.Clear();
        foreach (var kind in AllKinds)
        {
            MaskKind captured = kind;
            var mi = new MenuFlyoutItem
            {
                Text = LocalizationService.Tr(kind.Label()),
                Icon = new FontIcon { FontFamily = new FontFamily("Segoe Fluent Icons"), Glyph = IconForKind(kind) }
            };
            mi.Click += (_, _) => CreateMaskRequested?.Invoke(captured);
            _addMaskFlyout.Items.Add(mi);
        }
    }

    private void RebuildLocalCurveFlyout()
    {
        _localCurveFlyout.Items.Clear();
        foreach (var (name, pts) in LocalCurvePresets)
        {
            var capturedPts = pts;
            var mi = new MenuFlyoutItem { Text = LocalizationService.Tr(name) };
            mi.Click += (_, _) =>
            {
                EditSelectedMask(m =>
                {
                    m.Adjust.Curve = capturedPts is null ? null : new ToneCurve(capturedPts.Select(p => (double[])p.Clone()));
                }, true);
            };
            _localCurveFlyout.Items.Add(mi);
        }
    }

    private void SelectMaskTool(MaskTool tool)
    {
        if (_binding) return;
        _maskTool = tool;
        _toolPosBtn.IsChecked = tool == MaskTool.Position;
        _toolPaintBtn.IsChecked = tool == MaskTool.Paint;
        _toolEraseBtn.IsChecked = tool == MaskTool.Erase;
        MaskToolChanged?.Invoke(tool);
    }

    public void RefreshSkyModelStatus()
    {
        bool installed = File.Exists(OptionalOnnxModel.Sky.ModelPath);
        _skyModelIcon.Foreground = installed
            ? new SolidColorBrush(Color.FromArgb(255, 86, 200, 120))
            : new SolidColorBrush(Color.FromArgb(165, 165, 165, 165));
        _skyModelText.Text = LocalizationService.Tr(installed ? "ONNX 天空模型已就绪" : "内置零模型天空分割");
        _skyRemoveBtn.Visibility = installed ? Visibility.Visible : Visibility.Collapsed;
    }

    public void RefreshText()
    {
        string Tr(string s) => LocalizationService.Tr(s);
        _addMaskLabel.Text = Tr("新建蒙版");
        ToolTipService.SetToolTip(_toggleOverlayBtn, Tr("显示或隐藏当前蒙版"));
        _renameBtn.Content = Tr("重命名…");
        _resetAdjBtn.Content = Tr("复位调整");
        _showOverlayChk.Content = Tr("显示选区");
        ToolTipService.SetToolTip(_toolPosBtn, Tr("定位与取样"));
        ToolTipService.SetToolTip(_toolPaintBtn, Tr("添加选区"));
        ToolTipService.SetToolTip(_toolEraseBtn, Tr("擦除选区"));
        _toolBrushRadius.RefreshText();
        _toolBrushFeather.RefreshText();
        _toolAutoMaskChk.Content = Tr("自动边缘吸附");
        _refineEdgesChk.Content = Tr("AI 边缘精修 (Guided Filter)");
        _skyRemoveBtn.Content = Tr("移除");
        _skyImportBtn.Content = Tr("导入…");
        RefreshSkyModelStatus();
        _boolTitleText.Text = Tr("布尔子蒙版");
        ToolTipService.SetToolTip(_boolAddBtn, Tr("添加"));
        ToolTipService.SetToolTip(_boolSubBtn, Tr("减去"));
        ToolTipService.SetToolTip(_boolIntBtn, Tr("交叉"));
        _compLinearHint.Text = Tr("可在画布直接拖动手柄调整渐变范围与方向");
        _compRx.RefreshText();
        _compRy.RefreshText();
        _compRot.RefreshText();
        _compFeather.RefreshText();
        _compColorHint.Text = Tr("拖动画面取色");
        _compTol.RefreshText();
        _compLumLow.RefreshText();
        _compLumHigh.RefreshText();
        _compLumSoft.RefreshText();
        _compBrushClearBtn.Content = Tr("清空");
        _compBrushRadius.RefreshText();
        _compAutoMaskChk.Content = Tr("自动边缘吸附");
        _compRecomputeBtn.Content = Tr("重算 AI 子蒙版");
        _recomputeAiBtn.Content = Tr("重算 AI 蒙版");
        _baseColorHint.Text = Tr("取样色（也可直接在画布上拖）");
        _baseTol.RefreshText();
        _baseLumLow.RefreshText();
        _baseLumHigh.RefreshText();
        _baseLumSoft.RefreshText();
        _baseBrushRadius.RefreshText();
        _baseRadialRx.RefreshText();
        _baseRadialRy.RefreshText();
        _baseRadialRot.RefreshText();
        _baseFeather.RefreshText();
        foreach (var s in _adjSliders.Values) s.RefreshText();
        _localHueShift.RefreshText();
        _localCurveTitle.Text = Tr("局部曲线");
        ToolTipService.SetToolTip(_localCurveExpandBtn, Tr("展开局部曲线编辑器"));
        _localCurveResetBtn.Content = Tr("复位局部曲线");
        _localPcTitle.Text = Tr("局部点颜色");
        _localPcEnabledChk.Content = Tr("启用");
        ToolTipService.SetToolTip(_localPcDeleteBtn, Tr("清除局部点颜色"));
        _localPcHue.RefreshText();
        _localPcChroma.RefreshText();
        _localPcLuma.RefreshText();
        _localPcRange.RefreshText();
        _localLutTitle.Text = Tr("局部 LUT");
        _localLutMenu.RefreshText();
        _localLutStrength.RefreshText();

        _cardsSig = string.Empty;
        _compsSig = string.Empty;
        if (_masks.Count > 0 || _selectedMaskId.HasValue)
            Bind(_masks, _hasPhoto);
        else
            _hintText.Text = Tr(GetHintText(null));
    }

    // --- Inline Local Curve Editor ---
    private const double CurveInset = 8.0;

    private void SetupLocalCurveCanvas()
    {
        _localCurveCanvas.SizeChanged += (_, e) =>
        {
            _localCurveCanvas.Clip = new RectangleGeometry { Rect = new Rect(0, 0, e.NewSize.Width, e.NewSize.Height) };
            RedrawLocalCurve();
        };
        _localCurveCanvas.PointerPressed += (_, e) =>
        {
            double w = _localCurveCanvas.ActualWidth - CurveInset * 2;
            double h = _localCurveCanvas.ActualHeight - CurveInset * 2;
            if (w <= 10 || h <= 10) return;
            var pos = e.GetCurrentPoint(_localCurveCanvas).Position;
            double nx = Math.Clamp((pos.X - CurveInset) / w, 0, 1);
            double ny = Math.Clamp(1.0 - (pos.Y - CurveInset) / h, 0, 1);
            int? hit = NearestCurvePoint(nx, ny, w, h);
            if (hit.HasValue)
            {
                var now = DateTime.UtcNow;
                bool dbl = _localCurveLastIdx == hit.Value && (now - _localCurveLastClick).TotalMilliseconds < 350;
                _localCurveLastIdx = hit.Value;
                _localCurveLastClick = now;
                if (dbl && hit.Value > 0 && hit.Value < _localCurvePts.Count - 1)
                {
                    _localCurvePts.RemoveAt(hit.Value);
                    _localCurveDragIdx = null;
                    RedrawLocalCurve();
                    CommitLocalCurve(true);
                    return;
                }
                _localCurveDragIdx = hit.Value;
            }
            else if (nx > 0.01 && nx < 0.99)
            {
                _localCurvePts.Add([nx, ny]);
                _localCurvePts.Sort((a, b) => a[0].CompareTo(b[0]));
                _localCurveDragIdx = _localCurvePts.FindIndex(pt => Math.Abs(pt[0] - nx) < 1e-6);
                RedrawLocalCurve();
                CommitLocalCurve(false);
            }
            _localCurveCanvas.CapturePointer(e.Pointer);
        };
        _localCurveCanvas.PointerMoved += (_, e) =>
        {
            if (!_localCurveDragIdx.HasValue) return;
            double w = _localCurveCanvas.ActualWidth - CurveInset * 2;
            double h = _localCurveCanvas.ActualHeight - CurveInset * 2;
            if (w <= 10 || h <= 10) return;
            var pos = e.GetCurrentPoint(_localCurveCanvas).Position;
            double nx = Math.Clamp((pos.X - CurveInset) / w, 0, 1);
            double ny = Math.Clamp(1.0 - (pos.Y - CurveInset) / h, 0, 1);
            int idx = _localCurveDragIdx.Value;
            if (idx == 0) nx = 0;
            else if (idx == _localCurvePts.Count - 1) nx = 1;
            else
            {
                double lo = _localCurvePts[idx - 1][0] + 0.005;
                double hi = _localCurvePts[idx + 1][0] - 0.005;
                nx = lo <= hi ? Math.Clamp(nx, lo, hi) : (_localCurvePts[idx - 1][0] + _localCurvePts[idx + 1][0]) * 0.5;
            }
            _localCurvePts[idx] = [nx, ny];
            RedrawLocalCurve();
            CommitLocalCurve(false);
        };
        _localCurveCanvas.PointerReleased += (_, e) =>
        {
            _localCurveCanvas.ReleasePointerCapture(e.Pointer);
            if (_localCurveDragIdx.HasValue) { _localCurveDragIdx = null; CommitLocalCurve(true); }
        };
        _localCurveCanvas.PointerCaptureLost += (_, _) =>
        {
            if (_localCurveDragIdx.HasValue) { _localCurveDragIdx = null; CommitLocalCurve(true); }
        };
    }

    private void CommitLocalCurve(bool commit)
    {
        var curve = new ToneCurve(_localCurvePts);
        EditSelectedMask(m => m.Adjust.Curve = curve.IsIdentity ? null : curve, commit);
    }

    private int? NearestCurvePoint(double nx, double ny, double w, double h)
    {
        int? best = null;
        double bestD = 14.0;
        for (int i = 0; i < _localCurvePts.Count; i++)
        {
            double d = double.Hypot((_localCurvePts[i][0] - nx) * w, (_localCurvePts[i][1] - ny) * h);
            if (d < bestD) { bestD = d; best = i; }
        }
        return best;
    }

    private void RedrawLocalCurve()
    {
        bool dark = ActualTheme != ElementTheme.Light;
        _localCurveBorder.Background = new SolidColorBrush(dark ? Color.FromArgb(255, 22, 22, 22) : Color.FromArgb(255, 244, 244, 244));
        _localCurveBorder.BorderBrush = new SolidColorBrush(dark ? Color.FromArgb(255, 48, 48, 48) : Color.FromArgb(255, 210, 210, 210));
        _localCurveCanvas.Children.Clear();
        double cw = _localCurveCanvas.ActualWidth;
        double ch = _localCurveCanvas.ActualHeight;
        if (cw <= CurveInset * 2 || ch <= CurveInset * 2) return;
        double pw = cw - CurveInset * 2, ph = ch - CurveInset * 2;
        var gridBrush = new SolidColorBrush(dark ? Color.FromArgb(38, 255, 255, 255) : Color.FromArgb(38, 0, 0, 0));
        for (int i = 0; i <= 4; i++)
        {
            double x = CurveInset + pw * i / 4.0, y = CurveInset + ph * i / 4.0;
            _localCurveCanvas.Children.Add(new Line { X1 = x, Y1 = CurveInset, X2 = x, Y2 = CurveInset + ph, Stroke = gridBrush, StrokeThickness = 1 });
            _localCurveCanvas.Children.Add(new Line { X1 = CurveInset, Y1 = y, X2 = CurveInset + pw, Y2 = y, Stroke = gridBrush, StrokeThickness = 1 });
        }
        _localCurveCanvas.Children.Add(new Line
        {
            X1 = CurveInset, Y1 = CurveInset + ph, X2 = CurveInset + pw, Y2 = CurveInset,
            Stroke = gridBrush, StrokeDashArray = new DoubleCollection { 4, 4 }, StrokeThickness = 1
        });
        var curve = new ToneCurve(_localCurvePts);
        var accent = new SolidColorBrush(ThemeService.BrandGold);
        var pts = new PointCollection();
        for (int i = 0; i <= 48; i++)
        {
            double x = i / 48.0;
            pts.Add(new Point(CurveInset + x * pw, CurveInset + (1.0 - curve.Evaluate(x)) * ph));
        }
        _localCurveCanvas.Children.Add(new Polyline { Points = pts, Stroke = accent, StrokeThickness = 1.8 });
        foreach (var pt in _localCurvePts)
        {
            var dot = new Ellipse { Width = 8, Height = 8, Fill = new SolidColorBrush(Colors.White), Stroke = accent, StrokeThickness = 1.8 };
            Canvas.SetLeft(dot, CurveInset + pt[0] * pw - 4);
            Canvas.SetTop(dot, CurveInset + (1.0 - pt[1]) * ph - 4);
            _localCurveCanvas.Children.Add(dot);
        }
    }

    // --- Helpers ---
    private void EditSelectedMask(Action<Mask> action, bool commit)
    {
        if (_binding || _selectedMaskId is not Guid id) return;
        EditMaskById(id, action, commit);
    }

    private void EditMaskById(Guid id, Action<Mask> action, bool commit)
    {
        EditRequested?.Invoke(p =>
        {
            var target = p.Masks.FirstOrDefault(m => m.Id == id);
            if (target != null) action(target);
        }, commit);
    }

    private void EditSelectedComponent(Action<MaskComponent> action, bool commit)
    {
        if (_binding || _selectedMaskId is not Guid mid || _selectedCompId is not Guid cid) return;
        EditComponentById(cid, action, commit);
    }

    private void EditComponentById(Guid cid, Action<MaskComponent> action, bool commit)
    {
        if (_selectedMaskId is not Guid mid) return;
        EditMaskById(mid, m =>
        {
            var c = m.Components.FirstOrDefault(x => x.Id == cid);
            if (c != null) action(c);
        }, commit);
    }

    private static void DetachElement(FrameworkElement element)
    {
        if (element.Parent is Panel parent)
            parent.Children.Remove(element);
    }

    private static SolidColorBrush BrushFromRgb(double[]? rgb)
    {
        double r = rgb is { Length: > 0 } ? Math.Clamp(rgb[0], 0, 1) : 0.5;
        double g = rgb is { Length: > 1 } ? Math.Clamp(rgb[1], 0, 1) : 0.5;
        double b = rgb is { Length: > 2 } ? Math.Clamp(rgb[2], 0, 1) : 0.5;
        return new SolidColorBrush(Color.FromArgb(255, (byte)Math.Round(r * 255), (byte)Math.Round(g * 255), (byte)Math.Round(b * 255)));
    }

    private static string OpSymbol(MaskBoolOp op) => op switch
    {
        MaskBoolOp.Subtract => "−",
        MaskBoolOp.Intersect => "∩",
        _ => "+"
    };

    private static string OpLabel(MaskBoolOp op) => op switch
    {
        MaskBoolOp.Subtract => "减去",
        MaskBoolOp.Intersect => "交叉",
        _ => "添加"
    };

    private static string IconForKind(MaskKind kind) => kind switch
    {
        MaskKind.Linear => "\uE74A",
        MaskKind.Radial => "\uE81D",
        MaskKind.Brush => "\uE70F",
        MaskKind.ColorRange => "\uEF3C",
        MaskKind.LuminanceRange => "\uE706",
        MaskKind.Subject => "\uE7EF",
        MaskKind.Person => "\uE77B",
        MaskKind.Foreground => "\uE8C6",
        MaskKind.Sky => "\uE753",
        MaskKind.Background => "\uE8B9",
        MaskKind.FaceSkin => "\uE76E",
        MaskKind.BodySkin => "\uE8D4",
        MaskKind.Eyes => "\uE7B3",
        MaskKind.Eyebrows => "\uE945",
        MaskKind.Lips => "\uE8BD",
        MaskKind.Teeth => "\uE734",
        MaskKind.Hair => "\uE779",
        MaskKind.Clothes => "\uE7BF",
        MaskKind.Depth => "\uE81E",
        _ => "\uE81E"
    };

    private static string GetHintText(Mask? m)
    {
        if (m is null) return "点上方按钮新建一个蒙版，然后在这里给它单独设参数";
        return m.Kind switch
        {
            MaskKind.Brush => "已在画笔模式：直接在画布上按住拖动涂抹（一次拖动算一笔）；调「笔刷」改大小、「羽化」改边缘软硬",
            MaskKind.Linear => "从「新建蒙版」选择线性渐变后，在画布上拖出三线渐变；拖中心移动，拖端点改宽度，拖旋转柄改变方向",
            MaskKind.Radial => "从「新建蒙版」选择径向渐变后，在画布上拖出椭圆；拖中心移动，拖横/竖边缩放，拖旋转柄改变角度，羽化控制内外过渡",
            MaskKind.ColorRange => "在画布上按住拖动，取哪点算哪点的颜色；「容差」控制收进来的颜色范围",
            MaskKind.LuminanceRange => "在画布上按住拖动取样亮度；也可用下面的上下界滑块手动框定",
            MaskKind.Subject => "系统视觉模型算显著性主体（本地跑，不联网），第一次算要等一两秒，结果会缓存",
            MaskKind.Person => "系统人物分割（本地跑），自动圈出画面里的人；换图或结果不准时点「重算」",
            MaskKind.Foreground => "前景实例抠图（本地跑）：软边 float 蒙版，可直接在导出时选「透明背景抠图」；结果不准点「重算」",
            MaskKind.Sky => "AI 天空分割：自动识别天空区域并支持布尔子蒙版加减与 Guided Filter 边缘精修",
            MaskKind.Background => "自动反选非前景主体区域，适合独立压暗背景或虚化/冷暖分离",
            MaskKind.FaceSkin => "人脸皮肤语义分割（本地关键点驱动），适合美肤调色而不影响五官",
            MaskKind.BodySkin => "身体裸露皮肤分割（结合人物轮廓与肤色识别），适合匀称身体肤色",
            MaskKind.Eyes => "眼睛与虹膜定位蒙版，适合局部提亮眼神光与清晰度",
            MaskKind.Eyebrows => "眉毛轮廓语义分割，适合局部加深立体感与自然修整",
            MaskKind.Lips => "嘴唇语义分割，单独调整唇色饱和度或红润度",
            MaskKind.Teeth => "牙齿语义分割，配合高饱和压低或曝光微提快速自然亮白",
            MaskKind.Hair => "发丝/头顶部语义分割，可开启 Guided Filter 提升发丝过渡精度",
            MaskKind.Clothes => "人物服装分割（扣除头脸与裸露皮肤），独立调整衣物颜色与质感",
            MaskKind.Depth => "散景深度涂绘：在画布上把想虚化的背景涂白、要清晰的主体留黑；配合「焦外散景」强度使用",
            _ => "点上方按钮新建一个蒙版，然后在这里给它单独设参数"
        };
    }
}
