import Foundation
import CoreImage

@main
enum ColorMetricTest {
    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let compare = ColorMatchDataWorker.compareImages
        precondition(ColorMatchDataWorker.metricVersion == "oklab-grid-v2")
        for path in CommandLine.arguments.dropFirst(2) {
            let url = URL(fileURLWithPath: path)
            guard let a = Engine.decode(url), let b = Engine.decode(url) else { throw CocoaError(.fileReadCorruptFile) }
            let same = compare(a, b)
            precondition(same.deltaE == 0 && abs(same.ssim - 1) < 1e-10)
            print("PASS: F18", ColorMatchDataWorker.metricVersion, url.lastPathComponent,
                  Int(a.extent.width), Int(a.extent.height), "dE", same.deltaE, "SSIM", same.ssim)
        }
        let rect = CGRect(x: 0, y: 0, width: 17, height: 19)
        let black = CIImage(color: .black).cropped(to: rect)
        let corner = CIImage(color: .white).cropped(to: CGRect(x: 16, y: 18, width: 1, height: 1))
        let edge = compare(black, corner.composited(over: black))
        precondition(edge.deltaE > 0 && edge.ssim < 1)
        print("PASS: F18 partial corner block visible to both metrics")
        for (i, size) in [(1400, 933), (411, 615), (521, 321), (401, 401), (319, 115)].enumerated() {
            let rect = CGRect(x: 0, y: 0, width: size.0, height: size.1)
            let pixels = (0..<(size.0 * size.1)).map { UInt32(truncatingIfNeeded: ($0 &* 2654435761) ^ ($0 >> 7)) | 0xff000000 }
            let pattern = CIImage(bitmapData: pixels.withUnsafeBytes { Data($0) }, bytesPerRow: size.0 * 4,
                                  size: rect.size, format: .RGBA8, colorSpace: Engine.srgb)
            let url = root.appendingPathComponent("test-\(i).jpg")
            try Engine.ctx.writeJPEGRepresentation(of: pattern, to: url, colorSpace: Engine.srgb)
            guard let a = Engine.decode(url), let b = Engine.decode(url) else { throw CocoaError(.fileReadCorruptFile) }
            let same = compare(a, b)
            precondition(same.deltaE == 0 && abs(same.ssim - 1) < 1e-10)
            let changed = b.applyingFilter("CIExposureAdjust", parameters: ["inputEV": 0.6])
            for test in [changed, changed.transformed(by: CGAffineTransform(scaleX: 0.7, y: 1.1))] {
                let forward = compare(a, test), reverse = compare(test, a)
                precondition(forward.deltaE > 0.1 && forward.ssim < 1)
                FileHandle.standardError.write(Data("grid \(size) \(forward) \(reverse)\n".utf8))
                precondition(abs(forward.deltaE - reverse.deltaE) < 1e-9 && abs(forward.ssim - reverse.ssim) < 1e-9)
                // Reusing a lazy image graph across opposite comparison orders
                // used to change the quantized samples (notably at 521 × 321).
                if size.0 == 521 {
                    for _ in 0..<6 {
                        let again = compare(a, test)
                        let swapped = compare(test, a)
                        precondition(again.ssim == forward.ssim && again.deltaE == forward.deltaE)
                        precondition(swapped.ssim == forward.ssim && swapped.deltaE == forward.deltaE)
                    }
                }
            }
            print("PASS: F18 \(size.0)x\(size.1) JPEG identity, perturbation, order and unequal sizes")
        }
    }
}
