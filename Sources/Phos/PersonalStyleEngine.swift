import Foundation
import CoreImage
import CoreGraphics
import ImageIO
import Vision

/// 单张未修原片的风格特征指纹（v2：新增 3×3 空间网格、人脸 ROI 与 128 维视觉嵌入，零 AppKit 依赖）。
struct PhotoStyleFeature: Codable, Equatable, Sendable {
    var lumaBins: [Double]          // 12 档归一化感知亮度直方图
    var quantiles: [Double]         // [p05, p25, p50, p75, p95]
    var meanLab: [Double]           // [L, a, b] in OKLab
    var shadowLab: [Double]         // 阴影区域 OKLab 均值
    var highLab: [Double]           // 高光区域 OKLab 均值
    var meanChroma: Double
    var skinShare: Double
    var skinLab: [Double]           // 肤色色区 OKLab 均值
    var sceneRaw: String            // PhotoScene.rawValue
    var faceCount: Int
    var logISO: Double              // log2(max(iso, 50) / 100), 未知时为 0
    var visualEmbedding: [Int8]     // 64 维 L2 归一化压缩视觉特征（v1 兼容保留）

    // v2 新增（旧版档案 JSON 缺失时安全回退默认值）
    var spatialGridLab: [Double] = []      // 3×3 网格均值 OKLab（27 维）
    var faceROILab: [Double] = []          // 主人脸中心 ROI OKLab（3 维）
    var faceAreaRatio: Double = 0          // 主人脸占画面面积比例
    var centerBorderLumaDiff: Double = 0   // 中心区域与四周亮度差（识别逆光主体/白墙）
    var isRAW: Bool = true
    var focalLengthLog: Double = 0         // log2(max(fl, 12) / 35)
    var denseEmbedding: [Int8] = []        // 128 维确定性 Rademacher 随机投影（源自 VNFeaturePrint）
    var baseAestheticParams: [Float]? = nil    // Phase 2B 通用底座 52 维预测缓存（存在时启用 CoreML 底座）
    var baseAestheticEmbedding: [Float]? = nil // Phase 2B 通用底座 256 维嵌入

    enum CodingKeys: String, CodingKey {
        case lumaBins, quantiles, meanLab, shadowLab, highLab, meanChroma, skinShare, skinLab
        case sceneRaw, faceCount, logISO, visualEmbedding
        case spatialGridLab, faceROILab, faceAreaRatio, centerBorderLumaDiff
        case isRAW, focalLengthLog, denseEmbedding
        case baseAestheticParams, baseAestheticEmbedding
    }

    init(
        lumaBins: [Double],
        quantiles: [Double],
        meanLab: [Double],
        shadowLab: [Double],
        highLab: [Double],
        meanChroma: Double,
        skinShare: Double,
        skinLab: [Double],
        sceneRaw: String,
        faceCount: Int,
        logISO: Double,
        visualEmbedding: [Int8],
        spatialGridLab: [Double] = [],
        faceROILab: [Double] = [],
        faceAreaRatio: Double = 0,
        centerBorderLumaDiff: Double = 0,
        isRAW: Bool = true,
        focalLengthLog: Double = 0,
        denseEmbedding: [Int8] = [],
        baseAestheticParams: [Float]? = nil,
        baseAestheticEmbedding: [Float]? = nil
    ) {
        self.lumaBins = lumaBins
        self.quantiles = quantiles
        self.meanLab = meanLab
        self.shadowLab = shadowLab
        self.highLab = highLab
        self.meanChroma = meanChroma
        self.skinShare = skinShare
        self.skinLab = skinLab
        self.sceneRaw = sceneRaw
        self.faceCount = faceCount
        self.logISO = logISO
        self.visualEmbedding = visualEmbedding
        self.spatialGridLab = spatialGridLab
        self.faceROILab = faceROILab
        self.faceAreaRatio = faceAreaRatio
        self.centerBorderLumaDiff = centerBorderLumaDiff
        self.isRAW = isRAW
        self.focalLengthLog = focalLengthLog
        self.denseEmbedding = denseEmbedding
        self.baseAestheticParams = baseAestheticParams
        self.baseAestheticEmbedding = baseAestheticEmbedding
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lumaBins = try c.decodeIfPresent([Double].self, forKey: .lumaBins) ?? Array(repeating: 1.0 / 12.0, count: 12)
        quantiles = try c.decodeIfPresent([Double].self, forKey: .quantiles) ?? [0.05, 0.25, 0.45, 0.70, 0.92]
        meanLab = try c.decodeIfPresent([Double].self, forKey: .meanLab) ?? [0.45, 0, 0]
        shadowLab = try c.decodeIfPresent([Double].self, forKey: .shadowLab) ?? meanLab
        highLab = try c.decodeIfPresent([Double].self, forKey: .highLab) ?? meanLab
        meanChroma = try c.decodeIfPresent(Double.self, forKey: .meanChroma) ?? 0.05
        skinShare = try c.decodeIfPresent(Double.self, forKey: .skinShare) ?? 0
        skinLab = try c.decodeIfPresent([Double].self, forKey: .skinLab) ?? meanLab
        sceneRaw = try c.decodeIfPresent(String.self, forKey: .sceneRaw) ?? "other"
        faceCount = try c.decodeIfPresent(Int.self, forKey: .faceCount) ?? 0
        logISO = try c.decodeIfPresent(Double.self, forKey: .logISO) ?? 0
        visualEmbedding = try c.decodeIfPresent([Int8].self, forKey: .visualEmbedding) ?? []
        spatialGridLab = try c.decodeIfPresent([Double].self, forKey: .spatialGridLab) ?? []
        faceROILab = try c.decodeIfPresent([Double].self, forKey: .faceROILab) ?? []
        faceAreaRatio = try c.decodeIfPresent(Double.self, forKey: .faceAreaRatio) ?? 0
        centerBorderLumaDiff = try c.decodeIfPresent(Double.self, forKey: .centerBorderLumaDiff) ?? 0
        isRAW = try c.decodeIfPresent(Bool.self, forKey: .isRAW) ?? true
        focalLengthLog = try c.decodeIfPresent(Double.self, forKey: .focalLengthLog) ?? 0
        denseEmbedding = try c.decodeIfPresent([Int8].self, forKey: .denseEmbedding) ?? []
        baseAestheticParams = try c.decodeIfPresent([Float].self, forKey: .baseAestheticParams)
        baseAestheticEmbedding = try c.decodeIfPresent([Float].self, forKey: .baseAestheticEmbedding)
    }
}

/// 样片套用摄影师最终参数后的目标观感摘要（用于按光比/色温自适应迁移曝光与白平衡）。
struct StyleTargetSummary: Codable, Equatable, Sendable {
    var targetMedianLuma: Double
    var targetMeanA: Double
    var targetMeanB: Double
    var targetSkinLuma: Double?
}

struct PersonalStyleExemplar: Codable, Identifiable, Equatable, Sendable {
    var id: UUID = UUID()
    var fileName: String
    var sceneRaw: String
    var feature: PhotoStyleFeature
    var targetSummary: StyleTargetSummary
    var params: EditParams
    var origin: StyleSampleOrigin? = nil
}

struct PersonalStyleProfile: Codable, Identifiable, Equatable, Sendable {
    var id: UUID = UUID()
    var name: String
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    var sourceFolderName: String = ""
    var exemplars: [PersonalStyleExemplar] = []
    var finishedStyle: FinishedStyle?
    var neuralModel: PersonalStyleNeuralModel? = nil
    var trainingMetrics: PersonalStyleTrainingMetrics? = nil
    private(set) var formatVersion = 1

    private enum VersionKeys: String, CodingKey, CaseIterable {
        case formatVersion, version, schemaVersion, schema
    }

    enum CodingKeys: String, CodingKey {
        case id, name, createdAt, updatedAt, sourceFolderName, exemplars, finishedStyle, neuralModel, trainingMetrics, formatVersion
    }

    init(
        id: UUID = UUID(),
        name: String,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        sourceFolderName: String = "",
        exemplars: [PersonalStyleExemplar] = [],
        neuralModel: PersonalStyleNeuralModel? = nil,
        trainingMetrics: PersonalStyleTrainingMetrics? = nil
    ) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.sourceFolderName = sourceFolderName
        self.exemplars = exemplars
        self.neuralModel = neuralModel
        self.trainingMetrics = trainingMetrics
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let versions = try decoder.container(keyedBy: VersionKeys.self)
        for key in VersionKeys.allCases where versions.contains(key) {
            guard let number = try? versions.decode(Int.self, forKey: key), number == 1 else {
                throw StyleProfileStore.Failure.newer
            }
        }
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "我的风格"
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        sourceFolderName = try c.decodeIfPresent(String.self, forKey: .sourceFolderName) ?? ""
        exemplars = try c.decodeIfPresent([PersonalStyleExemplar].self, forKey: .exemplars) ?? []
        finishedStyle = try c.decodeIfPresent(FinishedStyle.self, forKey: .finishedStyle)
        neuralModel = try c.decodeIfPresent(PersonalStyleNeuralModel.self, forKey: .neuralModel)
        trainingMetrics = try c.decodeIfPresent(PersonalStyleTrainingMetrics.self, forKey: .trainingMetrics)
    }

    var sampleCount: Int { finishedStyle?.samples.count ?? exemplars.count }
    var isReference: Bool { finishedStyle != nil }

    var confirmedPair: PersonalStyleExemplar? {
        guard exemplars.count == 1, let first = exemplars.first,
              first.origin?.estimated == true, first.origin?.confirmedPair == true else { return nil }
        return first
    }

    var effectiveModelKind: PersonalStyleModelKind {
        neuralModel?.kind ?? trainingMetrics?.engineKind ?? .knnAnchored
    }

    var engineBadgeText: String {
        isReference ? L10n.tr("成片参考") : effectiveModelKind.badgeLabel
    }

    var maturityLabel: String {
        if let style = finishedStyle {
            return style.samples.first?.look.monochrome == true ? L10n.tr("黑白") : L10n.tr("彩色")
        }
        return trainingMetrics?.maturityLabel ?? PersonalStyleTrainingMetrics.maturity(forSampleCount: sampleCount)
    }

    var metricsSummaryText: String {
        if isReference { return L10n.tr("从多张成片学习色调和明暗，不还原原始参数。") }
        if let m = trainingMetrics, m.engineKind != .knnAnchored, m.valCount > 0 {
            return String(format: "验证误差 ±%.2f EV · 色温 ±%.1f", m.valExposureMAE, m.valTempMAE)
        }
        if sampleCount < PersonalStyleNeuralTrainer.ridgeThreshold {
            return "样片达 \(PersonalStyleNeuralTrainer.ridgeThreshold) 张自动升级 Ridge，达 \(PersonalStyleNeuralTrainer.mlpThreshold) 张升级 MLP"
        }
        return "可使用"
    }

    var sceneCounts: [String: Int] {
        var counts: [String: Int] = [:]
        for ex in exemplars {
            counts[ex.sceneRaw, default: 0] += 1
        }
        return counts
    }

    var summaryText: String {
        let topScenes = sceneCounts
            .sorted { $0.value > $1.value }
            .prefix(3)
            .compactMap { key, cnt -> String? in
                guard cnt > 0 else { return nil }
                let label = PhotoScene(rawValue: key)?.label ?? key
                return "\(label) \(cnt)"
            }
            .joined(separator: " · ")
        if topScenes.isEmpty {
            return "\(sampleCount) 张样片"
        }
        return "\(sampleCount) 张样片 · \(topScenes)"
    }
}

enum StyleApplicationMode: Hashable, Sendable {
    case automatic, adaptive
}

/// Captured before decoding. Validate again when presenting or committing a
/// result, including one retained while the panel was detached or collapsed.
struct StyleApplicationProof: Sendable {
    let url: URL
    let photo: PhotoSourceStamp
    let copyID: UUID?
    let base: EditParams
    let profileFile: URL?
    let profileStamp: PhotoSourceStamp?
    var reference: URL?
    var referenceStamp: PhotoSourceStamp?
    var estimate: StyleEstimateReceipt?
    #if !PHOS_TESTING || PHOS_APP_TESTING
    var input: StyleInputVersion?
    #endif

    var filesUnchanged: Bool {
        guard PhotoSourceStamp.capture(url) == photo else { return false }
        if let profileFile, PhotoSourceStamp.capture(profileFile) != profileStamp { return false }
        if let reference {
            guard let referenceStamp, referenceStamp == PhotoSourceStamp.capture(reference) else { return false }
        }
        return true
    }

    #if !PHOS_TESTING || PHOS_APP_TESTING
    func valid(for item: PhotoItem, original: EditParams, loaded: PhotoSourceStamp?) -> Bool {
        guard item.url == url, copyID == item.virtualCopyID, base == original,
              photo == loaded, filesUnchanged, let input else { return false }
        var index = XMPSidecar.SiblingIndex()
        return input == StyleInputVersion(url, index: &index)
    }
    #endif
}

struct StyleApplyResult: Sendable {
    var params: EditParams
    var matchedExemplarNames: [String]
    var topSimilarity: Double
    var matchedScene: String
    var elapsedMs: Double
    var engineKind: PersonalStyleModelKind = .knnAnchored
    var confidenceGate: Double = 1.0
    var proof: StyleApplicationProof?
    var usedAutomaticBase = false
    var reusesEstimate: Bool { proof?.estimate != nil }

    func status(_ profile: PersonalStyleProfile) -> String {
        if profile.isReference {
            return String(format: L10n.tr("已参考「%@」的 %d 张成片对色，可继续微调。"), profile.name, profile.sampleCount)
        }
        if reusesEstimate { return L10n.tr("已复用同图估算参数，可撤销。") }
        return String(format: L10n.tr("已按「%@」%@ 初修（样片相似度 %.0f%%，全部滑杆可继续微调）"),
                      profile.name, engineKind.shortTag, topSimilarity * 100)
    }
}

/// Phase 1 本地个人风格学习引擎：
/// 从摄影师历史已修成片（原片 + .rawforge.json / .xmp）提取「原片视觉/OKLab/EXIF 特征 → 目标观感 + 全套可微调参数」映射，
/// 无需训练显卡、秒级建档、全本地隐私零外泄、零 AppKit 依赖（可直接复用到 iPad / iPhone 版）。
enum PersonalStyleEngine {
    static var profilesDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("Phos/StyleProfiles", isDirectory: true)
    }

    static func listProfiles(in directory: URL = profilesDirectory) -> [PersonalStyleProfile] {
        StyleProfileStore.inventory(in: directory).profiles
    }

    static func saveProfile(_ profile: PersonalStyleProfile, in directory: URL = profilesDirectory) throws {
        try StyleProfileStore.commit(id: profile.id, data: StyleProfileStore.encode(profile),
                                     replacing: nil, in: directory)
    }

    static func deleteProfile(id: UUID, in directory: URL = profilesDirectory) throws {
        let old = try StyleProfileStore.snapshot(id, in: directory)
        try StyleProfileStore.commit(id: id, data: nil, replacing: old, in: directory)
    }

    /// 判断参数是否包含实质性调色编辑（跳过纯默认未修图）。
    static func hasMeaningfulEdits(_ params: EditParams) -> Bool {
        let d = EditParams()
        return abs(params.exposure - d.exposure) > 0.02
            || abs(params.contrast - d.contrast) > 1
            || abs(params.highlights - d.highlights) > 1
            || abs(params.shadows - d.shadows) > 1
            || abs(params.whites - d.whites) > 1
            || abs(params.blacks - d.blacks) > 1
            || abs(params.temperature - d.temperature) > 1
            || abs(params.tint - d.tint) > 1
            || params.whiteBalanceGains != d.whiteBalanceGains
            || abs(params.vibrance - d.vibrance) > 1
            || abs(params.saturation - d.saturation) > 1
            || abs(params.clarity - d.clarity) > 1
            || abs(params.texture - d.texture) > 1
            || abs(params.dehaze - d.dehaze) > 1
            || abs(params.grain - d.grain) > 1
            || abs(params.halation - d.halation) > 1
            || abs(params.vignette - d.vignette) > 1
            || abs(params.highlightRolloff - d.highlightRolloff) > 1
            || params.lumaCurve != d.lumaCurve
            || params.curve != d.curve
            || params.hsl != d.hsl
            || params.gradeShadow != d.gradeShadow
            || params.gradeMid != d.gradeMid
            || params.gradeHigh != d.gradeHigh
            || params.filmPrintPreset != d.filmPrintPreset
            || params.mono != d.mono
            || !params.clutName.isEmpty
            || params.colorScience != d.colorScience
    }

    // MARK: - 特征与观感提取

    static func extractFeature(from image: CIImage, exif: PhotoEXIFHints? = nil) -> PhotoStyleFeature {
        let extent = image.extent
        let side = 128
        let small = image.cropped(to: extent)
            .transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .transformed(by: CGAffineTransform(scaleX: CGFloat(side) / max(1, extent.width),
                                               y: CGFloat(side) / max(1, extent.height)))
        var rgba = [UInt8](repeating: 0, count: side * side * 4)
        Engine.ctx.render(small, toBitmap: &rgba, rowBytes: side * 4,
                          bounds: CGRect(x: 0, y: 0, width: side, height: side),
                          format: .RGBA8, colorSpace: Engine.srgb)

        let n = side * side
        var bins = [Double](repeating: 0, count: 12)
        var lumas = [Double](); lumas.reserveCapacity(n)
        var sumL = 0.0, sumA = 0.0, sumB = 0.0, sumC = 0.0
        var shL = 0.0, shA = 0.0, shB = 0.0, shN = 0.0
        var hiL = 0.0, hiA = 0.0, hiB = 0.0, hiN = 0.0
        var skL = 0.0, skA = 0.0, skB = 0.0, skN = 0.0

        // 3×3 空间网格 OKLab 与中心/边缘光比（识别逆光主体 vs 白墙背景）
        var gridL = [Double](repeating: 0, count: 9)
        var gridA = [Double](repeating: 0, count: 9)
        var gridB = [Double](repeating: 0, count: 9)
        var gridN = [Double](repeating: 0, count: 9)
        var centerL = 0.0, centerN = 0.0
        var borderL = 0.0, borderN = 0.0
        var pixelLabs = [(L: Double, a: Double, b: Double)]()
        pixelLabs.reserveCapacity(n)

        for row in 0..<side {
            let gy = min(2, (row * 3) / side)
            let inCenterY = row >= side / 4 && row < (side * 3) / 4
            for col in 0..<side {
                let gx = min(2, (col * 3) / side)
                let gIdx = gy * 3 + gx
                let i = row * side + col
                let o = i * 4
                let r = Double(rgba[o]) / 255.0
                let g = Double(rgba[o + 1]) / 255.0
                let b = Double(rgba[o + 2]) / 255.0
                let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
                lumas.append(y)
                let bin = min(11, max(0, Int(y * 12.0)))
                bins[bin] += 1.0

                let lab = srgbToOKLab(r: r, g: g, b: b)
                pixelLabs.append(lab)
                let chroma = hypot(lab.a, lab.b)
                sumL += lab.L; sumA += lab.a; sumB += lab.b; sumC += chroma

                gridL[gIdx] += lab.L
                gridA[gIdx] += lab.a
                gridB[gIdx] += lab.b
                gridN[gIdx] += 1.0

                let inCenter = inCenterY && col >= side / 4 && col < (side * 3) / 4
                if inCenter {
                    centerL += lab.L; centerN += 1
                } else {
                    borderL += lab.L; borderN += 1
                }

                if lab.L < 0.38 {
                    shL += lab.L; shA += lab.a; shB += lab.b; shN += 1
                } else if lab.L > 0.72 {
                    hiL += lab.L; hiA += lab.a; hiB += lab.b; hiN += 1
                }

                let hueDeg = wrappedDegrees(atan2(lab.b, lab.a) * 180.0 / .pi)
                if hueDeg >= 22 && hueDeg <= 72 && chroma >= 0.025 && chroma <= 0.16 && lab.L >= 0.28 && lab.L <= 0.92 {
                    skL += lab.L; skA += lab.a; skB += lab.b; skN += 1
                }
            }
        }

        let invN = 1.0 / Double(max(1, n))
        for i in 0..<12 { bins[i] *= invN }
        lumas.sort()
        func q(_ p: Double) -> Double {
            guard !lumas.isEmpty else { return 0.5 }
            let idx = min(lumas.count - 1, max(0, Int((Double(lumas.count - 1) * p).rounded())))
            return lumas[idx]
        }

        let meanLab = [sumL * invN, sumA * invN, sumB * invN]
        let shadowLab = shN > 0 ? [shL / shN, shA / shN, shB / shN] : meanLab
        let highLab = hiN > 0 ? [hiL / hiN, hiA / hiN, hiB / hiN] : meanLab
        let skinShare = skN * invN
        let skinLab = skN > 0 ? [skL / skN, skA / skN, skB / skN] : meanLab

        var spatialGridLab: [Double] = []
        spatialGridLab.reserveCapacity(27)
        for gIdx in 0..<9 {
            let cnt = gridN[gIdx]
            if cnt > 0 {
                spatialGridLab.append(gridL[gIdx] / cnt)
                spatialGridLab.append(gridA[gIdx] / cnt)
                spatialGridLab.append(gridB[gIdx] / cnt)
            } else {
                spatialGridLab.append(contentsOf: meanLab)
            }
        }
        let centerBorderLumaDiff = (centerN > 0 && borderN > 0) ? ((centerL / centerN) - (borderL / borderN)) : 0

        let sceneGuess = SceneClassifier.classify(image)
        let visionScale = min(1.0, 299.0 / max(extent.width, extent.height, 1.0))
        let visionImg = image.cropped(to: extent)
            .transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .transformed(by: CGAffineTransform(scaleX: visionScale, y: visionScale))
        var faceCount = 0
        var embedding: [Int8] = []
        var denseEmbedding: [Int8] = []
        var faceROILab = skinLab
        var faceAreaRatio = 0.0

        if let cg = Engine.ctx.createCGImage(visionImg, from: visionImg.extent, format: .RGBA8, colorSpace: Engine.srgb) {
            let faceReq = VNDetectFaceRectanglesRequest()
            let fpReq = VNGenerateImageFeaturePrintRequest()
            try? VNImageRequestHandler(cgImage: cg, options: [:]).perform([faceReq, fpReq])
            let validFaces = (faceReq.results ?? []).filter { $0.boundingBox.height >= 0.04 }
            faceCount = validFaces.count
            if let mainFace = validFaces.max(by: {
                ($0.boundingBox.width * $0.boundingBox.height) < ($1.boundingBox.width * $1.boundingBox.height)
            }) {
                let bb = mainFace.boundingBox
                faceAreaRatio = min(max(Double(bb.width * bb.height), 0), 1)
                // Vision 原点在左下角，top-down RGBA 缓冲行序从上到下，内缩 20% 采样面部核心区
                let insetX = bb.width * 0.20
                let insetY = bb.height * 0.20
                let rMin = max(0, min(side - 1, Int(((1.0 - (bb.maxY - insetY)) * Double(side)).rounded(.down))))
                let rMax = max(rMin, min(side - 1, Int(((1.0 - (bb.minY + insetY)) * Double(side)).rounded(.up))))
                let cMin = max(0, min(side - 1, Int(((bb.minX + insetX) * Double(side)).rounded(.down))))
                let cMax = max(cMin, min(side - 1, Int(((bb.maxX - insetX) * Double(side)).rounded(.up))))
                var fL = 0.0, fA = 0.0, fB = 0.0, fN = 0.0
                for row in rMin...rMax {
                    for col in cMin...cMax {
                        let lab = pixelLabs[row * side + col]
                        fL += lab.L; fA += lab.a; fB += lab.b; fN += 1
                    }
                }
                if fN > 0 {
                    faceROILab = [fL / fN, fA / fN, fB / fN]
                }
            }
            if let fp = fpReq.results?.first as? VNFeaturePrintObservation {
                let floats = extractFeaturePrintFloats(fp)
                embedding = compressFeaturePrint(floats, dims: 64)
                denseEmbedding = projectFeaturePrintRademacher(floats, dims: 128)
            }
        }

        let resolvedScene: PhotoScene = (faceCount > 0 && sceneGuess.scene == .other) ? .portrait : sceneGuess.scene
        let logISO: Double = {
            guard let iso = exif?.iso, iso > 0 else { return 0 }
            return log2(Double(max(iso, 50)) / 100.0)
        }()
        let focalLengthLog: Double = {
            guard let fl = exif?.focalLength, fl > 0 else { return 0 }
            return log2(Double(max(fl, 12.0)) / 35.0)
        }()

        let basePred = NeuralAestheticEngine.shared.predict(
            for: image, base: EditParams(), exif: exif, style: .auto, strength: 1.0, includeLocalMasks: false
        )

        return PhotoStyleFeature(
            lumaBins: bins,
            quantiles: [q(0.05), q(0.25), q(0.50), q(0.75), q(0.95)],
            meanLab: meanLab,
            shadowLab: shadowLab,
            highLab: highLab,
            meanChroma: sumC * invN,
            skinShare: skinShare,
            skinLab: skinLab,
            sceneRaw: resolvedScene.rawValue,
            faceCount: faceCount,
            logISO: logISO,
            visualEmbedding: embedding,
            spatialGridLab: spatialGridLab,
            faceROILab: faceROILab,
            faceAreaRatio: faceAreaRatio,
            centerBorderLumaDiff: centerBorderLumaDiff,
            isRAW: exif?.isRAW ?? true,
            focalLengthLog: focalLengthLog,
            denseEmbedding: denseEmbedding,
            baseAestheticParams: basePred?.params52,
            baseAestheticEmbedding: basePred?.embedding256.isEmpty == false ? basePred?.embedding256 : nil
        )
    }

    static func measureTargetSummary(source: CIImage, params: EditParams) -> StyleTargetSummary {
        let extent = source.extent
        let scale = min(1.0, 256.0 / max(extent.width, extent.height, 1.0))
        let small = scale < 1 ? source.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) : source
        var probeParams = params
        probeParams.aiDenoise = 0
        probeParams.retouchSpots = []
        probeParams.superResolution = false
        probeParams.bokehAmount = 0
        probeParams.masks = []
        probeParams.portrait = PortraitRetouch()
        let rendered = Engine.render(small, probeParams, useStageCache: false, deferHeavyNeuralOps: true)
        let rExt = rendered.extent
        let side = 96
        let norm = rendered.cropped(to: rExt)
            .transformed(by: CGAffineTransform(translationX: -rExt.minX, y: -rExt.minY))
            .transformed(by: CGAffineTransform(scaleX: CGFloat(side) / max(1, rExt.width),
                                               y: CGFloat(side) / max(1, rExt.height)))
        var rgba = [UInt8](repeating: 0, count: side * side * 4)
        Engine.ctx.render(norm, toBitmap: &rgba, rowBytes: side * 4,
                          bounds: CGRect(x: 0, y: 0, width: side, height: side),
                          format: .RGBA8, colorSpace: Engine.srgb)
        let n = side * side
        var lumas = [Double](); lumas.reserveCapacity(n)
        var sumA = 0.0, sumB = 0.0
        var skL = 0.0, skN = 0.0
        for i in 0..<n {
            let o = i * 4
            let r = Double(rgba[o]) / 255.0
            let g = Double(rgba[o + 1]) / 255.0
            let b = Double(rgba[o + 2]) / 255.0
            lumas.append(0.2126 * r + 0.7152 * g + 0.0722 * b)
            let lab = srgbToOKLab(r: r, g: g, b: b)
            sumA += lab.a; sumB += lab.b
            let chroma = hypot(lab.a, lab.b)
            let hueDeg = wrappedDegrees(atan2(lab.b, lab.a) * 180.0 / .pi)
            if hueDeg >= 22 && hueDeg <= 72 && chroma >= 0.025 && chroma <= 0.16 && lab.L >= 0.28 && lab.L <= 0.92 {
                skL += lab.L; skN += 1
            }
        }
        lumas.sort()
        let med = lumas.isEmpty ? 0.45 : lumas[lumas.count / 2]
        let invN = 1.0 / Double(max(1, n))
        return StyleTargetSummary(
            targetMedianLuma: med,
            targetMeanA: sumA * invN,
            targetMeanB: sumB * invN,
            targetSkinLuma: skN > Double(n) * 0.01 ? (skL / skN) : nil
        )
    }

    // MARK: - 档案学习与增量微调（并发提速 + 纯 Swift Accelerate 训练）

    static func trainProfile(
        name: String,
        from samples: [(url: URL, params: EditParams, exif: PhotoEXIFHints?)],
        sourceFolderName: String = "",
        progress: (@Sendable (Int, Int) -> Void)? = nil
    ) async -> PersonalStyleProfile {
        var profile = PersonalStyleProfile(name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                          ? "我的风格" : name, sourceFolderName: sourceFolderName)
        let valid = samples.filter { hasMeaningfulEdits($0.params) }
        guard valid.count <= StyleProfileStore.limit else { return profile }
        let values = await extractExemplars(from: valid, progress: progress)
        guard !Task.isCancelled else { return profile }
        profile = merging(values, into: profile, sourceFolderName: sourceFolderName)
        return profile
    }

    /// Conservative API for callers without a review UI. Never replace by
    /// basename or silently evict previous samples to make room.
    static func appendSamples(
        to existing: PersonalStyleProfile,
        adding samples: [(url: URL, params: EditParams, exif: PhotoEXIFHints?)],
        sourceFolderName: String? = nil,
        progress: (@Sendable (Int, Int) -> Void)? = nil
    ) async -> PersonalStyleProfile {
        let valid = samples.filter { hasMeaningfulEdits($0.params) }
        guard !existing.isReference, !valid.isEmpty, existing.sampleCount + valid.count <= StyleProfileStore.limit else { return existing }
        let values = await extractExemplars(from: valid, progress: progress)
        guard !Task.isCancelled else { return existing }
        return merging(values, into: existing, sourceFolderName: sourceFolderName)
    }

    static func merging(_ values: [PersonalStyleExemplar], into existing: PersonalStyleProfile,
                        sourceFolderName: String?, reviewed: Bool = false) -> PersonalStyleProfile {
        guard !existing.isReference else { return existing }
        var merged = existing.exemplars
        for value in values {
            guard let origin = value.origin else { continue }
            let same = merged.filter { $0.origin?.sameVersionSource(as: origin) == true }
            if same.contains(where: { $0.params == value.params }) { continue }
            if !reviewed && (!same.isEmpty || merged.contains(where: {
                $0.origin == nil && $0.fileName.localizedCaseInsensitiveCompare(value.fileName) == .orderedSame
            })) { continue }
            if let shared = origin.sharedRecord, merged.contains(where: {
                $0.origin?.sharedRecord == shared && $0.origin?.photoDigest != origin.photoDigest
            }) { continue }
            merged.append(value)
        }
        guard merged.count > existing.sampleCount, merged.count <= StyleProfileStore.limit,
              !Task.isCancelled else { return existing }
        let trained = PersonalStyleNeuralTrainer.train(exemplars: merged)
        var updated = existing
        updated.updatedAt = Date()
        if let folder = sourceFolderName, !folder.isEmpty { updated.sourceFolderName = folder }
        updated.exemplars = merged
        updated.neuralModel = trained.model
        updated.trainingMetrics = trained.metrics
        return updated
    }

    static func styleParameters(_ params: EditParams) -> EditParams {
        var p = params
        // The composition and local corrections of one photo are not a style.
        p.cropX = 0; p.cropY = 0; p.cropW = 1; p.cropH = 1
        p.rotation = 0; p.flipped = false; p.straighten = 0
        p.perspectiveV = 0; p.perspectiveH = 0; p.uprightGuides = []
        p.retouchSpots = []; p.masks = []
        return p
    }

    static func extractExemplars(
        from valid: [(url: URL, params: EditParams, exif: PhotoEXIFHints?)],
        origins: [StyleSampleOrigin]? = nil,
        progress: (@Sendable (Int, Int) -> Void)?
    ) async -> [PersonalStyleExemplar] {
        guard origins == nil || origins?.count == valid.count else { return [] }
        let total = valid.count
        guard total > 0 else { return [] }
        let maxConcurrency = min(4, max(2, ProcessInfo.processInfo.activeProcessorCount / 2))
        var exemplars = [PersonalStyleExemplar?](repeating: nil, count: total)
        var done = 0

        await withTaskGroup(of: (Int, PersonalStyleExemplar?).self) { group in
            var nextIdx = 0

            func enqueueNext() {
                guard nextIdx < total, !Task.isCancelled else { return }
                let idx = nextIdx
                let sample = valid[idx]
                nextIdx += 1
                group.addTask(priority: .userInitiated) {
                    let ex: PersonalStyleExemplar? = autoreleasepool {
                        guard !Task.isCancelled, let stamp = PhotoSourceStamp.capture(sample.url) else { return nil }
                        let origin: StyleSampleOrigin
                        if let known = origins?[idx] {
                            origin = known
                        } else {
                            var cache = PhotoDigestCache()
                            guard let digest = try? cache.digest(for: sample.url, stamp: stamp, shouldCancel: nil)
                            else { return nil }
                            origin = StyleSampleOrigin(photoDigest: digest, copyID: nil)
                        }
                        guard let ci = loadFastPreviewCI(for: sample.url, maxPixelSize: 512) else { return nil }
                        let hints = sample.exif ?? PhotoEXIFHints.read(from: sample.url)
                        let feat = extractFeature(from: ci, exif: hints)
                        let cleaned = styleParameters(sample.params)
                        let summary = measureTargetSummary(source: ci, params: cleaned)
                        guard !Task.isCancelled, stamp == PhotoSourceStamp.capture(sample.url) else { return nil }
                        return PersonalStyleExemplar(
                            fileName: sample.url.lastPathComponent,
                            sceneRaw: feat.sceneRaw,
                            feature: feat,
                            targetSummary: summary,
                            params: cleaned, origin: origin
                        )
                    }
                    return (idx, ex)
                }
            }

            for _ in 0..<min(maxConcurrency, total) { enqueueNext() }

            while let (idx, ex) = await group.next() {
                exemplars[idx] = ex
                done += 1
                progress?(done, total)
                if !Task.isCancelled { enqueueNext() }
            }
        }
        return exemplars.compactMap { $0 }
    }

    // MARK: - 相似度与自适应推理

    static func similarity(_ a: PhotoStyleFeature, _ b: PhotoStyleFeature) -> Double {
        var totalWeight = 0.0
        var weightedSum = 0.0

        // 1) 高维视觉与审美语义余弦相似度（融合通用底座 256-D 审美语义 + Vision FeaturePrint）
        var aesCosScore: Double? = nil
        if let ea = a.baseAestheticEmbedding, let eb = b.baseAestheticEmbedding,
           ea.count >= 64, ea.count == eb.count {
            var dot = 0.0, na = 0.0, nb = 0.0
            for i in 0..<ea.count {
                let va = Double(ea[i])
                let vb = Double(eb[i])
                guard va.isFinite && vb.isFinite else { continue }
                dot += va * vb; na += va * va; nb += vb * vb
            }
            if na > 1e-6 && nb > 1e-6 {
                let aesCos = min(max(dot / (sqrt(na) * sqrt(nb)), -1), 1)
                aesCosScore = 0.5 * (aesCos + 1.0)
            }
        }

        let vecA = (!a.denseEmbedding.isEmpty && !b.denseEmbedding.isEmpty) ? a.denseEmbedding : a.visualEmbedding
        let vecB = (!a.denseEmbedding.isEmpty && !b.denseEmbedding.isEmpty) ? b.denseEmbedding : b.visualEmbedding
        var visCosScore: Double? = nil
        if !vecA.isEmpty && vecA.count == vecB.count {
            var dot = 0.0, na = 0.0, nb = 0.0
            for i in 0..<vecA.count {
                let va = Double(vecA[i])
                let vb = Double(vecB[i])
                dot += va * vb; na += va * va; nb += vb * vb
            }
            if na > 1e-6 && nb > 1e-6 {
                let visCos = min(max(dot / (sqrt(na) * sqrt(nb)), -1), 1)
                visCosScore = 0.5 * (visCos + 1.0)
            }
        }

        switch (aesCosScore, visCosScore) {
        case let (.some(aes), .some(vis)):
            weightedSum += 0.18 * aes + 0.16 * vis
            totalWeight += 0.34
        case let (.some(aes), .none):
            weightedSum += 0.34 * aes
            totalWeight += 0.34
        case let (.none, .some(vis)):
            weightedSum += 0.34 * vis
            totalWeight += 0.34
        case (.none, .none):
            break
        }

        // 2) 12-bin 亮度直方图交集（反映高调/低调/逆光光比分布）
        if a.lumaBins.count == b.lumaBins.count && !a.lumaBins.isEmpty {
            var histInter = 0.0
            for i in 0..<a.lumaBins.count {
                histInter += min(a.lumaBins[i], b.lumaBins[i])
            }
            weightedSum += 0.22 * min(max(histInter, 0), 1)
            totalWeight += 0.22
        }

        // 3) OKLab 全局色温色彩接近度 + 3×3 空间分布接近度
        if a.meanLab.count == 3 && b.meanLab.count == 3 {
            let dL = a.meanLab[0] - b.meanLab[0]
            let da = (a.meanLab[1] - b.meanLab[1]) * 3.0
            let db = (a.meanLab[2] - b.meanLab[2]) * 3.0
            let dist = sqrt(dL * dL + da * da + db * db)
            weightedSum += 0.16 * exp(-dist * 2.4)
            totalWeight += 0.16
        }
        if a.spatialGridLab.count == 27 && b.spatialGridLab.count == 27 {
            var sq = 0.0
            for i in 0..<27 {
                let d = a.spatialGridLab[i] - b.spatialGridLab[i]
                sq += d * d
            }
            let rms = sqrt(sq / 9.0)
            weightedSum += 0.10 * exp(-rms * 2.8)
            totalWeight += 0.10
        }

        // 4) 场景题材与人脸存在一致性
        let sceneScore: Double
        if a.sceneRaw == b.sceneRaw {
            sceneScore = 1.0
        } else if (a.faceCount > 0) == (b.faceCount > 0) {
            sceneScore = 0.45
        } else {
            sceneScore = 0.10
        }
        weightedSum += 0.11 * sceneScore
        totalWeight += 0.11

        // 5) EXIF ISO 光照条件接近度
        let isoDiff = abs(a.logISO - b.logISO)
        weightedSum += 0.07 * exp(-isoDiff * 0.35)
        totalWeight += 0.07

        guard totalWeight > 1e-6 else { return 0 }
        return min(max(weightedSum / totalWeight, 0), 1)
    }

    /// Use one RAW decode, scale and EXIF policy for every style entry point.
    /// Embedded camera previews and asynchronously populated browser metadata
    /// can otherwise change the nearest neighbours for the very same photo.
    static func sourceForStyle(_ url: URL, base: EditParams, longEdge: CGFloat = 1024,
                               shouldCancel: (@Sendable () -> Bool)? = nil) -> CIImage? {
        let cameraSpace = base.rawDecoderMode == .libRaw && LibRawEngine.shared.isAvailable
            && DCPProfileEngine.loadProfile(id: base.cameraProfileName)?.hasCameraMatrix == true
        guard shouldCancel?() != true, let decoded = Engine.decode(
            url, rawEmbeddedLensCorrection: base.rawEmbeddedLensCorrection,
            rawDecoderMode: base.rawDecoderMode, libRawHighlightMode: base.libRawHighlightMode,
            useCameraSpace: cameraSpace, sceneLinear: base.colorScience == .sceneOpenDRT,
            neutralTone: base.lrCompatibleTone, shouldCancel: shouldCancel
        ), !decoded.extent.isEmpty, !decoded.extent.isInfinite, shouldCancel?() != true else { return nil }
        let proxy = Engine.materializedSource(decoded, longEdge: longEdge, fullResolution: false,
                                              shouldCancel: shouldCancel).image
        guard shouldCancel?() != true else { return nil }
        return proxy
    }

    static func apply(profile: PersonalStyleProfile, toFile url: URL, base: EditParams,
                      strength: Double, copyID: UUID? = nil, mode: StyleApplicationMode = .automatic,
                      directory: URL = profilesDirectory, requireArchive: Bool = false,
                      batch: Bool = false, checkedArchive: PhotoSourceStamp? = nil,
                      shouldCancel: @escaping @Sendable () -> Bool = { Task.isCancelled })
    -> StyleApplyResult? {
        guard strength.isFinite, strength > 0, profile.sampleCount > 0, !shouldCancel(),
              let stamp = PhotoSourceStamp.capture(url) else { return nil }
        let file = StyleProfileStore.file(profile.id, in: directory)
        let stored = PhotoSourceStamp.capture(file)
        if batch, let checkedArchive {
            guard stored == checkedArchive else { return nil }
        } else if requireArchive || stored != nil || profile.confirmedPair != nil {
            guard let current = try? StyleProfileStore.snapshot(profile.id, in: directory),
                  current.profile == profile, current.stamp == stored else { return nil }
        }
        var proof = StyleApplicationProof(url: url, photo: stamp, copyID: copyID, base: base,
                                          profileFile: file, profileStamp: stored)
        #if !PHOS_TESTING || PHOS_APP_TESTING
        // Batches already compare the target version's exact parameters
        // in the sidecar transaction. Another selected copy can legitimately
        // cause the same JSON to be replaced between these two operations.
        if !batch {
            var index = XMPSidecar.SiblingIndex()
            guard let version = StyleInputVersion(url, index: &index), version.photo == stamp else { return nil }
            proof.input = version
        }
        #endif
        if mode == .automatic, let sample = profile.confirmedPair {
            let start = CFAbsoluteTimeGetCurrent()
            var cache = PhotoDigestCache()
            guard let origin = sample.origin, let receipt = origin.receipt,
                  let digest = try? cache.digest(for: url, stamp: stamp, shouldCancel: shouldCancel) else { return nil }
            if digest == origin.photoDigest {
                // Never silently adapt the original when its version, camera
                // settings, local edits, composition or finished photo changed.
                guard receipt.matches(digest, copy: copyID), origin.copyID == copyID,
                      receipt.baseDigest == (try? StyleEstimateReceipt.fingerprint(base)),
                      let reference = StyleProfileStore.localReference(profile.id, in: directory),
                      let ref = PhotoSourceStamp.capture(reference),
                      receipt.referenceDigest == (try? cache.digest(for: reference, stamp: ref, shouldCancel: shouldCancel))
                else { return nil }
                var target = sample.params
                target.cropX = base.cropX; target.cropY = base.cropY; target.cropW = base.cropW; target.cropH = base.cropH
                target.rotation = base.rotation; target.flipped = base.flipped; target.straighten = base.straighten
                target.perspectiveV = base.perspectiveV; target.perspectiveH = base.perspectiveH
                target.uprightGuides = base.uprightGuides; target.retouchSpots = base.retouchSpots; target.masks = base.masks
                guard receipt.resultDigest == (try? StyleEstimateReceipt.fingerprint(target)) else { return nil }
                proof.reference = reference
                proof.referenceStamp = ref
                proof.estimate = receipt
                guard !shouldCancel(), proof.filesUnchanged else { return nil }
                let params = ColorMatchEngine.blend(from: base, to: target, strength: strength)
                return StyleApplyResult(params: params, matchedExemplarNames: [sample.fileName],
                                        topSimilarity: 1, matchedScene: (PhotoScene(rawValue: sample.sceneRaw) ?? .other).label,
                                        elapsedMs: (CFAbsoluteTimeGetCurrent() - start) * 1000, proof: proof)
            }
            // An identically named replacement must not masquerade as the
            // original or fall through to an unrequested approximation.
            guard sample.fileName.caseInsensitiveCompare(url.lastPathComponent) != .orderedSame else { return nil }
        }
        guard let source = sourceForStyle(url, base: base, shouldCancel: shouldCancel) else { return nil }
        var result = apply(profile: profile, to: source, base: base,
                           exif: PhotoEXIFHints.read(from: url), strength: strength)
        guard (!profile.isReference || !result.matchedExemplarNames.isEmpty),
              !shouldCancel(), proof.filesUnchanged else { return nil }
        result.proof = proof
        return result
    }

    static func apply(
        profile: PersonalStyleProfile,
        to source: CIImage,
        base: EditParams,
        exif: PhotoEXIFHints? = nil,
        strength: Double = 1.0,
        topK: Int = 5
    ) -> StyleApplyResult {
        let t0 = CFAbsoluteTimeGetCurrent()
        let clampedStrength = clamp(strength, 0...1.5)
        if let style = profile.finishedStyle, profile.exemplars.isEmpty, strength.isFinite {
            let useAuto = style.autoFirst && strength > 0 && !hasMeaningfulEdits(base)
                && NeuralAestheticEngine.resetNeuralManagedFields(in: base) == base
            let auto = useAuto ? FinishedStyle.automatic(source, base: base, exif: exif, strength: strength) : nil
            let amount = auto == nil || style.samples.first?.look.monochrome == true ? strength : strength * 0.5
            if let (params, representative) = style.match(source, base: auto ?? base, strength: amount) {
                return StyleApplyResult(params: params, matchedExemplarNames: [representative.name],
                                        topSimilarity: 0, matchedScene: L10n.tr("成片参考"),
                                        elapsedMs: (CFAbsoluteTimeGetCurrent() - t0) * 1000,
                                        usedAutomaticBase: auto != nil)
            }
        }
        guard !profile.isReference, !profile.exemplars.isEmpty else {
            return StyleApplyResult(params: base, matchedExemplarNames: [], topSimilarity: 0, matchedScene: PhotoScene.other.label, elapsedMs: 0)
        }
        if abs(clampedStrength) < 1e-6 {
            return StyleApplyResult(
                params: base,
                matchedExemplarNames: [],
                topSimilarity: 1.0,
                matchedScene: PhotoScene.other.label,
                elapsedMs: (CFAbsoluteTimeGetCurrent() - t0) * 1000.0,
                engineKind: profile.effectiveModelKind,
                confidenceGate: 1.0
            )
        }

        let aligned = Engine.geometry(source, base)
        let queryFeature = extractFeature(from: aligned, exif: exif)
        let (scored, chosen, weights, maxSim) = rankExemplars(profile.exemplars, queryFeature: queryFeature, topK: topK)

        var solved: EditParams
        let usedKind: PersonalStyleModelKind
        let gate: Double

        if let neuralModel = profile.neuralModel, neuralModel.kind != .knnAnchored {
            let pred = PersonalStyleNeuralTrainer.predict(model: neuralModel, feature: queryFeature, base: base)
            solved = pred.params
            usedKind = pred.engineKind
            gate = pred.confidenceGate

            // 离散风格偏好（物理胶片显影 / 黑白 / OpenDRT）仍由最相似样片多数投票补充
            applyDiscreteStyleVotes(chosen: chosen, weights: weights, into: &solved, base: base)
            if solved.grain > 1.0 {
                var gs = 0.0, gr = 0.0
                for (i, item) in chosen.enumerated() {
                    gs += weights[i] * item.exemplar.params.grainSize
                    gr += weights[i] * item.exemplar.params.grainRoughness
                }
                solved.grainSize = clamp(gs, 0.1...1.5)
                solved.grainRoughness = clamp(gr, 0...1)
            }
            var exemplarDenoise = 0.0
            for (i, item) in chosen.enumerated() { exemplarDenoise += weights[i] * item.exemplar.params.aiDenoise }
            applyAdaptiveRawDenoise(into: &solved, exif: exif, exemplarAIDenoise: exemplarDenoise)
        } else {
            let knn = predictAnchoredKNN(
                exemplars: profile.exemplars,
                ranked: (scored, chosen, weights, maxSim),
                queryFeature: queryFeature,
                base: base,
                exif: exif,
                topK: topK
            )
            solved = knn.params
            usedKind = .knnAnchored
            gate = 1.0
        }

        let blended = blendStyleParams(from: base, to: solved, strength: clampedStrength)
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        let sceneLabel = PhotoScene(rawValue: queryFeature.sceneRaw)?.label ?? PhotoScene.other.label
        return StyleApplyResult(
            params: blended,
            matchedExemplarNames: chosen.prefix(3).map { $0.exemplar.fileName },
            topSimilarity: maxSim,
            matchedScene: sceneLabel,
            elapsedMs: elapsedMs,
            engineKind: usedKind,
            confidenceGate: gate
        )
    }

    /// 兼容旧版 k-NN 锚定预测，并作为 `< 10` 样片与验证集对照基准的唯一真实实现。
    static func predictAnchoredKNN(
        exemplars: [PersonalStyleExemplar],
        queryFeature: PhotoStyleFeature,
        base: EditParams,
        exif: PhotoEXIFHints? = nil,
        topK: Int = 5
    ) -> (params: EditParams, topSimilarity: Double, matchedNames: [String]) {
        let ranked = rankExemplars(exemplars, queryFeature: queryFeature, topK: topK)
        return predictAnchoredKNN(
            exemplars: exemplars,
            ranked: ranked,
            queryFeature: queryFeature,
            base: base,
            exif: exif,
            topK: topK
        )
    }

    private typealias RankedTuple = (
        scored: [(exemplar: PersonalStyleExemplar, sim: Double)],
        chosen: [(exemplar: PersonalStyleExemplar, sim: Double)],
        weights: [Double],
        maxSim: Double
    )

    private static func rankExemplars(
        _ exemplars: [PersonalStyleExemplar],
        queryFeature: PhotoStyleFeature,
        topK: Int
    ) -> RankedTuple {
        let scored = exemplars
            .map { (exemplar: $0, sim: similarity(queryFeature, $0.feature)) }
            .sorted { $0.sim > $1.sim }
        let chosen = Array(scored.prefix(max(1, min(topK, scored.count))))
        let maxSim = chosen.first?.sim ?? 0
        let temperature = 0.14
        let rawWeights = chosen.map { exp(($0.sim - maxSim) / temperature) }
        let weightSum = max(rawWeights.reduce(0, +), 1e-9)
        let weights = rawWeights.map { $0 / weightSum }
        return (scored, chosen, weights, maxSim)
    }

    private static func predictAnchoredKNN(
        exemplars: [PersonalStyleExemplar],
        ranked: RankedTuple,
        queryFeature: PhotoStyleFeature,
        base: EditParams,
        exif: PhotoEXIFHints?,
        topK: Int
    ) -> (params: EditParams, topSimilarity: Double, matchedNames: [String]) {
        let chosen = ranked.chosen
        let weights = ranked.weights
        let maxSim = ranked.maxSim
        guard !chosen.isEmpty else { return (base, 0, []) }

        func weightedAvg(_ extract: (PersonalStyleExemplar) -> Double) -> Double {
            var acc = 0.0
            for (i, item) in chosen.enumerated() { acc += weights[i] * extract(item.exemplar) }
            return acc
        }

        // 1) 底座锚定 + 弱曝光残差防崩坏（当查询与样片均含 AestheticBase 预测时，仅迁移相对底座的风格残差；
        //    无底座缓存时完整回退旧版锚定公式，避免少量偏暗样片拉崩整组）
        let hasBaseAnchor = (queryFeature.baseAestheticParams?.count ?? 0) >= NeuralAestheticEngine.paramsDim
            && chosen.allSatisfy { ($0.exemplar.feature.baseAestheticParams?.count ?? 0) >= NeuralAestheticEngine.paramsDim }

        var solved = base
        if hasBaseAnchor, let qBaseVec = queryFeature.baseAestheticParams {
            let qBase = NeuralAestheticEngine.decodeParams52(qBaseVec, onto: base)
            let exBaseEV = weightedAvg { Double($0.feature.baseAestheticParams?[0] ?? 0) }
            let exBaseTemp = weightedAvg { Double($0.feature.baseAestheticParams?[1] ?? 0) }
            let exBaseTint = weightedAvg { Double($0.feature.baseAestheticParams?[2] ?? 0) }
            let exEV = weightedAvg { $0.params.exposure }
            let exTemp = weightedAvg { $0.params.temperature }
            let exTint = weightedAvg { $0.params.tint }

            // 仅将样片相对底座的弱曝光/白平衡残差（0.25x 曝光，钳制防极端偏差）叠加到当前图底座预测上
            let deltaEV = clamp((exEV - exBaseEV) * 0.25, -0.8...0.8)
            let deltaTemp = clamp((exTemp - exBaseTemp) * 0.45, -18...18)
            let deltaTint = clamp((exTint - exBaseTint) * 0.45, -14...14)
            solved.exposure = clamp(qBase.exposure + deltaEV, -4.5...4.5)
            solved.temperature = clamp(qBase.temperature + deltaTemp, -90...90)
            solved.tint = clamp(qBase.tint + deltaTint, -90...90)

            // 影调与色彩也采用温和残差融合（保留当前画面的底座对比/高光/阴影基准）
            let exBaseCon = weightedAvg { Double($0.feature.baseAestheticParams?[3] ?? 0) }
            let exBaseHi = weightedAvg { Double($0.feature.baseAestheticParams?[6] ?? 0) }
            let exBaseSh = weightedAvg { Double($0.feature.baseAestheticParams?[7] ?? 0) }
            let exBaseWh = weightedAvg { Double($0.feature.baseAestheticParams?[8] ?? 0) }
            let exBaseBl = weightedAvg { Double($0.feature.baseAestheticParams?[9] ?? 0) }
            let exBaseVib = weightedAvg { Double($0.feature.baseAestheticParams?[10] ?? 0) }
            let exBaseSat = weightedAvg { Double($0.feature.baseAestheticParams?[11] ?? 0) }
            let toneGain = chosen.count <= 5 ? 0.45 : 0.65
            solved.contrast = clamp(qBase.contrast + (weightedAvg { $0.params.contrast } - exBaseCon) * toneGain, -90...90)
            solved.contrastPivot = clamp(weightedAvg { $0.params.contrastPivot }, -50...50)
            solved.highlightRolloff = clamp(max(qBase.highlightRolloff, weightedAvg { $0.params.highlightRolloff } * toneGain), 0...100)
            solved.highlights = clamp(qBase.highlights + (weightedAvg { $0.params.highlights } - exBaseHi) * toneGain, -100...100)
            solved.shadows = clamp(qBase.shadows + (weightedAvg { $0.params.shadows } - exBaseSh) * toneGain, -100...100)
            solved.whites = clamp(qBase.whites + (weightedAvg { $0.params.whites } - exBaseWh) * toneGain, -100...100)
            solved.blacks = clamp(qBase.blacks + (weightedAvg { $0.params.blacks } - exBaseBl) * toneGain, -100...100)
            solved.vibrance = clamp(qBase.vibrance + (weightedAvg { $0.params.vibrance } - exBaseVib) * toneGain, -100...100)
            solved.saturation = clamp(qBase.saturation + (weightedAvg { $0.params.saturation } - exBaseSat) * toneGain, -100...100)
            solved.clarity = clamp(weightedAvg { $0.params.clarity } * toneGain, -100...100)
            solved.texture = clamp(weightedAvg { $0.params.texture } * toneGain, -100...100)
            solved.dehaze = clamp(weightedAvg { $0.params.dehaze } * toneGain, -100...100)
        } else {
            let rawP50 = queryFeature.quantiles.count >= 3 ? queryFeature.quantiles[2] : 0.45
            let srcP50: Double = {
                if queryFeature.faceCount > 0, queryFeature.faceROILab.count == 3, queryFeature.faceAreaRatio >= 0.004 {
                    return 0.55 * rawP50 + 0.45 * queryFeature.faceROILab[0]
                }
                return rawP50
            }()
            let tgtP50 = weightedAvg { $0.targetSummary.targetMedianLuma }
            let srcLin = pow(max(srcP50, 0.03), 2.2)
            let tgtLin = pow(max(tgtP50, 0.03), 2.2)
            let anchoredEV = clamp(log2(tgtLin / srcLin), -2.2...2.2)
            let exemplarEV = weightedAvg { $0.params.exposure }
            let solvedExposure = clamp(anchoredEV * 0.72 + exemplarEV * 0.28, -2.5...2.5)

            let tgtA = weightedAvg { $0.targetSummary.targetMeanA }
            let tgtB = weightedAvg { $0.targetSummary.targetMeanB }
            let srcA = queryFeature.meanLab.count == 3 ? queryFeature.meanLab[1] : 0
            let srcB = queryFeature.meanLab.count == 3 ? queryFeature.meanLab[2] : 0
            let anchoredTemp = clamp((tgtB - srcB) * 220.0, -50...50)
            let anchoredTint = clamp(-(tgtA - srcA) * 220.0, -50...50)
            let exemplarTemp = weightedAvg { $0.params.temperature }
            let exemplarTint = weightedAvg { $0.params.tint }
            let solvedTemp = clamp(anchoredTemp * 0.62 + exemplarTemp * 0.38, -65...65)
            let solvedTint = clamp(anchoredTint * 0.62 + exemplarTint * 0.38, -65...65)

            // 2) 连续影调、色彩、胶片质感加权插值
            solved.exposure = clamp(base.exposure + solvedExposure, -4.5...4.5)
            solved.temperature = clamp(base.temperature + solvedTemp, -90...90)
            solved.tint = clamp(base.tint + solvedTint, -90...90)
            solved.contrast = clamp(weightedAvg { $0.params.contrast }, -90...90)
            solved.contrastPivot = clamp(weightedAvg { $0.params.contrastPivot }, -50...50)
            solved.highlightRolloff = clamp(weightedAvg { $0.params.highlightRolloff }, 0...100)
            solved.highlights = clamp(weightedAvg { $0.params.highlights }, -100...100)
            solved.shadows = clamp(weightedAvg { $0.params.shadows }, -100...100)
            solved.whites = clamp(weightedAvg { $0.params.whites }, -100...100)
            solved.blacks = clamp(weightedAvg { $0.params.blacks }, -100...100)
            solved.clarity = clamp(weightedAvg { $0.params.clarity }, -100...100)
            solved.texture = clamp(weightedAvg { $0.params.texture }, -100...100)
            solved.dehaze = clamp(weightedAvg { $0.params.dehaze }, -100...100)
            solved.vibrance = clamp(weightedAvg { $0.params.vibrance }, -100...100)
            solved.saturation = clamp(weightedAvg { $0.params.saturation }, -100...100)
        }
        solved.grain = clamp(weightedAvg { $0.params.grain }, 0...100)
        solved.grainSize = clamp(weightedAvg { $0.params.grainSize }, 0.1...1.5)
        solved.grainRoughness = clamp(weightedAvg { $0.params.grainRoughness }, 0...1)
        solved.halation = clamp(weightedAvg { $0.params.halation }, 0...100)
        solved.vignette = clamp(weightedAvg { $0.params.vignette }, -100...100)
        solved.gradeBlend = clamp(weightedAvg { $0.params.gradeBlend }, 0...100)
        solved.gradeBalance = clamp(weightedAvg { $0.params.gradeBalance }, -100...100)
        solved.calibShadowTint = clamp(weightedAvg { $0.params.calibShadowTint }, -100...100)

        solved.gradeShadow = averageGrade(chosen: chosen, weights: weights) { $0.params.gradeShadow }
        solved.gradeMid = averageGrade(chosen: chosen, weights: weights) { $0.params.gradeMid }
        solved.gradeHigh = averageGrade(chosen: chosen, weights: weights) { $0.params.gradeHigh }

        var hsl = base.hsl
        for band in 0..<8 {
            hsl[band].hue = clamp(weightedAvg { $0.params.hsl[band].hue }, -60...60)
            hsl[band].sat = clamp(weightedAvg { $0.params.hsl[band].sat }, -100...100)
            hsl[band].lum = clamp(weightedAvg { $0.params.hsl[band].lum }, -100...100)
        }
        solved.hsl = hsl

        solved.primRed = PrimaryAdj(
            hue: clamp(weightedAvg { $0.params.primRed.hue }, -100...100),
            sat: clamp(weightedAvg { $0.params.primRed.sat }, -100...100)
        )
        solved.primGreen = PrimaryAdj(
            hue: clamp(weightedAvg { $0.params.primGreen.hue }, -100...100),
            sat: clamp(weightedAvg { $0.params.primGreen.sat }, -100...100)
        )
        solved.primBlue = PrimaryAdj(
            hue: clamp(weightedAvg { $0.params.primBlue.hue }, -100...100),
            sat: clamp(weightedAvg { $0.params.primBlue.sat }, -100...100)
        )

        solved.lumaCurve = interpolateCurve(chosen: chosen, weights: weights) { $0.params.lumaCurve }
        if chosen.contains(where: { !$0.exemplar.params.curve.isIdentity }) {
            solved.curve = interpolateCurve(chosen: chosen, weights: weights) { $0.params.curve }
        }

        applyDiscreteStyleVotes(chosen: chosen, weights: weights, into: &solved, base: base)
        applyAdaptiveRawDenoise(into: &solved, exif: exif, exemplarAIDenoise: weightedAvg { $0.params.aiDenoise })

        return (solved, maxSim, chosen.prefix(3).map { $0.exemplar.fileName })
    }

    private static func applyDiscreteStyleVotes(
        chosen: [(exemplar: PersonalStyleExemplar, sim: Double)],
        weights: [Double],
        into solved: inout EditParams,
        base: EditParams
    ) {
        var filmVotes: [FilmPrintPreset: Double] = [:]
        var monoVote = 0.0
        var openDRTVote = 0.0
        for (i, item) in chosen.enumerated() {
            filmVotes[item.exemplar.params.filmPrintPreset, default: 0] += weights[i]
            if item.exemplar.params.mono { monoVote += weights[i] }
            if item.exemplar.params.colorScience == .sceneOpenDRT { openDRTVote += weights[i] }
        }
        if let topFilm = filmVotes.max(by: { $0.value < $1.value }), topFilm.key != .none, topFilm.value >= 0.48 {
            solved.filmPrintPreset = topFilm.key
            var strengthAcc = 0.0
            for (i, item) in chosen.enumerated() where item.exemplar.params.filmPrintPreset == topFilm.key {
                strengthAcc += weights[i] * item.exemplar.params.filmPrintStrength
            }
            solved.filmPrintStrength = clamp(strengthAcc / max(topFilm.value, 0.01), 0...1.5)
        }
        if monoVote >= 0.60 {
            solved.mono = true
        }
        if openDRTVote >= 0.55 {
            solved.colorScience = .sceneOpenDRT
        }
    }

    private static func applyAdaptiveRawDenoise(
        into solved: inout EditParams,
        exif: PhotoEXIFHints?,
        exemplarAIDenoise: Double
    ) {
        var targetAIDenoise = exemplarAIDenoise
        if let exif, exif.isRAW, let iso = exif.iso, iso >= 3200 {
            let isoFloor = clamp(25.0 + log2(Double(iso) / 3200.0) * 14.0, 25...50)
            targetAIDenoise = max(targetAIDenoise, isoFloor)
        }
        if targetAIDenoise > 1 {
            solved.aiDenoise = clamp(targetAIDenoise, 0...100)
            if solved.aiDenoiseDetail <= 0 { solved.aiDenoiseDetail = 55 }
        }
    }

    // MARK: - 内部数学工具

    static func loadFastPreviewCI(for url: URL, maxPixelSize: Int) -> CIImage? {
        if let cg = FastCullPreviewEngine.extractFastPreview(for: url, maxPixelSize: maxPixelSize) {
            return CIImage(cgImage: cg)
        }
        guard let decoded = Engine.decode(url) else { return nil }
        let maxEdge = max(decoded.extent.width, decoded.extent.height)
        if maxEdge > CGFloat(maxPixelSize), maxEdge > 1 {
            let scale = CGFloat(maxPixelSize) / maxEdge
            return decoded.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        return decoded
    }

    private static func extractFeaturePrintFloats(_ fp: VNFeaturePrintObservation) -> [Float] {
        guard fp.elementType == .float, fp.elementCount > 0 else { return [] }
        let count = fp.elementCount
        return fp.data.withUnsafeBytes { raw in
            let ptr = raw.bindMemory(to: Float.self)
            guard ptr.count >= count else { return [] }
            return Array(ptr.prefix(count))
        }
    }

    private static func compressFeaturePrint(_ floats: [Float], dims: Int) -> [Int8] {
        let count = floats.count
        guard count >= dims, dims > 0 else { return [] }
        var pooled = [Double](repeating: 0, count: dims)
        let step = Double(count) / Double(dims)
        for d in 0..<dims {
            let start = Int(Double(d) * step)
            let end = max(start + 1, min(count, Int(Double(d + 1) * step)))
            var s = 0.0
            for k in start..<end { s += Double(floats[k]) }
            pooled[d] = s / Double(end - start)
        }
        return normalizeQuantizeInt8(pooled)
    }

    private static func projectFeaturePrintRademacher(_ floats: [Float], dims: Int) -> [Int8] {
        let count = floats.count
        guard count > 0, dims > 0 else { return [] }
        var proj = [Double](repeating: 0, count: dims)
        for d in 0..<dims {
            var acc = 0.0
            let rowSalt = UInt64(d &+ 1) &* 0x9e3779b97f4a7c15
            for k in 0..<count {
                var h = rowSalt ^ (UInt64(k &+ 1) &* 0xbf58476d1ce4e5b9)
                h = (h ^ (h >> 27)) &* 0x94d049bb133111eb
                let sign: Double = (h & 1) == 0 ? 1.0 : -1.0
                acc += Double(floats[k]) * sign
            }
            proj[d] = acc / sqrt(Double(count))
        }
        return normalizeQuantizeInt8(proj)
    }

    private static func normalizeQuantizeInt8(_ vec: [Double]) -> [Int8] {
        let norm = sqrt(vec.reduce(0) { $0 + $1 * $1 })
        guard norm > 1e-8 else { return [] }
        return vec.map { v in
            let scaled = (v / norm) * 127.0
            return Int8(min(127, max(-127, Int(scaled.rounded()))))
        }
    }

    private static func averageGrade(
        chosen: [(exemplar: PersonalStyleExemplar, sim: Double)],
        weights: [Double],
        extract: (PersonalStyleExemplar) -> ColorGrade
    ) -> ColorGrade {
        var sx = 0.0, sy = 0.0, lum = 0.0
        for (i, item) in chosen.enumerated() {
            let g = extract(item.exemplar)
            let rad = g.hue * .pi / 180.0
            sx += weights[i] * g.sat * cos(rad)
            sy += weights[i] * g.sat * sin(rad)
            lum += weights[i] * g.lum
        }
        let sat = clamp(hypot(sx, sy), 0...100)
        let hue = sat < 0.5 ? 0 : wrappedDegrees(atan2(sy, sx) * 180.0 / .pi)
        var out = ColorGrade(hue: hue, sat: sat)
        out.lum = clamp(lum, -100...100)
        return out
    }

    private static func evalCurve(_ curve: ToneCurve, at x: Double) -> Double {
        let pts = curve.points
        guard !pts.isEmpty else { return x }
        if x <= pts[0][0] { return pts[0][1] }
        if x >= pts[pts.count - 1][0] { return pts[pts.count - 1][1] }
        for i in 0..<(pts.count - 1) {
            let x0 = pts[i][0], y0 = pts[i][1]
            let x1 = pts[i + 1][0], y1 = pts[i + 1][1]
            if x >= x0 && x <= x1 {
                let t = (x - x0) / max(x1 - x0, 1e-6)
                return y0 + (y1 - y0) * t
            }
        }
        return x
    }

    private static func interpolateCurve(
        chosen: [(exemplar: PersonalStyleExemplar, sim: Double)],
        weights: [Double],
        extract: (PersonalStyleExemplar) -> ToneCurve
    ) -> ToneCurve {
        let xs = [0.0, 0.25, 0.5, 0.75, 1.0]
        var pts: [[Double]] = []
        var prevY = 0.0
        for x in xs {
            var y = 0.0
            for (i, item) in chosen.enumerated() {
                y += weights[i] * evalCurve(extract(item.exemplar), at: x)
            }
            let clampedY = clamp(max(prevY, y), 0...1)
            pts.append([x, clampedY])
            prevY = clampedY
        }
        return ToneCurve(points: pts)
    }

    private static func blendStyleParams(from base: EditParams, to target: EditParams, strength: Double) -> EditParams {
        let a = clamp(strength, 0...1.5)
        if abs(a) < 1e-6 { return base }
        if abs(a - 1.0) < 1e-6 { return target }
        func lerp(_ b: Double, _ t: Double, _ rng: ClosedRange<Double>) -> Double {
            clamp(b + (t - b) * a, rng)
        }
        var out = ColorMatchEngine.blend(from: base, to: target, strength: a)
        out.clarity = lerp(base.clarity, target.clarity, -100...100)
        out.texture = lerp(base.texture, target.texture, -100...100)
        out.dehaze = lerp(base.dehaze, target.dehaze, -100...100)
        out.vignette = lerp(base.vignette, target.vignette, -100...100)
        out.aiDenoise = lerp(base.aiDenoise, target.aiDenoise, 0...100)
        if out.aiDenoise > 0 && out.aiDenoiseDetail <= 0 { out.aiDenoiseDetail = 55 }
        out.calibShadowTint = lerp(base.calibShadowTint, target.calibShadowTint, -100...100)
        out.primRed = PrimaryAdj(hue: lerp(base.primRed.hue, target.primRed.hue, -100...100),
                                 sat: lerp(base.primRed.sat, target.primRed.sat, -100...100))
        out.primGreen = PrimaryAdj(hue: lerp(base.primGreen.hue, target.primGreen.hue, -100...100),
                                   sat: lerp(base.primGreen.sat, target.primGreen.sat, -100...100))
        out.primBlue = PrimaryAdj(hue: lerp(base.primBlue.hue, target.primBlue.hue, -100...100),
                                  sat: lerp(base.primBlue.sat, target.primBlue.sat, -100...100))
        out.filmPrintPreset = a >= 0.35 ? target.filmPrintPreset : base.filmPrintPreset
        out.filmPrintStrength = lerp(base.filmPrintStrength, target.filmPrintStrength, 0...1.5)
        out.mono = a >= 0.5 ? target.mono : base.mono
        out.colorScience = a >= 0.5 ? target.colorScience : base.colorScience

        // 若目标 RGB 曲线非恒等，也做单调混合
        if !target.curve.isIdentity || !base.curve.isIdentity {
            let xs = [0.0, 0.25, 0.5, 0.75, 1.0]
            var pts: [[Double]] = []
            var prevY = 0.0
            for x in xs {
                let by = evalCurve(base.curve, at: x)
                let ty = evalCurve(target.curve, at: x)
                let y = clamp(max(prevY, by + (ty - by) * a), 0...1)
                pts.append([x, y])
                prevY = y
            }
            out.curve = ToneCurve(points: pts)
        }
        return out
    }

    private static func srgbToOKLab(r: Double, g: Double, b: Double) -> (L: Double, a: Double, b: Double) {
        func lin(_ c: Double) -> Double {
            c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let lr = lin(r), lg = lin(g), lb = lin(b)
        let l = 0.4122214708 * lr + 0.5363325363 * lg + 0.0514459929 * lb
        let m = 0.2119034982 * lr + 0.6806995451 * lg + 0.1073969566 * lb
        let s = 0.0883024619 * lr + 0.2817188376 * lg + 0.6299787005 * lb
        let l_ = cbrt(max(l, 0))
        let m_ = cbrt(max(m, 0))
        let s_ = cbrt(max(s, 0))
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

    private static func clamp(_ v: Double, _ r: ClosedRange<Double>) -> Double {
        min(max(v, r.lowerBound), r.upperBound)
    }
}
