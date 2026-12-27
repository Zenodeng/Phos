import Foundation
import CoreImage
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Phase 2B 辅助校验工具：
/// 对指定源图列表应用 `params_52` 对应的真实 `Engine.render` 管线，输出 `256x256` 输入与参考渲染 PNG，
/// 供 `Scripts/aesthetic_base/verify_diff_renderer.py` 验证 PyTorch 可微 Phos 渲染层的像素级对齐精度。
@main
enum DiffRendererOracle {

    struct CaseSpec: Decodable {
        let id: String
        let source: String
        let params52: [Double]
    }

    static func main() throws {
        let args = CommandLine.arguments
        func arg(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        guard let specPath = arg("--cases"), let outDirPath = arg("--out-dir") else {
            fputs("Usage: phos-diff-oracle --cases cases.json --out-dir out_dir\n", stderr)
            exit(2)
        }

        let cases = try JSONDecoder().decode([CaseSpec].self, from: Data(contentsOf: URL(fileURLWithPath: specPath)))
        let outDir = URL(fileURLWithPath: outDirPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        for item in cases {
            autoreleasepool {
                guard let raw = Engine.decode(URL(fileURLWithPath: item.source)) else {
                    fputs("WARN: decode failed \(item.id)\n", stderr)
                    return
                }
                let side: CGFloat = 256
                let ext = raw.extent
                let src256 = raw.cropped(to: ext)
                    .transformed(by: CGAffineTransform(translationX: -ext.minX, y: -ext.minY))
                    .transformed(by: CGAffineTransform(scaleX: side / max(ext.width, 1),
                                                       y: side / max(ext.height, 1)))
                    .cropped(to: CGRect(x: 0, y: 0, width: side, height: side))

                let params = decodeParams52(item.params52)
                let rendered = Engine.render(src256, params, forExport: true, useStageCache: false)
                    .cropped(to: CGRect(x: 0, y: 0, width: side, height: side))

                _ = savePNG(src256, to: outDir.appendingPathComponent("\(item.id)_src.png"))
                _ = savePNG(rendered, to: outDir.appendingPathComponent("\(item.id)_ref.png"))
            }
        }
        print("ORACLE_DONE count=\(cases.count) metal=\(MetalEngine.shared.isAvailable)")
    }

    private static func decodeParams52(_ v: [Double]) -> EditParams {
        var p = EditParams()
        guard v.count >= 52 else { return p }
        func clamp(_ x: Double, _ lo: Double, _ hi: Double) -> Double { min(max(x, lo), hi) }

        p.exposure = clamp(v[0], -2.5, 2.5)
        p.temperature = clamp(v[1], -55, 55)
        p.tint = clamp(v[2], -45, 45)
        p.contrast = clamp(v[3], -60, 60)
        p.contrastPivot = clamp(v[4], -30, 30)
        p.highlightRolloff = clamp(v[5], 0, 60)
        p.highlights = clamp(v[6], -80, 80)
        p.shadows = clamp(v[7], -80, 80)
        p.whites = clamp(v[8], -60, 60)
        p.blacks = clamp(v[9], -60, 60)
        p.vibrance = clamp(v[10], -45, 45)
        p.saturation = clamp(v[11], -35, 35)

        let xs = [0.0, 0.25, 0.5, 0.75, 1.0]
        var pts: [[Double]] = []
        var prevY = 0.0
        for (i, x) in xs.enumerated() {
            let y = clamp(max(prevY, v[12 + i]), 0, 1)
            pts.append([x, y])
            prevY = y
        }
        p.lumaCurve = ToneCurve(points: pts)

        func decodeGrade(_ baseIdx: Int) -> ColorGrade {
            let gx = v[baseIdx]
            let gy = v[baseIdx + 1]
            let sat = clamp(hypot(gx, gy), 0, 100)
            var hue = 0.0
            if sat >= 0.5 {
                let raw = atan2(gy, gx) * 180.0 / .pi
                let w = raw.truncatingRemainder(dividingBy: 360.0)
                hue = w < 0 ? w + 360.0 : w
            }
            var g = ColorGrade(hue: hue, sat: sat)
            g.lum = clamp(v[baseIdx + 2], -100, 100)
            return g
        }
        p.gradeShadow = decodeGrade(17)
        p.gradeMid = decodeGrade(20)
        p.gradeHigh = decodeGrade(23)
        p.gradeBlend = clamp(v[26], 0, 100)
        p.gradeBalance = clamp(v[27], -100, 100)

        for b in 0..<8 {
            let idx = 28 + b * 3
            p.hsl[b].hue = clamp(v[idx], -60, 60)
            p.hsl[b].sat = clamp(v[idx + 1], -100, 100)
            p.hsl[b].lum = clamp(v[idx + 2], -100, 100)
        }
        return p
    }

    private static func savePNG(_ image: CIImage, to url: URL) -> Bool {
        guard let cg = Engine.ctx.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: Engine.srgb),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            return false
        }
        CGImageDestinationAddImage(dest, cg, nil)
        return CGImageDestinationFinalize(dest)
    }
}
