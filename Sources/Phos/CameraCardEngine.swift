import AppKit
import Darwin
import Foundation
import ImageIO

// MARK: - 机内星标 / 颜色标签 / 保护锁读取引擎（Sony ARW / JPG / HIF 优先，兼容全品牌）

struct EmbeddedCameraMetadata: Equatable, Sendable {
    var rating: Int = 0                 // 0...5
    var rejected: Bool = false
    var colorLabel: ColorLabel = .none
    var picked: Bool = false
    var isCameraProtected: Bool = false // 索尼等机内 C3 保护锁（FAT/exFAT 只读属性或 immutable）
    var ratingSource: String = ""

    var hasAnyStatus: Bool {
        rating > 0 || rejected || colorLabel != .none || picked || isCameraProtected
    }
}

struct FastPhotoMetadata: Equatable, Sendable {
    var embedded = EmbeddedCameraMetadata()
    var cameraModel: String = ""
    var cameraSerial: String = ""
    var lensModel: String = ""
    var dateTimeOriginal: String = ""
    var dateTimeFallback: String = ""
    var pixelWidth: Int = 0
    var pixelHeight: Int = 0
    var orientation: Int = 1
    var focalLength: Double? = nil
    var aperture: Double? = nil
    var iso: Int? = nil
    var binaryFormatSupported: Bool = false

    var orientedPixelSize: CGSize? {
        guard pixelWidth > 0, pixelHeight > 0 else { return nil }
        let swapped = (5...8).contains(orientation)
        return CGSize(
            width: CGFloat(swapped ? pixelHeight : pixelWidth),
            height: CGFloat(swapped ? pixelWidth : pixelHeight)
        )
    }
}

/// 线程安全、无 `DateFormatter` 开销的 EXIF 日期解析器。
enum FastExifDateParser {
    private static let gregorianCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current
        return cal
    }()

    static func parse(_ raw: String) -> (date: Date, day: String)? {
        let bytes = Array(raw.utf8)
        // 至少 19 字节: "YYYY:MM:DD HH:MM:SS"
        var start = 0
        while start < bytes.count && (bytes[start] == 0x20 || bytes[start] == 0x09) {
            start += 1
        }
        guard bytes.count - start >= 19 else { return nil }

        func digit(_ offset: Int) -> Int? {
            let b = bytes[start + offset]
            guard b >= 0x30 && b <= 0x39 else { return nil }
            return Int(b - 0x30)
        }

        func num2(_ offset: Int) -> Int? {
            guard let a = digit(offset), let b = digit(offset + 1) else { return nil }
            return a * 10 + b
        }

        func num4(_ offset: Int) -> Int? {
            guard let a = digit(offset), let b = digit(offset + 1),
                  let c = digit(offset + 2), let d = digit(offset + 3) else { return nil }
            return a * 1000 + b * 100 + c * 10 + d
        }

        let sep1 = bytes[start + 4]
        let sep2 = bytes[start + 7]
        let sep3 = bytes[start + 10]
        let sep4 = bytes[start + 13]
        let sep5 = bytes[start + 16]
        guard (sep1 == 0x3A || sep1 == 0x2D || sep1 == 0x2F),
              (sep2 == 0x3A || sep2 == 0x2D || sep2 == 0x2F),
              (sep3 == 0x20 || sep3 == 0x54 || sep3 == 0x74),
              sep4 == 0x3A, sep5 == 0x3A else {
            return nil
        }

        guard let year = num4(0),
              let month = num2(5),
              let day = num2(8),
              let hour = num2(11),
              let minute = num2(14),
              let second = num2(17) else {
            return nil
        }
        guard (1900...2999).contains(year),
              (1...12).contains(month),
              (1...31).contains(day),
              (0...23).contains(hour),
              (0...59).contains(minute),
              (0...59).contains(second) else {
            return nil
        }

        var comps = DateComponents()
        comps.calendar = gregorianCalendar
        comps.timeZone = gregorianCalendar.timeZone
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        comps.second = second
        guard let date = gregorianCalendar.date(from: comps) else { return nil }
        return (date, formatDay(year: year, month: month, day: day))
    }

    static func dayString(from date: Date) -> String {
        let comps = gregorianCalendar.dateComponents([.year, .month, .day], from: date)
        guard let y = comps.year, let m = comps.month, let d = comps.day else { return "" }
        return formatDay(year: y, month: m, day: d)
    }

    private static func formatDay(year: Int, month: Int, day: Int) -> String {
        let yStr = String(year)
        let mStr = month < 10 ? "0\(month)" : "\(month)"
        let dStr = day < 10 ? "0\(day)" : "\(day)"
        return "\(yStr)-\(mStr)-\(dStr)"
    }
}

struct ScannedPhotoFile: Equatable, Sendable {
    let url: URL
    let fileSize: Int64
    let creationDate: Date?
    let modificationDate: Date?
    let isUserImmutable: Bool?
    let isWritable: Bool?
}

struct CardDirectoryScanResult: Sendable {
    let photos: [ScannedPhotoFile]
    let sidecarMap: [String: URL]
}

struct CardDateFolder: Identifiable, Equatable, Sendable {
    var id: String { day }
    let day: String               // "YYYY-MM-DD" 或 "未归档日期"
    let photoCount: Int
    let totalBytes: Int64
    let protectedCount: Int
    let files: [ScannedPhotoFile]
}

struct CardDateIndex: Sendable {
    let rootURL: URL
    let totalPhotoCount: Int
    let totalBytes: Int64
    let dateFolders: [CardDateFolder] // 最新日期排最前，"未归档日期" 排最后
    let sidecarMap: [String: URL]
    let volumeReadOnly: Bool
}

enum CardDirectoryScanner {
    static let prefetchKeys: [URLResourceKey] = [
        .isRegularFileKey,
        .fileSizeKey,
        .creationDateKey,
        .contentModificationDateKey,
        .isUserImmutableKey,
        .isWritableKey
    ]

    static func scan(rootURL: URL, recursive: Bool) -> CardDirectoryScanResult? {
        let fm = FileManager.default
        let keySet = Set(prefetchKeys)
        var photos: [ScannedPhotoFile] = []
        var sidecarMap: [String: URL] = [:]

        func process(_ fileURL: URL) {
            let name = fileURL.lastPathComponent
            if name.hasPrefix("._") { return }
            let ext = fileURL.pathExtension.lowercased()
            let lowerName = name.lowercased()
            let isSidecar = ext == "xmp" || lowerName.hasSuffix(".rawforge.json")
            let isPhoto = !isSidecar && Engine.browseSet.contains(ext)
            guard isSidecar || isPhoto else { return }

            let rv = try? fileURL.resourceValues(forKeys: keySet)
            if rv?.isRegularFile == false { return }

            if isSidecar {
                sidecarMap[fileURL.standardizedFileURL.path.lowercased()] = fileURL
            } else {
                photos.append(ScannedPhotoFile(
                    url: fileURL,
                    fileSize: Int64(rv?.fileSize ?? 0),
                    creationDate: rv?.creationDate,
                    modificationDate: rv?.contentModificationDate,
                    isUserImmutable: rv?.isUserImmutable,
                    isWritable: rv?.isWritable
                ))
            }
        }

        if recursive {
            guard let enumerator = fm.enumerator(
                at: rootURL,
                includingPropertiesForKeys: prefetchKeys,
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else { return nil }
            for case let fileURL as URL in enumerator {
                if Task.isCancelled { return CardDirectoryScanResult(photos: [], sidecarMap: [:]) }
                process(fileURL)
            }
        } else {
            guard let files = try? fm.contentsOfDirectory(
                at: rootURL,
                includingPropertiesForKeys: prefetchKeys,
                options: [.skipsHiddenFiles]
            ) else { return nil }
            for fileURL in files {
                if Task.isCancelled { return CardDirectoryScanResult(photos: [], sidecarMap: [:]) }
                process(fileURL)
            }
        }

        photos.sort { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
        return CardDirectoryScanResult(photos: photos, sidecarMap: sidecarMap)
    }

    private static let minValidPhotoDate = Date(timeIntervalSince1970: 315_532_800) // 1980-01-01

    static func earlierValidDate(_ a: Date?, _ b: Date?) -> Date? {
        let validA = a.flatMap { $0 >= minValidPhotoDate ? $0 : nil }
        let validB = b.flatMap { $0 >= minValidPhotoDate ? $0 : nil }
        switch (validA, validB) {
        case let (da?, db?): return min(da, db)
        case let (da?, nil): return da
        case let (nil, db?): return db
        case (nil, nil): return nil
        }
    }

    static func quickFilesystemDay(for entry: ScannedPhotoFile) -> String {
        guard let d = earlierValidDate(entry.creationDate, entry.modificationDate) else { return "未归档日期" }
        let s = FastExifDateParser.dayString(from: d)
        return s.isEmpty ? "未归档日期" : s
    }

    static func scanDateIndex(rootURL: URL, recursive: Bool = true) -> CardDateIndex? {
        guard let dirResult = scan(rootURL: rootURL, recursive: recursive) else { return nil }
        if Task.isCancelled { return nil }
        let volumeReadOnly = CameraCardDetector.isReadOnlyVolume(for: rootURL)

        var stemEarliestDate: [String: Date] = [:]
        stemEarliestDate.reserveCapacity(dirResult.photos.count)
        for entry in dirResult.photos {
            guard let d = earlierValidDate(entry.creationDate, entry.modificationDate) else { continue }
            let key = CardImportEngine.pairedStemKey(for: entry.url)
            if let existing = stemEarliestDate[key] {
                if d < existing { stemEarliestDate[key] = d }
            } else {
                stemEarliestDate[key] = d
            }
        }

        struct Bucket {
            var totalBytes: Int64 = 0
            var protectedCount: Int = 0
            var files: [ScannedPhotoFile] = []
        }

        var buckets: [String: Bucket] = [:]
        var grandTotalBytes: Int64 = 0

        for entry in dirResult.photos {
            let key = CardImportEngine.pairedStemKey(for: entry.url)
            let day: String
            if let d = stemEarliestDate[key] ?? earlierValidDate(entry.creationDate, entry.modificationDate) {
                let formatted = FastExifDateParser.dayString(from: d)
                day = formatted.isEmpty ? "未归档日期" : formatted
            } else {
                day = "未归档日期"
            }

            let isProtected: Bool
            if entry.isUserImmutable == true {
                isProtected = true
            } else if !volumeReadOnly && entry.isWritable == false {
                isProtected = CameraRatingReader.posixHasNoWriteBits(path: entry.url.path)
            } else {
                isProtected = false
            }

            var b = buckets[day] ?? Bucket()
            b.totalBytes += entry.fileSize
            if isProtected { b.protectedCount += 1 }
            b.files.append(entry)
            buckets[day] = b
            grandTotalBytes += entry.fileSize
        }

        let sortedDays = buckets.keys.sorted { lhs, rhs in
            if lhs == "未归档日期" { return false }
            if rhs == "未归档日期" { return true }
            return lhs > rhs
        }

        let dateFolders = sortedDays.compactMap { day -> CardDateFolder? in
            guard let b = buckets[day] else { return nil }
            return CardDateFolder(
                day: day,
                photoCount: b.files.count,
                totalBytes: b.totalBytes,
                protectedCount: b.protectedCount,
                files: b.files
            )
        }

        return CardDateIndex(
            rootURL: rootURL,
            totalPhotoCount: dirResult.photos.count,
            totalBytes: grandTotalBytes,
            dateFolders: dateFolders,
            sidecarMap: dirResult.sidecarMap,
            volumeReadOnly: volumeReadOnly
        )
    }

    static func loadSidecarIfIndexed(for imageURL: URL, sidecarMap: [String: URL], cameraModel: String) -> Sidecar? {
        guard !sidecarMap.isEmpty else { return nil }

        let modernKey = SidecarStore.url(for: imageURL).standardizedFileURL.path.lowercased()
        if let scURL = sidecarMap[modernKey] {
            if let data = try? Data(contentsOf: scURL),
               let sc = try? JSONDecoder().decode(Sidecar.self, from: data) {
                return sc
            }
        } else {
            let legacyKey = imageURL.deletingPathExtension()
                .appendingPathExtension("rawforge.json")
                .standardizedFileURL.path.lowercased()
            if let scURL = sidecarMap[legacyKey],
               let data = try? Data(contentsOf: scURL),
               let sc = try? JSONDecoder().decode(Sidecar.self, from: data) {
                return sc
            }
        }

        let xmpBaseKey = imageURL.deletingPathExtension().appendingPathExtension("xmp").standardizedFileURL.path.lowercased()
        let xmpExtKey = imageURL.appendingPathExtension("xmp").standardizedFileURL.path.lowercased()
        if let xmpURL = sidecarMap[xmpExtKey] ?? sidecarMap[xmpBaseKey],
           let data = try? Data(contentsOf: xmpURL),
           data.count <= 8 * 1024 * 1024,
           let meta = XMPSidecar.parse(data: data) {
            return meta.toSidecar(cameraModel: cameraModel)
        }
        return nil
    }
}

enum CameraRatingReader {
    /// 读取照片文件内嵌星标、拒绝标记、色标、保护锁与常用 EXIF（单次头文件读取 + 仅对非标准格式兜底 ImageIO）。
    static func readFastMetadata(
        url: URL,
        knownFileSize: UInt64? = nil,
        preFetchedImmutable: Bool? = nil,
        preFetchedWritable: Bool? = nil,
        volumeReadOnly: Bool? = nil,
        needDimensions: Bool = false,
        cgSource: CGImageSource? = nil,
        existingProperties: [String: Any]? = nil
    ) -> FastPhotoMetadata {
        var result = FastPhotoMetadata()
        result.embedded.isCameraProtected = detectCameraProtection(
            url: url,
            preFetchedImmutable: preFetchedImmutable,
            preFetchedWritable: preFetchedWritable,
            volumeReadOnly: volumeReadOnly
        )

        let ext = url.pathExtension.lowercased()
        if ["arw", "sr2", "srf", "nef", "nrw", "cr2", "dng", "orf", "ori", "rw2", "rwl", "pef", "tif", "tiff"].contains(ext) {
            parseTIFFFile(url: url, knownFileSize: knownFileSize, needDimensions: needDimensions, into: &result)
        } else if ["jpg", "jpeg", "jpe", "jfif"].contains(ext) {
            parseJPEGFile(url: url, knownFileSize: knownFileSize, needDimensions: needDimensions, into: &result)
        } else if ["hif", "heic", "heif", "avif", "cr3"].contains(ext) {
            parseISOBMFFFile(url: url, knownFileSize: knownFileSize, needDimensions: needDimensions, into: &result)
        } else if ext == "raf" {
            parseRAFFile(url: url, knownFileSize: knownFileSize, needDimensions: needDimensions, into: &result)
        }

        // 仅当格式未被二进制直读覆盖（非标准/小众格式）且尚未拿到星标/色标时，才走 ImageIO 元数据兜底
        if !result.binaryFormatSupported
            && result.embedded.rating == 0
            && !result.embedded.rejected
            && result.embedded.colorLabel == .none {
            let src = cgSource ?? CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
            if let src {
                readFromImageIOMetadata(src: src, existingProperties: existingProperties, into: &result.embedded)
            }
        }
        return result
    }

    static func normalizeCameraSerial(_ raw: String) -> String {
        var cleaned = raw.replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "" }
        let lower = cleaned.lowercased()
        if ["n/a", "na", "none", "null", "unknown", "-", "--"].contains(lower) {
            return ""
        }
        if cleaned.allSatisfy({ $0 == "0" }) {
            return ""
        }
        if cleaned.count > 64 {
            cleaned = String(cleaned.prefix(64))
        }
        return cleaned
    }

    static func extractImageIOSerialNumber(from properties: [String: Any]) -> String {
        let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any]
        let exifAux = properties[kCGImagePropertyExifAuxDictionary as String] as? [String: Any]
        let dng = properties[kCGImagePropertyDNGDictionary as String] as? [String: Any]
        let canon = properties[kCGImagePropertyMakerCanonDictionary as String] as? [String: Any]
        let nikon = properties[kCGImagePropertyMakerNikonDictionary as String] as? [String: Any]
        let candidates: [Any?] = [
            exif?[kCGImagePropertyExifBodySerialNumber as String],
            exif?["BodySerialNumber"],
            exifAux?[kCGImagePropertyExifAuxSerialNumber as String],
            exifAux?["SerialNumber"],
            dng?[kCGImagePropertyDNGCameraSerialNumber as String],
            dng?["CameraSerialNumber"],
            canon?[kCGImagePropertyMakerCanonCameraSerialNumber as String],
            canon?["SerialNumber"],
            nikon?[kCGImagePropertyMakerNikonCameraSerialNumber as String],
            nikon?["SerialNumber"]
        ]
        for val in candidates {
            if let str = val as? String {
                let norm = normalizeCameraSerial(str)
                if !norm.isEmpty { return norm }
            } else if let num = val as? NSNumber {
                let norm = normalizeCameraSerial(num.stringValue)
                if !norm.isEmpty { return norm }
            }
        }
        return ""
    }

    /// 读取照片文件内嵌星标、拒绝标记、色标与机内保护锁（极速零解码）。
    static func read(url: URL, cgSource: CGImageSource? = nil, volumeReadOnly: Bool? = nil) -> EmbeddedCameraMetadata {
        readFastMetadata(
            url: url,
            volumeReadOnly: volumeReadOnly,
            needDimensions: false,
            cgSource: cgSource
        ).embedded
    }

    /// 检查相机机内保护锁定标志：macOS 映射 FAT32/exFAT ReadOnly 为 `isUserImmutable`，
    /// 若卷宗可写但文件 POSIX 缺少写权限也视为机内保护；物理只读卡不误判全部文件为锁定。
    static func detectCameraProtection(
        url: URL,
        preFetchedImmutable: Bool? = nil,
        preFetchedWritable: Bool? = nil,
        volumeReadOnly: Bool? = nil
    ) -> Bool {
        if preFetchedImmutable == true {
            return true
        }
        if preFetchedWritable == true {
            return false
        }

        var resolvedVolRO = volumeReadOnly
        if preFetchedImmutable == nil {
            let keys: Set<URLResourceKey> = volumeReadOnly == nil
                ? [.isUserImmutableKey, .volumeIsReadOnlyKey]
                : [.isUserImmutableKey]
            let rv = try? url.resourceValues(forKeys: keys)
            if rv?.isUserImmutable == true {
                return true
            }
            if resolvedVolRO == nil {
                resolvedVolRO = rv?.volumeIsReadOnly
            }
        }

        let volRO: Bool
        if let resolvedVolRO {
            volRO = resolvedVolRO
        } else {
            volRO = (try? url.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) ?? false
        }
        if !volRO && posixHasNoWriteBits(path: url.path) {
            return true
        }
        return false
    }

    static func posixHasNoWriteBits(path: String) -> Bool {
        let statFn: (UnsafePointer<CChar>?, UnsafeMutablePointer<Darwin.stat>?) -> Int32 = stat
        var st = Darwin.stat()
        return path.withCString { statFn($0, &st) } == 0 && (Int(st.st_mode) & 0o222) == 0
    }

    // MARK: - 轻量 POSIX 切片读取器（64 KB 头部预读 + 按需 pread）

    private final class BinaryFileReader {
        private var fd: Int32
        let fileSize: UInt64
        let prefix: Data

        init?(url: URL, initialBytes: Int = 65_536, knownFileSize: UInt64? = nil) {
            let opened = url.path.withCString { Darwin.open($0, O_RDONLY) }
            guard opened >= 0 else { return nil }

            let sz: UInt64
            if let knownFileSize, knownFileSize > 0 {
                sz = knownFileSize
            } else {
                var st = Darwin.stat()
                guard Darwin.fstat(opened, &st) == 0, st.st_size >= 0 else {
                    Darwin.close(opened)
                    return nil
                }
                sz = UInt64(st.st_size)
            }

            let headLen = min(Int(min(sz, UInt64(initialBytes))), initialBytes)
            var head = Data()
            if headLen > 0 {
                var buffer = [UInt8](repeating: 0, count: headLen)
                let bytesRead = buffer.withUnsafeMutableBytes { raw -> Int in
                    guard let base = raw.baseAddress else { return -1 }
                    var total = 0
                    while total < headLen {
                        let n = Darwin.pread(opened, base.advanced(by: total), headLen - total, off_t(total))
                        if n > 0 {
                            total += n
                        } else if n == -1 && errno == EINTR {
                            continue
                        } else {
                            break
                        }
                    }
                    return total
                }
                if bytesRead > 0 {
                    head = Data(buffer.prefix(bytesRead))
                }
            }

            self.fd = opened
            self.fileSize = sz
            self.prefix = head
        }

        deinit {
            close()
        }

        func close() {
            if fd >= 0 {
                Darwin.close(fd)
                fd = -1
            }
        }

        func readSlice(offset: UInt64, length: Int) -> Data? {
            guard length > 0, offset < fileSize else { return nil }
            let clamped = Int(min(UInt64(length), fileSize - offset))
            guard clamped > 0 else { return nil }
            if offset + UInt64(clamped) <= UInt64(prefix.count) {
                let start = Int(offset)
                return prefix.subdata(in: start..<(start + clamped))
            }
            guard fd >= 0 else { return nil }
            var buffer = [UInt8](repeating: 0, count: clamped)
            let bytesRead = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                var total = 0
                while total < clamped {
                    let n = Darwin.pread(fd, base.advanced(by: total), clamped - total, off_t(offset + UInt64(total)))
                    if n > 0 {
                        total += n
                    } else if n == -1 && errno == EINTR {
                        continue
                    } else {
                        break
                    }
                }
                return total
            }
            guard bytesRead > 0 else { return nil }
            return Data(buffer.prefix(bytesRead))
        }
    }

    // MARK: - TIFF / ARW / NEF / CR2 / DNG 二进制解析

    private static func isValidTIFFHeader(_ data: Data, at offset: Int) -> Bool {
        guard offset >= data.startIndex, offset + 8 <= data.endIndex else { return false }
        let b0 = data[offset]
        let b1 = data[offset + 1]
        let b2 = data[offset + 2]
        let b3 = data[offset + 3]
        let magic: UInt16
        if b0 == 0x49 && b1 == 0x49 {
            magic = UInt16(b2) | (UInt16(b3) << 8)
        } else if b0 == 0x4D && b1 == 0x4D {
            magic = (UInt16(b2) << 8) | UInt16(b3)
        } else {
            return false
        }
        return magic == 0x002A || magic == 0x0055 || magic == 0x4F52 || magic == 0x5352
    }

    private static func parseTIFFFile(
        url: URL,
        knownFileSize: UInt64?,
        needDimensions: Bool,
        into out: inout FastPhotoMetadata
    ) {
        guard let reader = BinaryFileReader(url: url, initialBytes: 65_536, knownFileSize: knownFileSize) else { return }
        defer { reader.close() }
        parseTIFFUsingReader(baseOffset: 0, reader: reader, needDimensions: needDimensions, into: &out)
    }

    /// 供单元测试和内嵌 Exif 数据块直接调用。
    static func parseTIFFData(_ data: Data, into out: inout EmbeddedCameraMetadata) {
        var fast = FastPhotoMetadata()
        fast.embedded = out
        parseTIFFData(data, needDimensions: false, into: &fast)
        out = fast.embedded
    }

    private static func parseTIFFData(_ data: Data, needDimensions: Bool, into out: inout FastPhotoMetadata) {
        guard data.count >= 8 else { return }
        parseTIFFCore(
            readAt: { offset, length in
                let off = Int(offset)
                guard off >= 0, off < data.count else { return nil }
                let end = min(data.count, off + length)
                return data.subdata(in: off..<end)
            },
            fileLength: UInt64(data.count),
            inlineLimit: UInt64(data.count),
            needDimensions: needDimensions,
            into: &out
        )
    }

    private static func parseTIFFUsingReader(
        baseOffset: UInt64,
        reader: BinaryFileReader,
        needDimensions: Bool,
        into out: inout FastPhotoMetadata
    ) {
        let prefixLimit = UInt64(reader.prefix.count)
        let inlineLimit = prefixLimit > baseOffset ? (prefixLimit - baseOffset) : 0
        parseTIFFCore(
            readAt: { offset, length in
                reader.readSlice(offset: baseOffset + offset, length: length)
            },
            fileLength: reader.fileSize >= baseOffset ? (reader.fileSize - baseOffset) : 0,
            inlineLimit: inlineLimit,
            needDimensions: needDimensions,
            into: &out
        )
    }

    private static func parseTIFFCore(
        readAt: (_ offset: UInt64, _ length: Int) -> Data?,
        fileLength: UInt64,
        inlineLimit: UInt64,
        needDimensions: Bool,
        into out: inout FastPhotoMetadata
    ) {
        guard let header = readAt(0, 8), header.count >= 8 else { return }
        let littleEndian: Bool
        if header[0] == 0x49 && header[1] == 0x49 {
            littleEndian = true
        } else if header[0] == 0x4D && header[1] == 0x4D {
            littleEndian = false
        } else {
            return
        }

        func u16(_ d: Data, _ i: Int) -> UInt16 {
            guard i >= 0, i + 1 < d.count else { return 0 }
            let b0 = UInt16(d[d.startIndex + i])
            let b1 = UInt16(d[d.startIndex + i + 1])
            return littleEndian ? (b0 | (b1 << 8)) : ((b0 << 8) | b1)
        }

        func u32(_ d: Data, _ i: Int) -> UInt32 {
            guard i >= 0, i + 3 < d.count else { return 0 }
            let b0 = UInt32(d[d.startIndex + i])
            let b1 = UInt32(d[d.startIndex + i + 1])
            let b2 = UInt32(d[d.startIndex + i + 2])
            let b3 = UInt32(d[d.startIndex + i + 3])
            return littleEndian
                ? (b0 | (b1 << 8) | (b2 << 16) | (b3 << 24))
                : ((b0 << 24) | (b1 << 16) | (b2 << 8) | b3)
        }

        func readUnsignedInt(type: UInt16, count: UInt32, table: Data, base: Int) -> Int? {
            guard count >= 1 else { return nil }
            if type == 3 {
                return Int(u16(table, base + 8))
            } else if type == 4 {
                return Int(u32(table, base + 8))
            }
            return nil
        }

        func readASCIIString(type: UInt16, count: UInt32, table: Data, base: Int) -> String? {
            guard (type == 2 || type == 1 || type == 7), count > 0, count <= 512 else { return nil }
            let byteCount = Int(count)
            let rawBytes: Data
            if byteCount <= 4 {
                guard base + 8 + byteCount <= table.count else { return nil }
                rawBytes = table.subdata(in: (base + 8)..<(base + 8 + byteCount))
            } else {
                let offset = UInt64(u32(table, base + 8))
                guard offset >= 8, offset < fileLength, let slice = readAt(offset, byteCount) else { return nil }
                rawBytes = slice
            }
            let trimmedData: Data
            if let zeroIdx = rawBytes.firstIndex(of: 0) {
                trimmedData = rawBytes.subdata(in: rawBytes.startIndex..<zeroIdx)
            } else {
                trimmedData = rawBytes
            }
            guard !trimmedData.isEmpty else { return nil }
            let str = String(data: trimmedData, encoding: .utf8) ?? String(data: trimmedData, encoding: .isoLatin1)
            let clean = str?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return clean.isEmpty ? nil : clean
        }

        func readRational(type: UInt16, count: UInt32, table: Data, base: Int) -> Double? {
            guard count >= 1, type == 5 || type == 10 else { return nil }
            let offset = UInt64(u32(table, base + 8))
            guard offset >= 8, offset + 8 <= fileLength, let slice = readAt(offset, 8), slice.count >= 8 else {
                return nil
            }
            if type == 5 {
                let num = u32(slice, 0)
                let den = u32(slice, 4)
                guard den > 0 else { return nil }
                return Double(num) / Double(den)
            } else {
                let num = Int32(bitPattern: u32(slice, 0))
                let den = Int32(bitPattern: u32(slice, 4))
                guard den != 0 else { return nil }
                return Double(num) / Double(den)
            }
        }

        let magic = u16(header, 2)
        // 0x002A 标准 TIFF / ARW / CR2 / NEF / DNG，0x0055 松下 RW2，0x4F52 / 0x5352 奥林巴斯 ORF
        guard magic == 0x002A || magic == 0x0055 || magic == 0x4F52 || magic == 0x5352 else { return }
        out.binaryFormatSupported = true

        let firstIFD = UInt64(u32(header, 4))
        guard firstIFD >= 8, firstIFD < fileLength else { return }

        var explicitRating: Int? = nil
        var explicitRejected = false
        var percentRating: Int? = nil
        var exifPixelW = 0
        var exifPixelH = 0
        var bestIFDW = 0
        var bestIFDH = 0
        var deferredSubIFDs: [UInt64] = []

        var visited = Set<UInt64>()
        var queue: [UInt64] = [firstIFD]
        var ifdChainRemaining = 2

        func processQueue(maxVisited: Int) {
            while !queue.isEmpty && visited.count < maxVisited {
                let offset = queue.removeFirst()
                guard offset >= 8, offset + 2 <= fileLength, visited.insert(offset).inserted else { continue }
                guard let countData = readAt(offset, 2), countData.count == 2 else { continue }
                let entryCount = Int(u16(countData, 0))
                guard entryCount > 0, entryCount <= 512 else { continue }

                let tableBytes = entryCount * 12 + 4
                guard let table = readAt(offset + 2, tableBytes), table.count >= entryCount * 12 else { continue }
                let isRootIFD = (offset == firstIFD)
                var ifdW = 0
                var ifdH = 0

                for idx in 0..<entryCount {
                    let base = idx * 12
                    let tag = u16(table, base)
                    let type = u16(table, base + 2)
                    let count = u32(table, base + 4)

                    switch tag {
                    case 0x4746: // Rating (SHORT / SSHORT / LONG / SLONG)
                        if type == 8 || type == 3 {
                            let raw16 = u16(table, base + 8)
                            let signed16 = Int(Int16(bitPattern: raw16))
                            if signed16 == -1 || (type == 3 && raw16 == 0xFFFF) {
                                explicitRejected = true
                            } else if (1...5).contains(signed16) {
                                explicitRating = signed16
                                if out.embedded.ratingSource.isEmpty { out.embedded.ratingSource = "tiff-0x4746" }
                            }
                        } else if type == 9 || type == 4 {
                            let signed32 = Int(Int32(bitPattern: u32(table, base + 8)))
                            if signed32 == -1 {
                                explicitRejected = true
                            } else if (1...5).contains(signed32) {
                                explicitRating = signed32
                                if out.embedded.ratingSource.isEmpty { out.embedded.ratingSource = "tiff-0x4746" }
                            }
                        }

                    case 0x4749: // RatingPercent (Windows / Sony / Nikon 1/25/50/75/99)
                        let pct: Int
                        if type == 8 || type == 3 {
                            pct = Int(Int16(bitPattern: u16(table, base + 8)))
                        } else if type == 9 || type == 4 {
                            pct = Int(Int32(bitPattern: u32(table, base + 8)))
                        } else {
                            pct = 0
                        }
                        if let mapped = ratingFromPercent(pct), percentRating == nil {
                            percentRating = mapped
                        }

                    case 0x02BC: // 700 XMLPacket (内嵌 XMP)
                        let byteLen = Int(min(count, 2_097_152))
                        if byteLen >= 20 {
                            let dataOffset = UInt64(u32(table, base + 8))
                            if let xmpData = readAt(dataOffset, byteLen) {
                                extractEmbeddedXMP(from: xmpData, into: &out.embedded, sourceTag: "tiff-xmp")
                                if out.cameraSerial.isEmpty {
                                    let s = extractCameraSerialFromXMP(from: xmpData)
                                    if !s.isEmpty { out.cameraSerial = s }
                                }
                            }
                        }

                    case 0x0110: // Model
                        if out.cameraModel.isEmpty, let model = readASCIIString(type: type, count: count, table: table, base: base) {
                            out.cameraModel = model
                        }

                    case 0xA431, 0xC62F: // BodySerialNumber / CameraSerialNumber
                        if out.cameraSerial.isEmpty {
                            let raw = readASCIIString(type: type, count: count, table: table, base: base)
                                ?? readUnsignedInt(type: type, count: count, table: table, base: base).map { String($0) }
                            if let raw {
                                let clean = normalizeCameraSerial(raw)
                                if !clean.isEmpty { out.cameraSerial = clean }
                            }
                        }

                    case 0x0112: // Orientation (仅采用主图 IFD0，不被缩略图 IFD1 覆盖)
                        if isRootIFD, let ori = readUnsignedInt(type: type, count: count, table: table, base: base),
                           (1...8).contains(ori) {
                            out.orientation = ori
                        }

                    case 0x0132: // DateTime
                        if out.dateTimeFallback.isEmpty, let dt = readASCIIString(type: type, count: count, table: table, base: base) {
                            out.dateTimeFallback = dt
                        }

                    case 0x9003: // DateTimeOriginal
                        if out.dateTimeOriginal.isEmpty, let dt = readASCIIString(type: type, count: count, table: table, base: base) {
                            out.dateTimeOriginal = dt
                        }

                    case 0xA434: // LensModel
                        if out.lensModel.isEmpty, let lens = readASCIIString(type: type, count: count, table: table, base: base) {
                            out.lensModel = lens
                        }

                    case 0x920A: // FocalLength
                        if out.focalLength == nil, let fl = readRational(type: type, count: count, table: table, base: base), fl > 0 {
                            out.focalLength = fl
                        }

                    case 0x829D: // FNumber
                        if out.aperture == nil, let fn = readRational(type: type, count: count, table: table, base: base), fn > 0 {
                            out.aperture = fn
                        }

                    case 0x8827: // ISOSpeedRatings
                        if out.iso == nil, count >= 1 {
                            if type == 3 {
                                if count == 1 {
                                    let v = Int(u16(table, base + 8))
                                    if v > 0 { out.iso = v }
                                } else if count == 2 {
                                    let v0 = Int(u16(table, base + 8))
                                    let v1 = Int(u16(table, base + 10))
                                    let picked = v0 > 0 ? v0 : v1
                                    if picked > 0 { out.iso = picked }
                                } else {
                                    let off = UInt64(u32(table, base + 8))
                                    let readCnt = min(Int(count), 4)
                                    if off >= 8, off < fileLength, let slice = readAt(off, readCnt * 2) {
                                        for i in 0..<(slice.count / 2) {
                                            let v = Int(u16(slice, i * 2))
                                            if v > 0 {
                                                out.iso = v
                                                break
                                            }
                                        }
                                    }
                                }
                            } else if type == 4 && count == 1 {
                                let v = Int(u32(table, base + 8))
                                if v > 0 { out.iso = v }
                            }
                        }

                    case 0xA002: // ExifPixelXDimension
                        if needDimensions, let w = readUnsignedInt(type: type, count: count, table: table, base: base), w > 0 {
                            exifPixelW = w
                        }

                    case 0xA003: // ExifPixelYDimension
                        if needDimensions, let h = readUnsignedInt(type: type, count: count, table: table, base: base), h > 0 {
                            exifPixelH = h
                        }

                    case 0x0100: // ImageWidth
                        if needDimensions, let w = readUnsignedInt(type: type, count: count, table: table, base: base), w > 0 {
                            ifdW = w
                        }

                    case 0x0101: // ImageLength
                        if needDimensions, let h = readUnsignedInt(type: type, count: count, table: table, base: base), h > 0 {
                            ifdH = h
                        }

                    case 0x8769: // ExifIFD
                        let subOff = UInt64(u32(table, base + 8))
                        if subOff >= 8 && subOff < fileLength {
                            queue.append(subOff)
                        }

                    case 0x014A: // SubIFDs
                        if count == 1 {
                            let subOff = UInt64(u32(table, base + 8))
                            if subOff >= 8 && subOff < fileLength {
                                if subOff < inlineLimit { queue.append(subOff) }
                                else { deferredSubIFDs.append(subOff) }
                            }
                        } else if count > 1 && count <= 8 {
                            let listOff = UInt64(u32(table, base + 8))
                            if let subData = readAt(listOff, Int(count) * 4) {
                                for sIdx in 0..<Int(count) where (sIdx * 4 + 3) < subData.count {
                                    let subOff = UInt64(u32(subData, sIdx * 4))
                                    if subOff >= 8 && subOff < fileLength {
                                        if subOff < inlineLimit { queue.append(subOff) }
                                        else { deferredSubIFDs.append(subOff) }
                                    }
                                }
                            }
                        }

                    default:
                        break
                    }
                }

                if needDimensions && ifdW > 0 && ifdH > 0 {
                    let newArea = Int64(ifdW) * Int64(ifdH)
                    let curArea = Int64(bestIFDW) * Int64(bestIFDH)
                    if newArea > curArea {
                        bestIFDW = ifdW
                        bestIFDH = ifdH
                    }
                }

                // 链式下一 IFD（如 IFD1）
                if ifdChainRemaining > 0, table.count >= entryCount * 12 + 4 {
                    let nextIFD = UInt64(u32(table, entryCount * 12))
                    if nextIFD >= 8 && nextIFD < fileLength {
                        ifdChainRemaining -= 1
                        queue.append(nextIFD)
                    }
                }
            }
        }

        processQueue(maxVisited: 16)

        // 仅当需要尺寸且 ExifPixelX/Y 未给出、且当前最大维度不足（如缩略图尺寸）时，才延迟跳转盘外 SubIFD
        if needDimensions && (exifPixelW == 0 || exifPixelH == 0) && max(bestIFDW, bestIFDH) < 1000 && !deferredSubIFDs.isEmpty {
            queue.append(contentsOf: deferredSubIFDs)
            processQueue(maxVisited: 24)
        }

        if needDimensions {
            if exifPixelW > 0 && exifPixelH > 0 {
                out.pixelWidth = exifPixelW
                out.pixelHeight = exifPixelH
            } else if bestIFDW > 0 && bestIFDH > 0 {
                out.pixelWidth = bestIFDW
                out.pixelHeight = bestIFDH
            }
        }

        // 优先级：内嵌 XMP > TIFF 0x4746 Rating > TIFF 0x4749 RatingPercent
        if !out.embedded.rejected && out.embedded.rating == 0 {
            if explicitRejected {
                out.embedded.rejected = true
                if out.embedded.ratingSource.isEmpty { out.embedded.ratingSource = "tiff-0x4746-reject" }
            } else if let explicitRating {
                out.embedded.rating = explicitRating
                if out.embedded.ratingSource.isEmpty { out.embedded.ratingSource = "tiff-0x4746" }
            } else if let percentRating {
                out.embedded.rating = percentRating
                if out.embedded.ratingSource.isEmpty { out.embedded.ratingSource = "tiff-0x4749" }
            }
        }
    }

    static func ratingFromPercent(_ percent: Int) -> Int? {
        guard percent > 0 else { return nil }
        switch percent {
        case 1...12: return 1
        case 13...37: return 2
        case 38...62: return 3
        case 63...87: return 4
        default: return 5
        }
    }

    // MARK: - JPEG APP1 (Exif + XMP) + SOF 尺寸

    private static func parseJPEGFile(
        url: URL,
        knownFileSize: UInt64?,
        needDimensions: Bool,
        into out: inout FastPhotoMetadata
    ) {
        guard let reader = BinaryFileReader(url: url, initialBytes: 65_536, knownFileSize: knownFileSize) else { return }
        defer { reader.close() }
        parseJPEGUsingReader(
            baseOffset: 0,
            maxOffset: reader.fileSize,
            reader: reader,
            needDimensions: needDimensions,
            preferSOFDimensions: true,
            into: &out
        )
    }

    private static func parseJPEGUsingReader(
        baseOffset: UInt64,
        maxOffset: UInt64,
        reader: BinaryFileReader,
        needDimensions: Bool,
        preferSOFDimensions: Bool = true,
        into out: inout FastPhotoMetadata
    ) {
        guard let soi = reader.readSlice(offset: baseOffset, length: 2),
              soi.count == 2, soi[0] == 0xFF, soi[1] == 0xD8 else { return }
        out.binaryFormatSupported = true

        // JPEG SOF* markers encode actual frame pixel dimensions (excludes 0xC4 DHT, 0xC8 JPG, 0xCC DAC).
        let sofMarkers: Set<UInt8> = [
            0xC0, 0xC1, 0xC2, 0xC3, 0xC5, 0xC6, 0xC7,
            0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF
        ]
        var sofWidth = 0
        var sofHeight = 0

        var pos = baseOffset + 2
        var steps = 0
        while pos + 2 <= maxOffset && steps < 128 {
            steps += 1
            guard let hdr = reader.readSlice(offset: pos, length: 4), hdr.count >= 2 else { break }
            if hdr[0] != 0xFF { break }
            var idx = 1
            while idx < hdr.count && hdr[idx] == 0xFF {
                pos += 1
                idx += 1
            }
            guard let mk = reader.readSlice(offset: pos, length: 2), mk.count == 2 else { break }
            let marker = mk[1]
            pos += 2

            if marker == 0xDA || marker == 0xD9 || marker == 0x00 {
                break // SOS / EOI
            }
            if (0xD0...0xD8).contains(marker) || marker == 0x01 {
                continue
            }

            guard let lenBytes = reader.readSlice(offset: pos, length: 2), lenBytes.count == 2 else { break }
            let segLen = (Int(lenBytes[0]) << 8) | Int(lenBytes[1])
            guard segLen >= 2 else { break }
            let payloadOffset = pos + 2
            let payloadLen = min(segLen - 2, 2_097_152)

            if marker == 0xE1 && payloadLen > 6,
               let payload = reader.readSlice(offset: payloadOffset, length: payloadLen) {
                let exifPrefix = Data([0x45, 0x78, 0x69, 0x66, 0x00, 0x00]) // "Exif\0\0"
                let xmpPrefix = Data("http://ns.adobe.com/xap/1.0/\0".utf8)
                if payload.starts(with: exifPrefix) && payload.count > 14 {
                    var tiffMeta = FastPhotoMetadata()
                    parseTIFFData(payload.subdata(in: 6..<payload.count), needDimensions: needDimensions, into: &tiffMeta)
                    mergeFastMetadata(from: tiffMeta, into: &out)
                } else if payload.starts(with: xmpPrefix) && payload.count > xmpPrefix.count {
                    let xmpSlice = payload.subdata(in: xmpPrefix.count..<payload.count)
                    extractEmbeddedXMP(from: xmpSlice, into: &out.embedded, sourceTag: "jpeg-xmp")
                    if out.cameraSerial.isEmpty {
                        let s = extractCameraSerialFromXMP(from: xmpSlice)
                        if !s.isEmpty { out.cameraSerial = s }
                    }
                }
            } else if needDimensions && sofWidth == 0
                        && sofMarkers.contains(marker)
                        && payloadLen >= 5,
                      let sof = reader.readSlice(offset: payloadOffset, length: 5), sof.count >= 5 {
                let h = (Int(sof[1]) << 8) | Int(sof[2])
                let w = (Int(sof[3]) << 8) | Int(sof[4])
                if w > 0 && h > 0 {
                    sofWidth = w
                    sofHeight = h
                }
            }
            pos += UInt64(segLen)
        }

        if needDimensions && sofWidth > 0 && sofHeight > 0
            && (preferSOFDimensions || out.pixelWidth == 0 || out.pixelHeight == 0) {
            out.pixelWidth = sofWidth
            out.pixelHeight = sofHeight
        }
    }

    // MARK: - ISOBMFF (Sony .HIF / .HEIC / .CR3 / .AVIF)

    private static func parseISOBMFFFile(
        url: URL,
        knownFileSize: UInt64?,
        needDimensions: Bool,
        into out: inout FastPhotoMetadata
    ) {
        guard let reader = BinaryFileReader(url: url, initialBytes: 65_536, knownFileSize: knownFileSize) else { return }
        defer { reader.close() }

        let fileSize = reader.fileSize
        var pos: UInt64 = 0
        var boxSteps = 0

        while pos + 8 <= fileSize && boxSteps < 64 {
            boxSteps += 1
            guard let hdr = reader.readSlice(offset: pos, length: 16), hdr.count >= 8 else { break }

            // 若遇到非标准 box 头（如早期合成夹具在 ftyp 后直接附带原始 Exif\0\0），对缓冲剩余区域兜底
            guard isPrintableFourCC(hdr, at: 4) else {
                scanISOBMFFRawSlice(reader: reader, fromOffset: pos, needDimensions: needDimensions, into: &out)
                break
            }

            let rawSize = u32BE(hdr, 0)
            let boxType = fourCCString(hdr, at: 4)
            let headerLen: UInt64
            let boxSize: UInt64
            if rawSize == 1 {
                guard hdr.count >= 16 else { break }
                headerLen = 16
                boxSize = u64BE(hdr, 8)
            } else if rawSize == 0 {
                headerLen = 8
                boxSize = fileSize - pos
            } else {
                headerLen = 8
                boxSize = UInt64(rawSize)
            }

            guard boxSize >= headerLen, pos + boxSize <= fileSize else {
                scanISOBMFFRawSlice(reader: reader, fromOffset: pos, needDimensions: needDimensions, into: &out)
                break
            }

            let payloadOffset = pos + headerLen
            let payloadLen = boxSize - headerLen

            switch boxType {
            case "ftyp":
                out.binaryFormatSupported = true

            case "meta":
                if payloadLen >= 4 && payloadLen <= 1_048_576,
                   let metaData = reader.readSlice(offset: payloadOffset, length: Int(payloadLen)) {
                    parseISOBMFFMetaBox(
                        metaData,
                        metaPayloadFileOffset: payloadOffset,
                        reader: reader,
                        needDimensions: needDimensions,
                        into: &out
                    )
                }

            case "uuid":
                if payloadLen >= 16 && payloadLen <= 524_288,
                   let uuidData = reader.readSlice(offset: payloadOffset, length: Int(payloadLen)) {
                    parseISOBMFFContainerOrUUID(uuidData, needDimensions: needDimensions, depth: 0, into: &out)
                }

            case "moov":
                if payloadLen >= 8 && payloadLen <= 1_048_576,
                   let moovData = reader.readSlice(offset: payloadOffset, length: Int(payloadLen)) {
                    parseISOBMFFContainerOrUUID(moovData, needDimensions: needDimensions, depth: 0, into: &out)
                }

            case "mdat", "free", "skip", "wide":
                break // 直接跳过大块像素数据与空白填充

            default:
                break
            }

            pos += boxSize
        }
    }

    private struct ISOBMFFExtent {
        let fileOffset: UInt64
        let length: UInt64
    }

    private enum ISOBMFFProperty {
        case other
        case ispe(width: Int, height: Int)
        case irot(angleCode: Int)
    }

    private static func parseISOBMFFMetaBox(
        _ metaData: Data,
        metaPayloadFileOffset: UInt64,
        reader: BinaryFileReader,
        needDimensions: Bool,
        into out: inout FastPhotoMetadata
    ) {
        // 标准 meta 为 FullBox（4 字节 version+flags）；若前 4 字节直接是子 box（如 "hdlr"），兼容从 0 起始
        var cursor: Int
        if metaData.count >= 12 && isPrintableFourCC(metaData, at: 8) {
            cursor = 4
        } else if metaData.count >= 8 && fourCCString(metaData, at: 4) == "hdlr" {
            cursor = 0
        } else {
            cursor = 4
        }

        var primaryItemID: UInt32? = nil
        var exifItemIDs = Set<UInt32>()
        var xmpItemIDs = Set<UInt32>()
        var idatPayloadFileOffset: UInt64? = nil
        var itemLocations: [(itemID: UInt32, method: UInt16, baseOffset: UInt64, extents: [(offset: UInt64, length: UInt64)])] = []
        var properties: [ISOBMFFProperty] = []
        var itemPropertyMap: [UInt32: [Int]] = [:]

        while cursor + 8 <= metaData.count {
            let rawSz = u32BE(metaData, cursor)
            guard isPrintableFourCC(metaData, at: cursor + 4) else { break }
            let boxType = fourCCString(metaData, at: cursor + 4)
            let hdrLen: Int
            let boxSz: Int
            if rawSz == 1 {
                guard cursor + 16 <= metaData.count else { break }
                let sz64 = u64BE(metaData, cursor + 8)
                guard sz64 <= UInt64(metaData.count - cursor) else { break }
                hdrLen = 16
                boxSz = Int(sz64)
            } else if rawSz == 0 {
                hdrLen = 8
                boxSz = metaData.count - cursor
            } else {
                hdrLen = 8
                boxSz = Int(rawSz)
            }
            guard boxSz >= hdrLen, cursor + boxSz <= metaData.count else { break }

            let bodyStart = cursor + hdrLen
            let bodyEnd = cursor + boxSz
            let body = metaData.subdata(in: bodyStart..<bodyEnd)

            switch boxType {
            case "pitm":
                if body.count >= 6 {
                    let ver = body[body.startIndex]
                    if ver == 0 {
                        primaryItemID = UInt32(u16BE(body, 4))
                    } else if body.count >= 8 {
                        primaryItemID = u32BE(body, 4)
                    }
                }

            case "idat":
                idatPayloadFileOffset = metaPayloadFileOffset + UInt64(bodyStart)

            case "iinf":
                parseISOBMFFIinf(body, exifItemIDs: &exifItemIDs, xmpItemIDs: &xmpItemIDs)

            case "iloc":
                itemLocations = parseISOBMFFIloc(body)

            case "iprp":
                if needDimensions {
                    parseISOBMFFIprp(body, properties: &properties, itemPropertyMap: &itemPropertyMap)
                }

            default:
                break
            }

            cursor += boxSz
        }

        // 解析 HEIF 主图尺寸与旋转（来自 iprp/ipco + ipma）
        var heifSize: (w: Int, h: Int)? = nil
        var heifOrientation: Int? = nil
        if needDimensions, let pid = primaryItemID, let propIndices = itemPropertyMap[pid] {
            for oneBased in propIndices {
                let idx = oneBased - 1
                guard properties.indices.contains(idx) else { continue }
                switch properties[idx] {
                case let .ispe(w, h) where w > 0 && h > 0:
                    heifSize = (w, h)
                case let .irot(angleCode):
                    switch angleCode {
                    case 0: heifOrientation = 1
                    case 1: heifOrientation = 8 // 90 deg CCW -> EXIF 8
                    case 2: heifOrientation = 3 // 180 deg -> EXIF 3
                    case 3: heifOrientation = 6 // 270 deg CCW (90 deg CW) -> EXIF 6
                    default: break
                    }
                case .ispe, .other:
                    break
                }
            }
        }

        // 按 iloc 精确偏移读取 Exif / XMP item
        for loc in itemLocations {
            let isExif = exifItemIDs.contains(loc.itemID)
            let isXMP = xmpItemIDs.contains(loc.itemID)
            guard isExif || isXMP else { continue }

            var resolvedExtents: [ISOBMFFExtent] = []
            for ext in loc.extents where ext.length > 0 {
                let absOffset: UInt64
                if loc.method == 0 {
                    absOffset = loc.baseOffset + ext.offset
                } else if loc.method == 1, let idatBase = idatPayloadFileOffset {
                    absOffset = idatBase + loc.baseOffset + ext.offset
                } else {
                    continue
                }
                resolvedExtents.append(ISOBMFFExtent(fileOffset: absOffset, length: ext.length))
            }
            guard !resolvedExtents.isEmpty else { continue }

            let maxRead = isExif ? 524_288 : 262_144
            var itemData = Data()
            for ext in resolvedExtents {
                let remaining = maxRead - itemData.count
                if remaining <= 0 { break }
                let len = Int(min(ext.length, UInt64(remaining)))
                if let slice = reader.readSlice(offset: ext.fileOffset, length: len) {
                    itemData.append(slice)
                }
            }
            guard !itemData.isEmpty else { continue }

            if isExif {
                var parsed = false
                if itemData.count >= 12 {
                    let tiffRel = 4 + Int(u32BE(itemData, 0))
                    if tiffRel >= 4 && tiffRel + 8 <= itemData.count && isValidTIFFHeader(itemData, at: tiffRel) {
                        var tiffMeta = FastPhotoMetadata()
                        parseTIFFData(itemData.subdata(in: tiffRel..<itemData.count), needDimensions: needDimensions, into: &tiffMeta)
                        mergeFastMetadata(from: tiffMeta, into: &out)
                        parsed = true
                    }
                }
                if !parsed, let tiffStart = findValidExifTIFFStart(in: itemData) {
                    let sliceLen = min(itemData.count - tiffStart, 262_144)
                    var tiffMeta = FastPhotoMetadata()
                    parseTIFFData(itemData.subdata(in: tiffStart..<(tiffStart + sliceLen)), needDimensions: needDimensions, into: &tiffMeta)
                    mergeFastMetadata(from: tiffMeta, into: &out)
                }
            } else if isXMP {
                extractEmbeddedXMP(from: itemData, into: &out.embedded, sourceTag: "isobmff-xmp")
                if out.cameraSerial.isEmpty {
                    let s = extractCameraSerialFromXMP(from: itemData)
                    if !s.isEmpty { out.cameraSerial = s }
                }
            }
        }

        // HEIF 容器主图尺寸 / irot 方向优先级高于单 tile 的 Exif 默认值
        if needDimensions {
            if let heifSize {
                out.pixelWidth = heifSize.w
                out.pixelHeight = heifSize.h
            }
            if let heifOrientation {
                out.orientation = heifOrientation
            }
        }
    }

    private static func parseISOBMFFIinf(
        _ body: Data,
        exifItemIDs: inout Set<UInt32>,
        xmpItemIDs: inout Set<UInt32>
    ) {
        guard body.count >= 6 else { return }
        let ver = body[body.startIndex]
        var pos: Int
        let entryCount: Int
        if ver == 0 {
            entryCount = Int(u16BE(body, 4))
            pos = 6
        } else {
            guard body.count >= 8 else { return }
            entryCount = Int(u32BE(body, 4))
            pos = 8
        }

        var parsed = 0
        while pos + 8 <= body.count && parsed < min(entryCount, 512) {
            parsed += 1
            let sz = Int(u32BE(body, pos))
            guard sz >= 8, pos + sz <= body.count else { break }
            let boxType = fourCCString(body, at: pos + 4)
            if boxType == "infe" && sz >= 12 {
                let infeStart = pos + 8
                let infeVer = body[body.startIndex + infeStart]
                if infeVer == 2 && sz >= 20 {
                    let itemID = UInt32(u16BE(body, infeStart + 4))
                    let itemType = fourCCString(body, at: infeStart + 8)
                    if itemType == "Exif" {
                        exifItemIDs.insert(itemID)
                    } else if itemType == "xml " {
                        xmpItemIDs.insert(itemID)
                    } else if itemType == "mime" {
                        let tailStart = infeStart + 12
                        let tail = body.subdata(in: (body.startIndex + tailStart)..<(body.startIndex + pos + sz))
                        if let s = String(data: tail, encoding: .utf8)?.lowercased(),
                           s.contains("rdf+xml") || s.contains("xmp") {
                            xmpItemIDs.insert(itemID)
                        }
                    }
                } else if infeVer >= 3 && sz >= 22 {
                    let itemID = u32BE(body, infeStart + 4)
                    let itemType = fourCCString(body, at: infeStart + 10)
                    if itemType == "Exif" {
                        exifItemIDs.insert(itemID)
                    } else if itemType == "xml " {
                        xmpItemIDs.insert(itemID)
                    } else if itemType == "mime" {
                        let tailStart = infeStart + 14
                        let tail = body.subdata(in: (body.startIndex + tailStart)..<(body.startIndex + pos + sz))
                        if let s = String(data: tail, encoding: .utf8)?.lowercased(),
                           s.contains("rdf+xml") || s.contains("xmp") {
                            xmpItemIDs.insert(itemID)
                        }
                    }
                }
            }
            pos += sz
        }
    }

    private static func parseISOBMFFIloc(_ body: Data) -> [(itemID: UInt32, method: UInt16, baseOffset: UInt64, extents: [(offset: UInt64, length: UInt64)])] {
        guard body.count >= 8 else { return [] }
        let ver = body[body.startIndex]
        let b4 = body[body.startIndex + 4]
        let b5 = body[body.startIndex + 5]
        let offsetSize = Int((b4 >> 4) & 0xF)
        let lengthSize = Int(b4 & 0xF)
        let baseOffsetSize = Int((b5 >> 4) & 0xF)
        let indexSize = (ver == 1 || ver == 2) ? Int(b5 & 0xF) : 0

        guard [0, 4, 8].contains(offsetSize),
              [0, 4, 8].contains(lengthSize),
              [0, 4, 8].contains(baseOffsetSize),
              [0, 4, 8].contains(indexSize) else {
            return []
        }

        var pos = 6
        let itemCount: Int
        if ver < 2 {
            guard pos + 2 <= body.count else { return [] }
            itemCount = Int(u16BE(body, pos))
            pos += 2
        } else {
            guard pos + 4 <= body.count else { return [] }
            itemCount = Int(u32BE(body, pos))
            pos += 4
        }

        func readVar(_ n: Int) -> UInt64? {
            guard n >= 0, pos + n <= body.count else { return nil }
            var val: UInt64 = 0
            for k in 0..<n {
                val = (val << 8) | UInt64(body[body.startIndex + pos + k])
            }
            pos += n
            return val
        }

        var items: [(itemID: UInt32, method: UInt16, baseOffset: UInt64, extents: [(offset: UInt64, length: UInt64)])] = []
        items.reserveCapacity(min(itemCount, 64))

        for _ in 0..<min(itemCount, 512) {
            guard let id64 = readVar(ver < 2 ? 2 : 4) else { break }
            let itemID = UInt32(id64)
            var method: UInt16 = 0
            if ver == 1 || ver == 2 {
                guard let cm = readVar(2) else { break }
                method = UInt16(cm & 0xF)
            }
            guard readVar(2) != nil else { break } // data_reference_index
            guard let baseOffset = readVar(baseOffsetSize) else { break }
            guard let extCount64 = readVar(2) else { break }
            let extCount = Int(extCount64)

            var extents: [(offset: UInt64, length: UInt64)] = []
            for _ in 0..<min(extCount, 32) {
                if (ver == 1 || ver == 2) && indexSize > 0 {
                    guard readVar(indexSize) != nil else { break }
                }
                guard let eo = readVar(offsetSize), let el = readVar(lengthSize) else { break }
                extents.append((offset: eo, length: el))
            }
            items.append((itemID: itemID, method: method, baseOffset: baseOffset, extents: extents))
        }
        return items
    }

    private static func parseISOBMFFIprp(
        _ body: Data,
        properties: inout [ISOBMFFProperty],
        itemPropertyMap: inout [UInt32: [Int]]
    ) {
        var pos = 0
        while pos + 8 <= body.count {
            let sz = Int(u32BE(body, pos))
            guard sz >= 8, pos + sz <= body.count else { break }
            let boxType = fourCCString(body, at: pos + 4)

            if boxType == "ipco" {
                var cpos = pos + 8
                let cend = pos + sz
                while cpos + 8 <= cend {
                    let csz = Int(u32BE(body, cpos))
                    guard csz >= 8, cpos + csz <= cend else { break }
                    let ctype = fourCCString(body, at: cpos + 4)
                    if ctype == "ispe" && csz >= 20 {
                        let w = Int(u32BE(body, cpos + 12))
                        let h = Int(u32BE(body, cpos + 16))
                        properties.append(.ispe(width: w, height: h))
                    } else if ctype == "irot" && csz >= 9 {
                        let angleCode = Int(body[body.startIndex + cpos + 8] & 0x3)
                        properties.append(.irot(angleCode: angleCode))
                    } else {
                        properties.append(.other)
                    }
                    cpos += csz
                }
            } else if boxType == "ipma" && sz >= 16 {
                let start = pos + 8
                let ver = body[body.startIndex + start]
                let flags = (UInt32(body[body.startIndex + start + 1]) << 16)
                    | (UInt32(body[body.startIndex + start + 2]) << 8)
                    | UInt32(body[body.startIndex + start + 3])
                let count = Int(u32BE(body, start + 4))
                var p = start + 8
                let end = pos + sz
                for _ in 0..<min(count, 512) {
                    let itemID: UInt32
                    if ver < 1 {
                        guard p + 2 <= end else { break }
                        itemID = UInt32(u16BE(body, p))
                        p += 2
                    } else {
                        guard p + 4 <= end else { break }
                        itemID = u32BE(body, p)
                        p += 4
                    }
                    guard p < end else { break }
                    let assocCount = Int(body[body.startIndex + p])
                    p += 1
                    var list: [Int] = []
                    list.reserveCapacity(assocCount)
                    for _ in 0..<assocCount {
                        if (flags & 1) != 0 {
                            guard p + 2 <= end else { break }
                            let raw = u16BE(body, p)
                            p += 2
                            list.append(Int(raw & 0x7FFF))
                        } else {
                            guard p < end else { break }
                            let raw = body[body.startIndex + p]
                            p += 1
                            list.append(Int(raw & 0x7F))
                        }
                    }
                    itemPropertyMap[itemID] = list
                }
            }

            pos += sz
        }
    }

    private static func parseISOBMFFContainerOrUUID(
        _ data: Data,
        needDimensions: Bool,
        depth: Int,
        into out: inout FastPhotoMetadata
    ) {
        guard depth < 4, !data.isEmpty else { return }

        // Canon CR3 XMP uuid / 直接内嵌 XMP 检查
        extractEmbeddedXMP(from: data, into: &out.embedded, sourceTag: "isobmff-xmp")
        if out.cameraSerial.isEmpty {
            let s = extractCameraSerialFromXMP(from: data)
            if !s.isEmpty { out.cameraSerial = s }
        }

        // 若是 Canon CR3 UUID box（前 16 字节为 UUID，紧接着子 box 序列如 CMT1 / CMT2），尝试从偏移 16 开始扫描子 box
        let scanStarts = [0, 16]
        for startOffset in scanStarts where startOffset + 8 <= data.count {
            var pos = startOffset
            var foundValidBoxes = 0
            while pos + 8 <= data.count && foundValidBoxes < 64 {
                let sz = Int(u32BE(data, pos))
                guard sz >= 8, pos + sz <= data.count, isPrintableFourCC(data, at: pos + 4) else { break }
                foundValidBoxes += 1
                let btype = fourCCString(data, at: pos + 4)
                let body = data.subdata(in: (data.startIndex + pos + 8)..<(data.startIndex + pos + sz))
                if btype == "CMT1" || btype == "CMT2" {
                    if isValidTIFFHeader(body, at: body.startIndex) {
                        var tiffMeta = FastPhotoMetadata()
                        parseTIFFData(body, needDimensions: needDimensions, into: &tiffMeta)
                        mergeFastMetadata(from: tiffMeta, into: &out)
                    }
                } else if btype == "uuid" || btype == "trak" || btype == "udta" || btype == "meta" {
                    parseISOBMFFContainerOrUUID(body, needDimensions: needDimensions, depth: depth + 1, into: &out)
                }
                pos += sz
            }
            if foundValidBoxes > 0 {
                break
            }
        }
    }

    private static func scanISOBMFFRawSlice(
        reader: BinaryFileReader,
        fromOffset: UInt64,
        needDimensions: Bool,
        into out: inout FastPhotoMetadata
    ) {
        guard fromOffset < UInt64(reader.prefix.count) else { return }
        let slice = reader.prefix.subdata(in: Int(fromOffset)..<reader.prefix.count)
        if let tiffStart = findValidExifTIFFStart(in: slice) {
            let sliceLen = min(slice.count - tiffStart, 131_072)
            var tiffMeta = FastPhotoMetadata()
            parseTIFFData(slice.subdata(in: tiffStart..<(tiffStart + sliceLen)), needDimensions: needDimensions, into: &tiffMeta)
            mergeFastMetadata(from: tiffMeta, into: &out)
        }
        extractEmbeddedXMP(from: slice, into: &out.embedded, sourceTag: "isobmff-xmp")
        if out.cameraSerial.isEmpty {
            let s = extractCameraSerialFromXMP(from: slice)
            if !s.isEmpty { out.cameraSerial = s }
        }
    }

    private static func findValidExifTIFFStart(in buffer: Data) -> Int? {
        let exifMarker = Data([0x45, 0x78, 0x69, 0x66, 0x00, 0x00]) // "Exif\0\0"
        var searchStart = buffer.startIndex
        while searchStart < buffer.endIndex,
              let range = buffer.range(of: exifMarker, options: [], in: searchStart..<buffer.endIndex) {
            let tiffStart = range.upperBound
            if tiffStart + 8 <= buffer.endIndex, isValidTIFFHeader(buffer, at: tiffStart) {
                return tiffStart
            }
            searchStart = range.upperBound
        }
        return nil
    }

    private static func isPrintableFourCC(_ data: Data, at offset: Int) -> Bool {
        guard offset >= 0, data.startIndex + offset + 4 <= data.endIndex else { return false }
        for i in 0..<4 {
            let b = data[data.startIndex + offset + i]
            if b < 0x20 || b > 0x7E { return false }
        }
        return true
    }

    private static func fourCCString(_ data: Data, at offset: Int) -> String {
        let base = data.startIndex + offset
        let bytes = data[base..<(base + 4)]
        return String(bytes: bytes, encoding: .isoLatin1) ?? ""
    }

    private static func u16BE(_ data: Data, _ offset: Int) -> UInt16 {
        let base = data.startIndex + offset
        return (UInt16(data[base]) << 8) | UInt16(data[base + 1])
    }

    private static func u32BE(_ data: Data, _ offset: Int) -> UInt32 {
        let base = data.startIndex + offset
        return (UInt32(data[base]) << 24)
            | (UInt32(data[base + 1]) << 16)
            | (UInt32(data[base + 2]) << 8)
            | UInt32(data[base + 3])
    }

    private static func u64BE(_ data: Data, _ offset: Int) -> UInt64 {
        let base = data.startIndex + offset
        var val: UInt64 = 0
        for i in 0..<8 {
            val = (val << 8) | UInt64(data[base + i])
        }
        return val
    }

    // MARK: - Fujifilm .RAF (内嵌 JPEG 偏移)

    private static func parseRAFFile(
        url: URL,
        knownFileSize: UInt64?,
        needDimensions: Bool,
        into out: inout FastPhotoMetadata
    ) {
        guard let reader = BinaryFileReader(url: url, initialBytes: 65_536, knownFileSize: knownFileSize) else { return }
        defer { reader.close() }
        let magic = Data("FUJIFILMCCD-RAW ".utf8)
        guard reader.prefix.count >= 0x60, reader.prefix.starts(with: magic) else { return }
        out.binaryFormatSupported = true

        let jpegOffset = UInt64(
            (UInt32(reader.prefix[0x54]) << 24)
            | (UInt32(reader.prefix[0x55]) << 16)
            | (UInt32(reader.prefix[0x56]) << 8)
            | UInt32(reader.prefix[0x57])
        )
        let jpegLen = UInt64(
            (UInt32(reader.prefix[0x58]) << 24)
            | (UInt32(reader.prefix[0x59]) << 16)
            | (UInt32(reader.prefix[0x5A]) << 8)
            | UInt32(reader.prefix[0x5B])
        )
        guard jpegOffset >= 0x60, jpegOffset < reader.fileSize else { return }
        let end = jpegLen > 0 ? min(reader.fileSize, jpegOffset + jpegLen) : reader.fileSize
        parseJPEGUsingReader(
            baseOffset: jpegOffset,
            maxOffset: end,
            reader: reader,
            needDimensions: needDimensions,
            preferSOFDimensions: false,
            into: &out
        )
    }

    // MARK: - 轻量内嵌 XMP 提取（预编译正则 + 关键词预检）

    private static let xmpRatingNeedles = [Data("xmp:Rating".utf8), Data("xmp:Label".utf8), Data("xmpDM:good".utf8)]
    private static let xmpRatingRegexes: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"xmp:Rating\s*=\s*"(-?\d+)""#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"<xmp:Rating>\s*(-?\d+)\s*</xmp:Rating>"#, options: [.caseInsensitive])
    ]
    private static let xmpLabelRegexes: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"xmp:Label\s*=\s*"([^"]+)""#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"<xmp:Label>\s*([^<]+?)\s*</xmp:Label>"#, options: [.caseInsensitive])
    ]
    private static let xmpGoodRegexes: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"xmpDM:good\s*=\s*"([^"]+)""#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"<xmpDM:good>\s*([^<]+?)\s*</xmpDM:good>"#, options: [.caseInsensitive])
    ]
    private static let xmpSerialNeedle = Data("SerialNumber".utf8)
    private static let xmpSerialRegexes: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"(?:aux:SerialNumber|exifEX:BodySerialNumber)\s*=\s*"([^"]+)""#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"<(?:aux:SerialNumber|exifEX:BodySerialNumber)>\s*([^<]+?)\s*</(?:aux:SerialNumber|exifEX:BodySerialNumber)>"#, options: [.caseInsensitive])
    ]

    static func extractCameraSerialFromXMP(from data: Data) -> String {
        guard data.range(of: xmpSerialNeedle) != nil else { return "" }
        let rdfStart = Data("<x:xmpmeta".utf8)
        let rdfAltStart = Data("<rdf:RDF".utf8)
        let slice: Data
        if let startRange = data.range(of: rdfStart) ?? data.range(of: rdfAltStart) {
            let endSearchStart = startRange.lowerBound
            let endMax = min(data.count, endSearchStart + 262_144)
            let searchWindow = data.subdata(in: endSearchStart..<endMax)
            if let endRange = searchWindow.range(of: Data("</x:xmpmeta>".utf8))
                ?? searchWindow.range(of: Data("</rdf:RDF>".utf8)) {
                slice = searchWindow.subdata(in: 0..<endRange.upperBound)
            } else {
                slice = searchWindow
            }
        } else {
            slice = data
        }
        guard let text = String(data: slice, encoding: .utf8) ?? String(data: slice, encoding: .isoLatin1),
              let raw = firstMatch(in: text, regexes: xmpSerialRegexes) else { return "" }
        return normalizeCameraSerial(raw)
    }

    static func extractEmbeddedXMP(from data: Data, into out: inout EmbeddedCameraMetadata, sourceTag: String = "embedded-xmp") {
        // 先用极低成本的字节查找判断是否存在星标/色标/精选字段，未命中则免去整段字符串解码与正则扫描
        guard xmpRatingNeedles.contains(where: { data.range(of: $0) != nil }) else { return }

        let rdfStart = Data("<x:xmpmeta".utf8)
        let rdfAltStart = Data("<rdf:RDF".utf8)
        let slice: Data
        if let startRange = data.range(of: rdfStart) ?? data.range(of: rdfAltStart) {
            let endSearchStart = startRange.lowerBound
            let endMax = min(data.count, endSearchStart + 262_144)
            let searchWindow = data.subdata(in: endSearchStart..<endMax)
            if let endRange = searchWindow.range(of: Data("</x:xmpmeta>".utf8))
                ?? searchWindow.range(of: Data("</rdf:RDF>".utf8)) {
                slice = searchWindow.subdata(in: 0..<endRange.upperBound)
            } else {
                slice = searchWindow
            }
        } else {
            slice = data
        }

        guard let text = String(data: slice, encoding: .utf8) ?? String(data: slice, encoding: .isoLatin1) else { return }

        if text.range(of: "xmp:Rating", options: .caseInsensitive) != nil,
           let ratingStr = firstMatch(in: text, regexes: xmpRatingRegexes),
           let val = Int(ratingStr) {
            if val < 0 {
                out.rejected = true
                out.rating = 0
                out.ratingSource = sourceTag
            } else if (1...5).contains(val) {
                out.rating = val
                out.rejected = false
                out.ratingSource = sourceTag
            }
        }

        if text.range(of: "xmp:Label", options: .caseInsensitive) != nil,
           let labelStr = firstMatch(in: text, regexes: xmpLabelRegexes),
           let mapped = mapXMPColorLabel(labelStr) {
            out.colorLabel = mapped
        }

        if text.range(of: "xmpDM:good", options: .caseInsensitive) != nil,
           let goodStr = firstMatch(in: text, regexes: xmpGoodRegexes),
           goodStr.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "true" {
            out.picked = true
        }
    }

    // MARK: - ImageIO Metadata API 兜底（仅用于非标准格式，且复用已有属性）

    private static func readFromImageIOMetadata(
        src: CGImageSource,
        existingProperties: [String: Any]? = nil,
        into out: inout EmbeddedCameraMetadata
    ) {
        if let meta = CGImageSourceCopyMetadataAtIndex(src, 0, nil) {
            if let tag = CGImageMetadataCopyTagWithPath(meta, nil, "xmp:Rating" as CFString),
               let val = CGImageMetadataTagCopyValue(tag) {
                let rawInt = (val as? NSNumber)?.intValue ?? Int(String(describing: val).trimmingCharacters(in: .whitespacesAndNewlines))
                if let rawInt {
                    if rawInt < 0 {
                        out.rejected = true
                        out.ratingSource = "imageio-xmp"
                    } else if (1...5).contains(rawInt) {
                        out.rating = rawInt
                        out.ratingSource = "imageio-xmp"
                    }
                }
            }
            if out.colorLabel == .none,
               let tag = CGImageMetadataCopyTagWithPath(meta, nil, "xmp:Label" as CFString),
               let val = CGImageMetadataTagCopyValue(tag),
               let mapped = mapXMPColorLabel(String(describing: val)) {
                out.colorLabel = mapped
            }
            if !out.picked,
               let tag = CGImageMetadataCopyTagWithPath(meta, nil, "xmpDM:good" as CFString),
               let val = CGImageMetadataTagCopyValue(tag),
               String(describing: val).lowercased() == "true" {
                out.picked = true
            }
        }

        if out.rating == 0 && !out.rejected,
           let props = existingProperties ?? (CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any]),
           let iptc = props[kCGImagePropertyIPTCDictionary as String] as? [String: Any],
           let star = (iptc["StarRating"] as? NSNumber)?.intValue,
           (1...5).contains(star) {
            out.rating = star
            out.ratingSource = "imageio-iptc"
        }
    }

    private static func mergeMetadata(from candidate: EmbeddedCameraMetadata, into target: inout EmbeddedCameraMetadata) {
        if target.rejected { return }
        if candidate.rejected {
            target.rejected = true
            target.rating = 0
            target.ratingSource = candidate.ratingSource
        } else if target.rating == 0 && candidate.rating > 0 {
            target.rating = candidate.rating
            target.ratingSource = candidate.ratingSource
        }
        if target.colorLabel == .none && candidate.colorLabel != .none {
            target.colorLabel = candidate.colorLabel
        }
        if candidate.picked {
            target.picked = true
        }
    }

    private static func mergeFastMetadata(from candidate: FastPhotoMetadata, into target: inout FastPhotoMetadata) {
        mergeMetadata(from: candidate.embedded, into: &target.embedded)
        if candidate.binaryFormatSupported {
            target.binaryFormatSupported = true
        }
        if target.cameraModel.isEmpty && !candidate.cameraModel.isEmpty {
            target.cameraModel = candidate.cameraModel
        }
        if target.cameraSerial.isEmpty && !candidate.cameraSerial.isEmpty {
            target.cameraSerial = candidate.cameraSerial
        }
        if target.lensModel.isEmpty && !candidate.lensModel.isEmpty {
            target.lensModel = candidate.lensModel
        }
        if target.dateTimeOriginal.isEmpty && !candidate.dateTimeOriginal.isEmpty {
            target.dateTimeOriginal = candidate.dateTimeOriginal
        }
        if target.dateTimeFallback.isEmpty && !candidate.dateTimeFallback.isEmpty {
            target.dateTimeFallback = candidate.dateTimeFallback
        }
        if target.focalLength == nil, let fl = candidate.focalLength {
            target.focalLength = fl
        }
        if target.aperture == nil, let ap = candidate.aperture {
            target.aperture = ap
        }
        if target.iso == nil, let iso = candidate.iso {
            target.iso = iso
        }
        let targetArea = Int64(target.pixelWidth) * Int64(target.pixelHeight)
        let candidateArea = Int64(candidate.pixelWidth) * Int64(candidate.pixelHeight)
        if candidateArea > targetArea && candidate.pixelWidth > 0 && candidate.pixelHeight > 0 {
            target.pixelWidth = candidate.pixelWidth
            target.pixelHeight = candidate.pixelHeight
        }
        if target.orientation == 1 && (1...8).contains(candidate.orientation) {
            target.orientation = candidate.orientation
        }
    }

    private static func mapXMPColorLabel(_ raw: String) -> ColorLabel? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "red", "select", "红色": return .red
        case "yellow", "second", "黄色": return .yellow
        case "green", "approved", "绿色": return .green
        case "blue", "review", "蓝色": return .blue
        case "purple", "to do", "紫色": return .purple
        default: return nil
        }
    }

    private static func firstMatch(in text: String, regexes: [NSRegularExpression]) -> String? {
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        for regex in regexes {
            guard let match = regex.firstMatch(in: text, options: [], range: nsRange),
                  match.numberOfRanges >= 2,
                  let r = Range(match.range(at: 1), in: text) else { continue }
            return String(text[r])
        }
        return nil
    }
}

// MARK: - 相机存储卡识别、卷宗管理与安全退出

struct CameraCardVolume: Identifiable, Equatable, Sendable {
    var id: String { volumeURL.standardizedFileURL.path }
    let volumeURL: URL
    let scanRootURL: URL
    let name: String
    let brandHint: String?
    let isRemovable: Bool
    let isReadOnly: Bool
    let totalBytes: Int64
    let availableBytes: Int64
    let hasDCIM: Bool
}

enum CameraCardDetector {
    static func detectMountedCards() -> [CameraCardVolume] {
        let keys: Set<URLResourceKey> = [
            .volumeNameKey, .volumeIsRemovableKey, .volumeIsEjectableKey,
            .volumeIsInternalKey, .volumeIsLocalKey, .volumeIsBrowsableKey,
            .volumeIsReadOnlyKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey
        ]
        let mounted = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: Array(keys),
            options: [.skipHiddenVolumes]
        ) ?? []

        var cards: [CameraCardVolume] = []
        for vol in mounted {
            let stdPath = vol.standardizedFileURL.path
            if stdPath == "/" || stdPath.hasPrefix("/System/Volumes") { continue }
            guard let rv = try? vol.resourceValues(forKeys: keys), rv.volumeIsBrowsable != false else { continue }
            if let card = detectCard(at: vol, volumeValues: rv) {
                cards.append(card)
            }
        }
        return cards.sorted { a, b in
            if a.hasDCIM != b.hasDCIM { return a.hasDCIM && !b.hasDCIM }
            if (a.brandHint == "Sony") != (b.brandHint == "Sony") { return a.brandHint == "Sony" }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    static func detectCard(at volumeURL: URL, volumeValues: URLResourceValues? = nil) -> CameraCardVolume? {
        let fm = FileManager.default
        let stdVol = volumeURL.standardizedFileURL
        guard let children = try? fm.contentsOfDirectory(
            at: stdVol,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }

        // 跳过 Time Machine 备份盘
        if children.contains(where: { $0.lastPathComponent == "Backups.backupdb" || $0.pathExtension == "backupbundle" }) {
            return nil
        }

        let dcimURL = children.first { $0.lastPathComponent.caseInsensitiveCompare("DCIM") == .orderedSame }
        let privateURL = children.first { $0.lastPathComponent.caseInsensitiveCompare("PRIVATE") == .orderedSame }
        let hasSonyMarkers = children.contains { $0.lastPathComponent.caseInsensitiveCompare("AVF_INFO") == .orderedSame }
            || (privateURL.flatMap { hasChildNamed($0, target: "SONY") } ?? false)

        let rv = volumeValues ?? (try? stdVol.resourceValues(forKeys: [
            .volumeNameKey, .volumeIsRemovableKey, .volumeIsEjectableKey,
            .volumeIsLocalKey, .volumeIsReadOnlyKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey
        ]))
        let isRemovable = (rv?.volumeIsRemovable == true) || (rv?.volumeIsEjectable == true)
        let hasDCIM = dcimURL != nil
        let brandHint = inferBrandHint(dcimURL: dcimURL, hasSonyMarkers: hasSonyMarkers)

        if !hasDCIM && !hasSonyMarkers {
            guard isRemovable else { return nil }
            let hasPhotosAtRootOrSub = children.contains { child in
                if Engine.browseSet.contains(child.pathExtension.lowercased()) { return true }
                let isDir = (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                return isDir
            }
            let hasSubPhotos: Bool
            if hasPhotosAtRootOrSub {
                let firstPhotoAtRoot = children.contains { Engine.browseSet.contains($0.pathExtension.lowercased()) }
                if firstPhotoAtRoot {
                    hasSubPhotos = true
                } else {
                    hasSubPhotos = children
                        .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
                        .prefix(12)
                        .contains { dir in
                            guard let sub = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
                                return false
                            }
                            return sub.prefix(64).contains { Engine.browseSet.contains($0.pathExtension.lowercased()) }
                        }
                }
            } else {
                hasSubPhotos = false
            }
            guard hasSubPhotos else { return nil }
        }

        let scanRoot = dcimURL ?? stdVol
        let displayName = rv?.volumeName ?? (stdVol.lastPathComponent.isEmpty ? stdVol.path : stdVol.lastPathComponent)
        return CameraCardVolume(
            volumeURL: stdVol,
            scanRootURL: scanRoot,
            name: displayName,
            brandHint: brandHint,
            isRemovable: isRemovable,
            isReadOnly: rv?.volumeIsReadOnly ?? false,
            totalBytes: Int64(rv?.volumeTotalCapacity ?? 0),
            availableBytes: Int64(rv?.volumeAvailableCapacity ?? 0),
            hasDCIM: hasDCIM
        )
    }

    static func isReadOnlyVolume(for url: URL) -> Bool {
        let rv = try? url.resourceValues(forKeys: [.volumeIsReadOnlyKey])
        return rv?.volumeIsReadOnly == true
    }

    static func eject(volumeURL: URL) throws {
        try NSWorkspace.shared.unmountAndEjectDevice(at: volumeURL)
    }

    private static func hasChildNamed(_ dir: URL, target: String) -> Bool {
        guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return false
        }
        return items.contains { $0.lastPathComponent.caseInsensitiveCompare(target) == .orderedSame }
    }

    private static func inferBrandHint(dcimURL: URL?, hasSonyMarkers: Bool) -> String? {
        if hasSonyMarkers { return "Sony" }
        guard let dcimURL,
              let subdirs = try? FileManager.default.contentsOfDirectory(
                at: dcimURL,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
              ) else { return nil }

        for dir in subdirs.prefix(32) {
            let upper = dir.lastPathComponent.uppercased()
            if upper.hasSuffix("MSDCF") { return "Sony" }
            if upper.hasSuffix("CANON") { return "Canon" }
            if upper.contains("NIKON") || upper.hasPrefix("NCZ_") { return "Nikon" }
            if upper.hasSuffix("FUJI") { return "Fujifilm" }
            if upper.hasSuffix("LEICA") { return "Leica" }
            if upper.hasSuffix("PANA") { return "Panasonic" }
            if upper.hasSuffix("OLYMP") { return "Olympus" }
            if upper.hasSuffix("RICOH") { return "Ricoh" }
            if upper.hasSuffix("APPLE") { return "Apple" }
        }
        return nil
    }
}

// MARK: - 存储卡扫描与导入引擎

enum CardImportFilterMode: String, Codable, CaseIterable {
    case all, starredOnly, starredOrProtected, protectedOnly

    var title: String {
        switch self {
        case .all: return "全部照片"
        case .starredOnly: return "仅机内标星"
        case .starredOrProtected: return "标星或保护锁"
        case .protectedOnly: return "仅机内保护锁"
        }
    }
}

enum CardImportFormatFilter: String, Codable, CaseIterable {
    case all, rawOnly, jpegHeifOnly

    var title: String {
        switch self {
        case .all: return "全部格式"
        case .rawOnly: return "仅 RAW"
        case .jpegHeifOnly: return "仅 JPG / HEIF"
        }
    }
}

enum CardImportSubfolderPolicy: String, Codable, CaseIterable {
    case byCaptureDate, byDateAndCamera, byRating, byDateAndRating, flat

    var title: String {
        switch self {
        case .byCaptureDate: return "按拍摄日期 (YYYY-MM-DD)"
        case .byDateAndCamera: return "日期 + 机身"
        case .byRating: return "按星级分目录 (1星 / 2星 / …)"
        case .byDateAndRating: return "日期 + 星级 (YYYY-MM-DD/3星)"
        case .flat: return "直接放入目录"
        }
    }
}

struct CardImportCandidate: Identifiable, Equatable, Sendable {
    var id: URL { url }
    let url: URL
    let fileName: String
    let fileSize: Int64
    let fileFormat: String
    let captureDate: Date?
    let captureDay: String
    let cameraModel: String
    var rating: Int
    var rejected: Bool
    var colorLabel: ColorLabel
    var isCameraProtected: Bool
}

struct CardScanProgress: Sendable {
    let completed: Int
    let total: Int
    let rawCandidates: [CardImportCandidate]
    let isFinished: Bool
}

struct CardImportOptions {
    var destinationRoot: URL
    var subfolderPolicy: CardImportSubfolderPolicy = .byCaptureDate
    var customSubfolder: String = ""
    var skipExistingDuplicates: Bool = true
    var unlockProtectedCopies: Bool = true
    var writePhosSidecarForRatings: Bool = true
    var markProtectedAsPicked: Bool = true
    var syncPairedRawJpgRatings: Bool = true
    var openFolderAfterImport: Bool = true
    var ejectCardAfterImport: Bool = false
}

struct CardImportResult {
    var importedURLs: [URL] = []
    var skippedDuplicates: Int = 0
    var failed: [(url: URL, reason: String)] = []
    var firstDestinationFolder: URL? = nil
}

enum CardImportEngine {
    static func scan(rootURL: URL, syncPairedRatings: Bool = true) -> [CardImportCandidate] {
        let volumeReadOnly = CameraCardDetector.isReadOnlyVolume(for: rootURL)
        guard let dirResult = CardDirectoryScanner.scan(rootURL: rootURL, recursive: true) else { return [] }
        let entries = dirResult.photos
        let sidecarMap = dirResult.sidecarMap
        guard !entries.isEmpty else { return [] }

        var candidates: [CardImportCandidate]
        if entries.count >= 8 {
            let workerCount = min(4, entries.count)
            let buffer = UnsafeMutableBufferPointer<CardImportCandidate?>.allocate(capacity: entries.count)
            buffer.initialize(repeating: nil)
            defer { buffer.deallocate() }

            let baseAddr = buffer.baseAddress!
            DispatchQueue.concurrentPerform(iterations: workerCount) { workerIdx in
                var idx = workerIdx
                while idx < entries.count {
                    autoreleasepool {
                        baseAddr[idx] = buildCandidate(
                            entry: entries[idx],
                            sidecarMap: sidecarMap,
                            volumeReadOnly: volumeReadOnly
                        )
                    }
                    idx += workerCount
                }
            }
            candidates = (0..<entries.count).compactMap { buffer[$0] }
        } else {
            candidates = entries.map { entry in
                autoreleasepool {
                    buildCandidate(entry: entry, sidecarMap: sidecarMap, volumeReadOnly: volumeReadOnly)
                }
            }
        }

        if syncPairedRatings {
            applyPairedRawJpgRatings(&candidates)
        }
        return candidates
    }

    static func scanStreaming(
        rootURL: URL,
        syncPairedRatings: Bool = true,
        concurrency: Int = 4,
        onUpdate: @escaping @Sendable (CardScanProgress) -> Void
    ) async -> [CardImportCandidate] {
        let volumeReadOnly = CameraCardDetector.isReadOnlyVolume(for: rootURL)
        guard let dirResult = CardDirectoryScanner.scan(rootURL: rootURL, recursive: true) else {
            onUpdate(CardScanProgress(completed: 0, total: 0, rawCandidates: [], isFinished: true))
            return []
        }
        if Task.isCancelled { return [] }
        return await scanEntriesStreaming(
            entries: dirResult.photos,
            sidecarMap: dirResult.sidecarMap,
            volumeReadOnly: volumeReadOnly,
            syncPairedRatings: syncPairedRatings,
            concurrency: concurrency,
            onUpdate: onUpdate
        )
    }

    static func scanEntriesStreaming(
        entries: [ScannedPhotoFile],
        sidecarMap: [String: URL],
        volumeReadOnly: Bool,
        syncPairedRatings: Bool = true,
        concurrency: Int = 4,
        onUpdate: @escaping @Sendable (CardScanProgress) -> Void
    ) async -> [CardImportCandidate] {
        if Task.isCancelled { return [] }

        var candidates = entries.map { makePlaceholderCandidate(from: $0, volumeReadOnly: volumeReadOnly) }
        if Task.isCancelled { return [] }

        if entries.isEmpty {
            onUpdate(CardScanProgress(completed: 0, total: 0, rawCandidates: [], isFinished: true))
            return []
        }

        // 阶段 1：瞬间输出完整文件清单、体积、日期与保护锁状态
        onUpdate(CardScanProgress(completed: 0, total: entries.count, rawCandidates: candidates, isFinished: false))

        let workerCount = min(max(1, concurrency), entries.count)
        var completed = 0
        var lastNotifyTime = CFAbsoluteTimeGetCurrent()
        var pendingNotify = 0

        await withTaskGroup(of: (Int, CardImportCandidate)?.self) { group in
            var nextIndex = 0
            func submitNext() {
                if nextIndex < entries.count && !Task.isCancelled {
                    let idx = nextIndex
                    nextIndex += 1
                    let entry = entries[idx]
                    group.addTask(priority: .userInitiated) {
                        if Task.isCancelled { return nil }
                        let candidate = autoreleasepool {
                            buildCandidate(entry: entry, sidecarMap: sidecarMap, volumeReadOnly: volumeReadOnly)
                        }
                        return (idx, candidate)
                    }
                }
            }

            for _ in 0..<workerCount {
                submitNext()
            }

            for await result in group {
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                if let (idx, candidate) = result {
                    candidates[idx] = candidate
                    completed += 1
                    pendingNotify += 1

                    let now = CFAbsoluteTimeGetCurrent()
                    if pendingNotify >= 32 || (now - lastNotifyTime) >= 0.12 {
                        lastNotifyTime = now
                        pendingNotify = 0
                        onUpdate(CardScanProgress(
                            completed: completed,
                            total: entries.count,
                            rawCandidates: candidates,
                            isFinished: false
                        ))
                    }
                }
                submitNext()
            }
        }

        if Task.isCancelled { return candidates }

        onUpdate(CardScanProgress(
            completed: entries.count,
            total: entries.count,
            rawCandidates: candidates,
            isFinished: true
        ))

        if syncPairedRatings {
            var synced = candidates
            applyPairedRawJpgRatings(&synced)
            return synced
        }
        return candidates
    }

    static func makePlaceholderCandidate(from entry: ScannedPhotoFile, volumeReadOnly: Bool) -> CardImportCandidate {
        let fallbackDate = CardDirectoryScanner.earlierValidDate(entry.creationDate, entry.modificationDate)
            ?? entry.creationDate ?? entry.modificationDate
        let fallbackDay = CardDirectoryScanner.quickFilesystemDay(for: entry)
        let isProtected: Bool
        if entry.isUserImmutable == true {
            isProtected = true
        } else if !volumeReadOnly && entry.isWritable == false {
            isProtected = CameraRatingReader.posixHasNoWriteBits(path: entry.url.path)
        } else {
            isProtected = false
        }
        return CardImportCandidate(
            url: entry.url,
            fileName: entry.url.lastPathComponent,
            fileSize: entry.fileSize,
            fileFormat: categorizedFormat(for: entry.url),
            captureDate: fallbackDate,
            captureDay: fallbackDay,
            cameraModel: "",
            rating: 0,
            rejected: false,
            colorLabel: .none,
            isCameraProtected: isProtected
        )
    }

    private static func buildCandidate(
        entry: ScannedPhotoFile,
        sidecarMap: [String: URL],
        volumeReadOnly: Bool
    ) -> CardImportCandidate {
        let fastMeta = CameraRatingReader.readFastMetadata(
            url: entry.url,
            knownFileSize: UInt64(max(0, entry.fileSize)),
            preFetchedImmutable: entry.isUserImmutable,
            preFetchedWritable: entry.isWritable,
            volumeReadOnly: volumeReadOnly,
            needDimensions: false
        )

        var camera = fastMeta.cameraModel
        var captureDate: Date? = nil
        var captureDay: String? = nil

        if let parsed = FastExifDateParser.parse(fastMeta.dateTimeOriginal) {
            captureDate = parsed.date
            captureDay = parsed.day
        } else if let parsedFallback = FastExifDateParser.parse(fastMeta.dateTimeFallback) {
            captureDate = parsedFallback.date
            captureDay = parsedFallback.day
        }

        var embedded = fastMeta.embedded
        if !fastMeta.binaryFormatSupported {
            if let src = CGImageSourceCreateWithURL(entry.url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
               let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any] {
                let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
                let tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
                if camera.isEmpty {
                    camera = (tiff[kCGImagePropertyTIFFModel as String] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if captureDate == nil,
                   let dtStr = exif[kCGImagePropertyExifDateTimeOriginal as String] as? String,
                   let parsed = FastExifDateParser.parse(dtStr) {
                    captureDate = parsed.date
                    captureDay = parsed.day
                }
                if embedded.rating == 0 && !embedded.rejected && embedded.colorLabel == .none {
                    let fallback = CameraRatingReader.readFastMetadata(
                        url: entry.url,
                        knownFileSize: UInt64(max(0, entry.fileSize)),
                        preFetchedImmutable: entry.isUserImmutable,
                        preFetchedWritable: entry.isWritable,
                        volumeReadOnly: volumeReadOnly,
                        needDimensions: false,
                        cgSource: src,
                        existingProperties: props
                    )
                    embedded = fallback.embedded
                }
            }
        }

        if captureDate == nil {
            captureDate = entry.creationDate ?? entry.modificationDate
        }
        let finalDay = captureDay ?? captureDate.map { FastExifDateParser.dayString(from: $0) } ?? "未归档日期"

        let sidecar = CardDirectoryScanner.loadSidecarIfIndexed(
            for: entry.url,
            sidecarMap: sidecarMap,
            cameraModel: camera
        )

        return CardImportCandidate(
            url: entry.url,
            fileName: entry.url.lastPathComponent,
            fileSize: entry.fileSize,
            fileFormat: categorizedFormat(for: entry.url),
            captureDate: captureDate,
            captureDay: finalDay,
            cameraModel: camera,
            rating: sidecar?.rating ?? embedded.rating,
            rejected: sidecar?.rejected ?? embedded.rejected,
            colorLabel: sidecar?.colorLabel ?? embedded.colorLabel,
            isCameraProtected: embedded.isCameraProtected
        )
    }

    /// 让同目录、同主文件名（如 `DSC00001.ARW` 与 `DSC00001.JPG`/`.HIF`）共享最高机内星级与保护锁状态。
    static func applyPairedRawJpgRatings(_ candidates: inout [CardImportCandidate]) {
        var groups: [String: [Int]] = [:]
        for idx in candidates.indices {
            let stemKey = pairedStemKey(for: candidates[idx].url)
            groups[stemKey, default: []].append(idx)
        }
        for indices in groups.values where indices.count > 1 {
            let maxRating = indices.map { candidates[$0].rating }.max() ?? 0
            let anyProtected = indices.contains { candidates[$0].isCameraProtected }
            let firstColor = indices.map { candidates[$0].colorLabel }.first { $0 != .none } ?? .none
            for idx in indices {
                if candidates[idx].rating == 0 && maxRating > 0 && !candidates[idx].rejected {
                    candidates[idx].rating = maxRating
                }
                if anyProtected {
                    candidates[idx].isCameraProtected = true
                }
                if candidates[idx].colorLabel == .none && firstColor != .none {
                    candidates[idx].colorLabel = firstColor
                }
            }
        }
    }

    static func pairedStemKey(for url: URL) -> String {
        let dir = url.deletingLastPathComponent().standardizedFileURL.path
        let stem = url.deletingPathExtension().lastPathComponent.lowercased()
        return "\(dir)|\(stem)"
    }

    static func execute(
        candidates: [CardImportCandidate],
        options: CardImportOptions,
        autoSyncXMP: Bool = false,
        onProgress: ((Int, Int, String) -> Void)? = nil
    ) throws -> CardImportResult {
        let fm = FileManager.default
        var seen = Set<String>()
        var uniqueCandidates: [CardImportCandidate] = []
        for c in candidates {
            let p = c.url.standardizedFileURL.path
            if seen.insert(p).inserted { uniqueCandidates.append(c) }
        }

        var result = CardImportResult()
        let baseDest = buildBaseDestination(options: options)
        try fm.createDirectory(at: baseDest, withIntermediateDirectories: true)

        let sourceGroups = Dictionary(grouping: uniqueCandidates, by: { pairedStemKey(for: $0.url) })
        for (index, item) in uniqueCandidates.enumerated() {
            onProgress?(index, uniqueCandidates.count, item.fileName)
            let targetDir = destinationFolder(for: item, baseDest: baseDest, policy: options.subfolderPolicy)
            do {
                try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
                let preferred = targetDir.appendingPathComponent(item.fileName)
                let paired = (sourceGroups[pairedStemKey(for: item.url)]?.count ?? 0) > 1
                if options.skipExistingDuplicates && fm.fileExists(atPath: preferred.path)
                    && existingFileMatches(preferred, expectedSize: item.fileSize) {
                    result.skippedDuplicates += 1
                    continue
                }
                let dest = OrganizeFilesEngine.uniqueDestinationURL(for: preferred) { url in
                    fm.fileExists(atPath: url.path) || !BridgeFolderStore.existingSidecarURLs(for: url).isEmpty
                }
                guard BridgeFolderStore.existingSidecarURLs(for: dest).isEmpty else {
                    throw CocoaError(.fileWriteFileExists)
                }
                try fm.copyItem(at: item.url, to: dest)
                if options.unlockProtectedCopies {
                    unlockLocalCopy(at: dest)
                }

                // 连带拷贝卡上可能存在的外置旁档
                var copiedPhosSidecar = false
                for sp in BridgeFolderStore.existingSidecarPairs(for: item.url, targetImageURL: dest) {
                    let isJSON = sp.to.pathExtension == "json"
                    let target = paired ? (isJSON ? SidecarStore.url(for: dest) : dest.appendingPathExtension("xmp")) : sp.to
                    // Qualified files are enumerated first. Keep those when a legacy shared record also exists.
                    if paired && target != sp.to && fm.fileExists(atPath: target.path) { continue }
                    try fm.copyItem(at: sp.from, to: target)
                    if options.unlockProtectedCopies { unlockLocalCopy(at: target) }
                    if isJSON { copiedPhosSidecar = true }
                }

                let shouldMarkPicked = options.markProtectedAsPicked && item.isCameraProtected
                if !copiedPhosSidecar, options.writePhosSidecarForRatings,
                   (item.rating > 0 || item.rejected || item.colorLabel != .none || shouldMarkPicked) {
                    var sc = try SidecarStore.editingRecord(for: dest)
                    sc.rating = item.rating
                    sc.picked = sc.picked || shouldMarkPicked
                    sc.colorLabel = item.colorLabel
                    sc.rejected = item.rejected
                    try SidecarStore.write(sc, for: dest)
                    if autoSyncXMP {
                        try XMPSidecar.write(sc, for: dest, sharedStem: paired ? true : nil)
                    }
                }

                if result.firstDestinationFolder == nil {
                    result.firstDestinationFolder = targetDir
                }
                result.importedURLs.append(dest)
            } catch {
                result.failed.append((url: item.url, reason: error.localizedDescription))
            }
        }
        onProgress?(uniqueCandidates.count, uniqueCandidates.count, "")
        return result
    }

    private static func buildBaseDestination(options: CardImportOptions) -> URL {
        let trimmed = options.customSubfolder
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        if trimmed.isEmpty { return options.destinationRoot }
        return options.destinationRoot.appendingPathComponent(trimmed, isDirectory: true)
    }

    private static func destinationFolder(
        for candidate: CardImportCandidate,
        baseDest: URL,
        policy: CardImportSubfolderPolicy
    ) -> URL {
        let ratingFolder = candidate.rating > 0 ? "\(min(5, candidate.rating))星" : "无星级"
        switch policy {
        case .flat:
            return baseDest
        case .byCaptureDate:
            let folderName = sanitizeFolderPart(candidate.captureDay)
            return baseDest.appendingPathComponent(folderName, isDirectory: true)
        case .byDateAndCamera:
            let dayPart = sanitizeFolderPart(candidate.captureDay)
            let camPart = sanitizeFolderPart(candidate.cameraModel)
            let combined = camPart.isEmpty ? dayPart : "\(dayPart)_\(camPart)"
            return baseDest.appendingPathComponent(combined, isDirectory: true)
        case .byRating:
            return baseDest.appendingPathComponent(ratingFolder, isDirectory: true)
        case .byDateAndRating:
            let dayPart = sanitizeFolderPart(candidate.captureDay)
            return baseDest
                .appendingPathComponent(dayPart, isDirectory: true)
                .appendingPathComponent(ratingFolder, isDirectory: true)
        }
    }

    private static func sanitizeFolderPart(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\\0")
        let clean = raw.components(separatedBy: invalid).joined(separator: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? "Photos" : clean
    }

    private static func existingFileMatches(_ url: URL, expectedSize: Int64) -> Bool {
        guard expectedSize > 0,
              let rv = try? url.resourceValues(forKeys: [.fileSizeKey]),
              let existingSize = rv.fileSize else { return false }
        return Int64(existingSize) == expectedSize
    }

    static func unlockLocalCopy(at url: URL) {
        var rv = URLResourceValues()
        rv.isUserImmutable = false
        var mutableURL = url
        try? mutableURL.setResourceValues(rv)
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let posix = (attrs[.posixPermissions] as? NSNumber)?.intValue {
            let nextMode = posix | 0o644
            if nextMode != posix {
                try? FileManager.default.setAttributes([.posixPermissions: nextMode], ofItemAtPath: url.path)
            }
        }
    }

    private static func categorizedFormat(for url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        if Engine.rawSet.contains(ext) { return "RAW" }
        if ["heic", "heif", "hif", "avif"].contains(ext) { return "HEIF" }
        if ["jpg", "jpeg", "jpe", "jfif"].contains(ext) { return "JPEG" }
        if ext == "png" { return "PNG" }
        if ["tif", "tiff"].contains(ext) { return "TIFF" }
        return ext.uppercased()
    }
}
