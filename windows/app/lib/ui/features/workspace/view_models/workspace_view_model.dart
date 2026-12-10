import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import '../../../../data/services/camera_card.dart';
import '../../../../data/services/clut_hierarchy.dart';
import '../../../../data/services/localization_service.dart';
import '../../../../data/services/native_bridge.dart';
import '../../../../data/services/phos_ffi.dart';
import '../../../../data/services/preset_store.dart';
import '../../../../data/services/sidecar_store.dart';
import '../../../../domain/models/edit_params.dart';
import '../../../../domain/models/parameter_schema.dart';
import '../../../../domain/models/sidecar_models.dart';

enum WorkspaceMode { edit, browse }

enum FilmstripDock { automatic, left, bottom }

enum CanvasViewMode { automatic, fit, fill, manual }
enum CanvasDisplayMode { single, grid, compare, survey, reference }
enum MaskTool { position, paint, erase }

class WorkspaceViewModel extends ChangeNotifier {
  static const Set<String> supportedExtensions = {
    '.jpg', '.jpeg', '.png', '.tif', '.tiff', '.webp', '.bmp', '.heic', '.heif', '.hif', '.avif',
    '.arw', '.cr2', '.cr3', '.nef', '.nrw', '.raf', '.dng', '.orf', '.rw2',
    '.pef', '.srw', '.3fr', '.iiq', '.rwl',
  };

  final PhosEngineFfi engine = PhosEngineFfi();
  final NativeBridge bridge = NativeBridge.shared;
  final HistoryStack history = HistoryStack();

  StreamSubscription<FrameRenderEvent>? _frameSub;
  Timer? _histDebounce;
  int _mainRenderRequestId = 0;

  bool _initialized = false;
  bool _disposed = false;
  bool get initialized => _initialized;
  String? engineError;
  String statusMessage = '';

  // Appearance & Workspace Session State
  bool darkMode = true;
  WorkspaceMode workspaceMode = WorkspaceMode.edit;
  FilmstripDock filmstripDock = FilmstripDock.automatic;
  CanvasViewMode canvasViewMode = CanvasViewMode.automatic;
  CanvasDisplayMode displayMode = CanvasDisplayMode.single;
  bool browserVisible = true;
  bool inspectorVisible = true;
  double browserWidth = 212;
  double inspectorWidth = 276;

  // Inspector State
  InspectorCategory activeCategory = InspectorCategory.light;
  final Map<String, bool> expandedGroups = {
    '白平衡': true,
    '基本': true,
    '质感与饱和度': true,
    '曲线': true,
    '颜色分级': true,
    'HSL · 混色': true,
    '黑白': false,
    '校准': false,
    '胶片 CLUT': true,
    '细节': true,
    '效果': true,
    '焦外散景': false,
    '镜头校正': false,
    '变换与裁剪': true,
    '局部调整（蒙版）': true,
  };
  int curveChannel = 0; // 0=RGB, 1=Luma, 2=R, 3=G, 4=B
  int gradeBand = 1; // 0=Shadow, 1=Mid, 2=High
  int hslBandIndex = 0;

  // Photo Library & Selection
  String? currentFolder;
  CameraCardScan? cameraCard;
  bool get isReadingCard => cameraCard != null;
  final List<PhotoItem> items = [];
  int currentIndex = -1;
  final Set<String> selectedPhotoIds = {};
  String searchText = '';
  int filterRating = 0;
  Set<int> exactRatings = const {};
  bool filterPicked = false;
  bool hideRejected = false;

  // Current Loaded Image
  int _currentImageHandle = 0;
  String? referencePhotoPath;
  PhotoImageInfo currentImageInfo = const PhotoImageInfo();
  EditParams params = EditParams();
  EditParams? copiedParams;
  HistogramData histogram = HistogramData.empty;

  // Live Render Texture Dimensions & Viewport
  int renderedWidth = 0;
  int renderedHeight = 0;
  int secondaryWidth = 0;
  int secondaryHeight = 0;
  bool isRendering = false;
  bool _interactiveEditing = false;
  int _renderRequestId = 0;

  // Viewport Zoom & Pan
  bool oneToOne = false;
  bool fullResPreview = false;
  double zoomFactor = 1.0;
  ui.Offset panOffset = ui.Offset.zero;

  // Comparison & Tool Modes
  bool showBefore = false;
  bool splitComparison = false;
  double splitPosition = 0.5;
  bool lensCompare = false;
  bool showClippingWarning = false;
  bool showDepthOverlay = false;
  bool cropMode = false;
  bool whiteBalancePicker = false;
  bool pointColorPicker = false;
  bool bokehFocusPicker = false;
  bool retouchActive = false;
  bool guidedUprightActive = false;
  bool autoSyncXmp = false;
  final SoftProofConfig softProof = SoftProofConfig();

  // Masks
  String? selectedMaskId;
  bool showMaskOverlay = true;
  MaskTool maskTool = MaskTool.position;
  double brushRadius = 0.05;
  double brushFeather = 0.5;
  bool brushAutoMask = true;

  // Catalogs from Engine
  List<String> clutNames = [];
  ClutFolderNode clutTree = ClutFolderNode();
  List<String> dcpProfiles = [];
  List<String> iccProfiles = [];
  List<Map<String, dynamic>> lensProfiles = [];
  List<Preset> presets = [];

  // Export settings
  final ExportSettings exportSettings = ExportSettings();
  String? lastExportDir;

  // Thumbnail decoded ui.Image LRU cache (max 80 entries)
  final Map<String, ui.Image> _thumbImages = {};
  final Set<String> _loadingThumbs = {};
  int _thumbGeneration = 0;

  // Active floating sheet / popover flags
  bool busyJob = false;
  String busyLabel = '';

  PhotoItem? get currentPhoto =>
      (currentIndex >= 0 && currentIndex < items.length) ? items[currentIndex] : null;
  bool get hasPhoto => _currentImageHandle != 0 && currentPhoto != null;
  int get mainTextureId => bridge.mainTextureId;
  int get secondaryTextureId => bridge.secondaryTextureId;

  /// STRICT RULE: Only show mask UI/overlays when inside the Mask inspector tab (and not cropping).
  bool get isMaskMenuActive =>
      workspaceMode == WorkspaceMode.edit &&
      activeCategory == InspectorCategory.masks &&
      !cropMode;

  bool get usesFill =>
      canvasViewMode == CanvasViewMode.fill ||
      (canvasViewMode == CanvasViewMode.automatic &&
          workspaceMode == WorkspaceMode.edit &&
          !browserVisible && !inspectorVisible);

  FilmstripDock resolvedFilmstripDock(double width) {
    if (width < 920) return FilmstripDock.bottom;
    if (filmstripDock != FilmstripDock.automatic) return filmstripDock;
    if (workspaceMode == WorkspaceMode.browse) return FilmstripDock.bottom;
    final imageWidth = renderedWidth > 0
        ? renderedWidth
        : currentImageInfo.width;
    final imageHeight = renderedHeight > 0
        ? renderedHeight
        : currentImageInfo.height;
    return imageHeight > imageWidth ? FilmstripDock.left : FilmstripDock.bottom;
  }

  String get viewingTitle {
    if (oneToOne) return '1:1';
    if (cropMode) return tr('裁剪');
    if (canvasViewMode == CanvasViewMode.manual) return tr('自定');
    return usesFill ? tr('铺满') : tr('适合');
  }

  List<int> get visibleIndices {
    final q = searchText.trim().toLowerCase();
    final out = <int>[];
    for (int i = 0; i < items.length; i++) {
      final item = items[i];
      if (hideRejected && item.rejected) continue;
      if (filterRating > 0 && item.rating < filterRating) continue;
      if (exactRatings.isNotEmpty && !exactRatings.contains(item.rating)) {
        continue;
      }
      if (filterPicked && !item.picked) continue;
      if (q.isNotEmpty) {
        final matchName = item.displayName.toLowerCase().contains(q);
        final matchKw = item.keywords.any((k) => k.toLowerCase().contains(q));
        if (!matchName && !matchKw) continue;
      }
      out.add(i);
    }
    return out;
  }

  int? get visiblePosition {
    final vis = visibleIndices;
    final pos = vis.indexOf(currentIndex);
    return pos >= 0 ? pos + 1 : null;
  }

  int? get previousVisibleIndex {
    for (final index in visibleIndices.reversed) {
      if (index < currentIndex) return index;
    }
    return null;
  }

  int? get nextVisibleIndex {
    for (final index in visibleIndices) {
      if (index > currentIndex) return index;
    }
    return null;
  }

  PhotoMask? get selectedMask {
    if (selectedMaskId == null) return null;
    for (final m in params.masks) {
      if (m.id == selectedMaskId) return m;
    }
    return null;
  }

  Future<void> initialize({List<String> startupArgs = const []}) async {
    if (_initialized) return;
    await LocalizationService.shared.initialize();
    await bridge.initialize();
    await bridge.setDarkMode(darkMode);

    _frameSub = bridge.frameEvents.listen((event) {
      if (event.slot == 0) {
        if (event.requestId != _mainRenderRequestId) return;
        if (event.error.isEmpty && event.width > 0 && event.height > 0) {
          renderedWidth = event.width;
          renderedHeight = event.height;
        }
        isRendering = false;
        notifyListeners();
      } else if (event.slot == 1) {
        if (event.error.isEmpty && event.width > 0 && event.height > 0) {
          secondaryWidth = event.width;
          secondaryHeight = event.height;
        }
        notifyListeners();
      }
    });

    final ok = engine.initialize();
    if (!ok) {
      engineError = engine.initError ?? 'PhosEngine.dll 未能初始化';
    } else {
      clutNames = engine.listCluts();
      clutTree = ClutFolderNode.buildTree(clutNames);
      dcpProfiles = engine.listDcpProfiles();
      iccProfiles = engine.listIccProfiles();
      lensProfiles = engine.listLensProfiles();
    }
    presets = PresetStore.load();
    _initialized = true;
    notifyListeners();

    // Support passing folder or photo on command line
    for (final arg in startupArgs) {
      if (arg.startsWith('--')) continue;
      if (Directory(arg).existsSync()) {
        await openFolder(arg);
        return;
      } else if (File(arg).existsSync()) {
        await openFiles([arg]);
        return;
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _histDebounce?.cancel();
    _frameSub?.cancel();
    _clearThumbCache();
    if (_currentImageHandle != 0) engine.releaseImage(_currentImageHandle);
    engine.dispose();
    super.dispose();
  }

  /// Public notification trigger for view-level UI state updates.
  void refresh() => notifyListeners();

  // MARK: - Appearance & Layout

  void setDarkMode(bool dark) {
    if (darkMode == dark) return;
    darkMode = dark;
    bridge.setDarkMode(dark);
    notifyListeners();
  }

  void setWorkspaceMode(WorkspaceMode mode) {
    if (workspaceMode == mode || (isReadingCard && mode == WorkspaceMode.edit)) return;
    workspaceMode = mode;
    displayMode = mode == WorkspaceMode.browse
        ? CanvasDisplayMode.grid
        : CanvasDisplayMode.single;
    cropMode = false;
    whiteBalancePicker = false;
    pointColorPicker = false;
    bokehFocusPicker = false;
    guidedUprightActive = false;
    maskTool = MaskTool.position;
    oneToOne = false;
    zoomFactor = 1.0;
    panOffset = ui.Offset.zero;
    if (canvasViewMode == CanvasViewMode.manual) {
      canvasViewMode = CanvasViewMode.automatic;
    }
    requestRender(interactive: false);
    notifyListeners();
  }

  void toggleGridView() {
    if (workspaceMode != WorkspaceMode.browse) {
      setWorkspaceMode(WorkspaceMode.browse);
      return;
    }
    displayMode = displayMode == CanvasDisplayMode.grid
        ? CanvasDisplayMode.single
        : CanvasDisplayMode.grid;
    requestRender(interactive: false);
    notifyListeners();
  }

  void setFilmstripDock(FilmstripDock dock) {
    if (filmstripDock == dock) return;
    filmstripDock = dock;
    notifyListeners();
  }

  void toggleExactRating(int rating) {
    final ratings = {...exactRatings};
    if (!ratings.remove(rating)) ratings.add(rating);
    exactRatings = Set.unmodifiable(ratings);
    filterRating = 0;
    notifyListeners();
  }

  void toggleBrowserVisible() {
    browserVisible = !browserVisible;
    notifyListeners();
  }

  void toggleInspectorVisible() {
    inspectorVisible = !inspectorVisible;
    notifyListeners();
  }

  void setActiveCategory(InspectorCategory cat) {
    if (activeCategory == cat) return;
    activeCategory = cat;
    if (cat != InspectorCategory.masks) {
      maskTool = MaskTool.position;
    }
    if (cat != InspectorCategory.geometry && cropMode) {
      cropMode = false;
    }
    requestRender(interactive: false);
    notifyListeners();
  }

  void toggleGroupExpanded(String group) {
    expandedGroups[group] = !(expandedGroups[group] ?? true);
    notifyListeners();
  }

  // MARK: - Open Folder / Files

  Future<void> pickAndOpenFolder() async {
    final folder = await bridge.pickFolder(title: tr('选择照片文件夹'));
    if (folder != null && folder.isNotEmpty) {
      await openFolder(folder);
    }
  }

  Future<void> pickAndOpenFiles() async {
    final paths = await bridge.pickFiles(
      title: tr('打开照片'),
      multiple: true,
      filters: const [
        {
          'label': '照片与 RAW 文件',
          'spec': '*.jpg;*.jpeg;*.png;*.tif;*.tiff;*.arw;*.cr2;*.cr3;*.nef;*.raf;*.dng;*.orf;*.rw2;*.heic',
        },
        {'label': '所有文件', 'spec': '*.*'},
      ],
    );
    if (paths.isNotEmpty) {
      await openFiles(paths);
    }
  }

  Future<void> openFolder(String folderPath) async {
    final dir = Directory(folderPath);
    if (!dir.existsSync()) return;
    currentFolder = folderPath;
    final files = <String>[];
    for (final entity in dir.listSync(followLinks: false)) {
      if (entity is File) {
        final ext = p.extension(entity.path).toLowerCase();
        if (supportedExtensions.contains(ext)) {
          files.add(entity.path);
        }
      }
    }
    files.sort((a, b) => p.basename(a).toLowerCase().compareTo(p.basename(b).toLowerCase()));
    await _loadPhotoList(files);
  }

  Future<void> openFiles(List<String> filePaths) async {
    if (filePaths.isEmpty) return;
    currentFolder = p.dirname(filePaths.first);
    await _loadPhotoList(filePaths);
  }

  Future<void> openCameraCard(CameraCardScan scan) async {
    cameraCard = scan;
    currentFolder = scan.source;
    _clearThumbCache();
    _releaseCurrentImage();
    items
      ..clear()
      ..addAll(scan.photos.map((photo) => photo.toPhotoItem()));
    selectedPhotoIds.clear();
    currentIndex = -1;
    workspaceMode = WorkspaceMode.browse;
    displayMode = CanvasDisplayMode.grid;
    statusMessage = '';
    notifyListeners();
    if (items.isNotEmpty) await selectPhoto(0);
  }

  void openPhotoInEdit(int index) {
    selectPhoto(index);
    if (isReadingCard) {
      if (displayMode == CanvasDisplayMode.grid) toggleGridView();
    } else {
      setWorkspaceMode(WorkspaceMode.edit);
    }
  }

  Future<void> _loadPhotoList(List<String> paths) async {
    cameraCard = null;
    _clearThumbCache();
    items.clear();
    selectedPhotoIds.clear();
    currentIndex = -1;

    for (final fp in paths) {
      final sc = SidecarStore.load(fp).sidecar;
      items.add(PhotoItem(
        filePath: fp,
        rating: sc.rating,
        picked: sc.picked,
        rejected: sc.rejected,
        colorLabel: sc.colorLabel,
        keywords: List<String>.from(sc.keywords),
        params: sc.params.clone(),
        snapshots: List<EditSnapshot>.from(sc.snapshots),
      ));
      for (final vc in sc.virtualCopies) {
        items.add(PhotoItem(
          filePath: fp,
          virtualCopyId: vc.id,
          virtualCopyName: vc.name,
          rating: vc.rating,
          picked: vc.picked,
          rejected: vc.rejected,
          colorLabel: vc.colorLabel,
          keywords: List<String>.from(vc.keywords),
          params: vc.params.clone(),
          snapshots: List<EditSnapshot>.from(vc.snapshots),
        ));
      }
    }
    notifyListeners();

    if (items.isNotEmpty) {
      await selectPhoto(0);
      _scheduleVisibleThumbnails();
    } else {
      _releaseCurrentImage();
      await bridge.clearTexture(slot: 0);
      notifyListeners();
    }
  }

  void _clearThumbCache() {
    _thumbGeneration++;
    for (final img in _thumbImages.values) {
      img.dispose();
    }
    _thumbImages.clear();
    _loadingThumbs.clear();
  }

  void _releaseCurrentImage() {
    final handle = _currentImageHandle;
    _currentImageHandle = 0;
    _mainRenderRequestId = ++_renderRequestId;
    isRendering = false;
    renderedWidth = 0;
    renderedHeight = 0;
    currentImageInfo = const PhotoImageInfo();
    histogram = HistogramData.empty;
    if (handle != 0) unawaited(_retireImage(handle));
  }

  Future<void> _retireImage(int handle) async {
    if (!await bridge.retireRenderImage(handle)) engine.releaseImage(handle);
  }

  Future<void> selectPhoto(int index) async {
    if (index < 0 || index >= items.length) return;
    if (currentIndex == index && _currentImageHandle != 0) return;

    // Persist outgoing photo edits
    if (currentPhoto != null) {
      currentPhoto!.params = params.clone();
      _persistItemSidecar(currentPhoto!);
    }

    currentIndex = index;
    final item = items[index];
    params = item.params.clone();
    history.reset(params);
    selectedMaskId = params.masks.isNotEmpty ? params.masks.first.id : null;
    oneToOne = false;
    zoomFactor = 1.0;
    panOffset = ui.Offset.zero;
    whiteBalancePicker = false;
    pointColorPicker = false;
    bokehFocusPicker = false;
    cropMode = false;
    showBefore = false;
    bridge.setTitle('${item.displayName} — Phos');
    notifyListeners();

    _releaseCurrentImage();
    final (opened, err) = engine.openImage(
      item.filePath,
      rawEmbeddedLens: params.rawEmbeddedLensCorrection,
      libRawHighlightMode: params.libRawHighlightMode,
    );
    if (opened == null) {
      statusMessage = '无法打开 ${item.fileName}: ${err ?? "未知错误"}';
      notifyListeners();
      return;
    }

    _currentImageHandle = opened.handleAddress;
    currentImageInfo = opened.info;
    statusMessage = '';

    // Auto-match lens profile if unset & camera EXIF has lens info
    if (params.lensCorrection == null && opened.info.lensModel.isNotEmpty) {
      final matched = engine.autoMatchLens(
        opened.info.cameraModel,
        opened.info.lensModel,
        opened.info.focalLengthMm,
        opened.info.aperture,
      );
      if (matched != null && matched['profileID'] != null) {
        params.lensCorrection = LensCorrection.fromJson(matched);
      }
    }

    requestRender(interactive: false);
    _scheduleHistogram();
    _scheduleVisibleThumbnails();
    notifyListeners();
  }

  void navigatePhoto(int delta) {
    final target = delta < 0 ? previousVisibleIndex : nextVisibleIndex;
    if (target != null) selectPhoto(target);
  }

  // MARK: - Thumbnails

  ui.Image? thumbnailFor(PhotoItem item) {
    final cached = _thumbImages[item.id];
    if (cached != null) return cached;
    if (!_loadingThumbs.contains(item.id) && !item.thumbFailed && engine.isReady) {
      _loadSingleThumbnail(item);
    }
    return null;
  }

  void _scheduleVisibleThumbnails() {
    final vis = visibleIndices;
    final start = math.max(0, (vis.indexOf(currentIndex).clamp(0, vis.length)) - 6);
    final end = math.min(vis.length, start + 18);
    for (int i = start; i < end; i++) {
      final item = items[vis[i]];
      if (!_thumbImages.containsKey(item.id) && !_loadingThumbs.contains(item.id)) {
        _loadSingleThumbnail(item);
      }
    }
  }

  Future<void> _loadSingleThumbnail(PhotoItem item) async {
    if (!engine.isReady || item.thumbFailed || _loadingThumbs.length >= 3) {
      return;
    }
    final generation = _thumbGeneration;
    _loadingThumbs.add(item.id);
    await Future<void>.delayed(const Duration(milliseconds: 8));
    if (generation != _thumbGeneration) return;
    try {
      final (opened, _) = engine.openImage(item.filePath);
      if (opened == null) {
        item.thumbFailed = true;
        return;
      }
      final RenderedThumb? thumb;
      try {
        thumb = engine.renderThumbnailRgba(
          opened.handleAddress,
          item.params.toJsonString(),
          maxEdge: 180,
        );
      } finally {
        engine.releaseImage(opened.handleAddress);
      }
      if (thumb == null) {
        item.thumbFailed = true;
        return;
      }
      final completer = Completer<ui.Image>();
      ui.decodeImageFromPixels(
        thumb.rgba,
        thumb.width,
        thumb.height,
        ui.PixelFormat.rgba8888,
        completer.complete,
      );
      final img = await completer.future;
      if (generation != _thumbGeneration) {
        img.dispose();
        return;
      }
      if (_thumbImages.length >= 80) {
        _thumbImages.remove(_thumbImages.keys.first)?.dispose();
      }
      _thumbImages[item.id] = img;
    } finally {
      if (generation == _thumbGeneration) {
        _loadingThumbs.remove(item.id);
        notifyListeners();
      }
    }
  }

  // MARK: - Live GPU Rendering & Edit Pipeline

  void beginInteractiveEdit() {
    _interactiveEditing = true;
  }

  void updateParams(void Function(EditParams p) mutate, {bool commit = false}) {
    mutate(params);
    if (currentPhoto != null) {
      currentPhoto!.params = params.clone();
    }
    requestRender(interactive: _interactiveEditing && !commit);
    if (commit) {
      endInteractiveEdit();
    } else {
      notifyListeners();
    }
  }

  void commitParams(EditParams next) {
    params = next.clone();
    if (currentPhoto != null) {
      currentPhoto!.params = params.clone();
    }
    _interactiveEditing = false;
    history.push(params);
    if (currentPhoto != null) _persistItemSidecar(currentPhoto!);
    requestRender(interactive: false);
    _scheduleHistogram();
    notifyListeners();
  }

  void endInteractiveEdit() {
    _interactiveEditing = false;
    history.push(params);
    if (currentPhoto != null) {
      currentPhoto!.params = params.clone();
      _persistItemSidecar(currentPhoto!);
    }
    requestRender(interactive: false);
    _scheduleHistogram();
    notifyListeners();
  }

  void requestRender({bool interactive = false}) {
    if (!engine.isReady ||
        _currentImageHandle == 0 ||
        bridge.mainTextureId < 0 ||
        displayMode == CanvasDisplayMode.grid) {
      return;
    }
    _mainRenderRequestId = ++_renderRequestId;
    isRendering = true;
    final activeMaskId = (isMaskMenuActive && showMaskOverlay && selectedMaskId != null)
        ? selectedMaskId!
        : '';
    final clipFlags = (showClippingWarning ? 1 : 0) | (showDepthOverlay ? 2 : 0);

    bridge.submitRenderFrame(
      slot: 0,
      enginePtr: engine.engineAddress,
      imagePtr: _currentImageHandle,
      paramsJson: params.toJsonString(),
      fullRes: (fullResPreview || oneToOne) && !interactive,
      interactiveDraft: interactive,
      cropMode: cropMode,
      beforeOriginal: showBefore,
      lensCompare: lensCompare,
      splitComparison: splitComparison,
      splitPosition: splitPosition,
      clippingOverlay: clipFlags,
      softProofJson: softProof.enabled ? jsonEncode(softProof.toJson()) : '',
      maskOverlayId: activeMaskId,
      requestId: _mainRenderRequestId,
    );
  }

  /// Renders a preview of candidate params into texture slot 1 (for AI Workbench Before/After).
  void renderSecondaryPreview(EditParams candidate) {
    if (!engine.isReady || _currentImageHandle == 0 || bridge.secondaryTextureId < 0) {
      return;
    }
    bridge.submitRenderFrame(
      slot: 1,
      enginePtr: engine.engineAddress,
      imagePtr: _currentImageHandle,
      paramsJson: candidate.toJsonString(),
      interactiveDraft: true,
      requestId: ++_renderRequestId,
    );
  }

  void _scheduleHistogram() {
    _histDebounce?.cancel();
    _histDebounce = Timer(const Duration(milliseconds: 90), () {
      if (!engine.isReady || _currentImageHandle == 0) return;
      histogram = engine.computeHistogram(_currentImageHandle, params.toJsonString());
      notifyListeners();
    });
  }

  void undo() {
    final prev = history.undo();
    if (prev == null) return;
    params = prev;
    if (currentPhoto != null) {
      currentPhoto!.params = params.clone();
      _persistItemSidecar(currentPhoto!);
    }
    requestRender(interactive: false);
    _scheduleHistogram();
    notifyListeners();
  }

  void redo() {
    final next = history.redo();
    if (next == null) return;
    params = next;
    if (currentPhoto != null) {
      currentPhoto!.params = params.clone();
      _persistItemSidecar(currentPhoto!);
    }
    requestRender(interactive: false);
    _scheduleHistogram();
    notifyListeners();
  }

  void resetAllParams() {
    selectedMaskId = null;
    commitParams(EditParams());
  }

  void resetGroup(String group) {
    if (group == '局部调整（蒙版）') selectedMaskId = null;
    commitParams(ParameterGroupSchema.reset(group, params));
  }

  // MARK: - Rating, Pick, Reject, Color Label, Keywords, Virtual Copies, Snapshots

  void setRating(int stars) {
    final item = currentPhoto;
    if (item == null) return;
    item.rating = item.rating == stars ? 0 : stars.clamp(0, 5);
    _persistItemSidecar(item);
    notifyListeners();
  }

  void togglePick() {
    final item = currentPhoto;
    if (item == null) return;
    item.picked = !item.picked;
    if (item.picked) item.rejected = false;
    _persistItemSidecar(item);
    notifyListeners();
  }

  void toggleReject() {
    final item = currentPhoto;
    if (item == null) return;
    item.rejected = !item.rejected;
    if (item.rejected) item.picked = false;
    _persistItemSidecar(item);
    notifyListeners();
  }

  void setColorLabel(ColorLabel label, {PhotoItem? target}) {
    final item = target ?? currentPhoto;
    if (item == null) return;
    item.colorLabel = item.colorLabel == label ? ColorLabel.none : label;
    _persistItemSidecar(item);
    notifyListeners();
  }

  void addKeyword(String kw) {
    final item = currentPhoto;
    final trimmed = kw.trim();
    if (item == null || trimmed.isEmpty) return;
    if (!item.keywords.contains(trimmed)) {
      item.keywords.add(trimmed);
      _persistItemSidecar(item);
      notifyListeners();
    }
  }

  void removeKeyword(String kw) {
    final item = currentPhoto;
    if (item == null) return;
    item.keywords.remove(kw);
    _persistItemSidecar(item);
    notifyListeners();
  }

  void createVirtualCopy({PhotoItem? target}) {
    final source = target ?? currentPhoto;
    if (source == null) return;
    final existingCount = items
        .where((it) => it.filePath == source.filePath && it.isVirtualCopy)
        .length;
    final vc = PhotoItem(
      filePath: source.filePath,
      virtualCopyId: generateId(),
      virtualCopyName: '副本 ${existingCount + 1}',
      rating: source.rating,
      picked: source.picked,
      colorLabel: source.colorLabel,
      keywords: List<String>.from(source.keywords),
      params: source.params.clone(),
    );
    final idx = items.indexOf(source);
    items.insert(idx + 1, vc);
    _persistItemSidecar(vc);
    selectPhoto(idx + 1);
  }

  void deleteVirtualCopy(PhotoItem item) {
    if (!item.isVirtualCopy) return;
    final idx = items.indexOf(item);
    if (idx < 0) return;
    items.removeAt(idx);
    final sibling = items.where((it) => it.filePath == item.filePath).firstOrNull;
    if (sibling != null) _persistItemSidecar(sibling);
    if (currentIndex >= items.length) currentIndex = items.length - 1;
    if (currentIndex >= 0) selectPhoto(currentIndex);
    notifyListeners();
  }

  void saveSnapshot(String name) {
    final item = currentPhoto;
    if (item == null || name.trim().isEmpty) return;
    item.snapshots.insert(0, EditSnapshot(name: name.trim(), params: params.clone()));
    _persistItemSidecar(item);
    notifyListeners();
  }

  void restoreSnapshot(EditSnapshot snap) {
    commitParams(snap.params);
  }

  void deleteSnapshot(String id) {
    final item = currentPhoto;
    if (item == null) return;
    item.snapshots.removeWhere((s) => s.id == id);
    _persistItemSidecar(item);
    notifyListeners();
  }

  void copyAdjustments() {
    copiedParams = params.clone();
    statusMessage = tr('已复制当前调整参数');
    notifyListeners();
  }

  void pasteAdjustments() {
    if (copiedParams == null || !hasPhoto) return;
    commitParams(copiedParams!);
    statusMessage = tr('已粘贴调整参数');
    notifyListeners();
  }

  int syncAdjustmentsToSelected() {
    if (!hasPhoto || selectedPhotoIds.isEmpty) return 0;
    int count = 0;
    for (final item in items) {
      if (selectedPhotoIds.contains(item.id) && item.id != currentPhoto?.id) {
        item.params = params.clone();
        _persistItemSidecar(item);
        _thumbImages.remove(item.id)?.dispose();
        count++;
      }
    }
    statusMessage = '已同步调整到 $count 张照片';
    notifyListeners();
    return count;
  }

  Future<void> promptExportPhotoXmp(PhotoItem item) async {
    if (isReadingCard) {
      statusMessage = tr('请先将照片复制到电脑');
      notifyListeners();
      return;
    }
    final edits = (identical(currentPhoto, item) ? params : item.params).clone();
    final stem = p.basenameWithoutExtension(item.filePath);
    final copy = item.isVirtualCopy ? '-${item.virtualCopyId}' : '';
    final destination = await bridge.saveFile(
      title: tr('导出 Adobe XMP 旁档'),
      defaultName: '$stem$copy.xmp',
      defaultExt: 'xmp',
      filters: const [{'label': 'Adobe XMP', 'spec': '*.xmp'}],
    );
    if (destination == null || _disposed) return;
    final ok = SidecarStore.exportXmp(item.filePath, item,
      destination: destination, currentEdits: edits);
    statusMessage = '${tr(ok ? 'XMP 已保存' : '无法保存 XMP')} · ${p.basename(destination)}';
    notifyListeners();
  }

  void _persistItemSidecar(PhotoItem item) {
    if (isReadingCard) return;
    final primaries = items.where((it) => it.filePath == item.filePath && !it.isVirtualCopy);
    final primary = primaries.isNotEmpty ? primaries.first : item;
    final vcs = items
        .where((it) => it.filePath == item.filePath && it.isVirtualCopy)
        .map((it) => VirtualCopy(
              id: it.virtualCopyId,
              name: it.virtualCopyName ?? '副本',
              rating: it.rating,
              picked: it.picked,
              rejected: it.rejected,
              colorLabel: it.colorLabel,
              keywords: List<String>.from(it.keywords),
              params: it.params.clone(),
              snapshots: List<EditSnapshot>.from(it.snapshots),
            ))
        .toList();
    final sidecar = Sidecar(
      rating: primary.rating,
      picked: primary.picked,
      rejected: primary.rejected,
      colorLabel: primary.colorLabel,
      keywords: List<String>.from(primary.keywords),
      params: primary.params.clone(),
      snapshots: List<EditSnapshot>.from(primary.snapshots),
      virtualCopies: vcs,
    );
    SidecarStore.save(item.filePath, sidecar);
    if (autoSyncXmp && !item.isVirtualCopy) {
      SidecarStore.exportXmp(item.filePath, primary);
    }
  }

  // MARK: - Tools: Auto Tone, Auto Straighten, Samplers, Masks, Crop

  void runAutoTone({String forcedScene = ''}) {
    if (!hasPhoto) return;
    final res = engine.autoTone(_currentImageHandle, forcedScene: forcedScene);
    if (res == null) return;
    final next = params.clone();
    double readNum(String k, double fallback) =>
        res[k] is num ? (res[k] as num).toDouble() : fallback;
    next.exposure = readNum('exposure', next.exposure).clamp(-5.0, 5.0);
    next.contrast = readNum('contrast', next.contrast).clamp(-100.0, 100.0);
    next.highlights = readNum('highlights', next.highlights).clamp(-100.0, 100.0);
    next.shadows = readNum('shadows', next.shadows).clamp(-100.0, 100.0);
    next.whites = readNum('whites', next.whites).clamp(-100.0, 100.0);
    next.blacks = readNum('blacks', next.blacks).clamp(-100.0, 100.0);
    next.dehaze = readNum('dehaze', next.dehaze).clamp(-100.0, 100.0);
    next.vibrance = readNum('vibrance', next.vibrance).clamp(-100.0, 100.0);
    next.temperature = readNum('temperature', next.temperature).clamp(-100.0, 100.0);
    next.tint = readNum('tint', next.tint).clamp(-100.0, 100.0);
    commitParams(next);
    statusMessage = tr('已完成自动影调分析');
    notifyListeners();
  }

  void runAutoStraighten() {
    if (!hasPhoto) return;
    final res = engine.autoStraighten(_currentImageHandle);
    if (res != null && res['valid'] == true && res['angle'] is num) {
      final angle = (res['angle'] as num).toDouble().clamp(-45.0, 45.0);
      updateParams((p) => p.straighten = angle, commit: true);
      statusMessage = '自动水平：${angle.toStringAsFixed(2)}°';
      notifyListeners();
    } else {
      statusMessage = tr('未检测到明显水平/垂直参照线');
      notifyListeners();
    }
  }

  List<double>? sampleCurrentColor(double normX, double normY,
      {bool beforeAdjustments = false}) {
    if (!hasPhoto) return null;
    return engine.sampleColor(
      _currentImageHandle,
      params.toJsonString(),
      normX,
      normY,
      beforeAdjustments: beforeAdjustments,
    );
  }

  void handleCanvasColorPick(double normX, double normY) {
    if (!hasPhoto) return;
    if (whiteBalancePicker) {
      final rgb = engine.sampleColor(
          _currentImageHandle, params.toJsonString(), normX, normY,
          beforeAdjustments: true);
      if (rgb != null && rgb[0] > 1e-4 && rgb[1] > 1e-4 && rgb[2] > 1e-4) {
        final avg = (rgb[0] + rgb[1] + rgb[2]) / 3.0;
        final gains = [
          (avg / rgb[0]).clamp(0.25, 4.0),
          (avg / rgb[1]).clamp(0.25, 4.0),
          (avg / rgb[2]).clamp(0.25, 4.0),
        ];
        whiteBalancePicker = false;
        updateParams((p) {
          p.whiteBalanceGains = gains;
          p.temperature = 0;
          p.tint = 0;
        }, commit: true);
      }
      return;
    }
    if (pointColorPicker) {
      final rgb = engine.sampleColor(
          _currentImageHandle, params.toJsonString(), normX, normY);
      if (rgb != null) {
        pointColorPicker = false;
        updateParams((p) {
          p.pointColors.add(PointColorSwatch(
            name: '取样点 ${p.pointColors.length + 1}',
            sampleRGB: rgb,
          ));
        }, commit: true);
      }
      return;
    }
    if (bokehFocusPicker) {
      final depth = engine.sampleDepth(
          _currentImageHandle, params.toJsonString(), normX, normY);
      if (depth != null) {
        bokehFocusPicker = false;
        updateParams((p) => p.bokehFocusDepth = depth.clamp(0.0, 1.0), commit: true);
      }
    }
  }

  void addMask(MaskKind kind) {
    final mask = PhotoMask(
      name: kind.label,
      kind: kind,
      x0: 0.5,
      y0: 0.22,
      x1: 0.5,
      y1: 0.62,
      radius: 0.28,
      radiusX: 0.30,
      radiusY: 0.24,
      feather: 0.55,
      gradientVersion: 1,
    );
    params.masks.add(mask);
    selectedMaskId = mask.id;
    activeCategory = InspectorCategory.masks;
    showMaskOverlay = true;
    maskTool = (kind == MaskKind.brush || kind == MaskKind.depth)
        ? MaskTool.paint
        : MaskTool.position;
    commitParams(params);
  }

  void addBooleanSubMask(PhotoMask parent, MaskBoolOp op, MaskKind kind) {
    parent.components.add(MaskComponent(op: op, kind: kind));
    commitParams(params);
  }

  void removeMask(String id) {
    params.masks.removeWhere((m) => m.id == id);
    if (selectedMaskId == id) {
      selectedMaskId = params.masks.isNotEmpty ? params.masks.first.id : null;
    }
    commitParams(params);
  }

  // MARK: - CLUT / Lens / DCP / ICC / Presets Import

  Future<void> importClutFile() async {
    final files = await bridge.pickFiles(
      title: tr('导入 .cube / HALD 胶片 LUT'),
      multiple: false,
      filters: const [
        {'label': 'LUT 文件 (.cube, .png)', 'spec': '*.cube;*.png'},
      ],
    );
    if (files.isEmpty) return;
    final (name, err) = engine.importClut(files.first);
    if (name != null && name.isNotEmpty) {
      clutNames = engine.listCluts();
      clutTree = ClutFolderNode.buildTree(clutNames);
      updateParams((p) {
        p.clutName = name;
        p.clutStrength = 1.0;
      }, commit: true);
      statusMessage = '已导入胶片 LUT：$name';
    } else if (err != null) {
      statusMessage = '导入 LUT 失败：$err';
    }
    notifyListeners();
  }

  Future<void> importLensXmlFile() async {
    final files = await bridge.pickFiles(
      title: tr('导入 Lensfun XML 镜头档案'),
      multiple: false,
      filters: const [
        {'label': 'Lensfun XML', 'spec': '*.xml'},
      ],
    );
    if (files.isEmpty) return;
    final (count, err) = engine.importLensXml(files.first);
    if (err == null) {
      lensProfiles = engine.listLensProfiles();
      statusMessage = '已导入 $count 个镜头档案';
    } else {
      statusMessage = '导入镜头档案失败：$err';
    }
    notifyListeners();
  }

  Future<void> importDcpFile() async {
    final files = await bridge.pickFiles(
      title: tr('导入 Adobe DCP 相机配置文件'),
      multiple: false,
      filters: const [
        {'label': 'Adobe DCP', 'spec': '*.dcp'},
      ],
    );
    if (files.isEmpty) return;
    final (id, err) = engine.importDcp(files.first);
    if (id != null && id.isNotEmpty) {
      dcpProfiles = engine.listDcpProfiles();
      updateParams((p) => p.cameraProfileName = id, commit: true);
      statusMessage = '已导入相机配置：$id';
    } else if (err != null) {
      statusMessage = '导入 DCP 失败：$err';
    }
    notifyListeners();
  }

  Future<void> importIccFile() async {
    final files = await bridge.pickFiles(
      title: tr('导入 ICC 色彩配置文件'),
      multiple: false,
      filters: const [
        {'label': 'ICC Profile', 'spec': '*.icc;*.icm'},
      ],
    );
    if (files.isEmpty) return;
    final (id, err) = engine.importIcc(files.first);
    if (id != null && id.isNotEmpty) {
      iccProfiles = engine.listIccProfiles();
      softProof.profileId = id;
      softProof.enabled = true;
      requestRender(interactive: false);
      statusMessage = '已导入 ICC 配置：$id';
    } else if (err != null) {
      statusMessage = '导入 ICC 失败：$err';
    }
    notifyListeners();
  }

  Future<int> importLrXmpPresets() async {
    final files = await bridge.pickFiles(
      title: tr('导入 Lightroom .xmp 预设'),
      multiple: true,
      filters: const [
        {'label': 'Lightroom XMP', 'spec': '*.xmp'},
      ],
    );
    int added = 0;
    for (final f in files) {
      final preset = SidecarStore.parseXmpPreset(f);
      if (preset != null) {
        presets.add(preset);
        added++;
      }
    }
    if (added > 0) {
      PresetStore.save(presets);
      notifyListeners();
    }
    return added;
  }

  void saveNewPreset(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty || !hasPhoto) return;
    presets.add(Preset(name: trimmed, params: params.clone()));
    PresetStore.save(presets);
    notifyListeners();
  }

  // MARK: - Export & Batch & Merge & Smart Culling

  Future<String?> exportCurrentPhoto({String? destDirectory}) async {
    final item = currentPhoto;
    if (item == null || _currentImageHandle == 0) return '当前没有可导出的照片';
    final baseName = p.basenameWithoutExtension(item.filePath);
    final ext = exportSettings.format.ext;
    String? targetPath;
    if (destDirectory != null && destDirectory.isNotEmpty) {
      targetPath = p.join(destDirectory, '$baseName${exportSettings.suffix}.$ext');
    } else {
      targetPath = await bridge.saveFile(
        title: tr('导出当前照片'),
        defaultName: '$baseName.$ext',
        defaultExt: ext,
        filters: [
          {'label': '${exportSettings.format.label} 图像 (*.$ext)', 'spec': '*.$ext'},
        ],
      );
    }
    if (targetPath == null || targetPath.isEmpty) return null;
    if (cameraCard case final card? when CameraCardService.isOnCard(card.source, targetPath)) {
      return tr('请选择存储卡以外的目标文件夹');
    }
    lastExportDir = p.dirname(targetPath);
    busyJob = true;
    busyLabel = tr('正在导出照片…');
    notifyListeners();
    try {
      final err = engine.exportImage(
        _currentImageHandle,
        params.toJsonString(),
        jsonEncode(exportSettings.toEngineJson()),
        item.filePath,
        targetPath,
      );
      if (err == null) {
        statusMessage = '已导出：${p.basename(targetPath)}';
      } else {
        statusMessage = '导出失败：$err';
      }
      return err;
    } finally {
      busyJob = false;
      busyLabel = '';
      notifyListeners();
    }
  }

  Future<int> batchExportSelected(String destDir) async {
    if (cameraCard case final card? when CameraCardService.isOnCard(card.source, destDir)) {
      statusMessage = tr('请选择存储卡以外的目标文件夹');
      notifyListeners();
      return 0;
    }
    final targets = selectedPhotoIds.isNotEmpty
        ? items.where((it) => selectedPhotoIds.contains(it.id)).toList()
        : visibleIndices.map((i) => items[i]).toList();
    if (targets.isEmpty) return 0;
    busyJob = true;
    int exported = 0;
    try {
      for (int i = 0; i < targets.length; i++) {
        final it = targets[i];
        busyLabel = '批量导出 ${i + 1} / ${targets.length}：${it.fileName}';
        notifyListeners();
        final (opened, _) = engine.openImage(it.filePath);
        if (opened == null) continue;
        try {
          final dest = p.join(
            destDir,
            '${p.basenameWithoutExtension(it.filePath)}${exportSettings.suffix}.${exportSettings.format.ext}',
          );
          if (cameraCard case final card? when CameraCardService.isOnCard(card.source, dest)) {
            continue;
          }
          final err = engine.exportImage(
            opened.handleAddress,
            it.params.toJsonString(),
            jsonEncode(exportSettings.toEngineJson()),
            it.filePath,
            dest,
          );
          if (err == null) exported++;
        } finally {
          engine.releaseImage(opened.handleAddress);
        }
      }
      statusMessage = '批量导出完成：$exported / ${targets.length} 张';
      return exported;
    } finally {
      busyJob = false;
      busyLabel = '';
      notifyListeners();
    }
  }

  Future<void> runSmartCulling() async {
    if (items.isEmpty || !engine.isReady) return;
    busyJob = true;
    int blurryCount = 0;
    try {
      for (int i = 0; i < items.length; i++) {
        final it = items[i];
        busyLabel = '智能挑片分析 ${i + 1} / ${items.length}…';
        notifyListeners();
        await Future<void>.delayed(Duration.zero);
        final res = engine.cullAnalyzeFile(it.filePath);
        if (res != null) {
          it.cullSharpness = (res['sharpness'] as num?)?.toDouble();
          it.cullBlurry = res['isBlurry'] == true;
          it.cullEyesClosed = res['eyesClosed'] == true;
          if (it.cullBlurry == true) blurryCount++;
        }
      }
      statusMessage = '智能挑片完成：共 ${items.length} 张，检测到 $blurryCount 张疑似跑焦/模糊';
    } finally {
      busyJob = false;
      busyLabel = '';
      notifyListeners();
    }
  }

  Future<String?> runColorMatchWithReference(String refPath, {double strength = 0.85}) async {
    if (!hasPhoto) return '请先打开照片';
    final (refOpened, openErr) = engine.openImage(refPath);
    if (refOpened == null) return openErr ?? '无法打开参考图';
    try {
      final (res, err) = engine.colorMatch(
        _currentImageHandle,
        params.toJsonString(),
        refOpened.handleAddress,
        EditParams().toJsonString(),
        jsonEncode({'strength': strength}),
      );
      if (res == null) return err ?? '参考图对色失败';
      if (res['params'] is Map) {
        commitParams(EditParams.fromJson(res['params']));
      } else {
        commitParams(EditParams.fromJson(res));
      }
      statusMessage = '已完成参考图智能对色';
      return null;
    } finally {
      engine.releaseImage(refOpened.handleAddress);
    }
  }
}
