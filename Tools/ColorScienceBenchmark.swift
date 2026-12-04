import Foundation
import CoreImage
import CoreGraphics
import Metal

@main
struct ColorScienceBenchmark {
    struct CheckRecord: Codable {
        let id: String
        let title: String
        let passed: Bool
        let detail: String
    }

    struct Report: Codable {
        let suite: String
        let timestamp: String
        let metalAvailable: Bool
        let shaderKernelCount: Int
        let workingFormat: String
        let checks: [CheckRecord]
        let passedCount: Int
        let totalCount: Int
        let allPassed: Bool
    }

    static func makeFloatPixelImage(_ r: Float, _ g: Float, _ b: Float, width: Int = 32, height: Int = 32) -> CIImage {
        var buf = [Float](repeating: 0, count: width * height * 4)
        for i in 0..<(width * height) {
            let o = i * 4
            buf[o] = r; buf[o + 1] = g; buf[o + 2] = b; buf[o + 3] = 1.0
        }
        let data = buf.withUnsafeBytes { Data($0) }
        return CIImage(
            bitmapData: data,
            bytesPerRow: width * 16,
            size: CGSize(width: width, height: height),
            format: .RGBAf,
            colorSpace: Engine.workingColorSpace
        )
    }

    static func sampleCenterFloat(_ image: CIImage, width: Int = 32, height: Int = 32) -> [Float] {
        var px = [Float](repeating: 0, count: 4)
        Engine.ctx.render(
            image,
            toBitmap: &px,
            rowBytes: 16,
            bounds: CGRect(x: width / 2, y: height / 2, width: 1, height: 1),
            format: .RGBAf,
            colorSpace: Engine.workingColorSpace
        )
        return px
    }

    static func hueAngleDeg(_ rgb: [Float]) -> Double {
        let r = Double(rgb[0]), g = Double(rgb[1]), b = Double(rgb[2])
        let mx = max(r, max(g, b)), mn = min(r, min(g, b))
        let d = mx - mn
        guard d > 1e-6 else { return 0 }
        var h: Double
        if mx == r { h = ((g - b) / d).truncatingRemainder(dividingBy: 6.0) }
        else if mx == g { h = (b - r) / d + 2.0 }
        else { h = (r - g) / d + 4.0 }
        h *= 60.0
        if h < 0 { h += 360.0 }
        return h
    }

    static func circularHueDelta(_ a: Double, _ b: Double) -> Double {
        let diff = abs(a - b).truncatingRemainder(dividingBy: 360.0)
        return min(diff, 360.0 - diff)
    }

    static func main() throws {
        let outPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : nil
        var records: [CheckRecord] = []

        func record(_ id: String, _ title: String, _ cond: Bool, _ detail: String) {
            records.append(CheckRecord(id: id, title: title, passed: cond, detail: detail))
            print("\(cond ? "PASS" : "FAIL") [\(id)] \(title): \(detail)")
        }

        // 1. Metal 32-bit 浮点管线与 OpenDRT 着色器就绪
        let kernelCount = MetalEngine.allKernelNames().count
        let metalOK = MetalEngine.shared.isAvailable && MetalEngine.shared.compileError == nil && MetalEngine.shared.selfTestAllPipelines()
        record("pipeline_32bit", "Metal 32-bit 浮点与 26 个内核编译就绪",
               metalOK && kernelCount == 26 && MetalContrastAgXKernel.outputFormat == .RGBAf && MetalOpenDRTKernel.outputFormat == .RGBAf,
               "kernels=\(kernelCount), Metal=\(metalOK), format=RGBAf")

        // 2. 32-bit 暗部精细量化区分（0.00040 vs 0.00055 在经过场景曝光管线后保持线性精度分离）
        let darkA = makeFloatPixelImage(0.00040, 0.00040, 0.00040)
        let darkB = makeFloatPixelImage(0.00055, 0.00055, 0.00055)
        var pDark = EditParams()
        pDark.exposure = 2.0
        let outDarkA = sampleCenterFloat(Engine.render(darkA, pDark))
        let outDarkB = sampleCenterFloat(Engine.render(darkB, pDark))
        let darkRatio = Double(outDarkB[0] - outDarkA[0])
        record("shadow_32bit_precision", "32-bit 浮点极暗部线性精度无阶梯合并",
               darkRatio > 0.0005 && outDarkA[0] > 0.001,
               String(format: "outA=%.6f, outB=%.6f, delta=%.6f", outDarkA[0], outDarkB[0], darkRatio))

        // 3. OpenDRT 0.18 中灰跨峰值亮度锚定一致性（SDR 100 nits vs HDR 1000 nits）
        var pDRT = EditParams()
        pDRT.colorScience = .sceneOpenDRT
        let midGray = makeFloatPixelImage(0.18, 0.18, 0.18)
        let midSDR = sampleCenterFloat(Engine.render(midGray, pDRT, targetPeakNits: 100.0))
        let midHDR = sampleCenterFloat(Engine.render(midGray, pDRT, targetPeakNits: 1000.0))
        let anchorDiff = abs(midHDR[0] - midSDR[0])
        record("midgray_anchor", "0.18 中灰跨峰值（100 vs 1000 nits）锚定稳定",
               midSDR[0] > 0.10 && midSDR[0] < 0.16 && anchorDiff < 0.04,
               String(format: "SDR_100nit=%.4f, HDR_1000nit=%.4f, diff=%.4f", midSDR[0], midHDR[0], anchorDiff))

        // 4. 16 档线性灰阶（-6 EV ... +8 EV）严格单调递增且高光不硬裁
        var sdrValues: [Float] = []
        var hdrValues: [Float] = []
        for ev in -6...8 {
            let lin = Float(0.18 * pow(2.0, Double(ev)))
            let patch = makeFloatPixelImage(lin, lin, lin)
            sdrValues.append(sampleCenterFloat(Engine.render(patch, pDRT, targetPeakNits: 100.0))[0])
            hdrValues.append(sampleCenterFloat(Engine.render(patch, pDRT, targetPeakNits: 1000.0))[0])
        }
        var sdrMono = true, hdrMono = true
        for i in 1..<sdrValues.count {
            if sdrValues[i] <= sdrValues[i - 1] { sdrMono = false }
            if hdrValues[i] <= hdrValues[i - 1] { hdrMono = false }
        }
        let sdrPlus6 = sdrValues[12] // +6 EV
        let sdrPlus8 = sdrValues[14] // +8 EV
        let hdrPlus8 = hdrValues[14]
        record("tonescale_monotonic", "15 档宽动态灰阶（-6 EV ~ +8 EV）严格单调且 +8 EV 无硬裁平台",
               sdrMono && hdrMono && sdrPlus6 < 0.98 && sdrPlus8 > sdrPlus6 && hdrPlus8 > 4.0,
               String(format: "sdrMono=%@, hdrMono=%@, SDR(+6EV)=%.4f, SDR(+8EV)=%.4f, HDR(+8EV)=%.3f",
                      "\(sdrMono)", "\(hdrMono)", sdrPlus6, sdrPlus8, hdrPlus8))

        // 5. 高饱和极端过曝（+4.5 EV）颜色抗偏折与向白柔和收敛
        let extremeColors: [(String, [Float], Double)] = [
            ("Red",   [4.0, 0.15, 0.15], 30.0),
            ("Green", [0.15, 4.0, 0.15], 30.0),
            ("Blue",  [0.15, 0.15, 4.0], 35.0),
            ("Amber", [4.0, 2.20, 0.10], 25.0)
        ]
        var maxHueShift = 0.0
        var allBounded = true
        for (_, rgb, maxAllowed) in extremeColors {
            let inHue = hueAngleDeg(rgb)
            let out = sampleCenterFloat(Engine.render(makeFloatPixelImage(rgb[0], rgb[1], rgb[2]), pDRT, targetPeakNits: 100.0))
            let outHue = hueAngleDeg(out)
            let dHue = circularHueDelta(inHue, outHue)
            maxHueShift = max(maxHueShift, dHue)
            if dHue > maxAllowed || out[0] < 0 || out[1] < 0 || out[2] < 0 || out[0] > 1.001 || out[1] > 1.001 || out[2] > 1.001 {
                allBounded = false
            }
        }
        record("highlight_chroma_stability", "极端过曝强饱和色高光向白收敛与色相抗偏折",
               allBounded,
               String(format: "maxHueShift=%.2f deg, boundedInSDR=%@", maxHueShift, "\(allBounded)"))

        // 6. Gain Map HDR 导出的 SDR 底图优势（OpenDRT 100 nits vs 硬裁 CIColorClamp）
        let brightA = makeFloatPixelImage(1.6, 1.5, 1.4)
        let brightB = makeFloatPixelImage(3.8, 3.6, 3.3)
        let clampA = sampleCenterFloat(brightA.applyingFilter("CIColorClamp"))[0]
        let clampB = sampleCenterFloat(brightB.applyingFilter("CIColorClamp"))[0]
        let drtSdrA = sampleCenterFloat(Engine.render(brightA, pDRT, targetPeakNits: 100.0))[0]
        let drtSdrB = sampleCenterFloat(Engine.render(brightB, pDRT, targetPeakNits: 100.0))[0]
        let clampSep = clampB - clampA
        let drtSep = drtSdrB - drtSdrA
        record("gainmap_sdr_headroom", "OpenDRT 100-nit SDR 底图相比硬裁 CIColorClamp 保留真实高光梯度",
               clampSep < 0.001 && drtSep > 0.04,
               String(format: "CIColorClamp_sep=%.5f, OpenDRT_SDR_sep=%.4f (%.4f -> %.4f)",
                      clampSep, drtSep, drtSdrA, drtSdrB))

        let passedCount = records.filter(\.passed).count
        let report = Report(
            suite: "Phos Color Science & OpenDRT Benchmark",
            timestamp: ISO8601DateFormatter().string(from: Date()),
            metalAvailable: MetalEngine.shared.isAvailable,
            shaderKernelCount: kernelCount,
            workingFormat: "CIFormat.RGBAf (32-bit float linear)",
            checks: records,
            passedCount: passedCount,
            totalCount: records.count,
            allPassed: passedCount == records.count
        )
        if let outPath {
            let data = try JSONEncoder().encode(report)
            let obj = try JSONSerialization.jsonObject(with: data)
            let pretty = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])
            try pretty.write(to: URL(fileURLWithPath: outPath))
        }
        guard report.allPassed else {
            exit(1)
        }
    }
}
