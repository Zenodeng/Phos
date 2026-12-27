import AppKit
import CoreImage

@main struct QwenPipelineTest {
    @MainActor static func main() async throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory:true)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
        let fixture = URL(fileURLWithPath:CommandLine.arguments[2])
        let service = PhotoAIService.shared
        defer { service.stopServer() }
        func check(_ ok: Bool, _ name: String) {
            print(ok ? "PASS" : "FAIL", name)
            fflush(stdout)
            precondition(ok, name)
        }
        check(!PhotoAIService.shouldAttemptCrop("自然通透，平衡明暗") &&
              !PhotoAIService.shouldAttemptCrop("请不要裁切，保持原构图") &&
              PhotoAIService.shouldAttemptCrop("优化构图") &&
              PhotoAIService.shouldAttemptCrop("裁成 4:5"), "framing requires positive intent")
        let route = QwenRoute("天空更蓝，自然肤色，亮眼，白牙，轻微磨皮，整体通透",base:EditParams(),cropEnabled:true)
        check(route.params.masks.map(\.kind) == [.sky,.faceSkin,.eyes,.teeth] &&
              route.params.portrait.enabled && route.params.portrait.smooth == 15 &&
              route.prompt == "整体通透","native routes and residual prompt")
        check(QwenRoute("不要亮眼，不磨皮，保持天空不变",base:EditParams(),cropEnabled:true).params == EditParams(),"negated routes")
        for color in [CIColor.white,CIColor.black] {
            let src = CIImage(color:color).cropped(to:CGRect(x:0,y:0,width:160,height:100))
            let cg = Engine.ctx.createCGImage(src,from:src.extent)!
            let stats = QwenDiagnostics.measure(cg)
            check(stats.score > 0 && (color == .white ? stats.white : stats.black) > 0.99,stats.summary)
        }
        let budget = PhotoAIRequestBudget(limit:1)
        try budget.take()
        do { try budget.take(); preconditionFailure() } catch { check(budget.remaining == 0,"one repair only") }
        for name in ["a.jpg","b.jpg","c.jpg"] { try FileManager.default.copyItem(at:fixture,to:folder.appendingPathComponent(name)) }
        let state = AppState()
        state.openFolder(folder)
        for _ in 0..<2000 {
            if state.source != nil && state.preview != nil && !state.previewing { break }
            try await Task.sleep(nanoseconds:10_000_000)
        }
        let photo = state.current!
        var initial = state.params
        initial.grain = 12
        state.commit(initial)
        let editor = PhotoAIEditor()
        func run(_ text: String) async throws {
            let start = Date()
            editor.generate(state:state,instruction:text,autoCrop:true)
            while editor.busy { try await Task.sleep(nanoseconds:10_000_000) }
            print("TURN",text,Date().timeIntervalSince(start),editor.message,editor.detail)
            fflush(stdout)
        }
        try await run("暗部再拉一点")
        check(editor.candidate?.shadows == initial.shadows + 10,"first adjustment")
        editor.setStrength(0)
        check(editor.candidate == initial,"zero is exact base")
        editor.setStrength(1.5)
        check(editor.candidate?.shadows == initial.shadows + 15,"150% strength")
        editor.comparing = true
        check(editor.live == initial,"compare")
        editor.comparing = false
        try await run("去掉颗粒")
        let previous = editor.candidate!
        check(previous.grain == 0 && previous.shadows == initial.shadows + 15,"second turn uses scaled candidate")
        try await run("再暖一点")
        check(editor.turns.count == 3 && editor.candidate?.temperature == initial.temperature + 5,"third turn")
        editor.back()
        check(editor.candidate == previous && state.params == initial,"back without commit")
        editor.generate(state:state,instruction:"自然通透")
        editor.cancel()
        check(editor.candidate == previous && !editor.busy,"cancel preserves suggestion")
        try await run("优化构图")
        print("F4",editor.candidate!.cropW,editor.candidate!.cropH)
        editor.reset()
        try await run("自然通透，平衡明暗，保留现场氛围")
        check(editor.turns.count == 1 && editor.candidate?.cropW == initial.cropW,"real Qwen edit with no default crop")
        let target = editor.candidate!
        let others = state.items.filter { $0.id != photo.id }
        state.selectedPhotos = [photo.id,others[0].id]
        let targets = state.aiBatchTargets(excludingReferenceURL:photo.url,excludingReferenceCopyID:photo.virtualCopyID)
        check(targets.count == 1 && targets[0].url == others[0].url,"selection excludes hero and unselected")
        check(state.applyAICandidate(target,statusMessage:"test"),"commit hero")
        await state.batchAIMatch(referenceURL:photo.url,targets:targets,referenceParams:target)
        let matched = try SidecarStore.read(for:others[0].url)
        let untouched = try SidecarStore.read(for:others[1].url)
        check(matched != nil && (untouched?.params ?? EditParams()) == EditParams() && state.params == target,state.status)
        print("PASS Qwen pipeline")
        fflush(stdout)
    }
}
