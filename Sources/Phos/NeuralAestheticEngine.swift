import Foundation
import Accelerate
import CoreImage
import CoreGraphics
import Vision
import CoreML

/// 通用审美底座预测风格选项。
enum AestheticBaseStyle: Int, CaseIterable, Codable, Identifiable, Sendable {
    case auto = -1
    case universal = 0
    case portraitCommercial = 1
    case portraitNatural = 2

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .auto: return "智能自适应"
        case .universal: return "通用自然通透"
        case .portraitCommercial: return "商业通透人像"
        case .portraitNatural: return "自然克制人像"
        }
    }
}

/// Core ML `AestheticBase` 单次前向推理输出。
struct NeuralAestheticPrediction: Sendable {
    var params: EditParams
    var params52: [Float]
    var embedding256: [Float]
    var styleUsed: AestheticBaseStyle
    var elapsedMs: Double
}

/// Phase 2B 端侧通用审美底座引擎（`AestheticBase.mlmodelc`）：
/// 1) 优先加载用户目录 `~/Library/Application Support/Phos/Models/AestheticBase.mlmodelc`，
///    其次加载内嵌于 `Phos.app/Contents/Resources/Models/AestheticBase.mlmodelc`；
/// 2) 使用与 PyTorch 训练侧 1:1 严格对齐的 `256×256` sRGB + 48 维测光/空间/Vision 人脸 ROI 特征 + 3 风格向量；
/// 3) 直接输出全套可微调 `EditParams`（52 维）与 L2 归一化 256 维审美语义嵌入；未安装模型时优雅返回 nil 以便回退。
final class NeuralAestheticEngine: @unchecked Sendable {
    static let shared = NeuralAestheticEngine()

    static let inputSide = 256
    static let auxDim = 48
    static let paramsDim = 52
    static let embeddingDim = 256

    private let lock = NSLock()
    private let loadingLock = NSLock()
    private var rejectedUserModel = false

    var usingBundledFallback: Bool {
        lock.lock()
        defer { lock.unlock() }
        return rejectedUserModel && cachedModel != nil
    }
    private var cachedModel: MLModel?
    private var loadedFromURL: URL?
    private var loadAttempted = false
    private var overrideModelURL: URL?
    private var resetEpoch: UInt64 = 0

    /// 用户导入/覆盖模型路径（优先级最高）。
    var installedModelURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Phos/Models/AestheticBase.mlmodelc")
    }

    /// 随安装包内嵌的模型路径（CF 免费版直发包可内嵌 INT8 量化版）。
    var bundledModelURL: URL? {
        if let u = Bundle.main.url(forResource: "AestheticBase", withExtension: "mlmodelc", subdirectory: "Models") {
            return u
        }
        return Bundle.main.url(forResource: "AestheticBase", withExtension: "mlmodelc")
    }

    var activeModelURL: URL? {
        let fm = FileManager.default
        lock.lock()
        let overrideURL = overrideModelURL
        let skipUserModel = rejectedUserModel
        lock.unlock()
        if let overrideURL, fm.fileExists(atPath: overrideURL.path) {
            return overrideURL
        }
        if !skipUserModel, fm.fileExists(atPath: installedModelURL.path) {
            return installedModelURL
        }
        if let bundled = bundledModelURL, fm.fileExists(atPath: bundled.path) {
            return bundled
        }
        return nil
    }

    var isModelInstalled: Bool {
        activeModelURL != nil
    }

    var isUserInstalledModel: Bool {
        FileManager.default.fileExists(atPath: installedModelURL.path)
    }

    var isBundledModel: Bool {
        !isUserInstalledModel && bundledModelURL != nil
    }

    var modelSizeDescription: String? {
        guard let url = activeModelURL,
              let en = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else {
            return nil
        }
        var total: Int64 = 0
        for case let file as URL in en {
            if let sz = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(sz)
            }
        }
        let mb = Double(total) / (1024.0 * 1024.0)
        return String(format: "%.1f MB", max(0.1, mb))
    }

    /// 支持导入 `.mlmodelc`、`.mlpackage` 或 Kaggle 导出的 `.mlpackage.zip`。
    func installModel(from sourceURL: URL) throws {
        let fm = FileManager.default
        let dir = installedModelURL.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let ext = sourceURL.pathExtension.lowercased()
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("phos-aes-install-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        var packageURL = sourceURL
        if ext == "zip" {
            let unzipDir = tempRoot.appendingPathComponent("unzip", isDirectory: true)
            try fm.createDirectory(at: unzipDir, withIntermediateDirectories: true)
            try Self.unzip(sourceURL, to: unzipDir)
            if let foundCompiled = Self.findBundle(in: unzipDir, extension: "mlmodelc") {
                packageURL = foundCompiled
            } else if let foundPkg = Self.findBundle(in: unzipDir, extension: "mlpackage") {
                packageURL = foundPkg
            } else {
                throw NSError(
                    domain: "Phos.NeuralAesthetic",
                    code: 2001,
                    userInfo: [NSLocalizedDescriptionKey: "压缩包中未找到 .mlpackage 或 .mlmodelc 模型"]
                )
            }
        }

        let staging = dir.appendingPathComponent(".aesthetic-install-\(UUID().uuidString).mlmodelc")
        if fm.fileExists(atPath: staging.path) { try? fm.removeItem(at: staging) }
        defer { try? fm.removeItem(at: staging) }

        if packageURL.pathExtension.lowercased() == "mlmodelc" {
            try fm.copyItem(at: packageURL, to: staging)
        } else {
            let compiled = try MLModel.compileModel(at: packageURL)
            try fm.moveItem(at: compiled, to: staging)
        }

        // A .mlmodelc directory is not necessarily an AestheticBase model.
        // Validate the compiled package before replacing a working installation.
        guard Self.openCompatibleModel(at: staging) != nil else {
            throw NSError(domain: "Phos.NeuralAesthetic", code: 2002,
                          userInfo: [NSLocalizedDescriptionKey: L10n.tr("无法读取或识别此初修模型，请选择有效的 AestheticBase 模型。已保留原模型。")])
        }
        if fm.fileExists(atPath: installedModelURL.path) {
            _ = try fm.replaceItemAt(installedModelURL, withItemAt: staging)
        } else {
            try fm.moveItem(at: staging, to: installedModelURL)
        }
        resetCache()
    }

    func removeModel() throws {
        if FileManager.default.fileExists(atPath: installedModelURL.path) {
            try FileManager.default.removeItem(at: installedModelURL)
        }
        resetCache()
    }

    func resetCache() {
        lock.lock()
        resetEpoch &+= 1
        cachedModel = nil
        loadedFromURL = nil
        rejectedUserModel = false
        loadAttempted = false
        lock.unlock()
    }

    func setModelOverride(_ url: URL?) {
        lock.lock()
        resetEpoch &+= 1
        overrideModelURL = url
        cachedModel = nil
        loadedFromURL = nil
        rejectedUserModel = false
        loadAttempted = false
        lock.unlock()
    }

    private static func openCompatibleModel(at url: URL) -> MLModel? {
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .all
        guard let model = try? MLModel(contentsOf: url, configuration: cfg) else { return nil }
        let description = model.modelDescription
        let inputs = description.inputDescriptionsByName
        let expected = ["image": [1, 3, inputSide, inputSide], "aux_features": [1, auxDim], "style_weights": [1, 3]]
        for (name, shape) in expected {
            guard let constraint = inputs[name]?.multiArrayConstraint, constraint.dataType == .float32,
                  constraint.shape.map(\.intValue) == shape else { return nil }
        }
        guard inputs.allSatisfy({ expected[$0.key] != nil || $0.value.isOptional }),
              let output = description.outputDescriptionsByName["params_52"]?.multiArrayConstraint,
              output.shape.map(\.intValue) == [1, paramsDim] else { return nil }
        return model
    }

    private func loadModel() -> MLModel? {
        // Two batch workers may reach a cold cache at the same time. Neither
        // file lookup nor Core ML initialization should block UI state reads.
        loadingLock.lock()
        defer { loadingLock.unlock() }
        lock.lock()
        let epoch = resetEpoch
        lock.unlock()
        let targetURL = activeModelURL
        lock.lock()
        guard epoch == resetEpoch else { lock.unlock(); return nil }
        if loadAttempted, loadedFromURL == targetURL {
            let cached = cachedModel
            lock.unlock()
            return cached
        }
        let allowFallback = overrideModelURL == nil
        lock.unlock()

        var selected = targetURL
        var model = selected.flatMap { Self.openCompatibleModel(at: $0) }
        let failedUserImport = allowFallback && targetURL == installedModelURL && model == nil
        if failedUserImport {
            selected = bundledModelURL
            model = selected.flatMap { Self.openCompatibleModel(at: $0) }
        }
        lock.lock()
        defer { lock.unlock() }
        guard resetEpoch == epoch else { return nil }
        if failedUserImport { rejectedUserModel = true }
        loadedFromURL = selected
        cachedModel = model
        loadAttempted = true
        return model
    }

    // MARK: - 1:1 对齐特征提取与解码（零模型状态下也可单独测试）

    struct ExtractedInputs: Sendable {
        var rgbPlanar256: [Float] // 3 * 256 * 256 (NCHW)
        var aux48: [Float]        // 48 维测光/空间/Vision人脸ROI/EXIF
        var hasFace: Bool
        var faceAreaRatio: Double
        var skinShare: Double
        var medianLuma: Double
        var darkPixelShare: Double
    }

    struct ResolvedRouting: Sendable {
        var styleWeights: [Float]
        var resolvedStyle: AestheticBaseStyle
        var isLowLight: Bool
    }

    /// 统一智能风格路由（端侧推理与离线盲测共用）：依据人脸面积比例平滑混合人像/通用权重，不再被暖色木墙等非人像区域误触发。
    static func resolveStyleRouting(for extracted: ExtractedInputs, requested: AestheticBaseStyle) -> ResolvedRouting {
        let isLowLight = extracted.medianLuma < 0.24 && extracted.darkPixelShare >= 0.42
        switch requested {
        case .auto:
            if extracted.hasFace {
                let pw: Double
                if isLowLight {
                    pw = min(max((extracted.faceAreaRatio - 0.008) / 0.045, 0.25), 0.30)
                } else {
                    pw = min(max((extracted.faceAreaRatio - 0.003) / 0.012, 0.65), 1.0)
                }
                let weights: [Float] = [Float(1.0 - pw), Float(pw * 0.55), Float(pw * 0.45)]
                let resolved: AestheticBaseStyle = isLowLight ? .universal : .portraitCommercial
                return ResolvedRouting(styleWeights: weights, resolvedStyle: resolved, isLowLight: isLowLight)
            }
            return ResolvedRouting(styleWeights: [1.0, 0.0, 0.0], resolvedStyle: .universal, isLowLight: isLowLight)
        case .universal:
            return ResolvedRouting(styleWeights: [1.0, 0.0, 0.0], resolvedStyle: .universal, isLowLight: isLowLight)
        case .portraitCommercial:
            return ResolvedRouting(styleWeights: [0.0, 1.0, 0.0], resolvedStyle: .portraitCommercial, isLowLight: isLowLight)
        case .portraitNatural:
            return ResolvedRouting(styleWeights: [0.0, 0.0, 1.0], resolvedStyle: .portraitNatural, isLowLight: isLowLight)
        }
    }

    /// 夜景/低照度黑位护栏：在智能自适应模式下禁止大幅负对比、抬高黑位及红棕暗部调色，保住夜景纯净黑场。
    static func applyLowLightGuardrail(
        to predicted: EditParams,
        isLowLight: Bool,
        requestedStyle: AestheticBaseStyle
    ) -> EditParams {
        guard isLowLight && requestedStyle == .auto else { return predicted }
        var out = predicted
        out.contrast = max(out.contrast, -6.0)
        out.blacks = min(out.blacks, 2.0)
        out.saturation = max(out.saturation, -10.0)
        out.gradeShadow.sat = min(out.gradeShadow.sat, 6.0)
        out.gradeShadow.lum = min(max(out.gradeShadow.lum, -3.0), 2.0)
        if out.lumaCurve.points.count >= 2 {
            var pts = out.lumaCurve.points
            pts[0][1] = min(max(pts[0][1], 0.0), 0.015)
            for i in 1..<pts.count {
                pts[i][1] = max(pts[i - 1][1], pts[i][1])
            }
            out.lumaCurve = ToneCurve(points: pts)
        }
        return out
    }

    /// 综合自适应护栏：叠加低照度黑位护栏、防暗部死黑柔化，以及高调逆光暗主体质感保护。
    static func applyAutoToneGuardrails(
        to predicted: EditParams,
        extracted: ExtractedInputs,
        routing: ResolvedRouting,
        requestedStyle: AestheticBaseStyle
    ) -> EditParams {
        var out = applyLowLightGuardrail(to: predicted, isLowLight: routing.isLowLight, requestedStyle: requestedStyle)
        guard requestedStyle == .auto else { return out }

        // The model can pull blacks and shadows down together. Protect texture
        // in dark clothes/hair and avoid adding strong chroma to neutral tones.
        out.blacks = max(-7, out.blacks)
        if out.shadows < -8 { out.shadows = -8 + (out.shadows + 8) * 0.30 }
        if extracted.medianLuma > 0.72 && extracted.darkPixelShare >= 0.04 {
            out.exposure = max(out.exposure, -0.45)
            out.shadows = max(out.shadows, 12)
        }
        out.saturation *= out.saturation > 0 ? 0.58 : 0.85
        out.vibrance *= 0.74
        out.gradeShadow.sat *= 0.5
        out.gradeMid.sat *= 0.5
        out.gradeHigh.sat *= 0.5

        // Full portrait strength only when the detected face is large enough.
        // Reuse the input histogram and face measurements without another render.
        func unit(_ v: Double) -> Double { min(1, max(0, v)) }
        let portrait = extracted.hasFace ? unit(extracted.faceAreaRatio / 0.005) : 0
        let strength = 0.72 + 0.28 * portrait
        let exposure = out.exposure
        if strength < 1 {
            var neutral = EditParams()
            neutral.aiDenoise = out.aiDenoise
            neutral.aiDenoiseDetail = out.aiDenoiseDetail
            out = applyStrength(strength, from: 0, baseline: neutral, target: out, onto: out, lastApplied: nil)
        }
        if extracted.aux48.count >= auxDim {
            let faceLightness = Double(extracted.aux48[43])
            let brightTail = Double(extracted.aux48[16]) // 95th percentile, sRGB luminance
            let faceRisk = unit((0.82 - faceLightness) * 5) * unit((0.27 - exposure) * 1.8) * portrait
            let boost = 0.16 * faceRisk
            out.shadows += faceRisk * max(0, 6 - out.shadows)
            let pressure = unit((brightTail - 0.67) * 5 + max(0, exposure) * 1.1) * unit((exposure + 1) * 2.5)
            let trim = unit(pressure + boost * 2) * 0.55
            out.whites -= max(0, out.whites) * trim
            out.highlights -= max(0, out.highlights) * trim
            out.exposure += boost - 0.10 * unit((exposure - 0.10) * 3) * pressure
        }
        return out
    }

    /// 重置 AI 底座托管的 52 维影调/白平衡/曲线/三轮调色/HSL 与自动蒙版回默认值，完整保留裁剪、几何、消除、锐化、镜头、颗粒等手动编辑。
    static func resetNeuralManagedFields(in base: EditParams) -> EditParams {
        var clean = AutoTone.resetAutoManagedFields(in: base)
        let d = EditParams()
        clean.temperature = d.temperature
        clean.tint = d.tint
        clean.contrastPivot = d.contrastPivot
        clean.highlightRolloff = d.highlightRolloff
        clean.whites = d.whites
        clean.blacks = d.blacks
        clean.saturation = d.saturation
        clean.lumaCurve = d.lumaCurve
        clean.gradeShadow = d.gradeShadow
        clean.gradeMid = d.gradeMid
        clean.gradeHigh = d.gradeHigh
        clean.gradeBlend = d.gradeBlend
        clean.gradeBalance = d.gradeBalance
        clean.hsl = d.hsl
        return clean
    }

    /// The model suggests absolute tones. Keep the pre-click state as 0%, not
    /// the neutral model input. Hand-tuned color tools and local masks stay intact.
    static func mergePrediction(
        _ predicted: EditParams,
        cleanStart: EditParams,
        captured: EditParams,
        current: EditParams,
        restoring original: EditParams? = nil
    ) -> (baseline: EditParams, target: EditParams, applied: EditParams) {
        let before = original ?? captured
        var baseline = current
        var target = current
        let defaults = EditParams()
        func merge<T: Equatable>(_ key: WritableKeyPath<EditParams, T>, protect: Bool = false) {
            guard current[keyPath: key] == captured[keyPath: key],
                  !protect || before[keyPath: key] == defaults[keyPath: key] else { return }
            baseline[keyPath: key] = before[keyPath: key]
            target[keyPath: key] = predicted[keyPath: key]
        }
        merge(\.exposure)
        merge(\.contrast)
        merge(\.contrastPivot)
        merge(\.highlightRolloff)
        merge(\.highlights)
        merge(\.shadows)
        merge(\.whites)
        merge(\.blacks)
        merge(\.vibrance)
        merge(\.saturation)
        if before.temperature == 0 && before.tint == 0 && before.whiteBalanceGains == defaults.whiteBalanceGains,
           current.whiteBalanceGains == captured.whiteBalanceGains,
           current.temperature == captured.temperature, current.tint == captured.tint {
            merge(\.temperature)
            merge(\.tint)
        }
        merge(\.lumaCurve, protect: true)
        merge(\.gradeShadow, protect: true)
        merge(\.gradeMid, protect: true)
        merge(\.gradeHigh, protect: true)
        merge(\.gradeBlend, protect: true)
        merge(\.gradeBalance, protect: true)
        for i in 0..<8 where before.hsl[i] == defaults.hsl[i] && current.hsl[i] == captured.hsl[i] {
            baseline.hsl[i] = before.hsl[i]
            target.hsl[i] = predicted.hsl[i]
        }
        if predicted.aiDenoise != cleanStart.aiDenoise && before.aiDenoise == defaults.aiDenoise,
           current.aiDenoise == captured.aiDenoise {
            merge(\.aiDenoise)
            merge(\.aiDenoiseDetail, protect: true)
        }
        return (baseline, target, target)
    }

    /// 字段限定强度调节：仅在 AI 实际托管字段上按强度插值，绝不回滚用户后来添加的裁剪、传统/手动降噪、手绘蒙版、颗粒或 LUT。
    static func applyStrength(
        _ strength: Double,
        from previousStrength: Double,
        baseline: EditParams,
        target: EditParams,
        onto current: EditParams,
        lastApplied: EditParams?
    ) -> EditParams {
        let nextK = min(max(strength, 0.0), 1.5)
        let prevK = min(max(previousStrength, 0.0), 1.5)
        var out = current

        func interp(_ b: Double, _ t: Double, k: Double, _ range: ClosedRange<Double>) -> Double {
            if k == 0 { return b }
            if k == 1 { return t }
            let v = b + (t - b) * k
            return min(max(v, range.lowerBound), range.upperBound)
        }
        func applyScalar(_ kp: WritableKeyPath<EditParams, Double>, _ range: ClosedRange<Double>) {
            let b = baseline[keyPath: kp], t = target[keyPath: kp]
            guard abs(t - b) > 1e-6 else { return }
            let prevV = interp(b, t, k: prevK, range)
            let nextV = interp(b, t, k: nextK, range)
            if let last = lastApplied, abs(current[keyPath: kp] - last[keyPath: kp]) >= 1e-5 {
                out[keyPath: kp] = min(max(current[keyPath: kp] + (nextV - prevV), range.lowerBound), range.upperBound)
            } else {
                out[keyPath: kp] = nextV
            }
        }
        func interpCurve(_ b: ToneCurve, _ t: ToneCurve, k: Double) -> ToneCurve {
            if k == 0 { return b }
            if k == 1 { return t }
            let xs = [0.0, 0.25, 0.5, 0.75, 1.0]
            var pts: [[Double]] = []
            var prevY = 0.0
            for x in xs {
                let raw = b.value(at: x) + (t.value(at: x) - b.value(at: x)) * k
                let y = min(max(max(prevY, raw), 0.0), 1.0)
                pts.append([x, y])
                prevY = y
            }
            return ToneCurve(points: pts)
        }
        func interpGrade(_ b: ColorGrade, _ t: ColorGrade, k: Double) -> ColorGrade {
            if k == 0 { return b }
            if k == 1 { return t }
            let bRad = b.hue * .pi / 180.0
            let tRad = t.hue * .pi / 180.0
            let x = (b.sat * cos(bRad)) + (t.sat * cos(tRad) - b.sat * cos(bRad)) * k
            let y = (b.sat * sin(bRad)) + (t.sat * sin(tRad) - b.sat * sin(bRad)) * k
            let sat = min(max(hypot(x, y), 0.0), 100.0)
            let hue = sat < 0.5 ? 0.0 : wrappedDegrees(atan2(y, x) * 180.0 / .pi)
            var g = ColorGrade(hue: hue, sat: sat)
            g.lum = min(max(b.lum + (t.lum - b.lum) * k, -100.0), 100.0)
            return g
        }

        applyScalar(\.exposure, -5...5)
        applyScalar(\.temperature, -100...100)
        applyScalar(\.tint, -100...100)
        applyScalar(\.contrast, -100...100)
        applyScalar(\.contrastPivot, -50...50)
        applyScalar(\.highlightRolloff, 0...100)
        applyScalar(\.highlights, -100...100)
        applyScalar(\.shadows, -100...100)
        applyScalar(\.whites, -100...100)
        applyScalar(\.blacks, -100...100)
        applyScalar(\.vibrance, -100...100)
        applyScalar(\.saturation, -100...100)
        applyScalar(\.gradeBlend, 0...100)
        applyScalar(\.gradeBalance, -100...100)

        if baseline.lumaCurve != target.lumaCurve {
            if lastApplied == nil || current.lumaCurve == lastApplied?.lumaCurve {
                out.lumaCurve = interpCurve(baseline.lumaCurve, target.lumaCurve, k: nextK)
            }
        }
        if baseline.gradeShadow != target.gradeShadow,
           (lastApplied == nil || current.gradeShadow == lastApplied?.gradeShadow) {
            out.gradeShadow = interpGrade(baseline.gradeShadow, target.gradeShadow, k: nextK)
        }
        if baseline.gradeMid != target.gradeMid,
           (lastApplied == nil || current.gradeMid == lastApplied?.gradeMid) {
            out.gradeMid = interpGrade(baseline.gradeMid, target.gradeMid, k: nextK)
        }
        if baseline.gradeHigh != target.gradeHigh,
           (lastApplied == nil || current.gradeHigh == lastApplied?.gradeHigh) {
            out.gradeHigh = interpGrade(baseline.gradeHigh, target.gradeHigh, k: nextK)
        }
        for i in 0..<8 {
            let b = baseline.hsl[i], t = target.hsl[i]
            guard b != t else { continue }
            let nextBand = HSLBand(
                hue: interp(b.hue, t.hue, k: nextK, -100...100),
                sat: interp(b.sat, t.sat, k: nextK, -100...100),
                lum: interp(b.lum, t.lum, k: nextK, -100...100)
            )
            if lastApplied == nil || current.hsl[i] == lastApplied?.hsl[i] {
                out.hsl[i] = nextBand
            } else {
                let prevBand = HSLBand(
                    hue: interp(b.hue, t.hue, k: prevK, -100...100),
                    sat: interp(b.sat, t.sat, k: prevK, -100...100),
                    lum: interp(b.lum, t.lum, k: prevK, -100...100)
                )
                out.hsl[i] = HSLBand(
                    hue: min(max(current.hsl[i].hue + (nextBand.hue - prevBand.hue), -100), 100),
                    sat: min(max(current.hsl[i].sat + (nextBand.sat - prevBand.sat), -100), 100),
                    lum: min(max(current.hsl[i].lum + (nextBand.lum - prevBand.lum), -100), 100)
                )
            }
        }

        if abs(target.aiDenoise - baseline.aiDenoise) > 1e-6 {
            applyScalar(\.aiDenoise, 0...100)
            applyScalar(\.aiDenoiseDetail, 0...100)
        }
        return out
    }

    /// 提取与 PyTorch `compute_aux_features_torch` 完全对齐的输入张量与 48 维辅助特征。
    static func extractInputs(from source: CIImage, exif: PhotoEXIFHints? = nil) -> ExtractedInputs {
        let side = inputSide
        let n = side * side
        let extent = source.extent
        let normalized = source.cropped(to: extent)
            .transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .transformed(by: CGAffineTransform(scaleX: CGFloat(side) / max(1, extent.width),
                                               y: CGFloat(side) / max(1, extent.height)))

        var rgba = [UInt8](repeating: 0, count: n * 4)
        Engine.ctx.render(normalized, toBitmap: &rgba, rowBytes: side * 4,
                          bounds: CGRect(x: 0, y: 0, width: side, height: side),
                          format: .RGBA8, colorSpace: Engine.srgb)

        var planar = [Float](repeating: 0, count: 3 * n)
        var bins = [Double](repeating: 0, count: 12)
        var lumas = [Double](); lumas.reserveCapacity(n)
        var labL = [Double](repeating: 0, count: n)
        var labA = [Double](repeating: 0, count: n)
        var labB = [Double](repeating: 0, count: n)

        var sumL = 0.0, sumA = 0.0, sumB = 0.0, sumC = 0.0
        var shL = 0.0, shA = 0.0, shB = 0.0, shN = 0.0
        var hiL = 0.0, hiA = 0.0, hiB = 0.0, hiN = 0.0
        var skL = 0.0, skA = 0.0, skB = 0.0, skN = 0.0
        var gridL = [Double](repeating: 0, count: 9)
        var gridN = [Double](repeating: 0, count: 9)
        var centerL = 0.0, centerN = 0.0
        var borderL = 0.0, borderN = 0.0
        var darkCount = 0

        for row in 0..<side {
            let gy = min(2, (row * 3) / side)
            let inCenterY = row >= side / 4 && row < (side * 3) / 4
            for col in 0..<side {
                let gx = min(2, (col * 3) / side)
                let i = row * side + col
                let o = i * 4
                let r = Double(rgba[o]) / 255.0
                let g = Double(rgba[o + 1]) / 255.0
                let b = Double(rgba[o + 2]) / 255.0

                planar[i] = Float(r)
                planar[n + i] = Float(g)
                planar[2 * n + i] = Float(b)

                let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
                if y < 0.14 { darkCount += 1 }
                lumas.append(y)
                let bin = min(11, max(0, Int(y * 12.0)))
                bins[bin] += 1.0

                let lab = srgbToOKLab(r: rgba[o], g: rgba[o + 1], b: rgba[o + 2])
                labL[i] = lab.L; labA[i] = lab.a; labB[i] = lab.b
                let chroma = hypot(lab.a, lab.b)
                sumL += lab.L; sumA += lab.a; sumB += lab.b; sumC += chroma

                let gIdx = gy * 3 + gx
                gridL[gIdx] += lab.L; gridN[gIdx] += 1.0
                if inCenterY && col >= side / 4 && col < (side * 3) / 4 {
                    centerL += lab.L; centerN += 1.0
                } else {
                    borderL += lab.L; borderN += 1.0
                }

                if lab.L < 0.38 {
                    shL += lab.L; shA += lab.a; shB += lab.b; shN += 1.0
                } else if lab.L > 0.72 {
                    hiL += lab.L; hiA += lab.a; hiB += lab.b; hiN += 1.0
                }

                let hueDeg = wrappedDegrees(atan2(lab.b, lab.a) * 180.0 / .pi)
                if hueDeg >= 22 && hueDeg <= 72 && chroma >= 0.025 && chroma <= 0.16 && lab.L >= 0.28 && lab.L <= 0.92 {
                    skL += lab.L; skA += lab.a; skB += lab.b; skN += 1.0
                }
            }
        }

        let invN = 1.0 / Double(max(1, n))
        vDSP_vsortD(&lumas, vDSP_Length(lumas.count), 1)
        func quantile(_ q: Double) -> Double {
            guard !lumas.isEmpty else { return 0.45 }
            let idx = min(lumas.count - 1, max(0, Int((Double(lumas.count - 1) * q).rounded())))
            return lumas[idx]
        }

        let meanLab = [sumL * invN, sumA * invN, sumB * invN]
        let shadowLab = shN > 0 ? [shL / shN, shA / shN, shB / shN] : meanLab
        let highLab = hiN > 0 ? [hiL / hiN, hiA / hiN, hiB / hiN] : meanLab
        let skinShare = skN * invN
        let skinLab = skN > 0 ? [skL / skN, skA / skN, skB / skN] : meanLab

        var hasFace = false
        var faceAreaRatio = 0.0
        var faceROILab = skinLab
        // Match the 384px aspect-preserving Vision input used to prepare face
        // boxes for training. Only the tensor itself needs a square resize.
        let scale = min(1, 384 / max(1, extent.width, extent.height))
        let faceImage = source.cropped(to: extent)
            .transformed(by: .init(translationX: -extent.minX, y: -extent.minY))
            .transformed(by: .init(scaleX: scale, y: scale))
        if let cg = Engine.ctx.createCGImage(faceImage, from: faceImage.extent.integral, format: .RGBA8, colorSpace: Engine.srgb) {
            let faceReq = VNDetectFaceRectanglesRequest()
            try? VNImageRequestHandler(cgImage: cg, options: [:]).perform([faceReq])
            let valid = (faceReq.results ?? []).filter { $0.boundingBox.height >= 0.04 }
            if let main = valid.max(by: {
                ($0.boundingBox.width * $0.boundingBox.height) < ($1.boundingBox.width * $1.boundingBox.height)
            }) {
                let bb = main.boundingBox
                hasFace = true
                faceAreaRatio = min(max(Double(bb.width * bb.height), 0), 1)
                let insetX = bb.width * 0.20
                let insetY = bb.height * 0.20
                let rMin = max(0, min(side - 1, Int(((1.0 - (bb.maxY - insetY)) * Double(side)).rounded(.down))))
                let rMax = max(rMin, min(side - 1, Int(((1.0 - (bb.minY + insetY)) * Double(side)).rounded(.up))))
                let cMin = max(0, min(side - 1, Int(((bb.minX + insetX) * Double(side)).rounded(.down))))
                let cMax = max(cMin, min(side - 1, Int(((bb.maxX - insetX) * Double(side)).rounded(.up))))
                var fL = 0.0, fA = 0.0, fB = 0.0, fN = 0.0
                for row in rMin...rMax {
                    for col in cMin...cMax {
                        let i = row * side + col
                        fL += labL[i]; fA += labA[i]; fB += labB[i]; fN += 1.0
                    }
                }
                if fN > 0 {
                    faceROILab = [fL / fN, fA / fN, fB / fN]
                }
            }
        }

        let logISOnorm: Double = {
            guard let iso = exif?.iso, iso > 0 else { return 0 }
            let raw = log2(Double(max(iso, 50)) / 100.0) / 6.0
            return min(max(raw, -1.0), 2.0)
        }()
        let isRawFlag: Double = (exif?.isRAW ?? true) ? 1.0 : 0.0

        var aux = [Float]()
        aux.reserveCapacity(auxDim)
        for b in 0..<12 { aux.append(Float(bins[b] * invN)) }
        for q in [0.05, 0.25, 0.50, 0.75, 0.95] { aux.append(Float(quantile(q))) }
        for v in meanLab { aux.append(Float(v)) }
        for v in shadowLab { aux.append(Float(v)) }
        for v in highLab { aux.append(Float(v)) }
        aux.append(Float(sumC * invN))
        aux.append(Float(skinShare))
        for v in skinLab { aux.append(Float(v)) }
        for gIdx in 0..<9 {
            aux.append(Float(gridN[gIdx] > 0 ? (gridL[gIdx] / gridN[gIdx]) : meanLab[0]))
        }
        let diff = (centerN > 0 && borderN > 0) ? ((centerL / centerN) - (borderL / borderN)) : 0
        aux.append(Float(diff))
        aux.append(hasFace ? 1.0 : 0.0)
        aux.append(Float(faceAreaRatio))
        for v in faceROILab { aux.append(Float(v)) }
        aux.append(Float(logISOnorm))
        aux.append(Float(isRawFlag))

        let medianLuma = quantile(0.50)
        let darkPixelShare = Double(darkCount) * invN

        return ExtractedInputs(
            rgbPlanar256: planar,
            aux48: aux,
            hasFace: hasFace,
            faceAreaRatio: faceAreaRatio,
            skinShare: skinShare,
            medianLuma: medianLuma,
            darkPixelShare: darkPixelShare
        )
    }

    static func decodeParams52(_ v: [Float], onto base: EditParams) -> EditParams {
        guard v.count >= paramsDim else { return base }
        func val(_ i: Int) -> Double {
            let x = Double(v[i])
            return x.isFinite ? x : 0
        }
        func clamp(_ x: Double, _ r: ClosedRange<Double>) -> Double {
            min(max(x, r.lowerBound), r.upperBound)
        }

        var out = base
        out.exposure = clamp(val(0), -2.5...2.5)
        out.temperature = clamp(val(1), -55...55)
        out.tint = clamp(val(2), -45...45)
        out.contrast = clamp(val(3), -60...60)
        out.contrastPivot = clamp(val(4), -30...30)
        out.highlightRolloff = clamp(val(5), 0...60)
        out.highlights = clamp(val(6), -80...80)
        out.shadows = clamp(val(7), -80...80)
        out.whites = clamp(val(8), -60...60)
        out.blacks = clamp(val(9), -60...60)
        out.vibrance = clamp(val(10), -45...45)
        out.saturation = clamp(val(11), -35...35)

        let xs = [0.0, 0.25, 0.5, 0.75, 1.0]
        var pts: [[Double]] = []
        var prevY = 0.0
        for (i, x) in xs.enumerated() {
            let y = clamp(max(prevY, val(12 + i)), 0...1)
            pts.append([x, y])
            prevY = y
        }
        out.lumaCurve = ToneCurve(points: pts)

        func decodeGrade(_ baseIdx: Int) -> ColorGrade {
            let gx = val(baseIdx)
            let gy = val(baseIdx + 1)
            let sat = clamp(hypot(gx, gy), 0...100)
            let hue = sat < 0.5 ? 0 : wrappedDegrees(atan2(gy, gx) * 180.0 / .pi)
            var g = ColorGrade(hue: hue, sat: sat)
            g.lum = clamp(val(baseIdx + 2), -100...100)
            return g
        }
        out.gradeShadow = decodeGrade(17)
        out.gradeMid = decodeGrade(20)
        out.gradeHigh = decodeGrade(23)
        out.gradeBlend = clamp(val(26), 0...100)
        out.gradeBalance = clamp(val(27), -100...100)

        var hsl = out.hsl
        for b in 0..<8 {
            let idx = 28 + b * 3
            hsl[b].hue = clamp(val(idx), -60...60)
            hsl[b].sat = clamp(val(idx + 1), -100...100)
            hsl[b].lum = clamp(val(idx + 2), -100...100)
        }
        out.hsl = hsl
        return out
    }

    /// `decodeParams52` 的严格逆变换：将护栏裁剪后的 `EditParams` 编码为 52 维通用底座向量。
    static func encodeParams52(_ p: EditParams) -> [Float] {
        func f(_ x: Double) -> Float {
            x.isFinite ? Float(x) : 0
        }
        var out = [Float](repeating: 0, count: paramsDim)
        out[0] = f(p.exposure)
        out[1] = f(p.temperature)
        out[2] = f(p.tint)
        out[3] = f(p.contrast)
        out[4] = f(p.contrastPivot)
        out[5] = f(p.highlightRolloff)
        out[6] = f(p.highlights)
        out[7] = f(p.shadows)
        out[8] = f(p.whites)
        out[9] = f(p.blacks)
        out[10] = f(p.vibrance)
        out[11] = f(p.saturation)

        let xs = [0.0, 0.25, 0.5, 0.75, 1.0]
        for (i, x) in xs.enumerated() {
            out[12 + i] = f(p.lumaCurve.value(at: x))
        }

        let grades = [p.gradeShadow, p.gradeMid, p.gradeHigh]
        for (gIdx, g) in grades.enumerated() {
            let rad = g.hue * .pi / 180.0
            let baseIdx = 17 + gIdx * 3
            out[baseIdx] = f(g.sat * cos(rad))
            out[baseIdx + 1] = f(g.sat * sin(rad))
            out[baseIdx + 2] = f(g.lum)
        }
        out[26] = f(p.gradeBlend)
        out[27] = f(p.gradeBalance)

        for b in 0..<8 {
            let idx = 28 + b * 3
            out[idx] = f(p.hsl[b].hue)
            out[idx + 1] = f(p.hsl[b].sat)
            out[idx + 2] = f(p.hsl[b].lum)
        }
        return out
    }

    // MARK: - Core ML 推理入口

    func predict(
        for source: CIImage,
        base: EditParams,
        exif: PhotoEXIFHints? = nil,
        style: AestheticBaseStyle = .auto,
        strength: Double = 1.0
    ) -> NeuralAestheticPrediction? {
        guard let model = loadModel() else { return nil }
        let t0 = CFAbsoluteTimeGetCurrent()
        let aligned = Engine.geometry(source, base)
        let extracted = Self.extractInputs(from: aligned, exif: exif)

        let routing = Self.resolveStyleRouting(for: extracted, requested: style)
        let styleWeights = routing.styleWeights
        let resolvedStyle = routing.resolvedStyle

        guard let imgArr = try? MLMultiArray(shape: [1, 3, NSNumber(value: Self.inputSide), NSNumber(value: Self.inputSide)], dataType: .float32),
              let auxArr = try? MLMultiArray(shape: [1, NSNumber(value: Self.auxDim)], dataType: .float32),
              let styleArr = try? MLMultiArray(shape: [1, 3], dataType: .float32) else {
            return nil
        }
        Self.copy(extracted.rgbPlanar256, into: imgArr)
        Self.copy(extracted.aux48, into: auxArr)
        Self.copy(styleWeights, into: styleArr)

        guard let provider = try? MLDictionaryFeatureProvider(dictionary: [
            "image": MLFeatureValue(multiArray: imgArr),
            "aux_features": MLFeatureValue(multiArray: auxArr),
            "style_weights": MLFeatureValue(multiArray: styleArr),
        ]),
              let output = try? model.prediction(from: provider),
              let pArr = output.featureValue(for: "params_52")?.multiArrayValue else {
            return nil
        }

        guard pArr.count == Self.paramsDim else { return nil }
        let p52 = Self.readFloats(from: pArr, count: Self.paramsDim)
        var predicted = Self.decodeParams52(p52, onto: base)
        predicted = Self.applyAutoToneGuardrails(
            to: predicted,
            extracted: extracted,
            routing: routing,
            requestedStyle: style
        )
        let guardedP52 = Self.encodeParams52(predicted)

        // 保留 EXIF 高 ISO RAW 保边降噪，不强压给 HEIF/JPEG
        if let exif, exif.isRAW, let iso = exif.iso, iso >= 3200 {
            let isoFloor = min(max(25.0 + log2(Double(iso) / 3200.0) * 14.0, 25.0), 50.0)
            predicted.aiDenoise = max(predicted.aiDenoise, isoFloor)
            if predicted.aiDenoiseDetail <= 0 { predicted.aiDenoiseDetail = 55 }
        } else {
            predicted.aiDenoise = base.aiDenoise
        }

        let clampedStr = min(max(strength, 0.0), 1.5)
        let finalParams: EditParams
        if abs(clampedStr - 1.0) < 1e-6 {
            finalParams = predicted
        } else if abs(clampedStr) < 1e-6 {
            finalParams = base
        } else {
            finalParams = Self.applyStrength(clampedStr, from: 0, baseline: base, target: predicted, onto: base, lastApplied: nil)
        }

        let emb256: [Float]
        if let eArr = output.featureValue(for: "embedding_256")?.multiArrayValue {
            emb256 = Self.readFloats(from: eArr, count: Self.embeddingDim)
        } else {
            emb256 = []
        }

        return NeuralAestheticPrediction(
            params: finalParams,
            params52: guardedP52,
            embedding256: emb256,
            styleUsed: resolvedStyle,
            elapsedMs: (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        )
    }

    // MARK: - 内部工具

    private static func copy(_ src: [Float], into arr: MLMultiArray) {
        let count = min(src.count, arr.count)
        let dst = arr.dataPointer.bindMemory(to: Float.self, capacity: arr.count)
        for i in 0..<count {
            dst[i] = src[i]
        }
    }

    private static func readFloats(from arr: MLMultiArray, count: Int) -> [Float] {
        let n = min(count, arr.count)
        var out = [Float](repeating: 0, count: n)
        if arr.dataType == .float32 {
            let ptr = arr.dataPointer.bindMemory(to: Float.self, capacity: arr.count)
            for i in 0..<n {
                let v = ptr[i]
                out[i] = v.isFinite ? v : 0
            }
        } else {
            for i in 0..<n {
                let v = arr[i].floatValue
                out[i] = v.isFinite ? v : 0
            }
        }
        return out
    }

    private static let linearSRGB: [Double] = (0...255).map {
        let c = Double($0) / 255
        return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    private static func srgbToOKLab(r: UInt8, g: UInt8, b: UInt8) -> (L: Double, a: Double, b: Double) {
        let lr = linearSRGB[Int(r)], lg = linearSRGB[Int(g)], lb = linearSRGB[Int(b)]
        let l = 0.4122214708 * lr + 0.5363325363 * lg + 0.0514459929 * lb
        let m = 0.2119034982 * lr + 0.6806995451 * lg + 0.1073969566 * lb
        let s = 0.0883024619 * lr + 0.2817188376 * lg + 0.6299787005 * lb
        let l_ = cbrt(max(l, 0)), m_ = cbrt(max(m, 0)), s_ = cbrt(max(s, 0))
        return (
            0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_,
            1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_,
            0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_
        )
    }

    private static func wrappedDegrees(_ deg: Double) -> Double {
        let r = deg.truncatingRemainder(dividingBy: 360.0)
        return r < 0 ? r + 360.0 : r
    }

    private static func unzip(_ zipURL: URL, to destDir: URL) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-xk", zipURL.path, destDir.path]
        let errPipe = Pipe()
        p.standardError = errPipe
        try p.run()
        // 先排空错误管道再 waitUntilExit，避免 stderr >64KB 时死锁
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            let msg = String(data: errData, encoding: .utf8) ?? ""
            throw NSError(domain: "Phos.NeuralAesthetic", code: Int(p.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: "解压模型失败：\(msg)"])
        }
    }

    private static func findBundle(in root: URL, extension ext: String) -> URL? {
        guard let en = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        for case let u as URL in en {
            if u.path.contains("__MACOSX") || u.lastPathComponent.hasPrefix("._") { continue }
            if u.pathExtension.lowercased() == ext {
                return u
            }
        }
        return nil
    }
}

/// Phase 2B Core ML 通用底座预测适配器：当新档案在已安装 `AestheticBase.mlmodelc` 环境下训练时使用底座预测，
/// 对无底座预缓存的输入无缝回退到 `PhotometricAnchorBasePredictor`。
struct CoreMLAestheticBasePredictor: BaseAestheticPredicting {
    let predictorID = "coreml-aesthetic-base-v1"
    private let fallback = PhotometricAnchorBasePredictor()

    func predictBase(feature: PhotoStyleFeature, anchor: PhotometricAnchor) -> EditParams {
        if let cached = feature.baseAestheticParams, cached.count >= NeuralAestheticEngine.paramsDim {
            return NeuralAestheticEngine.decodeParams52(cached, onto: EditParams())
        }
        return fallback.predictBase(feature: feature, anchor: anchor)
    }
}
