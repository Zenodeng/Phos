import Foundation
import Accelerate
import CoreGraphics
import CoreImage
import ImageIO
import Vision
import CryptoKit

enum CullingFilter: String, CaseIterable {
    case all
    case bestShots
    case eyesClosed
    case blurry
    case bursts

    var label: String {
        switch self {
        case .all: return "全部照片"
        case .bestShots: return "智能最佳"
        case .eyesClosed: return "闭眼警告"
        case .blurry: return "模糊/跑焦"
        case .bursts: return "连拍精选"
        }
    }
}

struct PhotoCullMetrics: Codable, Equatable, Sendable {
    var sharpnessScore: Double = 0
    var exposureScore: Double = 0
    var eyesClosed: Bool = false
    var isBlurry: Bool = false
    var faceCount: Int = 0
    var burstGroupID: Int? = nil
    var isBurstBest: Bool = false
    /// Numeric group IDs are local to a scan. Persist a separate ID so merging
    /// folders never makes two unrelated bursts share a winner.
    var burstKey: UUID?
    /// Set for live results. Recheck before a mark is written or undone.
    var sourceIdentity: String?
    var overallScore: Double = 0
    var semanticTags: [String] = []
    var ocrText: String = ""
    /// 可选 Chinese-CLIP 512 维 FP16 L2 归一化图像向量（Base64），用于跨模态中英双语语义搜图
    var clipVectorB64: String? = nil
    /// Vision 归一化坐标系（左下原点、Y 向上）[x, y, w, h]，按人脸面积从大到小排列，供自动眼部放大镜与高分锐度使用
    var eyeBoxes: [[Double]] = []
    var faceBoxes: [[Double]] = []
    /// 原生分辨率眼部 ROI 锐度（无人脸时为 nil）
    var eyeSharpnessScore: Double? = nil
    /// EXIF DateTimeOriginal 拍摄时间戳（秒）
    var captureTimestamp: TimeInterval? = nil

    func sameStoredValues(as other: Self) -> Bool {
        // The displayed ordinal is assigned independently in each filtered library.
        var lhs = self, rhs = other
        if lhs.burstKey != nil && rhs.burstKey != nil { lhs.burstGroupID = nil; rhs.burstGroupID = nil }
        return lhs == rhs
    }

    /// 是否符合「智能最佳」与「一键精选最佳照片」统一判定条件
    var isBestShotCandidate: Bool {
        guard !eyesClosed, !isBlurry else { return false }
        if burstGroupID != nil { return isBurstBest }
        return overallScore >= 62.0 && (sharpnessScore == 0 || sharpnessScore >= 36.0)
    }

    /// 与「智能最佳」筛选完全统一的一键精选判定标准
    var isAutoPickCandidate: Bool {
        isBestShotCandidate
    }

    init(
        sharpnessScore: Double = 0,
        exposureScore: Double = 0,
        eyesClosed: Bool = false,
        isBlurry: Bool = false,
        faceCount: Int = 0,
        burstGroupID: Int? = nil,
        isBurstBest: Bool = false,
        overallScore: Double = 0,
        semanticTags: [String] = [],
        ocrText: String = "",
        clipVectorB64: String? = nil,
        eyeBoxes: [[Double]] = [],
        faceBoxes: [[Double]] = [],
        eyeSharpnessScore: Double? = nil,
        captureTimestamp: TimeInterval? = nil
    ) {
        self.sharpnessScore = sharpnessScore
        self.exposureScore = exposureScore
        self.eyesClosed = eyesClosed
        self.isBlurry = isBlurry
        self.faceCount = faceCount
        self.burstGroupID = burstGroupID
        self.isBurstBest = isBurstBest
        self.overallScore = overallScore
        self.semanticTags = semanticTags
        self.ocrText = ocrText
        self.clipVectorB64 = clipVectorB64
        self.eyeBoxes = eyeBoxes
        self.faceBoxes = faceBoxes
        self.eyeSharpnessScore = eyeSharpnessScore
        self.captureTimestamp = captureTimestamp
    }

    enum CodingKeys: String, CodingKey {
        case sharpnessScore, exposureScore, eyesClosed, isBlurry, faceCount
        case burstGroupID, burstKey, sourceIdentity, isBurstBest, overallScore, semanticTags, ocrText, clipVectorB64
        case eyeBoxes, faceBoxes, eyeSharpnessScore, captureTimestamp
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sharpnessScore = try c.decodeIfPresent(Double.self, forKey: .sharpnessScore) ?? 0
        exposureScore = try c.decodeIfPresent(Double.self, forKey: .exposureScore) ?? 0
        eyesClosed = try c.decodeIfPresent(Bool.self, forKey: .eyesClosed) ?? false
        isBlurry = try c.decodeIfPresent(Bool.self, forKey: .isBlurry) ?? false
        faceCount = try c.decodeIfPresent(Int.self, forKey: .faceCount) ?? 0
        burstGroupID = try c.decodeIfPresent(Int.self, forKey: .burstGroupID)
        isBurstBest = try c.decodeIfPresent(Bool.self, forKey: .isBurstBest) ?? false
        burstKey = try c.decodeIfPresent(UUID.self, forKey: .burstKey)
        sourceIdentity = try c.decodeIfPresent(String.self, forKey: .sourceIdentity)
        overallScore = try c.decodeIfPresent(Double.self, forKey: .overallScore) ?? 0
        semanticTags = try c.decodeIfPresent([String].self, forKey: .semanticTags) ?? []
        ocrText = try c.decodeIfPresent(String.self, forKey: .ocrText) ?? ""
        clipVectorB64 = try c.decodeIfPresent(String.self, forKey: .clipVectorB64)
        eyeBoxes = try c.decodeIfPresent([[Double]].self, forKey: .eyeBoxes) ?? []
        faceBoxes = try c.decodeIfPresent([[Double]].self, forKey: .faceBoxes) ?? []
        eyeSharpnessScore = try c.decodeIfPresent(Double.self, forKey: .eyeSharpnessScore)
        captureTimestamp = try c.decodeIfPresent(TimeInterval.self, forKey: .captureTimestamp)
    }
}

/// P3/Phase 1 本地智能挑片 2.0 与语义索引引擎：
/// 原生分辨率眼部 ROI 锐度 + 头部姿态校准闭眼检测 + EXIF 拍摄时间连拍聚类 + 特征向量持久化缓存（零 AppKit 依赖）。
enum SmartCullingEngine {
    struct CachedRecord: Codable, Sendable, Equatable {
        let identity: String
        let metrics: PhotoCullMetrics
        let featurePrintData: Data?
        let savedAt: TimeInterval
    }

    private static let cacheLock = NSLock()
    private static let flushLock = NSLock()
    private static let maxCachedEntries = 15_000
    // Mutate the dictionary in place under cacheLock. Copy only for actual disk snapshots.
    private final class Index {
        var records: [String: CachedRecord] = [:]
        var dirty = false
        var database: SmartCullIndex?
    }
    private static var diskIndexes: [String: Index] = [:]

    static var defaultIndexURL: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches")
        return caches.appendingPathComponent("Phos/SmartIndexV6.sqlite")
    }

    // The global lock only protects references and pending mutations. Disk IO, JSON
    // decoding and migration take place outside it. Explicit JSON fixture URLs remain supported.
    private static func loadIndex(for url: URL) -> Index {
        let key = url.standardizedFileURL.path
        cacheLock.lock()
        let existing = diskIndexes[key]
        cacheLock.unlock()
        if let existing { return existing }
        let index = Index()
        if url.pathExtension == "sqlite" {
            let legacy = url == defaultIndexURL
                ? url.deletingLastPathComponent().appendingPathComponent("SmartIndexV5.json") : nil
            index.database = SmartCullIndex(location: url, legacy: legacy, limit: maxCachedEntries)
        } else if let data = try? Data(contentsOf: url),
                  let decoded = try? JSONDecoder().decode([String: CachedRecord].self, from: data) {
            index.records = decoded
        }
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let current = diskIndexes[key] { return current }
        diskIndexes[key] = index
        return index
    }

    private static func records(_ index: Index, keys: [String], features: Bool) -> [String: CachedRecord] {
        cacheLock.lock()
        let pending = index.records
        cacheLock.unlock()
        guard let database = index.database else { return pending }
        var result = database.records(for: keys.filter { pending[$0] == nil }, includeFeatures: features)
        for key in keys {
            if let record = pending[key] { result[key] = record }
        }
        return result
    }

    private static func cachedRecord(for url: URL, indexURL: URL?, features: Bool = true) -> CachedRecord? {
        guard let stamp = OrganizeDirectoryIdentity.fileID(url) else { return nil }
        let key = url.standardizedFileURL.path
        let index = loadIndex(for: indexURL ?? defaultIndexURL)
        guard let hit = records(index, keys: [key], features: features)[key], hit.identity == stamp else { return nil }
        return hit
    }

    static func archiveFeaturePrint(_ feature: VNFeaturePrintObservation?) -> Data? {
        guard let feature else { return nil }
        return try? NSKeyedArchiver.archivedData(withRootObject: feature, requiringSecureCoding: true)
    }

    static func unarchiveFeaturePrint(_ data: Data?) -> VNFeaturePrintObservation? {
        guard let data, !data.isEmpty else { return nil }
        return try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: data)
    }

    static func cachedMetrics(for url: URL, indexURL: URL? = nil) -> PhotoCullMetrics? {
        cachedMetricsOnly(for: url, indexURL: indexURL)
    }

    static func cachedMetricsOnly(for url: URL, indexURL: URL? = nil) -> PhotoCullMetrics? {
        cachedRecord(for: url, indexURL: indexURL, features: false)?.metrics
    }

    static func cachedMetricsBatch(for entries: [(id: UUID, url: URL)], indexURL: URL? = nil) -> [UUID: PhotoCullMetrics] {
        guard !entries.isEmpty else { return [:] }
        let index = loadIndex(for: indexURL ?? defaultIndexURL)
        let keys = entries.map { $0.url.standardizedFileURL.path }
        let table = records(index, keys: keys, features: false)
        guard !table.isEmpty else { return [:] }

        var out: [UUID: PhotoCullMetrics] = [:]
        out.reserveCapacity(min(entries.count, table.count))
        var groups: [UUID: Int] = [:]
        for (offset, pair) in entries.enumerated() {
            if Task.isCancelled { return [:] }
            let (id, url) = pair
            guard let hit = table[keys[offset]],
                  hit.identity == OrganizeDirectoryIdentity.fileID(url) else { continue }
            var metrics = hit.metrics
            metrics.sourceIdentity = hit.identity
            if let key = metrics.burstKey {
                if groups[key] == nil { groups[key] = groups.count + 1 }
                metrics.burstGroupID = groups[key]
            }
            out[id] = metrics
        }
        return out
    }

    static func cachedResult(for url: URL, indexURL: URL? = nil) -> (metrics: PhotoCullMetrics, feature: VNFeaturePrintObservation?)? {
        guard let hit = cachedRecord(for: url, indexURL: indexURL) else { return nil }
        return (hit.metrics, unarchiveFeaturePrint(hit.featurePrintData))
    }

    static func putCachedResult(
        _ metrics: PhotoCullMetrics,
        feature: VNFeaturePrintObservation?,
        for url: URL,
        flushImmediately: Bool = false,
        indexURL: URL? = nil
    ) {
        guard let stamp = OrganizeDirectoryIdentity.fileID(url),
              metrics.sourceIdentity == nil || metrics.sourceIdentity == stamp else { return }
        let indexURL = indexURL ?? defaultIndexURL
        let key = url.standardizedFileURL.path
        let archived = archiveFeaturePrint(feature)

        let index = loadIndex(for: indexURL)
        let persisted = archived == nil ? index.database?.records(for: [key], includeFeatures: true)[key] : nil
        cacheLock.lock()
        let old = index.records[key] ?? persisted
        let existing = old?.identity == stamp ? old?.featurePrintData : nil
        if let old, old.identity == stamp, old.metrics.sameStoredValues(as: metrics),
           archived == nil || existing == archived {
            cacheLock.unlock()
            if flushImmediately { flushDiskCache(indexURL: indexURL) }
            return
        }
        index.records[key] = CachedRecord(identity: stamp, metrics: metrics,
            featurePrintData: archived ?? existing, savedAt: Date().timeIntervalSince1970)
        // Trim in blocks so inserting a large shoot doesn't sort the entire library per photo.
        if index.records.count > maxCachedEntries {
            let count = index.records.count - maxCachedEntries + 255
            let drop = index.records.sorted { $0.value.savedAt < $1.value.savedAt }.prefix(count).map(\.key)
            for entry in drop { index.records.removeValue(forKey: entry) }
        }
        index.dirty = true
        cacheLock.unlock()
        if flushImmediately { flushDiskCache(indexURL: indexURL) }
    }

    static func flushDiskCache(indexURL: URL? = nil) {
        let target = indexURL ?? defaultIndexURL
        let key = target.standardizedFileURL.path
        // Ordered writes keep an older cancelled task from overwriting a newer snapshot.
        flushLock.lock()
        defer { flushLock.unlock() }
        cacheLock.lock()
        guard let index = diskIndexes[key], index.dirty else {
            cacheLock.unlock()
            return
        }
        let snapshot = index.records
        index.dirty = false
        cacheLock.unlock()
        if let database = index.database {
            let saved = database.commit(snapshot)
            cacheLock.lock()
            if saved {
                // Keep newer pending rows if another scan wrote during the transaction.
                for (key, entry) in snapshot where index.records[key] == entry {
                    index.records.removeValue(forKey: key)
                }
            } else {
                index.dirty = true
            }
            cacheLock.unlock()
            return
        }
        do {
            let data = try JSONEncoder().encode(snapshot)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: target, options: .atomic)
        } catch {
            cacheLock.lock()
            index.dirty = true
            cacheLock.unlock()
        }
    }

    static func saveCachedMetrics(_ metrics: PhotoCullMetrics, for url: URL) {
        putCachedResult(metrics, feature: nil, for: url, flushImmediately: true)
    }

    /// 读取真实 EXIF 拍摄时间（含亚秒级 SubSecTimeOriginal），消除拷卡/复制导致 mtime 全相同破坏连拍聚类的问题。
    static func readCaptureDate(for url: URL) -> Date? {
        if let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
            let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
            let rawDate = (exif?[kCGImagePropertyExifDateTimeOriginal] as? String)
                ?? (exif?[kCGImagePropertyExifDateTimeDigitized] as? String)
                ?? (tiff?[kCGImagePropertyTIFFDateTime] as? String)
            if let rawDate, let parsed = parseExifDate(rawDate) {
                if let subsecStr = (exif?[kCGImagePropertyExifSubsecTimeOriginal] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                   !subsecStr.isEmpty {
                    let digits = subsecStr.prefix(while: { $0.isNumber })
                    if !digits.isEmpty, let frac = Double("0.\(digits)") {
                        return parsed.addingTimeInterval(frac)
                    }
                }
                return parsed
            }
        }
        if let rv = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey]) {
            return rv.creationDate ?? rv.contentModificationDate
        }
        return nil
    }

    /// 将 Vision 归一化框（左下原点、Y 向上）[x, y, w, h] 转换为 CGImage 像素裁剪框（左上原点、Y 向下）。
    static func eyeFocusCropRect(normalizedBox: [Double], imageWidth: Int, imageHeight: Int) -> CGRect? {
        guard normalizedBox.count >= 4, imageWidth >= 8, imageHeight >= 8 else { return nil }
        let nx = min(max(normalizedBox[0], 0), 1)
        let ny = min(max(normalizedBox[1], 0), 1)
        let nw = min(max(normalizedBox[2], 0.01), 1)
        let nh = min(max(normalizedBox[3], 0.01), 1)

        let iw = Double(imageWidth)
        let ih = Double(imageHeight)
        let x0 = max(0, min(imageWidth - 2, Int((nx * iw).rounded())))
        let yTop = max(0, min(imageHeight - 2, Int(((1.0 - min(1.0, ny + nh)) * ih).rounded())))
        let rawW = max(16, Int((nw * iw).rounded()))
        let rawH = max(16, Int((nh * ih).rounded()))
        let w = min(rawW, imageWidth - x0)
        let h = min(rawH, imageHeight - yTop)
        guard w >= 4, h >= 4 else { return nil }
        return CGRect(x: x0, y: yTop, width: w, height: h)
    }

    /// 快速单图人脸与眼部定位（仅跑 VNDetectFaceLandmarksRequest，供自动眼部放大镜即时吸附）。
    static func detectEyeFocusBoxes(in cgImage: CGImage) -> (eyeBoxes: [[Double]], faceBoxes: [[Double]], eyesClosed: Bool) {
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        let faceReq = VNDetectFaceLandmarksRequest()
        try? handler.perform([faceReq])
        let faces = (faceReq.results ?? []).sorted {
            ($0.boundingBox.width * $0.boundingBox.height) > ($1.boundingBox.width * $1.boundingBox.height)
        }
        let imgSize = CGSize(width: cgImage.width, height: cgImage.height)
        let extracted = extractFaceAndEyeMetrics(faces, imageSize: imgSize)
        return (extracted.eyeBoxes, extracted.faceBoxes, extracted.eyesClosed)
    }

    static func analyzeImage(_ cgImage: CGImage, captureDate: Date? = nil) -> (metrics: PhotoCullMetrics, feature: VNFeaturePrintObservation?) {
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        let faceReq = VNDetectFaceLandmarksRequest()
        let salReq = VNGenerateAttentionBasedSaliencyImageRequest()
        let clsReq = VNClassifyImageRequest()
        let ocrReq = VNRecognizeTextRequest()
        ocrReq.recognitionLevel = .fast
        ocrReq.usesLanguageCorrection = false
        ocrReq.recognitionLanguages = ["zh-Hans", "en-US"]
        let fpReq = VNGenerateImageFeaturePrintRequest()

        try? handler.perform([faceReq, salReq, clsReq, ocrReq, fpReq])

        let faces = (faceReq.results ?? []).sorted {
            ($0.boundingBox.width * $0.boundingBox.height) > ($1.boundingBox.width * $1.boundingBox.height)
        }
        let imgSize = CGSize(width: cgImage.width, height: cgImage.height)
        let faceInfo = extractFaceAndEyeMetrics(faces, imageSize: imgSize)

        var focusROIs: [CGRect] = faceInfo.focusROIs
        if focusROIs.isEmpty, let salObs = salReq.results?.first as? VNSaliencyImageObservation,
           let objs = salObs.salientObjects, !objs.isEmpty {
            for obj in objs.prefix(3) {
                focusROIs.append(obj.boundingBox)
            }
        }
        if focusROIs.isEmpty {
            focusROIs = [CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6)]
        }

        let longEdgePx = Double(max(cgImage.width, cgImage.height))
        var bestFaceScore = 0.0
        var bestFaceEye: Double? = nil
        var evaluatedFaces = 0
        for cand in faceInfo.faceCandidates {
            if faceInfo.faceCandidates.count > 1 && cand.heightPx < max(52.0, longEdgePx * 0.025) {
                continue
            }
            let inset = cand.heightPx >= 240.0 ? 0.08 : 0.04
            let faceGrid = measureRegionGridSharpness(
                cgImage: cgImage,
                normalizedROI: cand.boundingBox,
                insetFrac: inset,
                top1Weight: 0.45
            )
            var eyeScore: Double? = nil
            if cand.heightPx >= 180.0, cand.yawAbs < 0.75, !cand.eyeCropRects.isEmpty {
                for cropRect in cand.eyeCropRects {
                    if let cropped = cgImage.cropping(to: cropRect) {
                        let s = measurePatchSharpness(cropped)
                        eyeScore = eyeScore.map { max($0, s) } ?? s
                    }
                }
            }
            let fCombined = eyeScore.map { max(faceGrid, $0 * 0.65 + faceGrid * 0.35) } ?? faceGrid
            evaluatedFaces += 1
            if fCombined > bestFaceScore {
                bestFaceScore = fCombined
                bestFaceEye = eyeScore
            }
        }

        var salBest = 0.0
        if let salObs = salReq.results?.first as? VNSaliencyImageObservation,
           let objs = salObs.salientObjects, !objs.isEmpty {
            for obj in objs.prefix(3) {
                let sc = measureRegionGridSharpness(
                    cgImage: cgImage,
                    normalizedROI: obj.boundingBox,
                    insetFrac: 0.0,
                    top1Weight: 0.28
                )
                salBest = max(salBest, sc)
            }
        }
        let centerGrid = measureRegionGridSharpness(
            cgImage: cgImage,
            normalizedROI: CGRect(x: 0.12, y: 0.12, width: 0.76, height: 0.76),
            insetFrac: 0.0,
            top1Weight: 0.35
        )
        let sceneBest = max(salBest, centerGrid)

        let maxFaceHRatio = faceInfo.faceCandidates.first?.heightRatio ?? 0.0
        let useSceneAlso = evaluatedFaces == 0 || maxFaceHRatio < 0.098
        let sharp = useSceneAlso ? max(bestFaceScore, sceneBest) : bestFaceScore
        let eyeSharp = bestFaceEye
        let expScore = computeExposureScore(cgImage: cgImage)
        let isBlurry = sharp < 25.0

        var tags: [String] = []
        if let cls = clsReq.results {
            tags = cls.filter { $0.confidence >= 0.12 }
                .prefix(15)
                .map { $0.identifier.replacingOccurrences(of: "_", with: " ").lowercased() }
        }
        var ocrTokens: [String] = []
        if let obs = ocrReq.results {
            for item in obs.prefix(12) {
                if let top = item.topCandidates(1).first?.string {
                    ocrTokens.append(top)
                }
            }
        }
        let ocrStr = String(ocrTokens.joined(separator: " ").prefix(280))

        var overall = min(max(sharp * 0.72 + expScore * 0.28 - (faceInfo.eyesClosed ? 36.0 : 0.0) - (isBlurry ? 26.0 : 0.0), 0), 100)
        if isBlurry {
            overall = min(overall, 48.0)
        }
        if faceInfo.eyesClosed {
            overall = min(overall, 42.0)
        }
        let clipVecB64: String? = SemanticSearchEngine.isCLIPInstalled
            ? CoreMLSemanticSearchEngine.shared.encodeImage(cgImage).map(CoreMLSemanticSearchEngine.encodeVectorB64)
            : nil
        let metrics = PhotoCullMetrics(
            sharpnessScore: sharp,
            exposureScore: expScore,
            eyesClosed: faceInfo.eyesClosed,
            isBlurry: isBlurry,
            faceCount: faces.count,
            burstGroupID: nil,
            isBurstBest: false,
            overallScore: overall,
            semanticTags: tags,
            ocrText: ocrStr,
            clipVectorB64: clipVecB64,
            eyeBoxes: faceInfo.eyeBoxes,
            faceBoxes: faceInfo.faceBoxes,
            eyeSharpnessScore: eyeSharp,
            captureTimestamp: captureDate?.timeIntervalSince1970
        )
        let feature = fpReq.results?.first as? VNFeaturePrintObservation
        return (metrics, feature)
    }

    static func featurePrint(for cgImage: CGImage) -> VNFeaturePrintObservation? {
        let req = VNGenerateImageFeaturePrintRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try? handler.perform([req])
        return req.results?.first as? VNFeaturePrintObservation
    }

    static func assignBurstGroups(entries: [(id: UUID, date: Date?, feature: VNFeaturePrintObservation?, metrics: PhotoCullMetrics)]) -> [UUID: PhotoCullMetrics] {
        var result: [UUID: PhotoCullMetrics] = [:]
        for item in entries {
            var m = item.metrics
            m.burstGroupID = nil
            m.burstKey = nil
            m.isBurstBest = false
            result[item.id] = m
        }
        guard entries.count >= 2 else { return result }

        // 按真实拍摄时间排序后再做连拍聚类，防止目录按名称或逆序排列时漏聚连拍组
        let indexed = entries.enumerated().map { ($0.offset, $0.element) }
        let ordered = indexed.sorted { a, b in
            let da = a.1.date ?? a.1.metrics.captureTimestamp.map { Date(timeIntervalSince1970: $0) }
            let db = b.1.date ?? b.1.metrics.captureTimestamp.map { Date(timeIntervalSince1970: $0) }
            switch (da, db) {
            case let (l?, r?):
                return l == r ? a.0 < b.0 : l < r
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                return a.0 < b.0
            }
        }.map(\.1)

        var groups: [[UUID]] = []
        var curGroup: [UUID] = [ordered[0].id]
        for i in 1..<ordered.count {
            let prev = ordered[i - 1]
            let cur = ordered[i]
            let prevDate = prev.date ?? prev.metrics.captureTimestamp.map { Date(timeIntervalSince1970: $0) }
            let curDate = cur.date ?? cur.metrics.captureTimestamp.map { Date(timeIntervalSince1970: $0) }
            var closeInTime = false
            if let d0 = prevDate, let d1 = curDate {
                closeInTime = abs(d1.timeIntervalSince(d0)) <= 6.0
            }
            var visuallySimilar = false
            if (prevDate == nil || curDate == nil || closeInTime), let f0 = prev.feature, let f1 = cur.feature {
                var dist: Float = .greatestFiniteMagnitude
                try? f0.computeDistance(&dist, to: f1)
                let threshold: Float = (prevDate != nil && curDate != nil) ? 0.72 : 0.45
                visuallySimilar = dist < threshold
            }
            if (prevDate == nil || curDate == nil ? visuallySimilar : (closeInTime && visuallySimilar)) {
                curGroup.append(cur.id)
            } else {
                groups.append(curGroup)
                curGroup = [cur.id]
            }
        }
        groups.append(curGroup)

        var nextBurstID = 1
        for g in groups where g.count >= 2 {
            let bid = nextBurstID
            // Stable membership and source identities, independent of the UI ordering.
            var digest = SHA256()
            digest.update(data: Data("Phos.burst.v1".utf8))
            for member in g.sorted() {
                var uuid = member.uuid
                withUnsafeBytes(of: &uuid) { digest.update(bufferPointer: $0) }
                digest.update(data: Data((result[member]?.sourceIdentity ?? "").utf8))
                digest.update(data: Data([0]))
            }
            let key = UUID(uuid: digest.finalize().withUnsafeBytes { $0.loadUnaligned(as: uuid_t.self) })
            nextBurstID += 1
            var groupMaxSharp = 0.0
            for id in g {
                guard var m = result[id] else { continue }
                m.burstGroupID = bid
                m.burstKey = key
                result[id] = m
                groupMaxSharp = max(groupMaxSharp, m.sharpnessScore)
            }

            var bestID: UUID? = nil
            var bestRank = -Double.greatestFiniteMagnitude
            for id in g {
                guard let m = result[id] else { continue }
                guard !m.eyesClosed, !m.isBlurry, m.sharpnessScore >= 34.0 else { continue }
                if groupMaxSharp >= 45.0, m.sharpnessScore < groupMaxSharp * 0.62 {
                    continue
                }
                let rank = m.sharpnessScore * 0.80 + m.exposureScore * 0.20 + m.overallScore * 0.15
                if rank > bestRank {
                    bestRank = rank
                    bestID = id
                }
            }
            if let bestID, var bestM = result[bestID] {
                bestM.isBurstBest = true
                result[bestID] = bestM
            }
        }
        return result
    }

    private struct FaceSharpCandidate {
        var boundingBox: CGRect
        var heightPx: Double
        var heightRatio: Double
        var yawAbs: Double
        var eyeCropRects: [CGRect]
    }

    private struct ExtractedFaceInfo {
        var eyesClosed: Bool
        var focusROIs: [CGRect]
        var eyeBoxes: [[Double]]
        var faceBoxes: [[Double]]
        var faceCandidates: [FaceSharpCandidate]
    }

    /// 旋转不变像素坐标 EAR：取轮廓中最远两点作为眼角主轴，计算垂直睑裂跨度 / 水平眼宽。
    static func rotatedEyeAspectRatio(_ pixelPoints: [CGPoint]) -> (ear: Double, widthPx: Double) {
        guard pixelPoints.count >= 4 else { return (0.3, 0) }
        var p0 = pixelPoints[0]
        var p1 = pixelPoints[1]
        var maxD2 = -1.0
        for i in 0..<pixelPoints.count {
            for j in (i + 1)..<pixelPoints.count {
                let dx = Double(pixelPoints[j].x - pixelPoints[i].x)
                let dy = Double(pixelPoints[j].y - pixelPoints[i].y)
                let d2 = dx * dx + dy * dy
                if d2 > maxD2 {
                    maxD2 = d2
                    p0 = pixelPoints[i]
                    p1 = pixelPoints[j]
                }
            }
        }
        let width = sqrt(max(maxD2, 1e-6))
        let ux = Double(p1.x - p0.x) / width
        let uy = Double(p1.y - p0.y) / width
        var minPerp = Double.greatestFiniteMagnitude
        var maxPerp = -Double.greatestFiniteMagnitude
        for p in pixelPoints {
            let rx = Double(p.x - p0.x)
            let ry = Double(p.y - p0.y)
            let perp = -rx * uy + ry * ux
            minPerp = min(minPerp, perp)
            maxPerp = max(maxPerp, perp)
        }
        let height = max(maxPerp - minPerp, 0)
        return (height / width, width)
    }

    static func shouldFlagEyesClosed(
        leftEAR: Double,
        rightEAR: Double,
        leftWidthPx: Double,
        rightWidthPx: Double,
        yawAbs: Double,
        faceHeightPx: Double,
        imageLongEdgePx: Double,
        faceAreaRatioToPrimary: Double,
        avgLandmarkPrecision: Double?
    ) -> Bool {
        guard faceAreaRatioToPrimary >= 0.35 else { return false }
        guard faceHeightPx >= max(72.0, imageLongEdgePx * 0.055) else { return false }
        let minEyeW = imageLongEdgePx >= 1200.0 ? 16.0 : 12.0
        guard min(leftWidthPx, rightWidthPx) >= minEyeW else { return false }
        guard yawAbs < 1.15 else { return false }
        if let p = avgLandmarkPrecision, p > 0.030 { return false }

        if yawAbs >= 0.50 {
            return max(leftEAR, rightEAR) < 0.115 && (leftEAR + rightEAR) * 0.5 < 0.105
        }
        return (max(leftEAR, rightEAR) < 0.130 && (leftEAR + rightEAR) * 0.5 < 0.125)
            || (leftEAR < 0.100 && rightEAR < 0.145)
            || (rightEAR < 0.100 && leftEAR < 0.145)
    }

    private static func extractFaceAndEyeMetrics(_ faces: [VNFaceObservation], imageSize: CGSize) -> ExtractedFaceInfo {
        var eyesClosed = false
        var focusROIs: [CGRect] = []
        var eyeBoxes: [[Double]] = []
        var faceBoxes: [[Double]] = []
        var faceCandidates: [FaceSharpCandidate] = []

        let imgW = Double(max(imageSize.width, 1))
        let imgH = Double(max(imageSize.height, 1))
        let longEdgePx = max(imgW, imgH)
        let primaryArea = faces.first.map { Double($0.boundingBox.width * $0.boundingBox.height) } ?? 0

        for (idx, face) in faces.prefix(6).enumerated() {
            let fb = face.boundingBox
            focusROIs.append(fb)
            faceBoxes.append([
                min(max(Double(fb.minX), 0), 1),
                min(max(Double(fb.minY), 0), 1),
                min(max(Double(fb.width), 0.01), 1),
                min(max(Double(fb.height), 0.01), 1)
            ])

            let yaw = abs(face.yaw?.doubleValue ?? 0)
            let faceHeightPx = Double(fb.height) * imgH
            let faceAreaRatio = primaryArea > 1e-8 ? Double(fb.width * fb.height) / primaryArea : 1.0

            var faceEyeRects: [CGRect] = []
            var eyeImgPts: [CGPoint] = []
            if let lm = face.landmarks {
                let leftNorm = lm.leftEye?.normalizedPoints ?? []
                let rightNorm = lm.rightEye?.normalizedPoints ?? []
                for p in leftNorm + rightNorm {
                    eyeImgPts.append(CGPoint(x: fb.minX + p.x * fb.width, y: fb.minY + p.y * fb.height))
                }

                let leftPx = lm.leftEye?.pointsInImage(imageSize: imageSize) ?? []
                let rightPx = lm.rightEye?.pointsInImage(imageSize: imageSize) ?? []
                if idx < 3, leftPx.count >= 4, rightPx.count >= 4 {
                    var precs: [Double] = []
                    if let lp = lm.leftEye?.precisionEstimatesPerPoint {
                        for v in lp { precs.append(Double(v)) }
                    }
                    if let rp = lm.rightEye?.precisionEstimatesPerPoint {
                        for v in rp { precs.append(Double(v)) }
                    }
                    let avgPrec: Double? = precs.isEmpty ? nil : (precs.reduce(0, +) / Double(precs.count))
                    let leftM = rotatedEyeAspectRatio(leftPx)
                    let rightM = rotatedEyeAspectRatio(rightPx)
                    if shouldFlagEyesClosed(
                        leftEAR: leftM.ear,
                        rightEAR: rightM.ear,
                        leftWidthPx: leftM.widthPx,
                        rightWidthPx: rightM.widthPx,
                        yawAbs: yaw,
                        faceHeightPx: faceHeightPx,
                        imageLongEdgePx: longEdgePx,
                        faceAreaRatioToPrimary: faceAreaRatio,
                        avgLandmarkPrecision: avgPrec
                    ) {
                        eyesClosed = true
                    }
                }

                // 人脸像素框内缩 10%（左上原点），防止单眼裁剪框越界蹭到背景高反差线条
                let fx0 = max(0, Int(((fb.minX + fb.width * 0.10) * imgW).rounded()))
                let fx1 = min(Int(imgW), Int(((fb.maxX - fb.width * 0.10) * imgW).rounded()))
                let fyTop = max(0, Int(((1.0 - (fb.maxY - fb.height * 0.10)) * imgH).rounded()))
                let fyBot = min(Int(imgH), Int(((1.0 - (fb.minY + fb.height * 0.10)) * imgH).rounded()))
                let faceBounds = CGRect(x: fx0, y: fyTop, width: max(1, fx1 - fx0), height: max(1, fyBot - fyTop))

                for eyePx in [leftPx, rightPx] where eyePx.count >= 4 {
                    let (_, ew) = rotatedEyeAspectRatio(eyePx)
                    var minX = Double.greatestFiniteMagnitude, maxX = -Double.greatestFiniteMagnitude
                    var minY = Double.greatestFiniteMagnitude, maxY = -Double.greatestFiniteMagnitude
                    for p in eyePx {
                        minX = min(minX, Double(p.x)); maxX = max(maxX, Double(p.x))
                        minY = min(minY, Double(p.y)); maxY = max(maxY, Double(p.y))
                    }
                    let cx = (minX + maxX) * 0.5
                    let cyTop = imgH - (minY + maxY) * 0.5
                    let side = min(max(max(ew, maxX - minX) * 2.2, 56.0), 220.0)
                    let rawRect = CGRect(x: cx - side * 0.5, y: cyTop - side * 0.5, width: side, height: side).integral
                    let clamped = rawRect.intersection(faceBounds)
                    if clamped.width >= 24 && clamped.height >= 24 {
                        faceEyeRects.append(clamped)
                    }
                }
            }

            faceCandidates.append(FaceSharpCandidate(
                boundingBox: fb,
                heightPx: faceHeightPx,
                heightRatio: Double(fb.height),
                yawAbs: yaw,
                eyeCropRects: faceEyeRects
            ))

            let eyeRect: CGRect
            if !eyeImgPts.isEmpty {
                var minX = Double.greatestFiniteMagnitude, maxX = -Double.greatestFiniteMagnitude
                var minY = Double.greatestFiniteMagnitude, maxY = -Double.greatestFiniteMagnitude
                for pt in eyeImgPts {
                    minX = min(minX, Double(pt.x)); maxX = max(maxX, Double(pt.x))
                    minY = min(minY, Double(pt.y)); maxY = max(maxY, Double(pt.y))
                }
                let cx = (minX + maxX) * 0.5
                let cy = (minY + maxY) * 0.5
                let rawW = max(maxX - minX, Double(fb.width) * 0.45)
                let rawH = max(maxY - minY, Double(fb.height) * 0.18)
                let targetW = min(max(rawW * 1.55, Double(fb.width) * 0.85, 0.06), 0.72)
                let targetH = min(max(rawH * 2.4, targetW / 1.55, 0.045), 0.52)
                let x0 = min(max(cx - targetW * 0.5, 0), max(0, 1.0 - targetW))
                let y0 = min(max(cy - targetH * 0.5, 0), max(0, 1.0 - targetH))
                eyeRect = CGRect(x: x0, y: y0, width: min(targetW, 1.0 - x0), height: min(targetH, 1.0 - y0))
            } else {
                // 兜底：取人脸上半区域（双眼所在带）
                let w = min(max(Double(fb.width) * 0.92, 0.06), 0.72)
                let h = min(max(Double(fb.height) * 0.44, 0.045), 0.52)
                let cx = Double(fb.midX)
                let cy = Double(fb.minY) + Double(fb.height) * 0.64
                let x0 = min(max(cx - w * 0.5, 0), max(0, 1.0 - w))
                let y0 = min(max(cy - h * 0.5, 0), max(0, 1.0 - h))
                eyeRect = CGRect(x: x0, y: y0, width: min(w, 1.0 - x0), height: min(h, 1.0 - y0))
            }
            eyeBoxes.append([Double(eyeRect.minX), Double(eyeRect.minY), Double(eyeRect.width), Double(eyeRect.height)])
        }

        return ExtractedFaceInfo(
            eyesClosed: eyesClosed,
            focusROIs: focusROIs,
            eyeBoxes: eyeBoxes,
            faceBoxes: faceBoxes,
            faceCandidates: faceCandidates
        )
    }

    private static func separableBlur1D(_ src: [Double], width w: Int, height h: Int, kernel: [Double]) -> [Double] {
        var tmp = [Double](repeating: 0, count: w * h)
        var out = tmp
        // Both Gaussian kernels are symmetric. Clamp only the two boundary
        // positions, keeping the same replicated edges as the reference filter.
        let a = kernel[0], b = kernel[1]
        let five = kernel.count == 5
        let c = five ? kernel[2] : 0
        for y in 0..<h {
            let r = y * w
            for x in 0..<w {
                let i = r + x
                let l = x > 0 ? i - 1 : i
                let u = x + 1 < w ? i + 1 : i
                if five {
                    let outer = a * src[max(r, i - 2)] + b * src[l]
                    tmp[i] = outer + c * src[i] + b * src[u] + a * src[min(r + w - 1, i + 2)]
                } else {
                    tmp[i] = a * src[l] + b * src[i] + a * src[u]
                }
            }
        }
        for y in 0..<h {
            let r = y * w
            let l = max(0, y - 1) * w, u = min(y + 1, h - 1) * w
            let ll = max(0, y - 2) * w, uu = min(y + 2, h - 1) * w
            for x in 0..<w {
                if five {
                    let outer = a * tmp[ll + x] + b * tmp[l + x]
                    out[r + x] = outer + c * tmp[r + x] + b * tmp[u + x] + a * tmp[uu + x]
                } else {
                    out[r + x] = a * tmp[l + x] + b * tmp[r + x] + a * tmp[u + x]
                }
            }
        }
        return out
    }

    /// 评估裁剪块（不缩图原像素）的重模糊衰减率 × 高频边缘能量（抑制单像素噪点与失焦大边界假锐）。
    static func measurePatchSharpness(_ cgImage: CGImage) -> Double {
        let w = cgImage.width, h = cgImage.height
        guard w >= 20, h >= 20 else { return 0 }
        var grayU8 = [UInt8](repeating: 0, count: w * h)
        let cs = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &grayU8, width: w, height: h, bitsPerComponent: 8,
            bytesPerRow: w, space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return 0
        }
        ctx.interpolationQuality = .none
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        let countPx = w * h
        var g = [Double](repeating: 0, count: countPx)
        for i in 0..<countPx {
            g[i] = Double(grayU8[i]) / 255.0
        }

        var allLaps: [Double] = []
        var smoothLaps: [Double] = []
        allLaps.reserveCapacity(countPx / 4)
        smoothLaps.reserveCapacity(countPx / 4)
        for y in stride(from: 1, to: h - 1, by: 2) {
            let r = y * w
            for x in stride(from: 1, to: w - 1, by: 2) {
                let i = r + x
                let v = abs(
                    g[i - w - 1] - 2.0 * g[i - w] + g[i - w + 1]
                    - 2.0 * g[i - 1] + 4.0 * g[i] - 2.0 * g[i + 1]
                    + g[i + w - 1] - 2.0 * g[i + w] + g[i + w + 1]
                )
                allLaps.append(v)
                let localGrad = hypot((g[i + 1] - g[i - 1]) * 0.5, (g[i + w] - g[i - w]) * 0.5)
                if localGrad < 0.10 {
                    let lo = min(min(min(g[i - w - 1], g[i - w]), min(g[i - w + 1], g[i - 1])),
                                 min(min(g[i], g[i + 1]), min(g[i + w - 1], min(g[i + w], g[i + w + 1]))))
                    let hi = max(max(max(g[i - w - 1], g[i - w]), max(g[i - w + 1], g[i - 1])),
                                 max(max(g[i], g[i + 1]), max(g[i + w - 1], max(g[i + w], g[i + w + 1]))))
                    if hi - lo < 0.35 {
                        smoothLaps.append(v)
                    }
                }
            }
        }
        let rawNoise: Double
        let hasSmooth: Bool
        if smoothLaps.count >= max(16, allLaps.count / 10) {
            vDSP_vsortD(&smoothLaps, vDSP_Length(smoothLaps.count), 1)
            rawNoise = smoothLaps[smoothLaps.count / 2] * 1.4826 / 6.0
            hasSmooth = true
        } else if !allLaps.isEmpty {
            vDSP_vsortD(&allLaps, vDSP_Length(allLaps.count), 1)
            rawNoise = allLaps[allLaps.count / 6] * 1.4826 / 6.0
            hasSmooth = false
        } else {
            rawNoise = 0
            hasSmooth = false
        }
        let noise = hasSmooth ? min(rawNoise, 0.12) : min(rawNoise, 0.035)

        let k3 = [0.25, 0.5, 0.25]
        let k5 = [0.0625, 0.25, 0.375, 0.25, 0.0625]
        let s1 = separableBlur1D(g, width: w, height: h, kernel: k3)
        let s2 = separableBlur1D(separableBlur1D(s1, width: w, height: h, kernel: k5), width: w, height: h, kernel: k5)

        let innerCount = max(0, (w - 4) * (h - 4))
        var g1List: [Double] = []
        var hfList: [Double] = []
        g1List.reserveCapacity(innerCount)
        hfList.reserveCapacity(innerCount)

        for y in 2..<(h - 2) {
            let r = y * w
            for x in 2..<(w - 2) {
                let i = r + x
                let gx1 = (s1[i + 1] - s1[i - 1]) * 0.5
                let gy1 = (s1[i + w] - s1[i - w]) * 0.5
                let m1 = hypot(gx1, gy1)

                let gx2 = (s2[i + 1] - s2[i - 1]) * 0.5
                let gy2 = (s2[i + w] - s2[i - w]) * 0.5
                let m2 = hypot(gx2, gy2)

                g1List.append(m1)
                hfList.append(max(0.0, m1 - m2))
            }
        }
        guard !g1List.isEmpty else { return 0 }

        var g1Sorted = g1List
        vDSP_vsortD(&g1Sorted, vDSP_Length(g1Sorted.count), 1)
        var hfSorted = hfList
        vDSP_vsortD(&hfSorted, vDSP_Length(hfSorted.count), 1)
        let cntAll = g1List.count
        let g1P98 = g1Sorted[min(cntAll - 1, Int(Double(cntAll) * 0.98))]
        let hfP98 = hfSorted[min(cntAll - 1, Int(Double(cntAll) * 0.98))]
        let hfP99 = hfSorted[min(cntAll - 1, Int(Double(cntAll) * 0.99))]

        let edgeThresh = max(0.016, noise * 3.2, g1P98 * 0.38)
        var sumG1 = 0.0
        var sumHF = 0.0
        var edgeCount = 0
        for idx in 0..<cntAll where g1List[idx] >= edgeThresh {
            sumG1 += g1List[idx]
            sumHF += hfList[idx]
            edgeCount += 1
        }
        let support = min(1.0, Double(edgeCount) / max(150.0, Double(cntAll) * 0.012))
        let decay = sumG1 > 1e-6 ? (sumHF / sumG1) : 0.0

        let decayNorm = min(max((decay - 0.155) / 0.265, 0.0), 1.0)
        let hfBlend = hfP98 * 0.65 + hfP99 * 0.35
        let hfFloor = max(0.0055, noise * 1.45)
        let hfNorm = min(max((hfBlend - hfFloor) / 0.024, 0.0), 1.0)
        let snr = g1P98 / max(noise, 0.002)
        let snrGate = min(max((snr - 2.3) / 1.5, 0.0), 1.0)
        return min(max(pow(decayNorm, 0.78) * pow(hfNorm, 0.22) * support * snrGate * 100.0, 0.0), 100.0)
    }

    private static func measureRegionGridSharpness(
        cgImage: CGImage,
        normalizedROI: CGRect,
        insetFrac: Double = 0.0,
        top1Weight: Double = 0.45
    ) -> Double {
        let iw = cgImage.width, ih = cgImage.height
        let adjMinX = Double(normalizedROI.minX) + Double(normalizedROI.width) * insetFrac
        let adjMaxX = Double(normalizedROI.maxX) - Double(normalizedROI.width) * insetFrac
        let adjMinY = Double(normalizedROI.minY) + Double(normalizedROI.height) * insetFrac
        let adjMaxY = Double(normalizedROI.maxY) - Double(normalizedROI.height) * insetFrac
        guard adjMaxX > adjMinX, adjMaxY > adjMinY else { return 0 }

        let rx0 = max(0, Int((adjMinX * Double(iw)).rounded()))
        let ryTop = max(0, Int(((1.0 - adjMaxY) * Double(ih)).rounded()))
        let rx1 = min(iw, Int((adjMaxX * Double(iw)).rounded()))
        let ryBot = min(ih, Int(((1.0 - adjMinY) * Double(ih)).rounded()))
        let rw = max(24, rx1 - rx0)
        let rh = max(24, ryBot - ryTop)
        let side = min(160, max(48, min(rw, rh)))

        var scores: [Double] = []
        if rw <= 200 && rh <= 200 {
            let rect = CGRect(x: rx0, y: ryTop, width: min(rw, iw - rx0), height: min(rh, ih - ryTop))
            if rect.width >= 20, rect.height >= 20, let crop = cgImage.cropping(to: rect) {
                scores.append(measurePatchSharpness(crop))
            }
        } else {
            scores.reserveCapacity(9)
            for gy in 0..<3 {
                for gx in 0..<3 {
                    let cx = rx0 + Int(Double(rw) * (Double(gx) + 0.5) / 3.0)
                    let cy = ryTop + Int(Double(rh) * (Double(gy) + 0.5) / 3.0)
                    let x0 = max(rx0, min(rx0 + rw - side, cx - side / 2))
                    let y0 = max(ryTop, min(ryTop + rh - side, cy - side / 2))
                    let rect = CGRect(x: x0, y: y0, width: min(side, iw - x0), height: min(side, ih - y0))
                    if rect.width >= 20, rect.height >= 20, let crop = cgImage.cropping(to: rect) {
                        scores.append(measurePatchSharpness(crop))
                    }
                }
            }
        }
        guard !scores.isEmpty else { return measurePatchSharpness(cgImage) }
        scores.sort(by: >)
        return scores.count >= 2 ? (scores[0] * top1Weight + scores[1] * (1.0 - top1Weight)) : scores[0]
    }

    private static func computeExposureScore(cgImage: CGImage) -> Double {
        let side = 48
        var gray = [UInt8](repeating: 0, count: side * side)
        let cs = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(data: &gray, width: side, height: side, bitsPerComponent: 8,
                                  bytesPerRow: side, space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
            return 50
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
        var clippedHi = 0, clippedLo = 0, sum = 0.0
        for b in gray {
            let v = Double(b) / 255.0
            sum += v
            if v > 0.985 { clippedHi += 1 }
            if v < 0.015 { clippedLo += 1 }
        }
        let n = Double(side * side)
        let mean = sum / n
        let hiRatio = Double(clippedHi) / n
        let loRatio = Double(clippedLo) / n
        let centerPenalty = abs(mean - 0.45) * 45.0
        let clipPenalty = (hiRatio + loRatio) * 140.0
        return min(max(100.0 - centerPenalty - clipPenalty, 0), 100)
    }

    private static let exifCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current
        return cal
    }()

    private static func parseExifDate(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let bytes = Array(trimmed.utf8)
        guard bytes.count >= 19 else { return nil }
        func digit(_ o: Int) -> Int? {
            let b = bytes[o]
            guard b >= 0x30 && b <= 0x39 else { return nil }
            return Int(b - 0x30)
        }
        func num2(_ o: Int) -> Int? {
            guard let a = digit(o), let b = digit(o + 1) else { return nil }
            return a * 10 + b
        }
        func num4(_ o: Int) -> Int? {
            guard let a = digit(o), let b = digit(o + 1), let c = digit(o + 2), let d = digit(o + 3) else { return nil }
            return a * 1000 + b * 100 + c * 10 + d
        }
        guard let y = num4(0), let mo = num2(5), let d = num2(8),
              let h = num2(11), let mi = num2(14), let s = num2(17),
              (1900...2999).contains(y), (1...12).contains(mo), (1...31).contains(d),
              (0...23).contains(h), (0...59).contains(mi), (0...59).contains(s) else {
            return nil
        }
        var comps = DateComponents()
        comps.calendar = exifCalendar
        comps.timeZone = exifCalendar.timeZone
        comps.year = y; comps.month = mo; comps.day = d
        comps.hour = h; comps.minute = mi; comps.second = s
        return exifCalendar.date(from: comps)
    }
}
