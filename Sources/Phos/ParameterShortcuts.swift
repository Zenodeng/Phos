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

/// N14：把「现用键位」转成 SwiftUI 菜单快捷键，供编辑菜单的撤销 / 重做与显示菜单的分割对比使用。
/// 无法用 SwiftUI `KeyEquivalent` 表达的键（如 F5）返回 nil，由窗口键盘分发兜底。
extension ShortcutKeyBinding {
    var menuKeyboardShortcut: KeyboardShortcut? {
        let mods = modifiers
        var m: EventModifiers = []
        if mods.contains(.control) { m.insert(.control) }
        if mods.contains(.option) { m.insert(.option) }
        if mods.contains(.shift) { m.insert(.shift) }
        if mods.contains(.command) { m.insert(.command) }
        switch keyCode {
        case ANSI.returnKey: return KeyboardShortcut(.return, modifiers: m)
        case ANSI.tab: return KeyboardShortcut(.tab, modifiers: m)
        case ANSI.space: return KeyboardShortcut(.space, modifiers: m)
        case ANSI.delete: return KeyboardShortcut(.delete, modifiers: m)
        case ANSI.forwardDelete: return KeyboardShortcut(.deleteForward, modifiers: m)
        case ANSI.escape: return KeyboardShortcut(.escape, modifiers: m)
        case ANSI.left: return KeyboardShortcut(.leftArrow, modifiers: m)
        case ANSI.right: return KeyboardShortcut(.rightArrow, modifiers: m)
        case ANSI.down: return KeyboardShortcut(.downArrow, modifiers: m)
        case ANSI.up: return KeyboardShortcut(.upArrow, modifiers: m)
        case ANSI.home: return KeyboardShortcut(.home, modifiers: m)
        case ANSI.end: return KeyboardShortcut(.end, modifiers: m)
        case ANSI.pageUp: return KeyboardShortcut(.pageUp, modifiers: m)
        case ANSI.pageDown: return KeyboardShortcut(.pageDown, modifiers: m)
        default:
            let label = Self.keyLabel(for: keyCode).lowercased()
            guard label.count == 1, let ch = label.first else { return nil }
            return KeyboardShortcut(KeyEquivalent(ch), modifiers: m)
        }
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

extension Notification.Name {
    static let phosShortcutKeymapDidChange = Notification.Name("phos.shortcutKeymapDidChange")
}

struct ReservedShortcutDescriptor: Identifiable, Equatable {
    let id: String
    let title: String
    /// 英文标题（手册/速查说明占用者时使用；缺省沿用中文 title）。
    var titleEn: String? = nil
    let scope: String
    let binding: ShortcutKeyBinding
    let companionActionID: String?
    /// N14：该内置默认键就是伴随动作的唯一默认键（撤销/重做）——改绑后随动作走，不再显示旧键。
    var isPrimaryDefault: Bool = false

    static let all: [ReservedShortcutDescriptor] = {
        typealias K = ShortcutKeyBinding.ANSI
        return [
            .init(id: "builtin.export", title: "导出当前 / 所选照片", scope: "文件菜单 / 顶栏", binding: .init(keyCode: K.e, modifiers: .command), companionActionID: nil),
            .init(id: "builtin.openFolder", title: "打开文件夹", scope: "文件菜单", binding: .init(keyCode: K.o, modifiers: .command), companionActionID: nil),
            .init(id: "builtin.importFromCard", title: "从存储卡导入", scope: "文件菜单", binding: .init(keyCode: K.i, modifiers: [.command, .shift]), companionActionID: nil),
            .init(id: "builtin.merge", title: "多重曝光与全景合成", scope: "文件菜单", binding: .init(keyCode: K.m, modifiers: [.command, .shift]), companionActionID: nil),
            .init(id: "builtin.undo", title: "撤销", titleEn: "Undo", scope: "编辑菜单", binding: .init(keyCode: K.z, modifiers: .command), companionActionID: "workflow.undo", isPrimaryDefault: true),
            .init(id: "builtin.redo", title: "重做", titleEn: "Redo", scope: "编辑菜单", binding: .init(keyCode: K.z, modifiers: [.command, .shift]), companionActionID: "workflow.redo", isPrimaryDefault: true),
            .init(id: "builtin.selectAllPhotos", title: "全选照片", scope: "编辑菜单 / 浏览器", binding: .init(keyCode: K.a, modifiers: .command), companionActionID: nil),
            .init(id: "builtin.deselectAllPhotos", title: "取消全选", scope: "编辑菜单 / 浏览器", binding: .init(keyCode: K.d, modifiers: .command), companionActionID: nil),
            .init(id: "builtin.copyAdjustments", title: "复制调整 (编辑菜单 ⇧⌘C)", scope: "编辑菜单", binding: .init(keyCode: K.c, modifiers: [.command, .shift]), companionActionID: "workflow.copyAdjustments"),
            .init(id: "builtin.copyAlias", title: "复制调整 (画布焦点 ⌘C)", scope: "主窗口非文本焦点", binding: .init(keyCode: K.c, modifiers: .command), companionActionID: "workflow.copyAdjustments"),
            .init(id: "builtin.pasteAlias", title: "直接粘贴调整 (画布焦点 ⌘V)", scope: "主窗口非文本焦点", binding: .init(keyCode: K.v, modifiers: .command), companionActionID: "workflow.pasteAdjustments"),
            .init(id: "builtin.sync", title: "同步调整", scope: "编辑菜单", binding: .init(keyCode: K.v, modifiers: [.command, .shift]), companionActionID: nil),
            .init(id: "builtin.snapshots", title: "命名快照", scope: "编辑菜单", binding: .init(keyCode: K.s, modifiers: [.command, .shift]), companionActionID: nil),
            .init(id: "builtin.createVC", title: "创建虚拟副本", scope: "照片菜单", binding: .init(keyCode: K.quote, modifiers: .command), companionActionID: nil),
            .init(id: "builtin.photoInfo", title: "照片信息", scope: "照片菜单", binding: .init(keyCode: K.i, modifiers: .command), companionActionID: nil),
            .init(id: "builtin.cropCmd", title: "裁剪 (内置 R)", scope: "调整菜单 / 主画布", binding: .init(keyCode: K.r), companionActionID: "workflow.cropToggle"),
            .init(id: "builtin.fit", title: "适合窗口", scope: "显示菜单", binding: .init(keyCode: K.zero, modifiers: .command), companionActionID: nil),
            .init(id: "builtin.pixel100", title: "1:1 检查", scope: "显示菜单", binding: .init(keyCode: K.one, modifiers: .command), companionActionID: nil),
            .init(id: "builtin.fullRes", title: "全像素预览", scope: "显示菜单", binding: .init(keyCode: K.one, modifiers: [.command, .shift]), companionActionID: nil),
            .init(id: "builtin.beforeCmd", title: "前后对比 (内置 B)", scope: "显示菜单 / 主画布", binding: .init(keyCode: K.b), companionActionID: "workflow.beforeOriginal"),
            .init(id: "builtin.beforeSplit", title: "同几何分割对比", titleEn: "Geometry-Aligned Split", scope: "显示菜单", binding: .init(keyCode: K.b, modifiers: [.command, .option]), companionActionID: nil),
            .init(id: "builtin.aiCmd", title: "端侧原生 AI 工作台", scope: "AI 菜单", binding: .init(keyCode: K.a, modifiers: [.command, .shift]), companionActionID: nil),
            .init(id: "builtin.shortcuts", title: "快捷键速查", scope: "帮助菜单", binding: .init(keyCode: K.slash, modifiers: .command), companionActionID: nil),
            .init(id: "builtin.reject", title: "淘汰 / 取消淘汰", scope: "主窗口 / 选片", binding: .init(keyCode: K.x), companionActionID: nil),
            .init(id: "builtin.grid", title: "网格视图", scope: "主窗口", binding: .init(keyCode: K.g), companionActionID: nil),
            .init(id: "builtin.compare", title: "双图同步对比", scope: "主窗口", binding: .init(keyCode: K.c), companionActionID: nil),
            .init(id: "builtin.survey", title: "多图同屏选片", scope: "主窗口", binding: .init(keyCode: K.n), companionActionID: nil),
            .init(id: "builtin.clipping", title: "高光/暗部溢出警示", scope: "主窗口", binding: .init(keyCode: K.j), companionActionID: nil),
            .init(id: "builtin.cropMenu", title: "裁剪", scope: "主窗口", binding: .init(keyCode: K.r, modifiers: .command), companionActionID: nil),
            .init(id: "builtin.beforeMenu", title: "前后对比", scope: "主窗口", binding: .init(keyCode: K.b, modifiers: .command), companionActionID: nil),
            .init(id: "builtin.workspaceBrowse", title: "选片工作区", scope: "主窗口", binding: .init(keyCode: K.one, modifiers: [.control, .command]), companionActionID: nil),
            .init(id: "builtin.workspaceEdit", title: "编辑工作区", scope: "主窗口", binding: .init(keyCode: K.two, modifiers: [.control, .command]), companionActionID: nil),
            .init(id: "builtin.browser", title: "显示或隐藏照片浏览器", scope: "主窗口", binding: .init(keyCode: K.one, modifiers: [.option, .command]), companionActionID: nil),
            .init(id: "builtin.inspector", title: "显示或隐藏调整面板", scope: "主窗口", binding: .init(keyCode: K.two, modifiers: [.option, .command]), companionActionID: nil),
            .init(id: "builtin.dock", title: "开关横竖构图自动切换", scope: "主窗口", binding: .init(keyCode: K.l, modifiers: [.option, .command]), companionActionID: nil),
            .init(id: "builtin.reference", title: "参考视图", scope: "主窗口", binding: .init(keyCode: K.r, modifiers: .shift), companionActionID: nil),
            .init(id: "builtin.softProof", title: "软打样", scope: "主窗口", binding: .init(keyCode: K.s, modifiers: .shift), companionActionID: nil),
            .init(id: "builtin.newWindow", title: "新建窗口", scope: "主窗口", binding: .init(keyCode: K.n, modifiers: .command), companionActionID: nil),
            .init(id: "builtin.masks", title: "局部蒙版", scope: "主窗口", binding: .init(keyCode: K.m), companionActionID: nil),
            .init(id: "builtin.brush", title: "局部画笔", scope: "主窗口", binding: .init(keyCode: K.k), companionActionID: "mask.addBrush"),
            .init(id: "builtin.overlay", title: "显示或隐藏当前蒙版", scope: "主窗口", binding: .init(keyCode: K.o), companionActionID: "mask.toggleOverlay"),
            .init(id: "builtin.infoKey", title: "照片信息", scope: "主窗口", binding: .init(keyCode: K.i), companionActionID: "workflow.photoInfo"),
            .init(id: "builtin.aiKey", title: "AI 修图", scope: "主窗口", binding: .init(keyCode: K.a), companionActionID: "workflow.aiEdit"),
            .init(id: "builtin.rating0", title: "清除评分", scope: "主窗口", binding: .init(keyCode: K.zero), companionActionID: nil),
            .init(id: "builtin.rating1", title: "1 星", scope: "主窗口", binding: .init(keyCode: K.one), companionActionID: nil),
            .init(id: "builtin.rating2", title: "2 星", scope: "主窗口", binding: .init(keyCode: K.two), companionActionID: nil),
            .init(id: "builtin.rating3", title: "3 星", scope: "主窗口", binding: .init(keyCode: K.three), companionActionID: nil),
            .init(id: "builtin.rating4", title: "4 星", scope: "主窗口", binding: .init(keyCode: K.four), companionActionID: nil),
            .init(id: "builtin.rating5", title: "5 星", scope: "主窗口", binding: .init(keyCode: K.five), companionActionID: nil),
            .init(id: "builtin.colorRed", title: "红", scope: "主窗口", binding: .init(keyCode: K.six), companionActionID: "workflow.colorLabelRed"),
            .init(id: "builtin.colorYellow", title: "黄", scope: "主窗口", binding: .init(keyCode: K.seven), companionActionID: "workflow.colorLabelYellow"),
            .init(id: "builtin.colorGreen", title: "绿", scope: "主窗口", binding: .init(keyCode: K.eight), companionActionID: "workflow.colorLabelGreen"),
            .init(id: "builtin.colorBlue", title: "蓝", scope: "主窗口", binding: .init(keyCode: K.nine), companionActionID: "workflow.colorLabelBlue"),
            .init(id: "builtin.closeWindow", title: "关闭窗口 (系统)", scope: "macOS 系统", binding: .init(keyCode: K.w, modifiers: .command), companionActionID: nil),
            .init(id: "builtin.quitApp", title: "退出应用 (系统)", scope: "macOS 系统", binding: .init(keyCode: K.q, modifiers: .command), companionActionID: nil)
        ]
    }()
}

enum ShortcutKeymapImportError: LocalizedError {
    case unsupportedVersion(Int)
    case noRecognizedActions
    case duplicateBindings([(key: ShortcutKeyBinding, actionIDs: [String])])

    var errorDescription: String? {
        switch self {
        case .unsupportedVersion(let version):
            return L10n.tr("不支持的快捷键配置版本 v\(version)，已保留原有键位映射。")
        case .noRecognizedActions:
            return L10n.tr("文件中不包含任何可识别的 Phos 动作，已保留原有键位映射。")
        case .duplicateBindings(let items):
            let keys = items.map { $0.key.displayString }.joined(separator: "、")
            return L10n.tr("配置文件存在重复快捷键（\(keys)），请先为重复项选择目标动作。")
        }
    }
}

struct ShortcutKeymapImportPreview {
    let payloadVersion: Int
    let presetKind: ShortcutPresetKind?
    let recognizedCount: Int
    let ignoredUnknownActions: [String]
    let duplicateGroups: [(key: ShortcutKeyBinding, actionIDs: [String])]
    let overwrittenCount: Int
    let data: Data
}

struct ShortcutKeymapPayload: Codable, Equatable {
    var version: Int = 2
    var presetKind: String? = ShortcutPresetKind.peripheralDirect.rawValue
    var bindings: [String: ShortcutKeyBinding]
    var disabledActions: [String]? = nil
    var previousCustomBindings: [String: ShortcutKeyBinding]? = nil
    var previousDisabledActions: [String]? = nil

    init(
        version: Int = 2,
        presetKind: String? = ShortcutPresetKind.peripheralDirect.rawValue,
        bindings: [String: ShortcutKeyBinding],
        disabledActions: [String]? = nil,
        previousCustomBindings: [String: ShortcutKeyBinding]? = nil,
        previousDisabledActions: [String]? = nil
    ) {
        self.version = version
        self.presetKind = presetKind
        self.bindings = bindings
        self.disabledActions = disabledActions
        self.previousCustomBindings = previousCustomBindings
        self.previousDisabledActions = previousDisabledActions
    }
}

@MainActor
final class ShortcutKeymapStore: ObservableObject {
    static let shared = ShortcutKeymapStore()

    @Published private(set) var bindings: [String: ShortcutKeyBinding] = [:]
    @Published private(set) var disabledActions: Set<String> = []
    @Published private(set) var activePresetKind: ShortcutPresetKind? = .peripheralDirect
    @Published private(set) var lastSaveError: String? = nil
    @Published private(set) var hasUnsavedChanges: Bool = false
    @Published private(set) var previousCustomBindings: [String: ShortcutKeyBinding]? = nil
    @Published private(set) var previousDisabledActions: Set<String> = []

    var canRestorePreviousCustomBindings: Bool { previousCustomBindings != nil }

    let storageURL: URL?
    private var keyToAction: [ShortcutKeyBinding: String] = [:]
    private var tierScalableKeyToAction: [ShortcutKeyBinding: String] = [:]
    private var syncedDiskData: Data? = nil
    private var notificationToken: NSObjectProtocol? = nil

    /// K09：写盘失败时回滚到原有效键位；把这次未落盘的变更留作「待重试」，修复路径后可 retrySave() 再落盘。
    private struct KeymapStateSnapshot {
        let bindings: [String: ShortcutKeyBinding]
        let disabledActions: Set<String>
        let activePresetKind: ShortcutPresetKind?
        let previousCustomBindings: [String: ShortcutKeyBinding]?
        let previousDisabledActions: Set<String>
    }
    private var pendingFailedState: KeymapStateSnapshot? = nil

    private func snapshotState() -> KeymapStateSnapshot {
        KeymapStateSnapshot(bindings: bindings, disabledActions: disabledActions,
                            activePresetKind: activePresetKind,
                            previousCustomBindings: previousCustomBindings,
                            previousDisabledActions: previousDisabledActions)
    }

    private func applySnapshot(_ s: KeymapStateSnapshot) {
        bindings = s.bindings
        disabledActions = s.disabledActions
        activePresetKind = s.activePresetKind
        previousCustomBindings = s.previousCustomBindings
        previousDisabledActions = s.previousDisabledActions
    }

    /// 写入成功即保留新状态；失败则恢复 before，并把「本来想写入的状态」记入 pendingFailedState。
    private func persistOrRollback(_ before: KeymapStateSnapshot) {
        if save() {
            pendingFailedState = nil
            return
        }
        pendingFailedState = snapshotState()
        applySnapshot(before)
        rebuildKeyIndex()
        hasUnsavedChanges = true
    }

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
            disabledActions = []
            activePresetKind = .peripheralDirect
            rebuildKeyIndex()
        }
        registerSyncObserver()
    }

    deinit {
        if let token = notificationToken {
            NotificationCenter.default.removeObserver(token)
        }
    }

    private func registerSyncObserver() {
        notificationToken = NotificationCenter.default.addObserver(
            forName: .phosShortcutKeymapDidChange,
            object: nil,
            queue: nil
        ) { [weak self] note in
            let postedURL = note.userInfo?["url"] as? URL
            MainActor.assumeIsolated {
                guard let self,
                      note.object as AnyObject? !== self,
                      let ownURL = self.storageURL?.standardizedFileURL,
                      ownURL == postedURL?.standardizedFileURL else { return }
                self.load()
            }
        }
    }

    private func rebuildKeyIndex() {
        var exact: [ShortcutKeyBinding: String] = [:]
        var scalable: [ShortcutKeyBinding: String] = [:]
        for actionID in bindings.keys.sorted() {
            guard let binding = bindings[actionID] else { continue }
            if exact[binding] == nil {
                exact[binding] = actionID
            }
            if ShortcutActionCatalog.byID[actionID]?.supportsModifierTierScaling == true,
               scalable[binding] == nil {
                scalable[binding] = actionID
            }
        }
        keyToAction = exact
        tierScalableKeyToAction = scalable
    }

    func binding(for actionID: String) -> ShortcutKeyBinding? {
        bindings[actionID]
    }

    func allowsBuiltinFallback(for actionID: String) -> Bool {
        bindings[actionID] == nil && !disabledActions.contains(actionID)
    }

    /// K11/K02：内置别名键（⌘C、⌘V、B 等）是否仍生效——只有用户明确「清除」该动作的绑定时才停用。
    func allowsBuiltinAlias(for actionID: String) -> Bool {
        !disabledActions.contains(actionID)
    }

    /// A key explicitly assigned to another action is no longer an alias.
    func ownsShortcut(_ key: ShortcutKeyBinding, for actionID: String) -> Bool {
        if let actual = keyToAction[key] { return actual == actionID }
        return allowsBuiltinAlias(for: actionID)
    }

    var ownsCopyMenuShortcut: Bool {
        ownsShortcut(.init(keyCode: ShortcutKeyBinding.ANSI.c, modifiers: [.command, .shift]), for: "workflow.copyAdjustments")
    }

    /// AppKit draws ⇧⌘C next to the menu item. Show only the other bindings in its title.
    var copyMenuLabel: String {
        let title = L10n.tr("复制调整")
        let keys = shortcutLabels(for: "workflow.copyAdjustments").filter { $0 != "⇧⌘C" }
        return keys.isEmpty ? title : title + " (" + keys.joined(separator: " / ") + ")"
    }

    private func usesFallbackOnly(_ id: String) -> Bool {
        switch id {
        case "workflow.copyAdjustments", "workflow.pasteAdjustments", "workflow.beforeOriginal": return false
        default: return true
        }
    }

    /// Keep the replaceable defaults (backslash, ⌥⌘V) in the keymap. Only
    /// actual fallback keys belong here, so a rebind never advertises a stale key.
    func builtinAliasHint(for actionID: String) -> String? {
        guard allowsBuiltinAlias(for: actionID) else { return nil }
        if usesFallbackOnly(actionID) && !allowsBuiltinFallback(for: actionID) { return nil }
        let aliases = ReservedShortcutDescriptor.all.compactMap { desc -> String? in
            guard desc.companionActionID == actionID, ownsShortcut(desc.binding, for: actionID) else { return nil }
            return desc.binding.displayString
        }
        if aliases.count == 2 && actionID == "workflow.copyAdjustments" { return "⌘C / ⇧⌘C" }
        return aliases.isEmpty ? nil : aliases.joined(separator: " / ")
    }

    private func shortcutLabels(for actionID: String, builtinAlias: String? = nil) -> [String] {
        guard allowsBuiltinAlias(for: actionID) else { return [] }
        let known = ReservedShortcutDescriptor.all.contains { $0.companionActionID == actionID }
        let aliases = known ? builtinAliasHint(for: actionID) : builtinAlias
        var keys = (aliases ?? "").components(separatedBy: " / ").filter { !$0.isEmpty }
        if let key = bindings[actionID]?.displayString, !keys.contains(key) { keys.append(key) }
        return keys
    }

    func mergedShortcutHint(for actionID: String, builtinAlias: String? = nil) -> String? {
        let keys = shortcutLabels(for: actionID, builtinAlias: builtinAlias)
        return keys.isEmpty ? nil : keys.joined(separator: " / ")
    }

    func displayHint(for actionID: String, builtinAlias: String? = nil) -> String? {
        if !usesFallbackOnly(actionID) { return mergedShortcutHint(for: actionID) }
        if let custom = bindings[actionID]?.displayString { return custom }
        if disabledActions.contains(actionID) { return nil }
        return builtinAlias
    }

    /// Static menu actions and configurable bindings share one source of truth
    /// in the quick guide and the manual. A dash means the binding was removed.
    func guideKey(_ id: String, fallback: String = "—") -> String {
        if let desc = ReservedShortcutDescriptor.all.first(where: { $0.id == id }) {
            // N14：撤销 / 重做这类「菜单默认键 = workflow 动作默认键」的主默认键与 workflow 动作
            // 共用同一解析：未改绑→默认键，改绑→新键，清除→—。不能继续把旧默认键当成仍可用。
            if desc.isPrimaryDefault, let companion = desc.companionActionID {
                return guideKey(companion, fallback: fallback)
            }
            return keyToAction[desc.binding] == nil ? desc.binding.displayString : "—"
        }
        guard ShortcutActionCatalog.byID[id] != nil else { return fallback }
        return mergedShortcutHint(for: id) ?? "—"
    }

    /// N14：手册/速查显示用——有现用键就给键位；没有就给出「未绑定 / 被谁占用」的可读说明，
    /// 避免出现没有上下文的孤立「—」。
    func guideKeyOrNote(for id: String, fallback: String = "—") -> String {
        let key = guideKey(id, fallback: fallback)
        if key == "—", let note = shortcutUnavailableNote(for: id) { return note }
        return key
    }

    /// N14：`guideKey == "—"` 时的可读原因（已清除，或该键已被另一个动作占用）。
    func shortcutUnavailableNote(for id: String) -> String? {
        let en = L10n.isEnglish
        func ownerTitle(_ ownerID: String) -> String {
            if let action = ShortcutActionCatalog.byID[ownerID] { return action.localizedTitle }
            if let desc = ReservedShortcutDescriptor.all.first(where: { $0.id == ownerID }) {
                return en ? (desc.titleEn ?? desc.title) : desc.title
            }
            return ownerID
        }
        if let desc = ReservedShortcutDescriptor.all.first(where: { $0.id == id }) {
            if desc.isPrimaryDefault, let companion = desc.companionActionID {
                return shortcutUnavailableNote(for: companion)
            }
            let name = en ? (desc.titleEn ?? desc.title) : desc.title
            if let ownerID = keyToAction[desc.binding] {
                return en
                    ? "\(name) unbound: \(desc.binding.displayString) is now used by “\(ownerTitle(ownerID))”"
                    : "\(name) 未绑定：\(desc.binding.displayString) 已被「\(ownerTitle(ownerID))」占用"
            }
            return en ? "\(name) unbound" : "\(name) 未绑定"
        }
        guard let action = ShortcutActionCatalog.byID[id] else { return nil }
        let name = action.localizedTitle
        if disabledActions.contains(id) {
            return en ? "\(name) unbound (cleared)" : "\(name) 未绑定（已清除）"
        }
        // N14 后续：撤销 / 重做（builtin.undo/redo 主默认键）的默认键不在 presetBindings 里，
        // 来自 isPrimaryDefault 描述符；默认键让给别的动作后也要能说出实际占用者。
        let defaultBinding = Self.presetBindings(.peripheralDirect)[id]
            ?? ReservedShortcutDescriptor.all.first(where: { $0.isPrimaryDefault && $0.companionActionID == id })?.binding
        if let def = defaultBinding, let ownerID = keyToAction[def] {
            return en
                ? "\(name) unbound: \(def.displayString) is now used by “\(ownerTitle(ownerID))”"
                : "\(name) 未绑定：\(def.displayString) 已被「\(ownerTitle(ownerID))」占用"
        }
        return en ? "\(name) unbound" : "\(name) 未绑定"
    }

    /// 第三轮：某动作的「默认键」。撤销 / 重做（builtin.undo/redo 主默认）的默认键不在
    /// presetBindings 里，来自 isPrimaryDefault 描述符。
    func defaultKeyBinding(for actionID: String) -> ShortcutKeyBinding? {
        if let desc = ReservedShortcutDescriptor.all.first(where: { $0.isPrimaryDefault && $0.companionActionID == actionID }) {
            return desc.binding
        }
        return Self.presetBindings(.peripheralDirect)[actionID]
    }

    /// 第三轮：默认键当前是否已被别的动作占用——菜单回退不得再声称这个键。
    func defaultKeyOwner(for actionID: String) -> String? {
        guard let def = defaultKeyBinding(for: actionID), let owner = keyToAction[def], owner != actionID else { return nil }
        return owner
    }

    /// N14：编辑菜单「撤销 / 重做」右侧的键位提示与可改键动作的现用键位同源：
    /// 未改绑 → 默认菜单键；改绑 → 新键；清除 → nil（不再声称旧键仍可用）；
    /// 第三轮：默认键已被别的动作占用 → nil（菜单回退不再与手册 / 新动作同时声称同一键）。
    func menuShortcut(for actionID: String, default defaultShortcut: KeyboardShortcut) -> KeyboardShortcut? {
        if let binding = bindings[actionID] { return binding.menuKeyboardShortcut }
        if disabledActions.contains(actionID) { return nil }
        if defaultKeyOwner(for: actionID) != nil { return nil }
        return defaultShortcut
    }

    /// N14：内置保留菜单键（如「同几何分割对比」⌥⌘B）只有在没有被任何改键占用时才继续生效；
    /// 被别的动作占用后菜单也必须摘掉这个键位，不能让两个动作同时声称拥有同一个键。
    func reservedMenuShortcut(for id: String) -> KeyboardShortcut? {
        guard let desc = ReservedShortcutDescriptor.all.first(where: { $0.id == id }) else { return nil }
        guard keyToAction[desc.binding] == nil else { return nil }
        return desc.binding.menuKeyboardShortcut
    }

    func formattedMenuLabel(_ baseTitle: String, actionID: String, builtinAlias: String? = nil) -> String {
        let translated = L10n.tr(baseTitle)
        if let hint = mergedShortcutHint(for: actionID, builtinAlias: builtinAlias), !hint.isEmpty {
            return "\(translated) (\(hint))"
        }
        return translated
    }

    func reservedConflict(for key: ShortcutKeyBinding, excluding actionID: String) -> ReservedShortcutDescriptor? {
        // 第三轮：键已被某个自定义绑定明确占用时，保留描述符不再是这个键的占用者——
        // 实际占用者由 conflictingAction 的 bindings 循环返回（⌘Z 让给别的动作后不再报 builtin.undo）。
        if keyToAction[key] != nil { return nil }
        return ReservedShortcutDescriptor.all.first { desc in
            guard desc.binding == key else { return false }
            if let companion = desc.companionActionID {
                if companion == actionID { return false }
                // K07：伴随内置键（如 B→前后对比、R→裁剪）只要没被用户显式清除就仍生效，必须参与冲突检查。
                return usesFallbackOnly(companion)
                    ? allowsBuiltinFallback(for: companion) : allowsBuiltinAlias(for: companion)
            }
            return true
        }
    }

    func conflictingAction(for key: ShortcutKeyBinding, excluding actionID: String) -> String? {
        if let custom = bindings.keys.sorted().first(where: { $0 != actionID && bindings[$0] == key }) {
            return custom
        }
        return reservedConflict(for: key, excluding: actionID)?.id
    }

    func setBinding(_ binding: ShortcutKeyBinding?, for actionID: String, removeConflicts: Bool = true) {
        let before = snapshotState()
        var removedConflictIDs: [String] = []
        if let url = storageURL,
           syncedDiskData != nil,
           let diskData = try? Data(contentsOf: url),
           diskData != syncedDiskData,
           let diskPayload = try? JSONDecoder().decode(ShortcutKeymapPayload.self, from: diskData) {
            let validIDs = Set(ShortcutActionCatalog.all.map(\.id))
            var mergedBindings: [String: ShortcutKeyBinding] = [:]
            for (k, v) in diskPayload.bindings where validIDs.contains(k) {
                mergedBindings[k] = v
            }
            bindings = mergedBindings
            disabledActions = Set(diskPayload.disabledActions ?? [])
        }
        if let binding, removeConflicts {
            for otherID in bindings.keys.sorted() where otherID != actionID && bindings[otherID] == binding {
                bindings.removeValue(forKey: otherID)
                removedConflictIDs.append(otherID)
            }
        }
        if let binding {
            bindings[actionID] = binding
            disabledActions.remove(actionID)
        } else {
            bindings.removeValue(forKey: actionID)
            disabledActions.insert(actionID)
        }
        _ = removedConflictIDs
        activePresetKind = nil
        rebuildKeyIndex()
        persistOrRollback(before)
    }

    func applyPreset(_ kind: ShortcutPresetKind) {
        let before = snapshotState()
        let target = Self.presetBindings(kind)
        // Trying several factory presets must not replace the user's one recovery point.
        let isUnmodifiedPreset = activePresetKind.map { Self.presetBindings($0) == bindings } == true && disabledActions.isEmpty
        if (bindings != target || !disabledActions.isEmpty) && (previousCustomBindings == nil || !isUnmodifiedPreset) {
            previousCustomBindings = bindings
            previousDisabledActions = disabledActions
        }
        bindings = target
        disabledActions = []
        activePresetKind = kind
        rebuildKeyIndex()
        persistOrRollback(before)
    }

    @discardableResult
    func restorePreviousCustomBindings() -> Bool {
        guard let prev = previousCustomBindings else { return false }
        let before = snapshotState()
        bindings = prev
        disabledActions = previousDisabledActions
        previousCustomBindings = nil
        previousDisabledActions = []
        activePresetKind = nil
        rebuildKeyIndex()
        persistOrRollback(before)
        return lastSaveError == nil
    }

    func exportJSONData() throws -> Data {
        try encodeKeymap(snapshotState())
    }

    func exportPendingOrActiveJSONData() throws -> Data {
        try encodeKeymap(pendingFailedState ?? snapshotState())
    }

    private func encodeKeymap(_ state: KeymapStateSnapshot) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let payload = ShortcutKeymapPayload(
            version: 2,
            presetKind: state.activePresetKind?.rawValue,
            bindings: state.bindings,
            disabledActions: state.disabledActions.isEmpty ? nil : Array(state.disabledActions).sorted(),
            previousCustomBindings: state.previousCustomBindings,
            previousDisabledActions: state.previousDisabledActions.isEmpty ? nil : Array(state.previousDisabledActions).sorted()
        )
        return try encoder.encode(payload)
    }

    func analyzeImport(_ data: Data) throws -> ShortcutKeymapImportPreview {
        let payload = try JSONDecoder().decode(ShortcutKeymapPayload.self, from: data)
        guard (1...2).contains(payload.version) else {
            throw ShortcutKeymapImportError.unsupportedVersion(payload.version)
        }
        let validIDs = Set(ShortcutActionCatalog.all.map(\.id))
        var next: [String: ShortcutKeyBinding] = [:]
        var unknown: [String] = []
        for k in payload.bindings.keys.sorted() {
            if validIDs.contains(k), let val = payload.bindings[k] {
                next[k] = val
            } else {
                unknown.append(k)
            }
        }
        if next.isEmpty {
            throw ShortcutKeymapImportError.noRecognizedActions
        }
        let grouped = Dictionary(grouping: next.keys.sorted(), by: { next[$0]! })
        let dupGroups = grouped
            .filter { $0.value.count > 1 }
            .map { (key: $0.key, actionIDs: $0.value.sorted()) }
            .sorted { $0.key.displayString < $1.key.displayString }
        let overwritten = next.filter { bindings[$0.key] != $0.value }.count
        return ShortcutKeymapImportPreview(
            payloadVersion: payload.version,
            presetKind: payload.presetKind.flatMap(ShortcutPresetKind.init(rawValue:)),
            recognizedCount: next.count,
            ignoredUnknownActions: unknown,
            duplicateGroups: dupGroups,
            overwrittenCount: overwritten,
            data: data
        )
    }

    func importJSONData(_ data: Data, duplicateResolutions: [ShortcutKeyBinding: String]? = nil) throws {
        let before = snapshotState()
        let preview = try analyzeImport(data)
        let payload = try JSONDecoder().decode(ShortcutKeymapPayload.self, from: data)
        let validIDs = Set(ShortcutActionCatalog.all.map(\.id))
        var next: [String: ShortcutKeyBinding] = [:]
        for k in payload.bindings.keys.sorted() where validIDs.contains(k) {
            next[k] = payload.bindings[k]
        }
        if !preview.duplicateGroups.isEmpty {
            var unresolved: [(key: ShortcutKeyBinding, actionIDs: [String])] = []
            for group in preview.duplicateGroups {
                if let chosen = duplicateResolutions?[group.key], group.actionIDs.contains(chosen) {
                    for id in group.actionIDs where id != chosen {
                        next.removeValue(forKey: id)
                    }
                } else {
                    unresolved.append(group)
                }
            }
            if !unresolved.isEmpty {
                throw ShortcutKeymapImportError.duplicateBindings(unresolved)
            }
        }
        previousCustomBindings = bindings
        previousDisabledActions = disabledActions
        bindings = next
        disabledActions = Set((payload.disabledActions ?? []).filter { validIDs.contains($0) && next[$0] == nil })
        activePresetKind = preview.presetKind
        rebuildKeyIndex()
        persistOrRollback(before)
    }

    private func load() {
        pendingFailedState = nil
        lastSaveError = nil
        hasUnsavedChanges = false
        guard let url = storageURL,
              let data = try? Data(contentsOf: url),
              let payload = try? JSONDecoder().decode(ShortcutKeymapPayload.self, from: data) else {
            bindings = Self.presetBindings(.peripheralDirect)
            disabledActions = []
            activePresetKind = .peripheralDirect
            previousCustomBindings = nil
            previousDisabledActions = []
            syncedDiskData = nil
            rebuildKeyIndex()
            return
        }
        let validIDs = Set(ShortcutActionCatalog.all.map(\.id))
        var loaded: [String: ShortcutKeyBinding] = [:]
        var seenBindings: [ShortcutKeyBinding: String] = [:]
        for k in payload.bindings.keys.sorted() where validIDs.contains(k) {
            guard let binding = payload.bindings[k] else { continue }
            if seenBindings[binding] == nil {
                seenBindings[binding] = k
                loaded[k] = binding
            }
        }
        // 若是早期 v1 未改动的纯极简默认配置，自动升级为默认含外设直调的全功能配置，避免连上外设无参数条件可用
        if payload.version < 2, loaded == Self.presetBindings(.lrCompatible) {
            bindings = Self.presetBindings(.peripheralDirect)
            disabledActions = []
            activePresetKind = .peripheralDirect
            previousCustomBindings = nil
            previousDisabledActions = []
            rebuildKeyIndex()
            save()
            return
        }
        bindings = loaded
        disabledActions = Set((payload.disabledActions ?? []).filter { validIDs.contains($0) && loaded[$0] == nil })
        activePresetKind = payload.presetKind.flatMap(ShortcutPresetKind.init(rawValue:))
        if let prev = payload.previousCustomBindings {
            var cleanedPrev: [String: ShortcutKeyBinding] = [:]
            for (k, v) in prev where validIDs.contains(k) { cleanedPrev[k] = v }
            previousCustomBindings = cleanedPrev
            previousDisabledActions = Set((payload.previousDisabledActions ?? []).filter { validIDs.contains($0) && cleanedPrev[$0] == nil })
        } else {
            previousCustomBindings = nil
            previousDisabledActions = []
        }
        syncedDiskData = data
        lastSaveError = nil
        hasUnsavedChanges = false
        pendingFailedState = nil
        rebuildKeyIndex()
    }

    @discardableResult
    func retrySave() -> Bool {
        guard let pending = pendingFailedState else { return save() }
        let current = snapshotState()
        applySnapshot(pending)
        rebuildKeyIndex()
        if save() {
            pendingFailedState = nil
            return true
        }
        pendingFailedState = snapshotState()
        applySnapshot(current)
        rebuildKeyIndex()
        hasUnsavedChanges = true
        return false
    }

    @discardableResult
    private func save() -> Bool {
        guard let url = storageURL else { return true }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try exportJSONData()
            try data.write(to: url, options: .atomic)
            syncedDiskData = data
            lastSaveError = nil
            hasUnsavedChanges = false
            NotificationCenter.default.post(
                name: .phosShortcutKeymapDidChange,
                object: self,
                userInfo: ["url": url.standardizedFileURL]
            )
            return true
        } catch {
            lastSaveError = error.localizedDescription
            hasUnsavedChanges = true
            return false
        }
    }

    /// 匹配键盘事件，返回命中的动作 ID 与步长倍率档位（按确定性排序索引查找）。
    func resolve(event: NSEvent) -> (actionID: String, tier: ParameterStepTier)? {
        guard let pressed = ShortcutKeyBinding(event: event) else { return nil }
        let mods = pressed.modifiers

        // 1) 精确匹配（包含修饰键完全一致）
        if let actionID = keyToAction[pressed] {
            return (actionID, .standard)
        }

        // 2) 允许小键盘 +/- 作为 activeParam.inc/dec 的等效键（包括配合 Option/Shift 倍率）
        let normalizedPressed: ShortcutKeyBinding
        if pressed.keyCode == ShortcutKeyBinding.ANSI.numpadPlus {
            normalizedPressed = ShortcutKeyBinding(keyCode: ShortcutKeyBinding.ANSI.equal, modifiers: mods)
            if let actionID = keyToAction[normalizedPressed] {
                return (actionID, .standard)
            }
        } else if pressed.keyCode == ShortcutKeyBinding.ANSI.numpadMinus {
            normalizedPressed = ShortcutKeyBinding(keyCode: ShortcutKeyBinding.ANSI.minus, modifiers: mods)
            if let actionID = keyToAction[normalizedPressed] {
                return (actionID, .standard)
            }
        } else {
            normalizedPressed = pressed
        }

        // 3) 若仅额外按住 Option（精细）或 Shift（粗调），回落匹配不带 Option/Shift 的基准键位
        let tier = ParameterStepTier.from(modifiers: mods)
        if tier != .standard {
            let baseMods = mods.subtracting([.option, .shift])
            let base = normalizedPressed.withModifiers(baseMods)
            if let actionID = tierScalableKeyToAction[base] {
                return (actionID, tier)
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
            guard state.source != nil, !state.editingLocked else { return false }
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
        guard pendingID == state.current?.id, state.cropSession == nil, !state.editingLocked else {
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
    @State private var exportNotice: String?
    @State private var pendingConflict: (targetID: String, binding: ShortcutKeyBinding, conflictTitle: String, conflictScope: String)? = nil
    @State private var pendingPresetApply: ShortcutPresetKind? = nil
    @State private var pendingImportPreview: ShortcutKeymapImportPreview? = nil
    @State private var pendingImportFileName: String = ""
    @State private var pendingDuplicateChoices: [ShortcutKeyBinding: String] = [:]
    @FocusState private var searchFocused: Bool

    private var filteredActions: [ShortcutActionDescriptor] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return ShortcutActionCatalog.all.filter { action in
            if let selectedCategory, action.category != selectedCategory { return false }
            if onlyBound && store.mergedShortcutHint(for: action.id) == nil { return false }
            guard !q.isEmpty else { return true }
            return action.localizedTitle.localizedCaseInsensitiveContains(q)
                || action.localizedSubtitle.localizedCaseInsensitiveContains(q)
                || action.id.localizedCaseInsensitiveContains(q)
                || (store.mergedShortcutHint(for: action.id)?.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Menu {
                    ForEach(ShortcutPresetKind.allCases) { preset in
                        Button(L10n.tr(preset.title)) {
                            stopRecording()
                            let diff = store.bindings.filter { ShortcutKeymapStore.presetBindings(preset)[$0.key] != $0.value }.count
                            if diff > 0 {
                                pendingPresetApply = preset
                            } else {
                                store.applyPreset(preset)
                                statusBanner = L10n.tr("已切换至预设：\(L10n.tr(preset.title))")
                            }
                        }
                    }
                } label: {
                    Label(L10n.tr("套用键位预设"), systemImage: "keyboard.badge.ellipsis")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .controlSize(.small)

                if store.canRestorePreviousCustomBindings {
                    Button(L10n.tr("恢复上次自定义")) {
                        stopRecording()
                        if store.restorePreviousCustomBindings() {
                            statusBanner = L10n.tr("已恢复切换前的自定义键位映射")
                        }
                    }
                    .controlSize(.small)
                }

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

            if let saveErr = store.lastSaveError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(L10n.tr("键位文件写入失败（\(saveErr)）：本次改动未生效，已保留原有效键位"))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.red)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    Button(L10n.tr("重试保存")) {
                        if store.retrySave() {
                            statusBanner = L10n.tr("键位配置已重新保存至磁盘")
                        }
                    }
                    .controlSize(.mini)
                    Button(L10n.tr("另存备份…")) { exportKeymap() }
                        .controlSize(.mini)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.red.opacity(0.09), in: RoundedRectangle(cornerRadius: 7))
            }

            if let exportNotice {
                Text(exportNotice).font(.system(size: 10.5)).textSelection(.enabled)
            } else if let statusBanner, store.lastSaveError == nil {
                Text(statusBanner)
                    .font(.system(size: 10.5))
                    .foregroundStyle(WorkspaceTokens.accent)
                    .lineLimit(1)
            }

            ScrollView {
                LazyVStack(spacing: 5) {
                    ForEach(filteredActions) { action in
                        let current = store.binding(for: action.id)
                        let activeHint = store.mergedShortcutHint(for: action.id)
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
                                     : (activeHint ?? L10n.tr("点击录制")))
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
                            .help(current == nil ? (store.builtinAliasHint(for: action.id).map { L10n.tr("内置别名：") + $0 + L10n.tr("（点击可改为自定义）") } ?? L10n.tr("点击录制快捷键")) : L10n.tr("点击重新录制快捷键"))

                            Button {
                                stopRecording()
                                store.setBinding(nil, for: action.id)
                                statusBanner = L10n.tr("已清除「\(action.localizedTitle)」的快捷键绑定（已禁用默认兜底）")
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(activeHint == nil ? Color.clear : Color.secondary.opacity(0.75))
                            }
                            .buttonStyle(.plain)
                            .disabled(activeHint == nil)
                            .accessibilityLabel(L10n.tr("清除此快捷键") + " · " + action.localizedTitle)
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
        .onChange(of: store.bindings) { _, _ in exportNotice = nil }
        .onChange(of: store.lastSaveError) { _, _ in exportNotice = nil }
        .alert(
            L10n.tr("替换快捷键冲突"),
            isPresented: Binding(
                get: { pendingConflict != nil },
                set: { if !$0 { pendingConflict = nil } }
            )
        ) {
            Button(L10n.tr("替换绑定"), role: .destructive) {
                if let pending = pendingConflict {
                    store.setBinding(pending.binding, for: pending.targetID, removeConflicts: true)
                    statusBanner = L10n.tr("已替换「\(pending.conflictTitle)」的原绑定 \(pending.binding.displayString)")
                    pendingConflict = nil
                }
            }
            Button(L10n.tr("取消"), role: .cancel) {
                pendingConflict = nil
            }
        } message: {
            if let pending = pendingConflict {
                Text(L10n.tr("按键 \(pending.binding.displayString) 当前已绑定于「\(pending.conflictTitle)」（作用域：\(pending.conflictScope)）。替换后该按键将优先触发当前选择的新动作。"))
            }
        }
        .alert(
            L10n.tr("确认切换键位预设"),
            isPresented: Binding(
                get: { pendingPresetApply != nil },
                set: { if !$0 { pendingPresetApply = nil } }
            )
        ) {
            Button(L10n.tr("切换预设"), role: .destructive) {
                if let preset = pendingPresetApply {
                    store.applyPreset(preset)
                    statusBanner = L10n.tr("已切换至预设：\(L10n.tr(preset.title))（可随时点「恢复上次自定义」撤回）")
                    pendingPresetApply = nil
                }
            }
            Button(L10n.tr("取消"), role: .cancel) {
                pendingPresetApply = nil
            }
        } message: {
            if let preset = pendingPresetApply {
                let count = store.bindings.filter { ShortcutKeymapStore.presetBindings(preset)[$0.key] != $0.value }.count
                Text(L10n.tr("切换到「\(L10n.tr(preset.title))」将更新 \(count) 项当前自定义按键。系统会自动保留「恢复上次自定义」快照。"))
            }
        }
        .sheet(
            isPresented: Binding(
                get: { pendingImportPreview != nil },
                set: { if !$0 { pendingImportPreview = nil } }
            )
        ) {
            if let preview = pendingImportPreview {
                VStack(alignment: .leading, spacing: 12) {
                    Text(L10n.tr("确认导入键位映射"))
                        .font(.system(size: 14, weight: .semibold))
                    Text(L10n.tr("文件：\(pendingImportFileName)"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.tr("将导入兼容动作：\(preview.recognizedCount) 项（覆盖现有 \(preview.overwrittenCount) 项）"))
                            .font(.system(size: 11.5))
                        if !preview.ignoredUnknownActions.isEmpty {
                            Text(L10n.tr("将忽略未识别动作：\(preview.ignoredUnknownActions.count) 项"))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    }
                    if !preview.duplicateGroups.isEmpty {
                        Divider()
                        Text(L10n.tr("发现重复快捷键冲突（请为每个重复按键指定唯一动作）："))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.orange)
                        ScrollView {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(preview.duplicateGroups, id: \.key) { group in
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(group.key.displayString)
                                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                        Picker("", selection: Binding(
                                            get: { pendingDuplicateChoices[group.key] ?? group.actionIDs.first ?? "" },
                                            set: { pendingDuplicateChoices[group.key] = $0 }
                                        )) {
                                            ForEach(group.actionIDs, id: \.self) { aid in
                                                Text(ShortcutActionCatalog.byID[aid]?.localizedTitle ?? aid).tag(aid)
                                            }
                                        }
                                        .labelsHidden()
                                    }
                                }
                            }
                        }
                        .frame(maxHeight: 160)
                    }
                    HStack {
                        Spacer()
                        Button(L10n.tr("取消"), role: .cancel) {
                            pendingImportPreview = nil
                        }
                        Button(L10n.tr("确认导入")) {
                            do {
                                try store.importJSONData(preview.data, duplicateResolutions: pendingDuplicateChoices)
                                statusBanner = L10n.tr("已导入 \(preview.recognizedCount) 项键位配置：\(pendingImportFileName)")
                            } catch {
                                statusBanner = error.localizedDescription
                            }
                            pendingImportPreview = nil
                        }
                        .buttonStyle(WorkspaceButtonStyle(prominent: true))
                    }
                }
                .padding(18)
                .frame(width: 420)
            }
        }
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
                if let customConflictID = self.store.bindings.keys.sorted().first(where: { $0 != targetID && self.store.bindings[$0] == captured }),
                   let conflictDesc = ShortcutActionCatalog.byID[customConflictID] {
                    self.stopRecording()
                    self.pendingConflict = (targetID, captured, conflictDesc.localizedTitle, L10n.tr("已绑定自定义动作"))
                    return nil
                }
                if let reserved = self.store.reservedConflict(for: captured, excluding: targetID) {
                    self.stopRecording()
                    self.pendingConflict = (targetID, captured, L10n.tr(reserved.title), L10n.tr(reserved.scope))
                    return nil
                }
                self.statusBanner = nil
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
        exportNotice = nil
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Phos-Keymap.json"
        panel.allowedContentTypes = [.json]
        panel.begin { response in
            let picked = (response == .OK) ? panel.url : nil
            Task { @MainActor in
                guard let url = picked else { return }
                do {
                    try store.exportPendingOrActiveJSONData().write(to: url, options: .atomic)
                    exportNotice = L10n.tr("已导出键位配置：\(url.lastPathComponent)")
                } catch {
                    exportNotice = L10n.tr("导出失败：\(error.localizedDescription)")
                }
            }
        }
    }

    private func importKeymap() {
        stopRecording()
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.json]
        panel.begin { response in
            let picked = (response == .OK) ? panel.url : nil
            Task { @MainActor in
                guard let url = picked else { return }
                do {
                    let data = try Data(contentsOf: url)
                    let preview = try store.analyzeImport(data)
                    if preview.duplicateGroups.isEmpty && preview.ignoredUnknownActions.isEmpty {
                        try store.importJSONData(data)
                        statusBanner = L10n.tr("已导入 \(preview.recognizedCount) 项键位配置：\(url.lastPathComponent)")
                    } else {
                        var initialChoices: [ShortcutKeyBinding: String] = [:]
                        for g in preview.duplicateGroups {
                            if let first = g.actionIDs.first { initialChoices[g.key] = first }
                        }
                        pendingDuplicateChoices = initialChoices
                        pendingImportFileName = url.lastPathComponent
                        pendingImportPreview = preview
                    }
                } catch {
                    statusBanner = error.localizedDescription
                }
            }
        }
    }
}
