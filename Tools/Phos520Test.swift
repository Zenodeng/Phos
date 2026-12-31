import AppKit
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

@main @MainActor
struct Phos520Test {
    static var passed = 0
    static var failed = 0

    static func check(_ condition: Bool, _ message: String) {
        if condition {
            passed += 1
            print("PASS \(message)")
        } else {
            failed += 1
            print("FAIL \(message)")
        }
        fflush(stdout)
    }

    static func wait(_ message: String, timeout: TimeInterval = 30, _ condition: () -> Bool) async throws {
        let start = Date()
        while !condition() {
            if Date().timeIntervalSince(start) > timeout {
                throw NSError(domain: "Phos520Test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Timeout: \(message)"])
            }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    /// 生成带真实 EXIF / TIFF / GPS 的合成源图
    static func writeFixtureJPEGWithMetadata(to url: URL, width: Int, height: Int, bright: Bool,
                                             lens: String = "FE 35mm F1.4 GM") throws {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            fatalError("CGContext failed")
        }
        if bright {
            ctx.setFillColor(CGColor(srgbRed: 0.78, green: 0.74, blue: 0.68, alpha: 1))
        } else {
            ctx.setFillColor(CGColor(srgbRed: 0.08, green: 0.10, blue: 0.12, alpha: 1))
        }
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // 中心红色标识方块便于校验原图未被覆写/错位
        ctx.setFillColor(CGColor(srgbRed: 0.85, green: 0.15, blue: 0.15, alpha: 1))
        ctx.fill(CGRect(x: width / 3, y: height / 3, width: width / 3, height: height / 3))
        guard let cg = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            fatalError("ImageIO dest failed")
        }
        let props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.92,
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFMake: "SONY",
                kCGImagePropertyTIFFModel: "ILCE-7M4"
            ],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifLensModel: lens,
                kCGImagePropertyExifFocalLength: 35.0,
                kCGImagePropertyExifFNumber: 1.4,
                kCGImagePropertyExifExposureTime: 1.0 / 1000.0,
                kCGImagePropertyExifISOSpeedRatings: [100],
                kCGImagePropertyExifDateTimeOriginal: "2026:12:27 16:30:00"
            ],
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 31.2304,
                kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 121.4737,
                kCGImagePropertyGPSLongitudeRef: "E"
            ]
        ]
        CGImageDestinationAddImage(dest, cg, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { fatalError("finalize failed") }
    }

    static func sampleRGBA(_ cg: CGImage, x: Int, y: Int) -> (r: Int, g: Int, b: Int) {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let cx = min(max(0, x), cg.width - 1)
        let cy = min(max(0, y), cg.height - 1)
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(cg, in: CGRect(x: -cx, y: -(cg.height - 1 - cy), width: cg.width, height: cg.height))
        return (Int(px[0]), Int(px[1]), Int(px[2]))
    }

    static func stripVariance(_ cg: CGImage, rect: CGRect) -> Double {
        let w = Int(rect.width), h = Int(rect.height)
        guard w > 1, h > 1, let crop = cg.cropping(to: rect) else { return 0 }
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 0 }
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: h))
        var sum = 0.0, sumSq = 0.0
        let count = Double(w * h)
        for i in 0..<(w * h) {
            let l = 0.2126 * Double(px[i * 4]) + 0.7152 * Double(px[i * 4 + 1]) + 0.0722 * Double(px[i * 4 + 2])
            sum += l; sumSq += l * l
        }
        let mean = sum / count
        return max(0, sumSq / count - mean * mean)
    }

    // MARK: - T1 EXIF 相框全部 5 种样式 + 明暗/自动主题 + 元数据去重
    static func testPhotoFrames(_ root: URL) throws {
        let brightURL = root.appendingPathComponent("bright_exif.jpg")
        let darkURL = root.appendingPathComponent("dark_exif.jpg")
        try writeFixtureJPEGWithMetadata(to: brightURL, width: 900, height: 600, bright: true)
        try writeFixtureJPEGWithMetadata(to: darkURL, width: 900, height: 600, bright: false)

        let meta = PhotoFrameMetadata.extract(from: brightURL)
        check(meta.displayCamera == "SONY ILCE-7M4"
              && meta.lensModel == "FE 35mm F1.4 GM"
              && meta.exposureLine.contains("35mm")
              && meta.exposureLine.contains("f/1.4")
              && meta.exposureLine.contains("1/1000s")
              && meta.exposureLine.contains("ISO 100")
              && meta.captureDateText == "2026.12.27",
              "T1 metadata extraction matches EXIF/TIFF cleanly: \(meta.displayCamera) | \(meta.exposureLine)")

        // 品牌去重检查
        let canonDup = PhotoFrameMetadata(cameraMake: "Canon", cameraModel: "Canon EOS R5")
        let nikonClean = PhotoFrameMetadata(cameraMake: "NIKON CORPORATION", cameraModel: "Z8")
        check(canonDup.displayCamera == "Canon EOS R5" && nikonClean.displayCamera == "NIKON Z8",
              "T1 brand deduplication & cleanup")

        let brightCI = CIImage(contentsOf: brightURL)!
        let darkCI = CIImage(contentsOf: darkURL)!
        let renderCtx = CIContext(options: [.cacheIntermediates: false])

        // disabled pass-through
        var disabled = PhotoFrameSettings()
        disabled.enabled = false
        let pass = PhotoFrameRenderer.apply(to: brightCI, settings: disabled, metadata: meta)
        check(pass.extent == brightCI.extent, "T1 disabled frame passes through unchanged")

        for style in PhotoFrameStyle.allCases {
            var s = PhotoFrameSettings()
            s.enabled = true
            s.style = style
            s.theme = .light
            s.borderScale = 0.06
            s.showDate = true
            s.customSignature = "Phos Studio"

            let framed = PhotoFrameRenderer.apply(to: brightCI, settings: s, metadata: meta)
            let cg = renderCtx.createCGImage(framed, from: framed.extent)!
            let expanded = cg.width > 900 && cg.height > 600
            let center = sampleRGBA(cg, x: cg.width / 2, y: cg.height / 2)
            let centerPreserved = center.r > 180 && center.g < 80
            let bottomBarH = Int(PhotoFrameRenderer.resolveGeometry(photoWidth: 900, photoHeight: 600, settings: s, hasText: true).padBottom)
            let footerRect = CGRect(x: 0, y: cg.height - bottomBarH, width: cg.width, height: bottomBarH)
            let footerVar = stripVariance(cg, rect: footerRect)
            check(expanded && centerPreserved && footerVar > 2.0,
                  "T1 style \(style.rawValue) light expands (\(cg.width)x\(cg.height)), preserves center & renders footer (var=\(String(format: "%.1f", footerVar)))")

            // Dark polarity
            s.theme = .dark
            let framedDark = PhotoFrameRenderer.apply(to: brightCI, settings: s, metadata: meta)
            let cgDark = renderCtx.createCGImage(framedDark, from: framedDark.extent)!
            let cornerLight = sampleRGBA(cg, x: 4, y: 4)
            let cornerDark = sampleRGBA(cgDark, x: 4, y: 4)
            if style != .blurredMatte {
                check(cornerLight.r > 210 && cornerDark.r < 45,
                      "T1 style \(style.rawValue) light/dark corner polarity (light=\(cornerLight.r), dark=\(cornerDark.r))")
            } else {
                check(cornerLight.r > cornerDark.r + 30,
                      "T1 blurredMatte light/dark matte contrast (light=\(cornerLight.r), dark=\(cornerDark.r))")
            }
        }

        // auto theme resolution
        var autoExif = PhotoFrameSettings(); autoExif.enabled = true; autoExif.style = .exifBar; autoExif.theme = .auto
        check(!PhotoFrameRenderer.resolveDarkTheme(for: brightCI, settings: autoExif)
              && PhotoFrameRenderer.resolveDarkTheme(for: darkCI, settings: autoExif),
              "T1 auto theme adapts light for bright photo and dark for dark photo")
        var autoFilm = PhotoFrameSettings(); autoFilm.enabled = true; autoFilm.style = .filmSprocket; autoFilm.theme = .auto
        check(PhotoFrameRenderer.resolveDarkTheme(for: brightCI, settings: autoFilm),
              "T1 auto theme keeps filmSprocket dark base")

        // Narrow 9:16 portrait exifBar should not crash or drop text
        let narrow = brightCI.cropped(to: CGRect(x: 0, y: 0, width: 360, height: 640))
        var narrowSettings = PhotoFrameSettings(); narrowSettings.enabled = true; narrowSettings.style = .exifBar
        let narrowOut = PhotoFrameRenderer.apply(to: narrow, settings: narrowSettings, metadata: meta)
        let narrowCG = renderCtx.createCGImage(narrowOut, from: narrowOut.extent)!
        let narrowBottom = Int(PhotoFrameRenderer.resolveGeometry(photoWidth: 360, photoHeight: 640, settings: narrowSettings, hasText: true).padBottom)
        let narrowVar = stripVariance(narrowCG, rect: CGRect(x: 0, y: narrowCG.height - narrowBottom, width: narrowCG.width, height: narrowBottom))
        check(narrowCG.width > 360 && narrowVar > 2.0, "T1 narrow 9:16 exifBar stacks cleanly without overlap crash")

        // High-resolution export preview (1800px + 3:4 cropAspect)
        var previewExport = ExportSettings()
        previewExport.cropAspect = "3:4"
        previewExport.photoFrame.enabled = true
        previewExport.photoFrame.style = .exifBar
        previewExport.photoFrame.theme = .light
        if let hiRes = PhotoFrameRenderer.renderExportPreview(photo: nil, aspect: 3.0 / 2.0, settings: previewExport, metadata: meta, longEdge: 1800) {
            check(hiRes.height > 1800 && hiRes.width > 1350 && hiRes.height > hiRes.width,
                  "T1 high-res export preview (longEdge=1800, crop=3:4) produces sharp portrait framed image (\(hiRes.width)x\(hiRes.height))")
        } else {
            check(false, "T1 high-res export preview returned nil")
        }
    }

    // MARK: - T2 并发线程安全与大尺寸安全
    static func testFrameConcurrency() async throws {
        let largeCI = CIImage(color: CIColor(red: 0.25, green: 0.40, blue: 0.55, alpha: 1))
            .cropped(to: CGRect(x: 0, y: 0, width: 5000, height: 3333))
        var settings = PhotoFrameSettings()
        settings.enabled = true
        settings.style = .exifBar
        settings.theme = .light
        settings.showDate = true
        settings.customSignature = "Concurrent Test"
        let meta = PhotoFrameMetadata.sample

        let sizes = await withTaskGroup(of: (Int, Int).self) { group in
            for _ in 0..<10 {
                group.addTask {
                    let out = PhotoFrameRenderer.apply(to: largeCI, settings: settings, metadata: meta)
                    let ctx = CIContext(options: [.cacheIntermediates: false])
                    let small = out.transformed(by: CGAffineTransform(scaleX: 0.1, y: 0.1))
                    let cg = ctx.createCGImage(small, from: small.extent)!
                    return (Int(out.extent.width.rounded()), cg.height)
                }
            }
            var acc: [(Int, Int)] = []
            for await r in group { acc.append(r) }
            return acc
        }
        check(sizes.count == 10 && Set(sizes.map { "\($0.0)x\($0.1)" }).count == 1,
              "T2 10-way concurrent 5000px frame rendering identical & safe")
    }

    // MARK: - T3 ExportSettings 向后兼容与预检
    static func testSettingsCompatAndPreflight() throws {
        let legacyJSON = Data(#"{"format":"jpg","quality":0.92,"maxLongEdge":2048,"exportHDR":false}"#.utf8)
        let decoded = try JSONDecoder().decode(ExportSettings.self, from: legacyJSON)
        check(!decoded.photoFrame.enabled && decoded.hdrHeadroomStops == 2.0 && decoded.hdrPreferSDRToneMap,
              "T3 legacy ExportSettings JSON decodes with safe 5.2.0 defaults")

        var modern = ExportSettings()
        modern.photoFrame.enabled = true
        modern.photoFrame.style = .polaroid
        modern.photoFrame.theme = .dark
        modern.photoFrame.customSignature = "Zeno"
        modern.exportHDR = true
        modern.hdrHeadroomStops = 3.0
        modern.hdrPreferSDRToneMap = false
        let roundtrip = try JSONDecoder().decode(ExportSettings.self, from: JSONEncoder().encode(modern))
        check(roundtrip == modern, "T3 modern ExportSettings Codable round-trip exact")

        check(ExportPreflightValidator.validate(modern, cutout: true) != nil,
              "T3 preflight blocks cutout + photoFrame")
        var badStops = ExportSettings(); badStops.exportHDR = true; badStops.hdrHeadroomStops = 9.0
        check(ExportPreflightValidator.validate(badStops, cutout: false) != nil,
              "T3 preflight blocks out-of-range hdrHeadroomStops")
        var okFrame = ExportSettings(); okFrame.photoFrame.enabled = true; okFrame.format = "jpg"
        check(ExportPreflightValidator.validate(okFrame, cutout: false) == nil,
              "T3 valid photoFrame passes preflight")
        check(ExportPreset.builtins.count == 8, "T3 ExportPreset.builtins.count invariant == 8")
    }

    // MARK: - T4 真 HDR Gain Map JPEG & 10-bit HEIF（含相框 + HDR 联合验证）
    static func testHDRGainMapAndFrame(_ root: URL) throws {
        let width = 320, height = 200
        var pixels = [Float](repeating: 1.0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                let t = Float(x) / Float(width - 1)
                // 从暗部 0.05 到 HDR 高光 3.6 线性斜坡
                pixels[i] = 0.05 + 3.55 * t
                pixels[i + 1] = 0.05 + 2.40 * t
                pixels[i + 2] = 0.08 + 1.10 * t
                pixels[i + 3] = 1.0
            }
        }
        let hdrSrc = CIImage(
            bitmapData: pixels.withUnsafeBytes { Data($0) },
            bytesPerRow: width * 16,
            size: CGSize(width: width, height: height),
            format: .RGBAf,
            colorSpace: Engine.workingColorSpace
        )

        let metaSrcURL = root.appendingPathComponent("hdr_meta_src.jpg")
        try writeFixtureJPEGWithMetadata(to: metaSrcURL, width: 320, height: 200, bright: true)

        for fmt in ["jpg", "heic"] {
            var s = ExportSettings()
            s.format = fmt
            s.exportHDR = true
            s.hdrHeadroomStops = 2.0
            s.hdrPreferSDRToneMap = true
            let outURL = root.appendingPathComponent("hdr_plain.\(fmt)")
            try Engine.write(hdrSrc, to: outURL, settings: s, sourceURL: metaSrcURL)
            guard let info = MetadataIO.inspectHDRFile(at: outURL) else {
                check(false, "T4 inspectHDRFile failed for \(fmt)")
                continue
            }
            check(info.hasISOGainMap && info.contentHeadroom > 1.5 && info.width == width && info.height == height,
                  "T4 HDR \(fmt) has ISO Gain Map (iso=\(info.hasISOGainMap), headroom=\(info.contentHeadroom), encoded=\(info.encodedBitsPerComponent), decoded=\(info.decodedBitsPerComponent))")

            checkHDRMetadata(outURL, info, stripGPS: false)

            // 验证 SDR 回退底图平滑不死白（左右两档 x=70% 与 x=98% 在 SDR 中有差异）
            let src = CGImageSourceCreateWithURL(outURL as CFURL, nil)!
            let sdrCG = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)!
            let midHigh = sampleRGBA(sdrCG, x: Int(Double(width) * 0.65), y: height / 2)
            let peakHigh = sampleRGBA(sdrCG, x: width - 4, y: height / 2)
            check(peakHigh.r >= midHigh.r && peakHigh.r > 200 && midHigh.r < 252,
                  "T4 HDR \(fmt) SDR fallback preserves smooth highlight rolloff (midHigh=\(midHigh.r), peak=\(peakHigh.r))")
        }

        // 峰值档位差异测试（+1 EV vs +3 EV）
        var s1 = ExportSettings(); s1.format = "heic"; s1.exportHDR = true; s1.hdrHeadroomStops = 1.0
        var s3 = ExportSettings(); s3.format = "heic"; s3.exportHDR = true; s3.hdrHeadroomStops = 3.0
        let u1 = root.appendingPathComponent("hdr_ev1.heic")
        let u3 = root.appendingPathComponent("hdr_ev3.heic")
        try Engine.write(hdrSrc, to: u1, settings: s1)
        try Engine.write(hdrSrc, to: u3, settings: s3)
        let i1 = MetadataIO.inspectHDRFile(at: u1)
        let i3 = MetadataIO.inspectHDRFile(at: u3)
        check((i1?.hasISOGainMap == true) && (i3?.hasISOGainMap == true) && ((i3?.contentHeadroom ?? 0) > (i1?.contentHeadroom ?? 99)),
              "T4 HDR headroom +3 EV (\(i3?.contentHeadroom ?? 0)) > +1 EV (\(i1?.contentHeadroom ?? 0))")

        // EXIF 相框 + HDR Gain Map 联合导出验证：边框保持 SDR，画面高光保持 HDR
        let reader = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false, .workingFormat: CIFormat.RGBAf])
        for fmt in ["jpg", "heic"] {
            var sf = ExportSettings()
            sf.format = fmt
            sf.exportHDR = true
            sf.hdrHeadroomStops = 2.0
            sf.stripGPS = true
            sf.photoFrame.enabled = true
            sf.photoFrame.style = .exifBar
            sf.photoFrame.theme = .light
            let outURL = root.appendingPathComponent("hdr_framed.\(fmt)")
            try Engine.write(hdrSrc, to: outURL, settings: sf, sourceURL: metaSrcURL)
            guard let info = MetadataIO.inspectHDRFile(at: outURL),
                  let src = CGImageSourceCreateWithURL(outURL as CFURL, nil),
                  let hdrCG = CGImageSourceCreateImageAtIndex(src, 0, [
                      kCGImageSourceShouldCacheImmediately: true,
                      kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR
                  ] as CFDictionary) else {
                check(false, "T4 framed HDR \(fmt) decode failed")
                continue
            }
            checkHDRMetadata(outURL, info, stripGPS: true)
            let hdrCI = CIImage(cgImage: hdrCG)
            var vals = [Float](repeating: 0, count: hdrCG.width * hdrCG.height * 4)
            reader.render(hdrCI, toBitmap: &vals, rowBytes: hdrCG.width * 16,
                          bounds: hdrCI.extent, format: .RGBAf, colorSpace: Engine.workingColorSpace)
            // 相框左下角（CI 坐标 y=2, x=2）应为 SDR 纸白 <= 1.08
            let paperR = vals[(2 * hdrCG.width + 2) * 4]
            // 照片右边缘高光（CI 坐标）应保留 HDR > 1.5
            let geom = PhotoFrameRenderer.resolveGeometry(photoWidth: CGFloat(width), photoHeight: CGFloat(height),
                                                          settings: sf.photoFrame, hasText: true)
            let sampleX = min(hdrCG.width - 1, Int(geom.padLeft) + width - 8)
            let sampleY = min(hdrCG.height - 1, Int(geom.padBottom) + height / 2)
            let photoPeakR = vals[(sampleY * hdrCG.width + sampleX) * 4]
            check(info.hasISOGainMap && info.width > width && info.height > height
                  && paperR <= 1.12 && photoPeakR > 1.5,
                  "T4 framed HDR \(fmt) keeps ISO Gain Map, expands (\(info.width)x\(info.height)), SDR paper=\(String(format: "%.2f", paperR)), HDR photo=\(String(format: "%.2f", photoPeakR))")
        }
    }

    static func checkHDRMetadata(_ url: URL, _ info: MetadataIO.HDRFileInspection, stripGPS: Bool) {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] else {
            check(false, "T4 \(url.lastPathComponent) missing EXIF")
            return
        }
        let expectedDepth = url.pathExtension == "jpg" ? 8 : 10
        let meta = PhotoFrameMetadata.extract(from: url)
        check(info.encodedBitsPerComponent == expectedDepth && info.decodedBitsPerComponent >= expectedDepth
              && (props[kCGImagePropertyDepth] as? Int) == expectedDepth,
              "T4 \(url.lastPathComponent) primary image encoded at \(expectedDepth) bits")
        check(meta.displayCamera == "SONY ILCE-7M4" && meta.lensModel == "FE 35mm F1.4 GM"
              && meta.iso == 100 && meta.captureDateText == "2026.12.27"
              && exif[kCGImagePropertyExifPixelXDimension] as? Int == info.width
              && exif[kCGImagePropertyExifPixelYDimension] as? Int == info.height
              && (props[kCGImagePropertyGPSDictionary] == nil) == stripGPS,
              "T4 \(url.lastPathComponent) camera, lens, ISO, dimensions and GPS policy survive HDR encoding")
    }

    static func testHDRFrameConsistency(_ root: URL) throws {
        let bounds = CGRect(x: 0, y: 0, width: 640, height: 480)
        let base = CIImage(color: CIColor(red: 0.05, green: 0.05, blue: 0.05)).cropped(to: bounds)
        let hdr = CIImage(color: .white).cropped(to: bounds)
            .applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: 1.5])
        for style in [PhotoFrameStyle.exifBar, .blurredMatte] {
            var s = ExportSettings()
            s.format = "heic"
            s.exportHDR = true
            s.stripGPS = true
            s.photoFrame.enabled = true
            s.photoFrame.style = style
            s.photoFrame.theme = .auto
            let url = root.appendingPathComponent("pair-\(style.rawValue).heic")
            try Engine.write(hdr, to: url, settings: s, sdrBaseImage: base)
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else {
                check(false, "T4 \(style) no paired HEIC")
                continue
            }
            func red(_ mode: CFString, center: Bool) -> Float {
                guard let cg = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceDecodeRequest: mode] as CFDictionary)
                    else { return .nan }
                let sample = CGRect(x: center ? cg.width / 2 : 4, y: center ? cg.height / 2 : 4, width: 1, height: 1)
                var pixel = [Float](repeating: .nan, count: 4)
                Engine.ctx.render(CIImage(cgImage: cg), toBitmap: &pixel, rowBytes: 16, bounds: sample,
                                  format: .RGBAf, colorSpace: Engine.workingColorSpace)
                return pixel[0]
            }
            let sdrBorder = red(kCGImageSourceDecodeToSDR, center: false)
            let hdrBorder = red(kCGImageSourceDecodeToHDR, center: false)
            let hdrCenter = red(kCGImageSourceDecodeToHDR, center: true)
            check(sdrBorder < 0.12 && abs(sdrBorder - hdrBorder) < 0.035 && hdrCenter > 1.5,
                  "T4 \(style.rawValue) paired SDR/HDR automatic frame (paper=\(sdrBorder)/\(hdrBorder), photo=\(hdrCenter))")
        }
    }


    // MARK: - T5 外部编辑器往返
    static func testExternalEditorRoundTrip(_ root: URL) async throws {
        let suiteName = "com.zeno.phos.test520.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let fakeAppURL = root.appendingPathComponent("FakeEditor.app")
        try FileManager.default.createDirectory(at: fakeAppURL, withIntermediateDirectories: true)
        let registered = ExternalEditorStore.registerCustomEditor(fakeAppURL, defaults: defaults)
        check(ExternalEditorStore.preferredEditor(defaults: defaults)?.id == registered.id,
              "T5 ExternalEditorStore persists custom editor in UserDefaults")
        let discovered = ExternalEditorStore.discoverInstalledApps(defaults: defaults)
        check(discovered.contains(where: { $0.id == registered.id }),
              "T5 ExternalEditorStore discovers registered custom editor")
        ExternalEditorStore.clearPreferredEditor(defaults: defaults)
        check(ExternalEditorStore.preferredEditor(defaults: defaults)?.id != registered.id
              || discovered.first?.id == registered.id,
              "T5 ExternalEditorStore clearPreferredEditor works")

        let folder = root.appendingPathComponent("extedit_folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let originalURL = folder.appendingPathComponent("DSC001.jpg")
        try writeFixtureJPEGWithMetadata(to: originalURL, width: 480, height: 320, bright: true)
        let originalBytes = try Data(contentsOf: originalURL)

        let srcCI = CIImage(contentsOf: originalURL)!
        var editParams = EditParams()
        editParams.exposure = 0.5
        let tif1 = try ExternalEditorEngine.exportRoundTripTIFF(
            source: srcCI, params: editParams, sourceURL: originalURL, virtualCopyName: nil,
            targetDirectory: folder, colorSpace: .displayP3
        )
        let tif2 = try ExternalEditorEngine.exportRoundTripTIFF(
            source: srcCI, params: editParams, sourceURL: originalURL, virtualCopyName: nil,
            targetDirectory: folder, colorSpace: .displayP3
        )
        let cg1 = CGImageSourceCreateWithURL(tif1 as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        let origUnchanged = (try Data(contentsOf: originalURL)) == originalBytes
        check(tif1.lastPathComponent == "DSC001-Edit.tif"
              && tif2.lastPathComponent == "DSC001-Edit-2.tif"
              && cg1?.bitsPerComponent == 16
              && (cg1?.colorSpace?.name == CGColorSpace.displayP3)
              && origUnchanged,
              "T5 exportRoundTripTIFF writes 16-bit Display P3 non-colliding sibling TIFFs without touching original")

        // AppState 端到端：导出入库 + 外部修改后热刷新 + 原图与 sidecar 零污染
        let state = AppState()
        defer { state.suspendPreviewWork() }
        let appFolder = root.appendingPathComponent("extedit_state")
        try FileManager.default.createDirectory(at: appFolder, withIntermediateDirectories: true)
        let shotURL = appFolder.appendingPathComponent("SHOT01.jpg")
        try writeFixtureJPEGWithMetadata(to: shotURL, width: 480, height: 320, bright: true)
        let shotOrigBytes = try Data(contentsOf: shotURL)

        check(state.openFolder(appFolder), "T5 open folder in AppState")
        try await wait("folder loaded") { !state.folderLoading && state.items.count == 1 && state.source != nil }

        guard let original = state.current, original.url.resolvingSymlinksInPath() == shotURL.resolvingSymlinksInPath() else {
            check(false, "T5 unexpected original in freshly loaded folder"); return
        }
        let stale = await state.performEditInExternalEditor(anchorPhotoID: UUID(), launchApp: false)
        check(stale == nil && state.items.count == 1, "T5 a stale selection must not send the current photo")
        let generatedURL = await state.performEditInExternalEditor(anchorPhotoID: state.current?.id, app: nil, launchApp: false)
        check(generatedURL != nil && generatedURL?.lastPathComponent == "SHOT01-Edit.tif",
              "T5 AppState performEditInExternalEditor creates SHOT01-Edit.tif")
        guard let editURL = generatedURL else { return }

        check(state.items.count == 2 && state.current?.url.lastPathComponent == "SHOT01-Edit.tif",
              "T5 new TIFF inserted incrementally & selected in AppState")
        check(!FileManager.default.fileExists(atPath: SidecarStore.url(for: shotURL).path),
              "T5 editor prefs/export never pollute original sidecar")

        // 模拟用户在编辑器打开后停留一段时间，让 Phos 的旧版预览先完全就绪。
        try await wait("settled TIFF before external save") {
            !state.previewing && state.source != nil && state.previewFrame?.key.photoID == state.current?.id
        }
        let previous = state.previewFrame?.image
        let red = previous.map { sampleRGBA($0, x: $0.width / 2, y: $0.height / 2) }
        check((red?.r ?? 0) > 160 && (red?.b ?? 255) < 110, "T5 original red TIFF is visible before editor save")

        // 模拟外部编辑器保存修改（写入纯蓝 16-bit TIFF）
        var blueOpts = ExportSettings()
        blueOpts.format = "tiff"; blueOpts.tiffBitDepth = 16
        try Engine.write(CIImage(color: CIColor(red: 0.05, green: 0.10, blue: 0.92, alpha: 1))
                            .cropped(to: CGRect(x: 0, y: 0, width: 480, height: 320)),
                         to: editURL, settings: blueOpts)
        let refreshed = state.refreshTrackedExternalEdits()
        check(refreshed == [editURL.standardizedFileURL],
              "T5 refreshTrackedExternalEdits detects modified external TIFF")
        try await wait("reloaded external edit preview") {
            guard let img = state.previewFrame?.image else { return false }
            let px = sampleRGBA(img, x: img.width / 2, y: img.height / 2)
            return px.b > 180 && px.r < 60
        }
        check(state.refreshTrackedExternalEdits().isEmpty, "T5 unchanged TIFF does not cause a second refresh")

        // Save via rename, including a gap where the old file is absent. Two subsequent
        // saves can also overtake the previous decode. Only the latest may appear.
        let fm = FileManager.default
        let parked = root.appendingPathComponent("old.tif")
        try fm.moveItem(at: editURL, to: parked)
        check(state.refreshTrackedExternalEdits().isEmpty, "T5 rename gap is not a completed save")
        let next = root.appendingPathComponent("replacement.tif")
        func writeReplacement(_ color: CIColor, width: Int) throws {
            let image = CIImage(color: color).cropped(to: CGRect(x: 0, y: 0, width: width, height: 240))
            try Engine.write(image, to: next, settings: blueOpts)
            try Data(contentsOf: next).write(to: editURL, options: .atomic)
        }
        try writeReplacement(CIColor(red: 1, green: 0, blue: 0), width: 411)
        check(state.refreshTrackedExternalEdits() == [editURL.standardizedFileURL], "T5 replacing a missing TIFF is detected")
        try writeReplacement(CIColor(red: 0, green: 1, blue: 0), width: 383)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        try await wait("latest TIFF after two saves") {
            guard !state.previewing, let img = state.previewFrame?.image, img.width == 383, img.height == 240 else { return false }
            let px = sampleRGBA(img, x: img.width / 2, y: img.height / 2)
            return px.g > 190 && px.r < 50 && px.b < 50
        }
        check(state.sourceSize == CGSize(width: 383, height: 240) && state.current?.url == editURL
              && state.items.count == 2, "T5 foreground activation loads only the newest edit and updated dimensions")
        let reopened = await state.performEditInExternalEditor(launchApp: false)
        check(reopened == editURL && state.items.count == 2, "T5 reopening an unadjusted TIFF reuses that exact file")
        // Real editors can finish writing long after the window becomes active, and
        // another save in split view need not produce a new activation notification.
        try await Task.sleep(for: .seconds(2))
        let firstID = state.current?.id
        try writeReplacement(CIColor(red: 0, green: 0, blue: 1), width: 160)
        try await wait("late external save without a second activation", timeout: 8) {
            guard !state.previewing, let img = state.previewFrame?.image, img.width == 160, img.height == 240 else { return false }
            let px = sampleRGBA(img, x: 80, y: 120)
            return px.b > 190 && px.r < 50 && px.g < 50
        }
        let portrait = CGSize(width: 160, height: 240)
        check(state.current?.pixelSize == portrait && state.sourceSize == portrait && state.current?.id == firstID,
              "T5 delayed portrait save updates both the selected photo header and the canvas")

        // The replacement is now a different inode. A subsequent in-place save must
        // be observed on that new file, even if the editor restores the timestamp.
        let timestamp = try fm.attributesOfItem(atPath: editURL.path)[.modificationDate] as! Date
        let inode = BatchFileIdentity.capture(editURL)?.inode
        let redImage = CIImage(color: CIColor(red: 1, green: 0, blue: 0))
            .cropped(to: CGRect(origin: .zero, size: portrait))
        try Engine.write(redImage, to: next, settings: blueOpts)
        let handle = try FileHandle(forWritingTo: editURL)
        try handle.truncate(atOffset: 0)
        try await Task.sleep(for: .milliseconds(500))
        check(state.previewFrame?.image.width == 160 && state.current?.pixelSize == portrait,
              "T5 an unfinished empty save keeps the last good frame")
        try handle.write(contentsOf: Data(contentsOf: next))
        try handle.close()
        try fm.setAttributes([.modificationDate: timestamp], ofItemAtPath: editURL.path)
        try await wait("in-place write on the replacement inode", timeout: 8) {
            guard !state.previewing, let img = state.previewFrame?.image else { return false }
            let px = sampleRGBA(img, x: 80, y: 120)
            return img.width == 160 && img.height == 240 && px.r > 190 && px.b < 50
        }
        check(inode != nil && BatchFileIdentity.capture(editURL)?.inode == inode && state.current?.id == firstID,
              "T5 same-path in-place save after replacement refreshes without switching photos")

        // The pathname disappears while the editor moves the old file to a backup.
        // Recreating the path must work even after all short retry windows have elapsed.
        try fm.moveItem(at: editURL, to: root.appendingPathComponent("edited-backup.tif"))
        try await Task.sleep(for: .seconds(2))
        check(state.previewFrame?.image.width == 160 && state.current?.id == firstID,
              "T5 a prolonged rename gap does not discard the selected photo")
        try writeReplacement(CIColor(red: 0, green: 1, blue: 0), width: 360)
        try await wait("recreated external file without foreground activation", timeout: 8) {
            guard !state.previewing, let img = state.previewFrame?.image, img.width == 360, img.height == 240 else { return false }
            return sampleRGBA(img, x: 180, y: 120).g > 190
        }
        check(state.current?.pixelSize == CGSize(width: 360, height: 240) && state.sourceSize == state.current?.pixelSize
              && state.items.count == 2 && state.current?.id == firstID && state.refreshTrackedExternalEdits().isEmpty,
              "T5 recreated path updates once with the correct landscape dimensions")

        guard let shotIndex = state.items.firstIndex(where: { $0.id == original.id && $0.url == original.url }) else {
            check(false, "T5 missing original after replacements"); return
        }
        check(state.select(shotIndex), "T5 select the original before a background external save")
        try await wait("original selected") { state.current?.id == original.id && state.current?.url == original.url && !state.previewing && state.source != nil }
        try writeReplacement(CIColor(red: 0, green: 0, blue: 1), width: 193)
        try await wait("background external edit updates the non-current row", timeout: 8) {
            state.items.first(where: { $0.id == firstID })?.pixelSize == CGSize(width: 193, height: 240)
        }
        check(state.current?.id == original.id && state.current?.url == original.url && state.sourceSize == CGSize(width: 480, height: 320)
              && state.previewFrame?.key.photoID == state.current?.id && state.items.count == 2,
              "T5 a background save cannot steal selection or replace the wrong canvas")
        check(!fm.fileExists(atPath: SidecarStore.url(for: shotURL).path),
              "T5 successive editor saves cannot manufacture original edits")
        check(try Data(contentsOf: shotURL) == shotOrigBytes,
              "T5 original photo remains byte-identical after round-trip & refresh")
    }

    // 自动初修的 HSL/分级可能把少数阴影压到纯黑。转成 8 位后 NaN 也像合法黑色，
    // 必须先验浮点，再验带锐化预览和实际写出的图。四周保留彩色，禁止「修复」真实黑点。
    static func testAutoToneBlackPixels(_ root: URL) throws {
        guard MetalEngine.shared.isAvailable else {
            check(false, "T6 requires the production Metal kernels")
            return
        }
        let w = 193, h = 127
        let extent = CGRect(x: 0, y: 0, width: w, height: h)
        let black = CIImage(color: .black)
        let color = CIImage(color: CIColor(red: 0.12, green: 0.38, blue: 0.78, alpha: 1)).cropped(to: extent)
        let one = CGRect(x: w / 2, y: h / 2, width: 1, height: 1)
        let source = black.cropped(to: one).composited(over: color)
        func floats(_ image: CIImage) -> [Float] {
            var values = [Float](repeating: .nan, count: w * h * 4)
            Engine.ctx.render(image, toBitmap: &values, rowBytes: w * 16, bounds: extent,
                              format: .RGBAf, colorSpace: Engine.workingColorSpace)
            return values
        }
        func checkSpot(_ values: [Float], _ label: String, tolerance: Float = 0.01) {
            var dark = 0
            var opaque = true
            for k in stride(from: 0, to: values.count, by: 4) {
                if max(values[k], values[k + 1], values[k + 2]) < 0.06 { dark += 1 }
                if abs(values[k + 3] - 1) > 0.001 { opaque = false }
            }
            let idx = ((h / 2) * w + w / 2) * 4
            let center = max(values[idx], values[idx + 1], values[idx + 2])
            check(values.allSatisfy(\.isFinite) && opaque && dark == 1 && center <= tolerance,
                  "T6 \(label) retains one black pixel and finite opaque surroundings (dark=\(dark))")
        }
        var p = EditParams()
        p.hsl.blue.hue = 24
        p.hsl.blue.sat = -18
        p.sharpen = 0.35
        p.sharpenDetail = 0.5
        var swatch = PointColorSwatch(sampleRGB: [0, 0, 0])
        swatch.hueShift = 42
        for (name, mix, points, shift) in [
            ("HSL", p.hsl, [PointColorSwatch](), 0.0),
            ("point color", HSLMix(), [swatch], 0.0),
            ("local hue", HSLMix(), [], 42.0)
        ] {
            let result = MetalOKLCHColorKernel.apply(source, hsl: mix, pointColors: points, localHueShift: shift)
            checkSpot(floats(result), name)
        }
        let mapped = floats(MetalOKLCHColorKernel.apply(color, hsl: p.hsl, pointColors: []))
        check(abs(mapped[0] - 0.12) + abs(mapped[1] - 0.38) + abs(mapped[2] - 0.78) > 0.01,
              "T6 chromatic pixels still receive HSL corrections")
        for draft in [true, false] {
            let image = Engine.render(source, p, useStageCache: !draft, interactiveDraft: draft)
            checkSpot(floats(image), draft ? "interactive" : "settled")
        }
        let transparent = MetalOKLCHColorKernel.apply(CIImage.clear.cropped(to: extent), hsl: p.hsl, pointColors: [])
        check(floats(transparent).allSatisfy { $0.isFinite && $0 == 0 }, "T6 transparent black stays transparent")
        var settings = ExportSettings()
        settings.format = "png"
        let output = root.appendingPathComponent("isolated-black.png")
        let rendered = Engine.renderForExport(source: source, params: p, settings: settings, exportContext: nil)
        checkSpot(floats(rendered.primary), "export render")
        try Engine.write(rendered.primary, to: output, settings: settings)
        guard let decoded = CIImage(contentsOf: output), decoded.extent == extent else {
            check(false, "T6 PNG readback")
            return
        }
        checkSpot(floats(decoded), "PNG readback")
    }


    static func testFrameExtremes(_ root: URL) throws {
        let model = "FE 70-200mm F2.8 GM OSS II " + String(repeating: "TELECONVERTER 2X + EXTENSION ", count: 7)
        let fixture = root.appendingPathComponent("long-lens.jpg")
        try writeFixtureJPEGWithMetadata(to: fixture, width: 720, height: 480, bright: true, lens: model)
        func rawLens(_ file: URL) -> String? {
            guard let src = CGImageSourceCreateWithURL(file as CFURL, nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                  let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] else { return nil }
            return exif[kCGImagePropertyExifLensModel] as? String
        }
        let meta = PhotoFrameMetadata.extract(from: fixture)
        let displayLens = model.trimmingCharacters(in: .whitespacesAndNewlines)
        check(rawLens(fixture) == model && meta.lensModel == displayLens, "T7 long lens name retained in source EXIF")
        var malformed = PhotoFrameMetadata()
        malformed.focalLengthMM = .infinity
        malformed.aperture = .greatestFiniteMagnitude
        malformed.shutterSeconds = .greatestFiniteMagnitude
        malformed.iso = 400
        check(malformed.exposureLine == "ISO 400" && PhotoFrameMetadata.formatFocalLength(.nan).isEmpty
              && PhotoFrameMetadata.formatShutter(.leastNonzeroMagnitude).isEmpty,
              "T7 malformed EXIF cannot trap or obscure valid ISO")
        var settings = ExportSettings()
        settings.format = "jpg"
        settings.stripGPS = true
        settings.photoFrame.enabled = true
        settings.photoFrame.style = .exifBar
        settings.photoFrame.theme = .light
        settings.photoFrame.showCameraModel = false
        settings.photoFrame.showExposureSettings = false
        settings.photoFrame.showDate = false
        // The lens is the only visible string. A blank footer must fail this check.
        for (w, h) in [(360, 640), (1024, 1024), (1920, 800), (6144, 4096)] {
            try autoreleasepool {
                let output = root.appendingPathComponent("lens-\(w)x\(h).jpg")
                let input = CIImage(color: CIColor(red: 0.1, green: 0.3, blue: 0.78))
                    .cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
                try Engine.write(input, to: output, settings: settings, sourceURL: fixture)
                guard let file = CGImageSourceCreateWithURL(output as CFURL, nil),
                      let pixels = CGImageSourceCreateImageAtIndex(file, 0, nil) else {
                    check(false, "T7 cannot decode \(output.lastPathComponent)")
                    return
                }
                let g = PhotoFrameRenderer.resolveGeometry(photoWidth: CGFloat(w), photoHeight: CGFloat(h),
                                                            settings: settings.photoFrame, hasText: true)
                let footer = CGRect(x: 0, y: CGFloat(pixels.height) - g.padBottom + 2,
                                    width: CGFloat(pixels.width), height: g.padBottom - 4)
                let edge = CGRect(x: 0, y: footer.minY, width: 4, height: footer.height)
                let left = stripVariance(pixels, rect: edge)
                let right = stripVariance(pixels, rect: edge.offsetBy(dx: footer.width - edge.width, dy: 0))
                let ink = stripVariance(pixels, rect: footer)
                let center = sampleRGBA(pixels, x: pixels.width / 2, y: pixels.height / 2)
                let saved = PhotoFrameMetadata.extract(from: output)
                check(pixels.width == Int(g.canvasWidth) && pixels.height == Int(g.canvasHeight)
                      && center.b > center.r + 60 && saved.lensModel == displayLens && rawLens(output) == model
                      && ink > 8 && left < 3 && right < 3,
                      "T7 \(w)x\(h) long lens fits the footer, untruncated EXIF, intact center (ink=\(ink), margins=\(left)/\(right))")
            }
        }
    }


    // 鼠标松开可能早于轻量预览回调，必须由成功的参数事务提交最终帧。
    static func testFastSliderRelease(_ root: URL) async throws {
        let dir = root.appendingPathComponent("slider")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("Gray.png")
        let gray = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5))
            .cropped(to: CGRect(x: 0, y: 0, width: 1720, height: 1200))
        try Engine.ctx.writePNGRepresentation(of: gray, to: url, format: .RGBA8, colorSpace: Engine.srgb)
        let secondURL = dir.appendingPathComponent("Second.png")
        try FileManager.default.copyItem(at: url, to: secondURL)
        let state = AppState()
        defer { state.suspendPreviewWork() }
        check(state.openFolder(dir), "T8 open gray card for quick slider release")
        try await wait("slider input ready") {
            !state.folderLoading && state.items.count == 2 && !state.previewing && state.source != nil
                && state.previewFrame?.isInteractiveDraft == false && state.previewFrame?.image.width == 1720
        }
        let firstID = state.current?.id
        let nextIndex = state.currentIndex == 0 ? 1 : 0
        for (value, implicit) in [(-100.0, false), (100.0, true)] {
            let before = state.previewFrame!.key.revision
            let historyCount = state.history.stack.count
            let token = state.parameterEdits.beginInteractive()
            state.set(\.tint, value)
            // No suspension between submission and release. No draft has published yet.
            if implicit {
                state.parameterEdits.finishCurrent()
            } else if state.parameterEdits.complete(token) {
                state.endEdit()
            }
            try await wait("settled after \(value)") {
                !state.previewing && (state.previewFrame?.key.revision ?? 0) > before
            }
            let frame = state.previewFrame!
            let pixel = sampleRGBA(frame.image, x: 860, y: 600)
            let correct = value < 0 ? min(pixel.r, pixel.b) > pixel.g + 20 : pixel.g > max(pixel.r, pixel.b) + 20
            check(!frame.isInteractiveDraft && frame.image.width == 1720 && frame.image.height == 1200
                  && (frame.metalImage?.extent.width ?? 1720) == 1720 && correct,
                  "T8 \(implicit ? "command" : "release") finishes the new tint in both previews (draft=\(frame.isInteractiveDraft), width=\(frame.metalImage?.extent.width ?? 0), rgb=\(pixel))")
            check(!state.parameterEdits.complete(token) && state.history.stack.count == historyCount + 1
                  && state.params.tint == value, "T8 \(value) commits once, ignores late mouse-up")
        }
        let old = state.previewFrame!.key.revision
        let cancelled = state.parameterEdits.beginInteractive()
        state.set(\.tint, -80)
        state.parameterEdits.invalidate()
        try await wait("cancelled quick slider") { !state.previewing && (state.previewFrame?.key.revision ?? 0) > old }
        check(!state.parameterEdits.complete(cancelled) && state.params.tint == 100
              && state.previewFrame?.isInteractiveDraft == false, "T8 Escape restores the previous value and a settled preview")

        let sameStart = state.previewFrame!.key.revision
        let same = state.parameterEdits.beginInteractive()
        state.set(\.tint, -75)
        state.set(\.tint, 100)
        state.parameterEdits.invalidate()
        try await wait("cancel after returning to starting point") {
            !state.previewing && (state.previewFrame?.key.revision ?? 0) > sameStart
        }
        check(!state.parameterEdits.complete(same) && state.params.tint == 100
              && state.previewFrame?.isInteractiveDraft == false, "T8 Escape after a round trip does not strand an in-flight draft")
        let pending = state.parameterEdits.beginInteractive()
        state.set(\.tint, -34)
        let newer = state.parameterEdits.beginInteractive()
        state.set(\.tint, -64)
        check(!state.parameterEdits.complete(pending) && state.parameterEdits.valid(newer),
              "T8 a superseded mouse-up cannot end the newer gesture")
        check(state.select(nextIndex), "T8 select another photo while dragging")
        try await wait("photo switch after fast edit") {
            state.current?.id != firstID && state.loadedPhotoID == state.current?.id
                && state.previewFrame?.key.photoID == state.current?.id && !state.previewing
        }
        check(!state.parameterEdits.complete(newer) && state.params.tint == 0
              && state.previewFrame?.isInteractiveDraft == false, "T8 late events leave the next photo neutral and settled")
    }


    static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("Phos520-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        try testPhotoFrames(root)
        try await testFrameConcurrency()
        try testSettingsCompatAndPreflight()
        try testHDRGainMapAndFrame(root)
        try testHDRFrameConsistency(root)
        try await testExternalEditorRoundTrip(root)
        try testAutoToneBlackPixels(root)
        try testFrameExtremes(root)
        try await testFastSliderRelease(root)

        print("Phos 5.2.0 test summary: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }
}
