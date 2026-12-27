import AppKit
import CoreImage
import ImageIO

extension AgentConnectTest {
    // Five crisp distinct charts, a byte-for-byte duplicate, and one featureless gradient.
    private static func charts(_ folder: URL) throws -> [URL:Data] {
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
        var originals = [URL:Data]()
        let bounds = CGRect(x:0,y:0,width:900,height:600)
        let gradient = CIFilter(name:"CILinearGradient",parameters:[
            "inputPoint0":CIVector(x:0,y:0),"inputPoint1":CIVector(x:900,y:0),
            "inputColor0":CIColor(red:0.12,green:0.1,blue:0.08),"inputColor1":CIColor(red:0.94,green:0.87,blue:0.75)
        ])!.outputImage!.cropped(to:bounds)
        for i in 1...7 {
            let file = folder.appendingPathComponent("CHART_0\(i).jpg")
            if i == 6 {
                try FileManager.default.copyItem(at:folder.appendingPathComponent("CHART_01.jpg"),to:file)
            } else if i == 7 {
                try Engine.ctx.writeJPEGRepresentation(of:gradient,to:file,colorSpace:Engine.srgb)
            } else {
                let ctx = CGContext(data:nil,width:900,height:600,bitsPerComponent:8,bytesPerRow:3600,
                                    space:Engine.srgb,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
                let tile = 9 + i*6
                ctx.setFillColor(red:0.04,green:0.06,blue:0.12,alpha:1)
                ctx.fill(bounds)
                for x in stride(from:0,to:900,by:tile) {
                    for y in stride(from:0,to:600,by:tile) where (x/tile+y/tile) % 2 == 0 {
                        ctx.setFillColor(red:0.95,green:0.82,blue:0.69,alpha:1)
                        ctx.fill(CGRect(x:x,y:y,width:tile,height:tile))
                    }
                }
                ctx.setFillColor(red:0.09*CGFloat(i),green:0.78-0.12*CGFloat(i),blue:0.91,alpha:1)
                ctx.fillEllipse(in:CGRect(x:120*i-20,y:65*i,width:200,height:200))
                try Engine.ctx.writeJPEGRepresentation(of:CIImage(cgImage:ctx.makeImage()!),to:file,colorSpace:Engine.srgb)
            }
            // Creation times emulate separate captures. Simultaneously generated charts look like a burst.
            let captured = Date(timeIntervalSince1970:1_700_000_000 + Double(i*31))
            try FileManager.default.setAttributes([.creationDate:captured,.modificationDate:captured],ofItemAtPath:file.path)
            originals[file] = try Data(contentsOf:file)
            var settings = EditParams()
            settings.vibrance = Double(i)
            guard SidecarStore.save(Sidecar(params:settings,rating:3),for:file) else { throw CocoaError(.fileWriteUnknown) }
        }
        return originals
    }

    /// All input files are local synthetic JPEGs. No initial sidecars or model access.
    @MainActor static func scaleWorkflow(_ root: URL) async throws {
        let environment = ProcessInfo.processInfo.environment
        let direct = environment["PHOS_WORKFLOW_TEST"] == "direct"
        let relayTest = environment["PHOS_WORKFLOW_TEST"] == "buddy" || direct
        let originals = try charts(root.appendingPathComponent("charts",isDirectory:true))
        let fm = FileManager.default
        let folder = root.appendingPathComponent("synthetic",isDirectory:true)
        try fm.createDirectory(at:folder,withIntermediateDirectories:false)
        let ordered = originals.keys.sorted { $0.path < $1.path }
        var files = [URL]()
        for n in 0..<42 {
            let file = folder.appendingPathComponent(String(format:"FRAME_%02d.jpg",n))
            let bytes = originals[ordered[n % 7]]!
            try bytes.write(to:file)
            // The first 7 look like a burst. The next 35 are separated in time.
            let time = Date(timeIntervalSince1970:1_700_000_000 + (n < 7 ? Double(n)*0.5 : Double(n)*31))
            try fm.setAttributes([.creationDate:time,.modificationDate:time],ofItemAtPath:file.path)
            files.append(file)
        }
        _ = NSApplication.shared
        let s = AppState()
        s.openFolder(folder)
        for _ in 0..<600 {
            if s.items.count == files.count && !s.folderLoading && s.source != nil && s.preview != nil { break }
            try await Task.sleep(nanoseconds:100_000_000)
        }
        let agent = s.photoAgent
        func runClient(_ client: AgentWorkBuddy) async throws {
            guard let session = agent.relay?.id else { check(false,"missing session"); return }
            agent.runWorkBuddy(client)
            guard let turn = agent.workBuddy else { check(false,"WorkBuddy launch"); return }
            check(turn.id != session && !agent.canRunWorkBuddy,"one temporary turn at a time")
            agent.runWorkBuddy(client)
            check(agent.workBuddy === turn,"double submission ignored")
            _ = try await relayRequest("phos_chat_read",["shareID":session],fails:true)
            for _ in 0..<1200 where agent.workBuddy != nil { try await Task.sleep(nanoseconds:100_000_000) }
            check(agent.workBuddy == nil,"WorkBuddy direct invocation finished")
            _ = try await relayRequest("phos_chat_read",["shareID":turn.id],fails:true)
        }
        var directClient: AgentWorkBuddy?
        if relayTest {
            agent.record("Codex","PRIVATE_CODEX_FIXTURE")
            agent.prompt = "PRIVATE_DRAFT"
            agent.chooseRelay(true)
            check(agent.events.isEmpty && agent.prompt.isEmpty,"no Codex history or draft carried into MCP")
            agent.testConnectionLifetime = 0.3
            agent.startRelay()
            let first = agent.relay?.id
            try await Task.sleep(nanoseconds:500_000_000)
            check(first != nil && agent.relay == nil && !agent.active,"text-only access expires")
            agent.testConnectionLifetime = nil
            agent.prompt = "临时测试代号是杉影。仅回代号，不操作照片。"
            agent.send(s)
            guard let relay = agent.relay else { check(false,"open chat"); return }
            check(first != relay.id && agent.chatOnly && !agent.external,"new room with fresh ID and no photo grant")
            check(relay.instruction.contains(relay.id) && !relay.instruction.contains("杉影"),"handoff contains no message body")
            agent.pair(s)
            check(!agent.pairing && agent.room == nil,"no simultaneous Codex pairing")
            agent.prompt = "不应替换第一问"
            agent.send(s)
            check(agent.relay?.pending == relay.pending && !agent.prompt.isEmpty,"pending protected against replacement")
            agent.prompt = ""
            s.nativeAITab = .agent
            if ProcessInfo.processInfo.environment["PHOS_AGENT_SNAPSHOTS"] == "1" {
                try await snapshot(s,expanded:false,root:root)
                try await snapshot(s,expanded:true,root:root)
            }
            if direct {
                guard environment["PHOS_WORKBUDDY_TEST_PORT"]?.isEmpty == false,
                      environment["PHOS_WORKBUDDY_TEST_HOME"]?.isEmpty == false,
                      let client = AgentWorkBuddy.applications.compactMap(AgentWorkBuddy.init)
                        .first(where:{ $0.title == environment["PHOS_WORKBUDDY_EDITION"] }) else {
                    check(false,"requires the isolated loopback test and installed WorkBuddy client")
                    return
                }
                directClient = client
                agent.runWorkBuddy(client)
                let cancelled = agent.workBuddy?.id
                agent.stopWorkBuddy()
                check(cancelled != nil && agent.workBuddy == nil && agent.relay?.pending == nil &&
                      agent.prompt == relay.pending,"stopped direct submission returned to draft")
                _ = try await relayRequest("phos_chat_read",["shareID":cancelled!],fails:true)
                agent.send(s)
                try await runClient(client)
                check(agent.relay?.pending == relay.pending && agent.canRunWorkBuddy &&
                      !agent.events.contains { $0.body == "NO_PICKUP" },"no pickup retains initial request and rejects untrusted final text")
                try await runClient(client)
                check(agent.relay?.lastReadInPhos == true && agent.events.filter { $0.body == "杉影" }.count == 1,"final answer adopted once after a valid read")
                _ = try await relayRequest("phos_chat_read",["shareID":relay.id])
                check(agent.relay?.lastReadInPhos == false,"desktop handoff takes over from direct mode")
                _ = try await relayRequest("phos_chat_reply",["shareID":relay.id,"chatRevision":agent.relay!.revision,
                                                              "userText":"测试温度设为 9。","answer":"记住了。"])
                try Data().write(to:root.appendingPathComponent("text.done"))
            } else {
                let data = try JSONSerialization.data(withJSONObject:["shareID":relay.id,"old":first!,"config":AgentRelay.config])
                try data.write(to:root.appendingPathComponent("relay.json"),options:.atomic)
            }
            for _ in 0..<900 where !fm.fileExists(atPath:root.appendingPathComponent("text.done").path) {
                try await Task.sleep(nanoseconds:100_000_000)
            }
            guard fm.fileExists(atPath:root.appendingPathComponent("text.done").path) else { check(false,"text relay timed out"); return }
            check(agent.events.contains(where:{ $0.body == "杉影" }) && agent.relay?.pending == nil,"reply from external client visible")
            check(agent.events.contains(where:{ $0.body == "测试温度设为 9。" }),"external turn visible")
            agent.prompt = "已撤回的指令"
            agent.send(s)
            agent.cancelPending()
            check(agent.relay?.pending == nil && agent.prompt == "已撤回的指令","cancel restores draft")
            agent.prompt = "请按上次温度选出五张并标为精选，调整温度后导出长边 800 的 JPEG。"
            agent.send(s)
        }
        agent.connect(s)
        let batch = agent.batch
        batch.grant(s,agent:agent)
        check(agent.external && batch.count == files.count,"42 fresh charts without sidecars")
        agent.allowEdits = true
        batch.parent = root.appendingPathComponent("deliveries",isDirectory:true)
        batch.exportAllowed = true
        try Data().write(to:root.appendingPathComponent("ready"))
        if let client = directClient {
            try await runClient(client)
            check(agent.events.filter { $0.body == "杉影，已导出 5 张。" }.count == 1,"no duplicate when CLI also posts its answer by MCP")
            if environment["PHOS_AGENT_SNAPSHOTS"] == "1" {
                try await snapshot(s,expanded:false,root:root,prefix:"delivered-")
                try await snapshot(s,expanded:true,root:root,prefix:"delivered-")
            }
            try Data().write(to:root.appendingPathComponent("external.done"))
        }
        for _ in 0..<2400 where !fm.fileExists(atPath:root.appendingPathComponent("external.done").path) {
            try await Task.sleep(nanoseconds:100_000_000)
        }
        check(fm.fileExists(atPath:root.appendingPathComponent("external.done").path),"external batch controller completed")
        if relayTest {
            check(agent.relay?.pending == nil && agent.events.contains(where:{$0.body.contains("杉影") && $0.body.contains("5 张")}),"WorkBuddy posted the batch receipt")
        }
        let selected = Set(s.items.filter { s.selectedPhotos.contains($0.id) }.map(\.url))
        check(selected.count == 5 && batch.selected.count == 5,"five unique originals selected")
        for (n,file) in files.enumerated() {
            let bytes = try Data(contentsOf:file)
            let record = SidecarStore.load(for:file)
            if relayTest && selected.contains(file) {
                check(record?.params.temperature == 9,"selected sidecar retains chat temperature 9")
            }
            guard bytes == originals[ordered[n%7]], selected.contains(file) ? (record?.picked == true) : record == nil else {
                check(false,"changed original, missed pick or sidecar outside selection #\(n)")
                return
            }
        }
        check(true,"42 originals byte-identical, only 5 selected sidecars created")
        let exports = try fm.contentsOfDirectory(at:batch.destination!,includingPropertiesForKeys:nil).filter { $0.pathExtension == "jpg" }
        check(Set(exports.map(\.lastPathComponent)) == Set(selected.map(\.lastPathComponent)),"exported only the chosen files")
        for url in exports {
            let decoded = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(url as CFURL,nil)!,0,nil)!
            check(max(decoded.width,decoded.height) == 800,"decoded 800px JPEG")
        }
        if relayTest {
            let previous = agent.relay?.id
            agent.selectionChanged(UUID())
            check(agent.relay?.id == previous && !agent.external && !agent.allowEdits && !batch.active && !batch.exportAllowed,"photo switch revokes access but retains chat")
            agent.chooseRelay(false)
            check(agent.relay == nil && agent.events.isEmpty && !agent.active && !agent.useRelay,"switch back to Codex closes room and clears conversation")
        }
        agent.reset()
    }

    /// Local-only integration check on copies of the photo collection shipped with Phos.
    @MainActor static func referenceWorkflow(_ root: URL) async throws {
        let library = URL(fileURLWithPath:"Resources/Models/PhotoMasters",isDirectory:true)
        let catalog = try JSONSerialization.jsonObject(with:Data(contentsOf:library.appendingPathComponent("catalog.json"))) as! [AgentJSON]
        let works = catalog.flatMap { $0["works"] as? [AgentJSON] ?? [] }.filter { $0["license"] as? String == "CC0" }
        let fm = FileManager.default
        let folder = root.appendingPathComponent("references",isDirectory:true)
        try fm.createDirectory(at:folder,withIntermediateDirectories:false)
        var originals = [URL:Data]()
        for (n,work) in works.enumerated() {
            let file = library.appendingPathComponent(String(work["id"] as! Int)+".jpg")
            let url = folder.appendingPathComponent(file.lastPathComponent)
            let bytes = try Data(contentsOf:file)
            try bytes.write(to:url)
            let date = Date(timeIntervalSince1970:1_710_000_000 + Double(60*n))
            try fm.setAttributes([.creationDate:date,.modificationDate:date],ofItemAtPath:url.path)
            originals[url] = bytes
        }
        _ = NSApplication.shared
        let s = AppState()
        s.openFolder(folder)
        for _ in 0..<600 {
            if !s.folderLoading && s.items.count == originals.count && s.source != nil && s.preview != nil { break }
            try await Task.sleep(nanoseconds:100_000_000)
        }
        let agent = s.photoAgent
        agent.connect(s)
        let batch = agent.batch
        batch.grant(s,agent:agent)
        check(batch.count == originals.count && batch.count >= 8 && !agent.sharePreview,"bundled CC0 sample copies, preview disabled: \(batch.count)")
        agent.allowEdits = true
        batch.parent = root.appendingPathComponent("deliveries",isDirectory:true)
        batch.exportAllowed = true
        func status() async throws -> AgentJSON {
            let result = await agent.call("phos_batch_state",[:],from:.external)
            return try JSONSerialization.jsonObject(with:Data(result.text.utf8)) as! AgentJSON
        }
        func job(_ name: String,_ input: AgentJSON) async throws {
            var request = input
            request["batchRevision"] = try await status()["batchRevision"]
            let result = await agent.call(name,request,from:.external)
            if result.failed { print(result.text) }
            check(!result.failed,"accepted "+name)
            for _ in 0..<2400 where batch.running { try await Task.sleep(nanoseconds:100_000_000) }
            let outcome = try await status()
            print(name,String(decoding:try JSONSerialization.data(withJSONObject:outcome,options:.sortedKeys),as:UTF8.self))
            check(outcome["status"] as? String == "completed" && outcome["operation"] as? String == name,name+" completed")
        }
        try await job("phos_cull",["limit":8,"markPicked":true])
        let chosen = s.items.filter { s.selectedPhotos.contains($0.id) }
        check(chosen.count == 8 && chosen.allSatisfy(\.picked),"8 distinct reference photos picked")
        let prior = chosen.map { SidecarStore.load(for:$0.url)!.params }
        try await job("phos_batch_adjust",["autoTone":true,"temperature":6])
        check(chosen.allSatisfy { SidecarStore.load(for:$0.url)?.params.temperature == 6 },"per-photo optimization with a consistent warmth")
        try await job("phos_batch_export",["format":"jpg","longEdge":512])
        let files = try fm.contentsOfDirectory(at:batch.destination!,includingPropertiesForKeys:nil).filter { $0.pathExtension == "jpg" }
        check(Set(files.map(\.lastPathComponent)) == Set(chosen.map { $0.url.lastPathComponent }),"only the 8 selected reference photos exported")
        for url in files {
            let decoded = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(url as CFURL,nil)!,0,nil)!
            check(max(decoded.width,decoded.height) <= 512,"decoded output size respected")
        }
        try await job("phos_batch_undo",[:])
        check(chosen.map { SidecarStore.load(for:$0.url)!.params } == prior,"reference sidecars restored")
        check(originals.allSatisfy { (try? Data(contentsOf:$0.key)) == $0.value },"reference copies byte-identical")
        agent.reset()
    }

    /// Go through the same executable and stdin contract used by desktop
    /// clients. No live share ID or message is put in argv or printed.
    static func relayRequest(_ name: String, _ args: AgentJSON, fails: Bool = false) async throws -> String {
        let exe = ProcessInfo.processInfo.environment["PHOS_MCP_EXECUTABLE"] ?? CommandLine.arguments[0]
        var data = try JSONSerialization.data(withJSONObject:args)
        data.append(10)
        let input = data
        let (status,output) = try await Task.detached {
            let task = Process()
            let stdin = Pipe(), stdout = Pipe()
            task.executableURL = URL(fileURLWithPath:exe)
            task.arguments = ["--agent-call",name]
            task.standardInput = stdin
            task.standardOutput = stdout
            try task.run()
            try stdin.fileHandleForWriting.write(contentsOf:input)
            try stdin.fileHandleForWriting.close()
            let result = stdout.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            return (task.terminationStatus,result)
        }.value
        let reply = try JSONSerialization.jsonObject(with:output) as! AgentJSON
        check((status != 0) == fails && (reply["isError"] as? Bool ?? false) == fails,
              name + (fails ? " denied as expected" : " accepted"))
        return (reply["content"] as! [AgentJSON])[0]["text"] as! String
    }

    @MainActor private static func relayRenewal(_ s: AppState, root: URL) async throws {
        let agent = s.photoAgent
        let snapshots = ProcessInfo.processInfo.environment["PHOS_AGENT_SNAPSHOTS"] == "1"
        agent.chooseRelay(true)
        s.nativeAITab = .agent
        agent.testConnectionLifetime = 4
        agent.prompt = "第一问"
        agent.send(s)
        guard let first = agent.relay else { check(false,"temporary room opened"); return }
        let read = try await relayRequest("phos_chat_read",["shareID":first.id])
        check(read.contains("第一问") && !read.contains(first.id),"read only the pending question")
        let reply: AgentJSON = ["shareID":first.id,"chatRevision":first.revision,"answer":"第一答"]
        _ = try await relayRequest("phos_chat_reply",reply)
        agent.connect(s)
        agent.sharePreview = true
        agent.allowEdits = true
        agent.batch.grant(s,agent:agent)
        agent.batch.parent = root
        agent.batch.exportAllowed = true
        check(agent.batch.count == 7 && agent.external,"temporary room can have explicit photo access")
        agent.prompt = "第二问"
        agent.send(s)
        for _ in 0..<80 where agent.relay != nil { try await Task.sleep(nanoseconds:100_000_000) }
        check(!agent.active && agent.relay == nil && agent.expires == nil && agent.resumableTurns == 1,"expiry retains only completed turns for explicit resume")
        check(!agent.external && !agent.sharePreview && !agent.allowEdits && !agent.batch.active &&
              agent.batch.parent == nil && !agent.batch.exportAllowed,"expiry revokes every photo permission")
        check(agent.prompt == "第二问","unanswered question restored locally")
        agent.send(s)
        check(agent.relay == nil && agent.prompt == "第二问","no implicit reshare or replay")
        if snapshots { try await snapshot(s,expanded:false,root:root,prefix:"expired-") }
        agent.testConnectionLifetime = nil
        agent.startRelay(resume:true)
        guard let renewed = agent.relay else { check(false,"temporary room resumed"); return }
        check(renewed.id != first.id && renewed.revision != first.revision && renewed.pending == nil &&
              !renewed.hasConnected && !renewed.received && agent.chatOnly,"new grant and revision, no pending command")
        _ = try await relayRequest("phos_chat_read",["shareID":first.id],fails:true)
        _ = try await relayRequest("phos_chat_reply",reply,fails:true)
        let history = try await relayRequest("phos_chat_read",["shareID":renewed.id])
        check(history.contains("第一问") && history.contains("第一答") && !history.contains("第二问") &&
              !history.contains(first.id) && !history.contains(renewed.id),"only completed text reaches renewed conversation")
        _ = try await relayRequest("phos_state",["shareID":renewed.id],fails:true)
        _ = try await relayRequest("phos_chat_reply",["shareID":renewed.id,"userText":"external","answer":renewed.id.lowercased(),
                                                        "chatRevision":renewed.revision],fails:true)
        check(agent.relay?.conversation.count == 1,"reject echoed handoff identifiers without changing history")
        _ = try await relayRequest("phos_chat_reply",["shareID":renewed.id,"userText":"回程问题","answer":"回程答复",
                                                        "chatRevision":renewed.revision])
        check(agent.relay?.conversation.count == 2 && agent.prompt == "第二问","external reply preserves local draft")
        agent.send(s)
        check(agent.relay?.pending == "第二问" && agent.prompt.isEmpty,"only explicit send reposts unanswered draft")
        if snapshots {
            for expanded in [false,true] {
                try await snapshot(s,expanded:expanded,root:root)
                try await snapshot(s,expanded:expanded,root:root,native:true,prefix:"native-")
                try await snapshot(s,expanded:expanded,root:root,native:true,accessible:true,prefix:"accessible-")
            }
            agent.connect(s)
            agent.batch.grant(s,agent:agent)
            agent.allowEdits = true
            agent.batch.parent = root
            agent.batch.exportAllowed = true
            try await snapshot(s,expanded:false,root:root,prefix:"batch-")
            try await snapshot(s,expanded:true,root:root,prefix:"batch-")
        }
        agent.reset()
        agent.startRelay(resume:true)
        check(!agent.active && agent.resumableTurns == 0 && agent.events.isEmpty && agent.prompt.isEmpty,"explicit end has no resumable history")
        agent.startRelay()
        var fresh = agent.relay!
        check(fresh.conversation.count == 0 && fresh.id != renewed.id,"new conversation starts blank")
        agent.reset()
        for n in 0..<11 {
            fresh.post("question-\(n)")
            _ = fresh.read(photoAccess:false)
            check(fresh.reply(["chatRevision":fresh.revision,"answer":"reply-\(n)"]) != nil,"append bounded turn \(n)")
        }
        let bounded = fresh.read(photoAccess:false).text
        check(fresh.conversation.count == 8 && !bounded.contains("question-2") && bounded.contains("question-3"),"history keeps eight most recent pairs")
        for _ in 0..<3 {
            fresh.post(String(repeating:"A",count:4000))
            _ = fresh.read(photoAccess:false)
            check(fresh.reply(["chatRevision":fresh.revision,"answer":String(repeating:"B",count:4000)]) != nil,"maximum allowed length accepted")
        }
        check(fresh.conversation.count == 2,"history never exceeds 16000 characters")
        check(s.items.allSatisfy { SidecarStore.load(for:$0.url)?.params.temperature == 0 },"chat did not edit any photo")
    }

    /// Exercise asynchronous grants and the 200-row display cap independently.
    /// The displayed prefix must never replace the actual selection.
    @MainActor private static func largeScope(_ root: URL) async throws {
        let fm = FileManager.default
        let charts = try charts(root.appendingPathComponent("charts",isDirectory:true)).sorted { $0.key.path < $1.key.path }
        let folder = root.appendingPathComponent("synthetic",isDirectory:true)
        try fm.createDirectory(at:folder,withIntermediateDirectories:false)
        let n = 205
        var originals = [URL:Data]()
        for i in 1...n {
            let url = folder.appendingPathComponent(String(format:"TEST_%03d.jpg",i))
            let bytes = charts[i % charts.count].value
            try bytes.write(to:url)
            originals[url.standardizedFileURL] = bytes
        }
        _ = NSApplication.shared
        let s = AppState()
        s.openFolder(folder)
        let a = s.photoAgent, batch = a.batch
        defer { a.reset() }
        func settled(_ condition: () -> Bool) async throws {
            for _ in 0..<900 {
                if condition() { return }
                try await Task.sleep(nanoseconds:100_000_000)
            }
            check(false,"large scope timed out")
        }
        try await settled { s.items.count == n && !s.folderLoading && s.source != nil && s.preview != nil }
        a.chooseRelay(true)
        a.startRelay()
        guard let shareID = a.relay?.id else { check(false,"temporary room did not open"); return }
        a.connect(s)
        let scope = batch.candidates(s)
        check(scope.count == n && a.external,"205 fresh originals loaded")
        batch.grant(s,agent:a)
        check(batch.running && !batch.active,"preparing a large scope exposes no partial grant")
        batch.cancel()
        try await settled { !batch.running }
        check(!batch.active && batch.selected.isEmpty,"cancelled preparation grants nothing")
        let originalSelection = s.selectedPhotos
        batch.grant(s,agent:a)
        s.selectedPhotos = Set(scope.prefix(80).map(\.id))
        try await settled { !batch.running }
        check(!batch.active && batch.selected.isEmpty,"changing selection during preparation prevents authorization")
        batch.useSelection = true
        batch.grant(s,agent:a)
        try await settled { !batch.running }
        check(batch.count == 80 && batch.selected == Array(1...80),"large multi-selection grants only selected originals")
        batch.revoke()
        batch.useSelection = false
        s.selectedPhotos = originalSelection
        batch.grant(s,agent:a)
        a.disconnectPhotos()
        try await settled { !batch.running }
        check(!a.external && a.relay?.id == shareID && !batch.active,"disconnect during grant keeps chat only")
        _ = try await relayRequest("phos_batch_state",["shareID":shareID],fails:true)
        a.connect(s)
        batch.grant(s,agent:a)
        try await settled { !batch.running }
        check(batch.count == n && !batch.exportAllowed && !a.allowEdits,"explicit grant after reconnect starts read-only")
        a.allowEdits = true
        batch.parent = root.appendingPathComponent("deliveries",isDirectory:true)
        batch.exportAllowed = true
        func state() async throws -> AgentJSON {
            let reply = try await relayRequest("phos_batch_state",["shareID":shareID])
            check(!reply.contains("TEST_") && !reply.contains(root.path),"no filename or source path in large reply")
            return try JSONSerialization.jsonObject(with:Data(reply.utf8)) as! AgentJSON
        }
        let initial = try await state()
        check(initial["selected"] as? [Int] == Array(1...200) && initial["truncated"] as? Bool == true &&
              initial["selectedCount"] as? Int == n && initial["scopeCount"] as? Int == n,
              "200 displayed indices correctly signal 205 selected originals")
        let indices = [1,201,n]
        let chosen = Set(indices.map { scope[$0-1].url })
        let previouslyEdited = Set(s.items.filter(\.hasEdits).map(\.url))
        let edit: AgentJSON = ["batchRevision":initial["batchRevision"]!,"indices":indices,"temperature":4,"relative":true]
        let first = Task { @MainActor in await a.call("phos_batch_adjust",edit,from:.external) }
        let second = Task { @MainActor in await a.call("phos_batch_adjust",edit,from:.external) }
        let replies = [await first.value, await second.value]
        check(replies.filter(\.failed).count == 1,"only one of two competing edits with the same revision is accepted")
        try await settled { !batch.running }
        let changed = try await state()
        check(changed["status"] as? String == "completed" && changed["changed"] as? Int == indices.count,
              "all three requested photos adjusted once across the display boundary")
        func verifyPhotos(_ temperature: Double) throws {
            for item in scope {
                let record = SidecarStore.load(for:item.url)
                let valid = chosen.contains(item.url) ? record?.params.temperature == temperature : record == nil
                let source = try Data(contentsOf:item.url)
                guard valid else { check(false,"unexpected sidecar for \(item.url.lastPathComponent)"); return }
                guard source == originals[item.url.standardizedFileURL] else {
                    check(false,"changed original \(item.url.lastPathComponent)")
                    return
                }
            }
            check(true,"205 originals unchanged, 202 without new sidecars, three at temperature \(temperature)")
        }
        try verifyPhotos(4)
        try await settled { Set(s.items.filter(\.hasEdits).map(\.url)) == previouslyEdited.union(chosen) }
        check(true,"library edit badges include only the three new changes")
        _ = try await relayRequest("phos_batch_export",["shareID":shareID,"batchRevision":changed["batchRevision"]!,
                                  "indices":indices,"longEdge":400,"format":"jpg"])
        try await settled { !batch.running }
        let result = try await state()
        check(result["status"] as? String == "completed" && result["exported"] as? Int == indices.count &&
              result["failed"] as? Int == 0,"three explicit indices exported")
        let files = try fm.contentsOfDirectory(at:batch.destination!,includingPropertiesForKeys:nil).filter { $0.pathExtension == "jpg" }
        check(files.count == 3 && Set(files.map(\.lastPathComponent)) == Set(chosen.map(\.lastPathComponent)),
              "only requested indices, including 201 and 205, reached the new export folder")
        for file in files {
            let image = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(file as CFURL,nil)!,0,nil)!
            check(max(image.width,image.height) == 400,"decoded long edge of 400 pixels")
        }
        _ = try await relayRequest("phos_batch_undo",["shareID":shareID,"batchRevision":result["batchRevision"]!])
        try await settled { !batch.running }
        try verifyPhotos(0)
        try await settled { Set(s.items.filter(\.hasEdits).map(\.url)) == previouslyEdited }
        check(true,"library edit badges return to their initial state after undo")
        check(!batch.canUndo && batch.selected.count == n && files.allSatisfy { fm.fileExists(atPath:$0.path) },
              "undo preserves the full selection and previously exported files")
    }

    @MainActor static func workflow(_ root: URL, live: Bool) async throws {
        if ProcessInfo.processInfo.environment["PHOS_WORKFLOW_TEST"] == "large" {
            try await largeScope(root)
            return
        }
        if ProcessInfo.processInfo.environment["PHOS_WORKFLOW_TEST"] == "raw" {
            try await rawWorkflow(root)
            return
        }
        if ProcessInfo.processInfo.environment["PHOS_WORKFLOW_TEST"] == "references" {
            try await referenceWorkflow(root)
            return
        }
        if ["scale","buddy","direct"].contains(ProcessInfo.processInfo.environment["PHOS_WORKFLOW_TEST"] ?? "") {
            try await scaleWorkflow(root)
            return
        }
        let renewal = ProcessInfo.processInfo.environment["PHOS_WORKFLOW_TEST"] == "relay"
        if !live && !renewal {
            var history = [AgentRoom]()
            for _ in 0..<12 {
                let room = AgentRoom(id:UUID(),threadID:UUID().uuidString)
                try FileManager.default.createDirectory(at:room.directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                try room.remember()
                history.append(room)
            }
            check(AgentRoom.recent == Array(history.reversed().prefix(10)),"local history bounded to 10 Phos rooms")
            try history[4].remember()
            check(AgentRoom.last == history[4] && Set(AgentRoom.recent.map(\.id)).count == 10,"reopening a room moves it first without duplicates")
        }
        let folder = root.appendingPathComponent("synthetic",isDirectory:true)
        let originals = try charts(folder)
        _ = NSApplication.shared
        let s = AppState()
        s.openFolder(folder)
        func waitFor(_ label: String, _ seconds: Int = 40, _ test: () -> Bool) async throws {
            for _ in 0..<(seconds*10) {
                if test() { check(true,label); return }
                try await Task.sleep(nanoseconds:100_000_000)
            }
            for row in s.photoAgent.events.suffix(10) { print(row.title,row.body.prefix(350)) }
            check(false,label+" (timeout)")
        }
        try await waitFor("loaded seven synthetic charts") {
            s.items.count == 7 && !s.folderLoading && s.source != nil && s.preview != nil && !s.previewing
        }
        if renewal {
            try await relayRenewal(s,root:root)
            check(originals.allSatisfy { (try? Data(contentsOf:$0.key)) == $0.value },"all seven originals byte-identical after renewal")
            return
        }
        let a = s.photoAgent
        let model = WorkspaceWindowModel(state:s)
        model.perform(.agentWorkspace)
        let batch = a.batch
        let delivery = root.appendingPathComponent("deliveries",isDirectory:true)
        let scope = batch.candidates(s)
        let exportSettings = s.exportSettings
        let originalParams = scope.map { SidecarStore.load(for:$0.url)!.params }
        func call(_ name: String, _ args: AgentJSON = [:], as origin: PhosAgent.Origin = .external) async -> AgentReply {
            await a.call(name,args,from:origin)
        }
        func json(_ reply: AgentReply) throws -> AgentJSON {
            if reply.failed { print(reply.text) }
            check(!reply.failed,"tool call accepted")
            return try JSONSerialization.jsonObject(with:Data(reply.text.utf8)) as! AgentJSON
        }
        func state() async throws -> AgentJSON { try json(await call("phos_batch_state")) }
        func rev() async throws -> String { try await state()["batchRevision"] as! String }
        func run(_ name: String, _ fields: AgentJSON = [:]) async throws -> AgentJSON {
            var args = fields
            args["batchRevision"] = try await rev()
            var status = try json(await call(name,args))
            if batch.running {
                try await waitFor("finished "+name,120) { !batch.running }
                status = try await state()
            }
            print(name,String(decoding:try JSONSerialization.data(withJSONObject:status,options:.sortedKeys),as:UTF8.self))
            check(status["status"] as? String == "completed",name+" completed")
            return status
        }
        func checkSelection() {
            let selectedIDs = Set(batch.selected.map { scope[$0-1].id })
            let pickedIDs = Set(s.items.filter(\.picked).map(\.id))
            let names = s.items.filter { selectedIDs.contains($0.id) }.map { $0.url.lastPathComponent }
            check(selectedIDs.count == 3 && selectedIDs == pickedIDs && selectedIDs == s.selectedPhotos,"three picks persisted and selected")
            check(!names.contains("CHART_07.jpg") && !(names.contains("CHART_01.jpg") && names.contains("CHART_06.jpg")),"excluded blur and duplicate pair")
        }
        func checkParams(_ adjusted: Bool) {
            for (i,photo) in scope.enumerated() {
                let record = SidecarStore.load(for:photo.url)!
                var expected = originalParams[i]
                let selected = batch.selected.contains(i+1)
                if adjusted && selected { expected.temperature = 7 }
                check(record.params == expected && record.rating == 3 && record.picked == selected,"sidecar and rating #\(i+1)")
            }
        }
        func jpegPixels() throws -> [String:Data] {
            let dir = batch.destination!
            let files = try FileManager.default.contentsOfDirectory(at:dir,includingPropertiesForKeys:nil).filter { $0.pathExtension == "jpg" }
            var pixels = [String:Data]()
            for file in files {
                let source = CGImageSourceCreateWithURL(file as CFURL,nil)!
                let image = CGImageSourceCreateImageAtIndex(source,0,nil)!
                let ctx = CGContext(data:nil,width:image.width,height:image.height,bitsPerComponent:8,bytesPerRow:4*image.width,
                                    space:Engine.srgb,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
                ctx.draw(image,in:CGRect(x:0,y:0,width:image.width,height:image.height))
                pixels[file.lastPathComponent] = Data(bytes:ctx.data!,count:ctx.height*ctx.bytesPerRow)
            }
            return pixels
        }
        func verifyDelivery(_ count: Int,ext: String = "jpg") throws {
            guard let dir = batch.destination else { check(false,"missing output folder"); return }
            let files = try FileManager.default.contentsOfDirectory(at:dir,includingPropertiesForKeys:nil).filter { $0.pathExtension == ext }
            check(dir.deletingLastPathComponent().standardizedFileURL.path == delivery.standardizedFileURL.path && files.count == count,"new folder with \(count) \(ext) exports")
            for url in files {
                let source = CGImageSourceCreateWithURL(url as CFURL,nil)!
                let image = CGImageSourceCreateImageAtIndex(source,0,nil)!
                let fields = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [String:Any]
                check(max(image.width,image.height) == 640 && fields?[kCGImagePropertyGPSDictionary as String] == nil,"decoded 640px output without GPS")
            }
        }

        check((await call("phos_batch_state")).failed,"disconnected by default")
        a.connect(s)
        check(a.external && (scope.count == 7),"connected, 7 visible originals")
        check((await call("phos_batch_state")).failed,"batch requires explicit scope")
        s.selectedPhotos = Set(scope.prefix(2).map(\.id))
        batch.useSelection = true
        batch.grant(s,agent:a)
        check(batch.count == 2,"only multi-selected originals authorized")
        let old = try await rev()
        batch.useSelection = false
        batch.grant(s,agent:a)
        check(batch.count == 7,"granted seven after scope change")
        check((await call("phos_cull",["batchRevision":old])).failed,"old grant rejected")
        let grant = try await rev()
        check((await call("phos_batch_preview",["batchRevision":grant,"index":1])).failed,"preview requires permission")
        check((await call("phos_batch_adjust",["batchRevision":grant,"temperature":7])).failed,"edits require permission")
        check((await call("phos_cull",["batchRevision":grant,"markPicked":true])).failed,"pick flags require permission")
        batch.parent = delivery
        check((await call("phos_batch_export",["batchRevision":grant])).failed,"export requires permission")
        a.allowEdits = true
        batch.exportAllowed = true
        check((await call("phos_batch_export",["batchRevision":grant,"path":"/tmp"])).failed,"model cannot pick destination")
        check((await call("phos_batch_adjust",["batchRevision":grant,"temperature":200])).failed,"invalid slider rejected")
        check((await call("phos_cull",["batchRevision":grant,"limit":NSNull()])).failed,"null limit never selects all")
        check((await call("phos_batch_export",["batchRevision":grant,"longEdge":NSNull()])).failed,"null long edge never exports full size")
        for (invalid,label) in [(NSNull() as Any,"null"),([Int](),"empty"),([1,1],"duplicate"),([1,NSNull()] as [Any],"null element")] {
            check((await call("phos_batch_adjust",["batchRevision":grant,"indices":invalid,"temperature":4])).failed,
                  "\(label) subset never adjusts the full selection")
            check((await call("phos_batch_export",["batchRevision":grant,"indices":invalid,"longEdge":80])).failed,
                  "\(label) subset never exports the full selection")
        }
        let afterInvalid = try await rev()
        check(afterInvalid == grant && !batch.running && !batch.canUndo && batch.destination == nil,
              "invalid scopes leave the grant, job, undo and destination unchanged")
        if live {
            a.prompt = "这是合成图的临时会话测试，临时代号是枫糖。这一轮仅回复代号，不改任何照片。"
            a.send(s)
            try await waitFor("temporary agent replied",120) {
                !a.busy && a.events.last?.title == "Codex" && a.events.last?.body.contains("枫糖") == true
            }
            a.pair(s)
            try await waitFor("created dedicated desktop thread") { !a.pairing && a.room != nil }
            let room = a.room!
            print("THREAD",room.threadID,room.id)
            let wrongRoom = AgentRoom(id:UUID(),threadID:room.threadID)
            try FileManager.default.createDirectory(at:wrongRoom.directory,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
            do {
                _ = try await wrongRoom.refresh()
                check(false,"unrelated directory blocked")
            } catch { check(true,"unrelated directory blocked") }
            let message1 = "这是合成图验收。本批偏好是色温绝对值 7，新代号白帆。本轮只回复之前的临时代号和本批新代号，不要操作。"
            a.prompt = message1; a.send(s)
            try await waitFor("Phos first answer persisted",120) { !a.busy && a.events.contains { $0.title == "Codex" && $0.body.contains("白帆") } }
            if let reply = a.events.last { print("Shared response",reply.body.prefix(100)) }
            check(a.events.last?.body.contains("枫糖") == true,"temporary context carried over on opt-in")
            let message2 = "从 Codex 端接续。请说出上一轮代号和偏好。用 phos_batch_state 和 phos_cull 从已授权范围选 3 张并 markPicked=true，不做其他修改，记住回程代号青杉。"
            // A second, independent Codex process opens exactly the same conversation.
            // Keep it alive through the return turn to exercise Desktop's writer lock.
            let desktop = AgentRoom.last!
            let start = try await desktop.refresh(send:message2)
            check(!start.queued && start.active,"independent writer acquired thread immediately")
            try await waitFor("Codex selection and reply reached Phos",180) {
                !a.busy && a.events.contains { $0.body == message2 } && a.events.contains {
                    $0.title == "Codex" && $0.body.contains("白帆") && $0.body.contains("7")
                } && batch.selected.count == 3 && !batch.running
            }
            checkSelection()
            checkParams(false)
            let canary = "这是已取消的排队测试，不应执行。"
            let pending = try await room.refresh(send:canary)
            check(pending.queued && pending.turnID != nil,"detected active desktop writer")
            _ = try await room.refresh(interrupt:pending.turnID)
            let message3 = "从 Phos 接续。请先说出回程代号。按之前的色温偏好只批调刚选的 3 张，不改别的参数。再把这 3 张批量导出 JPEG，长边 640。核对数量并简短汇报。"
            a.prompt = message3; a.send(s)
            try await waitFor("return to Phos used the same thread and rendered files",210) {
                !a.busy && a.events.contains { $0.body == message3 } && a.events.last?.body.contains("青杉") == true &&
                batch.destination != nil && !batch.running
            }
            withExtendedLifetime(desktop) {}
            check(!a.events.contains { $0.body == canary },"cancelled queue never entered conversation")
            check(!a.events.contains { $0.body == L10n.tr("本轮已中止，请检查 Codex。") },"no premature interruption while desktop was generating")
            checkParams(true)
            try verifyDelivery(3)
            if ProcessInfo.processInfo.environment["PHOS_AGENT_SNAPSHOTS"] == "1" {
                try await snapshot(s,expanded:false,root:root)
                try await snapshot(s,expanded:true,root:root)
            }
            a.disconnect()
            check(!a.external && a.room == room && !a.authorized(.shared),"disconnected photos, retained conversation")
            check(a.chatOnly && !batch.active && !batch.exportAllowed && batch.parent == nil && !a.allowEdits && !a.sharePreview,"disconnected room clears all grants")
            batch.grant(s,agent:a)
            check(!batch.active,"chat-only room requires explicit reconnection before granting a batch")
            a.connect(s)
            check(a.external && !a.allowEdits && !a.sharePreview && !batch.active,"reconnecting the same photo grants no previous batch")
            a.sharePreview = true
            a.allowEdits = true
            batch.grant(s,agent:a)
            batch.exportAllowed = true
            check(s.select(s.currentIndex == 0 ? 1 : 0),"switched photo in shared chat")
            check(!a.external && a.room == room && !batch.active && !a.allowEdits && !a.sharePreview,"photo change keeps chat but revokes all photo access")
            check(a.events.contains { $0.body == message3 },"previous message retained")
            try await waitFor("new photo loaded") { s.loadedPhotoID == s.current?.id && s.source != nil }
            a.reset()
            a.pair(s,resume:true)
            try await waitFor("resumed exact shared thread after reset") { !a.pairing && a.room == room }
            check(a.chatOnly && !a.external && !batch.active && !a.allowEdits && !a.sharePreview,"resume never restores prior batch or editing permission")
            for msg in [message1,message2,message3] {
                check(a.events.filter { $0.body == msg }.count == 1,"shared user message exactly once")
            }
            try a.events.map { $0.title+" "+$0.body }.joined(separator:"\n").write(to:root.appendingPathComponent("shared.txt"),atomically:true,encoding:.utf8)
            a.reset()
            let blank = AppState()
            let textAgent = blank.photoAgent
            let blankWindow = WorkspaceWindowModel(state:blank)
            blankWindow.perform(.agentWorkspace)
            check(blank.showNativeAISheet && blank.nativeAITab == .agent,"agent menu opens on an empty workspace")
            textAgent.pair(blank,resume:true)
            try await waitFor("resumed from an empty workspace") { !textAgent.pairing && textAgent.room == room }
            check(blank.current == nil && textAgent.chatOnly && !textAgent.external,"no photo or socket on text-only resume")
            check((await textAgent.call("phos_state",[:],from:.shared)).failed,"chat-only resume blocks photo tools")
            textAgent.prompt = "这是未打开照片的续聊。只用前文，简短复述回程代号和色温偏好，不使用工具。"
            textAgent.send(blank)
            try await waitFor("chatted without any photo open",150) {
                !textAgent.busy && textAgent.events.last?.title == "Codex" && textAgent.events.last?.body.contains("青杉") == true && textAgent.events.last?.body.contains("7") == true
            }
            check(textAgent.chatOnly && !textAgent.external && !textAgent.batch.active,"text-only reply kept access closed")
            if ProcessInfo.processInfo.environment["PHOS_AGENT_SNAPSHOTS"] == "1" {
                let textFolder = root.appendingPathComponent("text-only",isDirectory:true)
                try FileManager.default.createDirectory(at:textFolder,withIntermediateDirectories:true)
                try await snapshot(blank,expanded:true,root:textFolder)
            }
            try textAgent.events.map { $0.title+" "+$0.body }.joined(separator:"\n").write(to:root.appendingPathComponent("text-only.txt"),atomically:true,encoding:.utf8)
            textAgent.reset()
        } else {
            let cancelled = Task { @MainActor in
                await a.call("phos_cull",["batchRevision":grant,"limit":2,"markPicked":true],from:.external)
            }
            for _ in 0..<100 where !batch.running { await Task.yield() }
            check(batch.running,"job visible during analysis")
            batch.cancel()
            let response = await cancelled.value
            check(response.failed && !batch.running && s.items.allSatisfy { !$0.picked },"cancelled cull left all flags untouched")
            let terminal = try await state()
            check(terminal["status"] as? String == "cancelled","cancelled jobs remain inspectable")
            let receipt = try await run("phos_cull",["limit":3,"markPicked":true])
            checkSelection()
            check(receipt["blurry"] as? Int == 1 && (receipt["duplicateCount"] as? Int ?? 0)+(receipt["burstAlternates"] as? Int ?? 0) >= 1,"blur and duplicate counts")
            check((await call("phos_cull",["batchRevision":grant])).failed,"replay rejected")
            let v = try await rev()
            let excluded = (1...7).first { !batch.selected.contains($0) }!
            check((await call("phos_batch_adjust",["batchRevision":v,"indices":[excluded],"temperature":7])).failed,"unselected edit rejected")
            check((await call("phos_batch_export",["batchRevision":v,"indices":[excluded]])).failed,"unselected export rejected")
            a.sharePreview = true
            let preview = await call("phos_batch_preview",["batchRevision":v,"index":batch.selected.first!])
            check(!preview.failed && preview.image?.prefix(2) == Data([0xff,0xd8]) && preview.image?.range(of:Data("Exif".utf8)) == nil,"rendered preview with EXIF removed")
            try preview.image?.write(to:root.appendingPathComponent("preview.jpg"))
            _ = try await run("phos_batch_export",["format":"jpg","longEdge":640])
            let unedited = try jpegPixels()
            let selectedNames = Set(batch.selected.map { scope[$0-1].url.lastPathComponent })
            check(Set(unedited.keys) == selectedNames,"exported exactly the selected originals")
            _ = try await run("phos_batch_adjust",["temperature":7])
            checkParams(true)
            _ = try await run("phos_batch_export",["format":"jpg","longEdge":640])
            try verifyDelivery(3)
            let toned = try jpegPixels()
            check(Set(toned.keys) == selectedNames && unedited.allSatisfy { toned[$0.key] != $0.value },"each selected JPEG has a real pixel change")
            let first = batch.destination!
            _ = try await run("phos_batch_export",["format":"png","longEdge":640,"indices":[batch.selected.first!]])
            try verifyDelivery(1,ext:"png")
            check(first != batch.destination && FileManager.default.fileExists(atPath:first.path),"separate folders, original exports retained")
            if ProcessInfo.processInfo.environment["PHOS_AGENT_SNAPSHOTS"] == "1" {
                try await snapshot(s,expanded:false,root:root)
                try await snapshot(s,expanded:true,root:root)
            }
            _ = try await run("phos_batch_export",["format":"tiff","longEdge":640,"indices":[batch.selected.last!]])
            try verifyDelivery(1,ext:"tiff")
            check(s.exportSettings == exportSettings,"export preferences are unchanged")
            _ = try await run("phos_batch_undo")
            checkParams(false)
            _ = try await run("phos_batch_export",["format":"jpg","longEdge":640])
            let restored = try jpegPixels()
            check(restored == unedited,"after undo, all exported pixels match the baseline")
            let pair = Array(batch.selected.prefix(2))
            _ = try await run("phos_batch_adjust",["relative":true,"vibrance":5,"indices":pair])
            for (i,photo) in scope.enumerated() {
                var expected = originalParams[i]
                if pair.contains(i+1) { expected.vibrance += 5 }
                check(SidecarStore.load(for:photo.url)?.params == expected,"relative edit confined to subset #\(i+1)")
            }
            batch.restoreLast()
            try await waitFor("local batch undo button restored edits") { !batch.canUndo && !batch.running }
            checkParams(false)
            _ = try await run("phos_batch_adjust",["autoTone":true,"relative":true,"contrast":5])
            check(batch.canUndo,"auto tone and relative slider adjustment")
            let tones = batch.selected.map { SidecarStore.load(for:scope[$0-1].url)!.params.exposure }
            print("Per-photo auto exposures",tones)
            check(Set(tones).count > 1,"auto tone solved per image")
            _ = try await run("phos_batch_undo")
            checkParams(false)
            let beforeReconnect = try await rev()
            a.disconnect()
            check(!a.sharePreview && !a.allowEdits && !batch.active && batch.parent == nil && !batch.exportAllowed,"explicit disconnect clears grants and export destination")
            a.connect(s)
            check((await call("phos_batch_state")).failed,"fresh connection does not restore scope")
            batch.grant(s,agent:a)
            a.allowEdits = true
            check((await call("phos_batch_adjust",["batchRevision":beforeReconnect,"temperature":2])).failed,"reconnect invalidates old batch request")
            let last = try await rev()
            s.selectedPhotos = []
            check((await call("phos_batch_adjust",["batchRevision":last,"temperature":2])).failed,"manual selection changes invalidate batch")
            batch.grant(s,agent:a)
            let protectedVersion = try await rev()
            let stamp = Date(timeIntervalSince1970:1_715_000_123)
            try FileManager.default.setAttributes([.modificationDate:stamp],ofItemAtPath:scope.last!.url.path)
            check((await call("phos_batch_adjust",["batchRevision":protectedVersion,"contrast":5])).failed,"source change rejected before any write")
            batch.grant(s,agent:a)
            let newRevision = try await rev()
            var modified = SidecarStore.load(for:scope.last!.url)!
            modified.params.temperature = -9
            check(SidecarStore.save(modified,for:scope.last!.url),"simulated external edit")
            check((await call("phos_batch_adjust",["batchRevision":newRevision,"temperature":2])).failed,"concurrent sidecar changes rejected")
            batch.revoke()
            check((await call("phos_batch_state")).failed,"revoke immediately blocks access")
            a.disconnect()
            a.testConnectionLifetime = 0.3
            a.connect(s)
            a.allowEdits = true
            a.sharePreview = true
            batch.grant(s,agent:a)
            batch.parent = delivery
            batch.exportAllowed = true
            check(batch.active && a.external,"short-lived grant created")
            try await waitFor("connection timer expired",5) { !a.external }
            check(!batch.active && !batch.exportAllowed && batch.parent == nil && !a.allowEdits && !a.sharePreview,"expiry clears all photo grants")
            check((await call("phos_state")).failed,"expired connection denies photo access")
            s.items[3].cameraProtected = true
            s.items[4].rejected = true
            s.items[5].virtualCopyID = UUID()
            let available = batch.candidates(s)
            check(available.count == 4 && available.allSatisfy { !$0.cameraProtected && !$0.rejected && !$0.isVirtualCopy },"protected, rejected and virtual copies skipped")
        }
        check(originals.allSatisfy { (try? Data(contentsOf:$0.key)) == $0.value },"all seven originals byte-identical")
        a.reset()
        check(!a.external && !batch.active && !batch.exportAllowed && !a.busy,"clean shutdown")
    }

}
