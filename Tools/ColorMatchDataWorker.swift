import Foundation
import CoreImage
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Phos Phase 1 训练数据无头反解与渲染验证 Worker。
/// 输入 `(source, target)` 成对图像清单（支持 RAW/DNG/TIFF/JPEG/PNG），调用真实 `ColorMatchEngine.solve`
/// 将专家成片反解为严格符合 `PhotoAIPlan` Schema 步进与范围的 Phos 参数，
/// 再经由真实 `Engine.render` 回渲计算 SSIM 与 OKLab ΔE，输出 768px 训练图与结构化 JSONL。
#if !PHOS_COLOR_METRIC_TEST
@main
#endif
enum ColorMatchDataWorker {
    // Untagged archives used asymmetric subpixel resampling. Do not pool their scores with v2.
    static let metricVersion = "oklab-grid-v2"

    struct PairInput: Decodable {
        let id: String
        let source: String
        let target: String
        let groupId: String?
        let styleLabel: String?
        let instruction: String?
        let summary: String?
        let protectSkinTones: Bool?
        let matchFilmTexture: Bool?
    }

    struct SolvedMetrics: Encodable {
        let initialDeltaE: Double
        let solverFinalDeltaE: Double
        let renderedDeltaE: Double
        let renderedSSIM: Double
        let elapsedMs: Double
        let passedGate: Bool
    }

    static func main() throws {
        let args = CommandLine.arguments
        func arg(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        if let candPath = arg("--score-candidates"), let outPath = arg("--out") {
            let imageRoot = arg("--image-root").map { URL(fileURLWithPath: $0, isDirectory: true) }
            let maxEdge = CGFloat(Double(arg("--max-edge") ?? "512") ?? 512)
            try scoreCandidates(candPath: URL(fileURLWithPath: candPath),
                                outPath: URL(fileURLWithPath: outPath),
                                imageRoot: imageRoot,
                                maxEdge: maxEdge)
            return
        }
        guard let pairsPath = arg("--pairs"), let outDirPath = arg("--out-dir") else {
            fputs("Usage:\n  phos-colormatch-worker --pairs pairs.json --out-dir out_dir [--max-edge 768] [--min-ssim 0.72] [--max-de 14.0]\n  phos-colormatch-worker --score-candidates candidates.jsonl --out scored.jsonl [--image-root dir] [--max-edge 512]\n", stderr)
            exit(2)
        }
        let maxEdge = CGFloat(Double(arg("--max-edge") ?? "768") ?? 768)
        let minSSIM = Double(arg("--min-ssim") ?? "0.72") ?? 0.72
        let maxDE = Double(arg("--max-de") ?? "14.0") ?? 14.0

        let pairsData = try Data(contentsOf: URL(fileURLWithPath: pairsPath))
        let pairs = try JSONDecoder().decode([PairInput].self, from: pairsData)

        let outDir = URL(fileURLWithPath: outDirPath, isDirectory: true)
        let imagesDir = outDir.appendingPathComponent("images", isDirectory: true)
        try FileManager.default.createDirectory(at: imagesDir, withIntermediateDirectories: true)

        var lines: [String] = []
        var passed = 0
        var failed = 0

        for (idx, item) in pairs.enumerated() {
            autoreleasepool {
                let srcURL = URL(fileURLWithPath: item.source)
                let tgtURL = URL(fileURLWithPath: item.target)
                guard let rawSrc = Engine.decode(srcURL), let rawTgt = Engine.decode(tgtURL) else {
                    failed += 1
                    fputs("WARN [\(idx+1)/\(pairs.count)] decode failed: \(item.id)\n", stderr)
                    return
                }

                let src = resizeToLongEdge(rawSrc, maxEdge: maxEdge)
                let tgt = resizeToMatch(rawTgt, size: src.extent.size)

                var opts = ColorMatchOptions()
                opts.matchExposure = true
                opts.matchToneCurve = true
                opts.matchColorGrade = true
                opts.matchHSL = true
                opts.matchFilmTexture = item.matchFilmTexture ?? false
                opts.protectSkinTones = item.protectSkinTones ?? true
                opts.strength = 1.0

                let res = ColorMatchEngine.solve(source: src, reference: tgt, base: EditParams(), options: opts)
                let (planDict, quantizedParams) = quantizeToPhotoAIPlan(
                    res.params,
                    summary: item.summary ?? defaultSummary(for: res.params)
                )

                // 用严格量化后的 PhotoAIPlan 参数经由真实 Engine.render 渲染并评测 SSIM / OKLab ΔE
                let rendered = Engine.render(src, quantizedParams)
                let (rSSIM, rDE, _) = compareImages(rendered, tgt)
                let ok = rSSIM >= minSSIM && rDE <= maxDE
                if ok { passed += 1 } else { failed += 1 }

                // 导出 768px 训练输入图（原图）
                let relImgPath = "images/\(sanitizeID(item.id)).jpg"
                let imgDest = outDir.appendingPathComponent(relImgPath)
                let savedOK = saveJPEG(src, to: imgDest, quality: 0.90)
                guard savedOK else { failed += 1; return }

                let record: [String: Any] = [
                    "id": item.id,
                    "groupId": item.groupId ?? "pair-\(item.id)",
                    "styleLabel": item.styleLabel ?? "expert",
                    "instruction": item.instruction ?? "优化整体光影层次与色彩质感，呈现自然耐看的专业成片风格；保留人物肤色与画面原有氛围，不要新增蒙版。",
                    "image": relImgPath,
                    "sourcePath": item.source,
                    "targetPath": item.target,
                    "plan": planDict,
                    "metrics": [
                        "metricVersion": metricVersion,
                        "initialDeltaE": round3(res.initialDeltaE),
                        "solverFinalDeltaE": round3(res.finalDeltaE),
                        "renderedDeltaE": round3(rDE),
                        "renderedSSIM": round4(rSSIM),
                        "elapsedMs": round1(res.elapsedMs),
                        "passedGate": ok
                    ]
                ]
                if let jsonData = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]),
                   let line = String(data: jsonData, encoding: .utf8) {
                    lines.append(line)
                }
                print(String(format: "[%d/%d] %@ | SSIM=%.3f dE=%.2f (init=%.2f) | %@ | %.0fms",
                             idx + 1, pairs.count, item.id, rSSIM, rDE, res.initialDeltaE,
                             ok ? "PASS" : "DROP", res.elapsedMs))
                fflush(stdout)
            }
        }

        let outFile = outDir.appendingPathComponent("solved_pairs.jsonl")
        try (lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")).write(to: outFile, atomically: true, encoding: .utf8)
        print("DONE: total=\(pairs.count) passed=\(passed) dropped=\(failed) -> \(outFile.path)")
    }

    // MARK: - 量化至严格 PhotoAIPlan Schema 契约

    private static func roundStep(_ v: Double, step: Double, lo: Double, hi: Double) -> Double {
        let clamped = min(max(v, lo), hi)
        let stepped = (clamped / step).rounded() * step
        return (stepped * 100.0).rounded() / 100.0
    }

    private static func quantizeToPhotoAIPlan(_ solved: EditParams, summary: String) -> ([String: Any], EditParams) {
        var q = EditParams()
        var adj: [String: Any] = [:]

        func setNum(_ key: String, _ val: Double, step: Double, lo: Double, hi: Double, tol: Double,
                    assign: (Double) -> Void) {
            let rv = roundStep(val, step: step, lo: lo, hi: hi)
            if abs(rv) >= tol {
                assign(rv)
                adj[key] = step >= 1.0 ? Int(rv.rounded()) : rv
            }
        }

        setNum("exposure",    solved.exposure,    step: 0.05, lo: -5,   hi: 5,   tol: 0.05) { q.exposure = $0 }
        setNum("contrast",    solved.contrast,    step: 1,    lo: -100, hi: 100, tol: 2)    { q.contrast = $0 }
        setNum("highlights",  solved.highlights,  step: 1,    lo: -100, hi: 100, tol: 2)    { q.highlights = $0 }
        setNum("shadows",     solved.shadows,     step: 1,    lo: -100, hi: 100, tol: 2)    { q.shadows = $0 }
        setNum("whites",      solved.whites,      step: 1,    lo: -100, hi: 100, tol: 2)    { q.whites = $0 }
        setNum("blacks",      solved.blacks,      step: 1,    lo: -100, hi: 100, tol: 2)    { q.blacks = $0 }
        setNum("temperature", solved.temperature, step: 1,    lo: -100, hi: 100, tol: 2)    { q.temperature = $0 }
        setNum("tint",        solved.tint,        step: 1,    lo: -100, hi: 100, tol: 2)    { q.tint = $0 }
        setNum("vibrance",    solved.vibrance,    step: 1,    lo: -100, hi: 100, tol: 2)    { q.vibrance = $0 }
        setNum("saturation",  solved.saturation,  step: 1,    lo: -100, hi: 100, tol: 2)    { q.saturation = $0 }
        setNum("clarity",     solved.clarity,     step: 1,    lo: -100, hi: 100, tol: 2)    { q.clarity = $0 }
        setNum("texture",     solved.texture,     step: 1,    lo: -100, hi: 100, tol: 2)    { q.texture = $0 }
        setNum("dehaze",      solved.dehaze,      step: 1,    lo: -100, hi: 100, tol: 2)    { q.dehaze = $0 }
        setNum("grain",       solved.grain,       step: 1,    lo: 0,    hi: 100, tol: 2)    { q.grain = $0 }
        setNum("vignette",    solved.vignette,    step: 1,    lo: -100, hi: 100, tol: 2)    { q.vignette = $0 }

        var plan: [String: Any] = [
            "summary": String(summary.prefix(160)),
            "adjustments": adj,
            "masks": []
        ]

        // 5 点单调亮度曲线（仅在偏离恒等曲线 >= 0.02 时输出）
        if !solved.lumaCurve.isIdentity {
            let xs = [0.0, 0.25, 0.5, 0.75, 1.0]
            var ys: [Double] = []
            var prev = 0.0
            for x in xs {
                let rawY = solved.lumaCurve.value(at: x)
                let y = max(prev, roundStep(rawY, step: 0.01, lo: 0, hi: 1))
                ys.append(y)
                prev = y
            }
            let maxDev = zip(xs, ys).map { abs($0 - $1) }.max() ?? 0
            if maxDev >= 0.02 {
                let pts = zip(xs, ys).map { [$0, $1] }
                q.lumaCurve = ToneCurve(points: pts)
                plan["curves"] = ["luma": pts]
            }
        }

        // 8 通道 HSL（仅保留有实质调整的色域）
        let bandNames = ["red", "orange", "yellow", "green", "aqua", "blue", "purple", "magenta"]
        var hslDict: [String: [String: Int]] = [:]
        var qHSL = q.hsl
        for i in 0..<8 {
            let b = solved.hsl[i]
            let h = Int(roundStep(b.hue, step: 1, lo: -60, hi: 60).rounded())
            let s = Int(roundStep(b.sat, step: 1, lo: -100, hi: 100).rounded())
            let l = Int(roundStep(b.lum, step: 1, lo: -100, hi: 100).rounded())
            if abs(h) >= 3 || abs(s) >= 4 || abs(l) >= 4 {
                qHSL[i].hue = Double(h); qHSL[i].sat = Double(s); qHSL[i].lum = Double(l)
                hslDict[bandNames[i]] = ["hue": h, "sat": s, "lum": l]
            }
        }
        if !hslDict.isEmpty {
            q.hsl = qHSL
            plan["hsl"] = hslDict
        }

        // 三段颜色分级（仅保留饱和度 >= 3 或明度偏移 >= 3 的色轮）
        var gradeDict: [String: [String: Int]] = [:]
        func quantizeGrade(_ g: ColorGrade) -> (ColorGrade, [String: Int])? {
            let h = Int(roundStep(g.hue, step: 1, lo: 0, hi: 360).rounded())
            let s = Int(roundStep(g.sat, step: 1, lo: 0, hi: 100).rounded())
            let l = Int(roundStep(g.lum, step: 1, lo: -100, hi: 100).rounded())
            guard s >= 3 || abs(l) >= 3 else { return nil }
            var out = ColorGrade(); out.hue = Double(h); out.sat = Double(s); out.lum = Double(l)
            return (out, ["hue": h, "sat": s, "lum": l])
        }
        if let (g, d) = quantizeGrade(solved.gradeShadow) { q.gradeShadow = g; gradeDict["shadows"] = d }
        if let (g, d) = quantizeGrade(solved.gradeMid)    { q.gradeMid = g;    gradeDict["midtones"] = d }
        if let (g, d) = quantizeGrade(solved.gradeHigh)   { q.gradeHigh = g;   gradeDict["highlights"] = d }
        if !gradeDict.isEmpty { plan["grading"] = gradeDict }

        return (plan, q)
    }

    private static func defaultSummary(for p: EditParams) -> String {
        var parts: [String] = []
        if p.exposure >= 0.15 { parts.append("提亮整体曝光") }
        else if p.exposure <= -0.15 { parts.append("适当压低曝光") }
        if p.contrast >= 6 { parts.append("增强影调反差") }
        else if p.contrast <= -6 { parts.append("柔化画面反差") }
        if p.highlights <= -10 { parts.append("收回高光细节") }
        if p.shadows >= 10 { parts.append("抬升暗部层次") }
        if p.temperature >= 6 { parts.append("微调暖色温") }
        else if p.temperature <= -6 { parts.append("微调冷色温") }
        if p.vibrance >= 6 || p.saturation >= 6 { parts.append("丰富色彩表现") }
        else if p.vibrance <= -6 || p.saturation <= -6 { parts.append("收敛色彩饱和") }
        if !p.gradeShadow.isNeutral || !p.gradeHigh.isNeutral { parts.append("配合三段色彩分级定调") }
        if parts.isEmpty { return "微调画面明暗与色彩平衡，呈现自然耐看的成片观感。" }
        return parts.prefix(4).joined(separator: "，") + "。"
    }

    // MARK: - 图像缩放与渲染质量指标（SSIM & OKLab ΔE）

    private static func resizeToLongEdge(_ img: CIImage, maxEdge: CGFloat) -> CIImage {
        let e = img.extent
        let zeroed = (e.minX != 0 || e.minY != 0)
            ? img.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
            : img
        let long = max(zeroed.extent.width, zeroed.extent.height)
        guard long > maxEdge, long > 1 else { return zeroed }
        let s = maxEdge / long
        return zeroed.transformed(by: CGAffineTransform(scaleX: s, y: s))
    }

    private static func resizeToMatch(_ img: CIImage, size: CGSize) -> CIImage {
        let e = img.extent
        let zeroed = (e.minX != 0 || e.minY != 0)
            ? img.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
            : img
        let sx = size.width / max(zeroed.extent.width, 1)
        let sy = size.height / max(zeroed.extent.height, 1)
        return zeroed.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
            .cropped(to: CGRect(origin: .zero, size: size))
    }

    // An offline metric must give the same result when the arguments are
    // exchanged. Use the same color space and working precision without
    // sharing the preview renderer or depending on GPU sampling order.
    private static let metricContext = CIContext(options: [
        .useSoftwareRenderer: true,
        .workingColorSpace: Engine.workingColorSpace,
        .workingFormat: CIFormat.RGBAf,
        .cacheIntermediates: false
    ])

    static func compareImages(_ a: CIImage, _ b: CIImage) -> (ssim: Double, deltaE: Double, shadowMeanA: Double) {
        let side: CGFloat = 256
        // Round the common grid once. Transform both images onto it, including
        // the first, so odd aspect ratios cannot drift by a fractional row.
        let ea = resizeToLongEdge(a, maxEdge: side).extent
        let eb = resizeToLongEdge(b, maxEdge: side).extent
        let w = max(8, Int(min(ea.width, eb.width).rounded()))
        let h = max(8, Int(min(ea.height, eb.height).rounded()))
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        let sa = resizeToMatch(a, size: rect.size)
        let sb = resizeToMatch(b, size: rect.size)

        var bufA = [UInt8](repeating: 0, count: w * h * 4)
        var bufB = [UInt8](repeating: 0, count: w * h * 4)
        metricContext.render(sa, toBitmap: &bufA, rowBytes: w * 4, bounds: rect, format: .RGBA8, colorSpace: Engine.srgb)
        metricContext.render(sb, toBitmap: &bufB, rowBytes: w * 4, bounds: rect, format: .RGBA8, colorSpace: Engine.srgb)

        let px = w * h
        var lumaA = [Double](repeating: 0, count: px)
        var lumaB = [Double](repeating: 0, count: px)
        var sumDE = 0.0
        var shASum = 0.0
        var shCount = 0

        func toLin(_ u: UInt8) -> Double {
            let v = Double(u) / 255.0
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        func rgbToOKLab(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
            let l = cbrt(max(0, 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b))
            let m = cbrt(max(0, 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b))
            let s = cbrt(max(0, 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b))
            let L = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s
            let A = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
            let B = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
            return (L, A, B)
        }

        for i in 0..<px {
            let o = i * 4
            let ra = Double(bufA[o]) / 255.0, ga = Double(bufA[o+1]) / 255.0, ba = Double(bufA[o+2]) / 255.0
            let rb = Double(bufB[o]) / 255.0, gb = Double(bufB[o+1]) / 255.0, bb = Double(bufB[o+2]) / 255.0
            lumaA[i] = 0.2126 * ra + 0.7152 * ga + 0.0722 * ba
            lumaB[i] = 0.2126 * rb + 0.7152 * gb + 0.0722 * bb
            let la = rgbToOKLab(toLin(bufA[o]), toLin(bufA[o+1]), toLin(bufA[o+2]))
            let lb = rgbToOKLab(toLin(bufB[o]), toLin(bufB[o+1]), toLin(bufB[o+2]))
            if la.0 < 0.38 {
                shASum += la.1
                shCount += 1
            }
            let dL = la.0 - lb.0, dA = la.1 - lb.1, dB = la.2 - lb.2
            sumDE += sqrt(dL * dL + dA * dA + dB * dB) * 100.0
        }

        // 8×8 分块平均 SSIM（亮度通道）
        let bs = 8
        let c1 = 0.01 * 0.01, c2 = 0.03 * 0.03
        var ssimSum = 0.0
        // Include the partial bottom and right blocks, weighted by their true area.
        var y = 0
        while y < h {
            var x = 0
            while x < w {
                let bw = min(bs, w - x), bh = min(bs, h - y)
                var ma = 0.0, mb = 0.0
                for dy in 0..<bh {
                    let row = (y + dy) * w + x
                    for dx in 0..<bw { ma += lumaA[row + dx]; mb += lumaB[row + dx] }
                }
                let invN = 1.0 / Double(bw * bh)
                ma *= invN; mb *= invN
                var va = 0.0, vb = 0.0, cov = 0.0
                for dy in 0..<bh {
                    let row = (y + dy) * w + x
                    for dx in 0..<bw {
                        let da = lumaA[row + dx] - ma, db = lumaB[row + dx] - mb
                        va += da * da; vb += db * db; cov += da * db
                    }
                }
                va *= invN; vb *= invN; cov *= invN
                let num = (2 * ma * mb + c1) * (2 * cov + c2)
                let den = (ma * ma + mb * mb + c1) * (va + vb + c2)
                ssimSum += (num / max(den, 1e-9)) * Double(bw * bh)
                x += bs
            }
            y += bs
        }
        let meanSSIM = ssimSum / Double(px)
        let shadowMeanA = shCount > 0 ? shASum / Double(shCount) : 0
        return (meanSSIM, sumDE / Double(max(px, 1)), shadowMeanA)
    }

    // MARK: - 无头渲染评估 DPO 候选响应

    private static func stripJSONFences(_ text: String) -> String {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```"),
           let first = cleaned.firstIndex(of: "\n"),
           let last = cleaned.range(of: "```", options: .backwards),
           last.lowerBound > first {
            return String(cleaned[cleaned.index(after: first)..<last.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return cleaned
    }

    private static func parseJSONDict(_ text: String) -> [String: Any]? {
        let s = stripJSONFences(text)
        guard let data = s.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return obj
    }

    private static func applyPhotoAIPlanJSON(_ plan: [String: Any], to base: EditParams) -> EditParams? {
        guard let summary = plan["summary"] as? String, !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let adj = plan["adjustments"] as? [String: Any],
              let masksArr = plan["masks"] as? [[String: Any]], masksArr.count <= 4 else {
            return nil
        }

        let keyPaths: [String: WritableKeyPath<EditParams, Double>] = [
            "blacks": \.blacks, "caAmount": \.caAmount, "calibShadowTint": \.calibShadowTint,
            "clarity": \.clarity, "contrast": \.contrast, "contrastPivot": \.contrastPivot,
            "dehaze": \.dehaze, "denoise": \.denoise, "denoiseColor": \.denoiseColor,
            "exposure": \.exposure, "gradeBalance": \.gradeBalance, "gradeBlend": \.gradeBlend,
            "grain": \.grain, "grainSize": \.grainSize, "halation": \.halation,
            "halationRadius": \.halationRadius, "halationThreshold": \.halationThreshold,
            "hdrLimit": \.hdrLimit, "highlightRolloff": \.highlightRolloff,
            "highlights": \.highlights, "purpleFringe": \.purpleFringe, "refineSat": \.refineSat,
            "saturation": \.saturation, "shadows": \.shadows, "sharpen": \.sharpen,
            "sharpenDetail": \.sharpenDetail, "sharpenMask": \.sharpenMask,
            "sharpenRadius": \.sharpenRadius, "temperature": \.temperature,
            "texture": \.texture, "tint": \.tint, "vibrance": \.vibrance,
            "vignette": \.vignette, "vignetteStart": \.vignetteStart, "whites": \.whites
        ]
        var p = base
        for (k, rawVal) in adj {
            guard let kp = keyPaths[k], let num = rawVal as? NSNumber,
                  !(CFGetTypeID(num) == CFBooleanGetTypeID()) else {
                return nil
            }
            let v = num.doubleValue
            guard v.isFinite else { return nil }
            p[keyPath: kp] = v
        }

        if let curves = plan["curves"] as? [String: Any] {
            let curvePaths: [String: WritableKeyPath<EditParams, ToneCurve>] = [
                "rgb": \.curve, "luma": \.lumaCurve, "red": \.curveR, "green": \.curveG, "blue": \.curveB
            ]
            for (ch, ptsAny) in curves {
                guard let kp = curvePaths[ch], let rawPts = ptsAny as? [[Any]], (2...9).contains(rawPts.count) else {
                    return nil
                }
                var pts: [[Double]] = []
                for pair in rawPts {
                    guard pair.count == 2, let nx = pair[0] as? NSNumber, let ny = pair[1] as? NSNumber else { return nil }
                    let x = nx.doubleValue, y = ny.doubleValue
                    guard x.isFinite, y.isFinite, (0...1).contains(x), (0...1).contains(y) else { return nil }
                    pts.append([x, y])
                }
                guard pts.first?[0] == 0, pts.last?[0] == 1 else { return nil }
                for i in 1..<pts.count where pts[i][0] - pts[i - 1][0] < 0.006 || pts[i][1] < pts[i - 1][1] {
                    return nil
                }
                p[keyPath: kp] = ToneCurve(points: pts)
            }
        }

        if let hsl = plan["hsl"] as? [String: Any] {
            let bandNames = ["red", "orange", "yellow", "green", "aqua", "blue", "purple", "magenta"]
            for (band, valsAny) in hsl {
                guard let idx = bandNames.firstIndex(of: band), let vals = valsAny as? [String: Any] else { return nil }
                var b = p.hsl[idx]
                for (k, vAny) in vals {
                    guard let n = vAny as? NSNumber else { return nil }
                    let v = n.doubleValue
                    guard v.isFinite else { return nil }
                    switch k {
                    case "hue": guard (-60...60).contains(v) else { return nil }; b.hue = v
                    case "sat": guard (-100...100).contains(v) else { return nil }; b.sat = v
                    case "lum": guard (-100...100).contains(v) else { return nil }; b.lum = v
                    default: return nil
                    }
                }
                p.hsl[idx] = b
            }
        }

        if let grading = plan["grading"] as? [String: Any] {
            let gPaths: [String: WritableKeyPath<EditParams, ColorGrade>] = [
                "shadows": \.gradeShadow, "midtones": \.gradeMid, "highlights": \.gradeHigh
            ]
            for (band, valsAny) in grading {
                guard let kp = gPaths[band], let vals = valsAny as? [String: Any] else { return nil }
                var g = p[keyPath: kp]
                for (k, vAny) in vals {
                    guard let n = vAny as? NSNumber else { return nil }
                    let v = n.doubleValue
                    guard v.isFinite else { return nil }
                    switch k {
                    case "hue": guard (0...360).contains(v) else { return nil }; g.hue = v
                    case "sat": guard (0...100).contains(v) else { return nil }; g.sat = v
                    case "lum": guard (-100...100).contains(v) else { return nil }; g.lum = v
                    default: return nil
                    }
                }
                p[keyPath: kp] = g
            }
        }

        let localPaths: [String: WritableKeyPath<LocalAdjust, Double>] = [
            "exposure": \.exposure, "contrast": \.contrast, "highlights": \.highlights,
            "shadows": \.shadows, "whites": \.whites, "blacks": \.blacks,
            "temperature": \.temperature, "tint": \.tint, "saturation": \.saturation,
            "texture": \.texture, "clarity": \.clarity, "dehaze": \.dehaze,
            "sharpen": \.sharpen, "denoise": \.denoise
        ]
        let brightnessKeys: Set<String> = ["exposure", "highlights", "shadows", "whites", "blacks"]
        for mDict in masksArr {
            guard let kindStr = mDict["kind"] as? String,
                  let kind = MaskKind(rawValue: kindStr),
                  [.subject, .person, .foreground, .linear, .radial, .luminanceRange].contains(kind),
                  let mAdj = mDict["adjustments"] as? [String: Any] else {
                return nil
            }
            var m = Mask()
            m.kind = kind
            m.name = "AI · " + ((mDict["name"] as? String) ?? kind.label)
            let target = mDict["target"] as? String
            let brightness = mDict["brightness"] as? String
            if target == "subject" || target == "background" {
                guard [.person, .subject, .foreground].contains(kind) else { return nil }
                m.inverted = (target == "background")
            } else {
                m.inverted = (mDict["inverted"] as? Bool) ?? false
            }
            if target == "highlights" || target == "shadows" {
                guard kind == .luminanceRange else { return nil }
                m.inverted = false
                m.lumLow = (target == "highlights") ? 0.65 : 0.0
                m.lumHigh = (target == "highlights") ? 1.0 : 0.35
                m.lumSoft = 0.15
            } else if let geom = mDict["geometry"] as? [String: Any] {
                for (gk, gvAny) in geom {
                    guard let gn = gvAny as? NSNumber else { return nil }
                    let gv = gn.doubleValue
                    guard gv.isFinite, (0...1).contains(gv) else { return nil }
                    switch gk {
                    case "x0": m.x0 = gv
                    case "y0": m.y0 = gv
                    case "x1": m.x1 = gv
                    case "y1": m.y1 = gv
                    case "radiusX": m.radiusX = gv
                    case "radiusY": m.radiusY = gv
                    case "feather": m.feather = gv
                    case "lumLow": m.lumLow = gv
                    case "lumHigh": m.lumHigh = gv
                    case "lumSoft": m.lumSoft = gv
                    default: return nil
                    }
                }
                if kind == .linear { m.gradientVersion = 2 }
                if kind == .radial { m.gradientVersion = 1 }
            }
            for (lk, lvAny) in mAdj {
                guard let lkp = localPaths[lk], let ln = lvAny as? NSNumber else { return nil }
                var lv = ln.doubleValue
                guard lv.isFinite else { return nil }
                if brightnessKeys.contains(lk) {
                    if brightness == "brighten" { lv = abs(lv) }
                    else if brightness == "darken" { lv = -abs(lv) }
                    else if brightness == "unchanged" && lv != 0 { return nil }
                }
                m.adjust[keyPath: lkp] = lv
            }
            if !m.adjust.isNeutral { p.masks.append(m) }
        }
        return p
    }

    private static func resolveURL(_ rawPath: String?, imageRoot: URL?) -> URL? {
        guard let rawPath, !rawPath.isEmpty else { return nil }
        if rawPath.hasPrefix("/") {
            return URL(fileURLWithPath: rawPath)
        }
        if let imageRoot {
            return imageRoot.appendingPathComponent(rawPath)
        }
        return URL(fileURLWithPath: rawPath)
    }

    static func scoreCandidates(candPath: URL, outPath: URL, imageRoot: URL?, maxEdge: CGFloat) throws {
        let content = try String(contentsOf: candPath, encoding: .utf8)
        let lines = content.split(separator: "\n", omittingEmptySubsequences: true)
        var outLines: [String] = []
        var totalRendered = 0

        for (idx, lineSub) in lines.enumerated() {
            autoreleasepool {
                guard let lineData = String(lineSub).data(using: .utf8),
                      var record = (try? JSONSerialization.jsonObject(with: lineData)) as? [String: Any] else {
                    return
                }
                let srcURL = resolveURL(record["sourcePath"] as? String, imageRoot: imageRoot)
                    ?? resolveURL(record["image"] as? String, imageRoot: imageRoot)
                guard let srcURL, FileManager.default.fileExists(atPath: srcURL.path),
                      let rawSrc = Engine.decode(srcURL) else {
                    fputs("WARN [\(idx+1)/\(lines.count)] missing/undecodable source image\n", stderr)
                    if let data = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]),
                       let txt = String(data: data, encoding: .utf8) {
                        outLines.append(txt)
                    }
                    return
                }
                let src = resizeToLongEdge(rawSrc, maxEdge: maxEdge)

                var tgtOpt: CIImage? = nil
                if let tgtURL = resolveURL(record["targetPath"] as? String, imageRoot: imageRoot),
                   FileManager.default.fileExists(atPath: tgtURL.path),
                   let rawTgt = Engine.decode(tgtURL) {
                    tgtOpt = resizeToMatch(rawTgt, size: src.extent.size)
                } else if let refText = record["reference"] as? String,
                          let refDict = parseJSONDict(refText),
                          let refParams = applyPhotoAIPlanJSON(refDict, to: EditParams()) {
                    tgtOpt = Engine.render(src, refParams)
                }

                guard let tgt = tgtOpt else {
                    if let data = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]),
                       let txt = String(data: data, encoding: .utf8) {
                        outLines.append(txt)
                    }
                    return
                }

                let initCmp = compareImages(src, tgt)
                let initDE = round3(initCmp.deltaE)
                if record["initialDeltaE"] == nil {
                    record["initialDeltaE"] = initDE
                }

                var updatedCands: [[String: Any]] = []
                if let cands = record["candidates"] as? [[String: Any]] {
                    for var cand in cands {
                        if let resp = cand["response"] as? String,
                           let planDict = parseJSONDict(resp),
                           let candParams = applyPhotoAIPlanJSON(planDict, to: EditParams()) {
                            let rendered = Engine.render(src, candParams)
                            let cmp = compareImages(rendered, tgt)
                            cand["metrics"] = [
                                "metricVersion": metricVersion,
                                "initialDeltaE": initDE,
                                "renderedDeltaE": round3(cmp.deltaE),
                                "renderedSSIM": round4(cmp.ssim),
                                "shadowMeanA": round4(cmp.shadowMeanA)
                            ]
                            totalRendered += 1
                        } else {
                            cand.removeValue(forKey: "metrics")
                            cand["renderError"] = "invalid_or_unapplicable_plan"
                        }
                        updatedCands.append(cand)
                    }
                    record["candidates"] = updatedCands
                }

                if let data = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]),
                   let txt = String(data: data, encoding: .utf8) {
                    outLines.append(txt)
                }
            }
        }

        try FileManager.default.createDirectory(at: outPath.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (outLines.joined(separator: "\n") + (outLines.isEmpty ? "" : "\n")).write(to: outPath, atomically: true, encoding: .utf8)
        print("SCORED: rows=\(outLines.count) renderedCandidates=\(totalRendered) -> \(outPath.path)")
    }

    private static func saveJPEG(_ img: CIImage, to url: URL, quality: CGFloat) -> Bool {
        guard let cg = Engine.ctx.createCGImage(img, from: img.extent, format: .RGBA8, colorSpace: Engine.srgb),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            return false
        }
        CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(dest)
    }

    private static func sanitizeID(_ s: String) -> String {
        String(s.map { ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") ? $0 : "_" })
    }
    private static func round1(_ v: Double) -> Double { (v * 10).rounded() / 10 }
    private static func round3(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
    private static func round4(_ v: Double) -> Double { (v * 10000).rounded() / 10000 }
}
