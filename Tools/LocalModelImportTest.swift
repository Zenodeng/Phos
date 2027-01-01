import Foundation
import CryptoKit
@testable import InteractionKit

/// Run against an explicitly disposable home. Never install, remove or rewrite a user's models.
@main
struct LocalModelImportTest {
    struct CheckFailure: Error { let message: String }
    static let fm = FileManager.default
    static var count = 0

    static func check(_ ok: Bool, _ description: String) throws {
        guard ok else { throw CheckFailure(message: description) }
        count += 1
        print("PASS:", description)
    }

    static func rejected(_ description: String, _ body: () throws -> Void) throws {
        do { try body() }
        catch { try check(true, description); return }
        throw CheckFailure(message: "Unexpected success: \(description)")
    }

    static func digest(_ root: URL) throws -> [String: Data] {
        var result = [String: Data]()
        let files = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])
        while let url = files?.nextObject() as? URL {
            if try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                let data = try Data(contentsOf: url, options: .mappedIfSafe)
                result[String(url.path.dropFirst(root.path.count))] = Data(SHA256.hash(data: data))
            }
        }
        return result
    }

    static func testFaceSpaces(in root: URL) throws {
        let engine = FaceClusterEngine()
        let file = root.appendingPathComponent("scoped-face-index.json")
        let a = root.appendingPathComponent("one/A.jpg"), b = root.appendingPathComponent("two/B.jpg")
        let sample = URL(fileURLWithPath: "Resources/Models/PhotoMasters/147954.jpg")
        let box = FaceBox(x: 0.1, y: 0.2, w: 0.3, h: 0.4)
        func face(_ path: String, _ dimension: Int) -> DetectedFaceRecord {
            var vector = [Float](repeating: 0, count: dimension)
            vector[0] = 1
            return DetectedFaceRecord(id: path + "#0", photoPath: path, box: box, vector: vector)
        }
        let f1 = face(a.path, 128), f2 = face(b.path, 128)
        var data = FaceIndexStoreData()
        for (url, record) in [(a, f1), (b, f2)] {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: sample, to: url)
            guard let stamp = OrganizeDirectoryIdentity.fileID(url) else { throw CheckFailure(message: "fixture identity") }
            data.photos[url.path] = IndexedPhotoFaces(photoPath: url.path, fileIdentity: stamp, faces: [record], savedAt: 1)
        }
        var shared = PersonCluster(name: "Shared", customName: true, ignored: true,
                                   representativeFaceID: f1.id, representativePhotoPath: a.path, representativeBox: box,
                                   faceIDs: [f1.id, f2.id], photoPaths: [a.path, b.path], centroid: f1.vector)
        data.clusters = [shared]
        engine.saveStore(data, to: file)
        let partial = engine.cachedClusters(for: [b], indexURL: file).clusters
        try check(partial.count == 1 && partial.first?.faceIDs == [f2.id] && partial.first?.representativePhotoPath == b.path,
                  "cached faces and representative stay within the requested folder")
        _ = engine.indexAndCluster(urls: [a], indexURL: file, forceRecluster: true)
        let first = engine.loadStore(from: file)
        let byPath = first.clusters.filter { $0.photoPaths == [b.path] }
        try check(first.clusters.count == 2 && Set(first.clusters.map(\.id)).count == 2 &&
                  byPath.first?.id == shared.id && byPath.first?.faceIDs == [f2.id] &&
                  first.clusters.allSatisfy { $0.customName && $0.name == "Shared" && $0.ignored },
                  "partial rescan splits identities without losing the sibling folder, label or ignore flag")
        let again = engine.indexAndCluster(urls: [a], indexURL: file, forceRecluster: true)
        try check(again.count == 1 && engine.loadStore(from: file).clusters == first.clusters,
                  "repeating the same partial rescan is stable")
        let x = face("unrelated", 512), y = face("second", 512)
        let mixed = FaceClustering.cluster(faces: [f1, x, y], threshold: 1.5)
        try check(mixed.count == 2 && mixed.contains { Set($0.faceIDs) == [x.id, y.id] },
                  "matching prefixes cannot merge 128 and 512 channel vectors even at maximum threshold")
        shared.photoPaths = [a.path]; shared.faceIDs = [f1.id]
        let foreign = FaceClustering.cluster(faces: [x], threshold: 0.4, previousClusters: [shared])
        try check(foreign.count == 1 && foreign.first?.id != shared.id && foreign.first?.customName == false &&
                  foreign.first?.ignored == false, "different model cannot transfer an unrelated name by vector prefix")
        let migrated = FaceClustering.cluster(faces: [face(a.path, 512)], threshold: 0.4, previousClusters: [shared])
        try check(migrated.first?.name == "Shared" && migrated.first?.id == shared.id &&
                  migrated.first?.ignored == true, "exact face identity retains its name and flag after reindexing")
    }

    @MainActor
    static func run() throws {
        let args = CommandLine.arguments
        guard args.count == 3 else { throw CheckFailure(message: "Expected test root and models directory") }
        let root = URL(fileURLWithPath: args[1], isDirectory: true).resolvingSymlinksInPath()
        let models = URL(fileURLWithPath: args[2], isDirectory: true).resolvingSymlinksInPath()
        let hub = AIModelHub.shared
        let clip = CoreMLSemanticSearchEngine.shared
        let home = root.appendingPathComponent("home", isDirectory: true)
        let folder = clip.modelsDirectory
        guard root.lastPathComponent.hasPrefix("phos-model-import."),
              fm.homeDirectoryForCurrentUser.resolvingSymlinksInPath() == home,
              folder.resolvingSymlinksInPath().path == home.path + "/Library/Application Support/Phos/Models",
              !fm.fileExists(atPath: folder.path), !models.path.hasPrefix(home.path + "/") else {
            throw CheckFailure(message: "Refusing to modify an existing or non-isolated installation")
        }
        try testFaceSpaces(in: root)
        let local: Set<AIModelSlot> = [.semanticSearch, .faceEmbedding, .foregroundMatting]
        let summary = AIModelInstallSummary(installed: [.aestheticBase])
        try check(Set(AIModelInstallSummary.localOnly) == local && AIModelInstallSummary.downloadable.count == 5
                  && AIModelInstallSummary.bundled == [.aestheticBase] && summary.installedLocalOnly == 0
                  && summary.missingDownloadable == 5 && summary.rows.count == 9, "five downloads, one bundled model, three local extensions")
        try check(local.allSatisfy { !hub.isInstalled($0) && !$0.supportsRemoteDownload && $0.installScriptCommand == nil },
                  "no extension or remote install command on a clean Mac")
        func matches(_ text: String, _ name: String, _ metrics: PhotoCullMetrics? = nil) -> Bool {
            SemanticSearchEngine.Query(text).matches(metrics: metrics, fileName: name, keywords: [], camera: "", lens: "")
        }
        try check(clip.encodeText("冬日") == nil && matches("blue", "blue sea.jpg")
                  && !matches("cat", "catalog.jpg"), "word search still works without CLIP")
        func model(_ stem: String) -> URL {
            let compiled = models.appendingPathComponent(stem + ".mlmodelc")
            return fm.fileExists(atPath: compiled.path) ? compiled : models.appendingPathComponent(stem + ".mlpackage")
        }
        let marker = folder.appendingPathComponent("other-model.marker")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: marker)
        let original = try digest(folder)
        try hub.install(slot: .semanticSearch, from: models)
        try hub.install(slot: .faceEmbedding, from: model("FaceEmbedding"))
        try hub.install(slot: .foregroundMatting, from: model("ForegroundMatting"))
        try check(local.allSatisfy { hub.status(for: $0).installed } &&
                  AIModelInstallSummary(installed: local).installedLocalOnly == 3, "real local import and independent model counts")
        guard let vector = clip.encodeText("冬日"), vector.count == 512 else {
            throw CheckFailure(message: "Text encoder failed after import")
        }
        var metrics = PhotoCullMetrics()
        metrics.clipVectorB64 = CoreMLSemanticSearchEngine.encodeVectorB64(vector)
        try check(matches("冬日", "a.jpg", metrics) && !matches("冬日.jpg", "a.jpg", metrics),
                  "semantic lookup works and cannot override full filename searches")
        let installed = try digest(folder)
        try rejected("face slot rejects the CLIP image encoder") {
            try hub.install(slot: .faceEmbedding, from: clip.clipImageURL)
        }
        try rejected("foreground slot rejects the face encoder") {
            try hub.install(slot: .foregroundMatting, from: CoreMLFaceEmbeddingEngine.shared.modelURL)
        }
        let bad = root.appendingPathComponent("broken", isDirectory: true)
        try fm.createDirectory(at: bad, withIntermediateDirectories: false)
        try fm.copyItem(at: clip.clipImageURL, to: bad.appendingPathComponent("CLIPImage.mlmodelc"))
        try fm.copyItem(at: clip.clipVocabURL, to: bad.appendingPathComponent("CLIPVocab.txt"))
        try rejected("incomplete CLIP package rejected") { try hub.install(slot: .semanticSearch, from: bad) }
        let wrong = bad.appendingPathComponent("CLIPText.mlmodelc")
        try fm.copyItem(at: CoreMLFaceEmbeddingEngine.shared.modelURL, to: wrong)
        try rejected("wrong text encoder cannot replace working CLIP") { try hub.install(slot: .semanticSearch, from: bad) }
        try fm.removeItem(at: wrong)
        try fm.copyItem(at: clip.clipTextURL, to: wrong)
        try Data("wrong vocabulary".utf8).write(to: bad.appendingPathComponent("CLIPVocab.txt"), options: .atomic)
        try rejected("broken vocabulary cannot replace working CLIP") { try hub.install(slot: .semanticSearch, from: bad) }
        try check(try digest(folder) == installed, "failed imports leave every model byte intact")
        try fm.removeItem(at: wrong)
        try rejected("missing second file during commit triggers rollback") {
            try CoreMLSemanticSearchEngine.replaceFiles(in: folder, with: bad)
        }
        clip.resetCache()
        let restored = clip.encodeText("冬日") ?? []
        try check(try digest(folder) == installed && restored.count == 512 &&
                  CoreMLSemanticSearchEngine.cosineSimilarity(restored, vector) > 0.999,
                  "restored encoders and vocabulary still work after rollback and disk reload")
        for slot in local { try hub.remove(slot: slot) }
        try check(try digest(folder) == original && local.allSatisfy { !hub.isInstalled($0) },
                  "remove local models without removing another model's files")
        try check(clip.encodeText("冬日") == nil && !matches("冬日", "a.jpg", metrics) && matches("blue", "blue sea.jpg"),
                  "removal clears cached results and restores rule-based matching")
        print("PASS Local model lifecycle:", count)
    }

    @MainActor
    static func main() {
        do { try run() }
        catch { print("FAIL:", error); exit(1) }
    }
}
