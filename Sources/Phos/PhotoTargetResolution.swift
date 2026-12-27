import Foundation
import AppKit

/// 批量导出 XMP 旁档作用范围
enum XMPBatchExportScope: String, CaseIterable, Sendable {
    case selected
    case filtered
    case all

    var title: String {
        switch self {
        case .selected: return "仅导出所选照片"
        case .filtered: return "导出当前筛选结果"
        case .all:      return "导出当前文件夹全部照片"
        }
    }
}

/// 单选/多选目标的聚合标记三态（避免多选下以 currentIndex 为基准发生反向翻转）
struct TargetTagSummary: Equatable, Sendable {
    let targetCount: Int
    let uniformRating: Int?
    let hasMixedRatings: Bool
    let minimumRating: Int
    let maximumRating: Int

    // A mixed selection of 3★ and 5★ shares its first three filled stars.
    func includesStar(_ star: Int) -> Bool { minimumRating >= star }
    func hasPartialStar(_ star: Int) -> Bool { minimumRating < star && star <= maximumRating }
    let allPicked: Bool
    let somePicked: Bool
    let allRejected: Bool
    let someRejected: Bool
    let uniformColorLabel: ColorLabel?
    let hasMixedColorLabels: Bool
    let commonKeywords: [String]
    let partialKeywords: [String]
    let readOnlyCount: Int

    var isEmpty: Bool { targetCount == 0 }

    static let empty = TargetTagSummary(
        targetCount: 0,
        uniformRating: nil,
        hasMixedRatings: false,
        minimumRating: 0, maximumRating: 0,
        allPicked: false,
        somePicked: false,
        allRejected: false,
        someRejected: false,
        uniformColorLabel: nil,
        hasMixedColorLabels: false,
        commonKeywords: [],
        partialKeywords: [],
        readOnlyCount: 0
    )

    static func summarize(_ targets: [PhotoItem]) -> TargetTagSummary {
        guard let first = targets.first else { return .empty }
        let ratings = Set(targets.map(\.rating))
        let pickedCount = targets.filter(\.picked).count
        let rejectedCount = targets.filter(\.rejected).count
        let labels = Set(targets.map(\.colorLabel))

        var keywordCounts: [String: Int] = [:]
        var keywordOrder: [String] = []
        for item in targets {
            var seenInItem = Set<String>()
            for kw in item.keywords where seenInItem.insert(kw).inserted {
                if keywordCounts[kw] == nil { keywordOrder.append(kw) }
                keywordCounts[kw, default: 0] += 1
            }
        }
        let common = keywordOrder.filter { keywordCounts[$0] == targets.count }
        let partial = keywordOrder.filter {
            let c = keywordCounts[$0] ?? 0
            return c > 0 && c < targets.count
        }

        return TargetTagSummary(
            targetCount: targets.count,
            uniformRating: ratings.count == 1 ? first.rating : nil,
            hasMixedRatings: ratings.count > 1,
            minimumRating: ratings.min() ?? 0, maximumRating: ratings.max() ?? 0,
            allPicked: pickedCount == targets.count,
            somePicked: pickedCount > 0 && pickedCount < targets.count,
            allRejected: rejectedCount == targets.count,
            someRejected: rejectedCount > 0 && rejectedCount < targets.count,
            uniformColorLabel: labels.count == 1 ? first.colorLabel : nil,
            hasMixedColorLabels: labels.count > 1,
            commonKeywords: common,
            partialKeywords: partial,
            readOnlyCount: 0
        )
    }
}

/// 删除/移入废纸篓操作的目标拆分（明确分离磁盘原片、随原片级联移除的虚拟副本与独立选中的虚拟副本）
struct FileOperationTargetSummary: Equatable, Sendable {
    let originalItems: [PhotoItem]
    let originalFileURLs: [URL]
    let cascadedVirtualCopyIDs: [UUID]
    let standaloneVirtualCopyIDs: [UUID]

    var isEmpty: Bool {
        originalFileURLs.isEmpty && standaloneVirtualCopyIDs.isEmpty
    }

    var totalAffectedLibraryItems: Int {
        originalItems.count + cascadedVirtualCopyIDs.count + standaloneVirtualCopyIDs.count
    }

    var hasVirtualCopiesOnly: Bool {
        originalFileURLs.isEmpty && !standaloneVirtualCopyIDs.isEmpty
    }

    var allTrashableIDs: [UUID] {
        originalItems.map(\.id) + cascadedVirtualCopyIDs + standaloneVirtualCopyIDs
    }

    var confirmationTitle: String {
        hasVirtualCopiesOnly ? "确认删除虚拟副本" : "确认移入废纸篓"
    }

    var confirmButtonTitle: String {
        hasVirtualCopiesOnly ? "删除虚拟副本" : "移入废纸篓"
    }

    var confirmationMessage: String {
        if hasVirtualCopiesOnly {
            return "选中的均为虚拟副本：仅从目录与旁档中移除 \(standaloneVirtualCopyIDs.count) 个虚拟副本，不会将磁盘原片移入废纸篓。"
        }
        let vcTotal = cascadedVirtualCopyIDs.count + standaloneVirtualCopyIDs.count
        if vcTotal > 0 {
            return "将把 \(originalFileURLs.count) 个原片文件连同私有旁档移至系统废纸篓，并一并移除 \(vcTotal) 个关联或选中的虚拟副本。"
        }
        return "将把选中的 \(originalFileURLs.count) 个原片文件连同私有旁档安全移至系统废纸篓，可从废纸篓找回。"
    }
}

#if !PHOS_TESTING || PHOS_APP_TESTING
@MainActor
extension AppState {
    /// 当前筛选与搜索可见的所有照片（保持当前排序顺序）
    var visiblePhotos: [PhotoItem] {
        visiblePhotoIndices.compactMap { items.indices.contains($0) ? items[$0] : nil }
    }

    /// 仅返回落在当前可见集合内的多选照片（修复筛选后隐藏勾选项仍被静默批处理）
    var visibleSelectedPhotos: [PhotoItem] {
        guard !selectedPhotos.isEmpty else { return [] }
        return visiblePhotos.filter { selectedPhotos.contains($0.id) }
    }

    /// 已被用户勾选但被当前筛选/搜索隐藏的照片数量
    var hiddenSelectedPhotoCount: Int {
        guard !selectedPhotos.isEmpty else { return 0 }
        let visSet = visiblePhotoIDSet
        return items.filter { selectedPhotos.contains($0.id) && !visSet.contains($0.id) }.count
    }

    /// 仅当 currentIndex 处于当前可见集合中时才返回当前聚焦照片
    var visibleCurrentPhoto: PhotoItem? {
        guard items.indices.contains(currentIndex) else { return nil }
        let cur = items[currentIndex]
        return visiblePhotoIDSet.contains(cur.id) ? cur : nil
    }

    /// 统一主操作目标：只要当前筛选内存在多选，就完全作用于多选集合；否则回退到当前可见聚焦照
    var activeTargetPhotos: [PhotoItem] {
        let visSelected = visibleSelectedPhotos
        if !visSelected.isEmpty { return visSelected }
        return visibleCurrentPhoto.map { [$0] } ?? []
    }

    /// 右键上下文统一解析：右击在可见勾选项内则作用于整组可见勾选项；右击在外部则只作用于被右击那一张
    func contextTargetPhotos(forAnchor anchorID: UUID) -> [PhotoItem] {
        let visSelected = visibleSelectedPhotos
        if visSelected.contains(where: { $0.id == anchorID }) {
            return visSelected
        }
        if let anchorItem = items.first(where: { $0.id == anchorID }) {
            return [anchorItem]
        }
        return []
    }

    /// B10：用户点按「定位对应主片」时，把给定虚拟副本对应的原片明确勾选；
    /// 只在用户显式点按时调用，不会隐式把虚拟副本选择扩大成主片。
    @discardableResult
    func selectOriginalMasters(forVirtualCopies copies: [PhotoItem]) -> Int {
        let paths = Set(copies.filter(\.isVirtualCopy).map { Self.canonicalPathKey($0.url) })
        guard !paths.isEmpty else { return 0 }
        let masters = items.filter { !$0.isVirtualCopy && paths.contains(Self.canonicalPathKey($0.url)) }
        guard !masters.isEmpty else { return 0 }
        pendingOrganizePhotoIDs = nil
        selectedPhotos = Set(masters.map(\.id))
        if let first = masters.first, let idx = items.firstIndex(where: { $0.id == first.id }) {
            _ = select(idx)
        }
        return masters.count
    }

    /// 清除不在当前可见集合中的隐藏多选
    func clearHiddenSelectedPhotos() {
        let visSet = visiblePhotoIDSet
        selectedPhotos.formIntersection(visSet)
    }

    func canMarkPhoto(_ item: PhotoItem) -> Bool {
        metadataActionsAvailable && !isSourceProtected && !(sidecarReadFailed && item.url == current?.url)
    }

    var canMutateActiveTargets: Bool {
        let targets = activeTargetPhotos
        guard !isSourceProtected, !targets.isEmpty, metadataActionsAvailable else { return false }
        if sidecarReadFailed && targets.allSatisfy({ $0.url == current?.url }) {
            return false
        }
        return true
    }

    /// 检查单选框目标与当前状态的一致性汇总
    var activeTargetTagSummary: TargetTagSummary {
        TargetTagSummary.summarize(activeTargetPhotos)
    }

    /// 拆分即将移入废纸篓或移除的虚拟副本目标，避免数量混算或静默失败
    func fileOperationSummary(for ids: [UUID]) -> FileOperationTargetSummary {
        guard !ids.isEmpty else {
            return FileOperationTargetSummary(
                originalItems: [],
                originalFileURLs: [],
                cascadedVirtualCopyIDs: [],
                standaloneVirtualCopyIDs: []
            )
        }
        let idSet = Set(ids)
        var originalItems: [PhotoItem] = []
        var originalURLs: [URL] = []
        var originalKeySet = Set<String>()

        for it in items where idSet.contains(it.id) && !it.isVirtualCopy {
            let key = Self.canonicalPathKey(it.url)
            if originalKeySet.insert(key).inserted {
                originalItems.append(it)
                originalURLs.append(it.url)
            }
        }

        var cascadedVCIDs: [UUID] = []
        var standaloneVCIDs: [UUID] = []
        for it in items where it.isVirtualCopy {
            let parentKey = Self.canonicalPathKey(it.url)
            if originalKeySet.contains(parentKey) {
                cascadedVCIDs.append(it.id)
            } else if idSet.contains(it.id) {
                standaloneVCIDs.append(it.id)
            }
        }

        return FileOperationTargetSummary(
            originalItems: originalItems,
            originalFileURLs: originalURLs,
            cascadedVirtualCopyIDs: cascadedVCIDs,
            standaloneVirtualCopyIDs: standaloneVCIDs
        )
    }

    /// 仅删除指定的虚拟副本（不删除原片）
    @discardableResult
    func deleteVirtualCopies(ids: [UUID]) -> Int {
        guard !sidecarReadFailed, !jobRunning, !cropMode, !ids.isEmpty else { return 0 }
        let targetSet = Set(ids)
        let vcItems = items.filter { targetSet.contains($0.id) && $0.isVirtualCopy && $0.virtualCopyID != nil }
        guard !vcItems.isEmpty, requireWritablePhotos(vcItems.lazy.map(\.url)) else { return 0 }

        var copyIDsByPath: [String: (url: URL, copyIDs: Set<UUID>)] = [:]
        for it in vcItems {
            guard let vcID = it.virtualCopyID else { continue }
            let key = Self.canonicalPathKey(it.url)
            var entry = copyIDsByPath[key] ?? (url: it.url, copyIDs: [])
            entry.copyIDs.insert(vcID)
            copyIDsByPath[key] = entry
        }

        var removedItemIDs = Set<UUID>()
        var failures: [String] = []
        for (_, group) in copyIDsByPath {
            do {
                let (base, removedCopies) = try SidecarStore.transaction(for: group.url) { existing in
                    guard var base = existing else { throw CocoaError(.fileReadNoSuchFile) }
                    let removed = base.virtualCopies.filter { group.copyIDs.contains($0.id) }
                    base.virtualCopies.removeAll { group.copyIDs.contains($0.id) }
                    return (removed.isEmpty ? nil : base, (base, removed))
                }
                for copy in removedCopies {
                    deletedVirtualCopies.append((url: group.url, copy: copy))
                }
                if deletedVirtualCopies.count > 16 {
                    deletedVirtualCopies.removeFirst(deletedVirtualCopies.count - 16)
                }
                workMetrics.increment("sidecarWrite")
                invalidateVirtualCopyParamsCache(for: Array(group.copyIDs), at: group.url)
                if let cur = current, Self.canonicalPathKey(cur.url) == Self.canonicalPathKey(group.url) {
                    currentVirtualCopies = base.virtualCopies
                }
                for it in vcItems where Self.canonicalPathKey(it.url) == Self.canonicalPathKey(group.url) {
                    removedItemIDs.insert(it.id)
                }
            } catch {
                failures.append("\(group.url.lastPathComponent)：\(error.localizedDescription)")
            }
        }
        if !removedItemIDs.isEmpty {
            let preferID = current.flatMap { cur in
                removedItemIDs.contains(cur.id)
                    ? items.first(where: { Self.canonicalPathKey($0.url) == Self.canonicalPathKey(cur.url) && !$0.isVirtualCopy })?.id
                    : cur.id
            }
            removeLibraryItems(removedItemIDs, prefer: preferID)
            status = "已删除 \(removedItemIDs.count) 个虚拟副本"
        }
        if !failures.isEmpty {
            workflowError = "部分虚拟副本删除失败：\n" + failures.joined(separator: "\n")
        }
        return removedItemIDs.count
    }

}

extension PhotoItem {
    func acceptsCullMark(picking: Bool, overwrite: Bool) -> Bool {
        guard !isVirtualCopy else { return false }
        if picking { return !picked && (overwrite || !rejected) }
        return !rejected && (overwrite || (!picked && !cameraProtected && persistedRating == 0 && colorLabel == .none))
    }
}

struct CullActions {
    typealias Checks = [UUID: PhotoMetadataRequest.CullCheck]
    var picks = Checks()
    var defects = Checks()
    var nonBest = Checks()
    var protectedBursts = false
    var menuKey: String { "\(picks.count)-\(defects.count)-\(nonBest.count)-\(protectedBursts)" }
    var pickTitle: String { String(format: L10n.tr("一键精选最佳照片（%d 张）"), picks.count) }
    var defectTitle: String { String(format: L10n.tr("一键淘汰闭眼/跑焦（%d 张）"), defects.count) }
    var burstTitle: String { String(format: L10n.tr("一键淘汰连拍非最佳帧（%d 张）"), nonBest.count) }
    var protectedTitle: String { L10n.tr("没有可靠最佳帧的连拍已保留") }
}

/// Target IDs are captured at key-down. A later click or filter change cannot retarget a queued action.
/// Work is serialized per window, with a short per-file critical section shared by all windows.
struct PhotoMetadataRequest: Sendable {
    struct CullCheck: Sendable {
        let source: String?
        let winner: URL?
        let winnerIdentity: String?

        func stillValid(for item: PhotoItem) -> Bool {
            if let source, OrganizeDirectoryIdentity.fileID(item.url) != source { return false }
            guard let winner else { return true }
            guard let current = OrganizeDirectoryIdentity.fileID(winner),
                  winnerIdentity == nil || winnerIdentity == current,
                  let record = try? SidecarStore.editingRecord(for: winner, cameraModel: ""),
                  !record.rejected else { return false }
            return true
        }
    }
    struct Mark: Equatable, Sendable {
        let picked: Bool
        let rejected: Bool
    }
    struct Restoration: Sendable {
        let before: Mark
        let after: Mark
        let fileName: String
        var sourceIdentity: String?
    }
    enum Action: Sendable {
        case rate(Int, toggle: Bool)
        case step(Int)
        case pick(Bool?)
        case reject(Bool?)
        case label(ColorLabel, toggle: Bool)
        case keyword(String, adding: Bool)
        case cull(picking: Bool, overwrite: Bool, checks: [UUID: CullCheck] = [:])
        case restore([UUID: Restoration])
    }
    let ids: Set<UUID>
    let title: String
    let action: Action
    var isKeyword: Bool { if case .keyword = action { return true }; return false }

    struct Patch: Sendable {
        let item: PhotoItem
        let saved: Sidecar
        let undo: Restoration?
        let written: Bool
    }
    struct Output: Sendable {
        var patches: [Patch] = []
        var failed: [String] = []
        var skipped = Set<UUID>()
        var xmpOK: [URL] = []
        var xmpPending: [URL] = []
        var cancelled = false
    }

    func process(_ targets: [PhotoItem], syncing: Bool, lockedURL: URL?, cancellation: WorkspaceCancellation,
                 progress: @Sendable (Int) -> Void) -> Output {
        var out = Output()
        var siblingIndex = XMPSidecar.SiblingIndex()
        var last = CFAbsoluteTimeGetCurrent()
        for (i, original) in targets.enumerated() {
            if cancellation.cancelled || Task.isCancelled { out.cancelled = true; break }
            defer {
                let now = CFAbsoluteTimeGetCurrent()
                if now - last >= 0.08 { progress(i + 1); last = now }
            }
            guard original.url != lockedURL else {
                out.failed.append(original.displayName + " — " + L10n.tr("旁档损坏，只读保护中"))
                continue
            }
            do {
                try SidecarStore.withWriteLock {
                    let url = original.url
                    let patch: Patch? = try SidecarStore.editingTransaction(for: url, cameraModel: original.cameraModel) { base in
                        var record = base
                        var item = original
                        let copyIndex = original.virtualCopyID.flatMap { id in record.virtualCopies.firstIndex { $0.id == id } }
                        if let i = copyIndex {
                            let vc = record.virtualCopies[i]
                            item.rating = vc.rating; item.picked = vc.picked; item.rejected = vc.rejected; item.colorLabel = vc.colorLabel
                            item.ratingIsDisplayFill = false
                        } else if original.isVirtualCopy && !isKeyword {
                            throw CocoaError(.fileReadNoSuchFile)
                        } else if !original.isVirtualCopy {
                            if !FileManager.default.fileExists(atPath: SidecarStore.existingURL(for: url).path),
                               !FileManager.default.fileExists(atPath: XMPSidecar.url(for: url).path) {
                                // Keep camera-embedded tags when creating the first local sidecar.
                                // 展示补星不是机内原始星级：首个旁档写持久值（0），不写界面上的 4。
                                record.rating = item.persistedRating; record.picked = item.picked; record.rejected = item.rejected
                                record.colorLabel = item.colorLabel; record.keywords = item.keywords
                            }
                            // 磁盘仍为 0★ 且本片只是配对展示补星时保留展示星（仅内存，不落盘）。
                            if !(item.ratingIsDisplayFill && record.rating == 0) {
                                item.rating = record.rating
                                item.ratingIsDisplayFill = false
                            }
                            item.picked = record.picked
                            item.rejected = record.rejected; item.colorLabel = record.colorLabel
                        }
                        item.keywords = record.keywords
                        let before = Mark(picked: item.picked, rejected: item.rejected)
                        var undo: Restoration?
                        var write = true
                        switch action {
                        case .keyword(let word, let adding):
                            if adding {
                                if !item.keywords.contains(word) { item.keywords.append(word) }
                            } else { item.keywords.removeAll { $0 == word } }
                            write = item.keywords != record.keywords
                            record.keywords = item.keywords
                        case .rate(let value, _):
                            item.rating = value
                            item.ratingIsDisplayFill = false
                        case .step(let delta):
                            item.rating = min(max(item.rating + delta, 0), 5)
                            item.ratingIsDisplayFill = false
                        case .pick(let value):
                            item.picked = value ?? true
                            if item.picked { item.rejected = false }
                        case .reject(let value):
                            item.rejected = value ?? true
                            if item.rejected { item.picked = false }
                        case .label(let value, _): item.colorLabel = value
                        case .cull(let picking, let overwrite, let checks):
                            let next = Mark(picked: picking, rejected: !picking)
                            let check = checks[item.id]
                            guard before != next, item.acceptsCullMark(picking: picking, overwrite: overwrite),
                                  check?.stillValid(for: item) != false else {
                                return (nil, nil)
                            }
                            undo = Restoration(before: before, after: next, fileName: item.displayName, sourceIdentity: check?.source)
                            item.picked = next.picked; item.rejected = next.rejected
                        case .restore(let states):
                            guard let restoration = states[item.id], before == restoration.after,
                                  restoration.sourceIdentity == nil || restoration.sourceIdentity == OrganizeDirectoryIdentity.fileID(item.url) else {
                                return (nil, nil)
                            }
                            item.picked = restoration.before.picked; item.rejected = restoration.before.rejected
                        }
                        if !isKeyword {
                            if let i = copyIndex {
                                record.virtualCopies[i].rating = item.persistedRating
                                record.virtualCopies[i].picked = item.picked
                                record.virtualCopies[i].rejected = item.rejected
                                record.virtualCopies[i].colorLabel = item.colorLabel
                            } else {
                                record.rating = item.persistedRating; record.picked = item.picked
                                record.rejected = item.rejected; record.colorLabel = item.colorLabel
                            }
                        }
                        let patch = Patch(item: item, saved: record, undo: undo, written: write)
                        return (write ? record : nil, patch)
                    }
                    guard let patch else { out.skipped.insert(original.id); return }
                    out.patches.append(patch)
                    if patch.written && syncing && (!original.isVirtualCopy || isKeyword) {
                        let record = patch.saved
                        do {
                            try XMPSidecar.write(record, for: url, sharedStem: siblingIndex.hasSibling(url))
                            out.xmpOK.append(url)
                        } catch { out.xmpPending.append(url) }
                    }
                }
            } catch { out.failed.append("\(original.displayName) — \(error.localizedDescription)") }
        }
        return out
    }

    func resolved(for targets: [PhotoItem]) -> Self {
        let value: Action
        switch action {
        case .rate(let rating, true):
            value = .rate(targets.allSatisfy { $0.rating == rating } ? 0 : rating, toggle: false)
        case .pick(nil): value = .pick(!targets.allSatisfy(\.picked))
        case .reject(nil): value = .reject(!targets.allSatisfy(\.rejected))
        case .label(let label, true):
            value = .label(targets.allSatisfy { $0.colorLabel == label } ? .none : label, toggle: false)
        default: return self
        }
        return Self(ids: ids, title: title, action: value)
    }
}

@MainActor
extension AppState {
    /// The foreground image and a single checked image may be different photos.
    var markingMenuScope: String {
        let count = visibleSelectedPhotos.count
        guard count != 0 else { return visibleCurrentPhoto == nil ? "" : " · " + L10n.tr("当前照片") }
        return " · " + String(format: L10n.tr("已选 %d 张"), count)
    }

    var activeTargetTitle: String {
        let targets = activeTargetPhotos
        if targets.count == 1 { return targets.first?.displayName ?? "" }
        return String(format: L10n.tr("已选 %d 张"), targets.count)
    }

    var canApplyCulling: Bool {
        !isSourceProtected && !folderLoading && !cullingRunning && !metadataWriting && metadataActionsAvailable && !cullMetrics.isEmpty
    }

    var metadataActionsAvailable: Bool {
        !syncRunning && (!jobRunning || metadataWriting) && cropSession == nil
    }

    func applyRatingToActiveTargets(_ rating: Int, allowToggleOffSingle: Bool = true) {
        let targets = activeTargetPhotos
        let value = min(max(rating, 0), 5)
        if targets.count == 1, let only = targets.first, !metadataWriting {
            setRating(allowToggleOffSingle && only.rating == value ? 0 : value, for: only.id)
        } else {
            submitMetadata(.rate(value, toggle: allowToggleOffSingle), ids: targets.map(\.id), title: "批量评分")
        }
    }
    func stepRatingForActiveTargets(delta: Int) {
        let targets = activeTargetPhotos
        if targets.count == 1, let only = targets.first, !metadataWriting {
            setRating(min(max(only.rating + delta, 0), 5), for: only.id)
        } else {
            submitMetadata(.step(delta), ids: targets.map(\.id), title: "批量增减星级")
        }
    }
    func togglePickForActiveTargets() {
        let targets = activeTargetPhotos
        if targets.count == 1, let only = targets.first, !metadataWriting { togglePick(for: only.id) }
        else { submitMetadata(.pick(nil), ids: targets.map(\.id), title: "批量设置精选") }
    }
    func toggleRejectForActiveTargets() {
        let targets = activeTargetPhotos
        if targets.count == 1, let only = targets.first, !metadataWriting { toggleReject(for: only.id) }
        else { submitMetadata(.reject(nil), ids: targets.map(\.id), title: "批量设置淘汰") }
    }
    func applyColorLabelToActiveTargets(_ label: ColorLabel) {
        let targets = activeTargetPhotos
        if targets.count == 1, let only = targets.first, !metadataWriting {
            if label != .none { setColorLabel(label, for: only.id) }
            else if only.colorLabel != .none { setColorLabel(only.colorLabel, for: only.id) }
        } else {
            submitMetadata(.label(label, toggle: true), ids: targets.map(\.id), title: "批量设置色标")
        }
    }

    @discardableResult
    func submitMetadata(_ action: PhotoMetadataRequest.Action, ids: [UUID], title: String) -> Bool {
        guard !ids.isEmpty else { return false }
        guard metadataActionsAvailable else {
            status = L10n.tr("请先完成当前任务或裁剪，再修改标记。")
            return false
        }
        let request = PhotoMetadataRequest(ids: Set(ids), title: L10n.tr(title), action: action)
        if metadataWriting {
            queuedMetadata.append(request)
            status = String(format: L10n.tr("正在保存标记，另有 %d 个操作排队中"), queuedMetadata.count)
            return true
        }
        return beginMetadata(request)
    }

    private func beginMetadata(_ raw: PhotoMetadataRequest) -> Bool {
        guard loadedPhotoID == nil || saveCurrent() else { return false }
        var seen = Set<URL>()
        let targets = items.filter { raw.ids.contains($0.id) && (!raw.isKeyword || seen.insert($0.url).inserted) }
        guard !targets.isEmpty else {
            if case .restore(let states) = raw.action {
                // A03：文件确实被移走时，报告能识别的文件名与原因，而不是只说「照片已移出」。
                let names = states.values.map(\.fileName).filter { !$0.isEmpty }
                lastCullBatchUndo.removeAll()
                if names.isEmpty {
                    status = L10n.tr("照片已移出当前目录，未执行操作。")
                } else {
                    let shown = names.prefix(10).joined(separator: "、") + (names.count > 10 ? "…" : "")
                    status = L10n.tr("照片已移出当前目录，未执行操作：") + shown + L10n.tr("（文件已不在当前文件夹，请回到原目录或重新扫描后重试）")
                }
            } else {
                status = L10n.tr("照片已移出当前目录，未执行操作。")
            }
            return false
        }
        guard !targets.contains(where: { PhotoDropRegistry.isMoving($0.url) }) else {
            status = L10n.tr("照片正在移动，请稍后重试。")
            return false
        }
        let request = raw.resolved(for: targets)
        // I01：批量元数据同样不直接写入相机卡/只读卷；任一目标在只读区即拒绝整次写入。
        if hasProtectedPhotos(targets.lazy.map(\.url)) {
            workflowError = "存储卡/只读目录为只读浏览：未写入\(request.title)。请先「导入到本地」复制到本机文件夹后再编辑。"
            status = "未写入标记：原卡只读，请先导入到本机"
            return false
        }
        let sync = autoSyncXMP
        let lockedURL = sidecarReadFailed ? current?.url : nil
        let token = WorkspaceCancellation()
        if targets.count <= 4 {
            let result = request.process(targets, syncing: sync, lockedURL: lockedURL, cancellation: token) { _ in }
            return finishMetadata(request, result)
        }
        batchMetadataCancellation = token
        jobCancellation = token
        backgroundBatchRunning = true
        metadataWriting = true
        syncProgress = 0
        status = "\(request.title) 0/\(targets.count)…"
        let progressOwner = AppProgressOwner(self)
        batchMetadataTask = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                request.process(targets, syncing: sync, lockedURL: lockedURL, cancellation: token) { done in
                    Task { @MainActor in
                        guard let progressState = progressOwner.value, progressState.batchMetadataCancellation === token else { return }
                        progressState.syncProgress = Double(done) / Double(targets.count)
                        progressState.status = "\(request.title) \(done)/\(targets.count)"
                            + (progressState.queuedMetadata.isEmpty ? "" : String(format: L10n.tr("，排队 %d 项"), progressState.queuedMetadata.count))
                    }
                }
            }.value
            guard let self else { return }
            self.batchMetadataCancellation = nil
            self.jobCancellation = nil
            self.batchMetadataTask = nil
            self.metadataWriting = false
            self.backgroundBatchRunning = false
            _ = self.finishMetadata(request, result)
            if token.cancelled { self.queuedMetadata.removeAll() }
            while !self.queuedMetadata.isEmpty && !self.metadataWriting {
                let next = self.queuedMetadata.removeFirst()
                if !self.beginMetadata(next), self.saveFailurePending != nil {
                    self.queuedMetadata.removeAll()
                    break
                }
            }
        }
        return true
    }

    private func finishMetadata(_ request: PhotoMetadataRequest, _ result: PhotoMetadataRequest.Output) -> Bool {
        let patches = Dictionary(result.patches.map { ($0.item.id, $0) }, uniquingKeysWith: { _, b in b })
        let shared = Dictionary(result.patches.map { ($0.item.url, $0) }, uniquingKeysWith: { _, b in b })
        var updates: [Int: PhotoItem] = [:]
        for (url, source) in shared {
            for i in indices(forSource: url) {
                var row = items[i]
                if let patch = patches[row.id], !request.isKeyword {
                    row.rating = patch.item.rating
                    row.ratingIsDisplayFill = patch.item.ratingIsDisplayFill
                    row.picked = patch.item.picked
                    row.rejected = patch.item.rejected
                    row.colorLabel = patch.item.colorLabel
                }
                row.keywords = source.saved.keywords
                updates[i] = row
            }
        }
        publishPhotoMetadata(updates)
        if let cur = current, let patch = shared[cur.url] {
            currentKeywords = patch.saved.keywords
            currentVirtualCopies = patch.saved.virtualCopies
            if cropSession == nil && !sidecarReadFailed && saveFailurePending == nil { syncCurrentSnapshotAfterBatchMetadata() }
        }
        pendingXMPWrites.subtract(result.xmpOK)
        pendingXMPWrites.formUnion(result.xmpPending)
        for patch in result.patches where patch.written { workMetrics.increment("sidecarWrite") }
        if !shared.isEmpty {
            NotificationCenter.default.post(name: .phosSidecarDidSave, object: self, userInfo: ["metadataBatch": shared])
        }
        switch request.action {
        case .cull:
            let changes = patches.compactMapValues(\.undo)
            if !changes.isEmpty { lastCullBatchUndo = changes }
        case .restore(let previous):
            let existing = Set(items.map(\.id))
            lastCullBatchUndo = previous.filter { existing.contains($0.key) && patches[$0.key] == nil && !result.skipped.contains($0.key) }
        case .keyword(let text, let adding):
            if adding { failedKeyword = result.failed.isEmpty && !result.cancelled ? nil : text }
        default: break
        }
        let changed = result.patches.count
        let missed = result.failed.count
        let title = request.title
        var summary = result.cancelled ? "\(title)已取消（已保存 \(changed) 张）" : "\(title)完成：成功 \(changed) 张，\(missed) 张写入失败"
        if !result.skipped.isEmpty { summary += String(format: L10n.tr("，已保留 %d 张已有或手动更改的标记"), result.skipped.count) }
        if !result.xmpPending.isEmpty { summary += String(format: L10n.tr("，%d 张 XMP 待重试"), result.xmpPending.count) }
        if missed > 0 || !result.xmpPending.isEmpty {
            workflowError = ([summary] + result.failed.prefix(20) + result.xmpPending.prefix(10).map { $0.lastPathComponent + " — XMP" }).joined(separator: "\n")
        }
        status = summary
        return missed == 0 && !result.cancelled
    }
}

@MainActor
extension AppState {
    // MARK: - P03 后台异步批量导出 XMP

    func startExportFolderXMP(scope: XMPBatchExportScope) {
        guard !jobRunning, cropSession == nil, saveCurrent() else { return }
        let targets = xmpBatchExportItems(for: scope)
        guard requireWritablePhotos(targets.lazy.map(\.url)) else { return }
        guard !targets.isEmpty else {
            status = "当前范围没有可导出 XMP 的原片"
            return
        }

        let cancellation = WorkspaceCancellation()
        batchMetadataCancellation = cancellation
        jobCancellation = cancellation
        backgroundBatchRunning = true
        syncProgress = 0
        status = "批量导出 XMP 0/\(targets.count)…"

        batchMetadataTask = Task { [weak self] in
            let res: (written: Int, preserved: Int, succeededURLs: [URL], failures: [String], cancelled: Bool) =
            await Task.detached(priority: .userInitiated) {
                var siblingIndex = XMPSidecar.SiblingIndex()
                var written = 0, preserved = 0
                var okURLs: [URL] = []
                var failures: [String] = []
                var cancelled = false
                var lastProgressTime = CFAbsoluteTimeGetCurrent()

                for (i, it) in targets.enumerated() {
                    if cancellation.cancelled || Task.isCancelled {
                        cancelled = true
                        break
                    }
                    do {
                        let json = try SidecarStore.read(for: it.url)
                        if json == nil && FileManager.default.fileExists(atPath: XMPSidecar.url(for: it.url).path) {
                            preserved += 1
                        } else {
                            let sc = json ?? Sidecar(params: EditParams(), rating: it.rating, picked: it.picked,
                                                    colorLabel: it.colorLabel, rejected: it.rejected, keywords: it.keywords)
                            try XMPSidecar.write(sc, for: it.url, sharedStem: siblingIndex.hasSibling(it.url))
                            okURLs.append(it.url)
                            written += 1
                        }
                    } catch {
                        failures.append("\(it.url.lastPathComponent)：\(error.localizedDescription)")
                    }
                    let now = CFAbsoluteTimeGetCurrent()
                    if (i + 1) == targets.count || (now - lastProgressTime) >= 0.08 {
                        lastProgressTime = now
                        let done = i + 1
                        let total = targets.count
                        Task { @MainActor [weak self] in
                            self?.syncProgress = Double(done) / Double(max(1, total))
                            self?.status = "批量导出 XMP \(done)/\(total) 张"
                        }
                    }
                }
                return (written, preserved, okURLs, failures, cancelled)
            }.value

            guard let self else { return }
            self.backgroundBatchRunning = false
            self.batchMetadataCancellation = nil
            self.jobCancellation = nil
            self.batchMetadataTask = nil
            for u in res.succeededURLs { self.pendingXMPWrites.remove(u) }
            if !res.failures.isEmpty {
                self.workflowError = res.failures.prefix(20).joined(separator: "\n")
            }
            self.status = res.cancelled
                ? "XMP 批量导出已取消：已写入 \(res.written)，保留 \(res.preserved)"
                : "XMP（\(targets.count) 张范围）：已导出 \(res.written)，保留原文件 \(res.preserved)，失败 \(res.failures.count)"
        }
    }

    // MARK: - P04 / I14 后台异步文件整理与复制

    @discardableResult
    func startOrganizeGrouped(
        items targetItems: [PhotoItem],
        to destination: URL,
        grouping: OrganizeGroupingPolicy,
        operation: OrganizeOperationKind,
        conflictPolicy: OrganizeConflictPolicy,
        includeSidecars: Bool = true,
        within containmentRoot: URL? = nil,
        expectedDirectory: OrganizeDirectoryIdentity? = nil,
        expectedFileIDs: [URL: String]? = nil
    ) async -> OrganizeFilesResult? {
        let entries = targetItems
            .filter { !$0.isVirtualCopy }
            .map { OrganizeFileEntry(url: $0.url, rating: $0.rating, focalLength: $0.focalLength, lensModel: $0.lensModel,
                                     expectedIdentity: expectedFileIDs?[$0.url]) }
        guard !jobRunning, cropSession == nil, !entries.isEmpty, !Task.isCancelled else { return nil }
        workflowError = nil
        return await runDroppedOrganize(
            entries: entries, to: destination, operation: operation, cards: detectedCameraCards,
            grouping: grouping, conflictPolicy: conflictPolicy, includeSidecars: includeSidecars,
            containmentRoot: containmentRoot, expectedDirectory: expectedDirectory
        )
    }

    // MARK: - A09 批量导出 XMP 范围解析

    var defaultXMPBatchExportScope: XMPBatchExportScope {
        if !visibleSelectedPhotos.isEmpty { return .selected }
        if hasActivePhotoFilter { return .filtered }
        return .all
    }

    /// B10：XMP 批量导出范围中被排除的虚拟副本数（与 xmpBatchExportItems 使用同一基础范围）。
    func xmpVirtualCopyExcludedCount(for scope: XMPBatchExportScope) -> Int {
        let base: [PhotoItem]
        switch scope {
        case .selected: base = visibleSelectedPhotos
        case .filtered: base = visiblePhotos
        case .all: base = items
        }
        return base.filter(\.isVirtualCopy).count
    }

    func xmpBatchExportItems(for scope: XMPBatchExportScope) -> [PhotoItem] {
        let base: [PhotoItem]
        switch scope {
        case .selected:
            base = visibleSelectedPhotos
        case .filtered:
            base = visiblePhotos
        case .all:
            base = items
        }
        var seen = Set<String>()
        return base.filter { !$0.isVirtualCopy && seen.insert(Self.canonicalPathKey($0.url)).inserted }
    }
}
#endif
