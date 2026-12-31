import SwiftUI

/// UI metadata reads the real model defaults. It never supplies engine defaults.
struct ParameterDescriptor: Identifiable {
    let id: String
    let label: String
    let keyPath: WritableKeyPath<EditParams, Double>
    let range: ClosedRange<Double>
    let group: String
    var unit = ""
    var decimals = 0
    var step = 1.0
    var response = 1.0
    var defaultValue: Double { EditParams()[keyPath: keyPath] }
    func isModified(_ params: EditParams) -> Bool { params[keyPath: keyPath] != defaultValue }
    static let all: [Self] = [
        .init(id:"temperature",label:"色温",keyPath:\.temperature,range:-100...100,group:"白平衡"),
        .init(id:"tint",label:"色调",keyPath:\.tint,range:-100...100,group:"白平衡"),
        .init(id:"exposure",label:"曝光",keyPath:\.exposure,range:-5...5,group:"基本",unit:"EV",decimals:2,step:0.01),
        .init(id:"contrast",label:"对比度",keyPath:\.contrast,range:-100...100,group:"基本",response:1.8),
        .init(id:"highlights",label:"高光",keyPath:\.highlights,range:-100...100,group:"基本"),
        .init(id:"shadows",label:"阴影",keyPath:\.shadows,range:-100...100,group:"基本"),
        .init(id:"whites",label:"白色",keyPath:\.whites,range:-100...100,group:"基本"),
        .init(id:"blacks",label:"黑色",keyPath:\.blacks,range:-100...100,group:"基本"),
        .init(id:"texture",label:"纹理",keyPath:\.texture,range:-100...100,group:"质感与饱和度"),
        .init(id:"clarity",label:"清晰度",keyPath:\.clarity,range:0...100,group:"质感与饱和度"),
        .init(id:"dehaze",label:"去朦胧",keyPath:\.dehaze,range:-100...100,group:"质感与饱和度"),
        .init(id:"vibrance",label:"鲜艳度",keyPath:\.vibrance,range:-100...100,group:"质感与饱和度"),
        .init(id:"saturation",label:"饱和度",keyPath:\.saturation,range:-100...100,group:"质感与饱和度"),
        .init(id:"hdrLimit",label:"HDR 极限",keyPath:\.hdrLimit,range:0...100,group:"质感与饱和度"),
        .init(id:"refineSat",label:"饱和度补偿",keyPath:\.refineSat,range:0...100,group:"曲线"),
        .init(id:"gradeBlend",label:"混合",keyPath:\.gradeBlend,range:0...100,group:"颜色分级"),
        .init(id:"gradeBalance",label:"平衡",keyPath:\.gradeBalance,range:-100...100,group:"颜色分级"),
        .init(id:"monoRed",label:"红",keyPath:\.monoRed,range:0...1,group:"黑白",decimals:2,step:0.01),
        .init(id:"monoGreen",label:"绿",keyPath:\.monoGreen,range:0...1,group:"黑白",decimals:2,step:0.01),
        .init(id:"monoBlue",label:"蓝",keyPath:\.monoBlue,range:0...1,group:"黑白",decimals:2,step:0.01),
        .init(id:"sharpen",label:"锐化",keyPath:\.sharpen,range:0...2,group:"细节",decimals:2,step:0.01),
        .init(id:"sharpenRadius",label:"半径",keyPath:\.sharpenRadius,range:0.3...3,group:"细节",unit:"px",decimals:2,step:0.01),
        .init(id:"sharpenDetail",label:"细节",keyPath:\.sharpenDetail,range:0...1,group:"细节",decimals:2,step:0.01),
        .init(id:"sharpenMask",label:"边缘蒙版",keyPath:\.sharpenMask,range:0...100,group:"细节"),
        .init(id:"denoise",label:"明度降噪",keyPath:\.denoise,range:0...100,group:"细节"),
        .init(id:"denoiseColor",label:"颜色降噪",keyPath:\.denoiseColor,range:0...100,group:"细节"),
        .init(id:"grain",label:"颗粒",keyPath:\.grain,range:0...100,group:"细节"),
        .init(id:"grainSize",label:"颗粒大小",keyPath:\.grainSize,range:0...1,group:"细节",decimals:2,step:0.01),
        .init(id:"vignette",label:"暗角",keyPath:\.vignette,range:-100...100,group:"效果"),
        .init(id:"vignetteStart",label:"暗角范围",keyPath:\.vignetteStart,range:0...1,group:"效果",decimals:2,step:0.01),
        .init(id:"halation",label:"光晕",keyPath:\.halation,range:0...100,group:"效果"),
        .init(id:"halationThreshold",label:"高光阈值",keyPath:\.halationThreshold,range:0...100,group:"效果"),
        .init(id:"halationRadius",label:"光晕半径",keyPath:\.halationRadius,range:0...1,group:"效果",decimals:2,step:0.01),
        .init(id:"bokehAmount",label:"强度",keyPath:\.bokehAmount,range:0...100,group:"焦外散景"),
        .init(id:"caAmount",label:"色差",keyPath:\.caAmount,range:-100...100,group:"镜头校正"),
        .init(id:"purpleFringe",label:"紫边",keyPath:\.purpleFringe,range:0...100,group:"镜头校正"),
        .init(id:"calibShadowTint",label:"阴影色",keyPath:\.calibShadowTint,range:-100...100,group:"校准"),
        .init(id:"clutStrength",label:"浓度",keyPath:\.clutStrength,range:0...1,group:"胶片 CLUT",decimals:2,step:0.01),
        .init(id:"straighten",label:"矫正",keyPath:\.straighten,range:-45...45,group:"变换与裁剪",unit:"°",decimals:2,step:0.1),
        .init(id:"perspectiveV",label:"垂直透视",keyPath:\.perspectiveV,range:-100...100,group:"变换与裁剪"),
        .init(id:"perspectiveH",label:"水平透视",keyPath:\.perspectiveH,range:-100...100,group:"变换与裁剪"),
        .init(id:"cropX",label:"裁左",keyPath:\.cropX,range:0...1,group:"变换与裁剪",decimals:2,step:0.01),
        .init(id:"cropY",label:"裁上",keyPath:\.cropY,range:0...1,group:"变换与裁剪",decimals:2,step:0.01),
        .init(id:"cropW",label:"宽",keyPath:\.cropW,range:0.1...1,group:"变换与裁剪",decimals:2,step:0.01),
        .init(id:"cropH",label:"高",keyPath:\.cropH,range:0.1...1,group:"变换与裁剪",decimals:2,step:0.01)
    ]
    static func named(_ id: String) -> Self { all.first { $0.id == id }! }
}

enum ParameterGroupSchema {
    static let titles = ["白平衡","基本","质感与饱和度","曲线","颜色分级","HSL · 混色","黑白","细节","效果","焦外散景","镜头校正","校准","胶片 CLUT","变换与裁剪","局部调整（蒙版）"]
    /// 供搜索、筛选与展开策略使用的完整分组清单（包含「人像」），不改变 `titles` 既有 15 项契约。
    static let allGroupTitles = ["白平衡","基本","质感与饱和度","曲线","颜色分级","HSL · 混色","黑白","细节","人像","效果","焦外散景","镜头校正","校准","胶片 CLUT","变换与裁剪","局部调整（蒙版）"]
    static func reset(_ group: String, in original: EditParams) -> EditParams {
        var p = original; let d = EditParams()
        for field in ParameterDescriptor.all where field.group == group { p[keyPath:field.keyPath] = field.defaultValue }
        switch group {
        case "白平衡": p.whiteBalanceGains = d.whiteBalanceGains
        case "基本": p.contrastPivot = d.contrastPivot; p.highlightRolloff = d.highlightRolloff
        case "质感与饱和度": p.hdrMode = d.hdrMode
        case "曲线": p.curve = d.curve; p.parametricCurve = d.parametricCurve; p.lumaCurve = d.lumaCurve; p.curveR = d.curveR; p.curveG = d.curveG; p.curveB = d.curveB
        case "颜色分级": p.gradeShadow = d.gradeShadow; p.gradeMid = d.gradeMid; p.gradeHigh = d.gradeHigh; p.gradeGlobal = d.gradeGlobal
        case "HSL · 混色": p.hsl = d.hsl; p.pointColors = d.pointColors
        case "黑白": p.mono = d.mono; p.grayMixer = d.grayMixer
        case "细节": p.grainRoughness = d.grainRoughness; p.retouchSpots = d.retouchSpots; p.aiDenoise = d.aiDenoise; p.aiDenoiseDetail = d.aiDenoiseDetail; p.superResolution = d.superResolution
        case "人像": p.portrait = d.portrait
        case "焦外散景": p.bokehFocusDepth = d.bokehFocusDepth; p.bokehFocusRange = d.bokehFocusRange; p.bokehBlades = d.bokehBlades; p.bokehHighlightBoost = d.bokehHighlightBoost; p.bokehCatEye = d.bokehCatEye; p.bokehAutoDepth = d.bokehAutoDepth
        case "镜头校正": p.lensCorrection = nil; p.rawEmbeddedLensCorrection = d.rawEmbeddedLensCorrection
        case "校准":
            p.primRed = d.primRed; p.primGreen = d.primGreen; p.primBlue = d.primBlue
            p.cameraProfileName = d.cameraProfileName; p.cameraProfileAmount = d.cameraProfileAmount
            p.adobeLook = d.adobeLook; p.lrCompatibleTone = d.lrCompatibleTone
            p.rawDecoderMode = d.rawDecoderMode; p.libRawHighlightMode = d.libRawHighlightMode
            p.colorScience = d.colorScience; p.drtLook = d.drtLook
            p.drtContrast = d.drtContrast; p.drtFlare = d.drtFlare
            p.drtHighlightDesat = d.drtHighlightDesat; p.drtPeakNits = d.drtPeakNits
        case "胶片 CLUT":
            p.clutName = d.clutName
            p.clutHighlightProtect = d.clutHighlightProtect
            p.filmPrintPreset = d.filmPrintPreset
            p.filmPrintStrength = d.filmPrintStrength
            p.filmPrintLatitude = d.filmPrintLatitude
            p.filmPrintDIR = d.filmPrintDIR
            p.filmPrintPreFlash = d.filmPrintPreFlash
            p.filmPrintWarmth = d.filmPrintWarmth
        case "变换与裁剪":
            p.rotation = d.rotation; p.flipped = d.flipped; p.perspectiveAuto = d.perspectiveAuto
            p.uprightGuides = d.uprightGuides; p.uprightConstrainCrop = d.uprightConstrainCrop
        case "局部调整（蒙版）": p.masks = []
        default: break
        }
        return p
    }
    static func modified(_ group: String, in p: EditParams) -> Bool { reset(group,in:p) != p }
}

/// One photo-bound transaction, shared by numbers, sliders, curves and wheels.
/// Command invalidation runs before the command; a late native blur cannot undo it.
@MainActor final class ParameterEditCoordinator {
    struct Token: Equatable { let id = UUID(); let photoID: UUID?; let generation: UInt }
    private weak var state: AppState?
    private(set) var generation: UInt = 0
    private(set) var token: Token?
    private var initial: EditParams?
    private var finish: (() -> Void)?
    private var cancel: (() -> Void)?
    init(state: AppState) { self.state = state }
    func begin(finish: (() -> Void)? = nil, cancel: (() -> Void)? = nil) -> Token {
        finishCurrent()
        let next = Token(photoID:state?.current?.id,generation:generation)
        token = next; initial = state?.params; self.finish = finish; self.cancel = cancel
        state?.pendingPhotoEditID = next.id
        state?.finishPendingPhotoEdit = { [weak self] in self?.finishCurrent() }
        return next
    }
    func beginInteractive() -> Token {
        // Finish any pending numeric field before starting a new gesture.
        let next = begin()
        state?.beginInteractiveEdit()
        return next
    }
    func valid(_ candidate: Token?) -> Bool {
        guard let candidate, candidate == token, candidate.generation == generation else { return false }
        return state?.current?.id == candidate.photoID
    }
    @discardableResult func complete(_ candidate: Token?) -> Bool {
        guard valid(candidate) else { return false }
        clear(settlePreview: true)
        return true
    }
    func finishCurrent() {
        guard token != nil else { return }
        if let finish { finish() }
        else { clear(settlePreview: true); state?.endEdit() }
        // Invalid numeric drafts are cancelled when leaving their context.
        if token != nil { invalidate() }
    }
    func invalidate() {
        let original = initial, callback = cancel
        let changed = original != nil && original != state?.params
        // A round trip to the starting value can still have a draft in flight.
        // When rolling back changed values, render only after restoring them.
        clear(settlePreview: token != nil && !changed)
        generation &+= 1
        state?.parameterInputGeneration = generation
        if changed, let original { state?.params = original; state?.render() }
        callback?()
    }
    func resetAfterExternalSync() {
        let callback = cancel
        clear(); generation &+= 1
        state?.parameterInputGeneration = generation
        callback?()
    }
    private func clear(settlePreview: Bool = false) {
        token = nil; initial = nil; finish = nil; cancel = nil
        state?.pendingPhotoEditID = nil; state?.finishPendingPhotoEdit = nil
        // Mouse-up can precede the first draft. Cancelling here on commit would
        // discard both the queued settle and the flag needed to render it.
        if settlePreview { state?.endInteractiveEdit() }
        else { state?.cancelInteractiveEdit() }
    }
}

struct WorkspacePhotoParameter: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    let id: String
    var trackStyle: SliderTrackStyle? = nil
    @EnvironmentObject private var s: AppState
    private var inferredTrackStyle: SliderTrackStyle {
        if let trackStyle { return trackStyle }
        switch id {
        case "temperature": return .temperature
        case "tint": return .tint
        case "vibrance": return .vibrance
        case "saturation": return .saturation
        case "exposure", "highlights", "shadows", "whites", "blacks": return .luma
        default: return .automatic
        }
    }
    var body: some View {
        let d = ParameterDescriptor.named(id)
        SliderRow(label:d.label,value:bind(d.keyPath,s),range:d.range,response:d.response,
                  defaultValue:d.defaultValue,unit:d.unit,decimals:d.decimals,step:d.step,
                  parameterID:id,trackStyle:inferredTrackStyle) { s.endEdit() }
    }
}

/// UI-only context survives switching tabs, themes and hosting carriers.
@MainActor final class WorkspaceInspectorState: ObservableObject {
    /// 核心高频分组默认展开，低频专业分组默认折叠以减少长面板滚动疲劳。
    private static let defaultExpandedGroups: Set<String> = [
        "白平衡", "基本", "曲线", "HSL · 混色", "细节", "变换与裁剪", "局部调整（蒙版）"
    ]
    @Published var category: InspectorCategory = .light
    @Published var expanded: [String:Bool] = [:]
    @Published var soloMode: Bool = false
    @Published var searchQuery: String = ""
    @Published var showSearchBar: Bool = false
    @Published var modifiedOnly: Bool = false
    @Published var curveChannel = 0
    @Published var gradeBand = 1
    @Published var calibrationBand = 0
    @Published var hslBand = 0
    @Published var clutQuery = ""
    @Published var showPresets = false
    @Published var showInformation = false
    func isExpanded(_ title: String) -> Bool {
        expanded[title] ?? Self.defaultExpandedGroups.contains(title)
    }
    func toggleExpanded(_ title: String, category: InspectorCategory) {
        let next = !isExpanded(title)
        if next && soloMode {
            for group in ParameterGroupSchema.allGroupTitles where InspectorCategory.category(for: group) == category && group != title {
                expanded[group] = false
            }
        }
        expanded[title] = next
    }
    func setAllExpanded(_ value: Bool, in category: InspectorCategory? = nil) {
        for group in ParameterGroupSchema.allGroupTitles {
            if category == nil || InspectorCategory.category(for: group) == category {
                expanded[group] = value
            }
        }
    }
}
