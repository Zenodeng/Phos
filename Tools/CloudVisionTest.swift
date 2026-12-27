import AppKit
import CoreImage
import ImageIO

#if PHOS_APP_TESTING
private final class MockVision: URLProtocol {
    static var status = 200
    static var answer = ""
    static var calls = 0
    static var prompt = ""
    static var wantsJSON = true

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        Self.calls += 1
        precondition(request.url?.absoluteString == "https://mock.invalid/v1/chat/completions")
        precondition(request.value(forHTTPHeaderField:"Authorization") == "Bearer test-only")
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating:0,count:8192)
            while true {
                let n = stream.read(&buffer,maxLength:buffer.count)
                if n <= 0 { break }
                body.append(contentsOf:buffer.prefix(n))
            }
        }
        let payload = try! JSONSerialization.jsonObject(with:body) as! [String:Any]
        precondition(payload["model"] as? String == "unit-vision" && payload["adapter_path"] == nil)
        precondition((payload["response_format"] != nil) == Self.wantsJSON)
        let msg = (payload["messages"] as! [[String:Any]])[0]
        let content = msg["content"] as! [[String:Any]]
        let prompt = content[0]["text"] as! String
        Self.prompt = prompt
        precondition(!prompt.contains("SECRET_MASK") && !prompt.contains("test-only") && !prompt.contains("/Users/"))
        let uri = (content[1]["image_url"] as! [String:String])["url"]!
        precondition(uri.hasPrefix("data:image/jpeg;base64,"))
        let image = Data(base64Encoded:String(uri.split(separator:",")[1]))!
        let source = CGImageSourceCreateWithData(image as CFData,nil)!
        let cg = CGImageSourceCreateImageAtIndex(source,0,nil)!
        let metadata = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as! [String:Any]
        precondition(metadata[kCGImagePropertyGPSDictionary as String] == nil)
        precondition(max(cg.width,cg.height) <= 1024)
        var answer = Self.answer
        if prompt.contains("solid image color") {
            precondition(cg.width == 128 && cg.height == 128)
            var pixel = [UInt8](repeating:0,count:4)
            Engine.ctx.render(CIImage(cgImage:cg),toBitmap:&pixel,rowBytes:4,bounds:CGRect(x:0,y:0,width:1,height:1),format:.RGBA8,colorSpace:Engine.srgb)
            answer = pixel[0] > pixel[2] ? #"{"color":"red"}"# : #"{"color":"blue"}"#
        }
        let data = try! JSONSerialization.data(withJSONObject:["choices":[["message":["content":answer],"finish_reason":"stop"]]])
        client?.urlProtocol(self,didReceive:HTTPURLResponse(url:request.url!,statusCode:Self.status,httpVersion:nil,headerFields:nil)!,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@main struct CloudVisionTest {
    @MainActor static func main() async throws {
        func check(_ ok:Bool,_ label:String) {
            precondition(ok,label)
            print("PASS",label)
            fflush(stdout)
        }
        let dir = URL(fileURLWithPath:CommandLine.arguments[1])
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)
        let json = dir.appendingPathComponent("config.json")
        try Data(#"{"baseURL":"https://mock.invalid/v1/chat/completions/","model":"unit-vision"}"#.utf8).write(to:json)
        var p = try CloudProfile.imported(json)
        check(p.apiKey == nil && (try? p.validated()) == nil,"import contains no implicit key")
        p.apiKey = "test-only"
        p = try p.validated()
        check(p.baseURL == "https://mock.invalid/v1","normalize complete endpoint")
        for address in ["http://mock.invalid","https://user:pass@mock.invalid","https://mock.invalid/v1?api_key=x","https://mock.invalid/#fragment","https://mock.invalid/../api"] {
            var bad = p
            bad.baseURL = address
            check((try? bad.validated()) == nil,"reject unsafe address")
        }
        var badKey = p
        badKey.apiKey = "test\r\nX-Test: bad"
        check((try? badKey.validated()) == nil,"header validation")
        try CloudVault.save(p)
        defer { try? CloudVault.remove() }
        var saved = try CloudVault.read()
        check(saved.apiKey == p.apiKey && saved.model == p.model,"isolated Keychain round trip")
        saved.model = "updated"
        try CloudVault.save(saved)
        check((try? CloudVault.read().model) == "updated","Keychain update")
        try CloudVault.remove()
        check((try? CloudVault.read()) == nil,"Keychain deletion")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockVision.self]
        let cloud = try CloudVision(p,configuration:config)
        try await cloud.test()
        check(MockVision.calls == 1,"synthetic vision challenge")
        p.jsonMode = false
        MockVision.wantsJSON = false
        try await CloudVision(p,configuration:config).test()
        check(MockVision.calls == 2,"plain output option")
        MockVision.wantsJSON = true
        for code in [302,401,403,404,429,500] {
            MockVision.status = code
            do { try await cloud.test(); fatalError("expected HTTP failure") }
            catch { check(error.localizedDescription.contains(String(code)) && !error.localizedDescription.contains("test-only"),"sanitized HTTP \(code)") }
        }
        MockVision.status = 200
        let fixture = URL(fileURLWithPath:CommandLine.arguments[2])
        let file = dir.appendingPathComponent("demo.jpg")
        try FileManager.default.copyItem(at:fixture,to:file)
        let state = AppState()
        state.openFolder(dir)
        for _ in 0..<1000 {
            if state.source != nil && !state.previewing && state.preview != nil { break }
            try await Task.sleep(nanoseconds:20_000_000)
        }
        let base = state.params
        let preview = try PhotoAIEditor.preview(source:state.source!,params:base)
        let service = PhotoAIService.shared
        var mask = Mask()
        mask.name = "SECRET_MASK"
        var context = base
        context.masks = [mask]
        MockVision.answer = #"{"summary":"微调","adjustments":{"shadows":12},"masks":[]}"#
        let plan = try await service.plan(jpeg:preview.1,instruction:"平衡明暗",base:context,cloud:cloud)
        check(plan.adjustments["shadows"] == 12 && MockVision.prompt.contains("Existing masks"),"cloud plan, no private mask names")
        MockVision.answer = #"{"x":0.05,"y":0.05,"width":0.9,"height":0.9}"#
        let calls = MockVision.calls
        let protected = try await service.crop(jpeg:preview.1,instruction:"适度裁去左边缘",cloud:cloud)
        check(MockVision.calls == calls+2 && protected.width == 1,"unsafe crop retried then rejected")
        MockVision.answer = #"{"x":0.02,"y":0.02,"width":0.96,"height":0.96}"#
        let framed = try await service.crop(jpeg:preview.1,instruction:"适度裁去左边缘",cloud:cloud)
        check(MockVision.calls == calls+3 && framed.width == 0.96,"cloud composition")
        let editor = PhotoAIEditor()
        check(editor.cloud == nil,"local by default")
        editor.useCloud(cloud)
        func run(_ instruction: String) async throws {
            editor.generate(state:state,instruction:instruction,autoCrop:true)
            while editor.busy { try await Task.sleep(nanoseconds:10_000_000) }
        }
        MockVision.answer = #"{"summary":"提亮阴影","adjustments":{"shadows":14},"masks":[]}"#
        try await run("自然通透，平衡明暗")
        check(editor.candidate?.shadows == 14 && state.params == base,"preview isolated from original")
        let first = editor.candidate!
        MockVision.answer = #"{"summary":"bad","adjustments":{"exposure":500},"masks":[]}"#
        let before = MockVision.calls
        try await run("稍微提亮")
        check(editor.candidate == first && MockVision.calls == before+2,"invalid edits rejected after bounded retry")
        MockVision.answer = #"{"summary":"增强对比","adjustments":{"contrast":8},"masks":[]}"#
        try await run("提高对比度")
        check(MockVision.prompt.contains("自然通透") && editor.candidate?.shadows == 14,"same-provider history")
        editor.useCloud(try CloudVision(p,configuration:config))
        MockVision.wantsJSON = false
        MockVision.answer = #"{"summary":"增加鲜艳度","adjustments":{"vibrance":15},"masks":[]}"#
        try await run("增加鲜艳度")
        check(!MockVision.prompt.contains("自然通透") && editor.candidate?.vibrance == 15,"provider switch excludes previous conversation")
        check(state.applyAICandidate(editor.candidate!,statusMessage:"test"),"apply")
        state.undo()
        check(state.params == base,"undo restores all edits")
        editor.useCloud(nil)
        check(editor.cloud == nil,"local mode restored")
        print("PASS cloud integration")
    }
}
#endif
