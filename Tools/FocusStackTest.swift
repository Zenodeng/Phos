import Foundation
import CoreImage
import CoreGraphics
import ImageIO
import simd
@testable import InteractionKit

@main
struct FocusStackTest {
    private static func makeCIImage(w: Int, h: Int, pixel: (Int, Int) -> (Float, Float, Float, Float)) -> CIImage {
        var buf = [Float](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let (r, g, b, a) = pixel(x, y)
                let o = (y * w + x) * 4
                buf[o] = r; buf[o + 1] = g; buf[o + 2] = b; buf[o + 3] = a
            }
        }
        return CIImage(bitmapData: buf.withUnsafeBytes { Data($0) },
                       bytesPerRow: w * 16, size: CGSize(width: w, height: h),
                       format: .RGBAf, colorSpace: Engine.srgb)
    }

    private static func renderRGBAf(_ ci: CIImage, w: Int, h: Int) -> [Float] {
        var buf = [Float](repeating: 0, count: w * h * 4)
        Engine.ctx.render(ci, toBitmap: &buf, rowBytes: w * 16,
                          bounds: CGRect(x: 0, y: 0, width: w, height: h),
                          format: .RGBAf, colorSpace: Engine.srgb)
        return buf
    }

    private static func renderCGToRGBAf(_ cg: CGImage) -> [Float] {
        renderRGBAf(CIImage(cgImage: cg), w: cg.width, h: cg.height)
    }

    private static func laplacianEnergy(buf: [Float], w: Int, h: Int, xRange: Range<Int>, yRange: Range<Int>) -> Double {
        var luma = [Float](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            let o = i * 4
            luma[i] = 0.2126 * buf[o] + 0.7152 * buf[o + 1] + 0.0722 * buf[o + 2]
        }
        var sum = 0.0
        var count = 0
        for y in max(1, yRange.lowerBound)..<min(h - 1, yRange.upperBound) {
            for x in max(1, xRange.lowerBound)..<min(w - 1, xRange.upperBound) {
                let i = y * w + x
                let lap = Double(4 * luma[i] - luma[i - 1] - luma[i + 1] - luma[i - w] - luma[i + w])
                sum += lap * lap
                count += 1
            }
        }
        return count > 0 ? sum / Double(count) : 0
    }

    private static func blurredBand(_ img: CIImage, sigma: Double, extent: CGRect) -> CIImage {
        img.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: sigma])
            .cropped(to: extent)
    }

    @MainActor static func main() async throws {
        var passed = 0
        var failed = 0
        func check(_ cond: Bool, _ msg: String) {
            if cond { passed += 1; print("PASS: \(msg)") }
            else { failed += 1; print("FAIL: \(msg)") }
            fflush(stdout)
        }

        // F6-1 & F6-2: 3-frame focus sharpness selection & seam smoothness
        do {
            let w = 240, h = 180
            let ext = CGRect(x: 0, y: 0, width: w, height: h)
            let sharpBase = makeCIImage(w: w, h: h) { x, y in
                let check = ((x / 3) + (y / 3)) % 2 == 0
                let v: Float = check ? 0.85 : 0.15
                return (v, v, v, 1.0)
            }
            let softBase = blurredBand(sharpBase, sigma: 5.0, extent: ext)

            var frames: [CIImage] = []
            var sharpBandBufs: [[Float]] = []
            for bi in 0..<3 {
                let x0 = bi * (w / 3)
                let x1 = (bi == 2) ? w : (bi + 1) * (w / 3)
                let mask = makeCIImage(w: w, h: h) { x, _ in
                    let m: Float = (x >= x0 && x < x1) ? 1.0 : 0.0
                    return (m, m, m, 1.0)
                }
                let frame = sharpBase.applyingFilter("CIBlendWithMask", parameters: [
                    kCIInputBackgroundImageKey: softBase,
                    kCIInputMaskImageKey: mask
                ]).cropped(to: ext)
                frames.append(frame)
                sharpBandBufs.append(renderRGBAf(frame, w: w, h: h))
            }

            guard let fusedCG = Engine.fuse(frames, mode: .focusStack) else {
                check(false, "F6-1 fuse(.focusStack) returned nil")
                exit(1)
            }
            let fusedBuf = renderCGToRGBAf(fusedCG)
            let ratios = (0..<3).map { bi -> Double in
                let x0 = bi * (w / 3) + 12
                let x1 = (bi == 2 ? w : (bi + 1) * (w / 3)) - 12
                let eBest = laplacianEnergy(buf: sharpBandBufs[bi], w: w, h: h, xRange: x0..<x1, yRange: 12..<(h - 12))
                let eOut = laplacianEnergy(buf: fusedBuf, w: w, h: h, xRange: x0..<x1, yRange: 12..<(h - 12))
                return eOut / max(eBest, 1e-8)
            }
            check(ratios.allSatisfy { $0 >= 0.95 },
                  String(format: "F6-1 sharpness >= 95%% in all 3 bands (L=%.3f, C=%.3f, R=%.3f)", ratios[0], ratios[1], ratios[2]))

            // F6-2: No overshoot/ringing outside [minIn - 2/255, maxIn + 2/255] along transitions
            var maxOvershoot: Float = 0
            for y in 0..<h {
                for x in 0..<w {
                    let o = (y * w + x) * 4
                    for c in 0..<3 {
                        let lo = min(sharpBandBufs[0][o + c], min(sharpBandBufs[1][o + c], sharpBandBufs[2][o + c]))
                        let hi = max(sharpBandBufs[0][o + c], max(sharpBandBufs[1][o + c], sharpBandBufs[2][o + c]))
                        let v = fusedBuf[o + c]
                        maxOvershoot = max(maxOvershoot, max(lo - v, v - hi))
                    }
                }
            }
            check(maxOvershoot <= 2.0 / 255.0,
                  String(format: "F6-2 seam fusion has no ringing/overshoot (maxOvershoot=%.5f)", maxOvershoot))
        }

        // F6-3: Strip overlap seam-free verification (N=8 -> stripLimit=128 on height 320 -> seams at y=128, 256)
        do {
            let w = 160, h = 320
            let ext = CGRect(x: 0, y: 0, width: w, height: h)
            let sharpTex = makeCIImage(w: w, h: h) { x, y in
                let hi = Float(sin(Double(x) * 0.7) * cos(Double(y) * 0.65)) * 0.35
                let base = 0.5 + hi + Float((x + y) % 5 == 0 ? 0.12 : -0.04)
                return (min(max(base, 0.05), 0.95), min(max(base * 0.95, 0.05), 0.95), min(max(base * 0.9, 0.05), 0.95), 1.0)
            }
            let softTex = blurredBand(sharpTex, sigma: 4.5, extent: ext)
            var frames: [CIImage] = []
            for fi in 0..<8 {
                let y0 = fi * (h / 8)
                let y1 = y0 + (h / 8)
                let mask = makeCIImage(w: w, h: h) { _, y in
                    let topY = h - 1 - y
                    let m: Float = (topY >= y0 && topY < y1) ? 1.0 : 0.0
                    return (m, m, m, 1.0)
                }
                frames.append(sharpTex.applyingFilter("CIBlendWithMask", parameters: [
                    kCIInputBackgroundImageKey: softTex,
                    kCIInputMaskImageKey: mask
                ]).cropped(to: ext))
            }
            guard let multiCG = Engine.fuse(frames, mode: .focusStack),
                  let singleCG = Engine.focusStackTile(frames: frames, extRect: ext, w: w, extH: h, cropRowTop: 0, outH: h) else {
                check(false, "F6-3 failed to fuse tall stack")
                exit(1)
            }
            let mBuf = renderCGToRGBAf(multiCG)
            let sBuf = renderCGToRGBAf(singleCG)
            var seamMaxDiff: Float = 0
            // Check horizontal strip boundaries in top-down buffer coordinates corresponding to y=128, y=256 (and h-128, h-256)
            for row in [62, 63, 64, 65, 190, 191, 192, 193, 126, 127, 128, 129, 254, 255, 256, 257] where row >= 0 && row < h {
                for x in 0..<w {
                    let o = (row * w + x) * 4
                    for c in 0..<3 {
                        seamMaxDiff = max(seamMaxDiff, abs(mBuf[o + c] - sBuf[o + c]))
                    }
                }
            }
            check(seamMaxDiff <= 1.0 / 255.0,
                  String(format: "F6-3 strip overlap matches single-pass across boundaries (maxDiff=%.5f)", seamMaxDiff))
        }

        // F6-4: Chained registration under progressive focus breathing (1.000x -> 1.018x -> 1.036x + shift)
        do {
            let w = 256, h = 256
            let ext = CGRect(x: 0, y: 0, width: w, height: h)
            let base = makeCIImage(w: w, h: h) { x, y in
                let fx = Double(x) / Double(w)
                let fy = Double(y) / Double(h)
                let v1 = sin(fx * 28.0) * cos(fy * 24.0)
                let v2 = sin((fx * 0.7 + fy * 0.5) * 42.0)
                let r = Float(min(max(0.5 + 0.30 * v1 + 0.15 * v2, 0.02), 0.98))
                let g = Float(min(max(0.48 + 0.25 * cos(fx * 19.0 - fy * 31.0) + 0.15 * v1, 0.02), 0.98))
                let b = Float(min(max(0.45 + 0.28 * sin(fx * 35.0 + fy * 17.0), 0.02), 0.98))
                return (r, g, b, 1.0)
            }
            func breathe(_ src: CIImage, scale: CGFloat, dx: CGFloat, dy: CGFloat) -> CIImage {
                let cx = CGFloat(w) * 0.5, cy = CGFloat(h) * 0.5
                let t = CGAffineTransform(translationX: -cx, y: -cy)
                    .concatenating(CGAffineTransform(scaleX: scale, y: scale))
                    .concatenating(CGAffineTransform(translationX: cx + dx, y: cy + dy))
                return src.clampedToExtent().transformed(by: t).cropped(to: ext)
            }
            let f0 = base
            let f1 = breathe(base, scale: 1.018, dx: 2, dy: -1)
            let f2 = breathe(base, scale: 1.036, dx: 4, dy: -2)
            let outcome = Engine.alignFramesChained([f0, f1, f2], method: .homography, threshold: 0.50)
            var ncc02 = 0.0
            if outcome.frames.count == 3,
               let refCG = Engine.ctx.createCGImage(outcome.frames[1], from: ext, format: .RGBA8, colorSpace: Engine.srgb) {
                ncc02 = Engine.nccScore(refCG: refCG, aligned: outcome.frames[2], overlap: ext.insetBy(dx: 16, dy: 16))
            }
            check(outcome.keptIndices == [0, 1, 2] && ncc02 >= 0.85,
                  String(format: "F6-4 chained registration handles focus breathing (kept=%@, nccAnchorToEnd=%.3f)", "\(outcome.keptIndices)", ncc02))
            check(outcome.frames.allSatisfy { $0.extent == ext },
                  "F6-4b chained registration keeps a common canvas despite focus breathing")

            // Repeating stripes are ambiguous for translation. A reproducible nonperiodic
            // pattern gives the registration step one unambiguous integer offset.
            var seed: UInt64 = 241532
            let texture = makeCIImage(w: w, h: h) { _, _ in
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                let value = Float(seed >> 40) / Float(1 << 24)
                return (value, value, value, 1)
            }
            let offset = breathe(texture, scale: 1, dx: 9, dy: -5)
            let shifted = Engine.alignFramesDetailed([texture, offset], method: .translation, threshold: 0.50)
            let normalized = Engine.normalizedCanvas(shifted.frames)
            var samePixels = false
            var transparentMargins = false
            if shifted.frames.count == 2 {
                let registered = renderRGBAf(shifted.frames[1], w: w, h: h)
                let fusedInput = renderRGBAf(normalized[1], w: w, h: h)
                samePixels = registered == fusedInput
                let alpha = stride(from: 3, to: fusedInput.count, by: 4)
                transparentMargins = alpha.contains { fusedInput[$0] == 0 }
                    && fusedInput[((h / 2) * w + w / 2) * 4 + 3] == 1
            }
            check(shifted.keptIndices == [0, 1] && shifted.frames.allSatisfy { $0.extent == ext }
                  && samePixels && transparentMargins,
                  "F6-4c translation preserves pixel positions and transparent margins through fusion setup")
        }

        // F6-5: Transparent aligned borders do not bleed black or fake sharpness
        do {
            let w = 128, h = 128
            let ext = CGRect(x: 0, y: 0, width: w, height: h)
            let f0 = makeCIImage(w: w, h: h) { x, _ in
                if x < 16 { return (0, 0, 0, 0) }
                return (0.75, 0.70, 0.65, 1.0)
            }
            let f1 = makeCIImage(w: w, h: h) { _, _ in (0.75, 0.70, 0.65, 1.0) }
            guard let tile = Engine.focusStackTile(frames: [f0, f1], extRect: ext, w: w, extH: h, cropRowTop: 0, outH: h) else {
                check(false, "F6-5 focusStackTile returned nil")
                exit(1)
            }
            let buf = renderCGToRGBAf(tile)
            let oLeft = (64 * w + 4) * 4
            let oEdge = (64 * w + 18) * 4
            let leftOK = buf[oLeft] > 0.70 && buf[oLeft + 1] > 0.65 && buf[oLeft + 2] > 0.60
            let edgeOK = abs(buf[oEdge] - 0.75) < 0.02
            check(leftOK && edgeOK,
                  String(format: "F6-5 ignores transparent borders (leftR=%.3f, edgeR=%.3f)", buf[oLeft], buf[oEdge]))
        }

        // F6-6: Cancellation, progress monotonicity, _焦点 suffix/collision, MergeLimits <= 32
        do {
            final class ProgBox: @unchecked Sendable {
                private let lock = NSLock()
                private var values: [Double] = []
                func append(_ v: Double) { lock.lock(); values.append(v); lock.unlock() }
                var snapshot: [Double] { lock.lock(); defer { lock.unlock() }; return values }
            }
            let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("phos-focus-test-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tmpDir) }
            let f1URL = tmpDir.appendingPathComponent("MACRO001.JPG")
            try Data("x".utf8).write(to: f1URL)

            let tall = [
                CIImage(color: CIColor(red: 0.3, green: 0.4, blue: 0.5)).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 320)),
                CIImage(color: CIColor(red: 0.35, green: 0.45, blue: 0.55)).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 320)),
                CIImage(color: CIColor(red: 0.4, green: 0.5, blue: 0.6)).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 320)),
                CIImage(color: CIColor(red: 0.45, green: 0.55, blue: 0.65)).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 320)),
                CIImage(color: CIColor(red: 0.5, green: 0.6, blue: 0.7)).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 320)),
                CIImage(color: CIColor(red: 0.55, green: 0.65, blue: 0.75)).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 320)),
                CIImage(color: CIColor(red: 0.6, green: 0.7, blue: 0.8)).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 320)),
                CIImage(color: CIColor(red: 0.65, green: 0.75, blue: 0.85)).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 320)),
                CIImage(color: CIColor(red: 0.7, green: 0.8, blue: 0.9)).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 320))
            ]
            let cancelled = Engine.fuse(tall, mode: .focusStack, shouldCancel: { true })
            let progBox = ProgBox()
            let merged = Engine.fuse(tall, mode: .focusStack, onProgress: { progBox.append($0) })
            let prog = progBox.snapshot
            let mono = prog.count >= 2 && zip(prog, prog.dropFirst()).allSatisfy { $0 <= $1 } && abs((prog.last ?? 0) - 1.0) < 1e-6

            var writeCancelled = false
            if let cg = merged {
                do {
                    _ = try Engine.write16Atomic(cg, firstInputURL: f1URL, mode: .focusStack, inputURLs: [f1URL], shouldCancel: { true })
                } catch is CancellationError {
                    writeCancelled = true
                }
            }
            let out1 = Engine.resolveUniqueMergeOutputURL(firstInputURL: f1URL, mode: .focusStack, inputURLs: [f1URL])
            try Data("exists".utf8).write(to: out1)
            let out2 = Engine.resolveUniqueMergeOutputURL(firstInputURL: f1URL, mode: .focusStack, inputURLs: [f1URL])
            let limitsOK = MergeLimits.maxFrames(for: .focusStack) == 32
                && MergeInputModel.canStart(urlCount: 32, mode: .focusStack, jobRunning: false)
                && !MergeInputModel.canStart(urlCount: 33, mode: .focusStack, jobRunning: false)
            check(cancelled == nil && writeCancelled && mono
                  && MergeMode.focusStack.outputFileSuffix == "_焦点"
                  && out1.lastPathComponent == "MACRO001_焦点.tif"
                  && out2.lastPathComponent == "MACRO001_焦点_2.tif"
                  && limitsOK,
                  "F6-6 cancel/progress/suffix/collision/limits (steps=\(prog.count), limitsOK=\(limitsOK))")
        }

        // F6-7: Optional real focus bracket fixture smoke test
        if let dir = ProcessInfo.processInfo.environment["PHOS_FOCUS_FIXTURE"], !dir.isEmpty {
            let folder = URL(fileURLWithPath: dir)
            let urls = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
                .filter { ["jpg", "jpeg", "png", "tif", "tiff", "heic", "dng", "arw"].contains($0.pathExtension.lowercased()) }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            let cis = urls.compactMap { Engine.decode($0) }
            if cis.count >= 2 {
                let aligned = Engine.alignFramesChained(cis, method: .homography, threshold: 0.50)
                let fused = aligned.frames.count >= 2 ? Engine.fuse(aligned.frames, mode: .focusStack) : nil
                check(fused != nil, "F6-7 real fixture focus stack succeeded (used=\(aligned.frames.count))")
                let canvas = CGRect(origin: .zero, size: cis[0].extent.size)
                check(aligned.frames.allSatisfy { $0.extent == canvas }
                      && fused?.width == Int(canvas.width.rounded()) && fused?.height == Int(canvas.height.rounded()),
                      "F6-7b real focus stack keeps the reference canvas and output dimensions")
            } else {
                check(false, "F6-7 PHOS_FOCUS_FIXTURE has < 2 decodable images")
            }
        } else {
            print("SKIP: F6-7 (PHOS_FOCUS_FIXTURE not set)")
        }

        print("FocusStackTest complete: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }
}
