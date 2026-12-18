import Foundation

/// §2.1：导入确认页的筛选条件。筛选永远作用在「整组联动预览」上，不随勾选变化，
/// 所以勾选/取消勾选不会让列表自行增减。视图与探针共用这一份判断。
struct CardImportFilter: Equatable, Sendable {
    var mode: CardImportFilterMode = .all
    var exactRatings: Set<Int> = []
    var minRating: Int = 0
    var formatFilter: CardImportFormatFilter = .all

    init(
        mode: CardImportFilterMode = .all,
        exactRatings: Set<Int> = [],
        minRating: Int = 0,
        formatFilter: CardImportFormatFilter = .all
    ) {
        self.mode = mode
        self.exactRatings = exactRatings
        self.minRating = minRating
        self.formatFilter = formatFilter
    }

    func matches(_ item: CardImportCandidate) -> Bool {
        switch mode {
        case .all: break
        case .starredOnly:
            if item.rating <= 0 { return false }
        case .starredOrProtected:
            if item.rating <= 0 && !item.isCameraProtected { return false }
        case .protectedOnly:
            if !item.isCameraProtected { return false }
        }
        if !exactRatings.isEmpty {
            if !exactRatings.contains(item.rating) { return false }
        } else if minRating > 0 && item.rating < minRating {
            return false
        }
        switch formatFilter {
        case .all: break
        case .rawOnly:
            if item.fileFormat != "RAW" { return false }
        case .jpegHeifOnly:
            if item.fileFormat != "JPEG" && item.fileFormat != "HEIF" { return false }
        }
        return true
    }
}

/// §2.1：导入确认页「同一份计算结果」的唯一来源。列表、统计、预检、执行都从这里取值；
/// 探针也直接构造这个类型，不再另写一套筛选/联动规则。
///
/// 数据流（每一步都从 rawCandidates 原值重算，绝不把联动结果再当原值）：
///
///     rawCandidates（磁盘原值：旁档/内嵌/机内保护锁 + 人工精选 picked）
///       ├─ previewCandidates = linkage.applied(to: rawCandidates)
///       │     「整组联动预览」：筛选、匹配数、星级分面、未勾选行显示用。
///       │     勾选/取消勾选不改变它，所以列表不会自行增减。
///       └─ listedCandidates = previewCandidates（选片区模式不过滤）或按 filter 过滤
///            └─ checkedURLs = listedURLs ∩ selectedURLs
///                 └─ checkedRawCandidates = rawCandidates 中这些 URL 的原始候选
///                      └─ importCandidates = linkage.applied(to: checkedRawCandidates)
///                           「本次待写入」：预检、执行、已勾选行显示、顶部「待写入」计数用。
///
/// 因此：只剩 JPG/HIF 被勾选时，checkedRawCandidates 里没有对应的 RAW，
/// importCandidates 不会从已排除的 RAW 补星/补锁/补色标；只有 RAW 与伴生片共同选中，
/// 才按开关从共同选中的子集补齐。派生的星级/锁/色标在候选上分别带
/// isPairedRatingDerived / isPairedProtectionDerived / isPairedColorLabelDerived 标记，
/// 与机内真实锁（isCameraProtected && !isPairedProtectionDerived）和人工精选（picked）区分。
struct CardImportSelectionModel: Equatable, Sendable {
    let rawCandidates: [CardImportCandidate]
    let linkage: CardImportPairedLinkage
    let selectedURLs: Set<URL>
    let filter: CardImportFilter
    let browsePreselectedMode: Bool

    /// 整组联动预览（全量原始候选经配对联动；不以勾选为输入）。
    let previewCandidates: [CardImportCandidate]
    /// 筛选后的可见行（选片区带入模式不做筛选）。
    let listedCandidates: [CardImportCandidate]
    /// 实际上会进入本次导入的 URL：可见 ∩ 已勾选。
    let checkedURLs: Set<URL>
    /// 本次待写入的候选（已勾选的原始子集重算联动）；预检、执行、已勾选行显示共用。
    let importCandidates: [CardImportCandidate]
    /// importCandidates 按 URL 的索引（已勾选行显示用）。
    let effectiveByURL: [URL: CardImportCandidate]

    init(
        rawCandidates: [CardImportCandidate],
        linkage: CardImportPairedLinkage,
        selectedURLs: Set<URL>,
        filter: CardImportFilter = CardImportFilter(),
        browsePreselectedMode: Bool = false
    ) {
        let preview = linkage.applied(to: rawCandidates)
        let listed = browsePreselectedMode ? preview : preview.filter { filter.matches($0) }
        let listedURLs = Set(listed.map(\.url))
        let checked = listedURLs.intersection(selectedURLs)
        let checkedRaw = rawCandidates.filter { checked.contains($0.url) }
        // With every raw file checked the two inputs are identical. A subset
        // still needs its own pairing pass to exclude unchecked RAW metadata.
        let imported = checkedRaw.count == rawCandidates.count ? preview : linkage.applied(to: checkedRaw)

        self.rawCandidates = rawCandidates
        self.linkage = linkage
        self.selectedURLs = selectedURLs
        self.filter = filter
        self.browsePreselectedMode = browsePreselectedMode
        self.previewCandidates = preview
        self.listedCandidates = listed
        self.checkedURLs = checked
        self.importCandidates = imported
        self.effectiveByURL = Dictionary(imported.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: - 统计（顶部计数、筛选分面）

    /// 整组预览口径（筛选/未勾选行用）。
    var previewStarredCount: Int { previewCandidates.filter { $0.rating > 0 }.count }
    var previewProtectedCount: Int { previewCandidates.filter(\.isCameraProtected).count }

    /// 本次待写入口径（顶部「待写入」计数用；与 importCandidates 同一份）。
    var checkedCount: Int { importCandidates.count }
    var checkedStarredCount: Int { importCandidates.filter { $0.rating > 0 }.count }
    var checkedProtectedCount: Int { importCandidates.filter(\.isCameraProtected).count }
    var checkedDerivedRatingCount: Int { importCandidates.filter(\.isPairedRatingDerived).count }
    var checkedDerivedProtectionCount: Int { importCandidates.filter(\.isPairedProtectionDerived).count }
    var checkedDerivedColorLabelCount: Int { importCandidates.filter(\.isPairedColorLabelDerived).count }
    var checkedPickedCount: Int { importCandidates.filter(\.picked).count }

    /// 精确星级分面计数：与筛选一致，按整组联动预览统计（界面须注明「整组预览」）。
    var exactRatingCounts: [Int: Int] {
        var counts: [Int: Int] = [0: 0, 1: 0, 2: 0, 3: 0, 4: 0, 5: 0]
        for c in previewCandidates {
            counts[min(max(c.rating, 0), 5), default: 0] += 1
        }
        return counts
    }

    // MARK: - 行内显示

    func isChecked(_ url: URL) -> Bool { selectedURLs.contains(url) }

    /// 行内显示值：**已勾选行显示本次待写入值**（importCandidates）；
    /// **未勾选行显示整组联动预览值**（previewCandidates，即 item 本身）。
    /// 只有可见（listed）且已勾选的 URL 才会进入 importCandidates，所以不会从被筛掉/被取消的 RAW 取值。
    func displayCandidate(for item: CardImportCandidate) -> CardImportCandidate {
        if selectedURLs.contains(item.url), let effective = effectiveByURL[item.url] {
            return effective
        }
        return item
    }
}
