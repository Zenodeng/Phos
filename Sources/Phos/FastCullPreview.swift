import Foundation
import CoreGraphics
import CoreImage
import ImageIO

/// 选片模式极速看图引擎：对未调色 RAW 直接按需切片提取内嵌高清 JPEG 预览（免去整张 RAW 解码），毫秒级出图。
enum FastCullPreviewEngine: Sendable {
    private static let minEmbeddedLength: UInt64 = 16_384
    private static let maxEmbeddedLength: UInt64 = 24_000_000
    private static let headerReadCap = 262_144

    /// 提取用于选片大屏审片的高清快速预览图（优先 RAW 内嵌 JPEG，其余走 ImageIO 快速变换缩略图）。
    static func extractFastPreview(for url: URL, maxPixelSize: Int = 2048) -> CGImage? {
        let clampedMax = max(256, maxPixelSize)
        let ext = url.pathExtension.lowercased()

        if Engine.rawSet.contains(ext), let embedded = extractEmbeddedRawJPEG(for: url) {
            if let cg = decodeEmbeddedJPEG(embedded.data, tiffOrientation: embedded.tiffOrientation, maxPixelSize: clampedMax) {
                return cg
            }
        }

        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        let fastOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: clampedMax,
            kCGImageSourceShouldCacheImmediately: true
        ]
        if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, fastOpts as CFDictionary),
           max(cg.width, cg.height) >= 512 {
            return cg
        }

        let alwaysOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(clampedMax, 1600),
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, alwaysOpts as CFDictionary)
    }

    /// 零全文件拷贝，按偏移提取 RAW（富士 RAF 与 TIFF 系 ARW/NEF/DNG/CR2 等）内嵌高清 JPEG 数据与 IFD0 方向。
    static func extractEmbeddedRawJPEG(for url: URL) -> (data: Data, tiffOrientation: Int)? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        let fileSize: UInt64
        if let rv = try? url.resourceValues(forKeys: [.fileSizeKey]), let sz = rv.fileSize, sz > 0 {
            fileSize = UInt64(sz)
        } else if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let num = attrs[.size] as? NSNumber {
            fileSize = num.uint64Value
        } else {
            return nil
        }
        guard fileSize > 64 else { return nil }

        let headerCount = Int(min(UInt64(headerReadCap), fileSize))
        guard let header = readSlice(handle: handle, offset: 0, count: headerCount, fileSize: fileSize),
              header.count >= 16 else {
            return nil
        }

        // 1) 富士 RAF 固定偏移快速通道
        if header.count >= 92, header.starts(with: Data("FUJIFILMCCD-RAW ".utf8)) {
            let offset = UInt64(readUInt32(header, at: 84, littleEndian: false))
            let length = UInt64(readUInt32(header, at: 88, littleEndian: false))
            if offset >= 148,
               length >= minEmbeddedLength,
               length <= maxEmbeddedLength,
               offset &+ length >= offset,
               offset + length <= fileSize,
               let jpeg = readSlice(handle: handle, offset: offset, count: Int(length), fileSize: fileSize),
               isValidJPEG(jpeg) {
                return (jpeg, 1)
            }
            return nil
        }

        // 2) TIFF 结构 RAW（Sony ARW / Nikon NEF / DNG / CR2 / ORF / RW2 / PEF / SRW 等）
        let littleEndian: Bool
        if header[0] == 0x49, header[1] == 0x49, header[2] == 0x2A, header[3] == 0x00 {
            littleEndian = true
        } else if header[0] == 0x4D, header[1] == 0x4D, header[2] == 0x00, header[3] == 0x2A {
            littleEndian = false
        } else {
            return nil
        }

        let ifd0Offset = UInt64(readUInt32(header, at: 4, littleEndian: littleEndian))
        guard ifd0Offset >= 8, ifd0Offset + 2 <= fileSize else { return nil }

        struct JPEGCandidate {
            let offset: UInt64
            let length: UInt64
        }

        var tiffOrientation = 1
        var candidates: [JPEGCandidate] = []
        var visitedIFDs = Set<UInt64>()
        var mainIFDQueue: [UInt64] = [ifd0Offset]
        var subIFDQueue: [UInt64] = []
        var mainVisitedCount = 0

        func getBytes(offset: UInt64, count: Int) -> Data? {
            if offset + UInt64(count) <= UInt64(header.count) {
                let start = Int(offset)
                return header.subdata(in: start..<(start + count))
            }
            return readSlice(handle: handle, offset: offset, count: count, fileSize: fileSize)
        }

        func scanIFD(at ifdOffset: UInt64, isIFD0: Bool) -> UInt64? {
            guard ifdOffset >= 8, ifdOffset + 2 <= fileSize,
                  visitedIFDs.insert(ifdOffset).inserted,
                  let countData = getBytes(offset: ifdOffset, count: 2) else {
                return nil
            }
            let entryCount = Int(readUInt16(countData, at: countData.startIndex, littleEndian: littleEndian))
            let cappedEntries = min(entryCount, 512)
            let tableBytesNeeded = cappedEntries * 12 + 4
            guard ifdOffset + 2 + UInt64(tableBytesNeeded) <= fileSize,
                  let table = getBytes(offset: ifdOffset + 2, count: tableBytesNeeded) else {
                return nil
            }

            var jpegOffset: UInt64?
            var jpegLength: UInt64?
            var compression: UInt64?
            var stripOffsetSingle: UInt64?
            var stripCountSingle: UInt64?

            let base = table.startIndex
            for i in 0..<cappedEntries {
                let eOff = base + i * 12
                let tag = readUInt16(table, at: eOff, littleEndian: littleEndian)
                let type = readUInt16(table, at: eOff + 2, littleEndian: littleEndian)
                let count = readUInt32(table, at: eOff + 4, littleEndian: littleEndian)
                let rawVal32 = readUInt32(table, at: eOff + 8, littleEndian: littleEndian)
                let inlineVal: UInt64 = (type == 3 && count == 1)
                    ? UInt64(readUInt16(table, at: eOff + 8, littleEndian: littleEndian))
                    : UInt64(rawVal32)

                switch tag {
                case 0x0112: // Orientation
                    if isIFD0, count == 1, (1...8).contains(Int(inlineVal)) {
                        tiffOrientation = Int(inlineVal)
                    }
                case 0x0103: // Compression
                    if count == 1 {
                        compression = inlineVal
                    }
                case 0x0201: // JPEGInterchangeFormat
                    if count == 1 {
                        jpegOffset = UInt64(rawVal32)
                    }
                case 0x0202: // JPEGInterchangeFormatLength
                    if count == 1 {
                        jpegLength = UInt64(rawVal32)
                    }
                case 0x0111: // StripOffsets
                    if count == 1 {
                        stripOffsetSingle = inlineVal
                    }
                case 0x0117: // StripByteCounts
                    if count == 1 {
                        stripCountSingle = inlineVal
                    }
                case 0x014A: // SubIFDs
                    if count == 1 {
                        let subOff = UInt64(rawVal32)
                        if subOff >= 8 && subOff + 2 <= fileSize && !visitedIFDs.contains(subOff) {
                            subIFDQueue.append(subOff)
                        }
                    } else if count > 1, type == 4 || type == 13 {
                        let ptrOffset = UInt64(rawVal32)
                        let subCount = min(Int(count), 6)
                        if ptrOffset >= 8,
                           ptrOffset + UInt64(subCount * 4) <= fileSize,
                           let arrData = getBytes(offset: ptrOffset, count: subCount * 4) {
                            let arrBase = arrData.startIndex
                            for sIdx in 0..<subCount {
                                let subOff = UInt64(readUInt32(arrData, at: arrBase + sIdx * 4, littleEndian: littleEndian))
                                if subOff >= 8 && subOff + 2 <= fileSize && !visitedIFDs.contains(subOff) {
                                    subIFDQueue.append(subOff)
                                }
                            }
                        }
                    }
                default:
                    break
                }
            }

            if let off = jpegOffset, let len = jpegLength,
               len >= minEmbeddedLength, len <= maxEmbeddedLength,
               off &+ len >= off, off + len <= fileSize {
                candidates.append(JPEGCandidate(offset: off, length: len))
            } else if let comp = compression, (comp == 6 || comp == 7),
                      let off = stripOffsetSingle, let len = stripCountSingle,
                      len >= minEmbeddedLength, len <= maxEmbeddedLength,
                      off &+ len >= off, off + len <= fileSize {
                candidates.append(JPEGCandidate(offset: off, length: len))
            }

            let nextOff = UInt64(readUInt32(table, at: base + cappedEntries * 12, littleEndian: littleEndian))
            return (nextOff >= 8 && nextOff + 2 <= fileSize) ? nextOff : nil
        }

        while let off = mainIFDQueue.first, mainVisitedCount < 4 {
            mainIFDQueue.removeFirst()
            let isFirst = mainVisitedCount == 0
            mainVisitedCount += 1
            if let next = scanIFD(at: off, isIFD0: isFirst) {
                mainIFDQueue.append(next)
            }
        }

        var subVisitedCount = 0
        while let subOff = subIFDQueue.first, subVisitedCount < 6 {
            subIFDQueue.removeFirst()
            subVisitedCount += 1
            _ = scanIFD(at: subOff, isIFD0: false)
        }

        for cand in candidates.sorted(by: { $0.length > $1.length }) {
            if let jpeg = readSlice(handle: handle, offset: cand.offset, count: Int(cand.length), fileSize: fileSize),
               isValidJPEG(jpeg) {
                return (jpeg, tiffOrientation)
            }
        }
        return nil
    }

    private static func decodeEmbeddedJPEG(_ data: Data, tiffOrientation: Int, maxPixelSize: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let embeddedOrientation = (props?[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1

        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else {
            return nil
        }

        if embeddedOrientation == 1 && (2...8).contains(tiffOrientation) {
            let oriented = CIImage(cgImage: cg).oriented(forExifOrientation: Int32(tiffOrientation))
            if oriented.extent.width >= 1, oriented.extent.height >= 1,
               let fixed = Engine.ctx.createCGImage(oriented, from: oriented.extent, format: .RGBA8, colorSpace: Engine.srgb) {
                return fixed
            }
        }
        return cg
    }

    private static func readSlice(handle: FileHandle, offset: UInt64, count: Int, fileSize: UInt64) -> Data? {
        guard count > 0, offset < fileSize, offset + UInt64(count) <= fileSize else { return nil }
        do {
            try handle.seek(toOffset: offset)
            let data = try handle.read(upToCount: count)
            return data?.count == count ? data : nil
        } catch {
            return nil
        }
    }

    private static func isValidJPEG(_ data: Data) -> Bool {
        data.count >= 2 && data[data.startIndex] == 0xFF && data[data.startIndex + 1] == 0xD8
    }

    private static func readUInt16(_ data: Data, at index: Int, littleEndian: Bool) -> UInt16 {
        let b0 = UInt16(data[index])
        let b1 = UInt16(data[index + 1])
        return littleEndian ? (b0 | (b1 << 8)) : ((b0 << 8) | b1)
    }

    private static func readUInt32(_ data: Data, at index: Int, littleEndian: Bool) -> UInt32 {
        let b0 = UInt32(data[index])
        let b1 = UInt32(data[index + 1])
        let b2 = UInt32(data[index + 2])
        let b3 = UInt32(data[index + 3])
        return littleEndian
            ? (b0 | (b1 << 8) | (b2 << 16) | (b3 << 24))
            : ((b0 << 24) | (b1 << 16) | (b2 << 8) | b3)
    }
}
