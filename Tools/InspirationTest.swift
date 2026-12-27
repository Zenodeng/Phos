import AppKit
import CoreImage
@main struct InspirationTest {
    @MainActor static func main() async throws {
        func check(_ b: Bool, _ s: String) {
            print(b ? "PASS" : "FAIL", s)
            fflush(stdout)
            precondition(b)
        }
        let q = "东京 + 雾 &mature=true"
        let url = try InspirationService.searchURL(q)
        let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        check(fields.first?.value == q && fields.count == 4 && fields[2].value == "false", "isolated query")
        let row: [String:Any] = ["id":UUID().uuidString,"title":"Test","creator":"demo","license":"by","mature":false,
                                  "license_url":"https://creativecommons.org/licenses/by/4.0/","foreign_landing_url":"https://example.org/"]
        var unsafe = row; unsafe["foreign_landing_url"] = "file:///tmp/test"
        var mature = row; mature["mature"] = true; mature["id"] = UUID().uuidString
        var denied = row; denied["license"] = "by-nd"; denied["id"] = UUID().uuidString
        let decoded = try InspirationService.decode(JSONSerialization.data(withJSONObject: ["results":[unsafe,mature,denied,row,row]]))
        check(decoded.count == 1 && decoded[0].source.host == "example.org", "source, license, maturity and duplicates")
        let search = InspirationSearch()
        search.search("cancelled")
        search.stop()
        check(!search.busy && search.images.isEmpty,"cancel")
        search.search("Tokyo night")
        while search.busy { try await Task.sleep(nanoseconds:50_000_000) }
        check(!search.images.isEmpty, "live results \(search.images.count) \(search.message)")
        let item = search.images[0]
        let ref = try item.referenceFile()
        defer { try? FileManager.default.removeItem(at: InspirationImage.directory) }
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
        s.setNativeAIReferenceImage(ref,copyID:nil,credit:item.credit)
        let base = s.params
        let result = await Task.detached { [src = s.source!] in
            ColorMatchEngine.solve(source:src, reference:AppState.colorMatchSource(ref,copyID:nil)!,base:base)
        }.value
        check(result.referenceTone != nil && result.referencePalette.count == 5 && result.finalDeltaE.isFinite,"tone, palette and match")
        print("deltaE",result.initialDeltaE,result.finalDeltaE)
        check(result.params != base && ColorMatchEngine.blend(from:base,to:result.params,strength:0) == base,"editable candidate, 0%")
        s.previewParamsLive(result.params)
        check(s.params == base,"preview only")
        check(s.applyAICandidate(result.params,statusMessage:"test") && s.params == result.params,"apply style")
        s.undo()
        check(s.params == base,"undo")
        s.setNativeAIReferenceImage(copy,copyID:nil)
        check(s.inspirationCredit == nil,"local reference resets attribution")
        check(try Data(contentsOf:copy) == original,"photo unchanged")
    }
}
