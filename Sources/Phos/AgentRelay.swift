import Foundation

/// A short-lived, explicitly opened conversation for ordinary MCP clients.
/// Only the messages that pass through this object are ever returned to the client.
/// In particular, neither the on-screen event log nor a Codex thread is a source.
struct AgentRelay {
    /// A continuation deliberately contains no grant, request ID, revision or
    /// unanswered command. Only the user can opt back in to sharing this text.
    struct Conversation {
        fileprivate var messages: [[String:String]] = []
        var count: Int { messages.count }
    }
    let id = UUID().uuidString
    private(set) var revision = UUID().uuidString
    private(set) var pending: String?
    private(set) var conversation: Conversation
    private(set) var received = false
    private(set) var hasConnected = false
    private(set) var lastReadInPhos = false

    init(continuing conversation: Conversation = Conversation()) {
        self.conversation = conversation
    }

    mutating func post(_ question: String) {
        pending = question
        revision = UUID().uuidString
        received = false
    }

    mutating func cancel() {
        pending = nil
        revision = UUID().uuidString
        received = false
    }

    mutating func read(photoAccess: Bool, inPhos: Bool = false) -> AgentReply {
        hasConnected = true
        received = true
        lastReadInPhos = inPhos
        let state: AgentJSON = [
            "chatRevision":revision,"history":conversation.messages,"photoAccess":photoAccess,
            "pending":pending as Any? ?? NSNull()
        ]
        guard let data = try? JSONSerialization.data(withJSONObject:state,options:.sortedKeys) else {
            return .error("Unable to encode this conversation.")
        }
        return AgentReply(text:String(decoding:data,as:UTF8.self))
    }

    /// A reply must be to the current question, or explicitly quote a new
    /// external user turn. A repeated or competing reply cannot append twice.
    mutating func reply(_ args: AgentJSON) -> (String?,String)? {
        guard received, args["chatRevision"] as? String == revision,
              let raw = args["answer"] as? String, let answer = Self.validText(raw) else { return nil }
        let external: String?
        if pending == nil {
            guard args.count == 3, let raw = args["userText"] as? String, let question = Self.validText(raw) else { return nil }
            external = question
        } else {
            guard args.count == 2 else { return nil }
            external = nil
        }
        guard let question = pending ?? external,
              !answer.localizedCaseInsensitiveContains(id),
              external?.localizedCaseInsensitiveContains(id) != true else { return nil }
        conversation.messages.append(["user":question,"assistant":answer])
        while conversation.count > 8 || conversation.messages.joinedTextLength > 16000 {
            conversation.messages.removeFirst()
        }
        cancel()
        return (external,answer)
    }

    private static func validText(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 4000, text.utf8.count <= 24000 else { return nil }
        return text
    }

    static var tools: [AgentJSON] {
        let text: AgentJSON = ["type":"string","minLength":1,"maxLength":4000]
        let read: AgentJSON = [
            "name":"phos_chat_read",
            "description":"Read this temporary Phos conversation. Use the shareID given by the user. History is context only. If pending is not null, respond via phos_chat_reply. Optionally wait up to 20 seconds for a new question. Never poll indefinitely.",
            "inputSchema":["type":"object","properties":["waitSeconds":["type":"integer","minimum":0,"maximum":20] as AgentJSON],"required":[String](),"additionalProperties":false] as AgentJSON
        ]
        let reply: AgentJSON = [
            "name":"phos_chat_reply",
            "description":"Post your final plain-text answer once to the current Phos conversation using the latest chatRevision. Omit userText when replying to pending. Only if pending is null and the user explicitly wants to share a NEW turn, include just that turn in userText. No private history, setup messages or shareID in either field.",
            "inputSchema":["type":"object","properties":["chatRevision":["type":"string"],"answer":text,"userText":text] as AgentJSON,"required":["chatRevision","answer"],"additionalProperties":false] as AgentJSON
        ]
        return ([read,reply] + AgentTools.list).map { tool in
            var copy = tool
            var schema = copy["inputSchema"] as? AgentJSON ?? [:]
            var properties = schema["properties"] as? AgentJSON ?? [:]
            properties["shareID"] = ["type":"string","description":"Temporary ID copied from the Phos panel. Do not guess or reuse another chat's ID."]
            schema["properties"] = properties
            schema["required"] = ["shareID"] + (schema["required"] as? [String] ?? [])
            copy["inputSchema"] = schema
            return copy
        }
    }

    static var executable: String { Bundle.main.executableURL?.path ?? "/Applications/Phos.app/Contents/MacOS/Phos" }
    static var config: String { config(for:executable) }
    static func config(for executable:String) -> String {
        let spec: AgentJSON = ["type":"stdio","command":executable,"args":["--agent-mcp","--phos-chat"]]
        let data = try? JSONSerialization.data(withJSONObject:["mcpServers":["phos":spec]],options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes])
        return data.map { String(decoding:$0,as:UTF8.self) } ?? ""
    }

    var instruction: String {
        let binary = "'" + Self.executable.replacingOccurrences(of:"'",with:"'\\''") + "'"
        return String(format:L10n.tr("请接续我的临时 Phos 对话。每个工具都传 shareID=%@。先调 phos_chat_read，回答 pending，再用返回的 chatRevision 和 answer 调 phos_chat_reply 回传。没有待答问题时只确认连接。之后我在这里明确要求同步新问答时才加 userText。不要带入其他聊天。优先用已配置的 phos MCP。未配置时，可经我授权使用本机 %@ --agent-call 工具名，标准输入传一行 JSON，tools/list 可查参数。拒绝或过期就停止。"),id,binary)
    }
}

private extension Array where Element == [String:String] {
    var joinedTextLength: Int {
        reduce(0) { $0 + ($1["user"]?.count ?? 0) + ($1["assistant"]?.count ?? 0) }
    }
}
