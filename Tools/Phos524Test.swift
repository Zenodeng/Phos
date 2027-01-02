import AppKit
import CryptoKit
import CoreImage
@testable import InteractionKit

/// Run only via Scripts/test_phos_524.sh with an isolated home and private,
/// disposable copies. The writer exits before the reader starts.
@main @MainActor struct Phos524Test {
    struct Failure: Error { let reason: String }
    static let fm = FileManager.default
    static let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    static let fixtures = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
    nonisolated static let names = ["2414.ARW", "2783.RAF", "3582.NEF", "4662.CR3", "6735.ARW", "6736.ARW"]
    static let encoder: JSONEncoder = {
        let value = JSONEncoder()
        value.outputFormatting = [.sortedKeys]
        return value
    }()
    static func check(_ ok: Bool, _ label: String) throws {
        guard ok else { throw Failure(reason: label) }
    }
    static func need<T>(_ value: T?, _ label: String) throws -> T {
        guard let value else { throw Failure(reason: label) }
        return value
    }
    static func dir(_ name: String) throws -> URL {
        let result = root.appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: result, withIntermediateDirectories: true)
        return result
    }
    static func sha(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    static func record(_ name: String, _ value: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
        try data.write(to: dir("evidence").appendingPathComponent(name + ".json"), options: .atomic)
        print("PASS", name)
        fflush(stdout)
    }
    static func wait(_ label: String, _ ready: () -> Bool) async throws {
        for _ in 0..<6000 {
            if ready() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        throw Failure(reason: "timeout " + label)
    }
    static func settled(_ s: AppState, _ i: Int) async throws {
        try await wait("photo \(i)") {
            s.currentIndex == i && !s.previewing && !s.autoRunning && s.loadedPhotoID == s.current?.id &&
                s.previewFrame?.key.photoID == s.current?.id && s.previewFrame?.isInteractiveDraft == false && s.source != nil
        }
    }
    static func focus(_ s: AppState, _ i: Int) async throws {
        try check(s.select(i), "select \(i)")
        try await settled(s, i)
    }
    static func open(_ folder: URL, _ count: Int) async throws -> AppState {
        let s = AppState()
        s.batchRecoveryRoot = try dir("journal-" + UUID().uuidString)
        try check(s.openFolder(folder), "open")
        try await wait("scan " + folder.lastPathComponent) {
            !s.folderLoading && s.items.count == count && !s.jobRunning && s.source != nil
        }
        try await settled(s, s.currentIndex)
        return s
    }
    static func brush() -> Mask {
        var b = Mask()
        b.kind = .brush
        b.name = "手绘"
        b.strokes = [Stroke(pts: [[0.31, 0.42], [0.52, 0.6]], radius: 0.08, feather: 0.3)]
        b.adjust.exposure = 0.24
        return b
    }
    static func seed(_ folder: URL, copies: Int = 1, files: [String] = names, edited: Bool = false) throws {
        for name in files {
            let url = folder.appendingPathComponent(name)
            try fm.copyItem(at: fixtures.appendingPathComponent(name), to: url)
            var base = EditParams()
            if edited { base.exposure = 0.125; base.shadows = 3 }
            let versions = (0..<copies).map { i -> VirtualCopy in
                var p = base
                if edited { p.exposure = -0.25; p.masks = [brush()] }
                return VirtualCopy(name: "Version \(i)", params: p)
            }
            try SidecarStore.write(Sidecar(params: base, virtualCopies: versions), for: url)
        }
    }
    static func key(_ item: PhotoItem) -> String {
        item.url.lastPathComponent + "-" + (item.virtualCopyID?.uuidString ?? "master")
    }
    /// Compare decoded RGB values, not JPEG metadata or the estimator's loss.
    static func export(_ s: AppState, _ p: EditParams, _ label: String) throws -> String {
        try autoreleasepool {
            let source = try need(s.source, "render source")
            let to = try dir("renders").appendingPathComponent(label + ".jpg")
            var settings = ExportSettings()
            settings.format = "jpg"
            settings.quality = 0.93
            settings.maxLongEdge = 1200
            settings.stripGPS = true
            settings.preserveMetadata = false
            settings.watermarkEnabled = false
            settings.photoFrame.enabled = false
            let output = Engine.renderForExport(source: source, params: p, settings: settings, exportContext: nil)
            try Engine.write(output.primary, to: to, settings: settings, sourceURL: s.current?.url, sdrBaseImage: output.sdrBase)
            let image = try need(Engine.decode(to), "JPEG readback")
            let e = image.extent.integral
            let row = Int(e.width) * 4
            var rgba = [UInt8](repeating: 0, count: row * Int(e.height))
            try check(!rgba.isEmpty && max(e.width, e.height) >= 900, "export dimensions")
            Engine.ctx.render(image, toBitmap: &rgba, rowBytes: row, bounds: e, format: .RGBA8, colorSpace: Engine.srgb)
            try check(rgba.contains(where: { $0 > 5 && $0 < 250 }), "empty output")
            return "\(Int(e.width))x\(Int(e.height))-" + sha(Data(rgba))
        }
    }
    struct Saved: Codable {
        let writer: Int32
        let base: EditParams
        let expected: EditParams
        let baseRGB: String
        let previewRGB: String
        let profile: UUID?
        let copyID: UUID?
        let strength: Double
    }
    static func saved(_ id: String) throws -> URL {
        try dir("cases").appendingPathComponent(id + ".json")
    }
    static func read(_ id: String) throws -> Saved {
        let x = try JSONDecoder().decode(Saved.self, from: Data(contentsOf: saved(id)))
        try check(x.writer != getpid(), "cold start required")
        return x
    }
    static func waitLearning(_ s: AppState) async throws {
        try await wait("training") { !s.styleTrainingRunning && s.styleTrainingTask == nil }
    }
    static func pair(_ s: AppState, _ ref: URL) async throws -> EditParams {
        s.beginStylePair(reference: ref)
        s.previewStylePair()
        try await wait("pair") { s.stylePairTask == nil }
        return try need(s.stagedStylePair, "no estimate " + (s.stylePair?.message ?? ""))
    }
    static func main() async {
        do {
            let home = fm.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path
            let path = root.resolvingSymlinksInPath().path
            try check(path.contains("/Phos524.") && home.hasPrefix(path + "/home")
                      && !fixtures.resolvingSymlinksInPath().path.hasPrefix(path + "/"), "unsafe test directory")
            _ = NSApplication.shared
            let phase = CommandLine.arguments[3]
            let model = URL(fileURLWithPath: CommandLine.arguments[4])
            if phase.hasPrefix("auto") {
                NeuralAestheticEngine.shared.setModelOverride(model)
                try check(NeuralAestheticEngine.shared.isModelInstalled, "missing release model")
                try await auto(phase)
            } else if phase.hasPrefix("multi-") {
                NeuralAestheticEngine.shared.setModelOverride(model)
                try check(NeuralAestheticEngine.shared.isModelInstalled, "collection preview model")
                try await collection(phase)
            } else if phase.hasPrefix("pair") {
                try await replay(phase == "pair-write")
            } else if phase == "workflow" { try await workflow() }
            else if phase == "store" { try await store() }
            else { throw Failure(reason: "unknown phase") }
            print("PASS phase", phase, "pid", getpid())
            exit(0)
        } catch { print("FAIL", error); exit(1) }
    }
}
