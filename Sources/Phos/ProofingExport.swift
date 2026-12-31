import Foundation
import CryptoKit
import CoreImage
import CoreGraphics
import ImageIO

struct ProofingOptions: Codable, Equatable, Sendable {
    var title: String = "选片"
    var photographer: String = ""
    var thumbLongEdge: Int = 1600      // 1200 / 1600 / 2048
    var jpegQuality: Double = 0.82
    var showFilename: Bool = false     // false = 只显示 001、002 序号
    var allowStar: Bool = true
    var allowNote: Bool = true
    var includeWatermark: Bool = true
    var theme: String = "auto"         // auto / light / dark

    init() {}

    init(title: String = "选片",
         photographer: String = "",
         thumbLongEdge: Int = 1600,
         jpegQuality: Double = 0.82,
         showFilename: Bool = false,
         allowStar: Bool = true,
         allowNote: Bool = true,
         includeWatermark: Bool = true,
         theme: String = "auto") {
        self.title = title
        self.photographer = photographer
        self.thumbLongEdge = thumbLongEdge
        self.jpegQuality = jpegQuality
        self.showFilename = showFilename
        self.allowStar = allowStar
        self.allowNote = allowNote
        self.includeWatermark = includeWatermark
        self.theme = theme
    }

    enum CodingKeys: String, CodingKey {
        case title, photographer, thumbLongEdge, jpegQuality, showFilename, allowStar, allowNote, includeWatermark, theme
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ProofingOptions()
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? d.title
        photographer = try c.decodeIfPresent(String.self, forKey: .photographer) ?? d.photographer
        thumbLongEdge = try c.decodeIfPresent(Int.self, forKey: .thumbLongEdge) ?? d.thumbLongEdge
        jpegQuality = try c.decodeIfPresent(Double.self, forKey: .jpegQuality) ?? d.jpegQuality
        showFilename = try c.decodeIfPresent(Bool.self, forKey: .showFilename) ?? d.showFilename
        allowStar = try c.decodeIfPresent(Bool.self, forKey: .allowStar) ?? d.allowStar
        allowNote = try c.decodeIfPresent(Bool.self, forKey: .allowNote) ?? d.allowNote
        includeWatermark = try c.decodeIfPresent(Bool.self, forKey: .includeWatermark) ?? d.includeWatermark
        theme = try c.decodeIfPresent(String.self, forKey: .theme) ?? d.theme
    }

    static func estimatedSizeMB(count: Int, thumbLongEdge: Int) -> Double {
        guard count > 0 else { return 0 }
        let ratio = max(Double(thumbLongEdge), 400.0) / 1600.0
        return Double(count) * 0.26 * pow(ratio, 1.6)
    }
}

struct ProofingPhotoRecord: Codable, Equatable, Sendable {
    let id: String
    let file: String
    let name: String?
    let w: Int
    let h: Int
}

struct ProofingDigestCache {
    private var entries: [URL: (PhotoSourceStamp, Data)] = [:]

    mutating func digest(for url: URL, stamp: PhotoSourceStamp,
                         shouldCancel: (@Sendable () -> Bool)?) throws -> Data {
        if let cached = entries[url], cached.0 == stamp { return cached.1 }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        var length: Int64 = 0
        while true {
            if shouldCancel?() == true || Task.isCancelled { throw CancellationError() }
            guard let chunk = try autoreleasepool(invoking: { try file.read(upToCount: 1024 * 1024) }),
                  !chunk.isEmpty else { break }
            length += Int64(chunk.count)
            hash.update(data: chunk)
        }
        guard length == stamp.identity.size, length > 0, PhotoSourceStamp.capture(url) == stamp else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let digest = Data(hash.finalize())
        entries[url] = (stamp, digest)
        return digest
    }
}

struct ProofingVerifiedItem: Equatable, Sendable {
    let url: URL
    let virtualCopyID: UUID?
    let stamp: PhotoSourceStamp
    let row: String

    // A second window can label an image after matching but before the
    // sidecar transaction. Compare the persisted value inside the write lock.
    var expectedLabel: ColorLabel? = nil
    let delivery: ClientExportProof

    func persistedLabel(for item: PhotoItem) throws -> ColorLabel {
        let record = try SidecarStore.editingRecord(for: url, cameraModel: item.cameraModel)
        if let copyID = virtualCopyID {
            let matches = record.virtualCopies.filter { $0.id == copyID }
            guard matches.count == 1 else { throw CocoaError(.fileReadCorruptFile) }
            return matches[0].colorLabel
        }
        return record.colorLabel
    }

    func validateCommit(for item: PhotoItem) throws {
        guard stillMatches(item) else {
            throw CocoaError(.fileReadUnknown, userInfo: [
                NSLocalizedDescriptionKey: L10n.tr("照片已变化，请刷新后重试。")
            ])
        }
    }

    func stillMatches(_ item: PhotoItem) -> Bool {
        if let expectedLabel, (try? persistedLabel(for: item)) != expectedLabel { return false }
        guard item.url == url, item.virtualCopyID == virtualCopyID,
              PhotoSourceStamp.capture(url) == stamp else { return false }
        if let virtualCopyID {
            guard let record = try? SidecarStore.read(for: url),
                  record.virtualCopies.filter({ $0.id == virtualCopyID }).count == 1 else { return false }
        }
        return true
    }
}

struct ProofingMapEntry: Codable, Equatable, Sendable {
    let id: String
    let itemID: UUID
    let filePath: String
    let fileName: String
    /// 虚拟副本的持久身份。旧映射没有此字段时保持 nil。
    let virtualCopyID: UUID?

    /// Local map only. Old maps decode with nil and require manual verification.
    let sourceSHA256: Data?

    init(id: String, itemID: UUID, filePath: String, fileName: String, virtualCopyID: UUID? = nil,
         sourceSHA256: Data? = nil) {
        self.id = id
        self.itemID = itemID
        self.filePath = filePath
        self.fileName = fileName
        self.virtualCopyID = virtualCopyID
        self.sourceSHA256 = sourceSHA256
    }
}

struct ProofingGalleryMap: Codable, Equatable, Sendable {
    let galleryID: String
    let createdAt: Date
    let title: String
    let entries: [ProofingMapEntry]
}

struct ProofingExportResult: Equatable, Sendable {
    let galleryID: String
    let galleryDirectory: URL
    let indexHTMLURL: URL
    let thumbsDirectory: URL
    let mapFileURL: URL?
    let exportedCount: Int
    let records: [ProofingPhotoRecord]
}

struct ProofingClientSelection: Equatable, Sendable {
    let id: String
    let picked: Bool
    let rating: Int
    let note: String
    let filename: String
    /// Logical CSV record, including the header. A multiline note is one record.
    var recordNumber = 0
    var rowLabel: String { filename.isEmpty ? id : "\(id) (\(filename))" }
}

struct ProofingImportReport: Equatable, Sendable {
    enum Block: Equatable, Sendable { case invalidReceipt, invalidMap, cancelled }
    var matchedItemIDs: [UUID]
    var matchedCount: Int { matchedItemIDs.count }
    var unmatchedRows: [String]
    /// 有路径或同名候选，但缺少可确认身份的行。它们绝不能自动写入色标。
    var needsConfirmationRows: [String] = []
    var block: Block?
    var verified: [UUID: ProofingVerifiedItem] = [:]
    var markedCount: Int = 0
    var alreadyMarkedCount: Int = 0
    var preservedLabelCount: Int = 0
    var failedCount: Int = 0
    var warning: String? {
        switch block {
        case .invalidReceipt:
            return L10n.tr("回执缺少有效图库编号、混合了多个图库或格式不完整。请从同一选片网页重新导出 CSV。未写入任何色标。")
        case .invalidMap:
            return L10n.tr("找不到对应的本地选片映射，或映射不唯一。请在导出该图库的 Mac 上核对。未写入任何色标。")
        case .cancelled:
            return L10n.tr("已取消客户选择导入")
        case nil:
            return needsConfirmationRows.isEmpty ? nil :
                L10n.tr("待确认行未写入色标。请核对原片和副本。旧图库缺少内容校验信息时，请人工核对选择。")
        }
    }

    var summaryText: String {
        L10n.tr("匹配 \(matchedCount) 张（标绿 \(markedCount) / 原已绿标 \(alreadyMarkedCount) / 保留原色标 \(preservedLabelCount) / 失败 \(failedCount)） / 待确认 \(needsConfirmationRows.count) 行 / 未匹配 \(unmatchedRows.count) 行")
    }
}

enum ProofingExportError: LocalizedError {
    case emptySelection
    case cannotCreateDirectory(String)
    case invalidWatermark(String)

    var errorDescription: String? {
        switch self {
        case .emptySelection:
            return "没有可导出的照片"
        case .cannotCreateDirectory(let path):
            return "无法创建输出目录：\(path)"
        case .invalidWatermark(let reason):
            return reason
        }
    }
}

enum ProofingExporter {
    static var defaultMappingDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Phos/ProofingMaps", isDirectory: true)
    }

    private struct HTMLPayload: Codable {
        let galleryId: String
        let title: String
        let photographer: String
        let theme: String
        let allowStar: Bool
        let allowNote: Bool
        let showFilename: Bool
        let photos: [ProofingPhotoRecord]
    }

    private static func sanitizedFolderStem(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.newlines)
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: invalid)
            .joined(separator: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return cleaned.isEmpty ? "选片" : String(cleaned.prefix(48))
    }

    private static func uniqueGalleryDirectory(in parent: URL, title: String) -> URL {
        let stem = "\(sanitizedFolderStem(title))-选片"
        let fm = FileManager.default
        var candidate = parent.appendingPathComponent(stem, isDirectory: true)
        var suffix = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = parent.appendingPathComponent("\(stem)-\(suffix)", isDirectory: true)
            suffix += 1
        }
        return candidate
    }

    private static func resolvedParams(for item: PhotoItem) throws -> EditParams {
        try SidecarStore.resolveExportParams(for: item.url, virtualCopyID: item.virtualCopyID, cameraModel: item.cameraModel)
    }

    private static func isValidGalleryID(_ gid: String) -> Bool {
        guard gid.count >= 8, gid.count <= 32 else { return false }
        return gid.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 0x30 && scalar.value <= 0x39)
            || (scalar.value >= 0x61 && scalar.value <= 0x66)
            || (scalar.value >= 0x41 && scalar.value <= 0x46)
        }
    }

    static func export(items: [PhotoItem],
                       to parentDirectory: URL,
                       options: ProofingOptions,
                       watermarkTemplate: ExportSettings = ExportSettings(),
                       mappingDirectory: URL? = nil,
                       frozenParamsByItemID: [UUID: EditParams] = [:],
                       sourceChecks: [ExportSourceVerification] = [],
                       onProgress: (@Sendable (Double) -> Void)? = nil,
                       shouldCancel: (@Sendable () -> Bool)? = nil) throws -> ProofingExportResult {
        guard !items.isEmpty else { throw ProofingExportError.emptySelection }
        let fm = FileManager.default
        let galleryID = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12).lowercased()
        var thumbSettings = ExportSettings()
        thumbSettings.format = "jpg"
        thumbSettings.quality = min(max(options.jpegQuality, 0.4), 0.98)
        thumbSettings.maxLongEdge = max(640, min(options.thumbLongEdge, 4096))
        thumbSettings.cropAspect = "none"
        thumbSettings.limitFileSize = false
        thumbSettings.sharpenForOutput = false
        thumbSettings.preserveMetadata = false
        thumbSettings.stripGPS = true
        thumbSettings.copyrightText = ""
        thumbSettings.exportHDR = false
        if options.includeWatermark && watermarkTemplate.watermarkEnabled {
            var wmCheck = watermarkTemplate
            wmCheck.format = "jpg"
            wmCheck.quality = thumbSettings.quality
            wmCheck.maxLongEdge = thumbSettings.maxLongEdge
            wmCheck.cropAspect = "none"
            wmCheck.limitFileSize = false
            wmCheck.sharpenForOutput = false
            wmCheck.preserveMetadata = false
            wmCheck.stripGPS = true
            wmCheck.copyrightText = ""
            wmCheck.exportHDR = false
            wmCheck.customICCProfilePath = ""
            if let preflightError = ExportPreflightValidator.validate(wmCheck) {
                throw ProofingExportError.invalidWatermark(preflightError)
            }
            thumbSettings = wmCheck
        }

        let galleryDir = uniqueGalleryDirectory(in: parentDirectory, title: options.title)
        let thumbsDir = galleryDir.appendingPathComponent("thumbs", isDirectory: true)
        do {
            try fm.createDirectory(at: thumbsDir, withIntermediateDirectories: true)
        } catch {
            throw ProofingExportError.cannotCreateDirectory(thumbsDir.path)
        }

        var cleanupPartial = true
        defer {
            if cleanupPartial {
                try? fm.removeItem(at: galleryDir)
            }
        }

        var records: [ProofingPhotoRecord] = []
        var mapEntries: [ProofingMapEntry] = []
        var sourceCache = ProofingDigestCache()
        for source in sourceChecks {
            if shouldCancel?() == true { throw CancellationError() }
            try source.verifyContent(using: &sourceCache, cancelled: shouldCancel)
        }
        let total = max(items.count, 1)

        let session = SequentialExportContext()
        for (index, item) in items.enumerated() {
            if shouldCancel?() == true { throw CancellationError() }
            try autoreleasepool {
                defer { MetalEngine.shared.clearTexturePool() }
                let seq = String(format: "%03d", index + 1)
                let relFile = "thumbs/\(seq).jpg"
                let outURL = thumbsDir.appendingPathComponent("\(seq).jpg")

                guard let stamp = PhotoSourceStamp.capture(item.url) else { throw CocoaError(.fileReadUnknown) }
                let digest = try sourceCache.digest(for: item.url, stamp: stamp, shouldCancel: shouldCancel)
                let params = try (frozenParamsByItemID[item.id] ?? resolvedParams(for: item))
                let sceneLin = params.colorScience == .sceneOpenDRT
                let useCamSpace: Bool = {
                    guard params.rawDecoderMode == .libRaw && LibRawEngine.shared.isAvailable else { return false }
                    let resolvedID = DCPProfileEngine.resolveProfileID(requestedName: params.cameraProfileName, cameraModel: item.cameraModel) ?? params.cameraProfileName
                    return DCPProfileEngine.loadProfile(id: resolvedID)?.hasCameraMatrix == true
                }()
                guard let decoded = Engine.decode(
                    item.url,
                    rawEmbeddedLensCorrection: params.rawEmbeddedLensCorrection,
                    rawDecoderMode: params.rawDecoderMode,
                    libRawHighlightMode: params.libRawHighlightMode,
                    useCameraSpace: useCamSpace,
                    sceneLinear: sceneLin,
                    neutralTone: params.lrCompatibleTone,
                    shouldCancel: shouldCancel
                ) else {
                    if shouldCancel?() == true { throw CancellationError() }
                    throw Engine.ExportError.writeFailed("无法解码：\(item.url.lastPathComponent)")
                }
                if shouldCancel?() == true { throw CancellationError() }

                let rendered = Engine.render(
                    decoded, params,
                    forExport: true,
                    targetPeakNits: 100.0,
                    useStageCache: false,
                    exportMaxLongEdge: thumbSettings.maxLongEdge,
                    exportCropAspect: "none",
                    exportPreferHalfFloat: true,
                    exportContext: session.context, shouldCancel: shouldCancel
                )
                if shouldCancel?() == true { throw CancellationError() }

                try Engine.write(rendered, to: outURL, settings: thumbSettings, sourceURL: nil, exportContext: session.context, shouldCancel: shouldCancel)

                var pw = 0
                var ph = 0
                if let src = CGImageSourceCreateWithURL(outURL as CFURL, nil),
                   let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
                    pw = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
                    ph = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
                }
                records.append(ProofingPhotoRecord(
                    id: seq,
                    file: relFile,
                    name: options.showFilename ? item.url.lastPathComponent : nil,
                    w: pw,
                    h: ph
                ))
                guard PhotoSourceStamp.capture(item.url) == stamp else {
                    throw Engine.ExportError.writeFailed(L10n.tr("生成选片网页时原片发生变化，请重新导出。"))
                }
                mapEntries.append(ProofingMapEntry(
                    id: seq,
                    itemID: item.id,
                    filePath: item.url.standardizedFileURL.path,
                    fileName: item.url.lastPathComponent,
                    virtualCopyID: item.virtualCopyID,
                    sourceSHA256: digest
                ))
            }
            onProgress?(Double(index + 1) / Double(total))
        }

        if shouldCancel?() == true { throw CancellationError() }

        let payload = HTMLPayload(
            galleryId: galleryID,
            title: options.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "选片" : options.title,
            photographer: options.photographer,
            theme: ["auto", "light", "dark"].contains(options.theme) ? options.theme : "auto",
            allowStar: options.allowStar,
            allowNote: options.allowNote,
            showFilename: options.showFilename,
            photos: records
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let rawJSON = String(decoding: try encoder.encode(payload), as: UTF8.self)
        let safeJSON = rawJSON
            .replacingOccurrences(of: "</", with: "<\\/")
            .replacingOccurrences(of: "<", with: "\\u003c")
            .replacingOccurrences(of: ">", with: "\\u003e")
            .replacingOccurrences(of: "&", with: "\\u0026")
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
        let html = buildHTMLDocument(title: payload.title, inlineJSON: safeJSON)
        try ExportSourceVerification.verify(sourceChecks, cancelled: shouldCancel)
        let indexURL = galleryDir.appendingPathComponent("index.html")
        try Data(html.utf8).write(to: indexURL, options: .atomic)

        let mapDir = mappingDirectory ?? defaultMappingDirectory
        try fm.createDirectory(at: mapDir, withIntermediateDirectories: true)
        let mapURL = mapDir.appendingPathComponent("\(galleryID).json")
        let galleryMap = ProofingGalleryMap(
            galleryID: galleryID,
            createdAt: Date(),
            title: payload.title,
            entries: mapEntries
        )
        let mapEncoder = JSONEncoder()
        mapEncoder.dateEncodingStrategy = .iso8601
        try mapEncoder.encode(galleryMap).write(to: mapURL, options: .atomic)

        cleanupPartial = false
        return ProofingExportResult(
            galleryID: galleryID,
            galleryDirectory: galleryDir,
            indexHTMLURL: indexURL,
            thumbsDirectory: thumbsDir,
            mapFileURL: mapURL,
            exportedCount: records.count,
            records: records
        )
    }

    private static func escapeHTML(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
         .replacingOccurrences(of: "<", with: "&lt;")
         .replacingOccurrences(of: ">", with: "&gt;")
         .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func buildHTMLDocument(title: String, inlineJSON: String) -> String {
        let escapedTitle = escapeHTML(title)
        return """
        <!doctype html>
        <html lang="zh-CN">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <title>\(escapedTitle)</title>
        <style>
        :root{color-scheme:light dark;--bg:#f5f5f7;--card:#fff;--fg:#1d1d1f;--muted:#6e6e73;--line:#d2d2d7;--acc:#c89545;--pick:#d9304f}
        body[data-theme="light"]{color-scheme:light;--bg:#f5f5f7;--card:#fff;--fg:#1d1d1f;--muted:#6e6e73;--line:#d2d2d7}
        body[data-theme="dark"]{color-scheme:dark;--bg:#111113;--card:#1c1c1f;--fg:#f2f2f5;--muted:#98989f;--line:#323236}
        @media (prefers-color-scheme:dark){body[data-theme="auto"]{--bg:#111113;--card:#1c1c1f;--fg:#f2f2f5;--muted:#98989f;--line:#323236}}
        *{box-sizing:border-box}
        body{margin:0;font-family:-apple-system,BlinkMacSystemFont,"PingFang SC",sans-serif;background:var(--bg);color:var(--fg)}
        header{position:sticky;top:0;z-index:10;background:var(--card);border-bottom:1px solid var(--line);padding:12px 18px;display:flex;flex-wrap:wrap;gap:10px;align-items:center;justify-content:space-between}
        .title-wrap h1{margin:0;font-size:18px}.title-wrap small{color:var(--muted)}
        .bar{display:flex;flex-wrap:wrap;gap:8px;align-items:center}
        button{border:1px solid var(--line);background:var(--card);color:var(--fg);padding:6px 12px;border-radius:8px;cursor:pointer;font-size:13px}
        button.active{border-color:var(--acc);background:var(--acc);color:#fff}
        .hint{padding:8px 18px;font-size:12px;color:var(--muted);border-bottom:1px solid var(--line)}
        main{padding:16px 18px 80px;display:grid;grid-template-columns:repeat(auto-fill,minmax(240px,1fr));gap:14px}
        .card{background:var(--card);border:1px solid var(--line);border-radius:10px;overflow:hidden;display:flex;flex-direction:column}
        .card.picked{border-color:var(--pick);box-shadow:0 0 0 1px var(--pick)}
        .thumb{width:100%;aspect-ratio:4/3;object-fit:cover;display:block;cursor:zoom-in;background:#000}
        .meta{padding:10px;display:flex;flex-direction:column;gap:8px}
        .row{display:flex;align-items:center;justify-content:space-between;gap:8px}
        .id{font-weight:600;font-variant-numeric:tabular-nums}
        .fname{font-size:11px;color:var(--muted);overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
        .stars{display:flex;gap:2px}
        .star{border:none;background:none;padding:0 2px;font-size:16px;color:var(--muted);line-height:1}
        .star.on{color:var(--acc)}
        .heart{border:none;background:none;font-size:18px;padding:0 4px;color:var(--muted)}
        .heart.on{color:var(--pick)}
        .note{width:100%;border:1px solid var(--line);border-radius:6px;padding:5px 7px;background:transparent;color:var(--fg);font-size:12px}
        footer{position:fixed;bottom:0;left:0;right:0;background:var(--card);border-top:1px solid var(--line);padding:10px 18px;display:flex;flex-wrap:wrap;gap:10px;align-items:center;justify-content:space-between}
        .modal{position:fixed;inset:0;background:rgba(0,0,0,.92);display:none;align-items:center;justify-content:center;flex-direction:column;z-index:30;padding:16px}
        .modal.open{display:flex}
        .modal img{max-width:92vw;max-height:76vh;object-fit:contain}
        .modal-bar{margin-top:12px;display:flex;gap:12px;align-items:center;color:#fff;flex-wrap:wrap;justify-content:center}
        .modal-bar button{background:#222;border-color:#444;color:#fff}
        </style>
        </head>
        <body data-theme="auto">
        <header>
          <div class="title-wrap"><h1 id="gTitle"></h1><small id="gSub"></small></div>
          <div class="bar">
            <button id="fAll" class="active">全部</button>
            <button id="fPick">已选</button>
            <button id="fStar">已打星</button>
          </div>
        </header>
        <div class="hint">请在电脑浏览器（Safari / Chrome）中打开以获得最佳体验并导出 CSV；微信内置浏览器可能限制下载，可改用「复制清单」。</div>
        <main id="grid"></main>
        <footer>
          <div id="summary">已选 0 张</div>
          <div class="bar">
            <button id="btnCopy">复制清单</button>
            <button id="btnCSV" class="active">导出我的选择</button>
          </div>
        </footer>
        <div class="modal" id="modal">
          <img id="mImg" alt="">
          <div class="modal-bar">
            <button id="mPrev">←</button>
            <span id="mLabel"></span>
            <button id="mHeart" class="heart">♥</button>
            <span id="mStars" class="stars"></span>
            <button id="mNext">→</button>
            <button id="mClose">✕</button>
          </div>
        </div>
        <script>
        window.PHOS_DATA = \(inlineJSON);
        (function(){
          const D = window.PHOS_DATA;
          document.body.dataset.theme = D.theme || 'auto';
          document.getElementById('gTitle').textContent = D.title || '选片';
          document.getElementById('gSub').textContent = (D.photographer ? D.photographer + ' · ' : '') + D.photos.length + ' 张照片';
          const KEY = 'phos_proofing_' + D.galleryId;
          let state = {};
          try { state = JSON.parse(localStorage.getItem(KEY) || '{}') || {}; } catch(e) { state = {}; }
          let filter = 'all';
          let activeIdx = -1;
          function getRec(id){ return state[id] || (state[id] = {picked:false, rating:0, note:''}); }
          function save(){ try { localStorage.setItem(KEY, JSON.stringify(state)); } catch(e){} updateSummary(); }
          function visible(){
            return D.photos.map((p,i)=>({p,i})).filter(({p})=>{
              const r = getRec(p.id);
              if (filter === 'pick') return !!r.picked;
              if (filter === 'star') return (r.rating||0) > 0;
              return true;
            });
          }
          function updateSummary(){
            const chosen = D.photos.filter(p=>{ const r = getRec(p.id); return r.picked || r.rating > 0; }).length;
            document.getElementById('summary').textContent = '已选 ' + chosen + ' / ' + D.photos.length + ' 张';
          }
          function render(){
            const g = document.getElementById('grid');
            g.innerHTML = '';
            visible().forEach(({p,i})=>{
              const r = getRec(p.id);
              const card = document.createElement('div');
              card.className = 'card' + (r.picked ? ' picked' : '');
              const img = document.createElement('img');
              img.className = 'thumb'; img.loading = 'lazy'; img.src = p.file; img.alt = p.id;
              img.onclick = ()=>openModal(i);
              card.appendChild(img);
              const meta = document.createElement('div'); meta.className = 'meta';
              const row = document.createElement('div'); row.className = 'row';
              const idSpan = document.createElement('span'); idSpan.className = 'id'; idSpan.textContent = p.id;
              row.appendChild(idSpan);
              const heart = document.createElement('button');
              heart.className = 'heart' + (r.picked ? ' on' : ''); heart.textContent = r.picked ? '♥' : '♡';
              heart.onclick = ()=>{ r.picked = !r.picked; save(); render(); };
              row.appendChild(heart);
              meta.appendChild(row);
              if (D.showFilename && p.name){
                const fn = document.createElement('div'); fn.className = 'fname'; fn.textContent = p.name; meta.appendChild(fn);
              }
              if (D.allowStar){
                const stars = document.createElement('div'); stars.className = 'stars';
                for (let s=1; s<=5; s++){
                  const b = document.createElement('button');
                  b.className = 'star' + (s <= (r.rating||0) ? ' on' : '');
                  b.textContent = s <= (r.rating||0) ? '★' : '☆';
                  b.onclick = ()=>{ r.rating = (r.rating === s ? 0 : s); save(); render(); };
                  stars.appendChild(b);
                }
                meta.appendChild(stars);
              }
              if (D.allowNote){
                const inp = document.createElement('input');
                inp.className = 'note'; inp.placeholder = '备注…'; inp.value = r.note || '';
                inp.oninput = ()=>{ r.note = inp.value; save(); };
                meta.appendChild(inp);
              }
              card.appendChild(meta);
              g.appendChild(card);
            });
            updateSummary();
          }
          function openModal(i){
            activeIdx = i; const p = D.photos[i]; if (!p) return;
            const r = getRec(p.id);
            document.getElementById('mImg').src = p.file;
            document.getElementById('mLabel').textContent = p.id + (D.showFilename && p.name ? ' · ' + p.name : '');
            const mh = document.getElementById('mHeart');
            mh.className = 'heart' + (r.picked ? ' on' : ''); mh.textContent = r.picked ? '♥' : '♡';
            mh.onclick = ()=>{ r.picked = !r.picked; save(); openModal(i); render(); };
            const ms = document.getElementById('mStars'); ms.innerHTML = '';
            if (D.allowStar){
              for (let s=1; s<=5; s++){
                const b = document.createElement('button');
                b.className = 'star' + (s <= (r.rating||0) ? ' on' : '');
                b.textContent = s <= (r.rating||0) ? '★' : '☆';
                b.onclick = ()=>{ r.rating = (r.rating === s ? 0 : s); save(); openModal(i); render(); };
                ms.appendChild(b);
              }
            }
            document.getElementById('modal').classList.add('open');
          }
          function closeModal(){ activeIdx = -1; document.getElementById('modal').classList.remove('open'); }
          function csvCell(v){
            let s = String(v == null ? '' : v);
            if (/^[=+\\-@\\t\\r]/.test(s)) s = "'" + s;
            return (s.includes(',') || s.includes('"') || s.includes('\\n') || s.includes('\\r')) ? '"' + s.replace(/"/g,'""') + '"' : s;
          }
          function exportCSV(){
            const lines = [['gallery_id','id','picked','rating','note','filename'].join(',')];
            D.photos.forEach(p=>{
              const r = getRec(p.id);
              if (r.picked || r.rating > 0 || (r.note && r.note.trim())){
                lines.push([D.galleryId, p.id, r.picked ? 1 : 0, r.rating || 0, r.note || '', p.name || ''].map(csvCell).join(','));
              }
            });
            const csv = '\\uFEFF' + lines.join('\\r\\n') + '\\r\\n';
            const blob = new Blob([csv], {type:'text/csv;charset=utf-8;'});
            const url = URL.createObjectURL(blob);
            const a = document.createElement('a'); a.href = url; a.download = (D.title || 'proofing') + '-selection.csv';
            document.body.appendChild(a); a.click(); a.remove(); setTimeout(() => URL.revokeObjectURL(url), 1000);
          }
          function copyList(){
            const list = D.photos.map(p=>{
              const r = getRec(p.id);
              if (!r.picked && !r.rating && !(r.note && r.note.trim())) return null;
              let t = p.id;
              if (r.picked) t += ' ♥';
              if (r.rating > 0) t += ' ★' + r.rating;
              if (r.note && r.note.trim()) t += ' ' + r.note.trim();
              return t;
            }).filter(Boolean).join('\\n') || '（暂无选择）';
            if (navigator.clipboard && navigator.clipboard.writeText) {
              navigator.clipboard.writeText(list).catch(() => window.prompt('复制以下清单：', list));
            } else {
              window.prompt('复制以下清单：', list);
            }
          }
          document.getElementById('fAll').onclick = ()=>{ filter='all'; setTab('fAll'); render(); };
          document.getElementById('fPick').onclick = ()=>{ filter='pick'; setTab('fPick'); render(); };
          document.getElementById('fStar').onclick = ()=>{ filter='star'; setTab('fStar'); render(); };
          function setTab(id){ ['fAll','fPick','fStar'].forEach(k=>document.getElementById(k).classList.toggle('active', k===id)); }
          document.getElementById('btnCSV').onclick = exportCSV;
          document.getElementById('btnCopy').onclick = copyList;
          document.getElementById('mClose').onclick = closeModal;
          document.getElementById('mPrev').onclick = ()=>{ if (activeIdx > 0) openModal(activeIdx - 1); };
          document.getElementById('mNext').onclick = ()=>{ if (activeIdx < D.photos.length - 1) openModal(activeIdx + 1); };
          document.addEventListener('keydown', e=>{
            if (activeIdx < 0) return;
            if (e.key === 'Escape') closeModal();
            else if (e.key === 'ArrowLeft' && activeIdx > 0) openModal(activeIdx - 1);
            else if (e.key === 'ArrowRight' && activeIdx < D.photos.length - 1) openModal(activeIdx + 1);
          });
          render();
        })();
        </script>
        </body>
        </html>
        """
    }

    private static func sanitizeCSVFormula(_ value: String) -> String {
        guard let first = value.first else { return value }
        if first == "=" || first == "+" || first == "-" || first == "@" || first == "\t" || first == "\r" {
            return "'" + value
        }
        return value
    }

    private static func csvEscape(_ value: String, neutralizeFormula: Bool = false) -> String {
        let prepared = neutralizeFormula ? sanitizeCSVFormula(value) : value
        if prepared.contains(",") || prepared.contains("\"") || prepared.contains("\n") || prepared.contains("\r") {
            return "\"" + prepared.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return prepared
    }

    static func buildClientCSV(galleryID: String, selections: [ProofingClientSelection]) -> Data {
        var lines: [String] = ["gallery_id,id,picked,rating,note,filename"]
        for row in selections {
            let cols = [
                csvEscape(galleryID),
                csvEscape(row.id),
                csvEscape(row.picked ? "1" : "0"),
                csvEscape(String(min(max(row.rating, 0), 5))),
                csvEscape(row.note, neutralizeFormula: true),
                csvEscape(row.filename, neutralizeFormula: true)
            ]
            lines.append(cols.joined(separator: ","))
        }
        var bytes: [UInt8] = [0xEF, 0xBB, 0xBF]
        bytes.append(contentsOf: (lines.joined(separator: "\r\n") + "\r\n").utf8)
        return Data(bytes)
    }

    /// 单遍 RFC-4180 CSV 解析器，按 UnicodeScalar 遍历以正确处理 CRLF（避免 Swift 将 `\r\n` 合并为单 Character）。
    private static func parseCSVRecords(_ text: String) -> [[String]] {
        var records: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        var fieldHadContent = false
        let scalars = Array(text.unicodeScalars)
        var i = 0
        while i < scalars.count {
            let sc = scalars[i]
            if inQuotes {
                if sc == "\"" {
                    if i + 1 < scalars.count && scalars[i + 1] == "\"" {
                        field.append("\"")
                        i += 1
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.unicodeScalars.append(sc)
                }
            } else {
                if sc == "\"" {
                    inQuotes = true
                    fieldHadContent = true
                } else if sc == "," {
                    row.append(field)
                    field = ""
                    fieldHadContent = true
                } else if sc == "\r" {
                    if i + 1 < scalars.count && scalars[i + 1] == "\n" { i += 1 }
                    row.append(field)
                    if fieldHadContent || row.count > 1 || !field.trimmingCharacters(in: .whitespaces).isEmpty {
                        records.append(row)
                    }
                    row = []
                    field = ""
                    fieldHadContent = false
                } else if sc == "\n" {
                    row.append(field)
                    if fieldHadContent || row.count > 1 || !field.trimmingCharacters(in: .whitespaces).isEmpty {
                        records.append(row)
                    }
                    row = []
                    field = ""
                    fieldHadContent = false
                } else {
                    field.unicodeScalars.append(sc)
                    if !CharacterSet.whitespaces.contains(sc) { fieldHadContent = true }
                }
            }
            i += 1
        }
        guard !inQuotes else { return [] }
        if fieldHadContent || !row.isEmpty || !field.trimmingCharacters(in: .whitespaces).isEmpty {
            row.append(field)
            records.append(row)
        }
        return records
    }

    static func parseClientCSV(_ data: Data) -> (galleryID: String?, rows: [ProofingClientSelection]) {
        var raw = data
        if raw.count >= 3 && raw[0] == 0xEF && raw[1] == 0xBB && raw[2] == 0xBF {
            raw = raw.subdata(in: 3..<raw.count)
        }
        guard let text = String(data: raw, encoding: .utf8) else { return (nil, []) }
        let allRecords = parseCSVRecords(text)
        guard !allRecords.isEmpty else { return (nil, []) }

        let knownHeaders: Set<String> = ["gallery_id", "id", "picked", "rating", "note", "filename"]
        let firstNormalized = allRecords[0].map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        let isHeader = firstNormalized.contains("id") && firstNormalized.filter { knownHeaders.contains($0) }.count >= 2
        let headerMap: [String: Int]? = isHeader
            ? Dictionary(firstNormalized.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
            : nil
        let dataRecords = isHeader ? Array(allRecords.dropFirst()) : allRecords

        func parsePicked(_ raw: String) -> Bool {
            ["1", "true", "yes", "y", "picked"].contains(raw.trimmingCharacters(in: .whitespaces).lowercased())
        }
        func stripFormulaGuard(_ s: String) -> String {
            if s.count >= 2, s.first == "'" {
                let next = s[s.index(after: s.startIndex)]
                if next == "=" || next == "+" || next == "-" || next == "@" || next == "\t" || next == "\r" {
                    return String(s.dropFirst())
                }
            }
            return s
        }

        var galleryID: String?
        // A missing, malformed or conflicting ID invalidates the entire receipt.
        // This is deliberately independent of picked/rating and explicit maps.
        var valid = !dataRecords.isEmpty
        if isHeader {
            let known = firstNormalized.filter { knownHeaders.contains($0) }
            valid = valid && known.contains("gallery_id") && Set(known).count == known.count
        }
        func observeGallery(_ gid: String) {
            guard isValidGalleryID(gid), galleryID == nil || galleryID == gid else {
                valid = false
                return
            }
            galleryID = gid
        }
        var rows: [ProofingClientSelection] = []
        for (offset, cols) in dataRecords.enumerated() {
            let recordNumber = offset + (isHeader ? 2 : 1)
            guard cols.count >= 3 else { valid = false; continue }
            if let hm = headerMap {
                func col(_ key: String) -> String {
                    guard let idx = hm[key], cols.indices.contains(idx) else { return "" }
                    return cols[idx]
                }
                let gid = col("gallery_id").trimmingCharacters(in: .whitespaces)
                observeGallery(gid)
                let id = col("id").trimmingCharacters(in: .whitespaces)
                let picked = parsePicked(col("picked"))
                let rating = Int(col("rating").trimmingCharacters(in: .whitespaces)) ?? 0
                let note = stripFormulaGuard(col("note"))
                let filename = stripFormulaGuard(col("filename").trimmingCharacters(in: .whitespaces))
                rows.append(ProofingClientSelection(id: id, picked: picked, rating: rating, note: note, filename: filename, recordNumber: recordNumber))
            } else if cols.count >= 6 {
                let gid = cols[0].trimmingCharacters(in: .whitespaces)
                observeGallery(gid)
                let id = cols[1].trimmingCharacters(in: .whitespaces)
                let picked = parsePicked(cols[2])
                let rating = Int(cols[3].trimmingCharacters(in: .whitespaces)) ?? 0
                let note = stripFormulaGuard(cols[4])
                let filename = stripFormulaGuard(cols[5].trimmingCharacters(in: .whitespaces))
                rows.append(ProofingClientSelection(id: id, picked: picked, rating: rating, note: note, filename: filename, recordNumber: recordNumber))
            } else if cols.count == 5, isValidGalleryID(cols[0].trimmingCharacters(in: .whitespaces)) {
                // Excel/Numbers 可能裁掉尾空 filename 列
                let gid = cols[0].trimmingCharacters(in: .whitespaces)
                observeGallery(gid)
                let id = cols[1].trimmingCharacters(in: .whitespaces)
                let picked = parsePicked(cols[2])
                let rating = Int(cols[3].trimmingCharacters(in: .whitespaces)) ?? 0
                let note = stripFormulaGuard(cols[4])
                rows.append(ProofingClientSelection(id: id, picked: picked, rating: rating, note: note, filename: "", recordNumber: recordNumber))
            } else {
                valid = false
                let id = cols[0].trimmingCharacters(in: .whitespaces)
                let picked = parsePicked(cols[1])
                let rating = Int(cols[2].trimmingCharacters(in: .whitespaces)) ?? 0
                let note = cols.count > 3 ? stripFormulaGuard(cols[3]) : ""
                let filename = cols.count > 4 ? stripFormulaGuard(cols[4].trimmingCharacters(in: .whitespaces)) : ""
                rows.append(ProofingClientSelection(id: id, picked: picked, rating: rating, note: note, filename: filename, recordNumber: recordNumber))
            }
        }
        return (valid ? galleryID : nil, rows)
    }

    static func matchClientCSV(_ data: Data,
                               items: [PhotoItem],
                               mappingDirectory: URL? = nil,
                               explicitMap: ProofingGalleryMap? = nil,
                               shouldCancel: (@Sendable () -> Bool)? = nil) -> ProofingImportReport {
        let parsed = parseClientCSV(data)
        let selected = parsed.rows.filter { $0.picked || $0.rating > 0 }
        func blocked(_ reason: ProofingImportReport.Block) -> ProofingImportReport {
            ProofingImportReport(matchedItemIDs: [], unmatchedRows: [],
                                 needsConfirmationRows: selected.map(\.rowLabel), block: reason)
        }
        // Validate the entire receipt before considering any selected row, including
        // rows with zero stars. A sequence number only has meaning inside its gallery.
        guard let gid = parsed.galleryID else { return blocked(.invalidReceipt) }
        let gallery: ProofingGalleryMap
        if let explicitMap {
            gallery = explicitMap
        } else {
            let dir = (mappingDirectory ?? defaultMappingDirectory).standardizedFileURL
            let mapURL = dir.appendingPathComponent("\(gid).json")
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            guard let bytes = try? Data(contentsOf: mapURL),
                  let map = try? decoder.decode(ProofingGalleryMap.self, from: bytes) else {
                return blocked(.invalidMap)
            }
            gallery = map
        }
        guard gallery.galleryID == gid else { return blocked(.invalidMap) }
        var mapBySeq: [String: ProofingMapEntry] = [:]
        for entry in gallery.entries {
            guard !entry.id.isEmpty, mapBySeq.updateValue(entry, forKey: entry.id) == nil else {
                return blocked(.invalidMap)
            }
        }

        let byID = Dictionary(grouping: items.indices) { items[$0].id }
        let copies = Dictionary(grouping: items.indices.filter { items[$0].virtualCopyID != nil }) {
            items[$0].virtualCopyID
        }
        var report = ProofingImportReport(matchedItemIDs: [], unmatchedRows: [])
        var cache = ProofingDigestCache()
        for row in selected {
            if shouldCancel?() == true || Task.isCancelled { return blocked(.cancelled) }
            guard let entry = mapBySeq[row.id] else {
                report.unmatchedRows.append(row.rowLabel)
                continue
            }
            // A moved virtual copy must still be unique and reference the original
            // bytes. Never fall back to its master, a basename or the current order.
            var candidates = byID[entry.itemID] ?? []
            if candidates.isEmpty, let copyID = entry.virtualCopyID {
                candidates = copies[copyID] ?? []
            }
            guard let expected = entry.sourceSHA256, expected.count == SHA256.Digest.byteCount,
                  row.filename.isEmpty || row.filename == entry.fileName,
                  candidates.count == 1, let index = candidates.first else {
                report.needsConfirmationRows.append(row.rowLabel)
                continue
            }
            let item = items[index]
            guard item.virtualCopyID == entry.virtualCopyID, byID[item.id]?.count == 1,
                  let stamp = PhotoSourceStamp.capture(item.url),
                  let digest = try? cache.digest(for: item.url, stamp: stamp, shouldCancel: shouldCancel),
                  digest == expected else {
                report.needsConfirmationRows.append(row.rowLabel)
                continue
            }
            if report.verified[item.id] == nil {
                report.matchedItemIDs.append(item.id)
                let delivery = ClientExportProof(
                    galleryID: gid, sequence: row.id, recordNumber: row.recordNumber, itemID: item.id,
                    sourceURL: item.url, virtualCopyID: item.virtualCopyID, stamp: stamp,
                    sourceSHA256: expected, relativePath: item.url.lastPathComponent
                )
                report.verified[item.id] = ProofingVerifiedItem(url: item.url, virtualCopyID: item.virtualCopyID,
                                                               stamp: stamp, row: row.rowLabel, delivery: delivery)
            }
        }
        if shouldCancel?() == true || Task.isCancelled { return blocked(.cancelled) }
        return report
    }
}
