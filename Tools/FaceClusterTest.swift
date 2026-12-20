import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import InteractionKit

@main
struct FaceClusterTest {
    private static func makeBasisVector(dim: Int, hotRange: Range<Int>) -> [Float] {
        var v = [Float](repeating: 0, count: dim)
        for i in hotRange { v[i] = 1.0 }
        return FaceClustering.normalize(v)
    }

    private static func perturb(_ base: [Float], orthoDir: [Float], targetCosDist: Double) -> [Float] {
        // cos(theta) = 1 - targetCosDist
        let cosT = max(-1.0, min(1.0, 1.0 - targetCosDist))
        let sinT = sqrt(max(0.0, 1.0 - cosT * cosT))
        var out = [Float](repeating: 0, count: base.count)
        for i in base.indices {
            out[i] = Float(cosT) * base[i] + Float(sinT) * orthoDir[i]
        }
        return FaceClustering.normalize(out)
    }

    private static func writeSolidJPEG(to url: URL, w: Int, h: Int, r: UInt8, g: UInt8, b: UInt8) throws {
        var px = [UInt8](repeating: 0, count: w * h * 4)
        for i in 0..<(w * h) {
            px[i * 4] = r; px[i * 4 + 1] = g; px[i * 4 + 2] = b; px[i * 4 + 3] = 255
        }
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let cg = ctx.makeImage()!
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "FaceClusterTest", code: 1)
        }
    }

    @MainActor static func main() async throws {
        var passed = 0
        var failed = 0
        func check(_ cond: Bool, _ msg: String) {
            if cond { passed += 1; print("PASS: \(msg)") }
            else { failed += 1; print("FAIL: \(msg)") }
            fflush(stdout)
        }

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("phos-face-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let idxURL = tmp.appendingPathComponent("face-index.json")

        let dim = 128
        let uA = makeBasisVector(dim: dim, hotRange: 0..<32)
        let uB = makeBasisVector(dim: dim, hotRange: 32..<64)
        let o1 = makeBasisVector(dim: dim, hotRange: 64..<80)
        let o2 = makeBasisVector(dim: dim, hotRange: 80..<96)
        let o3 = makeBasisVector(dim: dim, hotRange: 96..<112)
        let o4 = makeBasisVector(dim: dim, hotRange: 112..<128)
        let box = FaceBox(x: 0.25, y: 0.25, w: 0.3, h: 0.3)

        // Build C1 & C2 vectors:
        // Person A (3 angles, pairwise cosine distance ~0.26..0.46)
        // Person B (2 angles, cosine distance ~0.26)
        // Distance between A and B centroids ~0.75 (wait: blend B partially with A so dist(A,B) ~= 0.72 < 0.90!)
        let bBlend = FaceClustering.normalize(zip(uA, uB).map { 0.28 * $0 + 0.96 * $1 })
        let a0 = perturb(uA, orthoDir: o1, targetCosDist: 0.24)
        let a1 = perturb(uA, orthoDir: o2, targetCosDist: 0.24)
        let a2 = perturb(uA, orthoDir: o3, targetCosDist: 0.24)
        let b0 = perturb(bBlend, orthoDir: o4, targetCosDist: 0.22)
        let b1 = perturb(bBlend, orthoDir: o1, targetCosDist: 0.22)

        let faces5 = [
            DetectedFaceRecord(id: "/tmp/a0.jpg#0", photoPath: "/tmp/a0.jpg", box: box, vector: a0),
            DetectedFaceRecord(id: "/tmp/a1.jpg#0", photoPath: "/tmp/a1.jpg", box: box, vector: a1),
            DetectedFaceRecord(id: "/tmp/a2.jpg#0", photoPath: "/tmp/a2.jpg", box: box, vector: a2),
            DetectedFaceRecord(id: "/tmp/b0.jpg#0", photoPath: "/tmp/b0.jpg", box: box, vector: b0),
            DetectedFaceRecord(id: "/tmp/b1.jpg#0", photoPath: "/tmp/b1.jpg", box: box, vector: b1)
        ]

        // C1: Clustering correctness + blank image has 0 faces
        let c55 = FaceClustering.cluster(faces: faces5, threshold: 0.55)
        let blankURL = tmp.appendingPathComponent("blank.jpg")
        try writeSolidJPEG(to: blankURL, w: 256, h: 256, r: 120, g: 150, b: 180)
        let blankFaces = FaceClusterEngine.extractFaces(from: blankURL)
        check(c55.count == 2
              && c55[0].faceIDs.count == 3
              && c55[1].faceIDs.count == 2
              && blankFaces.isEmpty,
              "C1 clustering correctness (clusters=\(c55.count), sizes=\(c55.map { $0.faceIDs.count }), blankFaces=\(blankFaces.count))")

        // C2: Threshold τ adjustability
        let c90 = FaceClustering.cluster(faces: faces5, threshold: 0.90)
        let c20 = FaceClustering.cluster(faces: faces5, threshold: 0.20)
        check(c90.count == 1 && c55.count == 2 && c20.count == 5,
              "C2 threshold adjustability (t=0.90->\(c90.count), t=0.55->\(c55.count), t=0.20->\(c20.count))")

        // C3: File identity invalidation
        let p1URL = tmp.appendingPathComponent("identity_test.jpg")
        try writeSolidJPEG(to: p1URL, w: 200, h: 200, r: 80, g: 80, b: 80)
        let oldStamp = OrganizeDirectoryIdentity.fileID(p1URL)!
        var sentinelStore = FaceIndexStoreData()
        sentinelStore.photos[p1URL.standardizedFileURL.path] = IndexedPhotoFaces(
            photoPath: p1URL.standardizedFileURL.path,
            fileIdentity: oldStamp,
            faces: [DetectedFaceRecord(id: "\(p1URL.standardizedFileURL.path)#0", photoPath: p1URL.standardizedFileURL.path, box: box, vector: a0)],
            savedAt: Date().timeIntervalSince1970
        )
        let engine = FaceClusterEngine()
        engine.saveStore(sentinelStore, to: idxURL)
        // Replace file with different size/inode/mtime
        try? FileManager.default.removeItem(at: p1URL)
        try writeSolidJPEG(to: p1URL, w: 320, h: 240, r: 190, g: 160, b: 120)
        let newStamp = OrganizeDirectoryIdentity.fileID(p1URL)!
        _ = engine.indexAndCluster(urls: [p1URL], indexURL: idxURL)
        let reloadedC3 = engine.loadStore(from: idxURL)
        let recC3 = reloadedC3.photos[p1URL.standardizedFileURL.path]
        check(oldStamp != newStamp && recC3?.fileIdentity == newStamp && (recC3?.faces.isEmpty == true),
              "C3 file identity invalidation recomputes changed file")

        // C4: Persistence of rename, merge, removeFace, ignore
        var persistStore = FaceIndexStoreData()
        persistStore.threshold = 0.55
        for rec in faces5 {
            persistStore.photos[rec.photoPath] = IndexedPhotoFaces(
                photoPath: rec.photoPath,
                fileIdentity: "stub-\(rec.photoPath)",
                faces: [rec],
                savedAt: Date().timeIntervalSince1970
            )
        }
        persistStore.clusters = c55
        engine.saveStore(persistStore, to: idxURL)
        let idA = c55[0].id
        let idB = c55[1].id
        let removeTarget = c55[0].faceIDs[0]
        _ = engine.renameCluster(id: idA, to: "小明", indexURL: idxURL)
        _ = engine.mergeClusters(sourceID: idB, into: idA, indexURL: idxURL)
        _ = engine.removeFace(removeTarget, from: idA, indexURL: idxURL)
        _ = engine.setIgnored(id: idA, ignored: true, indexURL: idxURL)
        let freshEngine = FaceClusterEngine()
        let finalStore = freshEngine.loadStore(from: idxURL)
        let finalCluster = finalStore.clusters.first
        check(finalStore.clusters.count == 1
              && finalCluster?.id == idA
              && finalCluster?.name == "小明"
              && finalCluster?.customName == true
              && finalCluster?.ignored == true
              && finalCluster?.faceIDs.count == 4
              && !(finalCluster?.faceIDs.contains(removeTarget) ?? true),
              "C4 persistence (rename/merge/removeFace/ignore survive reload)")

        // C5: AND filter stacking in AppState
        let folderC5 = tmp.appendingPathComponent("c5_photos", isDirectory: true)
        try FileManager.default.createDirectory(at: folderC5, withIntermediateDirectories: true)
        let f1 = folderC5.appendingPathComponent("p1.jpg")
        let f2 = folderC5.appendingPathComponent("p2.jpg")
        let f3 = folderC5.appendingPathComponent("p3.jpg")
        try writeSolidJPEG(to: f1, w: 128, h: 128, r: 100, g: 100, b: 100)
        try writeSolidJPEG(to: f2, w: 128, h: 128, r: 120, g: 120, b: 120)
        try writeSolidJPEG(to: f3, w: 128, h: 128, r: 140, g: 140, b: 140)
        let state = AppState()
        state.openFolder(folderC5)
        for _ in 0..<200 {
            if state.items.count == 3 { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let s1 = state.items.first { $0.url.lastPathComponent == "p1.jpg" }!
        let s2 = state.items.first { $0.url.lastPathComponent == "p2.jpg" }!
        let s3 = state.items.first { $0.url.lastPathComponent == "p3.jpg" }!
        state.setRating(5, for: s1.id)
        state.setRating(2, for: s2.id)
        state.setRating(5, for: s3.id)
        let clA = PersonCluster(name: "A", representativeFaceID: "rA", representativePhotoPath: s1.url.standardizedFileURL.path,
                                representativeBox: box, faceIDs: ["rA", "rA2"],
                                photoPaths: [s1.url.standardizedFileURL.path, s2.url.standardizedFileURL.path], centroid: uA)
        let clB = PersonCluster(name: "B", representativeFaceID: "rB", representativePhotoPath: s3.url.standardizedFileURL.path,
                                representativeBox: box, faceIDs: ["rB"],
                                photoPaths: [s3.url.standardizedFileURL.path], centroid: uB)
        state.personClusters = [clA, clB]
        state.filterPersonClusterID = clA.id
        let onlyA = state.visiblePhotos.count
        state.filterRating = 4
        let aAnd4Star = state.visiblePhotos.map { $0.url.lastPathComponent }
        state.clearAllPhotoFilters()
        check(onlyA == 2 && aAnd4Star == ["p1.jpg"] && state.filterPersonClusterID == nil && state.visiblePhotos.count == 3,
              "C5 AND filter stacking (personA=\(onlyA), personA&>=4*=\(aAnd4Star))")

        // C6: 100-photo indexing perf (< 4s) & 1,000-photo JSON size (< 5 MB)
        let dir100 = tmp.appendingPathComponent("perf100", isDirectory: true)
        try FileManager.default.createDirectory(at: dir100, withIntermediateDirectories: true)
        var urls100: [URL] = []
        for i in 0..<100 {
            let u = dir100.appendingPathComponent(String(format: "img_%03d.jpg", i))
            try writeSolidJPEG(to: u, w: 128, h: 128, r: UInt8(i * 2 % 255), g: 120, b: 140)
            urls100.append(u)
        }
        let perfIndex = tmp.appendingPathComponent("perf-face-index.json")
        let t0 = CFAbsoluteTimeGetCurrent()
        _ = engine.indexAndCluster(urls: urls100, indexURL: perfIndex)
        let elapsed = CFAbsoluteTimeGetCurrent() - t0

        var bigStore = FaceIndexStoreData()
        for i in 0..<1000 {
            let path = "/photos/IMG_\(i).ARW"
            let vec = perturb(uA, orthoDir: o1, targetCosDist: Double(i % 10) * 0.05)
            let f = DetectedFaceRecord(id: "\(path)#0", photoPath: path, box: box, vector: vec)
            bigStore.photos[path] = IndexedPhotoFaces(photoPath: path, fileIdentity: "id:\(i):123456:7890", faces: [f], savedAt: 1_700_000_000)
        }
        let bigData = try JSONEncoder().encode(bigStore)
        let bigMB = Double(bigData.count) / (1024.0 * 1024.0)
        check(elapsed < 4.0 && bigMB < 5.0,
              String(format: "C6 perf & index budget (100 photos=%.2fs < 4s, 1000-face JSON=%.2f MB < 5 MB)", elapsed, bigMB))

        // C7: O(N^2) clustering cancel, visibleCache invalidation on personClusters mutation, and sibling-folder cluster preservation
        let cancelledCls = FaceClustering.cluster(faces: faces5, threshold: 0.55, shouldCancel: { true })
        state.filterPersonClusterID = clA.id
        _ = state.visiblePhotos
        var clAUpdated = clA
        clAUpdated.photoPaths = [s1.url.standardizedFileURL.path]
        state.personClusters = [clAUpdated, clB]
        let visibleAfterClusterEdit = state.visiblePhotos.count

        let siblingIdxURL = tmp.appendingPathComponent("sibling-face-index.json")
        let dirA = tmp.appendingPathComponent("dirA", isDirectory: true)
        let dirB = tmp.appendingPathComponent("dirB", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        let imgA = dirA.appendingPathComponent("a.jpg")
        let imgB = dirB.appendingPathComponent("b.jpg")
        try writeSolidJPEG(to: imgA, w: 120, h: 120, r: 90, g: 120, b: 150)
        try writeSolidJPEG(to: imgB, w: 120, h: 120, r: 150, g: 120, b: 90)
        var crossStore = FaceIndexStoreData()
        let pathA = imgA.standardizedFileURL.path
        let pathB = imgB.standardizedFileURL.path
        let crossCluster = PersonCluster(
            name: "跨目录", customName: true, ignored: false,
            representativeFaceID: "\(pathA)#0", representativePhotoPath: pathA, representativeBox: box,
            faceIDs: ["\(pathA)#0", "\(pathB)#0"], photoPaths: [pathA, pathB], centroid: uA
        )
        crossStore.clusters = [crossCluster]
        crossStore.photos[pathB] = IndexedPhotoFaces(photoPath: pathB, fileIdentity: OrganizeDirectoryIdentity.fileID(imgB)!, faces: [
            DetectedFaceRecord(id: "\(pathB)#0", photoPath: pathB, box: box, vector: a0)
        ], savedAt: Date().timeIntervalSince1970)
        engine.saveStore(crossStore, to: siblingIdxURL)
        _ = engine.indexAndCluster(urls: [imgA], indexURL: siblingIdxURL, forceRecluster: true)
        let afterCross = engine.loadStore(from: siblingIdxURL)
        let siblingKept = afterCross.clusters.contains { $0.photoPaths.contains(pathB) && $0.representativePhotoPath == pathB }
        check(cancelledCls.isEmpty && visibleAfterClusterEdit == 1 && siblingKept,
              "C7 cancel, personClusters visibleCache invalidation & sibling-folder preservation (cancelled=\(cancelledCls.isEmpty), visible=\(visibleAfterClusterEdit), siblingKept=\(siblingKept))")

        // Optional real face fixture smoke test
        if let dir = ProcessInfo.processInfo.environment["PHOS_FACE_FIXTURE"], !dir.isEmpty {
            let folder = URL(fileURLWithPath: dir)
            let urls = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
                .filter { ["jpg", "jpeg", "png", "heic"].contains($0.pathExtension.lowercased()) }
            let cls = engine.indexAndCluster(urls: urls, indexURL: tmp.appendingPathComponent("fixture-idx.json"))
            print("INFO: PHOS_FACE_FIXTURE yielded \(cls.count) clusters from \(urls.count) photos")
        }

        print("FaceClusterTest complete: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }
}
