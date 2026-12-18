import Foundation
import CoreGraphics
import Combine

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
                if cm.isBestShotCandidate {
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

    enum SubfolderScanOutcome {
        case loaded([URL])
        case failed(String)
    }

    static func subfoldersOutcome(of parent: URL) -> SubfolderScanOutcome {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isHiddenKey]
        do {
            let children = try FileManager.default.contentsOfDirectory(
                at: parent,
                includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles]
            )
            let filtered = children.filter { url in
                guard let rv = try? url.resourceValues(forKeys: Set(keys)) else { return false }
                return rv.isDirectory == true && rv.isPackage != true && rv.isHidden != true
            }.sorted {
                $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
            }
            return .loaded(filtered)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    static func subfolders(of parent: URL) -> [URL] {
        switch subfoldersOutcome(of: parent) {
        case .loaded(let urls): return urls
        case .failed: return []
        }
    }

    /// 枚举与某张源照片关联的全部可能旁档文件路径（支持 .ext.rawforge.json、旧 stem.rawforge.json、.ext.xmp、stem.xmp）。
    static func existingSidecarPairs(for imageURL: URL, targetImageURL: URL) -> [(from: URL, to: URL)] {
        let stem = imageURL.deletingPathExtension()
        let targetStem = targetImageURL.deletingPathExtension()
        let json: [(URL, URL)] = [
            (SidecarStore.url(for: imageURL), SidecarStore.url(for: targetImageURL)),
            (stem.appendingPathExtension("rawforge.json"), targetStem.appendingPathExtension("rawforge.json"))
        ]
        var pairs = json.filter { FileManager.default.fileExists(atPath: $0.0.path) }
        for (src, dst) in [(imageURL, targetImageURL), (stem, targetStem)] {
            for packet in XMPSidecar.existingPackets(at: src) {
                pairs.append((packet, dst.appendingPathExtension(packet.pathExtension)))
            }
        }
        var seen = Set<String>()
        return pairs.filter { src, dst in
            let path = src.standardizedFileURL.path
            return path != dst.standardizedFileURL.path && seen.insert(path).inserted
        }
    }

    static func sharedSidecar(_ file: URL, of image: URL) -> Bool {
        var siblingIndex = XMPSidecar.SiblingIndex()
        return sharedSidecar(file, of: image, siblingIndex: &siblingIndex)
    }

    static func sharedSidecar(_ file: URL, of image: URL, siblingIndex: inout XMPSidecar.SiblingIndex) -> Bool {
        let stem = image.deletingPathExtension()
        let path = file.standardizedFileURL.path
        guard path == stem.appendingPathExtension("rawforge.json").standardizedFileURL.path ||
                (file.pathExtension.lowercased() == "xmp" && file.deletingPathExtension().standardizedFileURL.path == stem.standardizedFileURL.path)
        else { return false }
        return siblingIndex.hasSibling(image)
    }

    static func existingSidecarURLs(for imageURL: URL) -> [URL] {
        let stem = imageURL.deletingPathExtension()
        let json = [SidecarStore.url(for: imageURL), stem.appendingPathExtension("rawforge.json")]
        let existing = json.filter { FileManager.default.fileExists(atPath: $0.path) }
            + XMPSidecar.existingPackets(at: imageURL) + XMPSidecar.existingPackets(at: stem)
        var seen = Set<String>()
        return existing.filter { seen.insert($0.standardizedFileURL.path).inserted }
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

enum BatchRenameMissingDatePolicy: String, Codable, CaseIterable {
    case fileDate, blank, skip

    var title: String {
        switch self {
        case .fileDate: return "使用文件日期"
        case .blank: return "留空"
        case .skip: return "跳过该行"
        }
    }
}

struct BatchRenameConfig: Equatable {
    var template: String = "{日期}_{原名}_{序号}"
    var customText: String = ""
    var startNumber: Int = 1
    var zeroPad: Int = 3
    var caseStyle: BatchRenameCaseStyle = .unchanged
    var missingDatePolicy: BatchRenameMissingDatePolicy = .fileDate
}

struct BatchRenamePreviewRow: Identifiable, Equatable {
    let id: UUID
    let sourceURL: URL
    let destinationURL: URL
    let originalName: String
    let newName: String
    var conflictReason: String?
    var conflictURL: URL? = nil
    var note: String? = nil
    var isUnchanged: Bool = false
    var hasConflict: Bool { conflictReason != nil }
    var willChange: Bool { !isUnchanged }
}

/// Snapshot of a renamed file captured right after the rename so undo can prove the
/// path still points at the same photo. Device + inode catch replacement/removal;
/// size + modification time catch in-place external edits.
struct BatchFileIdentity: Equatable {
    let device: UInt64
    let inode: UInt64
    let size: Int64
    let modifiedAt: TimeInterval

    static func capture(_ url: URL) -> BatchFileIdentity? {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        return BatchFileIdentity(
            device: UInt64(info.st_dev),
            inode: UInt64(info.st_ino),
            size: Int64(info.st_size),
            modifiedAt: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000
        )
    }
}

struct BatchRenameUndoError: LocalizedError {
    let summary: String
    let issues: [String]
    var errorDescription: String? {
        ([summary] + issues.map { "• " + $0 }).joined(separator: "\n")
    }
}

struct BatchRenameMove: Equatable {
    let from: URL
    let to: URL
    var toIdentity: BatchFileIdentity? = nil
}

struct BatchRenameReceipt: Equatable {
    let performedAt: Date
    let imageMoves: [BatchRenameMove]
    let sidecarMoves: [BatchRenameMove]
    var folderURL: URL? { imageMoves.first?.from.deletingLastPathComponent() }
}

enum BatchRenameEngine {
    static let knownTokens: [String] = ["原名", "日期", "序号", "相机", "自定义", "name", "date", "seq", "camera", "custom"]

    static func templateTokens(in template: String) -> [String] {
        var result: [String] = []
        var current = ""
        var inside = false
        for ch in template {
            if ch == "{" {
                inside = true
                current = ""
            } else if ch == "}" {
                if inside { result.append(current) }
                inside = false
            } else if inside {
                current.append(ch)
            }
        }
        return result
    }

    private static func hasUnclosedBrace(in template: String) -> Bool {
        var depth = 0
        for ch in template {
            if ch == "{" { depth += 1 }
            else if ch == "}" { depth -= 1; if depth < 0 { return true } }
        }
        return depth != 0
    }

    private static func editDistance(_ a: String, _ b: String) -> Int {
        let aa = Array(a), bb = Array(b)
        if aa.isEmpty { return bb.count }
        if bb.isEmpty { return aa.count }
        var row = Array(0...bb.count)
        for i in 1...aa.count {
            var prev = row[0]
            row[0] = i
            for j in 1...bb.count {
                let old = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, prev + (aa[i - 1] == bb[j - 1] ? 0 : 1))
                prev = old
            }
        }
        return row[bb.count]
    }

    static func suggestedToken(for token: String) -> String? {
        let lower = token.lowercased()
        let aliases: [String: String] = [
            "year": "date", "month": "date", "day": "date",
            "index": "seq", "number": "seq", "no": "seq", "num": "seq", "counter": "seq",
            "filename": "name", "title": "name"
        ]
        if let alias = aliases[lower] { return alias }
        var best: (token: String, distance: Int)?
        for candidate in knownTokens {
            let distance = editDistance(lower, candidate.lowercased())
            if distance <= 2, best == nil || distance < best!.distance {
                best = (candidate, distance)
            }
        }
        return best?.token
    }

    private static func tidyTemplateSeparators(_ raw: String) -> String {
        var out = raw
        while out.contains("__") { out = out.replacingOccurrences(of: "__", with: "_") }
        while out.contains("--") { out = out.replacingOccurrences(of: "--", with: "-") }
        return out.trimmingCharacters(in: CharacterSet(charactersIn: "_- "))
    }

    /// Whether paths in this directory collide case-insensitively. Falls back to the
    /// platform default (case-insensitive) when the volume cannot report the flag.
    static func isCaseInsensitiveVolume(at url: URL) -> Bool {
        !PhotoFileKey.caseSensitive(directory: url.deletingLastPathComponent())
    }

    /// Collision key used by rename execution and undo: honours the source volume's
    /// case rules so case-only renames are legal while true duplicates are blocked.
    static func collisionKey(_ url: URL) -> String {
        let path = url.standardizedFileURL.path
        return isCaseInsensitiveVolume(at: url) ? path.lowercased() : path
    }

    /// Cheap modification date via POSIX stat. `URL.resourceValues` per item costs
    /// hundreds of milliseconds across a 640-row preview.
    static func modificationDate(at url: URL) -> Date? {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        return Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000)
    }

    static func preview(
        items: [PhotoItem],
        config: BatchRenameConfig,
        fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) },
        caseInsensitive: ((URL) -> Bool)? = nil
    ) -> [BatchRenamePreviewRow] {
        var seenURLs = Set<String>()
        seenURLs.reserveCapacity(items.count)

        // DateFormatter.string costs ~0.3ms per call; a Calendar component read is
        // ~20x cheaper and keeps a 640-row preview (all missing capture dates) fast.
        let calendar = Calendar.current
        func dayString(_ date: Date) -> String {
            let c = calendar.dateComponents([.year, .month, .day], from: date)
            return String(format: "%04d%02d%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
        }
        let pad = min(max(config.zeroPad, 1), 6)

        let tokens = templateTokens(in: config.template)
        var unknownTokens: [String] = []
        for token in tokens where !knownTokens.contains(token) && !unknownTokens.contains(token) {
            unknownTokens.append(token)
        }
        var templateIssue: String?
        if config.template.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            templateIssue = L10n.tr("文件名模板为空")
        } else if !unknownTokens.isEmpty {
            let parts = unknownTokens.map { token -> String in
                if let suggestion = suggestedToken(for: token) {
                    return "未知字段 {\(token)}（是否想用 {\(suggestion)}？）"
                }
                return "未知字段 {\(token)}"
            }
            templateIssue = parts.joined(separator: "；") + "；可用字段：" + knownTokens.map { "{\($0)}" }.joined(separator: " ")
        } else if hasUnclosedBrace(in: config.template) {
            templateIssue = L10n.tr("文件名模板中有未闭合的 {")
        }

        var cleanedTemplate = config.template
        if !unknownTokens.isEmpty {
            for token in unknownTokens {
                cleanedTemplate = cleanedTemplate.replacingOccurrences(of: "{\(token)}", with: "")
            }
            cleanedTemplate = tidyTemplateSeparators(cleanedTemplate)
            if cleanedTemplate.isEmpty { cleanedTemplate = "{原名}" }
        } else if templateIssue != nil {
            cleanedTemplate = "{原名}"
        }

        // Parse once. Do not interpret braces in an original name, camera model
        // or custom text as more template tokens.
        enum Part {
            case literal(String), name, date, seq, camera, custom
        }
        var parts: [Part] = []
        var remainder = cleanedTemplate[...]
        while let open = remainder.firstIndex(of: "{"),
              let close = remainder[open...].firstIndex(of: "}") {
            if open != remainder.startIndex { parts.append(.literal(String(remainder[..<open]))) }
            switch remainder[remainder.index(after: open)..<close] {
            case "原名", "name": parts.append(.name)
            case "日期", "date": parts.append(.date)
            case "序号", "seq": parts.append(.seq)
            case "相机", "camera": parts.append(.camera)
            case "自定义", "custom": parts.append(.custom)
            default: break
            }
            remainder = remainder[remainder.index(after: close)...]
        }
        if !remainder.isEmpty { parts.append(.literal(String(remainder))) }
        let needsDate = tokens.contains("日期") || tokens.contains("date")
        let custom = sanitizeFilenameComponent(config.customText)
        let firstNumber = max(0, config.startNumber)

        // Use leaf names to query a directory snapshot. Construct sidecar URLs
        // only to report a conflict, or when a directory cannot be listed.
        struct Directory {
            let url: URL
            let prefix: String
            let insensitive: Bool
            let files: Set<String>?
            let hasSidecars: Bool
            let stems: [String: Int]

            init(url: URL, insensitive: Bool) {
                self.url = url
                self.insensitive = insensitive
                self.prefix = (insensitive ? url.path.lowercased() : url.path) + "/"
                guard let names = try? FileManager.default.contentsOfDirectory(atPath: url.path) else {
                    files = nil; hasSidecars = true; stems = [:]
                    return
                }
                let keys = insensitive ? Set(names.map { $0.lowercased() }) : Set(names)
                files = keys
                hasSidecars = keys.contains { $0.hasSuffix(".xmp") || $0.hasSuffix(".XMP") || $0.hasSuffix(".rawforge.json") }
                var counts: [String: Int] = [:]
                if hasSidecars {
                    for name in keys {
                        let filename = name as NSString
                        if Engine.browseSet.contains(filename.pathExtension.lowercased()) {
                            counts[filename.deletingPathExtension, default: 0] += 1
                        }
                    }
                }
                stems = counts
            }

            func key(_ name: String) -> String { insensitive ? name.lowercased() : name }
            func exists(_ name: String, fallback: (URL) -> Bool) -> Bool {
                files?.contains(key(name)) ?? fallback(url.appendingPathComponent(name, isDirectory: false))
            }
        }

        struct RawRow {
            let item: PhotoItem
            let src: URL
            let dst: URL
            let newName: String
            let formatIssue: String?
            let note: String?
            let folder: Directory
            let srcName: String
            let srcStem: String
            let dstStem: String
            let srcKey: String
            let dstKey: String
            var unchanged: Bool { srcName == newName }
        }
        var rawRows: [RawRow] = []
        rawRows.reserveCapacity(items.count)
        var directories: [String: Directory] = [:]
        var dstCount: [String: Int] = [:]
        var vacatingKeys = Set<String>()
        var finalStemCounts: [String: Int] = [:]

        for item in items {
            if Task.isCancelled { return [] }
            let src = item.url
            let directory = src.deletingLastPathComponent()
            let path = directory.path
            let original = src.lastPathComponent
            guard seenURLs.insert(path + "/" + original).inserted else { continue }
            let folder: Directory
            if let cached = directories[path] {
                folder = cached
            } else {
                folder = Directory(url: directory.standardizedFileURL,
                                   insensitive: caseInsensitive?(src) ?? isCaseInsensitiveVolume(at: src))
                directories[path] = folder
            }
            let origBase = (original as NSString).deletingPathExtension
            let ext = (original as NSString).pathExtension

            var note: String?
            var formatIssue: String? = templateIssue
            var dateStr = ""
            if needsDate, let date = item.captureDate {
                dateStr = dayString(date)
            } else if needsDate {
                switch config.missingDatePolicy {
                case .fileDate:
                    if let modified = modificationDate(at: src) {
                        dateStr = dayString(modified)
                        note = String(format: L10n.tr("缺少拍摄日期，已使用文件日期 %@"), dateStr)
                    } else {
                        note = L10n.tr("缺少拍摄日期，且无法读取文件日期，日期已留空")
                    }
                case .blank:
                    note = L10n.tr("缺少拍摄日期，日期已留空")
                case .skip:
                    if formatIssue == nil { formatIssue = L10n.tr("缺少拍摄日期（已设为跳过）") }
                }
            }

            var rendered = ""
            for part in parts {
                switch part {
                case .literal(let text): rendered += text
                case .name: rendered += origBase
                case .date: rendered += dateStr
                case .seq:
                    let (number, overflow) = firstNumber.addingReportingOverflow(rawRows.count)
                    if overflow {
                        formatIssue = L10n.tr("序号超出范围，请调小起始序号")
                    } else {
                        let value = String(number)
                        rendered += String(repeating: "0", count: max(0, pad - value.count)) + value
                    }
                case .camera: rendered += item.cameraModel.isEmpty ? "Camera" : sanitizeFilenameComponent(item.cameraModel)
                case .custom: rendered += custom
                }
            }
            rendered = sanitizeFilenameComponent(rendered)
            switch config.caseStyle {
            case .unchanged: break
            case .lowercase: rendered = rendered.lowercased()
            case .uppercase: rendered = rendered.uppercased()
            }

            if rendered.isEmpty {
                if formatIssue == nil { formatIssue = "目标文件名为空" }
                rendered = origBase
            }

            let fileName = ext.isEmpty ? rendered : "\(rendered).\(ext)"
            let dst = directory.appendingPathComponent(fileName, isDirectory: false)
            let srcKey = folder.prefix + folder.key(original), dstKey = folder.prefix + folder.key(fileName)
            dstCount[dstKey, default: 0] += 1
            if formatIssue == nil && srcKey != dstKey {
                vacatingKeys.insert(srcKey)
                let oldStem = folder.prefix + folder.key(origBase), newStem = folder.prefix + folder.key(rendered)
                finalStemCounts[oldStem, default: folder.stems[folder.key(origBase)] ?? 0] -= 1
                finalStemCounts[newStem, default: folder.stems[folder.key(rendered)] ?? 0] += 1
            }
            rawRows.append(RawRow(
                item: item, src: src, dst: dst, newName: fileName, formatIssue: formatIssue, note: note,
                folder: folder, srcName: original, srcStem: origBase, dstStem: rendered, srcKey: srcKey, dstKey: dstKey
            ))
        }

        // Match BridgeFolderStore.existingSidecarPairs including case-only moves.
        func sidecars(_ name: String, stem: String) -> [String] {
            [name + ".rawforge.json", stem + ".rawforge.json", name + ".xmp", stem + ".xmp", name + ".XMP", stem + ".XMP"]
        }
        var movingSidecars = Set<String>()
        var sharedIssues: [Int: (String, URL)] = [:]
        for (idx, row) in rawRows.enumerated() where row.folder.hasSidecars && !row.unchanged && row.formatIssue == nil {
            if Task.isCancelled { return [] }
            let folder = row.folder
            let from = sidecars(row.srcName, stem: row.srcStem)
            for (position, name) in from.enumerated() where folder.exists(name, fallback: fileExists) {
                movingSidecars.insert(folder.prefix + folder.key(name))
                guard !position.isMultiple(of: 2) else { continue }
                let existingCount = folder.stems[folder.key(row.srcStem)] ?? 0
                let finalCount = finalStemCounts[folder.prefix + folder.key(row.dstStem)] ?? 0
                if folder.files == nil || existingCount > 1 || finalCount > 1 {
                    let message = String(format: L10n.tr("同名照片共享旁档（%@），请先拆分旁档再重命名"), name)
                    sharedIssues[idx] = (message, folder.url.appendingPathComponent(name, isDirectory: false))
                    break
                }
            }
        }

        return rawRows.enumerated().map { idx, row in
            let srcKey = row.srcKey, dstKey = row.dstKey, unchanged = row.unchanged
            var reason: String? = row.formatIssue
            var conflictURL: URL?
            if reason == nil, !unchanged {
                if let shared = sharedIssues[idx] {
                    reason = shared.0
                    conflictURL = shared.1
                } else if row.folder.hasSidecars {
                    let folder = row.folder
                    for name in sidecars(row.newName, stem: row.dstStem)
                        where folder.exists(name, fallback: fileExists) && !movingSidecars.contains(folder.prefix + folder.key(name)) {
                        reason = String(format: L10n.tr("目标旁档已存在：%@"), name)
                        conflictURL = folder.url.appendingPathComponent(name, isDirectory: false)
                        break
                    }
                }
            }
            if reason == nil, (dstCount[dstKey] ?? 0) > 1 {
                reason = "批内重名冲突"
                conflictURL = row.dst
            }
            if reason == nil, !unchanged, dstKey != srcKey,
               !vacatingKeys.contains(dstKey),
               row.folder.exists(row.newName, fallback: fileExists) {
                reason = "目录内已存在同名文件"
                conflictURL = row.dst
            }
            return BatchRenamePreviewRow(
                id: row.item.id,
                sourceURL: row.src,
                destinationURL: row.dst,
                originalName: row.srcName,
                newName: row.newName,
                conflictReason: reason,
                conflictURL: conflictURL,
                note: row.note,
                isUnchanged: unchanged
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
            throw NSError(domain: "Phos.BatchRename", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "没有会更名的文件"])
        }

        let imagePairs = actionable.map { BatchRenameMove(from: $0.sourceURL, to: $0.destinationURL) }
        var sidecarPairs: [BatchRenameMove] = []
        for row in actionable {
            for sp in BridgeFolderStore.existingSidecarPairs(for: row.sourceURL, targetImageURL: row.destinationURL) {
                sidecarPairs.append(BatchRenameMove(from: sp.from, to: sp.to))
            }
        }

        var checkIndex = XMPSidecar.SiblingIndex()
        for pair in imagePairs {
            if BridgeFolderStore.existingSidecarURLs(for: pair.from).contains(where: {
                BridgeFolderStore.sharedSidecar($0, of: pair.from, siblingIndex: &checkIndex)
            }) {
                throw NSError(domain: "Phos.BatchRename", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "同名照片共享旁档，请先拆分旁档再重命名。"
                ])
            }
        }
        try validateSidecarDestinations(images: imagePairs, sidecars: sidecarPairs)
        try performTwoPhaseMoves(imagePairs + sidecarPairs)
        // Capture identity only after the move succeeds; a failed move leaves no receipt.
        let stampedImages = imagePairs.map { BatchRenameMove(from: $0.from, to: $0.to, toIdentity: BatchFileIdentity.capture($0.to)) }
        let stampedSidecars = sidecarPairs.map { BatchRenameMove(from: $0.from, to: $0.to, toIdentity: BatchFileIdentity.capture($0.to)) }
        return BatchRenameReceipt(performedAt: Date(), imageMoves: stampedImages, sidecarMoves: stampedSidecars)
    }

    static func undo(receipt: BatchRenameReceipt) throws {
        let fm = FileManager.default
        var issues: [String] = []
        let currentSourceKeys = Set(receipt.imageMoves.map { collisionKey($0.to) })
        for mv in receipt.imageMoves {
            let mapping = "\(mv.from.lastPathComponent) → \(mv.to.lastPathComponent)"
            guard let recorded = mv.toIdentity else {
                issues.append("\(mapping)：改名收据缺少文件身份，无法确认仍是原照片")
                continue
            }
            guard let now = BatchFileIdentity.capture(mv.to) else {
                issues.append("\(mapping)：新路径的文件已不存在（可能已被移走）")
                continue
            }
            if now.device != recorded.device || now.inode != recorded.inode {
                issues.append("\(mapping)：新路径已被其他文件替换")
            } else if now.size != recorded.size || abs(now.modifiedAt - recorded.modifiedAt) > 0.0005 {
                issues.append("\(mapping)：文件内容已被外部修改")
            }
        }
        for mv in receipt.imageMoves where fm.fileExists(atPath: mv.from.path) && !currentSourceKeys.contains(collisionKey(mv.from)) {
            issues.append("\(mv.from.lastPathComponent) → \(mv.to.lastPathComponent)：原路径已被其他文件占用")
        }
        if !issues.isEmpty {
            throw BatchRenameUndoError(summary: "已停止撤销，未移动任何文件。以下文件与改名收据不一致（原 → 新）：", issues: issues)
        }

        let images = receipt.imageMoves.map { BatchRenameMove(from: $0.to, to: $0.from) }
        var all = images
        var undoSiblingIndex = XMPSidecar.SiblingIndex()
        var sidecarIssues: [String] = []
        // Include records first created under the new name, not only those in the receipt.
        for image in images {
            for pair in BridgeFolderStore.existingSidecarPairs(for: image.from, targetImageURL: image.to) {
                if BridgeFolderStore.sharedSidecar(pair.from, of: image.from, siblingIndex: &undoSiblingIndex) {
                    sidecarIssues.append("\(pair.from.lastPathComponent)：共享旁档无法随照片回退")
                    continue
                }
                all.append(BatchRenameMove(from: pair.from, to: pair.to))
            }
        }
        if !sidecarIssues.isEmpty {
            throw BatchRenameUndoError(summary: "已停止撤销，未移动任何文件。以下旁档无法随照片回退：", issues: sidecarIssues)
        }
        do {
            try validateSidecarDestinations(images: images, sidecars: Array(all.dropFirst(images.count)))
        } catch {
            throw BatchRenameUndoError(summary: "已停止撤销，未移动任何文件：原路径存在会冲突的旁档。", issues: [error.localizedDescription])
        }
        try performTwoPhaseMoves(all)
    }

    private static func validateSidecarDestinations(images: [BatchRenameMove], sidecars: [BatchRenameMove]) throws {
        // A photo without edits must not inherit unrelated metadata under its new name.
        let moving = Set(sidecars.map { collisionKey($0.from) })
        let arriving = Set(sidecars.map { collisionKey($0.to) })
        // A second format can appear after preview. Moving a stem-based XMP
        // or JSON into that directory would apply one photo's edits to both.
        var delta: [String: Int] = [:]
        var index = XMPSidecar.SiblingIndex()
        if !sidecars.isEmpty {
            for image in images {
                delta[collisionKey(image.from.deletingPathExtension()), default: 0] -= 1
                delta[collisionKey(image.to.deletingPathExtension()), default: 0] += 1
            }
        }
        for move in images {
            if !sidecars.isEmpty {
                let stem = collisionKey(move.to.deletingPathExtension())
                if arriving.contains(stem + ".xmp") || arriving.contains(stem + ".XMP") || arriving.contains(stem + ".rawforge.json") {
                    guard let existing = index.photoCount(atStemOf: move.to), existing + (delta[stem] ?? 0) <= 1 else {
                        throw NSError(domain: "Phos.BatchRename", code: 2, userInfo: [
                            NSLocalizedDescriptionKey: L10n.tr("目标有同名照片会共享旁档，请更换名称。")
                        ])
                    }
                }
            }
            for file in BridgeFolderStore.existingSidecarURLs(for: move.to)
                where !moving.contains(collisionKey(file)) {
                throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: file.path])
            }
        }
    }

    private static func performTwoPhaseMoves(_ moves: [BatchRenameMove]) throws {
        guard !moves.isEmpty else { return }
        let sources = Set(moves.map { collisionKey($0.from) })
        let destinations = Set(moves.map { collisionKey($0.to) })
        guard sources.count == moves.count, destinations.count == moves.count else {
            throw CocoaError(.fileWriteFileExists)
        }
        let fm = FileManager.default
        for mv in moves {
            guard fm.fileExists(atPath: mv.from.path) else { throw CocoaError(.fileNoSuchFile) }
            if fm.fileExists(atPath: mv.to.path), !sources.contains(collisionKey(mv.to)) {
                throw CocoaError(.fileWriteFileExists)
            }
        }
        let stamp = UUID().uuidString.prefix(8)
        var staged: [(temp: URL, dest: URL, orig: URL)] = []

        do {
            for (idx, mv) in moves.enumerated() {
                guard fm.fileExists(atPath: mv.from.path) else { throw CocoaError(.fileNoSuchFile) }
                let tmp = mv.from.deletingLastPathComponent()
                    .appendingPathComponent(".__phos_rename_\(stamp)_\(idx)", isDirectory: false)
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

/// Debounced, cancellable preview coordinator for BatchRenameSheet. Typing only submits
/// the latest template: earlier requests are cancelled while debouncing, disk checks run
/// off the main actor, and conflicts/execute always read the same `rows` snapshot.
@MainActor
final class BatchRenamePreviewModel: ObservableObject {
    @Published private(set) var rows: [BatchRenamePreviewRow] = []
    @Published private(set) var isComputing = false
    @Published private(set) var activeKey: String?
    @Published private(set) var completedKey: String?
    private(set) var computeCount = 0
    private var work: Task<Void, Never>?

    static func requestKey(items: [PhotoItem], config: BatchRenameConfig) -> String {
        var hasher = Hasher()
        hasher.combine(items.count)
        for item in items {
            hasher.combine(item.id)
            hasher.combine(item.url)
            hasher.combine(item.captureDate)
            hasher.combine(item.cameraModel)
        }
        hasher.combine(config.template)
        hasher.combine(config.customText)
        hasher.combine(config.startNumber)
        hasher.combine(config.zeroPad)
        hasher.combine(config.caseStyle.rawValue)
        hasher.combine(config.missingDatePolicy.rawValue)
        return "\(items.count)-\(hasher.finalize())"
    }

    func isFresh(_ key: String) -> Bool {
        completedKey == key && activeKey == key && !isComputing
    }

    func submit(items: [PhotoItem], config: BatchRenameConfig, debounceNanoseconds: UInt64 = 140_000_000) {
        let key = Self.requestKey(items: items, config: config)
        if key == completedKey && activeKey == key {
            isComputing = false
            return
        }
        activeKey = key
        isComputing = true
        work?.cancel()
        let snapshot = items
        let cfg = config
        work = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: debounceNanoseconds) } catch { return }
            guard !Task.isCancelled else { return }
            let calculation = Task.detached(priority: .userInitiated) {
                BatchRenameEngine.preview(items: snapshot, config: cfg)
            }
            let result = await withTaskCancellationHandler { await calculation.value } onCancel: { calculation.cancel() }
            guard !Task.isCancelled, let self, self.activeKey == key else { return }
            self.rows = result
            self.completedKey = key
            self.isComputing = false
            self.computeCount += 1
        }
    }

    func cancel() {
        work?.cancel()
        work = nil
        isComputing = false
    }

    func settle() async { await work?.value }
}

enum OrganizeOperationKind: String, Codable, CaseIterable, Sendable {
    case copy, move

    var title: String {
        self == .copy ? "复制到目标文件夹" : "移动到目标文件夹"
    }
}

enum OrganizeConflictPolicy: String, Codable, CaseIterable, Sendable {
    case autoNumber, skip

    var title: String {
        self == .autoNumber ? "自动编号保留两份" : "跳过已存在文件"
    }
}

extension Sidecar {
    /// True when the sidecar carries user-visible edits or marks rather than defaults.
    var hasRetainedEdits: Bool {
        params != EditParams() || rating != 0 || picked || rejected || colorLabel != .none
            || !keywords.isEmpty || !snapshots.isEmpty || !virtualCopies.isEmpty
    }
}

struct OrganizePlan: Equatable, Sendable {
    var total: Int = 0
    var processable: Int = 0
    var skippedSameFolder: Int = 0
    var skippedExisting: Int = 0
    var autoNumbered: Int = 0
    var orphanEditedSidecarURLs: [URL] = []
    var orphanSourceURLs: [URL] = []
    var blockingReason: String?
    var skipped: Int { skippedSameFolder + skippedExisting }
    var hasWork: Bool { processable > 0 }

    var nothingToOrganizeMessage: String {
        if let blockingReason { return blockingReason }
        if skippedExisting > 0 {
            return String(format: L10n.tr("已在目标目录 %d 张，另有 %d 张与现有照片或旁档重名。可改用自动编号或更换目录。"),
                          skippedSameFolder, skippedExisting)
        }
        return String(format: L10n.tr("没有可处理的文件：%d 张已在目标目录中（将跳过 %d 张）。请改选目标目录或新建子文件夹。"),
                      skippedSameFolder, skipped)
    }
}

struct OrganizeFilesResult: Sendable {
    var succeeded: Int = 0
    var skipped: Int = 0
    var failed: [(url: URL, reason: String)] = []
    var movedURLPairs: [(from: URL, to: URL)] = []
    var copiedURLs: [URL] = []
    var deliveredURLs: [URL] { copiedURLs + movedURLPairs.map(\.to) }
    var wasCancelled: Bool = false
    var autoIncludedSidecarCount: Int = 0
}

enum OrganizeGroupingPolicy: String, Codable, CaseIterable, Sendable {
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

struct OrganizeFileEntry: Sendable {
    let url: URL
    let rating: Int
    let focalLength: Double?
    let lensModel: String
    var expectedIdentity: String? = nil
}

/// Pin the chosen directory even for destinations that do not exist at preview time.
struct OrganizeDirectoryIdentity: Equatable, Sendable {
    let url: URL
    private let ancestor: URL
    private let identity: String
    private let resolved: String

    init(_ url: URL) {
        self.url = url
        var parent = url.standardizedFileURL
        while !FileManager.default.fileExists(atPath: parent.path), parent.path != "/" {
            let next = parent.deletingLastPathComponent()
            guard next != parent else { break }
            parent = next
        }
        ancestor = parent
        identity = Self.directoryID(parent)
        resolved = CardImportEngine.canonicalURL(url).path
    }

    private static func directoryID(_ url: URL) -> String {
        var st = stat()
        guard stat(url.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else { return "" }
        return "\(st.st_dev):\(st.st_ino):\(st.st_birthtimespec.tv_sec):\(st.st_birthtimespec.tv_nsec)"
    }

    var pinnedExistingDirectory: Bool {
        !identity.isEmpty && ancestor.path == url.standardizedFileURL.path
    }

    var stillMatches: Bool {
        !identity.isEmpty && identity == Self.directoryID(ancestor)
            && CardImportEngine.canonicalURL(url).path == resolved
    }

    static func fileID(_ url: URL) -> String? {
        var st = stat()
        guard url.isFileURL, lstat(url.path, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { return nil }
        return "\(st.st_dev):\(st.st_ino):\(st.st_birthtimespec.tv_sec):\(st.st_birthtimespec.tv_nsec):\(st.st_size):\(st.st_mtimespec.tv_sec):\(st.st_mtimespec.tv_nsec)"
    }
}

/// Snapshot used only for a preview. The actual transfer still checks every
/// destination on disk. Account for files staged earlier in the same request.
final class PhotoDestinationDirectory {
    let url: URL
    let canonicalPath: String
    private let caseInsensitive: Bool
    private let needsLiveCheck: Bool
    private var names: Set<String>

    init(_ url: URL) {
        self.url = url
        let canonical = CardImportEngine.canonicalURL(url)
        let fm = FileManager.default
        var ancestor = canonical
        while !fm.fileExists(atPath: ancestor.path), ancestor.path != "/" {
            let parent = ancestor.deletingLastPathComponent()
            if parent == ancestor { break }
            ancestor = parent
        }
        let insensitive = (try? ancestor.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?.volumeSupportsCaseSensitiveNames != true
        self.caseInsensitive = insensitive
        self.canonicalPath = insensitive ? canonical.path.lowercased() : canonical.path
        let files = try? fm.contentsOfDirectory(atPath: canonical.path)
        self.needsLiveCheck = files == nil && fm.fileExists(atPath: canonical.path)
        self.names = Set((files ?? []).map { insensitive ? $0.lowercased() : $0 })
    }

    func isSameFolder(as canonicalSource: String) -> Bool {
        canonicalPath == (caseInsensitive ? canonicalSource.lowercased() : canonicalSource)
    }

    func occupied(_ candidate: URL) -> Bool {
        let filename = candidate.lastPathComponent
        let name = caseInsensitive ? filename.lowercased() : filename
        let stem = (name as NSString).deletingPathExtension
        if names.contains(name) || names.contains(name + ".rawforge.json") || names.contains(name + ".xmp")
            || names.contains(stem + ".rawforge.json") || names.contains(stem + ".xmp")
            || names.contains(name + ".XMP") || names.contains(stem + ".XMP") { return true }
        return needsLiveCheck && (FileManager.default.fileExists(atPath: candidate.path)
                                    || !BridgeFolderStore.existingSidecarURLs(for: candidate).isEmpty)
    }

    func reserve(_ destination: URL) {
        let name = destination.lastPathComponent
        names.insert(caseInsensitive ? name.lowercased() : name)
    }

    func reserveUnique(_ requested: URL, fileExists: ((URL) -> Bool)? = nil) -> URL {
        let dest = OrganizeFilesEngine.uniqueDestinationURL(for: requested) { occupied($0) || fileExists?($0) == true }
        reserve(dest)
        return dest
    }
}

/// 整理页「新建子文件夹」的解析结果：目标 URL 与校验问题（nil = 可用）。
struct OrganizeDestinationResolution: Equatable, Sendable {
    let url: URL
    let issue: String?
}

enum OrganizeFilesEngine {
    /// 整理页自填子目录：始终以「用户最初选择的父目录」为根解析并校验。
    /// 保留 UI 既有约定（首尾空白裁掉，`/` 替换为 `-`，例如 `a/b` → `a-b`）；
    /// `.` / `..` 直接拒绝；解析后（含符号链接、已存在的别名）必须仍在 `parent` 内，
    /// 且不得落在存储卡 / 只读卷。`parent` 是用户选择的目录，不是拼上子目录后的目标。
    static func resolveOrganizeSubfolder(
        _ raw: String,
        within parent: URL,
        cards: [CameraCardVolume] = []
    ) -> OrganizeDestinationResolution {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
        if trimmed.isEmpty { return OrganizeDestinationResolution(url: parent, issue: nil) }
        if trimmed == "." || trimmed == ".." {
            return OrganizeDestinationResolution(
                url: parent,
                issue: L10n.tr("子文件夹名称不能是「.」或「..」，请填写所选目录下的单层文件夹名。")
            )
        }
        let candidate = parent.appendingPathComponent(trimmed, isDirectory: true)
        // 失效的符号链接：`fileExists` 为 false，canonicalURL 不会解引用它，会被误判为
        // 「父目录下尚不存在的新目录」。提前拒绝，让预览与执行一致地阻止。
        if let rv = try? candidate.resourceValues(forKeys: [.isSymbolicLinkKey]), rv.isSymbolicLink == true,
           !FileManager.default.fileExists(atPath: candidate.path) {
            return OrganizeDestinationResolution(
                url: candidate,
                issue: L10n.tr("子文件夹是指向不存在位置的符号链接，请更换名称或修复链接。")
            )
        }
        if let issue = CardImportEngine.destinationIssue(candidate, within: parent, cards: cards) {
            return OrganizeDestinationResolution(url: candidate, issue: issue)
        }
        return OrganizeDestinationResolution(url: candidate, issue: nil)
    }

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
            return clean.isEmpty || clean == "." || clean == ".." ? "未知镜头" : clean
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

    /// Whether an existing sidecar for this image holds edits/marks worth preserving.
    /// Damaged JSON and any XMP are treated conservatively as retained content.
    static func sidecarHasRetainedContent(_ sidecarURL: URL) -> Bool {
        if sidecarURL.pathExtension.lowercased() == "json" {
            if let data = try? Data(contentsOf: sidecarURL),
               let sidecar = try? JSONDecoder().decode(Sidecar.self, from: data) {
                return sidecar.hasRetainedEdits
            }
            return true
        }
        return true
    }

    /// Private edited sidecars that would be left behind by an image-only move.
    static func editedPrivateSidecarURLs(for imageURL: URL, siblingIndex: inout XMPSidecar.SiblingIndex) -> [URL] {
        BridgeFolderStore.existingSidecarURLs(for: imageURL).filter { file in
            guard !BridgeFolderStore.sharedSidecar(file, of: imageURL, siblingIndex: &siblingIndex) else { return false }
            return sidecarHasRetainedContent(file)
        }
    }

    /// Preflight shared by the sheet and the model: how many entries would actually
    /// transfer, which would be skipped (already at destination / name occupied), and
    /// which edited private sidecars an image-only move would orphan.
    static func plan(
        entries: [OrganizeFileEntry],
        to destinationFolder: URL,
        grouping: OrganizeGroupingPolicy,
        operation: OrganizeOperationKind,
        conflictPolicy: OrganizeConflictPolicy,
        includeSidecars: Bool = true,
        fileExists: ((URL) -> Bool)? = nil,
        cards: [CameraCardVolume] = [],
        shouldCancel: (() -> Bool)? = nil,
        containmentRoot: URL? = nil
    ) -> OrganizePlan {
        var plan = OrganizePlan()
        // 整理页的 `to:` 是拼上自填子目录后的目标；用户最初选择的父目录由
        // `containmentRoot` 传入。必须先按原始父目录校验一次（`to:` 不能同时充当校验根，
        // 否则 `..` 或指向外部的符号链接会把校验根一起带到外面而放行）。
        if let root = containmentRoot,
           let issue = CardImportEngine.destinationIssue(destinationFolder, within: root, cards: cards) {
            plan.total = Set(entries.map { $0.url.standardizedFileURL.path }).count
            plan.blockingReason = issue
            plan.processable = 0
            return plan
        }
        var seen = Set<String>()
        var sources = [String: String]()
        var sourceNames = [String: Set<String>]()
        var destinations = [String: PhotoDestinationDirectory]()
        var siblingIndex = XMPSidecar.SiblingIndex()
        for entry in entries {
            if Task.isCancelled || shouldCancel?() == true { return OrganizePlan() }
            guard seen.insert(entry.url.standardizedFileURL.path).inserted else { continue }
            plan.total += 1
            let group = subfolderName(for: entry, grouping: grouping) ?? ""
            let directory: PhotoDestinationDirectory
            if let known = destinations[group] {
                directory = known
            } else {
                let target = group.isEmpty ? destinationFolder : destinationFolder.appendingPathComponent(group, isDirectory: true)
                if let reason = CardImportEngine.destinationIssue(target, within: destinationFolder, cards: cards) {
                    plan.blockingReason = reason
                    plan.processable = 0
                    return plan
                }
                directory = PhotoDestinationDirectory(target)
                destinations[group] = directory
            }
            let parent = entry.url.deletingLastPathComponent()
            let source = sources[parent.path] ?? CardImportEngine.canonicalURL(parent).path
            sources[parent.path] = source
            if directory.isSameFolder(as: source) {
                plan.skippedSameFolder += 1
                continue
            }
            let preferred = directory.url.appendingPathComponent(entry.url.lastPathComponent)
            let occupied = directory.occupied(preferred) || fileExists?(preferred) == true
            if conflictPolicy == .skip && occupied {
                plan.skippedExisting += 1
                continue
            }
            let destination: URL
            if occupied {
                plan.autoNumbered += 1
                destination = directory.reserveUnique(preferred, fileExists: fileExists)
            } else {
                destination = preferred
                directory.reserve(preferred)
            }
            plan.processable += 1
            // A shared XMP or legacy JSON at the first destination can also
            // occupy the stem of another item in a RAW + JPEG pair.
            if includeSidecars || operation == .move {
                if sourceNames[parent.path] == nil {
                    sourceNames[parent.path] = Set((try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? [])
                }
                let srcStem = entry.url.deletingPathExtension().lastPathComponent
                for ext in ["xmp", "rawforge.json"] where sourceNames[parent.path]?.contains(srcStem + "." + ext) == true {
                    directory.reserve(destination.deletingPathExtension().appendingPathExtension(ext))
                }
            }
            if operation == .move && !includeSidecars {
                let edited = editedPrivateSidecarURLs(for: entry.url, siblingIndex: &siblingIndex)
                if !edited.isEmpty {
                    plan.orphanEditedSidecarURLs.append(contentsOf: edited)
                    plan.orphanSourceURLs.append(entry.url)
                }
            }
        }
        return plan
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
        unlockReadOnlyCopies: Bool = true,
        cards: [CameraCardVolume] = [],
        containmentRoot: URL? = nil,
        expectedDirectory: OrganizeDirectoryIdentity? = nil,
        shouldCancel: (@Sendable () -> Bool)? = nil,
        onProgress: (@Sendable (_ completed: Int, _ total: Int) -> Void)? = nil
    ) throws -> OrganizeFilesResult {
        let fm = FileManager.default
        // 校验根：有原始父目录就用它，而不是把解析后的目标自身当根。
        let root = containmentRoot ?? destinationFolder
        let initialDestination = expectedDirectory ?? OrganizeDirectoryIdentity(destinationFolder)
        let changedLocation = L10n.tr("目标位置已改变，请重新选择文件夹。")
        guard initialDestination.url.standardizedFileURL == destinationFolder.standardizedFileURL,
              initialDestination.stillMatches else {
            throw NSError(domain: "Phos.Organize", code: 3, userInfo: [NSLocalizedDescriptionKey: changedLocation])
        }
        if let issue = CardImportEngine.destinationIssue(destinationFolder, within: root, cards: cards) {
            throw NSError(domain: "Phos.Organize", code: 1, userInfo: [NSLocalizedDescriptionKey: issue])
        }
        if Task.isCancelled || shouldCancel?() == true { return OrganizeFilesResult(wasCancelled: true) }
        try fm.createDirectory(at: destinationFolder, withIntermediateDirectories: true)
        let createdDestination = OrganizeDirectoryIdentity(destinationFolder)

        var seen = Set<String>()
        var uniqueEntries: [OrganizeFileEntry] = []
        for entry in entries {
            let p = entry.url.standardizedFileURL.path
            if seen.insert(p).inserted { uniqueEntries.append(entry) }
        }

        var result = OrganizeFilesResult()
        var createdFolders = Set<String>()
        var siblingIndex = XMPSidecar.SiblingIndex()
        var sourceFolders = [URL: String]()
        let total = uniqueEntries.count

        for (index, entry) in uniqueEntries.enumerated() {
            if shouldCancel?() == true || Task.isCancelled {
                result.wasCancelled = true
                break
            }
            let targetDir: URL
            if let sub = subfolderName(for: entry, grouping: grouping), !sub.isEmpty {
                targetDir = destinationFolder.appendingPathComponent(sub, isDirectory: true)
            } else {
                targetDir = destinationFolder
            }

            guard initialDestination.stillMatches, createdDestination.stillMatches else {
                result.failed.append((entry.url, changedLocation))
                onProgress?(index + 1, total)
                continue
            }
            if let id = entry.expectedIdentity, OrganizeDirectoryIdentity.fileID(entry.url) != id {
                result.failed.append((entry.url, L10n.tr("原片已被替换或移走，未处理。")))
                onProgress?(index + 1, total)
                continue
            }
            if operation == .move && CameraCardDetector.protectsLocation(entry.url, cards: cards) {
                result.failed.append((entry.url, L10n.tr("来源已变为存储卡或只读卷，未移动。")))
                onProgress?(index + 1, total)
                continue
            }

            // Validate the resolved category again at write time. One failed
            // category must not hide the receipts for earlier completed moves.
            let targetStd = CardImportEngine.canonicalURL(targetDir).path
            let parent = entry.url.deletingLastPathComponent()
            let sourceStd = sourceFolders[parent] ?? CardImportEngine.canonicalURL(parent).path
            sourceFolders[parent] = sourceStd
            if targetStd == sourceStd {
                result.skipped += 1
                onProgress?(index + 1, total)
                continue
            }
            // 写入前复验：既要在解析目标内（防分类子目录逃逸），也要在最初选择的
            // 父目录内（防目标在预览后被替换成指向外部的链接）。
            if let issue = CardImportEngine.destinationIssue(targetDir, within: destinationFolder, cards: cards)
                ?? CardImportEngine.destinationIssue(targetDir, within: root, cards: cards) {
                result.failed.append((entry.url, issue))
                onProgress?(index + 1, total)
                continue
            }
            if !createdFolders.contains(targetStd) {
                do {
                    try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
                    createdFolders.insert(targetStd)
                } catch {
                    result.failed.append((entry.url, error.localizedDescription))
                    onProgress?(index + 1, total)
                    continue
                }
            }

            // Safety net for B08: moving edited photos without their sidecars would
            // silently orphan adjustments/snapshots/marks. When the caller passed
            // includeSidecars=false but this photo has edited private sidecars, carry
            // them anyway and report it; the sheet also blocks this combination first.
            var autoIncludeSidecars = false
            if operation == .move && !includeSidecars {
                let edited = editedPrivateSidecarURLs(for: entry.url, siblingIndex: &siblingIndex)
                autoIncludeSidecars = !edited.isEmpty
            }

            transferSingleFile(
                src: entry.url,
                expectedIdentity: entry.expectedIdentity,
                to: targetDir,
                targetDirStd: targetStd,
                operation: operation,
                conflictPolicy: conflictPolicy,
                includeSidecars: includeSidecars || autoIncludeSidecars,
                autoIncludedSidecars: autoIncludeSidecars,
                unlockReadOnlyCopy: operation == .copy && unlockReadOnlyCopies,
                fm: fm,
                siblingIndex: &siblingIndex,
                result: &result
            )
            onProgress?(index + 1, total)
        }
        return result
    }

    private static func transferSingleFile(
        src: URL,
        expectedIdentity: String?,
        to destinationFolder: URL,
        targetDirStd: String,
        operation: OrganizeOperationKind,
        conflictPolicy: OrganizeConflictPolicy,
        includeSidecars: Bool,
        autoIncludedSidecars: Bool,
        unlockReadOnlyCopy: Bool,
        fm: FileManager,
        siblingIndex: inout XMPSidecar.SiblingIndex,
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
        var movedAutomaticSidecars = 0
        func transfer(_ from: URL, _ to: URL, move: Bool) throws {
            if (try? from.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true {
                throw NSError(domain: "Phos.Organize", code: 2, userInfo: [NSLocalizedDescriptionKey: L10n.tr("照片或旁档是符号链接，请选择实际文件。")])
            }
            if move { try fm.moveItem(at: from, to: to) }
            else { try fm.copyItem(at: from, to: to) }
            completed.append((from, to, move))
            if !move && unlockReadOnlyCopy { CardImportEngine.unlockLocalCopy(at: to) }
        }
        do {
            guard !occupied(dest) else { throw CocoaError(.fileWriteFileExists) }
            if includeSidecars {
                for sp in BridgeFolderStore.existingSidecarPairs(for: src, targetImageURL: dest) {
                    let moveSidecar = operation == .move && !BridgeFolderStore.sharedSidecar(sp.from, of: src, siblingIndex: &siblingIndex)
                    try transfer(sp.from, sp.to, move: moveSidecar)
                    if autoIncludedSidecars && moveSidecar { movedAutomaticSidecars += 1 }
                }
            }
            // A slow sidecar copy may have yielded time for another app to replace the source.
            if let id = expectedIdentity, OrganizeDirectoryIdentity.fileID(src) != id {
                throw NSError(domain: "Phos.Organize", code: 4, userInfo: [NSLocalizedDescriptionKey: L10n.tr("原片已被替换或移走，未处理。")])
            }
            try transfer(src, dest, move: operation == .move)
            result.autoIncludedSidecarCount += movedAutomaticSidecars
            if operation == .move { result.movedURLPairs.append((from: src, to: dest)) }
            else { result.copiedURLs.append(dest) }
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

// MARK: - 废纸篓逐文件报告（B12）

struct PhotoTrashFailure: Equatable, Sendable {
    let url: URL
    let reason: String
}

struct PhotoTrashReport: Equatable, Sendable {
    var trashedOriginals: [URL] = []
    var originalFailures: [PhotoTrashFailure] = []
    var trashedSidecars: [URL] = []
    var sidecarLeftovers: [PhotoTrashFailure] = []
    var sharedSidecarsKept: [URL] = []
    var skippedVirtualCopies: Int = 0

    var totalTrashed: Int { trashedOriginals.count }
    var hasIssues: Bool { !originalFailures.isEmpty || !sidecarLeftovers.isEmpty }
    /// Anything the user must see after a trash run (failures, leftovers, or shared
    /// sidecars deliberately kept in place).
    var needsAttention: Bool { hasIssues || !sharedSidecarsKept.isEmpty }

    var headline: String {
        var parts: [String] = ["已将 \(trashedOriginals.count) 张照片移至废纸篓"]
        if !originalFailures.isEmpty { parts.append("原片失败 \(originalFailures.count) 张") }
        if !sidecarLeftovers.isEmpty { parts.append("旁档遗留 \(sidecarLeftovers.count) 份") }
        if !sharedSidecarsKept.isEmpty { parts.append("共享旁档保留 \(sharedSidecarsKept.count) 份") }
        if skippedVirtualCopies > 0 { parts.append("已排除虚拟副本 \(skippedVirtualCopies) 个") }
        return parts.joined(separator: "；")
    }

    /// Plain-text checklist used by the copy action and the report sheet.
    var checklist: String {
        var lines: [String] = [headline]
        if !originalFailures.isEmpty {
            lines.append("原片失败（\(originalFailures.count)）：")
            lines.append(contentsOf: originalFailures.map { "• \($0.url.path)：\($0.reason)" })
        }
        if !sidecarLeftovers.isEmpty {
            lines.append("旁档遗留（\(sidecarLeftovers.count)）：")
            lines.append(contentsOf: sidecarLeftovers.map { "• \($0.url.path)：\($0.reason)" })
        }
        if !sharedSidecarsKept.isEmpty {
            lines.append("共享旁档保留（\(sharedSidecarsKept.count)，仍被同目录其他照片使用）：")
            lines.append(contentsOf: sharedSidecarsKept.map { "• \($0.path)" })
        }
        if !trashedSidecars.isEmpty {
            lines.append("已随照片移入废纸篓的旁档（\(trashedSidecars.count)）：")
            lines.append(contentsOf: trashedSidecars.map { "• \($0.path)" })
        }
        if !trashedOriginals.isEmpty {
            lines.append("已移入废纸篓的原片（\(trashedOriginals.count)）：")
            lines.append(contentsOf: trashedOriginals.map { "• \($0.path)" })
        }
        return lines.joined(separator: "\n")
    }
}

enum PhotoTrashEngine {
    /// Per-file trash execution with an injectable trash closure so partial failures can
    /// be exercised without touching the system Trash. Every requested URL is handled at
    /// most once; failures and leftovers accumulate instead of overwriting each other.
    static func execute(
        urls: [URL],
        trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) -> PhotoTrashReport {
        var seen = Set<String>()
        var uniqueURLs: [URL] = []
        for url in urls {
            let p = url.standardizedFileURL.path
            if seen.insert(p).inserted { uniqueURLs.append(url) }
        }
        var report = PhotoTrashReport()
        var siblingIndex = XMPSidecar.SiblingIndex()
        var seenShared = Set<String>()
        for url in uniqueURLs {
            let sidecars = BridgeFolderStore.existingSidecarURLs(for: url)
            var privateSidecars: [URL] = []
            for sidecar in sidecars {
                if BridgeFolderStore.sharedSidecar(sidecar, of: url, siblingIndex: &siblingIndex) {
                    let p = sidecar.standardizedFileURL.path
                    if seenShared.insert(p).inserted { report.sharedSidecarsKept.append(sidecar) }
                } else {
                    privateSidecars.append(sidecar)
                }
            }
            do {
                try trash(url)
                report.trashedOriginals.append(url)
            } catch {
                report.originalFailures.append(PhotoTrashFailure(url: url, reason: error.localizedDescription))
                continue
            }
            for sidecar in privateSidecars {
                do {
                    try trash(sidecar)
                    report.trashedSidecars.append(sidecar)
                } catch {
                    report.sidecarLeftovers.append(PhotoTrashFailure(url: sidecar, reason: error.localizedDescription))
                }
            }
        }
        return report
    }
}
