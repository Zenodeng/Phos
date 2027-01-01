import Foundation
import CoreImage
import CoreGraphics
import CoreText
import ImageIO

// MARK: - 相机 EXIF 留白相框 / 胶片边框模型

enum PhotoFrameStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case whiteGallery
    case exifBar
    case polaroid
    case filmSprocket
    case blurredMatte

    var id: String { rawValue }

    var label: String {
        switch self {
        case .whiteGallery: return "画廊纯留白"
        case .exifBar: return "底部 EXIF 参数栏"
        case .polaroid: return "拍立得相纸"
        case .filmSprocket: return "35mm 胶片齿孔"
        case .blurredMatte: return "氛围模糊衬底"
        }
    }

    var shortLabel: String {
        switch self {
        case .whiteGallery: return "纯留白"
        case .exifBar: return "参数栏"
        case .polaroid: return "拍立得"
        case .filmSprocket: return "胶片齿孔"
        case .blurredMatte: return "模糊衬底"
        }
    }
}

enum PhotoFrameTheme: String, Codable, CaseIterable, Identifiable, Sendable {
    case light
    case dark
    case auto

    var id: String { rawValue }

    var label: String {
        switch self {
        case .light: return "浅色相纸"
        case .dark: return "暗房深色"
        case .auto: return "跟随画面"
        }
    }
}

struct PhotoFrameSettings: Codable, Equatable, Sendable {
    var enabled: Bool = false
    var limitFinishedSize = false
    var style: PhotoFrameStyle = .exifBar
    var theme: PhotoFrameTheme = .light
    var borderScale: Double = 0.06
    var showCameraModel: Bool = true
    var showLens: Bool = true
    var showExposureSettings: Bool = true
    var showDate: Bool = false
    var customSignature: String = ""

    init() {}

    enum CodingKeys: String, CodingKey {
        case enabled, style, theme, borderScale, limitFinishedSize
        case showCameraModel, showLens, showExposureSettings, showDate
        case customSignature
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PhotoFrameSettings()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        limitFinishedSize = try c.decodeIfPresent(Bool.self, forKey: .limitFinishedSize) ?? false
        style = try c.decodeIfPresent(PhotoFrameStyle.self, forKey: .style) ?? d.style
        theme = try c.decodeIfPresent(PhotoFrameTheme.self, forKey: .theme) ?? d.theme
        borderScale = try c.decodeIfPresent(Double.self, forKey: .borderScale) ?? d.borderScale
        showCameraModel = try c.decodeIfPresent(Bool.self, forKey: .showCameraModel) ?? d.showCameraModel
        showLens = try c.decodeIfPresent(Bool.self, forKey: .showLens) ?? d.showLens
        showExposureSettings = try c.decodeIfPresent(Bool.self, forKey: .showExposureSettings) ?? d.showExposureSettings
        showDate = try c.decodeIfPresent(Bool.self, forKey: .showDate) ?? d.showDate
        customSignature = try c.decodeIfPresent(String.self, forKey: .customSignature) ?? d.customSignature
    }

    var hasAnyTextOption: Bool {
        showCameraModel || showLens || showExposureSettings || showDate
            || !customSignature.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

struct PhotoFrameMetadata: Equatable, Sendable {
    var cameraMake: String = ""
    var cameraModel: String = ""
    var lensModel: String = ""
    var focalLengthMM: Double? = nil
    var aperture: Double? = nil
    var shutterSeconds: Double? = nil
    var iso: Int? = nil
    var captureDateText: String = ""

    static let sample = PhotoFrameMetadata(
        cameraMake: "SONY",
        cameraModel: "ILCE-7M4",
        lensModel: "FE 35mm F1.4 GM",
        focalLengthMM: 35,
        aperture: 1.4,
        shutterSeconds: 1.0 / 1000.0,
        iso: 100,
        captureDateText: "2026.12.27"
    )

    var displayCamera: String {
        let rawMake = Self.cleanBrand(cameraMake)
        let rawModel = cameraModel.trimmingCharacters(in: .whitespacesAndNewlines)
        if rawModel.isEmpty { return rawMake }
        if rawMake.isEmpty { return rawModel }
        let lowerModel = rawModel.lowercased()
        let lowerMake = rawMake.lowercased()
        if lowerModel.hasPrefix(lowerMake) || lowerModel.contains(lowerMake) {
            return rawModel
        }
        return "\(rawMake) \(rawModel)"
    }

    var exposureLine: String {
        var parts: [String] = []
        if let f = focalLengthMM { parts.append(Self.formatFocalLength(f)) }
        if let a = aperture { parts.append(Self.formatAperture(a)) }
        if let s = shutterSeconds { parts.append(Self.formatShutter(s)) }
        if let iso, iso > 0 {
            parts.append("ISO \(iso)")
        }
        return parts.filter { !$0.isEmpty }.joined(separator: "  ")
    }

    static func cleanBrand(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let upper = trimmed.uppercased()
        if upper.contains("NIKON") { return "NIKON" }
        if upper.contains("LEICA") { return "LEICA" }
        if upper.contains("HASSELBLAD") { return "HASSELBLAD" }
        if upper.contains("FUJIFILM") { return "FUJIFILM" }
        if upper.contains("OLYMPUS") { return "OLYMPUS" }
        if upper.contains("OM DIGITAL") { return "OM SYSTEM" }
        if upper.contains("PANASONIC") { return "LUMIX" }
        if upper.contains("RICOH") { return "RICOH" }
        if upper.contains("CANON") { return "Canon" }
        if upper.contains("SONY") { return "SONY" }
        if upper.contains("APPLE") { return "Apple" }
        if upper.contains("SIGMA") { return "SIGMA" }
        if upper.contains("PENTAX") { return "PENTAX" }
        return trimmed
            .replacingOccurrences(of: " CORPORATION", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: " CO., LTD.", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: " INC.", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: " CAMERA AG", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func formatFocalLength(_ mm: Double) -> String {
        guard mm.isFinite, mm > 0, mm < Double(Int.max) else { return "" }
        let rounded = mm.rounded()
        if abs(mm - rounded) < 0.05 {
            return "\(Int(rounded))mm"
        }
        return String(format: "%.1fmm", mm)
    }

    static func formatAperture(_ fNumber: Double) -> String {
        guard fNumber.isFinite, fNumber > 0, fNumber < Double(Int.max) else { return "" }
        let rounded = fNumber.rounded()
        if abs(fNumber - rounded) < 0.05 {
            return "f/\(Int(rounded))"
        }
        return String(format: "f/%.1f", fNumber)
    }

    static func formatShutter(_ sec: Double) -> String {
        guard sec.isFinite, sec > 0, sec < Double(Int.max) else { return "" }
        if sec >= 0.5 {
            if abs(sec - sec.rounded()) < 0.05 {
                return "\(Int(sec.rounded()))s"
            }
            return String(format: "%.1fs", sec)
        }
        let inv = (1.0 / sec).rounded()
        guard inv.isFinite, inv > 0, inv <= Double(Int.max / 2) else { return "" }
        return "1/\(max(1, Int(inv)))s"
    }

    static func formatExifDate(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 10 else { return "" }
        let prefix = String(trimmed.prefix(10))
        return prefix.replacingOccurrences(of: ":", with: ".")
            .replacingOccurrences(of: "-", with: ".")
    }

    /// 仅读取 EXIF / TIFF 基础相机信息（绝不读取或暴露 GPS 位置）
    static func extract(from sourceURL: URL?) -> PhotoFrameMetadata {
        guard let sourceURL,
              let src = CGImageSourceCreateWithURL(sourceURL as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else {
            return PhotoFrameMetadata()
        }
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        var out = PhotoFrameMetadata()
        out.cameraMake = (tiff[kCGImagePropertyTIFFMake] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        out.cameraModel = (tiff[kCGImagePropertyTIFFModel] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        out.lensModel = (exif[kCGImagePropertyExifLensModel] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        out.focalLengthMM = (exif[kCGImagePropertyExifFocalLength] as? NSNumber)?.doubleValue
            ?? (exif[kCGImagePropertyExifFocalLenIn35mmFilm] as? NSNumber)?.doubleValue
        if let f = out.focalLengthMM, f <= 0 { out.focalLengthMM = nil }
        out.aperture = (exif[kCGImagePropertyExifFNumber] as? NSNumber)?.doubleValue
        if let a = out.aperture, a <= 0 { out.aperture = nil }
        out.shutterSeconds = (exif[kCGImagePropertyExifExposureTime] as? NSNumber)?.doubleValue
        if let s = out.shutterSeconds, s <= 0 { out.shutterSeconds = nil }
        if let isoArr = exif[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber], let first = isoArr.first, first.intValue > 0 {
            out.iso = first.intValue
        } else if let isoNum = exif[kCGImagePropertyExifISOSpeed] as? NSNumber, isoNum.intValue > 0 {
            out.iso = isoNum.intValue
        }
        let dateRaw = (exif[kCGImagePropertyExifDateTimeOriginal] as? String)
            ?? (tiff[kCGImagePropertyTIFFDateTime] as? String)
            ?? ""
        out.captureDateText = formatExifDate(dateRaw)
        return out
    }
}

// MARK: - 留白相框与胶片边框合成引擎（纯 CoreImage + CoreGraphics + CoreText，HDR 无损 & 线程安全）

enum PhotoFrameRenderer {
    private static let srgbSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private static let maxRasterEdge: CGFloat = 4096

    struct Geometry: Equatable, Sendable {
        let canvasWidth: CGFloat
        let canvasHeight: CGFloat
        let padLeft: CGFloat
        let padRight: CGFloat
        let padTop: CGFloat
        let padBottom: CGFloat
        let photoWidth: CGFloat
        let photoHeight: CGFloat

        var photoRect: CGRect {
            CGRect(x: padLeft, y: padBottom, width: photoWidth, height: photoHeight)
        }
    }

    static func resolveGeometry(
        photoWidth: CGFloat,
        photoHeight: CGFloat,
        settings: PhotoFrameSettings,
        hasText: Bool
    ) -> Geometry {
        let w = max(1, photoWidth.rounded())
        let h = max(1, photoHeight.rounded())
        let shortEdge = min(w, h)
        let b = min(max(settings.borderScale, 0.02), 0.16)

        let padL: CGFloat
        let padR: CGFloat
        let padT: CGFloat
        let padB: CGFloat

        switch settings.style {
        case .whiteGallery:
            let p = max(4, (shortEdge * b).rounded())
            padL = p; padR = p; padT = p
            padB = max(p, (p * 1.28).rounded())

        case .exifBar:
            let p = max(4, (shortEdge * b * 0.72).rounded())
            let barH = max((shortEdge * max(0.088, b * 1.65)).rounded(), (p * 2.15).rounded())
            padL = p; padR = p; padT = p; padB = max(16, barH)

        case .polaroid:
            let p = max(4, (shortEdge * max(0.05, b * 0.90)).rounded())
            let bottom = max(20, (shortEdge * max(0.18, b * 3.1)).rounded())
            padL = p; padR = p; padT = p; padB = bottom

        case .filmSprocket:
            let side = max(3, (shortEdge * max(0.018, b * 0.32)).rounded())
            let strip = max(20, (shortEdge * max(0.095, b * 1.55)).rounded())
            padL = side; padR = side; padT = strip; padB = strip

        case .blurredMatte:
            let px = max(8, (shortEdge * max(0.07, b * 1.35)).rounded())
            padL = px; padR = px; padT = px
            padB = hasText ? max(px, (px * 1.80).rounded()) : px
        }

        return Geometry(
            canvasWidth: w + padL + padR,
            canvasHeight: h + padT + padB,
            padLeft: padL,
            padRight: padR,
            padTop: padT,
            padBottom: padB,
            photoWidth: w,
            photoHeight: h
        )
    }

    static func layout(for extent: CGRect, settings: PhotoFrameSettings, metadata: PhotoFrameMetadata) -> Geometry {
        resolveGeometry(photoWidth: extent.width, photoHeight: extent.height, settings: settings,
                        hasText: resolvedHasText(settings: settings, metadata: metadata))
    }

    static func framedPixelSize(
        photoWidth: Int,
        photoHeight: Int,
        settings: PhotoFrameSettings,
        hasText: Bool
    ) -> (width: Int, height: Int) {
        guard settings.enabled, photoWidth > 0, photoHeight > 0 else {
            return (max(0, photoWidth), max(0, photoHeight))
        }
        let g = resolveGeometry(
            photoWidth: CGFloat(photoWidth),
            photoHeight: CGFloat(photoHeight),
            settings: settings,
            hasText: hasText
        )
        return (Int(g.canvasWidth.rounded()), Int(g.canvasHeight.rounded()))
    }

    static func resolveDarkTheme(for img: CIImage, settings: PhotoFrameSettings) -> Bool {
        switch settings.theme {
        case .light: return false
        case .dark: return true
        case .auto:
            if settings.style == .filmSprocket { return true }
            let lum = averageLuminance(of: img)
            if settings.style == .blurredMatte {
                return lum <= 0.65
            }
            return lum < 0.36
        }
    }

    /// 线程安全的均值亮度采样（仅用于 auto 配色判断，1×1 CPU 渲染）
    private static func averageLuminance(of img: CIImage) -> Double {
        let e = img.extent
        guard !e.isEmpty, !e.isInfinite else { return 0.5 }
        let sample = img.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: e)])
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])
        ctx.render(sample, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                   format: .RGBA8, colorSpace: srgbSpace)
        let r = Double(px[0]) / 255.0
        let g = Double(px[1]) / 255.0
        let b = Double(px[2]) / 255.0
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    /// 主入口：将原图（完整保留 32-bit 浮点 / >1.0 HDR 像素）合成至扩展后的 SDR 相框画布上方
    static func apply(
        to img: CIImage,
        settings: PhotoFrameSettings,
        metadata: PhotoFrameMetadata,
        matteSource: CIImage? = nil
    ) -> CIImage {
        let e = img.extent
        guard settings.enabled, !e.isEmpty, !e.isInfinite, e.width >= 2, e.height >= 2 else {
            return img
        }

        let zeroedPhoto = (e.minX != 0 || e.minY != 0)
            ? img.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
            : img
        let geom = layout(for: e, settings: settings, metadata: metadata)
        let canvasRect = CGRect(x: 0, y: 0, width: geom.canvasWidth, height: geom.canvasHeight)
        let isDark = resolveDarkTheme(for: zeroedPhoto, settings: settings)
        let photoPlaced = zeroedPhoto
            .transformed(by: CGAffineTransform(translationX: geom.padLeft, y: geom.padBottom))
            .cropped(to: geom.photoRect)

        // 1) 构建 SDR 背景层（相纸 / 胶片片基 / 模糊衬底）
        var canvas: CIImage
        switch settings.style {
        case .whiteGallery, .exifBar, .polaroid:
            let paperColor = isDark
                ? CIColor(red: 0.075, green: 0.075, blue: 0.080, alpha: 1.0, colorSpace: srgbSpace)!
                : CIColor(red: 0.980, green: 0.976, blue: 0.968, alpha: 1.0, colorSpace: srgbSpace)!
            canvas = CIImage(color: paperColor).cropped(to: canvasRect)

        case .filmSprocket:
            let filmBase = isDark
                ? CIColor(red: 0.045, green: 0.043, blue: 0.042, alpha: 1.0, colorSpace: srgbSpace)!
                : CIColor(red: 0.935, green: 0.922, blue: 0.898, alpha: 1.0, colorSpace: srgbSpace)!
            canvas = CIImage(color: filmBase).cropped(to: canvasRect)

        case .blurredMatte:
            let scaleX = geom.canvasWidth / max(1, e.width)
            let scaleY = geom.canvasHeight / max(1, e.height)
            let fillScale = max(scaleX, scaleY)
            let scaledW = e.width * fillScale
            let scaledH = e.height * fillScale
            let ox = (geom.canvasWidth - scaledW) * 0.5
            let oy = (geom.canvasHeight - scaledH) * 0.5
            let blurRadius = max(18.0, min(e.width, e.height) * 0.045)
            let matte = matteSource.flatMap { base -> CIImage? in
                guard base.extent.size == e.size else { return nil }
                return base.transformed(by: CGAffineTransform(translationX: -base.extent.minX, y: -base.extent.minY))
            } ?? zeroedPhoto
            var bg = matte
                .clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: NSNumber(value: blurRadius)])
                .transformed(by: CGAffineTransform(translationX: ox, y: oy).scaledBy(x: fillScale, y: fillScale))
                .cropped(to: canvasRect)
            // 锁定背景为 SDR 并加氛围面罩，避免 HDR 高光模糊背景刺眼或文字对比度不足
            bg = bg.applyingFilter("CIColorClamp")
            let tint = isDark
                ? CIColor(red: 0.04, green: 0.04, blue: 0.05, alpha: 0.34, colorSpace: srgbSpace)!
                : CIColor(red: 0.97, green: 0.97, blue: 0.96, alpha: 0.42, colorSpace: srgbSpace)!
            canvas = CIImage(color: tint).cropped(to: canvasRect).composited(over: bg)

            // 照片背后柔和阴影
            let shadowOffsetY = max(2.0, min(e.width, e.height) * 0.008)
            let shadowBlur = max(8.0, min(e.width, e.height) * 0.025)
            let shadowRect = geom.photoRect.offsetBy(dx: 0, dy: -shadowOffsetY)
            let shadowColor = CIColor(red: 0, green: 0, blue: 0, alpha: isDark ? 0.52 : 0.28, colorSpace: srgbSpace)!
            let shadowMask = CIImage(color: shadowColor)
                .cropped(to: shadowRect)
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: NSNumber(value: shadowBlur)])
                .cropped(to: canvasRect)
            canvas = shadowMask.composited(over: canvas)
        }

        // 2) 将原始浮点/HDR 照片叠放在背景之上（保留 >1.0 HDR 像素）
        canvas = photoPlaced.composited(over: canvas)

        // 3) 极细内描边（用 4 条纯色矩形在 CoreImage 中绘制，零额外 8-bit 大图内存）
        let hairlineColor = hairlineStrokeColor(style: settings.style, isDark: isDark)
        let strokeW = max(1.0, (min(e.width, e.height) / 1400.0).rounded())
        if settings.style != .filmSprocket {
            canvas = drawRectBorder(over: canvas, rect: geom.photoRect, thickness: strokeW, color: hairlineColor)
        }

        // 4) 仅对文字条与齿孔条做局部 CoreGraphics + CoreText 栅格化并叠加
        if settings.style == .filmSprocket {
            if let topStrip = renderFilmSprocketStrip(
                width: geom.canvasWidth,
                height: geom.padTop,
                isTop: true,
                isDark: isDark,
                settings: settings,
                metadata: metadata
            ) {
                let placedTop = topStrip.transformed(by: CGAffineTransform(translationX: 0, y: geom.padBottom + geom.photoHeight))
                canvas = placedTop.composited(over: canvas)
            }
            if let bottomStrip = renderFilmSprocketStrip(
                width: geom.canvasWidth,
                height: geom.padBottom,
                isTop: false,
                isDark: isDark,
                settings: settings,
                metadata: metadata
            ) {
                canvas = bottomStrip.composited(over: canvas)
            }
        } else if let footer = renderFooterOverlay(
            width: geom.canvasWidth,
            height: geom.padBottom,
            sideMargin: geom.padLeft,
            isDark: isDark,
            settings: settings,
            metadata: metadata
        ) {
            canvas = footer.composited(over: canvas)
        }

        return canvas.cropped(to: canvasRect)
    }

    private static func hairlineStrokeColor(style: PhotoFrameStyle, isDark: Bool) -> CIColor {
        switch style {
        case .blurredMatte:
            return isDark
                ? CIColor(red: 1, green: 1, blue: 1, alpha: 0.22, colorSpace: srgbSpace)!
                : CIColor(red: 1, green: 1, blue: 1, alpha: 0.55, colorSpace: srgbSpace)!
        case .polaroid:
            return isDark
                ? CIColor(red: 1, green: 1, blue: 1, alpha: 0.16, colorSpace: srgbSpace)!
                : CIColor(red: 0, green: 0, blue: 0, alpha: 0.14, colorSpace: srgbSpace)!
        default:
            return isDark
                ? CIColor(red: 1, green: 1, blue: 1, alpha: 0.12, colorSpace: srgbSpace)!
                : CIColor(red: 0, green: 0, blue: 0, alpha: 0.08, colorSpace: srgbSpace)!
        }
    }

    private static func drawRectBorder(over base: CIImage, rect: CGRect, thickness t: CGFloat, color: CIColor) -> CIImage {
        let fill = CIImage(color: color)
        let top = fill.cropped(to: CGRect(x: rect.minX, y: rect.maxY - t, width: rect.width, height: t))
        let bottom = fill.cropped(to: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: t))
        let left = fill.cropped(to: CGRect(x: rect.minX, y: rect.minY, width: t, height: rect.height))
        let right = fill.cropped(to: CGRect(x: rect.maxX - t, y: rect.minY, width: t, height: rect.height))
        return top.composited(over: bottom.composited(over: left.composited(over: right.composited(over: base))))
    }

    private static func resolvedHasText(settings: PhotoFrameSettings, metadata: PhotoFrameMetadata) -> Bool {
        let sig = settings.customSignature.trimmingCharacters(in: .whitespacesAndNewlines)
        switch settings.style {
        case .whiteGallery:
            return !sig.isEmpty
        case .filmSprocket:
            return true
        case .exifBar, .polaroid, .blurredMatte:
            if !sig.isEmpty { return true }
            if settings.showCameraModel && !metadata.displayCamera.isEmpty { return true }
            if settings.showLens && !metadata.lensModel.isEmpty { return true }
            if settings.showExposureSettings && !metadata.exposureLine.isEmpty { return true }
            if settings.showDate && !metadata.captureDateText.isEmpty { return true }
            return false
        }
    }

    // MARK: - CoreGraphics + CoreText 局部栅格化（后台线程安全）

    private static func makeStripContext(width: CGFloat, height: CGFloat) -> (ctx: CGContext, drawW: CGFloat, drawH: CGFloat, scale: CGFloat)? {
        guard width >= 8, height >= 8 else { return nil }
        let rawMax = max(width, height)
        let factor: CGFloat = rawMax > maxRasterEdge ? (maxRasterEdge / rawMax) : 1.0
        let drawW = max(8, Int((width * factor).rounded()))
        let drawH = max(8, Int((height * factor).rounded()))
        guard let ctx = CGContext(
            data: nil,
            width: drawW,
            height: drawH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: srgbSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.clear(CGRect(x: 0, y: 0, width: drawW, height: drawH))
        let backScale = width / CGFloat(drawW)
        return (ctx, CGFloat(drawW), CGFloat(drawH), backScale)
    }

    private static func finalizeStrip(_ ctx: CGContext, targetWidth: CGFloat, targetHeight: CGFloat) -> CIImage? {
        guard let cg = ctx.makeImage() else { return nil }
        let ci = CIImage(cgImage: cg)
        let sx = targetWidth / CGFloat(cg.width)
        let sy = targetHeight / CGFloat(cg.height)
        if abs(sx - 1.0) > 0.001 || abs(sy - 1.0) > 0.001 {
            return ci.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
        }
        return ci
    }

    private static func makeFont(size: CGFloat, bold: Bool = false, monospaced: Bool = false) -> CTFont {
        let clamped = max(6, size)
        if monospaced {
            let f = CTFontCreateWithName((bold ? "Menlo-Bold" : "Menlo-Regular") as CFString, clamped, nil)
            return f
        }
        let base = CTFontCreateUIFontForLanguage(.system, clamped, nil)
            ?? CTFontCreateWithName("HelveticaNeue" as CFString, clamped, nil)
        if bold, let b = CTFontCreateCopyWithSymbolicTraits(base, clamped, nil, .boldTrait, .boldTrait) {
            return b
        }
        return base
    }

    private static func makeLine(_ text: String, font: CTFont, color: CGColor, tracking: CGFloat = 0) -> (line: CTLine, width: CGFloat, ascent: CGFloat, descent: CGFloat) {
        var attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: color
        ]
        if tracking != 0 {
            attrs[kCTKernAttributeName] = NSNumber(value: Double(tracking))
        }
        let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs as CFDictionary)!
        let line = CTLineCreateWithAttributedString(attrStr)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        return (line, width, ascent, descent)
    }

    private static func fitLine(_ text: String, maxWidth: CGFloat, preferredSize: CGFloat, minSize: CGFloat, bold: Bool = false, monospaced: Bool = false, color: CGColor, tracking: CGFloat = 0) -> (line: CTLine, width: CGFloat, ascent: CGFloat, descent: CGFloat)? {
        // Camera firmware may emit a multi-line lens string. The footer is a single line.
        let trimmed = text.split(whereSeparator: { $0.isNewline }).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, maxWidth > 8 else { return nil }
        let base = makeLine(trimmed, font: makeFont(size: preferredSize, bold: bold, monospaced: monospaced), color: color, tracking: tracking)
        if base.width <= maxWidth { return base }
        let ratio = maxWidth / max(1, base.width)
        let scaledSize = max(minSize, preferredSize * ratio * 0.96)
        let fitted = makeLine(trimmed, font: makeFont(size: scaledSize, bold: bold, monospaced: monospaced), color: color, tracking: tracking * ratio)
        if fitted.width <= maxWidth { return fitted }
        let truncToken = CFAttributedStringCreate(
            kCFAllocatorDefault,
            "…" as CFString,
            [kCTFontAttributeName: makeFont(size: scaledSize, bold: bold, monospaced: monospaced),
             kCTForegroundColorAttributeName: color] as CFDictionary
        )!
        let truncLine = CTLineCreateWithAttributedString(truncToken)
        if let truncated = CTLineCreateTruncatedLine(fitted.line, Double(maxWidth), .end, truncLine) {
            var a: CGFloat = 0, d: CGFloat = 0, l: CGFloat = 0
            let w = CGFloat(CTLineGetTypographicBounds(truncated, &a, &d, &l))
            return (truncated, w, a, d)
        }
        return nil
    }

    private static func drawLine(_ info: (line: CTLine, width: CGFloat, ascent: CGFloat, descent: CGFloat), at x: CGFloat, centerY: CGFloat, in ctx: CGContext) {
        let baselineY = centerY - (info.ascent - info.descent) * 0.5
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: x, y: baselineY)
        CTLineDraw(info.line, ctx)
    }

    private static func cgColor(r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) -> CGColor {
        CGColor(colorSpace: srgbSpace, components: [r, g, b, a]) ?? CGColor(gray: r, alpha: a)
    }

    // MARK: - 底部文字区渲染（whiteGallery / exifBar / polaroid / blurredMatte）

    private static func renderFooterOverlay(
        width: CGFloat,
        height: CGFloat,
        sideMargin: CGFloat,
        isDark: Bool,
        settings: PhotoFrameSettings,
        metadata: PhotoFrameMetadata
    ) -> CIImage? {
        let sig = settings.customSignature.trimmingCharacters(in: .whitespacesAndNewlines)
        let camera = settings.showCameraModel ? metadata.displayCamera : ""
        let lens = settings.showLens ? metadata.lensModel : ""
        let exposure = settings.showExposureSettings ? metadata.exposureLine : ""
        let date = settings.showDate ? metadata.captureDateText : ""

        if settings.style == .whiteGallery && sig.isEmpty { return nil }
        guard !(camera.isEmpty && lens.isEmpty && exposure.isEmpty && date.isEmpty && sig.isEmpty) else { return nil }
        guard let target = makeStripContext(width: width, height: height) else { return nil }
        let ctx = target.ctx
        let w = target.drawW
        let h = target.drawH
        let padX = min(w * 0.22, max(12, sideMargin / target.scale))
        let usableW = max(20, w - padX * 2)

        let primary = isDark ? cgColor(r: 0.94, g: 0.94, b: 0.93, a: 1) : cgColor(r: 0.11, g: 0.11, b: 0.12, a: 1)
        let secondary = isDark ? cgColor(r: 0.66, g: 0.66, b: 0.68, a: 1) : cgColor(r: 0.43, g: 0.43, b: 0.45, a: 1)
        let dividerCol = isDark ? cgColor(r: 1, g: 1, b: 1, a: 0.18) : cgColor(r: 0, g: 0, b: 0, a: 0.16)

        if settings.style == .blurredMatte {
            let shadow = cgColor(r: 0, g: 0, b: 0, a: isDark ? 0.55 : 0.16)
            ctx.setShadow(offset: CGSize(width: 0, height: -1), blur: max(2, h * 0.06), color: shadow)
        }

        switch settings.style {
        case .whiteGallery:
            let fontSize = min(h * 0.26, w * 0.022)
            if let line = fitLine(sig, maxWidth: usableW, preferredSize: fontSize, minSize: 7, color: secondary, tracking: fontSize * 0.10) {
                drawLine(line, at: (w - line.width) * 0.5, centerY: h * 0.50, in: ctx)
            }

        case .polaroid:
            let titleText = !sig.isEmpty ? sig : camera
            let subParts = [sig.isEmpty ? "" : camera, exposure, date].filter { !$0.isEmpty }
            let subText = subParts.joined(separator: "   ·   ")
            let titleSize = min(h * 0.20, w * 0.036)
            let subSize = min(h * 0.11, w * 0.021)
            if !titleText.isEmpty && !subText.isEmpty {
                if let tLine = fitLine(titleText, maxWidth: usableW, preferredSize: titleSize, minSize: 8, bold: true, color: primary, tracking: titleSize * 0.02),
                   let sLine = fitLine(subText, maxWidth: usableW, preferredSize: subSize, minSize: 7, color: secondary, tracking: subSize * 0.04) {
                    drawLine(tLine, at: (w - tLine.width) * 0.5, centerY: h * 0.60, in: ctx)
                    drawLine(sLine, at: (w - sLine.width) * 0.5, centerY: h * 0.36, in: ctx)
                }
            } else if !titleText.isEmpty {
                if let tLine = fitLine(titleText, maxWidth: usableW, preferredSize: titleSize, minSize: 8, bold: true, color: primary) {
                    drawLine(tLine, at: (w - tLine.width) * 0.5, centerY: h * 0.50, in: ctx)
                }
            } else if !subText.isEmpty {
                if let sLine = fitLine(subText, maxWidth: usableW, preferredSize: subSize * 1.15, minSize: 7, color: secondary) {
                    drawLine(sLine, at: (w - sLine.width) * 0.5, centerY: h * 0.50, in: ctx)
                }
            }

        case .blurredMatte:
            let topText = !camera.isEmpty ? camera : sig
            let bottomParts = [lens, exposure, date, camera.isEmpty ? "" : sig].filter { !$0.isEmpty }
            let bottomText = bottomParts.joined(separator: "   ·   ")
            let titleSize = min(h * 0.24, w * 0.028)
            let subSize = min(h * 0.16, w * 0.019)
            if !topText.isEmpty && !bottomText.isEmpty {
                if let tLine = fitLine(topText, maxWidth: usableW, preferredSize: titleSize, minSize: 8, bold: true, color: primary, tracking: titleSize * 0.03),
                   let bLine = fitLine(bottomText, maxWidth: usableW, preferredSize: subSize, minSize: 7, color: secondary, tracking: subSize * 0.02) {
                    drawLine(tLine, at: (w - tLine.width) * 0.5, centerY: h * 0.63, in: ctx)
                    drawLine(bLine, at: (w - bLine.width) * 0.5, centerY: h * 0.35, in: ctx)
                }
            } else {
                let single = !topText.isEmpty ? topText : bottomText
                if let line = fitLine(single, maxWidth: usableW, preferredSize: titleSize, minSize: 7, bold: !topText.isEmpty, color: primary) {
                    drawLine(line, at: (w - line.width) * 0.5, centerY: h * 0.50, in: ctx)
                }
            }

        case .exifBar:
            let leftTop = !camera.isEmpty ? camera : sig
            let leftSub = !lens.isEmpty ? lens : (!camera.isEmpty ? sig : "")
            let rightTop = exposure
            let rightSub = [date, (!camera.isEmpty && !lens.isEmpty && !sig.isEmpty) ? sig : ""].filter { !$0.isEmpty }.joined(separator: "  ·  ")

            let hasLeft = !leftTop.isEmpty || !leftSub.isEmpty
            let hasRight = !rightTop.isEmpty || !rightSub.isEmpty
            let aspect = w / max(1, h)
            let stackCentered = !hasLeft || !hasRight || aspect < 6.2

            let titleSize = min(h * 0.25, w * 0.026)
            let subSize = min(h * 0.165, w * 0.017)

            if stackCentered {
                let combinedTop = [leftTop, rightTop].filter { !$0.isEmpty }.joined(separator: "   ·   ")
                let combinedSub = [leftSub, rightSub].filter { !$0.isEmpty }.joined(separator: "   ·   ")
                if !combinedTop.isEmpty && !combinedSub.isEmpty {
                    if let tLine = fitLine(combinedTop, maxWidth: usableW, preferredSize: titleSize * 0.90, minSize: 7, bold: true, color: primary),
                       let sLine = fitLine(combinedSub, maxWidth: usableW, preferredSize: subSize * 0.92, minSize: 6.5, color: secondary) {
                        drawLine(tLine, at: (w - tLine.width) * 0.5, centerY: h * 0.64, in: ctx)
                        drawLine(sLine, at: (w - sLine.width) * 0.5, centerY: h * 0.34, in: ctx)
                    }
                } else {
                    let only = !combinedTop.isEmpty ? combinedTop : combinedSub
                    if let line = fitLine(only, maxWidth: usableW, preferredSize: titleSize * 0.92, minSize: 7, bold: !combinedTop.isEmpty, color: primary) {
                        drawLine(line, at: (w - line.width) * 0.5, centerY: h * 0.50, in: ctx)
                    }
                }
            } else {
                let gap = max(16, w * 0.028)
                let leftMax = usableW * 0.48 - gap * 0.5
                let rightMax = usableW * 0.52 - gap * 0.5
                let rightEdge = w - padX

                if !leftTop.isEmpty && !leftSub.isEmpty {
                    if let l1 = fitLine(leftTop, maxWidth: leftMax, preferredSize: titleSize, minSize: 7, bold: true, color: primary),
                       let l2 = fitLine(leftSub, maxWidth: leftMax, preferredSize: subSize, minSize: 6.5, color: secondary) {
                        drawLine(l1, at: padX, centerY: h * 0.64, in: ctx)
                        drawLine(l2, at: padX, centerY: h * 0.34, in: ctx)
                    }
                } else {
                    let only = !leftTop.isEmpty ? leftTop : leftSub
                    if let l = fitLine(only, maxWidth: leftMax, preferredSize: titleSize, minSize: 7, bold: true, color: primary) {
                        drawLine(l, at: padX, centerY: h * 0.50, in: ctx)
                    }
                }

                var rightBlockWidth: CGFloat = 0
                if !rightTop.isEmpty && !rightSub.isEmpty {
                    if let r1 = fitLine(rightTop, maxWidth: rightMax, preferredSize: titleSize * 0.94, minSize: 7, bold: true, color: primary),
                       let r2 = fitLine(rightSub, maxWidth: rightMax, preferredSize: subSize, minSize: 6.5, color: secondary) {
                        rightBlockWidth = max(r1.width, r2.width)
                        drawLine(r1, at: rightEdge - r1.width, centerY: h * 0.64, in: ctx)
                        drawLine(r2, at: rightEdge - r2.width, centerY: h * 0.34, in: ctx)
                    }
                } else {
                    let only = !rightTop.isEmpty ? rightTop : rightSub
                    if let r = fitLine(only, maxWidth: rightMax, preferredSize: titleSize * 0.94, minSize: 7, bold: !rightTop.isEmpty, color: primary) {
                        rightBlockWidth = r.width
                        drawLine(r, at: rightEdge - r.width, centerY: h * 0.50, in: ctx)
                    }
                }

                if rightBlockWidth > 4 {
                    let divX = max(padX + leftMax * 0.5, rightEdge - rightBlockWidth - gap * 0.65)
                    let divW = max(1, (h * 0.015).rounded())
                    ctx.setFillColor(dividerCol)
                    ctx.fill(CGRect(x: divX, y: h * 0.25, width: divW, height: h * 0.50))
                }
            }

        case .filmSprocket:
            return nil
        }

        return finalizeStrip(ctx, targetWidth: width, targetHeight: height)
    }

    // MARK: - 35mm 胶片齿孔条（上下对称）

    private static func renderFilmSprocketStrip(
        width: CGFloat,
        height: CGFloat,
        isTop: Bool,
        isDark: Bool,
        settings: PhotoFrameSettings,
        metadata: PhotoFrameMetadata
    ) -> CIImage? {
        guard let target = makeStripContext(width: width, height: height) else { return nil }
        let ctx = target.ctx
        let w = target.drawW
        let h = target.drawH

        let holeW = max(4, (h * 0.34).rounded())
        let holeH = max(5, (h * 0.42).rounded())
        let pitch = max(holeW + 4, (holeW * 2.02).rounded())
        let holeRadius = max(1.5, holeH * 0.16)
        let holeY = isTop ? h * 0.18 : h * 0.40
        let holeFill = isDark ? cgColor(r: 0.95, g: 0.95, b: 0.94, a: 0.96) : cgColor(r: 0.12, g: 0.12, b: 0.13, a: 0.92)
        let holeStroke = isDark ? cgColor(r: 1, g: 1, b: 1, a: 0.22) : cgColor(r: 0, g: 0, b: 0, a: 0.16)

        var x = (pitch - holeW) * 0.5
        ctx.setFillColor(holeFill)
        ctx.setStrokeColor(holeStroke)
        ctx.setLineWidth(max(0.75, h * 0.01))
        while x + holeW <= w + 2 {
            let rect = CGRect(x: x, y: holeY, width: holeW, height: holeH)
            let path = CGPath(roundedRect: rect, cornerWidth: holeRadius, cornerHeight: holeRadius, transform: nil)
            ctx.addPath(path)
            ctx.drawPath(using: .fillStroke)
            x += pitch
        }

        // 胶片边印字（琥珀金等宽字）
        let filmInk = isDark ? cgColor(r: 0.88, g: 0.67, blue: 0.35, a: 0.92) : cgColor(r: 0.58, g: 0.38, b: 0.10, a: 0.90)
        let fontSize = max(6.5, h * 0.165)
        let textY = isTop ? h * 0.78 : h * 0.20
        let padX = max(12, w * 0.03)
        let usableHalf = max(24, (w - padX * 2) * 0.48)
        let sig = settings.customSignature.trimmingCharacters(in: .whitespacesAndNewlines)

        if isTop {
            let leftStr = "PHOS 400   ▸ 36A"
            let rightStr = settings.showCameraModel ? metadata.displayCamera.uppercased() : ""
            if let l = fitLine(leftStr, maxWidth: usableHalf, preferredSize: fontSize, minSize: 6, bold: true, monospaced: true, color: filmInk, tracking: fontSize * 0.08) {
                drawLine(l, at: padX, centerY: textY, in: ctx)
            }
            if !rightStr.isEmpty,
               let r = fitLine(rightStr, maxWidth: usableHalf, preferredSize: fontSize, minSize: 6, monospaced: true, color: filmInk, tracking: fontSize * 0.06) {
                drawLine(r, at: w - padX - r.width, centerY: textY, in: ctx)
            }
        } else {
            let leftParts = [
                settings.showExposureSettings ? metadata.exposureLine : "",
                settings.showLens ? metadata.lensModel : ""
            ].filter { !$0.isEmpty }
            let leftStr = leftParts.joined(separator: "  ·  ")
            let rightStr = !sig.isEmpty ? sig : (settings.showDate ? metadata.captureDateText : "36")
            if !leftStr.isEmpty,
               let l = fitLine(leftStr, maxWidth: usableHalf * 1.35, preferredSize: fontSize, minSize: 6, monospaced: true, color: filmInk, tracking: fontSize * 0.05) {
                drawLine(l, at: padX, centerY: textY, in: ctx)
            }
            if !rightStr.isEmpty,
               let r = fitLine(rightStr, maxWidth: usableHalf * 0.65, preferredSize: fontSize, minSize: 6, bold: !sig.isEmpty, monospaced: true, color: filmInk, tracking: fontSize * 0.06) {
                drawLine(r, at: w - padX - r.width, centerY: textY, in: ctx)
            }
        }

        return finalizeStrip(ctx, targetWidth: width, targetHeight: height)
    }

    // MARK: - 小样预览渲染（导出弹窗复用同一渲染管线）

    static func renderPreviewSample(
        aspect: CGFloat,
        photo: CGImage?,
        settings: PhotoFrameSettings,
        metadata: PhotoFrameMetadata,
        longEdge: CGFloat = 720,
        cropAspect: String = "none"
    ) -> CGImage? {
        let baseImg = makePreviewBaseImage(aspect: aspect, photo: photo, cropAspect: cropAspect, longEdge: longEdge)
        guard let baseImg else { return nil }
        let framed = settings.enabled ? apply(to: baseImg, settings: settings, metadata: metadata) : baseImg
        let ctx = CIContext(options: [.cacheIntermediates: false])
        return ctx.createCGImage(framed, from: framed.extent, format: .RGBA8, colorSpace: srgbSpace)
    }

    /// 高清导出预览渲染：按真实导出顺序依次应用 画幅裁切 → 水印 → EXIF 相框
    static func renderExportPreview(
        photo: CGImage?,
        aspect: CGFloat,
        settings: ExportSettings,
        metadata: PhotoFrameMetadata,
        longEdge: CGFloat = 1800
    ) -> CGImage? {
        guard var img = makePreviewBaseImage(aspect: aspect, photo: photo, cropAspect: settings.cropAspect, longEdge: longEdge) else {
            return nil
        }
        if settings.watermarkEnabled, let watermarked = try? Engine.applyWatermark(img, settings) {
            img = watermarked
        }
        if settings.photoFrame.enabled {
            img = apply(to: img, settings: settings.photoFrame, metadata: metadata)
        }
        let ctx = CIContext(options: [.cacheIntermediates: false])
        return ctx.createCGImage(img, from: img.extent, format: .RGBA8, colorSpace: srgbSpace)
    }

    private static func makePreviewBaseImage(
        aspect: CGFloat,
        photo: CGImage?,
        cropAspect: String,
        longEdge: CGFloat
    ) -> CIImage? {
        let safeAspect = (aspect.isFinite && aspect > 0.1 && aspect < 10) ? aspect : (3.0 / 2.0)
        let targetEdge = max(64, longEdge)
        var baseImg: CIImage
        if let photo {
            baseImg = CIImage(cgImage: photo)
        } else {
            let w = Int((safeAspect >= 1 ? targetEdge : targetEdge * safeAspect).rounded())
            let h = Int((safeAspect >= 1 ? targetEdge / safeAspect : targetEdge).rounded())
            guard let cg = CGContext(data: nil, width: max(16, w), height: max(16, h),
                                     bitsPerComponent: 8, bytesPerRow: 0, space: srgbSpace,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            let colors = [CGColor(srgbRed: 0.14, green: 0.17, blue: 0.22, alpha: 1),
                          CGColor(srgbRed: 0.72, green: 0.65, blue: 0.56, alpha: 1)] as CFArray
            if let grad = CGGradient(colorsSpace: srgbSpace, colors: colors, locations: [0, 1]) {
                cg.drawLinearGradient(grad, start: .zero, end: CGPoint(x: CGFloat(w), y: CGFloat(h)), options: [])
            }
            guard let sample = cg.makeImage() else { return nil }
            baseImg = CIImage(cgImage: sample)
        }
        if cropAspect != "none" {
            baseImg = Engine.centerCropToAspect(baseImg, cropAspect: cropAspect)
        }
        let curMax = max(baseImg.extent.width, baseImg.extent.height)
        if curMax > targetEdge + 1e-4, curMax > 1 {
            let s = targetEdge / curMax
            baseImg = baseImg.transformed(by: CGAffineTransform(scaleX: s, y: s))
        } else if curMax < targetEdge && photo == nil && curMax > 1 {
            let s = targetEdge / curMax
            baseImg = baseImg.transformed(by: CGAffineTransform(scaleX: s, y: s))
        }
        return baseImg
    }
}

private extension PhotoFrameRenderer {
    static func cgColor(r: CGFloat, g: CGFloat, blue b: CGFloat, a: CGFloat) -> CGColor {
        cgColor(r: r, g: g, b: b, a: a)
    }
}
