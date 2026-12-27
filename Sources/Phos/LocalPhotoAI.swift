import SwiftUI
import AppKit
import CoreImage
import ImageIO
import CryptoKit
import UniformTypeIdentifiers
import Darwin

struct PhotoAIError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Explicit editing language: model output cannot overwrite unrelated edits.
struct PhotoAIPlan: Codable {
    struct Region: Codable {
        var kind: String
        var name: String?
        var target: String?
        var brightness: String?
        var inverted: Bool?
        var geometry: [String: Double]?
        var adjustments: [String: Double]
    }
    var summary: String
    var adjustments: [String: Double]
    var masks: [Region]
    var curves: [String:[[Double]]]?
    var hsl: [String:[String:Double]]?
    var grading: [String:[String:Double]]?
    static let keys: [String: WritableKeyPath<EditParams, Double>] = Dictionary(uniqueKeysWithValues: ParameterDescriptor.all.filter {
        !["cropX","cropY","cropW","cropH","straighten","perspectiveV","perspectiveH","bokehAmount","clutStrength","monoRed","monoGreen","monoBlue"].contains($0.id)
    }.map { ($0.id,$0.keyPath) })
    static let localKeys: [String: WritableKeyPath<LocalAdjust, Double>] = [
        "exposure": \.exposure, "contrast": \.contrast, "highlights": \.highlights,
        "shadows": \.shadows, "whites": \.whites, "blacks": \.blacks,
        "temperature": \.temperature, "tint": \.tint, "saturation": \.saturation,
        "texture": \.texture, "clarity": \.clarity, "dehaze": \.dehaze, "sharpen": \.sharpen, "denoise": \.denoise
    ]
    static func decode(_ text: String) throws -> Self {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let json: String
        if cleaned.hasPrefix("```"), let first = cleaned.firstIndex(of:"\n"), let last = cleaned.range(of:"```",options:.backwards), last.lowerBound > first {
            json = String(cleaned[cleaned.index(after:first)..<last.lowerBound])
        } else { json = cleaned }
        guard let data = json.data(using:.utf8), data.count < 40_000 else { throw PhotoAIError(message:"模型返回内容过长或为空，请重试。") }
        return try JSONDecoder().decode(Self.self,from:data)
    }
    func applying(to base: EditParams) throws -> EditParams {
        guard !summary.isEmpty, summary.count <= 1000, masks.count <= 4 else { throw PhotoAIError(message:"模型建议超出支持范围。") }
        func checked(_ value: Double, key: String, local: Bool = false) throws -> Double {
            let range = Self.range(key,local:local)
            guard value.isFinite, range.contains(value) else { throw PhotoAIError(message:"模型给出的 \(key) 超出范围，未应用修改。") }
            return value
        }
        var p = base
        for (key,value) in adjustments {
            guard let path = Self.keys[key] else { throw PhotoAIError(message:"不支持的调整：\(key)") }
            p[keyPath:path] = try checked(value,key:key)
        }
        for originalRegion in masks {
            let region = try Self.canonical(originalRegion)
            guard let kind = MaskKind(rawValue:region.kind), [.subject,.person,.foreground,.linear,.radial,.luminanceRange].contains(kind), (region.name?.count ?? 0) <= 80 else { throw PhotoAIError(message:"模型提出了不支持的蒙版。") }
            var m = Mask(); m.kind = kind; m.name = "AI · " + (region.name ?? kind.label); m.inverted = region.inverted ?? false
            let g = region.geometry ?? [:]
            let allowed: Set<String> = kind == .linear ? ["x0","y0","x1","y1","feather"] : kind == .radial ? ["x0","y0","radiusX","radiusY","feather"] : kind == .luminanceRange ? ["lumLow","lumHigh","lumSoft"] : []
            let required: Set<String> = kind == .linear ? ["x0","y0","x1","y1"] : kind == .radial ? ["x0","y0","radiusX","radiusY"] : kind == .luminanceRange ? ["lumLow","lumHigh"] : []
            guard required.isSubset(of:Set(g.keys)), Set(g.keys).isSubset(of:allowed), g.values.allSatisfy({ $0.isFinite && (0...1).contains($0) }) else { throw PhotoAIError(message:"蒙版坐标无效。") }
            m.x0 = g["x0"] ?? m.x0; m.y0 = g["y0"] ?? m.y0; m.x1 = g["x1"] ?? m.x1; m.y1 = g["y1"] ?? m.y1
            m.feather = g["feather"] ?? m.feather
            if kind == .linear {
                guard hypot(m.x1-m.x0,m.y1-m.y0) > 0.01 else { throw PhotoAIError(message:"线性蒙版范围太小。") }
                m.gradientVersion = 2
            }
            if kind == .radial {
                m.gradientVersion = 1
                m.radiusX = g["radiusX"] ?? 0.3; m.radiusY = g["radiusY"] ?? 0.3
                guard m.radiusX! >= 0.01, m.radiusY! >= 0.01 else { throw PhotoAIError(message:"径向蒙版范围太小。") }
            }
            m.lumLow = g["lumLow"] ?? m.lumLow; m.lumHigh = g["lumHigh"] ?? m.lumHigh; m.lumSoft = g["lumSoft"] ?? m.lumSoft
            guard m.lumLow <= m.lumHigh else { throw PhotoAIError(message:"亮度蒙版上下界无效。") }
            for (key,value) in region.adjustments {
                guard let path = Self.localKeys[key] else { throw PhotoAIError(message:"不支持的局部调整：\(key)") }
                m.adjust[keyPath:path] = try checked(value,key:key,local:true)
            }
            if !m.adjust.isNeutral { p.masks.append(m) }
        }
        return try advanced(to:p)
    }
}

enum PhotoAIImageStats {
    /// 默认关闭以匹配最优无统计推理分布；仅在显式设置 PHOS_ENABLE_IMAGE_STATS=1 时附带 sRGB Rec.601 亮度直方图与灰世界白平衡摘要。
    nonisolated static func line(forJPEG jpeg: Data) -> String? {
        guard ProcessInfo.processInfo.environment["PHOS_ENABLE_IMAGE_STATS"] == "1" else { return nil }
        guard let src = CGImageSourceCreateWithData(jpeg as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 256,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary),
              cg.width > 0, cg.height > 0 else { return nil }
        let w = cg.width, h = cg.height
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let drawn = pixels.withUnsafeMutableBytes { buf -> Bool in
            guard let ptr = buf.baseAddress,
                  let ctx = CGContext(data: ptr, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: srgb, bitmapInfo: bitmapInfo) else { return false }
            ctx.interpolationQuality = .low
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        let n = w * h
        var ys = [Float](); ys.reserveCapacity(n)
        var sumR = 0.0, sumG = 0.0, sumB = 0.0
        var hiCount = 0, loCount = 0
        for i in stride(from: 0, to: n * 4, by: 4) {
            let r = Float(pixels[i]) / 255.0
            let g = Float(pixels[i + 1]) / 255.0
            let b = Float(pixels[i + 2]) / 255.0
            let y = 0.299 * r + 0.587 * g + 0.114 * b
            ys.append(y)
            sumR += Double(r); sumG += Double(g); sumB += Double(b)
            if y >= 0.96 { hiCount += 1 }
            if y <= 0.04 { loCount += 1 }
        }
        ys.sort()
        func percentile(_ q: Float) -> Float {
            guard n > 1 else { return ys.first ?? 0 }
            let pos = q * Float(n - 1)
            let lo = Int(pos), hi = min(lo + 1, n - 1)
            let frac = pos - Float(lo)
            return ys[lo] * (1.0 - frac) + ys[hi] * frac
        }
        let p05 = percentile(0.05), p50 = percentile(0.50), p95 = percentile(0.95)
        let hiClip = Double(hiCount) / Double(n) * 100.0
        let loClip = Double(loCount) / Double(n) * 100.0
        let denom = max(sumG / Double(n), 1e-4)
        let wbRG = (sumR / Double(n)) / denom
        let wbBG = (sumB / Double(n)) / denom
        return String(
            format: "[ImageStats] p05=%.2f p50=%.2f p95=%.2f hi_clip=%.1f%% lo_clip=%.1f%% wb_rg=%.2f wb_bg=%.2f",
            locale: Locale(identifier: "en_US_POSIX"),
            Double(p05), Double(p50), Double(p95), hiClip, loClip, wbRG, wbBG
        )
    }
}

private final class LocalOnlyRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

/// One shared budget covers schema correction and rendered-direction correction.
@MainActor final class PhotoAIRequestBudget {
    private(set) var remaining: Int
    init(limit: Int = 2) { remaining = limit }
    func take() throws {
        guard remaining > 0 else { throw PhotoAIError(message:"本次建议的修复次数已用完，请重新生成。") }
        remaining -= 1
    }
}

private final class CachedFileHasher: @unchecked Sendable {
    static let shared = CachedFileHasher()
    private struct Entry {
        let mtime: TimeInterval
        let size: UInt64
        let sha256: String
    }
    private let lock = NSLock()
    private var cache: [String: Entry] = [:]

    func sha256Hex(for url: URL) throws -> String {
        let path = url.standardizedFileURL.path
        let attrs = try FileManager.default.attributesOfItem(atPath: path)
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        lock.lock()
        if let hit = cache[path], hit.mtime == mtime, hit.size == size {
            lock.unlock()
            return hit.sha256
        }
        lock.unlock()
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        lock.lock()
        cache[path] = Entry(mtime: mtime, size: size, sha256: digest)
        lock.unlock()
        return digest
    }
}

@MainActor final class PhotoAIService {
    static let shared = PhotoAIService()
    private var process: Process?
    private var log: FileHandle?
    private var launchedDirectory: String?
    private var launchedAdapterPath: String?
    private var launchedAdapterSHA: String?
    private var launchedAdapterConfigSHA: String?
    private(set) var lastResponseText = ""
    private(set) var lastEditingAttempts = [String]()
    private let delegate = LocalOnlyRedirects()
    lazy var session = URLSession(configuration:.ephemeral,delegate:delegate,delegateQueue:nil)
    private(set) var endpoint = URL(string:"http://127.0.0.1:8765")!
    /// Keep the legacy port when available; never stop an unrelated local service.
    static func availableLocalPort(preferred: UInt16 = 8765) throws -> UInt16 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw PhotoAIError(message:"无法为本地模型创建连接，请重试。") }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        func bindPort(_ port: UInt16) -> Int32 {
            address.sin_port = port.bigEndian
            return withUnsafePointer(to:&address) {
                $0.withMemoryRebound(to:sockaddr.self,capacity:1) {
                    Darwin.bind(fd,$0,socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        if bindPort(preferred) != 0 {
            guard bindPort(0) == 0 else { throw PhotoAIError(message:"无法分配本地模型端口，请重试。") }
        }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let result = withUnsafeMutablePointer(to:&address) {
            $0.withMemoryRebound(to:sockaddr.self,capacity:1) { getsockname(fd,$0,&length) }
        }
        guard result == 0 else { throw PhotoAIError(message:"无法读取本地模型端口，请重试。") }
        return UInt16(bigEndian:address.sin_port)
    }
    var directory: URL {
        URL(fileURLWithPath:UserDefaults.standard.string(forKey:"photoAIEnvironment") ?? NSHomeDirectory()+"/Library/Application Support/Phos/MLX",isDirectory:true)
    }
    func stopServer() {
        if let p = process, p.isRunning {
            p.terminate()
        }
        process = nil
        try? log?.close()
        log = nil
        launchedDirectory = nil
        launchedAdapterPath = nil
        launchedAdapterSHA = nil
        launchedAdapterConfigSHA = nil
    }

    init() {
        NotificationCenter.default.addObserver(forName:NSApplication.willTerminateNotification,object:nil,queue:.main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopServer() }
        }
    }
    func adapterDirectory() throws -> URL? {
        try Self.resolveAdapterDirectory(in: directory)
    }
    nonisolated private static func resolveAdapterDirectory(in baseDir: URL) throws -> URL? {
        let userAdapter = baseDir.appendingPathComponent("adapter", isDirectory: true)
        let bundled = Bundle.main.resourceURL?.appendingPathComponent("PhotoAIAdapter", isDirectory: true)
        let envOverride = ProcessInfo.processInfo.environment["PHOS_PHOTO_AI_ADAPTER"].flatMap { raw -> URL? in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : URL(fileURLWithPath: trimmed, isDirectory: true)
        }
        let candidates = [envOverride, userAdapter, bundled].compactMap { $0 }
        guard let adapter = candidates.first(where: {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent("manifest.json").path)
        }) else {
            return nil
        }
        let manifest = try JSONSerialization.jsonObject(with:Data(contentsOf:adapter.appendingPathComponent("manifest.json"))) as? [String:Any]
        guard manifest?["productionEligible"] as? Bool != false else {
            throw PhotoAIError(message:"该研究权重只输出修图方向，不能作为正式参数适配器加载。")
        }
        func hash(_ url: URL) throws -> String { try CachedFileHasher.shared.sha256Hex(for: url) }
        guard manifest?["baseRepo"] as? String == "mlx-community/Qwen3-VL-4B-Instruct-4bit",
              manifest?["baseRevision"] as? String == "2fd8dacbdb8f1e54b8c005f081ec5bf79c56376b",
              try hash(baseDir.appendingPathComponent("model/config.json")) == manifest?["baseConfigSHA256"] as? String,
              try hash(adapter.appendingPathComponent("adapters.safetensors")) == manifest?["adapterSHA256"] as? String,
              FileManager.default.fileExists(atPath:adapter.appendingPathComponent("adapter_config.json").path) else {
            throw PhotoAIError(message:"微调适配器与底模不匹配或文件损坏，请安装配套模型。")
        }
        let legacy = manifest?["adapterSHA256"] as? String == "9311d57db7b28b48c1c38a56c73f274b0674313860dc180b51a3032a1914737a"
        if !legacy && (manifest?["serializationVersion"] as? String != Self.serializationVersion || manifest?["decoderFingerprint"] as? String != Self.decoderFingerprint) {
            throw PhotoAIError(message:"该适配器缺少已验证的输出协议，请安装配套版本。")
        }
        if let declared = manifest?["serializationVersion"] as? String, declared != Self.serializationVersion {
            throw PhotoAIError(message:"微调适配器的输出协议版本不匹配，未加载。")
        }
        if let declared = manifest?["decoderFingerprint"] as? String, declared != Self.decoderFingerprint {
            throw PhotoAIError(message:"微调适配器的解码协议指纹不匹配，未加载。")
        }
        return adapter
    }
    nonisolated static let serializationVersion = "phos-json-compact-v1"
    nonisolated static let decoderFingerprint = "cdc6da0726d1922e893b948d92251cc316262b80a644353db431c8cfbcdd5ab1"
    private enum ReadyProbeResult {
        case ready
        case unreachable
        case mismatched
    }
    private func probeReady(expectedDir: URL) async -> ReadyProbeResult {
        var request = URLRequest(url:endpoint.appendingPathComponent("phos/protocol")); request.timeoutInterval = 2
        guard let (data,response) = try? await session.data(for:request),
              (response as? HTTPURLResponse)?.statusCode == 200 else {
            return .unreachable
        }
        let implementationURL = Bundle.main.resourceURL?.appendingPathComponent("PhotoAIRuntime/photo_ai_protocol.py")
        let matched = await Task.detached(priority: .userInitiated) { () -> Bool in
            guard let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  value["baseRevision"] as? String == "2fd8dacbdb8f1e54b8c005f081ec5bf79c56376b",
                  value["serializationVersion"] as? String == Self.serializationVersion,
                  value["decoderFingerprint"] as? String == Self.decoderFingerprint,
                  let implementation = implementationURL,
                  let implSHA = try? CachedFileHasher.shared.sha256Hex(for: implementation),
                  value["protocolImplementationSHA256"] as? String == implSHA,
                  let configSHA = try? CachedFileHasher.shared.sha256Hex(for: expectedDir.appendingPathComponent("model/config.json")),
                  value["baseConfigSHA256"] as? String == configSHA else {
                return false
            }
            do {
                let adapter = try Self.resolveAdapterDirectory(in: expectedDir)
                let digest = try adapter.map { try CachedFileHasher.shared.sha256Hex(for: $0.appendingPathComponent("adapters.safetensors")) }
                let configDigest = try adapter.map { try CachedFileHasher.shared.sha256Hex(for: $0.appendingPathComponent("adapter_config.json")) }
                return value["adapterSHA256"] as? String == digest && value["adapterConfigSHA256"] as? String == configDigest
            } catch {
                return false
            }
        }.value
        return matched ? .ready : .mismatched
    }
    func ready() async -> Bool {
        await probeReady(expectedDir: directory) == .ready
    }
    func ensureReady() async throws {
        let currentDir = directory
        let currentDirPath = currentDir.standardizedFileURL.path
        let desiredAdapterInfo: (adapter: URL?, sha: String?, cfgSHA: String?) = try await Task.detached(priority: .userInitiated) {
            let adapter = try Self.resolveAdapterDirectory(in: currentDir)
            let sha = try adapter.map { try CachedFileHasher.shared.sha256Hex(for: $0.appendingPathComponent("adapters.safetensors")) }
            let cfgSHA = try adapter.map { try CachedFileHasher.shared.sha256Hex(for: $0.appendingPathComponent("adapter_config.json")) }
            return (adapter, sha, cfgSHA)
        }.value
        let desiredAdapterPath = desiredAdapterInfo.adapter?.standardizedFileURL.path

        if process?.isRunning == true {
            let configChanged = (launchedDirectory != currentDirPath)
                || (launchedAdapterPath != desiredAdapterPath)
                || (launchedAdapterSHA != desiredAdapterInfo.sha)
                || (launchedAdapterConfigSHA != desiredAdapterInfo.cfgSHA)
            if configChanged {
                stopServer()
            } else {
                let probe = await probeReady(expectedDir: currentDir)
                if probe == .ready { return }
                if probe == .mismatched { stopServer() }
            }
        } else {
            let probe = await probeReady(expectedDir: currentDir)
            if probe == .ready { return }
        }
        try Task.checkCancellation()
        if process?.isRunning != true {
            let python = currentDir.appendingPathComponent(".venv/bin/python")
            guard FileManager.default.fileExists(atPath:python.path) else { throw PhotoAIError(message:"找不到本地模型环境，请选择 Phos-MLX 文件夹。") }
            let port = try Self.availableLocalPort()
            endpoint = URL(string:"http://127.0.0.1:\(port)")!
            let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Phos-MLX.log")
            try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
            FileManager.default.createFile(atPath:url.path,contents:nil); log = try FileHandle(forWritingTo:url)
            let p = Process(); p.executableURL = python
            guard let entry = Bundle.main.resourceURL?.appendingPathComponent("PhotoAIRuntime/photo_ai_server.py"), FileManager.default.fileExists(atPath:entry.path) else { throw PhotoAIError(message:"缺少配套的 AI 协议运行时，请重新安装 Phos。") }
            p.arguments = [entry.path,"--host","127.0.0.1","--port",String(port),"--model",currentDir.appendingPathComponent("model").path,"--max-tokens","1800","--prefill-step-size","512","--vision-cache-size","2"]
            if let adapter = desiredAdapterInfo.adapter { p.arguments! += ["--adapter-path",adapter.path] }
            p.currentDirectoryURL = currentDir
            var environment = ProcessInfo.processInfo.environment
            environment["HF_HUB_OFFLINE"] = "1"; environment["TRANSFORMERS_OFFLINE"] = "1"
            p.environment = environment
            p.standardOutput = log; p.standardError = log
            try p.run()
            process = p
            launchedDirectory = currentDirPath
            launchedAdapterPath = desiredAdapterPath
            launchedAdapterSHA = desiredAdapterInfo.sha
            launchedAdapterConfigSHA = desiredAdapterInfo.cfgSHA
        }
        for _ in 0..<60 {
            try await Task.sleep(nanoseconds:500_000_000)
            let probe = await probeReady(expectedDir: currentDir)
            if probe == .ready { return }
            if probe == .mismatched {
                stopServer()
                throw PhotoAIError(message:"本地服务协议或权重摘要不匹配，请重启应用或重新配置模型环境。")
            }
            if process?.isRunning == false { break }
        }
        stopServer()
        throw PhotoAIError(message:"本地服务未能启动，请检查 ~/Library/Logs/Phos-MLX.log。")
    }
    static func numericSchema(_ low: Double,_ high: Double, step: Double = 1) -> [String:Any] {
        let count = Int(((high-low)/step).rounded())
        return ["type":"number","enum":(0...count).map { ((low+Double($0)*step)*100).rounded()/100 }]
    }
    static var schema: [String:Any] {
        func adjustments(_ keys: [String], local: Bool) -> [String:Any] {
            var properties: [String:Any] = [:]
            for key in keys { let range = PhotoAIPlan.range(key,local:local); properties[key] = numericSchema(range.lowerBound,range.upperBound,step:key == "exposure" ? 0.05 : (range.upperBound <= 3 ? 0.01 : 1)) }
            return ["type":"object","properties":properties,"additionalProperties":false]
        }
        func region(_ kinds: [String], geometryKeys: [String] = [], requiredGeometry: [String] = []) -> [String:Any] {
            var properties: [String:Any] = ["kind":["type":"string","enum":kinds],"name":["type":"string","maxLength":80],"inverted":["type":"boolean"],"adjustments":adjustments(Array(PhotoAIPlan.localKeys.keys),local:true)]
            properties["target"] = ["type":"string","enum":kinds.contains("luminanceRange") ? ["highlights","shadows","region"] : (kinds.contains("person") ? ["subject","background"] : ["region"])]
            properties["brightness"] = ["type":"string","enum":["brighten","darken","unchanged"]]
            var required = ["kind","adjustments","target","brightness"]
            if !geometryKeys.isEmpty {
                let fields = Dictionary(uniqueKeysWithValues:geometryKeys.map { ($0,numericSchema(0,1,step:0.01)) })
                properties["geometry"] = ["type":"object","properties":fields,"required":requiredGeometry,"additionalProperties":false]
                required.append("geometry")
            }
            return ["type":"object","properties":properties,"required":required,"additionalProperties":false]
        }
        let regions = [region(["person","subject","foreground"]),region(["linear"],geometryKeys:["x0","y0","x1","y1","feather"],requiredGeometry:["x0","y0","x1","y1"]),region(["radial"],geometryKeys:["x0","y0","radiusX","radiusY","feather"],requiredGeometry:["x0","y0","radiusX","radiusY"]),region(["luminanceRange"],geometryKeys:["lumLow","lumHigh","lumSoft"],requiredGeometry:["lumLow","lumHigh"])]
        var result: [String:Any] = ["type":"object","properties":["summary":["type":"string","maxLength":160],"adjustments":adjustments(Array(PhotoAIPlan.keys.keys),local:false),"masks":["type":"array","items":["anyOf":regions],"maxItems":4]],"required":["summary","adjustments","masks"],"additionalProperties":false]
        var properties = result["properties"] as! [String:Any]
        func object(_ fields: [String:Any]) -> [String:Any] { ["type":"object","properties":fields,"additionalProperties":false] }
        func number(_ low: Double,_ high: Double) -> [String:Any] { numericSchema(low,high,step:high <= 1 ? 0.01 : 1) }
        let hsl = object(["hue":number(-60,60),"sat":number(-100,100),"lum":number(-100,100)])
        properties["hsl"] = object(Dictionary(uniqueKeysWithValues:PhotoAIPlan.bands.map { ($0,hsl) }))
        let grade = object(["hue":number(0,360),"sat":number(0,100),"lum":number(-100,100)])
        properties["grading"] = object(Dictionary(uniqueKeysWithValues:PhotoAIPlan.gradeKeys.keys.map { ($0,grade) }))
        let point: [String:Any] = ["type":"array","items":number(0,1),"minItems":2,"maxItems":2]
        let curve: [String:Any] = ["type":"array","items":point,"minItems":5,"maxItems":5]
        properties["curves"] = object(Dictionary(uniqueKeysWithValues:PhotoAIPlan.curveKeys.keys.map { ($0,curve) }))
        result["properties"] = properties
        return result
    }

    static func requestedMaskKinds(_ instruction: String) -> Set<String> {
        let text = instruction.lowercased()
        let names: [(String,[String])] = [("luminanceRange",["亮度范围","luminancerange"]),("linear",["线性渐变","线性蒙版"]),("radial",["径向渐变","径向蒙版"]),("person",["人物蒙版"]),("subject",["主体蒙版"]),("foreground",["前景蒙版"])]
        return Set(names.filter { $0.1.contains(where:text.contains) }.map(\.0))
    }
    static func schema(for instruction: String) -> [String:Any] {
        let kinds = requestedMaskKinds(instruction)
        var result = schema
        guard !kinds.isEmpty, var properties = result["properties"] as? [String:Any], var masks = properties["masks"] as? [String:Any], let items = masks["items"] as? [String:Any], let variants = items["anyOf"] as? [[String:Any]] else { return result }
        let selected: [[String:Any]] = variants.compactMap { original in
            guard var fields = original["properties"] as? [String:Any], var kind = fields["kind"] as? [String:Any], let choices = kind["enum"] as? [String] else { return nil }
            let allowed = choices.filter(kinds.contains)
            guard !allowed.isEmpty else { return nil }
            var variant = original; kind["enum"] = allowed; fields["kind"] = kind; variant["properties"] = fields
            return variant
        }
        masks["items"] = selected.count == 1 ? selected[0] : ["anyOf":selected]
        properties["masks"] = masks; result["properties"] = properties
        return result
    }

    private func request(jpeg: Data, prompt: String, schema: [String:Any], tokens: Int, cloud: CloudVision?) async throws -> String {
        if let cloud { return try await cloud.request(jpeg:jpeg,prompt:prompt,tokens:tokens) }
        try await ensureReady()
        var request = URLRequest(url:endpoint.appendingPathComponent("v1/chat/completions")); request.httpMethod = "POST"; request.timeoutInterval = 240
        request.setValue("application/json",forHTTPHeaderField:"Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject:["model":directory.appendingPathComponent("model").path,"adapter_path":try adapterDirectory()?.path as Any? ?? NSNull(),"messages":[["role":"user","content":[["type":"text","text":prompt],["type":"image_url","image_url":["url":"data:image/jpeg;base64,"+jpeg.base64EncodedString()]]]]],"max_tokens":tokens,"temperature":0,"response_format":["type":"json_schema","json_schema":["name":"phos_edit","schema":schema]]],options:[.sortedKeys])
        let (data,response) = try await session.data(for:request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw PhotoAIError(message:"本地模型请求失败，请检查服务日志。") }
        struct Response: Decodable { struct Choice: Decodable { struct Message: Decodable { let content: String }; let message: Message; let finish_reason: String? }; let choices: [Choice] }
        let responseBody = try JSONDecoder().decode(Response.self,from:data)
        guard let choice = responseBody.choices.first else { throw PhotoAIError(message:"模型没有返回建议。") }
        lastResponseText = choice.message.content
        guard choice.finish_reason != "length" else { throw PhotoAIError(message:"模型输出被截断，请简化要求后重试。") }
        return choice.message.content
    }
    func crop(jpeg: Data, instruction: String, cloud: CloudVision? = nil) async throws -> PhotoAICrop {
        try Self.validateCapabilityRequest(instruction)
        if let explicit = try PhotoAICrop.explicit(instruction) { return explicit }
        let size = try PhotoAICropComposition.previewSize(jpeg)
        let subject = await Task.detached(priority:.userInitiated) { PhotoAICropComposition.protectedBounds(jpeg) }.value
        try Task.checkCancellation()
        if let ratio = PhotoAICropComposition.requestedAspect(instruction) {
            return try PhotoAICropComposition.compose(PhotoAICropComposition.full,size:size,aspect:ratio,protected:subject)
        }
        let number = Self.numericSchema(0,1,step:0.01)
        let schema: [String:Any] = ["type":"object","properties":["x":number,"y":number,"width":number,"height":number],"required":["x","y","width","height"],"additionalProperties":false]
        let prompt = Self.cropPrompt(instruction:instruction)
        var feedback = ""
        for _ in 0..<2 {
            try Task.checkCancellation()
            let text = try await request(jpeg:jpeg,prompt:prompt+feedback,schema:schema,tokens:180,cloud:cloud)
            do {
                let crop = try JSONDecoder().decode(PhotoAICrop.self,from:Data(text.utf8))
                return try PhotoAICropComposition.compose(crop,size:size,protected:subject)
            } catch {
                feedback = "\nInvalid previous crop: x+width and y+height must be <=1, width,height>=0.35, area>=0.4. Preserve the entire detected subject; use the full image if a safe crop is unclear."
            }
        }
        return PhotoAICropComposition.full
    }
    func plan(jpeg: Data, instruction: String, base: EditParams, budget: PhotoAIRequestBudget? = nil, repairHint: String = "", cloud: CloudVision? = nil) async throws -> PhotoAIPlan {
        lastEditingAttempts = []
        try Self.validateCapabilityRequest(instruction)
        try Self.validateExplicitNumericRequest(instruction)
        let generationBudget = budget ?? PhotoAIRequestBudget()
        var prompt = try Self.editingPrompt(instruction:instruction,base:cloud == nil ? base : CloudVision.context(base))
        if cloud != nil { prompt += CloudVision.instructions(base) }
        if let statsLine = PhotoAIImageStats.line(forJPEG: jpeg) {
            prompt += "\n" + statsLine
        }
        var feedback = repairHint
        var lastError: Error = PhotoAIError(message:"模型建议未通过校验。")
        for _ in 0..<min(2,generationBudget.remaining) {
            try Task.checkCancellation()
            try generationBudget.take()
            let text = try await request(jpeg:jpeg,prompt:prompt+feedback,schema:Self.editingSchema(instruction),tokens:1800,cloud:cloud)
            if cloud == nil { lastEditingAttempts.append(text) }
            do {
                let raw = try PhotoAIPlan.decode(text)
                if cloud != nil {
                    guard raw.masks.allSatisfy({ $0.brightness != nil && $0.target != nil }) else {
                        throw PhotoAIError(message:L10n.tr("每个蒙版都需要 target 和 brightness。"))
                    }
                    _ = try raw.applying(to:base)
                }
                var plan = try raw.enforcing(instruction)
                let requested = Self.requestedMaskKinds(instruction)
                guard requested.isEmpty || plan.masks.allSatisfy({ requested.contains($0.kind) }) else { throw PhotoAIError(message:"模型未遵循指定的蒙版类型。") }
                plan.masks = try plan.masks.map(PhotoAIPlan.canonical)
                try Self.validateRequested(plan,base:base,instruction:instruction)
                return plan
            } catch {
                lastError = error
                feedback = "\nYour previous output failed validation: "+error.localizedDescription+" Return a corrected complete plan. Do not claim changes that leave slider/curve values unchanged."
                if error.localizedDescription.contains("曲线"), let hint = Self.curveRepairHint(instruction:instruction,base:base) { feedback += hint }
            }
        }
        throw lastError
    }
}

@MainActor final class PhotoAIEditor: ObservableObject {
    @Published private(set) var cloud: CloudVision?
    func useCloud(_ value: CloudVision?) {
        cancel()
        cloud = value
        message = value == nil ? "已切回本地推理。" : "已启用云端，生成建议时将使用所选服务。"
    }
    @Published var busy = false
    @Published var message = "用一句话描述想要的光线和色彩。所有分析均在本机完成。"
    @Published var before: CGImage?
    @Published var after: CGImage?
    @Published var candidate: EditParams?
    @Published var summary = ""
    @Published var detail = ""
    var base: EditParams?
    var photoID: UUID?
    private var task: Task<Void,Never>?
    private var requestID = UUID()
    func cancel() { requestID = UUID(); task?.cancel(); task = nil; busy = false }
    struct Turn {
        let instruction: String
        let summary: String
        let detail: String
        let target: EditParams
        let providerID: UUID?
        var strength = 1.0
    }
    @Published private(set) var turns = [Turn]()
    @Published var comparing = false
    var strength: Double { turns.last?.strength ?? 1 }
    var live: EditParams? { comparing ? base : candidate }

    func reset() {
        cancel()
        turns.removeAll()
        comparing = false
        before = nil
        after = nil
        candidate = nil
        base = nil
        photoID = nil
        summary = ""
        detail = ""
        message = cloud == nil ? "用一句话描述想要的光线和色彩。所有分析均在本机完成。" : "已启用云端，生成建议时将使用所选服务。"
    }

    func setStrength(_ amount: Double) {
        guard !busy, let base, let last = turns.last else { return }
        comparing = false
        turns[turns.count-1].strength = min(1.5, max(0,amount))
        candidate = .blended(from: base, to: last.target, amount: strength)
    }

    func back() {
        guard !busy, !turns.isEmpty else { return }
        turns.removeLast()
        guard let last = turns.last else { reset(); return }
        summary = last.summary
        detail = last.detail
        after = nil
        setStrength(last.strength)
        message = "已回退到上一轮建议。"
    }

    func generate(state: AppState, instruction: String, autoCrop: Bool = false) {
        cancel()
        state.parameterEdits.finishCurrent()
        state.cancelMaskDrawing()
        guard let source = state.source, let id = state.current?.id, !state.syncRunning else { return }
        let original = state.params
        if photoID != id || base != original { reset() }
        let token = UUID()
        requestID = token
        base = original
        photoID = id
        comparing = false
        let start = candidate ?? original
        let cloud = self.cloud
        let history = turns.suffix(4).filter { $0.providerID == cloud?.id }.map { String($0.instruction.prefix(120)) + " → " + String($0.summary.prefix(100)) }
        let context = history.isEmpty ? "" : "\n前几轮已完成（仅供理解，不重复执行）："+history.joined(separator:"；")+"。只处理本轮要求。"
        busy = true
        message = "正在分析当前效果…"
        task = Task { [weak self] in
            guard let self else { return }
            defer { if requestID == token { busy = false } }
            do {
                try Task.checkCancellation()
                try PhotoAIService.validateCapabilityRequest(instruction)
                try PhotoAIService.validateExplicitNumericRequest(instruction)
                let input = try await Task.detached(priority:.userInitiated) { try Self.preview(source:source,params:start) }.value
                try Task.checkCancellation()
                if before == nil { before = input.0 }
                var framed = start
                if autoCrop && PhotoAIService.shouldAttemptCrop(instruction) {
                    message = "正在分析构图…"
                    let size = CGSize(width: input.0.width, height: input.0.height)
                    if let explicit = try PhotoAICrop.explicit(instruction) {
                        framed = try explicit.applying(to:start,imageSize:size)
                    } else if PhotoAICropComposition.requestedAspect(instruction) != nil ||
                                instruction.range(of:"左边|右边|上边|下边|边缘|%",options:.regularExpression) != nil {
                        let crop = try await PhotoAIService.shared.crop(jpeg:input.1,instruction:instruction,cloud:cloud)
                        framed = try crop.applying(to:start,imageSize:size)
                    } else {
                        framed = await Task.detached(priority:.userInitiated) {
                            let crops = NeuralAestheticEngine.suggestCrops(for: CIImage(cgImage: input.0), maxCount: 3)
                            for c in crops {
                                let box = PhotoAICrop(x:c.x,y:c.y,width:c.width,height:c.height)
                                if let result = try? box.applying(to:start,imageSize:size) { return result }
                            }
                            return start
                        }.value
                    }
                    try Task.checkCancellation()
                    for mask in framed.masks where mask.kind.usesVision { Engine.invalidateAIMask(id:mask.id) }
                }
                let route = QwenRoute(instruction, base:framed, cropEnabled:autoCrop)
                let working = route.params
                if working.portrait != framed.portrait || working.masks.dropFirst(framed.masks.count).contains(where: { [.eyes,.faceSkin,.teeth].contains($0.kind) }) {
                    let hasFace = await Task.detached(priority:.userInitiated) {
                        MaskEngine.hasDetectedFace(in: CIImage(cgImage:input.0),photoCacheID:nil)
                    }.value
                    try Task.checkCancellation()
                    guard hasFace else { throw PhotoAIError(message:"未检测到人脸，本轮未应用。请检查照片或移除人像指令。") }
                }
                let prompt = route.prompt
                let protectOutside = PhotoAILocalIntent.onlyLocal(prompt)
                var plan = PhotoAIPlan(summary:"", adjustments:[:], masks:[])
                var proposed = working
                if !prompt.isEmpty {
                    let jpeg = working == start ? input.1 : try await Task.detached(priority:.userInitiated) {
                        try Self.preview(source:source,params:working).1
                    }.value
                    try Task.checkCancellation()
                    message = "正在分析色彩、曲线与局部光线…"
                    let budget = PhotoAIRequestBudget()
                    var hint = context
                    while true {
                        plan = try await PhotoAIService.shared.plan(jpeg:jpeg,instruction:prompt,base:working,budget:budget,repairHint:hint,cloud:cloud)
                        try Task.checkCancellation()
                        proposed = try plan.applying(to:working)
                        do {
                            try await Self.check(source, working, proposed, plan.masks, protectOutside)
                            break
                        } catch {
                            try Task.checkCancellation()
                            guard budget.remaining > 0 else { throw error }
                            hint = context + "\n请修正上次渲染校验问题：" + error.localizedDescription
                        }
                    }
                }
                try Task.checkCancellation()
                guard proposed != start else { message = "本轮没有新改动，已保留当前效果。"; return }
                message = "正在自检成片…"
                var (rendered, stats) = try await Self.inspect(source, proposed)
                try Task.checkCancellation()
                var note = "自检通过"
                if stats.score > 0 {
                    message = "正在根据成片诊断复核建议…"
                    note = "自检提示，保留初稿"
                    let fixPrompt = "只修正成片诊断超标项，保留当前风格和所有蒙版，不新增蒙版。"
                    let hint = "\n成片诊断：" + stats.summary + "。仅降低过曝或死黑比例、纠正明显肤色偏色。原始要求：" + instruction
                    do {
                        let fix = try await PhotoAIService.shared.plan(jpeg:rendered.1,instruction:fixPrompt,base:proposed,budget:PhotoAIRequestBudget(limit:1),repairHint:hint,cloud:cloud)
                        try Task.checkCancellation()
                        let safe: Set<String> = ["exposure","highlights","shadows","whites","blacks","tint","temperature"]
                        if !protectOutside, !prompt.isEmpty, prompt.range(of:"[0-9]",options:.regularExpression) == nil,
                           fix.masks.isEmpty, fix.curves?.isEmpty != false,
                           fix.hsl?.isEmpty != false, fix.grading?.isEmpty != false,
                           Set(fix.adjustments.keys).isSubset(of:safe) {
                            var merged = plan
                            merged.adjustments.merge(fix.adjustments) { _,new in new }
                            try PhotoAIService.validateRequested(merged,base:working,instruction:prompt)
                            let fixed = try merged.applying(to:working)
                            for key in fix.adjustments.keys {
                                guard let path = PhotoAIPlan.keys[key],
                                      abs(fixed[keyPath:path] - proposed[keyPath:path]) <= (key == "exposure" ? 0.5 : 25) else {
                                    throw PhotoAIError(message:"自动修正幅度过大。")
                                }
                            }
                            try await Self.check(source,working,fixed,merged.masks,protectOutside)
                            let (image, revised) = try await Self.inspect(source,fixed)
                            if revised.score < stats.score, revised.cast <= stats.cast,
                               revised.white <= max(0.025,stats.white), revised.black <= max(0.045,stats.black) {
                                proposed = fixed
                                rendered = image
                                stats = revised
                                plan = merged
                                note = "已按成片修正一次"
                            }
                        }
                    } catch {
                        try Task.checkCancellation()
                        note = "自动修正未通过，保留初稿"
                    }
                }
                try Task.checkCancellation()
                guard requestID == token, state.current?.id == id, state.params == original else { throw PhotoAIError(message:"照片或参数已变化，请重新生成建议。") }
                let labels = route.labels + (framed != start ? ["已优化裁切"] : []) + [plan.summary]
                summary = labels.filter { !$0.isEmpty }.map(L10n.tr).joined(separator:" · ")
                detail = [plan.detail,L10n.tr(note),stats.summary].filter { !$0.isEmpty }.joined(separator:" · ")
                turns.append(Turn(instruction:instruction, summary:summary, detail:detail, target:proposed, providerID:cloud?.id))
                candidate = proposed
                after = rendered.0
                message = "可继续微调，应用后可用 ⌘Z 撤销。"
            } catch { if requestID == token { message = Task.isCancelled ? "已取消。" : error.localizedDescription } }
        }
    }

    nonisolated private static func check(_ source: CIImage, _ base: EditParams, _ target: EditParams,
                                          _ regions: [PhotoAIPlan.Region], _ local: Bool) async throws {
        guard !regions.isEmpty else { return }
        try await Task.detached(priority:.userInitiated) {
            try PhotoAIDirectionCheck.validate(source:source,base:base,proposed:target,regions:regions,protectOutside:local)
        }.value
    }

    nonisolated private static func inspect(_ source: CIImage, _ params: EditParams) async throws -> ((CGImage,Data),QwenDiagnostics) {
        try await Task.detached(priority:.userInitiated) {
            let image = try preview(source:source,params:params)
            return (image,QwenDiagnostics.measure(image.0))
        }.value
    }
    nonisolated static func preview(source: CIImage, params: EditParams) throws -> (CGImage,Data) {
        let scale = min(1,1024/max(source.extent.width,source.extent.height))
        let result = Engine.render(source.transformed(by:CGAffineTransform(scaleX:scale,y:scale)),params,useStageCache:false,deferHeavyNeuralOps:false)
        guard let cg = Engine.ctx.createCGImage(result,from:result.extent,format:.RGBA8,colorSpace:Engine.srgb) else { throw PhotoAIError(message:"无法生成预览。") }
        let data = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(data,UTType.jpeg.identifier as CFString,1,nil) else { throw PhotoAIError(message:"无法编码预览。") }
        CGImageDestinationAddImage(writer,cg,[kCGImageDestinationLossyCompressionQuality:0.85] as CFDictionary)
        guard CGImageDestinationFinalize(writer) else { throw PhotoAIError(message:"预览编码失败。") }
        return (cg,data as Data)
    }
}

@MainActor
final class PhotoAIEnvironmentInstaller: ObservableObject {
    static let shared = PhotoAIEnvironmentInstaller()

    @Published private(set) var isInstalling = false
    @Published private(set) var isCancelling = false
    private(set) var installationID: UUID?
    @Published private(set) var statusText = ""
    @Published private(set) var logTail = ""
    @Published private(set) var isBaseModelReady = false
    @Published private(set) var isVenvReady = false
    @Published private(set) var isAdapterInstalled = false

    var isFullyReady: Bool { isBaseModelReady && isVenvReady && isAdapterInstalled }

    private var installTask: Task<Void, Never>?

    private init() {
        refreshStatus()
    }

    var targetDirectory: URL {
        let custom = UserDefaults.standard.string(forKey: "photoAIEnvironment")?.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = (custom?.isEmpty == false) ? custom! : (NSHomeDirectory() + "/Library/Application Support/Phos/MLX")
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    func refreshStatus() {
        let dir = targetDirectory
        let fm = FileManager.default
        let hasPython = fm.fileExists(atPath: dir.appendingPathComponent(".venv/bin/python").path)
        let hasMarker = fm.fileExists(atPath: dir.appendingPathComponent(".venv/.phos-ready").path)
        let hasLegacyMLXVLM: Bool = {
            let libDir = dir.appendingPathComponent(".venv/lib", isDirectory: true)
            guard let entries = try? fm.contentsOfDirectory(at: libDir, includingPropertiesForKeys: nil) else { return false }
            return entries.contains { entry in
                entry.lastPathComponent.hasPrefix("python")
                    && fm.fileExists(atPath: entry.appendingPathComponent("site-packages/mlx_vlm").path)
            }
        }()
        isVenvReady = hasPython && (hasMarker || hasLegacyMLXVLM)
        isBaseModelReady = fm.fileExists(atPath: dir.appendingPathComponent("model/config.json").path)
        isAdapterInstalled = fm.fileExists(atPath: dir.appendingPathComponent("adapter/manifest.json").path)
            && fm.fileExists(atPath: dir.appendingPathComponent("adapter/adapters.safetensors").path)
    }

    func cancel() {
        guard isInstalling, !isCancelling else { return }
        isCancelling = true
        statusText = L10n.tr("正在取消，已安装的项目会保留…")
        installTask?.cancel()
    }

    func startOneClickInstall(preferChinaMirror: Bool, adapterOnly: Bool = false) {
        guard !isInstalling else { return }
        refreshStatus()
        installationID = UUID()
        isInstalling = true
        isCancelling = false
        logTail = ""
        statusText = L10n.tr(adapterOnly ? "准备下载 Stage-4d DPO-v4d 微调权重…" : "正在检查 Python 3.11 与本地模型环境…")

        installTask = Task { [weak self] in
            guard let self else { return }
            do {
                try Task.checkCancellation()
                guard let scriptURL = self.findInstallerScript() else {
                    throw PhotoAIError(message: "应用包内缺少 install_model.py，请重新构建或下载完整 Phos 安装包。")
                }
                let dir = self.targetDirectory
                let pythonExec: String
                if adapterOnly {
                    guard let py = self.findAnyPython3() else {
                        throw PhotoAIError(message: "未找到可用的 Python 3，请先安装 Python 3.11。")
                    }
                    pythonExec = py
                } else if let py311 = self.findPython311() {
                    pythonExec = py311
                } else {
                    self.appendLog(L10n.tr("未检测到 Python 3.11，正在下载官方 Python 3.11.9 安装包…"))
                    let pkgURL = try await self.downloadPython311Pkg(preferChinaMirror: preferChinaMirror)
                    defer { try? FileManager.default.removeItem(at: pkgURL) }
                    try Task.checkCancellation()
                    self.appendLog(L10n.tr("请在系统弹窗中授权安装 Python 3.11.9…"))
                    try await self.installPkgWithAdminPrompt(pkgURL)
                    guard let installedPy311 = self.findPython311() else {
                        throw PhotoAIError(message: "Python 3.11 安装后仍未检测到可执行文件，请手动安装后重试。")
                    }
                    pythonExec = installedPy311
                }

                try Task.checkCancellation()
                let args: [String] = adapterOnly
                    ? ["--install-adapter", "--environment", dir.path]
                    : ["--with-adapter", "--resume", "--environment", dir.path]

                self.appendLog(L10n.tr(adapterOnly ? "正在下载并校验 DPO-v4d 适配器…" : "正在配置 MLX 环境、3.1 GB 底模与 DPO-v4d 适配器…"))
                try await self.runPythonScript(
                    executablePath: pythonExec,
                    scriptURL: scriptURL,
                    arguments: args,
                    preferChinaMirror: preferChinaMirror
                )
                try Task.checkCancellation()
                UserDefaults.standard.set(dir.path, forKey: "photoAIEnvironment")
                self.refreshStatus()
                self.statusText = L10n.tr(adapterOnly ? "Stage-4d DPO-v4d 微调权重已安装完成。" : "Qwen3-VL-4B 与 DPO-v4d 环境已一键配置完成。")
            } catch {
                if Task.isCancelled || error is CancellationError {
                    self.statusText = L10n.tr("已取消本地模型配置。")
                } else {
                    self.appendLog(error.localizedDescription)
                }
            }
            self.refreshStatus()
            self.installationID = nil
            self.isInstalling = false
            self.isCancelling = false
            self.installTask = nil
        }
    }

    private func appendLog(_ line: String) {
        let clean = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        statusText = clean
        var lines = logTail.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        lines.append(clean)
        if lines.count > 6 {
            lines.removeFirst(lines.count - 6)
        }
        logTail = lines.joined(separator: "\n")
    }

    private func findPython311() -> String? {
        let fm = FileManager.default
        let candidates = [
            "/Library/Frameworks/Python.framework/Versions/3.11/bin/python3.11",
            "/opt/homebrew/bin/python3.11",
            "/usr/local/bin/python3.11",
            NSHomeDirectory() + "/.local/bin/python3.11",
            "/usr/bin/python3.11"
        ]
        return candidates.first(where: { fm.isExecutableFile(atPath: $0) })
    }

    private func findAnyPython3() -> String? {
        if let py311 = findPython311() { return py311 }
        let fm = FileManager.default
        let candidates = ["/usr/bin/python3", "/opt/homebrew/bin/python3", "/usr/local/bin/python3"]
        return candidates.first(where: { fm.isExecutableFile(atPath: $0) })
    }

    private func findInstallerScript() -> URL? {
        let fm = FileManager.default
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("PhotoAIRuntime/install_model.py"),
           fm.fileExists(atPath: bundled.path) {
            return bundled
        }
        let devFallback = URL(fileURLWithPath: fm.currentDirectoryPath)
            .appendingPathComponent("Tools/OptionalModel/install_model.py")
        if fm.fileExists(atPath: devFallback.path) {
            return devFallback
        }
        return nil
    }

    private func downloadPython311Pkg(preferChinaMirror: Bool) async throws -> URL {
        let mirrorURL = "https://mirrors.huaweicloud.com/python/3.11.9/python-3.11.9-macos11.pkg"
        let officialURL = "https://www.python.org/ftp/python/3.11.9/python-3.11.9-macos11.pkg"
        let urls = preferChinaMirror ? [mirrorURL, officialURL] : [officialURL, mirrorURL]

        for raw in urls {
            try Task.checkCancellation()
            guard let url = URL(string: raw) else { continue }
            statusText = L10n.tr("正在下载 Python 3.11.9：\(url.host ?? raw)…")
            var req = URLRequest(url: url)
            req.timeoutInterval = 45
            do {
                let (tempURL, resp) = try await URLSession.shared.download(for: req)
                guard (resp as? HTTPURLResponse)?.statusCode == 200 else { continue }
                let attrs = try FileManager.default.attributesOfItem(atPath: tempURL.path)
                let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                guard size > 10_000_000 else { continue }
                let dst = FileManager.default.temporaryDirectory.appendingPathComponent("phos-python-3.11.9.pkg")
                try? FileManager.default.removeItem(at: dst)
                try FileManager.default.moveItem(at: tempURL, to: dst)
                return dst
            } catch {
                if error is CancellationError { throw error }
                continue
            }
        }
        throw PhotoAIError(message: "Python 3.11.9 安装包下载失败，请检查网络连接或手动安装 Python 3.11。")
    }

    private func installPkgWithAdminPrompt(_ pkgURL: URL) async throws {
        let escapedPath = pkgURL.path.replacingOccurrences(of: "'", with: "'\\''")
        let shellCmd = "/usr/sbin/installer -pkg '\(escapedPath)' -target /"
        let appleScript = "do shell script \"\(shellCmd.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\" with administrator privileges"

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", appleScript]

        let exitCode: Int32 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        try Task.checkCancellation()
                        try p.run()
                        if Task.isCancelled && p.isRunning { p.terminate() }
                        p.waitUntilExit()
                        cont.resume(returning: p.terminationStatus)
                    } catch {
                        cont.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            if p.isRunning { p.terminate() }
        }
        try Task.checkCancellation()
        guard exitCode == 0 else {
            throw PhotoAIError(message: "未完成 Python 3.11 授权安装（用户取消或授权失败）。")
        }
    }

    private func runPythonScript(
        executablePath: String,
        scriptURL: URL,
        arguments: [String],
        preferChinaMirror: Bool
    ) async throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executablePath)
        proc.arguments = [scriptURL.path] + arguments
        var env = ProcessInfo.processInfo.environment
        env["PYTHONUNBUFFERED"] = "1"
        env["PHOS_PREFER_CHINA_MIRROR"] = preferChinaMirror ? "1" : "0"
        env["HF_ENDPOINT"] = preferChinaMirror ? "https://hf-mirror.com" : "https://huggingface.co"
        if preferChinaMirror {
            env["PIP_INDEX_URL"] = "https://pypi.tuna.tsinghua.edu.cn/simple"
            env["PIP_TRUSTED_HOST"] = "pypi.tuna.tsinghua.edu.cn"
        } else {
            env.removeValue(forKey: "PIP_INDEX_URL")
            env.removeValue(forKey: "PIP_TRUSTED_HOST")
        }
        proc.environment = env

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe

        final class LineCollector: @unchecked Sendable {
            private let lock = NSLock()
            private var buffer = Data()
            private var lastNonEmptyLine = ""
            private var lastErrorLine = ""
            private let onLine: @Sendable (String) -> Void
            init(onLine: @escaping @Sendable (String) -> Void) { self.onLine = onLine }

            private static func nextDelimiterRange(in data: Data) -> Range<Data.Index>? {
                let lf = data.firstRange(of: Data([0x0A]))
                let cr = data.firstRange(of: Data([0x0D]))
                switch (lf, cr) {
                case let (a?, b?): return a.lowerBound <= b.lowerBound ? a : b
                case let (a?, nil): return a
                case let (nil, b?): return b
                case (nil, nil): return nil
                }
            }

            private func recordLine(_ line: String) {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                lastNonEmptyLine = trimmed
                if trimmed.contains("RuntimeError:")
                    || trimmed.contains("下载失败")
                    || trimmed.contains("校验失败")
                    || trimmed.contains("ERROR:")
                    || trimmed.contains("Error:") {
                    lastErrorLine = trimmed
                }
            }

            func append(_ chunk: Data) {
                lock.lock()
                buffer.append(chunk)
                while let range = Self.nextDelimiterRange(in: buffer) {
                    let lineData = buffer.subdata(in: 0..<range.lowerBound)
                    buffer.removeSubrange(0..<range.upperBound)
                    if let line = String(data: lineData, encoding: .utf8) {
                        recordLine(line)
                        onLine(line)
                    }
                }
                lock.unlock()
            }

            func flush() {
                lock.lock()
                if !buffer.isEmpty, let line = String(data: buffer, encoding: .utf8) {
                    recordLine(line)
                    onLine(line)
                    buffer.removeAll()
                }
                lock.unlock()
            }

            func errorSummary() -> String {
                lock.lock()
                defer { lock.unlock() }
                return lastErrorLine.isEmpty ? lastNonEmptyLine : lastErrorLine
            }
        }

        let current = installationID
        let collector = LineCollector { [weak self] line in
            Task { @MainActor [weak self] in
                guard let self, self.installationID == current, !self.isCancelling else { return }
                self.appendLog(line)
            }
        }

        let readHandle = pipe.fileHandleForReading
        let ioQueue = DispatchQueue(label: "phos.photoai.installer.pipe")
        var pipeClosed = false
        var processTerminated = false
        var exitCode: Int32 = -1
        var eofReached = false
        var resumed = false

        let status: Int32 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                func finishIfReady() {
                    guard !resumed else { return }
                    if processTerminated && eofReached {
                        resumed = true
                        collector.flush()
                        if !pipeClosed {
                            pipeClosed = true
                            try? readHandle.close()
                        }
                        cont.resume(returning: exitCode)
                    }
                }

                readHandle.readabilityHandler = { handle in
                    ioQueue.async {
                        guard !pipeClosed else { return }
                        let data = handle.availableData
                        if data.isEmpty {
                            handle.readabilityHandler = nil
                            eofReached = true
                            finishIfReady()
                        } else {
                            collector.append(data)
                        }
                    }
                }

                proc.terminationHandler = { process in
                    ioQueue.async {
                        processTerminated = true
                        exitCode = process.terminationStatus
                        if !eofReached && !pipeClosed {
                            readHandle.readabilityHandler = nil
                            while true {
                                let chunk = readHandle.availableData
                                if chunk.isEmpty { break }
                                collector.append(chunk)
                            }
                            eofReached = true
                        }
                        finishIfReady()
                    }
                }
                do {
                    try Task.checkCancellation()
                    try proc.run()
                    if Task.isCancelled && proc.isRunning { proc.terminate() }
                } catch {
                    ioQueue.async {
                        readHandle.readabilityHandler = nil
                        if !pipeClosed {
                            pipeClosed = true
                            try? readHandle.close()
                        }
                        if !resumed {
                            resumed = true
                            cont.resume(throwing: error)
                        }
                    }
                }
            }
        } onCancel: {
            if proc.isRunning { proc.terminate() }
        }

        try Task.checkCancellation()
        if status != 0 {
            let detail = collector.errorSummary()
            if detail.isEmpty {
                throw PhotoAIError(message: "本地模型配置脚本退出异常（状态码 \(status)），请查看日志输出。")
            }
            throw PhotoAIError(message: "本地模型配置失败（状态码 \(status)）：\(detail)")
        }
    }
}

struct PhotoAISheet: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @ObservedObject private var installer = PhotoAIEnvironmentInstaller.shared
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @StateObject private var editor = PhotoAIEditor()
    @State private var autoCrop = true
    @State private var preferChinaMirror = AIModelHub.defaultUseChinaMirror
    @State private var instruction = L10n.tr("自然通透，平衡明暗，保留现场氛围；必要时用蒙版做局部调整。")
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Label(L10n.tr("AI 修图"),systemImage:"sparkles.rectangle.stack").font(.title2.bold())
                Spacer()
                if editor.cloud == nil { Text(L10n.tr("本地 · Qwen3-VL 4B · 微调实验版")).font(.caption).foregroundStyle(.secondary) }
            }
            Text(state.current?.url.lastPathComponent ?? L10n.tr("请先打开照片")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            CloudAccessRow(editor:editor)
            ScrollView {
                VStack(alignment:.leading,spacing:12) {
            QwenControls(state:state,editor:editor,instruction:$instruction,autoCrop:autoCrop) {
                guard let p = editor.candidate, state.applyAICandidate(p,statusMessage:"已应用 AI 修图，可撤销") else { return false }
                dismiss()
                return true
            }
            TextField(L10n.tr("描述想要的效果…"),text:$instruction,axis:.vertical).lineLimit(2...4).textFieldStyle(WorkspaceTextFieldStyle()).disabled(editor.busy)
            Toggle(L10n.tr("按指令裁切"),isOn:$autoCrop).disabled(editor.busy)
            HStack(spacing:12) {
                image(editor.before ?? state.preview,title:"当前效果")
                image(editor.candidate == nil ? nil : state.preview,title:editor.comparing ? "原图（对比中）" : "AI 建议预览")
            }
            if !editor.summary.isEmpty { Text(L10n.tr(editor.summary)).font(.callout).textSelection(.enabled) }
            if !editor.detail.isEmpty { Text(L10n.tr(editor.detail)).font(.caption).foregroundStyle(.secondary) }
            if let candidate = editor.candidate, let base = editor.base {
                Text(PhotoAIPlan.keys.keys.sorted().compactMap { key -> String? in
                    guard let path = PhotoAIPlan.keys[key], candidate[keyPath:path] != base[keyPath:path] else { return nil }
                    return "\(L10n.tr(ParameterDescriptor.named(key).label)) \(String(format:"%.2f",candidate[keyPath:path]))"
                }.joined(separator:" · ") + L10n.tr(" · 新增蒙版 \(candidate.masks.count-base.masks.count)"))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            HStack { if editor.busy { ProgressView().controlSize(.small) }; Text(L10n.tr(editor.message)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true) }
            if installer.isInstalling || !installer.statusText.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        if installer.isInstalling { ProgressView().controlSize(.mini) }
                        Text(installer.statusText).font(.caption).foregroundStyle(WorkspaceTokens.accent).lineLimit(2)
                        Spacer()
                        if installer.isInstalling {
                            Button(L10n.tr("取消配置")) { installer.cancel() }.controlSize(.mini)
                        }
                    }
                    if !installer.logTail.isEmpty {
                        Text(installer.logTail)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(6)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)))
                    }
                }
            }
                }
            }
            .frame(maxHeight: 500)
            HStack {
                if editor.cloud == nil {
                    Toggle(L10n.tr("国内镜像"), isOn: $preferChinaMirror)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                        .disabled(installer.isInstalling || editor.busy)
                    Button(L10n.tr(installer.isFullyReady ? "重检/更新权重" : "一键配置模型与环境")) {
                        installer.startOneClickInstall(preferChinaMirror: preferChinaMirror, adapterOnly: false)
                    }
                    .disabled(installer.isInstalling || editor.busy)
                    Button(L10n.tr("选择模型环境")) { chooseEnvironment() }.disabled(editor.busy || installer.isInstalling)
                }
                Spacer()
                Button(L10n.tr(editor.busy ? "取消分析" : "关闭")) { if editor.busy { editor.cancel(); editor.message = "已取消。" } else { dismiss() } }.keyboardShortcut(.cancelAction)
                Button(L10n.tr("生成建议")) { editor.generate(state:state,instruction:instruction,autoCrop:autoCrop) }.disabled(editor.busy || state.source == nil || state.previewing || state.syncRunning || instruction.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                Button(L10n.tr("应用调整")) {
                    state.parameterEdits.finishCurrent()
                    guard let candidate = editor.candidate, state.current?.id == editor.photoID, state.params == editor.base, !state.syncRunning else { editor.candidate = nil; editor.message = "照片或参数已变化，请重新生成建议。"; return }
                    if state.applyAICandidate(candidate, statusMessage: "已应用 AI 修图，可撤销") { dismiss() }
                }.buttonStyle(WorkspaceButtonStyle(prominent:true)).keyboardShortcut(.defaultAction).disabled(editor.busy || editor.comparing || editor.candidate == state.params || editor.candidate == nil || state.current?.id != editor.photoID || state.params != editor.base || state.syncRunning)
            }
        }.padding(22).frame(width:720)
            .onChange(of: editor.live) { _, value in
                state.previewParamsLive(editor.photoID == state.current?.id && editor.base == state.params ? value : nil)
            }
            .onChange(of: state.current?.id) { _, _ in editor.reset() }
            .onChange(of: state.params) { _, _ in editor.reset() }
            .onDisappear { editor.cancel(); state.previewParamsLive(nil) }
    }
    private func image(_ cg: CGImage?,title: String) -> some View {
        VStack(alignment:.leading,spacing:6) {
            Text(L10n.tr(title)).font(.caption).foregroundStyle(.secondary)
            ZStack {
                RoundedRectangle(cornerRadius:10, style: .continuous).fill(WorkspaceTokens.canvasColor)
                if let cg { Image(decorative:cg,scale:1).resizable().scaledToFit().padding(4) }
                else { Image(systemName:"photo").font(.largeTitle).foregroundStyle(.tertiary) }
            }.frame(height:235).clipShape(RoundedRectangle(cornerRadius:10))
        }.frame(maxWidth:.infinity)
    }
    private func chooseEnvironment() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        panel.message = L10n.tr("选择包含 model 和 .venv 的模型环境文件夹")
        panel.begin { response in
            let picked = (response == .OK) ? panel.url : nil
            Task { @MainActor in
                guard let url = picked else { return }
                guard FileManager.default.fileExists(atPath:url.appendingPathComponent(".venv/bin/python").path), FileManager.default.fileExists(atPath:url.appendingPathComponent("model/config.json").path) else { editor.message = "该文件夹缺少模型或启动脚本。"; return }
                UserDefaults.standard.set(url.path,forKey:"photoAIEnvironment")
                PhotoAIService.shared.stopServer()
                installer.refreshStatus()
                editor.message = "本地模型环境已更新。"
            }
        }
    }
}
