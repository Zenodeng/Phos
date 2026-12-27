import Foundation
import CoreGraphics
import ImageIO
import Vision

/// 零 AppKit 批量人脸检测工具：用 Apple Vision 为 Kaggle 训练数据集中所有唯一源图提取主脸归一化坐标框，
/// 确保训练阶段使用的 `face_box` 与 macOS 端侧 `NeuralAestheticEngine` 运行时 100% 同源。
@main
enum ExtractFaceBoxes {
    static func main() throws {
        let args = CommandLine.arguments
        func arg(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        guard let inPath = arg("--input"), let outPath = arg("--output") else {
            fputs("Usage: phos-extract-faces --input paths.json --output face_boxes.json\n", stderr)
            exit(2)
        }

        let paths = try JSONDecoder().decode([String].self, from: Data(contentsOf: URL(fileURLWithPath: inPath)))
        let total = paths.count
        var results = Array<[Double]>(repeating: [0, 0, 0, 0, 0], count: total)
        let lock = NSLock()
        let progressLock = NSLock()
        var done = 0

        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 384,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCache: false
        ]

        let workers = min(4, max(2, ProcessInfo.processInfo.activeProcessorCount / 2))
        let group = DispatchGroup()
        let sem = DispatchSemaphore(value: workers)
        let queue = DispatchQueue(label: "phos.extract.faces", attributes: .concurrent)

        for idx in 0..<total {
            sem.wait()
            group.enter()
            queue.async {
                defer {
                    sem.signal()
                    group.leave()
                }
                let box: [Double] = autoreleasepool {
                    let url = URL(fileURLWithPath: paths[idx])
                    guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                          let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary) else {
                        return [0, 0, 0, 0, 0]
                    }
                    let req = VNDetectFaceRectanglesRequest()
                    try? VNImageRequestHandler(cgImage: cg, options: [:]).perform([req])
                    let valid = (req.results ?? []).filter { $0.boundingBox.height >= 0.04 }
                    guard let main = valid.max(by: {
                        ($0.boundingBox.width * $0.boundingBox.height) < ($1.boundingBox.width * $1.boundingBox.height)
                    }) else {
                        return [0, 0, 0, 0, 0]
                    }
                    let bb = main.boundingBox
                    return [
                        1.0,
                        (Double(bb.minX) * 10000).rounded() / 10000,
                        (Double(bb.minY) * 10000).rounded() / 10000,
                        (Double(bb.width) * 10000).rounded() / 10000,
                        (Double(bb.height) * 10000).rounded() / 10000,
                    ]
                }
                lock.lock()
                results[idx] = box
                lock.unlock()

                progressLock.lock()
                done += 1
                if done % 1000 == 0 || done == total {
                    print("FACE_EXTRACT \(done)/\(total)")
                    fflush(stdout)
                }
                progressLock.unlock()
            }
        }
        group.wait()

        var dict: [String: [Double]] = [:]
        dict.reserveCapacity(total)
        for idx in 0..<total {
            dict[paths[idx]] = results[idx]
        }
        let data = try JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys])
        try data.write(to: URL(fileURLWithPath: outPath), options: .atomic)
        let hits = results.filter { $0[0] > 0.5 }.count
        print("FACE_DONE total=\(total) detected=\(hits) -> \(outPath)")
    }
}
