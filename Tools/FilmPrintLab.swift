import Foundation
import CoreImage
import CoreGraphics
import ImageIO
import AppKit
import simd

@main
struct FilmPrintLab {
    static var failures = 0

    static func check(_ cond: Bool, _ msg: String) {
        if cond {
            print("  ✓ \(msg)")
        } else {
            print("  ✗ \(msg)")
            failures += 1
        }
    }

    static func section(_ title: String) {
        print("\n== \(title) ==")
    }

    static func makeFloatImage(width: Int, height: Int, pixel: (Int, Int) -> [Float]) -> CIImage {
        var buf = [Float](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let c = pixel(x, y)
                let idx = (y * width + x) * 4
                buf[idx] = c[0]
                buf[idx + 1] = c[1]
                buf[idx + 2] = c[2]
                buf[idx + 3] = 1
            }
        }
        let data = buf.withUnsafeBytes { Data($0) }
        return CIImage(
            bitmapData: data,
            bytesPerRow: width * 16,
            size: CGSize(width: width, height: height),
            format: .RGBAf,
            colorSpace: Engine.workingColorSpace
        )
    }

    static func samplePixel(_ img: CIImage, x: Int, y: Int) -> SIMD4<Float> {
        var px = [Float](repeating: 0, count: 4)
        Engine.ctx.render(
            img,
            toBitmap: &px,
            rowBytes: 16,
            bounds: CGRect(x: x, y: y, width: 1, height: 1),
            format: .RGBAf,
            colorSpace: Engine.workingColorSpace
        )
        return SIMD4<Float>(px[0], px[1], px[2], px[3])
    }

    static func renderFloats(_ img: CIImage, width: Int, height: Int) -> [Float] {
        var buf = [Float](repeating: 0, count: width * height * 4)
        Engine.ctx.render(
            img,
            toBitmap: &buf,
            rowBytes: width * 16,
            bounds: CGRect(x: 0, y: 0, width: width, height: height),
            format: .RGBAf,
            colorSpace: Engine.workingColorSpace
        )
        return buf
    }

    static func runNumericalTests() {
        section("1. Metal 管线编译与自检")
        check(MetalEngine.shared.compileError == nil, "Metal 着色器安全数学模式编译零错误")
        check(MetalEngine.allKernelNames().count == 26 && MetalEngine.shared.selfTestAllPipelines(),
              "全部 26 条 Metal 计算管线就绪")

        section("2. strength == 0 恒等透传")
        do {
            let src = makeFloatImage(width: 32, height: 32) { x, y in
                [Float(x) / 31.0 * 1.4, Float(y) / 31.0 * 0.9, 0.25]
            }
            let out = MetalFilmPrintKernel.apply(src, profile: .cinePrint, strength: 0.0)
            let a = renderFloats(src, width: 32, height: 32)
            let b = renderFloats(out, width: 32, height: 32)
            let maxDiff = zip(a, b).map { abs($0 - $1) }.max() ?? 999
            check(maxDiff < 1e-5, "strength=0 最大像素误差 \(String(format: "%.7f", maxDiff)) (< 1e-5)")
        }

        section("3. 中性灰零偏色不变性")
        do {
            let gray = makeFloatImage(width: 32, height: 32) { _, _ in [0.18, 0.18, 0.18] }
            var prof = FilmPrintProfile.neutral
            prof.dirAmount = 0.40
            prof.dirEdgeAmount = 0.25
            prof.subtractiveSat = 0.30
            prof.insetAmount = 0.35
            prof.outsetRetention = 0.75
            let out = MetalFilmPrintKernel.apply(gray, profile: prof, strength: 1.0)
            let px = samplePixel(out, x: 16, y: 16)
            let spread = max(px.x, max(px.y, px.z)) - min(px.x, min(px.y, px.z))
            let midErr = abs(px.x - 0.18)
            check(px.x.isFinite && px.y.isFinite && px.z.isFinite && spread < 0.002 && midErr < 0.005,
                  "中性灰 (0.18) 经 DIR/减色/Inset 后 RGB=(\(String(format: "%.4f,%.4f,%.4f", px.x, px.y, px.z))), 偏色=\(String(format: "%.5f", spread))")
        }

        section("4. >1.0 线性 HDR 高光阶调保留与单调性")
        do {
            let hdr = makeFloatImage(width: 96, height: 32) { x, _ in
                let v: Float = x < 32 ? 1.5 : (x < 64 ? 3.5 : 7.0)
                return [v, v, v]
            }
            for prof in [FilmPrintProfile.naturalNegative, .cinePrint] {
                let out = MetalFilmPrintKernel.apply(hdr, profile: prof, strength: 1.0)
                let p1 = samplePixel(out, x: 16, y: 16)
                let p2 = samplePixel(out, x: 48, y: 16)
                let p3 = samplePixel(out, x: 80, y: 16)
                let finite = [p1, p2, p3].allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }
                let mono = p2.y > p1.y + 0.002 && p3.y > p2.y + 0.001
                check(finite && mono,
                      "\(prof.name) 超白高光 [1.5, 3.5, 7.0] -> G=[\(String(format: "%.4f, %.4f, %.4f", p1.y, p2.y, p3.y))] 严格递增且不死白")
            }
        }

        section("5. DIR 空间邻接边缘微反差效应")
        do {
            let stepImg = makeFloatImage(width: 96, height: 32) { x, _ in
                x < 48 ? [0.05, 0.05, 0.05] : [0.85, 0.85, 0.85]
            }
            var baseP = FilmPrintProfile.neutral
            baseP.dirSigmaPx = 2.5
            var edgeP = baseP
            edgeP.dirEdgeAmount = 0.35

            let outBase = MetalFilmPrintKernel.apply(stepImg, profile: baseP, strength: 1.0)
            let outEdge = MetalFilmPrintKernel.apply(stepImg, profile: edgeP, strength: 1.0)

            let darkEdgeBase = samplePixel(outBase, x: 47, y: 16).y
            let darkEdgeAdj = samplePixel(outEdge, x: 47, y: 16).y
            let brightEdgeBase = samplePixel(outBase, x: 48, y: 16).y
            let brightEdgeAdj = samplePixel(outEdge, x: 48, y: 16).y
            let farBrightBase = samplePixel(outBase, x: 88, y: 16).y
            let farBrightAdj = samplePixel(outEdge, x: 88, y: 16).y

            check(brightEdgeAdj > brightEdgeBase + 0.01 && darkEdgeAdj < darkEdgeBase - 0.004 && abs(farBrightAdj - farBrightBase) < 0.002,
                  "亮侧边界抬升(\(String(format: "%.4f->%.4f", brightEdgeBase, brightEdgeAdj))), 暗侧微压(\(String(format: "%.4f->%.4f", darkEdgeBase, darkEdgeAdj))), 远端平台不变(\(String(format: "%.4f->%.4f", farBrightBase, farBrightAdj)))")
        }

        section("6. Pre-flash 相纸预闪暗部提亮不污染亮部")
        do {
            let ramp = makeFloatImage(width: 64, height: 32) { x, _ in
                x < 32 ? [0.001, 0.001, 0.001] : [0.65, 0.65, 0.65]
            }
            var pf = FilmPrintProfile.neutral
            pf.preFlashLinear = SIMD3(0.005, 0.007, 0.009)
            let out = MetalFilmPrintKernel.apply(ramp, profile: pf, strength: 1.0)
            let dark = samplePixel(out, x: 16, y: 16)
            let mid = samplePixel(out, x: 48, y: 16)
            let darkLiftB = dark.z - 0.001
            let midShift = max(abs(mid.x - 0.65), max(abs(mid.y - 0.65), abs(mid.z - 0.65)))
            check(darkLiftB > 0.003 && dark.z > dark.x && midShift < 0.02,
                  "黑场 B 通道抬升 +\(String(format: "%.4f", darkLiftB)) 且带冷色调性，亮部 0.65 漂移 \(String(format: "%.4f", midShift)) (< 0.02)")
        }

        section("7. OKLCH 保色相色域压缩（超 sRGB 线性色）")
        do {
            let wideRed = makeFloatImage(width: 32, height: 32) { _, _ in [1.4, 0.05, 0.02] }
            let baseLCH = MetalOKLCHColorKernel.linearSRGBToOKLCH([pow(1.0, 1/2.4), pow(0.05, 1/2.4), pow(0.02, 1/2.4)])
            _ = baseLCH // silence unused if needed
            func okLabFromLin(_ c: SIMD3<Float>) -> (L: Double, C: Double, h: Double) {
                let l = 0.4122214708 * Double(max(c.x, 0)) + 0.5363325363 * Double(max(c.y, 0)) + 0.0514459929 * Double(max(c.z, 0))
                let m = 0.2119034982 * Double(max(c.x, 0)) + 0.6806995451 * Double(max(c.y, 0)) + 0.1073969566 * Double(max(c.z, 0))
                let s = 0.0883024619 * Double(max(c.x, 0)) + 0.2817188376 * Double(max(c.y, 0)) + 0.6299787005 * Double(max(c.z, 0))
                let l_ = cbrt(l), m_ = cbrt(m), s_ = cbrt(s)
                let L = 0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_
                let a = 1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_
                let b = 0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_
                return (L, hypot(a, b), atan2(b, a))
            }
            var gc = FilmPrintProfile.neutral
            gc.gamutCompress = 1.0
            gc.outputLumaKnee = 0.90
            let outRed = MetalFilmPrintKernel.apply(wideRed, profile: gc, strength: 1.0)
            let pxRed = samplePixel(outRed, x: 16, y: 16)
            let inLCH = okLabFromLin(SIMD3(1.4, 0.05, 0.02))
            let outLCH = okLabFromLin(SIMD3(pxRed.x, pxRed.y, pxRed.z))
            var dh = abs(outLCH.h - inLCH.h) * 180.0 / .pi
            if dh > 180 { dh = 360 - dh }
            let inBounds = [pxRed.x, pxRed.y, pxRed.z].allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1.0001 }
            check(inBounds && dh < 4.0,
                  "超界纯红 [1.4,0.05,0.02] -> (\(String(format: "%.3f,%.3f,%.3f", pxRed.x, pxRed.y, pxRed.z))), 色相角漂移 \(String(format: "%.2f°", dh)) (< 4°)")

            // Display P3 纯绿测试
            let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
            let p3Green = CIImage(color: CIColor(red: 0, green: 1, blue: 0, colorSpace: p3)!)
                .cropped(to: CGRect(x: 0, y: 0, width: 32, height: 32))
            let outGreen = MetalFilmPrintKernel.apply(p3Green, profile: gc, strength: 1.0)
            let pxG = samplePixel(outGreen, x: 16, y: 16)
            let gInBounds = [pxG.x, pxG.y, pxG.z].allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1.0001 }
            check(gInBounds && pxG.y > pxG.x && pxG.y > pxG.z,
                  "Display P3 纯绿压缩至 sRGB 安全域 (\(String(format: "%.3f,%.3f,%.3f", pxG.x, pxG.y, pxG.z)))")
        }

        section("8. GPU 1600px 渲染耗时实测")
        do {
            let lakesideURL = URL(fileURLWithPath: "/Users/yangxiaoying/Desktop/Phos资料/LightByChoiceDemo/Resources/Photos/Lakeside.jpg")
            if let decoded = Engine.decode(lakesideURL) {
                let scale = min(1.0, 1600.0 / max(decoded.extent.width, decoded.extent.height))
                let proxy = decoded.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                let ext = proxy.extent
                // 预热
                let warm = MetalFilmPrintKernel.apply(proxy, profile: .cinePrint, strength: 1.0, refScale: scale)
                _ = Engine.ctx.createCGImage(warm, from: ext, format: .RGBA8, colorSpace: Engine.srgb)

                var timesMs: [Double] = []
                for _ in 0..<5 {
                    let t0 = CFAbsoluteTimeGetCurrent()
                    let rendered = MetalFilmPrintKernel.apply(proxy, profile: .cinePrint, strength: 1.0, refScale: scale)
                    _ = Engine.ctx.createCGImage(rendered, from: ext, format: .RGBA8, colorSpace: Engine.srgb)
                    timesMs.append((CFAbsoluteTimeGetCurrent() - t0) * 1000.0)
                }
                let avg = timesMs.reduce(0, +) / Double(timesMs.count)
                print("  INFO: 1600px FilmPrint (.cinePrint, 含 DIR 2-pass blur + OKLCH) 平均耗时 = \(String(format: "%.2f", avg)) ms")
                check(avg < 500.0, "1600px 端到端渲染耗时 < 500 ms (\(String(format: "%.2f", avg)) ms)")
            } else {
                print("  SKIP: 找不到 Lakeside.jpg，跳过性能实测")
            }
        }

        section("9. Engine.render 集成、旧副档兼容与 LUT 高光宽容度保护")
        do {
            // 9a. 旧 JSON 宽容解码默认关闭 FilmPrint、开启高光保护
            let legacy = #"{"exposure":0.25,"clutName":"test.cube"}"#.data(using: .utf8)!
            let decoded = try! JSONDecoder().decode(EditParams.self, from: legacy)
            check(decoded.filmPrintPreset == .none && decoded.filmPrintStrength == 1.0 && decoded.clutHighlightProtect == true,
                  "旧副档 JSON 解码兼容：filmPrintPreset=.none, clutHighlightProtect=true")

            // 9b. Pre-LUT Shaper 在 <=0.78 精确恒等，在 >1.0 严格压缩进 (0.78, 1.0) 且保持单调递增
            let shaperSrc = makeFloatImage(width: 96, height: 16) { x, _ in
                if x < 24 { return [0.40, 0.40, 0.40] }
                if x < 48 { return [1.40, 1.40, 1.40] }
                if x < 72 { return [3.20, 3.20, 3.20] }
                return [6.00, 6.00, 6.00]
            }
            let shaped = MetalPreLUTShaperKernel.apply(shaperSrc)
            let p0 = samplePixel(shaped, x: 12, y: 8)
            let p1 = samplePixel(shaped, x: 36, y: 8)
            let p2 = samplePixel(shaped, x: 60, y: 8)
            let p3 = samplePixel(shaped, x: 84, y: 8)
            check(abs(p0.x - 0.40) < 1e-4 && p1.x > 0.78 && p2.x > p1.x + 0.005 && p3.x > p2.x + 0.001 && p3.x < 1.0,
                  "Pre-LUT Shaper: 0.40 恒等(\(String(format: "%.4f", p0.x)))，[1.4,3.2,6.0] -> [\(String(format: "%.4f,%.4f,%.4f", p1.x, p2.x, p3.x))] 严格递增且 <1.0")

            // 9c. Engine.render 集成 FilmPrintPreset + 微调参数实际生效
            let patch = makeFloatImage(width: 32, height: 32) { _, _ in [0.22, 0.16, 0.12] }
            var ep = EditParams()
            ep.filmPrintPreset = .cinePrint
            ep.filmPrintStrength = 1.0
            ep.filmPrintWarmth = 50
            ep.filmPrintDIR = 40
            ep.filmPrintPreFlash = 25
            let outEngine = Engine.render(patch, ep)
            let pxBase = samplePixel(patch, x: 16, y: 16)
            let pxOut = samplePixel(outEngine, x: 16, y: 16)
            check(pxOut.x.isFinite && abs(pxOut.x - pxBase.x) + abs(pxOut.z - pxBase.z) > 0.015,
                  "Engine.render 正常执行 FilmPrintPreset (.cinePrint + 微调)，输出 RGB=(\(String(format: "%.3f,%.3f,%.3f", pxOut.x, pxOut.y, pxOut.z)))")
        }
    }

    // MARK: - 实拍对比联系表绘制
    static func cropAspect(_ img: CIImage, targetSize: CGSize) -> CIImage {
        let e = img.extent
        let tr = targetSize.width / targetSize.height
        let sr = e.width / max(e.height, 1)
        let cropped: CIImage
        if sr > tr {
            let nw = e.height * tr
            let x0 = e.minX + (e.width - nw) * 0.5
            cropped = img.cropped(to: CGRect(x: x0, y: e.minY, width: nw, height: e.height))
        } else {
            let nh = e.width / tr
            let y0 = e.minY + (e.height - nh) * 0.5
            cropped = img.cropped(to: CGRect(x: e.minX, y: y0, width: e.width, height: nh))
        }
        let sx = targetSize.width / cropped.extent.width
        let sy = targetSize.height / cropped.extent.height
        return cropped
            .transformed(by: CGAffineTransform(translationX: -cropped.extent.minX, y: -cropped.extent.minY))
            .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
            .cropped(to: CGRect(origin: .zero, size: targetSize))
    }

    static func renderSRGB(_ img: CIImage) -> CGImage? {
        Engine.ctx.createCGImage(img, from: img.extent, format: .RGBA8, colorSpace: Engine.srgb)
    }

    static func applyLUTTile(_ src: CIImage, clutName: String, strength: Double = 1.0, highlightProtect: Bool = true) -> CIImage {
        guard !clutName.isEmpty, let f = CLUTLibrary.shared.cubeFilter(name: clutName, strength: strength) else {
            return src
        }
        let shaped = highlightProtect ? MetalPreLUTShaperKernel.apply(src) : src
        f.setValue(shaped.applyingFilter("CILinearToSRGBToneCurve"), forKey: kCIInputImageKey)
        if let o = f.outputImage {
            return o.applyingFilter("CISRGBToneCurveToLinear")
        }
        return src
    }

    struct TileItem {
        let tagColor: NSColor
        let title: String
        let subtitle: String
        let cgImage: CGImage
    }

    static func saveContactSheet(
        headerTitle: String,
        headerSub: String,
        sections: [(cols: Int, tiles: [TileItem])],
        tileSize: CGSize,
        outURL: URL
    ) throws {
        let pad: CGFloat = 18
        let headerH: CGFloat = 82
        let labelH: CGFloat = 46
        let maxCols = sections.map(\.cols).max() ?? 4
        let canvasW = pad + CGFloat(maxCols) * (tileSize.width + pad)

        var totalRows = 0
        for s in sections {
            totalRows += (s.tiles.count + s.cols - 1) / s.cols
        }
        let sectionGap: CGFloat = CGFloat(max(0, sections.count - 1)) * 12
        let canvasH = headerH + pad + CGFloat(totalRows) * (tileSize.height + labelH + pad) + sectionGap

        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(canvasW),
            pixelsHigh: Int(canvasH),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let cg = NSGraphicsContext.current!.cgContext

        // 浅灰底背景，便于观察暗部与高光对比
        cg.setFillColor(NSColor(calibratedRed: 0.965, green: 0.965, blue: 0.972, alpha: 1).cgColor)
        cg.fill(CGRect(x: 0, y: 0, width: canvasW, height: canvasH))

        func drawText(_ str: String, x: CGFloat, yTop: CGFloat, size: CGFloat, bold: Bool, color: NSColor) {
            let font = bold ? NSFont.systemFont(ofSize: size, weight: .semibold) : NSFont.systemFont(ofSize: size, weight: .regular)
            let attr = NSAttributedString(string: str, attributes: [.font: font, .foregroundColor: color])
            let line = CTLineCreateWithAttributedString(attr)
            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
            cg.textMatrix = .identity
            cg.textPosition = CGPoint(x: x, y: canvasH - yTop - ascent)
            CTLineDraw(line, cg)
        }

        drawText(headerTitle, x: pad + 2, yTop: 14, size: 26, bold: true, color: NSColor(calibratedWhite: 0.10, alpha: 1))
        drawText(headerSub, x: pad + 2, yTop: 50, size: 14, bold: false, color: NSColor(calibratedWhite: 0.38, alpha: 1))

        var curYTop = headerH + pad
        for (secIdx, sec) in sections.enumerated() {
            let rows = (sec.tiles.count + sec.cols - 1) / sec.cols
            for (idx, tile) in sec.tiles.enumerated() {
                let r = idx / sec.cols
                let c = idx % sec.cols
                let x = pad + CGFloat(c) * (tileSize.width + pad)
                let tileTop = curYTop + CGFloat(r) * (tileSize.height + labelH + pad)
                let rect = CGRect(x: x, y: canvasH - tileTop - tileSize.height, width: tileSize.width, height: tileSize.height)
                cg.draw(tile.cgImage, in: rect)

                drawText(tile.title, x: x + 2, yTop: tileTop + tileSize.height + 5, size: 15, bold: true, color: tile.tagColor)
                drawText(tile.subtitle, x: x + 2, yTop: tileTop + tileSize.height + 26, size: 12.5, bold: false,
                         color: NSColor(calibratedWhite: 0.42, alpha: 1))
            }
            curYTop += CGFloat(rows) * (tileSize.height + labelH + pad)
            if secIdx < sections.count - 1 { curYTop += 12 }
        }

        NSGraphicsContext.restoreGraphicsState()
        guard let jpg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.93]) else {
            throw NSError(domain: "FilmPrintLab", code: 10, userInfo: [NSLocalizedDescriptionKey: "JPEG 编码失败"])
        }
        try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try jpg.write(to: outURL)
        print("  Saved: \(outURL.path) (\(Int(canvasW))x\(Int(canvasH)))")
    }

    static func buildEightCompareTiles(base: CIImage, refScale: CGFloat) -> [TileItem] {
        let grayCol = NSColor(calibratedWhite: 0.25, alpha: 1)
        let lutCol = NSColor(calibratedRed: 0.08, green: 0.45, blue: 0.42, alpha: 1)
        let protoCol = NSColor(calibratedRed: 0.14, green: 0.30, blue: 0.68, alpha: 1)
        let comboCol = NSColor(calibratedRed: 0.56, green: 0.24, blue: 0.16, alpha: 1)

        let portraName = "常用推荐/Kodak Portra 400 2.png"
        let cine2383Name = "03_电影感与印片/Kodak 2383 D65 (sRGB适配).cube"

        let origCG = renderSRGB(base)!
        let lutPortra = renderSRGB(applyLUTTile(base, clutName: portraName)) ?? origCG
        let lut2383 = renderSRGB(applyLUTTile(base, clutName: cine2383Name)) ?? origCG

        let fpNeg = renderSRGB(MetalFilmPrintKernel.apply(base, profile: .naturalNegative, strength: 1.0, refScale: refScale)) ?? origCG
        let fpCine = renderSRGB(MetalFilmPrintKernel.apply(base, profile: .cinePrint, strength: 1.0, refScale: refScale)) ?? origCG
        let fpSlide = renderSRGB(MetalFilmPrintKernel.apply(base, profile: .slideVivid, strength: 1.0, refScale: refScale)) ?? origCG
        let fpPastel = renderSRGB(MetalFilmPrintKernel.apply(base, profile: .pastelAiry, strength: 1.0, refScale: refScale)) ?? origCG

        var cineFull = MetalFilmPrintKernel.apply(base, profile: .cinePrint, strength: 1.0, refScale: refScale)
        var fxParams = EditParams()
        fxParams.grain = 24
        fxParams.grainSize = 0.55
        fxParams.grainRoughness = 0.55
        fxParams.halation = 28
        fxParams.halationThreshold = 62
        fxParams.halationRadius = 0.32
        cineFull = Engine.render(cineFull, fxParams)
        let fpCineCombo = renderSRGB(cineFull) ?? fpCine

        return [
            TileItem(tagColor: grayCol, title: "01 原图（基准）", subtitle: "未经 LUT 与显影处理", cgImage: origCG),
            TileItem(tagColor: lutCol, title: "02 现有LUT: Portra 400", subtitle: "RawTherapee sRGB HaldCLUT", cgImage: lutPortra),
            TileItem(tagColor: lutCol, title: "03 现有LUT: Kodak 2383", subtitle: "imnz730 sRGB适配 33³ cube", cgImage: lut2383),
            TileItem(tagColor: protoCol, title: "04 原型: 日常人像负片", subtitle: "柔肩肤色 + DIR抑色 + 轻预闪", cgImage: fpNeg),
            TileItem(tagColor: protoCol, title: "05 原型: 电影印片", subtitle: "冷暗部预闪 + 暖高光 + 减色密度", cgImage: fpCine),
            TileItem(tagColor: protoCol, title: "06 原型: 反转正片", subtitle: "高反差零预闪 + OKLCH防爆色", cgImage: fpSlide),
            TileItem(tagColor: protoCol, title: "07 原型: 柔调日系", subtitle: "高调柔肩 + 低对比淡青暗部", cgImage: fpPastel),
            TileItem(tagColor: comboCol, title: "08 原型: 电影印片 + 暗房质感", subtitle: "叠加 Phos 原生银盐颗粒与红光晕", cgImage: fpCineCombo),
        ]
    }

    static func buildOverexposureTiles(base: CIImage, refScale: CGFloat) -> [TileItem] {
        let grayCol = NSColor(calibratedWhite: 0.25, alpha: 1)
        let lutCol = NSColor(calibratedRed: 0.72, green: 0.25, blue: 0.16, alpha: 1)
        let protoCol = NSColor(calibratedRed: 0.14, green: 0.30, blue: 0.68, alpha: 1)

        // 线性曝光 +1.4 EV（保留 >1.0 线性能量，模拟 RAW 过曝逆光）
        let pushed = base.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: NSNumber(value: 1.4)])
        let pushedOrig = renderSRGB(pushed)!
        let pushed2383Raw = renderSRGB(applyLUTTile(pushed, clutName: "03_电影感与印片/Kodak 2383 D65 (sRGB适配).cube", highlightProtect: false)) ?? pushedOrig
        let pushed2383Prot = renderSRGB(applyLUTTile(pushed, clutName: "03_电影感与印片/Kodak 2383 D65 (sRGB适配).cube", highlightProtect: true)) ?? pushedOrig
        let fpNeg = renderSRGB(MetalFilmPrintKernel.apply(pushed, profile: .naturalNegative, strength: 1.0, refScale: refScale)) ?? pushedOrig
        let fpCine = renderSRGB(MetalFilmPrintKernel.apply(pushed, profile: .cinePrint, strength: 1.0, refScale: refScale)) ?? pushedOrig
        let fpSlide = renderSRGB(MetalFilmPrintKernel.apply(pushed, profile: .slideVivid, strength: 1.0, refScale: refScale)) ?? pushedOrig

        return [
            TileItem(tagColor: grayCol, title: "01 直出 (+1.4 EV 过曝)", subtitle: "直接进 sRGB 会裁剪高光", cgImage: pushedOrig),
            TileItem(tagColor: lutCol, title: "02 2383 LUT (未开高光保护)", subtitle: "超 1.0 区域截断，高光死白偏色", cgImage: pushed2383Raw),
            TileItem(tagColor: protoCol, title: "03 2383 LUT (开高光保护)", subtitle: "Pre-LUT Shaper 平滑保住云/肤色", cgImage: pushed2383Prot),
            TileItem(tagColor: protoCol, title: "04 原型: 日常负片", subtitle: "线性宽容度肩部 + OKLCH 滚降保留层次", cgImage: fpNeg),
            TileItem(tagColor: protoCol, title: "05 原型: 电影印片", subtitle: "强高光压而不灰，保留云/肤色过渡", cgImage: fpCine),
            TileItem(tagColor: protoCol, title: "06 原型: 反转正片", subtitle: "扎实反差下依然兜住过曝高光", cgImage: fpSlide),
        ]
    }

    static func renderSampleSheets(outDir: URL) throws {
        section("生成实拍对比联系表 -> \(outDir.path)")
        let lakesideURL = URL(fileURLWithPath: "/Users/yangxiaoying/Desktop/Phos资料/LightByChoiceDemo/Resources/Photos/Lakeside.jpg")
        let mountainURL = URL(fileURLWithPath: "/Users/yangxiaoying/Desktop/Phos资料/LightByChoiceDemo/Resources/Photos/MountainLight.jpg")
        let portraitURL = URL(fileURLWithPath: "/Users/yangxiaoying/Desktop/Phos资料/outputs/Phos-Visible-Rerun-20261112/review/评审A/图片/226-P040-A.jpg")

        let landscapeSize = CGSize(width: 480, height: 320)
        let portraitSize = CGSize(width: 520, height: 348)

        guard let lakeside = Engine.decode(lakesideURL),
              let mountain = Engine.decode(mountainURL),
              let p040Full = Engine.decode(portraitURL) else {
            throw NSError(domain: "FilmPrintLab", code: 20, userInfo: [NSLocalizedDescriptionKey: "测试样张加载失败"])
        }

        let lsBase = cropAspect(lakeside, targetSize: landscapeSize)
        let mtBase = cropAspect(mountain, targetSize: landscapeSize)

        let hFull = p040Full.extent.height
        let p040CropRect = CGRect(x: 1054, y: hFull - 918, width: 1043, height: 697)
        let p040Ref = p040Full.cropped(to: p040CropRect)
        let ptBase = cropAspect(p040Ref, targetSize: portraitSize)

        let refScaleL: CGFloat = 0.65
        let refScaleP: CGFloat = 0.70

        try saveContactSheet(
            headerTitle: "Phos MetalFilmPrintKernel 原型对比 — 风景样张（Lakeside & MountainLight）",
            headerSub: "蓝字=MIT 净室物理显影原型（场景宽容度+非对称对数曲线+DIR抑色+放大机预闪+OKLCH压缩）｜ 青绿=现有 .cube/HALD LUT",
            sections: [
                (cols: 4, tiles: buildEightCompareTiles(base: lsBase, refScale: refScaleL)),
                (cols: 4, tiles: buildEightCompareTiles(base: mtBase, refScale: refScaleL)),
            ],
            tileSize: landscapeSize,
            outURL: outDir.appendingPathComponent("FilmPrint原型对比-风景-20261128.jpg")
        )

        try saveContactSheet(
            headerTitle: "Phos MetalFilmPrintKernel 原型对比 — 人像逆光肤色（P040 Reference）",
            headerSub: "重点对比：逆光肤色通透度、发丝暗部 pre-flash 层次、亮部皮肤肩部柔化与高纯色收敛",
            sections: [
                (cols: 4, tiles: buildEightCompareTiles(base: ptBase, refScale: refScaleP)),
            ],
            tileSize: portraitSize,
            outURL: outDir.appendingPathComponent("FilmPrint原型对比-人像-20261128.jpg")
        )

        try saveContactSheet(
            headerTitle: "Phos MetalFilmPrintKernel 原型对比 — +1.4 EV 高光抗过曝（线性宽容度 vs sRGB LUT 截断）",
            headerSub: "统一线性推高 +1.4 EV：对比现有 sRGB .cube 截断发死 vs 原型线性软压肩 + OKLCH 保色相压缩",
            sections: [
                (cols: 3, tiles: buildOverexposureTiles(base: lsBase, refScale: refScaleL)),
                (cols: 3, tiles: buildOverexposureTiles(base: ptBase, refScale: refScaleP)),
            ],
            tileSize: CGSize(width: 520, height: 348),
            outURL: outDir.appendingPathComponent("FilmPrint原型对比-高光抗过曝-20261128.jpg")
        )
    }

    static func main() throws {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.first == "render-samples" {
            let outPath = args.count > 1 ? args[1] : "/Users/yangxiaoying/Desktop/Phos资料/outputs"
            try renderSampleSheets(outURLDir: URL(fileURLWithPath: outPath))
            exit(0)
        } else if args.first == "test-and-render" {
            runNumericalTests()
            if failures != 0 {
                print("\n----------------------------------------------\n失败 \(failures) 项 ✗")
                exit(1)
            }
            let outPath = args.count > 1 ? args[1] : "/Users/yangxiaoying/Desktop/Phos资料/outputs"
            try renderSampleSheets(outURLDir: URL(fileURLWithPath: outPath))
            print("\n----------------------------------------------\n全部通过并已输出联系表 ✓")
            exit(0)
        } else {
            runNumericalTests()
            print("\n----------------------------------------------")
            if failures == 0 {
                print("全部通过 ✓")
                exit(0)
            } else {
                print("失败 \(failures) 项 ✗")
                exit(1)
            }
        }
    }

    static func renderSampleSheets(outURLDir: URL) throws {
        try renderSampleSheets(outDir: outURLDir)
    }
}
