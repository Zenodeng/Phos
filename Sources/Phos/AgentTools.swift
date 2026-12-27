import SwiftUI
import CoreImage

typealias AgentJSON = [String: Any]

struct AgentReply {
    let text: String
    var image: Data?
    var failed = false

    static func error(_ message: String) -> Self { Self(text: message, failed: true) }

    var mcp: AgentJSON {
        var content: [AgentJSON] = [["type":"text", "text":text]]
        if let image { content.append(["type":"image", "mimeType":"image/jpeg", "data":image.base64EncodedString()]) }
        return ["content":content, "isError":failed]
    }

    var codex: AgentJSON {
        var items: [AgentJSON] = [["type":"inputText", "text":text]]
        if let image { items.append(["type":"inputImage", "imageUrl":"data:image/jpeg;base64," + image.base64EncodedString()]) }
        return ["contentItems":items, "success":!failed]
    }
}

/// The two transports expose the same tools. Only a projection of EditParams leaves Phos.
enum AgentTools {
    static let keys = ["exposure","contrast","highlights","shadows","whites","blacks","temperature","tint",
                       "texture","clarity","dehaze","vibrance","saturation","grain","vignette","sharpen","denoise"]

    static var list: [AgentJSON] { single + AgentBatch.tools }
    static var single: [AgentJSON] {
        func tool(_ name: String, _ description: String, _ properties: AgentJSON = [:], _ required: [String] = []) -> AgentJSON {
            ["name":name, "description":description, "inputSchema":[
                "type":"object", "properties":properties, "required":required, "additionalProperties":false
            ] as AgentJSON]
        }
        let revision = ["type":"string", "description":"Exact revision from the latest phos_state."]
        let numeric: AgentJSON = ["type":"number"]
        var args: AgentJSON = ["revision":revision]
        for key in keys {
            let r = PhotoAIPlan.range(key, local:false)
            args[key] = ["type":"number","minimum":r.lowerBound,"maximum":r.upperBound] as AgentJSON
        }
        let bands: AgentJSON = ["type":"object","properties":["hue":numeric,"sat":numeric,"lum":numeric],"additionalProperties":false]
        let curve: AgentJSON = ["type":"array","items":["type":"array","items":numeric] as AgentJSON]
        func group(_ names: [String], _ spec: AgentJSON) -> AgentJSON {
            ["type":"object","properties":Dictionary(uniqueKeysWithValues:names.map { ($0,spec) }),"additionalProperties":false]
        }
        args["hsl"] = group(PhotoAIPlan.bands, bands)
        args["grading"] = group(PhotoAIPlan.gradeKeys.keys.sorted(), bands)
        args["curves"] = group(PhotoAIPlan.curveKeys.keys.sorted(), curve)
        let region: AgentJSON = [
            "kind":["type":"string","enum":["subject","person","foreground","linear","radial","luminanceRange"]] as AgentJSON,
            "inverted":["type":"boolean"],
            "geometry":group(["x0","y0","x1","y1","radiusX","radiusY","feather","lumLow","lumHigh","lumSoft"],numeric),
            "adjustments":group(PhotoAIPlan.localKeys.keys.sorted(), numeric)
        ]
        args["masks"] = ["type":"array","maxItems":4,"items":[
            "type":"object","properties":region,"required":["kind","adjustments"],"additionalProperties":false
        ] as AgentJSON] as AgentJSON
        return [
            tool("phos_state", "Read current photo revision, actual settings, mask count, access and undo availability. Always refresh before editing."),
            tool("phos_preview", "Render the currently edited photo as JPEG (up to 1024px) with clipping statistics. No RAW, filename or EXIF."),
            tool("phos_adjust", "Apply absolute values to current photo and save non-destructive sidecar. Omit unchanged fields. Exposure in EV. HSL hue -60..60, sat/lum -100..100. Grading hue 0..360 sat 0..100 lum -100..100. Curves monotone [x,y] pairs 0..1. Masks append, normalized coordinates. If stale stop and consult user.", args, ["revision"]),
            tool("phos_undo", "Restore only your own last edit if still current. Requires explicit user request.", ["revision":revision], ["revision"])
        ]
    }

    // ImageIO adds APP1 and APP13 even to a fresh CGImage. Keep only the JPEG/JFIF
    // image structure, excluding all descriptive segments from our own baseline encoder.
    static func strippedJPEG(_ data: Data) throws -> Data {
        let failure = PhotoAIError(message:"Invalid preview JPEG.")
        guard data.starts(with:[0xff,0xd8]) else { throw failure }
        var result = Data([0xff,0xd8])
        var i = 2
        while i+4 <= data.count {
            guard data[i] == 0xff else { throw failure }
            let marker = data[i+1]
            if marker == 0xda {
                result.append(data[i...])
                return result
            }
            let size = Int(data[i+2])*256 + Int(data[i+3])
            let next = i + 2 + size
            guard size >= 2, next <= data.count else { throw failure }
            if !(0xe1...0xef).contains(marker) && marker != 0xfe { result.append(data[i..<next]) }
            i = next
        }
        throw failure
    }

    static func proposed(_ args: AgentJSON, base: EditParams) throws -> EditParams {
        let extra = Set(args.keys).subtracting(keys + ["revision","curves","hsl","grading","masks"])
        guard extra.isEmpty else { throw PhotoAIError(message:"Unsupported fields: " + extra.sorted().joined(separator:", ")) }
        var plan: AgentJSON = ["summary":"Agent", "adjustments":args.filter { keys.contains($0.key) }, "masks":[]]
        for key in ["curves","hsl","grading","masks"] where args[key] != nil { plan[key] = args[key] }
        if let masks = args["masks"] as? [AgentJSON] {
            guard masks.allSatisfy({ Set($0.keys).isSubset(of:["kind","inverted","geometry","adjustments"]) }),
                  base.masks.count + masks.count <= max(64, base.masks.count) else {
                throw PhotoAIError(message:"Unsupported mask options or too many masks.")
            }
        }
        let data = try JSONSerialization.data(withJSONObject:plan)
        guard data.count <= 40000 else { throw PhotoAIError(message:"Edit too large.") }
        return try JSONDecoder().decode(PhotoAIPlan.self,from:data).applying(to:base)
    }
}

@MainActor
final class PhosAgent: ObservableObject {
    enum Origin: String { case codex = "Codex", external = "MCP", shared = "Codex · Phos" }
    struct Event: Identifiable {
        let id = UUID()
        let title: String
        let body: String
    }
    let batch = AgentBatch()
    @Published private(set) var useRelay = false
    @Published private(set) var relay: AgentRelay?
    @Published private(set) var workBuddy: AgentWorkBuddy.Turn?
    @Published private var expiredConversation: AgentRelay.Conversation?
    var resumableTurns: Int { expiredConversation?.count ?? 0 }
    @Published private(set) var room: AgentRoom?
    @Published private(set) var pairing = false
    @Published private(set) var roomOffline = false
    @Published private(set) var sharedTurn: String?
    @Published private(set) var queued = false
    var desktopBusy: Bool { room != nil && busy && !requesting && sharedTurn == nil }
    private var historyKeys = Set<String>()
    private var monitor: Task<Void,Never>?
    @Published private var requesting = false
    private var transcript = [String]()
    private func retainLine(_ text: String) {
        transcript.append(String(text.prefix(6000)))
        if transcript.count > 16 { transcript.removeFirst(transcript.count - 16) }
    }
    @Published var prompt = ""
    @Published private(set) var events: [Event] = []
    private(set) var eventLogID = UUID()
    @Published private(set) var busy = false
    @Published private(set) var external = false
    var chatOnly: Bool { (room != nil || useRelay) && !external }
    @Published private(set) var canRestore = false
    @Published var sharePreview = false
    @Published var allowEdits = false { didSet { if !allowEdits { batch.revokeEdits() } } }
    private weak var state: AppState?
    private var photoID: UUID?
    private var revision = UUID().uuidString
    private var previous: (Origin, EditParams)?
    private var bridge: AgentSocket?
    private(set) var expires: Date?
    #if PHOS_APP_TESTING
    var testConnectionLifetime: TimeInterval?
    #endif
    private var expiryTask: Task<Void,Never>?
    private var client: PhosCodex?
    private var generation = UUID()
    private var rendering = false
    private var applyingCodex = false
    private var interruptedByEdit = false
    var active: Bool { busy || external || client != nil || batch.active || room != nil || relay != nil }

    func record(_ title: String, _ body: String) {
        events.append(Event(title:title, body:String(body.prefix(4000))))
        if events.count > 60 { events.removeFirst(events.count - 60) }
    }

    private func clearEvents() {
        // Give a replacement transcript its own scroll position. Keep it stable
        // for ordinary replies, including when the 60-event limit evicts a row.
        eventLogID = UUID()
        events.removeAll()
    }

    func changed() {
        batch.changed()
        if busy && !applyingCodex { interruptedByEdit = true }
        revision = UUID().uuidString
        previous = nil
        if canRestore { canRestore = false }
    }

    func selectionChanged(_ id: UUID?) {
        guard photoID != nil, photoID != id else { return }
        if useRelay {
            if external { revokePhotos() }
            photoID = nil
            state = nil
            return
        }
        guard room != nil else { reset(); return }
        // Photo access follows the displayed image. Shared text belongs to the room.
        disconnect()
        photoID = nil
        state = nil
        changed()
        record("Phos",L10n.tr("已切换照片。共享对话保留，请重新授权照片。"))
    }

    func reset() {
        monitor?.cancel()
        monitor = nil
        stopCodex()
        room = nil
        historyKeys.removeAll()
        transcript.removeAll()
        expiredConversation = nil
        roomOffline = false
        requesting = false
        pairing = false
        sharedTurn = nil
        disconnect()
        photoID = nil
        state = nil
        prompt = ""
        clearEvents()
        changed()
    }

    @discardableResult func bind(_ s: AppState) -> Bool {
        guard let id = s.current?.id, s.loadedPhotoID == id, s.source != nil else { return false }
        if let photoID, photoID != id { selectionChanged(id); return false }
        state = s
        photoID = id
        return true
    }

    func chooseRelay(_ value: Bool) {
        guard value != useRelay, !busy, !pairing, !batch.running, workBuddy == nil else { return }
        reset()
        useRelay = value
    }

    func startRelay(resume: Bool = false) {
        guard useRelay, bridge == nil, relay == nil, room == nil, !busy, !pairing,
              !resume || resumableTurns > 0,
              openBridge() else { return }
        if resume, let expiredConversation {
            relay = AgentRelay(continuing:expiredConversation)
            record("Phos", L10n.tr("已重新共享近期问答。请发送新的接续指令，照片仍需单独授权。"))
        } else {
            clearEvents()
            relay = AgentRelay()
        }
        expiredConversation = nil
    }

    func cancelPending() {
        if workBuddy != nil { stopWorkBuddy(); return }
        guard let text = relay?.pending else { return }
        relay?.cancel()
        if prompt.isEmpty { prompt = text }
        record("Phos",L10n.tr("已撤回待答问题。对方可能已经读取。"))
    }

    var canRunWorkBuddy: Bool {
        useRelay && relay?.pending != nil && relay?.received == false && workBuddy == nil &&
            !busy && !pairing && !batch.running && (expires ?? .distantPast) > Date()
    }

    func runWorkBuddy(_ client: AgentWorkBuddy) {
        guard canRunWorkBuddy, let relay else { return }
        let turn = AgentWorkBuddy.Turn(client:client,revision:relay.revision)
        workBuddy = turn
        do {
            try turn.run { [weak self,weak turn] answer in
                guard let self, let turn, self.workBuddy === turn else { return }
                self.workBuddy = nil
                // A posted MCP reply already rotated the revision. Do not append
                // the CLI summary, or allow this process to read a later prompt.
                guard self.relay?.revision == turn.revision, (self.expires ?? .distantPast) > Date() else { return }
                if self.relay?.received == true {
                    if let answer, !answer.localizedCaseInsensitiveContains(turn.id),
                       let (_,text) = self.relay?.reply(["chatRevision":turn.revision,"answer":answer]) {
                        self.record(turn.title,text)
                    } else {
                        self.batch.cancel()
                        self.cancelPending()
                        self.record(turn.title,L10n.tr("未收到完整答复，请先核对已完成的操作。"))
                    }
                } else {
                    self.record(turn.title,L10n.tr("命令行未读取问题。请检查登录和网络，或复制接续指令到桌面端。"))
                }
            }
        } catch {
            workBuddy = nil
            record(client.title,L10n.tr("无法启动命令行，可复制接续指令到桌面端。"))
        }
    }

    func stopWorkBuddy() {
        guard let turn = workBuddy else { return }
        workBuddy = nil
        turn.stop()
        if relay?.revision == turn.revision {
            batch.cancel()
            cancelPending()
        }
    }

    private func handleRelay(_ name: String, _ args: AgentJSON, id: String) async -> AgentReply {
        func valid() -> Bool {
            guard let relay, (expires ?? .distantPast) > Date() else { return false }
            if let workBuddy {
                return id == "mcp/" + workBuddy.id && relay.revision == workBuddy.revision &&
                    (name == "phos_chat_read" || relay.received)
            }
            return id == "mcp/" + relay.id
        }
        guard valid() else { return .error("Invalid or expired Phos conversation. Request a fresh handoff.") }
        switch name {
        case "phos_chat_read":
            guard args.isEmpty || (args.count == 1 && args["waitSeconds"] is Int &&
                (args["waitSeconds"] as? NSNumber).map({ CFGetTypeID($0) != CFBooleanGetTypeID() }) == true),
                let seconds = (args["waitSeconds"] ?? 0) as? Int, (0...20).contains(seconds)
            else { return .error("Expected only an optional integer waitSeconds from 0 to 20.") }
            let revision = relay?.revision
            for _ in 0..<(seconds * 5) {
                if relay?.pending != nil || relay?.revision != revision { break }
                do { try await Task.sleep(nanoseconds:200_000_000) } catch { return .error("Stopped.") }
                guard valid() else { return .error("Conversation closed.") }
            }
            return relay?.read(photoAccess:authorized(.external),inPhos:workBuddy != nil) ?? .error("Conversation closed.")
        case "phos_chat_reply":
            if let workBuddy, let answer = args["answer"] as? String, answer.localizedCaseInsensitiveContains(workBuddy.id) {
                return .error("Omit the handoff ID from your reply.")
            }
            guard let (externalQuestion,answer) = relay?.reply(args) else {
                return .error("Stale or invalid reply. Re-read phos_chat_read. Only include userText for a new external turn.")
            }
            if let externalQuestion { record(L10n.tr("我 · 外部"),externalQuestion) }
            record(workBuddy?.title ?? "Agent · MCP",answer)
            return AgentReply(text:"Posted to Phos.")
        default:
            return await call(name,args,from:.external)
        }
    }

    func connect(_ s: AppState) {
        guard !external, !busy || room == nil, bind(s) else { return }
        if useRelay {
            guard relay != nil, bridge != nil, (expires ?? .distantPast) > Date() else { return }
        } else if !openBridge() { return }
        external = true
        record("MCP", L10n.tr(useRelay ? "已对本次对话开放当前照片。" : "已开放当前照片，15 分钟后自动断开。"))
    }

    private func openBridge() -> Bool {
        guard bridge == nil else { return false }
        do {
            let server = try AgentSocket()
            bridge = server
            #if PHOS_APP_TESTING
            let lifetime = min(900, max(0.01, testConnectionLifetime ?? 900))
            #else
            let lifetime: TimeInterval = 900
            #endif
            expires = Date().addingTimeInterval(lifetime)
            server.start { [weak self, weak server] name,args,roomID in
                guard let self, let server, self.bridge === server else { return .error("Disconnected.") }
                if self.useRelay {
                    guard let roomID else { return .error("Use the current Phos handoff.") }
                    return await self.handleRelay(name,args,id:roomID)
                }
                if let roomID {
                    guard let room = self.room, room.id.uuidString == roomID else { return .error("Session no longer paired.") }
                    return await self.call(name,args,from:.shared)
                }
                return await self.call(name, args, from:.external)
            }
            expiryTask = Task { [weak self] in
                do { try await Task.sleep(nanoseconds:UInt64(lifetime * 1_000_000_000)) } catch { return }
                self?.expireConnection()
            }
            return true
        } catch {
            record("MCP", L10n.tr("无法开启连接，请先断开其他 Phos 窗口的连接。"))
            return false
        }
    }

    private func expireConnection() {
        if let relay {
            expiredConversation = relay.conversation
            // An interrupted edit may have run already. Never requeue it.
            if let pending = relay.pending {
                if prompt.isEmpty { prompt = pending }
                record("Phos",L10n.tr("共享到期，待答问题未重发。请先核对已完成的操作。"))
            }
        }
        disconnect()
    }

    func disconnect() {
        workBuddy?.stop()
        workBuddy = nil
        expiryTask?.cancel()
        expiryTask = nil
        bridge?.close()
        bridge = nil
        expires = nil
        let wasConnected = external || relay != nil
        relay = nil
        if pairing { generation = UUID(); pairing = false }
        revokePhotos()
        if wasConnected { record("MCP", L10n.tr("外部连接已关闭")) }
    }

    func disconnectPhotos() {
        if relay == nil { disconnect(); return }
        revokePhotos()
    }

    private func revokePhotos() {
        if external && relay != nil { record("Phos", L10n.tr("照片授权已关闭，仍可接着聊。")) }
        external = false
        // The same photo may be reconnected later, or from another conversation.
        // Do not let a new connection inherit write access, previews or export scope.
        batch.revoke()
        batch.parent = nil
        allowEdits = false
        sharePreview = false
        previous = nil
        canRestore = false
        revision = UUID().uuidString
    }

    func send(_ s: AppState) {
        let input = prompt.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !busy, !input.isEmpty, input.count <= 4000 else { return }
        if useRelay {
            guard workBuddy == nil, resumableTurns == 0, input.utf8.count <= 24000 else { return }
            if relay == nil { startRelay() }
            guard relay != nil, relay?.pending == nil, (expires ?? .distantPast) > Date() else { return }
            relay?.post(input)
            record(L10n.tr("我"),input)
            prompt = ""
            return
        }
        if let room {
            guard !requesting, !pairing else { return }
            let token = generation
            requesting = true
            busy = true
            prompt = ""
            Task { [weak self] in
                do {
                    let update = try await room.refresh(send:input)
                    guard let self, self.generation == token, self.room == room else {
                        if let tid = update.turnID { _ = try? await room.refresh(interrupt:tid) }
                        return
                    }
                    self.sharedTurn = update.turnID
                    self.queued = update.queued
                    self.requesting = false
                } catch {
                    guard let self, self.generation == token, self.room == room else { return }
                    self.requesting = false
                    self.busy = false
                    if self.prompt.isEmpty { self.prompt = input }
                    self.record("Codex",L10n.tr("共享对话正忙或未连接，请检查 Codex 后再试。"))
                }
            }
            return
        }
        guard !pairing, bind(s) else { return }
        if client == nil {
            let token = UUID()
            generation = token
            let link = PhosCodex()
            client = link
            link.tool = { [weak self] name,args in
                guard let self, self.generation == token, self.busy else { return .error("Turn stopped.") }
                return await self.call(name,args,from:.codex)
            }
            link.finished = { [weak self] text, failed in
                guard let self, self.generation == token else { return }
                self.busy = false
                if !failed { self.retainLine("Codex · "+text) }
                self.record("Codex",text)
                if failed { self.stopCodex() }
            }
        }
        retainLine("User · "+input)
        record(L10n.tr("我"),input)
        interruptedByEdit = false
        busy = true
        prompt = ""
        client?.send(input)
    }

    func pair(_ s: AppState, resume: Bool = false, recent: AgentRoom? = nil) {
        guard !useRelay, !busy, !pairing, !batch.running, room == nil else { return }
        let shareCurrent = !resume && s.current != nil
        if shareCurrent {
            guard bind(s) else { return }
            if !external { connect(s) }
            guard external else { return }
        } else {
            // Resuming history or chatting before import never grants photo access.
            disconnect()
            photoID = nil
            state = nil
        }
        stopCodex()
        pairing = true
        let token = generation
        let seed = transcript.suffix(16).joined(separator:"\n")
        let binary = Bundle.main.executableURL?.path ?? "/Applications/Phos.app/Contents/MacOS/Phos"
        Task { [weak self, weak s] in
            do {
                let target: AgentRoom
                if resume {
                    guard let last = recent ?? AgentRoom.last, AgentRoom.recent.contains(last) else { throw CancellationError() }
                    target = last
                } else { target = try await AgentRoom.create(seed:seed,executable:binary) }
                let first = try await target.refresh()
                guard let self, self.generation == token, let s, !shareCurrent || self.photoID == s.current?.id else { return }
                try target.remember()
                self.pairing = false
                self.room = target
                self.roomOffline = false
                if resume { self.clearEvents() }
                self.transcript.removeAll()
                self.record("Codex",L10n.tr("共享对话已连接，两边可以接着聊。"))
                self.merge(first)
                self.watch(target)
            } catch {
                guard let self, self.generation == token else { return }
                self.pairing = false
                self.disconnect()
                self.record("Codex",L10n.tr("无法连接共享对话，请启动 Codex 桌面端并检查登录状态。"))
            }
        }
    }

    func openRoom() {
        guard let url = room?.link else { return }
        if !NSWorkspace.shared.open(url) { record("Phos",L10n.tr("无法打开 Codex，请检查桌面端是否已安装。")) }
    }

    private func merge(_ update: AgentRoom.Update) {
        for row in update.rows where historyKeys.insert(row.key).inserted {
            record(row.user ? L10n.tr("我") : "Codex",row.text)
        }
        if busy && update.failed && !update.active { record("Codex",L10n.tr("本轮已中止，请检查 Codex。")) }
        if busy != update.active { busy = update.active }
        if sharedTurn != update.turnID { sharedTurn = update.turnID }
        if queued != update.queued { queued = update.queued }
    }

    private func watch(_ target: AgentRoom) {
        monitor?.cancel()
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds:self?.busy == true ? 750_000_000 : 2_000_000_000) } catch { return }
                guard self?.room == target else { return }
                if self?.requesting == true { continue }
                let previous = self?.sharedTurn
                do {
                    let update = try await target.refresh()
                    guard !Task.isCancelled, let self, self.room == target, !self.requesting,
                          previous == self.sharedTurn else { continue }
                    if self.roomOffline { self.roomOffline = false }
                    self.merge(update)
                } catch {
                    if !Task.isCancelled, let self, !self.roomOffline {
                        self.roomOffline = true
                        self.record("Codex",L10n.tr("连接中断，正在重连共享对话。"))
                    }
                }
            }
        }
    }

    func stopCodex() {
        let localStop = busy && !desktopBusy
        if busy && room != nil { disconnect() }
        if let room, let tid = sharedTurn {
            Task { _ = try? await room.refresh(interrupt:tid) }
        }
        sharedTurn = nil
        queued = false
        requesting = false
        batch.cancel()
        generation = UUID()
        client?.stop()
        client = nil
        if localStop { record("Codex",L10n.tr("已停止，已保存的调整可撤销。")) }
        busy = false
    }

    func authorized(_ origin: Origin) -> Bool {
        switch origin {
        case .codex: return busy && client != nil
        case .shared: return room != nil && authorized(.external)
        case .external: return external && (expires ?? .distantPast) > Date()
        }
    }

    private func writable(_ s: AppState) -> Bool {
        allowEdits && !s.editingLocked && !s.syncRunning && !s.jobRunning && !s.metadataWriting && s.cropSession == nil &&
        s.maskDrawingKind == nil && s.presetPreviewParams == nil && s.parameterEdits.token == nil &&
        !s.parameterNudge.hasPendingCommit && s.pendingPhotoEditID == nil && s.saveFailurePending == nil
    }

    private func status(_ s: AppState, _ origin: Origin) -> AgentReply {
        let p = s.params
        var fields: AgentJSON = ["revision":revision, "editable":writable(s) && !batch.running, "previewAllowed":sharePreview,
                                 "canUndo":previous?.0 == origin, "maskCount":p.masks.count]
        fields["batchScope"] = batch.count
        for key in AgentTools.keys {
            if let path = PhotoAIPlan.keys[key] { fields[key] = p[keyPath:path] }
        }
        fields["curves"] = PhotoAIPlan.curveKeys.mapValues { p[keyPath:$0].points }
        fields["grading"] = PhotoAIPlan.gradeKeys.mapValues { path in
            let g = p[keyPath:path]
            return ["hue":g.hue, "sat":g.sat, "lum":g.lum]
        }
        fields["hsl"] = Dictionary(uniqueKeysWithValues:PhotoAIPlan.bands.enumerated().map { i,k in
            let b = p.hsl[i]
            return (k, ["hue":b.hue, "sat":b.sat, "lum":b.lum])
        })
        guard let data = try? JSONSerialization.data(withJSONObject:fields,options:.sortedKeys) else { return .error("Invalid photo state.") }
        return AgentReply(text:String(decoding:data,as:UTF8.self))
    }

    func restore() {
        guard !busy, let source = previous?.0, let s = state, s.current?.id == photoID,
              s.loadedPhotoID == photoID, s.source != nil else { return }
        let result = apply(s, source, nil)
        if result.failed { record("Phos",L10n.tr("暂时无法撤销，请先结束当前编辑。")) }
    }

    private func apply(_ s: AppState, _ origin: Origin, _ args: AgentJSON?) -> AgentReply {
        guard !batch.running, writable(s) else { return .error("Editing disabled, read-only or pending manual edits. Ask the user.") }
        let before = s.params
        let next: EditParams
        if let args {
            do { next = try AgentTools.proposed(args,base:before) }
            catch { return .error(error.localizedDescription) }
        } else {
            guard let (owner, saved) = previous, owner == origin else { return .error("No matching Agent edit to restore.") }
            next = saved
        }
        guard next != before else { return .error("No changes.") }
        applyingCodex = origin == .codex
        defer { applyingCodex = false }
        guard s.applyAICandidate(next,statusMessage:L10n.tr("已保存 Agent 调整，可撤销")) else { return .error("Phos rejected or failed to save the edit.") }
        if let args {
            previous = (origin,before)
            canRestore = true
            let summary = args.keys.sorted().filter { $0 != "revision" }.map { key -> String in
                if let n = args[key] as? NSNumber, let descriptor = ParameterDescriptor.all.first(where:{ $0.id == key }) {
                    return L10n.tr(descriptor.label) + " " + n.stringValue + (key == "exposure" ? " EV" : "")
                }
                return L10n.tr(["curves":"曲线","grading":"颜色分级","masks":"蒙版","hsl":"HSL"][key] ?? key)
            }.joined(separator:" · ")
            record(origin.rawValue,summary)
        } else { record(origin.rawValue,L10n.tr("已恢复上一次 Agent 调整前的参数")) }
        return status(s,origin)
    }

    func call(_ name: String, _ args: AgentJSON, from origin: Origin) async -> AgentReply {
        guard authorized(origin), let s = state, let id = photoID, s.current?.id == id, s.loadedPhotoID == id, let source = s.source else {
            return .error("Open a photo and connect from Phos > AI > Agent.")
        }
        if name.hasPrefix("phos_batch_") || name == "phos_cull" {
            return await batch.call(name,args,from:origin)
        }
        switch name {
        case "phos_state":
            guard args.isEmpty else { return .error("Expected no arguments.") }
            record(origin.rawValue,L10n.tr("已读取当前参数"))
            return status(s,origin)
        case "phos_preview":
            guard args.isEmpty, sharePreview else { return .error("Preview sharing is off. Ask user for permission.") }
            guard !rendering else { return .error("Another render in progress.") }
            let rev = revision, token = generation, connection = bridge
            rendering = true
            defer { rendering = false }
            do {
                let reply = try await Task.detached(priority:.userInitiated) { [params = s.params] in
                    let (cg,data) = try PhotoAIEditor.preview(source:source,params:params)
                    let stats = QwenDiagnostics.measure(cg)
                    return AgentReply(text:"revision=\(rev) " + stats.summary,image:try AgentTools.strippedJPEG(data))
                }.value
                guard authorized(origin), sharePreview, rev == revision, s.current?.id == id, s.source === source,
                      origin == .external ? connection === bridge : token == generation else { return .error("Photo or permission changed.") }
                record(origin.rawValue,L10n.tr("已共享渲染预览"))
                return reply
            } catch { return .error("Preview render failed.") }
        case "phos_adjust", "phos_undo":
            if origin == .codex && interruptedByEdit {
                return .error("User or another client edited during this turn. Editing paused until the next user message.")
            }
            guard args["revision"] as? String == revision else { return .error("Stale revision. Stop and ask user before retrying.") }
            if name == "phos_undo" && args.count != 1 { return .error("Expected only revision.") }
            return apply(s,origin,name == "phos_adjust" ? args : nil)
        default: return .error("Unknown tool.")
        }
    }
}
