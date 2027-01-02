import Foundation
import CoreImage
import ImageIO
import Accelerate

#if !PHOS_TESTING || PHOS_APP_TESTING
/// One downsampled, orientation-corrected image at a time. Pair suggestions
/// only rank candidates. They never count as a user's confirmation.
enum StyleCollectionIndex {
    enum Issue: Error, LocalizedError, Sendable {
        case unreadable, raw, flat, duplicate, alreadySaved, changed, inaccessible, empty, tooMany
        case sameSource, notEnough, incompatible, unconfirmed, mixed, noChange, noMatches

        var errorDescription: String? {
            switch self {
            case .unreadable: return L10n.tr("无法读取照片")
            case .raw: return L10n.tr("RAW 只能作为原图")
            case .flat: return L10n.tr("缺少可用的明暗细节")
            case .duplicate: return L10n.tr("与本批另一张重复")
            case .alreadySaved: return L10n.tr("此样片已收录")
            case .changed: return L10n.tr("文件或版本已变化，请重新扫描并核对。")
            case .inaccessible: return L10n.tr("没有读取权限或文件夹不可用")
            case .empty: return L10n.tr("未找到支持的照片")
            case .tooMany: return L10n.tr("一次最多检查 1,000 个文件，请分批选择。")
            case .sameSource: return L10n.tr("此原图版本已有配对，请另选版本或取消前一对。")
            case .notEnough: return L10n.tr("请至少选两张不同成片，建议从三张风格相近的照片开始。")
            case .incompatible: return L10n.tr("成片参考和参数样片需分别建档。")
            case .unconfirmed: return L10n.tr("请先核对并勾选同一画面，左边为原图，右边为成片。")
            case .mixed: return L10n.tr("请将黑白和彩色成片分开学习。")
            case .noChange: return L10n.tr("没有新样片，档案未更改。")
            case .noMatches: return L10n.tr("没有可用的估算。请检查失败项并重新配对。")
            }
        }
    }

    struct Asset: Identifiable, Sendable {
        let id = UUID()
        let url: URL
        let stamp: PhotoSourceStamp
        let digest: Data
        let thumbnail: CGImage
        let sample: FinishedStyle.Sample?
        let fingerprint: Fingerprint
        let capture: (model: String, time: String)?

        var isRaw: Bool { Engine.rawSet.contains(url.pathExtension.lowercased()) }
        var unchanged: Bool { PhotoSourceStamp.capture(url) == stamp }
        var name: String { url.lastPathComponent }

        static func read(_ url: URL, original: Bool) throws -> Asset {
            let ext = url.pathExtension.lowercased()
            let raw = Engine.rawSet.contains(ext)
            guard original || !raw else { throw Issue.raw }
            guard Engine.browseSet.contains(ext), url.isFileURL,
                  let stamp = PhotoSourceStamp.capture(url) else { throw Issue.unreadable }
            try Task.checkCancellation()
            var cache = PhotoDigestCache()
            let digest = try cache.digest(for: url, stamp: stamp, shouldCancel: nil)
            let image: CIImage
            if raw {
                guard let loaded = PersonalStyleEngine.loadFastPreviewCI(for: url, maxPixelSize: 512) else {
                    throw Issue.unreadable
                }
                image = loaded
            } else {
                // A stale embedded thumbnail or a nearby sidecar is not the
                // delivered print. Decode its pixels, with the embedded ICC.
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 512,
                    kCGImageSourceShouldCacheImmediately: true
                ]
                guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary),
                      CGImageSourceGetStatusAtIndex(src, 0) == .statusComplete else { throw Issue.unreadable }
                image = CIImage(cgImage: cg)
            }
            try Task.checkCancellation()
            let e = image.extent
            guard e.width >= 16, e.height >= 16, !e.isInfinite else { throw Issue.unreadable }
            let sample = raw ? nil : FinishedStyle.Sample.measure(image, name: url.lastPathComponent, digest: digest)
            guard original || sample != nil, let fp = Fingerprint(image) else { throw Issue.flat }
            let edge: CGFloat = 176
            let scale = min(1, edge / max(e.width, e.height))
            let resized = image.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
                               .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            guard let thumb = Engine.ctx.createCGImage(resized, from: resized.extent.integral, format: .RGBA8,
                                                        colorSpace: Engine.srgb) else { throw Issue.unreadable }
            let capture = StylePairEstimator.captureTime(url)
            guard PhotoSourceStamp.capture(url) == stamp else { throw Issue.changed }
            return Asset(url: url, stamp: stamp, digest: digest, thumbnail: thumb, sample: sample,
                         fingerprint: fp, capture: capture)
        }
    }

    /// Centered 40×40 luminance and horizontal/vertical gradients. Work on
    /// pooled intensities so an export's compression has little influence.
    struct Fingerprint: Sendable {
        let light: [Float]
        let edges: [Float]
        let aspect: Double
        init?(_ image: CIImage) {
            let w = 40, side = w * 4
            let e = image.extent
            aspect = e.width / e.height
            let normalized = image.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
                .transformed(by: CGAffineTransform(scaleX: CGFloat(side) / e.width, y: CGFloat(side) / e.height))
            var pixels = [UInt8](repeating: 0, count: side * side * 4)
            Engine.ctx.render(normalized, toBitmap: &pixels, rowBytes: side * 4,
                              bounds: CGRect(x: 0, y: 0, width: side, height: side), format: .RGBA8, colorSpace: Engine.srgb)
            var cells = [Float](repeating: 0, count: w * w)
            for y in 0..<side {
                for x in 0..<side {
                    let p = (y * side + x) * 4
                    let l = 0.2126 * Float(pixels[p]) + 0.7152 * Float(pixels[p + 1]) + 0.0722 * Float(pixels[p + 2])
                    cells[(y / 4) * w + x / 4] += l / 16
                }
            }
            var gradient = [Float]()
            gradient.reserveCapacity(2 * w * (w - 1))
            for i in cells.indices {
                if i % w > 0 { gradient.append(cells[i] - cells[i - 1]) }
                if i >= w { gradient.append(cells[i] - cells[i - w]) }
            }
            func normalize(_ values: [Float]) -> [Float]? {
                let avg = vDSP.mean(values)
                let centered = vDSP.add(-avg, values)
                let length = vDSP.sumOfSquares(centered).squareRoot()
                guard length.isFinite && length > 1 else { return nil }
                return vDSP.divide(centered, length)
            }
            guard let light = normalize(cells), let edges = normalize(gradient) else { return nil }
            self.light = light
            self.edges = edges
        }

        func compare(_ other: Self) -> Similarity {
            Similarity(light: vDSP.dot(light, other.light), edges: vDSP.dot(edges, other.edges))
        }
    }

    struct Similarity: Sendable {
        let light: Float
        let edges: Float
        var score: Float { (light + edges) * 0.5 }
        var aligned: Bool { light >= 0.93 && edges >= 0.60 }
    }

    struct Suggestion: Sendable {
        let original: UUID
        let similarity: Similarity
        let clear: Bool
    }

    private struct Rank {
        var item: UUID?
        var best: Similarity?
        var second: Float = -2
        mutating func add(_ id: UUID, _ s: Similarity) {
            let high = best?.score ?? -2
            if s.score > high { second = high; best = s; item = id }
            else { second = max(second, s.score) }
        }
        var distinct: Bool { (best?.score ?? -2) - second >= 0.1 }
    }

    static func suggestions(originals: [Asset], exports: [Asset]) throws -> [UUID: Suggestion] {
        guard !originals.isEmpty, !exports.isEmpty else { return [:] }
        var forward = Array(repeating: Rank(), count: exports.count)
        var backward = Array(repeating: Rank(), count: originals.count)
        for (i, ref) in exports.enumerated() {
            try Task.checkCancellation()
            for (j, src) in originals.enumerated() {
                if j % 32 == 0 { try Task.checkCancellation() }
                guard src.digest != ref.digest, abs(src.fingerprint.aspect / ref.fingerprint.aspect - 1) < 0.035 else { continue }
                if let a = src.capture, let b = ref.capture, a.model == b.model && a.time != b.time { continue }
                let similarity = src.fingerprint.compare(ref.fingerprint)
                forward[i].add(src.id, similarity)
                backward[j].add(ref.id, similarity)
            }
        }
        let reverse = Dictionary(uniqueKeysWithValues: zip(originals.map(\.id), backward))
        var results = [UUID: Suggestion]()
        for (i, ref) in exports.enumerated() {
            let top = forward[i]
            guard let best = top.best, best.aligned, let src = top.item, let other = reverse[src] else { continue }
            let distinct = top.distinct && other.item == ref.id && other.distinct
            results[ref.id] = Suggestion(original: src, similarity: best, clear: distinct)
        }
        return results
    }
}
#endif
