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
    /// 多源安装包直链列表（优先按顺序尝试，命中人机验证/异常/校验失败时自动切换下一条）
    let urls: [String]?
    let notes: String?
    let released: String?
    let minOS: String?
    let sha256: String?

    init(
        version: String,
        page: String? = nil,
        url: String? = nil,
        urls: [String]? = nil,
        notes: String? = nil,
        released: String? = nil,
        minOS: String? = nil,
        sha256: String? = nil
    ) {
        self.version = version
        self.page = page
        self.url = url
        self.urls = urls
        self.notes = notes
        self.released = released
        self.minOS = minOS
        self.sha256 = sha256
    }

    var hasValidDigest: Bool {
        guard let sha256 else { return false }
        return sha256.count == 64 && sha256.allSatisfy { $0.isASCII && $0.isHexDigit }
    }

    /// 合并 `urls` 与 `url`（`urls` 优先）并按顺序去重过滤无效地址。
    var downloadURLs: [URL] {
        var seen = Set<String>()
        var result: [URL] = []
        let rawCandidates = (urls ?? []) + (url.map { [$0] } ?? [])
        for raw in rawCandidates {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let parsed = URL(string: trimmed),
                  let scheme = parsed.scheme?.lowercased(),
                  scheme == "file" || (scheme == "https" && parsed.host != nil),
                  seen.insert(parsed.absoluteString).inserted else { continue }
            result.append(parsed)
        }
        return result
    }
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

    /// 下载、校验、替换期间阻止用户误关更新弹窗；进入重启阶段后立即放行关闭以便进程正常退出。
    var blocksSheetDismissal: Bool {
        switch self {
        case .checking, .downloading, .verifying, .installing:
            return true
        case .relaunching, .idle, .failed:
            return false
        }
    }
}

enum AppUpdateError: LocalizedError {
    case blocked(String)
    case missingDownloadURL
    case challengeBlocked(String)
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
        case .blocked(let reason): return reason
        case .missingDownloadURL:
            return "未提供安装包下载地址，请前往网页手动下载。"
        case .challengeBlocked(let detail):
            return "下载链路返回了网页验证或非安装包内容（\(detail)），请尝试点击「网页下载」手动安装。"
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
            return "应用替换失败：\(reason)"
        }
    }
}

/// 版本更新检查。
///
/// 比较官网与备用清单，避免缓存的旧版本遮住新版。
/// 请求里不带任何用户标识、不做统计、不发送本机信息。想关掉：
///
///     defaults write com.zeno.phos updateCheckDisabled -bool true
enum UpdateChecker {
    static let manifests = [
        "https://zenodeng.com/update.json",
        "https://zenodeng.github.io/Phos/update.json"
    ]

    static let disabledKey = "updateCheckDisabled"

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    static var isDisabled: Bool { UserDefaults.standard.bool(forKey: disabledKey) }

    enum Result: Equatable, Sendable {
        case available(UpdateInfo), current, disabled, unavailable, incompatible(String)
    }

    static func validVersion(_ value: String) -> Bool {
        let fields = value.split(separator: ".", omittingEmptySubsequences: false)
        return (1...3).contains(fields.count) && fields.allSatisfy {
            Int($0) != nil && $0.allSatisfy { $0.isASCII && $0.isNumber }
        }
    }

    static func resolve(_ releases: [UpdateInfo], installed: String) -> Result {
        let valid = releases.filter { info in
            validVersion(info.version) && info.minOS.map(validVersion) != false &&
            info.downloadURLs.contains { $0.scheme == "https" } &&
            !info.downloadURLs.contains(where: \.isFileURL) && info.hasValidDigest
        }
        guard let newest = valid.max(by: { compare($0.version, $1.version) < 0 }) else { return .unavailable }
        guard compare(newest.version, installed) > 0 else { return .current }
        guard valid.allSatisfy({ compare($0.version, newest.version) != 0 ||
            $0.sha256?.lowercased() == newest.sha256?.lowercased() }) else { return .unavailable }
        if let minimum = newest.minOS, !meetsMinOS(minimum) { return .incompatible(minimum) }
        return .available(newest)
    }

    static func check() async -> Result {
        guard !isDisabled else { return .disabled }
        let stamp = Int(Date().timeIntervalSince1970)
        return await withTaskGroup(of: UpdateInfo?.self) { group in
            for address in manifests {
                guard let url = URL(string: "\(address)?t=\(stamp)") else { continue }
                group.addTask { try? await fetch(url) }
            }
            var responses = [UpdateInfo]()
            for await response in group {
                if let response { responses.append(response) }
            }
            return resolve(responses, installed: currentVersion)
        }
    }

    private static func fetch(_ url: URL) async throws -> UpdateInfo {
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue("Phos/\(currentVersion) (macOS)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse,
              http.statusCode == 200, http.url?.scheme == "https",
              !isChallengeOrHTMLResponse(http, sampleData: data) else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(UpdateInfo.self, from: data)
    }

    static func isChallengeOrHTMLResponse(_ response: HTTPURLResponse, sampleData: Data? = nil) -> Bool {
        for (rawKey, rawValue) in response.allHeaderFields {
            let key = "\(rawKey)".lowercased()
            let value = "\(rawValue)".lowercased()
            if key == "cf-mitigated", value.contains("challenge") {
                return true
            }
            if key == "content-type", value.contains("text/html") || value.contains("application/xhtml") {
                return true
            }
        }
        if let sampleData, looksLikeHTMLPayload(sampleData) {
            return true
        }
        return false
    }

    static func looksLikeHTMLPayload(_ data: Data) -> Bool {
        let prefix = Data(data.prefix(512))
        guard !prefix.isEmpty else { return false }
        var text = String(decoding: prefix, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("\u{FEFF}") {
            text.removeFirst()
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let lower = text.lowercased()
        if lower.hasPrefix("<!doctype html") || lower.hasPrefix("<html") || lower.hasPrefix("<!--") {
            return true
        }
        let markers = [
            "just a moment",
            "cf-browser-verification",
            "challenge-platform",
            "attention required! | cloudflare"
        ]
        return markers.contains { lower.contains($0) }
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
        beforeInstall: @escaping @MainActor @Sendable () throws -> Void = {},
        onPhase: @escaping @Sendable (AppUpdatePhase) -> Void
    ) async throws {
        guard info.hasValidDigest else { throw AppUpdateError.sha256Mismatch }
        guard UpdateChecker.validVersion(info.version),
              UpdateChecker.compare(info.version, UpdateChecker.currentVersion) > 0 else {
            throw AppUpdateError.invalidBundle("更新版本必须高于当前版本。")
        }
        if let minimum = info.minOS, !UpdateChecker.meetsMinOS(minimum) {
            throw AppUpdateError.minOSNotMet(minimum)
        }
        let candidateURLs = info.downloadURLs.filter { !$0.isFileURL || destination != Bundle.main.bundleURL }
        guard !candidateURLs.isEmpty else {
            throw AppUpdateError.missingDownloadURL
        }
        try validateInstallDestination(destination)

        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("phos-app-update-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        let expectedSHA = info.sha256 ?? ""
        var downloadedArchive: URL?
        var lastError: Error = AppUpdateError.missingDownloadURL

        for (index, archiveURL) in candidateURLs.enumerated() {
            try Task.checkCancellation()
            let archiveExt = archiveURL.pathExtension.isEmpty ? "dmg" : archiveURL.pathExtension.lowercased()
            let candidateFile = workDir.appendingPathComponent("Phos-update-\(index).\(archiveExt)")
            onPhase(.downloading(progress: 0, receivedBytes: 0, expectedBytes: -1))
            do {
                try await downloadArchive(from: archiveURL, to: candidateFile) { written, expected in
                    let progress = expected > 0 ? min(1, max(0, Double(written) / Double(expected))) : -1
                    onPhase(.downloading(progress: progress, receivedBytes: written, expectedBytes: expected))
                }
                try Task.checkCancellation()
                onPhase(.verifying)
                try verifySHA256(of: candidateFile, expectedHex: expectedSHA)
                downloadedArchive = candidateFile
                break
            } catch is CancellationError {
                try? fm.removeItem(at: candidateFile)
                throw CancellationError()
            } catch {
                try? fm.removeItem(at: candidateFile)
                lastError = error
            }
        }

        guard let downloadedFile = downloadedArchive else {
            throw lastError
        }

        let extractDir = workDir.appendingPathComponent("extracted", isDirectory: true)
        let candidateApp = try extractAppBundle(from: downloadedFile, into: extractDir)
        try verifyCandidateBundle(at: candidateApp, minOS: info.minOS, version: info.version)

        try Task.checkCancellation()
        try await beforeInstall()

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

    static func verifyCandidateBundle(at bundleURL: URL, minOS: String?, version: String? = nil) throws {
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

        if let version, plist["CFBundleShortVersionString"] as? String != version {
            throw AppUpdateError.invalidBundle("安装包版本与更新清单不一致。")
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
        var preserveStage = false
        defer { if !preserveStage { try? fm.removeItem(at: stage) } }

        let copyRes = try runProcess("/usr/bin/ditto", [candidate.path, stage.path])
        guard copyRes.status == 0 else {
            let err = String(data: copyRes.stderr, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw AppUpdateError.replaceFailed(err.isEmpty ? "暂存新版本失败" : err)
        }
        _ = try? runProcess("/usr/bin/xattr", ["-dr", "com.apple.quarantine", stage.path])

        try verifyCandidateBundle(at: stage, minOS: nil)

        var backupZipURL: URL?
        var swapped = false
        if fm.fileExists(atPath: destination.path) {
            func version(of app: URL) throws -> String {
                let data = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
                guard let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                      plist["CFBundleIdentifier"] as? String == "com.zeno.phos",
                      let version = plist["CFBundleShortVersionString"] as? String,
                      UpdateChecker.validVersion(version) else { throw AppUpdateError.invalidBundle("无法确认应用版本。") }
                return version
            }
            guard try UpdateChecker.compare(version(of: stage), version(of: destination)) > 0 else {
                throw AppUpdateError.invalidBundle("已安装相同或更新版本，请重启 Phos。")
            }
            try fm.createDirectory(at: backupRoot, withIntermediateDirectories: true)
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            let zipURL = backupRoot.appendingPathComponent("Phos-update-\(formatter.string(from: Date()))-\(token.prefix(6)).zip")
            let zipRes = try runProcess("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", destination.path, zipURL.path])
            let restore = fm.temporaryDirectory.appendingPathComponent("Phos-backup-\(token)", isDirectory: true)
            defer { try? fm.removeItem(at: restore) }
            guard zipRes.status == 0,
                  try runProcess("/usr/bin/ditto", ["-x", "-k", zipURL.path, restore.path]).status == 0,
                  fm.contentsEqual(atPath: destination.path,
                                   andPath: restore.appendingPathComponent(destination.lastPathComponent).path) else {
                try? fm.removeItem(at: zipURL)
                throw AppUpdateError.replaceFailed("备份无法完整恢复，已保留原应用。")
            }
            backupZipURL = zipURL
            // Same directory, so the old application stays available until the atomic swap.
            guard renamex_np(stage.path, destination.path, UInt32(RENAME_SWAP)) == 0 else {
                throw AppUpdateError.replaceFailed(String(cString: strerror(errno)))
            }
            swapped = true
        } else {
            try fm.moveItem(at: stage, to: destination)
        }

        do {
            try verifyCandidateBundle(at: destination, minOS: nil)
        } catch {
            if swapped, renamex_np(stage.path, destination.path, UInt32(RENAME_SWAP)) != 0 {
                preserveStage = true
                throw AppUpdateError.replaceFailed("自动回滚失败，请从备份恢复：\(backupZipURL?.path ?? backupRoot.path)")
            }
            throw error
        }
        if swapped { pruneOldBackups(in: backupRoot, keepLatest: 2) }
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

    enum RelaunchAction {
        case openApp
        case touchMarker
    }

    static func makeRelaunchShellArguments(
        pid: Int32,
        targetPath: String,
        maxWaitIterations: Int = 200,
        action: RelaunchAction = .openApp
    ) -> [String] {
        let clampedIterations = max(1, maxWaitIterations)
        let actionCommand: String
        switch action {
        case .openApp:
            actionCommand = "/usr/bin/open -n \"$app\""
        case .touchMarker:
            actionCommand = "/usr/bin/touch \"$app\""
        }
        // 通过位置参数逐层传入 PID 与路径，避免包含空格或引号的路径污染 Shell 脚本；
        // 外层立即退出使内层守护脚本由 launchd (PID 1) 接管并忽略 SIGHUP。
        let watcherScript = """
        trap "" HUP; pid="$1"; app="$2"; max="$3"; i=0; \
        while kill -0 "$pid" 2>/dev/null && [ "$i" -lt "$max" ]; do sleep 0.15; i=$((i + 1)); done; \
        if ! kill -0 "$pid" 2>/dev/null; then sleep 0.2; \(actionCommand); fi
        """
        let launcherScript = """
        (/bin/sh -c '\(watcherScript)' _ "$1" "$2" "$3" </dev/null >/dev/null 2>&1 &)
        """
        return [
            "-c",
            launcherScript,
            "_",
            "\(pid)",
            targetPath,
            "\(clampedIterations)"
        ]
    }

    static func spawnRelaunchWatcher(
        pid: Int32,
        targetURL: URL,
        maxWaitIterations: Int = 200,
        action: RelaunchAction = .openApp
    ) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = makeRelaunchShellArguments(
            pid: pid,
            targetPath: targetURL.path,
            maxWaitIterations: maxWaitIterations,
            action: action
        )
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            throw AppUpdateError.replaceFailed("无法启动重启助手（错误码 \(proc.terminationStatus)）。")
        }
    }

    @MainActor
    static func dismissAllWindowSheets(forceOrderOut: Bool = false) {
        guard let app = NSApp else { return }
        if app.modalWindow != nil {
            app.abortModal()
        }
        for window in app.windows {
            var sheetPairs: [(parent: NSWindow, sheet: NSWindow)] = []
            var currentParent = window
            while let sheet = currentParent.attachedSheet {
                sheetPairs.append((currentParent, sheet))
                currentParent = sheet
            }
            for (parent, sheet) in sheetPairs.reversed() {
                parent.endSheet(sheet)
                if forceOrderOut {
                    sheet.orderOut(nil)
                }
            }
        }
    }

    @MainActor
    static func terminateApplicationCleanly(
        dismissPresentation: @escaping @MainActor () -> Void = {},
        beforeForceExit: @escaping @MainActor () -> Void = {},
        sheetWaitPollInterval: TimeInterval = 0.05,
        maxSheetWaitPolls: Int = 12,
        forceExitTimeout: TimeInterval = 1.5,
        terminateHandler: @escaping @MainActor () -> Void = { NSApp?.terminate(nil) },
        exitHandler: @escaping @MainActor () -> Void = { Darwin.exit(0) }
    ) {
        dismissPresentation()
        dismissAllWindowSheets()

        let pollDelay = max(0.01, sheetWaitPollInterval)
        let exitDelay = max(0, forceExitTimeout)

        @MainActor
        func triggerTermination() {
            dismissAllWindowSheets(forceOrderOut: true)
            terminateHandler()
            DispatchQueue.main.asyncAfter(deadline: .now() + exitDelay) {
                beforeForceExit()
                exitHandler()
            }
        }

        @MainActor
        func pollAndTerminate(remainingPolls: Int) {
            let hasBlockingPresentation: Bool
            if let app = NSApp {
                hasBlockingPresentation = (app.modalWindow != nil)
                    || app.windows.contains { $0.attachedSheet != nil }
            } else {
                hasBlockingPresentation = false
            }

            if !hasBlockingPresentation || remainingPolls <= 0 {
                triggerTermination()
                return
            }

            dismissAllWindowSheets()
            DispatchQueue.main.asyncAfter(deadline: .now() + pollDelay) {
                pollAndTerminate(remainingPolls: remainingPolls - 1)
            }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + pollDelay) {
            pollAndTerminate(remainingPolls: max(0, maxSheetWaitPolls))
        }
    }

    @MainActor
    static func scheduleRelaunchAndTerminate(
        appURL: URL = Bundle.main.bundleURL,
        dismissPresentation: @escaping @MainActor () -> Void = {},
        beforeForceExit: @escaping @MainActor () -> Void = {}
    ) throws {
        try spawnRelaunchWatcher(
            pid: ProcessInfo.processInfo.processIdentifier,
            targetURL: appURL
        )
        terminateApplicationCleanly(
            dismissPresentation: dismissPresentation,
            beforeForceExit: beforeForceExit
        )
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
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = outPipe
        // Keep hdiutil's plist separate from diagnostic output. All other commands
        // only need diagnostic text, and a single pipe cannot deadlock on stderr.
        proc.standardError = arguments.contains("-plist") ? FileHandle.nullDevice : outPipe
        try proc.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        return (proc.terminationStatus, outData, arguments.contains("-plist") ? Data() : outData)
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
        if let http = downloadTask.response as? HTTPURLResponse {
            guard http.url?.scheme == "https" else {
                finish(with: AppUpdateError.downloadFailed("下载链接未使用 HTTPS。"))
                return
            }
            let cfMitigated = http.value(forHTTPHeaderField: "cf-mitigated")?.lowercased() ?? ""
            if cfMitigated.contains("challenge") {
                finish(with: AppUpdateError.challengeBlocked("HTTP \(http.statusCode)"))
                return
            }
            if !(200..<300).contains(http.statusCode) {
                finish(with: AppUpdateError.httpFailed(http.statusCode))
                return
            }
            if UpdateChecker.isChallengeOrHTMLResponse(http) {
                let ctype = http.value(forHTTPHeaderField: "Content-Type") ?? "text/html"
                finish(with: AppUpdateError.challengeBlocked("Content-Type: \(ctype)"))
                return
            }
        }
        do {
            if let handle = try? FileHandle(forReadingFrom: location) {
                let head = (try? handle.read(upToCount: 512)) ?? Data()
                try? handle.close()
                if UpdateChecker.looksLikeHTMLPayload(head) {
                    finish(with: AppUpdateError.challengeBlocked("HTML 响应"))
                    return
                }
            }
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
