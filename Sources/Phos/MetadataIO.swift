import Foundation
import CoreImage
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

enum MetadataIO {
    /// 构建导出图片的属性字典（保留原图 EXIF/TIFF/IPTC/GPS，按需剔除 GPS、注入版权、重置方向为 1）
    static func exportProperties(from sourceURL: URL?, settings: ExportSettings, outputSize: CGSize, utType: UTType) -> [CFString: Any] {
        var props: [CFString: Any] = [:]
        if utType == .jpeg || utType == .heic {
            props[kCGImageDestinationLossyCompressionQuality] = settings.quality
        }
        guard settings.preserveMetadata else {
            var tiff: [CFString: Any] = [kCGImagePropertyTIFFSoftware: "Phos"]
            let copy = settings.copyrightText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !copy.isEmpty { tiff[kCGImagePropertyTIFFCopyright] = copy }
            props[kCGImagePropertyTIFFDictionary] = tiff
            props[kCGImagePropertyOrientation] = 1
            return props
        }

        var sourceMeta: [CFString: Any] = [:]
        if let sourceURL, let src = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
           let raw = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            sourceMeta = raw
        }

        if var exif = sourceMeta[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif[kCGImagePropertyExifPixelXDimension] = Int(outputSize.width.rounded())
            exif[kCGImagePropertyExifPixelYDimension] = Int(outputSize.height.rounded())
            props[kCGImagePropertyExifDictionary] = exif
        }

        var tiff = (sourceMeta[kCGImagePropertyTIFFDictionary] as? [CFString: Any]) ?? [:]
        tiff[kCGImagePropertyTIFFOrientation] = 1
        tiff[kCGImagePropertyTIFFSoftware] = "Phos"
        let copy = settings.copyrightText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !copy.isEmpty {
            tiff[kCGImagePropertyTIFFCopyright] = copy
        }
        props[kCGImagePropertyTIFFDictionary] = tiff

        var iptc = (sourceMeta[kCGImagePropertyIPTCDictionary] as? [CFString: Any]) ?? [:]
        if !copy.isEmpty {
            iptc[kCGImagePropertyIPTCCopyrightNotice] = copy
        }
        if !iptc.isEmpty {
            props[kCGImagePropertyIPTCDictionary] = iptc
        }

        if !settings.stripGPS, let gps = sourceMeta[kCGImagePropertyGPSDictionary] as? [CFString: Any], !gps.isEmpty {
            props[kCGImagePropertyGPSDictionary] = gps
        }

        props[kCGImagePropertyOrientation] = 1
        props[kCGImagePropertyPixelWidth] = Int(outputSize.width.rounded())
        props[kCGImagePropertyPixelHeight] = Int(outputSize.height.rounded())
        return props
    }

    /// 二分搜索满足目标文件大小上限的最高编码质量（JPEG/HEIC 内存试验）
    static func encodeWithinFileSizeLimit(maxBytes: Int, initialQuality: Double,
                                          encode: (Double) -> Data?) -> Data? {
        guard maxBytes > 0 else { return encode(initialQuality) }
        let hiInit = min(max(initialQuality, 0.30), 0.98)
        guard let first = encode(hiInit) else { return nil }
        if first.count <= maxBytes { return first }

        var lo = 0.25
        var hi = hiInit
        var bestData: Data? = nil

        if let loData = encode(lo) {
            if loData.count <= maxBytes {
                bestData = loData
            } else {
                if let floorData = encode(0.12), floorData.count < loData.count {
                    return floorData
                }
                return loData
            }
        }

        for _ in 0..<6 {
            let mid = (lo + hi) * 0.5
            guard let trial = encode(mid) else { break }
            if trial.count <= maxBytes {
                bestData = trial
                lo = mid
                if Double(maxBytes - trial.count) <= Double(maxBytes) * 0.03 {
                    break
                }
            } else {
                hi = mid
            }
        }
        return bestData ?? first
    }

    /// 尝试以 HDR / 广色域格式写出图像（HEIC 优先 10-bit ISO Gain Map / JPEG 附加 ISO Gain Map / 16-bit Display P3 TIFF）
    static func writeHDRIfSupported(_ img: CIImage, ctx: CIContext, to url: URL, utType: UTType,
                                    settings: ExportSettings, sourceURL: URL?,
                                    sdrBaseImage: CIImage? = nil) -> Bool {
        guard settings.exportHDR else { return false }
        let hdrLinearP3 = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3) ?? Engine.srgb
        let sdrP3 = CGColorSpace(name: CGColorSpace.displayP3) ?? Engine.srgb
        let props = exportProperties(from: sourceURL, settings: settings, outputSize: img.extent.size, utType: utType)

        if utType == .heic || utType == .jpeg {
            let qualityOpt = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
            let hdrClean = normalizeLinearForHDR(img, ctx: ctx, forceBake: false)
            let sdrSource = sdrBaseImage.map { normalizeLinearForHDR($0, ctx: ctx, forceBake: false) } ?? hdrClean
            let sdrClamped = sdrSource.applyingFilter("CIColorClamp")

            func buildEncodedData(quality q: Double) -> Data? {
                var trialProps = props
                trialProps[kCGImageDestinationLossyCompressionQuality] = q
                let ciProps = trialProps as [String: Any]
                let sdrWithProps = sdrClamped.settingProperties(ciProps)
                let gainMapOpts: [CIImageRepresentationOption: Any] = [
                    .hdrImage: hdrClean,
                    .hdrGainMapAsRGB: true,
                    qualityOpt: q
                ]
                let rawData: Data?
                if utType == .heic {
                    if let d10 = try? ctx.heif10Representation(of: sdrWithProps, colorSpace: sdrP3, options: gainMapOpts) {
                        rawData = d10
                    } else if let d8 = ctx.heifRepresentation(of: sdrWithProps, format: .RGBA8, colorSpace: sdrP3, options: gainMapOpts) {
                        rawData = d8
                    } else {
                        let pqP3 = CGColorSpace(name: CGColorSpace.displayP3_PQ) ?? hdrLinearP3
                        rawData = try? ctx.heif10Representation(of: hdrClean.settingProperties(ciProps), colorSpace: pqP3, options: [qualityOpt: q])
                    }
                } else {
                    rawData = ctx.jpegRepresentation(of: sdrWithProps, colorSpace: sdrP3, options: gainMapOpts)
                }
                guard let rawData else { return nil }
                return mergeIPTCMetadataIfNeeded(rawData, utType: utType, props: trialProps)
            }

            let finalData: Data?
            if settings.limitFileSize, settings.maxFileSizeKB > 0 {
                finalData = encodeWithinFileSizeLimit(maxBytes: settings.maxFileSizeKB * 1024, initialQuality: settings.quality) { q in
                    buildEncodedData(quality: q)
                }
            } else {
                finalData = buildEncodedData(quality: settings.quality)
            }
            if let finalData {
                return (try? finalData.write(to: url, options: .atomic)) != nil
            }
        }
        if utType == .tiff || utType == .png {
            guard let cg = ctx.createCGImage(img, from: img.extent, format: .RGBA16, colorSpace: hdrLinearP3),
                  let dest = CGImageDestinationCreateWithURL(url as CFURL, utType.identifier as CFString, 1, nil) else {
                return false
            }
            CGImageDestinationAddImage(dest, cg, props as CFDictionary)
            return CGImageDestinationFinalize(dest)
        }
        return false
    }

    private static func needsLinearHDRNormalization(_ img: CIImage) -> Bool {
        if img.contentHeadroom > 1.0 { return true }
        if let cs = img.colorSpace, CGColorSpaceUsesITUR_2100TF(cs) { return true }
        return false
    }

    private static func normalizeLinearForHDR(_ img: CIImage, ctx: CIContext, forceBake: Bool) -> CIImage {
        if !forceBake && !needsLinearHDRNormalization(img) {
            return img.settingProperties([:])
        }
        if let baked = MetalEngine.shared.bakeToTextureCIImage(
            img,
            extent: img.extent,
            waitUntilCompleted: true,
            preferHalfFloat: true,
            context: ctx
        ) {
            return baked
        }
        if let cg = ctx.createCGImage(img, from: img.extent, format: .RGBAf, colorSpace: Engine.workingColorSpace) {
            var ci = CIImage(cgImage: cg)
            if img.extent.origin != .zero {
                ci = ci.transformed(by: CGAffineTransform(translationX: img.extent.minX, y: img.extent.minY))
            }
            return ci.cropped(to: img.extent)
        }
        return img.settingProperties([:])
    }

    private static func mergeIPTCMetadataIfNeeded(_ data: Data, utType: UTType, props: [CFString: Any]) -> Data {
        if let iptc = props[kCGImagePropertyIPTCDictionary] as? [CFString: Any], !iptc.isEmpty,
           let src = CGImageSourceCreateWithData(data as CFData, nil) {
            let outMutable = NSMutableData()
            if let dest = CGImageDestinationCreateWithData(outMutable, utType.identifier as CFString, 1, nil) {
                let cgMeta = CGImageMetadataCreateMutable()
                var addedAny = false
                for (k, v) in iptc {
                    guard v is String || v is [String] else { continue }
                    if CGImageMetadataSetValueMatchingImageProperty(cgMeta, kCGImagePropertyIPTCDictionary, k, v as CFTypeRef) {
                        addedAny = true
                    }
                }
                if addedAny {
                    let opts: [CFString: Any] = [
                        kCGImageDestinationMetadata: cgMeta,
                        kCGImageDestinationMergeMetadata: true
                    ]
                    if CGImageDestinationCopyImageSource(dest, src, opts as CFDictionary, nil) {
                        return outMutable as Data
                    }
                }
            }
        }
        return data
    }
}
