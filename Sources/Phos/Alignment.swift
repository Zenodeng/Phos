import Foundation
import CoreImage
import CoreGraphics
import ImageIO
import Vision
import CoreVideo
import simd

// MARK: - 对齐方式（UI 与 Engine 共用）
enum AlignMethod: String, Codable, CaseIterable {
    case translation, homography
    var label: String {
        switch self {
        case .translation: return "平移（快）"
        case .homography:  return "透视（稳）"
        }
    }
}

struct AlignOutcome {
    var frames: [CIImage]
    var dropped: Int = 0
    var scores: [Double] = []
}

struct AlignDetailedOutcome {
    var frames: [CIImage]
    var keptIndices: [Int]
    var rejected: [(index: Int, reason: String)] = []
    var scores: [Double] = []
    var cancelled: Bool = false
}

extension Engine {

    // MARK: - 画幅归一化：按短边放大 + 居中裁切 + 原点归零
    static func normalizedCanvas(_ images: [CIImage]) -> [CIImage] {
        let base = images[0].extent
        return images.map { img in
            let e = img.extent
            if abs(e.width - base.width) < 1 && abs(e.height - base.height) < 1
                && abs(e.minX - base.minX) < 1 && abs(e.minY - base.minY) < 1 {
                return img
            }
            let s = max(base.width / e.width, base.height / e.height)
            let t = img.transformed(by: CGAffineTransform(scaleX: s, y: s))
            let te = t.extent
            let crop = CGRect(x: te.midX - base.width / 2, y: te.midY - base.height / 2,
                              width: base.width, height: base.height)
            return t.cropped(to: crop)
                .transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
        }
    }

    // MARK: - 代理图
    fileprivate static func proxyCG(_ imgIn: CIImage, longEdge: CGFloat = 1024)
        -> (cg: CGImage, scale: CGFloat)? {
        // 固定到原点画布并保留真实 alpha：平移帧的 extent 带非零原点且有透明边。
        // 不能直接 cropped（会把空区域填成 alpha=1），先合成到透明画布上
        let e0 = imgIn.extent
        let fixed = CGRect(x: 0, y: 0, width: e0.width, height: e0.height)
        let canvas = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0))
            .cropped(to: fixed)
        var img = imgIn.composited(over: canvas)
        img = img.cropped(to: fixed)
        let s = min(1, longEdge / max(fixed.width, fixed.height))
        let small = s < 1 ? img.transformed(by: CGAffineTransform(scaleX: s, y: s)) : img
        guard let cg = ctx.createCGImage(small, from: small.extent,
                                         format: .RGBA8, colorSpace: srgb) else { return nil }
        return (cg, s)
    }

    // A transformed CIImage may cover only part of the reference frame. Cropping
    // alone returns that intersection. Keep its position and transparent margins
    // so the later canvas normalization cannot rescale an already registered frame.
    private static func onRegistrationCanvas(_ image: CIImage, _ canvas: CGRect) -> CIImage {
        if image.extent == canvas { return image }
        let clear = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0)).cropped(to: canvas)
        return image.composited(over: clear).cropped(to: canvas)
    }

    // MARK: - 多帧对齐
    /// 在 ~1024px 代理上跑 Vision 图像注册 → NCC 质量门 → 全分辨率应用变换。
    /// 参考帧 = 第 0 帧。NCC 低于阈值（默认 0.7）的帧直接剔除，宁可少帧不要鬼影。
    static func alignFrames(_ images: [CIImage], method: AlignMethod,
                            threshold: Double = 0.7) -> AlignOutcome {
        let detailed = alignFramesDetailed(images, method: method, threshold: threshold)
        return AlignOutcome(frames: detailed.frames, dropped: detailed.rejected.count, scores: detailed.scores)
    }

    static func alignFramesDetailed(_ images: [CIImage], method: AlignMethod,
                                    threshold: Double = 0.7,
                                    shouldCancel: (@Sendable () -> Bool)? = nil,
                                    onProgress: (@Sendable (Int, Int) -> Void)? = nil) -> AlignDetailedOutcome {
        guard images.count >= 2 else {
            return AlignDetailedOutcome(frames: images, keptIndices: Array(images.indices))
        }
        if shouldCancel?() == true {
            return AlignDetailedOutcome(frames: [], keptIndices: [], cancelled: true)
        }
        let frames = normalizedCanvas(images)
        let ref = frames[0]
        let W = ref.extent.width, H = ref.extent.height
        guard let rp = proxyCG(ref) else {
            return AlignDetailedOutcome(frames: frames, keptIndices: Array(frames.indices))
        }

        let proxyExtent = CGRect(x: 0, y: 0, width: CGFloat(rp.cg.width),
                                 height: CGFloat(rp.cg.height))
        let fullRect = CGRect(x: 0, y: 0, width: W, height: H)
        var kept: [CIImage] = [onRegistrationCanvas(ref, fullRect)]
        var keptIndices: [Int] = [0]
        var rejected: [(index: Int, reason: String)] = []
        var scores: [Double] = []

        for fi in 1..<frames.count {
            if shouldCancel?() == true {
                return AlignDetailedOutcome(frames: [], keptIndices: [], rejected: rejected, scores: scores, cancelled: true)
            }
            onProgress?(fi, frames.count - 1)
            guard let fp = proxyCG(frames[fi]) else {
                rejected.append((fi, "生成对齐代理图失败"))
                continue
            }
            var alignedProxy: CIImage?
            var fullAligned: CIImage?

            switch method {
            case .translation:
                let req = VNTranslationalImageRegistrationRequest(targetedCGImage: fp.cg)
                let handler = VNImageRequestHandler(cgImage: rp.cg, options: [:])
                do { try handler.perform([req]) } catch {
                    rejected.append((fi, "平移配准失败"))
                    continue
                }
                guard let obs = req.results?.first else {
                    rejected.append((fi, "未能计算平移偏移"))
                    continue
                }
                let t = obs.alignmentTransform
                alignedProxy = CIImage(cgImage: fp.cg).transformed(by: t)
                // 代理变换 → 全分辨率：T_full = S⁻¹·T·S（S 把全图缩到代理）
                let ps = fp.scale
                let fullT = CGAffineTransform(translationX: t.tx / ps, y: t.ty / ps)
                fullAligned = frames[fi].transformed(by: fullT)
                    .cropped(to: CGRect(x: 0, y: 0, width: W, height: H))

            case .homography:
                let req = VNHomographicImageRegistrationRequest(targetedCGImage: fp.cg)
                let handler = VNImageRequestHandler(cgImage: rp.cg, options: [:])
                do { try handler.perform([req]) } catch {
                    rejected.append((fi, "透视配准失败"))
                    continue
                }
                guard let obs = req.results?.first else {
                    rejected.append((fi, "未能计算透视单应矩阵"))
                    continue
                }
                let Hm = obs.warpTransform
                let ps = Float(fp.scale)
                let S3 = simd_float3x3(diagonal: SIMD3<Float>(ps, ps, 1))
                let Hfull = S3.inverse * Hm * S3

                func quad(of m: simd_float3x3, w: CGFloat, h: CGFloat)
                    -> (tl: CGPoint, tr: CGPoint, bl: CGPoint, br: CGPoint) {
                    func pr(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                        let q = m * SIMD3<Float>(Float(x), Float(y), 1)
                        return CGPoint(x: CGFloat(q.x / q.z), y: CGFloat(q.y / q.z))
                    }
                    return (pr(0, h), pr(w, h), pr(0, 0), pr(w, 0))
                }
                func perspectiveFilter(_ src: CIImage, _ q: (tl: CGPoint, tr: CGPoint,
                                                              bl: CGPoint, br: CGPoint))
                    -> CIImage? {
                    guard let f = CIFilter(name: "CIPerspectiveTransform") else { return nil }
                    f.setValue(src, forKey: kCIInputImageKey)
                    f.setValue(CIVector(cgPoint: q.tl), forKey: "inputTopLeft")
                    f.setValue(CIVector(cgPoint: q.tr), forKey: "inputTopRight")
                    f.setValue(CIVector(cgPoint: q.bl), forKey: "inputBottomLeft")
                    f.setValue(CIVector(cgPoint: q.br), forKey: "inputBottomRight")
                    return f.outputImage
                }
                let pq = quad(of: Hm, w: CGFloat(fp.cg.width), h: CGFloat(fp.cg.height))
                alignedProxy = perspectiveFilter(CIImage(cgImage: fp.cg), pq)
                let fq = quad(of: Hfull, w: W, h: H)
                fullAligned = perspectiveFilter(frames[fi], fq)?
                    .cropped(to: CGRect(x: 0, y: 0, width: W, height: H))
            }

            guard let ap = alignedProxy, let fa = fullAligned else {
                rejected.append((fi, "图像变换失败"))
                continue
            }
            let overlap = ap.extent.intersection(proxyExtent)
            guard overlap.width > 24, overlap.height > 24 else {
                rejected.append((fi, "有效重叠区过小"))
                continue
            }
            let score = nccScore(refCG: rp.cg, aligned: ap, overlap: overlap)
            scores.append(score)
            if score < threshold {
                rejected.append((fi, String(format: "一致性过低（NCC %.2f < %.2f）", score, threshold)))
                continue
            }
            kept.append(onRegistrationCanvas(fa, fullRect))
            keptIndices.append(fi)
        }
        return AlignDetailedOutcome(frames: kept, keptIndices: keptIndices, rejected: rejected, scores: scores, cancelled: false)
    }

    /// 归一化互相关（灰度，重叠区抽样 2px）。方向就算算反了，这里也会给出低分把帧剔掉。
    static func nccScore(refCG: CGImage, aligned: CIImage, overlap r: CGRect)
        -> Double {
        let step: CGFloat = 2
        let w = Int(r.width / step), h = Int(r.height / step)
        guard w > 8, h > 8 else { return 0 }
        let t = CGAffineTransform(scaleX: 1 / step, y: 1 / step)
        let rr = CGRect(x: r.minX / step, y: r.minY / step,
                        width: CGFloat(w), height: CGFloat(h))
        let a = CIImage(cgImage: refCG).cropped(to: r).transformed(by: t)
        let b = aligned.cropped(to: r).transformed(by: t)

        var ab = [UInt8](repeating: 0, count: w * h * 4)
        var bb = [UInt8](repeating: 0, count: w * h * 4)
        ctx.render(a, toBitmap: &ab, rowBytes: w * 4, bounds: rr,
                   format: .RGBA8, colorSpace: srgb)
        ctx.render(b, toBitmap: &bb, rowBytes: w * 4, bounds: rr,
                   format: .RGBA8, colorSpace: srgb)

        var xs: [Double] = [], ys: [Double] = []
        xs.reserveCapacity(w * h / 2); ys.reserveCapacity(w * h / 2)
        for i in 0..<(w * h) {
            if ab[i * 4 + 3] > 240, bb[i * 4 + 3] > 240 {
                xs.append(Double(ab[i * 4]) * 0.299 + Double(ab[i * 4 + 1]) * 0.587
                          + Double(ab[i * 4 + 2]) * 0.114)
                ys.append(Double(bb[i * 4]) * 0.299 + Double(bb[i * 4 + 1]) * 0.587
                          + Double(bb[i * 4 + 2]) * 0.114)
            }
        }
        guard xs.count > 100 else { return 0 }
        let mx = xs.reduce(0, +) / Double(xs.count)
        let my = ys.reduce(0, +) / Double(ys.count)
        var sxy = 0.0, sxx = 0.0, syy = 0.0
        for i in xs.indices {
            let dx = xs[i] - mx, dy = ys[i] - my
            sxy += dx * dy; sxx += dx * dx; syy += dy * dy
        }
        let denom = (sxx * syy).squareRoot()
        return denom > 1e-6 ? sxy / denom : 0
    }

    // MARK: - 平均/融合分块（自旧 fuse 内联逻辑迁出）
    static func blendTile(frames: [CIImage], rect: CGRect,
                          w: Int, h: Int, mode: MergeMode,
                          shouldCancel: (@Sendable () -> Bool)? = nil) -> CGImage? {
        let px = w * h
        var num = [Float](repeating: 0, count: px * 4)
        var den = [Float](repeating: 0, count: px)

        for f in frames {
            if shouldCancel?() == true { return nil }
            var buf = [Float](repeating: 0, count: px * 4)
            ctx.render(f, toBitmap: &buf, rowBytes: w * 4 * MemoryLayout<Float>.size,
                       bounds: rect, format: .RGBAf, colorSpace: srgb)
            // 透视对齐后的帧边缘可能透明：记录覆盖，别把黑边平均进来
            var covered = [Float](repeating: 1, count: px)
            for i in 0..<px where buf[i * 4 + 3] <= 0.5 { covered[i] = 0 }
            var wt = covered
            if mode == .fusion {
                for i in 0..<px where covered[i] > 0 {
                    let r = buf[i * 4], g = buf[i * 4 + 1], b = buf[i * 4 + 2]
                    let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
                    let d = (lum - Float(WellExposed.center)) / Float(WellExposed.sigma)
                    wt[i] = covered[i] * max(expf(-0.5 * d * d), 0.002)
                }
                boxBlur(&wt, w: w, h: h, radius: 12)
            }
            for i in 0..<px {
                let k = wt[i]
                num[i * 4]     += buf[i * 4]     * k
                num[i * 4 + 1] += buf[i * 4 + 1] * k
                num[i * 4 + 2] += buf[i * 4 + 2] * k
                num[i * 4 + 3] += buf[i * 4 + 3] * k
                den[i]         += k
            }
        }
        for i in 0..<px {
            let d = max(den[i], 1e-5)
            num[i * 4] /= d; num[i * 4 + 1] /= d; num[i * 4 + 2] /= d
            num[i * 4 + 3] = 1
        }

        let size = CGSize(width: w, height: h)
        let ci = CIImage(bitmapData: Data(bytes: num, count: num.count * 4),
                         bytesPerRow: w * 16, size: size, format: .RGBAf, colorSpace: srgb)
        return ctx.createCGImage(ci, from: CGRect(origin: .zero, size: size),
                                 format: .RGBA16, colorSpace: srgb)
    }

    // MARK: - 手持降噪分块：对齐后 mean + kσ 离群剔除
    static func denoiseTile(frames: [CIImage], rect: CGRect,
                            w: Int, h: Int,
                            shouldCancel: (@Sendable () -> Bool)? = nil) -> CGImage? {
        let px = w * h
        let n = frames.count

        // 1) 所有帧同位置像素全部渲染
        var bufs: [[Float]] = []
        bufs.reserveCapacity(n)
        for f in frames {
            if shouldCancel?() == true { return nil }
            var buf = [Float](repeating: 0, count: px * 4)
            ctx.render(f, toBitmap: &buf, rowBytes: w * 4 * MemoryLayout<Float>.size,
                       bounds: rect, format: .RGBAf, colorSpace: srgb)
            bufs.append(buf)
        }

        // 2) σ 估计：参考帧 vs 其余帧的 |Δluma| 直方图 → 中位数（MAD）→ σ
        let bins = 512
        var hist = [Int](repeating: 0, count: bins)
        var counted = 0
        for fi in 1..<n {
            let b = bufs[fi], r = bufs[0]
            for i in 0..<px where b[i * 4 + 3] > 0.5 && r[i * 4 + 3] > 0.5 {
                let lumB = 0.2126 * b[i * 4] + 0.7152 * b[i * 4 + 1]
                           + 0.0722 * b[i * 4 + 2]
                let lumR = 0.2126 * r[i * 4] + 0.7152 * r[i * 4 + 1]
                           + 0.0722 * r[i * 4 + 2]
                let d = abs(lumB - lumR)
                hist[min(Int(d * Float(bins)), bins - 1)] += 1
                counted += 1
            }
        }
        var sigma: Float = 0.02
        if counted > 100 {
            let half = counted / 2
            var acc = 0, medianBin = 0
            for bi in 0..<bins {
                acc += hist[bi]
                if acc >= half { medianBin = bi; break }
            }
            sigma = min(max(Float(medianBin) / Float(bins) * 1.4826, 0.008), 0.2)
        }
        let k: Float = 2.5

        // 3) 逐像素：偏离参考 > kσ 的通道直接取参考值，其余平均
        var out = [Float](repeating: 0, count: px * 4)
        for i in 0..<px {
            let r = bufs[0]
            let rl = r[i * 4], rg = r[i * 4 + 1], rb = r[i * 4 + 2]
            let lumR = 0.2126 * rl + 0.7152 * rg + 0.0722 * rb
            let refClipped = lumR >= 0.99 || lumR <= 0.01
            var ar: Float = 0, ag: Float = 0, ab: Float = 0, count: Float = 0
            for fi in 0..<n {
                let b = bufs[fi]
                if b[i * 4 + 3] <= 0.5 { continue }
                if refClipped {
                    ar += b[i * 4]; ag += b[i * 4 + 1]; ab += b[i * 4 + 2]
                } else {
                    ar += abs(b[i * 4] - rl) > k * sigma ? rl : b[i * 4]
                    ag += abs(b[i * 4 + 1] - rg) > k * sigma ? rg : b[i * 4 + 1]
                    ab += abs(b[i * 4 + 2] - rb) > k * sigma ? rb : b[i * 4 + 2]
                }
                count += 1
            }
            if count < 1 {
                out[i * 4] = rl; out[i * 4 + 1] = rg; out[i * 4 + 2] = rb
            } else {
                out[i * 4] = ar / count; out[i * 4 + 1] = ag / count
                out[i * 4 + 2] = ab / count
            }
            out[i * 4 + 3] = 1
        }

        let size = CGSize(width: w, height: h)
        let ci = CIImage(bitmapData: Data(bytes: out, count: out.count * 4),
                         bytesPerRow: w * 16, size: size, format: .RGBAf, colorSpace: srgb)
        return ctx.createCGImage(ci, from: CGRect(origin: .zero, size: size),
                                 format: .RGBA16, colorSpace: srgb)
    }

    // MARK: - 星轨/光绘堆栈：流式逐像素取最大值（16-bit，忽略对齐透明黑边）
    static func maxTile(frames: [CIImage], rect: CGRect,
                        w: Int, h: Int,
                        shouldCancel: (@Sendable () -> Bool)? = nil) -> CGImage? {
        let px = w * h
        var best = [Float](repeating: 0, count: px * 4)
        var covered = [Bool](repeating: false, count: px)
        var buf = [Float](repeating: 0, count: px * 4)

        for f in frames {
            if shouldCancel?() == true { return nil }
            ctx.render(f, toBitmap: &buf, rowBytes: w * 4 * MemoryLayout<Float>.size,
                       bounds: rect, format: .RGBAf, colorSpace: srgb)
            for i in 0..<px {
                let o = i * 4
                let a = buf[o + 3]
                if a <= 0.5 { continue }
                let invA: Float = a < 0.999 ? (1.0 / a) : 1.0
                let r = buf[o] * invA
                let g = buf[o + 1] * invA
                let b = buf[o + 2] * invA
                if !covered[i] {
                    best[o] = r
                    best[o + 1] = g
                    best[o + 2] = b
                    covered[i] = true
                } else {
                    if r > best[o] { best[o] = r }
                    if g > best[o + 1] { best[o + 1] = g }
                    if b > best[o + 2] { best[o + 2] = b }
                }
            }
        }
        if shouldCancel?() == true { return nil }
        for i in 0..<px {
            best[i * 4 + 3] = covered[i] ? 1.0 : 0.0
        }

        let size = CGSize(width: w, height: h)
        let ci = CIImage(bitmapData: Data(bytes: best, count: best.count * 4),
                         bytesPerRow: w * 16, size: size, format: .RGBAf, colorSpace: srgb)
        return ctx.createCGImage(ci, from: CGRect(origin: .zero, size: size),
                                 format: .RGBA16, colorSpace: srgb)
    }

    // MARK: - 中位堆栈：保留完整 16-bit 精度，并行按行取中位数（忽略对齐透明黑边）
    static func medianTile(frames: [CIImage], rect: CGRect,
                           w: Int, h: Int,
                           shouldCancel: (@Sendable () -> Bool)? = nil) -> CGImage? {
        let px = w * h
        let n = frames.count
        var rgb16 = [UInt16](repeating: 0, count: n * px * 3)
        var valid = [UInt8](repeating: 0, count: n * px)
        var tmp = [Float](repeating: 0, count: px * 4)

        for (fi, f) in frames.enumerated() {
            if shouldCancel?() == true { return nil }
            ctx.render(f, toBitmap: &tmp, rowBytes: w * 4 * MemoryLayout<Float>.size,
                       bounds: rect, format: .RGBAf, colorSpace: srgb)
            let vBase = fi * px
            let cBase = vBase * 3
            for i in 0..<px {
                let o = i * 4
                let a = tmp[o + 3]
                if a <= 0.5 {
                    valid[vBase + i] = 0
                    continue
                }
                let invA: Float = a < 0.999 ? (1.0 / a) : 1.0
                let r = min(max(tmp[o] * invA, 0.0), 1.0)
                let g = min(max(tmp[o + 1] * invA, 0.0), 1.0)
                let b = min(max(tmp[o + 2] * invA, 0.0), 1.0)
                let cOff = cBase + i * 3
                rgb16[cOff] = UInt16((r * 65535.0).rounded())
                rgb16[cOff + 1] = UInt16((g * 65535.0).rounded())
                rgb16[cOff + 2] = UInt16((b * 65535.0).rounded())
                valid[vBase + i] = 1
            }
        }
        if shouldCancel?() == true { return nil }

        var out = [Float](repeating: 0, count: px * 4)
        let inv65535: Float = 1.0 / 65535.0
        rgb16.withUnsafeBufferPointer { rgbPtr in
            valid.withUnsafeBufferPointer { validPtr in
                out.withUnsafeMutableBufferPointer { outPtr in
                    DispatchQueue.concurrentPerform(iterations: h) { y in
                        var rs = [UInt16](repeating: 0, count: n)
                        var gs = [UInt16](repeating: 0, count: n)
                        var bs = [UInt16](repeating: 0, count: n)

                        @inline(__always)
                        func insertionSortMedian(_ arr: inout [UInt16], count: Int) -> Float {
                            var i = 1
                            while i < count {
                                let key = arr[i]
                                var j = i - 1
                                while j >= 0 && arr[j] > key {
                                    arr[j + 1] = arr[j]
                                    j -= 1
                                }
                                arr[j + 1] = key
                                i += 1
                            }
                            if count % 2 == 1 {
                                return Float(arr[count / 2]) * inv65535
                            } else {
                                return (Float(arr[count / 2 - 1]) + Float(arr[count / 2])) * (0.5 * inv65535)
                            }
                        }

                        let rowStart = y * w
                        for x in 0..<w {
                            let idx = rowStart + x
                            var cnt = 0
                            for fi in 0..<n {
                                let vIdx = fi * px + idx
                                if validPtr[vIdx] != 0 {
                                    let cOff = vIdx * 3
                                    rs[cnt] = rgbPtr[cOff]
                                    gs[cnt] = rgbPtr[cOff + 1]
                                    bs[cnt] = rgbPtr[cOff + 2]
                                    cnt += 1
                                }
                            }
                            let o = idx * 4
                            switch cnt {
                            case 0:
                                outPtr[o] = 0
                                outPtr[o + 1] = 0
                                outPtr[o + 2] = 0
                                outPtr[o + 3] = 1
                            case 1:
                                outPtr[o] = Float(rs[0]) * inv65535
                                outPtr[o + 1] = Float(gs[0]) * inv65535
                                outPtr[o + 2] = Float(bs[0]) * inv65535
                                outPtr[o + 3] = 1
                            case 2:
                                let halfInv: Float = 0.5 * inv65535
                                outPtr[o] = (Float(rs[0]) + Float(rs[1])) * halfInv
                                outPtr[o + 1] = (Float(gs[0]) + Float(gs[1])) * halfInv
                                outPtr[o + 2] = (Float(bs[0]) + Float(bs[1])) * halfInv
                                outPtr[o + 3] = 1
                            default:
                                outPtr[o] = insertionSortMedian(&rs, count: cnt)
                                outPtr[o + 1] = insertionSortMedian(&gs, count: cnt)
                                outPtr[o + 2] = insertionSortMedian(&bs, count: cnt)
                                outPtr[o + 3] = 1
                            }
                        }
                    }
                }
            }
        }
        if shouldCancel?() == true { return nil }

        let size = CGSize(width: w, height: h)
        let ci = CIImage(bitmapData: Data(bytes: out, count: out.count * 4),
                         bytesPerRow: w * 16, size: size, format: .RGBAf, colorSpace: srgb)
        return ctx.createCGImage(ci, from: CGRect(origin: .zero, size: size),
                                 format: .RGBA16, colorSpace: srgb)
    }

    // MARK: - 焦点堆叠：链式配准（以中间帧为锚向前后传播单应/平移变换）
    private static func affineToMatrix(_ t: CGAffineTransform) -> simd_float3x3 {
        simd_float3x3(columns: (
            SIMD3<Float>(Float(t.a), Float(t.b), 0),
            SIMD3<Float>(Float(t.c), Float(t.d), 0),
            SIMD3<Float>(Float(t.tx), Float(t.ty), 1)
        ))
    }

    private static func projectQuad(_ m: simd_float3x3, w: CGFloat, h: CGFloat)
        -> (tl: CGPoint, tr: CGPoint, bl: CGPoint, br: CGPoint)? {
        func project(_ x: CGFloat, _ y: CGFloat) -> CGPoint? {
            let q = m * SIMD3<Float>(Float(x), Float(y), 1)
            guard q.z.isFinite, abs(q.z) > 1e-5 else { return nil }
            let px = CGFloat(q.x / q.z)
            let py = CGFloat(q.y / q.z)
            guard px.isFinite, py.isFinite, abs(px) < 1e6, abs(py) < 1e6 else { return nil }
            return CGPoint(x: px, y: py)
        }
        guard let tl = project(0, h), let tr = project(w, h),
              let bl = project(0, 0), let br = project(w, 0) else { return nil }
        return (tl, tr, bl, br)
    }

    private static func applyPerspective(_ src: CIImage,
                                         _ q: (tl: CGPoint, tr: CGPoint, bl: CGPoint, br: CGPoint)) -> CIImage? {
        guard let f = CIFilter(name: "CIPerspectiveTransform") else { return nil }
        f.setValue(src, forKey: kCIInputImageKey)
        f.setValue(CIVector(cgPoint: q.tl), forKey: "inputTopLeft")
        f.setValue(CIVector(cgPoint: q.tr), forKey: "inputTopRight")
        f.setValue(CIVector(cgPoint: q.bl), forKey: "inputBottomLeft")
        f.setValue(CIVector(cgPoint: q.br), forKey: "inputBottomRight")
        return f.outputImage
    }

    private static func normalizeHomography(_ m: simd_float3x3) -> simd_float3x3 {
        let s = m[2][2]
        guard s.isFinite, abs(s) > 1e-6 else { return m }
        return m * (1.0 / s)
    }

    private static func registerChainedPair(target: CGImage,
                                            reference: CGImage,
                                            method: AlignMethod) -> (H: simd_float3x3, score: Double)? {
        let refExtent = CGRect(x: 0, y: 0, width: CGFloat(reference.width), height: CGFloat(reference.height))
        let targetW = CGFloat(target.width), targetH = CGFloat(target.height)

        func tryTranslation() -> (H: simd_float3x3, score: Double)? {
            let req = VNTranslationalImageRegistrationRequest(targetedCGImage: target)
            let handler = VNImageRequestHandler(cgImage: reference, options: [:])
            guard (try? handler.perform([req])) != nil, let obs = req.results?.first else { return nil }
            let t = obs.alignmentTransform
            let ap = CIImage(cgImage: target).transformed(by: t)
            let overlap = ap.extent.intersection(refExtent)
            guard overlap.width > 24, overlap.height > 24 else { return nil }
            let score = nccScore(refCG: reference, aligned: ap, overlap: overlap)
            return (affineToMatrix(t), score)
        }

        if method == .translation {
            return tryTranslation()
        }

        let req = VNHomographicImageRegistrationRequest(targetedCGImage: target)
        let handler = VNImageRequestHandler(cgImage: reference, options: [:])
        if (try? handler.perform([req])) != nil, let obs = req.results?.first {
            let Hm = normalizeHomography(obs.warpTransform)
            if let pq = projectQuad(Hm, w: targetW, h: targetH),
               let ap = applyPerspective(CIImage(cgImage: target), pq) {
                let overlap = ap.extent.intersection(refExtent)
                if overlap.width > 24, overlap.height > 24 {
                    let score = nccScore(refCG: reference, aligned: ap, overlap: overlap)
                    return (Hm, score)
                }
            }
        }
        return tryTranslation()
    }

    static func alignFramesChained(_ images: [CIImage],
                                   method: AlignMethod = .homography,
                                   threshold: Double = 0.50,
                                   shouldCancel: (@Sendable () -> Bool)? = nil,
                                   onProgress: (@Sendable (Int, Int) -> Void)? = nil) -> AlignDetailedOutcome {
        guard images.count >= 2 else {
            return AlignDetailedOutcome(frames: images, keptIndices: Array(images.indices))
        }
        if shouldCancel?() == true {
            return AlignDetailedOutcome(frames: [], keptIndices: [], cancelled: true)
        }
        let frames = normalizedCanvas(images)
        let W = frames[0].extent.width, H = frames[0].extent.height
        let fullRect = CGRect(x: 0, y: 0, width: W, height: H)

        var proxies: [(cg: CGImage, scale: CGFloat)?] = Array(repeating: nil, count: frames.count)
        var rejected: [(index: Int, reason: String)] = []
        var validIndices: [Int] = []
        for i in frames.indices {
            if shouldCancel?() == true {
                return AlignDetailedOutcome(frames: [], keptIndices: [], rejected: rejected, cancelled: true)
            }
            if let p = proxyCG(frames[i]) {
                proxies[i] = p
                validIndices.append(i)
            } else {
                rejected.append((i, "生成对齐代理图失败"))
            }
        }
        guard validIndices.count >= 2 else {
            let kept = validIndices.map { frames[$0] }
            return AlignDetailedOutcome(frames: kept, keptIndices: validIndices, rejected: rejected, scores: [], cancelled: false)
        }

        let anchorPos = validIndices.count / 2
        let anchorIdx = validIndices[anchorPos]
        var cumTransforms: [Int: simd_float3x3] = [anchorIdx: matrix_identity_float3x3]
        var scoreByIndex: [Int: Double] = [:]
        var doneCount = 0
        let totalSteps = max(1, validIndices.count - 1)

        // 向后传播：anchor -> 末尾
        var prevIdx = anchorIdx
        for pos in (anchorPos + 1)..<validIndices.count {
            if shouldCancel?() == true {
                return AlignDetailedOutcome(frames: [], keptIndices: [], rejected: rejected, cancelled: true)
            }
            let fi = validIndices[pos]
            doneCount += 1
            onProgress?(doneCount, totalSteps)
            guard let refProxy = proxies[prevIdx]?.cg,
                  let tgtProxy = proxies[fi]?.cg,
                  let prevCum = cumTransforms[prevIdx],
                  let pair = registerChainedPair(target: tgtProxy, reference: refProxy, method: method) else {
                rejected.append((fi, "链式配准失败"))
                continue
            }
            scoreByIndex[fi] = pair.score
            if pair.score < threshold {
                rejected.append((fi, String(format: "一致性过低（NCC %.2f < %.2f）", pair.score, threshold)))
                continue
            }
            cumTransforms[fi] = normalizeHomography(prevCum * pair.H)
            prevIdx = fi
        }

        // 向前传播：anchor -> 开头
        var nextIdx = anchorIdx
        for pos in (0..<anchorPos).reversed() {
            if shouldCancel?() == true {
                return AlignDetailedOutcome(frames: [], keptIndices: [], rejected: rejected, cancelled: true)
            }
            let fi = validIndices[pos]
            doneCount += 1
            onProgress?(doneCount, totalSteps)
            guard let refProxy = proxies[nextIdx]?.cg,
                  let tgtProxy = proxies[fi]?.cg,
                  let nextCum = cumTransforms[nextIdx],
                  let pair = registerChainedPair(target: tgtProxy, reference: refProxy, method: method) else {
                rejected.append((fi, "链式配准失败"))
                continue
            }
            scoreByIndex[fi] = pair.score
            if pair.score < threshold {
                rejected.append((fi, String(format: "一致性过低（NCC %.2f < %.2f）", pair.score, threshold)))
                continue
            }
            cumTransforms[fi] = normalizeHomography(nextCum * pair.H)
            nextIdx = fi
        }

        var kept: [CIImage] = []
        var keptIndices: [Int] = []
        var scores: [Double] = []
        for fi in validIndices {
            guard let cumH = cumTransforms[fi], let ps = proxies[fi]?.scale else { continue }
            if fi == anchorIdx {
                kept.append(onRegistrationCanvas(frames[fi], fullRect))
                keptIndices.append(fi)
                continue
            }
            let psf = Float(ps)
            let S3 = simd_float3x3(diagonal: SIMD3<Float>(psf, psf, 1))
            let Hfull = normalizeHomography(S3.inverse * cumH * S3)
            let isPureAffine = abs(Hfull[0][2]) < 1e-6 && abs(Hfull[1][2]) < 1e-6 && abs(Hfull[2][2] - 1) < 1e-4
            let warped: CIImage?
            if isPureAffine {
                let t = CGAffineTransform(a: CGFloat(Hfull[0][0]), b: CGFloat(Hfull[0][1]),
                                          c: CGFloat(Hfull[1][0]), d: CGFloat(Hfull[1][1]),
                                          tx: CGFloat(Hfull[2][0]), ty: CGFloat(Hfull[2][1]))
                warped = frames[fi].transformed(by: t).cropped(to: fullRect)
            } else if let fq = projectQuad(Hfull, w: W, h: H) {
                warped = applyPerspective(frames[fi], fq)?.cropped(to: fullRect)
            } else {
                warped = nil
            }
            guard let outImg = warped else {
                rejected.append((fi, "图像变换失败"))
                continue
            }
            kept.append(onRegistrationCanvas(outImg, fullRect))
            keptIndices.append(fi)
            if let sc = scoreByIndex[fi] { scores.append(sc) }
        }
        return AlignDetailedOutcome(frames: kept, keptIndices: keptIndices, rejected: rejected, scores: scores, cancelled: false)
    }

    // MARK: - 焦点堆叠条带融合（拉普拉斯局部能量 + 导向滤波权重 + overlap 裁边）
    private static func guidedFilterWeight(guide: [Float],
                                           meanI: [Float],
                                           varI: [Float],
                                           binaryP: [Float],
                                           w: Int, h: Int,
                                           radius: Int,
                                           eps: Float) -> [Float] {
        let px = w * h
        var meanP = binaryP
        boxBlur(&meanP, w: w, h: h, radius: radius)
        var meanIP = [Float](repeating: 0, count: px)
        for i in 0..<px { meanIP[i] = guide[i] * binaryP[i] }
        boxBlur(&meanIP, w: w, h: h, radius: radius)

        var a = [Float](repeating: 0, count: px)
        var b = [Float](repeating: 0, count: px)
        for i in 0..<px {
            let cov = meanIP[i] - meanI[i] * meanP[i]
            let ai = cov / (varI[i] + eps)
            a[i] = ai
            b[i] = meanP[i] - ai * meanI[i]
        }
        boxBlur(&a, w: w, h: h, radius: radius)
        boxBlur(&b, w: w, h: h, radius: radius)

        var q = [Float](repeating: 0, count: px)
        for i in 0..<px {
            q[i] = min(max(a[i] * guide[i] + b[i], 0), 1)
        }
        return q
    }

    static func focusStackTile(frames: [CIImage],
                               extRect: CGRect,
                               w: Int, extH: Int,
                               cropRowTop: Int, outH: Int,
                               shouldCancel: (@Sendable () -> Bool)? = nil) -> CGImage? {
        let n = frames.count
        let px = w * extH
        guard n >= 2, w > 1, extH > 1, outH > 0, cropRowTop >= 0, cropRowTop + outH <= extH else {
            return nil
        }

        // 1) 渲染所有帧的扩展条带像素（含 overlap padding），记录有效像素与解预乘 RGB
        var rgbBufs: [[Float]] = []
        var validMasks: [[Bool]] = []
        var lumas: [[Float]] = []
        rgbBufs.reserveCapacity(n)
        validMasks.reserveCapacity(n)
        lumas.reserveCapacity(n)

        var temp = [Float](repeating: 0, count: px * 4)
        for f in frames {
            if shouldCancel?() == true { return nil }
            temp.withUnsafeMutableBytes { ptr in
                guard let base = ptr.baseAddress else { return }
                ctx.render(f, toBitmap: base, rowBytes: w * 16,
                           bounds: extRect, format: .RGBAf, colorSpace: srgb)
            }
            var rgb = [Float](repeating: 0, count: px * 3)
            var valid = [Bool](repeating: false, count: px)
            var luma = [Float](repeating: 0, count: px)
            for i in 0..<px {
                let o = i * 4
                let a = temp[o + 3]
                if a <= 0.5 { continue }
                let invA: Float = a < 0.999 ? (1.0 / a) : 1.0
                let r = temp[o] * invA
                let g = temp[o + 1] * invA
                let b = temp[o + 2] * invA
                rgb[i * 3] = r
                rgb[i * 3 + 1] = g
                rgb[i * 3 + 2] = b
                valid[i] = true
                luma[i] = 0.2126 * r + 0.7152 * g + 0.0722 * b
            }
            rgbBufs.append(rgb)
            validMasks.append(valid)
            lumas.append(luma)
        }

        // 2) 3x3 拉普拉斯锐度能量 + 2 次盒式平滑（近似 13x13 高斯窗）
        var winner = [Int](repeating: 0, count: px)
        var bestEnergy = [Float](repeating: -1, count: px)
        var energy = [Float](repeating: 0, count: px)

        for fi in 0..<n {
            if shouldCancel?() == true { return nil }
            let luma = lumas[fi]
            let valid = validMasks[fi]
            for i in 0..<px { energy[i] = 0 }
            if w >= 3 && extH >= 3 {
                for y in 1..<(extH - 1) {
                    let row = y * w
                    for x in 1..<(w - 1) {
                        let i = row + x
                        if !valid[i] || !valid[i - 1] || !valid[i + 1] || !valid[i - w] || !valid[i + w] {
                            continue
                        }
                        let lap = 4.0 * luma[i] - luma[i - 1] - luma[i + 1] - luma[i - w] - luma[i + w]
                        energy[i] = lap * lap + 1e-8
                    }
                }
            }
            // 用有效权重归一化防止透明黑边拉低内部边缘锐度
            boxBlur(&energy, w: w, h: extH, radius: 6)
            boxBlur(&energy, w: w, h: extH, radius: 6)
            for i in 0..<px where valid[i] {
                if energy[i] > bestEnergy[i] {
                    bestEnergy[i] = energy[i]
                    winner[i] = fi
                }
            }
        }
        if shouldCancel?() == true { return nil }

        // 3) 锐利引导图及 Guided Filter 统计量（一次性计算）
        var guide = [Float](repeating: 0, count: px)
        for i in 0..<px {
            let fi = winner[i]
            guide[i] = lumas[fi][i]
        }
        let gfRadius = 8
        let gfEps: Float = 0.002
        var meanI = guide
        boxBlur(&meanI, w: w, h: extH, radius: gfRadius)
        var meanII = [Float](repeating: 0, count: px)
        for i in 0..<px { meanII[i] = guide[i] * guide[i] }
        boxBlur(&meanII, w: w, h: extH, radius: gfRadius)
        var varI = [Float](repeating: 0, count: px)
        for i in 0..<px { varI[i] = max(0, meanII[i] - meanI[i] * meanI[i]) }

        // 4) 对每帧二值胜出掩膜做导向滤波羽化并加权融合
        var accumRGB = [Float](repeating: 0, count: px * 3)
        var accumW = [Float](repeating: 0, count: px)
        var binaryP = [Float](repeating: 0, count: px)
        for fi in 0..<n {
            if shouldCancel?() == true { return nil }
            let valid = validMasks[fi]
            var hasAny = false
            for i in 0..<px {
                if winner[i] == fi && valid[i] {
                    binaryP[i] = 1.0
                    hasAny = true
                } else {
                    binaryP[i] = 0.0
                }
            }
            if !hasAny { continue }
            let wMap = guidedFilterWeight(guide: guide, meanI: meanI, varI: varI,
                                          binaryP: binaryP, w: w, h: extH,
                                          radius: gfRadius, eps: gfEps)
            let rgb = rgbBufs[fi]
            for i in 0..<px where valid[i] {
                let wt = wMap[i]
                if wt <= 1e-6 { continue }
                accumRGB[i * 3] += rgb[i * 3] * wt
                accumRGB[i * 3 + 1] += rgb[i * 3 + 1] * wt
                accumRGB[i * 3 + 2] += rgb[i * 3 + 2] * wt
                accumW[i] += wt
            }
        }
        if shouldCancel?() == true { return nil }

        // 5) 仅裁出中心有效 outH 行（剔除顶部/底部 overlap padding）
        var outRGBA = [Float](repeating: 0, count: w * outH * 4)
        for row in 0..<outH {
            let srcY = cropRowTop + row
            let srcRowOff = srcY * w
            let dstRowOff = row * w
            for x in 0..<w {
                let si = srcRowOff + x
                let di = (dstRowOff + x) * 4
                let wt = accumW[si]
                let r: Float, g: Float, b: Float
                if wt > 1e-5 {
                    let invW = 1.0 / wt
                    r = accumRGB[si * 3] * invW
                    g = accumRGB[si * 3 + 1] * invW
                    b = accumRGB[si * 3 + 2] * invW
                } else {
                    let fb = winner[si]
                    r = rgbBufs[fb][si * 3]
                    g = rgbBufs[fb][si * 3 + 1]
                    b = rgbBufs[fb][si * 3 + 2]
                }
                outRGBA[di] = min(max(r, 0), 1)
                outRGBA[di + 1] = min(max(g, 0), 1)
                outRGBA[di + 2] = min(max(b, 0), 1)
                outRGBA[di + 3] = 1.0
            }
        }

        let size = CGSize(width: w, height: outH)
        let ci = CIImage(bitmapData: Data(bytes: outRGBA, count: outRGBA.count * 4),
                         bytesPerRow: w * 16, size: size, format: .RGBAf, colorSpace: srgb)
        return ctx.createCGImage(ci, from: CGRect(origin: .zero, size: size),
                                 format: .RGBA16, colorSpace: srgb)
    }

    // MARK: - 焦外散景
    static func resolveBokehDepth(_ img: CIImage, _ p: EditParams, disparityMask: CIImage?,
                                  shouldCancel: (@Sendable () -> Bool)? = nil) -> CIImage? {
        if shouldCancel?() == true { return nil }
        let e = img.extent
        if let dm = p.masks.first(where: { $0.kind == .depth && $0.enabled }),
           let painted = maskImage(for: dm, extent: e, analyzed: img) {
            return painted.cropped(to: e)
        }
        if let d = disparityMask {
            if abs(d.extent.width - e.width) > 0.5 || abs(d.extent.height - e.height) > 0.5
                || abs(d.extent.minX - e.minX) > 0.5 || abs(d.extent.minY - e.minY) > 0.5 {
                let sx = e.width / max(d.extent.width, 1)
                let sy = e.height / max(d.extent.height, 1)
                return d
                    .transformed(by: CGAffineTransform(translationX: -d.extent.minX, y: -d.extent.minY))
                    .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
                    .transformed(by: CGAffineTransform(translationX: e.minX, y: e.minY))
                    .cropped(to: e)
            }
            return d.cropped(to: e)
        }
        if p.bokehAutoDepth {
            return DepthEngine.estimateDepth(for: img, extent: e, shouldCancel: shouldCancel)?.cropped(to: e)
        }
        return nil
    }

    static func applyBokeh(_ img: CIImage, _ p: EditParams,
                           disparityMask: CIImage?,
                           shouldCancel: (@Sendable () -> Bool)? = nil) -> CIImage {
        if shouldCancel?() == true { return img }
        let e = img.extent
        guard let mask = resolveBokehDepth(img, p, disparityMask: disparityMask, shouldCancel: shouldCancel) else { return img }
        if shouldCancel?() == true { return img }
        let radius = Double(max(e.width, e.height)) * (p.bokehAmount / 100.0) * 0.03
        if MetalEngine.shared.isAvailable {
            return MetalOpticalBokehKernel.apply(
                img, depthMask: mask, maxRadiusPx: radius,
                focusDepth: p.bokehFocusDepth, focusRange: p.bokehFocusRange,
                blades: p.bokehBlades, highlightBoost: p.bokehHighlightBoost,
                catEye: p.bokehCatEye
            )
        }
        guard let f = CIFilter(name: "CIMaskedVariableBlur") else { return img }
        f.setValue(img, forKey: kCIInputImageKey)
        f.setValue(mask, forKey: "inputMask")
        f.setValue(CGFloat(radius), forKey: kCIInputRadiusKey)
        guard let out = f.outputImage else { return img }
        return out.cropped(to: e)
    }

    static func applyDepthVisualization(_ img: CIImage, _ p: EditParams, disparityMask: CIImage?) -> CIImage {
        let e = img.extent
        guard let mask = resolveBokehDepth(img, p, disparityMask: disparityMask)
                ?? DepthEngine.estimateDepth(for: img, extent: e)?.cropped(to: e),
              MetalEngine.shared.isAvailable else { return img }
        return MetalDepthVisualizeKernel.apply(img, depthMask: mask,
                                               focusDepth: p.bokehFocusDepth,
                                               focusRange: p.bokehFocusRange)
    }

    // MARK: - iPhone 人像 HEIC disparity 深度
    private static let disparityCache = BoundedCache<String, CIImage>(capacity: 8)
    private static let disparitySupportCache = BoundedCache<URL, Bool>(capacity: 256)
    private static let disparitySupportedExtensions: Set<String> = ["heic", "heif", "jpg", "jpeg", "dng"]

    static func hasDisparity(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        guard disparitySupportedExtensions.contains(ext) else { return false }
        if let cached = disparitySupportCache[url] { return cached }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            disparitySupportCache[url] = false
            return false
        }
        let supported = CGImageSourceCopyAuxiliaryDataInfoAtIndex(
            src, 0, kCGImageAuxiliaryDataTypeDisparity
        ) != nil
        disparitySupportCache[url] = supported
        return supported
    }

    /// 读 disparity 辅助数据 → 按百分位归一化 → 取反（近黑远白，白端被散景模糊）
    static func disparityBokehMask(for url: URL, target extent: CGRect) -> CIImage? {
        let key = "\(url.path)-\(Int(extent.width))x\(Int(extent.height))"
        if let c = disparityCache[key] { return c }

        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let aux = CGImageSourceCopyAuxiliaryDataInfoAtIndex(
                src, 0, kCGImageAuxiliaryDataTypeDisparity) as? [CFString: Any],
              let data = aux[kCGImageAuxiliaryDataInfoData] as? Data,
              let desc = aux[kCGImageAuxiliaryDataInfoDataDescription] as? [CFString: Any]
        else { return nil }

        let dw = (desc[kCGImagePropertyWidth] as? Int) ?? 0
        let dh = (desc[kCGImagePropertyHeight] as? Int) ?? 0
        let pf = (desc[kCGImagePropertyPixelFormat] as? UInt32)
                  ?? kCVPixelFormatType_DisparityFloat16
        let bpr = (desc["BytesPerRow" as CFString] as? Int) ?? (dw * 2)
        guard dw > 1, dh > 1 else { return nil }

        var pb: CVPixelBuffer?
        let rc = CVPixelBufferCreate(kCFAllocatorDefault, dw, dh, pf,
                                     [kCVPixelBufferBytesPerRowAlignmentKey: bpr] as CFDictionary,
                                     &pb)
        guard rc == kCVReturnSuccess, let pixelBuffer = pb else { return nil }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        data.withUnsafeBytes { raw in
            if let dst = CVPixelBufferGetBaseAddress(pixelBuffer),
               let base = raw.baseAddress {
                dst.copyMemory(from: base, byteCount: min(data.count, bpr * dh))
            }
        }
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])

        var disp = CIImage(cvPixelBuffer: pixelBuffer)
        // disparity 按文件存储方向，主图解码已应用 EXIF 方向，这里要对齐
        if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let ori = props[kCGImagePropertyOrientation] as? UInt32, ori != 1 {
            disp = disp.oriented(forExifOrientation: Int32(ori))
        }

        // 百分位：直接扫 half float 原始数据，取 2%/98%
        var vals: [Float] = []
        vals.reserveCapacity(data.count / 2)
        data.withUnsafeBytes { raw in
            let n = data.count / 2
            raw.bindMemory(to: UInt16.self).withMemoryRebound(to: UInt16.self) { ptr in
                for i in 0..<n {
                    let v = Float(Float16(bitPattern: ptr[i]))
                    if v.isFinite, v > 0 { vals.append(v) }
                }
            }
        }
        guard vals.count > 100 else { return nil }
        vals.sort()
        let lo = vals[vals.count * 2 / 100]
        let hi = vals[vals.count * 98 / 100]
        let s = 1 / max(hi - lo, 1e-4)
        let bias = 1 + lo * s

        // 只取 R（单分量缓冲其他通道不确定）→ 复制到 RGB → 反向归一化：1-(d-lo)s
        let cgS = CGFloat(s), cgB = CGFloat(bias)
        var m = disp.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: -cgS, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: -cgS, y: 0, z: 0, w: 0),
            "inputBVector": CIVector(x: -cgS, y: 0, z: 0, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: cgB, y: cgB, z: cgB, w: 0)
        ])
        m = m.applyingFilter("CIColorClamp")

        let de = disp.extent
        let scx = extent.width / de.width, scy = extent.height / de.height
        m = m.transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY)
            .scaledBy(x: scx, y: scy)).cropped(to: extent)

        disparityCache[key] = m
        return m
    }
}
