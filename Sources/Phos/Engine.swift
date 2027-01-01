import Foundation
import CoreImage
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Vision
import CoreVideo
import simd
import AppKit
import CoreText

enum Engine {

    // 固定的处理上下文（基于共享 Metal 队列与 RGBAf 32-bit 浮点扩展线性工作空间）。
    static var ctx: CIContext { MetalEngine.shared.ciContext }

    static let srgb: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    static let workingColorSpace: CGColorSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB) ?? srgb
    static let sceneLinearColorSpace: CGColorSpace = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020) ?? workingColorSpace
    static let displayColorSpace: CGColorSpace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3) ?? workingColorSpace

    /// 分段渲染缓存：源图代理/全像素烘焙纹理与几何校正+污点消除中间图，拖动滑杆时 0ms 命中。
    private struct StageCacheEntry: @unchecked Sendable {
        weak var sourceRef: CIImage?
        let key: RenderStageKey
        let image: CIImage
        let cost: Int
    }
    private struct MaterializedSourceEntry: @unchecked Sendable {
        weak var sourceRef: CIImage?
        let longEdgeKey: CGFloat
        let image: CIImage
        let cost: Int
    }
    private struct RawDecodeRecipe: @unchecked Sendable {
        weak var sourceRef: CIImage?
        let url: URL
        let version: PhotoSourceStamp?
        let rawEmbeddedLensCorrection: Bool
        let sceneLinear: Bool
        let neutralTone: Bool
    }
    private static let stageLock = NSLock()
    private static let stageLimit = ImageCacheBudget.bytes(512)
    private static let proxyLimit = ImageCacheBudget.bytes(288)
    private static var stageHits = 0, stageMisses = 0, stageEvictions = 0
    private struct MaterializationKey: Hashable {
        let source: ObjectIdentifier
        let edge: CGFloat
    }
    private final class Materialization {
        let ready = DispatchGroup()
        var image: CIImage?
        init() { ready.enter() }
    }
    private static var materializing: [MaterializationKey: Materialization] = [:]
    private static var bakeCount = 0, proxyHits = 0, joined = 0, proxyEvictions = 0
    private static var stageEpoch: UInt64 = 0
    static var cacheStats: [String: Int] {
        stageLock.lock(); defer { stageLock.unlock() }
        return ["sourceBakes": bakeCount, "sourceHits": proxyHits, "joined": joined,
                "sourceEvictions": proxyEvictions, "stageHits": stageHits, "stageMisses": stageMisses,
                "stageEvictions": stageEvictions, "stageBytes": stageCache.reduce(0) { $0 + $1.cost },
                "proxyBytes": proxySourceCache.reduce(0) { $0 + $1.cost },
                "fullBytes": fullResSourceCache.first?.cost ?? 0,
                "masks": aiCache.statistics.bytes, "materializing": materializing.count]
    }
    private static var stageCache: [StageCacheEntry] = []
    private static var proxySourceCache: [MaterializedSourceEntry] = []
    private static var fullResSourceCache: [MaterializedSourceEntry] = []
    private static var rawRecipeCache: [RawDecodeRecipe] = []

    /// 「对比」数值 → 传统回退对比系数。
    static let contrastScale = 260.0

    // MARK: - 解码
    static let rawSet: Set<String> = [
        "arw", "cr2", "cr3", "crw", "nef", "nrw", "raf", "orf", "ori", "rw2", "rwl",
        "dng", "pef", "erf", "sr2", "srf", "srw", "iiq", "3fr", "fff", "mos", "mef",
        "mrw", "dcr", "kdc", "k25", "x3f", "gpr", "bay", "rdc"
    ]
    /// 浏览器里会出现的格式。RAW 之外全部交给 ImageIO，HEIF / AVIF / JPEG / PNG / TIFF 都能吃。
    static let browseSet: Set<String> = rawSet.union(["jpg", "jpeg", "jpe", "jfif", "png",
                                                      "tif", "tiff", "heic", "heif", "hif", "avif"])

    static func decode(_ url: URL) -> CIImage? {
        decode(url, rawEmbeddedLensCorrection: true)
    }

    private static func configureRAWFilter(
        _ raw: CIRAWFilter,
        rawEmbeddedLensCorrection: Bool,
        sceneLinear: Bool,
        neutralTone: Bool,
        scaleFactor: Float
    ) {
        // 场景参考 OpenDRT 或 LR 兼容基线模式下关闭 Apple 内建隐式色调增强，避免双重拉高反差
        raw.isGamutMappingEnabled = !sceneLinear
        raw.scaleFactor = scaleFactor
        if sceneLinear || neutralTone {
            raw.boostAmount = 0.0
            raw.boostShadowAmount = 0.0
        }
        if raw.isLensCorrectionSupported {
            raw.isLensCorrectionEnabled = rawEmbeddedLensCorrection
        }
        // 保留 >1.0 线性高光动态范围余量，配合 Metal 浮点管线与 EDR 显示
        raw.extendedDynamicRangeAmount = 1.0
    }

    static func decode(
        _ url: URL,
        rawEmbeddedLensCorrection: Bool,
        rawDecoderMode: RawDecoderMode = .auto,
        libRawHighlightMode: Int = 5,
        useCameraSpace: Bool = false,
        sceneLinear: Bool = false,
        neutralTone: Bool = false,
        shouldCancel: (@Sendable () -> Bool)? = nil
    ) -> CIImage? {
        if shouldCancel?() == true { return nil }
        let ext = url.pathExtension.lowercased()
        if rawSet.contains(ext) {
            if rawDecoderMode == .libRaw,
               let lrImg = validDecodedImage(LibRawEngine.shared.decode(url, highlightMode: libRawHighlightMode,
                                                      linearCameraSpace: useCameraSpace,
                                                      sceneLinear: sceneLinear,
                                                      shouldCancel: shouldCancel)) {
                return lrImg
            }
            if shouldCancel?() == true { return nil }
            let version = PhotoSourceStamp.capture(url)
            if let raw = CIRAWFilter(imageURL: url) {
                configureRAWFilter(raw, rawEmbeddedLensCorrection: rawEmbeddedLensCorrection,
                                   sceneLinear: sceneLinear, neutralTone: neutralTone, scaleFactor: 1.0)
                if let o = validDecodedImage(raw.outputImage) {
                    stageLock.lock()
                    rawRecipeCache.removeAll { $0.sourceRef == nil || $0.sourceRef === o }
                    rawRecipeCache.append(RawDecodeRecipe(
                        sourceRef: o,
                        url: url,
                        version: version,
                        rawEmbeddedLensCorrection: rawEmbeddedLensCorrection,
                        sceneLinear: sceneLinear,
                        neutralTone: neutralTone
                    ))
                    if rawRecipeCache.count > 16 { rawRecipeCache.removeFirst() }
                    stageLock.unlock()
                    return o
                }
            }
            if shouldCancel?() == true { return nil }
            // Apple RAW 不支持的新机身或解码失败时，自动模式无缝回退可选 LibRaw
            if rawDecoderMode == .auto,
               let lrImg = validDecodedImage(LibRawEngine.shared.decode(url, highlightMode: libRawHighlightMode,
                                                      linearCameraSpace: useCameraSpace,
                                                      sceneLinear: sceneLinear,
                                                      shouldCancel: shouldCancel)) {
                return lrImg
            }
            if shouldCancel?() == true { return nil }
            // 仍失败则退回 ImageIO
        }
        if shouldCancel?() == true { return nil }
        // 必须带上 applyOrientationProperty：手机出的 JPEG / HEIC 方向写在 EXIF 里，
        // 不应用的话竖拍照片会躺倒（这个坑很常见）；同时开启 expandToHDR 保留非 RAW Gain Map / HDR 余量。
        return validDecodedImage(CIImage(contentsOf: url, options: [.applyOrientationProperty: true, .expandToHDR: true]))
    }

    private static func validDecodedImage(_ img: CIImage?) -> CIImage? {
        guard let img else { return nil }
        let e = img.extent
        guard !e.isNull, !e.isEmpty, !e.isInfinite,
              e.minX.isFinite, e.minY.isFinite, e.width >= 1, e.height >= 1 else {
            return nil
        }
        return img
    }

    // MARK: - 主渲染
    static func oriented(_ source: CIImage, _ p: EditParams) -> CIImage {
        var img = LensProfileEngine.apply(source, p.lensCorrection)

        // 1) 翻转 / 90° 旋转
        if p.flipped || p.rotation != 0 {
            var t = CGAffineTransform.identity
            let e = img.extent
            if p.flipped { t = t.translatedBy(x: e.width, y: 0).scaledBy(x: -1, y: 1) }
            if p.rotation == 90 {
                t = t.translatedBy(x: e.height, y: 0).rotated(by: .pi / 2)
            } else if p.rotation == 180 {
                t = t.translatedBy(x: e.width, y: e.height).rotated(by: .pi)
            } else if p.rotation == 270 {
                t = t.translatedBy(x: 0, y: e.width).rotated(by: -.pi / 2)
            }
            img = img.transformed(by: t)
        }

        return img
    }

    /// A resolved normalized quad belongs to this decoded source and orientation, not a bitmap size.
    struct ResolvedPerspective: @unchecked Sendable {
        let normalized: Quad?
        func quad(in e: CGRect) -> Quad? {
            guard let n = normalized else { return nil }
            func p(_ v: CGPoint) -> CGPoint { CGPoint(x:e.minX+v.x*e.width,y:e.minY+v.y*e.height) }
            return (p(n.tl),p(n.tr),p(n.br),p(n.bl))
        }
    }
    private static let perspectiveLock = NSLock()
    private struct PerspectiveEntry {
        weak var source: CIImage?
        let rotation: Int
        let flipped: Bool
        let lens: LensCorrection?
        let value: ResolvedPerspective
    }
    private static var perspectiveCache: [PerspectiveEntry] = []
    private static var perspectiveEpoch: UInt64 = 0

    static func cachedResolvedPerspective(_ source: CIImage, _ p: EditParams) -> ResolvedPerspective? {
        guard p.perspectiveAuto else { return nil }
        perspectiveLock.lock(); defer { perspectiveLock.unlock() }
        return perspectiveCache.first(where:{ $0.source === source && $0.rotation == p.rotation && $0.flipped == p.flipped && $0.lens == p.lensCorrection })?.value
    }

    static func resolvedPerspective(_ source: CIImage, _ p: EditParams) -> ResolvedPerspective? {
        guard p.perspectiveAuto else { return nil }
        perspectiveLock.lock()
        let epoch = perspectiveEpoch
        perspectiveLock.unlock()
        if let hit = cachedResolvedPerspective(source, p) { return hit }
        let image = oriented(source,p), e = image.extent
        let quad = autoPerspectiveQuad(from:image)
        func n(_ v: CGPoint) -> CGPoint { CGPoint(x:(v.x-e.minX)/e.width,y:(v.y-e.minY)/e.height) }
        let value = ResolvedPerspective(normalized:quad.map { (n($0.tl),n($0.tr),n($0.br),n($0.bl)) })
        perspectiveLock.lock()
        if let existing = perspectiveCache.first(where:{ $0.source === source && $0.rotation == p.rotation && $0.flipped == p.flipped && $0.lens == p.lensCorrection }) {
            perspectiveLock.unlock()
            return existing.value
        }
        guard perspectiveEpoch == epoch else { perspectiveLock.unlock(); return value }
        perspectiveCache.removeAll { $0.source == nil }
        perspectiveCache.append(PerspectiveEntry(source: source, rotation: p.rotation, flipped: p.flipped,
                                                  lens: p.lensCorrection, value: value))
        if perspectiveCache.count > 6 { perspectiveCache.removeFirst() }
        perspectiveLock.unlock()
        return value
    }

    static func straightenTransform(for extent: CGRect, angleDeg: Double) -> CGAffineTransform {
        guard angleDeg != 0 else { return .identity }
        let a = CGFloat(angleDeg) * .pi / 180
        let cx = extent.midX, cy = extent.midY
        var t = CGAffineTransform(translationX: cx, y: cy)
        t = t.rotated(by: a)
        t = t.translatedBy(x: -cx, y: -cy)
        return t
    }

    static func geometryBeforeStraighten(_ source: CIImage, _ p: EditParams, resolvedAuto: ResolvedPerspective? = nil) -> CIImage {
        var img = oriented(source, p)
        // 1b) 透视校正（优先 Guided Upright 2–4 条参考线；其次自动 Vision 矩形检测；再其次手动垂直/水平滑块）
        if p.uprightGuides.count >= 2 {
            img = GuidedUprightEngine.apply(img, guides: p.uprightGuides, constrainCrop: p.uprightConstrainCrop)
        } else if p.perspectiveAuto {
            if let quad = (resolvedAuto ?? resolvedPerspective(source, p))?.quad(in: img.extent) {
                img = applyPerspective(img, quad)
            }
        } else if p.perspectiveV != 0 || p.perspectiveH != 0 {
            img = applyPerspective(img, manualPerspectiveQuad(extent: img.extent,
                                                              vertical: p.perspectiveV,
                                                              horizontal: p.perspectiveH))
        }
        return img
    }

    static func applyStraightenAndCrop(_ sourceImg: CIImage, _ p: EditParams) -> CIImage {
        var img = sourceImg
        // 2) 水平矫正 + 裁剪（先定画框，后面所有调整都在框内）
        if p.straighten != 0 {
            img = img.transformed(by: straightenTransform(for: img.extent, angleDeg: p.straighten))
        }
        if p.cropW < 0.999 || p.cropH < 0.999 || p.cropX > 0.001 || p.cropY > 0.001 {
            let e = img.extent
            let bounds = CGRect(x: e.minX + e.width * p.cropX,
                                y: e.minY + e.height * p.cropY,
                                width: e.width * p.cropW,
                                height: e.height * p.cropH)
            // Integral expands outward. Snap only floating-point noise at an
            // integer edge so an exact pixel crop does not gain an extra pixel.
            func pixelEdge(_ value: CGFloat) -> CGFloat {
                let nearest = value.rounded()
                return abs(value - nearest) < 0.000001 ? nearest : value
            }
            let x = pixelEdge(bounds.minX), y = pixelEdge(bounds.minY)
            let r = CGRect(x: x, y: y, width: pixelEdge(bounds.maxX) - x, height: pixelEdge(bounds.maxY) - y).integral
            if !r.isEmpty { img = img.cropped(to: r) }
        }
        return img
    }

    static func geometry(_ source: CIImage, _ p: EditParams, resolvedAuto: ResolvedPerspective? = nil) -> CIImage {
        let pre = geometryBeforeStraighten(source, p, resolvedAuto: resolvedAuto)
        return applyStraightenAndCrop(pre, p)
    }

    static func hasHeavyRetouchOps(_ p: EditParams) -> Bool {
        let active = p.retouchSpots.filter { $0.enabled && !$0.points.isEmpty && $0.opacity > 0.002 }
        return active.count >= 3 || active.contains(where: { $0.mode == .remove })
    }

    static func hasHeavyColdNeuralOps(source: CIImage, longEdge: CGFloat, fullResolution: Bool,
                                      params p: EditParams, resolvedAuto: ResolvedPerspective? = nil) -> Bool {
        let e = source.extent
        guard !e.isEmpty, !e.isInfinite, max(e.width, e.height) > 0 else { return false }
        let scale: CGFloat = fullResolution ? 1 : min(1, longEdge / max(e.width, e.height))
        let useFullSlot = fullResolution || scale >= 0.9999
        let keyEdge: CGFloat = useFullSlot ? 0 : longEdge

        stageLock.lock()
        let base: CIImage? = useFullSlot
            ? fullResSourceCache.first(where: { $0.sourceRef === source && $0.longEdgeKey == keyEdge })?.image
            : proxySourceCache.first(where: { $0.sourceRef === source && $0.longEdgeKey == keyEdge })?.image
        stageLock.unlock()

        let cachedStage = base.flatMap { lookupStageCache(source: $0, params: p, resolvedAuto: resolvedAuto) }
        if hasHeavyRetouchOps(p) && cachedStage == nil {
            return true
        }
        if p.aiDenoise > 0 && CoreMLDenoiseEngine.shared.isModelInstalled {
            guard let stage = cachedStage else { return true }
            if !NeuralDenoiseEngine.hasCachedDenoise(for: stage, cacheSource: stage, cacheSalt: "\(p.whiteBalanceGains)") {
                return true
            }
        }
        return false
    }

    static func render(_ source: CIImage, _ p: EditParams, disparityMask: CIImage? = nil,
                       selectedMask: UUID? = nil, resolvedAuto: ResolvedPerspective? = nil,
                       forExport: Bool = false, targetPeakNits: Double? = nil,
                       bypassDRT: Bool = false, useStageCache: Bool = true,
                       interactiveDraft: Bool = false, deferHeavyNeuralOps: Bool = false,
                       photoCacheID: String? = nil,
                       exportMaxLongEdge: Int = 0, exportCropAspect: String = "none",
                       exportPreferHalfFloat: Bool = true, exportContext: CIContext? = nil,
                       shouldCancel: (@Sendable () -> Bool)? = nil,
                       maskPreview: ((CIImage) -> Void)? = nil) -> CIImage {
        if shouldCancel?() == true { return source }
        let allowStageCache = useStageCache && !forExport
        let exportBakeCtx = forExport ? (exportContext ?? MetalEngine.shared.makeExportCIContext()) : nil
        defer { exportBakeCtx?.clearCaches() }
        let baseImg: CIImage
        let deferRetouch = (deferHeavyNeuralOps || interactiveDraft) && !forExport && hasHeavyRetouchOps(p)
        let cacheEpoch: UInt64 = {
            guard allowStageCache else { return 0 }
            stageLock.lock(); defer { stageLock.unlock() }
            return stageEpoch
        }()
        let renderKey = allowStageCache ? RenderStageKey(p, resolved: resolvedAuto) : nil
        if let renderKey, let cached = lookupStageCache(source: source, key: renderKey) {
            baseImg = cached
        } else {
            var pre = geometryBeforeStraighten(source, p, resolvedAuto: resolvedAuto)
            let preGeoSpots = p.retouchSpots.filter { $0.preGeometrySpace }
            if !preGeoSpots.isEmpty && !deferRetouch {
                if forExport && pre !== source {
                    pre = MetalEngine.shared.bakeToTextureCIImage(
                        pre, extent: pre.extent, waitUntilCompleted: true,
                        preferHalfFloat: exportPreferHalfFloat, context: exportBakeCtx
                    ) ?? pre
                }
                if shouldCancel?() == true { return pre }
                let rootKey = renderKey.map {
                    RenderGeometry(p, includeCrop: false, resolvedAuto: resolvedAuto).signature + "|\($0.model)"
                }
                pre = RetouchEngine.apply(pre, spots: preGeoSpots, workingSpace: workingColorSpace,
                                          cacheRootKey: rootKey, cacheSourceRef: allowStageCache ? source : nil,
                                          shouldCancel: shouldCancel)
                if shouldCancel?() == true { return pre }
            }
            var geo = applyStraightenAndCrop(pre, p)
            let legacySpots = p.retouchSpots.filter { !$0.preGeometrySpace }
            if !legacySpots.isEmpty && !deferRetouch {
                if forExport && geo !== source && (preGeoSpots.isEmpty || geo !== pre) {
                    geo = MetalEngine.shared.bakeToTextureCIImage(
                        geo, extent: geo.extent, waitUntilCompleted: true,
                        preferHalfFloat: exportPreferHalfFloat, context: exportBakeCtx
                    ) ?? geo
                }
                if shouldCancel?() == true { return geo }
                let rootKey = renderKey.map {
                    // Legacy edits depend on all pre-crop strokes, but not on later legacy strokes.
                    let pre = RetouchEngine.prefixSignature(preGeoSpots)
                    return $0.geometry.signature + "|\($0.model)|legacy|\(pre)"
                }
                geo = RetouchEngine.apply(geo, spots: legacySpots, workingSpace: workingColorSpace,
                                          cacheRootKey: rootKey, cacheSourceRef: allowStageCache ? source : nil,
                                          shouldCancel: shouldCancel)
                if shouldCancel?() == true { return geo }
            }
            // 非超分限边导出在几何+消除之后先中心裁切画幅再尽早下采样，保证目标尺寸精确且后续算子只跑目标分辨率
            if forExport && !p.superResolution {
                geo = ExportGeometry.photo(geo, aspect: exportCropAspect, edge: exportMaxLongEdge)
            }
            if shouldCancel?() == true { return geo }
            if forExport {
                // 导出前单次烘焙为独立 GPU 纹理，切断上游 CIRAWFilter 与镜头畸变图对下游多 Pass 的重复拉取
                geo = MetalEngine.shared.bakeToTextureCIImage(
                    geo, extent: geo.extent, waitUntilCompleted: true,
                    preferHalfFloat: exportPreferHalfFloat, context: exportBakeCtx
                ) ?? geo
            } else if geo !== source && (allowStageCache || (!deferRetouch && (!preGeoSpots.isEmpty || !legacySpots.isEmpty))) {
                geo = MetalEngine.shared.bakeToTextureCIImage(geo, extent: geo.extent) ?? geo
            }
            if let renderKey, !deferRetouch, shouldCancel?() != true {
                storeStageCache(source: source, key: renderKey, image: geo, epoch: cacheEpoch)
            }
            baseImg = geo
        }
        if shouldCancel?() == true { return baseImg }

        var img = baseImg
        let refScale = max(0.15, max(img.extent.width, img.extent.height) / 2200.0)
        let useMetal = MetalEngine.shared.isAvailable

        let gains = p.whiteBalanceGains
        if gains.count == 3, gains != [1, 1, 1], gains.allSatisfy({ $0.isFinite && $0 > 0 }) {
            img = img.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: gains[0], y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: gains[1], z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: gains[2], w: 0)
            ])
        }
        // 2a) P3 线性 RAW 域保边降噪（在曝光/对比拉升之前压平噪点，避免放大颗粒与彩色伪影）
        if p.aiDenoise > 0 {
            let allowNeural = forExport || (!deferHeavyNeuralOps && !interactiveDraft)
            img = NeuralDenoiseEngine.applyDenoise(img, amount: p.aiDenoise, detail: p.aiDenoiseDetail,
                                                   refScale: refScale, cacheSource: baseImg, cacheSalt: "\(gains)",
                                                   allowHeavyCoreML: allowNeural,
                                                   yieldBetweenTiles: !forExport,
                                                   shouldCancel: shouldCancel)
            if shouldCancel?() == true { return img }
        }
        // 2b) 镜头校正：横向色差（R/B 通道反向微缩放）与紫边抑制
        if p.caAmount != 0 { img = correctLateralCA(img, amount: p.caAmount) }
        if p.purpleFringe > 0 { img = defringePurple(img, strength: p.purpleFringe) }

        // 3) 白平衡
        if p.temperature != 0 || p.tint != 0 {
            img = img.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: 6500, y: 0),
                "inputTargetNeutral": CIVector(x: CGFloat(6500 - p.temperature * 25),
                                               y: CGFloat(p.tint))
            ])
        }

        // 3a) 相机配置文件（内置 Flat/Vivid/Portrait、用户导入 .dcp 或自动匹配的 Adobe .dcp）
        if !p.cameraProfileName.isEmpty {
            let resolvedID = DCPProfileEngine.resolveProfileID(requestedName: p.cameraProfileName) ?? p.cameraProfileName
            let dcpHasMatrix = DCPProfileEngine.loadProfile(id: resolvedID)?.hasCameraMatrix == true
            let useCamSpace = (p.rawDecoderMode == .libRaw) && LibRawEngine.shared.isAvailable && dcpHasMatrix
            img = DCPProfileEngine.apply(img, profileID: resolvedID,
                                         amount: p.cameraProfileAmount,
                                         temperatureKelvin: 6500 - p.temperature * 25,
                                         inputIsCameraRGB: useCamSpace)
        }

        // 3b) 校准：改 RGB 三原色的原色（白点保持不变），定风格基调
        if !p.primRed.isNeutral || !p.primGreen.isNeutral || !p.primBlue.isNeutral {
            let m = Calibration.matrix(red: p.primRed, green: p.primGreen, blue: p.primBlue)
            img = img.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: m[0], y: m[1], z: m[2], w: 0),
                "inputGVector": CIVector(x: m[3], y: m[4], z: m[5], w: 0),
                "inputBVector": CIVector(x: m[6], y: m[7], z: m[8], w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)
            ])
        }

        // 4) 曝光 / Adobe XMP Look / 对比(对数中灰 + AgX 滚降) / 饱和
        if p.exposure != 0 {
            img = img.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: NSNumber(value: p.exposure)])
        }
        // 4a) Adobe XMP Creative Look（LookTable + RGBTable）在曝光线性比例确立后、对比/曲线前作用
        if !p.adobeLook.isEmpty && p.adobeLook.amount > 0.001 {
            img = AdobeLookEngine.apply(img, spec: p.adobeLook)
        }
        if p.vibrance != 0 {
            img = img.applyingFilter("CIVibrance", parameters: ["inputAmount": NSNumber(value: p.vibrance / 100)])
        }
        let satScale = p.saturation < 0 ? max(0.0, 1.0 + p.saturation / 100.0) : (1.0 + p.saturation / 100.0 * 0.85)
        if useMetal {
            let midRolloff = p.colorScience == .sceneOpenDRT ? 0.0 : p.highlightRolloff
            img = MetalContrastAgXKernel.apply(img, contrast: p.contrast, pivot: p.contrastPivot, rolloff: midRolloff)
            if p.saturation != 0 {
                img = img.applyingFilter("CIColorControls", parameters: [
                    kCIInputContrastKey: NSNumber(value: 1.0),
                    kCIInputSaturationKey: NSNumber(value: satScale)
                ])
            }
        } else if p.contrast != 0 || p.saturation != 0 {
            img = img.applyingFilter("CIColorControls", parameters: [
                kCIInputContrastKey: NSNumber(value: 1 + p.contrast / contrastScale),
                kCIInputSaturationKey: NSNumber(value: satScale)
            ])
        }

        // 4b) 去朦胧：暗通道先验 + Guided Filter（Metal 不可用时回退传统矩阵）
        if p.dehaze != 0 {
            if useMetal {
                img = MetalDehazeKernel.apply(img, amount: p.dehaze, refScale: refScale)
            } else {
                let a = p.dehaze / 100
                let s = 1 + a * 0.22
                let bias = -a * 0.018
                img = img.applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: s, y: 0, z: 0, w: 0),
                    "inputGVector": CIVector(x: 0, y: s, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: s, w: 0),
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                    "inputBiasVector": CIVector(x: bias, y: bias, z: bias, w: 0)
                ])
                img = img.applyingFilter("CIColorControls", parameters: [
                    kCIInputContrastKey: NSNumber(value: 1 + a * 0.16),
                    kCIInputSaturationKey: NSNumber(value: 1 + max(a, 0) * 0.30)
                ])
            }
        }

        // 4c) HDR：把高光压回来、暗部抬起来
        if p.hdrMode {
            let amt = p.hdrLimit / 100
            img = img.applyingFilter("CIHighlightShadowAdjust", parameters: [
                "inputHighlightAmount": NSNumber(value: 1 - amt),
                "inputShadowAmount": NSNumber(value: amt * 0.8 - 0.1)
            ])
        }

        // 5) 高光/阴影/白/黑：Metal Guided Filter 保边局部影调 + 双向黑白场
        if p.blacks != 0 || p.shadows != 0 || p.highlights != 0 || p.whites != 0 {
            if useMetal {
                img = MetalLocalToneKernel.apply(img, highlights: p.highlights, shadows: p.shadows,
                                                 whites: p.whites, blacks: p.blacks, refScale: refScale)
            } else {
                let xs: [CGFloat] = [0.0, 0.25, 0.5, 0.75, 1.0]
                var ys: [CGFloat] = [0.0, 0.25, 0.5, 0.75, 1.0]
                ys[0] += CGFloat(p.blacks / 100) * 0.10
                ys[1] += CGFloat(p.shadows / 100) * 0.10
                ys[3] += CGFloat(p.highlights / 100) * 0.10
                ys[4] += CGFloat(p.whites / 100) * 0.10
                for i in 0..<5 { ys[i] = min(max(ys[i], 0), 1) }
                img = img.applyingFilter("CIToneCurve", parameters: [
                    "inputPoint0": CIVector(x: xs[0], y: ys[0]),
                    "inputPoint1": CIVector(x: xs[1], y: ys[1]),
                    "inputPoint2": CIVector(x: xs[2], y: ys[2]),
                    "inputPoint3": CIVector(x: xs[3], y: ys[3]),
                    "inputPoint4": CIVector(x: xs[4], y: ys[4])
                ])
            }
        }

        // 5b) 5 通道曲线 + Refine Sat + 颜色分级（Metal GPU 实时浮点，保留 >1.0 高光外推）
        if CurveCube.needs(p) {
            if useMetal {
                img = MetalCurvesGradingKernel.apply(img, params: p)
            } else if let f = CurveCube.filter(p) {
                f.setValue(img, forKey: kCIInputImageKey)
                if let o = f.outputImage { img = o }
            }
        }

        // 6) HSL + 点颜色（OKLCH 感知均匀空间）
        if !p.hsl.isNeutral || p.pointColors.contains(where: { !$0.isNeutral }) {
            if useMetal {
                img = MetalOKLCHColorKernel.apply(img, hsl: p.hsl, pointColors: p.pointColors)
            } else if !p.hsl.isNeutral, let f = HSLCube.filter(p.hsl) {
                f.setValue(img, forKey: kCIInputImageKey)
                if let o = f.outputImage { img = o }
            }
        }

        // 7) 黑白（支持 8 通道 GrayMixer 或 3 通道权重）
        if p.mono {
            if !p.grayMixer.isNeutral {
                img = MonoMixerCube.apply(to: img, mixer: p.grayMixer,
                                          baseWeights: (p.monoRed, p.monoGreen, p.monoBlue))
            } else {
                let wr = CGFloat(p.monoRed), wg = CGFloat(p.monoGreen), wb = CGFloat(p.monoBlue)
                let s = wr + wg + wb > 0 ? (wr + wg + wb) : 1
                let r = wr / s, g = wg / s, b = wb / s
                img = img.applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: r, y: g, z: b, w: 0),
                    "inputGVector": CIVector(x: r, y: g, z: b, w: 0),
                    "inputBVector": CIVector(x: r, y: g, z: b, w: 0),
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)
                ])
            }
        }

        // 8a) 物理胶片显影引擎 (FilmPrint)
        if useMetal, p.filmPrintPreset != .none, p.filmPrintStrength > 0.001,
           let fp = FilmPrintProfile.resolved(
               preset: p.filmPrintPreset,
               latitude: p.filmPrintLatitude,
               dir: p.filmPrintDIR,
               preFlash: p.filmPrintPreFlash,
               warmth: p.filmPrintWarmth
           ) {
            img = MetalFilmPrintKernel.apply(img, profile: fp, strength: p.filmPrintStrength, refScale: refScale)
        }

        // 8b) 胶片 CLUT（100% 立方体缓存 + GPU 线性混合，拖动强度滑杆零 CPU 重算）
        if !p.clutName.isEmpty && p.clutStrength > 0.0001 {
            img = CLUTLibrary.shared.apply(to: img, name: p.clutName, strength: p.clutStrength,
                                           highlightProtect: p.clutHighlightProtect, useMetal: useMetal)
        }

        // 9) 清晰度 + 纹理（保边多频段分解，半径分辨率无关）
        if p.clarity != 0 || p.texture != 0 {
            if useMetal {
                img = MetalEdgeDetailKernel.apply(img, clarity: p.clarity, texture: p.texture, refScale: refScale)
            } else {
                if p.clarity != 0 {
                    img = img.applyingFilter("CIUnsharpMask", parameters: [
                        kCIInputRadiusKey: NSNumber(value: max(22.0 * Double(refScale), 2.0)),
                        kCIInputIntensityKey: NSNumber(value: p.clarity / 100)
                    ])
                }
                if p.texture != 0 {
                    img = img.applyingFilter("CIUnsharpMask", parameters: [
                        kCIInputRadiusKey: NSNumber(value: max(3.5 * Double(refScale), 0.8)),
                        kCIInputIntensityKey: NSNumber(value: p.texture / 100)
                    ])
                }
            }
        }

        // 10) 降噪与锐化（半径均随画幅比例归一化，确保预览与导出 100% 一致）
        if p.denoiseColor > 0 {
            if useMetal {
                img = MetalRawDenoiseKernel.apply(img, amount: p.denoiseColor, detail: 100, chromaOnly: true, refScale: refScale)
            } else if let f = CIFilter(name: "CIDissolveTransition") {
                f.setValue(img, forKey: "inputImage")
                f.setValue(img.applyingFilter("CIMedianFilter"), forKey: "inputTargetImage")
                f.setValue(NSNumber(value: min(p.denoiseColor / 100, 1)), forKey: "inputTime")
                if let o = f.outputImage?.cropped(to: img.extent) { img = o }
            }
        }
        if p.denoise > 0 {
            img = img.applyingFilter("CINoiseReduction", parameters: [
                "inputNoiseLevel": NSNumber(value: p.denoise / 100 * 0.1),
                "inputSharpness": NSNumber(value: 0.4)
            ])
        }
        if p.sharpen > 0 {
            let sharpenScale = max(1.0, Double(refScale))
            let detail = min(max(p.sharpenDetail, 0), 1)
            var sharp = img
            if detail < 0.999 {
                sharp = sharp.applyingFilter("CIUnsharpMask", parameters: [
                    kCIInputRadiusKey: NSNumber(value: max(p.sharpenRadius * sharpenScale, 0.3)),
                    kCIInputIntensityKey: NSNumber(value: p.sharpen * (1 - detail))
                ])
            }
            if detail > 0.001 {
                sharp = sharp.applyingFilter("CIUnsharpMask", parameters: [
                    kCIInputRadiusKey: NSNumber(value: max(0.6 * sharpenScale, 0.3)),
                    kCIInputIntensityKey: NSNumber(value: p.sharpen * detail)
                ])
            }
            if p.sharpenMask > 0 {
                let blurred = img.applyingFilter("CIGaussianBlur", parameters: [
                    kCIInputRadiusKey: NSNumber(value: max(1.6 * sharpenScale, 0.4))
                ])
                var edges = img.applyingFilter("CIDifferenceBlendMode", parameters: [
                    kCIInputBackgroundImageKey: blurred
                ])
                edges = edges.applyingFilter("CIGammaAdjust", parameters: [
                    "inputPower": NSNumber(value: 0.45 + p.sharpenMask / 100 * 0.15)
                ])
                let g = 10.0
                edges = edges.applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: 0.2126 * g, y: 0.7152 * g, z: 0.0722 * g, w: 0),
                    "inputGVector": CIVector(x: 0.2126 * g, y: 0.7152 * g, z: 0.0722 * g, w: 0),
                    "inputBVector": CIVector(x: 0.2126 * g, y: 0.7152 * g, z: 0.0722 * g, w: 0),
                    "inputAVector": CIVector(x: 0.2126 * g, y: 0.7152 * g, z: 0.0722 * g, w: 0)
                ])
                let masked = sharp.applyingFilter("CIBlendWithMask", parameters: [
                    kCIInputBackgroundImageKey: img,
                    kCIInputMaskImageKey: edges.cropped(to: img.extent)
                ])
                img = masked
            } else {
                img = sharp
            }
        }

        // 10b) 人像精修（置于降噪/锐化之后、颗粒/暗角/局部蒙版/OpenDRT 之前）
        if PortraitRetouchKernel.isFeatureEnabled {
            let deferVision = deferHeavyNeuralOps && !forExport
            if selectedMask == PortraitMaskID.preview,
               let pMask = PortraitRetouchKernel.previewMask(for: img, portrait: p.portrait,
                                                             photoCacheID: photoCacheID,
                                                             interactiveDraft: interactiveDraft,
                                                             deferColdVisionMasks: deferVision,
                                                             maskAnalysisImage: baseImg,
                                                             shouldCancel: shouldCancel) {
                maskPreview?(pMask)
            }
            if p.portrait.hasRenderEffect {
                img = PortraitRetouchKernel.apply(img, portrait: p.portrait,
                                                  photoCacheID: photoCacheID,
                                                  refScale: refScale,
                                                  interactiveDraft: interactiveDraft || deferHeavyNeuralOps,
                                                  deferColdVisionMasks: deferVision,
                                                  maskAnalysisImage: baseImg,
                                                  shouldCancel: shouldCancel)
                if shouldCancel?() == true { return img }
            }
        }

        // 11) 暗角
        if p.vignette != 0 {
            let e = img.extent
            let r = max(e.width, e.height) * CGFloat(0.3 + p.vignetteStart * 0.7)
            img = img.applyingFilter("CIVignette", parameters: [
                kCIInputIntensityKey: NSNumber(value: p.vignette / 100 * 2.5),
                kCIInputRadiusKey: NSNumber(value: r)
            ])
        }

        // 11c) Halation 光晕
        if p.halation > 0 {
            img = addHalation(img, amount: p.halation,
                              threshold: p.halationThreshold,
                              radiusFactor: p.halationRadius)
        }

        // 11d) 焦外散景
        if p.bokehAmount > 0 {
            img = applyBokeh(img, p, disparityMask: disparityMask, shouldCancel: shouldCancel)
            if shouldCancel?() == true { return img }
        }

        // 12) 物理银盐颗粒（分辨率无关）
        if p.grain > 0 {
            if useMetal {
                img = MetalFilmGrainKernel.apply(img, amount: p.grain, size: p.grainSize, roughness: p.grainRoughness)
            } else {
                img = addGrain(img, amount: p.grain, size: p.grainSize)
            }
        }

        // 13) 蒙版
        if let mask = p.masks.first(where: { $0.id == selectedMask && $0.kind == .depth }),
           let image = maskImage(for: mask, extent: img.extent, analyzed: img,
                                 photoCacheID: photoCacheID, interactiveDraft: interactiveDraft,
                                 shouldCancel: shouldCancel) {
            maskPreview?(image)
        }
        img = applyMasks(img, p, selectedMask: selectedMask, maskPreview: maskPreview,
                         refScale: refScale, photoCacheID: photoCacheID,
                         interactiveDraft: interactiveDraft,
                         deferColdVisionMasks: deferHeavyNeuralOps && !forExport,
                         shouldCancel: shouldCancel)
        if shouldCancel?() == true { return img }

        // 14) 场景参考显示渲染变换（OpenDRT，严格置于调色/蒙版链最末端）
        if p.colorScience == .sceneOpenDRT && !bypassDRT && useMetal {
            img = MetalOpenDRTKernel.apply(img, params: p, targetPeakNits: targetPeakNits ?? 100.0)
        }

        if forExport && p.superResolution && !bypassDRT {
            img = NeuralDenoiseEngine.applySuperResolution(img, yieldBetweenTiles: false, shouldCancel: shouldCancel)
            if shouldCancel?() == true { return img }
        }

        return img
    }

    /// 将原始解码图按目标长边栅格化并缓存在 GPU 私有纹理中，避免每次拖滑杆重跑 RAW 解马赛克与下采样。
    static func materializedSource(_ src: CIImage, longEdge: CGFloat, fullResolution: Bool,
                                   shouldCancel: (@Sendable () -> Bool)? = nil) -> (image: CIImage, scale: CGFloat) {
        let e = src.extent
        guard !e.isEmpty, !e.isInfinite, max(e.width, e.height) > 0 else { return (src, 1) }
        let scale: CGFloat = fullResolution ? 1 : min(1, longEdge / max(e.width, e.height))
        let useFullSlot = fullResolution || scale >= 0.9999
        let keyEdge: CGFloat = useFullSlot ? 0 : longEdge

        if shouldCancel?() == true { return (src, 1) }
        var recipeHit: RawDecodeRecipe?
        let key = MaterializationKey(source: ObjectIdentifier(src), edge: keyEdge)
        stageLock.lock()
        if useFullSlot {
            fullResSourceCache.removeAll { $0.sourceRef == nil }
            if let hit = fullResSourceCache.first(where: { $0.sourceRef === src && $0.longEdgeKey == keyEdge }) {
                proxyHits &+= 1
                stageLock.unlock()
                return (hit.image, scale)
            }
        } else {
            proxySourceCache.removeAll { $0.sourceRef == nil }
            rawRecipeCache.removeAll { $0.sourceRef == nil }
            if let index = proxySourceCache.firstIndex(where: { $0.sourceRef === src && $0.longEdgeKey == keyEdge }) {
                let hit = proxySourceCache.remove(at: index)
                proxySourceCache.append(hit)
                proxyHits &+= 1
                stageLock.unlock()
                return (hit.image, scale)
            }
            recipeHit = rawRecipeCache.first(where: { $0.sourceRef === src })
        }
        // The leader completes the shared bake even if its own prefetch was superseded.
        // No worker waits under the cache lock, and the UI thread never waits on a worker.
        if let existing = materializing[key], !Thread.isMainThread {
            joined &+= 1
            stageLock.unlock()
            while existing.ready.wait(timeout: .now() + .milliseconds(20)) == .timedOut {
                if shouldCancel?() == true { return (src, 1) }
            }
            if let image = existing.image { return (image, scale) }
            return (src, 1)
        }
        let flight = Materialization()
        materializing[key] = flight
        bakeCount &+= 1
        stageLock.unlock()

        let base = scale < 1 ? src.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) : src
        var bakeInput = base
        // 代理预览阶段直接用 CIRAWFilter.scaleFactor 降采样解马赛克，避免触发全像素 24MP+ 解码瞬时峰值。
        // Reopening a RAW by path is only safe while it still names the same file.
        if !useFullSlot, scale < 0.99, let recipe = recipeHit, let version = recipe.version,
           PhotoSourceStamp.capture(recipe.url) == version, let raw = CIRAWFilter(imageURL: recipe.url) {
            configureRAWFilter(raw, rawEmbeddedLensCorrection: recipe.rawEmbeddedLensCorrection,
                               sceneLinear: recipe.sceneLinear, neutralTone: recipe.neutralTone,
                               scaleFactor: Float(min(max(scale, 0.1), 1.0)))
            if let rawProxy = validDecodedImage(raw.outputImage), PhotoSourceStamp.capture(recipe.url) == version {
                let rExt = rawProxy.extent
                let targetExt = base.extent
                if rExt.width > 0, rExt.height > 0, targetExt.width > 0, targetExt.height > 0 {
                    let toZero = CGAffineTransform(translationX: -rExt.minX, y: -rExt.minY)
                    let fitScale = CGAffineTransform(scaleX: targetExt.width / rExt.width, y: targetExt.height / rExt.height)
                    let toTarget = CGAffineTransform(translationX: targetExt.minX, y: targetExt.minY)
                    bakeInput = rawProxy.transformed(by: toZero.concatenating(fitScale).concatenating(toTarget)).cropped(to: targetExt)
                }
            }
        }
        let materialized = MetalEngine.shared.bakeToTextureCIImage(bakeInput, extent: base.extent) ?? bakeInput

        let cost = ImageCacheBudget.estimated(materialized)
        let entry = MaterializedSourceEntry(sourceRef: src, longEdgeKey: keyEdge, image: materialized, cost: cost)
        stageLock.lock()
        if materializing[key] === flight {
            materializing.removeValue(forKey: key)
            if useFullSlot {
                fullResSourceCache = cost <= ImageCacheBudget.bytes(1024) ? [entry] : []
            } else if cost <= proxyLimit {
                while proxySourceCache.count >= 6 || proxySourceCache.reduce(0, { $0 + $1.cost }) > proxyLimit - cost {
                    proxySourceCache.removeFirst()
                    proxyEvictions &+= 1
                }
                proxySourceCache.append(entry)
            }
        }
        flight.image = materialized
        stageLock.unlock()
        flight.ready.leave()
        return (materialized, scale)
    }

    static func hasCachedStage(forSource src: CIImage, longEdge: CGFloat, fullResolution: Bool,
                               params p: EditParams, resolvedAuto: ResolvedPerspective? = nil) -> Bool {
        let e = src.extent
        guard !e.isEmpty, !e.isInfinite, max(e.width, e.height) > 0 else { return false }
        let scale: CGFloat = fullResolution ? 1 : min(1, longEdge / max(e.width, e.height))
        let useFullSlot = fullResolution || scale >= 0.9999
        let keyEdge: CGFloat = useFullSlot ? 0 : longEdge

        stageLock.lock()
        let base: CIImage?
        if useFullSlot {
            base = fullResSourceCache.first(where: { $0.sourceRef === src && $0.longEdgeKey == keyEdge })?.image
        } else {
            base = proxySourceCache.first(where: { $0.sourceRef === src && $0.longEdgeKey == keyEdge })?.image
        }
        stageLock.unlock()
        guard let base else { return false }
        return lookupStageCache(source: base, params: p, resolvedAuto: resolvedAuto) != nil
    }

    static func evictFullResSourceCache() {
        stageLock.lock()
        fullResSourceCache.removeAll()
        materializing = materializing.filter { $0.key.edge != 0 }
        stageLock.unlock()
    }

    static func clearRenderCaches(keepProxySources: Bool = false) {
        stageLock.lock()
        stageEpoch &+= 1
        stageCache.removeAll()
        materializing.removeAll()
        fullResSourceCache.removeAll()
        if !keepProxySources { proxySourceCache.removeAll() }
        stageLock.unlock()
        perspectiveLock.lock()
        perspectiveEpoch &+= 1
        perspectiveCache.removeAll()
        perspectiveLock.unlock()
        aiCache.removeAll()
        MaskEngine.clearImageCache()
        DepthEngine.invalidateCache()
        RetouchEngine.clearCache()
        NeuralDenoiseEngine.clearCache()
        MetalEngine.shared.purgeGPUCaches()
    }

    static func clearStageCache() {
        clearRenderCaches(keepProxySources: false)
    }

    private static func lookupStageCache(source: CIImage, params p: EditParams, resolvedAuto: ResolvedPerspective?) -> CIImage? {
        lookupStageCache(source: source, key: RenderStageKey(p, resolved: resolvedAuto))
    }

    private static func lookupStageCache(source: CIImage, key: RenderStageKey) -> CIImage? {
        stageLock.lock(); defer { stageLock.unlock() }
        stageCache.removeAll { $0.sourceRef == nil }
        guard let index = stageCache.firstIndex(where: { $0.sourceRef === source && $0.key == key }) else {
            stageMisses &+= 1
            return nil
        }
        stageHits &+= 1
        let entry = stageCache.remove(at: index)
        stageCache.append(entry)
        return entry.image
    }

    private static func storeStageCache(source: CIImage, key: RenderStageKey, image: CIImage, epoch: UInt64) {
        let cost = ImageCacheBudget.estimated(image)
        guard cost <= stageLimit else { return }
        stageLock.lock(); defer { stageLock.unlock() }
        guard stageEpoch == epoch else { return }
        stageCache.removeAll { $0.sourceRef == nil || ($0.sourceRef === source && $0.key == key) }
        while stageCache.count >= 4 || stageCache.reduce(0, { $0 + $1.cost }) > stageLimit - cost {
            stageCache.removeFirst()
            stageEvictions &+= 1
        }
        stageCache.append(StageCacheEntry(sourceRef: source, key: key, image: image, cost: cost))
    }

    // MARK: - 颗粒
    private static func addGrain(_ img: CIImage, amount: Double, size: Double) -> CIImage {
        let e = img.extent
        guard let generator = CIFilter(name: "CIRandomGenerator"),
              let generated = generator.outputImage else { return img }
        var noise = generated.cropped(to: e)
        noise = noise.applyingFilter("CIColorControls", parameters: [
            kCIInputSaturationKey: NSNumber(value: 0),
            kCIInputContrastKey: NSNumber(value: 0.5 + size * 2)
        ])
        let gray = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: e)
        let alpha = CIImage(color: CIColor(red: 1, green: 1, blue: 1, alpha: CGFloat(amount / 100))).cropped(to: e)
        let mixed = noise.applyingFilter("CIBlendWithAlphaMask", parameters: [
            kCIInputBackgroundImageKey: gray,
            kCIInputMaskImageKey: alpha
        ])
        return mixed.applyingFilter("CISoftLightBlendMode", parameters: [kCIInputBackgroundImageKey: img])
    }

    // MARK: - 蒙版
    private static func applyMasks(_ base: CIImage, _ p: EditParams,
                                   selectedMask: UUID?, maskPreview: ((CIImage) -> Void)?,
                                   refScale: CGFloat = 1,
                                   photoCacheID: String? = nil,
                                   interactiveDraft: Bool = false,
                                   deferColdVisionMasks: Bool = false,
                                   shouldCancel: (@Sendable () -> Bool)? = nil) -> CIImage {
        var out = base
        let useMetal = MetalEngine.shared.isAvailable
        // depth 蒙版只喂散景，不做局部调整
        for m in p.masks where m.kind != .depth && (m.id == selectedMask || (m.enabled && !m.adjust.isNeutral)) {
            if shouldCancel?() == true { return out }
            // Vision/高级蒙版由 MaskEngine 统一求值（支持跨蒙版/跨分辨率复用缓存）
            let maskImg = maskImage(for: m, extent: out.extent, analyzed: out,
                                    photoCacheID: photoCacheID, interactiveDraft: interactiveDraft,
                                    deferColdVisionMasks: deferColdVisionMasks,
                                    shouldCancel: shouldCancel)
            guard let maskImg else { continue }
            if m.id == selectedMask { maskPreview?(maskImg) }
            guard m.enabled, !m.adjust.isNeutral else { continue }
            var adj = out
            let a = m.adjust
            if a.exposure != 0 {
                adj = adj.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: NSNumber(value: a.exposure)])
            }
            if useMetal {
                if a.contrast != 0 {
                    adj = MetalContrastAgXKernel.apply(adj, contrast: a.contrast, pivot: 0, rolloff: 0)
                }
                if a.saturation != 0 {
                    adj = adj.applyingFilter("CIColorControls", parameters: [
                        kCIInputContrastKey: NSNumber(value: 1.0),
                        kCIInputSaturationKey: NSNumber(value: 1 + a.saturation / 200)
                    ])
                }
            } else if a.contrast != 0 || a.saturation != 0 {
                adj = adj.applyingFilter("CIColorControls", parameters: [
                    kCIInputContrastKey: NSNumber(value: 1 + a.contrast / contrastScale),
                    kCIInputSaturationKey: NSNumber(value: 1 + a.saturation / 200)
                ])
            }
            if a.temperature != 0 || a.tint != 0 {
                adj = adj.applyingFilter("CITemperatureAndTint", parameters: [
                    "inputNeutral": CIVector(x: 6500, y: 0),
                    "inputTargetNeutral": CIVector(x: CGFloat(6500 - a.temperature * 25), y: CGFloat(a.tint))
                ])
            }
            if a.dehaze != 0 {
                if useMetal {
                    adj = MetalDehazeKernel.apply(adj, amount: a.dehaze, refScale: refScale)
                } else {
                    let amount = a.dehaze / 100
                    let scale = 1 + amount * 0.22
                    let bias = -amount * 0.018
                    adj = adj.applyingFilter("CIColorMatrix", parameters: [
                        "inputRVector": CIVector(x: scale, y: 0, z: 0, w: 0),
                        "inputGVector": CIVector(x: 0, y: scale, z: 0, w: 0),
                        "inputBVector": CIVector(x: 0, y: 0, z: scale, w: 0),
                        "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                        "inputBiasVector": CIVector(x: bias, y: bias, z: bias, w: 0)
                    ])
                    adj = adj.applyingFilter("CIColorControls", parameters: [
                        kCIInputContrastKey: NSNumber(value: 1 + amount * 0.16),
                        kCIInputSaturationKey: NSNumber(value: 1 + max(amount, 0) * 0.30)
                    ])
                }
            }
            if a.blacks != 0 || a.shadows != 0 || a.highlights != 0 || a.whites != 0 {
                if useMetal {
                    adj = MetalLocalToneKernel.apply(adj, highlights: a.highlights, shadows: a.shadows,
                                                     whites: a.whites, blacks: a.blacks, refScale: refScale)
                } else {
                    let xs: [CGFloat] = [0.0, 0.25, 0.5, 0.75, 1.0]
                    var ys: [CGFloat] = [0.0, 0.25, 0.5, 0.75, 1.0]
                    ys[0] += CGFloat(a.blacks / 100) * 0.10
                    ys[1] += CGFloat(a.shadows / 100) * 0.10
                    ys[3] += CGFloat(a.highlights / 100) * 0.10
                    ys[4] += CGFloat(a.whites / 100) * 0.10
                    for i in 0..<5 { ys[i] = min(max(ys[i], 0), 1) }
                    adj = adj.applyingFilter("CIToneCurve", parameters: [
                        "inputPoint0": CIVector(x: xs[0], y: ys[0]),
                        "inputPoint1": CIVector(x: xs[1], y: ys[1]),
                        "inputPoint2": CIVector(x: xs[2], y: ys[2]),
                        "inputPoint3": CIVector(x: xs[3], y: ys[3]),
                        "inputPoint4": CIVector(x: xs[4], y: ys[4])
                    ])
                }
            }
            if let localCurve = a.curve, !localCurve.isIdentity {
                var tmp = EditParams()
                tmp.curve = localCurve
                if useMetal {
                    adj = MetalCurvesGradingKernel.apply(adj, params: tmp)
                } else if let f = CurveCube.filter(tmp) {
                    f.setValue(adj, forKey: kCIInputImageKey)
                    if let o = f.outputImage { adj = o }
                }
            }
            if abs(a.hueShift) > 0.01 || (a.pointColor != nil && !a.pointColor!.isNeutral) {
                let pts = a.pointColor.map { [$0] } ?? []
                if useMetal {
                    adj = MetalOKLCHColorKernel.apply(adj, hsl: HSLMix(), pointColors: pts, localHueShift: a.hueShift)
                } else if abs(a.hueShift) > 0.01 {
                    adj = adj.applyingFilter("CIHueAdjust", parameters: [kCIInputAngleKey: NSNumber(value: a.hueShift * .pi / 180)])
                }
            }
            if !a.clutName.isEmpty && a.clutStrength > 0.0001 {
                adj = CLUTLibrary.shared.apply(to: adj, name: a.clutName, strength: a.clutStrength,
                                               highlightProtect: p.clutHighlightProtect, useMetal: useMetal)
            }
            if a.clarity != 0 || a.texture != 0 {
                if useMetal {
                    adj = MetalEdgeDetailKernel.apply(adj, clarity: a.clarity, texture: a.texture, refScale: refScale)
                } else {
                    if a.clarity != 0 {
                        adj = adj.applyingFilter("CIUnsharpMask", parameters: [
                            kCIInputRadiusKey: NSNumber(value: max(22.0 * Double(refScale), 2.0)),
                            kCIInputIntensityKey: NSNumber(value: a.clarity / 100)
                        ])
                    }
                    if a.texture != 0 {
                        adj = adj.applyingFilter("CIUnsharpMask", parameters: [
                            kCIInputRadiusKey: NSNumber(value: max(3.5 * Double(refScale), 0.8)),
                            kCIInputIntensityKey: NSNumber(value: a.texture / 100)
                        ])
                    }
                }
            }
            if a.denoise > 0 {
                adj = adj.applyingFilter("CINoiseReduction", parameters: [
                    "inputNoiseLevel": NSNumber(value: a.denoise / 100 * 0.1),
                    "inputSharpness": NSNumber(value: 0.4)
                ])
            }
            if a.sharpen != 0 {
                adj = adj.applyingFilter("CIUnsharpMask", parameters: [
                    kCIInputRadiusKey: NSNumber(value: max(1.2 * max(1.0, Double(refScale)), 0.3)),
                    kCIInputIntensityKey: NSNumber(value: a.sharpen / 100)
                ])
            }
            out = adj.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: out,
                kCIInputMaskImageKey: maskImg
            ])
        }
        return out
    }

    /// 用颜色立方体给画面每个像素算权重 → 蒙版。
    /// 权重同时写进 RGB 和 alpha，省得纠结混合模式到底看哪个通道。
    private static func cubeWeight(_ data: Data, appliedTo src: CIImage, extent: CGRect) -> CIImage {
        guard let f = CIFilter(name: "CIColorCube") else { return CIImage(color: .black).cropped(to: extent) }
        f.setValue(RangeCube.dim, forKey: "inputCubeDimension")
        f.setValue(data, forKey: "inputCubeData")
        f.setValue(src, forKey: kCIInputImageKey)
        guard let o = f.outputImage else { return CIImage(color: .black).cropped(to: extent) }
        // 三个通道原样透传，只把权重写进 alpha。
        //
        // 原来这里三个通道都写成 (1,1,1)，也就是 R_out = G_out = B_out = R+G+B。
        // 立方体输出的权重本来是 w，这一加变成了 3w，而 CIBlendWithMask 取的是
        // 蒙版的亮度 —— 等于把蒙版强度整体放大三倍。
        // 实测：一个 -0.7 EV 的亮度范围蒙版把白衬衫从 221 直接压到 3（反解出的等效权重 2.6），
        // 而不是按 -0.7 EV 该有的 ×0.615。
        let w = o.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 1, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: 1, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 1, w: 0),
            "inputAVector": CIVector(x: 1, y: 0, z: 0, w: 0)
        ])
        return w.cropped(to: extent)
    }

    static func maskImage(for m: Mask, extent: CGRect, analyzed: CIImage? = nil,
                          photoCacheID: String? = nil, interactiveDraft: Bool = false,
                          deferColdVisionMasks: Bool = false,
                          shouldCancel: (@Sendable () -> Bool)? = nil) -> CIImage? {
        if let analyzed {
            return MaskEngine.resolve(m, extent: extent, analyzed: analyzed,
                                      photoCacheID: photoCacheID, interactiveDraft: interactiveDraft,
                                      deferColdVisionMasks: deferColdVisionMasks,
                                      shouldCancel: shouldCancel)
        }
        let refScale = max(0.15, max(extent.width, extent.height) / 2200.0)
        guard var img = baseMaskImage(for: m, extent: extent, analyzed: nil, refScale: refScale,
                                      photoCacheID: photoCacheID, interactiveDraft: interactiveDraft,
                                      deferColdVisionMasks: deferColdVisionMasks,
                                      shouldCancel: shouldCancel) else { return nil }
        if m.inverted {
            img = img.applyingFilter("CIColorInvert")
        }
        if !m.refinements.isEmpty,
           let paint = refinementImage(m.refinements, extent: extent, analyzed: nil, interactiveDraft: interactiveDraft) {
            img = paint.composited(over: img).cropped(to: extent)
        }
        return img
    }

    /// 将灰度蒙版 CIImage 转为带真实 Alpha 通道的半透明红膜 CGImage（供画布「显示选区」直接渲染）。
    /// 直接在 Core Image 中按真实蒙版权重写入 Alpha，彻底规避 macOS SwiftUI `.mask(...luminanceToAlpha())`
    /// 在 NSHostingView 图层合成/离屏渲染下丢弃亮度遮罩导致整图泛红的 bug。
    static func maskOverlayImage(_ mask: CIImage, extent: CGRect, opacity: CGFloat = 0.48) -> CGImage? {
        guard !extent.isEmpty, !extent.isInfinite else { return nil }
        let flattened = mask
            .composited(over: CIImage(color: .black).cropped(to: extent))
            .cropped(to: extent)
        let tinted = flattened.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputAVector": CIVector(x: 0.2126 * opacity, y: 0.7152 * opacity, z: 0.0722 * opacity, w: 0),
            "inputBiasVector": CIVector(x: 0.92, y: 0.025, z: 0.032, w: 0)
        ]).cropped(to: extent)
        return ctx.createCGImage(tinted, from: extent, format: .RGBA8, colorSpace: srgb)
    }

    static func baseMaskImage(for m: Mask, extent: CGRect, analyzed: CIImage? = nil, refScale: CGFloat = 1,
                              photoCacheID: String? = nil, interactiveDraft: Bool = false,
                              deferColdVisionMasks: Bool = false,
                              shouldCancel: (@Sendable () -> Bool)? = nil) -> CIImage? {
        let w = extent.width, h = extent.height
        var img: CIImage
        switch m.kind {
        case .linear:
            let p0 = CIVector(x: extent.minX + w * m.x0, y: extent.minY + h * m.y0)
            let p1 = CIVector(x: extent.minX + w * m.x1, y: extent.minY + h * m.y1)
            guard let gradient = CIFilter(name: "CISmoothLinearGradient", parameters: [
                "inputPoint0": p0, "inputPoint1": p1,
                "inputColor0": CIColor.white, "inputColor1": CIColor.black
            ]), let output = gradient.outputImage else { return nil }
            img = output.cropped(to: extent)
        case .radial:
            if m.gradientVersion == 1 {
                guard !extent.isNull, !extent.isInfinite,
                      extent.minX.isFinite, extent.minY.isFinite,
                      extent.maxX.isFinite, extent.maxY.isFinite,
                      w.isFinite, h.isFinite, w > 0, h > 0,
                      m.x0.isFinite, m.y0.isFinite else { return nil }
                let cx = extent.minX + w * m.x0
                let cy = extent.minY + h * m.y0
                let radiusBase = min(w, h)
                let fallbackRadius = m.radius.isFinite ? min(max(m.radius, 0.003), 4) : 0.3
                let radiusX = m.radiusX ?? fallbackRadius
                let radiusY = m.radiusY ?? fallbackRadius
                let rx = radiusX.isFinite ? min(max(radiusX, 0.003), 4) : fallbackRadius
                let ry = radiusY.isFinite ? min(max(radiusY, 0.003), 4) : fallbackRadius
                guard cx.isFinite, cy.isFinite,
                      (radiusBase * rx).isFinite, (radiusBase * ry).isFinite else { return nil }
                let feather = m.feather.isFinite ? min(max(m.feather, 0), 1) : 0.6
                let angle = m.radialAngle.isFinite ? m.radialAngle.truncatingRemainder(dividingBy: 360) : 0
                // 局部圆的外边界固定，羽化只向内延伸；再缩放为椭圆并按图像坐标旋转。
                guard let gradient = CIFilter(name: "CIRadialGradient", parameters: [
                    "inputCenter": CIVector(x: 0, y: 0),
                    "inputRadius0": NSNumber(value: feather == 0 ? 0 : radiusBase * (1 - feather)),
                    "inputRadius1": NSNumber(value: feather == 0 ? radiusBase * 2 : radiusBase),
                    "inputColor0": CIColor.white, "inputColor1": CIColor.black
                ]), let output = gradient.outputImage else { return nil }
                // 零羽化用阈值构造硬边，避免两个渐变半径相等时的退化计算。
                let local = feather == 0
                    ? output.applyingFilter("CIColorThreshold", parameters: ["inputThreshold": NSNumber(value: 0.5)])
                    : output
                // radialAngle 在画布（Y 向下）中顺时针为正，Core Image（Y 向上）中需取反以保持与参考椭圆完全同向。
                let transform = CGAffineTransform(translationX: cx, y: cy)
                    .rotated(by: CGFloat(-angle * .pi / 180))
                    .scaledBy(x: CGFloat(rx), y: CGFloat(ry))
                img = local.transformed(by: transform).cropped(to: extent)
            } else {
                let c = CIVector(x: extent.minX + w * m.x0, y: extent.minY + h * m.y0)
                let radiusBase = min(w, h)
                let r0 = max(0, radiusBase * m.radius * (1 - m.feather))
                let r1 = max(r0 + 1, radiusBase * m.radius * (1 + m.feather * 0.5))
                guard let gradient = CIFilter(name: "CIRadialGradient", parameters: [
                    "inputCenter": c,
                    "inputRadius0": NSNumber(value: r0),
                    "inputRadius1": NSNumber(value: r1),
                    "inputColor0": CIColor.white, "inputColor1": CIColor.black
                ]), let output = gradient.outputImage else { return nil }
                img = output.cropped(to: extent)
            }
        case .brush, .depth:
            // depth 复用笔刷位图：用户涂白的区域 = 散景里被虚化的区域（不进局部调整，只喂给散景）
            guard let b = brushImage(m, extent: extent, analyzed: m.kind == .brush ? analyzed : nil,
                                     interactiveDraft: interactiveDraft) else { return nil }
            img = b
        case .colorRange:
            // 范围蒙版必须作用在真实画面上：每个像素按自己的颜色/亮度查权重
            guard let srcImg = analyzed else { return nil }
            img = cubeWeight(RangeCube.colorMask(sample: m.sampleRGB, tolerance: m.tolerance),
                             appliedTo: srcImg, extent: extent)
            // 模糊会把画幅撑大，必须裁回去
            let blurR = max(0.5, (1 + m.feather * 6) * Double(refScale))
            img = img.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: NSNumber(value: blurR)])
                .cropped(to: extent)
        case .luminanceRange:
            guard let srcImg = analyzed else { return nil }
            img = cubeWeight(RangeCube.luminanceMask(low: m.lumLow, high: m.lumHigh, soft: max(m.lumSoft, 0.01)),
                             appliedTo: srcImg, extent: extent)
        case .subject, .person, .foreground:
            // Vision 蒙版：拿当前画面跑模型（按照片/蒙版缓存并可跨分辨率复用）
            guard let srcImg = analyzed,
                  let ai = aiMask(for: m, extent: extent, analyzed: srcImg,
                                  photoCacheID: photoCacheID,
                                  deferColdVisionMasks: deferColdVisionMasks,
                                  shouldCancel: shouldCancel) else { return nil }
            img = ai
        case .sky, .background, .faceSkin, .bodySkin, .eyes, .eyebrows, .lips, .teeth, .hair, .clothes:
            return nil
        }
        return img
    }

    /// 供 MaskEngine 与 Auto Mask 复用的颜色吸附权重查询（输出 RGB=w, A=1 的不透明 [0, 1] 蒙版，供 CIMultiplyCompositing 精确相乘）。
    static func colorSimilarityMask(sampleRGB: [Double], tolerance: Double,
                                    appliedTo src: CIImage, extent: CGRect, refScale: CGFloat) -> CIImage {
        let cubeData = RangeCube.colorMask(sample: sampleRGB, tolerance: tolerance)
        var img: CIImage
        if let f = CIFilter(name: "CIColorCube") {
            f.setValue(RangeCube.dim, forKey: "inputCubeDimension")
            f.setValue(cubeData, forKey: "inputCubeData")
            f.setValue(src, forKey: kCIInputImageKey)
            img = (f.outputImage ?? CIImage(color: .black)).cropped(to: extent)
        } else {
            img = CIImage(color: .black).cropped(to: extent)
        }
        let blurR = max(0.5, 1.5 * Double(refScale))
        img = img.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: NSNumber(value: blurR)])
            .cropped(to: extent)
        return img
    }

    private static func strokeCanvasSize(for extent: CGRect, maxLongSide: Int) -> (w: Int, h: Int, shortSide: Double) {
        let ew = max(Double(extent.width), 1.0)
        let eh = max(Double(extent.height), 1.0)
        let scale = Double(maxLongSide) / max(ew, eh)
        let cw = max(16, Int((ew * scale).rounded()))
        let ch = max(16, Int((eh * scale).rounded()))
        return (cw, ch, Double(min(cw, ch)))
    }

    private static func strokeWeightCI(_ stroke: Stroke, extent: CGRect, includeFeatherGradient: Bool,
                                       maxLongSide: Int = 1024) -> CIImage? {
        let (cw, ch, shortSide) = strokeCanvasSize(for: extent, maxLongSide: maxLongSide)
        let cs = CGColorSpaceCreateDeviceGray()
        guard let cgctx = CGContext(data: nil, width: cw, height: ch, bitsPerComponent: 8,
                                    bytesPerRow: cw, space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        cgctx.setFillColor(gray: 0, alpha: 1)
        cgctx.fill(CGRect(x: 0, y: 0, width: cw, height: ch))

        let feather = min(max(stroke.feather, 0.01), 1)
        for (i, pt) in stroke.points.enumerated() {
            let p = stroke.pressures.indices.contains(i) ? min(max(stroke.pressures[i], 0.15), 1.0) : 1.0
            let rad = max(2, stroke.radius * shortSide * (stroke.pressures.isEmpty ? 1.0 : (0.4 + 0.6 * p)))
            let alpha = stroke.pressures.isEmpty ? 1.0 : (0.35 + 0.65 * p)
            let x = pt.x * Double(cw), y = pt.y * Double(ch)
            let center = CGPoint(x: x, y: y)
            if includeFeatherGradient {
                let gColors = [CGColor(gray: alpha, alpha: 1), CGColor(gray: 0, alpha: 1)] as CFArray
                if let grayGrad = CGGradient(colorsSpace: cs, colors: gColors, locations: [0, 1]) {
                    cgctx.saveGState()
                    cgctx.setBlendMode(.lighten)
                    cgctx.drawRadialGradient(grayGrad, startCenter: center, startRadius: rad * (1 - feather),
                                               endCenter: center, endRadius: rad, options: [.drawsBeforeStartLocation])
                    cgctx.restoreGState()
                }
            } else {
                cgctx.setFillColor(gray: alpha, alpha: 1)
                cgctx.addEllipse(in: CGRect(x: x - rad, y: y - rad, width: rad * 2, height: rad * 2))
                cgctx.fillPath()
            }
        }
        guard let cg = cgctx.makeImage() else { return nil }
        return CIImage(cgImage: cg).transformed(by:
            CGAffineTransform(translationX: extent.minX, y: extent.minY)
                .scaledBy(x: extent.width / CGFloat(cw), y: extent.height / CGFloat(ch)))
            .cropped(to: extent)
    }

    static func refinementImage(_ strokes: [Stroke], extent: CGRect, analyzed: CIImage? = nil,
                                interactiveDraft: Bool = false) -> CIImage? {
        let maxSide = interactiveDraft ? 512 : 1024
        let (cw, ch, shortSide) = strokeCanvasSize(for: extent, maxLongSide: maxSide)
        let hasAutoMask = analyzed != nil && strokes.contains { $0.autoMask && ($0.sampleRGB?.count ?? 0) >= 3 }
        if !hasAutoMask {
            // 按比例画布逐笔在灰度层以 .lighten 绘制径向羽化，避免同笔叠加变硬，再按真实预乘 Source-Over 合入目标层。
            let cs = CGColorSpaceCreateDeviceGray()
            var strokeGray = [UInt8](repeating: 0, count: cw * ch)
            var outRGBA = [UInt8](repeating: 0, count: cw * ch * 4)
            let ok = strokeGray.withUnsafeMutableBufferPointer { grayPtr -> Bool in
                guard let sCtx = CGContext(data: grayPtr.baseAddress, width: cw, height: ch, bitsPerComponent: 8,
                                           bytesPerRow: cw, space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
                    return false
                }
                for stroke in strokes where !stroke.points.isEmpty {
                    sCtx.setFillColor(gray: 0, alpha: 1)
                    sCtx.fill(CGRect(x: 0, y: 0, width: cw, height: ch))
                    let feather = min(max(stroke.feather, 0.01), 1)
                    for (i, pt) in stroke.points.enumerated() {
                        let p = stroke.pressures.indices.contains(i) ? min(max(stroke.pressures[i], 0.15), 1.0) : 1.0
                        let rad = max(2, stroke.radius * shortSide * (stroke.pressures.isEmpty ? 1.0 : (0.4 + 0.6 * p)))
                        let alpha = stroke.pressures.isEmpty ? 1.0 : (0.35 + 0.65 * p)
                        let center = CGPoint(x: pt.x * Double(cw), y: pt.y * Double(ch))
                        let gColors = [CGColor(gray: alpha, alpha: 1), CGColor(gray: 0, alpha: 1)] as CFArray
                        if let gradient = CGGradient(colorsSpace: cs, colors: gColors, locations: [0, 1]) {
                            sCtx.saveGState()
                            sCtx.setBlendMode(.lighten)
                            sCtx.drawRadialGradient(gradient, startCenter: center, startRadius: rad * (1 - feather),
                                                    endCenter: center, endRadius: rad, options: [.drawsBeforeStartLocation])
                            sCtx.restoreGState()
                        }
                    }
                    let erasing = stroke.erasing
                    outRGBA.withUnsafeMutableBufferPointer { dstPtr in
                        for idx in 0..<(cw * ch) {
                            let wByte = grayPtr[idx]
                            if wByte == 0 { continue }
                            let w = Float(wByte) / 255.0
                            let invW = 1.0 - w
                            let di = idx * 4
                            let oldC = Float(dstPtr[di]) / 255.0
                            let oldA = Float(dstPtr[di + 3]) / 255.0
                            let outA = w + oldA * invW
                            let outC = erasing ? (oldC * invW) : (w + oldC * invW)
                            let cByte = UInt8(min(max((outC * 255.0).rounded(), 0), 255))
                            let aByte = UInt8(min(max((outA * 255.0).rounded(), 0), 255))
                            dstPtr[di] = cByte; dstPtr[di + 1] = cByte; dstPtr[di + 2] = cByte; dstPtr[di + 3] = aByte
                        }
                    }
                }
                return true
            }
            guard ok else { return nil }
            let ci = CIImage(bitmapData: Data(outRGBA), bytesPerRow: cw * 4,
                             size: CGSize(width: cw, height: ch), format: .RGBA8, colorSpace: srgb)
            return ci.transformed(by:
                CGAffineTransform(translationX: extent.minX, y: extent.minY)
                    .scaledBy(x: extent.width / CGFloat(cw), y: extent.height / CGFloat(ch)))
                .cropped(to: extent)
        }

        // Auto Mask 路径（逐笔合成：透明背景，画过之处写白或黑并携带精确局部权重 alpha）
        var accum = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0)).cropped(to: extent)
        let refScale = max(0.15, max(extent.width, extent.height) / 2200.0)
        for stroke in strokes {
            guard var wImg = strokeWeightCI(stroke, extent: extent, includeFeatherGradient: true, maxLongSide: maxSide) else { continue }
            if stroke.autoMask, let src = analyzed, let rgb = stroke.sampleRGB, rgb.count >= 3 {
                let sim = colorSimilarityMask(sampleRGB: rgb, tolerance: stroke.autoMaskTolerance,
                                              appliedTo: src, extent: extent, refScale: refScale)
                wImg = wImg.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: sim])
                    .applyingFilter("CIColorClamp")
                    .cropped(to: extent)
            }
            let cVal: CGFloat = stroke.erasing ? 0 : 1
            // 用 wImg 亮度写入前景色的 alpha，从而保留之前未涂到区域的透明性
            let strokeLayer = wImg.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputAVector": CIVector(x: 1, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(x: cVal, y: cVal, z: cVal, w: 0)
            ]).cropped(to: extent)
            accum = strokeLayer.composited(over: accum).cropped(to: extent)
        }
        return accum
    }

    private static func brushImage(_ m: Mask, extent: CGRect, analyzed: CIImage? = nil,
                                   interactiveDraft: Bool = false) -> CIImage? {
        let maxSide = interactiveDraft ? 512 : 1024
        let (cw, ch, shortSide) = strokeCanvasSize(for: extent, maxLongSide: maxSide)
        let hasAutoMask = analyzed != nil && m.strokes.contains { $0.autoMask && ($0.sampleRGB?.count ?? 0) >= 3 }
        let hasPressure = m.strokes.contains { !$0.pressures.isEmpty }
        if !hasAutoMask && !hasPressure {
            let cs = CGColorSpaceCreateDeviceGray()
            guard let cgctx = CGContext(data: nil, width: cw, height: ch, bitsPerComponent: 8,
                                        bytesPerRow: cw, space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return nil }
            cgctx.setFillColor(gray: 0, alpha: 1)
            cgctx.fill(CGRect(x: 0, y: 0, width: cw, height: ch))
            for st in m.strokes {
                cgctx.setFillColor(gray: st.erasing ? 0 : 1, alpha: 1)
                let rad = max(2, st.radius * shortSide)
                for pt in st.points {
                    let x = pt.x * Double(cw), y = pt.y * Double(ch)
                    cgctx.addEllipse(in: CGRect(x: x - rad, y: y - rad, width: rad * 2, height: rad * 2))
                    cgctx.fillPath()
                }
            }
            guard let cg = cgctx.makeImage() else { return nil }
            var img = CIImage(cgImage: cg)
            if m.feather > 0 {
                let r = m.feather * 40.0 * (shortSide / 1024.0)
                if r > 0.2 {
                    img = img.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: NSNumber(value: r)])
                        .cropped(to: CGRect(x: 0, y: 0, width: cw, height: ch))
                }
            }
            let sx = extent.width / CGFloat(cw), sy = extent.height / CGFloat(ch)
            img = img.transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY).scaledBy(x: sx, y: sy))
            return img.cropped(to: extent.integral)
        }

        var accum = CIImage(color: .black).cropped(to: extent)
        let refScale = max(0.15, max(extent.width, extent.height) / 2200.0)
        for st in m.strokes {
            guard var wImg = strokeWeightCI(st, extent: extent, includeFeatherGradient: false, maxLongSide: maxSide) else { continue }
            if m.feather > 0 {
                let r = m.feather * 40.0 * Double(min(extent.width, extent.height)) / 1024.0
                if r > 0.2 {
                    wImg = wImg.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: NSNumber(value: r)])
                        .cropped(to: extent)
                }
            }
            if st.autoMask, let src = analyzed, let rgb = st.sampleRGB, rgb.count >= 3 {
                let sim = colorSimilarityMask(sampleRGB: rgb, tolerance: st.autoMaskTolerance,
                                              appliedTo: src, extent: extent, refScale: refScale)
                wImg = wImg.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: sim])
                    .applyingFilter("CIColorClamp")
                    .cropped(to: extent)
            }
            let targetColor = CIImage(color: st.erasing ? .black : .white).cropped(to: extent)
            accum = targetColor.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: accum,
                kCIInputMaskImageKey: wImg
            ]).cropped(to: extent)
        }
        return accum.cropped(to: extent.integral)
    }

    // MARK: - 多重曝光合成
    /// 把多帧合成一张。mode = .average 等权平均；.fusion 按曝光合适度加权；
    /// .denoise 对齐后平均 + 离群剔除（调用前应先走 alignFrames）。
    /// 走 CPU 分条融合：CI 的加法混合会把 1+1 截断成白，做不了加权求和，所以自己算。
    static func fuse(_ images: [CIImage], mode: MergeMode,
                     shouldCancel: (@Sendable () -> Bool)? = nil,
                     onProgress: (@Sendable (Double) -> Void)? = nil) -> CGImage? {
        guard images.count >= 2 else { return nil }
        if shouldCancel?() == true { return nil }
        let frames = normalizedCanvas(images)
        let base = frames[0].extent
        let w = Int(base.width.rounded()), h = Int(base.height.rounded())
        guard w > 1, h > 1 else { return nil }

        guard let out = CGContext(data: nil, width: w, height: h, bitsPerComponent: 16,
                                  bytesPerRow: w * 8, space: srgb,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                                      | CGBitmapInfo.byteOrder16Little.rawValue) else { return nil }

        var yOff = 0
        while yOff < h {
            if shouldCancel?() == true { return nil }
            let stripOK: Int? = autoreleasepool {
                // 降噪、中位与焦点堆叠需同时持有所有帧的同位置像素，按帧数收紧条带高度以控稳内存
                let stripLimit: Int
                switch mode {
                case .medianStack:
                    stripLimit = max(16, min(64, 2048 / max(1, frames.count)))
                case .focusStack:
                    stripLimit = max(32, min(128, 1024 / max(1, frames.count)))
                case .denoise:
                    stripLimit = 128
                default:
                    stripLimit = 512
                }
                let th = min(stripLimit, h - yOff)
                let rect = CGRect(x: base.minX, y: base.minY + CGFloat(yOff),
                                  width: base.width, height: CGFloat(th))
                let tile: CGImage?
                switch mode {
                case .denoise:
                    tile = denoiseTile(frames: frames, rect: rect, w: w, h: th, shouldCancel: shouldCancel)
                case .maxStack:
                    tile = maxTile(frames: frames, rect: rect, w: w, h: th, shouldCancel: shouldCancel)
                case .medianStack:
                    tile = medianTile(frames: frames, rect: rect, w: w, h: th, shouldCancel: shouldCancel)
                case .focusStack:
                    let pad = 24
                    let extY0 = max(0, yOff - pad)
                    let extY1 = min(h, yOff + th + pad)
                    let extH = extY1 - extY0
                    let extRect = CGRect(x: base.minX, y: base.minY + CGFloat(extY0),
                                         width: base.width, height: CGFloat(extH))
                    let cropRowTop = extY1 - (yOff + th)
                    tile = focusStackTile(frames: frames, extRect: extRect,
                                          w: w, extH: extH, cropRowTop: cropRowTop, outH: th,
                                          shouldCancel: shouldCancel)
                default:
                    tile = blendTile(frames: frames, rect: rect, w: w, h: th, mode: mode, shouldCancel: shouldCancel)
                }
                if shouldCancel?() == true { return nil }
                guard let tile else { return nil }
                out.draw(tile, in: CGRect(x: 0, y: yOff, width: w, height: th))
                return th
            }
            guard let th = stripOK else { return nil }
            yOff += th
            onProgress?(min(1.0, Double(yOff) / Double(h)))
        }
        return out.makeImage()
    }

    /// 可分离盒式模糊（只用于权重图，够用且 O(n)）
    static func boxBlur(_ a: inout [Float], w: Int, h: Int, radius: Int) {
        guard radius > 0, w > 1, h > 1 else { return }
        var tmp = [Float](repeating: 0, count: w * h)
        let n = Float(radius * 2 + 1)
        for y in 0..<h {
            let base = y * w
            var sum: Float = 0
            for x in -radius...radius { sum += a[base + min(max(x, 0), w - 1)] }
            for x in 0..<w {
                tmp[base + x] = sum / n
                sum += a[base + min(x + radius + 1, w - 1)] - a[base + max(x - radius, 0)]
            }
        }
        // Accumulate the vertical window in scanline order. Each column retains
        // the exact original sequence of Float operations, including edge clamping.
        var sums = [Float](repeating: 0, count: w)
        for y in -radius...radius {
            let row = min(max(y, 0), h - 1) * w
            for x in 0..<w { sums[x] += tmp[row + x] }
        }
        for y in 0..<h {
            let row = y * w
            let enter = min(y + radius + 1, h - 1) * w
            let leave = max(y - radius, 0) * w
            for x in 0..<w {
                a[row + x] = sums[x] / n
                sums[x] += tmp[enter + x] - tmp[leave + x]
            }
        }
    }

    /// 16 位 TIFF：合成结果先用 16 位存住，后续还能继续调
    static func write16(_ cg: CGImage, to url: URL, shouldCancel: (@Sendable () -> Bool)? = nil) throws {
        if shouldCancel?() == true { throw CancellationError() }
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.tiff.identifier as CFString, 1, nil) else {
            throw NSError(domain: "Phos", code: 21, userInfo: [NSLocalizedDescriptionKey: "无法创建输出文件"])
        }
        CGImageDestinationAddImage(dest, cg, nil)
        if shouldCancel?() == true { throw CancellationError() }
        if !CGImageDestinationFinalize(dest) {
            throw NSError(domain: "Phos", code: 22, userInfo: [NSLocalizedDescriptionKey: "写出失败"])
        }
    }

    /// 按输入首帧和合并模式生成不与任何输入帧、现有文件或残存旁档碰撞的唯一输出路径
    static func resolveUniqueMergeOutputURL(firstInputURL: URL, mode: MergeMode, inputURLs: [URL]) -> URL {
        let fm = FileManager.default
        let dir = firstInputURL.deletingLastPathComponent()
        let stem = firstInputURL.deletingPathExtension().lastPathComponent
        let suffix = mode.outputFileSuffix
        let inputPathSet = Set(inputURLs.map(PhotoFileKey.canonical))
        var siblingIdx = XMPSidecar.SiblingIndex()

        func isColliding(_ candidate: URL) -> Bool {
            let stdPath = PhotoFileKey.canonical(candidate)
            if inputPathSet.contains(stdPath) { return true }
            if fm.fileExists(atPath: candidate.path) { return true }

            let baseStem = candidate.deletingPathExtension()
            let potentialSidecars: [URL] = [
                candidate.appendingPathExtension("rawforge.json"),
                baseStem.appendingPathExtension("rawforge.json"),
                candidate.appendingPathExtension("phos.json"),
                baseStem.appendingPathExtension("phos.json"),
                candidate.appendingPathExtension("xmp"),
                baseStem.appendingPathExtension("xmp"),
                candidate.appendingPathExtension("XMP"),
                baseStem.appendingPathExtension("XMP")
            ]
            for sc in potentialSidecars {
                if fm.fileExists(atPath: sc.path) { return true }
            }
            if siblingIdx.hasSibling(candidate) { return true }
            return false
        }

        let initial = dir.appendingPathComponent("\(stem)\(suffix).tif")
        if !isColliding(initial) { return initial }
        for seq in 2...9999 {
            let next = dir.appendingPathComponent("\(stem)\(suffix)_\(seq).tif")
            if !isColliding(next) { return next }
        }
        return dir.appendingPathComponent("\(stem)\(suffix)_\(Int(Date().timeIntervalSince1970)).tif")
    }

    /// 原子写出 16 位合成 TIFF，写盘后排除碰撞并搬运，绝不覆写既有图库或旁档
    static func write16Atomic(_ cg: CGImage, firstInputURL: URL, mode: MergeMode, inputURLs: [URL],
                              shouldCancel: (@Sendable () -> Bool)? = nil) throws -> URL {
        if shouldCancel?() == true { throw CancellationError() }
        let fm = FileManager.default
        let dir = firstInputURL.deletingLastPathComponent()
        let tempURL = dir.appendingPathComponent(".phos-merge-\(UUID().uuidString).tmp.tif")
        defer { try? fm.removeItem(at: tempURL) }

        try write16(cg, to: tempURL, shouldCancel: shouldCancel)
        if shouldCancel?() == true { throw CancellationError() }

        var extraExcluded = inputURLs
        for _ in 0..<8 {
            let target = resolveUniqueMergeOutputURL(firstInputURL: firstInputURL, mode: mode, inputURLs: extraExcluded)
            do {
                try fm.moveItem(at: tempURL, to: target)
                return target
            } catch let err as NSError where err.domain == NSCocoaErrorDomain && err.code == NSFileWriteFileExistsError {
                extraExcluded.append(target)
                continue
            } catch let err as POSIXError where err.code == .EEXIST {
                extraExcluded.append(target)
                continue
            }
        }
        throw NSError(domain: "Phos", code: 23, userInfo: [NSLocalizedDescriptionKey: "无法分配不冲突的合成输出路径"])
    }

    // MARK: - AI 蒙版（系统 Vision，全本地、不联网）
    private static let aiCache = BoundedCache<String, CIImage>(capacity: 32, byteLimit: ImageCacheBudget.bytes(96)) {
        ImageCacheBudget.estimated($0, bytesPerPixel: 4)
    }
    private static let aiEpochLock = NSLock()
    private static var aiRecomputeEpochs: [UUID: UInt64] = [:]

    private static func aiEpoch(for id: UUID) -> UInt64 {
        aiEpochLock.lock(); defer { aiEpochLock.unlock() }
        return aiRecomputeEpochs[id] ?? 0
    }

    static func clearAICache() {
        aiCache.removeAll()
        MaskEngine.clearImageCache()
    }

    /// 手动刷新（换图、改参数后点「重算」时用）
    static func invalidateAIMask(id: UUID) {
        aiEpochLock.lock()
        aiRecomputeEpochs[id, default: 0] &+= 1
        aiEpochLock.unlock()
        aiCache.removeAll { $0.contains(id.uuidString) }
        MaskEngine.invalidateCache(for: id)
    }

    private static func scaleVisionMask(_ raw: CIImage, to extent: CGRect) -> CIImage {
        let me = raw.extent
        guard me.width > 1, me.height > 1 else {
            return CIImage(color: .black).cropped(to: extent)
        }
        // CVPixelBuffer 第 0 行 = 图顶，CIImage(cvPixelBuffer:) 出来就是正的 —— 不要做任何翻转
        let sx = extent.width / me.width
        let sy = extent.height / me.height
        return raw.transformed(by: CGAffineTransform(translationX: -me.minX, y: -me.minY))
            .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
            .transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
            .cropped(to: extent)
    }

    static func aiMask(for m: Mask, extent: CGRect, analyzed: CIImage,
                       photoCacheID: String? = nil,
                       deferColdVisionMasks: Bool = false,
                       shouldCancel: (@Sendable () -> Bool)? = nil) -> CIImage? {
        if shouldCancel?() == true { return nil }
        let ep = aiEpoch(for: m.id)
        let key: String? = photoCacheID.map { id in
            ep == 0 ? "\(m.kind.rawValue)|p|\(id)" : "\(m.kind.rawValue)|m|\(m.id.uuidString)|p|\(id)|e\(ep)"
        }
        if let key, let c = aiCache[key] {
            return scaleVisionMask(c, to: extent)
        }
        if deferColdVisionMasks { return nil }
        guard let raw = runVision(kind: m.kind, source: analyzed, shouldCancel: shouldCancel) else { return nil }
        if let key { aiCache[key] = raw }
        return scaleVisionMask(raw, to: extent)
    }

    private static func runVision(kind: MaskKind, source: CIImage,
                                  shouldCancel: (@Sendable () -> Bool)? = nil) -> CIImage? {
        if shouldCancel?() == true { return nil }
        let e = source.extent
        guard e.width > 4, e.height > 4 else { return nil }
        // 缩小到 1024 跑模型，回来再拉伸 —— 分割精度够用，速度快得多
        let side: CGFloat = 1024
        let s = min(1, side / max(e.width, e.height))
        let small = s < 1 ? source.transformed(by: CGAffineTransform(scaleX: s, y: s)) : source
        guard let cg = ctx.createCGImage(small, from: small.extent, format: .RGBA8, colorSpace: srgb) else { return nil }
        if shouldCancel?() == true { return nil }

        var pixelBuffer: CVPixelBuffer?
        switch kind {
        case .person:
            let req = VNGeneratePersonSegmentationRequest()
            req.qualityLevel = .accurate
            req.outputPixelFormat = kCVPixelFormatType_OneComponent8
            let handler = VNImageRequestHandler(cgImage: cg, options: [:])
            do { try handler.perform([req]) } catch { return nil }
            pixelBuffer = req.results?.first?.pixelBuffer
        case .foreground:
            // 优先使用已安装的 Core ML 精细前景抠图模型（IS-Net / BiRefNet-Lite）
            let canonical = CGRect(x: 0, y: 0, width: cg.width, height: cg.height)
            if let mlMask = CoreMLForegroundEngine.shared.predict(cg: cg, targetExtent: canonical) {
                return mlMask
            }
            // 未安装时回退系统 Vision 前景实例模型；若返回 0 实例再回退显著性热图兜底避免静默无效果
            let req = VNGenerateForegroundInstanceMaskRequest()
            let handler = VNImageRequestHandler(cgImage: cg, options: [:])
            if (try? handler.perform([req])) != nil,
               let obs = req.results?.first, !obs.allInstances.isEmpty,
               let pb = try? obs.generateMask(forInstances: obs.allInstances) {
                pixelBuffer = pb
            } else {
                let salReq = VNGenerateAttentionBasedSaliencyImageRequest()
                try? handler.perform([salReq])
                pixelBuffer = salReq.results?.first?.pixelBuffer
            }
        case .subject:
            let req = VNGenerateAttentionBasedSaliencyImageRequest()
            let handler = VNImageRequestHandler(cgImage: cg, options: [:])
            do { try handler.perform([req]) } catch { return nil }
            pixelBuffer = req.results?.first?.pixelBuffer
        default:
            return nil
        }
        guard let pb = pixelBuffer else { return nil }

        var mask = CIImage(cvPixelBuffer: pb)
        let me = mask.extent
        guard me.width > 1, me.height > 1 else { return nil }

        if kind == .subject {
            // 显著性热图偏软，拉一下对比让主体边界更明确
            mask = mask.applyingFilter("CIColorControls", parameters: [
                kCIInputContrastKey: NSNumber(value: 2.2),
                kCIInputBrightnessKey: NSNumber(value: -0.22)
            ])
        }
        if kind == .foreground {
            // 边缘精修 levels：轻提对比 = 边界略向外扩；软边来自 createScaledMask
            mask = mask.applyingFilter("CIColorControls", parameters: [
                kCIInputContrastKey: NSNumber(value: 1.25)
            ])
            mask = mask.applyingFilter("CIGammaAdjust", parameters: [
                "inputPower": NSNumber(value: 0.92)
            ])
        }
        return mask.cropped(to: me)
    }

    // MARK: - 镜头校正（透视 / 色差 / 紫边）与地平线

    // —— 透视 ——
    typealias Quad = (tl: CGPoint, tr: CGPoint, br: CGPoint, bl: CGPoint)

    static func applyPerspective(_ img: CIImage, _ quad: Quad) -> CIImage {
        let pts = [quad.tl, quad.tr, quad.br, quad.bl]
        guard pts.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return img }
        // 校验四边形为非退化、无自交且边不共线的凸四边形，避免 CIPerspectiveCorrection 产出畸形画布
        var signs: [Int] = []
        signs.reserveCapacity(4)
        for i in 0..<4 {
            let a = pts[i], b = pts[(i + 1) % 4], c = pts[(i + 2) % 4]
            let cross = Double(b.x - a.x) * Double(c.y - b.y) - Double(b.y - a.y) * Double(c.x - b.x)
            guard cross.isFinite, abs(cross) > 1.0 else { return img }
            signs.append(cross > 0 ? 1 : -1)
        }
        guard Set(signs).count == 1 else { return img }

        guard let f = CIFilter(name: "CIPerspectiveCorrection") else { return img }
        f.setValue(img, forKey: kCIInputImageKey)
        f.setValue(CIVector(cgPoint: quad.tl), forKey: "inputTopLeft")
        f.setValue(CIVector(cgPoint: quad.tr), forKey: "inputTopRight")
        f.setValue(CIVector(cgPoint: quad.bl), forKey: "inputBottomLeft")
        f.setValue(CIVector(cgPoint: quad.br), forKey: "inputBottomRight")
        guard let out = f.outputImage else { return img }
        let outE = out.extent
        let srcE = img.extent
        let maxSrcEdge = max(srcE.width, srcE.height, 1)
        let maxAllowedEdge = max(maxSrcEdge * 3.0, 12288)
        guard !outE.isNull, !outE.isEmpty, !outE.isInfinite,
              outE.minX.isFinite, outE.minY.isFinite, outE.width.isFinite, outE.height.isFinite,
              outE.width >= 2, outE.height >= 2,
              outE.width <= maxAllowedEdge, outE.height <= maxAllowedEdge else {
            return img
        }
        // 滤镜自己的 extent 就是矫正后的矩形（内容铺满），但它可能带非零原点——
        // 平移回原点即可。之前拿四边形外接框去 crop，两者对不上会缩在角落出黑边（实测踩过）
        return out.transformed(by: CGAffineTransform(
            translationX: -outE.minX, y: -outE.minY))
    }

    /// 手动透视：垂直 = 顶/底边反向缩放（治楼宇后仰），水平 = 左/右边反向缩放
    static func manualPerspectiveQuad(extent: CGRect, vertical: Double, horizontal: Double) -> Quad {
        let v = CGFloat(vertical / 100), hp = CGFloat(horizontal / 100)
        let cx = extent.midX, cy = extent.midY
        let hw = extent.width / 2, hh = extent.height / 2
        let tw = hw * (1 + v * 0.35), bw = hw * (1 - v * 0.35)
        let lh = hh * (1 + hp * 0.35), rh = hh * (1 - hp * 0.35)
        return (CGPoint(x: cx - tw, y: cy + hh),
                CGPoint(x: cx + tw, y: cy + hh),
                CGPoint(x: cx + bw, y: cy - rh),
                CGPoint(x: cx - bw, y: cy - lh))
    }


    /// 自动透视：Vision 矩形检测，取最大且最接近四边形的候选
    static func autoPerspectiveQuad(from source: CIImage) -> Quad? {
        let e = source.extent
        // 不跨照片复用 Vision 四边形，避免同尺寸图片串用检测结果。
        let side: CGFloat = 1024
        let sc = min(1, side / max(e.width, e.height))
        let small = sc < 1 ? source.transformed(by: CGAffineTransform(scaleX: sc, y: sc)) : source
        guard let cg = ctx.createCGImage(small, from: small.extent, format: .RGBA8, colorSpace: srgb) else { return nil }
        let req = VNDetectRectanglesRequest()
        req.minimumSize = 0.15
        req.minimumConfidence = 0.6
        req.maximumObservations = 1
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        do { try handler.perform([req]) } catch { return nil }
        guard let obs = req.results?.first else { return nil }
        // Vision 归一化坐标原点在左下，与 Core Image 一致，直接按比例映射即可
        func pt(_ n: CGPoint) -> CGPoint {
            CGPoint(x: e.minX + n.x * e.width, y: e.minY + n.y * e.height)
        }
        let quad = (pt(obs.topLeft), pt(obs.topRight), pt(obs.bottomRight), pt(obs.bottomLeft))
        // 结果只用于本次检测，不写入跨照片缓存。
        return quad
    }

    struct AutoStraightenResult: Equatable {
        let angle: Double
        let confidence: Double
        let source: String
    }

    /// 综合水平/竖直结构张量、共线直线连续性与 Vision 地平线检测的自动水平估算；
    /// 免疫树木/云层纹理与建筑物仰拍对称汇聚，仅在存在可靠水平或竖直参照时返回结果。
    static func autoStraightenResult(from source: CIImage) -> AutoStraightenResult? {
        let e = source.extent
        guard e.width >= 32, e.height >= 32 else { return nil }
        let side: CGFloat = 640
        let sc = min(1, side / max(e.width, e.height))
        var small = sc < 1 ? source.transformed(by: CGAffineTransform(scaleX: sc, y: sc)) : source
        small = small.transformed(by: CGAffineTransform(translationX: -small.extent.minX, y: -small.extent.minY))
        let W = Int(small.extent.width.rounded())
        let H = Int(small.extent.height.rounded())
        guard W >= 32, H >= 32,
              let cg = ctx.createCGImage(small, from: CGRect(x: 0, y: 0, width: W, height: H),
                                         format: .RGBA8, colorSpace: srgb) else { return nil }

        // 信号 A：Apple Vision 地平线先验（附带置信度）
        var visionAngle: Double?
        var visionConf: Double = 0
        let req = VNDetectHorizonRequest()
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        if (try? handler.perform([req])) != nil, let obs = req.results?.first {
            // Vision VNHorizonObservation.angle 已经是水平矫正所需的逆时针旋转弧度（与 Core Image 同向）
            let deg = Double(obs.angle) * 180.0 / .pi
            if deg.isFinite, abs(deg) <= 15.0 {
                visionAngle = deg
                visionConf = Double(obs.confidence)
            }
        }

        // 信号 B：NMS 细化边缘 + Radon 直线峰值提取 + 加权正交 PCA 精拟（顶部行 y = 0 向下递增）
        var rgba = [UInt8](repeating: 0, count: W * H * 4)
        guard let bitmapCtx = CGContext(
            data: &rgba, width: W, height: H,
            bitsPerComponent: 8, bytesPerRow: W * 4, space: srgb,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return visionAngle.flatMap { visionConf >= 0.48 ? AutoStraightenResult(angle: $0, confidence: visionConf, source: "地平线视觉检测") : nil }
        }
        bitmapCtx.draw(cg, in: CGRect(x: 0, y: 0, width: W, height: H))

        let n = W * H
        var bufA = [Float](repeating: 0, count: n)
        var bufB = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let k = i * 4
            bufA[i] = (0.299 * Float(rgba[k]) + 0.587 * Float(rgba[k + 1]) + 0.114 * Float(rgba[k + 2])) / 255.0
        }

        // 两次轻度 3-tap 高斯预平滑：同时压制高 ISO 噪点与锐利阶梯斜边的锯齿量化
        func blur3(_ src: [Float], dst: inout [Float]) {
            var tmp = [Float](repeating: 0, count: n)
            for y in 0..<H {
                let row = y * W
                tmp[row] = src[row]; tmp[row + W - 1] = src[row + W - 1]
                for x in 1..<(W - 1) {
                    tmp[row + x] = 0.25 * src[row + x - 1] + 0.5 * src[row + x] + 0.25 * src[row + x + 1]
                }
            }
            for x in 0..<W { dst[x] = tmp[x]; dst[(H - 1) * W + x] = tmp[(H - 1) * W + x] }
            for y in 1..<(H - 1) {
                let row = y * W
                for x in 0..<W {
                    dst[row + x] = 0.25 * tmp[row - W + x] + 0.5 * tmp[row + x] + 0.25 * tmp[row + W + x]
                }
            }
        }
        blur3(bufA, dst: &bufB)
        blur3(bufB, dst: &bufA)
        let smooth = bufA

        // 3×3 Scharr 各向同性梯度
        var gxMap = [Float](repeating: 0, count: n)
        var gyMap = [Float](repeating: 0, count: n)
        var magMap = [Float](repeating: 0, count: n)
        let margin = max(8, min(W, H) / 24)
        var mags: [Float] = []
        mags.reserveCapacity(n / 6)
        for y in 1..<(H - 1) {
            let r0 = (y - 1) * W, r1 = y * W, r2 = (y + 1) * W
            for x in 1..<(W - 1) {
                let a00 = smooth[r0 + x - 1], a01 = smooth[r0 + x], a02 = smooth[r0 + x + 1]
                let a10 = smooth[r1 + x - 1],                         a12 = smooth[r1 + x + 1]
                let a20 = smooth[r2 + x - 1], a21 = smooth[r2 + x], a22 = smooth[r2 + x + 1]
                let gx = (-3 * a00 + 3 * a02 - 10 * a10 + 10 * a12 - 3 * a20 + 3 * a22) / 32.0
                let gy = (-3 * a00 - 10 * a01 - 3 * a02 + 3 * a20 + 10 * a21 + 3 * a22) / 32.0
                let m = hypot(gx, gy)
                let idx = r1 + x
                gxMap[idx] = gx; gyMap[idx] = gy; magMap[idx] = m
                if y >= margin && y < H - margin && x >= margin && x < W - margin && m > 0.008 && ((x ^ y) & 1) == 0 {
                    mags.append(m)
                }
            }
        }
        guard mags.count >= 20 else {
            return visionAngle.flatMap { visionConf >= 0.48 ? AutoStraightenResult(angle: $0, confidence: visionConf, source: "地平线视觉检测") : nil }
        }
        mags.sort()
        let magP75 = mags[min(mags.count - 1, Int(Double(mags.count) * 0.75))]
        let magP95 = mags[min(mags.count - 1, Int(Double(mags.count) * 0.95))]
        let magThresh = max(Float(0.012), magP75 * 0.40)
        let magCap = max(Float(0.06), magP95)

        struct EdgePt {
            let u: Double
            let v: Double
            let w: Double
        }
        let cxImg = Double(W) * 0.5, cyImg = Double(H) * 0.5
        var hPts: [EdgePt] = []
        var vPts: [EdgePt] = []
        hPts.reserveCapacity(4096)
        vPts.reserveCapacity(4096)

        for y in margin..<(H - margin) {
            let row = y * W
            for x in margin..<(W - margin) {
                let idx = row + x
                let m = magMap[idx]
                guard m >= magThresh else { continue }
                let agx = abs(gxMap[idx]), agy = abs(gyMap[idx])
                let wt = Double(min(m, magCap))
                if agy >= agx {
                    // 近水平（±22° 内）非极大值抑制
                    guard agx <= agy * 0.40,
                          m >= magMap[(y - 1) * W + x], m >= magMap[(y + 1) * W + x] else { continue }
                    hPts.append(EdgePt(u: Double(x) - cxImg, v: Double(y) - cyImg, w: wt))
                } else {
                    // 近竖直（±22° 内）非极大值抑制
                    guard agy <= agx * 0.40,
                          m >= magMap[row + x - 1], m >= magMap[row + x + 1] else { continue }
                    vPts.append(EdgePt(u: Double(x) - cxImg, v: Double(y) - cyImg, w: wt))
                }
            }
        }

        // 若图像纹理极大，保留权重最高的点以控制耗时 < 4ms
        func capPoints(_ pts: inout [EdgePt], maxCount: Int = 5000) {
            guard pts.count > maxCount else { return }
            pts.sort { $0.w > $1.w }
            pts.removeSubrange(maxCount..<pts.count)
        }
        capPoints(&hPts)
        capPoints(&vPts)

        struct LineFeature {
            let angle: Double
            let length: Double
            let score: Double
            let centerCoord: Double   // 水平线取 v_mean，竖直线取 u_mean
        }

        let maxDeg = 15.0
        let rhoMax = Int(ceil(hypot(cxImg, cyImg))) + 4
        let rhoBins = rhoMax * 2 + 1
        let minSupportLen = max(36.0, Double(min(W, H)) * 0.14)

        func extractLines(from points: [EdgePt], horizontal: Bool) -> [LineFeature] {
            guard points.count >= 24 else { return [] }
            var active = [Bool](repeating: true, count: points.count)
            var found: [LineFeature] = []
            var rhoAccum = [Double](repeating: 0, count: rhoBins)

            for _ in 0..<8 {
                var bestScore = 0.0
                var bestAngle = 0.0
                var bestRho = 0.0

                // 粗扫 -15°...+15° 步长 0.5°
                for step in 0...60 {
                    let deg = -maxDeg + Double(step) * 0.5
                    let rad = deg * .pi / 180.0
                    let c = cos(rad), s = sin(rad)
                    rhoAccum.withUnsafeMutableBufferPointer { buf in
                        buf.initialize(repeating: 0)
                    }
                    for i in 0..<points.count where active[i] {
                        let p = points[i]
                        let rho = horizontal ? (p.v * c - p.u * s) : (p.u * c + p.v * s)
                        let rIdx = Int(rho.rounded()) + rhoMax
                        if rIdx >= 1 && rIdx < rhoBins - 1 {
                            rhoAccum[rIdx - 1] += p.w * 0.45
                            rhoAccum[rIdx]     += p.w
                            rhoAccum[rIdx + 1] += p.w * 0.45
                        }
                    }
                    for rIdx in 1..<(rhoBins - 1) {
                        if rhoAccum[rIdx] > bestScore {
                            bestScore = rhoAccum[rIdx]
                            bestAngle = deg
                            bestRho = Double(rIdx - rhoMax)
                        }
                    }
                }

                guard bestScore > 1.2 else { break }

                // 细扫 ±0.8° 步长 0.1° 并允许 ρ 在 ±2.5px 浮动
                var fineScore = 0.0
                var fineAngle = bestAngle
                var fineRho = bestRho
                let centerRhoIdx = Int(bestRho.rounded()) + rhoMax
                let loR = max(1, centerRhoIdx - 3), hiR = min(rhoBins - 2, centerRhoIdx + 3)
                for step in -8...8 {
                    let deg = bestAngle + Double(step) * 0.1
                    guard abs(deg) <= maxDeg else { continue }
                    let rad = deg * .pi / 180.0
                    let c = cos(rad), s = sin(rad)
                    for r in loR...hiR { rhoAccum[r] = 0 }
                    for i in 0..<points.count where active[i] {
                        let p = points[i]
                        let rho = horizontal ? (p.v * c - p.u * s) : (p.u * c + p.v * s)
                        let rIdx = Int(rho.rounded()) + rhoMax
                        if rIdx >= loR && rIdx <= hiR {
                            let d = abs(rho - Double(rIdx - rhoMax))
                            if d <= 1.2 {
                                rhoAccum[rIdx] += p.w * (1.2 - d)
                            }
                        }
                    }
                    for r in loR...hiR where rhoAccum[r] > fineScore {
                        fineScore = rhoAccum[r]
                        fineAngle = deg
                        fineRho = Double(r - rhoMax)
                    }
                }

                // 收集内点并验证连续线段支撑长度（过滤随机共线散点）
                let rad = fineAngle * .pi / 180.0
                let c = cos(rad), s = sin(rad)
                var inliers: [(idx: Int, t: Double, pt: EdgePt)] = []
                for i in 0..<points.count where active[i] {
                    let p = points[i]
                    let rho = horizontal ? (p.v * c - p.u * s) : (p.u * c + p.v * s)
                    let dist = abs(rho - fineRho)
                    if dist <= 1.8 {
                        let t = horizontal ? (p.u * c + p.v * s) : (p.v * c - p.u * s)
                        inliers.append((i, t, p))
                    }
                }

                // 剥离当前峰值附近像素避免重复命中
                for i in 0..<points.count where active[i] {
                    let p = points[i]
                    let rho = horizontal ? (p.v * c - p.u * s) : (p.u * c + p.v * s)
                    if abs(rho - fineRho) <= 3.0 { active[i] = false }
                }

                guard inliers.count >= 16 else { continue }
                inliers.sort { $0.t < $1.t }

                // 按间隙 ≤ 5px 分组，筛选出真正连续的直线段
                var denseInliers: [(t: Double, pt: EdgePt)] = []
                var segStart = 0
                var maxRunLen = 0.0
                var totalDenseLen = 0.0
                for j in 1...inliers.count {
                    let breakSeg = (j == inliers.count) || (inliers[j].t - inliers[j - 1].t > 5.0)
                    if breakSeg {
                        let len = inliers[j - 1].t - inliers[segStart].t
                        let count = j - segStart
                        if len >= 18.0, count >= 12 {
                            maxRunLen = max(maxRunLen, len)
                            totalDenseLen += len
                            for k in segStart..<j { denseInliers.append((inliers[k].t, inliers[k].pt)) }
                        }
                        segStart = j
                    }
                }

                guard maxRunLen >= minSupportLen, denseInliers.count >= 16 else { continue }

                // 加权正交最小二乘（2×2 协方差主特征向量），实现 0.02° 亚像素精度
                var sumW = 0.0, muU = 0.0, muV = 0.0
                for item in denseInliers {
                    sumW += item.pt.w
                    muU += item.pt.w * item.pt.u
                    muV += item.pt.w * item.pt.v
                }
                muU /= max(sumW, 1e-9); muV /= max(sumW, 1e-9)
                var suu = 0.0, suv = 0.0, svv = 0.0
                for item in denseInliers {
                    let du = item.pt.u - muU, dv = item.pt.v - muV, w = item.pt.w
                    suu += w * du * du; suv += w * du * dv; svv += w * dv * dv
                }
                let dirAngle = 0.5 * atan2(2 * suv, suu - svv) // [-π/2, +π/2]
                var vx = cos(dirAngle), vy = sin(dirAngle)
                let preciseAngle: Double
                if horizontal {
                    if vx < 0 { vx = -vx; vy = -vy }
                    preciseAngle = atan2(vy, vx) * 180.0 / .pi
                } else {
                    if vy < 0 { vx = -vx; vy = -vy }
                    preciseAngle = atan2(-vx, vy) * 180.0 / .pi
                }
                guard preciseAngle.isFinite, abs(preciseAngle) <= maxDeg else { continue }
                let wSum = denseInliers.reduce(0.0) { $0 + $1.pt.w }
                found.append(LineFeature(
                    angle: preciseAngle,
                    length: totalDenseLen,
                    score: totalDenseLen * min(2.0, wSum / max(1.0, Double(denseInliers.count))),
                    centerCoord: horizontal ? muV : muU
                ))
            }
            return found
        }

        let hLines = extractLines(from: hPts, horizontal: true)
        let vLines = extractLines(from: vPts, horizontal: false)

        func consensusAngle(_ lines: [LineFeature]) -> (angle: Double, totalLen: Double, conc: Double)? {
            guard !lines.isEmpty else { return nil }
            let allLen = lines.reduce(0.0) { $0 + $1.length }
            // 寻找能量最高的 ±1.6° 簇
            var bestCluster: [LineFeature] = []
            var bestClusterScore = 0.0
            for anchor in lines {
                let cluster = lines.filter { abs($0.angle - anchor.angle) <= 1.6 }
                let score = cluster.reduce(0.0) { $0 + $1.score }
                if score > bestClusterScore {
                    bestClusterScore = score
                    bestCluster = cluster
                }
            }
            let cLen = bestCluster.reduce(0.0) { $0 + $1.length }
            let wSum = bestCluster.reduce(0.0) { $0 + $1.score }
            let angle = bestCluster.reduce(0.0) { $0 + $1.angle * $1.score } / max(wSum, 1e-9)
            return (angle, cLen, cLen / max(allLen, 1e-9))
        }

        let hRes = consensusAngle(hLines)
        // 对称仰拍透视检查：分别统计画幅左侧与右侧竖直线
        let vLeft = consensusAngle(vLines.filter { $0.centerCoord < -Double(W) * 0.03 })
        let vRight = consensusAngle(vLines.filter { $0.centerCoord > Double(W) * 0.03 })
        let vAll = consensusAngle(vLines)

        var vRes: (angle: Double, conf: Double)? = nil
        if let vl = vLeft, let vr = vRight, vl.totalLen >= minSupportLen, vr.totalLen >= minSupportLen {
            if abs(vl.angle - vr.angle) <= 2.6 {
                let ang = (vl.angle * vl.totalLen + vr.angle * vr.totalLen) / max(vl.totalLen + vr.totalLen, 1e-9)
                let conf = min(0.95, 0.45 + 0.5 * (vl.totalLen + vr.totalLen) / Double(H))
                vRes = (ang, conf)
            } else if vl.angle * vr.angle < 0, abs(vl.angle - vr.angle) > 3.0 {
                // 仰拍/俯拍对称透视收敛：以左右对称中线倾角作为真实横滚角
                let mid = 0.5 * (vl.angle + vr.angle)
                let conf = min(0.85, 0.38 + 0.4 * min(vl.totalLen, vr.totalLen) / Double(H))
                vRes = (mid, conf)
            }
        } else if let va = vAll, va.conc >= 0.55 {
            let conf = min(0.75, 0.30 + 0.4 * va.totalLen / Double(H))
            vRes = (va.angle, conf)
        }

        let hStrong: (angle: Double, conf: Double)? = hRes.map {
            let lenRatio = min(1.0, $0.totalLen / Double(W))
            return ($0.angle, min(0.96, 0.22 + 0.62 * min(1.0, lenRatio * 1.15) * $0.conc + 0.16 * $0.conc))
        }

        var chosen: AutoStraightenResult? = nil
        if let h = hStrong, let v = vRes, abs(h.angle - v.angle) <= 1.8 {
            let angle = (h.angle * h.conf + v.angle * v.conf) / (h.conf + v.conf)
            chosen = AutoStraightenResult(angle: angle, confidence: min(0.99, max(h.conf, v.conf) + 0.1), source: "水平与竖直结构线")
        } else if let h = hStrong, h.conf >= 0.56 {
            if let vis = visionAngle, visionConf >= 0.70, abs(h.angle - vis) <= 1.8 {
                chosen = AutoStraightenResult(angle: 0.65 * h.angle + 0.35 * vis, confidence: max(h.conf, visionConf), source: "地平线与水平结构")
            } else {
                chosen = AutoStraightenResult(angle: h.angle, confidence: h.conf, source: "水平参考线")
            }
        } else if let vis = visionAngle, visionConf >= 0.65 {
            if let v = vRes, abs(v.angle - vis) <= 1.8 {
                chosen = AutoStraightenResult(angle: 0.55 * vis + 0.45 * v.angle, confidence: max(visionConf, v.conf), source: "地平线与竖直结构")
            } else {
                chosen = AutoStraightenResult(angle: vis, confidence: visionConf, source: "地平线视觉检测")
            }
        } else if let v = vRes, v.conf >= 0.42 {
            chosen = AutoStraightenResult(angle: v.angle, confidence: v.conf, source: "竖直建筑线")
        } else if let h = hStrong, h.conf >= 0.38 {
            chosen = AutoStraightenResult(angle: h.angle, confidence: h.conf, source: "水平参考线")
        } else if let vis = visionAngle, visionConf >= 0.48 {
            chosen = AutoStraightenResult(angle: vis, confidence: visionConf, source: "地平线视觉检测")
        }

        guard let finalRes = chosen, finalRes.angle.isFinite, abs(finalRes.angle) <= 15.0 else { return nil }
        return finalRes
    }

    /// 地平线自动校直：返回建议的「矫正」角度（度）。检测不到返回 nil。
    static func autoStraightenAngle(from source: CIImage) -> Double? {
        autoStraightenResult(from: source)?.angle
    }

    /// 计算水平矫正前（已应用镜头/旋转/翻转/透视）的画布尺寸，耗时 O(1)。
    static func preStraightenSize(_ source: CIImage, _ p: EditParams, allowBlockingPerspectiveSolve: Bool = true) -> CGSize {
        let resolvedAuto: ResolvedPerspective? = if p.perspectiveAuto {
            allowBlockingPerspectiveSolve ? resolvedPerspective(source, p) : cachedResolvedPerspective(source, p)
        } else {
            nil
        }
        var preP = p
        if p.perspectiveAuto && resolvedAuto == nil {
            preP.perspectiveAuto = false
        }
        return geometryBeforeStraighten(source, preP, resolvedAuto: resolvedAuto).extent.size
    }

    /// 旋转后画幅内最大内接轴对齐矩形（支持可选锁定宽高比 rw/rh），返回归一化裁剪参数。
    static func inscribedCrop(imageSize: CGSize, angleDeg: Double, aspectRatio: Double? = nil)
        -> (x: Double, y: Double, w: Double, h: Double) {
        let w0 = max(1.0, Double(imageSize.width)), h0 = max(1.0, Double(imageSize.height))
        let rad = abs(angleDeg) * .pi / 180.0
        let sinA = sin(rad), cosA = cos(rad)
        let cw = w0 * cosA + h0 * sinA
        let ch = w0 * sinA + h0 * cosA
        if abs(angleDeg) < 0.005 {
            guard let r = aspectRatio, r > 0.01 else { return (0, 0, 1, 1) }
            var rw = w0, rh = rw / r
            if rh > h0 { rh = h0; rw = rh * r }
            return ((w0 - rw) / (2 * w0), (h0 - rh) / (2 * h0), rw / w0, rh / h0)
        }
        var rw: Double, rh: Double
        if let r = aspectRatio, r > 0.01 {
            rh = min(w0 / max(r * cosA + sinA, 1e-6), h0 / max(r * sinA + cosA, 1e-6))
            rw = r * rh
        } else {
            let longSide = max(w0, h0), shortSide = min(w0, h0)
            if shortSide <= 2 * sinA * cosA * longSide {
                let half = shortSide / 2
                rw = w0 >= h0 ? half / sinA : half / cosA
                rh = w0 >= h0 ? half / cosA : half / sinA
            } else {
                let cos2a = max(cosA * cosA - sinA * sinA, 1e-6)
                rw = (w0 * cosA - h0 * sinA) / cos2a
                rh = (h0 * cosA - w0 * sinA) / cos2a
            }
        }
        rw = min(max(rw, 1), cw); rh = min(max(rh, 1), ch)
        return ((cw - rw) / (2 * cw), (ch - rh) / (2 * ch), rw / cw, rh / ch)
    }

    /// 旋转后画幅内最大内接轴对齐矩形（经典解），返回归一化裁剪参数
    static func inscribedCrop(canvasW: CGFloat, canvasH: CGFloat, angleDeg: Double)
        -> (x: Double, y: Double, w: Double, h: Double) {
        let theta = abs(angleDeg) * .pi / 180
        let sinA = abs(sin(theta)), cosA = abs(cos(theta))
        if sinA < 1e-10 { return (0, 0, 1, 1) }
        var w0 = (canvasW * cosA - canvasH * sinA) / max(cosA * cosA - sinA * sinA, 1e-4)
        var h0 = (canvasH * cosA - canvasW * sinA) / max(cosA * cosA - sinA * sinA, 1e-4)
        w0 = max(1, w0); h0 = max(1, h0)
        return inscribedCrop(imageSize: CGSize(width: w0, height: h0), angleDeg: angleDeg)
    }

    /// 判断当前裁剪是否为未裁整幅或与旧角度对应的最大内接裁切（用于滑杆旋转时无缝自动防黑角/回弹）
    static func isAutoTrimCrop(_ p: EditParams, imageSize: CGSize, oldAngle: Double, lockedAspect: Double? = nil) -> Bool {
        if abs(oldAngle) < 0.01 {
            if p.cropX <= 0.008 && p.cropY <= 0.008 && p.cropW >= 0.985 && p.cropH >= 0.985 { return true }
        }
        let expected = inscribedCrop(imageSize: imageSize, angleDeg: oldAngle, aspectRatio: lockedAspect)
        let tol = 0.012
        return abs(p.cropX - expected.x) <= tol && abs(p.cropY - expected.y) <= tol &&
               abs(p.cropW - expected.w) <= tol && abs(p.cropH - expected.h) <= tol
    }

    /// 将任意裁剪框约束在旋转后原图有效像素范围内，杜绝露出黑角。
    static func constrainCropRect(
        x: Double, y: Double, w: Double, h: Double,
        imageSize: CGSize, angleDeg: Double,
        lockedAspect: Double? = nil, isMoving: Bool = false
    ) -> (x: Double, y: Double, w: Double, h: Double) {
        var nx = min(max(x, 0), 1), ny = min(max(y, 0), 1)
        var nw = min(max(w, 0.03), 1), nh = min(max(h, 0.03), 1)
        if abs(angleDeg) < 0.01 {
            if isMoving {
                nx = min(max(nx, 0), 1 - nw); ny = min(max(ny, 0), 1 - nh)
            } else {
                if nx + nw > 1 { nw = 1 - nx }
                if ny + nh > 1 { nh = 1 - ny }
            }
            return (nx, ny, nw, nh)
        }
        let w0 = max(1.0, Double(imageSize.width)), h0 = max(1.0, Double(imageSize.height))
        let a = angleDeg * .pi / 180.0
        let cosA = cos(a), sinA = sin(a), absCos = abs(cosA), absSin = abs(sinA)
        let cw = w0 * absCos + h0 * absSin, ch = w0 * absSin + h0 * absCos

        var rw = nw * cw, rh = nh * ch
        var cx = (nx + nw * 0.5 - 0.5) * cw
        var cy = (ny + nh * 0.5 - 0.5) * ch

        // 先按最大可行尺寸等比缩紧宽高
        let spanX = rw * 0.5 * absCos + rh * 0.5 * absSin
        let spanY = rw * 0.5 * absSin + rh * 0.5 * absCos
        if spanX > w0 * 0.5 || spanY > h0 * 0.5 {
            let s = min((w0 * 0.5) / max(spanX, 1e-6), (h0 * 0.5) / max(spanY, 1e-6))
            rw *= s; rh *= s
        }

        // 在原图坐标系内夹紧中心点 (oxc, oyc) 使四角严格落在 [-w0/2, w0/2] × [-h0/2, h0/2]
        let maxOX = max(0.0, w0 * 0.5 - (rw * 0.5 * absCos + rh * 0.5 * absSin))
        let maxOY = max(0.0, h0 * 0.5 - (rw * 0.5 * absSin + rh * 0.5 * absCos))
        let oxc = min(max(cx * cosA + cy * sinA, -maxOX), maxOX)
        let oyc = min(max(-cx * sinA + cy * cosA, -maxOY), maxOY)
        cx = oxc * cosA - oyc * sinA
        cy = oxc * sinA + oyc * cosA

        if let r = lockedAspect, r > 0.01 {
            rh = rw / r
        }
        let outW = min(max(rw / cw, 0.02), 1.0)
        let outH = min(max(rh / ch, 0.02), 1.0)
        let outX = min(max(0.5 + cx / cw - outW * 0.5, 0.0), 1.0 - outW)
        let outY = min(max(0.5 + cy / ch - outH * 0.5, 0.0), 1.0 - outH)
        return (outX, outY, outW, outH)
    }

    // —— 横向色差：R/B 通道绕中心反向微缩放后重组 ——
    // 重组用运行时 CIColorKernel：CIPlusCompositing 在 macOS 26 上返回空图、
    // 加法/最大值混合会被 alpha 语义吞通道（都实测踩过），kernel 是唯一干净的路子
    static func correctLateralCA(_ img: CIImage, amount: Double) -> CIImage {
        let e = img.extent
        let a = CGFloat(amount / 100)
        // kernel 在函数内创建（实测放 static let 里首次调用会丢 G/B 通道，原因不明）
        guard let k = CIColorKernel(source: "kernel vec4 caMerge(__sample r, __sample g, __sample b) { return vec4(r.r, g.g, b.b, 1.0); }") else {
            return img
        }
        let z = CIVector(x: 0, y: 0, z: 0, w: 0)
        let a1 = CIVector(x: 0, y: 0, z: 0, w: 1)
        func channelOnly(_ rv: CIVector, _ gv: CIVector, _ bv: CIVector, scale: CGFloat) -> CIImage {
            var one = img.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": rv, "inputGVector": gv, "inputBVector": bv, "inputAVector": a1
            ])
            if abs(scale - 1) > 1e-6 {
                let t = CGAffineTransform(translationX: e.midX, y: e.midY)
                    .scaledBy(x: scale, y: scale)
                    .translatedBy(x: -e.midX, y: -e.midY)
                one = one.transformed(by: t).cropped(to: e)
            }
            return one
        }
        let rImg = channelOnly(CIVector(x: 1, y: 0, z: 0, w: 0), z, z, scale: 1 + a * 0.0012)
        let gImg = channelOnly(z, CIVector(x: 0, y: 1, z: 0, w: 0), z, scale: 1)
        let bImg = channelOnly(z, z, CIVector(x: 0, y: 0, z: 1, w: 0), scale: 1 - a * 0.0012)
        guard let merged = k.apply(extent: e, arguments: [rImg, gImg, bImg]) else {
            return img
        }
        return merged.cropped(to: e)
    }

    // —— 紫边抑制：高亮度 且 蓝分量显著高于 R/G 均值 → 向灰度收敛 ——
    private static let purpleCubeCache = BoundedCache<Int, Data>(capacity: 16)
    static func defringePurple(_ img: CIImage, strength: Double) -> CIImage {
        let key = Int(strength.rounded())
        let data: Data
        if let d = purpleCubeCache[key] { data = d } else { data = buildPurpleCube(strength: key); purpleCubeCache[key] = data }
        guard let f = CIFilter(name: "CIColorCube") else { return img }
        f.setValue(RangeCube.dim, forKey: "inputCubeDimension")
        f.setValue(data, forKey: "inputCubeData")
        f.setValue(img, forKey: kCIInputImageKey)
        guard let o = f.outputImage else { return img }
        return o.cropped(to: img.extent)
    }

    private static func buildPurpleCube(strength: Int) -> Data {
        let D = RangeCube.dim, last = D - 1
        func toPerc(_ v: Double) -> Double { v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055 }
        func toLin(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let k = Double(strength) / 100 * 0.85
        var out = [Float](repeating: 0, count: D * D * D * 4)
        for bi in 0..<D {
            for gi in 0..<D {
                for ri in 0..<D {
                    let r = toPerc(Double(ri) / Double(last))
                    let g = toPerc(Double(gi) / Double(last))
                    let b = toPerc(Double(bi) / Double(last))
                    let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
                    let bl = b - (r + g) / 2
                    // 高亮度 AND 高蓝偏 → 紫边特征
                    let w1 = min(max((y - 0.55) / 0.1, 0), 1)
                    let w2 = min(max((bl - 0.05) / 0.08, 0), 1)
                    let w = w1 * w2 * k
                    let gr = min(max(y, 0), 1)
                    let o = (bi * D * D + gi * D + ri) * 4
                    out[o] = Float(toLin(r + (gr - r) * w))
                    out[o + 1] = Float(toLin(g + (gr - g) * w))
                    out[o + 2] = Float(toLin(b + (gr - b) * w))
                    out[o + 3] = 1
                }
            }
        }
        return out.withUnsafeBytes { Data($0) }
    }

    // —— Halation 光晕 ——
    private static let highlightCubeCache = BoundedCache<Int, Data>(capacity: 16)
    static func addHalation(_ img: CIImage, amount: Double, threshold: Double, radiusFactor: Double) -> CIImage {
        let e = img.extent
        let tKey = Int(threshold.rounded())
        let data: Data
        if let d = highlightCubeCache[tKey] { data = d } else { data = buildHighlightCube(threshold: tKey); highlightCubeCache[tKey] = data }
        // 1) 高光提取（亮度超过阈值的软掩膜）
        guard let hf = CIFilter(name: "CIColorCube") else { return img }
        hf.setValue(RangeCube.dim, forKey: "inputCubeDimension")
        hf.setValue(data, forKey: "inputCubeData")
        hf.setValue(img, forKey: kCIInputImageKey)
        guard var glow = hf.outputImage else { return img }
        // 2) 大半径模糊（半径按长边百分比；大图下先降至 ≤1536px 长边模糊再平滑放大，显著减少 GPU 采样开销）
        let longEdge = max(e.width, e.height)
        let radius = longEdge * (0.005 + radiusFactor * 0.015)
        if longEdge > 1536, e.width > 0, e.height > 0 {
            let ds = 1536.0 / longEdge
            let smallW = max(1, (e.width * ds).rounded())
            let smallH = max(1, (e.height * ds).rounded())
            let smallRect = CGRect(x: 0, y: 0, width: smallW, height: smallH)
            let zeroed = (e.minX != 0 || e.minY != 0)
                ? glow.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
                : glow
            let blurredSmall = zeroed
                .transformed(by: CGAffineTransform(scaleX: smallW / e.width, y: smallH / e.height))
                .cropped(to: smallRect)
                .clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [
                    kCIInputRadiusKey: NSNumber(value: radius * ds)
                ])
                .cropped(to: smallRect)
            let upScaled = blurredSmall
                .clampedToExtent()
                .transformed(by: CGAffineTransform(scaleX: e.width / smallW, y: e.height / smallH))
            glow = ((e.minX != 0 || e.minY != 0)
                ? upScaled.transformed(by: CGAffineTransform(translationX: e.minX, y: e.minY))
                : upScaled).cropped(to: e)
        } else {
            glow = glow.applyingFilter("CIGaussianBlur", parameters: [
                kCIInputRadiusKey: NSNumber(value: radius)
            ]).cropped(to: e)
        }
        // 3) 暖色染色（真实胶片的 Halation 集中在红通道）
        glow = glow.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 1.0, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: 0.38, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 0.16, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)
        ])
        // 4) 强度：把辉光 RGB 乘上 amount 后屏幕混合（乘 0 即无效果）
        let k = CGFloat(min(max(amount / 100, 0), 1))
        glow = glow.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: k, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: k, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: k, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)
        ])
        return glow.applyingFilter("CIScreenBlendMode", parameters: [
            kCIInputBackgroundImageKey: img
        ]).cropped(to: e)
    }

    private static func buildHighlightCube(threshold: Int) -> Data {
        let D = RangeCube.dim, last = D - 1
        let t = 0.3 + Double(threshold) / 100 * 0.65   // 滑块 0-100 → 亮度阈值 0.30~0.95
        var out = [Float](repeating: 0, count: D * D * D * 4)
        for bi in 0..<D {
            for gi in 0..<D {
                for ri in 0..<D {
                    let r = Double(ri) / Double(last)
                    let g = Double(gi) / Double(last)
                    let b = Double(bi) / Double(last)
                    let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
                    let w = min(max((y - t) / 0.08 + 0.5, 0), 1)   // 阈值处 ±0.08 软过渡
                    let o = (bi * D * D + gi * D + ri) * 4
                    out[o] = Float(w); out[o + 1] = Float(w); out[o + 2] = Float(w); out[o + 3] = 1
                }
            }
        }
        return out.withUnsafeBytes { Data($0) }
    }

    // MARK: - 直方图
    static func histogram(_ img: CIImage, bins: Int = 256) -> (r: [Int], g: [Int], b: [Int], l: [Int]) {
        histogramInternal(img, bins: bins, maxSide: 400)
    }

    /// 交互拖动专用直方图：直接读取已在 GPU 上的图像缩至 200px 采样，避免额外的 CGImage 上传。
    static func fastInteractiveHistogram(_ gpuImage: CIImage, bins: Int = 256) -> (r: [Int], g: [Int], b: [Int], l: [Int]) {
        histogramInternal(gpuImage, bins: bins, maxSide: 200)
    }

    private static func histogramInternal(_ img: CIImage, bins: Int, maxSide: CGFloat) -> (r: [Int], g: [Int], b: [Int], l: [Int]) {
        let e = img.extent
        let scale = min(1, maxSide / max(e.width, e.height))
        let small = img.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let w = Int(small.extent.width), h = Int(small.extent.height)
        guard w > 0, h > 0 else { return ([], [], [], []) }
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        ctx.render(small, toBitmap: &buf, rowBytes: w * 4, bounds: small.extent, format: .RGBA8, colorSpace: srgb)
        var r = [Int](repeating: 0, count: bins)
        var g = [Int](repeating: 0, count: bins)
        var b = [Int](repeating: 0, count: bins)
        var l = [Int](repeating: 0, count: bins)
        let pixelCount = w * h
        buf.withUnsafeBufferPointer { (ptr: UnsafeBufferPointer<UInt8>) -> Void in
            guard let base = ptr.baseAddress else { return }
            if bins == 256 {
                for i in 0..<pixelCount {
                    let o = i * 4
                    let rv = Int(base[o])
                    let gv = Int(base[o + 1])
                    let bv = Int(base[o + 2])
                    let rPart: Double = 0.299 * Double(rv)
                    let gPart: Double = 0.587 * Double(gv)
                    let bPart: Double = 0.114 * Double(bv)
                    let li = min(255, Int(rPart + gPart + bPart))
                    r[rv] += 1
                    g[gv] += 1
                    b[bv] += 1
                    l[li] += 1
                }
            } else {
                let maxBin = bins - 1
                let scaleBin: Double = Double(maxBin) / 255.0
                for i in 0..<pixelCount {
                    let o = i * 4
                    let rD = Double(base[o])
                    let gD = Double(base[o + 1])
                    let bD = Double(base[o + 2])
                    let rPart: Double = 0.299 * rD
                    let gPart: Double = 0.587 * gD
                    let bPart: Double = 0.114 * bD
                    let li = Int(rPart + gPart + bPart)
                    r[min(maxBin, Int(rD * scaleBin))] += 1
                    g[min(maxBin, Int(gD * scaleBin))] += 1
                    b[min(maxBin, Int(bD * scaleBin))] += 1
                    l[min(maxBin, li * maxBin / 255)] += 1
                }
            }
        }
        return (r, g, b, l)
    }

    static func isHighMemoryExport(_ settings: ExportSettings) -> Bool {
        settings.exportHDR
            || (settings.format.lowercased() == "tiff" && settings.tiffBitDepth >= 16)
            || settings.maxLongEdge == 0
            || settings.maxLongEdge > 2560
    }

    enum ExportError: LocalizedError {
        case fileSizeLimitExceeded(actualBytes: Int, limitBytes: Int)
        case missingImageWatermark(path: String)
        case invalidWatermark(String)
        case invalidICCProfile(path: String)
        case unsupportedCMYKFormat(format: String)
        case colorConversionFailed(String)
        case writeFailed(String)

        var errorDescription: String? {
            switch self {
            case .fileSizeLimitExceeded(let actual, let limit):
                let actualMB = String(format: "%.2f", Double(actual) / (1024.0 * 1024.0))
                let limitMB = String(format: "%.2f", Double(limit) / (1024.0 * 1024.0))
                return "最低画质下文件仍为 \(actualMB) MB，超出上限 \(limitMB) MB（请缩小长边或放宽体积上限）"
            case .missingImageWatermark(let path):
                let name = URL(fileURLWithPath: path).lastPathComponent
                return "无法读取水印图片「\(name)」，已中止导出（不会替换为文字水印）"
            case .invalidWatermark(let msg):
                return msg
            case .invalidICCProfile(let path):
                let name = URL(fileURLWithPath: path).lastPathComponent
                return "找不到或无法读取印刷 ICC「\(name)」，请重新导入或改回默认色彩空间"
            case .unsupportedCMYKFormat(let fmt):
                return "格式 \(fmt.uppercased()) 不支持 CMYK 印刷 ICC，请改用 TIFF/JPEG 或清除印刷 ICC"
            case .colorConversionFailed(let msg):
                return msg
            case .writeFailed(let msg):
                return msg
            }
        }
    }

    static func centerCropToAspect(_ input: CIImage, cropAspect: String) -> CIImage {
        guard let targetRatio = ExportSettings.cropAspectRatioValue(for: cropAspect) else { return input }
        let e = input.extent
        let w = e.width, h = e.height
        guard !e.isEmpty, !e.isInfinite, w > 1, h > 1 else { return input }
        let curRatio = Double(w / h)
        if abs(curRatio - targetRatio) < 1e-4 { return input }
        let ox: CGFloat
        let oy: CGFloat
        let cropW: CGFloat
        let cropH: CGFloat
        if curRatio > targetRatio {
            cropH = h
            cropW = min(w, max(1, (h * CGFloat(targetRatio)).rounded()))
            ox = e.minX + floor((w - cropW) * 0.5)
            oy = e.minY
        } else {
            cropW = w
            cropH = min(h, max(1, (w / CGFloat(targetRatio)).rounded()))
            ox = e.minX
            oy = e.minY + floor((h - cropH) * 0.5)
        }
        return input
            .cropped(to: CGRect(x: ox, y: oy, width: cropW, height: cropH))
            .transformed(by: CGAffineTransform(translationX: -ox, y: -oy))
    }

    static func downscaleToMaxLongEdge(_ input: CIImage, maxLongEdge: Int) -> CIImage {
        guard maxLongEdge > 0 else { return input }
        let e = input.extent
        let curMax = max(e.width, e.height)
        let limit = CGFloat(maxLongEdge)
        guard curMax > limit + 1e-4, e.width > 0, e.height > 0 else { return input }
        let s = Double(limit) / Double(curMax)
        let zeroed = (e.minX != 0 || e.minY != 0)
            ? input.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
            : input
        let targetW = e.width >= e.height ? limit : min(limit, max(1, (e.width * CGFloat(s)).rounded()))
        let targetH = e.height > e.width ? limit : min(limit, max(1, (e.height * CGFloat(s)).rounded()))
        return zeroed
            .clampedToExtent()
            .applyingFilter("CILanczosScaleTransform", parameters: [
                kCIInputScaleKey: NSNumber(value: s),
                kCIInputAspectRatioKey: NSNumber(value: 1.0)
            ])
            .cropped(to: CGRect(x: 0, y: 0, width: targetW, height: targetH))
    }

    // MARK: - 导出双路渲染（单张与批量导出共用）
    static func renderForExport(
        source src: CIImage,
        params parameters: EditParams,
        settings: ExportSettings,
        exportContext: CIContext?,
        shouldCancel: (@Sendable () -> Bool)? = nil
    ) -> (primary: CIImage, sdrBase: CIImage?) {
        let preferHalf = !(settings.exportHDR || (settings.format.lowercased() == "tiff" && settings.tiffBitDepth >= 16))
        let clampedStops = min(max(settings.hdrHeadroomStops, 1.0), 4.0)
        let hdrTargetPeakNits = 100.0 * pow(2.0, clampedStops)
        if parameters.colorScience == .sceneOpenDRT && settings.exportHDR && MetalEngine.shared.isAvailable {
            let sceneOutRaw = render(
                src, parameters, forExport: true, bypassDRT: true, useStageCache: false,
                exportMaxLongEdge: settings.maxLongEdge, exportCropAspect: settings.cropAspect,
                exportPreferHalfFloat: preferHalf, exportContext: exportContext,
                shouldCancel: shouldCancel
            )
            if shouldCancel?() == true { return (sceneOutRaw, nil) }
            let sceneOut = MetalEngine.shared.bakeToTextureCIImage(
                sceneOutRaw, extent: sceneOutRaw.extent, waitUntilCompleted: true, preferHalfFloat: preferHalf
            ) ?? sceneOutRaw
            if shouldCancel?() == true { return (sceneOut, nil) }
            var hdr = MetalOpenDRTKernel.apply(sceneOut, params: parameters, targetPeakNits: hdrTargetPeakNits)
            var sdr = MetalOpenDRTKernel.apply(sceneOut, params: parameters, targetPeakNits: 100.0)
            if parameters.superResolution {
                hdr = NeuralDenoiseEngine.applySuperResolution(hdr, yieldBetweenTiles: false, shouldCancel: shouldCancel)
                if shouldCancel?() == true { return (hdr, nil) }
                sdr = NeuralDenoiseEngine.applySuperResolution(sdr, yieldBetweenTiles: false, shouldCancel: shouldCancel)
                if shouldCancel?() == true { return (hdr, sdr) }
            }
            return (hdr, sdr)
        }
        let peakNits = settings.exportHDR ? hdrTargetPeakNits : 100.0
        let rendered = render(
            src, parameters, forExport: true, targetPeakNits: peakNits, useStageCache: false,
            exportMaxLongEdge: settings.maxLongEdge, exportCropAspect: settings.cropAspect,
            exportPreferHalfFloat: preferHalf, exportContext: exportContext,
            shouldCancel: shouldCancel
        )
        return (rendered, nil)
    }

    // MARK: - 出图
    static func write(_ img: CIImage, to url: URL, settings: ExportSettings, sourceURL: URL? = nil,
                      sdrBaseImage: CIImage? = nil, exportContext: CIContext? = nil,
                      shouldCancel: (@Sendable () -> Bool)? = nil) throws {
        if shouldCancel?() == true { throw CancellationError() }
        let frameMeta = settings.photoFrame.enabled ? PhotoFrameMetadata.extract(from: sourceURL) : PhotoFrameMetadata()
        func applyOutputEffects(_ input: CIImage) throws -> CIImage {
            var res = ExportGeometry.photo(input, aspect: settings.cropAspect, edge: settings.maxLongEdge)
            if settings.sharpenForOutput {
                let radius = max(0.8, 0.8 * Double(max(res.extent.width, res.extent.height)) / 2200.0)
                res = res.applyingFilter("CIUnsharpMask", parameters: [
                    kCIInputRadiusKey: NSNumber(value: radius),
                    kCIInputIntensityKey: NSNumber(value: 0.4)
                ])
            }
            // 水印放在锐化之后：尺寸按输出图算，锐化也不会把字描出毛边
            if settings.watermarkEnabled {
                res = try applyWatermark(res, settings)
            }
            return res
        }

        try autoreleasepool {
            if shouldCancel?() == true { throw CancellationError() }
            let exportCtx = exportContext ?? MetalEngine.shared.makeExportCIContext()
            defer { exportCtx.clearCaches() }
            var out = try applyOutputEffects(img)
            var sdrOut = try sdrBaseImage.map { try applyOutputEffects($0) }
            if settings.photoFrame.enabled {
                // Resolve paper and blurred matte once from the SDR base. Opposite
                // themes in the two renditions would encode the border in the gain map.
                var frame = settings.photoFrame
                if frame.theme == .auto {
                    frame.theme = PhotoFrameRenderer.resolveDarkTheme(for: sdrOut ?? out, settings: frame) ? .dark : .light
                }
                if shouldCancel?() == true { throw CancellationError() }
                out = PhotoFrameRenderer.apply(to: out, settings: frame, metadata: frameMeta, matteSource: sdrOut)
                sdrOut = sdrOut.map { PhotoFrameRenderer.apply(to: $0, settings: frame, metadata: frameMeta) }
                // A finished-size limit applies to the whole composite, including
                // watermark, paper and footer. Keep HDR and SDR base co-registered.
                out = ExportGeometry.finished(out, settings: settings)
                sdrOut = sdrOut.map { ExportGeometry.finished($0, settings: settings) }
            }
            let ut = settings.outputUTType
            if shouldCancel?() == true { throw CancellationError() }
            if try MetadataIO.writeHDRIfSupported(out, ctx: exportCtx, to: url, utType: ut, settings: settings,
                                                  sourceURL: sourceURL, sdrBaseImage: sdrOut,
                                                  shouldCancel: shouldCancel) {
                return
            }
            if shouldCancel?() == true { throw CancellationError() }
            let format: CIFormat = settings.format.lowercased() == "tiff" && settings.tiffBitDepth == 16 ? .RGBA16 : .RGBA8
            let resolution = SoftProofEngine.resolveExportColorSpace(for: settings)
            let resolvedCS: CGColorSpace
            switch resolution {
            case .standard(_, let cs), .custom(_, _, let cs):
                resolvedCS = cs
            case .missingOrInvalid(let path):
                throw ExportError.invalidICCProfile(path: path)
            }

            let cg: CGImage
            let fmtLower = settings.format.lowercased()
            if resolvedCS.model == .cmyk {
                guard fmtLower == "tiff" || fmtLower == "jpg" else {
                    throw ExportError.unsupportedCMYKFormat(format: fmtLower)
                }
                let p3 = CGColorSpace(name: CGColorSpace.displayP3) ?? srgb
                var convertedCG: CGImage?
                autoreleasepool {
                    if let rgbCG = exportCtx.createCGImage(out, from: out.extent, format: format, colorSpace: p3),
                       let nsTarget = NSColorSpace(cgColorSpace: resolvedCS),
                       let converted = NSBitmapImageRep(cgImage: rgbCG).converting(to: nsTarget, renderingIntent: .perceptual),
                       let built = converted.cgImage {
                        convertedCG = built
                    }
                }
                let expectedBits = (format == .RGBA16 && fmtLower == "tiff") ? 16 : 8
                guard let cmykCG = convertedCG,
                      cmykCG.colorSpace?.model == .cmyk,
                      cmykCG.bitsPerComponent == expectedBits else {
                    throw ExportError.colorConversionFailed("CMYK 色彩配置转换失败（期望 \(expectedBits) 位 CMYK 输出）")
                }
                cg = cmykCG
            } else if resolvedCS.model == .monochrome {
                var monoCG: CGImage?
                autoreleasepool {
                    if let rgbCG = exportCtx.createCGImage(out, from: out.extent, format: format, colorSpace: srgb),
                       let nsTarget = NSColorSpace(cgColorSpace: resolvedCS),
                       let converted = NSBitmapImageRep(cgImage: rgbCG).converting(to: nsTarget, renderingIntent: .perceptual),
                       let built = converted.cgImage {
                        monoCG = built
                    }
                }
                guard let built = monoCG else {
                    throw ExportError.colorConversionFailed("单色 ICC 色彩配置转换失败")
                }
                cg = built
            } else {
                guard let built = exportCtx.createCGImage(out, from: out.extent, format: format, colorSpace: resolvedCS) else {
                    throw ExportError.writeFailed("无法生成导出图像")
                }
                cg = built
            }
            if shouldCancel?() == true { throw CancellationError() }
            let props = MetadataIO.exportProperties(from: sourceURL, settings: settings, outputSize: out.extent.size, utType: ut)
            if settings.limitFileSize, settings.maxFileSizeKB > 0, (ut == .jpeg || ut == .heic) {
                let maxBytes = settings.maxFileSizeKB * 1024
                let limitRes = MetadataIO.encodeWithinFileSizeLimitDetailed(maxBytes: maxBytes,
                                                                            initialQuality: settings.quality,
                                                                            shouldCancel: shouldCancel) { q in
                    if shouldCancel?() == true { return nil }
                    let mutable = NSMutableData()
                    guard let memDest = CGImageDestinationCreateWithData(mutable, ut.identifier as CFString, 1, nil) else { return nil }
                    var trialProps = props
                    trialProps[kCGImageDestinationLossyCompressionQuality] = q
                    CGImageDestinationAddImage(memDest, cg, trialProps as CFDictionary)
                    guard CGImageDestinationFinalize(memDest) else { return nil }
                    return mutable as Data
                }
                if shouldCancel?() == true { throw CancellationError() }
                guard let limitRes else {
                    throw ExportError.writeFailed("写出失败")
                }
                if limitRes.exceeded {
                    throw ExportError.fileSizeLimitExceeded(actualBytes: limitRes.data.count, limitBytes: maxBytes)
                }
                try limitRes.data.write(to: url, options: .atomic)
                return
            }
            if shouldCancel?() == true { throw CancellationError() }
            guard let dest = CGImageDestinationCreateWithURL(url as CFURL, ut.identifier as CFString, 1, nil) else {
                throw ExportError.writeFailed("无法创建输出文件")
            }
            CGImageDestinationAddImage(dest, cg, props as CFDictionary)
            if shouldCancel?() == true { throw CancellationError() }
            if !CGImageDestinationFinalize(dest) {
                throw ExportError.writeFailed("写出失败")
            }
        }
    }

    // MARK: - 水印
    /// 出图时叠加水印（只影响导出文件，不进预览 / 副档）。
    /// 文字用 AppKit 栅格化（带柔和投影），图片按比例缩放；九宫格定位 + 旋转 + 不透明度。
    static func applyWatermark(_ img: CIImage, _ s: ExportSettings) throws -> CIImage {
        let e = img.extent
        let longEdge = Double(max(e.width, e.height))
        guard longEdge > 1, s.watermarkOpacity > 0.002, s.watermarkScale > 0.001 else { return img }

        let wmLayer: CIImage
        switch s.watermarkKind {
        case "image":
            let cleanPath = s.watermarkImagePath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanPath.isEmpty,
                  let built = imageWatermark(URL(fileURLWithPath: cleanPath), width: CGFloat(longEdge * s.watermarkScale)) else {
                throw ExportError.missingImageWatermark(path: cleanPath)
            }
            wmLayer = built
        case "text":
            let txt = s.watermarkText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !txt.isEmpty else {
                throw ExportError.invalidWatermark("水印文字为空，已中止导出")
            }
            guard let built = textWatermark(txt, fontPx: CGFloat(longEdge * s.watermarkScale), dark: s.watermarkDarkText) else {
                throw ExportError.invalidWatermark("文字水印光栅化失败，已中止导出")
            }
            wmLayer = built
        default:
            throw ExportError.invalidWatermark("不支持的水印类型：\(s.watermarkKind)")
        }
        var wm = wmLayer

        // 九宫格定位（CI 坐标 y 向上）
        let we = wm.extent
        let margin = Double(min(e.width, e.height)) * s.watermarkMargin
        let cx: Double, cy: Double
        switch s.watermarkPosition {
        case "topLeft":      cx = e.minX + margin + we.width / 2;  cy = e.maxY - margin - we.height / 2
        case "topCenter":    cx = e.midX;                          cy = e.maxY - margin - we.height / 2
        case "topRight":     cx = e.maxX - margin - we.width / 2;  cy = e.maxY - margin - we.height / 2
        case "midLeft":      cx = e.minX + margin + we.width / 2;  cy = e.midY
        case "center":       cx = e.midX;                          cy = e.midY
        case "midRight":     cx = e.maxX - margin - we.width / 2;  cy = e.midY
        case "bottomLeft":   cx = e.minX + margin + we.width / 2;  cy = e.minY + margin + we.height / 2
        case "bottomCenter": cx = e.midX;                          cy = e.minY + margin + we.height / 2
        default:             cx = e.maxX - margin - we.width / 2;  cy = e.minY + margin + we.height / 2
        }
        // 先挪到锚点中心，再绕中心旋转，最后把水印自身中心对齐过去
        var t = CGAffineTransform(translationX: cx, y: cy)
        if s.watermarkRotation != 0 {
            t = t.rotated(by: CGFloat(s.watermarkRotation * .pi / 180))
        }
        t = t.translatedBy(x: -we.width / 2, y: -we.height / 2)
        wm = wm.transformed(by: t)

        // 不透明度：alpha 整体乘系数（RGB 不动）
        if s.watermarkOpacity < 0.999 {
            wm = wm.applyingFilter("CIColorMatrix", parameters: [
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: s.watermarkOpacity)
            ])
        }
        // 裁回原幅面：贴边 + 旋转时水印角会伸出图外，不裁的话画布会被撑大、整图错位
        return wm.composited(over: img).cropped(to: e)
    }

    /// 文字水印层：使用纯 CoreText + CGContext 栅格化（后台并发导出线程安全，画布最大边限制 4096px）
    private static func textWatermark(_ text: String, fontPx: CGFloat, dark: Bool) -> CIImage? {
        func layoutLine(size: CGFloat) -> (line: CTLine, minX: CGFloat, contentW: CGFloat, contentH: CGFloat, pad: CGFloat, descent: CGFloat, opticalMinY: CGFloat)? {
            let baseFont = CTFontCreateUIFontForLanguage(.system, size, nil)
                ?? CTFontCreateWithName("HelveticaNeue" as CFString, size, nil)
            let font = CTFontCreateCopyWithSymbolicTraits(baseFont, size, nil, .boldTrait, .boldTrait) ?? baseFont
            let fgColor = dark
                ? CGColor(colorSpace: srgb, components: [0, 0, 0, 1]) ?? CGColor(gray: 0, alpha: 1)
                : CGColor(colorSpace: srgb, components: [1, 1, 1, 1]) ?? CGColor(gray: 1, alpha: 1)
            let attrs: [CFString: Any] = [
                kCTFontAttributeName: font,
                kCTForegroundColorAttributeName: fgColor
            ]
            guard let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs as CFDictionary) else {
                return nil
            }
            let line = CTLineCreateWithAttributedString(attrStr)
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            let typoWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
            let optical = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
            let pad = ceil(size * 0.4)   // 给投影留边，别裁掉
            let minX = min(0, optical.minX)
            let contentW = max(typoWidth, optical.maxX) - minX
            let contentH = max(ascent, optical.maxY) + max(descent, -optical.minY)
            return (line, minX, contentW, contentH, pad, descent, optical.minY)
        }

        let targetPx = max(8, fontPx)
        let maxDim: CGFloat = 4096
        guard var layout = layoutLine(size: targetPx) else { return nil }
        var drawPx = targetPx
        var rasterScale: CGFloat = 1.0
        let rawMax = max(ceil(layout.contentW + layout.pad * 2), ceil(layout.contentH + layout.pad * 2))
        if rawMax > maxDim && rawMax > 0 {
            let downFactor = maxDim / rawMax
            drawPx = max(4, targetPx * downFactor)
            rasterScale = targetPx / drawPx
            guard let shrunk = layoutLine(size: drawPx) else { return nil }
            layout = shrunk
        }

        let w = min(Int(maxDim), max(2, Int(ceil(layout.contentW + layout.pad * 2))))
        let h = min(Int(maxDim), max(2, Int(ceil(layout.contentH + layout.pad * 2))))
        guard let cgCtx = CGContext(
                  data: nil,
                  width: w,
                  height: h,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: srgb,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        cgCtx.clear(CGRect(x: 0, y: 0, width: w, height: h))
        let shadowColor = CGColor(colorSpace: srgb, components: [0, 0, 0, 0.5]) ?? CGColor(gray: 0, alpha: 0.5)
        cgCtx.setShadow(
            offset: CGSize(width: 0, height: -max(1, drawPx * 0.035)),
            blur: max(1, drawPx * 0.07),
            color: shadowColor
        )
        cgCtx.textMatrix = .identity
        let baselineY = layout.pad + max(layout.descent, -layout.opticalMinY)
        cgCtx.textPosition = CGPoint(x: layout.pad - layout.minX, y: baselineY)
        CTLineDraw(layout.line, cgCtx)
        guard let cg = cgCtx.makeImage() else { return nil }
        let ci = CIImage(cgImage: cg)
        if rasterScale > 1.001 {
            return ci.transformed(by: CGAffineTransform(scaleX: rasterScale, y: rasterScale))
        }
        return ci
    }

    /// 图片水印层（logo / 拍摄者签名图）：按目标宽度等比缩放
    private static func imageWatermark(_ url: URL, width: CGFloat) -> CIImage? {
        guard let src = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else { return nil }
        let e = src.extent
        guard e.width > 1, width > 1 else { return nil }
        let k = width / e.width
        return src.transformed(by: CGAffineTransform(scaleX: k, y: k))
    }
}

// MARK: - HSL 立方体（把 8 个色相分区的选择性调整烘进一张 LUT）
enum HSLCube {
    static let dim = 32
    private static let cache = BoundedCache<UInt64, Data>(capacity: 24)

    static func filter(_ mix: HSLMix) -> CIFilter? {
        let key = hash(mix)
        let data: Data
        if let d = cache[key] { data = d } else {
            data = build(mix)
            cache[key] = data
        }
        guard let f = CIFilter(name: "CIColorCube") else { return nil }
        f.setValue(dim, forKey: "inputCubeDimension")
        f.setValue(data, forKey: "inputCubeData")
        return f
    }

    private static func hash(_ m: HSLMix) -> UInt64 {
        var h: UInt64 = 1469598103934665603
        let vals = [m.red, m.orange, m.yellow, m.green, m.aqua, m.blue, m.purple, m.magenta]
        for b in vals {
            for v in [b.hue, b.sat, b.lum] {
                h ^= UInt64(bitPattern: Int64(v * 10))
                h = h &* 1099511628211
            }
        }
        return h
    }

    // 8 个分区的中心色相（度）
    private static let centers: [Double] = [0, 30, 60, 120, 180, 225, 270, 315]

    private static func build(_ m: HSLMix) -> Data {
        let bands = [m.red, m.orange, m.yellow, m.green, m.aqua, m.blue, m.purple, m.magenta]
        let D = dim
        var out = [Float](repeating: 0, count: D * D * D * 4)
        let last = Double(D - 1)
        for bi in 0..<D {
            for gi in 0..<D {
                for ri in 0..<D {
                    let r = Double(ri) / last, g = Double(gi) / last, b = Double(bi) / last
                    let (h0, s0, l0) = rgbToHSL(r, g, b)
                    var dh: Double = 0, ds: Double = 1, dl: Double = 1
                    if s0 > 0.02 {
                        var total: Double = 0
                        var accH: Double = 0, accS: Double = 0, accL: Double = 0
                        for i in 0..<8 {
                            var d = abs(h0 - centers[i])
                            if d > 180 { d = 360 - d }
                            let w = max(0, 1 - d / 45)
                            if w <= 0 { continue }
                            total += w
                            accH += bands[i].hue * w
                            accS += (bands[i].sat / 100) * w
                            accL += (bands[i].lum / 100) * w
                        }
                        if total > 0 {
                            dh = (accH / total) * 0.36
                            ds = 1 + accS / total
                            dl = 1 + accL / total
                        }
                    }
                    var hN = h0 + dh
                    while hN < 0 { hN += 360 }
                    while hN >= 360 { hN -= 360 }
                    let sN = min(max(s0 * ds, 0), 1)
                    let lN = min(max(l0 * dl, 0), 1)
                    let (rN, gN, bN) = hslToRGB(hN, sN, lN)
                    let o = (bi * D * D + gi * D + ri) * 4
                    out[o] = Float(rN); out[o + 1] = Float(gN); out[o + 2] = Float(bN); out[o + 3] = 1
                }
            }
        }
        return out.withUnsafeBytes { Data($0) }
    }

    private static func rgbToHSL(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        let mx = max(r, g, b), mn = min(r, g, b)
        let l = (mx + mn) / 2
        if mx == mn { return (0, 0, l) }
        let d = mx - mn
        let s = l > 0.5 ? d / (2 - mx - mn) : d / (mx + mn)
        var h: Double
        if mx == r { h = (g - b) / d + (g < b ? 6 : 0) }
        else if mx == g { h = (b - r) / d + 2 }
        else { h = (r - g) / d + 4 }
        return (h * 60, s, l)
    }

    private static func hslToRGB(_ h: Double, _ s: Double, _ l: Double) -> (Double, Double, Double) {
        if s == 0 { return (l, l, l) }
        let q = l < 0.5 ? l * (1 + s) : l + s - l * s
        let p = 2 * l - q
        func hue2(_ t: Double) -> Double {
            var tt = t
            if tt < 0 { tt += 1 }
            if tt > 1 { tt -= 1 }
            if tt < 1.0 / 6 { return p + (q - p) * 6 * tt }
            if tt < 1.0 / 2 { return q }
            if tt < 2.0 / 3 { return p + (q - p) * (2.0 / 3 - tt) * 6 }
            return p
        }
        let hn = h / 360
        return (hue2(hn + 1.0 / 3), hue2(hn), hue2(hn - 1.0 / 3))
    }
}

// MARK: - 曲线立方体（亮度曲线 + 单独 RGB 通道曲线，一起烘成一张 LUT）
enum CurveCube {
    static let dim = 64
    private static let cache = BoundedCache<UInt64, Data>(capacity: 12)

    static func needs(_ p: EditParams) -> Bool {
        !p.curve.isIdentity || !p.parametricCurve.isIdentity || !p.lumaCurve.isIdentity
            || !p.curveR.isIdentity || !p.curveG.isIdentity || !p.curveB.isIdentity
            || p.refineSat > 0 || !p.gradeShadow.isNeutral
            || !p.gradeMid.isNeutral || !p.gradeHigh.isNeutral
            || !p.gradeGlobal.isNeutral || p.calibShadowTint != 0
    }

    static func filter(_ p: EditParams) -> CIFilter? {
        guard needs(p) else { return nil }
        let key = hash(p)
        let data: Data
        if let d = cache[key] { data = d } else { data = build(p); cache[key] = data }
        guard let f = CIFilter(name: "CIColorCube") else { return nil }
        f.setValue(dim, forKey: "inputCubeDimension")
        f.setValue(data, forKey: "inputCubeData")
        return f
    }

    private static func hash(_ p: EditParams) -> UInt64 {
        var h: UInt64 = 1469598103934665603
        for cv in [p.curve, p.lumaCurve, p.curveR, p.curveG, p.curveB] {
            for pt in cv.points {
                for v in pt {
                    h ^= UInt64(bitPattern: Int64((v * 10000).rounded()))
                    h = h &* 1099511628211
                }
                h = h &* 1099511628211
            }
            h ^= UInt64(cv.points.count)
            h = h &* 1099511628211
        }
        for v in [p.refineSat,
                  p.parametricCurve.shadows, p.parametricCurve.darks, p.parametricCurve.lights, p.parametricCurve.highlights,
                  p.parametricCurve.shadowSplit, p.parametricCurve.midtoneSplit, p.parametricCurve.highlightSplit,
                  p.gradeShadow.hue, p.gradeShadow.sat, p.gradeShadow.lum,
                  p.gradeMid.hue, p.gradeMid.sat, p.gradeMid.lum,
                  p.gradeHigh.hue, p.gradeHigh.sat, p.gradeHigh.lum,
                  p.gradeGlobal.hue, p.gradeGlobal.sat, p.gradeGlobal.lum,
                  p.gradeBlend, p.gradeBalance, p.calibShadowTint] {
            h ^= UInt64(bitPattern: Int64((v * 100).rounded()))
            h = h &* 1099511628211
        }
        return h
    }

    private static func build(_ p: EditParams) -> Data {
        let D = dim
        let last = D - 1
        // 先各自求 1D LUT，三层循环里只剩查表，快得多
        var lutT = [Double](repeating: 0, count: D)
        var lutR = [Double](repeating: 0, count: D)
        var lutG = [Double](repeating: 0, count: D)
        var lutB = [Double](repeating: 0, count: D)
        var lutL = [Double](repeating: 0, count: D)
        for i in 0..<D {
            let x = Double(i) / Double(last)
            let xp = p.parametricCurve.isIdentity ? x : p.parametricCurve.value(at: x)
            lutT[i] = p.curve.value(at: xp)
            lutR[i] = p.curveR.value(at: x)
            lutG[i] = p.curveG.value(at: x)
            lutB[i] = p.curveB.value(at: x)
            lutL[i] = p.lumaCurve.value(at: x)
        }
        let toneActive = !p.curve.isIdentity || !p.parametricCurve.isIdentity
        let lumaActive = !p.lumaCurve.isIdentity
        let refine = min(max(p.refineSat / 100, 0), 1) > 0
        let refineK = min(max(p.refineSat / 100, 0), 1)
        // 颜色分级：阴影/中间调/高光/全局上色 + 平衡分界（+balance 扩大高光）+ 混合强度
        let bal = p.gradeBalance / 100 * 0.18
        let b1 = 0.33 - bal, b2 = 0.67 - bal
        let gradShadow = tintRGB(p.gradeShadow)
        let gradMid = tintRGB(p.gradeMid)
        let gradHigh = tintRGB(p.gradeHigh)
        let gradGlobal = tintRGB(p.gradeGlobal)
        // 混合：50 = 标准量，0 = 完全不上色，100 = 双倍
        let blendK = min(max(p.gradeBlend / 50, 0), 2)
        let grading = !p.gradeShadow.isNeutral || !p.gradeMid.isNeutral
            || !p.gradeHigh.isNeutral || !p.gradeGlobal.isNeutral
            || p.calibShadowTint != 0 || p.gradeBlend != 50

        // 关键：CIColorCube 的索引与输出都在线性空间，而曲线是给人看的感知曲线。
        // 所以进曲线前先编码到 sRGB 感知域、出来再解回线性，否则中灰根本推不动（实测踩过）。
        func toPerc(_ v: Double) -> Double { v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055 }
        func toLin(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        func look(_ lut: [Double], _ linear: Double) -> Double {
            let idx = min(D - 1, max(0, Int((toPerc(linear) * Double(last)).rounded())))
            return toLin(lut[idx])
        }
        func luma(_ r: Double, _ g: Double, _ b: Double) -> Double { 0.2126 * r + 0.7152 * g + 0.0722 * b }
        func ramp(_ x: Double, _ lo: Double, _ hi: Double) -> Double {
            guard hi > lo else { return x >= hi ? 1 : 0 }
            return min(max((x - lo) / (hi - lo), 0), 1)
        }

        /// 分级色 → RGB（亮度固定在 0.5，只取色相和饱和度）
        func tintRGB(_ g: ColorGrade) -> (Double, Double, Double)? {
            guard g.sat > 0 else { return nil }
            let h = ((g.hue.truncatingRemainder(dividingBy: 360)) + 360)
                .truncatingRemainder(dividingBy: 360) / 360
            let s = min(max(g.sat / 100, 0), 1)
            let l = 0.5
            let q = l < 0.5 ? l * (1 + s) : l + s - l * s
            let pp = 2 * l - q
            func hue2(_ t: Double) -> Double {
                var tt = t
                if tt < 0 { tt += 1 }
                if tt > 1 { tt -= 1 }
                if tt < 1.0 / 6 { return pp + (q - pp) * 6 * tt }
                if tt < 1.0 / 2 { return q }
                if tt < 2.0 / 3 { return pp + (q - pp) * (2.0 / 3 - tt) * 6 }
                return pp
            }
            return (hue2(h + 1.0 / 3), hue2(h), hue2(h - 1.0 / 3))
        }

        // These stages depend on one channel only, not on the other two cube axes.
        var channelR = [Double](repeating: 0, count: D)
        var channelG = channelR, channelB = channelR, perceptualInput = channelR
        for i in 0..<D {
            let input = Double(i) / Double(last)
            let tone = toneActive ? look(lutT, input) : input
            channelR[i] = look(lutR, tone)
            channelG[i] = look(lutG, tone)
            channelB[i] = look(lutB, tone)
            perceptualInput[i] = toPerc(input)
        }

        var out = [Float](repeating: 0, count: D * D * D * 4)
        for bi in 0..<D {
            for gi in 0..<D {
                for ri in 0..<D {
                    // 线性索引值 →（色调曲线）→ 单独通道曲线 → （亮度曲线）
                    var r = channelR[ri]
                    var g = channelG[gi]
                    var b = channelB[bi]
                    if lumaActive {
                        // 亮度曲线：按目标亮度等比缩放 RGB，色调和饱和度基本不动
                        let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
                        let target = look(lutL, y)
                        if y > 0.0005 {
                            let k = target / y
                            r = min(max(r * k, 0), 1)
                            g = min(max(g * k, 0), 1)
                            b = min(max(b * k, 0), 1)
                        } else {
                            r = target; g = target; b = target
                        }
                    }
                    // —— 感知域后处理：Refine Sat（保色）→ 颜色分级 → 阴影色调
                    if refine || grading {
                        var pr = toPerc(r), pg = toPerc(g), pb = toPerc(b)
                        if refine {
                            // 原始感知值（曲线前）用于取真实色度；把色度挂回新的亮度上
                            let y0 = luma(perceptualInput[ri], perceptualInput[gi], perceptualInput[bi])
                            let y1 = luma(pr, pg, pb)
                            let k = (y1 + 0.05) / (max(y0, 0.001) + 0.05)
                            let p0r = perceptualInput[ri]
                            let p0g = perceptualInput[gi]
                            let p0b = perceptualInput[bi]
                            let keepR = y1 + (p0r - y0) * k
                            let keepG = y1 + (p0g - y0) * k
                            let keepB = y1 + (p0b - y0) * k
                            pr = pr + (keepR - pr) * refineK
                            pg = pg + (keepG - pg) * refineK
                            pb = pb + (keepB - pb) * refineK
                            pr = min(max(pr, 0), 1); pg = min(max(pg, 0), 1); pb = min(max(pb, 0), 1)
                        }
                        if grading {
                            let y = luma(pr, pg, pb)
                            let wS = 1 - ramp(y, b1 - 0.16, b1 + 0.16)
                            let wH = ramp(y, b2 - 0.16, b2 + 0.16)
                            let wM = 1 - min(abs(y - 0.5) / 0.34, 1)
            // 上色时把色差里的亮度分量减掉：只上色、不改明暗，也不把暗部压死
            func tint(_ c: (Double, Double, Double)?, _ w: Double, _ sat: Double) -> (Double, Double, Double) {
                guard let c = c else { return (0, 0, 0) }
                let k = w * (sat / 100) * 0.42 * blendK
                let dr = (c.0 - 0.5) * k, dg = (c.1 - 0.5) * k, db = (c.2 - 0.5) * k
                let ly = 0.2126 * dr + 0.7152 * dg + 0.0722 * db
                return (dr - ly, dg - ly, db - ly)
            }
            let tS = tint(gradShadow, wS, p.gradeShadow.sat)
            let tM = tint(gradMid, wM, p.gradeMid.sat)
            let tH = tint(gradHigh, wH, p.gradeHigh.sat)
            let tG = tint(gradGlobal, 1.0, p.gradeGlobal.sat)
            var dr = tS.0 + tM.0 + tH.0 + tG.0
            var dg = tS.1 + tM.1 + tH.1 + tG.1
            var db = tS.2 + tM.2 + tH.2 + tG.2
                            // 各档明亮度：按该档权重整体提/压
                            let dl = (p.gradeShadow.lum * wS + p.gradeMid.lum * wM + p.gradeHigh.lum * wH + p.gradeGlobal.lum) / 100 * 0.28
                            dr += dl; dg += dl; db += dl
                            // 校准面板的阴影色调：正偏绿、负偏洋红
                            if p.calibShadowTint != 0 {
                                let t = p.calibShadowTint / 100 * 0.35 * wS
                                if t > 0 { dg += t } else { dr += -t * 0.7; db += -t * 0.7 }
                            }
                            pr = min(max(pr + dr, 0), 1)
                            pg = min(max(pg + dg, 0), 1)
                            pb = min(max(pb + db, 0), 1)
                        }
                        r = toLin(pr); g = toLin(pg); b = toLin(pb)
                    }

                    let o = (bi * D * D + gi * D + ri) * 4
                    out[o] = Float(r); out[o + 1] = Float(g); out[o + 2] = Float(b); out[o + 3] = 1
                }
            }
        }
        return out.withUnsafeBytes { Data($0) }
    }
}

// MARK: - 8 通道黑白混色立方体（对应 Lightroom B&W GrayMixer）
enum MonoMixerCube {
    private static let dim = 32
    private static let cache = BoundedCache<String, Data>(capacity: 16)
    private static let centers: [Double] = [0, 30, 60, 120, 180, 235, 275, 320]

    static func apply(to img: CIImage, mixer: GrayMixer, baseWeights: (Double, Double, Double)) -> CIImage {
        let key = String(format: "%.1f,%.1f,%.1f,%.1f,%.1f,%.1f,%.1f,%.1f|%.3f,%.3f,%.3f",
                         mixer.red, mixer.orange, mixer.yellow, mixer.green,
                         mixer.aqua, mixer.blue, mixer.purple, mixer.magenta,
                         baseWeights.0, baseWeights.1, baseWeights.2)
        let cubeData: Data
        if let hit = cache[key] {
            cubeData = hit
        } else {
            cubeData = build(mixer: mixer, baseWeights: baseWeights)
            cache[key] = cubeData
        }
        guard let f = CIFilter(name: "CIColorCube") else { return img }
        f.setValue(dim, forKey: "inputCubeDimension")
        f.setValue(cubeData, forKey: "inputCubeData")
        f.setValue(img, forKey: kCIInputImageKey)
        return (f.outputImage ?? img).cropped(to: img.extent)
    }

    private static func build(mixer: GrayMixer, baseWeights: (Double, Double, Double)) -> Data {
        let D = dim, last = Double(D - 1)
        let ws = baseWeights.0 + baseWeights.1 + baseWeights.2 > 0 ? (baseWeights.0 + baseWeights.1 + baseWeights.2) : 1.0
        let wr = baseWeights.0 / ws, wg = baseWeights.1 / ws, wb = baseWeights.2 / ws
        let vals = [mixer.red, mixer.orange, mixer.yellow, mixer.green,
                    mixer.aqua, mixer.blue, mixer.purple, mixer.magenta]
        func toPerc(_ v: Double) -> Double { let c = min(max(v, 0), 1); return c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055 }
        func toLin(_ v: Double) -> Double { let c = min(max(v, 0), 1); return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        var out = [Float](repeating: 0, count: D * D * D * 4)
        for bi in 0..<D {
            for gi in 0..<D {
                for ri in 0..<D {
                    let r = Double(ri) / last, g = Double(gi) / last, b = Double(bi) / last
                    let pr = toPerc(r), pg = toPerc(g), pb = toPerc(b)
                    let y0 = wr * pr + wg * pg + wb * pb
                    let mx = max(pr, pg, pb), mn = min(pr, pg, pb), d = mx - mn
                    let sat = mx > 1e-6 ? d / mx : 0
                    var gm = 0.0
                    if sat > 0.01 && d > 1e-6 {
                        var h = 0.0
                        if mx == pr { h = ((pg - pb) / d).truncatingRemainder(dividingBy: 6) }
                        else if mx == pg { h = (pb - pr) / d + 2 }
                        else { h = (pr - pg) / d + 4 }
                        h *= 60
                        if h < 0 { h += 360 }
                        var wSum = 0.0, acc = 0.0
                        for i in 0..<8 {
                            var dh = abs(h - centers[i])
                            if dh > 180 { dh = 360 - dh }
                            let w = max(0, 1 - dh / 48.0)
                            if w > 0 { wSum += w; acc += (vals[i] / 100.0) * w }
                        }
                        if wSum > 0 { gm = acc / wSum }
                    }
                    let y1 = min(max(y0 + gm * sat * (0.28 + 0.35 * y0), 0), 1)
                    let lum = Float(toLin(y1))
                    let o = (bi * D * D + gi * D + ri) * 4
                    out[o] = lum; out[o + 1] = lum; out[o + 2] = lum; out[o + 3] = 1
                }
            }
        }
        return out.withUnsafeBytes { Data($0) }
    }
}

// MARK: - 校准：三原色各自改色相/饱和度 → 白点守恒的 3×3 矩阵
enum Calibration {
    /// 对应 LR 校准逻辑：原色色相 ±100 约旋转 ±25°，饱和度向/离中性灰移动，并用列缩放保证白点 [1,1,1] 不偏色。
    static func matrix(red: PrimaryAdj, green: PrimaryAdj, blue: PrimaryAdj) -> [CGFloat] {
        func rotatedPurePrimary(_ hueDeg: Double, _ adjHue: Double) -> (Double, Double, Double) {
            let h = ((hueDeg + adjHue * 0.25).truncatingRemainder(dividingBy: 360) + 360)
                .truncatingRemainder(dividingBy: 360) / 60.0
            let x = 1.0 - abs(h.truncatingRemainder(dividingBy: 2) - 1)
            let seg = Int(h) % 6
            switch seg {
            case 0: return (1, x, 0)
            case 1: return (x, 1, 0)
            case 2: return (0, 1, x)
            case 3: return (0, x, 1)
            case 4: return (x, 0, 1)
            default: return (1, 0, x)
            }
        }
        func primary(_ hueDeg: Double, _ adj: PrimaryAdj) -> SIMD3<Double> {
            let pure = rotatedPurePrimary(hueDeg, adj.hue)
            let s = max(0.15, min(1.85, 1.0 + (adj.sat / 100.0) * 0.70))
            let wCenter = 1.0 / 3.0
            // 先按中性灰归一化到和为 1，再围绕中性点 (1/3,1/3,1/3) 缩放原色纯度
            let sum = max(pure.0 + pure.1 + pure.2, 1e-6)
            let nr = pure.0 / sum, ng = pure.1 / sum, nb = pure.2 / sum
            return SIMD3(
                wCenter + (nr - wCenter) * s,
                wCenter + (ng - wCenter) * s,
                wCenter + (nb - wCenter) * s
            )
        }
        let cR = primary(0, red), cG = primary(120, green), cB = primary(240, blue)
        let P = simd_double3x3(cR, cG, cB)
        if abs(P.determinant) > 1e-5 {
            // 求解 P * w = [1, 1, 1] 使 M * [1, 1, 1] == [1, 1, 1] 同时保留单一原色饱和度变化
            let w = P.inverse * SIMD3<Double>(1, 1, 1)
            let colR = cR * w.x, colG = cG * w.y, colB = cB * w.z
            return [
                CGFloat(colR.x), CGFloat(colG.x), CGFloat(colB.x),
                CGFloat(colR.y), CGFloat(colG.y), CGFloat(colB.y),
                CGFloat(colR.z), CGFloat(colG.z), CGFloat(colB.z)
            ]
        }
        let m = [[cR.x, cG.x, cB.x], [cR.y, cG.y, cB.y], [cR.z, cG.z, cB.z]]
        var out = [CGFloat](repeating: 0, count: 9)
        for i in 0..<3 {
            let sum = m[i][0] + m[i][1] + m[i][2]
            let k = abs(sum) > 1e-6 ? 1.0 / sum : 1.0
            for j in 0..<3 { out[i * 3 + j] = CGFloat(m[i][j] * k) }
        }
        return out
    }
}

// MARK: - 范围蒙版（按颜色 / 按亮度取样）
enum RangeCube {
    static let dim = 32
    private static let colorCache = BoundedCache<[Double], Data>(capacity: 16)
    private static let luminanceCache = BoundedCache<[Double], Data>(capacity: 16)

    /// 线性 → 感知（取样色和亮度上下界都是感知值，比较必须在同一空间里做，
    /// 否则亮部会被线性空间放大距离、容差完全落空 —— 实测踩过）
    private static func toPerc(_ v: Double) -> Double {
        v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055
    }

    /// 越接近取样色越白；tolerance 控制范围宽窄
    static func colorMask(sample: [Double], tolerance: Double) -> Data {
        let D = dim, last = D - 1
        let sr = sample.count == 3 ? sample[0] : 0.5
        let sg = sample.count == 3 ? sample[1] : 0.5
        let sb = sample.count == 3 ? sample[2] : 0.5
        let tol = max(tolerance, 0.02)
        let key = [sr, sg, sb, tol]
        if let data = colorCache[key] { return data }
        var out = [Float](repeating: 0, count: D * D * D * 4)
        for bi in 0..<D {
            for gi in 0..<D {
                for ri in 0..<D {
                    let r = toPerc(Double(ri) / Double(last))
                    let g = toPerc(Double(gi) / Double(last))
                    let b = toPerc(Double(bi) / Double(last))
                    let d = ((r - sr) * (r - sr) + (g - sg) * (g - sg) + (b - sb) * (b - sb)).squareRoot()
                    let w = min(max(1 - (d - tol * 0.5) / tol, 0), 1)
                    let o = (bi * D * D + gi * D + ri) * 4
                    out[o] = Float(w); out[o + 1] = Float(w); out[o + 2] = Float(w); out[o + 3] = 1
                }
            }
        }
        let data = out.withUnsafeBytes { Data($0) }
        colorCache[key] = data
        return data
    }

    /// 亮度落在 [low, high] 内为白，软边由 soft 控制
    static func luminanceMask(low: Double, high: Double, soft: Double) -> Data {
        let D = dim, last = D - 1
        let lo = min(low, high), hi = max(low, high)
        let s = max(soft, 0.001)
        let key = [lo, hi, s]
        if let data = luminanceCache[key] { return data }
        var out = [Float](repeating: 0, count: D * D * D * 4)
        for bi in 0..<D {
            for gi in 0..<D {
                for ri in 0..<D {
                    let r = toPerc(Double(ri) / Double(last))
                    let g = toPerc(Double(gi) / Double(last))
                    let b = toPerc(Double(bi) / Double(last))
                    let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
                    let w = min(min((y - (lo - s)) / s, ((hi + s) - y) / s), 1)
                    let wc = min(max(w, 0), 1)
                    let o = (bi * D * D + gi * D + ri) * 4
                    out[o] = Float(wc); out[o + 1] = Float(wc); out[o + 2] = Float(wc); out[o + 3] = 1
                }
            }
        }
        let data = out.withUnsafeBytes { Data($0) }
        luminanceCache[key] = data
        return data
    }
}

// MARK: - 曝光合适度权重（多重曝光融合用，CPU 侧直接用公式，这里只留着常数以便调参）
enum WellExposed {
    static let center = 0.5      // 感知域的中灰
    static let sigma = 0.18
}
