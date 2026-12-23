import Foundation
import Compression

/// 纯 Swift 可选 34 款精选胶片 LUT 安装管理器（零 Python 依赖、零 .app 体积膨胀、零命令行操作）。
/// 支持 HTTP Range 按需分片拉取大型官方 ZIP（RawTherapee / IWLTBAP，总流量仅约 30–40 MB）、
/// 多 CDN 候选源与实场 Cineon Log → sRGB 33³ `.cube` 重采样烘焙。
final class FilmLUTHub: @unchecked Sendable {
    static let shared = FilmLUTHub()

    struct InstallResult: Sendable {
        let written: Int
        let skipped: Int
        let failedItems: [String]

        var summary: String {
            guard failedItems.isEmpty else {
                return L10n.tr("胶片包未全部安装，新增 \(written) 款。已下载的可以使用，请重试以补全。") + "\n" + failedItems.joined(separator: "\n")
            }
            return L10n.tr("精选胶片 LUT 安装完成：新增 \(written) 款，跳过 \(skipped) 款")
        }
    }

    static let totalCuratedCount = 34

    private static let rawTherapeeZipURL = URL(string: "https://rawtherapee.com/shared/HaldCLUT.zip")!
    private static let sowerbyZipURL = URL(string: "https://blog.sowerby.me/LUTs/Fujifilm-XTrans-III.zip")!
    private static let iwltbapZipURL = URL(string: "https://luts.iwltbap.com/free/LUTs_Color_Grading_Pack_(Free)_by_IWLTBAP.zip")!
    private static let pictureFXSpringURL = URL(string: "https://gmic.eu/color_presets/picturefx/clut/goldfx_spring_breeze.png")!
    private static let pictureFX800TURL = URL(string: "https://drive.google.com/uc?export=download&id=1wcHcKKY2AW6vK-2i5MuB1OJglQ-qU6yw")!

    private static let rawTherapeeItems: [(rel: String, zipPath: String)] = [
        ("常用推荐/Agfa Vista 200.png", "HaldCLUT/Color/Agfa/Agfa Vista 200.png"),
        ("常用推荐/Fuji 400H 2.png", "HaldCLUT/Color/Fuji/Fuji 400H 2.png"),
        ("常用推荐/Fuji Superia 400 2.png", "HaldCLUT/Color/Fuji/Fuji Superia 400 2.png"),
        ("常用推荐/Ilford HP5 2.png", "HaldCLUT/Black-and-White/Ilford/Ilford HP5 2.png"),
        ("常用推荐/Kodak Ektar 100.png", "HaldCLUT/Color/Kodak/Kodak Ektar 100.png"),
        ("常用推荐/Kodak Kodachrome 64.png", "HaldCLUT/Color/Kodak/Kodak Kodachrome 64.png"),
        ("常用推荐/Kodak Portra 400 2.png", "HaldCLUT/Color/Kodak/Kodak Portra 400 2.png"),
        ("常用推荐/Kodak T-Max 400.png", "HaldCLUT/Black-and-White/Kodak/Kodak T-Max 400.png"),
        ("01_日常与经典胶片/Kodak Portra 160 2.png", "HaldCLUT/Color/Kodak/Kodak Portra 160 2.png"),
        ("01_日常与经典胶片/Kodak Portra 400 NC 2.png", "HaldCLUT/Color/Kodak/Kodak Portra 400 NC 2.png"),
        ("01_日常与经典胶片/Kodak Portra 800 2.png", "HaldCLUT/Color/Kodak/Kodak Portra 800 2.png"),
        ("01_日常与经典胶片/Fuji Provia 100F.png", "HaldCLUT/Color/Fuji/Fuji Provia 100F.png"),
        ("01_日常与经典胶片/Fuji Velvia 50.png", "HaldCLUT/Color/Fuji/Fuji Velvia 50.png"),
        ("03_电影感与印片/TealOrange2.png", "HaldCLUT/Color/CreativePack-1/TealOrange2.png"),
        ("03_电影感与印片/BleachBypass2.png", "HaldCLUT/Color/CreativePack-1/BleachBypass2.png"),
        ("03_电影感与印片/DropBlues.png", "HaldCLUT/Color/CreativePack-1/DropBlues.png"),
        ("04_拍立得复古/Polaroid 690 3.png", "HaldCLUT/Color/Polaroid/Polaroid 690 3.png"),
        ("04_拍立得复古/Polaroid PX-70 3.png", "HaldCLUT/Color/Polaroid/Polaroid PX-70 3.png")
    ]

    private static let sowerbyItems: [(rel: String, baseName: String)] = [
        ("02_富士模拟/Fuji XTrans III - Classic Chrome.png", "Fuji XTrans III - Classic Chrome.png"),
        ("02_富士模拟/Fuji XTrans III - Pro Neg Hi.png", "Fuji XTrans III - Pro Neg Hi.png"),
        ("02_富士模拟/Fuji XTrans III - Velvia.png", "Fuji XTrans III - Velvia.png"),
        ("02_富士模拟/Fuji XTrans III - Acros.png", "Fuji XTrans III - Acros.png"),
        ("02_富士模拟/Fuji XTrans III - Acros+Ye.png", "Fuji XTrans III - Acros+Ye.png")
    ]

    private static let abpyItems: [(rel: String, subpath: String)] = [
        ("02_富士模拟/Fuji XTrans IV - Classic Neg (sRGB).cube", "provia%20conversion%20luts/Provia%20to%20Classic%20Neg%20sRGB.cube"),
        ("02_富士模拟/Fuji XTrans IV - Nostalgic Neg (sRGB).cube", "provia%20conversion%20luts/Provia%20to%20Nostalgic%20Neg%20sRGB.cube"),
        ("02_富士模拟/Fuji XTrans IV - Bleach Bypass (sRGB).cube", "provia%20conversion%20luts/Provia%20to%20Bleach%20Bypass%20sRGB.cube")
    ]

    private static let iwltbapItems: [(rel: String, suffixPath: String)] = [
        ("03_电影感与印片/IWLTBAP F-8700-V2-STD.cube", "01 - Standard/F-8700-V2-STD.cube"),
        ("03_电影感与印片/IWLTBAP Aspen - Standard.cube", "08 - Bonus/Aspen/IWLTBAP Aspen - Standard.cube"),
        ("03_电影感与印片/IWLTBAP Sedona - Standard.cube", "08 - Bonus/Sedona/IWLTBAP Sedona - Standard.cube"),
        ("03_电影感与印片/IWLTBAP Humble - Standard.cube", "08 - Bonus/Humble/IWLTBAP Humble - Standard.cube")
    ]

    private static let imnzTargets: [(srcPath: String, outRel: String, title: String)] = [
        ("Film%20Looks/Rec709%20Kodak%202383%20D65.cube", "03_电影感与印片/Kodak 2383 D65 (sRGB适配).cube", "Kodak 2383 D65 (sRGB adapted)"),
        ("Film%20Looks/Rec709%20Fujifilm%203513DI%20D65.cube", "03_电影感与印片/Fujifilm 3513DI D65 (sRGB适配).cube", "Fujifilm 3513DI D65 (sRGB adapted)")
    ]

    static func expectedRelativePaths(includeIWLTBAP: Bool = true) -> [String] {
        var rels = rawTherapeeItems.map(\.rel)
            + ["01_日常与经典胶片/PictureFX GoldFX Spring Breeze.png"]
            + sowerbyItems.map(\.rel)
            + abpyItems.map(\.rel)
            + imnzTargets.map(\.outRel)
            + ["03_电影感与印片/PictureFX CineStill 800T v2.cube"]
        if includeIWLTBAP {
            rels += iwltbapItems.map(\.rel)
        }
        return rels
    }

    var installedCuratedCount: Int {
        let root = CLUTLibrary.shared.root
        let fm = FileManager.default
        return Self.expectedRelativePaths(includeIWLTBAP: true).filter {
            fm.fileExists(atPath: root.appendingPathComponent($0).path)
        }.count
    }

    func installAll(
        preferChinaMirror: Bool = true,
        includeIWLTBAP: Bool = true,
        overwrite: Bool = false,
        progress: @escaping @Sendable (String) -> Void
    ) async throws -> InstallResult {
        let destRoot = CLUTLibrary.shared.root
        let fm = FileManager.default
        try fm.createDirectory(at: destRoot, withIntermediateDirectories: true)

        var written = 0
        var skipped = 0
        var failedItems: [String] = []
        var completed = 0
        let total = includeIWLTBAP ? 34 : 30

        func exists(_ rel: String) -> Bool {
            !overwrite && fm.fileExists(atPath: destRoot.appendingPathComponent(rel).path)
        }

        func save(_ rel: String, data: Data) throws {
            try Task.checkCancellation()
            let full = destRoot.appendingPathComponent(rel)
            try fm.createDirectory(at: full.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: full.path) && !overwrite {
                skipped += 1
                return
            }
            try data.write(to: full, options: .atomic)
            written += 1
        }

        // 1) RawTherapee (HTTP Range 18 items)
        progress("正在连接 RawTherapee 官方仓库（按需分片提取 18 款）…")
        let pendingRT = Self.rawTherapeeItems.filter { !exists($0.rel) }
        if pendingRT.isEmpty {
            skipped += Self.rawTherapeeItems.count
            completed += Self.rawTherapeeItems.count
        } else {
            do {
                let archive = try await RemoteZipReader.open(url: Self.rawTherapeeZipURL)
                for item in Self.rawTherapeeItems {
                    try Task.checkCancellation()
                    completed += 1
                    if exists(item.rel) { skipped += 1; continue }
                    progress("[\(completed)/\(total)] 提取 \(URL(fileURLWithPath: item.rel).lastPathComponent)…")
                    if let data = try await archive.readEntry(named: item.zipPath), Self.isValidPNG(data) {
                        try save(item.rel, data: data)
                    } else {
                        failedItems.append(item.rel)
                    }
                }
                if let readme = try? await archive.readEntry(named: "HaldCLUT/README.txt") {
                    try? readme.write(to: destRoot.appendingPathComponent("README.txt"), options: .atomic)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failedItems.append("RawTherapee 合集: \(error.localizedDescription)")
                completed += Self.rawTherapeeItems.count
            }
        }

        // 2) Stuart Sowerby X-Trans III (5 items)
        progress("[\(min(completed, total))/\(total)] 正在获取富士 X-Trans III 模拟（5 款）…")
        let pendingSW = Self.sowerbyItems.filter { !exists($0.rel) }
        if pendingSW.isEmpty {
            skipped += Self.sowerbyItems.count
            completed += Self.sowerbyItems.count
        } else {
            do {
                let archive = try await RemoteZipReader.open(url: Self.sowerbyZipURL)
                for item in Self.sowerbyItems {
                    try Task.checkCancellation()
                    completed += 1
                    if exists(item.rel) { skipped += 1; continue }
                    progress("[\(completed)/\(total)] 提取 \(URL(fileURLWithPath: item.rel).lastPathComponent)…")
                    if let data = try await archive.readEntry(matchingSuffix: "/\(item.baseName)", exactFallback: item.baseName),
                       Self.isValidPNG(data) {
                        try save(item.rel, data: data)
                    } else {
                        failedItems.append(item.rel)
                    }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failedItems.append("Sowerby 富士合集: \(error.localizedDescription)")
                completed += Self.sowerbyItems.count
            }
        }

        // 3) abpy X-Trans IV (3 items)
        for item in Self.abpyItems {
            try Task.checkCancellation()
            completed += 1
            if exists(item.rel) { skipped += 1; continue }
            progress("[\(completed)/\(total)] 获取 \(URL(fileURLWithPath: item.rel).lastPathComponent)…")
            let urls = Self.githubCandidateURLs(owner: "abpy", repo: "FujifilmCameraProfiles",
                                                branch: "master", path: item.subpath,
                                                preferChinaMirror: preferChinaMirror)
            do {
                let data = try await Self.fetchFirstValid(urls: urls) { Self.isValid3DCube($0) }
                try save(item.rel, data: data)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failedItems.append("\(item.rel)：\(error.localizedDescription)")
            }
        }

        // 4) imnz730 Kodak 2383 / Fuji 3513DI (sRGB -> Linear -> Cineon Log -> 33³ .cube)
        let imnzPending = Self.imnzTargets.filter { !exists($0.outRel) }
        if imnzPending.isEmpty {
            skipped += Self.imnzTargets.count
            completed += Self.imnzTargets.count
        } else {
            progress("[\(min(completed + 1, total))/\(total)] 下载并烘焙 Kodak 2383 / Fuji 3513DI（sRGB 适配）…")
            let s2lURLs = Self.githubCandidateURLs(owner: "imnz730", repo: "LUTs", branch: "master",
                                                   path: "VFX%20IO/sRGB%20to%20Linear.cube", preferChinaMirror: preferChinaMirror)
            let l2cURLs = Self.githubCandidateURLs(owner: "imnz730", repo: "LUTs", branch: "master",
                                                   path: "VFX%20IO/Linear%20to%20Cineon%20Log.cube", preferChinaMirror: preferChinaMirror)
            let s2lTable = (try? await Self.fetchFirstValid(urls: s2lURLs) { Self.parseCube1D($0) != nil })
                .flatMap { Self.parseCube1D($0) }
            let l2cTable = (try? await Self.fetchFirstValid(urls: l2cURLs) { Self.parseCube1D($0) != nil })
                .flatMap { Self.parseCube1D($0) }

            for item in Self.imnzTargets {
                try Task.checkCancellation()
                completed += 1
                if exists(item.outRel) { skipped += 1; continue }
                progress("[\(completed)/\(total)] 烘焙 \(item.title)…")
                let urls = Self.githubCandidateURLs(owner: "imnz730", repo: "LUTs", branch: "master",
                                                    path: item.srcPath, preferChinaMirror: preferChinaMirror)
                do {
                    let rawCube = try await Self.fetchFirstValid(urls: urls) { Self.isValid3DCube($0) }
                    if let baked = Self.bakeSRGBToCineonFilm(rawCubeData: rawCube, s2l: s2lTable, l2c: l2cTable, title: item.title) {
                        try save(item.outRel, data: baked)
                    } else {
                        failedItems.append(item.outRel)
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    failedItems.append("\(item.outRel)：\(error.localizedDescription)")
                }
            }
        }

        // 5) PictureFX (2 items)
        try Task.checkCancellation()
        completed += 1
        let springRel = "01_日常与经典胶片/PictureFX GoldFX Spring Breeze.png"
        if exists(springRel) {
            skipped += 1
        } else {
            progress("[\(completed)/\(total)] 下载 PictureFX Spring Breeze…")
            do {
                let data = try await Self.fetchFirstValid(urls: [Self.pictureFXSpringURL], validator: Self.isValidPNG)
                try save(springRel, data: data)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failedItems.append("\(springRel)：\(error.localizedDescription)")
            }
        }

        try Task.checkCancellation()
        completed += 1
        let pfx800Rel = "03_电影感与印片/PictureFX CineStill 800T v2.cube"
        if exists(pfx800Rel) {
            skipped += 1
        } else {
            progress("[\(completed)/\(total)] 下载 PictureFX CineStill 800T v2…")
            do {
                let data = try await Self.fetchFirstValid(urls: [URL(string: "https://drive.usercontent.google.com/download?id=1wcHcKKY2AW6vK-2i5MuB1OJglQ-qU6yw&export=download&confirm=t")!, Self.pictureFX800TURL], validator: Self.isValid3DCube)
                try save(pfx800Rel, data: data)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failedItems.append("\(pfx800Rel)：\(error.localizedDescription)")
            }
        }

        // 6) IWLTBAP Free Pack (4 items)
        if includeIWLTBAP {
            let pendingIW = Self.iwltbapItems.filter { !exists($0.rel) }
            if pendingIW.isEmpty {
                skipped += Self.iwltbapItems.count
                completed += Self.iwltbapItems.count
            } else {
                progress("[\(min(completed + 1, total))/\(total)] 正在提取 IWLTBAP 免费电影 LUT（4 款）…")
                do {
                    let archive = try await RemoteZipReader.open(url: Self.iwltbapZipURL)
                    for item in Self.iwltbapItems {
                        try Task.checkCancellation()
                        completed += 1
                        if exists(item.rel) { skipped += 1; continue }
                        progress("[\(completed)/\(total)] 提取 \(URL(fileURLWithPath: item.rel).lastPathComponent)…")
                        if let data = try await archive.readEntry(matchingSuffix: item.suffixPath, exactFallback: item.suffixPath),
                           Self.isValid3DCube(data) {
                            try save(item.rel, data: data)
                        } else {
                            failedItems.append(item.rel)
                        }
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    failedItems.append("IWLTBAP 免费包: \(error.localizedDescription)")
                }
            }
        }

        try Task.checkCancellation()
        Self.writeLicenseNotice(to: destRoot, includeIWLTBAP: includeIWLTBAP)
        CLUTLibrary.shared.invalidate()
        progress("完成：新增 \(written) 款，跳过已存在 \(skipped) 款")
        return InstallResult(written: written, skipped: skipped, failedItems: failedItems)
    }

    // MARK: - 网络与格式校验辅助

    private static func githubCandidateURLs(owner: String, repo: String, branch: String,
                                            path: String, preferChinaMirror: Bool) -> [URL] {
        let cdn = [
            "https://cdn.jsdelivr.net/gh/\(owner)/\(repo)@\(branch)/\(path)",
            "https://testingcf.jsdelivr.net/gh/\(owner)/\(repo)@\(branch)/\(path)",
            "https://fastly.jsdelivr.net/gh/\(owner)/\(repo)@\(branch)/\(path)"
        ]
        let raw = "https://raw.githubusercontent.com/\(owner)/\(repo)/\(branch)/\(path)"
        let ordered = preferChinaMirror ? (cdn + [raw]) : ([raw] + cdn)
        return ordered.compactMap { URL(string: $0) }
    }

    private static func fetchFirstValid(urls: [URL], validator: (Data) -> Bool) async throws -> Data {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 120
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }

        var lastError: Error?
        for url in urls.count == 1 ? urls + urls : urls {
            try Task.checkCancellation()
            var req = URLRequest(url: url)
            req.setValue("Phos-LUT-Hub/5.0", forHTTPHeaderField: "User-Agent")
            do {
                let (data, resp) = try await session.data(for: req)
                if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    lastError = NSError(domain: "Phos.FilmLUTHub", code: http.statusCode,
                                        userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"])
                    continue
                }
                if validator(data) { return data }
                lastError = NSError(domain: "Phos.FilmLUTHub", code: 10,
                                    userInfo: [NSLocalizedDescriptionKey: "文件内容校验未通过"])
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
            }
        }
        throw lastError ?? NSError(domain: "Phos.FilmLUTHub", code: 11,
                                   userInfo: [NSLocalizedDescriptionKey: "下载失败"])
    }

    private static func isValidPNG(_ data: Data) -> Bool {
        data.count >= 1024 && data.prefix(8) == Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    }

    private static func isValid3DCube(_ data: Data) -> Bool {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            return false
        }
        return !text.uppercased().contains("LUT_1D_SIZE") && parseCube3D(data) != nil
    }

    // MARK: - 1D / 3D .cube 解析与 Cineon Log → sRGB 重采样烘焙

    private struct Cube1D {
        let table: [Double]
        let minVal: Double
        let maxVal: Double
        func eval(_ x: Double) -> Double {
            let span = maxVal != minVal ? (maxVal - minVal) : 1.0
            let u = min(max((x - minVal) / span, 0.0), 1.0)
            let t = u * Double(max(table.count - 1, 1))
            let i0 = Int(floor(t))
            let i1 = min(i0 + 1, table.count - 1)
            let f = t - Double(i0)
            return table[i0] * (1.0 - f) + table[i1] * f
        }
    }

    private static func parseCube1D(_ data: Data) -> Cube1D? {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1),
              text.uppercased().contains("LUT_1D_SIZE") else { return nil }
        var size: Int?
        var rMin = 0.0, rMax = 1.0
        var table: [Double] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.split(separator: "#", maxSplits: 1).first?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if line.isEmpty { continue }
            let upper = line.uppercased()
            if upper.hasPrefix("LUT_1D_SIZE") {
                size = Int(line.split(whereSeparator: \.isWhitespace).last ?? "")
                continue
            }
            if upper.hasPrefix("LUT_1D_INPUT_RANGE") {
                let sp = line.split(whereSeparator: \.isWhitespace)
                if sp.count >= 3, let a = Double(sp[1]), let b = Double(sp[2]) {
                    rMin = a; rMax = b
                }
                continue
            }
            if upper.hasPrefix("TITLE") || upper.hasPrefix("DOMAIN_") { continue }
            let sp = line.split(whereSeparator: \.isWhitespace)
            if sp.count >= 3, let v = Double(sp[0]) { table.append(v) }
        }
        guard let size, size > 1, table.count == size else { return nil }
        return Cube1D(table: table, minVal: rMin, maxVal: rMax)
    }

    private static func parseCube3D(_ data: Data) -> (size: Int, points: [SIMD3<Double>])? {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { return nil }
        var size: Int?
        var pts: [SIMD3<Double>] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.split(separator: "#", maxSplits: 1).first?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if line.isEmpty { continue }
            let upper = line.uppercased()
            if upper.hasPrefix("LUT_3D_SIZE") {
                size = Int(line.split(whereSeparator: \.isWhitespace).last ?? "")
                continue
            }
            if upper.hasPrefix("TITLE") || upper.hasPrefix("DOMAIN_") || upper.hasPrefix("LUT_") { continue }
            let sp = line.split(whereSeparator: \.isWhitespace)
            if sp.count >= 3, let r = Double(sp[0]), let g = Double(sp[1]), let b = Double(sp[2]) {
                pts.append(SIMD3<Double>(r, g, b))
            }
        }
        guard let size, (2...256).contains(size), pts.count == size * size * size else { return nil }
        return (size, pts)
    }

    private static func trilinear3D(_ r: Double, _ g: Double, _ b: Double, table: [SIMD3<Double>], n: Int) -> SIMD3<Double> {
        func clamp01(_ v: Double) -> Double { min(max(v, 0.0), 1.0) }
        let nm1 = n - 1
        let cr = clamp01(r) * Double(nm1)
        let cg = clamp01(g) * Double(nm1)
        let cb = clamp01(b) * Double(nm1)
        let r0 = min(Int(cr), nm1), g0 = min(Int(cg), nm1), b0 = min(Int(cb), nm1)
        let r1 = min(r0 + 1, nm1), g1 = min(g0 + 1, nm1), b1 = min(b0 + 1, nm1)
        let fr = cr - Double(r0), fg = cg - Double(g0), fb = cb - Double(b0)
        let fr0 = 1.0 - fr, fg0 = 1.0 - fg, fb0 = 1.0 - fb
        let n2 = n * n

        let c000 = table[r0 + g0 * n + b0 * n2]
        let c100 = table[r1 + g0 * n + b0 * n2]
        let c010 = table[r0 + g1 * n + b0 * n2]
        let c110 = table[r1 + g1 * n + b0 * n2]
        let c001 = table[r0 + g0 * n + b1 * n2]
        let c101 = table[r1 + g0 * n + b1 * n2]
        let c011 = table[r0 + g1 * n + b1 * n2]
        let c111 = table[r1 + g1 * n + b1 * n2]

        let c00: SIMD3<Double> = c000 * fr0 + c100 * fr
        let c10: SIMD3<Double> = c010 * fr0 + c110 * fr
        let c01: SIMD3<Double> = c001 * fr0 + c101 * fr
        let c11: SIMD3<Double> = c011 * fr0 + c111 * fr
        let c0: SIMD3<Double> = c00 * fg0 + c10 * fg
        let c1: SIMD3<Double> = c01 * fg0 + c11 * fg
        let out: SIMD3<Double> = c0 * fb0 + c1 * fb
        return SIMD3<Double>(clamp01(out.x), clamp01(out.y), clamp01(out.z))
    }

    private static func bakeSRGBToCineonFilm(rawCubeData: Data, s2l: Cube1D?, l2c: Cube1D?, title: String) -> Data? {
        guard let (nFilm, filmTable) = parseCube3D(rawCubeData) else { return nil }
        let outN = 33
        func fallbackS2L(_ v: Double) -> Double {
            v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        func fallbackL2C(_ lin: Double) -> Double {
            // Kodak Cineon Log 近似转换（覆盖 18% 灰 → ~0.464，白点 1.0 → ~0.669）
            let code = 685.0 + 300.0 * log10(max(lin * 0.9892 + 0.0108, 1e-6))
            return min(max(code / 1023.0, 0.0), 1.0)
        }
        let axisCin: [Double] = (0..<outN).map { i in
            let u = Double(i) / Double(outN - 1)
            let lin = s2l?.eval(u) ?? fallbackS2L(u)
            return l2c?.eval(lin) ?? fallbackL2C(lin)
        }
        var lines: [String] = [
            "TITLE \"\(title)\"",
            "# Baked in Swift by Phos: sRGB -> Linear -> Cineon Log -> Film Print LUT",
            "LUT_3D_SIZE \(outN)",
            "DOMAIN_MIN 0.0 0.0 0.0",
            "DOMAIN_MAX 1.0 1.0 1.0"
        ]
        lines.reserveCapacity(5 + outN * outN * outN)
        for b in 0..<outN {
            let cb = axisCin[b]
            for g in 0..<outN {
                let cg = axisCin[g]
                for r in 0..<outN {
                    let res = trilinear3D(axisCin[r], cg, cb, table: filmTable, n: nFilm)
                    lines.append(String(format: "%.6f %.6f %.6f", res.x, res.y, res.z))
                }
            }
        }
        return (lines.joined(separator: "\n") + "\n").data(using: .utf8)
    }

    private static func writeLicenseNotice(to destRoot: URL, includeIWLTBAP: Bool) {
        var note = """
        Phos 精选胶片 LUT 第三方许可与来源说明
        ======================================
        1. RawTherapee Film Simulation Collection (CC BY-SA 4.0) - https://rawtherapee.com/shared/HaldCLUT.zip
        2. Stuart Sowerby Fujifilm X-Trans III Film Simulations - https://blog.sowerby.me/fuji-film-simulation-profiles/
        3. abpy FujifilmCameraProfiles (CC BY-NC-SA 4.0) - https://github.com/abpy/FujifilmCameraProfiles
        4. imnz730 LUTs (sRGB -> Linear -> Cineon Log 烘焙版本) - https://github.com/imnz730/LUTs
        5. PictureFX (Marc Roovers) - https://gmic.eu/color_presets/picturefx_sample_1.html
        """
        if includeIWLTBAP {
            note += "\n6. IWLTBAP Free LUTs Pack (个人/商业调色免费，禁止再分发源文件) - https://luts.iwltbap.com/\n"
        }
        try? note.data(using: .utf8)?.write(to: destRoot.appendingPathComponent("THIRD_PARTY_LICENSES.txt"), options: .atomic)
    }
}

// MARK: - 轻量纯 Swift HTTP Range 远程 ZIP 读取器（支持 Central Directory 定位与 ZLIB 解压）
private final class RemoteZipReader: @unchecked Sendable {
    struct Entry {
        let name: String
        let method: UInt16
        let compressedSize: UInt64
        let uncompressedSize: UInt64
        let localHeaderOffset: UInt64
    }

    private let url: URL
    private let fullData: Data?
    private let entries: [Entry]

    private init(url: URL, fullData: Data?, entries: [Entry]) {
        self.url = url
        self.fullData = fullData
        self.entries = entries
    }

    static func open(url: URL) async throws -> RemoteZipReader {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 25
        cfg.timeoutIntervalForResource = 180
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }

        // 先尝试 Range 探测总长度
        var probeReq = URLRequest(url: url)
        probeReq.setValue("bytes=0-15", forHTTPHeaderField: "Range")
        probeReq.setValue("Phos-LUT-Hub/5.0", forHTTPHeaderField: "User-Agent")

        if let (probeData, probeResp) = try? await session.data(for: probeReq),
           let http = probeResp as? HTTPURLResponse,
           http.statusCode == 206,
           let cr = http.value(forHTTPHeaderField: "Content-Range"),
           let totalStr = cr.split(separator: "/").last,
           let totalLen = UInt64(totalStr.trimmingCharacters(in: .whitespaces)),
           totalLen > 64 {
            _ = probeData
            let tailSize = min(totalLen, 512 * 1024)
            let tailStart = totalLen - tailSize
            let tailData = try await fetchRange(url: url, start: tailStart, end: totalLen - 1, session: session)
            if let (cdOff, cdSize) = findCentralDirectory(inTail: tailData, tailStartOffset: tailStart) {
                let cdData: Data
                if cdOff >= tailStart && cdOff + cdSize <= totalLen {
                    let lo = Int(cdOff - tailStart)
                    cdData = tailData.subdata(in: lo..<min(tailData.count, lo + Int(cdSize)))
                } else {
                    cdData = try await fetchRange(url: url, start: cdOff, end: cdOff + cdSize - 1, session: session)
                }
                let parsed = parseCentralDirectory(cdData)
                if !parsed.isEmpty {
                    return RemoteZipReader(url: url, fullData: nil, entries: parsed)
                }
            }
        }

        // 不支持 Range 时下载完整 ZIP 到内存解析
        var fullReq = URLRequest(url: url)
        fullReq.setValue("Phos-LUT-Hub/5.0", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await session.data(for: fullReq)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw NSError(domain: "Phos.RemoteZip", code: http.statusCode,
                          userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"])
        }
        let tailLen = min(data.count, 512 * 1024)
        let tailSlice = data.subdata(in: (data.count - tailLen)..<data.count)
        guard let (cdOff, cdSize) = findCentralDirectory(inTail: tailSlice, tailStartOffset: UInt64(data.count - tailLen)),
              Int(cdOff + cdSize) <= data.count else {
            throw NSError(domain: "Phos.RemoteZip", code: 2, userInfo: [NSLocalizedDescriptionKey: "无法解析 ZIP 中央目录"])
        }
        let cdSlice = data.subdata(in: Int(cdOff)..<Int(cdOff + cdSize))
        let parsed = parseCentralDirectory(cdSlice)
        return RemoteZipReader(url: url, fullData: data, entries: parsed)
    }

    func readEntry(named exact: String) async throws -> Data? {
        guard let e = entries.first(where: { $0.name == exact }) else { return nil }
        return try await extract(e)
    }

    func readEntry(matchingSuffix suffix: String, exactFallback: String) async throws -> Data? {
        if let hit = entries.first(where: { $0.name == exactFallback || $0.name.hasSuffix(suffix) }) {
            return try await extract(hit)
        }
        return nil
    }

    private func extract(_ entry: Entry) async throws -> Data? {
        if fullData == nil {
            if let data = try? await extractOnce(entry) { return data }
            try Task.checkCancellation()
        }
        return try await extractOnce(entry)
    }

    private func extractOnce(_ entry: Entry) async throws -> Data? {
        let localSlice: Data
        if let fullData {
            let start = Int(entry.localHeaderOffset)
            let end = min(fullData.count, start + 30 + 2048 + Int(entry.compressedSize))
            guard start < end else { return nil }
            localSlice = fullData.subdata(in: start..<end)
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 30
            let session = URLSession(configuration: cfg)
            defer { session.invalidateAndCancel() }
            let end = entry.localHeaderOffset + 30 + 1024 + entry.compressedSize
            localSlice = try await Self.fetchRange(url: url, start: entry.localHeaderOffset, end: end, session: session)
        }

        guard localSlice.count >= 30,
              Self.readU32LE(localSlice, 0) == 0x04034B50 else { return nil }
        let nameLen = Int(Self.readU16LE(localSlice, 26))
        let extraLen = Int(Self.readU16LE(localSlice, 28))
        let payloadOffset = 30 + nameLen + extraLen
        let compSize = Int(entry.compressedSize)
        guard payloadOffset + compSize <= localSlice.count else { return nil }
        let payload = localSlice.subdata(in: payloadOffset..<(payloadOffset + compSize))

        if entry.method == 0 {
            return payload
        }
        if entry.method == 8 {
            return Self.inflateRawDeflate(payload, expectedSize: Int(entry.uncompressedSize))
        }
        return nil
    }

    private static func inflateRawDeflate(_ compressed: Data, expectedSize: Int) -> Data? {
        if expectedSize == 0 { return Data() }
        let dstCap = max(expectedSize + 64, 1024)
        var out = Data(count: dstCap)
        let decodedCount = compressed.withUnsafeBytes { srcPtr -> Int in
            guard let srcBase = srcPtr.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return out.withUnsafeMutableBytes { dstPtr -> Int in
                guard let dstBase = dstPtr.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(dstBase, dstCap, srcBase, compressed.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard decodedCount == expectedSize else { return nil }
        out.count = decodedCount
        return out
    }

    private static func fetchRange(url: URL, start: UInt64, end: UInt64, session: URLSession) async throws -> Data {
        var req = URLRequest(url: url)
        req.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
        req.setValue("Phos-LUT-Hub/5.0", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode != 206 && http.statusCode != 200 {
            throw NSError(domain: "Phos.RemoteZip", code: http.statusCode,
                          userInfo: [NSLocalizedDescriptionKey: "Range HTTP \(http.statusCode)"])
        }
        return data
    }

    private static func findCentralDirectory(inTail tail: Data, tailStartOffset: UInt64) -> (UInt64, UInt64)? {
        guard tail.count >= 22 else { return nil }
        let minPos = max(0, tail.count - 65558)
        for idx in stride(from: tail.count - 22, through: minPos, by: -1) {
            if tail[idx] == 0x50, tail[idx + 1] == 0x4B, tail[idx + 2] == 0x05, tail[idx + 3] == 0x06 {
                let commentLen = Int(readU16LE(tail, idx + 20))
                if idx + 22 + commentLen <= tail.count {
                    let cdSize = UInt64(readU32LE(tail, idx + 12))
                    let cdOff = UInt64(readU32LE(tail, idx + 16))
                    if cdOff == 0xFFFF_FFFF || cdSize == 0xFFFF_FFFF, idx >= 20,
                       readU32LE(tail, idx - 20) == 0x07064B50 {
                        let z64EocdOff = readU64LE(tail, idx - 12)
                        if z64EocdOff >= tailStartOffset {
                            let localOff = Int(z64EocdOff - tailStartOffset)
                            if localOff + 56 <= tail.count, readU32LE(tail, localOff) == 0x06064B50 {
                                let size64 = readU64LE(tail, localOff + 40)
                                let off64 = readU64LE(tail, localOff + 48)
                                return (off64, size64)
                            }
                        }
                    }
                    return (cdOff, cdSize)
                }
            }
        }
        return nil
    }

    private static func parseCentralDirectory(_ cd: Data) -> [Entry] {
        var out: [Entry] = []
        var pos = 0
        while pos + 46 <= cd.count {
            guard readU32LE(cd, pos) == 0x02014B50 else { break }
            let method = readU16LE(cd, pos + 10)
            var compSize = UInt64(readU32LE(cd, pos + 20))
            var uncompSize = UInt64(readU32LE(cd, pos + 24))
            let nameLen = Int(readU16LE(cd, pos + 28))
            let extraLen = Int(readU16LE(cd, pos + 30))
            let commentLen = Int(readU16LE(cd, pos + 32))
            var localOff = UInt64(readU32LE(cd, pos + 42))

            let nameStart = pos + 46
            let extraStart = nameStart + nameLen
            let nextPos = extraStart + extraLen + commentLen
            guard nextPos <= cd.count else { break }

            let nameData = cd.subdata(in: nameStart..<extraStart)
            let name = String(data: nameData, encoding: .utf8) ?? String(data: nameData, encoding: .isoLatin1) ?? ""

            // ZIP64 extra field (header id 0x0001)
            if extraLen >= 4 && (compSize == 0xFFFF_FFFF || uncompSize == 0xFFFF_FFFF || localOff == 0xFFFF_FFFF) {
                var ep = extraStart
                let epEnd = extraStart + extraLen
                while ep + 4 <= epEnd {
                    let hid = readU16LE(cd, ep)
                    let hsz = Int(readU16LE(cd, ep + 2))
                    if hid == 0x0001, ep + 4 + hsz <= epEnd {
                        var fieldOff = ep + 4
                        if uncompSize == 0xFFFF_FFFF, fieldOff + 8 <= ep + 4 + hsz {
                            uncompSize = readU64LE(cd, fieldOff); fieldOff += 8
                        }
                        if compSize == 0xFFFF_FFFF, fieldOff + 8 <= ep + 4 + hsz {
                            compSize = readU64LE(cd, fieldOff); fieldOff += 8
                        }
                        if localOff == 0xFFFF_FFFF, fieldOff + 8 <= ep + 4 + hsz {
                            localOff = readU64LE(cd, fieldOff)
                        }
                        break
                    }
                    ep += 4 + hsz
                }
            }

            if !name.isEmpty, !name.hasSuffix("/") {
                out.append(Entry(name: name, method: method, compressedSize: compSize,
                                 uncompressedSize: uncompSize, localHeaderOffset: localOff))
            }
            pos = nextPos
        }
        return out
    }

    private static func readU16LE(_ d: Data, _ o: Int) -> UInt16 {
        UInt16(d[o]) | (UInt16(d[o + 1]) << 8)
    }

    private static func readU32LE(_ d: Data, _ o: Int) -> UInt32 {
        UInt32(d[o]) | (UInt32(d[o + 1]) << 8) | (UInt32(d[o + 2]) << 16) | (UInt32(d[o + 3]) << 24)
    }

    private static func readU64LE(_ d: Data, _ o: Int) -> UInt64 {
        UInt64(readU32LE(d, o)) | (UInt64(readU32LE(d, o + 4)) << 32)
    }
}
