import AppKit
import CoreImage
@main struct MasterLibraryTest {
    @MainActor static func main() async throws {
        func check(_ b: Bool, _ s: String) {
            print(b ? "PASS" : "FAIL", s)
            fflush(stdout)
            precondition(b)
        }
        let library = URL(fileURLWithPath: CommandLine.arguments[3], isDirectory: true)
        let artists = try MasterCollection.load(at: library)
        check(artists.count == 6 && artists.flatMap(\.works).count == 55, "six collections, 55 CC0 works")
        let folder = URL(fileURLWithPath:CommandLine.arguments[1], isDirectory:true)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
        let fixture = URL(fileURLWithPath:CommandLine.arguments[2])
        let original = try Data(contentsOf:fixture)
        let copy = folder.appendingPathComponent("demo.jpg")
        try original.write(to:copy)
        let s = AppState()
        s.openFolder(folder)
        for _ in 0..<2000 {
            if s.source != nil && s.preview != nil && !s.previewing { break }
            try await Task.sleep(nanoseconds:10_000_000)
        }
        let base = s.params
        let source = s.source!
        let previews = folder.deletingLastPathComponent().appendingPathComponent("previews")
        try FileManager.default.createDirectory(at: previews,withIntermediateDirectories:true)
        try PhotoAIEditor.preview(source:source,params:base).1.write(to:previews.appendingPathComponent("original.jpg"))
        var styles = [ColorMatchEngine.LearnedStyle]()
        var distinct = Set<[Double]>()
        for artist in artists {
            let urls = artist.works.map { MasterCollection.image($0, in: library) }
            let model = try ColorMatchEngine.trainStyle(name: artist.name, images: urls)
            let reverse = try ColorMatchEngine.trainStyle(name: artist.name, images: urls.reversed())
            check(model.lightness == reverse.lightness && model.lightness.sorted() == model.lightness && model.members.count == urls.count,artist.name)
            styles.append(model)
            distinct.insert(model.lightness)
            let ref = AppState.colorMatchSource(model.representative, copyID:nil)!
            var opts = ColorMatchOptions()
            opts.learned = model
            let result = ColorMatchEngine.solve(source: source,reference:ref,base:base,options:opts)
            check(result.referencePalette == model.palette && result.referenceTone?.median == model.lightness[3] && result.params != base && result.finalDeltaE.isFinite, "learned target drives native match")
            try PhotoAIEditor.preview(source:source,params:result.params).1.write(to:previews.appendingPathComponent(artist.id + ".jpg"))
            print("METRIC",artist.id,urls.count,model.lightness[3],model.lightness[5]-model.lightness[1],model.chroma,model.warmth,result.initialDeltaE,result.finalDeltaE)
        }
        check(distinct.count == 6, "six distinct tone distributions")
        let picks = styles.map(\.representative)
        let mix = try ColorMatchEngine.trainStyle(name:"Mix",images:picks + picks)
        check(mix.members.count == 6, "mixed collection deduplicated")
        check((try? ColorMatchEngine.trainStyle(name:"Small",images:[picks[0],picks[1],picks[0]])) == nil, "reject insufficient samples")
        s.setNativeAIReferenceImage(mix.representative, copyID:nil, learned:mix)
        check(s.learnedMaster == mix, "active model")
        var opts = ColorMatchOptions()
        opts.learned = mix
        let target = ColorMatchEngine.solve(source:source,reference:AppState.colorMatchSource(mix.representative,copyID:nil)!,base:base,options:opts).params
        s.previewParamsLive(target)
        check(s.params == base, "non-destructive preview")
        check(s.applyAICandidate(target,statusMessage:"test") && s.params == target,"apply")
        s.undo()
        check(s.params == base,"undo")
        s.setNativeAIReferenceImage(copy,copyID:nil)
        check(s.learnedMaster == nil, "switch to ordinary reference")
        check(try Data(contentsOf:copy) == original, "photo unchanged")
    }
}
