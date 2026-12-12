import SwiftUI
import AppKit
import Combine
import CryptoKit
import CoreImage
import CoreML
import UniformTypeIdentifiers
import ImageIO
import Vision
import Darwin

struct PhotoItem: Identifiable, Equatable {
    let id: UUID
    let url: URL
    var rating: Int = 0
    var picked: Bool = false
    var colorLabel: ColorLabel = .none
    var rejected: Bool = false
    var virtualCopyID: UUID? = nil
    var virtualCopyName: String? = nil
    var keywords: [String] = []
    var cameraModel: String = ""
    var cameraSerial: String = ""
    var lensModel: String = ""
    var pixelSize: CGSize? = nil
    var captureDate: Date? = nil
    var captureDay: String = ""
    var fileSize: Int64 = 0
    var fileFormat: String = ""
    var focalLength: Double? = nil
    var aperture: Double? = nil
    var iso: Int? = nil
    var thumb: CGImage?
    var cameraProtected: Bool = false
    // A copied sidecar can legitimately repeat the same copy UUID at another path.
    // Keep the persistent copy ID for file operations and scope the UI ID to its source.
    func virtualItem(_ copy: VirtualCopy) -> PhotoItem {
        let key = url.standardizedFileURL.path + "\u{0}" + copy.id.uuidString
        let digest = SHA256.hash(data: Data(key.utf8))
        let bytes = digest.withUnsafeBytes { $0.loadUnaligned(as: uuid_t.self) }
        return PhotoItem(
            id: UUID(uuid: bytes), url: url, rating: copy.rating, picked: copy.picked,
            colorLabel: copy.colorLabel, rejected: copy.rejected, virtualCopyID: copy.id,
            virtualCopyName: copy.name, keywords: keywords, cameraModel: cameraModel, cameraSerial: cameraSerial, lensModel: lensModel,
            pixelSize: pixelSize, captureDate: captureDate, captureDay: captureDay, fileSize: fileSize,
            fileFormat: fileFormat, focalLength: focalLength, aperture: aperture, iso: iso,
            thumb: thumb, cameraProtected: cameraProtected
        )
    }

    var isVirtualCopy: Bool { virtualCopyID != nil }
    var orientation: PhotoOrientation? { PhotoOrientation.from(size: pixelSize) }
    var captureDayString: String? { captureDay.isEmpty ? nil : captureDay }
    var displayName: String {
        if let virtualCopyName, !virtualCopyName.isEmpty {
            return "\(url.deletingPathExtension().lastPathComponent) [\(virtualCopyName)]"
        }
        return url.deletingPathExtension().lastPathComponent
    }
    init(id: UUID = UUID(), url: URL, rating: Int = 0, picked: Bool = false,
         colorLabel: ColorLabel = .none, rejected: Bool = false,
         virtualCopyID: UUID? = nil, virtualCopyName: String? = nil,
         keywords: [String] = [], cameraModel: String = "", cameraSerial: String = "", lensModel: String = "",
         pixelSize: CGSize? = nil, captureDate: Date? = nil, captureDay: String = "",
         fileSize: Int64 = 0, fileFormat: String = "", focalLength: Double? = nil,
         aperture: Double? = nil, iso: Int? = nil, thumb: CGImage? = nil, cameraProtected: Bool = false) {
        self.id = id; self.url = url; self.rating = rating; self.picked = picked
        self.colorLabel = colorLabel; self.rejected = rejected
        self.virtualCopyID = virtualCopyID; self.virtualCopyName = virtualCopyName
        self.keywords = keywords; self.cameraModel = cameraModel; self.cameraSerial = cameraSerial; self.lensModel = lensModel
        self.pixelSize = pixelSize; self.captureDate = captureDate; self.captureDay = captureDay
        self.fileSize = fileSize; self.fileFormat = fileFormat
        self.focalLength = focalLength; self.aperture = aperture; self.iso = iso
        self.thumb = thumb; self.cameraProtected = cameraProtected
    }
}

enum CanvasDisplayMode: String, CaseIterable {
    case single, grid, compare, reference
    var label: String {
        switch self {
        case .single: return "单张"
        case .grid: return "网格"
        case .compare: return "双图对比"
        case .reference: return "参考视图"
        }
    }
}

enum CompareSubMode: String, CaseIterable {
    case sideBySide, survey, beforeAfter
    var label: String {
        switch self {
        case .sideBySide: return "双图选片"
        case .survey: return "多图同屏"
        case .beforeAfter: return "修改前后"
        }
    }
}

private final class MemoryPressureToken: @unchecked Sendable {
    private let source: DispatchSourceMemoryPressure

    init(handler: @escaping @MainActor () -> Void) {
        let src = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        src.setEventHandler {
            MainActor.assumeIsolated {
                handler()
            }
        }
        src.resume()
        self.source = src
    }

    deinit {
        source.cancel()
    }
}

@MainActor
final class AppState: ObservableObject {
    // 浏览器
    @Published var folder: URL?
    @Published var items: [PhotoItem] = [] {
        didSet {
            if !isUpdatingThumbnailsOnly {
                cachedFacetSummary = nil
                visibleCache = nil
            }
        }
    }
    @Published var currentIndex: Int = 0
    @Published var filterRating: Int = 0 { didSet { visibleCache = nil } }
    @Published var filterExactRatings: Set<Int> = [] { didSet { visibleCache = nil } }
    @Published var filterPicked = false { didSet { visibleCache = nil } }
    @Published var filterColorLabel: ColorLabel? = nil { didSet { visibleCache = nil } }
    @Published var hideRejected = false { didSet { visibleCache = nil } }
    @Published var filterCamera: String? = nil { didSet { visibleCache = nil } }
    @Published var filterCameras: Set<String> = [] { didSet { visibleCache = nil } }
    @Published var filterCameraSerials: Set<String> = [] { didSet { visibleCache = nil } }
    @Published var filterLens: String? = nil { didSet { visibleCache = nil } }
    @Published var filterLenses: Set<String> = [] { didSet { visibleCache = nil } }
    @Published var filterOrientation: PhotoOrientation? = nil { didSet { visibleCache = nil } }
    @Published var filterFocalRanges: Set<PhotoFocalRange> = [] { didSet { visibleCache = nil } }
    @Published var filterFocalLengths: Set<Int> = [] { didSet { visibleCache = nil } }
    @Published var filterFormat: String? = nil { didSet { visibleCache = nil } }
    @Published var filterFormats: Set<String> = [] { didSet { visibleCache = nil } }
    @Published var filterDateDay: String? = nil { didSet { visibleCache = nil } }
    @Published var filterFlag: PhotoFlagFilter = .all { didSet { visibleCache = nil } }
    @Published var filterKeyword: String? = nil { didSet { visibleCache = nil } }
    @Published var filterProtectedOnly = false { didSet { visibleCache = nil } }
    @Published var fastCullPreview: (photoID: UUID, image: CGImage)? = nil
    @Published var browseFastCullEnabled: Bool = {
        #if !PHOS_TESTING && !PHOS_APP_TESTING && !PHOS_QA
        return UserDefaults.standard.object(forKey: "phos.browse.fastCullEnabled") as? Bool ?? true
        #else
        return true
        #endif
    }() {
        didSet {
            #if !PHOS_TESTING && !PHOS_APP_TESTING && !PHOS_QA
            UserDefaults.standard.set(browseFastCullEnabled, forKey: "phos.browse.fastCullEnabled")
            #endif
        }
    }
    var draggedPhotoIDs: [UUID] = []
    @Published var sortKey: PhotoSortKey = .fileName { didSet { visibleCache = nil } }
    @Published var sortAscending: Bool = true { didSet { visibleCache = nil } }
    @Published var stackBursts: Bool = false
    @Published var expandedBurstGroups: Set<Int> = []
    @Published var favoriteFolders: [URL] = BridgeFolderStore.loadFavorites()
    @Published var recentFolders: [URL] = BridgeFolderStore.loadRecents()
    @Published var includeSubfolders = false {
        didSet {
            if oldValue != includeSubfolders, let folder {
                openFolder(folder)
            }
        }
    }
    @Published var searchText = "" { didSet { visibleCache = nil } }
    @Published var folderLoading = false
    @Published var folderFailure: String?
    @Published var thumbnailFailures: Set<UUID> = []
    let workMetrics = WorkspaceWorkMetrics()
    var finishPendingPhotoEdit: (() -> Void)?
    @Published var pendingPhotoEditID: UUID?
    @Published var parameterInputGeneration: UInt = 0
    lazy var parameterEdits = ParameterEditCoordinator(state:self)
    lazy var parameterNudge = ParameterNudgeController(state: self)
    lazy var shortcutStore = ShortcutKeymapStore()
    let inspectorUI = WorkspaceInspectorState()
    private var savedSidecarFingerprint: Data?
    private var loadedPhotoID: UUID?
    @Published var currentKeywords: [String] = []
    private var currentVirtualCopies: [VirtualCopy] = []
    private var lastDecodedRawLensCorrection: Bool?
    private var lastDecodedRawMode: RawDecoderMode = .auto
    private var lastDecodedLibRawHL: Int = 5
    private var lastDecodedUseCameraSpace: Bool = false
    private var lastDecodedSceneLinear: Bool = false
    private var lastDecodedNeutralTone: Bool = false
    var availableCameras: [String] {
        Array(Set(items.map(\.cameraModel).filter { !$0.isEmpty })).sorted()
    }
    var availableLenses: [String] {
        Array(Set(items.map(\.lensModel).filter { !$0.isEmpty })).sorted()
    }
    // Reuse only across updates unrelated to membership or order (including thumbnail arrivals).
    private struct VisibleCache {
        let indices: [Int]
        let positions: [Int]
    }
    private var visibleCache: VisibleCache?
    var visiblePhotoIndices: [Int] {
        if let visibleCache { return visibleCache.indices }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let search = SemanticSearchEngine.Query(query)
        var filtered = items.indices.filter {
            let it = items[$0]
            let cm = cullMetrics[it.id]
            let cullOK: Bool
            switch cullingFilter {
            case .all:
                cullOK = true
            case .bestShots:
                cullOK = cm != nil && !cm!.eyesClosed && !cm!.isBlurry && (cm!.overallScore >= 60 || cm!.isBurstBest)
            case .eyesClosed:
                cullOK = cm?.eyesClosed == true
            case .blurry:
                cullOK = cm?.isBlurry == true
            case .bursts:
                cullOK = cm?.isBurstBest == true
            }
            let flagOK: Bool
            switch filterFlag {
            case .all: flagOK = true
            case .picked: flagOK = it.picked
            case .rejected: flagOK = it.rejected
            case .unflagged: flagOK = !it.picked && !it.rejected
            }
            let ratingOK = filterExactRatings.isEmpty
                ? (filterRating == 0 || it.rating >= filterRating)
                : filterExactRatings.contains(it.rating)
            let cameraOK = filterCameras.isEmpty
                ? (filterCamera == nil || it.cameraModel == filterCamera)
                : filterCameras.contains(it.cameraModel)
            let cameraSerialOK = filterCameraSerials.isEmpty || filterCameraSerials.contains(it.cameraSerial)
            let lensOK = filterLenses.isEmpty
                ? (filterLens == nil || it.lensModel == filterLens)
                : filterLenses.contains(it.lensModel)
            let formatOK = filterFormats.isEmpty
                ? (filterFormat == nil || it.fileFormat == filterFormat)
                : filterFormats.contains(it.fileFormat)
            let focalRangeOK = filterFocalRanges.isEmpty
                || (PhotoFocalRange.from(focalLength: it.focalLength).map { filterFocalRanges.contains($0) } ?? false)
            let focalLengthOK = filterFocalLengths.isEmpty
                || (it.focalLength.map { filterFocalLengths.contains(Int($0.rounded())) } ?? false)
            return cullOK &&
                   flagOK &&
                   ratingOK &&
                   (!filterPicked || it.picked) &&
                   (filterColorLabel == nil || it.colorLabel == filterColorLabel) &&
                   (!hideRejected || !it.rejected) &&
                   cameraOK &&
                   cameraSerialOK &&
                   lensOK &&
                   (filterOrientation == nil || it.orientation == filterOrientation) &&
                   focalRangeOK &&
                   focalLengthOK &&
                   formatOK &&
                   (filterDateDay == nil || it.captureDay == filterDateDay) &&
                   (filterKeyword == nil || it.keywords.contains(filterKeyword!)) &&
                   (!filterProtectedOnly || it.cameraProtected) &&
                   (query.isEmpty ||
                    (it.virtualCopyName?.localizedStandardContains(query) ?? false) ||
                    it.cameraSerial.localizedStandardContains(query) ||
                    search.matches(metrics: cm, fileName: it.url.lastPathComponent,
                                                 keywords: it.keywords, camera: it.cameraModel,
                                                 lens: it.lensModel))
        }
        if similarPhotoTargetID != nil, !similarPhotoOrder.isEmpty {
            let rank = Dictionary(uniqueKeysWithValues: similarPhotoOrder.enumerated().map { ($1, $0) })
            filtered.sort { (rank[items[$0].id] ?? Int.max) < (rank[items[$1].id] ?? Int.max) }
        } else if sortKey != .fileName || !sortAscending {
            filtered.sort { aIdx, bIdx in
                let a = items[aIdx], b = items[bIdx]
                let cmp: ComparisonResult
                switch sortKey {
                case .fileName:
                    cmp = a.url.path.localizedStandardCompare(b.url.path)
                case .captureDate:
                    let da = a.captureDate ?? .distantPast
                    let db = b.captureDate ?? .distantPast
                    cmp = da == db ? a.url.path.localizedStandardCompare(b.url.path) : (da < db ? .orderedAscending : .orderedDescending)
                case .rating:
                    cmp = a.rating == b.rating ? a.url.path.localizedStandardCompare(b.url.path) : (a.rating < b.rating ? .orderedAscending : .orderedDescending)
                case .cullScore:
                    let sa = cullMetrics[a.id]?.overallScore ?? -1
                    let sb = cullMetrics[b.id]?.overallScore ?? -1
                    cmp = sa == sb ? a.url.path.localizedStandardCompare(b.url.path) : (sa < sb ? .orderedAscending : .orderedDescending)
                case .fileSize:
                    cmp = a.fileSize == b.fileSize ? a.url.path.localizedStandardCompare(b.url.path) : (a.fileSize < b.fileSize ? .orderedAscending : .orderedDescending)
                case .colorLabel:
                    let ca = ColorLabel.allCases.firstIndex(of: a.colorLabel) ?? 0
                    let cb = ColorLabel.allCases.firstIndex(of: b.colorLabel) ?? 0
                    cmp = ca == cb ? a.url.path.localizedStandardCompare(b.url.path) : (ca < cb ? .orderedAscending : .orderedDescending)
                }
                return sortAscending ? (cmp == .orderedAscending) : (cmp == .orderedDescending)
            }
        }
        var positions = Array(repeating: -1, count: items.count)
        for (position, index) in filtered.enumerated() { positions[index] = position }
        visibleCache = VisibleCache(indices: filtered, positions: positions)
        return filtered
    }
    var hasActivePhotoFilter: Bool {
        filterRating > 0
            || !filterExactRatings.isEmpty
            || filterPicked
            || filterFlag != .all
            || filterColorLabel != nil
            || hideRejected
            || filterCamera != nil
            || !filterCameras.isEmpty
            || !filterCameraSerials.isEmpty
            || filterLens != nil
            || !filterLenses.isEmpty
            || filterOrientation != nil
            || !filterFocalRanges.isEmpty
            || !filterFocalLengths.isEmpty
            || filterFormat != nil
            || !filterFormats.isEmpty
            || filterDateDay != nil
            || filterKeyword != nil
            || filterProtectedOnly
            || cullingFilter != .all
            || similarPhotoTargetID != nil
            || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    var defaultBatchExportScope: BatchExportScope {
        if items.contains(where: { selectedPhotos.contains($0.id) }) { return .selected }
        if hasActivePhotoFilter { return .filtered }
        return .all
    }
    func exportItems(for scope: BatchExportScope) -> [PhotoItem] {
        switch scope {
        case .selected:
            return items.filter { selectedPhotos.contains($0.id) }
        case .filtered:
            return visiblePhotoIndices.map { items[$0] }
        case .picked:
            return items.filter(\.picked)
        case .all:
            return items
        }
    }
    private var visibleOffset: Int? {
        _ = visiblePhotoIndices
        guard let positions = visibleCache?.positions, positions.indices.contains(currentIndex),
              positions[currentIndex] >= 0 else { return nil }
        return positions[currentIndex]
    }
    var previousVisiblePhotoIndex: Int? {
        let indices = visiblePhotoIndices
        guard let offset = visibleOffset else {
            if sortKey == .fileName && sortAscending && similarPhotoTargetID == nil {
                return indices.last { $0 < currentIndex }
            }
            return indices.last
        }
        return offset > 0 ? indices[offset - 1] : nil
    }
    var nextVisiblePhotoIndex: Int? {
        let indices = visiblePhotoIndices
        guard let offset = visibleOffset else {
            if sortKey == .fileName && sortAscending && similarPhotoTargetID == nil {
                return indices.first { $0 > currentIndex }
            }
            return indices.first
        }
        return offset + 1 < indices.count ? indices[offset + 1] : nil
    }
    var visiblePhotoPosition: Int? { visibleOffset.map { $0 + 1 } }
    @Published var selectedPhotos: Set<UUID> = []
    @Published var showSync = false
    @Published var showSnapshots = false
    @Published var syncRunning = false
    @Published var copiedParams: EditParams?
    @Published var copiedName = ""
    @Published var syncGroups = EditGroup.defaults
    @Published var snapshots: [EditSnapshot] = []
    @Published var workflowError: String?
    @Published var whiteBalancePicker = false {
        didSet {
            if whiteBalancePicker {
                pointColorPicker = false; bokehFocusPicker = false; retouchActive = false
                guidedUprightActive = false; straightenLineToolActive = false
                showBefore = false; splitComparison = false; cancelMaskDrawing()
            }
        }
    }
    @Published var whiteBalanceRunning = false
    @Published var pointColorPicker = false {
        didSet {
            if pointColorPicker {
                whiteBalancePicker = false; retouchActive = false; bokehFocusPicker = false
                guidedUprightActive = false; straightenLineToolActive = false
                showBefore = false; splitComparison = false; cancelMaskDrawing()
            } else {
                localPointColorMaskID = nil
            }
        }
    }
    @Published var localPointColorMaskID: UUID? = nil
    @Published var edrEnabled = true
    @Published var showClippingWarning = false
    @Published var softProof = SoftProofConfig() {
        didSet { if oldValue != softProof { previewQueue.invalidate(); render() } }
    }
    @Published var guidedUprightActive = false {
        didSet {
            if guidedUprightActive {
                whiteBalancePicker = false; pointColorPicker = false; bokehFocusPicker = false
                retouchActive = false; straightenLineToolActive = false
                showBefore = false; splitComparison = false; cancelMaskDrawing()
                selectedMask = nil
            }
        }
    }
    @Published var canvasDisplayMode: CanvasDisplayMode = .single
    @Published var compareSubMode: CompareSubMode = .sideBySide
    @Published var comparePrimaryID: UUID? = nil
    @Published var multiViewFrames: [UUID: PreviewFrame] = [:]
    private var multiViewLoadingIDs: Set<UUID> = []
    private var multiViewOrder: [UUID] = []
    @Published var referencePhotoURL: URL? = nil
    @Published private(set) var referenceCopyID: UUID?
    var referenceDisplayName: String? {
        guard let url = referencePhotoURL else { return nil }
        if let id = referenceCopyID, let item = items.first(where: { $0.url == url && $0.virtualCopyID == id }) {
            return item.displayName
        }
        return url.lastPathComponent
    }
    @Published var referenceFrame: PreviewFrame? = nil
    @Published private(set) var referenceLoadFailed = false
    private var referenceRequestID = UUID()
    @Published var retouchActive = false {
        didSet {
            if retouchActive {
                whiteBalancePicker = false; pointColorPicker = false; bokehFocusPicker = false
                guidedUprightActive = false; straightenLineToolActive = false
                showBefore = false; splitComparison = false; cancelMaskDrawing()
                selectedMask = nil
            }
        }
    }
    @Published var showRetouchOverlay = true
    @Published var retouchMode: RetouchMode = .heal
    @Published var retouchRadius: Double = 0.035
    @Published var retouchFeather: Double = 0.45
    @Published var retouchOpacity: Double = 1.0
    @Published var selectedRetouchSpotID: UUID? = nil
    @Published var showNativeAI = false
    @Published var nativeAITab: NativeAITab = .edit
    @Published var showWelcomeGuide = false
    @Published var showUserManual = false
    @Published var showShortcuts = false
    @Published var shortcutGuideTab = 0
    @Published var showCameraSupport = false
    @Published var activeParameterID: String = "exposure"
    @Published var activeParameterHighlighted = false
    @Published var hoveredParameterID: String? = nil
    @Published var parameterHUD: ParameterHUDState? = nil
    @Published var parameterScrollTargetID: String? = nil
    @Published var parameterScrollRevision: UInt = 0
    @Published var tutorialActive = false
    @Published var tutorialStepLightDone = false
    @Published var tutorialStepMaskDone = false
    @Published var tutorialStepFilmDone = false
    @Published var tutorialStepCompareDone = false
    @Published var showDepthOverlay = false {
        didSet { if oldValue != showDepthOverlay { previewQueue.invalidate(); render() } }
    }
    @Published var bokehFocusPicker = false {
        didSet {
            if bokehFocusPicker {
                whiteBalancePicker = false; pointColorPicker = false; retouchActive = false
                guidedUprightActive = false; straightenLineToolActive = false
                showBefore = false; splitComparison = false; cancelMaskDrawing()
            }
        }
    }
    @Published var cullMetrics: [UUID: PhotoCullMetrics] = [:] {
        didSet { cachedFacetSummary = nil; visibleCache = nil }
    }
    @Published var cullingRunning = false
    @Published var cullingProgress: Double = 0
    @Published var cullingFilter: CullingFilter = .all { didSet { visibleCache = nil } }
    @Published var similarPhotoTargetID: UUID? = nil { didSet { visibleCache = nil } }
    @Published var similarPhotoOrder: [UUID] = [] { didSet { visibleCache = nil } }
    private var cullFeatureCache: [UUID: VNFeaturePrintObservation] = [:]
    private var cullingTask: Task<Void, Never>? = nil
    @Published var autoSyncXMP: Bool = UserDefaults.standard.bool(forKey: "phos.autoSyncXMP") {
        didSet { UserDefaults.standard.set(autoSyncXMP, forKey: "phos.autoSyncXMP") }
    }
    // 自动影调：分析一次拿到 solution，强度滑杆按增量在此之上加减
    @Published var showPhotoAI = false
    @Published var autoRunning = false
    @Published var autoStrength: Double = 1
    @Published var autoSolution: AutoTone.Solution?
    /// 识别到的场景。留着给 UI 显示，用户不认同可以直接从菜单里换一个重跑。
    @Published var autoScene: SceneGuess?
    @Published var showMaskOverlay = false {
        didSet { if oldValue != showMaskOverlay { previewQueue.invalidate(); render() } }
    }
    @Published var maskTool: MaskTool = .position
    @Published var brushRadius: Double = 0.05
    @Published var brushFeather: Double = 0.5
    @Published var brushAutoMask: Bool = false
    @Published var eraseAutoMask: Bool = false
    @Published var selectedMaskComponentID: UUID? = nil
    var maskPreviewImage: CGImage? { previewFrame?.mask }
    // A gradient is a transient draft until mouse-up: no sidecar writes or undo steps while drawing.
    @Published var maskDrawingKind: MaskKind?
    @Published var maskDrawingTarget: UUID?
    @Published var maskDraft: Mask?
    private var sidecarReadFailed = false
    private var pendingXMPWrites = Set<URL>()
    var canExportCurrentXMP: Bool {
        guard let item = current else { return false }
        return !sidecarReadFailed && loadedPhotoID == item.id && cropSession == nil && !syncRunning
    }

    private func syncXMPIfEnabled(_ record: Sidecar, for url: URL) {
        guard autoSyncXMP else { return }
        do {
            try XMPSidecar.write(record, for: url)
            pendingXMPWrites.remove(url)
        } catch {
            pendingXMPWrites.insert(url)
            workflowError = L10n.tr("本地编辑已保存，XMP 同步失败。下次保存时将重试。") +
                "\n\(url.lastPathComponent)\n\(error.localizedDescription)"
        }
    }

    enum CropAspectPreset: String, CaseIterable, Identifiable {
        case original = "原图"
        case free = "自由"
        case square = "1:1"
        case fourThree = "4:3"
        case threeTwo = "3:2"
        case sixteenNine = "16:9"
        case fiveFour = "5:4"
        case custom = "自定"

        var id: String { rawValue }
        var ratio: Double? {
            switch self {
            case .free, .original, .custom: return nil
            case .square: return 1.0
            case .fourThree: return 4.0 / 3.0
            case .threeTwo: return 3.0 / 2.0
            case .sixteenNine: return 16.0 / 9.0
            case .fiveFour: return 5.0 / 4.0
            }
        }
        func resolvedRatio(imageSize: CGSize) -> Double? {
            if self == .original {
                return Double(max(1, imageSize.width)) / Double(max(1, imageSize.height))
            }
            return ratio
        }
    }

    weak var workspaceSession: WorkspaceSessionState?
    struct CropEditSession {
        let id = UUID()
        let photoID: UUID?
        let initial: EditParams
        let viewport: CanvasViewport?
        let pixel100: Bool
        let preset: CropAspectPreset
        let aspectLocked: Bool
        let lockedRatio: Double?
    }
    @Published private(set) var autoLevelRunning = false
    @Published var cropPreset: CropAspectPreset = .original
    @Published var cropAspectLocked = true
    @Published var cropLockedRatio: Double? = nil
    @Published var cropCustomWidth: Double = {
        let v = UserDefaults.standard.double(forKey: "phos.crop.customW")
        return v > 0.05 && v.isFinite ? v : 21
    }()
    @Published var cropCustomHeight: Double = {
        let v = UserDefaults.standard.double(forKey: "phos.crop.customH")
        return v > 0.05 && v.isFinite ? v : 9
    }()
    var cropCustomRatioLabel: String {
        "\(Self.formatAspectNumber(cropCustomWidth)):\(Self.formatAspectNumber(cropCustomHeight))"
    }
    static func formatAspectNumber(_ value: Double) -> String {
        guard value.isFinite else { return "1" }
        let rounded = (value * 100).rounded() / 100
        if abs(rounded - rounded.rounded()) < 0.005 {
            return String(Int(rounded.rounded()))
        }
        var text = String(format: "%.2f", rounded)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }
    static func parseCustomCropAspect(widthText: String, heightText: String) -> (width: Double, height: Double)? {
        let wClean = widthText.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        let hClean = heightText.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard let w = Double(wClean), let h = Double(hClean),
              w.isFinite, h.isFinite, w > 0.05, h.isFinite && h > 0.05 else { return nil }
        let ratio = w / h
        guard ratio >= 0.1 && ratio <= 10.0 else { return nil }
        return (w, h)
    }
    @Published var cropConstrainToImage = true
    @Published var straightenGridActive = false
    @Published var straightenLineToolActive = false {
        didSet {
            if straightenLineToolActive {
                whiteBalancePicker = false; pointColorPicker = false; bokehFocusPicker = false
                retouchActive = false; guidedUprightActive = false
                showBefore = false; splitComparison = false; cancelMaskDrawing()
                selectedMask = nil
                status = "在画布沿地平线或竖直边拖一条线，松手即自动校平；Esc 取消"
            }
        }
    }
    private(set) var cropSession: CropEditSession?
    @Published var splitComparison = false {
        didSet {
            if splitComparison {
                lensCompare = false; showBefore = false; cancelMaskDrawing()
                if tutorialActive && !tutorialStepCompareDone { tutorialStepCompareDone = true }
                render()
            }
        }
    }
    @Published private(set) var geometryBeforeFrame: PreviewFrame?
    @Published var lensGrid = false
    @Published var lensCompare = false {
        didSet { if oldValue != lensCompare { if lensCompare { showBefore = false; splitComparison = false }; render() } }
    }
    @Published var splitPosition: CGFloat = 0.5
    @Published var temporaryPan = false
    // 编辑
    @Published var params = EditParams()
    @Published var presetPreviewParams: EditParams? = nil
    @Published var source: CIImage?
    @Published private(set) var previewFrame: PreviewFrame?
    @Published private(set) var beforeFrame: PreviewFrame?
    var preview: CGImage? { previewFrame?.image }
    @Published var previewing: Bool = false
    @Published var showBefore: Bool = false {
        didSet {
            if showBefore {
                lensCompare = false; splitComparison = false; cancelMaskDrawing()
                if tutorialActive && !tutorialStepCompareDone { tutorialStepCompareDone = true }
                refreshBefore()
            }
        }
    }
    var beforeImage: CGImage? { beforeFrame?.image }
    var displayFrame: PreviewFrame? { showBefore ? beforeFrame : previewFrame }
    var hist: PreviewFrame.Histogram { displayFrame?.histogram ?? ([], [], [], []) }
    @Published var status: String = "准备就绪"
    @Published var selectedMask: UUID? {
        willSet { if newValue != selectedMask { parameterEdits.finishCurrent() } }
        didSet {
            if oldValue != selectedMask {
                if selectedMask != nil { resetCanvasTools() }
                selectedMaskComponentID = nil
                cancelMaskDrawing()
                maskTool = .position
                previewQueue.invalidate()
                render()
            }
        }
    }
    @Published var zoom: Double = 1
    @Published var canvasResetID = UUID()
    @Published var cropMode = false   // 裁剪模式：画布显示未裁剪图 + 裁剪框

    // 预览精度：默认走 2200px 代理图求快；打开后走全像素
    @Published var fullResPreview: Bool = false {
        didSet {
            if oldValue != fullResPreview {
                if !fullResPreview && !oneToOne { Engine.evictFullResSourceCache() }
                previewQueue.invalidate(); render()
                if showBefore { refreshBefore() }
            }
        }
    }
    @Published var oneToOne: Bool = false {
        didSet {
            if oldValue != oneToOne {
                if !fullResPreview && !oneToOne { Engine.evictFullResSourceCache() }
                previewQueue.invalidate(); render()
                if showBefore { refreshBefore() }
            }
        }
    }
    @Published var sourceSize: CGSize = .zero
    var lastPreviewScale: Double { Double(previewFrame?.proxyScale ?? 1) }

    // 导出
    @Published var exportSettings = ExportSettings()
    @Published var showExport = false
    @Published var showBatch = false
    @Published var showBatchRename = false
    @Published var showOrganizeFiles = false
    @Published var lastBatchRenameReceipt: BatchRenameReceipt? = nil
    @Published var detectedCameraCards: [CameraCardVolume] = []
    @Published var showCardImport = false
    @Published var activeCardImportSource: URL? = nil
    @Published var activeCardImportDay: String? = nil
    @Published var cardDateIndices: [String: CardDateIndex] = [:]
    @Published var cardDateIndexing: Set<String> = []
    @Published var activeCardDateDay: String? = nil
    private var volumeCancellables = Set<AnyCancellable>()
    private var cardRefreshTask: Task<Void, Never>?
    private var cardDateIndexTasks: [String: Task<Void, Never>] = [:]
    private var memoryPressureToken: MemoryPressureToken?

    init() {
        #if !PHOS_TESTING && !PHOS_APP_TESTING && !PHOS_QA
        memoryPressureToken = MemoryPressureToken { [weak self] in
            self?.handleMemoryPressure()
        }
        refreshCameraCardsAsync()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            center.publisher(for: name)
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.refreshCameraCardsAsync() }
                .store(in: &volumeCancellables)
        }
        #endif
    }
    @Published var exportRunning = false
    @Published var batchRunning = false
    @Published var batchProgress: Double = 0
    @Published var syncProgress: Double = 0
    @Published var jobFailures: [String] = []
    var jobCancellation: WorkspaceCancellation?
    var batchTask: Task<Void,Never>?

    // 多重曝光与全景合成
    @Published var showMerge = false
    @Published var mergeMode: MergeMode = .fusion
    @Published var mergeRunning = false
    @Published var mergeProgress: String = ""
    @Published var alignEnabled = true        // 合成前先做帧对齐
    @Published var alignMethod: AlignMethod = .translation
    @Published var panoramaProjection: PanoramaProjection = .cylindrical
    @Published var panoramaAutoCrop: Bool = true

    // 当前照片是否带人像深度辅助数据
    @Published var hasDisparity = false

    // 版本更新：启动时静默查一次，有新版才在工具栏显示提示图标，并支持应用内下载原地替换
    @Published var availableUpdate: UpdateInfo?
    @Published var showUpdateResult = false
    @Published var updatePhase: AppUpdatePhase = .idle
    @Published var updateNotice: String?
    private var updateCheckID = UUID()
    private var updateInstallID = UUID()
    private var updatePendingRestart = false
    private var didCheckForUpdates = false
    private var updateInstallTask: Task<Void, Never>?

    let history = History()
    let cluts = CLUTLibrary.shared

    private enum PendingThumbResult {
        case loaded(CGImage)
        case failed
    }
    private var cachedFacetSummary: PhotoFacetSummary?
    private(set) var facetSummaryBuildCount = 0
    private var isUpdatingThumbnailsOnly = false
    private var pendingThumbUpdates: [URL: PendingThumbResult] = [:]
    private var pendingThumbFlushTask: Task<Void, Never>?

    var facetSummary: PhotoFacetSummary {
        if let cachedFacetSummary { return cachedFacetSummary }
        let built = PhotoFacetSummary.build(items: items, metrics: cullMetrics)
        cachedFacetSummary = built
        facetSummaryBuildCount &+= 1
        return built
    }

    private lazy var thumbnails = WorkspaceThumbnailScheduler(metrics: workMetrics) { [weak self] url, image in
        guard let self else { return }
        self.pendingThumbUpdates[url] = image.map(PendingThumbResult.loaded) ?? .failed
        if self.pendingThumbFlushTask == nil {
            self.pendingThumbFlushTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 24_000_000)
                guard !Task.isCancelled else { return }
                self?.flushPendingThumbnailUpdates()
            }
        }
    }

    private func flushPendingThumbnailUpdates() {
        pendingThumbFlushTask = nil
        let batch = pendingThumbUpdates
        pendingThumbUpdates.removeAll()
        guard !batch.isEmpty else { return }
        var converted: [URL: CGImage?] = [:]
        converted.reserveCapacity(batch.count)
        for (url, res) in batch {
            switch res {
            case .loaded(let img): converted[url] = img
            case .failed: converted.updateValue(nil, forKey: url)
            }
        }
        applyThumbnailUpdatesImmediately(converted)
    }

    func applyThumbnailUpdatesImmediately(_ updates: [URL: CGImage?]) {
        guard !updates.isEmpty else { return }
        var updated = items
        var changed = false
        for idx in updated.indices {
            guard let entry = updates[updated[idx].url] else { continue }
            if let image = entry {
                if updated[idx].thumb !== image {
                    updated[idx].thumb = image
                    changed = true
                }
                thumbnailFailures.remove(updated[idx].id)
            } else {
                if updated[idx].thumb != nil {
                    updated[idx].thumb = nil
                    changed = true
                }
                thumbnailFailures.insert(updated[idx].id)
            }
        }
        if changed {
            isUpdatingThumbnailsOnly = true
            defer { isUpdatingThumbnailsOnly = false }
            items = updated
        }
    }

    private func handleMemoryPressure() {
        let curID = current?.id
        let curURL = current?.url
        lastFullResCachedPhotoID = nil
        fastCullCache.removeAll { curURL == nil || $0 != curURL }
        previewFrameCache.removeAll { curID == nil || $0 != curID }
        sourceCache.removeAll { curURL == nil || $0 != curURL }
        Engine.clearRenderCaches(keepProxySources: false)
    }
    var thumbnailCacheCount: Int { thumbnails.cachedCount }
    var thumbnailActiveCount: Int { thumbnails.activeCount }
    private enum ThumbnailDemandScope: Hashable { case browser, grid }
    private var scopedThumbnailDemand: [ThumbnailDemandScope: Set<UUID>] = [:]
    private var previewRevision: UInt64 = 0
    private var expectedPreviewRevision: UInt64 = 0
    private var expectedBefore: PreviewFrameKey?
    private var isInteractiveEditing = false
    private var interactiveSettleTask: Task<Void, Never>?
    private var lastSubmittedInteractive = false
    private struct CachedSource {
        let image: CIImage
        let rawLensCorrection: Bool
        let rawDecoderMode: RawDecoderMode
        let libRawHighlightMode: Int
        let useCameraSpace: Bool
        let sceneLinear: Bool
        let neutralTone: Bool
    }
    private struct CachedPreviewEntry {
        let frame: PreviewFrame
        let sourceSize: CGSize
        let hasDisparity: Bool
        let requestedFullResolution: Bool
    }
    private let sourceCache = BoundedCache<URL, CachedSource>(capacity: 6)
    private let previewFrameCache = BoundedCache<UUID, CachedPreviewEntry>(capacity: 8)
    private let fastCullCache = BoundedCache<URL, CGImage>(capacity: 28)
    private var lastFullResCachedPhotoID: UUID? = nil
    private var photoSwitchCount: Int = 0
    private var prefetchTask: Task<Void, Never>?
    private var fastCullTask: Task<Void, Never>?
    private var fastCullPrefetchTask: Task<Void, Never>?
    private var deferredRawLoadTask: Task<Void, Never>?
    private var pendingDeferredPhotoLoad: PhotoLoad?
    private let previewLongEdge: CGFloat = 2200
    private let interactiveLongEdge: CGFloat = 1280
    private struct FolderScanRequest: Sendable {
        let url: URL
        let recursive: Bool
        let cardDateDay: String?
        let preIndexedEntries: [ScannedPhotoFile]?
        let preIndexedSidecars: [String: URL]?
    }
    private var folderScanTask: Task<Void, Never>?
    private var folderScanGeneration: UInt64 = 0
    private struct PhotoLoad {
        let url: URL
        let cached: CIImage?
        let rawEmbeddedLensCorrection: Bool
        let rawDecoderMode: RawDecoderMode
        let libRawHighlightMode: Int
        let useCameraSpace: Bool
        let sceneLinear: Bool
        let neutralTone: Bool
    }
    private struct PreviewRequest {
        let photoID: UUID
        let revision: UInt64
        let purpose: PreviewPurpose
        let fingerprintSuffix: String
        let source: CIImage
        let params: EditParams
        let url: URL?
        let fullResolution: Bool
        let isInteractiveDraft: Bool
        let cropMode: Bool
        let longEdge: CGFloat
        let overlayMask: UUID?
        let split: Bool
        let fallbackImage: CGImage?
        var showDepthOverlay: Bool = false
        var softProof: SoftProofConfig = SoftProofConfig()
        var edrPeakNits: Double = 100.0
        var deferHeavyNeuralOps: Bool = false
    }
    private struct LightweightPhotoHeader: Sendable {
        var camera: String = ""
        var cameraSerial: String = ""
        var lens: String = ""
        var pixelSize: CGSize? = nil
        var captureDate: Date? = nil
        var captureDay: String = ""
        var fileSize: Int64 = 0
        var fileFormat: String = ""
        var focalLength: Double? = nil
        var aperture: Double? = nil
        var iso: Int? = nil
        var embeddedRating: Int = 0
        var embeddedRejected: Bool = false
        var embeddedColorLabel: ColorLabel = .none
        var embeddedPicked: Bool = false
        var cameraProtected: Bool = false
    }

    nonisolated private static func categorizedFormat(for url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        if Engine.rawSet.contains(ext) { return "RAW" }
        if ["heic", "heif", "hif", "avif"].contains(ext) { return "HEIF" }
        if ["jpg", "jpeg", "jpe", "jfif"].contains(ext) { return "JPEG" }
        if ext == "png" { return "PNG" }
        if ["tif", "tiff"].contains(ext) { return "TIFF" }
        return ext.uppercased()
    }

    nonisolated private static func lightweightPhotoHeader(
        entry: ScannedPhotoFile,
        volumeReadOnly: Bool
    ) -> LightweightPhotoHeader {
        var out = LightweightPhotoHeader()
        out.fileFormat = categorizedFormat(for: entry.url)
        out.fileSize = entry.fileSize

        let fastMeta = CameraRatingReader.readFastMetadata(
            url: entry.url,
            knownFileSize: UInt64(max(0, entry.fileSize)),
            preFetchedImmutable: entry.isUserImmutable,
            preFetchedWritable: entry.isWritable,
            volumeReadOnly: volumeReadOnly,
            needDimensions: true
        )
        out.camera = fastMeta.cameraModel
        out.cameraSerial = fastMeta.cameraSerial
        out.lens = fastMeta.lensModel
        out.pixelSize = fastMeta.orientedPixelSize
        out.focalLength = fastMeta.focalLength
        out.aperture = fastMeta.aperture
        out.iso = fastMeta.iso
        out.embeddedRating = fastMeta.embedded.rating
        out.embeddedRejected = fastMeta.embedded.rejected
        out.embeddedColorLabel = fastMeta.embedded.colorLabel
        out.embeddedPicked = fastMeta.embedded.picked
        out.cameraProtected = fastMeta.embedded.isCameraProtected

        if let parsed = FastExifDateParser.parse(fastMeta.dateTimeOriginal) {
            out.captureDate = parsed.date
            out.captureDay = parsed.day
        } else if let parsedFallback = FastExifDateParser.parse(fastMeta.dateTimeFallback) {
            out.captureDate = parsedFallback.date
            out.captureDay = parsedFallback.day
        }

        let needImageIOProps = !fastMeta.binaryFormatSupported || out.pixelSize == nil
        if needImageIOProps,
           let imgSrc = CGImageSourceCreateWithURL(entry.url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
           let meta = CGImageSourceCopyPropertiesAtIndex(imgSrc, 0, nil) as? [String: Any] {
            let exif = meta[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
            let tiff = meta[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
            if out.camera.isEmpty {
                out.camera = (tiff[kCGImagePropertyTIFFModel as String] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if out.cameraSerial.isEmpty {
                out.cameraSerial = CameraRatingReader.extractImageIOSerialNumber(from: meta)
            }
            if out.lens.isEmpty {
                out.lens = (exif[kCGImagePropertyExifLensModel as String] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if out.pixelSize == nil,
               let pw = (meta[kCGImagePropertyPixelWidth as String] as? NSNumber)?.doubleValue,
               let ph = (meta[kCGImagePropertyPixelHeight as String] as? NSNumber)?.doubleValue,
               pw > 0, ph > 0 {
                let ori = (meta[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue
                    ?? (tiff[kCGImagePropertyTIFFOrientation as String] as? NSNumber)?.intValue ?? 1
                let swapped = (5...8).contains(ori)
                out.pixelSize = CGSize(width: swapped ? ph : pw, height: swapped ? pw : ph)
            }
            if out.captureDate == nil,
               let dtStr = exif[kCGImagePropertyExifDateTimeOriginal as String] as? String,
               let parsed = FastExifDateParser.parse(dtStr) {
                out.captureDate = parsed.date
                out.captureDay = parsed.day
            }
            if out.focalLength == nil,
               let fl = (exif[kCGImagePropertyExifFocalLength as String] as? NSNumber)?.doubleValue, fl > 0 {
                out.focalLength = fl
            }
            if out.aperture == nil,
               let fn = (exif[kCGImagePropertyExifFNumber as String] as? NSNumber)?.doubleValue, fn > 0 {
                out.aperture = fn
            }
            if out.iso == nil,
               let isoArr = exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber], let first = isoArr.first {
                out.iso = first.intValue
            }
            if !fastMeta.binaryFormatSupported
                && out.embeddedRating == 0 && !out.embeddedRejected && out.embeddedColorLabel == .none {
                let fallback = CameraRatingReader.readFastMetadata(
                    url: entry.url,
                    knownFileSize: UInt64(max(0, entry.fileSize)),
                    preFetchedImmutable: entry.isUserImmutable,
                    preFetchedWritable: entry.isWritable,
                    volumeReadOnly: volumeReadOnly,
                    needDimensions: true,
                    cgSource: imgSrc,
                    existingProperties: meta
                )
                out.embeddedRating = fallback.embedded.rating
                out.embeddedRejected = fallback.embedded.rejected
                out.embeddedColorLabel = fallback.embedded.colorLabel
                out.embeddedPicked = fallback.embedded.picked
            }
        }

        if out.captureDate == nil {
            out.captureDate = entry.creationDate ?? entry.modificationDate
        }
        if out.captureDay.isEmpty, let d = out.captureDate {
            out.captureDay = FastExifDateParser.dayString(from: d)
        }
        return out
    }

    private func invalidateFolderScan() {
        folderScanGeneration &+= 1
        folderScanTask?.cancel()
        folderScanTask = nil
    }

    private func startFolderScan(_ req: FolderScanRequest) {
        invalidateFolderScan()
        let gen = folderScanGeneration
        folderScanTask = Task { [weak self] in
            let result: [PhotoItem]? = await Task.detached(priority: .userInitiated) {
                if Task.isCancelled { return nil }
                let entries: [ScannedPhotoFile]
                let sidecarMap: [String: URL]
                if let preEntries = req.preIndexedEntries {
                    entries = preEntries
                    sidecarMap = req.preIndexedSidecars ?? [:]
                } else if let day = req.cardDateDay {
                    guard let dateIndex = CardDirectoryScanner.scanDateIndex(rootURL: req.url, recursive: req.recursive) else {
                        return nil
                    }
                    entries = dateIndex.dateFolders.first { $0.day == day }?.files ?? []
                    sidecarMap = dateIndex.sidecarMap
                } else {
                    guard let dirResult = CardDirectoryScanner.scan(rootURL: req.url, recursive: req.recursive) else {
                        return nil
                    }
                    entries = dirResult.photos
                    sidecarMap = dirResult.sidecarMap
                }
                if Task.isCancelled { return nil }

                let volReadOnly = CameraCardDetector.isReadOnlyVolume(for: req.url)

                var scanned = [(url: URL, sidecar: Sidecar?, meta: LightweightPhotoHeader)?](repeating: nil, count: entries.count)

                if entries.count >= 8 {
                    let workerCount = min(4, entries.count)
                    var completed = 0
                    var lastProgressTime = CFAbsoluteTimeGetCurrent()
                    var pendingProgress = 0

                    await withTaskGroup(of: (Int, URL, Sidecar?, LightweightPhotoHeader)?.self) { group in
                        var nextIndex = 0
                        func submitNext() {
                            if nextIndex < entries.count && !Task.isCancelled {
                                let idx = nextIndex
                                nextIndex += 1
                                let entry = entries[idx]
                                group.addTask(priority: .userInitiated) {
                                    if Task.isCancelled { return nil }
                                    return autoreleasepool {
                                        let meta = AppState.lightweightPhotoHeader(entry: entry, volumeReadOnly: volReadOnly)
                                        let sidecar = CardDirectoryScanner.loadSidecarIfIndexed(
                                            for: entry.url,
                                            sidecarMap: sidecarMap,
                                            cameraModel: meta.camera
                                        )
                                        return (idx, entry.url, sidecar, meta)
                                    }
                                }
                            }
                        }

                        for _ in 0..<workerCount {
                            submitNext()
                        }

                        for await item in group {
                            if Task.isCancelled {
                                group.cancelAll()
                                break
                            }
                            if let (idx, url, sidecar, meta) = item {
                                scanned[idx] = (url: url, sidecar: sidecar, meta: meta)
                                completed += 1
                                pendingProgress += 1
                                if entries.count >= 30 {
                                    let now = CFAbsoluteTimeGetCurrent()
                                    if pendingProgress >= 64 || (now - lastProgressTime) >= 0.15 {
                                        lastProgressTime = now
                                        pendingProgress = 0
                                        let doneCount = completed
                                        let totalCount = entries.count
                                        Task { @MainActor [weak self] in
                                            guard let self,
                                                  self.folderScanGeneration == gen,
                                                  self.folder == req.url,
                                                  self.activeCardDateDay == req.cardDateDay,
                                                  self.folderLoading else { return }
                                            if let day = req.cardDateDay {
                                                self.status = "正在读取 \(day)… \(doneCount)/\(totalCount)"
                                            } else {
                                                self.status = "正在读取文件夹… \(doneCount)/\(totalCount)"
                                            }
                                        }
                                    }
                                }
                            }
                            submitNext()
                        }
                    }
                } else {
                    for idx in entries.indices {
                        if Task.isCancelled { return nil }
                        autoreleasepool {
                            let entry = entries[idx]
                            let meta = AppState.lightweightPhotoHeader(entry: entry, volumeReadOnly: volReadOnly)
                            let sidecar = CardDirectoryScanner.loadSidecarIfIndexed(
                                for: entry.url,
                                sidecarMap: sidecarMap,
                                cameraModel: meta.camera
                            )
                            scanned[idx] = (url: entry.url, sidecar: sidecar, meta: meta)
                        }
                    }
                }

                if Task.isCancelled { return nil }
                var compact = scanned.compactMap { $0 }

                // 同目录同主文件名（如 Sony ARW + JPG/HIF）机内星标与保护状态互通
                var stemGroups: [String: [Int]] = [:]
                for idx in compact.indices {
                    stemGroups[CardImportEngine.pairedStemKey(for: compact[idx].url), default: []].append(idx)
                }
                for indices in stemGroups.values where indices.count > 1 {
                    let ratings = indices.map { compact[$0].sidecar?.rating ?? compact[$0].meta.embeddedRating }
                    let maxRating = ratings.max() ?? 0
                    let anyProtected = indices.contains { compact[$0].meta.cameraProtected }
                    let anyPicked = indices.contains { compact[$0].sidecar?.picked ?? compact[$0].meta.embeddedPicked }
                    let firstColor = indices.map { compact[$0].sidecar?.colorLabel ?? compact[$0].meta.embeddedColorLabel }.first { $0 != .none } ?? .none
                    for idx in indices {
                        if anyProtected { compact[idx].meta.cameraProtected = true }
                        if compact[idx].sidecar == nil {
                            if compact[idx].meta.embeddedRating == 0 && maxRating > 0 && !compact[idx].meta.embeddedRejected {
                                compact[idx].meta.embeddedRating = maxRating
                            }
                            if anyPicked && !compact[idx].meta.embeddedRejected {
                                compact[idx].meta.embeddedPicked = true
                            }
                            if compact[idx].meta.embeddedColorLabel == .none && firstColor != .none {
                                compact[idx].meta.embeddedColorLabel = firstColor
                            }
                        }
                    }
                }

                var list: [PhotoItem] = []
                list.reserveCapacity(compact.count)
                for entry in compact {
                    let meta = entry.meta
                    let sidecar = entry.sidecar
                    let kws = sidecar?.keywords ?? []
                    var item = PhotoItem(
                        url: entry.url, keywords: kws, cameraModel: meta.camera, cameraSerial: meta.cameraSerial, lensModel: meta.lens,
                        pixelSize: meta.pixelSize, captureDate: meta.captureDate, captureDay: meta.captureDay,
                        fileSize: meta.fileSize, fileFormat: meta.fileFormat, focalLength: meta.focalLength,
                        aperture: meta.aperture, iso: meta.iso, cameraProtected: meta.cameraProtected
                    )
                    if let sidecar {
                        item.rating = sidecar.rating
                        item.picked = sidecar.picked
                        item.colorLabel = sidecar.colorLabel
                        item.rejected = sidecar.rejected
                    } else {
                        item.rating = meta.embeddedRating
                        item.picked = meta.embeddedPicked
                        item.colorLabel = meta.embeddedColorLabel
                        item.rejected = meta.embeddedRejected
                    }
                    list.append(item)
                    if let copies = sidecar?.virtualCopies {
                        for vc in copies {
                            list.append(item.virtualItem(vc))
                        }
                    }
                }
                return list
            }.value

            guard let self,
                  self.folderScanGeneration == gen,
                  self.folder == req.url,
                  self.activeCardDateDay == req.cardDateDay,
                  !Task.isCancelled else { return }

            self.folderLoading = false
            guard let result else {
                self.status = "无法读取文件夹"
                self.folderFailure = self.status
                return
            }
            self.items = result
            var hydrated: [UUID: PhotoCullMetrics] = [:]
            for it in result {
                if let cached = SmartCullingEngine.cachedMetrics(for: it.url) {
                    hydrated[it.id] = cached
                }
            }
            self.cullMetrics = hydrated
            if let day = req.cardDateDay {
                self.status = result.isEmpty ? "文件夹里没有支持的图像" : "\(day) · 共 \(result.count) 张"
            } else {
                self.status = result.isEmpty ? "文件夹里没有支持的图像" : "共 \(result.count) 张"
            }
            if !result.isEmpty { self.select(0) }
            self.loadThumbnails()
        }
    }
    private lazy var sourceQueue = LatestWorkQueue<PhotoLoad, (CIImage?, Bool)>(
        operation: { [workMetrics] request in
            if request.cached == nil { workMetrics.increment("decode") }
            return (request.cached ?? Engine.decode(
                        request.url,
                        rawEmbeddedLensCorrection: request.rawEmbeddedLensCorrection,
                        rawDecoderMode: request.rawDecoderMode,
                        libRawHighlightMode: request.libRawHighlightMode,
                        useCameraSpace: request.useCameraSpace,
                        sceneLinear: request.sceneLinear,
                        neutralTone: request.neutralTone
                    ),
                    Engine.hasDisparity(request.url))
        },
        completion: { [weak self] request, result in
            guard let self, self.current?.url == request.url else { return }
            self.source = result.0
            self.sourceSize = result.0?.extent.size ?? .zero
            self.hasDisparity = result.1
            self.lastDecodedRawLensCorrection = request.rawEmbeddedLensCorrection
            self.lastDecodedRawMode = request.rawDecoderMode
            self.lastDecodedLibRawHL = request.libRawHighlightMode
            self.lastDecodedUseCameraSpace = request.useCameraSpace
            self.lastDecodedSceneLinear = request.sceneLinear
            self.lastDecodedNeutralTone = request.neutralTone
            self.syncDefaultOriginalCropLock()
            self.workspaceSession?.updateAutoDock(aspect: self.effectiveCurrentPhotoAspect(), immediate: false, cropActive: self.cropSession != nil)
            if let img = result.0 {
                self.sourceCache[request.url] = CachedSource(
                    image: img,
                    rawLensCorrection: request.rawEmbeddedLensCorrection,
                    rawDecoderMode: request.rawDecoderMode,
                    libRawHighlightMode: request.libRawHighlightMode,
                    useCameraSpace: request.useCameraSpace,
                    sceneLinear: request.sceneLinear,
                    neutralTone: request.neutralTone
                )
            } else {
                self.sourceCache[request.url] = nil
            }
            if result.0 == nil {
                self.previewing = false
                self.status = "无法解码 \(request.url.lastPathComponent)"
                return
            }
            if self.previewFrame?.key.photoID == self.current?.id,
               self.previewFrame?.key.purpose == .edited,
               !self.cropMode, !self.showDepthOverlay, !self.softProof.enabled, !self.lensCompare,
               (!(self.fullResPreview || self.oneToOne) || self.previewFrame?.fullResolution == true),
               !self.previewQueue.hasPendingWork,
               self.previewFrame?.key.paramsFingerprint == (PreviewFrame.fingerprint(self.params) + self.currentPreviewSuffix(for: self.params)) {
                self.previewing = false
            } else {
                self.render()
            }
            if self.showBefore { self.refreshBefore() }
            self.prefetchNeighborSources()
        })
    private var suggestSourceTask: Task<Void, Never>? = nil
    private lazy var previewQueue: LatestWorkQueue<PreviewRequest, (edited:PreviewFrame,before:PreviewFrame?)?> = LatestWorkQueue(
        cancellableOperation: { [workMetrics] request, shouldCancel in
            workMetrics.increment("render")
            return Self.makePreview(request, shouldCancel: shouldCancel)
        },
        shouldCancelActive: { running, incoming in
            // 交互拖动中正在渲染的轻量草稿帧不互相掐断，保证拖动期间持续上屏中间帧；
            // 一旦后台在跑重型最终帧或切换为最终精修帧，立即协作取消旧任务。
            !(running.isInteractiveDraft && incoming.isInteractiveDraft)
        },
        completion: { [weak self] request, result in
            guard let self else { return }
            let publishedRev = (previewFrame?.key.photoID == current?.id) ? previewFrame!.key.revision : 0
            let expectedPurpose: PreviewPurpose = cropMode ? .cropReference : .edited
            let resMatch = request.isInteractiveDraft
                ? (!oneToOne || request.fullResolution)
                : (request.fullResolution == (fullResPreview || oneToOne))
            guard request.photoID == current?.id,
                  request.cropMode == cropMode,
                  request.purpose == expectedPurpose,
                  request.revision > publishedRev,
                  resMatch else {
                workMetrics.increment("staleFrameRejected"); return
            }
            if let result {
                previewFrame = result.edited; geometryBeforeFrame = result.before
                if !request.isInteractiveDraft,
                   !request.deferHeavyNeuralOps,
                   request.purpose == .edited,
                   request.overlayMask == nil,
                   !request.showDepthOverlay,
                   !request.softProof.enabled,
                   !request.cropMode,
                   presetPreviewParams == nil {
                    if request.fullResolution {
                        if let oldID = lastFullResCachedPhotoID, oldID != request.photoID {
                            previewFrameCache[oldID] = nil
                        }
                        lastFullResCachedPhotoID = request.photoID
                    }
                    previewFrameCache[request.photoID] = CachedPreviewEntry(
                        frame: result.edited,
                        sourceSize: sourceSize,
                        hasDisparity: hasDisparity,
                        requestedFullResolution: request.fullResolution
                    )
                }
                if request.deferHeavyNeuralOps, !request.isInteractiveDraft,
                   let src = source, current?.id == request.photoID,
                   cropMode == request.cropMode {
                    var fullParams = cropMode ? (presetPreviewParams ?? params).cropNeutral : (presetPreviewParams ?? params)
                    if lensCompare && !cropMode { fullParams.lensCorrection = nil }
                    previewing = true
                    submitPreview(
                        source: src,
                        parameters: fullParams,
                        mask: showMaskOverlay && !cropMode ? selectedMask : nil,
                        forceSettled: true,
                        allowProgressiveFastPass: false
                    )
                    return
                }
                #if PHOS_QA
                WorkspaceReviewBench.recordFirstPreview()
                #endif
            }
            else { status = "预览生成失败，请重试或选择其他照片" }
            let stillBusy = previewQueue.hasPendingWork || (request.revision != expectedPreviewRevision)
            if previewing != stillBusy { previewing = stillBusy }
        })
    private struct BeforeRequest { let source: CIImage; let key: PreviewFrameKey; let fullResolution: Bool }
    private lazy var beforeQueue = LatestWorkQueue<BeforeRequest, PreviewFrame?>(
        operation: { [workMetrics] request in
            workMetrics.increment("before")
            let image = request.source
            let scale: CGFloat = request.fullResolution ? 1 : min(1, 2200 / max(image.extent.width, image.extent.height))
            let base = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            guard let bitmap = Engine.ctx.createCGImage(base, from: base.extent, format: .RGBA8, colorSpace: Engine.srgb) else { return nil }
            return PreviewFrame(key: request.key, image: bitmap, mask: nil, maskID: nil,
                                histogram: Engine.histogram(CIImage(cgImage: bitmap)), renderExtent: base.extent,
                                editedExtent: image.extent, proxyScale: scale, fullResolution: scale == 1)
        },
        completion: { [weak self] request, result in
            guard let self, request.key == expectedBefore, request.key.photoID == current?.id else { return }
            beforeFrame = result
        })

    var current: PhotoItem? {
        guard currentIndex >= 0, currentIndex < items.count else { return nil }
        return items[currentIndex]
    }

    // MARK: - 打开文件夹
    private func resetStateBeforeFolderOpen(url: URL, activeCardDay: String?) -> Bool {
        if cropSession != nil { cancelCrop() }
        guard !syncRunning, saveCurrent() else { return false }
        cancelMaskDrawing()
        cancelInteractiveEdit()
        prefetchTask?.cancel()
        fastCullTask?.cancel(); fastCullTask = nil
        fastCullPrefetchTask?.cancel(); fastCullPrefetchTask = nil
        deferredRawLoadTask?.cancel(); deferredRawLoadTask = nil
        pendingDeferredPhotoLoad = nil
        invalidateFolderScan()
        presetPreviewParams = nil
        suggestSourceTask?.cancel(); suggestSourceTask = nil
        sourceQueue.invalidate()
        previewQueue.invalidate()
        beforeQueue.invalidate()
        Engine.clearRenderCaches(keepProxySources: false)
        pendingThumbFlushTask?.cancel(); pendingThumbFlushTask = nil
        pendingThumbUpdates.removeAll()
        scopedThumbnailDemand.removeAll()
        thumbnails.reset()
        currentIndex = -1
        loadedPhotoID = nil; lastBatchRenameReceipt = nil; comparePrimaryID = nil
        source = nil
        previewFrame = nil
        fastCullPreview = nil
        beforeFrame = nil
        setReferencePhoto(nil)
        expectedPreviewRevision = previewRevision; expectedBefore = nil
        sourceSize = .zero
        hasDisparity = false
        previewing = false
        items = []
        selectedPhotos = []
        snapshots = []
        selectedMask = nil
        selectedMaskComponentID = nil
        localPointColorMaskID = nil
        whiteBalancePicker = false
        pointColorPicker = false
        bokehFocusPicker = false
        showDepthOverlay = false
        straightenLineToolActive = false
        straightenGridActive = false
        cropPreset = .original
        cropAspectLocked = true
        cropLockedRatio = nil
        cullingTask?.cancel()
        cullingTask = nil
        cullingRunning = false
        cullingProgress = 0
        cullMetrics.removeAll()
        cullFeatureCache.removeAll()
        clearAllPhotoFilters()
        expandedBurstGroups.removeAll()
        comparePrimaryID = nil
        multiViewFrames.removeAll()
        multiViewOrder.removeAll()
        multiViewLoadingIDs.removeAll()
        clearAutoTone()
        sourceCache.removeAll()
        previewFrameCache.removeAll()
        fastCullCache.removeAll()
        lastFullResCachedPhotoID = nil
        photoSwitchCount = 0
        activeCardDateDay = activeCardDay
        folder = url
        #if !PHOS_TESTING && !PHOS_APP_TESTING && !PHOS_QA
        recentFolders = BridgeFolderStore.recordRecent(url)
        #else
        let std = url.standardizedFileURL
        recentFolders = [std] + recentFolders.filter { $0.standardizedFileURL.path != std.path }
        if recentFolders.count > BridgeFolderStore.maxRecents {
            recentFolders = Array(recentFolders.prefix(BridgeFolderStore.maxRecents))
        }
        #endif
        folderLoading = true; folderFailure = nil; thumbnailFailures = []; savedSidecarFingerprint = nil
        return true
    }

    func openFolder(_ requestedURL: URL) {
        if cropSession != nil { cancelCrop() }
        guard !syncRunning, saveCurrent() else { return }
        #if PHOS_QA
        let url: URL
        do {
            url = try QAWorkspace.scope.importFolder(requestedURL, extensions: Engine.browseSet)
        } catch {
            workflowError = "QA 素材复制失败，未打开原目录。\n\(error.localizedDescription)"
            return
        }
        #else
        let url = requestedURL
        #endif
        guard resetStateBeforeFolderOpen(url: url, activeCardDay: nil) else { return }
        status = "正在读取文件夹…"
        startFolderScan(FolderScanRequest(
            url: url,
            recursive: includeSubfolders,
            cardDateDay: nil,
            preIndexedEntries: nil,
            preIndexedSidecars: nil
        ))
    }

    private func loadThumbnails() {
        requestThumbnails(Set(items.prefix(18).map(\.id)))
    }
    func requestThumbnails(_ ids: Set<UUID>) {
        scopedThumbnailDemand[.browser] = ids
        applyEffectiveThumbnailDemand()
    }
    func setGridThumbnailDemand(_ ids: Set<UUID>) {
        if ids.isEmpty { scopedThumbnailDemand.removeValue(forKey: .grid) }
        else { scopedThumbnailDemand[.grid] = ids }
        applyEffectiveThumbnailDemand()
    }
    private func applyEffectiveThumbnailDemand() {
        var effectiveIDs = Set<UUID>()
        for ids in scopedThumbnailDemand.values { effectiveIDs.formUnion(ids) }
        let demand = items.filter { effectiveIDs.contains($0.id) }
        thumbnails.request(demand.map(\.url))
        // The source model never retains an unbounded set of decoded thumbnails.
        var updated = items, changed = false
        for index in updated.indices {
            let image = effectiveIDs.contains(updated[index].id) ? thumbnails.image(for: updated[index].url) : nil
            if updated[index].thumb !== image { updated[index].thumb = image; changed = true }
        }
        if changed {
            isUpdatingThumbnailsOnly = true
            defer { isUpdatingThumbnailsOnly = false }
            items = updated
        }
    }

    nonisolated static func thumb(for url: URL) -> CGImage? {
        if let source = CGImageSourceCreateWithURL(url as CFURL,
                                                  [kCGImageSourceShouldCache: false] as CFDictionary),
           let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
               kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
               kCGImageSourceCreateThumbnailWithTransform: true,
               kCGImageSourceThumbnailMaxPixelSize: 260,
               kCGImageSourceShouldCacheImmediately: true
           ] as CFDictionary) {
            return thumbnail
        }
        if let embedded = FastCullPreviewEngine.extractFastPreview(for: url, maxPixelSize: 260) {
            return embedded
        }
        guard let ci = Engine.decode(url) else { return nil }
        let e = ci.extent
        let s = min(1, 260 / max(e.width, e.height))
        let small = ci.transformed(by: CGAffineTransform(scaleX: s, y: s))
        return Engine.ctx.createCGImage(small, from: small.extent, format: .RGBA8, colorSpace: Engine.srgb)
    }

    // MARK: - 选图
    func cachedFastCullPreview(for url: URL) -> CGImage? {
        fastCullCache[url]
    }

    func ensureCurrentSourceLoadedIfDeferred() {
        deferredRawLoadTask?.cancel()
        deferredRawLoadTask = nil
        guard let pending = pendingDeferredPhotoLoad else { return }
        pendingDeferredPhotoLoad = nil
        sourceQueue.submit(pending)
    }

    @discardableResult func select(_ i: Int) -> Bool {
        guard !syncRunning, i >= 0, i < items.count else { return false }
        guard i != currentIndex || source == nil else { return true }
        if cropSession != nil { cancelCrop() }
        parameterNudge.flushPendingCommit()
        let finish = finishPendingPhotoEdit; finishPendingPhotoEdit = nil; pendingPhotoEditID = nil; finish?()
        presetPreviewParams = nil
        guard saveCurrent() else { return false }
        let wasOneToOneOrFull = oneToOne || fullResPreview
        photoSwitchCount &+= 1
        workMetrics.increment("select")
        cancelMaskDrawing()
        cancelInteractiveEdit()
        prefetchTask?.cancel()
        fastCullTask?.cancel(); fastCullTask = nil
        fastCullPrefetchTask?.cancel(); fastCullPrefetchTask = nil
        deferredRawLoadTask?.cancel(); deferredRawLoadTask = nil
        pendingDeferredPhotoLoad = nil
        suggestSourceTask?.cancel(); suggestSourceTask = nil
        sourceQueue.invalidate()
        previewQueue.invalidate()
        beforeQueue.invalidate()
        Engine.evictFullResSourceCache()
        if wasOneToOneOrFull || photoSwitchCount % 8 == 0 {
            MetalEngine.shared.purgeGPUCaches()
        }
        lensCompare = false; lensGrid = false
        let wasUnselected = currentIndex < 0
        currentIndex = i
        loadedPhotoID = items[i].id
        let item = items[i]
        let u = item.url
        let vcID = item.virtualCopyID
        source = nil
        beforeFrame = nil
        expectedBefore = nil
        sourceSize = .zero
        oneToOne = false
        zoom = 1
        workspaceSession?.resetManualViewport()
        canvasResetID = UUID()
        hasDisparity = false
        whiteBalancePicker = false
        pointColorPicker = false
        if let cachedFast = fastCullCache[u] {
            fastCullPreview = (item.id, cachedFast)
        } else {
            fastCullPreview = nil
        }
        straightenLineToolActive = false
        straightenGridActive = false
        cropPreset = .original
        cropAspectLocked = true
        cropLockedRatio = nil
        localPointColorMaskID = nil
        selectedMaskComponentID = nil
        selectedRetouchSpotID = nil
        retouchActive = false; bokehFocusPicker = false
        clearAutoTone()
        sidecarReadFailed = false
        params = EditParams(); history.stack = []; history.index = -1
        currentKeywords = []; currentVirtualCopies = []
        do {
            let stored = try SidecarStore.read(for: u)
            let xmpFallback = stored == nil ? XMPSidecar.read(for: u)?.toSidecar(cameraModel: items[i].cameraModel) : nil
            if stored == nil && xmpFallback == nil &&
                FileManager.default.fileExists(atPath: XMPSidecar.url(for: u).path) {
                // Keep the image viewable, but never turn defaults into a replacement record.
                sidecarReadFailed = true
                workflowError = L10n.tr("无法读取 XMP，照片仅供查看。请修复旁档后重新打开。") + "\n" + u.lastPathComponent
            }
            let sc = stored ?? xmpFallback
            snapshots = sc?.snapshots ?? []
            currentKeywords = sc?.keywords ?? []
            currentVirtualCopies = sc?.virtualCopies ?? []
            if let vcID, let vc = sc?.virtualCopies.first(where: { $0.id == vcID }) {
                params = vc.params
                snapshots = vc.snapshots
                items[i].rating = vc.rating; items[i].picked = vc.picked
                items[i].colorLabel = vc.colorLabel; items[i].rejected = vc.rejected
            } else if vcID != nil {
                throw CocoaError(.fileReadNoSuchFile)
            } else if let sc {
                params = sc.params
                items[i].rating = sc.rating; items[i].picked = sc.picked
                items[i].colorLabel = sc.colorLabel; items[i].rejected = sc.rejected
            }
            savedSidecarFingerprint = sidecarFingerprint()
        } catch {
            sidecarReadFailed = true
            previewFrame = nil
            expectedPreviewRevision = previewRevision
            snapshots = []
            selectedMask = nil
            previewing = false
            workflowError = "无法读取 \(u.lastPathComponent) 的编辑记录，原文件未修改。\n\(error.localizedDescription)"
            return false
        }
        history.stack = [params]; history.index = 0
        selectedMask = nil
        guidedUprightActive = false
        let rawLens = params.rawEmbeddedLensCorrection
        let rawMode = params.rawDecoderMode
        let hlMode = params.libRawHighlightMode
        let useCamSpace = shouldUseCameraSpace(for: params)
        let sceneLin = params.colorScience == .sceneOpenDRT
        let neutTone = params.lrCompatibleTone
        let cachedImg = sourceCache[u].flatMap {
            ($0.rawLensCorrection == rawLens && $0.rawDecoderMode == rawMode
             && $0.libRawHighlightMode == hlMode && $0.useCameraSpace == useCamSpace
             && $0.sceneLinear == sceneLin && $0.neutralTone == neutTone) ? $0.image : nil
        }
        let expectedFP = PreviewFrame.fingerprint(params) + currentPreviewSuffix(for: params)
        let wantFull = fullResPreview || oneToOne
        let matchedPreview: CachedPreviewEntry? = (!cropMode && !showDepthOverlay && !softProof.enabled && !lensCompare)
            ? previewFrameCache[item.id].flatMap { entry in
                let resOK = (entry.requestedFullResolution == wantFull) || (wantFull && entry.frame.fullResolution)
                return (entry.frame.key.paramsFingerprint == expectedFP && resOK) ? entry : nil
            }
            : nil

        if let cachedImg, let matchedPreview {
            source = cachedImg
            sourceSize = matchedPreview.sourceSize != .zero ? matchedPreview.sourceSize : cachedImg.extent.size
            hasDisparity = matchedPreview.hasDisparity
            lastDecodedRawLensCorrection = rawLens
            lastDecodedRawMode = rawMode
            lastDecodedLibRawHL = hlMode
            lastDecodedUseCameraSpace = useCamSpace
            lastDecodedSceneLinear = sceneLin
            lastDecodedNeutralTone = neutTone
            syncDefaultOriginalCropLock()
            workspaceSession?.updateAutoDock(aspect: effectiveCurrentPhotoAspect(), immediate: wasUnselected, cropActive: false)
            previewRevision &+= 1
            expectedPreviewRevision = previewRevision
            previewFrame = rekeyedPreviewFrame(matchedPreview.frame, revision: previewRevision)
            previewing = false
            if showBefore { refreshBefore() }
            prefetchNeighborSources()
            prefetchFastCullNeighbors()
            return true
        }

        if let matchedPreview {
            previewRevision &+= 1
            expectedPreviewRevision = previewRevision
            previewFrame = rekeyedPreviewFrame(matchedPreview.frame, revision: previewRevision)
        } else {
            expectedPreviewRevision = previewRevision
            previewFrame = nil
        }
        previewing = true
        if let initialAspect = effectiveCurrentPhotoAspect() {
            workspaceSession?.updateAutoDock(aspect: initialAspect, immediate: wasUnselected, cropActive: false)
        }

        if matchedPreview == nil && fastCullCache[u] == nil {
            let targetPhotoID = item.id
            let targetURL = u
            fastCullTask = Task { [weak self] in
                let cg = await Task.detached(priority: .userInitiated) {
                    FastCullPreviewEngine.extractFastPreview(for: targetURL, maxPixelSize: 2048)
                }.value
                await MainActor.run { [weak self] in
                    guard let self, !Task.isCancelled else { return }
                    if let cg {
                        self.fastCullCache[targetURL] = cg
                        if self.current?.id == targetPhotoID {
                            self.fastCullPreview = (targetPhotoID, cg)
                        }
                    }
                }
            }
        }
        prefetchFastCullNeighbors()

        let loadRequest = PhotoLoad(url: u, cached: cachedImg, rawEmbeddedLensCorrection: rawLens,
                                    rawDecoderMode: rawMode, libRawHighlightMode: hlMode,
                                    useCameraSpace: useCamSpace, sceneLinear: sceneLin, neutralTone: neutTone)
        var shouldDeferRaw = false
        #if !PHOS_TESTING && !PHOS_APP_TESTING
        if workspaceSession?.mode == .browse && browseFastCullEnabled && params == EditParams() && cachedImg == nil && matchedPreview == nil {
            shouldDeferRaw = true
        }
        #endif
        if shouldDeferRaw {
            pendingDeferredPhotoLoad = loadRequest
            let targetPhotoID = item.id
            deferredRawLoadTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 180_000_000)
                await MainActor.run { [weak self] in
                    guard let self, !Task.isCancelled, self.current?.id == targetPhotoID,
                          let pending = self.pendingDeferredPhotoLoad else { return }
                    self.pendingDeferredPhotoLoad = nil
                    self.deferredRawLoadTask = nil
                    self.sourceQueue.submit(pending)
                }
            }
        } else {
            sourceQueue.submit(loadRequest)
        }
        return true
    }

    func invalidatePreviewCache(for ids: [UUID]) {
        for id in ids { previewFrameCache[id] = nil }
    }

    private func rekeyedPreviewFrame(_ cached: PreviewFrame, revision: UInt64) -> PreviewFrame {
        let key = PreviewFrameKey(
            photoID: cached.key.photoID,
            revision: revision,
            purpose: cached.key.purpose,
            paramsFingerprint: cached.key.paramsFingerprint
        )
        return PreviewFrame(
            key: key,
            image: cached.image,
            mask: cached.mask,
            maskID: cached.maskID,
            histogram: cached.histogram,
            renderExtent: cached.renderExtent,
            editedExtent: cached.editedExtent,
            proxyScale: cached.proxyScale,
            fullResolution: cached.fullResolution,
            metalImage: cached.metalImage,
            isInteractiveDraft: false
        )
    }

    private func currentPreviewSuffix(for p: EditParams) -> String {
        let depthVis = showDepthOverlay && !cropMode
        let sp = cropMode ? SoftProofConfig() : softProof
        let spTag = sp.enabled ? "|sp:\(sp.profileID):\(sp.intent.rawValue):\(sp.simulatePaperAndInk ? 1 : 0):\(sp.gamutWarning ? 1 : 0)" : ""
        let screenHeadroom = Double(NSScreen.main?.maximumExtendedDynamicRangeColorComponentValue ?? 1.0)
        let peakNits = edrEnabled ? min(max(screenHeadroom * 100.0, 100.0), 1600.0) : 100.0
        let edrTag = p.colorScience == .sceneOpenDRT ? "|drt:\(Int(peakNits.rounded()))" : ""
        return (depthVis ? "|depthVis" : "") + spTag + edrTag
    }

    private func shouldUseCameraSpace(for p: EditParams) -> Bool {
        guard p.rawDecoderMode == .libRaw && LibRawEngine.shared.isAvailable else { return false }
        let resolvedID = DCPProfileEngine.resolveProfileID(requestedName: p.cameraProfileName, cameraModel: current?.cameraModel) ?? p.cameraProfileName
        return DCPProfileEngine.loadProfile(id: resolvedID)?.hasCameraMatrix == true
    }

    func resolvedPresetParams(_ preset: Preset, amount: Double = 1.0, preserveWBAndExposure: Bool = false) -> EditParams {
        var next = preset.applied(to: params, amount: amount, preserveWBAndExposure: preserveWBAndExposure)
        if !next.cameraProfileName.isEmpty,
           let resolvedID = DCPProfileEngine.resolveProfileID(requestedName: next.cameraProfileName, cameraModel: current?.cameraModel) {
            next.cameraProfileName = resolvedID
        }
        let isRaw = current.map { Engine.rawSet.contains($0.url.pathExtension.lowercased()) } ?? false
        if isRaw && preset.isLRPreset && next.adobeLook.isEmpty && next.cameraProfileName.isEmpty
            && !(preset.includedFields?.contains(PresetFieldKey.look) ?? false) {
            next.adobeLook = AdobeLookSpec(name: "Adobe Color", uuid: "B952C231111CD8E0ECCF14B86BAA7077", amount: 1.0, supportsAmount: true)
        }
        return next
    }

    @discardableResult
    func reloadSourceIfRawSettingsChanged() -> Bool {
        guard let u = current?.url else { return false }
        let useCamSpace = shouldUseCameraSpace(for: params)
        let sceneLin = params.colorScience == .sceneOpenDRT
        let neutTone = params.lrCompatibleTone
        let isRaw = Engine.rawSet.contains(u.pathExtension.lowercased())
        let decodeChanged = params.rawEmbeddedLensCorrection != lastDecodedRawLensCorrection
            || params.rawDecoderMode != lastDecodedRawMode
            || (params.rawDecoderMode == .libRaw && params.libRawHighlightMode != lastDecodedLibRawHL)
            || useCamSpace != lastDecodedUseCameraSpace
            || (isRaw && (sceneLin != lastDecodedSceneLinear || neutTone != lastDecodedNeutralTone))
        if decodeChanged {
            sourceCache[u] = nil
            sourceQueue.submit(PhotoLoad(url: u, cached: nil, rawEmbeddedLensCorrection: params.rawEmbeddedLensCorrection,
                                         rawDecoderMode: params.rawDecoderMode, libRawHighlightMode: params.libRawHighlightMode,
                                         useCameraSpace: useCamSpace, sceneLinear: sceneLin, neutralTone: neutTone))
        }
        return decodeChanged
    }

    func updateTutorialMilestones() {
        guard tutorialActive else { return }
        if !tutorialStepLightDone {
            if abs(params.exposure) > 0.01 || abs(params.highlights) > 0.5 || abs(params.shadows) > 0.5
                || abs(params.contrast) > 0.5 || params.colorScience == .sceneOpenDRT {
                tutorialStepLightDone = true
            }
        }
        if !tutorialStepMaskDone && params.masks.contains(where: { $0.enabled }) {
            tutorialStepMaskDone = true
        }
        if !tutorialStepFilmDone && (params.filmPrintPreset != .none || !params.clutName.isEmpty) {
            tutorialStepFilmDone = true
        }
    }

    func loadDemoPhotos(startTutorial: Bool) {
        status = "正在准备练习样张…"
        Task {
            do {
                let dir = try await Task.detached(priority: .userInitiated) {
                    try DemoPhotoFactory.ensureDemoFolder()
                }.value
                await MainActor.run {
                    if startTutorial {
                        self.tutorialStepLightDone = false
                        self.tutorialStepMaskDone = false
                        self.tutorialStepFilmDone = false
                        self.tutorialStepCompareDone = false
                        self.tutorialActive = true
                    }
                    self.openFolder(dir)
                    self.status = startTutorial ? "已载入练习样张，请按画布底部 4 步指引体验修图" : "已载入 3 张内置练习样张"
                }
            } catch {
                await MainActor.run {
                    self.workflowError = "创建练习样张失败：\(error.localizedDescription)"
                }
            }
        }
    }

    // MARK: - 参数改动
    func applyFilmPrintPreset(_ preset: FilmPrintPreset) {
        guard !syncRunning else { return }
        parameterEdits.finishCurrent()
        if cropSession != nil { finishCrop() }
        showBefore = false
        splitComparison = false
        lensCompare = false
        guidedUprightActive = false
        var next = params
        next.filmPrintPreset = preset
        if preset != .none && next.filmPrintStrength <= 0.001 {
            next.filmPrintStrength = 1.0
        }
        commit(next)
    }

    func applyCLUT(_ name: String) {
        guard !syncRunning else { return }
        parameterEdits.finishCurrent()
        if cropSession != nil { finishCrop() }
        showBefore = false
        splitComparison = false
        lensCompare = false
        guidedUprightActive = false
        var next = params
        next.clutName = name
        if !name.isEmpty && next.clutStrength <= 0.001 {
            next.clutStrength = 1.0
        }
        commit(next)
    }

    func applyAICandidate(_ proposed: EditParams, statusMessage: String) {
        guard !syncRunning else { return }
        parameterEdits.finishCurrent()
        cropSession = nil
        cropMode = false
        straightenLineToolActive = false
        straightenGridActive = false
        cropPreset = .original
        cropAspectLocked = true
        cropLockedRatio = nil
        showBefore = false
        splitComparison = false
        lensCompare = false
        guidedUprightActive = false
        whiteBalancePicker = false
        pointColorPicker = false
        bokehFocusPicker = false
        retouchActive = false
        showMaskOverlay = false
        selectedMask = nil
        clearAutoTone()
        let geometryChanged =
            proposed.cropX != params.cropX || proposed.cropY != params.cropY
            || proposed.cropW != params.cropW || proposed.cropH != params.cropH
            || proposed.rotation != params.rotation || proposed.flipped != params.flipped
            || proposed.straighten != params.straighten
            || proposed.perspectiveAuto != params.perspectiveAuto
            || proposed.perspectiveV != params.perspectiveV || proposed.perspectiveH != params.perspectiveH
            || proposed.uprightGuides != params.uprightGuides
            || proposed.uprightConstrainCrop != params.uprightConstrainCrop
        if geometryChanged {
            oneToOne = false
            zoom = 1
            if workspaceSession?.viewport.mode == .manual {
                workspaceSession?.viewport.mode = .automatic
            }
            canvasResetID = UUID()
        }
        previewQueue.invalidate()
        commit(proposed)
        syncDefaultOriginalCropLock()
        status = statusMessage
    }

    func commit(_ p: EditParams) {
        guard !syncRunning else { return }
        parameterNudge.flushPendingCommit()
        parameterEdits.invalidate()
        presetPreviewParams = nil
        // 任何提交整套参数（预设/粘贴/AI/XMP/复位）都立即退出「原图对比」与分割对比，确保用户立刻看到调色结果
        showBefore = false
        splitComparison = false
        lensCompare = false

        var committed = p
        if !committed.cameraProfileName.isEmpty,
           let resolvedID = DCPProfileEngine.resolveProfileID(requestedName: committed.cameraProfileName, cameraModel: current?.cameraModel) {
            committed.cameraProfileName = resolvedID
        }

        let useCamSpace = shouldUseCameraSpace(for: committed)
        let sceneLin = committed.colorScience == .sceneOpenDRT
        let neutTone = committed.lrCompatibleTone
        let isRaw = current.map { Engine.rawSet.contains($0.url.pathExtension.lowercased()) } ?? false
        let decodeChanged = committed.rawEmbeddedLensCorrection != lastDecodedRawLensCorrection
            || committed.rawDecoderMode != lastDecodedRawMode
            || (committed.rawDecoderMode == .libRaw && committed.libRawHighlightMode != lastDecodedLibRawHL)
            || useCamSpace != lastDecodedUseCameraSpace
            || (isRaw && (sceneLin != lastDecodedSceneLinear || neutTone != lastDecodedNeutralTone))
        params = committed
        updateTutorialMilestones()
        if let cid = current?.id { multiViewFrames.removeValue(forKey: cid) }
        if cropSession != nil { render(); return }
        history.push(committed)
        if decodeChanged, let u = current?.url {
            sourceCache[u] = nil
            sourceQueue.submit(PhotoLoad(url: u, cached: nil, rawEmbeddedLensCorrection: committed.rawEmbeddedLensCorrection,
                                         rawDecoderMode: committed.rawDecoderMode, libRawHighlightMode: committed.libRawHighlightMode,
                                         useCameraSpace: useCamSpace, sceneLinear: sceneLin, neutralTone: neutTone))
        } else {
            render()
        }
        autoSave()
    }

    func undo() {
        guard !syncRunning else { return }
        if cropSession != nil { cancelCrop(); return }
        parameterNudge.flushPendingCommit()
        parameterEdits.invalidate()
        if maskDrawingKind != nil { cancelMaskDrawing(); return }
        if let p = history.undo() {
            presetPreviewParams = nil
            params = p
            updateTutorialMilestones()
            if !reloadSourceIfRawSettingsChanged() { render() }
            autoSave()
        }
    }
    func redo() {
        guard !syncRunning else { return }
        parameterNudge.flushPendingCommit()
        parameterEdits.invalidate()
        if let p = history.redo() {
            presetPreviewParams = nil
            params = p
            updateTutorialMilestones()
            if !reloadSourceIfRawSettingsChanged() { render() }
            autoSave()
        }
    }

    func autoSave() { saveCurrent() }

    /// 检查更新。
    ///
    /// `silent` 为 true 时用于启动时的静默检查：每次运行只跑一次，且只有真的发现新版本
    /// 才会在工具栏冒出提示图标，没有更新就什么都不做。
    /// 手动点「检查更新…」时传 false，无论有没有更新都会弹一个结果。
    func checkForUpdates(silent: Bool) {
        if silent {
            guard !didCheckForUpdates else { return }
            didCheckForUpdates = true
        }
        if updateInstallTask != nil || updatePendingRestart {
            if !silent { showUpdateResult = true }
            return
        }
        let id = UUID()
        updateCheckID = id
        Task { [weak self] in
            let result = await UpdateChecker.check()
            guard let self, self.updateCheckID == id, self.updateInstallTask == nil else { return }
            self.updatePhase = .idle
            self.availableUpdate = nil
            self.updateNotice = nil
            switch result {
            case .available(let info): self.availableUpdate = info
            case .current: break
            case .disabled: self.updateNotice = L10n.tr("更新检查已关闭。")
            case .unavailable: self.updateNotice = L10n.tr("无法确认最新版本，请检查网络后重试。")
            case .incompatible(let minimum): self.updateNotice = L10n.tr("新版本需要 macOS \(minimum) 或更高版本。")
            }
            if !silent { self.showUpdateResult = true }
        }
    }

    func openUpdatePage() {
        guard let page = availableUpdate?.page, let url = URL(string: page),
              url.scheme == "https", url.host != nil else { return }
        NSWorkspace.shared.open(url)
    }

    private func prepareForUpdate() throws {
        guard !jobRunning, !mergeRunning, !autoRunning, !cullingRunning, !autoLevelRunning,
              !whiteBalanceRunning, cropSession == nil else {
            throw AppUpdateError.blocked(L10n.tr("请先完成裁剪和正在运行的任务，再重试更新。"))
        }
        parameterNudge.flushPendingCommit()
        parameterEdits.finishCurrent()
        guard !sidecarReadFailed, saveCurrent(), !autoSyncXMP || pendingXMPWrites.isEmpty else {
            throw AppUpdateError.blocked(L10n.tr("无法确认编辑已保存，请检查照片旁档和写入权限后重试。"))
        }
    }

    func startInAppUpdate() {
        guard let info = availableUpdate, !updatePhase.isBusy, updateInstallTask == nil else { return }
        let id = UUID()
        updateInstallID = id
        updateCheckID = UUID()
        updatePhase = .downloading(progress: 0, receivedBytes: 0, expectedBytes: -1)
        updateInstallTask = Task { [weak self] in
            guard let self, self.updateInstallID == id else { return }
            defer { if self.updateInstallID == id { self.updateInstallTask = nil } }
            do {
                try self.prepareForUpdate()
                try await AppUpdateInstaller.downloadAndReplace(info: info, beforeInstall: { [weak self] in
                    guard let self, self.updateInstallID == id else { throw CancellationError() }
                    try self.prepareForUpdate()
                    self.updatePhase = .installing
                }) { [weak self] phase in
                    Task { @MainActor [weak self] in
                        guard let self, self.updateInstallID == id, self.updateInstallTask != nil,
                              self.updatePhase != .installing else { return }
                        self.updatePhase = phase
                    }
                }
                self.updatePendingRestart = true
                self.updatePhase = .relaunching
                try self.prepareForUpdate()
                try AppUpdateInstaller.scheduleRelaunchAndTerminate()
            } catch {
                guard self.updateInstallID == id else { return }
                if self.updatePendingRestart {
                    self.availableUpdate = nil
                    self.updateNotice = L10n.tr("新版已安装，请保存编辑、等待任务完成后手动重启 Phos。")
                    self.updatePhase = .idle
                    self.showUpdateResult = true
                } else {
                    self.updatePhase = error is CancellationError ? .idle : .failed(error.localizedDescription)
                }
            }
        }
    }

    func cancelInAppUpdate() {
        guard case .downloading = updatePhase else { return }
        updateInstallID = UUID()
        updateInstallTask?.cancel()
        updateInstallTask = nil
        updatePhase = .idle
    }

    private func buildSidecarForCurrent(existing: Sidecar?) -> Sidecar {
        let it = current!
        if let vcID = it.virtualCopyID {
            var base = existing ?? Sidecar(params: EditParams())
            var copies = base.virtualCopies
            if let idx = copies.firstIndex(where: { $0.id == vcID }) {
                copies[idx].params = params
                copies[idx].snapshots = snapshots
                copies[idx].rating = it.rating
                copies[idx].picked = it.picked
                copies[idx].colorLabel = it.colorLabel
                copies[idx].rejected = it.rejected
            } else {
                copies.append(VirtualCopy(
                    id: vcID, name: it.virtualCopyName ?? "副本",
                    params: params, rating: it.rating, picked: it.picked,
                    colorLabel: it.colorLabel, rejected: it.rejected
                ))
            }
            base.virtualCopies = copies
            base.keywords = currentKeywords
            return base
        } else {
            return Sidecar(
                params: params, rating: it.rating, picked: it.picked, snapshots: snapshots,
                colorLabel: it.colorLabel, rejected: it.rejected,
                keywords: currentKeywords, virtualCopies: existing?.virtualCopies ?? currentVirtualCopies
            )
        }
    }

    func refreshSynchronizedRecord(_ record: Sidecar, updateCurrent: Bool) {
        currentVirtualCopies = record.virtualCopies
        guard updateCurrent, let item = current else { return }
        if let id = item.virtualCopyID {
            guard let copy = record.virtualCopies.first(where: { $0.id == id }) else { return }
            params = copy.params; snapshots = copy.snapshots
        } else {
            params = record.params; snapshots = record.snapshots
        }
        history.push(params)
        selectedMask = nil
        savedSidecarFingerprint = sidecarFingerprint()
        if !reloadSourceIfRawSettingsChanged() { render() }
    }

    private func sidecarFingerprint() -> Data? {
        guard let it = current else { return nil }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        if let vcID = it.virtualCopyID {
            let vc = VirtualCopy(
                id: vcID, name: it.virtualCopyName ?? "副本", created: Date(timeIntervalSince1970: 0),
                params: params, rating: it.rating, picked: it.picked,
                colorLabel: it.colorLabel, rejected: it.rejected, snapshots: snapshots
            )
            return try? encoder.encode(Sidecar(params: EditParams(), keywords: currentKeywords, virtualCopies: [vc]))
        }
        return try? encoder.encode(Sidecar(
            params: params, rating: it.rating, picked: it.picked, snapshots: snapshots,
            colorLabel: it.colorLabel, rejected: it.rejected,
            keywords: currentKeywords
        ))
    }

    @discardableResult
    func saveCurrent() -> Bool {
        guard cropSession == nil else { return true }
        guard !sidecarReadFailed, let it = current else { return true }
        guard loadedPhotoID == nil || loadedPhotoID == it.id else {
            workflowError = "照片选择已改变，已阻止写入其他照片的编辑记录。"
            return false
        }
        let fingerprint = sidecarFingerprint()
        if fingerprint != nil, fingerprint == savedSidecarFingerprint {
            if autoSyncXMP, pendingXMPWrites.contains(it.url), let record = SidecarStore.load(for: it.url) {
                syncXMPIfEnabled(record, for: it.url)
            }
            return true
        }
        do {
            let existing = try SidecarStore.read(for: it.url)
            if let id = it.virtualCopyID, existing?.virtualCopies.contains(where: { $0.id == id }) != true {
                throw CocoaError(.fileReadNoSuchFile)
            }
            let sc = buildSidecarForCurrent(existing: existing)
            try SidecarStore.write(sc, for: it.url)
            currentVirtualCopies = sc.virtualCopies
            if !it.isVirtualCopy || existing?.keywords != sc.keywords || pendingXMPWrites.contains(it.url) {
                syncXMPIfEnabled(sc, for: it.url)
            }
            workMetrics.increment("sidecarWrite"); savedSidecarFingerprint = fingerprint
            return true
        } catch {
            if (error as NSError).code == NSFileWriteVolumeReadOnlyError || CameraCardDetector.isReadOnlyVolume(for: it.url) {
                workflowError = "存储卡为只读状态，无法直接在卡内写入编辑记录。请先使用「从存储卡导入」复制到本机后再修改评级或调色。"
            } else {
                workflowError = "编辑记录保存失败：\(it.url.lastPathComponent)\n\(error.localizedDescription)"
            }
            return false
        }
    }

    func stepRating(delta: Int) {
        guard let cur = current, !sidecarReadFailed, !syncRunning else { return }
        let next = min(max(cur.rating + delta, 0), 5)
        setRating(next, for: cur.id)
        parameterNudge.showBriefMessage(title: L10n.tr("星级评定"), detail: "\(next) ★")
    }

    func resetAllParameters() {
        guard source != nil, !syncRunning else { return }
        parameterNudge.cancelPendingWithoutCommit()
        selectedMask = nil
        commit(EditParams())
        parameterNudge.showBriefMessage(title: L10n.tr("参数复位"), detail: L10n.tr("已恢复全部默认参数"))
    }

    func resetCropOnly() {
        guard source != nil, !syncRunning else { return }
        parameterNudge.flushPendingCommit()
        resetCropAndGeometry()
        parameterNudge.showBriefMessage(title: L10n.tr("裁切复位"), detail: L10n.tr("已重置裁剪与几何"))
    }

    func setRating(_ r: Int) {
        guard let id = current?.id, !sidecarReadFailed, !syncRunning else { return }
        setRating(r, for: id)
    }
    func togglePick() {
        guard let id = current?.id, !sidecarReadFailed, !syncRunning else { return }
        togglePick(for: id)
    }
    func setColorLabel(_ label: ColorLabel) {
        guard let id = current?.id, !sidecarReadFailed, !syncRunning else { return }
        setColorLabel(label, for: id)
    }
    func toggleReject() {
        guard let id = current?.id, !sidecarReadFailed, !syncRunning else { return }
        toggleReject(for: id)
    }

    func setRating(_ r: Int, for itemID: UUID) {
        mutateItemMetadata(itemID: itemID) { it in it.rating = min(max(r, 0), 5) }
    }
    func togglePick(for itemID: UUID) {
        mutateItemMetadata(itemID: itemID) { it in
            it.picked.toggle()
            if it.picked { it.rejected = false }
        }
    }
    func setColorLabel(_ label: ColorLabel, for itemID: UUID) {
        mutateItemMetadata(itemID: itemID) { it in
            it.colorLabel = it.colorLabel == label ? .none : label
        }
    }
    func toggleReject(for itemID: UUID) {
        mutateItemMetadata(itemID: itemID) { it in
            it.rejected.toggle()
            if it.rejected { it.picked = false }
        }
    }

    private func mutateItemMetadata(itemID: UUID, _ body: (inout PhotoItem) -> Void) {
        guard !syncRunning, let idx = items.firstIndex(where: { $0.id == itemID }) else { return }
        if idx == currentIndex {
            guard !sidecarReadFailed else { return }
            body(&items[idx])
            saveCurrent()
            return
        }
        var updated = items[idx]
        body(&updated)
        do {
            var base = try SidecarStore.editingRecord(for: updated.url, cameraModel: updated.cameraModel)
            if let vcID = updated.virtualCopyID,
               let vIdx = base.virtualCopies.firstIndex(where: { $0.id == vcID }) {
                base.virtualCopies[vIdx].rating = updated.rating
                base.virtualCopies[vIdx].picked = updated.picked
                base.virtualCopies[vIdx].colorLabel = updated.colorLabel
                base.virtualCopies[vIdx].rejected = updated.rejected
            } else if updated.virtualCopyID == nil {
                base.rating = updated.rating
                base.picked = updated.picked
                base.colorLabel = updated.colorLabel
                base.rejected = updated.rejected
            } else { throw CocoaError(.fileReadNoSuchFile) }
            try SidecarStore.write(base, for: updated.url)
            items[idx] = updated
            if current?.url == updated.url { currentVirtualCopies = base.virtualCopies }
            if !updated.isVirtualCopy { syncXMPIfEnabled(base, for: updated.url) }
            workMetrics.increment("sidecarWrite")
        } catch {
            if (error as NSError).code == NSFileWriteVolumeReadOnlyError || CameraCardDetector.isReadOnlyVolume(for: updated.url) {
                workflowError = "存储卡为只读状态，无法直接在卡内修改元数据。请先使用「从存储卡导入」复制到本机文件夹。"
            } else {
                workflowError = "元数据保存失败：\(updated.url.lastPathComponent)\n\(error.localizedDescription)"
            }
        }
    }

    // MARK: - 裁剪与水平校正辅助
    func preStraightenImageSize() -> CGSize {
        if let src = source {
            let sz = Engine.preStraightenSize(src, params)
            if sz.width >= 2, sz.height >= 2 { return sz }
        }
        if sourceSize.width >= 2, sourceSize.height >= 2 {
            let odd = (params.rotation % 180) != 0
            return odd ? CGSize(width: sourceSize.height, height: sourceSize.width) : sourceSize
        }
        return CGSize(width: 1000, height: 667)
    }

    func rotatedCanvasSize(angleDeg: Double? = nil) -> CGSize {
        let base = preStraightenImageSize()
        let a = abs(angleDeg ?? params.straighten) * .pi / 180.0
        return CGSize(
            width: base.width * CGFloat(cos(a)) + base.height * CGFloat(sin(a)),
            height: base.width * CGFloat(sin(a)) + base.height * CGFloat(cos(a))
        )
    }

    func currentCroppedPixelSize() -> CGSize {
        let full = rotatedCanvasSize()
        return CGSize(
            width: max(1, (full.width * CGFloat(params.cropW)).rounded()),
            height: max(1, (full.height * CGFloat(params.cropH)).rounded())
        )
    }

    func syncDefaultOriginalCropLock() {
        guard source != nil else {
            cropPreset = .original
            cropAspectLocked = true
            cropLockedRatio = nil
            return
        }
        let imgSz = preStraightenImageSize()
        let origRatio = Double(max(1, imgSz.width)) / Double(max(1, imgSz.height))
        let isUncropped = params.cropX <= 0.001 && params.cropY <= 0.001 && params.cropW >= 0.999 && params.cropH >= 0.999
        let curPixelRatio = (params.cropW * Double(max(1, imgSz.width))) / max(1.0, params.cropH * Double(max(1, imgSz.height)))
        let matchesOriginal = abs(curPixelRatio - origRatio) / max(origRatio, 0.1) <= 0.015
        if isUncropped || matchesOriginal {
            cropPreset = .original
            cropAspectLocked = true
            cropLockedRatio = origRatio
        } else if cropPreset == .original || cropLockedRatio == nil {
            cropPreset = .free
            cropAspectLocked = false
            cropLockedRatio = nil
        }
    }

    func enterEditView(_ view: CanvasDisplayMode = .single) {
        guard !cropMode || view == .single else { return }
        workspaceSession?.quickReviewActive = false
        workspaceSession?.mode = .edit
        canvasDisplayMode = view
    }

    func toggleCropMode() {
        guard source != nil, !syncRunning else { return }
        enterEditView()
        presetPreviewParams = nil
        if cropSession != nil { finishCrop(); return }
        parameterNudge.flushPendingCommit()
        parameterEdits.finishCurrent()
        NSApp?.keyWindow?.makeFirstResponder(nil)
        if cropPreset == .original || cropLockedRatio == nil {
            syncDefaultOriginalCropLock()
        }
        cropSession = CropEditSession(
            photoID: current?.id,
            initial: params,
            viewport: workspaceSession?.viewport,
            pixel100: oneToOne,
            preset: cropPreset,
            aspectLocked: cropAspectLocked,
            lockedRatio: cropLockedRatio
        )
        cancelMaskDrawing(); splitComparison = false; showBefore = false; whiteBalancePicker = false
        pointColorPicker = false; bokehFocusPicker = false; retouchActive = false; guidedUprightActive = false
        selectedMask = nil; oneToOne = false; cropMode = true
        previewQueue.invalidate(); render()
    }
    func finishCrop() {
        guard let edit = cropSession, edit.photoID == current?.id else { return }
        parameterEdits.finishCurrent()
        straightenLineToolActive = false
        straightenGridActive = false
        cropSession = nil; cropMode = false
        if params != edit.initial { history.push(params); saveCurrent() }
        workspaceSession?.updateAutoDock(aspect: effectiveCurrentPhotoAspect(), immediate: true, cropActive: false)
        render()
    }
    func cancelCrop() {
        guard let edit = cropSession else { return }
        parameterNudge.cancelPendingWithoutCommit()
        parameterEdits.invalidate()
        straightenLineToolActive = false
        straightenGridActive = false
        cropSession = nil; params = edit.initial; cropMode = false
        cropPreset = edit.preset
        cropAspectLocked = edit.aspectLocked
        cropLockedRatio = edit.lockedRatio
        if let viewport = edit.viewport { workspaceSession?.viewport = viewport }
        oneToOne = edit.pixel100
        previewQueue.invalidate(); render()
    }

    func selectCropPreset(_ preset: CropAspectPreset) {
        if preset == .custom {
            _ = applyCustomCropAspect(width: cropCustomWidth, height: cropCustomHeight)
            return
        }
        cropPreset = preset
        let imgSz = preStraightenImageSize()
        guard let baseRatio = preset.resolvedRatio(imageSize: imgSz) else {
            cropAspectLocked = false
            cropLockedRatio = nil
            return
        }
        let orientedRatio: Double
        if preset != .original, preset != .square, imgSz.height > imgSz.width, baseRatio > 1.01 {
            orientedRatio = 1.0 / baseRatio
        } else {
            orientedRatio = baseRatio
        }
        cropAspectLocked = true
        cropLockedRatio = orientedRatio
        applyCropAspect(orientedRatio)
    }

    @discardableResult
    func applyCustomCropAspect(width: Double, height: Double) -> Bool {
        guard width.isFinite, height.isFinite, width > 0.05, height > 0.05 else { return false }
        let ratio = width / height
        guard ratio >= 0.1 && ratio <= 10.0 else { return false }
        cropCustomWidth = width
        cropCustomHeight = height
        UserDefaults.standard.set(width, forKey: "phos.crop.customW")
        UserDefaults.standard.set(height, forKey: "phos.crop.customH")
        cropPreset = .custom
        cropAspectLocked = true
        cropLockedRatio = ratio
        applyCropAspect(ratio)
        return true
    }

    func flipCropAspect() {
        let full = rotatedCanvasSize()
        let currentPixelRatio = max(0.1, (params.cropW * Double(full.width)) / max(1.0, params.cropH * Double(full.height)))
        let target = 1.0 / max(0.1, cropLockedRatio ?? currentPixelRatio)
        if cropPreset == .custom {
            swap(&cropCustomWidth, &cropCustomHeight)
            UserDefaults.standard.set(cropCustomWidth, forKey: "phos.crop.customW")
            UserDefaults.standard.set(cropCustomHeight, forKey: "phos.crop.customH")
        }
        cropAspectLocked = true
        cropLockedRatio = target
        applyCropAspect(target)
    }

    /// 画幅比例预设：保持中心，调整裁剪框的宽高比（ratio = 宽/高，nil = 自由），并避让旋转黑角
    func applyCropAspect(_ ratio: Double?) {
        guard let ratio = ratio, ratio > 0.01 else {
            cropAspectLocked = false
            cropLockedRatio = nil
            return
        }
        let imgSz = preStraightenImageSize()
        let full = rotatedCanvasSize()
        let iw = Double(max(1, full.width)), ih = Double(max(1, full.height))
        var cw = params.cropW
        var pixelW = cw * iw
        var ch = (pixelW / ratio) / ih
        if ch > 1 { ch = 1; cw = min(1, (ch * ih * ratio) / iw); pixelW = cw * iw }
        let cx = params.cropX + (params.cropW - cw) / 2
        let cy = params.cropY + (params.cropH - ch) / 2
        var nx = min(max(cx, 0), 1 - cw)
        var ny = min(max(cy, 0), 1 - ch)
        var nw = cw, nh = ch
        if cropConstrainToImage && abs(params.straighten) >= 0.01 {
            let clamped = Engine.constrainCropRect(
                x: nx, y: ny, w: nw, h: nh,
                imageSize: imgSz, angleDeg: params.straighten,
                lockedAspect: ratio, isMoving: true
            )
            nx = clamped.x; ny = clamped.y; nw = clamped.w; nh = clamped.h
        }
        params.cropX = nx; params.cropY = ny
        params.cropW = nw; params.cropH = nh
        render()
        endEdit()
    }

    /// 更新水平校正角度：默认自动同步收缩/舒展裁剪框，彻底杜绝黑角且支持回弹恢复全幅
    func setStraighten(_ angle: Double, constrain: Bool? = nil) {
        let clamped = min(max(angle, -45.0), 45.0)
        let newAngle = abs(clamped) < 0.005 ? 0.0 : clamped
        let oldAngle = params.straighten
        let shouldConstrain = constrain ?? cropConstrainToImage
        let imgSz = preStraightenImageSize()
        let locked = cropAspectLocked ? cropLockedRatio : nil

        if shouldConstrain {
            if Engine.isAutoTrimCrop(params, imageSize: imgSz, oldAngle: oldAngle, lockedAspect: locked) {
                let ins = Engine.inscribedCrop(imageSize: imgSz, angleDeg: newAngle, aspectRatio: locked)
                params.straighten = newAngle
                params.cropX = ins.x; params.cropY = ins.y
                params.cropW = ins.w; params.cropH = ins.h
            } else {
                // 保留用户自定裁剪区域（按像素尺度换算到新旋转包围框），同时严格夹紧在无黑角范围内
                let oldBox = rotatedCanvasSize(angleDeg: oldAngle)
                let newBox = rotatedCanvasSize(angleDeg: newAngle)
                let scaleW = Double(oldBox.width / max(1, newBox.width))
                let scaleH = Double(oldBox.height / max(1, newBox.height))
                let rw = params.cropW * scaleW
                let rh = params.cropH * scaleH
                let cx = 0.5 + (params.cropX + params.cropW * 0.5 - 0.5) * scaleW
                let cy = 0.5 + (params.cropY + params.cropH * 0.5 - 0.5) * scaleH
                let clamped = Engine.constrainCropRect(
                    x: cx - rw * 0.5, y: cy - rh * 0.5, w: rw, h: rh,
                    imageSize: imgSz, angleDeg: newAngle,
                    lockedAspect: locked, isMoving: true
                )
                params.straighten = newAngle
                params.cropX = clamped.x; params.cropY = clamped.y
                params.cropW = clamped.w; params.cropH = clamped.h
            }
        } else {
            params.straighten = newAngle
        }
        render()
    }

    func rotateBy90(clockwise: Bool) {
        let nextRot = (params.rotation + (clockwise ? 90 : 270)) % 360
        let x = params.cropX, y = params.cropY, w = params.cropW, h = params.cropH
        let hasCrop = x > 0.001 || y > 0.001 || w < 0.999 || h < 0.999
        params.rotation = nextRot
        if hasCrop {
            if clockwise {
                params.cropX = y
                params.cropY = max(0, 1 - x - w)
                params.cropW = h
                params.cropH = w
            } else {
                params.cropX = max(0, 1 - y - h)
                params.cropY = x
                params.cropW = h
                params.cropH = w
            }
        }
        if let r = cropLockedRatio, r > 0.01 {
            cropLockedRatio = 1.0 / r
        }
        if cropPreset == .custom {
            swap(&cropCustomWidth, &cropCustomHeight)
            UserDefaults.standard.set(cropCustomWidth, forKey: "phos.crop.customW")
            UserDefaults.standard.set(cropCustomHeight, forKey: "phos.crop.customH")
        }
        render()
        endEdit()
    }

    func flipHorizontal() {
        params.flipped.toggle()
        let hasCrop = params.cropX > 0.001 || params.cropW < 0.999
        if hasCrop {
            params.cropX = min(max(1 - params.cropX - params.cropW, 0), 1 - params.cropW)
        }
        render()
        endEdit()
    }

    func applyStraightenLine(from p0: CGPoint, to p1: CGPoint) {
        var dx = Double(p1.x - p0.x), dy = Double(p1.y - p0.y)
        guard hypot(dx, dy) >= 16.0 else {
            straightenLineToolActive = false
            return
        }
        let deltaDeg: Double
        if abs(dx) >= abs(dy) {
            if dx < 0 { dx = -dx; dy = -dy }
            deltaDeg = atan2(dy, dx) * 180.0 / .pi
        } else {
            if dy < 0 { dx = -dx; dy = -dy }
            deltaDeg = atan2(-dx, dy) * 180.0 / .pi
        }
        let target = min(max(params.straighten + deltaDeg, -45.0), 45.0)
        setStraighten(target, constrain: true)
        straightenLineToolActive = false
        endEdit()
        status = String(format: "已按参考线校平至 %.1f°", target)
    }

    func resetCropAndGeometry() {
        parameterEdits.finishCurrent()
        params.cropX = 0; params.cropY = 0; params.cropW = 1; params.cropH = 1
        params.straighten = 0; params.rotation = 0; params.flipped = false
        params.perspectiveAuto = false; params.perspectiveV = 0; params.perspectiveH = 0
        params.uprightGuides = []; params.uprightConstrainCrop = true
        guidedUprightActive = false
        straightenLineToolActive = false
        syncDefaultOriginalCropLock()
        workspaceSession?.updateAutoDock(aspect: effectiveCurrentPhotoAspect(), immediate: true, cropActive: false)
        render()
        endEdit()
    }

    /// 自动水平校直：综合地平线视觉 + 水平/竖直结构线 + 对称透视过滤，并自动防黑角内接裁切
    func autoStraighten() {
        guard let src = source, !autoLevelRunning else { return }
        parameterEdits.finishCurrent()
        let initial = params
        var analysis = params.cropNeutral; analysis.straighten = 0
        let photoID = current?.id, cropID = cropSession?.id
        autoLevelRunning = true
        status = "正在智能检测水平线与建筑基准…"
        Task {
            defer { autoLevelRunning = false }
            let analysisParams = analysis
            let detected = await Task.detached {
                let image = Engine.geometry(src, analysisParams)
                return Engine.autoStraightenResult(from: image)
            }.value
            guard current?.id == photoID, cropSession?.id == cropID else { return }
            guard params == initial else { status = "已保留新的调整，请重新自动水平"; return }
            guard let res = detected else {
                status = "未检测到明显水平或竖直参照线"
                return
            }
            let a = res.angle
            guard a.isFinite, abs(a) <= 15 else { status = "倾斜超过 15°，请手动校正"; return }
            if abs(a) < 0.08 {
                status = "画面已接近水平（无需校正）"
                return
            }
            setStraighten(a, constrain: true)
            endEdit()
            status = String(format: "已自动水平 %.1f°（%@）", a, L10n.tr(res.source))
        }
    }

    private var previewWorkSuspended = false
    func suspendPreviewWork() {
        previewWorkSuspended = true
        presetPreviewParams = nil
        cancelInteractiveEdit()
        prefetchTask?.cancel()
        invalidateFolderScan(); sourceQueue.invalidate(); previewQueue.invalidate(); beforeQueue.invalidate()
        Engine.clearRenderCaches(keepProxySources: false)
        previewFrameCache.removeAll()
        scopedThumbnailDemand.removeAll()
        thumbnails.reset(); folderLoading = false; previewing = false; temporaryPan = false
    }
    func resumePreviewWork() {
        guard previewWorkSuspended else { return }
        previewWorkSuspended = false
        if source != nil { render() }
        else if current != nil { _ = select(currentIndex) }
        else if let folder { openFolder(folder) }
    }

    // MARK: - 交互实时拖动与高清回补
    func beginInteractiveEdit() {
        isInteractiveEditing = true
        interactiveSettleTask?.cancel()
        interactiveSettleTask = nil
    }

    func endInteractiveEdit() {
        interactiveSettleTask?.cancel()
        interactiveSettleTask = nil
        let wasInteractive = isInteractiveEditing
        isInteractiveEditing = false
        if (wasInteractive || lastSubmittedInteractive || previewFrame?.isInteractiveDraft == true), source != nil {
            render()
        }
    }

    func cancelInteractiveEdit() {
        interactiveSettleTask?.cancel()
        interactiveSettleTask = nil
        isInteractiveEditing = false
        lastSubmittedInteractive = false
    }

    // MARK: - 渲染
    func previewPresetLive(_ preset: Preset?, amount: Double = 1.0, preserveWBAndExposure: Bool = false) {
        guard source != nil, cropSession == nil else {
            if presetPreviewParams != nil { presetPreviewParams = nil }
            return
        }
        if let preset {
            showBefore = false
            splitComparison = false
            lensCompare = false
            let next = resolvedPresetParams(preset, amount: amount, preserveWBAndExposure: preserveWBAndExposure)
            if presetPreviewParams != next {
                presetPreviewParams = next
                render()
            }
        } else if presetPreviewParams != nil {
            presetPreviewParams = nil
            render()
        }
    }

    func render() {
        guard let src = source else { return }
        if !previewing { previewing = true }
        // Preview-only comparison never changes history, sidecars, or exported parameters.
        let baseParams = presetPreviewParams ?? params
        var previewParams = cropMode ? baseParams.cropNeutral : baseParams
        if lensCompare && !cropMode { previewParams.lensCorrection = nil }
        // 裁剪模式下预览未裁剪的整幅（裁剪框叠加层直接在画布上改），退出后恢复
        submitPreview(source: src, parameters: previewParams,
                      mask: showMaskOverlay && !cropMode ? selectedMask : nil)
    }

    private func submitPreview(source: CIImage, parameters: EditParams, mask: UUID?,
                               forceSettled: Bool = false, allowProgressiveFastPass: Bool = true) {
        guard let photoID = current?.id else { return }
        previewRevision &+= 1
        let rev = previewRevision
        expectedPreviewRevision = rev
        let interactive = isInteractiveEditing && !forceSettled
        lastSubmittedInteractive = interactive
        let wantFullRes = oneToOne || (fullResPreview && !interactive)
        let hasHeavyNeuralState = !parameters.retouchSpots.isEmpty
            || (parameters.aiDenoise > 0 && CoreMLDenoiseEngine.shared.isModelInstalled)
            || abs(parameters.straighten) >= 0.001
            || parameters.perspectiveAuto
            || parameters.perspectiveV != 0
            || parameters.perspectiveH != 0
            || parameters.uprightGuides.count >= 2
        let resolvedAuto = Engine.resolvedPerspective(source, parameters)
        let reuseSettledProxyForInteractive: Bool = {
            guard interactive && !wantFullRes && !cropMode && hasHeavyNeuralState else { return false }
            return Engine.hasCachedStage(
                forSource: source,
                longEdge: previewLongEdge,
                fullResolution: false,
                params: parameters,
                resolvedAuto: resolvedAuto
            )
        }()
        let longEdge: CGFloat = (interactive && !wantFullRes && !reuseSettledProxyForInteractive) ? interactiveLongEdge : previewLongEdge
        let shouldDeferHeavy = allowProgressiveFastPass
            && !interactive && !wantFullRes && !cropMode
            && previewFrame?.key.photoID != photoID
            && Engine.hasHeavyColdNeuralOps(
                source: source,
                longEdge: longEdge,
                fullResolution: false,
                params: parameters,
                resolvedAuto: resolvedAuto
            )
        let depthVis = showDepthOverlay && !cropMode
        let sp = cropMode ? SoftProofConfig() : softProof
        let spTag = sp.enabled ? "|sp:\(sp.profileID):\(sp.intent.rawValue):\(sp.simulatePaperAndInk ? 1 : 0):\(sp.gamutWarning ? 1 : 0)" : ""
        let screenHeadroom = Double(NSScreen.main?.maximumExtendedDynamicRangeColorComponentValue ?? 1.0)
        let peakNits = edrEnabled ? min(max(screenHeadroom * 100.0, 100.0), 1600.0) : 100.0
        let edrTag = parameters.colorScience == .sceneOpenDRT ? "|drt:\(Int(peakNits.rounded()))" : ""
        let suffix = (depthVis ? "|depthVis" : "") + spTag + edrTag
        let fallback = (interactive && previewFrame?.key.photoID == photoID) ? previewFrame?.image : nil
        previewQueue.submit(PreviewRequest(
            photoID: photoID,
            revision: rev,
            purpose: cropMode ? .cropReference : .edited,
            fingerprintSuffix: suffix,
            source: source,
            params: parameters,
            url: current?.url,
            fullResolution: wantFullRes,
            isInteractiveDraft: interactive,
            cropMode: cropMode,
            longEdge: longEdge,
            overlayMask: mask,
            split: splitComparison,
            fallbackImage: fallback,
            showDepthOverlay: depthVis,
            softProof: sp,
            edrPeakNits: peakNits,
            deferHeavyNeuralOps: shouldDeferHeavy
        ))
        if interactive {
            interactiveSettleTask?.cancel()
            interactiveSettleTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 140_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self, !Task.isCancelled, let src = self.source else { return }
                    guard self.lastSubmittedInteractive || self.previewFrame?.isInteractiveDraft == true else { return }
                    var previewParams = self.cropMode ? (self.presetPreviewParams ?? self.params).cropNeutral : (self.presetPreviewParams ?? self.params)
                    if self.lensCompare && !self.cropMode { previewParams.lensCorrection = nil }
                    self.submitPreview(
                        source: src,
                        parameters: previewParams,
                        mask: self.showMaskOverlay && !self.cropMode ? self.selectedMask : nil,
                        forceSettled: true
                    )
                }
            }
        } else {
            interactiveSettleTask?.cancel()
            interactiveSettleTask = nil
        }
    }
    nonisolated private static func makePreview(_ request: PreviewRequest,
                                            shouldCancel: (@Sendable () -> Bool)? = nil) -> (edited:PreviewFrame,before:PreviewFrame?)? {
        if shouldCancel?() == true { return nil }
        let src = request.source, p = request.params
        let (base, scale) = Engine.materializedSource(src, longEdge: request.longEdge, fullResolution: request.fullResolution)
        if shouldCancel?() == true { return nil }
        var disparity: CIImage?
        if !request.cropMode, (p.bokehAmount > 0 || request.showDepthOverlay),
           !p.masks.contains(where: { $0.kind == .depth && $0.enabled }), let url = request.url {
            disparity = Engine.disparityBokehMask(for: url, target: base.extent)
        }
        let resolved = Engine.resolvedPerspective(src, p)
        let guidesSig = p.uprightGuides.map {
            String(format: "%.3f,%.3f-%.3f,%.3f", $0.x0, $0.y0, $0.x1, $0.y1)
        }.joined(separator: ";")
        let photoCacheID = "\(request.photoID.uuidString)|\(p.rotation)|\(p.flipped ? 1 : 0)|\(String(format: "%.3f", p.straighten))|\(String(format: "%.3f,%.3f,%.3f,%.3f", p.cropX, p.cropY, p.cropW, p.cropH))|\(p.perspectiveAuto ? 1 : 0)|\(p.perspectiveV)|\(p.perspectiveH)|\(guidesSig)"
        var mask: CIImage?
        var out: CIImage
        var sdrForCG: CIImage
        if p.colorScience == .sceneOpenDRT && MetalEngine.shared.isAvailable {
            let sceneOut = Engine.render(base, p, disparityMask: disparity, selectedMask: request.overlayMask,
                                         resolvedAuto: resolved, bypassDRT: true,
                                         interactiveDraft: request.isInteractiveDraft,
                                         deferHeavyNeuralOps: request.deferHeavyNeuralOps,
                                         photoCacheID: photoCacheID,
                                         shouldCancel: shouldCancel) { mask = $0 }
            if shouldCancel?() == true { return nil }
            let sdrMapped = MetalOpenDRTKernel.apply(sceneOut, params: p, targetPeakNits: 100.0)
            if request.showDepthOverlay || (request.softProof.enabled && !request.cropMode) {
                out = sdrMapped
                sdrForCG = sdrMapped
            } else {
                out = request.edrPeakNits > 105.0
                    ? MetalOpenDRTKernel.apply(sceneOut, params: p, targetPeakNits: request.edrPeakNits)
                    : sdrMapped
                sdrForCG = sdrMapped
            }
        } else {
            out = Engine.render(base, p, disparityMask: disparity, selectedMask: request.overlayMask,
                                resolvedAuto: resolved,
                                interactiveDraft: request.isInteractiveDraft,
                                deferHeavyNeuralOps: request.deferHeavyNeuralOps,
                                photoCacheID: photoCacheID,
                                shouldCancel: shouldCancel) { mask = $0 }
            if shouldCancel?() == true { return nil }
            sdrForCG = out
        }
        if request.showDepthOverlay && !request.cropMode {
            out = Engine.applyDepthVisualization(out, p, disparityMask: disparity)
            sdrForCG = out
        }
        if request.softProof.enabled && !request.cropMode {
            out = SoftProofEngine.apply(out, config: request.softProof)
            sdrForCG = out
        }
        if shouldCancel?() == true { return nil }
        let baked = MetalEngine.shared.bakeToTextureCIImage(out, extent: out.extent,
                                                              waitUntilCompleted: request.isInteractiveDraft,
                                                              preferHalfFloat: request.isInteractiveDraft)
        if shouldCancel?() == true { return nil }
        let gpuImage = baked ?? out
        let sdrBaked = (sdrForCG === out)
            ? gpuImage
            : (MetalEngine.shared.bakeToTextureCIImage(sdrForCG, extent: sdrForCG.extent,
                                                       waitUntilCompleted: request.isInteractiveDraft,
                                                       preferHalfFloat: request.isInteractiveDraft) ?? sdrForCG)
        let image: CGImage
        let histogram: PreviewFrame.Histogram
        if request.isInteractiveDraft,
           baked != nil,
           MetalEngine.shared.isAvailable,
           !request.split,
           let reuseCG = request.fallbackImage,
           reuseCG.width > 0, reuseCG.height > 0,
           abs(CGFloat(reuseCG.width) / CGFloat(reuseCG.height) - out.extent.width / max(out.extent.height, 1)) < 0.003,
           (!request.fullResolution || (reuseCG.width == Int(out.extent.width.rounded()) && reuseCG.height == Int(out.extent.height.rounded()))) {
            image = reuseCG
            histogram = Engine.fastInteractiveHistogram(sdrBaked)
        } else {
            guard let cg = Engine.ctx.createCGImage(sdrBaked, from: sdrForCG.extent, format: .RGBA8,
                                                    colorSpace: Engine.srgb) else { return nil }
            image = cg
            // 非交互高精度帧保持对实际显示像素求直方图，确保与外部基准测试逐 bin 一致。
            histogram = request.isInteractiveDraft
                ? Engine.fastInteractiveHistogram(sdrBaked)
                : Engine.histogram(CIImage(cgImage: cg))
        }
        if shouldCancel?() == true { return nil }
        let maskCG = mask.flatMap { Engine.maskOverlayImage($0, extent: out.extent) }
        let key = PreviewFrameKey(
            photoID: request.photoID,
            revision: request.revision,
            purpose: request.purpose,
            paramsFingerprint: PreviewFrame.fingerprint(p) + request.fingerprintSuffix
        )
        let edited = PreviewFrame(
            key: key, image: image, mask: maskCG, maskID: request.overlayMask,
            histogram: histogram, renderExtent: out.extent,
            editedExtent: out.extent.applying(CGAffineTransform(scaleX: 1 / scale, y: 1 / scale)),
            proxyScale: scale, fullResolution: request.fullResolution || scale == 1,
            metalImage: gpuImage,
            isInteractiveDraft: request.isInteractiveDraft
        )
        var before: PreviewFrame?
        if request.split, !request.cropMode {
            var geometry = EditGroup.applying(p, to: EditParams(), groups: [.geometry])
            geometry.lensCorrection = p.lensCorrection // Split comparison keeps lens geometry aligned.
            geometry.colorScience = p.colorScience
            let neutral = Engine.render(base, geometry, resolvedAuto: resolved, targetPeakNits: 100.0, useStageCache: false)
            let bakedBefore = MetalEngine.shared.bakeToTextureCIImage(neutral, extent: out.extent) ?? neutral
            if let bitmap = Engine.ctx.createCGImage(bakedBefore, from: out.extent, format: .RGBA8, colorSpace: Engine.srgb) {
                before = PreviewFrame(
                    key: PreviewFrameKey(photoID: request.photoID, revision: request.revision, purpose: .beforeGeometry, paramsFingerprint: key.paramsFingerprint),
                    image: bitmap, mask: nil, maskID: nil, histogram: ([], [], [], []),
                    renderExtent: out.extent, editedExtent: edited.editedExtent,
                    proxyScale: scale, fullResolution: edited.fullResolution
                )
            }
        }
        return (edited, before)
    }

    func refreshBefore() {
        guard let src = source, let photoID = current?.id else { return }
        let needFull = fullResPreview || oneToOne
        if beforeFrame?.key.photoID == photoID, !needFull || beforeFrame?.fullResolution == true { return }
        previewRevision &+= 1
        let key = PreviewFrameKey(photoID: photoID, revision: previewRevision, purpose: .beforeOriginal, paramsFingerprint: "original")
        expectedBefore = key
        beforeQueue.submit(BeforeRequest(source: src, key: key, fullResolution: needFull))
    }

    // MARK: - 蒙版
    func resetCanvasTools() {
        whiteBalancePicker = false; pointColorPicker = false; bokehFocusPicker = false
        retouchActive = false; guidedUprightActive = false; straightenLineToolActive = false
        showBefore = false; splitComparison = false
        if maskDrawingKind != nil { cancelMaskDrawing() }
    }

    func startMaskDrawing(_ kind: MaskKind, replacing id: UUID? = nil) {
        guard source != nil, !syncRunning, kind == .linear || kind == .radial else { return }
        NSApp?.keyWindow?.makeFirstResponder(nil)
        resetCanvasTools()
        selectedMask = id
        if cropSession != nil { cancelCrop() }
        cropMode = false
        splitComparison = false
        showBefore = false
        whiteBalancePicker = false
        maskTool = .position
        maskDrawingTarget = id
        maskDrawingKind = kind
        maskDraft = nil
        showMaskOverlay = true
        status = "在画布上拖动绘制\(kind.label)，松手确认；Esc 取消"
    }

    func cancelMaskDrawing() {
        let hadDraft = maskDraft != nil
        maskDrawingKind = nil
        maskDrawingTarget = nil
        maskDraft = nil
        if hadDraft { previewQueue.invalidate(); render() }
    }

    func updateMaskDraft(_ draft: Mask) {
        guard maskDrawingKind != nil else { return }
        maskDraft = draft
        renderDraft(draft)
    }

    private func renderDraft(_ draft: Mask) {
        guard let source else { return }
        var draftParams = params
        if let index = draftParams.masks.firstIndex(where: { $0.id == draft.id }) {
            draftParams.masks[index] = draft
        } else {
            draftParams.masks.append(draft)
        }
        previewing = true
        submitPreview(source: source, parameters: draftParams, mask: showMaskOverlay ? draft.id : nil)
    }

    func finishMaskDrawing() {
        guard let draft = maskDraft, maskDrawingKind != nil else { cancelMaskDrawing(); return }
        var next = params
        if let id = maskDrawingTarget, let index = next.masks.firstIndex(where: { $0.id == id }) {
            next.masks[index] = draft
        } else {
            next.masks.append(draft)
        }
        cancelMaskDrawing()
        commit(next)
        selectedMask = draft.id
        maskTool = .position
        status = "已绘制\(draft.kind.label)；拖中心移动，拖边界缩放，拖旋转柄改变方向"
    }

    func duplicateMask(_ id: UUID) {
        guard let original = params.masks.first(where: { $0.id == id }) else { return }
        var copy = original
        copy.id = UUID()
        copy.name += " 副本"
        var next = params
        next.masks.append(copy)
        commit(next)
        selectedMask = copy.id
        maskTool = .position
    }

    func createMask(_ kind: MaskKind) {
        parameterEdits.finishCurrent()
        NSApp?.keyWindow?.makeFirstResponder(nil)
        if cropSession != nil { finishCrop() }
        resetCanvasTools()
        inspectorUI.category = .masks; workspaceSession?.inspectorVisible = true
        if kind == .linear || kind == .radial { startMaskDrawing(kind) }
        else { addMask(kind); showMaskOverlay = true }
    }
    func activateBrush() {
        parameterEdits.finishCurrent()
        NSApp?.keyWindow?.makeFirstResponder(nil)
        if cropSession != nil { finishCrop() }
        resetCanvasTools()
        inspectorUI.category = .masks; workspaceSession?.inspectorVisible = true
        if selectedMask == nil || !params.masks.contains(where: { $0.id == selectedMask }) { addMask(.brush) }
        maskTool = .paint; showMaskOverlay = true
        status = "在照片上拖动添加选区；一次拖动一笔，Esc 取消当前笔画"
    }
    func renameMask(_ id:UUID,name:String) {
        let name = name.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !name.isEmpty, var mask = params.masks.first(where:{$0.id == id}) else { return }
        mask.name = String(name.prefix(120)); updateMask(mask)
    }
    func addMask(_ kind: MaskKind) {
        var m = Mask()
        m.kind = kind
        m.name = kind.label
        var p = params
        p.masks.append(m)
        selectedMask = m.id
        maskTool = .position
        commit(p)
    }
    func updateMask(_ m: Mask) {
        var p = params
        if let i = p.masks.firstIndex(where: { $0.id == m.id }) { p.masks[i] = m }
        commit(p)
    }
    /// 拖动过程中的高频更新：只渲染，不进历史栈（否则拖一下就刷爆撤销栈）
    func updateMaskLive(_ m: Mask) {
        var p = params
        if let i = p.masks.firstIndex(where: { $0.id == m.id }) { p.masks[i] = m }
        params = p
        render()
    }
    func removeMask(_ id: UUID) {
        var p = params
        p.masks.removeAll { $0.id == id }
        if selectedMask == id { selectedMask = nil }
        commit(p)
    }

    func updateMaskComponent(maskID: UUID, component: MaskComponent) {
        var p = params
        guard let mIdx = p.masks.firstIndex(where: { $0.id == maskID }),
              let cIdx = p.masks[mIdx].components.firstIndex(where: { $0.id == component.id }) else { return }
        p.masks[mIdx].components[cIdx] = component
        MaskEngine.invalidateCache(for: component.id)
        commit(p)
    }

    func updateMaskComponentLive(maskID: UUID, component: MaskComponent) {
        var p = params
        guard let mIdx = p.masks.firstIndex(where: { $0.id == maskID }),
              let cIdx = p.masks[mIdx].components.firstIndex(where: { $0.id == component.id }) else { return }
        p.masks[mIdx].components[cIdx] = component
        MaskEngine.invalidateCache(for: component.id)
        params = p
        render()
    }

    func recomputeMaskComponent(maskID: UUID, componentID: UUID) {
        MaskEngine.invalidateCache(for: componentID)
        previewQueue.invalidate()
        render()
    }

    // MARK: - 预设
    var presetsURL: URL {
        #if PHOS_QA
        return QAWorkspace.presetsURL
        #else
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Phos/presets.json")
        #endif
    }

    /// 读取新目录；首次改名时兼容旧版预设目录。
    private var legacyPresetsURL: URL {
        presetsURL.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("RawForge/presets.json")
    }

    func loadPresets() -> [Preset] {
        #if PHOS_QA
        let urls = [presetsURL]
        #else
        let urls = [presetsURL, legacyPresetsURL]
        #endif
        for url in urls {
            guard let d = try? Data(contentsOf: url),
                  let ps = try? JSONDecoder().decode([Preset].self, from: d) else { continue }
            return ps
        }
        return defaultPresets
    }

    @discardableResult
    func savePresets(_ ps: [Preset]) -> Bool {
        let fm = FileManager.default
        let dir = presetsURL.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try enc.encode(ps)
            try data.write(to: presetsURL, options: .atomic)
            return true
        } catch {
            workflowError = "预设保存失败：\n\(error.localizedDescription)"
            return false
        }
    }
    var exportPresetsURL: URL {
        #if PHOS_QA
        return QAWorkspace.presetsURL.deletingLastPathComponent().appendingPathComponent("export_presets.json")
        #else
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Phos/export_presets.json")
        #endif
    }

    func loadExportPresets() -> [ExportPreset] {
        if let d = try? Data(contentsOf: exportPresetsURL),
           let custom = try? JSONDecoder().decode([ExportPreset].self, from: d) {
            return ExportPreset.builtins + custom.filter { !$0.builtin }
        }
        return ExportPreset.builtins
    }

    @discardableResult
    func saveExportPresets(_ presets: [ExportPreset]) -> Bool {
        let fm = FileManager.default
        let dir = exportPresetsURL.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            let custom = presets.filter { !$0.builtin }
            let data = try enc.encode(custom)
            try data.write(to: exportPresetsURL, options: .atomic)
            return true
        } catch {
            workflowError = "导出预设保存失败：\n\(error.localizedDescription)"
            return false
        }
    }

    let defaultPresets: [Preset] = {
        var a = EditParams(); a.contrast = 12; a.clarity = 15; a.vibrance = 12
        var b = EditParams(); b.mono = true; b.contrast = 18; b.clarity = 20
        var c = EditParams(); c.shadows = 35; c.blacks = -10; c.clarity = 10
        return [Preset(name: "通透", params: a, builtin: true),
                Preset(name: "黑白", params: b, builtin: true),
                Preset(name: "提亮暗部", params: c, builtin: true)]
    }()

    // MARK: - 多重曝光合成
    /// 全分辨率合成多个曝光帧，写成 16 位 TIFF 落盘，并插进浏览器里以便继续调色
    func mergeExposures(_ urls: [URL]) async {
        guard urls.count >= 2 else {
            status = "至少选 2 张才能合成（现在 \(urls.count) 张）"
            return
        }
        mergeRunning = true
        mergeProgress = "解码 \(urls.count) 张…"
        let mode = mergeMode
        // 降噪模式必须对齐；其余按开关
        let doAlign = alignEnabled || mode == .denoise
        let am = alignMethod
        let panoProj = panoramaProjection
        let panoCrop = panoramaAutoCrop

        let dest: (url: URL, dropped: Int, used: Int)? = await Task.detached(priority: .userInitiated) {
            if mode == .panorama {
                guard let res = PanoramaEngine.stitch(
                    urls: urls,
                    projection: panoProj,
                    autoCrop: panoCrop,
                    progress: { msg in
                        Task { @MainActor in self.mergeProgress = msg }
                    }
                ) else { return nil }
                let first = urls[0].deletingPathExtension()
                let out = first.deletingLastPathComponent()
                    .appendingPathComponent(first.lastPathComponent + "_全景.tif")
                do { try Engine.write16(res.image, to: out) } catch { return nil }
                return (out, res.droppedFrames, res.usedFrames)
            }
            var frames: [CIImage] = []
            for u in urls {
                autoreleasepool {
                    if let ci = Engine.decode(u) { frames.append(ci) }
                }
            }
            var dropped = 0
            if doAlign {
                await MainActor.run { self.mergeProgress = "对齐帧（Vision 注册 + 质量门）…" }
                let outcome = Engine.alignFrames(frames, method: am, threshold: 0.7)
                frames = outcome.frames
                dropped = outcome.dropped
            }
            guard frames.count >= 2 else { return nil }
            let frameCount = frames.count
            await MainActor.run { self.mergeProgress = "融合 \(frameCount) 帧…" }
            guard let merged = Engine.fuse(frames, mode: mode) else { return nil }
            let first = urls[0].deletingPathExtension()
            let out = first.deletingLastPathComponent()
                .appendingPathComponent(first.lastPathComponent + "_合成.tif")
            do { try Engine.write16(merged, to: out) } catch { return nil }
            return (out, dropped, frames.count)
        }.value

        guard let dest else {
            mergeRunning = false
            mergeProgress = ""
            status = "合成失败：对齐质量门后有效帧不足，或解码/写盘出错"
            return
        }

        // 结果若在当前文件夹里，插进列表并选中
        if let f = folder, dest.url.deletingLastPathComponent().standardizedFileURL == f.standardizedFileURL {
            let previousID = current?.id
            var it = PhotoItem(url: dest.url)
            if let sc = SidecarStore.load(for: dest.url) { it.rating = sc.rating; it.picked = sc.picked }
            items.append(it)
            items.sort { $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending }
            currentIndex = items.firstIndex(where: { $0.id == previousID }) ?? -1
            sourceCache[dest.url] = nil
            if let idx = items.firstIndex(where: { $0.url == dest.url }) {
                select(idx)
                let u = dest.url
                let id = items[idx].id
                let cg = await Task.detached { Self.thumb(for: u) }.value
                if let cg, let index = items.firstIndex(where: { $0.id == id }) { items[index].thumb = cg }
            }
        }
        mergeRunning = false
        mergeProgress = ""
        showMerge = false
        if dest.dropped > 0 {
            status = "已合成 \(dest.used) 张（剔除 \(dest.dropped) 张对齐不合格）→ \(dest.url.lastPathComponent)"
        } else {
            status = "已合成 \(dest.used) 张 → \(dest.url.lastPathComponent)"
        }
    }

    func mergePicked() async {
        let picked = items.filter { $0.picked }.map { $0.url }
        guard picked.count >= 2 else {
            status = "请先在浏览器里标记至少 2 张（右下「标记」按钮）"
            return
        }
        await mergeExposures(picked)
    }

    // MARK: - 导出
    func exportCurrent(to url: URL) {
        startExport(to: url, foreground: nil)
    }

    /// 主体抠图导出：渲染整图 → 用「主体抠图」蒙版做 alpha → 透明背景落盘（PNG/TIFF）
    func exportCutout(to url: URL) {
        guard let fm = params.masks.first(where: { $0.kind == .foreground && $0.enabled })
        else {
            status = "没有可用的「主体抠图」蒙版，先在局部调整里新建一个"
            return
        }
        startExport(to: url, foreground: fm)
    }

    private func startExport(to url: URL, foreground: Mask?) {
        guard let src = source, !jobRunning else { return }
        if tutorialActive && !tutorialStepCompareDone { tutorialStepCompareDone = true }
        let sourceURL = current?.url
        let destination = url.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
        if FileManager.default.fileExists(atPath: url.path),
           items.contains(where: { $0.url.resolvingSymlinksInPath().standardizedFileURL.path.lowercased() == destination }) {
            workflowError = "导出目标与图库中的照片重名，请另选文件名或目录。"
            return
        }
        let parameters = params, settings = exportSettings
        let cancellation = WorkspaceCancellation(); jobCancellation = cancellation; jobFailures = []
        exportRunning = true
        status = "正在导出 \(url.lastPathComponent)…"
        Task {
            let error: String? = await Task.detached(priority: .userInitiated) {
                autoreleasepool {
                    defer { MetalEngine.shared.clearTexturePool() }
                    var rendered: CIImage
                    var sdrBase: CIImage? = nil
                    if parameters.colorScience == .sceneOpenDRT && settings.exportHDR && MetalEngine.shared.isAvailable {
                        let sceneOut = Engine.render(src, parameters, forExport: true, bypassDRT: true, useStageCache: false)
                        var hdr = MetalOpenDRTKernel.apply(sceneOut, params: parameters,
                                                           targetPeakNits: max(parameters.drtPeakNits, 400.0))
                        var sdr = MetalOpenDRTKernel.apply(sceneOut, params: parameters, targetPeakNits: 100.0)
                        if parameters.superResolution {
                            hdr = NeuralDenoiseEngine.applySuperResolution(hdr)
                            sdr = NeuralDenoiseEngine.applySuperResolution(sdr)
                        }
                        rendered = hdr
                        sdrBase = sdr
                    } else {
                        rendered = Engine.render(src, parameters, forExport: true, targetPeakNits: 100.0, useStageCache: false)
                    }
                    if let foreground {
                        guard let mask = Engine.maskImage(for: foreground, extent: rendered.extent,
                                                          analyzed: rendered) else {
                            return "抠图蒙版计算失败"
                        }
                        let alphaMask = mask.applyingFilter("CIColorMatrix", parameters: [
                            "inputRVector": CIVector(x: 1, y: 0, z: 0, w: 0),
                            "inputGVector": CIVector(x: 0, y: 1, z: 0, w: 0),
                            "inputBVector": CIVector(x: 0, y: 0, z: 1, w: 0),
                            "inputAVector": CIVector(x: 1, y: 0, z: 0, w: 0)
                        ])
                        let transparent = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0))
                            .cropped(to: rendered.extent)
                        rendered = rendered.applyingFilter("CIBlendWithAlphaMask", parameters: [
                            kCIInputBackgroundImageKey: transparent, kCIInputMaskImageKey: alphaMask
                        ])
                        if let sdr = sdrBase {
                            sdrBase = sdr.applyingFilter("CIBlendWithAlphaMask", parameters: [
                                kCIInputBackgroundImageKey: transparent, kCIInputMaskImageKey: alphaMask
                            ])
                        }
                    }
                    do {
                        if cancellation.cancelled { return "已取消" }
                        let staging = url.deletingLastPathComponent().appendingPathComponent(".phos-export-"+UUID().uuidString+"."+settings.format)
                        defer { try? FileManager.default.removeItem(at:staging) }
                        try Engine.write(rendered, to: staging, settings: settings, sourceURL: sourceURL, sdrBaseImage: sdrBase)
                        if cancellation.cancelled { return "已取消" }
                        if FileManager.default.fileExists(atPath:url.path) { _ = try FileManager.default.replaceItemAt(url,withItemAt:staging) }
                        else { try FileManager.default.moveItem(at:staging,to:url) }
                        return nil
                    } catch {
                        return error.localizedDescription
                    }
                }
            }.value
            exportRunning = false; jobCancellation = nil
            if cancellation.cancelled { status = "导出已取消"; return }
            if let error { jobFailures = [error]; workflowError = "导出失败，可重试：\(error)" }
            status = error.map { "导出失败：\($0)" } ?? "已导出 \(url.lastPathComponent)"
        }
    }

    func batchExport(to dir: URL, onlyPicked: Bool) async {
        await batchExport(to: dir, scope: onlyPicked ? .picked : .all)
    }

    func batchExport(to dir: URL, scope: BatchExportScope) async {
        guard !(exportRunning || batchRunning || syncRunning) else { return }
        let list = exportItems(for: scope)
        await batchExport(items: list, to: dir, settings: exportSettings)
    }

    /// Resolve unique batch export URLs before dispatching concurrent writes so same-stem sources do not overwrite each other.
    nonisolated static func resolveBatchExportDestinations(for list: [PhotoItem], in dir: URL, format: String) -> [URL] {
        var groupCount: [String: Int] = [:]
        var distinctExts: [String: Set<String>] = [:]
        var parts: [(baseName: String, lowerKey: String, srcExt: String)] = []
        parts.reserveCapacity(list.count)

        for it in list {
            let stem = it.url.deletingPathExtension().lastPathComponent
            let vcSuffix = it.virtualCopyName.map { "_\($0.replacingOccurrences(of: "/", with: "-"))" } ?? ""
            let baseName = stem + vcSuffix
            let lowerKey = baseName.lowercased()
            let srcExt = it.url.pathExtension.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            groupCount[lowerKey, default: 0] += 1
            if !srcExt.isEmpty {
                distinctExts[lowerKey, default: []].insert(srcExt)
            }
            parts.append((baseName: baseName, lowerKey: lowerKey, srcExt: srcExt))
        }

        let extPart = format.isEmpty ? "" : ".\(format)"
        let existingNames = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        var usedLower = Set(existingNames.map { $0.lowercased() })
        var result: [URL] = []
        result.reserveCapacity(list.count)

        for entry in parts {
            let hasMultiExtConflict = (groupCount[entry.lowerKey, default: 0] >= 2)
                && ((distinctExts[entry.lowerKey]?.count ?? 0) >= 2)
                && !entry.srcExt.isEmpty
            let candidate = hasMultiExtConflict ? "\(entry.baseName)_\(entry.srcExt)" : entry.baseName

            var finalFileName = "\(candidate)\(extPart)"
            if !usedLower.insert(finalFileName.lowercased()).inserted {
                var n = 2
                while true {
                    let alt = "\(candidate)-\(n)\(extPart)"
                    if usedLower.insert(alt.lowercased()).inserted {
                        finalFileName = alt
                        break
                    }
                    n += 1
                }
            }
            result.append(dir.appendingPathComponent(finalFileName))
        }
        return result
    }

    nonisolated static func batchExportConcurrency(
        for settings: ExportSettings,
        physicalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory
    ) -> Int {
        if settings.exportHDR || (settings.format.lowercased() == "tiff" && settings.tiffBitDepth >= 16) {
            return 1
        }
        if settings.maxLongEdge == 0 || settings.maxLongEdge > 2560 {
            return physicalMemoryBytes < 24 * 1024 * 1024 * 1024 ? 1 : 2
        }
        return 3
    }

    func batchExport(items list: [PhotoItem], to dir: URL, settings: ExportSettings, labelPrefix: String? = nil) async {
        guard !(exportRunning || batchRunning || syncRunning) else { return }
        guard !list.isEmpty else {
            status = "没有符合条件的照片可导出"
            return
        }
        guard saveCurrent() else { return }
        let destinations = Self.resolveBatchExportDestinations(for: list, in: dir, format: settings.format)
        let cancellation = WorkspaceCancellation(); jobCancellation = cancellation; jobFailures = []
        batchRunning = true
        if Engine.isHighMemoryExport(settings) {
            Engine.clearRenderCaches(keepProxySources: false)
        }
        defer {
            batchRunning = false
            jobCancellation = nil
            batchTask = nil
            MetalEngine.shared.purgeGPUCaches()
        }
        batchProgress = 0
        let prefix = labelPrefix ?? "批量导出"
        let concurrency = Self.batchExportConcurrency(for: settings)
        var nextIndex = 0
        var completed = 0
        var failed = 0

        await withTaskGroup(of: (String, String?).self) { group in
            func enqueueNext() {
                guard nextIndex < list.count, !Task.isCancelled, !cancellation.cancelled else { return }
                let idx = nextIndex
                let it = list[idx]
                let dest = destinations[idx]
                nextIndex += 1
                let vcID = it.virtualCopyID
                let label = it.displayName
                group.addTask(priority: .userInitiated) {
                    let error = Self.exportBatchItem(it.url, virtualCopyID: vcID, to: dest, settings: settings, cancellation: cancellation)
                    return (label, error)
                }
            }
            for _ in 0..<min(concurrency, list.count) { enqueueNext() }
            for await (label, error) in group {
                completed += 1
                if let error, error != "已取消" {
                    failed += 1
                    jobFailures.append(label + "：" + error)
                }
                batchProgress = Double(completed) / Double(max(list.count, 1))
                status = "\(prefix) \(completed)/\(list.count) 张"
                if cancellation.cancelled || Task.isCancelled { break }
                enqueueNext()
            }
        }
        if cancellation.cancelled || Task.isCancelled {
            status = "\(prefix)已取消，已处理 \(completed)/\(list.count) 张"
            return
        }
        if !jobFailures.isEmpty { workflowError = "以下照片导出失败，可重试：\n"+jobFailures.joined(separator:"\n") }
        status = failed == 0
            ? "\(prefix)完成：\(list.count) 张"
            : "\(prefix)完成：成功 \(list.count - failed) 张，失败 \(failed) 张"
    }

    func targetPhotoIDs(forAnchor anchorID: UUID) -> [UUID] {
        if selectedPhotos.contains(anchorID) {
            let ordered = items.filter { selectedPhotos.contains($0.id) }.map(\.id)
            if !ordered.isEmpty { return ordered }
        }
        if items.contains(where: { $0.id == anchorID }) {
            return [anchorID]
        }
        return []
    }

    func startQuickExport(preset: ExportPreset, photoIDs: [UUID], to directory: URL) {
        guard !(exportRunning || batchRunning || syncRunning) else { return }
        let idSet = Set(photoIDs)
        let targetList = items.filter { idSet.contains($0.id) }
        guard !targetList.isEmpty else { return }
        batchTask = Task { [weak self] in
            await self?.batchExport(items: targetList, to: directory, settings: preset.settings, labelPrefix: "「\(preset.name)」导出")
        }
    }

    func promptAndQuickExport(preset: ExportPreset, anchorPhotoID: UUID) {
        guard !(exportRunning || batchRunning || syncRunning) else { return }
        let ids = targetPhotoIDs(forAnchor: anchorPhotoID)
        guard !ids.isEmpty else { return }
        let savedPath = UserDefaults.standard.string(forKey: "phos.quickExport.lastFolder.v1")
        let initialDir = savedPath.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? folder
        let panel = WorkspaceWindowModel.makeFolderPanel(directory: initialDir, canCreateDirectories: true)
        panel.prompt = L10n.tr("导出到此文件夹")
        panel.message = "\(L10n.tr("使用预设"))「\(preset.name)」\(L10n.tr("导出")) \(ids.count) \(L10n.tr("张"))"
        if panel.runModal() == .OK, let dir = panel.url {
            UserDefaults.standard.set(dir.standardizedFileURL.path, forKey: "phos.quickExport.lastFolder.v1")
            startQuickExport(preset: preset, photoIDs: ids, to: dir)
        }
    }

    func promptAndCopyToFolder(anchorPhotoID: UUID) {
        guard !syncRunning else { return }
        let ids = Set(targetPhotoIDs(forAnchor: anchorPhotoID))
        let targetItems = items.filter { ids.contains($0.id) && !$0.isVirtualCopy }
        guard !targetItems.isEmpty else { return }
        let panel = WorkspaceWindowModel.makeFolderPanel(directory: folder, canCreateDirectories: true)
        panel.prompt = L10n.tr("复制到此文件夹")
        if panel.runModal() == .OK, let dir = panel.url {
            _ = runOrganizeGrouped(
                items: targetItems,
                to: dir,
                grouping: .flat,
                operation: .copy,
                conflictPolicy: .autoNumber,
                includeSidecars: true
            )
        }
    }

    func revealInFinder(anchorPhotoID: UUID) {
        let ids = Set(targetPhotoIDs(forAnchor: anchorPhotoID))
        var seen = Set<String>()
        let urls: [URL] = items.compactMap { it in
            guard ids.contains(it.id) else { return nil }
            let std = it.url.standardizedFileURL
            guard seen.insert(std.path).inserted else { return nil }
            return it.url
        }
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    nonisolated private static func exportBatchItem(_ url: URL, virtualCopyID: UUID? = nil, to dest: URL,
                                                 settings: ExportSettings, cancellation: WorkspaceCancellation) -> String? {
        autoreleasepool {
            guard !cancellation.cancelled else { return "已取消" }
            let isHighMemoryExport = Engine.isHighMemoryExport(settings)
            defer {
                if isHighMemoryExport {
                    MetalEngine.shared.clearTexturePool()
                }
            }
            do {
                let sidecar = try SidecarStore.read(for: url)
                let params: EditParams
                if let vcID = virtualCopyID, let vc = sidecar?.virtualCopies.first(where: { $0.id == vcID }) {
                    params = vc.params
                } else if virtualCopyID != nil {
                    throw CocoaError(.fileReadNoSuchFile)
                } else {
                    params = sidecar?.params ?? XMPSidecar.read(for: url)?.params ?? EditParams()
                }
                let useCamSpace = params.rawDecoderMode == .libRaw && LibRawEngine.shared.isAvailable
                    && (DCPProfileEngine.loadProfile(id: params.cameraProfileName)?.hasCameraMatrix == true)
                let sceneLin = params.colorScience == .sceneOpenDRT
                guard let src = Engine.decode(url, rawEmbeddedLensCorrection: params.rawEmbeddedLensCorrection,
                                              rawDecoderMode: params.rawDecoderMode,
                                              libRawHighlightMode: params.libRawHighlightMode,
                                              useCameraSpace: useCamSpace,
                                              sceneLinear: sceneLin,
                                              neutralTone: params.lrCompatibleTone) else {
                    return "无法解码"
                }
                let rendered: CIImage
                var sdrBase: CIImage? = nil
                if sceneLin && settings.exportHDR && MetalEngine.shared.isAvailable {
                    let sceneOut = Engine.render(src, params, forExport: true, bypassDRT: true, useStageCache: false)
                    var hdr = MetalOpenDRTKernel.apply(sceneOut, params: params, targetPeakNits: max(params.drtPeakNits, 400.0))
                    var sdr = MetalOpenDRTKernel.apply(sceneOut, params: params, targetPeakNits: 100.0)
                    if params.superResolution {
                        hdr = NeuralDenoiseEngine.applySuperResolution(hdr)
                        sdr = NeuralDenoiseEngine.applySuperResolution(sdr)
                    }
                    rendered = hdr
                    sdrBase = sdr
                } else {
                    rendered = Engine.render(src, params, forExport: true, targetPeakNits: 100.0, useStageCache: false)
                }
                if cancellation.cancelled { return "已取消" }
                let staging = dest.deletingLastPathComponent().appendingPathComponent(".phos-batch-"+UUID().uuidString+"."+settings.format)
                defer { try? FileManager.default.removeItem(at:staging) }
                try Engine.write(rendered, to: staging, settings: settings, sourceURL: url, sdrBaseImage: sdrBase)
                if cancellation.cancelled { return "已取消" }
                // A file arriving after planning must never be replaced.
                try FileManager.default.moveItem(at: staging, to: dest)
                return nil
            } catch {
                return error.localizedDescription
            }
        }
    }

    // MARK: - 邻张静默预解码 / 选片轻量预览预热 / 虚拟副本 / XMP / 参考图 / 点颜色 / 修复污点
    private func prefetchFastCullNeighbors() {
        #if !PHOS_TESTING
        fastCullPrefetchTask?.cancel()
        fastCullPrefetchTask = nil
        guard !items.isEmpty else { return }
        let visible = visiblePhotoIndices
        guard !visible.isEmpty else { return }
        let pos = visible.firstIndex(of: currentIndex) ?? 0
        let offsets = [1, 2, 3, 4, -1, -2]
        var targetURLs: [URL] = []
        var seen = Set<URL>()
        if let curURL = current?.url { seen.insert(curURL) }
        for off in offsets {
            let idx = pos + off
            guard visible.indices.contains(idx) else { continue }
            let itemIdx = visible[idx]
            guard items.indices.contains(itemIdx) else { continue }
            let url = items[itemIdx].url
            if fastCullCache[url] == nil && seen.insert(url).inserted {
                targetURLs.append(url)
            }
        }
        guard !targetURLs.isEmpty else { return }
        fastCullPrefetchTask = Task.detached(priority: .utility) { [weak self] in
            await withTaskGroup(of: (URL, CGImage?).self) { group in
                var iter = targetURLs.makeIterator()
                for _ in 0..<min(2, targetURLs.count) {
                    if let next = iter.next() {
                        group.addTask {
                            guard !Task.isCancelled else { return (next, nil) }
                            return (next, FastCullPreviewEngine.extractFastPreview(for: next, maxPixelSize: 2048))
                        }
                    }
                }
                for await (url, cg) in group {
                    if Task.isCancelled { group.cancelAll(); break }
                    if let cg {
                        await MainActor.run { [weak self] in
                            guard let self, !Task.isCancelled else { return }
                            self.fastCullCache[url] = cg
                        }
                    }
                    if let next = iter.next(), !Task.isCancelled {
                        group.addTask {
                            guard !Task.isCancelled else { return (next, nil) }
                            return (next, FastCullPreviewEngine.extractFastPreview(for: next, maxPixelSize: 2048))
                        }
                    }
                }
            }
        }
        #endif
    }

    private func prefetchNeighborSources() {
        prefetchTask?.cancel()
        #if PHOS_TESTING
        return
        #else
        var candidates: [(id: UUID, url: URL, cameraModel: String, vcID: UUID?)] = []
        if let n = nextVisiblePhotoIndex, items.indices.contains(n) {
            let it = items[n]; candidates.append((it.id, it.url, it.cameraModel, it.virtualCopyID))
        }
        if let p = previousVisiblePhotoIndex, items.indices.contains(p) {
            let it = items[p]; candidates.append((it.id, it.url, it.cameraModel, it.virtualCopyID))
        }
        var seenIDs: Set<UUID> = []
        var unique: [(id: UUID, url: URL, cameraModel: String, vcID: UUID?)] = []
        for c in candidates where seenIDs.insert(c.id).inserted {
            unique.append(c)
        }
        guard !unique.isEmpty else { return }
        let longEdge = previewLongEdge
        let shouldPrerender = !batchRunning && !exportRunning && !cropMode
            && !showDepthOverlay && !softProof.enabled && !lensCompare
            && !(fullResPreview || oneToOne)
        let screenHeadroom = Double(NSScreen.main?.maximumExtendedDynamicRangeColorComponentValue ?? 1.0)
        let edrPeakNits = edrEnabled ? min(max(screenHeadroom * 100.0, 100.0), 1600.0) : 100.0
        // A master and its virtual copies can be neighbors on both sides of the selection.
        let cachedSnapshots = Dictionary(unique.compactMap { entry in
            sourceCache[entry.url].map { (entry.url, $0) }
        }, uniquingKeysWith: { first, _ in first })
        let cachedPreviewFPs: [UUID: String] = Dictionary(uniqueKeysWithValues: unique.compactMap { entry in
            previewFrameCache[entry.id].map { (entry.id, $0.frame.key.paramsFingerprint) }
        })
        prefetchTask = Task.detached(priority: .utility) { [weak self] in
            for entry in unique {
                if Task.isCancelled { return }
                let u = entry.url
                let sc = SidecarStore.load(for: u) ?? XMPSidecar.read(for: u)?.toSidecar(cameraModel: entry.cameraModel)
                let rp = entry.vcID.flatMap { id in sc?.virtualCopies.first(where: { $0.id == id })?.params } ?? sc?.params
                let resolvedParams = rp ?? EditParams()
                let rawLens = resolvedParams.rawEmbeddedLensCorrection
                let rawMode = resolvedParams.rawDecoderMode
                let hlMode = resolvedParams.libRawHighlightMode
                let useCamSpace: Bool = {
                    guard resolvedParams.rawDecoderMode == .libRaw && LibRawEngine.shared.isAvailable else { return false }
                    let resolvedID = DCPProfileEngine.resolveProfileID(requestedName: resolvedParams.cameraProfileName, cameraModel: entry.cameraModel) ?? resolvedParams.cameraProfileName
                    return DCPProfileEngine.loadProfile(id: resolvedID)?.hasCameraMatrix == true
                }()
                let sceneLin = resolvedParams.colorScience == .sceneOpenDRT
                let neutTone = resolvedParams.lrCompatibleTone

                let resolvedCI: CIImage?
                if let hit = cachedSnapshots[u],
                   hit.rawLensCorrection == rawLens,
                   hit.rawDecoderMode == rawMode,
                   hit.libRawHighlightMode == hlMode,
                   hit.useCameraSpace == useCamSpace,
                   hit.sceneLinear == sceneLin,
                   hit.neutralTone == neutTone {
                    _ = Engine.materializedSource(hit.image, longEdge: longEdge, fullResolution: false)
                    resolvedCI = hit.image
                } else if let ci = Engine.decode(u, rawEmbeddedLensCorrection: rawLens, rawDecoderMode: rawMode,
                                                 libRawHighlightMode: hlMode, useCameraSpace: useCamSpace,
                                                 sceneLinear: sceneLin, neutralTone: neutTone) {
                    if Task.isCancelled { return }
                    _ = Engine.materializedSource(ci, longEdge: longEdge, fullResolution: false)
                    resolvedCI = ci
                    await MainActor.run { [weak self] in
                        guard let self, !Task.isCancelled else { return }
                        self.sourceCache[u] = CachedSource(image: ci, rawLensCorrection: rawLens,
                                                           rawDecoderMode: rawMode, libRawHighlightMode: hlMode,
                                                           useCameraSpace: useCamSpace, sceneLinear: sceneLin,
                                                           neutralTone: neutTone)
                    }
                } else {
                    resolvedCI = nil
                }

                guard shouldPrerender, let ci = resolvedCI, !Task.isCancelled else { continue }
                let neighborHasHeavyOps = (resolvedParams.aiDenoise > 0 && CoreMLDenoiseEngine.shared.isModelInstalled)
                    || resolvedParams.retouchSpots.contains(where: { $0.enabled && !$0.points.isEmpty })
                    || resolvedParams.bokehAmount > 0
                    || resolvedParams.masks.contains(where: {
                        $0.enabled && ($0.kind.usesVision || $0.components.contains(where: { $0.enabled && $0.kind.usesVision }))
                    })
                guard !neighborHasHeavyOps else { continue }
                let edrTag = resolvedParams.colorScience == .sceneOpenDRT ? "|drt:\(Int(edrPeakNits.rounded()))" : ""
                let expectedFP = PreviewFrame.fingerprint(resolvedParams) + edrTag
                if cachedPreviewFPs[entry.id] == expectedFP { continue }

                let req = PreviewRequest(
                    photoID: entry.id,
                    revision: 1,
                    purpose: .edited,
                    fingerprintSuffix: edrTag,
                    source: ci,
                    params: resolvedParams,
                    url: u,
                    fullResolution: false,
                    isInteractiveDraft: false,
                    cropMode: false,
                    longEdge: longEdge,
                    overlayMask: nil,
                    split: false,
                    fallbackImage: nil,
                    showDepthOverlay: false,
                    softProof: SoftProofConfig(),
                    edrPeakNits: edrPeakNits
                )
                guard let built = Self.makePreview(req, shouldCancel: { Task.isCancelled }), !Task.isCancelled else { continue }
                let disparity = Engine.hasDisparity(u)
                let srcSize = ci.extent.size
                await MainActor.run { [weak self] in
                    guard let self, !Task.isCancelled else { return }
                    if self.previewFrameCache[entry.id]?.frame.key.paramsFingerprint != expectedFP {
                        self.previewFrameCache[entry.id] = CachedPreviewEntry(
                            frame: built.edited,
                            sourceSize: srcSize,
                            hasDisparity: disparity,
                            requestedFullResolution: false
                        )
                    }
                }
            }
        }
        #endif
    }

    func importDCPProfile(onDone: (() -> Void)? = nil) {
        let panel = NSOpenPanel()
        panel.title = L10n.tr("导入 Adobe 相机配置文件（.dcp）")
        panel.allowedContentTypes = [UTType(filenameExtension: "dcp") ?? .data]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let prof = try DCPProfileEngine.importDCP(from: url)
            set(\.cameraProfileName, prof.id)
            endEdit()
            status = "已导入相机配置文件：\(prof.name)"
            onDone?()
        } catch {
            workflowError = "导入 DCP 失败：\(error.localizedDescription)"
        }
    }

    func importICCProfile(onDone: (() -> Void)? = nil) {
        let panel = NSOpenPanel()
        panel.title = L10n.tr("导入 ICC 色彩配置文件（.icc / .icm）")
        panel.allowedContentTypes = [
            UTType(filenameExtension: "icc") ?? .data,
            UTType(filenameExtension: "icm") ?? .data
        ]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let choice = try SoftProofEngine.importICC(from: url)
            softProof.profileID = choice.id
            softProof.enabled = true
            status = "已导入并启用 ICC 软打样：\(choice.name)"
            onDone?()
        } catch {
            workflowError = "导入 ICC 失败：\(error.localizedDescription)"
        }
    }

    func createVirtualCopy() {
        guard let it = current, !sidecarReadFailed, !syncRunning else { return }
        parameterEdits.finishCurrent()
        guard cropSession == nil, saveCurrent() else { return }
        do {
            var base = try SidecarStore.read(for: it.url) ?? Sidecar(
                params: it.isVirtualCopy ? EditParams() : params,
                rating: it.isVirtualCopy ? 0 : it.rating,
                picked: it.isVirtualCopy ? false : it.picked,
                snapshots: snapshots,
                colorLabel: it.isVirtualCopy ? .none : it.colorLabel,
                rejected: it.isVirtualCopy ? false : it.rejected,
                keywords: currentKeywords,
                virtualCopies: currentVirtualCopies
            )
            let copyNumber = base.virtualCopies.count + 1
            let copy = VirtualCopy(
                name: "副本 \(copyNumber)",
                params: params,
                rating: it.rating,
                picked: it.picked,
                colorLabel: it.colorLabel,
                rejected: it.rejected
            )
            base.virtualCopies.append(copy)
            try SidecarStore.write(base, for: it.url)
            workMetrics.increment("sidecarWrite")
            currentVirtualCopies = base.virtualCopies
            let newItem = it.virtualItem(copy)
            let insertIndex = items.lastIndex(where: { $0.url == it.url }).map { $0 + 1 } ?? (currentIndex + 1)
            items.insert(newItem, at: insertIndex)
            select(insertIndex)
            status = "已创建虚拟副本：\(copy.name)"
        } catch {
            workflowError = "创建虚拟副本失败：\(error.localizedDescription)"
        }
    }

    func renameVirtualCopy(_ id: UUID, name: String) {
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        guard !trimmed.isEmpty, !syncRunning,
              let idx = items.firstIndex(where: { $0.id == id }),
              let vcID = items[idx].virtualCopyID else { return }
        let url = items[idx].url
        do {
            var base = try SidecarStore.read(for: url) ?? Sidecar(params: EditParams())
            if let vIdx = base.virtualCopies.firstIndex(where: { $0.id == vcID }) {
                base.virtualCopies[vIdx].name = trimmed
            } else { throw CocoaError(.fileReadNoSuchFile) }
            try SidecarStore.write(base, for: url)
            workMetrics.increment("sidecarWrite")
            items[idx].virtualCopyName = trimmed
            if current?.url == url { currentVirtualCopies = base.virtualCopies }
            status = "已重命名虚拟副本：\(trimmed)"
        } catch {
            workflowError = "重命名虚拟副本失败：\(error.localizedDescription)"
        }
    }

    func setKeywords(_ list: [String]) {
        guard let it = current, !sidecarReadFailed, !syncRunning else { return }
        let clean = list.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        var seen = Set<String>()
        let unique = clean.filter { seen.insert($0).inserted }
        currentKeywords = unique
        for i in items.indices where items[i].url == it.url {
            items[i].keywords = unique
        }
        saveCurrent()
    }

    func effectiveCurrentPhotoAspect() -> CGFloat? {
        if let src = source {
            let e = Engine.oriented(src, params).extent
            if e.width >= 1, e.height >= 1 {
                let cw = max(0.02, params.cropW), ch = max(0.02, params.cropH)
                return (e.width * cw) / (e.height * ch)
            }
        }
        if let sz = current?.pixelSize, sz.width >= 1, sz.height >= 1 {
            let odd = (params.rotation % 180) != 0
            let baseW = odd ? sz.height : sz.width
            let baseH = odd ? sz.width : sz.height
            let cw = max(0.02, params.cropW), ch = max(0.02, params.cropH)
            return (baseW * cw) / (baseH * ch)
        }
        if let th = current?.thumb, th.width >= 1, th.height >= 1 {
            let cw = max(0.02, params.cropW), ch = max(0.02, params.cropH)
            return (CGFloat(th.width) * cw) / (CGFloat(th.height) * ch)
        }
        return nil
    }

    func clearAllPhotoFilters() {
        filterRating = 0
        filterExactRatings.removeAll()
        filterPicked = false
        filterFlag = .all
        filterColorLabel = nil
        hideRejected = false
        filterCamera = nil
        filterCameras.removeAll()
        filterCameraSerials.removeAll()
        filterLens = nil
        filterLenses.removeAll()
        filterOrientation = nil
        filterFocalRanges.removeAll()
        filterFocalLengths.removeAll()
        filterFormat = nil
        filterFormats.removeAll()
        filterDateDay = nil
        filterKeyword = nil
        filterProtectedOnly = false
        cullingFilter = .all
        similarPhotoTargetID = nil
        similarPhotoOrder.removeAll()
        searchText = ""
    }

    func toggleFavoriteFolder(_ url: URL) {
        let std = url.standardizedFileURL
        if let idx = favoriteFolders.firstIndex(where: { $0.standardizedFileURL.path == std.path }) {
            favoriteFolders.remove(at: idx)
        } else {
            favoriteFolders.append(std)
        }
        #if !PHOS_TESTING && !PHOS_APP_TESTING && !PHOS_QA
        favoriteFolders = BridgeFolderStore.saveFavorites(favoriteFolders)
        #endif
    }

    func isFavoriteFolder(_ url: URL) -> Bool {
        let p = url.standardizedFileURL.path
        return favoriteFolders.contains { $0.standardizedFileURL.path == p }
    }

    func targetBatchPhotoIDs() -> [UUID] {
        if !selectedPhotos.isEmpty {
            return items.filter { selectedPhotos.contains($0.id) }.map(\.id)
        }
        if let cur = current {
            return [cur.id]
        }
        return []
    }

    func batchSetRating(_ rating: Int, ids: [UUID]) {
        for id in ids { setRating(rating, for: id) }
    }

    func batchSetPicked(_ picked: Bool, ids: [UUID]) {
        for id in ids {
            mutateItemMetadata(itemID: id) { it in
                it.picked = picked
                if picked { it.rejected = false }
            }
        }
    }

    func batchSetRejected(_ rejected: Bool, ids: [UUID]) {
        for id in ids {
            mutateItemMetadata(itemID: id) { it in
                it.rejected = rejected
                if rejected { it.picked = false }
            }
        }
    }

    func batchSetColorLabel(_ label: ColorLabel, ids: [UUID]) {
        for id in ids {
            mutateItemMetadata(itemID: id) { it in
                it.colorLabel = label
            }
        }
    }

    private func updateKeywordsForURL(_ imageURL: URL, transform: ([String]) -> [String]) {
        guard !syncRunning else { return }
        if current?.url == imageURL {
            setKeywords(transform(currentKeywords))
            return
        }
        guard let idx = items.firstIndex(where: { $0.url == imageURL }) else { return }
        let updatedList = transform(items[idx].keywords)
        var seen = Set<String>()
        let unique = updatedList.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        do {
            var base = try SidecarStore.editingRecord(for: imageURL, cameraModel: items[idx].cameraModel)
            base.keywords = unique
            try SidecarStore.write(base, for: imageURL)
            for i in items.indices where items[i].url == imageURL {
                items[i].keywords = unique
            }
            syncXMPIfEnabled(base, for: imageURL)
            workMetrics.increment("sidecarWrite")
        } catch {
            workflowError = "关键字保存失败：\(imageURL.lastPathComponent)\n\(error.localizedDescription)"
        }
    }

    func batchAddKeyword(_ keyword: String, ids: [UUID]) {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var seenURLs = Set<String>()
        for id in ids {
            guard let item = items.first(where: { $0.id == id }) else { continue }
            if seenURLs.insert(item.url.standardizedFileURL.path).inserted {
                updateKeywordsForURL(item.url) { $0 + [trimmed] }
            }
        }
    }

    func batchRemoveKeyword(_ keyword: String, ids: [UUID]) {
        var seenURLs = Set<String>()
        for id in ids {
            guard let item = items.first(where: { $0.id == id }) else { continue }
            if seenURLs.insert(item.url.standardizedFileURL.path).inserted {
                updateKeywordsForURL(item.url) { $0.filter { $0 != keyword } }
            }
        }
    }

    @discardableResult
    func trashPhotos(ids: [UUID]) -> Int {
        guard !jobRunning, !ids.isEmpty, saveCurrent() else { return 0 }
        let idSet = Set(ids)
        var targetURLs: [URL] = []
        var seen = Set<String>()
        for it in items where idSet.contains(it.id) && !it.isVirtualCopy {
            let p = it.url.standardizedFileURL.path
            if seen.insert(p).inserted { targetURLs.append(it.url) }
        }
        guard !targetURLs.isEmpty else { return 0 }

        var trashedPaths = Set<String>()
        let fm = FileManager.default
        for url in targetURLs {
            do {
                if current?.url == url { parameterEdits.invalidate() }
                let privateFiles = BridgeFolderStore.existingSidecarURLs(for: url).filter {
                    !BridgeFolderStore.sharedSidecar($0, of: url)
                }
                try fm.trashItem(at: url, resultingItemURL: nil)
                for sc in privateFiles {
                    do { try fm.trashItem(at: sc, resultingItemURL: nil) }
                    catch { workflowError = "旁档仍在原目录：" + sc.lastPathComponent }
                }
                trashedPaths.insert(url.standardizedFileURL.path)
                sourceCache[url] = nil
            } catch {
                workflowError = "移入废纸篓失败：\(url.lastPathComponent)\n\(error.localizedDescription)"
            }
        }
        guard !trashedPaths.isEmpty else { return 0 }

        let removedIDs = Set(items.filter { trashedPaths.contains($0.url.standardizedFileURL.path) }.map(\.id))
        removeLibraryItems(removedIDs)
        status = "已将 \(trashedPaths.count) 张照片移至废纸篓"
        return trashedPaths.count
    }

    @discardableResult
    func applyBatchRename(rows: [BatchRenamePreviewRow]) -> Bool {
        guard !jobRunning, cropSession == nil else { return false }
        parameterNudge.flushPendingCommit()
        let finish = finishPendingPhotoEdit; finishPendingPhotoEdit = nil; pendingPhotoEditID = nil; finish?()
        guard saveCurrent() else { return false }

        do {
            let receipt = try BatchRenameEngine.execute(rows: rows)
            guard !receipt.imageMoves.isEmpty else { return true }
            applyRenameMapping(receipt.imageMoves)
            lastBatchRenameReceipt = receipt
            status = "已完成批量重命名（\(receipt.imageMoves.count) 个文件）"
            return true
        } catch {
            workflowError = "批量重命名失败：\(error.localizedDescription)"
            return false
        }
    }

    @discardableResult
    func undoLastBatchRename() -> Bool {
        guard let receipt = lastBatchRenameReceipt, !jobRunning, cropSession == nil else { return false }
        guard saveCurrent() else { return false }
        do {
            try BatchRenameEngine.undo(receipt: receipt)
            let reverseMoves = receipt.imageMoves.map { BatchRenameMove(from: $0.to, to: $0.from) }
            applyRenameMapping(reverseMoves)
            lastBatchRenameReceipt = nil
            status = "已撤销上次批量重命名（\(reverseMoves.count) 个文件）"
            return true
        } catch {
            workflowError = "撤销批量重命名失败：\(error.localizedDescription)"
            return false
        }
    }

    private func applyRenameMapping(_ moves: [BatchRenameMove]) {
        var map: [String: URL] = [:]
        prefetchTask?.cancel()
        fastCullPrefetchTask?.cancel()
        // Clear both endpoints before updating items. Incremental rekeying breaks A ↔ B.
        for mv in moves {
            map[mv.from.standardizedFileURL.path] = mv.to
            for url in [mv.from, mv.to] {
                sourceCache[url] = nil
                fastCullCache[url] = nil
            }
        }
        let currentRenamed = current.map { map[$0.url.standardizedFileURL.path] != nil } ?? false
        for i in items.indices {
            if let nextURL = map[items[i].url.standardizedFileURL.path] {
                items[i] = PhotoItem(
                    id: items[i].id, url: nextURL, rating: items[i].rating, picked: items[i].picked,
                    colorLabel: items[i].colorLabel, rejected: items[i].rejected,
                    virtualCopyID: items[i].virtualCopyID, virtualCopyName: items[i].virtualCopyName,
                    keywords: items[i].keywords, cameraModel: items[i].cameraModel, lensModel: items[i].lensModel,
                    pixelSize: items[i].pixelSize, captureDate: items[i].captureDate, captureDay: items[i].captureDay,
                    fileSize: items[i].fileSize, fileFormat: items[i].fileFormat, focalLength: items[i].focalLength,
                    aperture: items[i].aperture, iso: items[i].iso, thumb: items[i].thumb, cameraProtected: items[i].cameraProtected
                )
            }
        }
        pendingXMPWrites = Set(pendingXMPWrites.map { map[$0.standardizedFileURL.path] ?? $0 })
        if let url = referencePhotoURL, let renamed = map[url.standardizedFileURL.path] {
            referencePhotoURL = renamed
        }
        if currentRenamed {
            if source == nil { _ = select(currentIndex) }
            else { reloadSourceIfRawSettingsChanged() }
        }
    }

    var isCurrentFolderOnCameraCard: Bool {
        guard let folder else { return false }
        return isURLOnCameraCardOrReadOnly(folder)
    }

    private func isURLOnCameraCardOrReadOnly(_ url: URL) -> Bool {
        let std = url.standardizedFileURL.path
        for card in detectedCameraCards {
            let vol = card.volumeURL.standardizedFileURL.path
            let root = card.scanRootURL.standardizedFileURL.path
            if std == vol || std.hasPrefix(vol + "/") || std == root || std.hasPrefix(root + "/") {
                return true
            }
        }
        return (try? url.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) == true
    }

    var visibleRejectedIDs: [UUID] {
        visiblePhotoIndices.compactMap { index in
            let it = items[index]
            return it.rejected && !it.isVirtualCopy ? it.id : nil
        }
    }

    private func removeLibraryItems(_ ids: Set<UUID>, prefer: UUID? = nil) {
        guard !ids.isEmpty else { return }
        let oldIndex = currentIndex, oldID = current?.id
        if let oldID, ids.contains(oldID) {
            if cropSession != nil { cancelCrop() }
            parameterEdits.invalidate()
            currentIndex = -1
            loadedPhotoID = nil
        }
        if items.contains(where: { ids.contains($0.id) && $0.url == referencePhotoURL && $0.virtualCopyID == referenceCopyID }) {
            setReferencePhoto(nil)
        }
        selectedPhotos.subtract(ids)
        draggedPhotoIDs.removeAll { ids.contains($0) }
        if let id = comparePrimaryID, ids.contains(id) { comparePrimaryID = nil }
        if let id = similarPhotoTargetID, ids.contains(id) { clearSimilarFilter() }
        for id in ids {
            previewFrameCache[id] = nil; multiViewFrames[id] = nil
            cullMetrics[id] = nil; cullFeatureCache[id] = nil
        }
        for item in items where ids.contains(item.id) && !item.isVirtualCopy {
            pendingXMPWrites.remove(item.url)
        }
        items.removeAll { ids.contains($0.id) }
        if let oldID, let newIndex = items.firstIndex(where: { $0.id == oldID }) {
            currentIndex = newIndex
        } else if !items.isEmpty {
            currentIndex = -1
            let next = items.firstIndex { $0.id == prefer } ?? min(max(0, oldIndex), items.count - 1)
            select(next)
        } else {
            currentIndex = -1
            sourceQueue.invalidate(); previewQueue.invalidate(); beforeQueue.invalidate()
            source = nil; previewFrame = nil; beforeFrame = nil; fastCullPreview = nil
            sourceSize = .zero; previewing = false; history.stack = []; history.index = -1
            currentKeywords = []; currentVirtualCopies = []; snapshots = []
        }
    }

    func runOrganizeFiles(
        urls: [URL],
        to destination: URL,
        operation: OrganizeOperationKind,
        conflictPolicy: OrganizeConflictPolicy,
        includeSidecars: Bool = true
    ) -> OrganizeFilesResult? {
        let itemByPath = Dictionary(items.filter { !$0.isVirtualCopy }.map {
            ($0.url.standardizedFileURL.path, $0)
        }, uniquingKeysWith: { first, _ in first })
        let entries: [OrganizeFileEntry] = urls.map { u in
            if let it = itemByPath[u.standardizedFileURL.path] {
                return OrganizeFileEntry(url: u, rating: it.rating, focalLength: it.focalLength, lensModel: it.lensModel)
            }
            return OrganizeFileEntry(url: u, rating: 0, focalLength: nil, lensModel: "")
        }
        return runOrganizeEntries(
            entries: entries,
            to: destination,
            grouping: .flat,
            operation: operation,
            conflictPolicy: conflictPolicy,
            includeSidecars: includeSidecars,
            allowCardProtectionFallback: false
        )
    }

    func runOrganizeGrouped(
        items targetItems: [PhotoItem],
        to destination: URL,
        grouping: OrganizeGroupingPolicy,
        operation: OrganizeOperationKind,
        conflictPolicy: OrganizeConflictPolicy,
        includeSidecars: Bool = true
    ) -> OrganizeFilesResult? {
        let entries = targetItems
            .filter { !$0.isVirtualCopy }
            .map { OrganizeFileEntry(url: $0.url, rating: $0.rating, focalLength: $0.focalLength, lensModel: $0.lensModel) }
        return runOrganizeEntries(
            entries: entries,
            to: destination,
            grouping: grouping,
            operation: operation,
            conflictPolicy: conflictPolicy,
            includeSidecars: includeSidecars,
            allowCardProtectionFallback: true
        )
    }

    func handleDropPhotos(to targetFolder: URL, moveIfLocal: Bool) -> OrganizeFilesResult? {
        let ids = !draggedPhotoIDs.isEmpty ? draggedPhotoIDs : targetBatchPhotoIDs()
        draggedPhotoIDs = []
        let idSet = Set(ids)
        let targetItems = items.filter { idSet.contains($0.id) && !$0.isVirtualCopy }
        guard !targetItems.isEmpty else { return nil }
        let anyOnCard = targetItems.contains { isURLOnCameraCardOrReadOnly($0.url) }
        let op: OrganizeOperationKind = (moveIfLocal && !anyOnCard) ? .move : .copy
        return runOrganizeGrouped(
            items: targetItems,
            to: targetFolder,
            grouping: .flat,
            operation: op,
            conflictPolicy: .autoNumber,
            includeSidecars: true
        )
    }

    private func runOrganizeEntries(
        entries: [OrganizeFileEntry],
        to destination: URL,
        grouping: OrganizeGroupingPolicy,
        operation: OrganizeOperationKind,
        conflictPolicy: OrganizeConflictPolicy,
        includeSidecars: Bool,
        allowCardProtectionFallback: Bool
    ) -> OrganizeFilesResult? {
        guard !jobRunning, cropSession == nil, !entries.isEmpty else { return nil }
        guard saveCurrent() else { return nil }
        let anyOnCard = entries.contains { isURLOnCameraCardOrReadOnly($0.url) }
        let effectiveOp: OrganizeOperationKind = (allowCardProtectionFallback && operation == .move && anyOnCard) ? .copy : operation
        do {
            let res = try OrganizeFilesEngine.executeGrouped(
                entries: entries,
                to: destination,
                grouping: grouping,
                operation: effectiveOp,
                conflictPolicy: conflictPolicy,
                includeSidecars: includeSidecars,
                unlockReadOnlyCopies: true
            )
            if effectiveOp == .move, !res.movedURLPairs.isEmpty {
                let moved = Set(res.movedURLPairs.map { $0.from.standardizedFileURL.path })
                for pair in res.movedURLPairs { sourceCache[pair.from] = nil }
                let removed = items.filter { moved.contains($0.url.standardizedFileURL.path) }
                removeLibraryItems(Set(removed.map(\.id)))
            }
            status = effectiveOp == .copy
                ? "已复制 \(res.succeeded) 张（跳过 \(res.skipped) 张）"
                : "已移动 \(res.succeeded) 张（跳过 \(res.skipped) 张）"
            return res
        } catch {
            workflowError = "文件整理失败：\(error.localizedDescription)"
            return nil
        }
    }

    // MARK: - 相机存储卡检测、直连浏览与安全退卡

    func refreshCameraCards() {
        let cards = CameraCardDetector.detectMountedCards()
        detectedCameraCards = cards
        #if !PHOS_TESTING && !PHOS_APP_TESTING && !PHOS_QA
        syncCardDateIndices(for: cards, preload: true)
        #else
        syncCardDateIndices(for: cards, preload: false)
        #endif
    }

    func refreshCameraCardsAsync() {
        cardRefreshTask?.cancel()
        cardRefreshTask = Task { [weak self] in
            let cards = await Task.detached(priority: .utility) {
                CameraCardDetector.detectMountedCards()
            }.value
            guard let self, !Task.isCancelled else { return }
            self.detectedCameraCards = cards
            #if !PHOS_TESTING && !PHOS_APP_TESTING && !PHOS_QA
            self.syncCardDateIndices(for: cards, preload: true)
            #else
            self.syncCardDateIndices(for: cards, preload: false)
            #endif
        }
    }

    private func syncCardDateIndices(for cards: [CameraCardVolume], preload: Bool) {
        let validIDs = Set(cards.map(\.id))
        for id in Array(cardDateIndices.keys) where !validIDs.contains(id) {
            cardDateIndices.removeValue(forKey: id)
        }
        for id in Array(cardDateIndexTasks.keys) where !validIDs.contains(id) {
            cardDateIndexTasks[id]?.cancel()
            cardDateIndexTasks.removeValue(forKey: id)
            cardDateIndexing.remove(id)
        }
        if preload {
            for card in cards {
                loadCardDateIndex(for: card)
            }
        }
    }

    func loadCardDateIndex(for card: CameraCardVolume, force: Bool = false) {
        if !force && (cardDateIndices[card.id] != nil || cardDateIndexing.contains(card.id)) {
            return
        }
        cardDateIndexTasks[card.id]?.cancel()
        cardDateIndexing.insert(card.id)
        let cardID = card.id
        let scanRoot = card.scanRootURL
        cardDateIndexTasks[cardID] = Task { [weak self] in
            let index = await Task.detached(priority: .userInitiated) {
                CardDirectoryScanner.scanDateIndex(rootURL: scanRoot, recursive: true)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.cardDateIndexing.remove(cardID)
            self.cardDateIndexTasks.removeValue(forKey: cardID)
            if let index {
                self.cardDateIndices[cardID] = index
            }
        }
    }

    func openCameraCardDate(_ card: CameraCardVolume, day: String) {
        if !includeSubfolders {
            // 避免 didSet 先以旧目录触发一次额外扫描
            folder = nil
            includeSubfolders = true
        }
        #if PHOS_QA
        openFolder(card.scanRootURL)
        return
        #else
        guard resetStateBeforeFolderOpen(url: card.scanRootURL, activeCardDay: day) else { return }
        status = "正在读取 \(day)…"
        let cached = cardDateIndices[card.id]
        let bucket = cached?.dateFolders.first { $0.day == day }
        startFolderScan(FolderScanRequest(
            url: card.scanRootURL,
            recursive: true,
            cardDateDay: day,
            preIndexedEntries: bucket?.files,
            preIndexedSidecars: cached?.sidecarMap
        ))
        #endif
    }

    func openCameraCard(_ card: CameraCardVolume, preferLatestDate: Bool = false) {
        if preferLatestDate,
           let idx = cardDateIndices[card.id],
           idx.dateFolders.count > 1,
           let latest = idx.dateFolders.first {
            openCameraCardDate(card, day: latest.day)
            return
        }
        if !includeSubfolders {
            // 避免 didSet 先以旧目录触发一次额外扫描
            folder = nil
            includeSubfolders = true
        }
        openFolder(card.scanRootURL)
    }

    func openCardImport(source: URL? = nil, initialDay: String? = nil) {
        refreshCameraCards()
        activeCardImportSource = source ?? detectedCameraCards.first?.scanRootURL
        activeCardImportDay = initialDay
        showCardImport = true
    }

    func ejectCameraCard(_ card: CameraCardVolume) {
        guard saveCurrent() else { return }
        do {
            try CameraCardDetector.eject(volumeURL: card.volumeURL)
            refreshCameraCards()
            status = "已安全推出存储卡：\(card.name)"
        } catch {
            workflowError = "安全推出存储卡失败：\(error.localizedDescription)"
        }
    }

    func importXMP(from url: URL? = nil) {
        guard let it = current, !sidecarReadFailed, !syncRunning else { return }
        let meta: XMPSidecar.XMPMetadata?
        let sourceDesc: String
        if let url {
            guard let data = try? Data(contentsOf: url), data.count <= 8 * 1024 * 1024 else {
                workflowError = "无法读取 XMP 文件：\(url.lastPathComponent)"
                return
            }
            meta = XMPSidecar.parse(data: data)
            sourceDesc = url.lastPathComponent
        } else {
            meta = XMPSidecar.read(for: it.url)
            sourceDesc = XMPSidecar.url(for: it.url).lastPathComponent
        }
        guard let meta else {
            status = "未找到或无法解析 XMP 旁档：\(sourceDesc)"
            return
        }
        parameterEdits.finishCurrent()
        items[currentIndex].rating = meta.rating
        if meta.hasGoodAttr || !meta.rejected {
            items[currentIndex].picked = meta.hasGoodAttr ? meta.picked : (meta.rating >= 4)
        }
        items[currentIndex].rejected = meta.rejected
        if meta.rejected { items[currentIndex].picked = false }
        if meta.label != .none { items[currentIndex].colorLabel = meta.label }
        if !meta.keywords.isEmpty {
            currentKeywords = meta.keywords
            for i in items.indices where items[i].url == it.url {
                items[i].keywords = meta.keywords
            }
        }
        if meta.hasEdits {
            var next = meta.params
            if meta.isLRPreset { next.lrCompatibleTone = true }
            if !next.cameraProfileName.isEmpty,
               let resolvedID = DCPProfileEngine.resolveProfileID(requestedName: next.cameraProfileName, cameraModel: it.cameraModel) {
                next.cameraProfileName = resolvedID
            }
            let isRaw = Engine.rawSet.contains(it.url.pathExtension.lowercased())
            if isRaw && meta.isLRPreset && next.adobeLook.isEmpty && next.cameraProfileName.isEmpty
                && !meta.includedFields.contains(PresetFieldKey.look) {
                next.adobeLook = AdobeLookSpec(name: "Adobe Color", uuid: "B952C231111CD8E0ECCF14B86BAA7077", amount: 1.0, supportsAmount: true)
            }
            commit(next)
        } else {
            saveCurrent()
        }
        if let missingLook = meta.unresolvedLookName {
            status = "已导入 XMP（缺少外部 Look「\(missingLook)」）：\(sourceDesc)"
        } else {
            status = "已导入 XMP：\(sourceDesc)"
        }
    }

    func ensureMultiViewFrame(for item: PhotoItem) {
        if item.id == current?.id { return }
        if multiViewFrames[item.id] != nil || multiViewLoadingIDs.contains(item.id) { return }
        multiViewLoadingIDs.insert(item.id)
        let targetID = item.id
        let url = item.url
        let vcID = item.virtualCopyID
        Task.detached(priority: .userInitiated) {
            let sidecar = SidecarStore.load(for: url) ?? XMPSidecar.read(for: url)?.toSidecar()
            let rp: EditParams
            if let vcID, let vc = sidecar?.virtualCopies.first(where: { $0.id == vcID }) {
                rp = vc.params
            } else {
                rp = sidecar?.params ?? EditParams()
            }
            let useCamSpace = rp.rawDecoderMode == .libRaw && LibRawEngine.shared.isAvailable
                && (DCPProfileEngine.loadProfile(id: rp.cameraProfileName)?.hasCameraMatrix == true)
            let src = Engine.decode(url, rawEmbeddedLensCorrection: rp.rawEmbeddedLensCorrection,
                                    rawDecoderMode: rp.rawDecoderMode,
                                    libRawHighlightMode: rp.libRawHighlightMode,
                                    useCameraSpace: useCamSpace,
                                    sceneLinear: rp.colorScience == .sceneOpenDRT,
                                    neutralTone: rp.lrCompatibleTone)
            let frame: PreviewFrame?
            if let src {
                let req = PreviewRequest(
                    photoID: targetID, revision: 0, purpose: .edited, fingerprintSuffix: "",
                    source: src, params: rp, url: url,
                    fullResolution: false, isInteractiveDraft: false, cropMode: false,
                    longEdge: 1400, overlayMask: nil, split: false, fallbackImage: nil
                )
                frame = Self.makePreview(req)?.edited
            } else {
                frame = nil
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.multiViewLoadingIDs.remove(targetID)
                if let frame {
                    self.multiViewFrames[targetID] = frame
                    self.multiViewOrder.removeAll { $0 == targetID }
                    self.multiViewOrder.append(targetID)
                    while self.multiViewOrder.count > 8 {
                        let drop = self.multiViewOrder.removeFirst()
                        self.multiViewFrames.removeValue(forKey: drop)
                    }
                }
            }
        }
    }

    func deleteVirtualCopy() {
        guard let it = current, let vcID = it.virtualCopyID, !sidecarReadFailed, !jobRunning, !cropMode else { return }
        do {
            var base = try SidecarStore.read(for: it.url) ?? Sidecar(params: EditParams())
            base.virtualCopies.removeAll { $0.id == vcID }
            try SidecarStore.write(base, for: it.url)
            workMetrics.increment("sidecarWrite")
            currentVirtualCopies = base.virtualCopies
            let master = items.first { $0.url == it.url && !$0.isVirtualCopy }
            removeLibraryItems([it.id], prefer: master?.id)
            status = "已删除虚拟副本"
        } catch {
            workflowError = "删除虚拟副本失败：\(error.localizedDescription)"
        }
    }

    nonisolated static func referenceParameters(_ url: URL, copyID: UUID?) -> EditParams? {
        guard let record = try? SidecarStore.editingRecord(for: url) else { return nil }
        guard let copyID else { return record.params }
        return record.virtualCopies.first(where: { $0.id == copyID })?.params
    }

    nonisolated static func colorMatchSource(_ url: URL, copyID: UUID?) -> CIImage? {
        guard let copyID else { return Engine.decode(url) }
        guard let p = referenceParameters(url, copyID: copyID),
              let source = Engine.decode(url, rawEmbeddedLensCorrection: p.rawEmbeddedLensCorrection,
                                         rawDecoderMode: p.rawDecoderMode, libRawHighlightMode: p.libRawHighlightMode,
                                         useCameraSpace: p.rawDecoderMode == .libRaw && LibRawEngine.shared.isAvailable
                                            && DCPProfileEngine.loadProfile(id: p.cameraProfileName)?.hasCameraMatrix == true,
                                         sceneLinear: p.colorScience == .sceneOpenDRT, neutralTone: p.lrCompatibleTone)
        else { return nil }
        return Engine.render(source, p, useStageCache: false)
    }

    func setReferencePhoto(_ url: URL?) {
        setReferencePhoto(url, copyID: current?.url == url ? current?.virtualCopyID : nil)
    }

    func setReferencePhoto(_ url: URL?, copyID: UUID?) {
        referenceCopyID = copyID
        let requestID = UUID()
        referenceRequestID = requestID
        referenceFrame = nil
        referenceLoadFailed = false
        referencePhotoURL = url
        guard let url else { return }
        let longEdge = previewLongEdge
        Task.detached(priority: .userInitiated) {
            guard let rp = Self.referenceParameters(url, copyID: copyID) else {
                await MainActor.run { [weak self] in
                    guard let self, self.referenceRequestID == requestID else { return }
                    self.referenceLoadFailed = true
                }
                return
            }
            let useCamSpace = rp.rawDecoderMode == .libRaw && LibRawEngine.shared.isAvailable
                && (DCPProfileEngine.loadProfile(id: rp.cameraProfileName)?.hasCameraMatrix == true)
            guard let src = Engine.decode(url, rawEmbeddedLensCorrection: rp.rawEmbeddedLensCorrection,
                                          rawDecoderMode: rp.rawDecoderMode,
                                          libRawHighlightMode: rp.libRawHighlightMode,
                                          useCameraSpace: useCamSpace,
                                          sceneLinear: rp.colorScience == .sceneOpenDRT,
                                          neutralTone: rp.lrCompatibleTone) else {
                await MainActor.run { [weak self] in
                    guard let self, self.referenceRequestID == requestID else { return }
                    self.referenceLoadFailed = true
                }
                return
            }
            let req = PreviewRequest(
                photoID: UUID(), revision: 0, purpose: .edited, fingerprintSuffix: "",
                source: src, params: rp, url: url,
                fullResolution: false, isInteractiveDraft: false, cropMode: false,
                longEdge: longEdge, overlayMask: nil, split: false, fallbackImage: nil
            )
            let res = Self.makePreview(req)
            await MainActor.run { [weak self] in
                guard let self, self.referenceRequestID == requestID else { return }
                self.referenceFrame = res?.edited
                self.referenceLoadFailed = res?.edited == nil
            }
        }
    }

    func exportCurrentXMP() {
        guard canExportCurrentXMP, let it = current, saveCurrent() else { return }
        do {
            // Recheck disk state in case the JSON became unreadable since selection.
            let record = try SidecarStore.read(for: it.url)
            if let id = it.virtualCopyID, record?.virtualCopies.contains(where: { $0.id == id }) != true {
                throw CocoaError(.fileReadNoSuchFile)
            }
            let sc = Sidecar(params: params, rating: it.rating, picked: it.picked, snapshots: snapshots,
                             colorLabel: it.colorLabel, rejected: it.rejected,
                             keywords: currentKeywords, virtualCopies: currentVirtualCopies)
            let destination: URL
            if let id = it.virtualCopyID {
                destination = try XMPSidecar.exportCopy(sc, for: it.url, copyID: id)
            } else {
                try XMPSidecar.write(sc, for: it.url)
                pendingXMPWrites.remove(it.url)
                destination = XMPSidecar.writeURL(for: it.url)
            }
            status = "已导出 XMP：\(destination.lastPathComponent)"
        } catch {
            workflowError = "导出 XMP 失败：\(error.localizedDescription)"
        }
    }

    func exportFolderXMP() {
        guard saveCurrent() else { return }
        var siblingIndex = XMPSidecar.SiblingIndex()
        var written = 0, preserved = 0
        var failed: [String] = []
        for it in items where !it.isVirtualCopy {
            do {
                let json = try SidecarStore.read(for: it.url)
                // An XMP-only file already is the source of truth, including foreign fields.
                if json == nil && FileManager.default.fileExists(atPath: XMPSidecar.url(for: it.url).path) {
                    preserved += 1
                    continue
                }
                let sc = json ?? Sidecar(params: EditParams(), rating: it.rating, picked: it.picked,
                                        colorLabel: it.colorLabel, rejected: it.rejected, keywords: it.keywords)
                try XMPSidecar.write(sc, for: it.url, sharedStem: siblingIndex.hasSibling(it.url))
                pendingXMPWrites.remove(it.url)
                written += 1
            } catch { failed.append("\(it.url.lastPathComponent)：\(error.localizedDescription)") }
        }
        if !failed.isEmpty { workflowError = failed.joined(separator: "\n") }
        status = "XMP：已导出 \(written)，保留原文件 \(preserved)，失败 \(failed.count)"
    }

    func samplePointColor(at normPoint: CGPoint) {
        guard let cg = previewFrame?.image else { return }
        let img = CIImage(cgImage: cg)
        let ext = img.extent
        guard ext.width > 2, ext.height > 2 else { return }
        let px = min(max(Int((normPoint.x * ext.width).rounded()), 0), Int(ext.width) - 1)
        let py = min(max(Int((normPoint.y * ext.height).rounded()), 0), Int(ext.height) - 1)
        let rx = max(0, min(px - 2, Int(ext.width) - 5))
        let ry = max(0, min(py - 2, Int(ext.height) - 5))
        let sampleRect = CGRect(x: rx, y: ry, width: min(5, Int(ext.width)), height: min(5, Int(ext.height)))
        let count = Int(sampleRect.width) * Int(sampleRect.height)
        guard count > 0 else { return }
        var bytes = [UInt8](repeating: 0, count: count * 4)
        Engine.ctx.render(img, toBitmap: &bytes, rowBytes: Int(sampleRect.width) * 4,
                          bounds: sampleRect, format: .RGBA8, colorSpace: Engine.srgb)
        var rSum = 0.0, gSum = 0.0, bSum = 0.0
        for i in 0..<count {
            rSum += Double(bytes[i * 4]) / 255.0
            gSum += Double(bytes[i * 4 + 1]) / 255.0
            bSum += Double(bytes[i * 4 + 2]) / 255.0
        }
        let rgb = [rSum / Double(count), gSum / Double(count), bSum / Double(count)]
        var p = params
        if let maskID = localPointColorMaskID,
           let mIdx = p.masks.firstIndex(where: { $0.id == maskID }) {
            var sw = PointColorSwatch(sampleRGB: rgb, name: p.masks[mIdx].name)
            if let old = p.masks[mIdx].adjust.pointColor {
                sw.hueShift = old.hueShift; sw.chromaShift = old.chromaShift
                sw.lumaShift = old.lumaShift; sw.range = old.range
            }
            p.masks[mIdx].adjust.pointColor = sw
            pointColorPicker = false
            commit(p)
            status = "已为蒙版采样点颜色，可微调局部色相/彩度/明度"
            return
        }
        let sw = PointColorSwatch(sampleRGB: rgb, name: "色样 \(p.pointColors.count + 1)")
        p.pointColors.append(sw)
        pointColorPicker = false
        commit(p)
        status = "已采样点颜色，可微调目标色相/彩度/明度"
    }

    private func scheduleRetouchSourceSuggestion(photoID: UUID, spotID: UUID, spot: RetouchSpot,
                                                sourceImage src: CIImage, avoiding oldPt: CGPoint? = nil,
                                                pushHistoryOnSuccess: Bool) {
        suggestSourceTask?.cancel()
        let baseParams = params
        let longEdge = previewLongEdge
        suggestSourceTask = Task { [weak self] in
            let suggested: CGPoint? = await Task.detached(priority: .userInitiated) {
                let (proxy, _) = Engine.materializedSource(src, longEdge: longEdge, fullResolution: false)
                let resolved = Engine.resolvedPerspective(proxy, baseParams)
                let targetImg = spot.preGeometrySpace
                    ? Engine.geometryBeforeStraighten(proxy, baseParams, resolvedAuto: resolved)
                    : Engine.geometry(proxy, baseParams, resolvedAuto: resolved)
                return RetouchEngine.suggestSource(for: spot, in: targetImg,
                                                   workingSpace: Engine.workingColorSpace,
                                                   avoiding: oldPt)
            }.value
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled, self.current?.id == photoID,
                      let i = self.params.retouchSpots.firstIndex(where: { $0.id == spotID }),
                      let suggested else { return }
                if !pushHistoryOnSuccess && self.params.retouchSpots[i].sourceX != nil { return }
                var p = self.params
                p.retouchSpots[i].sourceX = Double(suggested.x)
                p.retouchSpots[i].sourceY = Double(suggested.y)
                if pushHistoryOnSuccess {
                    self.commit(p)
                    self.status = "已重新挑选干净采样源点"
                } else {
                    self.params = p
                    if self.history.index >= 0 && self.history.index < self.history.stack.count {
                        self.history.stack[self.history.index] = p
                    }
                    self.saveCurrent()
                    self.render()
                }
            }
        }
    }

    func addRetouchSpot(_ spot: RetouchSpot) {
        var p = params
        p.retouchSpots.append(spot)
        selectedRetouchSpotID = spot.id
        if spot.mode != .remove && spot.sourceX == nil, let src = source, let photoID = current?.id {
            // 先即时入库并渲染，在后台基于代理图异步搜索干净源点后无缝回填（不阻塞主线程）
            history.push(p)
            params = p
            updateTutorialMilestones()
            saveCurrent()
            scheduleRetouchSourceSuggestion(photoID: photoID, spotID: spot.id, spot: spot,
                                            sourceImage: src, pushHistoryOnSuccess: false)
        } else {
            commit(p)
        }
    }

    func resuggestRetouchSource(_ id: UUID) {
        guard let src = source, let photoID = current?.id,
              let i = params.retouchSpots.firstIndex(where: { $0.id == id }) else { return }
        let spot = params.retouchSpots[i]
        guard spot.mode != .remove else { return }
        let oldPt: CGPoint? = (spot.sourceX != nil && spot.sourceY != nil)
            ? CGPoint(x: spot.sourceX!, y: spot.sourceY!) : nil
        scheduleRetouchSourceSuggestion(photoID: photoID, spotID: id, spot: spot,
                                        sourceImage: src, avoiding: oldPt, pushHistoryOnSuccess: true)
    }

    func setRetouchSpotMode(_ id: UUID, mode: RetouchMode) {
        guard let i = params.retouchSpots.firstIndex(where: { $0.id == id }) else { return }
        var p = params
        p.retouchSpots[i].mode = mode
        let needSuggest = (mode != .remove && p.retouchSpots[i].sourceX == nil)
        let spotSnapshot = p.retouchSpots[i]
        commit(p)
        if needSuggest, let src = source, let photoID = current?.id {
            scheduleRetouchSourceSuggestion(photoID: photoID, spotID: id, spot: spotSnapshot,
                                            sourceImage: src, pushHistoryOnSuccess: false)
        }
    }

    func updateRetouchSpotLive(_ spot: RetouchSpot) {
        var p = params
        if let i = p.retouchSpots.firstIndex(where: { $0.id == spot.id }) {
            p.retouchSpots[i] = spot
        }
        params = p
        render()
    }

    func removeRetouchSpot(_ id: UUID) {
        var p = params
        p.retouchSpots.removeAll { $0.id == id }
        if selectedRetouchSpotID == id { selectedRetouchSpotID = nil }
        commit(p)
    }

    // MARK: - P3 单目深度点击对焦 / 参考图反解 / 智能挑片与以图搜图
    func sampleBokehFocus(at normPoint: CGPoint) {
        guard let src = source else { return }
        let geo = Engine.geometry(src, params)
        let disp = current.flatMap { Engine.disparityBokehMask(for: $0.url, target: geo.extent) }
        let painted: CIImage? = params.masks.first(where: { $0.kind == .depth && $0.enabled }).flatMap {
            Engine.maskImage(for: $0, extent: geo.extent, analyzed: geo)
        }
        if let d = DepthEngine.sampleDepth(at: normPoint, in: geo, disparityMask: disp, paintedDepth: painted) {
            var p = params
            p.bokehFocusDepth = d
            if p.bokehAmount <= 0 { p.bokehAmount = 42 }
            bokehFocusPicker = false
            commit(p)
            status = String(format: "已锁定焦平面深度 %.2f", d)
        } else {
            bokehFocusPicker = false
        }
    }

    @discardableResult
    func runColorMatch(referenceURL: URL?, options: ColorMatchOptions = ColorMatchOptions()) -> ColorMatchResult? {
        guard let src = source, let url = referenceURL,
              let refCI = Self.colorMatchSource(url, copyID: url == referencePhotoURL ? referenceCopyID : nil) else {
            status = "未能读取参考图"
            return nil
        }
        let res = ColorMatchEngine.solve(source: src, reference: refCI, base: params, options: options)
        applyAICandidate(res.params,
                         statusMessage: String(format: "已匹配参考色调（ΔE %.1f → %.1f，可在面板继续微调）", res.initialDeltaE, res.finalDeltaE))
        return res
    }

    func runSmartCulling() {
        cullingTask?.cancel()
        let masters = items.filter { !$0.isVirtualCopy }
        guard !masters.isEmpty else { return }
        cullingRunning = true
        cullingProgress = 0
        status = "正在运行端侧智能挑片与语义索引…"

        let entriesInput: [(id: UUID, url: URL, date: Date?)] = masters.map { item in
            let dt = (try? item.url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            return (item.id, item.url, dt)
        }

        cullingTask = Task.detached(priority: .utility) { [weak self] in
            var entries: [(id: UUID, date: Date?, feature: VNFeaturePrintObservation?, metrics: PhotoCullMetrics)] = []
            entries.reserveCapacity(entriesInput.count)
            for (idx, entry) in entriesInput.enumerated() {
                if Task.isCancelled { return }
                let result: (PhotoCullMetrics, VNFeaturePrintObservation?) = autoreleasepool {
                    if let cg = Self.loadCGForCulling(entry.url) {
                        if let cached = SmartCullingEngine.cachedMetrics(for: entry.url) {
                            let fp = SmartCullingEngine.featurePrint(for: cg)
                            return (cached, fp)
                        }
                        let analyzed = SmartCullingEngine.analyzeImage(cg, captureDate: entry.date)
                        SmartCullingEngine.saveCachedMetrics(analyzed.metrics, for: entry.url)
                        return analyzed
                    }
                    return (PhotoCullMetrics(), nil)
                }
                entries.append((entry.id, entry.date, result.1, result.0))
                let prog = Double(idx + 1) / Double(max(entriesInput.count, 1))
                let metricsSnap = result.0
                let fpSnap = result.1
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.cullMetrics[entry.id] = metricsSnap
                    if let fp = fpSnap { self.cullFeatureCache[entry.id] = fp }
                    self.cullingProgress = prog
                    self.status = "智能挑片分析 \(idx + 1)/\(entriesInput.count)"
                }
            }

            if Task.isCancelled { return }
            let grouped = SmartCullingEngine.assignBurstGroups(entries: entries)
            await MainActor.run { [weak self] in
                guard let self else { return }
                for (id, m) in grouped {
                    self.cullMetrics[id] = m
                }
                self.cullingRunning = false
                self.cullingProgress = 1.0
                let closed = grouped.values.filter(\.eyesClosed).count
                let blurry = grouped.values.filter(\.isBlurry).count
                let bursts = grouped.values.filter(\.isBurstBest).count
                self.status = "智能挑片完成：连拍最佳 \(bursts) · 闭眼 \(closed) · 模糊 \(blurry)"
            }
        }
    }

    func cancelSmartCulling() {
        cullingTask?.cancel()
        cullingTask = nil
        cullingRunning = false
        status = "已取消智能挑片"
    }

    func applyCullBestPicks() {
        var cnt = 0
        for it in items where !it.isVirtualCopy {
            if let m = cullMetrics[it.id], !m.eyesClosed, !m.isBlurry, (m.isBurstBest || m.overallScore >= 68) {
                if !it.picked { togglePick(for: it.id); cnt += 1 }
            }
        }
        status = "已自动标记 \(cnt) 张智能最佳照片为精选"
    }

    func rejectCullDefects() {
        var cnt = 0
        for it in items where !it.isVirtualCopy {
            if let m = cullMetrics[it.id], m.eyesClosed || m.isBlurry {
                if !it.rejected { toggleReject(for: it.id); cnt += 1 }
            }
        }
        status = "已淘汰 \(cnt) 张闭眼/跑焦照片"
    }

    func findSimilarPhotos(to targetID: UUID) {
        guard let target = items.first(where: { $0.id == targetID }) else { return }
        status = "正在检索视觉相似照片…"
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let existingFeatures = await MainActor.run { self.cullFeatureCache }
            let allItems = await MainActor.run { self.items }

            let targetFP: VNFeaturePrintObservation? = existingFeatures[targetID] ?? {
                guard let cg = Self.loadCGForCulling(target.url) else { return nil }
                return SmartCullingEngine.featurePrint(for: cg)
            }()
            guard let tFP = targetFP else {
                await MainActor.run { self.status = "无法提取目标特征" }
                return
            }

            var pairs: [(id: UUID, feature: VNFeaturePrintObservation)] = []
            for it in allItems where !it.isVirtualCopy {
                if let cached = existingFeatures[it.id] {
                    pairs.append((it.id, cached))
                } else if let cg = Self.loadCGForCulling(it.url),
                          let fp = SmartCullingEngine.featurePrint(for: cg) {
                    pairs.append((it.id, fp))
                }
            }
            let ordered = SemanticSearchEngine.rankSimilar(target: tFP, candidates: pairs)
            let finalPairs = pairs
            await MainActor.run { [weak self] in
                guard let self else { return }
                for (id, fp) in finalPairs { self.cullFeatureCache[id] = fp }
                self.similarPhotoTargetID = targetID
                self.similarPhotoOrder = ordered
                self.status = "已按与 \(target.displayName) 的视觉相似度排序（\(ordered.count) 张）"
            }
        }
    }

    func clearSimilarFilter() {
        similarPhotoTargetID = nil
        similarPhotoOrder = []
    }

    nonisolated private static func loadCGForCulling(_ url: URL) -> CGImage? {
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 512,
            kCGImageSourceShouldCache: false
        ]
        if let src = CGImageSourceCreateWithURL(url as CFURL, nil),
           let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) {
            return thumb
        }
        guard let ci = Engine.decode(url) else { return nil }
        let s = min(1.0, 512.0 / max(ci.extent.width, ci.extent.height, 1.0))
        let small = ci.transformed(by: CGAffineTransform(scaleX: s, y: s))
        return Engine.ctx.createCGImage(small, from: small.extent, format: .RGBA8, colorSpace: Engine.srgb)
    }
}

#if PHOS_TESTING
extension AppState {
    func installPreviewFixture(_ image: CGImage, extent: CGRect) {
        let key = PreviewFrameKey(photoID: current?.id ?? UUID(), revision: 0, purpose: .edited,
                                  paramsFingerprint: PreviewFrame.fingerprint(params))
        previewFrame = PreviewFrame(key: key, image: image, mask: nil, maskID: nil,
                                    histogram: Engine.histogram(CIImage(cgImage: image)),
                                    renderExtent: extent, editedExtent: extent, proxyScale: 1, fullResolution: true)
    }
}
#endif

#if !PHOS_TESTING && !PHOS_APPEARANCE_TEST
@main
enum PhosEntry {
    static func main() {
        if handleCoreMLCompileCLI() { return }
        PhosApp.main()
    }

    private static func handleCoreMLCompileCLI() -> Bool {
        let args = CommandLine.arguments
        guard let idx = args.firstIndex(of: "--compile-coreml") else { return false }
        guard idx + 2 < args.count else {
            fputs("用法: Phos --compile-coreml <model.mlpackage> <out.mlmodelc>\n", stderr)
            Darwin.exit(2)
        }
        let src = URL(fileURLWithPath: args[idx + 1])
        let dst = URL(fileURLWithPath: args[idx + 2])
        do {
            let compiled = try MLModel.compileModel(at: src)
            let fm = FileManager.default
            try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: dst.path) {
                try fm.removeItem(at: dst)
            }
            try fm.moveItem(at: compiled, to: dst)
            return true
        } catch {
            fputs("Core ML 编译失败: \(error.localizedDescription)\n", stderr)
            Darwin.exit(1)
        }
    }
}

struct PhosApp: App {
    @NSApplicationDelegateAdaptor(PhosAppDelegate.self) private var appDelegate
    @StateObject private var state = AppState()

    init() {
        MetalEngine.warmUpInBackground()
        #if PHOS_QA
        UserDefaults.standard.register(defaults: ["updateCheckDisabled": true])
        #endif
    }

    var body: some Scene {
        WindowGroup {
            WorkspaceWindow(state: state)
                .environmentObject(state)
                #if PHOS_QA
                .onAppear {
                    if state.folder == nil { WorkspaceReviewBench.launchBegin = ProcessInfo.processInfo.systemUptime; state.openFolder(QAWorkspace.fixtureFolder) }
                }
                #endif
        }
        .defaultSize(width: 1440, height: 900)
        .windowStyle(.hiddenTitleBar)
        .commands {
            #if PHOS_QA
            CommandMenu("QA") {
                Button("平台基线检查…") { QAPlatformBaselineController.shared.show() }

                Button("切换工作区应急材料") {
                    let defaults = UserDefaults.standard
                    defaults.set(!defaults.bool(forKey: "phos.ui.disableNativeGlass"), forKey: "phos.ui.disableNativeGlass")
                }
                Menu("验收窗口尺寸") {
                    ForEach([1200,1440,1728],id:\.self) { width in
                        Button("宽 \(width)") { NSApp.keyWindow?.setContentSize(NSSize(width:width,height:900)) }
                    }
                }
                Button("测试工作区错误提示") { state.workflowError = "R2-A QA：窗口级错误路由验证。" }
            }
            #endif
            WorkspaceMenuCommands(state: state, history: state.history)
        }
    }

}
#endif
