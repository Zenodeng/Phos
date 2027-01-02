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

extension Notification.Name {
    static let phosSidecarDidSave = Notification.Name("phos.sidecarDidSave")
    static let phosAdjustmentClipboardDidChange = Notification.Name("phos.adjustmentClipboardDidChange")

}

@MainActor
final class SharedAdjustmentClipboard: ObservableObject {
    static let shared = SharedAdjustmentClipboard()
    @Published var params: EditParams? = nil
    @Published var sourceName: String = ""
    private init() {}

    func update(params: EditParams?, sourceName: String) {
        guard self.params != params || self.sourceName != sourceName else { return }
        self.params = params
        self.sourceName = sourceName
        NotificationCenter.default.post(name: .phosAdjustmentClipboardDidChange, object: self)
    }
}

/// 仅本进程的拖放协调：存活 AppState、已发出/已消费的 token、跨窗口进行中与移动中的源路径。
@MainActor
enum PhotoDropRegistry {
    static let states = NSHashTable<AppState>.weakObjects()
    // Only the most recent drag for a window can be active. Cancelled drags do not accumulate.
    private static var latest: [String: AppState.PhotoDropPayload] = [:]
    private static var consumed: [String: UUID] = [:]
    static func issue(_ payload: AppState.PhotoDropPayload) {
        let windows = Set(liveStates().map(\.dropSourceWindowIdentity))
        latest = latest.filter { windows.contains($0.key) }
        consumed = consumed.filter { windows.contains($0.key) }
        latest[payload.sourceWindow] = payload
    }
    static func validates(_ payload: AppState.PhotoDropPayload) -> Bool {
        latest[payload.sourceWindow] == payload
            && liveStates().contains { $0.dropSourceWindowIdentity == payload.sourceWindow }
    }
    static func isConsumed(_ payload: AppState.PhotoDropPayload) -> Bool {
        consumed[payload.sourceWindow] == payload.token
    }
    static func consume(_ payload: AppState.PhotoDropPayload) {
        latest[payload.sourceWindow] = nil
        consumed[payload.sourceWindow] = payload.token
    }
    static var activeSourceKeys = Set<String>()
    static var movingSourceKeys = Set<String>()
    static func register(_ state: AppState) { states.add(state) }
    static func liveStates() -> [AppState] { states.allObjects }
    static func resetForTests() {
        latest.removeAll(); consumed.removeAll()
        activeSourceKeys.removeAll(); movingSourceKeys.removeAll()
    }
    /// 正在进行中的移动：旧路径不得再被写入。
    static func isMoving(_ url: URL) -> Bool {
        !movingSourceKeys.isEmpty && !AppState.droppedPathKeys(url).isDisjoint(with: movingSourceKeys)
    }
}

struct PhotoItem: Identifiable, Equatable {
    let id: UUID
    let url: URL
    /// 界面/筛选/排序看到的星级：可能含 I10/I14 的配对「展示补星」（见 ratingIsDisplayFill）。
    /// 需要落盘或比较磁盘值时一律用 persistedRating，绝不能把展示星写进 JSON/XMP。
    var rating: Int = 0
    /// true 表示 rating 只是同组 RAW 非零星级的展示补星，磁盘/持久值仍为 0。
    var ratingIsDisplayFill: Bool = false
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
    /// 是否存在已记录的参数修改（用于胶片条/网格展示 ± 徽章）。
    var hasEdits: Bool = false
    /// 真正来自旁档/内嵌/用户主动改星的持久星级（展示补星不算）。
    var persistedRating: Int { ratingIsDisplayFill ? 0 : rating }
    /// 采用磁盘/旁档的持久星级：若本片仅带展示补星且磁盘仍为 0，保留展示星；
    /// 否则以磁盘值为准并结束展示补星（用户主动改星/外部非零改动后）。
    mutating func adoptPersistedRating(_ value: Int) {
        if ratingIsDisplayFill && value == 0 { return }
        rating = value
        ratingIsDisplayFill = false
    }
    static func stableID(for url: URL, virtualCopyID: UUID? = nil) -> UUID {
        stableID(canonical: AppState.canonicalPathKey(url), virtualCopyID: virtualCopyID)
    }
    static func stableID(canonical: String, virtualCopyID: UUID? = nil) -> UUID {
        let key = canonical + "\u{0}" + (virtualCopyID?.uuidString ?? "master")
        let digest = SHA256.hash(data: Data(key.utf8))
        let bytes = digest.withUnsafeBytes { $0.loadUnaligned(as: uuid_t.self) }
        return UUID(uuid: bytes)
    }

    // A copied sidecar can legitimately repeat the same copy UUID at another path.
    // Keep the persistent copy ID for file operations and scope the UI ID to its source.
    func virtualItem(_ copy: VirtualCopy, canonical: String? = nil) -> PhotoItem {
        let edited = copy.params != EditParams()
        return PhotoItem(
            id: Self.stableID(canonical: canonical ?? AppState.canonicalPathKey(url), virtualCopyID: copy.id), url: url, rating: copy.rating, picked: copy.picked,
            colorLabel: copy.colorLabel, rejected: copy.rejected, virtualCopyID: copy.id,
            virtualCopyName: copy.name, keywords: keywords, cameraModel: cameraModel, cameraSerial: cameraSerial, lensModel: lensModel,
            pixelSize: pixelSize, captureDate: captureDate, captureDay: captureDay, fileSize: fileSize,
            fileFormat: fileFormat, focalLength: focalLength, aperture: aperture, iso: iso,
            thumb: edited || isVirtualCopy ? nil : thumb, cameraProtected: cameraProtected, hasEdits: edited
        )
    }

    var isVirtualCopy: Bool { virtualCopyID != nil }
    var orientation: PhotoOrientation? { PhotoOrientation.from(size: pixelSize) }
    var captureDayString: String? { captureDay.isEmpty ? nil : captureDay }
    var sourceDisplayName: String {
        if let virtualCopyName, !virtualCopyName.isEmpty {
            return "\(url.lastPathComponent) [\(virtualCopyName)]"
        }
        return url.lastPathComponent
    }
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
         aperture: Double? = nil, iso: Int? = nil, thumb: CGImage? = nil, cameraProtected: Bool = false,
         ratingIsDisplayFill: Bool = false, hasEdits: Bool = false) {
        self.id = id; self.url = url; self.rating = rating; self.picked = picked
        self.ratingIsDisplayFill = ratingIsDisplayFill
        self.colorLabel = colorLabel; self.rejected = rejected
        self.virtualCopyID = virtualCopyID; self.virtualCopyName = virtualCopyName
        self.keywords = keywords; self.cameraModel = cameraModel; self.cameraSerial = cameraSerial; self.lensModel = lensModel
        self.pixelSize = pixelSize; self.captureDate = captureDate; self.captureDay = captureDay
        self.fileSize = fileSize; self.fileFormat = fileFormat
        self.focalLength = focalLength; self.aperture = aperture; self.iso = iso
        self.thumb = thumb; self.cameraProtected = cameraProtected; self.hasEdits = hasEdits
    }
}

/// §2.2：选片区 → 导入确认，在后台读取磁盘原始元数据用的值快照（不携带展示星级）。
private struct BrowseImportSnapshot: Sendable {
    let url: URL
    let fileSize: Int64
    let fileFormat: String
    let captureDate: Date?
    let captureDay: String
    let cameraModel: String
}

/// §2.2：后台读取结果。missing/unreadable 必须提示并排除，绝不以界面推算的星级补位。
private struct BrowseImportReadResult: Sendable {
    let candidates: [CardImportCandidate]
    let missing: [String]
    let unreadable: [String]
    let cancelled: Bool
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

/// Progress callbacks are sent across task boundaries. Only the main actor may
/// read this weak reference, so they cannot prolong the lifetime of a closed window.
@MainActor
final class AppProgressOwner {
    weak var value: AppState?
    init(_ value: AppState) { self.value = value }
}

@MainActor
final class AppState: ObservableObject {
    // 浏览器
    @Published var folder: URL? {
        didSet {
            if oldValue != folder {
                clearStyleLearning()
                clientDelivery = nil
                filterClientSelection = false
                clientHistory = ClientReceiptHistory()
                clientReport = nil
                pendingEmptyReceipt = nil
                showClientReceipts = false
                showCloudGalleries = false
            }
        }
    }
    // Disk history is folder scoped. Delivery proofs are rebuilt from
    // that folder's new scan and the original map on every cold open.
    @Published private(set) var clientHistory = ClientReceiptHistory()
    @Published private(set) var clientReport: ProofingImportReport? {
        didSet { refreshClientFeedback() }
    }
    @Published var showCloudGalleries = false
    @Published var filterClientNoted = false { didSet { visibleCache = nil } }
    @Published private(set) var clientFeedbackReview: ClientFeedbackReview? = nil {
        didSet {
            var map: [UUID: ClientFeedbackItem] = [:]
            var noted: Set<UUID> = []
            for item in clientFeedbackReview?.items ?? [] {
                guard let photoID = item.photoItemID else { continue }
                if map[photoID] == nil {
                    map[photoID] = item
                }
                if item.hasNote {
                    noted.insert(photoID)
                }
            }
            clientFeedbackByPhotoID = map
            clientNotedPhotoIDs = noted
            if noted.isEmpty && filterClientNoted {
                filterClientNoted = false
            }
            visibleCache = nil
        }
    }
    private var clientFeedbackByPhotoID: [UUID: ClientFeedbackItem] = [:]
    private(set) var clientNotedPhotoIDs: Set<UUID> = []
    func clientFeedback(for photoID: UUID) -> ClientFeedbackItem? {
        clientFeedbackByPhotoID[photoID]
    }

    var currentPhotoClientFeedback: ClientFeedbackItem? {
        current.flatMap { clientFeedbackByPhotoID[$0.id] }
    }
    /// 定位到客户反馈中的目标照片；若被当前筛选隐藏，则仅放宽遮挡筛选再选中。
    @discardableResult
    func selectPhotoForClientFeedback(_ photoID: UUID) -> Bool {
        guard let detail = clientFeedbackByPhotoID[photoID],
              let proof = clientReport?.feedback[detail.id],
              let index = items.firstIndex(where: { $0.id == photoID }),
              proof.url == items[index].url, proof.virtualCopyID == items[index].virtualCopyID,
              PhotoSourceStamp.capture(proof.url) == proof.stamp else { return false }
        if !visiblePhotoIndices.contains(index) {
            if filterClientSelection && !clientSelectionIDs.contains(photoID) {
                filterClientSelection = false
            }
            if filterClientNoted && !clientNotedPhotoIDs.contains(photoID) {
                filterClientNoted = false
            }
            if !visiblePhotoIndices.contains(index) {
                filterRating = 0
                filterExactRatings = []
                filterPicked = false
                filterFlag = .all
                filterColorLabel = nil
                hideRejected = false
                filterProtectedOnly = false
                cullingFilter = .all
                similarPhotoTargetID = nil
            }
            if !visiblePhotoIndices.contains(index) {
                filterCamera = nil
                filterCameras = []
                filterCameraSerials = []
                filterLens = nil
                filterLenses = []
                filterOrientation = nil
                filterFocalRanges = []
                filterFocalLengths = []
                filterFormat = nil
                filterFormats = []
                filterDateDay = nil
                filterKeyword = nil
                filterPersonClusterID = nil
            }
        }
        if !visiblePhotoIndices.contains(index) { clearAllPhotoFilters() }
        return select(index)
    }

    func showClientFeedbackWindow() {
        guard clientFeedbackReview != nil else { return }
        ClientFeedbackWindowController.shared.show(state: self)
    }

    // The existing receipt verifier owns photo identity, copy selection and
    // label rights. Derive every panel from the same verified round, including
    // on a cold launch, and never resolve an unmatched row by filename.
    private func refreshClientFeedback(sourceLabel: String? = nil, galleryTitle: String? = nil) {
        guard let report = clientReport, report.block == nil, let receipt = report.receipt,
              let active = clientHistory.active, active.receipt == receipt else {
            clientFeedbackReview = nil
            return
        }
        let missing = Set(report.unmatchedRows)
        let rows = receipt.rows.compactMap { row -> ClientFeedbackItem? in
            guard row.picked || row.rating > 0 || row.hasNote || row.issue != nil else { return nil }
            let proof = row.issue == nil ? report.feedback[row.id] : nil
            let id = proof?.delivery.itemID
            let status: ClientFeedbackItem.MatchStatus
            if proof != nil {
                status = !receipt.selected(row) && row.rating == 0 ? .noteOnly : .matched
            } else {
                status = missing.contains(row.rowLabel) ? .unmatched : .needsConfirmation
            }
            return ClientFeedbackItem(id: row.id, photoItemID: id, fileName: proof?.url.lastPathComponent ?? row.filename,
                                      picked: row.picked, rating: row.rating, note: row.note, clientName: row.clientName ?? "",
                                      matchStatus: status)
        }
        let previous = clientFeedbackReview.flatMap {
            $0.galleryID == receipt.galleryID && $0.importedAt == active.date ? $0 : nil
        }
        clientFeedbackReview = ClientFeedbackReview(galleryID: receipt.galleryID, title: galleryTitle ?? previous?.title ?? receipt.title,
            sourceLabel: sourceLabel ?? previous?.sourceLabel ?? L10n.tr("客户回执"), importedAt: active.date,
            items: rows, summaryText: report.summaryText)
    }

    @Published var showClientReceipts = false
    var batchFromClientReceipt = false
    var clientMappingDirectory = ProofingExporter.defaultMappingDirectory
    private var changingClientMarks = false
    private var clientStore: ClientReceiptStore? {
        folder.map { ClientReceiptStore(folder: $0, mappingDirectory: clientMappingDirectory) }
    }
    var canUndoClientMarks: Bool { clientHistory.undoRound != nil }
    @Published private(set) var clientDelivery: ClientDeliverySession? { didSet { visibleCache = nil } }
    var clientSelectionIDs: Set<UUID> { clientDelivery?.ids ?? [] }

    @discardableResult
    private func commitHistory(_ changes: ClientReceiptHistory, recoveringFromCSV: Bool = false) -> Bool {
        do {
            guard let store = clientStore else { throw CocoaError(.fileWriteUnknown) }
            clientHistory = try store.commit(changes, recoveringFromCSV: recoveringFromCSV)
            return true
        } catch {
            flagRejectedSession()
            workflowError = L10n.tr("回执记录已变化或无法保存。请重新打开文件夹核对记录，再导入回执。")
            status = workflowError ?? ""
            return false
        }
    }

    private func restoreClientHistory(_ saved: ClientReceiptStore.Restore) {
        clientHistory = saved.history
        clientReport = saved.report
        clientDelivery = saved.report.map { ClientDeliverySession(report: $0, folder: folder) }
        if saved.failed || saved.history.rejected { flagRejectedSession() }
        if saved.failed {
            workflowError = L10n.tr("无法核验回执或图库映射，已暂停客户交付。请检查原图库映射或重新导入有效 CSV。损坏的记录会保留备份。")
        }
        if clientSelectionIDs.isEmpty { filterClientSelection = false }
    }

    func showClientSelection() {
        guard !clientSelectionIDs.isEmpty, !folderLoading else { return }
        clearAllPhotoFilters()
        filterClientSelection = true
        if let first = visiblePhotoIndices.first, current.map({ clientSelectionIDs.contains($0.id) }) != true {
            select(first)
        }
    }

    /// Switching rounds verifies identity again, without reapplying any marks.
    func activateClientRound(_ id: UUID) async {
        guard !jobRunning, !folderLoading, !syncRunning, !metadataWriting, cropSession == nil,
              let round = clientHistory.rounds.first(where: { $0.id == id }) else { return }
        let snapshot = items
        let generation = folderScanGeneration
        let revision = clientHistory.revision
        let directory = clientMappingDirectory
        let worker = Task.detached(priority: .userInitiated) {
            round.verify(items: snapshot, directory: directory)
        }
        let report = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled, generation == folderScanGeneration, revision == clientHistory.revision,
              !jobRunning, !folderLoading, !metadataWriting, !syncRunning, cropSession == nil else { return }
        guard report.block == nil else {
            rejectClientReceipt()
            workflowError = report.warning
            return
        }
        var updated = clientHistory
        updated.activeID = id
        guard commitHistory(updated) else { return }
        clientReport = report
        clientDelivery = ClientDeliverySession(report: report, folder: folder)
        clientDelivery?.rejected = updated.rejected
        if clientSelectionIDs.isEmpty { filterClientSelection = false }
        status = clientDelivery?.summary ?? ""
    }

    func setReceiptNote(_ sequence: String, handled: Bool) {
        guard let round = clientHistory.active,
              round.receipt.rows.contains(where: { $0.id == sequence && $0.hasNote }) else { return }
        var updated = clientHistory
        updated.editRound(round.id) { row in
            if handled { row.handled.insert(sequence) } else { row.handled.remove(sequence) }
        }
        commitHistory(updated)
    }

    func approveReceiptEdit(_ sequence: String, digest: Data) {
        _ = approveReceiptEdits([sequence: digest])
    }

    func approveReceiptEdits(_ edits: [String: Data]) -> Bool {
        guard let round = clientHistory.active, let report = clientReport, !edits.isEmpty,
              clientDelivery?.rejected == false else { return false }
        for (sequence, digest) in edits {
            guard report.currentEdits[sequence] == digest, round.changed(sequence, report: report),
                  let proof = report.feedback[sequence], clientSelectionIDs.contains(proof.delivery.itemID),
                  let item = libraryItem(id: proof.delivery.itemID), proof.stillMatches(item) else { return false }
        }
        var updated = clientHistory
        updated.editRound(round.id) { $0.approvedEdits.merge(edits, uniquingKeysWith: { _, latest in latest }) }
        return commitHistory(updated)
    }

    /// Refresh recipes without introducing photos that have failed a previous
    /// source verification. Use the active editor's unsaved version, if any.
    func refreshClientEdits() async {
        guard let report = clientReport, let session = clientDelivery, !session.rejected else { return }
        let openID = loadedPhotoID == current?.id ? loadedPhotoID : nil
        let openParams = params
        let targets = report.feedback.compactMapValues { libraryItem(id: $0.delivery.itemID) }
        let worker = Task.detached(priority: .userInitiated) { () -> [String: Data] in
            var current: [String: Data] = [:]
            for (sequence, photo) in targets {
                if Task.isCancelled { break }
                guard report.sentEdits[sequence] != nil, report.feedback[sequence]?.stillMatches(photo) == true else { continue }
                current[sequence] = try? ProofingExporter.editDigest(
                    openID == photo.id ? openParams : ProofingExporter.resolvedParams(for: photo))
            }
            return current
        }
        let digests = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled, clientDelivery?.id == session.id, !folderLoading else { return }
        clientReport?.currentEdits = digests
    }

    /// Clearing a filter never drops delivery verification. Leave the history
    /// and undo rights in place when explicitly returning to regular export.
    func endClientDelivery() {
        guard !jobRunning, !folderLoading else { return }
        var updated = clientHistory
        updated.activeID = nil
        updated.rejected = false
        if updated.revision != nil && !commitHistory(updated) { return }
        filterClientSelection = false
        clientDelivery = nil
        clientReport = nil
        status = L10n.tr("已切回普通导出。照片色标未改变。")
    }

    /// Recheck off the main thread when a client export sheet is opened.
    /// The worker still checks each file again while exporting.
    func reviewClientDelivery() async {
        guard let receipt = clientDelivery, !receipt.rejected, !receipt.ids.isEmpty, !folderLoading else { return }
        let snapshot = items
        let generation = folderScanGeneration
        let worker = Task.detached(priority: .userInitiated) { receipt.rechecked(against: snapshot) }
        let checked = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled, generation == folderScanGeneration, clientDelivery?.id == receipt.id,
              clientDelivery?.rejected == false, checked.ids != receipt.ids else { return }
        clientDelivery = checked
        if checked.ids.isEmpty { filterClientSelection = false }
    }

    private func rejectClientReceipt() {
        var changes = clientHistory
        changes.rejected = true
        if folder != nil { commitHistory(changes) }
        flagRejectedSession()
    }

    private func flagRejectedSession() {
        var session = clientDelivery ?? ClientDeliverySession(
            report: ProofingImportReport(matchedItemIDs: [], unmatchedRows: []), folder: folder)
        session.rejected = true
        clientDelivery = session
    }

    @Published var filterClientSelection = false { didSet { visibleCache = nil } }
    @Published var pendingEmptyReceipt: ProofingImportReport?

    @discardableResult
    func acceptEmptyReceipt() -> Bool {
        guard let report = pendingEmptyReceipt, !jobRunning, !folderLoading, !metadataWriting,
              !syncRunning, cropSession == nil, report.receipt?.choices.isEmpty == true else { return false }
        pendingEmptyReceipt = nil
        let result = applyProofingSelection(report)
        guard result.block == nil else {
            workflowError = result.warning
            return false
        }
        return true
    }

    @Published var items: [PhotoItem] = [] {
        didSet {
            photoAgent.selectionChanged(current?.id)
            if !isPublishingDisplayOnly {
                cachedFacetSummary = nil
                visibleCache = nil
                rowLookup = nil
                orderedLibrary = nil
                searchMatches = nil
                libraryGeneration &+= 1
            }
        }
    }
    @Published var currentIndex: Int = 0 { didSet { photoAgent.selectionChanged(current?.id) } }
    private var suppressFilterCrossSync = false
    private var preferredNextVisiblePhotoID: UUID? = nil
    private var preferredPrevVisiblePhotoID: UUID? = nil
    var activeWindowTokens = Set<UUID>()

    var lastCullBatchUndo: [UUID: PhotoMetadataRequest.Restoration] = [:] {
        didSet { canUndoLastCullBatch = !lastCullBatchUndo.isEmpty }
    }
    @Published private(set) var canUndoLastCullBatch: Bool = false
    var queuedMetadata: [PhotoMetadataRequest] = []
    @Published var metadataWriting = false
    @Published var failedKeyword: String?

    @Published var filterRating: Int = 0 {
        didSet {
            visibleCache = nil
            guard !suppressFilterCrossSync else { return }
            preferredNextVisiblePhotoID = nil; preferredPrevVisiblePhotoID = nil
            if filterRating > 0 && !filterExactRatings.isEmpty {
                suppressFilterCrossSync = true
                filterExactRatings.removeAll()
                suppressFilterCrossSync = false
            }
        }
    }
    @Published var filterExactRatings: Set<Int> = [] {
        didSet {
            visibleCache = nil
            guard !suppressFilterCrossSync else { return }
            preferredNextVisiblePhotoID = nil; preferredPrevVisiblePhotoID = nil
            if !filterExactRatings.isEmpty && filterRating > 0 {
                suppressFilterCrossSync = true
                filterRating = 0
                suppressFilterCrossSync = false
            }
        }
    }
    @Published var filterPicked = false {
        didSet {
            visibleCache = nil
            guard !suppressFilterCrossSync else { return }
            preferredNextVisiblePhotoID = nil; preferredPrevVisiblePhotoID = nil
            if filterPicked && (filterFlag == .rejected || filterFlag == .unflagged) {
                suppressFilterCrossSync = true
                filterFlag = .all
                suppressFilterCrossSync = false
            }
        }
    }
    @Published var filterColorLabel: ColorLabel? = nil { didSet { visibleCache = nil } }
    @Published var filterPersonClusterID: UUID? = nil { didSet { visibleCache = nil } }
    @Published var personClusters: [PersonCluster] = [] {
        didSet {
            if filterPersonClusterID != nil { visibleCache = nil }
        }
    }
    @Published var faceIndexingRunning = false
    @Published var faceIndexingProgress: Double = 0
    @Published var faceClusterThreshold: Double = 0.55
    private var faceIndexTask: Task<Void, Never>? = nil
    private var faceIndexCancellation: WorkspaceCancellation? = nil
    private var faceIndexGeneration: UInt64 = 0
    @Published var hideRejected = false {
        didSet {
            visibleCache = nil
            guard !suppressFilterCrossSync else { return }
            preferredNextVisiblePhotoID = nil; preferredPrevVisiblePhotoID = nil
            if hideRejected && filterFlag == .rejected {
                suppressFilterCrossSync = true
                filterFlag = .all
                suppressFilterCrossSync = false
            }
        }
    }
    @Published var filterCamera: String? = nil {
        didSet {
            visibleCache = nil
            guard !suppressFilterCrossSync else { return }
            if filterCamera != nil && !filterCameras.isEmpty {
                suppressFilterCrossSync = true
                filterCameras.removeAll()
                suppressFilterCrossSync = false
            }
        }
    }
    @Published var filterCameras: Set<String> = [] {
        didSet {
            visibleCache = nil
            guard !suppressFilterCrossSync else { return }
            if !filterCameras.isEmpty && filterCamera != nil {
                suppressFilterCrossSync = true
                filterCamera = nil
                suppressFilterCrossSync = false
            }
        }
    }
    @Published var filterCameraSerials: Set<String> = [] { didSet { visibleCache = nil } }
    @Published var filterLens: String? = nil {
        didSet {
            visibleCache = nil
            guard !suppressFilterCrossSync else { return }
            if filterLens != nil && !filterLenses.isEmpty {
                suppressFilterCrossSync = true
                filterLenses.removeAll()
                suppressFilterCrossSync = false
            }
        }
    }
    @Published var filterLenses: Set<String> = [] {
        didSet {
            visibleCache = nil
            guard !suppressFilterCrossSync else { return }
            if !filterLenses.isEmpty && filterLens != nil {
                suppressFilterCrossSync = true
                filterLens = nil
                suppressFilterCrossSync = false
            }
        }
    }
    @Published var filterOrientation: PhotoOrientation? = nil { didSet { visibleCache = nil } }
    @Published var filterFocalRanges: Set<PhotoFocalRange> = [] { didSet { visibleCache = nil } }
    @Published var filterFocalLengths: Set<Int> = [] { didSet { visibleCache = nil } }
    @Published var filterFormat: String? = nil { didSet { visibleCache = nil } }
    @Published var filterFormats: Set<String> = [] { didSet { visibleCache = nil } }
    @Published var filterDateDay: String? = nil { didSet { visibleCache = nil } }
    @Published var filterFlag: PhotoFlagFilter = .all {
        didSet {
            visibleCache = nil
            guard !suppressFilterCrossSync else { return }
            preferredNextVisiblePhotoID = nil; preferredPrevVisiblePhotoID = nil
            if filterFlag == .rejected && hideRejected {
                suppressFilterCrossSync = true
                hideRejected = false
                suppressFilterCrossSync = false
            }
        }
    }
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
    /// NEW-01：拖放负载（仅本进程 via NSItemProvider ownProcess）。不再用跨瞬间残留的全局 ID 数组。
    struct PhotoDropItem: Codable, Equatable {
        var id: UUID
        var path: String
        var virtualCopyID: UUID?
        /// 起拖时的文件身份（dev:ino:size:regular）。执行前必须与路径上的当前文件一致。
        var fileIdentity: String? = nil
    }
    struct PhotoDropPayload: Codable, Equatable {
        static let typeIdentifier = "com.zeno.phos.photo-drop.v1"
        var token: UUID
        var sourceWindow: String
        var items: [PhotoDropItem]
        /// 源窗口已知的相机卡/只读根（甲知道是卡、乙未刷新卡列表时仍只复制）。
        var protectedRoots: [String] = []
    }
    /// 绑定本窗口最新发出的内部拖放负载。
    let dropSourceWindowIdentity: String = UUID().uuidString
    /// 读取 provider / 执行整理期间为 true（防两次快速投放并发处理 + 串单）。
    @Published var photoDropInFlight: Bool = false
    /// 本次 drop 的 task token（迟到结果比对用）。
    var dropTaskToken: UUID? = nil
    /// 本次 drop 的取消对象（从读取 provider 阶段即可取消）。
    var dropCancellation: WorkspaceCancellation? = nil
    /// 本 AppState 的宿主窗口（由 WorkspaceWindowModel.window 同步；headless 为 nil）。
    weak var hostWindow: NSWindow? = nil
    /// provider 读取上限（秒）；测试可调小。超时按读取失败处理。
    static var dropProviderTimeoutSeconds: Double = 5
    /// 未决编辑的确认钩子（headless 测试注入；nil 且无可见窗口时拒绝移动，保证不静默丢草稿）。
    static var dropPendingEditConfirmationHandler: ((AppState, URL) -> Bool)? = nil
    @Published var pendingOrganizePhotoIDs: [UUID]? = nil
    @Published var sortKey: PhotoSortKey = .fileName {
        didSet {
            visibleCache = nil
            orderedLibrary = nil
            // Q05：相似排序开启时，选择任何普通排序都退出相似模式（同键再选也算明确选择）。
            if similarPhotoTargetID != nil { exitSimilarSort() }
        }
    }
    @Published var sortAscending: Bool = true {
        didSet {
            visibleCache = nil
            orderedLibrary = nil
            guard oldValue != sortAscending else { return }
            if similarPhotoTargetID != nil {
                // Q05：相似度排序下箭头就是相似度首尾方向，状态提示随方向更新。
                status = similarSortStatusMessage()
            } else if similarSortWasActive, status.hasPrefix("已退出相似排序") {
                status = "已退出相似排序 · 当前按「\(sortKey.title)」\(sortAscending ? "升序" : "降序")"
            }
        }
    }
    @Published var stackBursts: Bool = false
    @Published var expandedBurstGroups: Set<Int> = []
    @Published var favoriteFolders: [URL] = BridgeFolderStore.loadFavorites()
    @Published var recentFolders: [URL] = BridgeFolderStore.loadRecents()
    private var suppressSubfolderRescan = false
    @Published var includeSubfolders = false {
        didSet {
            if oldValue != includeSubfolders, !suppressSubfolderRescan, folder != nil {
                reloadCurrentFolderForSubfolderToggle()
            }
        }
    }
    @Published var searchText = "" {
        didSet {
            searchWorker?.cancel()
            searchWorker = nil
            searchGeneration &+= 1
            if searchDraft != nil { searchDraft = nil }
            searchMatches = nil
            visibleCache = nil
        }
    }
    @Published var folderLoading = false
    @Published var folderFailure: String?
    @Published var thumbnailFailures: Set<UUID> = []
    let workMetrics = WorkspaceWorkMetrics()
    var finishPendingPhotoEdit: (() -> Void)?
    @Published var pendingPhotoEditID: UUID?
    @Published var parameterInputGeneration: UInt = 0
    lazy var parameterEdits = ParameterEditCoordinator(state:self)
    lazy var parameterNudge = ParameterNudgeController(state: self)
    lazy var shortcutStore = ShortcutKeymapStore.shared
    let inspectorUI = WorkspaceInspectorState()
    @Published var presetImport = WorkspacePresetImport.Status()
    private var savedSidecarFingerprint: PersistedPhotoSnapshot?
    // Survives a failed write until the user retries or explicitly discards the edit.
    private var deferredSavePhotoID: UUID?
    private(set) var loadedPhotoID: UUID?
    @Published var currentKeywords: [String] = []
    var currentVirtualCopies: [VirtualCopy] = []
    private var lastDecodedRawLensCorrection: Bool?
    private var lastDecodedRawMode: RawDecoderMode = .auto
    private var lastDecodedLibRawHL: Int = 5
    private var lastDecodedUseCameraSpace: Bool = false
    private var lastDecodedSceneLinear: Bool = false
    private var lastDecodedNeutralTone: Bool = false
    private(set) var loadedSourceVersion: PhotoSourceStamp?
    var availableCameras: [String] {
        facetSummary.cameraCounts.map(\.name).sorted()
    }
    var availableLenses: [String] {
        facetSummary.lensCounts.map(\.name).sorted()
    }
    // Reuse only across updates unrelated to membership or order (including thumbnail arrivals).
    private struct VisibleCache {
        let indices: [Int]
        let positions: [Int]
        let idSet: Set<UUID>
    }
    private var visibleCache: VisibleCache?
    private var rowLookup: PhotoLibraryLookup?
    private var orderedLibrary: [Int]?
    private var libraryGeneration: UInt64 = 0
    private var searchGeneration: UInt64 = 0
    private var searchWorker: Task<Void, Never>?
    private var searchMatches: Set<UUID>?
    @Published private var searchDraft: String?

    private var libraryLookup: PhotoLibraryLookup {
        if let rowLookup { return rowLookup }
        let lookup = PhotoLibraryLookup(items)
        rowLookup = lookup
        attachedThumbnailIDs = lookup.attached
        displayedCopyRequests = displayedCopyRequests.filter { lookup.attached.contains($0.key) }
        return lookup
    }

    private func indices(forCanonicalPath key: String) -> [Int] {
        let lookup = libraryLookup
        if let paths = lookup.byCanonicalPath { return paths[key] ?? [] }
        var paths: [String: [Int]] = [:]
        var directories = PhotoFileKey.DirectoryCache()
        for (url, indices) in lookup.byURL {
            let resolved = url.resolvingSymlinksInPath()
            let path = PhotoFileKey.path(resolved, sensitive: directories.sensitive(for: resolved))
            paths[path, default: []].append(contentsOf: indices)
        }
        rowLookup?.byCanonicalPath = paths
        return paths[key] ?? []
    }

    func indices(forSource url: URL) -> [Int] {
        if let exact = libraryLookup.byURL[url] { return exact }
        // AppKit can hand back /var or /tmp while the scan uses /private.
        // Match the scanned path and the volume's case semantics on misses only.
        return indices(forCanonicalPath: Self.canonicalPathKey(url))
    }
    func libraryItem(id: UUID) -> PhotoItem? { libraryLookup.byID[id].map { items[$0] } }

    // Rows stay in their original slots. Invalidate only indexes affected by actual changes.
    func publishPhotoMetadata(_ updates: [Int: PhotoItem]) {
        var visible = false, reorder = false, search = false
        var changes: [(Int, PhotoItem)] = []
        var manualColors = Set<UUID>()
        for (index, row) in updates where items.indices.contains(index) {
            let old = items[index]
            guard old.id == row.id, old.url == row.url, old != row else { continue }
            if !changingClientMarks, old.colorLabel == .green, row.colorLabel != .green,
               clientHistory.rounds.contains(where: { $0.marks[row.id] != nil }) {
                manualColors.insert(row.id)
            }
            let keywordsChanged = old.keywords != row.keywords
            let nameChanged = old.virtualCopyName != row.virtualCopyName
            search = search || keywordsChanged || nameChanged
            reorder = reorder || (sortKey == .rating && old.rating != row.rating)
                || (sortKey == .colorLabel && old.colorLabel != row.colorLabel)
            visible = visible || keywordsChanged || nameChanged || old.rating != row.rating || old.picked != row.picked
                || old.rejected != row.rejected || old.colorLabel != row.colorLabel
            changes.append((index, row))
        }
        guard !changes.isEmpty else { return }
        if !manualColors.isEmpty {
            var updated = clientHistory
            updated.disown(manualColors)
            commitHistory(updated)
        }
        if visible { cachedFacetSummary = nil; visibleCache = nil }
        if reorder { orderedLibrary = nil }
        if search { libraryGeneration &+= 1; searchMatches = nil }
        isPublishingDisplayOnly = true
        defer { isPublishingDisplayOnly = false }
        if changes.count == 1 {
            items[changes[0].0] = changes[0].1
        } else {
            var rows = items
            for (index, value) in changes { rows[index] = value }
            items = rows
        }
    }

    // Direct assignments (including commands) are synchronous. Only typing into the
    // search controls uses a separate draft while the immutable snapshot is matched.
    var librarySearchInput: String {
        get { searchDraft ?? searchText }
        set { updateSearchInput(newValue) }
    }

    private func updateSearchInput(_ value: String) {
        searchWorker?.cancel()
        searchGeneration &+= 1
        let query = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard items.count >= 500, !query.isEmpty, value != searchText else {
            searchText = value
            return
        }
        let ticket = searchGeneration, generation = libraryGeneration
        let snapshot = items, metrics = cullMetrics
        searchDraft = value
        searchWorker = Task.detached(priority: .userInitiated) { [weak self] in
            do { try await Task.sleep(nanoseconds: 65_000_000) } catch { return }
            let search = SemanticSearchEngine.Query(query)
            var ids = Set<UUID>()
            for item in snapshot {
                if Task.isCancelled { return }
                if item.matchesLibraryQuery(query, search: search, metrics: metrics[item.id]) {
                    ids.insert(item.id)
                }
            }
            if Task.isCancelled { return }
            await self?.commitSearch(value, matching: ids, ticket: ticket, generation: generation)
        }
    }

    private func commitSearch(_ value: String, matching ids: Set<UUID>, ticket: UInt64, generation: UInt64) {
        guard searchGeneration == ticket else { return }
        guard libraryGeneration == generation else { updateSearchInput(value); return }
        searchText = value
        searchMatches = ids
    }


    var visiblePhotoIDSet: Set<UUID> {
        _ = visiblePhotoIndices
        return visibleCache?.idSet ?? []
    }
    var visiblePhotoIndices: [Int] {
        if let visibleCache { return visibleCache.indices }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let search = SemanticSearchEngine.Query(query)
        let personPathSet: Set<String>? = filterPersonClusterID.map { pid in
            if let cluster = personClusters.first(where: { $0.id == pid }) {
                return Set(cluster.photoPaths)
            }
            return []
        }
        let bySimilarity = similarPhotoTargetID != nil && !similarPhotoOrder.isEmpty
        let order = bySimilarity ? Array(items.indices) : allPhotoIndicesInCurrentSortOrder
        var filtered = order
        if hasActivePhotoFilter {
            let rows = items, scores = cullMetrics, matches = searchMatches
            let cullingFilter = self.cullingFilter
            let filterFlag = self.filterFlag
            let filterExactRatings = self.filterExactRatings
            let filterRating = self.filterRating
            let clientIDs = filterClientSelection ? clientSelectionIDs : nil
            let clientNotedIDs = filterClientNoted ? clientNotedPhotoIDs : nil
            let filterPicked = self.filterPicked
            let filterColorLabel = self.filterColorLabel
            let hideRejected = self.hideRejected
            let filterCameras = self.filterCameras
            let filterCamera = self.filterCamera
            let filterCameraSerials = self.filterCameraSerials
            let filterLenses = self.filterLenses
            let filterLens = self.filterLens
            let filterOrientation = self.filterOrientation
            let filterFocalRanges = self.filterFocalRanges
            let filterFocalLengths = self.filterFocalLengths
            let filterFormats = self.filterFormats
            let filterFormat = self.filterFormat
            let filterDateDay = self.filterDateDay
            let filterKeyword = self.filterKeyword
            let filterProtectedOnly = self.filterProtectedOnly
            filtered = order.filter {
                let it = rows[$0]
                let cm = scores[it.id]
                let cullOK: Bool
                switch cullingFilter {
                case .all:
                    cullOK = true
                case .bestShots:
                    cullOK = cm?.isBestShotCandidate == true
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
                       (clientIDs?.contains(it.id) ?? true) &&
                       (clientNotedIDs?.contains(it.id) ?? true) &&
                       (!filterPicked || it.picked) &&
                       (filterColorLabel == nil || it.colorLabel == filterColorLabel) &&
                       (personPathSet == nil || personPathSet!.contains(it.url.standardizedFileURL.path)) &&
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
                       (query.isEmpty || (matches?.contains(it.id) ?? it.matchesLibraryQuery(query, search: search, metrics: cm)))
            }
        }
        if similarPhotoTargetID != nil, !similarPhotoOrder.isEmpty {
            let rank = Dictionary(uniqueKeysWithValues: similarPhotoOrder.enumerated().map { ($1, $0) })
            filtered.sort { a, b in
                let ra = rank[items[a].id] ?? Int.max
                let rb = rank[items[b].id] ?? Int.max
                if ra == rb { return a < b }
                // Q05：相似度也是一种排序方式，箭头方向就是首尾次序。
                return sortAscending ? ra < rb : ra > rb
            }
        }
        var positions = Array(repeating: -1, count: items.count)
        var idSet = Set<UUID>()
        idSet.reserveCapacity(filtered.count)
        for (position, index) in filtered.enumerated() {
            positions[index] = position
            idSet.insert(items[index].id)
        }
        visibleCache = VisibleCache(indices: filtered, positions: positions, idSet: idSet)
        return filtered
    }
    /// 按当前 `sortKey` / `sortAscending` 给任意下标集合排序（不受搜索/筛选/相似排序影响）。
    /// Q02：文件名先比末级文件名，同名再比完整路径；完全同值时保持传入顺序，虚拟副本与主片仍相邻。
    func sortedPhotoIndices(_ indices: [Int]) -> [Int] {
        PhotoLibraryLookup.order(indices, rows: items, sortKey: sortKey, sortAscending: sortAscending, cullMetrics: cullMetrics)
    }
    /// 当前目录「全部」照片按当前排序的次序列出（不看筛选/搜索/相似结果）。
    /// Q03：重命名与导出的「全部」范围改用这份次序，与「当前筛选结果」在同一组文件上编号一致。
    var allPhotoIndicesInCurrentSortOrder: [Int] {
        if let orderedLibrary { return orderedLibrary }
        let sorted = sortedPhotoIndices(Array(items.indices))
        orderedLibrary = sorted
        return sorted
    }
    var allPhotosInCurrentSortOrder: [PhotoItem] { allPhotoIndicesInCurrentSortOrder.map { items[$0] } }
    var hasActivePhotoFilter: Bool {
        filterRating > 0
            || !filterExactRatings.isEmpty
            || filterPicked
            || filterClientSelection || filterClientNoted
            || filterFlag != .all
            || filterColorLabel != nil
            || filterPersonClusterID != nil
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
        if clientDelivery?.block != nil { return .client }
        if !visibleSelectedPhotos.isEmpty { return .selected }
        if filterClientSelection || filterClientNoted { return .filtered }
        if clientDelivery != nil { return .client }
        if hasActivePhotoFilter { return .filtered }
        return .all
    }

    var availableBatchScopes: [BatchExportScope] {
        BatchExportScope.allCases.filter { $0 != .client || clientDelivery != nil }
    }

    func usesClientSelection(_ scope: BatchExportScope?) -> Bool {
        if scope == .all { return false }
        if scope == .client || filterClientSelection { return true }
        return clientDelivery?.block != nil
    }

    func clientExportBlock(_ scope: BatchExportScope?) -> String? {
        guard usesClientSelection(scope) else { return nil }
        guard let session = clientDelivery else { return L10n.tr("请先导入有效的客户回执。") }
        if let block = session.block { return block }
        if let missing = session.ids.first(where: { libraryLookup.byID[$0] == nil }),
           let proof = session.proofs[missing] {
            return proof.reference + " · " + L10n.tr("原片或副本需确认。请找回原片或副本，再重新导入客户回执。")
        }
        return nil
    }
    var shouldUseBatchForSmartExport: Bool {
        !visibleSelectedPhotos.isEmpty
    }
    func exportItems(for scope: BatchExportScope) -> [PhotoItem] {
        if clientExportBlock(scope) != nil { return [] }
        switch scope {
        case .client:
            let ids = clientSelectionIDs
            return allPhotoIndicesInCurrentSortOrder.compactMap { ids.contains(items[$0].id) ? items[$0] : nil }
        case .selected:
            return visibleSelectedPhotos
        case .filtered:
            return visiblePhotoIndices.map { items[$0] }
        case .picked:
            return visiblePhotos.filter(\.picked)
        case .all:
            return allPhotoIndicesInCurrentSortOrder.map { items[$0] }
        }
    }
    /// 交付任务（选片网页 / 联系表）沿用 5.0.3 checked-vs-visible 口径：有可见勾选走勾选，否则走全部可见。
    var deliverableTargetItems: [PhotoItem] {
        !visibleSelectedPhotos.isEmpty ? exportItems(for: .selected) : exportItems(for: .filtered)
    }

    private func deliveryChecks(for targets: [PhotoItem]) -> [ExportSourceVerification] {
        let loaded = loadedExportSource
        let proofs = clientDelivery?.proofs ?? [:]
        return targets.compactMap { item in
            let proof = proofs[item.id]
            let open = loaded?.url.standardizedFileURL == item.url.standardizedFileURL
            guard open || proof != nil else { return nil }
            return ExportSourceVerification(id: item.id, url: item.url, copy: item.virtualCopyID,
                                            stamp: open ? loaded?.stamp : proof?.stamp, client: proof)
        }
    }

    // MARK: - F3 交付（选片网页 / CSV 回读 / 联系表）
    func startProofingExport(to parentDir: URL, options: ProofingOptions) {
        let targets = deliverableTargetItems
        guard !targets.isEmpty, !jobRunning, batchTask == nil else { return }
        guard requireWritableDestination(parentDir), confirmExportTargets(targets, scope: .filtered),
              saveCurrent() else { return }
        let checks = deliveryChecks(for: targets)
        var frozenParams: [UUID: EditParams] = [:]
        if let curID = current?.id {
            frozenParams[curID] = params
        }
        let watermarkTemplate = exportSettings
        let cancellation = WorkspaceCancellation()
        jobCancellation = cancellation
        batchRunning = true
        batchProgress = 0
        status = "正在导出选片网页（\(targets.count) 张）…"
        let progressOwner = AppProgressOwner(self)
        batchTask = Task { [weak self] in
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try ProofingExporter.export(
                        items: targets,
                        to: parentDir,
                        options: options,
                        watermarkTemplate: watermarkTemplate,
                        frozenParamsByItemID: frozenParams,
                        sourceChecks: checks,
                        onProgress: { p in
                            Task { @MainActor in
                                guard let progressState = progressOwner.value, progressState.jobCancellation === cancellation, !cancellation.cancelled else { return }
                                progressState.batchProgress = p
                            }
                        },
                        shouldCancel: { cancellation.cancelled }
                    )
                }.value
                await MainActor.run { [weak self] in
                    guard let self, self.jobCancellation === cancellation else { return }
                    let wasCancelled = cancellation.cancelled
                    self.batchRunning = false
                    self.jobCancellation = nil
                    self.batchTask = nil
                    if wasCancelled {
                        self.status = "已取消选片网页导出"
                        return
                    }
                    self.batchProgress = 1
                    self.status = "已导出选片网页：\(result.exportedCount) 张"
                    NSWorkspace.shared.activateFileViewerSelecting([result.indexHTMLURL])
                }
            } catch is CancellationError {
                await MainActor.run { [weak self] in
                    guard let self, self.jobCancellation === cancellation else { return }
                    self.batchRunning = false
                    self.jobCancellation = nil
                    self.batchTask = nil
                    self.status = "已取消选片网页导出"
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self, self.jobCancellation === cancellation else { return }
                    self.batchRunning = false
                    self.jobCancellation = nil
                    self.batchTask = nil
                    self.workflowError = error.localizedDescription
                    self.status = "选片网页导出失败：\(error.localizedDescription)"
                }
            }
        }
    }

    func startContactSheetExport(to outputURL: URL, options: ContactSheetOptions, jpegPreviewOnly: Bool = false) {
        let targets = deliverableTargetItems
        guard !targets.isEmpty, !jobRunning else { return }
        guard requireWritableDestination(outputURL), confirmExportTargets(targets, scope: .filtered) else { return }
        let checks = deliveryChecks(for: targets)
        let cancellation = WorkspaceCancellation()
        jobCancellation = cancellation
        batchRunning = true
        batchProgress = 0
        status = jpegPreviewOnly ? "正在导出联系表预览…" : "正在生成联系表 PDF…"
        let progressOwner = AppProgressOwner(self)
        batchTask = Task { [weak self] in
            do {
                let finalURL: URL
                let summary: String
                if jpegPreviewOnly {
                    finalURL = try await Task.detached(priority: .userInitiated) {
                        try ContactSheetRenderer.renderFirstPagePreviewJPEG(
                            items: targets,
                            to: outputURL,
                            options: options,
                            sourceChecks: checks,
                            shouldCancel: { cancellation.cancelled }
                        )
                    }.value
                    summary = "已导出联系表 JPEG 预览：\(finalURL.lastPathComponent)"
                } else {
                    let result = try await Task.detached(priority: .userInitiated) {
                        try ContactSheetRenderer.renderPDF(
                            items: targets,
                            to: outputURL,
                            options: options,
                            sourceChecks: checks,
                            onProgress: { p in
                                Task { @MainActor in
                                    guard let progressState = progressOwner.value, progressState.jobCancellation === cancellation, !cancellation.cancelled else { return }
                                    progressState.batchProgress = p
                                }
                            },
                            shouldCancel: { cancellation.cancelled }
                        )
                    }.value
                    finalURL = result.outputURL
                    summary = "已导出联系表：\(result.photoCount) 张 · \(result.pageCount) 页"
                }
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    guard self.jobCancellation === cancellation else { return }
                    let wasCancelled = cancellation.cancelled
                    self.batchRunning = false
                    self.jobCancellation = nil
                    self.batchTask = nil
                    if wasCancelled {
                        self.status = "已取消联系表导出"
                        return
                    }
                    self.batchProgress = 1
                    self.status = summary
                    NSWorkspace.shared.activateFileViewerSelecting([finalURL])
                }
            } catch is CancellationError {
                await MainActor.run { [weak self] in
                    guard let self, self.jobCancellation === cancellation else { return }
                    self.batchRunning = false
                    self.jobCancellation = nil
                    self.batchTask = nil
                    self.status = "已取消联系表导出"
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self, self.jobCancellation === cancellation else { return }
                    self.batchRunning = false
                    self.jobCancellation = nil
                    self.batchTask = nil
                    if cancellation.cancelled {
                        self.status = "已取消联系表导出"
                    } else {
                        self.workflowError = error.localizedDescription
                        self.status = "联系表导出失败：\(error.localizedDescription)"
                    }
                }
            }
        }
    }

    @discardableResult
    func importProofingSelection(from csvURL: URL, mappingDirectory: URL? = nil,
                                 confirmEmpty: Bool = false) async -> ProofingImportReport? {
        await importProofingFeedback(.csv(csvURL), mappingDirectory: mappingDirectory, confirmEmpty: confirmEmpty)
    }

    @discardableResult
    func importProofingSelections(galleryID: String, selections: [ProofingClientSelection],
                                  mappingDirectory: URL? = nil, sourceLabel: String? = nil,
                                  galleryTitle: String? = nil) async -> ProofingImportReport? {
        let result = await importProofingFeedback(.online(galleryID, selections), mappingDirectory: mappingDirectory, confirmEmpty: true)
        if let result, result.block == nil, result.receipt == clientHistory.active?.receipt {
            refreshClientFeedback(sourceLabel: sourceLabel ?? L10n.tr("在线回执"), galleryTitle: galleryTitle)
        }
        return result
    }

    private enum ProofingFeedback: Sendable {
        case csv(URL)
        case online(String, [ProofingClientSelection])
    }

    private func importProofingFeedback(_ feedback: ProofingFeedback, mappingDirectory: URL?,
                                         confirmEmpty: Bool) async -> ProofingImportReport? {
        guard !jobRunning, !folderLoading, !metadataWriting, cropSession == nil else {
            workflowError = L10n.tr("请先完成当前操作，再导入客户选择。")
            return nil
        }
        let snapshot = items
        let generation = folderScanGeneration
        let initialFolder = folder
        if let directory = mappingDirectory, directory != clientMappingDirectory {
            clientMappingDirectory = directory
            guard let history = try? clientStore?.read() else {
                flagRejectedSession()
                workflowError = L10n.tr("无法读取本机回执记录。")
                return nil
            }
            clientHistory = history
        }
        let directory = clientMappingDirectory
        let cancellation = WorkspaceCancellation()
        jobCancellation = cancellation
        batchRunning = true
        batchProgress = 0
        status = L10n.tr("正在核对客户选择与原片…")
        defer {
            if jobCancellation === cancellation {
                batchRunning = false
                jobCancellation = nil
            }
        }
        // Full RAW reads must not block the main thread. No labels are touched
        // until the entire CSV and its gallery have been validated.
        let result = await withTaskCancellationHandler {
            await Task.detached(priority: .userInitiated) { () -> ProofingImportReport? in
                switch feedback {
                case .csv(let csvURL):
                    guard let data = try? Data(contentsOf: csvURL) else { return nil }
                    return ProofingExporter.matchClientCSV(data, items: snapshot, mappingDirectory: directory,
                                                           shouldCancel: { cancellation.cancelled })
                case .online(let galleryID, let selections):
                    return ProofingExporter.matchClientSelections(galleryID: galleryID, selections: selections,
                        items: snapshot, mappingDirectory: directory, shouldCancel: { cancellation.cancelled })
                }
            }.value
        } onCancel: {
            cancellation.cancel()
        }
        guard jobCancellation === cancellation else { return nil }
        guard !cancellation.cancelled, !Task.isCancelled, generation == folderScanGeneration,
              folder == initialFolder, !syncRunning, !folderLoading, !metadataWriting, cropSession == nil else {
            status = L10n.tr("已取消客户选择导入")
            return nil
        }
        guard let result else {
            rejectClientReceipt()
            guard case .csv(let csvURL) = feedback else { return nil }
            workflowError = L10n.tr("无法读取客户选择 CSV：\(csvURL.lastPathComponent)") + "\n" + (clientDelivery?.block ?? "")
            status = workflowError ?? ""
            return nil
        }
        batchProgress = 1
        pendingEmptyReceipt = nil
        if confirmEmpty, result.block == nil, let receipt = result.receipt, receipt.choices.isEmpty,
           result.needsConfirmationRows.isEmpty, result.unmatchedRows.isEmpty {
            // Never ask to clear the current delivery for a conflicting round.
            var trial = clientHistory
            guard trial.accept(receipt) else { return applyProofingSelection(result) }
            pendingEmptyReceipt = result
            status = L10n.tr("请确认是否启用零入选回执。")
            return result
        }
        return applyProofingSelection(result)
    }

    func startCloudProofingPublish(
        options: ProofingOptions,
        expireDays: Int,
        passcode: String,
        client: CloudflareProofingClient = CloudflareProofingClient(),
        secretStore: CloudflareSecretStore = KeychainCloudflareSecretStore.shared,
        onComplete: (@MainActor (Result<PublishedCloudGallery, Error>) -> Void)? = nil
    ) {
        let targets = deliverableTargetItems
        guard !targets.isEmpty, !jobRunning, batchTask == nil else { return }
        guard let config = cloudProofingConfig, config.isConfigured else {
            onComplete?(.failure(CloudflareProofingError.missingCredentials(L10n.tr("尚未完成 Cloudflare 云端配置，请先完成 3 步接入向导。"))))
            return
        }
        guard let apiToken = secretStore.load(account: CloudflareSecretAccount.apiToken), !apiToken.isEmpty,
              let adminToken = secretStore.load(account: CloudflareSecretAccount.adminToken), !adminToken.isEmpty else {
            onComplete?(.failure(CloudflareProofingError.missingCredentials(L10n.tr("本机钥匙串中缺少 Cloudflare 授权令牌，请重新配置。"))))
            return
        }
        guard confirmExportTargets(targets, scope: .filtered), saveCurrent() else { return }
        let checks = deliveryChecks(for: targets)
        var frozenParams: [UUID: EditParams] = [:]
        if let curID = current?.id { frozenParams[curID] = params }
        let watermarkTemplate = exportSettings
        let galleryID = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12).lowercased()
        let slug = CloudflareProofingStore.randomBase62(length: 24)
        let clientSecret = CloudflareProofingStore.randomHex(byteCount: 16)
        let trimmedPasscode = passcode.trimmingCharacters(in: .whitespacesAndNewlines)
        let stageParent = CloudflareProofingStore.stagingBaseDirectory.appendingPathComponent("cloud-\(galleryID)", isDirectory: true)
        let cancellation = WorkspaceCancellation()
        jobCancellation = cancellation
        batchRunning = true
        batchProgress = 0
        status = L10n.tr("正在生成云端选片预览（\(targets.count) 张）…")
        let progressOwner = AppProgressOwner(self)

        batchTask = Task { [weak self] in
            defer {
                try? FileManager.default.removeItem(at: stageParent)
            }
            do {
                try FileManager.default.createDirectory(at: stageParent, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                let onlineCfg = ProofingOnlineConfig(
                    mode: .cloud,
                    apiBase: "./api",
                    clientSecret: clientSecret,
                    passcodeRequired: !trimmedPasscode.isEmpty,
                    allowDownloadOriginal: false,
                    enableServiceWorker: true
                )
                let exportResult = try await Task.detached(priority: .userInitiated) {
                    try ProofingExporter.export(
                        items: targets,
                        to: stageParent,
                        options: options,
                        watermarkTemplate: watermarkTemplate,
                        frozenParamsByItemID: frozenParams,
                        sourceChecks: checks,
                        onlineConfig: onlineCfg,
                        galleryIDOverride: galleryID,
                        onProgress: { p in
                            Task { @MainActor in
                                guard let s = progressOwner.value, s.jobCancellation === cancellation, !cancellation.cancelled else { return }
                                s.batchProgress = p * 0.55
                            }
                        },
                        shouldCancel: { cancellation.cancelled }
                    )
                }.value

                await MainActor.run { [weak self] in
                    guard let self, self.jobCancellation === cancellation else { return }
                    self.status = L10n.tr("正在增量上传到 Cloudflare Pages…")
                }

                let published = try await client.publishGallery(
                    token: apiToken,
                    adminToken: adminToken,
                    config: config,
                    galleryDir: exportResult.galleryDirectory,
                    galleryID: exportResult.galleryID,
                    title: options.title,
                    photoCount: exportResult.exportedCount,
                    expireDays: expireDays,
                    passcode: trimmedPasscode,
                    clientSecret: clientSecret,
                    slug: slug,
                    onProgress: { p in
                        Task { @MainActor in
                            guard let s = progressOwner.value, s.jobCancellation === cancellation, !cancellation.cancelled else { return }
                            s.batchProgress = 0.55 + p * 0.45
                        }
                    },
                    shouldCancel: { cancellation.cancelled }
                )

                await MainActor.run { [weak self] in
                    guard let self, self.jobCancellation === cancellation else { return }
                    self.batchRunning = false
                    self.jobCancellation = nil
                    self.batchTask = nil
                    self.batchProgress = 1
                    var updated = config
                    updated.lastPublishedFileCount = published.totalSiteFileCount
                    self.updateCloudProofingConfig(updated)
                    self.lastCloudPublishResult = published
                    self.status = L10n.tr("已发布在线选片：\(published.photoCount) 张")
                    onComplete?(.success(published))
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self, self.jobCancellation === cancellation else { return }
                    self.batchRunning = false
                    self.jobCancellation = nil
                    self.batchTask = nil
                    if error is CancellationError || (error as? CloudflareProofingError) == .cancelled {
                        self.status = L10n.tr("已取消云端选片发布")
                    } else {
                        self.workflowError = error.localizedDescription
                        self.status = L10n.tr("云端选片发布失败：\(error.localizedDescription)")
                    }
                    onComplete?(.failure(error))
                }
            }
        }
    }

    func startLANProofingSession(
        options: ProofingOptions,
        allowDownloadOriginal: Bool,
        passcode: String,
        onComplete: (@MainActor (Result<LANProofingSessionState, Error>) -> Void)? = nil
    ) {
        let targets = deliverableTargetItems
        guard !targets.isEmpty, !jobRunning, batchTask == nil else { return }
        guard confirmExportTargets(targets, scope: .filtered), saveCurrent() else { return }

        guard activeLANProofingSession == nil else { return }

        let checks = deliveryChecks(for: targets)
        var frozenParams: [UUID: EditParams] = [:]
        if let curID = current?.id { frozenParams[curID] = params }
        let watermarkTemplate = exportSettings
        let galleryID = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12).lowercased()
        let sessionToken = CloudflareProofingStore.randomHex(byteCount: 16)
        let clientSecret = CloudflareProofingStore.randomHex(byteCount: 16)
        let trimmedPasscode = passcode.trimmingCharacters(in: .whitespacesAndNewlines)
        let passcodeHash = CloudflareProofingStore.normalizedPasscodeHash(trimmedPasscode)
        let stageParent = CloudflareProofingStore.stagingBaseDirectory.appendingPathComponent("lan-\(galleryID)", isDirectory: true)
        let cancellation = WorkspaceCancellation()
        jobCancellation = cancellation
        batchRunning = true
        batchProgress = 0
        status = L10n.tr("正在准备局域网选片画廊（\(targets.count) 张）…")
        let progressOwner = AppProgressOwner(self)

        batchTask = Task { [weak self] in
            do {
                try FileManager.default.createDirectory(at: stageParent, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                let onlineCfg = ProofingOnlineConfig(
                    mode: .lan,
                    apiBase: "./api",
                    clientSecret: clientSecret,
                    passcodeRequired: !trimmedPasscode.isEmpty,
                    allowDownloadOriginal: allowDownloadOriginal,
                    enableServiceWorker: false
                )
                let previewWeight = 0.95
                let exportResult = try await Task.detached(priority: .userInitiated) {
                    try ProofingExporter.export(
                        items: targets,
                        to: stageParent,
                        options: options,
                        watermarkTemplate: watermarkTemplate,
                        frozenParamsByItemID: frozenParams,
                        sourceChecks: checks,
                        onlineConfig: onlineCfg,
                        galleryIDOverride: galleryID,
                        onProgress: { p in
                            Task { @MainActor in
                                guard let s = progressOwner.value, s.jobCancellation === cancellation, !cancellation.cancelled else { return }
                                s.batchProgress = p * previewWeight
                            }
                        },
                        shouldCancel: { cancellation.cancelled }
                    )
                }.value

                let originals = exportResult.galleryDirectory.appendingPathComponent("originals", isDirectory: true)
                let originalMap: [String: URL] = allowDownloadOriginal ? Dictionary(uniqueKeysWithValues:
                    exportResult.records.map { ($0.id, originals.appendingPathComponent($0.id + ".jpg")) }) : [:]
                guard !cancellation.cancelled, !Task.isCancelled else { throw CancellationError() }
                let persistURL = CloudflareProofingStore.lanFeedbackDirectory.appendingPathComponent("\(exportResult.galleryID).json")
                let server = ProofingLANServer(
                    galleryID: exportResult.galleryID,
                    title: options.title,
                    galleryDirectory: exportResult.galleryDirectory,
                    sessionToken: sessionToken,
                    clientSecret: clientSecret,
                    passcodeHash: passcodeHash,
                    originalDownloadFiles: originalMap,
                    feedbackPersistenceURL: persistURL,
                    onFeedbackUpdated: { rows in
                        Task { @MainActor in
                            guard let s = progressOwner.value, var active = s.activeLANProofingSession, active.galleryID == exportResult.galleryID else { return }
                            active.receivedSelections = rows
                            active.lastUpdatedAt = Date()
                            s.activeLANProofingSession = active
                        }
                    }
                )
                let port = try await server.start(preferredPort: 0, bindLoopbackOnly: false)
                let addresses = ProofingLANNetwork.localIPv4Addresses()
                guard !addresses.isEmpty else {
                    server.stop()
                    throw CloudflareProofingError.invalidInput(L10n.tr("未找到可用的局域网地址。请连接可信的 Wi-Fi 或有线网络后重试。"))
                }
                guard !cancellation.cancelled, !Task.isCancelled else {
                    server.stop()
                    throw CancellationError()
                }
                let sessionState = LANProofingSessionState(
                    galleryID: exportResult.galleryID,
                    title: options.title,
                    port: port,
                    sessionToken: sessionToken,
                    passcode: trimmedPasscode,
                    allowDownloadOriginal: allowDownloadOriginal,
                    addresses: addresses,
                    photoCount: exportResult.exportedCount
                )

                await MainActor.run { [weak self] in
                    guard let self, self.jobCancellation === cancellation else {
                        server.stop()
                        try? FileManager.default.removeItem(at: stageParent)
                        return
                    }
                    self.batchRunning = false
                    self.jobCancellation = nil
                    self.batchTask = nil
                    self.batchProgress = 1
                    self.lanProofingServer = server
                    self.lanStagingDirectory = stageParent
                    self.activeLANProofingSession = sessionState
                    if self.lanTerminateObserver == nil {
                        self.lanTerminateObserver = NotificationCenter.default.addObserver(
                            forName: NSApplication.willTerminateNotification,
                            object: nil,
                            queue: .main
                        ) { [weak self] _ in
                            // The notification runs on the main queue. Finish cleanup
                            // synchronously before AppKit terminates the run loop.
                            MainActor.assumeIsolated { self?.stopLANProofingSession() }
                        }
                    }
                    self.status = L10n.tr("局域网选片已开启，请在选片面板查看链接。")
                    onComplete?(.success(sessionState))
                }
            } catch {
                try? FileManager.default.removeItem(at: stageParent)
                await MainActor.run { [weak self] in
                    guard let self, self.jobCancellation === cancellation else { return }
                    self.batchRunning = false
                    self.jobCancellation = nil
                    self.batchTask = nil
                    if error is CancellationError {
                        self.status = L10n.tr("已取消局域网选片启动")
                    } else {
                        self.workflowError = error.localizedDescription
                        self.status = L10n.tr("局域网选片启动失败：\(error.localizedDescription)")
                    }
                    onComplete?(.failure(error))
                }
            }
        }
    }

    func stopLANProofingSession() {
        lanProofingServer?.stop()
        lanProofingServer = nil
        if let dir = lanStagingDirectory {
            try? FileManager.default.removeItem(at: dir)
            lanStagingDirectory = nil
        }
        if activeLANProofingSession != nil {
            activeLANProofingSession = nil
            status = L10n.tr("已停止局域网选片服务")
        }
    }

    func selectLANAddressIndex(_ index: Int) {
        guard var session = activeLANProofingSession, session.addresses.indices.contains(index) else { return }
        session.selectedAddressIndex = index
        activeLANProofingSession = session
    }

    @discardableResult
    func importCurrentLANSelections() async -> ProofingImportReport? {
        guard let session = activeLANProofingSession else { return nil }
        let rows = lanProofingServer?.currentSelections() ?? session.receivedSelections
        guard !rows.isEmpty else { return nil }
        return await importProofingSelections(galleryID: session.galleryID, selections: rows, sourceLabel: L10n.tr("局域网扫码"), galleryTitle: session.title)
    }

    func updateCloudProofingConfig(_ config: CloudflareProofingConfig?) {
        cloudProofingConfig = config
        if let config {
            CloudflareProofingStore.saveConfig(config)
        } else {
            CloudflareProofingStore.clearAll()
        }
    }

    func importCloudFeedback(galleryID: String, client: CloudflareProofingClient, galleryTitle: String? = nil,
                             secretStore: CloudflareSecretStore = KeychainCloudflareSecretStore.shared) async throws -> ProofingImportReport? {
        guard canImportClientReceipt, let config = cloudProofingConfig, config.isConfigured,
              let adminToken = secretStore.load(account: CloudflareSecretAccount.adminToken) else {
            throw CloudflareProofingError.missingCredentials(L10n.tr("请打开原项目并检查云端配置。"))
        }
        let generation = folderScanGeneration
        let project = folder
        let revision = clientHistory.revision
        let records = try await client.fetchFeedback(adminToken: adminToken, config: config, galleryID: galleryID)
        guard !Task.isCancelled, canImportClientReceipt, folder == project,
              folderScanGeneration == generation, cloudProofingConfig == config,
              clientHistory.revision == revision else { throw CancellationError() }
        guard !records.isEmpty else {
            throw CloudflareProofingError.invalidInput(L10n.tr("客户尚未提交反馈。当前回执保持不变。"))
        }
        let rows = records.map {
            ProofingClientSelection(id: $0.id, picked: $0.picked, rating: $0.rating, note: $0.note, filename: "", clientName: $0.clientName.isEmpty ? nil : $0.clientName)
        }
        return await importProofingSelections(galleryID: galleryID, selections: rows, sourceLabel: L10n.tr("Cloudflare 云端"), galleryTitle: galleryTitle)
    }

    func presentProofingImportSummary(_ report: ProofingImportReport) {
        // The existing receipt sheet owns zero-pick confirmation, history and undo.
        // Let the workspace router present it after the delivery sheet closes.
        if report.block == nil {
            showClientReceipts = true
        } else if report.block != .cancelled {
            workflowError = [report.warning, clientDelivery?.block].compactMap { $0 }.joined(separator: "\n")
        }
    }

    /// Recheck each path immediately before changing its label. A file may have
    /// been replaced while a later RAW in the same receipt was being verified.
    func applyProofingSelection(_ baseReport: ProofingImportReport) -> ProofingImportReport {
        var report = baseReport
        report.matchedItemIDs.removeAll(keepingCapacity: true)
        guard report.block == nil else {
            if report.block != .cancelled { rejectClientReceipt() }
            status = [report.warning, report.block == .cancelled ? nil : clientDelivery?.block]
                .compactMap { $0 }.joined(separator: "\n")
            return report
        }
        // Reserve the round before touching sidecars. A stale window or
        // conflicting round token must not be allowed to write a single mark.
        var updated = clientHistory
        guard let receipt = report.receipt, updated.accept(receipt) else {
            report.block = .invalidReceipt
            rejectClientReceipt()
            status = report.warning ?? ""
            return report
        }
        guard commitHistory(updated, recoveringFromCSV: clientDelivery?.rejected == true) else {
            report.block = .historyUnavailable
            return report
        }
        updated = clientHistory
        let activeID = updated.activeID
        changingClientMarks = true
        defer { changingClientMarks = false }
        var readOnlyHit = false
        for id in baseReport.matchedItemIDs {
            guard var proof = baseReport.verified[id],
                  let index = libraryLookup.byID[id], items.indices.contains(index),
                  items[index].id == id, proof.stillMatches(items[index]) else {
                report.needsConfirmationRows.append(baseReport.verified[id]?.row ?? id.uuidString)
                report.verified[id] = nil
                continue
            }
            let item = items[index]
            if loadedPhotoID == id, current?.id == id, loadedSourceVersion != proof.stamp {
                // Restoring original bytes in place changes ctime. A new import
                // has verified the complete gallery digest. Reload a clean
                // source, but never silently transfer a pending edit or change
                // the underlying file identity on behalf of a label operation.
                guard loadedSourceVersion?.identity == proof.stamp.identity,
                      !sidecarReadFailed, !isInteractiveEditing, cropSession == nil,
                      saveFailurePending?.photoID != id, let snapshot = sidecarFingerprint(),
                      snapshot == savedSidecarFingerprint else {
                    report.needsConfirmationRows.append(proof.row)
                    report.verified[id] = nil
                    continue
                }
                reloadVerifiedSource(item.url, stamp: proof.stamp)
            }
            report.matchedItemIDs.append(id)
            guard let disk = try? proof.persistedLabel(for: item) else {
                report.failedCount += 1
                continue
            }
            // Protect colors in either the current workspace or a newer
            // on-disk edit. A read-only match is still usable for filtering.
            if [disk, item.colorLabel].contains(where: { $0 != .none && $0 != .green }) {
                report.preservedLabelCount += 1
            } else if item.colorLabel == .green || disk == .green {
                report.alreadyMarkedCount += 1
            } else if isURLOnCameraCardOrReadOnly(item.url) {
                readOnlyHit = true
                report.failedCount += 1
            } else {
                proof.expectedLabel = ColorLabel.none
                let before = PhotoSourceStamp.capture(SidecarStore.existingURL(for: item.url))
                if setColorLabelExact(.green, for: id, proof: proof) {
                    report.markedCount += 1
                    if let after = PhotoSourceStamp.capture(SidecarStore.existingURL(for: item.url)) {
                        realignMarks(&updated, url: item.url, before: before, after: after)
                        updated.disown([id])
                        updated.editRound(activeID) { $0.marks[id] = ReceiptMark(delivery: proof.delivery, sidecar: after) }
                    }
                } else {
                    report.failedCount += 1
                }
            }
        }
        // An empty but valid receipt must not keep the preceding client's filter.
        clientDelivery = ClientDeliverySession(report: report, folder: folder)
        if clientSelectionIDs.isEmpty { filterClientSelection = false }
        clientReport = report
        if report.markedCount > 0 && !commitHistory(updated) {
            report.block = .historyUnavailable
            return report
        }
        if readOnlyHit && report.markedCount == 0 {
            workflowError = L10n.tr("只读目录无法写入客户选择色标，请先将照片导入本机。")
        }
        status = report.warning ?? report.summaryText
        return report
    }

    /// Observe the sidecar version under the existing write lock. A local
    /// retouch or rating may advance ownership, an unrelated disk write cannot.
    private func trackedMarkStamp(_ url: URL) -> PhotoSourceStamp? {
        guard !changingClientMarks, clientHistory.rounds.contains(where: { round in
            round.marks.values.contains { $0.delivery.sourceURL == url }
        }) else { return nil }
        return PhotoSourceStamp.capture(SidecarStore.existingURL(for: url))
    }

    private func continueMarkOwnership(_ url: URL, from before: PhotoSourceStamp?) {
        guard let before, let after = PhotoSourceStamp.capture(SidecarStore.existingURL(for: url)), before != after,
              clientHistory.rounds.contains(where: { round in
                  round.marks.values.contains { $0.delivery.sourceURL == url && $0.sidecar == before }
              }) else { return }
        var updated = clientHistory
        realignMarks(&updated, url: url, before: before, after: after)
        commitHistory(updated)
    }

    private func realignMarks(_ history: inout ClientReceiptHistory, url: URL,
                              before: PhotoSourceStamp?, after: PhotoSourceStamp) {
        // A master and its copies share a sidecar. An authorized mark on one
        // sibling must not invalidate the marks on the others.
        guard let before else { return }
        for i in history.rounds.indices {
            let marks = history.rounds[i].marks
            for (id, mark) in marks where mark.delivery.sourceURL == url && mark.sidecar == before {
                history.rounds[i].marks[id]?.sidecar = after
            }
        }
    }

    @discardableResult
    func undoLastClientMarks() -> Int {
        guard let round = clientHistory.undoRound, !jobRunning, !folderLoading, !metadataWriting,
              !syncRunning, cropSession == nil, commitHistory(clientHistory) else { return 0 }
        var updated = clientHistory
        var restored = 0
        changingClientMarks = true
        defer { changingClientMarks = false }
        for id in round.marks.keys {
            guard let mark = updated.undoRound?.marks[id] else { continue }
            let proof = mark.proof
            guard let item = libraryItem(id: id), item.colorLabel == .green, proof.stillMatches(item) else {
                updated.editRound(round.id) { $0.marks[id] = nil }
                continue
            }
            if setColorLabelExact(.none, for: id, proof: proof) {
                restored += 1
                updated.editRound(round.id) { $0.marks[id] = nil }
                if let now = PhotoSourceStamp.capture(SidecarStore.existingURL(for: item.url)) {
                    realignMarks(&updated, url: item.url, before: mark.sidecar, after: now)
                }
            }
        }
        guard commitHistory(updated) else { return restored }
        status = L10n.tr("已撤销 \(restored) 个客户绿标，跳过 \(round.marks.count - restored) 个。")
        return restored
    }

    var canImportClientReceipt: Bool {
        folder != nil && !items.isEmpty && !folderLoading && !metadataWriting &&
            !syncRunning && !jobRunning && cropSession == nil
    }

    func promptAndImportProofingCSV(router: WorkspaceSheetRouter?,
                                    after origin: WorkspacePresentation? = nil,
                                    select: @escaping @MainActor (NSOpenPanel) -> URL? = {
                                        $0.runModal() == .OK ? $0.url : nil
                                    }) {
        guard canImportClientReceipt else { return }
        let generation = folderScanGeneration
        let project = folder
        let choose: @MainActor () -> Void = { [weak self] in
            guard let self, self.canImportClientReceipt, self.folderScanGeneration == generation,
                  self.folder == project else { return }
            let panel = NSOpenPanel()
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = false
            panel.allowedContentTypes = [.commaSeparatedText]
            guard let url = select(panel) else { return }
            Task { @MainActor [weak self] in
                guard let self, self.canImportClientReceipt, self.folderScanGeneration == generation,
                      self.folder == project,
                      let report = await self.importProofingSelection(from: url, confirmEmpty: true) else { return }
                if report.block == nil {
                    self.showClientReceipts = true
                } else if report.block != .cancelled {
                    self.workflowError = [report.warning, self.clientDelivery?.block].compactMap { $0 }.joined(separator: "\n")
                }
            }
        }
        if let router {
            guard router.state === self else { return }
            router.presentNativePanel(after: origin, choose)
        } else {
            // Legacy export forms have no workspace window router.
            choose()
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
            if let prevID = preferredPrevVisiblePhotoID,
               let prevIdx = indices.first(where: { items[$0].id == prevID }) {
                return prevIdx
            }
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
            if let nextID = preferredNextVisiblePhotoID,
               let nextIdx = indices.first(where: { items[$0].id == nextID }) {
                return nextIdx
            }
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
    private var isSyncingSharedClipboard = false
    @Published var copiedParams: EditParams? {
        didSet {
            guard !isSyncingSharedClipboard else { return }
            SharedAdjustmentClipboard.shared.update(params: copiedParams, sourceName: copiedName)
        }
    }
    @Published var copiedName = "" {
        didSet {
            guard !isSyncingSharedClipboard else { return }
            SharedAdjustmentClipboard.shared.update(params: copiedParams, sourceName: copiedName)
        }
    }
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
    @Published var multiViewFailedIDs: Set<UUID> = []
    private var multiViewLoadingIDs: Set<UUID> = []
    private var multiViewPendingQueue: [PhotoItem] = []
    private var multiViewWorker: Task<Void, Never>? = nil
    private var multiViewGeneration: UInt64 = 0
    private var multiViewOrder: [UUID] = []
    @Published var referencePhotoURL: URL? = nil
    @Published private(set) var referenceCopyID: UUID?
    @Published private(set) var lockedReferenceParams: EditParams? = nil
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
    @Published var learnedMaster: ColorMatchEngine.LearnedStyle?
    @Published var inspirationCredit: InspirationCredit?
    @Published var nativeAIRefURL: URL? = nil
    @Published var nativeAIRefIsExport = false
    private var nativeAIRefGeneration = UUID()
    @Published var nativeAIRefCopyID: UUID? = nil
    @Published var nativeAIRefThumb: CGImage? = nil
    @Published var nativeAIRefError: String? = nil
    @Published var nativeAIEntryShowBefore: Bool? = nil
    @Published var nativeAIRefPicking: Bool = false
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
    @Published var showNativeAISheet = false
    @Published var showModelHub = false
    @Published var nativeAITab: NativeAITab = .edit
    let photoAgent = PhosAgent()
    let nativeAIDraft = NativeAIWorkspaceDraftState()
    @Published var showWelcomeGuide = false
    @Published var showThemeCustomizer = false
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
    @Published var tutorialBoundFolderKey: String? = nil
    @Published var tutorialStepLightDone = false
    @Published var tutorialStepMaskDone = false
    @Published var tutorialStepFilmDone = false
    @Published var tutorialStepCompareDone = false
    var isCurrentPhotoInTutorialSession: Bool {
        guard tutorialActive, let boundKey = tutorialBoundFolderKey, let cur = current else { return false }
        let curFolderKey = Self.canonicalPathKey(cur.url.deletingLastPathComponent())
        return curFolderKey == boundKey
    }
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
        didSet {
            cachedFacetSummary = nil
            visibleCache = nil
            if sortKey == .cullScore { orderedLibrary = nil }
            searchMatches = nil
            libraryGeneration &+= 1
        }
    }
    @Published var cullingRunning = false
    @Published var cullingProgress: Double = 0
    @Published var cullingFilter: CullingFilter = .all { didSet { visibleCache = nil } }
    @Published var autoCullOnOpen: Bool = {
        #if PHOS_TESTING || PHOS_APP_TESTING || PHOS_QA
        return false
        #else
        return UserDefaults.standard.bool(forKey: "phos.autoCullOnOpen")
        #endif
    }() {
        didSet {
            #if !PHOS_TESTING && !PHOS_APP_TESTING && !PHOS_QA
            UserDefaults.standard.set(autoCullOnOpen, forKey: "phos.autoCullOnOpen")
            #endif
        }
    }
    @Published var showEyeLoupe: Bool = false
    @Published var eyeLoupeFaceIndex: Int = 0
    @Published var onDemandEyeFocus: [UUID: (eyeBoxes: [[Double]], eyesClosed: Bool, analyzedEdge: Int)] = [:]
    @Published var styleProfiles: [PersonalStyleProfile] = {
        #if PHOS_TESTING || PHOS_APP_TESTING || PHOS_QA
        return []
        #else
        return PersonalStyleEngine.listProfiles()
        #endif
    }()
    @Published var activeStyleProfileID: UUID? = nil
    @Published var styleProfileProblems: [StyleProfileStore.Problem] = []
    var styleProfileDirectory = PersonalStyleEngine.profilesDirectory
    @Published var styleTrainingRunning = false
    @Published var styleTrainingProgress: Double = 0
    @Published var styleTrainingNote: String = ""
    @Published var stylePair: StylePairSession?
    var stylePairTask: Task<Void, Never>?
    @Published var styleCollection: StyleCollection?
    @Published var collectionPreview: StyleCollectionPreview?
    var collectionPreviewTask: Task<Void, Never>?
    @Published var styleLearningReview: StyleLearningReview?
    @Published var lastDeletedStyleID: UUID?
    var styleTrainingTask: Task<Void, Never>?
    var styleTrainingOwner: UUID?
    var styleTrainingProfileID: UUID?
    @Published var similarPhotoTargetID: UUID? = nil { didSet { visibleCache = nil } }
    @Published var similarPhotoOrder: [UUID] = [] { didSet { visibleCache = nil } }
    /// Q04：相似检索请求代数；切目录/再次检索/清除都会 +1，旧任务回写前必须仍然相等。
    private var similarSearchGeneration: UInt = 0
    /// Q05：刚通过切换排序退出相似模式时，下一次方向变化要继续刷新状态栏提示。
    private var similarSortWasActive = false
    private var cullFeatureCache: [UUID: VNFeaturePrintObservation] = [:]
    private var cullingTask: Task<Void, Never>? = nil
    private var cullingGeneration: UInt64 = 0
    @Published var autoSyncXMP: Bool = UserDefaults.standard.bool(forKey: "phos.autoSyncXMP") {
        didSet { UserDefaults.standard.set(autoSyncXMP, forKey: "phos.autoSyncXMP") }
    }
    // 自动影调：分析一次拿到 solution，强度滑杆按增量在此之上加减
    @Published var showPhotoAI = false
    @Published var autoRunning = false
    @Published var autoStrength: Double = 1
    var currentEstimateReceipt: StyleEstimateReceipt?
    @Published var autoSolution: AutoTone.Solution?
    /// 识别到的场景。留着给 UI 显示，用户不认同可以直接从菜单里换一个重跑。
    @Published var autoScene: SceneGuess?
    /// AI 审美底座（AestheticBase）基线与目标参数，用于强度滑杆（0%–150%）与风格切换幂等调节。
    @Published var neuralAutoBaseline: EditParams?
    @Published var neuralAutoTarget: EditParams?
    @Published var neuralAutoStyle: AestheticBaseStyle?
    @Published var neuralAutoLastApplied: EditParams?
    @Published var autoPreWBGains: [Double]? = nil
    @Published var autoAppliedWBGains: [Double]? = nil
    var autoToneRequestID = UUID()
    var autoRuleGestureStartStrength: Double? = nil
    /// F4 AestheticBase v2：Vision 规则构图建议状态。
    @Published var suggestedCrops: [AestheticCrop] = []
    @Published var suggestedCropThumbnails: [UUID: CGImage] = [:]
    @Published var cropSuggestionRunning = false
    @Published var showCropSuggestionsPopover = false
    @Published var pendingSuggestedCrop: AestheticCrop? = nil
    @Published var showReplaceCropAlert = false
    var cropSuggestionRequestID = UUID()
    var lastAppliedSuggestedCropParams: (x: Double, y: Double, w: Double, h: Double, straighten: Double)? = nil
    enum PortraitFaceStatus: Equatable {
        case unknown, checking, detected, notDetected
    }
    @Published var portraitFaceStatus: PortraitFaceStatus = .unknown
    @Published var portraitBlemishRunning = false
    @Published var portraitLastBlemishAddedCount: Int? = nil
    @Published var showPortraitMaskOverlay = false {
        didSet {
            if oldValue != showPortraitMaskOverlay {
                if showPortraitMaskOverlay && showMaskOverlay { showMaskOverlay = false }
                previewQueue.invalidate()
                render()
            }
        }
    }
    private var portraitFaceCheckTask: Task<Void, Never>? = nil
    private var portraitFaceCacheKey: String = ""
    private var portraitBlemishTask: Task<Void, Never>? = nil
    private var portraitBlemishToken = UUID()

    @Published var showMaskOverlay = false {
        didSet {
            if oldValue != showMaskOverlay {
                if showMaskOverlay && showPortraitMaskOverlay { showPortraitMaskOverlay = false }
                previewQueue.invalidate()
                render()
            }
        }
    }
    @Published var maskTool: MaskTool = .position
    @Published var brushRadius: Double = 0.05
    @Published var brushFeather: Double = 0.5
    @Published var brushAutoMask: Bool = false
    @Published var eraseAutoMask: Bool = false
    @Published var selectedMaskComponentID: UUID? = nil
    var maskPreviewImage: CGImage? { previewFrame?.mask }
    @Published var pendingBrushCreation = false
    // A gradient is a transient draft until mouse-up: no sidecar writes or undo steps while drawing.
    @Published var maskDrawingKind: MaskKind?
    @Published var maskDrawingTarget: UUID?
    @Published var maskDraft: Mask?
    private var statusBeforeMaskDrawing: String? = nil
    @Published var sidecarReadFailed = false
    @Published var sidecarReadFailure: String? = nil
    var sidecarCorruptFileURLs: [URL] = []
    @Published var saveFailurePending: (photoID: UUID, message: String)? = nil
    struct PersistedPhotoSnapshot: Equatable, Sendable {
        let photoID: UUID
        let params: EditParams
        let rating: Int
        let picked: Bool
        let rejected: Bool
        let colorLabel: ColorLabel
        let keywords: [String]
        let snapshots: [EditSnapshot]
        var continuity: AutoToneHistoryState?

        func withMetadata(from other: Self) -> Self {
            Self(photoID: photoID, params: params, rating: other.rating, picked: other.picked,
                 rejected: other.rejected, colorLabel: other.colorLabel, keywords: other.keywords,
                 snapshots: snapshots, continuity: continuity)
        }
    }
    private var lastPersistedSnapshot: PersistedPhotoSnapshot? = nil
    @Published var deletedVirtualCopies: [(url: URL, copy: VirtualCopy)] = []
    struct SuspendedCropDraft {
        let params: EditParams
        let preset: CropAspectPreset
        let aspectLocked: Bool
        let lockedRatio: Double?
        let initial: EditParams
        let photoName: String
    }
    @Published var suspendedCropDrafts: [UUID: SuspendedCropDraft] = [:]
    private struct CachedPhotoHistory {
        let stack: [EditParams]
        let index: Int
        let metadataStack: [PhotoMetadataHistoryState?]
        let autoToneStack: [AutoToneHistoryState?]
        let actionLabels: [String]
    }
    private var photoHistoryCache: [UUID: CachedPhotoHistory] = [:]
    private var photoHistoryLRU: [UUID] = []
    var hasDirtyCropDraft: Bool {
        guard let edit = cropSession, edit.photoID == current?.id else { return false }
        return !params.cropGeometryEquals(edit.initial) || params != edit.initial
    }
    var currentSuspendedCropDraft: SuspendedCropDraft? {
        current.flatMap { suspendedCropDrafts[$0.id] }
    }
    var pendingXMPWrites = Set<URL>()
    var canExportCurrentXMP: Bool {
        guard let item = current else { return false }
        return !editingLocked && loadedPhotoID == item.id && cropSession == nil && !syncRunning
    }

    func syncXMPIfEnabled(_ record: Sidecar, for url: URL) {
        guard autoSyncXMP, requireWritablePhotos([url]) else { return }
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
                if isCurrentPhotoInTutorialSession && !tutorialStepCompareDone { tutorialStepCompareDone = true }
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
    private var committingStyle = false
    @Published var params = EditParams() {
        didSet {
            if photoAgent.active || photoAgent.canRestore { photoAgent.changed() }
            guard !committingStyle else { return }
            // Selection and controls can also change with the panel detached.
            // Returning a slider to its old value must not revive an old grant.
            if let estimate = stylePair?.estimate, estimate.input.base != params {
                invalidateStylePairPreview()
            }
            if let proof = nativeAIDraft.styleResult?.proof, proof.base != params {
                nativeAIDraft.styleResult = nil
            }
        }
    }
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
                if isCurrentPhotoInTutorialSession && !tutorialStepCompareDone { tutorialStepCompareDone = true }
                refreshBefore()
            }
        }
    }
    var beforeImage: CGImage? { beforeFrame?.image }
    var displayFrame: PreviewFrame? { showBefore ? beforeFrame : previewFrame }
    var hist: PreviewFrame.Histogram { displayFrame?.histogram ?? ([], [], [], []) }
    @Published var status: String = "准备就绪" {
        didSet {
            if status != oldValue && !suppressingStatusOwnership { statusOwnerPhotoID = current?.id }
        }
    }
    /// L03：状态栏里的完成提示属于哪张照片；切换照片后不把上一张的「已应用」等文案留在当前照片上。
    private var statusOwnerPhotoID: UUID? = nil
    private var suppressingStatusOwnership = false
    private var hasActiveBackgroundOperation: Bool {
        jobRunning || exportRunning || batchRunning || syncRunning || mergeRunning || autoRunning
            || cullingRunning || autoLevelRunning || whiteBalanceRunning || styleTrainingRunning
            || updatePhase.isBusy || presetImport.running
    }
    private func clearPhotoBoundStatusForSelection(previousOwner: UUID?, nextID: UUID) {
        guard let previousOwner, previousOwner != nextID, !hasActiveBackgroundOperation else { return }
        suppressingStatusOwnership = true
        status = "准备就绪"
        suppressingStatusOwnership = false
        statusOwnerPhotoID = nil
    }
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
    @Published var exportSettings = ExportSettingsStore.load()
    @Published var showExport = false
    var openExportPresetManager = false
    @Published var showBatch = false
    @Published var showProofingExport = false
    @Published var showContactSheet = false
    @Published var proofingOptions = ProofingOptions()
    @Published var contactSheetOptions = ContactSheetOptions()
    @Published var cloudProofingConfig: CloudflareProofingConfig? = CloudflareProofingStore.loadConfig()
    @Published var activeLANProofingSession: LANProofingSessionState? = nil
    @Published var lastCloudPublishResult: PublishedCloudGallery? = nil
    private var lanProofingServer: ProofingLANServer? = nil
    private var lanStagingDirectory: URL? = nil
    private var lanTerminateObserver: NSObjectProtocol? = nil
    @Published var showBatchExportReport = false
    @Published var lastBatchExportReport: BatchExportReport? = nil
    var batchRecoveryRoot = BatchExportJournal.defaultRoot
    @Published var pendingBatchExports: [BatchExportJournal.Entry] = []
    private var recoveryScanID = UUID()
    func refreshBatchRecoveryList() {
        let root = batchRecoveryRoot, request = UUID()
        recoveryScanID = request
        Task { [weak self] in
            let entries = await Task.detached(priority: .utility) {
                BatchExportJournal.entries(in: root)
            }.value
            guard let self, recoveryScanID == request, root == batchRecoveryRoot else { return }
            pendingBatchExports = entries
        }
    }

    func reviewBatchRecovery(_ id: UUID) async {
        guard !jobRunning, !metadataWriting, cropSession == nil else { return }
        let root = batchRecoveryRoot
        let cancellation = WorkspaceCancellation()
        batchRunning = true
        batchProgress = 0
        jobCancellation = cancellation
        status = L10n.tr("正在核对中断的批量导出…")
        defer {
            batchRunning = false
            jobCancellation = nil
            refreshBatchRecoveryList()
        }
        let task = Task.detached(priority: .userInitiated) {
            try BatchExportJournal.recover(in: root, id: id)
        }
        let hook = UUID()
        cancellation.onCancel(hook) { task.cancel() }
        defer { cancellation.removeCallback(hook) }
        do {
            let report = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            guard !cancellation.cancelled, !Task.isCancelled else { throw CancellationError() }
            lastBatchExportReport = report
            showBatchExportReport = true
            status = L10n.tr("已核对导出记录，等待确认。")
        } catch is CancellationError {
            status = L10n.tr("已取消核对导出记录。")
        } catch {
            workflowError = error.localizedDescription
            status = error.localizedDescription
        }
    }

    func forgetBatchRecovery(_ report: BatchExportReport) {
        guard !jobRunning, let revision = report.recoveryRevision else { return }
        let root = batchRecoveryRoot
        Task { [weak self] in
            do {
                try await Task.detached(priority: .utility) {
                    try BatchExportJournal.discard(in: root, id: report.rootID, revision: revision)
                }.value
                if self?.lastBatchExportReport?.id == report.id { self?.lastBatchExportReport = nil }
            } catch { self?.workflowError = error.localizedDescription }
            self?.refreshBatchRecoveryList()
        }
    }
    /// X01：最近一次导出（单张 / 批量 / 续传）的回执：真实落盘文件（含自动编号名）与数量。
    @Published var lastExportReceipt: ExportReceipt? = nil
    @Published var showExportReceipt = false
    @Published var exportPresetCatalogError: String? = nil
    @Published private(set) var cachedExportPresets: [ExportPreset] = ExportPreset.builtins
    @Published var showBatchRename = false
    @Published var showOrganizeFiles = false
    #if PHOS_APP_TESTING
    // Timing and removable-drive fixtures exist only in the isolated QA target.
    var testOrganizeProgress: (@Sendable (Int) -> Void)?
    var testImportProgress: (@Sendable (Int) -> Void)?
    var testCameraCards: [CameraCardVolume]?
    var testEject: ((CameraCardVolume) -> Bool)?
    #endif
    @Published var lastBatchRenameReceipt: BatchRenameReceipt? = nil
    /// 按文件夹暂存的改名收据：切走再回来仍可撤销（撤销前仍校验文件身份）。
    private var batchRenameReceiptsByFolder: [String: BatchRenameReceipt] = [:]
    /// 最近一次移入废纸篓的逐文件报告（原片失败 / 旁档遗留 / 共享旁档保留）。
    @Published var lastTrashReport: PhotoTrashReport? = nil
    @Published var detectedCameraCards: [CameraCardVolume] = [] {
        didSet { sourceProtectionCache = nil }
    }
    // View refreshes must not do file system lookups for each slider / command.
    private var sourceProtectionCache: (folder: URL?, photo: URL?, locked: Bool)?
    @Published var showCardImport = false
    @Published var activeCardImportSource: URL? = nil
    @Published var activeCardImportDay: String? = nil
    @Published var activeCardImportPreselectedCandidates: [CardImportCandidate]? = nil
    /// §2.2：选片区→导入确认的原始元数据后台读取。token 用于丢弃切源/换选后的旧结果。
    private var cardImportBrowseMetadataTask: Task<Void, Never>? = nil
    private var cardImportBrowseMetadataToken: UUID? = nil
    private var cardImportBrowseMetadataCancellation: WorkspaceCancellation? = nil
    /// ≤ 此数量同步读（小选择立即出确认页；旧 pair/r4 的同步断言不变）；更大选择后台读，主线程不阻塞。
    private static let cardImportBrowseSyncReadLimit = 32
    @Published var cardDateIndices: [String: CardDateIndex] = [:]
    @Published var cardDateIndexing: Set<String> = []
    @Published var activeCardDateDay: String? = nil
    private var volumeCancellables = Set<AnyCancellable>()
    private var appCancellables = Set<AnyCancellable>()
    private var cardRefreshTask: Task<Void, Never>?
    private var cardDateIndexTasks: [String: Task<Void, Never>] = [:]
    private var memoryPressureToken: MemoryPressureToken?
    private var trackedExternalEditFiles: [URL: PhotoSourceStamp] = [:]
    private var externalEditWatches: [URL: ExternalEditFileWatch] = [:]
    private var externalEditOrder: [URL] = []
    private var externalEditRescan: Task<Void, Never>?
    @Published var externalEditorVersion: Int = 0

    init() {
        let board = SharedAdjustmentClipboard.shared
        isSyncingSharedClipboard = true
        copiedParams = board.params
        copiedName = board.sourceName
        isSyncingSharedClipboard = false
        NotificationCenter.default.publisher(for: .phosAdjustmentClipboardDidChange)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let currentBoard = SharedAdjustmentClipboard.shared
                    if self.copiedParams != currentBoard.params || self.copiedName != currentBoard.sourceName {
                        self.isSyncingSharedClipboard = true
                        self.copiedParams = currentBoard.params
                        self.copiedName = currentBoard.sourceName
                        self.isSyncingSharedClipboard = false
                    }
                }
            }
            .store(in: &appCancellables)

        NotificationCenter.default.publisher(for: .phosSidecarDidSave)
            .sink { [weak self] note in
                MainActor.assumeIsolated {
                    self?.handleExternalSidecarDidSave(note)
                }
            }
            .store(in: &appCancellables)

        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.resumeExternalEdits()
                }
            }
            .store(in: &appCancellables)

        #if !PHOS_TESTING && !PHOS_APP_TESTING && !PHOS_QA
        memoryPressureToken = MemoryPressureToken { [weak self] in
            self?.handleMemoryPressure()
        }
        refreshCameraCardsAsync()
        refreshBatchRecoveryList()
        let presetURL = exportPresetsURL
        Task.detached(priority: .utility) { [weak self] in
            let catalog = ExportPresetCatalog.load(presetURL)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.cachedExportPresets = catalog.presets
                if catalog.error != nil {
                    self.exportPresetCatalogError = catalog.error
                }
            }
        }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            center.publisher(for: name)
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.refreshCameraCardsAsync() }
                .store(in: &volumeCancellables)
        }
        #endif
        PhotoDropRegistry.register(self)
    }
    @Published var exportRunning = false
    @Published var batchRunning = false
    @Published var batchProgress: Double = 0
    @Published var syncProgress: Double = 0
    @Published var backgroundBatchRunning = false
    @Published var jobFailures: [String] = []
    var jobCancellation: WorkspaceCancellation?
    var aiBatchOwner: UUID?
    var batchTask: Task<Void,Never>? {
        didSet { aiBatchOwner = nil }
    }
    var batchMetadataTask: Task<Void, Never>?
    var batchMetadataCancellation: WorkspaceCancellation?

    // 多重曝光与全景合成
    @Published var showMerge = false
    @Published var mergeMode: MergeMode = .fusion
    @Published var mergeRunning = false
    @Published var mergeCancelling = false
    @Published var mergeFraction: Double = 0
    @Published var mergeProgress: String = ""
    @Published var lastMergeReport: MergeRunReport? = nil
    var mergeCancellation: WorkspaceCancellation?
    var mergeTask: Task<Void, Never>?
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
    private var isPublishingDisplayOnly = false
    private var pendingThumbUpdates: [URL: PendingThumbResult] = [:]
    private var pendingThumbFlushTask: Task<Void, Never>?

    var facetSummary: PhotoFacetSummary {
        if let cachedFacetSummary { return cachedFacetSummary }
        let built = PhotoFacetSummary.build(items: items, metrics: cullMetrics)
        cachedFacetSummary = built
        facetSummaryBuildCount &+= 1
        return built
    }

    private let virtualCopyThumbCache = BoundedCache<UUID, (request: CopyThumbnailQueue.Request, image: CGImage)>(
        capacity: 96, byteLimit: 32 << 20
    ) { $0.image.bytesPerRow * $0.image.height }
    private var virtualCopyParamsCache: [VirtualCopyKey: EditParams] = [:]
    private let copyThumbnails = CopyThumbnailQueue()
    private var attachedThumbnailIDs = Set<UUID>()
    private var displayedCopyRequests: [UUID: CopyThumbnailQueue.Request] = [:]
    private var demandTask: Task<Void, Never>?

    private func cancelAllVirtualCopyThumbnailTasks() {
        demandTask?.cancel()
        demandTask = nil
        copyThumbnails.retain([])
        attachedThumbnailIDs.removeAll()
        displayedCopyRequests.removeAll()
    }

    private func isDemanded(_ id: UUID) -> Bool {
        scopedThumbnailDemand.values.contains { $0.contains(id) }
    }

    // The scan normally resolves these. A batch edit may invalidate a few rows.
    // Read those records in the same bounded queue, never in a cell update.
    private func copyParameters(for item: PhotoItem) -> EditParams? {
        guard let copy = item.virtualCopyID else { return nil }
        if current?.id == item.id, loadedPhotoID == item.id { return params }
        return virtualCopyParamsCache[VirtualCopyKey(item.url, copy)]
    }

    private func resolveCopyParameters(_ key: VirtualCopyKey, id: UUID) {
        let request = CopyThumbnailQueue.Request(source: key, params: nil, cameraModel: "")
        copyThumbnails.submit(.init(id: id, request: request, work: {
            .parameters(SidecarStore.load(for: key.url)?.virtualCopies.first { $0.id == key.id }?.params)
        }, publish: { [weak self] result in
            guard let self, case .parameters(let value) = result,
                  let index = self.libraryLookup.byID[id], self.items[index].url == key.url,
                  self.items[index].virtualCopyID == key.id, self.virtualCopyParamsCache[key] == nil else { return }
            guard let value else { self.thumbnailFailures.insert(id); return }
            self.virtualCopyParamsCache[key] = value
            if self.items[index].hasEdits != (value != EditParams()) {
                self.isPublishingDisplayOnly = true
                self.items[index].hasEdits = value != EditParams()
                self.isPublishingDisplayOnly = false
            }
            if self.isDemanded(id) { self.scheduleThumbnailDemand() }
        }))
    }

    private func scheduleVirtualCopyThumbnail(itemID: UUID, request: CopyThumbnailQueue.Request) {
        guard let vcParams = request.params else { return }
        let url = request.source.url
        copyThumbnails.submit(.init(id: itemID, request: request, work: {
            .rendered(Self.renderCopyThumbnail(url: url, params: vcParams, cameraModel: request.cameraModel))
        }, publish: { [weak self] result in
            guard let self, case .rendered(let image) = result,
                  let index = self.libraryLookup.byID[itemID], self.items[index].url == url,
                  self.items[index].virtualCopyID == request.source.id,
                  self.items[index].cameraModel == request.cameraModel,
                  self.copyParameters(for: self.items[index]) == vcParams else { return }
            guard let image else { self.thumbnailFailures.insert(itemID); return }
            self.virtualCopyThumbCache[itemID] = (request, image)
            if self.isDemanded(itemID) {
                self.displayedCopyRequests[itemID] = request
                self.attachThumbnail(image, at: index)
            }
            if self.thumbnailFailures.contains(itemID) { self.thumbnailFailures.remove(itemID) }
        }))
    }

    private func attachThumbnail(_ image: CGImage, at index: Int) {
        attachedThumbnailIDs.insert(items[index].id)
        guard items[index].thumb !== image else { return }
        isPublishingDisplayOnly = true
        defer { isPublishingDisplayOnly = false }
        items[index].thumb = image
    }

    nonisolated private static func renderCopyThumbnail(url: URL, params vcParams: EditParams, cameraModel: String) -> CGImage? {
        if Task.isCancelled { return nil }
        let rawLens = vcParams.rawEmbeddedLensCorrection
        let rawMode = vcParams.rawDecoderMode
        let hlMode = vcParams.libRawHighlightMode
        let resolvedID = DCPProfileEngine.resolveProfileID(requestedName: vcParams.cameraProfileName, cameraModel: cameraModel) ?? vcParams.cameraProfileName
        let useCamSpace = rawMode == .libRaw && LibRawEngine.shared.isAvailable
            && (DCPProfileEngine.loadProfile(id: resolvedID)?.hasCameraMatrix == true)
        let sceneLin = vcParams.colorScience == .sceneOpenDRT
        let neutTone = vcParams.lrCompatibleTone
        guard let decoded = Engine.decode(
            url,
            rawEmbeddedLensCorrection: rawLens,
            rawDecoderMode: rawMode,
            libRawHighlightMode: hlMode,
            useCameraSpace: useCamSpace,
            sceneLinear: sceneLin,
            neutralTone: neutTone,
            shouldCancel: { Task.isCancelled }
        ) else { return nil }
        if Task.isCancelled { return nil }
        let ext = decoded.extent
        let maxEdge = max(ext.width, ext.height)
        let scale = maxEdge > 0 ? min(1.0, 320.0 / maxEdge) : 1.0
        let scaled = scale < 0.999
            ? decoded.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            : decoded
        let rendered: CIImage
        if vcParams.colorScience == .sceneOpenDRT && MetalEngine.shared.isAvailable {
            let sceneOut = Engine.render(scaled, vcParams, bypassDRT: true, useStageCache: false, deferHeavyNeuralOps: true, shouldCancel: { Task.isCancelled })
            if Task.isCancelled { return nil }
            rendered = MetalOpenDRTKernel.apply(sceneOut, params: vcParams, targetPeakNits: 100.0)
        } else {
            rendered = Engine.render(scaled, vcParams, useStageCache: false, deferHeavyNeuralOps: true, shouldCancel: { Task.isCancelled })
        }
        if Task.isCancelled { return nil }
        return Engine.ctx.createCGImage(rendered, from: rendered.extent, format: .RGBA8, colorSpace: Engine.srgb)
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
        applyThumbnailUpdatesImmediately(converted, visibleOnly: true)
    }

    func applyThumbnailUpdatesImmediately(_ updates: [URL: CGImage?], visibleOnly: Bool = false) {
        guard !updates.isEmpty else { return }
        let lookup = libraryLookup
        var updated = items
        var failures = thumbnailFailures
        var changed = false
        for (url, image) in updates {
            for index in lookup.byURL[url] ?? [] {
                let row = updated[index]
                if visibleOnly && !isDemanded(row.id) { continue }
                if row.isVirtualCopy && copyParameters(for: row) != EditParams() { continue }
                if row.thumb !== image {
                    updated[index].thumb = image
                    changed = true
                }
                if image != nil {
                    attachedThumbnailIDs.insert(row.id)
                    failures.remove(row.id)
                } else {
                    attachedThumbnailIDs.remove(row.id)
                    failures.insert(row.id)
                }
            }
        }
        if failures != thumbnailFailures { thumbnailFailures = failures }
        if changed { publishThumbnailRows(updated) }
    }

    private func publishThumbnailRows(_ rows: [PhotoItem]) {
        isPublishingDisplayOnly = true
        defer { isPublishingDisplayOnly = false }
        items = rows
    }

    private func handleMemoryPressure() {
        prefetchTask?.cancel()
        fastCullPrefetchTask?.cancel()
        resumePrefetchAt = ProcessInfo.processInfo.systemUptime + 15
        let curID = current?.id
        let curURL = current?.url
        lastFullResCachedPhotoID = nil
        fastCullCache.removeAll { curURL == nil || $0 != curURL }
        previewFrameCache.removeAll { curID == nil || $0 != curID }
        sourceCache.removeAll { curURL == nil || $0 != curURL }
        virtualCopyThumbCache.removeAll { curID == nil || $0 != curID }
        thumbnails.trim()
        Engine.clearRenderCaches(keepProxySources: false)
    }
    var thumbnailCacheCount: Int { thumbnails.cachedCount }
    var thumbnailActiveCount: Int { thumbnails.activeCount + copyThumbnails.activeCount + (demandTask == nil ? 0 : 1) }
    private enum ThumbnailDemandScope: Hashable { case browser, grid }
    private var scopedThumbnailDemand: [ThumbnailDemandScope: Set<UUID>] = [:]
    private var previewRevision: UInt64 = 0
    private var expectedPreviewRevision: UInt64 = 0
    private var expectedBefore: PreviewFrameKey?
    private var isInteractiveEditing = false
    private var interactiveSettleTask: Task<Void, Never>?
    private var lastSubmittedInteractive = false
    struct CachedSource {
        let version: PhotoSourceStamp?
        let image: CIImage
        let rawLensCorrection: Bool
        let rawDecoderMode: RawDecoderMode
        let libRawHighlightMode: Int
        let useCameraSpace: Bool
        let sceneLinear: Bool
        let neutralTone: Bool
    }
    private struct CachedPreviewEntry {
        let version: PhotoSourceStamp?
        let frame: PreviewFrame
        let sourceSize: CGSize
        let hasDisparity: Bool
        let requestedFullResolution: Bool
    }
    let sourceCache = BoundedCache<URL, CachedSource>(capacity: 6, byteLimit: ImageCacheBudget.bytes(1024)) {
        ImageCacheBudget.estimated($0.image)
    }
    private let previewFrameCache = BoundedCache<UUID, CachedPreviewEntry>(
        capacity: 8, byteLimit: ImageCacheBudget.bytes(384)
    ) { entry in
        let frame = entry.frame
        let imageBytes = frame.image.bytesPerRow * frame.image.height
        let maskBytes = frame.mask.map { $0.bytesPerRow * $0.height } ?? 0
        let metalBytes = frame.metalImage.map { ImageCacheBudget.estimated($0) } ?? 0
        guard metalBytes < Int.max - imageBytes - maskBytes else { return .max }
        return imageBytes + maskBytes + metalBytes
    }
    private struct FastPreview: Sendable {
        let version: PhotoSourceStamp
        let image: CGImage
    }
    private let fastCullCache = BoundedCache<URL, FastPreview>(capacity: 28, byteLimit: ImageCacheBudget.bytes(96)) {
        $0.image.bytesPerRow * $0.image.height
    }
    nonisolated private static func fastPreview(_ url: URL) -> FastPreview? {
        guard !Task.isCancelled, let version = PhotoSourceStamp.capture(url),
              let image = FastCullPreviewEngine.extractFastPreview(for: url, maxPixelSize: 2048),
              !Task.isCancelled, PhotoSourceStamp.capture(url) == version else { return nil }
        return FastPreview(version: version, image: image)
    }
    private var resumePrefetchAt: TimeInterval = 0
    var imageCacheStatistics: [String: CacheStatistics] {
        ["source": sourceCache.statistics, "frame": previewFrameCache.statistics, "cull": fastCullCache.statistics,
         "copy": virtualCopyThumbCache.statistics, "thumbnails": thumbnails.statistics]
    }
    private var lastFullResCachedPhotoID: UUID? = nil
    private var photoSwitchCount: Int = 0
    private var prefetchTask: Task<Void, Never>?
    private var fastCullTask: Task<Void, Never>?
    private var fastCullPrefetchTask: Task<Void, Never>?
    private var deferredRawLoadTask: Task<Void, Never>?
    private var pendingDeferredPhotoLoad: PhotoLoad?
    private let previewLongEdge: CGFloat = 2200
    private let interactiveLongEdge: CGFloat = 1280
    private var folderScanTask: Task<Void, Never>?
    private var folderScanGeneration: UInt64 = 0
    private struct PhotoLoad {
        let url: URL
        let cached: CachedSource?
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
    private func invalidateFolderScan() {
        if cullingTask != nil { invalidateSmartCulling() }
        folderScanGeneration &+= 1
        folderScanTask?.cancel()
        folderScanTask = nil
    }

    private func startFolderScan(_ req: FolderScanRequest) {
        invalidateFolderScan()
        let gen = folderScanGeneration
        let key = sortKey, ascending = sortAscending, metrics = workMetrics
        let progress: @Sendable (Int, Int) -> Void = { [weak self] done, total in
            Task { @MainActor [weak self] in
                guard let self, self.folderScanGeneration == gen, self.folder == req.url,
                      self.activeCardDateDay == req.cardDateDay, self.folderLoading else { return }
                if let day = req.cardDateDay {
                    self.status = "正在读取 \(day)… \(done)/\(total)"
                } else {
                    self.status = "正在读取文件夹… \(done)/\(total)"
                }
            }
        }
        let receipt = clientDelivery
        let priorRevision = clientHistory.revision
        let maps = clientMappingDirectory
        pendingEmptyReceipt = nil
        folderScanTask = Task { [weak self] in
            let worker = Task.detached(priority: .userInitiated) {
                let result = await Self.scanFolder(req, sortKey: key, ascending: ascending, metrics: metrics, progress: progress)
                var saved: ClientReceiptStore.Restore?
                var checked: ClientDeliverySession?
                if let result, !Task.isCancelled {
                    let store = ClientReceiptStore(folder: req.url, mappingDirectory: maps)
                    if let receipt, let priorRevision, (try? store.read().revision) == priorRevision {
                        checked = receipt.rechecked(against: result.items)
                    } else {
                        saved = store.restore(items: result.items)
                    }
                }
                return (result, checked, saved)
            }
            let (result, checked, saved) = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard let self,
                  self.folderScanGeneration == gen,
                  self.folder == req.url,
                  self.activeCardDateDay == req.cardDateDay,
                  !Task.isCancelled else { return }

            self.folderLoading = false
            guard let result else {
                self.tutorialActive = false
                self.tutorialBoundFolderKey = nil
                self.status = "无法读取文件夹（目录不存在或无访问权限）"
                self.folderFailure = self.status
                return
            }
            if req.cardDateDay == nil {
                #if !PHOS_TESTING && !PHOS_APP_TESTING && !PHOS_QA
                self.recentFolders = BridgeFolderStore.recordRecent(req.url)
                #else
                let std = req.url.standardizedFileURL
                self.recentFolders = [std] + self.recentFolders.filter { $0.standardizedFileURL.path != std.path }
                if self.recentFolders.count > BridgeFolderStore.maxRecents {
                    self.recentFolders = Array(self.recentFolders.prefix(BridgeFolderStore.maxRecents))
                }
                #endif
            }
            if let saved { self.restoreClientHistory(saved) }
            if let checked, self.clientDelivery?.id == checked.id {
                self.clientDelivery = checked
                if checked.ids.isEmpty { self.filterClientSelection = false }
            }
            self.items = result.items
            self.virtualCopyParamsCache = result.vcParams
            if !req.preserveSelectionKeys.isEmpty { self.selectedPhotos = result.preserved }
            self.cullMetrics = result.metrics
            self.rowLookup = result.lookup
            self.attachedThumbnailIDs = result.lookup.attached
            if self.sortKey == key, self.sortAscending == ascending { self.orderedLibrary = result.ordered }
            if !self.cullFeatureCache.isEmpty { self.cullFeatureCache = [:] }
            if let day = req.cardDateDay {
                self.status = result.items.isEmpty ? "文件夹里没有支持的图像" : "\(day) · 共 \(result.items.count) 张"
            } else {
                self.status = result.items.isEmpty ? "文件夹里没有支持的图像" : "共 \(result.items.count) 张"
            }
            if result.items.isEmpty {
                self.tutorialActive = false
                self.tutorialBoundFolderKey = nil
            }
            if let targetURL = req.initialSelectURL {
                let targetKey = Self.canonicalPathKey(targetURL)
                if let matchIdx = result.lookup.byCanonicalPath?[targetKey]?.first(where: {
                    result.items[$0].virtualCopyID == req.initialSelectCopyID || req.initialSelectCopyID == nil
                }) {
                    self.select(matchIdx)
                } else if !result.items.isEmpty {
                    self.select(0)
                }
            } else if !result.items.isEmpty {
                self.select(0)
            }
            if let checked, let old = receipt, checked.ids.count < old.ids.count {
                self.status = checked.summary
                self.workflowError = ([checked.summary] + checked.pending.prefix(8)).joined(separator: "\n")
            }
            self.loadThumbnails()
            self.refreshCachedPersonClusters()
            if self.autoCullOnOpen && !result.items.isEmpty {
                self.runSmartCulling()
            }
        }
    }
    // MARK: - L04 解码失败：就地重试 / 在访达定位
    enum DecodeFailureKind: Equatable { case missing, unreadable, corrupt }
    struct DecodeFailureInfo: Equatable {
        let photoID: UUID?
        let url: URL
        let kind: DecodeFailureKind
        var fileExtension: String { url.pathExtension.uppercased() }
    }
    @Published var decodeFailure: DecodeFailureInfo? = nil
    private var decodeRetryingURL: URL? = nil

    private func classifyDecodeFailure(_ url: URL) -> DecodeFailureKind {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) { return .missing }
        if !fm.isReadableFile(atPath: url.path) { return .unreadable }
        return .corrupt
    }

    private func noteDecodeFailure(for url: URL, photoID: UUID?) {
        let kind = classifyDecodeFailure(url)
        decodeFailure = DecodeFailureInfo(photoID: photoID, url: url, kind: kind)
        decodeRetryingURL = nil
        let ext = url.pathExtension.uppercased()
        let label = ext.isEmpty ? url.lastPathComponent : "\(url.lastPathComponent)（.\(ext)）"
        switch kind {
        case .missing: status = "无法读取 \(label)：文件已不在原位置。可重试，或在访达中查看"
        case .unreadable: status = "无法读取 \(label)：没有读取权限。请在访达中检查权限后重试"
        case .corrupt: status = "无法解码 \(label)：格式不受支持或文件已损坏。可重试，或在访达中检查文件"
        }
    }

    /// L04：就地重试当前照片的解码（适用于暂时不可读/被移走后恢复的文件）。
    func retryCurrentDecode() {
        guard let info = decodeFailure, let cur = current, cur.url.standardizedFileURL == info.url.standardizedFileURL else { return }
        decodeFailure = nil
        decodeRetryingURL = cur.url
        sourceCache[cur.url] = nil
        source = nil
        previewing = true
        status = "正在重试读取 \(cur.displayName)…"
        ensureCurrentSourceLoaded()
    }

    func revealDecodeFailureInFinder() {
        guard let info = decodeFailure else { return }
        if FileManager.default.fileExists(atPath: info.url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([info.url])
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([info.url.deletingLastPathComponent()])
        }
    }

    private lazy var sourceQueue: LatestWorkQueue<PhotoLoad, (CIImage?, Bool, PhotoSourceStamp?)> = LatestWorkQueue(
        cancellableOperation: { [workMetrics] request, shouldCancel in
            let version = PhotoSourceStamp.capture(request.url)
            let cached = version != nil && request.cached?.version == version ? request.cached?.image : nil
            if cached == nil { workMetrics.increment("decode") }
            let image = cached ?? Engine.decode(
                request.url,
                rawEmbeddedLensCorrection: request.rawEmbeddedLensCorrection,
                rawDecoderMode: request.rawDecoderMode,
                libRawHighlightMode: request.libRawHighlightMode,
                useCameraSpace: request.useCameraSpace,
                sceneLinear: request.sceneLinear,
                neutralTone: request.neutralTone, shouldCancel: shouldCancel
            )
            let disparity = !shouldCancel() && Engine.hasDisparity(request.url)
            guard !shouldCancel(), PhotoSourceStamp.capture(request.url) == version else { return (nil, false, nil) }
            return (image, disparity, version)
        },
        completion: { [weak self] request, result in
            guard let self, self.current?.url == request.url else { return }
            if self.loadedSourceVersion != result.2 {
                self.previewFrame = nil
                self.fastCullPreview = nil
            }
            // A decoder-settings change is not permission to adopt a replacement
            // file. Preserve the edit and the original identity until a reload.
            if let previous = self.loadedSourceVersion, previous != result.2,
               self.decodeRetryingURL != request.url {
                self.previewing = false
                self.workflowError = L10n.tr("原片或副本已变化或无法读取。请找回原片，核对编辑后重新打开文件夹。")
                self.status = self.workflowError ?? ""
                if self.source == nil { self.noteDecodeFailure(for: request.url, photoID: self.current?.id) }
                return
            }
            self.loadedSourceVersion = result.2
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
                    version: result.2, image: img,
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
                self.noteDecodeFailure(for: request.url, photoID: self.current?.id)
                return
            }
            if self.decodeRetryingURL == request.url {
                self.decodeRetryingURL = nil
                self.status = "已重新读取 \(request.url.lastPathComponent)"
            }
            if self.decodeFailure?.photoID == self.current?.id || self.decodeFailure?.url == request.url {
                self.decodeFailure = nil
            }
            if self.previewFrame?.key.photoID == self.current?.id,
               self.previewFrame?.key.purpose == .edited,
               !self.cropMode, !self.showDepthOverlay, !self.softProof.enabled, !self.lensCompare,
               !self.showMaskOverlay, !self.showPortraitMaskOverlay,
               (!(self.fullResPreview || self.oneToOne) || self.previewFrame?.fullResolution == true),
               !self.previewQueue.hasPendingWork,
               self.previewFrame?.key.paramsFingerprint == (PreviewFrame.fingerprint(self.params) + self.currentPreviewSuffix(for: self.params)) {
                self.previewing = false
            } else {
                self.render()
            }
            if self.portraitFaceStatus == .unknown && self.isPortraitPaneVisible {
                self.checkPortraitFacePresence()
            }
            if self.showBefore { self.refreshBefore() }
            self.prefetchNeighborSources()
        },
        onIdle: { [weak self] in
            guard let self else { return }
            let sourceBusy = self.sourceQueue.isRunning || self.sourceQueue.hasPendingWork || self.pendingDeferredPhotoLoad != nil
            let previewBusy = self.previewQueue.isRunning || self.previewQueue.hasPendingWork
            if self.source == nil && !sourceBusy && !previewBusy && self.previewing {
                self.previewing = false
            }
        })
    private var suggestSourceTasks: [UUID: Task<Void, Never>] = [:]

    private func cancelAllRetouchSourceSuggestions() {
        for task in suggestSourceTasks.values { task.cancel() }
        suggestSourceTasks.removeAll()
    }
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
                workMetrics.increment("staleFrameRejected")
                let sourceBusy = sourceQueue.isRunning || sourceQueue.hasPendingWork || pendingDeferredPhotoLoad != nil
                if !previewQueue.hasPendingWork && !sourceBusy && previewing {
                    previewing = false
                }
                return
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
                        version: loadedSourceVersion, frame: result.edited,
                        sourceSize: sourceSize,
                        hasDisparity: hasDisparity,
                        requestedFullResolution: request.fullResolution
                    )
                }
                if request.deferHeavyNeuralOps, !request.isInteractiveDraft,
                   workspaceSession?.mode != .browse,
                   !cropMode,
                   let src = source, current?.id == request.photoID,
                   cropMode == request.cropMode {
                    var fullParams = cropMode ? (presetPreviewParams ?? params).cropNeutral : (presetPreviewParams ?? params)
                    if lensCompare && !cropMode { fullParams.lensCorrection = nil }
                    previewing = true
                    submitPreview(
                        source: src,
                        parameters: fullParams,
                        mask: (showPortraitMaskOverlay && !cropMode) ? PortraitMaskID.preview : (showMaskOverlay && !cropMode ? selectedMask : nil),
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
        },
        onIdle: { [weak self] in
            guard let self else { return }
            let sourceBusy = self.sourceQueue.isRunning || self.sourceQueue.hasPendingWork || self.pendingDeferredPhotoLoad != nil
            if !self.previewQueue.hasPendingWork && !sourceBusy && self.previewing {
                self.previewing = false
            }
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
        // 切目录/切日期即离开原来源：作废进行中的浏览带入元数据读取，旧结果不得回写。
        cancelCardImportBrowseMetadataLoad()
        if cropSession != nil {
            suspendActiveCropDraftIfDirty()
            cancelCrop()
        }
        guard !syncRunning, !metadataWriting, saveCurrent() else { return false }
        clearStyleLearning()
        tutorialActive = false
        tutorialBoundFolderKey = nil
        pendingBrushCreation = false
        cancelMaskDrawing()
        cancelInteractiveEdit()
        prefetchTask?.cancel()
        fastCullTask?.cancel(); fastCullTask = nil
        fastCullPrefetchTask?.cancel(); fastCullPrefetchTask = nil
        deferredRawLoadTask?.cancel(); deferredRawLoadTask = nil
        pendingDeferredPhotoLoad = nil
        invalidateFolderScan()
        presetPreviewParams = nil
        cancelAllRetouchSourceSuggestions()
        sourceQueue.invalidate()
        previewQueue.invalidate()
        beforeQueue.invalidate()
        Engine.clearRenderCaches(keepProxySources: false)
        invalidateSmartCulling()
        cullMetrics.removeAll()
        cullFeatureCache.removeAll()
        cancelFaceIndexing()
        personClusters.removeAll()
        filterPersonClusterID = nil
        pendingThumbFlushTask?.cancel(); pendingThumbFlushTask = nil
        pendingThumbUpdates.removeAll()
        scopedThumbnailDemand.removeAll()
        cancelAllVirtualCopyThumbnailTasks()
        virtualCopyThumbCache.removeAll()
        virtualCopyParamsCache.removeAll()
        lastCullBatchUndo.removeAll()
        failedKeyword = nil
        thumbnails.reset()
        currentIndex = -1
        loadedPhotoID = nil; lastBatchRenameReceipt = batchRenameReceiptsByFolder[batchRenameFolderKey(url)]; comparePrimaryID = nil
        sidecarReadFailed = false; sidecarReadFailure = nil; sidecarCorruptFileURLs = []
        saveFailurePending = nil; lastPersistedSnapshot = nil
        deletedVirtualCopies.removeAll()
        photoHistoryCache.removeAll(); photoHistoryLRU.removeAll()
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
        invalidateSmartCulling()
        cullMetrics.removeAll()
        cullFeatureCache.removeAll()
        cancelFaceIndexing()
        personClusters.removeAll()
        filterPersonClusterID = nil
        onDemandEyeFocus.removeAll()
        eyeLoupeFaceIndex = 0
        clearAllPhotoFilters()
        expandedBurstGroups.removeAll()
        comparePrimaryID = nil
        multiViewGeneration &+= 1
        multiViewWorker?.cancel()
        multiViewWorker = nil
        multiViewPendingQueue.removeAll()
        if !multiViewFrames.isEmpty { multiViewFrames.removeAll() }
        if !multiViewFailedIDs.isEmpty { multiViewFailedIDs.removeAll() }
        multiViewOrder.removeAll()
        multiViewLoadingIDs.removeAll()
        clearAutoTone()
        clearCropSuggestions()
        resetPortraitTransientState()
        endStylePair()
        nativeAIDraft.clearResultsForPhotoChange()
        nativeAIDraft.basePhotoID = nil
        sourceCache.removeAll()
        previewFrameCache.removeAll()
        fastCullCache.removeAll()
        lastFullResCachedPhotoID = nil
        photoSwitchCount = 0
        activeCardDateDay = activeCardDay
        folder = url
        folderLoading = true; folderFailure = nil; thumbnailFailures = []; savedSidecarFingerprint = nil
        return true
    }

    func openFolder(_ requestedURL: URL, includeSubfolders sub: Bool) {
        suppressSubfolderRescan = true
        includeSubfolders = sub
        suppressSubfolderRescan = false
        openFolder(requestedURL)
    }

    private func reloadCurrentFolderForSubfolderToggle() {
        guard let url = folder else { return }
        if cropSession != nil {
            suspendActiveCropDraftIfDirty()
            cancelCrop()
        }
        guard !syncRunning, saveCurrent() else { return }
        if let prevID = current?.id,
           history.stack.count > 1,
           history.stack.indices.contains(history.index),
           history.stack[history.index] == params {
            cacheCurrentHistory(for: prevID)
        }
        pendingBrushCreation = false
        let prevFocusURL = current?.url
        let prevFocusCopyID = current?.virtualCopyID
        let selKeys = Set(items.filter { selectedPhotos.contains($0.id) }.map {
            "\(Self.canonicalPathKey($0.url))|\($0.virtualCopyID?.uuidString ?? "")"
        })
        cancelMaskDrawing()
        cancelInteractiveEdit()
        prefetchTask?.cancel()
        fastCullTask?.cancel(); fastCullTask = nil
        fastCullPrefetchTask?.cancel(); fastCullPrefetchTask = nil
        deferredRawLoadTask?.cancel(); deferredRawLoadTask = nil
        pendingDeferredPhotoLoad = nil
        invalidateFolderScan()
        presetPreviewParams = nil
        cancelAllRetouchSourceSuggestions()
        sourceQueue.invalidate()
        previewQueue.invalidate()
        beforeQueue.invalidate()
        Engine.clearRenderCaches(keepProxySources: false)
        invalidateSmartCulling()
        cullMetrics.removeAll()
        cullFeatureCache.removeAll()
        cancelFaceIndexing()
        personClusters.removeAll()
        filterPersonClusterID = nil
        pendingThumbFlushTask?.cancel(); pendingThumbFlushTask = nil
        pendingThumbUpdates.removeAll()
        scopedThumbnailDemand.removeAll()
        cancelAllVirtualCopyThumbnailTasks()
        virtualCopyThumbCache.removeAll()
        virtualCopyParamsCache.removeAll()
        thumbnails.reset()
        currentIndex = -1
        loadedPhotoID = nil
        source = nil
        previewFrame = nil
        fastCullPreview = nil
        beforeFrame = nil
        folderLoading = true
        folderFailure = nil
        thumbnailFailures = []
        savedSidecarFingerprint = nil
        status = "正在更新目录视图…"
        startFolderScan(FolderScanRequest(
            url: url,
            recursive: includeSubfolders,
            cardDateDay: activeCardDateDay,
            preIndexedEntries: nil,
            preIndexedSidecars: nil,
            initialSelectURL: prevFocusURL,
            initialSelectCopyID: prevFocusCopyID,
            preserveSelectionKeys: selKeys
        ))
    }

    @discardableResult
    func openFolder(_ requestedURL: URL) -> Bool {
        if cropSession != nil {
            suspendActiveCropDraftIfDirty()
            cancelCrop()
        }
        guard !syncRunning, saveCurrent() else { return false }
        #if PHOS_QA
        let url: URL
        do {
            url = try QAWorkspace.scope.importFolder(requestedURL, extensions: Engine.browseSet)
        } catch {
            workflowError = "QA 素材复制失败，未打开原目录。\n\(error.localizedDescription)"
            return false
        }
        #else
        let url = requestedURL
        #endif
        guard resetStateBeforeFolderOpen(url: url, activeCardDay: nil) else { return false }
        status = "正在读取文件夹…"
        startFolderScan(FolderScanRequest(
            url: url,
            recursive: includeSubfolders,
            cardDateDay: nil,
            preIndexedEntries: nil,
            preIndexedSidecars: nil
        ))
        return true
    }

    private func loadThumbnails() {
        requestThumbnails(Set(items.prefix(18).map(\.id)))
    }
    func requestThumbnails(_ ids: Set<UUID>) {
        scopedThumbnailDemand[.browser] = ids
        applyEffectiveThumbnailDemand()
    }
    func setGridThumbnailDemand(_ ids: Set<UUID>) {
        if ids.isEmpty {
            scopedThumbnailDemand.removeValue(forKey: .grid)
            applyEffectiveThumbnailDemand()
        } else {
            scopedThumbnailDemand[.grid] = ids
            scheduleThumbnailDemand()
        }
    }

    private func scheduleThumbnailDemand() {
        guard demandTask == nil else { return }
        demandTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            self.demandTask = nil
            self.applyEffectiveThumbnailDemand()
        }
    }

    private func applyEffectiveThumbnailDemand() {
        demandTask?.cancel()
        demandTask = nil
        let lookup = libraryLookup
        var demand = Set<UUID>()
        for ids in scopedThumbnailDemand.values { demand.formUnion(ids) }
        let indices = demand.compactMap { lookup.byID[$0] }.sorted()
        var regular = [Int](), custom = Set<UUID>()
        var updated = items, changed = false
        func assign(_ image: CGImage?, at index: Int) {
            if updated[index].thumb !== image {
                updated[index].thumb = image
                changed = true
            }
            let id = updated[index].id
            if image == nil { attachedThumbnailIDs.remove(id) }
            else { attachedThumbnailIDs.insert(id) }
        }
        for id in attachedThumbnailIDs.subtracting(demand) {
            if let index = lookup.byID[id] { assign(nil, at: index) }
            displayedCopyRequests[id] = nil
        }
        for index in indices {
            let item = updated[index]
            guard let copyID = item.virtualCopyID else { regular.append(index); continue }
            guard let value = copyParameters(for: item) else {
                custom.insert(item.id)
                assign(nil, at: index)
                displayedCopyRequests[item.id] = nil
                resolveCopyParameters(VirtualCopyKey(item.url, copyID), id: item.id)
                continue
            }
            if value == EditParams() {
                regular.append(index)
                displayedCopyRequests[item.id] = nil
                continue
            }
            let request = CopyThumbnailQueue.Request(source: VirtualCopyKey(item.url, copyID),
                                                     params: value, cameraModel: item.cameraModel)
            if displayedCopyRequests[item.id] == request && item.thumb != nil { continue }
            if let cached = virtualCopyThumbCache[item.id], cached.request == request {
                assign(cached.image, at: index)
                displayedCopyRequests[item.id] = request
            } else {
                custom.insert(item.id)
                assign(nil, at: index)
                displayedCopyRequests[item.id] = nil
                scheduleVirtualCopyThumbnail(itemID: item.id, request: request)
            }
        }
        copyThumbnails.retain(custom)
        thumbnails.request(regular.map { updated[$0].url })
        for index in regular { assign(thumbnails.image(for: updated[index].url), at: index) }
        if changed { publishThumbnailRows(updated) }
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
        fastCullCache[url]?.image
    }

    var isSourceLoading: Bool {
        sourceQueue.isRunning || sourceQueue.hasPendingWork || pendingDeferredPhotoLoad != nil
    }

    func ensureCurrentSourceLoadedIfDeferred() {
        deferredRawLoadTask?.cancel()
        deferredRawLoadTask = nil
        guard let pending = pendingDeferredPhotoLoad else { return }
        pendingDeferredPhotoLoad = nil
        sourceQueue.submit(pending)
    }

    func ensureCurrentSourceLoaded() {
        if pendingDeferredPhotoLoad != nil {
            ensureCurrentSourceLoadedIfDeferred()
            return
        }
        guard source == nil, let it = current, !sidecarReadFailed,
              !sourceQueue.isRunning, !sourceQueue.hasPendingWork else { return }
        submitSourceLoad(for: it)
    }

    private func submitSourceLoad(for it: PhotoItem) {
        let u = it.url
        let rawLens = params.rawEmbeddedLensCorrection
        let rawMode = params.rawDecoderMode
        let hlMode = params.libRawHighlightMode
        let useCamSpace = shouldUseCameraSpace(for: params)
        let sceneLin = params.colorScience == .sceneOpenDRT
        let neutTone = params.lrCompatibleTone
        let cachedImg = sourceCache[u].flatMap {
            ($0.rawLensCorrection == rawLens && $0.rawDecoderMode == rawMode
             && $0.libRawHighlightMode == hlMode && $0.useCameraSpace == useCamSpace
             && $0.sceneLinear == sceneLin && $0.neutralTone == neutTone) ? $0 : nil
        }
        previewing = true
        sourceQueue.submit(PhotoLoad(
            url: u, cached: cachedImg, rawEmbeddedLensCorrection: rawLens,
            rawDecoderMode: rawMode, libRawHighlightMode: hlMode,
            useCameraSpace: useCamSpace, sceneLinear: sceneLin, neutralTone: neutTone
        ))
    }

    @discardableResult func select(_ i: Int) -> Bool {
        guard !syncRunning, i >= 0, i < items.count else { return false }
        guard i != currentIndex || source == nil else { return true }
        if cropSession != nil {
            suspendActiveCropDraftIfDirty()
            cancelCrop()
        }
        parameterNudge.flushPendingCommit()
        let finish = finishPendingPhotoEdit; finishPendingPhotoEdit = nil; pendingPhotoEditID = nil; finish?()
        presetPreviewParams = nil
        pendingBrushCreation = false
        guard saveCurrent() else { return false }
        if let prevID = current?.id,
           history.stack.count > 1,
           history.stack.indices.contains(history.index),
           history.stack[history.index] == params {
            cacheCurrentHistory(for: prevID)
        }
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
        cancelAllRetouchSourceSuggestions()
        sourceQueue.invalidate()
        previewQueue.invalidate()
        beforeQueue.invalidate()
        Engine.evictFullResSourceCache()
        if wasOneToOneOrFull {
            MetalEngine.shared.purgeGPUCaches()
        } else if photoSwitchCount % 8 == 0 {
            MetalEngine.shared.purgeAfterPhotoSwitch()
        }
        lensCompare = false; lensGrid = false
        preferredNextVisiblePhotoID = nil; preferredPrevVisiblePhotoID = nil
        let wasUnselected = currentIndex < 0
        let previousStatusOwner = statusOwnerPhotoID
        currentIndex = i
        loadedPhotoID = items[i].id
        clearCollectionPreview()
        stylePairDidSelect(items[i])
        clearPhotoBoundStatusForSelection(previousOwner: previousStatusOwner, nextID: items[i].id)
        decodeFailure = nil
        decodeRetryingURL = nil
        let item = items[i]
        let u = item.url
        let vcID = item.virtualCopyID
        source = nil
        beforeFrame = nil
        expectedBefore = nil
        sourceSize = .zero
        if workspaceSession?.lockViewportOnSwitch == true {
            workspaceSession?.clampViewportCenterForSwitch()
        } else {
            oneToOne = false
            zoom = 1
            workspaceSession?.resetManualViewport()
            canvasResetID = UUID()
        }
        hasDisparity = false
        whiteBalancePicker = false
        pointColorPicker = false
        // A path can be reused by a camera import or an external replacement.
        // Check once on selection, never in the grid's drawing code.
        let version = PhotoSourceStamp.capture(u)
        let cachedSource = sourceCache[u]
        let cachedFrame = previewFrameCache[item.id]
        let cachedFast = fastCullCache[u]
        loadedSourceVersion = version
        let changedOnDisk = cachedSource.map { $0.version != version } == true
            || cachedFrame.map { $0.version != version } == true
            || cachedFast.map { $0.version != version } == true
        if changedOnDisk {
            sourceCache[u] = nil
            fastCullCache[u] = nil
            thumbnails.invalidate(url: u)
            pendingThumbUpdates[u] = nil
            let rows = indices(forSource: u)
            let ids = rows.map { items[$0].id }
            invalidatePreviewCache(for: ids)
            // A replacement invalidates all attached copies, including custom
            // thumbnails. A missing image here is not a failed decode.
            if rows.contains(where: { items[$0].thumb != nil }) {
                var refreshed = items
                for row in rows { refreshed[row].thumb = nil }
                attachedThumbnailIDs.subtract(ids)
                publishThumbnailRows(refreshed)
            }
            if !thumbnailFailures.isDisjoint(with: ids) { thumbnailFailures.subtract(ids) }
            fastCullPreview = nil
        } else {
            fastCullPreview = cachedFast.map { (item.id, $0.image) }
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
        eyeLoupeFaceIndex = 0
        clearAutoTone()
        currentEstimateReceipt = nil
        clearCropSuggestions()
        resetPortraitTransientState()
        sidecarReadFailed = false
        sidecarReadFailure = nil
        sidecarCorruptFileURLs = []
        saveFailurePending = nil
        lastPersistedSnapshot = nil
        params = EditParams(); history.reset()
        currentKeywords = []; currentVirtualCopies = []
        do {
            let stored = try SidecarStore.read(for: u)
            let xmpFallback = stored == nil ? XMPSidecar.read(for: u)?.toSidecar(cameraModel: items[i].cameraModel) : nil
            if stored == nil && xmpFallback == nil &&
                FileManager.default.fileExists(atPath: XMPSidecar.url(for: u).path) {
                // Keep the image viewable, but never turn defaults into a replacement record.
                sidecarReadFailed = true
                let msg = L10n.tr("无法读取 XMP，照片仅供查看。请修复旁档后重新打开。") + "\n" + u.lastPathComponent
                sidecarReadFailure = msg
                sidecarCorruptFileURLs = [XMPSidecar.url(for: u)]
                workflowError = msg
            }
            let sc = stored ?? xmpFallback
            snapshots = sc?.snapshots ?? []
            currentKeywords = sc?.keywords ?? []
            currentVirtualCopies = sc?.virtualCopies ?? []
            if let vcID, let vc = sc?.virtualCopies.first(where: { $0.id == vcID }) {
                params = vc.params
                snapshots = vc.snapshots
                virtualCopyParamsCache[VirtualCopyKey(u, vcID)] = vc.params
            } else if vcID != nil {
                throw CocoaError(.fileReadNoSuchFile)
            } else if let sc {
                params = sc.params
            }
            if let sc { publishPhotoMetadata([i: item.adopting(sc)]) }
            applyAutoToneHistoryState(sc?.resume(for: vcID)?.restored(for: version, copy: vcID, params: params))
            rememberCurrentEdit()
        } catch {
            sidecarReadFailed = true
            let errMsg = "无法读取 \(u.lastPathComponent) 的编辑记录，原文件未修改。\n\(error.localizedDescription)"
            sidecarReadFailure = errMsg
            sidecarCorruptFileURLs = [SidecarStore.existingURL(for: u)]
            previewFrame = nil
            expectedPreviewRevision = previewRevision
            snapshots = []
            selectedMask = nil
            previewing = false
            workflowError = errMsg
            // Keep the original viewable and allow explicit, unadjusted export.
            // A missing virtual copy cannot be reconstructed from the original.
            guard vcID == nil else { return false }
            savedSidecarFingerprint = nil
        }
        if !sidecarReadFailed, !changedOnDisk, let cachedHistory = photoHistoryCache[item.id],
           cachedHistory.stack.indices.contains(cachedHistory.index),
           cachedHistory.stack[cachedHistory.index] == params,
           cachedHistory.autoToneStack.indices.contains(cachedHistory.index),
           cachedHistory.autoToneStack[cachedHistory.index]?.storedFields == currentAutoToneHistoryState()?.storedFields {
            history.restoreCached(
                stack: cachedHistory.stack,
                index: cachedHistory.index,
                metadataStack: cachedHistory.metadataStack,
                autoToneStack: cachedHistory.autoToneStack,
                actionLabels: cachedHistory.actionLabels
            )
            applyAutoToneHistoryState(history.currentAutoTone)
            rememberCurrentEdit()
        } else {
            history.reset(params, metadata: currentMetadataHistoryState(), autoTone: currentAutoToneHistoryState())
        }
        selectedMask = nil
        guidedUprightActive = false
        let rawLens = params.rawEmbeddedLensCorrection
        let rawMode = params.rawDecoderMode
        let hlMode = params.libRawHighlightMode
        let useCamSpace = shouldUseCameraSpace(for: params)
        let sceneLin = params.colorScience == .sceneOpenDRT
        let neutTone = params.lrCompatibleTone
        let cachedImg = cachedSource.flatMap {
            (!changedOnDisk && version != nil && $0.rawLensCorrection == rawLens && $0.rawDecoderMode == rawMode
             && $0.libRawHighlightMode == hlMode && $0.useCameraSpace == useCamSpace
             && $0.sceneLinear == sceneLin && $0.neutralTone == neutTone) ? $0 : nil
        }
        let expectedFP = PreviewFrame.fingerprint(params) + currentPreviewSuffix(for: params)
        let wantFull = fullResPreview || oneToOne
        let matchedPreview: CachedPreviewEntry? = (!cropMode && !showDepthOverlay && !softProof.enabled && !lensCompare && !showMaskOverlay && !showPortraitMaskOverlay)
            ? cachedFrame.flatMap { entry in
                guard !changedOnDisk, version != nil, entry.version == version else { return nil }
                let resOK = (entry.requestedFullResolution == wantFull) || (wantFull && entry.frame.fullResolution)
                return (entry.frame.key.paramsFingerprint == expectedFP && resOK) ? entry : nil
            }
            : nil

        if let cachedImg, let matchedPreview {
            source = cachedImg.image
            sourceSize = matchedPreview.sourceSize != .zero ? matchedPreview.sourceSize : cachedImg.image.extent.size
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

        if matchedPreview == nil && fastCullPreview == nil {
            let targetPhotoID = item.id
            let targetURL = u
            fastCullTask = Task { [weak self] in
                let worker = Task.detached(priority: .userInitiated) { Self.fastPreview(targetURL) }
                let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
                guard let self, let result, !Task.isCancelled, self.current?.id == targetPhotoID,
                      self.loadedSourceVersion == result.version else { return }
                self.fastCullCache[targetURL] = result
                self.fastCullPreview = (targetPhotoID, result.image)
            }
        }
        prefetchFastCullNeighbors()

        let loadRequest = PhotoLoad(url: u, cached: cachedImg, rawEmbeddedLensCorrection: rawLens,
                                    rawDecoderMode: rawMode, libRawHighlightMode: hlMode,
                                    useCameraSpace: useCamSpace, sceneLinear: sceneLin, neutralTone: neutTone)
        #if !PHOS_TESTING && !PHOS_APP_TESTING
        if workspaceSession?.mode == .browse && browseFastCullEnabled && !oneToOne && params == EditParams() && cachedImg == nil && matchedPreview == nil {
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
            return true
        }
        #endif
        sourceQueue.submit(loadRequest)
        return true
    }

    func invalidateVirtualCopyParamsCache(for copyIDs: [UUID], at url: URL) {
        for copyID in copyIDs { virtualCopyParamsCache[VirtualCopyKey(url, copyID)] = nil }
    }

    func invalidatePreviewCache(for ids: [UUID]) {
        let lookup = libraryLookup
        for id in ids {
            if let index = lookup.byID[id], let vcID = items[index].virtualCopyID {
                virtualCopyParamsCache[VirtualCopyKey(items[index].url, vcID)] = nil
            }
            previewFrameCache[id] = nil
            virtualCopyThumbCache[id] = nil
            displayedCopyRequests[id] = nil
            copyThumbnails.cancel(id)
            if multiViewFailedIDs.contains(id) { multiViewFailedIDs.remove(id) }
        }
        if ids.contains(where: isDemanded) { scheduleThumbnailDemand() }
    }

    func upgradeDeferredNeuralPreviewIfNeeded() {
        ensureCurrentSourceLoaded()
        guard let src = source, !cropMode else { return }
        let wantFullRes = oneToOne || fullResPreview
        if Engine.hasHeavyColdNeuralOps(
            source: src,
            longEdge: wantFullRes ? max(src.extent.width, src.extent.height) : previewLongEdge,
            fullResolution: wantFullRes,
            params: params
        ) {
            render()
        }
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

    @discardableResult
    func applyAdjustmentPreset(_ preset: Preset, amount: Double = 1,
                               mode: PresetApplyMode? = nil) -> Bool {
        guard source != nil, current != nil, !syncRunning, !sidecarReadFailed, cropSession == nil else {
            status = "当前照片暂时无法应用预设"
            return false
        }
        let selectedMode = mode ?? PresetApplyMode(rawValue: UserDefaults.standard.string(forKey: "phos.presetApplyMode.v1") ?? "") ?? .full
        let next = resolvedPresetParams(preset, amount: amount, preserveWBAndExposure: selectedMode == .preserveExposureWB,
                                        styleOverlay: selectedMode == .styleOverlay)
        previewPresetLive(nil)
        clearAutoTone()
        return commit(next, label: L10n.tr("应用预设"))
    }

    func resolvedPresetParams(_ preset: Preset, amount: Double = 1.0,
                              preserveWBAndExposure: Bool = false,
                              styleOverlay: Bool = false) -> EditParams {
        var next = preset.applied(to: params, amount: amount,
                                  preserveWBAndExposure: preserveWBAndExposure,
                                  styleOverlay: styleOverlay)
        if !next.cameraProfileName.isEmpty,
           let resolvedID = DCPProfileEngine.resolveProfileID(requestedName: next.cameraProfileName, cameraModel: current?.cameraModel) {
            next.cameraProfileName = resolvedID
        }
        let isRaw = current.map { Engine.rawSet.contains($0.url.pathExtension.lowercased()) } ?? false
        if amount > 1e-6 && isRaw && preset.isLRPreset && next.adobeLook.isEmpty && next.cameraProfileName.isEmpty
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
        guard isCurrentPhotoInTutorialSession else { return }
        if !tutorialStepLightDone {
            if abs(params.exposure) > 0.01 || abs(params.highlights) > 0.5 || abs(params.shadows) > 0.5
                || abs(params.contrast) > 0.5 || params.colorScience == .sceneOpenDRT {
                tutorialStepLightDone = true
            }
        }
        // N07：蒙版步骤依据「当前是否真有启用的蒙版」前进/回退，而不再是粘性布尔值。
        // 只打开画笔（pendingBrushCreation，无蒙版）不算；撤销回空层后回到待画笔状态，可重新落笔完成。
        let maskEvidence = params.masks.contains(where: { $0.enabled })
        if tutorialStepMaskDone, !maskEvidence, !pendingBrushCreation {
            pendingBrushCreation = true
            maskTool = .paint
            showMaskOverlay = true
        }
        tutorialStepMaskDone = maskEvidence
        if !tutorialStepFilmDone && (params.filmPrintPreset != .none || !params.clutName.isEmpty) {
            tutorialStepFilmDone = true
        }
    }

    func loadDemoPhotos(startTutorial: Bool, resetToFreshCopy: Bool = true) {
        guard !syncRunning && !jobRunning else {
            workflowError = L10n.tr("当前正在执行同步或导出处理，请完成后再切换至练习样张。")
            status = "正在处理任务，无法载入练习样张"
            return
        }
        guard confirmLeaveCurrentPhotoInUI(on: NSApp.keyWindow ?? NSApp.mainWindow) else { return }
        status = "正在准备练习样张…"
        Task {
            do {
                let dir = try await Task.detached(priority: .userInitiated) {
                    let targetDir = try DemoPhotoFactory.ensureDemoFolder()
                    if startTutorial && resetToFreshCopy {
                        try DemoPhotoFactory.archiveExistingSidecars(in: targetDir)
                    }
                    return targetDir
                }.value
                await MainActor.run {
                    guard !self.syncRunning && !self.jobRunning else {
                        self.workflowError = L10n.tr("当前正在执行同步或导出处理，已取消切换至练习样张。")
                        self.status = "正在处理任务，无法载入练习样张"
                        return
                    }
                    guard self.openFolder(dir) else { return }
                    if startTutorial {
                        self.tutorialStepLightDone = false
                        self.tutorialStepMaskDone = false
                        self.tutorialStepFilmDone = false
                        self.tutorialStepCompareDone = false
                        self.tutorialBoundFolderKey = Self.canonicalPathKey(dir)
                        self.tutorialActive = true
                        if self.workspaceSession?.mode == .browse {
                            self.workspaceSession?.quickReviewActive = false
                            self.workspaceSession?.mode = .edit
                            self.canvasDisplayMode = .single
                        }
                    }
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

    @discardableResult
    func applyAICandidate(_ proposed: EditParams, statusMessage: String,
                          styleProof: StyleApplicationProof? = nil) -> Bool {
        guard requireWritableCurrent() else { return false }
        guard !syncRunning, current != nil, source != nil else { return false }
        guard !sidecarReadFailed else {
            status = "旁档损坏只读，请先备份损坏旁档并恢复可编辑"
            return false
        }
        parameterEdits.finishCurrent()
        if cropSession != nil {
            if hasDirtyCropDraft {
                finishCrop()
            } else {
                cropSession = nil
                cropMode = false
            }
        } else {
            cropMode = false
        }
        pendingBrushCreation = false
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
        showPortraitMaskOverlay = false
        resetPortraitTransientState()
        selectedMask = nil
        if let styleProof, !styleProofIsCurrent(styleProof) { return false }
        // Suppress invalidation only during this synchronous commit. A failed
        // write rolls back to exactly the preview the user can still retry.
        committingStyle = styleProof != nil
        defer { committingStyle = false }
        let autoToneBefore = currentAutoToneHistoryState()
        clearAutoTone()
        currentEstimateReceipt = styleProof?.estimate
        clearCropSuggestions()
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
        presetPreviewParams = nil
        // A05：保存失败时不能只留「界面新值 + 磁盘旧值」。先记住提交前状态，失败则整组回滚，
        // 让界面值/历史与重开读回一致；候选留给上层（applyAICandidate 返回 false，面板不显示成功）。
        let paramsBefore = params
        let snapshotsBefore = snapshots
        let selectedMaskBefore = selectedMask
        let historyBefore = (stack: history.stack, index: history.index,
                             metadata: history.metadataStack, autoTone: history.autoToneStack,
                             labels: history.actionLabels)
        guard commit(proposed, label: L10n.tr("AI 修图"), styleProof: styleProof) else {
            if saveFailurePending != nil {
                history.restoreCached(stack: historyBefore.stack, index: historyBefore.index,
                                      metadataStack: historyBefore.metadata,
                                      autoToneStack: historyBefore.autoTone,
                                      actionLabels: historyBefore.labels)
                params = paramsBefore
                snapshots = snapshotsBefore
                reconcileSelectionWithCurrentParams()
                selectedMask = selectedMaskBefore
                saveFailurePending = nil
                if !reloadSourceIfRawSettingsChanged() { render() }
                workflowError = L10n.tr("AI 调整保存失败，已恢复为保存前的调整；候选仍保留，可重试。")
                status = L10n.tr("AI 调整未写入磁盘，已恢复保存前的值")
            }
            applyAutoToneHistoryState(autoToneBefore)
            return false
        }
        syncDefaultOriginalCropLock()
        status = statusMessage
        return true
    }

    private func currentMetadataHistoryState() -> PhotoMetadataHistoryState? {
        guard items.indices.contains(currentIndex) else { return nil }
        let it = items[currentIndex]
        return PhotoMetadataHistoryState(
            rating: it.persistedRating,
            picked: it.picked,
            rejected: it.rejected,
            colorLabel: it.colorLabel,
            keywords: currentKeywords
        )
    }

    private func currentAutoToneHistoryState() -> AutoToneHistoryState? {
        let snap = AutoToneHistoryState(
            autoSolution: autoSolution,
            autoScene: autoScene,
            neuralAutoBaseline: neuralAutoBaseline,
            neuralAutoTarget: neuralAutoTarget,
            neuralAutoStyle: neuralAutoStyle,
            neuralAutoLastApplied: neuralAutoLastApplied,
            autoPreWBGains: autoPreWBGains,
            autoAppliedWBGains: autoAppliedWBGains,
            autoStrength: autoStrength, estimate: currentEstimateReceipt
        )
        return snap.isEmpty ? nil : snap
    }

    private func applyAutoToneHistoryState(_ autoState: AutoToneHistoryState?) {
        autoToneRequestID = UUID()
        autoRunning = false
        autoRuleGestureStartStrength = nil
        currentEstimateReceipt = autoState?.estimate
        guard let autoState, !autoState.isEmpty else {
            clearAutoTone()
            return
        }
        autoSolution = autoState.autoSolution
        autoScene = autoState.autoScene
        neuralAutoBaseline = autoState.neuralAutoBaseline
        neuralAutoTarget = autoState.neuralAutoTarget
        neuralAutoStyle = autoState.neuralAutoStyle
        neuralAutoLastApplied = autoState.neuralAutoLastApplied
        autoPreWBGains = autoState.autoPreWBGains
        autoAppliedWBGains = autoState.autoAppliedWBGains
        autoStrength = autoState.autoStrength
    }

    private func applyMetadataHistoryState(_ meta: PhotoMetadataHistoryState) {
        guard items.indices.contains(currentIndex), let cur = current else { return }
        // 历史里存持久星级；恢复 0 星时若当前仅是配对展示补星则保留展示星，绝不把 0 当补星写入。
        if !(items[currentIndex].ratingIsDisplayFill && meta.rating == 0) {
            items[currentIndex].rating = meta.rating
            items[currentIndex].ratingIsDisplayFill = false
        }
        items[currentIndex].picked = meta.picked
        items[currentIndex].rejected = meta.rejected
        items[currentIndex].colorLabel = meta.colorLabel
        currentKeywords = meta.keywords
        let key = Self.canonicalPathKey(cur.url)
        for idx in items.indices where Self.canonicalPathKey(items[idx].url) == key {
            items[idx].keywords = meta.keywords
        }
    }

    func reconcileSelectionWithCurrentParams() {
        if let selMask = selectedMask {
            if let mask = params.masks.first(where: { $0.id == selMask }) {
                if let compID = selectedMaskComponentID,
                   !mask.components.contains(where: { $0.id == compID }) {
                    selectedMaskComponentID = nil
                }
            } else {
                selectedMask = nil
                selectedMaskComponentID = nil
                showMaskOverlay = false
            }
        } else {
            selectedMaskComponentID = nil
            showMaskOverlay = false
        }
        if let spotID = selectedRetouchSpotID,
           !params.retouchSpots.contains(where: { $0.id == spotID }) {
            selectedRetouchSpotID = nil
        }
    }

    func commit(_ p: EditParams) {
        commit(p, label: "")
    }

    @discardableResult
    func commit(_ p: EditParams, label: String, styleProof: StyleApplicationProof? = nil) -> Bool {
        guard requireWritableCurrent() else { return false }
        guard !syncRunning else { return false }
        if sidecarReadFailed {
            status = "旁档损坏只读，请先备份损坏旁档并恢复可编辑"
            return false
        }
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
        if let cid = current?.id {
            multiViewFrames.removeValue(forKey: cid)
            if multiViewFailedIDs.contains(cid) {
                multiViewFailedIDs.remove(cid)
            }
            if let cur = current, cur.isVirtualCopy {
                refreshCurrentVirtualCopyThumbnailIfNeeded(item: cur)
            }
        }
        if cropSession != nil { render(); return true }
        history.push(committed, metadata: currentMetadataHistoryState(), autoTone: currentAutoToneHistoryState(), label: label)
        if decodeChanged, let u = current?.url {
            sourceCache[u] = nil
            sourceQueue.submit(PhotoLoad(url: u, cached: nil, rawEmbeddedLensCorrection: committed.rawEmbeddedLensCorrection,
                                         rawDecoderMode: committed.rawDecoderMode, libRawHighlightMode: committed.libRawHighlightMode,
                                         useCameraSpace: useCamSpace, sceneLinear: sceneLin, neutralTone: neutTone))
        } else {
            render()
        }
        return saveCurrent(prepared: nil, styleProof: styleProof)
    }

    func undo() {
        guard requireWritableCurrent() else { return }
        guard !syncRunning else { return }
        if cropSession != nil { cancelCrop(); return }
        parameterNudge.flushPendingCommit()
        parameterEdits.invalidate()
        if maskDrawingKind != nil { cancelMaskDrawing(); return }
        let undoneTitle = history.undoActionTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if let p = history.undo() {
            presetPreviewParams = nil
            applyAutoToneHistoryState(history.currentAutoTone)
            if let meta = history.currentMetadata {
                applyMetadataHistoryState(meta)
            }
            params = p
            reconcileSelectionWithCurrentParams()
            updateTutorialMilestones()
            if !reloadSourceIfRawSettingsChanged() { render() }
            if isPortraitPaneVisible { checkPortraitFacePresence() }
            autoSave()
            status = undoneTitle.isEmpty ? "已撤销上一步" : "已撤销：\(undoneTitle)"
        }
    }
    func redo() {
        guard requireWritableCurrent() else { return }
        guard !syncRunning else { return }
        parameterNudge.flushPendingCommit()
        parameterEdits.invalidate()
        let redoneTitle = history.redoActionTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if let p = history.redo() {
            presetPreviewParams = nil
            applyAutoToneHistoryState(history.currentAutoTone)
            if let meta = history.currentMetadata {
                applyMetadataHistoryState(meta)
            }
            params = p
            reconcileSelectionWithCurrentParams()
            updateTutorialMilestones()
            if !reloadSourceIfRawSettingsChanged() { render() }
            if isPortraitPaneVisible { checkPortraitFacePresence() }
            autoSave()
            status = redoneTitle.isEmpty ? "已重做上一步" : "已重做：\(redoneTitle)"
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
                try AppUpdateInstaller.scheduleRelaunchAndTerminate(
                    dismissPresentation: { [weak self] in
                        self?.showUpdateResult = false
                        WorkspaceSheetRouter.dismissAllForTermination()
                    },
                    beforeForceExit: {
                        TourBoxController.shared.disconnectAll()
                    }
                )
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

    private func cacheCopies(_ record: Sidecar, at url: URL) {
        var changed = Set<UUID>()
        for copy in record.virtualCopies {
            let key = VirtualCopyKey(url, copy.id)
            guard virtualCopyParamsCache[key] != copy.params else { continue }
            virtualCopyParamsCache[key] = copy.params
            changed.insert(copy.id)
        }
        guard !changed.isEmpty else { return }
        for index in indices(forSource: url) {
            guard let copy = items[index].virtualCopyID, changed.contains(copy) else { continue }
            let id = items[index].id
            virtualCopyThumbCache[id] = nil
            previewFrameCache[id] = nil
            displayedCopyRequests[id] = nil
            copyThumbnails.cancel(id)
            if isDemanded(id) { scheduleThumbnailDemand() }
        }
    }

    func receiveBatchRecord(_ record: Sidecar, for photo: PhotoItem) {
        handleExternalSidecarDidSave(Notification(name: .phosSidecarDidSave, object: nil,
            userInfo: ["pathKey": Self.canonicalPathKey(photo.url), "copyID": photo.virtualCopyID as Any, "sidecar": record]))
    }

    private func handleExternalSidecarDidSave(_ note: Notification) {
        guard note.object as AnyObject? !== self else { return }
        if let badges = note.userInfo?["editBadges"] as? [SyncTarget.Identity: Bool] {
            applyBatchEditBadges(badges, external: true)
            return
        }
        if let batch = note.userInfo?["metadataBatch"] as? [URL: PhotoMetadataRequest.Patch] {
            var updates: [Int: PhotoItem] = [:]
            let currentURL = current?.url
            for (url, patch) in batch where url != currentURL {
                let indices = indices(forSource: url)
                guard !indices.isEmpty else { continue }
                cacheCopies(patch.saved, at: url)
                for index in indices { updates[index] = items[index].adopting(patch.saved) }
            }
            publishPhotoMetadata(updates)
            if let cur = current, let patch = batch[cur.url] {
                handleExternalSidecarDidSave(Notification(name: .phosSidecarDidSave, object: note.object,
                    userInfo: ["pathKey": Self.canonicalPathKey(cur.url), "copyID": cur.virtualCopyID as Any, "sidecar": patch.saved]))
            }
            return
        }
        guard let pathKey = note.userInfo?["pathKey"] as? String,
              let saved = note.userInfo?["sidecar"] as? Sidecar else { return }
        let savedCopyID = note.userInfo?["copyID"] as? UUID
        let indices = indices(forCanonicalPath: pathKey)
        guard !indices.isEmpty else { return }
        for url in Set(indices.map({ items[$0].url })) { cacheCopies(saved, at: url) }

        let matches = current.map { Self.canonicalPathKey($0.url) == pathKey } ?? false
        if adoptSynchronizedRows(saved, indices: indices, includesCurrent: matches,
                                 editsCurrent: current?.virtualCopyID == savedCopyID), let cur = current {
            let targetParams: EditParams
            let targetSnapshots: [EditSnapshot]
            if let vcID = cur.virtualCopyID {
                guard let vc = saved.virtualCopies.first(where: { $0.id == vcID }) else { return }
                targetParams = vc.params
                targetSnapshots = vc.snapshots
            } else {
                targetParams = saved.params
                targetSnapshots = saved.snapshots
            }
            let paramsChanged = params != targetParams
            params = targetParams
            snapshots = targetSnapshots
            reconcileSelectionWithCurrentParams()
            rememberCurrentEdit()
            if history.stack.count <= 1 {
                history.reset(params, metadata: currentMetadataHistoryState(), autoTone: currentAutoToneHistoryState())
            } else if paramsChanged {
                history.push(params, metadata: currentMetadataHistoryState(), autoTone: currentAutoToneHistoryState())
            }
            multiViewFrames.removeValue(forKey: cur.id)
            if paramsChanged && source != nil {
                if !reloadSourceIfRawSettingsChanged() { render() }
            }
        }
    }

    func suspendActiveCropDraftIfDirty() {
        guard let edit = cropSession, edit.photoID == current?.id, let prevID = edit.photoID,
              !params.cropGeometryEquals(edit.initial) || params != edit.initial else { return }
        suspendedCropDrafts[prevID] = SuspendedCropDraft(
            params: params,
            preset: cropPreset,
            aspectLocked: cropAspectLocked,
            lockedRatio: cropLockedRatio,
            initial: edit.initial,
            photoName: current?.displayName ?? ""
        )
        if suspendedCropDrafts.count > 64 {
            for key in suspendedCropDrafts.keys where key != prevID {
                suspendedCropDrafts.removeValue(forKey: key)
                if suspendedCropDrafts.count <= 64 { break }
            }
        }
    }

    private func cacheCurrentHistory(for photoID: UUID) {
        guard history.stack.count > 1 else { return }
        let cached = CachedPhotoHistory(
            stack: history.stack,
            index: history.index,
            metadataStack: history.metadataStack,
            autoToneStack: history.autoToneStack,
            actionLabels: history.actionLabels
        )
        photoHistoryLRU.removeAll { $0 == photoID }
        photoHistoryLRU.append(photoID)
        photoHistoryCache[photoID] = cached
        if photoHistoryLRU.count > 128, let evicted = photoHistoryLRU.first {
            photoHistoryLRU.removeFirst()
            photoHistoryCache.removeValue(forKey: evicted)
        }
    }

    func recoverReadOnlyPhotoByBackingUpCorruptSidecar() {
        guard requireWritableCurrent(recoveringSidecar: true) else { return }
        guard sidecarReadFailed, let cur = current else { return }
        let fm = FileManager.default
        let df = DateFormatter()
        df.dateFormat = "yyyyMMddHHmmss"
        let stamp = df.string(from: Date())
        let candidates = sidecarCorruptFileURLs.isEmpty
            ? [SidecarStore.existingURL(for: cur.url), XMPSidecar.url(for: cur.url)]
            : sidecarCorruptFileURLs
        var backedUp = 0
        for file in candidates where fm.fileExists(atPath: file.path) {
            let backup = file.deletingLastPathComponent()
                .appendingPathComponent("\(file.lastPathComponent).corrupt-\(stamp).bak")
            do {
                // Two recoveries within the same second must not replace an earlier backup.
                let unique = fm.fileExists(atPath: backup.path)
                    ? backup.deletingPathExtension().appendingPathExtension(UUID().uuidString).appendingPathExtension("bak")
                    : backup
                try fm.moveItem(at: file, to: unique)
                backedUp += 1
            } catch {
                workflowError = "备份损坏旁档失败：\(file.lastPathComponent)\n\(error.localizedDescription)"
                return
            }
        }
        sidecarReadFailed = false
        sidecarReadFailure = nil
        sidecarCorruptFileURLs = []
        let reloadIdx = currentIndex
        currentIndex = -1
        if reloadIdx >= 0 { _ = select(reloadIdx) }
        if sidecarReadFailed {
            let remaining = sidecarCorruptFileURLs.map(\.lastPathComponent).joined(separator: "、")
            status = backedUp > 0
                ? L10n.tr("已备份 \(backedUp) 个损坏旁档，仍有损坏旁档待处理") + (remaining.isEmpty ? "" : "（\(remaining)）")
                : L10n.tr("仍有损坏旁档待处理") + (remaining.isEmpty ? "" : "（\(remaining)）")
        } else {
            status = backedUp > 0 ? "已备份 \(backedUp) 个损坏旁档并恢复可编辑" : "已解除只读锁定"
        }
    }

    func restoreSuspendedCropDraft() {
        guard let cur = current, let draft = suspendedCropDrafts[cur.id], flushDeferredSave() else { return }
        suspendedCropDrafts[cur.id] = nil
        enterEditView(.single)
        if cropSession != nil { cancelCrop() }
        let baseline = params
        let merged = baseline.applyingCropGeometry(from: draft.params)
        cropPreset = draft.preset
        cropAspectLocked = draft.aspectLocked
        cropLockedRatio = draft.lockedRatio
        cropSession = CropEditSession(
            photoID: cur.id,
            initial: baseline,
            viewport: workspaceSession?.viewport,
            pixel100: oneToOne,
            preset: draft.preset,
            aspectLocked: draft.aspectLocked,
            lockedRatio: draft.lockedRatio
        )
        params = merged
        oneToOne = false
        cropMode = true
        previewQueue.invalidate()
        render()
        status = "已恢复上次未完成的裁剪草稿"
    }

    func discardSuspendedCropDraft() {
        guard let cur = current else { return }
        suspendedCropDrafts.removeValue(forKey: cur.id)
    }

    func retrySaveCurrent() -> Bool {
        saveCurrent()
    }

    private func rememberCurrentEdit() {
        deferredSavePhotoID = nil
        let snapshot = sidecarFingerprint()
        savedSidecarFingerprint = snapshot
        lastPersistedSnapshot = snapshot
    }

    // A rating or keyword transaction does not write the slider changes that
    // started while it ran. Advance only the metadata portion of the baseline.
    func syncCurrentSnapshotAfterBatchMetadata() {
        guard let edit = sidecarFingerprint(), let base = lastPersistedSnapshot,
              base.photoID == edit.photoID else { return }
        let snapshot = base.withMetadata(from: edit)
        savedSidecarFingerprint = snapshot
        lastPersistedSnapshot = snapshot
    }

    func discardUnsavedCurrentChangesAndContinue() {
        deferredSavePhotoID = nil
        sidecarPreparation.invalidate()
        guard let cur = current, let snap = lastPersistedSnapshot, snap.photoID == cur.id else {
            saveFailurePending = nil
            savedSidecarFingerprint = sidecarFingerprint()
            return
        }
        if items.indices.contains(currentIndex) && items[currentIndex].id == cur.id {
            var updates: [Int: PhotoItem] = [:]
            for index in indices(forCanonicalPath: Self.canonicalPathKey(cur.url)) {
                var row = items[index]
                row.keywords = snap.keywords
                if index == currentIndex {
                    row.adoptPersistedRating(snap.rating)
                    row.picked = snap.picked
                    row.rejected = snap.rejected
                    row.colorLabel = snap.colorLabel
                    row.hasEdits = snap.params != EditParams()
                }
                updates[index] = row
            }
            publishPhotoMetadata(updates)
        }
        if snapshots != snap.snapshots { snapshots = snap.snapshots }
        currentKeywords = snap.keywords
        if params != snap.params || currentAutoToneHistoryState() != snap.continuity {
            params = snap.params
            applyAutoToneHistoryState(snap.continuity)
            history.push(snap.params, metadata: currentMetadataHistoryState(), autoTone: snap.continuity)
            if !reloadSourceIfRawSettingsChanged() { render() }
        }
        savedSidecarFingerprint = sidecarFingerprint()
        saveFailurePending = nil
        status = "已放弃未保存更改并恢复到磁盘已存状态"
    }

    /// A background batch may finish after another slider, crop or metadata edit
    /// started in the same window. Only clean rows can adopt the disk baseline.
    /// Dirty edits keep their original base for the next three-way merge.
    private func adoptSynchronizedRows(_ saved: Sidecar, indices: [Int], includesCurrent: Bool,
                                       editsCurrent: Bool) -> Bool {
        let currentID = current?.id
        let clean = includesCurrent && currentID != nil && cropSession == nil && !isInteractiveEditing
            && saveFailurePending?.photoID != currentID && sidecarFingerprint() == savedSidecarFingerprint
        var updates: [Int: PhotoItem] = [:]
        for index in indices {
            if items[index].id != currentID || (clean && editsCurrent) {
                updates[index] = items[index].adopting(saved)
            } else if clean {
                var row = items[index]
                row.keywords = saved.keywords
                updates[index] = row
            }
        }
        publishPhotoMetadata(updates)
        guard includesCurrent else { return false }
        currentVirtualCopies = saved.virtualCopies
        guard clean else { return false }
        currentKeywords = saved.keywords
        if !editsCurrent { syncCurrentSnapshotAfterBatchMetadata() }
        return editsCurrent
    }

    func refreshSynchronizedRecord(_ record: Sidecar, updateCurrent: Bool) {
        guard let item = current else { return }
        cacheCopies(record, at: item.url)
        guard adoptSynchronizedRows(record, indices: indices(forSource: item.url),
                                    includesCurrent: true, editsCurrent: updateCurrent) else { return }
        clearAutoTone()
        parameterEdits.resetAfterExternalSync()
        if let id = item.virtualCopyID {
            guard let copy = record.virtualCopies.first(where: { $0.id == id }) else { return }
            params = copy.params; snapshots = copy.snapshots
        } else {
            params = record.params; snapshots = record.snapshots
        }
        history.push(params, metadata: currentMetadataHistoryState(), autoTone: nil)
        selectedMask = nil
        rememberCurrentEdit()
        if !reloadSourceIfRawSettingsChanged() {
            if source == nil {
                ensureCurrentSourceLoaded()
            } else {
                render()
            }
        }
    }

    // A value snapshot shares immutable arrays, so unchanged edits do not need a JSON encode.
    private func sidecarFingerprint() -> PersistedPhotoSnapshot? {
        guard let it = current else { return nil }
        return PersistedPhotoSnapshot(photoID: it.id, params: params, rating: it.persistedRating,
                                      picked: it.picked, rejected: it.rejected, colorLabel: it.colorLabel,
                                      keywords: currentKeywords, snapshots: snapshots, continuity: currentAutoToneHistoryState())
    }

    private func captureEdit(_ item: PhotoItem, _ edit: PersistedPhotoSnapshot) -> PhotoEditCapture {
        let base = lastPersistedSnapshot?.photoID == item.id ? lastPersistedSnapshot : nil
        return PhotoEditCapture(it: item, edit: edit, base: base, currentVirtualCopies: currentVirtualCopies)
    }

    private lazy var sidecarPreparation = LatestWorkQueue<PhotoEditCapture, PhotoEditCapture.Plan?>(
        cancellableOperation: { input, cancelled in
            try? SidecarStore.prepare(for: input.it.url, cancelled: cancelled) { record in
                let (sidecar, result) = try input.changes(record)
                return (sidecar, result)
            }
        },
        completion: { [weak self] input, plan in
            guard let self, self.current?.url == input.it.url, self.current?.id == input.it.id,
                  self.deferredSavePhotoID == input.it.id, let edit = self.sidecarFingerprint() else { return }
            if edit != input.edit {
                // A rating/keyword batch may finish while the tone edit is encoding.
                // Re-encode only if persisted metadata is the entire difference.
                // A new gesture, draft or selection must never be committed here.
                guard let base = self.lastPersistedSnapshot, base.photoID == edit.photoID,
                      input.edit.withMetadata(from: base) == edit else { return }
                self.saveAfterInteraction()
                return
            }
            let valid = self.lastPersistedSnapshot == input.base && self.currentVirtualCopies == input.currentVirtualCopies
            _ = self.saveCurrent(prepared: valid ? plan : nil)
        }
    )

    var preparingSidecar: Bool { sidecarPreparation.isRunning || sidecarPreparation.hasPendingWork }

    /// Only defer the expensive, reversible part of a large slider edit. A switch,
    /// explicit save, undo, export or window close still commits synchronously.
    func saveAfterInteraction() {
        let large = snapshots.count + params.masks.count + currentVirtualCopies.count + params.retouchSpots.count >= 8
            || params.retouchSpots.contains { $0.points.count > 128 }
            || params.masks.contains { mask in mask.strokes.contains { $0.pts.count > 128 } }
        guard large, cropSession == nil, !sidecarReadFailed, let item = current,
              let edit = sidecarFingerprint(), edit != savedSidecarFingerprint else {
            _ = saveCurrent()
            return
        }
        deferredSavePhotoID = item.id
        sidecarPreparation.submit(captureEdit(item, edit))
    }

    // A close or a new crop can precede the main-actor completion of the
    // background encode. Commit the newest edit, never a pending crop draft.
    private func flushDeferredSave() -> Bool {
        guard let photoID = deferredSavePhotoID, current?.id == photoID else { return true }
        guard cropSession == nil, !sidecarReadFailed else { return false }
        return saveCurrent()
    }

    static func flushDeferredSavesForTermination() -> Bool {
        var success = true
        // Use the existing weak list of live windows. A failed window must not
        // prevent the remaining windows from saving their independent edits.
        for state in PhotoDropRegistry.liveStates() {
            if !state.flushDeferredSave() { success = false }
        }
        return success
    }

    @discardableResult
    func saveCurrent() -> Bool { saveCurrent(prepared: nil) }

    private func saveCurrent(prepared: PhotoEditCapture.Plan?, proof: ProofingVerifiedItem? = nil,
                             styleProof: StyleApplicationProof? = nil) -> Bool {
        sidecarPreparation.invalidate()
        guard cropSession == nil else { return true }
        guard !sidecarReadFailed, let it = current else { return true }
        guard loadedPhotoID == nil || loadedPhotoID == it.id else {
            workflowError = "照片选择已改变，已阻止写入其他照片的编辑记录。"
            return false
        }
        if PhotoDropRegistry.isMoving(it.url) {
            workflowError = "「\(it.url.lastPathComponent)」正在被移动到其他位置，暂不能写入；请等待移动结束。"
            return false
        }
        guard let fingerprint = sidecarFingerprint() else { return false }
        if fingerprint == savedSidecarFingerprint {
            deferredSavePhotoID = nil
            if autoSyncXMP, pendingXMPWrites.contains(it.url), let record = SidecarStore.load(for: it.url) {
                syncXMPIfEnabled(record, for: it.url)
            }
            return true
        }
        guard requireWritableCurrent() else { return false }
        do {
            let version = loadedPhotoID == it.id ? loadedSourceVersion : nil
            var markStamp: PhotoSourceStamp?
            func validateSource() throws {
                markStamp = trackedMarkStamp(it.url)
                try proof?.validateCommit(for: it)
                // Repeat the check inside SidecarStore's writer lock, after
                // encoding and immediately before the atomic replacement.
                if let styleProof, !styleProof.valid(for: it, original: styleProof.base, loaded: version) {
                    throw StyleProfileStore.Failure.selection
                }
                if let version, PhotoSourceStamp.capture(it.url) != version {
                    throw CocoaError(.fileReadUnknown, userInfo: [
                        NSLocalizedDescriptionKey: L10n.tr("照片已变化，请刷新后重试。")
                    ])
                }
            }
            let saved: PhotoEditCapture.Saved
            if let prepared, try SidecarStore.commit(prepared, validate: validateSource) {
                saved = prepared.value
                workMetrics.increment("sidecarPreparedCommit")
            } else {
                // A replacement, failed preparation or forced flush must use the
                // newest local edit and re-read disk, never a stale encoded plan.
                let input = captureEdit(it, fingerprint)
                saved = try SidecarStore.transaction(for: it.url, validate: validateSource) { record in
                    let (sidecar, result) = try input.changes(record)
                    return (sidecar, result)
                }
            }
            let (existing, merged) = saved
            let sc = merged.sidecar
            let pathKey = Self.canonicalPathKey(it.url)
            if items.indices.contains(currentIndex) && items[currentIndex].id == it.id {
                let adoptedDiskParams = params != merged.mergedParams
                if adoptedDiskParams {
                    params = merged.mergedParams
                    applyAutoToneHistoryState(sc.resume(for: it.virtualCopyID)?.restored(
                        for: loadedSourceVersion, copy: it.virtualCopyID, params: params))
                }
                if snapshots != merged.mergedSnapshots { snapshots = merged.mergedSnapshots }
                var updates = [currentIndex: it.adopting(sc)]
                if currentKeywords != merged.mergedKeywords || it.keywords != merged.mergedKeywords {
                    currentKeywords = merged.mergedKeywords
                    for idx in indices(forCanonicalPath: pathKey) where idx != currentIndex {
                        var sibling = items[idx]
                        sibling.keywords = merged.mergedKeywords
                        updates[idx] = sibling
                    }
                }
                publishPhotoMetadata(updates)
                if adoptedDiskParams {
                    reconcileSelectionWithCurrentParams()
                    history.push(merged.mergedParams, metadata: currentMetadataHistoryState(), autoTone: currentAutoToneHistoryState(), label: "合并外部更新")
                    if source != nil, !reloadSourceIfRawSettingsChanged() { render() }
                }
            }
            continueMarkOwnership(it.url, from: markStamp)
            if currentVirtualCopies != sc.virtualCopies { currentVirtualCopies = sc.virtualCopies }
            cacheCopies(sc, at: it.url)
            if !it.isVirtualCopy || existing?.keywords != sc.keywords || pendingXMPWrites.contains(it.url) {
                syncXMPIfEnabled(sc, for: it.url)
            }
            workMetrics.increment("sidecarWrite")
            rememberCurrentEdit()
            saveFailurePending = nil
            if !merged.conflicts.isEmpty {
                let conflictList = merged.conflicts.joined(separator: "、")
                workflowError = L10n.tr("检测到其他窗口或外部同时修改了「\(it.url.lastPathComponent)」：\(conflictList)。独立改动已自动合并，冲突参数已为您备份。")
            }
            NotificationCenter.default.post(
                name: .phosSidecarDidSave,
                object: self,
                userInfo: [
                    "pathKey": pathKey,
                    "copyID": it.virtualCopyID as Any,
                    "sidecar": sc
                ]
            )
            if it.isVirtualCopy {
                refreshCurrentVirtualCopyThumbnailIfNeeded(item: it)
            }
            return true
        } catch {
            let msg: String
            if (error as NSError).code == NSFileWriteVolumeReadOnlyError || CameraCardDetector.isReadOnlyVolume(for: it.url) {
                msg = "存储卡为只读状态，无法直接在卡内写入编辑记录。请先使用「从存储卡导入」复制到本机后再修改评级或调色。"
            } else {
                msg = "编辑记录保存失败：\(it.url.lastPathComponent)\n\(error.localizedDescription)"
            }
            workflowError = msg
            if let snap = lastPersistedSnapshot, snap.photoID == it.id,
               items.indices.contains(currentIndex), items[currentIndex].id == it.id {
                var updates: [Int: PhotoItem] = [:]
                for index in indices(forCanonicalPath: Self.canonicalPathKey(it.url)) {
                    var row = items[index]
                    row.keywords = snap.keywords
                    if index == currentIndex {
                        row.adoptPersistedRating(snap.rating)
                        row.picked = snap.picked
                        row.rejected = snap.rejected
                        row.colorLabel = snap.colorLabel
                    }
                    updates[index] = row
                }
                publishPhotoMetadata(updates)
                currentKeywords = snap.keywords
            }
            if params == lastPersistedSnapshot?.params && snapshots == lastPersistedSnapshot?.snapshots {
                saveFailurePending = nil
            } else {
                saveFailurePending = (it.id, msg)
            }
            return false
        }
    }

    func stepRating(delta: Int) {
        guard requireWritableCurrent() else { return }
        guard let cur = current, !sidecarReadFailed, !syncRunning else { return }
        let next = min(max(cur.rating + delta, 0), 5)
        setRating(next, for: cur.id)
        parameterNudge.showBriefMessage(title: L10n.tr("星级评定"), detail: "\(next) ★")
    }

    func resetAllParameters() {
        guard requireWritableCurrent() else { return }
        guard source != nil, !syncRunning else { return }
        parameterNudge.cancelPendingWithoutCommit()
        selectedMask = nil
        currentEstimateReceipt = nil
        clearAutoTone()
        clearCropSuggestions()
        commit(EditParams())
        parameterNudge.showBriefMessage(title: L10n.tr("参数复位"), detail: L10n.tr("已恢复全部默认参数"))
    }

    func resetCropOnly() {
        guard requireWritableCurrent() else { return }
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

    private func refreshCurrentVirtualCopyThumbnailIfNeeded(item: PhotoItem) {
        guard item.isVirtualCopy else { return }
        if virtualCopyThumbCache[item.id]?.request.params != params {
            virtualCopyThumbCache[item.id] = nil
            copyThumbnails.cancel(item.id)
        }
        if isDemanded(item.id) { scheduleThumbnailDemand() }
    }

    private func captureVisibleNeighborsBeforeCurrentLeaves() {
        let indices = visiblePhotoIndices
        guard let pos = visibleOffset else {
            preferredNextVisiblePhotoID = nil
            preferredPrevVisiblePhotoID = nil
            return
        }
        preferredNextVisiblePhotoID = (pos + 1 < indices.count) ? items[indices[pos + 1]].id : nil
        preferredPrevVisiblePhotoID = (pos > 0) ? items[indices[pos - 1]].id : nil
    }

    @discardableResult
    func setRating(_ r: Int, for itemID: UUID) -> Bool {
        mutateItemMetadata(itemID: itemID, label: L10n.tr("评分")) { it in
            // 用户主动改星：结束展示补星，写入的值就是持久值。
            it.rating = min(max(r, 0), 5)
            it.ratingIsDisplayFill = false
        }
    }
    @discardableResult
    func togglePick(for itemID: UUID) -> Bool {
        mutateItemMetadata(itemID: itemID, label: L10n.tr("精选")) { it in
            it.picked.toggle()
            if it.picked { it.rejected = false }
        }
    }
    @discardableResult
    func setColorLabel(_ label: ColorLabel, for itemID: UUID) -> Bool {
        mutateItemMetadata(itemID: itemID, label: L10n.tr("色标")) { it in
            it.colorLabel = it.colorLabel == label ? .none : label
        }
    }
    @discardableResult
    func setColorLabelExact(_ label: ColorLabel, for itemID: UUID, proof: ProofingVerifiedItem? = nil) -> Bool {
        mutateItemMetadata(itemID: itemID, label: L10n.tr("色标"), proof: proof) { it in
            it.colorLabel = label
        }
    }
    @discardableResult
    func toggleReject(for itemID: UUID) -> Bool {
        mutateItemMetadata(itemID: itemID, label: L10n.tr("淘汰")) { it in
            it.rejected.toggle()
            if it.rejected { it.picked = false }
        }
    }

    @discardableResult
    private func mutateItemMetadata(itemID: UUID, label: String = "", proof: ProofingVerifiedItem? = nil,
                                    _ body: (inout PhotoItem) -> Void) -> Bool {
        guard !syncRunning, let idx = libraryLookup.byID[itemID] else { return false }
        // A no-op edit can skip the sidecar write entirely. It still must
        // reject a stale receipt before publishing metadata or an undo step.
        if let proof, !proof.stillMatches(items[idx]) { return false }
        if PhotoDropRegistry.isMoving(items[idx].url) {
            workflowError = "「\(items[idx].url.lastPathComponent)」正在被移动到其他位置，暂不能修改标记；请等待移动结束。"
            return false
        }
        // I01：相机卡/只读卷是只读浏览区，打星、旗标、色标、淘汰不得直接写卡；先明确引导导入本机。
        if isURLOnCameraCardOrReadOnly(items[idx].url) {
            let what = label.isEmpty ? "标记" : label
            workflowError = "存储卡/只读目录为只读浏览：未写入\(what)。请先「导入到本地」复制到本机文件夹后再编辑。"
            status = "未写入\(what)：原卡只读，请先导入到本机"
            return false
        }
        if idx == currentIndex {
            guard !sidecarReadFailed else { return false }
            captureVisibleNeighborsBeforeCurrentLeaves()
            let beforeMeta = currentMetadataHistoryState()
            var changed = items[idx]
            body(&changed)
            publishPhotoMetadata([idx: changed])
            if let beforeMeta {
                history.seedCurrentMetadataIfNeeded(beforeMeta)
            }
            let ok = saveCurrent(prepared: nil, proof: proof)
            if ok, let afterMeta = currentMetadataHistoryState() {
                history.push(params, metadata: afterMeta, autoTone: currentAutoToneHistoryState(), label: label)
            }
            if !ok || visiblePhotoIDSet.contains(itemID) {
                preferredNextVisiblePhotoID = nil
                preferredPrevVisiblePhotoID = nil
            }
            return ok
        }
        let original = items[idx]
        do {
            var markStamp: PhotoSourceStamp?
            let (base, updated) = try SidecarStore.editingTransaction(
                for: original.url, cameraModel: original.cameraModel,
                validate: {
                    markStamp = self.trackedMarkStamp(original.url)
                    try proof?.validateCommit(for: original)
                }
            ) { existing in
                var base = existing
                let persisted = FileManager.default.fileExists(atPath: SidecarStore.existingURL(for: original.url).path)
                    || FileManager.default.fileExists(atPath: XMPSidecar.url(for: original.url).path)
                var updated = persisted ? original.adopting(existing) : original
                body(&updated)
                if let vcID = updated.virtualCopyID {
                    guard let vIdx = base.virtualCopies.firstIndex(where: { $0.id == vcID }) else {
                        throw CocoaError(.fileReadNoSuchFile)
                    }
                    base.virtualCopies[vIdx].rating = updated.persistedRating
                    base.virtualCopies[vIdx].picked = updated.picked
                    base.virtualCopies[vIdx].colorLabel = updated.colorLabel
                    base.virtualCopies[vIdx].rejected = updated.rejected
                } else {
                    base.rating = updated.persistedRating
                    base.picked = updated.picked
                    base.colorLabel = updated.colorLabel
                    base.rejected = updated.rejected
                    if !persisted { base.keywords = original.keywords }
                }
                return (base, (base, updated))
            }
            publishPhotoMetadata([idx: updated])
            continueMarkOwnership(updated.url, from: markStamp)
            if current?.url == updated.url { currentVirtualCopies = base.virtualCopies }
            if !updated.isVirtualCopy { syncXMPIfEnabled(base, for: updated.url) }
            workMetrics.increment("sidecarWrite")
            NotificationCenter.default.post(
                name: .phosSidecarDidSave,
                object: self,
                userInfo: [
                    "pathKey": Self.canonicalPathKey(updated.url),
                    "copyID": updated.virtualCopyID as Any,
                    "sidecar": base
                ]
            )
            return true
        } catch {
            if (error as NSError).code == NSFileWriteVolumeReadOnlyError || CameraCardDetector.isReadOnlyVolume(for: original.url) {
                workflowError = "存储卡为只读状态，无法直接在卡内修改元数据。请先使用「从存储卡导入」复制到本机文件夹。"
            } else {
                workflowError = "元数据保存失败：\(original.url.lastPathComponent)\n\(error.localizedDescription)"
            }
            return false
        }
    }

    // MARK: - 裁剪与水平校正辅助
    func preStraightenImageSize() -> CGSize {
        if let src = source {
            let sz = Engine.preStraightenSize(src, params, allowBlockingPerspectiveSolve: false)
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

    @discardableResult
    func editSelection(in session: WorkspaceSessionState) -> Bool {
        guard !cropMode, !syncRunning else { return false }
        if !items.isEmpty {
            guard let target = activeTargetPhotos.first ?? visiblePhotos.first,
                  let index = items.firstIndex(where: { $0.id == target.id }) else {
                status = L10n.tr("当前筛选无匹配照片")
                return false
            }
            if index != currentIndex, !select(index) { return false }
            ensureCurrentSourceLoaded()
        }
        workspaceSession = session
        session.quickReviewActive = false
        session.mode = .edit
        canvasDisplayMode = .single
        return true
    }

    func enterEditView(_ view: CanvasDisplayMode = .single) {
        guard !cropMode || view == .single else { return }
        workspaceSession?.quickReviewActive = false
        workspaceSession?.mode = .edit
        canvasDisplayMode = view
    }

    private func expectedEditedFrameFingerprint(for targetParams: EditParams) -> String {
        let screenHeadroom = Double(NSScreen.main?.maximumExtendedDynamicRangeColorComponentValue ?? 1.0)
        let peakNits = edrEnabled ? min(max(screenHeadroom * 100.0, 100.0), 1600.0) : 100.0
        let edrTag = targetParams.colorScience == .sceneOpenDRT ? "|drt:\(Int(peakNits.rounded()))" : ""
        return PreviewFrame.fingerprint(targetParams) + edrTag
    }

    func toggleCropMode() {
        guard requireWritableCurrent() else { return }
        guard source != nil, !syncRunning else { return }
        enterEditView()
        let hadPresetPreview = (presetPreviewParams != nil)
        presetPreviewParams = nil
        if cropSession != nil { finishCrop(); return }
        parameterNudge.flushPendingCommit()
        parameterEdits.finishCurrent()
        NSApp?.keyWindow?.makeFirstResponder(nil)
        guard flushDeferredSave() else { return }
        if cropPreset == .original || cropLockedRatio == nil {
            syncDefaultOriginalCropLock()
        }
        let wasCleanEdited = (
            !hadPresetPreview
            && !previewing
            && params == params.cropNeutral
            && !showBefore
            && !splitComparison
            && !lensCompare
            && !showDepthOverlay
            && !softProof.enabled
            && !showMaskOverlay
            && !showPortraitMaskOverlay
            && !oneToOne
        )
        let expectedFP = expectedEditedFrameFingerprint(for: params)
        let priorFrame = previewFrame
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
        if wasCleanEdited,
           let existing = priorFrame,
           existing.key.photoID == current?.id,
           existing.key.purpose == .edited,
           existing.key.paramsFingerprint == expectedFP,
           existing.mask == nil,
           !existing.isInteractiveDraft,
           (!fullResPreview || existing.fullResolution) {
            previewQueue.invalidate()
            previewRevision &+= 1
            expectedPreviewRevision = previewRevision
            let promoted = PreviewFrame(
                key: PreviewFrameKey(
                    photoID: existing.key.photoID,
                    revision: previewRevision,
                    purpose: .cropReference,
                    paramsFingerprint: existing.key.paramsFingerprint
                ),
                image: existing.image,
                mask: nil,
                maskID: nil,
                histogram: existing.histogram,
                renderExtent: existing.renderExtent,
                editedExtent: existing.editedExtent,
                proxyScale: existing.proxyScale,
                fullResolution: existing.fullResolution,
                metalImage: existing.metalImage,
                isInteractiveDraft: false
            )
            previewFrame = promoted
            geometryBeforeFrame = nil
            previewing = false
            return
        }
        previewQueue.invalidate(); render()
    }
    private func restoreCachedEditedFrameIfMatching() -> Bool {
        guard let photoID = current?.id,
              !showBefore, !splitComparison, !lensCompare, !showDepthOverlay,
              !softProof.enabled, !showMaskOverlay, !showPortraitMaskOverlay,
              let cached = previewFrameCache[photoID],
              cached.requestedFullResolution == (fullResPreview || oneToOne) else {
            return false
        }
        let expectedFP = expectedEditedFrameFingerprint(for: params)
        guard cached.frame.key.paramsFingerprint == expectedFP else { return false }
        previewQueue.invalidate()
        previewRevision &+= 1
        expectedPreviewRevision = previewRevision
        let restored = PreviewFrame(
            key: PreviewFrameKey(
                photoID: photoID,
                revision: previewRevision,
                purpose: .edited,
                paramsFingerprint: cached.frame.key.paramsFingerprint
            ),
            image: cached.frame.image,
            mask: cached.frame.mask,
            maskID: cached.frame.maskID,
            histogram: cached.frame.histogram,
            renderExtent: cached.frame.renderExtent,
            editedExtent: cached.frame.editedExtent,
            proxyScale: cached.frame.proxyScale,
            fullResolution: cached.frame.fullResolution,
            metalImage: cached.frame.metalImage,
            isInteractiveDraft: false
        )
        previewFrame = restored
        geometryBeforeFrame = nil
        previewing = false
        return true
    }
    func finishCrop() {
        guard let edit = cropSession, edit.photoID == current?.id else { return }
        parameterEdits.finishCurrent()
        straightenLineToolActive = false
        straightenGridActive = false
        cropSession = nil; cropMode = false
        let unchanged = (params == edit.initial)
        if !unchanged {
            history.push(params)
            saveCurrent()
            if let cid = current?.id {
                multiViewFrames.removeValue(forKey: cid)
                multiViewFailedIDs.remove(cid)
            }
            clearCropSuggestions()
            if isPortraitPaneVisible {
                checkPortraitFacePresence()
            }
        }
        workspaceSession?.updateAutoDock(aspect: effectiveCurrentPhotoAspect(), immediate: true, cropActive: false)
        if unchanged, restoreCachedEditedFrameIfMatching() { return }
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
        if restoreCachedEditedFrameIfMatching() { return }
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

    /// 变换归一化（Y 轴向上）的消除/修复点与源采样点坐标。
    static func transformRetouchSpots(
        _ spots: [RetouchSpot],
        pointTransform: (Double, Double) -> (Double, Double)
    ) -> [RetouchSpot] {
        guard !spots.isEmpty else { return spots }
        return spots.map { original in
            var s = original
            s.points = original.points.map { pair in
                guard pair.count >= 2, pair[0].isFinite, pair[1].isFinite else { return pair }
                let (nx, ny) = pointTransform(pair[0], pair[1])
                var updated = pair
                updated[0] = min(max(nx, 0), 1)
                updated[1] = min(max(ny, 0), 1)
                return updated
            }
            if let sx = original.sourceX, let sy = original.sourceY, sx.isFinite, sy.isFinite {
                let (nsx, nsy) = pointTransform(sx, sy)
                s.sourceX = min(max(nsx, 0), 1)
                s.sourceY = min(max(nsy, 0), 1)
            }
            return s
        }
    }

    func rotateBy90(clockwise: Bool) {
        // Engine.oriented 采用 Y 轴向上 Core Image 约定：rotation == 90 为逆时针 90°、270 为顺时针 90°；
        // 且 flipped 与 rotation 组合为 F ∘ R(θ)，满足 R(Δ) ∘ F = F ∘ R(-Δ)。
        let delta = clockwise ? (params.flipped ? 90 : 270) : (params.flipped ? 270 : 90)
        let nextRot = (params.rotation + delta) % 360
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
        params.retouchSpots = Self.transformRetouchSpots(params.retouchSpots) { u, v in
            clockwise ? (v, 1.0 - u) : (1.0 - v, u)
        }
        if let r = cropLockedRatio, r > 0.01 {
            cropLockedRatio = 1.0 / r
        }
        if cropPreset == .custom {
            swap(&cropCustomWidth, &cropCustomHeight)
            UserDefaults.standard.set(cropCustomWidth, forKey: "phos.crop.customW")
            UserDefaults.standard.set(cropCustomHeight, forKey: "phos.crop.customH")
        }
        clearCropSuggestions()
        render()
        endEdit()
        if isPortraitPaneVisible || portraitFaceStatus != .unknown {
            checkPortraitFacePresence()
        }
    }

    func flipHorizontal() {
        params.flipped.toggle()
        let hasCrop = params.cropX > 0.001 || params.cropW < 0.999
        if hasCrop {
            params.cropX = min(max(1 - params.cropX - params.cropW, 0), 1 - params.cropW)
        }
        params.retouchSpots = Self.transformRetouchSpots(params.retouchSpots) { u, v in
            (1.0 - u, v)
        }
        clearCropSuggestions()
        render()
        endEdit()
        if isPortraitPaneVisible || portraitFaceStatus != .unknown {
            checkPortraitFacePresence()
        }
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
        if isPortraitPaneVisible || portraitFaceStatus != .unknown {
            checkPortraitFacePresence()
        }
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
        externalEditRescan?.cancel()
        externalEditWatches.removeAll()
        presetPreviewParams = nil
        cancelInteractiveEdit()
        prefetchTask?.cancel()
        fastCullPrefetchTask?.cancel(); fastCullPrefetchTask = nil
        multiViewGeneration &+= 1
        multiViewWorker?.cancel()
        multiViewWorker = nil
        multiViewPendingQueue.removeAll()
        multiViewLoadingIDs.removeAll()
        invalidateFolderScan(); sourceQueue.invalidate(); previewQueue.invalidate(); beforeQueue.invalidate()
        Engine.clearRenderCaches(keepProxySources: false)
        previewFrameCache.removeAll()
        pendingThumbFlushTask?.cancel()
        pendingThumbFlushTask = nil
        pendingThumbUpdates.removeAll()
        scopedThumbnailDemand.removeAll()
        applyEffectiveThumbnailDemand()
        cancelAllVirtualCopyThumbnailTasks()
        virtualCopyThumbCache.removeAll()
        virtualCopyParamsCache.removeAll()
        thumbnails.reset(); folderLoading = false; previewing = false; temporaryPan = false
    }
    func resumePreviewWork() {
        guard previewWorkSuspended else { return }
        previewWorkSuspended = false
        if source != nil { render() }
        else if current != nil { _ = select(currentIndex) }
        else if let folder { openFolder(folder) }
        resumeExternalEdits()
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
    func previewPresetLive(_ preset: Preset?, amount: Double = 1.0,
                           preserveWBAndExposure: Bool = false,
                           styleOverlay: Bool = false) {
        guard source != nil, cropSession == nil else {
            if presetPreviewParams != nil { presetPreviewParams = nil }
            return
        }
        if let preset {
            showBefore = false
            splitComparison = false
            lensCompare = false
            let next = resolvedPresetParams(preset, amount: amount,
                                            preserveWBAndExposure: preserveWBAndExposure,
                                            styleOverlay: styleOverlay)
            if presetPreviewParams != next {
                presetPreviewParams = next
                render()
            }
        } else if presetPreviewParams != nil {
            presetPreviewParams = nil
            render()
        }
    }

    func previewParamsLive(_ proposed: EditParams?) {
        guard source != nil, cropSession == nil else {
            if presetPreviewParams != nil { presetPreviewParams = nil }
            return
        }
        if let proposed {
            showBefore = false
            splitComparison = false
            lensCompare = false
            if presetPreviewParams != proposed {
                presetPreviewParams = proposed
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
                      mask: (showPortraitMaskOverlay && !cropMode) ? PortraitMaskID.preview : (showMaskOverlay && !cropMode ? selectedMask : nil))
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
        let resolvedAuto = Engine.cachedResolvedPerspective(source, parameters)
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
        let inBrowseMode = workspaceSession?.mode == .browse
        let hasColdHeavy = !interactive && !wantFullRes && !cropMode
            && Engine.hasHeavyColdNeuralOps(
                source: source,
                longEdge: longEdge,
                fullResolution: false,
                params: parameters,
                resolvedAuto: resolvedAuto
            )
        let shouldDeferHeavy = cropMode
            || (interactive && !wantFullRes && hasHeavyNeuralState)
            || (inBrowseMode && hasColdHeavy)
            || (allowProgressiveFastPass
                && previewFrame?.key.photoID != photoID
                && hasColdHeavy)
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
                        mask: (self.showPortraitMaskOverlay && !self.cropMode) ? PortraitMaskID.preview : (self.showMaskOverlay && !self.cropMode ? self.selectedMask : nil),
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
        let (base, scale) = Engine.materializedSource(src, longEdge: request.longEdge, fullResolution: request.fullResolution,
                                                       shouldCancel: shouldCancel)
        if shouldCancel?() == true { return nil }
        var disparity: CIImage?
        if !request.cropMode, (p.bokehAmount > 0 || request.showDepthOverlay),
           !p.masks.contains(where: { $0.kind == .depth && $0.enabled }), let url = request.url {
            disparity = Engine.disparityBokehMask(for: url, target: base.extent)
        }
        let resolved = Engine.resolvedPerspective(src, p)
        if shouldCancel?() == true { return nil }
        let needsMaskIdentity = !p.masks.isEmpty || p.portrait.hasRenderEffect || request.overlayMask == PortraitMaskID.preview
        let photoCacheID = needsMaskIdentity
            ? RenderGeometry(p, resolvedAuto: resolved).maskID(photoID: request.photoID, source: src)
            : nil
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
        showPortraitMaskOverlay = false
        pendingBrushCreation = false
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
        statusBeforeMaskDrawing = status
        status = "在画布上拖动绘制\(kind.label)，松手确认；Esc 取消"
    }

    /// E07：取消/切换工具后，底部文案必须和当时真正生效的工具一致；别的错误/提示不被覆盖。
    func cancelMaskDrawing() {
        let wasDrawing = maskDrawingKind != nil
        let hadDraft = maskDraft != nil
        let prompt = wasDrawing ? "在画布上拖动绘制\(maskDrawingKind?.label ?? "")" : ""
        pendingBrushCreation = false
        maskDrawingKind = nil
        maskDrawingTarget = nil
        maskDraft = nil
        if hadDraft { previewQueue.invalidate(); render() }
        defer { statusBeforeMaskDrawing = nil }
        guard wasDrawing, status.hasPrefix(prompt) else { return }
        let anotherToolActive = retouchActive || guidedUprightActive || straightenLineToolActive
            || whiteBalancePicker || pointColorPicker || bokehFocusPicker
            || showBefore || splitComparison || cropSession != nil || cropMode || lensCompare
        if anotherToolActive {
            status = "已取消蒙版绘制"
        } else if let previous = statusBeforeMaskDrawing, !previous.isEmpty, previous != status, !previous.hasPrefix("在画布上拖动绘制") {
            status = previous
        } else {
            status = "已取消蒙版绘制"
        }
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

    /// E06：同一照片内自动生成的副本名保持唯一；已有「 副本」/「 副本 N」时继续编号，手动改过的名字原样保留为根名。
    static func uniqueMaskCopyName(base: String, existing: [String]) -> String {
        let taken = Set(existing)
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        var root = trimmed
        if let marker = trimmed.range(of: " 副本", options: .backwards) {
            let suffix = trimmed[marker.upperBound...]
            if suffix.isEmpty || (suffix.hasPrefix(" ") && suffix.dropFirst().allSatisfy(\.isNumber)) {
                root = String(trimmed[..<marker.lowerBound])
            }
        }
        if root.isEmpty { root = trimmed }
        let first = root + " 副本"
        if !taken.contains(first) { return first }
        var n = 2
        while taken.contains("\(root) 副本 \(n)") { n += 1 }
        return "\(root) 副本 \(n)"
    }

    func duplicateMask(_ id: UUID) {
        guard let original = params.masks.first(where: { $0.id == id }) else { return }
        var copy = original
        copy.id = UUID()
        copy.name = Self.uniqueMaskCopyName(base: original.name, existing: params.masks.map(\.name))
        var next = params
        next.masks.append(copy)
        commit(next)
        selectedMask = copy.id
        maskTool = .position
    }

    func createMask(_ kind: MaskKind) {
        guard !editingLocked, !syncRunning else { return }
        guard cropSession == nil else {
            status = "请先完成或取消当前裁剪后再新建蒙版"
            return
        }
        parameterEdits.finishCurrent()
        NSApp?.keyWindow?.makeFirstResponder(nil)
        resetCanvasTools()
        inspectorUI.category = .masks; workspaceSession?.inspectorVisible = true
        if kind == .linear || kind == .radial { startMaskDrawing(kind) }
        else { addMask(kind); showMaskOverlay = true }
    }
    func enterBrushTool() {
        guard source != nil, !syncRunning, !editingLocked, cropSession == nil else { return }
        parameterEdits.finishCurrent()
        NSApp?.keyWindow?.makeFirstResponder(nil)
        resetCanvasTools()
        inspectorUI.category = .masks; workspaceSession?.inspectorVisible = true
        if let selID = selectedMask, params.masks.contains(where: { $0.id == selID }) {
            pendingBrushCreation = false
            maskTool = .paint
            showMaskOverlay = true
            status = "在照片上拖动添加选区；一次拖动一笔，Esc 取消当前笔画"
        } else {
            selectedMask = nil
            selectedMaskComponentID = nil
            pendingBrushCreation = true
            maskTool = .paint
            showMaskOverlay = true
            status = "画笔已就绪，在照片上落下第一笔时自动新建画笔蒙版"
        }
    }
    @discardableResult
    func materializePendingBrushMask() -> Mask? {
        guard pendingBrushCreation else {
            return selectedMask.flatMap { id in params.masks.first(where: { $0.id == id }) }
        }
        pendingBrushCreation = false
        // N07：第一笔的「待画笔 → 真实蒙版」不单独把空层压入历史；本次拖动的 endEdit
        // 会提交带笔画的参数，因此撤销一次就回到「无蒙版 + 待画笔」，不会停在空层。
        var m = Mask()
        m.kind = .brush
        m.name = MaskKind.brush.label
        var p = params
        p.masks.append(m)
        selectedMask = m.id
        maskTool = .paint
        showMaskOverlay = true
        params = p
        updateTutorialMilestones()
        render()
        return selectedMask.flatMap { id in params.masks.first(where: { $0.id == id }) }
    }
    func activateBrush() {
        guard cropSession == nil else { return }
        parameterEdits.finishCurrent()
        NSApp?.keyWindow?.makeFirstResponder(nil)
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

    private static func presetWriteIssue(_ error: Error, title: String) -> String {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain {
            switch ns.code {
            case NSFileWriteOutOfSpaceError:
                return L10n.tr("预设未保存。磁盘空间不足，请腾出空间后重试。")
            case NSFileWriteNoPermissionError, NSFileWriteVolumeReadOnlyError:
                return L10n.tr("预设未保存。预设目录不可写，请检查权限后重试。")
            default: break
            }
        }
        return L10n.tr(title) + " · " + error.localizedDescription
    }

    @discardableResult
    func savePresets(_ ps: [Preset], replacing expected: [Preset]? = nil, onFailure: ((String) -> Void)? = nil) -> Bool {
        func failed(_ message: String) -> Bool {
            if let onFailure { onFailure(message) } else { workflowError = message }
            return false
        }
        let fm = FileManager.default
        let dir = presetsURL.deletingLastPathComponent()
        let catalog = WorkspacePresetCatalog.load(presetsURL, fallback: [])
        if let error = catalog.error {
            return failed(error + "\n" + L10n.tr("请先在访达中备份并修复或移走损坏的预设文件，再重新载入。"))
        }
        do {
            if let expected {
                let persisted = fm.fileExists(atPath: presetsURL.path) ? catalog.presets : loadPresets()
                guard persisted == expected else {
                    return failed(L10n.tr("其他窗口已更改预设，请重新载入后再试。"))
                }
            }
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try enc.encode(ps)
            try data.write(to: presetsURL, options: .atomic)
            return true
        } catch {
            return failed(Self.presetWriteIssue(error, title: "预设保存失败"))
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
        let catalog = ExportPresetCatalog.load(exportPresetsURL)
        exportPresetCatalogError = catalog.error
        cachedExportPresets = catalog.presets
        return catalog.presets
    }

    @discardableResult
    func saveExportPresets(_ presets: [ExportPreset], replacing expected: [ExportPreset]? = nil, onFailure: ((String) -> Void)? = nil) -> Bool {
        func failed(_ message: String) -> Bool {
            if let onFailure { onFailure(message) } else { workflowError = message }
            return false
        }
        let fm = FileManager.default
        let dir = exportPresetsURL.deletingLastPathComponent()
        let check = ExportPresetCatalog.load(exportPresetsURL)
        if expected != nil || fm.fileExists(atPath: exportPresetsURL.path) {
            if let catErr = check.error {
                exportPresetCatalogError = catErr
                return failed("导出预设文件已损坏且已保留原文件，请先点击「备份旧文件并重建」后再新建预设。")
            }
            if let expected, expected != check.presets {
                return failed(L10n.tr("其他窗口已更改导出预设，请重新载入后再试。"))
            }
        }
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            let custom = presets.filter { !$0.builtin }
            let data = try enc.encode(custom)
            try data.write(to: exportPresetsURL, options: .atomic)
            exportPresetCatalogError = nil
            let updated = ExportPreset.builtins + custom
            for window in PhotoDropRegistry.liveStates() where window.exportPresetsURL == exportPresetsURL {
                window.cachedExportPresets = updated
            }
            return true
        } catch {
            return failed(Self.presetWriteIssue(error, title: "导出预设保存失败"))
        }
    }

    @discardableResult
    func backupCorruptExportPresetsAndReset() -> Bool {
        let fm = FileManager.default
        let url = exportPresetsURL
        guard fm.fileExists(atPath: url.path) else {
            exportPresetCatalogError = nil
            cachedExportPresets = ExportPreset.builtins
            return true
        }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let backupURL = url.deletingLastPathComponent()
            .appendingPathComponent("export_presets.corrupt-\(stamp).json")
        do {
            if fm.fileExists(atPath: backupURL.path) { try fm.removeItem(at: backupURL) }
            try fm.moveItem(at: url, to: backupURL)
            exportPresetCatalogError = nil
            cachedExportPresets = ExportPreset.builtins
            status = "已将损坏的导出预设备份至 \(backupURL.lastPathComponent)"
            return true
        } catch {
            workflowError = "无法备份损坏的导出预设文件：\n\(error.localizedDescription)"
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
    nonisolated static func canonicalPathKey(_ url: URL) -> String {
        PhotoFileKey.canonical(url)
    }

    /// 路径身份集合：未解析链接的标准化路径 + 解析后的规范 key。
    /// 文件被移动后 resolvingSymlinksInPath 会因路径不存在而退化为 /var（而非 /private/var），
    /// 比较「成功移动清单」与 items 时必须取两者并集，避免漏删已移动项或误删同名项。
    nonisolated static func droppedPathKeys(_ url: URL) -> Set<String> {
        let std = url.standardizedFileURL
        let insensitive = BatchRenameEngine.isCaseInsensitiveVolume(at: url)
        func fold(_ path: String) -> String { insensitive ? path.lowercased() : path }
        var keys: Set<String> = [fold(std.path), canonicalPathKey(url)]
        // 文件已被移走时 resolvingSymlinksInPath 不再解析 /var → /private/var；
        // 改为解析最近的仍存在的祖先目录、再把余下路径拼回，保证移到前后的身份可对齐。
        var ancestor = std.deletingLastPathComponent()
        var tail: [String] = []
        var hops = 0
        while !FileManager.default.fileExists(atPath: ancestor.path), ancestor.path != "/", hops < 64 {
            tail.insert(ancestor.lastPathComponent, at: 0)
            ancestor = ancestor.deletingLastPathComponent()
            hops += 1
        }
        if ancestor.path != "/" {
            var resolved = ancestor.resolvingSymlinksInPath().standardizedFileURL
            for part in tail { resolved.appendPathComponent(part) }
            resolved.appendPathComponent(std.lastPathComponent)
            keys.insert(fold(resolved.path))
        }
        return keys
    }

    nonisolated static func dropFileIdentity(_ url: URL) -> String? {
        OrganizeDirectoryIdentity.fileID(url)
    }

    func isURLInCurrentFolderScope(_ url: URL) -> Bool {
        guard let f = folder else { return false }
        let fileDir = Self.canonicalPathKey(url.deletingLastPathComponent())
        let folderPath = Self.canonicalPathKey(f)
        if includeSubfolders {
            return fileDir == folderPath || fileDir.hasPrefix(folderPath.hasSuffix("/") ? folderPath : folderPath + "/")
        }
        return fileDir == folderPath
    }

    func openFolderAndSelect(_ targetURL: URL) {
        if cropSession != nil {
            suspendActiveCropDraftIfDirty()
            cancelCrop()
        }
        guard !syncRunning, saveCurrent() else { return }
        let dir = targetURL.deletingLastPathComponent()
        guard resetStateBeforeFolderOpen(url: dir, activeCardDay: nil) else { return }
        status = "正在读取文件夹…"
        startFolderScan(FolderScanRequest(
            url: dir,
            recursive: includeSubfolders,
            cardDateDay: nil,
            preIndexedEntries: nil,
            preIndexedSidecars: nil,
            initialSelectURL: targetURL
        ))
    }

    // MARK: - N06 空画布拖入入口

    /// N06：拖入的路径处理结果（供 UI 提示与探针核对）。
    enum CanvasDropOutcome: Equatable {
        case openedFolder(String)
        case openedImage(String)
        case unsupported(String)
        case unreadable(String)
        case busy(String)
        case empty
    }

    /// N06：拖入文件夹直接打开；JPG / RAW 等支持的图片定位到同目录列表并选中；不支持的类型或不可读路径给出原因。
    @discardableResult
    func handleCanvasDrop(_ urls: [URL]) -> CanvasDropOutcome {
        guard !urls.isEmpty else { return .empty }
        guard !syncRunning, !jobRunning else {
            let reason = "当前正在执行同步或导出处理，请完成后再拖入照片或文件夹。"
            status = reason; workflowError = reason
            return .busy(reason)
        }
        let fm = FileManager.default
        var unsupported: [String] = []
        var unreadable: [String] = []
        // 先处理第一个可直接开始的路径（文件夹或受支持的图片）。
        for raw in urls {
            let url = raw.standardizedFileURL
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
                unreadable.append(url.lastPathComponent); continue
            }
            if isDir.boolValue {
                if openFolder(url) { return .openedFolder(url.path) }
                unreadable.append(url.lastPathComponent)
            } else if Engine.browseSet.contains(url.pathExtension.lowercased()) {
                openFolderAndSelect(url)
                return .openedImage(url.path)
            } else {
                unsupported.append(url.lastPathComponent)
            }
        }
        let names = (unsupported + unreadable).joined(separator: "、")
        if !unsupported.isEmpty {
            let reason = "无法打开「\(names)」：不支持的文件类型。请拖入 JPG / PNG / HEIC / TIFF / RAW 等图片，或直接拖入文件夹。"
            status = reason; workflowError = reason
            return .unsupported(reason)
        }
        let reason = "无法读取「\(names)」：路径不存在或没有访问权限。"
        status = reason; workflowError = reason
        return .unreadable(reason)
    }

    func upsertLibraryPhoto(at destURL: URL) async {
        let key = Self.canonicalPathKey(destURL)
        sourceCache[destURL] = nil
        sourceCache[destURL.standardizedFileURL] = nil
        thumbnails.invalidate(url: destURL)

        let sc = SidecarStore.load(for: destURL)
        if let existingIdx = items.firstIndex(where: { !$0.isVirtualCopy && Self.canonicalPathKey($0.url) == key }) {
            let existingID = items[existingIdx].id
            invalidatePreviewCache(for: [existingID])
            multiViewFrames.removeValue(forKey: existingID)
            multiViewFailedIDs.remove(existingID)
            if let sc { publishPhotoMetadata([existingIdx: items[existingIdx].adopting(sc)]) }
            if currentIndex == existingIdx {
                currentIndex = -1
            }
            select(existingIdx)
            let cg = await Task.detached { Self.thumb(for: destURL) }.value
            if let cg, let index = items.firstIndex(where: { $0.id == existingID }) {
                attachThumbnail(cg, at: index)
            }
            return
        }

        let previousID = current?.id
        var it = PhotoItem(id: PhotoItem.stableID(for: destURL), url: destURL)
        if let sc { it = it.adopting(sc) }
        let header = await Task.detached(priority: .userInitiated) {
            let entry = CardDirectoryScanner.probeSingleFile(url: destURL)
                ?? ScannedPhotoFile(url: destURL, fileSize: 0, creationDate: nil, modificationDate: nil, isUserImmutable: false, isWritable: true)
            return Self.lightweightPhotoHeader(entry: entry, volumeReadOnly: false)
        }.value
        it.cameraModel = header.camera
        it.cameraSerial = header.cameraSerial
        it.lensModel = header.lens
        it.pixelSize = header.pixelSize
        it.captureDate = header.captureDate
        it.captureDay = header.captureDay
        it.fileSize = header.fileSize
        it.fileFormat = header.fileFormat
        it.focalLength = header.focalLength
        it.aperture = header.aperture
        it.iso = header.iso
        it.cameraProtected = header.cameraProtected

        items.append(it)
        items.sort { $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending }
        currentIndex = items.firstIndex(where: { $0.id == previousID }) ?? -1
        if let idx = items.firstIndex(where: { $0.id == it.id }) {
            select(idx)
            let cg = await Task.detached { Self.thumb(for: destURL) }.value
            if let cg, let index = items.firstIndex(where: { $0.id == it.id }) {
                attachThumbnail(cg, at: index)
            }
        }
    }

    func startMergeExposures(_ urls: [URL]) {
        // G03：其他后台任务运行时不能静默返回——明确告知未开始合成，并提示等待或取消当前任务。
        guard !jobRunning, mergeTask == nil else {
            status = L10n.tr("当前有后台任务正在运行，未开始合成；请等待或取消当前任务")
            workflowError = L10n.tr("当前有后台任务正在运行，未开始合成。请等它完成，或先取消当前任务后再试。")
            return
        }
        mergeTask = Task { [weak self] in
            await self?.mergeExposures(urls)
        }
    }

    func cancelMerge() {
        guard mergeRunning else { return }
        mergeCancellation?.cancel()
        mergeTask?.cancel()
        mergeCancelling = true
        mergeProgress = "正在取消，等待当前阶段结束…"
        status = "正在取消多帧合成…"
    }

    func mergeExposures(_ urls: [URL]) async {
        var seenPaths = Set<String>()
        var uniqueURLs: [URL] = []
        var duplicateSkipped: [URL] = []
        for u in urls {
            let key = Self.canonicalPathKey(u)
            if seenPaths.insert(key).inserted {
                uniqueURLs.append(u)
            } else {
                duplicateSkipped.append(u)
            }
        }
        guard uniqueURLs.count >= 2 else {
            lastMergeReport = MergeRunReport(
                mode: mergeMode,
                requestedCount: urls.count,
                duplicateSkipped: duplicateSkipped,
                decodeFailed: [],
                alignmentRejected: [],
                usedURLs: [],
                outputURL: nil,
                failureStage: .duplicate,
                failureMessage: duplicateSkipped.isEmpty
                    ? "至少选 2 张才能合成（现在 \(uniqueURLs.count) 张）"
                    : "去重同名或虚拟副本同源后仅剩 \(uniqueURLs.count) 张，至少需要 2 张不同原图",
                cancelled: false
            )
            status = lastMergeReport?.failureMessage ?? "至少选 2 张才能合成"
            return
        }

        if let maxCount = MergeLimits.maxFrames(for: mergeMode), uniqueURLs.count > maxCount {
            let notice = MergeLimits.limitNotice(for: mergeMode) ?? "帧数超出上限"
            let msg = "\(notice)（当前 \(uniqueURLs.count) 张）"
            lastMergeReport = MergeRunReport(
                mode: mergeMode,
                requestedCount: urls.count,
                duplicateSkipped: duplicateSkipped,
                decodeFailed: [],
                alignmentRejected: [],
                usedURLs: [],
                outputURL: nil,
                failureStage: .duplicate,
                failureMessage: msg,
                cancelled: false
            )
            status = msg
            return
        }

        guard requireWritableDestination(uniqueURLs[0].deletingLastPathComponent()) else { return }
        let cancellation = WorkspaceCancellation()
        mergeCancellation = cancellation
        mergeRunning = true
        mergeCancelling = false
        mergeFraction = 0.05
        mergeProgress = "准备合成 \(uniqueURLs.count) 张…"
        lastMergeReport = nil
        let mode = mergeMode
        // 降噪模式必须对齐；其余按开关
        let doAlign = alignEnabled || mode == .denoise
        let am = alignMethod
        let panoProj = panoramaProjection
        let panoCrop = panoramaAutoCrop

        let report: MergeRunReport = await Task.detached(priority: .userInitiated) { [progressOwner = AppProgressOwner(self)] in
            let isCancelled: @Sendable () -> Bool = { cancellation.cancelled || Task.isCancelled }
            if mode == .panorama {
                let res = PanoramaEngine.stitchDetailed(
                    urls: uniqueURLs,
                    projection: panoProj,
                    autoCrop: panoCrop,
                    shouldCancel: isCancelled,
                    progress: { msg in
                        Task { @MainActor in
                            guard let progressState = progressOwner.value, progressState.mergeCancellation === cancellation, !cancellation.cancelled else { return }
                            progressState.mergeProgress = msg
                        }
                    }
                )
                if res.cancelled || isCancelled() {
                    return MergeRunReport(
                        mode: mode, requestedCount: urls.count, duplicateSkipped: duplicateSkipped,
                        decodeFailed: res.decodeFailed, alignmentRejected: res.alignmentRejected,
                        usedURLs: res.usedURLs, outputURL: nil,
                        failureStage: nil, failureMessage: "已取消全景拼接", cancelled: true
                    )
                }
                guard let stitched = res.result else {
                    return MergeRunReport(
                        mode: mode, requestedCount: urls.count, duplicateSkipped: duplicateSkipped,
                        decodeFailed: res.decodeFailed, alignmentRejected: res.alignmentRejected,
                        usedURLs: res.usedURLs, outputURL: nil,
                        failureStage: res.failureStage ?? .panoramaMatch,
                        failureMessage: res.failureMessage ?? "全景拼接失败：有效重叠帧不足",
                        cancelled: false
                    )
                }
                await MainActor.run {
                    guard let progressState = progressOwner.value, progressState.mergeCancellation === cancellation, !cancellation.cancelled else { return }
                    progressState.mergeFraction = 0.92
                    progressState.mergeProgress = "正在安全写出 16 位全景 TIFF…"
                }
                do {
                    let out = try Engine.write16Atomic(stitched.image, firstInputURL: uniqueURLs[0], mode: mode, inputURLs: uniqueURLs, shouldCancel: isCancelled)
                    return MergeRunReport(
                        mode: mode, requestedCount: urls.count, duplicateSkipped: duplicateSkipped,
                        decodeFailed: res.decodeFailed, alignmentRejected: res.alignmentRejected,
                        usedURLs: res.usedURLs, outputURL: out,
                        failureStage: nil, failureMessage: nil, cancelled: false
                    )
                } catch is CancellationError {
                    return MergeRunReport(
                        mode: mode, requestedCount: urls.count, duplicateSkipped: duplicateSkipped,
                        decodeFailed: res.decodeFailed, alignmentRejected: res.alignmentRejected,
                        usedURLs: res.usedURLs, outputURL: nil,
                        failureStage: nil, failureMessage: "已取消全景拼接", cancelled: true
                    )
                } catch {
                    return MergeRunReport(
                        mode: mode, requestedCount: urls.count, duplicateSkipped: duplicateSkipped,
                        decodeFailed: res.decodeFailed, alignmentRejected: res.alignmentRejected,
                        usedURLs: res.usedURLs, outputURL: nil,
                        failureStage: .write, failureMessage: "写出 16 位全景 TIFF 失败：\(error.localizedDescription)", cancelled: false
                    )
                }
            }

            var decodedFrames: [(url: URL, image: CIImage)] = []
            var decodeFailed: [MergeFrameIssue] = []
            for (i, u) in uniqueURLs.enumerated() {
                if isCancelled() {
                    return MergeRunReport(
                        mode: mode, requestedCount: urls.count, duplicateSkipped: duplicateSkipped,
                        decodeFailed: decodeFailed, alignmentRejected: [],
                        usedURLs: [], outputURL: nil,
                        failureStage: nil, failureMessage: "已取消多帧合成", cancelled: true
                    )
                }
                let frac = 0.40 * Double(i + 1) / Double(uniqueURLs.count)
                await MainActor.run {
                    guard let progressState = progressOwner.value, progressState.mergeCancellation === cancellation, !cancellation.cancelled else { return }
                    progressState.mergeFraction = frac
                    progressState.mergeProgress = "解码第 \(i + 1)/\(uniqueURLs.count) 张：\(u.lastPathComponent)"
                }
                var ciResult: CIImage?
                autoreleasepool {
                    ciResult = Engine.decode(u)
                }
                if let ci = ciResult {
                    decodedFrames.append((u, ci))
                } else {
                    decodeFailed.append(MergeFrameIssue(url: u, stage: .decode, reason: "图像无法解码或已损坏"))
                }
            }

            guard decodedFrames.count >= 2 else {
                return MergeRunReport(
                    mode: mode, requestedCount: urls.count, duplicateSkipped: duplicateSkipped,
                    decodeFailed: decodeFailed, alignmentRejected: [],
                    usedURLs: decodedFrames.map(\.url), outputURL: nil,
                    failureStage: .decode, failureMessage: "解码后有效帧不足 2 张", cancelled: false
                )
            }

            var keptFrames = decodedFrames.map(\.image)
            var keptURLs = decodedFrames.map(\.url)
            var alignmentRejected: [MergeFrameIssue] = []

            if doAlign {
                await MainActor.run {
                    guard let progressState = progressOwner.value, progressState.mergeCancellation === cancellation, !cancellation.cancelled else { return }
                    progressState.mergeFraction = 0.45
                    progressState.mergeProgress = "对齐帧（Vision 注册 + 质量门）…"
                }
                let outcome: AlignDetailedOutcome
                if mode == .focusStack {
                    outcome = Engine.alignFramesChained(
                        keptFrames,
                        method: am,
                        threshold: 0.50,
                        shouldCancel: isCancelled,
                        onProgress: { done, total in
                            Task { @MainActor in
                                guard let progressState = progressOwner.value, progressState.mergeCancellation === cancellation, !cancellation.cancelled else { return }
                                progressState.mergeFraction = 0.45 + 0.25 * Double(done) / Double(max(1, total))
                            }
                        }
                    )
                } else {
                    outcome = Engine.alignFramesDetailed(
                        keptFrames,
                        method: am,
                        threshold: 0.7,
                        shouldCancel: isCancelled,
                        onProgress: { done, total in
                            Task { @MainActor in
                                guard let progressState = progressOwner.value, progressState.mergeCancellation === cancellation, !cancellation.cancelled else { return }
                                progressState.mergeFraction = 0.45 + 0.25 * Double(done) / Double(max(1, total))
                            }
                        }
                    )
                }
                if outcome.cancelled || isCancelled() {
                    return MergeRunReport(
                        mode: mode, requestedCount: urls.count, duplicateSkipped: duplicateSkipped,
                        decodeFailed: decodeFailed, alignmentRejected: alignmentRejected,
                        usedURLs: [], outputURL: nil,
                        failureStage: nil, failureMessage: "已取消多帧合成", cancelled: true
                    )
                }
                alignmentRejected = outcome.rejected.compactMap { rej in
                    guard decodedFrames.indices.contains(rej.index) else { return nil }
                    return MergeFrameIssue(url: decodedFrames[rej.index].url, stage: .align, reason: rej.reason)
                }
                keptFrames = outcome.frames
                keptURLs = outcome.keptIndices.compactMap { decodedFrames.indices.contains($0) ? decodedFrames[$0].url : nil }
            }

            guard keptFrames.count >= 2 else {
                return MergeRunReport(
                    mode: mode, requestedCount: urls.count, duplicateSkipped: duplicateSkipped,
                    decodeFailed: decodeFailed, alignmentRejected: alignmentRejected,
                    usedURLs: keptURLs, outputURL: nil,
                    failureStage: .align, failureMessage: "对齐质量门后有效帧不足 2 张", cancelled: false
                )
            }

            let frameCount = keptFrames.count
            await MainActor.run {
                guard let progressState = progressOwner.value, progressState.mergeCancellation === cancellation, !cancellation.cancelled else { return }
                progressState.mergeFraction = 0.72
                progressState.mergeProgress = "融合 \(frameCount) 帧…"
            }
            guard let merged = Engine.fuse(
                keptFrames,
                mode: mode,
                shouldCancel: isCancelled,
                onProgress: { frac in
                    Task { @MainActor in
                        guard let progressState = progressOwner.value, progressState.mergeCancellation === cancellation, !cancellation.cancelled else { return }
                        progressState.mergeFraction = 0.72 + 0.18 * frac
                    }
                }
            ) else {
                let wasCancelled = isCancelled()
                return MergeRunReport(
                    mode: mode, requestedCount: urls.count, duplicateSkipped: duplicateSkipped,
                    decodeFailed: decodeFailed, alignmentRejected: alignmentRejected,
                    usedURLs: keptURLs, outputURL: nil,
                    failureStage: wasCancelled ? nil : .write,
                    failureMessage: wasCancelled ? "已取消多帧合成" : "多帧像素融合失败",
                    cancelled: wasCancelled
                )
            }

            await MainActor.run {
                guard let progressState = progressOwner.value, progressState.mergeCancellation === cancellation, !cancellation.cancelled else { return }
                progressState.mergeFraction = 0.92
                progressState.mergeProgress = "正在安全写出 16 位 TIFF…"
            }
            do {
                let out = try Engine.write16Atomic(merged, firstInputURL: uniqueURLs[0], mode: mode, inputURLs: uniqueURLs, shouldCancel: isCancelled)
                return MergeRunReport(
                    mode: mode, requestedCount: urls.count, duplicateSkipped: duplicateSkipped,
                    decodeFailed: decodeFailed, alignmentRejected: alignmentRejected,
                    usedURLs: keptURLs, outputURL: out,
                    failureStage: nil, failureMessage: nil, cancelled: false
                )
            } catch is CancellationError {
                return MergeRunReport(
                    mode: mode, requestedCount: urls.count, duplicateSkipped: duplicateSkipped,
                    decodeFailed: decodeFailed, alignmentRejected: alignmentRejected,
                    usedURLs: keptURLs, outputURL: nil,
                    failureStage: nil, failureMessage: "已取消多帧合成", cancelled: true
                )
            } catch {
                return MergeRunReport(
                    mode: mode, requestedCount: urls.count, duplicateSkipped: duplicateSkipped,
                    decodeFailed: decodeFailed, alignmentRejected: alignmentRejected,
                    usedURLs: keptURLs, outputURL: nil,
                    failureStage: .write, failureMessage: "写出 16 位 TIFF 失败：\(error.localizedDescription)", cancelled: false
                )
            }
        }.value

        mergeCancellation = nil
        mergeTask = nil
        mergeRunning = false
        mergeCancelling = false
        mergeProgress = ""
        mergeFraction = report.outputURL != nil ? 1.0 : 0.0
        lastMergeReport = report

        if report.cancelled {
            status = "已取消多帧合成"
            return
        }

        guard let outURL = report.outputURL else {
            let issueNames = report.allFrameIssues.prefix(3).map { "\($0.url.lastPathComponent)（\($0.reason)）" }.joined(separator: "、")
            let baseMsg = report.failureMessage ?? "合成失败"
            status = issueNames.isEmpty ? baseMsg : "\(baseMsg)：\(issueNames)"
            return
        }

        let inCurrentScope = isURLInCurrentFolderScope(outURL)
        if inCurrentScope {
            await upsertLibraryPhoto(at: outURL)
        } else if folder == nil {
            openFolderAndSelect(outURL)
        }

        let droppedCount = report.allFrameIssues.count
        if droppedCount == 0 && report.duplicateSkipped.isEmpty && (inCurrentScope || folder == nil) {
            showMerge = false
        }

        let issueSummary = report.allFrameIssues.prefix(3).map { $0.url.lastPathComponent }.joined(separator: "、")
        let scopeHint = (inCurrentScope || folder == nil) ? "" : "（位于外部目录：\(outURL.deletingLastPathComponent().lastPathComponent)）"
        if droppedCount > 0 {
            status = "已合成 \(report.usedURLs.count) 张（异常跳过 \(droppedCount) 张：\(issueSummary)\(droppedCount > 3 ? "…" : "")）→ \(outURL.lastPathComponent)\(scopeHint)"
        } else {
            status = "已合成 \(report.usedURLs.count) 张 → \(outURL.lastPathComponent)\(scopeHint)"
        }
    }

    func mergePicked() async {
        var seen = Set<String>()
        var uniquePicked: [URL] = []
        var skippedDuplicates = 0
        for it in items where it.picked && !it.isVirtualCopy {
            if seen.insert(Self.canonicalPathKey(it.url)).inserted {
                uniquePicked.append(it.url)
            } else {
                skippedDuplicates += 1
            }
        }
        guard uniquePicked.count >= 2 else {
            status = skippedDuplicates > 0
                ? "过滤同源副本后已精选照片不足 2 张（仅 \(uniquePicked.count) 张不同原图）"
                : "请先在浏览器里标记至少 2 张原图（右下「标记」按钮）"
            return
        }
        await mergeExposures(uniquePicked)
    }

    // MARK: - 导出
    nonisolated static func suggestedExportBaseName(for item: PhotoItem) -> String {
        let stem = item.url.deletingPathExtension().lastPathComponent
        let vcSuffix = item.virtualCopyName.map { "_\($0.replacingOccurrences(of: "/", with: "-"))" } ?? ""
        return stem + vcSuffix
    }

    nonisolated static func suggestedExportFileName(for item: PhotoItem, settings: ExportSettings) -> String {
        "\(suggestedExportBaseName(for: item)).\(settings.canonicalFileExtension)"
    }

    private struct FileIdentitySnapshot: Equatable, Sendable {
        let dev: dev_t
        let ino: ino_t
        let size: off_t
        let mtimeSec: Int
        let mtimeNsec: Int

        static func capture(at url: URL) -> Self? {
            var st = stat()
            guard Darwin.lstat(url.path, &st) == 0 else { return nil }
            return Self(
                dev: st.st_dev,
                ino: st.st_ino,
                size: st.st_size,
                mtimeSec: st.st_mtimespec.tv_sec,
                mtimeNsec: st.st_mtimespec.tv_nsec
            )
        }
    }

    private enum SingleExportOverwritePolicy: Sendable {
        case createNewOnly
        case replaceIfUnchanged(FileIdentitySnapshot)
    }

    private var loadedExportSource: ExportSourceVerification? {
        guard let item = current, loadedPhotoID == item.id else { return nil }
        return ExportSourceVerification(id: item.id, url: item.url, copy: item.virtualCopyID,
                                        stamp: loadedSourceVersion, client: clientDelivery?.proofs[item.id])
    }

    private func stopUnverifiedExport(_ message: String) {
        jobFailures = [message]
        workflowError = message
        status = message
    }

    private func confirmExportTargets(_ targets: [PhotoItem], scope: BatchExportScope?) -> Bool {
        if let message = clientExportBlock(scope) {
            stopUnverifiedExport(message)
            return false
        }
        if usesClientSelection(scope) && !targets.allSatisfy({ clientSelectionIDs.contains($0.id) }) {
            stopUnverifiedExport(L10n.tr("所选照片不在已核对的客户回执中。请核对导出范围。"))
            return false
        }
        return true
    }

    func exportCurrent(to url: URL, quick: Bool = false) {
        startExport(to: url, cutoutSelection: nil, quick: quick)
    }

    /// X02：用户在导出表单里明确选择「仅导出原始效果」后才允许绕过损坏旁档检查。
    func exportCurrentIgnoringUnreadableSidecar(to url: URL) {
        startExport(to: url, cutoutSelection: nil, allowingUnreadableSidecar: true)
    }

    /// 主体抠图导出：渲染整图 → 用指定（或合并全部已启用）前景蒙版做 alpha → 透明背景落盘（PNG/TIFF）
    func exportCutout(to url: URL) {
        exportCutout(to: url, selection: nil)
    }

    func exportCutout(to url: URL, selection: CutoutMaskSelection?, allowingUnreadableSidecar: Bool = false) {
        let enabledForegrounds = params.masks.filter { $0.kind == .foreground && $0.enabled }
        guard !enabledForegrounds.isEmpty else {
            status = "没有可用的「主体抠图」蒙版，先在局部调整里新建一个"
            return
        }
        let resolvedSelection: CutoutMaskSelection
        if let selection {
            switch selection {
            case .single(let id):
                guard enabledForegrounds.contains(where: { $0.id == id }) else {
                    status = "所选主体蒙版不存在或已停用，请重新选择"
                    return
                }
                resolvedSelection = selection
            case .combineAllEnabled:
                resolvedSelection = .combineAllEnabled
            }
        } else if let selID = selectedMask, enabledForegrounds.contains(where: { $0.id == selID }) {
            resolvedSelection = .single(selID)
        } else {
            resolvedSelection = .single(enabledForegrounds[0].id)
        }
        startExport(to: url, cutoutSelection: resolvedSelection, allowingUnreadableSidecar: allowingUnreadableSidecar)
    }

    private func startExport(to url: URL, cutoutSelection: CutoutMaskSelection?,
                             allowingUnreadableSidecar: Bool = false, quick: Bool = false) {
        guard !jobRunning, let item = current, requireWritableDestination(url) else { return }
        showExportReceipt = false
        lastExportReceipt = nil
        guard confirmExportTargets([item], scope: nil) else { return }
        guard let sourceCheck = loadedExportSource, let src = source else {
            stopUnverifiedExport(L10n.tr("无法核对已打开的原片。请重新打开照片后再导出。"))
            return
        }
        do { try sourceCheck.validate() }
        catch {
            stopUnverifiedExport(error.localizedDescription)
            return
        }
        // Explicit original-only export must not leak a cached or unsaved adjustment.
        let parameters = allowingUnreadableSidecar ? EditParams() : params
        let settings = exportSettings
        // X02：与批量/重试共用同一条旁档出口校验（与当前焦点无关）。损坏旁档默认拒绝导出，
        // 防止把默认参数当成用户编辑结果写成「未调文件」；只有明确选择「仅导出原始效果」才放行。
        if !allowingUnreadableSidecar, let cur = current,
           let block = Self.exportSidecarBlockReason(for: cur.url, virtualCopyID: cur.virtualCopyID, cameraModel: cur.cameraModel) {
            let message = "\(block)；如确需导出未调原始效果，请在导出表单里明确勾选「仍导出未调原始效果」"
            workflowError = message
            status = "导出失败：\(block)"
            return
        }
        if let preflightError = ExportPreflightValidator.validate(settings, cutout: cutoutSelection != nil) {
            workflowError = preflightError
            status = "导出失败：\(preflightError)"
            return
        }
        let sourceURL = sourceCheck.url
        let destination = Self.canonicalPathKey(url)
        if FileManager.default.fileExists(atPath: url.path),
           items.contains(where: { Self.canonicalPathKey($0.url) == destination }) {
            workflowError = "导出目标与图库中的照片重名，请另选文件名或目录。"
            return
        }
        let destExt = url.pathExtension.lowercased()
        if !settings.acceptedFileExtensions.contains(destExt) {
            workflowError = "文件扩展名「.\(destExt)」与导出格式 \(settings.format.uppercased()) 不一致，请使用 .\(settings.canonicalFileExtension)"
            return
        }
        let foregroundMasks: [Mask]
        if let cutoutSelection {
            switch cutoutSelection {
            case .single(let id):
                foregroundMasks = parameters.masks.filter { $0.id == id && $0.kind == .foreground && $0.enabled }
            case .combineAllEnabled:
                foregroundMasks = parameters.masks.filter { $0.kind == .foreground && $0.enabled }
            }
            guard !foregroundMasks.isEmpty else {
                workflowError = "没有可用的「主体抠图」蒙版"
                return
            }
        } else {
            foregroundMasks = []
        }

        let overwritePolicy: SingleExportOverwritePolicy = FileIdentitySnapshot.capture(at: url)
            .map { .replaceIfUnchanged($0) } ?? .createNewOnly
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

        let cancellation = WorkspaceCancellation(); jobCancellation = cancellation; jobFailures = []
        let isCancelled: @Sendable () -> Bool = { cancellation.cancelled }
        exportRunning = true
        status = "正在导出 \(url.lastPathComponent)…"
        Task {
            let error: String? = await Task.detached(priority: .userInitiated) {
                autoreleasepool {
                    defer { MetalEngine.shared.clearTexturePool() }
                    if isCancelled() { return "已取消" }
                    do { try sourceCheck.check(.planned, cancelled: isCancelled) }
                    catch { return error.localizedDescription }
                    let exportContext = MetalEngine.shared.makeExportCIContext()
                    let renderedPair = Engine.renderForExport(
                        source: src,
                        params: parameters,
                        settings: settings,
                        exportContext: exportContext,
                        shouldCancel: isCancelled
                    )
                    if isCancelled() { return "已取消" }
                    var rendered = renderedPair.primary
                    var sdrBase = renderedPair.sdrBase
                    if !foregroundMasks.isEmpty {
                        var combinedMask: CIImage? = nil
                        for mask in foregroundMasks {
                            guard let piece = Engine.maskImage(for: mask, extent: rendered.extent,
                                                               analyzed: rendered, shouldCancel: isCancelled) else {
                                return isCancelled() ? "已取消" : "抠图蒙版计算失败"
                            }
                            if isCancelled() { return "已取消" }
                            if let existing = combinedMask {
                                combinedMask = piece.applyingFilter("CIMaximumCompositing", parameters: [
                                    kCIInputBackgroundImageKey: existing
                                ])
                            } else {
                                combinedMask = piece
                            }
                        }
                        guard let mask = combinedMask else { return "抠图蒙版计算失败" }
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
                        if isCancelled() { return "已取消" }
                        let scratch = ExportStaging(parent: url.deletingLastPathComponent(), fileExtension: settings.canonicalFileExtension)
                        try scratch.create()
                        defer { scratch.clean() }
                        let staging = scratch.file
                        try sourceCheck.check(.beforeMetadata, cancelled: isCancelled)
                        try Engine.write(rendered, to: staging, settings: settings, sourceURL: sourceURL,
                                         sdrBaseImage: sdrBase, exportContext: exportContext, shouldCancel: isCancelled)
                        try sourceCheck.check(.staged, cancelled: isCancelled)
                        try sourceCheck.check(.commit, cancelled: isCancelled)
                        switch overwritePolicy {
                        case .createNewOnly:
                            try ExportCommit.create(staging, at: url)
                        case .replaceIfUnchanged(let expected):
                            let currentIdentity = FileIdentitySnapshot.capture(at: url)
                            if currentIdentity == expected {
                                _ = try FileManager.default.replaceItemAt(url, withItemAt: staging)
                            } else if currentIdentity == nil {
                                try ExportCommit.create(staging, at: url)
                            } else {
                                return "目标文件在导出期间已被外部修改「\(url.lastPathComponent)」，已中止替换以保护新文件"
                            }
                        }
                        return nil
                    } catch POSIXError.EEXIST {
                        return "目标位置在导出期间出现了新文件「\(url.lastPathComponent)」，已中止替换以保护原文件"
                    } catch is CancellationError {
                        return "已取消"
                    } catch {
                        return error.localizedDescription
                    }
                }
            }.value
            exportRunning = false; jobCancellation = nil
            if cancellation.cancelled { status = "导出已取消"; return }
            if let error {
                jobFailures = [error]
                workflowError = "导出失败，可重试：\(error)"
                status = "导出失败：\(error)"
            } else {
                ExportSettingsStore.save(settings)
                ExportPaths.setDefaultDir(url.deletingLastPathComponent())
                if self.isCurrentPhotoInTutorialSession && !self.tutorialStepCompareDone {
                    self.tutorialStepCompareDone = true
                }
                status = "已导出 \(url.lastPathComponent)"
                // X01：单张导出直接给真实落盘文件名（含同名自动编号），并可一步在访达定位。
                if quick {
                    parameterNudge.showBriefMessage(title: L10n.tr("快速导出"), detail: url.lastPathComponent)
                }
                lastExportReceipt = ExportReceipt(title: url.lastPathComponent,
                                                  directory: url.deletingLastPathComponent(),
                                                  files: [url], failedCount: 0, cancelledCount: 0)
                showExportReceipt = true
            }
        }
    }

    /// X01：在访达中选中最近一次导出的真实成品文件（不是目录）。
    func revealLastExportReceipt() {
        guard let receipt = lastExportReceipt, !receipt.files.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(receipt.files)
    }

    /// X01：重新显示最近一次导出的回执条。
    func presentLastExportReceipt() {
        guard lastExportReceipt != nil else { return }
        showExportReceipt = true
    }

    func batchExport(to dir: URL, onlyPicked: Bool) async {
        await batchExport(to: dir, scope: onlyPicked ? .picked : .all)
    }

    func batchExport(to dir: URL, scope: BatchExportScope) async {
        await batchExport(items: exportItems(for: scope), to: dir, settings: exportSettings, scope: scope)
    }

    /// Check the actual export selection, independently of the frontmost photo.
    /// Only unreadable originals are eligible for an explicit unadjusted export.
    nonisolated static func unreadableOriginals(in photos: [PhotoItem]) async -> Set<UUID> {
        let check = Task.detached(priority: .utility) {
            var result = Set<UUID>()
            for photo in photos where !photo.isVirtualCopy {
                if Task.isCancelled { break }
                if Self.exportSidecarBlockReason(for: photo.url, virtualCopyID: nil, cameraModel: photo.cameraModel) != nil {
                    result.insert(photo.id)
                }
            }
            return result
        }
        return await withTaskCancellationHandler { await check.value } onCancel: { check.cancel() }
    }

    /// X02：旁档出口的统一校验，与「当前焦点是谁」无关。
    nonisolated static func exportSidecarBlockReason(for url: URL, virtualCopyID: UUID?, cameraModel: String) -> String? {
        do {
            _ = try SidecarStore.resolveExportParams(for: url, virtualCopyID: virtualCopyID, cameraModel: cameraModel)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func batchExport(items list: [PhotoItem], to dir: URL, settings: ExportSettings, labelPrefix: String? = nil,
                     approvedOriginalIDs: Set<UUID> = [], rememberSettings: Bool = true,
                     agentCancellation: WorkspaceCancellation? = nil, scope: BatchExportScope? = nil) async {
        guard !jobRunning else { return }
        defer { batchTask = nil }
        showExportReceipt = false
        lastExportReceipt = nil
        guard requireWritableDestination(dir), confirmExportTargets(list, scope: scope) else { return }
        guard !list.isEmpty else {
            status = "没有符合条件的照片可导出"
            return
        }
        if let preflightError = ExportPreflightValidator.validate(settings, cutout: false) {
            workflowError = preflightError
            status = "批量导出失败：\(preflightError)"
            return
        }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            workflowError = "无法创建导出目录：\n\(error.localizedDescription)"
            return
        }
        let loaded = loadedExportSource
        let proofs = scope == .all ? [:] : (clientDelivery?.proofs ?? [:])
        guard saveCurrent() else {
            if let loaded, (try? loaded.validate()) == nil {
                stopUnverifiedExport(loaded.failure.detail)
            }
            return
        }
        // Reserve the job before the first suspension. Selection and parameters
        // cannot drift while a large or remote folder is being read.
        let cancellation = agentCancellation ?? WorkspaceCancellation()
        jobCancellation = cancellation
        batchRunning = true
        batchProgress = 0
        let resolvedLabel = labelPrefix ?? "批量导出"
        status = "\(resolvedLabel) 0/\(list.count) 张…"
        defer {
            if batchRunning { batchRunning = false }
            if jobCancellation === cancellation { jobCancellation = nil }
            batchTask = nil
        }
        let currentID = current?.id, snapshot = params
        let worker = Task.detached(priority: .userInitiated) {
            let destinations = Self.resolveBatchExportDestinations(for: list, in: dir, format: settings.canonicalFileExtension)
            return Self.freezeBatchItems(list, destinations: destinations, currentPhotoID: currentID,
                                         currentParams: snapshot, approvedOriginalIDs: approvedOriginalIDs,
                                         cancellation: cancellation, loaded: loaded, proofs: proofs)
        }
        let frozen = await withTaskCancellationHandler { await worker.value } onCancel: {
            cancellation.cancel()
            worker.cancel()
        }
        await runBatchExport(frozen, to: dir, settings: settings, labelPrefix: resolvedLabel, cancellation: cancellation, rememberSettings: rememberSettings)
    }

    func startRetryBatchExport(report: BatchExportReport, mode: BatchExportRetryMode) {
        guard !jobRunning, batchTask == nil else { return }
        batchTask = Task { [weak self] in
            await self?.retryBatchExport(report: report, mode: mode)
        }
    }

    func retryBatchExport(report: BatchExportReport, mode: BatchExportRetryMode, rememberSettings: Bool = true) async {
        guard !jobRunning else { return }
        // X05：同一根任务以最新累计报告为准（调用方可能拿着较早的 report 变量），
        // 这样先「继续剩余」再「重试失败」也不会把先前积累的成功/失败记录清掉。
        var base = (lastBatchExportReport?.rootID == report.rootID ? lastBatchExportReport : nil) ?? report
        batchRunning = true
        batchProgress = 0
        let cancellation = WorkspaceCancellation()
        jobCancellation = cancellation
        defer {
            batchRunning = false
            if jobCancellation === cancellation { jobCancellation = nil }
            batchTask = nil
        }
        if let revision = base.recoveryRevision {
            let root = batchRecoveryRoot, id = base.rootID
            status = L10n.tr("正在核对中断的批量导出…")
            let task = Task.detached(priority: .userInitiated) {
                try BatchExportJournal.recover(in: root, id: id)
            }
            let hook = UUID()
            cancellation.onCancel(hook) { task.cancel() }
            defer { cancellation.removeCallback(hook) }
            do {
                let latest = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
                guard latest.recoveryRevision == revision else { throw BatchExportJournal.Failure.stale }
                base = latest
                lastBatchExportReport = latest
            } catch is CancellationError {
                status = L10n.tr("已取消核对导出记录。")
                return
            } catch {
                workflowError = error.localizedDescription
                status = error.localizedDescription
                refreshBatchRecoveryList()
                return
            }
        }
        let selected: [BatchExportItemOutcome]
        switch mode {
        case .failedOnly: selected = base.failedItems
        case .remainingOnly: selected = base.cancelledItems
        case .allIncomplete: selected = base.incompleteItems
        }
        // The job retains its own proof on disk. A later rejected or
        // conflicting receipt in this window must not silently resume it.
        if let active = clientDelivery, selected.contains(where: { item in
            guard let proof = item.clientProof else { return false }
            guard active.ids.contains(item.id), let latest = active.proofs[item.id] else { return true }
            return active.rejected || latest.galleryID != proof.galleryID ||
                latest.sequence != proof.sequence || latest.sourceSHA256 != proof.sourceSHA256
        }) {
            showExportReceipt = false
            lastExportReceipt = nil
            stopUnverifiedExport(active.block ?? L10n.tr("此任务的客户选择与当前回执不同。请核对后重新发起导出。"))
            return
        }
        guard !selected.isEmpty else {
            status = L10n.tr("已核对导出记录，等待确认。")
            showBatchExportReport = true
            return
        }
        guard requireWritableDestination(base.directory) else { return }
        if let preflightError = ExportPreflightValidator.validate(base.settings, cutout: false) {
            workflowError = preflightError
            status = "重试导出失败：\(preflightError)"
            return
        }
        do {
            if base.recoveryRevision == nil {
                try FileManager.default.createDirectory(at: base.directory, withIntermediateDirectories: true)
            }
        } catch {
            workflowError = "无法创建导出目录：\n\(error.localizedDescription)"
            return
        }
        guard saveCurrent() else { return }

        let focused = current.map { SyncTarget.Identity(url: $0.url, copyID: $0.virtualCopyID) }
        let snapshot = params
        let loaded = loadedExportSource
        let worker = Task.detached(priority: .userInitiated) {
            Self.freezeRetries(selected, directory: base.directory, fileExtension: base.settings.canonicalFileExtension,
                               focused: focused, currentParams: snapshot, cancellation: cancellation, loaded: loaded)
        }
        let frozen = await withTaskCancellationHandler { await worker.value } onCancel: {
            cancellation.cancel()
            worker.cancel()
        }
        await runBatchExport(frozen, to: base.directory, settings: base.settings, labelPrefix: base.labelPrefix,
                             baseReport: base, cancellation: cancellation, rememberSettings: rememberSettings)
    }

    private func runBatchExport(_ frozen: [BatchExportFrozenItem], to dir: URL, settings: ExportSettings, labelPrefix: String,
                                baseReport: BatchExportReport? = nil,
                                cancellation: WorkspaceCancellation = WorkspaceCancellation(), rememberSettings: Bool = true) async {
        guard !frozen.isEmpty else { return }
        jobCancellation = cancellation; jobFailures = []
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
        let concurrency = Self.batchExportConcurrency(for: settings)
        let exportSession = concurrency == 1 ? SequentialExportContext() : nil
        var outcomesByIndex = [BatchExportItemOutcome?](repeating: nil, count: frozen.count)
        var nextIndex = 0
        var handled = 0
        var succeededCount = 0
        var failedCount = 0
        let overallTotal = baseReport?.totalCount ?? frozen.count
        let baseCompleted = overallTotal - frozen.count
        let revision = UUID()
        let planned = frozen.map { $0.outcome(.cancelled) }
        let root = batchRecoveryRoot
        let plan = BatchExportReport(recoveryRevision: revision, rootID: baseReport?.rootID ?? UUID(),
                                     labelPrefix: labelPrefix, directory: dir, settings: settings, wasCancelled: true,
                                     outcomes: baseReport?.merging(planned) ?? planned, totalCount: overallTotal)
        let journal: BatchExportJournal
        do {
            journal = try await Task.detached(priority: .utility) {
                try BatchExportJournal.begin(in: root, report: plan, replacing: baseReport?.recoveryRevision)
            }.value
        } catch {
            let reason = BatchExportJournal.noSpace(error, at: root) ? BatchExportJournal.spaceMessage : error.localizedDescription
            workflowError = reason
            status = reason
            if baseReport == nil {
                var pending = plan
                pending.recoveryRevision = nil
                lastBatchExportReport = pending
                showBatchExportReport = true
            }
            return
        }
        var outOfSpace = false

        await withTaskGroup(of: (Int, BatchExportItemOutcome.Status).self) { group in
            func enqueueNext() {
                guard nextIndex < frozen.count, !Task.isCancelled, !cancellation.cancelled else { return }
                let idx = nextIndex
                let item = frozen[idx]
                nextIndex += 1
                group.addTask(priority: .userInitiated) {
                    let st = Self.exportFrozenBatchItem(item, settings: settings, cancellation: cancellation,
                                                        session: exportSession, journal: journal, revision: revision)
                    return (idx, st)
                }
            }
            for _ in 0..<min(concurrency, frozen.count) { enqueueNext() }
            for await (idx, st) in group {
                let item = frozen[idx]
                outcomesByIndex[idx] = item.outcome(st)
                switch st {
                case .succeeded:
                    succeededCount += 1
                    handled += 1
                case .failed, .outOfSpace:
                    let reason = st.reasonText
                    if case .outOfSpace = st {
                        outOfSpace = true
                        cancellation.cancel()
                    }
                    failedCount += 1
                    handled += 1
                    jobFailures.append("\(item.displayName)：\(reason)")
                case .cancelled:
                    break
                }
                batchProgress = Double(handled) / Double(max(frozen.count, 1))
                // X05：续传/重试时用「累计完成数 / 原始总数」，最后一张之前不显示整批完成。
                status = "\(labelPrefix) \(min(baseCompleted + handled, overallTotal))/\(overallTotal) 张"
                if cancellation.cancelled || Task.isCancelled {
                    // Drain any workers already past the atomic commit. Their files
                    // must appear in the receipt and must never be exported twice.
                    group.cancelAll()
                } else {
                    enqueueNext()
                }
            }
        }

        let wasCancelled = cancellation.cancelled || Task.isCancelled
        let roundOutcomes = outcomesByIndex.enumerated().map { idx, outcome in outcome ?? planned[idx] }
        // X05：把本轮结果并回根任务的累计结果（按对象 id 覆盖），旧失败/旧成功记录不消失。
        let finalOutcomes = baseReport?.merging(roundOutcomes) ?? roundOutcomes
        let report = BatchExportReport(
            recoveryRevision: revision, rootID: plan.rootID,
            labelPrefix: labelPrefix,
            directory: dir,
            settings: settings,
            wasCancelled: wasCancelled,
            outcomes: finalOutcomes,
            totalCount: overallTotal
        )
        do {
            try await Task.detached(priority: .utility) { try journal.finish(report) }.value
        } catch {
            workflowError = L10n.tr("未能更新批量导出记录。请检查磁盘空间和已导出的文件。")
        }
        lastBatchExportReport = report
        // Scan only after the worker has dropped its per-job lock.
        Task { [weak self] in self?.refreshBatchRecoveryList() }
        let totalSucceeded = report.succeededItems.count
        let totalFailed = report.failedItems.count
        let totalCancelled = report.cancelledItems.count
        succeededCount = totalSucceeded
        failedCount = totalFailed
        // X01：批量/续传也有回执 —— 列出真实落盘文件（含自动编号名），可一步在访达定位。
        let receiptFiles = report.succeededItems.map(\.destinationURL)
        showExportReceipt = false
        lastExportReceipt = nil
        if !receiptFiles.isEmpty {
            lastExportReceipt = ExportReceipt(title: labelPrefix, directory: dir, files: receiptFiles,
                                              failedCount: totalFailed, cancelledCount: totalCancelled)
            showExportReceipt = true
        }

        if totalSucceeded > 0 && rememberSettings {
            ExportSettingsStore.save(settings)
            // X04：上次成功导出（含右键预设快速导出）的生效设置与目录，供「按上次设置」与菜单预测使用。
            exportSettings = settings
            ExportPaths.setDefaultDir(dir)
        }

        if wasCancelled {
            status = outOfSpace ? BatchExportJournal.spaceMessage :
                "\(labelPrefix)已取消，成功 \(totalSucceeded) 张，未导出 \(totalCancelled) 张"
            showBatchExportReport = true
            return
        }
        if totalFailed > 0 || totalCancelled > 0 {
            showBatchExportReport = true
        }
        if totalFailed == 0 && totalCancelled == 0 {
            status = "\(labelPrefix)完成：\(report.totalCount) 张"
        } else if totalCancelled > 0 {
            status = "\(labelPrefix)未完成：成功 \(totalSucceeded) 张，失败 \(totalFailed) 张，未导出 \(totalCancelled) 张"
        } else {
            status = labelPrefix + String(format: L10n.tr("未完成，成功 %d 张，失败 %d 张"), totalSucceeded, totalFailed)
        }
    }

    func targetPhotoIDs(forAnchor anchorID: UUID) -> [UUID] {
        contextTargetPhotos(forAnchor: anchorID).map(\.id)
    }

    func startQuickExport(preset: ExportPreset, photoIDs: [UUID], to directory: URL) {
        guard !jobRunning, batchTask == nil else { return }
        let resolvedSettings = preset.resolvedSettings(inheritingFrom: exportSettings)
        if let preflightError = ExportPreflightValidator.validate(resolvedSettings, cutout: false) {
            workflowError = preflightError
            status = "快速导出失败：\(preflightError)"
            return
        }
        let idSet = Set(photoIDs)
        let targetList = items.filter { idSet.contains($0.id) }
        guard !targetList.isEmpty, targetList.count == idSet.count else {
            showExportReceipt = false
            lastExportReceipt = nil
            stopUnverifiedExport(L10n.tr("所选照片或副本已变化，请核对后重新导出。"))
            return
        }
        batchTask = Task { [weak self] in
            await self?.batchExport(items: targetList, to: directory, settings: resolvedSettings, labelPrefix: "「\(preset.name)」导出")
        }
    }

    func promptAndQuickExport(preset: ExportPreset, anchorPhotoID: UUID) {
        guard !jobRunning, batchTask == nil else { return }
        let resolvedSettings = preset.resolvedSettings(inheritingFrom: exportSettings)
        if let preflightError = ExportPreflightValidator.validate(resolvedSettings, cutout: false) {
            workflowError = preflightError
            status = "快速导出失败：\(preflightError)"
            return
        }
        let ids = targetPhotoIDs(forAnchor: anchorPhotoID)
        guard !ids.isEmpty else { return }
        let savedPath = UserDefaults.standard.string(forKey: "phos.quickExport.lastFolder.v1")
        let initialDir = savedPath.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? folder
        let panel = WorkspaceWindowModel.makeFolderPanel(directory: initialDir, canCreateDirectories: true)
        panel.prompt = L10n.tr("导出到此文件夹")
        let visibleName = ExportPreset.menuNames(cachedExportPresets)[preset.id] ?? preset.displayName
        panel.message = "\(L10n.tr("使用预设"))「\(visibleName)」\(L10n.tr("导出")) \(ids.count) \(L10n.tr("张"))\n\(ExportPreset(name: visibleName, settings: resolvedSettings).summary)"
        if panel.runModal() == .OK, let dir = panel.url {
            UserDefaults.standard.set(dir.standardizedFileURL.path, forKey: "phos.quickExport.lastFolder.v1")
            startQuickExport(preset: preset, photoIDs: ids, to: dir)
        }
    }

    func promptAndCopyToFolder(anchorPhotoID: UUID) {
        guard !jobRunning, cropSession == nil else { return }
        let ids = Set(targetPhotoIDs(forAnchor: anchorPhotoID))
        let targetItems = items.filter { ids.contains($0.id) && !$0.isVirtualCopy }
        guard !targetItems.isEmpty else { return }
        let panel = WorkspaceWindowModel.makeFolderPanel(directory: folder, canCreateDirectories: true)
        panel.prompt = L10n.tr("复制到此文件夹")
        if panel.runModal() == .OK, let dir = panel.url {
            Task { [weak self] in
                _ = await self?.startOrganizeGrouped(
                    items: targetItems,
                    to: dir,
                    grouping: .flat,
                    operation: .copy,
                    conflictPolicy: .autoNumber,
                    includeSidecars: true
                )
            }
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

    // MARK: - 外部编辑器往返（16-bit TIFF + 自动热刷新）

    func trackExternalEditFile(_ url: URL) {
        let std = url.standardizedFileURL
        guard let stamp = PhotoSourceStamp.capture(std) else { return }
        externalEditOrder.removeAll { $0 == std }
        externalEditOrder.append(std)
        trackedExternalEditFiles[std] = stamp
        if !previewWorkSuspended { observeExternalEdit(std, stamp: stamp) }
        if externalEditOrder.count > 32 {
            let oldest = externalEditOrder.removeFirst()
            trackedExternalEditFiles[oldest] = nil
            externalEditWatches[oldest] = nil
        }
    }

    private func observeExternalEdit(_ url: URL, stamp: PhotoSourceStamp) {
        externalEditWatches[url] = ExternalEditFileWatch(url: url, stamp: stamp) { [weak self] saved in
            guard let self, !self.previewWorkSuspended else { return }
            _ = self.refreshTrackedExternalEdits(change: (url, saved))
        }
    }

    private func resumeExternalEdits() {
        externalEditRescan?.cancel()
        guard !trackedExternalEditFiles.isEmpty, !previewWorkSuspended else { return }
        for (url, stamp) in trackedExternalEditFiles where externalEditWatches[url] == nil {
            observeExternalEdit(url, stamp: stamp)
        }
        _ = refreshTrackedExternalEdits()
        // Some editors activate Phos before their temporary TIFF replaces the old file.
        externalEditRescan = Task { [weak self] in
            for delay in [350, 1200] {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                guard let self, !self.previewWorkSuspended, !Task.isCancelled else { return }
                _ = self.refreshTrackedExternalEdits()
            }
        }
    }

    func editInExternalEditor(anchorPhotoID: UUID? = nil, app: ExternalEditorApp? = nil, launchApp: Bool = true) {
        Task { [weak self] in
            _ = await self?.performEditInExternalEditor(anchorPhotoID: anchorPhotoID, app: app, launchApp: launchApp)
        }
    }

    func promptAndChooseExternalEditor(anchorPhotoID: UUID? = nil) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.prompt = L10n.tr("选择编辑器")
        if panel.runModal() == .OK, let appURL = panel.url {
            let chosen = ExternalEditorStore.registerCustomEditor(appURL)
            externalEditorVersion &+= 1
            if anchorPhotoID != nil || current != nil {
                editInExternalEditor(anchorPhotoID: anchorPhotoID, app: chosen, launchApp: true)
            } else {
                status = L10n.tr("已设置默认外部编辑器：") + chosen.name
            }
        }
    }

    @discardableResult
    func performEditInExternalEditor(
        anchorPhotoID: UUID? = nil,
        app: ExternalEditorApp? = nil,
        launchApp: Bool = true
    ) async -> URL? {
        guard !jobRunning, !syncRunning else { return nil }
        guard cropSession == nil else {
            status = L10n.tr("请先完成或取消当前裁剪，再发送到外部编辑器")
            return nil
        }
        if let anchorPhotoID {
            guard let idx = items.firstIndex(where: { $0.id == anchorPhotoID }),
                  currentIndex == idx || select(idx) else { return nil }
        }
        guard let item = current, anchorPhotoID == nil || item.id == anchorPhotoID else { return nil }
        guard let stamp = PhotoSourceStamp.capture(item.url), loadedSourceVersion == stamp else {
            status = L10n.tr("照片已变化，请刷新后重试。")
            return nil
        }
        if let block = Self.exportSidecarBlockReason(for: item.url, virtualCopyID: item.virtualCopyID, cameraModel: item.cameraModel) {
            workflowError = block
            status = L10n.tr("无法发送到外部编辑器：") + block
            return nil
        }
        guard saveCurrent() else { return nil }

        let targetApp = app ?? ExternalEditorStore.preferredEditor()
        if launchApp && targetApp == nil {
            promptAndChooseExternalEditor(anchorPhotoID: item.id)
            return nil
        }
        if let targetApp {
            ExternalEditorStore.setPreferredEditor(targetApp)
            externalEditorVersion &+= 1
        }

        let stdSource = item.url.standardizedFileURL
        // 如果当前就是已追踪的外部编辑副本且无任何调色参数改动，直接重新唤起外部编辑器
        if !item.isVirtualCopy,
           trackedExternalEditFiles[stdSource] != nil,
           params == EditParams() {
            if launchApp, let targetApp {
                let appName = targetApp.name
                ExternalEditorEngine.openFile(stdSource, in: targetApp.appURL) { [weak self] error in
                    Task { @MainActor in
                        if let error {
                            self?.workflowError = error.localizedDescription
                        } else {
                            self?.status = "\(L10n.tr("已在外部编辑器中打开")) \(appName)：\(stdSource.lastPathComponent)"
                        }
                    }
                }
            }
            return stdSource
        }

        let sourceDir = item.url.deletingLastPathComponent()
        let onReadOnly = isURLOnCameraCardOrReadOnly(sourceDir)
        let targetDir = onReadOnly ? ExportPaths.defaultDir : sourceDir
        guard requireWritableDestination(targetDir) else { return nil }

        let decodeParams = params
        let cachedSource = source
        let copyName = item.virtualCopyName
        let colorSpace = ExternalEditorStore.colorSpace()
        let useCamSpace = shouldUseCameraSpace(for: decodeParams)
        let cancellation = WorkspaceCancellation()
        jobCancellation = cancellation
        exportRunning = true
        status = L10n.tr("正在导出 16-bit TIFF 供外部编辑…")

        let result: Result<URL, Error> = await Task.detached(priority: .userInitiated) {
            autoreleasepool {
                defer { MetalEngine.shared.clearTexturePool() }
                let ciSource: CIImage
                if let cachedSource {
                    ciSource = cachedSource
                } else if let decoded = Engine.decode(
                    stdSource,
                    rawEmbeddedLensCorrection: decodeParams.rawEmbeddedLensCorrection,
                    rawDecoderMode: decodeParams.rawDecoderMode,
                    libRawHighlightMode: decodeParams.libRawHighlightMode,
                    useCameraSpace: useCamSpace,
                    sceneLinear: decodeParams.colorScience == .sceneOpenDRT,
                    neutralTone: decodeParams.lrCompatibleTone,
                    shouldCancel: { cancellation.cancelled }
                ) {
                    ciSource = decoded
                } else {
                    return .failure(Engine.ExportError.writeFailed("无法解码原图以导出外部编辑副本"))
                }
                do {
                    let outURL = try ExternalEditorEngine.exportRoundTripTIFF(
                        source: ciSource,
                        params: decodeParams,
                        sourceURL: stdSource,
                        virtualCopyName: copyName,
                        targetDirectory: targetDir,
                        colorSpace: colorSpace,
                        expectedSource: stamp,
                        shouldCancel: { cancellation.cancelled }
                    )
                    return .success(outURL)
                } catch {
                    return .failure(error)
                }
            }
        }.value

        exportRunning = false
        jobCancellation = nil

        switch result {
        case .failure(let error):
            if !(error is CancellationError) {
                workflowError = error.localizedDescription
                status = L10n.tr("导出外部编辑副本失败：") + error.localizedDescription
            }
            return nil

        case .success(let outURL):
            let stdOut = outURL.standardizedFileURL
            trackExternalEditFile(stdOut)
            if isURLInCurrentFolderScope(stdOut) {
                await showDeliveredFiles([stdOut])
                let outKey = Self.canonicalPathKey(stdOut)
                if current?.id == item.id,
                   let newIdx = items.firstIndex(where: { Self.canonicalPathKey($0.url) == outKey && !$0.isVirtualCopy }) {
                    _ = select(newIdx)
                }
            }
            let appName = targetApp?.name ?? L10n.tr("外部编辑器")
            if launchApp, let targetApp {
                ExternalEditorEngine.openFile(stdOut, in: targetApp.appURL) { [weak self] error in
                    Task { @MainActor in
                        if let error {
                            self?.workflowError = error.localizedDescription
                        } else if onReadOnly {
                            self?.status = "\(L10n.tr("原目录只读，副本已保存至默认导出目录并在外部编辑器打开"))：\(stdOut.lastPathComponent)"
                        } else {
                            self?.status = String(format: L10n.tr("已在 %1$@ 中打开 %2$@，保存后切回 Phos 自动刷新"), appName, stdOut.lastPathComponent)
                        }
                    }
                }
            } else {
                status = onReadOnly
                    ? "\(L10n.tr("原目录只读，已生成外部编辑副本"))：\(stdOut.lastPathComponent)"
                    : "\(L10n.tr("已生成外部编辑副本"))：\(stdOut.lastPathComponent)"
            }
            return stdOut
        }
    }

    @discardableResult
    func refreshTrackedExternalEdits(change: (url: URL, stamp: PhotoSourceStamp)? = nil) -> [URL] {
        guard !trackedExternalEditFiles.isEmpty else { return [] }
        var refreshed: [URL] = []
        for (url, previous) in trackedExternalEditFiles {
            if let change, change.url != url { continue }
            // Do not drop a watch during an atomic replace, or accept a partial write.
            guard let stamp = PhotoSourceStamp.capture(url), stamp != previous,
                  change == nil || change?.stamp == stamp,
                  let input = CGImageSourceCreateWithURL(url as CFURL, nil),
                  CGImageSourceGetStatus(input) == .statusComplete,
                  CGImageSourceCopyPropertiesAtIndex(input, 0, nil) != nil,
                  PhotoSourceStamp.capture(url) == stamp else { continue }
            trackedExternalEditFiles[url] = stamp
            refreshed.append(url)

            reloadVerifiedSource(url, stamp: stamp)
        }
        if !refreshed.isEmpty {
            let names = refreshed.prefix(3).map(\.lastPathComponent).joined(separator: "、")
            let suffix = refreshed.count > 3 ? " +\(refreshed.count - 3)" : ""
            status = "\(L10n.tr("已同步外部编辑器修改"))：\(names)\(suffix)"
        }
        return refreshed
    }

    /// Only after a settled external save, a controlled rename or a fresh receipt digest check.
    /// Never change the version on a previously decoded image or queued frame.
    private func reloadVerifiedSource(_ url: URL, stamp: PhotoSourceStamp) {
        let affectedRows = indices(forSource: url)
        for path in Set(affectedRows.map { items[$0].url } + [url]) {
            sourceCache[path] = nil
            fastCullCache[path] = nil
            thumbnails.invalidate(url: path)
            pendingThumbUpdates[path] = nil
        }
        let affectedIDs = affectedRows.map { items[$0].id }
        invalidatePreviewCache(for: affectedIDs)
        for id in affectedIDs { multiViewFrames[id] = nil }

        if !affectedRows.isEmpty {
            var updated = items
            let entry = CardDirectoryScanner.probeSingleFile(url: url)
            let meta = entry.map { Self.lightweightPhotoHeader(entry: $0, volumeReadOnly: false) }
            for row in affectedRows {
                if let meta {
                    updated[row].fileSize = meta.fileSize
                    updated[row].pixelSize = meta.pixelSize
                }
                updated[row].thumb = nil
            }
            attachedThumbnailIDs.subtract(affectedIDs)
            thumbnailFailures.subtract(affectedIDs)
            publishThumbnailRows(updated)
            applyEffectiveThumbnailDemand()
        }

        if let cur = current, affectedIDs.contains(cur.id) {
            // A settled frame can match the edit fingerprint even after every
            // pixel on disk changed. Invalidate both it and in-flight old work.
            sourceQueue.invalidate()
            previewQueue.invalidate()
            beforeQueue.invalidate()
            deferredRawLoadTask?.cancel()
            pendingDeferredPhotoLoad = nil
            fastCullTask?.cancel()
            prefetchTask?.cancel()
            fastCullPrefetchTask?.cancel()
            autoToneRequestID = UUID()
            autoRunning = false
            source = nil
            previewFrame = nil
            beforeFrame = nil
            expectedBefore = nil
            fastCullPreview = nil
            loadedSourceVersion = stamp
            if !sidecarReadFailed && !previewWorkSuspended { submitSourceLoad(for: cur) }
        }
    }

    nonisolated private static func exportFrozenBatchItem(
        _ item: BatchExportFrozenItem,
        settings: ExportSettings,
        cancellation: WorkspaceCancellation,
        session: SequentialExportContext?,
        journal: BatchExportJournal, revision: UUID
    ) -> BatchExportItemOutcome.Status {
        autoreleasepool {
            let isCancelled: @Sendable () -> Bool = { cancellation.cancelled || Task.isCancelled }
            guard !isCancelled() else { return .cancelled }
            if let preFailure = item.preFailure {
                return .failed(reason: preFailure)
            }
            let url = item.sourceURL
            let dest = item.destinationURL
            let virtualCopyID = item.virtualCopyID
            let isHighMemoryExport = Engine.isHighMemoryExport(settings)
            defer {
                if isHighMemoryExport {
                    MetalEngine.shared.clearTexturePool()
                }
            }
            do {
                let verification = item.verification
                try verification.check(.planned, cancelled: isCancelled)
                let params: EditParams
                if let preResolved = item.preResolvedParams {
                    params = preResolved
                } else {
                    params = try SidecarStore.resolveExportParams(
                        for: url, virtualCopyID: virtualCopyID, cameraModel: item.cameraModel
                    )
                }
                if isCancelled() { return .cancelled }
                guard let src = ExportGeometry.batchSource(url, params: params, shouldCancel: isCancelled) else {
                    return isCancelled() ? .cancelled : .failed(reason: "无法解码")
                }
                if isCancelled() { return .cancelled }
                let exportContext = session?.context
                let renderedPair = Engine.renderForExport(
                    source: src,
                    params: params,
                    settings: settings,
                    exportContext: exportContext,
                    shouldCancel: isCancelled
                )
                if isCancelled() { return .cancelled }
                let rendered = renderedPair.primary
                let sdrBase = renderedPair.sdrBase
                let scratch = ExportStaging(parent: dest.deletingLastPathComponent(), revision: revision,
                                            id: item.id, fileExtension: settings.canonicalFileExtension)
                try scratch.create()
                defer { scratch.clean() }
                let staging = scratch.file
                do {
                    try verification.check(.beforeMetadata, cancelled: isCancelled)
                    try Engine.write(rendered, to: staging, settings: settings, sourceURL: url,
                                     sdrBaseImage: sdrBase, exportContext: exportContext, shouldCancel: isCancelled)
                } catch {
                    // Check capacity while ImageIO's scratch bytes still occupy the volume.
                    if BatchExportJournal.noSpace(error, at: scratch.directory) {
                        throw CocoaError(.fileWriteOutOfSpace)
                    }
                    throw error
                }
                try verification.check(.staged, cancelled: isCancelled)
                let bytes = try journal.prepareToCommit(staging, item: item, revision: revision, cancel: isCancelled)
                try verification.check(.commit, cancelled: isCancelled)
                // A file arriving after planning must never be replaced.
                try ExportCommit.create(staging, at: dest)
                return .succeeded(bytes: bytes)
            } catch is CancellationError {
                return .cancelled
            } catch {
                if BatchExportJournal.noSpace(error, at: dest.deletingLastPathComponent()) {
                    return .outOfSpace
                }
                return .failed(reason: error.localizedDescription)
            }
        }
    }

    // MARK: - 邻张静默预解码 / 选片轻量预览预热 / 虚拟副本 / XMP / 参考图 / 点颜色 / 修复污点
    private func prefetchFastCullNeighbors() {
        #if !PHOS_TESTING
        fastCullPrefetchTask?.cancel()
        fastCullPrefetchTask = nil
        guard !items.isEmpty, ProcessInfo.processInfo.systemUptime >= resumePrefetchAt else { return }
        let visible = visiblePhotoIndices
        guard !visible.isEmpty else { return }
        let pos = visibleOffset ?? 0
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
        let neighbors = targetURLs
        fastCullPrefetchTask = Task.detached(priority: .utility) { [weak self] in
            for url in neighbors {
                guard !Task.isCancelled else { return }
                guard let preview = Self.fastPreview(url) else { continue }
                await MainActor.run { [weak self] in
                    guard let self, !Task.isCancelled else { return }
                    self.fastCullCache[url] = preview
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
        guard ProcessInfo.processInfo.systemUptime >= resumePrefetchAt, !batchRunning, !exportRunning else { return }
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
        let cachedPreviews = Dictionary(uniqueKeysWithValues: unique.compactMap { entry in
            previewFrameCache[entry.id].map { (entry.id, ($0.version, $0.frame.key.paramsFingerprint)) }
        })
        let neighbors = unique
        prefetchTask = Task.detached(priority: .utility) { [weak self] in
            var reusable = cachedSnapshots
            for entry in neighbors {
                if Task.isCancelled { return }
                let u = entry.url
                guard let version = PhotoSourceStamp.capture(u) else { continue }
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
                if let hit = reusable[u], hit.version == version,
                   hit.rawLensCorrection == rawLens,
                   hit.rawDecoderMode == rawMode,
                   hit.libRawHighlightMode == hlMode,
                   hit.useCameraSpace == useCamSpace,
                   hit.sceneLinear == sceneLin,
                   hit.neutralTone == neutTone {
                    _ = Engine.materializedSource(hit.image, longEdge: longEdge, fullResolution: false,
                                                  shouldCancel: { Task.isCancelled })
                    resolvedCI = hit.image
                } else if let ci = Engine.decode(u, rawEmbeddedLensCorrection: rawLens, rawDecoderMode: rawMode,
                                                 libRawHighlightMode: hlMode, useCameraSpace: useCamSpace,
                                                 sceneLinear: sceneLin, neutralTone: neutTone,
                                                 shouldCancel: { Task.isCancelled }) {
                    if Task.isCancelled { return }
                    guard PhotoSourceStamp.capture(u) == version else { continue }
                    let sourceEntry = CachedSource(version: version, image: ci, rawLensCorrection: rawLens,
                                                   rawDecoderMode: rawMode, libRawHighlightMode: hlMode,
                                                   useCameraSpace: useCamSpace, sceneLinear: sceneLin,
                                                   neutralTone: neutTone)
                    reusable[u] = sourceEntry
                    await MainActor.run { [weak self] in
                        guard let self, !Task.isCancelled else { return }
                        self.sourceCache[u] = sourceEntry
                    }
                    if Task.isCancelled { return }
                    _ = Engine.materializedSource(ci, longEdge: longEdge, fullResolution: false,
                                                  shouldCancel: { Task.isCancelled })
                    resolvedCI = ci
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
                if let cached = cachedPreviews[entry.id], cached.0 == version, cached.1 == expectedFP { continue }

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
                guard PhotoSourceStamp.capture(u) == version else { continue }
                await MainActor.run { [weak self] in
                    guard let self, !Task.isCancelled else { return }
                    let previous = self.previewFrameCache[entry.id]
                    if previous?.version != version || previous?.frame.key.paramsFingerprint != expectedFP {
                        self.previewFrameCache[entry.id] = CachedPreviewEntry(
                            version: version, frame: built.edited,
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

    static func nextVirtualCopyName(existing: [VirtualCopy]) -> String {
        var maxNumber = 0
        var existingLower = Set<String>()
        for vc in existing {
            let trimmed = vc.name.trimmingCharacters(in: .whitespacesAndNewlines)
            existingLower.insert(trimmed.lowercased())
            if trimmed.hasPrefix("副本") {
                let tail = trimmed.dropFirst("副本".count).trimmingCharacters(in: .whitespaces)
                if let n = Int(tail), n > maxNumber {
                    maxNumber = n
                }
            }
        }
        var seq = max(maxNumber, existing.count) + 1
        while existingLower.contains("副本 \(seq)") {
            seq += 1
        }
        return "副本 \(seq)"
    }

    func createVirtualCopy() {
        guard requireWritableCurrent() else { return }
        guard let it = current, !sidecarReadFailed, !syncRunning else { return }
        parameterEdits.finishCurrent()
        guard cropSession == nil, saveCurrent() else { return }
        do {
            let (base, copy) = try SidecarStore.updating(for: it.url) { existing in
                var base = existing ?? Sidecar(
                    params: it.isVirtualCopy ? EditParams() : params,
                    rating: it.isVirtualCopy ? 0 : it.persistedRating,
                    picked: it.isVirtualCopy ? false : it.picked,
                    snapshots: snapshots,
                    colorLabel: it.isVirtualCopy ? .none : it.colorLabel,
                    rejected: it.isVirtualCopy ? false : it.rejected,
                    keywords: currentKeywords,
                    virtualCopies: currentVirtualCopies
                )
                let copyName = Self.nextVirtualCopyName(existing: base.virtualCopies)
                let copy = VirtualCopy(
                    name: copyName,
                    params: params,
                    rating: it.persistedRating,
                    picked: it.picked,
                    colorLabel: it.colorLabel,
                    rejected: it.rejected
                )
                base.virtualCopies.append(copy)
                return (base, (base, copy))
            }
            workMetrics.increment("sidecarWrite")
            currentVirtualCopies = base.virtualCopies
            virtualCopyParamsCache[VirtualCopyKey(it.url, copy.id)] = copy.params
            NotificationCenter.default.post(
                name: .phosSidecarDidSave,
                object: self,
                userInfo: [
                    "pathKey": Self.canonicalPathKey(it.url),
                    "copyID": NSNull(),
                    "sidecar": base
                ]
            )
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
              let idx = libraryLookup.byID[id],
              let vcID = items[idx].virtualCopyID else { return }
        let url = items[idx].url
        guard requireWritablePhotos([url]) else { return }
        do {
            let renamed: Sidecar? = try SidecarStore.transaction(for: url) { existing in
                guard var base = existing, let vIdx = base.virtualCopies.firstIndex(where: { $0.id == vcID }) else {
                    throw CocoaError(.fileReadNoSuchFile)
                }
                if base.virtualCopies.contains(where: { $0.id != vcID && $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                    return (nil, nil)
                }
                base.virtualCopies[vIdx].name = trimmed
                return (base, base)
            }
            guard let base = renamed else {
                workflowError = "同一原图下已存在同名虚拟副本「\(trimmed)」，请更换名称"
                return
            }
            workMetrics.increment("sidecarWrite")
            var row = items[idx]
            row.virtualCopyName = trimmed
            publishPhotoMetadata([idx: row])
            NotificationCenter.default.post(name: .phosSidecarDidSave, object: self,
                userInfo: ["pathKey": Self.canonicalPathKey(url), "copyID": vcID, "sidecar": base])
            if current?.url == url { currentVirtualCopies = base.virtualCopies }
            status = "已重命名虚拟副本：\(trimmed)"
        } catch {
            workflowError = "重命名虚拟副本失败：\(error.localizedDescription)"
        }
    }

    func setKeywords(_ list: [String]) {
        guard let it = current, !sidecarReadFailed, !syncRunning else { return }
        // I01：关键词同样不直接写回相机卡/只读卷。
        if isURLOnCameraCardOrReadOnly(it.url) {
            workflowError = "存储卡/只读目录为只读浏览：未写入关键词。请先「导入到本地」复制到本机文件夹后再编辑。"
            status = "未写入关键词：原卡只读，请先导入到本机"
            return
        }
        let clean = list.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        var seen = Set<String>()
        let unique = clean.filter { seen.insert($0).inserted }
        currentKeywords = unique
        var updates: [Int: PhotoItem] = [:]
        for index in indices(forSource: it.url) where items[index].keywords != unique {
            var row = items[index]
            row.keywords = unique
            updates[index] = row
        }
        publishPhotoMetadata(updates)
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

    func filterPersonWithMinRating(_ id: UUID, minRating: Int = 4) {
        filterPersonClusterID = id
        filterExactRatings.removeAll()
        filterRating = minRating
    }

    func refreshCachedPersonClusters(indexURL: URL? = nil) {
        let urls = items.map(\.url)
        guard !urls.isEmpty else {
            personClusters = []
            return
        }
        let cached = FaceClusterEngine.shared.cachedClusters(for: urls, indexURL: indexURL)
        personClusters = cached.clusters
        faceClusterThreshold = cached.threshold
    }

    func startFaceIndexing(forceRecluster: Bool = false, indexURL: URL? = nil) {
        let urls = Array(Set(items.filter { !$0.isVirtualCopy }.map(\.url)))
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        guard !urls.isEmpty else { return }
        faceIndexCancellation?.cancel()
        faceIndexTask?.cancel()
        let cancellation = WorkspaceCancellation()
        faceIndexCancellation = cancellation
        faceIndexGeneration &+= 1
        let gen = faceIndexGeneration
        faceIndexingRunning = true
        faceIndexingProgress = 0
        let chosenThreshold = faceClusterThreshold
        status = L10n.tr("正在识别人脸并聚类…")
        let progressOwner = AppProgressOwner(self)
        faceIndexTask = Task.detached(priority: .utility) { [weak self] in
            let clusters = FaceClusterEngine.shared.indexAndCluster(
                urls: urls,
                indexURL: indexURL,
                threshold: chosenThreshold,
                forceRecluster: forceRecluster,
                onProgress: { p in
                    Task { @MainActor in
                        guard let progressState = progressOwner.value, progressState.faceIndexGeneration == gen, !cancellation.cancelled else { return }
                        progressState.faceIndexingProgress = p
                    }
                },
                shouldCancel: { cancellation.cancelled || Task.isCancelled }
            )
            guard !cancellation.cancelled, !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, self.faceIndexGeneration == gen, !cancellation.cancelled, !Task.isCancelled else { return }
                self.faceIndexingRunning = false
                self.faceIndexingProgress = 1
                self.faceIndexCancellation = nil
                self.personClusters = clusters
                if let pid = self.filterPersonClusterID, !clusters.contains(where: { $0.id == pid }) {
                    self.filterPersonClusterID = nil
                }
                self.status = "已识别 \(clusters.count) 位人物"
                self.faceIndexTask = nil
            }
        }
    }

    func cancelFaceIndexing() {
        guard faceIndexingRunning || faceIndexTask != nil || faceIndexCancellation != nil else { return }
        faceIndexGeneration &+= 1
        faceIndexCancellation?.cancel()
        faceIndexCancellation = nil
        faceIndexTask?.cancel()
        faceIndexTask = nil
        faceIndexingRunning = false
        faceIndexingProgress = 0
        status = L10n.tr("已取消人物识别")
    }

    func renamePersonCluster(_ id: UUID, to name: String, indexURL: URL? = nil) {
        let updated = FaceClusterEngine.shared.renameCluster(id: id, to: name, indexURL: indexURL)
        let pathSet = Set(items.map { $0.url.standardizedFileURL.path })
        personClusters = updated.filter { !$0.photoPaths.isEmpty && !pathSet.isDisjoint(with: $0.photoPaths) }
    }

    func mergePersonCluster(_ sourceID: UUID, into targetID: UUID, indexURL: URL? = nil) {
        let updated = FaceClusterEngine.shared.mergeClusters(sourceID: sourceID, into: targetID, indexURL: indexURL)
        let pathSet = Set(items.map { $0.url.standardizedFileURL.path })
        personClusters = updated.filter { !$0.photoPaths.isEmpty && !pathSet.isDisjoint(with: $0.photoPaths) }
        if filterPersonClusterID == sourceID {
            filterPersonClusterID = targetID
        }
    }

    func removeFaceFromPersonCluster(_ faceID: String, clusterID: UUID, indexURL: URL? = nil) {
        let updated = FaceClusterEngine.shared.removeFace(faceID, from: clusterID, indexURL: indexURL)
        let pathSet = Set(items.map { $0.url.standardizedFileURL.path })
        personClusters = updated.filter { !$0.photoPaths.isEmpty && !pathSet.isDisjoint(with: $0.photoPaths) }
        if let pid = filterPersonClusterID, !personClusters.contains(where: { $0.id == pid }) {
            filterPersonClusterID = nil
        }
    }

    func setPersonClusterIgnored(_ id: UUID, ignored: Bool, indexURL: URL? = nil) {
        let updated = FaceClusterEngine.shared.setIgnored(id: id, ignored: ignored, indexURL: indexURL)
        let pathSet = Set(items.map { $0.url.standardizedFileURL.path })
        personClusters = updated.filter { !$0.photoPaths.isEmpty && !pathSet.isDisjoint(with: $0.photoPaths) }
        if ignored && filterPersonClusterID == id {
            filterPersonClusterID = nil
        }
    }

    func clearAllPhotoFilters() {
        filterClientSelection = false
        filterClientNoted = false
        filterRating = 0
        filterExactRatings.removeAll()
        filterPicked = false
        filterFlag = .all
        filterColorLabel = nil
        filterPersonClusterID = nil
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
        similarSearchGeneration &+= 1
        similarPhotoTargetID = nil
        similarPhotoOrder.removeAll()
        similarSortWasActive = false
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
        activeTargetPhotos.map(\.id)
    }

    func batchSetRating(_ rating: Int, ids: [UUID]) {
        submitMetadata(.rate(min(5, max(0, rating)), toggle: false), ids: ids, title: "批量评分")
    }
    func batchSetPicked(_ picked: Bool, ids: [UUID]) {
        submitMetadata(.pick(picked), ids: ids, title: "批量设置精选")
    }
    func batchSetRejected(_ rejected: Bool, ids: [UUID]) {
        submitMetadata(.reject(rejected), ids: ids, title: "批量设置淘汰")
    }
    func batchSetColorLabel(_ label: ColorLabel, ids: [UUID]) {
        submitMetadata(.label(label, toggle: false), ids: ids, title: "批量设置色标")
    }
    @discardableResult
    func batchAddKeyword(_ keyword: String, ids: [UUID]) -> Bool {
        let word = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty else { return false }
        return submitMetadata(.keyword(word, adding: true), ids: ids, title: "添加关键词")
    }
    @discardableResult
    func batchRemoveKeyword(_ keyword: String, ids: [UUID]) -> Bool {
        submitMetadata(.keyword(keyword, adding: false), ids: ids, title: "移除关键词")
    }

    @discardableResult
    func trashPhotos(ids: [UUID]) -> Int {
        guard !jobRunning, !ids.isEmpty, saveCurrent() else { return 0 }
        let idSet = Set(ids)
        var targetURLs: [URL] = []
        var virtualCopyCount = 0
        var seen = Set<String>()
        for it in items where idSet.contains(it.id) {
            if it.isVirtualCopy { virtualCopyCount += 1; continue }
            let p = it.url.standardizedFileURL.path
            if seen.insert(p).inserted { targetURLs.append(it.url) }
        }
        guard !targetURLs.isEmpty else { return 0 }

        guard requireWritablePhotos(targetURLs) else { return 0 }
        var report = PhotoTrashEngine.execute(urls: targetURLs) { url in
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        }
        report.skippedVirtualCopies = virtualCopyCount

        if let currentURL = current?.url,
           report.trashedOriginals.contains(where: { $0.standardizedFileURL.path == currentURL.standardizedFileURL.path }) {
            parameterEdits.invalidate()
        }
        for url in report.trashedOriginals { sourceCache[url] = nil }
        let trashedPaths = Set(report.trashedOriginals.map { $0.standardizedFileURL.path })
        if !trashedPaths.isEmpty {
            let removedIDs = Set(items.filter { trashedPaths.contains($0.url.standardizedFileURL.path) }.map(\.id))
            removeLibraryItems(removedIDs)
        }
        lastTrashReport = report
        status = report.headline
        if report.needsAttention {
            // 累计的逐文件结果（原片失败 / 旁档遗留 / 共享旁档保留）一次性呈现，不再被最后一条错误覆盖。
            workflowError = report.checklist
        }
        return report.trashedOriginals.count
    }

    private func batchRenameFolderKey(_ directory: URL) -> String {
        let resolved = directory.standardizedFileURL.resolvingSymlinksInPath()
        let sensitive = (try? resolved.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
            .volumeSupportsCaseSensitiveNames) == true
        return sensitive ? resolved.path : resolved.path.lowercased()
    }

    /// An app-initiated rename changes ctime, even when no bytes change.
    /// Verify the open photo BEFORE the move as well as its identity after it.
    /// Customer proofs stay bound to their original paths across both steps.
    private func validateOpenPhotoBeforeRename(_ sources: [URL]) throws {
        guard let loaded = loadedExportSource,
              sources.contains(where: { $0.standardizedFileURL == loaded.url.standardizedFileURL }) else { return }
        guard let stamp = loaded.stamp, PhotoSourceStamp.capture(loaded.url) == stamp else {
            throw loaded.failure
        }
    }

    @discardableResult
    func applyBatchRename(rows: [BatchRenamePreviewRow]) -> Bool {
        guard !jobRunning, cropSession == nil else { return false }
        // I01：相机卡 / 只读卷不写盘。先于 saveCurrent / flush 拦截，不改任何文件。
        if isCurrentFolderOnCameraCard || hasProtectedPhotos(rows.lazy.map(\.sourceURL))
            || hasProtectedPhotos(rows.lazy.map(\.destinationURL)) {
            workflowError = "存储卡目录仅只读浏览，未执行改名。请先导入到本机文件夹再改名。"
            status = "存储卡目录仅只读浏览，未执行改名"
            return false
        }
        parameterNudge.flushPendingCommit()
        let finish = finishPendingPhotoEdit; finishPendingPhotoEdit = nil; pendingPhotoEditID = nil; finish?()
        guard saveCurrent() else { return false }

        let actionable = rows.filter { $0.sourceURL.standardizedFileURL.path != $0.destinationURL.standardizedFileURL.path }
        guard !actionable.isEmpty else {
            status = "没有会更名的文件"
            return false
        }

        do {
            try validateOpenPhotoBeforeRename(actionable.map(\.sourceURL))
            let receipt = try BatchRenameEngine.execute(rows: rows)
            guard !receipt.imageMoves.isEmpty else {
                status = "没有会更名的文件"
                return false
            }
            applyRenameMapping(receipt.imageMoves)
            lastBatchRenameReceipt = receipt
            if let dir = receipt.folderURL {
                batchRenameReceiptsByFolder[batchRenameFolderKey(dir)] = receipt
            }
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
        // 仅当收据涉及的照片在相机卡/只读卷时才拦截；正常本机撤销不受影响。
        if hasProtectedPhotos(receipt.imageMoves.lazy.map(\.from))
            || hasProtectedPhotos(receipt.imageMoves.lazy.map(\.to)) {
            workflowError = "存储卡目录仅只读浏览，未执行撤销。请先导入到本机文件夹再操作。"
            status = "存储卡目录仅只读浏览，未执行撤销"
            return false
        }
        guard saveCurrent() else { return false }
        do {
            try validateOpenPhotoBeforeRename(receipt.imageMoves.map(\.to))
            try BatchRenameEngine.undo(receipt: receipt)
            let reverseMoves = receipt.imageMoves.map { BatchRenameMove(from: $0.to, to: $0.from) }
            applyRenameMapping(reverseMoves)
            if let dir = receipt.folderURL {
                batchRenameReceiptsByFolder.removeValue(forKey: batchRenameFolderKey(dir))
            }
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
                thumbnails.invalidate(url: url)
                pendingThumbUpdates[url] = nil
            }
        }
        let currentRenamed = current.map { map[$0.url.standardizedFileURL.path] != nil } ?? false
        var rekeyed: [VirtualCopyKey: EditParams] = [:]
        for (key, value) in virtualCopyParamsCache {
            rekeyed[VirtualCopyKey(map[key.url.standardizedFileURL.path] ?? key.url, key.id)] = value
        }
        virtualCopyParamsCache = rekeyed
        var renamed = items
        for i in items.indices {
            if let nextURL = map[items[i].url.standardizedFileURL.path] {
                copyThumbnails.cancel(items[i].id)
                renamed[i] = PhotoItem(
                    id: items[i].id, url: nextURL, rating: items[i].rating, picked: items[i].picked,
                    colorLabel: items[i].colorLabel, rejected: items[i].rejected,
                    virtualCopyID: items[i].virtualCopyID, virtualCopyName: items[i].virtualCopyName,
                    keywords: items[i].keywords, cameraModel: items[i].cameraModel, cameraSerial: items[i].cameraSerial, lensModel: items[i].lensModel,
                    pixelSize: items[i].pixelSize, captureDate: items[i].captureDate, captureDay: items[i].captureDay,
                    fileSize: items[i].fileSize, fileFormat: items[i].fileFormat, focalLength: items[i].focalLength,
                    aperture: items[i].aperture, iso: items[i].iso, thumb: items[i].thumb, cameraProtected: items[i].cameraProtected,
                    ratingIsDisplayFill: items[i].ratingIsDisplayFill, hasEdits: items[i].hasEdits
                )
            }
        }
        items = renamed
        scheduleThumbnailDemand()
        pendingXMPWrites = Set(pendingXMPWrites.map { map[$0.standardizedFileURL.path] ?? $0 })
        if let url = referencePhotoURL, let renamed = map[url.standardizedFileURL.path] {
            referencePhotoURL = renamed
        }
        if currentRenamed, let item = current {
            guard let loaded = loadedExportSource else { _ = select(currentIndex); return }
            guard let prior = loaded.stamp, let stamp = PhotoSourceStamp.capture(item.url),
                  stamp.identity == prior.identity else {
                workflowError = loaded.failure.detail
                return
            }
            // Reload from the new path, even when the old CIImage is still
            // alive. A lazy RAW or metadata read must never reopen the old URL.
            reloadVerifiedSource(item.url, stamp: stamp)
        }
    }

    var isCurrentFolderOnCameraCard: Bool {
        guard let folder else { return false }
        return isURLOnCameraCardOrReadOnly(folder)
    }

    func isURLOnCameraCardOrReadOnly(_ url: URL) -> Bool {
        CameraCardDetector.protectsLocation(url, cards: detectedCameraCards)
    }

    /// UI only. Actual mutations recheck the destination, including after a disk is remounted.
    var isSourceProtected: Bool {
        let photo = current?.url
        if let cache = sourceProtectionCache, cache.folder == folder, cache.photo == photo {
            return cache.locked
        }
        let locked = isCurrentFolderOnCameraCard || photo.map(isURLOnCameraCardOrReadOnly) == true
        sourceProtectionCache = (folder, photo, locked)
        return locked
    }

    var editingLocked: Bool { sidecarReadFailed || isSourceProtected }
    var protectedSourceHint: String {
        L10n.tr("存储卡或只读卷仅供浏览，请先导入本机再编辑。")
    }

    func hasProtectedPhotos<S: Sequence>(_ photos: S) -> Bool where S.Element == URL {
        // Ratings and XMP can target thousands of images in the same directory.
        // Their sidecars are written to the parent, not through the image itself.
        var visited: Set<URL> = []
        for url in photos {
            let parent = url.deletingLastPathComponent()
            if visited.insert(parent).inserted && isURLOnCameraCardOrReadOnly(parent) { return true }
        }
        return false
    }

    func requireWritablePhotos<S: Sequence>(_ photos: S) -> Bool where S.Element == URL {
        if PhotoDropRegistry.movingSourceKeys.isEmpty {
            guard !hasProtectedPhotos(photos) else {
                status = protectedSourceHint
                return false
            }
            return true
        }
        let checked = Array(photos)
        if checked.contains(where: PhotoDropRegistry.isMoving) {
            status = L10n.tr("照片正在移动，请稍后重试。")
            return false
        }
        guard !hasProtectedPhotos(checked) else {
            status = protectedSourceHint
            return false
        }
        return true
    }

    func requireWritableCurrent(recoveringSidecar: Bool = false) -> Bool {
        guard let url = current?.url else { return true }
        if PhotoDropRegistry.isMoving(url) {
            status = L10n.tr("照片正在移动，请稍后重试。")
            return false
        }
        if sidecarReadFailed && !recoveringSidecar {
            status = L10n.tr("旁档损坏只读，请先备份恢复后再调整")
            return false
        }
        guard !isURLOnCameraCardOrReadOnly(url) && !isURLOnCameraCardOrReadOnly(url.deletingLastPathComponent()) else {
            status = protectedSourceHint
            return false
        }
        return true
    }

    func requireWritableDestination(_ destination: URL) -> Bool {
        guard !isURLOnCameraCardOrReadOnly(destination) else {
            let hint = L10n.tr("目标位于存储卡或只读卷，请选择本机可写文件夹。")
            status = hint
            workflowError = hint
            return false
        }
        return true
    }

    var visibleRejectedIDs: [UUID] {
        visiblePhotoIndices.compactMap { index in
            let it = items[index]
            return it.rejected && !it.isVirtualCopy ? it.id : nil
        }
    }

    func removeLibraryItems(_ ids: Set<UUID>, prefer: UUID? = nil) {
        guard !ids.isEmpty else { return }
        let oldIndex = currentIndex, oldID = current?.id
        invalidatePreviewCache(for: Array(ids))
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
        if let id = comparePrimaryID, ids.contains(id) { comparePrimaryID = nil }
        if let id = similarPhotoTargetID, ids.contains(id) { clearSimilarFilter() }
        for id in ids {
            previewFrameCache[id] = nil; multiViewFrames[id] = nil
            if multiViewFailedIDs.contains(id) { multiViewFailedIDs.remove(id) }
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
            sourceSize = .zero; previewing = false; history.reset()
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
            includeSidecars: includeSidecars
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
            includeSidecars: includeSidecars
        )
    }

    // MARK: - NEW-01 拖放：显式负载入口（起拖时定范围；投放时只处理本次拖入对象）

    private final class DropOnceBox: @unchecked Sendable {
        private let lock = NSLock()
        private var fired = false
        func fire(_ body: @escaping () -> Void) {
            lock.lock(); if fired { lock.unlock(); return }; fired = true; lock.unlock(); body()
        }
    }

    /// 起拖时确定范围：锚点在可见勾选中才带整组（可见勾选），否则只带锚点。
    /// 单文件 URL 永远是**实际拖起的那一张**（A+B 从 B 起拖 → URL 指 B）。
    func makePhotoDragProvider(anchorID: UUID) -> NSItemProvider {
        let targets = contextTargetPhotos(forAnchor: anchorID)
        let anchorItem = targets.first(where: { $0.id == anchorID }) ?? targets.first
        let draggedItems = targets.map { t in
            PhotoDropItem(id: t.id, path: t.url.standardizedFileURL.path,
                          virtualCopyID: t.virtualCopyID,
                          fileIdentity: t.isVirtualCopy ? nil : Self.dropFileIdentity(t.url))
        }
        let roots = detectedCameraCards.flatMap { [$0.volumeURL.standardizedFileURL.path, $0.scanRootURL.standardizedFileURL.path] }
        let payload = PhotoDropPayload(token: UUID(), sourceWindow: dropSourceWindowIdentity,
                                       items: draggedItems, protectedRoots: roots)
        PhotoDropRegistry.issue(payload)
        let data = (try? JSONEncoder().encode(payload)) ?? Data()
        let anchorURL = anchorItem?.url
        let provider: NSItemProvider
        if let anchorURL { provider = NSItemProvider(object: anchorURL as NSURL) }
        else { provider = NSItemProvider() }
        provider.registerDataRepresentation(forTypeIdentifier: PhotoDropPayload.typeIdentifier, visibility: .ownProcess) { completion in
            completion(data, nil)
            return nil
        }
        return provider
    }

    /// A file provider is allowed to finish after timeout/cancel. Resolve the
    /// continuation exactly once, including when it never calls back at all.
    private static func readDrop<Value: Sendable>(
        timeout: Double, cancellation: WorkspaceCancellation,
        request: (@escaping @Sendable (Value?) -> Void) -> Progress?
    ) async -> Value? {
        let id = UUID()
        defer { cancellation.removeCallback(id) }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                let once = DropOnceBox()
                let progress = request { value in once.fire { cont.resume(returning: value) } }
                let stop: @Sendable () -> Void = {
                    once.fire {
                        cont.resume(returning: nil)
                        progress?.cancel()
                    }
                }
                cancellation.onCancel(id, perform: stop)
                DispatchQueue.global().asyncAfter(deadline: .now() + max(0.05, timeout), execute: stop)
            }
        } onCancel: { cancellation.cancel() }
    }

    private func loadPhotoDropPayload(from provider: NSItemProvider, timeout: Double,
                                      cancellation: WorkspaceCancellation) async -> PhotoDropPayload? {
        await Self.readDrop(timeout: timeout, cancellation: cancellation) { finish in
            provider.loadDataRepresentation(forTypeIdentifier: PhotoDropPayload.typeIdentifier) { data, _ in
                finish(data.flatMap { try? JSONDecoder().decode(PhotoDropPayload.self, from: $0) })
            }
        }
    }

    private static func loadDroppedFileURL(from provider: NSItemProvider, timeout: Double,
                                           cancellation: WorkspaceCancellation) async -> URL? {
        await readDrop(timeout: timeout, cancellation: cancellation) { finish in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let data = item as? Data { finish(URL(dataRepresentation: data, relativeTo: nil)) }
                else if let url = item as? URL { finish(url) }
                else if let string = item as? String { finish(URL(string: string)) }
                else { finish(nil) }
            }
            return nil
        }
    }

    /// 卡片根路径 → 临时 CameraCardVolume（只用于把源窗口已识别的只读根交给引擎做保护判断）。
    private static func dropCardVolumes(for roots: [String]) -> [CameraCardVolume] {
        roots.map { r in
            let u = URL(fileURLWithPath: r)
            return CameraCardVolume(volumeURL: u, scanRootURL: u, name: "拖放来源只读根", brandHint: nil,
                                    isRemovable: true, isReadOnly: true, totalBytes: 0, availableBytes: 0, hasDCIM: true)
        }
    }

    private static func dropPath(_ url: URL, isUnder roots: [String]) -> Bool {
        guard !roots.isEmpty else { return false }
        let keys = AppState.droppedPathKeys(url)
        for r in roots {
            let rk = AppState.droppedPathKeys(URL(fileURLWithPath: r))
            if rk.contains(where: { root in keys.contains { $0 == root || $0.hasPrefix(root + "/") } }) { return true }
        }
        return false
    }

    // All move entry points must finish the edits in the window that owns them.
    // Ask for every decision first: cancelling another window must not commit the first one.
    private func prepareForMove(keys: Set<String>, entries: [OrganizeFileEntry],
                                destination: OrganizeDirectoryIdentity,
                                cancellation: WorkspaceCancellation? = nil) -> Bool {
        let states = PhotoDropRegistry.liveStates()
        let affected = states.compactMap { st -> (AppState, PhotoItem)? in
            guard let item = st.current, !Self.droppedPathKeys(item.url).isDisjoint(with: keys) else { return nil }
            return (st, item)
        }
        func stop(_ message: String) -> Bool {
            status = message
            workflowError = message
            return false
        }
        func snapshotIsValid() -> Bool {
            cancellation?.cancelled != true && !Task.isCancelled && destination.stillMatches
                && affected.allSatisfy { $0.0.current?.id == $0.1.id }
                && entries.allSatisfy { entry in
                    guard let expected = entry.expectedIdentity else { return true }
                    return OrganizeDirectoryIdentity.fileID(entry.url) == expected
                }
        }
        enum Decision { case apply, suspend, retry }
        var choices: [(AppState, Decision)] = []
        let changed = L10n.tr("照片或目标位置已改变，已取消移动。请重新选择。")
        for st in states where st.metadataWriting || st.syncRunning || st.backgroundBatchRunning {
            guard st !== self else { continue }
            if st.items.contains(where: { !Self.droppedPathKeys($0.url).isDisjoint(with: keys) }) {
                return stop(L10n.tr("另一窗口正在处理这些照片，请稍后再试。"))
            }
        }
        for (st, item) in affected where st.cropSession != nil || st.saveFailurePending != nil {
            let name = st.hostWindow?.title ?? L10n.tr("未命名窗口")
            let cancelled = String(format: L10n.tr("窗口「%@」的「%@」有未处理的修改，已取消移动。"), name, item.displayName)
            if let decide = Self.dropPendingEditConfirmationHandler {
                guard decide(st, item.url) else { return stop(cancelled) }
                guard snapshotIsValid() else { return stop(changed) }
                continue
            }
            guard let window = st.hostWindow, window.isVisible else { return stop(cancelled) }
            let hasFailure = st.saveFailurePending != nil
            if !hasFailure && !st.hasDirtyCropDraft {
                choices.append((st, .suspend))
                continue
            }
            let alert = NSAlert()
            alert.messageText = String(format: L10n.tr("移动「%@」之前"), item.url.lastPathComponent)
            let reason = hasFailure
                ? L10n.tr("编辑记录保存失败。请重试保存，或取消移动并保留当前修改。")
                : L10n.tr("有未应用的裁剪。可以先应用，也可以暂存草稿，移动后在原窗口打开新位置即可恢复。")
            alert.informativeText = name + "\n" + reason
            alert.addButton(withTitle: L10n.tr(hasFailure ? "重试保存" : "应用裁剪"))
            if !hasFailure { alert.addButton(withTitle: L10n.tr("暂存裁剪草稿")) }
            alert.addButton(withTitle: L10n.tr("取消移动")).keyEquivalent = "\u{1b}"
            switch alert.runModal() {
            case .alertFirstButtonReturn: choices.append((st, hasFailure ? .retry : .apply))
            case .alertSecondButtonReturn where !hasFailure: choices.append((st, .suspend))
            default: return stop(cancelled)
            }
        }
        guard snapshotIsValid() else { return stop(changed) }
        for (st, decision) in choices {
            switch decision {
            case .apply: st.finishCrop()
            case .retry:
                guard st.retrySaveCurrent() else { return stop(st.workflowError ?? L10n.tr("保存失败，已取消移动。")) }
            case .suspend:
                st.suspendActiveCropDraftIfDirty()
                st.cancelCrop()
            }
        }
        for (st, item) in affected {
            let error = String(format: L10n.tr("「%@」的修改尚未保存，已取消移动。"), item.url.lastPathComponent)
            guard st.cropSession == nil, st.saveFailurePending == nil else { return stop(error) }
            st.parameterNudge.flushPendingCommit()
            st.parameterEdits.finishCurrent()
            guard st.saveFailurePending == nil, st.parameterEdits.token == nil,
                  !st.parameterNudge.hasPendingCommit, st.saveCurrent(),
                  st.sidecarReadFailed || st.sidecarFingerprint() == st.savedSidecarFingerprint
            else { return stop(error) }
        }
        return snapshotIsValid() || stop(changed)
    }

    private func applyFileMoves(_ pairs: [(from: URL, to: URL)]) {
        guard !pairs.isEmpty else { return }
        var targets: [String: URL] = [:]
        for pair in pairs {
            for key in Self.droppedPathKeys(pair.from) { targets[key] = pair.to }
        }
        for st in PhotoDropRegistry.liveStates() {
            var removed = Set<UUID>()
            for item in st.items {
                guard let newURL = Self.droppedPathKeys(item.url).compactMap({ targets[$0] }).first else { continue }
                let newID = PhotoItem.stableID(for: newURL, virtualCopyID: item.virtualCopyID)
                if let draft = st.suspendedCropDrafts.removeValue(forKey: item.id) {
                    st.suspendedCropDrafts[newID] = draft
                }
                st.sourceCache[item.url] = nil
                st.thumbnails.invalidate(url: item.url)
                removed.insert(item.id)
            }
            if !removed.isEmpty { st.removeLibraryItems(removed) }
        }
    }

    /// Add only the delivered files. Reloading the whole folder would discard a different
    /// photo's active crop, edits, reference image or selection.
    private func showDeliveredFiles(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        let views = PhotoDropRegistry.liveStates().filter { $0.folder != nil && $0.activeCardDateDay == nil }
        guard !views.isEmpty else { return }
        var seen = Set<URL>()
        let destinations = urls.filter { url in
            seen.insert(url).inserted && views.contains { $0.isURLInCurrentFolderScope(url) }
        }
        guard !destinations.isEmpty else { return }
        let photos = await Task.detached(priority: .userInitiated) {
            destinations.compactMap { url -> (PhotoItem, [VirtualCopy])? in
                guard let entry = CardDirectoryScanner.probeSingleFile(url: url) else { return nil }
                let meta = Self.lightweightPhotoHeader(entry: entry, volumeReadOnly: false)
                let sc = (try? SidecarStore.read(for: url)) ?? XMPSidecar.read(for: url)?.toSidecar(cameraModel: meta.camera)
                let item = PhotoItem(
                    id: PhotoItem.stableID(for: url), url: url,
                    rating: sc?.rating ?? meta.embeddedRating, picked: sc?.picked ?? meta.embeddedPicked,
                    colorLabel: sc?.colorLabel ?? meta.embeddedColorLabel, rejected: sc?.rejected ?? meta.embeddedRejected,
                    keywords: sc?.keywords ?? [], cameraModel: meta.camera, cameraSerial: meta.cameraSerial,
                    lensModel: meta.lens, pixelSize: meta.pixelSize, captureDate: meta.captureDate,
                    captureDay: meta.captureDay, fileSize: meta.fileSize, fileFormat: meta.fileFormat,
                    focalLength: meta.focalLength, aperture: meta.aperture, iso: meta.iso, cameraProtected: meta.cameraProtected,
                    hasEdits: sc.map { $0.params != EditParams() } ?? false
                )
                return (item, sc?.virtualCopies ?? [])
            }
        }.value
        for st in views where !st.folderLoading && st.activeCardDateDay == nil {
            var existing = Set(st.items.map(\.id))
            var additions: [PhotoItem] = []
            for (item, copies) in photos where st.isURLInCurrentFolderScope(item.url) && existing.insert(item.id).inserted {
                additions.append(item)
                for copy in copies {
                    additions.append(item.virtualItem(copy))
                    st.virtualCopyParamsCache[VirtualCopyKey(item.url, copy.id)] = copy.params
                }
            }
            guard !additions.isEmpty else { continue }
            let wasEmpty = st.items.isEmpty
            st.items.append(contentsOf: additions)
            if wasEmpty {
                st.currentIndex = -1
                _ = st.select(0)
            }
        }
    }

    /// 文件夹侧栏拖放的唯一生产入口：读本次 providers（内部负载优先，否则外部 file URL），
    /// 只处理实际拖入的对象；不使用接收窗口的当前选择/勾选作回退。
    @discardableResult
    func handleFolderDrop(providers: [NSItemProvider], to targetFolder: URL, moveIfLocal: Bool) async -> OrganizeFilesResult? {
        guard !providers.isEmpty else { return nil }
        guard !photoDropInFlight else {
            status = "拖入未处理：上一次拖入仍在读取或整理中。"
            workflowError = status
            return nil
        }
        guard !jobRunning else {
            status = "拖入未处理：当前有任务正在进行，请完成或取消后再拖入。"
            workflowError = status
            return nil
        }
        workflowError = nil
        let taskToken = UUID()
        let cancellation = WorkspaceCancellation()
        dropTaskToken = taskToken
        dropCancellation = cancellation
        jobCancellation = cancellation
        photoDropInFlight = true
        defer {
            if dropTaskToken == taskToken {
                photoDropInFlight = false
                dropTaskToken = nil
                dropCancellation = nil
                if jobCancellation === cancellation { jobCancellation = nil }
            }
        }
        let startFolderKey = folder.map { Self.canonicalPathKey($0) }
        status = L10n.tr("正在读取拖入的照片…")
        let startScan = folderScanGeneration
        let startTargetIdentity = OrganizeDirectoryIdentity(targetFolder)
        let timeout = Self.dropProviderTimeoutSeconds

        var payloads: [PhotoDropPayload] = []
        var externalURLs: [URL] = []
        var unreadableProviders = 0
        for provider in providers {
            if cancellation.cancelled || dropTaskToken != taskToken { break }
            if provider.hasItemConformingToTypeIdentifier(PhotoDropPayload.typeIdentifier) {
                if let payload = await loadPhotoDropPayload(from: provider, timeout: timeout, cancellation: cancellation) { payloads.append(payload) }
                else { unreadableProviders += 1 }
                continue
            }
            if let url = await Self.loadDroppedFileURL(from: provider, timeout: timeout, cancellation: cancellation) { externalURLs.append(url) }
            else { unreadableProviders += 1 }
        }
        if cancellation.cancelled || dropTaskToken != taskToken {
            status = "已取消拖入：未写入任何文件。"
            workflowError = status
            return nil
        }

        var entries: [OrganizeFileEntry] = []
        var seen = Set<String>()
        var excludedVirtual = 0
        var notes: [String] = []
        var externalCount = 0
        var payloadRoots: [String] = []
        var acceptedPayloads: [PhotoDropPayload] = []

        for payload in payloads {
            if PhotoDropRegistry.isConsumed(payload) {
                notes.append("该次拖拽已处理过，已忽略重复投放。")
                continue
            }
            guard PhotoDropRegistry.validates(payload) else {
                notes.append("内部拖放负载已失效，请重新拖动。")
                continue
            }
            payloadRoots.append(contentsOf: payload.protectedRoots)
            // 先整包验证原片身份（dev:ino:size:regular）：路径被换文件/换成目录/已消失 → 整包拒绝。
            var payloadValid = true
            for it in payload.items where it.virtualCopyID == nil {
                let url = URL(fileURLWithPath: it.path)
                guard let recorded = it.fileIdentity, let now = Self.dropFileIdentity(url), recorded == now else {
                    payloadValid = false; break
                }
            }
            guard payloadValid else {
                notes.append("原片已在起拖后发生变化或被替换，无法确认是拖起的那一张，未处理。")
                continue
            }
            for it in payload.items {
                if it.virtualCopyID != nil { excludedVirtual += 1; continue }
                let url = URL(fileURLWithPath: it.path)
                let key = Self.canonicalPathKey(url)
                guard seen.insert(key).inserted else { continue }
                // The sidebar always uses flat grouping. No per-file search in the receiving library.
                entries.append(OrganizeFileEntry(url: url, rating: 0, focalLength: nil, lensModel: "", expectedIdentity: it.fileIdentity))
            }
            acceptedPayloads.append(payload)
        }

        for raw in externalURLs {
            guard raw.isFileURL else {
                notes.append(L10n.tr("仅支持拖入本地照片文件。"))
                continue
            }
            let url = raw.standardizedFileURL
            let key = Self.canonicalPathKey(url)
            if seen.contains(key) { continue }
            var isDir: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
            if exists && isDir.boolValue {
                notes.append("「\(url.lastPathComponent)」是文件夹：侧栏只整理照片，请拖到画布打开文件夹。"); continue
            }
            guard exists else {
                notes.append("「\(url.lastPathComponent)」：路径不存在或没有访问权限，未处理。"); continue
            }
            guard url.isFileURL, Engine.browseSet.contains(url.pathExtension.lowercased()) else {
                notes.append("「\(url.lastPathComponent)」：不支持的文件类型（支持 JPG / PNG / HEIC / TIFF / RAW 等），未处理。"); continue
            }
            guard FileManager.default.isReadableFile(atPath: url.path),
                  let identity = Self.dropFileIdentity(url) else {
                notes.append("「\(url.lastPathComponent)」：无法读取，未处理。"); continue
            }
            seen.insert(key)
            externalCount += 1
            entries.append(OrganizeFileEntry(url: url, rating: 0, focalLength: nil, lensModel: "", expectedIdentity: identity))
        }
        if unreadableProviders > 0 {
            notes.append("有 \(unreadableProviders) 个拖入项无法读取（含读取超时 \(Int(timeout)) 秒），未处理。")
        }

        guard !entries.isEmpty else {
            if excludedVirtual > 0, notes.isEmpty {
                status = "未处理：拖入的是 \(excludedVirtual) 个虚拟副本（虚拟副本不参与整理，请拖入主片或原片）。"
                workflowError = status
            } else {
                status = "拖入未处理：没有可整理的有效照片。"
                workflowError = (notes.isEmpty ? ["拖入的内容不是受支持的照片。"] : notes).joined(separator: "\n")
            }
            return nil
        }

        // 迟到/取消复核：读取 provider 期间若被取消、目录已切换、目标身份已变 → 不写盘。
        if cancellation.cancelled || dropTaskToken != taskToken {
            status = "已取消拖入：未写入任何文件。"
            workflowError = status
            return nil
        }
        let folderNow = folder.map { Self.canonicalPathKey($0) }
        if folderNow != startFolderKey || startScan != folderScanGeneration {
            status = "已取消拖入：目录已切换，未写入任何文件。"
            workflowError = status
            return nil
        }
        if !startTargetIdentity.stillMatches {
            status = "已取消拖入：目标位置已改变，请重新拖入。"
            workflowError = status
            return nil
        }

        let effectiveCards = detectedCameraCards + Self.dropCardVolumes(for: payloadRoots)
        let anyProtected = hasProtectedPhotos(entries.lazy.map(\.url)) || entries.contains { Self.dropPath($0.url, isUnder: payloadRoots) }
        let requestedOp: OrganizeOperationKind = moveIfLocal ? .move : .copy
        var effectiveOp: OrganizeOperationKind = (requestedOp == .move && anyProtected) ? .copy : requestedOp
        if requestedOp == .move && anyProtected {
            notes.append("源位于存储卡/只读位置：已改为仅复制，未改动原文件。")
        }
        if effectiveOp == .move && externalCount > 0 {
            // 外部来源要能证明「本地、非只读、父目录可写」才移动；否则降级复制并说明。
            let externalUnsafe = entries.contains { e in
                let vals = try? e.url.resourceValues(forKeys: [.volumeIsLocalKey, .volumeIsReadOnlyKey])
                let local = vals?.volumeIsLocal == true
                let readOnly = vals?.volumeIsReadOnly != false
                let writable = FileManager.default.isWritableFile(atPath: e.url.deletingLastPathComponent().path)
                return !(local && !readOnly && writable)
            }
            if externalUnsafe {
                effectiveOp = .copy
                notes.append("外部来源的本地性/可移动性无法确认：已改为仅复制，未改动原文件。")
            }
        }
        if isURLOnCameraCardOrReadOnly(targetFolder) || Self.dropPath(targetFolder, isUnder: payloadRoots) {
            workflowError = "整理目标位于存储卡或只读卷（\(targetFolder.path)），未写入任何文件。请改选本机可写文件夹作为目标。"
            status = "未整理：目标为只读/相机卡，请改选本机目录"
            return nil
        }

        let result = await runDroppedOrganize(entries: entries, to: targetFolder, operation: effectiveOp,
                                              cards: effectiveCards, cancellation: cancellation,
                                              expectedDirectory: startTargetIdentity, payloads: acceptedPayloads)
        if excludedVirtual > 0 {
            status += "；已排除 \(excludedVirtual) 个虚拟副本（不参与整理）"
        }
        if !notes.isEmpty {
            let noteText = notes.joined(separator: "\n")
            workflowError = (workflowError.map { $0 + "\n" + noteText } ?? noteText)
        }
        return result
    }

    /// Shared execution for the sidebar, the organize sheet and the copy command.
    @discardableResult
    func runDroppedOrganize(entries original: [OrganizeFileEntry], to destination: URL, operation: OrganizeOperationKind,
                            cards: [CameraCardVolume] = [], cancellation passedCancellation: WorkspaceCancellation? = nil,
                            grouping: OrganizeGroupingPolicy = .flat, conflictPolicy: OrganizeConflictPolicy = .autoNumber,
                            includeSidecars: Bool = true, containmentRoot: URL? = nil,
                            expectedDirectory: OrganizeDirectoryIdentity? = nil,
                            payloads: [PhotoDropPayload] = []) async -> OrganizeFilesResult? {
        guard !original.isEmpty else { return nil }
        let pinned = expectedDirectory ?? OrganizeDirectoryIdentity(destination)
        guard pinned.stillMatches else {
            status = L10n.tr("目标位置已改变，请重新选择文件夹。")
            workflowError = status
            return nil
        }
        if CameraCardDetector.protectsLocation(destination, cards: cards) || isURLOnCameraCardOrReadOnly(destination) {
            workflowError = "整理目标位于存储卡或只读卷（\(destination.path)），未写入任何文件。请改选本机可写文件夹作为目标。"
            status = "未整理：目标为只读/相机卡，请改选本机目录"
            return nil
        }
        let cancellation = passedCancellation ?? WorkspaceCancellation()
        guard !cancellation.cancelled else { return nil }
        let effectiveOp: OrganizeOperationKind = operation == .move && hasProtectedPhotos(original.lazy.map(\.url)) ? .copy : operation
        let sourceKeys = Set(original.flatMap { Self.droppedPathKeys($0.url) })
        guard PhotoDropRegistry.activeSourceKeys.isDisjoint(with: sourceKeys) else {
            status = "拖入未处理：这些照片正在被另一窗口整理，请稍候再试。"
            workflowError = status
            return nil
        }
        PhotoDropRegistry.activeSourceKeys.formUnion(sourceKeys)
        jobCancellation = cancellation
        batchMetadataCancellation = cancellation
        backgroundBatchRunning = true
        syncProgress = 0
        status = L10n.tr("正在核对文件和目标位置…")
        defer {
            PhotoDropRegistry.activeSourceKeys.subtract(sourceKeys)
            PhotoDropRegistry.movingSourceKeys.subtract(sourceKeys)
            if jobCancellation === cancellation { jobCancellation = nil }
            if batchMetadataCancellation === cancellation { batchMetadataCancellation = nil }
            backgroundBatchRunning = false
        }
        let (entries, plan) = await Task.detached(priority: .userInitiated) {
            let entries = original.map { source in
                var entry = source
                if entry.expectedIdentity == nil {
                    entry.expectedIdentity = OrganizeDirectoryIdentity.fileID(entry.url) ?? ""
                }
                return entry
            }
            return (entries, OrganizeFilesEngine.plan(
                entries: entries, to: destination, grouping: grouping, operation: effectiveOp,
                conflictPolicy: conflictPolicy, includeSidecars: includeSidecars, cards: cards,
                shouldCancel: { cancellation.cancelled }, containmentRoot: containmentRoot
            ))
        }.value
        guard !cancellation.cancelled, !Task.isCancelled else {
            status = L10n.tr(effectiveOp == .copy ? "已取消文件复制，未写入任何文件。" : "已取消文件移动，未写入任何文件。")
            return OrganizeFilesResult(wasCancelled: true)
        }
        if plan.total > 0 && plan.processable == 0 {
            status = plan.nothingToOrganizeMessage
            if plan.skippedExisting > 0 { return OrganizeFilesResult(skipped: plan.skipped) }
            workflowError = status
            return nil
        }
        if effectiveOp == .move {
            guard prepareForMove(keys: sourceKeys, entries: entries, destination: pinned,
                                 cancellation: cancellation) else { return nil }
            PhotoDropRegistry.movingSourceKeys.formUnion(sourceKeys)
        } else if let cur = current, !Self.droppedPathKeys(cur.url).isDisjoint(with: sourceKeys) {
            guard saveCurrent() else { return nil }
        }
        for payload in payloads { PhotoDropRegistry.consume(payload) }
        let opTitle = effectiveOp == .copy ? "复制" : "移动"
        status = "正在\(opTitle) \(entries.count) 张文件…"
        #if PHOS_APP_TESTING
        let probe = testOrganizeProgress
        #endif
        let progressOwner = AppProgressOwner(self)
        let outcome: Result<OrganizeFilesResult, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let res = try OrganizeFilesEngine.executeGrouped(
                    entries: entries, to: destination, grouping: grouping, operation: effectiveOp,
                    conflictPolicy: conflictPolicy, includeSidecars: includeSidecars, unlockReadOnlyCopies: true,
                    cards: cards, containmentRoot: containmentRoot, expectedDirectory: pinned,
                    shouldCancel: { cancellation.cancelled || Task.isCancelled },
                    onProgress: { done, total in
                        Task { @MainActor in
                            guard progressOwner.value?.jobCancellation === cancellation, !cancellation.cancelled else { return }
                            progressOwner.value?.syncProgress = Double(done) / Double(max(1, total))
                            progressOwner.value?.status = "正在\(opTitle) \(done)/\(total) 张…"
                        }
                        #if PHOS_APP_TESTING
                        probe?(done)
                        #endif
                    }
                )
                return .success(res)
            } catch {
                return .failure(error)
            }
        }.value
        switch outcome {
        case .success(let res):
            applyFileMoves(res.movedURLPairs)
            await showDeliveredFiles(res.deliveredURLs)
            let autoNote = res.autoIncludedSidecarCount > 0 ? "；已自动随照片带上 \(res.autoIncludedSidecarCount) 份调整旁档" : ""
            if res.wasCancelled {
                status = "已取消文件\(opTitle)：已完成 \(res.succeeded) 张，跳过 \(res.skipped) 张，失败 \(res.failed.count) 张\(autoNote)"
            } else {
                status = "已\(opTitle) \(res.succeeded) 张（跳过 \(res.skipped) 张，失败 \(res.failed.count) 张）\(autoNote)"
            }
            if !res.failed.isEmpty {
                workflowError = "部分文件\(opTitle)失败（\(res.failed.count)）：\n" + res.failed.prefix(20).map { "\($0.url.lastPathComponent)：\($0.reason)" }.joined(separator: "\n")
            }
            return res
        case .failure(let error):
            workflowError = "文件整理失败：\(error.localizedDescription)"
            status = "文件整理失败"
            return nil
        }
    }

    private func runOrganizeEntries(
        entries: [OrganizeFileEntry],
        to destination: URL,
        grouping: OrganizeGroupingPolicy,
        operation: OrganizeOperationKind,
        conflictPolicy: OrganizeConflictPolicy,
        includeSidecars: Bool
    ) -> OrganizeFilesResult? {
        guard !jobRunning, cropSession == nil, !entries.isEmpty else { return nil }
        // I01：整理时绝不把文件写回/移动到相机卡或只读卷；目标在卡内直接拒绝并说明写入位置。
        if isURLOnCameraCardOrReadOnly(destination) {
            workflowError = "整理目标位于存储卡或只读卷（\(destination.path)），未写入任何文件。请改选本机可写文件夹作为目标。"
            status = "未整理：目标为只读/相机卡，请改选本机目录"
            return nil
        }
        guard saveCurrent() else { return nil }
        let anyOnCard = hasProtectedPhotos(entries.lazy.map(\.url))
        // 原卡上的「移动」一律降级为「仅复制」（无论来自哪个整理入口），不改原卡。
        let effectiveOp: OrganizeOperationKind = (operation == .move && anyOnCard) ? .copy : operation
        let plan = OrganizeFilesEngine.plan(
            entries: entries, to: destination, grouping: grouping,
            operation: effectiveOp, conflictPolicy: conflictPolicy, includeSidecars: includeSidecars
        )
        if plan.total > 0 && plan.processable == 0 {
            status = plan.nothingToOrganizeMessage
            if plan.skippedExisting > 0 { return OrganizeFilesResult(skipped: plan.skipped) }
            workflowError = status
            return nil
        }
        let keys = Set(entries.flatMap { Self.droppedPathKeys($0.url) })
        guard keys.isDisjoint(with: PhotoDropRegistry.activeSourceKeys) else { return nil }
        let pinned = OrganizeDirectoryIdentity(destination)
        let confirmed = entries.map { item -> OrganizeFileEntry in
            var entry = item
            entry.expectedIdentity = OrganizeDirectoryIdentity.fileID(entry.url) ?? ""
            return entry
        }
        if effectiveOp == .move, !prepareForMove(keys: keys, entries: confirmed, destination: pinned) { return nil }
        do {
            let res = try OrganizeFilesEngine.executeGrouped(
                entries: confirmed,
                to: destination,
                grouping: grouping,
                operation: effectiveOp,
                conflictPolicy: conflictPolicy,
                includeSidecars: includeSidecars,
                unlockReadOnlyCopies: true, cards: detectedCameraCards, expectedDirectory: pinned
            )
            applyFileMoves(res.movedURLPairs)
            let copyNote = anyOnCard ? "；原卡只读，仅复制到本机目标，不改动原卡" : ""
            let autoNote = res.autoIncludedSidecarCount > 0 ? "；已自动随照片带上 \(res.autoIncludedSidecarCount) 份调整旁档" : ""
            status = effectiveOp == .copy
                ? "已复制 \(res.succeeded) 张（跳过 \(res.skipped) 张，失败 \(res.failed.count) 张）\(copyNote)"
                : "已移动 \(res.succeeded) 张（跳过 \(res.skipped) 张，失败 \(res.failed.count) 张）\(autoNote)"
            if !res.failed.isEmpty {
                workflowError = "部分文件整理失败（\(res.failed.count)）：\n" + res.failed.prefix(20).map { "\($0.url.lastPathComponent)：\($0.reason)" }.joined(separator: "\n")
            }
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
        #if PHOS_APP_TESTING
        if let cards = testCameraCards {
            detectedCameraCards = cards
            syncCardDateIndices(for: cards, preload: false)
            return
        }
        #endif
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
            suppressSubfolderRescan = true
            folder = nil
            includeSubfolders = true
            suppressSubfolderRescan = false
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
        if !preferLatestDate, activeCardDateDay == nil, includeSubfolders,
           folder?.standardizedFileURL == card.scanRootURL.standardizedFileURL,
           !items.isEmpty { return }
        if preferLatestDate,
           let idx = cardDateIndices[card.id],
           idx.dateFolders.count > 1,
           let latest = idx.dateFolders.first {
            openCameraCardDate(card, day: latest.day)
            return
        }
        if !includeSubfolders {
            suppressSubfolderRescan = true
            folder = nil
            includeSubfolders = true
            suppressSubfolderRescan = false
        }
        openFolder(card.scanRootURL)
    }

    var activeBrowsingCameraCard: CameraCardVolume? {
        guard let cur = folder?.standardizedFileURL.path else { return nil }
        return detectedCameraCards.first { card in
            let root = card.scanRootURL.standardizedFileURL.path
            let vol = card.volumeURL.standardizedFileURL.path
            return cur == root || cur == vol || cur.hasPrefix(vol + "/")
        }
    }

    /// I09/I15：选片区导入目标的统一口径：优先已勾选的非虚拟照片；无勾选时取当前视图（筛选后）内的非虚拟照片。
    /// 左栏、顶部横幅、顶栏卡名/导入按钮必须共用此口径与禁用条件。
    var cardImportBrowseSelection: [PhotoItem] {
        let selected = visibleSelectedPhotos.filter { !$0.isVirtualCopy }
        return !selected.isEmpty ? selected : visiblePhotos.filter { !$0.isVirtualCopy }
    }

    var cardImportBrowseTargetCount: Int { cardImportBrowseSelection.count }

    /// 用户是否明确勾选了照片（决定按钮写「导入所选 n 张」还是「导入当前视图 n 张」）。
    var cardImportBrowseHasExplicitSelection: Bool {
        !visibleSelectedPhotos.filter { !$0.isVirtualCopy }.isEmpty
    }

    var canUseCardImport: Bool {
        !jobRunning && !syncRunning && !folderLoading && !metadataWriting && !cropMode &&
            (activeBrowsingCameraCard == nil || cardImportBrowseTargetCount > 0)
    }

    var cardImportMenuTitle: String {
        guard let card = activeBrowsingCameraCard else { return L10n.tr("从存储卡导入…") }
        let action = cardImportBrowseHasExplicitSelection ? "导入所选" : (hasActivePhotoFilter ? "导入当前筛选" : "导入当前视图")
        return "\(L10n.tr(action)) \(cardImportBrowseTargetCount) \(L10n.tr("张")) · \(card.name)…"
    }

    /// The keyboard shortcut, File menu and in-window menu use the same card and selection.
    func requestCardImport() {
        guard canUseCardImport else { return }
        if let card = activeBrowsingCameraCard {
            openCardImportForCurrentBrowse(card: card)
        } else {
            openCardImport()
        }
    }

    func openCardImport(source: URL? = nil, initialDay: String? = nil) {
        refreshCameraCardsAsync()
        // 显式换来源（按日期整卡扫描/其他入口）：作废进行中的浏览带入读取，旧结果不得覆盖。
        cancelCardImportBrowseMetadataLoad()
        activeCardImportPreselectedCandidates = nil
        activeCardImportSource = source ?? (detectedCameraCards.count == 1 ? detectedCameraCards.first?.scanRootURL : nil)
        activeCardImportDay = initialDay
        showCardImport = true
    }

    /// 从选片区把当前已多选（或筛选/全部）的照片直接带入导入确认面板。
    /// I10/I14：浏览区 `items` 的星级含展示用组星，保护/精选/色标不能互相冒充；这里从磁盘原始元数据
    /// （旁档 / 内嵌 / 机内保护锁）重建导入候选，绝不使用展示组状态。用户已落盘的手工修改（旁档）属于原值；
    /// 确认页的配对联动再从这些原值重算，与按日期扫描入口完全同套策略。
    /// §2.2：作废进行中的「选片区 → 导入确认」原始元数据读取（切源 / 换选 / 换目录 / 关闭时）。
    func cancelCardImportBrowseMetadataLoad() {
        cardImportBrowseMetadataCancellation?.cancel()
        cardImportBrowseMetadataCancellation = nil
        cardImportBrowseMetadataTask?.cancel()
        cardImportBrowseMetadataTask = nil
        cardImportBrowseMetadataToken = nil
    }

    /// 后台读取本次选择快照的磁盘原始元数据（不读 items 的展示星级，失败不补位）。
    nonisolated private static func readBrowseImportMetadata(
        snapshot: [BrowseImportSnapshot],
        cancellation: WorkspaceCancellation?
    ) -> BrowseImportReadResult {
        let fm = FileManager.default
        var mapped: [CardImportCandidate] = []
        var missing: [String] = []
        var unreadable: [String] = []
        for entry in snapshot {
            if cancellation?.cancelled == true || Task.isCancelled {
                return BrowseImportReadResult(candidates: [], missing: [], unreadable: [], cancelled: true)
            }
            autoreleasepool {
                let std = entry.url.standardizedFileURL
                guard fm.fileExists(atPath: std.path) else { missing.append(std.lastPathComponent); return }
                guard fm.isReadableFile(atPath: std.path) else { unreadable.append(std.lastPathComponent); return }
                guard let raw = CardImportEngine.rawBrowseCandidate(for: std) else {
                    unreadable.append(std.lastPathComponent); return
                }
                let fmt = entry.fileFormat.isEmpty
                    ? CardImportEngine.categorizedFormat(for: std)
                    : entry.fileFormat
                let day = entry.captureDay.isEmpty
                    ? (entry.captureDate.map { FastExifDateParser.dayString(from: $0) } ?? "未归档日期")
                    : entry.captureDay
                mapped.append(CardImportCandidate(
                    url: entry.url,
                    fileName: entry.url.lastPathComponent,
                    fileSize: entry.fileSize,
                    fileFormat: fmt,
                    captureDate: entry.captureDate,
                    captureDay: day,
                    cameraModel: entry.cameraModel,
                    rating: raw.rating,
                    rejected: raw.rejected,
                    colorLabel: raw.colorLabel,
                    isCameraProtected: raw.isCameraProtected,
                    picked: raw.picked,
                    scannedIdentity: raw.scannedIdentity
                ))
            }
        }
        return BrowseImportReadResult(candidates: mapped, missing: missing, unreadable: unreadable, cancelled: false)
    }

    private func applyCardImportBrowseResult(_ result: BrowseImportReadResult, card: CameraCardVolume, token: UUID) {
        // 切换来源/重新带入后 token 已换：旧读取一律丢弃。
        guard cardImportBrowseMetadataToken == token, !result.cancelled else { return }
        activeCardImportSource = card.scanRootURL
        activeCardImportDay = nil
        // I09：非 nil 表示用户在选片区明确指定的范围；0 张也保持非 nil（空数组），
        // 导入面板据此只显示 0 张，绝不回退为「整卡按日期扫描并自动勾选最新一天」。
        activeCardImportPreselectedCandidates = result.candidates
        let excluded = result.missing + result.unreadable
        if excluded.isEmpty {
            status = "已带入 \(result.candidates.count) 张照片到导入确认"
        } else {
            func listed(_ names: [String]) -> String {
                names.prefix(10).joined(separator: "、") + (names.count > 10 ? "…" : "")
            }
            var parts: [String] = []
            if !result.missing.isEmpty { parts.append("文件已不存在：" + listed(result.missing)) }
            if !result.unreadable.isEmpty { parts.append("无法读取原始元数据：" + listed(result.unreadable)) }
            let msg = "有 \(excluded.count) 张照片未能带入导入确认，已排除（不会以界面推算的星级/标记替代）：\n"
                + parts.joined(separator: "\n")
            workflowError = msg
            status = "已带入 \(result.candidates.count) 张；\(excluded.count) 张缺失或读取失败，已排除"
        }
        showCardImport = true
    }

    /// 从选片区把当前已多选（或筛选/全部）的照片直接带入导入确认面板。
    /// I10/I14：浏览区 `items` 的星级含展示用组星，保护/精选/色标不能互相冒充；这里从磁盘原始元数据
    /// （旁档 / 内嵌 / 机内保护锁）重建导入候选，绝不使用展示组状态。用户已落盘的手工修改（旁档）属于原值；
    /// 确认页的配对联动再从这些原值重算，与按日期扫描入口完全同套策略。
    /// §2.2：小选择（≤32 张）同步读、即时出确认页；较大选择在后台读本次选择快照，主线程不阻塞，
    /// 切源/换选/换目录/关闭面板时按 token + cancellation 丢弃旧结果。缺失或读取失败项被排除并提示。
    func openCardImportForCurrentBrowse(card: CameraCardVolume) {
        var snapshot: [BrowseImportSnapshot] = []
        var seenPaths = Set<String>()
        let sourceItems = cardImportBrowseSelection
        for item in sourceItems {
            let std = item.url.standardizedFileURL
            guard seenPaths.insert(std.path).inserted else { continue }
            snapshot.append(BrowseImportSnapshot(
                url: item.url,
                fileSize: item.fileSize,
                fileFormat: item.fileFormat,
                captureDate: item.captureDate,
                captureDay: item.captureDay,
                cameraModel: item.cameraModel
            ))
        }
        // 本次带入是一份新的选择快照：先作废旧读取。
        cancelCardImportBrowseMetadataLoad()
        let token = UUID()
        cardImportBrowseMetadataToken = token
        if snapshot.count <= Self.cardImportBrowseSyncReadLimit {
            let result = Self.readBrowseImportMetadata(snapshot: snapshot, cancellation: nil)
            applyCardImportBrowseResult(result, card: card, token: token)
            return
        }
        let cancellation = WorkspaceCancellation()
        cardImportBrowseMetadataCancellation = cancellation
        status = "正在读取所选照片的原始元数据… \(snapshot.count) 张"
        cardImportBrowseMetadataTask = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Self.readBrowseImportMetadata(snapshot: snapshot, cancellation: cancellation)
            }.value
            guard let self, self.cardImportBrowseMetadataToken == token, !Task.isCancelled else { return }
            self.cardImportBrowseMetadataTask = nil
            self.cardImportBrowseMetadataCancellation = nil
            self.applyCardImportBrowseResult(result, card: card, token: token)
        }
    }

    @discardableResult
    func ejectCameraCard(_ card: CameraCardVolume) -> Bool {
        #if PHOS_APP_TESTING
        if let testEject { return testEject(card) }
        #endif
        guard saveCurrent() else { return false }
        do {
            try CameraCardDetector.eject(volumeURL: card.volumeURL)
            refreshCameraCardsAsync()
            status = "已安全推出存储卡：\(card.name)"
            return true
        } catch {
            workflowError = "安全推出存储卡失败：\(error.localizedDescription)"
            status = "推出存储卡失败，卡仍挂载：\(card.name)"
            return false
        }
    }

    func importXMP(from url: URL? = nil) {
        guard let it = current, !sidecarReadFailed, !syncRunning else { return }
        guard cropSession == nil else {
            status = "请先完成或取消当前裁剪后再读取 XMP 旁档"
            return
        }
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
        let beforeMeta = currentMetadataHistoryState()
        if let beforeMeta {
            history.seedCurrentMetadataIfNeeded(beforeMeta)
        }
        if meta.hasRatingAttr {
            items[currentIndex].rating = meta.rating
            items[currentIndex].ratingIsDisplayFill = false
            items[currentIndex].rejected = meta.rejected
            if meta.rejected {
                items[currentIndex].picked = false
            } else if !meta.hasGoodAttr && meta.rating >= 4 {
                items[currentIndex].picked = true
            }
        }
        if meta.hasGoodAttr {
            items[currentIndex].picked = items[currentIndex].rejected ? false : meta.picked
        }
        if meta.hasLabelAttr {
            items[currentIndex].colorLabel = meta.label
        }
        if meta.hasKeywordsAttr {
            let targetKey = Self.canonicalPathKey(it.url)
            currentKeywords = meta.keywords
            for i in items.indices where Self.canonicalPathKey(items[i].url) == targetKey {
                items[i].keywords = meta.keywords
            }
        }
        if meta.hasEdits {
            var next = meta.mergedParams(onto: params, cameraModel: it.cameraModel)
            let isRaw = Engine.rawSet.contains(it.url.pathExtension.lowercased())
            if isRaw && meta.isLRPreset && next.adobeLook.isEmpty && next.cameraProfileName.isEmpty
                && !meta.includedFields.contains(PresetFieldKey.look) {
                next.adobeLook = AdobeLookSpec(name: "Adobe Color", uuid: "B952C231111CD8E0ECCF14B86BAA7077", amount: 1.0, supportsAmount: true)
            }
            commit(next, label: L10n.tr("导入 XMP"))
        } else {
            let ok = saveCurrent()
            if ok, let afterMeta = currentMetadataHistoryState() {
                history.push(params, metadata: afterMeta, autoTone: currentAutoToneHistoryState(), label: L10n.tr("导入 XMP"))
            }
        }
        guard saveFailurePending?.photoID != it.id else { return }
        if let missingLook = meta.unresolvedLookName {
            status = "已导入 XMP（缺少外部 Look「\(missingLook)」）：\(sourceDesc)"
        } else {
            status = "已导入 XMP：\(sourceDesc)"
        }
    }

    func ensureMultiViewFrame(for item: PhotoItem) {
        if item.id == current?.id { return }
        if multiViewFrames[item.id] != nil || multiViewLoadingIDs.contains(item.id) { return }
        if multiViewFailedIDs.contains(item.id) { multiViewFailedIDs.remove(item.id) }
        multiViewLoadingIDs.insert(item.id)
        multiViewPendingQueue.append(item)
        pumpNextMultiViewFrame()
    }

    private func pumpNextMultiViewFrame() {
        guard multiViewWorker == nil, !multiViewPendingQueue.isEmpty else { return }
        let item = multiViewPendingQueue.removeFirst()
        let gen = multiViewGeneration
        let targetID = item.id
        let url = item.url
        let vcID = item.virtualCopyID
        let camModel = item.cameraModel
        multiViewWorker = Task { [weak self] in
            let frame: PreviewFrame? = await Task.detached(priority: .utility) {
                if Task.isCancelled { return nil }
                return autoreleasepool {
                    let sidecar = SidecarStore.load(for: url) ?? XMPSidecar.read(for: url)?.toSidecar(cameraModel: camModel)
                    let rp: EditParams
                    if let vcID, let vc = sidecar?.virtualCopies.first(where: { $0.id == vcID }) {
                        rp = vc.params
                    } else {
                        rp = sidecar?.params ?? EditParams()
                    }
                    let useCamSpace = rp.rawDecoderMode == .libRaw && LibRawEngine.shared.isAvailable
                        && (DCPProfileEngine.loadProfile(id: rp.cameraProfileName)?.hasCameraMatrix == true)
                    guard !Task.isCancelled,
                          let src = Engine.decode(url, rawEmbeddedLensCorrection: rp.rawEmbeddedLensCorrection,
                                                  rawDecoderMode: rp.rawDecoderMode,
                                                  libRawHighlightMode: rp.libRawHighlightMode,
                                                  useCameraSpace: useCamSpace,
                                                  sceneLinear: rp.colorScience == .sceneOpenDRT,
                                                  neutralTone: rp.lrCompatibleTone) else {
                        return nil
                    }
                    let req = PreviewRequest(
                        photoID: targetID, revision: 0, purpose: .edited, fingerprintSuffix: "",
                        source: src, params: rp, url: url,
                        fullResolution: false, isInteractiveDraft: false, cropMode: false,
                        longEdge: 1400, overlayMask: nil, split: false, fallbackImage: nil,
                        deferHeavyNeuralOps: true
                    )
                    return Self.makePreview(req, shouldCancel: { Task.isCancelled })?.edited
                }
            }.value
            await MainActor.run { [weak self] in
                guard let self else { return }
                guard self.multiViewGeneration == gen else { return }
                self.multiViewWorker = nil
                self.multiViewLoadingIDs.remove(targetID)
                if let frame {
                    if self.multiViewFailedIDs.contains(targetID) {
                        self.multiViewFailedIDs.remove(targetID)
                    }
                    self.multiViewFrames[targetID] = frame
                    self.multiViewOrder.removeAll { $0 == targetID }
                    self.multiViewOrder.append(targetID)
                    while self.multiViewOrder.count > 8 {
                        let drop = self.multiViewOrder.removeFirst()
                        self.multiViewFrames.removeValue(forKey: drop)
                    }
                } else if !Task.isCancelled {
                    self.multiViewFailedIDs.insert(targetID)
                }
                self.pumpNextMultiViewFrame()
            }
        }
    }

    func confirmLeaveCurrentPhotoInUI(on window: NSWindow?) -> Bool {
        guard let cur = current, let window, window.isVisible else { return true }
        if hasDirtyCropDraft {
            let alert = NSAlert()
            alert.messageText = L10n.tr("当前有未应用的裁剪修改")
            alert.informativeText = L10n.tr("切走照片前是否先应用当前裁剪？选择「放弃修改」也会暂存本次草稿，返回该照片时可恢复。")
            alert.addButton(withTitle: L10n.tr("应用裁剪并切换"))
            alert.addButton(withTitle: L10n.tr("放弃修改并切换"))
            alert.addButton(withTitle: L10n.tr("留在此照片"))
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                finishCrop()
            case .alertSecondButtonReturn:
                break
            default:
                return false
            }
        }
        // Keep an existing failure for the retry/discard prompt below. A new
        // failure may instead be a transient move with no discardable draft.
        let canLeave = saveFailurePending?.photoID == cur.id || flushDeferredSave()
        if let pending = saveFailurePending, pending.photoID == cur.id {
            let alert = NSAlert()
            alert.messageText = L10n.tr("当前照片保存失败")
            alert.informativeText = L10n.tr("当前照片存在尚未写入磁盘的调整。默认建议先「重试保存」，若继续离开将保留磁盘已存版本。")
            alert.addButton(withTitle: L10n.tr("重试保存"))
            alert.addButton(withTitle: L10n.tr("放弃未保存更改并切换"))
            alert.addButton(withTitle: L10n.tr("取消"))
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                return retrySaveCurrent()
            case .alertSecondButtonReturn:
                discardUnsavedCurrentChangesAndContinue()
                return true
            default:
                return false
            }
        }
        return canLeave
    }

    func confirmAndDeleteCurrentVirtualCopy(on window: NSWindow?) {
        guard requireWritableCurrent() else { return }
        guard let it = current, it.isVirtualCopy, !sidecarReadFailed, !jobRunning, !cropMode else { return }
        guard let window, window.isVisible else {
            deleteVirtualCopy()
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "\(L10n.tr("确认删除虚拟副本"))「\(it.virtualCopyName ?? L10n.tr("副本"))」？"
        alert.informativeText = L10n.tr("不会影响原片文件；删除后仍可通过「照片」菜单恢复最近删除的副本。")
        alert.addButton(withTitle: L10n.tr("删除"))
        alert.addButton(withTitle: L10n.tr("取消"))
        if alert.runModal() == .alertFirstButtonReturn {
            deleteVirtualCopy()
        }
    }

    func deleteVirtualCopy() {
        guard requireWritableCurrent() else { return }
        guard let it = current, let vcID = it.virtualCopyID, !sidecarReadFailed, !jobRunning, !cropMode else { return }
        do {
            let (base, removed) = try SidecarStore.updating(for: it.url) { existing in
                guard var base = existing, let index = base.virtualCopies.firstIndex(where: { $0.id == vcID }) else {
                    throw CocoaError(.fileReadNoSuchFile)
                }
                let copy = base.virtualCopies.remove(at: index)
                return (base, (base, copy))
            }
            invalidateVirtualCopyParamsCache(for: [vcID], at: it.url)
            deletedVirtualCopies.append((url: it.url, copy: removed))
            if deletedVirtualCopies.count > 16 { deletedVirtualCopies.removeFirst() }
            workMetrics.increment("sidecarWrite")
            currentVirtualCopies = base.virtualCopies
            NotificationCenter.default.post(
                name: .phosSidecarDidSave,
                object: self,
                userInfo: [
                    "pathKey": Self.canonicalPathKey(it.url),
                    "copyID": NSNull(),
                    "sidecar": base
                ]
            )
            let master = items.first { $0.url == it.url && !$0.isVirtualCopy }
            removeLibraryItems([it.id], prefer: master?.id)
            status = "已删除虚拟副本（可在照片菜单恢复最近删除的副本）"
        } catch {
            workflowError = "删除虚拟副本失败：\(error.localizedDescription)"
        }
    }

    @discardableResult
    func restoreLastDeletedVirtualCopy() -> Bool {
        guard deletedVirtualCopies.last.map({ requireWritablePhotos([$0.url]) }) == true else { return false }
        guard !sidecarReadFailed, !jobRunning, !syncRunning, let entry = deletedVirtualCopies.popLast() else { return false }
        let targetKey = Self.canonicalPathKey(entry.url)
        guard let masterIdx = items.firstIndex(where: { Self.canonicalPathKey($0.url) == targetKey && !$0.isVirtualCopy }) else {
            workflowError = "找不到关联原图「\(entry.url.lastPathComponent)」，无法恢复虚拟副本"
            return false
        }
        guard saveCurrent() else {
            deletedVirtualCopies.append(entry)
            return false
        }
        let previousFocusID = current?.id
        let master = items[masterIdx]
        do {
            let (base, restored) = try SidecarStore.updating(for: master.url) { existing in
                var base = existing ?? Sidecar(params: EditParams())
                var restored = entry.copy
                if base.virtualCopies.contains(where: { $0.id == restored.id }) {
                    restored.id = UUID()
                }
                if base.virtualCopies.contains(where: { $0.name.caseInsensitiveCompare(restored.name) == .orderedSame }) {
                    restored.name = Self.nextVirtualCopyName(existing: base.virtualCopies)
                }
                base.virtualCopies.append(restored)
                return (base, (base, restored))
            }
            workMetrics.increment("sidecarWrite")
            virtualCopyParamsCache[VirtualCopyKey(master.url, restored.id)] = restored.params
            if let cur = current, Self.canonicalPathKey(cur.url) == targetKey {
                currentVirtualCopies = base.virtualCopies
            }
            NotificationCenter.default.post(
                name: .phosSidecarDidSave,
                object: self,
                userInfo: [
                    "pathKey": targetKey,
                    "copyID": NSNull(),
                    "sidecar": base
                ]
            )
            let newItem = master.virtualItem(restored)
            let insertIndex = items.lastIndex(where: { Self.canonicalPathKey($0.url) == targetKey }).map { $0 + 1 } ?? (masterIdx + 1)
            items.insert(newItem, at: insertIndex)
            if let previousFocusID,
               let shiftedIdx = items.firstIndex(where: { $0.id == previousFocusID }) {
                currentIndex = shiftedIdx
            }
            guard select(insertIndex) else {
                workflowError = "恢复虚拟副本后无法加载视图：\(restored.name)"
                return false
            }
            status = "已恢复虚拟副本：\(restored.name)"
            return true
        } catch {
            deletedVirtualCopies.append(entry)
            workflowError = "恢复虚拟副本失败：\(error.localizedDescription)"
            return false
        }
    }

    nonisolated static func referenceParameters(_ url: URL, copyID: UUID?) -> EditParams? {
        guard let record = try? SidecarStore.editingRecord(for: url) else { return nil }
        guard let copyID else { return record.params }
        return record.virtualCopies.first(where: { $0.id == copyID })?.params
    }

    nonisolated static func colorMatchSource(_ url: URL, copyID: UUID?, explicitParams: EditParams? = nil,
                                             shouldCancel: (@Sendable () -> Bool)? = nil) -> CIImage? {
        if shouldCancel?() == true { return nil }
        let p = explicitParams ?? referenceParameters(url, copyID: copyID) ?? EditParams()
        if p == EditParams() {
            return Self.loadFastCIForAI(url, maxPixelSize: 1200)
        }
        let useCamSpace = p.rawDecoderMode == .libRaw && LibRawEngine.shared.isAvailable
            && DCPProfileEngine.loadProfile(id: p.cameraProfileName)?.hasCameraMatrix == true
        guard let decoded = Engine.decode(
            url,
            rawEmbeddedLensCorrection: p.rawEmbeddedLensCorrection,
            rawDecoderMode: p.rawDecoderMode,
            libRawHighlightMode: p.libRawHighlightMode,
            useCameraSpace: useCamSpace,
            sceneLinear: p.colorScience == .sceneOpenDRT,
            neutralTone: p.lrCompatibleTone,
            shouldCancel: shouldCancel
        ) else { return nil }
        if shouldCancel?() == true { return nil }
        let ext = decoded.extent
        let maxEdge = max(ext.width, ext.height)
        var scaled = decoded
        if maxEdge > 1200.0, maxEdge > 1.0 {
            let s = 1200.0 / maxEdge
            scaled = decoded.transformed(by: CGAffineTransform(scaleX: s, y: s))
        }
        if scaled.extent.origin != .zero {
            scaled = scaled.transformed(by: CGAffineTransform(translationX: -scaled.extent.origin.x, y: -scaled.extent.origin.y))
        }
        var probeRefParams = p
        probeRefParams.aiDenoise = 0
        probeRefParams.denoise = 0
        probeRefParams.denoiseColor = 0
        probeRefParams.superResolution = false
        probeRefParams.bokehAmount = 0
        probeRefParams.retouchSpots = []
        probeRefParams.portrait = PortraitRetouch()
        probeRefParams.sharpen = 0
        let rendered = Engine.render(scaled, probeRefParams, useStageCache: false,
                                     deferHeavyNeuralOps: true, shouldCancel: shouldCancel)
        if shouldCancel?() == true { return nil }
        let rMax = max(rendered.extent.width, rendered.extent.height)
        if rMax > 1200.0, rMax > 1.0 {
            let s2 = 1200.0 / rMax
            return rendered.transformed(by: CGAffineTransform(scaleX: s2, y: s2))
        }
        return rendered
    }

    func setNativeAIReferenceImage(_ url: URL?, copyID: UUID?, credit: InspirationCredit? = nil,
                                   learned: ColorMatchEngine.LearnedStyle? = nil, asExport: Bool = false) {
        let generation = UUID()
        nativeAIRefGeneration = generation
        nativeAIRefIsExport = asExport && url != nil
        nativeAIDraft.matchResult = nil
        nativeAIDraft.matchReference = nil
        learnedMaster = learned
        inspirationCredit = credit
        nativeAIRefCopyID = copyID
        nativeAIRefURL = url
        nativeAIRefThumb = nil
        nativeAIRefError = nil
        guard let url else { return }
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let ci = Self.colorMatchSource(url, copyID: copyID, explicitParams: asExport ? EditParams() : nil) else {
                await MainActor.run { [weak self] in
                    guard let self, self.nativeAIRefGeneration == generation else { return }
                    self.nativeAIRefThumb = nil
                    self.nativeAIRefError = "无法读取参考图「\(url.lastPathComponent)」，请重新选择或改用其他参考图"
                }
                return
            }
            let scale = min(1.0, 220.0 / max(ci.extent.width, ci.extent.height, 1.0))
            let small = ci.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let cg = Engine.ctx.createCGImage(small, from: small.extent, format: .RGBA8, colorSpace: Engine.srgb)
            await MainActor.run { [weak self] in
                guard let self, self.nativeAIRefGeneration == generation else { return }
                self.nativeAIRefThumb = cg
                if cg == nil {
                    self.nativeAIRefError = "无法解码参考图缩略图「\(url.lastPathComponent)」"
                }
            }
        }
    }

    func pickNativeAIReferenceImage(router: WorkspaceSheetRouter? = nil) {
        guard !nativeAIRefPicking else { return }
        let wasPopoverOpen = showNativeAI && !showNativeAISheet
        nativeAIRefPicking = true
        router?.nativePanelOpen = true
        let p = NSOpenPanel()
        p.allowsMultipleSelection = false
        p.canChooseDirectories = false
        p.allowedContentTypes = [.image, .rawImage]
        p.begin { [weak self, weak router] response in
            let picked = (response == .OK) ? p.url : nil
            Task { @MainActor [weak self, weak router] in
                guard let self else { return }
                router?.nativePanelOpen = false
                if let u = picked {
                    self.setNativeAIReferenceImage(u, copyID: nil)
                    self.nativeAITab = .colorMatch
                }
                if wasPopoverOpen { self.showNativeAI = true }
                self.nativeAIRefPicking = false
                router?.resumePending()
            }
        }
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
        lockedReferenceParams = nil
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
            await MainActor.run { [weak self] in
                guard let self, self.referenceRequestID == requestID else { return }
                self.lockedReferenceParams = rp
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
        guard requireWritableCurrent() else { return }
        guard canExportCurrentXMP, let it = current, saveCurrent() else { return }
        do {
            // Recheck disk state in case the JSON became unreadable since selection.
            let record = try SidecarStore.read(for: it.url)
            if let id = it.virtualCopyID, record?.virtualCopies.contains(where: { $0.id == id }) != true {
                throw CocoaError(.fileReadNoSuchFile)
            }
            let sc = Sidecar(params: params, rating: it.persistedRating, picked: it.picked, snapshots: snapshots,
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
        exportFolderXMP(scope: .all)
    }

    func exportFolderXMP(scope: XMPBatchExportScope) {
        guard saveCurrent() else { return }
        let targets = xmpBatchExportItems(for: scope)
        guard !targets.isEmpty else {
            status = "当前范围没有可导出 XMP 的原片"
            return
        }
        guard requireWritablePhotos(targets.lazy.map(\.url)) else { return }
        var siblingIndex = XMPSidecar.SiblingIndex()
        var written = 0, preserved = 0
        var failed: [String] = []
        for it in targets {
            do {
                let json = try SidecarStore.read(for: it.url)
                // An XMP-only file already is the source of truth, including foreign fields.
                if json == nil && FileManager.default.fileExists(atPath: XMPSidecar.url(for: it.url).path) {
                    preserved += 1
                    continue
                }
                let sc = json ?? Sidecar(params: EditParams(), rating: it.persistedRating, picked: it.picked,
                                        colorLabel: it.colorLabel, rejected: it.rejected, keywords: it.keywords)
                try XMPSidecar.write(sc, for: it.url, sharedStem: siblingIndex.hasSibling(it.url))
                pendingXMPWrites.remove(it.url)
                written += 1
            } catch { failed.append("\(it.url.lastPathComponent)：\(error.localizedDescription)") }
        }
        if !failed.isEmpty { workflowError = failed.joined(separator: "\n") }
        status = "XMP（\(targets.count) 张范围）：已导出 \(written)，保留原文件 \(preserved)，失败 \(failed.count)"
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
        // E08：按笔画（spotID）分别管理取样任务；新笔不再取消上一笔的待取样任务。
        suggestSourceTasks[spotID]?.cancel()
        let baseParams = params
        let longEdge = previewLongEdge
        suggestSourceTasks[spotID] = Task { [weak self] in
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
                guard let self, !Task.isCancelled, self.current?.id == photoID else { return }
                defer { self.suggestSourceTasks[spotID] = nil }
                guard let i = self.params.retouchSpots.firstIndex(where: { $0.id == spotID }),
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
        guard params.retouchSpots.contains(where: { $0.id == id }) else {
            if selectedRetouchSpotID == id { selectedRetouchSpotID = nil }
            return
        }
        var p = params
        p.retouchSpots.removeAll { $0.id == id }
        if selectedRetouchSpotID == id { selectedRetouchSpotID = nil }
        commit(p)
    }

    // MARK: - 人像精修（人脸检测 / 一键去瑕疵）
    private var isPortraitPaneVisible: Bool {
        inspectorUI.category == .detail && (inspectorUI.expanded["人像"] ?? false)
    }

    private func resetPortraitTransientState() {
        portraitFaceCheckTask?.cancel()
        portraitFaceCheckTask = nil
        portraitBlemishTask?.cancel()
        portraitBlemishTask = nil
        portraitBlemishToken = UUID()
        portraitBlemishRunning = false
        portraitLastBlemishAddedCount = nil
        showPortraitMaskOverlay = false
        portraitFaceStatus = .unknown
        portraitFaceCacheKey = ""
    }

    func retryPortraitDetection() {
        MaskEngine.invalidateCache(for: PortraitMaskID.faceSkin)
        portraitFaceCacheKey = ""
        checkPortraitFacePresence()
    }

    func checkPortraitFacePresence() {
        guard let src = source, let photoID = current?.id else {
            portraitFaceStatus = .unknown
            portraitFaceCacheKey = ""
            return
        }
        let cacheID = RenderGeometry(params).maskID(photoID: photoID, source: src)
        if portraitFaceCacheKey == cacheID && (portraitFaceStatus == .detected || portraitFaceStatus == .notDetected || portraitFaceStatus == .checking) {
            return
        }
        portraitFaceCheckTask?.cancel()
        portraitFaceCacheKey = cacheID
        portraitFaceStatus = .checking
        let capturedParams = params
        let longEdge = previewLongEdge
        portraitFaceCheckTask = Task.detached(priority: .utility) { [weak self] in
            let (proxy, _) = Engine.materializedSource(src, longEdge: longEdge, fullResolution: false)
            let resolved = Engine.resolvedPerspective(src, capturedParams)
            let geo = Engine.geometry(proxy, capturedParams, resolvedAuto: resolved)
            let key = RenderGeometry(capturedParams, resolvedAuto: resolved).maskID(photoID: photoID, source: src)
            let found = MaskEngine.hasDetectedFace(in: geo, photoCacheID: key, shouldCancel: { Task.isCancelled })
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled,
                      self.current?.id == photoID,
                      self.portraitFaceCacheKey == cacheID else { return }
                self.portraitFaceStatus = found ? .detected : .notDetected
                self.portraitFaceCheckTask = nil
            }
        }
    }

    func detectPortraitBlemishes() {
        guard requireWritableCurrent() else { return }
        guard let src = source, let photoID = current?.id, !portraitBlemishRunning, !cropMode, !syncRunning else { return }
        portraitBlemishTask?.cancel()
        let taskID = UUID()
        portraitBlemishToken = taskID
        portraitBlemishRunning = true
        portraitLastBlemishAddedCount = nil
        let capturedParams = params
        let capturedGeometry = RenderGeometry(capturedParams, includeCrop: false)
        let longEdge = previewLongEdge
        portraitBlemishTask = Task.detached(priority: .userInitiated) { [weak self] in
            let (proxy, _) = Engine.materializedSource(src, longEdge: longEdge, fullResolution: false)
            let resolved = Engine.resolvedPerspective(src, capturedParams)
            let preGeo = Engine.geometryBeforeStraighten(proxy, capturedParams, resolvedAuto: resolved)
            let preGeoCacheID = RenderGeometry(capturedParams, includeCrop: false, resolvedAuto: resolved)
                .maskID(photoID: photoID, source: src)
            var mk = Mask()
            mk.kind = .faceSkin
            mk.id = PortraitMaskID.faceSkin
            mk.refineEdges = false
            let faceMask = Engine.maskImage(for: mk, extent: preGeo.extent, analyzed: preGeo,
                                            photoCacheID: preGeoCacheID, interactiveDraft: false,
                                            shouldCancel: { Task.isCancelled })
            let detected: [RetouchSpot]
            let aspect: Double
            if let faceMask, !Task.isCancelled {
                detected = PortraitRetouchKernel.detectBlemishes(
                    in: preGeo,
                    faceSkinMask: faceMask,
                    existingSpots: capturedParams.retouchSpots,
                    strength: capturedParams.portrait.blemish,
                    maxCount: 20
                )
                aspect = Double(preGeo.extent.width) / max(Double(preGeo.extent.height), 1.0)
            } else {
                detected = []
                aspect = 1.0
            }
            let cancelled = Task.isCancelled
            await MainActor.run { [weak self] in
                guard let self else { return }
                if self.portraitBlemishToken == taskID {
                    self.portraitBlemishRunning = false
                    self.portraitBlemishTask = nil
                }
                guard !cancelled,
                      self.portraitBlemishToken == taskID,
                      self.current?.id == photoID,
                      !self.cropMode,
                      !self.syncRunning,
                      self.source === src, RenderGeometry(self.params, includeCrop: false) == capturedGeometry else { return }
                var existing = self.params.retouchSpots
                var deduped: [RetouchSpot] = []
                for sp in detected {
                    guard let pt = sp.points.first, pt.count >= 2 else { continue }
                    if !PortraitRetouchKernel.isDuplicateSpot(nx: pt[0], ny: pt[1], radius: sp.radius,
                                                              aspect: aspect, existing: existing) {
                        deduped.append(sp)
                        existing.append(sp)
                    }
                }
                if !deduped.isEmpty {
                    var p = self.params
                    p.retouchSpots.append(contentsOf: deduped)
                    p.portrait.enabled = true
                    guard self.commit(p, label: L10n.tr("检测瑕疵")) else { return }
                    self.portraitLastBlemishAddedCount = deduped.count
                    self.status = "已添加 \(deduped.count) 个修复点，可撤销"
                } else {
                    self.portraitLastBlemishAddedCount = 0
                    self.status = "未发现新增瑕疵"
                }
            }
        }
    }

    // MARK: - P3 单目深度点击对焦 / 参考图反解 / 智能挑片与以图搜图
    func sampleBokehFocus(at normPoint: CGPoint) {
        guard let src = source else { return }
        let capturedParams = params
        let photoURL = current?.url
        let photoID = current?.id
        bokehFocusPicker = false
        status = "正在计算焦点深度…"
        Task.detached(priority: .userInitiated) { [weak self] in
            let geo = Engine.geometry(src, capturedParams)
            let disp = photoURL.flatMap { Engine.disparityBokehMask(for: $0, target: geo.extent) }
            let painted: CIImage? = capturedParams.masks.first(where: { $0.kind == .depth && $0.enabled }).flatMap {
                Engine.maskImage(for: $0, extent: geo.extent, analyzed: geo)
            }
            let sampled = DepthEngine.sampleDepth(at: normPoint, in: geo, disparityMask: disp, paintedDepth: painted)
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled else { return }
                guard self.current?.id == photoID, self.source === src else { return }
                if let d = sampled {
                    var p = self.params
                    p.bokehFocusDepth = d
                    if p.bokehAmount <= 0 { p.bokehAmount = 42 }
                    self.commit(p)
                    self.status = String(format: "已锁定焦平面深度 %.2f", d)
                }
            }
        }
    }

    @discardableResult
    func runColorMatchAsync(
        referenceURL: URL?,
        referenceCopyID: UUID? = nil,
        useLockedReference: Bool = true,
        options: ColorMatchOptions = ColorMatchOptions()
    ) async -> ColorMatchResult? {
        guard let src = source, let url = referenceURL else {
            status = "未能读取参考图"
            return nil
        }
        let expectedPhotoID = current?.id
        let baseParams = params
        let isLocked = useLockedReference && url == referencePhotoURL
        let lockedSnap = isLocked ? lockedReferenceParams : nil
        let refCopyID = referenceCopyID ?? (isLocked ? self.referenceCopyID : nil)
        let res = await Task.detached(priority: .userInitiated) { () -> ColorMatchResult? in
            guard let refCI = Self.colorMatchSource(
                url,
                copyID: refCopyID,
                explicitParams: lockedSnap
            ) else {
                return nil
            }
            return ColorMatchEngine.solve(source: src, reference: refCI, base: baseParams, options: options)
        }.value
        guard let res else {
            if current?.id == expectedPhotoID {
                status = "未能读取参考图"
            }
            return nil
        }
        guard current?.id == expectedPhotoID,
              source === src,
              params == baseParams,
              !cropMode,
              !syncRunning else { return nil }
        let applied = applyAICandidate(
            res.params,
            statusMessage: String(format: "已匹配参考色调（ΔE %.1f → %.1f，可在面板继续微调）", res.initialDeltaE, res.finalDeltaE)
        )
        return applied ? res : nil
    }

    @discardableResult
    func runColorMatch(referenceURL: URL?, options: ColorMatchOptions = ColorMatchOptions()) -> ColorMatchResult? {
        let isLocked = referenceURL != nil && referenceURL == referencePhotoURL
        let lockedSnap = isLocked ? lockedReferenceParams : nil
        guard let src = source, let url = referenceURL,
              let refCI = Self.colorMatchSource(
                url,
                copyID: isLocked ? referenceCopyID : nil,
                explicitParams: lockedSnap
              ) else {
            status = "未能读取参考图"
            return nil
        }
        let res = ColorMatchEngine.solve(source: src, reference: refCI, base: params, options: options)
        return applyAICandidate(res.params,
                         statusMessage: String(format: "已匹配参考色调（ΔE %.1f → %.1f，可在面板继续微调）", res.initialDeltaE, res.finalDeltaE)) ? res : nil
    }

    private func invalidateSmartCulling() {
        cullingGeneration &+= 1
        cullingTask?.cancel()
        cullingTask = nil
        cullingRunning = false
        cullingProgress = 0
    }

    func runSmartCulling() {
        guard !folderLoading else { return }
        let masters = items.filter { !$0.isVirtualCopy }
        guard !masters.isEmpty else { return }
        invalidateSmartCulling()
        let generation = cullingGeneration
        let folderGeneration = folderScanGeneration
        cullingRunning = true
        status = L10n.tr("正在运行端侧智能挑片与语义索引…")

        let input = masters.enumerated().map { (idx: $0.offset, id: $0.element.id, url: $0.element.url, date: $0.element.captureDate) }
        let maxConcurrency = min(2, max(1, ProcessInfo.processInfo.activeProcessorCount / 4))
        cullingTask = Task.detached(priority: .utility) { [weak self] in
            // Vision creates this observation in a single worker. After creation the
            // group collector owns it exclusively, then hands it off to the main actor.
            struct Feature: @unchecked Sendable {
                let observation: VNFeaturePrintObservation?
            }
            struct Output: Sendable {
                let idx: Int
                let id: UUID
                let url: URL
                let date: Date?
                let metrics: PhotoCullMetrics
                let transferred: Feature
                var feature: VNFeaturePrintObservation? { transferred.observation }
                let cached: Bool
            }
            let total = input.count
            var results = [Output?](repeating: nil, count: total)
            var completed = 0
            var lastUpdate = ProcessInfo.processInfo.systemUptime
            await withTaskGroup(of: Output?.self) { group in
                var next = 0
                func enqueueNext() {
                    guard next < total, !Task.isCancelled else { return }
                    let entry = input[next]
                    next += 1
                    group.addTask {
                        guard !Task.isCancelled else { return nil }
                        return autoreleasepool {
                            guard let stamp = OrganizeDirectoryIdentity.fileID(entry.url) else { return nil }
                            let cached = SmartCullingEngine.cachedResult(for: entry.url)
                            let date = cached?.metrics.captureTimestamp.map { Date(timeIntervalSince1970: $0) }
                                ?? SmartCullingEngine.readCaptureDate(for: entry.url) ?? entry.date
                            var metrics: PhotoCullMetrics
                            let feature: VNFeaturePrintObservation?
                            let hit: Bool
                            if let cached, let fp = cached.feature {
                                metrics = cached.metrics
                                feature = fp
                                hit = true
                            } else {
                                guard !Task.isCancelled, let cg = Self.loadCGForCulling(entry.url) else { return nil }
                                let analyzed = SmartCullingEngine.analyzeImage(cg, captureDate: date)
                                metrics = analyzed.metrics
                                feature = analyzed.feature
                                hit = false
                            }
                            guard !Task.isCancelled, OrganizeDirectoryIdentity.fileID(entry.url) == stamp else { return nil }
                            metrics.sourceIdentity = stamp
                            metrics.captureTimestamp = date?.timeIntervalSince1970
                            return Output(idx: entry.idx, id: entry.id, url: entry.url, date: date,
                                          metrics: metrics, transferred: Feature(observation: feature), cached: hit)
                        }
                    }
                }
                for _ in 0..<min(maxConcurrency, total) { enqueueNext() }
                while let item = await group.next() {
                    guard !Task.isCancelled else { group.cancelAll(); break }
                    completed += 1
                    if let item { results[item.idx] = item }
                    let now = ProcessInfo.processInfo.systemUptime
                    if now - lastUpdate >= 0.12 || completed == total {
                        lastUpdate = now
                        let count = completed
                        await MainActor.run { [weak self] in
                            guard let self, self.cullingGeneration == generation,
                                  self.folderScanGeneration == folderGeneration, !Task.isCancelled else { return }
                            self.cullingProgress = Double(count) / Double(total)
                            self.status = String(format: L10n.tr("智能挑片分析 %d/%d"), count, total)
                        }
                    }
                    enqueueNext()
                }
            }

            guard !Task.isCancelled else { return }
            let valid = results.compactMap { value -> Output? in
                guard !Task.isCancelled, let value,
                      value.metrics.sourceIdentity == OrganizeDirectoryIdentity.fileID(value.url) else { return nil }
                return value
            }
            guard !Task.isCancelled else { return }
            let grouped = SmartCullingEngine.assignBurstGroups(entries: valid.map { ($0.id, $0.date, $0.feature, $0.metrics) })
            for out in valid {
                if Task.isCancelled { break }
                guard let m = grouped[out.id], !out.cached || !m.sameStoredValues(as: out.metrics) else { continue }
                SmartCullingEngine.putCachedResult(m, feature: out.cached ? nil : out.feature, for: out.url)
            }
            SmartCullingEngine.flushDiskCache()
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, self.cullingGeneration == generation,
                      self.folderScanGeneration == folderGeneration, !Task.isCancelled else { return }
                let live = Dictionary(uniqueKeysWithValues: self.items.filter { !$0.isVirtualCopy }.map { ($0.id, $0.url) })
                var metrics: [UUID: PhotoCullMetrics] = [:]
                var features: [UUID: VNFeaturePrintObservation] = [:]
                for out in valid where live[out.id] == out.url {
                    metrics[out.id] = grouped[out.id]
                    features[out.id] = out.feature
                }
                // One publish after grouping. A partial analysis can never drive one-click flags.
                self.cullMetrics = metrics
                self.cullFeatureCache = features
                self.cullingTask = nil
                self.cullingRunning = false
                self.cullingProgress = 1
                let suggested = metrics.values.filter(\.isAutoPickCandidate).count
                let closed = metrics.values.filter(\.eyesClosed).count
                let blurry = metrics.values.filter(\.isBlurry).count
                let skipped = total - metrics.count
                self.status = String(format: L10n.tr("智能挑片完成，建议精选 %d 张，闭眼 %d 张，模糊 %d 张"), suggested, closed, blurry)
                    + (skipped > 0 ? String(format: L10n.tr("，跳过 %d 张无法读取或已改变的照片"), skipped) : "")
            }
        }
    }

    func cancelSmartCulling() {
        invalidateSmartCulling()
        status = L10n.tr("已取消智能挑片")
    }

    var cullActionTargets: [PhotoItem] {
        (selectedPhotos.isEmpty ? visiblePhotos : visibleSelectedPhotos).filter { !$0.isVirtualCopy }
    }
    var cullScopeTitle: String {
        let count = cullActionTargets.count
        if count == 0, !selectedPhotos.isEmpty, visibleSelectedPhotos.isEmpty {
            return L10n.tr("已勾选照片均被筛选隐藏（0 张）")
        }
        return String(format: L10n.tr(selectedPhotos.isEmpty ? "可见原片 %d 张" : "已勾选原片 %d 张"), count)
    }
    func availableCullActions(overwrite: Bool = false) -> CullActions {
        var plan = CullActions()
        guard canApplyCulling else { return plan }
        var winners: [Int: PhotoItem] = [:]
        var ambiguous = Set<Int>()
        for item in items where !item.isVirtualCopy {
            guard let m = cullMetrics[item.id], let group = m.burstGroupID,
                  m.isBurstBest, m.isAutoPickCandidate, !item.rejected else { continue }
            if winners.updateValue(item, forKey: group) != nil { ambiguous.insert(group) }
        }
        for item in cullActionTargets {
            guard let m = cullMetrics[item.id] else { continue }
            let id = item.id
            let single = PhotoMetadataRequest.CullCheck(source: m.sourceIdentity, winner: nil, winnerIdentity: nil)
            if m.isAutoPickCandidate, item.acceptsCullMark(picking: true, overwrite: overwrite) {
                plan.picks[id] = single
            }
            guard item.acceptsCullMark(picking: false, overwrite: overwrite) else { continue }
            var check = single
            if let group = m.burstGroupID {
                guard !m.isBurstBest else { continue }
                guard !ambiguous.contains(group), let winner = winners[group],
                      let best = cullMetrics[winner.id], best.burstKey == m.burstKey else {
                    plan.protectedBursts = true
                    continue
                }
                check = .init(source: m.sourceIdentity, winner: winner.url, winnerIdentity: best.sourceIdentity)
                plan.nonBest[id] = check
            }
            if m.eyesClosed || m.isBlurry { plan.defects[id] = check }
        }
        return plan
    }

    private func applyCullBatch(pick: Bool, overwrite: Bool, title: String, key: KeyPath<CullActions, CullActions.Checks>) {
        guard !cullingRunning else { return }
        let plan = availableCullActions(overwrite: overwrite)
        let checks = plan[keyPath: key]
        guard !checks.isEmpty else {
            status = !pick && plan.protectedBursts ? plan.protectedTitle : L10n.tr("当前范围没有符合条件的原片")
            return
        }
        submitMetadata(.cull(picking: pick, overwrite: overwrite, checks: checks), ids: Array(checks.keys), title: title)
    }

    func applyCullBestPicks(overwriteManual: Bool = false) {
        applyCullBatch(pick: true, overwrite: overwriteManual, title: "智能精选", key: \.picks)
    }
    func rejectCullDefects(overwriteManual: Bool = false) {
        applyCullBatch(pick: false, overwrite: overwriteManual, title: "淘汰闭眼或跑焦照片", key: \.defects)
    }
    func rejectNonBestBurstFrames(overwriteManual: Bool = false) {
        applyCullBatch(pick: false, overwrite: overwriteManual, title: "淘汰连拍非最佳帧", key: \.nonBest)
    }
    @discardableResult
    func undoLastCullBatch() -> Bool {
        guard !lastCullBatchUndo.isEmpty, !metadataWriting else { return false }
        return submitMetadata(.restore(lastCullBatchUndo), ids: Array(lastCullBatchUndo.keys), title: "撤销上次一键挑片")
    }

    /// 供自动眼部放大镜即时获取当前照片的人眼框（优先用智能挑片缓存，未挑片时快速异步定位）。
    func eyeFocusForPhoto(_ id: UUID) -> (eyeBoxes: [[Double]], eyesClosed: Bool, sharpness: Double?)? {
        if let m = cullMetrics[id], !m.eyeBoxes.isEmpty {
            return (m.eyeBoxes, m.eyesClosed, m.eyeSharpnessScore ?? m.sharpnessScore)
        }
        if let cached = onDemandEyeFocus[id], !cached.eyeBoxes.isEmpty {
            return (cached.eyeBoxes, cached.eyesClosed, nil)
        }
        return nil
    }

    func ensureOnDemandEyeFocus(for id: UUID, cgImage: CGImage) async {
        if let m = cullMetrics[id], !m.eyeBoxes.isEmpty { return }
        let edge = max(cgImage.width, cgImage.height)
        if let cached = onDemandEyeFocus[id],
           (!cached.eyeBoxes.isEmpty || cached.analyzedEdge >= 600 || edge <= cached.analyzedEdge) {
            return
        }
        let res = await Task.detached(priority: .userInitiated) {
            SmartCullingEngine.detectEyeFocusBoxes(in: cgImage)
        }.value
        onDemandEyeFocus[id] = (res.eyeBoxes, res.eyesClosed, edge)
    }

    /// Q05：相似度排序的提示文案随目标、张数和方向同步。
    private func similarSortStatusMessage() -> String {
        let count = similarPhotoOrder.count
        let direction = sortAscending ? "最相似在前" : "最不相似在前"
        if let id = similarPhotoTargetID, let target = items.first(where: { $0.id == id }) {
            return "已按与 \(target.displayName) 的视觉相似度排序（\(count) 张 · \(direction)）"
        }
        return "已按视觉相似度排序（\(count) 张 · \(direction)）"
    }

    /// Q05：用户改选普通排序键时退出相似模式（排序键/方向由菜单随后设置）。
    private func exitSimilarSort() {
        similarSearchGeneration &+= 1
        similarPhotoTargetID = nil
        similarPhotoOrder = []
        similarSortWasActive = true
        status = "已退出相似排序 · 当前按「\(sortKey.title)」\(sortAscending ? "升序" : "降序")"
    }

    /// Q05：从排序菜单明确选回「相似度」；已经在该模式时切换方向。
    func activateSimilarSort() {
        guard similarPhotoTargetID != nil, !similarPhotoOrder.isEmpty else { return }
        sortAscending.toggle()
        if similarPhotoTargetID != nil { status = similarSortStatusMessage() }
    }

    func findSimilarPhotos(to targetID: UUID) {
        guard let target = items.first(where: { $0.id == targetID }) else { return }
        // Q04：每次检索都是新一代请求；旧任务即使算完也不能回写。
        similarSearchGeneration &+= 1
        let generation = similarSearchGeneration
        let startFolder = folder
        let allItems = items
        similarSortWasActive = false
        status = "正在检索视觉相似照片…"
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let existingFeatures = await MainActor.run { self.cullFeatureCache }

            let targetFP: VNFeaturePrintObservation? = existingFeatures[targetID] ?? {
                if let cached = SmartCullingEngine.cachedResult(for: target.url)?.feature { return cached }
                guard let cg = Self.loadCGForCulling(target.url) else { return nil }
                return SmartCullingEngine.featurePrint(for: cg)
            }()
            guard let tFP = targetFP else {
                await MainActor.run {
                    guard self.similarSearchGeneration == generation, self.folder == startFolder,
                          self.items.contains(where: { $0.id == targetID }) else { return }
                    self.status = "无法提取目标特征"
                }
                return
            }

            var pairs: [(id: UUID, feature: VNFeaturePrintObservation)] = []
            for it in allItems where !it.isVirtualCopy {
                if let cached = existingFeatures[it.id] {
                    pairs.append((it.id, cached))
                } else if let diskFP = SmartCullingEngine.cachedResult(for: it.url)?.feature {
                    pairs.append((it.id, diskFP))
                } else if let cg = Self.loadCGForCulling(it.url),
                          let fp = SmartCullingEngine.featurePrint(for: cg) {
                    pairs.append((it.id, fp))
                }
            }
            let ordered = SemanticSearchEngine.rankSimilar(target: tFP, candidates: pairs)
            let finalPairs = pairs
            await MainActor.run { [weak self] in
                guard let self else { return }
                // Q04：回写前同时校验：最新请求、同一目录、目标照片仍在当前列表。
                guard self.similarSearchGeneration == generation,
                      self.folder == startFolder,
                      self.items.contains(where: { $0.id == targetID }) else { return }
                for (id, fp) in finalPairs { self.cullFeatureCache[id] = fp }
                self.similarSortWasActive = false
                self.similarPhotoTargetID = targetID
                self.similarPhotoOrder = ordered
                // 刚发起相似检索时最相似在前；之后方向箭头可以反转它。
                if !self.sortAscending { self.sortAscending = true }
                self.status = self.similarSortStatusMessage()
            }
        }
    }

    func clearSimilarFilter() {
        // Q04：清除排序时一并作废未结束的检索任务。
        similarSearchGeneration &+= 1
        let wasSimilar = similarPhotoTargetID != nil || !similarPhotoOrder.isEmpty || similarSortWasActive
        similarPhotoTargetID = nil
        similarPhotoOrder = []
        similarSortWasActive = false
        guard wasSimilar else { return }
        // Q05：清除后提示同步更新，不再停留在「已按视觉相似度排序」。
        status = "已清除相似排序 · 当前按「\(sortKey.title)」\(sortAscending ? "升序" : "降序")"
    }

    nonisolated static func loadCGForCulling(_ url: URL, maxPixelSize: Int = 2400) -> CGImage? {
        if let fast = FastCullPreviewEngine.extractFastPreview(for: url, maxPixelSize: maxPixelSize) {
            return fast
        }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(maxPixelSize, 2048),
            kCGImageSourceShouldCache: false
        ]
        if let src = CGImageSourceCreateWithURL(url as CFURL, nil),
           let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) {
            return thumb
        }
        guard let ci = Engine.decode(url) else { return nil }
        let s = min(1.0, CGFloat(min(maxPixelSize, 2048)) / max(ci.extent.width, ci.extent.height, 1.0))
        let small = ci.transformed(by: CGAffineTransform(scaleX: s, y: s))
        return Engine.ctx.createCGImage(small, from: small.extent, format: .RGBA8, colorSpace: Engine.srgb)
    }

    // MARK: - Phase 1 本地个人风格档案（Personal AI Style Profile）

    func reloadStyleProfiles(in directory: URL = PersonalStyleEngine.profilesDirectory) {
        let listing = StyleProfileStore.inventory(in: directory)
        styleProfileDirectory = directory
        let active = activeStyleProfileID
        let old = styleProfiles.first { $0.id == active }
        let fresh = listing.profiles.first { $0.id == active }
        styleProfiles = listing.profiles
        styleProfileProblems = listing.problems
        // Keep a missing selection unbound. Even on the first launch after
        // damage, the first other profile is not an authorised replacement.
        if active == nil && listing.problems.isEmpty {
            activeStyleProfileID = listing.profiles.first?.id
        }
        if old != fresh || (fresh == nil && !listing.problems.isEmpty) {
            nativeAIDraft.styleResult = nil
            if stylePair == nil && nativeAITab == .styleProfile { previewParamsLive(nil) }
        }
        if let issue = listing.problems.first(where: { $0.profileID == active }) ?? listing.problems.first {
            styleTrainingNote = issue.message
        }
    }

    func styleProofIsCurrent(_ proof: StyleApplicationProof?) -> Bool {
        guard let proof, let item = current, source != nil, loadedPhotoID == item.id,
              cropSession == nil, !sidecarReadFailed else { return false }
        return proof.valid(for: item, original: params, loaded: loadedSourceVersion)
    }

    @discardableResult
    func commitStylePreview(_ result: EditParams, proof: StyleApplicationProof?, message: String) -> Bool {
        guard let proof, styleProofIsCurrent(proof) else {
            nativeAIDraft.styleResult = nil
            previewParamsLive(nil)
            styleTrainingNote = L10n.tr("照片、版本、成片或档案已变化，请重新预览。")
            status = styleTrainingNote
            return false
        }
        let applied = applyAICandidate(result, statusMessage: message, styleProof: proof)
        if applied || !styleProofIsCurrent(proof) {
            nativeAIDraft.styleResult = nil
        } else {
            previewParamsLive(result)
        }
        return applied
    }

    func applyStyleProfileToCurrent(_ profile: PersonalStyleProfile, strength: Double = 1.0,
                                    mode: StyleApplicationMode = .automatic) -> StyleApplyResult? {
        guard let item = current, source != nil, loadedPhotoID == item.id,
              loadedSourceVersion == PhotoSourceStamp.capture(item.url),
              let res = PersonalStyleEngine.apply(profile: profile, toFile: item.url, base: params, strength: strength,
                                                  copyID: item.virtualCopyID, mode: mode,
                                                  directory: styleProfileDirectory,
                                                  requireArchive: styleProfiles.contains { $0.id == profile.id })
        else { return nil }
        return commitStylePreview(res.params, proof: res.proof, message: res.status(profile)) ? res : nil
    }

    /// 按指定个人风格档案并发批量初修多张照片（每张写入「AI 个人风格初修前」恢复快照）。
    func startBatchApplyStyleProfile(_ profile: PersonalStyleProfile, targets: [SyncTarget], strength: Double = 1.0,
                                     mode: StyleApplicationMode = .automatic) {
        startAIBatch(strength: strength) { state in
            await state.batchApplyStyleProfile(profile, targets: targets, strength: strength, mode: mode)
        }
    }

    func batchApplyStyleProfile(
        _ profile: PersonalStyleProfile,
        targets: [SyncTarget],
        strength: Double = 1.0,
        mode: StyleApplicationMode = .automatic
    ) async {
        guard strength.isFinite, strength > 0 else {
            status = L10n.tr("强度为 0，未更改任何照片")
            return
        }
        guard !autoRunning else { status = L10n.tr("请等待当前照片初修完成"); return }
        let targets = SyncTarget.unique(targets)
        guard requireWritablePhotos(targets.lazy.map(\.url)) else { return }
        guard !jobRunning, cropSession == nil, !targets.isEmpty, profile.sampleCount > 0 else { return }
        parameterNudge.flushPendingCommit()
        parameterEdits.finishCurrent()
        guard saveCurrent() else { return }
        let cancellation = WorkspaceCancellation(); jobCancellation = cancellation; jobFailures = []
        syncRunning = true; syncProgress = 0
        status = "AI 个人风格 0/\(targets.count) 张…"
        defer { finishAIBatch(cancellation) }

        let maxConcurrency = min(2, max(1, ProcessInfo.processInfo.activeProcessorCount / 4))
        var succeeded = 0
        var failures: [String] = []
        var xmpFailedURLs = Set<URL>()
        var xmpSucceededURLs = Set<URL>()
        var changed = [SyncTarget.Identity: Bool]()
        var completed = 0

        let directory = styleProfileDirectory
        let requireArchive = styleProfiles.contains { $0.id == profile.id } || profile.confirmedPair != nil
        // A 500-sample archive can be large. Decode and verify once, then
        // compare its generation for each image and again at the write lock.
        let validatedStamp: PhotoSourceStamp?
        if requireArchive || PhotoSourceStamp.capture(StyleProfileStore.file(profile.id, in: directory)) != nil {
            validatedStamp = await Task.detached(priority: .userInitiated) { () -> PhotoSourceStamp? in
                guard let snap = try? StyleProfileStore.snapshot(profile.id, in: directory),
                      snap.profile == profile else { return nil }
                return snap.stamp
            }.value
            guard validatedStamp != nil else {
                status = StyleProfileStore.Failure.changed.localizedDescription
                jobFailures = [status]
                return
            }
        } else { validatedStamp = nil }
        await withTaskGroup(of: BatchAIOutcome.self) { group in
            var nextIdx = 0

            func enqueueNext() {
                guard nextIdx < targets.count, !cancellation.cancelled, !Task.isCancelled else { return }
                let target = targets[nextIdx]
                nextIdx += 1
                group.addTask(priority: .userInitiated) {
                    autoreleasepool {
                        do {
                            guard !cancellation.cancelled, !Task.isCancelled,
                                  let stamp = OrganizeDirectoryIdentity.fileID(target.url) else {
                                throw CocoaError(.fileReadNoSuchFile)
                            }
                            let sidecar = try SidecarStore.editingRecord(for: target.url, cameraModel: target.cameraModel)
                            let baseParams: EditParams
                            if let cid = target.copyID {
                                guard let vc = sidecar.virtualCopies.first(where: { $0.id == cid }) else {
                                    throw CocoaError(.fileReadNoSuchFile)
                                }
                                baseParams = vc.params
                            } else {
                                baseParams = sidecar.params
                            }
                            guard let res = PersonalStyleEngine.apply(
                                profile: profile, toFile: target.url, base: baseParams, strength: strength,
                                copyID: target.copyID, mode: mode, directory: directory, requireArchive: requireArchive,
                                batch: true, checkedArchive: validatedStamp,
                                shouldCancel: { cancellation.cancelled || Task.isCancelled }
                            ) else {
                                let reason = profile.confirmedPair != nil && mode == .automatic
                                    ? L10n.tr("无法复用估算，请检查原图、版本、成片和档案。") : L10n.tr("无法读取图像")
                                return BatchAIOutcome(target: target, solvedParams: nil,
                                                      errorMessage: target.url.lastPathComponent + " · " + reason)
                            }
                            return BatchAIOutcome(target: target, solvedParams: res.params, errorMessage: nil,
                                                  expectedParams: baseParams, sourceIdentity: stamp, styleProof: res.proof)
                        } catch {
                            return BatchAIOutcome(target: target, solvedParams: nil, errorMessage: "\(target.url.lastPathComponent)：\(error.localizedDescription)")
                        }
                    }
                }
            }

            for _ in 0..<min(maxConcurrency, targets.count) { enqueueNext() }

            while let outcome = await group.next() {
                guard !cancellation.cancelled, !Task.isCancelled else { group.cancelAll(); break }
                completed += 1
                if let err = outcome.errorMessage {
                    failures.append(err)
                } else if let nextParams = outcome.solvedParams {
                    do {
                        if let xmpErr = try await Self.saveBatchOutcome(
                            outcome, params: nextParams,
                            snapshotName: "AI 个人风格初修前",
                            autoSyncXMP: autoSyncXMP, cancellation: cancellation
                        ) {
                            failures.append(xmpErr)
                            if outcome.target.copyID == nil { xmpFailedURLs.insert(outcome.target.url) }
                        } else if autoSyncXMP && outcome.target.copyID == nil {
                            xmpSucceededURLs.insert(outcome.target.url)
                        }
                        succeeded += 1
                        changed[outcome.target.identity] = nextParams != EditParams()
                    } catch {
                        failures.append("\(outcome.target.url.lastPathComponent)：\(error.localizedDescription)")
                    }
                }
                syncProgress = Double(completed) / Double(targets.count)
                status = "按「\(profile.name)」初修 \(completed)/\(targets.count) 张"
                if !cancellation.cancelled && !Task.isCancelled {
                    enqueueNext()
                }
            }
        }

        finishBatchAIWrite(changed: changed, failures: failures,
                           xmpFailedURLs: xmpFailedURLs, xmpSucceededURLs: xmpSucceededURLs,
                           summary: cancellation.cancelled || Task.isCancelled
                           ? "个人风格批量初修已取消，已处理 \(succeeded) 张，失败 \(failures.count) 张"
                           : "已按「\(profile.name)」完成 \(succeeded) 张初修，失败 \(failures.count) 张（各图滑杆可微调）")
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
        if CommandLine.arguments.dropFirst().first == "--agent-mcp" { PhosMCP.run(); return }
        if CommandLine.arguments.dropFirst().first == "--agent-call" { PhosMCP.runCall(); return }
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
    @StateObject private var fallbackState = AppState()

    init() {
        MetalEngine.warmUpInBackground()
        #if PHOS_QA
        UserDefaults.standard.register(defaults: ["updateCheckDisabled": true])
        #endif
    }

    var body: some Scene {
        WindowGroup {
            WorkspaceWindow()
        }
        .defaultSize(width: 1440, height: 900)
        .windowStyle(.hiddenTitleBar)
        .commands {
            #if PHOS_QA
            PhosQACommands(fallbackState: fallbackState)
            #endif
            WorkspaceMenuCommands(state: fallbackState, history: fallbackState.history)
        }
    }

}

#if PHOS_QA
private struct PhosQACommands: Commands {
    @ObservedObject var fallbackState: AppState
    @FocusedValue(\.workspaceCommands) private var model

    var body: some Commands {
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
            Button("测试工作区错误提示") { (model?.state ?? fallbackState).workflowError = "R2-A QA：窗口级错误路由验证。" }
        }
    }
}
#endif
#endif
