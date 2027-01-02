import Foundation
import CoreImage

struct EditSnapshot: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var created = Date()
    var params: EditParams

    static func uniqueName(_ input: String, among existing: [EditSnapshot]) -> String {
        let trimmed = String(input.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        let names = Set(existing.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        var value = trimmed, i = 2
        while names.contains(value.lowercased()) {
            let suffix = " (\(i))"
            value = String(trimmed.prefix(120 - suffix.count)) + suffix
            i += 1
        }
        return value
    }
}

enum ExportColorSpace: String, Codable, CaseIterable {
    case sRGB, displayP3, adobeRGB
    var label: String {
        switch self {
        case .sRGB: return "sRGB"
        case .displayP3: return "Display P3"
        case .adobeRGB: return "Adobe RGB (1998)"
        }
    }
    var cgColorSpace: CGColorSpace {
        switch self {
        case .sRGB: return Engine.srgb
        case .displayP3: return CGColorSpace(name: CGColorSpace.displayP3) ?? Engine.srgb
        case .adobeRGB: return CGColorSpace(name: CGColorSpace.adobeRGB1998) ?? Engine.srgb
        }
    }
}

/// 一次控制点拖动的会话。
///
/// 拖动过程中蒙版会被不断改写，而 `DragGesture` 给的是「从按下那一刻算起的累计位移」。
/// 如果每次都拿「当前蒙版」去叠加这个累计位移，位移会被反复累加 ——
/// 鼠标拖 120px，控制点能跑 240px 甚至上千 px，参考线看上去就是飘走了。
/// 所以这里固定住「按下点 + 按下那一刻的蒙版」，每次都用绝对坐标重新算。
struct MaskDragSession {
    let start: CGPoint
    let base: Mask

    init(start: CGPoint, base: Mask) {
        self.start = start
        self.base = base
    }

    func updated(_ control: MaskGeometry.Control, to end: CGPoint, size: CGSize,
                 constrained: Bool = false) -> Mask {
        MaskGeometry.dragging(base, control: control, from: start, to: end,
                              size: size, constrained: constrained)
    }
}

/// Geometry is computed in oriented image pixels (y up), not in a square normalized space.
/// The canvas, numeric controls and gesture tests use the same conversions.
enum MaskGeometry {
    enum Control { case move, linearStart, linearEnd, rotate, radialX, radialY, feather }

    // 蒙版参数一律是 Double，而 CGPoint / CGSize 是 CGFloat。两者混算时 cos/sin/atan2
    // 会同时匹配 CoreGraphics 的 CGFloat 版与 _math 的 Double 版，在完整 Xcode SDK 上
    // 会报 “ambiguous use of 'cos'”（命令行工具 SDK 反而能过）。所以本模块内部一律
    // 先转成 Double 计算，只在进出 CG* 的边界上转回 CGFloat。
    static func point(_ x: Double, _ y: Double, size: CGSize) -> CGPoint {
        CGPoint(x: CGFloat(x) * size.width, y: CGFloat(y) * size.height)
    }
    static func center(_ mask: Mask, size: CGSize) -> CGPoint {
        mask.kind == .linear
            ? point((mask.x0 + mask.x1) / 2, (mask.y0 + mask.y1) / 2, size: size)
            : point(mask.x0, mask.y0, size: size)
    }
    static func angle(_ mask: Mask, size: CGSize) -> Double {
        if mask.kind == .radial { return mask.radialAngle }
        return atan2((mask.y1 - mask.y0) * Double(size.height),
                     (mask.x1 - mask.x0) * Double(size.width)) * 180 / Double.pi
    }
    static func width(_ mask: Mask, size: CGSize) -> Double {
        hypot((mask.x1 - mask.x0) * Double(size.width), (mask.y1 - mask.y0) * Double(size.height))
            / max(min(Double(size.width), Double(size.height)), 1)
    }
    static func radii(_ mask: Mask, size: CGSize) -> CGSize {
        let base = max(min(Double(size.width), Double(size.height)), 1)
        let outer = mask.gradientVersion == 1 ? 1 : 1 + mask.feather * 0.5
        return CGSize(width: CGFloat(base * (mask.radiusX ?? mask.radius) * outer),
                      height: CGFloat(base * (mask.radiusY ?? mask.radius) * outer))
    }
    static func innerRatio(_ mask: Mask) -> Double {
        mask.gradientVersion == 1 ? 1 - mask.feather : (1 - mask.feather) / (1 + mask.feather * 0.5)
    }
    /// Convert a legacy circle only on explicit geometry editing, preserving its inner/outer edges.
    static func ellipse(_ mask: Mask) -> Mask {
        guard mask.gradientVersion != 1 else { return mask }
        var result = mask
        let outer = 1 + mask.feather * 0.5
        result.radiusX = mask.radius * outer
        result.radiusY = mask.radius * outer
        result.feather = 1 - (1 - mask.feather) / outer
        result.gradientVersion = 1
        return result
    }
    static func rotatedPoint(center: CGPoint, x: Double, y: Double, angle: Double) -> CGPoint {
        let a = angle * Double.pi / 180
        return CGPoint(x: center.x + CGFloat(x * cos(a) - y * sin(a)),
                       y: center.y + CGFloat(x * sin(a) + y * cos(a)))
    }
    static func settingLinear(_ mask: Mask, width: Double? = nil, angle: Double? = nil,
                              size: CGSize) -> Mask {
        var result = mask
        let c = center(mask, size: size)
        let a = (angle ?? Self.angle(mask, size: size)) * Double.pi / 180
        let short = min(Double(size.width), Double(size.height))
        let half = max(0.003, width ?? Self.width(mask, size: size)) * short / 2
        result.x0 = (Double(c.x) - half * cos(a)) / Double(size.width)
        result.y0 = (Double(c.y) - half * sin(a)) / Double(size.height)
        result.x1 = (Double(c.x) + half * cos(a)) / Double(size.width)
        result.y1 = (Double(c.y) + half * sin(a)) / Double(size.height)
        return result
    }
    private static func imagePoint(_ p: CGPoint, size: CGSize) -> CGPoint {
        CGPoint(x: p.x, y: size.height - p.y)
    }

    static func drawing(_ original: Mask, from start: CGPoint, to end: CGPoint,
                        size: CGSize, constrained: Bool = false) -> Mask {
        let start = imagePoint(start, size: size)
        let end = imagePoint(end, size: size)
        var result = original
        result.gradientVersion = 1
        let w = Double(size.width), h = Double(size.height)
        if original.kind == .linear {
            var dx = Double(end.x - start.x), dy = Double(end.y - start.y)
            if constrained {
                let length = hypot(dx, dy)
                let snap = (atan2(dy, dx) / (Double.pi / 4)).rounded() * (Double.pi / 4)
                dx = cos(snap) * length; dy = sin(snap) * length
            }
            result.x0 = Double(start.x) / w; result.y0 = Double(start.y) / h
            result.x1 = (Double(start.x) + dx) / w; result.y1 = (Double(start.y) + dy) / h
        } else {
            result.x0 = Double(start.x) / w; result.y0 = Double(start.y) / h
            let base = min(w, h)
            var rx = abs(Double(end.x - start.x)) / base, ry = abs(Double(end.y - start.y)) / base
            if constrained { rx = max(rx, ry); ry = rx }
            result.radiusX = min(max(rx, 0.003), 4)
            result.radiusY = min(max(ry, 0.003), 4)
            result.radialAngle = 0
        }
        return result
    }
    static func dragging(_ original: Mask, control: Control, from start: CGPoint, to end: CGPoint,
                         size: CGSize, constrained: Bool = false) -> Mask {
        let start = imagePoint(start, size: size)
        let end = imagePoint(end, size: size)
        var result = original
        // 手势坐标来自 CGPoint（CGFloat），蒙版参数一律是 Double。两边混算时 cos/sin 会同时
        // 匹配 CoreGraphics 的 CGFloat 版和 _math 的 Double 版，在完整 Xcode SDK 上会报
        // “ambiguous use of 'cos'”。所以这里先把像素量统一转成 Double 再算。
        let dx = Double(end.x - start.x), dy = Double(end.y - start.y)
        let c = center(original, size: size)
        switch control {
        case .move:
            // Keep the shape intact at image edges; bounded off-canvas centers are useful for vignettes.
            let tx = min(max(dx / Double(size.width), -2 - original.x0), 3 - original.x0)
            let ty = min(max(dy / Double(size.height), -2 - original.y0), 3 - original.y0)
            result.x0 += tx; result.y0 += ty
            if original.kind == .linear { result.x1 += tx; result.y1 += ty }
        case .linearStart, .linearEnd:
            let a = angle(original, size: size) * Double.pi / 180
            let projection = dx * cos(a) + dy * sin(a)
            let shiftX = projection * cos(a) / Double(size.width)
            let shiftY = projection * sin(a) / Double(size.height)
            if control == .linearStart { result.x0 += shiftX; result.y0 += shiftY }
            else { result.x1 += shiftX; result.y1 += shiftY }
            if width(result, size: size) < 0.003 { return original }
        case .rotate:
            let initial = atan2(Double(start.y - c.y), Double(start.x - c.x))
            let current = atan2(Double(end.y - c.y), Double(end.x - c.x))
            // 径向蒙版的旋转柄在画布坐标（Y 向下），而 radialAngle 是图像坐标（Y 向上）。
            // 因此画布里的顺时针拖动对应图像角度的负增量，取反后才会和鼠标方向一致。
            let delta = original.kind == .radial ? initial - current : current - initial
            var degrees = angle(original, size: size) + delta * 180 / Double.pi
            if constrained { degrees = (degrees / 15).rounded() * 15 }
            if original.kind == .linear { result = settingLinear(original, angle: degrees, size: size) }
            else { result = ellipse(original); result.radialAngle = degrees }
        case .radialX, .radialY, .feather:
            result = ellipse(original)
            let a = -result.radialAngle * Double.pi / 180
            let ex = Double(end.x - c.x), ey = Double(end.y - c.y)
            let lx = ex * cos(a) + ey * sin(a)
            let ly = -ex * sin(a) + ey * cos(a)
            let base = Double(min(size.width, size.height))
            if control == .radialX { result.radiusX = min(max(abs(lx) / base, 0.003), 4) }
            if control == .radialY { result.radiusY = min(max(abs(ly) / base, 0.003), 4) }
            if constrained, control != .feather {
                let radius = control == .radialX ? result.radiusX : result.radiusY
                result.radiusX = radius; result.radiusY = radius
            }
            if control == .feather {
                let rx = max((result.radiusX ?? result.radius) * base, 1)
                let ry = max((result.radiusY ?? result.radius) * base, 1)
                result.feather = min(max(1 - hypot(lx / rx, ly / ry), 0), 1)
            }
        }
        return result
    }
}

enum MaskTool: String, CaseIterable {
    case position, paint, erase
    var symbol: String {
        switch self {
        case .position: return "move.3d"
        case .paint: return "paintbrush.pointed"
        case .erase: return "eraser"
        }
    }
    var label: String {
        switch self {
        case .position: return "定位与取样"
        case .paint: return "添加选区"
        case .erase: return "擦除选区"
        }
    }
}

enum EditGroup: String, CaseIterable, Identifiable {
    case rawPipeline, whiteBalance, tone, color, detail, portrait, effects, lens, geometry, retouch, masks
    var id: Self { self }
    static let defaults: Set<EditGroup> = [.rawPipeline, .whiteBalance, .tone, .color, .detail, .portrait, .effects, .lens]
    var label: String {
        switch self {
        case .rawPipeline: return "RAW 解码与 OpenDRT"
        case .whiteBalance: return "白平衡"
        case .tone: return "曝光与明暗"
        case .color: return "曲线、色彩与胶片"
        case .detail: return "锐化与降噪"
        case .portrait: return "人像精修"
        case .effects: return "颗粒、暗角与光晕"
        case .lens: return "镜头校正"
        case .geometry: return "裁剪、旋转与透视"
        case .retouch: return "污点修复与消除"
        case .masks: return "局部蒙版与散景"
        }
    }

    static func applying(_ source: EditParams, to target: EditParams, groups: Set<EditGroup>) -> EditParams {
        var p = target
        if groups.contains(.rawPipeline) {
            p.rawDecoderMode = source.rawDecoderMode
            p.libRawHighlightMode = source.libRawHighlightMode
            p.colorScience = source.colorScience
            p.drtLook = source.drtLook
            p.drtContrast = source.drtContrast
            p.drtFlare = source.drtFlare
            p.drtHighlightDesat = source.drtHighlightDesat
            p.drtPeakNits = source.drtPeakNits
        }
        if groups.contains(.whiteBalance) {
            p.temperature = source.temperature; p.tint = source.tint
            p.whiteBalanceGains = source.whiteBalanceGains
        }
        if groups.contains(.tone) {
            p.exposure = source.exposure; p.contrast = source.contrast
            p.contrastPivot = source.contrastPivot; p.highlightRolloff = source.highlightRolloff
            p.highlights = source.highlights; p.shadows = source.shadows
            p.whites = source.whites; p.blacks = source.blacks
            p.clarity = source.clarity; p.texture = source.texture; p.dehaze = source.dehaze
            p.hdrMode = source.hdrMode; p.hdrLimit = source.hdrLimit
        }
        if groups.contains(.color) {
            p.vibrance = source.vibrance; p.saturation = source.saturation
            p.curve = source.curve; p.parametricCurve = source.parametricCurve; p.lumaCurve = source.lumaCurve
            p.curveR = source.curveR; p.curveG = source.curveG; p.curveB = source.curveB
            p.refineSat = source.refineSat; p.hsl = source.hsl
            p.pointColors = source.pointColors
            p.gradeShadow = source.gradeShadow; p.gradeMid = source.gradeMid; p.gradeHigh = source.gradeHigh
            p.gradeGlobal = source.gradeGlobal
            p.gradeBlend = source.gradeBlend; p.gradeBalance = source.gradeBalance
            p.mono = source.mono; p.monoRed = source.monoRed; p.monoGreen = source.monoGreen; p.monoBlue = source.monoBlue
            p.grayMixer = source.grayMixer
            p.primRed = source.primRed; p.primGreen = source.primGreen; p.primBlue = source.primBlue
            p.calibShadowTint = source.calibShadowTint
            p.cameraProfileName = source.cameraProfileName; p.cameraProfileAmount = source.cameraProfileAmount
            p.adobeLook = source.adobeLook
            p.lrCompatibleTone = source.lrCompatibleTone
            p.clutName = source.clutName; p.clutStrength = source.clutStrength
            p.clutHighlightProtect = source.clutHighlightProtect
            p.filmPrintPreset = source.filmPrintPreset
            p.filmPrintStrength = source.filmPrintStrength
            p.filmPrintLatitude = source.filmPrintLatitude
            p.filmPrintDIR = source.filmPrintDIR
            p.filmPrintPreFlash = source.filmPrintPreFlash
            p.filmPrintWarmth = source.filmPrintWarmth
        }
        if groups.contains(.detail) {
            p.sharpen = source.sharpen; p.sharpenRadius = source.sharpenRadius
            p.sharpenDetail = source.sharpenDetail; p.sharpenMask = source.sharpenMask
            p.denoise = source.denoise; p.denoiseColor = source.denoiseColor
            p.aiDenoise = source.aiDenoise; p.aiDenoiseDetail = source.aiDenoiseDetail
            p.superResolution = source.superResolution
        }
        if groups.contains(.portrait) {
            p.portrait = source.portrait
        }
        if groups.contains(.effects) {
            p.grain = source.grain; p.grainSize = source.grainSize; p.grainRoughness = source.grainRoughness
            p.vignette = source.vignette; p.vignetteStart = source.vignetteStart
            p.halation = source.halation; p.halationRadius = source.halationRadius; p.halationThreshold = source.halationThreshold
        }
        if groups.contains(.lens) {
            p.lensCorrection = source.lensCorrection
            p.rawEmbeddedLensCorrection = source.rawEmbeddedLensCorrection
            p.caAmount = source.caAmount; p.purpleFringe = source.purpleFringe
        }
        if groups.contains(.geometry) {
            p.rotation = source.rotation; p.flipped = source.flipped; p.straighten = source.straighten
            p.cropX = source.cropX; p.cropY = source.cropY; p.cropW = source.cropW; p.cropH = source.cropH
            p.perspectiveAuto = source.perspectiveAuto; p.perspectiveV = source.perspectiveV; p.perspectiveH = source.perspectiveH
            p.uprightGuides = source.uprightGuides; p.uprightConstrainCrop = source.uprightConstrainCrop
        }
        if groups.contains(.retouch) {
            p.retouchSpots = source.retouchSpots.map { original in
                var spot = original
                spot.id = UUID()
                return spot
            }
        }
        if groups.contains(.masks) {
            p.masks = source.masks.map { original in
                var mask = original
                mask.id = UUID()
                mask.components = mask.components.map { comp in
                    var copy = comp
                    copy.id = UUID()
                    return copy
                }
                return mask
            }
            p.bokehAmount = source.bokehAmount
            p.bokehFocusDepth = source.bokehFocusDepth
            p.bokehFocusRange = source.bokehFocusRange
            p.bokehBlades = source.bokehBlades
            p.bokehHighlightBoost = source.bokehHighlightBoost
            p.bokehCatEye = source.bokehCatEye
            p.bokehAutoDepth = source.bokehAutoDepth
        }
        return p
    }
}

struct SyncTarget: Hashable, Sendable {
    let url: URL
    let copyID: UUID?
    let cameraModel: String?

    struct Identity: Hashable, Sendable {
        let url: URL
        let copyID: UUID?
    }
    var identity: Identity { Identity(url: url, copyID: copyID) }

    static func unique(_ targets: [SyncTarget]) -> [SyncTarget] {
        var seen = Set<Identity>()
        return targets.filter { seen.insert($0.identity).inserted }
    }

    init(_ url: URL, copyID: UUID? = nil, cameraModel: String? = nil) {
        self.url = url; self.copyID = copyID; self.cameraModel = cameraModel
    }
}

struct BatchAIOutcome: Sendable {
    let target: SyncTarget
    let solvedParams: EditParams?
    let errorMessage: String?
    var expectedParams: EditParams?
    var sourceIdentity: String?
    var styleProof: StyleApplicationProof?
}

struct BatchEditResult: Sendable {
    var badges: [SyncTarget.Identity: Bool] = [:]
    var succeeded: [URL] = []
    var failures: [String] = []
    var unchanged: [URL] = []
    var xmpSyncedURLs: [URL] = []
    var xmpFailedURLs: [URL] = []
    var xmpFailures: [String] = []
}

enum BatchEditor {
    static func apply(_ params: EditParams, to urls: [URL], groups: Set<EditGroup>, autoSyncXMP: Bool = false, snapshotLabel: String = "批量同步前") -> BatchEditResult {
        apply(params, targets: urls.map { SyncTarget($0) }, groups: groups, autoSyncXMP: autoSyncXMP, snapshotLabel: snapshotLabel)
    }
    static func apply(_ params: EditParams, targets: [SyncTarget], groups: Set<EditGroup>, autoSyncXMP: Bool = false,
                      snapshotLabel: String = "批量同步前", cancellation: WorkspaceCancellation? = nil,
                      progress: (Int) -> Void = { _ in }) -> BatchEditResult {
        var result = BatchEditResult()
        guard !groups.isEmpty else { return result }
        var siblingIndex = XMPSidecar.SiblingIndex()
        var last = ProcessInfo.processInfo.systemUptime
        for (index, target) in targets.enumerated() {
            if cancellation?.cancelled == true || Task.isCancelled { break }
            defer {
                let now = ProcessInfo.processInfo.systemUptime
                if now - last >= 0.08 || index + 1 == targets.count {
                    progress(index + 1)
                    last = now
                }
            }
            let url = target.url
            do {
                try SidecarStore.withWriteLock {
                    let change: (Sidecar, Bool)? = try SidecarStore.editingTransaction(for: url, cameraModel: target.cameraModel) { original in
                        var sidecar = original
                        if let id = target.copyID {
                            guard let index = sidecar.virtualCopies.firstIndex(where: { $0.id == id }) else {
                                throw CocoaError(.fileReadNoSuchFile)
                            }
                            var copy = sidecar.virtualCopies[index]
                            let next = EditGroup.applying(params, to: copy.params, groups: groups)
                            guard next != copy.params else { return (nil, nil) }
                            let name = EditSnapshot.uniqueName(L10n.tr(snapshotLabel), among: copy.snapshots)
                            copy.snapshots.append(EditSnapshot(name: name, params: copy.params))
                            copy.params = next
                            sidecar.virtualCopies[index] = copy
                            return (sidecar, (sidecar, next != EditParams()))
                        } else {
                            let next = EditGroup.applying(params, to: sidecar.params, groups: groups)
                            guard next != sidecar.params else { return (nil, nil) }
                            let name = EditSnapshot.uniqueName(L10n.tr(snapshotLabel), among: sidecar.snapshots)
                            sidecar.snapshots.append(EditSnapshot(name: name, params: sidecar.params))
                            sidecar.params = next
                            return (sidecar, (sidecar, next != EditParams()))
                        }
                    }
                    guard let (sidecar, hasEdits) = change else { result.unchanged.append(url); return }
                    result.badges[target.identity] = hasEdits
                    result.succeeded.append(url)
                    if autoSyncXMP && target.copyID == nil {
                        do {
                            try XMPSidecar.write(sidecar, for: url, sharedStem: siblingIndex.hasSibling(url))
                            result.xmpSyncedURLs.append(url)
                        } catch {
                            result.xmpFailedURLs.append(url)
                            result.xmpFailures.append("\(url.lastPathComponent)：本地编辑已保存，XMP 同步失败：\(error.localizedDescription)")
                        }
                    }
                }
            } catch {
                result.failures.append("\(url.lastPathComponent)：\(error.localizedDescription)")
            }
        }
        return result
    }
}

extension Engine {
    /// Coordinates are normalized in the oriented, geometrically corrected image, with y pointing up.
    static func sampledWhiteBalance(_ source: CIImage, params: EditParams, point: CGPoint) -> [Double]? {
        let image = geometry(source, params)
        let e = image.extent
        guard !e.isEmpty, point.x >= 0, point.x <= 1, point.y >= 0, point.y <= 1 else { return nil }
        let radius = max(2, min(e.width, e.height) * 0.004)
        let region = CGRect(x: e.minX + point.x * e.width - radius,
                            y: e.minY + point.y * e.height - radius,
                            width: radius * 2, height: radius * 2).intersection(e)
        let average = image.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: region)])
        var rgba = [Float](repeating: 0, count: 4)
        ctx.render(average, toBitmap: &rgba, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                   format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB) ?? Engine.srgb)
        let rgb = rgba.prefix(3).map(Double.init)
        guard rgb.allSatisfy({ $0.isFinite && $0 > 0.005 && $0 < 0.98 }) else { return nil }
        let luminance = rgb[0] * 0.2126 + rgb[1] * 0.7152 + rgb[2] * 0.0722
        let gains = rgb.map { luminance / $0 }
        guard gains.allSatisfy({ (0.125...8).contains($0) }) else { return nil }
        return gains
    }
}

#if !PHOS_TESTING || PHOS_APP_TESTING
@MainActor
extension AppState {
    func recomputeMask(_ id: UUID) {
        guard let index = params.masks.firstIndex(where: { $0.id == id }) else { return }
        var next = params
        next.masks[index].id = UUID()
        Engine.invalidateAIMask(id: id)
        commit(next)
        selectedMask = next.masks[index].id
    }

    func copyAdjustments() {
        parameterNudge.flushPendingCommit()
        guard let cur = visibleCurrentPhoto, loadedPhotoID == cur.id,
              !sidecarReadFailed, !syncRunning, cropSession == nil else {
            status = L10n.tr("当前照片无法作为调整来源，已保留上次复制的调整。")
            return
        }
        copiedParams = params
        copiedName = cur.sourceDisplayName
        status = "已复制 \(copiedName) 的调整"
        parameterNudge.showBriefMessage(title: L10n.tr("复制调整"), detail: copiedName)
    }

    func copyAdjustments(forAnchor anchorID: UUID) {
        if anchorID == current?.id {
            copyAdjustments()
            return
        }
        guard !syncRunning, cropSession == nil,
              let item = libraryItem(id: anchorID) else {
            status = L10n.tr("当前照片无法作为调整来源，已保留上次复制的调整。")
            return
        }
        if let cur = current, Self.canonicalPathKey(cur.url) == Self.canonicalPathKey(item.url) {
            parameterNudge.flushPendingCommit()
            _ = saveCurrent()
        }
        do {
            let stored = try SidecarStore.read(for: item.url)
            let xmpFallback = stored == nil ? XMPSidecar.read(for: item.url)?.toSidecar(cameraModel: item.cameraModel) : nil
            let record = stored ?? xmpFallback
            let resolvedParams: EditParams
            if let vcID = item.virtualCopyID {
                guard let copy = record?.virtualCopies.first(where: { $0.id == vcID }) else {
                    status = L10n.tr("当前照片无法作为调整来源，已保留上次复制的调整。")
                    return
                }
                resolvedParams = copy.params
            } else {
                resolvedParams = record?.params ?? EditParams()
            }
            copiedParams = resolvedParams
            copiedName = item.sourceDisplayName
            status = "已复制 \(copiedName) 的调整"
            parameterNudge.showBriefMessage(title: L10n.tr("复制调整"), detail: copiedName)
        } catch {
            status = L10n.tr("当前照片无法作为调整来源，已保留上次复制的调整。")
        }
    }

    var pasteTargetPhotos: [PhotoItem] {
        guard !isSourceProtected else { return [] }
        let base: [PhotoItem]
        if !selectedPhotos.isEmpty {
            base = visibleSelectedPhotos
        } else {
            base = visibleCurrentPhoto.map { [$0] } ?? []
        }
        return base.filter { !(sidecarReadFailed && $0.url == current?.url) }
    }

    var canPasteAdjustments: Bool {
        guard copiedParams != nil, !jobRunning, !syncRunning, cropSession == nil, !isSourceProtected else {
            return false
        }
        let targets = pasteTargetPhotos
        guard !targets.isEmpty else { return false }
        if targets.count == 1, targets[0].id == current?.id, editingLocked {
            return false
        }
        return true
    }

    func pasteAdjustments() {
        pasteAdjustments(to: nil, allGroups: false)
    }

    func pasteAllAdjustments() {
        pasteAdjustments(to: nil, allGroups: true)
    }

    func pasteAdjustments(to explicitTargets: [PhotoItem]?, allGroups: Bool) {
        let actionTitle = allGroups ? L10n.tr("粘贴全部调整") : L10n.tr("粘贴调整")
        guard let copied = copiedParams else {
            status = "暂无可粘贴的调整参数，请先复制调整"
            parameterNudge.showBriefMessage(title: actionTitle, detail: L10n.tr("请先复制参数"))
            return
        }
        if explicitTargets == nil,
           !selectedPhotos.isEmpty,
           visibleSelectedPhotos.isEmpty,
           hiddenSelectedPhotoCount > 0 {
            status = L10n.tr("当前勾选的照片已被筛选隐藏，请先清除筛选或重新选择")
            parameterNudge.showBriefMessage(title: actionTitle, detail: L10n.tr("勾选项已被筛选隐藏"))
            return
        }
        let resolvedTargets: [PhotoItem]
        if let explicitTargets {
            resolvedTargets = explicitTargets.filter { !(sidecarReadFailed && $0.url == current?.url) }
        } else {
            resolvedTargets = pasteTargetPhotos
        }
        guard !resolvedTargets.isEmpty, !jobRunning, !syncRunning, cropSession == nil, !isSourceProtected else {
            return
        }
        let groups: Set<EditGroup> = allGroups ? Set(EditGroup.allCases) : EditGroup.defaults
        if resolvedTargets.count == 1, resolvedTargets[0].id == current?.id, source != nil {
            guard !sidecarReadFailed, requireWritableCurrent() else { return }
            parameterNudge.flushPendingCommit()
            let next = EditGroup.applying(copied, to: params, groups: groups)
            clearAutoTone()
            guard commit(next, label: L10n.tr("粘贴调整")) else { return }
            if allGroups {
                status = "已粘贴 \(copiedName) 的全部调整参数（含裁切与局部蒙版）"
                parameterNudge.showBriefMessage(title: L10n.tr("粘贴全部调整"), detail: copiedName)
            } else {
                status = "已粘贴 \(copiedName) 的调色与管线参数（保留裁切、污点与局部蒙版）"
                parameterNudge.showBriefMessage(title: L10n.tr("粘贴调整"), detail: L10n.tr("已应用调色参数（保留裁切）"))
            }
            return
        }
        let syncTargets = resolvedTargets.map {
            SyncTarget($0.url, copyID: $0.virtualCopyID, cameraModel: $0.cameraModel)
        }
        startSynchronize(
            copied,
            targets: syncTargets,
            groups: groups,
            usingCopied: true,
            snapshotLabel: "粘贴调整前",
            pasteMode: true
        )
    }

    func applyQuickPreset(index: Int) {
        guard source != nil, !syncRunning else { return }
        let list = WorkspacePresetPolicy.sorted(loadPresets())
        guard list.indices.contains(index) else {
            status = "第 \(index + 1) 个预设不存在"
            parameterNudge.showBriefMessage(title: L10n.tr("预设"), detail: L10n.tr("未设置第 \(index + 1) 项"))
            return
        }
        let preset = list[index]
        guard applyAdjustmentPreset(preset) else { return }
        let title = preset.builtin ? L10n.tr(preset.name) : preset.name
        status = "已应用预设：\(title)"
        parameterNudge.showBriefMessage(title: L10n.tr("应用预设"), detail: title)
    }

    /// X04：菜单预测文案 —— 与「按上次设置快速导出」实际落盘使用的是同一份设置与目录。
    var lastExportDestinationSummary: String {
        let s = exportSettings
        let size = s.maxLongEdge > 0 ? "\(s.maxLongEdge)px" : L10n.tr("原尺寸")
        let privacy: String
        if !s.preserveMetadata { privacy = L10n.tr("不保留元数据") }
        else if s.stripGPS { privacy = L10n.tr("移除 GPS") }
        else { privacy = L10n.tr("保留 GPS") }
        return "→ \(ExportPaths.defaultDir.path) · \(s.format.uppercased()) · \(size) · \(privacy)"
    }

    func exportCurrentWithLastSettings() {
        guard source != nil, !jobRunning, let item = current else { return }
        parameterNudge.flushPendingCommit()
        #if !PHOS_TESTING && !PHOS_APP_TESTING && !PHOS_QA
        if !ExportSettingsStore.hasSavedSettings() {
            status = "尚未保存过导出配置，请先确认导出设置"
            showExport = true
            return
        }
        #endif
        if let preflightError = ExportPreflightValidator.validate(exportSettings, cutout: false) {
            workflowError = preflightError
            status = "快速导出失败：\(preflightError)"
            return
        }
        let dir = ExportPaths.defaultDir
        guard requireWritableDestination(dir) else { return }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            workflowError = "无法创建导出目录：\n\(error.localizedDescription)"
            return
        }
        let baseName = Self.suggestedExportBaseName(for: item)
        let ext = exportSettings.canonicalFileExtension
        var candidate = dir.appendingPathComponent("\(baseName).\(ext)")
        var seq = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(baseName)-\(seq).\(ext)")
            seq += 1
        }
        exportCurrent(to: candidate, quick: true)
    }

    func runAutoWhiteBalance() {
        guard let source, !whiteBalanceRunning, !autoRunning, !syncRunning, !cropMode, !editingLocked else { return }
        parameterNudge.flushPendingCommit()
        let captured = params, photoID = current?.id
        whiteBalanceRunning = true
        status = "正在自动校正白平衡…"
        Task {
            let gains = await Task.detached(priority: .userInitiated) {
                autoreleasepool {
                    let guess = SceneClassifier.classify(source)
                    return AutoTone.analyze(source, params: captured, scene: guess).gains
                }
            }.value
            whiteBalanceRunning = false
            guard photoID == current?.id, params == captured, !cropMode, !syncRunning, !sidecarReadFailed else {
                if status == "正在自动校正白平衡…" {
                    status = L10n.tr("照片或调整已变化，未套用白平衡。可重新运行自动白平衡。")
                }
                return
            }
            guard gains.count == 3, gains != [1, 1, 1] else {
                status = "当前白平衡已接近中性"
                parameterNudge.showBriefMessage(title: L10n.tr("自动白平衡"), detail: L10n.tr("已接近中性"))
                return
            }
            var next = captured
            next.whiteBalanceGains = gains
            next.temperature = 0; next.tint = 0
            guard commit(next, label: L10n.tr("自动白平衡")) else { return }
            status = "已自动校正白平衡"
            parameterNudge.showBriefMessage(title: L10n.tr("自动白平衡"), detail: L10n.tr("已校正"))
        }
    }

    func synchronize(_ parameters: EditParams, to urls: [URL], groups: Set<EditGroup>) async {
        await synchronize(parameters, targets: urls.map { SyncTarget($0) }, groups: groups)
    }

    var canOfferSync: Bool {
        guard !jobRunning, cropSession == nil else { return false }
        return (source != nil && !syncTargets(useCopied: false).isEmpty)
            || (copiedParams != nil && !syncTargets(useCopied: true).isEmpty)
    }

    var syncHelpText: String {
        if isSourceProtected { return protectedSourceHint }
        let targets = syncTargets(useCopied: false)
        if !targets.isEmpty && source != nil {
            return String(format: L10n.tr("同步到 %d 张照片…"), targets.count)
        }
        if copiedParams != nil && !syncTargets(useCopied: true).isEmpty {
            return L10n.tr("同步已复制的调整…")
        }
        return L10n.tr(sidecarReadFailed ? "只读照片不能作为同步来源" : "请勾选当前照片以外的同步目标")
    }

    func syncTargets(useCopied: Bool) -> [SyncTarget] {
        if isSourceProtected || (!useCopied && sidecarReadFailed) { return [] }
        return visibleSelectedPhotos.filter { (useCopied || $0.id != current?.id) && !(sidecarReadFailed && $0.url == current?.url) }
            .map { SyncTarget($0.url, copyID: $0.virtualCopyID, cameraModel: $0.cameraModel) }
    }

    func startSynchronize(_ parameters: EditParams, targets: [SyncTarget], groups: Set<EditGroup>, usingCopied: Bool = false, snapshotLabel: String = "批量同步前", pasteMode: Bool = false) {
        guard !jobRunning, batchTask == nil else { return }
        batchTask = Task { [weak self] in
            await self?.synchronize(parameters, targets: targets, groups: groups, usingCopied: usingCopied, snapshotLabel: snapshotLabel, pasteMode: pasteMode)
        }
    }

    func synchronize(_ parameters: EditParams, targets: [SyncTarget], groups: Set<EditGroup>, usingCopied: Bool = false, snapshotLabel: String = "批量同步前", pasteMode: Bool = false) async {
        guard !sidecarReadFailed || (usingCopied && parameters == copiedParams) else {
            status = L10n.tr("只读照片不能作为同步来源")
            return
        }
        guard !jobRunning, cropSession == nil, !groups.isEmpty, !targets.isEmpty,
              requireWritablePhotos(targets.lazy.map(\.url)) else { return }
        parameterNudge.flushPendingCommit()
        parameterEdits.finishCurrent()
        guard saveCurrent() else { return }
        let cancellation = WorkspaceCancellation(); jobCancellation = cancellation; jobFailures = []
        syncRunning = true; syncProgress = 0
        status = pasteMode ? "粘贴调整 0/\(targets.count) 张…" : "同步调整 0/\(targets.count) 张…"
        defer { syncRunning = false; jobCancellation = nil; batchTask = nil }
        let syncXMP = autoSyncXMP
        let owner = AppProgressOwner(self)
        let worker = Task.detached(priority: .userInitiated) {
            BatchEditor.apply(parameters, targets: targets, groups: groups, autoSyncXMP: syncXMP,
                              snapshotLabel: snapshotLabel, cancellation: cancellation) { completed in
                Task { @MainActor in
                    guard let state = owner.value, state.jobCancellation === cancellation,
                          !cancellation.cancelled else { return }
                    state.syncProgress = Double(completed) / Double(targets.count)
                    state.status = pasteMode ? "粘贴调整 \(completed)/\(targets.count) 张" : "同步调整 \(completed)/\(targets.count) 张"
                }
            }
        }
        let result = await withTaskCancellationHandler { await worker.value } onCancel: {
            cancellation.cancel()
            worker.cancel()
        }
        syncProgress = Double(result.succeeded.count + result.unchanged.count + result.failures.count) / Double(targets.count)
        applyBatchEditBadges(result.badges)
        let failed = Set(result.xmpFailedURLs)
        pendingXMPWrites.formUnion(failed)
        for url in result.xmpSyncedURLs where !failed.contains(url) { pendingXMPWrites.remove(url) }
        let combinedFailures = result.failures + result.xmpFailures
        jobFailures = combinedFailures
        let cancelled = cancellation.cancelled || Task.isCancelled
        var summary = cancelled ? ((pasteMode ? L10n.tr("粘贴已取消") : L10n.tr("同步已取消")) + " · ") : ""
        summary += String(format: pasteMode ? L10n.tr("已粘贴到 %d 张，失败 %d 张") : L10n.tr("已同步 %d 张，失败 %d 张"), result.succeeded.count, result.failures.count)
        if !result.unchanged.isEmpty { summary += String(format: L10n.tr("，%d 张无变化"), result.unchanged.count) }
        if !result.xmpFailures.isEmpty { summary += String(format: L10n.tr("，%d 张 XMP 待重试"), result.xmpFailures.count) }
        status = summary
        if pasteMode {
            parameterNudge.showBriefMessage(title: L10n.tr("粘贴调整"), detail: String(format: L10n.tr("已粘贴到 %d 张"), result.succeeded.count))
        }
        if !combinedFailures.isEmpty { workflowError = combinedFailures.joined(separator: "\n") }
    }

    func createSnapshot(name: String) {
        guard requireWritableCurrent() else { return }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard source != nil, !sidecarReadFailed, !name.isEmpty else { return }
        snapshots.append(EditSnapshot(name: EditSnapshot.uniqueName(name, among: snapshots), params: params))
        if !saveCurrent() { snapshots.removeLast() }
    }

    func renameSnapshot(_ id: UUID, name: String) {
        guard requireWritableCurrent() else { return }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sidecarReadFailed, !name.isEmpty, let index = snapshots.firstIndex(where: { $0.id == id }) else { return }
        let previous = snapshots[index].name
        snapshots[index].name = String(name.prefix(120))
        if !saveCurrent() { snapshots[index].name = previous }
    }

    func deleteSnapshot(_ id: UUID) {
        guard requireWritableCurrent() else { return }
        guard !sidecarReadFailed else { return }
        let previous = snapshots
        snapshots.removeAll { $0.id == id }
        if !saveCurrent() { snapshots = previous }
    }

    func restoreSnapshot(_ id: UUID) {
        guard requireWritableCurrent() else { return }
        guard let snapshot = snapshots.first(where: { $0.id == id }) else { return }
        selectedMask = nil
        clearAutoTone()
        guard commit(snapshot.params, label: L10n.tr("恢复快照")) else { return }
        reconcileSelectionWithCurrentParams()
        status = "已恢复快照：\(snapshot.name)"
    }

    func sampleWhiteBalance(at point: CGPoint) {
        guard let source, !whiteBalanceRunning, !previewing else { return }
        let captured = params, photoID = current?.id
        whiteBalanceRunning = true
        whiteBalancePicker = false
        Task {
            let gains = await Task.detached(priority: .userInitiated) {
                autoreleasepool { Engine.sampledWhiteBalance(source, params: captured, point: point) }
            }.value
            whiteBalanceRunning = false
            guard photoID == current?.id, params == captured else { return }
            guard let gains else {
                status = "取样无效：请避开过曝、纯黑和强烈彩色区域"
                return
            }
            var next = captured
            next.whiteBalanceGains = gains
            next.temperature = 0; next.tint = 0
            commit(next)
            status = "已按灰点校正白平衡"
        }
    }

    // MARK: - 自动影调

    /// 一键自动：识别场景 + 分析画面，把建议的影调参数套上去。
    /// 结果走 commit 进历史栈，随时可以撤销。
    ///
    /// - Parameter forcedScene: 传了就跳过识别，直接按指定题材走。
    ///   UI 上那个场景菜单用它 —— 识别错了用户能自己纠正。
    func runAutoTone(forcedScene: PhotoScene? = nil, forcedNeuralStyle: AestheticBaseStyle? = nil) {
        guard let source, !autoRunning, !syncRunning, !cropMode, requireWritableCurrent() else { return }
        parameterNudge.flushPendingCommit()
        parameterEdits.finishCurrent()
        let captured = params, photoID = current?.id
        let requestID = UUID()
        autoToneRequestID = requestID
        let previousSolution = autoSolution
        let previousStrength = autoStrength
        let previousPreWB = autoPreWBGains
        let previousAppliedWB = autoAppliedWBGains
        let priorBase = neuralAutoBaseline
        let priorTarget = neuralAutoTarget
        let priorApplied = neuralAutoLastApplied
        func removingPreviousAdjustment(from value: EditParams) -> EditParams {
            if let priorBase, let priorTarget {
                return NeuralAestheticEngine.applyStrength(0, from: previousStrength, baseline: priorBase,
                    target: priorTarget, onto: value, lastApplied: priorApplied)
            }
            if let previousSolution, previousStrength > 0.001 {
                let solution = previousSolution.filteringUserEdits(from: captured, to: value)
                let undoWB = previousAppliedWB != nil && value.whiteBalanceGains == previousAppliedWB
                var result = AutoTone.apply(solution, to: value, strength: -previousStrength, modifyWhiteBalance: undoWB)
                if undoWB, let previousPreWB { result.whiteBalanceGains = previousPreWB }
                return result
            }
            return value
        }
        let original = removingPreviousAdjustment(from: captured)
        let exifHints = current.map {
            PhotoEXIFHints(iso: $0.iso, focalLength: $0.focalLength, aperture: $0.aperture,
                           cameraModel: $0.cameraModel, isRAW: PhotoEXIFHints.isRawURL($0.url))
        }
        if forcedScene == nil, NeuralAestheticEngine.shared.isModelInstalled {
            let requestedStyle = forcedNeuralStyle ?? neuralAutoStyle ?? .auto
            let cleanStart = NeuralAestheticEngine.resetNeuralManagedFields(in: original)
            autoRunning = true
            status = L10n.tr("正在通过 AI 审美底座智能初修…")
            Task {
                let outcome = await Task.detached(priority: .userInitiated) {
                    autoreleasepool { () -> (NeuralAestheticPrediction?, AutoTone.Solution, SceneGuess) in
                        if let pred = NeuralAestheticEngine.shared.predict(
                            for: source,
                            base: cleanStart,
                            exif: exifHints,
                            style: requestedStyle,
                            strength: 1.0
                        ) {
                            return (pred, AutoTone.Solution(), SceneGuess(scene: .other, confidence: 0))
                        }
                        let guess = SceneClassifier.classify(source)
                        let sol = AutoTone.analyze(source, params: original, scene: guess, exif: exifHints)
                        return (nil, sol, guess)
                    }
                }.value
                guard autoToneRequestID == requestID else { return }
                autoRunning = false
                guard photoID == current?.id, !syncRunning, !cropMode, requireWritableCurrent() else { return }
                let latest = params
                if let pred = outcome.0 {
                    var cleanCurrent = latest
                    // 规则模式切换至 AI 模式时，移除规则自动蒙版并还原白平衡增益/去雾/降噪至 before
                    if autoSolution != nil {
                        let ruleAutoIDs: Set<UUID> = [AutoTone.autoMaskID, AutoTone.autoFaceMaskID, AutoTone.autoSkyMaskID]
                        cleanCurrent.masks.removeAll { ruleAutoIDs.contains($0.id) }
                        if latest.whiteBalanceGains == captured.whiteBalanceGains {
                            cleanCurrent.whiteBalanceGains = original.whiteBalanceGains
                        }
                        if latest.dehaze == captured.dehaze { cleanCurrent.dehaze = original.dehaze }
                        if latest.denoise == captured.denoise { cleanCurrent.denoise = original.denoise }
                    }
                    let merged = NeuralAestheticEngine.mergePrediction(
                        pred.params, cleanStart: cleanStart, captured: captured, current: cleanCurrent, restoring: original
                    )
                    autoSolution = nil
                    autoScene = nil
                    autoPreWBGains = nil
                    autoAppliedWBGains = nil
                    autoRuleGestureStartStrength = nil
                    neuralAutoBaseline = merged.baseline
                    neuralAutoTarget = merged.target
                    neuralAutoLastApplied = merged.applied
                    neuralAutoStyle = requestedStyle
                    autoStrength = 1
                    guard commit(merged.applied, label: L10n.tr("AI 初修")) else { return }
                    if !pred.localMasks.isEmpty {
                        status = String(format: L10n.tr("已按「%@」初修，并生成 %d 个 AI 局部蒙版"),
                                        L10n.tr(requestedStyle.label), pred.localMasks.count)
                    } else {
                        status = String(format: L10n.tr("已按「%@」初修，强度调至 0%% 可恢复原来的调整"), L10n.tr(requestedStyle.label))
                    }
                } else {
                    let (_, solution, guess) = outcome
                    let filtered = solution.filteringUserEdits(from: captured, to: latest)
                    guard !filtered.isNeutral else {
                        let baseForNew = removingPreviousAdjustment(from: latest)
                        if baseForNew != latest {
                            _ = commit(baseForNew, label: L10n.tr("清除旧自动调整"))
                        }
                        clearAutoTone()
                        autoScene = guess
                        status = "画面已经很均衡，自动没有需要动的地方"
                        return
                    }
                    let baseForNew = removingPreviousAdjustment(from: latest)
                    let allowWB = filtered.gains != [1, 1, 1]
                        && baseForNew.temperature == 0
                        && baseForNew.tint == 0
                        && (baseForNew.whiteBalanceGains == [1, 1, 1]
                            || (previousAppliedWB != nil && baseForNew.whiteBalanceGains == previousAppliedWB))
                    if allowWB {
                        autoPreWBGains = (previousAppliedWB != nil && baseForNew.whiteBalanceGains == previousAppliedWB)
                            ? (previousPreWB ?? [1, 1, 1])
                            : baseForNew.whiteBalanceGains
                    } else {
                        autoPreWBGains = nil
                        autoAppliedWBGains = nil
                    }
                    let nextParams = AutoTone.apply(filtered, to: baseForNew, strength: 1, modifyWhiteBalance: allowWB)
                    autoAppliedWBGains = allowWB ? nextParams.whiteBalanceGains : nil
                    neuralAutoBaseline = nil
                    neuralAutoTarget = nil
                    neuralAutoLastApplied = nil
                    neuralAutoStyle = nil
                    autoSolution = filtered
                    autoScene = guess
                    autoStrength = 1
                    autoRuleGestureStartStrength = nil
                    commit(nextParams)
                    status = "已按「\(guess.scene.label)」自动调整，可拖动强度滑杆微调"
                }
            }
            return
        }

        // 再点一次「自动」时先把上一次自动加的量减回去。
        let autoBase = original
        autoRunning = true
        status = forcedScene == nil ? "正在识别场景并分析画面…" : "正在分析画面…"
        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                autoreleasepool { () -> (AutoTone.Solution, SceneGuess) in
                    let guess = forcedScene.map { SceneGuess(scene: $0, confidence: 1) }
                        ?? SceneClassifier.classify(source)
                    return (AutoTone.analyze(source, params: autoBase, scene: guess, exif: exifHints), guess)
                }
            }.value
            guard autoToneRequestID == requestID else { return }
            autoRunning = false
            guard photoID == current?.id, !syncRunning, !cropMode, requireWritableCurrent() else { return }
            let (solution, guess) = outcome
            let latest = params
            let filtered = solution.filteringUserEdits(from: captured, to: latest)
            guard !filtered.isNeutral else {
                let baseForNew = removingPreviousAdjustment(from: latest)
                if baseForNew != latest {
                    _ = commit(baseForNew, label: L10n.tr("清除旧自动调整"))
                }
                clearAutoTone()
                autoScene = guess
                status = guess.scene == .document
                    ? "识别为\(guess.scene.label)，这类画面不需要自动修图"
                    : "画面已经很均衡，自动没有需要动的地方"
                return
            }
            let baseForNew = removingPreviousAdjustment(from: latest)
            let allowWB = filtered.gains != [1, 1, 1]
                && baseForNew.temperature == 0
                && baseForNew.tint == 0
                && (baseForNew.whiteBalanceGains == [1, 1, 1]
                    || (previousAppliedWB != nil && baseForNew.whiteBalanceGains == previousAppliedWB))
            if allowWB {
                autoPreWBGains = (previousAppliedWB != nil && baseForNew.whiteBalanceGains == previousAppliedWB)
                    ? (previousPreWB ?? [1, 1, 1])
                    : baseForNew.whiteBalanceGains
            } else {
                autoPreWBGains = nil
                autoAppliedWBGains = nil
            }
            let nextParams = AutoTone.apply(filtered, to: baseForNew, strength: 1, modifyWhiteBalance: allowWB)
            autoAppliedWBGains = allowWB ? nextParams.whiteBalanceGains : nil
            neuralAutoBaseline = nil
            neuralAutoTarget = nil
            neuralAutoLastApplied = nil
            neuralAutoStyle = nil
            autoSolution = filtered
            autoScene = guess
            autoStrength = 1
            autoRuleGestureStartStrength = nil
            commit(nextParams)
            if filtered.highlightMaskExposure < 0 {
                status = "已按「\(guess.scene.label)」自动调整，并加了「\(AutoTone.autoMaskName)」局部蒙版压亮区"
            } else if filtered.aiDenoise > 0 {
                status = "已按「\(guess.scene.label)」自动调整，并按高 ISO 自动匹配线性降噪"
            } else {
                status = "已按「\(guess.scene.label)」自动调整，可拖动强度滑杆微调"
            }
        }
    }

    /// 强度滑杆：AI 底座模式下仅在 AI 托管字段插值（保留后续手调的裁剪/降噪等），规则模式下按增量叠加。
    /// 拖动时只刷新预览，松手时只要发生过拖动交互或参数尚未入栈，即创建独立撤销步骤。
    func setAutoStrength(_ value: Double, persist: Bool) {
        guard value.isFinite, !autoRunning, !syncRunning, !editingLocked, !cropMode else { return }
        if let base = neuralAutoBaseline, let target = neuralAutoTarget {
            let oldStrength = autoStrength
            let k = min(max(value, 0), 1.5)
            if !persist && autoRuleGestureStartStrength == nil {
                autoRuleGestureStartStrength = oldStrength
            }
            autoStrength = k
            let effectiveLast = neuralAutoLastApplied ?? NeuralAestheticEngine.applyStrength(
                oldStrength, from: 0, baseline: base, target: target, onto: base, lastApplied: nil)
            let next = NeuralAestheticEngine.applyStrength(
                k,
                from: oldStrength,
                baseline: base,
                target: target,
                onto: params,
                lastApplied: effectiveLast
            )
            // Track the AI contribution only. Saving the edited result here loses
            // a manual offset on the second tick of the same slider gesture.
            neuralAutoLastApplied = NeuralAestheticEngine.applyStrength(
                k, from: 0, baseline: base, target: target, onto: base, lastApplied: nil)
            if persist {
                let hasPendingStep = autoRuleGestureStartStrength != nil
                    || (history.stack.indices.contains(history.index) && history.stack[history.index] != next)
                autoRuleGestureStartStrength = nil
                if hasPendingStep || abs(k - oldStrength) > 1e-9 {
                    commit(next)
                }
            } else {
                params = next
                render()
            }
            return
        }
        guard let solution = autoSolution else { return }
        let oldStrength = autoStrength
        let k = min(max(value, 0), 1)
        let delta = k - oldStrength
        if !persist && autoRuleGestureStartStrength == nil {
            autoRuleGestureStartStrength = oldStrength
        }
        autoStrength = k
        let hasUncommittedPreview = autoRuleGestureStartStrength != nil
            || (history.stack.indices.contains(history.index) && history.stack[history.index] != params)
        guard abs(delta) > 1e-9 else {
            if persist && hasUncommittedPreview {
                autoRuleGestureStartStrength = nil
                commit(params)
            }
            return
        }
        let modifyWB: Bool?
        if let appliedWB = autoAppliedWBGains {
            modifyWB = (params.temperature == 0 && params.tint == 0 && params.whiteBalanceGains == appliedWB)
        } else {
            modifyWB = nil
        }
        var next = AutoTone.apply(solution, to: params, strength: delta, modifyWhiteBalance: modifyWB)
        if modifyWB == true {
            if k <= 1e-6, let preWB = autoPreWBGains {
                next.whiteBalanceGains = preWB
                autoAppliedWBGains = preWB
            } else {
                autoAppliedWBGains = next.whiteBalanceGains
            }
        }
        if persist {
            autoRuleGestureStartStrength = nil
            commit(next)
        } else {
            params = next
            render()
        }
    }

    /// 清除并回退本次自动调整（含自动白平衡，保留期间或后续手动修改的白平衡）。
    func revertAutoTone() {
        guard !autoRunning, !syncRunning, !cropMode, requireWritableCurrent() else { return }
        let active = neuralAutoTarget != nil || autoSolution != nil
        if active { setAutoStrength(0, persist: false) }
        clearAutoTone()
        if active { commit(params, label: L10n.tr("撤销自动调整")) }
    }

    /// 放弃「自动」这个状态本身（切图、换文件夹、撤销/重做/复位时调用）。
    func clearAutoTone() {
        autoToneRequestID = UUID()
        autoRunning = false
        autoSolution = nil
        autoScene = nil
        neuralAutoBaseline = nil
        neuralAutoTarget = nil
        neuralAutoStyle = nil
        neuralAutoLastApplied = nil
        autoPreWBGains = nil
        autoAppliedWBGains = nil
        autoRuleGestureStartStrength = nil
        autoStrength = 1
    }

    // MARK: - F4 AestheticBase v2：Vision 规则构图建议

    func requestCropSuggestions() {
        guard let source, !cropSuggestionRunning, !syncRunning, !cropMode else { return }
        let photoID = current?.id
        let requestID = UUID()
        cropSuggestionRequestID = requestID
        cropSuggestionRunning = true
        showCropSuggestionsPopover = true
        let preParams = params
        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                autoreleasepool { () -> ([AestheticCrop], [UUID: CGImage]) in
                    let preGeo = Engine.geometryBeforeStraighten(source, preParams)
                    let crops = NeuralAestheticEngine.suggestCrops(for: preGeo, maxCount: 3)
                    var thumbs: [UUID: CGImage] = [:]
                    for c in crops {
                        if let cg = NeuralAestheticEngine.renderCropThumbnail(source: preGeo, crop: c, maxEdge: 220) {
                            thumbs[c.id] = cg
                        }
                    }
                    return (crops, thumbs)
                }
            }.value
            guard cropSuggestionRequestID == requestID else { return }
            cropSuggestionRunning = false
            guard photoID == current?.id else { return }
            suggestedCrops = outcome.0
            suggestedCropThumbnails = outcome.1
        }
    }

    func selectSuggestedCrop(_ crop: AestheticCrop) {
        guard !syncRunning, !cropMode, requireWritableCurrent() else { return }
        let matchesLastApplied: Bool = {
            guard let prev = lastAppliedSuggestedCropParams else { return false }
            let tol = 0.002
            return abs(params.cropX - prev.x) < tol
                && abs(params.cropY - prev.y) < tol
                && abs(params.cropW - prev.w) < tol
                && abs(params.cropH - prev.h) < tol
                && abs(params.straighten - prev.straighten) < 0.08
        }()
        if AestheticCrop.hasManualCrop(params) && !matchesLastApplied {
            pendingSuggestedCrop = crop
            showReplaceCropAlert = true
            return
        }
        applySuggestedCrop(crop)
    }

    func applySuggestedCrop(_ crop: AestheticCrop) {
        guard source != nil, !syncRunning, !cropMode, requireWritableCurrent() else { return }
        parameterNudge.flushPendingCommit()
        parameterEdits.finishCurrent()
        let imgSize = preStraightenImageSize()
        let next = crop.applying(to: params, imageSize: imgSize)
        cropAspectLocked = false
        cropLockedRatio = nil
        lastAppliedSuggestedCropParams = (next.cropX, next.cropY, next.cropW, next.cropH, next.straighten)
        pendingSuggestedCrop = nil
        showReplaceCropAlert = false
        showCropSuggestionsPopover = false
        guard commit(next, label: L10n.tr("AI 构图建议")) else { return }
        status = String(format: L10n.tr("已应用构图建议「%@」（%@）"), L10n.tr(crop.aspectLabel), L10n.tr(crop.reason))
    }

    func clearCropSuggestions() {
        cropSuggestionRequestID = UUID()
        cropSuggestionRunning = false
        suggestedCrops = []
        suggestedCropThumbnails = [:]
        showCropSuggestionsPopover = false
        pendingSuggestedCrop = nil
        showReplaceCropAlert = false
        lastAppliedSuggestedCropParams = nil
    }

    // MARK: - Phase 1 AI 批量智能初修与组图统色

    nonisolated static func loadFastCIForAI(_ url: URL, maxPixelSize: Int = 1024) -> CIImage? {
        if let cg = FastCullPreviewEngine.extractFastPreview(for: url, maxPixelSize: maxPixelSize) {
            return CIImage(cgImage: cg)
        }
        guard let decoded = Engine.decode(url) else { return nil }
        let maxEdge = max(decoded.extent.width, decoded.extent.height)
        if maxEdge > CGFloat(maxPixelSize), maxEdge > 1 {
            let scale = CGFloat(maxPixelSize) / maxEdge
            return decoded.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        return decoded
    }

    func aiBatchScopeTitle(count: Int) -> String {
        if isSourceProtected { return L10n.tr("只读来源，导入后可批量修图") }
        if count == 0, !selectedPhotos.isEmpty, visibleSelectedPhotos.isEmpty {
            return L10n.tr("已勾选照片均被筛选隐藏（0 张）")
        }
        return String(format: L10n.tr(selectedPhotos.isEmpty ? "可见照片 %d 张" : "已勾选照片 %d 张"), count)
    }

    /// A filtered-out selection still counts as a selection. Only an explicit
    /// empty selection can mean all visible photos.
    func aiBatchTargets(
        anchorPhotoID: UUID? = nil,
        excludingReferenceURL refURL: URL? = nil,
        excludingReferenceCopyID refCopyID: UUID? = nil
    ) -> [SyncTarget] {
        let baseItems: [PhotoItem]
        if let anchor = anchorPhotoID {
            guard visiblePhotoIDSet.contains(anchor) else { return [] }
            baseItems = contextTargetPhotos(forAnchor: anchor)
        } else if !selectedPhotos.isEmpty {
            baseItems = visibleSelectedPhotos
        } else {
            baseItems = visiblePhotos
        }
        guard !isSourceProtected else { return [] }
        return baseItems.compactMap { item in
            if let refURL,
               item.url.standardizedFileURL == refURL.standardizedFileURL,
               item.virtualCopyID == refCopyID {
                return nil
            }
            return SyncTarget(item.url, copyID: item.virtualCopyID, cameraModel: item.cameraModel)
        }
    }

    /// The launcher owns the task slot, including the interval before a job
    /// has a cancellation handle. Never let an old completion clear a retry.
    func startAIBatch(strength: Double, minimum: Double = 0,
                      work: @escaping @MainActor (AppState) async -> Void) {
        guard !jobRunning, batchTask == nil else { return }
        syncProgress = 0
        guard strength.isFinite, strength > minimum else {
            status = L10n.tr("强度为 0，未更改任何照片")
            return
        }
        let owner = UUID()
        batchTask = Task { @MainActor [weak self] in
            guard let self, self.aiBatchOwner == owner else { return }
            defer {
                if self.aiBatchOwner == owner { self.batchTask = nil }
            }
            guard !Task.isCancelled else {
                self.status = L10n.tr("已取消批量操作")
                return
            }
            await work(self)
        }
        aiBatchOwner = owner
    }

    func finishAIBatch(_ handle: WorkspaceCancellation) {
        guard handle === jobCancellation else { return }
        syncProgress = 0
        syncRunning = false
        jobCancellation = nil
    }

    /// EXIF 感知 + 场景自适应的 AI 批量智能初修（每张写入「AI 批量初修前」恢复快照，支持虚拟副本与并发提速）。
    func startBatchAutoDevelop(targets: [SyncTarget], adaptiveMasks: Bool = true, strength: Double = 1.0) {
        startAIBatch(strength: strength) { state in
            await state.batchAutoDevelop(targets: targets, adaptiveMasks: adaptiveMasks, strength: strength)
        }
    }

    func batchAutoDevelop(
        targets: [SyncTarget],
        adaptiveMasks: Bool = true,
        strength: Double = 1.0
    ) async {
        guard strength.isFinite, strength > 0 else {
            status = L10n.tr("强度为 0，未更改任何照片")
            return
        }
        guard !autoRunning else { status = L10n.tr("请等待当前照片初修完成"); return }
        let targets = SyncTarget.unique(targets)
        guard !jobRunning, cropSession == nil, !targets.isEmpty,
              requireWritablePhotos(targets.lazy.map(\.url)) else { return }
        parameterNudge.flushPendingCommit()
        parameterEdits.finishCurrent()
        guard saveCurrent() else { return }
        let cancellation = WorkspaceCancellation(); jobCancellation = cancellation; jobFailures = []
        syncRunning = true; syncProgress = 0
        status = "AI 批量初修 0/\(targets.count) 张…"
        defer { finishAIBatch(cancellation) }

        let hintsByIdentity: [SyncTarget.Identity: PhotoEXIFHints] = Dictionary(
            items.map {
                (SyncTarget.Identity(url: $0.url, copyID: $0.virtualCopyID),
                 PhotoEXIFHints(iso: $0.iso, focalLength: $0.focalLength, aperture: $0.aperture,
                                cameraModel: $0.cameraModel, isRAW: PhotoEXIFHints.isRawURL($0.url)))
            },
            uniquingKeysWith: { first, _ in first }
        )

        let maxConcurrency = min(2, max(1, ProcessInfo.processInfo.activeProcessorCount / 4))
        var succeeded = 0
        var skipped = 0
        var failures: [String] = []
        var xmpFailedURLs = Set<URL>()
        var xmpSucceededURLs = Set<URL>()
        var changed = [SyncTarget.Identity: Bool]()
        var completed = 0

        await withTaskGroup(of: BatchAIOutcome.self) { group in
            var nextIdx = 0

            func enqueueNext() {
                guard nextIdx < targets.count, !cancellation.cancelled, !Task.isCancelled else { return }
                let target = targets[nextIdx]
                let cachedHints = hintsByIdentity[target.identity]
                nextIdx += 1
                group.addTask(priority: .userInitiated) {
                    autoreleasepool {
                        do {
                            guard !cancellation.cancelled, !Task.isCancelled,
                                  let stamp = OrganizeDirectoryIdentity.fileID(target.url) else {
                                throw CocoaError(.fileReadNoSuchFile)
                            }
                            let sidecar = try SidecarStore.editingRecord(for: target.url, cameraModel: target.cameraModel)
                            let baseParams: EditParams
                            if let cid = target.copyID {
                                guard let vc = sidecar.virtualCopies.first(where: { $0.id == cid }) else {
                                    throw CocoaError(.fileReadNoSuchFile)
                                }
                                baseParams = vc.params
                            } else {
                                baseParams = sidecar.params
                            }
                            guard let ci = Self.loadFastCIForAI(target.url, maxPixelSize: 1024) else {
                                return BatchAIOutcome(target: target, solvedParams: nil, errorMessage: "\(target.url.lastPathComponent)：无法读取图像")
                            }
                            var hints = cachedHints ?? PhotoEXIFHints(isRAW: PhotoEXIFHints.isRawURL(target.url))
                            if hints.iso == nil && hints.focalLength == nil {
                                hints = PhotoEXIFHints.read(from: target.url)
                            } else {
                                hints.isRAW = PhotoEXIFHints.isRawURL(target.url)
                            }
                            let neuralBase = NeuralAestheticEngine.resetNeuralManagedFields(in: baseParams)
                            let cleanBase = AutoTone.resetAutoManagedFields(in: baseParams)
                            let nextParams: EditParams
                            if let neuralPred = NeuralAestheticEngine.shared.predict(
                                for: ci,
                                base: neuralBase,
                                exif: hints,
                                style: .auto,
                                strength: 1,
                                includeLocalMasks: adaptiveMasks
                            ) {
                                let merged = NeuralAestheticEngine.mergePrediction(neuralPred.params,
                                    cleanStart: neuralBase, captured: baseParams, current: baseParams)
                                nextParams = NeuralAestheticEngine.applyStrength(strength, from: 0,
                                    baseline: merged.baseline, target: merged.target, onto: baseParams, lastApplied: nil)
                            } else {
                                let guess = SceneClassifier.classify(ci)
                                let solution = AutoTone.analyze(ci, params: cleanBase, scene: guess, exif: hints, adaptiveMasks: adaptiveMasks)
                                nextParams = AutoTone.applyFresh(solution, to: baseParams, strength: strength)
                            }
                            if nextParams == baseParams {
                                return BatchAIOutcome(target: target, solvedParams: nil, errorMessage: nil)
                            }
                            return BatchAIOutcome(target: target, solvedParams: nextParams, errorMessage: nil,
                                                  expectedParams: baseParams, sourceIdentity: stamp)
                        } catch {
                            return BatchAIOutcome(target: target, solvedParams: nil, errorMessage: "\(target.url.lastPathComponent)：\(error.localizedDescription)")
                        }
                    }
                }
            }

            for _ in 0..<min(maxConcurrency, targets.count) { enqueueNext() }

            while let outcome = await group.next() {
                guard !cancellation.cancelled, !Task.isCancelled else { group.cancelAll(); break }
                completed += 1
                if let err = outcome.errorMessage {
                    failures.append(err)
                } else if let nextParams = outcome.solvedParams {
                    do {
                        if let xmpErr = try await Self.saveBatchOutcome(
                            outcome, params: nextParams,
                            snapshotName: "AI 批量初修前",
                            autoSyncXMP: autoSyncXMP, cancellation: cancellation
                        ) {
                            failures.append(xmpErr)
                            if outcome.target.copyID == nil { xmpFailedURLs.insert(outcome.target.url) }
                        } else if autoSyncXMP && outcome.target.copyID == nil {
                            xmpSucceededURLs.insert(outcome.target.url)
                        }
                        succeeded += 1
                        changed[outcome.target.identity] = nextParams != EditParams()
                    } catch {
                        failures.append("\(outcome.target.url.lastPathComponent)：\(error.localizedDescription)")
                    }
                } else {
                    skipped += 1
                }
                syncProgress = Double(completed) / Double(targets.count)
                status = "AI 批量初修 \(completed)/\(targets.count) 张"
                if !cancellation.cancelled && !Task.isCancelled {
                    enqueueNext()
                }
            }
        }

        finishBatchAIWrite(changed: changed, failures: failures,
                           xmpFailedURLs: xmpFailedURLs, xmpSucceededURLs: xmpSucceededURLs,
                           summary: cancellation.cancelled || Task.isCancelled
                           ? "AI 批量初修已取消，已处理 \(succeeded) 张，跳过 \(skipped) 张，失败 \(failures.count) 张"
                           : "AI 批量初修完成：成功 \(succeeded) 张，跳过 \(skipped) 张，失败 \(failures.count) 张")
    }

    /// 以基准参考图为目标，对选中的一组照片逐张反解个性化可微调参数，实现组图影调与肤色一致性统一。
    func startBatchAIMatch(
        referenceURL: URL,
        referenceCopyID: UUID? = nil,
        targets: [SyncTarget],
        options: ColorMatchOptions = ColorMatchOptions(),
        referenceParams: EditParams? = nil
    ) {
        startAIBatch(strength: options.strength, minimum: 1e-6) { state in
            await state.batchAIMatch(referenceURL: referenceURL, referenceCopyID: referenceCopyID,
                                       targets: targets, options: options, referenceParams: referenceParams)
        }
    }

    func batchAIMatch(
        referenceURL: URL,
        referenceCopyID: UUID? = nil,
        targets: [SyncTarget],
        options: ColorMatchOptions = ColorMatchOptions(),
        referenceParams: EditParams? = nil
    ) async {
        guard options.strength.isFinite, options.strength > 1e-6 else {
            status = L10n.tr("AI 统色强度需大于 0%")
            return
        }
        guard !autoRunning else { status = L10n.tr("请等待当前照片初修完成"); return }
        let targets = SyncTarget.unique(targets)
        guard !jobRunning, cropSession == nil, !targets.isEmpty,
              requireWritablePhotos(targets.lazy.map(\.url)) else { return }
        parameterNudge.flushPendingCommit()
        parameterEdits.finishCurrent()
        guard saveCurrent() else { return }
        let cancellation = WorkspaceCancellation(); jobCancellation = cancellation; jobFailures = []
        syncRunning = true; syncProgress = 0
        defer { finishAIBatch(cancellation) }

        status = "正在读取基准参考图…"
        let isLockedMatch = (referenceURL == referencePhotoURL && referenceCopyID == self.referenceCopyID)
        let lockedSnap = referenceParams ?? (isLockedMatch ? lockedReferenceParams : nil)
        let refCI: CIImage? = await Task.detached(priority: .userInitiated) {
            autoreleasepool {
                Self.colorMatchSource(referenceURL, copyID: referenceCopyID, explicitParams: lockedSnap,
                                      shouldCancel: { cancellation.cancelled || Task.isCancelled })
            }
        }.value
        if cancellation.cancelled || Task.isCancelled {
            status = "AI 统色已取消"
            return
        }
        guard let refCI else {
            status = "未能读取基准参考图"
            return
        }
        status = "AI 统色 0/\(targets.count) 张…"

        let maxConcurrency = min(2, max(1, ProcessInfo.processInfo.activeProcessorCount / 4))
        var succeeded = 0
        var failures: [String] = []
        var xmpFailedURLs = Set<URL>()
        var xmpSucceededURLs = Set<URL>()
        var changed = [SyncTarget.Identity: Bool]()
        var completed = 0

        await withTaskGroup(of: BatchAIOutcome.self) { group in
            var nextIdx = 0

            func enqueueNext() {
                guard nextIdx < targets.count, !cancellation.cancelled, !Task.isCancelled else { return }
                let target = targets[nextIdx]
                nextIdx += 1
                group.addTask(priority: .userInitiated) {
                    autoreleasepool {
                        do {
                            guard !cancellation.cancelled, !Task.isCancelled,
                                  let stamp = OrganizeDirectoryIdentity.fileID(target.url) else {
                                throw CocoaError(.fileReadNoSuchFile)
                            }
                            let sidecar = try SidecarStore.editingRecord(for: target.url, cameraModel: target.cameraModel)
                            let baseParams: EditParams
                            if let cid = target.copyID {
                                guard let vc = sidecar.virtualCopies.first(where: { $0.id == cid }) else {
                                    throw CocoaError(.fileReadNoSuchFile)
                                }
                                baseParams = vc.params
                            } else {
                                baseParams = sidecar.params
                            }
                            guard let ci = Self.loadFastCIForAI(target.url, maxPixelSize: 1024) else {
                                return BatchAIOutcome(target: target, solvedParams: nil, errorMessage: "\(target.url.lastPathComponent)：无法读取图像")
                            }
                            let res = ColorMatchEngine.solve(
                                source: ci, reference: refCI, base: baseParams, options: options,
                                shouldCancel: { cancellation.cancelled || Task.isCancelled }
                            )
                            if cancellation.cancelled || Task.isCancelled {
                                throw CancellationError()
                            }
                            if res.params == baseParams {
                                return BatchAIOutcome(target: target, solvedParams: nil, errorMessage: nil)
                            }
                            return BatchAIOutcome(target: target, solvedParams: res.params, errorMessage: nil,
                                                  expectedParams: baseParams, sourceIdentity: stamp)
                        } catch {
                            return BatchAIOutcome(target: target, solvedParams: nil, errorMessage: "\(target.url.lastPathComponent)：\(error.localizedDescription)")
                        }
                    }
                }
            }

            for _ in 0..<min(maxConcurrency, targets.count) { enqueueNext() }

            while let outcome = await group.next() {
                guard !cancellation.cancelled, !Task.isCancelled else { group.cancelAll(); break }
                completed += 1
                if let err = outcome.errorMessage {
                    failures.append(err)
                } else if let nextParams = outcome.solvedParams {
                    do {
                        if let xmpErr = try await Self.saveBatchOutcome(
                            outcome, params: nextParams,
                            snapshotName: "AI 统色前",
                            autoSyncXMP: autoSyncXMP, cancellation: cancellation
                        ) {
                            failures.append(xmpErr)
                            if outcome.target.copyID == nil { xmpFailedURLs.insert(outcome.target.url) }
                        } else if autoSyncXMP && outcome.target.copyID == nil {
                            xmpSucceededURLs.insert(outcome.target.url)
                        }
                        succeeded += 1
                        changed[outcome.target.identity] = nextParams != EditParams()
                    } catch {
                        failures.append("\(outcome.target.url.lastPathComponent)：\(error.localizedDescription)")
                    }
                }
                syncProgress = Double(completed) / Double(targets.count)
                status = "AI 统色 \(completed)/\(targets.count) 张"
                if !cancellation.cancelled && !Task.isCancelled {
                    enqueueNext()
                }
            }
        }

        finishBatchAIWrite(changed: changed, failures: failures,
                           xmpFailedURLs: xmpFailedURLs, xmpSucceededURLs: xmpSucceededURLs,
                           summary: cancellation.cancelled || Task.isCancelled
                           ? "AI 统色已取消，已统一 \(succeeded) 张，失败 \(failures.count) 张"
                           : "AI 统色完成：已统一 \(succeeded) 张，失败 \(failures.count) 张（各图滑杆均可微调）")
    }

    /// Keep encoding, disk reads, XMP and identity checks off the main actor.
    /// Await every write in order so cancellation always reports committed photos.
    nonisolated static func saveBatchOutcome(_ outcome: BatchAIOutcome, params: EditParams, snapshotName: String,
                                             autoSyncXMP: Bool, cancellation: WorkspaceCancellation) async throws -> String? {
        try await Task.detached(priority: .userInitiated) {
            guard !cancellation.cancelled else { throw CancellationError() }
            return try commitBatchSidecarParams(params, for: outcome.target, snapshotName: snapshotName,
                                                autoSyncXMP: autoSyncXMP, expectedParams: outcome.expectedParams,
                                                sourceIdentity: outcome.sourceIdentity, cancellation: cancellation,
                                                styleProof: outcome.styleProof)
        }.value
    }

    @discardableResult
    nonisolated static func commitBatchSidecarParams(
        _ newParams: EditParams,
        for target: SyncTarget,
        snapshotName: String,
        autoSyncXMP: Bool = false,
        expectedParams: EditParams? = nil,
        sourceIdentity: String? = nil,
        cancellation: WorkspaceCancellation? = nil,
        styleProof: StyleApplicationProof? = nil
    ) throws -> String? {
        try SidecarStore.withWriteLock {
            func conflict() -> NSError {
                NSError(domain: "Phos.BatchAI", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: L10n.tr("分析期间照片或调整已更改，已保留新内容，请重新初修")
                ])
            }
            func verify(_ current: EditParams) throws {
                if let expectedParams, current != expectedParams { throw conflict() }
                if let styleProof, styleProof.base != current || styleProof.url != target.url ||
                    styleProof.copyID != target.copyID { throw conflict() }
            }
            let sidecar = try SidecarStore.editingTransaction(for: target.url, cameraModel: target.cameraModel, validate: {
                if cancellation?.cancelled == true || Task.isCancelled { throw CancellationError() }
                if let sourceIdentity, OrganizeDirectoryIdentity.fileID(target.url) != sourceIdentity { throw conflict() }
                if styleProof?.filesUnchanged == false { throw conflict() }
            }) { existing in
                var sidecar = existing
                if let cid = target.copyID {
                    guard let idx = sidecar.virtualCopies.firstIndex(where: { $0.id == cid }) else {
                        throw CocoaError(.fileReadNoSuchFile)
                    }
                    var copy = sidecar.virtualCopies[idx]
                    try verify(copy.params)
                    let uniqueSnap = EditSnapshot.uniqueName(L10n.tr(snapshotName), among: copy.snapshots)
                    copy.snapshots.append(EditSnapshot(name: uniqueSnap, params: copy.params))
                    copy.params = newParams
                    sidecar.virtualCopies[idx] = copy
                } else {
                    try verify(sidecar.params)
                    let uniqueSnap = EditSnapshot.uniqueName(L10n.tr(snapshotName), among: sidecar.snapshots)
                    sidecar.snapshots.append(EditSnapshot(name: uniqueSnap, params: sidecar.params))
                    sidecar.params = newParams
                }
                if let proof = styleProof {
                    let resume = try proof.estimate.map {
                        try PhotoEditResume(photo: proof.photo, copy: target.copyID, params: newParams,
                                            state: AutoToneHistoryState(estimate: $0))
                    }
                    sidecar.setResume(resume, for: target.copyID)
                }
                return (sidecar, sidecar)
            }
            if autoSyncXMP && target.copyID == nil {
                do {
                    try XMPSidecar.write(sidecar, for: target.url)
                } catch {
                    return "\(target.url.lastPathComponent) XMP 写入失败：\(error.localizedDescription)"
                }
            }
            return nil
        }
    }

    // Keep a single bit per changed row instead of retaining every processed
    // photo's masks or reopening every sidecar on the main actor.
    func applyBatchEditBadges(_ changes: [SyncTarget.Identity: Bool], external: Bool = false) {
        guard !changes.isEmpty else { return }
        let urls = Set(changes.keys.map(\.url))
        var ids = [UUID](), updates: [Int: PhotoItem] = [:]
        let currentID = current?.id
        var touchesCurrentSource = false
        for url in urls {
            for index in indices(forSource: url) {
                var row = items[index]
                if row.id == currentID { touchesCurrentSource = true }
                guard let edited = changes[.init(url: url, copyID: row.virtualCopyID)] else { continue }
                ids.append(row.id)
                if row.id != currentID && row.hasEdits != edited {
                    row.hasEdits = edited
                    updates[index] = row
                }
                multiViewFrames.removeValue(forKey: row.id)
                multiViewFailedIDs.remove(row.id)
            }
        }
        publishPhotoMetadata(updates)
        invalidatePreviewCache(for: ids)
        if touchesCurrentSource, let photo = current, let saved = SidecarStore.load(for: photo.url) {
            if external {
                receiveBatchRecord(saved, for: photo)
            } else {
                refreshSynchronizedRecord(saved, updateCurrent: ids.contains(photo.id))
            }
        }
        if !external {
            NotificationCenter.default.post(name: .phosSidecarDidSave, object: self, userInfo: ["editBadges": changes])
        }
    }

    func finishBatchAIWrite(
        changed: [SyncTarget.Identity: Bool],
        failures: [String],
        xmpFailedURLs: Set<URL> = [],
        xmpSucceededURLs: Set<URL> = [],
        summary: String
    ) {
        applyBatchEditBadges(changed)
        for url in xmpFailedURLs { pendingXMPWrites.insert(url) }
        for url in xmpSucceededURLs where !xmpFailedURLs.contains(url) { pendingXMPWrites.remove(url) }
        jobFailures = failures
        status = summary
        if !failures.isEmpty { workflowError = failures.joined(separator: "\n") }
    }
}
#endif
