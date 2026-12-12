import Foundation
import CoreGraphics

enum PhotoOrientation: String, Codable, CaseIterable {
    case portrait, landscape, square

    var title: String {
        switch self {
        case .portrait: return "竖构图"
        case .landscape: return "横构图"
        case .square: return "方图"
        }
    }

    static func from(size: CGSize?) -> PhotoOrientation? {
        guard let size, size.width >= 1, size.height >= 1 else { return nil }
        let aspect = size.width / size.height
        if aspect < 0.90 { return .portrait }
        if aspect > 1.12 { return .landscape }
        return .square
    }
}

enum PhotoFocalRange: String, Codable, CaseIterable, Hashable {
    case ultraWide, wide, standard, shortTele, telephoto

    var title: String {
        switch self {
        case .ultraWide: return "超广角 (<24mm)"
        case .wide: return "广角 (24-35mm)"
        case .standard: return "标准 (36-70mm)"
        case .shortTele: return "中长焦 (71-135mm)"
        case .telephoto: return "长焦 (>135mm)"
        }
    }

    var folderName: String {
        switch self {
        case .ultraWide: return "超广角"
        case .wide: return "广角"
        case .standard: return "标准"
        case .shortTele: return "中长焦"
        case .telephoto: return "长焦"
        }
    }

    static func from(focalLength: Double?) -> PhotoFocalRange? {
        guard let fl = focalLength, fl > 0 else { return nil }
        if fl < 24 { return .ultraWide }
        if fl < 36 { return .wide }
        if fl < 71 { return .standard }
        if fl < 136 { return .shortTele }
        return .telephoto
    }
}

enum PhotoSortKey: String, Codable, CaseIterable {
    case fileName, captureDate, rating, cullScore, fileSize, colorLabel

    var title: String {
        switch self {
        case .fileName: return "文件名"
        case .captureDate: return "拍摄时间"
        case .rating: return "星级"
        case .cullScore: return "智能挑片分"
        case .fileSize: return "文件大小"
        case .colorLabel: return "颜色标签"
        }
    }

    var defaultAscending: Bool {
        switch self {
        case .fileName, .captureDate: return true
        case .rating, .cullScore, .fileSize, .colorLabel: return false
        }
    }
}

enum PhotoFlagFilter: String, Codable, CaseIterable {
    case all, picked, rejected, unflagged

    var title: String {
        switch self {
        case .all: return "全部状态"
        case .picked: return "已标精选"
        case .rejected: return "已淘汰"
        case .unflagged: return "未标记"
        }
    }
}

struct PhotoFacetSummary {
    let totalCount: Int
    let ratingAtLeastCounts: [Int: Int]
    let ratingExactCounts: [Int: Int]
    let unratedCount: Int
    let flagCounts: [PhotoFlagFilter: Int]
    let colorCounts: [ColorLabel: Int]
    let orientationCounts: [PhotoOrientation: Int]
    let focalRangeCounts: [PhotoFocalRange: Int]
    let focalLengthCounts: [(mm: Int, count: Int)]
    let formatCounts: [(format: String, count: Int)]
    let cameraCounts: [(name: String, count: Int)]
    let cameraSerialCounts: [(serial: String, count: Int)]
    let lensCounts: [(name: String, count: Int)]
    let dateCounts: [(day: String, count: Int)]
    let cullCounts: [CullingFilter: Int]
    let keywordCounts: [(tag: String, count: Int)]
    let protectedCount: Int

    static func build(items: [PhotoItem], metrics: [UUID: PhotoCullMetrics]) -> PhotoFacetSummary {
        var ratingAtLeast: [Int: Int] = [:]
        for r in 1...5 { ratingAtLeast[r] = 0 }
        var ratingExact: [Int: Int] = [:]
        for r in 0...5 { ratingExact[r] = 0 }
        var unrated = 0
        var flags: [PhotoFlagFilter: Int] = [.all: items.count, .picked: 0, .rejected: 0, .unflagged: 0]
        var colors: [ColorLabel: Int] = [:]
        ColorLabel.allCases.forEach { colors[$0] = 0 }
        var orientations: [PhotoOrientation: Int] = [.portrait: 0, .landscape: 0, .square: 0]
        var focalRanges: [PhotoFocalRange: Int] = [:]
        PhotoFocalRange.allCases.forEach { focalRanges[$0] = 0 }
        var focalLengths: [Int: Int] = [:]
        var formats: [String: Int] = [:]
        var cameras: [String: Int] = [:]
        var cameraSerials: [String: Int] = [:]
        var lenses: [String: Int] = [:]
        var dates: [String: Int] = [:]
        var culls: [CullingFilter: Int] = [.all: items.count, .bestShots: 0, .eyesClosed: 0, .blurry: 0, .bursts: 0]
        var keywords: [String: Int] = [:]
        var protectedTotal = 0

        for item in items {
            if item.cameraProtected { protectedTotal += 1 }
            let clampedRating = min(max(item.rating, 0), 5)
            ratingExact[clampedRating, default: 0] += 1
            if clampedRating == 0 {
                unrated += 1
            } else {
                for r in 1...clampedRating {
                    ratingAtLeast[r, default: 0] += 1
                }
            }
            if item.picked { flags[.picked, default: 0] += 1 }
            else if item.rejected { flags[.rejected, default: 0] += 1 }
            else { flags[.unflagged, default: 0] += 1 }

            colors[item.colorLabel, default: 0] += 1

            if let ori = item.orientation {
                orientations[ori, default: 0] += 1
            }
            if let range = PhotoFocalRange.from(focalLength: item.focalLength) {
                focalRanges[range, default: 0] += 1
            }
            if let fl = item.focalLength, fl > 0 {
                let mm = Int(fl.rounded())
                if mm > 0 { focalLengths[mm, default: 0] += 1 }
            }
            if !item.fileFormat.isEmpty {
                formats[item.fileFormat, default: 0] += 1
            }
            if !item.cameraModel.isEmpty {
                cameras[item.cameraModel, default: 0] += 1
            }
            if !item.cameraSerial.isEmpty {
                cameraSerials[item.cameraSerial, default: 0] += 1
            }
            if !item.lensModel.isEmpty {
                lenses[item.lensModel, default: 0] += 1
            }
            if let day = item.captureDayString {
                dates[day, default: 0] += 1
            }
            if let cm = metrics[item.id] {
                if !cm.eyesClosed && !cm.isBlurry && (cm.overallScore >= 60 || cm.isBurstBest) {
                    culls[.bestShots, default: 0] += 1
                }
                if cm.eyesClosed { culls[.eyesClosed, default: 0] += 1 }
                if cm.isBlurry { culls[.blurry, default: 0] += 1 }
                if cm.isBurstBest { culls[.bursts, default: 0] += 1 }
            }
            for kw in Set(item.keywords) where !kw.isEmpty {
                keywords[kw, default: 0] += 1
            }
        }

        let sortedFocalLengths = focalLengths.sorted { $0.key < $1.key }.map { (mm: $0.key, count: $0.value) }
        let sortedFormats = formats.sorted {
            $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key
        }.map { (format: $0.key, count: $0.value) }
        let sortedCameras = cameras.sorted {
            $0.value != $1.value ? $0.value > $1.value : $0.key.localizedStandardCompare($1.key) == .orderedAscending
        }.map { (name: $0.key, count: $0.value) }
        let sortedCameraSerials = cameraSerials.sorted {
            $0.value != $1.value ? $0.value > $1.value : $0.key.localizedStandardCompare($1.key) == .orderedAscending
        }.map { (serial: $0.key, count: $0.value) }
        let sortedLenses = lenses.sorted {
            $0.value != $1.value ? $0.value > $1.value : $0.key.localizedStandardCompare($1.key) == .orderedAscending
        }.map { (name: $0.key, count: $0.value) }
        let sortedDates = dates.sorted { $0.key > $1.key }.map { (day: $0.key, count: $0.value) }
        let sortedKeywords = keywords.sorted {
            $0.value != $1.value ? $0.value > $1.value : $0.key.localizedStandardCompare($1.key) == .orderedAscending
        }.map { (tag: $0.key, count: $0.value) }

        return PhotoFacetSummary(
            totalCount: items.count,
            ratingAtLeastCounts: ratingAtLeast,
            ratingExactCounts: ratingExact,
            unratedCount: unrated,
            flagCounts: flags,
            colorCounts: colors,
            orientationCounts: orientations,
            focalRangeCounts: focalRanges,
            focalLengthCounts: sortedFocalLengths,
            formatCounts: sortedFormats,
            cameraCounts: sortedCameras,
            cameraSerialCounts: sortedCameraSerials,
            lensCounts: sortedLenses,
            dateCounts: sortedDates,
            cullCounts: culls,
            keywordCounts: sortedKeywords,
            protectedCount: protectedTotal
        )
    }
}

enum BridgeFolderStore {
    static let favoritesKey = "phos.bridge.favorites.v1"
    static let recentKey = "phos.bridge.recentFolders.v1"
    static let maxRecents = 12

    static func loadFavorites(defaults: UserDefaults = .standard) -> [URL] {
        loadPaths(forKey: favoritesKey, defaults: defaults)
    }

    @discardableResult
    static func saveFavorites(_ urls: [URL], defaults: UserDefaults = .standard) -> [URL] {
        savePaths(urls, forKey: favoritesKey, limit: 64, defaults: defaults)
    }

    static func loadRecents(defaults: UserDefaults = .standard) -> [URL] {
        loadPaths(forKey: recentKey, defaults: defaults)
    }

    @discardableResult
    static func recordRecent(_ url: URL, defaults: UserDefaults = .standard) -> [URL] {
        let std = url.standardizedFileURL
        var current = loadRecents(defaults: defaults).filter { $0.standardizedFileURL.path != std.path }
        current.insert(std, at: 0)
        return savePaths(current, forKey: recentKey, limit: maxRecents, defaults: defaults)
    }

    private static func loadPaths(forKey key: String, defaults: UserDefaults) -> [URL] {
        guard let paths = defaults.stringArray(forKey: key) else { return [] }
        var seen = Set<String>()
        var result: [URL] = []
        for p in paths where !p.isEmpty {
            let u = URL(fileURLWithPath: p).standardizedFileURL
            if seen.insert(u.path).inserted {
                result.append(u)
            }
        }
        return result
    }

    @discardableResult
    private static func savePaths(_ urls: [URL], forKey key: String, limit: Int, defaults: UserDefaults) -> [URL] {
        var seen = Set<String>()
        var clean: [URL] = []
        for u in urls {
            let s = u.standardizedFileURL
            if seen.insert(s.path).inserted {
                clean.append(s)
                if clean.count >= limit { break }
            }
        }
        defaults.set(clean.map(\.path), forKey: key)
        return clean
    }

    static func mountedVolumeURLs() -> [URL] {
        let keys: Set<URLResourceKey> = [.volumeNameKey, .volumeIsBrowsableKey, .volumeIsLocalKey]
        let vols = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: Array(keys),
            options: [.skipHiddenVolumes]
        ) ?? []
        return vols.filter { url in
            let rv = try? url.resourceValues(forKeys: keys)
            return rv?.volumeIsBrowsable != false
        }
    }

    static func subfolders(of parent: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isHiddenKey]
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: parent,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return children.filter { url in
            guard let rv = try? url.resourceValues(forKeys: Set(keys)) else { return false }
            return rv.isDirectory == true && rv.isPackage != true && rv.isHidden != true
        }.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
    }

    /// 枚举与某张源照片关联的全部可能旁档文件路径（支持 .ext.rawforge.json、旧 stem.rawforge.json、.ext.xmp、stem.xmp）。
    static func existingSidecarPairs(for imageURL: URL, targetImageURL: URL) -> [(from: URL, to: URL)] {
        let fm = FileManager.default
        let modernSidecarFrom = SidecarStore.url(for: imageURL)
        let legacySidecarFrom = imageURL.deletingPathExtension().appendingPathExtension("rawforge.json")
        let xmpWithExtFrom = imageURL.appendingPathExtension("xmp")
        let xmpStemFrom = imageURL.deletingPathExtension().appendingPathExtension("xmp")

        let candidates: [(URL, URL)] = [
            (modernSidecarFrom, SidecarStore.url(for: targetImageURL)),
            (legacySidecarFrom, targetImageURL.deletingPathExtension().appendingPathExtension("rawforge.json")),
            (xmpWithExtFrom, targetImageURL.appendingPathExtension("xmp")),
            (xmpStemFrom, targetImageURL.deletingPathExtension().appendingPathExtension("xmp"))
        ]

        var seenFrom = Set<String>()
        var pairs: [(from: URL, to: URL)] = []
        for (src, dst) in candidates {
            let stdSrc = src.standardizedFileURL
            guard seenFrom.insert(stdSrc.path).inserted else { continue }
            if fm.fileExists(atPath: stdSrc.path), stdSrc.path != dst.standardizedFileURL.path {
                pairs.append((from: src, to: dst))
            }
        }
        return pairs
    }

    static func sharedSidecar(_ file: URL, of image: URL) -> Bool {
        let stem = image.deletingPathExtension()
        guard [stem.appendingPathExtension("xmp"), stem.appendingPathExtension("rawforge.json")]
            .contains(where: { $0.standardizedFileURL.path == file.standardizedFileURL.path }) else { return false }
        return XMPSidecar.hasSibling(image)
    }

    static func existingSidecarURLs(for imageURL: URL) -> [URL] {
        let fm = FileManager.default
        let candidates = [
            SidecarStore.url(for: imageURL),
            imageURL.deletingPathExtension().appendingPathExtension("rawforge.json"),
            imageURL.appendingPathExtension("xmp"),
            imageURL.deletingPathExtension().appendingPathExtension("xmp")
        ]
        var seen = Set<String>()
        var existing: [URL] = []
        for c in candidates {
            let p = c.standardizedFileURL.path
            if seen.insert(p).inserted, fm.fileExists(atPath: p) {
                existing.append(c)
            }
        }
        return existing
    }

    static func formatFileSize(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "—" }
        let mb = Double(bytes) / 1_048_576.0
        if mb >= 1.0 {
            return String(format: "%.1f MB", mb)
        }
        let kb = Double(bytes) / 1024.0
        return String(format: "%.0f KB", max(1, kb))
    }
}

struct BridgeGridEntry: Identifiable, Equatable {
    let id: UUID
    let itemIndex: Int
    let burstGroupID: Int?
    let groupIndices: [Int]
    let stackBadgeCount: Int
    let isExpanded: Bool
}

enum BurstStackHelper {
    static func entries(
        visibleIndices: [Int],
        items: [PhotoItem],
        metrics: [UUID: PhotoCullMetrics],
        stackBursts: Bool,
        expandedGroups: Set<Int>
    ) -> [BridgeGridEntry] {
        guard stackBursts else {
            return visibleIndices.compactMap { idx in
                guard items.indices.contains(idx) else { return nil }
                return BridgeGridEntry(
                    id: items[idx].id,
                    itemIndex: idx,
                    burstGroupID: metrics[items[idx].id]?.burstGroupID,
                    groupIndices: [idx],
                    stackBadgeCount: 1,
                    isExpanded: false
                )
            }
        }

        var groupedMembers: [Int: [Int]] = [:]
        for idx in visibleIndices {
            guard items.indices.contains(idx), let gid = metrics[items[idx].id]?.burstGroupID else { continue }
            groupedMembers[gid, default: []].append(idx)
        }

        var emittedGroups = Set<Int>()
        var result: [BridgeGridEntry] = []

        for idx in visibleIndices {
            guard items.indices.contains(idx) else { continue }
            let item = items[idx]
            guard let gid = metrics[item.id]?.burstGroupID,
                  let members = groupedMembers[gid],
                  members.count > 1 else {
                result.append(BridgeGridEntry(
                    id: item.id,
                    itemIndex: idx,
                    burstGroupID: metrics[item.id]?.burstGroupID,
                    groupIndices: [idx],
                    stackBadgeCount: 1,
                    isExpanded: false
                ))
                continue
            }

            if expandedGroups.contains(gid) {
                let firstOfGroup = !emittedGroups.contains(gid)
                emittedGroups.insert(gid)
                result.append(BridgeGridEntry(
                    id: item.id,
                    itemIndex: idx,
                    burstGroupID: gid,
                    groupIndices: members,
                    stackBadgeCount: firstOfGroup ? members.count : 1,
                    isExpanded: true
                ))
            } else {
                guard emittedGroups.insert(gid).inserted else { continue }
                let coverIdx = bestCoverIndex(in: members, items: items, metrics: metrics)
                result.append(BridgeGridEntry(
                    id: items[coverIdx].id,
                    itemIndex: coverIdx,
                    burstGroupID: gid,
                    groupIndices: members,
                    stackBadgeCount: members.count,
                    isExpanded: false
                ))
            }
        }
        return result
    }

    private static func bestCoverIndex(
        in members: [Int],
        items: [PhotoItem],
        metrics: [UUID: PhotoCullMetrics]
    ) -> Int {
        if let flaggedBest = members.first(where: { items[$0].picked }) {
            return flaggedBest
        }
        if let burstBest = members.first(where: { metrics[items[$0].id]?.isBurstBest == true }) {
            return burstBest
        }
        return members.max { a, b in
            (metrics[items[a].id]?.overallScore ?? 0) < (metrics[items[b].id]?.overallScore ?? 0)
        } ?? members[0]
    }
}

enum BatchRenameCaseStyle: String, Codable, CaseIterable {
    case unchanged, lowercase, uppercase

    var title: String {
        switch self {
        case .unchanged: return "保持原样"
        case .lowercase: return "全部小写"
        case .uppercase: return "全部大写"
        }
    }
}

struct BatchRenameConfig: Equatable {
    var template: String = "{日期}_{原名}_{序号}"
    var customText: String = ""
    var startNumber: Int = 1
    var zeroPad: Int = 3
    var caseStyle: BatchRenameCaseStyle = .unchanged
}

struct BatchRenamePreviewRow: Identifiable, Equatable {
    let id: UUID
    let sourceURL: URL
    let destinationURL: URL
    let originalName: String
    let newName: String
    var conflictReason: String?
    var hasConflict: Bool { conflictReason != nil }
}

struct BatchRenameMove: Equatable {
    let from: URL
    let to: URL
}

struct BatchRenameReceipt: Equatable {
    let performedAt: Date
    let imageMoves: [BatchRenameMove]
    let sidecarMoves: [BatchRenameMove]
}

enum BatchRenameEngine {
    static func preview(items: [PhotoItem], config: BatchRenameConfig, fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> [BatchRenamePreviewRow] {
        var seenURLs = Set<String>()
        var uniqueItems: [PhotoItem] = []
        for item in items {
            let p = item.url.standardizedFileURL.path
            if seenURLs.insert(p).inserted {
                uniqueItems.append(item)
            }
        }

        let dayFormatter = DateFormatter()
        dayFormatter.locale = Locale(identifier: "en_US_POSIX")
        dayFormatter.dateFormat = "yyyyMMdd"

        let sourcePaths = Set(uniqueItems.map { $0.url.standardizedFileURL.path })
        let pad = min(max(config.zeroPad, 1), 6)

        var rawRows: [(item: PhotoItem, src: URL, dst: URL, newName: String, formatIssue: String?)] = []
        var dstCount: [String: Int] = [:]

        for (offset, item) in uniqueItems.enumerated() {
            let src = item.url
            let origBase = src.deletingPathExtension().lastPathComponent
            let ext = src.pathExtension
            let dateStr = item.captureDate.map { dayFormatter.string(from: $0) } ?? "00000000"
            let seq = String(format: "%0*d", pad, max(0, config.startNumber) + offset)
            let camClean = sanitizeFilenameComponent(item.cameraModel.isEmpty ? "Camera" : item.cameraModel)
            let customClean = sanitizeFilenameComponent(config.customText)

            var rendered = config.template
                .replacingOccurrences(of: "{原名}", with: origBase)
                .replacingOccurrences(of: "{日期}", with: dateStr)
                .replacingOccurrences(of: "{序号}", with: seq)
                .replacingOccurrences(of: "{相机}", with: camClean)
                .replacingOccurrences(of: "{自定义}", with: customClean)
                .replacingOccurrences(of: "{name}", with: origBase)
                .replacingOccurrences(of: "{date}", with: dateStr)
                .replacingOccurrences(of: "{seq}", with: seq)
                .replacingOccurrences(of: "{camera}", with: camClean)
                .replacingOccurrences(of: "{custom}", with: customClean)

            rendered = sanitizeFilenameComponent(rendered)
            switch config.caseStyle {
            case .unchanged: break
            case .lowercase: rendered = rendered.lowercased()
            case .uppercase: rendered = rendered.uppercased()
            }

            var formatIssue: String? = nil
            if rendered.isEmpty {
                formatIssue = "目标文件名为空"
                rendered = origBase
            }

            let fileName = ext.isEmpty ? rendered : "\(rendered).\(ext)"
            let dst = src.deletingLastPathComponent().appendingPathComponent(fileName)
            dstCount[dst.standardizedFileURL.path, default: 0] += 1
            rawRows.append((item: item, src: src, dst: dst, newName: fileName, formatIssue: formatIssue))
        }

        return rawRows.map { row in
            let dstPath = row.dst.standardizedFileURL.path
            let srcPath = row.src.standardizedFileURL.path
            var reason: String? = row.formatIssue
            if reason == nil, (dstCount[dstPath] ?? 0) > 1 {
                reason = "批内重名冲突"
            }
            if reason == nil, dstPath != srcPath, !sourcePaths.contains(dstPath), fileExists(row.dst) {
                reason = "目录内已存在同名文件"
            }
            return BatchRenamePreviewRow(
                id: row.item.id,
                sourceURL: row.src,
                destinationURL: row.dst,
                originalName: row.src.lastPathComponent,
                newName: row.newName,
                conflictReason: reason
            )
        }
    }

    static func execute(rows: [BatchRenamePreviewRow]) throws -> BatchRenameReceipt {
        if let bad = rows.first(where: \.hasConflict) {
            throw NSError(domain: "Phos.BatchRename", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: bad.conflictReason ?? "存在文件名冲突"])
        }
        let actionable = rows.filter { $0.sourceURL.standardizedFileURL.path != $0.destinationURL.standardizedFileURL.path }
        guard !actionable.isEmpty else {
            return BatchRenameReceipt(performedAt: Date(), imageMoves: [], sidecarMoves: [])
        }

        let imagePairs = actionable.map { BatchRenameMove(from: $0.sourceURL, to: $0.destinationURL) }
        var sidecarPairs: [BatchRenameMove] = []
        for row in actionable {
            for sp in BridgeFolderStore.existingSidecarPairs(for: row.sourceURL, targetImageURL: row.destinationURL) {
                sidecarPairs.append(BatchRenameMove(from: sp.from, to: sp.to))
            }
        }

        for pair in imagePairs {
            if BridgeFolderStore.existingSidecarURLs(for: pair.from).contains(where: {
                BridgeFolderStore.sharedSidecar($0, of: pair.from)
            }) {
                throw NSError(domain: "Phos.BatchRename", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "同名照片共享旁档，请先拆分旁档再重命名。"
                ])
            }
        }
        try validateSidecarDestinations(images: imagePairs, sidecars: sidecarPairs)
        try performTwoPhaseMoves(imagePairs + sidecarPairs)
        return BatchRenameReceipt(performedAt: Date(), imageMoves: imagePairs, sidecarMoves: sidecarPairs)
    }

    static func undo(receipt: BatchRenameReceipt) throws {
        let images = receipt.imageMoves.map { BatchRenameMove(from: $0.to, to: $0.from) }
        var all = images
        // Include records first created under the new name, not only those in the receipt.
        for image in images {
            for pair in BridgeFolderStore.existingSidecarPairs(for: image.from, targetImageURL: image.to) {
                guard !BridgeFolderStore.sharedSidecar(pair.from, of: image.from) else {
                    throw CocoaError(.fileWriteFileExists)
                }
                all.append(BatchRenameMove(from: pair.from, to: pair.to))
            }
        }
        try validateSidecarDestinations(images: images, sidecars: Array(all.dropFirst(images.count)))
        try performTwoPhaseMoves(all)
    }

    private static func validateSidecarDestinations(images: [BatchRenameMove], sidecars: [BatchRenameMove]) throws {
        // A photo without edits must not inherit unrelated metadata under its new name.
        let moving = Set(sidecars.map { $0.from.standardizedFileURL.path.lowercased() })
        for move in images {
            for file in BridgeFolderStore.existingSidecarURLs(for: move.to)
                where !moving.contains(file.standardizedFileURL.path.lowercased()) {
                throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: file.path])
            }
        }
    }

    private static func performTwoPhaseMoves(_ moves: [BatchRenameMove]) throws {
        guard !moves.isEmpty else { return }
        let sources = Set(moves.map { $0.from.standardizedFileURL.path })
        let destinations = Set(moves.map { $0.to.standardizedFileURL.path.lowercased() })
        guard sources.count == moves.count, destinations.count == moves.count else {
            throw CocoaError(.fileWriteFileExists)
        }
        let fm = FileManager.default
        for mv in moves {
            guard fm.fileExists(atPath: mv.from.path) else { throw CocoaError(.fileNoSuchFile) }
            if fm.fileExists(atPath: mv.to.path), !sources.contains(mv.to.standardizedFileURL.path),
               mv.to.path.lowercased() != mv.from.path.lowercased() { throw CocoaError(.fileWriteFileExists) }
        }
        let stamp = UUID().uuidString.prefix(8)
        var staged: [(temp: URL, dest: URL, orig: URL)] = []

        do {
            for (idx, mv) in moves.enumerated() {
                guard fm.fileExists(atPath: mv.from.path) else { throw CocoaError(.fileNoSuchFile) }
                let tmp = mv.from.deletingLastPathComponent()
                    .appendingPathComponent(".__phos_rename_\(stamp)_\(idx)_\(mv.from.lastPathComponent)")
                try fm.moveItem(at: mv.from, to: tmp)
                staged.append((temp: tmp, dest: mv.to, orig: mv.from))
            }
            for (idx, item) in staged.enumerated() {
                do {
                    try fm.moveItem(at: item.temp, to: item.dest)
                } catch {
                    // Restore via the temporary names so swaps and cycles can roll back too.
                    for done in staged.prefix(idx).reversed() {
                        try? fm.moveItem(at: done.dest, to: done.temp)
                    }
                    throw error
                }
            }
        } catch {
            for item in staged {
                if fm.fileExists(atPath: item.temp.path), !fm.fileExists(atPath: item.orig.path) {
                    try? fm.moveItem(at: item.temp, to: item.orig)
                }
            }
            throw error
        }
    }

    private static func sanitizeFilenameComponent(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\\0")
        let parts = raw.components(separatedBy: invalid)
        return parts.joined(separator: "-").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum OrganizeOperationKind: String, Codable, CaseIterable {
    case copy, move

    var title: String {
        self == .copy ? "复制到目标文件夹" : "移动到目标文件夹"
    }
}

enum OrganizeConflictPolicy: String, Codable, CaseIterable {
    case autoNumber, skip

    var title: String {
        self == .autoNumber ? "自动编号保留两份" : "跳过已存在文件"
    }
}

struct OrganizeFilesResult {
    var succeeded: Int = 0
    var skipped: Int = 0
    var failed: [(url: URL, reason: String)] = []
    var movedURLPairs: [(from: URL, to: URL)] = []
}

enum OrganizeGroupingPolicy: String, Codable, CaseIterable {
    case flat, byRating, byFocalRange, byLens

    var title: String {
        switch self {
        case .flat: return "直接放入目标目录"
        case .byRating: return "按星级分目录 (1星 / 2星 / …)"
        case .byFocalRange: return "按焦段分目录 (广角 / 长焦 / …)"
        case .byLens: return "按镜头分目录"
        }
    }
}

struct OrganizeFileEntry {
    let url: URL
    let rating: Int
    let focalLength: Double?
    let lensModel: String
}

enum OrganizeFilesEngine {
    static func subfolderName(for entry: OrganizeFileEntry, grouping: OrganizeGroupingPolicy) -> String? {
        switch grouping {
        case .flat:
            return nil
        case .byRating:
            let r = min(max(entry.rating, 0), 5)
            return r > 0 ? "\(r)星" : "无星级"
        case .byFocalRange:
            return PhotoFocalRange.from(focalLength: entry.focalLength)?.folderName ?? "未知焦段"
        case .byLens:
            let invalid = CharacterSet(charactersIn: "/:\\\0\n\r")
            let clean = entry.lensModel
                .components(separatedBy: invalid)
                .joined(separator: "-")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return clean.isEmpty ? "未知镜头" : clean
        }
    }

    static func uniqueDestinationURL(for preferredURL: URL, fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> URL {
        if !fileExists(preferredURL) { return preferredURL }
        let dir = preferredURL.deletingLastPathComponent()
        let stem = preferredURL.deletingPathExtension().lastPathComponent
        let ext = preferredURL.pathExtension
        for n in 1...9999 {
            let candidateName = ext.isEmpty ? "\(stem)-\(n)" : "\(stem)-\(n).\(ext)"
            let candidate = dir.appendingPathComponent(candidateName)
            if !fileExists(candidate) { return candidate }
        }
        return preferredURL
    }

    static func execute(
        urls: [URL],
        to destinationFolder: URL,
        operation: OrganizeOperationKind,
        conflictPolicy: OrganizeConflictPolicy,
        includeSidecars: Bool = true
    ) throws -> OrganizeFilesResult {
        let entries = urls.map { OrganizeFileEntry(url: $0, rating: 0, focalLength: nil, lensModel: "") }
        return try executeGrouped(
            entries: entries,
            to: destinationFolder,
            grouping: .flat,
            operation: operation,
            conflictPolicy: conflictPolicy,
            includeSidecars: includeSidecars,
            unlockReadOnlyCopies: false
        )
    }

    static func executeGrouped(
        entries: [OrganizeFileEntry],
        to destinationFolder: URL,
        grouping: OrganizeGroupingPolicy,
        operation: OrganizeOperationKind,
        conflictPolicy: OrganizeConflictPolicy,
        includeSidecars: Bool = true,
        unlockReadOnlyCopies: Bool = true
    ) throws -> OrganizeFilesResult {
        let fm = FileManager.default
        try fm.createDirectory(at: destinationFolder, withIntermediateDirectories: true)

        var seen = Set<String>()
        var uniqueEntries: [OrganizeFileEntry] = []
        for entry in entries {
            let p = entry.url.standardizedFileURL.path
            if seen.insert(p).inserted { uniqueEntries.append(entry) }
        }

        var result = OrganizeFilesResult()
        var createdFolders = Set<String>()

        for entry in uniqueEntries {
            let targetDir: URL
            if let sub = subfolderName(for: entry, grouping: grouping), !sub.isEmpty {
                targetDir = destinationFolder.appendingPathComponent(sub, isDirectory: true)
            } else {
                targetDir = destinationFolder
            }

            let targetStd = targetDir.standardizedFileURL.path
            if createdFolders.insert(targetStd).inserted {
                try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
            }

            transferSingleFile(
                src: entry.url,
                to: targetDir,
                targetDirStd: targetStd,
                operation: operation,
                conflictPolicy: conflictPolicy,
                includeSidecars: includeSidecars,
                unlockReadOnlyCopy: operation == .copy && unlockReadOnlyCopies,
                fm: fm,
                result: &result
            )
        }
        return result
    }

    private static func transferSingleFile(
        src: URL,
        to destinationFolder: URL,
        targetDirStd: String,
        operation: OrganizeOperationKind,
        conflictPolicy: OrganizeConflictPolicy,
        includeSidecars: Bool,
        unlockReadOnlyCopy: Bool,
        fm: FileManager,
        result: inout OrganizeFilesResult
    ) {
        if src.deletingLastPathComponent().standardizedFileURL.path == targetDirStd {
            result.skipped += 1
            return
        }
        let preferred = destinationFolder.appendingPathComponent(src.lastPathComponent)
        func occupied(_ url: URL) -> Bool {
            fm.fileExists(atPath: url.path) || !BridgeFolderStore.existingSidecarURLs(for: url).isEmpty
        }
        if conflictPolicy == .skip && occupied(preferred) {
            result.skipped += 1
            return
        }
        let dest = uniqueDestinationURL(for: preferred, fileExists: occupied)
        var completed: [(from: URL, to: URL, moved: Bool)] = []
        func transfer(_ from: URL, _ to: URL, move: Bool) throws {
            if move { try fm.moveItem(at: from, to: to) }
            else { try fm.copyItem(at: from, to: to) }
            completed.append((from, to, move))
            if !move && unlockReadOnlyCopy { CardImportEngine.unlockLocalCopy(at: to) }
        }
        do {
            guard !occupied(dest) else { throw CocoaError(.fileWriteFileExists) }
            if includeSidecars {
                for sp in BridgeFolderStore.existingSidecarPairs(for: src, targetImageURL: dest) {
                    let shared = BridgeFolderStore.sharedSidecar(sp.from, of: src)
                    try transfer(sp.from, sp.to, move: operation == .move && !shared)
                }
            }
            try transfer(src, dest, move: operation == .move)
            if operation == .move { result.movedURLPairs.append((from: src, to: dest)) }
            result.succeeded += 1
        } catch {
            for step in completed.reversed() {
                do {
                    if step.moved { try fm.moveItem(at: step.to, to: step.from) }
                    else { try fm.removeItem(at: step.to) }
                } catch {
                    result.failed.append((url: step.to, reason: "旁档回退失败：" + error.localizedDescription))
                }
            }
            result.failed.append((url: src, reason: error.localizedDescription))
        }
    }
}
