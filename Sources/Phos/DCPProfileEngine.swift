import Foundation
import CoreImage
import CoreGraphics
import simd

/// Adobe DNG Camera Profile（.dcp）原生纯 Swift 二进制解析器与色彩查找管线（零第三方库、零 App 体积膨胀）。
/// 完整解析 TIFF/DNG IFD 标签：
/// - `ColorMatrix1/2` (50721/50722) & `CalibrationIlluminant1/2` (50778/50779)
/// - `ForwardMatrix1/2` (50964/50965)
/// - `ProfileName` (50936) & `UniqueCameraModelRestriction` (50931)
/// - `ProfileHueSatMapDims` (50937) + `ProfileHueSatMapData1/2` (50938/50939)
/// - `ProfileLookTableDims` (50981) + `ProfileLookTableData` (50982)
/// - `ProfileToneCurve` (50940)
struct DCPProfile: Equatable, Identifiable {
    struct CurvePoint: Equatable {
        let x: Double
        let y: Double
    }
    let id: String              // 文件名或内置标识
    let name: String            // 展示名称
    let cameraRestriction: String
    let isBuiltin: Bool
    let illuminant1: Int        // EXIF LightSource (17=StdA 2856K, 21=D65 6504K, 23=D50 5003K)
    let illuminant2: Int
    let colorMatrix1: [Double]  // 9 个值 (XYZ->Camera)
    let colorMatrix2: [Double]
    let forwardMatrix1: [Double] // 9 个值 (Camera->XYZ D50)
    let forwardMatrix2: [Double]
    let hueSatDims: [Int]       // [hueDivs, satDivs, valDivs]
    let hueSatData1: [Float]    // count * 3 (dHue deg, satScale, valScale)
    let hueSatData2: [Float]
    let lookTableDims: [Int]    // [hueDivs, satDivs, valDivs]
    let lookTableData: [Float]
    let hueSatEncoding: Int     // 51105: 0=Linear ProPhoto, 1=sRGB ProPhoto
    let lookTableEncoding: Int  // 51081: 0=Linear ProPhoto, 1=sRGB ProPhoto
    let toneCurve: [CurvePoint] // (x, y) 控制点对

    init(
        id: String,
        name: String,
        cameraRestriction: String,
        isBuiltin: Bool,
        illuminant1: Int,
        illuminant2: Int,
        colorMatrix1: [Double],
        colorMatrix2: [Double],
        forwardMatrix1: [Double],
        forwardMatrix2: [Double],
        hueSatDims: [Int],
        hueSatData1: [Float],
        hueSatData2: [Float],
        lookTableDims: [Int],
        lookTableData: [Float],
        toneCurve: [CurvePoint],
        hueSatEncoding: Int = 0,
        lookTableEncoding: Int = 0
    ) {
        self.id = id
        self.name = name
        self.cameraRestriction = cameraRestriction
        self.isBuiltin = isBuiltin
        self.illuminant1 = illuminant1
        self.illuminant2 = illuminant2
        self.colorMatrix1 = colorMatrix1
        self.colorMatrix2 = colorMatrix2
        self.forwardMatrix1 = forwardMatrix1
        self.forwardMatrix2 = forwardMatrix2
        self.hueSatDims = hueSatDims
        self.hueSatData1 = hueSatData1
        self.hueSatData2 = hueSatData2
        self.lookTableDims = lookTableDims
        self.lookTableData = lookTableData
        self.toneCurve = toneCurve
        self.hueSatEncoding = hueSatEncoding
        self.lookTableEncoding = lookTableEncoding
    }

    var hasCameraMatrix: Bool {
        forwardMatrix1.count == 9 || colorMatrix1.count == 9
    }

    var hasColorLook: Bool {
        !hueSatData1.isEmpty || !lookTableData.isEmpty || toneCurve.count >= 2 || hasCameraMatrix
    }
}

enum DCPProfileEngine {

    static let flatBuiltinID = "__flat__"
    static let vividBuiltinID = "__vivid__"
    static let portraitBuiltinID = "__portrait__"

    static var profilesDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Phos/CameraProfiles", isDirectory: true)
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var parsedCache: [String: DCPProfile] = [:]
    nonisolated(unsafe) private static var externalCatalog: [ExternalDCPRecord]? = nil
    private static let cubeCache = BoundedCache<String, Data>(capacity: 24)
    private static let cubeDim = 33

    private struct ExternalDCPRecord {
        let id: String
        let url: URL
        let name: String
        let cameraModel: String
    }

    struct ProfileChoice: Identifiable, Equatable {
        let id: String
        let name: String
        let subtitle: String
        let isDCP: Bool
    }

    static var systemAdobeProfileRoots: [URL] {
        [
            URL(fileURLWithPath: "/Library/Application Support/Adobe/CameraRaw/CameraProfiles", isDirectory: true),
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/Adobe/CameraRaw/CameraProfiles", isDirectory: true)
        ]
    }

    private static func ensureExternalCatalog() -> [ExternalDCPRecord] {
        lock.lock()
        if let hit = externalCatalog { lock.unlock(); return hit }
        lock.unlock()

        var found: [ExternalDCPRecord] = []
        let fm = FileManager.default
        for root in systemAdobeProfileRoots where fm.fileExists(atPath: root.path) {
            guard let en = fm.enumerator(at: root, includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in en where url.pathExtension.lowercased() == "dcp" {
                let baseName = url.deletingPathExtension().lastPathComponent
                let id = "adobe_dcp::" + url.path
                var cam = ""
                var prof = baseName
                for suffix in [
                    " Adobe Standard",
                    " Camera Standard", " Camera Vivid", " Camera Portrait", " Camera Neutral",
                    " Camera Faithful", " Camera Landscape", " Camera Monochrome",
                    " Camera Clear", " Camera Deep", " Camera Light",
                    " Camera ST", " Camera VV2", " Camera VV", " Camera NT",
                    " Camera PT", " Camera FL", " Camera SH", " Camera IN", " Camera BW"
                ] {
                    if baseName.hasSuffix(suffix) {
                        cam = String(baseName.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
                        prof = suffix.trimmingCharacters(in: .whitespaces)
                        break
                    }
                }
                found.append(ExternalDCPRecord(id: id, url: url, name: prof, cameraModel: cam))
            }
        }
        lock.lock()
        externalCatalog = found
        lock.unlock()
        return found
    }

    /// 根据 XMP 中的配置文件名（如 `"Adobe Standard"` / `"Camera ST"` / `"Camera Vivid"` / `.dcp` 文件名）及当前相机 EXIF 机型解析最佳 `.dcp` ID
    static func resolveProfileID(requestedName: String, cameraModel: String? = nil) -> String? {
        let req = requestedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !req.isEmpty else { return nil }
        let reqLower = req.lowercased()
        let camNorm = normalizeModel(cameraModel ?? "")

        let sonyAliasMap: [String: String] = [
            "camera standard": "camera st",
            "camera st": "camera standard",
            "camera vivid": "camera vv",
            "camera vv": "camera vivid",
            "camera portrait": "camera pt",
            "camera pt": "camera portrait",
            "camera neutral": "camera nt",
            "camera nt": "camera neutral",
            "camera monochrome": "camera bw",
            "camera bw": "camera monochrome"
        ]
        let aliasLower = sonyAliasMap[reqLower]

        let fm = FileManager.default
        if let files = try? fm.contentsOfDirectory(at: profilesDirectory, includingPropertiesForKeys: nil) {
            let dcps = files.filter { $0.pathExtension.lowercased() == "dcp" }
            if let exact = dcps.first(where: { $0.lastPathComponent.lowercased() == reqLower || $0.deletingPathExtension().lastPathComponent.lowercased() == reqLower }) {
                return exact.lastPathComponent
            }
            for url in dcps {
                if let p = loadProfile(id: url.lastPathComponent) {
                    let pLower = p.name.lowercased()
                    if (pLower == reqLower || (aliasLower != nil && pLower == aliasLower)) && (camNorm.isEmpty || normalizeModel(p.cameraRestriction).contains(camNorm) || camNorm.contains(normalizeModel(p.cameraRestriction))) {
                        return url.lastPathComponent
                    }
                }
            }
        }

        let ext = ensureExternalCatalog()
        guard !ext.isEmpty else { return nil }
        if !camNorm.isEmpty {
            let matchedCam = ext.filter {
                let c = normalizeModel($0.cameraModel)
                return !c.isEmpty && (c == camNorm || c.contains(camNorm) || camNorm.contains(c))
            }
            if let exact = matchedCam.first(where: { $0.name.lowercased() == reqLower || $0.url.deletingPathExtension().lastPathComponent.lowercased() == reqLower }) {
                return exact.id
            }
            if let aliasLower, let aliased = matchedCam.first(where: { $0.name.lowercased() == aliasLower }) {
                return aliased.id
            }
            if reqLower == "adobe color",
               let fallback = matchedCam.first(where: { $0.name.lowercased() == "adobe standard" }) {
                return fallback.id
            }
        }
        if let exactFile = ext.first(where: { $0.url.lastPathComponent.lowercased() == reqLower || $0.url.deletingPathExtension().lastPathComponent.lowercased() == reqLower }) {
            return exactFile.id
        }
        if !camNorm.isEmpty { return nil }
        if let firstByName = ext.first(where: { $0.name.lowercased() == reqLower || (aliasLower != nil && $0.name.lowercased() == aliasLower) }) {
            return firstByName.id
        }
        return nil
    }

    private static func normalizeModel(_ s: String) -> String {
        let lower = s.lowercased()
        var out = ""
        for scalar in lower.unicodeScalars where CharacterSet.alphanumerics.contains(scalar) {
            out.unicodeScalars.append(scalar)
        }
        return out
    }

    static let builtinProfiles: [ProfileChoice] = [
        ProfileChoice(id: "", name: "默认（标准）", subtitle: "原始解码输出", isDCP: false),
        ProfileChoice(id: flatBuiltinID, name: "中性线性（Flat）", subtitle: "压平反差保留最大动态范围", isDCP: false),
        ProfileChoice(id: vividBuiltinID, name: "鲜艳风光（Vivid）", subtitle: "加深蓝天绿叶与微反差", isDCP: false),
        ProfileChoice(id: portraitBuiltinID, name: "人像柔和（Portrait）", subtitle: "柔化肤色红黄过渡与高光滚降", isDCP: false)
    ]

    /// 列出所有可用配置文件：内置轻量配置文件 + 用户导入的 `.dcp` 文件
    static func availableProfiles() -> [ProfileChoice] {
        var list = builtinProfiles
        let fm = FileManager.default
        if let files = try? fm.contentsOfDirectory(at: profilesDirectory, includingPropertiesForKeys: nil) {
            let dcps = files.filter { $0.pathExtension.lowercased() == "dcp" }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            for url in dcps {
                let id = url.lastPathComponent
                if let p = loadProfile(id: id) {
                    let sub = p.cameraRestriction.isEmpty ? "Adobe DCP" : p.cameraRestriction
                    list.append(ProfileChoice(id: id, name: p.name, subtitle: sub, isDCP: true))
                }
            }
        }
        return list
    }

    /// 导入外部 `.dcp` 文件并安全校验，落盘至 `~/Library/Application Support/Phos/CameraProfiles/`
    @discardableResult
    static func importDCP(from sourceURL: URL) throws -> DCPProfile {
        let data = try Data(contentsOf: sourceURL)
        guard data.count <= 32 * 1024 * 1024 else {
            throw NSError(domain: "Phos", code: 401, userInfo: [NSLocalizedDescriptionKey: "DCP 文件超过 32 MB 限制"])
        }
        let parsed = try parseDCP(data: data, id: sourceURL.lastPathComponent)
        let fm = FileManager.default
        try fm.createDirectory(at: profilesDirectory, withIntermediateDirectories: true)
        let dest = profilesDirectory.appendingPathComponent(sourceURL.lastPathComponent)
        try data.write(to: dest, options: .atomic)
        lock.lock()
        parsedCache[dest.lastPathComponent] = parsed
        lock.unlock()
        return parsed
    }

    static func loadProfile(id: String) -> DCPProfile? {
        guard !id.isEmpty,
              id != flatBuiltinID, id != vividBuiltinID, id != portraitBuiltinID else { return nil }
        lock.lock()
        if let hit = parsedCache[id] { lock.unlock(); return hit }
        lock.unlock()
        let url: URL
        if id.hasPrefix("adobe_dcp::") {
            let path = String(id.dropFirst("adobe_dcp::".count))
            url = URL(fileURLWithPath: path)
        } else {
            url = profilesDirectory.appendingPathComponent(id)
        }
        guard let data = try? Data(contentsOf: url),
              let parsed = try? parseDCP(data: data, id: id) else { return nil }
        lock.lock()
        parsedCache[id] = parsed
        lock.unlock()
        return parsed
    }

    /// 供 `Engine.render` 在白平衡之后、主曝光与色彩分级之前应用相机配置文件。
    static func apply(
        _ img: CIImage,
        profileID: String,
        amount: Double = 1.0,
        temperatureKelvin: Double = 5500,
        inputIsCameraRGB: Bool = false
    ) -> CIImage {
        guard !profileID.isEmpty, amount > 0.001 else { return img }
        let clampedAmount = min(max(amount, 0.0), 2.0)

        let tempBucket = Int((temperatureKelvin / 250.0).rounded()) * 250
        let amtKey = Int((clampedAmount * 100).rounded())
        let cacheKey = "\(profileID)|\(amtKey)|\(tempBucket)|\(inputIsCameraRGB ? 1 : 0)"

        let cubeData: Data
        if let hit = cubeCache[cacheKey] {
            cubeData = hit
        } else {
            let built: Data?
            switch profileID {
            case flatBuiltinID:
                built = buildBuiltinCube(kind: .flat, amount: clampedAmount)
            case vividBuiltinID:
                built = buildBuiltinCube(kind: .vivid, amount: clampedAmount)
            case portraitBuiltinID:
                built = buildBuiltinCube(kind: .portrait, amount: clampedAmount)
            default:
                if let dcp = loadProfile(id: profileID) {
                    built = buildDCPCube(dcp: dcp, amount: clampedAmount,
                                         kelvin: Double(tempBucket),
                                         inputIsCameraRGB: inputIsCameraRGB)
                } else {
                    built = nil
                }
            }
            guard let built else { return img }
            cubeData = built
            cubeCache[cacheKey] = cubeData
        }

        guard let f = CIFilter(name: "CIColorCube") else { return img }
        f.setValue(cubeDim, forKey: "inputCubeDimension")
        f.setValue(cubeData, forKey: "inputCubeData")
        f.setValue(true, forKey: "inputExtrapolate")
        f.setValue(img, forKey: kCIInputImageKey)
        return (f.outputImage ?? img).cropped(to: img.extent)
    }

    // MARK: - Adobe DCP 二进制（TIFF IFD）解析器

    static func parseDCP(data: Data, id: String) throws -> DCPProfile {
        guard data.count >= 16 else {
            throw NSError(domain: "Phos", code: 402, userInfo: [NSLocalizedDescriptionKey: "无效的 DCP 文件头"])
        }
        let b0 = data[0], b1 = data[1]
        let littleEndian: Bool
        if b0 == 0x49 && b1 == 0x49 { littleEndian = true }       // "II"
        else if b0 == 0x4D && b1 == 0x4D { littleEndian = false } // "MM"
        else {
            throw NSError(domain: "Phos", code: 403, userInfo: [NSLocalizedDescriptionKey: "DCP 字节序标识无效"])
        }

        func u16(_ off: Int) -> UInt16 {
            guard off >= 0, off + 2 <= data.count else { return 0 }
            let a = UInt16(data[off]), b = UInt16(data[off + 1])
            return littleEndian ? (a | (b << 8)) : ((a << 8) | b)
        }
        func u32(_ off: Int) -> UInt32 {
            guard off >= 0, off + 4 <= data.count else { return 0 }
            let a = UInt32(data[off]), b = UInt32(data[off + 1]), c = UInt32(data[off + 2]), d = UInt32(data[off + 3])
            return littleEndian ? (a | (b << 8) | (c << 16) | (d << 24)) : ((a << 24) | (b << 16) | (c << 8) | d)
        }
        func i32(_ off: Int) -> Int32 { Int32(bitPattern: u32(off)) }
        func f32(_ off: Int) -> Float { Float(bitPattern: u32(off)) }

        let magic = u16(2)
        // Adobe DCP 规定 magic = 0x4352 ("CR")，部分工具写标准 TIFF 42
        guard magic == 0x4352 || magic == 42 else {
            throw NSError(domain: "Phos", code: 404, userInfo: [NSLocalizedDescriptionKey: "不是标准的 Adobe DCP 配置文件"])
        }

        let ifdOffset = Int(u32(4))
        guard ifdOffset >= 8, ifdOffset + 2 <= data.count else {
            throw NSError(domain: "Phos", code: 405, userInfo: [NSLocalizedDescriptionKey: "DCP IFD 偏移越界"])
        }

        let entryCount = Int(u16(ifdOffset))
        var profileName = (id as NSString).deletingPathExtension
        var cameraRestriction = ""
        var illum1 = 17, illum2 = 21
        var cm1: [Double] = [], cm2: [Double] = []
        var fm1: [Double] = [], fm2: [Double] = []
        var hsDims: [Int] = [], hsData1: [Float] = [], hsData2: [Float] = []
        var lookDims: [Int] = [], lookData: [Float] = []
        var hsEncoding = 0
        var lookEncoding = 0
        var toneCurve: [DCPProfile.CurvePoint] = []

        func typeSize(_ t: UInt16) -> Int {
            switch t {
            case 1, 2, 6, 7: return 1
            case 3, 8:       return 2
            case 4, 9, 11:   return 4
            case 5, 10, 12:  return 8
            default:         return 1
            }
        }

        func readSRationalArray(off: Int, count: Int) -> [Double] {
            guard count <= 1024, off + count * 8 <= data.count else { return [] }
            var out: [Double] = []
            out.reserveCapacity(count)
            for k in 0..<count {
                let num = Double(i32(off + k * 8))
                let den = Double(i32(off + k * 8 + 4))
                out.append(abs(den) > 1e-12 ? (num / den) : 0)
            }
            return out
        }

        func readFloatArray(off: Int, count: Int) -> [Float] {
            guard count <= 4_000_000, off + count * 4 <= data.count else { return [] }
            var out: [Float] = []
            out.reserveCapacity(count)
            for k in 0..<count { out.append(f32(off + k * 4)) }
            return out
        }

        func readUInt32Array(off: Int, count: Int) -> [Int] {
            guard count <= 64, off + count * 4 <= data.count else { return [] }
            return (0..<count).map { Int(u32(off + $0 * 4)) }
        }

        func readASCII(off: Int, count: Int) -> String {
            guard count > 0, count <= 1024, off + count <= data.count else { return "" }
            let slice = data[off..<(off + count)]
            let cleaned = slice.prefix { $0 != 0 }
            return String(decoding: cleaned, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        for i in 0..<min(entryCount, 256) {
            let eOff = ifdOffset + 2 + i * 12
            guard eOff + 12 <= data.count else { break }
            let tag = u16(eOff)
            let typ = u16(eOff + 2)
            let cnt = Int(u32(eOff + 4))
            let totalBytes = cnt * typeSize(typ)
            let valOff = totalBytes <= 4 ? (eOff + 8) : Int(u32(eOff + 8))
            guard valOff >= 0, valOff + min(totalBytes, 4) <= data.count else { continue }

            switch tag {
            case 50708:
                let s = readASCII(off: valOff, count: cnt)
                if cameraRestriction.isEmpty && !s.isEmpty { cameraRestriction = s }
            case 50721: cm1 = readSRationalArray(off: valOff, count: cnt)
            case 50722: cm2 = readSRationalArray(off: valOff, count: cnt)
            case 50778: illum1 = Int(typ == 3 ? u16(valOff) : UInt16(min(u32(valOff), 65535)))
            case 50779: illum2 = Int(typ == 3 ? u16(valOff) : UInt16(min(u32(valOff), 65535)))
            case 50931:
                let s = readASCII(off: valOff, count: cnt)
                if !s.isEmpty { cameraRestriction = s }
            case 50936:
                let s = readASCII(off: valOff, count: cnt)
                if !s.isEmpty { profileName = s }
            case 50937: hsDims = readUInt32Array(off: valOff, count: cnt)
            case 50938: hsData1 = readFloatArray(off: valOff, count: cnt)
            case 50939: hsData2 = readFloatArray(off: valOff, count: cnt)
            case 50940:
                let raw = readFloatArray(off: valOff, count: cnt)
                var pts: [DCPProfile.CurvePoint] = []
                for k in stride(from: 0, to: raw.count - 1, by: 2) {
                    pts.append(DCPProfile.CurvePoint(x: Double(raw[k]), y: Double(raw[k + 1])))
                }
                toneCurve = pts
            case 50964: fm1 = readSRationalArray(off: valOff, count: cnt)
            case 50965: fm2 = readSRationalArray(off: valOff, count: cnt)
            case 50981: lookDims = readUInt32Array(off: valOff, count: cnt)
            case 50982: lookData = readFloatArray(off: valOff, count: cnt)
            case 51081: lookEncoding = typ == 3 ? Int(u16(valOff)) : Int(u32(valOff))
            case 51105: hsEncoding = typ == 3 ? Int(u16(valOff)) : Int(u32(valOff))
            default: break
            }
        }

        let profile = DCPProfile(
            id: id, name: profileName, cameraRestriction: cameraRestriction, isBuiltin: false,
            illuminant1: illum1, illuminant2: illum2,
            colorMatrix1: cm1, colorMatrix2: cm2,
            forwardMatrix1: fm1, forwardMatrix2: fm2,
            hueSatDims: hsDims, hueSatData1: hsData1, hueSatData2: hsData2,
            lookTableDims: lookDims, lookTableData: lookData,
            toneCurve: toneCurve,
            hueSatEncoding: hsEncoding,
            lookTableEncoding: lookEncoding
        )
        guard profile.hasColorLook else {
            throw NSError(domain: "Phos", code: 406, userInfo: [NSLocalizedDescriptionKey: "DCP 文件不包含有效的色彩矩阵、LookTable 或色调曲线"])
        }
        return profile
    }

    // MARK: - 3D LUT 烘焙（Linear Working Space）

    private enum BuiltinKind { case flat, vivid, portrait }

    private static func buildBuiltinCube(kind: BuiltinKind, amount: Double) -> Data {
        let D = cubeDim, last = Double(D - 1)
        let k = min(max(amount, 0), 2)
        var out = [Float](repeating: 0, count: D * D * D * 4)

        for bi in 0..<D {
            for gi in 0..<D {
                for ri in 0..<D {
                    let r0 = Double(ri) / last, g0 = Double(gi) / last, b0 = Double(bi) / last
                    var (h, s, v) = rgbToHSV(toPerc(r0), toPerc(g0), toPerc(b0))
                    switch kind {
                    case .flat:
                        // 温和压缩高光、抬升暗部并略降过饱和，便于后期二次调色
                        v = 0.04 + 0.90 * pow(v, 0.90)
                        s *= 0.88
                    case .vivid:
                        // 微 S 曲线 + 天空蓝/植被绿加饱和压明度
                        let sCurve = v < 0.5 ? 0.5 * pow(2 * v, 1.14) : 1.0 - 0.5 * pow(2 * (1 - v), 1.14)
                        v = sCurve
                        let blueW = hueWeight(h, center: 215, width: 45)
                        let greenW = hueWeight(h, center: 120, width: 45)
                        s = min(1.0, s * (1.12 + 0.14 * blueW + 0.10 * greenW))
                        v = min(max(v - 0.04 * blueW * s, 0), 1)
                    case .portrait:
                        // 保护并柔化肤色（橙红区 15°-45°），降低生硬红黄饱和并柔和高光滚降
                        let skinW = hueWeight(h, center: 26, width: 28)
                        h = (h + 2.5 * skinW).truncatingRemainder(dividingBy: 360)
                        s *= (0.95 - 0.10 * skinW)
                        v = v > 0.72 ? 0.72 + (v - 0.72) * 0.92 : v * 1.03
                        v = min(max(v, 0), 1)
                    }
                    let (pr, pg, pb) = hsvToRGB(h, min(max(s, 0), 1), min(max(v, 0), 1))
                    let rl = toLin(pr), gl = toLin(pg), bl = toLin(pb)
                    let r = max(0, r0 + (rl - r0) * k)
                    let g = max(0, g0 + (gl - g0) * k)
                    let b = max(0, b0 + (bl - b0) * k)
                    let o = (bi * D * D + gi * D + ri) * 4
                    out[o] = Float(r); out[o + 1] = Float(g); out[o + 2] = Float(b); out[o + 3] = 1
                }
            }
        }
        return out.withUnsafeBytes { Data($0) }
    }

    private static func buildDCPCube(dcp: DCPProfile, amount: Double, kelvin: Double, inputIsCameraRGB: Bool) -> Data {
        let D = cubeDim, last = Double(D - 1)
        let k = min(max(amount, 0), 2)
        // 计算双光源插值权重 t ∈ [0, 1]（0 = Illuminant1，1 = Illuminant2）
        let t1 = illuminantKelvin(dcp.illuminant1)
        let t2 = illuminantKelvin(dcp.illuminant2)
        let invT = 1.0 / max(kelvin, 1500)
        let inv1 = 1.0 / t1, inv2 = 1.0 / t2
        let interp: Double = abs(inv2 - inv1) > 1e-6
            ? min(max((invT - inv1) / (inv2 - inv1), 0), 1)
            : 0.0

        // 线性相机 RGB -> 线性 sRGB 3×3 转换矩阵（当 inputIsCameraRGB = true 时生效）
        let camToSRGB: simd_double3x3? = inputIsCameraRGB ? buildCameraToLinearSRGB(dcp: dcp, t: interp) : nil

        // 预烘焙 1D ProfileToneCurve LUT（256 项，感知域）
        let curveLUT: [Double]? = dcp.toneCurve.count >= 2 ? buildToneCurveLUT(dcp.toneCurve, size: 256) : nil

        // 合并双光源 HueSatMap（若提供 2 张表则按色温权重插值）
        let hasHS = dcp.hueSatDims.count == 3 && !dcp.hueSatData1.isEmpty
        var mergedHS: [Float] = []
        if hasHS {
            if dcp.hueSatData2.count == dcp.hueSatData1.count && interp > 1e-4 {
                let w2 = Float(interp), w1 = 1 - w2
                mergedHS = zip(dcp.hueSatData1, dcp.hueSatData2).map { $0 * w1 + $1 * w2 }
            } else {
                mergedHS = dcp.hueSatData1
            }
        }
        let hasLook = dcp.lookTableDims.count == 3 && !dcp.lookTableData.isEmpty

        let srgbToProPhoto = simd_double3x3(rows: [
            SIMD3(0.5292854, 0.3300797, 0.1406349),
            SIMD3(0.0983651, 0.8734610, 0.0281739),
            SIMD3(0.0168786, 0.1176633, 0.8654581)
        ])
        let proPhotoToSRGB = simd_double3x3(rows: [
            SIMD3( 2.0343699, -0.7276340, -0.3067359),
            SIMD3(-0.2288267,  1.2317477, -0.0029210),
            SIMD3(-0.0085684, -0.1532831,  1.1618515)
        ])

        var out = [Float](repeating: 0, count: D * D * D * 4)
        for bi in 0..<D {
            for gi in 0..<D {
                for ri in 0..<D {
                    let r0 = Double(ri) / last, g0 = Double(gi) / last, b0 = Double(bi) / last
                    var r = r0, g = g0, b = b0

                    // 1) Camera RGB -> Linear sRGB（仅 LibRaw 原始相机空间模式）
                    if let m = camToSRGB {
                        let v = m * SIMD3<Double>(r, g, b)
                        r = max(v.x, 0)
                        g = max(v.y, 0)
                        b = max(v.z, 0)
                    }
                    let baseR = r, baseG = g, baseB = b

                    // 转为 Linear ProPhoto RGB 执行 DNG 配置文件查表
                    let ppVec = srgbToProPhoto * SIMD3<Double>(r, g, b)
                    var pr = max(ppVec.x, 0)
                    var pg = max(ppVec.y, 0)
                    var pb = max(ppVec.z, 0)

                    // 2) HueSatMap（DNG 标准在 ProPhoto HSV 上应用色相偏移与饱和/明度倍率）
                    if hasHS {
                        if dcp.hueSatEncoding == 1 {
                            pr = toPerc(pr); pg = toPerc(pg); pb = toPerc(pb)
                        }
                        var (h, s, v) = rgbToHSV(pr, pg, pb)
                        let (dh, sm, vm) = sampleHSVMap(h: h, s: s, v: v, dims: dcp.hueSatDims, table: mergedHS)
                        h = ((h + dh).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
                        s = min(max(s * sm, 0), 1)
                        v = min(max(v * vm, 0), 1)
                        (pr, pg, pb) = hsvToRGB(h, s, v)
                        if dcp.hueSatEncoding == 1 {
                            pr = toLin(pr); pg = toLin(pg); pb = toLin(pb)
                        }
                    }

                    // 3) LookTable（风格查找表：Adobe Standard / Portrait / Vivid 等）
                    if hasLook {
                        if dcp.lookTableEncoding == 1 {
                            pr = toPerc(pr); pg = toPerc(pg); pb = toPerc(pb)
                        }
                        var (h, s, v) = rgbToHSV(pr, pg, pb)
                        let (dh, sm, vm) = sampleHSVMap(h: h, s: s, v: v, dims: dcp.lookTableDims, table: dcp.lookTableData)
                        h = ((h + dh).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
                        s = min(max(s * sm, 0), 1)
                        v = min(max(v * vm, 0), 1)
                        (pr, pg, pb) = hsvToRGB(h, s, v)
                        if dcp.lookTableEncoding == 1 {
                            pr = toLin(pr); pg = toLin(pg); pb = toLin(pb)
                        }
                    }

                    // 4) ProfileToneCurve（在感知域 ProPhoto 逐通道查找并映射回线性）
                    if let lut = curveLUT {
                        pr = toLin(sampleLUT(lut, toPerc(pr)))
                        pg = toLin(sampleLUT(lut, toPerc(pg)))
                        pb = toLin(sampleLUT(lut, toPerc(pb)))
                    }

                    let outSRGB = proPhotoToSRGB * SIMD3<Double>(pr, pg, pb)
                    r = max(outSRGB.x, 0); g = max(outSRGB.y, 0); b = max(outSRGB.z, 0)

                    // 按 amount（0...2）对 Look/Curve 改变量进行混合
                    let rf = max(0, baseR + (r - baseR) * k)
                    let gf = max(0, baseG + (g - baseG) * k)
                    let bf = max(0, baseB + (b - baseB) * k)
                    let o = (bi * D * D + gi * D + ri) * 4
                    out[o] = Float(rf); out[o + 1] = Float(gf); out[o + 2] = Float(bf); out[o + 3] = 1
                }
            }
        }
        return out.withUnsafeBytes { Data($0) }
    }

    private static func buildCameraToLinearSRGB(dcp: DCPProfile, t: Double) -> simd_double3x3? {
        // XYZ D50 -> Linear sRGB D65（Bradford 色度适应矩阵）
        let xyzD50ToSRGB = simd_double3x3(rows: [
            SIMD3( 3.1338561, -1.6168667, -0.4906146),
            SIMD3(-0.9787684,  1.9161415,  0.0334540),
            SIMD3( 0.0719453, -0.2289914,  1.4052427)
        ])

        func mat3(_ a: [Double]) -> simd_double3x3 {
            simd_double3x3(rows: [
                SIMD3(a[0], a[1], a[2]),
                SIMD3(a[3], a[4], a[5]),
                SIMD3(a[6], a[7], a[8])
            ])
        }
        func lerpMat(_ m1: [Double], _ m2: [Double]) -> simd_double3x3 {
            if m2.count == 9 {
                let blended = zip(m1, m2).map { $0 * (1 - t) + $1 * t }
                return mat3(blended)
            }
            return mat3(m1)
        }

        if dcp.forwardMatrix1.count == 9 {
            let fm = lerpMat(dcp.forwardMatrix1, dcp.forwardMatrix2)
            return normalizeRowsForWhite(xyzD50ToSRGB * fm)
        }
        if dcp.colorMatrix1.count == 9 {
            let cm = lerpMat(dcp.colorMatrix1, dcp.colorMatrix2)
            guard abs(cm.determinant) > 1e-8 else { return nil }
            let camToXYZ = cm.inverse
            return normalizeRowsForWhite(xyzD50ToSRGB * camToXYZ)
        }
        return nil
    }

    /// 保持中性白点 [1,1,1] 映射仍为 [1,1,1]
    private static func normalizeRowsForWhite(_ m: simd_double3x3) -> simd_double3x3 {
        let w = m * SIMD3<Double>(1, 1, 1)
        let s = simd_double3x3(diagonal: SIMD3(
            abs(w.x) > 1e-5 ? 1.0 / w.x : 1.0,
            abs(w.y) > 1e-5 ? 1.0 / w.y : 1.0,
            abs(w.z) > 1e-5 ? 1.0 / w.z : 1.0
        ))
        return s * m
    }

    /// DNG 规范三维 HSV 表三线性插值（维度排列：Val -> Hue -> Sat，每格 3 个 Float：dHue, satScale, valScale）
    fileprivate static func sampleHSVMap(h: Double, s: Double, v: Double, dims: [Int], table: [Float]) -> (Double, Double, Double) {
        let hDivs = dims[0], sDivs = dims[1], vDivs = dims[2]
        guard hDivs >= 2, sDivs >= 2, vDivs >= 1,
              table.count >= hDivs * sDivs * vDivs * 3 else { return (0, 1, 1) }

        let hPos = (h / 360.0) * Double(hDivs)
        let h0 = ((Int(floor(hPos)) % hDivs) + hDivs) % hDivs
        let h1 = (h0 + 1) % hDivs
        let fh = hPos - floor(hPos)

        let sPos = min(max(s, 0), 1) * Double(sDivs - 1)
        let s0 = min(Int(floor(sPos)), sDivs - 1)
        let s1 = min(s0 + 1, sDivs - 1)
        let fs = sPos - Double(s0)

        let vPos = vDivs > 1 ? min(max(v, 0), 1) * Double(vDivs - 1) : 0.0
        let v0 = min(Int(floor(vPos)), vDivs - 1)
        let v1 = min(v0 + 1, vDivs - 1)
        let fv = vPos - Double(v0)

        func entry(_ vi: Int, _ hi: Int, _ si: Int) -> SIMD3<Double> {
            let idx = ((vi * hDivs + hi) * sDivs + si) * 3
            return SIMD3(Double(table[idx]), Double(table[idx + 1]), Double(table[idx + 2]))
        }
        func lerp(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ t: Double) -> SIMD3<Double> { a + (b - a) * t }

        let c000 = entry(v0, h0, s0), c001 = entry(v0, h0, s1)
        let c010 = entry(v0, h1, s0), c011 = entry(v0, h1, s1)
        let c100 = entry(v1, h0, s0), c101 = entry(v1, h0, s1)
        let c110 = entry(v1, h1, s0), c111 = entry(v1, h1, s1)

        let c00 = lerp(c000, c001, fs), c01 = lerp(c010, c011, fs)
        let c10 = lerp(c100, c101, fs), c11 = lerp(c110, c111, fs)
        let c0 = lerp(c00, c01, fh),    c1 = lerp(c10, c11, fh)
        let res = lerp(c0, c1, fv)
        return (res.x, res.y, res.z)
    }

    private static func buildToneCurveLUT(_ pts: [DCPProfile.CurvePoint], size: Int) -> [Double] {
        let sorted = pts.sorted { $0.x < $1.x }
        var lut = [Double](repeating: 0, count: size)
        for i in 0..<size {
            let x = Double(i) / Double(size - 1)
            if x <= sorted.first!.x { lut[i] = sorted.first!.y; continue }
            if x >= sorted.last!.x  { lut[i] = sorted.last!.y; continue }
            var hi = 1
            while hi < sorted.count && sorted[hi].x < x { hi += 1 }
            let lo = hi - 1
            let dx = max(sorted[hi].x - sorted[lo].x, 1e-6)
            let t = (x - sorted[lo].x) / dx
            lut[i] = min(max(sorted[lo].y + (sorted[hi].y - sorted[lo].y) * t, 0), 1)
        }
        return lut
    }

    private static func sampleLUT(_ lut: [Double], _ x: Double) -> Double {
        let pos = min(max(x, 0), 1) * Double(lut.count - 1)
        let i0 = Int(floor(pos)), i1 = min(i0 + 1, lut.count - 1)
        let f = pos - Double(i0)
        return lut[i0] + (lut[i1] - lut[i0]) * f
    }

    private static func illuminantKelvin(_ code: Int) -> Double {
        switch code {
        case 17: return 2856.0 // Standard Light A
        case 18: return 4874.0 // Standard Light B
        case 19: return 6774.0 // Standard Light C
        case 20: return 5503.0 // D55
        case 21: return 6504.0 // D65
        case 22: return 7504.0 // D75
        case 23: return 5003.0 // D50
        default: return 5500.0
        }
    }

    fileprivate static func hueWeight(_ h: Double, center: Double, width: Double) -> Double {
        var d = abs(h - center)
        if d > 180 { d = 360 - d }
        return max(0, 1 - d / width)
    }

    fileprivate static func toPerc(_ v: Double) -> Double {
        let c = min(max(v, 0), 1)
        return c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055
    }

    fileprivate static func toLin(_ v: Double) -> Double {
        let c = min(max(v, 0), 1)
        return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    fileprivate static func rgbToHSV(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        let mx = max(r, g, b), mn = min(r, g, b)
        let d = mx - mn
        let s = mx > 1e-6 ? d / mx : 0
        var h = 0.0
        if d > 1e-6 {
            if mx == r { h = ((g - b) / d).truncatingRemainder(dividingBy: 6) }
            else if mx == g { h = (b - r) / d + 2 }
            else { h = (r - g) / d + 4 }
            h *= 60
            if h < 0 { h += 360 }
        }
        return (h, s, mx)
    }

    fileprivate static func hsvToRGB(_ h: Double, _ s: Double, _ v: Double) -> (Double, Double, Double) {
        if s <= 1e-6 { return (v, v, v) }
        let hh = ((h.truncatingRemainder(dividingBy: 360)) + 360).truncatingRemainder(dividingBy: 360) / 60.0
        let i = Int(floor(hh)) % 6
        let f = hh - floor(hh)
        let p = v * (1 - s), q = v * (1 - s * f), t = v * (1 - s * (1 - f))
        switch i {
        case 0: return (v, t, p)
        case 1: return (q, v, p)
        case 2: return (p, v, t)
        case 3: return (p, q, v)
        case 4: return (t, p, v)
        default: return (v, p, q)
        }
    }
}

// MARK: - Adobe CameraRaw Look / Base85+Zlib Table 解码与查找引擎
enum AdobeLookEngine {
    enum DecodedTable {
        case lookTable(hDivs: Int, sDivs: Int, vDivs: Int, floats: [Float], encoding: Int)
        case rgbTable(gridSize: Int, values: [Float], primaries: Int, transfer: Int, minAmount: Double, maxAmount: Double)
    }

    struct ResolvedLook {
        let found: Bool
        let name: String
        let lookTable: DecodedTable?
        let rgbTable: DecodedTable?
        let builtinKind: BuiltinAdobeLook?
    }

    enum BuiltinAdobeLook: String {
        case adobeColor
        case adobeLandscape
        case adobePortrait
        case adobeVivid
        case adobeNeutral
        case adobeMonochrome
    }

    private struct ProfileCatalogEntry {
        let name: String
        let uuid: String
        let url: URL
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var tableCache: [String: DecodedTable] = [:]
    nonisolated(unsafe) private static var profileIndexByUUID: [String: ProfileCatalogEntry]? = nil
    nonisolated(unsafe) private static var profileIndexByName: [String: ProfileCatalogEntry]? = nil
    nonisolated(unsafe) private static var fileTableCache: [String: [String: String]] = [:]
    private static let cubeCache = BoundedCache<String, Data>(capacity: 24)
    private static let cubeDim = 33

    private static let b85Alphabet: [UInt8] = Array("0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ.-:+=^!/*?`'|()[]{}@%$#".utf8)
    private static let b85LUT: [UInt8] = {
        var t = [UInt8](repeating: 255, count: 128)
        for (idx, b) in b85Alphabet.enumerated() where b < 128 {
            t[Int(b)] = UInt8(idx)
        }
        return t
    }()

    static var lookProfilesDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Phos/LookProfiles", isDirectory: true)
    }

    static var systemAdobeSettingsRoots: [URL] {
        [
            lookProfilesDirectory,
            URL(fileURLWithPath: "/Library/Application Support/Adobe/CameraRaw/Settings", isDirectory: true),
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/Adobe/CameraRaw/Settings", isDirectory: true)
        ]
    }

    static func decodeBase85Zlib(_ text: String) -> Data? {
        var digits: [UInt64] = []
        digits.reserveCapacity(text.utf8.count)
        for b in text.utf8 where b > 0x20 {
            guard b < 128 else { return nil }
            let v = b85LUT[Int(b)]
            guard v != 255 else { return nil }
            digits.append(UInt64(v))
        }
        guard !digits.isEmpty else { return nil }

        let pow85: [UInt64] = [1, 85, 7225, 614_125, 52_200_625]
        var raw = Data()
        raw.reserveCapacity((digits.count * 4) / 5 + 4)

        var i = 0
        while i < digits.count {
            let rem = min(5, digits.count - i)
            guard rem >= 2 else { return nil }
            var acc: UInt64 = 0
            for j in 0..<rem {
                acc += digits[i + j] * pow85[j]
            }
            guard acc <= UInt64(UInt32.max) else { return nil }
            var le = UInt32(acc).littleEndian
            withUnsafeBytes(of: &le) { ptr in
                raw.append(ptr.bindMemory(to: UInt8.self).baseAddress!, count: rem - 1)
            }
            i += rem
        }

        guard raw.count >= 10 else { return nil }
        let expectedLen = Int(raw[0]) | (Int(raw[1]) << 8) | (Int(raw[2]) << 16) | (Int(raw[3]) << 24)
        guard expectedLen > 0, expectedLen <= 32 * 1024 * 1024 else { return nil }

        let zlibData = raw.subdata(in: 4..<raw.count)
        if zlibData.count > 6 && (zlibData[0] & 0x0F) == 0x08 {
            let deflateSlice = zlibData.subdata(in: 2..<(zlibData.count - 4))
            if let decompressed = try? (deflateSlice as NSData).decompressed(using: .zlib) as Data,
               decompressed.count == expectedLen {
                return decompressed
            }
        }
        if let decompressed = try? (zlibData as NSData).decompressed(using: .zlib) as Data,
           decompressed.count == expectedLen {
            return decompressed
        }
        return nil
    }

    static func decodeTable(id: String, base85: String) -> DecodedTable? {
        let key = id.uppercased()
        lock.lock()
        if let hit = tableCache[key] { lock.unlock(); return hit }
        lock.unlock()

        guard let data = decodeBase85Zlib(base85), data.count >= 16 else { return nil }
        func u32(_ off: Int) -> UInt32 {
            UInt32(data[off]) | (UInt32(data[off + 1]) << 8) | (UInt32(data[off + 2]) << 16) | (UInt32(data[off + 3]) << 24)
        }
        func u16(_ off: Int) -> UInt16 {
            UInt16(data[off]) | (UInt16(data[off + 1]) << 8)
        }
        func f32(_ off: Int) -> Float { Float(bitPattern: u32(off)) }

        let tableType = u32(0)
        var parsed: DecodedTable? = nil

        if tableType == 0, data.count >= 20 {
            let hDivs = Int(u32(8)), sDivs = Int(u32(12)), vDivs = Int(u32(16))
            let count = hDivs * sDivs * vDivs * 3
            let endOff = 20 + count * 4
            if hDivs >= 2, sDivs >= 2, vDivs >= 1, endOff <= data.count {
                var floats = [Float](repeating: 0, count: count)
                for k in 0..<count { floats[k] = f32(20 + k * 4) }
                let enc = (endOff + 4 <= data.count) ? Int(u32(endOff)) : 1
                parsed = .lookTable(hDivs: hDivs, sDivs: sDivs, vDivs: vDivs, floats: floats, encoding: enc)
            }
        } else if tableType == 1, data.count >= 16 {
            let channels = Int(u32(8)), n = Int(u32(12))
            let total = n * n * n * 3
            let endOff = 16 + total * 2
            if channels == 3, n >= 2, n <= 65, endOff <= data.count {
                var vals = [Float](repeating: 0, count: total)
                for ri in 0..<n {
                    let idR = Int((Double(ri) / Double(n - 1) * 65535.0).rounded())
                    for gi in 0..<n {
                        let idG = Int((Double(gi) / Double(n - 1) * 65535.0).rounded())
                        for bi in 0..<n {
                            let idB = Int((Double(bi) / Double(n - 1) * 65535.0).rounded())
                            let idx = (ri * n * n + gi * n + bi) * 3
                            let dR = Int(u16(16 + idx * 2))
                            let dG = Int(u16(16 + (idx + 1) * 2))
                            let dB = Int(u16(16 + (idx + 2) * 2))
                            vals[idx]     = Float((idR + dR) & 0xFFFF) / 65535.0
                            vals[idx + 1] = Float((idG + dG) & 0xFFFF) / 65535.0
                            vals[idx + 2] = Float((idB + dB) & 0xFFFF) / 65535.0
                        }
                    }
                }
                let primaries = (endOff + 4 <= data.count) ? Int(u32(endOff)) : 0
                let transfer = (endOff + 8 <= data.count) ? Int(u32(endOff + 4)) : 1
                let minAmt = (endOff + 24 <= data.count) ? Double(f32(endOff + 20)) : 0.0
                let maxAmt = (endOff + 28 <= data.count) ? Double(f32(endOff + 24)) : 2.0
                parsed = .rgbTable(gridSize: n, values: vals, primaries: primaries, transfer: transfer, minAmount: minAmt, maxAmount: maxAmt)
            }
        }

        if let parsed {
            lock.lock()
            tableCache[key] = parsed
            lock.unlock()
        }
        return parsed
    }

    private static func ensureProfileCatalog() {
        lock.lock()
        let alreadyIndexed = profileIndexByUUID != nil
        lock.unlock()
        if alreadyIndexed { return }

        var byUUID: [String: ProfileCatalogEntry] = [:]
        var byName: [String: ProfileCatalogEntry] = [:]
        let fm = FileManager.default
        for root in systemAdobeSettingsRoots where fm.fileExists(atPath: root.path) {
            guard let en = fm.enumerator(at: root, includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in en where url.pathExtension.lowercased() == "xmp" {
                let rawName = url.deletingPathExtension().lastPathComponent
                guard let txt = try? String(contentsOf: url, encoding: .utf8) else { continue }
                let uuid = extractAttr("crs:UUID", in: txt) ?? ""
                let entry = ProfileCatalogEntry(name: rawName, uuid: uuid.uppercased(), url: url)
                if !uuid.isEmpty { byUUID[uuid.uppercased()] = entry }
                byName[rawName.lowercased()] = entry
            }
        }
        lock.lock()
        profileIndexByUUID = byUUID
        profileIndexByName = byName
        lock.unlock()
    }

    private static func extractAttr(_ attr: String, in text: String) -> String? {
        guard let r = text.range(of: attr + "=\"") else { return nil }
        guard let end = text[r.upperBound...].firstIndex(of: "\"") else { return nil }
        return String(text[r.upperBound..<end])
    }

    private static func loadTablesFromProfileFile(_ url: URL) -> (lookID: String, rgbID: String, tables: [String: String]) {
        let key = url.path
        lock.lock()
        let cached = fileTableCache[key]
        lock.unlock()

        guard let txt = try? String(contentsOf: url, encoding: .utf8) else { return ("", "", [:]) }
        let lookID = (extractAttr("crs:LookTable", in: txt) ?? "").uppercased()
        let rgbID = (extractAttr("crs:RGBTable", in: txt) ?? "").uppercased()
        if let cached { return (lookID, rgbID, cached) }

        var extracted: [String: String] = [:]
        var searchIdx = txt.startIndex
        while let r = txt.range(of: "crs:Table_", range: searchIdx..<txt.endIndex) {
            searchIdx = r.upperBound
            if let eq = txt[searchIdx...].firstIndex(of: "=") {
                let tid = String(txt[searchIdx..<eq]).trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                let afterEq = txt.index(after: eq)
                if afterEq < txt.endIndex, txt[afterEq] == "\"",
                   let close = txt[txt.index(after: afterEq)...].firstIndex(of: "\"") {
                    let payload = String(txt[txt.index(after: afterEq)..<close])
                    if !tid.isEmpty && !payload.isEmpty { extracted[tid] = payload }
                    searchIdx = close
                }
            } else if let gt = txt[searchIdx...].firstIndex(of: ">") {
                let tid = String(txt[searchIdx..<gt]).trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                let endTag = "</crs:Table_" + tid
                if let close = txt.range(of: endTag, options: .caseInsensitive, range: txt.index(after: gt)..<txt.endIndex) {
                    let payload = String(txt[txt.index(after: gt)..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !tid.isEmpty && !payload.isEmpty { extracted[tid] = payload }
                    searchIdx = close.upperBound
                }
            }
        }
        lock.lock()
        fileTableCache[key] = extracted
        lock.unlock()
        return (lookID, rgbID, extracted)
    }

    static func resolveLook(spec: AdobeLookSpec) -> ResolvedLook {
        if spec.isEmpty {
            return ResolvedLook(found: false, name: "", lookTable: nil, rgbTable: nil, builtinKind: nil)
        }
        var lookTbl: DecodedTable? = nil
        var rgbTbl: DecodedTable? = nil

        var map: [String: String] = [:]
        for item in spec.embeddedTables { map[item.id.uppercased()] = item.encodedBase85 }

        var lookID = spec.lookTableID.uppercased()
        var rgbID = spec.rgbTableID.uppercased()

        if !lookID.isEmpty, let b85 = map[lookID] {
            lookTbl = decodeTable(id: lookID, base85: b85)
        }
        if !rgbID.isEmpty, let b85 = map[rgbID] {
            rgbTbl = decodeTable(id: rgbID, base85: b85)
        }

        if lookTbl == nil && rgbTbl == nil {
            ensureProfileCatalog()
            lock.lock()
            let entry = (!spec.uuid.isEmpty ? profileIndexByUUID?[spec.uuid.uppercased()] : nil)
                ?? (!spec.name.isEmpty ? profileIndexByName?[spec.name.lowercased()] : nil)
            lock.unlock()
            if let entry {
                let loaded = loadTablesFromProfileFile(entry.url)
                if lookID.isEmpty { lookID = loaded.lookID }
                if rgbID.isEmpty { rgbID = loaded.rgbID }
                if !lookID.isEmpty, let b85 = loaded.tables[lookID] {
                    lookTbl = decodeTable(id: lookID, base85: b85)
                }
                if !rgbID.isEmpty, let b85 = loaded.tables[rgbID] {
                    rgbTbl = decodeTable(id: rgbID, base85: b85)
                }
            }
        }

        if lookTbl != nil || rgbTbl != nil {
            return ResolvedLook(found: true, name: spec.name, lookTable: lookTbl, rgbTable: rgbTbl, builtinKind: nil)
        }

        let n = spec.name.lowercased()
        let u = spec.uuid.uppercased()
        let builtin: BuiltinAdobeLook?
        if u == "B952C231111CD8E0ECCF14B86BAA7077" || n == "adobe color" { builtin = .adobeColor }
        else if n == "adobe landscape" { builtin = .adobeLandscape }
        else if n == "adobe portrait" { builtin = .adobePortrait }
        else if n == "adobe vivid" { builtin = .adobeVivid }
        else if n == "adobe neutral" { builtin = .adobeNeutral }
        else if n == "adobe monochrome" || n.contains("b&w") { builtin = .adobeMonochrome }
        else { builtin = nil }

        return ResolvedLook(found: builtin != nil, name: spec.name, lookTable: nil, rgbTable: nil, builtinKind: builtin)
    }

    static func apply(_ img: CIImage, spec: AdobeLookSpec) -> CIImage {
        guard !spec.isEmpty, spec.amount > 0.001 else { return img }
        let resolved = resolveLook(spec: spec)
        guard resolved.found else { return img }

        let k = min(max(spec.amount, 0.0), 2.0)
        let amtKey = Int((k * 100.0).rounded())
        let cacheKey = "\(spec.uuid)|\(spec.name)|\(spec.lookTableID)|\(spec.rgbTableID)|\(amtKey)|\(spec.embeddedTables.count)"

        let cubeData: Data
        if let hit = cubeCache[cacheKey] {
            cubeData = hit
        } else {
            cubeData = buildCube(resolved: resolved, amount: k)
            cubeCache[cacheKey] = cubeData
        }

        guard let f = CIFilter(name: "CIColorCube") else { return img }
        f.setValue(cubeDim, forKey: "inputCubeDimension")
        f.setValue(cubeData, forKey: "inputCubeData")
        let clamped = img.applyingFilter("CIColorClamp", parameters: [
            "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1)
        ])
        f.setValue(clamped, forKey: kCIInputImageKey)
        guard let lutOut = f.outputImage?.cropped(to: img.extent) else { return img }

        let excess = img.applyingFilter("CISubtractBlendMode", parameters: [kCIInputBackgroundImageKey: clamped])
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 0.85, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: 0.85, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 0.85, w: 0)
            ])
        return lutOut.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: excess])
            .cropped(to: img.extent)
    }

    private static func buildCube(resolved: ResolvedLook, amount: Double) -> Data {
        let D = cubeDim, last = Double(D - 1)
        let k = min(max(amount, 0.0), 2.0)

        let srgbToProPhoto = simd_double3x3(rows: [
            SIMD3(0.5292854, 0.3300797, 0.1406349),
            SIMD3(0.0983651, 0.8734610, 0.0281739),
            SIMD3(0.0168786, 0.1176633, 0.8654581)
        ])
        let proPhotoToSRGB = simd_double3x3(rows: [
            SIMD3( 2.0343699, -0.7276340, -0.3067359),
            SIMD3(-0.2288267,  1.2317477, -0.0029210),
            SIMD3(-0.0085684, -0.1532831,  1.1618515)
        ])
        let srgbToAdobe = simd_double3x3(rows: [
            SIMD3(0.7151465, 0.2848535, 0.0000000),
            SIMD3(0.0000000, 1.0000000, 0.0000000),
            SIMD3(0.0000000, 0.0411695, 0.9588305)
        ])
        let adobeToSRGB = simd_double3x3(rows: [
            SIMD3(1.3983295, -0.3983295,  0.0000000),
            SIMD3(0.0000000,  1.0000000,  0.0000000),
            SIMD3(0.0000000, -0.0429373,  1.0429373)
        ])

        func toTransfer(_ x: Double, mode: Int) -> Double {
            let v = min(max(x, 0), 1)
            switch mode {
            case 0: return v
            case 2: return pow(v, 1.0 / 2.2)
            case 3: return v < 0.001953125 ? v * 16.0 : pow(v, 1.0 / 1.8)
            default: return DCPProfileEngine.toPerc(v)
            }
        }
        func fromTransfer(_ x: Double, mode: Int) -> Double {
            let v = min(max(x, 0), 1)
            switch mode {
            case 0: return v
            case 2: return pow(v, 2.2)
            case 3: return v < 0.03125 ? v / 16.0 : pow(v, 1.8)
            default: return DCPProfileEngine.toLin(v)
            }
        }
        func sampleRGBTable(_ n: Int, _ vals: [Float], _ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
            let rf = min(max(r, 0), 1) * Double(n - 1)
            let gf = min(max(g, 0), 1) * Double(n - 1)
            let bf = min(max(b, 0), 1) * Double(n - 1)
            let r0 = min(Int(rf), n - 2), g0 = min(Int(gf), n - 2), b0 = min(Int(bf), n - 2)
            let dr = rf - Double(r0), dg = gf - Double(g0), db = bf - Double(b0)
            func pt(_ ri: Int, _ gi: Int, _ bi: Int) -> SIMD3<Double> {
                let idx = (ri * n * n + gi * n + bi) * 3
                return SIMD3(Double(vals[idx]), Double(vals[idx + 1]), Double(vals[idx + 2]))
            }
            func mix(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ t: Double) -> SIMD3<Double> { a + (b - a) * t }
            let c00 = mix(pt(r0, g0, b0), pt(r0, g0, b0 + 1), db)
            let c01 = mix(pt(r0, g0 + 1, b0), pt(r0, g0 + 1, b0 + 1), db)
            let c10 = mix(pt(r0 + 1, g0, b0), pt(r0 + 1, g0, b0 + 1), db)
            let c11 = mix(pt(r0 + 1, g0 + 1, b0), pt(r0 + 1, g0 + 1, b0 + 1), db)
            let c0 = mix(c00, c01, dg), c1 = mix(c10, c11, dg)
            let res = mix(c0, c1, dr)
            return (res.x, res.y, res.z)
        }

        var out = [Float](repeating: 0, count: D * D * D * 4)
        for bi in 0..<D {
            for gi in 0..<D {
                for ri in 0..<D {
                    let r0 = Double(ri) / last, g0 = Double(gi) / last, b0 = Double(bi) / last
                    var r = r0, g = g0, b = b0

                    if case let .lookTable(hDivs, sDivs, vDivs, floats, enc) = resolved.lookTable {
                        let pp = srgbToProPhoto * SIMD3<Double>(r, g, b)
                        var pr = max(pp.x, 0), pg = max(pp.y, 0), pb = max(pp.z, 0)
                        if enc == 1 { pr = DCPProfileEngine.toPerc(pr); pg = DCPProfileEngine.toPerc(pg); pb = DCPProfileEngine.toPerc(pb) }
                        var (h, s, v) = DCPProfileEngine.rgbToHSV(pr, pg, pb)
                        let (dh, sm, vm) = DCPProfileEngine.sampleHSVMap(h: h, s: s, v: v, dims: [hDivs, sDivs, vDivs], table: floats)
                        h = ((h + dh).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
                        s = min(max(s * sm, 0), 1)
                        v = min(max(v * vm, 0), 1)
                        (pr, pg, pb) = DCPProfileEngine.hsvToRGB(h, s, v)
                        if enc == 1 { pr = DCPProfileEngine.toLin(pr); pg = DCPProfileEngine.toLin(pg); pb = DCPProfileEngine.toLin(pb) }
                        let back = proPhotoToSRGB * SIMD3<Double>(pr, pg, pb)
                        r = max(back.x, 0); g = max(back.y, 0); b = max(back.z, 0)
                    }

                    if case let .rgbTable(n, vals, primaries, transfer, minAmt, maxAmt) = resolved.rgbTable {
                        let vec: SIMD3<Double>
                        if primaries == 1 { vec = srgbToProPhoto * SIMD3<Double>(r, g, b) }
                        else if primaries == 2 { vec = srgbToAdobe * SIMD3<Double>(r, g, b) }
                        else { vec = SIMD3<Double>(r, g, b) }

                        let tx = toTransfer(vec.x, mode: transfer)
                        let ty = toTransfer(vec.y, mode: transfer)
                        let tz = toTransfer(vec.z, mode: transfer)
                        let (ox, oy, oz) = sampleRGBTable(n, vals, tx, ty, tz)
                        let lx = fromTransfer(ox, mode: transfer)
                        let ly = fromTransfer(oy, mode: transfer)
                        let lz = fromTransfer(oz, mode: transfer)

                        let outRGB: SIMD3<Double>
                        if primaries == 1 { outRGB = proPhotoToSRGB * SIMD3<Double>(lx, ly, lz) }
                        else if primaries == 2 { outRGB = adobeToSRGB * SIMD3<Double>(lx, ly, lz) }
                        else { outRGB = SIMD3<Double>(lx, ly, lz) }

                        let clampedK = min(max(k, minAmt), max(maxAmt, 1.0))
                        let rf = max(0, r0 + (outRGB.x - r0) * clampedK)
                        let gf = max(0, g0 + (outRGB.y - g0) * clampedK)
                        let bf = max(0, b0 + (outRGB.z - b0) * clampedK)
                        let o = (bi * D * D + gi * D + ri) * 4
                        out[o] = Float(rf); out[o + 1] = Float(gf); out[o + 2] = Float(bf); out[o + 3] = 1
                        continue
                    }

                    if resolved.lookTable == nil, let builtin = resolved.builtinKind {
                        let pr = DCPProfileEngine.toPerc(r), pg = DCPProfileEngine.toPerc(g), pb = DCPProfileEngine.toPerc(b)
                        var (h, s, v) = DCPProfileEngine.rgbToHSV(pr, pg, pb)
                        switch builtin {
                        case .adobeColor:
                            v = v < 0.5 ? 0.5 * pow(2 * v, 1.08) : 1.0 - 0.5 * pow(2 * (1 - v), 1.08)
                            let warmW = DCPProfileEngine.hueWeight(h, center: 30, width: 35)
                            s = min(1.0, s * (1.06 + 0.04 * warmW))
                        case .adobeLandscape:
                            v = v < 0.5 ? 0.5 * pow(2 * v, 1.09) : 1.0 - 0.5 * pow(2 * (1 - v), 1.09)
                            let greenW = DCPProfileEngine.hueWeight(h, center: 120, width: 45)
                            let blueW = DCPProfileEngine.hueWeight(h, center: 215, width: 45)
                            s = min(1.0, s * (1.10 + 0.14 * greenW + 0.14 * blueW))
                        case .adobePortrait:
                            let skinW = DCPProfileEngine.hueWeight(h, center: 25, width: 28)
                            s *= (0.96 - 0.06 * skinW)
                            v = min(1.0, v * 1.02)
                        case .adobeVivid:
                            v = v < 0.5 ? 0.5 * pow(2 * v, 1.15) : 1.0 - 0.5 * pow(2 * (1 - v), 1.15)
                            s = min(1.0, s * 1.18)
                        case .adobeNeutral:
                            v = 0.02 + 0.96 * pow(v, 0.95)
                            s *= 0.94
                        case .adobeMonochrome:
                            let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
                            let pl = DCPProfileEngine.toPerc(lum)
                            let sc = pl < 0.5 ? 0.5 * pow(2 * pl, 1.08) : 1.0 - 0.5 * pow(2 * (1 - pl), 1.08)
                            let l = DCPProfileEngine.toLin(sc)
                            let rf = max(0, r0 + (l - r0) * k)
                            let gf = max(0, g0 + (l - g0) * k)
                            let bf = max(0, b0 + (l - b0) * k)
                            let o = (bi * D * D + gi * D + ri) * 4
                            out[o] = Float(rf); out[o + 1] = Float(gf); out[o + 2] = Float(bf); out[o + 3] = 1
                            continue
                        }
                        let (nr, ng, nb) = DCPProfileEngine.hsvToRGB(h, min(max(s, 0), 1), min(max(v, 0), 1))
                        r = DCPProfileEngine.toLin(nr); g = DCPProfileEngine.toLin(ng); b = DCPProfileEngine.toLin(nb)
                    }

                    let rf = max(0, r0 + (r - r0) * k)
                    let gf = max(0, g0 + (g - g0) * k)
                    let bf = max(0, b0 + (b - b0) * k)
                    let o = (bi * D * D + gi * D + ri) * 4
                    out[o] = Float(rf); out[o + 1] = Float(gf); out[o + 2] = Float(bf); out[o + 3] = 1
                }
            }
        }
        return out.withUnsafeBytes { Data($0) }
    }
}
