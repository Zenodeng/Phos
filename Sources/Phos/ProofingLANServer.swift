import Foundation
import Network
import os
import AppKit
import CoreImage

enum ProofingQRCode {
    static func generate(from string: String, size: CGFloat = 220) -> NSImage? {
        guard let data = string.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let extent = output.extent.integral
        guard extent.width > 0, extent.height > 0 else { return nil }
        let scale = max(1, floor(size / max(extent.width, extent.height)))
        let targetW = Int(extent.width * scale)
        let targetH = Int(extent.height * scale)
        let context = CIContext(options: [.useSoftwareRenderer: false])
        guard let cg = context.createCGImage(output, from: extent) else { return nil }
        guard let bitmap = CGContext(
            data: nil,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        bitmap.interpolationQuality = .none
        bitmap.setFillColor(CGColor.white)
        bitmap.fill(CGRect(x: 0, y: 0, width: targetW, height: targetH))
        bitmap.draw(cg, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        guard let crisp = bitmap.makeImage() else { return nil }
        return NSImage(cgImage: crisp, size: NSSize(width: size, height: size))
    }
}

struct ProofingLANAddress: Equatable, Identifiable, Sendable {
    let interface: String
    let ip: String
    var id: String { "\(interface)-\(ip)" }
}

enum ProofingLANNetwork {
    static func isPrivateAddress(_ ip: String) -> Bool {
        let octets = ip.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }
        return octets.count == 4 && (octets[0] == 10 ||
            (octets[0] == 172 && (16...31).contains(octets[1])) ||
            (octets[0] == 192 && octets[1] == 168))
    }

    static func localIPv4Addresses() -> [ProofingLANAddress] {
        var result: [ProofingLANAddress] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            defer { ptr = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0,
                  (flags & IFF_RUNNING) != 0,
                  (flags & IFF_LOOPBACK) == 0,
                  let addr = current.pointee.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let status = getnameinfo(
                addr,
                socklen_t(addr.pointee.sa_len),
                &hostBuffer,
                socklen_t(hostBuffer.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            guard status == 0 else { continue }
            let ip = String(cString: hostBuffer)
            guard isPrivateAddress(ip) else { continue }
            let name = String(cString: current.pointee.ifa_name)
            result.append(ProofingLANAddress(interface: name, ip: ip))
        }

        func rank(_ addr: ProofingLANAddress) -> Int {
            var score = 0
            if addr.interface == "en0" { score -= 100 }
            else if addr.interface == "en1" { score -= 80 }
            else if addr.interface.hasPrefix("en") { score -= 60 }
            if addr.ip.hasPrefix("192.168.") || addr.ip.hasPrefix("10.") || addr.ip.hasPrefix("172.") {
                score -= 20
            }
            return score
        }

        return result.sorted {
            let r0 = rank($0), r1 = rank($1)
            if r0 != r1 { return r0 < r1 }
            return $0.ip < $1.ip
        }
    }
}

struct LANProofingSessionState: Equatable, Sendable {
    let galleryID: String
    let title: String
    let port: UInt16
    let sessionToken: String
    let passcode: String
    let allowDownloadOriginal: Bool
    let addresses: [ProofingLANAddress]
    let photoCount: Int
    var selectedAddressIndex: Int = 0
    var receivedSelections: [ProofingClientSelection] = []
    var lastUpdatedAt: Date? = nil

    var activeIP: String {
        guard !addresses.isEmpty else { return "127.0.0.1" }
        let safeIdx = min(max(selectedAddressIndex, 0), addresses.count - 1)
        return addresses[safeIdx].ip
    }

    var activeURLString: String {
        "http://\(activeIP):\(port)/s/\(sessionToken)/"
    }

    var chosenCount: Int {
        receivedSelections.filter { $0.picked }.count
    }
}

final class ProofingLANServer: @unchecked Sendable {
    private static let maxHeaderBytes = 64 * 1024
    private static let maxBodyBytes = 2 * 1024 * 1024
    private static let streamChunkBytes = 64 * 1024

    let galleryID: String
    let title: String
    let galleryDirectory: URL
    let sessionToken: String
    let clientSecret: String
    let passcodeHash: String
    let originalDownloadFiles: [String: URL]
    private let feedbackPersistenceURL: URL?
    private let onFeedbackUpdated: @Sendable ([ProofingClientSelection]) -> Void

    private let queue = DispatchQueue(label: "com.zeno.phos.lan-proofing", qos: .userInitiated)
    private let stateLock = NSLock()
    private var feedbackByID: [String: ProofingClientSelection] = [:]
    private var listener: NWListener?
    private var reading: Set<ObjectIdentifier> = []
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private(set) var boundPort: UInt16 = 0
    private var stopped = false
    private let accessToken = CloudflareProofingStore.randomHex(byteCount: 32)
    private var failedUnlocks: [Date] = []
    private let allowedIDs: Set<String>

    init(
        galleryID: String,
        title: String,
        galleryDirectory: URL,
        sessionToken: String,
        clientSecret: String,
        passcodeHash: String = "",
        originalDownloadFiles: [String: URL] = [:],
        feedbackPersistenceURL: URL? = nil,
        onFeedbackUpdated: @escaping @Sendable ([ProofingClientSelection]) -> Void
    ) {
        self.galleryID = galleryID
        self.title = title
        self.galleryDirectory = galleryDirectory
        let files = (try? FileManager.default.contentsOfDirectory(
            atPath: galleryDirectory.appendingPathComponent("thumbs").path)) ?? []
        self.allowedIDs = Set(files.compactMap { file in
            let id = String(file.dropLast(4))
            return file.hasSuffix(".jpg") && ProofingExporter.validSequence(id) ? id : nil
        })
        self.sessionToken = sessionToken
        self.clientSecret = clientSecret
        self.passcodeHash = passcodeHash
        self.originalDownloadFiles = originalDownloadFiles
        self.feedbackPersistenceURL = feedbackPersistenceURL
        self.onFeedbackUpdated = onFeedbackUpdated
    }

    func start(preferredPort: UInt16 = 0, bindLoopbackOnly: Bool = false) async throws -> UInt16 {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let nwPort: NWEndpoint.Port = preferredPort == 0 ? .any : (NWEndpoint.Port(rawValue: preferredPort) ?? .any)
        if bindLoopbackOnly {
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: nwPort)
        }
        let listener = try (bindLoopbackOnly ? NWListener(using: params) : NWListener(using: params, on: nwPort))
        self.listener = listener

        return try await withCheckedThrowingContinuation { continuation in
            // Readiness, failure and cancellation may be delivered in succession.
            // Only the first callback owns the continuation. Resume outside the lock.
            let pending = OSAllocatedUnfairLock(initialState: Optional(continuation))
            @Sendable func finish(_ result: Result<UInt16, Error>) {
                let waiter = pending.withLock { value in
                    defer { value = nil }
                    return value
                }
                waiter?.resume(with: result)
            }

            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    let actualPort = listener.port?.rawValue ?? preferredPort
                    self?.boundPort = actualPort
                    finish(.success(actualPort))
                case .failed(let err):
                    finish(.failure(err))
                case .cancelled:
                    finish(.failure(CancellationError()))
                default:
                    break
                }
            }

            listener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        queue.sync {
            guard !stopped else { return }
            stopped = true
            listener?.cancel()
            listener = nil
            let active = Array(connections.values)
            connections.removeAll()
            reading.removeAll()
            for conn in active {
                conn.cancel()
            }
        }
    }

    func currentSelections() -> [ProofingClientSelection] {
        stateLock.lock()
        defer { stateLock.unlock() }
        return feedbackByID.values.sorted { $0.id < $1.id }
    }

    private func accept(_ connection: NWConnection) {
        guard !stopped, connections.count < 64,
              case .hostPort(let remote, _) = connection.endpoint,
              case .ipv4(let address) = remote else { connection.cancel(); return }
        let ip = address.rawValue.map { String($0) }.joined(separator: ".")
        guard ip == "127.0.0.1" || ProofingLANNetwork.isPrivateAddress(ip) else { connection.cancel(); return }
        let id = ObjectIdentifier(connection)
        queue.asyncAfter(deadline: .now() + 20) { [weak self, weak connection] in
            guard let self, let connection, self.connections[id] === connection,
                  self.reading.contains(id) else { return }
            connection.cancel()
        }
        reading.insert(id)
        connections[id] = connection
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .cancelled, .failed:
                self?.connections.removeValue(forKey: id)
                self?.reading.remove(id)
            default:
                break
            }
        }
        connection.start(queue: queue)
        receiveRequest(on: connection, buffer: Data())
    }

    private func receiveRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] content, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            var next = buffer
            if let content, !content.isEmpty {
                next.append(content)
            }
            if let parsed = Self.tryParseHTTPRequest(from: next) {
                switch parsed {
                case .complete(let req):
                    self.reading.remove(ObjectIdentifier(connection))
                    self.handle(req, on: connection)
                case .badRequest(let reason):
                    self.sendSimple(on: connection, status: 400, contentType: "text/plain; charset=utf-8", body: Data(reason.utf8))
                case .payloadTooLarge:
                    self.sendSimple(on: connection, status: 413, contentType: "text/plain; charset=utf-8", body: Data("Payload Too Large".utf8))
                }
                return
            }
            if isComplete || error != nil || next.count > (Self.maxHeaderBytes + Self.maxBodyBytes) {
                connection.cancel()
                return
            }
            self.receiveRequest(on: connection, buffer: next)
        }
    }

    private struct ParsedHTTPRequest {
        let method: String
        let target: String
        let headers: [String: String]
        let body: Data
    }

    private enum ParseResult {
        case complete(ParsedHTTPRequest)
        case badRequest(String)
        case payloadTooLarge
    }

    private static func tryParseHTTPRequest(from data: Data) -> ParseResult? {
        let separator = Data("\r\n\r\n".utf8)
        guard let headerEndRange = data.range(of: separator) else {
            if data.count > maxHeaderBytes { return .badRequest("Headers too large") }
            return nil
        }
        let headerData = data.subdata(in: 0..<headerEndRange.lowerBound)
        guard headerData.count <= maxHeaderBytes,
              let headerText = String(data: headerData, encoding: .utf8) else {
            return .badRequest("Invalid headers")
        }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return .badRequest("Empty request") }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return .badRequest("Malformed request line") }
        let method = String(parts[0]).uppercased()
        let target = String(parts[1])

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }

        let contentLength = Int(headers["content-length"] ?? "0") ?? 0
        if contentLength < 0 || contentLength > maxBodyBytes {
            return .payloadTooLarge
        }
        let bodyStart = headerEndRange.upperBound
        let available = data.count - bodyStart
        guard available >= contentLength else {
            return nil
        }
        let body = contentLength > 0 ? data.subdata(in: bodyStart..<(bodyStart + contentLength)) : Data()
        return .complete(ParsedHTTPRequest(method: method, target: target, headers: headers, body: body))
    }

    private func handle(_ req: ParsedHTTPRequest, on connection: NWConnection) {
        let components = URLComponents(string: "http://local\(req.target)")
        let path = components?.path ?? ""
        let prefix = "/s/\(sessionToken)/"
        guard path.hasPrefix(prefix) else {
            sendSimple(on: connection, status: 403, contentType: "text/plain; charset=utf-8", body: Data("Forbidden".utf8))
            return
        }
        let subPath = String(path.dropFirst(prefix.count))
        let query = Dictionary((components?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })

        if let origin = req.headers["origin"], origin != "http://" + (req.headers["host"] ?? "") {
            sendJSON(on: connection, status: 403, payload: ["ok": false, "error": "cross_origin"])
            return
        }
        if req.method == "POST", subPath == "unlock" {
            let now = Date()
            failedUnlocks.removeAll { now.timeIntervalSince($0) > 60 }
            guard failedUnlocks.count < 10 else {
                sendJSON(on: connection, status: 429, payload: ["ok": false, "error": "rate_limited"])
                return
            }
            guard let data = try? JSONDecoder().decode([String: String].self, from: req.body),
                  let passcode = data["passcode"], !passcodeHash.isEmpty,
                  Self.constantTimeEquals(CloudflareProofingStore.normalizedPasscodeHash(passcode), passcodeHash) else {
                failedUnlocks.append(now)
                sendJSON(on: connection, status: 403, payload: ["ok": false, "error": "invalid_passcode"])
                return
            }
            failedUnlocks.removeAll()
            sendSimple(on: connection, status: 200, contentType: "application/json", body: Data("{\"ok\":true}".utf8),
                       cookie: "phos_access=\(accessToken); Path=\(prefix); HttpOnly; SameSite=Strict")
            return
        }
        let authorized = hasAccessCookie(req.headers)
        if !passcodeHash.isEmpty && !authorized && subPath != "api/feedback" {
            if req.method == "GET" && (subPath.isEmpty || subPath == "index.html") {
                sendSimple(on: connection, status: 200, contentType: "text/html; charset=utf-8",
                           body: Data(CloudflareProofingWorkerTemplate.unlockHTML.utf8))
            } else {
                sendJSON(on: connection, status: 401, payload: ["ok": false, "error": "passcode_required"])
            }
            return
        }
        if req.method == "OPTIONS" {
            sendSimple(on: connection, status: 204, contentType: "text/plain", body: Data())
            return
        }

        if req.method == "GET" && (subPath.isEmpty || subPath == "index.html") {
            let indexURL = galleryDirectory.appendingPathComponent("index.html")
            guard let html = try? Data(contentsOf: indexURL) else {
                sendSimple(on: connection, status: 404, contentType: "text/plain; charset=utf-8", body: Data("Not Found".utf8))
                return
            }
            sendSimple(on: connection, status: 200, contentType: "text/html; charset=utf-8", body: html, cacheControl: "no-store")
            return
        }

        if req.method == "GET" && subPath.hasPrefix("thumbs/") {
            let fileName = String(subPath.dropFirst("thumbs/".count))
            guard Self.isSafeThumbFilename(fileName) else {
                sendSimple(on: connection, status: 400, contentType: "text/plain; charset=utf-8", body: Data("Invalid file name".utf8))
                return
            }
            let fileURL = galleryDirectory.appendingPathComponent("thumbs", isDirectory: true).appendingPathComponent(fileName)
            guard let bytes = try? Data(contentsOf: fileURL) else {
                sendSimple(on: connection, status: 404, contentType: "text/plain; charset=utf-8", body: Data("Not Found".utf8))
                return
            }
            let mime = fileName.lowercased().hasSuffix(".webp") ? "image/webp" : "image/jpeg"
            sendSimple(on: connection, status: 200, contentType: mime, body: bytes, cacheControl: "private, no-store")
            return
        }

        if req.method == "GET" && subPath.hasPrefix("original/") {
            let seq = String(subPath.dropFirst("original/".count))
            guard let fileURL = originalDownloadFiles[seq] else {
                sendSimple(on: connection, status: 404, contentType: "text/plain; charset=utf-8", body: Data("Not Found".utf8))
                return
            }
            streamOriginalFile(fileURL, seq: seq, on: connection)
            return
        }

        if subPath == "api/feedback" {
            if req.method == "GET" {
                handleGetFeedback(query: query, headers: req.headers, on: connection)
                return
            }
            if req.method == "POST" {
                handlePostFeedback(body: req.body, headers: req.headers, on: connection)
                return
            }
        }

        sendSimple(on: connection, status: 404, contentType: "application/json; charset=utf-8", body: Data("{\"ok\":false,\"error\":\"not_found\"}".utf8))
    }

    private func hasAccessCookie(_ headers: [String: String]) -> Bool {
        (headers["cookie"] ?? "").split(separator: ";").contains {
            Self.constantTimeEquals($0.trimmingCharacters(in: .whitespaces), "phos_access=" + accessToken)
        }
    }

    private func verifyAccess(galleryParam: String, secretParam: String, headers: [String: String]) -> (status: Int, error: String)? {
        guard !galleryParam.isEmpty, galleryParam == galleryID else {
            return (404, "gallery_not_found")
        }
        guard Self.constantTimeEquals(secretParam, clientSecret) else {
            return (403, "invalid_secret")
        }
        if !passcodeHash.isEmpty && !hasAccessCookie(headers) {
            return headers["x-passcode"] == nil ? (401, "passcode_required") : (403, "invalid_passcode")
        }
        return nil
    }

    private func handleGetFeedback(query: [String: String], headers: [String: String], on connection: NWConnection) {
        if let err = verifyAccess(galleryParam: query["g"] ?? "", secretParam: headers["x-phos-client"] ?? "", headers: headers) {
            sendJSON(on: connection, status: err.status, payload: ["ok": false, "error": err.error])
            return
        }
        let items = currentSelections().map { row -> [String: Any] in
            [
                "id": row.id,
                "picked": row.picked,
                "rating": row.rating,
                "note": row.note,
                "clientName": "",
                "updatedAt": Int(Date().timeIntervalSince1970)
            ]
        }
        sendJSON(on: connection, status: 200, payload: [
            "ok": true,
            "gallery": ["id": galleryID, "title": title, "status": "active", "locked": false],
            "items": items
        ])
    }

    private func handlePostFeedback(body: Data, headers: [String: String], on connection: NWConnection) {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            sendJSON(on: connection, status: 400, payload: ["ok": false, "error": "invalid_json"])
            return
        }
        let gid = (json["galleryId"] as? String) ?? ""
        let sec = (json["clientSecret"] as? String) ?? ""
        if let err = verifyAccess(galleryParam: gid, secretParam: sec, headers: headers) {
            sendJSON(on: connection, status: err.status, payload: ["ok": false, "error": err.error])
            return
        }
        struct FeedbackBody: Decodable {
            struct Row: Decodable { let id: String; let picked: Bool; let rating: Int; let note: String }
            let items: [Row]
        }
        guard let rawItems = try? JSONDecoder().decode(FeedbackBody.self, from: body).items,
              (1...500).contains(rawItems.count), Set(rawItems.map(\.id)).count == rawItems.count,
              rawItems.allSatisfy({ allowedIDs.contains($0.id) && (0...5).contains($0.rating) && $0.note.utf16.count <= 500 })
        else {
            sendJSON(on: connection, status: 400, payload: ["ok": false, "error": "invalid_items"])
            return
        }

        // All requests arrive on the listener's serial queue. Acknowledge the
        // edit only after its durable snapshot has replaced the previous one.
        stateLock.lock()
        var next = feedbackByID
        stateLock.unlock()
        for item in rawItems {
            next[item.id] = ProofingClientSelection(id: item.id, picked: item.picked, rating: item.rating,
                                                    note: item.note, filename: "")
        }
        let snapshot = next.values.sorted { $0.id < $1.id }
        do {
            if let persistURL = feedbackPersistenceURL {
                let dir = persistURL.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                let payload: [[String: Any]] = snapshot.map {
                    ["id": $0.id, "picked": $0.picked, "rating": $0.rating, "note": $0.note]
                }
                let data = try JSONSerialization.data(withJSONObject: ["galleryId": galleryID, "items": payload])
                try data.write(to: persistURL, options: .atomic)
            }
        } catch {
            sendJSON(on: connection, status: 507, payload: ["ok": false, "error": "save_failed"])
            return
        }
        stateLock.lock()
        feedbackByID = next
        stateLock.unlock()
        onFeedbackUpdated(snapshot)
        sendJSON(on: connection, status: 200, payload: [
            "ok": true, "saved": rawItems.count, "updatedAt": Int(Date().timeIntervalSince1970)
        ])
    }

    private func streamOriginalFile(_ fileURL: URL, seq: String, on connection: NWConnection) {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              (attrs[.type] as? FileAttributeType) == .typeRegular,
              let size = attrs[.size] as? NSNumber,
              let handle = try? FileHandle(forReadingFrom: fileURL) else {
            sendSimple(on: connection, status: 404, contentType: "text/plain; charset=utf-8", body: Data("Not Found".utf8))
            return
        }
        let ext = fileURL.pathExtension.lowercased()
        let mime: String = {
            switch ext {
            case "png": return "image/png"
            case "heic": return "image/heic"
            case "tif", "tiff": return "image/tiff"
            default: return "image/jpeg"
            }
        }()
        let downloadName = "\(seq).\(ext.isEmpty ? "jpg" : ext)"
        let header = """
        HTTP/1.1 200 OK\r
        Content-Type: \(mime)\r
        Content-Length: \(size.int64Value)\r
        Content-Disposition: attachment; filename="\(downloadName)"\r
        Cache-Control: private, no-store\r
        X-Content-Type-Options: nosniff\r
        Connection: close\r
        \r\n
        """
        connection.send(content: Data(header.utf8), completion: .contentProcessed { [weak self] err in
            guard let self, err == nil else {
                try? handle.close()
                connection.cancel()
                return
            }
            self.sendNextChunk(handle: handle, on: connection)
        })
    }

    private func sendNextChunk(handle: FileHandle, on connection: NWConnection) {
        let chunk = (try? handle.read(upToCount: Self.streamChunkBytes)) ?? nil
        guard let chunk, !chunk.isEmpty else {
            try? handle.close()
            connection.send(content: nil, isComplete: true, completion: .contentProcessed { _ in
                connection.cancel()
            })
            return
        }
        connection.send(content: chunk, completion: .contentProcessed { [weak self] err in
            guard let self, err == nil else {
                try? handle.close()
                connection.cancel()
                return
            }
            self.queue.async {
                self.sendNextChunk(handle: handle, on: connection)
            }
        })
    }

    private func sendJSON(on connection: NWConnection, status: Int, payload: [String: Any]) {
        let data = (try? JSONSerialization.data(withJSONObject: payload, options: [])) ?? Data("{}".utf8)
        sendSimple(on: connection, status: status, contentType: "application/json; charset=utf-8", body: data, cacheControl: "no-store")
    }

    private func sendSimple(
        on connection: NWConnection,
        status: Int,
        contentType: String,
        body: Data,
        cacheControl: String = "no-store",
        cookie: String? = nil
    ) {
        let reason: String = {
            switch status {
            case 200: return "OK"
            case 204: return "No Content"
            case 400: return "Bad Request"
            case 401: return "Unauthorized"
            case 403: return "Forbidden"
            case 404: return "Not Found"
            case 413: return "Payload Too Large"
            case 429: return "Too Many Requests"
            case 507: return "Insufficient Storage"
            default: return "Error"
            }
        }()
        let header = """
        HTTP/1.1 \(status) \(reason)\r
        Content-Type: \(contentType)\r
        Content-Length: \(body.count)\r
        Cache-Control: \(cacheControl)\r
        X-Content-Type-Options: nosniff\r
        Referrer-Policy: no-referrer\r
        X-Frame-Options: DENY\r
        Cross-Origin-Resource-Policy: same-origin\r
        \(cookie.map { "Set-Cookie: " + $0 + "\r\n" } ?? "")Content-Security-Policy: default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'unsafe-inline'; img-src 'self' data:; frame-ancestors 'none'; base-uri 'none'\r
        Connection: close\r
        \r\n
        """
        var packet = Data(header.utf8)
        packet.append(body)
        connection.send(content: packet, isComplete: true, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private static func isSafeThumbFilename(_ name: String) -> Bool {
        guard !name.isEmpty,
              !name.contains("/"),
              !name.contains("\\"),
              !name.contains(".."),
              !name.contains("\0") else { return false }
        let pattern = "^[0-9]{3,5}\\.(jpg|jpeg|webp)$"
        return name.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count {
            diff |= a[i] ^ b[i]
        }
        return diff == 0
    }
}
