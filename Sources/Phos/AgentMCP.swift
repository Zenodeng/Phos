import Foundation
import Darwin

// Private, same-uid Unix socket. A process lock protects live windows against stale socket cleanup.
private enum AgentWire {
    static let directory = "/private/tmp/phos-agent-\(getuid())"
    static let path = directory + "/session.sock"
    static let maxRequest = 65536
    static let maxReply = 6 * 1024 * 1024
    enum Failure: Error { case disconnected, invalid }

    static func openSocket() throws -> Int32 {
        if mkdir(directory, 0o700) != 0 && errno != EEXIST { throw Failure.disconnected }
        var st = stat()
        guard lstat(directory,&st) == 0, st.st_uid == getuid(),
              st.st_mode & S_IFMT == S_IFDIR, st.st_mode & 0o077 == 0 else { throw Failure.invalid }
        let fd = socket(AF_UNIX,SOCK_STREAM,0)
        guard fd >= 0 else { throw Failure.disconnected }
        configure(fd)
        return fd
    }

    static func configure(_ fd: Int32) {
        var yes: Int32 = 1
        var duration = timeval(tv_sec:35,tv_usec:0)
        setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&yes,socklen_t(MemoryLayout<Int32>.size))
        for key in [SO_RCVTIMEO,SO_SNDTIMEO] {
            setsockopt(fd,SOL_SOCKET,key,&duration,socklen_t(MemoryLayout<timeval>.size))
        }
        _ = fcntl(fd,F_SETFD,FD_CLOEXEC)
    }

    static func address(_ body: (UnsafePointer<sockaddr>,socklen_t) -> Int32) throws {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = Array(path.utf8) + [UInt8(0)]
        guard bytes.count <= MemoryLayout.size(ofValue:addr.sun_path) else { throw Failure.invalid }
        withUnsafeMutableBytes(of:&addr.sun_path) { $0.copyBytes(from:bytes) }
        let result = withUnsafePointer(to:&addr) { ptr in
            ptr.withMemoryRebound(to:sockaddr.self,capacity:1) { body($0,socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard result == 0 else { throw Failure.disconnected }
    }

    static func validPeer(_ fd: Int32) -> Bool {
        var uid: uid_t = 0, gid: gid_t = 0
        return getpeereid(fd,&uid,&gid) == 0 && uid == getuid()
    }

    static func write(_ fd: Int32, _ json: AgentJSON) throws {
        let data = try JSONSerialization.data(withJSONObject:json,options:.withoutEscapingSlashes)
        try data.withUnsafeBytes { bytes in
            var pos = 0
            while pos < bytes.count {
                let n = send(fd,bytes.baseAddress!.advanced(by:pos),bytes.count-pos,0)
                guard n > 0 else { throw Failure.disconnected }
                pos += n
            }
        }
        shutdown(fd,SHUT_WR)
    }

    static func read(_ fd: Int32, limit: Int) throws -> AgentJSON {
        var data = Data(), buffer = [UInt8](repeating:0,count:16384)
        while true {
            let n = recv(fd,&buffer,16384,0)
            guard n >= 0, data.count + n <= limit else { throw Failure.invalid }
            if n == 0 { break }
            data.append(contentsOf:buffer.prefix(n))
        }
        guard let object = try JSONSerialization.jsonObject(with:data) as? AgentJSON else { throw Failure.invalid }
        return object
    }

    static func request(_ params: AgentJSON) throws -> AgentJSON {
        let fd = try openSocket()
        defer { Darwin.close(fd) }
        try address { Darwin.connect(fd,$0,$1) }
        guard validPeer(fd) else { throw Failure.invalid }
        try write(fd,params)
        return try read(fd,limit:maxReply)
    }
}

final class AgentSocket {
    private let listener: DispatchSourceRead
    private let fd: Int32
    private let lock: Int32
    private var closed = false
    private let slots = DispatchSemaphore(value:4)

    init() throws {
        let socket = try AgentWire.openSocket()
        let file = open(AgentWire.directory + "/session.lock",O_RDWR|O_CREAT|O_NOFOLLOW|O_CLOEXEC,0o600)
        guard file >= 0, flock(file,LOCK_EX|LOCK_NB) == 0 else {
            Darwin.close(socket)
            if file >= 0 { Darwin.close(file) }
            throw AgentWire.Failure.disconnected
        }
        do {
            unlink(AgentWire.path)
            try AgentWire.address { Darwin.bind(socket,$0,$1) }
            guard chmod(AgentWire.path,0o600) == 0, listen(socket,4) == 0, fcntl(socket,F_SETFL,O_NONBLOCK) == 0 else {
                throw AgentWire.Failure.disconnected
            }
        } catch {
            Darwin.close(socket)
            Darwin.close(file)
            throw error
        }
        fd = socket
        lock = file
        listener = DispatchSource.makeReadSource(fileDescriptor:socket,queue:.main)
        listener.setCancelHandler { Darwin.close(socket) }
        listener.resume()
    }

    func close() {
        guard !closed else { return }
        closed = true
        listener.cancel()
        unlink(AgentWire.path)
        Darwin.close(lock)
    }

    deinit { close() }

    func start(_ handler: @escaping @MainActor (String,AgentJSON,String?) async -> AgentReply) {
        listener.setEventHandler { [weak self] in
            guard let self, !self.closed else { return }
            let peer = accept(self.fd,nil,nil)
            guard peer >= 0 else { return }
            guard AgentWire.validPeer(peer), self.slots.wait(timeout:.now()) == .success else { Darwin.close(peer); return }
            _ = fcntl(peer,F_SETFL,0)
            AgentWire.configure(peer)
            Task.detached { [slots = self.slots] in
                defer { Darwin.close(peer); slots.signal() }
                guard let request = try? AgentWire.read(peer,limit:AgentWire.maxRequest),
                      let name = request["name"] as? String, let args = request["arguments"] as? AgentJSON else { return }
                let reply = await handler(name,args,request["room"] as? String)
                try? AgentWire.write(peer,reply.mcp)
            }
        }
    }
}

/// Lightweight stdio entry point in the signed app executable. Never starts SwiftUI.
enum PhosMCP {
    private static func invoke(_ name: String, _ arguments: AgentJSON, chat: Bool) -> AgentJSON {
        var args = arguments
        var request: AgentJSON = ["name":name]
        if chat {
            guard let id = args.removeValue(forKey:"shareID") as? String, UUID(uuidString:id) != nil else {
                return AgentReply.error("Missing shareID. Use the current Phos handoff.").mcp
            }
            request["room"] = "mcp/" + id
        } else if let index = CommandLine.arguments.firstIndex(of:"--phos-room") {
            guard CommandLine.arguments.indices.contains(index+1),
                  UUID(uuidString:CommandLine.arguments[index+1]) != nil else {
                return AgentReply.error("Invalid Codex room.").mcp
            }
            request["room"] = CommandLine.arguments[index+1]
        }
        request["arguments"] = args
        do { return try AgentWire.request(request) }
        catch { return AgentReply.error("Phos unavailable. Connect in Phos > AI > My Agent. Check state before retrying an edit.").mcp }
    }

    /// Single-call form for local clients without a configured MCP server.
    /// The same scoped tools, validation, socket and permissions apply. Never
    /// pass conversation text or the share ID in process arguments.
    static func runCall() {
        let tools = AgentRelay.tools
        let name = CommandLine.arguments.count == 3 ? CommandLine.arguments[2] : ""
        let result: AgentJSON
        if name == "tools/list" {
            result = ["tools":tools]
        } else if tools.contains(where:{ $0["name"] as? String == name }),
                  let line = readLine(), line.utf8.count <= AgentWire.maxRequest,
                  let args = try? JSONSerialization.jsonObject(with:Data(line.utf8)) as? AgentJSON {
            result = invoke(name,args,chat:true)
        } else {
            result = AgentReply.error("Expected a Phos tool name and a JSON object on stdin.").mcp
        }
        guard var data = try? JSONSerialization.data(withJSONObject:result,options:.withoutEscapingSlashes) else { exit(1) }
        data.append(10)
        try? FileHandle.standardOutput.write(contentsOf:data)
        if result["isError"] as? Bool == true { exit(1) }
    }

    static func run() {
        _ = fcntl(STDOUT_FILENO,F_SETNOSIGPIPE,1)
        let chat = CommandLine.arguments.contains("--phos-chat")
        guard !chat || !CommandLine.arguments.contains("--phos-room") else { exit(2) }
        let tools = chat ? AgentRelay.tools : AgentTools.list
        var initialized = false
        while let line = readLine() {
            autoreleasepool {
                var id: Any = NSNull()
                func output(_ key: String, _ body: AgentJSON) {
                    let value: AgentJSON = ["jsonrpc":"2.0","id":id,key:body]
                    guard var data = try? JSONSerialization.data(withJSONObject:value,options:.withoutEscapingSlashes) else { return }
                    data.append(10)
                    do { try FileHandle.standardOutput.write(contentsOf:data) } catch { exit(0) }
                }
                func fail(_ code: Int, _ message: String) { output("error",["code":code,"message":message]) }
                guard line.utf8.count <= AgentWire.maxRequest,
                      let json = try? JSONSerialization.jsonObject(with:Data(line.utf8)) as? AgentJSON else {
                    fail(-32700,"Invalid or oversized JSON"); return
                }
                guard json["jsonrpc"] as? String == "2.0", let method = json["method"] as? String else {
                    fail(-32600,"Invalid JSON-RPC request"); return
                }
                guard let requestID = json["id"] else { return }
                id = requestID
                let params = json["params"] as? AgentJSON ?? [:]
                switch method {
                case "initialize":
                    let supported = ["2025-11-25","2025-06-18","2025-03-26","2024-11-05"]
                    let version = params["protocolVersion"] as? String ?? ""
                    initialized = true
                    output("result",["protocolVersion":supported.contains(version) ? version : supported[0],
                                     "serverInfo":["name":"phos","version":"1.2.0"],
                                     "capabilities":["tools":AgentJSON()]])
                case "ping": output("result",[:])
                case _ where !initialized: fail(-32002,"Initialize first")
                case "tools/list":
                    let catalog = tools.map { spec -> AgentJSON in
                        var copy = spec
                        let readOnly = ["phos_state","phos_preview","phos_batch_state","phos_batch_preview","phos_chat_read"].contains(spec["name"] as? String ?? "")
                        copy["annotations"] = ["readOnlyHint":readOnly,"destructiveHint":false,"openWorldHint":false]
                        return copy
                    }
                    output("result",["tools":catalog])
                case "tools/call":
                    guard let name = params["name"] as? String,
                          tools.contains(where:{ $0["name"] as? String == name }),
                          let args = (params["arguments"] ?? AgentJSON()) as? AgentJSON else {
                        fail(-32602,"Invalid tool or arguments"); return
                    }
                    output("result",invoke(name,args,chat:chat))
                default: fail(-32601,"Unknown method")
                }
            }
        }
    }
}
