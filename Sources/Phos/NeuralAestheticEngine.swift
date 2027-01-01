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

/// Vision 规则构图候选（视觉左上角归一化坐标 x/y/width/height ∈ [0, 1]，可选水平微调角）。
struct AestheticCrop: Identifiable, Codable, Equatable, Sendable {
    var id: UUID = UUID()
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    var straightenDeg: Double = 0
    var aspectLabel: String
    var reason: String
    var score: Double

    /// 转换为 Core Image / EditParams 底部原点归一化坐标。
    var phosCropX: Double { min(max(x, 0), 1) }
    var phosCropY: Double { min(max(1.0 - y - height, 0), 1) }
    var phosCropW: Double { min(max(width, 0.05), 1.0 - phosCropX) }
    var phosCropH: Double { min(max(height, 0.05), 1.0 - phosCropY) }

    static func hasManualCrop(_ p: EditParams) -> Bool {
        p.cropX > 0.001 || p.cropY > 0.001 || p.cropW < 0.999 || p.cropH < 0.999 || abs(p.straighten) >= 0.05
    }

    func applying(to base: EditParams, imageSize: CGSize) -> EditParams {
        var out = base
        let angle = abs(straightenDeg) >= 0.05 ? min(max(straightenDeg, -8.0), 8.0) : 0.0
        out.straighten = angle
        var nx = phosCropX
        var ny = phosCropY
        var nw = phosCropW
        var nh = phosCropH
        if abs(angle) >= 0.05, imageSize.width > 1, imageSize.height > 1 {
            let clamped = Engine.constrainCropRect(
                x: nx, y: ny, w: nw, h: nh,
                imageSize: imageSize, angleDeg: angle,
                lockedAspect: nil, isMoving: true
            )
            nx = clamped.x; ny = clamped.y; nw = clamped.w; nh = clamped.h
        }
        out.cropX = nx; out.cropY = ny; out.cropW = nw; out.cropH = nh
        return out
    }
}

/// AestheticBase v2 语义区局部标量（12 维：天空 4 / 主体 4 / 人像肤色 4），可转为可编辑可撤销的 AI 局部蒙版。
struct AestheticLocalScalars: Codable, Equatable, Sendable {
    // 天空区
    var skyExposure: Double = 0
    var skyHighlights: Double = 0
    var skySaturation: Double = 0
    var skyDehaze: Double = 0
    // 主体区
    var subjectExposure: Double = 0
    var subjectShadows: Double = 0
    var subjectContrast: Double = 0
    var subjectClarity: Double = 0
    // 人像肤色区
    var faceExposure: Double = 0
    var faceShadows: Double = 0
    var faceHighlights: Double = 0
    var faceSaturation: Double = 0

    static func decode12(_ values: [Float]) -> AestheticLocalScalars {
        guard values.count >= NeuralAestheticEngine.localScalarsDim else { return AestheticLocalScalars() }
        func val(_ idx: Int) -> Double {
            let d = Double(values[idx])
            return d.isFinite ? d : 0
        }
        func clamp(_ x: Double, _ r: ClosedRange<Double>) -> Double {
            min(max(x, r.lowerBound), r.upperBound)
        }
        return AestheticLocalScalars(
            skyExposure: clamp(val(0), -0.45...0.25),
            skyHighlights: clamp(val(1), -35...15),
            skySaturation: clamp(val(2), -15...25),
            skyDehaze: clamp(val(3), 0...25),
            subjectExposure: clamp(val(4), -0.30...0.40),
            subjectShadows: clamp(val(5), -15...35),
            subjectContrast: clamp(val(6), -15...25),
            subjectClarity: clamp(val(7), -10...20),
            faceExposure: clamp(val(8), -0.25...0.35),
            faceShadows: clamp(val(9), -10...25),
            faceHighlights: clamp(val(10), -25...10),
            faceSaturation: clamp(val(11), -15...10)
        )
    }

    var isNeutral: Bool {
        let skyActive = abs(skyExposure) >= 0.04 || abs(skyHighlights) >= 2.5
            || abs(skySaturation) >= 2.5 || abs(skyDehaze) >= 2.5
        let subjectActive = abs(subjectExposure) >= 0.04 || abs(subjectShadows) >= 2.5
            || abs(subjectContrast) >= 2.5 || abs(subjectClarity) >= 2.5
        let faceActive = abs(faceExposure) >= 0.04 || abs(faceShadows) >= 2.5
            || abs(faceHighlights) >= 2.5 || abs(faceSaturation) >= 2.5
        return !(skyActive || subjectActive || faceActive)
    }

    func buildMasks() -> [Mask] {
        var result: [Mask] = []

        if abs(skyExposure) >= 0.04 || abs(skyHighlights) >= 2.5
            || abs(skySaturation) >= 2.5 || abs(skyDehaze) >= 2.5 {
            var m = Mask()
            m.id = NeuralAestheticEngine.aiSkyMaskID
            m.kind = .sky
            m.name = NeuralAestheticEngine.aiSkyMaskName
            m.adjust.exposure = skyExposure
            m.adjust.highlights = skyHighlights
            m.adjust.saturation = skySaturation
            m.adjust.dehaze = skyDehaze
            result.append(m)
        }

        if abs(subjectExposure) >= 0.04 || abs(subjectShadows) >= 2.5
            || abs(subjectContrast) >= 2.5 || abs(subjectClarity) >= 2.5 {
            var m = Mask()
            m.id = NeuralAestheticEngine.aiSubjectMaskID
            m.kind = .subject
            m.name = NeuralAestheticEngine.aiSubjectMaskName
            m.adjust.exposure = subjectExposure
            m.adjust.shadows = subjectShadows
            m.adjust.contrast = subjectContrast
            m.adjust.clarity = subjectClarity
            result.append(m)
        }

        if abs(faceExposure) >= 0.04 || abs(faceShadows) >= 2.5
            || abs(faceHighlights) >= 2.5 || abs(faceSaturation) >= 2.5 {
            var m = Mask()
            m.id = NeuralAestheticEngine.aiFaceMaskID
            m.kind = .faceSkin
            m.name = NeuralAestheticEngine.aiFaceMaskName
            m.adjust.exposure = faceExposure
            m.adjust.shadows = faceShadows
            m.adjust.highlights = faceHighlights
            m.adjust.saturation = faceSaturation
            result.append(m)
        }

        return result
    }
}

/// Core ML `AestheticBase` 单次前向推理输出。
struct NeuralAestheticPrediction: Sendable {
    var params: EditParams
    var params52: [Float]
    var embedding256: [Float]
    var styleUsed: AestheticBaseStyle
    var elapsedMs: Double
    var localScalars: AestheticLocalScalars = AestheticLocalScalars()
    var localMasks: [Mask] = []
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
    static let localScalarsDim = 12

    /// 确定性 AI 局部蒙版 ID（B000 段，避免与 AutoTone A000 段及用户随机 UUID 冲突）。
    static let aiSkyMaskID     = UUID(uuidString: "A0700A07-0000-4000-B000-000000000001")!
    static let aiSkyMaskName   = "AI 局部 · 天空"
    static let aiSubjectMaskID = UUID(uuidString: "A0700A07-0000-4000-B000-000000000002")!
    static let aiSubjectMaskName = "AI 局部 · 主体"
    static let aiFaceMaskID    = UUID(uuidString: "A0700A07-0000-4000-B000-000000000003")!
    static let aiFaceMaskName  = "AI 局部 · 人像"
    static let aiLocalMaskIDs: Set<UUID> = [aiSkyMaskID, aiSubjectMaskID, aiFaceMaskID]

    private let lock = NSLock()
    private let loadingLock = NSLock()
    private let predictionLock = NSLock()
    private var rejectedUserModel = false

    var usingBundledFallback: Bool {
        lock.lock()
        defer { lock.unlock() }
        return rejectedUserModel && cachedModel != nil
    }
    private var cachedModel: MLModel?
    private var cachedInputSide: Int = NeuralAestheticEngine.inputSide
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

    private static func resolveInputSide(of model: MLModel) -> Int? {
        guard let imgC = model.modelDescription.inputDescriptionsByName["image"]?.multiArrayConstraint,
              imgC.dataType == .float32 else { return nil }
        let s = imgC.shape.map(\.intValue)
        guard s.count == 4, s[0] == 1, s[1] == 3, s[2] == s[3], (224...512).contains(s[2]) else { return nil }
        return s[2]
    }

    private static func openCompatibleModel(at url: URL) -> MLModel? {
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .cpuAndGPU
        guard let model = try? MLModel(contentsOf: url, configuration: cfg) else { return nil }
        guard let side = resolveInputSide(of: model) else { return nil }
        let description = model.modelDescription
        let inputs = description.inputDescriptionsByName
        let expected = ["image": [1, 3, side, side], "aux_features": [1, auxDim], "style_weights": [1, 3]]
        for (name, shape) in expected {
            guard let constraint = inputs[name]?.multiArrayConstraint, constraint.dataType == .float32,
                  constraint.shape.map(\.intValue) == shape else { return nil }
        }
        guard inputs.allSatisfy({ expected[$0.key] != nil || $0.value.isOptional }),
              let output = description.outputDescriptionsByName["params_52"]?.multiArrayConstraint,
              output.shape.map(\.intValue) == [1, paramsDim] else { return nil }
        if let localOut = description.outputDescriptionsByName["local_scalars"]?.multiArrayConstraint,
           localOut.shape.map(\.intValue) != [1, localScalarsDim] {
            return nil
        }
        return model
    }

    private func loadModelWithSide() -> (model: MLModel, inputSide: Int)? {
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
            let side = cachedInputSide
            lock.unlock()
            return cached.map { ($0, side) }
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
        let resolvedSide = model.flatMap(Self.resolveInputSide(of:)) ?? Self.inputSide
        lock.lock()
        defer { lock.unlock() }
        guard resetEpoch == epoch else { return nil }
        if failedUserImport { rejectedUserModel = true }
        loadedFromURL = selected
        cachedModel = model
        cachedInputSide = resolvedSide
        loadAttempted = true
        return model.map { ($0, resolvedSide) }
    }

    private func loadModel() -> MLModel? {
        loadModelWithSide()?.model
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
        var topSkyLikeL: Double = 0
        var topSkyLikeShare: Double = 0
        var lowerFrameL: Double = 0.5
        var centerShadowShare: Double = 0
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

    /// 重置 AI 底座托管的 52 维影调/白平衡/曲线/三轮调色/HSL 与自动蒙版回默认值，完整保留裁剪、几何、消除、锐化、镜头、颗粒与手动蒙版。
    static func resetNeuralManagedFields(in base: EditParams) -> EditParams {
        var clean = AutoTone.resetAutoManagedFields(in: base)
        clean.masks.removeAll { aiLocalMaskIDs.contains($0.id) }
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
        // 保留用户所有非 AI 手动蒙版，仅将 AI 局部蒙版纳入 baseline/target/applied 托管。
        let manualMasks = current.masks.filter { !aiLocalMaskIDs.contains($0.id) }
        let priorAIMasks = before.masks.filter { aiLocalMaskIDs.contains($0.id) }
        let nextAIMasks = predicted.masks.filter { aiLocalMaskIDs.contains($0.id) }
        let currentHasStaleAIMasks = current.masks.contains { aiLocalMaskIDs.contains($0.id) }
        if !priorAIMasks.isEmpty || !nextAIMasks.isEmpty || currentHasStaleAIMasks {
            baseline.masks = manualMasks + priorAIMasks
            target.masks = manualMasks + nextAIMasks
            var applied = target
            applied.masks = manualMasks + nextAIMasks
            return (baseline, target, applied)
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

        // 仅在 AI 局部蒙版（aiLocalMaskIDs）上做强度插值，绝不动任何用户手动蒙版。
        let managedMaskIDs = aiLocalMaskIDs.filter { id in
            baseline.masks.contains(where: { $0.id == id }) || target.masks.contains(where: { $0.id == id })
        }
        if !managedMaskIDs.isEmpty {
            let orderedIDs = [aiSkyMaskID, aiSubjectMaskID, aiFaceMaskID].filter { managedMaskIDs.contains($0) }
            for id in orderedIDs {
                let bMask = baseline.masks.first(where: { $0.id == id })
                let tMask = target.masks.first(where: { $0.id == id })
                guard let template = tMask ?? bMask else { continue }
                let bAdj = bMask?.adjust ?? LocalAdjust()
                let tAdj = tMask?.adjust ?? LocalAdjust()
                let lAdj = lastApplied?.masks.first(where: { $0.id == id })?.adjust

                func interpLocal(_ kp: WritableKeyPath<LocalAdjust, Double>, _ range: ClosedRange<Double>,
                                 into adj: inout LocalAdjust, currentAdj: LocalAdjust?) {
                    let b = bAdj[keyPath: kp], t = tAdj[keyPath: kp]
                    guard abs(t - b) > 1e-6 else { return }
                    let prevV = interp(b, t, k: prevK, range)
                    let nextV = interp(b, t, k: nextK, range)
                    if let currentAdj, let lAdj, abs(currentAdj[keyPath: kp] - lAdj[keyPath: kp]) >= 1e-4 {
                        adj[keyPath: kp] = min(max(currentAdj[keyPath: kp] + (nextV - prevV), range.lowerBound), range.upperBound)
                    } else {
                        adj[keyPath: kp] = nextV
                    }
                }

                let existingIdx = out.masks.firstIndex(where: { $0.id == id })
                let curAdj = existingIdx.map { out.masks[$0].adjust }
                var nextAdj = curAdj ?? LocalAdjust()
                interpLocal(\.exposure, -4...4, into: &nextAdj, currentAdj: curAdj)
                interpLocal(\.contrast, -100...100, into: &nextAdj, currentAdj: curAdj)
                interpLocal(\.saturation, -100...100, into: &nextAdj, currentAdj: curAdj)
                interpLocal(\.clarity, -100...100, into: &nextAdj, currentAdj: curAdj)
                interpLocal(\.highlights, -100...100, into: &nextAdj, currentAdj: curAdj)
                interpLocal(\.shadows, -100...100, into: &nextAdj, currentAdj: curAdj)
                interpLocal(\.dehaze, -100...100, into: &nextAdj, currentAdj: curAdj)

                if bMask == nil && (nextK <= 1e-6 || nextAdj.isNeutral) {
                    if let existingIdx, out.masks[existingIdx].components.isEmpty {
                        out.masks.remove(at: existingIdx)
                    } else if let existingIdx {
                        out.masks[existingIdx].adjust = nextAdj
                    }
                } else if let existingIdx {
                    out.masks[existingIdx].adjust = nextAdj
                } else if lAdj == nil && !nextAdj.isNeutral {
                    // 若该 AI 蒙版曾被应用（lAdj != nil）但用户已手动删除，则不再重新插回
                    var inserted = template
                    inserted.adjust = nextAdj
                    out.masks.append(inserted)
                }
            }
        }
        return out
    }

    /// 提取与 PyTorch `compute_aux_features_torch` 完全对齐的输入张量与 48 维辅助特征。
    static func extractInputs(from source: CIImage, exif: PhotoEXIFHints? = nil, inputSide sideOverride: Int = inputSide) -> ExtractedInputs {
        let side = max(64, sideOverride)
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
        var topSkyL = 0.0, topSkyN = 0.0, topTotalN = 0.0
        var lowerL = 0.0, lowerN = 0.0
        var centerShadowN = 0.0
        let skyCutoffRow = (side * 38) / 100

        for row in 0..<side {
            let gy = min(2, (row * 3) / side)
            let inCenterY = row >= side / 4 && row < (side * 3) / 4
            let inTopZone = row < skyCutoffRow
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
                    if lab.L < 0.24 { centerShadowN += 1.0 }
                } else {
                    borderL += lab.L; borderN += 1.0
                }

                if lab.L < 0.38 {
                    shL += lab.L; shA += lab.a; shB += lab.b; shN += 1.0
                } else if lab.L > 0.72 {
                    hiL += lab.L; hiA += lab.a; hiB += lab.b; hiN += 1.0
                }

                let hueDeg = wrappedDegrees(atan2(lab.b, lab.a) * 180.0 / .pi)
                if inTopZone {
                    topTotalN += 1.0
                    if lab.L > 0.62 && ((hueDeg >= 190 && hueDeg <= 265) || chroma < 0.08) {
                        topSkyL += lab.L; topSkyN += 1.0
                    }
                } else {
                    lowerL += lab.L; lowerN += 1.0
                }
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
        let topSkyLikeL = topSkyN > 0 ? (topSkyL / topSkyN) : 0
        let topSkyLikeShare = topTotalN > 0 ? (topSkyN / topTotalN) : 0
        let lowerFrameL = lowerN > 0 ? (lowerL / lowerN) : meanLab[0]
        let centerShadowShare = centerN > 0 ? (centerShadowN / centerN) : 0

        return ExtractedInputs(
            rgbPlanar256: planar,
            aux48: aux,
            hasFace: hasFace,
            faceAreaRatio: faceAreaRatio,
            skinShare: skinShare,
            medianLuma: medianLuma,
            darkPixelShare: darkPixelShare,
            topSkyLikeL: topSkyLikeL,
            topSkyLikeShare: topSkyLikeShare,
            lowerFrameL: lowerFrameL,
            centerShadowShare: centerShadowShare
        )
    }

    // MARK: - AestheticBase v2：语义区局部标量与 Vision 规则构图

    /// 当加载的 Core ML 模型未携带 `local_scalars` 输出时，基于 OKLab 语义分区测光生成克制的局部标量。
    static func computeSemanticLocalScalars(extracted: ExtractedInputs) -> AestheticLocalScalars {
        var s = AestheticLocalScalars()
        guard extracted.aux48.count >= auxDim else { return s }

        func clamp(_ x: Double, _ r: ClosedRange<Double>) -> Double {
            min(max(x, r.lowerBound), r.upperBound)
        }
        let p95 = Double(extracted.aux48[16])
        let meanL = Double(extracted.aux48[17])
        let centerL = Double(extracted.aux48[35])
        let centerBorderDiff = Double(extracted.aux48[40])
        let hasFace = extracted.aux48[41] > 0.5 || extracted.hasFace
        let faceArea = max(Double(extracted.aux48[42]), extracted.faceAreaRatio)
        let faceL = Double(extracted.aux48[43])

        // 1) 天空压高光与通透：顶部明亮蓝/中性高光区显著亮于下部画面
        if extracted.topSkyLikeShare >= 0.14
            && extracted.topSkyLikeL >= 0.72
            && (extracted.topSkyLikeL - extracted.lowerFrameL) >= 0.14 {
            let overbright = clamp((extracted.topSkyLikeL - 0.70) / 0.25, 0.0...1.0)
            s.skyExposure = -(0.10 + 0.22 * overbright)
            s.skyHighlights = -(6.0 + 16.0 * overbright)
            s.skyDehaze = 4.0 + 10.0 * overbright
            s.skySaturation = 3.0 + 6.0 * overbright
        }

        // 2) 人像肤色局部补光 / 防过曝
        if hasFace && faceArea >= 0.008 {
            if (faceL < 0.54 && (meanL - faceL > 0.06 || p95 - faceL > 0.22)) || faceL < 0.44 {
                let deficit = clamp((0.56 - faceL) / 0.28, 0.0...1.0)
                s.faceExposure = 0.08 + 0.20 * deficit
                s.faceShadows = 6.0 + 16.0 * deficit
            } else if faceL > 0.80 {
                let excess = clamp((faceL - 0.78) / 0.18, 0.0...1.0)
                s.faceExposure = -(0.06 + 0.14 * excess)
                s.faceHighlights = -(6.0 + 14.0 * excess)
            }
        }

        // 3) 主体暗部提亮（逆光剪影或中心偏暗且非大特写人脸主导）
        if ((extracted.centerShadowShare >= 0.22 && centerBorderDiff <= -0.07)
            || (centerL < 0.40 && meanL - centerL >= 0.08))
            && faceArea < 0.15 {
            let crush = max(
                clamp((extracted.centerShadowShare - 0.15) / 0.45, 0.0...1.0),
                clamp((0.46 - centerL) / 0.28, 0.0...1.0)
            )
            s.subjectExposure = 0.08 + 0.22 * crush
            s.subjectShadows = 8.0 + 18.0 * crush
            s.subjectClarity = 4.0 + 8.0 * crush
        }

        return s
    }

    /// 纯 Vision 规则构图建议：在 ≤512px 代理图上一次批量运行人脸、人形、显著性与地平线检测，
    /// 生成 7–9 个规则候选并评分去重后返回 Top `maxCount`（默认 3）。
    static func suggestCrops(for source: CIImage, maxCount: Int = 3) -> [AestheticCrop] {
        let extent = source.extent
        guard extent.width >= 16, extent.height >= 16, maxCount > 0 else { return [] }
        let maxSide: CGFloat = 512.0
        let scale = min(1.0, maxSide / max(extent.width, extent.height))
        let normalized = source.cropped(to: extent)
            .transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let bounds = normalized.extent.integral
        guard bounds.width >= 16, bounds.height >= 16,
              let cg = Engine.ctx.createCGImage(normalized, from: bounds, format: .RGBA8, colorSpace: Engine.srgb) else {
            return []
        }

        let faceReq = VNDetectFaceRectanglesRequest()
        let humanReq = VNDetectHumanRectanglesRequest()
        humanReq.upperBodyOnly = false
        let saliencyReq = VNGenerateAttentionBasedSaliencyImageRequest()
        let horizonReq = VNDetectHorizonRequest()

        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        try? handler.perform([faceReq, humanReq, saliencyReq, horizonReq])

        func toTopLeft(_ bb: CGRect) -> CGRect {
            CGRect(x: bb.minX, y: 1.0 - bb.maxY, width: bb.width, height: bb.height)
                .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        }

        let faces = (faceReq.results ?? [])
            .filter { $0.confidence >= 0.55 && $0.boundingBox.width >= 0.03 && $0.boundingBox.height >= 0.03 }
            .map { toTopLeft($0.boundingBox) }
            .filter { !$0.isNull && !$0.isEmpty }
            .sorted { ($0.width * $0.height) > ($1.width * $1.height) }
            .prefix(5)
            .map { $0 }

        let humans = (humanReq.results ?? [])
            .filter { $0.confidence >= 0.55 }
            .map { toTopLeft($0.boundingBox) }
            .filter { !$0.isNull && !$0.isEmpty }

        let salientObs = saliencyReq.results?.first
        let salientRects = (salientObs?.salientObjects ?? [])
            .filter { $0.confidence >= 0.45 }
            .map { toTopLeft($0.boundingBox) }
            .filter { !$0.isNull && !$0.isEmpty }

        // 读取 16×16 注意力能量网格（视觉左上角行优先）用于能量保留打分与质心兜底。
        let gridSize = 16
        var attentionGrid = [Double](repeating: 0, count: gridSize * gridSize)
        var totalAttention = 0.0
        var attnCx = 0.0, attnCy = 0.0
        if let pb = salientObs?.pixelBuffer {
            let pw = CVPixelBufferGetWidth(pb)
            let ph = CVPixelBufferGetHeight(pb)
            let bpr = CVPixelBufferGetBytesPerRow(pb)
            let fmt = CVPixelBufferGetPixelFormatType(pb)
            if pw > 0, ph > 0, CVPixelBufferLockBaseAddress(pb, .readOnly) == kCVReturnSuccess {
                defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
                if let base = CVPixelBufferGetBaseAddress(pb) {
                    var counts = [Double](repeating: 0, count: gridSize * gridSize)
                    let isFloat32 = fmt == kCVPixelFormatType_OneComponent32Float
                    for py in 0..<ph {
                        let gy = min(gridSize - 1, (py * gridSize) / ph)
                        let rowPtr = base.advanced(by: py * bpr)
                        for px in 0..<pw {
                            let gx = min(gridSize - 1, (px * gridSize) / pw)
                            let v: Double
                            if isFloat32 {
                                let raw = Double(rowPtr.assumingMemoryBound(to: Float.self)[px])
                                v = raw.isFinite ? max(0.0, raw) : 0.0
                            } else {
                                v = Double(rowPtr.assumingMemoryBound(to: UInt8.self)[px]) / 255.0
                            }
                            let idx = gy * gridSize + gx
                            attentionGrid[idx] += v
                            counts[idx] += 1.0
                        }
                    }
                    for gy in 0..<gridSize {
                        for gx in 0..<gridSize {
                            let idx = gy * gridSize + gx
                            if counts[idx] > 0 { attentionGrid[idx] /= counts[idx] }
                            let w = attentionGrid[idx]
                            totalAttention += w
                            attnCx += w * (Double(gx) + 0.5) / Double(gridSize)
                            attnCy += w * (Double(gy) + 0.5) / Double(gridSize)
                        }
                    }
                }
            }
        }

        // 地平线倾斜角（沿用 Engine.swift:1802 的符号约定）
        var horizonDeg: Double? = nil
        if let obs = horizonReq.results?.first, obs.confidence >= 0.48 {
            let deg = Double(obs.angle) * 180.0 / .pi
            if deg.isFinite, abs(deg) >= 0.6, abs(deg) <= 8.0 {
                horizonDeg = deg
            }
        }

        let unitRect = CGRect(x: 0, y: 0, width: 1, height: 1)
        let primaryFocus: CGPoint
        if let mainFace = faces.first {
            primaryFocus = CGPoint(x: mainFace.midX, y: mainFace.minY + mainFace.height * 0.35)
        } else if let sFirst = salientRects.first {
            primaryFocus = CGPoint(x: sFirst.midX, y: sFirst.midY)
        } else if totalAttention > 1e-4 {
            primaryFocus = CGPoint(x: attnCx / totalAttention, y: attnCy / totalAttention)
        } else {
            primaryFocus = CGPoint(x: 0.5, y: 0.5)
        }

        let protectedRect: CGRect?
        if let firstFace = faces.first {
            let union = faces.dropFirst().reduce(firstFace) { $0.union($1) }
            let padded = union.insetBy(dx: -0.04, dy: -0.05).intersection(unitRect)
            protectedRect = padded.isNull || padded.isEmpty ? nil : padded
        } else if let firstHuman = humans.first {
            let union = humans.dropFirst().reduce(firstHuman) { $0.union($1) }
            let padded = union.insetBy(dx: -0.03, dy: -0.03).intersection(unitRect)
            protectedRect = padded.isNull || padded.isEmpty ? nil : padded
        } else if let firstSalient = salientRects.first {
            let union = salientRects.dropFirst().reduce(firstSalient) { $0.union($1) }
            protectedRect = union.isNull || union.isEmpty ? nil : union
        } else {
            protectedRect = nil
        }

        let imageAspect = Double(cg.width) / Double(max(1, cg.height))

        func clampOrigin(for size: CGSize, desiredX: Double, desiredY: Double) -> CGPoint {
            let cw = Double(size.width), ch = Double(size.height)
            var minX = 0.0, maxX = max(0.0, 1.0 - cw)
            var minY = 0.0, maxY = max(0.0, 1.0 - ch)
            if let prot = protectedRect {
                let pMinX = Double(prot.maxX) - cw
                let pMaxX = Double(prot.minX)
                if pMinX <= pMaxX {
                    minX = max(minX, pMinX)
                    maxX = min(maxX, pMaxX)
                }
                let pMinY = Double(prot.maxY) - ch
                let pMaxY = Double(prot.minY)
                if pMinY <= pMaxY {
                    minY = max(minY, pMinY)
                    maxY = min(maxY, pMaxY)
                }
            }
            if minX > maxX { minX = 0; maxX = max(0, 1 - cw) }
            if minY > maxY { minY = 0; maxY = max(0, 1 - ch) }
            return CGPoint(
                x: min(max(desiredX, minX), maxX),
                y: min(max(desiredY, minY), maxY)
            )
        }

        func makeCandidate(
            targetAspect: Double,
            scale: Double,
            targetAnchor: CGPoint,
            aspectLabel: String,
            reason: String
        ) -> AestheticCrop? {
            guard targetAspect > 0.2, targetAspect < 5.0 else { return nil }
            let ratioNorm = targetAspect / imageAspect
            var cw: Double, ch: Double
            if ratioNorm >= 1.0 {
                cw = 1.0 * scale
                ch = cw / ratioNorm
                if ch > 1.0 {
                    ch = 1.0 * scale
                    cw = ch * ratioNorm
                }
            } else {
                ch = 1.0 * scale
                cw = ch * ratioNorm
                if cw > 1.0 {
                    cw = 1.0 * scale
                    ch = cw / ratioNorm
                }
            }
            guard cw >= 0.30, ch >= 0.30, cw <= 1.0, ch <= 1.0, cw * ch >= 0.25 else { return nil }
            let desiredX = Double(primaryFocus.x) - cw * Double(targetAnchor.x)
            let desiredY = Double(primaryFocus.y) - ch * Double(targetAnchor.y)
            let origin = clampOrigin(for: CGSize(width: cw, height: ch), desiredX: desiredX, desiredY: desiredY)
            return AestheticCrop(
                x: Double(origin.x),
                y: Double(origin.y),
                width: cw,
                height: ch,
                straightenDeg: 0,
                aspectLabel: aspectLabel,
                reason: reason,
                score: 0
            )
        }

        var rawCandidates: [AestheticCrop] = []
        let hasFace = !faces.isEmpty

        if let c = makeCandidate(targetAspect: imageAspect, scale: 0.84, targetAnchor: CGPoint(x: 1.0 / 3.0, y: 1.0 / 3.0),
                                 aspectLabel: "原比例", reason: "三分线左侧平衡") {
            rawCandidates.append(c)
        }
        if let c = makeCandidate(targetAspect: imageAspect, scale: 0.84, targetAnchor: CGPoint(x: 2.0 / 3.0, y: 1.0 / 3.0),
                                 aspectLabel: "原比例", reason: "三分线右侧平衡") {
            rawCandidates.append(c)
        }
        if let c = makeCandidate(targetAspect: imageAspect, scale: 0.74,
                                 targetAnchor: CGPoint(x: 0.5, y: hasFace ? 0.34 : 0.42),
                                 aspectLabel: "原比例", reason: hasFace ? "人像近景留白" : "收紧聚焦主体") {
            rawCandidates.append(c)
        }
        if let c = makeCandidate(targetAspect: 0.8, scale: 0.96, targetAnchor: CGPoint(x: 0.5, y: 0.40),
                                 aspectLabel: "4:5", reason: "经典 4:5 构图") {
            rawCandidates.append(c)
        }
        let classicAspect = imageAspect >= 1.0 ? 1.5 : (2.0 / 3.0)
        let classicDiff = abs(imageAspect - classicAspect) / max(classicAspect, 0.1)
        let classicScale = classicDiff >= 0.05 ? 0.96 : 0.88
        if let c = makeCandidate(targetAspect: classicAspect, scale: classicScale, targetAnchor: CGPoint(x: 0.5, y: 0.42),
                                 aspectLabel: imageAspect >= 1.0 ? "3:2" : "2:3",
                                 reason: imageAspect >= 1.0 ? "经典 3:2 构图" : "经典 2:3 构图") {
            rawCandidates.append(c)
        }
        if let c = makeCandidate(targetAspect: 1.0, scale: 0.96, targetAnchor: CGPoint(x: 0.5, y: 0.44),
                                 aspectLabel: "1:1", reason: "方画幅聚焦主体") {
            rawCandidates.append(c)
        }
        if imageAspect >= 1.15,
           let c = makeCandidate(targetAspect: 16.0 / 9.0, scale: 0.98, targetAnchor: CGPoint(x: 0.5, y: 0.42),
                                 aspectLabel: "16:9", reason: "电影感宽幅裁切") {
            rawCandidates.append(c)
        }
        if let hDeg = horizonDeg {
            let ins = Engine.inscribedCrop(imageSize: CGSize(width: cg.width, height: cg.height), angleDeg: hDeg)
            let topY = min(max(1.0 - ins.y - ins.h, 0), 1)
            rawCandidates.append(AestheticCrop(
                x: min(max(ins.x, 0), 1),
                y: topY,
                width: min(max(ins.w, 0.30), 1.0),
                height: min(max(ins.h, 0.30), 1.0),
                straightenDeg: hDeg,
                aspectLabel: "水平校正",
                reason: "水平校正防黑角",
                score: 0
            ))
        }

        func iou(_ a: AestheticCrop, _ b: AestheticCrop) -> Double {
            let ra = CGRect(x: a.x, y: a.y, width: a.width, height: a.height)
            let rb = CGRect(x: b.x, y: b.y, width: b.width, height: b.height)
            let inter = ra.intersection(rb)
            guard !inter.isNull, !inter.isEmpty else { return 0 }
            let ia = Double(inter.width * inter.height)
            let ua = Double(ra.width * ra.height + rb.width * rb.height) - ia
            return ua > 1e-6 ? ia / ua : 0
        }

        let powerPoints = [
            CGPoint(x: 1.0 / 3.0, y: 1.0 / 3.0),
            CGPoint(x: 2.0 / 3.0, y: 1.0 / 3.0),
            CGPoint(x: 1.0 / 3.0, y: 2.0 / 3.0),
            CGPoint(x: 2.0 / 3.0, y: 2.0 / 3.0),
        ]

        func scoreCandidate(_ c: AestheticCrop) -> Double? {
            guard c.width >= 0.30, c.height >= 0.30, c.width * c.height >= 0.25 else { return nil }
            let rect = CGRect(x: c.x, y: c.y, width: c.width, height: c.height)

            // 1) 人脸完整性（主脸覆盖 < 85% 直接过滤）
            var faceScore = 0.0
            if let mainFace = faces.first {
                let mainInter = rect.intersection(mainFace)
                let mainArea = max(1e-6, Double(mainFace.width * mainFace.height))
                let mainCov = mainInter.isNull ? 0.0 : Double(mainInter.width * mainInter.height) / mainArea
                guard mainCov >= 0.85 else { return nil }
                var allGood = true
                var covPenalty = 0.0
                for f in faces {
                    let inter = rect.intersection(f)
                    let fa = max(1e-6, Double(f.width * f.height))
                    let cov = inter.isNull ? 0.0 : Double(inter.width * inter.height) / fa
                    if cov < 0.96 {
                        allGood = false
                        covPenalty += (1.0 - cov) * 0.45
                    }
                }
                faceScore -= covPenalty
                // 人像头顶留白奖励
                let headroom = Double(mainFace.minY - rect.minY) / max(0.1, c.height)
                if headroom >= 0.07 && headroom <= 0.24 {
                    faceScore += 0.15
                } else if headroom >= 0.03 && headroom <= 0.32 {
                    faceScore += 0.07
                } else if headroom < 0.02 {
                    faceScore -= 0.10
                }
                if allGood { faceScore += 0.05 }
            }

            // 2) 三分线力量点距离分（0–0.32）
            let relX = (Double(primaryFocus.x) - c.x) / max(0.05, c.width)
            let relY = (Double(primaryFocus.y) - c.y) / max(0.05, c.height)
            let minDist = powerPoints.map { hypot(relX - Double($0.x), relY - Double($0.y)) }.min() ?? 0.5
            let thirdsScore = 0.32 * max(0.0, 1.0 - minDist / 0.45)

            // 3) 留白与面积收紧分（0–0.24）
            let area = c.width * c.height
            var framingScore = 0.0
            if area >= 0.48 && area <= 0.92 {
                framingScore += 0.20
            } else if area > 0.92 && area <= 0.975 {
                framingScore += 0.10
            } else if area > 0.975 && abs(c.straightenDeg) < 0.05 {
                framingScore -= 0.05
            } else {
                framingScore += 0.08
            }
            if let prot = protectedRect {
                let leftM = Double(prot.minX - rect.minX)
                let rightM = Double(rect.maxX - prot.maxX)
                let topM = Double(prot.minY - rect.minY)
                let botM = Double(rect.maxY - prot.maxY)
                if leftM >= 0.01 && rightM >= 0.01 && topM >= 0.01 && botM >= 0.01 {
                    framingScore += 0.04
                }
            }

            // 4) 注意力热图能量保留分（0–0.14）
            var attnScore = 0.08
            if totalAttention > 1e-4 {
                var kept = 0.0
                for gy in 0..<gridSize {
                    let cy = (Double(gy) + 0.5) / Double(gridSize)
                    guard cy >= c.y && cy <= c.y + c.height else { continue }
                    for gx in 0..<gridSize {
                        let cx = (Double(gx) + 0.5) / Double(gridSize)
                        guard cx >= c.x && cx <= c.x + c.width else { continue }
                        kept += attentionGrid[gy * gridSize + gx]
                    }
                }
                attnScore = 0.14 * min(1.0, kept / totalAttention)
            }

            // 5) 水平校正奖励
            let horizonScore = abs(c.straightenDeg) >= 0.6 ? 0.20 : 0.0

            return max(0.0, thirdsScore + framingScore + faceScore + attnScore + horizonScore)
        }

        var scored: [AestheticCrop] = []
        for var cand in rawCandidates {
            if let sc = scoreCandidate(cand) {
                cand.score = sc
                scored.append(cand)
            }
        }
        scored.sort { $0.score > $1.score }

        var chosen: [AestheticCrop] = []
        for cand in scored {
            let duplicate = chosen.contains { prev in
                abs(prev.straightenDeg - cand.straightenDeg) < 0.3 && iou(prev, cand) > 0.85
            }
            if !duplicate {
                chosen.append(cand)
                if chosen.count >= maxCount { break }
            }
        }

        // 兜底补齐：确保纯色或极端构图下仍返回 maxCount 张不重叠的干净构图建议
        if chosen.count < maxCount {
            let fallbacks: [(Double, Double, String, String)] = [
                (imageAspect, 0.86, "原比例", "收紧聚焦主体"),
                (0.8, 0.94, "4:5", "经典 4:5 构图"),
                (1.0, 0.94, "1:1", "方画幅聚焦主体"),
            ]
            for (asp, sc, label, rsn) in fallbacks where chosen.count < maxCount {
                guard let fb = makeCandidate(targetAspect: asp, scale: sc, targetAnchor: CGPoint(x: 0.5, y: 0.5),
                                             aspectLabel: label, reason: rsn) else { continue }
                let dup = chosen.contains { abs($0.straightenDeg - fb.straightenDeg) < 0.3 && iou($0, fb) > 0.85 }
                if !dup {
                    var item = fb
                    item.score = 0.1
                    chosen.append(item)
                }
            }
        }

        return Array(chosen.prefix(maxCount))
    }

    /// 渲染单个构图候选的轻量缩略图（纯 Core Image，零 AppKit 依赖）。
    static func renderCropThumbnail(source: CIImage, crop: AestheticCrop, maxEdge: CGFloat = 200) -> CGImage? {
        let ext = source.extent
        guard ext.width >= 4, ext.height >= 4 else { return nil }
        let targetMax = max(64.0, maxEdge * 2.0)
        let scale = min(1.0, targetMax / max(ext.width, ext.height))
        let scaled = source.cropped(to: ext)
            .transformed(by: CGAffineTransform(translationX: -ext.minX, y: -ext.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let cropParams = crop.applying(to: EditParams(), imageSize: scaled.extent.size)
        let cropped = Engine.applyStraightenAndCrop(scaled, cropParams)
        let cExt = cropped.extent
        guard cExt.width >= 4, cExt.height >= 4 else { return nil }
        let finalScale = min(1.0, maxEdge / max(cExt.width, cExt.height))
        let outImg = cropped
            .transformed(by: CGAffineTransform(translationX: -cExt.minX, y: -cExt.minY))
            .transformed(by: CGAffineTransform(scaleX: finalScale, y: finalScale))
        return Engine.ctx.createCGImage(outImg, from: outImg.extent.integral, format: .RGBA8, colorSpace: Engine.srgb)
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
        strength: Double = 1.0,
        includeLocalMasks: Bool = true
    ) -> NeuralAestheticPrediction? {
        guard let (model, side) = loadModelWithSide() else { return nil }
        let t0 = CFAbsoluteTimeGetCurrent()
        let aligned = Engine.geometry(source, base)
        let extracted = Self.extractInputs(from: aligned, exif: exif, inputSide: side)

        let routing = Self.resolveStyleRouting(for: extracted, requested: style)
        let styleWeights = routing.styleWeights
        let resolvedStyle = routing.resolvedStyle

        guard let imgArr = try? MLMultiArray(shape: [1, 3, NSNumber(value: side), NSNumber(value: side)], dataType: .float32),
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
        ]) else {
            return nil
        }
        predictionLock.lock()
        let output = try? model.prediction(from: provider)
        predictionLock.unlock()
        guard let output,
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

        // AestheticBase v2/v3：优先读取可选 `local_scalars` 输出 [1, 12] 并施加语义存在门控，否则使用端侧 OKLab 语义区测光。
        var localScalars: AestheticLocalScalars
        if let lArr = output.featureValue(for: "local_scalars")?.multiArrayValue, lArr.count == Self.localScalarsDim {
            let l12 = Self.readFloats(from: lArr, count: Self.localScalarsDim)
            localScalars = AestheticLocalScalars.decode12(l12)
            // 语义存在门控：避免无脸/无天空室内图误建局部蒙版
            if !extracted.hasFace || extracted.faceAreaRatio < 0.005 {
                localScalars.faceExposure = 0
                localScalars.faceShadows = 0
                localScalars.faceHighlights = 0
                localScalars.faceSaturation = 0
            }
            if extracted.topSkyLikeShare < 0.03 && abs(localScalars.skyExposure) < 0.12 {
                localScalars.skyExposure = 0
                localScalars.skyHighlights = 0
                localScalars.skySaturation = 0
                localScalars.skyDehaze = 0
            }
        } else if includeLocalMasks {
            localScalars = Self.computeSemanticLocalScalars(extracted: extracted)
        } else {
            localScalars = AestheticLocalScalars()
        }
        let localMasks = includeLocalMasks ? localScalars.buildMasks() : []
        if includeLocalMasks && !localMasks.isEmpty {
            predicted.masks.removeAll { Self.aiLocalMaskIDs.contains($0.id) }
            predicted.masks.append(contentsOf: localMasks)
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
            elapsedMs: (CFAbsoluteTimeGetCurrent() - t0) * 1000.0,
            localScalars: localScalars,
            localMasks: localMasks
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
