import Foundation
import CoreImage
import ImageIO

#if !PHOS_TESTING || PHOS_APP_TESTING
/// A manual, same-composition comparison. This never writes a sidecar or
/// trains a profile. The rendered reference is decoded as pixels only.
enum StylePairEstimator {
    enum Failure: LocalizedError {
        case original, reference, identical, reversed, mismatch, captureConflict, changed, noGain

        var errorDescription: String? {
            switch self {
            case .original: return L10n.tr("请选择可读取的原图。原图会在工作区打开。")
            case .reference: return L10n.tr("请选择可读取的成片，例如 JPG、HEIC 或 TIFF。")
            case .identical: return L10n.tr("原图和成片是同一文件。请另选一张。")
            case .reversed: return L10n.tr("方向可能反了。请把 RAW 选作原图，把导出的照片选作成片。")
            case .captureConflict: return L10n.tr("两张照片记录的拍摄时间不同，请核对原图与成片。不同照片可用「对色」。")
            case .mismatch: return L10n.tr("画面或裁剪差异较大，请核对是否为同一张照片。不同照片可用「对色」。")
            case .changed: return L10n.tr("原图、成片或当前编辑已变化，请重新选择并预览。")
            case .noGain: return L10n.tr("没有找到能稳定接近成片的调整，保留当前参数。")
            }
        }
    }

    struct Input: Sendable {
        let original: URL
        let originalStamp: PhotoSourceStamp
        let reference: URL
        let referenceStamp: PhotoSourceStamp
        let photoID: UUID
        let copyID: UUID?
        let base: EditParams

        var unchanged: Bool {
            PhotoSourceStamp.capture(original) == originalStamp &&
            PhotoSourceStamp.capture(reference) == referenceStamp
        }
    }

    struct Estimate: Sendable {
        let input: Input
        let params: EditParams
        let before: Double
        let after: Double
        let originalThumb: CGImage
        let referenceThumb: CGImage
        let sourceDigest: Data
        let referenceDigest: Data

        func receipt(for params: EditParams) throws -> StyleEstimateReceipt {
            try StyleEstimateReceipt(photoDigest: sourceDigest, referenceDigest: referenceDigest,
                                     copyID: input.copyID, baseDigest: StyleEstimateReceipt.fingerprint(input.base),
                                     resultDigest: StyleEstimateReceipt.fingerprint(params))
        }
    }

    /// A contradiction is useful negative evidence. Matching timestamps
    /// (including identical seconds in a burst) are never proof of identity.
    static func captureTime(_ url: URL) -> (model: String, time: String)? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let fields = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let tiff = fields[kCGImagePropertyTIFFDictionary] as? [CFString: Any],
              let exif = fields[kCGImagePropertyExifDictionary] as? [CFString: Any],
              let rawModel = tiff[kCGImagePropertyTIFFModel] as? String,
              let time = exif[kCGImagePropertyExifDateTimeOriginal] as? String, time.count == 19,
              time.prefix(4) != "0000" else { return nil }
        let model = rawModel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return model.isEmpty ? nil : (model, time)
    }

    private static func thumbnail(_ image: CIImage) throws -> CGImage {
        let size = grid(image.extent, edge: 320)
        guard let cg = Engine.ctx.createCGImage(scaled(image, size: size),
            from: CGRect(origin: .zero, size: size), format: .RGBA8, colorSpace: Engine.srgb) else {
            throw Failure.reference
        }
        return cg
    }

    static func sameFile(_ a: URL, _ b: URL) -> Bool {
        if a.standardizedFileURL == b.standardizedFileURL { return true }
        guard let x = PhotoSourceStamp.capture(a)?.identity, let y = PhotoSourceStamp.capture(b)?.identity else { return false }
        return x.device == y.device && x.inode == y.inode
    }

    static func validateReference(_ url: URL) throws {
        let ext = url.pathExtension.lowercased()
        guard !Engine.rawSet.contains(ext) else { throw Failure.reversed }
        guard Engine.browseSet.contains(ext), PhotoSourceStamp.capture(url) != nil else { throw Failure.reference }
    }

    static func estimate(_ input: Input) throws -> Estimate {
        try Task.checkCancellation()
        guard input.unchanged else { throw Failure.changed }
        try validateReference(input.reference)
        guard !sameFile(input.original, input.reference) else { throw Failure.identical }
        if let a = captureTime(input.original), let b = captureTime(input.reference),
           a.model == b.model && a.time != b.time { throw Failure.captureConflict }
        guard let source = PersonalStyleEngine.sourceForStyle(input.original, base: input.base, longEdge: 1024,
                                                              shouldCancel: { Task.isCancelled }) else { throw Failure.original }
        try Task.checkCancellation()
        // The reference is a finished export. Never apply adjacent XMP or
        // Phos adjustments a second time or use a camera's RAW preview here.
        guard let reference = Engine.decode(input.reference) else { throw Failure.reference }
        let base = input.base
        let geometry = Engine.geometry(source, base)
        let e = geometry.extent, r = reference.extent
        guard e.width >= 16, e.height >= 16, r.width >= 16, r.height >= 16, !e.isInfinite, !r.isInfinite,
              abs((e.width / e.height) / (r.width / r.height) - 1) < 0.035 else { throw Failure.mismatch }
        let frame = try reduced(geometry, edge: 240)
        let size = grid(frame.extent, edge: 80)
        let goal = pixels(reference, size: size)

        func rendered(_ p: EditParams) -> CIImage {
            Engine.render(frame, ColorMatchEngine.colorProbeParams(p), useStageCache: false,
                          deferHeavyNeuralOps: true, shouldCancel: { Task.isCancelled })
        }
        try Task.checkCancellation()
        let original = rendered(base)
        let baseline = pixels(original, size: size)
        guard correlated(baseline, goal), similarStructure(baseline, goal, width: Int(size.width)) else {
            throw Failure.mismatch
        }
        let initial = loss(baseline, goal, size: size)
        guard initial.train > 0.7, initial.validation > 0.7 else { throw Failure.noGain }
        let proposal = ColorMatchEngine.solve(source: source, reference: reference, base: base,
                                               shouldCancel: { Task.isCancelled }).params
        func score(_ params: EditParams) throws -> Score {
            try Task.checkCancellation()
            return autoreleasepool { loss(pixels(rendered(params), size: size), goal, size: size) }
        }
        let proposed = try score(proposal)
        // The general matcher compares distributions. For a manually verified
        // pair, also test a small set of global sliders against aligned pixels.
        // Keep the user's crop, masks, retouch and unrelated controls intact.
        let knobs: [(WritableKeyPath<EditParams, Double>, Double, Double, Double)] = [
            (\.exposure, 0.40, 1.5, 5), (\.temperature, 12, 36, 100), (\.tint, 10, 30, 100),
            (\.contrast, 14, 45, 100), (\.shadows, 18, 55, 100), (\.highlights, 18, 55, 100),
            (\.vibrance, 14, 42, 100), (\.saturation, 12, 36, 100)
        ]
        var fitted = base
        var best = initial
        for scale in [1.0, 0.5, 0.25] {
            for (key, step, bound, limit) in knobs {
                let prior = fitted
                for direction in [-1.0, 1.0] {
                    var trial = prior
                    let start = base[keyPath: key]
                    let next = prior[keyPath: key] + direction * scale * step
                    trial[keyPath: key] = min(limit, max(-limit, min(start + bound, max(start - bound, next))))
                    let value = try score(trial)
                    if value.train < best.train - 0.025 { fitted = trial; best = value }
                }
            }
        }
        try Task.checkCancellation()
        guard input.unchanged else { throw Failure.changed }
        let candidates = [(proposal, proposed), (fitted, best)]
        guard let chosen = candidates.filter({
            $0.1.train < initial.train * 0.98 && $0.1.validation < initial.validation * 0.98 && $0.0 != base
        }).min(by: { $0.1.validation < $1.1.validation }) else { throw Failure.noGain }
        var cache = PhotoDigestCache()
        let srcHash = try cache.digest(for: input.original, stamp: input.originalStamp, shouldCancel: nil)
        let refHash = try cache.digest(for: input.reference, stamp: input.referenceStamp, shouldCancel: nil)
        guard srcHash != refHash else { throw Failure.identical }
        let thumbs = try (thumbnail(original), thumbnail(reference))
        guard input.unchanged else { throw Failure.changed }
        return Estimate(input: input, params: chosen.0, before: initial.validation, after: chosen.1.validation,
                        originalThumb: thumbs.0, referenceThumb: thumbs.1, sourceDigest: srcHash, referenceDigest: refHash)
    }

    private static func grid(_ extent: CGRect, edge: CGFloat) -> CGSize {
        let scale = min(1, edge / max(extent.width, extent.height))
        return CGSize(width: max(8, (extent.width * scale).rounded()), height: max(8, (extent.height * scale).rounded()))
    }

    private static func scaled(_ img: CIImage, size: CGSize) -> CIImage {
        let e = img.extent
        let zero = img.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
        return zero.transformed(by: CGAffineTransform(scaleX: size.width / max(e.width, 1),
                                                      y: size.height / max(e.height, 1)))
            .cropped(to: CGRect(origin: .zero, size: size))
    }

    private static func reduced(_ image: CIImage, edge: CGFloat) throws -> CIImage {
        let size = grid(image.extent, edge: edge)
        guard let cg = Engine.ctx.createCGImage(scaled(image, size: size), from: CGRect(origin: .zero, size: size),
                                                 format: .RGBAh, colorSpace: Engine.workingColorSpace) else {
            throw Failure.original
        }
        return CIImage(cgImage: cg)
    }

    private static func pixels(_ image: CIImage, size: CGSize) -> [UInt8] {
        let row = Int(size.width) * 4
        var buf = [UInt8](repeating: 0, count: row * Int(size.height))
        Engine.ctx.render(scaled(image, size: size), toBitmap: &buf, rowBytes: row,
                          bounds: CGRect(origin: .zero, size: size), format: .RGBA8, colorSpace: Engine.srgb)
        return buf
    }

    // Compare coarse horizontal and vertical differences in addition to
    // brightness. A color grade may change contrast but shouldn't move faces.
    private static func similarStructure(_ a: [UInt8], _ b: [UInt8], width: Int) -> Bool {
        let height = a.count / 4 / width
        let w = width / 2, h = height / 2
        func plane(_ rgba: [UInt8]) -> [Double] {
            var out = [Double](repeating: 0, count: w * h)
            for y in 0..<(h * 2) {
                for x in 0..<(w * 2) {
                    let i = (y * width + x) * 4
                    out[(y / 2) * w + x / 2] += Double(rgba[i]) * 0.213
                        + Double(rgba[i+1]) * 0.715 + Double(rgba[i+2]) * 0.072
                }
            }
            return out
        }
        let p = plane(a), q = plane(b)
        var pp = 0.0, qq = 0.0, pq = 0.0
        func edge(_ i: Int, _ j: Int) {
            let x = p[i] - p[j], y = q[i] - q[j]
            pp += x * x
            qq += y * y
            pq += x * y
        }
        for i in p.indices {
            if i % w != 0 { edge(i, i - 1) }
            if i >= w { edge(i, i - w) }
        }
        return pp > 0 && qq > 0 && pq >= 0.60 * sqrt(pp * qq)
    }

    private static func correlated(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        var x = 0.0, y = 0.0, xx = 0.0, yy = 0.0, xy = 0.0
        func luminance(_ p: [UInt8], _ offset: Int) -> Double {
            0.213 * Double(p[offset]) + 0.715 * Double(p[offset + 1]) + 0.072 * Double(p[offset + 2])
        }
        for i in stride(from: 0, to: a.count, by: 4) {
            let u = luminance(a, i), v = luminance(b, i)
            x += u; y += v; xx += u * u; yy += v * v; xy += u * v
        }
        let n = Double(a.count / 4)
        let denominator = sqrt(max(0, xx - x * x / n) * max(0, yy - y * y / n))
        return denominator > n && (xy - x * y / n) / denominator >= 0.72
    }

    // Every fourth block is excluded from the coordinate search.
    private struct Score { let train: Double; let validation: Double }
    private static func loss(_ data: [UInt8], _ goal: [UInt8], size: CGSize) -> Score {
        let w = Int(size.width), h = Int(size.height)
        var train = 0, validation = 0, used = 0, held = 0
        for y in 2..<(h - 2) {
            for x in 2..<(w - 2) {
                let offset = (y * w + x) * 4
                var error = 0
                for i in offset..<(offset + 3) {
                    error += min(60, abs(Int(data[i]) - Int(goal[i])))
                }
                if (x / 5 + y / 5 * 3) % 4 == 0 { validation += error; held += 3 }
                else { train += error; used += 3 }
            }
        }
        return Score(train: Double(train) / Double(max(1, used)),
                     validation: Double(validation) / Double(max(1, held)))
    }
}
#endif
