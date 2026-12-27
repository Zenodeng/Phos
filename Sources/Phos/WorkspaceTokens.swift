import AppKit
import SwiftUI

/// Shared visual vocabulary. The S1 lab uses these first; production migration is staged.
enum WorkspaceTokens {
    enum Space { static let xs: CGFloat = 4; static let sm: CGFloat = 8; static let md: CGFloat = 12; static let lg: CGFloat = 16; static let xl: CGFloat = 24 }
    enum TypeSize {
        static let micro: CGFloat = 10.5
        static let metadata: CGFloat = 11
        static let parameter: CGFloat = 12
        static let group: CGFloat = 13
        static let panel: CGFloat = 15
        static let dialog: CGFloat = 20
    }
    static let symbolBox: CGFloat = 24
    static let readout = CGSize(width:64,height:24)
    /// 统一同心圆角体系：外面板 16 -> 子卡片 10 -> 控件 6。
    static let panelRadius: CGFloat = 16
    static let cardRadius: CGFloat = 10
    static let controlRadius: CGFloat = 6
    /// 品牌强调色（深浅自适应，实时跟随用户主题设置，通过 NSColor.rfGold 解耦）。
    static var gold: Color { Color(nsColor: .rfGold) }
    /// 填充强调色（用于轨道填充、微光、蒙版手柄等非小字前景）。
    static var goldFill: Color { Color(nsColor: .rfGoldFill) }
    /// 液态玻璃着色基底（用于 `.tint(...)` 与高亮胶囊背景）。
    static var glassTint: Color { Color(nsColor: .rfGlassTint) }
    static var accent: Color { gold }
    static let primaryText = Color(nsColor: .rfDynamic(light:NSColor(white:0.10,alpha:1),dark:NSColor(white:0.96,alpha:1)))
    static let secondaryText = Color(nsColor: .rfDynamic(light:NSColor(white:0.23,alpha:1),dark:NSColor(white:0.79,alpha:1)))
    static let error = Color(nsColor: .rfDynamic(light:NSColor(red:0.72,green:0.09,blue:0.13,alpha:1),dark:NSColor(red:1,green:0.60,blue:0.62,alpha:1)))
    static let warning = Color(nsColor: .rfDynamic(light:NSColor(red:0.706,green:0.325,blue:0.035,alpha:1),dark:NSColor(red:0.941,green:0.659,blue:0.329,alpha:1)))
    static let success = Color(nsColor: .rfDynamic(light:NSColor(red:0.12,green:0.43,blue:0.26,alpha:1),dark:NSColor(red:0.45,green:0.83,blue:0.58,alpha:1)))
    /// 评分星标暖琥珀金，避免系统亮黄在浅色面板上对比度过低（1.38:1）。
    static let rating = Color(nsColor: .rfDynamic(light:NSColor(red:0.651,green:0.459,blue:0.106,alpha:1),dark:NSColor(red:0.886,green:0.745,blue:0.435,alpha:1)))
    /// 校准后的深浅自适应 RGB 通道色（供直方图与曲线共享）。
    static let channelRed = Color(nsColor: .rfDynamic(light:NSColor(red:0.78,green:0.20,blue:0.20,alpha:1),dark:NSColor(red:0.95,green:0.34,blue:0.34,alpha:1)))
    static let channelGreen = Color(nsColor: .rfDynamic(light:NSColor(red:0.16,green:0.55,blue:0.26,alpha:1),dark:NSColor(red:0.36,green:0.84,blue:0.44,alpha:1)))
    static let channelBlue = Color(nsColor: .rfDynamic(light:NSColor(red:0.18,green:0.38,blue:0.78,alpha:1),dark:NSColor(red:0.42,green:0.59,blue:0.98,alpha:1)))
    static let panel = NSColor.rfDynamic(light:NSColor(white:0.96,alpha:1),dark:NSColor(white:0.13,alpha:1))
    static let canvasNSColor = NSColor.rfDynamic(light:NSColor(white:0.89,alpha:1),dark:NSColor(white:0.035,alpha:1))
    static let canvasColor = Color(nsColor: canvasNSColor)
    static let readoutColor = Color(nsColor:.rfDynamic(light:NSColor(white:0.98,alpha:1),dark:NSColor(white:0.19,alpha:1)))
    static let readoutTop = Color(nsColor:.rfDynamic(light:NSColor(white:1,alpha:1),dark:NSColor(white:0.21,alpha:1)))
    static let readoutBottom = Color(nsColor:.rfDynamic(light:NSColor(white:0.96,alpha:1),dark:NSColor(white:0.18,alpha:1)))
    static let chartColor = Color(nsColor:.rfDynamic(light:NSColor(white:0.98,alpha:0.94),dark:NSColor(white:0.10,alpha:0.96)))
    static let subtleFill = Color.primary.opacity(0.045)
    static let hairline = Color.primary.opacity(0.10)
}

extension View {
    /// 统一等宽数字排版，防止实时缩放、计数与参数读数横向抖动。
    func workspaceNumericFont(size: CGFloat = WorkspaceTokens.TypeSize.metadata, weight: Font.Weight = .regular, monospaced: Bool = false) -> some View {
        font(.system(size: size, weight: weight, design: monospaced ? .monospaced : .default)).monospacedDigit()
    }
}

/// 统一发丝分割线（0.5pt），替代生硬的系统默认 Divider()。
struct WorkspaceHairlineDivider: View {
    var vertical: Bool = false
    var body: some View {
        Rectangle()
            .fill(WorkspaceTokens.hairline)
            .frame(width: vertical ? 0.5 : nil, height: vertical ? nil : 0.5)
    }
}

private struct WorkspaceTextFieldBox<Content: View>: View {
    let cornerRadius: CGFloat
    @ViewBuilder var content: () -> Content
    @Environment(\.workspaceAccessibility) private var options
    @Environment(\.colorSchemeContrast) private var contrast
    @FocusState private var isFocused: Bool

    var body: some View {
        let highContrast = options.increaseContrast || contrast == .increased
        content()
            .textFieldStyle(.plain)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(WorkspaceTokens.readoutColor, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        isFocused ? WorkspaceTokens.accent : Color.primary.opacity(highContrast ? 0.40 : 0.12),
                        lineWidth: isFocused ? 1.5 : (highContrast ? 1.0 : 0.6)
                    )
                    .allowsHitTesting(false)
            )
            .focused($isFocused)
    }
}

/// 统一圆角输入框样式，替代全仓遗留 `.textFieldStyle(.roundedBorder)`。
struct WorkspaceTextFieldStyle: TextFieldStyle {
    var cornerRadius: CGFloat = WorkspaceTokens.controlRadius
    func _body(configuration: TextField<Self._Label>) -> some View {
        WorkspaceTextFieldBox(cornerRadius: cornerRadius) { configuration }
    }
}

/// Same finite-number, comma, rounding and clamping rules as the existing SliderRow.
enum ParameterInputPolicy {
    static func parse(_ draft: String, in range: ClosedRange<Double>) -> (value: Double, clamped: Bool)? {
        NumericTextParser.parseClamped(draft, in: range)
    }

    static func value(_ draft: String, in range: ClosedRange<Double>) -> Double? {
        parse(draft, in: range)?.value
    }
}
