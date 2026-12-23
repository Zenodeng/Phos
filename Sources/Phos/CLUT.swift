import Foundation
import CoreImage
import CoreGraphics

// CLUT 支持：HALD CLUT（PNG/TIF）+ .cube 3D LUT
//
// HALD 约定（已用 RawTherapee 的身份文件实测验证）：
//   图像边长 S，立方体边长 N，满足 S*S == N*N*N
//   索引 idx = r + g*N + b*N*N，像素位于 (idx % S, idx / S)
//
// .cube 约定（Adobe / DaVinci Resolve 标准）：
//   LUT_3D_SIZE N，随后 N^3 行 "R G B"，同样是 R 变化最快
//   即 idx = r + g*N + b*N*N —— 与 HALD 同序，可直接三线性插值重采样
//
// 两条路径产出的都是同一份 CIColorCube 数据：
//   Core Image 的 cubeDimension 上限低于 144，所以统一重采样到 64 级。
//   strength 直接烘进立方体（以恒等映射为基准插值），省一次混合。

final class CLUTLibrary: ObservableObject {
    // CLUTLibrary 内部所有状态（BoundedCache、listCache）都用 NSLock 自保护，
    // 且 Engine 渲染管线在非 MainActor 上下文访问 shared，所以不能在类上加 @MainActor。
    // 这里用 Swift 6 引入的 nonisolated(unsafe) 精确标记：跳过编译器的全局静态字段并发检查，
    // 把安全责任交给类内部的锁。**不要**改成 @unchecked Sendable 在类上——那是更宽松的承诺，
    // 而我们这里只是声明静态字段的安全性，不覆盖整个类。
    nonisolated(unsafe) static let shared = CLUTLibrary()

    var root: URL {
        let configured = UserDefaults.standard.string(forKey: "clutDirectory") ?? ""
        if !configured.isEmpty {
            return URL(fileURLWithPath: (configured as NSString).expandingTildeInPath)
        }
        return URL(fileURLWithPath: NSString("~/Documents/RawTherapee/HaldCLUT").expandingTildeInPath)
    }

    private let cache = BoundedCache<String, Data>(capacity: 12)
    private struct HaldPixels {
        let side: Int
        let dimension: Int
        let bytes: [UInt8]
    }
    /// .cube 解析结果：size^3 * 3 个分量，按 idx = r + g*N + b*N*N 排列
    struct CubeLUT {
        let size: Int
        let values: [Float]
        let domainMin: (Double, Double, Double)
        let domainMax: (Double, Double, Double)
    }
    private let imageCache = BoundedCache<String, HaldPixels>(capacity: 2)
    private let cubeCache = BoundedCache<String, CubeLUT>(capacity: 6)
    private let listLock = NSLock()
    private var listCache: [String]?
    private var listRoot: String?
    private var listGeneration = 0
    private let cubeDim = 64

    private static let haldExtensions: Set<String> = ["png", "tif", "tiff"]

    /// 列出所有可用 CLUT（相对根目录的路径，便于存进参数里）
    func list() -> [String] {
        let directory = root
        listLock.lock()
        if let listCache, listRoot == directory.path { listLock.unlock(); return listCache }
        let generation = listGeneration
        listLock.unlock()
        // Directory and file I/O must never hold the cache lock: refresh stays responsive.
        var out: [String] = []
        // 解析 root 上的符号链接（macOS 的 /var -> /private/var、iCloud 下的 Documents 等），
        // 否则 enumerator 给出的路径与 root 前缀对不上，相对路径会算错。
        let resolvedRoot = directory.resolvingSymlinksInPath()
        let rootPath = resolvedRoot.path
        if let e = FileManager.default.enumerator(at: resolvedRoot,
            includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) {
            for case let u as URL in e {
                let ext = u.pathExtension.lowercased()
                if ext == "cube" {
                    // 只收 3D LUT：1D 的 CIColorCube 吃不下，列出来也只会选了没反应
                    if Self.is3DCube(u) { out.append(relative(u, rootPath: rootPath)) }
                } else if Self.haldExtensions.contains(ext) {
                    out.append(relative(u, rootPath: rootPath))
                }
            }
        }
        out.sort { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        listLock.lock()
        if generation == listGeneration { listCache = out; listRoot = directory.path }
        listLock.unlock()
        return out
    }

    private func relative(_ u: URL, rootPath: String) -> String {
        let p = u.resolvingSymlinksInPath().path
        if p.hasPrefix(rootPath + "/") {
            return String(p.dropFirst(rootPath.count + 1))
        }
        return u.lastPathComponent
    }

    /// 支持导入的 LUT 扩展名
    static let supportedExtensions: Set<String> = ["cube", "png", "tif", "tiff"]

    /// 将外部 .cube 或 HALD LUT 导入到 `~/Documents/RawTherapee/HaldCLUT/我的LUT/已导入/` 并返回相对路径。
    @discardableResult
    func importLUT(from sourceURL: URL) throws -> String {
        let ext = sourceURL.pathExtension.lowercased()
        guard Self.supportedExtensions.contains(ext) else {
            throw NSError(domain: "Phos.CLUT", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "仅支持 .cube、.png、.tif、.tiff 格式 LUT"])
        }
        if ext == "cube" {
            guard Self.is3DCube(sourceURL), Self.parseCube(url: sourceURL) != nil else {
                throw NSError(domain: "Phos.CLUT", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "未能解析为有效的 3D .cube LUT 文件"])
            }
        }
        let targetDir = root.appendingPathComponent("我的LUT/已导入", isDirectory: true)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        let baseName = sourceURL.deletingPathExtension().lastPathComponent
        var destURL = targetDir.appendingPathComponent(sourceURL.lastPathComponent)
        if FileManager.default.fileExists(atPath: destURL.path),
           (try? Data(contentsOf: sourceURL)) != (try? Data(contentsOf: destURL)) {
            var n = 2
            while FileManager.default.fileExists(atPath: destURL.path) {
                destURL = targetDir.appendingPathComponent("\(baseName)-\(n).\(ext)")
                n += 1
            }
        }
        if !FileManager.default.fileExists(atPath: destURL.path) {
            try FileManager.default.copyItem(at: sourceURL, to: destURL)
        }
        invalidate()
        let rootPath = root.resolvingSymlinksInPath().path
        let resolvedDest = destURL.resolvingSymlinksInPath()
        return relative(resolvedDest, rootPath: rootPath)
    }

    /// 轻量嗅探：只读文件头，确认是 3D LUT（LUT_1D_SIZE 的不要）
    private static func is3DCube(_ url: URL) -> Bool {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? fh.close() }
        let head = (try? fh.read(upToCount: 16384)) ?? Data()
        guard let rawText = String(data: head, encoding: .utf8)
                ?? String(data: head, encoding: .isoLatin1) else { return false }
        let upper = rawText.replacingOccurrences(of: "\u{FEFF}", with: "").uppercased()
        return upper.contains("LUT_3D_SIZE") && !upper.contains("LUT_1D_SIZE")
    }

    func invalidate() {
        listLock.lock()
        listCache = nil
        listRoot = nil
        listGeneration &+= 1
        listLock.unlock()
        cache.removeAll()
        imageCache.removeAll()
        cubeCache.removeAll()
    }

    /// 生成一个 CIColorCube 滤镜；strength 直接烘进立方体里，省一次混合
    func cubeFilter(name: String, strength: Double) -> CIFilter? {
        guard !name.isEmpty, strength > 0 else { return nil }
        let key = "\(name)|\(round(strength * 100))"
        let data: Data
        if let d = cache[key] {
            data = d
        } else {
            guard let d = buildCube(name: name, strength: strength) else { return nil }
            cache[key] = d
            data = d
        }
        guard let f = CIFilter(name: "CIColorCube") else { return nil }
        f.setValue(cubeDim, forKey: "inputCubeDimension")
        f.setValue(data, forKey: "inputCubeData")
        f.setValue(true, forKey: "inputExtrapolate")
        return f
    }

    /// 交互与渲染统一加速路径：LUT 本体只按 100% 强度构建并缓存 1 份 64³ 数据，
    /// `strength` 滑杆拖动时在 sRGB 感知域由 GPU 做线性混合，完全消除 CPU 重建立方体卡顿。
    func apply(to linearImage: CIImage, name: String, strength: Double,
               highlightProtect: Bool, useMetal: Bool) -> CIImage {
        let clamped = min(max(strength, 0), 1)
        guard !name.isEmpty, clamped > 0.0001,
              let f = cubeFilter(name: name, strength: 1.0) else { return linearImage }
        let shaped = (useMetal && highlightProtect) ? MetalPreLUTShaperKernel.apply(linearImage) : linearImage
        let srgbIn = shaped.applyingFilter("CILinearToSRGBToneCurve")
        f.setValue(srgbIn, forKey: kCIInputImageKey)
        guard let lutOut = f.outputImage else { return linearImage }
        if clamped < 0.999 {
            let blended = srgbIn.applyingFilter("CIDissolveTransition", parameters: [
                kCIInputTargetImageKey: lutOut,
                kCIInputTimeKey: NSNumber(value: clamped)
            ]).cropped(to: linearImage.extent)
            return blended.applyingFilter("CISRGBToneCurveToLinear")
        }
        return lutOut.applyingFilter("CISRGBToneCurveToLinear")
    }

    private func pixels(name: String) -> HaldPixels? {
        if let cached = imageCache[name] { return cached }
        let url = root.appendingPathComponent(name)
        guard let img = CIImage(contentsOf: url) else { return nil }
        let S = Int(img.extent.width)
        guard S > 0, abs(img.extent.width - img.extent.height) < 1 else { return nil }
        let N = Int(round(pow(Double(S) * Double(S), 1.0 / 3.0)))
        guard N * N * N == S * S else { return nil }

        // 把整张 CLUT 渲染成 RGBA8
        var buf = [UInt8](repeating: 0, count: S * S * 4)
        Engine.ctx.render(img, toBitmap: &buf, rowBytes: S * 4, bounds: img.extent,
                          format: .RGBA8, colorSpace: Engine.srgb)
        let pixels = HaldPixels(side: S, dimension: N, bytes: buf)
        imageCache[name] = pixels
        return pixels
    }

    private func buildCube(name: String, strength: Double) -> Data? {
        let url = root.appendingPathComponent(name)
        if url.pathExtension.lowercased() == "cube" {
            return buildCubeData(fromCube: url, strength: strength)
        }
        guard let pixels = pixels(name: name) else { return nil }
        let S = pixels.side, N = pixels.dimension, buf = pixels.bytes
        let D = cubeDim
        let lastD = Double(D - 1)
        let lastN = Double(N - 1)
        var out = [Float](repeating: 0, count: D * D * D * 4)

        for b in 0..<D {
            let fb = Double(b) / lastD
            for g in 0..<D {
                let fg = Double(g) / lastD
                for r in 0..<D {
                    let fr = Double(r) / lastD
                    let ri = Int((fr * lastN).rounded())
                    let gi = Int((fg * lastN).rounded())
                    let bi = Int((fb * lastN).rounded())
                    let idx = ri + gi * N + bi * N * N
                    let px = idx % S
                    let py = idx / S
                    let o = (py * S + px) * 4
                    let dst = (b * D * D + g * D + r) * 4
                    for c in 0..<3 {
                        let clutV = Double(buf[o + c]) / 255.0
                        let srcV = c == 0 ? fr : (c == 1 ? fg : fb)
                        out[dst + c] = Float(srcV + (clutV - srcV) * strength)
                    }
                    out[dst + 3] = 1
                }
            }
        }
        return out.withUnsafeBytes { Data($0) }
    }

    // MARK: - .cube

    /// 解析 .cube 文本（Adobe / Resolve 标准 3D LUT）。
    ///
    /// 编码用 Latin-1 兜底：不少中文 LUT 的注释行是 GBK，UTF-8 解不动整个文件，
    /// 但数值行全是 ASCII，Latin-1 一定读得下来；中文注释行本来就被跳过。
    static func parseCube(url: URL) -> CubeLUT? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard let text = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .isoLatin1) else { return nil }

        var size = 0
        var values: [Float] = []
        var domainMin = (0.0, 0.0, 0.0)
        var domainMax = (1.0, 1.0, 1.0)
        let trimChars = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}"))
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let noComment = rawLine.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
            let line = noComment.trimmingCharacters(in: trimChars)
            if line.isEmpty { continue }
            let upper = line.uppercased()
            if upper.hasPrefix("TITLE") || upper.hasPrefix("LUT_1D_SIZE") { continue }
            if upper.hasPrefix("LUT_3D_SIZE") {
                let parts = line.split(whereSeparator: { $0.isWhitespace })
                size = parts.last.flatMap { Int($0) } ?? 0
                guard (2...256).contains(size) else { return nil }
                values.reserveCapacity(min(data.count, size * size * size * 3))
                continue
            }
            if upper.hasPrefix("DOMAIN_MIN") {
                let parts = line.split(whereSeparator: { $0.isWhitespace })
                if parts.count >= 4, let x = Double(parts[1]), let y = Double(parts[2]), let z = Double(parts[3]) {
                    domainMin = (x, y, z)
                }
                continue
            }
            if upper.hasPrefix("DOMAIN_MAX") {
                let parts = line.split(whereSeparator: { $0.isWhitespace })
                if parts.count >= 4, let x = Double(parts[1]), let y = Double(parts[2]), let z = Double(parts[3]) {
                    domainMax = (x, y, z)
                }
                continue
            }
            let parts = line.split(whereSeparator: { $0.isWhitespace })
            if parts.count == 3,
               let r = Float(parts[0]), let g = Float(parts[1]), let b = Float(parts[2]) {
                values.append(r); values.append(g); values.append(b)
            }
        }
        guard size > 1, values.count == size * size * size * 3 else { return nil }
        return CubeLUT(size: size, values: values, domainMin: domainMin, domainMax: domainMax)
    }

    /// 把 .cube 三线性插值重采样到 64 级，strength 以恒等映射为基准烘进立方体
    /// （与 HALD 路径同构，所以两条路出来的观感一致）
    private func buildCubeData(fromCube url: URL, strength: Double) -> Data? {
        let lut: CubeLUT
        if let cached = cubeCache[url.path] {
            lut = cached
        } else {
            guard let parsed = Self.parseCube(url: url) else { return nil }
            cubeCache[url.path] = parsed
            lut = parsed
        }
        let N = lut.size
        let D = cubeDim
        let lastD = Double(D - 1)
        let lastN = Double(N - 1)
        var out = [Float](repeating: 0, count: D * D * D * 4)

        let domMinR = lut.domainMin.0, domMinG = lut.domainMin.1, domMinB = lut.domainMin.2
        let domSpanR = max(lut.domainMax.0 - domMinR, 1e-6)
        let domSpanG = max(lut.domainMax.1 - domMinG, 1e-6)
        let domSpanB = max(lut.domainMax.2 - domMinB, 1e-6)

        lut.values.withUnsafeBufferPointer { vals in
            for b in 0..<D {
                let fb = Double(b) / lastD
                let nb = min(max((fb - domMinB) / domSpanB, 0), 1)
                let cb = nb * lastN
                let b0 = Int(cb), b1 = min(b0 + 1, N - 1)
                let tb = cb - Double(b0)
                for g in 0..<D {
                    let fg = Double(g) / lastD
                    let ng = min(max((fg - domMinG) / domSpanG, 0), 1)
                    let cg = ng * lastN
                    let g0 = Int(cg), g1 = min(g0 + 1, N - 1)
                    let tg = cg - Double(g0)
                    for r in 0..<D {
                        let fr = Double(r) / lastD
                        let nr = min(max((fr - domMinR) / domSpanR, 0), 1)
                        let cr = nr * lastN
                        let r0 = Int(cr), r1 = min(r0 + 1, N - 1)
                        let tr = cr - Double(r0)

                        // 8 个角显式展开：这层循环跑 64^3 次，数组字面量会有分配开销
                        let i000 = (r0 + g0 * N + b0 * N * N) * 3
                        let i100 = (r1 + g0 * N + b0 * N * N) * 3
                        let i010 = (r0 + g1 * N + b0 * N * N) * 3
                        let i110 = (r1 + g1 * N + b0 * N * N) * 3
                        let i001 = (r0 + g0 * N + b1 * N * N) * 3
                        let i101 = (r1 + g0 * N + b1 * N * N) * 3
                        let i011 = (r0 + g1 * N + b1 * N * N) * 3
                        let i111 = (r1 + g1 * N + b1 * N * N) * 3

                        let w000 = (1 - tr) * (1 - tg) * (1 - tb)
                        let w100 = tr * (1 - tg) * (1 - tb)
                        let w010 = (1 - tr) * tg * (1 - tb)
                        let w110 = tr * tg * (1 - tb)
                        let w001 = (1 - tr) * (1 - tg) * tb
                        let w101 = tr * (1 - tg) * tb
                        let w011 = (1 - tr) * tg * tb
                        let w111 = tr * tg * tb

                        let dst = (b * D * D + g * D + r) * 4
                        let vR = w000 * Double(vals[i000]) + w100 * Double(vals[i100])
                               + w010 * Double(vals[i010]) + w110 * Double(vals[i110])
                               + w001 * Double(vals[i001]) + w101 * Double(vals[i101])
                               + w011 * Double(vals[i011]) + w111 * Double(vals[i111])
                        let vG = w000 * Double(vals[i000 + 1]) + w100 * Double(vals[i100 + 1])
                               + w010 * Double(vals[i010 + 1]) + w110 * Double(vals[i110 + 1])
                               + w001 * Double(vals[i001 + 1]) + w101 * Double(vals[i101 + 1])
                               + w011 * Double(vals[i011 + 1]) + w111 * Double(vals[i111 + 1])
                        let vB = w000 * Double(vals[i000 + 2]) + w100 * Double(vals[i100 + 2])
                               + w010 * Double(vals[i010 + 2]) + w110 * Double(vals[i110 + 2])
                               + w001 * Double(vals[i001 + 2]) + w101 * Double(vals[i101 + 2])
                               + w011 * Double(vals[i011 + 2]) + w111 * Double(vals[i111 + 2])
                        // .cube 允许负值 / >1（HDR 调色），cube data 里裁回 [0,1]
                        out[dst] = Float(fr + (min(max(vR, 0), 1) - fr) * strength)
                        out[dst + 1] = Float(fg + (min(max(vG, 0), 1) - fg) * strength)
                        out[dst + 2] = Float(fb + (min(max(vB, 0), 1) - fb) * strength)
                        out[dst + 3] = 1
                    }
                }
            }
        }
        return out.withUnsafeBytes { Data($0) }
    }
}
