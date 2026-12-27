import Foundation
import CoreImage
import CoreGraphics

/// Phase 2A 真实数据集离线对比基准：
/// 从本地 MIT-Adobe FiveK 与 PPR10K 专家精修数据集中按 `groupId` 严格切分训练集与未见测试集，
/// 在真实 `Engine.render` 下对比「零编辑原图」「旧版 Top-5 锚定 k-NN」「Phase 2A 纯 Swift 神经风格引擎」
/// 对大师真实成片的 OKLab ΔE、SSIM 与参数 MAE。
@main
enum PersonalStyleBenchmark {

    struct DatasetRow {
        let id: String
        let groupId: String
        let styleLabel: String
        let sourceURL: URL
        let targetURL: URL
        let params: EditParams
    }

    static func main() async throws {
        let args = CommandLine.arguments
        func argInt(_ flag: String, _ fallback: Int) -> Int {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count, let v = Int(args[i + 1]) else {
                return fallback
            }
            return v
        }
        func argString(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else {
                return nil
            }
            return args[i + 1]
        }
        let trainLimit = max(20, argInt("--train", 120))
        let testLimit = max(10, argInt("--test", 40))
        if let modelPath = argString("--model") {
            let modelURL = URL(fileURLWithPath: modelPath)
            guard FileManager.default.fileExists(atPath: modelURL.path) else {
                fputs("ERROR: --model path not found: \(modelPath)\n", stderr)
                exit(1)
            }
            NeuralAestheticEngine.shared.setModelOverride(modelURL)
        }

        let suites: [(title: String, path: String, styleFilter: String)] = [
            (
                "PPR10K 商业人像 (expertA-commercial)",
                "/Users/yangxiaoying/Desktop/Phos资料/datasets/PPR10K/colormatch_solved/merged/solved_passed.jsonl",
                "ppr10k-expertA-commercial"
            ),
            (
                "MIT-Adobe FiveK 自然通透 (expertC-normal)",
                "/Users/yangxiaoying/Desktop/Phos资料/datasets/MIT-Adobe-FiveK/colormatch_solved/merged/solved_passed.jsonl",
                "fivek-expertC-normal"
            )
        ]

        var executedSuites = 0
        for suite in suites {
            guard FileManager.default.fileExists(atPath: suite.path) else {
                print("SKIP \(suite.title): dataset not found at \(suite.path)")
                continue
            }
            executedSuites += 1
            try await runSuite(
                title: suite.title,
                jsonlPath: suite.path,
                styleFilter: suite.styleFilter,
                trainLimit: trainLimit,
                testLimit: testLimit
            )
        }
        if executedSuites == 0 {
            fputs("ERROR: No benchmark datasets found.\n", stderr)
            exit(1)
        }
    }

    private static func runSuite(
        title: String,
        jsonlPath: String,
        styleFilter: String,
        trainLimit: Int,
        testLimit: Int
    ) async throws {
        let rows = try loadRows(path: jsonlPath, styleFilter: styleFilter, maxGroups: trainLimit + testLimit)
        guard rows.count >= trainLimit + testLimit else {
            print("SKIP \(title): insufficient rows (\(rows.count) < \(trainLimit + testLimit))")
            return
        }
        let trainRows = Array(rows.prefix(trainLimit))
        let testRows = Array(rows.dropFirst(trainLimit).prefix(testLimit))

        let trainSamples: [(url: URL, params: EditParams, exif: PhotoEXIFHints?)] = trainRows.map {
            ($0.sourceURL, $0.params, PhotoEXIFHints.read(from: $0.sourceURL))
        }

        let tTrain0 = CFAbsoluteTimeGetCurrent()
        let profile = await PersonalStyleEngine.trainProfile(
            name: title,
            from: trainSamples,
            sourceFolderName: URL(fileURLWithPath: jsonlPath).deletingLastPathComponent().lastPathComponent
        )
        let totalTrainMs = (CFAbsoluteTimeGetCurrent() - tTrain0) * 1000.0

        var zeroDEs: [Double] = []
        var knnDEs: [Double] = []
        var baseDEs: [Double] = []
        var neuralDEs: [Double] = []

        var zeroSSIMs: [Double] = []
        var knnSSIMs: [Double] = []
        var baseSSIMs: [Double] = []
        var neuralSSIMs: [Double] = []

        var knnExpErrs: [Double] = []
        var baseExpErrs: [Double] = []
        var neuralExpErrs: [Double] = []
        var knnTempErrs: [Double] = []
        var baseTempErrs: [Double] = []
        var neuralTempErrs: [Double] = []
        var baseInferTimes: [Double] = []
        var neuralInferTimes: [Double] = []
        let hasBaseModel = NeuralAestheticEngine.shared.isModelInstalled

        for row in testRows {
            autoreleasepool {
                guard let rawSrc = Engine.decode(row.sourceURL),
                      let rawTgt = Engine.decode(row.targetURL) else { return }
                let src = resizeToLongEdge(rawSrc, maxEdge: 512)
                let tgt = resizeToMatch(rawTgt, size: src.extent.size)
                let hints = PhotoEXIFHints.read(from: row.sourceURL)

                let (zSSIM, zDE) = compareImages(src, tgt)
                zeroSSIMs.append(zSSIM)
                zeroDEs.append(zDE)

                if hasBaseModel,
                   let basePred = NeuralAestheticEngine.shared.predict(for: src, base: EditParams(), exif: hints, style: .auto, strength: 1.0) {
                    baseInferTimes.append(basePred.elapsedMs)
                    let baseRendered = Engine.render(src, basePred.params)
                    let (bSSIM, bDE) = compareImages(baseRendered, tgt)
                    baseSSIMs.append(bSSIM)
                    baseDEs.append(bDE)
                    baseExpErrs.append(abs(basePred.params.exposure - row.params.exposure))
                    baseTempErrs.append(abs(basePred.params.temperature - row.params.temperature))
                }

                let qFeat = PersonalStyleEngine.extractFeature(from: src, exif: hints)
                let knnPred = PersonalStyleEngine.predictAnchoredKNN(
                    exemplars: profile.exemplars,
                    queryFeature: qFeat,
                    base: EditParams(),
                    exif: hints,
                    topK: 5
                )
                let knnRendered = Engine.render(src, knnPred.params)
                let (kSSIM, kDE) = compareImages(knnRendered, tgt)
                knnSSIMs.append(kSSIM)
                knnDEs.append(kDE)
                knnExpErrs.append(abs(knnPred.params.exposure - row.params.exposure))
                knnTempErrs.append(abs(knnPred.params.temperature - row.params.temperature))

                let tInf0 = CFAbsoluteTimeGetCurrent()
                let neuralRes = PersonalStyleEngine.apply(profile: profile, to: src, base: EditParams(), exif: hints, strength: 1.0)
                let infMs = (CFAbsoluteTimeGetCurrent() - tInf0) * 1000.0
                neuralInferTimes.append(infMs)

                let neuralRendered = Engine.render(src, neuralRes.params)
                let (nSSIM, nDE) = compareImages(neuralRendered, tgt)
                neuralSSIMs.append(nSSIM)
                neuralDEs.append(nDE)
                neuralExpErrs.append(abs(neuralRes.params.exposure - row.params.exposure))
                neuralTempErrs.append(abs(neuralRes.params.temperature - row.params.temperature))
            }
        }

        print("============================================================")
        print("BENCHMARK: \(title)")
        print(String(format: "  训练集=%d (不同 groupId) | 未见测试集=%d | 端到端建档=%.0f ms",
                     profile.sampleCount, neuralDEs.count, totalTrainMs))
        if let m = profile.trainingMetrics {
            let fDimStr = profile.neuralModel.map { "\($0.featureDim)" } ?? "0"
            let baseIDStr = profile.neuralModel?.basePredictorID ?? "none"
            print(String(format: "  选择引擎=%@ | 神经训练=%.1f ms | fDim=%@ | 底座=%@ | 内部ValLoss=%.4f (k-NN对照=%.4f)",
                         profile.engineBadgeText, m.trainElapsedMs, fDimStr, baseIDStr, m.valWeightedLoss, m.knnBaselineLoss))
        }
        print(String(format: "  [零编辑原图]       ΔE均值=%6.2f | ΔE中位=%6.2f | SSIM均值=%.4f",
                     mean(zeroDEs), median(zeroDEs), mean(zeroSSIMs)))
        if !baseDEs.isEmpty {
            print(String(format: "  [AestheticBase底座] ΔE均值=%6.2f | ΔE中位=%6.2f | SSIM均值=%.4f | ExpMAE=%.3f EV | TempMAE=%.2f | %.1f ms/张",
                         mean(baseDEs), median(baseDEs), mean(baseSSIMs), mean(baseExpErrs), mean(baseTempErrs), mean(baseInferTimes)))
        }
        print(String(format: "  [旧版锚定 k-NN]    ΔE均值=%6.2f | ΔE中位=%6.2f | SSIM均值=%.4f | ExpMAE=%.3f EV | TempMAE=%.2f",
                     mean(knnDEs), median(knnDEs), mean(knnSSIMs), mean(knnExpErrs), mean(knnTempErrs)))
        print(String(format: "  [个人风格神经]     ΔE均值=%6.2f | ΔE中位=%6.2f | SSIM均值=%.4f | ExpMAE=%.3f EV | TempMAE=%.2f | %.1f ms/张",
                     mean(neuralDEs), median(neuralDEs), mean(neuralSSIMs), mean(neuralExpErrs), mean(neuralTempErrs), mean(neuralInferTimes)))
    }

    private static func loadRows(path: String, styleFilter: String, maxGroups: Int) throws -> [DatasetRow] {
        let content = try String(contentsOfFile: path, encoding: .utf8)
        let fm = FileManager.default
        var rows: [DatasetRow] = []
        var seenGroups = Set<String>()

        for line in content.split(separator: "\n", omittingEmptySubsequences: true) {
            guard rows.count < maxGroups else { break }
            guard let data = String(line).data(using: .utf8),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let style = obj["styleLabel"] as? String,
                  style == styleFilter,
                  let gid = obj["groupId"] as? String,
                  !seenGroups.contains(gid),
                  let id = obj["id"] as? String,
                  let srcStr = (obj["absSource"] as? String) ?? (obj["sourcePath"] as? String),
                  let tgtStr = (obj["absTarget"] as? String) ?? (obj["targetPath"] as? String),
                  fm.fileExists(atPath: srcStr),
                  fm.fileExists(atPath: tgtStr),
                  let plan = obj["plan"] as? [String: Any],
                  let params = parsePlanToEditParams(plan) else {
                continue
            }
            seenGroups.insert(gid)
            rows.append(DatasetRow(
                id: id,
                groupId: gid,
                styleLabel: style,
                sourceURL: URL(fileURLWithPath: srcStr),
                targetURL: URL(fileURLWithPath: tgtStr),
                params: params
            ))
        }
        return rows
    }

    private static func parsePlanToEditParams(_ dict: [String: Any]) -> EditParams? {
        var p = EditParams()
        if let adj = dict["adjustments"] as? [String: Any] {
            func d(_ k: String) -> Double? { (adj[k] as? NSNumber)?.doubleValue }
            if let v = d("exposure") { p.exposure = min(max(v, -4.5), 4.5) }
            if let v = d("contrast") { p.contrast = min(max(v, -90), 90) }
            if let v = d("highlights") { p.highlights = min(max(v, -100), 100) }
            if let v = d("shadows") { p.shadows = min(max(v, -100), 100) }
            if let v = d("whites") { p.whites = min(max(v, -100), 100) }
            if let v = d("blacks") { p.blacks = min(max(v, -100), 100) }
            if let v = d("temperature") { p.temperature = min(max(v, -90), 90) }
            if let v = d("tint") { p.tint = min(max(v, -90), 90) }
            if let v = d("vibrance") { p.vibrance = min(max(v, -100), 100) }
            if let v = d("saturation") { p.saturation = min(max(v, -100), 100) }
            if let v = d("clarity") { p.clarity = min(max(v, -100), 100) }
            if let v = d("texture") { p.texture = min(max(v, -100), 100) }
            if let v = d("dehaze") { p.dehaze = min(max(v, -100), 100) }
            if let v = d("vignette") { p.vignette = min(max(v, -100), 100) }
            if let v = d("grain") { p.grain = min(max(v, 0), 100) }
            if let v = d("halation") { p.halation = min(max(v, 0), 100) }
        }
        if let curves = dict["curves"] as? [String: Any] {
            if let lumaRaw = curves["luma"] as? [[Any]], lumaRaw.count == 5 {
                let pts = lumaRaw.compactMap { pair -> [Double]? in
                    guard pair.count == 2,
                          let x = (pair[0] as? NSNumber)?.doubleValue,
                          let y = (pair[1] as? NSNumber)?.doubleValue else { return nil }
                    return [x, y]
                }
                if pts.count == 5 { p.lumaCurve = ToneCurve(points: pts) }
            }
            if let rgbRaw = curves["rgb"] as? [[Any]], rgbRaw.count == 5 {
                let pts = rgbRaw.compactMap { pair -> [Double]? in
                    guard pair.count == 2,
                          let x = (pair[0] as? NSNumber)?.doubleValue,
                          let y = (pair[1] as? NSNumber)?.doubleValue else { return nil }
                    return [x, y]
                }
                if pts.count == 5 { p.curve = ToneCurve(points: pts) }
            }
        }
        if let hsl = dict["hsl"] as? [String: [String: Any]] {
            let names = ["red", "orange", "yellow", "green", "aqua", "blue", "purple", "magenta"]
            for (idx, name) in names.enumerated() {
                if let b = hsl[name] {
                    if let v = (b["hue"] as? NSNumber)?.doubleValue { p.hsl[idx].hue = min(max(v, -60), 60) }
                    if let v = (b["sat"] as? NSNumber)?.doubleValue { p.hsl[idx].sat = min(max(v, -100), 100) }
                    if let v = (b["lum"] as? NSNumber)?.doubleValue { p.hsl[idx].lum = min(max(v, -100), 100) }
                }
            }
        }
        if let grading = dict["grading"] as? [String: [String: Any]] {
            func parseGrade(_ d: [String: Any]?, into g: inout ColorGrade) {
                guard let d else { return }
                if let h = (d["hue"] as? NSNumber)?.doubleValue { g.hue = h }
                if let s = (d["sat"] as? NSNumber)?.doubleValue { g.sat = min(max(s, 0), 100) }
                if let l = (d["lum"] as? NSNumber)?.doubleValue { g.lum = min(max(l, -100), 100) }
            }
            parseGrade(grading["shadows"], into: &p.gradeShadow)
            parseGrade(grading["midtones"], into: &p.gradeMid)
            parseGrade(grading["highlights"], into: &p.gradeHigh)
        }
        return PersonalStyleEngine.hasMeaningfulEdits(p) ? p : nil
    }

    private static func resizeToLongEdge(_ image: CIImage, maxEdge: CGFloat) -> CIImage {
        let ext = image.extent
        let normalized = (abs(ext.minX) > 0.5 || abs(ext.minY) > 0.5)
            ? image.transformed(by: CGAffineTransform(translationX: -ext.minX, y: -ext.minY))
            : image
        let long = max(normalized.extent.width, normalized.extent.height)
        guard long > maxEdge, long > 1 else { return normalized }
        let s = maxEdge / long
        return normalized.transformed(by: CGAffineTransform(scaleX: s, y: s))
    }

    private static func resizeToMatch(_ image: CIImage, size: CGSize) -> CIImage {
        let ext = image.extent
        let sx = size.width / max(ext.width, 1)
        let sy = size.height / max(ext.height, 1)
        return image
            .transformed(by: CGAffineTransform(translationX: -ext.minX, y: -ext.minY))
            .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
            .cropped(to: CGRect(origin: .zero, size: size))
    }

    private static func compareImages(_ a: CIImage, _ b: CIImage) -> (ssim: Double, deltaE: Double) {
        let side = 128
        func sampleRGB(_ img: CIImage) -> [Double] {
            let ext = img.extent
            let norm = img.cropped(to: ext)
                .transformed(by: CGAffineTransform(translationX: -ext.minX, y: -ext.minY))
                .transformed(by: CGAffineTransform(scaleX: CGFloat(side) / max(1, ext.width),
                                                   y: CGFloat(side) / max(1, ext.height)))
            var rgba = [UInt8](repeating: 0, count: side * side * 4)
            Engine.ctx.render(norm, toBitmap: &rgba, rowBytes: side * 4,
                              bounds: CGRect(x: 0, y: 0, width: side, height: side),
                              format: .RGBA8, colorSpace: Engine.srgb)
            return rgba.map { Double($0) / 255.0 }
        }

        let bufA = sampleRGB(a)
        let bufB = sampleRGB(b)
        let n = side * side
        var yA = [Double](repeating: 0, count: n)
        var yB = [Double](repeating: 0, count: n)
        var deSum = 0.0

        for i in 0..<n {
            let o = i * 4
            let ra = bufA[o], ga = bufA[o + 1], ba = bufA[o + 2]
            let rb = bufB[o], gb = bufB[o + 1], bb = bufB[o + 2]
            yA[i] = 0.2126 * ra + 0.7152 * ga + 0.0722 * ba
            yB[i] = 0.2126 * rb + 0.7152 * gb + 0.0722 * bb
            let la = srgbToOKLab(r: ra, g: ga, b: ba)
            let lb = srgbToOKLab(r: rb, g: gb, b: bb)
            let dl = la.0 - lb.0, da = la.1 - lb.1, db = la.2 - lb.2
            deSum += sqrt(dl * dl + da * da + db * db) * 100.0
        }

        let meanA = yA.reduce(0, +) / Double(n)
        let meanB = yB.reduce(0, +) / Double(n)
        var varA = 0.0, varB = 0.0, cov = 0.0
        for i in 0..<n {
            let da = yA[i] - meanA, db = yB[i] - meanB
            varA += da * da; varB += db * db; cov += da * db
        }
        varA /= Double(n); varB /= Double(n); cov /= Double(n)
        let c1 = 0.01 * 0.01, c2 = 0.03 * 0.03
        let ssim = ((2 * meanA * meanB + c1) * (2 * cov + c2))
            / ((meanA * meanA + meanB * meanB + c1) * (varA + varB + c2))
        return (min(max(ssim, -1), 1), deSum / Double(n))
    }

    private static func srgbToOKLab(r: Double, g: Double, b: Double) -> (Double, Double, Double) {
        func lin(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let lr = lin(r), lg = lin(g), lb = lin(b)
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

    private static func mean(_ arr: [Double]) -> Double {
        guard !arr.isEmpty else { return 0 }
        return arr.reduce(0, +) / Double(arr.count)
    }

    private static func median(_ arr: [Double]) -> Double {
        guard !arr.isEmpty else { return 0 }
        let s = arr.sorted()
        let m = s.count / 2
        return s.count % 2 == 1 ? s[m] : 0.5 * (s[m - 1] + s[m])
    }
}
