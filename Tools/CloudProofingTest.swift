import Foundation
import AppKit
import CryptoKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import InteractionKit

private final class SyncBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T

    init(_ value: T) {
        self.value = value
    }

    func withLock<R>(_ body: (inout T) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

private final class MockCloudflareTransport: CloudflareHTTPTransport, @unchecked Sendable {
    private let box = SyncBox<[CloudflareHTTPRequest]>([])
    private let handler: @Sendable (CloudflareHTTPRequest, Int) async throws -> CloudflareHTTPResponse

    init(_ handler: @escaping @Sendable (CloudflareHTTPRequest, Int) async throws -> CloudflareHTTPResponse) {
        self.handler = handler
    }

    func send(_ request: CloudflareHTTPRequest) async throws -> CloudflareHTTPResponse {
        let index = box.withLock { reqs -> Int in
            let i = reqs.count
            reqs.append(request)
            return i
        }
        return try await handler(request, index)
    }

    func recordedRequests() -> [CloudflareHTTPRequest] {
        box.withLock { $0 }
    }
}

private func jsonResp(_ obj: Any, status: Int = 200, headers: [String: String] = [:]) -> CloudflareHTTPResponse {
    let data = (try? JSONSerialization.data(withJSONObject: obj, options: [])) ?? Data("{}".utf8)
    var h = headers
    h["Content-Type"] = "application/json"
    return CloudflareHTTPResponse(statusCode: status, headers: h, body: data)
}

private func writeTestJPEG(to url: URL, width: Int = 320, height: Int = 240, fill: (UInt8, UInt8, UInt8) = (120, 150, 180)) throws {
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    for y in 0..<height {
        for x in 0..<width {
            let o = (y * width + x) * 4
            bytes[o] = UInt8((Int(fill.0) + x) % 255)
            bytes[o + 1] = UInt8((Int(fill.1) + y) % 255)
            bytes[o + 2] = fill.2
            bytes[o + 3] = 255
        }
    }
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let cg = ctx.makeImage()!
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
    guard CGImageDestinationFinalize(dest) else {
        throw NSError(domain: "CloudProofingTest", code: 1)
    }
}

@main
struct CloudProofingTest {
    @MainActor
    static func main() async throws {
        var passed = 0
        var failed = 0
        func check(_ cond: Bool, _ msg: String) {
            if cond { passed += 1; print("PASS: \(msg)") }
            else { failed += 1; print("FAIL: \(msg)") }
            fflush(stdout)
        }

        // 1. BLAKE3 official test vectors + streaming consistency + Cloudflare asset hash
        check(
            Blake3.hashHex(Data()) == "af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262",
            "BLAKE3 empty vector"
        )
        check(
            Blake3.hashHex(Data([0x00])) == "2d3adedff11b61f14c886e35afa036736dcd87a74d27b5c1510225d0f592e213",
            "BLAKE3 1-byte [0x00] vector"
        )
        check(
            Blake3.hashHex(Data([0, 1, 2])) == "e1be4d7a8ab5560aa4199eea339849ba8e293d55ca0a81006726d184519e647f",
            "BLAKE3 3-byte [0,1,2] vector"
        )
        let bytes1025 = Data((0..<1025).map { UInt8($0 % 251) })
        check(
            Blake3.hashHex(bytes1025) == "d00278ae47eb27b34faecf67b4fe263f82d5412916c1ffd97c8cb7fb814b8444",
            "BLAKE3 1025-byte cross-chunk vector"
        )

        var streamingOK = true
        for length in [0, 1, 64, 1024, 1025, 2048, 2049, 4096, 10_000] {
            let payload = Data((0..<length).map { UInt8($0 % 251) })
            let oneShot = Blake3.hashHex(payload)
            var h = Blake3.Hasher()
            var offset = 0
            while offset < payload.count {
                let end = min(offset + 73, payload.count)
                h.update(payload.subdata(in: offset..<end))
                offset = end
            }
            let streamed = h.finalize().map { String(format: "%02x", $0) }.joined()
            if oneShot != streamed { streamingOK = false }
        }
        check(streamingOK, "BLAKE3 streaming matches one-shot across chunk boundaries")

        let sampleData = Data("hello cloudflare pages".utf8)
        let h1 = Blake3.cloudflarePagesAssetHash(data: sampleData, pathExtension: ".HTML")
        let h2 = Blake3.cloudflarePagesAssetHash(data: sampleData, pathExtension: "html")
        let expectedAsset = String(Blake3.hashHex(sampleData.base64EncodedData() + Data("html".utf8)).prefix(32))
        check(h1.count == 32 && h1 == h2 && h1 == expectedAsset, "BLAKE3 Cloudflare Pages 32-hex asset hash rule")

        // 2. Pre-filled Token URL
        let fullTokenURL = CloudflareProofingClient.prefilledTokenURL(includeDNS: true).absoluteString
        let decodedFull = fullTokenURL.removingPercentEncoding ?? ""
        check(
            decodedFull.contains("\"key\":\"page\"")
            && !decodedFull.contains("\"key\":\"pages\"")
            && decodedFull.contains("\"key\":\"d1\"")
            && decodedFull.contains("\"key\":\"account_settings\"")
            && decodedFull.contains("\"key\":\"zone\"")
            && decodedFull.contains("\"key\":\"dns\"")
            && fullTokenURL.contains("accountId=*")
            && fullTokenURL.contains("zoneId=all")
            && fullTokenURL.contains("name=Phos-Client-Proofing"),
            "Prefilled token URL (full, singular 'page' key)"
        )
        let baseTokenURL = CloudflareProofingClient.prefilledTokenURL(includeDNS: false).absoluteString
        let decodedBase = baseTokenURL.removingPercentEncoding ?? ""
        check(!decodedBase.contains("\"key\":\"dns\"") && !decodedBase.contains("\"key\":\"zone\""),
              "Prefilled token URL (minimal without DNS)")

        // 3. Bootstrap (create + idempotent re-run) + unverified email error
        let secrets = InMemoryCloudflareSecretStore()
        struct BootstrapMockState {
            var d1Created = 0
            var pagesCreated = 0
            var pagesPatched = 0
            var schemaCount = 0
            var d1Exists = false
            var pagesExists = false
        }
        let bsState = SyncBox(BootstrapMockState())
        let bootstrapTransport = MockCloudflareTransport { req, _ in
            let p = req.url.path
            if p == "/user/tokens/verify" || p == "/client/v4/user/tokens/verify" {
                return jsonResp(["success": true, "result": ["status": "active"]])
            }
            if p == "/client/v4/accounts" {
                return jsonResp(["success": true, "result": [["id": "acc123", "name": "Demo Studio"]]])
            }
            if p == "/client/v4/accounts/acc123/d1/database" && req.method == "GET" {
                let ex = bsState.withLock { $0.d1Exists }
                return jsonResp(["success": true, "result": ex ? [["uuid": "db-uuid-1", "name": "phos-proofing-db"]] : []])
            }
            if p == "/client/v4/accounts/acc123/d1/database" && req.method == "POST" {
                bsState.withLock { $0.d1Exists = true; $0.d1Created += 1 }
                return jsonResp(["success": true, "result": ["uuid": "db-uuid-1", "name": "phos-proofing-db"]])
            }
            if p == "/client/v4/accounts/acc123/d1/database/db-uuid-1/query" && req.method == "POST" {
                bsState.withLock { $0.schemaCount += 1 }
                return jsonResp(["success": true, "result": []])
            }
            if p.hasPrefix("/client/v4/accounts/acc123/pages/projects/") && req.method == "GET" && !p.hasSuffix("/upload-token") {
                let ex = bsState.withLock { $0.pagesExists }
                if ex {
                    let name = String(p.split(separator: "/").last!)
                    return jsonResp(["success": true, "result": ["name": name, "subdomain": "\(name).pages.dev"]])
                }
                return jsonResp(["success": false, "errors": [["code": 8000007, "message": "Project not found"]]], status: 404)
            }
            if p == "/client/v4/accounts/acc123/pages/projects" && req.method == "POST" {
                bsState.withLock { $0.pagesExists = true; $0.pagesCreated += 1 }
                let body = (try? JSONSerialization.jsonObject(with: req.body ?? Data()) as? [String: Any]) ?? [:]
                let name = (body["name"] as? String) ?? "phos-proofing-test"
                return jsonResp(["success": true, "result": ["name": name, "subdomain": "\(name).pages.dev"]])
            }
            if p.hasPrefix("/client/v4/accounts/acc123/pages/projects/") && req.method == "PATCH" {
                bsState.withLock { $0.pagesPatched += 1 }
                let name = String(p.split(separator: "/").last!)
                return jsonResp(["success": true, "result": ["name": name, "subdomain": "\(name).pages.dev"]])
            }
            if p.hasSuffix("/upload-token") {
                return jsonResp(["success": true, "result": ["jwt": "mock-jwt"]])
            }
            if p == "/client/v4/pages/assets/check-missing" {
                return jsonResp(["success": true, "result": []])
            }
            if p == "/client/v4/pages/assets/upload" || p == "/client/v4/pages/assets/upsert-hashes" {
                return jsonResp(["success": true, "result": []])
            }
            if p.hasSuffix("/deployments") && req.method == "POST" {
                return jsonResp(["success": true, "result": ["id": "dep-1", "latest_stage": ["name": "deploy", "status": "success"]]])
            }
            if p == "/api/health" {
                return jsonResp(["ok": true, "version": CloudflareProofingWorkerTemplate.workerVersion])
            }
            if p == "/api/admin/manifest" {
                return jsonResp(["ok": true, "now": 100, "revision": 7, "entries": [
                    ["path": "/g/keep/old.bin", "galleryId": "keep", "assetHash": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "sizeBytes": 10]
                ], "galleries": [["galleryId": "keep", "status": "locked", "expiresAt": 99999, "fileCount": 1]]])
            }
            if p == "/api/admin/deployment" { return jsonResp(["ok": true]) }
            return jsonResp(["success": false, "errors": [["code": 404, "message": "unexpected \(req.method) \(p)"]]], status: 404)
        }
        let bootstrapClient = CloudflareProofingClient(
            transport: bootstrapTransport,
            retryDelay: { _ in },
            healthPollAttempts: 2,
            healthPollDelayNS: 0
        )
        let accounts = try await bootstrapClient.verifyTokenAndListAccounts(token: "tok-123")
        let cfg1 = try await bootstrapClient.bootstrap(token: "tok-123", account: accounts[0], secretStore: secrets)
        let savedAdmin1 = secrets.load(account: CloudflareSecretAccount.adminToken) ?? ""
        let cfg2 = try await bootstrapClient.bootstrap(token: "tok-123", account: accounts[0], existingConfig: cfg1, secretStore: secrets)
        let savedAdmin2 = secrets.load(account: CloudflareSecretAccount.adminToken) ?? ""
        let bsSnap = bsState.withLock { $0 }
        check(
            cfg1.isConfigured
            && bsSnap.d1Created == 1
            && bsSnap.pagesCreated == 1
            && bsSnap.pagesPatched == 1
            && bsSnap.schemaCount == CloudflareProofingWorkerTemplate.d1SchemaStatements.count * 2
            && !savedAdmin1.isEmpty
            && savedAdmin1 == savedAdmin2
            && cfg1.projectName == cfg2.projectName
            && bootstrapTransport.recordedRequests().contains {
                $0.url.path.hasSuffix("/deployments") && String(decoding: $0.body ?? Data(), as: UTF8.self).contains("/g/keep/old.bin")
            },
            "Bootstrap 7-step flow & idempotent re-run"
        )

        // Unverified email detection
        let unverifiedTransport = MockCloudflareTransport { _, _ in
            jsonResp(["success": false, "errors": [["code": 1001, "message": "Please verify your email address before creating D1"]]], status: 403)
        }
        let unverifiedClient = CloudflareProofingClient(transport: unverifiedTransport, retryDelay: { _ in })
        var caughtUnverified = false
        do {
            _ = try await unverifiedClient.verifyTokenAndListAccounts(token: "tok")
        } catch CloudflareProofingError.emailNotVerified {
            caughtUnverified = true
        } catch {}
        check(caughtUnverified, "Unverified email error mapped clearly")

        // 4. publishGallery: incremental upload + expired pruning + 429 retry + multipart contract + quota guard
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("phos-cloud-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let galleryDir = tmp.appendingPathComponent("gallery", isDirectory: true)
        let thumbsDir = galleryDir.appendingPathComponent("thumbs", isDirectory: true)
        try FileManager.default.createDirectory(at: thumbsDir, withIntermediateDirectories: true)
        try Data("<html>ok</html>".utf8).write(to: galleryDir.appendingPathComponent("index.html"))
        try Data("JPG_ONE".utf8).write(to: thumbsDir.appendingPathComponent("001.jpg"))
        try Data("JPG_TWO".utf8).write(to: thumbsDir.appendingPathComponent("002.jpg"))
        let jpg1Hash = Blake3.cloudflarePagesAssetHash(data: Data("JPG_ONE".utf8), pathExtension: "jpg")
        let jpg2Hash = Blake3.cloudflarePagesAssetHash(data: Data("JPG_TWO".utf8), pathExtension: "jpg")

        struct PubMockState {
            var uploadAttempt429 = 0
            var uploadedKeys: [String] = []
            var checkedHashes: [String] = []
            var uploadedBytes = Data()
            var deploymentMultipart = ""
            var registeredGalleryBody: [String: Any] = [:]
            var updatedManifestBody: [String: Any] = [:]
        }
        let pubBox = SyncBox(PubMockState())
        let publishTransport = MockCloudflareTransport { req, _ in
            let p = req.url.path
            if p == "/api/admin/manifest" && req.method == "GET" {
                return jsonResp([
                    "ok": true,
                    "now": 2000, "revision": 5,
                    "entries": [
                        ["path": "/g/active-slug/index.html", "galleryId": "active-old", "assetHash": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "sizeBytes": 100],
                        ["path": "/g/expired-slug/index.html", "galleryId": "expired-old", "assetHash": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", "sizeBytes": 100]
                    ],
                    "galleries": [
                        ["galleryId": "active-old", "status": "active", "expiresAt": 99999, "fileCount": 1],
                        ["galleryId": "expired-old", "status": "active", "expiresAt": 1000, "fileCount": 1]
                    ]
                ])
            }
            if p.hasSuffix("/upload-token") {
                return jsonResp(["success": true, "result": ["jwt": "upload-jwt"]])
            }
            if p == "/client/v4/pages/assets/check-missing" {
                // Simulate jpg1 already cached, only jpg2 missing
                let hashes = try JSONDecoder().decode([String: [String]].self, from: req.body!)["hashes"]!
                pubBox.withLock { $0.checkedHashes = hashes }
                return jsonResp(["success": true, "result": [hashes[5]]])
            }
            if p == "/client/v4/pages/assets/upload" {
                let isFirst = pubBox.withLock { st -> Bool in
                    st.uploadAttempt429 += 1
                    return st.uploadAttempt429 == 1
                }
                if isFirst {
                    return jsonResp(["success": false, "errors": [["code": 429, "message": "Too Many Requests"]]], status: 429, headers: ["Retry-After": "1"])
                }
                let arr = (try? JSONSerialization.jsonObject(with: req.body ?? Data()) as? [[String: Any]]) ?? []
                pubBox.withLock { st in
                    st.uploadedKeys = arr.compactMap { $0["key"] as? String }
                    st.uploadedBytes = Data(base64Encoded: arr.first?["value"] as? String ?? "") ?? Data()
                }
                return jsonResp(["success": true, "result": []])
            }
            if p == "/client/v4/pages/assets/upsert-hashes" {
                return jsonResp(["success": true, "result": []])
            }
            if p.hasSuffix("/deployments") && req.method == "POST" {
                let mp = String(decoding: req.body ?? Data(), as: UTF8.self)
                pubBox.withLock { $0.deploymentMultipart = mp }
                return jsonResp(["success": true, "result": ["id": "dep-pub", "latest_stage": ["name": "deploy", "status": "success"]]])
            }
            if p == "/api/admin/deployment" { return jsonResp(["ok": true]) }
            if p == "/api/admin/galleries" && req.method == "POST" {
                let body = (try? JSONSerialization.jsonObject(with: req.body ?? Data()) as? [String: Any]) ?? [:]
                pubBox.withLock { $0.registeredGalleryBody = body }
                return jsonResp(["ok": true])
            }
            if p == "/api/admin/manifest" && req.method == "POST" {
                let body = (try? JSONSerialization.jsonObject(with: req.body ?? Data()) as? [String: Any]) ?? [:]
                pubBox.withLock { $0.updatedManifestBody = body }
                return jsonResp(["ok": true])
            }
            return jsonResp(["success": false], status: 404)
        }
        let pubClient = CloudflareProofingClient(transport: publishTransport, retryDelay: { _ in })
        let published = try await pubClient.publishGallery(
            token: "tok",
            adminToken: "adm",
            config: cfg1,
            galleryDir: galleryDir,
            galleryID: "aabbccdd1122",
            title: "婚礼选片",
            photoCount: 2,
            expireDays: 14,
            passcode: "2468",
            clientSecret: String(repeating: "1", count: 32),
            slug: "AbCdEf123456789012345678"
        )
        let pubSnap = pubBox.withLock { $0 }
        let manifestHeaderOK = pubSnap.deploymentMultipart.contains("Content-Disposition: form-data; name=\"manifest\"\r\n\r\n")
            && !pubSnap.deploymentMultipart.contains("name=\"manifest\"; filename=")
            && pubSnap.deploymentMultipart.contains("name=\"_worker.js\"; filename=\"_worker.js\"")
            && pubSnap.deploymentMultipart.contains("name=\"_routes.json\"; filename=\"_routes.json\"")
            && pubSnap.deploymentMultipart.contains("name=\"_headers\"; filename=\"_headers\"")
        let keptActive = pubSnap.deploymentMultipart.contains("/g/active-slug/index.html")
        let droppedExpired = !pubSnap.deploymentMultipart.contains("/g/expired-slug/index.html")
        let prunedRecorded = (pubSnap.updatedManifestBody["removeGalleryIds"] as? [String])?.contains("expired-old") == true
        let passcodeHashed = (pubSnap.registeredGalleryBody["passcodeHash"] as? String) == CloudflareProofingStore.sha256Hex("2468")
        check(
            pubSnap.uploadAttempt429 == 2
            && pubSnap.checkedHashes.count == 7
            && pubSnap.checkedHashes.last == String(repeating: "a", count: 32)
            && !pubSnap.checkedHashes.contains(String(repeating: "b", count: 32))
            && pubSnap.uploadedKeys == [pubSnap.checkedHashes[5]]
            && !pubSnap.uploadedKeys.contains(pubSnap.checkedHashes[4])
            && !pubSnap.checkedHashes.contains(jpg1Hash)
            && !pubSnap.checkedHashes.contains(jpg2Hash)
            && Blake3.cloudflarePagesAssetHash(data: pubSnap.uploadedBytes, pathExtension: "bin") == pubSnap.checkedHashes[5]
            && manifestHeaderOK
            && keptActive
            && droppedExpired
            && prunedRecorded
            && passcodeHashed
            && published.prunedExpiredGalleryIDs == ["expired-old"],
            "publishGallery incremental upload, 429 retry, expired pruning, multipart contract & passcode hash (att=\(pubSnap.uploadAttempt429) keys=\(pubSnap.uploadedKeys.count) mp=\(manifestHeaderOK) kept=\(keptActive) drop=\(droppedExpired) prune=\(prunedRecorded) pass=\(passcodeHashed))"
        )

        let albumKey = SymmetricKey(data: Data(base64Encoded: pubSnap.registeredGalleryBody["assetKey"] as! String)!)
        let sealed = try AES.GCM.SealedBox(combined: pubSnap.uploadedBytes)
        let opened = try AES.GCM.open(sealed, using: albumKey, authenticating: Data("/g/AbCdEf123456789012345678/thumbs/002.jpg.bin".utf8))
        check(opened == Data("JPG_TWO".utf8) && pubSnap.uploadedBytes != opened,
              "Only the missing encrypted preview is uploaded with its numbered path")
        // Quota exceeded check
        let hugeTransport = MockCloudflareTransport { req, _ in
            if req.url.path == "/api/admin/manifest" {
                let entries = (0..<19_800).map { i in
                    ["path": "/g/old/thumbs/\(i).jpg", "galleryId": "old-big", "assetHash": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "sizeBytes": 10]
                }
                return jsonResp(["ok": true, "now": 100, "revision": 3, "entries": entries, "galleries": [["galleryId": "old-big", "status": "active", "expiresAt": 99999, "fileCount": 19_800]]])
            }
            return jsonResp(["success": false], status: 500)
        }
        let hugeClient = CloudflareProofingClient(transport: hugeTransport, retryDelay: { _ in })
        var caughtQuota = false
        do {
            _ = try await hugeClient.publishGallery(
                token: "tok", adminToken: "adm", config: cfg1, galleryDir: galleryDir,
                galleryID: "aabbccdd9999", title: "满额", photoCount: 2, expireDays: 7,
                passcode: "", clientSecret: String(repeating: "a", count: 32), slug: "SlugOverQuota12345678901"
            )
        } catch CloudflareProofingError.quotaExceeded {
            caughtQuota = true
        } catch {}
        check(caughtQuota, "Quota exceeded (>19,800 files) blocked safely")

        // checkMissingAssets & upsertHashes split into batches of 2000
        let batchSizesBox = SyncBox<[Int]>([])
        let upsertSizesBox = SyncBox<[Int]>([])
        let batchTransport = MockCloudflareTransport { req, _ in
            let body = (try? JSONSerialization.jsonObject(with: req.body ?? Data()) as? [String: Any]) ?? [:]
            let hashes = (body["hashes"] as? [String]) ?? []
            if req.url.path == "/client/v4/pages/assets/check-missing" {
                batchSizesBox.withLock { $0.append(hashes.count) }
                return jsonResp(["success": true, "result": Array(hashes.prefix(2))])
            }
            if req.url.path == "/client/v4/pages/assets/upsert-hashes" {
                upsertSizesBox.withLock { $0.append(hashes.count) }
                return jsonResp(["success": true, "result": []])
            }
            return jsonResp(["success": false], status: 404)
        }
        let batchClient = CloudflareProofingClient(transport: batchTransport, retryDelay: { _ in })
        let hashes2500 = (0..<2500).map { String(format: "%032x", $0) }
        let mergedMissing = try await batchClient.checkMissingAssets(jwt: "jwt-b", hashes: hashes2500)
        try await batchClient.upsertHashes(jwt: "jwt-b", hashes: hashes2500)
        check(
            batchSizesBox.withLock { $0 } == [2000, 500]
            && upsertSizesBox.withLock { $0 } == [2000, 500]
            && mergedMissing.count == 4,
            "checkMissingAssets & upsertHashes split 2,500 hashes into [2000, 500] batches"
        )

        // 5. bindCustomDomain calls Pages domain API + DNS CNAME API
        let dnsTransport = MockCloudflareTransport { req, _ in
            if req.url.path.hasSuffix("/pages/projects/\(cfg1.projectName)/domains") && req.method == "POST" {
                return jsonResp(["success": true, "result": ["name": "pick.example.com"]])
            }
            if req.url.path == "/client/v4/zones/zone-1/dns_records" && req.method == "GET" {
                return jsonResp(["success": true, "result": []])
            }
            if req.url.path == "/client/v4/zones/zone-1/dns_records" && req.method == "POST" {
                return jsonResp(["success": true, "result": ["id": "rec-1"]])
            }
            return jsonResp(["success": false], status: 404)
        }
        let dnsClient = CloudflareProofingClient(transport: dnsTransport, retryDelay: { _ in })
        let updatedCfg = try await dnsClient.bindCustomDomain(
            token: "tok",
            config: cfg1,
            zone: CloudflareZone(id: "zone-1", name: "example.com", status: "active"),
            subdomain: "pick"
        )
        let dnsReqs = dnsTransport.recordedRequests()
        let cnameBody = dnsReqs.last.flatMap { try? JSONSerialization.jsonObject(with: $0.body ?? Data()) as? [String: Any] } ?? [:]
        check(
            updatedCfg.customDomain == "pick.example.com"
            && dnsReqs.count == 3
            && (cnameBody["type"] as? String) == "CNAME"
            && (cnameBody["proxied"] as? Bool) == true
            && (cnameBody["content"] as? String) == cfg1.pagesSubdomain,
            "bindCustomDomain adds Pages domain and proxied CNAME record"
        )

        // 6. removeGalleries order: manifest -> deployment -> DELETE /api/admin/galleries
        let rmOrderBox = SyncBox<[String]>([])
        let rmTransport = MockCloudflareTransport { req, _ in
            let p = req.url.path
            if p == "/api/admin/manifest" {
                rmOrderBox.withLock { $0.append("manifest") }
                return jsonResp([
                    "ok": true, "now": 100, "revision": 4,
                    "entries": [
                        ["path": "/g/keep/index.html", "galleryId": "keep-id", "assetHash": "cccccccccccccccccccccccccccccccc", "sizeBytes": 10],
                        ["path": "/g/drop/index.html", "galleryId": "drop-id", "assetHash": "dddddddddddddddddddddddddddddddd", "sizeBytes": 10]
                    ],
                    "galleries": ["keep-id","drop-id"].map { ["galleryId": $0, "status": "active", "expiresAt": 99999, "fileCount": 1] as [String:Any] }
                ])
            }
            if p.hasSuffix("/upload-token") { return jsonResp(["success": true, "result": ["jwt": "j"]]) }
            if p == "/client/v4/pages/assets/check-missing" { return jsonResp(["success": true, "result": []]) }
            if p.hasSuffix("/deployments") {
                rmOrderBox.withLock { $0.append("deploy") }
                return jsonResp(["success": true, "result": ["id": "dep-rm", "latest_stage": ["name": "deploy", "status": "success"]]])
            }
            if p == "/api/admin/deployment" { return jsonResp(["ok": true]) }
            if p == "/api/admin/galleries" && req.method == "DELETE" {
                rmOrderBox.withLock { $0.append("delete") }
                return jsonResp(["ok": true])
            }
            return jsonResp(["success": false], status: 404)
        }
        let rmClient = CloudflareProofingClient(transport: rmTransport, retryDelay: { _ in })
        _ = try await rmClient.removeGalleries(token: "tok", adminToken: "adm", config: cfg1, galleryIDs: ["drop-id"])
        check(rmOrderBox.withLock { $0 } == ["manifest", "deploy", "delete"], "removeGalleries executes deploy before D1 delete")

        // 7. End-to-end ProofingLANServer on 127.0.0.1
        let lanPhotosDir = tmp.appendingPathComponent("lan-photos", isDirectory: true)
        let mapDir = tmp.appendingPathComponent("maps", isDirectory: true)
        try FileManager.default.createDirectory(at: lanPhotosDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: mapDir, withIntermediateDirectories: true)
        let p1 = lanPhotosDir.appendingPathComponent("a.jpg")
        try writeTestJPEG(to: p1, width: 320, height: 240)
        let p1Item = PhotoItem(id: PhotoItem.stableID(for: p1), url: p1, rating: 0, picked: false)

        let lanStage = tmp.appendingPathComponent("lan-stage", isDirectory: true)
        let lanRes = try ProofingExporter.export(
            items: [p1Item],
            to: lanStage,
            options: ProofingOptions(title: "LAN 测试", includeWatermark: false),
            mappingDirectory: mapDir,
            onlineConfig: ProofingOnlineConfig(
                mode: .lan,
                apiBase: "./api",
                clientSecret: "lan-sec-1",
                passcodeRequired: true,
                allowDownloadOriginal: true,
                enableServiceWorker: false
            ),
            galleryIDOverride: "deadbeef1234"
        )
        let lanHTML = try String(contentsOf: lanRes.indexHTMLURL, encoding: .utf8)
        check(
            !lanHTML.contains("http://") && !lanHTML.contains("https://") && !lanHTML.contains("//cdn")
            && lanHTML.contains("original/") && lanHTML.contains("passGate"),
            "LAN HTML template stays self-contained with original download & passcode gate"
        )

        let bigOriginalURL = tmp.appendingPathComponent("orig_001.jpg")
        let bigOriginalBytes = Data((0..<(220 * 1024)).map { UInt8($0 % 251) })
        try bigOriginalBytes.write(to: bigOriginalURL)

        let callbackBox = SyncBox<[ProofingClientSelection]>([])
        let lanServer = ProofingLANServer(
            galleryID: lanRes.galleryID,
            title: "LAN 测试",
            galleryDirectory: lanRes.galleryDirectory,
            sessionToken: "tok0123456789abc",
            clientSecret: "lan-sec-1",
            passcodeHash: CloudflareProofingStore.sha256Hex("8888"),
            originalDownloadFiles: ["001": bigOriginalURL],
            feedbackPersistenceURL: tmp.appendingPathComponent("lan-fb.json"),
            onFeedbackUpdated: { rows in
                callbackBox.withLock { $0 = rows }
            }
        )
        let port = try await lanServer.start(preferredPort: 0, bindLoopbackOnly: true)
        defer { lanServer.stop() }
        let base = "http://127.0.0.1:\(port)"
        let urlSession = URLSession(configuration: .ephemeral)

        let (_, noTokResp) = try await urlSession.data(from: URL(string: "\(base)/")!)
        let root = "\(base)/s/tok0123456789abc/"
        let rootURL = URL(string: root)!
        let (gateData, gateResponse) = try await urlSession.data(from: rootURL)
        let (_, lockedThumb) = try await urlSession.data(from: rootURL.appendingPathComponent("thumbs/001.jpg"))
        let (_, lockedOriginal) = try await urlSession.data(from: rootURL.appendingPathComponent("original/001"))
        var noPassReq = URLRequest(url: URL(string: "\(root)api/feedback?g=\(lanRes.galleryID)")!)
        noPassReq.setValue("lan-sec-1", forHTTPHeaderField: "X-Phos-Client")
        let (_, noPassResp) = try await urlSession.data(for: noPassReq)
        var wrongPassReq = URLRequest(url: rootURL.appendingPathComponent("unlock"))
        wrongPassReq.httpMethod = "POST"
        wrongPassReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        wrongPassReq.httpBody = try JSONSerialization.data(withJSONObject: ["passcode": "0000"])
        let (_, wrongPassResp) = try await urlSession.data(for: wrongPassReq)
        var right = wrongPassReq
        right.httpBody = try JSONSerialization.data(withJSONObject: ["passcode": "8888"])
        let (_, unlocked) = try await urlSession.data(for: right)
        let gate = String(decoding: gateData, as: UTF8.self)
        check((gateResponse as? HTTPURLResponse)?.statusCode == 200 && gate.contains("passGate") &&
              !gate.contains("window.PHOS_DATA") && !gate.contains("lan-sec-1") && !gate.contains("LAN 测试") &&
              (lockedThumb as? HTTPURLResponse)?.statusCode == 401 &&
              (lockedOriginal as? HTTPURLResponse)?.statusCode == 401 &&
              (unlocked as? HTTPURLResponse)?.statusCode == 200,
              "A locked LAN gallery protects page data, previews and full-size JPEGs")
        let (homeData, homeResp) = try await urlSession.data(from: URL(string: "\(base)/s/tok0123456789abc/")!)
        let (_, thumbResp) = try await urlSession.data(from: URL(string: "\(base)/s/tok0123456789abc/thumbs/001.jpg")!)
        let (_, traversalResp) = try await urlSession.data(from: URL(string: "\(base)/s/tok0123456789abc/thumbs/..%2findex.html")!)
        var postReq = URLRequest(url: URL(string: "\(base)/s/tok0123456789abc/api/feedback")!)
        postReq.httpMethod = "POST"
        postReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        postReq.setValue("lan-sec-1", forHTTPHeaderField: "X-Phos-Client")
        postReq.httpBody = try JSONSerialization.data(withJSONObject: [
            "galleryId": lanRes.galleryID,
            "clientSecret": "lan-sec-1",
            "items": [["id": "001", "picked": true, "rating": 5, "note": "现场锁定"]]
        ])
        let (_, postResp) = try await urlSession.data(for: postReq)

        var getPassReq = URLRequest(url: URL(string: "\(base)/s/tok0123456789abc/api/feedback?g=\(lanRes.galleryID)")!)
        getPassReq.setValue("lan-sec-1", forHTTPHeaderField: "X-Phos-Client")
        let (getData, getResp) = try await urlSession.data(for: getPassReq)
        let getJSON = (try? JSONSerialization.jsonObject(with: getData) as? [String: Any]) ?? [:]
        let getItems = (getJSON["items"] as? [[String: Any]]) ?? []

        let (origData, origResp) = try await urlSession.data(from: URL(string: "\(base)/s/tok0123456789abc/original/001")!)
        let contentDisp = (origResp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition") ?? ""

        let cbCount = callbackBox.withLock { $0.count }

        check(
            (noTokResp as? HTTPURLResponse)?.statusCode == 403
            && (homeResp as? HTTPURLResponse)?.statusCode == 200
            && String(decoding: homeData, as: UTF8.self).contains("window.PHOS_DATA")
            && (thumbResp as? HTTPURLResponse)?.statusCode == 200
            && (traversalResp as? HTTPURLResponse)?.statusCode != 200
            && (noPassResp as? HTTPURLResponse)?.statusCode == 401
            && (wrongPassResp as? HTTPURLResponse)?.statusCode == 403
            && (postResp as? HTTPURLResponse)?.statusCode == 200
            && (getResp as? HTTPURLResponse)?.statusCode == 200
            && getItems.count == 1
            && cbCount == 1
            && origData == bigOriginalBytes
            && contentDisp.contains("attachment"),
            "ProofingLANServer end-to-end (auth, traversal, passcode, feedback, streaming original)"
        )

        // 8. Cloud HTML template + AppState.importProofingSelections + undoLastClientMarks
        let cloudStage = tmp.appendingPathComponent("cloud-stage", isDirectory: true)
        let cloudRes = try ProofingExporter.export(
            items: [p1Item],
            to: cloudStage,
            options: ProofingOptions(title: "云端测试", includeWatermark: false),
            mappingDirectory: mapDir,
            onlineConfig: ProofingOnlineConfig(
                mode: .cloud,
                apiBase: "/api",
                clientSecret: String(repeating: "9", count: 32),
                passcodeRequired: false,
                allowDownloadOriginal: false,
                enableServiceWorker: true
            ),
            galleryIDOverride: "cafebabe5678"
        )
        let cloudHTML = try String(contentsOf: cloudRes.indexHTMLURL, encoding: .utf8)
        check(
            !cloudHTML.contains("http://") && !cloudHTML.contains("https://") && !cloudHTML.contains("//cdn")
            && cloudHTML.contains("navigator.serviceWorker.register('/sw.js')")
            && cloudHTML.contains("/feedback")
            && cloudHTML.contains("dirtyIds")
            && cloudHTML.contains("SYNC_CHUNK"),
            "Cloud HTML template self-contained with SW progressive enhancement & incremental chunked sync"
        )

        if let root = ProcessInfo.processInfo.environment["PHOS_CLOUD_TEST_OUTPUT"] {
            try await captureFixture(URL(fileURLWithPath: root), config: cfg1, check: check)
        }

        let appState = AppState()
        appState.openFolder(lanPhotosDir)
        for _ in 0..<200 {
            if appState.items.count == 1 && !appState.folderLoading { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let badReport = await appState.importProofingSelections(
            galleryID: "bad!",
            selections: [ProofingClientSelection(id: "001", picked: true, rating: 5, note: "", filename: "")],
            mappingDirectory: mapDir
        )
        let goodReport = await appState.importProofingSelections(
            galleryID: lanRes.galleryID,
            selections: lanServer.currentSelections(),
            mappingDirectory: mapDir
        )
        let labelAfterImport = appState.items.first?.colorLabel
        let undoneCount = appState.undoLastClientMarks()
        let labelAfterUndo = appState.items.first?.colorLabel
        check(
            badReport?.block == .invalidReceipt
            && goodReport?.markedCount == 1
            && labelAfterImport == .green
            && undoneCount == 1
            && labelAfterUndo == ColorLabel.none,
            "AppState.importProofingSelections & undoLastClientMarks verified roundtrip (bad=\(String(describing: badReport?.block)) good=\(goodReport?.summaryText ?? "nil") items=\(appState.items.count) after=\(String(describing: labelAfterImport)) undo=\(undoneCount) afterUndo=\(String(describing: labelAfterUndo)))"
        )

        let starOnly = ProofingClientSelection(id: "001", picked: false, rating: 5, note: "⭐", filename: "")
        let duplicate = await appState.importProofingSelections(galleryID:lanRes.galleryID,
            selections:lanServer.currentSelections(), mappingDirectory:mapDir)
        let historyCount = appState.clientHistory.rounds.count
        let starReport = await appState.importProofingSelections(galleryID:lanRes.galleryID,
            selections:[starOnly], mappingDirectory:mapDir)
        check(duplicate?.matchedCount == 1 && historyCount == 1 && starReport?.matchedCount == 0 &&
            appState.pendingEmptyReceipt?.receipt?.choices.isEmpty == true &&
            appState.clientHistory.rounds.count == 1 &&
            appState.clientHistory.active?.receipt.choices == ["001"],
            "Repeat pulls are idempotent. Stars alone require empty-round confirmation")
        let conflicting = ProofingExporter.matchClientSelections(galleryID:lanRes.galleryID,
            selections:lanServer.currentSelections()+[starOnly],items:[p1Item],mappingDirectory:mapDir)
        check(conflicting.block == .invalidReceipt && conflicting.matchedCount == 0,
              "Conflicting duplicate online rows are rejected as a whole")
        check(ProofingLANNetwork.isPrivateAddress("10.2.3.4") && ProofingLANNetwork.isPrivateAddress("172.31.80.1")
              && !ProofingLANNetwork.isPrivateAddress("172.32.0.1") && !ProofingLANNetwork.isPrivateAddress("203.0.113.1"),
              "LAN sharing limits clients to private addresses and loopback")
        let qr = ProofingQRCode.generate(from: "https://example.com/g/test/", size: 180)
        check(qr != nil && qr!.size.width == 180, "ProofingQRCode generates crisp QR image")

        // 9. URLSessionCloudflareTransport retryable error classification
        let retryCodes = [
            NSURLErrorSecureConnectionFailed,
            NSURLErrorNetworkConnectionLost,
            NSURLErrorTimedOut,
            NSURLErrorCannotConnectToHost
        ]
        let nonRetryCertCodes = [
            NSURLErrorServerCertificateHasBadDate,
            NSURLErrorServerCertificateUntrusted,
            NSURLErrorServerCertificateHasUnknownRoot,
            NSURLErrorServerCertificateNotYetValid
        ]
        let allRetryOK = retryCodes.allSatisfy {
            URLSessionCloudflareTransport.isRetryableTransportError(NSError(domain: NSURLErrorDomain, code: $0))
        }
        let allCertBlocked = nonRetryCertCodes.allSatisfy {
            !URLSessionCloudflareTransport.isRetryableTransportError(NSError(domain: NSURLErrorDomain, code: $0))
        }
        check(allRetryOK && allCertBlocked, "URLSessionCloudflareTransport retries transient TLS/network drops and never retries cert errors")

        // 10. KeychainCloudflareSecretStore 0o600 fallback file lifecycle
        let secretDir = tmp.appendingPathComponent("secret-fallback", isDirectory: true)
        let secretFile = secretDir.appendingPathComponent(".secrets.json")
        let fallbackStore = KeychainCloudflareSecretStore(
            service: "com.zeno.phos.cloud-proofing.test.\(UUID().uuidString)",
            fallbackURL: secretFile,
            forceKeychainFailure: true
        )
        try fallbackStore.save("tok-fb-1", account: CloudflareSecretAccount.apiToken)
        try fallbackStore.save("adm-fb-2", account: CloudflareSecretAccount.adminToken)
        let loadedAPI = fallbackStore.load(account: CloudflareSecretAccount.apiToken)
        let loadedADM = fallbackStore.load(account: CloudflareSecretAccount.adminToken)
        let protectedBytes = try Data(contentsOf: secretFile)
        let fileAttrs = try FileManager.default.attributesOfItem(atPath: secretFile.path)
        let filePerm = (fileAttrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        fallbackStore.delete(account: CloudflareSecretAccount.apiToken)
        let afterFirstDelete = fallbackStore.load(account: CloudflareSecretAccount.apiToken)
        let stillHasADM = fallbackStore.load(account: CloudflareSecretAccount.adminToken)
        fallbackStore.delete(account: CloudflareSecretAccount.adminToken)
        let removedWhenEmpty = !FileManager.default.fileExists(atPath: secretFile.path)
        check(
            loadedAPI == "tok-fb-1"
            && loadedADM == "adm-fb-2"
            && filePerm == 0o600 && protectedBytes.range(of: Data("tok-fb-1".utf8)) == nil
            && afterFirstDelete == nil
            && stillHasADM == "adm-fb-2"
            && removedWhenEmpty,
            "Injected 0o600 fallback stores only encrypted test bytes and cleans up on delete"
        )

        let unavailable = KeychainCloudflareSecretStore(forceKeychainFailure: true)
        var blocked = false
        do { try unavailable.save("fixture", account: "test") } catch { blocked = true }
        check(blocked && unavailable.load(account: "test") == nil, "Keychain failure never silently stores credentials")
        // 11. ClientFeedbackReview building, AppState auto-population, filter-relaxing locate & lifecycle cleanup
        // The previous round persists a green label. Start this round with two
        // unmarked photos so the new-mark count is independent of earlier tests.
        let reviewPhotos = tmp.appendingPathComponent("review-photos", isDirectory: true)
        try FileManager.default.createDirectory(at: reviewPhotos, withIntermediateDirectories: true)
        let firstURL = reviewPhotos.appendingPathComponent("a.jpg")
        try writeTestJPEG(to: firstURL, width: 320, height: 240, fill: (50, 80, 100))
        let reviewFirst = PhotoItem(id: PhotoItem.stableID(for: firstURL), url: firstURL, rating: 0, picked: false)
        let p2 = reviewPhotos.appendingPathComponent("b.jpg")
        try writeTestJPEG(to: p2, width: 320, height: 240, fill: (200, 120, 90))
        let p2Item = PhotoItem(id: PhotoItem.stableID(for: p2), url: p2, rating: 0, picked: false)
        let reviewGallery = try ProofingExporter.export(
            items: [reviewFirst, p2Item],
            to: tmp.appendingPathComponent("review-stage", isDirectory: true),
            options: ProofingOptions(title: "明细测试画廊", includeWatermark: false),
            mappingDirectory: mapDir
        )
        let reviewState = AppState()
        reviewState.openFolder(reviewPhotos)
        for _ in 0..<200 {
            if reviewState.items.count == 2 && !reviewState.folderLoading { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let mixedSelections = [
            ProofingClientSelection(id: "001", picked: true, rating: 5, note: "脸色提亮一点", filename: "", clientName: "林小姐"),
            ProofingClientSelection(id: "002", picked: false, rating: 0, note: "背景杂物擦掉", filename: ""),
            ProofingClientSelection(id: "999", picked: true, rating: 3, note: "不存在序号", filename: "")
        ]
        let revReport = await reviewState.importProofingSelections(
            galleryID: reviewGallery.galleryID,
            selections: mixedSelections,
            mappingDirectory: mapDir,
            sourceLabel: "Cloudflare 云端",
            galleryTitle: "明细测试画廊"
        )
        let review = reviewState.clientFeedbackReview
        let item001 = review?.items.first { $0.id == "001" }
        let item002 = review?.items.first { $0.id == "002" }
        let item999 = review?.items.first { $0.id == "999" }
        let copiedNotes = review?.formattedNotesText() ?? ""
        let lookup001 = reviewState.clientFeedback(for: reviewFirst.id)
        let lookup002 = reviewState.clientFeedback(for: p2Item.id)
        let notedIDsOK = reviewState.clientNotedPhotoIDs == Set([reviewFirst.id, p2Item.id])
        // Test filterClientNoted + hasActivePhotoFilter + selectPhotoForClientFeedback relaxation + clearAllPhotoFilters
        reviewState.filterClientNoted = true
        let activeNotedOK = reviewState.hasActivePhotoFilter && reviewState.visiblePhotoIndices.count == 2
        reviewState.clearAllPhotoFilters()
        let clearedNotedOK = !reviewState.filterClientNoted && !reviewState.hasActivePhotoFilter
        // Apply restrictive filters that hide photo 002, then verify selectPhotoForClientFeedback relaxes them
        reviewState.filterRating = 5
        reviewState.filterColorLabel = .red
        let located = item002?.photoItemID.map { reviewState.selectPhotoForClientFeedback($0) } ?? false
        let currentAfterLocate = reviewState.current?.id
        let currentFeedbackNote = reviewState.currentPhotoClientFeedback?.note
        reviewState.filterClientNoted = true
        reviewState.endClientDelivery()
        let clearedAfterEnd = reviewState.clientFeedbackReview == nil
            && reviewState.clientNotedPhotoIDs.isEmpty
            && !reviewState.filterClientNoted
            && reviewState.clientFeedback(for: reviewFirst.id) == nil
        check(
            revReport?.markedCount == 1
            && review?.items.count == 3
            && review?.pickedCount == 2
            && review?.ratedCount == 2
            && review?.notedCount == 3
            && item001?.matchStatus == .matched
            && item001?.clientName == "林小姐"
            && item002?.matchStatus == .noteOnly
            && item002?.photoItemID == p2Item.id
            && item999?.matchStatus == .unmatched
            && lookup001?.note == "脸色提亮一点"
            && lookup002?.note == "背景杂物擦掉"
            && notedIDsOK
            && activeNotedOK
            && clearedNotedOK
            && currentFeedbackNote == "背景杂物擦掉"
            && copiedNotes.contains("脸色提亮一点")
            && copiedNotes.contains("背景杂物擦掉")
            && located
            && currentAfterLocate == p2Item.id
            && clearedAfterEnd,
            "ClientFeedbackReview build, lookup cache, filterClientNoted, noteOnly locate & endClientDelivery cleanup"
        )

        // 12. Service Worker v2 content-type guard + ProofingExport img retry without external links
        let sw = CloudflareProofingWorkerTemplate.serviceWorkerJS
        let exportedHTML = (try? String(contentsOf: reviewGallery.indexHTMLURL, encoding: .utf8)) ?? ""
        let swOK = CloudflareProofingWorkerTemplate.workerVersion == 2
            && sw.contains("phos-proofing-v2")
            && sw.contains("startsWith('image/')")
            && sw.contains("status: 503")
            && sw.contains("cache.delete(cacheKey)")
        let htmlRetryOK = exportedHTML.contains("bindImgRetry")
            && exportedHTML.contains("img.onerror")
            && !exportedHTML.contains("http://")
            && !exportedHTML.contains("https://")
            && !exportedHTML.contains("//cdn")
        check(swOK && htmlRetryOK, "SW v2 image Content-Type guard (503 on HTML fallback) & HTML img.onerror retry with zero external links")

        print("CloudProofingTest complete: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }
}

// Every file in this fixture is generated offline. The browser runner replays
// exactly the Swift client's bytes and metadata through the production Worker.
extension CloudProofingTest {
    @MainActor
    static func captureFixture(_ root: URL, config: CloudflareProofingConfig,
                               check: (Bool, String) -> Void) async throws {
        let fm = FileManager.default
        let pictures = root.appendingPathComponent("inputs")
        let maps = root.appendingPathComponent("maps")
        try fm.createDirectory(at: pictures, withIntermediateDirectories: true)
        let items = try (0..<3).map { i -> PhotoItem in
            let url = pictures.appendingPathComponent("local-private-\(i).jpg")
            try writeTestJPEG(to: url, width: 840, height: 680, fill: (UInt8(i*80), 120, 180))
            return PhotoItem(id: PhotoItem.stableID(for: url), url: url, rating: 0, picked: false)
        }
        let slug = "C1oudProofingGallery2027"
        let secret = String(repeating: "9", count: 32)
        let options = ProofingOptions(title: "Phos</script> · 在线测试", thumbLongEdge: 640, includeWatermark: false)
        let result = try ProofingExporter.export(items: items, to: root.appendingPathComponent("cloud"),
            options: options, mappingDirectory: maps,
            onlineConfig: ProofingOnlineConfig(mode: .cloud, apiBase: "./api", clientSecret: secret,
                passcodeRequired: true, allowDownloadOriginal: true, enableServiceWorker: true),
            galleryIDOverride: "bbaacc991122")
        let lan = try ProofingExporter.export(items: items, to: root.appendingPathComponent("lan"),
            options: options, mappingDirectory: maps,
            onlineConfig: ProofingOnlineConfig(mode: .lan, apiBase: "./api", clientSecret: secret,
                passcodeRequired: true, allowDownloadOriginal: true), galleryIDOverride: "bbaacc991133")
        let fullDir = lan.galleryDirectory.appendingPathComponent("originals")
        let lanFull = fullDir.appendingPathComponent("001.jpg")
        let fullImage = CGImageSourceCreateWithURL(lanFull as CFURL,nil)
        let props = fullImage.flatMap { CGImageSourceCopyPropertiesAtIndex($0,0,nil) as? [CFString:Any] }
        check(!fm.fileExists(atPath: result.galleryDirectory.appendingPathComponent("originals").path)
              && props?[kCGImagePropertyPixelWidth] as? Int == 840 && props?[kCGImagePropertyGPSDictionary] == nil,
              "Full-size rendered JPEGs remain LAN-only, with GPS removed")
        let handler = MockCloudflareTransport { req,_ in
            let path = req.url.path
            switch path {
            case "/api/admin/manifest" where req.method=="GET":
                return jsonResp(["ok":true,"revision":0,"now":100,"entries":[],"galleries":[]])
            case "/api/admin/deployment":
                return jsonResp(["ok":true])
            case "/api/admin/manifest", "/api/admin/galleries":
                let name = path == "/api/admin/manifest" ? "manifest" : "registration"
                try req.body!.write(to: root.appendingPathComponent(name+".json"))
                return jsonResp(["ok":true])
            case "/client/v4/pages/assets/check-missing":
                let hashes = try JSONDecoder().decode([String:[String]].self,from:req.body!)["hashes"]!
                return jsonResp(["success":true,"result":hashes])
            case "/client/v4/pages/assets/upsert-hashes": return jsonResp(["success":true,"result":[]])
            case "/client/v4/pages/assets/upload":
                let files = try JSONSerialization.jsonObject(with:req.body!) as! [[String:Any]]
                for file in files {
                    try Data(base64Encoded:file["value"] as! String)!.write(to: root.appendingPathComponent(file["key"] as! String))
                }
                return jsonResp(["success":true,"result":[]])
            default:
                if path.hasSuffix("/upload-token") { return jsonResp(["success":true,"result":["jwt":"fixture"]]) }
                if path.hasSuffix("/deployments") {
                    return jsonResp(["success":true,"result":["id":"test-release","latest_stage":["name":"build","status":"active"]]])
                }
                if path.hasSuffix("/deployments/test-release") {
                    return jsonResp(["success":true,"result":["id":"test-release","latest_stage":["name":"deploy","status":"success"]]])
                }
                return jsonResp(["success":false],status:404)
            }
        }
        let client = CloudflareProofingClient(transport:handler, retryDelay:{_ in})
        let album = try await client.publishGallery(token:"fake",adminToken:"fake",config:config,
            galleryDir:result.galleryDirectory,galleryID:result.galleryID,title:options.title,photoCount:3,expireDays:7,
            passcode:"4386",clientSecret:secret,slug:slug)
        let order = handler.recordedRequests().map(\.url.path)
        check(album.fileCount==4 && order.firstIndex(where:{$0.hasSuffix("deployments/test-release")})! < order.firstIndex(of:"/api/admin/galleries")!,
              "Publish waits for deployment success before activating the encrypted gallery")
        let source = CloudflareProofingWorkerTemplate.workerJS
        try Data(source.utf8).write(to:root.appendingPathComponent("worker.mjs"))
        try Data(CloudflareProofingWorkerTemplate.serviceWorkerJS.utf8).write(to:root.appendingPathComponent("sw.js"))
        try JSONEncoder().encode(CloudflareProofingWorkerTemplate.d1SchemaStatements).write(to:root.appendingPathComponent("schema.json"))
        let preview = try Data(contentsOf:result.thumbsDirectory.appendingPathComponent("001.jpg"))
        try preview.write(to:root.appendingPathComponent("preview.jpg"))
        try Data(CloudflareProofingWorkerTemplate.routesJSON.utf8).write(to:root.appendingPathComponent("routes.json"))
        guard ProcessInfo.processInfo.environment["PHOS_CLOUD_LIVE_LAN"] == "1" else { return }
        let live = ProofingLANServer(galleryID:lan.galleryID,title:options.title,galleryDirectory:lan.galleryDirectory,
            sessionToken:"browser-only-token", clientSecret:secret,passcodeHash:CloudflareProofingStore.sha256Hex("4386"),
            originalDownloadFiles:["001":lanFull],feedbackPersistenceURL:root.appendingPathComponent("lan-feedback.json"),
            onFeedbackUpdated:{_ in})
        let port = try await live.start(bindLoopbackOnly:true)
        defer { live.stop() }
        try Data("http://127.0.0.1:\(port)/s/browser-only-token/".utf8)
            .write(to:root.appendingPathComponent("lan-url.txt"),options:.atomic)
        let reply = root.appendingPathComponent("return-feedback.json")
        for _ in 0..<900 {
            if fm.fileExists(atPath:reply.path) { break }
            try await Task.sleep(nanoseconds:200_000_000)
        }
        let fromBrowser = try Data(contentsOf: reply)
        let returning = MockCloudflareTransport { _,_ in CloudflareHTTPResponse(statusCode:200,body:fromBrowser) }
        let received = try await CloudflareProofingClient(transport:returning).fetchFeedback(adminToken:"fake",
            config:config,galleryID:result.galleryID)
        let state = AppState()
        state.openFolder(pictures)
        for _ in 0..<300 {
            if state.items.count == 3 && !state.folderLoading { break }
            try await Task.sleep(nanoseconds:10_000_000)
        }
        let cloudChoices=received.map { ProofingClientSelection(id:$0.id,picked:$0.picked,rating:$0.rating,note:$0.note,filename:"") }
        let matched = await state.importProofingSelections(galleryID:result.galleryID,selections:cloudChoices,mappingDirectory:maps)
        check(matched?.matchedItemIDs == [items[0].id] && matched?.receipt?.choices == ["001"]
            && matched?.receipt?.rows.contains(where:{$0.id=="002" && !$0.picked && $0.rating==5}) == true
            && matched?.receipt?.rows.contains(where:{$0.id=="003" && $0.note=="请保留天空 ☁️"}) == true,
              "Browser → Worker → D1 → Mac matches only hearts and preserves stars and multilingual notes")
        let local = await state.importProofingSelections(galleryID:lan.galleryID,selections:live.currentSelections(),mappingDirectory:maps)
        check(local?.matchedItemIDs == [items[1].id] && state.clientHistory.rounds.count == 2,
              "Browser → LAN → Mac feedback from a separate gallery creates a separate round")
    }
}
