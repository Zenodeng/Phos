import Foundation
import CoreImage
import Accelerate

/// 个人风格引擎所使用的推理架构层级。
enum PersonalStyleModelKind: String, Codable, Equatable, Sendable {
    case knnAnchored = "knn_anchored"
    case ridgeResidual = "ridge_residual"
    case mlpResidual = "mlp_residual"

    var badgeLabel: String {
        switch self {
        case .knnAnchored: return "样片匹配 k-NN"
        case .ridgeResidual: return "岭回归 Ridge"
        case .mlpResidual: return "神经网络 MLP"
        }
    }

    var shortTag: String {
        switch self {
        case .knnAnchored: return "k-NN"
        case .ridgeResidual: return "Ridge"
        case .mlpResidual: return "MLP"
        }
    }
}

/// 个人风格档案在留出验证集上的量化训练报告。
struct PersonalStyleTrainingMetrics: Codable, Equatable, Sendable {
    var engineKind: PersonalStyleModelKind
    var trainCount: Int
    var valCount: Int
    var valExposureMAE: Double
    var valTempMAE: Double
    var valToneMAE: Double
    var valWeightedLoss: Double
    var knnBaselineLoss: Double
    var trainElapsedMs: Double
    var maturityLabel: String

    static func maturity(forSampleCount n: Int) -> String {
        if n < 10 { return "初阶" }
        if n < 50 { return "进阶" }
        return "成熟"
    }
}

/// 样片库的目标观感锚点（从已修样片中位数统计得出，抗离群）。
struct PhotometricAnchor: Codable, Equatable, Sendable {
    var targetMedianLuma: Double
    var targetMeanA: Double
    var targetMeanB: Double
    var targetSkinLuma: Double?

    static func build(from exemplars: [PersonalStyleExemplar]) -> PhotometricAnchor {
        guard !exemplars.isEmpty else {
            return PhotometricAnchor(targetMedianLuma: 0.45, targetMeanA: 0, targetMeanB: 0, targetSkinLuma: nil)
        }
        let lumas = exemplars.map { $0.targetSummary.targetMedianLuma }.sorted()
        let aVals = exemplars.map { $0.targetSummary.targetMeanA }.sorted()
        let bVals = exemplars.map { $0.targetSummary.targetMeanB }.sorted()
        let skinLumas = exemplars.compactMap { $0.targetSummary.targetSkinLuma }.sorted()
        return PhotometricAnchor(
            targetMedianLuma: median(lumas) ?? 0.45,
            targetMeanA: median(aVals) ?? 0,
            targetMeanB: median(bVals) ?? 0,
            targetSkinLuma: median(skinLumas)
        )
    }

    private static func median(_ sorted: [Double]) -> Double? {
        guard !sorted.isEmpty else { return nil }
        let m = sorted.count / 2
        if sorted.count % 2 == 1 { return sorted[m] }
        return 0.5 * (sorted[m - 1] + sorted[m])
    }
}

/// 可插拔通用审美底座接口：Phase 2A 默认走物理测光锚定，Phase 2B 可无缝替换为 Core ML `AestheticBase`。
protocol BaseAestheticPredicting: Sendable {
    var predictorID: String { get }
    func predictBase(feature: PhotoStyleFeature, anchor: PhotometricAnchor) -> EditParams
}

/// Phase 2A 默认底座预测器：按人脸 ROI 优先 + 全图对数测光与 OKLab 色温锚定给出稳健基准参数。
struct PhotometricAnchorBasePredictor: BaseAestheticPredicting {
    let predictorID = "photometric-anchor-v1"

    func predictBase(feature: PhotoStyleFeature, anchor: PhotometricAnchor) -> EditParams {
        var out = EditParams()

        let srcP50 = feature.quantiles.count >= 3 ? feature.quantiles[2] : 0.45
        let effectiveSrcLuma: Double = {
            if feature.faceCount > 0, feature.faceROILab.count == 3, feature.faceAreaRatio >= 0.004 {
                // 逆光人脸场景下按 55% 权重参考人脸 ROI 亮度，避免只看白墙导致欠曝
                return 0.45 * srcP50 + 0.55 * feature.faceROILab[0]
            }
            return srcP50
        }()
        let tgtLuma: Double = {
            if feature.faceCount > 0, let skinTgt = anchor.targetSkinLuma {
                return 0.5 * anchor.targetMedianLuma + 0.5 * skinTgt
            }
            return anchor.targetMedianLuma
        }()

        let srcLin = pow(min(max(effectiveSrcLuma, 0.03), 0.98), 2.2)
        let tgtLin = pow(min(max(tgtLuma, 0.05), 0.95), 2.2)
        let ev = log2(tgtLin / srcLin) * 0.65
        out.exposure = min(max(ev, -2.0), 2.0)

        if feature.meanLab.count == 3 {
            let dB = anchor.targetMeanB - feature.meanLab[2]
            let dA = anchor.targetMeanA - feature.meanLab[1]
            out.temperature = min(max(dB * 140.0, -35.0), 35.0)
            out.tint = min(max(-dA * 140.0, -35.0), 35.0)
        }
        return out
    }
}

/// 持久化于档案 JSON 中的纯 Swift 本地个人风格神经模型（Float16 紧凑序列化，约 100 KB）。
struct PersonalStyleNeuralModel: Codable, Equatable, Sendable {
    var version: Int = 2
    var kind: PersonalStyleModelKind
    var basePredictorID: String
    var featureDim: Int
    var targetDim: Int
    var hiddenDim: Int

    var anchorTargetLuma: Double
    var anchorTargetA: Double
    var anchorTargetB: Double
    var anchorTargetSkinLuma: Double?

    var featureMean: [Float]
    var featureStd: [Float]
    var distMean: Float
    var distStd: Float
    var ridgeLambda: Double
    var targetMean: [Float]

    var wSkipF16: Data
    var w1F16: Data?
    var b1F16: Data?
    var w2F16: Data?
    var b2F16: Data?

    var anchor: PhotometricAnchor {
        PhotometricAnchor(
            targetMedianLuma: anchorTargetLuma,
            targetMeanA: anchorTargetA,
            targetMeanB: anchorTargetB,
            targetSkinLuma: anchorTargetSkinLuma
        )
    }
}

/// 58 维连续可编辑 `EditParams` 编解码器（覆盖影调、白平衡、曲线、三轮分级、8 色区 HSL 与质感效果）。
enum PersonalStyleParamCodec {
    static let targetDimension = 58

    /// 各维度在 Huber 损失与 MAE 评估中的感知权重（曝光/白平衡最高，其次核心影调与曲线）。
    static let lossWeights: [Float] = {
        var w = [Float](repeating: 1.0, count: targetDimension)
        w[0] = 2.2; w[1] = 2.0; w[2] = 1.8 // exposure, temperature, tint
        for i in [3, 6, 7, 8, 9, 13, 14] { w[i] = 1.5 } // contrast, hl, sh, whites, blacks, vibrance, sat
        for i in 20...24 { w[i] = 1.5 } // lumaCurve 5 控制点
        return w
    }()

    static func encode(_ p: EditParams) -> [Float] {
        var v = [Float](repeating: 0, count: targetDimension)
        v[0] = Float(p.exposure / 2.5)
        v[1] = Float(p.temperature / 60.0)
        v[2] = Float(p.tint / 60.0)
        v[3] = Float(p.contrast / 60.0)
        v[4] = Float(p.contrastPivot / 50.0)
        v[5] = Float(p.highlightRolloff / 100.0)
        v[6] = Float(p.highlights / 100.0)
        v[7] = Float(p.shadows / 100.0)
        v[8] = Float(p.whites / 100.0)
        v[9] = Float(p.blacks / 100.0)
        v[10] = Float(p.clarity / 100.0)
        v[11] = Float(p.texture / 100.0)
        v[12] = Float(p.dehaze / 100.0)
        v[13] = Float(p.vibrance / 100.0)
        v[14] = Float(p.saturation / 100.0)
        v[15] = Float(p.grain / 100.0)
        v[16] = Float(p.halation / 100.0)
        v[17] = Float(p.vignette / 100.0)
        v[18] = Float((p.gradeBlend - 50.0) / 50.0)
        v[19] = Float(p.gradeBalance / 100.0)

        let xs = [0.0, 0.25, 0.5, 0.75, 1.0]
        for (i, x) in xs.enumerated() {
            v[20 + i] = Float((p.lumaCurve.value(at: x) - x) / 0.35)
        }

        let grades = [p.gradeShadow, p.gradeMid, p.gradeHigh]
        for (gIdx, g) in grades.enumerated() {
            let rad = g.hue * .pi / 180.0
            let base = 25 + gIdx * 3
            v[base] = Float((g.sat * cos(rad)) / 100.0)
            v[base + 1] = Float((g.sat * sin(rad)) / 100.0)
            v[base + 2] = Float(g.lum / 100.0)
        }

        for b in 0..<8 {
            let band = p.hsl[b]
            let base = 34 + b * 3
            v[base] = Float(band.hue / 60.0)
            v[base + 1] = Float(band.sat / 100.0)
            v[base + 2] = Float(band.lum / 100.0)
        }
        return v
    }

    static func decode(_ v: [Float], onto base: EditParams) -> EditParams {
        guard v.count >= targetDimension else { return base }
        func d(_ i: Int) -> Double {
            let f = Double(v[i])
            return f.isFinite ? f : 0
        }
        func clamp(_ x: Double, _ r: ClosedRange<Double>) -> Double {
            min(max(x, r.lowerBound), r.upperBound)
        }

        var out = base
        out.exposure = clamp(d(0) * 2.5, -3.0...3.0)
        out.temperature = clamp(d(1) * 60.0, -90...90)
        out.tint = clamp(d(2) * 60.0, -90...90)
        out.contrast = clamp(d(3) * 60.0, -90...90)
        out.contrastPivot = clamp(d(4) * 50.0, -50...50)
        out.highlightRolloff = clamp(d(5) * 100.0, 0...100)
        out.highlights = clamp(d(6) * 100.0, -100...100)
        out.shadows = clamp(d(7) * 100.0, -100...100)
        out.whites = clamp(d(8) * 100.0, -100...100)
        out.blacks = clamp(d(9) * 100.0, -100...100)
        out.clarity = clamp(d(10) * 100.0, -100...100)
        out.texture = clamp(d(11) * 100.0, -100...100)
        out.dehaze = clamp(d(12) * 100.0, -100...100)
        out.vibrance = clamp(d(13) * 100.0, -100...100)
        out.saturation = clamp(d(14) * 100.0, -100...100)
        out.grain = clamp(d(15) * 100.0, 0...100)
        out.halation = clamp(d(16) * 100.0, 0...100)
        out.vignette = clamp(d(17) * 100.0, -100...100)
        out.gradeBlend = clamp(50.0 + d(18) * 50.0, 0...100)
        out.gradeBalance = clamp(d(19) * 100.0, -100...100)

        let xs = [0.0, 0.25, 0.5, 0.75, 1.0]
        var pts: [[Double]] = []
        var prevY = 0.0
        for (i, x) in xs.enumerated() {
            let yRaw = x + d(20 + i) * 0.35
            let y = clamp(max(prevY, yRaw), 0...1)
            pts.append([x, y])
            prevY = y
        }
        out.lumaCurve = ToneCurve(points: pts)

        func decodeGrade(_ baseIdx: Int) -> ColorGrade {
            let gx = d(baseIdx) * 100.0
            let gy = d(baseIdx + 1) * 100.0
            let sat = clamp(hypot(gx, gy), 0...100)
            var hue = 0.0
            if sat >= 0.5 {
                let rawDeg = atan2(gy, gx) * 180.0 / .pi
                let wrapped = rawDeg.truncatingRemainder(dividingBy: 360.0)
                hue = wrapped < 0 ? wrapped + 360.0 : wrapped
            }
            var g = ColorGrade(hue: hue, sat: sat)
            g.lum = clamp(d(baseIdx + 2) * 100.0, -100...100)
            return g
        }
        out.gradeShadow = decodeGrade(25)
        out.gradeMid = decodeGrade(28)
        out.gradeHigh = decodeGrade(31)

        var hsl = out.hsl
        for b in 0..<8 {
            let idx = 34 + b * 3
            hsl[b].hue = clamp(d(idx) * 60.0, -60...60)
            hsl[b].sat = clamp(d(idx + 1) * 100.0, -100...100)
            hsl[b].lum = clamp(d(idx + 2) * 100.0, -100...100)
        }
        out.hsl = hsl
        return out
    }
}

/// 将 `PhotoStyleFeature`（兼容 v1 旧格式、v2 203 维格式与 v3 融合底座语义嵌入的 331 维格式）编码为固定长度特征向量。
enum PersonalStyleFeatureVectorizer {
    static let legacyFeatureDimension = 203
    static let aestheticEmbeddingDimension = 128
    static let featureDimension = legacyFeatureDimension + aestheticEmbeddingDimension
    private static let sceneOrder = ["portrait", "landscape", "night", "snow", "food", "document", "other"]

    /// 将通用审美底座 256 维浮点语义嵌入确定性 Rademacher 随机投影并 L2 归一化为 `dims` 维。
    static func projectAestheticEmbedding(_ emb: [Float], dims: Int = aestheticEmbeddingDimension) -> [Float] {
        guard dims > 0 else { return [] }
        guard !emb.isEmpty else { return Array(repeating: 0, count: dims) }
        var proj = [Double](repeating: 0, count: dims)
        let invSqrt = 1.0 / sqrt(Double(emb.count))
        for d in 0..<dims {
            var acc = 0.0
            let rowSalt = UInt64(d &+ 17) &* 0x9e3779b97f4a7c15
            for k in 0..<emb.count {
                let val = emb[k]
                guard val.isFinite else { continue }
                var h = rowSalt ^ (UInt64(k &+ 1) &* 0xbf58476d1ce4e5b9)
                h = (h ^ (h >> 27)) &* 0x94d049bb133111eb
                let sign: Double = (h & 1) == 0 ? 1.0 : -1.0
                acc += Double(val) * sign
            }
            proj[d] = acc * invSqrt
        }
        let normSq = proj.reduce(0.0) { $0 + $1 * $1 }
        let norm = sqrt(normSq)
        guard norm > 1e-8 else { return Array(repeating: 0, count: dims) }
        let invNorm = 1.0 / norm
        return proj.map { Float($0 * invNorm) }
    }

    static func vectorize(_ f: PhotoStyleFeature, targetDim: Int = featureDimension) -> [Float] {
        var out: [Float] = []
        out.reserveCapacity(max(targetDim, legacyFeatureDimension))

        // 1) 直方图 12 + 分位 5 + 全局/阴影/高光 OKLab 9 + 彩度/肤色占比 2 + 肤色 OKLab 3 = 31 维
        appendPadded(&out, f.lumaBins, count: 12, fallback: 1.0 / 12.0)
        appendPadded(&out, f.quantiles, count: 5, fallback: 0.45)
        let meanLab = f.meanLab.count == 3 ? f.meanLab : [0.45, 0, 0]
        appendPadded(&out, meanLab, count: 3, fallback: 0)
        appendPadded(&out, f.shadowLab, count: 3, fallback: meanLab[0])
        appendPadded(&out, f.highLab, count: 3, fallback: meanLab[0])
        out.append(safeFloat(f.meanChroma))
        out.append(safeFloat(f.skinShare))
        let skinLab = f.skinLab.count == 3 ? f.skinLab : meanLab
        appendPadded(&out, skinLab, count: 3, fallback: 0)

        // 2) 3×3 空间网格 OKLab = 27 维（v1 旧档案用 meanLab 填充 9 格）
        if f.spatialGridLab.count == 27 {
            for v in f.spatialGridLab { out.append(safeFloat(v)) }
        } else {
            for _ in 0..<9 {
                out.append(safeFloat(meanLab[0]))
                out.append(safeFloat(meanLab[1]))
                out.append(safeFloat(meanLab[2]))
            }
        }

        // 3) 人脸 ROI 与光比中心四周差 = 7 维
        let faceLab = f.faceROILab.count == 3 ? f.faceROILab : skinLab
        appendPadded(&out, faceLab, count: 3, fallback: 0)
        out.append(safeFloat(min(max(f.faceAreaRatio, 0), 1)))
        out.append(safeFloat(min(Double(max(f.faceCount, 0)), 5.0) / 5.0))
        out.append(f.faceCount > 0 ? 1.0 : 0.0)
        out.append(safeFloat(min(max(f.centerBorderLumaDiff, -1.0), 1.0)))

        // 4) 场景 One-Hot = 7 维
        for key in sceneOrder {
            out.append(f.sceneRaw == key ? 1.0 : 0.0)
        }

        // 5) EXIF 光照/格式先验 = 3 维
        out.append(safeFloat(min(max(f.logISO / 6.0, -1.0), 2.0)))
        out.append(safeFloat(min(max(f.focalLengthLog / 3.0, -1.0), 2.0)))
        out.append(f.isRAW ? 1.0 : 0.0)

        // 6) 128 维视觉嵌入（v1 旧档案无缝扩展 64 维）
        if f.denseEmbedding.count == 128 {
            for q in f.denseEmbedding { out.append(Float(q) / 127.0) }
        } else if !f.visualEmbedding.isEmpty {
            let src = f.visualEmbedding
            for i in 0..<128 {
                let q = src[i % src.count]
                out.append(Float(q) / 127.0)
            }
        } else {
            for _ in 0..<128 { out.append(0) }
        }

        if out.count < legacyFeatureDimension {
            out.append(contentsOf: repeatElement(0, count: legacyFeatureDimension - out.count))
        } else if out.count > legacyFeatureDimension {
            out = Array(out.prefix(legacyFeatureDimension))
        }

        if targetDim <= legacyFeatureDimension {
            if out.count < targetDim {
                out.append(contentsOf: repeatElement(0, count: max(0, targetDim - out.count)))
            } else if out.count > targetDim {
                out = Array(out.prefix(max(0, targetDim)))
            }
            return out
        }

        let extraDims = targetDim - legacyFeatureDimension
        out.append(contentsOf: projectAestheticEmbedding(f.baseAestheticEmbedding ?? [], dims: extraDims))

        if out.count != targetDim {
            if out.count < targetDim {
                out.append(contentsOf: repeatElement(0, count: targetDim - out.count))
            } else {
                out = Array(out.prefix(targetDim))
            }
        }
        return out
    }

    private static func safeFloat(_ v: Double) -> Float {
        v.isFinite ? Float(v) : 0
    }

    private static func appendPadded(_ dst: inout [Float], _ src: [Double], count: Int, fallback: Double) {
        for i in 0..<count {
            let val = i < src.count ? src[i] : fallback
            dst.append(val.isFinite ? Float(val) : Float(fallback))
        }
    }
}

/// 内部线性代数、Float16 打包、确定性随机数与损失工具（基于 Apple `Accelerate` vDSP）。
enum PersonalStyleMath {

    struct SplitMix64: RandomNumberGenerator {
        private var state: UInt64
        init(seed: UInt64) { self.state = seed == 0 ? 0x9e3779b97f4a7c15 : seed }
        mutating func next() -> UInt64 {
            state &+= 0x9e3779b97f4a7c15
            var z = state
            z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
            z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
            return z ^ (z >> 31)
        }
        mutating func nextUniform() -> Float {
            Float(next() & 0xFFFFFF) / Float(0x1000000)
        }
        mutating func nextNormal() -> Float {
            let u1 = max(nextUniform(), 1e-6)
            let u2 = nextUniform()
            return sqrt(-2.0 * log(u1)) * cos(2.0 * Float.pi * u2)
        }
    }

    static func packF16(_ values: [Float]) -> Data {
        var halfs = [Float16](repeating: 0, count: values.count)
        for i in 0..<values.count {
            let v = values[i]
            let safe = v.isFinite ? min(max(v, -65000.0), 65000.0) : 0.0
            halfs[i] = Float16(safe)
        }
        return halfs.withUnsafeBytes { Data($0) }
    }

    static func unpackF16(_ data: Data, expectedCount: Int) -> [Float] {
        var out = [Float](repeating: 0, count: expectedCount)
        let copyCount = min(expectedCount, data.count / MemoryLayout<Float16>.stride)
        data.withUnsafeBytes { raw in
            let ptr = raw.bindMemory(to: Float16.self)
            for i in 0..<copyCount {
                let v = Float(ptr[i])
                out[i] = v.isFinite ? v : 0
            }
        }
        return out
    }

    /// 计算 `C[m × n] = A[m × k] * B[k × n]`（行主序，Accelerate `vDSP_mmul`）。
    static func matmul(_ a: [Float], _ b: [Float], m: Int, n: Int, k: Int, into c: inout [Float]) {
        guard m > 0, n > 0, k > 0 else { return }
        if c.count != m * n { c = [Float](repeating: 0, count: m * n) }
        a.withUnsafeBufferPointer { ap in
            b.withUnsafeBufferPointer { bp in
                c.withUnsafeMutableBufferPointer { cp in
                    vDSP_mmul(
                        ap.baseAddress!, 1,
                        bp.baseAddress!, 1,
                        cp.baseAddress!, 1,
                        vDSP_Length(m),
                        vDSP_Length(n),
                        vDSP_Length(k)
                    )
                }
            }
        }
    }

    static func transpose(_ a: [Float], rows: Int, cols: Int) -> [Float] {
        guard rows > 0, cols > 0 else { return [] }
        var out = [Float](repeating: 0, count: rows * cols)
        a.withUnsafeBufferPointer { ap in
            out.withUnsafeMutableBufferPointer { op in
                vDSP_mtrans(ap.baseAddress!, 1, op.baseAddress!, 1, vDSP_Length(cols), vDSP_Length(rows))
            }
        }
        return out
    }

    /// 双精度 Cholesky 求解对称正定多右端线性方程组 `A * X = B`，其中 `A` 为 `n × n`，`B` 为 `n × rhs`。
    static func solveSPD(matrix: [Double], rhs: [Double], n: Int, cols: Int) -> [Double]? {
        guard n > 0, cols > 0, matrix.count == n * n, rhs.count == n * cols else { return nil }
        var l = [Double](repeating: 0, count: n * n)
        for i in 0..<n {
            for j in 0...i {
                var sum = matrix[i * n + j]
                for k in 0..<j {
                    sum -= l[i * n + k] * l[j * n + k]
                }
                if i == j {
                    if sum <= 1e-12 { return nil }
                    l[i * n + j] = sqrt(sum)
                } else {
                    l[i * n + j] = sum / l[j * n + j]
                }
            }
        }

        // 前代：L * Y = B，然后回代：L^T * X = Y
        var x = rhs
        for c in 0..<cols {
            for i in 0..<n {
                var s = x[i * cols + c]
                for k in 0..<i { s -= l[i * n + k] * x[k * cols + c] }
                x[i * cols + c] = s / l[i * n + i]
            }
            for i in stride(from: n - 1, through: 0, by: -1) {
                var s = x[i * cols + c]
                for k in (i + 1)..<n { s -= l[k * n + i] * x[k * cols + c] }
                x[i * cols + c] = s / l[i * n + i]
            }
        }
        return x
    }

    static func gelu(_ x: Float) -> Float {
        let c: Float = 0.7978845608028654 // sqrt(2 / pi)
        let inner = min(max(c * (x + 0.044715 * x * x * x), -15), 15)
        return 0.5 * x * (1.0 + tanhf(inner))
    }

    static func geluGrad(_ x: Float) -> Float {
        let c: Float = 0.7978845608028654
        let u = min(max(c * (x + 0.044715 * x * x * x), -15), 15)
        let th = tanhf(u)
        let sech2 = 1.0 - th * th
        let du = c * (1.0 + 3.0 * 0.044715 * x * x)
        return 0.5 * (1.0 + th) + 0.5 * x * sech2 * du
    }

    static func weightedHuberLoss(pred: [Float], target: [Float], weights: [Float], count n: Int, dim t: Int, delta: Float = 0.35) -> Double {
        guard n > 0, t > 0 else { return 0 }
        var total = 0.0
        for i in 0..<n {
            let row = i * t
            for j in 0..<t {
                let diff = abs(pred[row + j] - target[row + j])
                let huber = diff <= delta
                    ? (0.5 * diff * diff / delta)
                    : (diff - 0.5 * delta)
                total += Double(huber * weights[j])
            }
        }
        return total / Double(n * t)
    }
}

/// 纯 Swift `Accelerate` 个人风格残差神经网络训练与推理引擎（零 AppKit 依赖）。
enum PersonalStyleNeuralTrainer {
    static let defaultHiddenDim = 96
    static let ridgeThreshold = 10
    static let mlpThreshold = 50
    private static let huberDelta: Float = 0.35

    struct PredictionResult: Sendable {
        var params: EditParams
        var confidenceGate: Double
        var engineKind: PersonalStyleModelKind
    }

    /// 根据样片库自动选择 `k-NN (<10)`、`双对偶岭回归 (10..<50)` 或 `2层残差 MLP (>=50)` 进行本地训练。
    static func resolvedBasePredictor(forID predictorID: String) -> any BaseAestheticPredicting {
        if predictorID == "coreml-aesthetic-base-v1" {
            return CoreMLAestheticBasePredictor()
        }
        return PhotometricAnchorBasePredictor()
    }

    static func train(
        exemplars: [PersonalStyleExemplar],
        basePredictor: (any BaseAestheticPredicting)? = nil
    ) -> (model: PersonalStyleNeuralModel?, metrics: PersonalStyleTrainingMetrics) {
        let resolvedPredictor: any BaseAestheticPredicting = basePredictor ?? {
            let coreMLCount = exemplars.filter { $0.feature.baseAestheticParams != nil }.count
            if coreMLCount > exemplars.count / 2 && coreMLCount > 0 {
                return CoreMLAestheticBasePredictor()
            }
            return PhotometricAnchorBasePredictor()
        }()
        let t0 = CFAbsoluteTimeGetCurrent()
        let anchor = PhotometricAnchor.build(from: exemplars)
        let n = exemplars.count
        let maturity = PersonalStyleTrainingMetrics.maturity(forSampleCount: n)

        guard n >= ridgeThreshold else {
            let elapsed = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
            let metrics = PersonalStyleTrainingMetrics(
                engineKind: .knnAnchored,
                trainCount: n,
                valCount: 0,
                valExposureMAE: 0,
                valTempMAE: 0,
                valToneMAE: 0,
                valWeightedLoss: 0,
                knnBaselineLoss: 0,
                trainElapsedMs: elapsed,
                maturityLabel: maturity
            )
            return (nil, metrics)
        }

        // 1) 提取特征矩阵 X 与残差目标 Y（target - basePredictor(x)）
        let aestheticEmbCount = exemplars.filter { ($0.feature.baseAestheticEmbedding?.count ?? 0) >= 64 }.count
        let useAestheticEmbedding = aestheticEmbCount > exemplars.count / 2 && aestheticEmbCount > 0
        let fDim = useAestheticEmbedding
            ? PersonalStyleFeatureVectorizer.featureDimension
            : PersonalStyleFeatureVectorizer.legacyFeatureDimension
        let tDim = PersonalStyleParamCodec.targetDimension
        let xAll = exemplars.map { PersonalStyleFeatureVectorizer.vectorize($0.feature, targetDim: fDim) }
        let baseAll = exemplars.map { resolvedPredictor.predictBase(feature: $0.feature, anchor: anchor) }
        let yAll: [[Float]] = zip(exemplars, baseAll).map { ex, bp in
            let tgtV = PersonalStyleParamCodec.encode(ex.params)
            let baseV = PersonalStyleParamCodec.encode(bp)
            return zip(tgtV, baseV).map { $0 - $1 }
        }

        // 2) 按场景分层确定性切分 80/20 训练集与验证集
        let (trainIdx, valIdx) = splitTrainValidation(exemplars: exemplars)
        let knnLoss = evaluateKNNBaseline(
            exemplars: exemplars,
            trainIdx: trainIdx,
            valIdx: valIdx,
            anchor: anchor
        )

        let xTr = flattenRows(trainIdx.map { xAll[$0] }, cols: fDim)
        let yTr = flattenRows(trainIdx.map { yAll[$0] }, cols: tDim)
        let xVal = flattenRows(valIdx.map { xAll[$0] }, cols: fDim)
        let yVal = flattenRows(valIdx.map { yAll[$0] }, cols: tDim)

        // 3) 仅在训练集上统计特征标准化、分布半径与目标残差均值（严格防泄漏）
        let (xMean, xStd) = computeFeatureStats(xTr, rows: trainIdx.count, cols: fDim)
        let xTrNorm = normalizeFeatures(xTr, rows: trainIdx.count, cols: fDim, mean: xMean, std: xStd)
        let xValNorm = normalizeFeatures(xVal, rows: valIdx.count, cols: fDim, mean: xMean, std: xStd)
        let yMean = computeTargetMean(yTr, rows: trainIdx.count, cols: tDim)
        let yTrCentered = centerTargets(yTr, rows: trainIdx.count, cols: tDim, mean: yMean)

        // 4) 多目标双对偶岭回归超参搜索
        let (bestLambda, wSkipTr, ridgeValPred, ridgeValLoss) = fitDualRidgeSearch(
            xTr: xTrNorm,
            yTrCentered: yTrCentered,
            yMean: yMean,
            nTr: trainIdx.count,
            xVal: xValNorm,
            yVal: yVal,
            nVal: valIdx.count,
            fDim: fDim,
            tDim: tDim
        )

        var chosenKind: PersonalStyleModelKind = .ridgeResidual
        var bestValPred = ridgeValPred
        var bestValLoss = ridgeValLoss
        var finalModel: PersonalStyleNeuralModel

        // 5) 若样本 >= 50，在 Ridge 跳连基础上尝试训练 2 层残差 MLP，并以验证集损失作为门控
        if n >= mlpThreshold {
            if let mlpRes = fitResidualMLP(
                xTr: xTrNorm,
                yTr: yTr,
                nTr: trainIdx.count,
                xVal: xValNorm,
                yVal: yVal,
                nVal: valIdx.count,
                yMean: yMean,
                wSkipInit: wSkipTr,
                fDim: fDim,
                tDim: tDim,
                hiddenDim: defaultHiddenDim
            ), mlpRes.valLoss < ridgeValLoss * 0.995 {
                chosenKind = .mlpResidual
                bestValPred = mlpRes.valPred
                bestValLoss = mlpRes.valLoss
                let (dMean, dStd) = computeNormStats(xTrNorm, rows: trainIdx.count, cols: fDim)
                finalModel = PersonalStyleNeuralModel(
                    kind: .mlpResidual,
                    basePredictorID: resolvedPredictor.predictorID,
                    featureDim: fDim,
                    targetDim: tDim,
                    hiddenDim: defaultHiddenDim,
                    anchorTargetLuma: anchor.targetMedianLuma,
                    anchorTargetA: anchor.targetMeanA,
                    anchorTargetB: anchor.targetMeanB,
                    anchorTargetSkinLuma: anchor.targetSkinLuma,
                    featureMean: xMean,
                    featureStd: xStd,
                    distMean: dMean,
                    distStd: dStd,
                    ridgeLambda: bestLambda,
                    targetMean: yMean,
                    wSkipF16: PersonalStyleMath.packF16(mlpRes.wSkip),
                    w1F16: PersonalStyleMath.packF16(mlpRes.w1),
                    b1F16: PersonalStyleMath.packF16(mlpRes.b1),
                    w2F16: PersonalStyleMath.packF16(mlpRes.w2),
                    b2F16: PersonalStyleMath.packF16(mlpRes.b2)
                )
            } else {
                finalModel = buildFinalFullRidgeModel(
                    xAll: xAll, yAll: yAll, n: n, fDim: fDim, tDim: tDim,
                    lambda: bestLambda, anchor: anchor, basePredictorID: resolvedPredictor.predictorID
                )
            }
        } else {
            // 10..<50 样本时用全量数据 + 最优 λ 闭式重解最终部署权重，最大化样片利用率
            finalModel = buildFinalFullRidgeModel(
                xAll: xAll, yAll: yAll, n: n, fDim: fDim, tDim: tDim,
                lambda: bestLambda, anchor: anchor, basePredictorID: resolvedPredictor.predictorID
            )
        }

        // 6) 在留出验证集上统计人类可理解参数 MAE
        let (expMAE, tempMAE, toneMAE) = computeReadableValMAE(
            valPredResidual: bestValPred,
            valTargetResidual: yVal,
            nVal: valIdx.count,
            tDim: tDim
        )
        let elapsed = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        let metrics = PersonalStyleTrainingMetrics(
            engineKind: chosenKind,
            trainCount: trainIdx.count,
            valCount: valIdx.count,
            valExposureMAE: expMAE,
            valTempMAE: tempMAE,
            valToneMAE: toneMAE,
            valWeightedLoss: bestValLoss,
            knnBaselineLoss: knnLoss,
            trainElapsedMs: elapsed,
            maturityLabel: maturity
        )
        return (finalModel, metrics)
    }

    /// 使用已训练本地神经模型预测单张新照片的参数与 OOD 分布置信度门控。
    static func predict(
        model: PersonalStyleNeuralModel,
        feature: PhotoStyleFeature,
        base: EditParams,
        basePredictor: (any BaseAestheticPredicting)? = nil
    ) -> PredictionResult {
        let resolvedPredictor = basePredictor ?? resolvedBasePredictor(forID: model.basePredictorID)
        let fDim = model.featureDim
        let tDim = model.targetDim
        let rawVec = PersonalStyleFeatureVectorizer.vectorize(feature, targetDim: fDim)
        guard rawVec.count == fDim,
              model.featureMean.count == fDim,
              model.featureStd.count == fDim,
              model.targetMean.count == tDim else {
            return PredictionResult(
                params: resolvedPredictor.predictBase(feature: feature, anchor: model.anchor),
                confidenceGate: 0.5,
                engineKind: .knnAnchored
            )
        }

        var xNorm = [Float](repeating: 0, count: fDim)
        var normSq: Float = 0
        for i in 0..<fDim {
            let z = min(max((rawVec[i] - model.featureMean[i]) / max(model.featureStd[i], 1e-3), -5.0), 5.0)
            xNorm[i] = z
            normSq += z * z
        }
        let dist = sqrt(normSq)
        let excess = max(0.0, (dist - (model.distMean + 1.25 * model.distStd)) / max(model.distStd, 1.0))
        let gate = Double(min(max(expf(-0.35 * excess), 0.35), 1.0))

        // 1) 线性 Ridge 残差分量
        let wSkip = PersonalStyleMath.unpackF16(model.wSkipF16, expectedCount: fDim * tDim)
        var skipOut = [Float](repeating: 0, count: tDim)
        PersonalStyleMath.matmul(xNorm, wSkip, m: 1, n: tDim, k: fDim, into: &skipOut)

        var residual = [Float](repeating: 0, count: tDim)
        for j in 0..<tDim { residual[j] = model.targetMean[j] + skipOut[j] }

        // 2) 若为 MLP 模式，叠加非线性隐藏层残差
        if model.kind == .mlpResidual, model.hiddenDim > 0,
           let w1Data = model.w1F16, let b1Data = model.b1F16,
           let w2Data = model.w2F16, let b2Data = model.b2F16 {
            let hDim = model.hiddenDim
            let w1 = PersonalStyleMath.unpackF16(w1Data, expectedCount: fDim * hDim)
            let b1 = PersonalStyleMath.unpackF16(b1Data, expectedCount: hDim)
            let w2 = PersonalStyleMath.unpackF16(w2Data, expectedCount: hDim * tDim)
            let b2 = PersonalStyleMath.unpackF16(b2Data, expectedCount: tDim)

            var z1 = [Float](repeating: 0, count: hDim)
            PersonalStyleMath.matmul(xNorm, w1, m: 1, n: hDim, k: fDim, into: &z1)
            for h in 0..<hDim {
                z1[h] = PersonalStyleMath.gelu(z1[h] + b1[h])
            }
            var mlpOut = [Float](repeating: 0, count: tDim)
            PersonalStyleMath.matmul(z1, w2, m: 1, n: tDim, k: hDim, into: &mlpOut)
            for j in 0..<tDim {
                residual[j] += mlpOut[j] + b2[j]
            }
        }

        // 3) 将门控缩放后的残差叠加到通用底座预测之上，再保留几何/裁剪基底
        let basePred = resolvedPredictor.predictBase(feature: feature, anchor: model.anchor)
        let baseVec = PersonalStyleParamCodec.encode(basePred)
        let g = Float(gate)
        var finalVec = [Float](repeating: 0, count: tDim)
        for j in 0..<tDim {
            finalVec[j] = baseVec[j] + g * residual[j]
        }
        var decoded = PersonalStyleParamCodec.decode(finalVec, onto: base)
        decoded.whiteBalanceGains = base.whiteBalanceGains
        return PredictionResult(params: decoded, confidenceGate: gate, engineKind: model.kind)
    }

    // MARK: - 内部切分、双对偶岭回归与 2 层 MLP 训练

    private static func splitTrainValidation(exemplars: [PersonalStyleExemplar]) -> (train: [Int], val: [Int]) {
        // 按场景分组后每组每 5 张抽取 1 张进验证集，确保可复现且覆盖全题材
        var byScene: [String: [Int]] = [:]
        for (idx, ex) in exemplars.enumerated() {
            byScene[ex.sceneRaw, default: []].append(idx)
        }
        var train: [Int] = []
        var val: [Int] = []
        for scene in byScene.keys.sorted() {
            let group = byScene[scene] ?? []
            for (pos, idx) in group.enumerated() {
                if pos % 5 == 2 {
                    val.append(idx)
                } else {
                    train.append(idx)
                }
            }
        }
        if val.isEmpty && exemplars.count >= 4 {
            let pick = train.removeLast()
            val.append(pick)
        }
        train.sort()
        val.sort()
        return (train, val)
    }

    private static func evaluateKNNBaseline(
        exemplars: [PersonalStyleExemplar],
        trainIdx: [Int],
        valIdx: [Int],
        anchor: PhotometricAnchor
    ) -> Double {
        guard !trainIdx.isEmpty, !valIdx.isEmpty else { return 0 }
        let trainPool = trainIdx.map { exemplars[$0] }
        let tDim = PersonalStyleParamCodec.targetDimension
        var predRows: [Float] = []
        var tgtRows: [Float] = []
        predRows.reserveCapacity(valIdx.count * tDim)
        tgtRows.reserveCapacity(valIdx.count * tDim)

        for idx in valIdx {
            let queryEx = exemplars[idx]
            let knnParams = PersonalStyleEngine.predictAnchoredKNN(
                exemplars: trainPool,
                queryFeature: queryEx.feature,
                base: EditParams(),
                exif: PhotoEXIFHints(isRAW: queryEx.feature.isRAW),
                topK: 5
            ).params
            predRows.append(contentsOf: PersonalStyleParamCodec.encode(knnParams))
            tgtRows.append(contentsOf: PersonalStyleParamCodec.encode(queryEx.params))
        }
        return PersonalStyleMath.weightedHuberLoss(
            pred: predRows,
            target: tgtRows,
            weights: PersonalStyleParamCodec.lossWeights,
            count: valIdx.count,
            dim: tDim,
            delta: huberDelta
        )
    }

    private static func fitDualRidgeSearch(
        xTr: [Float],
        yTrCentered: [Float],
        yMean: [Float],
        nTr: Int,
        xVal: [Float],
        yVal: [Float],
        nVal: Int,
        fDim: Int,
        tDim: Int
    ) -> (bestLambda: Double, wSkip: [Float], valPred: [Float], valLoss: Double) {
        let candidates: [Double] = [0.5, 1.5, 4.0, 12.0, 35.0, 100.0, 250.0, 600.0]
        let xTrT = PersonalStyleMath.transpose(xTr, rows: nTr, cols: fDim)
        var kernelF = [Float](repeating: 0, count: nTr * nTr)
        PersonalStyleMath.matmul(xTr, xTrT, m: nTr, n: nTr, k: fDim, into: &kernelF)

        let kernelD = kernelF.map { Double($0) }
        let rhsD = yTrCentered.map { Double($0) }

        var bestLambda = 12.0
        var bestW = [Float](repeating: 0, count: fDim * tDim)
        var bestValPred = [Float](repeating: 0, count: nVal * tDim)
        var bestLoss = Double.infinity

        for lambda in candidates {
            var mat = kernelD
            for i in 0..<nTr { mat[i * nTr + i] += lambda }
            guard let alphaD = PersonalStyleMath.solveSPD(matrix: mat, rhs: rhsD, n: nTr, cols: tDim) else {
                continue
            }
            let alphaF = alphaD.map { Float($0) }
            var w = [Float](repeating: 0, count: fDim * tDim)
            PersonalStyleMath.matmul(xTrT, alphaF, m: fDim, n: tDim, k: nTr, into: &w)

            var valPred = [Float](repeating: 0, count: nVal * tDim)
            PersonalStyleMath.matmul(xVal, w, m: nVal, n: tDim, k: fDim, into: &valPred)
            for i in 0..<nVal {
                let row = i * tDim
                for j in 0..<tDim { valPred[row + j] += yMean[j] }
            }
            let loss = PersonalStyleMath.weightedHuberLoss(
                pred: valPred,
                target: yVal,
                weights: PersonalStyleParamCodec.lossWeights,
                count: nVal,
                dim: tDim,
                delta: huberDelta
            )
            if loss < bestLoss {
                bestLoss = loss
                bestLambda = lambda
                bestW = w
                bestValPred = valPred
            }
        }
        return (bestLambda, bestW, bestValPred, bestLoss)
    }

    private struct MLPTrainOutput {
        var wSkip: [Float]
        var w1: [Float]
        var b1: [Float]
        var w2: [Float]
        var b2: [Float]
        var valPred: [Float]
        var valLoss: Double
    }

    private static func fitResidualMLP(
        xTr: [Float],
        yTr: [Float],
        nTr: Int,
        xVal: [Float],
        yVal: [Float],
        nVal: Int,
        yMean: [Float],
        wSkipInit: [Float],
        fDim: Int,
        tDim: Int,
        hiddenDim hDim: Int
    ) -> MLPTrainOutput? {
        guard nTr >= 20, nVal >= 1 else { return nil }
        var rng = PersonalStyleMath.SplitMix64(seed: 0x50686f734d4c5032) // "PhosMLP2"

        var wSkip = wSkipInit
        let w1Scale = sqrt(2.0 / Float(fDim))
        var w1 = (0..<(fDim * hDim)).map { _ in rng.nextNormal() * w1Scale }
        var b1 = [Float](repeating: 0, count: hDim)
        // W2/b2 严格零初始化：Epoch 0 与最优闭式 Ridge 等价
        var w2 = [Float](repeating: 0, count: hDim * tDim)
        var b2 = [Float](repeating: 0, count: tDim)

        // 验证集上恒定保留的线性 skip 基线贡献
        var bestWSkip = wSkip
        var bestW1 = w1
        var bestB1 = b1
        var bestW2 = w2
        var bestB2 = b2

        var valSkip = [Float](repeating: 0, count: nVal * tDim)
        PersonalStyleMath.matmul(xVal, wSkip, m: nVal, n: tDim, k: fDim, into: &valSkip)
        var bestValPred = [Float](repeating: 0, count: nVal * tDim)
        for i in 0..<nVal {
            for j in 0..<tDim { bestValPred[i * tDim + j] = yMean[j] + valSkip[i * tDim + j] }
        }
        var bestValLoss = PersonalStyleMath.weightedHuberLoss(
            pred: bestValPred, target: yVal,
            weights: PersonalStyleParamCodec.lossWeights,
            count: nVal, dim: tDim, delta: huberDelta
        )

        // AdamW 状态与复用缓冲区
        var mSkip = [Float](repeating: 0, count: wSkip.count), vSkip = mSkip
        var mW1 = [Float](repeating: 0, count: w1.count), vW1 = mW1
        var mB1 = [Float](repeating: 0, count: b1.count), vB1 = mB1
        var mW2 = [Float](repeating: 0, count: w2.count), vW2 = mW2
        var mB2 = [Float](repeating: 0, count: b2.count), vB2 = mB2

        let maxEpochs = 120
        let batchSize = min(32, max(8, nTr / 4))
        let patience = 18
        let dropoutKeep: Float = 0.80
        let invDropout: Float = 1.0 / dropoutKeep
        let weights = PersonalStyleParamCodec.lossWeights

        var order = Array(0..<nTr)
        var step = 0
        var noImprove = 0

        for epoch in 0..<maxEpochs {
            // 确定性 Fisher-Yates shuffle
            for i in stride(from: nTr - 1, through: 1, by: -1) {
                let j = Int(rng.next() % UInt64(i + 1))
                order.swapAt(i, j)
            }

            let progress = Float(epoch) / Float(max(1, maxEpochs - 1))
            let lr: Float = 1e-4 + 0.5 * (2e-3 - 1e-4) * (1.0 + cosf(.pi * progress))

            var cursor = 0
            while cursor < nTr {
                let bEnd = min(nTr, cursor + batchSize)
                let bLen = bEnd - cursor
                cursor = bEnd
                step += 1

                var xb = [Float](repeating: 0, count: bLen * fDim)
                var yb = [Float](repeating: 0, count: bLen * tDim)
                for r in 0..<bLen {
                    let srcIdx = order[cursor - bLen + r]
                    xb.replaceSubrange((r * fDim)..<((r + 1) * fDim), with: xTr[(srcIdx * fDim)..<((srcIdx + 1) * fDim)])
                    yb.replaceSubrange((r * tDim)..<((r + 1) * tDim), with: yTr[(srcIdx * tDim)..<((srcIdx + 1) * tDim)])
                }

                // 前向传播
                var z1Pre = [Float](repeating: 0, count: bLen * hDim)
                PersonalStyleMath.matmul(xb, w1, m: bLen, n: hDim, k: fDim, into: &z1Pre)
                var a1 = [Float](repeating: 0, count: bLen * hDim)
                var mask = [Float](repeating: 0, count: bLen * hDim)
                for r in 0..<bLen {
                    let off = r * hDim
                    for h in 0..<hDim {
                        let pre = z1Pre[off + h] + b1[h]
                        z1Pre[off + h] = pre
                        let act = PersonalStyleMath.gelu(pre)
                        let keep = rng.nextUniform() < dropoutKeep ? invDropout : 0.0
                        mask[off + h] = keep
                        a1[off + h] = act * keep
                    }
                }

                var skipB = [Float](repeating: 0, count: bLen * tDim)
                PersonalStyleMath.matmul(xb, wSkip, m: bLen, n: tDim, k: fDim, into: &skipB)
                var mlpB = [Float](repeating: 0, count: bLen * tDim)
                PersonalStyleMath.matmul(a1, w2, m: bLen, n: tDim, k: hDim, into: &mlpB)

                // Huber Loss 梯度
                var dOut = [Float](repeating: 0, count: bLen * tDim)
                var dB2 = [Float](repeating: 0, count: tDim)
                let invNorm = 1.0 / Float(bLen * tDim)
                for r in 0..<bLen {
                    let row = r * tDim
                    for j in 0..<tDim {
                        let pred = yMean[j] + skipB[row + j] + mlpB[row + j] + b2[j]
                        let diff = pred - yb[row + j]
                        let absD = abs(diff)
                        let gRaw = absD <= huberDelta ? (diff / huberDelta) : (diff >= 0 ? 1.0 : -1.0)
                        let g = gRaw * weights[j] * invNorm
                        dOut[row + j] = g
                        dB2[j] += g
                    }
                }

                // 反向传播
                let a1T = PersonalStyleMath.transpose(a1, rows: bLen, cols: hDim)
                var dW2 = [Float](repeating: 0, count: hDim * tDim)
                PersonalStyleMath.matmul(a1T, dOut, m: hDim, n: tDim, k: bLen, into: &dW2)

                let w2T = PersonalStyleMath.transpose(w2, rows: hDim, cols: tDim)
                var dA1 = [Float](repeating: 0, count: bLen * hDim)
                PersonalStyleMath.matmul(dOut, w2T, m: bLen, n: hDim, k: tDim, into: &dA1)

                var dZ1 = [Float](repeating: 0, count: bLen * hDim)
                var dB1 = [Float](repeating: 0, count: hDim)
                for r in 0..<bLen {
                    let off = r * hDim
                    for h in 0..<hDim {
                        let g = dA1[off + h] * mask[off + h] * PersonalStyleMath.geluGrad(z1Pre[off + h])
                        dZ1[off + h] = g
                        dB1[h] += g
                    }
                }

                let xbT = PersonalStyleMath.transpose(xb, rows: bLen, cols: fDim)
                var dW1 = [Float](repeating: 0, count: fDim * hDim)
                PersonalStyleMath.matmul(xbT, dZ1, m: fDim, n: hDim, k: bLen, into: &dW1)

                var dWSkip = [Float](repeating: 0, count: fDim * tDim)
                PersonalStyleMath.matmul(xbT, dOut, m: fDim, n: tDim, k: bLen, into: &dWSkip)

                // 全局梯度范数裁剪
                var gSq: Float = 0
                for g in dWSkip { gSq += g * g }
                for g in dW1 { gSq += g * g }
                for g in dB1 { gSq += g * g }
                for g in dW2 { gSq += g * g }
                for g in dB2 { gSq += g * g }
                let gNorm = sqrt(gSq)
                if gNorm > 2.0 {
                    let scale = 2.0 / gNorm
                    for i in 0..<dWSkip.count { dWSkip[i] *= scale }
                    for i in 0..<dW1.count { dW1[i] *= scale }
                    for i in 0..<dB1.count { dB1[i] *= scale }
                    for i in 0..<dW2.count { dW2[i] *= scale }
                    for i in 0..<dB2.count { dB2[i] *= scale }
                }

                // AdamW 更新（skip 走 0.15x 微调学习率，保护线性骨架）
                adamWStep(&wSkip, grad: dWSkip, m: &mSkip, v: &vSkip, lr: lr * 0.15, wd: 1e-3, step: step)
                adamWStep(&w1, grad: dW1, m: &mW1, v: &vW1, lr: lr, wd: 1e-2, step: step)
                adamWStep(&b1, grad: dB1, m: &mB1, v: &vB1, lr: lr, wd: 0, step: step)
                adamWStep(&w2, grad: dW2, m: &mW2, v: &vW2, lr: lr, wd: 1e-2, step: step)
                adamWStep(&b2, grad: dB2, m: &mB2, v: &vB2, lr: lr, wd: 0, step: step)
            }

            // 验证集评估
            var valZ1 = [Float](repeating: 0, count: nVal * hDim)
            PersonalStyleMath.matmul(xVal, w1, m: nVal, n: hDim, k: fDim, into: &valZ1)
            for r in 0..<nVal {
                let off = r * hDim
                for h in 0..<hDim { valZ1[off + h] = PersonalStyleMath.gelu(valZ1[off + h] + b1[h]) }
            }
            var valMlp = [Float](repeating: 0, count: nVal * tDim)
            PersonalStyleMath.matmul(valZ1, w2, m: nVal, n: tDim, k: hDim, into: &valMlp)
            PersonalStyleMath.matmul(xVal, wSkip, m: nVal, n: tDim, k: fDim, into: &valSkip)

            var valPred = [Float](repeating: 0, count: nVal * tDim)
            for r in 0..<nVal {
                let off = r * tDim
                for j in 0..<tDim {
                    valPred[off + j] = yMean[j] + valSkip[off + j] + valMlp[off + j] + b2[j]
                }
            }
            let valLoss = PersonalStyleMath.weightedHuberLoss(
                pred: valPred, target: yVal,
                weights: weights, count: nVal, dim: tDim, delta: huberDelta
            )
            if valLoss < bestValLoss - 1e-5 {
                bestValLoss = valLoss
                bestWSkip = wSkip
                bestW1 = w1
                bestB1 = b1
                bestW2 = w2
                bestB2 = b2
                bestValPred = valPred
                noImprove = 0
            } else {
                noImprove += 1
                if noImprove >= patience { break }
            }
        }

        return MLPTrainOutput(
            wSkip: bestWSkip, w1: bestW1, b1: bestB1, w2: bestW2, b2: bestB2,
            valPred: bestValPred, valLoss: bestValLoss
        )
    }

    private static func adamWStep(
        _ param: inout [Float],
        grad: [Float],
        m: inout [Float],
        v: inout [Float],
        lr: Float,
        wd: Float,
        step: Int
    ) {
        let beta1: Float = 0.9
        let beta2: Float = 0.999
        let eps: Float = 1e-8
        let bc1 = 1.0 - powf(beta1, Float(step))
        let bc2 = 1.0 - powf(beta2, Float(step))
        for i in 0..<param.count {
            let g = grad[i]
            m[i] = beta1 * m[i] + (1.0 - beta1) * g
            v[i] = beta2 * v[i] + (1.0 - beta2) * g * g
            let mHat = m[i] / bc1
            let vHat = v[i] / bc2
            let p = param[i]
            param[i] = p * (1.0 - lr * wd) - lr * mHat / (sqrtf(vHat) + eps)
        }
    }

    private static func buildFinalFullRidgeModel(
        xAll: [[Float]],
        yAll: [[Float]],
        n: Int,
        fDim: Int,
        tDim: Int,
        lambda: Double,
        anchor: PhotometricAnchor,
        basePredictorID: String
    ) -> PersonalStyleNeuralModel {
        let xFlat = flattenRows(xAll, cols: fDim)
        let yFlat = flattenRows(yAll, cols: tDim)
        let (xMean, xStd) = computeFeatureStats(xFlat, rows: n, cols: fDim)
        let xNorm = normalizeFeatures(xFlat, rows: n, cols: fDim, mean: xMean, std: xStd)
        let (dMean, dStd) = computeNormStats(xNorm, rows: n, cols: fDim)
        let yMean = computeTargetMean(yFlat, rows: n, cols: tDim)
        let yCentered = centerTargets(yFlat, rows: n, cols: tDim, mean: yMean)

        let xT = PersonalStyleMath.transpose(xNorm, rows: n, cols: fDim)
        var kernelF = [Float](repeating: 0, count: n * n)
        PersonalStyleMath.matmul(xNorm, xT, m: n, n: n, k: fDim, into: &kernelF)
        var kernelD = kernelF.map { Double($0) }
        for i in 0..<n { kernelD[i * n + i] += lambda }
        let rhsD = yCentered.map { Double($0) }

        var wSkip = [Float](repeating: 0, count: fDim * tDim)
        if let alphaD = PersonalStyleMath.solveSPD(matrix: kernelD, rhs: rhsD, n: n, cols: tDim) {
            let alphaF = alphaD.map { Float($0) }
            PersonalStyleMath.matmul(xT, alphaF, m: fDim, n: tDim, k: n, into: &wSkip)
        }

        return PersonalStyleNeuralModel(
            kind: .ridgeResidual,
            basePredictorID: basePredictorID,
            featureDim: fDim,
            targetDim: tDim,
            hiddenDim: 0,
            anchorTargetLuma: anchor.targetMedianLuma,
            anchorTargetA: anchor.targetMeanA,
            anchorTargetB: anchor.targetMeanB,
            anchorTargetSkinLuma: anchor.targetSkinLuma,
            featureMean: xMean,
            featureStd: xStd,
            distMean: dMean,
            distStd: dStd,
            ridgeLambda: lambda,
            targetMean: yMean,
            wSkipF16: PersonalStyleMath.packF16(wSkip),
            w1F16: nil, b1F16: nil, w2F16: nil, b2F16: nil
        )
    }

    // MARK: - 数据整理与统计

    private static func flattenRows(_ rows: [[Float]], cols: Int) -> [Float] {
        var out: [Float] = []
        out.reserveCapacity(rows.count * cols)
        for r in rows { out.append(contentsOf: r) }
        return out
    }

    private static func computeFeatureStats(_ x: [Float], rows n: Int, cols c: Int) -> (mean: [Float], std: [Float]) {
        var mean = [Float](repeating: 0, count: c)
        var std = [Float](repeating: 1, count: c)
        guard n > 0 else { return (mean, std) }
        let invN = 1.0 / Double(n)
        for j in 0..<c {
            var s = 0.0
            for i in 0..<n { s += Double(x[i * c + j]) }
            let m = s * invN
            mean[j] = Float(m)
            var v = 0.0
            for i in 0..<n {
                let d = Double(x[i * c + j]) - m
                v += d * d
            }
            std[j] = Float(max(sqrt(v * invN), 1e-2))
        }
        return (mean, std)
    }

    private static func normalizeFeatures(_ x: [Float], rows n: Int, cols c: Int, mean: [Float], std: [Float]) -> [Float] {
        var out = [Float](repeating: 0, count: n * c)
        for i in 0..<n {
            let off = i * c
            for j in 0..<c {
                out[off + j] = min(max((x[off + j] - mean[j]) / std[j], -5.0), 5.0)
            }
        }
        return out
    }

    private static func computeNormStats(_ xNorm: [Float], rows n: Int, cols c: Int) -> (mean: Float, std: Float) {
        guard n > 0 else { return (10, 4) }
        var norms = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let off = i * c
            var sq: Float = 0
            for j in 0..<c {
                let v = xNorm[off + j]
                sq += v * v
            }
            norms[i] = sqrt(sq)
        }
        let m = norms.reduce(0, +) / Float(n)
        var v: Float = 0
        for d in norms { v += (d - m) * (d - m) }
        return (m, max(sqrt(v / Float(n)), 1.0))
    }

    private static func computeTargetMean(_ y: [Float], rows n: Int, cols t: Int) -> [Float] {
        var mean = [Float](repeating: 0, count: t)
        guard n > 0 else { return mean }
        let invN = 1.0 / Double(n)
        for j in 0..<t {
            var s = 0.0
            for i in 0..<n { s += Double(y[i * t + j]) }
            mean[j] = Float(s * invN)
        }
        return mean
    }

    private static func centerTargets(_ y: [Float], rows n: Int, cols t: Int, mean: [Float]) -> [Float] {
        var out = y
        for i in 0..<n {
            let off = i * t
            for j in 0..<t { out[off + j] -= mean[j] }
        }
        return out
    }

    private static func computeReadableValMAE(
        valPredResidual: [Float],
        valTargetResidual: [Float],
        nVal: Int,
        tDim: Int
    ) -> (expMAE: Double, tempMAE: Double, toneMAE: Double) {
        guard nVal > 0 else { return (0, 0, 0) }
        var expSum = 0.0
        var tempSum = 0.0
        var toneSum = 0.0
        let toneIndices: [(idx: Int, scale: Double)] = [
            (3, 60.0), (6, 100.0), (7, 100.0), (13, 100.0), (14, 100.0)
        ]
        for i in 0..<nVal {
            let off = i * tDim
            expSum += abs(Double(valPredResidual[off] - valTargetResidual[off])) * 2.5
            tempSum += abs(Double(valPredResidual[off + 1] - valTargetResidual[off + 1])) * 60.0
            var rowTone = 0.0
            for item in toneIndices {
                rowTone += abs(Double(valPredResidual[off + item.idx] - valTargetResidual[off + item.idx])) * item.scale
            }
            toneSum += rowTone / Double(toneIndices.count)
        }
        let inv = 1.0 / Double(nVal)
        return (expSum * inv, tempSum * inv, toneSum * inv)
    }
}
