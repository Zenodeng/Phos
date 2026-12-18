import SwiftUI
import AppKit

/// I03：把「不重复复制」与「合并已有标记」分开；冲突时默认保留本机人工标记。
private enum CardImportDuplicateHandling: String, CaseIterable {
    case skipOnly
    case mergeKeepLocal
    case mergeCameraWins

    var title: String {
        switch self {
        case .skipOnly: return "仅跳过，不改本机旁档"
        case .mergeKeepLocal: return "合并机内评级/标记（冲突保留本机）"
        case .mergeCameraWins: return "合并机内评级/标记（冲突以机内为准）"
        }
    }
    var mergeMetadata: Bool { self != .skipOnly }
    var conflictPolicy: CardImportDuplicateConflictPolicy {
        self == .mergeCameraWins ? .preferCamera : .preserveLocal
    }
}

struct CardImportSheet: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject private var s: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var selectedSourceURL: URL? = nil
    @State private var revealDestination = 0
    @State private var scanGeneration: Int = 0
    @State private var indexTask: Task<Void, Never>? = nil
    @State private var scanTask: Task<Void, Never>? = nil
    @State private var activeScanPath: String? = nil
    @State private var indexingDates = false
    @State private var dateIndex: CardDateIndex? = nil
    @State private var selectedDays: Set<String> = []
    @State private var scannedByDay: [String: [CardImportCandidate]] = [:]
    @State private var scannedDaysComplete: Set<String> = []
    @State private var collapsedDays: Set<String> = []
    @State private var rawCandidates: [CardImportCandidate] = []
    @State private var scanCompleted: Int = 0
    @State private var scanTotal: Int = 0
    @State private var scanning = false
    @State private var selectedURLs: Set<URL> = []
    @State private var browsePreselectedMode = false

    @State private var filterMode: CardImportFilterMode = .all
    @State private var exactRatings: Set<Int> = []
    @State private var minRating: Int = 0
    @State private var formatFilter: CardImportFormatFilter = .all
    @State private var syncPairedRatings: Bool = true
    @State private var syncPairedColorLabels: Bool = false
    @State private var syncPairedProtection: Bool = false

    @State private var destinationRoot: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures/Phos", isDirectory: true)
    @State private var subfolderPolicy: CardImportSubfolderPolicy = .byCaptureDate
    @State private var customSubfolder: String = ""
    @State private var skipExistingDuplicates: Bool = true
    @State private var duplicateHandling: CardImportDuplicateHandling = .mergeKeepLocal
    @State private var crossCategoryPolicy: CardImportCrossCategoryPolicy = .updateAndReclassify
    @State private var unlockProtectedCopies: Bool = true
    @State private var writePhosSidecarForRatings: Bool = true
    @State private var markProtectedAsPicked: Bool = true
    @State private var openFolderAfterImport: Bool = true
    @State private var ejectCardAfterImport: Bool = false

    @State private var importing = false
    @State private var importCancelling = false
    @State private var importCancellation: WorkspaceCancellation? = nil
    @State private var importTask: Task<Void, Never>? = nil
    @State private var importFailedItems: [(candidate: CardImportCandidate, reason: String)] = []
    @State private var importConflictItems: [CardImportMetadataConflict] = []
    @State private var importNotices: [String] = []
    @State private var importRemainingCandidates: [CardImportCandidate] = []
    @State private var scannedSource: OrganizeDirectoryIdentity?
    @State private var importReport: ImportContext?
    @State private var importReceipt: ImportReceipt?
    @State private var feedbackIsError = false
    @State private var browsePreselectedRaw: [CardImportCandidate] = []
    @State private var preflight: CardImportPreflight? = nil
    @State private var preflightTask: Task<Void, Never>? = nil
    @State private var showBrowseStripList = false
    @State private var progressCompleted = 0
    @State private var progressTotal = 0
    @State private var progressFileName = ""
    @State private var statusFeedback: String? = nil

    /// A removed card can be replaced at the same /Volumes path. A retry belongs
    /// to the directories and settings of the original run, including eject intent.
    private struct ImportContext: Sendable {
        let source: OrganizeDirectoryIdentity
        let destination: OrganizeDirectoryIdentity
        let settings: CardImportOptions
        let card: CameraCardVolume?
        let volume: OrganizeDirectoryIdentity?
        let syncXMP: Bool

        var pathsMatch: Bool {
            source.pinnedExistingDirectory && source.stillMatches && destination.stillMatches &&
                (volume.map { $0.pinnedExistingDirectory && $0.stillMatches } ?? true)
        }
    }

    /// An interrupted run can have two queues at once. Retry and Continue
    /// replace only what they attempted. The other queue still prevents ejection.
    private struct ImportReceipt: Sendable {
        let original: [CardImportCandidate]
        let result: CardImportResult

        func adding(_ latest: CardImportResult, attempted: [CardImportCandidate]) -> Self {
            let replaced = Set(attempted.map(\.url))
            var total = latest
            total.failed = result.failed.filter { !replaced.contains($0.url) } + latest.failed
            total.remainingCandidates = result.remainingCandidates.filter { !replaced.contains($0.url) } + latest.remainingCandidates
            total.wasCancelled = latest.wasCancelled || !total.remainingCandidates.isEmpty
            total.importedURLs = result.importedURLs + latest.importedURLs
            total.skippedDuplicates += result.skippedDuplicates
            total.metadataUpdated += result.metadataUpdated
            total.reclassifiedURLs = result.reclassifiedURLs + latest.reclassifiedURLs
            total.firstDestinationFolder = result.firstDestinationFolder ?? latest.firstDestinationFolder
            var folders = Set(result.destinationFolders)
            total.destinationFolders = result.destinationFolders + latest.destinationFolders.filter { folders.insert($0).inserted }
            total.duplicateConflicts = result.duplicateConflicts + latest.duplicateConflicts
            if result.blockingReason == nil {
                var known = Set(result.notices)
                total.notices = result.notices + latest.notices.filter { known.insert($0).inserted }
            }
            return Self(original: original, result: total)
        }
    }

    private var userOptions: CardImportOptions {
        var options = makeOptions()
        options.cardVolumes = [] // Other mounts and free space are not user choices.
        return options
    }

    private var activeCardVolume: CameraCardVolume? {
        guard let src = selectedSourceURL?.standardizedFileURL.path else { return nil }
        return s.detectedCameraCards.first { card in
            src == card.scanRootURL.standardizedFileURL.path || src == card.volumeURL.standardizedFileURL.path || src.hasPrefix(card.volumeURL.standardizedFileURL.path + "/")
        }
    }

    /// This view also refreshes for progress, thumbnails and status messages.
    /// Reuse just the last value, keyed by every input of the selection model.
    @MainActor private final class SelectionCache {
        var model: CardImportSelectionModel?
    }
    @State private var selectionCache = SelectionCache()

    private var selectionModel: CardImportSelectionModel {
        let filter = CardImportFilter(mode: filterMode, exactRatings: exactRatings, minRating: minRating,
                                      formatFilter: formatFilter)
        if let old = selectionCache.model, old.browsePreselectedMode == browsePreselectedMode,
           old.linkage == pairedLinkage, old.filter == filter,
           old.selectedURLs == selectedURLs, old.rawCandidates == rawCandidates {
            return old
        }
        let model = CardImportSelectionModel(rawCandidates: rawCandidates, linkage: pairedLinkage,
                                             selectedURLs: selectedURLs, filter: filter,
                                             browsePreselectedMode: browsePreselectedMode)
        selectionCache.model = model
        return model
    }

    private struct PreflightRequest: Equatable {
        let candidates: [CardImportCandidate]
        let options: CardImportOptions
        let syncXMP: Bool
    }

    private struct CandidateDayGroup: Identifiable {
        var id: String { day }
        let day: String
        let items: [CardImportCandidate]
    }

    private func groupCandidatesByDay(_ items: [CardImportCandidate]) -> [CandidateDayGroup] {
        var buckets: [String: [CardImportCandidate]] = [:]
        for item in items {
            buckets[item.captureDay, default: []].append(item)
        }
        let sortedDays = buckets.keys.sorted { lhs, rhs in
            if lhs == "未归档日期" { return false }
            if rhs == "未归档日期" { return true }
            return lhs > rhs
        }
        return sortedDays.compactMap { day in
            guard let list = buckets[day], !list.isEmpty else { return nil }
            return CandidateDayGroup(day: day, items: list)
        }
    }

    var body: some View {
        let model = selectionModel
        let visible = model.listedCandidates
        let checked = model.importCandidates
        let issue = destinationIssue
        let request = PreflightRequest(candidates: checked, options: makeOptions(), syncXMP: s.autoSyncXMP)

        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "sdcard.fill")
                    .foregroundStyle(WorkspaceTokens.accent)
                Text(L10n.tr("从相机存储卡导入"))
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                if indexingDates {
                    ProgressView().controlSize(.small)
                    Text(L10n.tr("正在按日期分组…"))
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                } else if scanning {
                    ProgressView().controlSize(.small)
                    Text(scanTotal > 0 ? "\(L10n.tr("正在扫描存储卡与机内星标…")) \(scanCompleted)/\(scanTotal)" : L10n.tr("正在扫描存储卡与机内星标…"))
                        .font(.monospacedDigit(.system(size: 11))())
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                } else {
                    Text("\(L10n.tr("共")) \(model.previewCandidates.count) · \(L10n.tr("已勾选")) \(model.checkedCount) · \(L10n.tr("待写入")) ★ \(model.checkedStarredCount) · 🔒 \(model.checkedProtectedCount)（\(L10n.tr("整组预览")) ★ \(model.previewStarredCount) · 🔒 \(model.previewProtectedCount)）")
                        .font(.monospacedDigit(.system(size: 11.5))())
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                }
            }

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 10) {
                        if browsePreselectedMode {
                            browseSelectionSummarySection(model: model)
                        } else {
                            sourceSection
                            dateFolderSection
                            filterSection(exactRatingCounts: model.exactRatingCounts)
                            candidateListSection(visible: visible, checkedCount: checked.count, effectiveByURL: model.effectiveByURL)
                        }
                        destinationSection(destinationIssue: issue).id("importDestination")
                        preflightSection
                    }
                    .padding(1)
                    .disabled(importing)
                    .opacity(importing ? 0.65 : 1.0)
                }
                .onChange(of: revealDestination) { _, _ in
                    proxy.scrollTo("importDestination", anchor: .top)
                }
            }
            .frame(maxHeight: 520)

            Divider()

            if importing {
                HStack(spacing: 8) {
                    ProgressView(value: Double(progressCompleted), total: Double(max(1, progressTotal)))
                    Text("\(progressCompleted)/\(progressTotal) \(progressFileName)")
                        .font(.monospacedDigit(.system(size: 11))())
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                        .lineLimit(1)
                }
            } else {
                if let statusFeedback {
                    Text(statusFeedback)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(feedbackIsError ? WorkspaceTokens.error : WorkspaceTokens.secondaryText)
                        .lineLimit(3).help(statusFeedback)
                }
                if !importNotices.isEmpty || !importConflictItems.isEmpty {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(importConflictItems) { conflict in
                                Text("⚠️ \(conflict.fileName)：\(conflict.reason)")
                                    .foregroundStyle(WorkspaceTokens.error)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            ForEach(Array(importNotices.enumerated()), id: \.offset) { _, note in
                                Text("• \(note)")
                                    .foregroundStyle(WorkspaceTokens.secondaryText)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .font(.system(size: 10.5))
                    }
                    .frame(maxHeight: 72)
                }
                if !importFailedItems.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("\(L10n.tr("失败文件明细"))（\(importFailedItems.count)）")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(WorkspaceTokens.error)
                            Spacer()
                            Button(L10n.tr("仅重试失败项")) {
                                retryFailedItems()
                            }
                            .controlSize(.mini)
                            .buttonStyle(WorkspaceButtonStyle(prominent: true))
                        }
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 2) {
                                ForEach(Array(importFailedItems.enumerated()), id: \.offset) { _, entry in
                                    Text("• \(entry.candidate.fileName) — \(entry.reason)")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                        .frame(maxHeight: 72)
                    }
                    .padding(7)
                    .background(Color.red.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                }
                if !importRemainingCandidates.isEmpty {
                    HStack(spacing: 8) {
                        Text("\(L10n.tr("已取消：还有")) \(importRemainingCandidates.count) \(L10n.tr("张未导入"))")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(WorkspaceTokens.secondaryText)
                        Spacer()
                        Button("\(L10n.tr("继续导入剩余")) \(importRemainingCandidates.count) \(L10n.tr("张"))") {
                            continueRemainingImport()
                        }
                        .controlSize(.small)
                        .buttonStyle(WorkspaceButtonStyle(prominent: true))
                    }
                    .padding(7)
                    .background(WorkspaceTokens.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
                }
            }

            HStack {
                destinationShortcut(issue: issue)
                Spacer(minLength: 6)
                if importing {
                    Button(L10n.tr(importCancelling ? "正在取消…" : "取消导入"), role: .destructive) {
                        importCancelling = true
                        importCancellation?.cancel()
                        importTask?.cancel()
                    }
                    .buttonStyle(WorkspaceButtonStyle())
                    .keyboardShortcut(.cancelAction)
                    .disabled(importCancelling)
                } else {
                    Button(L10n.tr("关闭")) {
                        dismiss()
                    }
                    .buttonStyle(WorkspaceButtonStyle())
                    .keyboardShortcut(.cancelAction)

                    Button("\(L10n.tr("开始导入")) (\(checked.count))") {
                        startImport(checked: checked)
                    }
                    .buttonStyle(WorkspaceButtonStyle(prominent: true))
                    .disabled(indexingDates || scanning || checked.isEmpty || issue != nil)
                }
            }
        }
        .padding(20)
        .frame(width: 720)
        .workspaceGlassPanel()
        .interactiveDismissDisabled(importing)
        .onAppear {
            s.refreshCameraCardsAsync()
            if let preselected = s.activeCardImportPreselectedCandidates {
                // I09：非 nil 即代表用户在选片区明确指定的范围；即使是 0 张也绝不回退成整卡按日期扫描。
                browsePreselectedMode = true
                browsePreselectedRaw = preselected
                selectedSourceURL = s.activeCardImportSource ?? s.detectedCameraCards.first?.scanRootURL
                scannedSource = selectedSourceURL.map(OrganizeDirectoryIdentity.init)
                rawCandidates = preselected
                selectedURLs = Set(preselected.map(\.url))
                return
            }
            browsePreselectedMode = false
            if selectedSourceURL == nil {
                selectedSourceURL = s.activeCardImportSource ?? defaultCardSource
            }
            if selectedSourceURL == nil { statusFeedback = chooseSourceMessage }
            if let root = selectedSourceURL {
                triggerScan(for: root)
            }
        }
        .onChange(of: s.detectedCameraCards) { _, cards in
            guard !browsePreselectedMode, !importing else { return }
            if selectedSourceURL == nil {
                if let only = defaultCardSource { selectedSourceURL = only }
                else { statusFeedback = chooseSourceMessage }
            } else if let scannedSource, !scannedSource.stillMatches {
                reportChangedLocation()
            }
        }
        .onChange(of: selectedSourceURL) { _, newURL in
            guard !browsePreselectedMode else { return }
            triggerScan(for: newURL)
        }
        .onChange(of: syncPairedRatings) { _, _ in
            if browsePreselectedMode { rebuildBrowsePreselected() } else { rebuildCandidatesFromSelectedDays() }
        }
        .onChange(of: syncPairedColorLabels) { _, _ in
            if browsePreselectedMode { rebuildBrowsePreselected() } else { rebuildCandidatesFromSelectedDays() }
        }
        .onChange(of: syncPairedProtection) { _, _ in
            if browsePreselectedMode { rebuildBrowsePreselected() } else { rebuildCandidatesFromSelectedDays() }
        }
        .onChange(of: userOptions) { _, options in
            guard !importing, let report = importReport, options != report.settings else { return }
            clearImportReport()
            feedbackIsError = false
            statusFeedback = L10n.tr("导入设置已更改。请确认选择和目标后重新开始。")
        }
        // The exact values going to disk, including derived marks, are the key.
        .onChange(of: request) { _, _ in
            schedulePreflight()
        }
        .onDisappear {
            indexTask?.cancel()
            indexTask = nil
            scanTask?.cancel()
            scanTask = nil
            preflightTask?.cancel()
            preflightTask = nil
            importCancellation?.cancel()
            importTask?.cancel()
            s.activeCardImportPreselectedCandidates = nil
        }
    }

    private func browseSelectionSummarySection(model: CardImportSelectionModel) -> some View {
        let checkedCount = model.checkedCount
        let totalBytes = model.importCandidates.reduce(Int64(0)) { $0 + $1.fileSize }
        return WorkspaceFormSection(title: "已从选片区筛选准备导入") {
            HStack(spacing: 8) {
                Text("\(L10n.tr("共选定")) \(model.previewCandidates.count) \(L10n.tr("张")) · \(L10n.tr("待导入")) \(checkedCount) \(L10n.tr("张")) · \(L10n.tr("待写入")) ★ \(model.checkedStarredCount) · 🔒 \(model.checkedProtectedCount) · \(BridgeFolderStore.formatFileSize(totalBytes))")
                    .font(.monospacedDigit(.system(size: 11.5))())
                    .foregroundStyle(WorkspaceTokens.secondaryText)
                Spacer()
                Button(L10n.tr(showBrowseStripList ? "横条预览" : "列表全览")) {
                    showBrowseStripList.toggle()
                }
                .controlSize(.mini)
                Button(L10n.tr("改为按日期扫描整卡")) {
                    browsePreselectedMode = false
                    s.activeCardImportPreselectedCandidates = nil
                    if let root = selectedSourceURL {
                        triggerScan(for: root, force: true)
                    }
                }
                .controlSize(.mini)
            }

            // I14：从选片区带入时同样给出配对联动开关，并与按日期扫描共用同一套配对计算。
            pairedLinkageToggles
            Text("\(L10n.tr("来源：选片区带入")) \(browsePreselectedRaw.count) \(L10n.tr("张；保留浏览阶段打的星级、旗标与色标"))")
                .font(.system(size: 10.5))
                .foregroundStyle(WorkspaceTokens.secondaryText)
            // §2.1：已勾选行 = 本次待写入值；未勾选行 = 整组联动预览。不要从已取消的 RAW 取值。
            Text(L10n.tr("已勾选行显示本次待写入的星级、锁标与色标（按已勾选子集重算联动）；未勾选行显示整组联动预览。取消勾选 RAW 后，只剩的 JPG/HIF 不会从已排除的 RAW 取值。派生值标「联动」并用链接图标，不冒充机内保护锁定。"))
                .font(.system(size: 10))
                .foregroundStyle(WorkspaceTokens.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

            if showBrowseStripList {
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(model.previewCandidates) { item in
                            candidatePhotoRow(item, effectiveByURL: model.effectiveByURL)
                        }
                    }
                }
                .frame(height: 150)
            } else {
                let thumbByPath: [String: CGImage] = Dictionary(
                    s.items.compactMap { entry in
                        entry.thumb.map { (entry.url.standardizedFileURL.path, $0) }
                    },
                    uniquingKeysWith: { first, _ in first }
                )
                ScrollView(.horizontal, showsIndicators: true) {
                    LazyHStack(spacing: 8) {
                        ForEach(model.previewCandidates) { item in
                            let isChecked = selectedURLs.contains(item.url)
                            let thumbCG = thumbByPath[item.url.standardizedFileURL.path]
                            Button {
                                if isChecked { selectedURLs.remove(item.url) }
                                else { selectedURLs.insert(item.url) }
                            } label: {
                                VStack(spacing: 3) {
                                    ZStack(alignment: .topTrailing) {
                                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                                            .fill(Color.primary.opacity(0.06))
                                        if let thumbCG {
                                            Image(decorative: thumbCG, scale: 1)
                                                .resizable()
                                                .scaledToFill()
                                        } else {
                                            Image(systemName: "photo")
                                                .font(.system(size: 16))
                                                .foregroundStyle(.secondary)
                                        }
                                        Image(systemName: isChecked ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 12))
                                            .foregroundStyle(isChecked ? WorkspaceTokens.accent : .white.opacity(0.8))
                                            .padding(3)
                                    }
                                    .frame(width: 68, height: 52)
                                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                                            .stroke(isChecked ? WorkspaceTokens.accent : Color.clear, lineWidth: 1.5)
                                    )
                                    Text(item.fileName)
                                        .font(.system(size: 9.5, design: .monospaced))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .frame(width: 68)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(height: 76)
            }
        }
    }

    private var defaultCardSource: URL? {
        s.detectedCameraCards.count == 1 ? s.detectedCameraCards.first?.scanRootURL : nil
    }

    private var chooseSourceMessage: String {
        if s.detectedCameraCards.isEmpty {
            return L10n.tr("未检测到相机存储卡，可点击下方按钮手动选择读卡器目录。")
        }
        return L10n.tr("检测到多张卡，请先选择本次导入的来源。")
    }

    private var sourceSection: some View {
        WorkspaceFormSection(title: "存储卡与照片来源") {
            if !s.detectedCameraCards.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(s.detectedCameraCards) { card in
                            let isSelected = selectedSourceURL?.standardizedFileURL.path == card.scanRootURL.standardizedFileURL.path
                            Button {
                                selectedSourceURL = card.scanRootURL
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: card.hasDCIM ? "sdcard.fill" : "externaldrive.fill")
                                        .font(.system(size: 12))
                                        .foregroundStyle(isSelected ? WorkspaceTokens.accent : .secondary)
                                    VStack(alignment: .leading, spacing: 1) {
                                        HStack(spacing: 4) {
                                            Text(card.name)
                                                .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                                                .lineLimit(1)
                                            if let brand = card.brandHint {
                                                Text(brand)
                                                    .font(.system(size: 9, weight: .bold))
                                                    .padding(.horizontal, 4)
                                                    .padding(.vertical, 1)
                                                    .background(WorkspaceTokens.accent.opacity(0.22), in: Capsule())
                                            }
                                            if card.isReadOnly {
                                                Image(systemName: "lock.fill")
                                                    .font(.system(size: 9))
                                                    .foregroundStyle(.orange)
                                            }
                                        }
                                        Text("\(BridgeFolderStore.formatFileSize(card.availableBytes)) / \(BridgeFolderStore.formatFileSize(card.totalBytes))")
                                            .font(.monospacedDigit(.system(size: 9.5))())
                                            .foregroundStyle(WorkspaceTokens.secondaryText)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 8)
                                        .fill(isSelected ? WorkspaceTokens.accent.opacity(0.18) : Color.primary.opacity(0.05))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8)
                                        .stroke(isSelected ? WorkspaceTokens.accent : Color.clear, lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(L10n.tr("存储卡")) \(card.name)")
                            .accessibilityValue(isSelected ? L10n.tr("已选中") : L10n.tr("未选中"))
                            .accessibilityHint(card.scanRootURL.path)
                        }
                    }
                }
            }

            HStack(spacing: 8) {
                Text(selectedSourceURL?.path ?? L10n.tr("尚未选择存储卡或目录"))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button(L10n.tr("刷新读卡器")) {
                    s.refreshCameraCardsAsync()
                    if let currentSource = selectedSourceURL {
                        triggerScan(for: currentSource, force: true)
                    }
                }
                .controlSize(.small)

                Button(L10n.tr("选择读卡器或文件夹…")) {
                    let panel = WorkspaceWindowModel.makeFolderPanel(directory: selectedSourceURL)
                    panel.begin { response in
                        let picked = (response == .OK) ? panel.url : nil
                        Task { @MainActor in
                            if let url = picked {
                                selectedSourceURL = url
                            }
                        }
                    }
                }
                .controlSize(.small)

                if let browseRoot = activeCardVolume?.scanRootURL ?? selectedSourceURL {
                    Button(L10n.tr("去选片区浏览筛选")) {
                        s.activeCardImportPreselectedCandidates = nil
                        dismiss()
                        DispatchQueue.main.async {
                            if let card = activeCardVolume {
                                s.openCameraCard(card, preferLatestDate: false)
                            } else {
                                s.openFolder(browseRoot)
                            }
                        }
                    }
                    .controlSize(.small)
                    .buttonStyle(WorkspaceButtonStyle(prominent: true))
                }
            }
        }
    }

    private var dateFolderSection: some View {
        WorkspaceFormSection(title: "按日期选择文件夹") {
            HStack(spacing: 8) {
                if let dateIndex {
                    Text("\(L10n.tr("共")) \(dateIndex.dateFolders.count) \(L10n.tr("个日期")) · \(dateIndex.totalPhotoCount) \(L10n.tr("张")) · \(BridgeFolderStore.formatFileSize(dateIndex.totalBytes))")
                        .font(.monospacedDigit(.system(size: 11))())
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                } else if indexingDates {
                    Text(L10n.tr("正在按日期分组…"))
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                }
                Spacer()
                Button(L10n.tr("仅最新一天")) {
                    selectLatestDayOnly()
                }
                .controlSize(.mini)
                .disabled((dateIndex?.dateFolders.isEmpty ?? true))

                Button(L10n.tr("全部日期")) {
                    selectAllDays()
                }
                .controlSize(.mini)
                .disabled((dateIndex?.dateFolders.isEmpty ?? true))
            }

            if indexingDates {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(L10n.tr("正在按日期分组…"))
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                }
                .frame(maxWidth: .infinity, minHeight: 54)
            } else if let dateIndex, !dateIndex.dateFolders.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(dateIndex.dateFolders) { folder in
                            dateFolderRow(folder)
                        }
                    }
                }
                .frame(maxHeight: 116)
            }
        }
    }

    private func dateFolderRow(_ folder: CardDateFolder) -> some View {
        let isSelected = selectedDays.contains(folder.day)
        let isCached = scannedDaysComplete.contains(folder.day)
        return HStack(spacing: 8) {
            Button {
                toggleDaySelection(folder.day)
            } label: {
                Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                    .font(.system(size: 13))
                    .foregroundStyle(isSelected ? WorkspaceTokens.accent : .secondary)
            }
            .buttonStyle(.plain)

            Button {
                selectSingleDay(folder.day)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: isSelected ? "folder.fill" : "folder")
                        .font(.system(size: 11))
                        .foregroundStyle(isSelected ? WorkspaceTokens.accent : .secondary)
                    Text(L10n.tr(folder.day))
                        .font(.monospacedDigit(.system(size: 11.5, weight: isSelected ? .semibold : .regular))())
                        .foregroundStyle(isSelected ? WorkspaceTokens.primaryText : WorkspaceTokens.secondaryText)
                    Spacer()
                    if folder.protectedCount > 0 {
                        HStack(spacing: 2) {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 9))
                            Text("\(folder.protectedCount)")
                                .font(.monospacedDigit(.system(size: 10))())
                        }
                        .foregroundStyle(WorkspaceTokens.accent)
                    }
                    if isCached {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 9.5))
                            .foregroundStyle(WorkspaceTokens.success)
                    }
                    Text("\(folder.photoCount) \(L10n.tr("张"))")
                        .font(.monospacedDigit(.system(size: 10.5))())
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                        .frame(width: 56, alignment: .trailing)
                    Text(BridgeFolderStore.formatFileSize(folder.totalBytes))
                        .font(.monospacedDigit(.system(size: 10))())
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                        .frame(width: 60, alignment: .trailing)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(isSelected ? WorkspaceTokens.accent.opacity(0.14) : Color.primary.opacity(0.03))
                )
            }
            .buttonStyle(.plain)
        }
    }

    private func filterSection(exactRatingCounts: [Int: Int]) -> some View {
        WorkspaceFormSection(title: "导入筛选与机内星标") {
            Picker("", selection: $filterMode) {
                ForEach(CardImportFilterMode.allCases, id: \.self) { mode in
                    Text(L10n.tr(mode.title)).tag(mode)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)

            HStack(spacing: 12) {
                Picker(L10n.tr("最低星级"), selection: $minRating) {
                    Text(L10n.tr("所有星级")).tag(0)
                    ForEach(1...5, id: \.self) { r in
                        Text("\(r) ★ +").tag(r)
                    }
                }
                .frame(width: 155)
                .disabled(!exactRatings.isEmpty)

                Picker(L10n.tr("格式"), selection: $formatFilter) {
                    ForEach(CardImportFormatFilter.allCases, id: \.self) { fmt in
                        Text(L10n.tr(fmt.title)).tag(fmt)
                    }
                }
                .frame(width: 165)

                Spacer()
            }

            pairedLinkageToggles

            HStack(spacing: 5) {
                Text(L10n.tr("精确多选星级"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
                ForEach([0, 1, 2, 3, 4, 5], id: \.self) { r in
                    let active = exactRatings.contains(r)
                    let cnt = exactRatingCounts[r] ?? 0
                    Button {
                        if active { exactRatings.remove(r) }
                        else { exactRatings.insert(r) }
                    } label: {
                        Text(r == 0 ? "\(L10n.tr("无星")) (\(cnt))" : "\(r)★ (\(cnt))")
                            .font(.monospacedDigit(.system(size: 10.5, weight: active ? .semibold : .regular))())
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(active ? WorkspaceTokens.accent.opacity(0.22) : Color.primary.opacity(0.05))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(active ? WorkspaceTokens.accent.opacity(0.7) : Color.clear, lineWidth: 0.8)
                            )
                    }
                    .buttonStyle(.plain)
                }
                if !exactRatings.isEmpty {
                    Button(L10n.tr("清除")) {
                        exactRatings.removeAll()
                    }
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(WorkspaceTokens.accent)
                    .buttonStyle(.plain)
                }
                Spacer()
            }

            // §2.1：筛选/匹配数/星级分面是整组预览口径；待写入值只随已勾选子集变化。明确说明差别。
            Text(L10n.tr("筛选、匹配数与星级分面按整组联动预览计算（不随勾选增减）；已勾选行的星级、锁标、色标与顶部「待写入」计数按本次已勾选子集重算，可能与此处预览不同。筛选项名称沿用「仅机内标星 / 仅机内保护锁」，匹配的是整组联动预览：开启联动时含派生星级/派生锁（不是机内原值，行内以「联动」/链接图标标注），实际写入以已勾选行为准。"))
                .font(.system(size: 10))
                .foregroundStyle(WorkspaceTokens.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func candidateListSection(visible: [CardImportCandidate], checkedCount: Int, effectiveByURL: [URL: CardImportCandidate]) -> some View {
        let dayGroups = groupCandidatesByDay(visible)
        return WorkspaceFormSection(title: "待导入照片预览") {
            HStack(spacing: 8) {
                Text("\(L10n.tr("匹配")) \(visible.count) · \(L10n.tr("已勾选")) \(checkedCount)")
                    .font(.monospacedDigit(.system(size: 11))())
                    .foregroundStyle(WorkspaceTokens.secondaryText)
                Spacer()
                Button(L10n.tr("全选匹配项")) {
                    for c in visible { selectedURLs.insert(c.url) }
                }
                .controlSize(.mini)
                .disabled(visible.isEmpty)

                Button(L10n.tr("全不选")) {
                    for c in visible { selectedURLs.remove(c.url) }
                }
                .controlSize(.mini)
                .disabled(visible.isEmpty)
            }

            // §2.1：已勾选行 = 本次待写入值；未勾选行与筛选依据 = 整组联动预览。
            Text(L10n.tr("已勾选行 = 本次待写入值（按已勾选子集重算联动）；未勾选行与筛选依据 = 整组联动预览。取消勾选 RAW 后，只剩的 JPG/HIF 行回到它自己的原值。"))
                .font(.system(size: 10))
                .foregroundStyle(WorkspaceTokens.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

            if selectedDays.isEmpty && !indexingDates {
                Text(L10n.tr("未选择日期文件夹"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
                    .frame(maxWidth: .infinity, minHeight: 150)
            } else if visible.isEmpty {
                Text(L10n.tr((indexingDates || scanning) ? "正在读取存储卡内嵌 EXIF/XMP 星标…" : "当前筛选条件下没有符合的照片"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
                    .frame(maxWidth: .infinity, minHeight: 150)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(dayGroups) { group in
                            candidateDayGroupView(group, effectiveByURL: effectiveByURL)
                        }
                    }
                }
                .frame(height: 170)
            }
        }
    }

    private func candidateDayGroupView(_ group: CandidateDayGroup, effectiveByURL: [URL: CardImportCandidate]) -> some View {
        let isCollapsed = collapsedDays.contains(group.day)
        let starCount = group.items.filter { $0.rating > 0 }.count
        let protCount = group.items.filter(\.isCameraProtected).count
        let allChecked = group.items.allSatisfy { selectedURLs.contains($0.url) }

        return LazyVStack(spacing: 3) {
            HStack(spacing: 6) {
                Button {
                    if isCollapsed { collapsedDays.remove(group.day) }
                    else { collapsedDays.insert(group.day) }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Image(systemName: "folder.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(WorkspaceTokens.accent)
                        Text(L10n.tr(group.day))
                            .font(.monospacedDigit(.system(size: 11, weight: .semibold))())
                        Text("\(group.items.count) \(L10n.tr("张"))")
                            .font(.monospacedDigit(.system(size: 10))())
                            .foregroundStyle(WorkspaceTokens.secondaryText)
                        if starCount > 0 {
                            Text("★ \(starCount)")
                                .font(.monospacedDigit(.system(size: 10))())
                                .foregroundStyle(WorkspaceTokens.accent)
                                .help(L10n.tr("日期小计按整组联动预览统计，不随勾选变化；待写入以已勾选行为准"))
                        }
                        if protCount > 0 {
                            Text("🔒 \(protCount)")
                                .font(.monospacedDigit(.system(size: 10))())
                                .foregroundStyle(WorkspaceTokens.accent)
                                .help(L10n.tr("日期小计按整组联动预览统计（开启联动时含派生锁，不全是机内原锁）"))
                        }
                    }
                }
                .buttonStyle(.plain)

                Spacer()

                Button(L10n.tr(allChecked ? "取消当天" : "全选当天")) {
                    if allChecked {
                        for item in group.items { selectedURLs.remove(item.url) }
                    } else {
                        for item in group.items { selectedURLs.insert(item.url) }
                    }
                }
                .controlSize(.mini)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.06)))

            if !isCollapsed {
                ForEach(group.items) { item in
                    candidatePhotoRow(item, effectiveByURL: effectiveByURL)
                }
            }
        }
    }

    private func colorLabelTint(_ label: ColorLabel) -> Color {
        switch label {
        case .none: return .clear
        case .red: return .red
        case .yellow: return .yellow
        case .green: return .green
        case .blue: return .blue
        case .purple: return .purple
        }
    }

    /// §2.1：行内显示必须预告「这次要写入什么」。
    /// 已勾选行 → 本次待写入值（按已勾选子集重算的 importCandidates）；
    /// 未勾选行 → 整组联动预览值（不参与本次导入）。
    /// 派生值用 isPaired*Derived 区分：派生锁用链接图标「配对联动保护」，只有真机内锁才写「机内保护锁定」；
    /// 人工精选 picked 单独标「精选」；色标也显示并区分是否派生。
    private func candidatePhotoRow(_ item: CardImportCandidate, effectiveByURL: [URL: CardImportCandidate]? = nil) -> some View {
        let isChecked = selectedURLs.contains(item.url)
        let shown = isChecked ? (effectiveByURL?[item.url] ?? item) : item
        let derivedAny = shown.isPairedRatingDerived || shown.isPairedColorLabelDerived || shown.isPairedProtectionDerived
        return HStack(spacing: 8) {
            Button {
                if isChecked { selectedURLs.remove(item.url) }
                else { selectedURLs.insert(item.url) }
            } label: {
                Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                    .font(.system(size: 13))
                    .foregroundStyle(isChecked ? WorkspaceTokens.accent : .secondary)
            }
            .buttonStyle(.plain)

            Text(shown.fileName)
                .font(.system(size: 11, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)

            if isChecked {
                Text(L10n.tr("待写入"))
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(Color.primary.opacity(0.05), in: Capsule())
                    .help(L10n.tr("已勾选行：显示本次实际要写入的星级、锁标与色标"))
            } else {
                Text(L10n.tr("预览"))
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(Color.primary.opacity(0.04), in: Capsule())
                    .help(L10n.tr("未勾选行：整组联动预览，不会作为本次导入值"))
            }

            if shown.isCameraProtected {
                if shown.isPairedProtectionDerived {
                    Image(systemName: "link")
                        .font(.system(size: 10))
                        .foregroundStyle(WorkspaceTokens.accent)
                        .help(L10n.tr("配对联动保护（由同组 RAW 派生，非机内原锁）"))
                } else {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(WorkspaceTokens.accent)
                        .help(L10n.tr("机内保护锁定"))
                }
            }

            if shown.rating > 0 {
                Text(String(repeating: "★", count: shown.rating))
                    .font(.system(size: 10))
                    .foregroundStyle(WorkspaceTokens.accent)
                    .help(shown.isPairedRatingDerived
                          ? L10n.tr("配对联动补星（不是磁盘原星级；随勾选子集变化）")
                          : L10n.tr("星级（本次待写入）"))
            }

            if shown.colorLabel != .none {
                Circle()
                    .fill(colorLabelTint(shown.colorLabel))
                    .frame(width: 7, height: 7)
                    .help(shown.isPairedColorLabelDerived
                          ? L10n.tr("配对联动色标（不是磁盘原色标）")
                          : L10n.tr("色标：\(shown.colorLabel.label)"))
            }

            if shown.picked {
                Text(L10n.tr("精选"))
                    .font(.system(size: 9, weight: .semibold))
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(Color.orange.opacity(0.16), in: Capsule())
                    .help(L10n.tr("精选标记（旁档/XMP picked），不是机内保护锁"))
            }

            if derivedAny {
                Text(L10n.tr("联动"))
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                    .help(L10n.tr("本行含配对联动结果：已勾选行为本次待写入，未勾选行为整组预览"))
            }

            Text(shown.fileFormat)
                .font(.system(size: 9.5, weight: .semibold))
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(Color.primary.opacity(0.08), in: Capsule())

            Text(shown.captureDay)
                .font(.monospacedDigit(.system(size: 10))())
                .foregroundStyle(WorkspaceTokens.secondaryText)

            Text(BridgeFolderStore.formatFileSize(shown.fileSize))
                .font(.monospacedDigit(.system(size: 10))())
                .foregroundStyle(WorkspaceTokens.secondaryText)
                .frame(width: 58, alignment: .trailing)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.03)))
    }

    private func destinationShortcut(issue: String?) -> some View {
        let path = resolvedDestinationPreview.path
        return Button {
            revealDestination &+= 1
        } label: {
            HStack(spacing: 5) {
                Image(systemName: issue == nil ? "folder" : "exclamationmark.triangle")
                Text(issue ?? path).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.right").font(.caption2)
            }
            .font(.system(size: 11))
            .foregroundStyle(issue == nil ? WorkspaceTokens.secondaryText : WorkspaceTokens.error)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(importing)
        .accessibilityLabel(L10n.tr("查看保存位置与导入选项"))
        .accessibilityValue(issue ?? path)
        .help(issue ?? (L10n.tr("查看保存位置与导入选项") + " · " + path))
    }

    private func destinationSection(destinationIssue: String?) -> some View {
        WorkspaceFormSection(title: "本机保存目录与导入选项") {
            HStack(spacing: 8) {
                Text(destinationRoot.path)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button(L10n.tr("选择文件夹…")) {
                    let panel = WorkspaceWindowModel.makeFolderPanel(directory: destinationRoot)
                    panel.canCreateDirectories = true
                    panel.begin { response in
                        let picked = (response == .OK) ? panel.url : nil
                        Task { @MainActor in
                            if let url = picked {
                                destinationRoot = url
                            }
                        }
                    }
                }
                .controlSize(.small)
            }

            HStack(spacing: 10) {
                Picker(L10n.tr("子目录规则"), selection: $subfolderPolicy) {
                    ForEach(CardImportSubfolderPolicy.allCases, id: \.self) { pol in
                        Text(L10n.tr(pol.title)).tag(pol)
                    }
                }
                .frame(minWidth: 260, maxWidth: 330)

                TextField(L10n.tr("自定义子目录（可选）"), text: $customSubfolder)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11))
            }

            // I07：解析后的完整目标与原地校验提示（非法子目录不会创建任何文件）。
            if let issue = destinationIssue {
                Text("⛔ \(issue)")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(WorkspaceTokens.error)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("\(L10n.tr("解析后的保存位置"))：\(resolvedDestinationPreview.path)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }

            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 5) {
                    Toggle(L10n.tr("跳过同内容重复文件（核对同名、已改名、自动编号）"), isOn: $skipExistingDuplicates)
                    Toggle(L10n.tr("解除副本只读保护锁（不动原卡）"), isOn: $unlockProtectedCopies)
                    Toggle(L10n.tr("导入时将机内保护标为精选"), isOn: $markProtectedAsPicked)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Toggle(L10n.tr("保留机内评级并写入 Phos 旁档"), isOn: $writePhosSidecarForRatings)
                    Toggle(L10n.tr("导入后自动在 Phos 打开目录"), isOn: $openFolderAfterImport)
                    Toggle(L10n.tr("导入完成安全推出存储卡"), isOn: $ejectCardAfterImport)
                        .disabled(activeCardVolume == nil)
                }
            }
            .font(.system(size: 11))

            HStack(spacing: 10) {
                Picker(L10n.tr("重复项处理"), selection: $duplicateHandling) {
                    ForEach(CardImportDuplicateHandling.allCases, id: \.self) { handling in
                        Text(L10n.tr(handling.title)).tag(handling)
                    }
                }
                .frame(minWidth: 250, maxWidth: 330)
                Picker(L10n.tr("跨分类目录重复时"), selection: $crossCategoryPolicy) {
                    ForEach(CardImportCrossCategoryPolicy.allCases, id: \.self) { policy in
                        Text(L10n.tr(policy.title)).tag(policy)
                    }
                }
                .frame(minWidth: 210, maxWidth: 300)
            }
            .font(.system(size: 11))

            Text(duplicateHandling == .skipOnly
                 ? L10n.tr("仅跳过重复：不改本机 JSON/XMP 旁档，人工精选、星级与色标保持原样。")
                 : L10n.tr("合并机内标记：仅补空值/更高星级；本机人工精选与机内淘汰冲突时默认仅跳过并保留本机，JSON 与 XMP 保持原字节。"))
                .font(.system(size: 10.5))
                .foregroundStyle(WorkspaceTokens.secondaryText)
        }
    }

    // MARK: - I03/I04/I05/I07/I08/I14 预检、选项与联动

    private var requestedDestination: URL {
        let trimmed = customSubfolder.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? destinationRoot : destinationRoot.appendingPathComponent(trimmed, isDirectory: true)
    }

    private var resolvedDestinationPreview: URL { CardImportEngine.canonicalURL(requestedDestination) }

    private var destinationIssue: String? {
        if let issue = CardImportEngine.customSubfolderResolutionIssue(customSubfolder, destinationRoot: destinationRoot) {
            return issue
        }
        let options = makeOptions()
        // 目标重叠只与源/目标路径和候选 URL/大小有关；用与列表/预检同一份整组预览结果。
        let probeCandidates = selectionModel.previewCandidates
        return CardImportEngine.destinationOverlapReason(
            candidates: probeCandidates,
            baseDest: resolvedDestinationPreview,
            options: options
        )
    }

    private var pairedLinkage: CardImportPairedLinkage {
        CardImportPairedLinkage(
            syncRatings: syncPairedRatings,
            syncColorLabels: syncPairedColorLabels,
            syncProtection: syncPairedProtection
        )
    }

    private func rebuildBrowsePreselected() {
        rawCandidates = browsePreselectedRaw
        selectedURLs.formIntersection(browsePreselectedRaw.map(\.url))
    }

    private func makeOptions(destination: URL? = nil) -> CardImportOptions {
        CardImportOptions(
            destinationRoot: destination ?? destinationRoot,
            subfolderPolicy: subfolderPolicy,
            customSubfolder: customSubfolder,
            skipExistingDuplicates: skipExistingDuplicates,
            unlockProtectedCopies: unlockProtectedCopies,
            writePhosSidecarForRatings: writePhosSidecarForRatings,
            markProtectedAsPicked: markProtectedAsPicked,
            syncPairedRawJpgRatings: syncPairedRatings,
            openFolderAfterImport: openFolderAfterImport,
            ejectCardAfterImport: ejectCardAfterImport,
            syncPairedColorLabels: syncPairedColorLabels,
            syncPairedProtection: syncPairedProtection,
            mergeDuplicateMetadata: duplicateHandling.mergeMetadata,
            duplicateConflictPolicy: duplicateHandling.conflictPolicy,
            crossCategoryPolicy: crossCategoryPolicy,
            cardVolumes: s.detectedCameraCards
        )
    }

    private var pairedLinkageToggles: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 12) {
                Toggle(isOn: $syncPairedRatings) {
                    Text(L10n.tr("RAW+JPG/HIF 评级联动（仅补空值）"))
                        .font(.system(size: 11))
                }
                .toggleStyle(.checkbox)
                Toggle(isOn: $syncPairedColorLabels) {
                    Text(L10n.tr("联动色标"))
                        .font(.system(size: 11))
                }
                .toggleStyle(.checkbox)
                .disabled(!syncPairedRatings)
                Toggle(isOn: $syncPairedProtection) {
                    Text(L10n.tr("联动保护锁"))
                        .font(.system(size: 11))
                }
                .toggleStyle(.checkbox)
                .disabled(!syncPairedRatings)
            }
            Text(L10n.tr("评级只在配对文件一方为空时补齐；两种非零评级不同不自动改。色标与保护锁默认不联动。联动只作用于本次已勾选的配对子集：取消勾选 RAW 后，只剩的 JPG/HIF 不会再从它取值；派生值在行内标「联动」/链接图标，不冒充机内保护锁定。"))
                .font(.system(size: 10))
                .foregroundStyle(WorkspaceTokens.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func schedulePreflight() {
        preflightTask?.cancel()
        preflight = nil
        guard !importing else { return }
        // §2.1：预检输入 = importCandidates（与列表已勾选行显示、开始导入执行同一份计算）。
        let checked = selectionModel.importCandidates
        guard !checked.isEmpty else {
            preflight = nil
            return
        }
        let options = makeOptions()
        let autoSync = s.autoSyncXMP
        preflightTask = Task {
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled else { return }
            let worker = Task.detached(priority: .utility) {
                CardImportEngine.preflight(candidates: checked, options: options, autoSyncXMP: autoSync)
            }
            let report = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled else { return }
            await MainActor.run { preflight = report }
        }
    }

    private func preflightRows(_ report: CardImportPreflight) -> [(text: String, isError: Bool)] {
        var rows: [(text: String, isError: Bool)] = []
        for item in report.items {
            switch item.outcome {
            case .newFile(let dest, let autoNumbered):
                if autoNumbered {
                    rows.append((text: "• \(item.candidate.fileName) → \(dest.lastPathComponent)：同名不同内容，自动编号新增", isError: false))
                }
            case .duplicate(let existing, let relation, let changes, let conflicts):
                let parent = existing.deletingLastPathComponent().lastPathComponent
                var text = "• \(item.candidate.fileName) ≡ \(parent)/\(existing.lastPathComponent)（\(relation.title)）"
                if !changes.isEmpty { text += " · " + changes.joined(separator: "，") }
                if !conflicts.isEmpty { text += " · ⚠️ " + conflicts.joined(separator: "；") }
                rows.append((text: text, isError: !conflicts.isEmpty))
            }
        }
        return rows
    }

    private var preflightSection: some View {
        WorkspaceFormSection(title: "重复与冲突预检") {
            let report = preflight
            HStack(spacing: 8) {
                Button(L10n.tr("预检重复与冲突")) {
                    schedulePreflight()
                }
                .controlSize(.small)
                if let report {
                    Text("\(L10n.tr("候选")) \(report.totalCandidates) · \(L10n.tr("重复")) \(report.duplicateCount) · \(L10n.tr("冲突")) \(report.conflictCount) · \(L10n.tr("归类")) \(report.reclassifyCount) · \(L10n.tr("自动编号")) \(report.autoNumberCount)")
                        .font(.monospacedDigit(.system(size: 11))())
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                } else {
                    Text(L10n.tr("导入前先预检：列出重复、冲突与自动编号结果；预检不改动磁盘。"))
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                }
                Spacer()
            }
            if let report {
                if let blocked = report.blockingReason {
                    Text("⛔ \(blocked)")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(WorkspaceTokens.error)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    let rows = preflightRows(report)
                    if rows.isEmpty {
                        Text(L10n.tr("未发现同名/同内容重复；将全部作为新文件导入。"))
                            .font(.system(size: 11))
                            .foregroundStyle(WorkspaceTokens.secondaryText)
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                                    Text(row.text)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(row.isError ? WorkspaceTokens.error : WorkspaceTokens.secondaryText)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                        .frame(maxHeight: 96)
                    }
                    Text(L10n.tr("已按文件大小分桶并核对同内容（含全目录、分类子目录）；仅对同大小文件计算校验值，不改动磁盘。"))
                        .font(.system(size: 10))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                }
            }
        }
    }

    private func clearImportReport() {
        importFailedItems = []
        importConflictItems = []
        importNotices = []
        importRemainingCandidates = []
        importReport = nil
        importReceipt = nil
        statusFeedback = nil
        feedbackIsError = false
    }

    private func retryFailedItems() {
        resumeImport(importFailedItems.map(\.candidate))
    }

    private func continueRemainingImport() {
        resumeImport(importRemainingCandidates)
    }

    private func resumeImport(_ targets: [CardImportCandidate]) {
        guard !importing, !targets.isEmpty, let report = importReport else { return }
        guard report.source.url.standardizedFileURL == selectedSourceURL?.standardizedFileURL,
              report.settings == userOptions, report.syncXMP == s.autoSyncXMP,
              report.card?.id == activeCardVolume?.id, report.pathsMatch else {
            reportChangedLocation()
            return
        }
        startImport(checked: targets, continuing: importReceipt)
    }

    private func reportChangedLocation() {
        clearImportReport()
        feedbackIsError = true
        statusFeedback = L10n.tr("来源、目标或导入设置已改变。请重新选择并扫描，未执行导入或推出。")
    }

    private func triggerScan(for root: URL?, force: Bool = false) {
        guard let root else {
            clearImportReport()
            scanGeneration &+= 1
            scannedSource = nil
            indexTask?.cancel()
            indexTask = nil
            scanTask?.cancel()
            scanTask = nil
            activeScanPath = nil
            indexingDates = false
            dateIndex = nil
            selectedDays = []
            scannedByDay = [:]
            scannedDaysComplete = []
            collapsedDays = []
            rawCandidates = []
            selectedURLs = []
            scanCompleted = 0
            scanTotal = 0
            scanning = false
            return
        }

        let path = root.standardizedFileURL.path
        if !force && activeScanPath == path && scannedSource?.stillMatches == true && (indexingDates || dateIndex != nil) {
            return
        }

        clearImportReport()
        scannedSource = OrganizeDirectoryIdentity(root)
        indexTask?.cancel()
        scanTask?.cancel()
        scanTask = nil
        scanGeneration &+= 1
        let gen = scanGeneration

        activeScanPath = path
        indexingDates = true
        dateIndex = nil
        selectedDays = []
        scannedByDay = [:]
        scannedDaysComplete = []
        collapsedDays = []
        rawCandidates = []
        selectedURLs = []
        scanCompleted = 0
        scanTotal = 0
        scanning = false
        statusFeedback = nil

        indexTask = Task {
            let idx = await Task.detached(priority: .userInitiated) {
                CardDirectoryScanner.scanDateIndex(rootURL: root, recursive: true)
            }.value

            await MainActor.run {
                guard gen == scanGeneration, !Task.isCancelled else { return }
                indexingDates = false
                dateIndex = idx
                guard let idx else { return }

                let initialDays: Set<String>
                if let wanted = s.activeCardImportDay {
                    s.activeCardImportDay = nil
                    if idx.dateFolders.contains(where: { $0.day == wanted }) {
                        initialDays = [wanted]
                    } else if let latest = idx.dateFolders.first {
                        initialDays = [latest.day]
                    } else {
                        initialDays = []
                    }
                } else if let latest = idx.dateFolders.first {
                    initialDays = [latest.day]
                } else {
                    initialDays = []
                }
                selectedDays = initialDays

                for folder in idx.dateFolders where initialDays.contains(folder.day) {
                    if scannedByDay[folder.day] == nil {
                        scannedByDay[folder.day] = folder.files.map {
                            CardImportEngine.makePlaceholderCandidate(from: $0, volumeReadOnly: idx.volumeReadOnly)
                        }
                    }
                    for f in folder.files {
                        selectedURLs.insert(f.url)
                    }
                }
                rebuildCandidatesFromSelectedDays()
                scanSelectedDaysIfNeeded()
            }
        }
    }

    private func toggleDaySelection(_ day: String) {
        guard let idx = dateIndex else { return }
        if selectedDays.contains(day) {
            selectedDays.remove(day)
            if let folder = idx.dateFolders.first(where: { $0.day == day }) {
                for f in folder.files { selectedURLs.remove(f.url) }
            }
        } else {
            selectedDays.insert(day)
            if let folder = idx.dateFolders.first(where: { $0.day == day }) {
                if scannedByDay[day] == nil {
                    scannedByDay[day] = folder.files.map {
                        CardImportEngine.makePlaceholderCandidate(from: $0, volumeReadOnly: idx.volumeReadOnly)
                    }
                }
                for f in folder.files { selectedURLs.insert(f.url) }
            }
        }
        rebuildCandidatesFromSelectedDays()
        scanSelectedDaysIfNeeded()
    }

    private func selectSingleDay(_ day: String) {
        guard let idx = dateIndex, selectedDays != [day] else { return }
        selectedDays = [day]
        selectedURLs = []
        if let folder = idx.dateFolders.first(where: { $0.day == day }) {
            if scannedByDay[day] == nil {
                scannedByDay[day] = folder.files.map {
                    CardImportEngine.makePlaceholderCandidate(from: $0, volumeReadOnly: idx.volumeReadOnly)
                }
            }
            for f in folder.files { selectedURLs.insert(f.url) }
        }
        rebuildCandidatesFromSelectedDays()
        scanSelectedDaysIfNeeded()
    }

    private func selectLatestDayOnly() {
        guard let latest = dateIndex?.dateFolders.first else { return }
        selectSingleDay(latest.day)
    }

    private func selectAllDays() {
        guard let idx = dateIndex else { return }
        for folder in idx.dateFolders {
            let wasSelected = selectedDays.contains(folder.day)
            selectedDays.insert(folder.day)
            if scannedByDay[folder.day] == nil {
                scannedByDay[folder.day] = folder.files.map {
                    CardImportEngine.makePlaceholderCandidate(from: $0, volumeReadOnly: idx.volumeReadOnly)
                }
            }
            if !wasSelected {
                for f in folder.files { selectedURLs.insert(f.url) }
            }
        }
        rebuildCandidatesFromSelectedDays()
        scanSelectedDaysIfNeeded()
    }

    private func scanSelectedDaysIfNeeded() {
        guard let idx = dateIndex else { return }
        let pendingFolders = idx.dateFolders.filter { selectedDays.contains($0.day) && !scannedDaysComplete.contains($0.day) }

        scanTask?.cancel()
        scanTask = nil

        guard !pendingFolders.isEmpty else {
            scanning = false
            scanCompleted = 0
            scanTotal = 0
            rebuildCandidatesFromSelectedDays()
            return
        }

        let gen = scanGeneration
        let totalToScan = pendingFolders.reduce(0) { $0 + $1.files.count }
        scanning = true
        scanCompleted = 0
        scanTotal = totalToScan

        scanTask = Task {
            var completedBefore = 0
            for dayFolder in pendingFolders {
                if Task.isCancelled { return }
                let baseDone = completedBefore
                let folderRes = await CardImportEngine.scanEntriesStreaming(
                    entries: dayFolder.files,
                    sidecarMap: idx.sidecarMap,
                    volumeReadOnly: idx.volumeReadOnly,
                    syncPairedRatings: false,
                    concurrency: 4
                ) { progress in
                    Task { @MainActor in
                        guard gen == scanGeneration else { return }
                        scannedByDay[dayFolder.day] = progress.rawCandidates
                        scanCompleted = min(totalToScan, baseDone + progress.completed)
                        scanTotal = totalToScan
                        rebuildCandidatesFromSelectedDays()
                    }
                }
                if Task.isCancelled { return }
                await MainActor.run {
                    guard gen == scanGeneration, !Task.isCancelled else { return }
                    scannedByDay[dayFolder.day] = folderRes
                    scannedDaysComplete.insert(dayFolder.day)
                    rebuildCandidatesFromSelectedDays()
                }
                completedBefore += dayFolder.files.count
            }

            await MainActor.run {
                guard gen == scanGeneration, !Task.isCancelled else { return }
                scanning = false
                rebuildCandidatesFromSelectedDays()
            }
        }
    }

    private func rebuildCandidatesFromSelectedDays() {
        guard let idx = dateIndex else {
            rawCandidates = []
            return
        }
        var combined: [CardImportCandidate] = []
        for folder in idx.dateFolders where selectedDays.contains(folder.day) {
            if let list = scannedByDay[folder.day] {
                combined.append(contentsOf: list)
            } else {
                combined.append(contentsOf: folder.files.map {
                    CardImportEngine.makePlaceholderCandidate(from: $0, volumeReadOnly: idx.volumeReadOnly)
                })
            }
        }
        // §2.1：rawCandidates 始终保持磁盘原值；整组预览与待写入值都由 selectionModel 从这里重算。
        rawCandidates = combined
    }

    private func startImport(checked: [CardImportCandidate], continuing previous: ImportReceipt? = nil) {
        guard !checked.isEmpty, !importing, !indexingDates, !scanning else { return }
        guard let source = scannedSource, source.url.standardizedFileURL == selectedSourceURL?.standardizedFileURL,
              source.pinnedExistingDirectory, source.stillMatches,
              destinationIssue == nil else {
            reportChangedLocation()
            return
        }
        let options = makeOptions()
        let syncXMP = s.autoSyncXMP
        let cardToEject = activeCardVolume
        let context = ImportContext(
            source: source, destination: OrganizeDirectoryIdentity(requestedDestination),
            settings: userOptions, card: cardToEject, volume: cardToEject.map { OrganizeDirectoryIdentity($0.volumeURL) },
            syncXMP: syncXMP
        )
        preflightTask?.cancel()
        preflight = nil
        importReport = context
        feedbackIsError = false
        let cancellation = WorkspaceCancellation()
        importCancellation = cancellation
        importing = true
        importCancelling = false
        importFailedItems = []
        importConflictItems = []
        importNotices = []
        importRemainingCandidates = []
        progressCompleted = 0
        progressTotal = checked.count
        progressFileName = checked.first?.fileName ?? ""
        statusFeedback = nil

        #if PHOS_APP_TESTING
        let probe = s.testImportProgress
        #endif
        importTask = Task.detached(priority: .userInitiated) {
            do {
                let latest = try CardImportEngine.execute(
                    candidates: checked,
                    options: options,
                    autoSyncXMP: syncXMP,
                    shouldCancel: { cancellation.cancelled || Task.isCancelled || !context.pathsMatch }
                ) { done, total, name in
                    Task { @MainActor in
                        guard importCancellation === cancellation, !cancellation.cancelled else { return }
                        progressCompleted = done
                        progressTotal = total
                        progressFileName = name
                    }
                    #if PHOS_APP_TESTING
                    probe?(done)
                    #endif
                }

                let receipt = previous?.adding(latest, attempted: checked) ?? ImportReceipt(original: checked, result: latest)
                let res = receipt.result
                let byURL = Dictionary(receipt.original.map { ($0.url, $0) }, uniquingKeysWith: { a, _ in a })
                await MainActor.run {
                    guard importCancellation === cancellation else { return }
                    importReceipt = receipt
                    importing = false
                    importCancelling = false
                    importCancellation = nil
                    importTask = nil

                    let matchingSource = selectedSourceURL?.standardizedFileURL == context.source.url.standardizedFileURL
                        && context.pathsMatch && cardToEject?.id == activeCardVolume?.id
                    importFailedItems = res.failed.compactMap { entry in
                        guard let cand = byURL[entry.url] else { return nil }
                        return (candidate: cand, reason: entry.reason)
                    }
                    importConflictItems = res.duplicateConflicts
                    importNotices = res.notices
                    importRemainingCandidates = res.wasCancelled ? res.remainingCandidates : []

                    if matchingSource && !cancellation.cancelled && !res.wasCancelled && res.failed.isEmpty && options.openFolderAfterImport, let target = res.recommendedOpenTarget {
                        s.openFolder(target.folder, includeSubfolders: target.enableSubfolders)
                    }

                    // I06/I13：自动推出判定统一走 engine helper：失败/取消/无新增都保留卡，只有成功且有新增才推出。
                    let disposition = CardImportEngine.ejectDisposition(for: res, requested: options.ejectCardAfterImport)
                    var ejectNote: String? = nil
                    switch disposition {
                    case .notRequested:
                        break
                    case .eject:
                        if !matchingSource || cancellation.cancelled || !context.pathsMatch {
                            ejectNote = L10n.tr("来源已改变或操作已取消，未执行自动推出。")
                        } else if let card = cardToEject {
                            let ejected = s.ejectCameraCard(card)
                            ejectNote = CardImportEngine.ejectSummaryNote(
                                for: .eject, cardName: card.name,
                                ejectSucceeded: ejected, failureReason: s.workflowError
                            )
                        } else {
                            ejectNote = "未检测到可推出的存储卡，未执行自动推出"
                        }
                    case .keepNoNewFiles, .keepFailed, .keepCancelled:
                        ejectNote = CardImportEngine.ejectSummaryNote(
                            for: disposition, cardName: cardToEject?.name ?? ""
                        )
                    }

                    let metaPart = res.metadataUpdated > 0 ? " · \(L10n.tr("更新元数据")) \(res.metadataUpdated)" : ""
                    let cancelPart = latest.wasCancelled ? L10n.tr("已取消 · ") : ""
                    var summary = "\(cancelPart)\(L10n.tr("已导入")) \(res.importedURLs.count) · \(L10n.tr("跳过重复")) \(res.skippedDuplicates)\(metaPart) · \(L10n.tr("失败")) \(res.failed.count)"
                    if !res.reclassifiedURLs.isEmpty {
                        summary += " · \(L10n.tr("归类")) \(res.reclassifiedURLs.count)"
                    }
                    if res.wasCancelled {
                        let done = receipt.original.count - res.remainingCandidates.count
                        summary += " · \(L10n.tr("已完成")) \(done)/\(receipt.original.count) · \(L10n.tr("剩余")) \(res.remainingCandidates.count) \(L10n.tr("张未导入"))"
                    }
                    if let ejectNote { summary += " · " + L10n.tr(ejectNote) }
                    if !matchingSource {
                        clearImportReport()
                        summary += " · " + L10n.tr("来源或目标已改变。请重新扫描后再导入。")
                    } else {
                        // Bind the retry to the actual directory after a first run created it.
                        importReport = ImportContext(
                            source: source, destination: OrganizeDirectoryIdentity(requestedDestination),
                            settings: context.settings, card: cardToEject, volume: context.volume, syncXMP: syncXMP
                        )
                    }
                    feedbackIsError = !matchingSource || !res.failed.isEmpty
                    statusFeedback = summary
                    s.status = summary
                    if matchingSource && res.failed.isEmpty && !res.wasCancelled && !cancellation.cancelled {
                        dismiss()
                    } else {
                        schedulePreflight()
                    }
                }
            } catch {
                await MainActor.run {
                    importing = false
                    importCancelling = false
                    importCancellation = nil
                    importTask = nil
                    clearImportReport()
                    feedbackIsError = true
                    statusFeedback = L10n.tr("存储卡导入失败：\(error.localizedDescription)")
                    schedulePreflight()
                }
            }
        }
    }
}
