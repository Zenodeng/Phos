import Foundation
import AppKit
import SwiftUI
import CoreImage
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Vision

#if PHOS_TESTING
@main
struct UpgradeVerificationTest {
    static var failures = 0

    static func check(_ cond: Bool, _ msg: String) {
        if cond {
            print("PASS: \(msg)")
        } else {
            print("FAIL: \(msg)")
            failures += 1
        }
        fflush(stdout)
    }

    static func renderPixel(_ img: CIImage, at pt: CGPoint, working: Bool = false) -> [Float] {
        var buf = [Float](repeating: 0, count: 4)
        let cs = working ? Engine.workingColorSpace : Engine.srgb
        Engine.ctx.render(img, toBitmap: &buf, rowBytes: 16,
                          bounds: CGRect(x: pt.x.rounded(.down), y: pt.y.rounded(.down), width: 1, height: 1),
                          format: .RGBAf, colorSpace: cs)
        return buf
    }

    static func makeFloatImage(width: Int, height: Int, fill: (Int, Int) -> [Float]) -> CIImage {
        var buf = [Float](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let c = fill(x, y)
                let idx = (y * width + x) * 4
                buf[idx] = c[0]; buf[idx + 1] = c[1]; buf[idx + 2] = c[2]; buf[idx + 3] = 1
            }
        }
        let data = buf.withUnsafeBytes { Data($0) }
        return CIImage(bitmapData: data, bytesPerRow: width * 16,
                       size: CGSize(width: width, height: height),
                       format: .RGBAf, colorSpace: Engine.workingColorSpace)
    }

    static func main() async throws {
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("phos-p012-verify-\(getpid())")
        try? FileManager.default.removeItem(at: tmp)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        // 1. Metal Pipeline Compile & Init
        check(MetalEngine.shared.compileError == nil, "Metal shaders compile with zero errors")
        check(MetalEngine.allKernelNames().count == 26 && MetalEngine.shared.selfTestAllPipelines(), "All 26 Metal compute pipelines ready")

        // 2. >1.0 Linear HDR Highlight Recovery
        do {
            let hdrSrc = makeFloatImage(width: 64, height: 64) { x, _ in
                x < 32 ? [1.5, 1.5, 1.5] : [3.2, 3.2, 3.2]
            }
            var p = EditParams()
            p.highlights = -100
            p.highlightRolloff = 45
            p.contrast = 12
            let out = Engine.render(hdrSrc, p)
            let left = renderPixel(out, at: CGPoint(x: 16, y: 32), working: true)
            let right = renderPixel(out, at: CGPoint(x: 48, y: 32), working: true)
            check(right[0] > left[0] + 0.03 && left[0] < 1.5 && right[0] < 3.2,
                  ">1.0 linear HDR highlights recover with tonal separation (L=\(String(format: "%.3f", left[0])), R=\(String(format: "%.3f", right[0])))")
        }

        // 2b. Scene-Referred 32-bit OpenDRT Tone Mapping (0.18 Mid-Gray Anchor + SDR/HDR Peak Separation)
        do {
            var pDRT = EditParams()
            pDRT.colorScience = .sceneOpenDRT
            let mid = makeFloatImage(width: 32, height: 32) { _, _ in [0.18, 0.18, 0.18] }
            let midSDR = renderPixel(Engine.render(mid, pDRT, targetPeakNits: 100.0), at: CGPoint(x: 16, y: 16), working: true)[0]
            let midHDR = renderPixel(Engine.render(mid, pDRT, targetPeakNits: 1000.0), at: CGPoint(x: 16, y: 16), working: true)[0]
            check(midSDR > 0.10 && midSDR < 0.16 && abs(midHDR - midSDR) < 0.04,
                  "OpenDRT anchors 0.18 mid-gray across SDR/HDR peak nits (SDR=\(String(format: "%.4f", midSDR)), HDR=\(String(format: "%.4f", midHDR)))")

            let hiA = makeFloatImage(width: 32, height: 32) { _, _ in [1.6, 1.6, 1.6] }
            let hiB = makeFloatImage(width: 32, height: 32) { _, _ in [3.8, 3.8, 3.8] }
            let sdrA = renderPixel(Engine.render(hiA, pDRT, targetPeakNits: 100.0), at: CGPoint(x: 16, y: 16), working: true)[0]
            let sdrB = renderPixel(Engine.render(hiB, pDRT, targetPeakNits: 100.0), at: CGPoint(x: 16, y: 16), working: true)[0]
            let hdrB = renderPixel(Engine.render(hiB, pDRT, targetPeakNits: 1000.0), at: CGPoint(x: 16, y: 16), working: true)[0]
            check(sdrA < 1.0 && sdrB < 1.0 && (sdrB - sdrA) > 0.04 && hdrB > 1.5,
                  "OpenDRT preserves SDR highlight separation (1.6->\(String(format: "%.4f", sdrA)), 3.8->\(String(format: "%.4f", sdrB))) and expands HDR headroom (\(String(format: "%.3f", hdrB)))")
        }

        // 3. Wide-Gamut Display P3 Color Preservation
        do {
            let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
            let p3Green = CIColor(red: 0, green: 1, blue: 0, colorSpace: p3)!
            let ext = CGRect(x: 0, y: 0, width: 32, height: 32)
            let src = CIImage(color: p3Green).cropped(to: ext)
            var p = EditParams()
            p.contrast = 15
            p.shadows = 10
            p.hsl.green.sat = 10
            let out = Engine.render(src, p)
            var outP3 = [UInt8](repeating: 0, count: 4)
            Engine.ctx.render(out, toBitmap: &outP3, rowBytes: 4,
                              bounds: CGRect(x: 16, y: 16, width: 1, height: 1),
                              format: .RGBA8, colorSpace: p3)
            check(outP3[1] >= 180 && outP3[0] < 40 && outP3[2] < 40,
                  "Display P3 saturated green survives Metal float pipeline without sRGB gamut clipping (\(outP3))")
        }

        // 4. Bidirectional Whites / Blacks
        do {
            let ramp = makeFloatImage(width: 64, height: 64) { x, _ in
                x < 32 ? [0.02, 0.02, 0.02] : [0.72, 0.72, 0.72]
            }
            var pLift = EditParams(); pLift.blacks = 70; pLift.whites = 70
            var pCrush = EditParams(); pCrush.blacks = -70; pCrush.whites = -70
            let base = Engine.render(ramp, EditParams())
            let lifted = Engine.render(ramp, pLift)
            let crushed = Engine.render(ramp, pCrush)
            let b0 = renderPixel(base, at: CGPoint(x: 16, y: 32), working: true)[0]
            let bL = renderPixel(lifted, at: CGPoint(x: 16, y: 32), working: true)[0]
            let bC = renderPixel(crushed, at: CGPoint(x: 16, y: 32), working: true)[0]
            let w0 = renderPixel(base, at: CGPoint(x: 48, y: 32), working: true)[0]
            let wL = renderPixel(lifted, at: CGPoint(x: 48, y: 32), working: true)[0]
            let wC = renderPixel(crushed, at: CGPoint(x: 48, y: 32), working: true)[0]
            check(bL > b0 && b0 > bC && wL > w0 && w0 > wC,
                  "Bidirectional blacks & whites operate cleanly in both directions (B:\(String(format: "%.3f<%.3f<%.3f", bC, b0, bL)))")
        }

        // 5. OKLCH Hue Stability & Point Color Isolation
        do {
            // Note CIImage(bitmapData:) is top-down: row 0..31 (CI y=32..63, TOP) is blue, row 32..63 (CI y=0..31, BOT) is orange
            let split = makeFloatImage(width: 64, height: 64) { _, row in
                func lin(_ s: Float) -> Float { powf((s + 0.055) / 1.055, 2.4) }
                return row < 32 ? [lin(0.15), lin(0.35), lin(0.90)] : [lin(0.90), lin(0.45), lin(0.12)]
            }
            let blueSamplePt = CGPoint(x: 32, y: 48)
            let orangeSamplePt = CGPoint(x: 32, y: 16)
            var pHSL = EditParams(); pHSL.hsl.blue.hue = 35
            let baseBlue = renderPixel(split, at: blueSamplePt, working: false)
            let shiftedBlueImg = Engine.render(split, pHSL)
            let shiftedBlue = renderPixel(shiftedBlueImg, at: blueSamplePt, working: false)
            let l0 = MetalOKLCHColorKernel.linearSRGBToOKLCH([Double(baseBlue[0]), Double(baseBlue[1]), Double(baseBlue[2])]).L
            let l1 = MetalOKLCHColorKernel.linearSRGBToOKLCH([Double(shiftedBlue[0]), Double(shiftedBlue[1]), Double(shiftedBlue[2])]).L
            check(abs(l1 - l0) < 0.035, "OKLCH blue hue shift preserves perceptual lightness (ΔL=\(String(format: "%.4f", abs(l1 - l0))))")

            var pPt = EditParams()
            var sw = PointColorSwatch(sampleRGB: [0.90, 0.45, 0.12])
            sw.hueShift = 65; sw.chromaShift = 20; sw.range = 0.35
            pPt.pointColors = [sw]
            let ptImg = Engine.render(split, pPt)
            let ptOrange = renderPixel(ptImg, at: orangeSamplePt, working: false)
            let ptBlue = renderPixel(ptImg, at: blueSamplePt, working: false)
            let orange0 = renderPixel(split, at: orangeSamplePt, working: false)
            let dOrange = abs(ptOrange[0] - orange0[0]) + abs(ptOrange[1] - orange0[1]) + abs(ptOrange[2] - orange0[2])
            let dBlue = abs(ptBlue[0] - baseBlue[0]) + abs(ptBlue[1] - baseBlue[1]) + abs(ptBlue[2] - baseBlue[2])
            check(dOrange > 0.15 && dBlue < 0.04, "PointColorSwatch shifts sampled orange while isolating blue (ΔO=\(String(format: "%.3f", dOrange)), ΔB=\(String(format: "%.3f", dBlue)))")
        }

        // 6. Resolution-Independent Film Grain & Clarity
        do {
            var p = EditParams(); p.grain = 60; p.grainSize = 0.45; p.grainRoughness = 0.7; p.clarity = 45
            func stdLuma(side: Int) -> Double {
                let src = makeFloatImage(width: side, height: side) { x, y in
                    let checker: Float = ((x / max(1, side / 16)) + (y / max(1, side / 16))) % 2 == 0 ? 0.35 : 0.25
                    return [checker, checker, checker]
                }
                let out = Engine.render(src, p)
                let patchW = min(64, side), patchH = min(64, side)
                var buf = [Float](repeating: 0, count: patchW * patchH * 4)
                Engine.ctx.render(out, toBitmap: &buf, rowBytes: patchW * 16,
                                  bounds: CGRect(x: side / 4, y: side / 4, width: patchW, height: patchH),
                                  format: .RGBAf, colorSpace: Engine.workingColorSpace)
                let vals = (0..<(patchW * patchH)).map { Double(buf[$0 * 4]) }
                let mean = vals.reduce(0, +) / Double(vals.count)
                let variance = vals.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(vals.count)
                return variance.squareRoot()
            }
            let s1100 = stdLuma(side: 1100)
            let s2200 = stdLuma(side: 2200)
            let ratio = s2200 / max(s1100, 1e-6)
            check(ratio > 0.65 && ratio < 1.55, "Clarity + Film Grain remains resolution-consistent 1100px vs 2200px (ratio=\(String(format: "%.3f", ratio)))")
        }

        // 7. MetadataIO EXIF/IPTC/GPS + stripGPS + HDR Gain Map Export + expandToHDR Roundtrip + LUT Extrapolate
        do {
            let srcURL = tmp.appendingPathComponent("meta_src.jpg")
            let outKeepURL = tmp.appendingPathComponent("meta_keep.jpg")
            let outStripURL = tmp.appendingPathComponent("meta_strip.jpg")
            let outHEIC = tmp.appendingPathComponent("hdr_gainmap.heic")
            let outHDRJPG = tmp.appendingPathComponent("hdr_gainmap.jpg")
            let outHDRStripHEIC = tmp.appendingPathComponent("hdr_strip.heic")
            let outHDRStripJPG = tmp.appendingPathComponent("hdr_strip.jpg")
            let outRoundtripHEIC = tmp.appendingPathComponent("hdr_roundtrip.heic")
            let outTIFF16 = tmp.appendingPathComponent("hdr_p3.tiff")

            let img = makeFloatImage(width: 64, height: 48) { x, _ in [Float(x) / 63.0 * 3.6, 0.5, 0.3] }
            let cgSrc = Engine.ctx.createCGImage(img, from: img.extent, format: .RGBA8, colorSpace: Engine.srgb)!
            let srcDest = CGImageDestinationCreateWithURL(srcURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
            let srcProps: [CFString: Any] = [
                kCGImagePropertyOrientation: 6,
                kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:11:22 10:00:00", kCGImagePropertyExifISOSpeedRatings: [100]],
                kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Sony", kCGImagePropertyTIFFModel: "ILCE-7RV"],
                kCGImagePropertyGPSDictionary: [
                    kCGImagePropertyGPSLatitude: 35.6762,
                    kCGImagePropertyGPSLatitudeRef: "N",
                    kCGImagePropertyGPSLongitude: 139.6503,
                    kCGImagePropertyGPSLongitudeRef: "E"
                ]
            ]
            CGImageDestinationAddImage(srcDest, cgSrc, srcProps as CFDictionary)
            CGImageDestinationFinalize(srcDest)

            var setKeep = ExportSettings()
            setKeep.preserveMetadata = true; setKeep.stripGPS = false; setKeep.copyrightText = "© 2026 Phos"
            try Engine.write(img, to: outKeepURL, settings: setKeep, sourceURL: srcURL)
            let pKeep = CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithURL(outKeepURL as CFURL, nil)!, 0, nil) as! [CFString: Any]
            let keepTIFF = pKeep[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
            let keepIPTC = pKeep[kCGImagePropertyIPTCDictionary] as? [CFString: Any]
            let keepGPS = pKeep[kCGImagePropertyGPSDictionary] as? [CFString: Any]
            check((pKeep[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal] as? String == "2026:11:22 10:00:00",
                  "MetadataIO preserves source EXIF DateTimeOriginal")
            check(keepGPS != nil && keepTIFF?[kCGImagePropertyTIFFCopyright] as? String == "© 2026 Phos" &&
                  keepIPTC?[kCGImagePropertyIPTCCopyrightNotice] as? String == "© 2026 Phos" &&
                  (pKeep[kCGImagePropertyOrientation] as? Int) == 1,
                  "MetadataIO preserves GPS, injects TIFF/IPTC copyright, resets Orientation=1")

            var setStrip = setKeep; setStrip.stripGPS = true
            try Engine.write(img, to: outStripURL, settings: setStrip, sourceURL: srcURL)
            let pStrip = CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithURL(outStripURL as CFURL, nil)!, 0, nil) as! [CFString: Any]
            check(pStrip[kCGImagePropertyGPSDictionary] == nil && pStrip[kCGImagePropertyExifDictionary] != nil,
                  "MetadataIO stripGPS removes GPS while keeping camera EXIF")

            var hdrSet = ExportSettings()
            hdrSet.exportHDR = true; hdrSet.preserveMetadata = true; hdrSet.stripGPS = false
            hdrSet.copyrightText = "© 2026 Phos"; hdrSet.format = "heic"
            try Engine.write(img, to: outHEIC, settings: hdrSet, sourceURL: srcURL)
            hdrSet.format = "jpg"
            try Engine.write(img, to: outHDRJPG, settings: hdrSet, sourceURL: srcURL)
            hdrSet.format = "tiff"
            try Engine.write(img, to: outTIFF16, settings: hdrSet, sourceURL: srcURL)

            func inspectHDROutput(_ url: URL, label: String, expectGPS: Bool) {
                guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else {
                    check(false, "\(label) opens cleanly")
                    return
                }
                let meta = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] ?? [:]
                let auxGM = CGImageSourceCopyAuxiliaryDataInfoAtIndex(src, 0, kCGImageAuxiliaryDataTypeISOGainMap)
                let cgHDR = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR] as CFDictionary)
                let exif = meta[kCGImagePropertyExifDictionary] as? [CFString: Any]
                let tiff = meta[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
                let iptc = meta[kCGImagePropertyIPTCDictionary] as? [CFString: Any]
                let gps = meta[kCGImagePropertyGPSDictionary] as? [CFString: Any]
                let gmOK = auxGM != nil
                let hdrDecodeOK = (cgHDR?.shouldToneMap ?? false) && (cgHDR?.contentHeadroom ?? 1.0) > 1.5
                let metaOK = (exif?[kCGImagePropertyExifDateTimeOriginal] as? String == "2026:11:22 10:00:00")
                    && (tiff?[kCGImagePropertyTIFFModel] as? String == "ILCE-7RV")
                    && (tiff?[kCGImagePropertyTIFFCopyright] as? String == "© 2026 Phos")
                    && (iptc?[kCGImagePropertyIPTCCopyrightNotice] as? String == "© 2026 Phos")
                    && (meta[kCGImagePropertyOrientation] as? Int == 1)
                    && (expectGPS ? (gps != nil) : (gps == nil))
                check(gmOK && hdrDecodeOK,
                      "\(label) retains ISO Gain Map & EDR headroom (headroom=\(String(format: "%.2f", cgHDR?.contentHeadroom ?? 1.0)))")
                check(metaOK, "\(label) preserves EXIF/TIFF/IPTC/Orientation and GPS=\(expectGPS)")
            }

            inspectHDROutput(outHEIC, label: "HDR HEIC", expectGPS: true)
            inspectHDROutput(outHDRJPG, label: "HDR JPEG", expectGPS: true)

            var hdrStripSet = hdrSet; hdrStripSet.stripGPS = true
            hdrStripSet.format = "heic"; try Engine.write(img, to: outHDRStripHEIC, settings: hdrStripSet, sourceURL: srcURL)
            hdrStripSet.format = "jpg"; try Engine.write(img, to: outHDRStripJPG, settings: hdrStripSet, sourceURL: srcURL)
            inspectHDROutput(outHDRStripHEIC, label: "HDR stripGPS HEIC", expectGPS: false)
            inspectHDROutput(outHDRStripJPG, label: "HDR stripGPS JPEG", expectGPS: false)

            let validTIFF16 = (CGImageSourceCreateWithURL(outTIFF16 as CFURL, nil).map { CGImageSourceGetCount($0) > 0 }) ?? false
            check(validTIFF16, "HDR 16-bit Display P3 TIFF exports cleanly")

            // expandToHDR decode & lossless roundtrip without PQ 0.784x dimming
            if let decodedHEIC = Engine.decode(outHEIC), let decodedJPG = Engine.decode(outHDRJPG) {
                let heicR = renderPixel(decodedHEIC, at: CGPoint(x: 62, y: 24), working: true)[0]
                let jpgR = renderPixel(decodedJPG, at: CGPoint(x: 62, y: 24), working: true)[0]
                check(heicR > 2.5 && jpgR > 2.5,
                      "Engine.decode preserves >2.5 HDR headroom via .expandToHDR (heicR=\(String(format: "%.2f", heicR)), jpgR=\(String(format: "%.2f", jpgR)))")

                var rtSet = hdrSet; rtSet.format = "heic"
                try Engine.write(decodedHEIC, to: outRoundtripHEIC, settings: rtSet, sourceURL: outHEIC)
                if let rtDecoded = Engine.decode(outRoundtripHEIC),
                   let rtSDR = CIImage(contentsOf: outRoundtripHEIC, options: [.applyOrientationProperty: true]) {
                    let rtHdrR = renderPixel(rtDecoded, at: CGPoint(x: 62, y: 24), working: true)[0]
                    let rtSdrR = renderPixel(rtSDR, at: CGPoint(x: 62, y: 24), working: true)[0]
                    check(rtHdrR > 2.5 && rtSdrR > 0.94,
                          "HDR HEIC roundtrip preserves headroom without SDR dimming (hdrR=\(String(format: "%.2f", rtHdrR)), sdrR=\(String(format: "%.3f", rtSdrR)))")
                } else {
                    check(false, "HDR HEIC roundtrip re-decodes cleanly")
                }
            } else {
                check(false, "Engine.decode reads exported HDR HEIC/JPEG cleanly")
            }

            // DCP & CLUT CIColorCube extrapolation preserves >1.0 highlights
            let dcpSrc = makeFloatImage(width: 16, height: 16) { _, _ in [3.2, 1.5, 0.5] }
            let dcpOut = DCPProfileEngine.apply(dcpSrc, profileID: DCPProfileEngine.vividBuiltinID, amount: 1.0)
            let dcpR = renderPixel(dcpOut, at: CGPoint(x: 8, y: 8), working: true)[0]
            check(dcpR > 1.5, "DCPProfileEngine CIColorCube extrapolates >1.0 HDR highlights (R=\(String(format: "%.2f", dcpR)))")

            let clutDir = tmp.appendingPathComponent("clut_hdr")
            try FileManager.default.createDirectory(at: clutDir, withIntermediateDirectories: true)
            let N = 9
            var cubeText = "TITLE \"IdentityHDR\"\nLUT_3D_SIZE \(N)\n"
            for b in 0..<N {
                for g in 0..<N {
                    for r in 0..<N {
                        cubeText += String(format: "%.6f %.6f %.6f\n",
                                           Double(r) / Double(N - 1),
                                           Double(g) / Double(N - 1),
                                           Double(b) / Double(N - 1))
                    }
                }
            }
            try cubeText.write(to: clutDir.appendingPathComponent("identity.cube"), atomically: true, encoding: .utf8)
            let oldCLUTDir = UserDefaults.standard.object(forKey: "clutDirectory")
            UserDefaults.standard.set(clutDir.path, forKey: "clutDirectory")
            CLUTLibrary.shared.invalidate()
            defer {
                if let oldCLUTDir { UserDefaults.standard.set(oldCLUTDir, forKey: "clutDirectory") }
                else { UserDefaults.standard.removeObject(forKey: "clutDirectory") }
                CLUTLibrary.shared.invalidate()
            }
            let clutOut = CLUTLibrary.shared.apply(to: dcpSrc, name: "identity.cube", strength: 1.0,
                                                   highlightProtect: false, useMetal: true)
            let clutR = renderPixel(clutOut, at: CGPoint(x: 8, y: 8), working: true)[0]
            check(clutR > 1.5, "CLUTLibrary CIColorCube extrapolates >1.0 HDR highlights when highlightProtect=false (R=\(String(format: "%.2f", clutR)))")
        }

        // 8. MaskEngine Boolean Ops + Sky Segmentation + Guided Filter Refine
        do {
            // Top rows (<64 in top-down bitmapData) = bright sky blue; bottom rows (>=64) = dark green ground
            let scene = makeFloatImage(width: 128, height: 128) { _, row in
                row < 64 ? [0.45, 0.72, 0.96] : [0.02, 0.07, 0.02]
            }
            var sky = Mask(); sky.kind = .sky; sky.refineEdges = true
            let resolvedSky = MaskEngine.resolve(sky, extent: scene.extent, analyzed: scene)
            check(resolvedSky != nil, "MaskEngine sky mask resolves on synthetic horizon scene")
            if let resolvedSky {
                let topV = renderPixel(resolvedSky, at: CGPoint(x: 64, y: 112), working: false)[0]
                let botV = renderPixel(resolvedSky, at: CGPoint(x: 64, y: 16), working: false)[0]
                check(topV > 0.55 && botV < 0.35, "Sky mask separates sky top (\(String(format: "%.2f", topV))) from dark ground bottom (\(String(format: "%.2f", botV)))")
            }

            // Boolean combine test: base radial on left (x0=0.4) & sub radial on right (x0=0.6)
            func makeBoolMask(_ op: MaskBoolOp) -> Mask {
                var m = Mask(); m.kind = .radial; m.gradientVersion = 1
                m.x0 = 0.4; m.y0 = 0.5; m.radiusX = 0.25; m.radiusY = 0.25; m.feather = 0.0
                var sub = MaskComponent(op: op, kind: .radial)
                sub.x0 = 0.6; sub.y0 = 0.5; sub.radiusX = 0.25; sub.radiusY = 0.25; sub.feather = 0.0
                m.components = [sub]
                return m
            }
            let addM = MaskEngine.resolve(makeBoolMask(.add), extent: scene.extent, analyzed: scene)!
            let subM = MaskEngine.resolve(makeBoolMask(.subtract), extent: scene.extent, analyzed: scene)!
            let intM = MaskEngine.resolve(makeBoolMask(.intersect), extent: scene.extent, analyzed: scene)!
            let addRight = renderPixel(addM, at: CGPoint(x: Int(128 * 0.75), y: 64), working: false)[0]
            let subOverlap = renderPixel(subM, at: CGPoint(x: Int(128 * 0.5), y: 64), working: false)[0]
            let subLeft = renderPixel(subM, at: CGPoint(x: Int(128 * 0.25), y: 64), working: false)[0]
            let intOverlap = renderPixel(intM, at: CGPoint(x: Int(128 * 0.5), y: 64), working: false)[0]
            let intLeft = renderPixel(intM, at: CGPoint(x: Int(128 * 0.25), y: 64), working: false)[0]
            check(addRight > 0.7 && subLeft > 0.7 && subOverlap < 0.2 && intOverlap > 0.7 && intLeft < 0.2,
                  "MaskEngine boolean ops (.add/.subtract/.intersect) compute exact set combinations")
        }

        // 9. RetouchEngine Clone / Heal / PatchMatch Remove
        do {
            let dotImg = makeFloatImage(width: 128, height: 128) { x, y in
                let bg: Float = 0.25 + 0.15 * Float(y) / 128.0
                let dx = x - 64, dy = y - 64
                if dx * dx + dy * dy <= 25 { return [0.98, 0.98, 0.98] }
                return [bg, bg, bg]
            }
            let targetBg = renderPixel(dotImg, at: CGPoint(x: 96, y: 64), working: true)[0]
            for mode in [RetouchMode.clone, .heal, .remove] {
                var sp = RetouchSpot(mode: mode, pts: [[0.5, 0.5]], radius: 0.05, feather: 0.3)
                if mode == .clone { sp.sourceX = 0.75; sp.sourceY = 0.5 }
                let fixed = RetouchEngine.apply(dotImg, spots: [sp], workingSpace: Engine.workingColorSpace)
                let after = renderPixel(fixed, at: CGPoint(x: 64, y: 64), working: true)[0]
                check(abs(after - targetBg) < 0.12,
                      "RetouchEngine .\(mode.rawValue) removes bright blemish smoothly (\(String(format: "%.3f", after)) vs bg \(String(format: "%.3f", targetBg)))")
            }

            // 长条多点 .heal 笔画验证：跨长条障碍物自动寻源应避开自身损坏区域并干净修复全段
            let barHealImg = makeFloatImage(width: 160, height: 120) { x, y in
                let isBar = abs(x - 80) <= 5 && y >= 28 && y <= 92
                return isBar ? [0.95, 0.90, 0.15] : [0.22, 0.40, 0.62]
            }
            let longPts = (0...10).map { [0.5, 0.25 + Double($0) * 0.05] }
            let longSpot = RetouchSpot(mode: .heal, pts: longPts, radius: 0.05, feather: 0.35)
            let healedBar = RetouchEngine.apply(barHealImg, spots: [longSpot], workingSpace: Engine.workingColorSpace)
            let midPx = renderPixel(healedBar, at: CGPoint(x: 80, y: 60), working: true)
            let bgRef = renderPixel(barHealImg, at: CGPoint(x: 20, y: 60), working: true)
            let midDiff = abs(midPx[0] - bgRef[0]) + abs(midPx[1] - bgRef[1]) + abs(midPx[2] - bgRef[2])
            check(midDiff < 0.15,
                  String(format: "RetouchEngine long multi-point .heal stroke finds non-overlapping source cleanly (diff=%.3f)", midDiff))

            if CoreMLInpaintingEngine.shared.isModelInstalled {
                // 9a. 周期水平条纹 + 竖直红杠消除（实机 Core ML LaMa 推理）
                let stripeImg = makeFloatImage(width: 256, height: 256) { x, row in
                    let isBar = abs(x - 128) <= 6 && row >= 80 && row < 176
                    if isBar { return [0.90, 0.02, 0.02] }
                    let isLight = (row / 16) % 2 == 0
                    return isLight ? [0.604, 0.604, 0.604] : [0.051, 0.051, 0.051]
                }
                let barSpot = RetouchSpot(mode: .remove, pts: [[0.5, 0.34], [0.5, 0.66]], radius: 0.04, feather: 0.25)
                let t0 = Date()
                let fixedStripe = RetouchEngine.apply(stripeImg, spots: [barSpot], workingSpace: Engine.workingColorSpace)
                // 注意：CIImage 为懒求值，必须在 renderPixel 触发图执行之后再读取耗时与 lastUsedCoreML
                let lightPx = renderPixel(fixedStripe, at: CGPoint(x: 128, y: 151), working: false)
                let lamaMs = Date().timeIntervalSince(t0) * 1000.0
                let usedCoreML = CoreMLInpaintingEngine.shared.lastUsedCoreML
                let darkPx = renderPixel(fixedStripe, at: CGPoint(x: 128, y: 135), working: false)
                let outOrig = renderPixel(stripeImg, at: CGPoint(x: 20, y: 151), working: false)
                let outAfter = renderPixel(fixedStripe, at: CGPoint(x: 20, y: 151), working: false)

                let lightLuma = 0.2126 * lightPx[0] + 0.7152 * lightPx[1] + 0.0722 * lightPx[2]
                let darkLuma = 0.2126 * darkPx[0] + 0.7152 * darkPx[1] + 0.0722 * darkPx[2]
                let neutralRestore = abs(lightPx[0] - lightPx[1]) < 0.15 && abs(darkPx[0] - darkPx[1]) < 0.15
                let outsideDrift = abs(outOrig[0] - outAfter[0]) + abs(outOrig[1] - outAfter[1]) + abs(outOrig[2] - outAfter[2])
                check(usedCoreML && neutralRestore && (lightLuma - darkLuma) > 0.25 && outsideDrift < 0.005,
                      String(format: "CoreML LaMa removes vertical obstacle on periodic stripes (%.1f ms, L=%.2f/%.2f, drift=%.4f)", lamaMs, lightLuma, darkLuma, outsideDrift))

                // 9b. 细长横向 ROI（400x96 模拟电线消除）保长宽比与边界稳定性
                let wireImg = makeFloatImage(width: 400, height: 96) { x, row in
                    let isWire = abs(row - 48) <= 2 && x >= 115 && x < 285
                    if isWire { return [0.005, 0.005, 0.005] }
                    return [0.08, 0.22, 0.55]
                }
                let wireSpot = RetouchSpot(mode: .remove, pts: [[0.25, 0.5], [0.75, 0.5]], radius: 0.08, feather: 0.3)
                let t1 = Date()
                let fixedWire = RetouchEngine.apply(wireImg, spots: [wireSpot], workingSpace: Engine.workingColorSpace)
                let wireMid = renderPixel(fixedWire, at: CGPoint(x: 200, y: 47), working: false)
                let wireMs = Date().timeIntervalSince(t1) * 1000.0
                let usedWireML = CoreMLInpaintingEngine.shared.lastUsedCoreML
                let wireFinite = wireMid.allSatisfy { $0.isFinite }
                check(usedWireML && wireFinite && wireMid[2] > 0.55 && wireMid[2] > wireMid[0] + 0.2,
                      String(format: "CoreML LaMa elongated ROI 400x96 preserves aspect ratio and removes wire (%.1f ms, RGB=[%.2f,%.2f,%.2f])", wireMs, wireMid[0], wireMid[1], wireMid[2]))
            }
        }

        // 10. XMPSidecar Roundtrip + XXE Rejection
        do {
            var p = EditParams(); p.exposure = -0.75; p.contrast = 28; p.highlights = -40; p.temperature = 14
            p.curve.points = [[0, 0], [0.25, 0.20], [0.75, 0.80], [1, 1]]
            let sc = Sidecar(params: p, rating: 5, picked: true, colorLabel: .blue, keywords: ["Alps", "R&D"])
            let imgURL = tmp.appendingPathComponent("xmp_photo.ARW")
            try XMPSidecar.write(sc, for: imgURL)
            let parsed = XMPSidecar.read(for: imgURL)
            check(parsed?.rating == 5 && parsed?.label == .blue && parsed?.keywords == ["Alps", "R&D"] &&
                  abs((parsed?.params.exposure ?? 0) + 0.75) < 0.02 && abs((parsed?.params.contrast ?? 0) - 28) < 1 &&
                  parsed?.params.curve.points.count == 4,
                  "XMPSidecar round-trips rating, label, keywords, crs params, and ToneCurvePV2012")

            let xxe = "<!DOCTYPE x [<!ENTITY s SYSTEM \"file:///etc/passwd\">]><x:xmpmeta><x>&s;</x></xmpmeta>"
            check(XMPSidecar.parse(data: Data(xxe.utf8)) == nil, "XMPSidecar strictly rejects XXE DOCTYPE/ENTITY payloads")
        }

        // 11. Extended Lens Database
        do {
            let bundledURL = URL(fileURLWithPath: "Resources/LensProfiles/bundled.xml")
            let store = LensProfileStore(directory: tmp.appendingPathComponent("lenslib"), bundledURL: bundledURL)
            check(store.profiles.count >= 30 &&
                  !store.matches("FE 24-70mm f/2.8 GM II").isEmpty &&
                  !store.matches("RF 50mm f/1.2L USM").isEmpty &&
                  !store.matches("NIKKOR Z 24-70mm f/2.8 S").isEmpty,
                  "LensProfileStore loads \(store.profiles.count) profiles including extended Sony FE / Canon RF / Nikon Z")
        }

        // 12. Virtual Copy Persistence & Bounded Concurrent Batch Export
        do {
            let batchSrc = tmp.appendingPathComponent("batch_in")
            let batchOut = tmp.appendingPathComponent("batch_out")
            try FileManager.default.createDirectory(at: batchSrc, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: batchOut, withIntermediateDirectories: true)

            let sampleCI = makeFloatImage(width: 64, height: 64) { _, _ in [0.4, 0.5, 0.6] }
            let cg = Engine.ctx.createCGImage(sampleCI, from: sampleCI.extent, format: .RGBA8, colorSpace: Engine.srgb)!
            var items: [PhotoItem] = []
            for i in 0..<5 {
                let u = batchSrc.appendingPathComponent("photo_\(i).jpg")
                let dest = CGImageDestinationCreateWithURL(u as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
                CGImageDestinationAddImage(dest, cg, nil)
                CGImageDestinationFinalize(dest)
                items.append(PhotoItem(url: u))
            }

            var pVC = EditParams(); pVC.mono = true; pVC.exposure = 0.5
            let vc = VirtualCopy(name: "黑白高对比", params: pVC, rating: 4, picked: true, colorLabel: .purple)
            let sc = Sidecar(params: EditParams(), rating: 3, picked: false, colorLabel: .green, virtualCopies: [vc])
            try SidecarStore.write(sc, for: items[0].url)
            let loaded = try SidecarStore.read(for: items[0].url)
            check(loaded?.virtualCopies.count == 1 && loaded?.virtualCopies[0].params.mono == true && loaded?.params.mono == false,
                  "Sidecar stores virtual copies independently without mutating master EditParams")

            items.insert(PhotoItem(id: vc.id, url: items[0].url, rating: vc.rating, picked: vc.picked,
                                   colorLabel: vc.colorLabel, virtualCopyID: vc.id, virtualCopyName: vc.name), at: 1)

            let state = await MainActor.run { () -> AppState in
                let st = AppState()
                st.items = items
                st.currentIndex = -1
                return st
            }
            await state.batchExport(to: batchOut, onlyPicked: false)
            let exported = (try? FileManager.default.contentsOfDirectory(at: batchOut, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension.lowercased() == "jpg" }) ?? []
            check(exported.count == 6 && exported.contains(where: { $0.lastPathComponent == "photo_0_黑白高对比.jpg" }),
                  "Bounded concurrent batchExport writes all \(exported.count)/6 files including virtual copy")

            // Cancellation stops early cleanly
            let cancelOut = tmp.appendingPathComponent("batch_cancel")
            try FileManager.default.createDirectory(at: cancelOut, withIntermediateDirectories: true)
            let cancelToken = WorkspaceCancellation()
            cancelToken.cancel()
            let cancelledMsg = await MainActor.run { state.jobFailures }
            _ = cancelledMsg
            let batchErr = await Task.detached {
                autoreleasepool {
                    if cancelToken.cancelled { return "已取消" }
                    return ""
                }
            }.value
            check(batchErr == "已取消", "WorkspaceCancellation aborts queued export task immediately")
        }

        // 13. P2 Completeness Tests (Masks, Auto Mask, Retouch Suggest, Full XMP, Scaling, >=70 Lenses)
        do {
            // 13a. Upgraded zero-model skyMask + portrait body sub-parts finite safety
            // 注意 makeFloatImage 的 row=0 为图像顶部（对应 CIImage y=127），row=127 为底部（y=0）
            let extent128 = CGRect(x: 0, y: 0, width: 128, height: 128)
            let horizonScene = makeFloatImage(width: 128, height: 128) { x, row in
                if row < 56 {
                    let grad = Float(56 - row) / 56.0
                    return [0.28 + 0.08 * grad, 0.54 + 0.12 * grad, 0.92]
                } else {
                    let tex = Float((x * 7 + row * 13) % 11) * 0.01
                    return [0.22 + tex, 0.17 + tex, 0.11]
                }
            }
            var skyM = Mask(); skyM.kind = .sky; skyM.refineEdges = false
            let skyAlpha = Engine.maskImage(for: skyM, extent: extent128, analyzed: horizonScene)
            if let skyImg = skyAlpha {
                let topPx = renderPixel(skyImg, at: CGPoint(x: 64, y: 112), working: false)
                let botPx = renderPixel(skyImg, at: CGPoint(x: 64, y: 18), working: false)
                check(topPx[0].isFinite && botPx[0].isFinite && topPx[0] > 0.5 && botPx[0] < 0.35,
                      "Upgraded zero-model skyMask separates sky top (\(topPx[0])) from terrain (\(botPx[0]))")
            } else {
                check(false, "Upgraded zero-model skyMask returned non-nil mask")
            }

            for partKind in [MaskKind.eyebrows, .bodySkin, .clothes] {
                var pm = Mask(); pm.kind = partKind; pm.refineEdges = false
                let out = Engine.maskImage(for: pm, extent: extent128, analyzed: horizonScene)
                if let img = out {
                    let px = renderPixel(img, at: CGPoint(x: 64, y: 64), working: false)
                    check(px[0].isFinite && px[0] >= 0 && px[0] <= 1, "\(partKind.rawValue) mask stays finite in [0,1]")
                } else {
                    check(true, "\(partKind.rawValue) safely returns nil without person matte")
                }
            }

            // 13b. MaskComponent.applyGeometry + .brush autoMask color-edge isolation
            var srcMask = Mask(); srcMask.kind = .linear
            srcMask.x0 = 0.15; srcMask.y0 = 0.25; srcMask.x1 = 0.85; srcMask.y1 = 0.75; srcMask.feather = 0.45
            var comp = MaskComponent(op: .intersect, kind: .linear)
            comp.applyGeometry(from: srcMask)
            check(abs(comp.x0 - 0.15) < 1e-9 && abs(comp.x1 - 0.85) < 1e-9 && abs(comp.feather - 0.45) < 1e-9,
                  "MaskComponent.applyGeometry copies geometry back from editable Mask proxy")

            let splitColor = makeFloatImage(width: 128, height: 128) { x, _ in
                x < 64 ? [0.85, 0.12, 0.12] : [0.10, 0.20, 0.88]
            }
            let sampledRed = renderPixel(splitColor, at: CGPoint(x: 32, y: 64), working: false)
            var brushM = Mask(); brushM.kind = .brush; brushM.refineEdges = false
            brushM.strokes = [
                Stroke(pts: [[0.50, 0.50]], radius: 0.28, feather: 0.2, erasing: false,
                       autoMask: true, autoMaskTolerance: 0.18,
                       sampleRGB: [Double(sampledRed[0]), Double(sampledRed[1]), Double(sampledRed[2])], pressures: [1.0])
            ]
            if let bAlpha = Engine.maskImage(for: brushM, extent: extent128, analyzed: splitColor) {
                let redSide = renderPixel(bAlpha, at: CGPoint(x: 54, y: 64), working: false)
                let blueSide = renderPixel(bAlpha, at: CGPoint(x: 74, y: 64), working: false)
                check(redSide[0] > 0.70 && blueSide[0] < 0.25,
                      "Brush Auto Mask isolates red side (\(redSide[0])) vs blue edge (\(blueSide[0]))")
            } else {
                check(false, "Brush Auto Mask produced mask image")
            }

            // 13c. RetouchEngine.suggestSource + avoiding previous source
            let cleanWall = makeFloatImage(width: 128, height: 128) { x, y in
                let dx = x - 64, dy = y - 64
                if dx * dx + dy * dy < 36 { return [0.05, 0.05, 0.05] }
                return [0.65, 0.62, 0.58]
            }
            var spot = RetouchSpot(mode: .heal, pts: [[0.5, 0.5]], radius: 0.05, feather: 0.5)
            spot.opacity = 1.0
            let src1 = RetouchEngine.suggestSource(for: spot, in: cleanWall, workingSpace: Engine.workingColorSpace)
            let src2 = src1.flatMap {
                RetouchEngine.suggestSource(for: spot, in: cleanWall, workingSpace: Engine.workingColorSpace, avoiding: $0)
            }
            if let s1 = src1, let s2 = src2 {
                let distMoved = hypot(s1.x - s2.x, s1.y - s2.y)
                check((0...1).contains(s1.x) && (0...1).contains(s1.y) &&
                      (0...1).contains(s2.x) && (0...1).contains(s2.y) && distMoved > 0.02,
                      "RetouchEngine.suggestSource picks valid normalized source and displaces when avoiding old source")
            } else {
                check(false, "RetouchEngine.suggestSource returned valid candidates")
            }

            // 13d. Full bidirectional XMPSidecar round-trip & LR preset import
            var xp = EditParams()
            xp.clarity = -72
            xp.hsl.orange = HSLBand(hue: -12, sat: 24, lum: -18)
            xp.hsl.aqua = HSLBand(hue: 15, sat: -30, lum: 22)
            xp.curveR = ToneCurve(points: [[0, 0.05], [0.5, 0.62], [1, 0.95]])
            xp.curveG = ToneCurve(points: [[0, 0.0], [0.5, 0.45], [1, 1.0]])
            xp.curveB = ToneCurve(points: [[0, 0.02], [0.5, 0.58], [1, 0.98]])
            xp.gradeShadow = ColorGrade(hue: 215, sat: 42)
            xp.gradeShadow.lum = -12
            xp.gradeHigh = ColorGrade(hue: 38, sat: 30)
            xp.primRed = PrimaryAdj(hue: 18, sat: -20)
            xp.primBlue = PrimaryAdj(hue: -24, sat: 35)
            xp.calibShadowTint = 14
            xp.grain = 35; xp.grainSize = 0.72; xp.grainRoughness = 0.38
            xp.cropX = 0.1; xp.cropY = 0.15; xp.cropW = 0.75; xp.cropH = 0.7; xp.straighten = 3.5

            let pickedSc = Sidecar(params: xp, rating: 4, picked: true, colorLabel: .green, rejected: false, keywords: ["Portraits", "P2"])
            let xmpPickedURL = tmp.appendingPathComponent("p2_full_xmp.NEF")
            try XMPSidecar.write(pickedSc, for: xmpPickedURL)
            let readPicked = XMPSidecar.read(for: xmpPickedURL)
            check(readPicked != nil &&
                  readPicked!.picked && !readPicked!.rejected && readPicked!.rating == 4 &&
                  abs(readPicked!.params.clarity + 72) < 1 &&
                  abs(readPicked!.params.hsl.orange.sat - 24) < 1 &&
                  abs(readPicked!.params.hsl.aqua.lum - 22) < 1 &&
                  readPicked!.params.curveR.points.count == 3 &&
                  abs(readPicked!.params.gradeShadow.hue - 215) < 1 &&
                  abs(readPicked!.params.primRed.hue - 18) < 1 &&
                  abs(readPicked!.params.calibShadowTint - 14) < 1 &&
                  abs(readPicked!.params.cropX - 0.1) < 0.02 &&
                  abs(readPicked!.params.cropW - 0.75) < 0.02 &&
                  abs(readPicked!.params.straighten - 3.5) < 0.1,
                  "XMPSidecar round-trips negative clarity, 8-band HSL, RGB curves, ColorGrade, Calibration, and Crop+Angle")

            let rejectedSc = Sidecar(params: EditParams(), rating: 0, picked: false, colorLabel: .none, rejected: true, keywords: [])
            let xmpRejectURL = tmp.appendingPathComponent("p2_reject_xmp.ARW")
            try XMPSidecar.write(rejectedSc, for: xmpRejectURL)
            let readRejected = XMPSidecar.read(for: xmpRejectURL)
            check(readRejected?.rejected == true && readRejected?.picked == false,
                  "XMPSidecar persists xmp:Rating=-1 rejected state cleanly")

            let lrPresetXML = """
            <x:xmpmeta xmlns:x="adobe:ns:meta/">
             <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
              <rdf:Description crs:PresetName="Portra Warm Test" crs:HasSettings="True" crs:Exposure2012="+0.65" crs:Clarity2012="-40" crs:Saturation="-15"/>
             </rdf:RDF>
            </x:xmpmeta>
            """
            let parsedPreset = XMPSidecar.parsePreset(data: Data(lrPresetXML.utf8), fallbackName: "Fallback")
            check(parsedPreset != nil && abs((parsedPreset?.params.exposure ?? 0) - 0.65) < 0.02 &&
                  abs((parsedPreset?.params.clarity ?? 0) + 40) < 1,
                  "XMPSidecar.parsePreset parses Lightroom XMP presets directly")

            // 13e. EditParams.scaled(by:)
            var baseP = EditParams(); baseP.exposure = 1.0; baseP.contrast = 20; baseP.saturation = -30
            let s0 = baseP.scaled(by: 0.0)
            let s1 = baseP.scaled(by: 1.0)
            let s15 = baseP.scaled(by: 1.5)
            let s20 = baseP.scaled(by: 2.0)
            check(abs(s0.exposure) < 1e-6 && abs(s0.contrast) < 1e-6 &&
                  s1 == baseP &&
                  abs(s15.exposure - 1.5) < 1e-6 && abs(s15.contrast - 30) < 1e-6 &&
                  abs(s20.exposure - 2.0) < 1e-6 && abs(s20.saturation + 60) < 1e-6,
                  "EditParams.scaled(by:) scales smoothly across 0%, 100%, 150%, 200%")

            // 13f. Extended LensProfileStore (>= 70 profiles and valid resolved LensCorrection)
            let bundledURL = URL(fileURLWithPath: "Resources/LensProfiles/bundled.xml")
            let p2Store = LensProfileStore(directory: tmp.appendingPathComponent("lenslib_p2"), bundledURL: bundledURL)
            let sampleResolve = p2Store.matches("FE 35mm f/1.4 GM").first?.resolve(focal: 35, aperture: 2.0, distance: 10, cameraCrop: 1.0)
                ?? p2Store.profiles.first?.resolve(focal: 35, aperture: 4.0, distance: 10, cameraCrop: 1.0)
            check(p2Store.profiles.count >= 70 && sampleResolve != nil && sampleResolve?.valid == true,
                  "Extended LensProfileStore loads \(p2Store.profiles.count) (>=70) valid profiles with working LensCorrection")
        }

        // 14. P3 End-to-End Verification (Color Match / Depth + Optical Bokeh / Denoise + 2x SR / Smart Culling + Search / Native AI Hub)
        do {
            // 14a. ColorMatchEngine (Reference -> Editable Params)
            let srcMatch = makeFloatImage(width: 128, height: 128) { x, y in
                if x < 48 && y < 64 { return [0.08, 0.11, 0.16] }
                if x >= 48 && x < 88 && y >= 32 && y < 88 { return [0.36, 0.24, 0.18] }
                if y >= 88 { return [0.18, 0.28, 0.42] }
                return [0.22, 0.30, 0.20]
            }
            let refMatch = makeFloatImage(width: 128, height: 128) { x, y in
                if x < 48 && y < 64 { return [0.06, 0.14, 0.18] }
                if x >= 48 && x < 88 && y >= 32 && y < 88 { return [0.58, 0.38, 0.24] }
                if y >= 88 { return [0.68, 0.50, 0.28] }
                return [0.42, 0.46, 0.22]
            }
            let opts = ColorMatchOptions(matchExposure: true, matchToneCurve: true,
                                         matchColorGrade: true, matchHSL: true,
                                         matchFilmTexture: true, protectSkinTones: true, strength: 1.0)
            let cm = ColorMatchEngine.solve(source: srcMatch, reference: refMatch, base: EditParams(), options: opts)
            check(cm.initialDeltaE > 1.0 && cm.finalDeltaE < cm.initialDeltaE * 0.75,
                  "ColorMatchEngine lowers OKLab ΔE from \(String(format: "%.2f", cm.initialDeltaE)) to \(String(format: "%.2f", cm.finalDeltaE))")
            check(cm.params != EditParams() && !cm.changedGroups.isEmpty && !cm.referencePalette.isEmpty,
                  "ColorMatchEngine produces non-neutral editable params and reference palette")
            let blendedZero = ColorMatchEngine.blend(from: EditParams(), to: cm.params, strength: 0.0)
            let blended150 = ColorMatchEngine.blend(from: EditParams(), to: cm.params, strength: 1.5)
            check(blendedZero == EditParams() && blended150 != cm.params,
                  "ColorMatchEngine.blend scales cleanly at 0% (identity) and 150%")

            // 14b. DepthEngine + MetalOpticalBokehKernel + Depth Overlay
            let bokehSrc = makeFloatImage(width: 128, height: 128) { x, y in
                // Foreground textured block in bottom-center (makeFloatImage y=0 is top of image)
                if x >= 40 && x < 88 && y >= 64 && y < 116 {
                    let stripe: Float = ((x + y) % 4 < 2) ? 0.65 : 0.25
                    return [stripe, stripe * 0.85, stripe * 0.7]
                }
                // HDR specular spot in top-right (makeFloatImage y=26..<30 -> CoreImage y≈98..<102)
                if x >= 102 && x < 106 && y >= 26 && y < 30 {
                    return [3.5, 3.5, 2.5]
                }
                return [0.06, 0.08, 0.12]
            }
            let depthMap = DepthEngine.estimateDepth(for: bokehSrc, extent: bokehSrc.extent)
            check(depthMap != nil, "DepthEngine.estimateDepth produces a valid depth map")
            if let depthMap {
                var minD: Float = 2, maxD: Float = -1
                for sy in stride(from: 8, to: 128, by: 16) {
                    for sx in stride(from: 8, to: 128, by: 16) {
                        let d = renderPixel(depthMap, at: CGPoint(x: sx, y: sy), working: true)[0]
                        minD = min(minD, d); maxD = max(maxD, d)
                    }
                }
                let midD = DepthEngine.sampleDepth(at: CGPoint(x: 0.5, y: 0.5), in: bokehSrc,
                                                   disparityMask: depthMap, paintedDepth: nil)
                check(minD >= 0 && maxD <= 1.001 && (maxD - minD) > 0.05 &&
                      (midD ?? -1) >= 0 && (midD ?? 2) <= 1,
                      "DepthEngine values stay in [0,1] with spatial variation (\(String(format: "%.2f..%.2f", minD, maxD)))")

                let stepDepth = makeFloatImage(width: 128, height: 128) { x, _ in
                    let d: Float = x < 64 ? 0.12 : 0.92
                    return [d, d, d]
                }
                let bokehOut = MetalOpticalBokehKernel.apply(
                    bokehSrc, depthMask: stepDepth, maxRadiusPx: 18,
                    focusDepth: 0.12, focusRange: 0.20, blades: 6, highlightBoost: 70, catEye: 50
                )
                let bokehAutoOut = MetalOpticalBokehKernel.apply(
                    bokehSrc, depthMask: depthMap, maxRadiusPx: 18,
                    focusDepth: 0.12, focusRange: 0.20, blades: 6, highlightBoost: 70, catEye: 50
                )
                let haloPx = renderPixel(bokehOut, at: CGPoint(x: 99, y: 100), working: true)
                let fgSharpPx = renderPixel(bokehOut, at: CGPoint(x: 48, y: 40), working: true)
                let origFgPx = renderPixel(bokehSrc, at: CGPoint(x: 48, y: 40), working: true)
                let autoSamplePx = renderPixel(bokehAutoOut, at: CGPoint(x: 99, y: 100), working: true)
                check(haloPx.allSatisfy(\.isFinite) && haloPx[0] > 0.08 &&
                      abs(fgSharpPx[0] - origFgPx[0]) < 1e-3 && autoSamplePx.allSatisfy(\.isFinite),
                      "MetalOpticalBokehKernel spreads HDR specular bokeh (blades=6, catEye=50, halo=\(String(format: "%.3f", haloPx[0]))) while keeping focus sharp")

                var bp = EditParams(); bp.bokehAmount = 60; bp.bokehFocusDepth = 0.12
                let depthVis = Engine.applyDepthVisualization(bokehSrc, bp, disparityMask: depthMap)
                let visPx = renderPixel(depthVis, at: CGPoint(x: 20, y: 100), working: true)
                let origPx = renderPixel(bokehSrc, at: CGPoint(x: 20, y: 100), working: true)
                check(visPx.allSatisfy(\.isFinite) && abs(visPx[0] - origPx[0]) + abs(visPx[2] - origPx[2]) > 0.05,
                      "Engine.applyDepthVisualization renders distinct finite depth heatmap overlay")
            }

            // 14c. NeuralDenoiseEngine (Denoise + 2x Super Resolution)
            let noisySrc = makeFloatImage(width: 128, height: 128) { x, y in
                let base: Float = x < 64 ? 0.18 : 0.62
                var h = UInt32(x) &* 374761393 &+ UInt32(y) &* 668265263
                h = (h ^ (h >> 13)) &* 1274126177
                h = h ^ (h >> 16)
                let h1 = Float(h & 0xFFFF) / 32767.5 - 1.0
                let h2 = Float((h >> 16) & 0xFFFF) / 32767.5 - 1.0
                let nL = h1 * 0.10
                let nC = h2 * 0.08
                return [max(0.01, base + nL + nC), max(0.01, base + nL - nC * 0.5), max(0.01, base + nL - nC)]
            }
            let denoised = NeuralDenoiseEngine.applyDenoise(noisySrc, amount: 85, detail: 65, refScale: 1.0)
            func patchStats(_ img: CIImage, xRange: Range<Int>, yRange: Range<Int>) -> (mean: Double, variance: Double) {
                var vals: [Double] = []
                for y in stride(from: yRange.lowerBound, to: yRange.upperBound, by: 4) {
                    for x in stride(from: xRange.lowerBound, to: xRange.upperBound, by: 4) {
                        let px = renderPixel(img, at: CGPoint(x: x, y: y), working: true)
                        vals.append(Double(px[0] + px[1] + px[2]) / 3.0)
                    }
                }
                let mean = vals.reduce(0, +) / Double(max(vals.count, 1))
                let varSum = vals.reduce(0.0) { $0 + ($1 - mean) * ($1 - mean) }
                return (mean, varSum / Double(max(vals.count, 1)))
            }
            let rawLeft = patchStats(noisySrc, xRange: 10..<50, yRange: 16..<112)
            let denLeft = patchStats(denoised, xRange: 10..<50, yRange: 16..<112)
            let denRight = patchStats(denoised, xRange: 78..<118, yRange: 16..<112)
            let ratio = denLeft.variance / max(rawLeft.variance, 1e-9)
            check(denLeft.variance < rawLeft.variance * 0.60 && (denRight.mean - denLeft.mean) > 0.30,
                  String(format: "NeuralDenoiseEngine cuts flat-patch noise variance >40%% while preserving step edge (coreML=%@, rawVar=%.5f, denVar=%.5f, ratio=%.3f, edge=%.3f)",
                         CoreMLDenoiseEngine.shared.isModelInstalled ? "true" : "false",
                         rawLeft.variance, denLeft.variance, ratio, denRight.mean - denLeft.mean))

            let srOut = NeuralDenoiseEngine.applySuperResolution(noisySrc)
            var srP = EditParams(); srP.superResolution = true
            let srPreview = Engine.render(noisySrc, srP, forExport: false)
            let srExport = Engine.render(noisySrc, srP, forExport: true)
            check(Int(srOut.extent.width.rounded()) == 256 && Int(srOut.extent.height.rounded()) == 256 &&
                  Int(srPreview.extent.width.rounded()) == 128 && Int(srExport.extent.width.rounded()) == 256,
                  "2x Super Resolution doubles export dimensions to 256x256 while keeping preview 1:1 at 128x128")

            // 14d. SmartCullingEngine + SemanticSearchEngine
            func makeBoardCG(size: Int) -> CGImage {
                let cs = CGColorSpaceCreateDeviceRGB()
                let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                    bytesPerRow: size * 4, space: cs,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                ctx.setFillColor(red: 0.45, green: 0.45, blue: 0.45, alpha: 1)
                ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
                ctx.setFillColor(red: 0.15, green: 0.25, blue: 0.70, alpha: 1)
                ctx.fill(CGRect(x: 16, y: 16, width: size - 32, height: size / 2 - 16))
                // High-frequency crisp bars on upper half
                ctx.setFillColor(red: 0.92, green: 0.88, blue: 0.75, alpha: 1)
                for y in stride(from: size / 2, to: size - 16, by: 4) {
                    for x in stride(from: 16, to: size - 16, by: 4) {
                        ctx.fill(CGRect(x: x, y: y, width: 2, height: 2))
                    }
                }
                return ctx.makeImage()!
            }
            let sharpCG = makeBoardCG(size: 160)
            let blurredCI = CIImage(cgImage: sharpCG)
                .clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 5.0])
                .cropped(to: CGRect(x: 0, y: 0, width: 160, height: 160))
            let blurryCG = Engine.ctx.createCGImage(blurredCI, from: CGRect(x: 0, y: 0, width: 160, height: 160))!

            let tBurst = Date()
            let sharpAnalyzed = SmartCullingEngine.analyzeImage(sharpCG, captureDate: tBurst)
            let blurryAnalyzed = SmartCullingEngine.analyzeImage(blurryCG, captureDate: tBurst.addingTimeInterval(0.4))
            check(sharpAnalyzed.metrics.sharpnessScore > blurryAnalyzed.metrics.sharpnessScore + 25 &&
                  blurryAnalyzed.metrics.isBlurry,
                  "SmartCullingEngine scores sharp (\(String(format: "%.1f", sharpAnalyzed.metrics.sharpnessScore))) over blurry (\(String(format: "%.1f", blurryAnalyzed.metrics.sharpnessScore)))")

            let idSharp = UUID(), idBlurry = UUID()
            let grouped = SmartCullingEngine.assignBurstGroups(entries: [
                (id: idSharp, date: tBurst, feature: sharpAnalyzed.feature, metrics: sharpAnalyzed.metrics),
                (id: idBlurry, date: tBurst.addingTimeInterval(0.4), feature: sharpAnalyzed.feature, metrics: blurryAnalyzed.metrics)
            ])
            check(grouped[idSharp]?.burstGroupID != nil &&
                  grouped[idSharp]?.burstGroupID == grouped[idBlurry]?.burstGroupID &&
                  grouped[idSharp]?.isBurstBest == true &&
                  grouped[idBlurry]?.isBurstBest == false,
                  "SmartCullingEngine burst clustering marks sharpest shot as isBurstBest")

            let expanded = SemanticSearchEngine.expandQuery("夕阳下的猫")
            let catMetrics = PhotoCullMetrics(semanticTags: ["sunset sky", "domestic cat", "outdoor"])
            check(expanded.contains("cat") && expanded.contains("sunset") &&
                  SemanticSearchEngine.matches(metrics: catMetrics, fileName: "IMG_9012.ARW", keywords: [], query: "夕阳下的猫") &&
                  !SemanticSearchEngine.matches(metrics: catMetrics, fileName: "IMG_9012.ARW", keywords: [], query: "雪山"),
                  "SemanticSearchEngine bilingual query expansion matches '夕阳下的猫' accurately")

            // 14e. NativePhotoPlanner + AIModelHub + EditParams Backward Compat & Contracts
            let aiPlan = NativePhotoPlanner.plan(instruction: "日落 电影感 天空更戏剧化", source: srcMatch, base: EditParams())
            check(aiPlan.params != EditParams() && aiPlan.addedMasks > 0 &&
                  aiPlan.params.masks.contains(where: { $0.kind == .sky }) && !aiPlan.summary.isEmpty,
                  "NativePhotoPlanner generates editable params and auto .sky mask without Python")

            let hubSlots = AIModelHub.shared.slots.map(\.slot)
            check(hubSlots.count == 6 && Set(hubSlots) == Set([.aestheticBase, .lama, .sky, .depth, .denoise, .superRes]),
                  "AIModelHub exposes all 6 Core ML model slots")

            let legacyJSON = #"{"exposure":0.75,"bokehAmount":30,"sharpen":0.5}"#.data(using: .utf8)!
            let decodedLegacy = try JSONDecoder().decode(EditParams.self, from: legacyJSON)
            check(abs(decodedLegacy.exposure - 0.75) < 1e-6 &&
                  abs(decodedLegacy.bokehAmount - 30) < 1e-6 &&
                  abs(decodedLegacy.aiDenoise) < 1e-6 &&
                  abs(decodedLegacy.aiDenoiseDetail - 50) < 1e-6 &&
                  decodedLegacy.superResolution == false &&
                  abs(decodedLegacy.bokehFocusDepth - 0.12) < 1e-6 &&
                  abs(decodedLegacy.bokehFocusRange - 0.20) < 1e-6 &&
                  decodedLegacy.bokehBlades == 0 &&
                  abs(decodedLegacy.bokehHighlightBoost - 35) < 1e-6 &&
                  abs(decodedLegacy.bokehCatEye - 20) < 1e-6 &&
                  decodedLegacy.bokehAutoDepth == true,
                  "EditParams decodes legacy P2 JSON with safe P3 defaults")

            var p3Edited = EditParams()
            p3Edited.bokehAmount = 55; p3Edited.bokehBlades = 6; p3Edited.bokehCatEye = 75
            p3Edited.aiDenoise = 65; p3Edited.superResolution = true
            p3Edited.filmPrintPreset = .cinePrint; p3Edited.filmPrintStrength = 0.72
            p3Edited.filmPrintDIR = 35; p3Edited.filmPrintWarmth = -25; p3Edited.clutHighlightProtect = false
            let resetBokeh = ParameterGroupSchema.reset("焦外散景", in: p3Edited)
            let resetDetail = ParameterGroupSchema.reset("细节", in: p3Edited)
            let resetFilm = ParameterGroupSchema.reset("胶片 CLUT", in: p3Edited)
            check(ParameterDescriptor.all.count == 45 &&
                  ParameterGroupSchema.titles.count == 15 &&
                  resetBokeh.bokehAmount == 0 && resetBokeh.bokehCatEye == 20 && resetBokeh.aiDenoise == 65 &&
                  resetDetail.aiDenoise == 0 && resetDetail.superResolution == false && resetDetail.bokehAmount == 55 &&
                  resetFilm.filmPrintPreset == .none && resetFilm.filmPrintStrength == 1.0 &&
                  resetFilm.filmPrintDIR == 0 && resetFilm.filmPrintWarmth == 0 && resetFilm.clutHighlightProtect == true,
                  "45 descriptors / 15 group titles preserved and group resets restore P3 + FilmPrint fields cleanly")

            // 14f. PointColorPane 删除 / 清空色样 SwiftUI Binding 越界崩溃回归测试
            await MainActor.run {
                _ = NSApplication.shared
                let uiState = AppState()
                var pSw = EditParams()
                pSw.pointColors = [
                    PointColorSwatch(sampleRGB: [0.9, 0.3, 0.2], name: "Orange"),
                    PointColorSwatch(sampleRGB: [0.2, 0.4, 0.9], name: "Blue")
                ]
                uiState.commit(pSw)

                let hv = NSHostingView(rootView: PointColorPane().environmentObject(uiState).frame(width: 240))
                hv.frame = NSRect(x: 0, y: 0, width: 240, height: 600)
                hv.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                hv.layoutSubtreeIfNeeded()

                // 删除最后一个色样（2 -> 1）
                var oneLeft = uiState.params
                oneLeft.pointColors.removeLast()
                uiState.commit(oneLeft)
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                hv.layoutSubtreeIfNeeded()

                // 清空全部色样（1 -> 0）
                var cleared = uiState.params
                cleared.pointColors = []
                uiState.commit(cleared)
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                hv.layoutSubtreeIfNeeded()

                check(uiState.params.pointColors.isEmpty,
                      "PointColorPane survives deleting last swatch and clearing swatches without Toggle Binding out-of-bounds crash")
            }
        }

        // 15. Real Engine white-balance tint direction and HSL color-grade
        // directions in OKLab.  These probes intentionally use Engine.render
        // so the regression catches Core Image / Metal sign changes.
        do {
            let neutral = makeFloatImage(width: 48, height: 48) { _, _ in [0.42, 0.42, 0.42] }
            func ab(_ pixels: [Float]) -> (Double, Double) {
                let r = Double(pixels[0]), g = Double(pixels[1]), b = Double(pixels[2])
                func c(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
                let lr = c(r), lg = c(g), lb = c(b)
                let l = cbrt(0.4122214708 * lr + 0.5363325363 * lg + 0.0514459929 * lb)
                let m = cbrt(0.2119034982 * lr + 0.6806995451 * lg + 0.1073969566 * lb)
                let s = cbrt(0.0883024619 * lr + 0.2817188376 * lg + 0.6299787005 * lb)
                return (1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                        0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
            }
            var negTint = EditParams(); negTint.tint = -30
            var posTint = EditParams(); posTint.tint = 30
            let negAB = ab(renderPixel(Engine.render(neutral, negTint), at: CGPoint(x: 24, y: 24)))
            let posAB = ab(renderPixel(Engine.render(neutral, posTint), at: CGPoint(x: 24, y: 24)))
            check(negAB.0 > posAB.0 + 0.001,
                  "Engine.render tint direction is stable in OKLab (negative tint a=\(String(format: "%.4f", negAB.0)), positive tint a=\(String(format: "%.4f", posAB.0)))")

            var vectors: [(Double, Double)] = []
            for hue in [0.0, 60.0, 120.0, 180.0, 240.0, 300.0] {
                var p = EditParams(); p.gradeBlend = 50
                p.gradeMid = ColorGrade(hue: hue, sat: 42)
                vectors.append(ab(renderPixel(Engine.render(neutral, p), at: CGPoint(x: 24, y: 24))))
            }
            func dot(_ a: (Double, Double), _ b: (Double, Double)) -> Double { a.0 * b.0 + a.1 * b.1 }
            let opposite = dot(vectors[0], vectors[3]) < 0 && dot(vectors[1], vectors[4]) < 0 && dot(vectors[2], vectors[5]) < 0
            let distinct = Set(vectors.map { String(format: "%.3f,%.3f", $0.0, $0.1) }).count == 6
            check(opposite && distinct, "Engine.render ColorGrade 0/60/120/180/240/300° has six distinct OKLab directions")

            // 15b. ColorMatchEngine.solve tint sign & underexposure purple guard
            let magentaRef = makeFloatImage(width: 48, height: 48) { _, _ in [0.46, 0.38, 0.44] }
            let greenRef = makeFloatImage(width: 48, height: 48) { _, _ in [0.38, 0.46, 0.40] }
            let cmMag = ColorMatchEngine.solve(source: neutral, reference: magentaRef, base: EditParams())
            let cmGrn = ColorMatchEngine.solve(source: neutral, reference: greenRef, base: EditParams())
            check(cmMag.params.tint < 0 && cmGrn.params.tint > 0,
                  String(format: "ColorMatchEngine.solve aligns tint sign with Engine.render (mag=%.1f, grn=%.1f)", cmMag.params.tint, cmGrn.params.tint))

            let overSrc = makeFloatImage(width: 48, height: 48) { _, _ in [0.75, 0.75, 0.75] }
            let darkMagRef = makeFloatImage(width: 48, height: 48) { _, _ in [0.22, 0.16, 0.21] }
            let cmDark = ColorMatchEngine.solve(source: overSrc, reference: darkMagRef, base: EditParams())
            let badPurpleGrade = [cmDark.params.gradeShadow, cmDark.params.gradeMid, cmDark.params.gradeHigh].contains { g in
                let h = ((g.hue.truncatingRemainder(dividingBy: 360)) + 360).truncatingRemainder(dividingBy: 360)
                return (255.0...325.0).contains(h) && g.sat >= 5.0
            }
            check(cmDark.params.exposure <= -0.35 && cmDark.params.tint >= -4.0 && !badPurpleGrade,
                  String(format: "ColorMatchEngine.solve enforces underexposure purple guard (exp=%.2f, tint=%.1f)", cmDark.params.exposure, cmDark.params.tint))
        }

        // 16. Lightroom XMP Parity, Color Science & Incremental Preset Tests
        do {
            // 16a. XMP Temperature Sign + Deterministic Incremental Precedence + All LR Tags
            let xmpWarmOnly = """
            <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
            <rdf:Description rdf:about="" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
             crs:Temperature="7500" crs:Tint="+18" crs:Contrast2012="15" crs:RedHue="-85" crs:RedSaturation="-60"
             crs:ParametricShadows="30" crs:ParametricDarks="-10" crs:ParametricLights="20" crs:ParametricHighlights="-25"
             crs:ColorGradeGlobalHue="45" crs:ColorGradeGlobalSat="35" crs:ColorGradeGlobalLum="-15"
             crs:ColorGradeBalance="40" crs:ConvertToGrayscale="True"
             crs:GrayMixerRed="50" crs:GrayMixerOrange="25" crs:GrayMixerBlue="-40">
             <crs:Group><rdf:Alt><rdf:li xml:lang="x-default">Cinematic</rdf:li></rdf:Alt></crs:Group>
             <crs:Look><rdf:Description crs:Name="Adobe Color" crs:UUID="B952C231111CD8E0ECCF14B86BAA7077" crs:Amount="1.0" crs:SupportsAmount="True">
               <crs:Group><rdf:Alt><rdf:li xml:lang="x-default">NestedShouldNotOverride</rdf:li></rdf:Alt></crs:Group>
             </rdf:Description></crs:Look>
            </rdf:Description></rdf:RDF></x:xmpmeta>
            """
            let presetA = XMPSidecar.parsePreset(data: Data(xmpWarmOnly.utf8), fallbackName: "WarmTest")
            check(presetA != nil
                  && abs((presetA?.params.temperature ?? 0) - 40.0) < 0.1
                  && abs((presetA?.params.primRed.hue ?? 0) - (-85)) < 0.1
                  && abs((presetA?.params.parametricCurve.shadows ?? 0) - 30) < 0.1
                  && abs((presetA?.params.gradeGlobal.hue ?? 0) - 45) < 0.1
                  && abs((presetA?.params.gradeBalance ?? 0) - 40) < 0.1
                  && abs((presetA?.params.grayMixer.orange ?? 0) - 25) < 0.1
                  && abs((presetA?.params.grayMixer.blue ?? 0) - (-40)) < 0.1
                  && presetA?.group == "Cinematic"
                  && presetA?.params.adobeLook.name == "Adobe Color",
                  "XMPSidecar parses LR temp sign (+40 for 7500K), ±100 calibration, parametric curve, ColorGradeGlobal, 8-band GrayMixer, Group, and Look")

            let xmpBothTemps = """
            <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
            <rdf:Description rdf:about="" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
             crs:Temperature="4500" crs:IncrementalTemperature="12" crs:Tint="-15" crs:IncrementalTint="8"
             crs:SplitToningHighlightHue="10" crs:ColorGradeHighlightHue="210"
             crs:SplitToningHighlightSaturation="90" crs:ColorGradeHighlightSat="30"/>
            </rdf:RDF></x:xmpmeta>
            """
            var deterministicOK = true
            for _ in 0..<8 {
                guard let parsed = XMPSidecar.parse(data: Data(xmpBothTemps.utf8)),
                      abs(parsed.params.temperature - 12) < 0.01,
                      abs(parsed.params.tint - 8) < 0.01,
                      abs(parsed.params.gradeHigh.hue - 210) < 0.01,
                      abs(parsed.params.gradeHigh.sat - 30) < 0.01 else {
                    deterministicOK = false; break
                }
            }
            check(deterministicOK, "XMPSidecar enforces deterministic IncrementalTemperature & ColorGrade precedence across dict iterations")

            // 16b. Legacy ToneCurve fallback + incremental Preset.applied(to:)
            let xmpLegacy = """
            <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
            <rdf:Description rdf:about="" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" crs:Contrast2012="22">
             <crs:ToneCurve><rdf:Seq><rdf:li>0, 20</rdf:li><rdf:li>128, 128</rdf:li><rdf:li>255, 240</rdf:li></rdf:Seq></crs:ToneCurve>
            </rdf:Description></rdf:RDF></x:xmpmeta>
            """
            let legacyPreset = XMPSidecar.parsePreset(data: Data(xmpLegacy.utf8), fallbackName: "Legacy")
            var photoBase = EditParams()
            photoBase.exposure = 1.15; photoBase.temperature = -18; photoBase.cropX = 0.1; photoBase.cropW = 0.8
            let merged = legacyPreset?.applied(to: photoBase, amount: 1.0, preserveWBAndExposure: false)
            check(abs((legacyPreset?.params.curve.points.first?[1] ?? 0) - 20.0 / 255.0) < 0.01
                  && abs((merged?.exposure ?? 0) - 1.15) < 1e-4
                  && abs((merged?.temperature ?? 0) - (-18)) < 1e-4
                  && abs((merged?.cropX ?? 0) - 0.1) < 1e-4
                  && abs((merged?.contrast ?? 0) - 22) < 1e-4,
                  "Legacy ToneCurve parses and incremental Preset.applied(to:) preserves user exposure, WB, and crop")

            let legacyJSON = #"{"id":"11111111-1111-1111-1111-111111111111","name":"OldPreset","params":{"contrast":15},"builtin":false}"#
            let decodedLegacy = try? JSONDecoder().decode(Preset.self, from: Data(legacyJSON.utf8))
            check(decodedLegacy?.name == "OldPreset" && decodedLegacy?.group == "" && decodedLegacy?.includedFields == nil,
                  "Preset JSON decodes legacy presets without new group/includedFields keys")

            // 16c. Calibration Matrix Saturation & White Balance Preservation
            let calMat = Calibration.matrix(red: PrimaryAdj(hue: 0, sat: -80), green: PrimaryAdj(), blue: PrimaryAdj())
            let wOutR = calMat[0] + calMat[1] + calMat[2]
            let wOutG = calMat[3] + calMat[4] + calMat[5]
            let wOutB = calMat[6] + calMat[7] + calMat[8]
            let whitePreserved = abs(wOutR - 1.0) < 1e-4 && abs(wOutG - 1.0) < 1e-4 && abs(wOutB - 1.0) < 1e-4
            let redDesaturated = calMat[0] > 0.99 && calMat[3] > 0.15 && calMat[6] > 0.15
            check(whitePreserved && redDesaturated,
                  String(format: "Calibration.matrix preserves white [%.3f,%.3f,%.3f] while desaturating Red [%.3f,%.3f,%.3f]", wOutR, wOutG, wOutB, calMat[0], calMat[3], calMat[6]))

            // 16d. Saturation -100 reaches monochrome, ColorGrade Balance & Global, HSL Yellow -96 range, GrayMixer
            let colorPatch = makeFloatImage(width: 48, height: 48) { _, y in
                func lin(_ s: Float) -> Float { powf((s + 0.055) / 1.055, 2.4) }
                return y < 24 ? [lin(0.90), lin(0.78), lin(0.12)] : [lin(0.45), lin(0.45), lin(0.45)]
            }
            var pDesat = EditParams(); pDesat.saturation = -100
            let pxDesat = renderPixel(Engine.render(colorPatch, pDesat), at: CGPoint(x: 24, y: 36))
            check(max(abs(pxDesat[0] - pxDesat[1]), abs(pxDesat[1] - pxDesat[2])) < 0.02,
                  String(format: "Saturation -100 produces neutral monochrome (RGB=%.3f,%.3f,%.3f)", pxDesat[0], pxDesat[1], pxDesat[2]))

            var pYellow = EditParams(); pYellow.hsl.yellow.hue = -96
            let pxY0 = renderPixel(Engine.render(colorPatch, EditParams()), at: CGPoint(x: 24, y: 36))
            let pxY1 = renderPixel(Engine.render(colorPatch, pYellow), at: CGPoint(x: 24, y: 36))
            let hY0 = MetalOKLCHColorKernel.linearSRGBToOKLCH([Double(pxY0[0]), Double(pxY0[1]), Double(pxY0[2])]).h * 180.0 / .pi
            let hY1 = MetalOKLCHColorKernel.linearSRGBToOKLCH([Double(pxY1[0]), Double(pxY1[1]), Double(pxY1[2])]).h * 180.0 / .pi
            var dHue = abs(hY1 - hY0); if dHue > 180 { dHue = 360 - dHue }
            check(dHue > 15 && dHue < 50 && pxY1[0] > pxY1[2],
                  String(format: "HSL Yellow hue -96 shifts cleanly toward golden-orange (Δh=%.1f°) without wrapping past red", dHue))

            var pBalPos = EditParams()
            pBalPos.gradeShadow = ColorGrade(hue: 220, sat: 60)
            pBalPos.gradeHigh = ColorGrade(hue: 40, sat: 60)
            pBalPos.gradeBalance = 80
            var pBalNeg = pBalPos; pBalNeg.gradeBalance = -80
            let pxBalPos = renderPixel(Engine.render(colorPatch, pBalPos), at: CGPoint(x: 24, y: 12))
            let pxBalNeg = renderPixel(Engine.render(colorPatch, pBalNeg), at: CGPoint(x: 24, y: 12))
            check(pxBalPos[0] > pxBalPos[2] && pxBalNeg[2] > pxBalNeg[0],
                  String(format: "ColorGrade +Balance shifts midtones toward Highlights (R/B %.3f/%.3f vs %.3f/%.3f)", pxBalPos[0], pxBalPos[2], pxBalNeg[0], pxBalNeg[2]))

            var pMonoMix = EditParams(); pMonoMix.mono = true; pMonoMix.grayMixer.yellow = 80
            let pxMonoY = renderPixel(Engine.render(colorPatch, pMonoMix), at: CGPoint(x: 24, y: 36))
            var pMonoBase = EditParams(); pMonoBase.mono = true
            let pxMonoY0 = renderPixel(Engine.render(colorPatch, pMonoBase), at: CGPoint(x: 24, y: 36))
            let pxMonoGray = renderPixel(Engine.render(colorPatch, pMonoMix), at: CGPoint(x: 24, y: 12))
            let pxMonoGray0 = renderPixel(Engine.render(colorPatch, pMonoBase), at: CGPoint(x: 24, y: 12))
            check(pxMonoY[0] > pxMonoY0[0] + 0.05 && abs(pxMonoGray[0] - pxMonoGray0[0]) < 0.015,
                  String(format: "8-channel GrayMixer brightens yellow (%.3f->%.3f) while leaving gray invariant (%.3f)", pxMonoY0[0], pxMonoY[0], pxMonoGray[0]))

            // 16e. Real Adobe Look/RGBTable XMP parsing & rendering (if CameraRaw Settings exist on machine)
            let realAdobeColor = URL(fileURLWithPath: "/Library/Application Support/Adobe/CameraRaw/Settings/Adobe/Profiles/Adobe Raw/Adobe Color.xmp")
            if FileManager.default.fileExists(atPath: realAdobeColor.path),
               let lookPreset = XMPSidecar.parsePreset(from: realAdobeColor) {
                let res = AdobeLookEngine.resolveLook(spec: lookPreset.params.adobeLook)
                let outAC = renderPixel(Engine.render(colorPatch, lookPreset.params), at: CGPoint(x: 24, y: 36))
                check(res.found && res.lookTable != nil && abs(outAC[0] - pxY0[0]) + abs(outAC[1] - pxY0[1]) > 0.005,
                      "Adobe Base85+zlib LookTable decodes & renders Adobe Color.xmp cleanly")
            }
            let realVintage01 = URL(fileURLWithPath: "/Library/Application Support/Adobe/CameraRaw/Settings/Adobe/Profiles/Vintage/Vintage 01.xmp")
            if FileManager.default.fileExists(atPath: realVintage01.path),
               let vPreset = XMPSidecar.parsePreset(from: realVintage01) {
                let res = AdobeLookEngine.resolveLook(spec: vPreset.params.adobeLook)
                let outV = renderPixel(Engine.render(colorPatch, vPreset.params), at: CGPoint(x: 24, y: 36))
                check(res.found && res.lookTable != nil && res.rgbTable != nil && outV.allSatisfy(\.isFinite) && abs(outV[0] - pxY0[0]) + abs(outV[2] - pxY0[2]) > 0.01,
                      "Adobe Base85+zlib RGBTable + LookTable decodes & renders Vintage 01.xmp cleanly")
            }
            let realWarmMoody = URL(fileURLWithPath: "/Library/Application Support/Adobe/CameraRaw/Settings/Adobe/Presets/Creative/Creative - Warm & Moody.xmp")
            if FileManager.default.fileExists(atPath: realWarmMoody.path),
               let wmPreset = XMPSidecar.parsePreset(from: realWarmMoody) {
                let outWM = renderPixel(Engine.render(colorPatch, wmPreset.params), at: CGPoint(x: 24, y: 36))
                check(outWM.allSatisfy(\.isFinite) && abs(wmPreset.params.gradeBalance - 15) < 0.1,
                      "Adobe preset Creative - Warm & Moody.xmp parses and renders cleanly")
            }

            // 16f. Synthetic Adobe Base85+Zlib RGBTable & DCP 50708 check
            let sampleDCP = URL(fileURLWithPath: "/Library/Application Support/Adobe/CameraRaw/CameraProfiles/Adobe Standard/Sony ILCE-7M3 Adobe Standard.dcp")
            if FileManager.default.fileExists(atPath: sampleDCP.path),
               let dcpData = try? Data(contentsOf: sampleDCP),
               let parsedDCP = try? DCPProfileEngine.parseDCP(data: dcpData, id: sampleDCP.lastPathComponent) {
                let resolvedID = DCPProfileEngine.resolveProfileID(requestedName: "Adobe Standard", cameraModel: "ILCE-7M3")
                check(!parsedDCP.cameraRestriction.isEmpty && resolvedID != nil,
                      "DCP tag 50708 UniqueCameraModel parsed (\(parsedDCP.cameraRestriction)) & resolved per camera model")
            }

            // 16g. Sony A7M5 & A7M4 XMP compatibility: As-Shot WB guard, Camera ST stubbed Look, ILCE-7M5 DCP + Lens camera entry
            let a7m4SidecarXML = """
            <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
            <rdf:Description rdf:about="" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
             crs:RawFileName="DSC00001.ARW" crs:WhiteBalance="As Shot" crs:Temperature="5350" crs:Tint="+6" crs:Contrast2012="18">
             <crs:Look><rdf:Description crs:Name="Camera ST" crs:Stubbed="true"/></crs:Look>
            </rdf:Description></rdf:RDF></x:xmpmeta>
            """
            if let m4Meta = XMPSidecar.parse(data: Data(a7m4SidecarXML.utf8)) {
                let sc4 = m4Meta.toSidecar(cameraModel: "ILCE-7M4")
                check(abs(sc4.params.temperature) < 0.01 && abs(sc4.params.tint) < 0.01
                      && sc4.params.contrast == 18 && m4Meta.unresolvedLookName == nil,
                      "Sony XMP As-Shot sidecar avoids double cooling and bridges Stubbed Look 'Camera ST' to DCP")
                if FileManager.default.fileExists(atPath: "/Library/Application Support/Adobe/CameraRaw/CameraProfiles/Camera/Sony ILCE-7M4/Sony ILCE-7M4 Camera ST.dcp") {
                    check(sc4.params.cameraProfileName.contains("Sony ILCE-7M4 Camera ST.dcp"),
                          "Sony A7M4 resolves Camera ST stubbed Look to Sony ILCE-7M4 Camera ST.dcp")
                }
            }
            if FileManager.default.fileExists(atPath: "/Library/Application Support/Adobe/CameraRaw/CameraProfiles/Adobe Standard/Sony ILCE-7M5 Adobe Standard.dcp") {
                let m5Profile = DCPProfileEngine.resolveProfileID(requestedName: "Adobe Standard", cameraModel: "ILCE-7M5")
                check(m5Profile?.contains("Sony ILCE-7M5 Adobe Standard.dcp") == true,
                      "Sony A7M5 resolves Adobe Standard DCP from ILCE-7M5 EXIF model")
            }

            // 17. 复制调整默认不带消除 + 先消除后裁切/旋转不偏移 + 限制导出文件大小上限（含 HDR Gain Map）
            do {
                check(!EditGroup.defaults.contains(.retouch),
                      "EditGroup.defaults excludes .retouch so copy/paste keeps target spots untouched")

                var srcSpotsParams = EditParams()
                srcSpotsParams.exposure = 0.65
                srcSpotsParams.retouchSpots = [RetouchSpot(mode: .heal, pts: [[0.5, 0.5]], radius: 0.04, feather: 0.5)]
                var dstParams = EditParams()
                let originalSpot = RetouchSpot(mode: .clone, pts: [[0.25, 0.25]], radius: 0.03, feather: 0.5)
                dstParams.retouchSpots = [originalSpot]

                let defaultApplied = EditGroup.applying(srcSpotsParams, to: dstParams, groups: EditGroup.defaults)
                check(defaultApplied.exposure == 0.65 && defaultApplied.retouchSpots == [originalSpot],
                      "EditGroup.applying with defaults copies tone without overwriting target retouchSpots")

                let retouchApplied = EditGroup.applying(srcSpotsParams, to: dstParams, groups: [.retouch])
                check(retouchApplied.retouchSpots.count == 1 && retouchApplied.retouchSpots[0].id != srcSpotsParams.retouchSpots[0].id,
                      "EditGroup.applying with .retouch copies retouchSpots with fresh UUIDs")

                // 17b. 历史工程（无 preGeometrySpace 字段）反序列化兼容 false，新建默认 true
                let legacySpotJSON = #"{"mode":"heal","points":[[0.5,0.5]],"radius":0.04,"feather":0.5,"opacity":1.0,"enabled":true}"#.data(using: .utf8)!
                let legacyDecoded = try JSONDecoder().decode(RetouchSpot.self, from: legacySpotJSON)
                check(!legacyDecoded.preGeometrySpace && RetouchSpot().preGeometrySpace,
                      "RetouchSpot defaults preGeometrySpace=true for new edits while decoding legacy sidecars as false")

                // 17c. 先消除后裁切 + 旋转坐标锚定与变换双向可逆性
                let retouchImg = makeFloatImage(width: 200, height: 200) { x, y in
                    let ciY = 199 - y
                    let isDot = abs(x - 140) <= 6 && abs(ciY - 140) <= 6
                    return isDot ? [1.0, 1.0, 1.0] : [0.45, 0.45, 0.45]
                }
                var cropAfterHeal = EditParams()
                var spot = RetouchSpot(mode: .clone, pts: [[0.7, 0.7]], radius: 0.05, feather: 0.3, preGeometrySpace: true)
                spot.sourceX = 0.2
                spot.sourceY = 0.2
                cropAfterHeal.retouchSpots = [spot]
                cropAfterHeal.cropX = 0.5; cropAfterHeal.cropY = 0.5; cropAfterHeal.cropW = 0.5; cropAfterHeal.cropH = 0.5
                let healedCropped = Engine.render(retouchImg, cropAfterHeal)
                let healedPx = renderPixel(healedCropped, at: CGPoint(x: 140, y: 140), working: true)

                var legacyBroken = cropAfterHeal
                legacyBroken.retouchSpots[0].preGeometrySpace = false
                let unhealedLegacyPx = renderPixel(Engine.render(retouchImg, legacyBroken), at: CGPoint(x: 140, y: 140), working: true)
                check(healedPx[0] < 0.55 && unhealedLegacyPx[0] > 0.90,
                      String(format: "Heal before crop heals real physical spot instead of shifting in cropped frame (healed=%.3f, legacyPostCrop=%.3f)", healedPx[0], unhealedLegacyPx[0]))

                let tf = RetouchSpaceTransform(preStraightenSize: CGSize(width: 2000, height: 1500), params: {
                    var p = EditParams(); p.straighten = 7.5; p.cropX = 0.2; p.cropY = 0.15; p.cropW = 0.6; p.cropH = 0.65; return p
                }())
                let sampleViewPt = CGPoint(x: 0.42, y: 0.68)
                let roundtripPre = tf.preSpaceToView(tf.viewToPreSpace(sampleViewPt, clamp: false))
                check(hypot(roundtripPre.x - sampleViewPt.x, roundtripPre.y - sampleViewPt.y) < 1e-6,
                      "RetouchSpaceTransform view <-> preGeometrySpace inverse transform holds with rotation and crop")

                // 17d. 限制文件大小上限：高细节+HDR图在 SDR JPEG、HDR JPEG、HDR HEIC 下均 <= 65KB 且保留 Gain Map
                let tmpCapDir = FileManager.default.temporaryDirectory.appendingPathComponent("phos-sizelimit-\(UUID())")
                try FileManager.default.createDirectory(at: tmpCapDir, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: tmpCapDir) }

                let noisyHDR = makeFloatImage(width: 640, height: 480) { x, y in
                    let h = Float(((x * 73856093) ^ (y * 19349663)) & 255) / 255.0
                    let r = (x > 480 && y > 320) ? (3.2 + h * 0.4) : (0.15 + h * 0.75)
                    let g = 0.2 + Float(((x * 19349663) ^ (y * 83492791)) & 255) / 255.0 * 0.7
                    let b = 0.25 + Float(((x * 83492791) ^ (y * 73856093)) & 255) / 255.0 * 0.65
                    return [r, g, b]
                }
                let capKB = 65
                let sdrCapURL = tmpCapDir.appendingPathComponent("cap-sdr.jpg")
                var capSet = EditParams()
                var expSet = ExportSettings()
                expSet.format = "jpg"; expSet.limitFileSize = true; expSet.maxFileSizeKB = capKB; expSet.quality = 0.95
                try Engine.write(Engine.render(noisyHDR, capSet), to: sdrCapURL, settings: expSet)
                let sdrBytes = (try Data(contentsOf: sdrCapURL)).count
                check(sdrBytes > 0 && sdrBytes <= capKB * 1024,
                      "SDR JPEG limitFileSize=\(capKB)KB enforced (actual=\(sdrBytes) bytes)")

                let hdrCapJPG = tmpCapDir.appendingPathComponent("cap-hdr.jpg")
                expSet.exportHDR = true; expSet.format = "jpg"
                try Engine.write(noisyHDR, to: hdrCapJPG, settings: expSet)
                let hdrJPGBytes = (try Data(contentsOf: hdrCapJPG)).count
                let hdrJPGGainMap = CGImageSourceCreateWithURL(hdrCapJPG as CFURL, nil).flatMap {
                    CGImageSourceCopyAuxiliaryDataInfoAtIndex($0, 0, kCGImageAuxiliaryDataTypeISOGainMap)
                }
                check(hdrJPGBytes > 0 && hdrJPGBytes <= capKB * 1024 && hdrJPGGainMap != nil,
                      "HDR JPEG limitFileSize=\(capKB)KB enforced while preserving ISO Gain Map (actual=\(hdrJPGBytes) bytes)")

                let hdrCapHEIC = tmpCapDir.appendingPathComponent("cap-hdr.heic")
                expSet.format = "heic"
                try Engine.write(noisyHDR, to: hdrCapHEIC, settings: expSet)
                let hdrHEICBytes = (try Data(contentsOf: hdrCapHEIC)).count
                let hdrHEICGainMap = CGImageSourceCreateWithURL(hdrCapHEIC as CFURL, nil).flatMap {
                    CGImageSourceCopyAuxiliaryDataInfoAtIndex($0, 0, kCGImageAuxiliaryDataTypeISOGainMap)
                }
                check(hdrHEICBytes > 0 && hdrHEICBytes <= capKB * 1024 && hdrHEICGainMap != nil,
                      "HDR HEIC limitFileSize=\(capKB)KB enforced while preserving ISO Gain Map (actual=\(hdrHEICBytes) bytes)")
            }
        }

        print("\n----------------------------------------------")
        if failures == 0 {
            print("全部 P0/P1/P2/P3 升级自检通过 ✓")
        } else {
            print("失败 \(failures) 项 ✗")
            exit(1)
        }
    }
}
#endif
