import Foundation
import Security
import CryptoKit

/// 密钥存储抽象：默认走 macOS Keychain，测试时可注入内存实现以避免权限弹窗。
protocol CloudflareSecretStore: Sendable {
    func save(_ secret: String, account: String) throws
    func load(account: String) -> String?
    func delete(account: String)
}

enum CloudflareSecretAccount {
    static let apiToken = "cf_api_token"
    static let adminToken = "admin_token"
}

enum CloudflareSecretError: LocalizedError {
    case keychainFailure(OSStatus)
    case encodingFailed

    var errorDescription: String? {
        switch self {
        case .keychainFailure(let status):
            return L10n.tr("无法读写系统钥匙串凭证（状态码：\(status)）。")
        case .encodingFailed:
            return L10n.tr("凭证编码失败。")
        }
    }
}

final class KeychainCloudflareSecretStore: CloudflareSecretStore, @unchecked Sendable {
    static let shared = KeychainCloudflareSecretStore()
    static let defaultService = "com.zeno.phos.cloud-proofing"
    // Production always requires Keychain. The injected, session-only
    // fallback is reserved for isolated tests and never stores a clear token.
    private let transientKey = SymmetricKey(size: .bits256)
    private let service: String
    private let fallbackURL: URL?
    private let forceKeychainFailure: Bool
    private let lock = NSLock()

    init(
        service: String = defaultService,
        fallbackURL: URL? = nil,
        forceKeychainFailure: Bool = false
    ) {
        self.service = service
        self.fallbackURL = fallbackURL
        self.forceKeychainFailure = forceKeychainFailure
    }

    func save(_ secret: String, account: String) throws {
        guard let data = secret.data(using: .utf8) else {
            throw CloudflareSecretError.encodingFailed
        }
        var status: OSStatus = errSecInteractionNotAllowed
        if !forceKeychainFailure {
            let query: [CFString: Any] = [
                kSecClass: kSecClassGenericPassword,
                kSecAttrService: service,
                kSecAttrAccount: account
            ]
            let value: [CFString: Any] = [kSecValueData: data]
            status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
            if status == errSecItemNotFound {
                var attrs = query
                attrs[kSecValueData] = data
                status = SecItemAdd(attrs as CFDictionary, nil)
            }
        }
        lock.lock()
        defer { lock.unlock() }
        if status == errSecSuccess {
            removeFallbackEntryLocked(account: account)
            return
        }
        guard fallbackURL != nil else { throw CloudflareSecretError.keychainFailure(status) }
        try saveFallbackEntryLocked(secret, account: account)
    }

    func load(account: String) -> String? {
        if !forceKeychainFailure {
            let query: [CFString: Any] = [
                kSecClass: kSecClassGenericPassword,
                kSecAttrService: service,
                kSecAttrAccount: account,
                kSecReturnData: true,
                kSecMatchLimit: kSecMatchLimitOne
            ]
            var result: AnyObject?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            if status == errSecSuccess, let data = result as? Data,
               let text = String(data: data, encoding: .utf8), !text.isEmpty {
                return text
            }
        }
        lock.lock()
        defer { lock.unlock() }
        return readFallbackDictLocked()[account]
    }

    func delete(account: String) {
        if !forceKeychainFailure {
            let query: [CFString: Any] = [
                kSecClass: kSecClassGenericPassword,
                kSecAttrService: service,
                kSecAttrAccount: account
            ]
            SecItemDelete(query as CFDictionary)
        }
        lock.lock()
        defer { lock.unlock() }
        removeFallbackEntryLocked(account: account)
    }

    private func readFallbackDictLocked() -> [String: String] {
        guard let fallbackURL, let bytes = try? Data(contentsOf: fallbackURL),
              let box = try? AES.GCM.SealedBox(combined: bytes),
              let clear = try? AES.GCM.open(box, using: transientKey),
              let dict = try? JSONDecoder().decode([String: String].self, from: clear) else { return [:] }
        return dict
    }

    private func saveFallbackEntryLocked(_ secret: String?, account: String) throws {
        guard let fallbackURL else { return }
        let fm = FileManager.default
        var dict = readFallbackDictLocked()
        dict[account] = secret
        if dict.isEmpty {
            if fm.fileExists(atPath: fallbackURL.path) { try fm.removeItem(at: fallbackURL) }
            return
        }
        let dir = fallbackURL.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let sealed = try AES.GCM.seal(JSONEncoder().encode(dict), using: transientKey).combined else {
            throw CloudflareSecretError.encodingFailed
        }
        try sealed.write(to: fallbackURL, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fallbackURL.path)
    }

    private func removeFallbackEntryLocked(account: String) {
        try? saveFallbackEntryLocked(nil, account: account)
    }
}

final class InMemoryCloudflareSecretStore: CloudflareSecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]

    func save(_ secret: String, account: String) throws {
        lock.lock()
        defer { lock.unlock() }
        storage[account] = secret
    }

    func load(account: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return storage[account]
    }

    func delete(account: String) {
        lock.lock()
        defer { lock.unlock() }
        storage.removeValue(forKey: account)
    }
}

struct CloudflareProofingConfig: Codable, Equatable, Sendable {
    var accountID: String = ""
    var accountName: String = ""
    var projectName: String = ""
    var pagesSubdomain: String = ""
    var customDomain: String = ""
    var zoneID: String = ""
    var d1DatabaseID: String = ""
    var d1DatabaseName: String = "phos-proofing-db"
    var defaultExpireDays: Int = 30
    var workerVersion: Int = 0
    var lastHealthCheckAt: Date? = nil
    var lastPublishedFileCount: Int = 0

    var activeHost: String {
        let trimmedCustom = customDomain.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedCustom.isEmpty ? pagesSubdomain.trimmingCharacters(in: .whitespacesAndNewlines) : trimmedCustom
    }

    var baseURLString: String {
        let host = activeHost
        guard !host.isEmpty else { return "" }
        return "https://\(host)"
    }

    static func validLabel(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= 63, value.first != "-", value.last != "-" else { return false }
        return value.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
    }

    var isConfigured: Bool {
        let suffix = ".pages.dev"
        let domain = String(pagesSubdomain.dropLast(suffix.count))
        return Self.validLabel(accountID) && Self.validLabel(projectName) && Self.validLabel(d1DatabaseID)
            && pagesSubdomain.hasSuffix(suffix) && Self.validLabel(domain)
            && (domain == projectName || domain.hasPrefix(projectName + "-"))
            && (customDomain.isEmpty || (customDomain.contains(".") && customDomain.utf8.count <= 253 &&
                customDomain.components(separatedBy: ".").allSatisfy(Self.validLabel)))
    }
}

enum CloudflareProofingStore {
    static let configDefaultsKey = "phos.cloudProofing.config.v1"

    static var stagingBaseDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Phos/CloudProofing/staging", isDirectory: true)
    }

    static var lanFeedbackDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Phos/CloudProofing/lan-feedback", isDirectory: true)
    }

    static func loadConfig(defaults: UserDefaults = .standard) -> CloudflareProofingConfig? {
        guard let data = defaults.data(forKey: configDefaultsKey) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(CloudflareProofingConfig.self, from: data)
    }

    static func saveConfig(_ config: CloudflareProofingConfig, defaults: UserDefaults = .standard) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(config) {
            defaults.set(data, forKey: configDefaultsKey)
        }
    }

    static func clearAll(
        defaults: UserDefaults = .standard,
        secretStore: CloudflareSecretStore = KeychainCloudflareSecretStore.shared
    ) {
        defaults.removeObject(forKey: configDefaultsKey)
        secretStore.delete(account: CloudflareSecretAccount.apiToken)
        secretStore.delete(account: CloudflareSecretAccount.adminToken)
    }

    static func randomBytes(count: Int) -> [UInt8] {
        guard count > 0 else { return [] }
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        if status == errSecSuccess { return bytes }
        for i in 0..<count {
            bytes[i] = UInt8.random(in: 0...255)
        }
        return bytes
    }

    static func randomHex(byteCount: Int) -> String {
        randomBytes(count: byteCount).map { String(format: "%02x", $0) }.joined()
    }

    static func randomBase62(length: Int) -> String {
        let alphabet = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
        guard length > 0 else { return "" }
        var out = ""
        out.reserveCapacity(length)
        while out.count < length {
            for b in randomBytes(count: max(length - out.count, 16)) {
                // Reject >= 248 to eliminate modulo bias (248 = 62 * 4)
                guard b < 248 else { continue }
                out.append(alphabet[Int(b) % alphabet.count])
                if out.count >= length { break }
            }
        }
        return out
    }

    static func sha256Hex(_ text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func normalizedPasscodeHash(_ passcode: String?) -> String {
        let trimmed = (passcode ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return sha256Hex(trimmed)
    }
}
