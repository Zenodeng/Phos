import AppKit
import SwiftUI

// MARK: - 快捷键物理按键描述与解析

/// 物理键码 + 修饰键组合（与当前输入法及本地化语言解耦，稳定支持 F13–F20 与外设宏映射）。
struct ShortcutKeyBinding: Codable, Equatable, Hashable, Sendable {
    var keyCode: UInt16
    var modifiersRaw: UInt

    var modifiers: NSEvent.ModifierFlags {
        NSEvent.ModifierFlags(rawValue: modifiersRaw).intersection(Self.trackedModifiers)
    }

    init(keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) {
        self.keyCode = keyCode
        self.modifiersRaw = modifiers.intersection(Self.trackedModifiers).rawValue
    }

    init?(event: NSEvent) {
        if Self.modifierKeyCodes.contains(event.keyCode) { return nil }
        self.init(keyCode: event.keyCode, modifiers: event.modifierFlags)
    }

    func withModifiers(_ modifiers: NSEvent.ModifierFlags) -> ShortcutKeyBinding {
        ShortcutKeyBinding(keyCode: keyCode, modifiers: modifiers)
    }

    var displayString: String {
        var prefix = ""
        let m = modifiers
        if m.contains(.control) { prefix += "⌃" }
        if m.contains(.option) { prefix += "⌥" }
        if m.contains(.shift) { prefix += "⇧" }
        if m.contains(.command) { prefix += "⌘" }
        return prefix + Self.keyLabel(for: keyCode)
    }

    static let trackedModifiers: NSEvent.ModifierFlags = [.command, .control, .option, .shift]
    private static let modifierKeyCodes: Set<UInt16> = [54, 55, 56, 57, 58, 59, 60, 61, 62, 63]
    private static let extendedFunctionKeyCodes: Set<UInt16> = [64, 79, 80, 90, 105, 106, 107, 113]

    static func isExtendedFunctionKey(_ keyCode: UInt16) -> Bool {
        extendedFunctionKeyCodes.contains(keyCode)
    }

    enum ANSI {
        static let a: UInt16 = 0, s: UInt16 = 1, d: UInt16 = 2, f: UInt16 = 3
        static let h: UInt16 = 4, g: UInt16 = 5, z: UInt16 = 6, x: UInt16 = 7
        static let c: UInt16 = 8, v: UInt16 = 9, b: UInt16 = 11, q: UInt16 = 12
        static let w: UInt16 = 13, e: UInt16 = 14, r: UInt16 = 15, y: UInt16 = 16
        static let t: UInt16 = 17, one: UInt16 = 18, two: UInt16 = 19, three: UInt16 = 20
        static let four: UInt16 = 21, six: UInt16 = 22, five: UInt16 = 23, equal: UInt16 = 24
        static let nine: UInt16 = 25, seven: UInt16 = 26, minus: UInt16 = 27, eight: UInt16 = 28
        static let zero: UInt16 = 29, rightBracket: UInt16 = 30, o: UInt16 = 31, u: UInt16 = 32
        static let leftBracket: UInt16 = 33, i: UInt16 = 34, p: UInt16 = 35, returnKey: UInt16 = 36
        static let l: UInt16 = 37, j: UInt16 = 38, quote: UInt16 = 39, k: UInt16 = 40
        static let semicolon: UInt16 = 41, backslash: UInt16 = 42, comma: UInt16 = 43, slash: UInt16 = 44
        static let n: UInt16 = 45, m: UInt16 = 46, period: UInt16 = 47, tab: UInt16 = 48
        static let space: UInt16 = 49, grave: UInt16 = 50, delete: UInt16 = 51, escape: UInt16 = 53
        static let f17: UInt16 = 64, numpadPlus: UInt16 = 69, numpadMinus: UInt16 = 78
        static let f18: UInt16 = 79, f19: UInt16 = 80, f20: UInt16 = 90
        static let f5: UInt16 = 96, f6: UInt16 = 97, f7: UInt16 = 98, f3: UInt16 = 99
        static let f8: UInt16 = 100, f9: UInt16 = 101, f11: UInt16 = 103, f13: UInt16 = 105
        static let f16: UInt16 = 106, f14: UInt16 = 107, f10: UInt16 = 109, f12: UInt16 = 111
        static let f15: UInt16 = 113, home: UInt16 = 115, pageUp: UInt16 = 116
        static let forwardDelete: UInt16 = 117, f4: UInt16 = 118, end: UInt16 = 119
        static let f2: UInt16 = 120, pageDown: UInt16 = 121, f1: UInt16 = 122
        static let left: UInt16 = 123, right: UInt16 = 124, down: UInt16 = 125, up: UInt16 = 126
    }

    private static let keyNames: [UInt16: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X",
        8: "C", 9: "V", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y",
        17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=",
        25: "9", 26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U",
        33: "[", 34: "I", 35: "P", 36: "↩", 37: "L", 38: "J", 39: "'", 40: "K",
        41: ";", 42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 48: "⇥",
        49: "Space", 50: "`", 51: "⌫", 53: "⎋",
        64: "F17", 67: "Num*", 69: "Num+", 71: "Clear", 75: "Num/", 76: "⌤", 78: "Num-",
        79: "F18", 80: "F19", 81: "Num=", 82: "Num0", 83: "Num1", 84: "Num2", 85: "Num3",
        86: "Num4", 87: "Num5", 88: "Num6", 89: "Num7", 90: "F20", 91: "Num8", 92: "Num9",
        96: "F5", 97: "F6", 98: "F7", 99: "F3", 100: "F8", 101: "F9", 103: "F11",
        105: "F13", 106: "F16", 107: "F14", 109: "F10", 111: "F12", 113: "F15",
        115: "↖", 116: "⇞", 117: "⌦", 118: "F4", 119: "↘", 120: "F2", 121: "⇟", 122: "F1",
        123: "←", 124: "→", 125: "↓", 126: "↑"
    ]

    static func keyLabel(for keyCode: UInt16) -> String {
        keyNames[keyCode] ?? "Key(\(keyCode))"
    }
}

// MARK: - 可调节参数元数据与步长档位

enum ParameterStepTier: Sendable {
    case fine, standard, coarse

    static func from(modifiers: NSEvent.ModifierFlags) -> ParameterStepTier {
        if modifiers.contains(.option) { return .fine }
        if modifiers.contains(.shift) { return .coarse }
        return .standard
    }
}

enum ParameterAdjustDirection: String, Sendable {
    case increment, decrement, reset
}

struct AdjustableParameterSpec: Identifiable {
    let id: String
    let label: String
    let group: String
    let category: InspectorCategory
    let range: ClosedRange<Double>
    let defaultValue: Double
    let unit: String
    let decimals: Int
    let fineStep: Double
    let standardStep: Double
    let coarseStep: Double
    let photoScoped: Bool

    func step(for tier: ParameterStepTier) -> Double {
        switch tier {
        case .fine: return fineStep
        case .standard: return standardStep
        case .coarse: return coarseStep
        }
    }

    func formattedValue(_ value: Double) -> String {
        let num = String(format: "%.*f", decimals, value)
        let prefix = (range.lowerBound < 0 && value > 0) ? "+" : ""
        return unit.isEmpty ? "\(prefix)\(num)" : "\(prefix)\(num) \(L10n.tr(unit))"
    }

    func normalized(_ value: Double) -> Double {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        return min(max((value - range.lowerBound) / span, 0), 1)
    }

    /// LR 基本面板游标默认遍历顺序（`, / .` 切换）。
    static let basicCycleIDs: [String] = [
        "temperature", "tint",
        "exposure", "contrast", "highlights", "shadows", "whites", "blacks",
        "texture", "clarity", "dehaze", "vibrance", "saturation"
    ]

    private static let stepOverrides: [String: (fine: Double, standard: Double, coarse: Double)] = [
        "exposure": (0.02, 0.10, 0.33),
        "straighten": (0.1, 0.5, 2.0),
        "sharpenRadius": (0.05, 0.10, 0.30),
        "contrastPivot": (0.02, 0.05, 0.15),
        "hslActiveHue": (1, 3, 10),
        "hslActiveSat": (1, 5, 15),
        "hslActiveLum": (1, 5, 15),
        "brushRadius": (0.005, 0.015, 0.04),
        "brushFeather": (0.02, 0.05, 0.15),
        "retouchRadius": (0.005, 0.01, 0.03),
        "retouchFeather": (0.02, 0.05, 0.15)
    ]

    private static func defaultSteps(for range: ClosedRange<Double>, id: String) -> (Double, Double, Double) {
        if let custom = stepOverrides[id] { return custom }
        let span = range.upperBound - range.lowerBound
        if span <= 2.5 { return (0.01, 0.05, 0.15) }
        return (1, 5, 15)
    }

    private static func fromDescriptor(_ d: ParameterDescriptor) -> AdjustableParameterSpec {
        let steps = defaultSteps(for: d.range, id: d.id)
        let precision = d.decimals > 0 ? d.decimals : ((d.range.upperBound - d.range.lowerBound) >= 50 ? 0 : 2)
        return AdjustableParameterSpec(
            id: d.id,
            label: d.label,
            group: d.group,
            category: InspectorCategory.category(for: d.group),
            range: d.range,
            defaultValue: d.defaultValue,
            unit: d.unit,
            decimals: precision,
            fineStep: steps.0,
            standardStep: steps.1,
            coarseStep: steps.2,
            photoScoped: true
        )
    }

    static let all: [AdjustableParameterSpec] = {
        let excludedIDs: Set<String> = ["cropX", "cropY", "cropW", "cropH"]
        var list = ParameterDescriptor.all
            .filter { !excludedIDs.contains($0.id) }
            .map(fromDescriptor)
        let extras: [AdjustableParameterSpec] = [
            .init(id: "parametricHighlights", label: "曲线高光", group: "曲线", category: .color,
                  range: -100...100, defaultValue: 0, unit: "", decimals: 0,
                  fineStep: 1, standardStep: 5, coarseStep: 15, photoScoped: true),
            .init(id: "parametricLights", label: "曲线亮色调", group: "曲线", category: .color,
                  range: -100...100, defaultValue: 0, unit: "", decimals: 0,
                  fineStep: 1, standardStep: 5, coarseStep: 15, photoScoped: true),
            .init(id: "parametricDarks", label: "曲线暗色调", group: "曲线", category: .color,
                  range: -100...100, defaultValue: 0, unit: "", decimals: 0,
                  fineStep: 1, standardStep: 5, coarseStep: 15, photoScoped: true),
            .init(id: "parametricShadows", label: "曲线阴影", group: "曲线", category: .color,
                  range: -100...100, defaultValue: 0, unit: "", decimals: 0,
                  fineStep: 1, standardStep: 5, coarseStep: 15, photoScoped: true),
            .init(id: "contrastPivot", label: "对比中心", group: "基本", category: .light,
                  range: -1...1, defaultValue: 0, unit: "", decimals: 2,
                  fineStep: 0.02, standardStep: 0.05, coarseStep: 0.15, photoScoped: true),
            .init(id: "highlightRolloff", label: "高光滚降", group: "基本", category: .light,
                  range: 0...100, defaultValue: 0, unit: "", decimals: 0,
                  fineStep: 1, standardStep: 5, coarseStep: 15, photoScoped: true),
            .init(id: "hslActiveHue", label: "当前 HSL 色相", group: "HSL · 混色", category: .color,
                  range: -60...60, defaultValue: 0, unit: "", decimals: 0,
                  fineStep: 1, standardStep: 3, coarseStep: 10, photoScoped: true),
            .init(id: "hslActiveSat", label: "当前 HSL 饱和", group: "HSL · 混色", category: .color,
                  range: -100...100, defaultValue: 0, unit: "", decimals: 0,
                  fineStep: 1, standardStep: 5, coarseStep: 15, photoScoped: true),
            .init(id: "hslActiveLum", label: "当前 HSL 明亮", group: "HSL · 混色", category: .color,
                  range: -100...100, defaultValue: 0, unit: "", decimals: 0,
                  fineStep: 1, standardStep: 5, coarseStep: 15, photoScoped: true),
            .init(id: "grainRoughness", label: "颗粒粗糙度", group: "细节", category: .detail,
                  range: 0...1, defaultValue: 0.5, unit: "", decimals: 2,
                  fineStep: 0.01, standardStep: 0.05, coarseStep: 0.15, photoScoped: true),
            .init(id: "brushRadius", label: "画笔大小", group: "局部调整（蒙版）", category: .masks,
                  range: 0.005...0.3, defaultValue: 0.05, unit: "", decimals: 3,
                  fineStep: 0.005, standardStep: 0.015, coarseStep: 0.04, photoScoped: false),
            .init(id: "brushFeather", label: "画笔软边", group: "局部调整（蒙版）", category: .masks,
                  range: 0...1, defaultValue: 0.5, unit: "", decimals: 2,
                  fineStep: 0.02, standardStep: 0.05, coarseStep: 0.15, photoScoped: false),
            .init(id: "retouchRadius", label: "修补大小", group: "细节", category: .detail,
                  range: 0.005...0.2, defaultValue: 0.035, unit: "", decimals: 3,
                  fineStep: 0.005, standardStep: 0.01, coarseStep: 0.03, photoScoped: false),
            .init(id: "retouchFeather", label: "修补软边", group: "细节", category: .detail,
                  range: 0...1, defaultValue: 0.45, unit: "", decimals: 2,
                  fineStep: 0.02, standardStep: 0.05, coarseStep: 0.15, photoScoped: false)
        ]
        list.append(contentsOf: extras)
        return list
    }()

    static let byID: [String: AdjustableParameterSpec] = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
    static func named(_ id: String) -> AdjustableParameterSpec? { byID[id] }
}

// MARK: - 动作注册表（支持游标调节、参数直调、焦点锁定与批处理）

enum ShortcutActionCategory: String, CaseIterable, Identifiable {
    case cursor = "参数游标与通用控制"
    case basicParams = "基础与影调参数"
    case colorDetailParams = "色彩、细节与几何参数"
    case hslAndBrush = "HSL 与画笔修补"
    case workflowAndPresets = "批处理、预设与视图"

    var id: String { rawValue }
}

enum ParameterActionVerb: String, Sendable {
    case focus, increment, decrement, reset
}

struct ShortcutActionDescriptor: Identifiable, Hashable {
    let id: String
    let title: String
    let subtitle: String
    let category: ShortcutActionCategory
    let supportsRepeats: Bool
    let supportsModifierTierScaling: Bool
    var paramSpecID: String? = nil
    var paramVerb: ParameterActionVerb? = nil

    var localizedTitle: String {
        if let paramSpecID, let paramVerb, let spec = AdjustableParameterSpec.named(paramSpecID) {
            let name = L10n.tr(spec.label)
            switch paramVerb {
            case .increment: return "\(name) +"
            case .decrement: return "\(name) -"
            case .focus: return "\(L10n.tr("选中"))：\(name)"
            case .reset: return "\(L10n.tr("复位"))：\(name)"
            }
        }
        return L10n.tr(title)
    }

    var localizedSubtitle: String {
        if let paramSpecID, let paramVerb, let spec = AdjustableParameterSpec.named(paramSpecID) {
            let name = L10n.tr(spec.label)
            switch paramVerb {
            case .increment: return L10n.tr("直调增加 \(name)")
            case .decrement: return L10n.tr("直调减少 \(name)")
            case .focus: return L10n.tr("把焦点锁定到 \(name)，再配合旋钮调节")
            case .reset: return L10n.tr("单参数一键归零复位 \(name)")
            }
        }
        return L10n.tr(subtitle)
    }
}

enum ShortcutActionCatalog {
    static let all: [ShortcutActionDescriptor] = buildCatalog()
    static let byID: [String: ShortcutActionDescriptor] = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

    static func paramFocusID(_ paramID: String) -> String { "param.\(paramID).focus" }
    static func paramIncID(_ paramID: String) -> String { "param.\(paramID).inc" }
    static func paramDecID(_ paramID: String) -> String { "param.\(paramID).dec" }
    static func paramResetID(_ paramID: String) -> String { "param.\(paramID).reset" }

    static let directParamIDs: [String] = [
        "temperature", "tint",
        "exposure", "contrast", "highlights", "shadows", "whites", "blacks",
        "texture", "clarity", "dehaze", "vibrance", "saturation",
        "parametricHighlights", "parametricLights", "parametricDarks", "parametricShadows",
        "sharpen", "sharpenRadius", "sharpenDetail", "denoise", "denoiseColor", "grain", "grainSize", "grainRoughness",
        "vignette", "halation", "clutStrength", "straighten", "perspectiveV", "perspectiveH",
        "hslActiveHue", "hslActiveSat", "hslActiveLum"
    ]

    private static func buildCatalog() -> [ShortcutActionDescriptor] {
        var items: [ShortcutActionDescriptor] = [
            .init(id: "cursor.prevParam", title: "上一个参数", subtitle: "在常用参数游标间向上切换", category: .cursor, supportsRepeats: true, supportsModifierTierScaling: false),
            .init(id: "cursor.nextParam", title: "下一个参数", subtitle: "在常用参数游标间向下切换", category: .cursor, supportsRepeats: true, supportsModifierTierScaling: false),
            .init(id: "activeParam.inc", title: "当前参数增加", subtitle: "增加当前选中参数（配合外设拧/旋钮或 =）", category: .cursor, supportsRepeats: true, supportsModifierTierScaling: true),
            .init(id: "activeParam.dec", title: "当前参数减少", subtitle: "减少当前选中参数（配合外设拧/旋钮或 -）", category: .cursor, supportsRepeats: true, supportsModifierTierScaling: true),
            .init(id: "activeParam.fineInc", title: "当前参数微调增加", subtitle: "以精细步长增加当前选中参数", category: .cursor, supportsRepeats: true, supportsModifierTierScaling: false),
            .init(id: "activeParam.fineDec", title: "当前参数微调减少", subtitle: "以精细步长减少当前选中参数", category: .cursor, supportsRepeats: true, supportsModifierTierScaling: false),
            .init(id: "hoveredParam.inc", title: "调整鼠标指向的滑块 +", subtitle: "调节当前鼠标悬停参数，未悬停时微调当前选中参数", category: .cursor, supportsRepeats: true, supportsModifierTierScaling: true),
            .init(id: "hoveredParam.dec", title: "调整鼠标指向的滑块 -", subtitle: "反向调节当前鼠标悬停参数，未悬停时微调当前选中参数", category: .cursor, supportsRepeats: true, supportsModifierTierScaling: true),
            .init(id: "activeParam.reset", title: "复位当前参数", subtitle: "将当前焦点参数恢复为默认值", category: .cursor, supportsRepeats: false, supportsModifierTierScaling: false)
        ]

        let basicSet = Set(AdjustableParameterSpec.basicCycleIDs)
        for paramID in directParamIDs {
            guard let spec = AdjustableParameterSpec.named(paramID) else { continue }
            let cat: ShortcutActionCategory = basicSet.contains(paramID)
                ? .basicParams
                : (paramID.hasPrefix("hslActive") ? .hslAndBrush : .colorDetailParams)
            items.append(.init(id: paramIncID(paramID), title: spec.label, subtitle: spec.label, category: cat, supportsRepeats: true, supportsModifierTierScaling: true, paramSpecID: paramID, paramVerb: .increment))
            items.append(.init(id: paramDecID(paramID), title: spec.label, subtitle: spec.label, category: cat, supportsRepeats: true, supportsModifierTierScaling: true, paramSpecID: paramID, paramVerb: .decrement))
            items.append(.init(id: paramFocusID(paramID), title: spec.label, subtitle: spec.label, category: cat, supportsRepeats: false, supportsModifierTierScaling: false, paramSpecID: paramID, paramVerb: .focus))
            items.append(.init(id: paramResetID(paramID), title: spec.label, subtitle: spec.label, category: cat, supportsRepeats: false, supportsModifierTierScaling: false, paramSpecID: paramID, paramVerb: .reset))
        }

        items.append(contentsOf: [
            .init(id: "hsl.prevBand", title: "HSL 上一个色相", subtitle: "在红至洋红 8 个色相分区间向前切换", category: .hslAndBrush, supportsRepeats: true, supportsModifierTierScaling: false),
            .init(id: "hsl.nextBand", title: "HSL 下一个色相", subtitle: "在红至洋红 8 个色相分区间向后切换", category: .hslAndBrush, supportsRepeats: true, supportsModifierTierScaling: false),
            .init(id: "hsl.cycleChannel", title: "HSL 切换通道", subtitle: "在色相 / 饱和 / 明亮间循环切换并聚焦", category: .hslAndBrush, supportsRepeats: false, supportsModifierTierScaling: false),
            .init(id: "hsl.activeAdjustInc", title: "HSL 当前通道增加", subtitle: "增加当前选中色相与通道的 HSL 数值", category: .hslAndBrush, supportsRepeats: true, supportsModifierTierScaling: true),
            .init(id: "hsl.activeAdjustDec", title: "HSL 当前通道减少", subtitle: "减少当前选中色相与通道的 HSL 数值", category: .hslAndBrush, supportsRepeats: true, supportsModifierTierScaling: true),
            .init(id: "brush.sizeDec", title: "画笔 / 修补缩小", subtitle: "缩小当前局部画笔或污点修补半径", category: .hslAndBrush, supportsRepeats: true, supportsModifierTierScaling: true),
            .init(id: "brush.sizeInc", title: "画笔 / 修补放大", subtitle: "放大当前局部画笔或污点修补半径", category: .hslAndBrush, supportsRepeats: true, supportsModifierTierScaling: true),
            .init(id: "brush.featherDec", title: "画笔 / 修补减少软边", subtitle: "降低局部画笔或修补羽化值", category: .hslAndBrush, supportsRepeats: true, supportsModifierTierScaling: true),
            .init(id: "brush.featherInc", title: "画笔 / 修补增加软边", subtitle: "提高局部画笔或修补羽化值", category: .hslAndBrush, supportsRepeats: true, supportsModifierTierScaling: true),
            .init(id: "mask.selectSubject", title: "蒙版 · 选择主体", subtitle: "新建 AI 主体选择蒙版并切换到蒙版面板", category: .hslAndBrush, supportsRepeats: false, supportsModifierTierScaling: false),
            .init(id: "mask.selectSky", title: "蒙版 · 选择天空", subtitle: "新建 AI 天空选择蒙版并切换到蒙版面板", category: .hslAndBrush, supportsRepeats: false, supportsModifierTierScaling: false),
            .init(id: "mask.addLinearGradient", title: "蒙版 · 线性渐变", subtitle: "进入线性渐变蒙版绘制模式", category: .hslAndBrush, supportsRepeats: false, supportsModifierTierScaling: false),
            .init(id: "mask.addRadialGradient", title: "蒙版 · 径向渐变", subtitle: "进入径向渐变蒙版绘制模式", category: .hslAndBrush, supportsRepeats: false, supportsModifierTierScaling: false),
            .init(id: "mask.addBrush", title: "蒙版 · 画笔", subtitle: "激活局部蒙版画笔工具", category: .hslAndBrush, supportsRepeats: false, supportsModifierTierScaling: false),
            .init(id: "mask.toggleInvert", title: "蒙版 · 反转选区", subtitle: "反转当前选中蒙版的作用区域", category: .hslAndBrush, supportsRepeats: false, supportsModifierTierScaling: false),
            .init(id: "mask.toggleOverlay", title: "蒙版 · 显隐叠加遮罩", subtitle: "切换当前蒙版红色叠加预览开关", category: .hslAndBrush, supportsRepeats: false, supportsModifierTierScaling: false),

            .init(id: "workflow.prevPhoto", title: "上一张照片", subtitle: "切换上一张可见照片", category: .workflowAndPresets, supportsRepeats: true, supportsModifierTierScaling: false),
            .init(id: "workflow.nextPhoto", title: "下一张照片", subtitle: "切换下一张可见照片", category: .workflowAndPresets, supportsRepeats: true, supportsModifierTierScaling: false),
            .init(id: "workflow.ratingInc", title: "提高星级 (+1)", subtitle: "在当前 0–5 星基础上加 1 星", category: .workflowAndPresets, supportsRepeats: false, supportsModifierTierScaling: false),
            .init(id: "workflow.ratingDec", title: "降低星级 (-1)", subtitle: "在当前 0–5 星基础上减 1 星", category: .workflowAndPresets, supportsRepeats: false, supportsModifierTierScaling: false),
            .init(id: "workflow.pick", title: "标记保留 / 取消标记", subtitle: "切换当前照片的保留旗标", category: .workflowAndPresets, supportsRepeats: false, supportsModifierTierScaling: false),
            .init(id: "workflow.beforeOriginal", title: "显示修改前对比", subtitle: "切换原图与调整后对比", category: .workflowAndPresets, supportsRepeats: false, supportsModifierTierScaling: false),
            .init(id: "workflow.undo", title: "撤销", subtitle: "撤销上一步参数或裁剪操作", category: .workflowAndPresets, supportsRepeats: false, supportsModifierTierScaling: false),
            .init(id: "workflow.redo", title: "重做", subtitle: "恢复已撤销的操作", category: .workflowAndPresets, supportsRepeats: false, supportsModifierTierScaling: false),
            .init(id: "workflow.cropToggle", title: "进入 / 退出裁切", subtitle: "进入或退出自由裁剪与水平矫正模式", category: .workflowAndPresets, supportsRepeats: false, supportsModifierTierScaling: false),
            .init(id: "workflow.copyAdjustments", title: "复制调整参数", subtitle: "将当前照片调色参数复制到剪贴板", category: .workflowAndPresets, supportsRepeats: false, supportsModifierTierScaling: false),
            .init(id: "workflow.pasteAdjustments", title: "直接粘贴调整参数", subtitle: "不弹出同步窗口，直接粘贴已复制的参数", category: .workflowAndPresets, supportsRepeats: false, supportsModifierTierScaling: false),
            .init(id: "workflow.exportDialog", title: "打开导出面板", subtitle: "打开完整照片导出配置面板", category: .workflowAndPresets, supportsRepeats: false, supportsModifierTierScaling: false),
            .init(id: "workflow.exportLastSettings", title: "按上次设置快速导出", subtitle: "直接按上次导出目录与格式导出当前照片", category: .workflowAndPresets, supportsRepeats: false, supportsModifierTierScaling: false),
            .init(id: "workflow.colorLabelRed", title: "标记红色标签 (6)", subtitle: "为当前照片切换红色颜色标签", category: .workflowAndPresets, supportsRepeats: false, supportsModifierTierScaling: false),
            .init(id: "workflow.colorLabelYellow", title: "标记黄色标签 (7)", subtitle: "为当前照片切换黄色颜色标签", category: .workflowAndPresets, supportsRepeats: false, supportsModifierTierScaling: false),
            .init(id: "workflow.colorLabelGreen", title: "标记绿色标签 (8)", subtitle: "为当前照片切换绿色颜色标签", category: .workflowAndPresets, supportsRepeats: false, supportsModifierTierScaling: false),
            .init(id: "workflow.colorLabelBlue", title: "标记蓝色标签 (9)", subtitle: "为当前照片切换蓝色颜色标签", category: .workflowAndPresets, supportsRepeats: false, supportsModifierTierScaling: false),
            .init(id: "workflow.autoTone", title: "自动影调", subtitle: "一键分析并应用自动影调", category: .workflowAndPresets, supportsRepeats: false, supportsModifierTierScaling: false),
            .init(id: "workflow.autoWhiteBalance", title: "自动白平衡", subtitle: "按画面中性区域与场景自动校正白平衡", category: .workflowAndPresets, supportsRepeats: false, supportsModifierTierScaling: false),
            .init(id: "workflow.resetAllParams", title: "重置全部参数", subtitle: "一键还原全部调色参数（支持 ⌘Z 撤销）", category: .workflowAndPresets, supportsRepeats: false, supportsModifierTierScaling: false),
            .init(id: "workflow.cropFlipAspect", title: "横竖裁切切换", subtitle: "切换当前裁剪比例的横竖方向", category: .workflowAndPresets, supportsRepeats: false, supportsModifierTierScaling: false),
            .init(id: "workflow.cropReset", title: "重置裁切与几何", subtitle: "还原裁剪框、角度与透视参数", category: .workflowAndPresets, supportsRepeats: false, supportsModifierTierScaling: false),
            .init(id: "workflow.rotateLeft90", title: "逆时针旋转 90°", subtitle: "将照片逆时针旋转 90°", category: .workflowAndPresets, supportsRepeats: false, supportsModifierTierScaling: false),
            .init(id: "workflow.rotateRight90", title: "顺时针旋转 90°", subtitle: "将照片顺时针旋转 90°", category: .workflowAndPresets, supportsRepeats: false, supportsModifierTierScaling: false),
            .init(id: "workflow.whiteBalancePicker", title: "白平衡吸管", subtitle: "切换画布白平衡灰点取样工具", category: .workflowAndPresets, supportsRepeats: false, supportsModifierTierScaling: false),
            .init(id: "workflow.retouchTool", title: "污点修复（移去）", subtitle: "切换污点修复画笔工具", category: .workflowAndPresets, supportsRepeats: false, supportsModifierTierScaling: false),
            .init(id: "workflow.pixel100", title: "放大镜 (1:1 检查)", subtitle: "切换 1:1 像素放大检视", category: .workflowAndPresets, supportsRepeats: false, supportsModifierTierScaling: false),
            .init(id: "workflow.toggleSidebars", title: "显隐左右侧栏", subtitle: "一键收起或恢复照片列表与调色面板", category: .workflowAndPresets, supportsRepeats: false, supportsModifierTierScaling: false),
            .init(id: "workflow.toggleFullscreen", title: "切换全屏视图", subtitle: "进入或退出 macOS 原生全屏窗口", category: .workflowAndPresets, supportsRepeats: false, supportsModifierTierScaling: false),
            .init(id: "workflow.preset1", title: "应用预设 1", subtitle: "快速套用预设列表第 1 项", category: .workflowAndPresets, supportsRepeats: false, supportsModifierTierScaling: false),
            .init(id: "workflow.preset2", title: "应用预设 2", subtitle: "快速套用预设列表第 2 项", category: .workflowAndPresets, supportsRepeats: false, supportsModifierTierScaling: false),
            .init(id: "workflow.preset3", title: "应用预设 3", subtitle: "快速套用预设列表第 3 项", category: .workflowAndPresets, supportsRepeats: false, supportsModifierTierScaling: false),
            .init(id: "workflow.preset4", title: "应用预设 4", subtitle: "快速套用预设列表第 4 项", category: .workflowAndPresets, supportsRepeats: false, supportsModifierTierScaling: false),
            .init(id: "workflow.photoInfo", title: "照片信息", subtitle: "展开或收起当前照片 EXIF 与关键词面板", category: .workflowAndPresets, supportsRepeats: false, supportsModifierTierScaling: false),
            .init(id: "workflow.aiEdit", title: "AI 修图", subtitle: "打开端侧原生 AI 修图工作台", category: .workflowAndPresets, supportsRepeats: false, supportsModifierTierScaling: false)
        ])
        return items
    }
}

// MARK: - 键位方案、预设与持久化

enum ShortcutPresetKind: String, CaseIterable, Identifiable {
    case peripheralDirect = "peripheral_direct"
    case lrCompatible = "lr_compatible"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .peripheralDirect: return "全功能默认（LR 游标 + 外设直调）"
        case .lrCompatible: return "仅 LR 极简游标"
        }
    }
}

struct ShortcutKeymapPayload: Codable, Equatable {
    var version: Int = 2
    var presetKind: String? = ShortcutPresetKind.peripheralDirect.rawValue
    var bindings: [String: ShortcutKeyBinding]
}

@MainActor
final class ShortcutKeymapStore: ObservableObject {
    @Published private(set) var bindings: [String: ShortcutKeyBinding] = [:]
    @Published private(set) var activePresetKind: ShortcutPresetKind? = .peripheralDirect
    let storageURL: URL?

    private static let sharedDefaultURL: URL = {
        #if PHOS_QA
        return QAWorkspace.root.appendingPathComponent("settings/shortcuts.json")
        #else
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("Phos/shortcuts.json")
        #endif
    }()

    init(storageURL: URL? = nil, loadSaved: Bool = true) {
        self.storageURL = storageURL ?? Self.sharedDefaultURL
        if loadSaved {
            load()
        } else {
            bindings = Self.presetBindings(.peripheralDirect)
            activePresetKind = .peripheralDirect
        }
    }

    func binding(for actionID: String) -> ShortcutKeyBinding? {
        bindings[actionID]
    }

    func conflictingAction(for key: ShortcutKeyBinding, excluding actionID: String) -> String? {
        bindings.first { $0.key != actionID && $0.value == key }?.key
    }

    func setBinding(_ binding: ShortcutKeyBinding?, for actionID: String, removeConflicts: Bool = true) {
        if let binding, removeConflicts {
            for (otherID, otherBinding) in bindings where otherID != actionID && otherBinding == binding {
                bindings.removeValue(forKey: otherID)
            }
        }
        if let binding {
            bindings[actionID] = binding
        } else {
            bindings.removeValue(forKey: actionID)
        }
        activePresetKind = nil
        save()
    }

    func applyPreset(_ kind: ShortcutPresetKind) {
        bindings = Self.presetBindings(kind)
        activePresetKind = kind
        save()
    }

    func exportJSONData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(ShortcutKeymapPayload(version: 2, presetKind: activePresetKind?.rawValue, bindings: bindings))
    }

    func importJSONData(_ data: Data) throws {
        let payload = try JSONDecoder().decode(ShortcutKeymapPayload.self, from: data)
        let validIDs = Set(ShortcutActionCatalog.all.map(\.id))
        var next: [String: ShortcutKeyBinding] = [:]
        for (k, v) in payload.bindings where validIDs.contains(k) {
            next[k] = v
        }
        bindings = next
        activePresetKind = payload.presetKind.flatMap(ShortcutPresetKind.init(rawValue:))
        save()
    }

    private func load() {
        guard let url = storageURL,
              let data = try? Data(contentsOf: url),
              let payload = try? JSONDecoder().decode(ShortcutKeymapPayload.self, from: data) else {
            bindings = Self.presetBindings(.peripheralDirect)
            activePresetKind = .peripheralDirect
            return
        }
        let validIDs = Set(ShortcutActionCatalog.all.map(\.id))
        var loaded: [String: ShortcutKeyBinding] = [:]
        for (k, v) in payload.bindings where validIDs.contains(k) {
            loaded[k] = v
        }
        // 若是早期 v1 未改动的纯极简默认配置，自动升级为默认含外设直调的全功能配置，避免连上外设无参数条件可用
        if payload.version < 2, loaded == Self.presetBindings(.lrCompatible) {
            bindings = Self.presetBindings(.peripheralDirect)
            activePresetKind = .peripheralDirect
            save()
            return
        }
        bindings = loaded
        activePresetKind = payload.presetKind.flatMap(ShortcutPresetKind.init(rawValue:))
    }

    private func save() {
        guard let url = storageURL else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try exportJSONData().write(to: url, options: .atomic)
        } catch {
            // 仅保存用户偏好，失败时不中断调色主流程
        }
    }

    /// 匹配键盘事件，返回命中的动作 ID 与步长倍率档位。
    func resolve(event: NSEvent) -> (actionID: String, tier: ParameterStepTier)? {
        guard let pressed = ShortcutKeyBinding(event: event) else { return nil }
        let mods = pressed.modifiers

        // 1) 精确匹配（包含修饰键完全一致）
        if let exact = bindings.first(where: { $0.value == pressed }) {
            return (exact.key, .standard)
        }

        // 2) 允许小键盘 +/- 作为 activeParam.inc/dec 的等效键（包括配合 Option/Shift 倍率）
        let normalizedPressed: ShortcutKeyBinding
        if pressed.keyCode == ShortcutKeyBinding.ANSI.numpadPlus {
            normalizedPressed = ShortcutKeyBinding(keyCode: ShortcutKeyBinding.ANSI.equal, modifiers: mods)
            if let exact = bindings.first(where: { $0.value == normalizedPressed }) {
                return (exact.key, .standard)
            }
        } else if pressed.keyCode == ShortcutKeyBinding.ANSI.numpadMinus {
            normalizedPressed = ShortcutKeyBinding(keyCode: ShortcutKeyBinding.ANSI.minus, modifiers: mods)
            if let exact = bindings.first(where: { $0.value == normalizedPressed }) {
                return (exact.key, .standard)
            }
        } else {
            normalizedPressed = pressed
        }

        // 3) 若仅额外按住 Option（精细）或 Shift（粗调），回落匹配不带 Option/Shift 的基准键位
        let tier = ParameterStepTier.from(modifiers: mods)
        if tier != .standard {
            let baseMods = mods.subtracting([.option, .shift])
            let base = normalizedPressed.withModifiers(baseMods)
            if let matched = bindings.first(where: {
                $0.value == base && (ShortcutActionCatalog.byID[$0.key]?.supportsModifierTierScaling == true)
            }) {
                return (matched.key, tier)
            }
        }
        return nil
    }

    static func presetBindings(_ kind: ShortcutPresetKind) -> [String: ShortcutKeyBinding] {
        typealias K = ShortcutKeyBinding.ANSI
        var map: [String: ShortcutKeyBinding] = [
            "cursor.prevParam": .init(keyCode: K.comma),
            "cursor.nextParam": .init(keyCode: K.period),
            "activeParam.inc": .init(keyCode: K.equal),
            "activeParam.dec": .init(keyCode: K.minus),
            "activeParam.reset": .init(keyCode: K.r, modifiers: .option),
            "brush.sizeDec": .init(keyCode: K.leftBracket),
            "brush.sizeInc": .init(keyCode: K.rightBracket),
            "brush.featherDec": .init(keyCode: K.leftBracket, modifiers: .shift),
            "brush.featherInc": .init(keyCode: K.rightBracket, modifiers: .shift),
            "workflow.pick": .init(keyCode: K.p),
            "workflow.beforeOriginal": .init(keyCode: K.backslash),
            "workflow.pasteAdjustments": .init(keyCode: K.v, modifiers: [.command, .option]),
            "workflow.exportLastSettings": .init(keyCode: K.e, modifiers: [.command, .option, .shift]),
            "workflow.autoTone": .init(keyCode: K.u, modifiers: .command),
            "workflow.autoWhiteBalance": .init(keyCode: K.u, modifiers: [.command, .shift]),
            "workflow.resetAllParams": .init(keyCode: K.r, modifiers: [.command, .shift])
        ]
        if kind == .peripheralDirect {
            let ctrlOpt: NSEvent.ModifierFlags = [.control, .option]
            let ctrlOptShift: NSEvent.ModifierFlags = [.control, .option, .shift]
            let peripheral: [String: ShortcutKeyBinding] = [
                // 焦点直选（对应外设单击选中参数 + 旋钮调节）
                ShortcutActionCatalog.paramFocusID("exposure"): .init(keyCode: K.one, modifiers: ctrlOpt),
                ShortcutActionCatalog.paramFocusID("temperature"): .init(keyCode: K.two, modifiers: ctrlOpt),
                ShortcutActionCatalog.paramFocusID("tint"): .init(keyCode: K.three, modifiers: ctrlOpt),
                ShortcutActionCatalog.paramFocusID("highlights"): .init(keyCode: K.up, modifiers: ctrlOpt),
                ShortcutActionCatalog.paramFocusID("whites"): .init(keyCode: K.right, modifiers: ctrlOpt),
                ShortcutActionCatalog.paramFocusID("shadows"): .init(keyCode: K.down, modifiers: ctrlOpt),
                ShortcutActionCatalog.paramFocusID("blacks"): .init(keyCode: K.left, modifiers: ctrlOpt),

                // 直调增减（对应外设按住+转动/滚轮组合）
                ShortcutActionCatalog.paramIncID("exposure"): .init(keyCode: K.e, modifiers: ctrlOpt),
                ShortcutActionCatalog.paramDecID("exposure"): .init(keyCode: K.e, modifiers: ctrlOptShift),
                ShortcutActionCatalog.paramIncID("contrast"): .init(keyCode: K.c, modifiers: ctrlOpt),
                ShortcutActionCatalog.paramDecID("contrast"): .init(keyCode: K.c, modifiers: ctrlOptShift),
                ShortcutActionCatalog.paramIncID("temperature"): .init(keyCode: K.t, modifiers: ctrlOpt),
                ShortcutActionCatalog.paramDecID("temperature"): .init(keyCode: K.t, modifiers: ctrlOptShift),
                ShortcutActionCatalog.paramIncID("tint"): .init(keyCode: K.y, modifiers: ctrlOpt),
                ShortcutActionCatalog.paramDecID("tint"): .init(keyCode: K.y, modifiers: ctrlOptShift),
                ShortcutActionCatalog.paramIncID("highlights"): .init(keyCode: K.h, modifiers: ctrlOpt),
                ShortcutActionCatalog.paramDecID("highlights"): .init(keyCode: K.h, modifiers: ctrlOptShift),
                ShortcutActionCatalog.paramIncID("shadows"): .init(keyCode: K.s, modifiers: ctrlOpt),
                ShortcutActionCatalog.paramDecID("shadows"): .init(keyCode: K.s, modifiers: ctrlOptShift),
                ShortcutActionCatalog.paramIncID("whites"): .init(keyCode: K.w, modifiers: ctrlOpt),
                ShortcutActionCatalog.paramDecID("whites"): .init(keyCode: K.w, modifiers: ctrlOptShift),
                ShortcutActionCatalog.paramIncID("blacks"): .init(keyCode: K.b, modifiers: ctrlOpt),
                ShortcutActionCatalog.paramDecID("blacks"): .init(keyCode: K.b, modifiers: ctrlOptShift),
                ShortcutActionCatalog.paramIncID("vibrance"): .init(keyCode: K.v, modifiers: ctrlOpt),
                ShortcutActionCatalog.paramDecID("vibrance"): .init(keyCode: K.v, modifiers: ctrlOptShift),
                ShortcutActionCatalog.paramIncID("saturation"): .init(keyCode: K.a, modifiers: ctrlOpt),
                ShortcutActionCatalog.paramDecID("saturation"): .init(keyCode: K.a, modifiers: ctrlOptShift),
                ShortcutActionCatalog.paramIncID("texture"): .init(keyCode: K.x, modifiers: ctrlOpt),
                ShortcutActionCatalog.paramDecID("texture"): .init(keyCode: K.x, modifiers: ctrlOptShift),
                ShortcutActionCatalog.paramIncID("clarity"): .init(keyCode: K.l, modifiers: ctrlOpt),
                ShortcutActionCatalog.paramDecID("clarity"): .init(keyCode: K.l, modifiers: ctrlOptShift),
                ShortcutActionCatalog.paramIncID("dehaze"): .init(keyCode: K.d, modifiers: ctrlOpt),
                ShortcutActionCatalog.paramDecID("dehaze"): .init(keyCode: K.d, modifiers: ctrlOptShift),
                ShortcutActionCatalog.paramIncID("denoise"): .init(keyCode: K.n, modifiers: ctrlOpt),
                ShortcutActionCatalog.paramDecID("denoise"): .init(keyCode: K.n, modifiers: ctrlOptShift),
                ShortcutActionCatalog.paramIncID("grain"): .init(keyCode: K.g, modifiers: ctrlOpt),
                ShortcutActionCatalog.paramDecID("grain"): .init(keyCode: K.g, modifiers: ctrlOptShift),
                ShortcutActionCatalog.paramIncID("vignette"): .init(keyCode: K.i, modifiers: ctrlOpt),
                ShortcutActionCatalog.paramDecID("vignette"): .init(keyCode: K.i, modifiers: ctrlOptShift),
                ShortcutActionCatalog.paramIncID("straighten"): .init(keyCode: K.rightBracket, modifiers: ctrlOpt),
                ShortcutActionCatalog.paramDecID("straighten"): .init(keyCode: K.leftBracket, modifiers: ctrlOpt),
                ShortcutActionCatalog.paramIncID("sharpen"): .init(keyCode: K.m, modifiers: ctrlOpt),
                ShortcutActionCatalog.paramDecID("sharpen"): .init(keyCode: K.m, modifiers: ctrlOptShift),
                ShortcutActionCatalog.paramIncID("denoiseColor"): .init(keyCode: K.u, modifiers: ctrlOpt),
                ShortcutActionCatalog.paramDecID("denoiseColor"): .init(keyCode: K.u, modifiers: ctrlOptShift),
                ShortcutActionCatalog.paramIncID("grainSize"): .init(keyCode: K.o, modifiers: ctrlOpt),
                ShortcutActionCatalog.paramDecID("grainSize"): .init(keyCode: K.o, modifiers: ctrlOptShift),
                ShortcutActionCatalog.paramIncID("clutStrength"): .init(keyCode: K.j, modifiers: ctrlOpt),
                ShortcutActionCatalog.paramDecID("clutStrength"): .init(keyCode: K.j, modifiers: ctrlOptShift),

                // HSL 与批处理高频工作流
                "hsl.prevBand": .init(keyCode: K.comma, modifiers: ctrlOpt),
                "hsl.nextBand": .init(keyCode: K.period, modifiers: ctrlOpt),
                "hsl.cycleChannel": .init(keyCode: K.slash, modifiers: ctrlOpt),
                "workflow.prevPhoto": .init(keyCode: K.semicolon, modifiers: ctrlOpt),
                "workflow.nextPhoto": .init(keyCode: K.quote, modifiers: ctrlOpt),
                "workflow.ratingInc": .init(keyCode: K.equal, modifiers: ctrlOpt),
                "workflow.ratingDec": .init(keyCode: K.minus, modifiers: ctrlOpt),
                "hoveredParam.inc": .init(keyCode: K.equal, modifiers: ctrlOptShift),
                "hoveredParam.dec": .init(keyCode: K.minus, modifiers: ctrlOptShift),
                "workflow.cropFlipAspect": .init(keyCode: K.r, modifiers: ctrlOpt),
                "workflow.cropReset": .init(keyCode: K.r, modifiers: ctrlOptShift),
                "workflow.whiteBalancePicker": .init(keyCode: K.k, modifiers: ctrlOpt),
                "workflow.retouchTool": .init(keyCode: K.q, modifiers: ctrlOpt),
                "workflow.pixel100": .init(keyCode: K.z, modifiers: ctrlOpt),
                "workflow.toggleFullscreen": .init(keyCode: K.f, modifiers: ctrlOpt),
                "workflow.toggleSidebars": .init(keyCode: K.backslash, modifiers: ctrlOpt),
                "workflow.preset1": .init(keyCode: K.seven, modifiers: ctrlOpt),
                "workflow.preset2": .init(keyCode: K.eight, modifiers: ctrlOpt),
                "workflow.preset3": .init(keyCode: K.nine, modifiers: ctrlOpt),
                "workflow.preset4": .init(keyCode: K.zero, modifiers: ctrlOpt)
            ]
            for (k, v) in peripheral { map[k] = v }
        }
        return map
    }
}

// MARK: - 画布参数反馈 HUD 与防抖历史合并引擎

struct ParameterHUDState: Equatable {
    let id = UUID()
    let parameterID: String
    let title: String
    let valueText: String
    let normalizedValue: Double
    let defaultNormalized: Double
    let subtitle: String?
}

@MainActor
final class ParameterNudgeController {
    private weak var state: AppState?
    private var commitTask: Task<Void, Never>?
    private var hudTask: Task<Void, Never>?
    private var dirtyPhotoID: UUID?
    private(set) var activeHSLChannelIndex: Int = 0 // 0: hue, 1: sat, 2: lum
    var commitDelayNanoseconds: UInt64 = 400_000_000

    init(state: AppState) { self.state = state }

    var hasPendingCommit: Bool { dirtyPhotoID != nil }

    func focusParameter(_ id: String, revealInInspector: Bool = true) {
        guard let state, let spec = AdjustableParameterSpec.named(id) else { return }
        if dirtyPhotoID != nil { flushPendingCommit() }
        state.activeParameterID = id
        state.activeParameterHighlighted = true
        if revealInInspector {
            state.inspectorUI.category = spec.category
            state.inspectorUI.expanded[spec.group] = true
            state.parameterScrollTargetID = id
            state.parameterScrollRevision &+= 1
        }
        showHUD(for: spec, value: currentValue(for: spec, in: state), subtitle: subtitle(for: spec, in: state))
    }

    func stepCursor(delta: Int) {
        guard let state else { return }
        let ids = AdjustableParameterSpec.basicCycleIDs
        guard !ids.isEmpty else { return }
        let nextIndex: Int
        if let current = ids.firstIndex(of: state.activeParameterID) {
            nextIndex = (current + delta + ids.count) % ids.count
        } else {
            nextIndex = delta >= 0 ? 0 : ids.count - 1
        }
        focusParameter(ids[nextIndex], revealInInspector: true)
    }

    @discardableResult
    func adjust(_ id: String, direction: ParameterAdjustDirection, tier: ParameterStepTier = .standard) -> Bool {
        guard let state, let spec = AdjustableParameterSpec.named(id), !state.syncRunning else { return false }
        if spec.photoScoped {
            guard state.source != nil else { return false }
            if state.cropSession != nil, !["straighten", "perspectiveV", "perspectiveH"].contains(id) {
                return false
            }
        }
        if let pendingPhoto = dirtyPhotoID, pendingPhoto != state.current?.id {
            commitTask?.cancel(); commitTask = nil; dirtyPhotoID = nil
        }
        if state.parameterEdits.token != nil {
            state.parameterEdits.finishCurrent()
        }

        let current = currentValue(for: spec, in: state)
        let target: Double
        switch direction {
        case .increment:
            target = snapNearDefault(min(spec.range.upperBound, current + spec.step(for: tier)), spec: spec)
        case .decrement:
            target = snapNearDefault(max(spec.range.lowerBound, current - spec.step(for: tier)), spec: spec)
        case .reset:
            target = spec.defaultValue
        }

        if spec.photoScoped && state.cropSession == nil {
            if dirtyPhotoID == nil {
                dirtyPhotoID = state.current?.id
                state.beginInteractiveEdit()
            }
            applyValue(target, for: spec, in: state)
            scheduleCoalescedCommit()
        } else {
            applyValue(target, for: spec, in: state)
        }

        state.activeParameterID = id
        state.activeParameterHighlighted = true
        let note = direction == .reset ? L10n.tr("已复位") : subtitle(for: spec, in: state)
        showHUD(for: spec, value: target, subtitle: note)
        return true
    }

    func cycleHSLBand(delta: Int) {
        guard let state else { return }
        let count = HSLMix.names.count
        let next = (state.inspectorUI.hslBand + delta + count) % count
        state.inspectorUI.hslBand = next
        state.inspectorUI.category = .color
        state.inspectorUI.expanded["HSL · 混色"] = true
        let channelID = hslChannelID(for: activeHSLChannelIndex)
        state.activeParameterID = channelID
        state.activeParameterHighlighted = true
        if let spec = AdjustableParameterSpec.named(channelID) {
            showHUD(for: spec, value: currentValue(for: spec, in: state), subtitle: L10n.tr(HSLMix.names[next]))
        }
    }

    func cycleHSLChannel() {
        guard state != nil else { return }
        activeHSLChannelIndex = (activeHSLChannelIndex + 1) % 3
        let channelID = hslChannelID(for: activeHSLChannelIndex)
        focusParameter(channelID, revealInInspector: true)
    }

    @discardableResult
    func adjustActiveHSL(direction: ParameterAdjustDirection, tier: ParameterStepTier = .standard) -> Bool {
        guard let state else { return false }
        state.inspectorUI.category = .color
        state.inspectorUI.expanded["HSL · 混色"] = true
        let channelID = hslChannelID(for: activeHSLChannelIndex)
        return adjust(channelID, direction: direction, tier: tier)
    }

    func showBriefMessage(title: String, detail: String, parameterID: String = "") {
        guard let state else { return }
        state.parameterHUD = ParameterHUDState(
            parameterID: parameterID,
            title: title,
            valueText: detail,
            normalizedValue: 0.5,
            defaultNormalized: 0.5,
            subtitle: nil
        )
        scheduleHUDDismiss()
    }

    func flushPendingCommit() {
        commitTask?.cancel()
        commitTask = nil
        guard let state, let pendingID = dirtyPhotoID else { return }
        dirtyPhotoID = nil
        guard pendingID == state.current?.id, state.cropSession == nil else {
            state.cancelInteractiveEdit()
            return
        }
        state.endInteractiveEdit()
        state.endEdit()
    }

    func cancelPendingWithoutCommit() {
        commitTask?.cancel()
        commitTask = nil
        dirtyPhotoID = nil
    }

    private func scheduleCoalescedCommit() {
        commitTask?.cancel()
        let delay = commitDelayNanoseconds
        commitTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            self?.flushPendingCommit()
        }
    }

    private func showHUD(for spec: AdjustableParameterSpec, value: Double, subtitle: String?) {
        guard let state else { return }
        state.parameterHUD = ParameterHUDState(
            parameterID: spec.id,
            title: L10n.tr(spec.label),
            valueText: spec.formattedValue(value),
            normalizedValue: spec.normalized(value),
            defaultNormalized: spec.normalized(spec.defaultValue),
            subtitle: subtitle
        )
        scheduleHUDDismiss()
    }

    private func scheduleHUDDismiss() {
        hudTask?.cancel()
        hudTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 950_000_000)
            guard !Task.isCancelled else { return }
            self?.state?.parameterHUD = nil
        }
    }

    private func hslChannelID(for index: Int) -> String {
        switch index {
        case 1: return "hslActiveSat"
        case 2: return "hslActiveLum"
        default: return "hslActiveHue"
        }
    }

    private func subtitle(for spec: AdjustableParameterSpec, in state: AppState) -> String? {
        if spec.id.hasPrefix("hslActive") {
            let bandName = HSLMix.names[min(max(state.inspectorUI.hslBand, 0), HSLMix.names.count - 1)]
            return L10n.tr(bandName)
        }
        return nil
    }

    private func snapNearDefault(_ value: Double, spec: AdjustableParameterSpec) -> Double {
        let eps = max(1e-9, spec.fineStep * 0.05)
        if abs(value - spec.defaultValue) < eps { return spec.defaultValue }
        return value
    }

    private func currentValue(for spec: AdjustableParameterSpec, in state: AppState) -> Double {
        switch spec.id {
        case "parametricHighlights": return state.params.parametricCurve.highlights
        case "parametricLights": return state.params.parametricCurve.lights
        case "parametricDarks": return state.params.parametricCurve.darks
        case "parametricShadows": return state.params.parametricCurve.shadows
        case "contrastPivot": return state.params.contrastPivot
        case "highlightRolloff": return state.params.highlightRolloff
        case "grainRoughness": return state.params.grainRoughness
        case "hslActiveHue": return state.params.hsl[state.inspectorUI.hslBand].hue
        case "hslActiveSat": return state.params.hsl[state.inspectorUI.hslBand].sat
        case "hslActiveLum": return state.params.hsl[state.inspectorUI.hslBand].lum
        case "brushRadius": return state.brushRadius
        case "brushFeather": return state.brushFeather
        case "retouchRadius": return state.retouchRadius
        case "retouchFeather": return state.retouchFeather
        default:
            return ParameterDescriptor.all.first(where: { $0.id == spec.id }).map { state.params[keyPath: $0.keyPath] } ?? spec.defaultValue
        }
    }

    private func applyValue(_ value: Double, for spec: AdjustableParameterSpec, in state: AppState) {
        switch spec.id {
        case "straighten":
            state.setStraighten(value, constrain: state.cropConstrainToImage)
        case "parametricHighlights":
            var curve = state.params.parametricCurve
            curve.highlights = value
            state.set(\.parametricCurve, curve)
        case "parametricLights":
            var curve = state.params.parametricCurve
            curve.lights = value
            state.set(\.parametricCurve, curve)
        case "parametricDarks":
            var curve = state.params.parametricCurve
            curve.darks = value
            state.set(\.parametricCurve, curve)
        case "parametricShadows":
            var curve = state.params.parametricCurve
            curve.shadows = value
            state.set(\.parametricCurve, curve)
        case "contrastPivot":
            state.set(\.contrastPivot, value)
        case "highlightRolloff":
            state.set(\.highlightRolloff, value)
        case "grainRoughness":
            state.set(\.grainRoughness, value)
        case "hslActiveHue":
            var hsl = state.params.hsl
            hsl[state.inspectorUI.hslBand].hue = value
            state.set(\.hsl, hsl)
        case "hslActiveSat":
            var hsl = state.params.hsl
            hsl[state.inspectorUI.hslBand].sat = value
            state.set(\.hsl, hsl)
        case "hslActiveLum":
            var hsl = state.params.hsl
            hsl[state.inspectorUI.hslBand].lum = value
            state.set(\.hsl, hsl)
        case "brushRadius":
            state.brushRadius = value
        case "brushFeather":
            state.brushFeather = value
        case "retouchRadius":
            state.retouchRadius = value
        case "retouchFeather":
            state.retouchFeather = value
        default:
            if let d = ParameterDescriptor.all.first(where: { $0.id == spec.id }) {
                state.set(d.keyPath, value)
            }
        }
    }
}

// MARK: - 画布参数实时 HUD 浮层

struct ParameterAdjustHUDView: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    let hud: ParameterHUDState

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(hud.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(WorkspaceTokens.primaryText)
                if let subtitle = hud.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(WorkspaceTokens.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(WorkspaceTokens.accent.opacity(0.14), in: Capsule())
                }
                Spacer(minLength: 8)
                Text(hud.valueText)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(WorkspaceTokens.primaryText)
            }
            if !hud.parameterID.isEmpty {
                GeometryReader { g in
                    let w = max(1, g.size.width)
                    let posX = CGFloat(hud.normalizedValue) * w
                    let defX = CGFloat(hud.defaultNormalized) * w
                    ZStack {
                        Capsule()
                            .fill(Color.primary.opacity(0.16))
                            .frame(width: w, height: 3)
                            .position(x: w * 0.5, y: 5)
                        Rectangle()
                            .fill(WorkspaceTokens.secondaryText.opacity(0.55))
                            .frame(width: 1.5, height: 7)
                            .position(x: defX, y: 5)
                        Capsule()
                            .fill(WorkspaceTokens.accent)
                            .frame(width: max(3, abs(posX - defX)), height: 3)
                            .position(x: (posX + defX) * 0.5, y: 5)
                        Circle()
                            .fill(WorkspaceTokens.accent)
                            .frame(width: 9, height: 9)
                            .shadow(color: .black.opacity(0.25), radius: 1.5, y: 0.5)
                            .position(x: min(max(4.5, posX), w - 4.5), y: 5)
                    }
                }
                .frame(height: 10)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(width: 248)
        .workspaceGlassPanel(cornerRadius: 12)
        .allowsHitTesting(false)
    }
}

// MARK: - 快捷键与外设映射设置面板

struct ShortcutCustomizationView: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject private var s: AppState
    @ObservedObject var store: ShortcutKeymapStore
    @State private var query = ""
    @State private var selectedCategory: ShortcutActionCategory? = nil
    @State private var onlyBound = false
    @State private var recordingActionID: String? = nil
    @State private var recorderMonitor: Any? = nil
    @State private var probeMonitor: Any? = nil
    @State private var lastDetectedBinding: ShortcutKeyBinding? = nil
    @State private var lastMatchedTitle: String? = nil
    @State private var statusBanner: String? = nil
    @FocusState private var searchFocused: Bool

    private var filteredActions: [ShortcutActionDescriptor] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return ShortcutActionCatalog.all.filter { action in
            if let selectedCategory, action.category != selectedCategory { return false }
            if onlyBound && store.binding(for: action.id) == nil { return false }
            guard !q.isEmpty else { return true }
            return action.localizedTitle.localizedCaseInsensitiveContains(q)
                || action.localizedSubtitle.localizedCaseInsensitiveContains(q)
                || action.id.localizedCaseInsensitiveContains(q)
                || (store.binding(for: action.id)?.displayString.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Menu {
                    ForEach(ShortcutPresetKind.allCases) { preset in
                        Button(L10n.tr(preset.title)) {
                            stopRecording()
                            store.applyPreset(preset)
                            statusBanner = L10n.tr("已切换至预设：\(L10n.tr(preset.title))")
                        }
                    }
                } label: {
                    Label(L10n.tr("套用键位预设"), systemImage: "keyboard.badge.ellipsis")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .controlSize(.small)

                Button(L10n.tr("导入映射…")) { importKeymap() }
                    .controlSize(.small)
                Button(L10n.tr("导出映射…")) { exportKeymap() }
                    .controlSize(.small)

                Spacer()

                Toggle(L10n.tr("仅显示已绑定"), isOn: $onlyBound)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11))
            }

            HStack(spacing: 8) {
                TextField(L10n.tr("搜索参数或动作（如曝光、色温、预设）…"), text: $query)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11.5))
                    .focused($searchFocused)

                Picker("", selection: $selectedCategory) {
                    Text(L10n.tr("全部分类")).tag(ShortcutActionCategory?.none)
                    ForEach(ShortcutActionCategory.allCases) { cat in
                        Text(L10n.tr(cat.rawValue)).tag(ShortcutActionCategory?.some(cat))
                    }
                }
                .labelsHidden()
                .frame(width: 176)
                .controlSize(.small)
            }

            HStack(spacing: 8) {
                Image(systemName: lastDetectedBinding == nil ? "gamecontroller" : (lastMatchedTitle == nil ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(lastDetectedBinding == nil ? Color.secondary : (lastMatchedTitle == nil ? Color.orange : WorkspaceTokens.accent))
                if let detected = lastDetectedBinding {
                    if let matched = lastMatchedTitle {
                        Text(L10n.tr("已收到外设按键 \(detected.displayString) → 匹配动作「\(matched)」"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(WorkspaceTokens.primaryText)
                            .lineLimit(1)
                    } else {
                        Text(L10n.tr("已收到按键 \(detected.displayString)，当前未绑定任何参数（可点下方按钮录制绑定）"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                } else {
                    Text(L10n.tr("外设信号检测：现在按一下外设按键或拧动旋钮，可验证按键是否已传入 Phos"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Button(L10n.tr("辅助功能权限…")) {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .controlSize(.mini)
                .help(L10n.tr("外设驱动需在系统隐私设置中开启「辅助功能」权限后才能向 Phos 发送快捷键"))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))

            if let statusBanner {
                Text(statusBanner)
                    .font(.system(size: 10.5))
                    .foregroundStyle(WorkspaceTokens.accent)
                    .lineLimit(1)
            }

            ScrollView {
                LazyVStack(spacing: 5) {
                    ForEach(filteredActions) { action in
                        let current = store.binding(for: action.id)
                        let recording = recordingActionID == action.id
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(action.localizedTitle)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(WorkspaceTokens.primaryText)
                                Text(action.localizedSubtitle)
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            Button {
                                if recording { stopRecording() }
                                else { startRecording(for: action.id) }
                            } label: {
                                Text(recording
                                     ? L10n.tr("请按快捷键（Esc 取消）…")
                                     : (current?.displayString ?? L10n.tr("点击录制")))
                                    .font(.system(size: 10.5, weight: .semibold, design: recording ? .default : .monospaced))
                                    .foregroundStyle(recording ? .white : (current == nil ? .secondary : WorkspaceTokens.primaryText))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .frame(minWidth: 104)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(recording ? WorkspaceTokens.accent : Color.primary.opacity(current == nil ? 0.04 : 0.09))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .strokeBorder(recording ? WorkspaceTokens.accent : WorkspaceTokens.hairline, lineWidth: 0.6)
                                    )
                            }
                            .buttonStyle(.plain)

                            Button {
                                stopRecording()
                                store.setBinding(nil, for: action.id)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(current == nil ? Color.clear : Color.secondary.opacity(0.75))
                            }
                            .buttonStyle(.plain)
                            .disabled(current == nil)
                            .help(L10n.tr("清除此快捷键"))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 7))
                    }
                    if filteredActions.isEmpty {
                        Text(L10n.tr("没有匹配的快捷键动作"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 28)
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(height: 330)

            Text(L10n.tr("提示：外设建议映射为 F13–F20 或 ⌃⌥ 组合键以完全避开系统冲突；调节参数时按住 Option 微调、Shift 粗调，悬停滑块可用 ↑ / ↓ 调节。"))
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { startProbeMonitor() }
        .onDisappear { stopProbeMonitor(); stopRecording() }
    }

    private func startProbeMonitor() {
        stopProbeMonitor()
        probeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated {
                guard self.recordingActionID == nil else { return event }
                let mods = event.modifierFlags.intersection(ShortcutKeyBinding.trackedModifiers)
                let isShortcutLike = !mods.intersection([.control, .option, .command]).isEmpty || ShortcutKeyBinding.isExtendedFunctionKey(event.keyCode)
                if self.searchFocused && !isShortcutLike { return event }
                if let binding = ShortcutKeyBinding(event: event) {
                    self.lastDetectedBinding = binding
                    if let hit = self.store.resolve(event: event), let desc = ShortcutActionCatalog.byID[hit.actionID] {
                        self.lastMatchedTitle = desc.localizedTitle
                    } else {
                        self.lastMatchedTitle = nil
                    }
                }
                return event
            }
        }
    }

    private func stopProbeMonitor() {
        if let probeMonitor {
            NSEvent.removeMonitor(probeMonitor)
            self.probeMonitor = nil
        }
    }

    private func startRecording(for actionID: String) {
        stopRecording()
        recordingActionID = actionID
        recorderMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated {
                guard let targetID = self.recordingActionID else { return event }
                let cleanMods = event.modifierFlags.intersection(ShortcutKeyBinding.trackedModifiers)
                if event.keyCode == ShortcutKeyBinding.ANSI.escape && cleanMods.isEmpty {
                    self.stopRecording()
                    return nil
                }
                guard let captured = ShortcutKeyBinding(event: event) else { return nil }
                if let conflictID = self.store.conflictingAction(for: captured, excluding: targetID),
                   let conflictDesc = ShortcutActionCatalog.byID[conflictID] {
                    self.statusBanner = L10n.tr("已覆盖「\(conflictDesc.localizedTitle)」的原绑定 \(captured.displayString)")
                } else {
                    self.statusBanner = nil
                }
                self.store.setBinding(captured, for: targetID, removeConflicts: true)
                self.stopRecording()
                return nil
            }
        }
    }

    private func stopRecording() {
        if let recorderMonitor {
            NSEvent.removeMonitor(recorderMonitor)
            self.recorderMonitor = nil
        }
        recordingActionID = nil
    }

    private func exportKeymap() {
        stopRecording()
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Phos-Keymap.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try store.exportJSONData().write(to: url, options: .atomic)
            statusBanner = L10n.tr("已导出键位配置：\(url.lastPathComponent)")
        } catch {
            statusBanner = L10n.tr("导出失败：\(error.localizedDescription)")
        }
    }

    private func importKeymap() {
        stopRecording()
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            try store.importJSONData(data)
            statusBanner = L10n.tr("已导入键位配置：\(url.lastPathComponent)")
        } catch {
            statusBanner = L10n.tr("导入失败：\(error.localizedDescription)")
        }
    }
}
