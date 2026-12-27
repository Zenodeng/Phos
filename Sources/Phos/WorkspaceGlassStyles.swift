import SwiftUI
import AppKit

private struct WorkspaceNativeGlassDisabledKey: EnvironmentKey { static let defaultValue = false }
private struct WorkspaceInsideGlassSurfaceKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    var workspaceNativeGlassDisabled: Bool {
        get { self[WorkspaceNativeGlassDisabledKey.self] }
        set { self[WorkspaceNativeGlassDisabledKey.self] = newValue }
    }
    /// 标识当前视图已位于液态玻璃侧栏、原生 Sheet 或 Popover 内，内部次级控件避免 Glass-on-Glass 叠压。
    var workspaceInsideGlassSurface: Bool {
        get { self[WorkspaceInsideGlassSurfaceKey.self] }
        set { self[WorkspaceInsideGlassSurfaceKey.self] = newValue }
    }
}

/// 跨版本 Liquid Glass 分组容器：macOS 26+ 下使相邻玻璃控件共享采样与态变形。
struct WorkspaceGlassContainer<Content: View>: View {
    var spacing: CGFloat = 6
    @ViewBuilder var content: () -> Content

    @Environment(\.workspaceAccessibility) private var options
    @Environment(\.workspaceNativeGlassDisabled) private var disabledGlass
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder var body: some View {
        #if PHOS_NATIVE_GLASS
        if #available(macOS 26.0, *), !options.reduceTransparency && !reduceTransparency && !disabledGlass {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
        #else
        content()
        #endif
    }
}

/// Shared button chrome; geometry and actions remain owned by the original control.
struct WorkspaceGlassDecoration: ViewModifier {
    @ObservedObject private var appTheme = AppTheme.shared
    var selected = false
    var prominent = false
    var radius: CGFloat = 8
    @Environment(\.workspaceAccessibility) private var options
    @Environment(\.workspaceNativeGlassDisabled) private var disabledGlass
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var enabled
    @ViewBuilder func body(content: Content) -> some View {
        let highContrast = options.increaseContrast || contrast == .increased
        let dark = colorScheme == .dark
        let tinted = selected || prominent
        let tintColor = appTheme.glassTintColor(dark: dark)
        let tintAlpha = appTheme.glassTintOpacity(prominent: prominent, dark: dark)
        #if PHOS_NATIVE_GLASS
        if #available(macOS 26.0, *), !options.reduceTransparency && !reduceTransparency && !disabledGlass {
            content.glassEffect(
                .regular.tint(tinted && tintAlpha > 0.001 ? tintColor.opacity(tintAlpha) : nil)
                    .interactive(enabled && !options.reduceMotion && !reduceMotion),
                in: RoundedRectangle(cornerRadius: radius, style: .continuous)
            )
        } else { fallback(content, highContrast: highContrast) }
        #else
        fallback(content, highContrast: highContrast)
        #endif
    }
    private func fallback(_ content: Content, highContrast: Bool) -> some View {
        let dark = colorScheme == .dark
        let tinted = selected || prominent
        let fill = tinted
            ? appTheme.glassTintColor(dark: dark).opacity(appTheme.fallbackFillOpacity(prominent: prominent, dark: dark))
            : Color.primary.opacity(dark ? 0.08 : 0.055)
        let stroke = tinted
            ? appTheme.accentColor(dark: dark).opacity(highContrast ? 0.85 : 0.42)
            : Color.primary.opacity(highContrast ? 0.48 : (dark ? 0.14 : 0.11))
        // 降级玻璃（非原生液态玻璃 / 降低透明度）没有系统的 interactive 反馈，
        // 选中态的填充与描边会硬切。补一个渐变，让降级路径的手感
        // 至少不比原生路径差 —— 降级不该等于「质感断崖」。
        let motionDisabled = reduceMotion || options.reduceMotion
        return content
            .background(fill, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(stroke, lineWidth: highContrast ? 1.4 : 0.55)
                    .allowsHitTesting(false)
            )
            .workspaceMotion(motionDisabled ? nil : WorkspaceMotion.Spring.select, value: tinted)
    }
}

/// 保证 NSViewRepresentable 背景载体在首帧零尺寸及动态改高时始终铺满宿主 bounds。
@MainActor
private final class WorkspaceBackdropHostView: NSView {
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() {
        super.layout()
        for sub in subviews {
            if sub.frame != bounds {
                sub.frame = bounds
            }
        }
    }
}

private struct WorkspaceGlassPanelBackdrop: NSViewRepresentable {
    var cornerRadius: CGFloat = WorkspaceTokens.panelRadius
    @Environment(\.workspaceAccessibility) private var options
    @Environment(\.workspaceNativeGlassDisabled) private var disabledGlass
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme
    func makeNSView(context: Context) -> WorkspaceBackdropHostView { WorkspaceBackdropHostView() }
    func updateNSView(_ view: WorkspaceBackdropHostView, context: Context) {
        let effectiveReduce = options.reduceTransparency || reduceTransparency
        var resolvedOptions = options
        resolvedOptions.reduceTransparency = effectiveReduce
        let appearanceName: NSAppearance.Name = scheme == .dark ? .darkAqua : .aqua
        let signature = "\(effectiveReduce)-\(options.increaseContrast)-\(disabledGlass)-\(Int(cornerRadius))-\(appearanceName.rawValue)"
        view.appearance = NSAppearance(named: appearanceName)
        guard view.identifier?.rawValue != signature else {
            view.needsLayout = true
            return
        }
        view.identifier = NSUserInterfaceItemIdentifier(signature)
        view.subviews.forEach { $0.removeFromSuperview() }
        let surface = WorkspaceGlassSurface.make(
            content: NSView(),
            radius: cornerRadius,
            mode: .native,
            accessibility: resolvedOptions,
            disableNativeGlass: disabledGlass,
            tint: .rfDynamic(light: NSColor(white: 1, alpha: 0.26), dark: NSColor(white: 0.04, alpha: 0.28))
        )
        surface.appearance = view.appearance
        surface.frame = view.bounds
        surface.autoresizingMask = [.width, .height]
        view.addSubview(surface)
        view.needsLayout = true
    }
}

private struct WorkspaceMattePanelBackdrop: NSViewRepresentable {
    var cornerRadius: CGFloat = WorkspaceTokens.panelRadius
    @Environment(\.workspaceAccessibility) private var options
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme
    func makeNSView(context: Context) -> WorkspaceBackdropHostView { WorkspaceBackdropHostView() }
    func updateNSView(_ view: WorkspaceBackdropHostView, context: Context) {
        let effectiveReduce = options.reduceTransparency || reduceTransparency
        var resolvedOptions = options
        resolvedOptions.reduceTransparency = effectiveReduce
        let appearanceName: NSAppearance.Name = scheme == .dark ? .darkAqua : .aqua
        let signature = "\(effectiveReduce)-\(options.increaseContrast)-\(Int(cornerRadius))-\(appearanceName.rawValue)"
        view.appearance = NSAppearance(named: appearanceName)
        guard view.identifier?.rawValue != signature else {
            view.needsLayout = true
            return
        }
        view.identifier = NSUserInterfaceItemIdentifier(signature)
        view.subviews.forEach { $0.removeFromSuperview() }
        let surface = WorkspacePanelSurface.make(
            content: NSView(),
            mode: .fallback,
            radius: cornerRadius,
            accessibility: resolvedOptions
        )
        surface.appearance = view.appearance
        surface.frame = view.bounds
        surface.autoresizingMask = [.width, .height]
        view.addSubview(surface)
        view.needsLayout = true
    }
}

private struct WorkspaceSheetSurfaceModifier: ViewModifier {
    @ObservedObject private var appTheme = AppTheme.shared
    @Environment(\.workspaceAccessibility) private var options
    @Environment(\.workspaceNativeGlassDisabled) private var disabledGlass
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder func body(content: Content) -> some View {
        let solidFallback = disabledGlass || options.reduceTransparency || reduceTransparency
        let base = content
            .environment(\.workspaceInsideGlassSurface, true)
            .tint(WorkspaceTokens.accent)
            .buttonStyle(WorkspaceButtonStyle())
        if solidFallback {
            base.presentationBackground(Color(nsColor: WorkspaceTokens.panel))
        } else {
            // macOS 26+ 标准 Sheet 由系统托管原生透视液态玻璃材质、圆角与阴影，不再剥离为透明底或强塞同窗 NSGlassEffectView。
            base
        }
    }
}

private struct WorkspacePopoverSurfaceModifier: ViewModifier {
    @ObservedObject private var appTheme = AppTheme.shared
    @Environment(\.workspaceAccessibility) private var options
    @Environment(\.workspaceNativeGlassDisabled) private var disabledGlass
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder func body(content: Content) -> some View {
        let solidFallback = disabledGlass || options.reduceTransparency || reduceTransparency
        let base = content
            .environment(\.workspaceInsideGlassSurface, true)
            .tint(WorkspaceTokens.accent)
            .buttonStyle(WorkspaceButtonStyle())
        if solidFallback {
            base.background(Color(nsColor: WorkspaceTokens.panel))
        } else {
            // 复用原生 NSPopover 液态玻璃气泡与无缝箭头，避免双层玻璃边框割裂。
            base
        }
    }
}

private struct WorkspaceNestedSheetModifier: ViewModifier {
    @Environment(\.workspaceAccessibility) private var options
    @Environment(\.workspaceNativeGlassDisabled) private var disabledGlass
    @ObservedObject private var interfaceLanguage = AppLanguage.shared

    func body(content: Content) -> some View {
        content
            .environment(\.locale, interfaceLanguage.locale)
            .environment(\.workspaceAccessibility, options)
            .environment(\.workspaceNativeGlassDisabled, disabledGlass)
            .workspaceSheetSurface()
    }
}

extension View {
    /// 用于同窗画布内浮层（如眼部放大镜、参数微调 HUD），不可用于独立 Sheet / Popover 根视图。
    func workspaceGlassPanel(cornerRadius: CGFloat = WorkspaceTokens.panelRadius) -> some View {
        background(WorkspaceGlassPanelBackdrop(cornerRadius: cornerRadius).allowsHitTesting(false))
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    func workspaceMattePanel(cornerRadius: CGFloat = WorkspaceTokens.panelRadius) -> some View {
        background(WorkspaceMattePanelBackdrop(cornerRadius: cornerRadius).allowsHitTesting(false))
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    /// 独立顶层 Sheet 载体：macOS 26+ 复用系统原生液态玻璃 Sheet，开启减少透明/降级时回落实色面板。
    func workspaceSheetSurface() -> some View {
        modifier(WorkspaceSheetSurfaceModifier())
    }

    /// 嵌套 `.sheet` 统一转发语言、无障碍、降级配置、主题色、按钮样式与原生液态玻璃 Sheet 载体。
    func workspaceNestedSheet() -> some View {
        modifier(WorkspaceNestedSheetModifier())
    }

    /// 全部 `.popover` 统一载体：复用原生 NSPopover 液态玻璃与箭头，避免双层玻璃边框冲突。
    func workspacePopoverSurface() -> some View {
        modifier(WorkspacePopoverSurfaceModifier())
    }

    func workspaceGlassCapsule(selected: Bool = false, interactive: Bool = false) -> some View {
        modifier(WorkspaceGlassShapeModifier(shapeKind: .capsule, selected: selected, interactive: interactive))
    }

    func workspaceGlassSurface(cornerRadius: CGFloat = 14, selected: Bool = false, interactive: Bool = false) -> some View {
        modifier(WorkspaceGlassShapeModifier(shapeKind: .rounded(cornerRadius), selected: selected, interactive: interactive))
    }

    /// 统一的液态玻璃/轻透选择芯片（画布浮层用单层玻璃，玻璃容器内非选中态用轻透高光边避免叠压）。
    func workspaceGlassChip(selected: Bool = false, capsule: Bool = true, compact: Bool = false, cornerRadius: CGFloat = 7) -> some View {
        modifier(WorkspaceGlassChipModifier(selected: selected, capsule: capsule, compact: compact, cornerRadius: cornerRadius))
    }

    /// 为 `.menuStyle(.borderlessButton)` 与自定义下拉触发器提供与同行玻璃按钮一致的胶囊外观。
    func workspaceGlassMenuChrome(active: Bool = false, compact: Bool = false) -> some View {
        modifier(WorkspaceGlassMenuChromeModifier(active: active, compact: compact))
    }
}

private struct WorkspaceGlassShapeModifier: ViewModifier {
    @ObservedObject private var appTheme = AppTheme.shared
    enum ShapeKind { case capsule, rounded(CGFloat) }
    let shapeKind: ShapeKind
    var selected = false
    var interactive = false
    @Environment(\.workspaceAccessibility) private var options
    @Environment(\.workspaceNativeGlassDisabled) private var disabledGlass
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var enabled

    @ViewBuilder func body(content: Content) -> some View {
        let dark = colorScheme == .dark
        let tintAlpha = appTheme.glassTintOpacity(prominent: false, dark: dark)
        #if PHOS_NATIVE_GLASS
        if #available(macOS 26.0, *), !options.reduceTransparency && !reduceTransparency && !disabledGlass {
            let allowInteractive = interactive && enabled && !options.reduceMotion && !reduceMotion
            let effect = Glass.regular
                .tint(selected && tintAlpha > 0.001 ? appTheme.glassTintColor(dark: dark).opacity(tintAlpha) : nil)
                .interactive(allowInteractive)
            switch shapeKind {
            case .capsule:
                content.glassEffect(effect, in: Capsule())
            case .rounded(let radius):
                content.glassEffect(effect, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            }
        } else {
            fallback(content)
        }
        #else
        fallback(content)
        #endif
    }

    @ViewBuilder private func fallback(_ content: Content) -> some View {
        let dark = colorScheme == .dark
        let fill = selected
            ? appTheme.glassTintColor(dark: dark).opacity(appTheme.fallbackFillOpacity(prominent: false, dark: dark))
            : WorkspaceTokens.readoutColor
        let strokeColor = selected
            ? appTheme.accentColor(dark: dark).opacity(options.increaseContrast ? 0.85 : 0.42)
            : Color.primary.opacity(options.increaseContrast ? 0.5 : 0.14)
        let strokeWidth: CGFloat = options.increaseContrast ? 1.5 : 0.6
        switch shapeKind {
        case .capsule:
            content
                .background(fill, in: Capsule())
                .overlay(Capsule().stroke(strokeColor, lineWidth: strokeWidth).allowsHitTesting(false))
        case .rounded(let radius):
            content
                .background(fill, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(strokeColor, lineWidth: strokeWidth).allowsHitTesting(false))
        }
    }
}

private struct WorkspaceGlassChipModifier: ViewModifier {
    @ObservedObject private var appTheme = AppTheme.shared
    var selected: Bool
    var capsule: Bool
    var compact: Bool
    var cornerRadius: CGFloat
    @State private var hover = false
    @Environment(\.workspaceAccessibility) private var options
    @Environment(\.workspaceNativeGlassDisabled) private var disabledGlass
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var enabled

    @ViewBuilder func body(content: Content) -> some View {
        let highContrast = options.increaseContrast || contrast == .increased
        let dark = colorScheme == .dark
        let strokeWidth: CGFloat = highContrast ? 1.4 : 0.6
        let hairline = selected
            ? appTheme.accentColor(dark: dark).opacity(highContrast ? 0.85 : 0.42)
            : Color.primary.opacity(highContrast ? 0.45 : (hover && enabled ? 0.22 : (dark ? 0.14 : 0.11)))
        let innerFill = selected
            ? appTheme.glassTintColor(dark: dark).opacity(appTheme.fallbackFillOpacity(prominent: false, dark: dark))
            : Color.primary.opacity(hover && enabled ? 0.12 : (dark ? 0.08 : 0.055))
        let tintAlpha = appTheme.glassTintOpacity(prominent: false, dark: dark)

        if !options.reduceTransparency && !reduceTransparency && !disabledGlass {
            #if PHOS_NATIVE_GLASS
            if #available(macOS 26.0, *) {
                let effect = Glass.regular
                    .tint(selected && tintAlpha > 0.001 ? appTheme.glassTintColor(dark: dark).opacity(tintAlpha) : nil)
                    .interactive(enabled && !options.reduceMotion && !reduceMotion)
                if capsule {
                    content.glassEffect(effect, in: Capsule())
                        .onHover { hover = $0 }
                } else {
                    content.glassEffect(effect, in: RoundedRectangle(cornerRadius: compact ? cornerRadius : max(cornerRadius, 8), style: .continuous))
                        .onHover { hover = $0 }
                }
            } else {
                fallbackSurface(content, fill: innerFill, stroke: hairline, lineWidth: strokeWidth)
            }
            #else
            fallbackSurface(content, fill: innerFill, stroke: hairline, lineWidth: strokeWidth)
            #endif
        } else {
            fallbackSurface(content, fill: innerFill, stroke: hairline, lineWidth: strokeWidth)
        }
    }

    @ViewBuilder private func fallbackSurface(_ content: Content, fill: Color, stroke: Color, lineWidth: CGFloat) -> some View {
        if capsule {
            content
                .background(fill, in: Capsule())
                .overlay(Capsule().stroke(stroke, lineWidth: lineWidth).allowsHitTesting(false))
                .onHover { hover = $0 }
        } else {
            let r = compact ? cornerRadius : max(cornerRadius, 8)
            content
                .background(fill, in: RoundedRectangle(cornerRadius: r, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: r, style: .continuous).stroke(stroke, lineWidth: lineWidth).allowsHitTesting(false))
                .onHover { hover = $0 }
        }
    }
}

private struct WorkspaceGlassMenuChromeModifier: ViewModifier {
    var active: Bool
    var compact: Bool
    @State private var hover = false
    @Environment(\.workspaceInsideGlassSurface) private var insideGlassSurface
    @Environment(\.workspaceAccessibility) private var options
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var enabled

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, compact ? 7 : 9)
            .padding(.vertical, compact ? 3 : 4)
            .workspaceGlassChip(selected: active, capsule: true, compact: compact)
            .onHover { hover = $0 && enabled }
            .contentShape(Capsule())
    }
}

/// 统一的液态玻璃滑动分段选择器，替代全仓系统 `.pickerStyle(.segmented)`。
struct WorkspaceGlassSegmentedControl<Selection: Hashable, Label: View>: View {
    @Binding var selection: Selection
    let options: [Selection]
    var capsule: Bool = true
    var fillWidth: Bool = true
    @ViewBuilder var label: (Selection) -> Label

    @Namespace private var pillNamespace
    @Environment(\.controlSize) private var controlSize
    @Environment(\.workspaceAccessibility) private var accessOptions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private var verticalPadding: CGFloat {
        switch controlSize {
        case .mini: return 2.5
        case .small: return 3.5
        default: return 4.5
        }
    }
    private var horizontalPadding: CGFloat {
        switch controlSize {
        case .mini: return 5
        case .small: return 7
        default: return 9
        }
    }
    private var outerCorner: CGFloat {
        switch controlSize {
        case .mini: return 8
        case .small: return 9
        default: return 11
        }
    }
    private var innerCorner: CGFloat { max(5, outerCorner - 2) }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                let isSelected = selection == option
                Button {
                    selection = option
                } label: {
                    label(option)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .foregroundStyle(isSelected ? WorkspaceTokens.primaryText : WorkspaceTokens.secondaryText)
                        .padding(.horizontal, horizontalPadding)
                        .padding(.vertical, verticalPadding)
                        .frame(maxWidth: fillWidth ? .infinity : nil)
                        .background {
                            if isSelected {
                                Color.clear
                                    .modifier(WorkspaceGlassDecoration(selected: true, radius: innerCorner))
                                    .matchedGeometryEffect(id: "segmentSelection", in: pillNamespace)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(WorkspacePlainButtonStyle())
                .accessibilityValue(isSelected ? L10n.tr("已选中") : L10n.tr("未选中"))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2.5)
        .background(
            Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05),
            in: RoundedRectangle(cornerRadius: capsule ? 999 : outerCorner, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: capsule ? 999 : outerCorner, style: .continuous)
                .stroke(
                    Color.primary.opacity(accessOptions.increaseContrast ? 0.45 : (colorScheme == .dark ? 0.14 : 0.10)),
                    lineWidth: accessOptions.increaseContrast ? 1.2 : 0.5
                )
                .allowsHitTesting(false)
        )
        .workspaceMotion(
            reduceMotion || accessOptions.reduceMotion ? nil : WorkspaceMotion.Spring.select,
            value: selection
        )
    }
}
