import Foundation
import CoreImage
import CoreGraphics
import CryptoKit

/// Phase 2B 本机 Core ML 真机评测工具（零 AppKit 依赖）：
/// 在 Apple Silicon 上使用与训练侧完全同源的 `test` split（SHA-256(ds:groupId) % 100 >= 94 盲测图），
/// 逐一对比「零编辑原图」「内置规则 AutoTone」「Core ML AestheticBase (.mlmodelc)」在真实 `Engine.render` 下的
/// OKLab ΔE、SSIM、过曝率与单张推理耗时。
@main
enum AestheticBaseEval {

    struct EvalRow {
        let id: String
        let suite: String
        let srcURL: URL
        let tgtURL: URL
    }

    static func main() throws {
        let args = CommandLine.arguments
        func arg(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        guard let modelPath = arg("--model") else {
            fputs("Usage: phos-aes-eval --model path/to/AestheticBase.mlmodelc [--dataset-root ../datasets] [--limit-per-suite 25]\n", stderr)
            exit(2)
        }
        let limit = Int(arg("--limit-per-suite") ?? "25") ?? 25

        let modelURL = URL(fileURLWithPath: modelPath).standardizedFileURL
        let engine = NeuralAestheticEngine.shared
        engine.setModelOverride(modelURL)
        guard limit > 0, engine.activeModelURL?.standardizedFileURL == modelURL else {
            fputs("ERROR: Specify a valid compiled model and positive sample count.\n", stderr)
            exit(2)
        }
        let dataRoot = arg("--dataset-root") ?? ProcessInfo.processInfo.environment["PHOS_DATASETS"] ?? "../datasets"

        let suites: [(name: String, tag: String, jsonl: String)] = [
            (
                "PPR10K 人像盲测集",
                "ppr10k",
                "\(dataRoot)/PPR10K/colormatch_solved/merged/solved_passed.jsonl"
            ),
            (
                "FiveK 综合盲测集",
                "fivek",
                "\(dataRoot)/MIT-Adobe-FiveK/colormatch_solved/merged/solved_passed.jsonl"
            ),
        ]

        var allRows: [EvalRow] = []
        for s in suites {
            let loaded = loadTestRows(suite: s.tag, path: s.jsonl, limit: limit)
            print("Loaded \(loaded.count) unseen test rows from \(s.name)")
            allRows.append(contentsOf: loaded)
        }
        guard !allRows.isEmpty else {
            fputs("ERROR: No unseen test rows found.\n", stderr)
            exit(1)
        }

        // 预热一次实际应用的 Core ML 推理管线避免首帧冷启动干扰平均耗时
        if let warmSrc = Engine.decode(allRows[0].srcURL) {
            _ = engine.predict(for: warmSrc, base: EditParams(), exif: PhotoEXIFHints.read(from: allRows[0].srcURL), style: .auto)
        }

        for suiteName in ["ppr10k", "fivek", "ALL"] {
            let sub = suiteName == "ALL" ? allRows : allRows.filter { $0.suite == suiteName }
            if sub.isEmpty { continue }
            evaluateSubset(label: suiteName, rows: sub, engine: engine)
        }
    }

    private static func evaluateSubset(label: String, rows: [EvalRow], engine: NeuralAestheticEngine) {
        var zDEs: [Double] = [], zSSIMs: [Double] = []
        var aDEs: [Double] = [], aSSIMs: [Double] = []
        var nDEs: [Double] = [], nSSIMs: [Double] = []
        var aClip = 0, nClip = 0
        var inferTimes: [Double] = []

        for row in rows {
            autoreleasepool {
                guard let rawSrc = Engine.decode(row.srcURL),
                      let rawTgt = Engine.decode(row.tgtURL) else { return }
                let src = resizeToLongEdge(rawSrc, maxEdge: 512)
                let tgt = resizeToMatch(rawTgt, size: src.extent.size)
                let hints = PhotoEXIFHints.read(from: row.srcURL)

                let (zS, zD, zC) = compareImages(src, tgt)
                zSSIMs.append(zS); zDEs.append(zD)

                let sceneGuess = SceneClassifier.classify(src)
                let sol = AutoTone.analyze(src, params: EditParams(), scene: sceneGuess, exif: hints, adaptiveMasks: false)
                let autoParams = AutoTone.apply(sol, to: EditParams(), strength: 1.0)
                let autoOut = Engine.render(src, autoParams)
                let (aS, aD, aC) = compareImages(autoOut, tgt)
                aSSIMs.append(aS); aDEs.append(aD)
                if aC - zC > 0.02 { aClip += 1 }

                if let pred = engine.predict(for: src, base: EditParams(), exif: hints, style: .auto, includeLocalMasks: false) {
                    inferTimes.append(pred.elapsedMs)
                    let nnOut = Engine.render(src, pred.params)
                    let (nS, nD, nC) = compareImages(nnOut, tgt)
                    nSSIMs.append(nS); nDEs.append(nD)
                    if nC - zC > 0.02 { nClip += 1 }
                }
            }
        }

        guard !nDEs.isEmpty, nDEs.count == rows.count else {
            fputs("ERROR: Only \(nDEs.count)/\(rows.count) paired renders succeeded in \(label).\n", stderr)
            exit(3)
        }
        let cnt = Double(nDEs.count)
        print("------------------------------------------------------------")
        print("EVAL [\(label)] count=\(nDEs.count) (blind test split)")
        print(String(format: "  [零编辑原图]       ΔE均值=%6.2f | ΔE中位=%6.2f | SSIM=%.4f",
                     mean(zDEs), median(zDEs), mean(zSSIMs)))
        print(String(format: "  [规则版 AutoTone]  ΔE均值=%6.2f | ΔE中位=%6.2f | SSIM=%.4f | 过曝=%.1f%%",
                     mean(aDEs), median(aDEs), mean(aSSIMs), Double(aClip) / cnt * 100.0))
        print(String(format: "  [CoreML底座]       ΔE均值=%6.2f | ΔE中位=%6.2f | SSIM=%.4f | 过曝=%.1f%% | 推理耗时=%.1f ms/张",
                     mean(nDEs), median(nDEs), mean(nSSIMs), Double(nClip) / cnt * 100.0, mean(inferTimes)))
    }

    private static func isTestGroup(_ key: String) -> Bool {
        let digest = SHA256.hash(data: Data(key.utf8))
        let bytes = Array(digest.prefix(4))
        let val = (UInt32(bytes[0]) << 24) | (UInt32(bytes[1]) << 16) | (UInt32(bytes[2]) << 8) | UInt32(bytes[3])
        return (val % 100) >= 94
    }

    private static func loadTestRows(suite: String, path: String, limit: Int) -> [EvalRow] {
        guard let content = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        let fm = FileManager.default
        var rows: [EvalRow] = []
        var seenGroups = Set<String>()
        for line in content.split(separator: "\n", omittingEmptySubsequences: true) {
            guard rows.count < limit else { break }
            guard let data = String(line).data(using: .utf8),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let rawGid = obj["groupId"] as? String,
                  !seenGroups.contains(rawGid) else {
                continue
            }
            let fullGid = "\(suite):\(rawGid)"
            guard isTestGroup(fullGid),
                  let id = obj["id"] as? String,
                  let srcStr = (obj["absSource"] as? String) ?? (obj["sourcePath"] as? String),
                  let tgtStr = (obj["absTarget"] as? String) ?? (obj["targetPath"] as? String),
                  fm.fileExists(atPath: srcStr),
                  fm.fileExists(atPath: tgtStr) else {
                continue
            }
            seenGroups.insert(rawGid)
            rows.append(EvalRow(
                id: id,
                suite: suite,
                srcURL: URL(fileURLWithPath: srcStr),
                tgtURL: URL(fileURLWithPath: tgtStr)
            ))
        }
        return rows
    }

    private static func resizeToLongEdge(_ image: CIImage, maxEdge: CGFloat) -> CIImage {
        let ext = image.extent
        let norm = (abs(ext.minX) > 0.5 || abs(ext.minY) > 0.5)
            ? image.transformed(by: CGAffineTransform(translationX: -ext.minX, y: -ext.minY))
            : image
        let long = max(norm.extent.width, norm.extent.height)
        guard long > maxEdge, long > 1 else { return norm }
        let s = maxEdge / long
        return norm.transformed(by: CGAffineTransform(scaleX: s, y: s))
    }

    private static func resizeToMatch(_ image: CIImage, size: CGSize) -> CIImage {
        let ext = image.extent
        return image
            .transformed(by: CGAffineTransform(translationX: -ext.minX, y: -ext.minY))
            .transformed(by: CGAffineTransform(scaleX: size.width / max(ext.width, 1), y: size.height / max(ext.height, 1)))
            .cropped(to: CGRect(origin: .zero, size: size))
    }

    private static func compareImages(_ a: CIImage, _ b: CIImage) -> (ssim: Double, deltaE: Double, clipRate: Double) {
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
        let bufA = sampleRGB(a), bufB = sampleRGB(b)
        let n = side * side
        var yA = [Double](repeating: 0, count: n), yB = [Double](repeating: 0, count: n)
        var deSum = 0.0, clipN = 0.0
        for i in 0..<n {
            let o = i * 4
            let ra = bufA[o], ga = bufA[o + 1], ba = bufA[o + 2]
            let rb = bufB[o], gb = bufB[o + 1], bb = bufB[o + 2]
            if max(ra, max(ga, ba)) > 0.985 { clipN += 1 }
            yA[i] = 0.2126 * ra + 0.7152 * ga + 0.0722 * ba
            yB[i] = 0.2126 * rb + 0.7152 * gb + 0.0722 * bb
            let la = srgbToOKLab(r: ra, g: ga, b: ba)
            let lb = srgbToOKLab(r: rb, g: gb, b: bb)
            deSum += sqrt((la.0 - lb.0) * (la.0 - lb.0) + (la.1 - lb.1) * (la.1 - lb.1) + (la.2 - lb.2) * (la.2 - lb.2)) * 100.0
        }
        let mA = yA.reduce(0, +) / Double(n), mB = yB.reduce(0, +) / Double(n)
        var vA = 0.0, vB = 0.0, cov = 0.0
        for i in 0..<n {
            let da = yA[i] - mA, db = yB[i] - mB
            vA += da * da; vB += db * db; cov += da * db
        }
        vA /= Double(n); vB /= Double(n); cov /= Double(n)
        let ssim = ((2 * mA * mB + 1e-4) * (2 * cov + 9e-4)) / ((mA * mA + mB * mB + 1e-4) * (vA + vB + 9e-4))
        return (min(max(ssim, -1), 1), deSum / Double(n), clipN / Double(n))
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
