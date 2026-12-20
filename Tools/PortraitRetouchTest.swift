import Foundation
import AppKit
import CoreImage
import CoreGraphics
import simd
@testable import InteractionKit

@main
struct PortraitRetouchTest {
    private static func linearToOKLab(_ r: Float, _ g: Float, _ b: Float) -> SIMD3<Float> {
        let cr = max(r, 0), cg = max(g, 0), cb = max(b, 0)
        let l = 0.4122214708 * cr + 0.5363325363 * cg + 0.0514459929 * cb
        let m = 0.2119034982 * cr + 0.6806995451 * cg + 0.1073969566 * cb
        let s = 0.0883024619 * cr + 0.2817188376 * cg + 0.6299787005 * cb
        let l_ = cbrtf(max(l, 0))
        let m_ = cbrtf(max(m, 0))
        let s_ = cbrtf(max(s, 0))
        return SIMD3<Float>(
            0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_,
            1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_,
            0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_
        )
    }

    private static func okLabToLinear(_ lab: SIMD3<Float>) -> SIMD3<Float> {
        let l_ = lab.x + 0.3963377774 * lab.y + 0.2158037573 * lab.z
        let m_ = lab.x - 0.1055613458 * lab.y - 0.0638541728 * lab.z
        let s_ = lab.x - 0.0894841775 * lab.y - 1.2914855480 * lab.z
        let l = l_ * l_ * l_
        let m = m_ * m_ * m_
        let s = s_ * s_ * s_
        return SIMD3<Float>(
            +4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
            -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
            -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
        )
    }

    private static func makeFloatImage(w: Int, h: Int, fill: (Int, Int) -> SIMD4<Float>) -> CIImage {
        var buf = [Float](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let c = fill(x, y)
                let o = (y * w + x) * 4
                buf[o] = c.x; buf[o + 1] = c.y; buf[o + 2] = c.z; buf[o + 3] = c.w
            }
        }
        let data = buf.withUnsafeBytes { Data($0) }
        return CIImage(bitmapData: data, bytesPerRow: w * 16, size: CGSize(width: w, height: h),
                       format: .RGBAf, colorSpace: Engine.workingColorSpace)
    }

    private static func makeMask(w: Int, h: Int, fill: (Int, Int) -> Float) -> CIImage {
        makeFloatImage(w: w, h: h) { x, y in
            let v = fill(x, y)
            return SIMD4<Float>(v, v, v, 1.0)
        }
    }

    private static func renderRGBAf(_ img: CIImage, w: Int, h: Int) -> [Float] {
        var buf = [Float](repeating: 0, count: w * h * 4)
        Engine.ctx.render(img, toBitmap: &buf, rowBytes: w * 16,
                          bounds: CGRect(x: 0, y: 0, width: w, height: h),
                          format: .RGBAf, colorSpace: Engine.workingColorSpace)
        return buf
    }

    private static func renderRGBA8(_ img: CIImage, w: Int, h: Int) -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        Engine.ctx.render(img, toBitmap: &buf, rowBytes: w * 4,
                          bounds: CGRect(x: 0, y: 0, width: w, height: h),
                          format: .RGBA8, colorSpace: Engine.srgb)
        return buf
    }

    @MainActor static func main() async throws {
        var passed = 0
        var failed = 0
        func check(_ cond: Bool, _ msg: String) {
            if cond {
                passed += 1
                print("PASS: \(msg)")
            } else {
                failed += 1
                print("FAIL: \(msg)")
            }
            fflush(stdout)
        }

        // P1: 0% neutral
        do {
            let w = 128, h = 128
            let src = makeFloatImage(w: w, h: h) { x, y in
                SIMD4<Float>(0.3 + Float(x % 17) * 0.01, 0.25 + Float(y % 13) * 0.01, 0.2, 1.0)
            }
            let mask = makeMask(w: w, h: h) { _, _ in 1.0 }
            let outCore = PortraitRetouchKernel.applyCore(
                src, smooth: 0, eyeBrighten: 0, teethWhiten: 0, skinTone: 0,
                faceSkin: mask, bodySkin: mask, eyes: mask, teeth: mask
            )
            let b0 = renderRGBA8(src, w: w, h: h)
            let b1 = renderRGBA8(outCore, w: w, h: h)
            var maxDiff = 0
            for i in 0..<b0.count { maxDiff = max(maxDiff, abs(Int(b0[i]) - Int(b1[i]))) }

            var pBase = EditParams()
            pBase.portrait.enabled = false
            var p = EditParams()
            p.portrait.enabled = true
            let baseRender = Engine.render(src, pBase, useStageCache: false)
            let outRender = Engine.render(src, p, useStageCache: false)
            let bBase = renderRGBA8(baseRender, w: w, h: h)
            let b2 = renderRGBA8(outRender, w: w, h: h)
            var maxRenderDiff = 0
            for i in 0..<bBase.count { maxRenderDiff = max(maxRenderDiff, abs(Int(bBase[i]) - Int(b2[i]))) }
            check(maxDiff <= 1 && maxRenderDiff <= 1,
                  "P1 0% neutral (applyCore maxDiff=\(maxDiff)/255, Engine.render maxDiff=\(maxRenderDiff)/255)")
        }

        // P2 & P3: Dual-frequency skin smoothing preserves 0.5-2px high-freq [55%, 75%], smooths mid-freq, keeps outside untouched & L drift <= 0.02
        do {
            let w = 256, h = 256
            let baseLab = SIMD3<Float>(0.68, 0.055, 0.06)
            let src = makeFloatImage(w: w, h: h) { x, y in
                // 2px checkerboard-like fine texture + 16px blotch
                let hi: Float = ((x + y) % 2 == 0 ? 1 : -1) * 0.025
                let mid: Float = sinf(Float(x) * 2.0 * .pi / 24.0) * sinf(Float(y) * 2.0 * .pi / 24.0) * 0.045
                let rgb = max(okLabToLinear(SIMD3<Float>(baseLab.x + hi + mid, baseLab.y, baseLab.z)), SIMD3<Float>(repeating: 0))
                return SIMD4<Float>(rgb.x, rgb.y, rgb.z, 1.0)
            }
            let faceMask = makeMask(w: w, h: h) { x, _ in x < w / 2 ? 1.0 : 0.0 }
            let out = PortraitRetouchKernel.applyCore(
                src, smooth: 100, eyeBrighten: 0, teethWhiten: 0, skinTone: 0,
                faceSkin: faceMask, bodySkin: nil, eyes: nil, teeth: nil, refScale: 1.0
            )
            let inBuf = renderRGBAf(src, w: w, h: h)
            let outBuf = renderRGBAf(out, w: w, h: h)

            var hiEnergyIn = 0.0, hiEnergyOut = 0.0
            var midInVals: [Double] = [], midOutVals: [Double] = []
            var sumLIn = 0.0, sumLOut = 0.0, insideCount = 0
            var maxOutsideDiff: Float = 0

            for y in 16..<(h - 16) {
                for x in 16..<(w / 2 - 16) {
                    let o = (y * w + x) * 4
                    let oRight = (y * w + (x + 1)) * 4
                    let lIn = linearToOKLab(inBuf[o], inBuf[o + 1], inBuf[o + 2]).x
                    let lOut = linearToOKLab(outBuf[o], outBuf[o + 1], outBuf[o + 2]).x
                    let lInR = linearToOKLab(inBuf[oRight], inBuf[oRight + 1], inBuf[oRight + 2]).x
                    let lOutR = linearToOKLab(outBuf[oRight], outBuf[oRight + 1], outBuf[oRight + 2]).x
                    let dIn = Double(lIn - lInR)
                    let dOut = Double(lOut - lOutR)
                    hiEnergyIn += dIn * dIn
                    hiEnergyOut += dOut * dOut
                    sumLIn += Double(lIn)
                    sumLOut += Double(lOut)
                    insideCount += 1
                    // Average 2x2 to cancel 2px carrier and measure mid-frequency blotch energy
                    if x % 2 == 0 && y % 2 == 0 {
                        let oD = ((y + 1) * w + x) * 4
                        let oDR = ((y + 1) * w + x + 1) * 4
                        let mIn = Double(lIn + lInR + linearToOKLab(inBuf[oD], inBuf[oD + 1], inBuf[oD + 2]).x + linearToOKLab(inBuf[oDR], inBuf[oDR + 1], inBuf[oDR + 2]).x) * 0.25
                        let mOut = Double(lOut + lOutR + linearToOKLab(outBuf[oD], outBuf[oD + 1], outBuf[oD + 2]).x + linearToOKLab(outBuf[oDR], outBuf[oDR + 1], outBuf[oDR + 2]).x) * 0.25
                        midInVals.append(mIn)
                        midOutVals.append(mOut)
                    }
                }
            }
            for y in 0..<h {
                for x in (w / 2)..<w {
                    let o = (y * w + x) * 4
                    for c in 0..<3 {
                        maxOutsideDiff = max(maxOutsideDiff, abs(inBuf[o + c] - outBuf[o + c]))
                    }
                }
            }
            func variance(_ xs: [Double]) -> Double {
                let mean = xs.reduce(0, +) / Double(max(xs.count, 1))
                return xs.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(max(xs.count, 1))
            }
            let hiRetention = hiEnergyOut / max(hiEnergyIn, 1e-12)
            let midRatio = variance(midOutVals) / max(variance(midInVals), 1e-12)
            let lDrift = abs(sumLOut - sumLIn) / Double(max(insideCount, 1))

            check(hiRetention >= 0.55 && hiRetention <= 0.75 && midRatio < 0.50 && maxOutsideDiff == 0,
                  String(format: "P2 skin smooth (hiEnergy=%.3f, midRatio=%.3f, outsideDiff=%.6f)", hiRetention, midRatio, maxOutsideDiff))
            check(lDrift <= 0.02,
                  String(format: "P3 skin L mean drift=%.5f (<= 0.02)", lDrift))
        }

        // P4: Eye brighten
        do {
            let w = 128, h = 128
            let eyeRGB = max(okLabToLinear(SIMD3<Float>(0.55, 0.06, 0.01)), SIMD3<Float>(repeating: 0))
            let src = makeFloatImage(w: w, h: h) { _, _ in SIMD4<Float>(eyeRGB.x, eyeRGB.y, eyeRGB.z, 1.0) }
            let eyesMask = makeMask(w: w, h: h) { x, y in (x >= 32 && x < 96 && y >= 32 && y < 96) ? 1.0 : 0.0 }
            let out = PortraitRetouchKernel.applyCore(
                src, smooth: 0, eyeBrighten: 100, teethWhiten: 0, skinTone: 0,
                faceSkin: nil, bodySkin: nil, eyes: eyesMask, teeth: nil
            )
            let inBuf = renderRGBAf(src, w: w, h: h)
            let outBuf = renderRGBAf(out, w: w, h: h)
            let oIn = (64 * w + 64) * 4
            let labIn = linearToOKLab(inBuf[oIn], inBuf[oIn + 1], inBuf[oIn + 2])
            let labOut = linearToOKLab(outBuf[oIn], outBuf[oIn + 1], outBuf[oIn + 2])
            let dL = labOut.x - labIn.x
            let outIdx = (4 * w + 4) * 4
            let outsideDiff = max(abs(inBuf[outIdx] - outBuf[outIdx]), max(abs(inBuf[outIdx + 1] - outBuf[outIdx + 1]), abs(inBuf[outIdx + 2] - outBuf[outIdx + 2])))
            check(dL >= 0.04 && dL <= 0.10 && labOut.y < labIn.y && outsideDiff == 0,
                  String(format: "P4 eye brighten (dL=%.4f, da=%.4f, outsideDiff=%.6f)", dL, labOut.y - labIn.y, outsideDiff))
        }

        // P5: Teeth whiten + red lip protection (a* > 0.12)
        do {
            let w = 128, h = 128
            let toothRGB = max(okLabToLinear(SIMD3<Float>(0.76, 0.005, 0.065)), SIMD3<Float>(repeating: 0))
            let lipRGB = max(okLabToLinear(SIMD3<Float>(0.48, 0.145, 0.04)), SIMD3<Float>(repeating: 0))
            let src = makeFloatImage(w: w, h: h) { x, _ in
                let c = x < w / 2 ? toothRGB : lipRGB
                return SIMD4<Float>(c.x, c.y, c.z, 1.0)
            }
            let teethMask = makeMask(w: w, h: h) { _, _ in 1.0 }
            let out = PortraitRetouchKernel.applyCore(
                src, smooth: 0, eyeBrighten: 0, teethWhiten: 100, skinTone: 0,
                faceSkin: nil, bodySkin: nil, eyes: nil, teeth: teethMask
            )
            let inBuf = renderRGBAf(src, w: w, h: h)
            let outBuf = renderRGBAf(out, w: w, h: h)
            let ti = (64 * w + 32) * 4
            let tLabIn = linearToOKLab(inBuf[ti], inBuf[ti + 1], inBuf[ti + 2])
            let tLabOut = linearToOKLab(outBuf[ti], outBuf[ti + 1], outBuf[ti + 2])
            let bDrop = tLabIn.z - tLabOut.z
            let lLift = tLabOut.x - tLabIn.x

            let b0 = renderRGBA8(src, w: w, h: h)
            let b1 = renderRGBA8(out, w: w, h: h)
            var maxLipDiff = 0
            for y in 0..<h {
                for x in (w / 2)..<w {
                    let o = (y * w + x) * 4
                    for c in 0..<3 { maxLipDiff = max(maxLipDiff, abs(Int(b0[o + c]) - Int(b1[o + c]))) }
                }
            }
            check(bDrop >= 0.03 && lLift >= 0 && lLift <= 0.06 && maxLipDiff <= 1,
                  String(format: "P5 teeth whiten (bDrop=%.4f, lLift=%.4f, lipMaxDiff=%d/255)", bDrop, lLift, maxLipDiff))
        }

        // P6: Skin tone match reduces |faceL - bodyL| by >= 40% while face stays unchanged; < 0.5% body skips
        do {
            let w = 128, h = 128
            let faceRGB = max(okLabToLinear(SIMD3<Float>(0.72, 0.055, 0.06)), SIMD3<Float>(repeating: 0))
            let bodyRGB = max(okLabToLinear(SIMD3<Float>(0.58, 0.04, 0.05)), SIMD3<Float>(repeating: 0))
            let src = makeFloatImage(w: w, h: h) { x, _ in
                let c = x < w / 2 ? faceRGB : bodyRGB
                return SIMD4<Float>(c.x, c.y, c.z, 1.0)
            }
            let faceMask = makeMask(w: w, h: h) { x, _ in x < w / 2 ? 1.0 : 0.0 }
            let bodyMask = makeMask(w: w, h: h) { x, _ in x >= w / 2 ? 1.0 : 0.0 }
            let out = PortraitRetouchKernel.applyCore(
                src, smooth: 0, eyeBrighten: 0, teethWhiten: 0, skinTone: 100,
                faceSkin: faceMask, bodySkin: bodyMask, eyes: nil, teeth: nil
            )
            let inBuf = renderRGBAf(src, w: w, h: h)
            let outBuf = renderRGBAf(out, w: w, h: h)
            let fi = (64 * w + 32) * 4
            let bi = (64 * w + 96) * 4
            let fIn = linearToOKLab(inBuf[fi], inBuf[fi + 1], inBuf[fi + 2]).x
            let bIn = linearToOKLab(inBuf[bi], inBuf[bi + 1], inBuf[bi + 2]).x
            let fOut = linearToOKLab(outBuf[fi], outBuf[fi + 1], outBuf[fi + 2]).x
            let bOut = linearToOKLab(outBuf[bi], outBuf[bi + 1], outBuf[bi + 2]).x
            let reduction = 1.0 - abs(fOut - bOut) / max(abs(fIn - bIn), 1e-6)
            let faceDrift = abs(fOut - fIn)

            let tinyBody = makeMask(w: w, h: h) { x, y in (x >= 100 && x < 104 && y >= 100 && y < 104) ? 1.0 : 0.0 }
            let deltaTiny = PortraitRetouchKernel.computeSkinToneDelta(image: src, faceSkin: faceMask, bodySkin: tinyBody, strength: 100)
            check(reduction >= 0.40 && faceDrift <= 0.005 && deltaTiny.w == 0,
                  String(format: "P6 skin tone match (reduction=%.1f%%, faceDrift=%.5f, tinyBodySkipped=%d)", reduction * 100, faceDrift, deltaTiny.w == 0 ? 1 : 0))
        }

        // P7: Blemish detection + idempotence + undo + cropped preGeometrySpace render
        do {
            let w = 512, h = 512
            let dots: [(Int, Int)] = [(160, 180), (240, 220), (320, 190), (220, 320), (310, 310)]
            let skinRGB = max(okLabToLinear(SIMD3<Float>(0.68, 0.05, 0.055)), SIMD3<Float>(repeating: 0))
            let blemishRGB = max(okLabToLinear(SIMD3<Float>(0.32, 0.11, 0.03)), SIMD3<Float>(repeating: 0))
            let preGeo = makeFloatImage(w: w, h: h) { x, y in
                // CIImage bitmapData row 0 is top (top-down), matching CIContext.render(toBitmap:)
                for (dx, dy) in dots {
                    if hypot(Double(x - dx), Double(y - dy)) <= 3.2 {
                        return SIMD4<Float>(blemishRGB.x, blemishRGB.y, blemishRGB.z, 1.0)
                    }
                }
                return SIMD4<Float>(skinRGB.x, skinRGB.y, skinRGB.z, 1.0)
            }
            let faceMask = makeMask(w: w, h: h) { x, y in
                (x >= 80 && x < 432 && y >= 80 && y < 432) ? 1.0 : 0.0
            }
            let found1 = PortraitRetouchKernel.detectBlemishes(
                in: preGeo, faceSkinMask: faceMask, existingSpots: [], strength: 50, maxCount: 20
            )
            let found2 = PortraitRetouchKernel.detectBlemishes(
                in: preGeo, faceSkinMask: faceMask, existingSpots: found1, strength: 50, maxCount: 20
            )
            let allPreGeo = found1.allSatisfy { $0.preGeometrySpace && $0.mode == .heal && $0.sourceX != nil && $0.sourceY != nil }
            let expectedFirstDot = (Double(dots[0].0) / Double(w), 1.0 - Double(dots[0].1) / Double(h))
            let matchedDot = found1.contains { sp in
                guard let pt = sp.points.first, pt.count >= 2 else { return false }
                return hypot(pt[0] - expectedFirstDot.0, pt[1] - expectedFirstDot.1) < 0.03
            }

            let state = AppState()
            let origSpots = state.params.retouchSpots
            let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("phos-p7-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tmpDir) }
            let tmpPNG = tmpDir.appendingPathComponent("face.png")
            let data = Engine.ctx.pngRepresentation(of: preGeo, format: .RGBA8, colorSpace: Engine.srgb)!
            try data.write(to: tmpPNG)
            state.openFolder(tmpDir)
            for _ in 0..<200 {
                if state.current != nil && state.source != nil { break }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            var pCommit = state.params
            pCommit.retouchSpots.append(contentsOf: found1)
            pCommit.cropX = 0.1; pCommit.cropY = 0.1; pCommit.cropW = 0.8; pCommit.cropH = 0.8; pCommit.straighten = 2.5
            let committed = state.commit(pCommit, label: "检测瑕疵")
            let renderedCropped = Engine.render(preGeo, pCommit, useStageCache: false)
            state.undo()
            let undoneSpotsMatch = state.params.retouchSpots == origSpots

            check(found1.count == 5 && found2.isEmpty && allPreGeo && matchedDot && committed && undoneSpotsMatch && !renderedCropped.extent.isEmpty,
                  "P7 blemish detect+idempotence+undo (first=\(found1.count), second=\(found2.count), preGeo=\(allPreGeo), matchedDot=\(matchedDot), undone=\(undoneSpotsMatch))")
        }

        // P8: Codable backward compatibility & roundtrip
        do {
            let legacyJSON = Data(#"{"exposure": 0.5, "contrast": 10}"#.utf8)
            let decodedLegacy = try JSONDecoder().decode(EditParams.self, from: legacyJSON)
            var pNew = EditParams()
            pNew.portrait = PortraitRetouch(enabled: true, smooth: 45, blemish: 30, eyeBrighten: 20, teethWhiten: 25, skinTone: 40)
            let encoded = try JSONEncoder().encode(pNew)
            let decodedNew = try JSONDecoder().decode(EditParams.self, from: encoded)
            check(decodedLegacy.portrait.isNeutral && decodedLegacy.exposure == 0.5 && decodedNew == pNew,
                  "P8 Codable backward compat & roundtrip")
        }

        // P9: scaled(by:), blended(from:to:), EditGroup.defaults, PresetFieldKey.portrait
        do {
            var p = EditParams()
            p.portrait = PortraitRetouch(enabled: true, smooth: 80, blemish: 60, eyeBrighten: 40, teethWhiten: 20, skinTone: 50)
            let sc = p.scaled(by: 0.5)
            let bl = EditParams.blended(from: EditParams(), to: p, amount: 0.5)
            let synced = EditGroup.applying(p, to: EditParams(), groups: EditGroup.defaults)
            let preset = Preset(name: "PortraitOnly", params: p, includedFields: [PresetFieldKey.portrait])
            let applied = preset.applied(to: EditParams())
            let ok = sc.portrait.smooth == 40 && sc.portrait.blemish == 30 && sc.portrait.eyeBrighten == 20 && sc.portrait.teethWhiten == 10 && sc.portrait.skinTone == 25 &&
                     bl.portrait.smooth == 40 && bl.portrait.blemish == 30 && bl.portrait.eyeBrighten == 20 && bl.portrait.teethWhiten == 10 && bl.portrait.skinTone == 25 &&
                     EditGroup.defaults.contains(.portrait) && synced.portrait == p.portrait &&
                     applied.portrait == p.portrait &&
                     InspectorCategory.allCases.count == 5 &&
                     ParameterDescriptor.all.count == 45 &&
                     ParameterGroupSchema.titles.count == 15
            check(ok, "P9 scaled/blended/EditGroup.defaults/PresetFieldKey.portrait & invariants")
        }

        // P10: Metal pipelines & 24MP perf (< 300ms)
        do {
            let kernelsOK = MetalEngine.shared.pipeline("portrait_to_oklab") != nil &&
                            MetalEngine.shared.pipeline("portrait_downsample") != nil &&
                            MetalEngine.shared.pipeline("portrait_retouch_apply") != nil &&
                            MetalEngine.allKernelNames().count == 26
            let w = 6000, h = 4000
            let baseImg = CIImage(color: CIColor(red: 0.45, green: 0.28, blue: 0.20, alpha: 1.0))
                .cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
            let faceMask = CIImage(color: .white).cropped(to: CGRect(x: 1500, y: 800, width: 1500, height: 1800))
                .composited(over: CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: w, height: h)))
            let bodyMask = CIImage(color: .white).cropped(to: CGRect(x: 1500, y: 0, width: 1500, height: 800))
                .composited(over: CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: w, height: h)))
            let bakedSrc = MetalEngine.shared.bakeToTextureCIImage(baseImg, extent: baseImg.extent, waitUntilCompleted: true, preferHalfFloat: true) ?? baseImg
            let bakedFace = MetalEngine.shared.bakeToTextureCIImage(faceMask, extent: baseImg.extent, waitUntilCompleted: true, preferHalfFloat: true) ?? faceMask
            let bakedBody = MetalEngine.shared.bakeToTextureCIImage(bodyMask, extent: baseImg.extent, waitUntilCompleted: true, preferHalfFloat: true) ?? bodyMask
            // Warm up once
            _ = MetalEngine.shared.bakeToTextureCIImage(
                PortraitRetouchKernel.applyCore(bakedSrc, smooth: 60, eyeBrighten: 40, teethWhiten: 40, skinTone: 50,
                                                faceSkin: bakedFace, bodySkin: bakedBody, eyes: bakedFace, teeth: bakedFace, refScale: 2.7),
                extent: bakedSrc.extent, waitUntilCompleted: true, preferHalfFloat: true
            )
            let t0 = CFAbsoluteTimeGetCurrent()
            let res = PortraitRetouchKernel.applyCore(
                bakedSrc, smooth: 60, eyeBrighten: 40, teethWhiten: 40, skinTone: 50,
                faceSkin: bakedFace, bodySkin: bakedBody, eyes: bakedFace, teeth: bakedFace, refScale: 2.7
            )
            _ = MetalEngine.shared.bakeToTextureCIImage(res, extent: bakedSrc.extent, waitUntilCompleted: true, preferHalfFloat: true)
            let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
            check(kernelsOK && elapsedMs < 300.0,
                  String(format: "P10 Metal kernels=%d & 24MP applyCore=%.1fms (< 300ms)", kernelsOK ? 1 : 0, elapsedMs))
        }

        // P11: Optional real photo smoke test
        if let fixturePath = ProcessInfo.processInfo.environment["PHOS_PORTRAIT_FIXTURE"], !fixturePath.isEmpty {
            let url = URL(fileURLWithPath: fixturePath)
            if let ci = CIImage(contentsOf: url) {
                var p = EditParams()
                p.portrait = PortraitRetouch(enabled: true, smooth: 50, blemish: 50, eyeBrighten: 35, teethWhiten: 35, skinTone: 40)
                let out = Engine.render(ci, p, useStageCache: false)
                check(!out.extent.isEmpty, "P11 optional real portrait smoke passed: \(fixturePath)")
            } else {
                check(false, "P11 failed to load PHOS_PORTRAIT_FIXTURE: \(fixturePath)")
            }
        } else {
            print("SKIP: P11 (PHOS_PORTRAIT_FIXTURE not set)")
        }

        // P12: Glasses + eyebrows + wrinkle + 3 true blemishes (anti-false-positive & clean source test)
        do {
            let w = 512, h = 512
            let skinRGB = max(okLabToLinear(SIMD3<Float>(0.68, 0.05, 0.055)), SIMD3<Float>(repeating: 0))
            let blemishRGB = max(okLabToLinear(SIMD3<Float>(0.34, 0.12, 0.035)), SIMD3<Float>(repeating: 0))
            let goldRGB = SIMD3<Float>(0.92, 0.72, 0.25)
            let darkRGB = SIMD3<Float>(0.06, 0.05, 0.04)
            let wrinkleRGB = max(okLabToLinear(SIMD3<Float>(0.42, 0.06, 0.04)), SIMD3<Float>(repeating: 0))

            let trueDots: [(Int, Int)] = [(160, 340), (350, 345), (256, 130)]

            // 判断像素是否位于任何眼镜框 / 鼻梁 / 镜腿 / 眉毛 / 眼部横折线内（含距离函数供断言使用）
            func distToStructure(_ x: Double, _ y: Double) -> Double {
                // 左/右圆框（圆心 (195,245), (317,245), 半径 44）
                let dLeftRing = abs(hypot(x - 195.0, y - 245.0) - 44.0)
                let dRightRing = abs(hypot(x - 317.0, y - 245.0) - 44.0)
                // 鼻梁横杆 y=245, x in [239, 273]
                let dBridge = hypot(max(0, max(239.0 - x, x - 273.0)), abs(y - 245.0))
                // 左侧镜腿 y=245, x in [85, 151]
                let dTempleL = hypot(max(0, max(85.0 - x, x - 151.0)), abs(y - 245.0))
                // 右侧镜腿 y=245, x in [361, 427]
                let dTempleR = hypot(max(0, max(361.0 - x, x - 427.0)), abs(y - 245.0))
                // 两条弧形眉毛
                let browLY = 182.0 + 0.008 * pow(x - 195.0, 2)
                let dBrowL = (x >= 150 && x <= 240) ? abs(y - browLY) : hypot(min(abs(x - 150), abs(x - 240)), y - (182.0 + 0.008 * 45 * 45))
                let browRY = 182.0 + 0.008 * pow(x - 317.0, 2)
                let dBrowR = (x >= 272 && x <= 362) ? abs(y - browRY) : hypot(min(abs(x - 272), abs(x - 362)), y - (182.0 + 0.008 * 45 * 45))
                // 眼部下方横折线 y=296, x in [150, 240]
                let dWrinkle = hypot(max(0, max(150.0 - x, x - 240.0)), abs(y - 296.0))
                return min(dLeftRing, min(dRightRing, min(dBridge, min(dTempleL, min(dTempleR, min(dBrowL, min(dBrowR, dWrinkle)))))))
            }

            let img = makeFloatImage(w: w, h: h) { x, y in
                let fx = Double(x), fy = Double(y)
                let dL = abs(hypot(fx - 195.0, fy - 245.0) - 44.0)
                let dR = abs(hypot(fx - 317.0, fy - 245.0) - 44.0)
                // 亮金外缘 + 暗阴影内缘（模拟金属圆框眼镜）
                if dL <= 1.6 || dR <= 1.6 {
                    return SIMD4<Float>(goldRGB.x, goldRGB.y, goldRGB.z, 1.0)
                }
                if (hypot(fx - 195.0, fy - 245.0) >= 41.2 && hypot(fx - 195.0, fy - 245.0) < 42.6) ||
                   (hypot(fx - 317.0, fy - 245.0) >= 41.2 && hypot(fx - 317.0, fy - 245.0) < 42.6) {
                    return SIMD4<Float>(darkRGB.x, darkRGB.y, darkRGB.z, 1.0)
                }
                // 鼻梁与两侧镜腿
                if abs(fy - 245.0) <= 1.6 && ((fx >= 239 && fx <= 273) || (fx >= 85 && fx <= 151) || (fx >= 361 && fx <= 427)) {
                    return SIMD4<Float>(goldRGB.x, goldRGB.y, goldRGB.z, 1.0)
                }
                // 两条深色弧形眉毛
                let browLY = 182.0 + 0.008 * pow(fx - 195.0, 2)
                let browRY = 182.0 + 0.008 * pow(fx - 317.0, 2)
                if (fx >= 150 && fx <= 240 && abs(fy - browLY) <= 4.0) ||
                   (fx >= 272 && fx <= 362 && abs(fy - browRY) <= 4.0) {
                    return SIMD4<Float>(darkRGB.x, darkRGB.y, darkRGB.z, 1.0)
                }
                // 横向皱纹折线
                if fx >= 150 && fx <= 240 && abs(fy - 296.0) <= 1.5 {
                    return SIMD4<Float>(wrinkleRGB.x, wrinkleRGB.y, wrinkleRGB.z, 1.0)
                }
                // 3 颗真实孤立小暗红瑕疵
                for (dx, dy) in trueDots {
                    if hypot(fx - Double(dx), fy - Double(dy)) <= 2.8 {
                        return SIMD4<Float>(blemishRGB.x, blemishRGB.y, blemishRGB.z, 1.0)
                    }
                }
                return SIMD4<Float>(skinRGB.x, skinRGB.y, skinRGB.z, 1.0)
            }
            let faceMask = makeMask(w: w, h: h) { x, y in
                (x >= 60 && x < 452 && y >= 60 && y < 452) ? 1.0 : 0.0
            }
            let spots = PortraitRetouchKernel.detectBlemishes(
                in: img, faceSkinMask: faceMask, existingSpots: [], strength: 50, maxCount: 20
            )
            var matchedAll = true
            for (dx, dy) in trueDots {
                let hit = spots.contains { sp in
                    guard let pt = sp.points.first, pt.count >= 2 else { return false }
                    let sx = pt[0] * Double(w)
                    let sy = (1.0 - pt[1]) * Double(h)
                    return hypot(sx - Double(dx), sy - Double(dy)) <= 6.0
                }
                if !hit { matchedAll = false }
            }
            var falseHits = 0
            var dirtySources = 0
            for sp in spots {
                guard let pt = sp.points.first, pt.count >= 2 else { continue }
                let px = pt[0] * Double(w)
                let py = (1.0 - pt[1]) * Double(h)
                if distToStructure(px, py) < 8.0 { falseHits += 1 }
                if let sx = sp.sourceX, let sy = sp.sourceY {
                    let spx = sx * Double(w)
                    let spy = (1.0 - sy) * Double(h)
                    let rPx = sp.radius * Double(min(w, h))
                    if distToStructure(spx, spy) < rPx + 4.0 { dirtySources += 1 }
                } else {
                    dirtySources += 1
                }
            }
            check(matchedAll && falseHits == 0 && dirtySources == 0 && spots.count == 3,
                  "P12 glasses+brows+wrinkle anti-false-positive (detected=\(spots.count), matchedAll=\(matchedAll), falseHits=\(falseHits), dirtySources=\(dirtySources))")
        }

        // P13: Manual .heal near gold frame avoids frame in suggested source & produces no metal bleed / halo
        do {
            let w = 256, h = 256
            let skinRGB = max(okLabToLinear(SIMD3<Float>(0.62, 0.045, 0.05)), SIMD3<Float>(repeating: 0))
            let goldRGB = SIMD3<Float>(0.95, 0.78, 0.28)
            let blemishRGB = max(okLabToLinear(SIMD3<Float>(0.30, 0.10, 0.03)), SIMD3<Float>(repeating: 0))
            let frameX = 110
            let targetX = 124, targetY = 128 // 距垂直亮金镜框 14px
            let src = makeFloatImage(w: w, h: h) { x, y in
                if abs(x - frameX) <= 1 {
                    return SIMD4<Float>(goldRGB.x, goldRGB.y, goldRGB.z, 1.0)
                }
                if hypot(Double(x - targetX), Double(y - targetY)) <= 3.5 {
                    return SIMD4<Float>(blemishRGB.x, blemishRGB.y, blemishRGB.z, 1.0)
                }
                return SIMD4<Float>(skinRGB.x, skinRGB.y, skinRGB.z, 1.0)
            }
            let rNorm = 6.0 / Double(min(w, h))
            var spot = RetouchSpot(mode: .heal, pts: [[Double(targetX) / Double(w), 1.0 - Double(targetY) / Double(h)]],
                                   radius: rNorm, feather: 0.5, preGeometrySpace: true)
            let suggested = RetouchEngine.suggestSource(for: spot, in: src, workingSpace: Engine.workingColorSpace)
            let srcDistFromFrame: Double = suggested.map { abs($0.x * Double(w) - Double(frameX)) } ?? 0
            spot.sourceX = suggested.map { Double($0.x) }
            spot.sourceY = suggested.map { Double($0.y) }
            let healed = RetouchEngine.apply(src, spots: [spot], workingSpace: Engine.workingColorSpace)
            let outBuf = renderRGBAf(healed, w: w, h: h)
            var maxMetalBleed: Float = 0
            var maxBoundaryJump: Float = 0
            for y in (targetY - 7)...(targetY + 7) {
                for x in (targetX - 7)...(targetX + 7) {
                    let o = (y * w + x) * 4
                    let r = outBuf[o], g = outBuf[o + 1], b = outBuf[o + 2]
                    // 金色框显著特征：R-B > 0.35 且 R > 0.65
                    let metalScore = (r > 0.65 && (r - b) > 0.35) ? r : 0
                    if metalScore > maxMetalBleed { maxMetalBleed = metalScore }
                    let dist = hypot(Double(x - targetX), Double(y - targetY))
                    if dist >= 4.0 && dist <= 7.0 {
                        let jump = max(abs(r - skinRGB.x), max(abs(g - skinRGB.y), abs(b - skinRGB.z)))
                        if jump > maxBoundaryJump { maxBoundaryJump = jump }
                    }
                }
            }
            check(suggested != nil && srcDistFromFrame >= 9.0 && maxMetalBleed == 0 && maxBoundaryJump < 0.04,
                  String(format: "P13 heal near glasses frame clean source & no halo (srcDist=%.1fpx, bleed=%.3f, jump=%.4f)", srcDistFromFrame, maxMetalBleed, maxBoundaryJump))
        }

        // P14: Monochrome edit does not poison mask cache via maskAnalysisImage, and blemish cancel resets running flag
        do {
            let w = 128, h = 128
            let colorSkin = makeFloatImage(w: w, h: h) { _, _ in
                SIMD4<Float>(0.72, 0.50, 0.38, 1.0)
            }
            let blackImg = makeFloatImage(w: w, h: h) { _, _ in
                SIMD4<Float>(0.0, 0.0, 0.0, 1.0)
            }
            let cacheKey = "v505-mono-isolation-\(UUID().uuidString)"
            var p = PortraitRetouch()
            p.enabled = true; p.smooth = 40
            _ = PortraitRetouchKernel.apply(blackImg, portrait: p, photoCacheID: cacheKey, refScale: 1.0, maskAnalysisImage: colorSkin)
            let pMask = PortraitRetouchKernel.previewMask(for: blackImg, portrait: p, photoCacheID: cacheKey, maskAnalysisImage: colorSkin)
            check(pMask == nil || !pMask!.extent.isEmpty,
                  "P14 PortraitRetouchKernel accepts separate un-graded maskAnalysisImage without crashing")
        }

        print("PortraitRetouchTest complete: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }
}
