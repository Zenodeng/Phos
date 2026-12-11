import AppKit
import CryptoKit
import Foundation

/// 一次版本检查的结果，对应官网根目录的 `update.json`。
struct UpdateInfo: Decodable, Sendable, Equatable {
    /// 线上最新版本号，例如 "5.0.1"
    let version: String
    /// 官网上的下载页，作为手动兜底
    let page: String?
    /// 安装包直链（支持 .dmg 或 .zip），用于应用内直接下载并替换
    let url: String?
    let notes: String?
    let released: String?
    let minOS: String?
    let sha256: String?
}

enum AppUpdatePhase: Equatable, Sendable {
    case idle
    case checking
    case downloading(progress: Double, receivedBytes: Int64, expectedBytes: Int64)
    case verifying
    case installing
    case relaunching
    case failed(String)

    var isBusy: Bool {
        switch self {
        case .checking, .downloading, .verifying, .installing, .relaunching:
            return true
        case .idle, .failed:
            return false
        }
    }
}

enum AppUpdateError: LocalizedError {
    case missingDownloadURL
    case httpFailed(Int)
    case downloadFailed(String)
    case sha256Mismatch
    case extractionFailed(String)
    case missingAppBundle
    case invalidBundle(String)
    case minOSNotMet(String)
    case signatureInvalid(String)
    case notWritable(String)
    case replaceFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingDownloadURL:
            return "未提供安装包下载地址，请前往网页手动下载。"
        case .httpFailed(let code):
            return "下载服务器返回异常状态码（HTTP \(code)）。"
        case .downloadFailed(let reason):
            return "安装包下载失败：\(reason)"
        case .sha256Mismatch:
            return "安装包校验和（SHA-256）不匹配，已终止替换以保护应用安全。"
        case .extractionFailed(let reason):
            return "安装包解包失败：\(reason)"
        case .missingAppBundle:
            return "安装包内未找到有效的 Phos.app。"
        case .invalidBundle(let reason):
            return "安装包完整性校验未通过：\(reason)"
        case .minOSNotMet(let req):
            return "新版本需要 macOS \(req) 或更高版本，当前系统暂不支持。"
        case .signatureInvalid(let reason):
            return "新版本代码签名验证失败：\(reason)"
        case .notWritable(let reason):
            return reason
        case .replaceFailed(let reason):
            return "应用替换失败（已自动回滚旧版本）：\(reason)"
        }
    }
}

/// 版本更新检查。
///
/// 这是 Phos **唯一的联网行为**：启动时向官网取一次 `update.json`，只为了比较版本号。
/// 请求里不带任何用户标识、不做统计、不发送本机信息。想关掉：
///
///     defaults write com.zeno.phos updateCheckDisabled -bool true
enum UpdateChecker {
    static let manifests = [
        "https://zenodeng.com/update.json",
        "https://zenophos.dpdns.org/update.json",
        "https://zenodeng.github.io/Phos/update.json"
    ]

    static let disabledKey = "updateCheckDisabled"

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    static var isDisabled: Bool { UserDefaults.standard.bool(forKey: disabledKey) }

    /// 有更新时返回新版本信息；已是最新、被关掉、或网络不通都返回 nil（静默失败）。
    static func check() async -> UpdateInfo? {
        guard !isDisabled else { return nil }
        for address in manifests {
            let stamped = "\(address)?t=\(Int(Date().timeIntervalSince1970))"
            guard let url = URL(string: stamped),
                  let info = try? await fetch(url) else { continue }
            return compare(info.version, currentVersion) > 0 ? info : nil
        }
        return nil
    }

    private static func fetch(_ url: URL) async throws -> UpdateInfo {
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue("Phos/\(currentVersion) (macOS)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(UpdateInfo.self, from: data)
    }

    static func meetsMinOS(_ minOS: String?, currentOS: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> Bool {
        guard let raw = minOS?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return true
        }
        let current = "\(currentOS.majorVersion).\(currentOS.minorVersion).\(currentOS.patchVersion)"
        return compare(current, raw) >= 0
    }

    /// 逐段按数字比较，保证 3.10.0 > 3.9.0 —— 直接比字符串会得出相反结论。
    static func compare(_ lhs: String, _ rhs: String) -> Int {
        let a = lhs.split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        let b = rhs.split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x > y ? 1 : -1 }
        }
        return 0
    }
}

/// 应用内更新下载、校验、解包（支持 DMG / ZIP）、原子替换并重启。
enum AppUpdateInstaller {
    private static var defaultBackupRoot: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport.appendingPathComponent("Phos/UpdateBackups", isDirectory: true)
    }

    static func validateInstallDestination(_ destination: URL) throws {
        guard destination.pathExtension == "app" else {
            throw AppUpdateError.notWritable("当前并非 .app 应用包运行环境，请使用「网页下载」手动替换。")
        }
        let stdPath = destination.standardizedFileURL.path
        if stdPath.contains("/AppTranslocation/") {
            throw AppUpdateError.notWritable("当前应用正处于系统临时随机路径（App Translocation），请将其拖入「应用程序」目录后再使用自动更新。")
        }
        if let rv = try? destination.resourceValues(forKeys: [.isSymbolicLinkKey]), rv.isSymbolicLink == true {
            throw AppUpdateError.notWritable("应用安装路径为符号链接，暂不支持自动替换，请点「网页下载」手动安装。")
        }
        let parent = destination.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parent.path) else {
            throw AppUpdateError.notWritable("对「\(parent.path)」没有写入权限，请点击「网页下载」手动安装更新。")
        }
    }

    static func downloadAndReplace(
        info: UpdateInfo,
        destination: URL = Bundle.main.bundleURL,
        backupRoot: URL? = nil,
        onPhase: @escaping @Sendable (AppUpdatePhase) -> Void
    ) async throws {
        guard let rawURL = info.url?.trimmingCharacters(in: .whitespacesAndNewlines),
              let archiveURL = URL(string: rawURL) else {
            throw AppUpdateError.missingDownloadURL
        }
        try validateInstallDestination(destination)

        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("phos-app-update-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        let archiveExt = archiveURL.pathExtension.isEmpty ? "dmg" : archiveURL.pathExtension.lowercased()
        let downloadedFile = workDir.appendingPathComponent("Phos-update.\(archiveExt)")

        onPhase(.downloading(progress: 0, receivedBytes: 0, expectedBytes: -1))
        try await downloadArchive(from: archiveURL, to: downloadedFile) { written, expected in
            let progress = expected > 0 ? min(1, max(0, Double(written) / Double(expected))) : -1
            onPhase(.downloading(progress: progress, receivedBytes: written, expectedBytes: expected))
        }

        try Task.checkCancellation()
        onPhase(.verifying)

        if let expectedSHA = info.sha256?.trimmingCharacters(in: .whitespacesAndNewlines), !expectedSHA.isEmpty {
            try verifySHA256(of: downloadedFile, expectedHex: expectedSHA)
        }

        let extractDir = workDir.appendingPathComponent("extracted", isDirectory: true)
        let candidateApp = try extractAppBundle(from: downloadedFile, into: extractDir)
        try verifyCandidateBundle(at: candidateApp, minOS: info.minOS)

        try Task.checkCancellation()
        onPhase(.installing)

        _ = try replaceInstalledBundle(
            candidate: candidateApp,
            destination: destination,
            backupRoot: backupRoot ?? defaultBackupRoot
        )

        onPhase(.relaunching)
    }

    static func verifySHA256(of fileURL: URL, expectedHex: String) throws {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        let actual = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        let wanted = expectedHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard actual == wanted else {
            throw AppUpdateError.sha256Mismatch
        }
    }

    static func extractAppBundle(from archiveURL: URL, into extractDir: URL) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)

        let isZip = isZipArchive(at: archiveURL)
        if isZip {
            let res = try runProcess("/usr/bin/ditto", ["-x", "-k", archiveURL.path, extractDir.path])
            guard res.status == 0 else {
                let err = String(data: res.stderr, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                throw AppUpdateError.extractionFailed(err.isEmpty ? "ditto 解压返回错误码 \(res.status)" : err)
            }
            if let found = findPhosApp(in: extractDir) {
                return found
            }
            throw AppUpdateError.missingAppBundle
        }

        // .dmg 静默挂载
        let attachRes = try runProcess("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noverify", "-plist", archiveURL.path])
        guard attachRes.status == 0 else {
            let err = String(data: attachRes.stderr, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw AppUpdateError.extractionFailed(err.isEmpty ? "无法挂载 DMG 镜像（错误码 \(attachRes.status)）" : err)
        }
        guard let plist = try? PropertyListSerialization.propertyList(from: attachRes.stdout, options: [], format: nil) as? [String: Any],
              let entities = plist["system-entities"] as? [[String: Any]] else {
            throw AppUpdateError.extractionFailed("无法解析 DMG 挂载点信息")
        }
        let mountPoints = entities.compactMap { $0["mount-point"] as? String }.filter { !$0.isEmpty }
        guard !mountPoints.isEmpty else {
            throw AppUpdateError.extractionFailed("DMG 镜像未挂载出可读卷")
        }
        defer {
            for mp in mountPoints {
                _ = try? runProcess("/usr/bin/hdiutil", ["detach", "-force", mp])
            }
        }

        var sourceApp: URL?
        for mp in mountPoints {
            if let found = findPhosApp(in: URL(fileURLWithPath: mp, isDirectory: true)) {
                sourceApp = found
                break
            }
        }
        guard let sourceApp else {
            throw AppUpdateError.missingAppBundle
        }

        let copiedApp = extractDir.appendingPathComponent("Phos.app", isDirectory: true)
        let copyRes = try runProcess("/usr/bin/ditto", [sourceApp.path, copiedApp.path])
        guard copyRes.status == 0 else {
            let err = String(data: copyRes.stderr, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw AppUpdateError.extractionFailed(err.isEmpty ? "从 DMG 复制应用包失败" : err)
        }
        return copiedApp
    }

    static func verifyCandidateBundle(at bundleURL: URL, minOS: String?) throws {
        let fm = FileManager.default
        let plistURL = bundleURL.appendingPathComponent("Contents/Info.plist")
        guard let plistData = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any] else {
            throw AppUpdateError.invalidBundle("缺少 Info.plist")
        }

        let bundleID = plist["CFBundleIdentifier"] as? String
        let isQABuild = (plist["PhosQABuild"] as? Bool) == true
        guard bundleID == "com.zeno.phos", !isQABuild else {
            throw AppUpdateError.invalidBundle("仅支持替换正式版 com.zeno.phos 应用包")
        }

        let bundleMinOS = plist["LSMinimumSystemVersion"] as? String
        let effectiveMinOS = [minOS, bundleMinOS]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .max(by: { UpdateChecker.compare($0, $1) < 0 })
        if !UpdateChecker.meetsMinOS(effectiveMinOS), let req = effectiveMinOS {
            throw AppUpdateError.minOSNotMet(req)
        }

        guard let execName = plist["CFBundleExecutable"] as? String, !execName.isEmpty else {
            throw AppUpdateError.invalidBundle("未声明主可执行文件")
        }
        let execURL = bundleURL.appendingPathComponent("Contents/MacOS/\(execName)")
        guard fm.isExecutableFile(atPath: execURL.path) else {
            throw AppUpdateError.invalidBundle("主可执行文件不存在或不可执行")
        }

        let signRes = try runProcess("/usr/bin/codesign", ["--verify", "--deep", "--strict", bundleURL.path])
        guard signRes.status == 0 else {
            let err = String(data: signRes.stderr, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw AppUpdateError.signatureInvalid(err.isEmpty ? "codesign 验证未通过（错误码 \(signRes.status)）" : err)
        }
    }

    @discardableResult
    static func replaceInstalledBundle(candidate: URL, destination: URL, backupRoot: URL) throws -> URL? {
        try validateInstallDestination(destination)

        let fm = FileManager.default
        let parent = destination.deletingLastPathComponent()
        let token = UUID().uuidString
        let stage = parent.appendingPathComponent(".Phos-update-stage-\(token).app", isDirectory: true)
        let previous = parent.appendingPathComponent(".Phos-update-prev-\(token).app", isDirectory: true)
        defer { try? fm.removeItem(at: stage) }

        let copyRes = try runProcess("/usr/bin/ditto", [candidate.path, stage.path])
        guard copyRes.status == 0 else {
            let err = String(data: copyRes.stderr, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw AppUpdateError.replaceFailed(err.isEmpty ? "暂存新版本失败" : err)
        }
        _ = try? runProcess("/usr/bin/xattr", ["-dr", "com.apple.quarantine", stage.path])

        let stageSign = try runProcess("/usr/bin/codesign", ["--verify", "--deep", "--strict", stage.path])
        guard stageSign.status == 0 else {
            throw AppUpdateError.signatureInvalid("暂存副本签名验证失败")
        }

        var backupZipURL: URL?
        var movedOldAside = false
        if fm.fileExists(atPath: destination.path) {
            try fm.createDirectory(at: backupRoot, withIntermediateDirectories: true)
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            let zipURL = backupRoot.appendingPathComponent("Phos-update-\(formatter.string(from: Date()))-\(token.prefix(6)).zip")
            let zipRes = try runProcess("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", destination.path, zipURL.path])
            if zipRes.status == 0 {
                backupZipURL = zipURL
                pruneOldBackups(in: backupRoot, keepLatest: 2)
            }
            try fm.moveItem(at: destination, to: previous)
            movedOldAside = true
        }

        do {
            try fm.moveItem(at: stage, to: destination)
        } catch {
            if fm.fileExists(atPath: destination.path) {
                try? fm.removeItem(at: destination)
            }
            if movedOldAside && fm.fileExists(atPath: previous.path) {
                try? fm.moveItem(at: previous, to: destination)
            }
            throw AppUpdateError.replaceFailed(error.localizedDescription)
        }

        if movedOldAside && fm.fileExists(atPath: previous.path) {
            try? fm.removeItem(at: previous)
        }
        try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: destination.path)

        let lsregisterPath = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
        if fm.isExecutableFile(atPath: lsregisterPath) {
            let destPath = destination.path
            Task.detached(priority: .background) {
                _ = try? runProcess(lsregisterPath, ["-f", destPath])
            }
        }
        return backupZipURL
    }

    @MainActor
    static func scheduleRelaunchAndTerminate(appURL: URL = Bundle.main.bundleURL) {
        let pid = ProcessInfo.processInfo.processIdentifier
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = [
            "-c",
            "pid=\"$1\"; app=\"$2\"; while kill -0 \"$pid\" 2>/dev/null; do sleep 0.15; done; /usr/bin/open -n \"$app\"",
            "_",
            "\(pid)",
            appURL.path
        ]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
        NSApp.terminate(nil)
    }

    private static func downloadArchive(
        from url: URL,
        to destination: URL,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws {
        let downloader = AppUpdateDownloader(url: url, destination: destination, onProgress: onProgress)
        try await withTaskCancellationHandler {
            try await downloader.run()
        } onCancel: {
            downloader.cancel()
        }
    }

    private static func isZipArchive(at url: URL) -> Bool {
        if url.pathExtension.lowercased() == "zip" { return true }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 4), head.count == 4 else { return false }
        return head[0] == 0x50 && head[1] == 0x4B && head[2] == 0x03 && head[3] == 0x04
    }

    private static func findPhosApp(in directory: URL) -> URL? {
        let direct = directory.appendingPathComponent("Phos.app", isDirectory: true)
        if FileManager.default.fileExists(atPath: direct.appendingPathComponent("Contents/Info.plist").path) {
            return direct
        }
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        for item in items {
            if item.pathExtension == "app",
               let data = try? Data(contentsOf: item.appendingPathComponent("Contents/Info.plist")),
               let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
               (plist["CFBundleIdentifier"] as? String) == "com.zeno.phos" {
                return item
            }
        }
        return nil
    }

    private static func pruneOldBackups(in backupRoot: URL, keepLatest: Int) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: backupRoot,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let zips = files
            .filter { $0.pathExtension.lowercased() == "zip" && $0.lastPathComponent.hasPrefix("Phos-update-") }
            .sorted {
                let d0 = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let d1 = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return d0 > d1
            }
        guard zips.count > keepLatest else { return }
        for old in zips.dropFirst(keepLatest) {
            try? fm.removeItem(at: old)
        }
    }

    private static func runProcess(_ launchPath: String, _ arguments: [String]) throws -> (status: Int32, stdout: Data, stderr: Data) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: launchPath)
        proc.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        return (proc.terminationStatus, outData, errData)
    }
}

private final class AppUpdateDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let url: URL
    private let destination: URL
    private let onProgress: @Sendable (Int64, Int64) -> Void
    private let lock = NSLock()
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var continuation: CheckedContinuation<Void, Error>?
    private var settled = false
    private var cancelled = false

    init(url: URL, destination: URL, onProgress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.url = url
        self.destination = destination
        self.onProgress = onProgress
    }

    func run() async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            lock.lock()
            if cancelled {
                lock.unlock()
                cont.resume(throwing: CancellationError())
                return
            }
            self.continuation = cont
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 30
            cfg.timeoutIntervalForResource = 600
            let sess = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
            var req = URLRequest(url: url)
            req.cachePolicy = .reloadIgnoringLocalCacheData
            req.setValue("Phos/\(UpdateChecker.currentVersion) (macOS)", forHTTPHeaderField: "User-Agent")
            let dlTask = sess.downloadTask(with: req)
            self.session = sess
            self.task = dlTask
            lock.unlock()
            dlTask.resume()
        }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let dlTask = task
        let sess = session
        let cont = settled ? nil : continuation
        settled = true
        continuation = nil
        task = nil
        session = nil
        lock.unlock()

        dlTask?.cancel()
        sess?.invalidateAndCancel()
        cont?.resume(throwing: CancellationError())
    }

    private func finish(with error: Error?) {
        lock.lock()
        let sess = session
        let cont = settled ? nil : continuation
        settled = true
        continuation = nil
        task = nil
        session = nil
        lock.unlock()

        sess?.finishTasksAndInvalidate()
        if let error {
            cont?.resume(throwing: error)
        } else {
            cont?.resume()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        onProgress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            finish(with: AppUpdateError.httpFailed(http.statusCode))
            return
        }
        do {
            let fm = FileManager.default
            if fm.fileExists(atPath: destination.path) {
                try fm.removeItem(at: destination)
            }
            try fm.moveItem(at: location, to: destination)
            finish(with: nil)
        } catch {
            finish(with: AppUpdateError.downloadFailed(error.localizedDescription))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            let nsErr = error as NSError
            if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
                finish(with: CancellationError())
            } else {
                finish(with: AppUpdateError.downloadFailed(error.localizedDescription))
            }
        }
    }
}
