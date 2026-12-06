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

    static func decodeByte(_ byte: UInt8) -> TourBoxRawEvent? {
        byteDecodeTable[byte]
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
    let singleClicks: [TourBoxButton: String]
    let doubleClicks: [TourBoxButton: String]
    let buttonCombos: [TourBoxComboKey: String]
    let rotaryMappings: [TourBoxRotaryComboKey: (actionID: String, tier: ParameterStepTier)]

    static func actionTitle(_ actionID: String) -> String {
        if actionID == "activeParam.fineInc" { return "当前参数微调 +" }
        if actionID == "activeParam.fineDec" { return "当前参数微调 -" }
        return ShortcutActionCatalog.byID[actionID]?.localizedTitle ?? actionID
    }

    static func profile(
        for kind: TourBoxPresetKind,
        dialTargetParamID: String = "__activeFine__"
    ) -> TourBoxProfile {
        let dialInc: String
        let dialDec: String
        if dialTargetParamID == "__activeFine__" {
            dialInc = "activeParam.fineInc"
            dialDec = "activeParam.fineDec"
        } else if AdjustableParameterSpec.named(dialTargetParamID) != nil {
            dialInc = ShortcutActionCatalog.paramIncID(dialTargetParamID)
            dialDec = ShortcutActionCatalog.paramDecID(dialTargetParamID)
        } else {
            dialInc = "activeParam.fineInc"
            dialDec = "activeParam.fineDec"
        }

        switch kind {
        case .sheet1LR:
            return TourBoxProfile(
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
                    TourBoxRotaryComboKey(modifier: nil, rotary: .dialCW): (dialInc, .fine),
                    TourBoxRotaryComboKey(modifier: nil, rotary: .dialCCW): (dialDec, .fine),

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

                    // 按住转按 + 转（显式大转盘按压微调对比度/导出替代）
                    TourBoxRotaryComboKey(modifier: .dialClick, rotary: .dialCW): (dialInc, .fine),
                    TourBoxRotaryComboKey(modifier: .dialClick, rotary: .dialCCW): (dialDec, .fine)
                ]
            )

        case .sheet2C1:
            let sheet2DialInc = (dialTargetParamID == "__activeFine__")
                ? ShortcutActionCatalog.paramIncID("grain")
                : dialInc
            let sheet2DialDec = (dialTargetParamID == "__activeFine__")
                ? ShortcutActionCatalog.paramDecID("grain")
                : dialDec
            return TourBoxProfile(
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
                    TourBoxRotaryComboKey(modifier: nil, rotary: .dialCW): (sheet2DialInc, .standard),
                    TourBoxRotaryComboKey(modifier: nil, rotary: .dialCCW): (sheet2DialDec, .standard),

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
    var version: Int = 1
    var presetKind: TourBoxPresetKind = .sheet1LR
    var dialTargetParamID: String = "__activeFine__"
    var hapticStrength: TourBoxHapticStrength = .weak
    var hapticSpeed: TourBoxHapticSpeed = .fast
    var onlyWhenAppActive: Bool = true
    var autoConnectUSB: Bool = true
    var autoConnectBLE: Bool = false
    var preferredSerialPort: String = ""
    var lastBLEPeripheralUUID: String = ""
}

enum TourBoxConnectionState: Equatable {
    case disconnected
    case connecting(String)
    case connectedUSB(port: String, product: String)
    case connectedBLE(name: String)
    case busyByConsole(String)
    case error(String)

    var isConnected: Bool {
        switch self {
        case .connectedUSB, .connectedBLE: return true
        default: return false
        }
    }

    var summaryText: String {
        switch self {
        case .disconnected: return "未连接硬件（插上 USB 线或点击蓝牙直连即可）"
        case .connecting(let detail): return "正在连接 \(detail)…"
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

            _ = ioctl(openFD, TourBoxTTYConstants.tiocExcl)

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

            // 发送解锁包
            guard self.writeAllLocked(TourBoxHardware.unlockPacket, to: openFD) else {
                self.closeLocked(notify: false, reason: nil)
                completion(.failure(NSError(domain: "TourBoxUSB", code: -2, userInfo: [NSLocalizedDescriptionKey: "向 TourBox 发送解锁包失败"])))
                return
            }

            // 等待设备回应并排空缓冲
            Thread.sleep(forTimeInterval: 0.24)
            guard self.fd == openFD else { return }
            self.drainInputLocked(from: openFD)

            // 下发 94 字节配置/震动参数
            let configPacket = TourBoxHardware.buildConfigPacket(strength: hapticStrength, speed: hapticSpeed)
            _ = self.writeAllLocked(configPacket, to: openFD)
            Thread.sleep(forTimeInterval: 0.10)
            guard self.fd == openFD else { return }
            self.drainInputLocked(from: openFD)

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
                    if self.acceptInput && !TourBoxProtocolFilter.isDeviceResponseFrame(chunk) {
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

    private func drainInputLocked(from targetFD: Int32) {
        var tmp = [UInt8](repeating: 0, count: 256)
        while Darwin.read(targetFD, &tmp, tmp.count) > 0 {}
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
            peripheral.setNotifyValue(true, for: notifyCh)
            self.runBLEHandshake(peripheral: peripheral, writeChar: writeCh)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, characteristic.uuid == Self.notifyUUID, let data = characteristic.value else { return }
        Task { @MainActor [weak self] in
            guard let self, self.acceptInput else { return }
            if !TourBoxProtocolFilter.isDeviceResponseFrame(data) {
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
            self.onStatus?(.connectedBLE(name: peripheral.name ?? "TourBox"))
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
    @Published private(set) var consoleRunningApp: NSRunningApplication? = nil
    @Published private(set) var lastSignalText: String = ""
    @Published private(set) var lastActionText: String = ""
    @Published private(set) var lastRawHexText: String = ""

    let storageURL: URL?
    let stateMachine: TourBoxInputStateMachine

    private weak var activeWindowModel: WorkspaceWindowModel?
    private let usbTransport = TourBoxUSBTransport()
    private let bleTransport = TourBoxBLETransport()
    private var monitorTask: Task<Void, Never>?
    private var started = false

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
            dialTargetParamID: loadedSettings.dialTargetParamID
        )
        self.stateMachine = TourBoxInputStateMachine(profile: initialProfile)

        self.stateMachine.onAction = { [weak self] resolution in
            self?.handleResolvedAction(resolution)
        }

        usbTransport.onBytes = { [weak self] data in
            Task { @MainActor [weak self] in
                guard let self else { return }
                for b in data {
                    self.stateMachine.handleByte(b)
                }
            }
        }
        usbTransport.onDisconnected = { [weak self] reason in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.stateMachine.reset()
                if let reason {
                    self.connectionState = .error(reason)
                } else {
                    self.connectionState = .disconnected
                }
                self.refreshEnvironment()
            }
        }

        bleTransport.onStatus = { [weak self] st in
            self?.connectionState = st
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
        refreshEnvironment()
        if settings.autoConnectUSB {
            autoConnectUSBIfReady(silentIfNotFound: true)
        }
        if !connectionState.isConnected && settings.autoConnectBLE && !settings.lastBLEPeripheralUUID.isEmpty {
            connectBLE()
        }
        monitorTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                guard !Task.isCancelled, let self else { break }
                self.refreshEnvironment()
                if !self.connectionState.isConnected,
                   case .disconnected = self.connectionState,
                   self.settings.autoConnectUSB,
                   self.consoleRunningApp == nil {
                    self.autoConnectUSBIfReady(silentIfNotFound: true)
                }
            }
        }
        #endif
    }

    func refreshEnvironment() {
        availablePorts = TourBoxUSBTransport.discoverPorts()
        consoleRunningApp = NSWorkspace.shared.runningApplications.first { app in
            if app.processIdentifier == ProcessInfo.processInfo.processIdentifier { return false }
            let name = app.localizedName ?? ""
            let bid = app.bundleIdentifier ?? ""
            return name.localizedCaseInsensitiveContains("tourbox") || bid.localizedCaseInsensitiveContains("tourbox")
        }
    }

    func connectUSB(port: String? = nil) {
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
            connectionState = .error("未检测到 TourBox USB 串口设备（请确认数据线已插牢，或尝试蓝牙 BLE 直连）。")
            return
        }

        if let console = consoleRunningApp, !connectionState.isConnected {
            let appName = console.localizedName ?? "TourBox Console"
            connectionState = .busyByConsole("检测到「\(appName)」正在运行并可能独占串口，请点右侧按钮一键退出并直连。")
            // 仍尝试一次，部分用户虽开了 Console 但未接串口；若 EBUSY 则显示清晰提示
        }

        bleTransport.disconnect()
        connectionState = .connecting(target.productName.isEmpty ? "TourBox USB" : target.productName)
        let strength = settings.hapticStrength
        let speed = settings.hapticSpeed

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
                    if self.consoleRunningApp != nil {
                        self.connectionState = .busyByConsole(error.localizedDescription)
                    } else {
                        self.connectionState = .error(error.localizedDescription)
                    }
                }
            }
        }
    }

    func connectBLE() {
        usbTransport.disconnect()
        stateMachine.reset()
        bleTransport.connect(
            lastUUID: settings.lastBLEPeripheralUUID,
            strength: settings.hapticStrength,
            speed: settings.hapticSpeed
        )
    }

    func disconnectAll() {
        stateMachine.reset()
        usbTransport.disconnect()
        bleTransport.disconnect()
        connectionState = .disconnected
    }

    func terminateConsoleAndConnect() {
        refreshEnvironment()
        if let app = consoleRunningApp {
            if !app.terminate() {
                _ = app.forceTerminate()
            }
        }
        connectionState = .connecting("正在释放串口并重新接管 TourBox")
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 750_000_000)
            guard let self else { return }
            self.refreshEnvironment()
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

    private func autoConnectUSBIfReady(silentIfNotFound: Bool) {
        guard availablePorts.contains(where: \.isTourBoxLikely) else {
            if !silentIfNotFound {
                connectionState = .error("未检测到 TourBox USB 串口设备。")
            }
            return
        }
        if consoleRunningApp != nil {
            let appName = consoleRunningApp?.localizedName ?? "TourBox Console"
            connectionState = .busyByConsole("检测到「\(appName)」正在后台占用设备，点击下方「关闭 Console 并接管」即可立即直连。")
            return
        }
        connectUSB()
    }

    private func rebuildProfileAndResetState() {
        stateMachine.reset()
        stateMachine.profile = TourBoxProfile.profile(
            for: settings.presetKind,
            dialTargetParamID: settings.dialTargetParamID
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

// MARK: - TourBox 原生直连与表格 1:1 映射设置界面

private enum TourBoxChecklistCategory: String, CaseIterable, Identifiable {
    case single = "单击"
    case double = "双击"
    case combo = "组合键"
    case rotary = "拧 / 滚 / 转"
    var id: String { rawValue }
}

private struct TourBoxChecklistRow: Identifiable {
    let id = UUID()
    let category: TourBoxChecklistCategory
    let keys: String
    let actionTitle: String
}

struct TourBoxSettingsView: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @ObservedObject var controller: TourBoxController
    @State private var selectedCategory: TourBoxChecklistCategory? = nil

    private var statusColor: Color {
        switch controller.connectionState {
        case .connectedUSB, .connectedBLE: return Color.green
        case .busyByConsole, .connecting: return Color.orange
        case .error: return Color.red
        case .disconnected: return Color.secondary
        }
    }

    private var dialTargetOptions: [(id: String, title: String)] {
        var list: [(String, String)] = [("__activeFine__", "微调当前选中参数（表格方案 1）")]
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

    private var checklistRows: [TourBoxChecklistRow] {
        let p = controller.stateMachine.profile
        var rows: [TourBoxChecklistRow] = []

        for btn in TourBoxButton.allCases {
            if let act = p.singleClicks[btn] {
                rows.append(TourBoxChecklistRow(category: .single, keys: btn.displayName, actionTitle: L10n.tr(TourBoxProfile.actionTitle(act))))
            }
        }
        for btn in TourBoxButton.allCases {
            if let act = p.doubleClicks[btn] {
                rows.append(TourBoxChecklistRow(category: .double, keys: "\(btn.displayName) ×2", actionTitle: L10n.tr(TourBoxProfile.actionTitle(act))))
            }
        }
        for (combo, act) in p.buttonCombos.sorted(by: { "\($0.key.first.rawValue)-\($0.key.second.rawValue)" < "\($1.key.first.rawValue)-\($1.key.second.rawValue)" }) {
            let label = combo.first == combo.second ? combo.first.displayName : "\(combo.first.displayName) + \(combo.second.displayName)"
            rows.append(TourBoxChecklistRow(category: .combo, keys: label, actionTitle: L10n.tr(TourBoxProfile.actionTitle(act))))
        }

        // 将正反旋钮配对展示更紧凑清晰
        let pairs: [(TourBoxRotary, TourBoxRotary)] = [(.knobCW, .knobCCW), (.scrollUp, .scrollDown), (.dialCW, .dialCCW)]
        let mods: [TourBoxButton?] = [nil] + TourBoxButton.allCases.map { Optional($0) }
        for (pos, neg) in pairs {
            for mod in mods {
                let kPos = TourBoxRotaryComboKey(modifier: mod, rotary: pos)
                let kNeg = TourBoxRotaryComboKey(modifier: mod, rotary: neg)
                if let hitPos = p.rotaryMappings[kPos] {
                    let prefix = mod.map { "\($0.displayName) + " } ?? ""
                    let posName = TourBoxProfile.actionTitle(hitPos.actionID)
                    let negName = p.rotaryMappings[kNeg].map { TourBoxProfile.actionTitle($0.actionID) }
                    let summary: String
                    if let negName, negName != posName {
                        summary = "\(L10n.tr(posName)) / \(L10n.tr(negName))"
                    } else {
                        summary = L10n.tr(posName)
                    }
                    rows.append(TourBoxChecklistRow(category: .rotary, keys: "\(prefix)\(pos.baseWheelName)", actionTitle: summary))
                }
            }
        }

        if let selectedCategory {
            return rows.filter { $0.category == selectedCategory }
        }
        return rows
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // 1. 硬件直连状态卡
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Circle().fill(statusColor).frame(width: 9, height: 9)
                    Text(L10n.tr(controller.connectionState.summaryText))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(WorkspaceTokens.primaryText)
                        .lineLimit(2)
                    Spacer()
                }

                HStack(spacing: 8) {
                    Button(L10n.tr("USB 自动连接")) { controller.connectUSB() }
                        .controlSize(.small)
                    Button(L10n.tr("蓝牙 BLE 连接")) { controller.connectBLE() }
                        .controlSize(.small)
                    if controller.connectionState.isConnected {
                        Button(L10n.tr("断开释放")) { controller.disconnectAll() }
                            .controlSize(.small)
                    }
                    if controller.consoleRunningApp != nil && !controller.connectionState.isConnected {
                        Button(L10n.tr("关闭 Console 并接管")) {
                            controller.terminateConsoleAndConnect()
                        }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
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
                        Button(L10n.tr("刷新设备")) { controller.refreshEnvironment() }
                            .controlSize(.small)
                    }
                }
            }
            .padding(10)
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

                Toggle(L10n.tr("开机自动蓝牙直连"), isOn: Binding(
                    get: { controller.settings.autoConnectBLE },
                    set: { controller.setAutoConnectBLE($0) }
                ))
                .toggleStyle(.checkbox).font(.system(size: 10.5))
            }

            // 4. 当前表格完整键位速查（4 列紧凑展示）
            HStack {
                Text(L10n.tr("当前方案键位对照（严格对应表格）"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(WorkspaceTokens.accent)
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
                .frame(width: 280)
            }

            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 5) {
                    ForEach(checklistRows) { row in
                        HStack(spacing: 8) {
                            Text(row.keys)
                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                            Text(row.actionTitle)
                                .font(.system(size: 10.5))
                                .foregroundStyle(WorkspaceTokens.primaryText)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 6))
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(height: 230)

            Text(L10n.tr("提示：此模式由 Phos 原生直连 TourBox 硬件，无需在 TourBox Console 配置快捷键，也不受辅助功能权限或中文输入法拦截影响。"))
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { controller.refreshEnvironment() }
    }
}
