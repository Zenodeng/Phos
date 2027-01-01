import Foundation
import Vision
import CoreML
import CoreGraphics

/// 线程安全的本地 Chinese-CLIP ViT-B/16 跨模态双语语义搜图引擎。
/// 存放位置：`~/Library/Application Support/Phos/Models/{CLIPImage.mlmodelc, CLIPText.mlmodelc, CLIPVocab.txt}`
final class CoreMLSemanticSearchEngine: @unchecked Sendable {
    static let shared = CoreMLSemanticSearchEngine()

    static let imageSize = 224
    static let seqLen = 52
    static let embeddingDim = 512
    static let defaultSimilarityThreshold: Float = 0.24
    static let imageMean: [Float] = [0.48145466, 0.4578275, 0.40821073]
    static let imageStd: [Float] = [0.26862954, 0.26130258, 0.27577711]
    static let clsTokenID: Int32 = 101
    static let sepTokenID: Int32 = 102
    static let padTokenID: Int32 = 0
    static let unkTokenID: Int32 = 100

    private let lock = NSLock()
    private var cachedImageModel: MLModel?
    private var cachedTextModel: MLModel?
    private var cachedVocab: [String: Int32]?
    private var loadAttempted = false
    private var textVecCache: [String: [Float]] = [:]
    private var textVecOrder: [String] = []
    private let maxTextCache = 128

    var modelsDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Phos/Models", isDirectory: true)
    }
    var clipImageURL: URL { modelsDirectory.appendingPathComponent("CLIPImage.mlmodelc") }
    var clipTextURL: URL { modelsDirectory.appendingPathComponent("CLIPText.mlmodelc") }
    var clipVocabURL: URL { modelsDirectory.appendingPathComponent("CLIPVocab.txt") }

    var isInstalled: Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: clipImageURL.path)
            && fm.fileExists(atPath: clipTextURL.path)
            && fm.fileExists(atPath: clipVocabURL.path)
    }

    var modelSizeDescription: String? {
        guard isInstalled else { return nil }
        var total: Int64 = 0
        for root in [clipImageURL, clipTextURL] {
            if let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) {
                for case let f as URL in en {
                    if let sz = try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize { total += Int64(sz) }
                }
            }
        }
        if let sz = try? clipVocabURL.resourceValues(forKeys: [.fileSizeKey]).fileSize { total += Int64(sz) }
        return String(format: "%.1f MB", max(0.1, Double(total) / 1_048_576.0))
    }

    func resetCache() {
        lock.lock()
        clearCacheLocked()
        lock.unlock()
    }

    private func clearCacheLocked() {
        cachedImageModel = nil
        cachedTextModel = nil
        cachedVocab = nil
        loadAttempted = false
        textVecCache.removeAll()
        textVecOrder.removeAll()
    }

    /// Core ML must be able to load *both* encoders and the exact tokenizer
    /// before any existing files can be replaced.
    private typealias Resources = (img: MLModel, txt: MLModel, vocab: [String: Int32])

    private static func readResources(in folder: URL) -> Resources? {
        let vocabFile = folder.appendingPathComponent("CLIPVocab.txt")
        guard let length = try? vocabFile.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              length > 0 && length <= 2_000_000,
              let text = try? String(contentsOf: vocabFile, encoding: .utf8) else { return nil }
        var tokens = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        if tokens.last?.isEmpty == true { tokens.removeLast() }
        guard tokens.count == 21_128, tokens[0] == "[PAD]", tokens[100] == "[UNK]",
              tokens[101] == "[CLS]", tokens[102] == "[SEP]", tokens[103] == "[MASK]" else { return nil }
        var vocabulary = [String: Int32](minimumCapacity: tokens.count)
        for (index, token) in tokens.enumerated() { vocabulary[String(token)] = Int32(index) }

        let cfg = MLModelConfiguration()
        cfg.computeUnits = .cpuAndGPU
        guard let img = try? MLModel(contentsOf: folder.appendingPathComponent("CLIPImage.mlmodelc"), configuration: cfg),
              let txt = try? MLModel(contentsOf: folder.appendingPathComponent("CLIPText.mlmodelc"), configuration: cfg)
        else { return nil }
        func accepts(_ io: [String: MLFeatureDescription], _ name: String, _ shape: [Int],
                     _ type: MLMultiArrayDataType) -> Bool {
            guard let c = io[name]?.multiArrayConstraint else { return false }
            return c.shape.map(\.intValue) == shape && c.dataType == type
        }
        let image = img.modelDescription, textModel = txt.modelDescription
        guard image.inputDescriptionsByName.count == 1, textModel.inputDescriptionsByName.count == 2,
              accepts(image.inputDescriptionsByName, "image", [1, 3, imageSize, imageSize], .float32),
              accepts(textModel.inputDescriptionsByName, "input_ids", [1, seqLen], .int32),
              accepts(textModel.inputDescriptionsByName, "attention_mask", [1, seqLen], .int32),
              accepts(image.outputDescriptionsByName, "embedding", [1, embeddingDim], .float32),
              accepts(textModel.outputDescriptionsByName, "embedding", [1, embeddingDim], .float32) else { return nil }
        return (img, txt, vocabulary)
    }

    private static let fileNames = ["CLIPImage.mlmodelc", "CLIPText.mlmodelc", "CLIPVocab.txt"]

    /// Keep every displaced item on the same volume until the group succeeds.
    /// If recovery itself fails, leave the unreturned originals in backup.
    static func replaceFiles(in directory: URL, with staged: URL?) throws {
        let fm = FileManager.default
        let saved = directory.appendingPathComponent(".clip-backup-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: saved, withIntermediateDirectories: true)
        var previous = [URL](), placed = [URL]()
        do {
            for name in fileNames {
                let current = directory.appendingPathComponent(name)
                if fm.fileExists(atPath: current.path) {
                    try fm.moveItem(at: current, to: saved.appendingPathComponent(name))
                    previous.append(current)
                }
                if let staged {
                    try fm.moveItem(at: staged.appendingPathComponent(name), to: current)
                    placed.append(current)
                }
            }
        } catch {
            for item in placed.reversed() { try? fm.removeItem(at: item) }
            var restoreError: Error?
            for item in previous.reversed() {
                do { try fm.moveItem(at: saved.appendingPathComponent(item.lastPathComponent), to: item) }
                catch { restoreError = error }
            }
            if let restoreError { throw restoreError }
            try? fm.removeItem(at: saved)
            throw error
        }
        try? fm.removeItem(at: saved)
    }

    private func replaceInstalled(with staged: URL?) throws {
        lock.lock()
        defer {
            clearCacheLocked()
            lock.unlock()
        }
        try Self.replaceFiles(in: modelsDirectory, with: staged)
    }

    /// 导入包含两个编码器和词表的文件夹。转换与校验在独立临时目录完成。
    func installModels(from sourceURL: URL) throws {
        let fm = FileManager.default
        let invalid = NSError(domain: "Phos.SemanticSearch", code: 4001,
                              userInfo: [NSLocalizedDescriptionKey: L10n.tr("无法识别的语义搜图模型，请选择包含 CLIPImage、CLIPText 与 CLIPVocab.txt 的文件夹。")])
        let staging = modelsDirectory.appendingPathComponent(".clip-install-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        for name in Self.fileNames {
            let src = sourceURL.appendingPathComponent(name)
            let target = staging.appendingPathComponent(name)
            if fm.fileExists(atPath: src.path) {
                guard (try src.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true else { throw invalid }
                try fm.copyItem(at: src, to: target)
            } else if src.pathExtension == "mlmodelc" {
                let package = src.deletingPathExtension().appendingPathExtension("mlpackage")
                guard fm.fileExists(atPath: package.path) else { throw invalid }
                let compiled = try MLModel.compileModel(at: package)
                defer { try? fm.removeItem(at: compiled) }
                try fm.moveItem(at: compiled, to: target)
            } else {
                throw invalid
            }
        }
        guard Self.readResources(in: staging) != nil else { throw invalid }
        try replaceInstalled(with: staging)
    }

    func removeModels() throws {
        try replaceInstalled(with: nil)
    }

    private func loadResources() -> Resources? {
        lock.lock()
        defer { lock.unlock() }
        if let i = cachedImageModel, let t = cachedTextModel, let v = cachedVocab {
            return (i, t, v)
        }
        guard isInstalled, !loadAttempted else { return nil }
        loadAttempted = true
        guard let models = Self.readResources(in: modelsDirectory) else { return nil }
        cachedImageModel = models.img
        cachedTextModel = models.txt
        cachedVocab = models.vocab
        return models
    }


    // MARK: - 纯 Swift BERT WordPiece 分词器（与 Chinese-CLIP / BertTokenizer 对齐）

    private static func isCJKChar(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (v >= 0x4E00 && v <= 0x9FFF)
            || (v >= 0x3400 && v <= 0x4DBF)
            || (v >= 0x20000 && v <= 0x2A6DF)
            || (v >= 0x2A700 && v <= 0x2B73F)
            || (v >= 0x2B740 && v <= 0x2B81F)
            || (v >= 0x2B820 && v <= 0x2CEAF)
            || (v >= 0xF900 && v <= 0xFAFF)
            || (v >= 0x2F800 && v <= 0x2FA1F)
    }

    private static func isPunctuation(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        if (v >= 33 && v <= 47) || (v >= 58 && v <= 64) || (v >= 91 && v <= 96) || (v >= 123 && v <= 126) {
            return true
        }
        return CharacterSet.punctuationCharacters.contains(scalar)
    }

    static func basicTokenize(_ text: String) -> [String] {
        // 小写化并剥离重音组合符（与 BertTokenizer do_lower_case=True 一致）
        let lower = text.lowercased().decomposedStringWithCanonicalMapping
        var spaced = ""
        spaced.reserveCapacity(lower.count * 2)
        for s in lower.unicodeScalars {
            if s.properties.generalCategory == .nonspacingMark { continue }
            if s.value == 0 || s.value == 0xFFFD { continue }
            if CharacterSet.whitespacesAndNewlines.contains(s) || CharacterSet.controlCharacters.contains(s) {
                spaced.append(" ")
            } else if isCJKChar(s) || isPunctuation(s) {
                spaced.append(" ")
                spaced.unicodeScalars.append(s)
                spaced.append(" ")
            } else {
                spaced.unicodeScalars.append(s)
            }
        }
        return spaced.split(separator: " ").map(String.init)
    }

    static func wordPieceTokenize(_ text: String, vocab: [String: Int32], maxLen: Int = seqLen) -> (ids: [Int32], mask: [Int32]) {
        var ids = [Int32](repeating: padTokenID, count: maxLen)
        var mask = [Int32](repeating: 0, count: maxLen)
        var seq: [Int32] = [clsTokenID]
        let maxContent = max(0, maxLen - 2)

        for token in basicTokenize(text) {
            if seq.count - 1 >= maxContent { break }
            if token.count > 100 {
                seq.append(unkTokenID)
                continue
            }
            let chars = Array(token)
            var isBad = false
            var start = 0
            var subTokens: [Int32] = []
            while start < chars.count {
                var end = chars.count
                var matched: Int32? = nil
                while start < end {
                    let piece = String(chars[start..<end])
                    let candidate = start > 0 ? "##" + piece : piece
                    if let tid = vocab[candidate] {
                        matched = tid
                        break
                    }
                    end -= 1
                }
                guard let foundID = matched else {
                    isBad = true
                    break
                }
                subTokens.append(foundID)
                start = end
            }
            if isBad {
                seq.append(unkTokenID)
            } else {
                for tid in subTokens {
                    if seq.count - 1 >= maxContent { break }
                    seq.append(tid)
                }
            }
        }
        seq.append(sepTokenID)
        for i in 0..<min(seq.count, maxLen) {
            ids[i] = seq[i]
            mask[i] = 1
        }
        return (ids, mask)
    }

    func tokenize(_ text: String) -> (ids: [Int32], mask: [Int32])? {
        guard let res = loadResources() else { return nil }
        return Self.wordPieceTokenize(text, vocab: res.vocab, maxLen: Self.seqLen)
    }

    // MARK: - 向量编码与检索

    static func normalize(_ vec: [Float]) -> [Float] {
        var sumSq: Float = 0
        for x in vec where x.isFinite { sumSq += x * x }
        guard sumSq > 1e-12 else { return vec }
        let inv = 1.0 / sqrtf(sumSq)
        return vec.map { $0.isFinite ? $0 * inv : 0 }
    }

    static func cosineSimilarity(_ a: [Float], _ b: [Float]) -> Float {
        let n = min(a.count, b.count)
        guard n > 0 else { return 0 }
        var dot: Float = 0
        for i in 0..<n { dot += a[i] * b[i] }
        return dot
    }

    static func encodeVectorB64(_ vec: [Float]) -> String {
        let norm = normalize(vec)
        var halfs = [UInt16](repeating: 0, count: norm.count)
        for i in norm.indices { halfs[i] = Float16(norm[i]).bitPattern }
        return halfs.withUnsafeBytes { Data($0).base64EncodedString() }
    }

    static func decodeVectorB64(_ b64: String) -> [Float] {
        guard let data = Data(base64Encoded: b64), data.count % 2 == 0 else { return [] }
        let count = data.count / 2
        var out = [Float](repeating: 0, count: count)
        data.withUnsafeBytes { raw in
            let ptr = raw.bindMemory(to: UInt16.self)
            for i in 0..<count { out[i] = Float(Float16(bitPattern: ptr[i])) }
        }
        return out
    }

    func encodeText(_ text: String) -> [Float]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        lock.lock()
        if let hit = textVecCache[trimmed] {
            lock.unlock()
            return hit
        }
        lock.unlock()

        guard let (_, txtModel, vocab) = loadResources() else { return nil }
        let (ids, mask) = Self.wordPieceTokenize(trimmed, vocab: vocab, maxLen: Self.seqLen)
        guard let vec = runTextModel(txtModel, ids: ids, mask: mask) else { return nil }

        lock.lock()
        guard cachedTextModel === txtModel else {
            lock.unlock()
            return nil
        }
        textVecCache[trimmed] = vec
        textVecOrder.append(trimmed)
        if textVecOrder.count > maxTextCache {
            let old = textVecOrder.removeFirst()
            textVecCache.removeValue(forKey: old)
        }
        lock.unlock()
        return vec
    }

    func encodeTokenIDs(_ ids: [Int32], mask: [Int32]) -> [Float]? {
        guard let (_, txtModel, _) = loadResources(),
              ids.count == Self.seqLen, mask.count == Self.seqLen else { return nil }
        return runTextModel(txtModel, ids: ids, mask: mask)
    }

    private func runTextModel(_ model: MLModel, ids: [Int32], mask: [Int32]) -> [Float]? {
        guard let idsArr = try? MLMultiArray(shape: [1, NSNumber(value: Self.seqLen)], dataType: .int32),
              let maskArr = try? MLMultiArray(shape: [1, NSNumber(value: Self.seqLen)], dataType: .int32) else {
            return nil
        }
        let idsPtr = idsArr.dataPointer.bindMemory(to: Int32.self, capacity: Self.seqLen)
        let maskPtr = maskArr.dataPointer.bindMemory(to: Int32.self, capacity: Self.seqLen)
        for i in 0..<Self.seqLen {
            idsPtr[i] = ids[i]
            maskPtr[i] = mask[i]
        }
        guard let provider = try? MLDictionaryFeatureProvider(dictionary: [
            "input_ids": MLFeatureValue(multiArray: idsArr),
            "attention_mask": MLFeatureValue(multiArray: maskArr),
        ]) else { return nil }
        lock.lock()
        let pred = try? model.prediction(from: provider)
        lock.unlock()
        return Self.readEmbedding(from: pred)
    }

    func encodeImage(_ cg: CGImage) -> [Float]? {
        guard let (imgModel, _, _) = loadResources() else { return nil }
        let side = Self.imageSize
        var px = [UInt8](repeating: 0, count: side * side * 4)
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: &px, width: side, height: side, bitsPerComponent: 8,
                                  bytesPerRow: side * 4, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        // 居中裁剪正方形或等比缩放填满（与 CLIPProcessor resize+center crop 近似）
        let srcW = CGFloat(cg.width), srcH = CGFloat(cg.height)
        let cropSide = min(srcW, srcH)
        let cropRect = CGRect(x: (srcW - cropSide) * 0.5, y: (srcH - cropSide) * 0.5, width: cropSide, height: cropSide).integral
        let target = (cropRect.width >= 8 && cropRect.height >= 8 ? cg.cropping(to: cropRect) : nil) ?? cg
        ctx.draw(target, in: CGRect(x: 0, y: 0, width: side, height: side))

        let plane = side * side
        var planar = [Float](repeating: 0, count: 3 * plane)
        let inv255: Float = 1.0 / 255.0
        for i in 0..<plane {
            let p = i * 4
            planar[i] = (Float(px[p]) * inv255 - Self.imageMean[0]) / Self.imageStd[0]
            planar[plane + i] = (Float(px[p + 1]) * inv255 - Self.imageMean[1]) / Self.imageStd[1]
            planar[2 * plane + i] = (Float(px[p + 2]) * inv255 - Self.imageMean[2]) / Self.imageStd[2]
        }
        return runImageModel(imgModel, planar: planar)
    }

    func encodeImagePlanar(_ planar: [Float]) -> [Float]? {
        guard let (imgModel, _, _) = loadResources(),
              planar.count == 3 * Self.imageSize * Self.imageSize else { return nil }
        return runImageModel(imgModel, planar: planar)
    }

    private func runImageModel(_ model: MLModel, planar: [Float]) -> [Float]? {
        let side = Self.imageSize
        guard let inArr = try? MLMultiArray(shape: [1, 3, NSNumber(value: side), NSNumber(value: side)], dataType: .float32) else {
            return nil
        }
        let dst = inArr.dataPointer.bindMemory(to: Float.self, capacity: planar.count)
        for i in 0..<planar.count { dst[i] = planar[i] }
        guard let provider = try? MLDictionaryFeatureProvider(dictionary: [
            "image": MLFeatureValue(multiArray: inArr)
        ]) else { return nil }
        lock.lock()
        let pred = try? model.prediction(from: provider)
        lock.unlock()
        return Self.readEmbedding(from: pred)
    }

    private static func readEmbedding(from pred: MLFeatureProvider?) -> [Float]? {
        guard let out = pred?.featureValue(for: "embedding")?.multiArrayValue, out.count == embeddingDim else { return nil }
        var vec = [Float](repeating: 0, count: out.count)
        if out.dataType == .float32 {
            let ptr = out.dataPointer.bindMemory(to: Float.self, capacity: out.count)
            for i in 0..<out.count { vec[i] = ptr[i].isFinite ? ptr[i] : 0 }
        } else {
            for i in 0..<out.count {
                let v = out[i].floatValue
                vec[i] = v.isFinite ? v : 0
            }
        }
        return normalize(vec)
    }
}

/// P3 本地双语语义搜图与视觉相似检索（中英概念词典 + OCR 文本 + VNFeaturePrint 相似度 + 可选 Core ML Chinese-CLIP）。
enum SemanticSearchEngine {
    static var clipImageURL: URL { CoreMLSemanticSearchEngine.shared.clipImageURL }
    static var clipTextURL: URL { CoreMLSemanticSearchEngine.shared.clipTextURL }

    static var isCLIPInstalled: Bool {
        CoreMLSemanticSearchEngine.shared.isInstalled
    }

    /// 120+ 组双语摄影概念词条（中文/英文触发词 → 语义扩展标签组）。
    private static let conceptDictionary: [([String], [String])] = [
        (["夕阳", "日落", "落日", "晚霞", "黄昏", "sunset", "dusk"], ["sunset", "sunrise", "dusk", "twilight", "sky", "evening", "sun", "夕阳", "日落"]),
        (["日出", "朝霞", "清晨", "黎明", "sunrise", "dawn"], ["sunrise", "dawn", "morning", "sky", "sun", "日出"]),
        (["猫", "猫咪", "小猫", "喵", "cat", "kitten"], ["cat", "feline", "kitten", "tabby", "pet", "mammal", "猫"]),
        (["狗", "小狗", "汪", "犬", "dog", "puppy"], ["dog", "canine", "puppy", "hound", "pet", "mammal", "狗"]),
        (["人像", "人物", "人", "肖像", "美女", "帅哥", "女孩", "男孩", "portrait", "person", "people", "human"], ["person", "people", "portrait", "face", "human", "woman", "man", "child", "人像", "人物"]),
        (["风景", "风光", "自然", "landscape", "nature", "scenery"], ["landscape", "nature", "outdoor", "scenery", "valley", "horizon", "风景"]),
        (["雪山", "高山", "山", "山峰", "山脉", "mountain", "alpine", "peak"], ["mountain", "peak", "alpine", "ridge", "cliff", "snow", "hill", "valley", "雪山", "山"]),
        (["海边", "大海", "海洋", "沙滩", "海浪", "海岸", "ocean", "sea", "beach", "coast"], ["sea", "ocean", "beach", "coast", "shore", "water", "wave", "sand", "海"]),
        (["湖", "湖泊", "江", "河", "水面", "倒影", "lake", "river", "reflection"], ["lake", "river", "water", "pond", "reflection", "boat", "湖", "河"]),
        (["森林", "树林", "树木", "树", "forest", "wood", "tree"], ["forest", "tree", "woods", "woodland", "foliage", "leaf", "森林", "树"]),
        (["花", "鲜花", "花朵", "樱花", "桃花", "玫瑰", "向日葵", "flower", "blossom"], ["flower", "blossom", "petal", "flora", "plant", "rose", "cherry blossom", "花"]),
        (["雪", "下雪", "雪景", "冬季", "冰", "snow", "winter", "ice"], ["snow", "winter", "ice", "frost", "glacier", "cold", "雪"]),
        (["雨", "雨天", "雨景", "rain", "rainy"], ["rain", "wet", "umbrella", "puddle", "storm", "雨"]),
        (["云", "云彩", "蓝天", "天空", "cloud", "sky"], ["sky", "cloud", "overcast", "horizon", "blue sky", "天空", "云"]),
        (["雾", "大雾", "云海", "薄雾", "fog", "mist"], ["fog", "mist", "haze", "cloud", "atmosphere", "雾"]),
        (["夜景", "夜晚", "黑夜", "深夜", "夜", "night", "nightscape"], ["night", "dark", "neon", "street light", "illuminated", "cityscape", "夜景"]),
        (["星空", "银河", "星星", "月亮", "夜空", "stars", "milky way", "moon"], ["night sky", "star", "moon", "astronomy", "galaxy", "constellation", "星空", "月"]),
        (["城市", "街头", "街拍", "街道", "都市", "city", "street", "urban"], ["city", "street", "urban", "downtown", "alley", "pedestrian", "traffic", "城市", "街"]),
        (["建筑", "大楼", "高楼", "教堂", "古建筑", "桥", "bridge", "architecture", "building"], ["architecture", "building", "skyscraper", "tower", "bridge", "facade", "interior", "建筑"]),
        (["美食", "食物", "吃的", "咖啡", "甜点", "餐厅", "food", "coffee", "cafe"], ["food", "dish", "meal", "cuisine", "coffee", "cup", "dessert", "restaurant", "美食", "咖啡"]),
        (["车", "汽车", "跑车", "火车", "地铁", "飞机", "car", "train", "plane", "vehicle"], ["car", "vehicle", "automobile", "train", "railway", "aircraft", "bicycle", "motorcycle", "车"]),
        (["鸟", "飞鸟", "海鸥", "bird", "avian"], ["bird", "avian", "feather", "wing", "gull", "eagle", "鸟"]),
        (["运动", "跑步", "篮球", "足球", "滑雪", "sport", "sports"], ["sport", "athlete", "running", "ski", "bicycle", "球"]),
        (["黑白", "单色", "bw", "monochrome", "black and white"], ["monochrome", "black and white", "grayscale", "noir", "黑白"]),
        (["室内", "房间", "家居", "indoor", "interior", "room"], ["indoor", "interior", "room", "furniture", "window", "室内"]),
        (["婚礼", "婚纱", "新人", "wedding", "bride"], ["wedding", "bride", "groom", "dress", "ceremony", "婚礼"]),
        (["动物", "野生动物", "animal", "wildlife"], ["animal", "wildlife", "mammal", "bird", "creature", "动物"]),
        (["秋天", "红叶", "落叶", "秋色", "autumn", "fall"], ["autumn", "fall", "foliage", "maple", "orange leaf", "秋"])
    ]

    private static let stopWords: Set<String> = [
        "的", "了", "在", "下", "上", "里", "中", "与", "和", "或", "拍", "照片", "图片", "一张",
        "the", "a", "an", "in", "on", "at", "under", "of", "with", "and", "or", "photo"
    ]

    // Longest trigger first. The dictionary is static, so build this once.
    private static let sortedEntries: [(trigger: String, expansions: [String])] =
        conceptDictionary.flatMap { triggers, expansions in
            triggers.map { (trigger: $0.lowercased(), expansions: expansions) }
        }.sorted { $0.trigger.count > $1.trigger.count }

    /// 将用户搜索词解析为多个独立的语义概念簇，每个簇是一组等价英文/中文关键词。
    static func expandQueryGroups(_ query: String) -> [[String]] {
        let cleaned = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleaned.isEmpty else { return [] }

        var groups: [[String]] = []
        var remaining = cleaned

        for entry in sortedEntries {
            if remaining.contains(entry.trigger) {
                var fullGroup = entry.expansions.map { $0.lowercased() }
                if !fullGroup.contains(entry.trigger) { fullGroup.insert(entry.trigger, at: 0) }
                groups.append(fullGroup)
                remaining = remaining.replacingOccurrences(of: entry.trigger, with: " ")
            }
        }

        // 把剩下的非停用词作为精确子串簇
        for rawToken in remaining.components(separatedBy: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)) {
            let tok = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !tok.isEmpty, !stopWords.contains(tok) else { continue }
            // 移除常见中文单字虚词前后缀；若剥离后为空说明整个残片都是虚词（如“夕阳下的猫”残留“下的”），直接跳过
            let stripped = tok.trimmingCharacters(in: CharacterSet(charactersIn: "的了着过在上下里中边旁前与和"))
            guard !stripped.isEmpty, !stopWords.contains(stripped) else { continue }
            groups.append([stripped])
        }
        return groups
    }

    static func expandQuery(_ query: String) -> [String] {
        Array(Set(expandQueryGroups(query).flatMap { $0 })).sorted()
    }

    // MARK: - Q01 精确文件名 / 英文按词匹配
    //
    // 旧实现把所有字段拼成一整串后做 `contains`：搜「cat.png」时 `vacation.png` 因为
    // 既含 `cat` 又含 `png` 被误命中；搜「雪」会因扩展词 `ice` 命中 `office`；搜「人像」
    // 会因扩展词 `man` 命中 `germany`。现在：
    // - 完整文件名（带图片扩展名）只做精确文件名比较，不再做语义扩展；
    // - 英文/拉丁词按「词」匹配（整词，或 ≥4 字符的词前缀），不再做无边界子串匹配；
    // - 中文词仍保留子串语义（「雪」可命中「雪景」）。
    private static let imageFileExtensions: Set<String> = [
        "jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "webp", "avif", "bmp", "gif", "jxl",
        "dng", "cr2", "cr3", "nef", "arw", "raf", "orf", "rw2", "pef", "srw", "3fr", "erf", "mrw", "nrw", "raw"
    ]

    static func looksLikeFullFileName(_ query: String) -> Bool {
        let ext = (query as NSString).pathExtension.lowercased()
        guard !ext.isEmpty, ext != query.lowercased() else { return false }
        return imageFileExtensions.contains(ext)
    }

    private static let tokenSeparators = CharacterSet.alphanumerics.inverted

    /// 以非字母数字字符切词；中文连续片段会保持为单个 token，对英文词匹配无影响。
    static func wordTokens(_ text: String) -> [String] {
        text.lowercased().components(separatedBy: tokenSeparators).filter { !$0.isEmpty }
    }

    // A single query can expand into dozens of terms. Normalize and split
    // each term once, never in the per-photo loop.
    private enum Term {
        case substring(String)
        case words([(value: String, prefix: Bool)])

        init(_ term: String) {
            let needle = term.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            if needle.unicodeScalars.allSatisfy({ $0.value < 128 }) {
                let words = needle.components(separatedBy: tokenSeparators).filter { !$0.isEmpty }
                self = .words(words.map { ($0, $0.count >= 4) })
            } else {
                self = .substring(needle)
            }
        }

        func matches(_ haystack: String, tokens: [String]) -> Bool {
            switch self {
            case let .substring(needle): return haystack.contains(needle)
            case let .words(words):
                // 短词只接受整词，避免 cat / man / ice 误中 vacation / germany / office。
                return !words.isEmpty && words.allSatisfy { word in
                    tokens.contains { $0 == word.value || (word.prefix && $0.hasPrefix(word.value)) }
                }
            }
        }
    }

    static func containsTerm(_ term: String, in haystack: String, tokens: [String]) -> Bool {
        Term(term).matches(haystack, tokens: tokens)
    }

    private static func hasCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.value >= 0x2E80 }
    }

    static func matches(metrics: PhotoCullMetrics?, fileName: String, keywords: [String],
                        camera: String = "", lens: String = "", query: String) -> Bool {
        Query(query).matches(metrics: metrics, fileName: fileName, keywords: keywords, camera: camera, lens: lens)
    }

    struct Query {
        private let text: String
        private let groups: [[Term]]
        private let isFullFileNameQuery: Bool
        private let directSubstring: Bool
        private let clipQueryVector: [Float]?
        init(_ input: String) {
            text = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            isFullFileNameQuery = SemanticSearchEngine.looksLikeFullFileName(text)
            directSubstring = SemanticSearchEngine.hasCJK(text)
            groups = isFullFileNameQuery ? [] : SemanticSearchEngine.expandQueryGroups(text).map { $0.map(Term.init) }
            clipQueryVector = (!text.isEmpty && !isFullFileNameQuery && SemanticSearchEngine.isCLIPInstalled)
                ? CoreMLSemanticSearchEngine.shared.encodeText(text)
                : nil
        }
        func matches(metrics: PhotoCullMetrics?, fileName: String, keywords: [String],
                     camera: String, lens: String) -> Bool {
            guard !text.isEmpty else { return true }
            // 完整文件名只命中同名文件自身（大小写不敏感），不再让语义扩展混入无关结果。
            if isFullFileNameQuery { return fileName.lowercased() == text }
            if let qVec = clipQueryVector, let b64 = metrics?.clipVectorB64, !b64.isEmpty {
                let imgVec = CoreMLSemanticSearchEngine.decodeVectorB64(b64)
                if imgVec.count == qVec.count,
                   CoreMLSemanticSearchEngine.cosineSimilarity(qVec, imgVec) >= CoreMLSemanticSearchEngine.defaultSimilarityThreshold {
                    return true
                }
            }
            let direct = ([fileName, camera, lens] + keywords + (metrics?.semanticTags ?? []) + [metrics?.ocrText ?? ""])
                .joined(separator: " \n ").lowercased()
            // 中文整串仍可直接子串命中（如「雪景」「夕阳下的猫」）；英文短串不再做无边界 contains。
            if directSubstring && direct.contains(text) { return true }
            guard !groups.isEmpty else { return false }
            let tokens = direct.components(separatedBy: tokenSeparators).filter { !$0.isEmpty }
            return groups.allSatisfy { terms in
                terms.contains { $0.matches(direct, tokens: tokens) }
            }
        }
    }

    static func rankSimilar(target: VNFeaturePrintObservation,
                            candidates: [(id: UUID, feature: VNFeaturePrintObservation)]) -> [UUID] {
        var scored: [(UUID, Float)] = []
        scored.reserveCapacity(candidates.count)
        for (id, f) in candidates {
            var d: Float = .greatestFiniteMagnitude
            if (try? target.computeDistance(&d, to: f)) != nil {
                scored.append((id, d))
            }
        }
        return scored.sorted { $0.1 < $1.1 }.map(\.0)
    }
}
