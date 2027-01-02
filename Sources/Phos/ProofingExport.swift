import Foundation
import CryptoKit
import CoreImage
import CoreGraphics
import ImageIO

enum ProofingDeliveryMode: String, Codable, Equatable, CaseIterable, Sendable {
    case local
    case lan
    case cloud
}

struct ProofingOnlineConfig: Codable, Equatable, Sendable {
    var mode: ProofingDeliveryMode = .local
    var apiBase: String = ""
    var clientSecret: String = ""
    var passcodeRequired: Bool = false
    var allowDownloadOriginal: Bool = false
    var enableServiceWorker: Bool = false

    init(
        mode: ProofingDeliveryMode = .local,
        apiBase: String = "",
        clientSecret: String = "",
        passcodeRequired: Bool = false,
        allowDownloadOriginal: Bool = false,
        enableServiceWorker: Bool = false
    ) {
        self.mode = mode
        self.apiBase = apiBase
        self.clientSecret = clientSecret
        self.passcodeRequired = passcodeRequired
        self.allowDownloadOriginal = allowDownloadOriginal
        self.enableServiceWorker = enableServiceWorker
    }
}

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

typealias ProofingDigestCache = PhotoDigestCache

struct ProofingVerifiedItem: Equatable, Sendable {
    let url: URL
    let virtualCopyID: UUID?
    let stamp: PhotoSourceStamp
    let row: String

    // A second window can label an image after matching but before the
    // sidecar transaction. Compare the persisted value inside the write lock.
    var expectedLabel: ColorLabel? = nil
    var expectedSidecar: PhotoSourceStamp? = nil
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
        if let expectedSidecar, PhotoSourceStamp.capture(SidecarStore.existingURL(for: url)) != expectedSidecar { return false }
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
    /// The recipe used to produce the sent JPEG, independent of labels.
    let sentEditDigest: Data?

    init(id: String, itemID: UUID, filePath: String, fileName: String, virtualCopyID: UUID? = nil,
         sourceSHA256: Data? = nil, sentEditDigest: Data? = nil) {
        self.id = id
        self.itemID = itemID
        self.filePath = filePath
        self.fileName = fileName
        self.virtualCopyID = virtualCopyID
        self.sourceSHA256 = sourceSHA256
        self.sentEditDigest = sentEditDigest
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

struct ProofingClientSelection: Codable, Hashable, Sendable {
    let id: String
    let picked: Bool
    let rating: Int
    let note: String
    let filename: String
    /// Logical CSV record, including the header. A multiline note is one record.
    var clientName: String? = nil
    var recordNumber = 0
    var issue: ReceiptRowIssue?
    var hasNote: Bool { !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var rowLabel: String { filename.isEmpty ? id : "\(id) (\(filename))" }
}

struct ClientFeedbackItem: Identifiable, Equatable, Sendable {
    enum MatchStatus: String, Equatable, Sendable {
        case matched
        case noteOnly
        case needsConfirmation
        case unmatched
    }

    let id: String
    let photoItemID: UUID?
    let fileName: String
    let picked: Bool
    let rating: Int
    let note: String
    let clientName: String
    let matchStatus: MatchStatus

    var hasNote: Bool {
        !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var isSelected: Bool {
        picked
    }
}

struct ClientFeedbackReview: Equatable, Sendable {
    let galleryID: String
    let title: String
    let sourceLabel: String
    let importedAt: Date
    let items: [ClientFeedbackItem]
    let summaryText: String

    var pickedCount: Int { items.filter(\.picked).count }
    var ratedCount: Int { items.filter { $0.rating > 0 }.count }
    var notedCount: Int { items.filter(\.hasNote).count }
    var matchedCount: Int { items.filter { $0.matchStatus == .matched }.count }

    func formattedNotesText() -> String {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm"
        var lines: [String] = [
            "\(title) · \(sourceLabel) · \(df.string(from: importedAt))",
            L10n.tr("共 \(items.count) 条 · 红心 \(pickedCount) · 打星 \(ratedCount) · 备注 \(notedCount)")
        ]
        if !summaryText.isEmpty {
            lines.append(summaryText)
        }
        lines.append("")
        for item in items {
            var parts: [String] = [item.id]
            if !item.fileName.isEmpty { parts[0] += " · \(item.fileName)" }
            if item.picked { parts.append("♥") }
            if item.rating > 0 { parts.append("★\(item.rating)") }
            let trimmedNote = item.note.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedNote.isEmpty {
                parts.append(L10n.tr("备注：") + trimmedNote)
            }
            if !item.clientName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                parts.append("(\(item.clientName.trimmingCharacters(in: .whitespacesAndNewlines)))")
            }
            lines.append(parts.joined(separator: "  "))
        }
        return lines.joined(separator: "\n")
    }
}

struct ProofingImportReport: Equatable, Sendable {
    enum Block: Equatable, Sendable { case invalidReceipt, invalidMap, historyUnavailable, cancelled }
    var matchedItemIDs: [UUID]
    var matchedCount: Int { matchedItemIDs.count }
    var unmatchedRows: [String]
    /// 有路径或同名候选，但缺少可确认身份的行。它们绝不能自动写入色标。
    var needsConfirmationRows: [String] = []
    var block: Block?
    var receipt: ClientReceipt?
    /// Feedback-only rows have a verified photo, but no delivery or label rights.
    var feedback: [String: ProofingVerifiedItem] = [:]
    var sentEdits: [String: Data] = [:]
    var currentEdits: [String: Data] = [:]
    var verified: [UUID: ProofingVerifiedItem] = [:]
    var markedCount: Int = 0
    var alreadyMarkedCount: Int = 0
    var preservedLabelCount: Int = 0
    var failedCount: Int = 0
    var warning: String? {
        switch block {
        case .invalidReceipt:
            if receipt != nil {
                return L10n.tr("回执轮次与已保存的内容冲突，或图库映射已变化。请核对图库后，从原选片网页重新导出 CSV。")
            }
            return L10n.tr("回执缺少有效图库编号、混合了多个图库或格式不完整。请从同一选片网页重新导出 CSV。未写入任何色标。")
        case .invalidMap:
            return L10n.tr("找不到对应的本地选片映射，或映射不唯一。请在导出该图库的 Mac 上核对。未写入任何色标。")
        case .historyUnavailable:
            return L10n.tr("回执记录已变化或无法保存。请重新打开文件夹核对记录，再导入回执。")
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
        let mode: String
        let apiBase: String
        let clientSecret: String
        let passcodeRequired: Bool
        let allowDownloadOriginal: Bool
        let enableServiceWorker: Bool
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

    static func resolvedParams(for item: PhotoItem) throws -> EditParams {
        try SidecarStore.resolveExportParams(for: item.url, virtualCopyID: item.virtualCopyID, cameraModel: item.cameraModel)
    }

    static func isValidGalleryID(_ gid: String) -> Bool {
        guard gid.count >= 8, gid.count <= 32 else { return false }
        return gid.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 0x30 && scalar.value <= 0x39)
            || (scalar.value >= 0x61 && scalar.value <= 0x66)
            || (scalar.value >= 0x41 && scalar.value <= 0x46)
        }
    }

    static func renderSample(item: PhotoItem, params: EditParams, edge: Int,
                             session: SequentialExportContext,
                             shouldCancel: (@Sendable () -> Bool)?) throws -> CIImage {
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
            exportMaxLongEdge: edge,
            exportCropAspect: "none",
            exportPreferHalfFloat: true,
            exportContext: session.context, shouldCancel: shouldCancel
        )
        if shouldCancel?() == true { throw CancellationError() }
        return rendered
    }

    static func export(items: [PhotoItem],
                       to parentDirectory: URL,
                       options: ProofingOptions,
                       watermarkTemplate: ExportSettings = ExportSettings(),
                       mappingDirectory: URL? = nil,
                       frozenParamsByItemID: [UUID: EditParams] = [:],
                       sourceChecks: [ExportSourceVerification] = [],
                       onlineConfig: ProofingOnlineConfig = ProofingOnlineConfig(),
                       galleryIDOverride: String? = nil,
                       onProgress: (@Sendable (Double) -> Void)? = nil,
                       shouldCancel: (@Sendable () -> Bool)? = nil) throws -> ProofingExportResult {
        guard !items.isEmpty else { throw ProofingExportError.emptySelection }
        let fm = FileManager.default
        let galleryID: String
        if let override = galleryIDOverride?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           isValidGalleryID(override) {
            galleryID = override
        } else {
            galleryID = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12).lowercased()
        }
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

        let mapDir = mappingDirectory ?? defaultMappingDirectory
        let samples = sampleDirectory(galleryID, in: mapDir)
        var createdSamples = false
        var cleanupPartial = true
        defer {
            if cleanupPartial {
                try? fm.removeItem(at: galleryDir)
                if createdSamples { try? fm.removeItem(at: samples) }
            }
        }
        try fm.createDirectory(at: samples.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: samples, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        createdSamples = true

        let includeFullSize = onlineConfig.mode == .lan && onlineConfig.allowDownloadOriginal
        let fullSizeDirectory = galleryDir.appendingPathComponent("originals", isDirectory: true)
        if includeFullSize {
            try fm.createDirectory(at: fullSizeDirectory, withIntermediateDirectories: false,
                                   attributes: [.posixPermissions: 0o700])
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
                let rendered = try renderSample(item: item, params: params, edge: thumbSettings.maxLongEdge,
                                                session: session, shouldCancel: shouldCancel)
                try Engine.write(rendered, to: outURL, settings: thumbSettings, sourceURL: nil, exportContext: session.context, shouldCancel: shouldCancel)

                // Full-size delivery uses the same frozen edit, watermark and source
                // checks as its proof. Never make a RAW, path or EXIF available.
                if includeFullSize {
                    var full = thumbSettings
                    full.maxLongEdge = 0
                    full.quality = 0.92
                    let image = try renderSample(item: item, params: params, edge: 0,
                                                session: session, shouldCancel: shouldCancel)
                    try Engine.write(image, to: fullSizeDirectory.appendingPathComponent(seq + ".jpg"),
                                     settings: full, sourceURL: nil, exportContext: session.context, shouldCancel: shouldCancel)
                }
                try storeSample(from: outURL, at: samples.appendingPathComponent(seq + ".jpg"))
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
                    sourceSHA256: digest,
                    sentEditDigest: try editDigest(params)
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
            mode: onlineConfig.mode.rawValue,
            apiBase: onlineConfig.mode == .local ? "" : "./api",
            clientSecret: onlineConfig.clientSecret,
            passcodeRequired: onlineConfig.passcodeRequired,
            allowDownloadOriginal: includeFullSize,
            enableServiceWorker: onlineConfig.enableServiceWorker,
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
        :root{color-scheme:light dark;--bg:#f5f5f7;--card:#fff;--fg:#1d1d1f;--muted:#6e6e73;--line:#d2d2d7;--acc:#c89545;--pick:#d9304f;--ok:#2f8f5b}
        body[data-theme="light"]{color-scheme:light;--bg:#f5f5f7;--card:#fff;--fg:#1d1d1f;--muted:#6e6e73;--line:#d2d2d7}
        body[data-theme="dark"]{color-scheme:dark;--bg:#111113;--card:#1c1c1f;--fg:#f2f2f5;--muted:#98989f;--line:#323236}
        @media (prefers-color-scheme:dark){body[data-theme="auto"]{--bg:#111113;--card:#1c1c1f;--fg:#f2f2f5;--muted:#98989f;--line:#323236}}
        *{box-sizing:border-box}
        body{margin:0;font-family:-apple-system,BlinkMacSystemFont,"PingFang SC",sans-serif;background:var(--bg);color:var(--fg)}
        header{position:sticky;top:0;z-index:10;background:var(--card);border-bottom:1px solid var(--line);padding:12px 18px;display:flex;flex-wrap:wrap;gap:10px;align-items:center;justify-content:space-between}
        .title-wrap h1{margin:0;font-size:18px}.title-wrap small{color:var(--muted)}
        .bar{display:flex;flex-wrap:wrap;gap:8px;align-items:center}
        button,a.dl-btn{border:1px solid var(--line);background:var(--card);color:var(--fg);padding:6px 12px;border-radius:8px;cursor:pointer;font-size:13px;text-decoration:none;display:inline-flex;align-items:center;gap:4px}
        button.active{border-color:var(--acc);background:var(--acc);color:#fff}
        button:disabled{opacity:.5;cursor:default}
        .hint{padding:8px 18px;font-size:12px;color:var(--muted);border-bottom:1px solid var(--line)}
        .sync-badge{font-size:12px;color:var(--muted);padding:2px 8px;border:1px solid var(--line);border-radius:999px}
        .sync-badge.ok{color:var(--ok);border-color:var(--ok)}
        .sync-badge.err{color:var(--pick);border-color:var(--pick)}
        main{padding:16px 18px 88px;display:grid;grid-template-columns:repeat(auto-fill,minmax(240px,1fr));gap:14px}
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
        .dl-btn{font-size:11px;padding:4px 8px;border-radius:6px}
        footer{position:fixed;bottom:0;left:0;right:0;background:var(--card);border-top:1px solid var(--line);padding:10px 18px;display:flex;flex-wrap:wrap;gap:10px;align-items:center;justify-content:space-between;z-index:12}
        .modal{position:fixed;inset:0;background:rgba(0,0,0,.92);display:none;align-items:center;justify-content:center;flex-direction:column;z-index:30;padding:16px}
        .modal.open{display:flex}
        .modal img{max-width:92vw;max-height:74vh;object-fit:contain}
        .modal-bar{margin-top:12px;display:flex;gap:12px;align-items:center;color:#fff;flex-wrap:wrap;justify-content:center}
        .modal-bar button,.modal-bar a.dl-btn{background:#222;border-color:#444;color:#fff}
        .modal-tip{margin-top:8px;color:rgba(255,255,255,.7);font-size:12px;text-align:center}
        .gate{position:fixed;inset:0;background:rgba(0,0,0,.62);display:none;align-items:center;justify-content:center;z-index:50;padding:20px}
        .gate.open{display:flex}
        .gate-card{max-width:340px;width:100%;background:var(--card);color:var(--fg);border:1px solid var(--line);border-radius:14px;padding:20px;display:flex;flex-direction:column;gap:12px}
        .gate-card h2{margin:0;font-size:16px}
        .gate-card p{margin:0;font-size:12px;color:var(--muted);line-height:1.5}
        .gate-err{color:var(--pick);font-size:12px;min-height:16px}
        </style>
        </head>
        <body data-theme="auto">
        <header>
          <div class="title-wrap"><h1 id="gTitle"></h1><small id="gSub"></small></div>
          <div class="bar">
            <span id="syncBadge" class="sync-badge" style="display:none"></span>
            <button id="fAll" class="active">全部</button>
            <button id="fPick">已选</button>
            <button id="fStar">已打星</button>
            <button id="fNote">有备注</button>
          </div>
        </header>
        <div class="hint" id="gHint">点 ♥ 才算入选。星级表示偏好，备注会一同发给摄影师。每次导出都包含本轮完整选择，全部取消也可导出。建议用 Safari / Chrome 打开。</div>
        <main id="grid"></main>
        <footer>
          <div id="summary">已选 0 张</div>
          <div class="bar">
            <button id="btnCopy">复制清单</button>
            <button id="btnSync" class="active" style="display:none">提交我的选择</button>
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
            <a id="mDL" class="dl-btn" style="display:none" download>下载成片</a>
            <button id="mNext">→</button>
            <button id="mClose">✕</button>
          </div>
          <div class="modal-tip" id="mTip"></div>
        </div>
        <div class="gate" id="passGate">
          <div class="gate-card">
            <h2>请输入访问口令</h2>
            <p>摄影师已为本相册开启访问保护，请输入口令以同步您的选片结果。</p>
            <input id="passInput" class="note" type="password" placeholder="访问口令">
            <div class="gate-err" id="passErr"></div>
            <button id="passSubmit" class="active">进入选片</button>
          </div>
        </div>
        <script>
        window.PHOS_DATA = \(inlineJSON);
        (function(){
          const D = window.PHOS_DATA;
          const MODE = D.mode || 'local';
          const ONLINE = (MODE === 'cloud' || MODE === 'lan') && !!D.apiBase && !!D.clientSecret;
          const IS_WECHAT = /MicroMessenger/i.test(navigator.userAgent || '');
          document.body.dataset.theme = D.theme || 'auto';
          document.getElementById('gTitle').textContent = D.title || '选片';
          document.getElementById('gSub').textContent = (D.photographer ? D.photographer + ' · ' : '') + D.photos.length + ' 张照片';
          const KEY = 'phos_proofing_' + D.galleryId;
          // Keep unacknowledged edits across reloads. Confirmed rows always
          // come from the gallery on reconnect, never from another tab's cache.
          const PENDING = KEY + '_pending_v2';
          const validIDs = new Set(D.photos.map(p=>p.id));
          let state = {};
          let dirtyIds = new Set();
          try {
            const stored = JSON.parse(localStorage.getItem(ONLINE ? PENDING : KEY) || '{}') || {};
            for (const [id,r] of Object.entries(stored)) {
              if (!validIDs.has(id) || !r || typeof r.picked !== 'boolean') continue;
              state[id] = {picked:r.picked,rating:Number(r.rating)||0,note:String(r.note||'')};
              if (ONLINE) dirtyIds.add(id);
            }
          } catch(e) {}
          document.getElementById('fStar').hidden = !D.allowStar;
          document.getElementById('fNote').hidden = !D.allowNote;
          let locked = false;
          let filter = 'all';
          let activeIdx = -1;
          let syncTimer = null;
          const SYNC_CHUNK = 200;
          let syncing = false, ready = !ONLINE, persisted = true;
          const badge = document.getElementById('syncBadge');
          const btnSync = document.getElementById('btnSync');
          const btnCSV = document.getElementById('btnCSV');
          const hint = document.getElementById('gHint');
          if (ONLINE) {
            badge.style.display = 'inline-flex';
            btnSync.style.display = 'inline-flex';
            btnCSV.style.display = 'none';
            hint.textContent = '点 ♥ 才算入选。星级仅表示偏好。请等到显示已同步后再关闭。' +
              (D.allowDownloadOriginal ? ' 可下载全尺寸 JPEG 成片。' : '') +
              (IS_WECHAT ? ' 下载受限时请在浏览器中打开。' : '');
          }

          function setBadge(text, cls){
            badge.textContent = text;
            badge.className = 'sync-badge' + (cls ? ' ' + cls : '');
          }
          function getRec(id){ return state[id] || (state[id] = {picked:false, rating:0, note:''}); }
          function saveLocal(){
            try {
              if (!ONLINE) localStorage.setItem(KEY, JSON.stringify(state));
              else if (dirtyIds.size) localStorage.setItem(PENDING, JSON.stringify(Object.fromEntries(
                Array.from(dirtyIds, id=>[id, getRec(id)]))));
              else localStorage.removeItem(PENDING);
              persisted=true;
            } catch(e) { persisted=false; }
            updateSummary();
          }
          function save(changedId){
            if (ONLINE && changedId) dirtyIds.add(String(changedId));
            saveLocal();
            if (ONLINE && !locked) {
              setBadge('待同步…', '');
              clearTimeout(syncTimer);
              syncTimer = setTimeout(()=>pushFeedback(false), 800);
            }
          }
          function apiHeaders(isJSON){
            const h = {'X-Phos-Client': D.clientSecret};
            if (isJSON) h['Content-Type'] = 'application/json';
            return h;
          }
          function showPassGate(msg){
            document.getElementById('passErr').textContent = msg || '';
            document.getElementById('passGate').classList.add('open');
          }
          function handleFailure(status){
            if (status === 401 || status === 403) {
              ready=false;
              setBadge('请重新验证', 'err');
              showPassGate('请输入口令再继续。');
            } else if (status === 410 || status === 404 || status === 423) {
              locked = true;
              btnSync.disabled = true;
              closeModal();
              if (status === 423) {
                setBadge('已锁定选片', 'err');
                hint.textContent = '相册已锁定，本地未提交的修改没有发出。';
                render();
              } else {
                setBadge('链接已失效', 'err');
                hint.textContent = '相册已下架或过期，请联系摄影师。';
                document.getElementById('grid').replaceChildren();
              }
            } else {
              setBadge(dirtyIds.size ? (persisted?'未同步，已暂存本机':'未保存，请勿关闭') : '未连接，请重试', 'err');
            }
          }
          async function pullFeedback(){
            if (!ONLINE || syncing || locked) return;
            syncing = true;
            setBadge('正在同步…', '');
            try {
              const resp=await fetch(D.apiBase + '/feedback?g=' + encodeURIComponent(D.galleryId),
                {headers:apiHeaders(false),cache:'no-store'});
              const data=await resp.json();
              if (!resp.ok || data.ok !== true || !Array.isArray(data.items)) {
                handleFailure(resp.status);
                return;
              }
              ready=true;
              locked=!!data.gallery?.locked;
              const remote={};
              for (const r of data.items){
                if (validIDs.has(r.id)) remote[r.id]={picked:!!r.picked,rating:Number(r.rating)||0,note:String(r.note||'')};
              }
              for (const id of dirtyIds) remote[id]=getRec(id);
              state=remote;
              render();
              if (locked){
                btnSync.disabled=true;
                hint.textContent=dirtyIds.size?'相册已锁定，本地修改未提交。':'摄影师已锁定相册，当前只可查看。';
                setBadge('已锁定选片', dirtyIds.size?'err':'ok');
              } else if (dirtyIds.size) {
                setBadge('待同步…','');
                clearTimeout(syncTimer);
                syncTimer=setTimeout(()=>pushFeedback(false),250);
              } else setBadge('已自动同步','ok');
            } catch(e){ handleFailure(0); }
            finally { syncing=false; }
          }
          async function pushFeedback(manual){
            if (!ONLINE || locked || syncing) return;
            if (!ready || (manual && !dirtyIds.size)) return pullFeedback();
            if (!dirtyIds.size) return;
            const ids=Array.from(dirtyIds);
            syncing=true;
            setBadge('同步中…', '');
            try {
              for (let start=0;start<ids.length;start+=SYNC_CHUNK){
                const items=ids.slice(start,start+SYNC_CHUNK).map(id=>({id,...getRec(id)}));
                const resp=await fetch(D.apiBase+'/feedback',{
                  method:'POST',headers:apiHeaders(true),cache:'no-store',
                  body:JSON.stringify({galleryId:D.galleryId,clientSecret:D.clientSecret,items})
                });
                const data=await resp.json();
                if (!resp.ok || data.ok!==true || data.saved!==items.length){
                  handleFailure(resp.status);
                  return;
                }
                // Retain an edit made while an older value was in flight.
                for (const sent of items){
                  const now=getRec(sent.id);
                  if (now.picked===sent.picked && now.rating===sent.rating && now.note===sent.note) dirtyIds.delete(sent.id);
                }
                saveLocal();
              }
              if (dirtyIds.size){
                setBadge('待同步…','');
                clearTimeout(syncTimer);
                syncTimer=setTimeout(()=>pushFeedback(false),250);
              } else setBadge(manual?'已提交给摄影师':'已自动同步','ok');
            } catch(e) { handleFailure(0); }
            finally { syncing=false; }
          }

          function visible(){
            return D.photos.map((p,i)=>({p,i})).filter(({p})=>{
              const r = getRec(p.id);
              if (filter === 'pick') return !!r.picked;
              if (filter === 'note') return (r.note || '').trim().length > 0;
              if (filter === 'star') return (r.rating||0) > 0;
              return true;
            });
          }
          function updateSummary(){
            const rows = D.photos.map(p=>getRec(p.id));
            const parts = ['已选 ' + rows.filter(r=>r.picked).length + ' / ' + rows.length + ' 张'];
            if (D.allowStar) parts.push('已打星 ' + rows.filter(r=>r.rating > 0).length);
            if (D.allowNote) parts.push('有备注 ' + rows.filter(r=>(r.note || '').trim()).length);
            document.getElementById('summary').textContent = parts.join(' · ');
          }
          function originalHref(id){ return 'original/' + encodeURIComponent(id); }
          function bindImgRetry(img, baseSrc){
            img.dataset.baseSrc = baseSrc;
            let tries = 0;
            if (img._retryTimer) { clearTimeout(img._retryTimer); img._retryTimer = 0; }
            img.onload = ()=>{
              if (img._retryTimer) { clearTimeout(img._retryTimer); img._retryTimer = 0; }
            };
            img.onerror = ()=>{
              if (img.dataset.baseSrc !== baseSrc) return;
              if (tries >= 3) return;
              tries += 1;
              const delay = tries * 1200;
              if (img._retryTimer) clearTimeout(img._retryTimer);
              img._retryTimer = setTimeout(()=>{
                if (img.dataset.baseSrc !== baseSrc) return;
                const sep = baseSrc.includes('?') ? '&' : '?';
                img.src = baseSrc + sep + 'r=' + tries + '_' + Date.now();
              }, delay);
            };
            img.src = baseSrc;
          }


          function render(){
            const g = document.getElementById('grid');
            g.innerHTML = '';
            visible().forEach(({p,i})=>{
              const r = getRec(p.id);
              const card = document.createElement('div');
              card.className = 'card' + (r.picked ? ' picked' : '');
              const img = document.createElement('img');
              img.className = 'thumb'; img.loading = 'lazy'; img.alt = p.id;
              bindImgRetry(img, p.file);
              img.onclick = ()=>openModal(i);
              card.appendChild(img);
              const meta = document.createElement('div'); meta.className = 'meta';
              const row = document.createElement('div'); row.className = 'row';
              const idSpan = document.createElement('span'); idSpan.className = 'id'; idSpan.textContent = p.id;
              row.appendChild(idSpan);
              const heart = document.createElement('button');
              heart.className = 'heart' + (r.picked ? ' on' : ''); heart.textContent = r.picked ? '♥' : '♡';
              heart.setAttribute('aria-label', p.id + ' 入选'); heart.setAttribute('aria-pressed', String(!!r.picked));
              heart.disabled = locked;
              heart.onclick = ()=>{ if (locked) return; r.picked = !r.picked; save(p.id); render(); };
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
                  b.setAttribute('aria-label', p.id + ' 偏好 ' + s + ' 星');
                  b.disabled = locked;
                  b.onclick = ()=>{ if (locked) return; r.rating = (r.rating === s ? 0 : s); save(p.id); render(); };
                  stars.appendChild(b);
                }
                meta.appendChild(stars);
              }
              if (D.allowNote){
                const inp = document.createElement('textarea');
                inp.rows = 2; inp.maxLength = ONLINE ? 500 : 4000; inp.setAttribute('aria-label', p.id + ' 的备注');
                inp.className = 'note'; inp.placeholder = '备注…'; inp.value = r.note || '';
                inp.disabled = locked;
                inp.oninput = ()=>{ r.note = inp.value; save(p.id); };
                meta.appendChild(inp);
              }
              if (D.allowDownloadOriginal){
                const a = document.createElement('a');
                a.className = 'dl-btn'; a.href = originalHref(p.id); a.setAttribute('download', '');
                a.textContent = '下载成片';
                meta.appendChild(a);
              }
              card.appendChild(meta);
              g.appendChild(card);
            });
            updateSummary();
          }
          function openModal(i){
            activeIdx = i; const p = D.photos[i]; if (!p) return;
            const r = getRec(p.id);
            bindImgRetry(document.getElementById('mImg'), p.file);
            document.getElementById('mLabel').textContent = p.id + (D.showFilename && p.name ? ' · ' + p.name : '');
            const mh = document.getElementById('mHeart');
            mh.className = 'heart' + (r.picked ? ' on' : ''); mh.textContent = r.picked ? '♥' : '♡';
            mh.disabled = locked;
            mh.onclick = ()=>{ if (locked) return; r.picked = !r.picked; save(p.id); openModal(i); render(); };
            const ms = document.getElementById('mStars'); ms.innerHTML = '';
            if (D.allowStar){
              for (let s=1; s<=5; s++){
                const b = document.createElement('button');
                b.className = 'star' + (s <= (r.rating||0) ? ' on' : '');
                b.textContent = s <= (r.rating||0) ? '★' : '☆';
                b.disabled = locked;
                b.onclick = ()=>{ if (locked) return; r.rating = (r.rating === s ? 0 : s); save(p.id); openModal(i); render(); };
                ms.appendChild(b);
              }
            }
            const mdl = document.getElementById('mDL');
            if (D.allowDownloadOriginal) {
              mdl.style.display = 'inline-flex';
              mdl.href = originalHref(p.id);
            } else {
              mdl.style.display = 'none';
            }
            document.getElementById('mTip').textContent = IS_WECHAT ? '微信内可长按图片直接保存' : '';
            document.getElementById('modal').classList.add('open');
          }
          function closeModal(){ activeIdx = -1; document.getElementById('modal').classList.remove('open'); }
          function csvCell(v){
            let s = String(v == null ? '' : v);
            if (s.startsWith("'") || /^[=+\\-@\\t\\r]/.test(s)) s = "'" + s;
            return (s.includes(',') || s.includes('"') || s.includes('\\n') || s.includes('\\r')) ? '"' + s.replace(/"/g,'""') + '"' : s;
          }
          function exportCSV(){
            const key = crypto.getRandomValues(new Uint8Array(16));
            const round = Array.from(key, n => n.toString(16).padStart(2, '0')).join('');
            const lines = [['gallery_id','id','picked','stars','note','filename','round_id','rule','kind'].join(',')];
            D.photos.forEach(p=>{
              const r = getRec(p.id);
              if (r.picked || r.rating > 0 || (r.note && r.note.trim())){
                lines.push([D.galleryId, p.id, r.picked ? 1 : 0, r.rating || 0, r.note || '', p.name || '', round, 'heart-v2', 'photo'].map(csvCell).join(','));
              }
            });
            if (lines.length === 1) lines.push([D.galleryId, '', 0, 0, '', '', round, 'heart-v2', 'empty'].join(','));
            const csv = '\\uFEFF' + lines.join('\\r\\n') + '\\r\\n';
            const blob = new Blob([csv], {type:'text/csv;charset=utf-8;'});
            const url = URL.createObjectURL(blob);
            const a = document.createElement('a'); a.href = url; a.download = (D.title || 'proofing') + '-selection-' + round.slice(0,8) + '.csv';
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
          document.getElementById('passSubmit').onclick = async ()=>{
            try {
              const r=await fetch('./unlock',{method:'POST',headers:{'Content-Type':'application/json'},
                body:JSON.stringify({passcode:document.getElementById('passInput').value.trim()})});
              if (r.ok) location.reload();
              else showPassGate('口令无效或相册不可用。');
            } catch(e){showPassGate('网络连接失败，请重试。');}
          };
          document.getElementById('fAll').onclick = ()=>{ filter='all'; setTab('fAll'); render(); };
          document.getElementById('fPick').onclick = ()=>{ filter='pick'; setTab('fPick'); render(); };
          document.getElementById('fStar').onclick = ()=>{ filter='star'; setTab('fStar'); render(); };
          document.getElementById('fNote').onclick = ()=>{ filter='note'; setTab('fNote'); render(); };
          function setTab(id){ ['fAll','fPick','fStar','fNote'].forEach(k=>document.getElementById(k).classList.toggle('active', k===id)); }
          document.getElementById('btnCSV').onclick = exportCSV;
          document.getElementById('btnSync').onclick = ()=>{ clearTimeout(syncTimer); pushFeedback(true); };
          document.getElementById('btnCopy').onclick = copyList;
          if (typeof ResizeObserver !== 'undefined') {
            const footer = document.querySelector('footer');
            new ResizeObserver(()=>document.querySelector('main').style.paddingBottom = (footer.offsetHeight + 18) + 'px').observe(footer);
          }
          document.getElementById('mClose').onclick = closeModal;
          document.getElementById('mPrev').onclick = ()=>{ if (activeIdx > 0) openModal(activeIdx - 1); };
          document.getElementById('mNext').onclick = ()=>{ if (activeIdx < D.photos.length - 1) openModal(activeIdx + 1); };
          document.addEventListener('keydown', e=>{
            if (activeIdx < 0) return;
            if (e.key === 'Escape') closeModal();
            else if (e.key === 'ArrowLeft' && activeIdx > 0) openModal(activeIdx - 1);
            else if (e.key === 'ArrowRight' && activeIdx < D.photos.length - 1) openModal(activeIdx + 1);
          });
          if (D.enableServiceWorker && window.isSecureContext && 'serviceWorker' in navigator) {
            navigator.serviceWorker.register('/sw.js').catch(()=>{});
          }
          render();
          if (ONLINE) {
            window.addEventListener('online',()=>dirtyIds.size?pushFeedback(false):pullFeedback());
            window.addEventListener('pageshow',e=>{if(e.persisted)location.reload();});
            window.addEventListener('beforeunload',e=>{
              if (dirtyIds.size && !locked){ e.preventDefault();e.returnValue=''; }
            });
            pullFeedback();
          }
        })();
        </script>
        </body>
        </html>
        """
    }

    private static func sanitizeCSVFormula(_ value: String) -> String {
        guard let first = value.first else { return value }
        if first == "'" || first == "=" || first == "+" || first == "-" || first == "@" || first == "\t" || first == "\r" {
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
        var closedQuote = false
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
                        closedQuote = true
                    }
                } else {
                    field.unicodeScalars.append(sc)
                }
            } else {
                if closedQuote && sc != "," && sc != "\r" && sc != "\n" { return [] }
                closedQuote = false
                if sc == "\"" {
                    guard field.isEmpty else { return [] }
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
        let parsed = parseReceipt(data)
        return (parsed.galleryID, parsed.rows)
    }

    private static func parseReceipt(_ data: Data)
        -> (galleryID: String?, round: String?, rows: [ProofingClientSelection]) {
        let bytes = data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data[...]
        guard let text = String(data: bytes, encoding: .utf8) else { return (nil, nil, []) }
        let records = parseCSVRecords(text)
        guard let first = records.first else { return (nil, nil, []) }
        let legacy = ["gallery_id", "id", "picked", "rating", "note", "filename"]
        let versioned = Set(["stars", "round_id", "rule", "kind"])
        let names = first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        let header = names.contains("id") || names.contains("gallery_id")
        let modern = header && !versioned.isDisjoint(with: names)
        let source = records.dropFirst(header ? 1 : 0)
        var valid = !source.isEmpty
        if header {
            let required: Set<String> = ["gallery_id", "id", "picked"]
            valid = valid && required.isSubset(of: names) && Set(names).count == names.count
            if modern {
                valid = valid && versioned.union(["note", "filename"]).isSubset(of: names)
                    && !names.contains("rating")
            }
        }
        func unguard(_ string: String) -> String {
            guard string.first == "'", let next = string.dropFirst().first,
                  "'=+-@\t\r".contains(next) else { return string }
            return String(string.dropFirst())
        }
        let keys = header ? names : legacy
        let positions = Dictionary(keys.enumerated().map { ($0.element, $0.offset) },
                                   uniquingKeysWith: { a, _ in a })
        var gallery: String?
        var round: String?
        var rows: [ProofingClientSelection] = []
        for (offset, cols) in source.enumerated() {
            let record = offset + (header ? 2 : 1)
            let missingGallery = !header && (cols.count < 5 || (cols.count == 5 &&
                !isValidGalleryID(cols[0].trimmingCharacters(in: .whitespaces))))
            func value(_ key: String) -> String {
                guard let i = positions[key] else { return "" }
                let index = i - (missingGallery ? 1 : 0)
                return cols.indices.contains(index) ? cols[index] : ""
            }
            func trimmed(_ key: String) -> String { value(key).trimmingCharacters(in: .whitespaces) }
            let gid = trimmed("gallery_id")
            if !isValidGalleryID(gid) || (gallery != nil && gallery != gid) { valid = false }
            gallery = gid
            let id = trimmed("id")
            let pick = trimmed("picked").lowercased()
            let rating = trimmed(modern ? "stars" : "rating")
            let note = unguard(value("note"))
            let filename = unguard(value("filename"))
            if modern {
                let key = trimmed("round_id")
                guard key.count == 32, isValidGalleryID(key), round == nil || key == round,
                      trimmed("rule") == "heart-v2", cols.count == keys.count else {
                    valid = false
                    continue
                }
                round = key
                if trimmed("kind") == "empty" {
                    guard source.count == 1, id.isEmpty, pick == "0", rating == "0",
                          note.isEmpty, filename.isEmpty else { valid = false; continue }
                    continue
                }
                if trimmed("kind") != "photo" { valid = false; continue }
            } else if cols.count < 3 || (!header && cols.count > legacy.count) {
                valid = false
            }
            let yes = ["1","true","yes","y","picked"].contains(pick)
            let no = ["0","false","no","n","unpicked"].contains(pick)
            var issue: ReceiptRowIssue?
            if !validSequence(id) { issue = .invalidID }
            else if !yes && !no { issue = .invalidPick }
            else if positions[modern ? "stars" : "rating"] != nil && !["0","1","2","3","4","5"].contains(rating) {
                issue = .invalidRating
            } else if header && cols.count != keys.count { issue = .incomplete }
            rows.append(ProofingClientSelection(id: id, picked: yes, rating: Int(rating) ?? 0,
                note: note, filename: filename, recordNumber: record, issue: issue))
        }
        return (valid ? gallery : nil, round, rows)
    }

    static func matchClientCSV(_ data: Data,
                               items: [PhotoItem],
                               mappingDirectory: URL? = nil,
                               explicitMap: ProofingGalleryMap? = nil,
                               shouldCancel: (@Sendable () -> Bool)? = nil) -> ProofingImportReport {
        let parsed = parseReceipt(data)
        guard let gid = parsed.galleryID else {
            let selected = parsed.rows.filter { $0.picked || (parsed.round == nil && $0.rating > 0) }
            return ProofingImportReport(matchedItemIDs: [], unmatchedRows: [],
                needsConfirmationRows: selected.map(\.rowLabel), block: .invalidReceipt)
        }
        let rows = uniqueFeedback(parsed.rows, legacy: parsed.round == nil)
        return matchReceipt(galleryID: gid, roundID: parsed.round, rows: rows, items: items,
                            mappingDirectory: mappingDirectory, explicitMap: explicitMap, shouldCancel: shouldCancel)
    }

    /// Online galleries send the complete current feedback, including withdrawals.
    /// A stable round key makes repeated pulls idempotent across launches.
    static func matchClientSelections(galleryID: String, selections: [ProofingClientSelection],
                                      items: [PhotoItem], mappingDirectory: URL? = nil,
                                      explicitMap: ProofingGalleryMap? = nil,
                                      shouldCancel: (@Sendable () -> Bool)? = nil) -> ProofingImportReport {
        guard isValidGalleryID(galleryID), selections.count <= 20_000,
              selections.allSatisfy({ validSequence($0.id) && (0...5).contains($0.rating) &&
                                      $0.issue == nil && $0.note.utf8.count <= 2_000 && ($0.clientName?.utf8.count ?? 0) <= 512 }),
              Set(selections.map(\.id)).count == selections.count else {
            return ProofingImportReport(matchedItemIDs: [], unmatchedRows: [], block: .invalidReceipt)
        }
        var rows = selections.sorted { $0.id < $1.id }
        for i in rows.indices { rows[i].recordNumber = i + 1 }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let bytes = try? encoder.encode(rows) else {
            return ProofingImportReport(matchedItemIDs: [], unmatchedRows: [], block: .invalidReceipt)
        }
        let round = SHA256.hash(data: bytes).prefix(16).map { String(format: "%02x", $0) }.joined()
        return matchReceipt(galleryID: galleryID, roundID: round, rows: rows, items: items,
                            mappingDirectory: mappingDirectory, explicitMap: explicitMap, shouldCancel: shouldCancel)
    }

    static func matchReceipt(galleryID gid: String, roundID: String?, rows: [ProofingClientSelection],
                             items: [PhotoItem], mappingDirectory: URL?, explicitMap: ProofingGalleryMap? = nil,
                             expectedMapDigest: Data? = nil,
                             shouldCancel: (@Sendable () -> Bool)? = nil) -> ProofingImportReport {
        func blocked(_ reason: ProofingImportReport.Block) -> ProofingImportReport {
            let selected = rows.filter { $0.picked || (roundID == nil && $0.rating > 0) }
            return ProofingImportReport(matchedItemIDs: [], unmatchedRows: [],
                                        needsConfirmationRows: selected.map(\.rowLabel), block: reason)
        }
        guard isValidGalleryID(gid) else { return blocked(.invalidReceipt) }
        let gallery: ProofingGalleryMap
        let mapDigest: Data
        if let explicitMap {
            gallery = explicitMap
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            guard let bytes = try? encoder.encode(gallery) else { return blocked(.invalidMap) }
            mapDigest = Data(SHA256.hash(data: bytes))
        } else {
            let dir = (mappingDirectory ?? defaultMappingDirectory).standardizedFileURL
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            guard let bytes = try? Data(contentsOf: dir.appendingPathComponent("\(gid).json")),
                  let map = try? decoder.decode(ProofingGalleryMap.self, from: bytes) else {
                return blocked(.invalidMap)
            }
            mapDigest = Data(SHA256.hash(data: bytes))
            gallery = map
        }
        guard gallery.galleryID == gid, expectedMapDigest == nil || expectedMapDigest == mapDigest
        else { return blocked(.invalidMap) }
        var mapBySeq: [String: ProofingMapEntry] = [:]
        for entry in gallery.entries {
            guard validSequence(entry.id), mapBySeq.updateValue(entry, forKey: entry.id) == nil else {
                return blocked(.invalidMap)
            }
        }
        let receipt = ClientReceipt(galleryID: gid, title: gallery.title, roundID: roundID,
                                    mapDigest: mapDigest, rows: rows)
        let byID = Dictionary(grouping: items.indices) { items[$0].id }
        let copies = Dictionary(grouping: items.indices.filter { items[$0].virtualCopyID != nil }) {
            items[$0].virtualCopyID
        }
        var report = ProofingImportReport(matchedItemIDs: [], unmatchedRows: [], receipt: receipt)
        var cache = ProofingDigestCache()
        for row in rows {
            if shouldCancel?() == true || Task.isCancelled { return blocked(.cancelled) }
            if let issue = row.issue {
                report.needsConfirmationRows.append(row.rowLabel + " · " + issue.explanation)
                continue
            }
            guard receipt.selected(row) || row.rating > 0 || row.hasNote else { continue }
            guard let entry = mapBySeq[row.id] else {
                report.unmatchedRows.append(row.rowLabel)
                continue
            }
            report.sentEdits[row.id] = entry.sentEditDigest
            // Moved copies must be unique and still refer to the original bytes.
            var candidates = byID[entry.itemID] ?? []
            if candidates.isEmpty, let copyID = entry.virtualCopyID { candidates = copies[copyID] ?? [] }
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
            let delivery = ClientExportProof(
                galleryID: gid, sequence: row.id, recordNumber: row.recordNumber, itemID: item.id,
                sourceURL: item.url, virtualCopyID: item.virtualCopyID, stamp: stamp,
                sourceSHA256: expected, relativePath: item.url.lastPathComponent
            )
            let proof = ProofingVerifiedItem(url: item.url, virtualCopyID: item.virtualCopyID,
                                             stamp: stamp, row: row.rowLabel, delivery: delivery)
            guard proof.stillMatches(item) else {
                report.needsConfirmationRows.append(row.rowLabel)
                continue
            }
            report.feedback[row.id] = proof
            if entry.sentEditDigest != nil {
                report.currentEdits[row.id] = try? editDigest(resolvedParams(for: item))
            }
            if receipt.selected(row), report.verified[item.id] == nil {
                report.matchedItemIDs.append(item.id)
                report.verified[item.id] = proof
            }
        }
        if shouldCancel?() == true || Task.isCancelled { return blocked(.cancelled) }
        return report
    }

}
