import AppKit
import CryptoKit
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
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: rootURL.path, isDirectory: &isDir),
              isDir.boolValue,
              fm.isReadableFile(atPath: rootURL.path), !Task.isCancelled else { return nil }
        let keySet = Set(prefetchKeys)
        var photos: [ScannedPhotoFile] = []
        var sidecarMap: [String: URL] = [:]
        var volumeFlags = PhotoFileKey.DirectoryCache()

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
                sidecarMap[PhotoFileKey.path(fileURL, sensitive: volumeFlags.sensitive(for: fileURL))] = fileURL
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
            var rootFailed = false
            guard let enumerator = fm.enumerator(
                at: rootURL,
                includingPropertiesForKeys: prefetchKeys,
                options: [.skipsHiddenFiles, .skipsPackageDescendants],
                errorHandler: { url, _ in
                    if url.standardizedFileURL.path == rootURL.standardizedFileURL.path { rootFailed = true }
                    return !rootFailed && !Task.isCancelled
                }
            ) else { return nil }
            for case let fileURL as URL in enumerator {
                if Task.isCancelled { return CardDirectoryScanResult(photos: [], sidecarMap: [:]) }
                process(fileURL)
            }
            if rootFailed { return nil }
        } else {
            guard let topLevelFiles = try? fm.contentsOfDirectory(
                at: rootURL, includingPropertiesForKeys: prefetchKeys, options: [.skipsHiddenFiles]
            ) else { return nil }
            for fileURL in topLevelFiles {
                if Task.isCancelled { return CardDirectoryScanResult(photos: [], sidecarMap: [:]) }
                process(fileURL)
            }
        }

        if Task.isCancelled { return nil }
        var keyed = photos.map { (path: $0.url.path, entry: $0) }
        do {
            try keyed.sort {
                try Task.checkCancellation()
                return $0.path.localizedStandardCompare($1.path) == .orderedAscending
            }
        } catch { return nil }
        photos = keyed.map(\.entry)
        return CardDirectoryScanResult(photos: photos, sidecarMap: sidecarMap)
    }

    static func probeSingleFile(url: URL) -> ScannedPhotoFile? {
        let name = url.lastPathComponent
        if name.hasPrefix("._") { return nil }
        let ext = url.pathExtension.lowercased()
        let lowerName = name.lowercased()
        if ext == "xmp" || lowerName.hasSuffix(".rawforge.json") { return nil }
        guard Engine.browseSet.contains(ext) else { return nil }
        let keySet = Set(prefetchKeys)
        let rv = try? url.resourceValues(forKeys: keySet)
        if rv?.isRegularFile == false { return nil }
        return ScannedPhotoFile(
            url: url,
            fileSize: Int64(rv?.fileSize ?? 0),
            creationDate: rv?.creationDate,
            modificationDate: rv?.contentModificationDate,
            isUserImmutable: rv?.isUserImmutable,
            isWritable: rv?.isWritable
        )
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

    static func loadSidecarIfIndexed(for imageURL: URL, sidecarMap: [String: URL], cameraModel: String,
                                     caseSensitive: Bool? = nil) -> Sidecar? {
        guard !sidecarMap.isEmpty else { return nil }

        let sensitive = caseSensitive ?? PhotoFileKey.caseSensitive(directory: imageURL.deletingLastPathComponent())
        // Normalize the file path once. The index uses the same volume-specific
        // case rule for both full-name and legacy stem companions.
        let file = imageURL.standardizedFileURL
        func key(_ url: URL) -> String { sensitive ? url.path : url.path.lowercased() }
        let full = key(file)
        let suffix = "." + SidecarStore.pathExtension
        let modern = sidecarMap[full + suffix]
        if let modern, let data = try? Data(contentsOf: modern),
           let record = try? JSONDecoder().decode(Sidecar.self, from: data) {
            return record
        }
        let stem = key(file.deletingPathExtension())
        // A damaged modern record must not silently revive a legacy JSON file.
        if modern == nil, let legacy = sidecarMap[stem + suffix],
           let data = try? Data(contentsOf: legacy),
           let record = try? JSONDecoder().decode(Sidecar.self, from: data) {
            return record
        }
        func xmp(_ path: String) -> URL? {
            sidecarMap[path + ".xmp"] ?? (sensitive ? sidecarMap[path + ".XMP"] : nil)
        }
        if let xmpURL = xmp(full) ?? xmp(stem),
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
            guard let rv = try? vol.resourceValues(forKeys: keys),
                  rv.volumeIsBrowsable != false,
                  rv.volumeIsLocal != false else { continue }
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
            // An ejectable external SSD containing a photo library is not a
            // camera card. Keep the no-marker fallback for removable media.
            guard rv?.volumeIsRemovable == true else { return nil }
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

    /// Resolve the deepest existing parent too: Foundation may leave an alias
    /// unresolved when the final export file or its subfolder is still missing.
    static func protectsLocation(_ url: URL, cards: [CameraCardVolume]) -> Bool {
        guard url.isFileURL else { return false }
        let fm = FileManager.default
        var existing = url
        while !fm.fileExists(atPath: existing.path), existing.path != "/" {
            let parent = existing.deletingLastPathComponent()
            guard parent != existing else { break }
            existing = parent
        }
        let resolved = existing.resolvingSymlinksInPath()
        let path = resolved.path
        for card in cards {
            for root in [card.volumeURL, card.scanRootURL] {
                let rootPath = root.resolvingSymlinksInPath().path
                if path == rootPath || path.hasPrefix(rootPath + "/") { return true }
            }
        }
        if isReadOnlyVolume(for: resolved) { return true }
        // Also cover the interval before asynchronous mount discovery completes.
        if path.hasPrefix("/Volumes/"), let volume = try? resolved.resourceValues(forKeys: [.volumeURLKey]).allValues[.volumeURLKey] as? URL,
           volume.path.hasPrefix("/Volumes/") {
            return fm.fileExists(atPath: volume.appendingPathComponent("DCIM").path)
                || fm.fileExists(atPath: volume.appendingPathComponent("AVF_INFO").path)
                || fm.fileExists(atPath: volume.appendingPathComponent("PRIVATE/SONY").path)
        }
        return false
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

enum CardImportSubfolderPolicy: String, Codable, CaseIterable, Sendable {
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

/// I04/I05：同一个导入根里，重复照片与候选文件的关系（用于预告与结果说明）。
enum CardImportDuplicateRelation: String, Sendable {
    case sameNameSameContent
    case autoNumberedSameContent
    case renamedSameContent
    case crossCategorySameContent

    var title: String {
        switch self {
        case .sameNameSameContent: return "同名同内容"
        case .autoNumberedSameContent: return "同内容已自动编号"
        case .renamedSameContent: return "同内容已改名"
        case .crossCategorySameContent: return "同内容在其他分类目录"
        }
    }
}

/// I05：同一内容已在导入根的其他分类目录（例如从「无星级」改为「5星」）时如何处理。
enum CardImportCrossCategoryPolicy: String, CaseIterable, Sendable {
    case updateAndReclassify
    case keepSeparateCopy
    case skip

    var title: String {
        switch self {
        case .updateAndReclassify: return "更新并归入新分类（移动，不重复）"
        case .keepSeparateCopy: return "另存一份到新分类"
        case .skip: return "仅跳过，保持原位置"
        }
    }
}

/// I03：跳过重复时，遇到本机人工精选与机内淘汰冲突，默认保留本机，不写盘。
enum CardImportDuplicateConflictPolicy: String, CaseIterable, Sendable {
    case preserveLocal
    case preferCamera

    var title: String {
        switch self {
        case .preserveLocal: return "仅跳过，保留本机人工标记"
        case .preferCamera: return "以机内淘汰为准"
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
    /// I10/I14：人工精选（xmpDM:good / 本机旁档 picked）与机内保护锁分开保存，绝不互相冒充。
    var picked: Bool = false
    /// §2.1：配对联动补出来的值（不是磁盘原值）。只用于确认页/探针区分「机内真实锁定、原星级、原色标」
    /// 与「联动结果」；不改变执行/落盘语义（isCameraProtected 等仍按第二轮 pairing 行为参与导入）。
    var isPairedRatingDerived: Bool = false
    var isPairedColorLabelDerived: Bool = false
    var isPairedProtectionDerived: Bool = false
    /// Snapshot the actual photo, not only the path on a removable volume.
    var scannedIdentity: String? = nil
}

struct CardScanProgress: Sendable {
    let completed: Int
    let total: Int
    let rawCandidates: [CardImportCandidate]
    let isFinished: Bool
}

struct CardImportOptions: Equatable, Sendable {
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
    // I10：配对联动默认只补空星级；色标、保护锁各自独立开关，默认不扩散。
    var syncPairedColorLabels: Bool = false
    var syncPairedProtection: Bool = false
    // I03/I05/I08：重复项处理策略。
    var mergeDuplicateMetadata: Bool = true
    var duplicateConflictPolicy: CardImportDuplicateConflictPolicy = .preserveLocal
    var crossCategoryPolicy: CardImportCrossCategoryPolicy = .updateAndReclassify
    // I06：AppState 已检测到的相机卡卷；导入目标落在卡内时阻止写回。
    var cardVolumes: [CameraCardVolume] = []
}

/// I10/I14：两个导入入口（选片区带入 / 按日期扫描）共用的配对联动策略。
/// 输入必须是**原始候选**（sidecar / 内嵌元数据 / 机内保护锁，未经展示组状态合并）；
/// 确认页展示的联动候选与最终导入值都由这里从原值重算，绝不能把联动结果再当原值。
struct CardImportPairedLinkage: Equatable, Sendable {
    var syncRatings: Bool = true
    var syncColorLabels: Bool = false
    var syncProtection: Bool = false

    func applied(to rawCandidates: [CardImportCandidate]) -> [CardImportCandidate] {
        var next = rawCandidates
        // 永远从原值重算：先清掉输入里可能残留的上一次派生标记，避免把联动结果当原值继续传播。
        for idx in next.indices {
            next[idx].isPairedRatingDerived = false
            next[idx].isPairedColorLabelDerived = false
            next[idx].isPairedProtectionDerived = false
        }
        guard syncRatings, !next.isEmpty else { return next }
        CardImportEngine.applyPairedRawJpgRatings(
            &next,
            syncColorLabels: syncColorLabels,
            syncProtection: syncProtection
        )
        return next
    }
}

/// 重复导入时发现的「本机人工标记 vs 机内标记」冲突（用于面板明细与验收）。
struct CardImportMetadataConflict: Identifiable, Equatable, Sendable {
    let candidateURL: URL
    let existingURL: URL
    let fileName: String
    let reason: String
    var id: String { candidateURL.path + "|" + existingURL.path }
}

struct CardImportResult {
    var importedURLs: [URL] = []
    var skippedDuplicates: Int = 0
    var metadataUpdated: Int = 0
    var failed: [(url: URL, reason: String)] = []
    var firstDestinationFolder: URL? = nil
    var destinationFolders: [URL] = []
    var wasCancelled: Bool = false
    /// I05：跨分类重复被移动归类后的最终位置。
    var reclassifiedURLs: [URL] = []
    /// I05/I06/I07/I08：给用户看的说明（跨分类归类、跳过原因、目标被阻止等）。
    var notices: [String] = []
    var duplicateConflicts: [CardImportMetadataConflict] = []
    /// I11：取消后尚未处理的候选（仅取消时非空），供「继续导入剩余」使用。
    var remainingCandidates: [CardImportCandidate] = []
    /// I06/I07：整批被阻止的原因（此时 failed 列出每个候选）。
    var blockingReason: String? = nil

    var recommendedOpenTarget: (folder: URL, enableSubfolders: Bool)? {
        guard !destinationFolders.isEmpty else {
            return firstDestinationFolder.map { ($0, false) }
        }
        if destinationFolders.count == 1 {
            return (destinationFolders[0], false)
        }
        let splitPaths = destinationFolders.map { $0.standardizedFileURL.pathComponents }
        guard var prefix = splitPaths.first else { return firstDestinationFolder.map { ($0, false) } }
        for comps in splitPaths.dropFirst() {
            var commonCount = 0
            let maxCount = min(prefix.count, comps.count)
            while commonCount < maxCount && prefix[commonCount] == comps[commonCount] {
                commonCount += 1
            }
            prefix = Array(prefix.prefix(commonCount))
        }
        guard !prefix.isEmpty else { return firstDestinationFolder.map { ($0, false) } }
        let commonURL = NSURL.fileURL(withPathComponents: prefix)?.standardizedFileURL
            ?? destinationFolders[0].deletingLastPathComponent()
        return (commonURL, true)
    }
}

/// I04/I05/I07/I08：单个候选在导入前的去向预告（与 execute 使用同一套查重与阻止规则）。
struct CardImportPlanItem: Identifiable {
    enum Outcome {
        case newFile(destination: URL, autoNumbered: Bool)
        case duplicate(existingURL: URL, relation: CardImportDuplicateRelation, metadataChanges: [String], conflictReasons: [String])
    }
    let candidate: CardImportCandidate
    let outcome: Outcome
    var id: URL { candidate.url }
}

/// I06/I13：导入结束后的自动推出判定（失败/取消/无新增都不推出，并说明卡仍挂载）。
enum CardImportEjectDisposition: Equatable {
    case notRequested
    case eject
    case keepNoNewFiles
    case keepFailed
    case keepCancelled
}

struct CardImportPreflight {
    var totalCandidates: Int = 0
    var items: [CardImportPlanItem] = []
    var duplicateCount: Int = 0
    var conflictCount: Int = 0
    var reclassifyCount: Int = 0
    var autoNumberCount: Int = 0
    var blockingReason: String? = nil

    var duplicateItems: [CardImportPlanItem] {
        items.filter { item in
            if case .duplicate = item.outcome { return true }
            return false
        }
    }

    var conflictItems: [CardImportPlanItem] {
        items.filter { item in
            if case .duplicate(_, _, _, let reasons) = item.outcome { return !reasons.isEmpty }
            return false
        }
    }
}

enum CardImportEngine {
    static func scan(
        rootURL: URL,
        syncPairedRatings: Bool = true,
        syncColorLabels: Bool = false,
        syncProtection: Bool = false
    ) -> [CardImportCandidate] {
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
            applyPairedRawJpgRatings(&candidates, syncColorLabels: syncColorLabels, syncProtection: syncProtection)
        }
        return candidates
    }

    static func scanStreaming(
        rootURL: URL,
        syncPairedRatings: Bool = true,
        syncColorLabels: Bool = false,
        syncProtection: Bool = false,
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
            syncColorLabels: syncColorLabels,
            syncProtection: syncProtection,
            concurrency: concurrency,
            onUpdate: onUpdate
        )
    }

    static func scanEntriesStreaming(
        entries: [ScannedPhotoFile],
        sidecarMap: [String: URL],
        volumeReadOnly: Bool,
        syncPairedRatings: Bool = true,
        syncColorLabels: Bool = false,
        syncProtection: Bool = false,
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
            applyPairedRawJpgRatings(&synced, syncColorLabels: syncColorLabels, syncProtection: syncProtection)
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
            isCameraProtected: isProtected,
            scannedIdentity: OrganizeDirectoryIdentity.fileID(entry.url) ?? ""
        )
    }

    private static func buildCandidate(
        entry: ScannedPhotoFile,
        sidecarMap: [String: URL],
        volumeReadOnly: Bool
    ) -> CardImportCandidate {
        let identity = OrganizeDirectoryIdentity.fileID(entry.url) ?? ""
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
            isCameraProtected: embedded.isCameraProtected,
            picked: sidecar?.picked ?? embedded.picked,
            scannedIdentity: identity
        )
    }

    private static let companionPhotoExtensions: Set<String> = ["jpg", "jpeg", "jpe", "hif", "heif", "heic"]

    static func isRawPhotoURL(_ url: URL) -> Bool {
        Engine.rawSet.contains(url.pathExtension.lowercased())
    }

    static func isCameraCompanionPhotoURL(_ url: URL) -> Bool {
        companionPhotoExtensions.contains(url.pathExtension.lowercased())
    }

    /// 让同目录、同主文件名（如 `DSC00001.ARW` 与 `DSC00001.JPG`/`.HIF`）共享机内星级；不跨到 PNG/TIFF/PSD 等无关格式。
    /// I10：评级只在「一方为 0、另一方非零」时补空值，两种非零评级冲突不自动改任何一方；
    /// 色标与保护锁各自独立开关（默认关闭），关闭时对应状态不扩散。
    /// 淘汰片（rejected）既不作为联动来源，也不被补星/补保护/补色标；人工精选 picked 不参与联动。
    static func applyPairedRawJpgRatings(
        _ candidates: inout [CardImportCandidate],
        syncColorLabels: Bool = false,
        syncProtection: Bool = false
    ) {
        // §2.1：每次从原始候选重算，先清掉上一次的派生态，再只给本轮真正补上的值打派生标记。
        for idx in candidates.indices {
            candidates[idx].isPairedRatingDerived = false
            candidates[idx].isPairedColorLabelDerived = false
            candidates[idx].isPairedProtectionDerived = false
        }
        var groups: [String: [Int]] = [:]
        var flags = PhotoFileKey.DirectoryCache()
        for idx in candidates.indices {
            let url = candidates[idx].url
            guard isRawPhotoURL(url) || isCameraCompanionPhotoURL(url) else { continue }
            let stemKey = PhotoFileKey.path(url.deletingPathExtension(), sensitive: flags.sensitive(for: url))
            groups[stemKey, default: []].append(idx)
        }
        for indices in groups.values where indices.count > 1 {
            guard indices.contains(where: { isRawPhotoURL(candidates[$0].url) }) else { continue }
            let nonzeroRatings = Set(indices.filter { !candidates[$0].rejected }.map { candidates[$0].rating }.filter { $0 > 0 })
            if nonzeroRatings.count == 1, let sharedRating = nonzeroRatings.first {
                for idx in indices where candidates[idx].rating == 0 && !candidates[idx].rejected {
                    candidates[idx].rating = sharedRating
                    candidates[idx].isPairedRatingDerived = true
                }
            }
            if syncProtection {
                let anyProtected = indices.contains { !candidates[$0].rejected && candidates[$0].isCameraProtected }
                if anyProtected {
                    for idx in indices where !candidates[idx].rejected {
                        if !candidates[idx].isCameraProtected {
                            candidates[idx].isPairedProtectionDerived = true
                        }
                        candidates[idx].isCameraProtected = true
                    }
                }
            }
            if syncColorLabels {
                let firstColor = indices.filter { !candidates[$0].rejected }.map { candidates[$0].colorLabel }.first { $0 != .none } ?? .none
                if firstColor != .none {
                    for idx in indices where candidates[idx].colorLabel == .none && !candidates[idx].rejected {
                        candidates[idx].colorLabel = firstColor
                        candidates[idx].isPairedColorLabelDerived = true
                    }
                }
            }
        }
    }

    static func pairedStemKey(for url: URL) -> String {
        BatchRenameEngine.collisionKey(url.deletingPathExtension())
    }

    /// I10/I14：从磁盘上的原始元数据重建单个候选（sidecar / 内嵌星级 / 机内保护锁 / picked），
    /// 供「选片区 → 导入确认」使用。浏览区 `PhotoItem.rating` 含展示用组星，不能直接当机内原值；
    /// 这里绕开展示组状态，同时读到用户已经落盘的手工修改（旁档）。找不到文件时返回 nil。
    static func rawBrowseCandidate(for url: URL) -> CardImportCandidate? {
        let fm = FileManager.default
        let std = url.standardizedFileURL
        guard fm.fileExists(atPath: std.path),
              let entry = CardDirectoryScanner.probeSingleFile(url: std) else { return nil }
        var sidecarMap: [String: URL] = [:]
        func registerSidecar(_ candidate: URL) {
            let key = BatchRenameEngine.collisionKey(candidate)
            guard fm.fileExists(atPath: candidate.path), sidecarMap[key] == nil else { return }
            sidecarMap[key] = candidate
        }
        registerSidecar(SidecarStore.url(for: std))
        registerSidecar(std.deletingPathExtension().appendingPathExtension("rawforge.json"))
        if let packet = XMPSidecar.existingPacket(at: std) { registerSidecar(packet) }
        if let packet = XMPSidecar.existingPacket(at: std.deletingPathExtension()) { registerSidecar(packet) }
        let volumeReadOnly = CameraCardDetector.isReadOnlyVolume(for: std)
        return buildCandidate(entry: entry, sidecarMap: sidecarMap, volumeReadOnly: volumeReadOnly)
    }

    /// I06/I13：只有全部成功、未取消且确实新增了文件才自动推出；否则保留卡并说明原因。
    static func ejectDisposition(for result: CardImportResult, requested: Bool) -> CardImportEjectDisposition {
        guard requested else { return .notRequested }
        if result.wasCancelled { return .keepCancelled }
        if !result.failed.isEmpty { return .keepFailed }
        if result.importedURLs.isEmpty { return .keepNoNewFiles }
        return .eject
    }

    /// I13：最后一条可见反馈里的推出结果说明（保留卡原因 / 已推出 / 推出失败卡仍挂载）。
    static func ejectSummaryNote(
        for disposition: CardImportEjectDisposition,
        cardName: String,
        ejectSucceeded: Bool? = nil,
        failureReason: String? = nil
    ) -> String? {
        switch disposition {
        case .notRequested:
            return nil
        case .eject:
            if let ejectSucceeded, !ejectSucceeded {
                return "推出存储卡失败，卡仍挂载：\(failureReason ?? "未知错误")"
            }
            return "已推出存储卡「\(cardName)」"
        case .keepNoNewFiles:
            return "本次没有新增导入文件，已保留存储卡不自动推出"
        case .keepFailed:
            return "已保留存储卡不自动推出（存在失败项）；卡仍挂载，可重试或手动推出"
        case .keepCancelled:
            return "已保留存储卡不自动推出（导入已取消）；卡仍挂载，可重试或手动推出"
        }
    }

    // MARK: - I04/I05/I08 重复与冲突预检（与 execute 共用同一套内容索引规则）

    /// 在真正导入前预告每个候选的去向（新增 / 自动编号 / 重复跳过 / 更新 / 冲突 / 被阻止）。
    static func preflight(
        candidates: [CardImportCandidate],
        options: CardImportOptions,
        autoSyncXMP: Bool = false
    ) -> CardImportPreflight {
        var report = CardImportPreflight()
        var seen = Set<String>()
        var unique: [CardImportCandidate] = []
        for c in candidates {
            if seen.insert(c.url.standardizedFileURL.path).inserted { unique.append(c) }
        }
        report.totalCandidates = unique.count
        if let issue = customSubfolderResolutionIssue(options.customSubfolder, destinationRoot: options.destinationRoot) {
            report.blockingReason = issue
            return report
        }
        let baseDest = buildBaseDestination(options: options)
        if let issue = destinationOverlapReason(candidates: unique, baseDest: baseDest, options: options)
            ?? generatedDestinationIssue(unique, base: baseDest, options: options) {
            report.blockingReason = issue
            return report
        }
        var index = ContentIndex(baseDest: baseDest)
        var directories = [URL: PhotoDestinationDirectory]()
        func reserveDestination(for item: CardImportCandidate, preferred: URL) -> URL {
            let target = preferred.deletingLastPathComponent()
            let directory = directories[target] ?? PhotoDestinationDirectory(target)
            directories[target] = directory
            let destination = directory.reserveUnique(preferred)
            if options.skipExistingDuplicates {
                index.register(url: destination, size: item.fileSize, previewSource: item.url)
            }
            return destination
        }
        for item in unique {
            if Task.isCancelled { return report }
            let targetDir = destinationFolder(for: item, baseDest: baseDest, policy: options.subfolderPolicy)
            let preferred = targetDir.appendingPathComponent(item.fileName)
            if options.skipExistingDuplicates,
               let match = index.findDuplicate(for: item, preferred: preferred) {
                var changes: [String] = []
                var conflicts: [String] = []
                let sameDir = foldedDirectoryKey(match.url.deletingLastPathComponent())
                    == foldedDirectoryKey(targetDir)
                if !sameDir && options.crossCategoryPolicy == .keepSeparateCopy {
                    // 用户明确选择「另存一份」：预告按新增处理（结果会复制一份到新分类目录）。
                    let dest = reserveDestination(for: item, preferred: preferred)
                    report.items.append(CardImportPlanItem(
                        candidate: item,
                        outcome: .newFile(destination: dest, autoNumbered: dest.lastPathComponent != item.fileName)
                    ))
                    if dest.lastPathComponent != item.fileName { report.autoNumberCount += 1 }
                    continue
                }
                if sameDir {
                    do {
                        let current = try SidecarStore.editingRecord(for: match.url, cameraModel: item.cameraModel)
                        let plan = mergedDuplicateMetadata(current: current, item: item, options: options)
                        changes = plan.changes
                        conflicts = plan.conflicts
                    } catch {
                        conflicts = ["已有编辑旁档损坏或无法读取：本轮仅跳过，不覆盖原文件"]
                    }
                } else if options.crossCategoryPolicy == .skip {
                    changes = []
                } else if options.crossCategoryPolicy == .keepSeparateCopy {
                    changes = ["按选择另存一份到新分类目录"]
                } else {
                    if let current = try? SidecarStore.editingRecord(for: match.url, cameraModel: item.cameraModel) {
                        let plan = mergedDuplicateMetadata(current: current, item: item, options: options)
                        changes = plan.changes
                        conflicts = plan.conflicts
                    } else {
                        conflicts = ["已有编辑旁档损坏或无法读取：无法更新归入新分类"]
                    }
                }
                report.items.append(CardImportPlanItem(
                    candidate: item,
                    outcome: .duplicate(
                        existingURL: match.url,
                        relation: match.relation,
                        metadataChanges: changes,
                        conflictReasons: conflicts
                    )
                ))
                report.duplicateCount += 1
                if !conflicts.isEmpty { report.conflictCount += 1 }
                if !sameDir && options.crossCategoryPolicy == .updateAndReclassify && conflicts.isEmpty {
                    report.reclassifyCount += 1
                }
            } else {
                let dest = reserveDestination(for: item, preferred: preferred)
                let autoNumbered = dest.lastPathComponent != item.fileName
                report.items.append(CardImportPlanItem(
                    candidate: item,
                    outcome: .newFile(destination: dest, autoNumbered: autoNumbered)
                ))
                if autoNumbered { report.autoNumberCount += 1 }
            }
        }
        return report
    }

    static func execute(
        candidates: [CardImportCandidate],
        options: CardImportOptions,
        autoSyncXMP: Bool = false,
        shouldCancel: (@Sendable () -> Bool)? = nil,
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
        var recordedDestDirs = Set<String>()
        func touchDirectory(_ dir: URL) {
            let key = foldedDirectoryKey(dir)
            if recordedDestDirs.insert(key).inserted {
                result.destinationFolders.append(dir)
                if result.firstDestinationFolder == nil { result.firstDestinationFolder = dir }
            }
        }
        func failAll(_ reason: String) {
            result.blockingReason = reason
            result.notices.append(reason)
            result.failed = uniqueCandidates.map { (url: $0.url, reason: reason) }
        }

        // I07：自定义子目录必须是所选目录下的单层合法名称，解析后仍位于所选目录内。
        if let issue = customSubfolderResolutionIssue(options.customSubfolder, destinationRoot: options.destinationRoot) {
            failAll(issue)
            return result
        }
        let baseDest = buildBaseDestination(options: options)
        // I06：源等于目标、目标在源目录内/包含源、目标写回相机卡卷 → 整批阻止（不建目录、不写任何旁档）。
        if let issue = destinationOverlapReason(candidates: uniqueCandidates, baseDest: baseDest, options: options)
            ?? generatedDestinationIssue(uniqueCandidates, base: baseDest, options: options) {
            failAll(issue)
            return result
        }
        do {
            try fm.createDirectory(at: baseDest, withIntermediateDirectories: true)
        } catch {
            failAll("无法创建导入目标目录：\(error.localizedDescription)")
            return result
        }

        // Pin the actual folder after creation, even if the sheet originally
        // only had an existing ancestor. Never continue into a replacement.
        let rootIdentity = OrganizeDirectoryIdentity(baseDest)
        var destinations = [baseDest: rootIdentity]
        let locationChanged = L10n.tr("来源或目标已改变。请重新扫描后再导入。")
        func checkLocation(_ target: URL) throws {
            guard rootIdentity.pinnedExistingDirectory, rootIdentity.stillMatches,
                  destinations[target]?.stillMatches != false,
                  destinationIssue(target, within: baseDest, cards: options.cardVolumes) == nil else {
                throw NSError(domain: "Phos.CardImport", code: 4, userInfo: [NSLocalizedDescriptionKey: locationChanged])
            }
        }
        func prepareDirectory(_ directory: URL) throws {
            try checkLocation(directory)
            if destinations[directory] == nil {
                try fm.createDirectory(at: directory, withIntermediateDirectories: true)
                let pin = OrganizeDirectoryIdentity(directory)
                guard pin.pinnedExistingDirectory else { throw CocoaError(.fileNoSuchFile) }
                destinations[directory] = pin
                try checkLocation(directory)
            }
        }

        var contentIndex = ContentIndex(baseDest: baseDest)
        let pairedCounts = Dictionary(grouping: uniqueCandidates, by: { pairedStemKey(for: $0.url) }).mapValues(\.count)
        var processed = 0
        var processedURLs = Set<String>()

        for (index, item) in uniqueCandidates.enumerated() {
            if shouldCancel?() == true || Task.isCancelled {
                result.wasCancelled = true
                break
            }
            onProgress?(index, uniqueCandidates.count, item.fileName)
            // A slow progress consumer can outlive a disconnect or a cancel request.
            if shouldCancel?() == true || Task.isCancelled {
                result.wasCancelled = true
                break
            }
            let targetDir = destinationFolder(for: item, baseDest: baseDest, policy: options.subfolderPolicy)
            if let issue = destinationIssue(targetDir, within: baseDest, cards: options.cardVolumes) {
                result.failed.append((url: item.url, reason: issue))
                processed += 1
                processedURLs.insert(item.url.standardizedFileURL.path)
                continue
            }
            var createdFiles: [URL] = []
            let tempStageURL = targetDir.appendingPathComponent(".phos-import-\(UUID().uuidString).tmp.\(item.url.pathExtension)")
            defer {
                if destinations[targetDir]?.stillMatches == true, rootIdentity.stillMatches {
                    try? fm.removeItem(at: tempStageURL)
                }
            }
            let paired = (pairedCounts[pairedStemKey(for: item.url)] ?? 0) > 1
            let shouldMarkPicked = options.markProtectedAsPicked && item.isCameraProtected

            do {
                let preferred = targetDir.appendingPathComponent(item.fileName)
                let identity = item.scannedIdentity ?? OrganizeDirectoryIdentity.fileID(item.url)
                func validate() throws {
                    try Task.checkCancellation()
                    guard let identity, !identity.isEmpty, OrganizeDirectoryIdentity.fileID(item.url) == identity else {
                        throw NSError(domain: "Phos.CardImport", code: 3, userInfo: [
                            NSLocalizedDescriptionKey: L10n.tr("原片已被替换或移走，未处理。")
                        ])
                    }
                    try checkLocation(targetDir)
                }
                try validate()

                if options.skipExistingDuplicates,
                   let match = contentIndex.findDuplicate(for: item, preferred: preferred) {
                    try validate()
                    let existingDir = match.url.deletingLastPathComponent()
                    let sameDir = foldedDirectoryKey(existingDir) == foldedDirectoryKey(targetDir)
                    if !sameDir {
                        switch options.crossCategoryPolicy {
                        case .skip:
                            result.skippedDuplicates += 1
                            result.notices.append("同一照片已在「\(existingDir.lastPathComponent)」，已按选择跳过：\(item.fileName)")
                            touchDirectory(existingDir)
                            processed += 1
                            processedURLs.insert(item.url.standardizedFileURL.path)
                            continue
                        case .keepSeparateCopy:
                            result.notices.append("同一照片已在「\(existingDir.lastPathComponent)」，按选择另存一份到「\(targetDir.lastPathComponent)」：\(item.fileName)")
                        case .updateAndReclassify:
                            let currentRecord = try SidecarStore.editingRecord(for: match.url, cameraModel: item.cameraModel)
                            let plan = mergedDuplicateMetadata(current: currentRecord, item: item, options: options)
                            if !plan.conflicts.isEmpty {
                                result.skippedDuplicates += 1
                                result.duplicateConflicts.append(CardImportMetadataConflict(
                                    candidateURL: item.url, existingURL: match.url,
                                    fileName: item.fileName, reason: plan.conflicts.joined(separator: "；")
                                ))
                                result.notices.append("「\(item.fileName)」本机已人工精选、机内标记淘汰：仅跳过，保留本机标记（仍在「\(existingDir.lastPathComponent)」）")
                                touchDirectory(existingDir)
                                processed += 1
                                processedURLs.insert(item.url.standardizedFileURL.path)
                                continue
                            }
                            try prepareDirectory(targetDir)
                            let outcome = try reclassifyCrossCategoryDuplicate(
                                item: item, existingURL: match.url, to: targetDir, paired: paired,
                                options: options, autoSyncXMP: autoSyncXMP, index: &contentIndex, fm: fm
                            )
                            result.skippedDuplicates += 1
                            if outcome.metadataUpdated { result.metadataUpdated += 1 }
                            result.reclassifiedURLs.append(outcome.finalURL)
                            result.notices.append("同一照片已在「\(existingDir.lastPathComponent)」，已更新并归入「\(targetDir.lastPathComponent)」：\(outcome.finalURL.lastPathComponent)")
                            touchDirectory(targetDir)
                            processed += 1
                            processedURLs.insert(item.url.standardizedFileURL.path)
                            continue
                        }
                    } else {
                        result.skippedDuplicates += 1
                        let existingRecord: Sidecar
                        do {
                            existingRecord = try SidecarStore.editingRecord(for: match.url, cameraModel: item.cameraModel)
                        } catch {
                            throw NSError(domain: "Phos.CardImport", code: 1, userInfo: [
                                NSLocalizedDescriptionKey: "已有编辑旁档损坏或无法读取，未写入任何更改，原文件已保留；请修复或移除旁档后重试。"
                            ])
                        }
                        let plan = mergedDuplicateMetadata(current: existingRecord, item: item, options: options)
                        if !plan.conflicts.isEmpty {
                            result.duplicateConflicts.append(CardImportMetadataConflict(
                                candidateURL: item.url, existingURL: match.url,
                                fileName: item.fileName, reason: plan.conflicts.joined(separator: "；")
                            ))
                            result.notices.append("「\(item.fileName)」本机已人工精选、机内标记淘汰：仅跳过，保留本机标记")
                            touchDirectory(existingDir)
                        } else {
                            if !plan.changes.isEmpty {
                                let updated = try applyDuplicateMetadataUpdate(
                                    url: match.url, next: plan.sidecar, paired: paired,
                                    autoSyncXMP: autoSyncXMP, fm: fm
                                )
                                if updated { result.metadataUpdated += 1 }
                            }
                            touchDirectory(existingDir)
                        }
                        processed += 1
                        processedURLs.insert(item.url.standardizedFileURL.path)
                        continue
                    }
                }

                try Task.checkCancellation()
                try prepareDirectory(targetDir)
                let dest = OrganizeFilesEngine.uniqueDestinationURL(for: preferred) { url in
                    fm.fileExists(atPath: url.path) || !BridgeFolderStore.existingSidecarURLs(for: url).isEmpty
                }
                guard BridgeFolderStore.existingSidecarURLs(for: dest).isEmpty else {
                    throw CocoaError(.fileWriteFileExists)
                }

                // I02：先拷到暂存文件并校验通过，旁档或元写盘任一步失败立即回滚已创建文件
                try fm.copyItem(at: item.url, to: tempStageURL)
                try validate()
                guard OrganizeDirectoryIdentity.fileID(tempStageURL) != nil else { throw CocoaError(.fileReadUnknown) }
                if options.unlockProtectedCopies {
                    unlockLocalCopy(at: tempStageURL)
                }
                try fm.moveItem(at: tempStageURL, to: dest)
                createdFiles.append(dest)

                for sp in BridgeFolderStore.existingSidecarPairs(for: item.url, targetImageURL: dest) {
                    try requireRegularPacket(sp.from)
                    let isJSON = sp.to.pathExtension == "json"
                    let target = paired ? (isJSON ? SidecarStore.url(for: dest) : dest.appendingPathExtension("xmp")) : sp.to
                    // Qualified files are enumerated first. Keep those when a legacy shared record also exists.
                    if paired && target != sp.to && fm.fileExists(atPath: target.path) { continue }
                    try fm.copyItem(at: sp.from, to: target)
                    createdFiles.append(target)
                    try requireRegularPacket(target)
                    if options.unlockProtectedCopies { unlockLocalCopy(at: target) }
                }

                // I05 / I06：无论原卡是否已有旁档，独立落实 markProtectedAsPicked 并强约束 picked/rejected 互斥
                // I10/I14：人工/机内精选（item.picked）与机内保护锁分开落盘，不靠 isCameraProtected 冒充。
                if (options.writePhosSidecarForRatings && (item.rating > 0 || item.rejected || item.colorLabel != .none || item.picked))
                    || shouldMarkPicked {
                    var sc = try SidecarStore.editingRecord(for: dest, cameraModel: item.cameraModel)
                    if options.writePhosSidecarForRatings {
                        if item.rating > sc.rating { sc.rating = min(max(item.rating, 0), 5) }
                        if sc.colorLabel == .none && item.colorLabel != .none { sc.colorLabel = item.colorLabel }
                        if item.rejected {
                            sc.rejected = true
                            sc.picked = false
                        }
                        if item.picked && !item.rejected && !sc.rejected { sc.picked = true }
                    }
                    if shouldMarkPicked && !item.rejected && !sc.rejected {
                        sc.picked = true
                    }
                    if sc.rejected { sc.picked = false }

                    let scURL = SidecarStore.url(for: dest)
                    let scExisted = fm.fileExists(atPath: scURL.path)
                    try SidecarStore.write(sc, for: dest)
                    if !scExisted { createdFiles.append(scURL) }

                    if autoSyncXMP {
                        let xmpURL = paired ? dest.appendingPathExtension("xmp") : XMPSidecar.writeURL(for: dest)
                        let xmpExisted = fm.fileExists(atPath: xmpURL.path)
                        try XMPSidecar.write(sc, for: dest, sharedStem: paired ? true : nil)
                        if !xmpExisted { createdFiles.append(xmpURL) }
                    }
                }

                contentIndex.register(url: dest, size: item.fileSize)
                touchDirectory(targetDir)
                result.importedURLs.append(dest)
                processed += 1
                processedURLs.insert(item.url.standardizedFileURL.path)
            } catch {
                if destinations[targetDir]?.stillMatches == true, rootIdentity.stillMatches {
                    for created in createdFiles.reversed() { try? fm.removeItem(at: created) }
                }
                if error is CancellationError {
                    result.wasCancelled = true
                    break
                }
                result.failed.append((url: item.url, reason: error.localizedDescription))
                processed += 1
                processedURLs.insert(item.url.standardizedFileURL.path)
            }
        }

        if result.wasCancelled {
            result.remainingCandidates = uniqueCandidates.filter {
                !processedURLs.contains($0.url.standardizedFileURL.path)
            }
            onProgress?(processed, uniqueCandidates.count, "")
        } else {
            onProgress?(uniqueCandidates.count, uniqueCandidates.count, "")
        }
        return result
    }

    // MARK: - 重复项元数据合并 / 跨分类归类 / 写盘回滚

    private struct DuplicateMergePlan {
        var sidecar: Sidecar
        var changes: [String]
        var conflicts: [String]
    }

    /// 计算重复项应如何把机内标记合并进本机旁档；冲突时（默认保留本机）整项仅跳过，绝不写盘。
    private static func mergedDuplicateMetadata(
        current: Sidecar,
        item: CardImportCandidate,
        options: CardImportOptions
    ) -> DuplicateMergePlan {
        guard options.mergeDuplicateMetadata else {
            return DuplicateMergePlan(sidecar: current, changes: [], conflicts: [])
        }
        var next = current
        var changes: [String] = []
        var conflicts: [String] = []
        let shouldMarkPicked = options.markProtectedAsPicked && item.isCameraProtected
        if options.writePhosSidecarForRatings {
            if item.rejected && current.picked && !current.rejected {
                if options.duplicateConflictPolicy == .preferCamera {
                    next.rejected = true
                    next.picked = false
                    changes.append("人工精选→机内淘汰")
                } else {
                    conflicts.append("本机已人工精选，机内标记为淘汰")
                }
            } else if item.rejected && !current.rejected && !current.picked {
                next.rejected = true
                changes.append("机内淘汰")
            }
            let clampedRating = min(max(item.rating, 0), 5)
            if clampedRating > next.rating {
                changes.append("星级 \(next.rating)→\(clampedRating)")
                next.rating = clampedRating
            }
            if next.colorLabel == .none && item.colorLabel != .none {
                next.colorLabel = item.colorLabel
                changes.append("补色标")
            }
            if item.picked && !item.rejected && !next.rejected && !next.picked {
                next.picked = true
                changes.append("补精选")
            }
        }
        if shouldMarkPicked && !item.rejected && !next.rejected && !next.picked {
            next.picked = true
            changes.append("保护标为精选")
        }
        if next.rejected && next.picked {
            next.picked = false
            changes.append("解除与淘汰冲突的精选")
        }
        if !conflicts.isEmpty {
            return DuplicateMergePlan(sidecar: current, changes: [], conflicts: conflicts)
        }
        return DuplicateMergePlan(sidecar: next, changes: changes, conflicts: conflicts)
    }

    /// 写入重复项的元数据更新：先写 XMP（若启用），再写 JSON；任一步失败回滚已写部分，确认全部成功才计入更新数。
    private static func applyDuplicateMetadataUpdate(
        url: URL,
        next: Sidecar,
        paired: Bool,
        autoSyncXMP: Bool,
        fm: FileManager
    ) throws -> Bool {
        let jsonURL = SidecarStore.url(for: url)
        let priorJSON: Data? = fm.fileExists(atPath: jsonURL.path) ? try Data(contentsOf: jsonURL) : nil
        let xmpURL = XMPSidecar.writeURL(for: url, sharedStem: paired ? true : nil)
        let priorXMP: Data? = autoSyncXMP && fm.fileExists(atPath: xmpURL.path) ? try? Data(contentsOf: xmpURL) : nil
        var wroteXMP = false
        do {
            if autoSyncXMP {
                try XMPSidecar.write(next, for: url, sharedStem: paired ? true : nil)
                wroteXMP = true
            }
            try SidecarStore.write(next, for: url)
            return true
        } catch {
            if wroteXMP {
                if let priorXMP { try? priorXMP.write(to: xmpURL, options: .atomic) }
                else { try? fm.removeItem(at: xmpURL) }
            }
            if let priorJSON { try? priorJSON.write(to: jsonURL, options: .atomic) }
            else { try? fm.removeItem(at: jsonURL) }
            throw error
        }
    }

    private static func requireRegularPacket(_ url: URL) throws {
        guard OrganizeDirectoryIdentity.fileID(url) != nil else {
            throw NSError(domain: "Phos.CardImport", code: 5, userInfo: [
                NSLocalizedDescriptionKey: L10n.tr("照片或旁档是符号链接，请选择实际文件。")
            ])
        }
    }

    private struct ReclassifyOutcome {
        var finalURL: URL
        var metadataUpdated: Bool
    }

    /// I05：同一内容已在导入根的其他分类目录（如「无星级」→「5星」）：移动并更新标记，不另存第二份。
    private static func reclassifyCrossCategoryDuplicate(
        item: CardImportCandidate,
        existingURL: URL,
        to targetDir: URL,
        paired: Bool,
        options: CardImportOptions,
        autoSyncXMP: Bool,
        index: inout ContentIndex,
        fm: FileManager
    ) throws -> ReclassifyOutcome {
        let preferred = targetDir.appendingPathComponent(item.fileName)
        let dest = OrganizeFilesEngine.uniqueDestinationURL(for: preferred) { url in
            fm.fileExists(atPath: url.path) || !BridgeFolderStore.existingSidecarURLs(for: url).isEmpty
        }
        var moves: [(from: URL, to: URL, copied: Bool)] = []
        func transfer(_ from: URL, _ to: URL, shared: Bool = false) throws {
            try requireRegularPacket(from)
            if shared { try fm.copyItem(at: from, to: to) }
            else { try fm.moveItem(at: from, to: to) }
            moves.append((from, to, shared))
        }
        do {
            // Preserve both qualified and legacy packets. A shared stem belongs
            // to the remaining JPEG/RAW too, so take a private copy if needed.
            var siblings = XMPSidecar.SiblingIndex()
            let qualify = paired || siblings.hasSibling(dest)
            for packet in BridgeFolderStore.existingSidecarPairs(for: existingURL, targetImageURL: dest) {
                let shared = BridgeFolderStore.sharedSidecar(packet.from, of: existingURL, siblingIndex: &siblings)
                var target = packet.to
                if qualify {
                    let qualified = packet.to.pathExtension == "json"
                        ? SidecarStore.url(for: dest) : dest.appendingPathExtension(packet.to.pathExtension)
                    if qualified != target && fm.fileExists(atPath: qualified.path) {
                        // The first packet is the image-specific one. Leave the
                        // superseded shared record with the other source file.
                        guard shared else { throw CocoaError(.fileWriteFileExists) }
                        continue
                    }
                    target = qualified
                }
                try transfer(packet.from, target, shared: shared)
            }
            try transfer(existingURL, dest)

            var updated = false
            let current = try SidecarStore.editingRecord(for: dest, cameraModel: item.cameraModel)
            let plan = mergedDuplicateMetadata(current: current, item: item, options: options)
            if plan.conflicts.isEmpty && !plan.changes.isEmpty {
                _ = try applyDuplicateMetadataUpdate(
                    url: dest, next: plan.sidecar, paired: paired,
                    autoSyncXMP: autoSyncXMP, fm: fm
                )
                updated = true
            }
            index.register(url: dest, size: item.fileSize)
            let oldDir = existingURL.deletingLastPathComponent()
            if let rest = try? fm.contentsOfDirectory(atPath: oldDir.path), rest.isEmpty {
                try? fm.removeItem(at: oldDir)
            }
            return ReclassifyOutcome(finalURL: dest, metadataUpdated: updated)
        } catch {
            for step in moves.reversed() {
                if step.copied { try? fm.removeItem(at: step.to) }
                else { try? fm.moveItem(at: step.to, to: step.from) }
            }
            throw error
        }
    }

    // MARK: - 路径规范化与校验

    private static func foldedDirectoryKey(_ url: URL) -> String {
        let resolved = canonicalURL(url)
        return PhotoFileKey.path(resolved, sensitive: PhotoFileKey.caseSensitive(directory: resolved))
    }

    /// Validate generated directories independently of the selected root. An
    /// existing date, lens, or rating folder may be an alias to the source card.
    static func destinationIssue(_ target: URL, within root: URL, cards: [CameraCardVolume]) -> String? {
        let rootPath = canonicalURL(root).path
        let resolved = canonicalURL(target)
        let prefix = rootPath == "/" ? "/" : rootPath + "/"
        let isRoot = target.standardizedFileURL.path == root.standardizedFileURL.path
        guard (isRoot && resolved.path == rootPath) || resolved.path.hasPrefix(prefix) else {
            return L10n.tr("子目录指向所选目录之外，请更换目标或子目录。")
        }
        if CameraCardDetector.protectsLocation(resolved, cards: cards) {
            return L10n.tr("目标位于存储卡或只读卷，请选择本机可写文件夹。")
        }
        return nil
    }

    private static func generatedDestinationIssue(_ candidates: [CardImportCandidate], base: URL, options: CardImportOptions) -> String? {
        var checked = Set<URL>()
        for item in candidates {
            if item.fileName.isEmpty || item.fileName == "." || item.fileName == ".."
                || item.fileName.contains("/") || item.fileName.contains("\0") {
                return L10n.tr("文件名无效，请检查来源照片。")
            }
            let dest = destinationFolder(for: item, baseDest: base, policy: options.subfolderPolicy)
            if checked.insert(dest).inserted, let problem = destinationIssue(dest, within: base, cards: options.cardVolumes) {
                return problem
            }
        }
        return nil
    }

    /// 逐级解析已存在祖先的符号链接，再拼回尚不存在的尾部（用于目标目录尚未创建时的别名判断）。
    static func canonicalURL(_ url: URL) -> URL {
        let fm = FileManager.default
        var existing = url.standardizedFileURL
        var tail: [String] = []
        while !fm.fileExists(atPath: existing.path) && existing.path != "/" {
            tail.insert(existing.lastPathComponent, at: 0)
            existing = existing.deletingLastPathComponent()
        }
        var resolved = existing.resolvingSymlinksInPath().standardizedFileURL
        for name in tail { resolved.appendPathComponent(name, isDirectory: false) }
        return resolved.standardizedFileURL
    }

    /// 返回自定义子目录名称的校验错误；nil 表示可用（空=不用自定义子目录）。
    static func validateCustomSubfolder(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        if trimmed == "." || trimmed == ".." {
            return "自定义子目录不能是「.」或「..」，请填写所选目录下的单层文件夹名。"
        }
        if trimmed.contains("/") || trimmed.contains("\\") || trimmed.contains(":") || trimmed.contains("\0") {
            return "自定义子目录不能包含 / \\ : 等路径分隔符，请填写所选目录下的单层文件夹名。"
        }
        if trimmed.components(separatedBy: CharacterSet(charactersIn: "/\\")).contains(where: { $0 == "." || $0 == ".." || $0.isEmpty }) {
            return "自定义子目录不能包含「.」或「..」路径片段。"
        }
        return nil
    }

    /// 自定义子目录解析后必须仍位于用户所选保存目录内。
    static func customSubfolderResolutionIssue(_ raw: String, destinationRoot: URL) -> String? {
        if let issue = validateCustomSubfolder(raw) { return issue }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        let root = canonicalURL(destinationRoot)
        let dest = canonicalURL(destinationRoot.appendingPathComponent(trimmed, isDirectory: true))
        if dest.path == root.path || !dest.path.hasPrefix(root.path == "/" ? "/" : root.path + "/") {
            return "自定义子目录解析后超出所选保存目录，已阻止导入，不会在上级目录生成文件。"
        }
        return nil
    }

    /// I06：源等于目标、目标位于源目录内/包含源目录，或目标落在相机卡卷/只读卷上 → 返回阻止原因。
    static func destinationOverlapReason(
        candidates: [CardImportCandidate],
        baseDest: URL,
        options: CardImportOptions
    ) -> String? {
        let destPath = foldedDirectoryKey(baseDest)
        func inside(_ path: String, _ parent: String) -> Bool {
            path == parent || path.hasPrefix(parent == "/" ? "/" : parent + "/")
        }
        for card in options.cardVolumes {
            for root in [card.volumeURL, card.scanRootURL] {
                if inside(destPath, foldedDirectoryKey(root)) {
                    return "导入目标位于存储卡「\(card.name)」内，会写回原卡；请改选本机文件夹作为保存目录。"
                }
            }
        }
        // A regular image is necessarily below its containing folder. Resolve
        // each unique directory once instead of walking the card for each row.
        var visited = Set<URL>()
        for c in candidates {
            let dir = c.url.deletingLastPathComponent()
            if visited.insert(dir).inserted {
                let source = foldedDirectoryKey(dir)
                if inside(destPath, source) || inside(source, destPath) {
                    return "导入目标与来源目录重合（或互为上下级），会写回原片；请改选本机其他目录。"
                }
            }
        }
        if CameraCardDetector.protectsLocation(baseDest, cards: options.cardVolumes) {
            return "导入目标位于只读卷，无法写入；请改选本机可写目录。"
        }
        return nil
    }

    private static func stripAutoNumberSuffix(_ stem: String) -> String {
        guard let dash = stem.lastIndex(of: "-") else { return stem }
        let suffix = stem[stem.index(after: dash)...]
        guard !suffix.isEmpty, suffix.allSatisfy(\.isNumber) else { return stem }
        return String(stem[..<dash])
    }

    private static func classifyDuplicate(existingURL: URL, candidateURL: URL, targetDir: URL) -> CardImportDuplicateRelation {
        let eStem = existingURL.deletingPathExtension().lastPathComponent.lowercased()
        let cStem = candidateURL.deletingPathExtension().lastPathComponent.lowercased()
        if eStem == cStem { return .sameNameSameContent }
        let eBase = stripAutoNumberSuffix(eStem)
        let cBase = stripAutoNumberSuffix(cStem)
        if eBase == cStem || cBase == eStem || eBase == cBase { return .autoNumberedSameContent }
        return .renamedSameContent
    }

    /// I04/I05/I08：导入根内容索引。先按体积分桶，只对同体积文件做头尾+全量 SHA-256 比对；
    /// 既能找到已改名的同内容文件与自动编号后的文件，也能发现导入根其他分类目录里的同一张照片。
    struct ContentIndex {
        let baseDest: URL
        private let fm = FileManager.default
        private var bySize: [Int64: [URL]] = [:]
        private var shaCache: [String: Data] = [:]
        private var knownPaths = Set<String>()
        private var previewSources = [String: URL]()
        private var built = false

        init(baseDest: URL) { self.baseDest = baseDest }

        mutating func ensureBuilt() {
            guard !built else { return }
            built = true
            guard let enumerator = fm.enumerator(
                at: baseDest,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else { return }
            for case let url as URL in enumerator {
                if Task.isCancelled { return }
                let ext = url.pathExtension.lowercased()
                guard Engine.browseSet.contains(ext) else { continue }
                guard let rv = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      rv.isRegularFile == true, let size = rv.fileSize else { continue }
                let normalized = url.standardizedFileURL
                knownPaths.insert(foldedKey(normalized))
                bySize[Int64(size), default: []].append(normalized)
            }
        }

        mutating func register(url: URL, size: Int64, previewSource: URL? = nil) {
            let normalized = url.standardizedFileURL
            if let previewSource { previewSources[normalized.path] = previewSource }
            if knownPaths.insert(foldedKey(normalized)).inserted {
                bySize[size, default: []].append(normalized)
            }
        }

        private func foldedKey(_ url: URL) -> String {
            CardImportEngine.foldedDirectoryKey(url)
        }

        mutating func findDuplicate(
            for item: CardImportCandidate,
            preferred: URL
        ) -> (url: URL, relation: CardImportDuplicateRelation)? {
            ensureBuilt()
            var pool: [URL] = []
            var poolPaths = Set<String>()
            func add(_ u: URL) {
                if poolPaths.insert(foldedKey(u)).inserted { pool.append(u) }
            }
            if fm.fileExists(atPath: preferred.path) { add(preferred) }
            for u in bySize[item.fileSize] ?? [] { add(u) }
            let targetDir = preferred.deletingLastPathComponent()
            let targetKey = foldedKey(targetDir)
            let candidateStem = item.url.deletingPathExtension().lastPathComponent.lowercased()
            var matched: URL?
            for existing in pool {
                if Task.isCancelled { return nil }
                let source = previewSources[existing.standardizedFileURL.path] ?? existing
                guard fm.fileExists(atPath: source.path),
                      (try? source.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true else { continue }
                let sameDir = foldedKey(existing.deletingLastPathComponent()) == targetKey
                if !sameDir {
                    // I05：跨分类目录只核对同名/自动编号家族（例如 lake.JPG 从「无星级」改到「5星」）；
                    // 不同文件名的同内容照片不跨目录误判（避免把另一张重名不同的照片当重复）。
                    let existingStem = existing.deletingPathExtension().lastPathComponent.lowercased()
                    let related = existingStem == candidateStem
                        || CardImportEngine.stripAutoNumberSuffix(existingStem) == candidateStem
                        || CardImportEngine.stripAutoNumberSuffix(candidateStem) == existingStem
                    if !related { continue }
                }
                if CardImportEngine.existingFileMatchesContent(
                    source, sourceURL: item.url,
                    expectedSize: item.fileSize, shaCache: &shaCache
                ) {
                    matched = existing
                    break
                }
            }
            guard let matched else { return nil }
            let sameDir = foldedKey(matched.deletingLastPathComponent()) == targetKey
            let relation: CardImportDuplicateRelation = sameDir
                ? CardImportEngine.classifyDuplicate(existingURL: matched, candidateURL: item.url, targetDir: targetDir)
                : .crossCategorySameContent
            return (matched, relation)
        }
    }

    private static func buildBaseDestination(options: CardImportOptions) -> URL {
        let trimmed = options.customSubfolder
            .trimmingCharacters(in: .whitespacesAndNewlines)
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
        return clean.isEmpty || clean == "." || clean == ".." ? "Photos" : clean
    }

    private static func existingFileMatchesContent(
        _ existingURL: URL,
        sourceURL: URL,
        expectedSize: Int64,
        shaCache: inout [String: Data]
    ) -> Bool {
        guard expectedSize > 0,
              let rv = try? existingURL.resourceValues(forKeys: [.fileSizeKey]),
              let existingSize = rv.fileSize,
              Int64(existingSize) == expectedSize else { return false }
        if !headTailSlicesMatch(sourceURL, existingURL, size: UInt64(expectedSize)) {
            return false
        }
        guard let srcDigest = sha256Digest(of: sourceURL, cache: &shaCache),
              let dstDigest = sha256Digest(of: existingURL, cache: &shaCache) else {
            return false
        }
        return srcDigest == dstDigest
    }

    private static func headTailSlicesMatch(_ a: URL, _ b: URL, size: UInt64) -> Bool {
        guard let fhA = try? FileHandle(forReadingFrom: a),
              let fhB = try? FileHandle(forReadingFrom: b) else { return false }
        defer { try? fhA.close(); try? fhB.close() }
        let sliceLen = min(65_536, Int(size))
        guard let hA = try? fhA.read(upToCount: sliceLen),
              let hB = try? fhB.read(upToCount: sliceLen),
              hA == hB else { return false }
        if size <= UInt64(sliceLen * 2) { return true }
        let tailOffset = size - UInt64(sliceLen)
        guard (try? fhA.seek(toOffset: tailOffset)) != nil,
              (try? fhB.seek(toOffset: tailOffset)) != nil,
              let tA = try? fhA.read(upToCount: sliceLen),
              let tB = try? fhB.read(upToCount: sliceLen) else { return false }
        return tA == tB
    }

    private static func sha256Digest(of url: URL, cache: inout [String: Data]) -> Data? {
        let key = PhotoFileKey.canonical(url)
        if let cached = cache[key] { return cached }
        guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? fh.close() }
        var hasher = SHA256()
        while true {
            guard !Task.isCancelled else { return nil }
            do {
                let chunk = try autoreleasepool { try fh.read(upToCount: 262_144) }
                guard let chunk, !chunk.isEmpty else { break }
                hasher.update(data: chunk)
            } catch { return nil }
        }
        let digest = Data(hasher.finalize())
        cache[key] = digest
        return digest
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

    static func categorizedFormat(for url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        if Engine.rawSet.contains(ext) { return "RAW" }
        if ["heic", "heif", "hif", "avif"].contains(ext) { return "HEIF" }
        if ["jpg", "jpeg", "jpe", "jfif"].contains(ext) { return "JPEG" }
        if ext == "png" { return "PNG" }
        if ["tif", "tiff"].contains(ext) { return "TIFF" }
        return ext.uppercased()
    }
}
