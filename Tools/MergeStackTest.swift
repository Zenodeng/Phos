import Foundation
import CoreGraphics
import CoreImage
import ImageIO
@testable import InteractionKit

@main
struct MergeStackTest {
    static var passed = 0
    static var failed = 0

    static func check(_ cond: Bool, _ msg: String) {
        if cond {
            passed += 1
            print("PASS: \(msg)")
        } else {
            failed += 1
            print("FAIL: \(msg)")
        }
    }

    static func makeSolidRGBA16(w: Int, h: Int, pixel: (Int, Int) -> (UInt16, UInt16, UInt16, UInt16)) -> CIImage {
        var buf = [UInt16](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let (r, g, b, a) = pixel(x, y)
                let o = (y * w + x) * 4
                buf[o] = r
                buf[o + 1] = g
                buf[o + 2] = b
                buf[o + 3] = a
            }
        }
        let data = buf.withUnsafeBytes { Data($0) }
        return CIImage(
            bitmapData: data,
            bytesPerRow: w * 8,
            size: CGSize(width: w, height: h),
            format: .RGBA16,
            colorSpace: Engine.srgb
        )
    }

    /// Reads top-down RGBA16 pixels in `Engine.srgb` space.
    static func readRGBA16(_ cg: CGImage) -> [UInt16] {
        let w = cg.width, h = cg.height
        var buf = [UInt16](repeating: 0, count: w * h * 4)
        let ctx = CGContext(
            data: &buf,
            width: w,
            height: h,
            bitsPerComponent: 16,
            bytesPerRow: w * 8,
            space: Engine.srgb,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        )!
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return buf
    }

    /// Renders a CIImage into bottom-up RGBA16 buffer for exact expectation matching against Core Image.
    static func readCIAsRGBA16(_ ci: CIImage) -> [UInt16] {
        let w = Int(ci.extent.width.rounded()), h = Int(ci.extent.height.rounded())
        var fbuf = [Float](repeating: 0, count: w * h * 4)
        Engine.ctx.render(ci, toBitmap: &fbuf, rowBytes: w * 16, bounds: ci.extent, format: .RGBAf, colorSpace: Engine.srgb)
        var out = [UInt16](repeating: 0, count: w * h * 4)
        for i in 0..<(w * h) {
            let o = i * 4
            let a = fbuf[o + 3]
            let invA: Float = (a > 0.5 && a < 0.999) ? (1.0 / a) : 1.0
            out[o] = UInt16((min(max(fbuf[o] * invA, 0), 1) * 65535.0).rounded())
            out[o + 1] = UInt16((min(max(fbuf[o + 1] * invA, 0), 1) * 65535.0).rounded())
            out[o + 2] = UInt16((min(max(fbuf[o + 2] * invA, 0), 1) * 65535.0).rounded())
            out[o + 3] = UInt16((min(max(a, 0), 1) * 65535.0).rounded())
        }
        return out
    }

    static func maxAbsDiff(_ a: [UInt16], _ b: [UInt16], region: (x0: Int, y0: Int, x1: Int, y1: Int, w: Int)? = nil) -> Int {
        var worst = 0
        if let r = region {
            for y in r.y0..<r.y1 {
                for x in r.x0..<r.x1 {
                    let o = (y * r.w + x) * 4
                    for c in 0..<3 {
                        worst = max(worst, abs(Int(a[o + c]) - Int(b[o + c])))
                    }
                }
            }
        } else {
            for i in 0..<(a.count / 4) {
                let o = i * 4
                for c in 0..<3 {
                    worst = max(worst, abs(Int(a[o + c]) - Int(b[o + c])))
                }
            }
        }
        return worst
    }

    static func main() throws {
        let w = 64, h = 64
        let values: [[UInt16]] = [
            [8000,  50000, 12000],
            [14000, 10000, 28000],
            [62000, 22000, 16000],
            [20000, 44000, 60000],
            [32000, 30000, 20000],
            [18000, 38000, 40000],
            [26000, 16000, 36000],
            [42000, 56000, 24000],
        ]
        let frames8 = values.enumerated().map { idx, rgb in
            makeSolidRGBA16(w: w, h: h) { x, y in
                let boost = UInt16((idx == 2 && x >= 10 && x < 20 && y >= 10 && y < 20) ? 65000 : Int(rgb[0]))
                let g = (idx == 2 && x >= 10 && x < 20 && y >= 10 && y < 20) ? UInt16(64000) : rgb[1]
                let b = (idx == 2 && x >= 10 && x < 20 && y >= 10 && y < 20) ? UInt16(63000) : rgb[2]
                return (boost, g, b, 65535)
            }
        }
        let expectedMax = makeSolidRGBA16(w: w, h: h) { x, y in
            let hit = x >= 10 && x < 20 && y >= 10 && y < 20
            return (hit ? 65000 : 62000, hit ? 64000 : 56000, hit ? 63000 : 60000, 65535)
        }

        // M1: maxStack 精确最大值
        let maxCG = Engine.fuse(frames8, mode: .maxStack)!
        let maxPx = readRGBA16(maxCG)
        let expMaxPx = readCIAsRGBA16(expectedMax)
        let m1Diff = maxAbsDiff(maxPx, expMaxPx)
        check(m1Diff <= 2, "M1 maxStack matches exact per-pixel 16-bit max (maxDiff=\(m1Diff))")

        // M2: medianStack 精确中位数（偶帧 N=8 + 奇帧 N=5）
        let uniform8 = values.map { rgb in makeSolidRGBA16(w: w, h: h) { _, _ in (rgb[0], rgb[1], rgb[2], 65535) } }
        let med8CG = Engine.fuse(uniform8, mode: .medianStack)!
        let med8Px = readRGBA16(med8CG)
        func calcExpectedMedian(_ list: [[UInt16]]) -> [UInt16] {
            var res = [UInt16](repeating: 0, count: 3)
            for c in 0..<3 {
                let s = list.map { Int($0[c]) }.sorted()
                if s.count % 2 == 1 {
                    res[c] = UInt16(s[s.count / 2])
                } else {
                    res[c] = UInt16(((s[s.count / 2 - 1] + s[s.count / 2]) / 2))
                }
            }
            return res
        }
        let expMed8RGB = calcExpectedMedian(values)
        let expMed8Px = readCIAsRGBA16(makeSolidRGBA16(w: w, h: h) { _, _ in (expMed8RGB[0], expMed8RGB[1], expMed8RGB[2], 65535) })
        let m2EvenDiff = maxAbsDiff(med8Px, expMed8Px)

        let values5 = Array(values.prefix(5))
        let uniform5 = Array(uniform8.prefix(5))
        let med5CG = Engine.fuse(uniform5, mode: .medianStack)!
        let med5Px = readRGBA16(med5CG)
        let expMed5RGB = calcExpectedMedian(values5)
        let expMed5Px = readCIAsRGBA16(makeSolidRGBA16(w: w, h: h) { _, _ in (expMed5RGB[0], expMed5RGB[1], expMed5RGB[2], 65535) })
        let m2OddDiff = maxAbsDiff(med5Px, expMed5Px)
        check(m2EvenDiff <= 2 && m2OddDiff <= 2, "M2 medianStack matches exact even(N=8)/odd(N=5) 16-bit median (evenDiff=\(m2EvenDiff), oddDiff=\(m2OddDiff))")

        // M3: 移动物体剔除
        let bgR: UInt16 = 13107, bgG: UInt16 = 26214, bgB: UInt16 = 39321
        let moverFrames = (0..<8).map { fi in
            makeSolidRGBA16(w: w, h: h) { x, y in
                if fi == 3 && x >= 24 && x < 32 && y >= 24 && y < 32 {
                    return (65535, 65535, 65535, 65535)
                }
                return (bgR, bgG, bgB, 65535)
            }
        }
        let moverMedCG = Engine.fuse(moverFrames, mode: .medianStack)!
        let moverAvgCG = Engine.fuse(moverFrames, mode: .average)!
        let moverMedPx = readRGBA16(moverMedCG)
        let moverAvgPx = readRGBA16(moverAvgCG)
        let bgPx = readCIAsRGBA16(makeSolidRGBA16(w: w, h: h) { _, _ in (bgR, bgG, bgB, 65535) })
        let moverMedDiff = maxAbsDiff(moverMedPx, bgPx, region: (24, 24, 32, 32, w))
        let avgPatchCenter = Int(moverAvgPx[(28 * w + 28) * 4])
        let bgCenterR = Int(bgPx[(28 * w + 28) * 4])
        check(moverMedDiff <= 2 && avgPatchCenter > bgCenterR + 4000,
              "M3 medianStack eliminates moving white block completely while average leaves ghost (medDiff=\(moverMedDiff), avgGhostDelta=\(avgPatchCenter - bgCenterR))")

        // M4: N=2 退化与 average 一致
        let twoFrames = Array(uniform8.prefix(2))
        let med2Px = readRGBA16(Engine.fuse(twoFrames, mode: .medianStack)!)
        let avg2Px = readRGBA16(Engine.fuse(twoFrames, mode: .average)!)
        let m4Diff = maxAbsDiff(med2Px, avg2Px)
        check(m4Diff <= 2, "M4 medianStack(N=2) matches average(N=2) (maxDiff=\(m4Diff))")

        // M5: 16-bit 精度不降级到 8-bit
        // 8-bit values 39/255 ≈ 10023, 40/255 ≈ 10280; target median 10080 sits strictly between them.
        // Note: CoreImage sRGB buffers round-trip in normalized float; verify exact 16-bit separation vs 8-bit quantization.
        let pLo: UInt16 = 10023, pMid: UInt16 = 10080, pHi: UInt16 = 10280
        let precFrames = [
            makeSolidRGBA16(w: 32, h: 32) { _, _ in (pLo, pLo, pLo, 65535) },
            makeSolidRGBA16(w: 32, h: 32) { _, _ in (pMid, pMid, pMid, 65535) },
            makeSolidRGBA16(w: 32, h: 32) { _, _ in (pHi, pHi, pHi, 65535) },
        ]
        let precMedPx = readRGBA16(Engine.fuse(precFrames, mode: .medianStack)!)
        let precMaxFrames = [
            makeSolidRGBA16(w: 32, h: 32) { _, _ in (pLo, pLo, pLo, 65535) },
            makeSolidRGBA16(w: 32, h: 32) { _, _ in (pMid, pMid, pMid, 65535) },
        ]
        let precMaxPx = readRGBA16(Engine.fuse(precMaxFrames, mode: .maxStack)!)
        let medMidVal = Int(precMedPx[0])
        let maxMidVal = Int(precMaxPx[0])
        check(abs(medMidVal - Int(pMid)) <= 4 && abs(maxMidVal - Int(pMid)) <= 4 && medMidVal != Int(pLo) && medMidVal != Int(pHi),
              "M5 medianStack and maxStack preserve 16-bit precision without 8-bit banding (med=\(medMidVal), max=\(maxMidVal), target=\(pMid))")

        // M6: 对齐透明边过滤（左半幅 frame 0 透明且 RGB=0，有效帧为 40000 / 20000 / 30000）
        let alphaFrames = [
            makeSolidRGBA16(w: w, h: h) { x, _ in x < w / 2 ? (0, 0, 0, 0) : (10000, 10000, 10000, 65535) },
            makeSolidRGBA16(w: w, h: h) { _, _ in (20000, 20000, 20000, 65535) },
            makeSolidRGBA16(w: w, h: h) { _, _ in (30000, 30000, 30000, 65535) },
            makeSolidRGBA16(w: w, h: h) { _, _ in (40000, 40000, 40000, 65535) },
        ]
        let alphaMaxPx = readRGBA16(Engine.fuse(alphaFrames, mode: .maxStack)!)
        let alphaMedPx = readRGBA16(Engine.fuse(alphaFrames, mode: .medianStack)!)
        let expLeftMax = Int(readCIAsRGBA16(makeSolidRGBA16(w: 4, h: 4) { _, _ in (40000, 40000, 40000, 65535) })[0])
        let expLeftMed = Int(readCIAsRGBA16(makeSolidRGBA16(w: 4, h: 4) { _, _ in (30000, 30000, 30000, 65535) })[0])
        let gotLeftMax = Int(alphaMaxPx[(10 * w + 8) * 4])
        let gotLeftMed = Int(alphaMedPx[(10 * w + 8) * 4])
        check(abs(gotLeftMax - expLeftMax) <= 2 && abs(gotLeftMed - expLeftMed) <= 2,
              "M6 maxStack/medianStack ignore transparent aligned borders (leftMax=\(gotLeftMax)/\(expLeftMax), leftMed=\(gotLeftMed)/\(expLeftMed))")

        // M7: 取消与无残留文件
        final class CancelBox: @unchecked Sendable { var flag = false }
        let cancelBox = CancelBox()
        let tallFrames = (0..<4).map { fi in
            let v = UInt16(10000 + fi * 10000)
            return makeSolidRGBA16(w: 64, h: 256) { _, _ in (v, v, v, 65535) }
        }
        let cancelledFuse = Engine.fuse(
            tallFrames,
            mode: .medianStack,
            shouldCancel: { cancelBox.flag },
            onProgress: { p in if p >= 0.45 { cancelBox.flag = true } }
        )
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("phos-merge-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let f1 = tmpDir.appendingPathComponent("DSC001.JPG")
        try Data("a".utf8).write(to: f1)
        var writeCancelled = false
        do {
            _ = try Engine.write16Atomic(maxCG, firstInputURL: f1, mode: .maxStack, inputURLs: [f1], shouldCancel: { true })
        } catch is CancellationError {
            writeCancelled = true
        }
        let leftover = try FileManager.default.contentsOfDirectory(atPath: tmpDir.path).filter { $0 != "DSC001.JPG" }
        check(cancelledFuse == nil && writeCancelled && leftover.isEmpty,
              "M7 cancellation aborts fuse and write16Atomic cleanly with no leftover files")

        // M8: 进度单调递增并收敛到 1.0
        final class ProgBox: @unchecked Sendable {
            private let lock = NSLock()
            private var values: [Double] = []
            func append(_ v: Double) { lock.lock(); values.append(v); lock.unlock() }
            var snapshot: [Double] { lock.lock(); defer { lock.unlock() }; return values }
        }
        let progBox = ProgBox()
        _ = Engine.fuse(tallFrames, mode: .medianStack, onProgress: { progBox.append($0) })
        let progLog = progBox.snapshot
        let mono = progLog.count >= 2
            && zip(progLog, progLog.dropFirst()).allSatisfy { $0 <= $1 }
            && abs((progLog.last ?? 0) - 1.0) < 1e-6
        check(mono, "M8 progress callbacks are monotonic and finish at 1.0 (steps=\(progLog.count))")

        // M9: 文件名后缀与碰撞递增
        let maxURL1 = Engine.resolveUniqueMergeOutputURL(firstInputURL: f1, mode: .maxStack, inputURLs: [f1])
        let medURL1 = Engine.resolveUniqueMergeOutputURL(firstInputURL: f1, mode: .medianStack, inputURLs: [f1])
        try Data("existing".utf8).write(to: maxURL1)
        let maxURL2 = Engine.resolveUniqueMergeOutputURL(firstInputURL: f1, mode: .maxStack, inputURLs: [f1])
        try Data("{}".utf8).write(to: medURL1.appendingPathExtension("rawforge.json"))
        let medURL2 = Engine.resolveUniqueMergeOutputURL(firstInputURL: f1, mode: .medianStack, inputURLs: [f1])
        check(MergeMode.maxStack.outputFileSuffix == "_星轨"
              && MergeMode.medianStack.outputFileSuffix == "_中位"
              && maxURL1.lastPathComponent == "DSC001_星轨.tif"
              && maxURL2.lastPathComponent == "DSC001_星轨_2.tif"
              && medURL1.lastPathComponent == "DSC001_中位.tif"
              && medURL2.lastPathComponent == "DSC001_中位_2.tif",
              "M9 unique output filenames use _星轨/_中位 and avoid file or sidecar collisions")

        // M10: 帧数上限与 UI canStart 校验
        check(MergeLimits.maxFrames(for: .medianStack) == 64
              && MergeLimits.maxFrames(for: .maxStack) == nil
              && MergeInputModel.canStart(urlCount: 64, mode: .medianStack, jobRunning: false)
              && !MergeInputModel.canStart(urlCount: 65, mode: .medianStack, jobRunning: false)
              && MergeInputModel.canStart(urlCount: 100, mode: .maxStack, jobRunning: false)
              && !MergeInputModel.canStart(urlCount: 1, mode: .maxStack, jobRunning: false),
              "M10 MergeLimits enforces medianStack <= 64 frames while leaving maxStack unbounded")

        // M11: 大图平移对齐缩放方向回归（验证 proxy->full 按 1/ps 放大而非 ps 倍反向）
        let bw = 2000, bh = 1500
        func makeShiftFrame(dx: Int, dy: Int) -> CIImage {
            var buf = [UInt8](repeating: 24, count: bw * bh * 4)
            for y in 0..<bh {
                for x in 0..<bw {
                    let sx = x - dx
                    let sy = y - dy
                    let o = (y * bw + x) * 4
                    let gx = sx / 40
                    let gy = sy / 40
                    let checker = ((gx + gy) & 1) == 0
                    var r = UInt8(min(255, max(0, 35 + (sx * 110) / bw)))
                    var g = UInt8(min(255, max(0, 30 + (sy * 120) / bh)))
                    var b = UInt8(checker ? 140 : 60)
                    if sx >= 420 && sx < 940 && sy >= 320 && sy < 740 {
                        r = UInt8(210 - (sx - 420) / 8)
                        g = UInt8(160 + (sy - 320) / 8)
                        b = UInt8(((sx / 24) + (sy / 24)) & 1 == 0 ? 40 : 200)
                    } else if sx >= 1180 && sx < 1560 && sy >= 680 && sy < 1160 {
                        r = UInt8(((sx / 18) ^ (sy / 18)) & 1 == 0 ? 240 : 80)
                        g = 70
                        b = UInt8(min(255, 90 + (sy - 680) / 4))
                    }
                    buf[o] = r; buf[o + 1] = g; buf[o + 2] = b; buf[o + 3] = 255
                }
            }
            return CIImage(bitmapData: Data(buf), bytesPerRow: bw * 4,
                           size: CGSize(width: bw, height: bh), format: .RGBA8, colorSpace: Engine.srgb)
        }
        let refBig = makeShiftFrame(dx: 0, dy: 0)
        let shiftedBig = makeShiftFrame(dx: 32, dy: 16)
        let alignOutcome = Engine.alignFramesDetailed([refBig, shiftedBig], method: .translation, threshold: 0.7)
        var fullAlignedMAE = 999.0
        if alignOutcome.frames.count == 2 {
            let roi = CGRect(x: 450, y: 350, width: 400, height: 300)
            var aBuf = [UInt8](repeating: 0, count: 400 * 300 * 4)
            var bBuf = [UInt8](repeating: 0, count: 400 * 300 * 4)
            Engine.ctx.render(refBig.cropped(to: roi), toBitmap: &aBuf, rowBytes: 400 * 4, bounds: roi, format: .RGBA8, colorSpace: Engine.srgb)
            Engine.ctx.render(alignOutcome.frames[1].cropped(to: roi), toBitmap: &bBuf, rowBytes: 400 * 4, bounds: roi, format: .RGBA8, colorSpace: Engine.srgb)
            var errSum = 0.0
            for i in 0..<(400 * 300) {
                let o = i * 4
                errSum += Double(abs(Int(aBuf[o]) - Int(bBuf[o])) + abs(Int(aBuf[o + 1]) - Int(bBuf[o + 1])) + abs(Int(aBuf[o + 2]) - Int(bBuf[o + 2]))) / 3.0
            }
            fullAlignedMAE = errSum / Double(400 * 300)
        }
        check(alignOutcome.frames.count == 2 && !alignOutcome.scores.isEmpty && alignOutcome.scores[0] >= 0.90 && fullAlignedMAE < 8.0,
              String(format: "M11 large-frame translation alignment recovers true full-res offset (kept=%d, score=%.3f, mae=%.2f)",
                     alignOutcome.frames.count, alignOutcome.scores.first ?? -1, fullAlignedMAE))

        print("MergeStackTest complete: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }
}
