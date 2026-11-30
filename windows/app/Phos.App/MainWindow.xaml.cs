using Microsoft.UI;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Phos.App.Interop;
using Phos.App.Services;
using Phos.Core.Models;
using Phos.Core.Services;
using System.Runtime.InteropServices.WindowsRuntime;
using Windows.Storage.Pickers;
using Windows.UI;
using WinRT.Interop;

namespace Phos.App;

public sealed partial class MainWindow : Window
{
    [Microsoft.UI.Xaml.Data.Bindable]
    public sealed class BrowserRow
    {
        public int Index { get; init; }
        public string Name { get; init; } = string.Empty;
        public string Detail { get; init; } = string.Empty;
        public ImageSource? Thumbnail { get; init; }
        public SolidColorBrush LabelBrush { get; init; } = new(Colors.Transparent);
        public Visibility LabelVisible { get; init; } = Visibility.Collapsed;
        public Visibility CurrentVisible { get; init; } = Visibility.Collapsed;
        public double ThumbOpacity { get; init; } = 1.0;
        public SolidColorBrush RowBackground { get; init; } = new(Colors.Transparent);
        public SolidColorBrush RowBorder { get; init; } = new(Colors.Transparent);
        public Thickness RowBorderThickness { get; init; } = new(0);
    }

    private sealed record RenderJob(
        int Epoch,
        IntPtr Image,
        IntPtr SwapChain,
        string ParamsJson,
        bool FullRes,
        bool InteractiveDraft,
        bool CropMode,
        bool ShowBefore,
        bool LensCompare,
        bool SplitComparison,
        float SplitPosition,
        bool ClippingWarning,
        bool DepthOverlay,
        bool EdrEnabled,
        float NormX,
        float NormY,
        float NormW,
        float NormH,
        string? SoftProofJson,
        string? MaskOverlayId,
        bool OneToOne);

    private sealed record HistogramJob(int Epoch, IntPtr Image, string ParamsJson);

    private readonly NativeEngine _engine = new();
    private readonly WorkspaceStateModel _workspace = new();
    private readonly ThemeService _theme;
    private readonly DispatcherQueueTimer _histogramTimer;
    private readonly DispatcherQueueTimer _draftSettleTimer;
    private readonly object _renderJobLock = new();
    private readonly object _nativeLifetimeLock = new();
    private readonly AutoResetEvent _renderSignal = new(false);
    private RenderJob? _pendingRender;
    private HistogramJob? _pendingHistogram;
    private Task? _renderWorkerTask;
    private volatile bool _renderStop;
    private volatile int _renderEpoch;
    private const int MaxCachedThumbnails = 256;
    private readonly Dictionary<(Guid, int), WriteableBitmap?> _thumbnails = new();
    private readonly LinkedList<(Guid, int)> _thumbLru = new();
    private readonly Queue<(int Index, int Edge)> _thumbnailQueue = new();
    private readonly HashSet<(int Index, int Edge)> _queuedThumbSet = new();
    private int _thumbGeneration;
    private bool _thumbWorkerRunning;
    private List<(string id, string name)> _iccProfiles = new();
    private static readonly HashSet<string> RawExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        ".arw", ".cr2", ".cr3", ".nef", ".nrw", ".raf", ".orf", ".rw2", ".dng", ".pef", ".erf", ".sr2", ".srf", ".srw"
    };
    private IntPtr _swapChain;
    private IntPtr _image;
    private PhosImageInfo _imageInfo;
    private volatile bool _hasRenderedPhoto;
    private bool _isHdr;
    private bool _ready;
    private volatile bool _closed;
    private bool _refreshingBrowser;
    private bool _fusionRunning;
    private bool _exportRunning;
    private volatile bool _cancelRequested;
    private int _renderedWidth;
    private int _renderedHeight;
    private string? _openError;
    private EditParams? _cropBaseline;
    private Mask? _activeMaskDraft;

    private IntPtr Hwnd => WindowNative.GetWindowHandle(this);
    private bool HasPhoto => _image != IntPtr.Zero && _workspace.CurrentItem != null;
    private bool IsMaskUiActive => _workspace.IsMaskUiVisible(HasPhoto);
    private static string Tr(string text) => LocalizationService.Tr(text);

    public MainWindow()
    {
        InitializeComponent();
        _theme = new ThemeService(this, StudioRoot);
        try { SetTitleBar(TitleDragBar); } catch { }

        _workspace.Mode = string.Equals(_workspace.Preferences.WorkspaceMode, "filmstrip", StringComparison.OrdinalIgnoreCase)
            ? WorkspaceMode.Filmstrip
            : WorkspaceMode.Immersive;
        _theme.ApplyAppearance(_workspace.Preferences.Appearance);
        _workspace.EdrEnabled = _workspace.Preferences.EdrEnabled;

        _histogramTimer = DispatcherQueue.CreateTimer();
        _histogramTimer.IsRepeating = false;
        _histogramTimer.Interval = TimeSpan.FromMilliseconds(140);
        _histogramTimer.Tick += (_, _) => EnqueueHistogramJob();

        _draftSettleTimer = DispatcherQueue.CreateTimer();
        _draftSettleTimer.IsRepeating = false;
        _draftSettleTimer.Interval = TimeSpan.FromMilliseconds(180);
        _draftSettleTimer.Tick += (_, _) =>
        {
            if (_workspace.IsInteractiveDraft)
            {
                _workspace.IsInteractiveDraft = false;
                QueueRender();
            }
        };

        _renderWorkerTask = Task.Factory.StartNew(RenderWorkerLoop, TaskCreationOptions.LongRunning);

        BindStudioEvents();
        LocalizationService.Shared.SelectLanguage(_workspace.Preferences.Language);
        LocalizationService.Shared.LanguageChanged += RefreshText;
        StudioRoot.ActualThemeChanged += (_, _) =>
        {
            RefreshModeSwitchAppearance();
            RefreshControls();
            RefreshBrowser();
        };

        RefreshText();
        ResizePanes();
        StudioRoot.SizeChanged += (_, _) => ResizePanes();
        StudioRoot.Loaded += OnStudioLoaded;
        CanvasView.SwapChainHost.SizeChanged += (_, _) => ResizeSwapChain();
        CanvasView.SwapChainHost.CompositionScaleChanged += (_, _) => ResizeSwapChain();
        Closed += (_, _) => Cleanup();
    }

    private void OnStudioLoaded(object sender, RoutedEventArgs e)
    {
        StudioRoot.Loaded -= OnStudioLoaded;
        _ready = true;
        InitializeSwapChain();
        RefreshCluts();
        RefreshDcpProfiles();
        RefreshIccProfiles();
        ResizePanes();
        if (Program.FilesToOpen.Length > 0)
            LoadPhotos(Program.FilesToOpen);
        else
            RefreshPresentation();
    }

    private void InitializeSwapChain()
    {
        var panel = CanvasView.SwapChainHost;
        (int width, int height, float scaleX, float scaleY) = CanvasSize();
        if (!_engine.TryCreateSwapChainForPanel(panel, width, height, preferHdr: true, out _swapChain, out _isHdr))
        {
            DisplayStatus.Text = Tr("图形引擎不可用");
            return;
        }
        _engine.ResizeSwapChain(_swapChain, width, height, scaleX, scaleY);
        UpdateDisplayStatus();
    }

    private (int Width, int Height, float ScaleX, float ScaleY) CanvasSize()
    {
        var panel = CanvasView.SwapChainHost;
        float sx = Math.Max(1, panel.CompositionScaleX);
        float sy = Math.Max(1, panel.CompositionScaleY);
        return (Math.Max(1, (int)Math.Round(panel.ActualWidth * sx)),
                Math.Max(1, (int)Math.Round(panel.ActualHeight * sy)), sx, sy);
    }

    private void ResizeSwapChain()
    {
        if (_swapChain == IntPtr.Zero || _workspace.DisplayMode != CanvasDisplayMode.Single)
            return;
        var (width, height, sx, sy) = CanvasSize();
        bool resized;
        lock (_nativeLifetimeLock)
        {
            if (_swapChain == IntPtr.Zero || _closed) return;
            resized = _engine.ResizeSwapChain(_swapChain, width, height, sx, sy);
        }
        if (resized)
            QueueRender();
    }

    private void ResizePanes()
    {
        double w = StudioRoot.ActualWidth > 100 ? StudioRoot.ActualWidth : 1280;
        double h = StudioRoot.ActualHeight > 100 ? StudioRoot.ActualHeight : 800;
        var prefs = _workspace.Preferences;
        bool isFilm = _workspace.Mode == WorkspaceMode.Filmstrip;

        const double topInset = 78;
        double bottomEdge = h - 38;
        double bodyH = Math.Max(160, bottomEdge - topInset);

        double iw = Math.Clamp(prefs.InspectorWidth, 248, 304);
        double bw = Math.Clamp(prefs.BrowserWidth, 196, 260);
        if (isFilm)
        {
            // Keep room for left browser & inspector on narrow windows
            iw = Math.Min(iw, Math.Max(248, w - 500));
        }

        if (prefs.InspectorVisible)
        {
            InspectorSlot.Visibility = Visibility.Visible;
            InspectorSlot.Width = iw;
            InspectorSlot.Height = bodyH;
            InspectorSlot.Margin = new Thickness(0, topInset, 56, 0);
        }
        else
        {
            InspectorSlot.Visibility = Visibility.Collapsed;
        }

        double rightReserved = prefs.InspectorVisible ? (iw + 56 + 12) : 56;
        double filmH = 126;

        if (prefs.BrowserVisible)
        {
            BrowserSlot.Visibility = Visibility.Visible;
            if (isFilm)
            {
                double filmW = Math.Max(320, w - 12 - rightReserved);
                BrowserSlot.Width = filmW;
                BrowserSlot.Height = filmH;
                BrowserSlot.Margin = new Thickness(12, Math.Max(topInset, bottomEdge - filmH), 0, 0);
            }
            else
            {
                BrowserSlot.Width = bw;
                BrowserSlot.Height = bodyH;
                BrowserSlot.Margin = new Thickness(12, topInset, 0, 0);
            }
        }
        else
        {
            BrowserSlot.Visibility = Visibility.Collapsed;
        }

        // Toggle Mode A vs Mode B internal chrome
        BrowserModeASubheader.Visibility = isFilm ? Visibility.Collapsed : Visibility.Visible;
        Photos.Visibility = isFilm ? Visibility.Collapsed : Visibility.Visible;
        BrowserFooter.Visibility = isFilm ? Visibility.Collapsed : Visibility.Visible;
        FilmSearchBox.Visibility = isFilm ? Visibility.Visible : Visibility.Collapsed;
        FilmHeaderTools.Visibility = isFilm ? Visibility.Visible : Visibility.Collapsed;
        FilmstripList.Visibility = isFilm ? Visibility.Visible : Visibility.Collapsed;

        // Safe canvas insets so Fit mode & Grid/Compare never collide with floating islands
        double safeLeft = (!isFilm && prefs.BrowserVisible) ? (bw + 24) : 20;
        double safeRight = rightReserved;
        double safeBottom = (isFilm && prefs.BrowserVisible) ? (filmH + 46) : 38;
        CanvasView.SafeInsets = new Thickness(safeLeft, topInset, safeRight, safeBottom);

        CanvasView.FillViewport = _workspace.ViewMode == CanvasViewMode.Fill ||
            (_workspace.ViewMode == CanvasViewMode.Automatic && !isFilm);

        RefreshModeSwitchAppearance();
        QueueRender();
        RefreshCanvasOverlay();
    }

    private void RefreshModeSwitchAppearance()
    {
        bool dark = StudioRoot.ActualTheme != ElementTheme.Light;
        bool isA = _workspace.Mode == WorkspaceMode.Immersive;

        void StylePill(Button b, bool active)
        {
            b.Background = new SolidColorBrush(active
                ? (dark ? Color.FromArgb(220, 48, 48, 48) : Color.FromArgb(245, 255, 255, 255))
                : Colors.Transparent);
            b.BorderBrush = new SolidColorBrush(active
                ? ThemeService.BrandGold
                : Colors.Transparent);
            b.Foreground = new SolidColorBrush(active
                ? ThemeService.BrandGold
                : (dark ? Color.FromArgb(255, 195, 195, 195) : Color.FromArgb(255, 70, 70, 70)));
        }

        StylePill(ModeAButton, isA);
        StylePill(ModeBButton, !isA);
    }

    private async void OpenPhotosClick(object sender, RoutedEventArgs e)
    {
        var picker = new FileOpenPicker();
        foreach (string extension in WorkspaceStateModel.SupportedExtensions)
            picker.FileTypeFilter.Add(extension);
        InitializeWithWindow.Initialize(picker, Hwnd);
        var files = await picker.PickMultipleFilesAsync();
        if (!_closed && files.Count > 0)
            LoadPhotos(files.Select(file => file.Path));
    }

    private async void OpenFolderClick(object sender, RoutedEventArgs e)
    {
        var picker = new FolderPicker();
        picker.FileTypeFilter.Add("*");
        InitializeWithWindow.Initialize(picker, Hwnd);
        var folder = await picker.PickSingleFolderAsync();
        if (!_closed && folder != null)
            LoadPhotos(Array.Empty<string>(), folder.Path);
    }

    private void LoadPhotos(IEnumerable<string> paths, string? folder = null)
    {
        try
        {
            if (folder is null)
                _workspace.LoadFiles(paths);
            else
                _workspace.LoadFolder(folder);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            StatusText.Text = error.Message;
            return;
        }

        Interlocked.Increment(ref _thumbGeneration);
        _thumbnailQueue.Clear();
        _queuedThumbSet.Clear();
        _thumbnails.Clear();
        _thumbLru.Clear();
        _workspace.ReferencePhotoPath = null;
        Inspector.SetQuickColorMatchReference(null, isLockedReference: true);
        _workspace.SearchText = "";
        _workspace.FilterRating = 0;
        _workspace.FilterPicked = false;
        _workspace.CullingFilter = CullingFilter.All;
        _refreshingBrowser = true;
        try
        {
            SearchBox.Text = "";
            FilmSearchBox.Text = "";
        }
        finally
        {
            _refreshingBrowser = false;
        }
        SwitchDisplay(CanvasDisplayMode.Single, refresh: false);
        LoadCurrentImage();
        RefreshBrowser();
    }

    private void SelectPhoto(int index, bool returnToSingle = false)
    {
        if (returnToSingle)
            SwitchDisplay(CanvasDisplayMode.Single, refresh: false);
        if (index != _workspace.CurrentIndex)
        {
            _workspace.SelectIndex(index);
            LoadCurrentImage();
            RefreshBrowser();
        }
        else
        {
            RefreshPresentation();
        }
    }

    private void LoadCurrentImage(bool resetViewport = true)
    {
        Interlocked.Increment(ref _renderEpoch);
        lock (_renderJobLock)
        {
            _pendingRender = null;
            _pendingHistogram = null;
        }
        lock (_nativeLifetimeLock)
        {
            _engine.ReleaseImage(_image);
            _image = IntPtr.Zero;
        }
        _imageInfo = default;
        _openError = null;
        _hasRenderedPhoto = false;
        if (resetViewport)
        {
            _workspace.CropMode = false;
            _workspace.StraightenLineMode = false;
            _workspace.UprightGuideMode = false;
            _workspace.LevelDragging = false;
            _workspace.IsInteractiveDraft = false;
            _workspace.PointColorPicker = false;
            _workspace.LocalPointColorMaskId = null;
            _workspace.WhiteBalancePicker = false;
            _workspace.RetouchActive = false;
            _workspace.MaskDrawingKind = null;
            _activeMaskDraft = null;
            _workspace.AutoToneStrength = 1;
            _workspace.ShowBefore = false;
            _workspace.LensCompare = false;
            _workspace.LensGrid = false;
            _cropBaseline = null;
            Inspector.ResetPhotoTools();
            CanvasView.ResetZoomPan();
        }

        if (_workspace.CurrentItem is { } photo)
        {
            _image = _engine.OpenImageEx(photo.FilePath, _workspace.Params.RawEmbeddedLensCorrection,
                _workspace.Params.LibRawHighlightMode, out _imageInfo, out string error);
            if (!HasPhoto)
                _openError = error;
            else
            {
                photo.CameraModel = _imageInfo.CameraModel;
                photo.LensModel = _imageInfo.LensModel;
                photo.ShutterSeconds = _imageInfo.ShutterSeconds;
                photo.Aperture = _imageInfo.Aperture;
                photo.Iso = _imageInfo.Iso;
                photo.FocalLengthMm = _imageInfo.FocalLengthMm;
                _renderedWidth = _imageInfo.Width;
                _renderedHeight = _imageInfo.Height;
                CanvasView.SetRenderedDimensions(_renderedWidth, _renderedHeight);
            }
        }
        if (!HasPhoto)
            Inspector.Histogram.Clear();
        RefreshPresentation();
    }

    private void PhotoSelectionChanged(object sender, SelectionChangedEventArgs e) =>
        HandleBrowserSelectionChanged(Photos, e);

    private void FilmSelectionChanged(object sender, SelectionChangedEventArgs e) =>
        HandleBrowserSelectionChanged(FilmstripList, e);

    private void HandleBrowserSelectionChanged(ListView listView, SelectionChangedEventArgs e)
    {
        if (_refreshingBrowser) return;
        _workspace.SelectedPhotoIds.Clear();
        foreach (var row in listView.SelectedItems.OfType<BrowserRow>())
            _workspace.SelectedPhotoIds.Add(_workspace.Items[row.Index].Id);

        if (e.AddedItems.OfType<BrowserRow>().LastOrDefault() is { } current)
            SelectPhoto(current.Index);
        else
            RefreshPresentation();
    }

    private static Color ColorForLabel(ColorLabel label) => label switch
    {
        ColorLabel.Red => Color.FromArgb(255, 235, 87, 87),
        ColorLabel.Yellow => Color.FromArgb(255, 242, 201, 76),
        ColorLabel.Green => Color.FromArgb(255, 111, 207, 151),
        ColorLabel.Blue => Color.FromArgb(255, 86, 156, 214),
        ColorLabel.Purple => Color.FromArgb(255, 187, 107, 217),
        _ => Colors.Transparent
    };

    private void RefreshBrowser()
    {
        _refreshingBrowser = true;
        try
        {
            var visible = _workspace.VisibleIndices;
            bool isFilm = _workspace.Mode == WorkspaceMode.Filmstrip;
            var rows = visible.Select(i =>
            {
                var photo = _workspace.Items[i];
                bool isCurrent = i == _workspace.CurrentIndex;
                bool isMulti = _workspace.SelectedPhotoIds.Contains(photo.Id);

                var parts = new List<string> { photo.ExtensionUpper };
                if (photo.Picked) parts.Add(Tr("已标记"));
                if (photo.Rejected) parts.Add(Tr("已淘汰"));
                if (photo.Rating > 0) parts.Add(new string('★', Math.Clamp(photo.Rating, 0, 5)));
                if (photo.IsVirtualCopy) parts.Add(Tr("虚拟副本"));
                if (_workspace.CullMetrics.TryGetValue(photo.Id, out var cm))
                {
                    if (cm.EyesClosed) parts.Add(Tr("闭眼"));
                    else if (cm.IsBlurry) parts.Add(Tr("模糊"));
                    else if (cm.IsBurstBest) parts.Add(Tr("连拍精选"));
                    else parts.Add($"{(int)Math.Round(cm.OverallScore)}");
                }

                var thumb = GetThumbnail(i, 160);
                var labelColor = ColorForLabel(photo.ColorLabel);
                var bgColor = isCurrent
                    ? Color.FromArgb(36, 201, 168, 118)
                    : isMulti
                        ? Color.FromArgb(20, 201, 168, 118)
                        : Colors.Transparent;
                var borderColor = isCurrent
                    ? Color.FromArgb(145, 201, 168, 118)
                    : Colors.Transparent;

                return new BrowserRow
                {
                    Index = i,
                    Name = photo.DisplayName,
                    Detail = string.Join(" · ", parts),
                    Thumbnail = thumb,
                    LabelBrush = new SolidColorBrush(labelColor),
                    LabelVisible = photo.ColorLabel == ColorLabel.None ? Visibility.Collapsed : Visibility.Visible,
                    CurrentVisible = isCurrent ? Visibility.Visible : Visibility.Collapsed,
                    ThumbOpacity = photo.Rejected ? 0.42 : 1.0,
                    RowBackground = new SolidColorBrush(bgColor),
                    RowBorder = new SolidColorBrush(borderColor),
                    RowBorderThickness = new Thickness(isCurrent ? 1.0 : 0.0)
                };
            }).ToArray();

            Photos.ItemsSource = isFilm ? null : rows;
            FilmstripList.ItemsSource = isFilm ? rows : null;

            var activeList = isFilm ? FilmstripList : Photos;
            BrowserRow? scrollTarget = null;
            foreach (var row in rows)
            {
                if (row.Index == _workspace.CurrentIndex || _workspace.SelectedPhotoIds.Contains(_workspace.Items[row.Index].Id))
                    activeList.SelectedItems.Add(row);
                if (row.Index == _workspace.CurrentIndex)
                    scrollTarget = row;
            }
            if (scrollTarget != null)
                activeList.ScrollIntoView(scrollTarget);

            string folderName = _workspace.FolderPath is { } folder
                ? Path.GetFileName(Path.TrimEndingDirectorySeparator(folder))
                : Tr("照片");
            BrowserHeading.Text = isFilm ? folderName : Tr("照片");
            BrowserFolderMeta.Text = $"{(_workspace.FolderPath != null ? folderName : Tr("尚未打开文件夹"))} · {rows.Length} {Tr("张照片")}";

            string emptyMsg = _workspace.Items.Count == 0
                ? (_workspace.FolderPath is null ? Tr("打开文件夹开始选片") : Tr("文件夹里没有支持的图像"))
                : (rows.Length == 0 ? Tr("没有符合筛选条件的照片") : string.Empty);
            BrowserEmptyText.Text = emptyMsg;
            BrowserEmptyText.Visibility = string.IsNullOrEmpty(emptyMsg) ? Visibility.Collapsed : Visibility.Visible;

            int visiblePos = -1;
            for (int r = 0; r < visible.Count; r++)
            {
                if (visible[r] == _workspace.CurrentIndex) { visiblePos = r + 1; break; }
            }
            string posStr = visiblePos > 0 ? $"{visiblePos} / {rows.Length}" : $"{rows.Length} {Tr("张")}";
            BrowserCountText.Text = _workspace.SelectedPhotoIds.Count > 1
                ? $"{Tr("已选")} {_workspace.SelectedPhotoIds.Count} · {posStr}"
                : posStr;
            PhotoCount.Text = $"{rows.Length} / {_workspace.Items.Count}";
        }
        finally
        {
            _refreshingBrowser = false;
        }
        QueueNextThumbnail();
    }

    private void SearchChanged(object sender, TextChangedEventArgs e)
    {
        if (!_ready || _refreshingBrowser) return;
        string txt = (sender as TextBox)?.Text ?? string.Empty;
        _workspace.SearchText = txt;
        _refreshingBrowser = true;
        try
        {
            if (!ReferenceEquals(sender, SearchBox)) SearchBox.Text = txt;
            if (!ReferenceEquals(sender, FilmSearchBox)) FilmSearchBox.Text = txt;
        }
        finally
        {
            _refreshingBrowser = false;
        }
        RefreshBrowser();
        RefreshDisplayMode();
    }

    private void RefreshPresentation()
    {
        if (!_ready || _closed) return;
        InspectorHost.IsEnabled = HasPhoto;
        CanvasView.SwapChainHost.Opacity = HasPhoto ? 1 : 0;
        RefreshControls();
        QueueRender();
        RefreshDisplayMode();
        QueueHistogram();

        var photo = _workspace.CurrentItem;
        WindowTitleText.Text = photo?.FileName ?? Tr("Phos · 打开文件夹开始编辑");
        FormatBadge.Text = photo?.ExtensionUpper ?? string.Empty;
        StatusDot.Fill = new SolidColorBrush(_openError is { Length: > 0 } || _workspace.SidecarReadFailed
            ? Color.FromArgb(255, 255, 165, 80)
            : Color.FromArgb(255, 115, 212, 148));
        StatusText.Text = _openError is { Length: > 0 } error ? error
            : _workspace.SidecarReadFailed ? Tr("无法读取旁档。原有旁档将保留。")
            : photo is null ? Tr("打开照片或文件夹开始编辑")
            : HasPhoto ? $"{photo.DisplayName}  ·  {_imageInfo.Width} × {_imageInfo.Height}"
            : Tr("无法打开照片");
    }

    private void StyleChromeButton(Button btn, bool active)
    {
        bool dark = StudioRoot.ActualTheme != ElementTheme.Light;
        btn.Background = new SolidColorBrush(active ? Color.FromArgb(40, 201, 168, 118) : Colors.Transparent);
        if (btn.Content is FontIcon fi)
        {
            fi.Foreground = new SolidColorBrush(active
                ? ThemeService.BrandGold
                : (dark ? Color.FromArgb(255, 242, 242, 242) : Color.FromArgb(255, 26, 26, 26)));
        }
    }

    private void RefreshControls()
    {
        if (_workspace.ActivePointColorSwatchId is not { } id || !_workspace.Params.PointColors.Any(s => s.Id == id))
            _workspace.ActivePointColorSwatchId = _workspace.Params.PointColors.LastOrDefault()?.Id;
        if (_workspace.SelectedMaskId is { } smId && !_workspace.Params.Masks.Any(m => m.Id == smId))
        {
            _workspace.SelectedMaskId = null;
            _workspace.SelectedMaskComponentId = null;
            _workspace.ShowMaskOverlay = false;
        }
        bool isRaw = _workspace.CurrentItem is { } curItem && RawExtensions.Contains(Path.GetExtension(curItem.FilePath));
        Inspector.BindState(_workspace.Params, _workspace.ShowBefore, _workspace.CropMode,
            _workspace.WhiteBalancePicker, _workspace.PointColorPicker && !_workspace.LocalPointColorMaskId.HasValue, _workspace.ActivePointColorSwatchId,
            _workspace.LensCompare, _workspace.LensGrid, _workspace.AutoToneBaseline != null,
            _workspace.AutoToneScene, _workspace.AutoToneStrength, HasPhoto, _imageInfo.HasDisparity != 0,
            isRaw, _imageInfo.Width, _imageInfo.Height, _workspace.StraightenLineMode, _workspace.UprightGuideMode,
            _workspace.ConstrainRotateCrop, _workspace.CropAspectPresetId, _workspace.CropAspectLocked);
        Inspector.SetAutoToneConfidence(_workspace.AutoToneConfidence);
        Inspector.RetouchPainting = _workspace.RetouchActive;
        Inspector.MaskPanel.BindState(
            _workspace.Params.Masks,
            _workspace.SelectedMaskId,
            _workspace.SelectedMaskComponentId,
            _workspace.ShowMaskOverlay,
            _workspace.MaskTool,
            _workspace.BrushRadius,
            _workspace.BrushFeather,
            _workspace.BrushAutoMask,
            _workspace.PointColorPicker,
            _workspace.LocalPointColorMaskId,
            HasPhoto,
            _workspace.CropMode);

        UndoButton.IsEnabled = HasPhoto && _workspace.History.CanUndo && !_workspace.CropMode;
        RedoButton.IsEnabled = HasPhoto && _workspace.History.CanRedo && !_workspace.CropMode;
        PrevPhotoButton.IsEnabled = _workspace.CurrentIndex > 0;
        NextPhotoButton.IsEnabled = _workspace.CurrentIndex >= 0 && _workspace.CurrentIndex + 1 < _workspace.Items.Count;
        ZoomModeButton.IsEnabled = HasPhoto;
        ZoomModeText.Text = _workspace.OneToOne ? "1:1"
            : _workspace.CropMode ? Tr("裁剪")
            : _workspace.ViewMode switch
            {
                CanvasViewMode.Fit => Tr("适合"),
                CanvasViewMode.Fill => Tr("铺满"),
                _ => _workspace.Mode == WorkspaceMode.Immersive ? Tr("铺满") : Tr("适合")
            };

        FullResButton.IsEnabled = HasPhoto && !_workspace.CropMode;
        BeforeButton.IsEnabled = HasPhoto && !_workspace.CropMode;
        ExportButton.IsEnabled = HasPhoto && !_exportRunning && !_workspace.CropMode;

        StyleChromeButton(BrowserToggleButton, _workspace.Preferences.BrowserVisible);
        StyleChromeButton(InspectorToggleButton, _workspace.Preferences.InspectorVisible);
        StyleChromeButton(FullResButton, _workspace.FullResPreview || _workspace.OneToOne);
        StyleChromeButton(BeforeButton, _workspace.ShowBefore);

        // Right floating tool rail state
        RailCropButton.IsEnabled = HasPhoto;
        RailWbButton.IsEnabled = HasPhoto && !_workspace.CropMode;
        RailAutoToneButton.IsEnabled = HasPhoto && !_workspace.CropMode;
        RailMasksButton.IsEnabled = HasPhoto && !_workspace.CropMode;
        RailOneToOneButton.IsEnabled = HasPhoto && !_workspace.CropMode;
        RailBrushButton.IsEnabled = HasPhoto && !_workspace.CropMode;

        _workspace.Category = Inspector.ActiveCategory;
        bool inMasks = IsMaskUiActive;
        StyleChromeButton(RailCropButton, _workspace.CropMode);
        StyleChromeButton(RailWbButton, _workspace.WhiteBalancePicker);
        StyleChromeButton(RailAutoToneButton, _workspace.AutoToneBaseline != null);
        StyleChromeButton(RailMasksButton, _workspace.Preferences.InspectorVisible && Inspector.ActiveCategory == InspectorCategory.Masks && !_workspace.CropMode);
        StyleChromeButton(RailOneToOneButton, _workspace.OneToOne);
        RailBrushIcon.Glyph = (inMasks && _workspace.MaskTool == MaskTool.Erase) ? "\uE75C" : "\uE70F";
        StyleChromeButton(RailBrushButton, inMasks && _workspace.SelectedMaskId.HasValue && _workspace.MaskTool != MaskTool.Position);

        // Stars, Color Labels, Pick/Reject/Sync & Status Indicators
        int rating = _workspace.CurrentItem?.Rating ?? 0;
        bool picked = _workspace.CurrentItem?.Picked == true;
        bool rejected = _workspace.CurrentItem?.Rejected == true;
        var activeColor = _workspace.CurrentItem?.ColorLabel ?? ColorLabel.None;
        bool hasCurrent = _workspace.CurrentItem != null;
        bool dark = StudioRoot.ActualTheme != ElementTheme.Light;

        StatusColorLabels.Visibility = hasCurrent ? Visibility.Visible : Visibility.Collapsed;
        var labelMap = new (Button btn, Microsoft.UI.Xaml.Shapes.Ellipse dot, ColorLabel lbl)[]
        {
            (StatusColorRed, StatusDotRed, ColorLabel.Red),
            (StatusColorYellow, StatusDotYellow, ColorLabel.Yellow),
            (StatusColorGreen, StatusDotGreen, ColorLabel.Green),
            (StatusColorBlue, StatusDotBlue, ColorLabel.Blue),
            (StatusColorPurple, StatusDotPurple, ColorLabel.Purple)
        };
        foreach (var (cBtn, cDot, cLbl) in labelMap)
        {
            bool active = activeColor == cLbl;
            cBtn.IsEnabled = hasCurrent && !_workspace.CropMode;
            cDot.Opacity = active ? 1.0 : 0.45;
            cDot.Stroke = active ? new SolidColorBrush(Colors.White) : null;
            cDot.StrokeThickness = active ? 1.5 : 0;
        }

        FontIcon[] starIcons =
        [
            BrowserStarIcon1, BrowserStarIcon2, BrowserStarIcon3, BrowserStarIcon4, BrowserStarIcon5,
            FilmStarIcon1, FilmStarIcon2, FilmStarIcon3, FilmStarIcon4, FilmStarIcon5,
            StatusStarIcon1, StatusStarIcon2, StatusStarIcon3, StatusStarIcon4, StatusStarIcon5
        ];
        Button[] starBtns =
        [
            BrowserStar1, BrowserStar2, BrowserStar3, BrowserStar4, BrowserStar5,
            FilmStar1, FilmStar2, FilmStar3, FilmStar4, FilmStar5,
            StatusStar1, StatusStar2, StatusStar3, StatusStar4, StatusStar5
        ];
        var goldBrush = new SolidColorBrush(ThemeService.BrandGold);
        var dimBrush = new SolidColorBrush(Color.FromArgb(130, 160, 160, 160));
        var pillNeutralBg = new SolidColorBrush(dark ? Color.FromArgb(255, 42, 42, 42) : Color.FromArgb(255, 226, 226, 226));
        var pillNeutralFg = new SolidColorBrush(dark ? Color.FromArgb(255, 225, 225, 225) : Color.FromArgb(255, 36, 36, 36));
        for (int i = 0; i < starBtns.Length; i++)
        {
            int starVal = (i % 5) + 1;
            starBtns[i].IsEnabled = hasCurrent && !_workspace.CropMode;
            starIcons[i].Glyph = starVal <= rating ? "\uE735" : "\uE734";
            starIcons[i].Foreground = starVal <= rating ? goldBrush : dimBrush;
        }

        BrowserPickButton.IsEnabled = FilmPickButton.IsEnabled = StatusPickButton.IsEnabled = hasCurrent && !_workspace.CropMode;
        StatusRejectButton.IsEnabled = hasCurrent && !_workspace.CropMode;
        foreach (var icon in new[] { BrowserPickIcon, FilmPickIcon })
            icon.Foreground = picked ? goldBrush : dimBrush;

        StatusPickButton.Visibility = StatusRejectButton.Visibility = hasCurrent ? Visibility.Visible : Visibility.Collapsed;
        StatusPickButton.Background = picked ? goldBrush : pillNeutralBg;
        StatusPickIcon.Glyph = picked ? "\uE73E" : "\uE7C1";
        StatusPickIcon.Foreground = picked ? new SolidColorBrush(Colors.Black) : pillNeutralFg;
        StatusPickLabel.Text = Tr(picked ? "已标记" : "标记");
        StatusPickLabel.Foreground = picked ? new SolidColorBrush(Colors.Black) : pillNeutralFg;

        var rejectRed = new SolidColorBrush(Color.FromArgb(220, 217, 70, 70));
        StatusRejectButton.Background = rejected ? rejectRed : pillNeutralBg;
        StatusRejectIcon.Foreground = rejected ? new SolidColorBrush(Colors.White) : pillNeutralFg;
        StatusRejectLabel.Text = Tr(rejected ? "已淘汰" : "淘汰");
        StatusRejectLabel.Foreground = rejected ? new SolidColorBrush(Colors.White) : pillNeutralFg;

        StatusClippingButton.IsEnabled = HasPhoto && !_workspace.CropMode;
        StatusClippingIcon.Foreground = _workspace.ShowClippingWarning
            ? new SolidColorBrush(Color.FromArgb(255, 255, 165, 80))
            : dimBrush;

        bool fullResActive = _workspace.FullResPreview || _workspace.OneToOne;
        StatusFullResButton.Visibility = HasPhoto ? Visibility.Visible : Visibility.Collapsed;
        StatusFullResButton.IsEnabled = HasPhoto && !_workspace.CropMode;
        StatusFullResButton.Background = fullResActive ? goldBrush : pillNeutralBg;
        StatusFullResLabel.Foreground = fullResActive ? new SolidColorBrush(Colors.Black) : pillNeutralFg;
        StatusFullResLabel.Text = _renderedWidth > 1 && _renderedHeight > 1
            ? $"{Tr(fullResActive ? "全像素" : "预览")} {_renderedWidth}×{_renderedHeight}"
            : Tr(fullResActive ? "全像素" : "预览");

        bool jobBusy = _exportRunning || _fusionRunning;
        StatusCancelJobButton.Visibility = jobBusy ? Visibility.Visible : Visibility.Collapsed;
        StatusCancelJobButton.IsEnabled = jobBusy && !_cancelRequested;
        StatusCancelJobButton.Background = rejectRed;
        StatusCancelJobLabel.Foreground = new SolidColorBrush(Colors.White);

        StatusEdrButton.Background = _workspace.EdrEnabled ? goldBrush : pillNeutralBg;
        DisplayStatus.Foreground = _workspace.EdrEnabled ? new SolidColorBrush(Colors.Black) : dimBrush;

        BrowserSyncButton.IsEnabled = FilmSyncButton.IsEnabled = HasPhoto && _workspace.SelectedPhotoIds.Count > 1;
        RebuildTopMenuBar();
    }

    private void RefreshCanvasOverlay()
    {
        if (_workspace.DisplayMode != CanvasDisplayMode.Single) return;
        _workspace.Category = Inspector.ActiveCategory;
        bool inMasks = IsMaskUiActive;
        string? badge = _workspace.StraightenLineMode ? Tr("拖动画线以校平地平线或竖直线") :
            _workspace.UprightGuideMode ? $"{Tr("参考线透视校正")} ({_workspace.Params.UprightGuides.Count}/4)" :
            _workspace.CropMode ? Tr("裁剪参考") :
            (inMasks && _workspace.MaskDrawingKind == MaskKind.Linear) ? Tr("在画布上拖动绘制线性渐变（Esc 取消）") :
            (inMasks && _workspace.MaskDrawingKind == MaskKind.Radial) ? Tr("在画布上拖动绘制径向渐变（Esc 取消）") :
            _workspace.WhiteBalancePicker ? Tr("白平衡取样") :
            (inMasks && _workspace.PointColorPicker && _workspace.LocalPointColorMaskId.HasValue) ? Tr("局部点颜色取样") :
            (_workspace.PointColorPicker && !_workspace.LocalPointColorMaskId.HasValue) ? Tr("点颜色取样") :
            Inspector.IsPickingFocus ? Tr("点击画布对焦") :
            _workspace.ShowBefore ? Tr("原图") : null;
        CanvasView.UpdateSingleState(HasPhoto, _workspace.Params, _workspace.CropMode, _workspace.LensGrid,
            _workspace.SplitComparison && !_workspace.CropMode && !_workspace.ShowBefore, _workspace.SplitPosition, badge,
            _workspace.LevelDragging, _workspace.StraightenLineMode, _workspace.UprightGuideMode,
            _workspace.CropAspectRatio, _workspace.CropAspectLocked, _imageInfo.Width, _imageInfo.Height,
            _workspace.ConstrainRotateCrop);

        if (inMasks)
        {
            var selectedMask = _workspace.SelectedMaskId is Guid smId
                ? _workspace.Params.Masks.FirstOrDefault(m => m.Id == smId)
                : null;
            var selectedComp = selectedMask != null && _workspace.SelectedMaskComponentId is Guid scId
                ? selectedMask.Components.FirstOrDefault(c => c.Id == scId)
                : null;
            bool showHandles = !_workspace.WhiteBalancePicker && !_workspace.PointColorPicker && !_workspace.RetouchActive &&
                !Inspector.IsPickingFocus && !_workspace.StraightenLineMode && !_workspace.UprightGuideMode;
            CanvasView.UpdateMaskCanvasState(selectedMask, selectedComp, _workspace.MaskTool,
                _workspace.MaskDrawingKind, showHandles, _workspace.BrushRadius, _workspace.BrushFeather, _workspace.BrushAutoMask);
        }
        else
        {
            CanvasView.UpdateMaskCanvasState(null, null, MaskTool.Position, null, false,
                _workspace.BrushRadius, _workspace.BrushFeather, _workspace.BrushAutoMask);
        }

        CanvasView.UpdateSoftProofState(_workspace.SoftProofEnabled, _workspace.SoftProofProfileId,
            _workspace.SoftProofIntent == 1 ? "relativeColorimetric" : "perceptual",
            _workspace.SoftProofSimulatePaper, _workspace.SoftProofGamutWarning, _iccProfiles);
        if (_workspace.UprightGuideMode)
            RefreshUprightSolution();
    }

    private void QueueRender()
    {
        if (_closed || !HasPhoto || _swapChain == IntPtr.Zero || _workspace.DisplayMode != CanvasDisplayMode.Single)
            return;
        _workspace.Category = Inspector.ActiveCategory;
        bool inMasks = IsMaskUiActive;
        string json;
        string? maskOverlayId;
        bool fullResolution = _workspace.FullResPreview || _workspace.OneToOne;
        bool interactiveDraft = (_workspace.IsInteractiveDraft || (inMasks && _activeMaskDraft != null)) && !fullResolution;
        if (inMasks && _activeMaskDraft != null)
        {
            var draftParams = _workspace.Params.Clone();
            draftParams.Masks.Add(_activeMaskDraft);
            json = draftParams.ToJson();
            maskOverlayId = _activeMaskDraft.Id.ToString();
        }
        else
        {
            json = _workspace.Params.ToJson();
            maskOverlayId = (inMasks && _workspace.ShowMaskOverlay && _workspace.SelectedMaskId is Guid ovId)
                ? ovId.ToString()
                : null;
        }
        bool split = _workspace.SplitComparison && !_workspace.ShowBefore && !_workspace.CropMode;
        string? softProofJson = BuildSoftProofJson();
        var (x, y, w, h) = CanvasView.ComputeImageNormRect(_workspace.OneToOne);

        var job = new RenderJob(
            _renderEpoch, _image, _swapChain, json,
            fullResolution, interactiveDraft, _workspace.CropMode, _workspace.ShowBefore,
            _workspace.LensCompare, split, (float)_workspace.SplitPosition,
            _workspace.ShowClippingWarning, Inspector.ShowDepthOverlay,
            _isHdr && _workspace.EdrEnabled, x, y, w, h, softProofJson, maskOverlayId, _workspace.OneToOne);

        lock (_renderJobLock)
        {
            _pendingRender = job;
        }
        _renderSignal.Set();
    }

    private void QueueHistogram()
    {
        _histogramTimer.Stop();
        if (!_closed && HasPhoto)
            _histogramTimer.Start();
    }

    private void EnqueueHistogramJob()
    {
        if (_closed || !HasPhoto) return;
        var job = new HistogramJob(_renderEpoch, _image, PreviewParams().ToJson());
        lock (_renderJobLock)
        {
            _pendingHistogram = job;
        }
        _renderSignal.Set();
    }

    private EditParams PreviewParams()
    {
        if (!_workspace.ShowBefore && !_workspace.LensCompare)
            return _workspace.Params;
        var p = _workspace.Params.Clone();
        if (_workspace.LensCompare && p.LensCorrection is { } lens)
            lens.Enabled = false;
        if (_workspace.ShowBefore)
        {
            p = EditGroupExtensions.Apply(new EditParams(), p,
                EditGroup.WhiteBalance | EditGroup.Tone | EditGroup.Color | EditGroup.Detail | EditGroup.Effects | EditGroup.Masks);
        }
        return p;
    }

    private string? BuildSoftProofJson()
    {
        if (!_workspace.SoftProofEnabled || _workspace.CropMode) return null;
        return System.Text.Json.JsonSerializer.Serialize(new
        {
            enabled = true,
            profileID = _workspace.SoftProofProfileId,
            intent = _workspace.SoftProofIntent == 1 ? "relativeColorimetric" : "perceptual",
            simulatePaperAndInk = _workspace.SoftProofSimulatePaper,
            gamutWarning = _workspace.SoftProofGamutWarning
        });
    }

    private void RenderWorkerLoop()
    {
        while (!_renderStop)
        {
            try { _renderSignal.WaitOne(250); }
            catch (ObjectDisposedException) { break; }
            while (!_renderStop)
            {
                RenderJob? renderJob = null;
                HistogramJob? histJob = null;
                lock (_renderJobLock)
                {
                    // Always prioritize latest interactive canvas frame over histogram
                    if (_pendingRender != null)
                    {
                        renderJob = _pendingRender;
                        _pendingRender = null;
                    }
                    else if (_pendingHistogram != null)
                    {
                        histJob = _pendingHistogram;
                        _pendingHistogram = null;
                    }
                }
                if (renderJob == null && histJob == null) break;

                if (renderJob != null)
                {
                    if (renderJob.Epoch != _renderEpoch || _closed) continue;
                    bool ok;
                    int iw = 0, ih = 0;
                    string err = string.Empty;
                    lock (_nativeLifetimeLock)
                    {
                        if (_renderStop || _closed || renderJob.Epoch != _renderEpoch) continue;
                        ok = _engine.RenderToSwapChainEx(
                            renderJob.Image, renderJob.SwapChain, renderJob.ParamsJson,
                            renderJob.FullRes, renderJob.CropMode, renderJob.ShowBefore,
                            renderJob.LensCompare, renderJob.SplitComparison, renderJob.SplitPosition,
                            renderJob.ClippingWarning, renderJob.EdrEnabled,
                            renderJob.NormX, renderJob.NormY, renderJob.NormW, renderJob.NormH,
                            out iw, out ih, out err, renderJob.DepthOverlay,
                            renderJob.InteractiveDraft, renderJob.SoftProofJson, renderJob.MaskOverlayId);
                    }
                    if (_closed || renderJob.Epoch != _renderEpoch) continue;
                    if (!ok)
                    {
                        string errCopy = err;
                        DispatcherQueue.TryEnqueue(() =>
                        {
                            if (!_closed && renderJob.Epoch == _renderEpoch)
                            {
                                _hasRenderedPhoto = false;
                                StatusText.Text = errCopy;
                            }
                        });
                        continue;
                    }
                    _hasRenderedPhoto = true;

                    int prevW = Volatile.Read(ref _renderedWidth), prevH = Volatile.Read(ref _renderedHeight);
                    double prevAspect = prevH > 0 ? (double)prevW / prevH : 0.0;
                    double nextAspect = ih > 0 ? (double)iw / ih : 0.0;
                    bool dimsChanged = iw != prevW || ih != prevH;
                    bool layoutChanged = (renderJob.OneToOne && dimsChanged) ||
                                         Math.Abs(nextAspect - prevAspect) > 0.002 ||
                                         prevW <= 1 || prevH <= 1;
                    if (layoutChanged)
                    {
                        Volatile.Write(ref _renderedWidth, iw);
                        Volatile.Write(ref _renderedHeight, ih);
                        DispatcherQueue.TryEnqueue(() =>
                        {
                            if (_closed || renderJob.Epoch != _renderEpoch) return;
                            CanvasView.SetRenderedDimensions(iw, ih);
                            RefreshCanvasOverlay();
                            RefreshControls();
                            QueueRender();
                        });
                    }
                    else if (dimsChanged)
                    {
                        Volatile.Write(ref _renderedWidth, iw);
                        Volatile.Write(ref _renderedHeight, ih);
                        DispatcherQueue.TryEnqueue(() =>
                        {
                            if (_closed || renderJob.Epoch != _renderEpoch) return;
                            bool fullResActive = _workspace.FullResPreview || _workspace.OneToOne;
                            StatusFullResLabel.Text = $"{Tr(fullResActive ? "全像素" : "预览")} {iw}×{ih}";
                        });
                    }
                }
                else if (histJob != null)
                {
                    if (histJob.Epoch != _renderEpoch || _closed) continue;
                    bool ok;
                    int[]? r = null, g = null, b = null, l = null;
                    lock (_nativeLifetimeLock)
                    {
                        if (_renderStop || _closed || histJob.Epoch != _renderEpoch) continue;
                        ok = _engine.RenderHistogram(histJob.Image, histJob.ParamsJson, out r, out g, out b, out l);
                    }
                    if (ok && !_closed && histJob.Epoch == _renderEpoch && r != null && g != null && b != null && l != null)
                    {
                        var rr = r; var gg = g; var bb = b; var ll = l;
                        DispatcherQueue.TryEnqueue(() =>
                        {
                            if (!_closed && histJob.Epoch == _renderEpoch)
                                Inspector.Histogram.Update(rr, gg, bb, ll);
                        });
                    }
                }
            }
        }
    }

    private void SwitchDisplay(CanvasDisplayMode mode, bool refresh = true)
    {
        if (mode != CanvasDisplayMode.Single && _workspace.CropMode)
            EndCrop(accept: false);
        _workspace.DisplayMode = mode;
        if (refresh) RefreshDisplayMode();
        if (mode == CanvasDisplayMode.Single) QueueRender();
    }

    private void RefreshDisplayMode()
    {
        var mode = _workspace.DisplayMode;
        CanvasView.SetDisplayMode(mode);
        _thumbnailQueue.Clear();
        _queuedThumbSet.Clear();
        if (mode == CanvasDisplayMode.Grid)
        {
            var tiles = _workspace.VisibleIndices.Select(i => (i, _workspace.Items[i], GetThumbnail(i, 192))).ToArray();
            CanvasView.PopulateGrid(tiles, _workspace.CurrentIndex, _workspace.SelectedPhotoIds);
        }
        else if (mode is CanvasDisplayMode.Compare or CanvasDisplayMode.Reference)
        {
            var indices = mode == CanvasDisplayMode.Reference
                ? _workspace.Items.Select((p, i) => (p, i)).Where(x => x.i == _workspace.CurrentIndex ||
                    x.p.FilePath == _workspace.ReferencePhotoPath && !x.p.IsVirtualCopy).Select(x => x.i).Take(2)
                : ComparisonIndices();
            var panes = indices.Select(i => (_workspace.Items[i].DisplayName, GetThumbnail(i, 768), i == _workspace.CurrentIndex)).ToArray();
            string title = mode == CanvasDisplayMode.Reference ? "参考图" :
                _workspace.CompareSubMode == CompareSubMode.Survey ? "筛选" : "对比";
            CanvasView.PopulateCompareOrReference(Tr(title), panes, mode == CanvasDisplayMode.Reference);
        }
        RefreshCanvasOverlay();
        QueueNextThumbnail();
    }

    private IEnumerable<int> ComparisonIndices()
    {
        int current = _workspace.CurrentIndex;
        var candidates = _workspace.VisibleIndices;
        int limit = _workspace.CompareSubMode == CompareSubMode.Survey ? 4 : 2;
        if (_workspace.CompareSubMode == CompareSubMode.SideBySide && _workspace.ComparePrimaryId is Guid primaryId)
        {
            int primaryIdx = -1;
            foreach (int i in candidates)
            {
                if (_workspace.Items[i].Id == primaryId) { primaryIdx = i; break; }
            }
            if (primaryIdx >= 0)
            {
                var ordered = new List<int> { primaryIdx };
                if (current >= 0 && current != primaryIdx && candidates.Contains(current))
                    ordered.Add(current);
                foreach (int i in candidates.Where(i => i != primaryIdx && i != current && _workspace.SelectedPhotoIds.Contains(_workspace.Items[i].Id)))
                {
                    if (ordered.Count >= limit) break;
                    ordered.Add(i);
                }
                foreach (int i in candidates.Where(i => !ordered.Contains(i)).OrderBy(i => Math.Abs(i - primaryIdx)))
                {
                    if (ordered.Count >= limit) break;
                    ordered.Add(i);
                }
                return ordered;
            }
        }
        return candidates.Where(i => i == current || _workspace.SelectedPhotoIds.Contains(_workspace.Items[i].Id))
            .Concat(candidates.Where(i => i != current).OrderBy(i => Math.Abs(i - current)))
            .Distinct().Take(limit).Order();
    }

    private void StoreThumbnail((Guid, int) key, WriteableBitmap? bitmap)
    {
        if (!_thumbnails.ContainsKey(key))
        {
            while (_thumbnails.Count >= MaxCachedThumbnails && _thumbLru.First is { } oldest)
            {
                _thumbLru.RemoveFirst();
                _thumbnails.Remove(oldest.Value);
            }
            _thumbLru.AddLast(key);
        }
        _thumbnails[key] = bitmap;
    }

    private WriteableBitmap? GetThumbnail(int index, int edge)
    {
        if (index < 0 || index >= _workspace.Items.Count) return null;
        var key = (_workspace.Items[index].Id, edge);
        if (_thumbnails.TryGetValue(key, out var bitmap)) return bitmap;
        if (_queuedThumbSet.Add((index, edge)))
            _thumbnailQueue.Enqueue((index, edge));
        return null;
    }

    private void QueueNextThumbnail()
    {
        if (_thumbWorkerRunning || _closed || _thumbnailQueue.Count == 0) return;
        _thumbWorkerRunning = true;
        _ = ProcessThumbnailQueueAsync();
    }

    private async Task ProcessThumbnailQueueAsync()
    {
        int processedSinceRefresh = 0;
        try
        {
            while (!_closed && _thumbnailQueue.TryDequeue(out var request))
            {
                _queuedThumbSet.Remove(request);
                var (index, edge) = request;
                if (index < 0 || index >= _workspace.Items.Count) continue;
                var photo = _workspace.Items[index];
                var key = (photo.Id, edge);
                if (_thumbnails.ContainsKey(key)) continue;

                int gen = Volatile.Read(ref _thumbGeneration);
                bool isCurrent = photo.Id == _workspace.CurrentItem?.Id && HasPhoto;
                IntPtr currentHandle = isCurrent ? _image : IntPtr.Zero;
                int epoch = _renderEpoch;
                string? currentParamsJson = isCurrent ? _workspace.Params.ToJson() : null;
                string filePath = photo.FilePath;
                Guid? vcId = photo.VirtualCopyId;

                var decoded = await Task.Run(() =>
                    DecodeThumbnailBgra8Background(filePath, vcId, isCurrent, currentHandle, epoch, currentParamsJson, edge));

                if (_closed || gen != Volatile.Read(ref _thumbGeneration)) return;

                WriteableBitmap? bmp = null;
                if (decoded is { } frame && frame.W > 0 && frame.H > 0 && frame.Bytes.Length >= frame.W * frame.H * 4)
                {
                    bmp = new WriteableBitmap(frame.W, frame.H);
                    using var stream = bmp.PixelBuffer.AsStream();
                    stream.Write(frame.Bytes);
                    bmp.Invalidate();
                }
                StoreThumbnail(key, bmp);
                processedSinceRefresh++;

                if (_thumbnailQueue.Count == 0 || processedSinceRefresh >= 6)
                {
                    processedSinceRefresh = 0;
                    RefreshBrowser();
                    if (_workspace.DisplayMode != CanvasDisplayMode.Single)
                        RefreshDisplayMode();
                }
            }
        }
        finally
        {
            _thumbWorkerRunning = false;
            if (!_closed && _thumbnailQueue.Count > 0)
                QueueNextThumbnail();
        }
    }

    private (int W, int H, byte[] Bytes)? DecodeThumbnailBgra8Background(
        string filePath, Guid? virtualCopyId, bool isCurrent, IntPtr currentHandle,
        int epoch, string? currentParamsJson, int edge)
    {
        if (_closed) return null;
        if (isCurrent && currentHandle != IntPtr.Zero && currentParamsJson != null)
        {
            lock (_nativeLifetimeLock)
            {
                if (_closed || epoch != _renderEpoch || _image != currentHandle) return null;
                if (_engine.RenderThumbnailBgra8(currentHandle, currentParamsJson, edge, out int cw, out int ch, out byte[] cbytes, out _))
                    return (cw, ch, cbytes);
            }
            return null;
        }

        var sidecar = SidecarStore.Load(filePath);
        var p = virtualCopyId is { } copyId ? sidecar.Sidecar.VirtualCopies.FirstOrDefault(v => v.Id == copyId)?.Params
            : sidecar is { Exists: true, ReadFailed: false } ? sidecar.Sidecar.Params
            : XmpSidecar.Read(filePath)?.Params;
        p ??= new EditParams();

        IntPtr handle = _engine.OpenImageEx(filePath, p.RawEmbeddedLensCorrection, p.LibRawHighlightMode, out _, out _);
        if (handle == IntPtr.Zero) return null;
        try
        {
            if (_closed) return null;
            if (!_engine.RenderThumbnailBgra8(handle, p.ToJson(), edge, out int w, out int h, out byte[] bytes, out _))
                return null;
            return (w, h, bytes);
        }
        finally
        {
            _engine.ReleaseImage(handle);
        }
    }

    private void UpdateDisplayStatus()
    {
        if (_swapChain != IntPtr.Zero)
            DisplayStatus.Text = _isHdr && _workspace.EdrEnabled ? "scRGB EDR" : (_workspace.EdrEnabled ? "EDR" : "SDR");
    }

    private void Cleanup()
    {
        _closed = true;
        _renderStop = true;
        Interlocked.Increment(ref _renderEpoch);
        Interlocked.Increment(ref _thumbGeneration);
        _histogramTimer.Stop();
        _draftSettleTimer.Stop();
        lock (_renderJobLock)
        {
            _pendingRender = null;
            _pendingHistogram = null;
        }
        _renderSignal.Set();
        bool workerDone = false;
        try { workerDone = _renderWorkerTask?.Wait(3000) ?? true; } catch { }
        _thumbnailQueue.Clear();
        _queuedThumbSet.Clear();
        _thumbLru.Clear();
        LocalizationService.Shared.LanguageChanged -= RefreshText;
        _theme.Detach();
        lock (_nativeLifetimeLock)
        {
            _engine.ReleaseImage(_image);
            _image = IntPtr.Zero;
            _engine.DestroySwapChain(_swapChain);
            _swapChain = IntPtr.Zero;
            _engine.Dispose();
        }
        if (workerDone) _renderSignal.Dispose();
    }

    internal bool SmokeStartupSucceeded => _ready && _swapChain != IntPtr.Zero &&
        (Program.FilesToOpen.Length == 0 || _hasRenderedPhoto);
}
