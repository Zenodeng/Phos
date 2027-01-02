import Foundation
import CryptoKit
import CoreImage

#if !PHOS_TESTING || PHOS_APP_TESTING
struct StyleEstimateSample: Sendable {
    let input: StylePairEstimator.Input
    let version: StyleInputVersion
    let params: EditParams
    let receipt: StyleEstimateReceipt
}

struct StyleLearningRequest: Sendable {
    let id: UUID
    let appending: Bool
    var name: String
    let folder: URL
    let directory: URL
    var reviewAll = false
    var estimate: StyleEstimateSample?
}

/// Fingerprint the winning record and its alternatives. A newly qualified
/// packet, new sibling or replacement with the same display name invalidates
/// a selection, even while Vision is extracting features.
struct StyleInputVersion: Equatable, Sendable {
    let photo: PhotoSourceStamp
    let jsonURL: URL
    let json: PhotoSourceStamp?
    let xmpURL: URL
    let xmp: PhotoSourceStamp?
    let sibling: Bool

    init?(_ url: URL, index: inout XMPSidecar.SiblingIndex) {
        guard let stamp = PhotoSourceStamp.capture(url) else { return nil }
        photo = stamp
        jsonURL = SidecarStore.existingURL(for: url)
        json = PhotoSourceStamp.capture(jsonURL)
        xmpURL = XMPSidecar.url(for: url)
        xmp = PhotoSourceStamp.capture(xmpURL)
        sibling = index.hasSibling(url)
    }
}

struct StyleLearningReview: Sendable, Identifiable {
    enum Reason: String, Sendable, CaseIterable {
        case empty, inaccessible, noRecord, defaultValues, rating, crop, invalidJSON, invalidXMP
        case unreadablePhoto, conflict, shared, virtual, duplicate, renamed, revision, legacy, capacity
        case otherOwner, changed
        var text: String {
            switch self {
            case .empty: return L10n.tr("未找到支持的照片")
            case .inaccessible: return L10n.tr("没有读取权限或文件夹不可用")
            case .noRecord: return L10n.tr("没有调色记录")
            case .defaultValues: return L10n.tr("未调整颜色或明暗")
            case .rating: return L10n.tr("只有星级或筛选标记")
            case .crop: return L10n.tr("只有裁剪或局部调整")
            case .invalidJSON: return L10n.tr("Phos 记录损坏或无法读取")
            case .invalidXMP: return L10n.tr("XMP 损坏或无法读取")
            case .unreadablePhoto: return L10n.tr("照片无法解码")
            case .conflict: return L10n.tr("同时有两份调色记录，优先采用 Phos JSON，跳过 XMP")
            case .shared: return L10n.tr("多张照片共用记录，请指定归属")
            case .virtual: return L10n.tr("请选择要学习的虚拟副本")
            case .duplicate: return L10n.tr("相同版本已收录，已跳过")
            case .renamed: return L10n.tr("同图改名，请核对原文件名。相同调色只保留一份")
            case .revision: return L10n.tr("调色已改变，选中将另存为新版本")
            case .legacy: return L10n.tr("旧样片同名，确认后可另加一张")
            case .capacity: return L10n.tr("超过剩余容量，默认不加入")
            case .otherOwner: return L10n.tr("这份共享记录已归入另一张照片")
            case .changed: return L10n.tr("照片、版本或调色记录已改变，请重新扫描。")
            }
        }

        var failure: Bool {
            switch self {
            case .inaccessible, .invalidJSON, .invalidXMP, .unreadablePhoto, .changed: return true
            default: return false
            }
        }
    }

    struct Notice: Identifiable, Sendable {
        let id = UUID()
        let url: URL
        let reason: Reason
        let detail: String
        let choiceHint: Bool
    }

    struct Sample: Identifiable, Sendable {
        let id = UUID()
        let url: URL
        let version: StyleInputVersion
        let record: URL
        let copyName: String?
        let params: EditParams
        let origin: StyleSampleOrigin
        var checks: [Reason]

        var label: String {
            let source = origin.estimated == true
                ? (origin.adjustedAfterEstimate == true ? L10n.tr("估算后已调整") : L10n.tr("成片估算"))
                : (record.pathExtension.lowercased() == "xmp" ? "XMP" : "Phos JSON")
            return [copyName ?? L10n.tr("原片"), source, String(format: "%+.2f EV", params.exposure)]
                .joined(separator: " · ")
        }
    }

    let id = UUID()
    var request: StyleLearningRequest
    let previous: StyleProfileStore.Snapshot?
    var photos: [URL] = []
    var references: [URL] = []
    var samples: [Sample] = []
    var notices: [Notice] = []
    var selected = Set<UUID>()
    var awaitingSelection = false
    var added = 0
    var capacity: Int { max(0, StyleProfileStore.limit - (previous?.profile.sampleCount ?? 0)) }
    var jpegCount: Int { photos.filter { ["jpeg", "jpg", "jpe", "jfif"].contains($0.pathExtension.lowercased()) }.count }
    var chosen: [Sample] { samples.filter { selected.contains($0.id) } }

    var omitted: [Sample] { samples.filter { !selected.contains($0.id) } }
    var displayedNotices: [Notice] { notices.filter { !$0.choiceHint } }

    /// Multiple owners of the same legacy packet are alternatives. A packet
    /// may also contain several independently learnable virtual copies.
    var eligibleVersionCount: Int {
        struct Version: Hashable {
            let packet: Data
            let copy: UUID?
        }
        var seen = Set<Version>()
        return samples.reduce(into: 0) { count, candidate in
            if let packet = candidate.origin.sharedRecord,
               !seen.insert(Version(packet: packet, copy: candidate.origin.copyID)).inserted { return }
            count += 1
        }
    }

    var breakdown: String {
        let failures = Set(displayedNotices.filter { $0.reason.failure }.map(\.url))
        let accepted = Set(chosen.map(\.url))
        let other = Set(photos).subtracting(accepted).subtracting(failures)
        var text = String(format: L10n.tr("未选或跳过 %d 张 · 读取失败 %d 项"), other.count, failures.count)
        if !omitted.isEmpty {
            text += String(format: L10n.tr(" · %d 个版本未选"), omitted.count)
        }
        return text
    }

    func relative(_ url: URL) -> String {
        let prefix = request.folder.standardizedFileURL.path + "/"
        let path = url.standardizedFileURL.path
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : url.lastPathComponent
    }

    var summary: String {
        let rawCount = photos.filter { Engine.rawSet.contains($0.pathExtension.lowercased()) }.count
        let count = String(format: L10n.tr("照片 %d 张（RAW %d，JPG %d）· 可学习 %d 个版本"),
                           photos.count, rawCount, jpegCount, eligibleVersionCount)
        if photos.isEmpty { return notices.first?.reason.text ?? Reason.empty.text }
        if awaitingSelection {
            return count + "\n" + (capacity == 0 ? Reason.capacity.text + " · " + L10n.tr("档案已满，请新建档案。")
                : L10n.tr("请核对下方版本。未勾选的项目不会写入。"))
        }
        if added > 0 {
            return count + "\n" + String(format: L10n.tr("已加入 %d 个版本，共 %d 个样片"), added,
                                           (previous?.profile.sampleCount ?? 0) + added)
        }
        if let reason = notices.first(where: { $0.reason.failure })?.reason {
            return count + "\n" + reason.text + " · " + L10n.tr("档案未更改")
        }
        if notices.contains(where: { $0.reason == .noRecord }) {
            if references.count >= 2 {
                return count + "\n" + L10n.tr("未找到调色记录。可直接从多张成片学习色调和明暗，无需原图。")
            }
            if references.isEmpty {
                return count + "\n" + L10n.tr("没有找到调色记录。请选择含 Phos JSON 或 XMP 的目录，或到「成片反解」另选成片。")
            }
            if rawCount > 0 {
                return count + "\n" + L10n.tr("找到了 RAW 和成片，缺少调色记录。请在「成片反解」中指定同一画面的原图和成片，预览估算效果。")
            }
            return count + "\n" + L10n.tr("缺少 Phos JSON 或 XMP 调色记录。可选原图估算参数，或用成片为其他照片对色。")
        }
        return count + "\n" + (notices.first?.reason.text ?? Reason.noRecord.text) + " · " + L10n.tr("档案未更改")
    }

    mutating func note(_ reason: Reason, _ url: URL, _ detail: String = "", choiceHint: Bool = false) {
        notices.append(Notice(url: url, reason: reason, detail: detail, choiceHint: choiceHint))
    }

    mutating func toggle(_ sample: Sample) {
        guard awaitingSelection, samples.contains(where: { $0.id == sample.id }) else { return }
        if selected.remove(sample.id) != nil { return }
        // A shared record belongs to a single photo. Also exclude a renamed
        // duplicate of the exact same version within this import.
        let incompatible = chosen.filter { old in
            (sample.origin.sharedRecord != nil && sample.origin.sharedRecord == old.origin.sharedRecord &&
             sample.url != old.url) ||
            (old.origin.sameVersionSource(as: sample.origin) &&
             PersonalStyleEngine.styleParameters(sample.params) == PersonalStyleEngine.styleParameters(old.params))
        }
        let next = selected.subtracting(incompatible.map(\.id))
        guard next.count < capacity else { return }
        selected = next.union([sample.id])
    }

    func validateSelection() throws {
        guard !selected.isEmpty, chosen.count == selected.count else { throw StyleProfileStore.Failure.selection }
        guard selected.count <= capacity else { throw StyleProfileStore.Failure.full }
        var index = XMPSidecar.SiblingIndex()
        if let estimate = request.estimate, !estimate.input.unchanged { throw StyleProfileStore.Failure.selection }
        var owners = [Data: URL]()
        for value in chosen {
            try Task.checkCancellation()
            guard value.version == StyleInputVersion(value.url, index: &index) else {
                throw StyleProfileStore.Failure.selection
            }
            if let copy = value.origin.copyID {
                guard let record = try SidecarStore.read(for: value.url),
                      record.virtualCopies.filter({ $0.id == copy && $0.params == (request.estimate?.input.base ?? value.params) }).count == 1
                else { throw StyleProfileStore.Failure.selection }
            }
            if let record = value.origin.sharedRecord,
               let owner = owners.updateValue(value.url, forKey: record), owner != value.url {
                throw StyleProfileStore.Failure.selection
            }
        }
    }
}

enum StyleLearningScanner {
    typealias Review = StyleLearningReview

    static func scan(_ request: StyleLearningRequest) throws -> Review {
        let old = request.appending ? try StyleProfileStore.snapshot(request.id, in: request.directory) : nil
        guard old?.profile.isReference != true else { throw StyleProfileStore.Failure.selection }
        var review = Review(request: request, previous: old)
        if let estimate = request.estimate {
            return try singleEstimate(estimate, request: request)
        }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
        var dirs = [request.folder]
        while let next = dirs.popLast() {
            try Task.checkCancellation()
            do {
                let files = try FileManager.default.contentsOfDirectory(at: next, includingPropertiesForKeys: Array(keys),
                                                                          options: [.skipsHiddenFiles])
                for file in files {
                    do {
                        let info = try file.resourceValues(forKeys: keys)
                        guard info.isSymbolicLink != true else { continue }
                        if info.isDirectory == true {
                            if (try? file.resourceValues(forKeys: [.isPackageKey]).isPackage) != true { dirs.append(file) }
                        } else if info.isRegularFile == true, Engine.browseSet.contains(file.pathExtension.lowercased()) {
                            review.photos.append(file)
                        }
                    } catch { review.note(.inaccessible, file) }
                }
            } catch { review.note(.inaccessible, next) }
        }
        review.photos.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        if review.photos.isEmpty && review.notices.isEmpty { review.note(.empty, request.folder) }
        var index = XMPSidecar.SiblingIndex()
        var cache = PhotoDigestCache()
        for url in review.photos {
            try Task.checkCancellation()
            autoreleasepool { inspect(url, review: &review, index: &index, cache: &cache) }
        }
        try Task.checkCancellation()
        review.awaitingSelection = (request.reviewAll && !review.samples.isEmpty) || review.samples.contains { !$0.checks.isEmpty }
        return review
    }

    /// Explicit opt-in only. Use the staged parameters without first writing
    /// them to the photo. Estimated samples always start a separate profile.
    private static func singleEstimate(_ estimate: StyleEstimateSample, request: StyleLearningRequest) throws -> Review {
        let input = estimate.input
        guard !request.appending, input.unchanged, estimate.params != input.base,
              PersonalStyleEngine.hasMeaningfulEdits(estimate.params) else { throw StyleProfileStore.Failure.selection }
        var cache = PhotoDigestCache()
        let digest = try cache.digest(for: input.original, stamp: input.originalStamp, shouldCancel: nil)
        let referenceDigest = try cache.digest(for: input.reference, stamp: input.referenceStamp, shouldCancel: nil)
        let receipt = estimate.receipt
        guard receipt.matches(digest, copy: input.copyID), receipt.referenceDigest == referenceDigest,
              receipt.baseDigest == (try StyleEstimateReceipt.fingerprint(input.base)),
              receipt.resultDigest == (try StyleEstimateReceipt.fingerprint(estimate.params)) else {
            throw StyleProfileStore.Failure.selection
        }
        let origin = StyleSampleOrigin(photoDigest: digest, copyID: input.copyID, estimated: true,
                                       receipt: receipt, adjustedAfterEstimate: false, confirmedPair: true)
        let value = Review.Sample(url: input.original, version: estimate.version, record: input.reference,
                                  copyName: input.copyID == nil ? nil : L10n.tr("副本"),
                                  params: estimate.params, origin: origin, checks: [])
        var review = Review(request: request, previous: nil)
        review.photos = [input.original]
        review.samples = [value]
        review.selected = [value.id]
        return review
    }

    private static func inspect(_ url: URL, review: inout Review, index: inout XMPSidecar.SiblingIndex,
                                cache: inout PhotoDigestCache) {
        guard let version = StyleInputVersion(url, index: &index),
              FileManager.default.isReadableFile(atPath: url.path) else { review.note(.inaccessible, url); return }
        let rendered = !Engine.rawSet.contains(url.pathExtension.lowercased())
        guard PersonalStyleEngine.loadFastPreviewCI(for: url, maxPixelSize: 128) != nil else {
            review.note(.unreadablePhoto, url); return
        }
        if rendered { review.references.append(url) }
        var phos: Sidecar?
        var xmp: Sidecar?
        if version.json != nil {
            do { phos = try SidecarStore.read(for: url) }
            catch { review.note(.invalidJSON, url, version.jsonURL.lastPathComponent) }
        }
        if let stamp = version.xmp {
            if stamp.identity.size <= 8 * 1024 * 1024, let data = try? Data(contentsOf: version.xmpURL),
               let packet = XMPSidecar.parse(data: data) {
                xmp = packet.toSidecar(cameraModel: PhotoEXIFHints.read(from: url).cameraModel)
            } else { review.note(.invalidXMP, url, version.xmpURL.lastPathComponent) }
        }
        guard phos != nil || xmp != nil else {
            if version.json == nil && version.xmp == nil { review.note(.noRecord, url) }
            return
        }
        let meaningful = PersonalStyleEngine.hasMeaningfulEdits
        let preferPhos = phos.map { meaningful($0.params) } ?? false
        let useXMP = xmp.map { meaningful($0.params) } ?? false
        let edits = phos?.virtualCopies.filter { meaningful($0.params) } ?? []
        if !preferPhos && !useXMP && edits.isEmpty {
            let records = [phos, xmp].compactMap { $0 }
            if records.contains(where: { PersonalStyleEngine.styleParameters($0.params) != $0.params }) {
                review.note(.crop, url)
            } else if records.contains(where: { $0.rating != 0 || $0.picked || $0.rejected || $0.colorLabel != .none }) {
                review.note(.rating, url)
            } else { review.note(.defaultValues, url) }
            return
        }
        guard let digest = try? cache.digest(for: url, stamp: version.photo, shouldCancel: nil) else {
            review.note(.changed, url); return
        }
        if preferPhos && useXMP {
            review.note(.conflict, url, version.jsonURL.lastPathComponent + " / " + version.xmpURL.lastPathComponent)
        }
        if preferPhos, let phos {
            add(phos.params, record: version.jsonURL, copy: nil, resume: phos.resume, url: url, version: version,
                digest: digest, stemRecord: version.jsonURL != SidecarStore.url(for: url), review: &review)
        } else if useXMP, let xmp {
            add(xmp.params, record: version.xmpURL, copy: nil, url: url, version: version,
                digest: digest, stemRecord: XMPSidecar.existingPacket(at: url) == nil, review: &review,
                requiresReview: phos == nil && version.json != nil)
        }
        for copy in edits {
            add(copy.params, record: version.jsonURL, copy: copy, resume: copy.resume, url: url, version: version,
                digest: digest, stemRecord: version.jsonURL != SidecarStore.url(for: url), review: &review)
        }
    }

    private static func add(_ params: EditParams, record: URL, copy: VirtualCopy?, resume: PhotoEditResume? = nil, url: URL,
                            version: StyleInputVersion, digest: Data, stemRecord: Bool, review: inout Review,
                            requiresReview: Bool = false) {
        // Remember the owner even if a sibling is removed or appears later.
        // Preserve the volume's case rules and never persist an absolute path.
        let directory = record.deletingLastPathComponent()
        let insensitive = (try? directory.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
            .volumeSupportsCaseSensitiveNames) == false
        let path = record.resolvingSymlinksInPath().path.precomposedStringWithCanonicalMapping
        let sharedKey = stemRecord ? Data(SHA256.hash(data: Data((insensitive ? path.lowercased() : path).utf8))) : nil
        var origin = StyleSampleOrigin(photoDigest: digest, copyID: copy?.id, sharedRecord: sharedKey)
        if let resume, resume.version == 1, let receipt = resume.history.estimate {
            guard receipt.matches(digest, copy: copy?.id) else {
                review.note(.changed, url, record.lastPathComponent)
                return
            }
            origin.estimated = true
            origin.receipt = receipt
            origin.adjustedAfterEstimate = receipt.resultDigest != (try? StyleEstimateReceipt.fingerprint(params))
        }
        let label = copy?.name ?? record.lastPathComponent
        var checks: [Review.Reason] = []
        if stemRecord && version.sibling { checks.append(.shared) }
        if copy != nil { checks.append(.virtual) }
        if requiresReview { checks.append(.invalidJSON) }
        let cleaned = PersonalStyleEngine.styleParameters(params)
        for prior in review.previous?.profile.exemplars ?? [] {
            if let known = prior.origin {
                if sharedKey != nil && known.sharedRecord == sharedKey && known.photoDigest != digest {
                    review.note(.otherOwner, url, prior.fileName); return
                }
                guard known.sameVersionSource(as: origin) else { continue }
                let renamed = prior.fileName != url.lastPathComponent
                if prior.params == cleaned {
                    review.note(renamed ? .renamed : .duplicate, url, prior.fileName)
                    return
                }
                if renamed { checks.append(.renamed) }
                checks.append(.revision)
            } else if prior.fileName.localizedCaseInsensitiveCompare(url.lastPathComponent) == .orderedSame {
                checks.append(.legacy)
            }
        }
        if let other = review.samples.first(where: { $0.origin.sameVersionSource(as: origin) }) {
            checks.append(PersonalStyleEngine.styleParameters(other.params) == cleaned ? .renamed : .revision)
        }
        if review.selected.count >= review.capacity { checks.append(.capacity) }
        var seen = Set<Review.Reason>()
        checks = checks.filter { seen.insert($0).inserted }
        for check in checks where check != .invalidJSON { review.note(check, url, label, choiceHint: true) }
        let sample = Review.Sample(url: url, version: version, record: record, copyName: copy?.name,
                                   params: params, origin: origin, checks: checks)
        if checks.isEmpty { review.selected.insert(sample.id) }
        review.samples.append(sample)
    }
}
#endif
