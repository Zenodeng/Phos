import SwiftUI
import AppKit

private struct WorkspaceNativeGlassDisabledKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var workspaceNativeGlassDisabled: Bool {
        get { self[WorkspaceNativeGlassDisabledKey.self] }
        set { self[WorkspaceNativeGlassDisabledKey.self] = newValue }
    }
}

/// Shared button chrome; geometry and actions remain owned by the original control.
struct WorkspaceGlassDecoration: ViewModifier {
    var selected = false
    var radius: CGFloat = 8
    @Environment(\.workspaceAccessibility) private var options
    @Environment(\.workspaceNativeGlassDisabled) private var disabledGlass
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled
    @ViewBuilder func body(content: Content) -> some View {
        #if PHOS_NATIVE_GLASS
        if #available(macOS 26.0, *), !options.reduceTransparency && !reduceTransparency && !disabledGlass {
            content.glassEffect(.regular.tint(selected ? WorkspaceTokens.accent.opacity(0.20) : nil)
                .interactive(enabled && !options.reduceMotion && !reduceMotion), in: RoundedRectangle(cornerRadius: radius))
        } else { fallback(content) }
        #else
        fallback(content)
        #endif
    }
    private func fallback(_ content: Content) -> some View {
        content.background(selected ? WorkspaceTokens.accent.opacity(0.18) : WorkspaceTokens.readoutColor,
                           in: RoundedRectangle(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).stroke(Color.primary.opacity(options.increaseContrast ? 0.5 : 0.12), lineWidth: options.increaseContrast ? 1.5 : 0.5).allowsHitTesting(false))
    }
}

private struct WorkspaceGlassPanelBackdrop: NSViewRepresentable {
    var cornerRadius: CGFloat = 18
    @Environment(\.workspaceAccessibility) private var options
    @Environment(\.workspaceNativeGlassDisabled) private var disabledGlass
    @Environment(\.colorScheme) private var scheme
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        let signature = "\(options.reduceTransparency)-\(options.increaseContrast)-\(disabledGlass)-\(Int(cornerRadius))"
        view.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        guard view.identifier?.rawValue != signature else { return }
        view.identifier = NSUserInterfaceItemIdentifier(signature)
        view.subviews.forEach { $0.removeFromSuperview() }
        let surface = WorkspaceGlassSurface.make(content: NSView(), radius: cornerRadius, mode: .native,
            accessibility: options, disableNativeGlass: disabledGlass,
            tint: .rfDynamic(light: NSColor(white: 1, alpha: 0.26), dark: NSColor(white: 0.04, alpha: 0.28)))
        surface.frame = view.bounds; surface.autoresizingMask = [.width, .height]
        view.addSubview(surface)
    }
}
private struct WorkspaceMattePanelBackdrop: NSViewRepresentable {
    var cornerRadius: CGFloat = 18
    @Environment(\.workspaceAccessibility) private var options
    @Environment(\.colorScheme) private var scheme
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        let signature = "\(options.reduceTransparency)-\(options.increaseContrast)-\(Int(cornerRadius))"
        view.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        guard view.identifier?.rawValue != signature else { return }
        view.identifier = NSUserInterfaceItemIdentifier(signature)
        view.subviews.forEach { $0.removeFromSuperview() }
        let surface = WorkspacePanelSurface.make(content: NSView(), mode: .fallback, radius: cornerRadius, accessibility: options)
        surface.frame = view.bounds; surface.autoresizingMask = [.width, .height]
        view.addSubview(surface)
    }
}

extension View {
    func workspaceGlassPanel(cornerRadius: CGFloat = 18) -> some View {
        background(WorkspaceGlassPanelBackdrop(cornerRadius: cornerRadius).allowsHitTesting(false))
    }

    func workspaceMattePanel(cornerRadius: CGFloat = 18) -> some View {
        background(WorkspaceMattePanelBackdrop(cornerRadius: cornerRadius).allowsHitTesting(false))
    }

    func workspaceGlassCapsule(selected: Bool = false, interactive: Bool = false) -> some View {
        modifier(WorkspaceGlassShapeModifier(shapeKind: .capsule, selected: selected, interactive: interactive))
    }

    func workspaceGlassSurface(cornerRadius: CGFloat = 14, selected: Bool = false, interactive: Bool = false) -> some View {
        modifier(WorkspaceGlassShapeModifier(shapeKind: .rounded(cornerRadius), selected: selected, interactive: interactive))
    }
}

private struct WorkspaceGlassShapeModifier: ViewModifier {
    enum ShapeKind { case capsule, rounded(CGFloat) }
    let shapeKind: ShapeKind
    var selected = false
    var interactive = false
    @Environment(\.workspaceAccessibility) private var options
    @Environment(\.workspaceNativeGlassDisabled) private var disabledGlass
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled

    @ViewBuilder func body(content: Content) -> some View {
        #if PHOS_NATIVE_GLASS
        if #available(macOS 26.0, *), !options.reduceTransparency && !reduceTransparency && !disabledGlass {
            let allowInteractive = interactive && enabled && !options.reduceMotion && !reduceMotion
            let effect = Glass.regular
                .tint(selected ? WorkspaceTokens.accent.opacity(0.24) : nil)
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
        let fill = selected ? WorkspaceTokens.accent.opacity(0.20) : WorkspaceTokens.readoutColor
        let strokeColor = Color.primary.opacity(options.increaseContrast ? 0.5 : 0.14)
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
