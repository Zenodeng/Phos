import Foundation
import CryptoKit

enum AIModelSlot: String, CaseIterable, Identifiable, Sendable {
    case aestheticBase
    case lama
    case sky
    case depth
    case denoise
    case superRes
    case semanticSearch
    case faceEmbedding
    case foregroundMatting

    var id: String { rawValue }

    var isBundled: Bool { self == .aestheticBase }

    var title: String {
        switch self {
        case .aestheticBase: return "AI 审美初修底座"
        case .lama: return "LaMa 内容感知消除"
        case .sky: return "Core ML 天空分割"
        case .depth: return "DepthAnythingV2 景深"
        case .denoise: return "AI RAW 神经降噪"
        case .superRes: return "AI 2x 超分辨率"
        case .semanticSearch: return "双语语义搜图 (Chinese-CLIP)"
        case .faceEmbedding: return "专用人脸识别 (VGGFace2)"
        case .foregroundMatting: return "发丝级前景抠图 (IS-Net)"
        }
    }

    var fileName: String {
        switch self {
        case .aestheticBase: return "AestheticBase.mlmodelc"
        case .lama: return "LaMa.mlmodelc"
        case .sky: return "SkySegmentation.mlmodelc"
        case .depth: return "DepthAnythingV2.mlmodelc"
        case .denoise: return "Denoise.mlmodelc"
        case .superRes: return "SuperRes.mlmodelc"
        case .semanticSearch: return "CLIPImage.mlmodelc"
        case .faceEmbedding: return "FaceEmbedding.mlmodelc"
        case .foregroundMatting: return "ForegroundMatting.mlmodelc"
        }
    }

    var supportsRemoteDownload: Bool {
        switch self {
        case .lama, .sky, .depth, .denoise, .superRes:
            return true
        case .aestheticBase, .semanticSearch, .faceEmbedding, .foregroundMatting:
            return false
        }
    }

    var fallbackDescription: String {
        switch self {
        case .aestheticBase: return "随应用提供，可离线初修。支持替换为自己的 AestheticBase 模型。"
        case .lama: return "未安装时自动使用内置 4 层 PatchMatch 消除"
        case .sky: return "未安装时自动使用地平线+梯度阻断零模型分割"
        case .depth: return "未安装时自动使用 Vision 显著性+人物混合单目深度"
        case .denoise: return "未安装时使用 Metal 线性 YCoCg 保边 RAW 降噪"
        case .superRes: return "未安装时使用 Lanczos 2x + Metal 结构张量锐化"
        case .semanticSearch: return "支持中英自由描述语义搜图；未安装时使用 Vision 概念词典与 OCR 检索"
        case .faceEmbedding: return "512 维对齐人脸聚类；未安装时使用 Vision 通用特征回退"
        case .foregroundMatting: return "精细软边缘前景抠图；未安装时自动使用 Vision 前景与显著性分割"
        }
    }

    var scriptResourceName: String {
        switch self {
        case .aestheticBase, .semanticSearch, .faceEmbedding, .foregroundMatting: return ""
        case .lama: return "install_lama_model"
        case .sky: return "install_sky_model"
        case .depth: return "install_depth_model"
        case .denoise: return "install_denoise_model"
        case .superRes: return "install_superres_model"
        }
    }

    var installScriptCommand: String? {
        installScriptCommand(preferMirror: AIModelHub.defaultUseChinaMirror)
    }

    func installScriptCommand(preferMirror: Bool) -> String? {
        guard supportsRemoteDownload, !scriptResourceName.isEmpty else { return nil }
        let base: String
        if let bundled = Bundle.main.url(forResource: scriptResourceName, withExtension: "sh", subdirectory: "Scripts") {
            let escaped = bundled.path.replacingOccurrences(of: "\"", with: "\\\"")
            base = "bash \"\(escaped)\""
        } else {
            base = "bash Scripts/\(scriptResourceName).sh"
        }
        return preferMirror ? "\(base) --mirror" : base
    }
}

struct AIModelSlotStatus: Identifiable {
    var slot: AIModelSlot
    var installed: Bool
    var sizeText: String?
    var modelPath: String
    var id: String { slot.rawValue }
}

private enum AIModelDownloadSpec {
    case packageFiles(
        repoPrefix: String,
        packageName: String,
        srcPackage: String,
        licenseSubpath: String?,
        manifestSHA: String,
        modelSHA: String,
        weightsSHA: String
    )
    case zipArchive(
        repoSubpath: String,
        zipName: String,
        zipSHA: String
    )

    static func spec(for slot: AIModelSlot) -> AIModelDownloadSpec? {
        switch slot {
        case .aestheticBase, .semanticSearch, .faceEmbedding, .foregroundMatting:
            return nil
        case .lama:
            return .packageFiles(
                repoPrefix: "heypatkay/solume-big-lama-coreml/resolve/main",
                packageName: "LaMa.mlpackage",
                srcPackage: "lama/LaMa512.mlpackage",
                licenseSubpath: "LICENSE",
                manifestSHA: "a2576a37183e5a04265456092e18271e165564bd2e6578f6091e404236f3069b",
                modelSHA: "a50e4ed35d3588892615046a111d274451ee83d29e854175fc91acc1361ffdd1",
                weightsSHA: "4db509018e12aec710ab28d8ac1a88812665decf7511e538666590db3e5c88fb"
            )
        case .sky:
            return .packageFiles(
                repoPrefix: "melmass/skyseg-coreml/resolve/main",
                packageName: "SkySegmentation.mlpackage",
                srcPackage: "SkySegmentation.mlpackage",
                licenseSubpath: nil,
                manifestSHA: "5e052e2066110f56df5ba9bad1994bd70a29f9ba8e5f5be9139dd37092a1e6a0",
                modelSHA: "e7bdf3db8311bcbf234cb5f8588ca35eb56960ceb74b3800f992d548df23e459",
                weightsSHA: "432cc9d7de9c19b9c9ba8309af3f120cfa9df5d273263a6269233cc61f60c869"
            )
        case .depth:
            return .packageFiles(
                repoPrefix: "apple/coreml-depth-anything-v2-small/resolve/main",
                packageName: "DepthAnythingV2.mlpackage",
                srcPackage: "DepthAnythingV2SmallF16.mlpackage",
                licenseSubpath: nil,
                manifestSHA: "2883ae290c48fe916dc5ececac03a7d847fa277165a49ef5652fa1d2b9cb55f7",
                modelSHA: "44ac97a3efcfd52113183fb2862ff59cd0368e9ec2e30a90a54980dd11407042",
                weightsSHA: "fa60d9b6a155734f59029ebb882fd54e549bfaee3539c1a9cbd2cbbab64a0fed"
            )
        case .denoise:
            return .zipArchive(
                repoSubpath: "markhamilton/scunet-coreml/resolve/main/SCUNet.mlpackage.zip",
                zipName: "SCUNet.mlpackage.zip",
                zipSHA: "f60c1b9e2e1e52a08876f7e6acb4848c52373d564531a30c12573b4e73ff24bf"
            )
        case .superRes:
            return .zipArchive(
                repoSubpath: "marshiyar/RealESRGAN_x2_CoreML/resolve/main/RealESRGAN_x2plus.mlpackage.zip",
                zipName: "RealESRGAN_x2plus.mlpackage.zip",
                zipSHA: "7fac2574b323b2610d1ee8a606b22cc43b7c349cc89ddce95d1b21fea49ee51f"
            )
        }
    }
}

private final class ModelDownloadSession: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?
    private var activeTask: URLSessionDownloadTask?
    private let destinationURL: URL
    private let onProgress: @Sendable (Int64, Int64) -> Void
    private var lastReportedPct = -1

    init(destinationURL: URL, onProgress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.destinationURL = destinationURL
        self.onProgress = onProgress
    }

    func download(url: URL) async throws -> URL {
        try Task.checkCancellation()
        let cfg = URLSessionConfiguration.ephemeral
        #if PHOS_APP_TESTING
        if let protocolClass = await AIModelHub.testDownloadProtocol { cfg.protocolClasses = [protocolClass] }
        #endif
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 600
        cfg.waitsForConnectivity = false
        let session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                lock.lock()
                self.continuation = cont
                let task = session.downloadTask(with: url)
                self.activeTask = task
                lock.unlock()
                if Task.isCancelled { task.cancel() } else { task.resume() }
            }
        } onCancel: {
            lock.lock()
            let task = activeTask
            lock.unlock()
            task?.cancel()
        }
    }

    private func complete(with result: Result<URL, Error>) {
        lock.lock()
        let cont = continuation
        continuation = nil
        activeTask = nil
        lock.unlock()
        cont?.resume(with: result)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        let pct = totalBytesExpectedToWrite > 0
            ? Int((Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) * 100.0).rounded())
            : -1
        lock.lock()
        let shouldReport = pct < 0 || pct != lastReportedPct
        if pct >= 0 { lastReportedPct = pct }
        lock.unlock()
        if shouldReport {
            onProgress(totalBytesWritten, totalBytesExpectedToWrite)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            complete(with: .failure(NSError(
                domain: "Phos.AIModelHub",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"]
            )))
            return
        }
        do {
            let fm = FileManager.default
            if fm.fileExists(atPath: destinationURL.path) {
                try fm.removeItem(at: destinationURL)
            }
            try fm.moveItem(at: location, to: destinationURL)
            complete(with: .success(destinationURL))
        } catch {
            complete(with: .failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            complete(with: .failure(error))
        }
    }
}

/// 统一管理 P2/P3 端侧 Core ML 模型槽位的安装、下载校验、状态查询与移除。
final class AIModelHub: @unchecked Sendable {
    static let shared = AIModelHub()
    #if PHOS_APP_TESTING
    @MainActor static var testDownloadProtocol: URLProtocol.Type?
    #endif

    static var defaultUseChinaMirror: Bool {
        if Locale.current.region?.identifier == "CN" { return true }
        if TimeZone.current.identifier == "Asia/Shanghai" || TimeZone.current.identifier == "Asia/Chongqing" { return true }
        if let first = Locale.preferredLanguages.first, first.hasPrefix("zh-Hans") { return true }
        return false
    }

    var slots: [AIModelSlotStatus] {
        AIModelSlot.allCases.map { status(for: $0) }
    }

    var installedCount: Int {
        AIModelSlot.allCases.filter { isInstalled($0) }.count
    }

    func isInstalled(_ slot: AIModelSlot) -> Bool {
        switch slot {
        case .aestheticBase: return NeuralAestheticEngine.shared.isModelInstalled
        case .lama: return CoreMLInpaintingEngine.shared.isModelInstalled
        case .sky: return CoreMLSkyEngine.shared.isModelInstalled
        case .depth: return CoreMLDepthEngine.shared.isModelInstalled
        case .denoise: return CoreMLDenoiseEngine.shared.isModelInstalled
        case .superRes: return CoreMLSuperResEngine.shared.isModelInstalled
        case .semanticSearch: return SemanticSearchEngine.isCLIPInstalled
        case .faceEmbedding: return CoreMLFaceEmbeddingEngine.shared.isModelInstalled
        case .foregroundMatting: return CoreMLForegroundEngine.shared.isModelInstalled
        }
    }

    func status(for slot: AIModelSlot) -> AIModelSlotStatus {
        let url: URL
        let installed: Bool
        var sizeText: String? = nil
        switch slot {
        case .aestheticBase:
            url = NeuralAestheticEngine.shared.activeModelURL ?? NeuralAestheticEngine.shared.installedModelURL
            installed = NeuralAestheticEngine.shared.isModelInstalled
            if installed, let sz = NeuralAestheticEngine.shared.modelSizeDescription {
                if NeuralAestheticEngine.shared.usingBundledFallback {
                    sizeText = L10n.tr("本地模型不可用，已使用内置模型")
                } else {
                    sizeText = NeuralAestheticEngine.shared.isBundledModel ? sz + " · " + L10n.tr("内置") : sz
                }
            }
        case .lama:
            url = CoreMLInpaintingEngine.compiledLaMaURL
            installed = CoreMLInpaintingEngine.shared.isModelInstalled
            sizeText = CoreMLInpaintingEngine.shared.modelSummary ?? (installed ? folderSize(url) : nil)
        case .sky:
            url = CoreMLSkyEngine.shared.modelURL
            installed = CoreMLSkyEngine.shared.isModelInstalled
            if installed { sizeText = folderSize(url) }
        case .depth:
            url = CoreMLDepthEngine.shared.modelURL
            installed = CoreMLDepthEngine.shared.isModelInstalled
            sizeText = CoreMLDepthEngine.shared.modelSizeDescription
        case .denoise:
            url = CoreMLDenoiseEngine.shared.modelURL
            installed = CoreMLDenoiseEngine.shared.isModelInstalled
            sizeText = CoreMLDenoiseEngine.shared.modelSizeDescription
        case .superRes:
            url = CoreMLSuperResEngine.shared.modelURL
            installed = CoreMLSuperResEngine.shared.isModelInstalled
            sizeText = CoreMLSuperResEngine.shared.modelSizeDescription
        case .semanticSearch:
            url = SemanticSearchEngine.clipImageURL
            installed = SemanticSearchEngine.isCLIPInstalled
            sizeText = CoreMLSemanticSearchEngine.shared.modelSizeDescription
        case .faceEmbedding:
            url = CoreMLFaceEmbeddingEngine.shared.modelURL
            installed = CoreMLFaceEmbeddingEngine.shared.isModelInstalled
            sizeText = CoreMLFaceEmbeddingEngine.shared.modelSizeDescription
        case .foregroundMatting:
            url = CoreMLForegroundEngine.shared.modelURL
            installed = CoreMLForegroundEngine.shared.isModelInstalled
            sizeText = CoreMLForegroundEngine.shared.modelSizeDescription
        }
        return AIModelSlotStatus(slot: slot, installed: installed, sizeText: sizeText, modelPath: url.path)
    }

    func install(slot: AIModelSlot, from sourceURL: URL) throws {
        switch slot {
        case .aestheticBase: try NeuralAestheticEngine.shared.installModel(from: sourceURL)
        case .lama: _ = try CoreMLInpaintingEngine.shared.installModel(from: sourceURL)
        case .sky: try CoreMLSkyEngine.shared.installModel(from: sourceURL)
        case .depth: try CoreMLDepthEngine.shared.installModel(from: sourceURL)
        case .denoise: try CoreMLDenoiseEngine.shared.installModel(from: sourceURL)
        case .superRes: try CoreMLSuperResEngine.shared.installModel(from: sourceURL)
        case .semanticSearch: try CoreMLSemanticSearchEngine.shared.installModels(from: sourceURL)
        case .faceEmbedding: try CoreMLFaceEmbeddingEngine.shared.installModel(from: sourceURL)
        case .foregroundMatting: try CoreMLForegroundEngine.shared.installModel(from: sourceURL)
        }
    }

    func remove(slot: AIModelSlot) throws {
        switch slot {
        case .aestheticBase:
            guard NeuralAestheticEngine.shared.isUserInstalledModel else {
                throw NSError(domain: "Phos.AIModelHub", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: L10n.tr("内置模型随应用提供，无法单独移除。")])
            }
            try NeuralAestheticEngine.shared.removeModel()
        case .lama: try CoreMLInpaintingEngine.shared.removeModel()
        case .sky: try CoreMLSkyEngine.shared.removeModel()
        case .depth: try CoreMLDepthEngine.shared.removeModel()
        case .denoise: try CoreMLDenoiseEngine.shared.removeModel()
        case .superRes: try CoreMLSuperResEngine.shared.removeModel()
        case .semanticSearch: try CoreMLSemanticSearchEngine.shared.removeModels()
        case .faceEmbedding: try CoreMLFaceEmbeddingEngine.shared.removeModel()
        case .foregroundMatting: try CoreMLForegroundEngine.shared.removeModel()
        }
    }

    /// 直接从 Hugging Face / 国内镜像 (hf-mirror.com) 下载模型、校验 SHA-256 并在本地编译安装（无需 Xcode）。
    func downloadAndInstall(
        slot: AIModelSlot,
        preferChinaMirror: Bool = defaultUseChinaMirror,
        progress: @escaping @Sendable (String) -> Void
    ) async throws {
        let fm = FileManager.default
        let stageRoot = fm.temporaryDirectory.appendingPathComponent("phos-hub-\(slot.rawValue)-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stageRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stageRoot) }

        let endpoints = preferChinaMirror
            ? ["https://hf-mirror.com", "https://huggingface.co"]
            : ["https://huggingface.co", "https://hf-mirror.com"]
        var activeEndpoint: String?

        func fetchAndVerify(
            repoSubpath: String,
            destURL: URL,
            expectedSHA: String?,
            label: String,
            preferred: String?,
            allEndpoints: [String]
        ) async throws -> String {
            let localFM = FileManager.default
            let candidates: [String]
            if let preferred {
                candidates = [preferred] + allEndpoints.filter { $0 != preferred }
            } else {
                candidates = allEndpoints
            }
            var lastError: Error?
            for base in candidates {
                try Task.checkCancellation()
                let hostLabel = base.contains("hf-mirror") ? "hf-mirror.com" : "huggingface.co"
                guard let url = URL(string: "\(base)/\(repoSubpath)") else { continue }
                do {
                    progress("正在从 \(hostLabel) 下载 \(label)…")
                    let dl = ModelDownloadSession(destinationURL: destURL) { written, expected in
                        if expected > 0 {
                            let pct = min(100, max(0, Int((Double(written) / Double(expected) * 100.0).rounded())))
                            let wMB = String(format: "%.1f", Double(written) / 1_048_576.0)
                            let tMB = String(format: "%.1f", Double(expected) / 1_048_576.0)
                            progress("正在下载 \(label)（\(hostLabel)）：\(wMB)/\(tMB) MB (\(pct)%)")
                        } else {
                            let wMB = String(format: "%.1f", Double(written) / 1_048_576.0)
                            progress("正在下载 \(label)（\(hostLabel)）：\(wMB) MB")
                        }
                    }
                    _ = try await dl.download(url: url)
                    try Task.checkCancellation()
                    if let expectedSHA, !expectedSHA.isEmpty {
                        let actual = try sha256Hex(of: destURL)
                        guard actual == expectedSHA else {
                            try? localFM.removeItem(at: destURL)
                            throw NSError(
                                domain: "Phos.AIModelHub",
                                code: 1001,
                                userInfo: [NSLocalizedDescriptionKey: "\(label) SHA-256 校验失败"]
                            )
                        }
                    }
                    return base
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    try Task.checkCancellation()
                    try? localFM.removeItem(at: destURL)
                    lastError = error
                }
            }
            throw lastError ?? NSError(
                domain: "Phos.AIModelHub",
                code: 1002,
                userInfo: [NSLocalizedDescriptionKey: "下载失败：\(label)"]
            )
        }

        guard let spec = AIModelDownloadSpec.spec(for: slot) else {
            throw NSError(
                domain: "Phos.AIModelHub",
                code: 1004,
                userInfo: [NSLocalizedDescriptionKey: "请使用「从本地导入…」选择训练导出的 AestheticBase 模型包"]
            )
        }

        let pkgURL: URL
        switch spec {
        case let .packageFiles(repoPrefix, packageName, srcPackage, licenseSubpath, manifestSHA, modelSHA, weightsSHA):
            let pkgDir = stageRoot.appendingPathComponent(packageName, isDirectory: true)
            let weightsDir = pkgDir.appendingPathComponent("Data/com.apple.CoreML/weights", isDirectory: true)
            try fm.createDirectory(at: weightsDir, withIntermediateDirectories: true)

            if let licenseSubpath {
                let licTmp = stageRoot.appendingPathComponent("LICENSE.txt")
                if let used = try? await fetchAndVerify(
                    repoSubpath: "\(repoPrefix)/\(licenseSubpath)",
                    destURL: licTmp,
                    expectedSHA: nil,
                    label: "许可文件",
                    preferred: activeEndpoint,
                    allEndpoints: endpoints
                ) {
                    activeEndpoint = used
                }
                if fm.fileExists(atPath: licTmp.path) {
                    try? fm.createDirectory(at: CoreMLInpaintingEngine.modelsDirectory, withIntermediateDirectories: true)
                    let licDest = CoreMLInpaintingEngine.modelsDirectory.appendingPathComponent("LaMa-LICENSE.txt")
                    if fm.fileExists(atPath: licDest.path) { try? fm.removeItem(at: licDest) }
                    try? fm.copyItem(at: licTmp, to: licDest)
                }
            }

            activeEndpoint = try await fetchAndVerify(
                repoSubpath: "\(repoPrefix)/\(srcPackage)/Manifest.json",
                destURL: pkgDir.appendingPathComponent("Manifest.json"),
                expectedSHA: manifestSHA,
                label: "Manifest.json",
                preferred: activeEndpoint,
                allEndpoints: endpoints
            )
            activeEndpoint = try await fetchAndVerify(
                repoSubpath: "\(repoPrefix)/\(srcPackage)/Data/com.apple.CoreML/model.mlmodel",
                destURL: pkgDir.appendingPathComponent("Data/com.apple.CoreML/model.mlmodel"),
                expectedSHA: modelSHA,
                label: "model.mlmodel",
                preferred: activeEndpoint,
                allEndpoints: endpoints
            )
            activeEndpoint = try await fetchAndVerify(
                repoSubpath: "\(repoPrefix)/\(srcPackage)/Data/com.apple.CoreML/weights/weight.bin",
                destURL: weightsDir.appendingPathComponent("weight.bin"),
                expectedSHA: weightsSHA,
                label: "\(slot.fileName) 权重",
                preferred: activeEndpoint,
                allEndpoints: endpoints
            )
            pkgURL = pkgDir

        case let .zipArchive(repoSubpath, zipName, zipSHA):
            let zipURL = stageRoot.appendingPathComponent(zipName)
            activeEndpoint = try await fetchAndVerify(
                repoSubpath: repoSubpath,
                destURL: zipURL,
                expectedSHA: zipSHA,
                label: zipName,
                preferred: activeEndpoint,
                allEndpoints: endpoints
            )
            progress("SHA-256 校验通过，正在解压 \(zipName)…")
            let unzipDir = stageRoot.appendingPathComponent("unzip", isDirectory: true)
            try fm.createDirectory(at: unzipDir, withIntermediateDirectories: true)
            try await Task.detached(priority: .userInitiated) {
                try Self.extractZip(zipURL, to: unzipDir)
            }.value
            guard let foundPkg = Self.findMLPackage(in: unzipDir) else {
                throw NSError(
                    domain: "Phos.AIModelHub",
                    code: 1003,
                    userInfo: [NSLocalizedDescriptionKey: "解压后未找到 .mlpackage"]
                )
            }
            pkgURL = foundPkg
        }

        try Task.checkCancellation()
        progress("SHA-256 校验通过，正在本地编译安装 \(slot.fileName)…")
        try await Task.detached(priority: .userInitiated) {
            try self.install(slot: slot, from: pkgURL)
        }.value
    }

    /// 依次一键下载并安装所有尚未安装的端侧 Core ML 模型。
    func downloadAllMissing(
        preferChinaMirror: Bool = defaultUseChinaMirror,
        progress: @escaping @Sendable (String) -> Void
    ) async throws -> Int {
        let missing = AIModelSlot.allCases.filter { $0.supportsRemoteDownload && !isInstalled($0) }
        guard !missing.isEmpty else { return 0 }
        var installedNow = 0
        for (idx, slot) in missing.enumerated() {
            try Task.checkCancellation()
            let title = slot.title
            let stepPrefix = "[\(idx + 1)/\(missing.count)] \(title)："
            try await downloadAndInstall(slot: slot, preferChinaMirror: preferChinaMirror) { msg in
                progress(stepPrefix + msg)
            }
            installedNow += 1
        }
        return installedNow
    }

    private static func extractZip(_ zipURL: URL, to destDir: URL) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-xk", zipURL.path, destDir.path]
        let errPipe = Pipe()
        p.standardError = errPipe
        try p.run()
        // 先排空错误管道再 waitUntilExit，避免 stderr >64KB 时父子进程互锁死
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            let msg = String(data: errData, encoding: .utf8) ?? ""
            throw NSError(
                domain: "Phos.AIModelHub",
                code: Int(p.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "解压失败：\(msg.isEmpty ? "ditto exit \(p.terminationStatus)" : msg)"]
            )
        }
    }

    private static func findMLPackage(in root: URL) -> URL? {
        guard let en = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        for case let u as URL in en {
            if u.path.contains("__MACOSX") || u.lastPathComponent.hasPrefix("._") { continue }
            if u.pathExtension.lowercased() == "mlpackage" {
                return u
            }
        }
        return nil
    }

    private func sha256Hex(of fileURL: URL) throws -> String {
        let fh = try FileHandle(forReadingFrom: fileURL)
        defer { try? fh.close() }
        var hasher = SHA256()
        while true {
            try Task.checkCancellation()
            let chunk = try fh.read(upToCount: 4 * 1024 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func folderSize(_ url: URL) -> String? {
        guard let en = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else {
            return nil
        }
        var total: Int64 = 0
        for case let f as URL in en {
            if let sz = try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(sz)
            }
        }
        return String(format: "%.1f MB", max(0.1, Double(total) / (1024.0 * 1024.0)))
    }
}
