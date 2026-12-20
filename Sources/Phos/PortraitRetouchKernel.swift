import Foundation
import CoreImage
import CoreGraphics
import Metal
import Vision
import simd

/// 固定人像部位蒙版 UUID，确保渲染管线与人脸检测共享同一 MaskEngine 缓存槽位。
enum PortraitMaskID {
    static let faceSkin = UUID(uuidString: "F1000001-0000-0000-0000-000000000001")!
    static let bodySkin = UUID(uuidString: "F1000001-0000-0000-0000-000000000002")!
    static let eyes     = UUID(uuidString: "F1000001-0000-0000-0000-000000000003")!
    static let teeth    = UUID(uuidString: "F1000001-0000-0000-0000-000000000004")!
    static let preview  = UUID(uuidString: "F1000001-0000-0000-0000-0000000000FF")!
}

final class MetalPortraitRetouchKernel: CIImageProcessorKernel {
    override class var outputFormat: CIFormat { .RGBAf }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAf }
    override class var synchronizeInputs: Bool { false }

    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect {
        if input == 0 {
            let padRadius = (arguments?["padRadius"] as? NSNumber)?.doubleValue ?? 0
            if padRadius > 0 {
                return MetalEngine.expandedROI(outputRect: outputRect, arguments: arguments, radiusKeys: ["padRadius"])
            }
            return outputRect
        }
        let idx = Int(input - 1)
        if let flags = arguments?["hasMaskFlags"] as? [Bool], idx >= 0, idx < flags.count, flags[idx] {
            return outputRect
        }
        return CGRect(x: 0, y: 0, width: 1, height: 1)
    }

    override class func process(with inputs: [CIImageProcessorInput]?,
                                arguments: [String: Any]?,
                                output: CIImageProcessorOutput) throws {
        guard let inputs, inputs.count >= 5,
              let inTex = inputs[0].metalTexture,
              let outTex = output.metalTexture,
              let cmd = output.metalCommandBuffer,
              let uData = arguments?["uniforms"] as? Data,
              let pApply = MetalEngine.shared.pipeline("portrait_retouch_apply") else { return }

        let engine = MetalEngine.shared
        var u = uData.withUnsafeBytes { $0.load(as: MetalShaders.PortraitRetouchUniforms.self) }
        let (srcOx, srcOy) = MetalEngine.textureOffset(inputRegion: inputs[0].region, outputRegion: output.region)
        u.srcOx = srcOx
        u.srcOy = srcOy
        u.inWidth = Float(inTex.width)
        u.inHeight = Float(inTex.height)

        let faceTex: MTLTexture = inputs[1].metalTexture ?? inTex
        let bodyTex: MTLTexture = inputs[2].metalTexture ?? inTex
        let eyesTex: MTLTexture = inputs[3].metalTexture ?? inTex
        let teethTex: MTLTexture = inputs[4].metalTexture ?? inTex

        if u.hasFaceMask != 0 {
            let (ox, oy) = MetalEngine.textureOffset(inputRegion: inputs[1].region, outputRegion: output.region)
            u.faceOx = ox; u.faceOy = oy
        }
        if u.hasBodyMask != 0 {
            let (ox, oy) = MetalEngine.textureOffset(inputRegion: inputs[2].region, outputRegion: output.region)
            u.bodyOx = ox; u.bodyOy = oy
        }
        if u.hasEyesMask != 0 {
            let (ox, oy) = MetalEngine.textureOffset(inputRegion: inputs[3].region, outputRegion: output.region)
            u.eyesOx = ox; u.eyesOy = oy
        }
        if u.hasTeethMask != 0 {
            let (ox, oy) = MetalEngine.textureOffset(inputRegion: inputs[4].region, outputRegion: output.region)
            u.teethOx = ox; u.teethOy = oy
        }

        var texFine: MTLTexture = inTex
        var texLow: MTLTexture = inTex
        var smoothPrepared = false
        let refScale = (arguments?["refScale"] as? NSNumber)?.floatValue ?? 1.0

        if u.smooth > 1e-4,
           let pToLab = engine.pipeline("portrait_to_oklab"),
           let pDown = engine.pipeline("portrait_downsample"),
           let pBlurH = engine.pipeline("film_print_blur_h"),
           let pBlurV = engine.pipeline("film_print_blur_v") {
            let sigmaFine = max(1.0, Float(1.6 * refScale))
            let sigmaLow = max(3.5, Float(4.5 * refScale))
            let fineDown = (sigmaFine > 2.2 && inTex.width >= 64 && inTex.height >= 64) ? 2 : 1
            let fw = max(1, inTex.width / fineDown)
            let fh = max(1, inTex.height / fineDown)
            let lowDown = (fineDown == 1 && fw >= 256 && fh >= 256) ? 4 : 2
            let lw = max(1, fw / lowDown)
            let lh = max(1, fh / lowDown)

            if let texFineA = engine.borrowPrivateTexture(width: fw, height: fh, format: .rgba16Float, commandBuffer: cmd),
               let texFineB = engine.borrowPrivateTexture(width: fw, height: fh, format: .rgba16Float, commandBuffer: cmd),
               let texLowA = engine.borrowPrivateTexture(width: lw, height: lh, format: .rgba16Float, commandBuffer: cmd),
               let texLowB = engine.borrowPrivateTexture(width: lw, height: lh, format: .rgba16Float, commandBuffer: cmd),
               let enc = cmd.makeComputeCommandEncoder() {
                enc.setComputePipelineState(pToLab)
                enc.setTexture(inTex, index: 0)
                enc.setTexture(texFineA, index: 1)
                MetalEngine.dispatch2D(enc, pipeline: pToLab, width: fw, height: fh)

                let sF = sigmaFine / Float(fineDown)
                let rF = Int32(min(14, max(1, Int(ceil(sF * 2.5)))))
                var buF = MetalShaders.FilmPrintBlurUniforms(sigma: sF, radius: rF)
                enc.setComputePipelineState(pBlurH)
                enc.setTexture(texFineA, index: 0)
                enc.setTexture(texFineB, index: 1)
                enc.setBytes(&buF, length: MemoryLayout<MetalShaders.FilmPrintBlurUniforms>.stride, index: 0)
                MetalEngine.dispatch2D(enc, pipeline: pBlurH, width: fw, height: fh)

                enc.setComputePipelineState(pBlurV)
                enc.setTexture(texFineB, index: 0)
                enc.setTexture(texFineA, index: 1)
                enc.setBytes(&buF, length: MemoryLayout<MetalShaders.FilmPrintBlurUniforms>.stride, index: 0)
                MetalEngine.dispatch2D(enc, pipeline: pBlurV, width: fw, height: fh)

                enc.setComputePipelineState(pDown)
                enc.setTexture(texFineA, index: 0)
                enc.setTexture(texLowA, index: 1)
                MetalEngine.dispatch2D(enc, pipeline: pDown, width: lw, height: lh)

                let totalDown = Float(fineDown * lowDown)
                let sL = sqrt(max(sigmaLow * sigmaLow - sigmaFine * sigmaFine, 1.0)) / totalDown
                let rL = Int32(min(14, max(1, Int(ceil(sL * 2.5)))))
                var buL = MetalShaders.FilmPrintBlurUniforms(sigma: max(sL, 0.5), radius: rL)
                enc.setComputePipelineState(pBlurH)
                enc.setTexture(texLowA, index: 0)
                enc.setTexture(texLowB, index: 1)
                enc.setBytes(&buL, length: MemoryLayout<MetalShaders.FilmPrintBlurUniforms>.stride, index: 0)
                MetalEngine.dispatch2D(enc, pipeline: pBlurH, width: lw, height: lh)

                enc.setComputePipelineState(pBlurV)
                enc.setTexture(texLowB, index: 0)
                enc.setTexture(texLowA, index: 1)
                enc.setBytes(&buL, length: MemoryLayout<MetalShaders.FilmPrintBlurUniforms>.stride, index: 0)
                MetalEngine.dispatch2D(enc, pipeline: pBlurV, width: lw, height: lh)

                enc.endEncoding()
                texFine = texFineA
                texLow = texLowA
                smoothPrepared = true
            }
        }
        if !smoothPrepared {
            u.smooth = 0
        }

        if let enc = cmd.makeComputeCommandEncoder() {
            enc.setComputePipelineState(pApply)
            enc.setTexture(inTex, index: 0)
            enc.setTexture(texFine, index: 1)
            enc.setTexture(texLow, index: 2)
            enc.setTexture(faceTex, index: 3)
            enc.setTexture(bodyTex, index: 4)
            enc.setTexture(eyesTex, index: 5)
            enc.setTexture(teethTex, index: 6)
            enc.setTexture(outTex, index: 7)
            enc.setBytes(&u, length: MemoryLayout<MetalShaders.PortraitRetouchUniforms>.stride, index: 0)
            MetalEngine.dispatch2D(enc, pipeline: pApply, width: outTex.width, height: outTex.height)
            enc.endEncoding()
        }
    }

    static func apply(_ image: CIImage,
                      uniforms: MetalShaders.PortraitRetouchUniforms,
                      faceMask: CIImage?,
                      bodyMask: CIImage?,
                      eyesMask: CIImage?,
                      teethMask: CIImage?,
                      refScale: CGFloat) -> CIImage {
        let e = image.extent
        guard MetalEngine.shared.isAvailable, !e.isEmpty, !e.isInfinite else { return image }
        let dummy = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1))
        let hasFlags = [
            uniforms.hasFaceMask != 0,
            uniforms.hasBodyMask != 0,
            uniforms.hasEyesMask != 0,
            uniforms.hasTeethMask != 0
        ]
        let padRadius: Double = uniforms.smooth > 1e-4 ? ceil(max(3.5, 4.5 * Double(max(refScale, 0.25))) * 2.5) : 0
        let data = withUnsafeBytes(of: uniforms) { Data($0) }
        let args: [String: Any] = [
            "uniforms": data,
            "hasMaskFlags": hasFlags,
            "refScale": NSNumber(value: Double(max(refScale, 0.25))),
            "padRadius": NSNumber(value: padRadius),
            "extent": MetalEngine.extentArgs(e)
        ]
        let inputs = [
            image.cropped(to: e),
            faceMask ?? dummy,
            bodyMask ?? dummy,
            eyesMask ?? dummy,
            teethMask ?? dummy
        ]
        return (try? apply(withExtent: e, inputs: inputs, arguments: args)) ?? image
    }
}

enum PortraitRetouchKernel {
    static var isFeatureEnabled: Bool {
        UserDefaults.standard.object(forKey: "phos.portraitRetouch.enabled") as? Bool ?? true
    }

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

    private static func alignedMask(_ mask: CIImage?, to extent: CGRect) -> CIImage? {
        guard let mask else { return nil }
        let me = mask.extent
        guard !me.isEmpty, !me.isInfinite, me.width > 0.5, me.height > 0.5 else { return nil }
        if abs(me.minX - extent.minX) < 0.5 && abs(me.minY - extent.minY) < 0.5 &&
           abs(me.width - extent.width) < 0.5 && abs(me.height - extent.height) < 0.5 {
            return mask.cropped(to: extent)
        }
        let sx = extent.width / me.width
        let sy = extent.height / me.height
        return mask
            .transformed(by: CGAffineTransform(translationX: -me.minX, y: -me.minY))
            .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
            .transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
            .cropped(to: extent)
    }

    static func computeSkinToneDelta(image: CIImage,
                                     faceSkin: CIImage,
                                     bodySkin: CIImage,
                                     strength: Double) -> SIMD4<Float> {
        let s = Float(min(max(strength, 0), 100) / 100.0)
        guard s > 1e-4 else { return SIMD4<Float>(0, 0, 0, 0) }
        let e = image.extent
        guard !e.isEmpty, !e.isInfinite, e.width >= 4, e.height >= 4 else { return SIMD4<Float>(0, 0, 0, 0) }

        let maxSide: CGFloat = 160
        let scale = min(1.0, maxSide / max(e.width, e.height))
        let w = max(2, Int((e.width * scale).rounded()))
        let h = max(2, Int((e.height * scale).rounded()))
        let targetBounds = CGRect(x: 0, y: 0, width: w, height: h)

        func scaledToTarget(_ src: CIImage) -> CIImage {
            let se = src.extent
            let sx = CGFloat(w) / max(se.width, 1)
            let sy = CGFloat(h) / max(se.height, 1)
            return src
                .transformed(by: CGAffineTransform(translationX: -se.minX, y: -se.minY))
                .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
                .cropped(to: targetBounds)
        }

        let count = w * h
        var imgBuf = [Float](repeating: 0, count: count * 4)
        var faceBuf = [Float](repeating: 0, count: count * 4)
        var bodyBuf = [Float](repeating: 0, count: count * 4)
        let rowBytes = w * 16
        Engine.ctx.render(scaledToTarget(image), toBitmap: &imgBuf, rowBytes: rowBytes,
                          bounds: targetBounds, format: .RGBAf, colorSpace: Engine.workingColorSpace)
        Engine.ctx.render(scaledToTarget(faceSkin), toBitmap: &faceBuf, rowBytes: rowBytes,
                          bounds: targetBounds, format: .RGBAf, colorSpace: Engine.workingColorSpace)
        Engine.ctx.render(scaledToTarget(bodySkin), toBitmap: &bodyBuf, rowBytes: rowBytes,
                          bounds: targetBounds, format: .RGBAf, colorSpace: Engine.workingColorSpace)

        var fSum = SIMD3<Double>(0, 0, 0), fW = 0.0
        var bSum = SIMD3<Double>(0, 0, 0), bW = 0.0
        for i in 0..<count {
            let o = i * 4
            let fm = Double(min(max(faceBuf[o], 0), 1))
            let bm = Double(min(max(bodyBuf[o], 0), 1))
            if fm <= 0.1 && bm <= 0.1 { continue }
            let r = imgBuf[o], g = imgBuf[o + 1], b = imgBuf[o + 2]
            let peak = max(1.0, max(r, max(g, b)))
            let lab = linearToOKLab(r / peak, g / peak, b / peak)
            guard lab.x >= 0.12 && lab.x <= 0.96 else { continue }
            if fm > 0.1 {
                fSum += SIMD3<Double>(Double(lab.x), Double(lab.y), Double(lab.z)) * fm
                fW += fm
            }
            if bm > 0.1 && fm <= 0.5 {
                bSum += SIMD3<Double>(Double(lab.x), Double(lab.y), Double(lab.z)) * bm
                bW += bm
            }
        }
        let total = Double(count)
        guard fW / total >= 0.005, bW / total >= 0.005 else {
            return SIMD4<Float>(0, 0, 0, 0)
        }
        let fMean = fSum / fW
        let bMean = bSum / bW
        let dL = Float(min(max(fMean.x - bMean.x, -0.25), 0.25)) * 0.65 * s
        let da = Float(min(max(fMean.y - bMean.y, -0.08), 0.08)) * 0.60 * s
        let db = Float(min(max(fMean.z - bMean.z, -0.10), 0.10)) * 0.60 * s
        return SIMD4<Float>(dL, da, db, 1.0)
    }

    static func applyCore(_ image: CIImage,
                          smooth: Double,
                          eyeBrighten: Double,
                          teethWhiten: Double,
                          skinTone: Double,
                          faceSkin: CIImage?,
                          bodySkin: CIImage?,
                          eyes: CIImage?,
                          teeth: CIImage?,
                          refScale: CGFloat = 1.0) -> CIImage {
        let e = image.extent
        guard !e.isEmpty, !e.isInfinite else { return image }
        let sSmooth = min(max(smooth, 0), 100)
        let sEye = min(max(eyeBrighten, 0), 100)
        let sTeeth = min(max(teethWhiten, 0), 100)
        let sTone = min(max(skinTone, 0), 100)
        if sSmooth <= 0.001 && sEye <= 0.001 && sTeeth <= 0.001 && sTone <= 0.001 {
            return image
        }

        let alignedFace = (sSmooth > 0.001 || sTone > 0.001) ? alignedMask(faceSkin, to: e) : nil
        let alignedBody = (sTone > 0.001) ? alignedMask(bodySkin, to: e) : nil
        let alignedEyes = (sEye > 0.001) ? alignedMask(eyes, to: e) : nil
        let alignedTeeth = (sTeeth > 0.001) ? alignedMask(teeth, to: e) : nil

        let skinDelta: SIMD4<Float>
        if sTone > 0.001, let f = alignedFace, let b = alignedBody {
            skinDelta = computeSkinToneDelta(image: image, faceSkin: f, bodySkin: b, strength: sTone)
        } else {
            skinDelta = SIMD4<Float>(0, 0, 0, 0)
        }

        let hasAnyActive =
            (sSmooth > 0.001 && alignedFace != nil) ||
            (sTone > 0.001 && skinDelta.w > 0.5 && alignedBody != nil) ||
            (sEye > 0.001 && alignedEyes != nil) ||
            (sTeeth > 0.001 && alignedTeeth != nil)
        guard hasAnyActive else { return image }

        if MetalEngine.shared.isAvailable {
            let u = MetalShaders.PortraitRetouchUniforms(
                smooth: Float(sSmooth / 100.0),
                eyeBrighten: Float(sEye / 100.0),
                teethWhiten: Float(sTeeth / 100.0),
                skinTone: Float(sTone / 100.0),
                skinDelta: skinDelta,
                hasFaceMask: alignedFace != nil ? 1 : 0,
                hasBodyMask: (alignedBody != nil && skinDelta.w > 0.5) ? 1 : 0,
                hasEyesMask: alignedEyes != nil ? 1 : 0,
                hasTeethMask: alignedTeeth != nil ? 1 : 0,
                srcOx: 0, srcOy: 0,
                faceOx: 0, faceOy: 0,
                bodyOx: 0, bodyOy: 0,
                eyesOx: 0, eyesOy: 0,
                teethOx: 0, teethOy: 0,
                inWidth: Float(e.width),
                inHeight: Float(e.height)
            )
            return MetalPortraitRetouchKernel.apply(
                image, uniforms: u,
                faceMask: alignedFace,
                bodyMask: (skinDelta.w > 0.5) ? alignedBody : nil,
                eyesMask: alignedEyes,
                teethMask: alignedTeeth,
                refScale: refScale
            )
        }

        return applyCoreFallback(
            image,
            smooth: sSmooth / 100.0,
            eyeBrighten: sEye / 100.0,
            teethWhiten: sTeeth / 100.0,
            skinDelta: skinDelta,
            faceMask: alignedFace,
            bodyMask: alignedBody,
            eyesMask: alignedEyes,
            teethMask: alignedTeeth,
            refScale: refScale
        )
    }

    private static func applyCoreFallback(_ image: CIImage,
                                          smooth: Double,
                                          eyeBrighten: Double,
                                          teethWhiten: Double,
                                          skinDelta: SIMD4<Float>,
                                          faceMask: CIImage?,
                                          bodyMask: CIImage?,
                                          eyesMask: CIImage?,
                                          teethMask: CIImage?,
                                          refScale: CGFloat) -> CIImage {
        let e = image.extent
        let w = Int(e.width.rounded())
        let h = Int(e.height.rounded())
        guard w > 0, h > 0, w * h <= 36_000_000 else { return image }

        var out = image
        if smooth > 1e-4, let fm = faceMask {
            let sigmaFine = max(1.0, 1.6 * Double(max(refScale, 0.25)))
            let sigmaLow = max(3.5, 4.5 * Double(max(refScale, 0.25)))
            let clamped = out.clampedToExtent()
            let bFine = clamped.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: sigmaFine]).cropped(to: e)
            let bLow = clamped.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: sigmaLow]).cropped(to: e)
            var baseBuf = [Float](repeating: 0, count: w * h * 4)
            var fineBuf = [Float](repeating: 0, count: w * h * 4)
            var lowBuf = [Float](repeating: 0, count: w * h * 4)
            var fmBuf = [Float](repeating: 0, count: w * h * 4)
            let rb = w * 16
            Engine.ctx.render(out, toBitmap: &baseBuf, rowBytes: rb, bounds: e, format: .RGBAf, colorSpace: Engine.workingColorSpace)
            Engine.ctx.render(bFine, toBitmap: &fineBuf, rowBytes: rb, bounds: e, format: .RGBAf, colorSpace: Engine.workingColorSpace)
            Engine.ctx.render(bLow, toBitmap: &lowBuf, rowBytes: rb, bounds: e, format: .RGBAf, colorSpace: Engine.workingColorSpace)
            Engine.ctx.render(fm, toBitmap: &fmBuf, rowBytes: rb, bounds: e, format: .RGBAf, colorSpace: Engine.workingColorSpace)
            for i in 0..<(w * h) {
                let o = i * 4
                let m = min(max(fmBuf[o], 0), 1)
                let wt = Float(smooth) * m
                if wt <= 1e-4 { continue }
                let px = SIMD3<Float>(baseBuf[o], baseBuf[o + 1], baseBuf[o + 2])
                let peak = max(1.0, max(px.x, max(px.y, px.z)))
                let lab = linearToOKLab(px.x / peak, px.y / peak, px.z / peak)
                let lf = linearToOKLab(fineBuf[o] / peak, fineBuf[o + 1] / peak, fineBuf[o + 2] / peak)
                let ll = linearToOKLab(lowBuf[o] / peak, lowBuf[o + 1] / peak, lowBuf[o + 2] / peak)
                let high = lab - lf
                let mid = lf - ll
                let edgeDiff = simd_length(lab - ll)
                let edgeProtect = 1.0 / (1.0 + (edgeDiff / 0.12) * (edgeDiff / 0.12))
                let effW = wt * (0.35 + 0.65 * edgeProtect)
                let outLab = SIMD3<Float>(
                    ll.x + mid.x * (1.0 - 0.72 * effW) + high.x * (1.0 - 0.20 * effW),
                    ll.y + mid.y * (1.0 - 0.80 * effW) + high.y * (1.0 - 0.20 * effW),
                    ll.z + mid.z * (1.0 - 0.80 * effW) + high.z * (1.0 - 0.20 * effW)
                )
                let rgb = okLabToLinear(outLab) * peak
                baseBuf[o] = max(0, rgb.x); baseBuf[o + 1] = max(0, rgb.y); baseBuf[o + 2] = max(0, rgb.z)
            }
            let data = baseBuf.withUnsafeBytes { Data($0) }
            out = CIImage(bitmapData: data, bytesPerRow: rb, size: e.size, format: .RGBAf, colorSpace: Engine.workingColorSpace)
                .transformed(by: CGAffineTransform(translationX: e.minX, y: e.minY))
                .cropped(to: e)
        }
        if skinDelta.w > 0.5, let bm = bodyMask {
            let shifted = out.applyingFilter("CIColorMatrix", parameters: [
                "inputBiasVector": CIVector(x: CGFloat(skinDelta.x), y: CGFloat(skinDelta.x), z: CGFloat(skinDelta.x), w: 0)
            ])
            out = shifted.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: out,
                kCIInputMaskImageKey: bm
            ]).cropped(to: e)
        }
        if eyeBrighten > 1e-4, let em = eyesMask {
            let lifted = out.applyingFilter("CIColorControls", parameters: [
                kCIInputBrightnessKey: eyeBrighten * 0.08
            ])
            out = lifted.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: out,
                kCIInputMaskImageKey: em
            ]).cropped(to: e)
        }
        if teethWhiten > 1e-4, let tm = teethMask {
            let whiten = out.applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: max(0.4, 1.0 - teethWhiten * 0.45),
                kCIInputBrightnessKey: teethWhiten * 0.04
            ])
            out = whiten.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: out,
                kCIInputMaskImageKey: tm
            ]).cropped(to: e)
        }
        return out
    }

    static func apply(_ image: CIImage,
                      portrait: PortraitRetouch,
                      photoCacheID: String?,
                      refScale: CGFloat,
                      interactiveDraft: Bool = false,
                      deferColdVisionMasks: Bool = false,
                      maskAnalysisImage: CIImage? = nil,
                      shouldCancel: (@Sendable () -> Bool)? = nil) -> CIImage {
        guard portrait.hasRenderEffect, shouldCancel?() != true else { return image }
        let e = image.extent
        guard !e.isEmpty, !e.isInfinite else { return image }
        let analyzed = maskAnalysisImage.flatMap { cand -> CIImage? in
            let ce = cand.extent
            guard !ce.isEmpty, !ce.isInfinite, ce.equalTo(e) else { return nil }
            return cand
        } ?? image

        func fetch(_ kind: MaskKind, id: UUID) -> CIImage? {
            if shouldCancel?() == true { return nil }
            var mk = Mask()
            mk.kind = kind
            mk.id = id
            mk.refineEdges = false
            return Engine.maskImage(for: mk, extent: e, analyzed: analyzed,
                                    photoCacheID: photoCacheID, interactiveDraft: interactiveDraft,
                                    deferColdVisionMasks: deferColdVisionMasks,
                                    shouldCancel: shouldCancel)
        }

        let face = (portrait.smooth > 0.001 || portrait.skinTone > 0.001) ? fetch(.faceSkin, id: PortraitMaskID.faceSkin) : nil
        if shouldCancel?() == true { return image }
        let body = (portrait.skinTone > 0.001) ? fetch(.bodySkin, id: PortraitMaskID.bodySkin) : nil
        if shouldCancel?() == true { return image }
        let eyes = (portrait.eyeBrighten > 0.001) ? fetch(.eyes, id: PortraitMaskID.eyes) : nil
        if shouldCancel?() == true { return image }
        let teeth = (portrait.teethWhiten > 0.001) ? fetch(.teeth, id: PortraitMaskID.teeth) : nil
        if shouldCancel?() == true { return image }

        return applyCore(image,
                         smooth: portrait.smooth,
                         eyeBrighten: portrait.eyeBrighten,
                         teethWhiten: portrait.teethWhiten,
                         skinTone: portrait.skinTone,
                         faceSkin: face,
                         bodySkin: body,
                         eyes: eyes,
                         teeth: teeth,
                         refScale: refScale)
    }

    static func previewMask(for image: CIImage,
                            portrait: PortraitRetouch,
                            photoCacheID: String?,
                            interactiveDraft: Bool = false,
                            deferColdVisionMasks: Bool = false,
                            maskAnalysisImage: CIImage? = nil,
                            shouldCancel: (@Sendable () -> Bool)? = nil) -> CIImage? {
        guard shouldCancel?() != true else { return nil }
        let e = image.extent
        guard !e.isEmpty, !e.isInfinite else { return nil }
        let analyzed = maskAnalysisImage.flatMap { cand -> CIImage? in
            let ce = cand.extent
            guard !ce.isEmpty, !ce.isInfinite, ce.equalTo(e) else { return nil }
            return cand
        } ?? image

        func fetch(_ kind: MaskKind, id: UUID) -> CIImage? {
            if shouldCancel?() == true { return nil }
            var mk = Mask()
            mk.kind = kind
            mk.id = id
            mk.refineEdges = false
            return Engine.maskImage(for: mk, extent: e, analyzed: analyzed,
                                    photoCacheID: photoCacheID, interactiveDraft: interactiveDraft,
                                    deferColdVisionMasks: deferColdVisionMasks,
                                    shouldCancel: shouldCancel)
        }

        var parts: [CIImage] = []
        if portrait.smooth > 0.001 || portrait.skinTone > 0.001 {
            if let f = fetch(.faceSkin, id: PortraitMaskID.faceSkin) { parts.append(f) }
        }
        if portrait.skinTone > 0.001 {
            if let b = fetch(.bodySkin, id: PortraitMaskID.bodySkin) { parts.append(b) }
        }
        if portrait.eyeBrighten > 0.001 {
            if let ey = fetch(.eyes, id: PortraitMaskID.eyes) { parts.append(ey) }
        }
        if portrait.teethWhiten > 0.001 {
            if let t = fetch(.teeth, id: PortraitMaskID.teeth) { parts.append(t) }
        }
        if parts.isEmpty {
            return fetch(.faceSkin, id: PortraitMaskID.faceSkin)
        }
        var combined = parts[0]
        for next in parts.dropFirst() {
            combined = next.applyingFilter("CILightenBlendMode", parameters: [
                kCIInputBackgroundImageKey: combined
            ]).cropped(to: e)
        }
        return combined
    }

    private static func separableGaussianBlur(_ src: [Float], w: Int, h: Int, sigma: Float) -> [Float] {
        let r = max(1, min(12, Int(ceil(sigma * 3.0))))
        var kernel = [Float](repeating: 0, count: r * 2 + 1)
        let inv2s2: Float = 0.5 / max(sigma * sigma, 0.01)
        var kSum: Float = 0
        for d in -r...r {
            let v = expf(-Float(d * d) * inv2s2)
            kernel[d + r] = v
            kSum += v
        }
        for i in kernel.indices { kernel[i] /= kSum }

        var tmp = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            let rowOff = y * w
            for x in 0..<w {
                var acc: Float = 0
                for d in -r...r {
                    let cx = min(max(x + d, 0), w - 1)
                    acc += src[rowOff + cx] * kernel[d + r]
                }
                tmp[rowOff + x] = acc
            }
        }
        var dst = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            let rowOff = y * w
            for x in 0..<w {
                var acc: Float = 0
                for d in -r...r {
                    let cy = min(max(y + d, 0), h - 1)
                    acc += tmp[cy * w + x] * kernel[d + r]
                }
                dst[rowOff + x] = acc
            }
        }
        return dst
    }

    static func isDuplicateSpot(nx: Double, ny: Double, radius: Double,
                                aspect: Double, existing: [RetouchSpot]) -> Bool {
        for sp in existing {
            guard let pt = sp.points.first, pt.count >= 2 else { continue }
            let dx = (nx - pt[0]) * max(aspect, 1.0)
            let dy = (ny - pt[1]) * max(1.0 / max(aspect, 0.001), 1.0)
            let dist = hypot(dx, dy)
            let thresh = 1.2 * max(radius, sp.radius)
            if dist <= thresh { return true }
        }
        return false
    }

    private static func srgbToLinearScalar(_ c: Float) -> Float {
        c <= 0.04045 ? (c / 12.92) : pow((c + 0.055) / 1.055, 2.4)
    }

    /// 6 重严格人像去瑕疵检测：
    /// 1) Vision 人脸关键点解剖禁区（眼眶+鼻梁+眉+鼻翼+唇）与按脸宽缩放的皮肤边界腐蚀
    /// 2) 暗斑/红痘极性约束（剔除金属反光高光与纯黑阴影）
    /// 3) 2D Hessian 主曲率各向同性检验（剔除镜框、镜腿、眉毛、皱纹等 1D 线条）
    /// 4) 8 方向半高宽紧凑度检验（剔除细长折痕）
    /// 5) 16 方向外环四周一致性 + 梯度纯净度 + 肤色一致检验
    /// 6) 按人脸比例限制保守半径 + 干净平滑皮肤 `allowedMask` 采样源双锁
    static func detectBlemishes(in preGeoImage: CIImage,
                                faceSkinMask: CIImage,
                                existingSpots: [RetouchSpot],
                                strength: Double = 50.0,
                                maxCount: Int = 20) -> [RetouchSpot] {
        let e = preGeoImage.extent
        guard !e.isEmpty, !e.isInfinite, e.width >= 16, e.height >= 16, maxCount > 0 else { return [] }
        let maxSide: CGFloat = 1024
        let scale = min(1.0, maxSide / max(e.width, e.height))
        let w = max(16, Int((e.width * scale).rounded()))
        let h = max(16, Int((e.height * scale).rounded()))
        let targetBounds = CGRect(x: 0, y: 0, width: w, height: h)

        func scaled(_ src: CIImage) -> CIImage {
            let se = src.extent
            let sx = CGFloat(w) / max(se.width, 1)
            let sy = CGFloat(h) / max(se.height, 1)
            return src
                .transformed(by: CGAffineTransform(translationX: -se.minX, y: -se.minY))
                .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
                .cropped(to: targetBounds)
        }

        var imgBytes = [UInt8](repeating: 0, count: w * h * 4)
        var maskBytes = [UInt8](repeating: 0, count: w * h * 4)
        Engine.ctx.render(scaled(preGeoImage), toBitmap: &imgBytes, rowBytes: w * 4,
                          bounds: targetBounds, format: .RGBA8, colorSpace: Engine.srgb)
        Engine.ctx.render(scaled(faceSkinMask), toBitmap: &maskBytes, rowBytes: w * 4,
                          bounds: targetBounds, format: .RGBA8, colorSpace: Engine.srgb)

        // 重 1：Vision 人脸关键点解剖禁区（眼眶、双目间鼻梁带、眉毛、鼻翼、嘴唇）
        var protectedBytes = [UInt8](repeating: 0, count: w * h)
        var minFaceShortNorm: Double? = nil
        var minFaceShortPx: Double? = nil
        if let cgForVision = Engine.ctx.createCGImage(scaled(preGeoImage), from: targetBounds,
                                                      format: .RGBA8, colorSpace: Engine.srgb) {
            let lmReq = VNDetectFaceLandmarksRequest()
            let handler = VNImageRequestHandler(cgImage: cgForVision, options: [:])
            if (try? handler.perform([lmReq])) != nil,
               let faces = lmReq.results?.filter({ $0.boundingBox.width >= 0.05 && $0.boundingBox.height >= 0.05 }),
               !faces.isEmpty,
               let pCtx = CGContext(data: &protectedBytes, width: w, height: h,
                                    bitsPerComponent: 8, bytesPerRow: w,
                                    space: CGColorSpaceCreateDeviceGray(),
                                    bitmapInfo: CGImageAlphaInfo.none.rawValue) {
                pCtx.setFillColor(gray: 0, alpha: 1)
                pCtx.fill(CGRect(x: 0, y: 0, width: w, height: h))
                pCtx.setShouldAntialias(false)
                pCtx.setFillColor(gray: 1, alpha: 1)
                pCtx.setStrokeColor(gray: 1, alpha: 1)
                pCtx.setLineCap(.round)
                pCtx.setLineJoin(.round)

                func regionPoints(_ reg: VNFaceLandmarkRegion2D?, box: CGRect) -> [CGPoint] {
                    guard let reg else { return [] }
                    let pts = reg.normalizedPoints
                    guard !pts.isEmpty else { return [] }
                    return pts.map { p in
                        CGPoint(x: (box.minX + p.x * box.width) * CGFloat(w),
                                y: (box.minY + p.y * box.height) * CGFloat(h))
                    }
                }
                func boundsOf(_ pts: [CGPoint]) -> CGRect? {
                    guard let f = pts.first else { return nil }
                    var minX = f.x, maxX = f.x, minY = f.y, maxY = f.y
                    for p in pts.dropFirst() {
                        minX = min(minX, p.x); maxX = max(maxX, p.x)
                        minY = min(minY, p.y); maxY = max(maxY, p.y)
                    }
                    return CGRect(x: minX, y: minY, width: max(1, maxX - minX), height: max(1, maxY - minY))
                }
                func fillAndStrokePoly(_ pts: [CGPoint], lineWidth: CGFloat) {
                    guard pts.count >= 2 else { return }
                    pCtx.beginPath()
                    pCtx.move(to: pts[0])
                    for p in pts.dropFirst() { pCtx.addLine(to: p) }
                    if pts.count >= 3 { pCtx.closePath() }
                    pCtx.setLineWidth(lineWidth)
                    if pts.count >= 3 { pCtx.drawPath(using: .fillStroke) }
                    else { pCtx.strokePath() }
                }

                let shortEdgePx = Double(min(w, h))
                for face in faces {
                    let box = face.boundingBox
                    let faceW = Double(box.width) * Double(w)
                    let faceH = Double(box.height) * Double(h)
                    let fShortPx = min(faceW, faceH)
                    let fShortNorm = fShortPx / max(shortEdgePx, 1.0)
                    minFaceShortPx = min(minFaceShortPx ?? fShortPx, fShortPx)
                    minFaceShortNorm = min(minFaceShortNorm ?? fShortNorm, fShortNorm)

                    guard let lm = face.landmarks else { continue }
                    let lEyePts = regionPoints(lm.leftEye, box: box)
                    let rEyePts = regionPoints(lm.rightEye, box: box)
                    let lBrowPts = regionPoints(lm.leftEyebrow, box: box)
                    let rBrowPts = regionPoints(lm.rightEyebrow, box: box)
                    let nosePts = regionPoints(lm.nose, box: box)
                    let crestPts = regionPoints(lm.noseCrest, box: box)
                    let lipPts = regionPoints(lm.outerLips, box: box)

                    let lEyeBox = boundsOf(lEyePts)
                    let rEyeBox = boundsOf(rEyePts)
                    if let lb = lEyeBox {
                        let ex = lb.insetBy(dx: -lb.width * 0.55, dy: -lb.height * 1.15)
                        pCtx.fillEllipse(in: ex)
                    }
                    if let rb = rEyeBox {
                        let ex = rb.insetBy(dx: -rb.width * 0.55, dy: -rb.height * 1.15)
                        pCtx.fillEllipse(in: ex)
                    }
                    // 双目间鼻梁带（保护眼镜鼻梁与鼻托）
                    if let lb = lEyeBox, let rb = rEyeBox {
                        let leftInner = min(lb.maxX, rb.maxX)
                        let rightInner = max(lb.minX, rb.minX)
                        let eyeMinY = min(lb.minY, rb.minY)
                        let eyeMaxY = max(lb.maxY, rb.maxY)
                        let eyeH = max(lb.height, rb.height)
                        let browTop = (lBrowPts + rBrowPts).map(\.y).max() ?? (eyeMaxY + eyeH * 1.2)
                        let bridgeX0 = min(leftInner, rightInner) - eyeH * 0.2
                        let bridgeX1 = max(leftInner, rightInner) + eyeH * 0.2
                        let bridgeY0 = eyeMinY - eyeH * 0.25
                        let bridgeY1 = max(eyeMaxY + eyeH * 0.5, browTop)
                        if bridgeX1 > bridgeX0 && bridgeY1 > bridgeY0 {
                            pCtx.fill(CGRect(x: bridgeX0, y: bridgeY0,
                                             width: bridgeX1 - bridgeX0, height: bridgeY1 - bridgeY0))
                        }
                    }

                    fillAndStrokePoly(lBrowPts, lineWidth: max(10.0, CGFloat(faceH) * 0.075))
                    fillAndStrokePoly(rBrowPts, lineWidth: max(10.0, CGFloat(faceH) * 0.075))
                    fillAndStrokePoly(nosePts, lineWidth: max(8.0, CGFloat(faceW) * 0.055))
                    fillAndStrokePoly(crestPts, lineWidth: max(8.0, CGFloat(faceW) * 0.055))
                    fillAndStrokePoly(lipPts, lineWidth: max(8.0, CGFloat(faceH) * 0.065))
                }
            }
        }

        let count = w * h
        var luma = [Float](repeating: 0, count: count)
        var okL = [Float](repeating: 0, count: count)
        var okA = [Float](repeating: 0, count: count)
        var okB = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let o = i * 4
            let r = Float(imgBytes[o]) / 255.0
            let g = Float(imgBytes[o + 1]) / 255.0
            let b = Float(imgBytes[o + 2]) / 255.0
            luma[i] = 0.2126 * r + 0.7152 * g + 0.0722 * b
            let lab = linearToOKLab(srgbToLinearScalar(r), srgbToLinearScalar(g), srgbToLinearScalar(b))
            okL[i] = lab.x
            okA[i] = lab.y
            okB[i] = lab.z
        }

        // 重 2：暗斑/红痘极性 DoG（剔除亮金属反光与纯黑死影）
        let g1 = separableGaussianBlur(luma, w: w, h: h, sigma: 1.2)
        let g2 = separableGaussianBlur(luma, w: w, h: h, sigma: 3.2)
        let a1 = separableGaussianBlur(okA, w: w, h: h, sigma: 1.2)
        let a2 = separableGaussianBlur(okA, w: w, h: h, sigma: 3.2)

        var response = [Float](repeating: 0, count: count)
        for i in 0..<count {
            if luma[i] > g2[i] + 0.025 || luma[i] < 0.10 {
                response[i] = 0
                continue
            }
            let darkDrop = max(0, g2[i] - g1[i])
            let redBoost = max(0, a1[i] - a2[i])
            response[i] = darkDrop + 1.4 * redBoost
        }

        // 在 g1 上预计算 Sobel 梯度幅值 [0...1]
        var grad = [Float](repeating: 0, count: count)
        for y in 1..<(h - 1) {
            let row = y * w
            for x in 1..<(w - 1) {
                let i = row + x
                let tl = g1[i - w - 1], tc = g1[i - w], tr = g1[i - w + 1]
                let ml = g1[i - 1],                    mr = g1[i + 1]
                let bl = g1[i + w - 1], bc = g1[i + w], br = g1[i + w + 1]
                let gx = (tr + 2 * mr + br) - (tl + 2 * ml + bl)
                let gy = (bl + 2 * bc + br) - (tl + 2 * tc + tr)
                grad[i] = hypot(gx, gy) * 0.25
            }
        }

        // 皮肤边界自适应腐蚀（8 方向）+ 解剖禁区排除 + 平均 OKLab 肤色统计
        let erodeR: Int = minFaceShortPx.map { max(5, min(22, Int(($0 * 0.035).rounded()))) } ?? 5
        let diagErode = max(3, Int((Double(erodeR) * 0.7071).rounded()))
        let erodeOffsets: [(Int, Int)] = [
            (erodeR, 0), (-erodeR, 0), (0, erodeR), (0, -erodeR),
            (diagErode, diagErode), (-diagErode, diagErode),
            (diagErode, -diagErode), (-diagErode, -diagErode)
        ]

        var interior = [Bool](repeating: false, count: count)
        var sum: Double = 0
        var sumSq: Double = 0
        var interiorCount = 0
        var skinLSum: Double = 0, skinASum: Double = 0, skinBSum: Double = 0
        var skinSampleCount = 0
        let pad = max(erodeR, 4)
        if w > pad * 2 + 2 && h > pad * 2 + 2 {
            for y in pad..<(h - pad) {
                let row = y * w
                for x in pad..<(w - pad) {
                    let idx = row + x
                    if maskBytes[idx * 4] < 195 || protectedBytes[idx] > 0 { continue }
                    var ok = true
                    for (ox, oy) in erodeOffsets {
                        let nIdx = (y + oy) * w + (x + ox)
                        if maskBytes[nIdx * 4] < 195 || protectedBytes[nIdx] > 0 {
                            ok = false; break
                        }
                    }
                    if !ok { continue }
                    interior[idx] = true
                    let m = Double(response[idx])
                    sum += m
                    sumSq += m * m
                    interiorCount += 1
                    let lVal = Double(okL[idx])
                    if lVal >= 0.18 && lVal <= 0.92 {
                        skinLSum += lVal
                        skinASum += Double(okA[idx])
                        skinBSum += Double(okB[idx])
                        skinSampleCount += 1
                    }
                }
            }
        }
        guard interiorCount >= 64, skinSampleCount >= 32 else { return [] }

        let skinL = Float(skinLSum / Double(skinSampleCount))
        let skinA = Float(skinASum / Double(skinSampleCount))
        let skinB = Float(skinBSum / Double(skinSampleCount))

        let mean = sum / Double(interiorCount)
        let variance = max(0, sumSq / Double(interiorCount) - mean * mean)
        let std = sqrt(variance)

        let effS = min(max((strength > 0 ? strength : 50.0) / 100.0, 0.0), 1.0)
        let k = 3.2 - 1.4 * effS
        let minContrast = 0.11 - 0.06 * effS
        let respThreshold = Float(mean + k * std)

        // 2D NMS（窗口半径 8px）
        let nmsR = 8
        var candidates: [(x: Int, y: Int, score: Float)] = []
        guard w > nmsR * 2 + 2 && h > nmsR * 2 + 2 else { return [] }
        for y in nmsR..<(h - nmsR) {
            let row = y * w
            for x in nmsR..<(w - nmsR) {
                let idx = row + x
                guard interior[idx] else { continue }
                let m = response[idx]
                let contrast = max(g2[idx] - luma[idx], (okA[idx] - a2[idx]) * 1.4)
                if m < respThreshold || contrast < Float(minContrast) { continue }
                var isPeak = true
                outer: for dy in -nmsR...nmsR {
                    let nRow = (y + dy) * w
                    for dx in -nmsR...nmsR {
                        if dx == 0 && dy == 0 { continue }
                        if response[nRow + x + dx] > m {
                            isPeak = false
                            break outer
                        }
                    }
                }
                if isPeak {
                    candidates.append((x, y, m))
                }
            }
        }
        candidates.sort { $0.score > $1.score }

        // 构造干净平滑皮肤 allowedMask（仅内部无保护区域且局部梯度低，再做 2px 腐蚀）
        var safeBytes = [UInt8](repeating: 0, count: count * 4)
        for y in 2..<(h - 2) {
            let row = y * w
            for x in 2..<(w - 2) {
                let idx = row + x
                guard interior[idx] && grad[idx] < 0.07 else { continue }
                var clean = true
                cleanLoop: for dy in -2...2 {
                    let nr = (y + dy) * w
                    for dx in -2...2 {
                        let ni = nr + x + dx
                        if !interior[ni] || grad[ni] >= 0.07 {
                            clean = false
                            break cleanLoop
                        }
                    }
                }
                if clean {
                    let o = idx * 4
                    safeBytes[o] = 255; safeBytes[o + 1] = 255; safeBytes[o + 2] = 255; safeBytes[o + 3] = 255
                }
            }
        }
        let safeSkinCI = CIImage(bitmapData: Data(safeBytes), bytesPerRow: w * 4,
                                 size: CGSize(width: w, height: h), format: .RGBA8, colorSpace: Engine.srgb)

        // 预计算 8 方向与 16 方向单位向量
        let dirs8: [(Float, Float)] = (0..<8).map { i in
            let ang = Float(i) * .pi * 0.25
            return (cos(ang), sin(ang))
        }
        let dirs16: [(Float, Float)] = (0..<16).map { i in
            let ang = Float(i) * .pi * 2.0 / 16.0
            return (cos(ang), sin(ang))
        }

        func hessianRatio(field: [Float], sign: Float = 1.0, cx: Int, cy: Int, step s: Int) -> Float? {
            guard cx - s >= 0 && cx + s < w && cy - s >= 0 && cy + s < h else { return nil }
            let invS2: Float = 1.0 / Float(s * s)
            let c = field[cy * w + cx] * sign
            let dxx = (field[cy * w + (cx + s)] * sign - 2 * c + field[cy * w + (cx - s)] * sign) * invS2
            let dyy = (field[(cy + s) * w + cx] * sign - 2 * c + field[(cy - s) * w + cx] * sign) * invS2
            let dxy = (field[(cy + s) * w + (cx + s)] * sign - field[(cy + s) * w + (cx - s)] * sign
                     - field[(cy - s) * w + (cx + s)] * sign + field[(cy - s) * w + (cx - s)] * sign) * (0.25 * invS2)
            let trace = dxx + dyy
            let det = dxx * dyy - dxy * dxy
            guard trace > 1e-6, det > 1e-9 else { return nil }
            return (trace * trace) / det
        }

        let shortEdge = Double(min(w, h))
        let aspect = Double(w) / Double(h)
        var accepted: [RetouchSpot] = []
        var allExisting = existingSpots

        for c in candidates {
            if accepted.count >= maxCount { break }
            let cx = c.x, cy = c.y
            let cIdx = cy * w + cx

            // 重 3：2D Hessian 曲率各向同性检验（拒绝 1D 镜框、镜腿、眉毛、皱纹）
            let useRedField = (g2[cIdx] - luma[cIdx] < 0.03) && ((okA[cIdx] - a2[cIdx]) > 0.025)
            let r1 = useRedField
                ? hessianRatio(field: a1, sign: -1.0, cx: cx, cy: cy, step: 1)
                : hessianRatio(field: g1, sign: 1.0, cx: cx, cy: cy, step: 1)
            let r2 = useRedField
                ? hessianRatio(field: a1, sign: -1.0, cx: cx, cy: cy, step: 2)
                : hessianRatio(field: g1, sign: 1.0, cx: cx, cy: cy, step: 2)
            let isoOK = ((r1 ?? 99) <= 4.8) || ((r2 ?? 99) <= 4.8)
            let bothValidNonLine = (r1 != nil && r1! <= 8.5) && (r2 != nil && r2! <= 8.5)
            guard isoOK && bothValidNonLine else { continue }

            // 重 4：8 方向半高宽紧凑度检验
            let peakVal = c.score
            let halfThresh = peakVal * 0.45
            var rDir = [Float](repeating: 1.0, count: 8)
            for (di, (ux, uy)) in dirs8.enumerated() {
                var reached: Float = 1.0
                for step in 1...11 {
                    let sx = Int((Float(cx) + ux * Float(step)).rounded())
                    let sy = Int((Float(cy) + uy * Float(step)).rounded())
                    guard sx >= 0 && sx < w && sy >= 0 && sy < h else { break }
                    if response[sy * w + sx] >= halfThresh {
                        reached = Float(step)
                    } else {
                        break
                    }
                }
                rDir[di] = reached
            }
            let sortedR = rDir.sorted()
            let minR = sortedR.first ?? 1.0
            let maxR = sortedR.last ?? 11.0
            let medianR = (sortedR[3] + sortedR[4]) * 0.5
            guard maxR <= 9.0, maxR / max(1.5, minR) <= 2.2 else { continue }
            let rBlob = min(max(Double(medianR) + 1.0, 2.0), 7.5)

            // 重 5：16 方向外环四周一致性 + 梯度纯净度 + 肤色一致检验
            let rRing = min(max(rBlob * 2.1 + 2.5, 5.5), 16.0)
            let rOuter = rRing + 2.5
            let centerLuma = luma[cIdx]
            let centerA = okA[cIdx]
            var ringLumas: [Float] = []
            ringLumas.reserveCapacity(16)
            var surroundOKCount = 0
            var ringGradSum: Float = 0
            var ringGradMax: Float = 0
            var ringLabL: Float = 0, ringLabA: Float = 0, ringLabB: Float = 0
            var ringValid = true

            for (ux, uy) in dirs16 {
                let rx = Int((Float(cx) + ux * Float(rRing)).rounded())
                let ry = Int((Float(cy) + uy * Float(rRing)).rounded())
                let ox = Int((Float(cx) + ux * Float(rOuter)).rounded())
                let oy = Int((Float(cy) + uy * Float(rOuter)).rounded())
                if rx < 1 || rx >= w - 1 || ry < 1 || ry >= h - 1 ||
                   ox < 1 || ox >= w - 1 || oy < 1 || oy >= h - 1 {
                    ringValid = false; break
                }
                let rIdx = ry * w + rx
                let oIdx = oy * w + ox
                if maskBytes[rIdx * 4] < 170 || protectedBytes[rIdx] > 0 {
                    ringValid = false; break
                }
                let rl = luma[rIdx]
                ringLumas.append(rl)
                if rl > centerLuma + 0.03 || (centerA - okA[rIdx]) > 0.025 {
                    surroundOKCount += 1
                }
                let gr = grad[rIdx]
                let go = grad[oIdx]
                ringGradSum += gr
                ringGradMax = max(ringGradMax, max(gr, go))
                ringLabL += okL[rIdx]; ringLabA += okA[rIdx]; ringLabB += okB[rIdx]
            }
            guard ringValid, surroundOKCount >= 13 else { continue }

            let ringLMean = ringLumas.reduce(0, +) / 16.0
            let ringLVar = ringLumas.reduce(0) { $0 + ($1 - ringLMean) * ($1 - ringLMean) } / 16.0
            let ringLStd = sqrt(ringLVar)
            let ringLSpan = (ringLumas.max() ?? 0) - (ringLumas.min() ?? 0)
            let ringMeanGrad = ringGradSum / 16.0
            guard ringLStd <= 0.045, ringLSpan <= 0.15, ringGradMax <= 0.14, ringMeanGrad <= 0.050 else {
                continue
            }

            let dL = (ringLabL / 16.0) - skinL
            let dA = (ringLabA / 16.0) - skinA
            let dB = (ringLabB / 16.0) - skinB
            let skinDist = sqrt(dL * dL + 4.0 * dA * dA + 4.0 * dB * dB)
            guard skinDist <= 0.16 else { continue }

            // 重 6：按人脸比例限制保守半径 + 干净平滑皮肤 allowedMask 采样源双锁
            let rPxFinal = min(max(rBlob * 1.25, 2.5), 9.0)
            var rNorm = rPxFinal / max(shortEdge, 1.0)
            if let fShort = minFaceShortNorm {
                let maxFaceR = max(0.004, min(0.010, fShort * 0.026))
                rNorm = min(max(rNorm, 0.0025), maxFaceR)
            } else {
                rNorm = min(max(rNorm, 0.003), 0.011)
            }

            let nx = (Double(cx) + 0.5) / Double(w)
            let ny = 1.0 - (Double(cy) + 0.5) / Double(h)
            if isDuplicateSpot(nx: nx, ny: ny, radius: rNorm, aspect: aspect, existing: allExisting) {
                continue
            }
            var spot = RetouchSpot(mode: .heal, pts: [[nx, ny]], radius: rNorm,
                                   feather: 0.5, preGeometrySpace: true)
            spot.opacity = 1.0
            spot.enabled = true
            guard let suggested = RetouchEngine.suggestSource(for: spot, in: preGeoImage,
                                                              workingSpace: Engine.workingColorSpace,
                                                              allowedMask: safeSkinCI) else {
                // 找不到干净平滑皮肤采样源时跳过，绝不强行贴片
                continue
            }
            spot.sourceX = Double(suggested.x)
            spot.sourceY = Double(suggested.y)
            accepted.append(spot)
            allExisting.append(spot)
        }
        return accepted
    }
}
