using Microsoft.UI;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Microsoft.UI.Xaml.Shapes;
using Phos.App.Interop;
using Phos.App.Services;
using Phos.Core.Models;
using Phos.Core.Services;
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices.WindowsRuntime;
using Windows.Foundation;
using Windows.UI;

namespace Phos.App.Controls;

public sealed class MultiViewCanvas : Grid
{
    public SwapChainPanel SwapChainHost { get; }
    private readonly Canvas _overlayCanvas;
    private readonly Grid _gridViewHost;
    private readonly ScrollViewer _gridScroll;
    private readonly Grid _compareHost;
    private readonly StackPanel _floatingCropBar;
    private readonly Border _bottomCropBar;
    private readonly LevelRulerControl _bottomCropRuler = new(compact: true) { Width = 380 };
    private readonly CheckBox _bottomCropConstrainChk = new() { FontSize = 10.5, MinWidth = 0, Foreground = new SolidColorBrush(Color.FromArgb(230, 255, 255, 255)) };
    private readonly TextBlock _bottomCropDimsText = new() { FontFamily = new FontFamily("Consolas"), FontSize = 10, Foreground = new SolidColorBrush(Color.FromArgb(185, 255, 255, 255)) };
    private bool _cropBarSuppress;
    private readonly Border _softProofBanner;
    private readonly ComboBox _spProfileCombo = new() { MinWidth = 148, MaxWidth = 180, FontSize = 11 };
    private readonly ToggleButton _spIntentBtn = new() { FontSize = 10.5, Height = 24, MinHeight = 24, Padding = new Thickness(7, 0, 7, 0), CornerRadius = new CornerRadius(12) };
    private readonly CheckBox _spPaperChk = new() { FontSize = 10.5, MinWidth = 0, Padding = new Thickness(4, 0, 0, 0) };
    private readonly CheckBox _spGamutChk = new() { FontSize = 10.5, MinWidth = 0, Padding = new Thickness(4, 0, 0, 0) };
    private readonly Button _spImportBtn = new() { FontSize = 10.5, Height = 24, MinHeight = 24, Padding = new Thickness(7, 0, 7, 0), CornerRadius = new CornerRadius(12) };
    private readonly Button _spCloseBtn = new() { Content = "✕", FontSize = 10, Width = 22, MinWidth = 22, Height = 22, MinHeight = 22, Padding = new Thickness(0), CornerRadius = new CornerRadius(11) };
    private readonly TextBlock _spTitleLbl = new() { FontSize = 11, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, VerticalAlignment = VerticalAlignment.Center };
    private bool _spSuppress;
    private bool _spEnabled;
    private string _spProfileId = "sRGB";
    private string _spIntent = "perceptual";
    private bool _spPaperInk;
    private bool _spGamutWarn;
    private string _lastSpProfilesSig = string.Empty;

    private readonly Grid _splitCompareOverlay;
    private readonly Border _splitLine;
    private readonly Slider _splitSlider;
    private readonly Grid _emptyPlaceholder;
    private readonly TextBlock _emptyTitle;
    private readonly TextBlock _emptySubtitle;
    private readonly Button _emptyOpenFolderBtn;
    private readonly Button _emptyOpenPhotosBtn;
    private readonly TextBlock _statusBadge;
    private Thickness _safeInsets = new(236, 64, 332, 38);

    // Viewport state
    private double _zoomScale = 1.0; // >1 zooms in beyond fit
    private double _panNormX = 0.0;  // viewport shift in normalized viewport units
    private double _panNormY = 0.0;
    private bool _fillViewport = false;
    private float _lastImgX, _lastImgY, _lastImgW = 1, _lastImgH = 1;
    private int _renderedW = 100, _renderedH = 100;

    // Interaction state
    private Stroke? _maskStroke;
    private uint? _maskPointer;
    private Polyline? _maskPreview;
    private bool _panning;
    private Point _panStart;
    private double _panStartX, _panStartY;

    // Crop drag state
    private string? _cropHandle;
    private Point _cropDragStart;
    private double _cropOrigX, _cropOrigY, _cropOrigW, _cropOrigH;
    private double _rotateStartAngle;
    private double _rotateStartStraighten;
    private double? _cropAspectRatio;
    private bool _cropAspectLocked;
    private int _sourceW = 100, _sourceH = 100;

    // Straighten line & Guided Upright interactive state
    private bool _levelDragging;
    private bool _straightenLineMode;
    private Point? _lineDragStart;
    private Point? _lineDragCurrent;

    private bool _uprightGuideMode;
    private double[]? _uprightHom;
    private double[]? _uprightInvHom;
    private double _uprightSrcW = 1, _uprightSrcH = 1, _uprightOutW = 1, _uprightOutH = 1;
    private UprightGuide? _draftUprightGuide;
    private (Guid id, bool isEnd)? _draggingUprightHandle;

    private bool _cropMode;
    private bool _lensGrid;
    private bool _splitCompare;
    private double _splitPos = 0.5;
    private EditParams _params = new();
    private bool _hasImage;
    private bool _constrainRotateCrop = true;
    private string? _activeDropRole;

    // Interactive Mask state (1:1 parity with Views.swift MaskOverlay & canvasGesture)
    private Mask? _selectedMask;
    private MaskComponent? _selectedMaskComp;
    private MaskTool _maskTool = MaskTool.Position;
    private MaskKind? _maskDrawingKind;
    private bool _showMaskHandles;
    private double _maskBrushRadius = 0.05;
    private double _maskBrushFeather = 0.5;
    private bool _maskBrushAutoMask;
    private Mask? _maskDraft;
    private Mask? _maskDrawingBase;
    private Point? _maskDrawingStart;
    private MaskDragSession? _maskDragSession;
    private MaskControlHandle? _maskDragHandle;
    private bool _maskDragIsComponent;
    private bool _maskColorSampling;
    private bool _maskBrushPainting;
    private bool _maskBrushRefining;
    private Guid? _maskBrushCompId;
    private Point? _maskBrushLastNorm;
    private Stroke? _activeMaskPaintStroke;

    public Func<Stroke?>? BeginMaskStroke { get; set; }
    public event Action<Stroke>? MaskStrokeCommitted;
    public Func<double, double, double[]?>? SampleCanvasRgb { get; set; }
    public event Action<Mask>? MaskDraftChanged;
    public event Action<Mask>? MaskDraftCommitted;
    public event Action<Mask, bool, bool>? MaskGeometryChanged;
    public event Action<double, double, Guid?, bool>? MaskColorSampleRequested;
    public event Action<Stroke, bool, Guid?, bool, bool>? MaskPaintStrokeUpdated;

    private TextBlock? _cropCaptionLabel;
    private TextBlock? _cropDimsLabel;
    private ToggleButton? _cropLockAspectBtn;
    private Button? _cropResetBtn;
    private Button? _cropLineBtn;
    private Button? _cropAutoLevelBtn;
    private Button? _cropCancelBtn;
    private Button? _cropDoneBtn;

    public event Action? ViewportRenderRequested;
    public event Action<double, double>? ImagePointClicked; // normalized [0..1] top-down inside displayed image rect
    public event Action<double, double, double, double, bool>? CropRectChanged; // (x, yMac, w, h, commit)
    public event Action<string, double?>? CropAspectPresetRequested;
    public event Action? CropAspectFlipRequested;
    public event Action<bool>? CropAspectLockToggled;
    public event Action? CropResetRequested;
    public event Action<double, bool>? StraightenAngleChanged;
    public event Action<bool>? LevelDragStateChanged;
    public event Action<bool>? ConstrainRotateToggled;
    public event Action<double>? StraightenLineCompleted;
    public event Action? StraightenLineToggleRequested;
    public event Action<List<UprightGuide>, bool>? UprightGuidesChanged;
    public event Action<bool, string, string, bool, bool>? SoftProofChanged;
    public event Action? ImportIccRequested;
    public event Action? CropAccepted;
    public event Action? CropCancelled;
    public event Action<int>? CropRotateRequested;
    public event Action? CropFlipRequested;
    public event Action? CropAutoStraightenRequested;
    public event Action<double>? SplitPositionChanged;
    public event Action<int>? GridPhotoActivated;
    public event Action? LockReferenceRequested;
    public event Action? BackToSingleRequested;
    public event Action? EmptyOpenFolderRequested;
    public event Action? EmptyOpenPhotosRequested;

    public MultiViewCanvas()
    {
        SizeChanged += (_, e) => Clip = new RectangleGeometry { Rect = new Rect(0, 0, e.NewSize.Width, e.NewSize.Height) };

        SwapChainHost = new SwapChainPanel
        {
            HorizontalAlignment = HorizontalAlignment.Stretch,
            VerticalAlignment = VerticalAlignment.Stretch
        };
        Children.Add(SwapChainHost);

        _overlayCanvas = new Canvas { IsHitTestVisible = true, Background = new SolidColorBrush(Colors.Transparent) };
        _overlayCanvas.PointerPressed += OnCanvasPointerPressed;
        _overlayCanvas.PointerMoved += OnCanvasPointerMoved;
        _overlayCanvas.PointerReleased += OnCanvasPointerReleased;
        _overlayCanvas.PointerCaptureLost += (_, e) =>
        {
            _panning = false;
            _cropHandle = null;
            _activeDropRole = null;
            _lineDragStart = null;
            _lineDragCurrent = null;
            _draggingUprightHandle = null;
            if (_draftUprightGuide != null)
            {
                _draftUprightGuide = null;
                RebuildOverlays();
            }
            if (_maskDrawingBase != null)
            {
                _maskDrawingBase = null;
                _maskDrawingStart = null;
                _maskDraft = null;
                RebuildOverlays();
            }
            if (_maskDragSession != null)
            {
                var committed = _maskDragSession.BaseMask;
                bool isComp = _maskDragIsComponent;
                _maskDragSession = null;
                _maskDragHandle = null;
                MaskGeometryChanged?.Invoke(committed, isComp, true);
            }
            if (_maskColorSampling)
            {
                _maskColorSampling = false;
            }
            if (_maskBrushPainting)
            {
                var finished = _activeMaskPaintStroke;
                bool refFlag = _maskBrushRefining;
                Guid? cId = _maskBrushCompId;
                _maskBrushPainting = false;
                _activeMaskPaintStroke = null;
                _maskBrushLastNorm = null;
                if (finished != null)
                    MaskPaintStrokeUpdated?.Invoke(finished, refFlag, cId, true, true);
            }
            if (_maskPointer == e.Pointer.PointerId) FinishMaskStroke(commit: false);
        };
        _overlayCanvas.PointerWheelChanged += OnCanvasWheel;
        Children.Add(_overlayCanvas);

        _emptyTitle = new TextBlock
        {
            Text = "Phos",
            FontSize = 20,
            FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
            HorizontalAlignment = HorizontalAlignment.Center
        };
        _emptySubtitle = new TextBlock
        {
            FontSize = 12,
            Opacity = 0.65,
            HorizontalAlignment = HorizontalAlignment.Center,
            TextAlignment = TextAlignment.Center
        };
        _emptyOpenFolderBtn = new Button
        {
            FontSize = 12,
            Padding = new Thickness(14, 6, 14, 6),
            CornerRadius = new CornerRadius(7),
            Background = new SolidColorBrush(ThemeService.BrandGold),
            Foreground = new SolidColorBrush(Colors.Black),
            FontWeight = Microsoft.UI.Text.FontWeights.SemiBold
        };
        _emptyOpenFolderBtn.Click += (_, _) => EmptyOpenFolderRequested?.Invoke();
        _emptyOpenPhotosBtn = new Button
        {
            FontSize = 12,
            Padding = new Thickness(14, 6, 14, 6),
            CornerRadius = new CornerRadius(7)
        };
        _emptyOpenPhotosBtn.Click += (_, _) => EmptyOpenPhotosRequested?.Invoke();

        var emptyStack = new StackPanel
        {
            Spacing = 10,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
            Children =
            {
                new FontIcon
                {
                    FontFamily = new FontFamily("Segoe Fluent Icons"),
                    Glyph = "\uE722",
                    FontSize = 34,
                    Foreground = new SolidColorBrush(ThemeService.BrandGold),
                    HorizontalAlignment = HorizontalAlignment.Center
                },
                _emptyTitle,
                _emptySubtitle,
                new StackPanel
                {
                    Orientation = Orientation.Horizontal,
                    Spacing = 8,
                    HorizontalAlignment = HorizontalAlignment.Center,
                    Margin = new Thickness(0, 6, 0, 0),
                    Children = { _emptyOpenFolderBtn, _emptyOpenPhotosBtn }
                }
            }
        };
        _emptyPlaceholder = new Grid
        {
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center
        };
        _emptyPlaceholder.Children.Add(emptyStack);
        Children.Add(_emptyPlaceholder);

        _statusBadge = new TextBlock
        {
            FontSize = 11,
            Padding = new Thickness(10, 4, 10, 4),
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Top,
            Margin = new Thickness(0, 66, 0, 0),
            Visibility = Visibility.Collapsed,
            IsHitTestVisible = false
        };
        Children.Add(_statusBadge);

        // Split compare line & slider
        _splitLine = new Border
        {
            Width = 2,
            Background = new SolidColorBrush(Color.FromArgb(220, 255, 255, 255)),
            HorizontalAlignment = HorizontalAlignment.Left,
            VerticalAlignment = VerticalAlignment.Stretch,
            IsHitTestVisible = false
        };
        _splitSlider = new Slider
        {
            Minimum = 0.05,
            Maximum = 0.95,
            StepFrequency = 0.01,
            Value = 0.5,
            Width = 200,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Bottom,
            Margin = new Thickness(0, 0, 0, 14),
            Foreground = new SolidColorBrush(ThemeService.BrandGold)
        };
        _splitSlider.ValueChanged += (_, e) =>
        {
            _splitPos = e.NewValue;
            PositionSplitLine();
            SplitPositionChanged?.Invoke(_splitPos);
        };
        _splitCompareOverlay = new Grid { Visibility = Visibility.Collapsed };
        _splitCompareOverlay.Children.Add(_splitLine);
        _splitCompareOverlay.Children.Add(_splitSlider);
        Children.Add(_splitCompareOverlay);

        // Floating Crop Bars (top ratios/actions + bottom precision LevelRuler matching Views.swift)
        _floatingCropBar = BuildFloatingCropBar();
        Children.Add(_floatingCropBar);
        _bottomCropBar = BuildBottomCropBar();
        Children.Add(_bottomCropBar);

        // Floating Soft Proofing Banner (Shift+S)
        _softProofBanner = BuildSoftProofBanner();
        Children.Add(_softProofBanner);

        // Grid view (G)
        _gridScroll = new ScrollViewer { HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
        _gridViewHost = new Grid { Visibility = Visibility.Collapsed, Padding = new Thickness(12) };
        _gridViewHost.Children.Add(_gridScroll);
        Children.Add(_gridViewHost);

        // Compare / Survey / Reference view (C / N / Shift+R)
        _compareHost = new Grid { Visibility = Visibility.Collapsed, Padding = new Thickness(12) };
        Children.Add(_compareHost);

        ActualThemeChanged += (_, _) => UpdateTheme();
        SizeChanged += (_, _) => { RebuildOverlays(); PositionSplitLine(); };
        Loaded += (_, _) => { LocalizationService.Shared.LanguageChanged -= RefreshText; LocalizationService.Shared.LanguageChanged += RefreshText; };
        Unloaded += (_, _) => LocalizationService.Shared.LanguageChanged -= RefreshText;

        UpdateTheme();
        RefreshText();
    }

    public bool FillViewport
    {
        get => _fillViewport;
        set { _fillViewport = value; }
    }

    public Thickness SafeInsets
    {
        get => _safeInsets;
        set
        {
            _safeInsets = value;
            _gridViewHost.Padding = new Thickness(value.Left + 4, value.Top, value.Right + 4, value.Bottom);
            _compareHost.Padding = new Thickness(value.Left + 4, value.Top, value.Right + 4, value.Bottom);
            _emptyPlaceholder.Margin = value;
            _statusBadge.Margin = new Thickness(value.Left, value.Top + 6, value.Right, 0);
            _floatingCropBar.Margin = new Thickness(value.Left, value.Top + 6, value.Right, 0);
            _bottomCropBar.Margin = new Thickness(value.Left, 0, value.Right, value.Bottom + 10);
            _softProofBanner.Margin = new Thickness(value.Left, value.Top + 6, value.Right, 0);
        }
    }

    public double ZoomScale => _zoomScale;
    public void ResetZoomPan()
    {
        _zoomScale = 1.0;
        _panNormX = 0.0;
        _panNormY = 0.0;
        ViewportRenderRequested?.Invoke();
    }

    public void SetRenderedDimensions(int w, int h)
    {
        _renderedW = Math.Max(1, w);
        _renderedH = Math.Max(1, h);
    }

    public (float x, float y, float w, float h) ComputeImageNormRect(bool oneToOne)
    {
        double vw = Math.Max(1.0, ActualWidth);
        double vh = Math.Max(1.0, ActualHeight);
        double imgAspect = (double)_renderedW / _renderedH;
        double viewAspect = vw / vh;

        double wNorm, hNorm, centerX = 0.5, centerY = 0.5;
        if (oneToOne)
        {
            wNorm = _renderedW / vw;
            hNorm = _renderedH / vh;
        }
        else if (_fillViewport)
        {
            if (imgAspect > viewAspect) { hNorm = 1.0; wNorm = imgAspect / viewAspect; }
            else { wNorm = 1.0; hNorm = viewAspect / imgAspect; }
            wNorm *= _zoomScale;
            hNorm *= _zoomScale;
        }
        else
        {
            double safeLeft = _safeInsets.Left;
            double safeTop = _safeInsets.Top;
            double safeW = Math.Max(64.0, vw - safeLeft - _safeInsets.Right);
            double safeH = Math.Max(64.0, vh - safeTop - _safeInsets.Bottom);
            double safeAspect = safeW / safeH;

            double fitW, fitH;
            double margin = 0.96;
            if (imgAspect > safeAspect) { fitW = safeW * margin; fitH = fitW / imgAspect; }
            else { fitH = safeH * margin; fitW = fitH * imgAspect; }

            wNorm = (fitW / vw) * _zoomScale;
            hNorm = (fitH / vh) * _zoomScale;
            centerX = (safeLeft + safeW * 0.5) / vw;
            centerY = (safeTop + safeH * 0.5) / vh;
        }

        double x = centerX - wNorm * 0.5 + _panNormX;
        double y = centerY - hNorm * 0.5 + _panNormY;
        _lastImgX = (float)x;
        _lastImgY = (float)y;
        _lastImgW = (float)wNorm;
        _lastImgH = (float)hNorm;
        return (_lastImgX, _lastImgY, _lastImgW, _lastImgH);
    }

    public void UpdateSingleState(bool hasImage, EditParams p, bool cropMode, bool lensGrid, bool splitCompare, double splitPos, string? topBadge,
        bool levelDragging = false, bool straightenLineMode = false, bool uprightGuideMode = false,
        double? cropAspectRatio = null, bool cropAspectLocked = false, int sourceW = 0, int sourceH = 0,
        bool constrainRotateCrop = true)
    {
        _hasImage = hasImage;
        _params = p.Clone();
        _cropMode = cropMode;
        _lensGrid = lensGrid;
        _splitCompare = splitCompare;
        _splitPos = splitPos;
        _levelDragging = levelDragging;
        _straightenLineMode = straightenLineMode;
        _uprightGuideMode = uprightGuideMode;
        _cropAspectRatio = cropAspectRatio;
        _cropAspectLocked = cropAspectLocked;
        _constrainRotateCrop = constrainRotateCrop;
        if (sourceW > 0 && sourceH > 0) { _sourceW = sourceW; _sourceH = sourceH; }

        _emptyPlaceholder.Visibility = hasImage ? Visibility.Collapsed : Visibility.Visible;
        _floatingCropBar.Visibility = hasImage && cropMode ? Visibility.Visible : Visibility.Collapsed;
        _bottomCropBar.Visibility = hasImage && cropMode ? Visibility.Visible : Visibility.Collapsed;
        _softProofBanner.Visibility = hasImage && _spEnabled && !cropMode ? Visibility.Visible : Visibility.Collapsed;
        _splitCompareOverlay.Visibility = hasImage && splitCompare ? Visibility.Visible : Visibility.Collapsed;

        _cropBarSuppress = true;
        try
        {
            if (_cropLockAspectBtn != null) _cropLockAspectBtn.IsChecked = cropAspectLocked;
            _bottomCropRuler.BindState(p.Straighten, straightenLineMode, constrainRotateCrop);
            _bottomCropConstrainChk.IsChecked = constrainRotateCrop;
        }
        finally { _cropBarSuppress = false; }

        if (hasImage)
        {
            var (pw, ph) = CropGeometryMath.PreStraightenSize(_sourceW, _sourceH, _params.Rotation);
            int cw = Math.Max(1, (int)Math.Round(pw * _params.CropW));
            int ch = Math.Max(1, (int)Math.Round(ph * _params.CropH));
            if (_cropDimsLabel != null) _cropDimsLabel.Text = $"{cw} × {ch}";
            _bottomCropDimsText.Text = $"{cw} × {ch} px";
        }

        if (!string.IsNullOrEmpty(topBadge) && !_spEnabled)
        {
            _statusBadge.Text = topBadge;
            _statusBadge.Visibility = Visibility.Visible;
        }
        else
        {
            _statusBadge.Visibility = Visibility.Collapsed;
        }

        RebuildOverlays();
        PositionSplitLine();
    }

    public void UpdateMaskCanvasState(Mask? selectedMask, MaskComponent? selectedComponent, MaskTool tool,
        MaskKind? drawingKind, bool showHandles, double brushRadius, double brushFeather, bool brushAutoMask)
    {
        _selectedMask = selectedMask is null ? null : PhosJson.DeepClone(selectedMask);
        _selectedMaskComp = selectedComponent is null ? null : PhosJson.DeepClone(selectedComponent);
        _maskTool = tool;
        _maskDrawingKind = drawingKind;
        if (!drawingKind.HasValue)
        {
            _maskDraft = null;
            _maskDrawingBase = null;
            _maskDrawingStart = null;
        }
        if (!showHandles && !drawingKind.HasValue)
        {
            _maskDragSession = null;
            _maskDragHandle = null;
            _maskColorSampling = false;
            _maskBrushPainting = false;
            _activeMaskPaintStroke = null;
            _maskBrushLastNorm = null;
        }
        _showMaskHandles = showHandles;
        _maskBrushRadius = brushRadius;
        _maskBrushFeather = brushFeather;
        _maskBrushAutoMask = brushAutoMask;
        RebuildOverlays();
    }

    public void UpdateSoftProofState(bool enabled, string profileId, string intent, bool paperInk, bool gamutWarning,
        IReadOnlyList<(string id, string name)> profiles)
    {
        _spSuppress = true;
        try
        {
            _spEnabled = enabled;
            _spProfileId = profileId;
            _spIntent = intent;
            _spPaperInk = paperInk;
            _spGamutWarn = gamutWarning;

            string sig = string.Join("|", profiles.Select(p => p.id + "=" + p.name));
            if (sig != _lastSpProfilesSig)
            {
                _lastSpProfilesSig = sig;
                _spProfileCombo.Items.Clear();
                for (int i = 0; i < profiles.Count; i++)
                    _spProfileCombo.Items.Add(new ComboBoxItem { Content = LocalizationService.Tr(profiles[i].name), Tag = profiles[i].id });
            }
            int selIdx = 0;
            for (int i = 0; i < profiles.Count; i++)
            {
                if (profiles[i].id == profileId) { selIdx = i; break; }
            }
            if (_spProfileCombo.Items.Count > 0 && _spProfileCombo.SelectedIndex != selIdx)
                _spProfileCombo.SelectedIndex = selIdx;

            bool isRel = intent == "relativeColorimetric";
            _spIntentBtn.IsChecked = isRel;
            _spIntentBtn.Content = LocalizationService.Tr(isRel ? "相对色度" : "感知");
            _spPaperChk.IsChecked = paperInk;
            _spGamutChk.IsChecked = gamutWarning;
            _softProofBanner.Visibility = _hasImage && enabled && !_cropMode ? Visibility.Visible : Visibility.Collapsed;
        }
        finally { _spSuppress = false; }
    }

    public void UpdateUprightSolution(double[]? homography, double[]? invHomography, double srcW, double srcH, double outW, double outH)
    {
        _uprightHom = homography;
        _uprightInvHom = invHomography;
        _uprightSrcW = Math.Max(1, srcW);
        _uprightSrcH = Math.Max(1, srcH);
        _uprightOutW = Math.Max(1, outW);
        _uprightOutH = Math.Max(1, outH);
        if (_uprightGuideMode) RebuildOverlays();
    }

    public void SetDisplayMode(CanvasDisplayMode mode)
    {
        _gridViewHost.Visibility = mode == CanvasDisplayMode.Grid ? Visibility.Visible : Visibility.Collapsed;
        _compareHost.Visibility = mode is CanvasDisplayMode.Compare or CanvasDisplayMode.Reference ? Visibility.Visible : Visibility.Collapsed;
        bool single = mode == CanvasDisplayMode.Single;
        SwapChainHost.Visibility = single ? Visibility.Visible : Visibility.Collapsed;
        _overlayCanvas.Visibility = single ? Visibility.Visible : Visibility.Collapsed;
        if (!single)
        {
            _floatingCropBar.Visibility = Visibility.Collapsed;
            _bottomCropBar.Visibility = Visibility.Collapsed;
            _softProofBanner.Visibility = Visibility.Collapsed;
            _splitCompareOverlay.Visibility = Visibility.Collapsed;
        }
    }

    public void PopulateGrid(IReadOnlyList<(int index, PhotoItem item, WriteableBitmap? thumb)> tiles, int currentIndex, HashSet<Guid> multiSelected)
    {
        var wrap = new StackPanel { Spacing = 10 };
        var topBar = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        var countLbl = new TextBlock
        {
            Text = $"{tiles.Count} {LocalizationService.Tr("张照片")}",
            FontSize = 12,
            VerticalAlignment = VerticalAlignment.Center
        };
        var backBtn = new Button { Content = LocalizationService.Tr("返回单张"), FontSize = 11 };
        backBtn.Click += (_, _) => BackToSingleRequested?.Invoke();
        topBar.Children.Add(countLbl);
        topBar.Children.Add(backBtn);
        wrap.Children.Add(topBar);

        var grid = new VariableSizedWrapGrid
        {
            Orientation = Orientation.Horizontal,
            ItemWidth = 176,
            ItemHeight = 166
        };

        foreach (var (index, item, thumb) in tiles)
        {
            bool cur = index == currentIndex;
            bool multi = multiSelected.Contains(item.Id);
            var card = new Border
            {
                Margin = new Thickness(4),
                Padding = new Thickness(6),
                CornerRadius = new CornerRadius(7),
                BorderThickness = new Thickness(cur ? 1.8 : 0.7),
                BorderBrush = new SolidColorBrush(cur ? ThemeService.BrandGold : (multi ? Colors.CornflowerBlue : Color.FromArgb(70, 128, 128, 128))),
                Background = new SolidColorBrush(cur ? Color.FromArgb(28, 201, 168, 118) : Color.FromArgb(30, 128, 128, 128))
            };
            var sp = new StackPanel { Spacing = 4 };
            var imgBorder = new Border { Height = 108, CornerRadius = new CornerRadius(4), Background = new SolidColorBrush(Color.FromArgb(60, 0, 0, 0)) };
            if (thumb != null)
            {
                imgBorder.Child = new Image { Source = thumb, Stretch = Stretch.UniformToFill, Opacity = item.Rejected ? 0.4 : 1.0 };
            }
            sp.Children.Add(imgBorder);

            var titleRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4 };
            if (item.Picked) titleRow.Children.Add(new TextBlock { Text = "⚑", FontSize = 10, Foreground = new SolidColorBrush(Colors.LimeGreen) });
            else if (item.Rejected) titleRow.Children.Add(new TextBlock { Text = "✕", FontSize = 10, Foreground = new SolidColorBrush(Colors.IndianRed) });
            titleRow.Children.Add(new TextBlock
            {
                Text = item.DisplayName,
                FontSize = 11,
                TextTrimming = TextTrimming.CharacterEllipsis,
                MaxWidth = 135
            });
            sp.Children.Add(titleRow);

            var sub = $"{item.ExtensionUpper}" + (item.Rating > 0 ? $" · {new string('★', item.Rating)}" : "");
            sp.Children.Add(new TextBlock { Text = sub, FontSize = 10, Opacity = 0.65 });
            card.Child = sp;

            int capturedIdx = index;
            card.Tapped += (_, _) => GridPhotoActivated?.Invoke(capturedIdx);
            grid.Children.Add(card);
        }

        wrap.Children.Add(grid);
        _gridScroll.Content = wrap;
    }

    public void PopulateCompareOrReference(string title, IReadOnlyList<(string caption, WriteableBitmap? bmp, bool isActive)> panes, bool showLockRefButton)
    {
        _compareHost.Children.Clear();
        _compareHost.RowDefinitions.Clear();
        _compareHost.ColumnDefinitions.Clear();
        _compareHost.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        _compareHost.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

        var header = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, Margin = new Thickness(0, 0, 0, 8) };
        header.Children.Add(new TextBlock { Text = title, FontSize = 12, VerticalAlignment = VerticalAlignment.Center });
        if (showLockRefButton)
        {
            var lockBtn = new Button { Content = LocalizationService.Tr("锁定当前为参考图"), FontSize = 11 };
            lockBtn.Click += (_, _) => LockReferenceRequested?.Invoke();
            header.Children.Add(lockBtn);
        }
        var backBtn = new Button { Content = LocalizationService.Tr("返回单张"), FontSize = 11 };
        backBtn.Click += (_, _) => BackToSingleRequested?.Invoke();
        header.Children.Add(backBtn);
        Grid.SetRow(header, 0);
        _compareHost.Children.Add(header);

        var grid = new Grid { ColumnSpacing = 8, RowSpacing = 8 };
        int count = Math.Max(1, panes.Count);
        int cols = count <= 2 ? count : 2;
        int rows = (count + 1) / 2;
        for (int c = 0; c < cols; c++) grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        for (int r = 0; r < rows; r++) grid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

        for (int i = 0; i < panes.Count; i++)
        {
            var (cap, bmp, active) = panes[i];
            var card = new Border
            {
                CornerRadius = new CornerRadius(8),
                BorderThickness = new Thickness(active ? 1.5 : 0.8),
                BorderBrush = new SolidColorBrush(active ? ThemeService.BrandGold : Color.FromArgb(80, 128, 128, 128)),
                Background = new SolidColorBrush(Color.FromArgb(40, 0, 0, 0)),
                Padding = new Thickness(6)
            };
            var inner = new Grid();
            inner.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            inner.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            inner.Children.Add(new TextBlock { Text = cap, FontSize = 11, Margin = new Thickness(2, 0, 2, 4), Opacity = 0.85 });
            if (bmp != null)
            {
                var img = new Image { Source = bmp, Stretch = Stretch.Uniform };
                Grid.SetRow(img, 1);
                inner.Children.Add(img);
            }
            card.Child = inner;
            Grid.SetColumn(card, i % cols);
            Grid.SetRow(card, i / cols);
            grid.Children.Add(card);
        }

        Grid.SetRow(grid, 1);
        _compareHost.Children.Add(grid);
    }

    public void RefreshText()
    {
        _emptySubtitle.Text = LocalizationService.Tr("打开文件夹开始编辑") + " · RAW · HEIF · JPEG · PNG · TIFF";
        _emptyOpenFolderBtn.Content = LocalizationService.Tr("打开文件夹");
        _emptyOpenPhotosBtn.Content = LocalizationService.Tr("打开照片");
        if (_cropCaptionLabel != null) _cropCaptionLabel.Text = LocalizationService.Tr("画幅");
        if (_cropResetBtn != null) _cropResetBtn.Content = LocalizationService.Tr("重置");
        if (_cropLineBtn != null) _cropLineBtn.Content = LocalizationService.Tr("拉线");
        if (_cropAutoLevelBtn != null) _cropAutoLevelBtn.Content = LocalizationService.Tr("自动水平");
        if (_cropCancelBtn != null) _cropCancelBtn.Content = LocalizationService.Tr("取消");
        if (_cropDoneBtn != null) _cropDoneBtn.Content = LocalizationService.Tr("完成");
        _bottomCropRuler.RefreshText();
        _bottomCropConstrainChk.Content = LocalizationService.Tr("防黑角");
        ToolTipService.SetToolTip(_bottomCropConstrainChk, LocalizationService.Tr("旋转或移动裁切框时自动限制在有效画面内，防止黑角"));
        _spTitleLbl.Text = LocalizationService.Tr("软打样");
        _spPaperChk.Content = LocalizationService.Tr("纸墨");
        _spGamutChk.Content = LocalizationService.Tr("色域警示");
        _spImportBtn.Content = LocalizationService.Tr("导入 ICC…");
        _spIntentBtn.Content = LocalizationService.Tr(_spIntent == "relativeColorimetric" ? "相对色度" : "感知");
    }

    private void UpdateTheme()
    {
        bool dark = ActualTheme != ElementTheme.Light;
        Background = new SolidColorBrush(dark ? Color.FromArgb(255, 14, 14, 14) : Color.FromArgb(255, 227, 227, 227));
        _emptyTitle.Foreground = new SolidColorBrush(dark ? Color.FromArgb(255, 245, 245, 245) : Color.FromArgb(255, 26, 26, 26));
        _emptySubtitle.Foreground = new SolidColorBrush(dark ? Color.FromArgb(255, 184, 184, 184) : Color.FromArgb(255, 80, 80, 80));
    }

    private Rect GetDisplayedImagePixelRect()
    {
        double vw = Math.Max(1.0, ActualWidth);
        double vh = Math.Max(1.0, ActualHeight);
        return new Rect(_lastImgX * vw, _lastImgY * vh, _lastImgW * vw, _lastImgH * vh);
    }

    private void PositionSplitLine()
    {
        if (!_splitCompare) return;
        var rect = GetDisplayedImagePixelRect();
        double x = rect.X + rect.Width * _splitPos;
        _splitLine.Margin = new Thickness(Math.Max(0, x - 1), 0, 0, 0);
    }

    private Mask? GetEditableMask()
    {
        if (_cropMode || _splitCompare) return null;
        if (_maskDraft != null) return _maskDraft;
        if (!_showMaskHandles || _maskTool != MaskTool.Position || _selectedMask == null) return null;
        if (_selectedMaskComp is { Kind: MaskKind.Linear or MaskKind.Radial } c)
            return c.AsMask();
        return _selectedMask.Kind is MaskKind.Linear or MaskKind.Radial ? _selectedMask : null;
    }

    private void RebuildOverlays()
    {
        var editableMask = GetEditableMask();
        bool anyOverlay = _hasImage && ActualWidth >= 20 && ActualHeight >= 20 &&
            ((_lensGrid && !_cropMode) || _levelDragging || _activeDropRole == "rotate" ||
             _cropMode || _straightenLineMode || _uprightGuideMode || _maskPreview != null || editableMask != null);
        if (!anyOverlay)
        {
            if (_overlayCanvas.Children.Count > 0) _overlayCanvas.Children.Clear();
            return;
        }
        _overlayCanvas.Children.Clear();
        if (_maskPreview != null) _overlayCanvas.Children.Add(_maskPreview);

        var imgRect = GetDisplayedImagePixelRect();

        // Interactive Linear / Radial Mask Guides & Handles (1:1 parity with Views.swift MaskOverlay)
        if (editableMask != null && imgRect.Width > 4 && imgRect.Height > 4)
        {
            DrawMaskGuidesOverlay(editableMask, imgRect);
        }

        // 8x8 Lens Grid
        if (_lensGrid && !_cropMode)
        {
            var gridBrush = new SolidColorBrush(Color.FromArgb(170, 255, 255, 255));
            for (int i = 1; i < 8; i++)
            {
                double x = imgRect.X + imgRect.Width * i / 8.0;
                double y = imgRect.Y + imgRect.Height * i / 8.0;
                _overlayCanvas.Children.Add(new Line { X1 = x, Y1 = imgRect.Y, X2 = x, Y2 = imgRect.Bottom, Stroke = gridBrush, StrokeThickness = 0.8, IsHitTestVisible = false });
                _overlayCanvas.Children.Add(new Line { X1 = imgRect.X, Y1 = y, X2 = imgRect.Right, Y2 = y, Stroke = gridBrush, StrokeThickness = 0.8, IsHitTestVisible = false });
            }
        }

        // 9x9 Precision Alignment Grid when dragging level ruler or outer turntable rotation
        if (_levelDragging || _activeDropRole == "rotate")
        {
            var shadowBrush = new SolidColorBrush(Color.FromArgb(80, 0, 0, 0));
            var fineBrush = new SolidColorBrush(Color.FromArgb(120, 255, 255, 255));
            for (int i = 1; i < 10; i++)
            {
                double gx = imgRect.X + imgRect.Width * i / 10.0;
                double gy = imgRect.Y + imgRect.Height * i / 10.0;
                _overlayCanvas.Children.Add(new Line { X1 = gx, Y1 = imgRect.Y, X2 = gx, Y2 = imgRect.Bottom, Stroke = shadowBrush, StrokeThickness = 1.4, IsHitTestVisible = false });
                _overlayCanvas.Children.Add(new Line { X1 = gx, Y1 = imgRect.Y, X2 = gx, Y2 = imgRect.Bottom, Stroke = fineBrush, StrokeThickness = 0.6, IsHitTestVisible = false });
                _overlayCanvas.Children.Add(new Line { X1 = imgRect.X, Y1 = gy, X2 = imgRect.Right, Y2 = gy, Stroke = shadowBrush, StrokeThickness = 1.4, IsHitTestVisible = false });
                _overlayCanvas.Children.Add(new Line { X1 = imgRect.X, Y1 = gy, X2 = imgRect.Right, Y2 = gy, Stroke = fineBrush, StrokeThickness = 0.6, IsHitTestVisible = false });
            }
            var accentBrush = new SolidColorBrush(Color.FromArgb(185, ThemeService.BrandGold.R, ThemeService.BrandGold.G, ThemeService.BrandGold.B));
            double mx = imgRect.X + imgRect.Width * 0.5, my = imgRect.Y + imgRect.Height * 0.5;
            _overlayCanvas.Children.Add(new Line { X1 = mx, Y1 = imgRect.Y, X2 = mx, Y2 = imgRect.Bottom, Stroke = accentBrush, StrokeThickness = 1.1, IsHitTestVisible = false });
            _overlayCanvas.Children.Add(new Line { X1 = imgRect.X, Y1 = my, X2 = imgRect.Right, Y2 = my, Stroke = accentBrush, StrokeThickness = 1.1, IsHitTestVisible = false });
        }

        // Crop Overlay (macOS cropY upward -> top-down conversion) with L-shaped corner brackets
        if (_cropMode)
        {
            double cx = imgRect.X + _params.CropX * imgRect.Width;
            double cy = imgRect.Y + (1.0 - _params.CropY - _params.CropH) * imgRect.Height;
            double cw = _params.CropW * imgRect.Width;
            double ch = _params.CropH * imgRect.Height;

            var dim = new SolidColorBrush(Color.FromArgb(148, 0, 0, 0));
            AddDimRect(imgRect.X, imgRect.Y, imgRect.Width, Math.Max(0, cy - imgRect.Y), dim);
            AddDimRect(imgRect.X, cy + ch, imgRect.Width, Math.Max(0, imgRect.Bottom - (cy + ch)), dim);
            AddDimRect(imgRect.X, cy, Math.Max(0, cx - imgRect.X), ch, dim);
            AddDimRect(cx + cw, cy, Math.Max(0, imgRect.Right - (cx + cw)), ch, dim);

            var frameBorder = new Rectangle
            {
                Width = Math.Max(1, cw), Height = Math.Max(1, ch),
                Stroke = new SolidColorBrush(Color.FromArgb(225, 255, 255, 255)),
                StrokeThickness = 1.0,
                IsHitTestVisible = false
            };
            Canvas.SetLeft(frameBorder, cx);
            Canvas.SetTop(frameBorder, cy);
            _overlayCanvas.Children.Add(frameBorder);

            // Rule of thirds
            var thirdsBrush = new SolidColorBrush(Color.FromArgb(95, 255, 255, 255));
            for (int i = 1; i < 3; i++)
            {
                double fx = cx + cw * i / 3.0;
                double fy = cy + ch * i / 3.0;
                _overlayCanvas.Children.Add(new Line { X1 = fx, Y1 = cy, X2 = fx, Y2 = cy + ch, Stroke = thirdsBrush, StrokeThickness = 0.8, IsHitTestVisible = false });
                _overlayCanvas.Children.Add(new Line { X1 = cx, Y1 = fy, X2 = cx + cw, Y2 = fy, Stroke = thirdsBrush, StrokeThickness = 0.8, IsHitTestVisible = false });
            }

            // High-contrast L-shaped corner brackets + edge bars
            double arm = Math.Clamp(Math.Min(cw, ch) * 0.14, 10, 22);
            var whiteBrush = new SolidColorBrush(Colors.White);
            var blackEdge = new SolidColorBrush(Color.FromArgb(140, 0, 0, 0));
            void DrawBracket(double x, double y, double dx, double dy)
            {
                void Seg(double x1, double y1, double x2, double y2)
                {
                    _overlayCanvas.Children.Add(new Line { X1 = x1, Y1 = y1, X2 = x2, Y2 = y2, Stroke = blackEdge, StrokeThickness = 4.4, StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round, IsHitTestVisible = false });
                    _overlayCanvas.Children.Add(new Line { X1 = x1, Y1 = y1, X2 = x2, Y2 = y2, Stroke = whiteBrush, StrokeThickness = 2.6, StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round, IsHitTestVisible = false });
                }
                Seg(x, y, x + dx * arm, y);
                Seg(x, y, x, y + dy * arm);
            }
            DrawBracket(cx, cy, 1, 1);
            DrawBracket(cx + cw, cy, -1, 1);
            DrawBracket(cx, cy + ch, 1, -1);
            DrawBracket(cx + cw, cy + ch, -1, -1);

            double barHalf = Math.Clamp(Math.Min(cw, ch) * 0.08, 8, 16);
            void DrawEdgeBar(double x1, double y1, double x2, double y2)
            {
                _overlayCanvas.Children.Add(new Line { X1 = x1, Y1 = y1, X2 = x2, Y2 = y2, Stroke = blackEdge, StrokeThickness = 4.0, StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round, IsHitTestVisible = false });
                _overlayCanvas.Children.Add(new Line { X1 = x1, Y1 = y1, X2 = x2, Y2 = y2, Stroke = whiteBrush, StrokeThickness = 2.2, StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round, IsHitTestVisible = false });
            }
            DrawEdgeBar(cx + cw * 0.5 - barHalf, cy, cx + cw * 0.5 + barHalf, cy);
            DrawEdgeBar(cx + cw * 0.5 - barHalf, cy + ch, cx + cw * 0.5 + barHalf, cy + ch);
            DrawEdgeBar(cx, cy + ch * 0.5 - barHalf, cx, cy + ch * 0.5 + barHalf);
            DrawEdgeBar(cx + cw, cy + ch * 0.5 - barHalf, cx + cw, cy + ch * 0.5 + barHalf);
        }

        // Straighten Line Overlay
        if (_straightenLineMode && _lineDragStart is { } la && _lineDragCurrent is { } lb)
        {
            double dx = lb.X - la.X, dy = lb.Y - la.Y;
            double len = double.Hypot(dx, dy);
            _overlayCanvas.Children.Add(new Line { X1 = la.X, Y1 = la.Y, X2 = lb.X, Y2 = lb.Y, Stroke = new SolidColorBrush(Color.FromArgb(165, 0, 0, 0)), StrokeThickness = 3.4, StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round, IsHitTestVisible = false });
            _overlayCanvas.Children.Add(new Line { X1 = la.X, Y1 = la.Y, X2 = lb.X, Y2 = lb.Y, Stroke = new SolidColorBrush(ThemeService.BrandGold), StrokeThickness = 1.8, StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round, IsHitTestVisible = false });
            foreach (var pt in new[] { la, lb })
            {
                var dot = new Ellipse { Width = 10, Height = 10, Fill = new SolidColorBrush(Colors.White), Stroke = new SolidColorBrush(ThemeService.BrandGold), StrokeThickness = 1.6, IsHitTestVisible = false };
                Canvas.SetLeft(dot, pt.X - 5); Canvas.SetTop(dot, pt.Y - 5);
                _overlayCanvas.Children.Add(dot);
            }
            if (len >= 12)
            {
                var (isHoriz, deg) = ComputeStraightenLineDelta(dx, dy);
                var pill = new Border
                {
                    CornerRadius = new CornerRadius(10),
                    Padding = new Thickness(8, 3, 8, 3),
                    Background = new SolidColorBrush(Color.FromArgb(205, 16, 16, 16)),
                    BorderBrush = new SolidColorBrush(Color.FromArgb(70, 255, 255, 255)),
                    BorderThickness = new Thickness(0.7),
                    IsHitTestVisible = false,
                    Child = new TextBlock
                    {
                        Text = $"{LocalizationService.Tr(isHoriz ? "水平线" : "竖直线")} {(deg >= 0 ? "+" : "")}{deg:0.0}°",
                        FontFamily = new FontFamily("Consolas"), FontSize = 11, Foreground = new SolidColorBrush(Colors.White)
                    }
                };
                Canvas.SetLeft(pill, (la.X + lb.X) * 0.5 - 44);
                Canvas.SetTop(pill, Math.Max(imgRect.Y + 8, (la.Y + lb.Y) * 0.5 - 30));
                _overlayCanvas.Children.Add(pill);
            }
        }

        // Guided Upright Overlay
        if (_uprightGuideMode)
        {
            var allGuides = new List<UprightGuide>(_params.UprightGuides);
            if (_draftUprightGuide != null) allGuides.Add(_draftUprightGuide);
            foreach (var g in allGuides)
            {
                var p0 = UprightSourceNormToCanvas(g.X0, g.Y0, imgRect);
                var p1 = UprightSourceNormToCanvas(g.X1, g.Y1, imgRect);
                var accentCol = g.IsHorizontal ? Color.FromArgb(255, 90, 204, 255) : Color.FromArgb(255, 255, 199, 64);
                var accent = new SolidColorBrush(accentCol);
                _overlayCanvas.Children.Add(new Line { X1 = p0.X, Y1 = p0.Y, X2 = p1.X, Y2 = p1.Y, Stroke = new SolidColorBrush(Color.FromArgb(170, 0, 0, 0)), StrokeThickness = 3.2, IsHitTestVisible = false });
                _overlayCanvas.Children.Add(new Line { X1 = p0.X, Y1 = p0.Y, X2 = p1.X, Y2 = p1.Y, Stroke = accent, StrokeThickness = 1.7, IsHitTestVisible = false });

                foreach (var pt in new[] { p0, p1 })
                {
                    var hDot = new Ellipse { Width = 12, Height = 12, Fill = accent, Stroke = new SolidColorBrush(Colors.White), StrokeThickness = 1.5, IsHitTestVisible = false };
                    Canvas.SetLeft(hDot, pt.X - 6); Canvas.SetTop(hDot, pt.Y - 6);
                    _overlayCanvas.Children.Add(hDot);
                }

                if (_draftUprightGuide == null || g.Id != _draftUprightGuide.Id)
                {
                    double mx = (p0.X + p1.X) * 0.5, my = (p0.Y + p1.Y) * 0.5;
                    var delBadge = new Border
                    {
                        Width = 18, Height = 18, CornerRadius = new CornerRadius(9),
                        Background = new SolidColorBrush(Color.FromArgb(200, 15, 15, 15)),
                        BorderBrush = new SolidColorBrush(Color.FromArgb(160, 255, 255, 255)),
                        BorderThickness = new Thickness(0.9),
                        IsHitTestVisible = false,
                        Child = new TextBlock { Text = "✕", FontSize = 9, Foreground = new SolidColorBrush(Colors.White), HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center }
                    };
                    Canvas.SetLeft(delBadge, mx - 9); Canvas.SetTop(delBadge, my - 9);
                    _overlayCanvas.Children.Add(delBadge);
                }
            }
        }
    }

    private static (bool isHoriz, double deltaDeg) ComputeStraightenLineDelta(double dx, double dy)
    {
        bool isHoriz = Math.Abs(dx) >= Math.Abs(dy);
        double vx = dx, vy = dy;
        double deg;
        if (isHoriz)
        {
            if (vx < 0) { vx = -vx; vy = -vy; }
            // In Y-down coords, positive vy means sloping down-right -> negative geometry_warp straighten fixes it
            deg = -Math.Atan2(vy, vx) * 180.0 / Math.PI;
        }
        else
        {
            if (vy < 0) { vx = -vx; vy = -vy; }
            deg = -Math.Atan2(-vx, vy) * 180.0 / Math.PI;
        }
        return (isHoriz, deg);
    }

    private Point UprightSourceNormToCanvas(double nx, double ny, Rect imgRect)
    {
        double ox = nx, oy = ny;
        if (_uprightHom is { Length: 9 })
        {
            double sx = nx * _uprightSrcW, sy = ny * _uprightSrcH;
            double qx = _uprightHom[0] * sx + _uprightHom[1] * sy + _uprightHom[2];
            double qy = _uprightHom[3] * sx + _uprightHom[4] * sy + _uprightHom[5];
            double qz = _uprightHom[6] * sx + _uprightHom[7] * sy + _uprightHom[8];
            if (Math.Abs(qz) > 1e-8)
            {
                ox = (qx / qz) / _uprightOutW;
                oy = (qy / qz) / _uprightOutH;
            }
        }
        return new Point(imgRect.X + ox * imgRect.Width, imgRect.Y + (1.0 - oy) * imgRect.Height);
    }

    private (double nx, double ny) CanvasToUprightSourceNorm(Point pt, Rect imgRect)
    {
        double onx = Math.Clamp((pt.X - imgRect.X) / Math.Max(1.0, imgRect.Width), 0.0, 1.0);
        double ony = Math.Clamp(1.0 - (pt.Y - imgRect.Y) / Math.Max(1.0, imgRect.Height), 0.0, 1.0);
        if (_uprightInvHom is { Length: 9 })
        {
            double ox = onx * _uprightOutW, oy = ony * _uprightOutH;
            double qx = _uprightInvHom[0] * ox + _uprightInvHom[1] * oy + _uprightInvHom[2];
            double qy = _uprightInvHom[3] * ox + _uprightInvHom[4] * oy + _uprightInvHom[5];
            double qz = _uprightInvHom[6] * ox + _uprightInvHom[7] * oy + _uprightInvHom[8];
            if (Math.Abs(qz) > 1e-8)
            {
                return (Math.Clamp((qx / qz) / _uprightSrcW, 0.0, 1.0),
                        Math.Clamp((qy / qz) / _uprightSrcH, 0.0, 1.0));
            }
        }
        return (onx, ony);
    }

    private Border BuildSoftProofBanner()
    {
        _spProfileCombo.SelectionChanged += (_, _) =>
        {
            if (_spSuppress || _spProfileCombo.SelectedItem is not ComboBoxItem { Tag: string id }) return;
            _spProfileId = id;
            SoftProofChanged?.Invoke(_spEnabled, _spProfileId, _spIntent, _spPaperInk, _spGamutWarn);
        };
        _spIntentBtn.Click += (_, _) =>
        {
            if (_spSuppress) return;
            _spIntent = _spIntentBtn.IsChecked == true ? "relativeColorimetric" : "perceptual";
            _spIntentBtn.Content = LocalizationService.Tr(_spIntent == "relativeColorimetric" ? "相对色度" : "感知");
            SoftProofChanged?.Invoke(_spEnabled, _spProfileId, _spIntent, _spPaperInk, _spGamutWarn);
        };
        _spPaperChk.Click += (_, _) =>
        {
            if (_spSuppress) return;
            _spPaperInk = _spPaperChk.IsChecked == true;
            SoftProofChanged?.Invoke(_spEnabled, _spProfileId, _spIntent, _spPaperInk, _spGamutWarn);
        };
        _spGamutChk.Click += (_, _) =>
        {
            if (_spSuppress) return;
            _spGamutWarn = _spGamutChk.IsChecked == true;
            SoftProofChanged?.Invoke(_spEnabled, _spProfileId, _spIntent, _spPaperInk, _spGamutWarn);
        };
        _spImportBtn.Click += (_, _) => ImportIccRequested?.Invoke();
        _spCloseBtn.Click += (_, _) =>
        {
            _spEnabled = false;
            SoftProofChanged?.Invoke(false, _spProfileId, _spIntent, _spPaperInk, _spGamutWarn);
        };

        var row = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 8,
            VerticalAlignment = VerticalAlignment.Center,
            Children =
            {
                new FontIcon { FontFamily = new FontFamily("Segoe Fluent Icons"), Glyph = "\uE749", FontSize = 12, Foreground = new SolidColorBrush(ThemeService.BrandGold) },
                _spTitleLbl,
                _spProfileCombo,
                _spIntentBtn,
                _spPaperChk,
                _spGamutChk,
                _spImportBtn,
                _spCloseBtn
            }
        };

        return new Border
        {
            Padding = new Thickness(12, 5, 8, 5),
            CornerRadius = new CornerRadius(18),
            Background = new SolidColorBrush(Color.FromArgb(228, 22, 22, 22)),
            BorderBrush = new SolidColorBrush(Color.FromArgb(60, 255, 255, 255)),
            BorderThickness = new Thickness(0.8),
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Top,
            Margin = new Thickness(0, 12, 0, 0),
            Visibility = Visibility.Collapsed,
            Child = row
        };
    }

    private void AddDimRect(double x, double y, double w, double h, Brush fill)
    {
        if (w <= 0 || h <= 0) return;
        var r = new Rectangle { Width = w, Height = h, Fill = fill, IsHitTestVisible = false };
        Canvas.SetLeft(r, x);
        Canvas.SetTop(r, y);
        _overlayCanvas.Children.Add(r);
    }

    private StackPanel BuildFloatingCropBar()
    {
        var bar = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 3,
            Padding = new Thickness(10, 5, 6, 5),
            CornerRadius = new CornerRadius(16),
            Background = new SolidColorBrush(Color.FromArgb(220, 24, 24, 24)),
            BorderBrush = new SolidColorBrush(Color.FromArgb(50, 255, 255, 255)),
            BorderThickness = new Thickness(0.6),
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Top,
            Margin = new Thickness(0, 12, 0, 0),
            Visibility = Visibility.Collapsed
        };

        _cropCaptionLabel = new TextBlock
        {
            Text = LocalizationService.Tr("画幅"),
            FontSize = 10.5,
            Opacity = 0.65,
            Foreground = new SolidColorBrush(Colors.White),
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(2, 0, 4, 0)
        };
        bar.Children.Add(_cropCaptionLabel);

        void RatioBtn(string id, string label, double? aspect)
        {
            var b = new Button
            {
                Content = LocalizationService.Tr(label),
                FontSize = 11,
                Padding = new Thickness(7, 3, 7, 3),
                MinHeight = 24,
                CornerRadius = new CornerRadius(12),
                Foreground = new SolidColorBrush(Color.FromArgb(220, 255, 255, 255)),
                Background = new SolidColorBrush(Colors.Transparent),
                BorderThickness = new Thickness(0)
            };
            b.Click += (_, _) =>
            {
                if (CropAspectPresetRequested != null)
                {
                    CropAspectPresetRequested.Invoke(id, aspect);
                    return;
                }
                if (!aspect.HasValue) CropRectChanged?.Invoke(0, 0, 1, 1, true);
                else
                {
                    var (cx, cy, cw, ch) = CropGeometryMath.CenteredAspectRect(_renderedW, _renderedH, aspect.Value);
                    CropRectChanged?.Invoke(cx, cy, cw, ch, true);
                }
            };
            bar.Children.Add(b);
        }

        Border Sep() => new()
        {
            Width = 1,
            Height = 14,
            Background = new SolidColorBrush(Color.FromArgb(65, 255, 255, 255)),
            Margin = new Thickness(3, 0, 3, 0),
            VerticalAlignment = VerticalAlignment.Center
        };

        Button ActionBtn(string label, string tip, Action onClick)
        {
            var b = new Button
            {
                Content = label,
                FontSize = 11,
                Padding = new Thickness(7, 3, 7, 3),
                MinHeight = 24,
                CornerRadius = new CornerRadius(12),
                Foreground = new SolidColorBrush(Color.FromArgb(220, 255, 255, 255)),
                Background = new SolidColorBrush(Colors.Transparent),
                BorderThickness = new Thickness(0)
            };
            ToolTipService.SetToolTip(b, LocalizationService.Tr(tip));
            b.Click += (_, _) => onClick();
            return b;
        }

        RatioBtn("free", "自由", null);
        RatioBtn("original", "原图", -1.0);
        RatioBtn("1:1", "1:1", 1.0);
        RatioBtn("4:3", "4:3", 4.0 / 3.0);
        RatioBtn("3:2", "3:2", 1.5);
        RatioBtn("16:9", "16:9", 16.0 / 9.0);
        bar.Children.Add(ActionBtn("⇄", "切换横竖构图比例", () => CropAspectFlipRequested?.Invoke()));
        _cropLockAspectBtn = new ToggleButton
        {
            Content = new FontIcon { FontFamily = new FontFamily("Segoe Fluent Icons"), Glyph = "\uE72E", FontSize = 11 },
            Padding = new Thickness(6, 3, 6, 3),
            MinHeight = 24,
            CornerRadius = new CornerRadius(12),
            Foreground = new SolidColorBrush(Color.FromArgb(220, 255, 255, 255)),
            Background = new SolidColorBrush(Colors.Transparent),
            BorderThickness = new Thickness(0)
        };
        ToolTipService.SetToolTip(_cropLockAspectBtn, LocalizationService.Tr("锁定画幅比例"));
        _cropLockAspectBtn.Click += (_, _) =>
        {
            if (!_cropBarSuppress) CropAspectLockToggled?.Invoke(_cropLockAspectBtn.IsChecked == true);
        };
        bar.Children.Add(_cropLockAspectBtn);
        bar.Children.Add(Sep());
        bar.Children.Add(ActionBtn("↺", "逆时针旋转 90°", () => CropRotateRequested?.Invoke(270)));
        bar.Children.Add(ActionBtn("↻", "顺时针旋转 90°", () => CropRotateRequested?.Invoke(90)));
        bar.Children.Add(ActionBtn("⇋", "水平翻转", () => CropFlipRequested?.Invoke()));
        _cropLineBtn = ActionBtn(LocalizationService.Tr("拉线"), "在画布沿地平线或竖直边缘拖一条线，松手即自动校平", () => StraightenLineToggleRequested?.Invoke());
        bar.Children.Add(_cropLineBtn);
        _cropAutoLevelBtn = ActionBtn(LocalizationService.Tr("自动水平"), "本地检测地平线，校正倾斜并裁去旋转空边", () => CropAutoStraightenRequested?.Invoke());
        bar.Children.Add(_cropAutoLevelBtn);
        bar.Children.Add(Sep());
        _cropResetBtn = ActionBtn(LocalizationService.Tr("重置"), "恢复未裁剪与 0° 水平", () => CropResetRequested?.Invoke());
        bar.Children.Add(_cropResetBtn);

        _cropDimsLabel = new TextBlock
        {
            Text = "",
            FontFamily = new FontFamily("Consolas"),
            FontSize = 10,
            Foreground = new SolidColorBrush(Color.FromArgb(190, 255, 255, 255)),
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(2, 0, 4, 0)
        };
        bar.Children.Add(_cropDimsLabel);

        _cropCancelBtn = new Button
        {
            Content = LocalizationService.Tr("取消"),
            FontSize = 11,
            Padding = new Thickness(8, 3, 8, 3),
            MinHeight = 24,
            CornerRadius = new CornerRadius(12),
            Foreground = new SolidColorBrush(Colors.White),
            Background = new SolidColorBrush(Colors.Transparent),
            BorderThickness = new Thickness(0)
        };
        _cropCancelBtn.Click += (_, _) => CropCancelled?.Invoke();
        bar.Children.Add(_cropCancelBtn);

        _cropDoneBtn = new Button
        {
            Content = LocalizationService.Tr("完成"),
            FontSize = 11,
            FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
            Padding = new Thickness(12, 3, 12, 3),
            MinHeight = 24,
            CornerRadius = new CornerRadius(12),
            Foreground = new SolidColorBrush(Colors.Black),
            Background = new SolidColorBrush(ThemeService.BrandGold),
            BorderThickness = new Thickness(0)
        };
        _cropDoneBtn.Click += (_, _) => CropAccepted?.Invoke();
        bar.Children.Add(_cropDoneBtn);
        return bar;
    }

    private Border BuildBottomCropBar()
    {
        _bottomCropRuler.AngleChanged += (deg, commit) => StraightenAngleChanged?.Invoke(deg, commit);
        _bottomCropRuler.DragStateChanged += dragging => LevelDragStateChanged?.Invoke(dragging);
        _bottomCropRuler.StraightenLineToolToggled += _ => StraightenLineToggleRequested?.Invoke();
        _bottomCropRuler.AutoStraightenRequested += () => CropAutoStraightenRequested?.Invoke();
        _bottomCropRuler.ConstrainRotateToggled += on => ConstrainRotateToggled?.Invoke(on);
        _bottomCropConstrainChk.Click += (_, _) =>
        {
            if (!_cropBarSuppress) ConstrainRotateToggled?.Invoke(_bottomCropConstrainChk.IsChecked == true);
        };

        var rightInfo = new StackPanel
        {
            Spacing = 3,
            VerticalAlignment = VerticalAlignment.Center,
            Children = { _bottomCropConstrainChk, _bottomCropDimsText }
        };

        var row = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 12,
            VerticalAlignment = VerticalAlignment.Center,
            Children =
            {
                _bottomCropRuler,
                new Border { Width = 1, Height = 34, Background = new SolidColorBrush(Color.FromArgb(55, 255, 255, 255)), VerticalAlignment = VerticalAlignment.Center },
                rightInfo
            }
        };

        return new Border
        {
            Padding = new Thickness(14, 7, 14, 7),
            CornerRadius = new CornerRadius(16),
            Background = new SolidColorBrush(Color.FromArgb(228, 22, 22, 22)),
            BorderBrush = new SolidColorBrush(Color.FromArgb(55, 255, 255, 255)),
            BorderThickness = new Thickness(0.8),
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Bottom,
            Margin = new Thickness(0, 0, 0, 12),
            Visibility = Visibility.Collapsed,
            Child = row
        };
    }

    private void DrawMaskGuidesOverlay(Mask mask, Rect imgRect)
    {
        var clipCanvas = new Canvas
        {
            Width = imgRect.Width,
            Height = imgRect.Height,
            IsHitTestVisible = false,
            Clip = new RectangleGeometry { Rect = new Rect(0, 0, imgRect.Width, imgRect.Height) }
        };
        Canvas.SetLeft(clipCanvas, imgRect.X);
        Canvas.SetTop(clipCanvas, imgRect.Y);
        _overlayCanvas.Children.Add(clipCanvas);

        void AddHandleDot(Point localPt, Color fill, double diameter)
        {
            var dot = new Ellipse
            {
                Width = diameter,
                Height = diameter,
                Fill = new SolidColorBrush(fill),
                Stroke = new SolidColorBrush(Colors.White),
                StrokeThickness = 1.5,
                IsHitTestVisible = false
            };
            Canvas.SetLeft(dot, imgRect.X + localPt.X - diameter * 0.5);
            Canvas.SetTop(dot, imgRect.Y + localPt.Y - diameter * 0.5);
            _overlayCanvas.Children.Add(dot);
        }

        var size = new MaskSize(imgRect.Width, imgRect.Height);
        if (mask.Kind == MaskKind.Linear)
        {
            var p0 = new Point(imgRect.Width * mask.X0, imgRect.Height * (1.0 - mask.Y0));
            var p1 = new Point(imgRect.Width * mask.X1, imgRect.Height * (1.0 - mask.Y1));
            var c = new Point((p0.X + p1.X) * 0.5, (p0.Y + p1.Y) * 0.5);
            double dx = p1.X - p0.X, dy = p1.Y - p0.Y;
            double len = Math.Max(double.Hypot(dx, dy), 1.0);
            double nx = -dy / len, ny = dx / len;
            double reach = double.Hypot(imgRect.Width, imgRect.Height);
            var lineBrush = new SolidColorBrush(Color.FromArgb(205, 255, 255, 255));

            void AddPerpLine(Point pt)
            {
                clipCanvas.Children.Add(new Line
                {
                    X1 = pt.X - nx * reach, Y1 = pt.Y - ny * reach,
                    X2 = pt.X + nx * reach, Y2 = pt.Y + ny * reach,
                    Stroke = lineBrush,
                    StrokeThickness = 1.1,
                    StrokeDashArray = new DoubleCollection { 5, 4 },
                    IsHitTestVisible = false
                });
            }
            AddPerpLine(p0);
            AddPerpLine(c);
            AddPerpLine(p1);

            AddHandleDot(p0, Colors.Cyan, 14);
            AddHandleDot(p1, Colors.Cyan, 14);
            AddHandleDot(c, Colors.White, 12);
            AddHandleDot(new Point(c.X + nx * 26, c.Y + ny * 26), Colors.Orange, 12);
        }
        else if (mask.Kind == MaskKind.Radial)
        {
            var centerImg = MaskGeometryMath.Center(mask, size);
            var c = new Point(centerImg.X, imgRect.Height - centerImg.Y);
            var radii = MaskGeometryMath.Radii(mask, size);
            double rx = Math.Max(2.0, radii.Width), ry = Math.Max(2.0, radii.Height);
            double radAngleDeg = MaskGeometryMath.Angle(mask, size);
            double a = radAngleDeg * Math.PI / 180.0;

            void AddEllipse(double erx, double ery, Color strokeCol, double thickness, DoubleCollection? dash)
            {
                var el = new Ellipse
                {
                    Width = erx * 2,
                    Height = ery * 2,
                    Stroke = new SolidColorBrush(strokeCol),
                    StrokeThickness = thickness,
                    RenderTransform = new RotateTransform { Angle = radAngleDeg, CenterX = erx, CenterY = ery },
                    IsHitTestVisible = false
                };
                if (dash != null) el.StrokeDashArray = dash;
                Canvas.SetLeft(el, c.X - erx);
                Canvas.SetTop(el, c.Y - ery);
                clipCanvas.Children.Add(el);
            }

            AddEllipse(rx, ry, Color.FromArgb(230, 255, 232, 70), 1.5, null);
            double inner = MaskGeometryMath.InnerRatio(mask);
            if (inner > 0.02)
                AddEllipse(rx * inner, ry * inner, Color.FromArgb(110, 255, 232, 70), 1.0, new DoubleCollection { 4, 4 });

            var xHandle = new Point(c.X + rx * Math.Cos(a), c.Y + rx * Math.Sin(a));
            var yHandle = new Point(c.X - ry * Math.Sin(a), c.Y + ry * Math.Cos(a));
            var rotHandle = new Point(c.X + (rx + 24) * Math.Cos(a), c.Y + (rx + 24) * Math.Sin(a));

            AddHandleDot(c, Colors.Yellow, 14);
            AddHandleDot(xHandle, Colors.Yellow, 12);
            AddHandleDot(yHandle, Colors.Yellow, 12);
            AddHandleDot(rotHandle, Colors.Orange, 12);
        }
    }

    private static MaskControlHandle HitTestMaskHandle(Mask mask, Point localPt, Rect imgRect)
    {
        const double hitR = 16.0;
        var size = new MaskSize(imgRect.Width, imgRect.Height);
        if (mask.Kind == MaskKind.Linear)
        {
            var p0 = new Point(imgRect.Width * mask.X0, imgRect.Height * (1.0 - mask.Y0));
            var p1 = new Point(imgRect.Width * mask.X1, imgRect.Height * (1.0 - mask.Y1));
            var c = new Point((p0.X + p1.X) * 0.5, (p0.Y + p1.Y) * 0.5);
            double dx = p1.X - p0.X, dy = p1.Y - p0.Y;
            double len = Math.Max(double.Hypot(dx, dy), 1.0);
            var rot = new Point(c.X + (-dy / len) * 26, c.Y + (dx / len) * 26);

            if (double.Hypot(localPt.X - p0.X, localPt.Y - p0.Y) <= hitR) return MaskControlHandle.LinearStart;
            if (double.Hypot(localPt.X - p1.X, localPt.Y - p1.Y) <= hitR) return MaskControlHandle.LinearEnd;
            if (double.Hypot(localPt.X - rot.X, localPt.Y - rot.Y) <= hitR) return MaskControlHandle.Rotate;
            return MaskControlHandle.Move;
        }
        else
        {
            var centerImg = MaskGeometryMath.Center(mask, size);
            var c = new Point(centerImg.X, imgRect.Height - centerImg.Y);
            var radii = MaskGeometryMath.Radii(mask, size);
            double rx = Math.Max(2.0, radii.Width), ry = Math.Max(2.0, radii.Height);
            double a = MaskGeometryMath.Angle(mask, size) * Math.PI / 180.0;
            var xHandle = new Point(c.X + rx * Math.Cos(a), c.Y + rx * Math.Sin(a));
            var yHandle = new Point(c.X - ry * Math.Sin(a), c.Y + ry * Math.Cos(a));
            var rotHandle = new Point(c.X + (rx + 24) * Math.Cos(a), c.Y + (rx + 24) * Math.Sin(a));

            if (double.Hypot(localPt.X - rotHandle.X, localPt.Y - rotHandle.Y) <= hitR) return MaskControlHandle.Rotate;
            if (double.Hypot(localPt.X - xHandle.X, localPt.Y - xHandle.Y) <= hitR) return MaskControlHandle.RadialX;
            if (double.Hypot(localPt.X - yHandle.X, localPt.Y - yHandle.Y) <= hitR) return MaskControlHandle.RadialY;
            return MaskControlHandle.Move;
        }
    }

    private void OnCanvasPointerPressed(object sender, PointerRoutedEventArgs e)
    {
        if (!_hasImage) return;
        var point = e.GetCurrentPoint(_overlayCanvas);
        var pos = point.Position;
        var imgRect = GetDisplayedImagePixelRect();

        if (_maskPointer == null && !_cropMode && point.Properties.IsLeftButtonPressed &&
            imgRect.Contains(pos) && BeginMaskStroke?.Invoke() is { } stroke && _overlayCanvas.CapturePointer(e.Pointer))
        {
            _maskStroke = stroke;
            _maskPointer = e.Pointer.PointerId;
            _maskPreview = new Polyline
            {
                Stroke = new SolidColorBrush(stroke.Erasing ? Colors.White : ThemeService.BrandGold),
                StrokeThickness = Math.Max(2, Math.Min(imgRect.Width, imgRect.Height) * stroke.Radius * 2),
                StrokeLineJoin = PenLineJoin.Round, StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round,
                Opacity = 0.42, IsHitTestVisible = false
            };
            _overlayCanvas.Children.Add(_maskPreview);
            AppendMaskPoint(e, imgRect);
            e.Handled = true;
            return;
        }

        if (_straightenLineMode && point.Properties.IsLeftButtonPressed && imgRect.Contains(pos))
        {
            _lineDragStart = pos;
            _lineDragCurrent = pos;
            _overlayCanvas.CapturePointer(e.Pointer);
            RebuildOverlays();
            e.Handled = true;
            return;
        }

        if (_uprightGuideMode && point.Properties.IsLeftButtonPressed && imgRect.Width > 1 && imgRect.Height > 1)
        {
            // Hit-test existing guide midpoint delete buttons or endpoint handles first
            foreach (var g in _params.UprightGuides)
            {
                var p0 = UprightSourceNormToCanvas(g.X0, g.Y0, imgRect);
                var p1 = UprightSourceNormToCanvas(g.X1, g.Y1, imgRect);
                var mid = new Point((p0.X + p1.X) * 0.5, (p0.Y + p1.Y) * 0.5);
                if (double.Hypot(pos.X - mid.X, pos.Y - mid.Y) <= 12)
                {
                    var next = _params.UprightGuides.Where(x => x.Id != g.Id).Select(x => x.Clone()).ToList();
                    UprightGuidesChanged?.Invoke(next, true);
                    e.Handled = true;
                    return;
                }
                if (double.Hypot(pos.X - p0.X, pos.Y - p0.Y) <= 13)
                {
                    _draggingUprightHandle = (g.Id, false);
                    _overlayCanvas.CapturePointer(e.Pointer);
                    e.Handled = true;
                    return;
                }
                if (double.Hypot(pos.X - p1.X, pos.Y - p1.Y) <= 13)
                {
                    _draggingUprightHandle = (g.Id, true);
                    _overlayCanvas.CapturePointer(e.Pointer);
                    e.Handled = true;
                    return;
                }
            }
            if (_params.UprightGuides.Count < 4 && imgRect.Contains(pos))
            {
                var (nx, ny) = CanvasToUprightSourceNorm(pos, imgRect);
                _draftUprightGuide = new UprightGuide { X0 = nx, Y0 = ny, X1 = nx, Y1 = ny };
                _overlayCanvas.CapturePointer(e.Pointer);
                RebuildOverlays();
                e.Handled = true;
                return;
            }
        }

        if (_cropMode)
        {
            double cx = imgRect.X + _params.CropX * imgRect.Width;
            double cy = imgRect.Y + (1.0 - _params.CropY - _params.CropH) * imgRect.Height;
            double cw = _params.CropW * imgRect.Width;
            double ch = _params.CropH * imgRect.Height;

            _cropHandle = CropHitTesting.HitRole(pos.X, pos.Y, cx, cy, cw, ch);
            if (_cropHandle != null)
            {
                _activeDropRole = _cropHandle;
                _cropDragStart = pos;
                _cropOrigX = _params.CropX;
                _cropOrigY = _params.CropY;
                _cropOrigW = _params.CropW;
                _cropOrigH = _params.CropH;
                if (_cropHandle == "rotate")
                {
                    double centerX = cx + cw * 0.5, centerY = cy + ch * 0.5;
                    _rotateStartAngle = Math.Atan2(pos.Y - centerY, pos.X - centerX) * 180.0 / Math.PI;
                    _rotateStartStraighten = _params.Straighten;
                    RebuildOverlays();
                }
                _overlayCanvas.CapturePointer(e.Pointer);
                return;
            }
        }

        // Interactive Masking: drag-to-draw, live brush painting, handle dragging, or color/luma range sampling
        if (!_cropMode && !_splitCompare && point.Properties.IsLeftButtonPressed && imgRect.Width > 4 && imgRect.Height > 4 && imgRect.Contains(pos))
        {
            // 1. Drag-to-draw new Linear or Radial gradient mask
            if (_maskDrawingKind is MaskKind.Linear or MaskKind.Radial)
            {
                var kind = _maskDrawingKind.Value;
                var localStart = new Point(pos.X - imgRect.X, pos.Y - imgRect.Y);
                _maskDrawingStart = localStart;
                _maskDrawingBase = new Mask { Kind = kind, Name = kind.Label(), GradientVersion = 1 };
                _maskDraft = MaskGeometryMath.Drawing(_maskDrawingBase, new MaskPoint(localStart.X, localStart.Y),
                    new MaskPoint(localStart.X, localStart.Y), new MaskSize(imgRect.Width, imgRect.Height));
                _overlayCanvas.CapturePointer(e.Pointer);
                RebuildOverlays();
                MaskDraftChanged?.Invoke(_maskDraft);
                e.Handled = true;
                return;
            }

            if (_showMaskHandles && _selectedMask != null)
            {
                bool refining = _maskTool != MaskTool.Position;
                bool paintComp = !refining && _selectedMaskComp is { Kind: MaskKind.Brush or MaskKind.Depth };
                bool paintBase = !refining && _selectedMaskComp == null && _selectedMask.Kind is MaskKind.Brush or MaskKind.Depth;

                // 2. Live Mask Brush / Refine Painting (with Auto-Mask edge snapping!)
                if (refining || paintComp || paintBase)
                {
                    double u = Math.Clamp((pos.X - imgRect.X) / imgRect.Width, 0, 1);
                    double vDown = Math.Clamp((pos.Y - imgRect.Y) / imgRect.Height, 0, 1);
                    double yUp = 1.0 - vDown;
                    var targetKind = paintComp ? _selectedMaskComp!.Kind : _selectedMask.Kind;
                    bool erasing = refining && _maskTool == MaskTool.Erase;
                    double rad = refining ? _maskBrushRadius
                        : (paintComp ? (_selectedMaskComp!.Strokes.LastOrDefault()?.Radius ?? _maskBrushRadius)
                            : (_selectedMask.Strokes.LastOrDefault()?.Radius ?? _maskBrushRadius));
                    double feather = refining ? _maskBrushFeather
                        : (paintComp ? _selectedMaskComp!.Feather : _selectedMask.Feather);
                    bool useAuto = _maskBrushAutoMask && !erasing && targetKind != MaskKind.Depth;
                    double[]? sampledRgb = useAuto ? SampleCanvasRgb?.Invoke(u, vDown) : null;

                    var paintStroke = new Stroke
                    {
                        Pts = [[u, yUp]],
                        Radius = rad,
                        Feather = feather,
                        Erasing = erasing,
                        AutoMask = useAuto && sampledRgb is { Length: 3 },
                        AutoMaskTolerance = 0.16,
                        SampleRGB = sampledRgb
                    };
                    if (e.Pointer.PointerDeviceType == PointerDeviceType.Pen)
                        paintStroke.Pressures.Add(Math.Clamp(point.Properties.Pressure, 0.15, 1.0));

                    _maskBrushPainting = true;
                    _maskBrushRefining = refining;
                    _maskBrushCompId = paintComp ? _selectedMaskComp!.Id : null;
                    _maskBrushLastNorm = new Point(u, yUp);
                    _activeMaskPaintStroke = paintStroke;
                    _overlayCanvas.CapturePointer(e.Pointer);
                    MaskPaintStrokeUpdated?.Invoke(paintStroke, refining, _maskBrushCompId, true, false);
                    e.Handled = true;
                    return;
                }

                // 3. Interactive Linear / Radial handles & body move
                var editable = GetEditableMask();
                if (editable != null)
                {
                    var localPt = new Point(pos.X - imgRect.X, pos.Y - imgRect.Y);
                    _maskDragHandle = HitTestMaskHandle(editable, localPt, imgRect);
                    _maskDragSession = new MaskDragSession(new MaskPoint(localPt.X, localPt.Y), editable);
                    _maskDragIsComponent = _selectedMaskComp != null && editable.Id == _selectedMaskComp.Id;
                    _overlayCanvas.CapturePointer(e.Pointer);
                    e.Handled = true;
                    return;
                }

                // 4. Drag-to-sample ColorRange / LuminanceRange
                var activeKind = _selectedMaskComp?.Kind ?? _selectedMask.Kind;
                if (activeKind is MaskKind.ColorRange or MaskKind.LuminanceRange)
                {
                    double u = Math.Clamp((pos.X - imgRect.X) / imgRect.Width, 0, 1);
                    double vDown = Math.Clamp((pos.Y - imgRect.Y) / imgRect.Height, 0, 1);
                    _maskColorSampling = true;
                    _overlayCanvas.CapturePointer(e.Pointer);
                    MaskColorSampleRequested?.Invoke(u, vDown, _selectedMaskComp?.Id, false);
                    e.Handled = true;
                    return;
                }
            }
        }

        // Check if eyedropper/sampler subscriber wants click inside image
        if (imgRect.Width > 1 && imgRect.Height > 1 &&
            pos.X >= imgRect.X && pos.X <= imgRect.Right &&
            pos.Y >= imgRect.Y && pos.Y <= imgRect.Bottom &&
            e.GetCurrentPoint(_overlayCanvas).Properties.IsLeftButtonPressed &&
            ImagePointClicked != null)
        {
            double nu = (pos.X - imgRect.X) / imgRect.Width;
            double nv = (pos.Y - imgRect.Y) / imgRect.Height;
            ImagePointClicked.Invoke(Math.Clamp(nu, 0, 1), Math.Clamp(nv, 0, 1));
        }

        // Otherwise pan when zoomed or in 1:1 mode when image exceeds viewport
        if (_zoomScale > 1.01 || _lastImgW > 1.01f || _lastImgH > 1.01f)
        {
            _panning = true;
            _panStart = pos;
            _panStartX = _panNormX;
            _panStartY = _panNormY;
            _overlayCanvas.CapturePointer(e.Pointer);
        }
    }

    private void OnCanvasPointerMoved(object sender, PointerRoutedEventArgs e)
    {
        if (_maskPointer == e.Pointer.PointerId)
        {
            AppendMaskPoint(e, GetDisplayedImagePixelRect());
            e.Handled = true;
            return;
        }
        var pos = e.GetCurrentPoint(_overlayCanvas).Position;
        if (_maskDrawingBase != null && _maskDrawingStart is { } dStart)
        {
            var imgRect = GetDisplayedImagePixelRect();
            var localEnd = new Point(pos.X - imgRect.X, pos.Y - imgRect.Y);
            bool shift = InputKeyboardSource.GetKeyStateForCurrentThread(Windows.System.VirtualKey.Shift).HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);
            _maskDraft = MaskGeometryMath.Drawing(_maskDrawingBase, new MaskPoint(dStart.X, dStart.Y),
                new MaskPoint(localEnd.X, localEnd.Y), new MaskSize(imgRect.Width, imgRect.Height), shift);
            RebuildOverlays();
            MaskDraftChanged?.Invoke(_maskDraft);
            e.Handled = true;
            return;
        }
        if (_maskBrushPainting && _activeMaskPaintStroke != null)
        {
            var imgRect = GetDisplayedImagePixelRect();
            if (imgRect.Width > 1 && imgRect.Height > 1)
            {
                double u = Math.Clamp((pos.X - imgRect.X) / imgRect.Width, 0, 1);
                double yUp = Math.Clamp(1.0 - (pos.Y - imgRect.Y) / imgRect.Height, 0, 1);
                var from = _maskBrushLastNorm ?? new Point(u, yUp);
                double step = Math.Max(0.003, _activeMaskPaintStroke.Radius / 4.0);
                double dx = u - from.X, dy = yUp - from.Y;
                double dist = double.Hypot(dx, dy);
                if (dist >= 0.001)
                {
                    int n = Math.Max(1, (int)(dist / step));
                    var ptInfo = e.GetCurrentPoint(_overlayCanvas);
                    double? curP = e.Pointer.PointerDeviceType == PointerDeviceType.Pen ? Math.Clamp(ptInfo.Properties.Pressure, 0.15, 1.0) : null;
                    double lastP = _activeMaskPaintStroke.Pressures.Count > 0 ? _activeMaskPaintStroke.Pressures[^1] : (curP ?? 1.0);
                    bool trackP = _activeMaskPaintStroke.Pressures.Count > 0 || curP.HasValue;
                    for (int i = 1; i <= n; i++)
                    {
                        double t = (double)i / n;
                        _activeMaskPaintStroke.Pts.Add([from.X + dx * t, from.Y + dy * t]);
                        if (trackP)
                            _activeMaskPaintStroke.Pressures.Add(lastP + ((curP ?? lastP) - lastP) * t);
                    }
                    _maskBrushLastNorm = new Point(u, yUp);
                    MaskPaintStrokeUpdated?.Invoke(_activeMaskPaintStroke, _maskBrushRefining, _maskBrushCompId, false, false);
                }
            }
            e.Handled = true;
            return;
        }
        if (_maskDragSession != null && _maskDragHandle is { } handle)
        {
            var imgRect = GetDisplayedImagePixelRect();
            var localPt = new Point(pos.X - imgRect.X, pos.Y - imgRect.Y);
            bool shift = InputKeyboardSource.GetKeyStateForCurrentThread(Windows.System.VirtualKey.Shift).HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);
            var updated = _maskDragSession.Updated(handle, new MaskPoint(localPt.X, localPt.Y),
                new MaskSize(imgRect.Width, imgRect.Height), shift);
            if (_maskDragIsComponent && _selectedMaskComp != null)
                _selectedMaskComp.ApplyGeometryFrom(updated);
            else if (_selectedMask != null)
                _selectedMask = PhosJson.DeepClone(updated);
            RebuildOverlays();
            MaskGeometryChanged?.Invoke(updated, _maskDragIsComponent, false);
            e.Handled = true;
            return;
        }
        if (_maskColorSampling)
        {
            var imgRect = GetDisplayedImagePixelRect();
            if (imgRect.Width > 1 && imgRect.Height > 1)
            {
                double u = Math.Clamp((pos.X - imgRect.X) / imgRect.Width, 0, 1);
                double vDown = Math.Clamp((pos.Y - imgRect.Y) / imgRect.Height, 0, 1);
                MaskColorSampleRequested?.Invoke(u, vDown, _selectedMaskComp?.Id, false);
            }
            e.Handled = true;
            return;
        }
        if (_straightenLineMode && _lineDragStart.HasValue)
        {
            var imgRect = GetDisplayedImagePixelRect();
            _lineDragCurrent = new Point(
                Math.Clamp(pos.X, imgRect.X, imgRect.Right),
                Math.Clamp(pos.Y, imgRect.Y, imgRect.Bottom));
            RebuildOverlays();
            e.Handled = true;
            return;
        }
        if (_uprightGuideMode && (_draftUprightGuide != null || _draggingUprightHandle.HasValue))
        {
            var imgRect = GetDisplayedImagePixelRect();
            var (nx, ny) = CanvasToUprightSourceNorm(pos, imgRect);
            if (_draftUprightGuide != null)
            {
                _draftUprightGuide.X1 = nx;
                _draftUprightGuide.Y1 = ny;
                RebuildOverlays();
            }
            else if (_draggingUprightHandle is { } h)
            {
                var next = _params.UprightGuides.Select(g => g.Clone()).ToList();
                var target = next.FirstOrDefault(g => g.Id == h.id);
                if (target != null)
                {
                    if (h.isEnd) { target.X1 = nx; target.Y1 = ny; }
                    else { target.X0 = nx; target.Y0 = ny; }
                    _params.UprightGuides = next;
                    UprightGuidesChanged?.Invoke(next, false);
                    RebuildOverlays();
                }
            }
            e.Handled = true;
            return;
        }
        if (_cropMode && _cropHandle != null)
        {
            var imgRect = GetDisplayedImagePixelRect();
            if (_activeDropRole == "rotate")
            {
                double cx = imgRect.X + (_cropOrigX + _cropOrigW * 0.5) * imgRect.Width;
                double cy = imgRect.Y + (1.0 - _cropOrigY - _cropOrigH * 0.5) * imgRect.Height;
                double curAng = Math.Atan2(pos.Y - cy, pos.X - cx) * 180.0 / Math.PI;
                double delta = curAng - _rotateStartAngle;
                while (delta > 180) delta -= 360;
                while (delta < -180) delta += 360;
                double next = Math.Clamp(_rotateStartStraighten + delta, -45.0, 45.0);
                if (Math.Abs(next) < 0.28) next = 0.0;
                StraightenAngleChanged?.Invoke(next, false);
                return;
            }

            double dx = (pos.X - _cropDragStart.X) / Math.Max(1.0, imgRect.Width);
            double dyDown = (pos.Y - _cropDragStart.Y) / Math.Max(1.0, imgRect.Height);
            double dyUp = -dyDown;

            double x0 = _cropOrigX, y0 = _cropOrigY;
            double x1 = _cropOrigX + _cropOrigW, y1 = _cropOrigY + _cropOrigH;
            const double minSize = 0.05;

            if (_activeDropRole == "move")
            {
                x0 = Math.Clamp(_cropOrigX + dx, 0.0, 1.0 - _cropOrigW);
                y0 = Math.Clamp(_cropOrigY + dyUp, 0.0, 1.0 - _cropOrigH);
                CropRectChanged?.Invoke(x0, y0, _cropOrigW, _cropOrigH, false);
                return;
            }

            if (_activeDropRole!.Contains('l')) x0 = Math.Clamp(_cropOrigX + dx, 0.0, x1 - minSize);
            if (_activeDropRole.Contains('r')) x1 = Math.Clamp(_cropOrigX + _cropOrigW + dx, x0 + minSize, 1.0);
            if (_activeDropRole.Contains('t')) y1 = Math.Clamp(_cropOrigY + _cropOrigH + dyUp, y0 + minSize, 1.0);
            if (_activeDropRole.Contains('b')) y0 = Math.Clamp(_cropOrigY + dyUp, 0.0, y1 - minSize);

            double nx = x0, ny = y0, nw = x1 - x0, nh = y1 - y0;
            if (_cropAspectLocked && _cropAspectRatio is { } targetAr && targetAr > 0.05)
            {
                double imgAspect = Math.Max(1.0, _renderedW) / Math.Max(1.0, _renderedH);
                double normAspect = targetAr / imgAspect; // nw / nh must equal normAspect
                bool horizOnly = _activeDropRole is "l" or "r";
                bool vertOnly = _activeDropRole is "t" or "b";
                if (vertOnly)
                {
                    nw = Math.Clamp(nh * normAspect, minSize, 1.0);
                    nh = nw / normAspect;
                    nx = Math.Clamp(_cropOrigX + (_cropOrigW - nw) * 0.5, 0.0, 1.0 - nw);
                }
                else
                {
                    nh = Math.Clamp(nw / normAspect, minSize, 1.0);
                    nw = nh * normAspect;
                    if (horizOnly)
                        ny = Math.Clamp(_cropOrigY + (_cropOrigH - nh) * 0.5, 0.0, 1.0 - nh);
                    else
                    {
                        if (_activeDropRole!.Contains('l')) nx = Math.Clamp(x1 - nw, 0.0, 1.0 - nw);
                        if (_activeDropRole.Contains('b')) ny = Math.Clamp(y1 - nh, 0.0, 1.0 - nh);
                    }
                }
                nx = Math.Clamp(nx, 0.0, Math.Max(0.0, 1.0 - nw));
                ny = Math.Clamp(ny, 0.0, Math.Max(0.0, 1.0 - nh));
            }
            CropRectChanged?.Invoke(nx, ny, nw, nh, false);
            return;
        }

        if (_panning)
        {
            double vw = Math.Max(1.0, ActualWidth);
            double vh = Math.Max(1.0, ActualHeight);
            _panNormX = Math.Clamp(_panStartX + (pos.X - _panStart.X) / vw, -1.5, 1.5);
            _panNormY = Math.Clamp(_panStartY + (pos.Y - _panStart.Y) / vh, -1.5, 1.5);
            ViewportRenderRequested?.Invoke();
        }
    }

    private void OnCanvasPointerReleased(object sender, PointerRoutedEventArgs e)
    {
        if (_maskPointer == e.Pointer.PointerId)
        {
            AppendMaskPoint(e, GetDisplayedImagePixelRect());
            FinishMaskStroke(commit: true);
            _overlayCanvas.ReleasePointerCapture(e.Pointer);
            e.Handled = true;
            return;
        }
        if (_maskDrawingBase != null)
        {
            var finished = _maskDraft;
            _maskDrawingBase = null;
            _maskDrawingStart = null;
            _maskDraft = null;
            _overlayCanvas.ReleasePointerCapture(e.Pointer);
            RebuildOverlays();
            if (finished != null) MaskDraftCommitted?.Invoke(finished);
            e.Handled = true;
            return;
        }
        if (_maskBrushPainting)
        {
            var stroke = _activeMaskPaintStroke;
            bool refining = _maskBrushRefining;
            var compId = _maskBrushCompId;
            _maskBrushPainting = false;
            _activeMaskPaintStroke = null;
            _maskBrushLastNorm = null;
            _overlayCanvas.ReleasePointerCapture(e.Pointer);
            if (stroke != null) MaskPaintStrokeUpdated?.Invoke(stroke, refining, compId, false, true);
            e.Handled = true;
            return;
        }
        if (_maskDragSession != null)
        {
            var finalMask = _maskDragIsComponent && _selectedMaskComp != null ? _selectedMaskComp.AsMask() : _selectedMask;
            bool isComp = _maskDragIsComponent;
            _maskDragSession = null;
            _maskDragHandle = null;
            _overlayCanvas.ReleasePointerCapture(e.Pointer);
            if (finalMask != null) MaskGeometryChanged?.Invoke(finalMask, isComp, true);
            e.Handled = true;
            return;
        }
        if (_maskColorSampling)
        {
            _maskColorSampling = false;
            _overlayCanvas.ReleasePointerCapture(e.Pointer);
            var imgRect = GetDisplayedImagePixelRect();
            var pos = e.GetCurrentPoint(_overlayCanvas).Position;
            if (imgRect.Width > 1 && imgRect.Height > 1)
            {
                double u = Math.Clamp((pos.X - imgRect.X) / imgRect.Width, 0, 1);
                double vDown = Math.Clamp((pos.Y - imgRect.Y) / imgRect.Height, 0, 1);
                MaskColorSampleRequested?.Invoke(u, vDown, _selectedMaskComp?.Id, true);
            }
            e.Handled = true;
            return;
        }
        if (_straightenLineMode && _lineDragStart is { } la)
        {
            var lb = _lineDragCurrent ?? la;
            _lineDragStart = null;
            _lineDragCurrent = null;
            _overlayCanvas.ReleasePointerCapture(e.Pointer);
            double dx = lb.X - la.X, dy = lb.Y - la.Y;
            if (double.Hypot(dx, dy) >= 12)
            {
                var (_, deg) = ComputeStraightenLineDelta(dx, dy);
                StraightenLineCompleted?.Invoke(deg);
            }
            RebuildOverlays();
            e.Handled = true;
            return;
        }
        if (_uprightGuideMode && (_draftUprightGuide != null || _draggingUprightHandle.HasValue))
        {
            _overlayCanvas.ReleasePointerCapture(e.Pointer);
            if (_draftUprightGuide is { } dg)
            {
                _draftUprightGuide = null;
                if (double.Hypot(dg.X1 - dg.X0, dg.Y1 - dg.Y0) > 0.025 && _params.UprightGuides.Count < 4)
                {
                    var next = _params.UprightGuides.Select(g => g.Clone()).ToList();
                    next.Add(dg);
                    UprightGuidesChanged?.Invoke(next, true);
                }
            }
            else if (_draggingUprightHandle.HasValue)
            {
                _draggingUprightHandle = null;
                UprightGuidesChanged?.Invoke(_params.UprightGuides.Select(g => g.Clone()).ToList(), true);
            }
            RebuildOverlays();
            e.Handled = true;
            return;
        }
        bool wasCropping = _cropHandle != null;
        string? endedRole = _activeDropRole;
        _overlayCanvas.ReleasePointerCapture(e.Pointer);
        if (wasCropping)
        {
            _cropHandle = null;
            _activeDropRole = null;
            if (endedRole == "rotate")
            {
                StraightenAngleChanged?.Invoke(_params.Straighten, true);
                RebuildOverlays();
            }
            else
            {
                CropRectChanged?.Invoke(_params.CropX, _params.CropY, _params.CropW, _params.CropH, true);
            }
        }
        _panning = false;
    }

    private void AppendMaskPoint(PointerRoutedEventArgs e, Rect imageRect)
    {
        if (_maskStroke is not { } stroke || _maskPreview is null || imageRect.Width < 1 || imageRect.Height < 1) return;
        var point = e.GetCurrentPoint(_overlayCanvas);
        double x = Math.Clamp((point.Position.X - imageRect.X) / imageRect.Width, 0, 1);
        double y = 1 - Math.Clamp((point.Position.Y - imageRect.Y) / imageRect.Height, 0, 1);
        if (stroke.Pts.LastOrDefault() is { } last && double.Hypot(last[0] - x, last[1] - y) < 0.0005)
            return;
        stroke.Pts.Add([x, y]);
        if (e.Pointer.PointerDeviceType == PointerDeviceType.Pen)
            stroke.Pressures.Add(point.Properties.Pressure);
        _maskPreview.Points.Add(new Point(imageRect.X + x * imageRect.Width, imageRect.Y + (1 - y) * imageRect.Height));
    }

    private void FinishMaskStroke(bool commit)
    {
        var stroke = _maskStroke;
        _maskStroke = null;
        _maskPointer = null;
        if (_maskPreview is not null) _overlayCanvas.Children.Remove(_maskPreview);
        _maskPreview = null;
        if (commit && stroke is { Pts.Count: > 0 }) MaskStrokeCommitted?.Invoke(stroke);
    }

    private void OnCanvasWheel(object sender, PointerRoutedEventArgs e)
    {
        if (!_hasImage || _cropMode || _maskPointer.HasValue) return;
        int delta = e.GetCurrentPoint(_overlayCanvas).Properties.MouseWheelDelta;
        double factor = delta > 0 ? 1.12 : (1.0 / 1.12);
        _zoomScale = Math.Clamp(_zoomScale * factor, 0.4, 8.0);
        if (Math.Abs(_zoomScale - 1.0) < 0.04) { _zoomScale = 1.0; _panNormX = 0; _panNormY = 0; }
        ViewportRenderRequested?.Invoke();
        e.Handled = true;
    }
}
