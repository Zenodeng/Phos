import Foundation
import AppKit
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers

struct ContactSheetOptions: Codable, Equatable, Sendable {
    var paper: String = "A4"           // A4 / A3 / Letter
    var landscape: Bool = true
    var columns: Int = 4
    var rows: Int = 5
    var marginMM: Double = 10
    var gutterMM: Double = 3
    var showIndex: Bool = true
    var showFilename: Bool = true
    var showRating: Bool = true
    var showExif: Bool = true
    var sort: String = "filename"      // filename / captureTime / rating
    var minRating: Int = 0
    var title: String = ""
    var darkBackground: Bool = false

    init() {}

    init(paper: String = "A4",
         landscape: Bool = true,
         columns: Int = 4,
         rows: Int = 5,
         marginMM: Double = 10,
         gutterMM: Double = 3,
         showIndex: Bool = true,
         showFilename: Bool = true,
         showRating: Bool = true,
         showExif: Bool = true,
         sort: String = "filename",
         minRating: Int = 0,
         title: String = "",
         darkBackground: Bool = false) {
        self.paper = paper
        self.landscape = landscape
        self.columns = columns
        self.rows = rows
        self.marginMM = marginMM
        self.gutterMM = gutterMM
        self.showIndex = showIndex
        self.showFilename = showFilename
        self.showRating = showRating
        self.showExif = showExif
        self.sort = sort
        self.minRating = minRating
        self.title = title
        self.darkBackground = darkBackground
    }

    enum CodingKeys: String, CodingKey {
        case paper, landscape, columns, rows, marginMM, gutterMM
        case showIndex, showFilename, showRating, showExif
        case sort, minRating, title, darkBackground
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ContactSheetOptions()
        paper = try c.decodeIfPresent(String.self, forKey: .paper) ?? d.paper
        landscape = try c.decodeIfPresent(Bool.self, forKey: .landscape) ?? d.landscape
        columns = try c.decodeIfPresent(Int.self, forKey: .columns) ?? d.columns
        rows = try c.decodeIfPresent(Int.self, forKey: .rows) ?? d.rows
        marginMM = try c.decodeIfPresent(Double.self, forKey: .marginMM) ?? d.marginMM
        gutterMM = try c.decodeIfPresent(Double.self, forKey: .gutterMM) ?? d.gutterMM
        showIndex = try c.decodeIfPresent(Bool.self, forKey: .showIndex) ?? d.showIndex
        showFilename = try c.decodeIfPresent(Bool.self, forKey: .showFilename) ?? d.showFilename
        showRating = try c.decodeIfPresent(Bool.self, forKey: .showRating) ?? d.showRating
        showExif = try c.decodeIfPresent(Bool.self, forKey: .showExif) ?? d.showExif
        sort = try c.decodeIfPresent(String.self, forKey: .sort) ?? d.sort
        minRating = try c.decodeIfPresent(Int.self, forKey: .minRating) ?? d.minRating
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? d.title
        darkBackground = try c.decodeIfPresent(Bool.self, forKey: .darkBackground) ?? d.darkBackground
    }
}

struct ContactSheetResult: Equatable, Sendable {
    let outputURL: URL
    let pageCount: Int
    let photoCount: Int
    let mediaBox: CGRect
}

enum ContactSheetError: LocalizedError {
    case emptySelection
    case cannotCreateContext(String)
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .emptySelection:
            return "没有符合条件的照片可生成联系表"
        case .cannotCreateContext(let msg):
            return "无法创建 PDF 上下文：\(msg)"
        case .writeFailed(let msg):
            return "无法写入联系表文件：\(msg)"
        }
    }
}

enum ContactSheetRenderer {
    static let mmToPt: CGFloat = 72.0 / 25.4

    static func mediaBox(paper: String, landscape: Bool) -> CGRect {
        let base: (w: CGFloat, h: CGFloat)
        switch paper.uppercased() {
        case "A3":
            base = (841.89, 1190.55)
        case "LETTER":
            base = (612.0, 792.0)
        default:
            base = (595.28, 841.89)
        }
        return landscape
            ? CGRect(x: 0, y: 0, width: base.h, height: base.w)
            : CGRect(x: 0, y: 0, width: base.w, height: base.h)
    }

    static func filterAndSort(_ items: [PhotoItem], options: ContactSheetOptions) -> [PhotoItem] {
        let filtered = items.filter { $0.rating >= max(0, options.minRating) }
        switch options.sort {
        case "captureTime":
            return filtered.sorted { a, b in
                let da = a.captureDate ?? .distantPast
                let db = b.captureDate ?? .distantPast
                if da != db { return da < db }
                return a.url.lastPathComponent.localizedStandardCompare(b.url.lastPathComponent) == .orderedAscending
            }
        case "rating":
            return filtered.sorted { a, b in
                if a.rating != b.rating { return a.rating > b.rating }
                return a.url.lastPathComponent.localizedStandardCompare(b.url.lastPathComponent) == .orderedAscending
            }
        default:
            return filtered.sorted {
                $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending
            }
        }
    }

    private static func formatShutter(_ sec: Double) -> String {
        guard sec.isFinite && sec > 0 else { return "" }
        if sec >= 0.5 {
            return String(format: "%.1fs", sec)
        }
        let denom = max(1, Int((1.0 / sec).rounded()))
        return "1/\(denom)s"
    }

    static func exifSummary(for item: PhotoItem) -> String {
        var focal = item.focalLength
        var aperture = item.aperture
        var iso = item.iso
        var shutter: Double? = nil

        if let src = CGImageSourceCreateWithURL(item.url as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            if focal == nil {
                focal = (exif[kCGImagePropertyExifFocalLength] as? NSNumber)?.doubleValue
            }
            if aperture == nil {
                aperture = (exif[kCGImagePropertyExifFNumber] as? NSNumber)?.doubleValue
            }
            if iso == nil, let arr = exif[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber], let first = arr.first {
                iso = first.intValue
            }
            if let exp = (exif[kCGImagePropertyExifExposureTime] as? NSNumber)?.doubleValue {
                shutter = exp
            }
        }

        var parts: [String] = []
        if let focal, focal > 0 { parts.append("\(Int(focal.rounded()))mm") }
        if let aperture, aperture > 0 { parts.append(String(format: "f/%.1f", aperture)) }
        if let shutter, shutter > 0 { parts.append(formatShutter(shutter)) }
        if let iso, iso > 0 { parts.append("ISO \(iso)") }
        return parts.joined(separator: " · ")
    }

    static func loadThumbnail(for url: URL, maxPixelSize: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let clamped = min(1600, max(256, maxPixelSize))
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: clamped,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    private static func makeFont(size: CGFloat) -> CTFont {
        let preferred = CTFontCreateWithName("PingFangSC-Regular" as CFString, size, nil)
        let psName = CTFontCopyPostScriptName(preferred) as String
        if psName.contains("PingFang") {
            return preferred
        }
        return NSFont.systemFont(ofSize: size) as CTFont
    }

    private static func middleTruncate(_ text: String, maxChars: Int) -> String {
        guard text.count > maxChars, maxChars >= 8 else { return text }
        let headCount = (maxChars - 1) / 2
        let tailCount = maxChars - 1 - headCount
        return "\(text.prefix(headCount))…\(text.suffix(tailCount))"
    }

    private static func drawLine(_ text: String,
                                 at origin: CGPoint,
                                 font: CTFont,
                                 color: CGColor,
                                 maxWidth: CGFloat,
                                 align: String = "left",
                                 in ctx: CGContext) {
        guard !text.isEmpty else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
        ]
        let attrStr = NSAttributedString(string: text, attributes: attrs)
        var line = CTLineCreateWithAttributedString(attrStr)
        var lineWidth = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        if lineWidth > maxWidth && maxWidth > 20 {
            let ell = NSAttributedString(string: "…", attributes: attrs)
            let token = CTLineCreateWithAttributedString(ell)
            if let truncated = CTLineCreateTruncatedLine(line, Double(maxWidth), .middle, token) {
                line = truncated
                lineWidth = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            }
        }
        var x = origin.x
        if align == "center" {
            x = origin.x + (maxWidth - lineWidth) * 0.5
        } else if align == "right" {
            x = origin.x + (maxWidth - lineWidth)
        }
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: x, y: origin.y)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    private static func drawPage(in ctx: CGContext,
                                 pageRect: CGRect,
                                 pageItems: [(index: Int, item: PhotoItem)],
                                 pageNumber: Int,
                                 totalPages: Int,
                                 options: ContactSheetOptions) {
        let bgColor = options.darkBackground
            ? CGColor(srgbRed: 0.08, green: 0.08, blue: 0.09, alpha: 1.0)
            : CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
        let cardBgColor = options.darkBackground
            ? CGColor(srgbRed: 0.13, green: 0.13, blue: 0.15, alpha: 1.0)
            : CGColor(srgbRed: 0.96, green: 0.96, blue: 0.97, alpha: 1.0)
        let primaryText = options.darkBackground
            ? CGColor(srgbRed: 0.95, green: 0.95, blue: 0.96, alpha: 1.0)
            : CGColor(srgbRed: 0.12, green: 0.12, blue: 0.14, alpha: 1.0)
        let secondaryText = options.darkBackground
            ? CGColor(srgbRed: 0.68, green: 0.68, blue: 0.72, alpha: 1.0)
            : CGColor(srgbRed: 0.42, green: 0.42, blue: 0.46, alpha: 1.0)
        let starColor = CGColor(srgbRed: 0.78, green: 0.56, blue: 0.22, alpha: 1.0)

        ctx.setFillColor(bgColor)
        ctx.fill(pageRect)

        let margin = CGFloat(max(2.0, options.marginMM)) * mmToPt
        let gutter = CGFloat(max(1.0, options.gutterMM)) * mmToPt
        let cols = max(1, min(8, options.columns))
        let rows = max(1, min(10, options.rows))
        let trimmedTitle = options.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let headerH: CGFloat = trimmedTitle.isEmpty ? 0 : 24
        let footerH: CGFloat = 18

        let contentRect = CGRect(
            x: margin,
            y: margin + footerH,
            width: max(60, pageRect.width - margin * 2),
            height: max(60, pageRect.height - margin * 2 - headerH - footerH)
        )

        if !trimmedTitle.isEmpty {
            let titleFont = makeFont(size: 13)
            drawLine(trimmedTitle,
                     at: CGPoint(x: margin, y: pageRect.height - margin - 14),
                     font: titleFont,
                     color: primaryText,
                     maxWidth: contentRect.width,
                     align: "left",
                     in: ctx)
        }

        let cellW = (contentRect.width - gutter * CGFloat(cols - 1)) / CGFloat(cols)
        let cellH = (contentRect.height - gutter * CGFloat(rows - 1)) / CGFloat(rows)
        let labelLineCount =
            ((options.showIndex || options.showFilename) ? 1 : 0) +
            (options.showRating ? 1 : 0) +
            (options.showExif ? 1 : 0)
        let captionH = CGFloat(labelLineCount) * 10.5 + (labelLineCount > 0 ? 4 : 0)

        let titleLineFont = makeFont(size: 7.5)
        let metaLineFont = makeFont(size: 6.5)

        for (slot, entry) in pageItems.enumerated() {
            let r = slot / cols
            let c = slot % cols
            if r >= rows { break }
            let cellX = contentRect.minX + CGFloat(c) * (cellW + gutter)
            let cellY = contentRect.maxY - CGFloat(r + 1) * cellH - CGFloat(r) * gutter
            let cellRect = CGRect(x: cellX, y: cellY, width: cellW, height: cellH)

            let imageBox = CGRect(
                x: cellRect.minX,
                y: cellRect.minY + captionH,
                width: cellRect.width,
                height: max(16, cellRect.height - captionH)
            )
            ctx.setFillColor(cardBgColor)
            ctx.fill(imageBox)

            let thumbPx = min(1600, max(320, Int(max(imageBox.width, imageBox.height) * 2.5)))
            if let cg = loadThumbnail(for: entry.item.url, maxPixelSize: thumbPx) {
                let iw = CGFloat(cg.width)
                let ih = CGFloat(cg.height)
                if iw > 0 && ih > 0 {
                    let scale = min(imageBox.width / iw, imageBox.height / ih)
                    let dw = iw * scale
                    let dh = ih * scale
                    let drawRect = CGRect(
                        x: imageBox.minX + (imageBox.width - dw) * 0.5,
                        y: imageBox.minY + (imageBox.height - dh) * 0.5,
                        width: dw,
                        height: dh
                    )
                    ctx.draw(cg, in: drawRect)
                }
            }

            var cursorY = imageBox.minY - 9.5
            if options.showIndex || options.showFilename {
                let seq = String(format: "%03d", entry.index + 1)
                let name = middleTruncate(entry.item.url.lastPathComponent, maxChars: 24)
                let line: String
                if options.showIndex && options.showFilename {
                    line = "\(seq)  \(name)"
                } else if options.showIndex {
                    line = seq
                } else {
                    line = name
                }
                drawLine(line, at: CGPoint(x: cellRect.minX + 1, y: cursorY),
                         font: titleLineFont, color: primaryText,
                         maxWidth: cellRect.width - 2, align: "left", in: ctx)
                cursorY -= 10.5
            }
            if options.showRating {
                let clamped = min(max(entry.item.rating, 0), 5)
                let stars = String(repeating: "★", count: clamped) + String(repeating: "☆", count: 5 - clamped)
                drawLine(stars, at: CGPoint(x: cellRect.minX + 1, y: cursorY),
                         font: metaLineFont, color: clamped > 0 ? starColor : secondaryText,
                         maxWidth: cellRect.width - 2, align: "left", in: ctx)
                cursorY -= 10.0
            }
            if options.showExif {
                let summary = exifSummary(for: entry.item)
                if !summary.isEmpty {
                    drawLine(summary, at: CGPoint(x: cellRect.minX + 1, y: cursorY),
                             font: metaLineFont, color: secondaryText,
                             maxWidth: cellRect.width - 2, align: "left", in: ctx)
                }
            }
        }

        let footerText: String
        if trimmedTitle.isEmpty {
            footerText = "第 \(pageNumber)/\(totalPages) 页"
        } else {
            footerText = "\(trimmedTitle) · 第 \(pageNumber)/\(totalPages) 页"
        }
        drawLine(footerText,
                 at: CGPoint(x: margin, y: margin + 2),
                 font: makeFont(size: 8),
                 color: secondaryText,
                 maxWidth: contentRect.width,
                 align: "center",
                 in: ctx)
    }

    static func renderPDF(items: [PhotoItem],
                          to outputURL: URL,
                          options: ContactSheetOptions,
                          onProgress: (@Sendable (Double) -> Void)? = nil,
                          shouldCancel: (@Sendable () -> Bool)? = nil) throws -> ContactSheetResult {
        let prepared = filterAndSort(items, options: options)
        guard !prepared.isEmpty else { throw ContactSheetError.emptySelection }
        let cols = max(1, min(8, options.columns))
        let rows = max(1, min(10, options.rows))
        let perPage = max(1, cols * rows)
        let totalPages = Int(ceil(Double(prepared.count) / Double(perPage)))
        var box = mediaBox(paper: options.paper, landscape: options.landscape)

        guard let consumer = CGDataConsumer(url: outputURL as CFURL),
              let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else {
            throw ContactSheetError.cannotCreateContext(outputURL.path)
        }

        var cleanupPartial = true
        defer {
            if cleanupPartial {
                ctx.closePDF()
                try? FileManager.default.removeItem(at: outputURL)
            }
        }

        for pageIdx in 0..<totalPages {
            if shouldCancel?() == true { throw CancellationError() }
            try autoreleasepool {
                let start = pageIdx * perPage
                let end = min(start + perPage, prepared.count)
                let slice = (start..<end).map { (index: $0, item: prepared[$0]) }
                ctx.beginPDFPage(nil)
                drawPage(in: ctx, pageRect: box, pageItems: slice,
                         pageNumber: pageIdx + 1, totalPages: totalPages, options: options)
                ctx.endPDFPage()
            }
            onProgress?(Double(pageIdx + 1) / Double(totalPages))
        }

        ctx.closePDF()
        cleanupPartial = false
        return ContactSheetResult(outputURL: outputURL, pageCount: totalPages, photoCount: prepared.count, mediaBox: box)
    }

    static func renderFirstPagePreviewJPEG(items: [PhotoItem],
                                           to outputURL: URL,
                                           options: ContactSheetOptions) throws -> URL {
        let prepared = filterAndSort(items, options: options)
        guard !prepared.isEmpty else { throw ContactSheetError.emptySelection }
        let cols = max(1, min(8, options.columns))
        let rows = max(1, min(10, options.rows))
        let perPage = max(1, cols * rows)
        let totalPages = Int(ceil(Double(prepared.count) / Double(perPage)))
        let box = mediaBox(paper: options.paper, landscape: options.landscape)
        let scale: CGFloat = 150.0 / 72.0
        let pw = max(1, Int((box.width * scale).rounded()))
        let ph = max(1, Int((box.height * scale).rounded()))
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

        guard let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: pw * 4,
                                  space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw ContactSheetError.cannotCreateContext("JPEG preview bitmap")
        }
        ctx.scaleBy(x: scale, y: scale)
        let slice = (0..<min(perPage, prepared.count)).map { (index: $0, item: prepared[$0]) }
        drawPage(in: ctx, pageRect: box, pageItems: slice, pageNumber: 1, totalPages: totalPages, options: options)

        guard let cg = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(outputURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw ContactSheetError.writeFailed(outputURL.path)
        }
        CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.90] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw ContactSheetError.writeFailed(outputURL.path)
        }
        return outputURL
    }
}
