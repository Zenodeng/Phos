import Foundation
import CryptoKit

private final class ProofingRedirectPolicy: NSObject, URLSessionTaskDelegate {
    static let shared = ProofingRedirectPolicy()
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        // Bearer tokens and private request bodies must stay on the original host.
        completionHandler(nil)
    }
}

struct CloudflareHTTPRequest: Sendable {
    var method: String
    var url: URL
    var headers: [String: String]
    var body: Data?

    init(method: String, url: URL, headers: [String: String] = [:], body: Data? = nil) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
    }
}

struct CloudflareHTTPResponse: Sendable {
    var statusCode: Int
    var headers: [String: String]
    var body: Data

    init(statusCode: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
    }

    func headerValue(_ name: String) -> String? {
        let lower = name.lowercased()
        return headers.first { $0.key.lowercased() == lower }?.value
    }
}

protocol CloudflareHTTPTransport: Sendable {
    func send(_ request: CloudflareHTTPRequest) async throws -> CloudflareHTTPResponse
}

final class URLSessionCloudflareTransport: CloudflareHTTPTransport, @unchecked Sendable {
    static let shared = URLSessionCloudflareTransport()
    private let session: URLSession
    private let fallbackSession: URLSession

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
            self.fallbackSession = session
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 30
            cfg.timeoutIntervalForResource = 180
            cfg.waitsForConnectivity = false
            self.session = URLSession(configuration: cfg)

            // 兼容代理/中间盒不兼容 BoringSSL 后量子 TLS 1.3 大包握手导致 -9816 断开的情况；
            // 严格保留系统证书信任校验，仅收敛握手为单包紧凑 TLS 1.2。
            let fb = URLSessionConfiguration.ephemeral
            fb.timeoutIntervalForRequest = 30
            fb.timeoutIntervalForResource = 180
            fb.waitsForConnectivity = false
            fb.tlsMinimumSupportedProtocolVersion = .TLSv12
            fb.tlsMaximumSupportedProtocolVersion = .TLSv12
            self.fallbackSession = URLSession(configuration: fb)
        }
    }

    static func isRetryableTransportError(_ error: Error) -> Bool {
        let ns = error as NSError
        guard ns.domain == NSURLErrorDomain else { return false }
        switch ns.code {
        case NSURLErrorSecureConnectionFailed, // -1200
             NSURLErrorNetworkConnectionLost,  // -1005
             NSURLErrorTimedOut,               // -1001
             NSURLErrorCannotConnectToHost:    // -1004
            return true
        default:
            // 证书过期/不受信任/未知根证书（-1201..-1204）绝不重试或绕过。
            return false
        }
    }

    private func makeURLRequest(from request: CloudflareHTTPRequest) -> URLRequest {
        var req = URLRequest(url: request.url)
        req.httpMethod = request.method
        // 固定走稳定 TCP HTTP/2，避开 TUN/VPN 虚拟网卡 UDP/QUIC 丢包与断连。
        req.assumesHTTP3Capable = false
        for (k, v) in request.headers {
            req.setValue(v, forHTTPHeaderField: k)
        }
        req.httpBody = request.body
        return req
    }

    func send(_ request: CloudflareHTTPRequest) async throws -> CloudflareHTTPResponse {
        let req = makeURLRequest(from: request)
        let attempts: [(URLSession, UInt64)] = [
            (session, 0),
            (fallbackSession, 400_000_000),
            (fallbackSession, 800_000_000)
        ]
        var lastError: Error?
        for (index, (targetSession, delayNS)) in attempts.enumerated() {
            if delayNS > 0 {
                try await Task.sleep(nanoseconds: delayNS)
            }
            do {
                let (data, response) = try await targetSession.data(for: req, delegate: ProofingRedirectPolicy.shared)
                guard let http = response as? HTTPURLResponse else {
                    throw CloudflareProofingError.networkError(L10n.tr("收到非 HTTP 响应"))
                }
                var headerMap: [String: String] = [:]
                for (k, v) in http.allHeaderFields {
                    headerMap[String(describing: k)] = String(describing: v)
                }
                return CloudflareHTTPResponse(statusCode: http.statusCode, headers: headerMap, body: data)
            } catch let err as CloudflareProofingError {
                throw err
            } catch {
                lastError = error
                let hasMore = index + 1 < attempts.count
                if hasMore && Self.isRetryableTransportError(error) {
                    continue
                }
                break
            }
        }
        if let err = lastError {
            let ns = err as NSError
            if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorSecureConnectionFailed {
                throw CloudflareProofingError.networkError(
                    L10n.tr("TLS 安全连接在握手阶段被断开（-1200）。常见于代理/VPN 节点抖动或网络拦截，请尝试切换代理节点或稍后重试。")
                )
            }
            throw err
        }
        throw CloudflareProofingError.networkError(L10n.tr("未知网络错误"))
    }
}

struct CloudflareAccount: Equatable, Identifiable, Sendable {
    let id: String
    let name: String
}

struct CloudflareZone: Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let status: String
}

enum CloudflareBootstrapStepID: String, CaseIterable, Identifiable, Sendable {
    case verifyToken
    case ensureD1
    case initSchema
    case ensureAdminSecret
    case ensurePages
    case initialDeploy
    case healthCheck

    var id: String { rawValue }

    var title: String {
        switch self {
        case .verifyToken: return L10n.tr("验证 API 令牌与账号")
        case .ensureD1: return L10n.tr("创建或连接 D1 数据库")
        case .initSchema: return L10n.tr("初始化选片反馈数据表")
        case .ensureAdminSecret: return L10n.tr("生成并保存本机管理密钥")
        case .ensurePages: return L10n.tr("创建或配置 Pages 项目")
        case .initialDeploy: return L10n.tr("部署云端选片接口与静态页")
        case .healthCheck: return L10n.tr("验证云端接口健康状态")
        }
    }
}

struct CloudflareBootstrapStep: Equatable, Sendable {
    let step: CloudflareBootstrapStepID
    let completed: Bool
    let detail: String
}

struct CloudGallerySummary: Equatable, Identifiable, Sendable {
    let galleryId: String
    let slug: String
    let title: String
    let photoCount: Int
    let fileCount: Int
    let status: String
    let createdAt: TimeInterval
    let expiresAt: TimeInterval
    let pickedCount: Int
    let ratedCount: Int
    let noteCount: Int
    let lastFeedbackAt: TimeInterval
    let passcodeRequired: Bool

    var id: String { galleryId }

    var isExpired: Bool {
        status == "expired" || (expiresAt > 0 && expiresAt <= Date().timeIntervalSince1970)
    }

    var isLocked: Bool { status == "locked" }
}

struct PublishedCloudGallery: Equatable, Sendable {
    let galleryID: String
    let slug: String
    let title: String
    let urlString: String
    let clientSecret: String
    let passcode: String
    let photoCount: Int
    let fileCount: Int
    let totalSiteFileCount: Int
    let expiresAt: Date
    let prunedExpiredGalleryIDs: [String]
}

struct CloudFeedbackRecord: Equatable, Sendable {
    let id: String
    let picked: Bool
    let rating: Int
    let note: String
    let clientName: String
    let updatedAt: TimeInterval
}

struct CloudManifestEntry: Codable, Equatable, Sendable {
    let path: String
    let galleryId: String
    let assetHash: String
    let sizeBytes: Int
}

struct CloudManifestSnapshot: Equatable, Sendable {
    let now: TimeInterval
    let entries: [CloudManifestEntry]
    let expiredGalleryIDs: Set<String>
    let revision: Int
    let galleryIDs: Set<String>
}

enum CloudflareProofingError: LocalizedError, Equatable {
    case invalidToken(String)
    case emailNotVerified(String)
    case permissionDenied(String)
    case rateLimited(String)
    case apiError(code: Int, message: String)
    case fileTooLarge(name: String, sizeBytes: Int)
    case quotaExceeded(current: Int, limit: Int)
    case missingCredentials(String)
    case invalidInput(String)
    case healthCheckFailed(String)
    case networkError(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .invalidToken(let msg):
            return msg.isEmpty ? L10n.tr("Cloudflare API 令牌无效或已过期，请重新创建并粘贴。") : msg
        case .emailNotVerified(let msg):
            return L10n.tr("Cloudflare 账号邮箱尚未验证。请先打开注册邮箱点击验证链接，再点重试。") + (msg.isEmpty ? "" : "\n\(msg)")
        case .permissionDenied(let msg):
            return L10n.tr("API 令牌权限不足，请使用 Phos 预填授权链接重新生成包含 Pages、D1（及可选 DNS）编辑权限的令牌。") + (msg.isEmpty ? "" : "\n\(msg)")
        case .rateLimited(let msg):
            return L10n.tr("Cloudflare 接口请求过于频繁（429），请稍等片刻后重试。") + (msg.isEmpty ? "" : "\n\(msg)")
        case .apiError(let code, let message):
            return L10n.tr("Cloudflare 接口返回错误（\(code)）：\(message)")
        case .fileTooLarge(let name, let sizeBytes):
            let mb = String(format: "%.1f", Double(sizeBytes) / (1024.0 * 1024.0))
            return L10n.tr("文件 \(name) 大小为 \(mb) MB，超过 Cloudflare Pages 单文件 25 MiB 上限。")
        case .quotaExceeded(let current, let limit):
            return L10n.tr("发布后站内文件数将达到 \(current) 个，超过安全上限 \(limit) 个。请先在「在线相册」中清理过期相册。")
        case .missingCredentials(let msg):
            return msg
        case .invalidInput(let msg):
            return msg
        case .healthCheckFailed(let msg):
            return L10n.tr("云端选片接口尚未就绪，请稍候点击「健康检查」重试。") + (msg.isEmpty ? "" : "\n\(msg)")
        case .networkError(let msg):
            return L10n.tr("网络请求失败：\(msg)")
        case .cancelled:
            return L10n.tr("已取消云端操作")
        }
    }
}

final class CloudflareProofingClient: @unchecked Sendable {
    static let maxSingleFileBytes = 25 * 1024 * 1024
    static let maxSiteFileCount = 19_800
    static let maxUploadBatchFiles = 150
    static let maxUploadBatchRawBytes = 10 * 1024 * 1024
    static let maxHashCheckBatch = 2000
    static let systemGalleryID = "__system__"
    static let defaultD1Name = "phos-proofing-db"

    static let apiBase = "https://api.cloudflare.com/client/v4"
    static let signupURL = URL(string: "https://dash.cloudflare.com/sign-up")!

    private let transport: CloudflareHTTPTransport
    private let retryDelay: @Sendable (UInt64) async throws -> Void
    private let healthPollAttempts: Int
    private let healthPollDelayNS: UInt64

    init(
        transport: CloudflareHTTPTransport = URLSessionCloudflareTransport.shared,
        retryDelay: @escaping @Sendable (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) },
        healthPollAttempts: Int = 10,
        healthPollDelayNS: UInt64 = 1_500_000_000
    ) {
        self.transport = transport
        self.retryDelay = retryDelay
        self.healthPollAttempts = max(1, healthPollAttempts)
        self.healthPollDelayNS = healthPollDelayNS
    }

    // MARK: - 预填令牌链接

    static func prefilledTokenURL(includeDNS: Bool = true, tokenName: String = "Phos-Client-Proofing") -> URL {
        // 注意：Cloudflare 官方 user token 模板要求 Pages 使用单数 key "page"
        var permissions: [[String: String]] = [
            ["key": "page", "type": "edit"],
            ["key": "d1", "type": "edit"],
            ["key": "account_settings", "type": "read"]
        ]
        if includeDNS {
            permissions.append(["key": "zone", "type": "read"])
            permissions.append(["key": "dns", "type": "edit"])
        }
        let jsonData = (try? JSONSerialization.data(withJSONObject: permissions, options: [])) ?? Data("[]".utf8)
        let jsonStr = String(decoding: jsonData, as: UTF8.self)
        let encodedPermissions = rfc3986Encode(jsonStr)
        let encodedName = rfc3986Encode(tokenName)
        let raw = "https://dash.cloudflare.com/profile/api-tokens?permissionGroupKeys=\(encodedPermissions)&accountId=*&zoneId=all&name=\(encodedName)"
        return URL(string: raw)!
    }

    private static func rfc3986Encode(_ string: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return string.addingPercentEncoding(withAllowedCharacters: allowed) ?? string
    }

    // MARK: - 账号验证与一键初始化

    func verifyTokenAndListAccounts(token: String) async throws -> [CloudflareAccount] {
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanToken.isEmpty else {
            throw CloudflareProofingError.invalidToken(L10n.tr("请先粘贴 Cloudflare API 令牌。"))
        }
        let verifyResp = try await performAPI(
            method: "GET",
            path: "/user/tokens/verify",
            token: cleanToken
        )
        if let result = verifyResp["result"] as? [String: Any],
           let status = result["status"] as? String,
           status.lowercased() != "active" {
            throw CloudflareProofingError.invalidToken(L10n.tr("API 令牌当前状态为 \(status)，请重新创建启用状态的令牌。"))
        }
        let accountsResp = try await performAPI(
            method: "GET",
            path: "/accounts?per_page=50",
            token: cleanToken
        )
        let list = (accountsResp["result"] as? [[String: Any]]) ?? []
        let accounts = list.compactMap { row -> CloudflareAccount? in
            guard let id = row["id"] as? String, !id.isEmpty else { return nil }
            let name = (row["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return CloudflareAccount(id: id, name: (name?.isEmpty == false) ? name! : id)
        }
        guard !accounts.isEmpty else {
            throw CloudflareProofingError.permissionDenied(L10n.tr("未读取到任何 Cloudflare 账号，请确认令牌包含 Account Settings: Read 权限。"))
        }
        return accounts
    }

    func bootstrap(
        token: String,
        account: CloudflareAccount,
        existingConfig: CloudflareProofingConfig? = nil,
        secretStore: CloudflareSecretStore = KeychainCloudflareSecretStore.shared,
        onStep: (@Sendable (CloudflareBootstrapStep) -> Void)? = nil
    ) async throws -> CloudflareProofingConfig {
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanToken.isEmpty else {
            throw CloudflareProofingError.invalidToken("")
        }

        // 1. 验证 Token
        onStep?(CloudflareBootstrapStep(step: .verifyToken, completed: false, detail: ""))
        let available = try await verifyTokenAndListAccounts(token: cleanToken)
        guard available.contains(where: { $0.id == account.id }),
              existingConfig == nil || (existingConfig?.accountID == account.id && existingConfig?.isConfigured == true) else {
            throw CloudflareProofingError.invalidInput(L10n.tr("当前配置属于其他账号，请先断开连接。"))
        }
        let previousAPI = secretStore.load(account: CloudflareSecretAccount.apiToken)
        let previousAdmin = secretStore.load(account: CloudflareSecretAccount.adminToken)
        var committed = false
        try secretStore.save(cleanToken, account: CloudflareSecretAccount.apiToken)
        defer {
            if !committed {
                if let previousAPI { try? secretStore.save(previousAPI, account: CloudflareSecretAccount.apiToken) }
                else { secretStore.delete(account: CloudflareSecretAccount.apiToken) }
                if let previousAdmin { try? secretStore.save(previousAdmin, account: CloudflareSecretAccount.adminToken) }
                else { secretStore.delete(account: CloudflareSecretAccount.adminToken) }
            }
        }
        onStep?(CloudflareBootstrapStep(step: .verifyToken, completed: true, detail: account.name))

        // 2. 创建或复用 D1 数据库
        onStep?(CloudflareBootstrapStep(step: .ensureD1, completed: false, detail: ""))
        let targetDBName = existingConfig?.d1DatabaseName ?? (Self.defaultD1Name + "-" + CloudflareProofingStore.randomHex(byteCount: 4))
        let d1ID = try await ensureD1Database(token: cleanToken, accountID: account.id, preferredID: existingConfig?.d1DatabaseID, name: targetDBName)
        onStep?(CloudflareBootstrapStep(step: .ensureD1, completed: true, detail: targetDBName))

        // 3. 初始化建表 SQL
        onStep?(CloudflareBootstrapStep(step: .initSchema, completed: false, detail: ""))
        for sql in CloudflareProofingWorkerTemplate.d1SchemaStatements {
            _ = try await performAPI(
                method: "POST",
                path: "/accounts/\(account.id)/d1/database/\(d1ID)/query",
                token: cleanToken,
                jsonBody: ["sql": sql]
            )
        }
        onStep?(CloudflareBootstrapStep(step: .initSchema, completed: true, detail: "D1"))

        // 4. 生成或复用 ADMIN_TOKEN
        onStep?(CloudflareBootstrapStep(step: .ensureAdminSecret, completed: false, detail: ""))
        let adminToken: String
        if existingConfig != nil, let saved = previousAdmin, saved.count >= 32 {
            adminToken = saved
        } else {
            let generated = CloudflareProofingStore.randomHex(byteCount: 32)
            try secretStore.save(generated, account: CloudflareSecretAccount.adminToken)
            adminToken = generated
        }
        onStep?(CloudflareBootstrapStep(step: .ensureAdminSecret, completed: true, detail: "macOS 钥匙串"))

        // Do not reset an existing project to a placeholder-only site during repair.
        let previous: CloudManifestSnapshot?
        if let existingConfig {
            previous = try await fetchManifest(adminToken: adminToken, config: existingConfig)
        } else { previous = nil }

        // 5. 创建或更新 Pages 项目并绑定 D1 与 ADMIN_TOKEN
        onStep?(CloudflareBootstrapStep(step: .ensurePages, completed: false, detail: ""))
        let preferredProject: String
        if let existing = existingConfig?.projectName.trimmingCharacters(in: .whitespacesAndNewlines), !existing.isEmpty {
            preferredProject = existing
        } else {
            let suffix = CloudflareProofingStore.randomHex(byteCount: 4)
            preferredProject = "phos-proofing-\(suffix)"
        }
        let project = try await ensurePagesProject(
            token: cleanToken,
            accountID: account.id,
            projectName: preferredProject,
            d1DatabaseID: d1ID, existingProject: existingConfig != nil,
            adminToken: adminToken
        )
        onStep?(CloudflareBootstrapStep(step: .ensurePages, completed: true, detail: project.subdomain))

        var cfg = existingConfig ?? CloudflareProofingConfig()
        cfg.accountID = account.id
        cfg.accountName = account.name
        cfg.projectName = project.name
        cfg.pagesSubdomain = project.subdomain
        cfg.d1DatabaseID = d1ID
        cfg.d1DatabaseName = targetDBName
        cfg.workerVersion = CloudflareProofingWorkerTemplate.workerVersion
        guard cfg.isConfigured else { throw CloudflareProofingError.invalidInput(L10n.tr("站点地址无效。")) }

        // 6. 首次发布系统占位页 + _worker.js + _routes.json + _headers
        onStep?(CloudflareBootstrapStep(step: .initialDeploy, completed: false, detail: ""))
        let systemAssets = makeSystemAssets()
        var systemManifest = Dictionary(uniqueKeysWithValues: systemAssets.map { ($0.path, $0.hash) })
        if let previous {
            for entry in previous.entries where entry.galleryId != Self.systemGalleryID &&
                !previous.expiredGalleryIDs.contains(entry.galleryId) {
                systemManifest[entry.path] = entry.assetHash
            }
        }
        let jwt = try await fetchUploadToken(token: cleanToken, accountID: account.id, projectName: project.name)
        let missing = try await checkMissingAssets(jwt: jwt, hashes: Array(Set(systemManifest.values)))
        let missingSet = Set(missing)
        guard missingSet.isSubset(of: Set(systemAssets.map(\.hash))) else {
            throw CloudflareProofingError.invalidInput(L10n.tr("已有相册缺少在线文件。已停止发布，未移除其他相册。"))
        }
        let toUpload = systemAssets.filter { missingSet.contains($0.hash) }
        if !toUpload.isEmpty {
            try await uploadAssetBatches(jwt: jwt, assets: toUpload, onProgress: nil, shouldCancel: nil)
            try await upsertHashes(jwt: jwt, hashes: toUpload.map(\.hash))
        }
        if let previous {
            try await withDeploymentLease(adminToken: adminToken, config: cfg, revision: previous.revision) { _ in
                try await self.submitDeployment(token: cleanToken, accountID: account.id,
                                                projectName: project.name, manifest: systemManifest)
            }
        } else {
            try await submitDeployment(token: cleanToken, accountID: account.id,
                                       projectName: project.name, manifest: systemManifest)
        }
        onStep?(CloudflareBootstrapStep(step: .initialDeploy, completed: true, detail: project.subdomain))

        // 7. 健康检查
        onStep?(CloudflareBootstrapStep(step: .healthCheck, completed: false, detail: ""))
        try await pollHealth(baseURLString: "https://\(cfg.pagesSubdomain)")
        committed = true
        cfg.lastHealthCheckAt = Date()
        onStep?(CloudflareBootstrapStep(step: .healthCheck, completed: true, detail: cfg.baseURLString))
        return cfg
    }

    func checkHealth(config: CloudflareProofingConfig) async throws -> Bool {
        guard let url = URL(string: "\(config.baseURLString)/api/health") else {
            throw CloudflareProofingError.invalidInput(L10n.tr("站点地址无效。"))
        }
        let resp = try await sendWithRetry(CloudflareHTTPRequest(method: "GET", url: url))
        guard (200...299).contains(resp.statusCode),
              let json = try? JSONSerialization.jsonObject(with: resp.body) as? [String: Any],
              (json["ok"] as? Bool) == true,
              (json["version"] as? Int) == CloudflareProofingWorkerTemplate.workerVersion else {
            throw CloudflareProofingError.healthCheckFailed("HTTP \(resp.statusCode)")
        }
        return true
    }

    private func pollHealth(baseURLString: String) async throws {
        guard let url = URL(string: "\(baseURLString)/api/health") else {
            throw CloudflareProofingError.healthCheckFailed(baseURLString)
        }
        var lastError = ""
        for attempt in 0..<healthPollAttempts {
            do {
                let resp = try await transport.send(CloudflareHTTPRequest(method: "GET", url: url))
                if (200...299).contains(resp.statusCode),
                   let json = try? JSONSerialization.jsonObject(with: resp.body) as? [String: Any],
                   (json["ok"] as? Bool) == true,
                   (json["version"] as? Int) == CloudflareProofingWorkerTemplate.workerVersion {
                    return
                }
                lastError = "HTTP \(resp.statusCode)"
            } catch {
                lastError = error.localizedDescription
            }
            if attempt + 1 < healthPollAttempts {
                try await retryDelay(healthPollDelayNS)
            }
        }
        throw CloudflareProofingError.healthCheckFailed(lastError)
    }

    // MARK: - 自定义域名与 DNS 自动绑定

    func listZones(token: String, accountID: String) async throws -> [CloudflareZone] {
        let resp = try await performAPI(
            method: "GET",
            path: "/zones?account.id=\(Self.rfc3986Encode(accountID))&per_page=50",
            token: token
        )
        let rows = (resp["result"] as? [[String: Any]]) ?? []
        return rows.compactMap { row -> CloudflareZone? in
            guard let id = row["id"] as? String, let name = row["name"] as? String else { return nil }
            let status = (row["status"] as? String) ?? "unknown"
            return CloudflareZone(id: id, name: name, status: status)
        }
    }

    func bindCustomDomain(
        token: String,
        config: CloudflareProofingConfig,
        zone: CloudflareZone,
        subdomain: String
    ) async throws -> CloudflareProofingConfig {
        let cleanSub = subdomain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let hostname = cleanSub.isEmpty ? zone.name : "\(cleanSub).\(zone.name)"
        guard hostname.contains("."), !hostname.contains(" ") else {
            throw CloudflareProofingError.invalidInput(L10n.tr("子域前缀格式无效，请输入字母、数字或短横线（例如 pick）。"))
        }

        guard CloudflareProofingConfig.validLabel(cleanSub), zone.status == "active",
              zone.name.components(separatedBy: ".").allSatisfy(CloudflareProofingConfig.validLabel) else {
            throw CloudflareProofingError.invalidInput(L10n.tr("请为选片填写未使用的子域名，例如 pick。"))
        }

        // Existing DNS records belong to the user. Never overwrite them.
        let existingResp = try await performAPI(
            method: "GET",
            path: "/zones/\(zone.id)/dns_records?name=\(Self.rfc3986Encode(hostname))&per_page=20",
            token: token
        )
        let existingRecords = (existingResp["result"] as? [[String: Any]]) ?? []
        guard existingResp["result"] is [[String:Any]],
              existingRecords.allSatisfy({ ($0["type"] as? String)?.uppercased() == "CNAME" &&
                  ($0["content"] as? String)?.lowercased() == config.pagesSubdomain.lowercased() }) else {
            throw CloudflareProofingError.invalidInput(L10n.tr("该域名已用于其他服务，未更改 DNS。请换一个子域名。"))
        }

        // 1. Pages 添加自定义域（如果已存在则忽略重复错误）
        do {
            _ = try await performAPI(
                method: "POST",
                path: "/accounts/\(config.accountID)/pages/projects/\(config.projectName)/domains",
                token: token,
                jsonBody: ["name": hostname]
            )
        } catch CloudflareProofingError.apiError(let code, let message) where code == 8000018 || message.lowercased().contains("already") {
            // 域名已绑定到该项目，继续核对 DNS 记录
        }

        let cnameBody: [String: Any] = [
            "type": "CNAME",
            "name": hostname,
            "content": config.pagesSubdomain,
            "ttl": 1,
            "proxied": true
        ]
        if existingRecords.isEmpty {
            _ = try await performAPI(
                method: "POST",
                path: "/zones/\(zone.id)/dns_records",
                token: token,
                jsonBody: cnameBody
            )
        }

        var updated = config
        updated.customDomain = hostname
        updated.zoneID = zone.id
        return updated
    }

    // MARK: - 增量发布与多相册 Manifest 管理

    func publishGallery(
        token: String,
        adminToken: String,
        config: CloudflareProofingConfig,
        galleryDir: URL,
        galleryID: String,
        title: String,
        photoCount: Int,
        expireDays: Int,
        passcode: String,
        clientSecret: String,
        slug: String,
        onProgress: (@Sendable (Double) -> Void)? = nil,
        shouldCancel: (@Sendable () -> Bool)? = nil
    ) async throws -> PublishedCloudGallery {
        if shouldCancel?() == true || Task.isCancelled { throw CloudflareProofingError.cancelled }
        onProgress?(0.05)

        guard ProofingExporter.isValidGalleryID(galleryID), slug.utf8.count == 24,
              slug.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }),
              clientSecret.count == 32, ProofingExporter.isValidGalleryID(clientSecret),
              photoCount > 0, passcode.utf16.count <= 128 else {
            throw CloudflareProofingError.invalidInput(L10n.tr("相册参数无效，口令最多 128 个字符。"))
        }
        guard photoCount <= Self.maxSiteFileCount - 4 else {
            throw CloudflareProofingError.quotaExceeded(current: photoCount, limit: Self.maxSiteFileCount - 4)
        }
        let key = SymmetricKey(size: .bits256)
        let spool = galleryDir.appendingPathComponent(".upload-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: spool) }
        let galleryAssets = try collectGalleryAssets(galleryDir: galleryDir, slug: slug, galleryID: galleryID,
            photoCount: photoCount, key: key, spool: spool, shouldCancel: shouldCancel)
        let systemAssets = makeSystemAssets()
        let allLocalAssets = systemAssets + galleryAssets
        var localByHash: [String: LocalAsset] = [:]
        for asset in allLocalAssets {
            localByHash[asset.hash] = asset
        }
        onProgress?(0.2)

        // 2. 拉取云端活跃 Manifest 并剔除过期相册
        let manifestSnapshot = try await fetchManifest(adminToken: adminToken, config: config)
        var mergedManifest: [String: String] = [:]
        guard !manifestSnapshot.galleryIDs.contains(galleryID),
              !manifestSnapshot.entries.contains(where: { $0.path.hasPrefix("/g/\(slug)/") }) else {
            throw CloudflareProofingError.invalidInput(L10n.tr("相册编号已存在，请重新发布。"))
        }
        let prunedExpiredIDs = manifestSnapshot.expiredGalleryIDs
        for entry in manifestSnapshot.entries {
            if manifestSnapshot.expiredGalleryIDs.contains(entry.galleryId) {
                continue
            }
            if entry.galleryId == galleryID {
                continue
            }
            mergedManifest[entry.path] = entry.assetHash
        }
        for asset in allLocalAssets {
            mergedManifest[asset.path] = asset.hash
        }

        if mergedManifest.count > Self.maxSiteFileCount {
            throw CloudflareProofingError.quotaExceeded(current: mergedManifest.count, limit: Self.maxSiteFileCount)
        }
        onProgress?(0.35)
        if shouldCancel?() == true || Task.isCancelled { throw CloudflareProofingError.cancelled }

        // 3. 申请 upload JWT，检查缺失哈希并差量上传
        let jwt = try await fetchUploadToken(token: token, accountID: config.accountID, projectName: config.projectName)
        var seen: Set<String> = []
        let uniqueHashes = (allLocalAssets.map(\.hash) + mergedManifest.values.sorted()).filter { seen.insert($0).inserted }
        let missingHashes = try await checkMissingAssets(jwt: jwt, hashes: uniqueHashes)
        let missingSet = Set(missingHashes)

        guard missingSet.isSubset(of: Set(localByHash.keys)) else {
            throw CloudflareProofingError.invalidInput(L10n.tr("已有相册缺少在线文件。已停止发布，未移除其他相册。"))
        }
        var pending = missingSet
        let uploadList = allLocalAssets.filter { pending.remove($0.hash) != nil }
        if !uploadList.isEmpty {
            try await uploadAssetBatches(
                jwt: jwt,
                assets: uploadList,
                onProgress: { ratio in
                    onProgress?(0.35 + ratio * 0.45)
                },
                shouldCancel: shouldCancel
            )
            try await upsertHashes(jwt: jwt, hashes: uploadList.map(\.hash))
        }
        onProgress?(0.82)
        if shouldCancel?() == true || Task.isCancelled { throw CloudflareProofingError.cancelled }

        // 4. Obtain an exclusive, revision-checked lease only after all bytes
        // have uploaded. A second Mac cannot replace a newer active album.
        let now = Date()
        let clampedDays = max(1, min(365, expireDays))
        let expiresAt = now.addingTimeInterval(TimeInterval(clampedDays * 86_400))
        let passcodeHash = CloudflareProofingStore.normalizedPasscodeHash(passcode)
        let newEntries = allLocalAssets.map { asset in
            CloudManifestEntry(path: asset.path, galleryId: asset.galleryID, assetHash: asset.hash,
                               sizeBytes: asset.byteCount)
        }
        try await withDeploymentLease(adminToken: adminToken, config: config, revision: manifestSnapshot.revision) { lease in
            if shouldCancel?() == true || Task.isCancelled { throw CloudflareProofingError.cancelled }
            try await self.submitDeployment(token: token, accountID: config.accountID, projectName: config.projectName,
                                            manifest: mergedManifest)
            onProgress?(0.90)
            if shouldCancel?() == true || Task.isCancelled { throw CloudflareProofingError.cancelled }
            // The Worker will serve the album only after all manifest entries
            // are durable. Incomplete deployments contain inaccessible ciphertext.
            try await self.updateManifest(adminToken: adminToken, config: config, lease: lease,
                                          removeGalleryIds: Array(prunedExpiredIDs), entries: newEntries)
            if shouldCancel?() == true || Task.isCancelled { throw CloudflareProofingError.cancelled }
            try await self.registerGallery(
                adminToken: adminToken, config: config,
                payload: [
                    "lease": lease, "galleryId": galleryID, "slug": slug,
                    "title": title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "选片" : title,
                    "clientSecret": clientSecret, "passcodeHash": passcodeHash,
                    "assetKey": key.withUnsafeBytes { Data($0).base64EncodedString() },
                    "photoCount": photoCount, "fileCount": galleryAssets.count,
                    "status": "active", "createdAt": Int(now.timeIntervalSince1970),
                    "expiresAt": Int(expiresAt.timeIntervalSince1970)
                ]
            )
        }

        onProgress?(1.0)

        return PublishedCloudGallery(
            galleryID: galleryID,
            slug: slug,
            title: title,
            urlString: "\(config.baseURLString)/g/\(slug)/",
            clientSecret: clientSecret,
            passcode: passcode,
            photoCount: photoCount,
            fileCount: galleryAssets.count,
            totalSiteFileCount: mergedManifest.count,
            expiresAt: expiresAt,
            prunedExpiredGalleryIDs: Array(prunedExpiredIDs).sorted()
        )
    }

    // MARK: - 在线相册管理与反馈拉取

    func listGalleries(adminToken: String, config: CloudflareProofingConfig) async throws -> [CloudGallerySummary] {
        let json = try await performAdminAPI(
            method: "GET",
            path: "/api/admin/galleries",
            adminToken: adminToken,
            config: config
        )
        let rows = (json["galleries"] as? [[String: Any]]) ?? []
        return rows.compactMap { row -> CloudGallerySummary? in
            guard let gid = row["galleryId"] as? String, let slug = row["slug"] as? String else { return nil }
            return CloudGallerySummary(
                galleryId: gid,
                slug: slug,
                title: (row["title"] as? String) ?? "选片",
                photoCount: (row["photoCount"] as? NSNumber)?.intValue ?? 0,
                fileCount: (row["fileCount"] as? NSNumber)?.intValue ?? 0,
                status: (row["status"] as? String) ?? "active",
                createdAt: (row["createdAt"] as? NSNumber)?.doubleValue ?? 0,
                expiresAt: (row["expiresAt"] as? NSNumber)?.doubleValue ?? 0,
                pickedCount: (row["pickedCount"] as? NSNumber)?.intValue ?? 0,
                ratedCount: (row["ratedCount"] as? NSNumber)?.intValue ?? 0,
                noteCount: (row["noteCount"] as? NSNumber)?.intValue ?? 0,
                lastFeedbackAt: (row["lastFeedbackAt"] as? NSNumber)?.doubleValue ?? 0,
                passcodeRequired: (row["passcodeRequired"] as? Bool) ?? false
            )
        }
    }

    func fetchFeedback(
        adminToken: String,
        config: CloudflareProofingConfig,
        galleryID: String,
        since: Int = 0
    ) async throws -> [CloudFeedbackRecord] {
        var path = "/api/admin/feedback?g=\(Self.rfc3986Encode(galleryID))"
        if since > 0 { path += "&since=\(since)" }
        let json = try await performAdminAPI(
            method: "GET",
            path: path,
            adminToken: adminToken,
            config: config
        )
        struct Row: Decodable {
            let id: String
            let picked: Bool
            let rating: Int
            let note: String
            let clientName: String
            let updatedAt: TimeInterval
        }
        guard json["galleryId"] as? String == galleryID, let raw = json["items"] as? [[String:Any]],
              raw.count <= Self.maxSiteFileCount,
              let rows = try? JSONDecoder().decode([Row].self, from: JSONSerialization.data(withJSONObject: raw)),
              Set(rows.map(\.id)).count == rows.count,
              rows.allSatisfy({ ProofingExporter.validSequence($0.id) && (0...5).contains($0.rating) &&
                                $0.note.utf16.count <= 500 }) else {
            throw CloudflareProofingError.invalidInput(L10n.tr("反馈不完整或来自其他相册，已保留当前回执。"))
        }
        return rows.map { CloudFeedbackRecord(id: $0.id, picked: $0.picked, rating: $0.rating,
            note: $0.note, clientName: $0.clientName, updatedAt: $0.updatedAt) }
    }

    func updateGalleryStatus(
        adminToken: String,
        config: CloudflareProofingConfig,
        galleryID: String,
        status: String,
        expiresAt: Date? = nil
    ) async throws {
        var body: [String: Any] = ["galleryId": galleryID, "status": status]
        if let expiresAt {
            body["expiresAt"] = Int(expiresAt.timeIntervalSince1970)
        }
        _ = try await performAdminAPI(
            method: "POST",
            path: "/api/admin/galleries",
            adminToken: adminToken,
            config: config,
            jsonBody: body
        )
    }

    /// Confirm the replacement deployment before revoking the gallery and its key in D1.
    func removeGalleries(
        token: String,
        adminToken: String,
        config: CloudflareProofingConfig,
        galleryIDs: [String]
    ) async throws -> Int {
        let removeSet = Set(galleryIDs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        guard !removeSet.isEmpty else { return 0 }

        let snapshot = try await fetchManifest(adminToken: adminToken, config: config)
        guard removeSet.isSubset(of: snapshot.galleryIDs) else {
            throw CloudflareProofingError.invalidInput(L10n.tr("相册列表已变化，请刷新后再试。"))
        }
        var nextManifest: [String: String] = [:]
        for entry in snapshot.entries where !removeSet.contains(entry.galleryId) {
            nextManifest[entry.path] = entry.assetHash
        }

        let systemAssets = makeSystemAssets()
        for sys in systemAssets {
            nextManifest[sys.path] = sys.hash
        }

        let jwt = try await fetchUploadToken(token: token, accountID: config.accountID, projectName: config.projectName)
        let missing = try await checkMissingAssets(jwt: jwt, hashes: Array(Set(nextManifest.values)))
        let missingSet = Set(missing)
        let sysUploads = systemAssets.filter { missingSet.contains($0.hash) }
        if !sysUploads.isEmpty {
            try await uploadAssetBatches(jwt: jwt, assets: sysUploads, onProgress: nil, shouldCancel: nil)
            try await upsertHashes(jwt: jwt, hashes: sysUploads.map(\.hash))
        }
        let sysHashes = Set(systemAssets.map(\.hash))
        guard missingSet.isSubset(of: sysHashes) else {
            throw CloudflareProofingError.invalidInput(L10n.tr("已有相册缺少在线文件。已停止发布，未移除其他相册。"))
        }
        try await withDeploymentLease(adminToken: adminToken, config: config, revision: snapshot.revision) { lease in
            try await self.submitDeployment(token: token, accountID: config.accountID, projectName: config.projectName,
                                            manifest: nextManifest)
            for gid in removeSet.sorted() {
                _ = try await self.performAdminAPI(
                    method: "DELETE", path: "/api/admin/galleries?g=\(Self.rfc3986Encode(gid))",
                    adminToken: adminToken, config: config, jsonBody: ["lease": lease]
                )
            }
        }
        return nextManifest.count
    }

    // MARK: - 内部 Cloudflare API 封装

    private struct LocalAsset: Sendable {
        let path: String
        let galleryID: String
        let hash: String
        let byteCount: Int
        let contentType: String
        private let bytes: Data?
        private let file: URL?

        init(path: String, galleryID: String, hash: String, data: Data, contentType: String) {
            self.path = path
            self.galleryID = galleryID
            self.hash = hash
            self.bytes = data
            self.byteCount = data.count
            self.contentType = contentType
            self.file = nil
        }
        init(path: String, galleryID: String, hash: String, file: URL, byteCount: Int) {
            self.path = path
            self.galleryID = galleryID
            self.hash = hash
            self.bytes = nil
            self.byteCount = byteCount
            self.contentType = "application/octet-stream"
            self.file = file
        }
        func read() throws -> Data {
            if let bytes { return bytes }
            guard let file, let data = try? Data(contentsOf: file), data.count == byteCount else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return data
        }
    }

    private func makeSystemAssets() -> [LocalAsset] {
        func asset(path: String, ext: String, text: String, contentType: String) -> LocalAsset {
            let data = Data(text.utf8)
            return LocalAsset(
                path: path,
                galleryID: Self.systemGalleryID,
                hash: Blake3.cloudflarePagesAssetHash(data: data, pathExtension: ext),
                data: data,
                contentType: contentType
            )
        }
        return [
            asset(path: "/index.html", ext: "html", text: CloudflareProofingWorkerTemplate.rootIndexHTML, contentType: "text/html; charset=utf-8"),
            asset(path: "/robots.txt", ext: "txt", text: CloudflareProofingWorkerTemplate.robotsTxt, contentType: "text/plain; charset=utf-8"),
            asset(path: "/sw.js", ext: "js", text: CloudflareProofingWorkerTemplate.serviceWorkerJS, contentType: "application/javascript; charset=utf-8")
        ]
    }

    private func collectGalleryAssets(galleryDir: URL, slug: String, galleryID: String, photoCount: Int,
                                      key: SymmetricKey, spool: URL,
                                      shouldCancel: (@Sendable () -> Bool)?) throws -> [LocalAsset] {
        // Only the generated HTML and numbered previews may ever leave this Mac.
        // Seal one file at a time so large galleries need at most one upload batch in memory.
        let fm = FileManager.default
        try fm.createDirectory(at: spool, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let root = galleryDir.standardizedFileURL.resolvingSymlinksInPath()
        var assets: [LocalAsset] = []
        for index in 0...photoCount {
            if Task.isCancelled || shouldCancel?() == true { throw CloudflareProofingError.cancelled }
            try autoreleasepool {
                let name = index == 0 ? "index.html" : String(format: "thumbs/%03d.jpg", index)
                let assetName = index == 0 ? "gallery.bin" : name + ".bin"
                let path = "/g/\(slug)/\(assetName)"
                let file = root.appendingPathComponent(name)
                guard file.resolvingSymlinksInPath().path == file.path,
                      let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      info.isRegularFile == true, let size = info.fileSize, size > 0 else {
                    throw CloudflareProofingError.invalidInput(L10n.tr("缺少选片预览或文件已变化。请重新导出。"))
                }
                guard size <= Self.maxSingleFileBytes - 28 else {
                    throw CloudflareProofingError.fileTooLarge(name: name, sizeBytes: size + 28)
                }
                let input = try Data(contentsOf: file)
                guard input.count == size, let sealed = try AES.GCM.seal(input, using: key,
                    authenticating: Data(path.utf8)).combined else { throw CocoaError(.fileReadCorruptFile) }
                let target = spool.appendingPathComponent("\(index).bin")
                try sealed.write(to: target, options: [.withoutOverwriting])
                let hash = Blake3.cloudflarePagesAssetHash(data: sealed, pathExtension: "bin")
                assets.append(LocalAsset(path: path, galleryID: galleryID, hash: hash,
                                         file: target, byteCount: sealed.count))
            }
        }
        return assets
    }


    private func ensureD1Database(token: String, accountID: String, preferredID: String?, name: String) async throws -> String {
        let listResp = try await performAPI(
            method: "GET",
            path: "/accounts/\(accountID)/d1/database?per_page=100",
            token: token
        )
        let rows = (listResp["result"] as? [[String: Any]]) ?? []
        if let preferredID, !preferredID.isEmpty {
            guard rows.contains(where: { ($0["uuid"] as? String) == preferredID }) else {
                throw CloudflareProofingError.invalidInput(L10n.tr("已配置的选片数据库不可用，未替换。"))
            }
            return preferredID
        }
        if let matched = rows.first(where: { ($0["name"] as? String) == name }),
           let uuid = matched["uuid"] as? String, !uuid.isEmpty {
            return uuid
        }
        let created = try await performAPI(
            method: "POST",
            path: "/accounts/\(accountID)/d1/database",
            token: token,
            jsonBody: ["name": name]
        )
        guard let result = created["result"] as? [String: Any],
              let uuid = result["uuid"] as? String, !uuid.isEmpty else {
            throw CloudflareProofingError.apiError(code: -1, message: L10n.tr("创建 D1 数据库后未返回有效 UUID。"))
        }
        return uuid
    }

    private func ensurePagesProject(
        token: String,
        accountID: String,
        projectName: String,
        d1DatabaseID: String, existingProject: Bool,
        adminToken: String
    ) async throws -> (name: String, subdomain: String) {
        let deploymentConfigs: [String: Any] = [
            "production": [
                "compatibility_date": "2026-12-15",
                "d1_databases": ["DB": ["id": d1DatabaseID]],
                "env_vars": ["ADMIN_TOKEN": ["type": "secret_text", "value": adminToken]]
            ],
            "preview": [
                "compatibility_date": "2026-12-15",
                "d1_databases": ["DB": ["id": d1DatabaseID]],
                "env_vars": ["ADMIN_TOKEN": ["type": "secret_text", "value": adminToken]]
            ]
        ]

        var exists = false
        do {
            let existing = try await performAPI(
                method: "GET",
                path: "/accounts/\(accountID)/pages/projects/\(projectName)",
                token: token
            )
            if existing["result"] is [String: Any] { exists = true }
        } catch CloudflareProofingError.apiError(let code, _) where code == 8000007 || code == 404 {
            exists = false
        }

        guard exists == existingProject else {
            throw CloudflareProofingError.invalidInput(L10n.tr("站点已变化，未覆盖现有项目。请检查 Cloudflare 配置。"))
        }
        let resp: [String: Any]
        if exists {
            resp = try await performAPI(
                method: "PATCH",
                path: "/accounts/\(accountID)/pages/projects/\(projectName)",
                token: token,
                jsonBody: ["deployment_configs": deploymentConfigs]
            )
        } else {
            resp = try await performAPI(
                method: "POST",
                path: "/accounts/\(accountID)/pages/projects",
                token: token,
                jsonBody: [
                    "name": projectName,
                    "production_branch": "main",
                    "deployment_configs": deploymentConfigs
                ]
            )
        }
        let result = (resp["result"] as? [String: Any]) ?? [:]
        let actualName = (result["name"] as? String) ?? projectName
        let subdomain = (result["subdomain"] as? String) ?? "\(actualName).pages.dev"
        return (actualName, subdomain)
    }

    private func fetchUploadToken(token: String, accountID: String, projectName: String) async throws -> String {
        let resp = try await performAPI(
            method: "GET",
            path: "/accounts/\(accountID)/pages/projects/\(projectName)/upload-token",
            token: token
        )
        guard let result = resp["result"] as? [String: Any],
              let jwt = result["jwt"] as? String, !jwt.isEmpty else {
            throw CloudflareProofingError.apiError(code: -1, message: L10n.tr("未获取到 Pages 上传令牌。"))
        }
        return jwt
    }

    func checkMissingAssets(jwt: String, hashes: [String]) async throws -> [String] {
        guard !hashes.isEmpty else { return [] }
        var missing: [String] = []
        var offset = 0
        while offset < hashes.count {
            let end = min(offset + Self.maxHashCheckBatch, hashes.count)
            let chunk = Array(hashes[offset..<end])
            let resp = try await performAPI(
                method: "POST",
                path: "/pages/assets/check-missing",
                token: jwt,
                jsonBody: ["hashes": chunk]
            )
            guard let absent = resp["result"] as? [String], Set(absent).isSubset(of: Set(chunk)) else {
                throw CloudflareProofingError.invalidInput(L10n.tr("在线相册清单不完整，已停止操作。请检查云端配置。"))
            }
            missing.append(contentsOf: absent)
            offset = end
        }
        return missing
    }

    private func uploadAssetBatches(
        jwt: String,
        assets: [LocalAsset],
        onProgress: (@Sendable (Double) -> Void)?,
        shouldCancel: (@Sendable () -> Bool)?
    ) async throws {
        var batches: [[LocalAsset]] = []
        var current: [LocalAsset] = []
        var currentBytes = 0
        for asset in assets {
            if !current.isEmpty && (current.count >= Self.maxUploadBatchFiles || currentBytes + asset.byteCount > Self.maxUploadBatchRawBytes) {
                batches.append(current)
                current = []
                currentBytes = 0
            }
            current.append(asset)
            currentBytes += asset.byteCount
        }
        if !current.isEmpty { batches.append(current) }

        var uploadedCount = 0
        let total = max(assets.count, 1)
        for batch in batches {
            if shouldCancel?() == true || Task.isCancelled { throw CloudflareProofingError.cancelled }
            let payload: [[String: Any]] = try batch.map { asset in
                [
                    "key": asset.hash,
                    "value": try asset.read().base64EncodedString(),
                    "base64": true,
                    "metadata": ["contentType": asset.contentType]
                ]
            }
            let bodyData = try JSONSerialization.data(withJSONObject: payload, options: [])
            guard let url = URL(string: "\(Self.apiBase)/pages/assets/upload") else {
                throw CloudflareProofingError.invalidInput("invalid upload url")
            }
            let resp = try await sendWithRetry(CloudflareHTTPRequest(
                method: "POST",
                url: url,
                headers: [
                    "Authorization": "Bearer \(jwt)",
                    "Content-Type": "application/json"
                ],
                body: bodyData
            ))
            _ = try parseCloudflareJSON(resp)
            uploadedCount += batch.count
            onProgress?(Double(uploadedCount) / Double(total))
        }
    }

    func upsertHashes(jwt: String, hashes: [String]) async throws {
        guard !hashes.isEmpty else { return }
        var offset = 0
        while offset < hashes.count {
            let end = min(offset + Self.maxHashCheckBatch, hashes.count)
            let chunk = Array(hashes[offset..<end])
            _ = try await performAPI(
                method: "POST",
                path: "/pages/assets/upsert-hashes",
                token: jwt,
                jsonBody: ["hashes": chunk]
            )
            offset = end
        }
    }

    /// 构造 Cloudflare Pages Direct Upload 所需的 multipart/form-data。
    /// 注意：manifest 必须是纯文本字段（不能附带 filename），_worker.js / _routes.json / _headers 必须作为带 filename 的文件段。
    static func buildDeploymentMultipart(boundary: String, manifest: [String: String]) throws -> Data {
        let manifestData = try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys, .withoutEscapingSlashes])
        let manifestJSON = String(decoding: manifestData, as: UTF8.self)
        var body = Data()

        func appendString(_ s: String) {
            body.append(Data(s.utf8))
        }

        // 1. manifest（纯文本字段，无 filename）
        appendString("--\(boundary)\r\n")
        appendString("Content-Disposition: form-data; name=\"manifest\"\r\n\r\n")
        appendString("\(manifestJSON)\r\n")

        // 2. _worker.js（文件段）
        appendString("--\(boundary)\r\n")
        appendString("Content-Disposition: form-data; name=\"_worker.js\"; filename=\"_worker.js\"\r\n")
        appendString("Content-Type: application/javascript+module\r\n\r\n")
        appendString(CloudflareProofingWorkerTemplate.workerJS)
        appendString("\r\n")

        // 3. _routes.json（文件段）
        appendString("--\(boundary)\r\n")
        appendString("Content-Disposition: form-data; name=\"_routes.json\"; filename=\"_routes.json\"\r\n")
        appendString("Content-Type: application/json\r\n\r\n")
        appendString(CloudflareProofingWorkerTemplate.routesJSON)
        appendString("\r\n")

        // 4. _headers（文件段）
        appendString("--\(boundary)\r\n")
        appendString("Content-Disposition: form-data; name=\"_headers\"; filename=\"_headers\"\r\n")
        appendString("Content-Type: text/plain; charset=utf-8\r\n\r\n")
        appendString(CloudflareProofingWorkerTemplate.headersFile)
        appendString("\r\n")

        appendString("--\(boundary)--\r\n")
        return body
    }

    private func withDeploymentLease(adminToken: String, config: CloudflareProofingConfig, revision: Int,
                                     operation: (String) async throws -> Void) async throws {
        let lease = CloudflareProofingStore.randomHex(byteCount: 16)
        _ = try await performAdminAPI(method: "POST", path: "/api/admin/deployment", adminToken: adminToken,
                                      config: config, jsonBody: ["revision": revision, "lease": lease])
        let result: Result<Void, Error>
        do { try await operation(lease); result = .success(()) }
        catch { result = .failure(error) }
        // Release even after cancellation. The server also expires abandoned leases.
        _ = await Task.detached { [self] in
            _ = try? await performAdminAPI(method: "POST", path: "/api/admin/deployment", adminToken: adminToken,
                                            config: config, jsonBody: ["lease": lease, "release": true])
        }.value
        try result.get()
    }

    private func waitForDeployment(token: String, accountID: String, projectName: String,
                                   response: [String: Any]) async throws {
        guard var result = response["result"] as? [String: Any], let id = result["id"] as? String,
              !id.isEmpty, id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else {
            throw CloudflareProofingError.healthCheckFailed(projectName)
        }
        for attempt in 0..<60 {
            if let stage = result["latest_stage"] as? [String: Any], let status = stage["status"] as? String {
                if stage["name"] as? String == "deploy" && status == "success" { return }
                if ["failure", "canceled", "cancelled"].contains(status) { break }
            }
            if Task.isCancelled { throw CloudflareProofingError.cancelled }
            if attempt > 0 { try await retryDelay(2_000_000_000) }
            let status = try await performAPI(method: "GET",
                path: "/accounts/\(accountID)/pages/projects/\(projectName)/deployments/\(id)", token: token)
            guard let updated = status["result"] as? [String: Any], updated["id"] as? String == id else { break }
            result = updated
        }
        throw CloudflareProofingError.healthCheckFailed(projectName)
    }


    private func submitDeployment(
        token: String,
        accountID: String,
        projectName: String,
        manifest: [String: String]
    ) async throws {
        let boundary = "PhosBoundary-\(UUID().uuidString)"
        let multipart = try Self.buildDeploymentMultipart(boundary: boundary, manifest: manifest)
        guard let url = URL(string: "\(Self.apiBase)/accounts/\(accountID)/pages/projects/\(projectName)/deployments") else {
            throw CloudflareProofingError.invalidInput("invalid deployment url")
        }
        let resp = try await sendWithRetry(CloudflareHTTPRequest(
            method: "POST",
            url: url,
            headers: [
                "Authorization": "Bearer \(token)",
                "Content-Type": "multipart/form-data; boundary=\(boundary)"
            ],
            body: multipart
        ))
        let parsed = try parseCloudflareJSON(resp)
        try await waitForDeployment(token: token, accountID: accountID, projectName: projectName, response: parsed)
    }

    private func registerGallery(adminToken: String, config: CloudflareProofingConfig, payload: [String: Any]) async throws {
        _ = try await performAdminAPI(
            method: "POST",
            path: "/api/admin/galleries",
            adminToken: adminToken,
            config: config,
            jsonBody: payload
        )
    }

    private func fetchManifest(adminToken: String, config: CloudflareProofingConfig) async throws -> CloudManifestSnapshot {
        let json = try await performAdminAPI(
            method: "GET",
            path: "/api/admin/manifest",
            adminToken: adminToken,
            config: config
        )
        let problem = CloudflareProofingError.invalidInput(L10n.tr("在线相册清单不完整，已停止操作。请检查云端配置。"))
        guard let now = json["now"] as? TimeInterval, let revision = json["revision"] as? Int,
              let raw = json["entries"] as? [[String: Any]], let galleries = json["galleries"] as? [[String: Any]],
              let entries = try? JSONDecoder().decode([CloudManifestEntry].self, from: JSONSerialization.data(withJSONObject: raw)),
              Set(entries.map(\.path)).count == entries.count,
              entries.allSatisfy({ $0.path.hasPrefix("/") && !$0.path.contains("..") &&
                  $0.assetHash.count == 32 && ProofingExporter.isValidGalleryID($0.assetHash) }) else { throw problem }
        let groups = Dictionary(grouping: entries, by: \.galleryId)
        var expired: Set<String> = [], ids: Set<String> = []
        for row in galleries {
            guard let gid = row["galleryId"] as? String, ids.insert(gid).inserted,
                  let status = row["status"] as? String, ["active","locked","expired"].contains(status),
                  let exp = row["expiresAt"] as? TimeInterval, let count = row["fileCount"] as? Int else { throw problem }
            if status == "expired" || (exp > 0 && exp <= now) {
                expired.insert(gid)
            } else if count < 1 || groups[gid]?.count != count { throw problem }
        }
        guard Set(groups.keys).subtracting([Self.systemGalleryID]).isSubset(of: ids) else { throw problem }
        return CloudManifestSnapshot(now: now, entries: entries, expiredGalleryIDs: expired,
                                     revision: revision, galleryIDs: ids)
    }

    private func updateManifest(
        adminToken: String,
        config: CloudflareProofingConfig,
        lease: String,
        removeGalleryIds: [String],
        entries: [CloudManifestEntry]
    ) async throws {
        let entryDicts: [[String: Any]] = entries.map {
            [
                "path": $0.path,
                "galleryId": $0.galleryId,
                "assetHash": $0.assetHash,
                "sizeBytes": $0.sizeBytes
            ]
        }
        _ = try await performAdminAPI(
            method: "POST",
            path: "/api/admin/manifest",
            adminToken: adminToken,
            config: config,
            jsonBody: [
                "removeGalleryIds": removeGalleryIds,
                "lease": lease,
                "entries": entryDicts
            ]
        )
    }

    private func performAPI(
        method: String,
        path: String,
        token: String,
        jsonBody: Any? = nil
    ) async throws -> [String: Any] {
        guard let url = URL(string: "\(Self.apiBase)\(path)") else {
            throw CloudflareProofingError.invalidInput("invalid api url: \(path)")
        }
        var headers = ["Authorization": "Bearer \(token)"]
        var bodyData: Data? = nil
        if let jsonBody {
            headers["Content-Type"] = "application/json"
            bodyData = try JSONSerialization.data(withJSONObject: jsonBody, options: [])
        }
        let resp = try await sendWithRetry(CloudflareHTTPRequest(method: method, url: url, headers: headers, body: bodyData))
        return try parseCloudflareJSON(resp)
    }

    private func performAdminAPI(
        method: String,
        path: String,
        adminToken: String,
        config: CloudflareProofingConfig,
        jsonBody: Any? = nil
    ) async throws -> [String: Any] {
        guard config.isConfigured, let url = URL(string: "https://\(config.pagesSubdomain)\(path)"),
              url.host == config.pagesSubdomain, url.user == nil, url.password == nil, url.port == nil else {
            throw CloudflareProofingError.invalidInput("invalid worker url: \(path)")
        }
        var headers = ["Authorization": "Bearer \(adminToken)"]
        var bodyData: Data? = nil
        if let jsonBody {
            headers["Content-Type"] = "application/json"
            bodyData = try JSONSerialization.data(withJSONObject: jsonBody, options: [])
        }
        let resp = try await sendWithRetry(CloudflareHTTPRequest(method: method, url: url, headers: headers, body: bodyData))
        guard let json = try? JSONSerialization.jsonObject(with: resp.body) as? [String: Any] else {
            throw CloudflareProofingError.apiError(code: resp.statusCode, message: String(decoding: resp.body.prefix(240), as: UTF8.self))
        }
        guard (200...299).contains(resp.statusCode), (json["ok"] as? Bool) == true else {
            if resp.statusCode == 409 {
                throw CloudflareProofingError.invalidInput(L10n.tr("另一台设备正在更新相册，或清单已变化。请刷新后重试。"))
            }
            let msg = (json["error"] as? String) ?? (json["message"] as? String) ?? "HTTP \(resp.statusCode)"
            if resp.statusCode == 401 {
                throw CloudflareProofingError.invalidToken(L10n.tr("云端管理密钥校验失败，请重新运行「云端配置修复」。"))
            }
            throw CloudflareProofingError.apiError(code: resp.statusCode, message: msg)
        }
        return json
    }

    private func sendWithRetry(_ request: CloudflareHTTPRequest) async throws -> CloudflareHTTPResponse {
        var attempt = 0
        let maxRetries = 3
        while true {
            let resp: CloudflareHTTPResponse
            do {
                resp = try await transport.send(request)
            } catch let err as CloudflareProofingError {
                throw err
            } catch {
                throw CloudflareProofingError.networkError(error.localizedDescription)
            }
            let retryable = resp.statusCode == 429 || resp.statusCode == 502 || resp.statusCode == 503 || resp.statusCode == 504
            if retryable && attempt < maxRetries {
                attempt += 1
                var delaySeconds = pow(2.0, Double(attempt - 1)) * 0.8
                if let retryAfterRaw = resp.headerValue("Retry-After"),
                   let parsed = Double(retryAfterRaw.trimmingCharacters(in: .whitespaces)) {
                    delaySeconds = min(max(parsed, 0.2), 10.0)
                }
                try await retryDelay(UInt64(delaySeconds * 1_000_000_000))
                continue
            }
            return resp
        }
    }

    private func parseCloudflareJSON(_ resp: CloudflareHTTPResponse) throws -> [String: Any] {
        let json = (try? JSONSerialization.jsonObject(with: resp.body) as? [String: Any]) ?? [:]
        let success = (json["success"] as? Bool) == true
        if success && (200...299).contains(resp.statusCode) {
            return json
        }
        let errors = (json["errors"] as? [[String: Any]]) ?? []
        let firstCode = (errors.first?["code"] as? NSNumber)?.intValue ?? resp.statusCode
        let message = errors.compactMap { $0["message"] as? String }.joined(separator: "; ")
        let lowerMsg = message.lowercased()
        if resp.statusCode == 429 {
            throw CloudflareProofingError.rateLimited(message)
        }
        if lowerMsg.contains("verify") && lowerMsg.contains("email") {
            throw CloudflareProofingError.emailNotVerified(message)
        }
        if lowerMsg.contains("unverified") && lowerMsg.contains("email") {
            throw CloudflareProofingError.emailNotVerified(message)
        }
        if resp.statusCode == 401 || firstCode == 9109 || firstCode == 1000 {
            throw CloudflareProofingError.invalidToken(message)
        }
        if resp.statusCode == 403 || firstCode == 10000 || lowerMsg.contains("authentication error") {
            throw CloudflareProofingError.permissionDenied(message)
        }
        throw CloudflareProofingError.apiError(code: firstCode, message: message.isEmpty ? "HTTP \(resp.statusCode)" : message)
    }
}
