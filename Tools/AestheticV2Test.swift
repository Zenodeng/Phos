import Foundation
import CoreImage
import CoreGraphics
import CoreML

@main
enum AestheticV2Test {
    nonisolated(unsafe) static var passed = 0
    nonisolated(unsafe) static var failed = 0

    static func check(_ cond: Bool, _ msg: String) {
        if cond {
            passed += 1
            print("  [PASS] \(msg)")
        } else {
            failed += 1
            print("  [FAIL] \(msg)")
        }
    }

    static func makeCIImage(width: Int, height: Int, draw: (CGContext, Int, Int) -> Void) -> CIImage {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        draw(ctx, width, height)
        return CIImage(cgImage: ctx.makeImage()!)
    }

    static func iou(_ a: AestheticCrop, _ b: AestheticCrop) -> Double {
        let ra = CGRect(x: a.x, y: a.y, width: a.width, height: a.height)
        let rb = CGRect(x: b.x, y: b.y, width: b.width, height: b.height)
        let inter = ra.intersection(rb)
        guard !inter.isNull, !inter.isEmpty else { return 0 }
        let ia = Double(inter.width * inter.height)
        let ua = Double(ra.width * ra.height + rb.width * rb.height) - ia
        return ua > 1e-6 ? ia / ua : 0
    }

    static func isValidCrop(_ c: AestheticCrop) -> Bool {
        [c.x, c.y, c.width, c.height, c.straightenDeg, c.score].allSatisfy(\.isFinite)
            && c.x >= -1e-6 && c.y >= -1e-6
            && c.width >= 0.25 && c.height >= 0.25
            && c.x + c.width <= 1.0001 && c.y + c.height <= 1.0001
            && !c.aspectLabel.isEmpty && !c.reason.isEmpty
    }

    static func main() {
        print("== Phos F4 AestheticBase v2 Verification ==")

        // A1: Vision rule-based composition suggestions
        print("\n[A1] Vision 规则构图建议（偏心主体 / 倾斜地平线 / 纯色兜底 / 耗时）")
        let offCenterCI = makeCIImage(width: 600, height: 400) { ctx, w, h in
            ctx.setFillColor(red: 0.14, green: 0.18, blue: 0.24, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            // 偏右高对比主体块
            ctx.setFillColor(red: 0.94, green: 0.56, blue: 0.22, alpha: 1)
            ctx.fillEllipse(in: CGRect(x: 370, y: 120, width: 120, height: 140))
            ctx.setFillColor(red: 0.98, green: 0.92, blue: 0.80, alpha: 1)
            ctx.fillEllipse(in: CGRect(x: 398, y: 158, width: 64, height: 64))
        }
        // 预热一次 Vision 管道避免首次冷启动干扰计时
        _ = NeuralAestheticEngine.suggestCrops(for: offCenterCI, maxCount: 3)

        let t0 = CFAbsoluteTimeGetCurrent()
        let offCrops = NeuralAestheticEngine.suggestCrops(for: offCenterCI, maxCount: 3)
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        var offDistinct = true
        for i in 0..<offCrops.count {
            for j in (i + 1)..<offCrops.count {
                if abs(offCrops[i].straightenDeg - offCrops[j].straightenDeg) < 0.3 && iou(offCrops[i], offCrops[j]) > 0.85 {
                    offDistinct = false
                }
            }
        }
        check(offCrops.count == 3 && offCrops.allSatisfy(isValidCrop) && offDistinct,
              "偏心主体返回 3 个合法且不重叠的构图候选 (count=\(offCrops.count), distinct=\(offDistinct))")
        print(String(format: "    suggestCrops warm elapsed = %.1f ms", elapsedMs))
        check(elapsedMs < 200.0, String(format: "预热后 suggestCrops 耗时 %.1f ms < 200 ms", elapsedMs))

        let thumb = offCrops.first.flatMap { NeuralAestheticEngine.renderCropThumbnail(source: offCenterCI, crop: $0, maxEdge: 180) }
        check(thumb != nil && (thumb?.width ?? 0) >= 16 && (thumb?.height ?? 0) >= 16,
              "renderCropThumbnail 正确生成预览缩略图 (\(thumb?.width ?? 0)x\(thumb?.height ?? 0))")

        // 倾斜 3.5° 地平线合成图（CGContext 原点在左下角，画一条倾斜 3.5° 的亮天暗海边界）
        let tiltedCI = makeCIImage(width: 600, height: 400) { ctx, w, h in
            ctx.saveGState()
            ctx.translateBy(x: CGFloat(w) / 2, y: CGFloat(h) / 2)
            ctx.rotate(by: 3.5 * .pi / 180.0)
            ctx.setFillColor(red: 0.56, green: 0.76, blue: 0.96, alpha: 1)
            ctx.fill(CGRect(x: -500, y: 0, width: 1000, height: 400))
            ctx.setFillColor(red: 0.08, green: 0.22, blue: 0.36, alpha: 1)
            ctx.fill(CGRect(x: -500, y: -400, width: 1000, height: 400))
            ctx.restoreGState()
        }
        let tiltedCrops = NeuralAestheticEngine.suggestCrops(for: tiltedCI, maxCount: 3)
        let hasHorizonCandidate = tiltedCrops.contains { abs($0.straightenDeg) >= 0.6 }
        check(tiltedCrops.count == 3 && tiltedCrops.allSatisfy(isValidCrop),
              "倾斜地平线图返回 3 个合法构图候选 (horizonHit=\(hasHorizonCandidate), angles=\(tiltedCrops.map { String(format: "%.2f", $0.straightenDeg) }))")

        let solidCI = makeCIImage(width: 300, height: 200) { ctx, w, h in
            ctx.setFillColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        }
        let solidCrops = NeuralAestheticEngine.suggestCrops(for: solidCI, maxCount: 3)
        check(solidCrops.count == 3 && solidCrops.allSatisfy(isValidCrop),
              "纯色兜底图稳定返回 3 个合法构图候选 (count=\(solidCrops.count))")

        // A2: Coordinate conversion, straighten anti-black-corner, manual crop detection & single-step undo
        print("\n[A2] 构图应用、坐标转换、防黑角、手动裁切保护与一步撤销")
        let baseParams = EditParams()
        let topLeftCrop = AestheticCrop(x: 0.1, y: 0.15, width: 0.7, height: 0.6, straightenDeg: 0,
                                        aspectLabel: "原比例", reason: "三分线左侧平衡", score: 0.8)
        let appliedTop = topLeftCrop.applying(to: baseParams, imageSize: CGSize(width: 600, height: 400))
        check(abs(appliedTop.cropX - 0.1) < 1e-6
              && abs(appliedTop.cropY - 0.25) < 1e-6 // 1 - 0.15 - 0.6 = 0.25
              && abs(appliedTop.cropW - 0.7) < 1e-6
              && abs(appliedTop.cropH - 0.6) < 1e-6,
              "视觉左上角坐标正确转换为 Phos 底部原点坐标 (cropY=\(appliedTop.cropY))")

        let rotCrop = AestheticCrop(x: 0.0, y: 0.0, width: 1.0, height: 1.0, straightenDeg: 3.5,
                                    aspectLabel: "水平校正", reason: "水平校正防黑角", score: 0.9)
        let appliedRot = rotCrop.applying(to: baseParams, imageSize: CGSize(width: 600, height: 400))
        check(abs(appliedRot.straighten - 3.5) < 1e-5
              && appliedRot.cropW < 0.99 && appliedRot.cropH < 0.99
              && appliedRot.cropX > 0.005 && appliedRot.cropY > 0.005,
              "带旋转角的构图应用自动收缩避免黑角 (w=\(String(format: "%.3f", appliedRot.cropW)), h=\(String(format: "%.3f", appliedRot.cropH)))")

        check(!AestheticCrop.hasManualCrop(baseParams) && AestheticCrop.hasManualCrop(appliedTop),
              "hasManualCrop 精确区分默认全幅与手动裁切")

        let history = History()
        history.reset(baseParams)
        history.push(appliedTop, metadata: nil, label: "AI 构图建议")
        let undone = history.undo()
        check(undone != nil && undone == baseParams && !AestheticCrop.hasManualCrop(undone!),
              "构图应用支持一步撤销恢复原裁剪")

        // A3: Semantic local scalar head, manual mask preservation, strength scaling & revert
        print("\n[A3] 语义区局部标量头、手动蒙版保留、强度缩放与撤销自动")
        let backlitCI = makeCIImage(width: 400, height: 300) { ctx, w, h in
            // Core Graphics 原点左下角：上部为明亮蓝天，底部与中心为暗部逆光主体
            ctx.setFillColor(red: 0.80, green: 0.88, blue: 0.98, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 150, width: w, height: 150))
            ctx.setFillColor(red: 0.36, green: 0.38, blue: 0.35, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: 150))
            // 中心暗主体
            ctx.setFillColor(red: 0.05, green: 0.05, blue: 0.06, alpha: 1)
            ctx.fill(CGRect(x: 100, y: 60, width: 200, height: 140))
        }
        let backlitExtracted = NeuralAestheticEngine.extractInputs(from: backlitCI)
        let localScalars = NeuralAestheticEngine.computeSemanticLocalScalars(extracted: backlitExtracted)
        let localMasks = localScalars.buildMasks()
        let hasSkyMask = localMasks.contains { $0.id == NeuralAestheticEngine.aiSkyMaskID && $0.kind == .sky && $0.adjust.exposure < 0 }
        let hasSubjMask = localMasks.contains { $0.id == NeuralAestheticEngine.aiSubjectMaskID && $0.kind == .subject && $0.adjust.exposure > 0 }
        check(hasSkyMask && hasSubjMask,
              "逆光亮天暗主体合成图生成可编辑 AI 局部蒙版 (sky=\(hasSkyMask), subject=\(hasSubjMask), count=\(localMasks.count))")

        let clampedScalars = AestheticLocalScalars.decode12([
            -99, -99, 99, 99,
            99, 99, -99, 99,
            Float.nan, 99, -99, -99
        ])
        check(clampedScalars.skyExposure == -0.45 && clampedScalars.skyDehaze == 25.0
              && clampedScalars.subjectExposure == 0.40 && clampedScalars.subjectShadows == 35.0
              && clampedScalars.faceExposure == 0.0 && clampedScalars.faceHighlights == -25.0,
              "decode12 正确过滤 NaN 并钳制到安全物理包络")

        var manualMask = Mask()
        manualMask.id = UUID()
        manualMask.kind = .linear
        manualMask.name = "用户手动渐变"
        manualMask.adjust.exposure = 0.77
        var startWithManual = EditParams()
        startWithManual.masks = [manualMask]
        let cleanStart = NeuralAestheticEngine.resetNeuralManagedFields(in: startWithManual)
        var predictedWithAI = cleanStart
        predictedWithAI.exposure = 0.40
        predictedWithAI.masks.append(contentsOf: localMasks)
        let merged = NeuralAestheticEngine.mergePrediction(
            predictedWithAI, cleanStart: cleanStart, captured: startWithManual,
            current: startWithManual, restoring: startWithManual
        )
        check(merged.applied.masks.contains(where: { $0.id == manualMask.id && abs($0.adjust.exposure - 0.77) < 1e-6 })
              && merged.applied.masks.contains(where: { $0.id == NeuralAestheticEngine.aiSkyMaskID })
              && merged.applied.masks.contains(where: { $0.id == NeuralAestheticEngine.aiSubjectMaskID }),
              "mergePrediction 完整保留用户手动蒙版并附加 AI 局部蒙版")

        let half = NeuralAestheticEngine.applyStrength(
            0.5, from: 1.0, baseline: merged.baseline, target: merged.target,
            onto: merged.applied, lastApplied: merged.applied
        )
        let origSkyExp = merged.target.masks.first(where: { $0.id == NeuralAestheticEngine.aiSkyMaskID })!.adjust.exposure
        let halfSkyExp = half.masks.first(where: { $0.id == NeuralAestheticEngine.aiSkyMaskID })?.adjust.exposure ?? 99
        let halfManual = half.masks.first(where: { $0.id == manualMask.id })?.adjust.exposure ?? 99
        check(abs(halfSkyExp - origSkyExp * 0.5) < 1e-4 && abs(halfManual - 0.77) < 1e-6,
              "applyStrength(0.5) 按比例缩放 AI 局部蒙版且不动手动蒙版 (sky=\(String(format: "%.3f", halfSkyExp)) vs \(String(format: "%.3f", origSkyExp * 0.5)))")

        let reverted = NeuralAestheticEngine.applyStrength(
            0.0, from: 0.5, baseline: merged.baseline, target: merged.target,
            onto: half, lastApplied: NeuralAestheticEngine.applyStrength(0.5, from: 0, baseline: merged.baseline, target: merged.target, onto: merged.baseline, lastApplied: nil)
        )
        check(reverted.masks == [manualMask],
              "撤销自动（strength=0）精确移除全部 AI 局部蒙版并恢复原 p.masks")

        let resetCleaned = NeuralAestheticEngine.resetNeuralManagedFields(in: merged.applied)
        check(resetCleaned.masks == [manualMask],
              "resetNeuralManagedFields 仅清除 AI 局部蒙版并完整保留手动蒙版")

        // A4: Bundled v1 AestheticBase.mlmodelc backward compatibility & inference latency
        print("\n[A4] 内置 v1 AestheticBase.mlmodelc（7.3 MB）兼容与推理耗时")
        let modelURL = URL(fileURLWithPath: "Resources/Models/AestheticBase.mlmodelc")
        if FileManager.default.fileExists(atPath: modelURL.path) {
            NeuralAestheticEngine.shared.setModelOverride(modelURL)
            _ = NeuralAestheticEngine.shared.predict(for: backlitCI, base: EditParams(), style: .auto)
            let pred = NeuralAestheticEngine.shared.predict(for: backlitCI, base: EditParams(), style: .auto)
            NeuralAestheticEngine.shared.setModelOverride(nil)
            if let pred {
                check(pred.params52.count == 52 && pred.params52.allSatisfy(\.isFinite)
                      && pred.embedding256.count == 256 && pred.embedding256.allSatisfy(\.isFinite)
                      && pred.elapsedMs < 150.0,
                      String(format: "v1 模型兼容运行正常，推理 %.1f ms < 150 ms，AI 局部蒙版=%d", pred.elapsedMs, pred.localMasks.count))
            } else {
                check(false, "v1 模型推理返回 nil")
            }
        } else {
            check(false, "未找到 Resources/Models/AestheticBase.mlmodelc")
        }

        print("\n== Summary: \(passed) passed, \(failed) failed ==")
        if failed > 0 { exit(1) }
    }
}
