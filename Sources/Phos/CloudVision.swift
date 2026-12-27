import AppKit
import CoreImage
import Security
import SwiftUI
import UniformTypeIdentifiers

/// One user-supplied profile. Never put the key or the request in defaults or logs.
struct CloudProfile: Codable {
    var baseURL = "https://dashscope.aliyuncs.com/compatible-mode/v1"
    var model = "qwen3-vl-plus"
    var apiKey: String? = nil
    var jsonMode: Bool? = true

    func validated() throws -> Self {
        var copy = self
        var address = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while address.hasSuffix("/") { address.removeLast() }
        let suffix = "/chat/completions"
        if address.hasSuffix(suffix) { address.removeLast(suffix.count) }
        guard address.count < 512,
              address.range(of: #"^https://[a-zA-Z0-9.-]+(:[0-9]+)?(/[a-zA-Z0-9._~-]+)*$"#,options:.regularExpression) != nil,
              let parts = URLComponents(string:address), let host = parts.host, !host.isEmpty,
              !host.hasPrefix("."), !host.hasSuffix("."), !host.contains(".."),
              (1...65535).contains(parts.port ?? 443), parts.url != nil,
              !parts.path.split(separator:"/").contains(where:{ $0 == "." || $0 == ".." }) else {
            throw PhotoAIError(message:L10n.tr("请输入 HTTPS Base URL，不含密钥、查询参数或片段。"))
        }
        copy.baseURL = address
        copy.model = model.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !copy.model.isEmpty, copy.model.utf8.count <= 160,
              copy.model.rangeOfCharacter(from:.whitespacesAndNewlines.union(.controlCharacters)) == nil else {
            throw PhotoAIError(message:L10n.tr("请填写有效的视觉模型 ID。"))
        }
        let key = (apiKey ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
        guard !key.isEmpty, key.utf8.count <= 4096, key.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw PhotoAIError(message:L10n.tr("请填写有效的 API Key，不要包含 Bearer 前缀。"))
        }
        copy.apiKey = key
        return copy
    }

    static func imported(_ url: URL) throws -> Self {
        guard url.isFileURL, let file = try? FileHandle(forReadingFrom:url) else { throw invalidFile }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: 16385), data.count <= 16384,
              let profile = try? JSONDecoder().decode(Self.self,from:data) else { throw invalidFile }
        var check = profile
        if check.apiKey?.isEmpty != false { check.apiKey = "placeholder" }
        _ = try check.validated()
        return profile
    }

    private static var invalidFile: PhotoAIError {
        PhotoAIError(message:L10n.tr("配置文件需为 16 KB 以内的 JSON，包含 baseURL 和 model。"))
    }
}

enum CloudVault {
    #if PHOS_APP_TESTING
    private static let service = "com.zeno.phos.vision-api.test." + UUID().uuidString
    #else
    private static let service = "com.zeno.phos.vision-api"
    #endif
    private static var query: [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,
         kSecAttrService as String:service,
         kSecAttrAccount as String:"Phos Vision API"]
    }
    static func save(_ profile: CloudProfile) throws {
        let value = [kSecValueData as String:try JSONEncoder().encode(profile.validated())]
        var status = SecItemUpdate(query as CFDictionary,value as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(value) { _,new in new } as CFDictionary,nil)
        }
        guard status == errSecSuccess else { throw failure }
    }
    static func read() throws -> CloudProfile {
        var lookup = query
        lookup[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary,&result)
        if status == errSecItemNotFound { throw PhotoAIError(message:L10n.tr("钥匙串中还没有保存的配置。")) }
        guard status == errSecSuccess, let data = result as? Data,
              let profile = try? JSONDecoder().decode(CloudProfile.self,from:data) else { throw failure }
        return try profile.validated()
    }
    static func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw failure }
    }
    private static var failure: PhotoAIError { PhotoAIError(message:L10n.tr("无法访问钥匙串，请检查授权或仅在本次使用。")) }
}

private final class CloudRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct CloudVision {
    let id = UUID()
    let profile: CloudProfile
    private let endpoint: URL
    private let session: URLSession
    var destination: String { endpoint.host ?? "" }

    init(_ input: CloudProfile, configuration: URLSessionConfiguration = .ephemeral) throws {
        let validated = try input.validated()
        guard let url = URL(string:validated.baseURL + "/chat/completions") else { throw URLError(.badURL) }
        profile = validated
        endpoint = url
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForResource = 150
        session = URLSession(configuration:configuration,delegate:CloudRedirectPolicy(),delegateQueue:nil)
    }

    func request(jpeg: Data, prompt: String, tokens: Int) async throws -> String {
        try Task.checkCancellation()
        var request = URLRequest(url:endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json",forHTTPHeaderField:"Content-Type")
        request.setValue("Bearer " + (profile.apiKey ?? ""),forHTTPHeaderField:"Authorization")
        let content: [[String:Any]] = [
            ["type":"text","text":prompt],
            ["type":"image_url","image_url":["url":"data:image/jpeg;base64,"+jpeg.base64EncodedString()]]
        ]
        var body: [String:Any] = ["model":profile.model,"messages":[["role":"user","content":content]],
                                 "stream":false,"max_tokens":tokens]
        if profile.jsonMode != false { body["response_format"] = ["type":"json_object"] }
        request.httpBody = try JSONSerialization.data(withJSONObject:body)
        struct Reply: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable { let content: String }
                let message: Message
                let finish_reason: String?
            }
            let choices: [Choice]
        }
        do {
            let (bytes,response) = try await session.bytes(for:request)
            defer { bytes.task.cancel() }
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else { throw Self.httpError(code) }
            var data = Data()
            for try await byte in bytes {
                guard data.count < 512_000 else { throw PhotoAIError(message:L10n.tr("云端响应过大，已停止读取。")) }
                data.append(byte)
            }
            try Task.checkCancellation()
            guard let choice = (try? JSONDecoder().decode(Reply.self,from:data))?.choices.first,
                  choice.finish_reason == nil || choice.finish_reason == "stop",
                  !choice.message.content.isEmpty, choice.message.content.utf8.count < 40000 else {
                throw PhotoAIError(message:L10n.tr("回复为空、被截断或格式不兼容，请检查视觉模型和输出模式。"))
            }
            return choice.message.content
        } catch let error as PhotoAIError { throw error }
        catch {
            try Task.checkCancellation()
            throw PhotoAIError(message:L10n.tr("无法连接云端，请检查网络、地址和证书。"))
        }
    }

    static func httpError(_ status: Int) -> PhotoAIError {
        let hint: String
        switch status {
        case 300...399: hint = "出于隐私考虑已拒绝跳转，请填最终地址。"
        case 401,403: hint = "请检查 API Key、地域和模型权限。"
        case 404: hint = "请检查 Base URL 和模型 ID。"
        case 429: hint = "请求过于频繁或配额不足。"
        case 400,422: hint = "请确认模型支持图片，或关闭 JSON 模式重试。"
        default: hint = "云端请求失败，请检查服务商状态。"
        }
        return PhotoAIError(message:"HTTP \(status) · " + L10n.tr(hint))
    }

    func test() async throws {
        let red = Bool.random()
        let color = red ? CIColor(red:1,green:0,blue:0) : CIColor(red:0,green:0,blue:1)
        let image = CIImage(color:color).cropped(to:CGRect(x:0,y:0,width:128,height:128))
        guard let jpeg = Engine.ctx.jpegRepresentation(of:image,colorSpace:Engine.srgb) else { throw URLError(.cannotDecodeContentData) }
        let answer = try await request(jpeg:jpeg,prompt:"Identify the solid image color. Return only JSON with key color and value red or blue in lowercase.",tokens:128)
        let result = try? JSONDecoder().decode([String:String].self,from:Data(answer.utf8))
        guard result?["color"] == (red ? "red" : "blue") else {
            throw PhotoAIError(message:L10n.tr("连接成功，但模型没有按 JSON 正确识别测试色块。"))
        }
    }

    /// Only share numerical edit settings. Omit filenames, user-defined names, brush paths and profile metadata.
    static func context(_ base: EditParams) -> EditParams {
        var p = EditParams()
        for path in PhotoAIPlan.keys.values { p[keyPath:path] = base[keyPath:path] }
        for path in PhotoAIPlan.curveKeys.values { p[keyPath:path] = base[keyPath:path] }
        for path in PhotoAIPlan.gradeKeys.values { p[keyPath:path] = base[keyPath:path] }
        p.hsl = base.hsl
        p.portrait = base.portrait
        return p
    }

    static func instructions(_ base: EditParams) -> String {
        let keys = PhotoAIPlan.keys.keys.sorted().map { key -> String in
            let range = PhotoAIPlan.range(key,local:false)
            return "\(key)[\(range.lowerBound),\(range.upperBound)]"
        }
        return """

        Output ONLY a JSON object, always include {"summary":"...","adjustments":{},"masks":[]}.
        Allowed global keys and ranges: \(keys.joined(separator:", ")).
        Local keys: \(PhotoAIPlan.localKeys.keys.sorted().joined(separator:", ")).
        Existing masks (already rendered): \(base.masks.map { $0.kind.rawValue }.joined(separator:", ")).
        Use only mask kinds subject, person, foreground, linear, radial or luminanceRange.
        Example: {"summary":"提亮暗部","adjustments":{"shadows":12},"masks":[]}
        """
    }
}

struct CloudAccessRow: View {
    @ObservedObject var editor: PhotoAIEditor
    @State private var showSettings = false

    var body: some View {
        VStack(alignment:.leading,spacing:5) {
            HStack {
                if let cloud = editor.cloud {
                    Label(cloud.destination,systemImage:"cloud.fill").lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button(L10n.tr("切回本地")) { editor.useCloud(nil) }
                } else {
                    Label(L10n.tr("本地推理"),systemImage:"cpu")
                    Spacer()
                }
                Button(L10n.tr("云端 API…")) { showSettings = true }
            }
            if let cloud = editor.cloud {
                Text(cloud.profile.model + " · " + L10n.tr("生成时可能发送预览图并产生费用。"))
                    .foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
        .controlSize(.small).font(.system(size:11))
        .disabled(editor.busy)
        .sheet(isPresented:$showSettings) { CloudSettings(editor:editor).workspaceNestedSheet() }
    }
}

private struct CloudSettings: View {
    @ObservedObject var editor: PhotoAIEditor
    @Environment(\.dismiss) private var dismiss
    @State private var profile = CloudProfile()
    @State private var remember = false
    @State private var tutorial = false
    @State private var confirmDelete = false
    @State private var testTask: Task<Void,Never>?
    @State private var status = ""
    @State private var failed = false

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Label(L10n.tr("云端视觉 API"),systemImage:"cloud").font(.title2.bold())
                Spacer()
                Button(L10n.tr("导入 JSON…")) { importFile() }
                Button(L10n.tr("读取钥匙串")) {
                    do { replace(try CloudVault.read()); remember = true }
                    catch { report(error) }
                }
            }
            .disabled(testTask != nil)
            VStack(alignment:.leading,spacing:10) {
                HStack {
                    Text(L10n.tr("快速填写")).foregroundStyle(.secondary)
                    Button(L10n.tr("阿里云百炼 · 北京")) { replace(CloudProfile()) }
                    Button(L10n.tr("自定义 OpenAI 兼容服务")) { replace(CloudProfile(baseURL:"",model:"")) }
                }.controlSize(.small)
                Grid(alignment:.leading,horizontalSpacing:12,verticalSpacing:10) {
                    GridRow {
                        Text("Base URL")
                        TextField("https://…/v1",text:Binding(get:{ profile.baseURL },set:{
                            if profile.baseURL != $0 { profile.apiKey = nil }
                            profile.baseURL = $0
                            status = ""
                        }))
                    }
                    GridRow {
                        Text(L10n.tr("模型 ID"))
                        TextField("qwen3-vl-plus",text:$profile.model)
                    }
                    GridRow {
                        Text("API Key")
                        SecureField(L10n.tr("粘贴服务商签发的密钥"),text:Binding(get:{profile.apiKey ?? ""},set:{profile.apiKey = $0}))
                    }
                }.textFieldStyle(WorkspaceTextFieldStyle())
                HStack {
                    Toggle(L10n.tr("JSON 模式"),isOn:Binding(get:{profile.jsonMode != false},set:{profile.jsonMode = $0}))
                    Toggle(L10n.tr("启用时保存到钥匙串"),isOn:$remember)
                    Spacer()
                    Button(L10n.tr("删除已存配置…")) { confirmDelete = true }
                }.controlSize(.small)
            }
            .disabled(testTask != nil)
            .onChange(of:profile.model) { _,_ in status = "" }
            .onChange(of:profile.apiKey) { _,_ in status = "" }
            .onChange(of:profile.jsonMode) { _,_ in status = "" }
            Divider()
            DisclosureGroup(L10n.tr("接入教程与配置示例"),isExpanded:$tutorial) {
                VStack(alignment:.leading,spacing:6) {
                    Text(L10n.tr("1. 在服务商控制台创建密钥并开通视觉模型。百炼北京可直接用预设，其他地域请换用对应地址。"))
                    Text(L10n.tr("2. 输入 Base URL、模型 ID，最后粘贴密钥。更改地址会清空密钥。也可导入如下 JSON 文件。"))
                    Text(#"{"baseURL":"https://dashscope.aliyuncs.com/compatible-mode/v1","model":"qwen3-vl-plus","jsonMode":true}"#)
                        .font(.system(size:11,design:.monospaced)).textSelection(.enabled)
                    Text(L10n.tr("3. 测试通过后启用，输入“自然通透，平衡明暗”生成建议。若不支持 JSON 模式，可关闭后重试。"))
                    HStack {
                        Link(L10n.tr("百炼密钥指南"),destination:URL(string:"https://help.aliyun.com/zh/model-studio/get-api-key")!)
                        Link(L10n.tr("视觉模型文档"),destination:URL(string:"https://help.aliyun.com/zh/model-studio/vision")!)
                    }
                }.font(.callout).padding(.top,6).fixedSize(horizontal:false,vertical:true)
            }
            VStack(alignment:.leading,spacing:5) {
                Text(L10n.tr("测试仅发送合成色块。启用后，生成或快捷操作可能发送最长边 1024 像素的预览、指令、参数和本次云端对话摘要。裁切、校验重试及成片复核可能另行计费。"))
                Text(L10n.tr("请核对目标地址并确认有权发送照片。关闭工作台后恢复本地模式。"))
            }.font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            if !status.isEmpty {
                Text(status).foregroundStyle(failed ? WorkspaceTokens.error : WorkspaceTokens.success).font(.callout)
            }
            HStack {
                if testTask != nil {
                    Button(L10n.tr("取消测试")) {
                        testTask?.cancel()
                        testTask = nil
                        status = L10n.tr("已取消测试")
                    }
                    ProgressView().controlSize(.small)
                } else {
                    Button(L10n.tr("测试连接")) { test() }
                }
                Spacer()
                Button(L10n.tr("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L10n.tr("同意并启用云端")) { enable() }
                    .buttonStyle(WorkspaceButtonStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(testTask != nil)
            }
        }
        .padding(22).frame(width:560)
        .onAppear { if let current = editor.cloud { profile = current.profile } }
        .onDisappear { testTask?.cancel(); profile.apiKey = nil }
        .alert(L10n.tr("删除钥匙串中的云端配置并切回本地？"),isPresented:$confirmDelete) {
            Button(L10n.tr("取消"),role:.cancel) {}
            Button(L10n.tr("删除"),role:.destructive) {
                do { try CloudVault.remove(); editor.useCloud(nil); dismiss() }
                catch { report(error) }
            }
        }
    }

    private func replace(_ new: CloudProfile) {
        profile = new
        status = ""
        remember = false
    }
    private func report(_ error: Error) {
        failed = true
        status = (error as? PhotoAIError)?.message ?? L10n.tr("操作失败，请检查配置。")
    }
    private func importFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { replace(try CloudProfile.imported(url)) } catch { report(error) }
    }
    private func test() {
        status = ""
        testTask = Task {
            defer { testTask = nil }
            do {
                let cloud = try CloudVision(profile)
                try await cloud.test()
                try Task.checkCancellation()
                failed = false
                status = L10n.tr("连接成功，视觉识别和 JSON 输出正常。")
            } catch { if !Task.isCancelled { report(error) } }
        }
    }
    private func enable() {
        do {
            let cloud = try CloudVision(profile)
            if remember { try CloudVault.save(cloud.profile) }
            editor.useCloud(cloud)
            dismiss()
        } catch { report(error) }
    }
}
