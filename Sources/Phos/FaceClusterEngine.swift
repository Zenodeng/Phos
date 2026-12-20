import Foundation
import CoreGraphics
import ImageIO
import Vision

struct FaceBox: Codable, Equatable, Sendable {
    var x: Double
    var y: Double
    var w: Double
    var h: Double
}

enum FaceVectorCodec {
    static func encode(_ values: [Float]) -> String {
        var halfs = [UInt16](repeating: 0, count: values.count)
        for i in values.indices {
            halfs[i] = Float16(values[i]).bitPattern
        }
        return halfs.withUnsafeBytes { Data($0).base64EncodedString() }
    }

    static func decode(_ b64: String) -> [Float] {
        guard let data = Data(base64Encoded: b64), data.count % 2 == 0 else { return [] }
        let count = data.count / 2
        var out = [Float](repeating: 0, count: count)
        data.withUnsafeBytes { raw in
            let ptr = raw.bindMemory(to: UInt16.self)
            for i in 0..<count {
                out[i] = Float(Float16(bitPattern: ptr[i]))
            }
        }
        return out
    }
}

struct DetectedFaceRecord: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var photoPath: String
    var box: FaceBox
    var vectorB64: String

    init(id: String, photoPath: String, box: FaceBox, vector: [Float]) {
        self.id = id
        self.photoPath = photoPath
        self.box = box
        self.vectorB64 = FaceVectorCodec.encode(FaceClustering.normalize(vector))
    }

    init(id: String, photoPath: String, box: FaceBox, vectorB64: String) {
        self.id = id
        self.photoPath = photoPath
        self.box = box
        self.vectorB64 = vectorB64
    }

    var vector: [Float] { FaceVectorCodec.decode(vectorB64) }
}

struct IndexedPhotoFaces: Codable, Equatable, Sendable {
    var photoPath: String
    var fileIdentity: String
    var faces: [DetectedFaceRecord]
    var savedAt: TimeInterval
}

struct PersonCluster: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    var customName: Bool
    var ignored: Bool
    var representativeFaceID: String
    var representativePhotoPath: String
    var representativeBox: FaceBox
    var faceIDs: [String]
    var photoPaths: [String]
    var centroidB64: String

    init(id: UUID = UUID(),
         name: String,
         customName: Bool = false,
         ignored: Bool = false,
         representativeFaceID: String,
         representativePhotoPath: String,
         representativeBox: FaceBox,
         faceIDs: [String],
         photoPaths: [String],
         centroid: [Float]) {
        self.id = id
        self.name = name
        self.customName = customName
        self.ignored = ignored
        self.representativeFaceID = representativeFaceID
        self.representativePhotoPath = representativePhotoPath
        self.representativeBox = representativeBox
        self.faceIDs = faceIDs
        self.photoPaths = photoPaths
        self.centroidB64 = FaceVectorCodec.encode(FaceClustering.normalize(centroid))
    }

    var centroid: [Float] { FaceVectorCodec.decode(centroidB64) }
    var photoCount: Int { photoPaths.count }
}

struct FaceIndexStoreData: Codable, Equatable, Sendable {
    var version: Int = 1
    var threshold: Double = 0.55
    var photos: [String: IndexedPhotoFaces] = [:]
    var clusters: [PersonCluster] = []
    var removedFaceIDs: [String: [String]] = [:]

    init() {}

    enum CodingKeys: String, CodingKey {
        case version, threshold, photos, clusters, removedFaceIDs
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        threshold = try c.decodeIfPresent(Double.self, forKey: .threshold) ?? 0.55
        photos = try c.decodeIfPresent([String: IndexedPhotoFaces].self, forKey: .photos) ?? [:]
        clusters = try c.decodeIfPresent([PersonCluster].self, forKey: .clusters) ?? []
        removedFaceIDs = try c.decodeIfPresent([String: [String]].self, forKey: .removedFaceIDs) ?? [:]
    }
}

enum FaceClustering {
    static let targetDim = 128

    private static let projectionMatrix: [[Float]] = {
        var state: UInt64 = 0x50484F5346414345 // "PHOSFACE"
        func nextUniform() -> Float {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            z = z ^ (z >> 31)
            return Float(Double(z >> 11) / Double(1 << 53))
        }
        func nextGaussian() -> Float {
            let u1 = max(nextUniform(), 1e-6)
            let u2 = nextUniform()
            return sqrtf(-2.0 * logf(u1)) * cosf(2.0 * Float.pi * u2)
        }
        let scale = 1.0 / sqrtf(Float(targetDim))
        var rows: [[Float]] = []
        rows.reserveCapacity(targetDim)
        for _ in 0..<targetDim {
            var row = [Float](repeating: 0, count: 768)
            for j in 0..<768 { row[j] = nextGaussian() * scale }
            rows.append(row)
        }
        return rows
    }()

    static func normalize(_ v: [Float]) -> [Float] {
        var normSq: Float = 0
        for x in v { normSq += x * x }
        guard normSq > 1e-12 else { return v }
        let inv = 1.0 / sqrtf(normSq)
        return v.map { $0 * inv }
    }

    static func cosineSimilarity(_ a: [Float], _ b: [Float]) -> Double {
        let n = min(a.count, b.count)
        guard n > 0 else { return 0 }
        var dot: Double = 0
        for i in 0..<n { dot += Double(a[i]) * Double(b[i]) }
        return max(-1.0, min(1.0, dot))
    }

    static func cosineDistance(_ a: [Float], _ b: [Float]) -> Double {
        max(0.0, min(2.0, 1.0 - cosineSimilarity(a, b)))
    }

    static func project768To128(_ raw: [Float]) -> [Float] {
        if raw.count == targetDim { return normalize(raw) }
        guard raw.count >= 768 else {
            var padded = raw
            if padded.count < targetDim { padded.append(contentsOf: repeatElement(0, count: targetDim - padded.count)) }
            return normalize(Array(padded.prefix(targetDim)))
        }
        var out = [Float](repeating: 0, count: targetDim)
        let mat = projectionMatrix
        for r in 0..<targetDim {
            let row = mat[r]
            var sum: Float = 0
            for c in 0..<768 { sum += row[c] * raw[c] }
            out[r] = sum
        }
        return normalize(out)
    }

    static func cluster(faces: [DetectedFaceRecord],
                        threshold: Double = 0.55,
                        previousClusters: [PersonCluster] = [],
                        shouldCancel: (@Sendable () -> Bool)? = nil) -> [PersonCluster] {
        guard !faces.isEmpty else { return [] }
        let vectors = faces.map { normalize($0.vector) }
        struct Group {
            var members: [Int]
            var sum: [Float]
            var centroid: [Float]
            var active: Bool
        }
        let n = vectors.count
        var groups: [Group] = vectors.enumerated().map { idx, vec in
            Group(members: [idx], sum: vec, centroid: vec, active: true)
        }

        // O(N^2 * D) 层次质心余弦距离凝聚聚类：维护成对距离矩阵，每次合并仅更新被合并组
        let t = max(0.05, min(1.5, threshold))
        var dists = [Double](repeating: Double.greatestFiniteMagnitude, count: n * n)
        if n > 1 {
            for i in 0..<(n - 1) {
                if shouldCancel?() == true { return [] }
                let ci = groups[i].centroid
                let rowOff = i * n
                for j in (i + 1)..<n {
                    let d = cosineDistance(ci, groups[j].centroid)
                    dists[rowOff + j] = d
                    dists[j * n + i] = d
                }
            }
        }

        var activeCount = n
        while activeCount > 1 {
            if shouldCancel?() == true { return [] }
            var bestA = -1
            var bestB = -1
            var bestDist = Double.greatestFiniteMagnitude
            for i in 0..<(n - 1) where groups[i].active {
                let rowOff = i * n
                for j in (i + 1)..<n where groups[j].active {
                    let d = dists[rowOff + j]
                    if d < bestDist {
                        bestDist = d
                        bestA = i
                        bestB = j
                    }
                }
            }
            if bestA < 0 || bestDist > t { break }
            groups[bestA].members.append(contentsOf: groups[bestB].members)
            let dim = max(groups[bestA].sum.count, groups[bestB].sum.count)
            var newSum = [Float](repeating: 0, count: dim)
            for k in 0..<dim {
                let a = k < groups[bestA].sum.count ? groups[bestA].sum[k] : 0
                let b = k < groups[bestB].sum.count ? groups[bestB].sum[k] : 0
                newSum[k] = a + b
            }
            groups[bestA].sum = newSum
            groups[bestA].centroid = normalize(newSum)
            groups[bestB].active = false
            activeCount -= 1

            let cA = groups[bestA].centroid
            let rowA = bestA * n
            for j in 0..<n where j != bestA && groups[j].active {
                let d = cosineDistance(cA, groups[j].centroid)
                dists[rowA + j] = d
                dists[j * n + bestA] = d
            }
        }
        let finalGroups = groups.filter(\.active)

        var usedPrev = Set<UUID>()
        var result: [PersonCluster] = []
        result.reserveCapacity(finalGroups.count)
        for g in finalGroups {
            var repIdx = g.members[0]
            var bestScore = -Double.greatestFiniteMagnitude
            for idx in g.members {
                let sim = cosineSimilarity(vectors[idx], g.centroid)
                let area = max(faces[idx].box.w * faces[idx].box.h, 1e-4)
                let score = sim * sqrt(area)
                if score > bestScore {
                    bestScore = score
                    repIdx = idx
                }
            }
            let rep = faces[repIdx]
            let fIDs = g.members.map { faces[$0].id }
            let fSet = Set(fIDs)
            let paths = Array(Set(g.members.map { faces[$0].photoPath })).sorted()

            // 与旧簇匹配以保留 ID、自定义名字与忽略状态
            var matchedPrev: PersonCluster? = nil
            var bestOverlap = 0.0
            for prev in previousClusters where !usedPrev.contains(prev.id) {
                let prevSet = Set(prev.faceIDs)
                let inter = fSet.intersection(prevSet).count
                let denom = max(1, min(fSet.count, prevSet.count))
                let ratio = Double(inter) / Double(denom)
                if ratio >= 0.5 && ratio > bestOverlap {
                    bestOverlap = ratio
                    matchedPrev = prev
                }
            }
            if matchedPrev == nil {
                var bestCDist = 0.35
                for prev in previousClusters where !usedPrev.contains(prev.id) {
                    let d = cosineDistance(g.centroid, prev.centroid)
                    if d <= bestCDist {
                        bestCDist = d
                        matchedPrev = prev
                    }
                }
            }
            if let prev = matchedPrev {
                usedPrev.insert(prev.id)
                result.append(PersonCluster(
                    id: prev.id,
                    name: prev.name,
                    customName: prev.customName,
                    ignored: prev.ignored,
                    representativeFaceID: rep.id,
                    representativePhotoPath: rep.photoPath,
                    representativeBox: rep.box,
                    faceIDs: fIDs,
                    photoPaths: paths,
                    centroid: g.centroid
                ))
            } else {
                result.append(PersonCluster(
                    id: UUID(),
                    name: "",
                    customName: false,
                    ignored: false,
                    representativeFaceID: rep.id,
                    representativePhotoPath: rep.photoPath,
                    representativeBox: rep.box,
                    faceIDs: fIDs,
                    photoPaths: paths,
                    centroid: g.centroid
                ))
            }
        }

        result.sort { a, b in
            if a.photoPaths.count != b.photoPaths.count {
                return a.photoPaths.count > b.photoPaths.count
            }
            return a.representativePhotoPath.localizedStandardCompare(b.representativePhotoPath) == .orderedAscending
        }

        var usedNames = Set(result.filter { $0.customName && !$0.name.isEmpty }.map(\.name))
        var seq = 1
        for i in result.indices where result[i].name.isEmpty || !result[i].customName {
            var candidate = "人物 \(seq)"
            while usedNames.contains(candidate) {
                seq += 1
                candidate = "人物 \(seq)"
            }
            result[i].name = candidate
            usedNames.insert(candidate)
            seq += 1
        }
        return result
    }
}

final class FaceClusterEngine: @unchecked Sendable {
    static let shared = FaceClusterEngine()
    private let lock = NSLock()
    private static let avatarCache = BoundedCache<String, CGImage>(capacity: 128)

    static var defaultIndexURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Phos/face-index.json")
    }

    init() {}

    func loadStore(from url: URL? = nil) -> FaceIndexStoreData {
        let target = url ?? Self.defaultIndexURL
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? Data(contentsOf: target),
              let decoded = try? JSONDecoder().decode(FaceIndexStoreData.self, from: data) else {
            return FaceIndexStoreData()
        }
        return decoded
    }

    func saveStore(_ store: FaceIndexStoreData, to url: URL? = nil) {
        let target = url ?? Self.defaultIndexURL
        lock.lock()
        defer { lock.unlock() }
        let fm = FileManager.default
        try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(store) {
            try? data.write(to: target, options: .atomic)
        }
    }

    private static func loadOrientedThumbnail(url: URL, maxPixelSize: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    static func extractFaces(from url: URL) -> [DetectedFaceRecord] {
        guard let cg = loadOrientedThumbnail(url: url, maxPixelSize: 1024) else { return [] }
        let detectReq = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        guard (try? handler.perform([detectReq])) != nil,
              let rawFaces = detectReq.results, !rawFaces.isEmpty else {
            return []
        }
        let topFaces = rawFaces
            .sorted { ($0.boundingBox.width * $0.boundingBox.height) > ($1.boundingBox.width * $1.boundingBox.height) }
            .prefix(5)
        let imgW = CGFloat(cg.width)
        let imgH = CGFloat(cg.height)
        let canonicalPath = url.standardizedFileURL.path
        var records: [DetectedFaceRecord] = []
        records.reserveCapacity(topFaces.count)

        for (idx, obs) in topFaces.enumerated() {
            let b = obs.boundingBox
            let padW = b.width * 0.25
            let padH = b.height * 0.25
            let ex0 = max(0, b.minX - padW)
            let ey0 = max(0, b.minY - padH)
            let ex1 = min(1, b.maxX + padW)
            let ey1 = min(1, b.maxY + padH)
            let cropRect = CGRect(
                x: ex0 * imgW,
                y: (1.0 - ey1) * imgH,
                width: max(8, (ex1 - ex0) * imgW),
                height: max(8, (ey1 - ey0) * imgH)
            ).intersection(CGRect(x: 0, y: 0, width: imgW, height: imgH)).integral
            guard cropRect.width >= 8, cropRect.height >= 8,
                  let cropped = cg.cropping(to: cropRect) else { continue }

            let fpReq = VNGenerateImageFeaturePrintRequest()
            let fpHandler = VNImageRequestHandler(cgImage: cropped, options: [:])
            guard (try? fpHandler.perform([fpReq])) != nil,
                  let fpObs = fpReq.results?.first,
                  fpObs.elementType == .float,
                  fpObs.elementCount > 0 else { continue }

            let count = fpObs.elementCount
            var rawVec = [Float](repeating: 0, count: count)
            let byteCount = min(fpObs.data.count, count * MemoryLayout<Float>.size)
            _ = rawVec.withUnsafeMutableBytes { dst in
                fpObs.data.copyBytes(to: dst, count: byteCount)
            }
            let vec128 = FaceClustering.project768To128(rawVec)
            let box = FaceBox(x: Double(b.minX), y: Double(b.minY), w: Double(b.width), h: Double(b.height))
            records.append(DetectedFaceRecord(
                id: "\(canonicalPath)#\(idx)",
                photoPath: canonicalPath,
                box: box,
                vector: vec128
            ))
        }
        return records
    }

    private static func cropClusters(_ clusters: [PersonCluster], to pathSet: Set<String>) -> [PersonCluster] {
        clusters.compactMap { cluster in
            let scopedPaths = cluster.photoPaths.filter { pathSet.contains($0) }
            guard !scopedPaths.isEmpty else { return nil }
            if scopedPaths.count == cluster.photoPaths.count { return cluster }
            var copy = cluster
            copy.photoPaths = scopedPaths
            return copy
        }
    }

    private func loadStoreUnlocked(from url: URL) -> FaceIndexStoreData {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(FaceIndexStoreData.self, from: data) else {
            return FaceIndexStoreData()
        }
        return decoded
    }

    private func saveStoreUnlocked(_ store: FaceIndexStoreData, to url: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(store) {
            try? data.write(to: url, options: .atomic)
        }
    }

    func cachedClusters(for urls: [URL], indexURL: URL? = nil) -> (clusters: [PersonCluster], threshold: Double) {
        let store = loadStore(from: indexURL)
        let pathSet = Set(urls.map { $0.standardizedFileURL.path })
        let scoped = Self.cropClusters(store.clusters, to: pathSet)
        return (scoped, store.threshold)
    }

    func indexAndCluster(urls: [URL],
                         indexURL: URL? = nil,
                         threshold: Double? = nil,
                         forceRecluster: Bool = false,
                         onProgress: (@Sendable (Double) -> Void)? = nil,
                         shouldCancel: (@Sendable () -> Bool)? = nil) -> [PersonCluster] {
        var store = loadStore(from: indexURL)
        let effectiveThreshold = max(0.05, min(1.5, threshold ?? store.threshold))
        let thresholdChanged = abs(store.threshold - effectiveThreshold) > 1e-6
        store.threshold = effectiveThreshold

        let canonicalURLs = urls.map { (url: $0, path: $0.standardizedFileURL.path) }
        let pathSet = Set(canonicalURLs.map(\.path))
        var dirty = thresholdChanged
        let total = max(1, canonicalURLs.count)

        var pending: [(url: URL, path: String, stamp: String)] = []
        var cachedCount = 0
        for entry in canonicalURLs {
            if shouldCancel?() == true { return [] }
            guard let stamp = OrganizeDirectoryIdentity.fileID(entry.url) else { continue }
            if let cached = store.photos[entry.path], cached.fileIdentity == stamp {
                cachedCount += 1
            } else {
                pending.append((url: entry.url, path: entry.path, stamp: stamp))
            }
        }
        if cachedCount > 0 {
            onProgress?(Double(cachedCount) / Double(total))
        }

        if !pending.isEmpty {
            let workerCount = max(1, min(4, min(pending.count, ProcessInfo.processInfo.activeProcessorCount)))
            let stateLock = NSLock()
            var nextIndex = 0
            var completed = cachedCount
            var results: [IndexedPhotoFaces] = []
            results.reserveCapacity(pending.count)
            var cancelled = false

            DispatchQueue.concurrentPerform(iterations: workerCount) { _ in
                while true {
                    if shouldCancel?() == true {
                        stateLock.lock()
                        cancelled = true
                        stateLock.unlock()
                        break
                    }
                    stateLock.lock()
                    if cancelled || nextIndex >= pending.count {
                        stateLock.unlock()
                        break
                    }
                    let job = pending[nextIndex]
                    nextIndex += 1
                    stateLock.unlock()

                    let record = autoreleasepool { () -> IndexedPhotoFaces in
                        let faces = Self.extractFaces(from: job.url)
                        return IndexedPhotoFaces(
                            photoPath: job.path,
                            fileIdentity: job.stamp,
                            faces: faces,
                            savedAt: Date().timeIntervalSince1970
                        )
                    }

                    stateLock.lock()
                    results.append(record)
                    completed += 1
                    let progressValue = Double(completed) / Double(total)
                    stateLock.unlock()

                    onProgress?(progressValue)
                }
            }

            if cancelled || shouldCancel?() == true { return [] }
            for record in results {
                store.photos[record.photoPath] = record
                dirty = true
            }
        }
        if shouldCancel?() == true { return [] }

        let removedAll = Set(store.removedFaceIDs.values.flatMap { $0 })
        let activeFaces = store.photos
            .filter { pathSet.contains($0.key) }
            .values
            .flatMap(\.faces)
            .filter { !removedAll.contains($0.id) }

        let existingScoped = Self.cropClusters(store.clusters, to: pathSet)
        if dirty || forceRecluster || (existingScoped.isEmpty && !activeFaces.isEmpty) {
            let newScoped = FaceClustering.cluster(
                faces: activeFaces,
                threshold: effectiveThreshold,
                previousClusters: existingScoped,
                shouldCancel: shouldCancel
            )
            if shouldCancel?() == true { return [] }
            let target = indexURL ?? Self.defaultIndexURL
            lock.lock()
            var latest = loadStoreUnlocked(from: target)
            latest.threshold = effectiveThreshold
            for (k, v) in store.photos where pathSet.contains(k) {
                latest.photos[k] = v
            }
            // 保留兄弟目录簇及用户在扫描期间的编辑；仅剔除当前 pathSet 中已重新扫描的照片/人脸
            let latestRemoved = Set(latest.removedFaceIDs.values.flatMap { $0 })
            let currentFaceIDs = Set(activeFaces.map(\.id))
            var preservedOther: [PersonCluster] = []
            for oldCluster in latest.clusters {
                if pathSet.isDisjoint(with: oldCluster.photoPaths) {
                    preservedOther.append(oldCluster)
                } else {
                    let remainingPaths = oldCluster.photoPaths.filter { !pathSet.contains($0) }
                    if !remainingPaths.isEmpty {
                        var trimmed = oldCluster
                        trimmed.photoPaths = remainingPaths
                        trimmed.faceIDs = oldCluster.faceIDs.filter { fid in
                            !currentFaceIDs.contains(fid) && !latestRemoved.contains(fid)
                        }
                        if !trimmed.faceIDs.isEmpty {
                            if pathSet.contains(trimmed.representativePhotoPath) {
                                let newRepPath = remainingPaths[0]
                                trimmed.representativePhotoPath = newRepPath
                                if let repFace = latest.photos[newRepPath]?.faces.first(where: { trimmed.faceIDs.contains($0.id) }) {
                                    trimmed.representativeFaceID = repFace.id
                                    trimmed.representativeBox = repFace.box
                                }
                            }
                            preservedOther.append(trimmed)
                        }
                    }
                }
            }
            // 将扫描期间用户刚改名/忽略的最新属性同步回新聚类
            let latestByID = Dictionary(uniqueKeysWithValues: latest.clusters.map { ($0.id, $0) })
            let mergedScoped = newScoped.map { c -> PersonCluster in
                guard let latestMatch = latestByID[c.id] else { return c }
                var copy = c
                if latestMatch.customName {
                    copy.name = latestMatch.name
                    copy.customName = true
                }
                copy.ignored = latestMatch.ignored
                copy.faceIDs = copy.faceIDs.filter { !latestRemoved.contains($0) }
                return copy
            }
            latest.clusters = preservedOther + mergedScoped
            saveStoreUnlocked(latest, to: target)
            lock.unlock()
            return mergedScoped
        }

        if dirty {
            let target = indexURL ?? Self.defaultIndexURL
            lock.lock()
            var latest = loadStoreUnlocked(from: target)
            latest.threshold = effectiveThreshold
            for (k, v) in store.photos where pathSet.contains(k) {
                latest.photos[k] = v
            }
            saveStoreUnlocked(latest, to: target)
            lock.unlock()
        }
        return existingScoped
    }

    func renameCluster(id: UUID, to name: String, indexURL: URL? = nil) -> [PersonCluster] {
        var store = loadStore(from: indexURL)
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let i = store.clusters.firstIndex(where: { $0.id == id }) else {
            return store.clusters
        }
        store.clusters[i].name = String(trimmed.prefix(40))
        store.clusters[i].customName = true
        saveStore(store, to: indexURL)
        return store.clusters
    }

    func mergeClusters(sourceID: UUID, into targetID: UUID, indexURL: URL? = nil) -> [PersonCluster] {
        guard sourceID != targetID else { return loadStore(from: indexURL).clusters }
        var store = loadStore(from: indexURL)
        guard let srcIdx = store.clusters.firstIndex(where: { $0.id == sourceID }),
              let dstIdx = store.clusters.firstIndex(where: { $0.id == targetID }) else {
            return store.clusters
        }
        let src = store.clusters[srcIdx]
        var dst = store.clusters[dstIdx]
        let combinedFaces = Array(Set(dst.faceIDs + src.faceIDs)).sorted()
        let combinedPaths = Array(Set(dst.photoPaths + src.photoPaths)).sorted()

        let faceByID = Dictionary(store.photos.values.flatMap(\.faces).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var sum = [Float](repeating: 0, count: FaceClustering.targetDim)
        var count = 0
        for fid in combinedFaces {
            if let v = faceByID[fid]?.vector, v.count == FaceClustering.targetDim {
                for k in 0..<FaceClustering.targetDim { sum[k] += v[k] }
                count += 1
            }
        }
        let newCentroid = count > 0 ? FaceClustering.normalize(sum) : dst.centroid
        dst.faceIDs = combinedFaces
        dst.photoPaths = combinedPaths
        dst.centroidB64 = FaceVectorCodec.encode(newCentroid)
        store.clusters[dstIdx] = dst
        store.clusters.removeAll { $0.id == sourceID }
        saveStore(store, to: indexURL)
        return store.clusters
    }

    func removeFace(_ faceID: String, from clusterID: UUID, indexURL: URL? = nil) -> [PersonCluster] {
        var store = loadStore(from: indexURL)
        guard let idx = store.clusters.firstIndex(where: { $0.id == clusterID }) else {
            return store.clusters
        }
        let key = clusterID.uuidString
        var removed = Set(store.removedFaceIDs[key] ?? [])
        removed.insert(faceID)
        store.removedFaceIDs[key] = Array(removed).sorted()

        var cluster = store.clusters[idx]
        cluster.faceIDs.removeAll { $0 == faceID }
        if cluster.faceIDs.isEmpty {
            store.clusters.remove(at: idx)
        } else {
            let faceByID = Dictionary(store.photos.values.flatMap(\.faces).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let remainingPaths = Array(Set(cluster.faceIDs.compactMap { faceByID[$0]?.photoPath })).sorted()
            if !remainingPaths.isEmpty { cluster.photoPaths = remainingPaths }
            if cluster.representativeFaceID == faceID, let first = cluster.faceIDs.first, let rep = faceByID[first] {
                cluster.representativeFaceID = rep.id
                cluster.representativePhotoPath = rep.photoPath
                cluster.representativeBox = rep.box
            }
            store.clusters[idx] = cluster
        }
        saveStore(store, to: indexURL)
        return store.clusters
    }

    func setIgnored(id: UUID, ignored: Bool, indexURL: URL? = nil) -> [PersonCluster] {
        var store = loadStore(from: indexURL)
        guard let idx = store.clusters.firstIndex(where: { $0.id == id }) else {
            return store.clusters
        }
        store.clusters[idx].ignored = ignored
        saveStore(store, to: indexURL)
        return store.clusters
    }

    static func avatarImage(for cluster: PersonCluster, size: Int = 64) -> CGImage? {
        let key = "\(cluster.representativeFaceID)|\(size)"
        if let hit = avatarCache[key] { return hit }
        let url = URL(fileURLWithPath: cluster.representativePhotoPath)
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 512,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let imgW = CGFloat(cg.width)
        let imgH = CGFloat(cg.height)
        let b = cluster.representativeBox
        let side = max(b.w * Double(imgW), b.h * Double(imgH)) * 1.4
        let cx = (b.x + b.w * 0.5) * Double(imgW)
        let cy = (1.0 - (b.y + b.h * 0.5)) * Double(imgH)
        let cropRect = CGRect(
            x: cx - side * 0.5,
            y: cy - side * 0.5,
            width: max(16, side),
            height: max(16, side)
        ).intersection(CGRect(x: 0, y: 0, width: imgW, height: imgH)).integral
        guard cropRect.width >= 8, cropRect.height >= 8,
              let faceCG = cg.cropping(to: cropRect) else { return nil }
        avatarCache[key] = faceCG
        return faceCG
    }
}
