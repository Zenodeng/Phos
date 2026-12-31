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

    struct EncodedSizeLimitResult {
        let data: Data
        let quality: Double
        let maxBytes: Int
        var exceeded: Bool { data.count > maxBytes }
    }

    /// 二分搜索满足目标文件大小上限的最高编码质量（JPEG/HEIC 内存试验）
    static func encodeWithinFileSizeLimit(maxBytes: Int, initialQuality: Double,
                                          shouldCancel: (@Sendable () -> Bool)? = nil,
                                          encode: (Double) -> Data?) -> Data? {
        encodeWithinFileSizeLimitDetailed(maxBytes: maxBytes, initialQuality: initialQuality,
                                          shouldCancel: shouldCancel, encode: encode)?.data
    }

    /// 精确版：支持突破 0.25 下探极限并标记是否仍超出上限（绝不退回高质量大文件）
    static func encodeWithinFileSizeLimitDetailed(maxBytes: Int, initialQuality: Double,
                                                  shouldCancel: (@Sendable () -> Bool)? = nil,
                                                  encode: (Double) -> Data?) -> EncodedSizeLimitResult? {
        if shouldCancel?() == true { return nil }
        let hiInit = min(max(initialQuality, 0.30), 0.98)
        guard maxBytes > 0 else {
            guard let raw = encode(initialQuality) else { return nil }
            return EncodedSizeLimitResult(data: raw, quality: initialQuality, maxBytes: maxBytes)
        }
        guard let first = encode(hiInit) else { return nil }
        if first.count <= maxBytes {
            return EncodedSizeLimitResult(data: first, quality: hiInit, maxBytes: maxBytes)
        }
        if shouldCancel?() == true { return nil }

        var smallestData = first
        var smallestQuality = hiInit
        func record(_ data: Data, _ q: Double) {
            if data.count < smallestData.count {
                smallestData = data
                smallestQuality = q
            }
        }

        var lo = 0.25
        var hi = hiInit
        var bestData: Data? = nil
        var bestQuality = lo

        guard let loData = encode(lo) else {
            return EncodedSizeLimitResult(data: smallestData, quality: smallestQuality, maxBytes: maxBytes)
        }
        record(loData, lo)

        if loData.count <= maxBytes {
            bestData = loData
            bestQuality = lo
        } else {
            // 继续下探更低质量档位，若仍全超限则如实返回 exceeded = true
            let floorProbeQualities = [0.12, 0.05, 0.02]
            var prevUpper = lo
            var hitBound = false
            for probeQ in floorProbeQualities {
                if shouldCancel?() == true { return nil }
                guard let probeData = encode(probeQ) else { break }
                record(probeData, probeQ)
                if probeData.count <= maxBytes {
                    lo = probeQ
                    hi = prevUpper
                    bestData = probeData
                    bestQuality = probeQ
                    hitBound = true
                    break
                }
                prevUpper = probeQ
            }
            if !hitBound {
                return EncodedSizeLimitResult(data: smallestData, quality: smallestQuality, maxBytes: maxBytes)
            }
        }

        for _ in 0..<6 {
            if shouldCancel?() == true { return nil }
            let mid = (lo + hi) * 0.5
            guard let trial = encode(mid) else { break }
            record(trial, mid)
            if trial.count <= maxBytes {
                bestData = trial
                bestQuality = mid
                lo = mid
                if Double(maxBytes - trial.count) <= Double(maxBytes) * 0.03 {
                    break
                }
            } else {
                hi = mid
            }
        }
        if let bestData {
            return EncodedSizeLimitResult(data: bestData, quality: bestQuality, maxBytes: maxBytes)
        }
        return EncodedSizeLimitResult(data: smallestData, quality: smallestQuality, maxBytes: maxBytes)
    }

    struct HDRFileInspection: Equatable, Sendable {
        let hasISOGainMap: Bool
        let hasAppleGainMap: Bool
        let contentHeadroom: Float
        // The decoded HDR buffer can be 10/16-bit even for an 8-bit JPEG base.
        let encodedBitsPerComponent: Int
        let decodedBitsPerComponent: Int
        let width: Int
        let height: Int
        var hasAnyGainMap: Bool { hasISOGainMap || hasAppleGainMap }
    }

    /// 检查导出文件是否真正包含 ISO / Apple HDR Gain Map 与有效 EDR 余量
    static func inspectHDRFile(at url: URL) -> HDRFileInspection? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let depth = properties[kCGImagePropertyDepth] as? NSNumber, depth.intValue > 0 else { return nil }
        let isoAux = CGImageSourceCopyAuxiliaryDataInfoAtIndex(src, 0, kCGImageAuxiliaryDataTypeISOGainMap)
        let appleAux = CGImageSourceCopyAuxiliaryDataInfoAtIndex(src, 0, kCGImageAuxiliaryDataTypeHDRGainMap)
        let opts: [CFString: Any] = [
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR
        ]
        guard let cg = CGImageSourceCreateImageAtIndex(src, 0, opts as CFDictionary)
                ?? CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else {
            return nil
        }
        return HDRFileInspection(
            hasISOGainMap: isoAux != nil,
            hasAppleGainMap: appleAux != nil,
            contentHeadroom: cg.contentHeadroom,
            encodedBitsPerComponent: depth.intValue,
            decodedBitsPerComponent: cg.bitsPerComponent,
            width: cg.width,
            height: cg.height
        )
    }

    /// 尝试以 HDR / 广色域格式写出图像（HEIC 优先 10-bit ISO Gain Map / JPEG 附加 ISO Gain Map / 16-bit Display P3 TIFF）
    static func writeHDRIfSupported(_ img: CIImage, ctx: CIContext, to url: URL, utType: UTType,
                                    settings: ExportSettings, sourceURL: URL?,
                                    sdrBaseImage: CIImage? = nil,
                                    shouldCancel: (@Sendable () -> Bool)? = nil) throws -> Bool {
        guard settings.exportHDR else { return false }
        if shouldCancel?() == true { throw CancellationError() }
        let hdrLinearP3 = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3) ?? Engine.srgb
        let sdrP3 = CGColorSpace(name: CGColorSpace.displayP3) ?? Engine.srgb
        let props = exportProperties(from: sourceURL, settings: settings, outputSize: img.extent.size, utType: utType)
        let clampedStops = min(max(settings.hdrHeadroomStops, 1.0), 4.0)
        let targetLinearHeadroom = Float(pow(2.0, clampedStops))

        if utType == .heic || utType == .jpeg {
            let qualityOpt = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
            let mustBakeForLimit = settings.limitFileSize && settings.maxFileSizeKB > 0
            var hdrClean = normalizeLinearForHDR(img, ctx: ctx, forceBake: mustBakeForLimit)
            if shouldCancel?() == true { throw CancellationError() }
            if clampedStops < 1.99 {
                let sourceBound = max(targetLinearHeadroom * 2.0, 4.0)
                if let limited = applyHeadroomToneMap(hdrClean, sourceHeadroom: sourceBound, targetHeadroom: targetLinearHeadroom) {
                    hdrClean = limited
                }
            }
            let sdrClamped: CIImage
            if let explicitSDR = sdrBaseImage {
                let sdrSource = normalizeLinearForHDR(explicitSDR, ctx: ctx, forceBake: mustBakeForLimit)
                if shouldCancel?() == true { throw CancellationError() }
                sdrClamped = sdrSource.applyingFilter("CIColorClamp")
            } else if settings.hdrPreferSDRToneMap,
                      let mapped = applyHeadroomToneMap(hdrClean, sourceHeadroom: targetLinearHeadroom, targetHeadroom: 1.0) {
                sdrClamped = mapped.applyingFilter("CIColorClamp")
            } else {
                sdrClamped = hdrClean.applyingFilter("CIColorClamp")
            }

            func buildEncodedData(quality q: Double) -> Data? {
                if shouldCancel?() == true { return nil }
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
                if shouldCancel?() == true { return nil }
                return mergeIPTCMetadataIfNeeded(rawData, utType: utType, props: trialProps)
            }

            if mustBakeForLimit {
                let maxBytes = settings.maxFileSizeKB * 1024
                let res = encodeWithinFileSizeLimitDetailed(maxBytes: maxBytes,
                                                            initialQuality: settings.quality,
                                                            shouldCancel: shouldCancel) { q in
                    buildEncodedData(quality: q)
                }
                if shouldCancel?() == true { throw CancellationError() }
                guard let res else {
                    throw Engine.ExportError.writeFailed("HDR 导出编码失败")
                }
                if res.exceeded {
                    throw Engine.ExportError.fileSizeLimitExceeded(actualBytes: res.data.count, limitBytes: maxBytes)
                }
                try res.data.write(to: url, options: .atomic)
                return true
            } else {
                guard let finalData = buildEncodedData(quality: settings.quality) else {
                    if shouldCancel?() == true { throw CancellationError() }
                    throw Engine.ExportError.writeFailed("HDR 导出编码失败")
                }
                if shouldCancel?() == true { throw CancellationError() }
                try finalData.write(to: url, options: .atomic)
                return true
            }
        }
        if utType == .tiff || utType == .png {
            if shouldCancel?() == true { throw CancellationError() }
            guard let cg = ctx.createCGImage(img, from: img.extent, format: .RGBA16, colorSpace: hdrLinearP3) else {
                throw Engine.ExportError.writeFailed("无法生成 HDR 16 位导出图像")
            }
            if shouldCancel?() == true { throw CancellationError() }
            guard let dest = CGImageDestinationCreateWithURL(url as CFURL, utType.identifier as CFString, 1, nil) else {
                throw Engine.ExportError.writeFailed("无法创建 HDR 输出文件")
            }
            CGImageDestinationAddImage(dest, cg, props as CFDictionary)
            if shouldCancel?() == true { throw CancellationError() }
            if !CGImageDestinationFinalize(dest) {
                throw Engine.ExportError.writeFailed("HDR 图像写出失败")
            }
            return true
        }
        return false
    }

    private static func applyHeadroomToneMap(_ img: CIImage, sourceHeadroom: Float, targetHeadroom: Float) -> CIImage? {
        guard let filter = CIFilter(name: "CIToneMapHeadroom") else { return nil }
        let e = img.extent
        filter.setValue(img, forKey: kCIInputImageKey)
        filter.setValue(NSNumber(value: max(1.0, sourceHeadroom)), forKey: "inputSourceHeadroom")
        filter.setValue(NSNumber(value: max(1.0, targetHeadroom)), forKey: "inputTargetHeadroom")
        guard let out = filter.outputImage else { return nil }
        return e.isEmpty || e.isInfinite ? out : out.cropped(to: e)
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
                        kCGImageDestinationMergeMetadata: true,
                        kCGImageDestinationPreserveGainMap: true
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
