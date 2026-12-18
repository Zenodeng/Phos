import AppKit
import Combine
import CoreBluetooth
import Darwin
import IOKit
import IOKit.serial
import SwiftUI

// MARK: - TourBox 硬件按键、旋钮与串口/蓝牙协议规格

enum TourBoxButton: String, CaseIterable, Codable, Hashable, Sendable {
    case tall
    case side
    case top
    case short
    case scrollClick
    case dpadUp
    case dpadDown
    case dpadLeft
    case dpadRight
    case c1
    case c2
    case tour
    case knobClick
    case dialClick

    var displayName: String {
        switch self {
        case .tall: return "长"
        case .side: return "侧"
        case .top: return "横"
        case .short: return "短"
        case .scrollClick: return "滚按"
        case .dpadUp: return "↑"
        case .dpadDown: return "↓"
        case .dpadLeft: return "←"
        case .dpadRight: return "→"
        case .c1: return "c1"
        case .c2: return "c2"
        case .tour: return "Tour"
        case .knobClick: return "拧按"
        case .dialClick: return "转按"
        }
    }

    var pressByte: UInt8 {
        switch self {
        case .tall: return 0x00
        case .side: return 0x01
        case .top: return 0x02
        case .short: return 0x03
        case .scrollClick: return 0x0A
        case .dpadUp: return 0x10
        case .dpadDown: return 0x11
        case .dpadLeft: return 0x12
        case .dpadRight: return 0x13
        case .c1: return 0x22
        case .c2: return 0x23
        case .tour: return 0x2A
        case .knobClick: return 0x37
        case .dialClick: return 0x38
        }
    }

    var releaseByte: UInt8 { pressByte | 0x80 }
}

enum TourBoxRotary: String, CaseIterable, Codable, Hashable, Sendable {
    case knobCW
    case knobCCW
    case scrollUp
    case scrollDown
    case dialCW
    case dialCCW

    var displayName: String {
        switch self {
        case .knobCW: return "拧 +"
        case .knobCCW: return "拧 -"
        case .scrollUp: return "滚 +"
        case .scrollDown: return "滚 -"
        case .dialCW: return "转 +"
        case .dialCCW: return "转 -"
        }
    }

    var byteCode: UInt8 {
        switch self {
        case .knobCCW: return 0x04
        case .knobCW: return 0x44
        case .scrollDown: return 0x09
        case .scrollUp: return 0x49
        case .dialCCW: return 0x0F
        case .dialCW: return 0x4F
        }
    }

    var baseWheelName: String {
        switch self {
        case .knobCW, .knobCCW: return "拧"
        case .scrollUp, .scrollDown: return "滚"
        case .dialCW, .dialCCW: return "转"
        }
    }

    var isPositive: Bool {
        switch self {
        case .knobCW, .scrollUp, .dialCW: return true
        case .knobCCW, .scrollDown, .dialCCW: return false
        }
    }
}

enum TourBoxRawEvent: Equatable, Sendable {
    case buttonDown(TourBoxButton)
    case buttonUp(TourBoxButton)
    case rotary(TourBoxRotary)
    case rotaryStop(TourBoxRotary)
}

enum TourBoxHapticStrength: String, CaseIterable, Codable, Identifiable, Sendable {
    case off, weak, strong
    var id: String { rawValue }
    var byteBits: UInt8 {
        switch self {
        case .off: return 0x00
        case .weak: return 0x04
        case .strong: return 0x08
        }
    }
    var title: String {
        switch self {
        case .off: return "关闭震动"
        case .weak: return "轻柔震动"
        case .strong: return "清脆强震动"
        }
    }
}

enum TourBoxHapticSpeed: String, CaseIterable, Codable, Identifiable, Sendable {
    case fast, medium, slow
    var id: String { rawValue }
    var byteBits: UInt8 {
        switch self {
        case .fast: return 0x00
        case .medium: return 0x01
        case .slow: return 0x02
        }
    }
    var title: String {
        switch self {
        case .fast: return "密刻度（精细）"
        case .medium: return "标准刻度"
        case .slow: return "宽刻度（粗调）"
        }
    }
}

enum TourBoxHardware {
    static let unlockPacket = Data([0x55, 0x00, 0x07, 0x88, 0x94, 0x00, 0x1A, 0xFE])

    static let bleServiceUUID = "0000FFF0-0000-1000-8000-00805F9B34FB"
    static let bleNotifyUUID = "0000FFF1-0000-1000-8000-00805F9B34FB"
    static let bleWriteUUID = "0000FFF2-0000-1000-8000-00805F9B34FB"

    static let knownVendorProductPairs: [(vid: Int, pid: Int)] = [
        (0x0483, 0x5740), // TourBox Neo / 早期 Elite CDC-ACM
        (0x0483, 0x5741), // TourBox Elite CDC-ACM
        (0xC251, 0x2005)  // TourBox Elite 专属 VID/PID
    ]

    private static let configTemplate: [UInt8] = [
        0xb5, 0x00, 0x5d, 0x04, 0x00, 0x05, 0x00, 0x06,
        0x00, 0x07, 0x00, 0x08, 0x00, 0x09, 0x00, 0x0b,
        0x00, 0x0c, 0x00, 0x0d, 0x00, 0x0e, 0x00, 0x0f,
        0x00, 0x26, 0x00, 0x27, 0x00, 0x28, 0x00, 0x29,
        0x00, 0x3b, 0x00, 0x3c, 0x00, 0x3d, 0x00, 0x3e,
        0x00, 0x3f, 0x00, 0x40, 0x00, 0x41, 0x00, 0x42,
        0x00, 0x43, 0x00, 0x44, 0x00, 0x45, 0x00, 0x46,
        0x00, 0x47, 0x00, 0x48, 0x00, 0x49, 0x00, 0x4a,
        0x00, 0x4b, 0x00, 0x4c, 0x00, 0x4d, 0x00, 0x4e,
        0x00, 0x4f, 0x00, 0x50, 0x00, 0x51, 0x00, 0x52,
        0x00, 0x53, 0x00, 0x54, 0x00, 0xa8, 0x00, 0xa9,
        0x00, 0xaa, 0x00, 0xab, 0x00, 0xfe
    ]

    private static let hapticOffsets: [Int] = [
        4, 6, 8, 10, 12, 14, 16, 18, 20, 22, 24, 26, 28, 30, 32,
        34, 36, 38, 40, 42, 44, 46, 48, 50, 52, 54, 56, 58, 60, 62,
        64, 66, 68, 70, 72, 74, 76, 78, 80, 82, 84, 86, 88, 90, 92
    ]

    static func buildConfigPacket(
        strength: TourBoxHapticStrength,
        speed: TourBoxHapticSpeed
    ) -> Data {
        var bytes = configTemplate
        let value = strength == .off ? UInt8(0x00) : (strength.byteBits | speed.byteBits)
        for offset in hapticOffsets where offset < bytes.count {
            bytes[offset] = value
        }
        return Data(bytes)
    }

    static func bleConfigChunks(
        strength: TourBoxHapticStrength,
        speed: TourBoxHapticSpeed
    ) -> [Data] {
        let full = buildConfigPacket(strength: strength, speed: speed)
        return [
            full.subdata(in: 0..<20),
            full.subdata(in: 20..<40),
            full.subdata(in: 40..<60),
            full.subdata(in: 60..<80),
            full.subdata(in: 80..<94)
        ]
    }

    private static let byteDecodeTable: [UInt8: TourBoxRawEvent] = {
        var table: [UInt8: TourBoxRawEvent] = [:]
        for btn in TourBoxButton.allCases {
            table[btn.pressByte] = .buttonDown(btn)
            table[btn.releaseByte] = .buttonUp(btn)
        }
        for rot in TourBoxRotary.allCases {
            table[rot.byteCode] = .rotary(rot)
            table[rot.byteCode | 0x80] = .rotaryStop(rot)
        }
        return table
    }()

    /// TourBox 控制台 Max/MSP 内置功能协议映射表（官方 startTBService.js / 端口 50500）。
    /// 14 个按钮按下 0–56、抬起 128–184；3 组旋钮码额外带 0x80 标志位（196/132/201/137/207/143）。
    private static let maxMSPDecodeTable: [UInt8: TourBoxRawEvent] = {
        var table: [UInt8: TourBoxRawEvent] = [:]
        for btn in TourBoxButton.allCases {
            table[btn.pressByte] = .buttonDown(btn)
            table[btn.releaseByte] = .buttonUp(btn)
        }
        table[0xC4] = .rotary(.knobCW)      // 196
        table[0x84] = .rotary(.knobCCW)     // 132
        table[0xC9] = .rotary(.scrollUp)    // 201
        table[0x89] = .rotary(.scrollDown)  // 137
        table[0xCF] = .rotary(.dialCW)      // 207
        table[0x8F] = .rotary(.dialCCW)     // 143
        return table
    }()

    static func decodeByte(_ byte: UInt8) -> TourBoxRawEvent? {
        byteDecodeTable[byte]
    }

    static func decodeMaxMSPByte(_ byte: UInt8) -> TourBoxRawEvent? {
        maxMSPDecodeTable[byte]
    }
}

struct TourBoxMaxMSPPacket: Equatable, Sendable {
    let byte: UInt8
    let event: TourBoxRawEvent
}

enum TourBoxMaxMSPDecoder {
    static let rotaryByteSet: Set<UInt8> = [0xC4, 0x84, 0xC9, 0x89, 0xCF, 0x8F]

    /// 遵循官方 `startTBService.js` 末尾单字节语义（兼容 1B 原始字节及 4B 大端前置 0x00），
    /// 并对纯旋钮连续粘包做逐字节展开以免丢刻度。
    static func decodeChunk(_ data: Data) -> [TourBoxMaxMSPPacket] {
        guard !data.isEmpty else { return [] }
        if data.count >= 2 && data.allSatisfy({ rotaryByteSet.contains($0) }) {
            return data.compactMap { b in
                TourBoxHardware.decodeMaxMSPByte(b).map { TourBoxMaxMSPPacket(byte: b, event: $0) }
            }
        }
        guard let lastByte = data.last,
              let event = TourBoxHardware.decodeMaxMSPByte(lastByte) else {
            return []
        }
        return [TourBoxMaxMSPPacket(byte: lastByte, event: event)]
    }
}

enum TourBoxProtocolFilter {
    /// 握手期间设备会返回 ~26 字节控制应答帧（含大量 0x00 尾字节），若误当按钮码会导致 `tall` 卡死。
    static func isDeviceResponseFrame(_ data: Data) -> Bool {
        if data.count >= 16 { return true }
        if data.count >= 6,
           let first = data.first,
           let last = data.last,
           (first == 0x55 || first == 0xD5 || first == 0xB5) && last == 0xFE {
            return true
        }
        return false
    }
}

// MARK: - 用户表格 1:1 映射方案（Sheet 1 LR 布局 & Sheet 2 C1 布局）

enum TourBoxPresetKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case sheet1LR = "sheet1_lr"
    case sheet2C1 = "sheet2_c1"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .sheet1LR: return "表格方案 1 · Lightroom 调色布局（默认）"
        case .sheet2C1: return "表格方案 2 · Capture One 调色布局"
        }
    }
}

enum TourBoxWheel: String, CaseIterable, Codable, Hashable, Sendable {
    case knob, scroll, dial

    var positiveRotary: TourBoxRotary {
        switch self {
        case .knob: return .knobCW
        case .scroll: return .scrollUp
        case .dial: return .dialCW
        }
    }

    var negativeRotary: TourBoxRotary {
        switch self {
        case .knob: return .knobCCW
        case .scroll: return .scrollDown
        case .dial: return .dialCCW
        }
    }

    var displayName: String {
        switch self {
        case .knob: return "拧"
        case .scroll: return "滚"
        case .dial: return "转"
        }
    }
}

enum TourBoxSlotKey {
    static func single(_ button: TourBoxButton) -> String {
        "single:\(button.rawValue)"
    }

    static func double(_ button: TourBoxButton) -> String {
        "double:\(button.rawValue)"
    }

    static func canonicalComboButtons(_ a: TourBoxButton, _ b: TourBoxButton) -> (TourBoxButton, TourBoxButton) {
        let ia = TourBoxButton.allCases.firstIndex(of: a) ?? 0
        let ib = TourBoxButton.allCases.firstIndex(of: b) ?? 0
        return ia <= ib ? (a, b) : (b, a)
    }

    static func combo(_ a: TourBoxButton, _ b: TourBoxButton) -> String {
        let pair = canonicalComboButtons(a, b)
        return "combo:\(pair.0.rawValue)+\(pair.1.rawValue)"
    }

    static func rotary(modifier: TourBoxButton?, wheel: TourBoxWheel) -> String {
        "rotary:\(modifier?.rawValue ?? "none"):\(wheel.rawValue)"
    }

    static func parseComboKey(_ key: String) -> (TourBoxButton, TourBoxButton)? {
        guard key.hasPrefix("combo:") else { return nil }
        let body = key.dropFirst("combo:".count)
        let parts = body.split(separator: "+", maxSplits: 1)
        guard parts.count == 2,
              let b1 = TourBoxButton(rawValue: String(parts[0])),
              let b2 = TourBoxButton(rawValue: String(parts[1])) else { return nil }
        return canonicalComboButtons(b1, b2)
    }

    static func parseRotaryKey(_ key: String) -> (modifier: TourBoxButton?, wheel: TourBoxWheel)? {
        guard key.hasPrefix("rotary:") else { return nil }
        let parts = key.split(separator: ":", maxSplits: 2)
        guard parts.count == 3, let wheel = TourBoxWheel(rawValue: String(parts[2])) else { return nil }
        let modRaw = String(parts[1])
        if modRaw == "none" { return (nil, wheel) }
        guard let mod = TourBoxButton(rawValue: modRaw) else { return nil }
        return (mod, wheel)
    }
}

enum TourBoxRotaryPairCodec {
    static let allSpecialTargets: [(value: String, title: String)] = [
        ("activeParam", "调整所选参数"),
        ("hoveredParam", "调整鼠标指向的滑块"),
        ("activeParamFine", "微调当前选中参数"),
        ("hslActive", "调整 HSL 当前通道"),
        ("hslBand", "切换 HSL 色相"),
        ("photos", "切换上一张 / 下一张照片"),
        ("rating", "增减星级 (±1)"),
        ("brushSize", "画笔 / 修补大小"),
        ("brushFeather", "画笔 / 修补软边")
    ]

    static func resolvePair(encoded: String) -> (pos: (actionID: String, tier: ParameterStepTier), neg: (actionID: String, tier: ParameterStepTier))? {
        guard !encoded.isEmpty else { return nil }
        switch encoded {
        case "activeParam":
            return (("activeParam.inc", .standard), ("activeParam.dec", .standard))
        case "hoveredParam":
            return (("hoveredParam.inc", .standard), ("hoveredParam.dec", .standard))
        case "activeParamFine":
            return (("activeParam.fineInc", .fine), ("activeParam.fineDec", .fine))
        case "hslActive":
            return (("hsl.activeAdjustInc", .standard), ("hsl.activeAdjustDec", .standard))
        case "hslBand":
            return (("hsl.nextBand", .standard), ("hsl.prevBand", .standard))
        case "photos":
            return (("workflow.nextPhoto", .standard), ("workflow.prevPhoto", .standard))
        case "rating":
            return (("workflow.ratingInc", .standard), ("workflow.ratingDec", .standard))
        case "brushSize":
            return (("brush.sizeInc", .standard), ("brush.sizeDec", .standard))
        case "brushFeather":
            return (("brush.featherInc", .standard), ("brush.featherDec", .standard))
        default:
            if encoded.hasPrefix("param:") {
                let paramID = String(encoded.dropFirst("param:".count))
                guard AdjustableParameterSpec.named(paramID) != nil else { return nil }
                return ((ShortcutActionCatalog.paramIncID(paramID), .standard), (ShortcutActionCatalog.paramDecID(paramID), .standard))
            }
            if encoded.hasPrefix("action:") {
                let actID = String(encoded.dropFirst("action:".count))
                guard !actID.isEmpty else { return nil }
                return ((actID, .standard), (actID, .standard))
            }
            return nil
        }
    }

    static func encodePair(posActionID: String?, negActionID: String?) -> String {
        guard let pos = posActionID else { return "" }
        let neg = negActionID ?? pos
        if pos == "activeParam.inc" && neg == "activeParam.dec" { return "activeParam" }
        if pos == "hoveredParam.inc" && neg == "hoveredParam.dec" { return "hoveredParam" }
        if pos == "activeParam.fineInc" && neg == "activeParam.fineDec" { return "activeParamFine" }
        if pos == "hsl.activeAdjustInc" && neg == "hsl.activeAdjustDec" { return "hslActive" }
        if pos == "hsl.nextBand" && neg == "hsl.prevBand" { return "hslBand" }
        if pos == "workflow.nextPhoto" && neg == "workflow.prevPhoto" { return "photos" }
        if pos == "workflow.ratingInc" && neg == "workflow.ratingDec" { return "rating" }
        if pos == "brush.sizeInc" && neg == "brush.sizeDec" { return "brushSize" }
        if pos == "brush.featherInc" && neg == "brush.featherDec" { return "brushFeather" }
        if pos.hasPrefix("param."), pos.hasSuffix(".inc") {
            let pid = String(pos.dropFirst("param.".count).dropLast(".inc".count))
            if neg == ShortcutActionCatalog.paramDecID(pid) {
                return "param:\(pid)"
            }
        }
        return "action:\(pos)"
    }

    static func localizedSummary(encoded: String, posActionID: String? = nil, negActionID: String? = nil) -> String {
        if encoded.isEmpty { return L10n.tr("未设置") }
        if let hit = allSpecialTargets.first(where: { $0.value == encoded }) {
            return L10n.tr(hit.title)
        }
        if encoded.hasPrefix("param:") {
            let pid = String(encoded.dropFirst("param:".count))
            if let spec = AdjustableParameterSpec.named(pid) {
                return L10n.tr(spec.label)
            }
        }
        if encoded.hasPrefix("action:") {
            let actID = String(encoded.dropFirst("action:".count))
            return L10n.tr(TourBoxProfile.actionTitle(actID))
        }
        if let posActionID {
            let posName = L10n.tr(TourBoxProfile.actionTitle(posActionID))
            if let negActionID, negActionID != posActionID {
                return "\(posName) / \(L10n.tr(TourBoxProfile.actionTitle(negActionID)))"
            }
            return posName
        }
        return encoded
    }
}

struct TourBoxComboKey: Hashable, Sendable {
    let first: TourBoxButton
    let second: TourBoxButton
}

struct TourBoxRotaryComboKey: Hashable, Sendable {
    let modifier: TourBoxButton?
    let rotary: TourBoxRotary
}

struct TourBoxActionResolution: Equatable, Sendable {
    let actionID: String
    let tier: ParameterStepTier
    let hardwareLabel: String
    let rawHexLabel: String
}

struct TourBoxProfile {
    let kind: TourBoxPresetKind
    var singleClicks: [TourBoxButton: String]
    var doubleClicks: [TourBoxButton: String]
    var buttonCombos: [TourBoxComboKey: String]
    var rotaryMappings: [TourBoxRotaryComboKey: (actionID: String, tier: ParameterStepTier)]

    static func actionTitle(_ actionID: String) -> String {
        if actionID == "activeParam.fineInc" { return "当前参数微调 +" }
        if actionID == "activeParam.fineDec" { return "当前参数微调 -" }
        if actionID == "hoveredParam.inc" { return "调整鼠标指向的滑块 +" }
        if actionID == "hoveredParam.dec" { return "调整鼠标指向的滑块 -" }
        return ShortcutActionCatalog.byID[actionID]?.localizedTitle ?? actionID
    }

    static func profile(
        for kind: TourBoxPresetKind,
        dialTargetParamID: String = "__hoveredOrActive__",
        customOverrides: [String: String] = [:]
    ) -> TourBoxProfile {
        let resolvedDialPair: (pos: (actionID: String, tier: ParameterStepTier), neg: (actionID: String, tier: ParameterStepTier))
        if dialTargetParamID == "__hoveredOrActive__" {
            resolvedDialPair = (("hoveredParam.inc", .standard), ("hoveredParam.dec", .standard))
        } else if dialTargetParamID == "__activeFine__" {
            resolvedDialPair = (("activeParam.fineInc", .fine), ("activeParam.fineDec", .fine))
        } else if AdjustableParameterSpec.named(dialTargetParamID) != nil {
            resolvedDialPair = (
                (ShortcutActionCatalog.paramIncID(dialTargetParamID), .standard),
                (ShortcutActionCatalog.paramDecID(dialTargetParamID), .standard)
            )
        } else {
            resolvedDialPair = (("hoveredParam.inc", .standard), ("hoveredParam.dec", .standard))
        }

        var result: TourBoxProfile
        switch kind {
        case .sheet1LR:
            result = TourBoxProfile(
                kind: .sheet1LR,
                singleClicks: [
                    .tall: ShortcutActionCatalog.paramFocusID("exposure"),
                    .short: "workflow.cropToggle",
                    .top: ShortcutActionCatalog.paramFocusID("temperature"),
                    .side: "workflow.nextPhoto",
                    .dpadUp: ShortcutActionCatalog.paramFocusID("highlights"),
                    .dpadRight: ShortcutActionCatalog.paramFocusID("whites"),
                    .dpadDown: ShortcutActionCatalog.paramFocusID("shadows"),
                    .dpadLeft: ShortcutActionCatalog.paramFocusID("blacks"),
                    .c1: "workflow.undo",
                    .c2: "workflow.retouchTool",
                    .knobClick: "workflow.toggleFullscreen",
                    .scrollClick: "hsl.nextBand",
                    .dialClick: "workflow.exportLastSettings",
                    .tour: "hsl.cycleChannel"
                ],
                doubleClicks: [
                    .tall: "workflow.prevPhoto",
                    .short: "workflow.cropReset",
                    .top: ShortcutActionCatalog.paramFocusID("tint")
                ],
                buttonCombos: [
                    TourBoxComboKey(first: .tall, second: .c1): "workflow.preset1",
                    TourBoxComboKey(first: .tall, second: .c2): "workflow.preset2",
                    TourBoxComboKey(first: .short, second: .tall): "workflow.resetAllParams",
                    TourBoxComboKey(first: .short, second: .c1): "workflow.preset3",
                    TourBoxComboKey(first: .short, second: .c2): "workflow.preset4",
                    TourBoxComboKey(first: .top, second: .tall): "workflow.beforeOriginal",
                    TourBoxComboKey(first: .top, second: .short): "workflow.cropFlipAspect",
                    TourBoxComboKey(first: .top, second: .dpadUp): "workflow.colorLabelRed",
                    TourBoxComboKey(first: .top, second: .dpadLeft): "workflow.colorLabelYellow",
                    TourBoxComboKey(first: .top, second: .dpadRight): "workflow.colorLabelGreen",
                    TourBoxComboKey(first: .top, second: .dpadDown): "workflow.colorLabelBlue",
                    TourBoxComboKey(first: .side, second: .tall): "workflow.copyAdjustments",
                    TourBoxComboKey(first: .side, second: .short): "workflow.pasteAdjustments",
                    TourBoxComboKey(first: .side, second: .top): "workflow.whiteBalancePicker",
                    TourBoxComboKey(first: .short, second: .scrollClick): "hsl.cycleChannel",
                    TourBoxComboKey(first: .knobClick, second: .knobClick): "workflow.toggleFullscreen"
                ],
                rotaryMappings: [
                    // 单独拧 / 滚 / 转
                    TourBoxRotaryComboKey(modifier: nil, rotary: .knobCW): ("activeParam.inc", .standard),
                    TourBoxRotaryComboKey(modifier: nil, rotary: .knobCCW): ("activeParam.dec", .standard),
                    TourBoxRotaryComboKey(modifier: nil, rotary: .scrollUp): ("hsl.activeAdjustInc", .standard),
                    TourBoxRotaryComboKey(modifier: nil, rotary: .scrollDown): ("hsl.activeAdjustDec", .standard),
                    TourBoxRotaryComboKey(modifier: nil, rotary: .dialCW): resolvedDialPair.pos,
                    TourBoxRotaryComboKey(modifier: nil, rotary: .dialCCW): resolvedDialPair.neg,

                    // 按住 + 拧
                    TourBoxRotaryComboKey(modifier: .tall, rotary: .knobCW): (ShortcutActionCatalog.paramIncID("denoise"), .standard),
                    TourBoxRotaryComboKey(modifier: .tall, rotary: .knobCCW): (ShortcutActionCatalog.paramDecID("denoise"), .standard),
                    TourBoxRotaryComboKey(modifier: .short, rotary: .knobCW): (ShortcutActionCatalog.paramIncID("straighten"), .standard),
                    TourBoxRotaryComboKey(modifier: .short, rotary: .knobCCW): (ShortcutActionCatalog.paramDecID("straighten"), .standard),
                    TourBoxRotaryComboKey(modifier: .top, rotary: .knobCW): (ShortcutActionCatalog.paramIncID("contrast"), .standard),
                    TourBoxRotaryComboKey(modifier: .top, rotary: .knobCCW): (ShortcutActionCatalog.paramDecID("contrast"), .standard),
                    TourBoxRotaryComboKey(modifier: .side, rotary: .knobCW): ("workflow.nextPhoto", .standard),
                    TourBoxRotaryComboKey(modifier: .side, rotary: .knobCCW): ("workflow.prevPhoto", .standard),
                    TourBoxRotaryComboKey(modifier: .dpadUp, rotary: .knobCW): (ShortcutActionCatalog.paramIncID("parametricHighlights"), .standard),
                    TourBoxRotaryComboKey(modifier: .dpadUp, rotary: .knobCCW): (ShortcutActionCatalog.paramDecID("parametricHighlights"), .standard),
                    TourBoxRotaryComboKey(modifier: .dpadRight, rotary: .knobCW): (ShortcutActionCatalog.paramIncID("parametricLights"), .standard),
                    TourBoxRotaryComboKey(modifier: .dpadRight, rotary: .knobCCW): (ShortcutActionCatalog.paramDecID("parametricLights"), .standard),
                    TourBoxRotaryComboKey(modifier: .dpadDown, rotary: .knobCW): (ShortcutActionCatalog.paramIncID("parametricShadows"), .standard),
                    TourBoxRotaryComboKey(modifier: .dpadDown, rotary: .knobCCW): (ShortcutActionCatalog.paramDecID("parametricShadows"), .standard),
                    TourBoxRotaryComboKey(modifier: .dpadLeft, rotary: .knobCW): (ShortcutActionCatalog.paramIncID("parametricDarks"), .standard),
                    TourBoxRotaryComboKey(modifier: .dpadLeft, rotary: .knobCCW): (ShortcutActionCatalog.paramDecID("parametricDarks"), .standard),

                    // 按住 + 滚
                    TourBoxRotaryComboKey(modifier: .tall, rotary: .scrollUp): (ShortcutActionCatalog.paramIncID("vibrance"), .standard),
                    TourBoxRotaryComboKey(modifier: .tall, rotary: .scrollDown): (ShortcutActionCatalog.paramDecID("vibrance"), .standard),
                    TourBoxRotaryComboKey(modifier: .short, rotary: .scrollUp): (ShortcutActionCatalog.paramIncID("saturation"), .standard),
                    TourBoxRotaryComboKey(modifier: .short, rotary: .scrollDown): (ShortcutActionCatalog.paramDecID("saturation"), .standard),
                    TourBoxRotaryComboKey(modifier: .top, rotary: .scrollUp): (ShortcutActionCatalog.paramIncID("grain"), .standard),
                    TourBoxRotaryComboKey(modifier: .top, rotary: .scrollDown): (ShortcutActionCatalog.paramDecID("grain"), .standard),
                    TourBoxRotaryComboKey(modifier: .side, rotary: .scrollUp): ("workflow.ratingInc", .standard),
                    TourBoxRotaryComboKey(modifier: .side, rotary: .scrollDown): ("workflow.ratingDec", .standard),
                    TourBoxRotaryComboKey(modifier: .scrollClick, rotary: .scrollUp): ("hsl.nextBand", .standard),
                    TourBoxRotaryComboKey(modifier: .scrollClick, rotary: .scrollDown): ("hsl.prevBand", .standard),
                    TourBoxRotaryComboKey(modifier: .dpadUp, rotary: .scrollUp): (ShortcutActionCatalog.paramIncID("texture"), .standard),
                    TourBoxRotaryComboKey(modifier: .dpadUp, rotary: .scrollDown): (ShortcutActionCatalog.paramDecID("texture"), .standard),
                    TourBoxRotaryComboKey(modifier: .dpadRight, rotary: .scrollUp): (ShortcutActionCatalog.paramIncID("clarity"), .standard),
                    TourBoxRotaryComboKey(modifier: .dpadRight, rotary: .scrollDown): (ShortcutActionCatalog.paramDecID("clarity"), .standard),
                    TourBoxRotaryComboKey(modifier: .dpadDown, rotary: .scrollUp): (ShortcutActionCatalog.paramIncID("dehaze"), .standard),
                    TourBoxRotaryComboKey(modifier: .dpadDown, rotary: .scrollDown): (ShortcutActionCatalog.paramDecID("dehaze"), .standard),
                    TourBoxRotaryComboKey(modifier: .dpadLeft, rotary: .scrollUp): (ShortcutActionCatalog.paramIncID("vignette"), .standard),
                    TourBoxRotaryComboKey(modifier: .dpadLeft, rotary: .scrollDown): (ShortcutActionCatalog.paramDecID("vignette"), .standard),

                    // 按住转按 + 转（显式大转盘按压调色/微调）
                    TourBoxRotaryComboKey(modifier: .dialClick, rotary: .dialCW): resolvedDialPair.pos,
                    TourBoxRotaryComboKey(modifier: .dialClick, rotary: .dialCCW): resolvedDialPair.neg
                ]
            )

        case .sheet2C1:
            let useDefaultGrain = (dialTargetParamID == "__hoveredOrActive__" || dialTargetParamID == "__activeFine__")
            let sheet2DialPos: (actionID: String, tier: ParameterStepTier) = useDefaultGrain
                ? (ShortcutActionCatalog.paramIncID("grain"), .standard)
                : resolvedDialPair.pos
            let sheet2DialNeg: (actionID: String, tier: ParameterStepTier) = useDefaultGrain
                ? (ShortcutActionCatalog.paramDecID("grain"), .standard)
                : resolvedDialPair.neg
            result = TourBoxProfile(
                kind: .sheet2C1,
                singleClicks: [
                    .tall: ShortcutActionCatalog.paramFocusID("exposure"),
                    .short: "workflow.cropToggle",
                    .top: ShortcutActionCatalog.paramFocusID("temperature"),
                    .side: "workflow.nextPhoto",
                    .dpadUp: ShortcutActionCatalog.paramFocusID("highlights"),
                    .dpadRight: ShortcutActionCatalog.paramFocusID("whites"),
                    .dpadDown: ShortcutActionCatalog.paramFocusID("shadows"),
                    .dpadLeft: ShortcutActionCatalog.paramFocusID("blacks"),
                    .c1: "workflow.undo",
                    .c2: "workflow.pixel100",
                    .knobClick: "workflow.toggleFullscreen",
                    .scrollClick: "workflow.whiteBalancePicker",
                    .dialClick: "workflow.exportLastSettings",
                    .tour: "hsl.cycleChannel"
                ],
                doubleClicks: [
                    .tall: "workflow.prevPhoto",
                    .short: "workflow.resetAllParams",
                    .top: ShortcutActionCatalog.paramFocusID("tint")
                ],
                buttonCombos: [
                    TourBoxComboKey(first: .tall, second: .c1): "workflow.preset1",
                    TourBoxComboKey(first: .tall, second: .c2): "workflow.preset2",
                    TourBoxComboKey(first: .short, second: .tall): "workflow.resetAllParams",
                    TourBoxComboKey(first: .top, second: .tall): "workflow.beforeOriginal",
                    TourBoxComboKey(first: .top, second: .short): "workflow.cropFlipAspect",
                    TourBoxComboKey(first: .side, second: .tall): "workflow.copyAdjustments",
                    TourBoxComboKey(first: .side, second: .short): "workflow.pasteAdjustments",
                    TourBoxComboKey(first: .side, second: .top): "workflow.whiteBalancePicker",
                    TourBoxComboKey(first: .side, second: .dpadUp): ShortcutActionCatalog.paramFocusID("denoise"),
                    TourBoxComboKey(first: .side, second: .dpadRight): ShortcutActionCatalog.paramFocusID("sharpenDetail"),
                    TourBoxComboKey(first: .side, second: .dpadDown): ShortcutActionCatalog.paramFocusID("denoiseColor"),
                    TourBoxComboKey(first: .side, second: .dpadLeft): ShortcutActionCatalog.paramFocusID("sharpen")
                ],
                rotaryMappings: [
                    TourBoxRotaryComboKey(modifier: nil, rotary: .knobCW): ("activeParam.inc", .standard),
                    TourBoxRotaryComboKey(modifier: nil, rotary: .knobCCW): ("activeParam.dec", .standard),
                    TourBoxRotaryComboKey(modifier: nil, rotary: .scrollUp): ("activeParam.fineInc", .fine),
                    TourBoxRotaryComboKey(modifier: nil, rotary: .scrollDown): ("activeParam.fineDec", .fine),
                    TourBoxRotaryComboKey(modifier: nil, rotary: .dialCW): sheet2DialPos,
                    TourBoxRotaryComboKey(modifier: nil, rotary: .dialCCW): sheet2DialNeg,

                    // 按住 + 拧
                    TourBoxRotaryComboKey(modifier: .tall, rotary: .knobCW): (ShortcutActionCatalog.paramIncID("saturation"), .standard),
                    TourBoxRotaryComboKey(modifier: .tall, rotary: .knobCCW): (ShortcutActionCatalog.paramDecID("saturation"), .standard),
                    TourBoxRotaryComboKey(modifier: .short, rotary: .knobCW): (ShortcutActionCatalog.paramIncID("straighten"), .standard),
                    TourBoxRotaryComboKey(modifier: .short, rotary: .knobCCW): (ShortcutActionCatalog.paramDecID("straighten"), .standard),
                    TourBoxRotaryComboKey(modifier: .top, rotary: .knobCW): (ShortcutActionCatalog.paramIncID("contrast"), .standard),
                    TourBoxRotaryComboKey(modifier: .top, rotary: .knobCCW): (ShortcutActionCatalog.paramDecID("contrast"), .standard),
                    TourBoxRotaryComboKey(modifier: .side, rotary: .knobCW): ("workflow.nextPhoto", .standard),
                    TourBoxRotaryComboKey(modifier: .side, rotary: .knobCCW): ("workflow.prevPhoto", .standard),
                    TourBoxRotaryComboKey(modifier: .dpadUp, rotary: .knobCW): (ShortcutActionCatalog.paramIncID("parametricHighlights"), .standard),
                    TourBoxRotaryComboKey(modifier: .dpadUp, rotary: .knobCCW): (ShortcutActionCatalog.paramDecID("parametricHighlights"), .standard),
                    TourBoxRotaryComboKey(modifier: .dpadRight, rotary: .knobCW): (ShortcutActionCatalog.paramIncID("parametricLights"), .standard),
                    TourBoxRotaryComboKey(modifier: .dpadRight, rotary: .knobCCW): (ShortcutActionCatalog.paramDecID("parametricLights"), .standard),
                    TourBoxRotaryComboKey(modifier: .dpadDown, rotary: .knobCW): (ShortcutActionCatalog.paramIncID("parametricShadows"), .standard),
                    TourBoxRotaryComboKey(modifier: .dpadDown, rotary: .knobCCW): (ShortcutActionCatalog.paramDecID("parametricShadows"), .standard),
                    TourBoxRotaryComboKey(modifier: .dpadLeft, rotary: .knobCW): (ShortcutActionCatalog.paramIncID("parametricDarks"), .standard),
                    TourBoxRotaryComboKey(modifier: .dpadLeft, rotary: .knobCCW): (ShortcutActionCatalog.paramDecID("parametricDarks"), .standard),

                    // 按住 + 滚
                    TourBoxRotaryComboKey(modifier: .tall, rotary: .scrollUp): (ShortcutActionCatalog.paramIncID("exposure"), .standard),
                    TourBoxRotaryComboKey(modifier: .tall, rotary: .scrollDown): (ShortcutActionCatalog.paramDecID("exposure"), .standard),
                    TourBoxRotaryComboKey(modifier: .top, rotary: .scrollUp): ("workflow.exportLastSettings", .standard),
                    TourBoxRotaryComboKey(modifier: .top, rotary: .scrollDown): ("workflow.exportLastSettings", .standard),
                    TourBoxRotaryComboKey(modifier: .side, rotary: .scrollUp): ("workflow.exportDialog", .standard),
                    TourBoxRotaryComboKey(modifier: .side, rotary: .scrollDown): ("workflow.exportDialog", .standard),
                    TourBoxRotaryComboKey(modifier: .dpadUp, rotary: .scrollUp): (ShortcutActionCatalog.paramIncID("texture"), .standard),
                    TourBoxRotaryComboKey(modifier: .dpadUp, rotary: .scrollDown): (ShortcutActionCatalog.paramDecID("texture"), .standard),
                    TourBoxRotaryComboKey(modifier: .dpadRight, rotary: .scrollUp): (ShortcutActionCatalog.paramIncID("clarity"), .standard),
                    TourBoxRotaryComboKey(modifier: .dpadRight, rotary: .scrollDown): (ShortcutActionCatalog.paramDecID("clarity"), .standard),
                    TourBoxRotaryComboKey(modifier: .dpadDown, rotary: .scrollUp): (ShortcutActionCatalog.paramIncID("dehaze"), .standard),
                    TourBoxRotaryComboKey(modifier: .dpadDown, rotary: .scrollDown): (ShortcutActionCatalog.paramDecID("dehaze"), .standard),
                    TourBoxRotaryComboKey(modifier: .dpadLeft, rotary: .scrollUp): (ShortcutActionCatalog.paramIncID("vignette"), .standard),
                    TourBoxRotaryComboKey(modifier: .dpadLeft, rotary: .scrollDown): (ShortcutActionCatalog.paramDecID("vignette"), .standard),

                    // 按住 + 转
                    TourBoxRotaryComboKey(modifier: .top, rotary: .dialCW): (ShortcutActionCatalog.paramIncID("grainSize"), .standard),
                    TourBoxRotaryComboKey(modifier: .top, rotary: .dialCCW): (ShortcutActionCatalog.paramDecID("grainSize"), .standard),
                    TourBoxRotaryComboKey(modifier: .dialClick, rotary: .dialCW): (ShortcutActionCatalog.paramIncID("grainRoughness"), .standard),
                    TourBoxRotaryComboKey(modifier: .dialClick, rotary: .dialCCW): (ShortcutActionCatalog.paramDecID("grainRoughness"), .standard)
                ]
            )
        }

        for (slotKey, overrideValue) in customOverrides {
            if slotKey.hasPrefix("single:") {
                let raw = String(slotKey.dropFirst("single:".count))
                guard let btn = TourBoxButton(rawValue: raw) else { continue }
                if overrideValue.isEmpty { result.singleClicks.removeValue(forKey: btn) }
                else { result.singleClicks[btn] = overrideValue }
            } else if slotKey.hasPrefix("double:") {
                let raw = String(slotKey.dropFirst("double:".count))
                guard let btn = TourBoxButton(rawValue: raw) else { continue }
                if overrideValue.isEmpty { result.doubleClicks.removeValue(forKey: btn) }
                else { result.doubleClicks[btn] = overrideValue }
            } else if let (b1, b2) = TourBoxSlotKey.parseComboKey(slotKey) {
                result.buttonCombos.removeValue(forKey: TourBoxComboKey(first: b1, second: b2))
                result.buttonCombos.removeValue(forKey: TourBoxComboKey(first: b2, second: b1))
                if !overrideValue.isEmpty {
                    result.buttonCombos[TourBoxComboKey(first: b1, second: b2)] = overrideValue
                }
            } else if let (mod, wheel) = TourBoxSlotKey.parseRotaryKey(slotKey) {
                let kPos = TourBoxRotaryComboKey(modifier: mod, rotary: wheel.positiveRotary)
                let kNeg = TourBoxRotaryComboKey(modifier: mod, rotary: wheel.negativeRotary)
                if let pair = TourBoxRotaryPairCodec.resolvePair(encoded: overrideValue) {
                    result.rotaryMappings[kPos] = pair.pos
                    result.rotaryMappings[kNeg] = pair.neg
                } else {
                    result.rotaryMappings.removeValue(forKey: kPos)
                    result.rotaryMappings.removeValue(forKey: kNeg)
                }
            }
        }
        return result
    }
}

// MARK: - 组合键、修饰旋钮与双击防误触状态机

@MainActor
final class TourBoxInputStateMachine {
    var profile: TourBoxProfile
    var doubleClickWindow: TimeInterval = 0.26
    var scheduleTimer: Bool = true
    var onAction: ((TourBoxActionResolution) -> Void)?

    private(set) var pressedOrder: [TourBoxButton] = []
    private var comboUsed: Set<TourBoxButton> = []
    private var pendingSingleTap: (button: TourBoxButton, action: TourBoxActionResolution, task: Task<Void, Never>?)?

    init(profile: TourBoxProfile, scheduleTimer: Bool = true) {
        self.profile = profile
        self.scheduleTimer = scheduleTimer
    }

    func reset() {
        pendingSingleTap?.task?.cancel()
        pendingSingleTap = nil
        pressedOrder.removeAll()
        comboUsed.removeAll()
    }

    func handleByte(_ byte: UInt8, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard let raw = TourBoxHardware.decodeByte(byte) else { return }
        handleRawEvent(raw, now: now)
    }

    func handleRawEvent(_ event: TourBoxRawEvent, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        switch event {
        case .buttonDown(let button):
            handleButtonDown(button)
        case .buttonUp(let button):
            handleButtonUp(button, now: now)
        case .rotary(let rotary):
            handleRotary(rotary)
        case .rotaryStop:
            break
        }
    }

    func flushPendingTapIfNeeded() {
        guard let pending = pendingSingleTap else { return }
        pending.task?.cancel()
        pendingSingleTap = nil
        onAction?(pending.action)
    }

    private func handleButtonDown(_ button: TourBoxButton) {
        if !pressedOrder.contains(button) {
            pressedOrder.append(button)
        }
        comboUsed.remove(button)

        // 若另一个按键正被按住，尝试匹配双键组合（支持前后顺序容错）
        if let held = pressedOrder.last(where: { $0 != button }) {
            let directKey = TourBoxComboKey(first: held, second: button)
            let reverseKey = TourBoxComboKey(first: button, second: held)
            if let actionID = profile.buttonCombos[directKey] ?? profile.buttonCombos[reverseKey] {
                cancelPendingTap()
                comboUsed.insert(held)
                comboUsed.insert(button)
                let hex = String(format: "0x%02X + 0x%02X", held.pressByte, button.pressByte)
                onAction?(TourBoxActionResolution(
                    actionID: actionID,
                    tier: .standard,
                    hardwareLabel: "\(held.displayName) + \(button.displayName)",
                    rawHexLabel: hex
                ))
                return
            }
        }
    }

    private func handleButtonUp(_ button: TourBoxButton, now: TimeInterval) {
        pressedOrder.removeAll { $0 == button }
        let wasCombo = comboUsed.remove(button) != nil
        if wasCombo { return }

        let doubleActionID = profile.doubleClicks[button]
        let singleActionID = profile.singleClicks[button]

        if let doubleActionID {
            if let pending = pendingSingleTap, pending.button == button {
                pending.task?.cancel()
                pendingSingleTap = nil
                let hex = String(format: "0x%02X ×2", button.pressByte)
                onAction?(TourBoxActionResolution(
                    actionID: doubleActionID,
                    tier: .standard,
                    hardwareLabel: "\(button.displayName) ×2",
                    rawHexLabel: hex
                ))
                return
            }

            if pendingSingleTap != nil {
                flushPendingTapIfNeeded()
            }

            guard let singleActionID else { return }
            let action = TourBoxActionResolution(
                actionID: singleActionID,
                tier: .standard,
                hardwareLabel: button.displayName,
                rawHexLabel: String(format: "0x%02X", button.pressByte)
            )

            let delayNs = UInt64(max(0.05, doubleClickWindow) * 1_000_000_000)
            let task: Task<Void, Never>? = scheduleTimer ? Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: delayNs)
                guard !Task.isCancelled else { return }
                self?.flushPendingTapIfNeeded()
            } : nil
            pendingSingleTap = (button: button, action: action, task: task)
            return
        }

        if pendingSingleTap != nil {
            flushPendingTapIfNeeded()
        }

        if let singleActionID {
            onAction?(TourBoxActionResolution(
                actionID: singleActionID,
                tier: .standard,
                hardwareLabel: button.displayName,
                rawHexLabel: String(format: "0x%02X", button.pressByte)
            ))
        }
    }

    private func handleRotary(_ rotary: TourBoxRotary) {
        // 如果用户刚单击参数键就立刻拧旋钮，先立即提交该待定单击（0ms 跟手），再执行拧动作
        if pendingSingleTap != nil {
            flushPendingTapIfNeeded()
        }

        // 查找当前按住的修饰键（优先最后按下的修饰键）
        for mod in pressedOrder.reversed() {
            let key = TourBoxRotaryComboKey(modifier: mod, rotary: rotary)
            if let hit = profile.rotaryMappings[key] {
                comboUsed.insert(mod)
                let hex = String(format: "0x%02X + 0x%02X", mod.pressByte, rotary.byteCode)
                onAction?(TourBoxActionResolution(
                    actionID: hit.actionID,
                    tier: hit.tier,
                    hardwareLabel: "\(mod.displayName) + \(rotary.displayName)",
                    rawHexLabel: hex
                ))
                return
            }
        }

        // 无修饰键匹配时回落到单独旋转映射
        let baseKey = TourBoxRotaryComboKey(modifier: nil, rotary: rotary)
        if let hit = profile.rotaryMappings[baseKey] {
            onAction?(TourBoxActionResolution(
                actionID: hit.actionID,
                tier: hit.tier,
                hardwareLabel: rotary.displayName,
                rawHexLabel: String(format: "0x%02X", rotary.byteCode)
            ))
        }
    }

    private func cancelPendingTap() {
        pendingSingleTap?.task?.cancel()
        pendingSingleTap = nil
    }
}

// MARK: - 持久化配置与连接状态模型

struct TourBoxSettingsPayload: Codable, Equatable {
    var version: Int = 2
    var presetKind: TourBoxPresetKind = .sheet1LR
    var dialTargetParamID: String = "__hoveredOrActive__"
    var hapticStrength: TourBoxHapticStrength = .weak
    var hapticSpeed: TourBoxHapticSpeed = .fast
    var onlyWhenAppActive: Bool = true
    var autoStartConsoleBridge: Bool = true
    var consoleBridgePort: UInt16 = 50500
    var autoConnectUSB: Bool = true
    var autoConnectBLE: Bool = false
    var preferredSerialPort: String = ""
    var lastBLEPeripheralUUID: String = ""
    var customOverrides: [String: String] = [:]

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        presetKind = try c.decodeIfPresent(TourBoxPresetKind.self, forKey: .presetKind) ?? .sheet1LR
        let savedDial = try c.decodeIfPresent(String.self, forKey: .dialTargetParamID)
        // 旧版 v1 默认 "__activeFine__" 平滑升级为智能悬停直调
        if version < 2 && savedDial == "__activeFine__" {
            dialTargetParamID = "__hoveredOrActive__"
        } else {
            dialTargetParamID = savedDial ?? "__hoveredOrActive__"
        }
        hapticStrength = try c.decodeIfPresent(TourBoxHapticStrength.self, forKey: .hapticStrength) ?? .weak
        hapticSpeed = try c.decodeIfPresent(TourBoxHapticSpeed.self, forKey: .hapticSpeed) ?? .fast
        onlyWhenAppActive = try c.decodeIfPresent(Bool.self, forKey: .onlyWhenAppActive) ?? true
        autoStartConsoleBridge = try c.decodeIfPresent(Bool.self, forKey: .autoStartConsoleBridge) ?? true
        let decodedPort = try c.decodeIfPresent(UInt16.self, forKey: .consoleBridgePort) ?? 50500
        consoleBridgePort = decodedPort == 0 ? 50500 : decodedPort
        autoConnectUSB = try c.decodeIfPresent(Bool.self, forKey: .autoConnectUSB) ?? true
        autoConnectBLE = try c.decodeIfPresent(Bool.self, forKey: .autoConnectBLE) ?? false
        preferredSerialPort = try c.decodeIfPresent(String.self, forKey: .preferredSerialPort) ?? ""
        lastBLEPeripheralUUID = try c.decodeIfPresent(String.self, forKey: .lastBLEPeripheralUUID) ?? ""
        customOverrides = try c.decodeIfPresent([String: String].self, forKey: .customOverrides) ?? [:]
        version = 2
    }
}

enum TourBoxConnectionState: Equatable {
    case disconnected
    case connecting(String)
    case bridgeListening(port: UInt16)
    case connectedBridge(port: UInt16, peer: String)
    case connectedUSB(port: String, product: String)
    case connectedBLE(name: String)
    case busyByConsole(String)
    case error(String)

    var isConnected: Bool {
        switch self {
        case .connectedUSB, .connectedBLE, .connectedBridge: return true
        default: return false
        }
    }

    var isBridgeActive: Bool {
        switch self {
        case .bridgeListening, .connectedBridge: return true
        default: return false
        }
    }

    var summaryText: String {
        switch self {
        case .disconnected: return "未连接硬件（支持控制台 50500 桥接或 USB/蓝牙直连）"
        case .connecting(let detail): return "正在连接 \(detail)…"
        case .bridgeListening(let port): return "控制台桥接监听中（TCP \(port)，请在 TourBox 控制台切至 Max/MSP 预设）"
        case .connectedBridge(let port, _): return "已通过 TourBox 控制台桥接连接（Max/MSP · TCP \(port)）"
        case .connectedUSB(let port, let product): return "已通过 USB 原生直连 \(product)（\(port)）"
        case .connectedBLE(let name): return "已通过蓝牙 BLE 原生直连 \(name)"
        case .busyByConsole(let msg): return msg
        case .error(let msg): return msg
        }
    }
}

struct TourBoxSerialPortCandidate: Identifiable, Hashable {
    var id: String { path }
    let path: String
    let productName: String
    let vendorName: String
    let vendorID: Int?
    let productID: Int?

    var isTourBoxLikely: Bool {
        if productName.localizedCaseInsensitiveContains("tourbox") || vendorName.localizedCaseInsensitiveContains("tourbox") {
            return true
        }
        if let vendorID, let productID {
            return TourBoxHardware.knownVendorProductPairs.contains { $0.vid == vendorID && $0.pid == productID }
        }
        return false
    }

    var displayTitle: String {
        let name = productName.isEmpty ? URL(fileURLWithPath: path).lastPathComponent : productName
        if let vendorID, let productID {
            return String(format: "%@ (0x%04X:0x%04X) · %@", name, vendorID, productID, URL(fileURLWithPath: path).lastPathComponent)
        }
        return "\(name) · \(URL(fileURLWithPath: path).lastPathComponent)"
    }
}

// MARK: - USB CDC-ACM 原生串口传输（IOKit + POSIX raw termios）

private enum TourBoxTTYConstants {
    static let tiocExcl: UInt = 0x2000740d
    static let tiocMGet: UInt = 0x4004746a
    static let tiocMSet: UInt = 0x8004746d
}

final class TourBoxUSBTransport: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.zeno.phos.tourbox.usb", qos: .userInteractive)
    private var fd: Int32 = -1
    private var readSource: DispatchSourceRead?
    private var acceptInput = false
    private(set) var currentPort: String = ""

    var onBytes: ((Data) -> Void)?
    var onDisconnected: ((String?) -> Void)?
    var onDiagnostic: ((String) -> Void)?

    private static func formatHexPrefix(_ data: Data, limit: Int = 16) -> String {
        let prefix = data.prefix(limit)
        let hex = prefix.map { String(format: "%02X", $0) }.joined(separator: " ")
        return data.count > limit ? "\(hex) …" : hex
    }

    static func discoverPorts() -> [TourBoxSerialPortCandidate] {
        var candidates: [TourBoxSerialPortCandidate] = []
        guard let matchDict = IOServiceMatching(kIOSerialBSDServiceValue) else { return [] }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matchDict, &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }

        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            defer { IOObjectRelease(service) }

            guard let callout = stringProperty(service, key: kIOCalloutDeviceKey) else { continue }
            let fileName = URL(fileURLWithPath: callout).lastPathComponent.lowercased()
            if fileName.contains("bluetooth-incoming-port") || fileName.contains("debug-console") {
                continue
            }

            let usbInfo = findUSBProperties(startingAt: service)
            candidates.append(TourBoxSerialPortCandidate(
                path: callout,
                productName: usbInfo.product,
                vendorName: usbInfo.vendor,
                vendorID: usbInfo.vid,
                productID: usbInfo.pid
            ))
        }

        return candidates.sorted { a, b in
            if a.isTourBoxLikely != b.isTourBoxLikely { return a.isTourBoxLikely }
            return a.path < b.path
        }
    }

    func connect(
        port: String,
        hapticStrength: TourBoxHapticStrength,
        hapticSpeed: TourBoxHapticSpeed,
        completion: @escaping @Sendable (Result<Void, Error>) -> Void
    ) {
        queue.async { [weak self] in
            guard let self else { return }
            self.closeLocked(notify: false, reason: nil)

            let openFD = Darwin.open(port, O_RDWR | O_NOCTTY | O_NONBLOCK)
            if openFD < 0 {
                let errCode = errno
                let msg: String
                if errCode == EBUSY || errCode == EACCES {
                    msg = "串口 \(port) 已被其他软件（如 TourBox Console）占用，请先关闭后再直连。"
                } else {
                    msg = "无法打开串口 \(port)：\(String(cString: strerror(errCode)))"
                }
                completion(.failure(NSError(domain: "TourBoxUSB", code: Int(errCode), userInfo: [NSLocalizedDescriptionKey: msg])))
                return
            }

            var keepFD = true
            defer {
                if !keepFD {
                    Darwin.close(openFD)
                }
            }

            let exclRes = ioctl(openFD, TourBoxTTYConstants.tiocExcl)

            var tty = termios()
            guard tcgetattr(openFD, &tty) == 0 else {
                let errCode = errno
                keepFD = false
                let msg = "读取串口属性失败：\(String(cString: strerror(errCode)))"
                completion(.failure(NSError(domain: "TourBoxUSB", code: Int(errCode), userInfo: [NSLocalizedDescriptionKey: msg])))
                return
            }

            cfmakeraw(&tty)
            cfsetspeed(&tty, speed_t(B115200))
            tty.c_cflag |= tcflag_t(CLOCAL | CREAD | CS8)
            tty.c_cflag &= ~tcflag_t(PARENB | CSTOPB | CRTSCTS)
            withUnsafeMutableBytes(of: &tty.c_cc) { rawCC in
                rawCC[Int(VMIN)] = 1
                rawCC[Int(VTIME)] = 0
            }

            guard tcsetattr(openFD, TCSANOW, &tty) == 0 else {
                let errCode = errno
                keepFD = false
                let msg = "配置 115200 串口参数失败：\(String(cString: strerror(errCode)))"
                completion(.failure(NSError(domain: "TourBoxUSB", code: Int(errCode), userInfo: [NSLocalizedDescriptionKey: msg])))
                return
            }

            var modemBits: Int32 = 0
            if ioctl(openFD, TourBoxTTYConstants.tiocMGet, &modemBits) == 0 {
                modemBits |= Int32(TIOCM_DTR | TIOCM_RTS)
                _ = ioctl(openFD, TourBoxTTYConstants.tiocMSet, &modemBits)
            }
            tcflush(openFD, TCIOFLUSH)

            self.fd = openFD
            self.currentPort = port
            self.acceptInput = false
            self.onDiagnostic?("打开串口 \(URL(fileURLWithPath: port).lastPathComponent) 成功（TIOCEXCL=\(exclRes == 0 ? "OK" : "errno=\(errno)")，115200 8N1）")

            // 发送解锁包
            guard self.writeAllLocked(TourBoxHardware.unlockPacket, to: openFD) else {
                self.closeLocked(notify: false, reason: nil)
                completion(.failure(NSError(domain: "TourBoxUSB", code: -2, userInfo: [NSLocalizedDescriptionKey: "向 TourBox 发送解锁包失败"])))
                return
            }

            // 等待设备回应并排空缓冲
            Thread.sleep(forTimeInterval: 0.24)
            guard self.fd == openFD else { return }
            let unlockReply = self.drainInputLocked(from: openFD)
            if unlockReply.isEmpty {
                self.onDiagnostic?("8B 解锁包已发送，暂未收到握手回执（0B），继续下发 94B 配置包")
            } else {
                self.onDiagnostic?("握手应答 \(unlockReply.count)B: \(Self.formatHexPrefix(unlockReply))")
            }

            // 下发 94 字节配置/震动参数
            let configPacket = TourBoxHardware.buildConfigPacket(strength: hapticStrength, speed: hapticSpeed)
            let cfgOK = self.writeAllLocked(configPacket, to: openFD)
            Thread.sleep(forTimeInterval: 0.10)
            guard self.fd == openFD else { return }
            let cfgReply = self.drainInputLocked(from: openFD)
            self.onDiagnostic?("94B 震动配置包写入\(cfgOK ? "成功" : "失败")（回读 \(cfgReply.count)B）")

            self.acceptInput = true
            self.startReadSourceLocked(for: openFD)
            completion(.success(()))
        }
    }

    func updateHaptics(strength: TourBoxHapticStrength, speed: TourBoxHapticSpeed) {
        queue.async { [weak self] in
            guard let self, self.fd >= 0 else { return }
            let packet = TourBoxHardware.buildConfigPacket(strength: strength, speed: speed)
            _ = self.writeAllLocked(packet, to: self.fd)
        }
    }

    func disconnect() {
        queue.async { [weak self] in
            self?.closeLocked(notify: false, reason: nil)
        }
    }

    private func startReadSourceLocked(for targetFD: Int32) {
        let source = DispatchSource.makeReadSource(fileDescriptor: targetFD, queue: queue)
        source.setEventHandler { [weak self] in
            guard let self, self.fd == targetFD else { return }
            var buffer = [UInt8](repeating: 0, count: 256)
            while true {
                let n = Darwin.read(targetFD, &buffer, buffer.count)
                if n > 0 {
                    let chunk = Data(buffer.prefix(n))
                    let isResponse = TourBoxProtocolFilter.isDeviceResponseFrame(chunk)
                    if isResponse {
                        self.onDiagnostic?("[RESP] USB \(chunk.count)B: \(Self.formatHexPrefix(chunk))")
                    } else if self.acceptInput {
                        self.onDiagnostic?("USB RX \(chunk.count)B: \(Self.formatHexPrefix(chunk))")
                        self.onBytes?(chunk)
                    }
                } else if n == 0 {
                    self.closeLocked(notify: true, reason: "TourBox USB 连接已断开")
                    return
                } else {
                    if errno == EAGAIN || errno == EWOULDBLOCK {
                        break
                    }
                    self.closeLocked(notify: true, reason: "TourBox USB 读取中断（设备已拔出）")
                    return
                }
            }
        }
        source.setCancelHandler { [fdToClose = targetFD] in
            if fdToClose >= 0 {
                Darwin.close(fdToClose)
            }
        }
        self.readSource = source
        source.resume()
    }

    private func closeLocked(notify: Bool, reason: String?) {
        acceptInput = false
        currentPort = ""
        if let src = readSource {
            readSource = nil
            fd = -1
            src.cancel()
        } else if fd >= 0 {
            Darwin.close(fd)
            fd = -1
        }
        if notify {
            onDisconnected?(reason)
        }
    }

    private func writeAllLocked(_ data: Data, to targetFD: Int32) -> Bool {
        let bytes = [UInt8](data)
        var sent = 0
        while sent < bytes.count {
            let n = bytes.withUnsafeBytes { rawPtr -> Int in
                guard let base = rawPtr.baseAddress else { return -1 }
                return Darwin.write(targetFD, base.advanced(by: sent), bytes.count - sent)
            }
            if n > 0 {
                sent += n
            } else if n < 0 && (errno == EAGAIN || errno == EINTR) {
                Thread.sleep(forTimeInterval: 0.005)
            } else {
                return false
            }
        }
        return true
    }

    @discardableResult
    private func drainInputLocked(from targetFD: Int32) -> Data {
        var collected = Data()
        var tmp = [UInt8](repeating: 0, count: 256)
        while true {
            let n = Darwin.read(targetFD, &tmp, tmp.count)
            if n > 0 {
                collected.append(contentsOf: tmp.prefix(n))
            } else {
                break
            }
        }
        return collected
    }

    private static func stringProperty(_ entry: io_registry_entry_t, key: String) -> String? {
        guard let prop = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else {
            return nil
        }
        return prop as? String
    }

    private static func intProperty(_ entry: io_registry_entry_t, key: String) -> Int? {
        guard let prop = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else {
            return nil
        }
        return (prop as? NSNumber)?.intValue
    }

    private static func findUSBProperties(startingAt service: io_registry_entry_t) -> (vid: Int?, pid: Int?, product: String, vendor: String) {
        var current = service
        IOObjectRetain(current)
        var vid: Int?
        var pid: Int?
        var product = ""
        var vendor = ""

        for _ in 0..<8 {
            if vid == nil { vid = intProperty(current, key: "idVendor") }
            if pid == nil { pid = intProperty(current, key: "idProduct") }
            if product.isEmpty {
                product = stringProperty(current, key: "USB Product Name")
                    ?? stringProperty(current, key: "kUSBProductString")
                    ?? ""
            }
            if vendor.isEmpty {
                vendor = stringProperty(current, key: "USB Vendor Name")
                    ?? stringProperty(current, key: "kUSBVendorString")
                    ?? ""
            }
            if vid != nil && pid != nil && !product.isEmpty { break }

            var parent: io_registry_entry_t = 0
            let kr = IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent)
            IOObjectRelease(current)
            if kr != KERN_SUCCESS || parent == 0 {
                current = 0
                break
            }
            current = parent
        }
        if current != 0 { IOObjectRelease(current) }
        return (vid, pid, product, vendor)
    }
}

// MARK: - 蓝牙 BLE 原生传输（CoreBluetooth GATT FFF0 / FFF1 / FFF2）

@MainActor
final class TourBoxBLETransport: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var notifyCharacteristic: CBCharacteristic?
    private var writeCharacteristic: CBCharacteristic?
    private var wantConnect = false
    private var acceptInput = false
    private var hapticStrength: TourBoxHapticStrength = .weak
    private var hapticSpeed: TourBoxHapticSpeed = .fast
    private var handshakeTask: Task<Void, Never>?
    private var lastUUIDString: String = ""

    var onStatus: ((TourBoxConnectionState) -> Void)?
    var onPeripheralUUID: ((String) -> Void)?
    var onBytes: ((Data) -> Void)?
    var onDiagnostic: ((String) -> Void)?

    private nonisolated static let serviceUUID = CBUUID(string: TourBoxHardware.bleServiceUUID)
    private nonisolated static let notifyUUID = CBUUID(string: TourBoxHardware.bleNotifyUUID)
    private nonisolated static let writeUUID = CBUUID(string: TourBoxHardware.bleWriteUUID)

    func connect(lastUUID: String, strength: TourBoxHapticStrength, speed: TourBoxHapticSpeed) {
        lastUUIDString = lastUUID
        hapticStrength = strength
        hapticSpeed = speed
        wantConnect = true
        acceptInput = false
        onStatus?(.connecting("蓝牙 TourBox"))

        if central == nil {
            central = CBCentralManager(delegate: self, queue: nil)
        } else if let central {
            handlePowerState(central)
        }
    }

    func updateHaptics(strength: TourBoxHapticStrength, speed: TourBoxHapticSpeed) {
        hapticStrength = strength
        hapticSpeed = speed
        guard acceptInput, let peripheral, let writeCharacteristic else { return }
        for chunk in TourBoxHardware.bleConfigChunks(strength: strength, speed: speed) {
            peripheral.writeValue(chunk, for: writeCharacteristic, type: .withoutResponse)
        }
    }

    func disconnect() {
        wantConnect = false
        acceptInput = false
        handshakeTask?.cancel()
        handshakeTask = nil
        central?.stopScan()
        if let peripheral, let notifyCharacteristic, notifyCharacteristic.isNotifying {
            peripheral.setNotifyValue(false, for: notifyCharacteristic)
        }
        if let peripheral {
            central?.cancelPeripheralConnection(peripheral)
        }
        peripheral = nil
        notifyCharacteristic = nil
        writeCharacteristic = nil
    }

    private func handlePowerState(_ central: CBCentralManager) {
        guard wantConnect else { return }
        switch central.state {
        case .poweredOn:
            // 1) 优先复用系统已连接的服务设备或上次记忆的 UUID
            let connected = central.retrieveConnectedPeripherals(withServices: [Self.serviceUUID])
            if let existing = connected.first(where: { ($0.name ?? "").localizedCaseInsensitiveContains("tourbox") }) ?? connected.first {
                beginConnectPeripheral(existing)
                return
            }
            if let uuid = UUID(uuidString: lastUUIDString),
               let known = central.retrievePeripherals(withIdentifiers: [uuid]).first {
                beginConnectPeripheral(known)
                return
            }
            // 2) 扫描附近的蓝牙 TourBox
            central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        case .unauthorized:
            wantConnect = false
            onStatus?(.error("缺少蓝牙权限，请在系统设置 → 隐私与安全性 → 蓝牙中允许 Phos。"))
        case .poweredOff:
            onStatus?(.error("Mac 蓝牙已关闭，请开启蓝牙后重试。"))
        case .unsupported:
            wantConnect = false
            onStatus?(.error("当前设备不支持低功耗蓝牙 (BLE)。"))
        default:
            break
        }
    }

    private func beginConnectPeripheral(_ p: CBPeripheral) {
        central?.stopScan()
        peripheral = p
        p.delegate = self
        central?.connect(p, options: nil)
    }

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor [weak self] in
            self?.handlePowerState(central)
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let advName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? ""
        let name = peripheral.name ?? advName
        let serviceUUIDs = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        let matchesName = name.localizedCaseInsensitiveContains("tourbox")
        let matchesService = serviceUUIDs.contains(Self.serviceUUID)
        guard matchesName || matchesService else { return }

        Task { @MainActor [weak self] in
            guard let self, self.wantConnect else { return }
            self.beginConnectPeripheral(peripheral)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.onPeripheralUUID?(peripheral.identifier.uuidString)
            peripheral.discoverServices([Self.serviceUUID])
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        let detail = error?.localizedDescription ?? "未知原因"
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.peripheral = nil
            self.onStatus?(.error("蓝牙连接 TourBox 失败：\(detail)"))
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.acceptInput = false
            self.handshakeTask?.cancel()
            self.handshakeTask = nil
            self.notifyCharacteristic = nil
            self.writeCharacteristic = nil
            let wasConnected = self.wantConnect
            self.peripheral = nil
            if wasConnected {
                self.onStatus?(.error("TourBox 蓝牙已断开（\(error?.localizedDescription ?? "设备离开范围")）"))
            } else {
                self.onStatus?(.disconnected)
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let error {
                self.onStatus?(.error("蓝牙服务发现失败：\(error.localizedDescription)"))
                return
            }
            guard let service = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID }) else {
                self.onStatus?(.error("未在该蓝牙设备上发现 TourBox 串口特征服务 (0xFFF0)"))
                return
            }
            peripheral.discoverCharacteristics([Self.notifyUUID, Self.writeUUID], for: service)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let error {
                self.onStatus?(.error("蓝牙特征值发现失败：\(error.localizedDescription)"))
                return
            }
            for ch in service.characteristics ?? [] {
                if ch.uuid == Self.notifyUUID { self.notifyCharacteristic = ch }
                if ch.uuid == Self.writeUUID { self.writeCharacteristic = ch }
            }
            guard let notifyCh = self.notifyCharacteristic, let writeCh = self.writeCharacteristic else {
                self.onStatus?(.error("缺少 TourBox 蓝牙通知/写入特征值 (FFF1/FFF2)"))
                return
            }
            self.onDiagnostic?("BLE 已发现特征 FFF1/FFF2，开始 8B 解锁与 5 分片配置握手")
            peripheral.setNotifyValue(true, for: notifyCh)
            self.runBLEHandshake(peripheral: peripheral, writeChar: writeCh)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, characteristic.uuid == Self.notifyUUID, let data = characteristic.value else { return }
        Task { @MainActor [weak self] in
            guard let self, self.acceptInput else { return }
            let hex = data.prefix(16).map { String(format: "%02X", $0) }.joined(separator: " ")
            if TourBoxProtocolFilter.isDeviceResponseFrame(data) {
                self.onDiagnostic?("[RESP] BLE \(data.count)B: \(hex)")
            } else {
                self.onDiagnostic?("BLE RX \(data.count)B: \(hex)")
                self.onBytes?(data)
            }
        }
    }

    private func runBLEHandshake(peripheral: CBPeripheral, writeChar: CBCharacteristic) {
        handshakeTask?.cancel()
        acceptInput = false
        let strength = hapticStrength
        let speed = hapticSpeed
        handshakeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: 80_000_000)
            guard !Task.isCancelled else { return }
            peripheral.writeValue(TourBoxHardware.unlockPacket, for: writeChar, type: .withoutResponse)

            try? await Task.sleep(nanoseconds: 240_000_000)
            guard !Task.isCancelled else { return }
            for chunk in TourBoxHardware.bleConfigChunks(strength: strength, speed: speed) {
                guard !Task.isCancelled else { return }
                peripheral.writeValue(chunk, for: writeChar, type: .withoutResponse)
                try? await Task.sleep(nanoseconds: 30_000_000)
            }

            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            self.acceptInput = true
            self.onDiagnostic?("BLE 握手完成，设备已就绪：\(peripheral.name ?? "TourBox")")
            self.onStatus?(.connectedBLE(name: peripheral.name ?? "TourBox"))
        }
    }
}

// MARK: - TourBox 官方控制台 Max/MSP 协议 TCP 50500 桥接服务

final class TourBoxTCPBridgeTransport: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.zeno.phos.tourbox.tcpbridge", qos: .userInteractive)
    private var _boundPort: UInt16 = 0
    private var acceptSources: [Int32: DispatchSourceRead] = [:]
    private var clientSources: [Int32: DispatchSourceRead] = [:]

    var boundPort: UInt16 {
        queue.sync { _boundPort }
    }

    var onClientConnected: (@Sendable (UInt16, String) -> Void)?
    var onClientDisconnected: (@Sendable (UInt16) -> Void)?
    var onEvents: (@Sendable ([TourBoxMaxMSPPacket]) -> Void)?
    var onDiagnostic: (@Sendable (String) -> Void)?

    func start(port: UInt16, completion: @escaping @Sendable (Result<UInt16, Error>) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            self.stopLocked()

            let v4FD = Darwin.socket(AF_INET, SOCK_STREAM, 0)
            guard v4FD >= 0 else {
                let err = errno
                completion(.failure(NSError(domain: "TourBoxTCPBridge", code: Int(err), userInfo: [
                    NSLocalizedDescriptionKey: "创建 TCP 50500 监听套接字失败：\(String(cString: strerror(err)))"
                ])))
                return
            }

            var yes: Int32 = 1
            _ = setsockopt(v4FD, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
            _ = fcntl(v4FD, F_SETFL, O_NONBLOCK)

            var addr4 = sockaddr_in()
            addr4.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr4.sin_family = sa_family_t(AF_INET)
            addr4.sin_port = port.bigEndian
            addr4.sin_addr = in_addr(s_addr: UInt32(0x7F000001).bigEndian)

            let bindRes = withUnsafePointer(to: &addr4) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(v4FD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bindRes == 0 else {
                let err = errno
                Darwin.close(v4FD)
                let msg = (err == EADDRINUSE)
                    ? "本地 TCP 端口 \(port) 已被其他程序占用，请关闭占用进程后重试。"
                    : "绑定 127.0.0.1:\(port) 失败：\(String(cString: strerror(err)))"
                completion(.failure(NSError(domain: "TourBoxTCPBridge", code: Int(err), userInfo: [
                    NSLocalizedDescriptionKey: msg
                ])))
                return
            }

            var boundAddr4 = sockaddr_in()
            var len4 = socklen_t(MemoryLayout<sockaddr_in>.size)
            _ = withUnsafeMutablePointer(to: &boundAddr4) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.getsockname(v4FD, $0, &len4)
                }
            }
            let actualPort = UInt16(bigEndian: boundAddr4.sin_port)

            guard Darwin.listen(v4FD, 8) == 0 else {
                let err = errno
                Darwin.close(v4FD)
                completion(.failure(NSError(domain: "TourBoxTCPBridge", code: Int(err), userInfo: [
                    NSLocalizedDescriptionKey: "监听 TCP \(actualPort) 失败：\(String(cString: strerror(err)))"
                ])))
                return
            }

            self._boundPort = actualPort
            self.startAcceptSourceLocked(for: v4FD, listenPort: actualPort)

            // 同时尝试监听 IPv6 [::1]，兼容 localhost 解析优先 ::1 的环境
            var hasIPv6 = false
            let v6FD = Darwin.socket(AF_INET6, SOCK_STREAM, 0)
            if v6FD >= 0 {
                var v6Yes: Int32 = 1
                _ = setsockopt(v6FD, SOL_SOCKET, SO_REUSEADDR, &v6Yes, socklen_t(MemoryLayout<Int32>.size))
                _ = setsockopt(v6FD, IPPROTO_IPV6, IPV6_V6ONLY, &v6Yes, socklen_t(MemoryLayout<Int32>.size))
                _ = fcntl(v6FD, F_SETFL, O_NONBLOCK)
                var addr6 = sockaddr_in6()
                addr6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
                addr6.sin6_family = sa_family_t(AF_INET6)
                addr6.sin6_port = actualPort.bigEndian
                addr6.sin6_addr = in6addr_loopback
                let bind6 = withUnsafePointer(to: &addr6) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.bind(v6FD, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
                    }
                }
                if bind6 == 0 && Darwin.listen(v6FD, 8) == 0 {
                    hasIPv6 = true
                    self.startAcceptSourceLocked(for: v6FD, listenPort: actualPort)
                } else {
                    Darwin.close(v6FD)
                }
            }

            self.onDiagnostic?("Max/MSP TCP 桥接服务已启动：127.0.0.1:\(actualPort)\(hasIPv6 ? " & [::1]:\(actualPort)" : "")")
            completion(.success(actualPort))
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.stopLocked()
        }
    }

    private func startAcceptSourceLocked(for listenFD: Int32, listenPort: UInt16) {
        let source = DispatchSource.makeReadSource(fileDescriptor: listenFD, queue: queue)
        source.setEventHandler { [weak self] in
            guard let self, self.acceptSources[listenFD] != nil else { return }
            while true {
                var storage = sockaddr_storage()
                var addrLen = socklen_t(MemoryLayout<sockaddr_storage>.size)
                let clientFD = withUnsafeMutablePointer(to: &storage) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.accept(listenFD, $0, &addrLen)
                    }
                }
                if clientFD < 0 {
                    break
                }
                _ = fcntl(clientFD, F_SETFL, O_NONBLOCK)
                var yes: Int32 = 1
                _ = setsockopt(clientFD, IPPROTO_TCP, TCP_NODELAY, &yes, socklen_t(MemoryLayout<Int32>.size))
                _ = setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))

                var hostBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                var servBuf = [CChar](repeating: 0, count: Int(NI_MAXSERV))
                let niRes = withUnsafePointer(to: &storage) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.getnameinfo(
                            $0, addrLen,
                            &hostBuf, socklen_t(hostBuf.count),
                            &servBuf, socklen_t(servBuf.count),
                            NI_NUMERICHOST | NI_NUMERICSERV
                        )
                    }
                }
                let peer: String
                if niRes == 0 {
                    let host = String(cString: hostBuf)
                    let serv = String(cString: servBuf)
                    peer = host.contains(":") ? "[\(host)]:\(serv)" : "\(host):\(serv)"
                } else {
                    peer = "127.0.0.1"
                }

                self.startClientSourceLocked(for: clientFD, listenPort: listenPort, peer: peer)
                self.onDiagnostic?("TourBox 控制台已连接 TCP \(listenPort) (\(peer))")
                self.onClientConnected?(listenPort, peer)
            }
        }
        source.setCancelHandler {
            Darwin.close(listenFD)
        }
        acceptSources[listenFD] = source
        source.resume()
    }

    private func startClientSourceLocked(for clientFD: Int32, listenPort: UInt16, peer: String) {
        let source = DispatchSource.makeReadSource(fileDescriptor: clientFD, queue: queue)
        source.setEventHandler { [weak self] in
            guard let self, self.clientSources[clientFD] != nil else { return }
            var buffer = [UInt8](repeating: 0, count: 256)
            while true {
                let n = Darwin.read(clientFD, &buffer, buffer.count)
                if n > 0 {
                    let chunk = Data(buffer.prefix(n))
                    let packets = TourBoxMaxMSPDecoder.decodeChunk(chunk)
                    let hex = chunk.prefix(16).map { String(format: "%02X", $0) }.joined(separator: " ")
                    let decInfo = packets.map { String(format: "0x%02X(%d)", $0.byte, $0.byte) }.joined(separator: ", ")
                    self.onDiagnostic?("TCP \(listenPort) RX \(chunk.count)B: \(hex)\(decInfo.isEmpty ? "" : " -> \(decInfo)")")
                    if !packets.isEmpty {
                        self.onEvents?(packets)
                    }
                } else if n == 0 {
                    self.removeClientLocked(clientFD: clientFD, listenPort: listenPort, peer: peer)
                    return
                } else {
                    if errno == EAGAIN || errno == EWOULDBLOCK {
                        break
                    }
                    self.removeClientLocked(clientFD: clientFD, listenPort: listenPort, peer: peer)
                    return
                }
            }
        }
        source.setCancelHandler {
            Darwin.close(clientFD)
        }
        clientSources[clientFD] = source
        source.resume()
    }

    private func removeClientLocked(clientFD: Int32, listenPort: UInt16, peer: String) {
        if let src = clientSources.removeValue(forKey: clientFD) {
            src.cancel()
        }
        onDiagnostic?("TCP \(listenPort) 客户端已断开 (\(peer))")
        if clientSources.isEmpty && _boundPort > 0 {
            onClientDisconnected?(_boundPort)
        }
    }

    private func stopLocked() {
        _boundPort = 0
        let oldClients = Array(clientSources.values)
        clientSources.removeAll()
        for src in oldClients {
            src.cancel()
        }
        let oldAccepts = Array(acceptSources.values)
        acceptSources.removeAll()
        for src in oldAccepts {
            src.cancel()
        }
    }
}

// MARK: - 全局总控器（自动连接、Console 冲突接管与窗口路由）

@MainActor
final class TourBoxController: ObservableObject {
    static let shared = TourBoxController()

    @Published private(set) var settings: TourBoxSettingsPayload
    @Published private(set) var connectionState: TourBoxConnectionState = .disconnected
    @Published private(set) var availablePorts: [TourBoxSerialPortCandidate] = []
    @Published private(set) var consoleRunningApps: [NSRunningApplication] = []
    @Published private(set) var lastSignalText: String = ""
    @Published private(set) var lastActionText: String = ""
    @Published private(set) var lastRawHexText: String = ""
    @Published private(set) var diagnosticLines: [String] = []

    var consoleRunningApp: NSRunningApplication? { consoleRunningApps.first }

    let storageURL: URL?
    let stateMachine: TourBoxInputStateMachine

    private weak var activeWindowModel: WorkspaceWindowModel?
    private let tcpBridge = TourBoxTCPBridgeTransport()
    private let usbTransport = TourBoxUSBTransport()
    private let bleTransport = TourBoxBLETransport()
    private var monitorTask: Task<Void, Never>?
    private var started = false
    private var lastRXDiagTimestamp: TimeInterval = 0

    var activeBridgePort: UInt16 {
        tcpBridge.boundPort
    }

    private static let timeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        return df
    }()

    private static let defaultStorageURL: URL = {
        #if PHOS_QA
        return QAWorkspace.root.appendingPathComponent("settings/tourbox.json")
        #else
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("Phos/tourbox.json")
        #endif
    }()

    init(storageURL: URL? = nil, loadSaved: Bool = true) {
        self.storageURL = storageURL ?? Self.defaultStorageURL
        let loadedSettings: TourBoxSettingsPayload
        if loadSaved,
           let url = self.storageURL,
           let data = try? Data(contentsOf: url),
           let payload = try? JSONDecoder().decode(TourBoxSettingsPayload.self, from: data) {
            loadedSettings = payload
        } else {
            loadedSettings = TourBoxSettingsPayload()
        }
        self.settings = loadedSettings
        let initialProfile = TourBoxProfile.profile(
            for: loadedSettings.presetKind,
            dialTargetParamID: loadedSettings.dialTargetParamID,
            customOverrides: loadedSettings.customOverrides
        )
        self.stateMachine = TourBoxInputStateMachine(profile: initialProfile)

        self.stateMachine.onAction = { [weak self] resolution in
            self?.handleResolvedAction(resolution)
        }

        tcpBridge.onClientConnected = { [weak self] port, peer in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.connectionState = .connectedBridge(port: port, peer: peer)
            }
        }
        tcpBridge.onClientDisconnected = { [weak self] port in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.stateMachine.reset()
                if self.connectionState.isBridgeActive {
                    self.connectionState = .bridgeListening(port: port)
                }
            }
        }
        tcpBridge.onEvents = { [weak self] packets in
            Task { @MainActor [weak self] in
                guard let self else { return }
                for pkt in packets {
                    self.stateMachine.handleRawEvent(pkt.event)
                }
            }
        }
        tcpBridge.onDiagnostic = { [weak self] msg in
            Task { @MainActor [weak self] in
                self?.appendDiagnostic(msg)
            }
        }

        usbTransport.onBytes = { [weak self] data in
            Task { @MainActor [weak self] in
                guard let self else { return }
                for b in data {
                    self.stateMachine.handleByte(b)
                }
            }
        }
        usbTransport.onDiagnostic = { [weak self] msg in
            Task { @MainActor [weak self] in
                self?.appendDiagnostic(msg)
            }
        }
        usbTransport.onDisconnected = { [weak self] reason in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.stateMachine.reset()
                if let reason {
                    self.appendDiagnostic(reason)
                    self.connectionState = .error(reason)
                } else {
                    self.appendDiagnostic("USB 串口已主动释放")
                    self.connectionState = .disconnected
                }
                self.refreshEnvironmentAsync()
            }
        }

        bleTransport.onStatus = { [weak self] st in
            self?.connectionState = st
        }
        bleTransport.onDiagnostic = { [weak self] msg in
            self?.appendDiagnostic(msg)
        }
        bleTransport.onPeripheralUUID = { [weak self] uuid in
            guard let self else { return }
            self.settings.lastBLEPeripheralUUID = uuid
            self.saveSettings()
        }
        bleTransport.onBytes = { [weak self] data in
            for b in data {
                self?.stateMachine.handleByte(b)
            }
        }
    }

    func bindActiveWindowModel(_ model: WorkspaceWindowModel) {
        activeWindowModel = model
    }

    func unbindWindowModel(_ model: WorkspaceWindowModel) {
        if activeWindowModel === model {
            activeWindowModel = nil
        }
    }

    func startAutoMonitoringIfEnabled() {
        #if PHOS_TESTING || PHOS_APP_TESTING || PHOS_QA
        return
        #else
        guard !started else { return }
        started = true
        refreshEnvironmentAsync()
        if settings.autoStartConsoleBridge {
            startConsoleBridge()
        } else {
            if settings.autoConnectUSB {
                autoConnectUSBIfReady(silentIfNotFound: true)
            }
            if !connectionState.isConnected && settings.autoConnectBLE && !settings.lastBLEPeripheralUUID.isEmpty {
                connectBLE()
            }
        }
        monitorTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                guard !Task.isCancelled, let self else { break }
                self.refreshEnvironmentAsync()
                if !self.connectionState.isConnected,
                   !self.connectionState.isBridgeActive,
                   case .disconnected = self.connectionState,
                   !self.settings.autoStartConsoleBridge,
                   self.settings.autoConnectUSB,
                   self.consoleRunningApps.isEmpty {
                    self.autoConnectUSBIfReady(silentIfNotFound: true)
                }
            }
        }
        #endif
    }

    private func detectConsoleRunningApps() -> [NSRunningApplication] {
        let myPID = ProcessInfo.processInfo.processIdentifier
        return NSWorkspace.shared.runningApplications.filter { app in
            if app.processIdentifier == myPID { return false }
            let name = app.localizedName ?? ""
            let bid = app.bundleIdentifier ?? ""
            let execName = app.executableURL?.lastPathComponent ?? ""
            return name.localizedCaseInsensitiveContains("tourbox")
                || bid.localizedCaseInsensitiveContains("tourbox")
                || execName.localizedCaseInsensitiveContains("tourbox")
        }
    }

    func refreshEnvironment() {
        let ports = TourBoxUSBTransport.discoverPorts()
        if ports != availablePorts {
            availablePorts = ports
        }
        let running = detectConsoleRunningApps()
        if running.map(\.processIdentifier) != consoleRunningApps.map(\.processIdentifier) {
            consoleRunningApps = running
        }
    }

    func refreshEnvironmentAsync() {
        Task.detached(priority: .utility) { [weak self] in
            let ports = TourBoxUSBTransport.discoverPorts()
            await MainActor.run { [weak self] in
                guard let self else { return }
                if ports != self.availablePorts {
                    self.availablePorts = ports
                }
                let running = self.detectConsoleRunningApps()
                if running.map(\.processIdentifier) != self.consoleRunningApps.map(\.processIdentifier) {
                    self.consoleRunningApps = running
                }
            }
        }
    }

    func startConsoleBridge(port: UInt16? = nil) {
        let targetPort = port ?? settings.consoleBridgePort
        usbTransport.disconnect()
        bleTransport.disconnect()
        stateMachine.reset()
        connectionState = .connecting("TCP \(targetPort) 控制台桥接")
        tcpBridge.start(port: targetPort) { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch result {
                case .success(let actualPort):
                    self.connectionState = .bridgeListening(port: actualPort)
                case .failure(let error):
                    self.appendDiagnostic("TCP 控制台桥接启动失败：\(error.localizedDescription)")
                    self.connectionState = .error(error.localizedDescription)
                }
            }
        }
    }

    func stopConsoleBridge() {
        tcpBridge.stop()
        stateMachine.reset()
        appendDiagnostic("已停止 Max/MSP TCP 桥接监听")
        if connectionState.isBridgeActive {
            connectionState = .disconnected
        }
    }

    func connectUSB(port: String? = nil, forceIgnoreConsole: Bool = false) {
        tcpBridge.stop()
        refreshEnvironment()
        let chosen: TourBoxSerialPortCandidate?
        if let port, !port.isEmpty {
            chosen = availablePorts.first(where: { $0.path == port })
                ?? TourBoxSerialPortCandidate(path: port, productName: "TourBox", vendorName: "", vendorID: nil, productID: nil)
        } else if !settings.preferredSerialPort.isEmpty,
                  let preferred = availablePorts.first(where: { $0.path == settings.preferredSerialPort }) {
            chosen = preferred
        } else {
            chosen = availablePorts.first(where: \.isTourBoxLikely)
        }

        guard let target = chosen else {
            appendDiagnostic("未检测到 TourBox USB 串口（发现 \(availablePorts.count) 个非 TourBox 串口）")
            connectionState = .error("未检测到 TourBox USB 串口设备（请确认数据线已插牢，或尝试蓝牙 BLE 直连）。")
            return
        }

        // 防止与 TourBox Console 5.12 并发抢读同一串口导致丢包或死锁
        if !forceIgnoreConsole, !consoleRunningApps.isEmpty {
            let appName = consoleRunningApps.first?.localizedName ?? "TourBox Console"
            let procDesc = consoleRunningApps.map { "\($0.localizedName ?? "TourBox")(\($0.processIdentifier))" }.joined(separator: ", ")
            appendDiagnostic("阻止双端抢占串口：检测到运行中 Console 进程 [\(procDesc)]")
            connectionState = .busyByConsole("检测到「\(appName)」正在运行并可能独占串口，请点击「关闭 Console 并接管」释放串口后再直连。")
            return
        }

        bleTransport.disconnect()
        connectionState = .connecting(target.productName.isEmpty ? "TourBox USB" : target.productName)
        let strength = settings.hapticStrength
        let speed = settings.hapticSpeed
        appendDiagnostic("准备直连 USB 串口：\(target.displayTitle)")

        usbTransport.connect(port: target.path, hapticStrength: strength, hapticSpeed: speed) { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch result {
                case .success:
                    self.settings.preferredSerialPort = target.path
                    self.saveSettings()
                    let label = target.productName.isEmpty ? "TourBox" : target.productName
                    self.connectionState = .connectedUSB(port: URL(fileURLWithPath: target.path).lastPathComponent, product: label)
                case .failure(let error):
                    self.appendDiagnostic("USB 直连失败：\(error.localizedDescription)")
                    if !self.consoleRunningApps.isEmpty {
                        self.connectionState = .busyByConsole(error.localizedDescription)
                    } else {
                        self.connectionState = .error(error.localizedDescription)
                    }
                }
            }
        }
    }

    func connectBLE() {
        tcpBridge.stop()
        usbTransport.disconnect()
        stateMachine.reset()
        appendDiagnostic("启动蓝牙 BLE 原生扫描/重连（上次 UUID：\(settings.lastBLEPeripheralUUID.isEmpty ? "无" : settings.lastBLEPeripheralUUID)）")
        bleTransport.connect(
            lastUUID: settings.lastBLEPeripheralUUID,
            strength: settings.hapticStrength,
            speed: settings.hapticSpeed
        )
    }

    func disconnectAll() {
        stateMachine.reset()
        tcpBridge.stop()
        usbTransport.disconnect()
        bleTransport.disconnect()
        appendDiagnostic("已主动断开 TourBox 连接")
        connectionState = .disconnected
    }

    func terminateConsoleAndConnect() {
        refreshEnvironment()
        let initialApps = consoleRunningApps
        if !initialApps.isEmpty {
            let desc = initialApps.map { "\($0.localizedName ?? "TourBox")(\($0.processIdentifier))" }.joined(separator: ", ")
            appendDiagnostic("尝试退出 TourBox Console 进程 [\(desc)] 以释放串口")
            for app in initialApps {
                _ = app.terminate()
            }
        }
        connectionState = .connecting("正在释放串口并重新接管 TourBox")
        Task { @MainActor [weak self] in
            guard let self else { return }
            for attempt in 0..<8 {
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard !Task.isCancelled else { return }
                self.refreshEnvironment()
                if self.consoleRunningApps.isEmpty { break }
                if attempt == 3 {
                    for app in self.consoleRunningApps {
                        _ = app.forceTerminate()
                    }
                }
            }
            if !self.consoleRunningApps.isEmpty {
                for app in self.consoleRunningApps {
                    _ = app.forceTerminate()
                }
                try? await Task.sleep(nanoseconds: 250_000_000)
                self.refreshEnvironment()
            }

            guard self.consoleRunningApps.isEmpty else {
                let appName = self.consoleRunningApps.first?.localizedName ?? "TourBox Console"
                self.appendDiagnostic("仍检测到进程未退出：\(self.consoleRunningApps.map { $0.processIdentifier })")
                self.connectionState = .busyByConsole("未能自动关闭「\(appName)」，请从顶部菜单栏手动退出后再点击直连。")
                return
            }

            if self.availablePorts.contains(where: \.isTourBoxLikely) || !self.settings.preferredSerialPort.isEmpty {
                self.connectUSB()
            } else {
                self.connectBLE()
            }
        }
    }

    func setPreset(_ preset: TourBoxPresetKind) {
        settings.presetKind = preset
        rebuildProfileAndResetState()
        saveSettings()
    }

    func setDialTargetParamID(_ id: String) {
        settings.dialTargetParamID = id
        settings.customOverrides.removeValue(forKey: TourBoxSlotKey.rotary(modifier: nil, wheel: .dial))
        rebuildProfileAndResetState()
        saveSettings()
    }

    func setSlotOverride(slotKey: String, value: String?) {
        if let value {
            settings.customOverrides[slotKey] = value
        } else {
            settings.customOverrides.removeValue(forKey: slotKey)
        }
        rebuildProfileAndResetState()
        saveSettings()
    }

    func clearAllOverrides() {
        settings.customOverrides.removeAll()
        rebuildProfileAndResetState()
        saveSettings()
    }

    func setHaptic(strength: TourBoxHapticStrength, speed: TourBoxHapticSpeed) {
        settings.hapticStrength = strength
        settings.hapticSpeed = speed
        saveSettings()
        if case .connectedUSB = connectionState {
            usbTransport.updateHaptics(strength: strength, speed: speed)
        } else if case .connectedBLE = connectionState {
            bleTransport.updateHaptics(strength: strength, speed: speed)
        }
    }

    func setOnlyWhenAppActive(_ enabled: Bool) {
        settings.onlyWhenAppActive = enabled
        saveSettings()
    }

    func setAutoConnectUSB(_ enabled: Bool) {
        settings.autoConnectUSB = enabled
        saveSettings()
    }

    func setAutoConnectBLE(_ enabled: Bool) {
        settings.autoConnectBLE = enabled
        saveSettings()
    }

    func setAutoStartConsoleBridge(_ enabled: Bool) {
        settings.autoStartConsoleBridge = enabled
        saveSettings()
        if enabled {
            if !connectionState.isConnected && !connectionState.isBridgeActive {
                startConsoleBridge()
            }
        } else if connectionState.isBridgeActive {
            stopConsoleBridge()
        }
    }

    func clearDiagnosticLog() {
        diagnosticLines.removeAll()
    }

    func buildDiagnosticReport() -> String {
        refreshEnvironment()
        var out: [String] = []
        out.append("Phos TourBox Diagnostic Report")
        out.append("Connection: \(connectionState.summaryText)")
        out.append("ConsoleBridge: autoStart=\(settings.autoStartConsoleBridge) targetPort=\(settings.consoleBridgePort) activePort=\(activeBridgePort)")
        out.append("Preset: \(settings.presetKind.rawValue) | DialTarget: \(settings.dialTargetParamID) | CustomOverrides: \(settings.customOverrides.count)")
        if consoleRunningApps.isEmpty {
            out.append("Console Processes: None")
        } else {
            let list = consoleRunningApps.map { "\($0.localizedName ?? "?") [\($0.bundleIdentifier ?? "?")] pid=\($0.processIdentifier)" }.joined(separator: "; ")
            out.append("Console Processes: \(list)")
        }
        if availablePorts.isEmpty {
            out.append("Serial Ports: None")
        } else {
            out.append("Serial Ports:")
            for p in availablePorts {
                let vid = p.vendorID.map { String(format: "0x%04X", $0) } ?? "-"
                let pid = p.productID.map { String(format: "0x%04X", $0) } ?? "-"
                out.append("  - \(p.path) | VID=\(vid) PID=\(pid) | product='\(p.productName)' vendor='\(p.vendorName)' match=\(p.isTourBoxLikely)")
            }
        }
        out.append("Recent Logs (\(diagnosticLines.count)):")
        for line in diagnosticLines {
            out.append("  \(line)")
        }
        return out.joined(separator: "\n")
    }

    private func appendDiagnostic(_ message: String) {
        let now = ProcessInfo.processInfo.systemUptime
        let entry = "[\(Self.timeFormatter.string(from: Date()))] \(message)"
        let isHighFreqRX = message.contains(" RX ")
        if isHighFreqRX,
           now - lastRXDiagTimestamp < 0.08,
           let last = diagnosticLines.last,
           last.contains(" RX ") {
            diagnosticLines[diagnosticLines.count - 1] = entry
            return
        }
        if isHighFreqRX {
            lastRXDiagTimestamp = now
        }
        diagnosticLines.append(entry)
        if diagnosticLines.count > 40 {
            diagnosticLines.removeFirst(diagnosticLines.count - 40)
        }
    }

    private func autoConnectUSBIfReady(silentIfNotFound: Bool) {
        guard availablePorts.contains(where: \.isTourBoxLikely) else {
            if !silentIfNotFound {
                connectionState = .error("未检测到 TourBox USB 串口设备。")
            }
            return
        }
        if !consoleRunningApps.isEmpty {
            let appName = consoleRunningApps.first?.localizedName ?? "TourBox Console"
            connectionState = .busyByConsole("检测到「\(appName)」正在后台占用设备，点击下方「关闭 Console 并接管」即可立即直连。")
            return
        }
        connectUSB()
    }

    private func rebuildProfileAndResetState() {
        stateMachine.reset()
        stateMachine.profile = TourBoxProfile.profile(
            for: settings.presetKind,
            dialTargetParamID: settings.dialTargetParamID,
            customOverrides: settings.customOverrides
        )
    }

    private func handleResolvedAction(_ resolution: TourBoxActionResolution) {
        lastSignalText = resolution.hardwareLabel
        lastRawHexText = resolution.rawHexLabel
        lastActionText = L10n.tr(TourBoxProfile.actionTitle(resolution.actionID))

        if settings.onlyWhenAppActive && !NSApp.isActive {
            return
        }
        guard let model = activeWindowModel else { return }
        if model.window?.attachedSheet != nil || model.router.presented != nil {
            return
        }
        if let responder = model.window?.firstResponder,
           responder is NSTextView || responder is NSTextField {
            model.finishEditing()
            model.window?.makeFirstResponder(nil)
        }
        _ = model.dispatchShortcutAction(resolution.actionID, tier: resolution.tier, bypassTextInputGuard: true)
    }

    private func saveSettings() {
        guard let url = storageURL else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try enc.encode(settings).write(to: url, options: .atomic)
        } catch {
            // 偏好写入失败时不打断编辑
        }
    }
}

// MARK: - TourBox 原生直连与可视功能树改键界面

private enum TourBoxChecklistCategory: String, CaseIterable, Identifiable {
    case single = "单击"
    case double = "双击"
    case combo = "组合键"
    case rotary = "拧 / 滚 / 转"
    var id: String { rawValue }
}

private enum TourBoxEditableSlotKind {
    case button(currentActionID: String?)
    case rotary(currentEncoded: String)
}

private struct TourBoxEditableSlot: Identifiable {
    let id: String // slotKey
    let category: TourBoxChecklistCategory
    let keys: String
    let kind: TourBoxEditableSlotKind
    let summaryText: String
    let isCustomized: Bool
    let isEmpty: Bool
}

struct TourBoxSettingsView: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @ObservedObject var controller: TourBoxController
    @State private var selectedCategory: TourBoxChecklistCategory? = nil
    @State private var showDiagnostics = false

    private var statusColor: Color {
        switch controller.connectionState {
        case .connectedUSB, .connectedBLE, .connectedBridge: return Color.green
        case .bridgeListening: return WorkspaceTokens.accent
        case .busyByConsole, .connecting: return Color.orange
        case .error: return Color.red
        case .disconnected: return Color.secondary
        }
    }

    private var dialTargetOptions: [(id: String, title: String)] {
        var list: [(String, String)] = [
            ("__hoveredOrActive__", "调整鼠标指向的滑块（无悬停时微调当前）"),
            ("__activeFine__", "微调当前选中参数（旧版方案）")
        ]
        let preferred = [
            "grain", "exposure", "contrast", "highlights", "shadows",
            "temperature", "tint", "texture", "clarity", "dehaze",
            "vibrance", "saturation", "vignette", "sharpen", "clutStrength", "straighten"
        ]
        for pid in preferred {
            if let spec = AdjustableParameterSpec.named(pid) {
                list.append((pid, L10n.tr(spec.label)))
            }
        }
        return list
    }

    private var editableRows: [TourBoxEditableSlot] {
        let p = controller.stateMachine.profile
        let overrides = controller.settings.customOverrides
        var rows: [TourBoxEditableSlot] = []

        // 1) 全部 14 个单击槽位
        for btn in TourBoxButton.allCases {
            let slotKey = TourBoxSlotKey.single(btn)
            let act = p.singleClicks[btn]
            let title = act.map { L10n.tr(TourBoxProfile.actionTitle($0)) } ?? L10n.tr("未设置")
            rows.append(TourBoxEditableSlot(
                id: slotKey,
                category: .single,
                keys: btn.displayName,
                kind: .button(currentActionID: act),
                summaryText: title,
                isCustomized: overrides[slotKey] != nil,
                isEmpty: act == nil
            ))
        }

        // 2) 全部 14 个双击槽位
        for btn in TourBoxButton.allCases {
            let slotKey = TourBoxSlotKey.double(btn)
            let act = p.doubleClicks[btn]
            let title = act.map { L10n.tr(TourBoxProfile.actionTitle($0)) } ?? L10n.tr("未设置")
            rows.append(TourBoxEditableSlot(
                id: slotKey,
                category: .double,
                keys: "\(btn.displayName) ×2",
                kind: .button(currentActionID: act),
                summaryText: title,
                isCustomized: overrides[slotKey] != nil,
                isEmpty: act == nil
            ))
        }

        // 3) 组合键槽位（合并两张表格默认 + 高频扩展组合 + 已自定义键）
        let baseSheet1 = TourBoxProfile.profile(for: .sheet1LR)
        let baseSheet2 = TourBoxProfile.profile(for: .sheet2C1)
        let extraPopularCombos: [(TourBoxButton, TourBoxButton)] = [
            (.side, .c1), (.side, .c2), (.top, .c1), (.top, .c2), (.tour, .c1), (.tour, .c2)
        ]
        var comboPairsByKey: [String: (TourBoxButton, TourBoxButton)] = [:]
        for key in baseSheet1.buttonCombos.keys {
            let canon = TourBoxSlotKey.canonicalComboButtons(key.first, key.second)
            comboPairsByKey[TourBoxSlotKey.combo(canon.0, canon.1)] = canon
        }
        for key in baseSheet2.buttonCombos.keys {
            let canon = TourBoxSlotKey.canonicalComboButtons(key.first, key.second)
            comboPairsByKey[TourBoxSlotKey.combo(canon.0, canon.1)] = canon
        }
        for (a, b) in extraPopularCombos {
            let canon = TourBoxSlotKey.canonicalComboButtons(a, b)
            comboPairsByKey[TourBoxSlotKey.combo(canon.0, canon.1)] = canon
        }
        for key in overrides.keys {
            if let (a, b) = TourBoxSlotKey.parseComboKey(key) {
                comboPairsByKey[TourBoxSlotKey.combo(a, b)] = (a, b)
            }
        }
        let btnOrder = Dictionary(uniqueKeysWithValues: TourBoxButton.allCases.enumerated().map { ($0.element, $0.offset) })
        let sortedCombos = comboPairsByKey.values.sorted { a, b in
            let ia = (btnOrder[a.0] ?? 99, btnOrder[a.1] ?? 99)
            let ib = (btnOrder[b.0] ?? 99, btnOrder[b.1] ?? 99)
            return ia < ib
        }
        for (b1, b2) in sortedCombos {
            let slotKey = TourBoxSlotKey.combo(b1, b2)
            let act = p.buttonCombos[TourBoxComboKey(first: b1, second: b2)]
                ?? p.buttonCombos[TourBoxComboKey(first: b2, second: b1)]
            let label = b1 == b2 ? b1.displayName : "\(b1.displayName) + \(b2.displayName)"
            let title = act.map { L10n.tr(TourBoxProfile.actionTitle($0)) } ?? L10n.tr("未设置")
            rows.append(TourBoxEditableSlot(
                id: slotKey,
                category: .combo,
                keys: label,
                kind: .button(currentActionID: act),
                summaryText: title,
                isCustomized: overrides[slotKey] != nil,
                isEmpty: act == nil
            ))
        }

        // 4) 拧 / 滚 / 转槽位（单独三轮 + 表格默认组合 + 扩展高频组合）
        var rotarySlots: [(modifier: TourBoxButton?, wheel: TourBoxWheel)] = []
        var seenRotaryKeys: Set<String> = []
        func appendRotarySlot(_ mod: TourBoxButton?, _ wheel: TourBoxWheel) {
            let k = TourBoxSlotKey.rotary(modifier: mod, wheel: wheel)
            if seenRotaryKeys.insert(k).inserted {
                rotarySlots.append((mod, wheel))
            }
        }

        for wheel in TourBoxWheel.allCases {
            appendRotarySlot(nil, wheel)
        }
        let mods: [TourBoxButton?] = TourBoxButton.allCases.map { Optional($0) }
        for wheel in TourBoxWheel.allCases {
            for mod in mods {
                let kPos = TourBoxRotaryComboKey(modifier: mod, rotary: wheel.positiveRotary)
                if p.rotaryMappings[kPos] != nil
                    || baseSheet1.rotaryMappings[kPos] != nil
                    || baseSheet2.rotaryMappings[kPos] != nil {
                    appendRotarySlot(mod, wheel)
                }
            }
        }
        for key in overrides.keys {
            if let (mod, wheel) = TourBoxSlotKey.parseRotaryKey(key) {
                appendRotarySlot(mod, wheel)
            }
        }

        for (mod, wheel) in rotarySlots {
            let slotKey = TourBoxSlotKey.rotary(modifier: mod, wheel: wheel)
            let kPos = TourBoxRotaryComboKey(modifier: mod, rotary: wheel.positiveRotary)
            let kNeg = TourBoxRotaryComboKey(modifier: mod, rotary: wheel.negativeRotary)
            let posAct = p.rotaryMappings[kPos]?.actionID
            let negAct = p.rotaryMappings[kNeg]?.actionID
            let encoded = TourBoxRotaryPairCodec.encodePair(posActionID: posAct, negActionID: negAct)
            let summary = TourBoxRotaryPairCodec.localizedSummary(encoded: encoded, posActionID: posAct, negActionID: negAct)
            let prefix = mod.map { "\($0.displayName) + " } ?? ""
            rows.append(TourBoxEditableSlot(
                id: slotKey,
                category: .rotary,
                keys: "\(prefix)\(wheel.displayName)",
                kind: .rotary(currentEncoded: encoded),
                summaryText: summary,
                isCustomized: overrides[slotKey] != nil,
                isEmpty: posAct == nil
            ))
        }

        if let selectedCategory {
            return rows.filter { $0.category == selectedCategory }
        }
        return rows
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            // 1. 硬件直连状态卡
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Circle().fill(statusColor).frame(width: 9, height: 9)
                    Text(L10n.tr(controller.connectionState.summaryText))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(WorkspaceTokens.primaryText)
                        .lineLimit(2)
                    Spacer()
                }

                HStack(spacing: 7) {
                    if controller.connectionState.isBridgeActive {
                        Button(L10n.tr("停止 50500 桥接")) { controller.stopConsoleBridge() }
                            .controlSize(.small)
                    } else if !controller.consoleRunningApps.isEmpty {
                        Button(L10n.tr("控制台桥接 (50500)")) { controller.startConsoleBridge() }
                            .controlSize(.small)
                            .buttonStyle(.borderedProminent)
                    } else {
                        Button(L10n.tr("控制台桥接 (50500)")) { controller.startConsoleBridge() }
                            .controlSize(.small)
                    }
                    Button(L10n.tr("USB 直连")) { controller.connectUSB() }
                        .controlSize(.small)
                    Button(L10n.tr("蓝牙直连")) { controller.connectBLE() }
                        .controlSize(.small)
                    if controller.connectionState.isConnected {
                        Button(L10n.tr("断开释放")) { controller.disconnectAll() }
                            .controlSize(.small)
                    }
                    if !controller.consoleRunningApps.isEmpty && !controller.connectionState.isConnected && !controller.connectionState.isBridgeActive {
                        Button(L10n.tr("关闭 Console 并接管")) {
                            controller.terminateConsoleAndConnect()
                        }
                        .controlSize(.small)
                    }
                    Spacer()
                    if !controller.availablePorts.isEmpty {
                        Menu(L10n.tr("指定串口")) {
                            ForEach(controller.availablePorts) { port in
                                Button(port.displayTitle) { controller.connectUSB(port: port.path) }
                            }
                        }
                        .controlSize(.small)
                    } else {
                        Button(L10n.tr("刷新设备")) { controller.refreshEnvironmentAsync() }
                            .controlSize(.small)
                    }
                }

                if controller.connectionState.isBridgeActive || !controller.consoleRunningApps.isEmpty {
                    Text(L10n.tr("官方推荐方式：在 TourBox 控制台新建「Max/MSP」官方预设并关闭自动切换，即可免退控制台通过 TCP 50500 连通 Phos。"))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .padding(9)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))

            // 2. 实时硬件信号监视器
            HStack(spacing: 8) {
                Image(systemName: controller.lastSignalText.isEmpty ? "dial.medium" : "checkmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(controller.lastSignalText.isEmpty ? Color.secondary : WorkspaceTokens.accent)
                if controller.lastSignalText.isEmpty {
                    Text(L10n.tr("TourBox 硬件监视器：已连接后直接按下按键或拧动旋钮，这里会立刻显示原始指令与对应功能"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text("\(controller.lastSignalText) (\(controller.lastRawHexText)) → \(controller.lastActionText)")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(WorkspaceTokens.primaryText)
                        .lineLimit(1)
                }
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))

            // 3. 表格方案、转盘指定参数与震动设置
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.tr("表格预设布局"))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                    Picker("", selection: Binding(
                        get: { controller.settings.presetKind },
                        set: { controller.setPreset($0) }
                    )) {
                        ForEach(TourBoxPresetKind.allCases) { kind in
                            Text(L10n.tr(kind.title)).tag(kind)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.tr("「转」指定参数（大转盘）"))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                    Picker("", selection: Binding(
                        get: { controller.settings.dialTargetParamID },
                        set: { controller.setDialTargetParamID($0) }
                    )) {
                        ForEach(dialTargetOptions, id: \.id) { opt in
                            Text(L10n.tr(opt.title)).tag(opt.id)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                }
            }

            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Text(L10n.tr("Elite 震动")).font(.system(size: 10.5)).foregroundStyle(.secondary)
                    Picker("", selection: Binding(
                        get: { controller.settings.hapticStrength },
                        set: { controller.setHaptic(strength: $0, speed: controller.settings.hapticSpeed) }
                    )) {
                        ForEach(TourBoxHapticStrength.allCases) { st in
                            Text(L10n.tr(st.title)).tag(st)
                        }
                    }
                    .labelsHidden().controlSize(.mini).frame(width: 112)

                    Picker("", selection: Binding(
                        get: { controller.settings.hapticSpeed },
                        set: { controller.setHaptic(strength: controller.settings.hapticStrength, speed: $0) }
                    )) {
                        ForEach(TourBoxHapticSpeed.allCases) { sp in
                            Text(L10n.tr(sp.title)).tag(sp)
                        }
                    }
                    .labelsHidden().controlSize(.mini).frame(width: 118)
                }

                Spacer()

                Toggle(L10n.tr("仅 Phos 前台响应"), isOn: Binding(
                    get: { controller.settings.onlyWhenAppActive },
                    set: { controller.setOnlyWhenAppActive($0) }
                ))
                .toggleStyle(.checkbox).font(.system(size: 10.5))

                Toggle(L10n.tr("自动 50500 桥接"), isOn: Binding(
                    get: { controller.settings.autoStartConsoleBridge },
                    set: { controller.setAutoStartConsoleBridge($0) }
                ))
                .toggleStyle(.checkbox).font(.system(size: 10.5))

                Toggle(L10n.tr("自动蓝牙直连"), isOn: Binding(
                    get: { controller.settings.autoConnectBLE },
                    set: { controller.setAutoConnectBLE($0) }
                ))
                .toggleStyle(.checkbox).font(.system(size: 10.5))
            }

            // 4. 逐键功能树自定义映射表
            HStack(spacing: 8) {
                Text(L10n.tr("逐键功能映射（点击右侧即可改键）"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(WorkspaceTokens.accent)
                if !controller.settings.customOverrides.isEmpty {
                    Button {
                        controller.clearAllOverrides()
                    } label: {
                        Text(L10n.tr("恢复表格默认") + " (\(controller.settings.customOverrides.count))")
                            .font(.system(size: 10))
                    }
                    .controlSize(.mini)
                }
                Spacer()
                Picker("", selection: $selectedCategory) {
                    Text(L10n.tr("全部")).tag(TourBoxChecklistCategory?.none)
                    ForEach(TourBoxChecklistCategory.allCases) { cat in
                        Text(L10n.tr(cat.rawValue)).tag(TourBoxChecklistCategory?.some(cat))
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.mini)
                .frame(width: 275)
            }

            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 5) {
                    ForEach(editableRows) { row in
                        TourBoxEditableRowView(row: row, controller: controller)
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(height: showDiagnostics ? 168 : 210)

            // 5. 折叠式硬件连接诊断日志
            TourBoxDiagnosticsSection(controller: controller, isExpanded: $showDiagnostics)

            Text(L10n.tr("提示：Phos 同时支持「TourBox 控制台 Max/MSP (TCP 50500) 桥接（免退控制台、兼容全型号）」与「USB/蓝牙硬件直连」；上方修改的按键功能在两种模式下共用生效。"))
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { controller.refreshEnvironmentAsync() }
    }
}

private struct TourBoxEditableRowView: View {
    let row: TourBoxEditableSlot
    @ObservedObject var controller: TourBoxController

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 4) {
                if row.isCustomized {
                    Circle()
                        .fill(WorkspaceTokens.accent)
                        .frame(width: 5, height: 5)
                }
                Text(row.keys)
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))

            Spacer(minLength: 4)

            Menu {
                switch row.kind {
                case .button(let currentActionID):
                    TourBoxButtonActionMenu(
                        currentActionID: currentActionID,
                        isCustomized: row.isCustomized,
                        onRestoreDefault: { controller.setSlotOverride(slotKey: row.id, value: nil) },
                        onSelect: { val in controller.setSlotOverride(slotKey: row.id, value: val) }
                    )
                case .rotary(let currentEncoded):
                    TourBoxRotaryPairMenu(
                        currentEncoded: currentEncoded,
                        isCustomized: row.isCustomized,
                        onRestoreDefault: { controller.setSlotOverride(slotKey: row.id, value: nil) },
                        onSelect: { val in controller.setSlotOverride(slotKey: row.id, value: val) }
                    )
                }
            } label: {
                HStack(spacing: 4) {
                    Text(row.summaryText)
                        .font(.system(size: 10.5, weight: row.isCustomized ? .medium : .regular))
                        .foregroundStyle(row.isEmpty ? Color.secondary : WorkspaceTokens.primaryText)
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 8))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    Color.primary.opacity(row.isCustomized ? 0.085 : 0.045),
                    in: RoundedRectangle(cornerRadius: 5)
                )
            }
            .menuStyle(.borderlessButton)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3.5)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 6))
        .help(row.isCustomized ? L10n.tr("此按键已自定义，点开菜单可恢复表格默认") : L10n.tr("点击右侧即可改为任意参数、蒙版或预设动作"))
    }
}

private struct TourBoxButtonActionMenu: View {
    let currentActionID: String?
    let isCustomized: Bool
    let onRestoreDefault: () -> Void
    let onSelect: (String) -> Void

    private static let basicFocusIDs = ["exposure", "contrast", "temperature", "tint", "highlights", "shadows", "whites", "blacks"]
    private static let toneColorFocusIDs = [
        "parametricHighlights", "parametricLights", "parametricShadows", "parametricDarks",
        "texture", "clarity", "dehaze", "vibrance", "saturation"
    ]
    private static let detailGeomFocusIDs = [
        "sharpen", "sharpenRadius", "sharpenDetail", "denoise", "denoiseColor",
        "grain", "grainSize", "grainRoughness", "vignette", "halation",
        "clutStrength", "straighten", "perspectiveV", "perspectiveH"
    ]

    var body: some View {
        if isCustomized {
            Button(L10n.tr("恢复此键默认")) { onRestoreDefault() }
        }
        Button(L10n.tr("未设置（禁用）")) { onSelect("") }
        Divider()

        Menu(L10n.tr("选中参数焦点（配合拧）")) {
            actionButton("cursor.prevParam")
            actionButton("cursor.nextParam")
            actionButton("activeParam.reset")
            Divider()
            Menu(L10n.tr("基本与影调")) {
                ForEach(Self.basicFocusIDs, id: \.self) { pid in
                    paramFocusButton(pid)
                }
            }
            Menu(L10n.tr("曲线、质感与色彩")) {
                ForEach(Self.toneColorFocusIDs, id: \.self) { pid in
                    paramFocusButton(pid)
                }
            }
            Menu(L10n.tr("细节、效果与几何")) {
                ForEach(Self.detailGeomFocusIDs, id: \.self) { pid in
                    paramFocusButton(pid)
                }
            }
        }

        Menu(L10n.tr("蒙版与 AI 工具")) {
            actionButton("mask.selectSubject")
            actionButton("mask.selectSky")
            actionButton("mask.addLinearGradient")
            actionButton("mask.addRadialGradient")
            actionButton("mask.addBrush")
            actionButton("mask.toggleInvert")
            actionButton("mask.toggleOverlay")
            Divider()
            actionButton("workflow.autoTone")
            actionButton("workflow.autoWhiteBalance")
        }

        Menu(L10n.tr("HSL 与画笔")) {
            actionButton("hsl.prevBand")
            actionButton("hsl.nextBand")
            actionButton("hsl.cycleChannel")
            Divider()
            actionButton("brush.sizeInc")
            actionButton("brush.sizeDec")
            actionButton("brush.featherInc")
            actionButton("brush.featherDec")
        }

        Menu(L10n.tr("裁切、视图与工作流")) {
            actionButton("workflow.undo")
            actionButton("workflow.redo")
            actionButton("workflow.beforeOriginal")
            actionButton("workflow.copyAdjustments")
            actionButton("workflow.pasteAdjustments")
            Divider()
            actionButton("workflow.cropToggle")
            actionButton("workflow.cropFlipAspect")
            actionButton("workflow.cropReset")
            actionButton("workflow.rotateLeft90")
            actionButton("workflow.rotateRight90")
            Divider()
            actionButton("workflow.whiteBalancePicker")
            actionButton("workflow.retouchTool")
            actionButton("workflow.pixel100")
            actionButton("workflow.toggleSidebars")
            actionButton("workflow.toggleFullscreen")
            actionButton("workflow.exportDialog")
            actionButton("workflow.exportLastSettings")
            actionButton("workflow.resetAllParams")
        }

        Menu(L10n.tr("预设、标星与色标")) {
            actionButton("workflow.prevPhoto")
            actionButton("workflow.nextPhoto")
            actionButton("workflow.pick")
            actionButton("workflow.ratingInc")
            actionButton("workflow.ratingDec")
            Divider()
            actionButton("workflow.preset1")
            actionButton("workflow.preset2")
            actionButton("workflow.preset3")
            actionButton("workflow.preset4")
            Divider()
            actionButton("workflow.colorLabelRed")
            actionButton("workflow.colorLabelYellow")
            actionButton("workflow.colorLabelGreen")
            actionButton("workflow.colorLabelBlue")
        }
    }

    @ViewBuilder
    private func paramFocusButton(_ paramID: String) -> some View {
        let actID = ShortcutActionCatalog.paramFocusID(paramID)
        let title = AdjustableParameterSpec.named(paramID).map { L10n.tr($0.label) } ?? paramID
        menuItem(title: title, value: actID)
    }

    @ViewBuilder
    private func actionButton(_ actID: String) -> some View {
        menuItem(title: L10n.tr(TourBoxProfile.actionTitle(actID)), value: actID)
    }

    @ViewBuilder
    private func menuItem(title: String, value: String) -> some View {
        Button {
            onSelect(value)
        } label: {
            if currentActionID == value {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }
}

private struct TourBoxRotaryPairMenu: View {
    let currentEncoded: String
    let isCustomized: Bool
    let onRestoreDefault: () -> Void
    let onSelect: (String) -> Void

    private static let basicIDs = ["exposure", "contrast", "temperature", "tint", "highlights", "shadows", "whites", "blacks"]
    private static let curveIDs = ["parametricHighlights", "parametricLights", "parametricDarks", "parametricShadows"]
    private static let presenceColorIDs = ["texture", "clarity", "dehaze", "vibrance", "saturation", "clutStrength"]
    private static let detailGeomIDs = [
        "sharpen", "sharpenRadius", "sharpenDetail", "denoise", "denoiseColor",
        "grain", "grainSize", "grainRoughness", "vignette", "halation",
        "straighten", "perspectiveV", "perspectiveH"
    ]

    var body: some View {
        if isCustomized {
            Button(L10n.tr("恢复此键默认")) { onRestoreDefault() }
        }
        Button(L10n.tr("未设置（禁用）")) { onSelect("") }
        Divider()

        Menu(L10n.tr("通用智能调节")) {
            pairButton("activeParam", title: "调整所选参数")
            pairButton("hoveredParam", title: "调整鼠标指向的滑块")
            pairButton("activeParamFine", title: "微调当前选中参数")
        }

        Menu(L10n.tr("基本与影调")) {
            ForEach(Self.basicIDs, id: \.self) { pid in
                paramPairButton(pid)
            }
        }

        Menu(L10n.tr("参数色调曲线四区")) {
            ForEach(Self.curveIDs, id: \.self) { pid in
                paramPairButton(pid)
            }
        }

        Menu(L10n.tr("质感、色彩与 HSL")) {
            ForEach(Self.presenceColorIDs, id: \.self) { pid in
                paramPairButton(pid)
            }
            Divider()
            pairButton("hslActive", title: "调整 HSL 当前通道")
            pairButton("hslBand", title: "切换 HSL 色相")
        }

        Menu(L10n.tr("细节、效果与几何")) {
            ForEach(Self.detailGeomIDs, id: \.self) { pid in
                paramPairButton(pid)
            }
        }

        Menu(L10n.tr("画笔与选片工作流")) {
            pairButton("brushSize", title: "画笔 / 修补大小")
            pairButton("brushFeather", title: "画笔 / 修补软边")
            pairButton("photos", title: "切换上一张 / 下一张照片")
            pairButton("rating", title: "增减星级 (±1)")
            Divider()
            pairButton("action:workflow.exportLastSettings", title: "按上次设置快速导出")
            pairButton("action:workflow.exportDialog", title: "打开导出面板")
        }
    }

    @ViewBuilder
    private func paramPairButton(_ paramID: String) -> some View {
        let title = AdjustableParameterSpec.named(paramID).map { L10n.tr($0.label) } ?? paramID
        pairButton("param:\(paramID)", title: title, prelocalized: true)
    }

    @ViewBuilder
    private func pairButton(_ encoded: String, title: String, prelocalized: Bool = false) -> some View {
        let label = prelocalized ? title : L10n.tr(title)
        Button {
            onSelect(encoded)
        } label: {
            if currentEncoded == encoded {
                Label(label, systemImage: "checkmark")
            } else {
                Text(label)
            }
        }
    }
}

private struct TourBoxDiagnosticsSection: View {
    @ObservedObject var controller: TourBoxController
    @Binding var isExpanded: Bool
    @State private var copiedBanner = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Text("\(L10n.tr("串口")): \(controller.availablePorts.count) · Console: \(controller.consoleRunningApps.count)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(copiedBanner ? L10n.tr("已复制诊断信息") : L10n.tr("复制诊断信息")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(controller.buildDiagnosticReport(), forType: .string)
                        copiedBanner = true
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 1_500_000_000)
                            copiedBanner = false
                        }
                    }
                    .controlSize(.mini)
                    Button(L10n.tr("清空日志")) { controller.clearDiagnosticLog() }
                        .controlSize(.mini)
                }

                if !controller.availablePorts.isEmpty {
                    ForEach(controller.availablePorts) { port in
                        Text("\(port.isTourBoxLikely ? "★ " : "• ")\(port.displayTitle)")
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(port.isTourBoxLikely ? WorkspaceTokens.accent : .secondary)
                            .lineLimit(1)
                    }
                }

                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        if controller.diagnosticLines.isEmpty {
                            Text(L10n.tr("暂无硬件诊断记录（连接 TourBox 或按任意按键后将自动采集原始信号）"))
                                .font(.system(size: 9.5))
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(Array(controller.diagnosticLines.suffix(12).enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(.system(size: 9.5, design: .monospaced))
                                    .foregroundStyle(WorkspaceTokens.primaryText)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
                .frame(height: 68)
                .padding(6)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
            }
            .padding(.top, 4)
        } label: {
            Text(L10n.tr("硬件连接诊断日志（串口 VID/PID 与原始字节）"))
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
        }
    }
}
