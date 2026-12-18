import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// 零 App 体积增量的程序化练习样张生成器：
/// 仅在用户点击「载入练习样张」或开启新手导览时按需写出 3 张 16-bit TIFF 至
/// `~/Library/Application Support/Phos/DemoPhotos/`（已存在则直接复用）。
enum DemoPhotoFactory {
    static var demoDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Phos/DemoPhotos", isDirectory: true)
    }

    static let sampleNames = [
        "01-霞光雪山-大光比.tif",
        "02-建筑立面-倾斜校直.tif",
        "03-24色卡与影调阶梯.tif"
    ]

    static func ensureDemoFolder() throws -> URL {
        let dir = demoDirectory
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let w = 1440, h = 960
        let specs: [(name: String, generator: (Int, Int) -> [UInt16])] = [
            (sampleNames[0], generateAlpineSunset),
            (sampleNames[1], generateTiltedArchitecture),
            (sampleNames[2], generateColorCheckerAndRamp)
        ]

        for (name, gen) in specs {
            let dest = dir.appendingPathComponent(name)
            if fm.fileExists(atPath: dest.path),
               let attrs = try? fm.attributesOfItem(atPath: dest.path),
               let sz = attrs[.size] as? Int64, sz > 100_000 {
                continue
            }
            let pixels = gen(w, h)
            try write16BitTIFF(pixels: pixels, width: w, height: h, to: dest)
        }
        return dir
    }

    /// 检查练习样张目录是否已存在用户编辑旁档（用于「用全新副本重来 / 继续上次练习」判断）。
    static func hasSavedEdits(in dir: URL) -> Bool {
        sampleNames.contains { !BridgeFolderStore.existingSidecarURLs(for: dir.appendingPathComponent($0)).isEmpty }
    }

    /// Move only the demo's companions. A failed restart must leave the previous session usable.
    @discardableResult
    static func archiveExistingSidecars(in dir: URL) throws -> URL? {
        let fm = FileManager.default
        let existing = sampleNames.flatMap { BridgeFolderStore.existingSidecarURLs(for: dir.appendingPathComponent($0)) }
        guard !existing.isEmpty else { return nil }
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd-HHmmss"
        let backupDir = dir.deletingLastPathComponent()
            .appendingPathComponent("DemoPhotoBackups/\(df.string(from: Date()))-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
        var moves: [(URL, URL)] = []
        do {
            for file in existing {
                let dest = backupDir.appendingPathComponent(file.lastPathComponent)
                try fm.moveItem(at: file, to: dest)
                moves.append((file, dest))
            }
            return backupDir
        } catch {
            for (file, dest) in moves.reversed() {
                try? fm.moveItem(at: dest, to: file)
            }
            throw error
        }
    }

    private static func write16BitTIFF(pixels: [UInt16], width: Int, height: Int, to url: URL) throws {
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB) else { return }
        let data = pixels.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return }
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
        guard let cg = CGImage(
            width: width, height: height,
            bitsPerComponent: 16, bitsPerPixel: 64,
            bytesPerRow: width * 8,
            space: srgb, bitmapInfo: bitmapInfo,
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        ) else { return }

        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.tiff.identifier as CFString, 1, nil) else {
            throw NSError(domain: "Phos.Demo", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法创建练习样张"])
        }
        let props: [CFString: Any] = [
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFMake: "Phos Studio",
                kCGImagePropertyTIFFModel: "Phos Synthetic 16-bit Sample",
                kCGImagePropertyTIFFSoftware: "Phos Demo Generator"
            ],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifLensModel: "Phos 35mm f/2.0 Virtual",
                kCGImagePropertyExifISOSpeedRatings: [100]
            ]
        ]
        CGImageDestinationAddImage(dest, cg, props as CFDictionary)
        if !CGImageDestinationFinalize(dest) {
            throw NSError(domain: "Phos.Demo", code: 2, userInfo: [NSLocalizedDescriptionKey: "写出练习样张失败"])
        }
    }

    private static func encodeSRGB16(_ lin: Double) -> UInt16 {
        let clamped = min(max(lin, 0.0), 1.0)
        let srgb = clamped <= 0.0031308 ? clamped * 12.92 : (1.055 * pow(clamped, 1.0 / 2.4) - 0.055)
        return UInt16((min(max(srgb, 0.0), 1.0) * 65535.0).rounded())
    }

    /// 样张 1：大光比日落雪山与湖面倒影（适合体验 OpenDRT、自动影调、选择天空蒙版与胶片印片）
    private static func generateAlpineSunset(width w: Int, height h: Int) -> [UInt16] {
        var out = [UInt16](repeating: 65535, count: w * h * 4)
        let sunX = Double(w) * 0.68
        let sunY = Double(h) * 0.30
        let horizonY = Double(h) * 0.54
        for y in 0..<h {
            let ny = Double(y) / Double(h)
            for x in 0..<w {
                let nx = Double(x) / Double(w)
                let ridge = horizonY - 125.0 * exp(-pow((nx - 0.28) * 5.2, 2))
                    - 165.0 * exp(-pow((nx - 0.62) * 4.5, 2))
                    + 22.0 * sin(nx * 28.0) + 11.0 * cos(nx * 61.0)
                let distSun = hypot(Double(x) - sunX, Double(y) - sunY) / Double(h)
                let sunGlow = 2.4 * exp(-distSun * 9.5) + 0.55 * exp(-distSun * 2.8)

                var r = 0.0, g = 0.0, b = 0.0
                if Double(y) < ridge {
                    // 高动态日落天空 + 太阳高光
                    let t = min(max(Double(y) / horizonY, 0.0), 1.0)
                    r = 0.14 + 0.52 * pow(t, 1.4) + sunGlow * 1.15
                    g = 0.21 + 0.25 * pow(t, 1.7) + sunGlow * 0.72
                    b = 0.58 - 0.24 * t + sunGlow * 0.35
                } else if Double(y) < horizonY {
                    // 雪山阴坡与迎光面
                    let slope = sin(nx * 44.0 + ny * 18.0)
                    let snow = slope > 0.05 ? 0.55 : 0.18
                    let warm = max(0.0, slope) * 0.35
                    r = snow * (0.85 + warm) + sunGlow * 0.22
                    g = snow * (0.82 + warm * 0.55) + sunGlow * 0.14
                    b = snow * 0.96 + 0.04
                } else {
                    // 湖面倒影 + 近景暗部森林剪影
                    let wave = 0.015 * sin(ny * 190.0 + nx * 16.0)
                    let refDist = hypot(Double(x) - sunX, (horizonY * 2.0 - Double(y)) - sunY) / Double(h)
                    let refGlow = 1.1 * exp(-refDist * 6.5)
                    let treeMask = ny > 0.78 && sin(nx * 95.0) + 0.4 * cos(nx * 210.0) > 0.15
                    if treeMask {
                        r = 0.012; g = 0.022; b = 0.016
                    } else {
                        r = 0.08 + wave + refGlow * 0.95
                        g = 0.12 + wave + refGlow * 0.56
                        b = 0.24 + refGlow * 0.28
                    }
                }
                let o = (y * w + x) * 4
                out[o] = encodeSRGB16(r)
                out[o + 1] = encodeSRGB16(g)
                out[o + 2] = encodeSRGB16(b)
            }
        }
        return out
    }

    /// 样张 2：带有 3.6° 倾斜的建筑外立面（适合体验自动水平、刻度尺防黑角裁剪与透视校正）
    private static func generateTiltedArchitecture(width w: Int, height h: Int) -> [UInt16] {
        var out = [UInt16](repeating: 65535, count: w * h * 4)
        let angle = 3.6 * .pi / 180.0
        let ca = cos(angle), sa = sin(angle)
        let cx = Double(w) * 0.5, cy = Double(h) * 0.5
        for y in 0..<h {
            for x in 0..<w {
                let dx = Double(x) - cx, dy = Double(y) - cy
                let rx = dx * ca - dy * sa + cx
                let ry = dx * sa + dy * ca + cy

                var r = 0.0, g = 0.0, b = 0.0
                if ry < Double(h) * 0.24 {
                    let t = max(0.0, min(1.0, ry / (Double(h) * 0.24)))
                    r = 0.18 + 0.12 * t
                    g = 0.40 + 0.18 * t
                    b = 0.82 - 0.10 * t
                } else {
                    let gx = Int(floor(rx / 72.0))
                    let gy = Int(floor((ry - Double(h) * 0.24) / 86.0))
                    let lx = (rx.truncatingRemainder(dividingBy: 72.0) + 72.0).truncatingRemainder(dividingBy: 72.0)
                    let ly = ((ry - Double(h) * 0.24).truncatingRemainder(dividingBy: 86.0) + 86.0).truncatingRemainder(dividingBy: 86.0)
                    let isWindow = lx > 14 && lx < 58 && ly > 16 && ly < 68 && gx >= 2 && gx <= 17 && gy >= 0 && gy <= 6
                    if isWindow {
                        let warmLit = ((gx * 7 + gy * 13) % 5 == 0)
                        r = warmLit ? 0.86 : 0.11
                        g = warmLit ? 0.64 : 0.18
                        b = warmLit ? 0.30 : 0.32
                    } else {
                        let stone = 0.32 + 0.03 * sin(rx * 0.08)
                        r = stone * 1.02; g = stone * 0.98; b = stone * 0.92
                    }
                }
                let o = (y * w + x) * 4
                out[o] = encodeSRGB16(r)
                out[o + 1] = encodeSRGB16(g)
                out[o + 2] = encodeSRGB16(b)
            }
        }
        return out
    }

    /// 样张 3：标准 Macbeth 24 色块与 11 级灰阶（适合体验白平衡吸管、HSL、点颜色与软打样）
    private static func generateColorCheckerAndRamp(width w: Int, height h: Int) -> [UInt16] {
        var out = [UInt16](repeating: 65535, count: w * h * 4)
        // 24 标准 sRGB 近似线性值
        let patches: [(Double, Double, Double)] = [
            (0.171, 0.082, 0.056), (0.521, 0.296, 0.205), (0.114, 0.201, 0.337), (0.095, 0.147, 0.051),
            (0.223, 0.212, 0.434), (0.125, 0.485, 0.397), (0.687, 0.191, 0.025), (0.072, 0.105, 0.376),
            (0.515, 0.084, 0.114), (0.107, 0.045, 0.141), (0.332, 0.485, 0.046), (0.761, 0.361, 0.021),
            (0.036, 0.054, 0.292), (0.068, 0.292, 0.063), (0.418, 0.037, 0.036), (0.831, 0.565, 0.011),
            (0.474, 0.082, 0.283), (0.010, 0.246, 0.386),
            (0.871, 0.871, 0.855), (0.591, 0.591, 0.591), (0.366, 0.366, 0.366),
            (0.184, 0.184, 0.184), (0.078, 0.078, 0.078), (0.026, 0.026, 0.026)
        ]

        let marginX = Double(w) * 0.10, marginY = Double(h) * 0.10
        let gridW = Double(w) * 0.80, gridH = Double(h) * 0.62
        let cellW = gridW / 6.0, cellH = gridH / 4.0

        for y in 0..<h {
            for x in 0..<w {
                var r = 0.055, g = 0.055, b = 0.058 // 中灰暗底框
                let fx = Double(x) - marginX, fy = Double(y) - marginY
                if fx >= 0 && fx < gridW && fy >= 0 && fy < gridH {
                    let col = min(5, Int(fx / cellW))
                    let row = min(3, Int(fy / cellH))
                    let lx = fx - Double(col) * cellW
                    let ly = fy - Double(row) * cellH
                    if lx > 10 && lx < cellW - 10 && ly > 10 && ly < cellH - 10 {
                        let p = patches[row * 6 + col]
                        r = p.0; g = p.1; b = p.2
                    }
                } else if Double(y) > Double(h) * 0.78 && Double(y) < Double(h) * 0.90 && fx >= 0 && fx < gridW {
                    let step = min(10, Int((fx / gridW) * 11.0))
                    let lum = pow(Double(step) / 10.0, 2.2)
                    r = lum; g = lum; b = lum
                }
                let o = (y * w + x) * 4
                out[o] = encodeSRGB16(r)
                out[o + 1] = encodeSRGB16(g)
                out[o + 2] = encodeSRGB16(b)
            }
        }
        return out
    }
}
