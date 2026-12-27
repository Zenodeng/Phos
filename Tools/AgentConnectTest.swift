import AppKit
import SwiftUI
import CoreImage
import Darwin

@main struct AgentConnectTest {
    static func check(_ ok: Bool,_ text: String) {
        print(ok ? "PASS" : "FAIL", text)
        fflush(stdout)
        if !ok { exit(1) }
    }

    @MainActor static func snapshot(_ state: AppState, expanded: Bool, root: URL,
                                    native: Bool = false, accessible: Bool = false, prefix: String = "") async throws {
        let options = WorkspaceAccessibilityOptions(reduceTransparency:accessible,increaseContrast:accessible,reduceMotion:accessible)
        let view = NativeAIWorkspaceView(expanded:expanded).environmentObject(state)
            .environment(\.workspaceNativeGlassDisabled,!native)
            .environment(\.workspaceAccessibility,options)
            .background(Color(nsColor:.windowBackgroundColor))
        let host = NSHostingView(rootView:view)
        let size = CGSize(width: expanded ? 720 : 340, height: expanded ? 630 : 560)
        let window = NSWindow(contentRect:CGRect(origin:.zero,size:size),styleMask:.borderless,backing:.buffered,defer:false)
        window.appearance = NSAppearance(named:expanded ? .aqua : .darkAqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds:400_000_000)
        host.layoutSubtreeIfNeeded()
        let bitmap = host.bitmapImageRepForCachingDisplay(in:host.bounds)!
        host.cacheDisplay(in:host.bounds,to:bitmap)
        try bitmap.representation(using:.png,properties:[:])!.write(to:root.appendingPathComponent(prefix + (expanded ? "sheet.png" : "compact.png")))
        print("Panel content size",host.fittingSize,"host",host.bounds.size)
        check(host.fittingSize.width <= size.width + 1,"agent panel fits width")
        check(host.fittingSize.height <= size.height + 1,"agent panel fits height")
        window.contentView = nil
    }

    // Retain the same scroll view through a long conversation, a reset and an
    // agent change. A new hosting window for each screenshot hides stale offsets.
    @MainActor static func historyWorkflow(_ root: URL, expanded: Bool) async throws {
        _ = NSApplication.shared
        let state = AppState()
        state.nativeAITab = .agent
        let agent = state.photoAgent
        defer { agent.reset() }
        let view = NativeAIWorkspaceView(expanded:expanded).environmentObject(state)
            .environment(\.workspaceNativeGlassDisabled,true)
            .background(Color(nsColor:.windowBackgroundColor))
        let size = expanded ? CGSize(width:720,height:630) : CGSize(width:340,height:560)
        var host = NSHostingView(rootView:view)
        let window = NSWindow(contentRect:CGRect(origin:.zero,size:size),styleMask:.borderless,backing:.buffered,defer:false)
        window.appearance = NSAppearance(named:expanded ? .aqua : .darkAqua)
        window.contentView = host
        defer { window.contentView = nil }
        let prefix = expanded ? "sheet-" : "compact-"
        func render(_ step: String) async throws -> Data {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(nanoseconds:400_000_000)
            host.layoutSubtreeIfNeeded()
            let bitmap = host.bitmapImageRepForCachingDisplay(in:host.bounds)!
            host.cacheDisplay(in:host.bounds,to:bitmap)
            try bitmap.representation(using:.png,properties:[:])!.write(to:root.appendingPathComponent(prefix+step+".png"))
            let image = bitmap.cgImage!
            // Compare only the centre of the pane. Ignore the timer, input,
            // buttons and scroll indicators. Use the same machine as reference.
            let area = CGRect(x:0.06*size.width,y:0.32*size.height,width:0.80*size.width,height:0.36*size.height)
            let scale = CGFloat(image.width)/size.width
            let crop = image.cropping(to:area.applying(.init(scaleX:scale,y:scale)).integral)!
            let pixels = CGContext(data:nil,width:crop.width,height:crop.height,bitsPerComponent:8,bytesPerRow:crop.width,
                                   space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue)!
            pixels.draw(crop,in:CGRect(x:0,y:0,width:crop.width,height:crop.height))
            return Data(bytes:pixels.data!,count:pixels.bytesPerRow*pixels.height)
        }
        func changed(_ a:Data, _ b:Data) -> Int {
            precondition(a.count == b.count)
            return zip(a,b).reduce(0) { $0 + (abs(Int($1.0)-Int($1.1)) > 32 ? 1 : 0) }
        }
        func fill() {
            agent.record("Codex","Connected.")
            for (i,lines) in [2,12,2,10,1,17,1,1,1,1].enumerated() {
                let text = (1...lines).map { n in n % 4 == 0 ? "" : "Selection \(i) — **photo \(n)** is ready." }.joined(separator:"\n")
                agent.record(i%2 == 0 ? "Phos" : "Codex",text)
            }
        }
        let empty = try await render("initial")
        fill()
        let long = try await render("history")
        agent.reset()
        let cleared = try await render("cleared")
        fill()
        _ = try await render("refilled")
        agent.chooseRelay(true)
        _ = try await render("switched")
        let question = "First question after switching agents. Please reply with a short greeting."
        agent.prompt = question
        agent.send(state)
        check(agent.relay?.pending == question && agent.events.last?.body == question && !agent.external,
              "the new conversation holds exactly the expected text without photo access")
        let actual = try await render("first")
        window.contentView = nil
        host = NSHostingView(rootView:view)
        window.contentView = host
        let expected = try await render("fresh")
        print(prefix,"layout changes",changed(empty,long),"after reset",changed(empty,cleared),"first question",changed(actual,expected))
        check(changed(empty,long)>100,"long transcript is visibly different from the empty prompt")
        check(changed(empty,cleared)<20,"reset visibly restores the empty prompt in the mounted window")
        check(changed(actual,expected)<20,"first message after switching is visible without reopening the panel")
    }

    @MainActor static func main() async throws {
        if CommandLine.arguments.dropFirst().first == "--agent-mcp" { PhosMCP.run(); return }
        if CommandLine.arguments.dropFirst().first == "--agent-call" { PhosMCP.runCall(); return }
        // The scanner returns physical paths. Foundation's standardizedFileURL
        // collapses /private/tmp to /tmp on macOS, unlike the URLs in its result.
        guard let physical = realpath(CommandLine.arguments[1],nil) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        let root = URL(fileURLWithPath:String(cString:physical),isDirectory:true)
        free(physical)
        if ProcessInfo.processInfo.environment["PHOS_WORKFLOW_TEST"] == "panel" {
            for expanded in [true,false] { try await historyWorkflow(root,expanded:expanded) }
            return
        }
        if let mode = ProcessInfo.processInfo.environment["PHOS_WORKFLOW_TEST"], mode != "0" {
            try await workflow(root,live:mode == "live")
            return
        }
        let folder = root.appendingPathComponent("synthetic")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
        let bounds = CGRect(x:0,y:0,width:900,height:600)
        let gradient = CIFilter(name:"CILinearGradient",parameters:[
            "inputPoint0":CIVector(x:0,y:0),"inputPoint1":CIVector(x:900,y:0),
            "inputColor0":CIColor(red:0.04,green:0.03,blue:0.02),"inputColor1":CIColor(red:0.82,green:0.82,blue:0.82)
        ])!.outputImage!.cropped(to:bounds)
        let patch = CIImage(color:CIColor(red:0.04,green:0.12,blue:0.88)).cropped(to:CGRect(x:280,y:130,width:340,height:340))
        let chart = patch.composited(over:gradient).transformed(by:CGAffineTransform(scaleX:2,y:2))
        let file = folder.appendingPathComponent("PRIVATE_TEST_CHART.jpg")
        try Engine.ctx.writeJPEGRepresentation(of:chart,to:file,colorSpace:Engine.srgb)
        let original = try Data(contentsOf:file)
        _ = NSApplication.shared
        let s = AppState()
        s.openFolder(folder)
        for _ in 0..<600 {
            if s.source != nil && !s.previewing && s.preview != nil { break }
            try await Task.sleep(nanoseconds:50_000_000)
        }
        check(s.current?.url.lastPathComponent == file.lastPathComponent && s.source != nil && s.preview != nil, "decoded synthetic photo with live canvas")
        func checkCanvas(_ label: String) async throws {
            let expected = PreviewFrame.fingerprint(s.params)
            for _ in 0..<500 {
                if let frame = s.previewFrame, frame.key.photoID == s.current?.id, !frame.isInteractiveDraft,
                   frame.key.paramsFingerprint.hasPrefix(expected) && !s.previewing {
                    let png = NSBitmapImageRep(cgImage:frame.image).representation(using:.png,properties:[:])!
                    try png.write(to:root.appendingPathComponent(label+".png"))
                    check(true,"published canvas matches " + label)
                    return
                }
                try await Task.sleep(nanoseconds:20_000_000)
            }
            check(false,"canvas did not publish " + label)
        }
        let a = s.photoAgent
        let model = WorkspaceWindowModel(state:s)
        model.perform(.agentWorkspace)
        check(s.nativeAITab == .agent && s.showNativeAI, "workspace opens Agent tab")
        if ProcessInfo.processInfo.environment["PHOS_AGENT_SNAPSHOTS"] == "1" {
            try await snapshot(s,expanded:false,root:root)
        }
        let base = s.params
        try await checkCanvas("initial")
        let disabled = await a.call("phos_state",[:],from:.external)
        check(disabled.failed,"disconnected by default")
        a.connect(s)
        check(a.external,"same-user external endpoint")
        do {
            let duplicate = try AgentSocket()
            duplicate.close()
            check(false,"second window cannot steal session")
        } catch { check(true,"second window cannot steal session") }
        func call(_ name: String, _ args: AgentJSON = [:]) async -> AgentReply { await a.call(name,args,from:.external) }
        func revision() async throws -> String {
            let reply = await call("phos_state")
            check(!reply.failed && !reply.text.contains("PRIVATE_TEST_CHART") && !reply.text.contains(root.path),"projected state without file identity")
            return (try JSONSerialization.jsonObject(with:Data(reply.text.utf8)) as! AgentJSON)["revision"] as! String
        }
        let rev = try await revision()
        check(await call("phos_preview").failed,"preview opt-in")
        check(await call("phos_adjust",["revision":rev,"exposure":1]).failed,"write opt-in")
        a.allowEdits = true
        a.sharePreview = true
        let image = await call("phos_preview")
        check(image.image != nil,"native JPEG preview")
        let scaled = CIImage(data:image.image!)!
        check(chart.extent.width == 1800 && scaled.extent.width == 1024 && scaled.extent.height <= 684,"1800px source limited to 1024px preview")
        check(image.image!.range(of:Data("Exif".utf8)) == nil && image.image!.range(of:Data("Photoshop".utf8)) == nil,"preview excludes EXIF and Photoshop blocks")
        try image.image!.write(to:root.appendingPathComponent("before.jpg"))
        for args in [["revision":rev,"exposure":99] as AgentJSON,["revision":rev,"exposure":true],["revision":rev,"path":"/tmp"],["revision":rev,"curves":["rgb":[[0,1],[1,0]]]]] {
            check(await call("phos_adjust",args).failed && s.params == base,"reject invalid edit without side effects")
        }
        let restricted = Task { @MainActor in await call("phos_preview") }
        await Task.yield()
        a.sharePreview = false
        let revoked = await restricted.value
        check(revoked.failed && revoked.image == nil,"revoked preview cannot finish sharing")
        a.sharePreview = true
        let editToken = s.parameterEdits.begin()
        check(await call("phos_adjust",["revision":rev,"exposure":1]).failed && s.params == base,"pending slider edit blocks writing")
        _ = s.parameterEdits.complete(editToken)
        s.sidecarReadFailed = true
        check(await call("phos_adjust",["revision":rev,"exposure":1]).failed && s.params == base,"read-only sidecar blocks writing")
        s.sidecarReadFailed = false
        var hand = base
        hand.temperature = 4
        s.commit(hand)
        check(await call("phos_adjust",["revision":rev,"temperature":42]).failed && s.params == hand,"manual edit invalidates revision")
        let edit = await call("phos_adjust",["revision":try await revision(),"exposure":0.45,"hsl":["blue":["sat":-12]],
            "masks":[["kind":"linear","geometry":["x0":0,"x1":1,"y0":0,"y1":0],"adjustments":["shadows":12]] as AgentJSON]])
        check(!edit.failed && s.params.masks.count == 1 && s.params.hsl.blue.sat == -12 && s.params.temperature == 4,"mask + HSL + exposure preserve manual edits")
        check(SidecarStore.load(for:file)?.params == s.params,"native sidecar includes mask and HSL")
        try await checkCanvas("native-adjusted")
        let edited = await call("phos_preview")
        check(edited.image != image.image,"render reflects committed edit")
        try edited.image?.write(to:root.appendingPathComponent("adjusted.jpg"))
        check(!(await call("phos_undo",["revision":try await revision()])).failed && s.params == hand,"undo preserves prior manual adjustment")
        check(await call("phos_undo",["revision":try await revision()]).failed,"cannot undo unrelated history")
        if ProcessInfo.processInfo.environment["PHOS_AGENT_LIVE"] == "1" {
            func send(_ input: String) async throws {
                a.prompt = input
                a.send(s)
                for _ in 0..<1850 {
                    if !a.busy { break }
                    try await Task.sleep(nanoseconds:100_000_000)
                }
                for event in a.events.suffix(7) { print(event.title,event.body.prefix(320)) }
                fflush(stdout)
                check(!a.busy,"Codex turn returned")
            }
            try await send("这是合成测试图。必须用 phos_state 读取参数并用 phos_preview 看图，告诉我正中央方块的颜色。用 phos_adjust 仅将曝光绝对值设为 0.35 EV，再看一次预览确认。请记住本轮测试代号「海盐」。")
            check(s.params.exposure == 0.35 && s.params.temperature == 4,"real app-server tool edit")
            try await checkCanvas("codex-internal")
            try Data("ready".utf8).write(to:root.appendingPathComponent("ready"))
            for _ in 0..<2400 {
                if FileManager.default.fileExists(atPath:root.appendingPathComponent("external.done").path) { break }
                try await Task.sleep(nanoseconds:100_000_000)
            }
            check(s.params.shadows == 17 && s.params.exposure == 0.35,"external MCP edit visible inside Phos")
            try await checkCanvas("codex-external")
            var manual = s.params
            manual.temperature = 9
            s.commit(manual)
            try await send("说出上一轮的测试代号。重新读取当前参数，报告阴影和色温值。只将对比度绝对值设为 11，保留其他参数。")
            check(s.params.shadows == 17 && s.params.temperature == 9 && s.params.contrast == 11 && s.params.exposure == 0.35,"second turn preserves external + manual changes")
            check(a.events.last?.body.contains("海盐") == true,"same dedicated Codex thread")
            try await checkCanvas("codex-continuation")
            a.restore()
            check(s.params == manual,"Phos restores just the last internal edit")
        }
        if ProcessInfo.processInfo.environment["PHOS_AGENT_SNAPSHOTS"] == "1" {
            try await snapshot(s,expanded:true,root:root)
        }
        check(SidecarStore.load(for:file)?.params == s.params,"sidecar readback matches live parameters")
        try await checkCanvas("restored")
        let reread = try Data(contentsOf:file)
        check(original == reread,"original file byte-identical")
        if ProcessInfo.processInfo.environment["PHOS_AGENT_LIVE"] == "1" {
            // Stop synchronously before the callback can run. No late result may apply.
            let saved = s.params
            a.stopCodex()
            a.prompt = "取消测试，保持照片不变。"
            a.send(s)
            check(a.busy,"new Codex turn starts")
            a.stopCodex()
            try await Task.sleep(nanoseconds:500_000_000)
            check(!a.busy && s.params == saved && a.external,"stopping child preserves external connection and saved work")
        }
        let expired = try await revision()
        a.disconnect()
        check(await call("phos_state").failed,"manual disconnect blocks reads")
        check(!a.allowEdits && !a.sharePreview && !a.canRestore,"disconnect clears single-photo permissions")
        a.connect(s)
        check(!a.allowEdits && !a.sharePreview,"same photo reconnects read-only")
        a.allowEdits = true
        check(await call("phos_adjust",["revision":expired,"contrast":92]).failed,"reconnect rejects old revision")
        // Switch to a different real fixture, rather than just emptying the selection.
        let second = folder.appendingPathComponent("chart-two.jpg")
        try original.write(to:second)
        s.items.append(PhotoItem(url:second))
        check(s.select(s.items.count-1),"second photo selected")
        check(!a.external && !a.sharePreview && !a.allowEdits && a.events.isEmpty,"selection revokes permissions and chat")
        check(await call("phos_state").failed,"old session cannot read")
        check(!FileManager.default.fileExists(atPath:SidecarStore.url(for:second).path),"new photo has no Agent sidecar")
        print("ALL PASS")
    }
}
