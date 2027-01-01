import AppKit
import SwiftUI
import Combine
import QuartzCore

struct WorkspaceHost: NSViewRepresentable {
    let model: WorkspaceWindowModel
    func makeNSView(context: Context) -> WorkspaceRootView { WorkspaceRootView(model: model) }
    func updateNSView(_ view: WorkspaceRootView, context: Context) {}
}

private final class WorkspaceTransparentHost<Content: View>: NSHostingView<Content> {
    override var isOpaque: Bool { false }
}

private struct WorkspaceHostedContent<Content: View>: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @ObservedObject private var appTheme = AppTheme.shared
    @ObservedObject var state: AppState
    @ObservedObject var environment: WorkspaceEnvironment
    let content: Content
    var blocksDuringSync = true
    var insideGlassSurface = false
    var body: some View {
        content.environmentObject(state).tint(WorkspaceTokens.accent)
            .environment(\.locale, AppLanguage.shared.locale)
            .environment(\.workspaceAccessibility, environment.accessibility)
            .environment(\.workspaceNativeGlassDisabled, environment.disableNativeGlass)
            .environment(\.workspaceInsideGlassSurface, insideGlassSurface)
            .buttonStyle(WorkspaceButtonStyle())
            .disabled(blocksDuringSync && state.syncRunning)
    }
}

/// The content never leaves this slot, even when its material or visibility changes.
@MainActor
final class WorkspaceSurfaceSlot: NSView {
    let content: NSView
    let tools: Bool
    private var carrier: NSView?
    private var signature = ""
    private(set) var displayed = true
    /// 当前无障碍选项（供面板显隐动效降级使用）。
    /// 来自 WorkspaceEnvironment，因此 QA 强制模式与生产行为一致。
    private(set) var accessibility = WorkspaceAccessibilityOptions()
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    init(content: NSView, tools: Bool) {
        self.content = content; self.tools = tools
        super.init(frame: .zero)
        addSubview(content)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    func refresh(environment: WorkspaceEnvironment, floating: Bool = false) {
        let options = environment.accessibility
        accessibility = options
        let next = "\(options.reduceTransparency)-\(options.increaseContrast)-\(environment.disableNativeGlass)-\(floating)"
        guard next != signature else { return }
        signature = next
        carrier?.removeFromSuperview()
        let empty = NSView()
        let surface = (tools || floating)
            ? WorkspaceGlassSurface.make(content: empty, radius: 13, mode: .native, accessibility: options,
                                         disableNativeGlass: environment.disableNativeGlass,
                                         tint: floating ? .rfDynamic(light: NSColor(white: 1, alpha: 0.26),
                                                                    dark: NSColor(white: 0.04, alpha: 0.28)) : nil)
            : WorkspacePanelSurface.make(content: empty, mode: .native, radius: 13, accessibility: options)
        addSubview(surface, positioned: .below, relativeTo: content)
        carrier = surface
        needsLayout = true
    }
    func setDisplayed(_ value: Bool) {
        guard displayed != value else { return }
        displayed = value
        // isHidden removes a focused field from the key-view loop. Alpha + hit testing
        // preserves the existing field editor and its uncommitted text instead.
        let target: CGFloat = value ? 1 : 0
        // 推进感：显隐时面板轻微缩放，读起来是「收进画布」而不是「闪现」。
        // 只动 transform 与 opacity，不触发布局。缩放方向与面板在左还是在右无关。
        let collapsed: CGFloat = 0.985
        if window?.isVisible == true, !accessibility.reduceMotion {
            let layer = self.layer
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = WorkspaceMotion.Duration.brief
                ctx.timingFunction = WorkspaceMotion.appKitEaseOut
                self.animator().alphaValue = target
            }
            if let layer {
                let scale = CABasicAnimation(keyPath: "transform.scale")
                scale.fromValue = value ? collapsed : 1.0
                scale.toValue = value ? 1.0 : collapsed
                scale.duration = WorkspaceMotion.Duration.brief
                scale.timingFunction = WorkspaceMotion.appKitEaseOut
                layer.add(scale, forKey: "phosSlotScale")
            }
        } else {
            alphaValue = target
            layer?.removeAnimation(forKey: "phosSlotScale")
            layer?.setAffineTransform(CGAffineTransform(scaleX: 1, y: 1))
        }
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard displayed else { return nil }
        if tools {
            let local = convert(point, from: superview)
            guard bounds.contains(local), let hit = content.hitTest(local), hit !== content else { return nil }
            return hit
        }
        return super.hitTest(point)
    }
    override func layout() {
        super.layout()
        carrier?.frame = bounds; content.frame = bounds
    }
}

@MainActor
final class WorkspaceToolButton: NSButton {
    var perform: () -> Void = {}
    var onRightClick: (() -> Void)?
    private var sourceTitle = ""
    private var hovered = false
    private var tracking: NSTrackingArea?
    override var acceptsFirstResponder: Bool { false }
    init(_ symbol: String, _ title: String, action: @escaping () -> Void) {
        super.init(frame: .zero)
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .regular))
        imagePosition = .imageOnly
        isBordered = false; bezelStyle = .regularSquare
        sourceTitle = title; refreshLanguage()
        target = self; self.action = #selector(invoke); perform = action
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    func refreshLanguage() { toolTip = L10n.tr(sourceTitle); setAccessibilityLabel(L10n.tr(sourceTitle)) }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect:bounds,options:[.mouseEnteredAndExited,.activeInKeyWindow,.inVisibleRect],owner:self,userInfo:nil)
        addTrackingArea(area); tracking = area
    }
    override func mouseEntered(with event:NSEvent) { hovered = true; animateFeedback(WorkspaceMotion.Scale.hoverTool); needsDisplay = true }
    override func mouseExited(with event:NSEvent) { hovered = false; animateFeedback(1); needsDisplay = true }
    var motionReduced = false { didSet { if motionReduced { layer?.removeAnimation(forKey: "glassFeedback") } } }
    func animateFeedback(_ target: CGFloat) {
        guard isEnabled, !motionReduced else { return }
        wantsLayer = true
        let clamped = target > 1 ? min(target, WorkspaceMotion.Scale.hoverTool) : target
        let cx = bounds.midX, cy = bounds.midY
        func centeredScale(_ s: CGFloat) -> CATransform3D {
            var t = CATransform3DMakeTranslation(cx, cy, 0)
            t = CATransform3DScale(t, s, s, 1)
            return CATransform3DTranslate(t, -cx, -cy, 0)
        }
        let animation = CAKeyframeAnimation(keyPath: "transform")
        animation.values = [
            NSValue(caTransform3D: layer?.presentation()?.transform ?? CATransform3DIdentity),
            NSValue(caTransform3D: centeredScale(clamped)),
            NSValue(caTransform3D: CATransform3DIdentity)
        ]
        animation.keyTimes = [0, 0.4, 1]
        animation.timingFunctions = [WorkspaceMotion.appKitEaseOut, WorkspaceMotion.appKitEaseOut]
        animation.duration = WorkspaceMotion.Duration.standard
        // 围绕几何中心点缩放且不修改 anchorPoint / frame，避免与相邻按钮产生侵入碰撞。
        layer?.add(animation, forKey: "glassFeedback")
    }
    override func mouseDown(with event: NSEvent) {
        animateFeedback(WorkspaceMotion.Scale.pressControl)
        super.mouseDown(with: event)
        animateFeedback(hovered ? WorkspaceMotion.Scale.hoverTool : 1)
    }
    override func rightMouseDown(with event: NSEvent) {
        if isEnabled, let onRightClick {
            onRightClick()
            return
        }
        super.rightMouseDown(with: event)
    }
    override func draw(_ dirtyRect:NSRect) {
        if isEnabled && (hovered || state == .on || cell?.isHighlighted == true) {
            let opacity: CGFloat = cell?.isHighlighted == true ? 0.22 : state == .on ? 0.16 : 0.08
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7)
            (state == .on ? NSColor.rfGold : NSColor.labelColor).withAlphaComponent(opacity).setFill()
            path.fill()
            if state == .on {
                NSColor.rfGold.withAlphaComponent(0.50).setStroke()
                path.lineWidth = 0.65
                path.stroke()
            }
        }
        super.draw(dirtyRect)
    }
    @objc private func invoke() { perform() }
    func select(_ selected: Bool) {
        contentTintColor = selected ? .rfGold : .labelColor
        state = selected ? .on : .off
        needsDisplay = true
        setAccessibilityValue(L10n.tr(selected ? "已选中" : "未选中"))
    }
    func refreshTheme() {
        contentTintColor = state == .on ? .rfGold : .labelColor
        needsDisplay = true
    }
}

@MainActor
private final class WorkspaceToolGroup: NSView {
    var buttons: [WorkspaceToolButton] = []
    let vertical: Bool
    var customLayout: (() -> Void)?
    init(vertical: Bool = false) { self.vertical = vertical; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    override var isFlipped: Bool { true }
    func add(_ button: WorkspaceToolButton) { buttons.append(button); addSubview(button) }
    override func layout() {
        super.layout()
        if let customLayout { customLayout(); return }
        for (index, button) in buttons.enumerated() { button.frame = WorkspaceLayout.buttonFrame(index, vertical: vertical) }
    }
}

private final class MenuActionBox: NSObject {
    let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
}

@MainActor
private final class WorkspaceMenuChevron: NSPopUpButton {
    private var hovered = false
    private var active = false
    private var tracking: NSTrackingArea?
    override var acceptsFirstResponder: Bool { false }

    init(accessibilityTitle: String) {
        super.init(frame: .zero, pullsDown: true)
        isBordered = false
        imagePosition = .imageOnly
        focusRingType = .none
        (cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        toolTip = L10n.tr(accessibilityTitle)
        setAccessibilityLabel(L10n.tr(accessibilityTitle))
        contentTintColor = .secondaryLabelColor
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func select(_ on: Bool) {
        guard active != on else { return }
        active = on
        contentTintColor = on ? .rfGold : .secondaryLabelColor
        needsDisplay = true
    }
    func refreshTheme() {
        contentTintColor = active ? .rfGold : .secondaryLabelColor
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area); tracking = area
    }
    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        if isEnabled && (hovered || active || cell?.isHighlighted == true) {
            let opacity: CGFloat = cell?.isHighlighted == true ? 0.20 : active ? 0.15 : 0.08
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 2), xRadius: 5, yRadius: 5)
            (active ? NSColor.rfGold : NSColor.labelColor).withAlphaComponent(opacity).setFill()
            path.fill()
            if active {
                NSColor.rfGold.withAlphaComponent(0.45).setStroke()
                path.lineWidth = 0.6
                path.stroke()
            }
        }
        super.draw(dirtyRect)
    }
}

private final class WorkspaceTitleLabel: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
private final class WorkspaceTitleBadgeView: NSView {
    private let label = WorkspaceTitleLabel(labelWithString: "Phos")
    private var carrier: NSView?
    private var signature = ""
    private var showsGlass = false
    private var environment = WorkspaceEnvironment()
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.alignment = .center
        label.lineBreakMode = .byTruncatingMiddle
        label.textColor = .labelColor
        addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func configure(text: String, toolTip tip: String?, hasPhoto: Bool) {
        if label.stringValue != text {
            label.stringValue = text
            needsLayout = true
        }
        toolTip = tip
        label.textColor = hasPhoto ? .labelColor : .secondaryLabelColor
        if showsGlass != hasPhoto {
            showsGlass = hasPhoto
            rebuildCarrier()
            needsLayout = true
        }
    }

    func refreshSurface(environment: WorkspaceEnvironment) {
        self.environment = environment
        rebuildCarrier()
    }

    private func rebuildCarrier() {
        let options = environment.accessibility
        let next = "\(showsGlass)-\(options.reduceTransparency)-\(options.increaseContrast)-\(environment.disableNativeGlass)"
        guard next != signature else { return }
        signature = next
        carrier?.removeFromSuperview()
        carrier = nil
        guard showsGlass else { return }
        let empty = NSView()
        let surface = WorkspaceGlassSurface.make(
            content: empty, radius: 14, mode: .native, accessibility: options,
            disableNativeGlass: environment.disableNativeGlass,
            tint: .rfDynamic(light: NSColor(white: 1, alpha: 0.20), dark: NSColor(white: 0.08, alpha: 0.24))
        )
        addSubview(surface, positioned: .below, relativeTo: label)
        carrier = surface
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard bounds.width > 20 else {
            carrier?.isHidden = true; label.frame = .zero; return
        }
        let ideal = ceil(label.intrinsicContentSize.width)
        let pillW = min(bounds.width, max(88, ideal + 28))
        let pillX = max(0, (bounds.width - pillW) / 2)
        carrier?.isHidden = !showsGlass || bounds.width < 96
        carrier?.frame = CGRect(x: pillX, y: 4, width: pillW, height: 28)
        let labelW = max(0, pillW - 22)
        label.frame = CGRect(x: pillX + 11, y: 10, width: labelW, height: 16)
    }
}

/// Keep radio navigation inside the focused layout control, rather than changing photos.
@MainActor
final class WorkspaceModeSegmentButton: NSButton {
    weak var modeSwitch: WorkspaceModeSwitch?
    override var acceptsFirstResponder: Bool { state == .on }
    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        modeSwitch?.needsDisplay = true
        return accepted
    }
    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        modeSwitch?.needsDisplay = true
        return accepted
    }
    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
            super.keyDown(with: event); return
        }
        switch event.keyCode {
        case 123, 126: modeSwitch?.choose(tag - 1, focus: true)
        case 124, 125: modeSwitch?.choose(tag + 1, focus: true)
        case 115: modeSwitch?.choose(0, focus: true)
        case 119: modeSwitch?.choose((modeSwitch?.numberOfSegments ?? 1) - 1, focus: true)
        default: super.keyDown(with: event)
        }
    }
}

@MainActor
private final class WorkspaceModeHighlight: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A/B 布局切换器。原生玻璃选中胶囊与轻微弹性过渡。
/// 底色用 `NSColor.rfPill`（深浅模式各一套石墨灰），金色只表达「选中」。
/// 每个分段是一个 NSButton，无障碍角色显式设为 radioButton，
/// 与替换前 NSSegmentedControl 暴露的 radio button 保持一致。
@MainActor
final class WorkspaceModeSwitch: NSView {
    private let buttons: [WorkspaceModeSegmentButton]
    private var tips: [String?]
    private let sourceLabels: [String]
    private var tracking: NSTrackingArea?
    private var hovered: Int?
    private weak var externalTarget: AnyObject?
    private var externalAction: Selector?
    private let highlight = WorkspaceModeHighlight()
    private var glass: NSView?
    private weak var tintView: NSView?
    private let focusOutline = CAShapeLayer()
    private var accessibility = WorkspaceAccessibilityOptions.current
    private var surfaceSignature = ""
    private var nativeGlassDisabled = false
    var usesExternalGlassTrack = false {
        didSet {
            if oldValue != usesExternalGlassTrack {
                refreshSurface(options: accessibility, disableNativeGlass: nativeGlassDisabled)
                needsDisplay = true
            }
        }
    }
    var numberOfSegments: Int { buttons.count }

    var selectedSegment: Int = 0 {
        didSet {
            selectedSegment = min(max(0, selectedSegment), max(0, buttons.count - 1))
            let hadFocus = buttons.contains { window?.firstResponder === $0 }
            syncSelection()
            if oldValue != selectedSegment { positionHighlight(animated: true) }
            if hadFocus, !buttons.isEmpty { window?.makeFirstResponder(buttons[selectedSegment]) }
        }
    }
    override var acceptsFirstResponder: Bool { false }

    /// 对外保持与 NSSegmentedControl 相同的 target/action 用法。
    weak var target: AnyObject? {
        get { externalTarget }
        set { externalTarget = newValue }
    }
    var action: Selector? {
        get { externalAction }
        set { externalAction = newValue }
    }

    init(labels: [String], target: AnyObject?, action: Selector?) {
        sourceLabels = labels
        buttons = labels.enumerated().map { index, label in
            let button = WorkspaceModeSegmentButton(title: label, target: nil, action: nil)
            button.setButtonType(.toggle)
            button.isBordered = false
            button.focusRingType = .none
            button.font = .systemFont(ofSize: 11.5, weight: .medium)
            button.tag = index
            button.setAccessibilityRole(.radioButton)
            button.setAccessibilityLabel(label)
            return button
        }
        tips = Array(repeating: nil, count: labels.count)
        super.init(frame: .zero)
        externalTarget = target
        externalAction = action
        for button in buttons {
            button.modeSwitch = self
            button.target = self
            button.action = #selector(segmentClicked(_:))
        }
        setAccessibilityRole(.radioGroup)
        setAccessibilityLabel(L10n.tr("工作区布局"))
        highlight.wantsLayer = true
        highlight.layer?.masksToBounds = false
        focusOutline.fillColor = nil; focusOutline.lineWidth = 1.5; focusOutline.zPosition = 10
        highlight.layer?.addSublayer(focusOutline)
        addSubview(highlight)
        buttons.forEach(addSubview)
        refreshSurface(options: accessibility, disableNativeGlass: false)
        syncSelection()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance(); syncSelection(); styleHighlight()
    }

    func refreshLanguage() {
        for (i,button) in buttons.enumerated() {
            button.title = L10n.tr(sourceLabels[i]); button.setAccessibilityLabel(L10n.tr(sourceLabels[i]))
            button.toolTip = tips[i].map { L10n.tr($0) }
        }
        setAccessibilityLabel(L10n.tr("工作区布局")); needsDisplay = true
    }
    func setToolTip(_ tip: String?, forSegment index: Int) {
        guard tips.indices.contains(index) else { return }
        tips[index] = tip
        buttons[index].toolTip = tip.map { L10n.tr($0) }
    }

    @objc private func segmentClicked(_ sender: NSButton) {
        choose(sender.tag)
    }

    fileprivate func choose(_ index: Int, focus: Bool = false) {
        guard buttons.indices.contains(index) else { return }
        let changed = selectedSegment != index
        selectedSegment = index  // Also restore .on after pressing the active toggle again.
        if focus { window?.makeFirstResponder(buttons[index]) }
        if changed, let externalAction { NSApp.sendAction(externalAction, to: externalTarget, from: self) }
    }

    private func syncSelection() {
        for (index, button) in buttons.enumerated() {
            let on = index == selectedSegment
            button.state = on ? .on : .off
            // Gold carries selection; semantic text retains contrast on light surfaces.
            button.font = .systemFont(ofSize: 11.5, weight: on ? .semibold : .medium)
            button.contentTintColor = on ? .labelColor : .secondaryLabelColor
            button.setAccessibilityValue(on ? 1 : 0)
        }
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        guard !buttons.isEmpty else { return }
        let width = bounds.width / CGFloat(buttons.count)
        for (index, button) in buttons.enumerated() {
            button.frame = CGRect(x: width * CGFloat(index), y: 0, width: width, height: bounds.height)
        }
        positionHighlight(animated: false)
    }

    func refreshSurface(options: WorkspaceAccessibilityOptions, disableNativeGlass: Bool) {
        let signature = "\(options.reduceTransparency)-\(options.increaseContrast)-\(disableNativeGlass)-\(usesExternalGlassTrack)"
        accessibility = options
        nativeGlassDisabled = disableNativeGlass
        if surfaceSignature != signature {
            surfaceSignature = signature
            glass?.removeFromSuperview()
            glass = nil
            tintView = nil
            if !usesExternalGlassTrack {
                let tint = NSView(); tint.wantsLayer = true
                tintView = tint
                let surface = WorkspaceGlassSurface.make(content: tint, radius: 12, mode: .native,
                    accessibility: options, disableNativeGlass: disableNativeGlass, tint: resolvedGlassTintColor())
                highlight.addSubview(surface); surface.frame = highlight.bounds
                surface.autoresizingMask = [.width, .height]; glass = surface
            }
        }
        if options.reduceMotion { highlight.layer?.removeAllAnimations() }
        styleHighlight(); needsDisplay = true
    }

    private func resolvedGlassTintColor() -> NSColor {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let snap = AppTheme.currentSnapshot
        let alpha = CGFloat(snap.glassTintOpacity(prominent: false, dark: dark))
        return NSColor.rfGlassTint.withAlphaComponent(alpha)
    }

    private func styleHighlight() {
        guard let layer = highlight.layer else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let snap = AppTheme.currentSnapshot
            let tintAlpha = CGFloat(snap.glassTintOpacity(prominent: false, dark: dark))
            let fallbackAlpha = CGFloat(snap.fallbackFillOpacity(prominent: false, dark: dark))
            CATransaction.begin(); CATransaction.setDisableActions(true)
            tintView?.layer?.backgroundColor = NSColor.rfGlassTint.withAlphaComponent(max(0.06, tintAlpha * 0.45)).cgColor
            #if PHOS_NATIVE_GLASS
            if #available(macOS 26.0, *), let glassView = glass as? NSGlassEffectView {
                glassView.tintColor = tintAlpha > 0.001 ? NSColor.rfGlassTint.withAlphaComponent(tintAlpha) : nil
            }
            #endif
            layer.cornerRadius = usesExternalGlassTrack ? 10 : max(0, (bounds.height - 4) / 2)
            layer.backgroundColor = usesExternalGlassTrack
                ? NSColor.rfGlassTint.withAlphaComponent(accessibility.reduceTransparency ? max(0.18, fallbackAlpha) : max(0.12, tintAlpha)).cgColor
                : nil
            layer.borderWidth = accessibility.increaseContrast ? 1.5 : (usesExternalGlassTrack ? 0.75 : 0.5)
            layer.borderColor = (accessibility.increaseContrast ? NSColor.labelColor : NSColor.rfGold.withAlphaComponent(usesExternalGlassTrack ? 0.48 : 0.40)).cgColor
            focusOutline.strokeColor = NSColor.labelColor.cgColor
            focusOutline.path = CGPath(roundedRect: highlight.bounds.insetBy(dx: 2, dy: 2), cornerWidth: 10, cornerHeight: 10, transform: nil)
            focusOutline.isHidden = !(window?.isKeyWindow == true && buttons.contains { window?.firstResponder === $0 })
            CATransaction.commit()
        }
    }

    private func positionHighlight(animated: Bool) {
        guard !buttons.isEmpty, bounds.width > 0, bounds.height > 4, let layer = highlight.layer else { return }
        let width = bounds.width / CGFloat(buttons.count)
        let inset: CGFloat = usesExternalGlassTrack ? 3 : 2
        let target = CGRect(x: width * CGFloat(selectedSegment), y: 0, width: width, height: bounds.height).insetBy(dx: inset, dy: inset)
        guard highlight.frame != target else { return } // Repeated refresh/layout must not restart the animation.
        let initialized = !highlight.frame.isEmpty
        let position = layer.presentation()?.position ?? layer.position
        let scaleX = layer.presentation()?.transform.m11 ?? 1
        let scaleY = layer.presentation()?.transform.m22 ?? 1
        layer.removeAllAnimations()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        highlight.frame = target; glass?.frame = highlight.bounds
        CATransaction.commit()
        styleHighlight()
        guard animated, initialized, window != nil, !accessibility.reduceMotion else { return }
        let travel = CASpringAnimation(keyPath: "position")
        travel.fromValue = NSValue(point: position); travel.toValue = NSValue(point: layer.position)
        let physics = WorkspaceMotion.SpringPhysics.travel
        travel.mass = physics.mass; travel.stiffness = physics.stiffness; travel.damping = physics.damping
        travel.duration = travel.settlingDuration
        layer.add(travel, forKey: "layoutTravel")
        let swellPeak = WorkspaceMotion.SpringPhysics.swellPeak
        for (axis, start, peak) in [("x", scaleX, swellPeak), ("y", scaleY, swellPeak * 0.96)] {
            let swell = CAKeyframeAnimation(keyPath: "transform.scale." + axis)
            swell.values = [start, peak, 1.025, 1]; swell.keyTimes = [0, 0.35, 0.72, 1]
            swell.duration = WorkspaceMotion.SpringPhysics.swellDuration
            swell.timingFunctions = Array(repeating: WorkspaceMotion.appKitEaseInEaseOut, count: 3)
            layer.add(swell, forKey: "layoutSwell" + axis)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect, .mouseMoved],
                                  owner: self, userInfo: nil)
        addTrackingArea(area); tracking = area
    }

    private func segment(at point: NSPoint) -> Int? {
        guard !buttons.isEmpty, bounds.width > 0 else { return nil }
        let index = Int(point.x / (bounds.width / CGFloat(buttons.count)))
        return (0..<buttons.count).contains(index) ? index : nil
    }

    override func mouseMoved(with event: NSEvent) {
        let next = segment(at: convert(event.locationInWindow, from: nil))
        if next != hovered { hovered = next; needsDisplay = true }
    }
    override func mouseExited(with event: NSEvent) { hovered = nil; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        guard !buttons.isEmpty else { return }
        let radius = bounds.height / 2
        // 未包裹在外部液态玻璃槽内（或关闭透明效果）时，填充 rfPill 胶囊底色。
        if !usesExternalGlassTrack || accessibility.reduceTransparency || nativeGlassDisabled {
            NSColor.rfPill.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        }

        let width = bounds.width / CGFloat(buttons.count)
        if let hovered, hovered != selectedSegment {
            let inset: CGFloat = usesExternalGlassTrack ? 3 : 2
            let rect = CGRect(x: width * CGFloat(hovered), y: 0, width: width, height: bounds.height).insetBy(dx: inset, dy: inset)
            let hoverRadius = usesExternalGlassTrack ? 10 : (radius - 2)
            NSColor.labelColor.withAlphaComponent(0.06).setFill()
            NSBezierPath(roundedRect: rect, xRadius: hoverRadius, yRadius: hoverRadius).fill()
        }

        styleHighlight()
    }
}

@MainActor
private final class WorkspaceWindowDelegateProxy: NSObject, NSWindowDelegate {
    weak var originalDelegate: NSWindowDelegate?
    weak var model: WorkspaceWindowModel?

    init(originalDelegate: NSWindowDelegate?, model: WorkspaceWindowModel) {
        self.originalDelegate = originalDelegate
        self.model = model
    }

    override func responds(to aSelector: Selector!) -> Bool {
        if super.responds(to: aSelector) { return true }
        return originalDelegate?.responds(to: aSelector) ?? false
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        originalDelegate
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if let model, !model.state.confirmLeaveCurrentPhotoInUI(on: sender) {
            return false
        }
        return originalDelegate?.windowShouldClose?(sender) ?? true
    }
}

@MainActor
final class WorkspaceRootView: NSView, NSMenuDelegate {
    let model: WorkspaceWindowModel
    private(set) var contentHosts: [String: NSView] = [:]
    private var slots: [String: WorkspaceSurfaceSlot] = [:]
    private var observations: [AnyCancellable] = []
    private let navigation = WorkspaceToolGroup(), viewing = WorkspaceToolGroup(), actions = WorkspaceToolGroup()
    private let rail = WorkspaceToolGroup(vertical: true)
    private let viewModePopUp = NSPopUpButton(frame: .zero, pullsDown: true)
    private let zoom = NSPopUpButton(frame: .zero, pullsDown: true)
    private var lastMaskTool: MaskTool?
    private let compareChevron = WorkspaceMenuChevron(accessibilityTitle: "更多对比与检视选项")
    private let exportChevron = WorkspaceMenuChevron(accessibilityTitle: "更多导出与旁档选项")
    private let more = NSPopUpButton(frame: .zero, pullsDown: true)
    private var keyMonitor: Any?
    private let modeSwitch = WorkspaceModeSwitch(labels: ["选片", "编辑"], target: nil, action: nil)
    private let modeContainer = NSView()
    private let titleBadge = WorkspaceTitleBadgeView()
    let titleDrag = WorkspaceTitlebarDragView()
    private let viewModeMenu = NSMenu(title: L10n.tr("看片视图"))
    private let compareMenu = NSMenu(title: L10n.tr("对比与检视"))
    private let exportMenu = NSMenu(title: L10n.tr("导出与共享"))
    private let moreMenu = NSMenu(title: L10n.tr("更多"))
    private var materialMode: WorkspaceMode?
    private var dockTransition: WorkspaceDockTransitionOverlay?
    private var pendingDockSnapshot: WorkspaceDockSnapshot?
    private var lastLayoutMode: WorkspaceMode?
    private var lastLayoutDock: ResolvedBrowserDock?
    private var lastBrowserFrame: CGRect = .zero
    private var lastLayoutBoundsSize: CGSize = .zero
    private var appearanceObservation: NSKeyValueObservation?
    private var windowObservations: [AnyCancellable] = []
    private var windowDelegateProxy: WorkspaceWindowDelegateProxy?
    private let windowToken = UUID()
    #if PHOS_QA
    private var qaRecorder: WorkspaceQARecorder?
    #endif
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    init(model: WorkspaceWindowModel) {
        self.model = model
        super.init(frame: CGRect(origin: .zero, size: CGSize(width: 1440, height: 900)))
        wantsLayer = true
        mount("canvas", WorkspaceCanvas(session: model.session))
        addSubview(titleDrag)
        mount("browser", WorkspaceBrowserSlotView(model: model), panel: true)
        mount("inspector", WorkspaceInspectorSlotView(model: model), panel: true)
        mount("status", PremiumStatusBar())
        configureTools()
        for (name, group) in [("navigation", navigation), ("viewing", viewing), ("actions", actions), ("rail", rail)] {
            let slot = WorkspaceSurfaceSlot(content: group, tools: true)
            slots[name] = slot; addSubview(slot)
        }
        addSubview(titleBadge)
        modeSwitch.usesExternalGlassTrack = true
        modeSwitch.target = self; modeSwitch.action = #selector(changeWorkspace)
        modeSwitch.setAccessibilityLabel(L10n.tr("工作区布局"))
        modeSwitch.setToolTip("选片工作区：文件夹导航、筛选与快速审片", forSegment: 0)
        modeSwitch.setToolTip("编辑工作区：默认固定照片列表位置，可开启横竖构图自动切换", forSegment: 1)
        modeContainer.wantsLayer = true
        modeContainer.addSubview(modeSwitch)
        let modeSlot = WorkspaceSurfaceSlot(content: modeContainer, tools: true)
        slots["mode"] = modeSlot; addSubview(modeSlot)
        for menu in [viewModeMenu, compareMenu, exportMenu, moreMenu] {
            menu.delegate = self
            menuNeedsUpdate(menu) // A pull-down with only its title item cannot begin tracking.
        }
        model.state.objectWillChange.debounce(for: .milliseconds(1), scheduler: RunLoop.main).sink { [weak self] _ in self?.refresh() }.store(in: &observations)
        model.state.history.objectWillChange.debounce(for: .milliseconds(1), scheduler: RunLoop.main).sink { [weak self] _ in self?.refresh() }.store(in: &observations)
        model.state.inspectorUI.objectWillChange.debounce(for:.milliseconds(1),scheduler:RunLoop.main).sink { [weak self] _ in self?.refresh() }.store(in:&observations)
        model.session.objectWillChange.debounce(for: .milliseconds(1), scheduler: RunLoop.main).sink { [weak self] _ in self?.needsLayout = true; self?.refresh() }.store(in: &observations)
        model.session.$resolvedDock.sink { [weak self] nextDock in
            guard let self,
                  nextDock != self.model.session.resolvedDock,
                  self.model.session.mode == .edit,
                  self.model.session.browserVisible,
                  self.window?.isVisible == true,
                  !self.model.environment.accessibility.reduceMotion else { return }
            if let browserHost = self.contentHosts["browser"], !browserHost.bounds.isEmpty {
                self.pendingDockSnapshot = WorkspaceDockSnapshot.capture(from: browserHost)
            }
            self.needsLayout = true
        }.store(in: &observations)
        model.environment.objectWillChange.debounce(for: .milliseconds(1), scheduler: RunLoop.main).sink { [weak self] _ in self?.refreshMaterials() }.store(in: &observations)
        refreshMaterials(); refresh()
        NotificationCenter.default.publisher(for: AppLanguage.didChange).sink { [weak self] _ in
            self?.refreshLanguage(); self?.refresh()
        }.store(in: &observations)
        NotificationCenter.default.publisher(for: AppTheme.didChange).sink { [weak self] _ in
            self?.refreshTheme()
        }.store(in: &observations)
        NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification).sink { _ in
            LocalizedApplicationMenus.refresh()
        }.store(in: &observations)
        refreshLanguage()
        model.state.resumePreviewWork()
        #if PHOS_QA
        qaRecorder = WorkspaceQARecorder(root: self)
        #endif
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func mount<Content: View>(_ name: String, _ content: Content, panel: Bool = false) {
        let host = WorkspaceTransparentHost(rootView: WorkspaceHostedContent(state: model.state, environment: model.environment, content: content, blocksDuringSync: name != "status", insideGlassSurface: panel))
        host.safeAreaRegions = []; host.sizingOptions = []
        host.wantsLayer = true; host.layer?.backgroundColor = NSColor.clear.cgColor
        contentHosts[name] = host
        if panel {
            let slot = WorkspaceSurfaceSlot(content: host, tools: false)
            slots[name] = slot; addSubview(slot)
        } else { addSubview(host) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        windowObservations.removeAll()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor); self.keyMonitor = nil }
        guard let window else {
            cancelDockTransition()
            if let proxy = windowDelegateProxy, model.window?.delegate === proxy {
                model.window?.delegate = proxy.originalDelegate
            }
            windowDelegateProxy = nil
            model.window = nil; model.router.window = nil; model.selection.window = nil
            WorkspaceCommandHub.shared.unbind(model)
            return
        }
        model.window = window
        model.selection.window = window
        if !(window.delegate is WorkspaceWindowDelegateProxy) {
            let proxy = WorkspaceWindowDelegateProxy(originalDelegate: window.delegate, model: model)
            windowDelegateProxy = proxy
            window.delegate = proxy
        }
        model.state.attachWindow(windowToken)
        TourBoxController.shared.bindActiveWindowModel(model)
        WorkspaceCommandHub.shared.bind(model)
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let consumed = MainActor.assumeIsolated {
                guard let self else { return false }
                let isMainWindowEvent = (event.window === self.window || event.window == nil) && self.window?.isKeyWindow == true
                let isChildPopoverEvent = event.window != nil && event.window !== self.window
                    && event.window?.parent === self.window && event.window?.isKeyWindow == true
                // 第三轮：附着 sheet 中的文本框（如手册搜索、重命名）也要走文本撤销守卫。
                let isAttachedSheetEvent = event.window != nil && event.window === self.window?.attachedSheet
                    && event.window?.isKeyWindow == true
                guard isMainWindowEvent || isChildPopoverEvent || isAttachedSheetEvent else { return false }
                return self.handleKeyDown(event)
            }
            return consumed ? nil : event
        }
        model.router.window = window
        WorkspaceWindowChrome.configure(window)
        window.contentMinSize = WorkspaceLayout.minimumSize
        for notification in [NSWindow.didResizeNotification, NSWindow.willEnterFullScreenNotification, NSWindow.didEnterFullScreenNotification, NSWindow.willExitFullScreenNotification, NSWindow.didExitFullScreenNotification,
                             NSWindow.didChangeScreenNotification, NSWindow.didChangeBackingPropertiesNotification,
                             NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification, NSWindow.didResignKeyNotification, NSWindow.didUpdateNotification,
                             NSWindow.didEndSheetNotification, NSWindow.willCloseNotification] {
            NotificationCenter.default.publisher(for: notification, object: window)
                .receive(on: RunLoop.main).sink { [weak self] _ in
                    guard let self else { return }
                    WorkspaceWindowChrome.positionStandardButtons(in: self)
                    if notification == NSWindow.willCloseNotification {
                        cancelDockTransition()
                        if let proxy = windowDelegateProxy, window.delegate === proxy {
                            window.delegate = proxy.originalDelegate
                        }
                        windowDelegateProxy = nil
                        model.state.detachWindow(windowToken)
                        TourBoxController.shared.unbindWindowModel(model)
                        WorkspaceCommandHub.shared.unbind(model)
                    }
                    if notification == NSWindow.didResignKeyNotification { model.state.temporaryPan = false }
                    if notification == NSWindow.willCloseNotification, let monitor = keyMonitor {
                        NSEvent.removeMonitor(monitor); keyMonitor = nil
                    }
                    if notification == NSWindow.didEndSheetNotification { model.router.handleAttachedSheetEnded() }
                    if notification == NSWindow.didBecomeKeyNotification || notification == NSWindow.didBecomeMainNotification {
                        model.state.workspaceSession = model.session
                        TourBoxController.shared.bindActiveWindowModel(model)
                        WorkspaceCommandHub.shared.bind(model)
                        model.router.resumeLegacyRequests()
                    }
                    if notification != NSWindow.didUpdateNotification { needsLayout = true }
                }.store(in: &windowObservations)
        }
        appearanceObservation = window.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.refreshColors() }
        }
        refreshColors(); needsLayout = true
    }
    /// 第三轮：文本焦点时 ⌘Z / ⇧⌘Z 属于文字编辑（真实 AppKit field editor 的 undoManager），
    /// 不得回退到照片编辑历史，也不依赖编辑菜单是否 enabled（照片历史为空时菜单是禁用的）。
    private func textEditingUndoManager(for event: NSEvent) -> UndoManager? {
        let host = event.window ?? window
        if let editor = host?.firstResponder as? NSTextView { return editor.undoManager }
        if let field = host?.firstResponder as? NSTextField,
           let editor = field.currentEditor() as? NSTextView { return editor.undoManager }
        return nil
    }

    @discardableResult
    func handleKeyDown(_ event: NSEvent) -> Bool {
        let textMods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if event.keyCode == ShortcutKeyBinding.ANSI.z, textMods == .command || textMods == [.command, .shift],
           let manager = textEditingUndoManager(for: event) {
            if textMods == [.command, .shift] {
                if manager.canRedo { manager.redo() }
            } else if manager.canUndo {
                manager.undo()
            }
            return true
        }
        guard window?.attachedSheet == nil, model.router.presented == nil else { return false }
        let state = model.state
        let isChildPopover = event.window != nil && event.window !== window && event.window?.parent === window
        let activeWindow = isChildPopover ? event.window : window
        let responder = activeWindow?.firstResponder
        let isEditingText = responder is NSTextView || responder is NSTextField
        let isModeSegment = responder is WorkspaceModeSegmentButton
        let text = isEditingText || isModeSegment
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let isPeripheralSignal = mods.contains(.control) || ShortcutKeyBinding.isExtendedFunctionKey(event.keyCode)

        // 浮层（如照片信息 / AI 修图 / 预设）作为子窗口成为 KeyWindow 时：未聚焦文本框前仍允许 I / A / Esc / B 直接开关或对比
        if isChildPopover {
            guard !isEditingText else { return false }
            if event.keyCode == 53 {
                if state.inspectorUI.showInformation {
                    state.inspectorUI.showInformation = false
                    return true
                }
                if state.inspectorUI.showPresets {
                    state.previewPresetLive(nil)
                    state.inspectorUI.showPresets = false
                    return true
                }
                if state.showNativeAI {
                    state.previewParamsLive(nil)
                    state.showNativeAI = false
                    return true
                }
                return false
            }
            if mods.isEmpty {
                let ch = event.charactersIgnoringModifiers?.lowercased() ?? ""
                if ch == "i", state.inspectorUI.showInformation {
                    model.perform(.photoInfo)
                    return true
                }
                if ch == "a", state.showNativeAI {
                    state.previewParamsLive(nil)
                    state.showNativeAI = false
                    return true
                }
                if ch == "b", (state.showNativeAI || state.inspectorUI.showPresets),
                   state.shortcutStore.ownsShortcut(.init(keyCode: ShortcutKeyBinding.ANSI.b), for: "workflow.beforeOriginal"),
                   model.enabled(.beforeOriginal) {
                    model.perform(.beforeOriginal)
                    return true
                }
            }
            return false
        }

        if !text, event.keyCode == 53 {
            if model.session.quickReviewActive { model.session.quickReviewActive = false; return true }
            if state.straightenLineToolActive { state.straightenLineToolActive = false; return true }
            if state.cropSession != nil { state.cancelCrop(); return true }
            if state.parameterEdits.token != nil { state.parameterEdits.invalidate(); return true }
            if state.maskDrawingKind != nil || state.pendingBrushCreation { state.cancelMaskDrawing(); return true }
            if state.whiteBalancePicker { state.whiteBalancePicker = false; return true }
            if state.pointColorPicker { state.pointColorPicker = false; return true }
            if state.bokehFocusPicker { state.bokehFocusPicker = false; return true }
            if state.retouchActive { state.retouchActive = false; return true }
            if state.guidedUprightActive { state.guidedUprightActive = false; return true }
            if state.inspectorUI.showInformation { state.inspectorUI.showInformation = false; return true }
            if state.inspectorUI.showPresets { state.previewPresetLive(nil); state.inspectorUI.showPresets = false; return true }
            if state.showNativeAI { state.previewParamsLive(nil); state.showNativeAI = false; return true }
        }
        if !text, (event.keyCode == 51 || event.keyCode == 117),
           !state.syncRunning, state.retouchActive, let selSpotID = state.selectedRetouchSpotID {
            state.removeRetouchSpot(selSpotID)
            return true
        }
        if !text, event.keyCode == 36, state.cropSession != nil { state.finishCrop(); return true }
        if !state.syncRunning, (!isEditingText || isPeripheralSignal) {
            // 1) 鼠标悬停滑块时，↑ / ↓ 直接微调该滑块（优先于列表切图）
            if let hoveredID = state.hoveredParameterID,
               mods.intersection([.command, .control]).isEmpty,
               (event.keyCode == 126 || event.keyCode == 125) {
                let tier = ParameterStepTier.from(modifiers: mods)
                let dir: ParameterAdjustDirection = event.keyCode == 126 ? .increment : .decrement
                if state.parameterNudge.adjust(hoveredID, direction: dir, tier: tier) {
                    return true
                }
            }

            // 2) 自定义参数与外设快捷键表（含 LR 游标 `, / .`、`= / -`、`⌃⌥` 直调、F13–F20 等）
            let modeSegmentArrow = isModeSegment && mods.isEmpty && [123, 124, 125, 126, 115, 119].contains(Int(event.keyCode))
            if !modeSegmentArrow, let hit = state.shortcutStore.resolve(event: event) {
                let repeatable = ShortcutActionCatalog.byID[hit.actionID]?.supportsRepeats ?? false
                if !event.isARepeat || repeatable {
                    if model.dispatchShortcutAction(hit.actionID, tier: hit.tier) {
                        return true
                    }
                }
                if let key = ShortcutKeyBinding(event: event),
                   state.shortcutStore.reservedConflict(for: key, excluding: hit.actionID) != nil {
                    return true
                }
            }
        }
        if !isEditingText, !state.syncRunning, mods == .command {
            let ch = event.charactersIgnoringModifiers?.lowercased() ?? ""
            if ch == "a", model.enabled(.selectAllPhotos) {
                model.perform(.selectAllPhotos)
                return true
            }
            if ch == "d", model.enabled(.deselectAllPhotos) {
                model.perform(.deselectAllPhotos)
                return true
            }
            if ch == "c",
               state.shortcutStore.allowsBuiltinAlias(for: "workflow.copyAdjustments"),
               model.enabled(.copy) {
                model.perform(.copy)
                return true
            }
            if ch == "v",
               state.shortcutStore.allowsBuiltinAlias(for: "workflow.pasteAdjustments") {
                if model.enabled(.pasteAdjustments) {
                    model.perform(.pasteAdjustments)
                    return true
                } else if !state.items.isEmpty, state.cropSession == nil,
                          (state.copiedParams == nil || (!state.selectedPhotos.isEmpty && state.visibleSelectedPhotos.isEmpty && state.hiddenSelectedPhotoCount > 0)) {
                    state.pasteAdjustments()
                    return true
                }
            }
        }
        if !text, !state.syncRunning {
            // 3) 内置默认单键、⌘←/⌘→ 切图与视图开关兜底
            if mods == .command, state.pendingPhotoEditID == nil {
                if event.keyCode == 124 { model.selection.navigate(1); return true }
                if event.keyCode == 123 { model.selection.navigate(-1); return true }
            }
            let ch = event.charactersIgnoringModifiers?.lowercased() ?? ""
            if mods.isEmpty && event.keyCode == 49, model.session.mode == .browse, state.current != nil {
                model.session.quickReviewActive.toggle(); return true
            }
            if mods.isEmpty && (event.keyCode == 36 || event.keyCode == 76),
               model.session.mode == .browse, state.cropSession == nil, state.current != nil {
                return state.editSelection(in: model.session)
            }
            if mods.isEmpty {
                switch ch {
                case "e":
                    if model.session.mode == .browse, state.cropSession == nil, state.current != nil {
                        return state.editSelection(in: model.session)
                    }
                case "z":
                    if model.session.mode == .browse && model.session.quickReviewActive {
                        model.session.quickReviewZoomed.toggle(); return true
                    }
                case "b":
                    if state.shortcutStore.allowsBuiltinAlias(for: "workflow.beforeOriginal"),
                       model.enabled(.beforeOriginal) {
                        model.perform(.beforeOriginal); return true
                    }
                case "m": if model.enabled(.masks) { model.perform(.masks); return true }
                case "k":
                    if state.shortcutStore.allowsBuiltinFallback(for: "mask.addBrush"), model.enabled(.brush) {
                        model.perform(.brush); return true
                    }
                case "o":
                    if state.shortcutStore.allowsBuiltinFallback(for: "mask.toggleOverlay"), model.enabled(.overlay) {
                        model.perform(.overlay); return true
                    }
                case "j": if model.enabled(.clipping) { model.perform(.clipping); return true }
                case "x": if model.enabled(.reject) { model.perform(.reject); return true }
                case "g": if model.enabled(.gridView) { model.perform(.gridView); return true }
                case "c": if model.enabled(.compareView) { model.perform(.compareView); return true }
                case "n": if model.enabled(.surveyView) { model.perform(.surveyView); return true }
                case "r":
                    if state.shortcutStore.allowsBuiltinFallback(for: "workflow.cropToggle"),
                       model.enabled(.crop) {
                        model.perform(.crop); return true
                    }
                case "i":
                    if state.shortcutStore.allowsBuiltinFallback(for: "workflow.photoInfo"),
                       model.enabled(.photoInfo) {
                        model.perform(.photoInfo); return true
                    }
                case "a":
                    if state.source != nil,
                       state.shortcutStore.allowsBuiltinFallback(for: "workflow.aiEdit"),
                       model.enabled(.nativeAIWorkspace) {
                        model.perform(.nativeAIWorkspace); return true
                    }
                case "h": if state.retouchActive { state.showRetouchOverlay.toggle(); return true }
                case "6":
                    if state.shortcutStore.allowsBuiltinFallback(for: "workflow.colorLabelRed"),
                       !state.activeTargetPhotos.isEmpty {
                        state.applyColorLabelToActiveTargets(.red); return true
                    }
                case "7":
                    if state.shortcutStore.allowsBuiltinFallback(for: "workflow.colorLabelYellow"),
                       !state.activeTargetPhotos.isEmpty {
                        state.applyColorLabelToActiveTargets(.yellow); return true
                    }
                case "8":
                    if state.shortcutStore.allowsBuiltinFallback(for: "workflow.colorLabelGreen"),
                       !state.activeTargetPhotos.isEmpty {
                        state.applyColorLabelToActiveTargets(.green); return true
                    }
                case "9":
                    if state.shortcutStore.allowsBuiltinFallback(for: "workflow.colorLabelBlue"),
                       !state.activeTargetPhotos.isEmpty {
                        state.applyColorLabelToActiveTargets(.blue); return true
                    }
                default: break
                }
            } else if mods == .shift, ch == "r", model.enabled(.referenceView) {
                model.perform(.referenceView); return true
            } else if mods == .shift, ch == "s", model.enabled(.softProof) {
                model.perform(.softProof); return true
            } else if mods == [.command, .option], ch == "l" {
                model.perform(.toggleDockPolicy); return true
            } else if mods == [.command, .control], ch == "1" {
                model.perform(.workspaceBrowse); return true
            } else if mods == [.command, .control], ch == "2" {
                model.perform(.workspaceEdit); return true
            }
        }
        return model.selection.handleKey(event, firstResponder: window?.firstResponder)
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); refreshColors() }
    private func refreshColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = WorkspaceTokens.canvasNSColor.cgColor
        }
    }
    private func refreshMaterials() {
        materialMode = model.session.mode
        for (name, slot) in slots {
            slot.refresh(environment: model.environment,
                         floating: name == "browser" || name == "inspector")
        }
        modeSwitch.refreshSurface(options: model.environment.accessibility, disableNativeGlass: model.environment.disableNativeGlass)
        titleBadge.refreshSurface(environment: model.environment)
        for group in [navigation, viewing, actions, rail] {
            group.buttons.forEach { $0.motionReduced = model.environment.accessibility.reduceMotion }
        }
        if model.environment.accessibility.reduceMotion { cancelDockTransition() }
        needsLayout = true
    }
    private func refreshTheme() {
        modeSwitch.refreshSurface(options: model.environment.accessibility, disableNativeGlass: model.environment.disableNativeGlass)
        for group in [navigation, viewing, actions, rail] {
            group.buttons.forEach { $0.refreshTheme() }
        }
        compareChevron.refreshTheme()
        exportChevron.refreshTheme()
        refresh()
    }
    private func refreshLanguage() {
        LocalizedApplicationMenus.refresh()
        DispatchQueue.main.async { LocalizedApplicationMenus.refresh() }
        for group in [navigation, viewing, actions, rail] { group.buttons.forEach { $0.refreshLanguage() } }
        modeSwitch.refreshLanguage()
        viewModePopUp.toolTip = L10n.tr("切换看片视图（单张 / 网格 / 双图 / 多图 / 参考）")
        viewModePopUp.setAccessibilityLabel(L10n.tr("看片视图"))
        compareChevron.toolTip = L10n.tr("更多对比与检视选项")
        compareChevron.setAccessibilityLabel(L10n.tr("更多对比与检视选项"))
        exportChevron.toolTip = L10n.tr("更多导出与旁档选项")
        exportChevron.setAccessibilityLabel(L10n.tr("更多导出与旁档选项"))
        for (index, name) in ["铺满", "适合窗口", "铺满窗口", "跟随布局", "1:1 检查"].enumerated() { zoom.item(at: index)?.title = L10n.tr(name) }
        zoom.item(at: 6)?.title = L10n.tr("切换照片保持倍率与位置")
        zoom.setAccessibilityLabel(L10n.tr("画布观看方式"))
        more.toolTip = L10n.tr("更多操作与外观"); more.setAccessibilityLabel(L10n.tr("更多操作与外观"))
        for menu in [viewModeMenu, compareMenu, exportMenu, moreMenu] { menuNeedsUpdate(menu) }
        refresh()
        needsLayout = true
    }
    func refresh() {
        let modeChanged = (materialMode != model.session.mode)
        let switchedToEdit = (modeChanged && model.session.mode == .edit)
        if modeChanged { materialMode = model.session.mode }
        if switchedToEdit { model.state.upgradeDeferredNeuralPreviewIfNeeded() }
        let s = model.state
        navigation.buttons[0].select(model.session.browserVisible)
        navigation.buttons[1].isEnabled = model.enabled(.undo)
        navigation.buttons[2].isEnabled = model.enabled(.redo)
        viewing.buttons[0].isEnabled = s.previousVisiblePhotoIndex != nil && !s.syncRunning
        viewing.buttons[1].isEnabled = s.nextVisiblePhotoIndex != nil && !s.syncRunning
        let viewSymbol = currentViewModeSymbol()
        viewModePopUp.isEnabled = !s.items.isEmpty && !s.syncRunning
        if let titleItem = viewModeMenu.item(at: 0) {
            titleItem.image = NSImage(systemSymbolName: viewSymbol, accessibilityDescription: L10n.tr("看片视图"))?
                .withSymbolConfiguration(.init(pointSize: 15, weight: .regular))
        }
        viewModePopUp.contentTintColor = s.canvasDisplayMode != .single ? .rfGold : .labelColor
        zoom.isEnabled = s.source != nil && !s.syncRunning
        zoom.item(at: 4)?.isEnabled = s.source != nil && !s.cropMode && !s.syncRunning
        zoom.item(at: 1)?.state = (!s.oneToOne && model.session.viewport.mode == .fit) ? .on : .off
        zoom.item(at: 2)?.state = (!s.oneToOne && model.session.viewport.mode == .fill) ? .on : .off
        zoom.item(at: 3)?.state = (!s.oneToOne && model.session.viewport.mode == .automatic) ? .on : .off
        zoom.item(at: 4)?.state = s.oneToOne ? .on : .off
        zoom.item(at: 6)?.state = model.session.lockViewportOnSwitch ? .on : .off
        let zoomLabel: String = {
            if s.oneToOne { return s.displayFrame?.fullResolution == true ? "100%" : "1:1…" }
            if s.cropMode { return L10n.tr("裁剪") }
            if model.session.viewport.mode == .manual {
                let pct = Int((model.session.viewport.screenPixelsPerEditedPixel * 100).rounded())
                return "\(pct)%"
            }
            return L10n.tr(model.session.viewingTitle)
        }()
        zoom.item(at: 0)?.title = zoomLabel
        modeSwitch.selectedSegment = model.session.mode == .browse ? 0 : 1
        let comparePrimaryActive = s.showBefore || s.splitComparison
        let compareAnyActive = comparePrimaryActive || s.showClippingWarning || s.softProof.enabled
        actions.buttons[0].select(comparePrimaryActive); actions.buttons[0].isEnabled = model.enabled(.beforeOriginal)
        compareChevron.select(compareAnyActive); compareChevron.isEnabled = s.source != nil && !s.syncRunning
        actions.buttons[1].isEnabled = !s.syncRunning
        actions.buttons[2].isEnabled = model.enabled(.smartExport)
        let visSelCount = s.visibleSelectedPhotos.count
        let smartExportTip = s.shouldUseBatchForSmartExport
            ? "\(L10n.tr("导出所选")) \(visSelCount) \(L10n.tr("张")) (⌘E)"
            : L10n.tr("导出当前照片 (⌘E)")
        actions.buttons[2].toolTip = smartExportTip
        actions.buttons[2].setAccessibilityLabel(smartExportTip)
        exportChevron.isEnabled = !s.syncRunning && s.current != nil
        actions.buttons[3].select(model.session.inspectorVisible)
        rail.buttons[0].select(s.cropMode); rail.buttons[0].isEnabled = model.enabled(.crop)
        rail.buttons[1].select(s.whiteBalancePicker); rail.buttons[1].isEnabled = model.enabled(.whiteBalance)
        rail.buttons[2].select(s.retouchActive); rail.buttons[2].isEnabled = model.enabled(.retouchTool)
        rail.buttons[3].select(s.inspectorUI.category == .masks && !s.cropMode); rail.buttons[3].isEnabled = model.enabled(.masks)
        rail.buttons[4].select((s.selectedMask != nil || s.pendingBrushCreation) && s.maskTool != .position && !s.cropMode)
        rail.buttons[4].isEnabled = model.enabled(.brush)
        if lastMaskTool != s.maskTool {
            lastMaskTool = s.maskTool
            let brushDesc = L10n.tr(s.maskTool == .erase ? "局部橡皮擦" : "局部画笔")
            rail.buttons[4].image = NSImage(systemSymbolName: s.maskTool == .erase ? "eraser" : "paintbrush.pointed", accessibilityDescription: brushDesc)?
                .withSymbolConfiguration(.init(pointSize: 15, weight: .regular))
        }
        rail.buttons[5].select(s.guidedUprightActive); rail.buttons[5].isEnabled = model.enabled(.guidedUpright)
        titleBadge.configure(
            text: s.current?.displayName ?? L10n.tr("Phos · 打开文件夹开始编辑"),
            toolTip: s.current?.url.path,
            hasPhoto: s.current != nil
        )
        titleDrag.toolTip = s.current?.url.path
        let quickHide = model.session.mode == .browse && model.session.quickReviewActive
        slots["browser"]?.setDisplayed(model.session.browserVisible && !quickHide)
        slots["inspector"]?.setDisplayed(model.session.inspectorVisible && !quickHide)
        slots["rail"]?.setDisplayed(model.session.mode == .edit && !quickHide)
        slots["navigation"]?.setDisplayed(!quickHide)
        slots["viewing"]?.setDisplayed(!quickHide)
        slots["actions"]?.setDisplayed(!quickHide)
        slots["mode"]?.setDisplayed(!quickHide)
        titleBadge.isHidden = quickHide
        contentHosts["status"]?.isHidden = quickHide
    }
    override func layout() {
        super.layout()
        let isFullScreen = window?.styleMask.contains(.fullScreen) == true
        let layout = WorkspaceLayout.resolve(size: bounds.size, topInset: WorkspaceWindowChrome.topInset(in: self),
                                             browserVisible: model.session.browserVisible, inspectorVisible: model.session.inspectorVisible,
                                             mode: model.session.mode, dock: model.session.resolvedDock,
                                             browserWidth: model.session.browserWidth,
                                             inspectorWidth: model.session.inspectorWidth,
                                             isFullScreen: isFullScreen)
        let shouldAnimateDock = lastLayoutMode == .edit
            && model.session.mode == .edit
            && lastLayoutDock != nil
            && lastLayoutDock != model.session.resolvedDock
            && model.session.browserVisible
            && bounds.size == lastLayoutBoundsSize
            && !lastBrowserFrame.isEmpty
            && !layout.browser.isEmpty
            && lastBrowserFrame != layout.browser
            && window?.isVisible == true
            && !model.environment.accessibility.reduceMotion
        let previousBrowserFrame = lastBrowserFrame
        let targetDock = model.session.resolvedDock

        contentHosts["canvas"]?.frame = layout.canvas
        contentHosts["status"]?.frame = layout.status
        slots["browser"]?.frame = layout.browser; slots["inspector"]?.frame = layout.inspector
        slots["navigation"]?.frame = layout.navigation; slots["viewing"]?.frame = layout.viewing
        slots["actions"]?.frame = layout.actions; slots["rail"]?.frame = layout.rail
        slots["mode"]?.frame = CGRect(x: layout.title.minX, y: layout.title.minY, width: 156, height: WorkspaceLayout.toolHeight)
        modeSwitch.frame = CGRect(x: 0, y: 0, width: 156, height: WorkspaceLayout.toolHeight)
        titleBadge.frame = CGRect(x: layout.title.minX + 168, y: layout.title.minY,
                                  width: max(0, layout.title.width - 168), height: WorkspaceLayout.toolHeight)
        titleDrag.frame = layout.drag
        let inset = WorkspaceWindowChrome.topInset(in: self)
        if model.session.topInset != inset { model.session.topInset = inset }
        let scale = window?.backingScaleFactor ?? 2
        if model.session.backingScale != scale { model.session.backingScale = scale }
        for slot in slots.values { slot.layoutSubtreeIfNeeded() }
        WorkspaceWindowChrome.positionStandardButtons(in: self)

        let snapshot = pendingDockSnapshot
        pendingDockSnapshot = nil
        if shouldAnimateDock, let browserSlot = slots["browser"] {
            startDockTransition(from: previousBrowserFrame, to: layout.browser, snapshot: snapshot, browserSlot: browserSlot)
        } else if bounds.size != lastLayoutBoundsSize || model.session.mode != .edit || !model.session.browserVisible {
            cancelDockTransition()
        } else {
            dockTransition?.frame = bounds
        }

        lastLayoutMode = model.session.mode
        lastLayoutDock = targetDock
        lastBrowserFrame = layout.browser
        lastLayoutBoundsSize = bounds.size
        schedulePanelPreparation()
    }

    private var panelPreparationScheduled = false

    /// Use one-shot observers after the window's layout pass. The default
    /// mode excludes mouse tracking, and the second turn needs no new input.
    private func schedulePanelPreparation() {
        guard window != nil, model.session.panelStage != .all, !panelPreparationScheduled else { return }
        panelPreparationScheduled = true
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue,
                                                           false, Int.max) { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.panelPreparationScheduled = false
                guard let window = self.window, !window.inLiveResize, window.attachedSheet == nil else { return }
                self.model.session.prepareNextPanel()
                self.schedulePanelPreparation()
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .defaultMode)
    }

    private func startDockTransition(from: CGRect, to: CGRect, snapshot: WorkspaceDockSnapshot?, browserSlot: WorkspaceSurfaceSlot) {
        cancelDockTransition()
        let overlay = WorkspaceDockTransitionOverlay(
            rootBounds: bounds,
            from: from,
            to: to,
            snapshot: snapshot,
            environment: model.environment,
            targetSlot: browserSlot
        ) { [weak self, weak browserSlot] in
            self?.dockTransition = nil
            if let browserSlot { browserSlot.alphaValue = browserSlot.displayed ? 1 : 0 }
        }
        addSubview(overlay, positioned: .above, relativeTo: browserSlot)
        dockTransition = overlay
        overlay.start()
    }

    private func cancelDockTransition() {
        pendingDockSnapshot = nil
        dockTransition?.cancel()
        dockTransition = nil
    }
    private func currentViewModeSymbol() -> String {
        let s = model.state
        switch s.canvasDisplayMode {
        case .single: return "photo"
        case .grid: return "square.grid.2x2"
        case .compare: return s.compareSubMode == .survey ? "square.grid.3x2" : "rectangle.split.2x1"
        case .reference: return "pin.square"
        }
    }
    private func configureTools() {
        navigation.add(WorkspaceToolButton("sidebar.left", "显示或隐藏照片浏览器 (⌥⌘1)") { [weak self] in self?.model.session.browserVisible.toggle() })
        navigation.add(WorkspaceToolButton("arrow.uturn.backward", "撤销 (⌘Z)") { [weak self] in self?.model.perform(.undo) })
        navigation.add(WorkspaceToolButton("arrow.uturn.forward", "重做 (⇧⌘Z)") { [weak self] in self?.model.perform(.redo) })

        viewing.add(WorkspaceToolButton("chevron.left", "上一张照片 (←)") { [weak self] in
            self?.model.selection.navigate(-1)
        })
        viewing.add(WorkspaceToolButton("chevron.right", "下一张照片 (→)") { [weak self] in
            self?.model.selection.navigate(1)
        })
        viewModePopUp.isBordered = false
        viewModePopUp.imagePosition = .imageOnly
        viewModePopUp.toolTip = L10n.tr("切换看片视图（单张 / 网格 / 双图 / 多图 / 参考）")
        viewModePopUp.setAccessibilityLabel(L10n.tr("看片视图"))
        viewModePopUp.menu = viewModeMenu
        viewing.addSubview(viewModePopUp)
        zoom.isBordered = false; zoom.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        zoom.menu?.autoenablesItems = false
        zoom.toolTip = L10n.tr("画布缩放与观看方式 (⌘0 / ⌘1)")
        zoom.setAccessibilityLabel(L10n.tr("画布观看方式"))
        for name in ["铺满", "适合窗口", "铺满窗口", "跟随布局", "1:1 检查"] { zoom.addItem(withTitle: name) }
        zoom.menu?.addItem(.separator())
        zoom.addItem(withTitle: L10n.tr("切换照片保持倍率与位置"))
        zoom.target = self; zoom.action = #selector(changeZoom)
        viewing.addSubview(zoom)
        viewing.customLayout = { [weak self] in
            guard let self else { return }
            self.viewing.buttons[0].frame = CGRect(x: 4, y: 4, width: WorkspaceLayout.buttonSide, height: WorkspaceLayout.buttonSide)
            self.viewing.buttons[1].frame = CGRect(x: 36, y: 4, width: WorkspaceLayout.buttonSide, height: WorkspaceLayout.buttonSide)
            self.viewModePopUp.frame = CGRect(x: 68, y: 4, width: 42, height: 28)
            self.zoom.frame = CGRect(x: 112, y: 4, width: 92, height: 28)
        }

        let compareBtn = WorkspaceToolButton("rectangle.lefthalf.inset.filled", "原图与调整后对比 (B)") { [weak self] in self?.model.perform(.beforeOriginal) }
        compareBtn.onRightClick = { [weak self] in self?.compareChevron.performClick(nil) }
        actions.add(compareBtn)
        compareChevron.menu = compareMenu
        actions.addSubview(compareChevron)
        actions.add(WorkspaceToolButton("folder", "打开文件夹 (⌘O)") { [weak self] in self?.model.perform(.openFolder) })
        let exportBtn = WorkspaceToolButton("square.and.arrow.up", "导出当前照片 (⌘E)") { [weak self] in self?.model.perform(.smartExport) }
        exportBtn.onRightClick = { [weak self] in self?.exportChevron.performClick(nil) }
        actions.add(exportBtn)
        exportChevron.menu = exportMenu
        actions.addSubview(exportChevron)
        actions.add(WorkspaceToolButton("sidebar.right", "显示或隐藏调整面板 (⌥⌘2)") { [weak self] in self?.model.session.inspectorVisible.toggle() })
        more.isBordered = false; more.imagePosition = .imageOnly
        more.toolTip = L10n.tr("更多操作与外观"); more.setAccessibilityLabel(L10n.tr("更多操作与外观"))
        (more.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        more.menu = moreMenu; actions.addSubview(more)
        actions.customLayout = { [weak self] in
            guard let self else { return }
            self.actions.buttons[0].frame = CGRect(x: 4, y: 4, width: WorkspaceLayout.buttonSide, height: WorkspaceLayout.buttonSide)
            self.compareChevron.frame = CGRect(x: 32, y: 4, width: 18, height: WorkspaceLayout.buttonSide)
            self.actions.buttons[1].frame = CGRect(x: 56, y: 4, width: WorkspaceLayout.buttonSide, height: WorkspaceLayout.buttonSide)
            self.actions.buttons[2].frame = CGRect(x: 90, y: 4, width: WorkspaceLayout.buttonSide, height: WorkspaceLayout.buttonSide)
            self.exportChevron.frame = CGRect(x: 118, y: 4, width: 18, height: WorkspaceLayout.buttonSide)
            self.actions.buttons[3].frame = CGRect(x: 142, y: 4, width: WorkspaceLayout.buttonSide, height: WorkspaceLayout.buttonSide)
            self.more.frame = CGRect(x: 176, y: 4, width: WorkspaceLayout.buttonSide, height: WorkspaceLayout.buttonSide)
        }

        rail.add(WorkspaceToolButton("crop", "裁剪 (R)") { [weak self] in self?.model.perform(.crop) })
        rail.add(WorkspaceToolButton("eyedropper", "白平衡灰点取样 (W)") { [weak self] in self?.model.perform(.whiteBalance) })
        rail.add(WorkspaceToolButton("bandage", "污点修复与消除 (Q)") { [weak self] in self?.model.perform(.retouchTool) })
        rail.add(WorkspaceToolButton("square.3.layers.3d", "局部蒙版 (M)") { [weak self] in self?.model.perform(.masks) })
        rail.add(WorkspaceToolButton("paintbrush.pointed", "局部画笔 (K)") { [weak self] in self?.model.perform(.brush) })
        rail.add(WorkspaceToolButton("skew", "参考线透视校正") { [weak self] in self?.model.perform(.guidedUpright) })
    }
    @objc private func changeZoom() {
        switch zoom.indexOfSelectedItem {
        case 1: model.perform(.fit)
        case 2: model.state.oneToOne = false; model.session.viewport.mode = .fill; model.state.canvasResetID = UUID()
        case 3: model.state.oneToOne = false; model.session.viewport.mode = .automatic; model.state.canvasResetID = UUID()
        case 4: model.perform(.pixel100)
        case 6: model.session.lockViewportOnSwitch.toggle()
        default: break
        }
        refresh()
    }
    @objc private func changeWorkspace() {
        model.perform(modeSwitch.selectedSegment == 0 ? .workspaceBrowse : .workspaceEdit)
        refresh()
    }
    private func addTitleItem(to menu: NSMenu, title: String, symbol: String, pointSize: CGFloat = 15, weight: NSFont.Weight = .regular) {
        let item = NSMenuItem(title: L10n.tr(title), action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: L10n.tr(title))?
            .withSymbolConfiguration(.init(pointSize: pointSize, weight: weight))
        menu.addItem(item)
    }
    private func item(_ name: String, in menu: NSMenu, enabled: Bool = true, checked: Bool = false,
                      symbol: String? = nil, action: @escaping () -> Void) {
        let item = NSMenuItem(title: name, action: #selector(invokeMenu(_:)), keyEquivalent: "")
        item.target = self; item.isEnabled = enabled; item.state = checked ? .on : .off
        item.representedObject = MenuActionBox(action)
        if let symbol {
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: name)?
                .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
        }
        menu.autoenablesItems = false; menu.addItem(item)
    }
    @objc private func invokeMenu(_ sender: NSMenuItem) {
        (sender.representedObject as? MenuActionBox)?.run()
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === viewModeMenu {
            populateViewModeMenu()
        } else if menu === compareMenu {
            populateCompareMenu()
        } else if menu === exportMenu {
            populateExportMenu()
        } else if menu === moreMenu {
            populateMoreMenu()
        }
    }
    private func populateViewModeMenu() {
        viewModeMenu.removeAllItems()
        let s = model.state
        addTitleItem(to: viewModeMenu, title: "看片视图", symbol: currentViewModeSymbol(), pointSize: 13.5)
        item(L10n.tr("单张视图"), in: viewModeMenu, enabled: true, checked: s.canvasDisplayMode == .single, symbol: "photo") { [weak self] in
            self?.model.perform(.workspaceEdit)
        }
        item(L10n.tr("网格看片视图 (G)"), in: viewModeMenu, enabled: model.enabled(.gridView), checked: s.canvasDisplayMode == .grid, symbol: "square.grid.2x2") { [weak self] in
            self?.model.perform(.gridView)
        }
        item(L10n.tr("双图同步对比 (C)"), in: viewModeMenu, enabled: model.enabled(.compareView), checked: s.canvasDisplayMode == .compare && s.compareSubMode != .survey, symbol: "rectangle.split.2x1") { [weak self] in
            self?.model.perform(.compareView)
        }
        item(L10n.tr("多图同屏选片 (N)"), in: viewModeMenu, enabled: model.enabled(.surveyView), checked: s.canvasDisplayMode == .compare && s.compareSubMode == .survey, symbol: "square.grid.3x2") { [weak self] in
            self?.model.perform(.surveyView)
        }
        item(L10n.tr("参考锁定视图 (⇧R)"), in: viewModeMenu, enabled: model.enabled(.referenceView), checked: s.canvasDisplayMode == .reference, symbol: "pin.square") { [weak self] in
            self?.model.perform(.referenceView)
        }
        viewModeMenu.addItem(.separator())
        viewModeMenu.addItem(.sectionHeader(title: L10n.tr("照片列表停靠")))
        let dockPolicy = model.session.dockPolicy
        for (option, sym) in [(EditBrowserDockPolicy.lockedBottom, "dock.rectangle"), (.lockedLeft, "sidebar.left")] {
            item(L10n.tr(option.title), in: viewModeMenu, enabled: true, checked: dockPolicy == option, symbol: sym) { [weak self] in
                self?.model.finishEditing()
                self?.model.session.dockPolicy = option
            }
        }
        item(L10n.tr(EditBrowserDockPolicy.auto.title), in: viewModeMenu, enabled: true, checked: model.session.isAutoDockEnabled, symbol: "rectangle.2.swap") { [weak self] in
            self?.model.finishEditing()
            self?.model.session.toggleAutoDock()
        }
    }
    private func populateCompareMenu() {
        compareMenu.removeAllItems()
        let s = model.state
        addTitleItem(to: compareMenu, title: "对比与检视", symbol: "chevron.down", pointSize: 8.5, weight: .semibold)
        item(L10n.tr("原图与调整后对比") + " (\(s.shortcutStore.mergedShortcutHint(for: "workflow.beforeOriginal", builtinAlias: "B") ?? L10n.tr("未绑定")))", in: compareMenu, enabled: model.enabled(.beforeOriginal), checked: s.showBefore, symbol: "rectangle.lefthalf.inset.filled") { [weak self] in
            self?.model.perform(.beforeOriginal)
        }
        item(L10n.tr("同几何分割对比 (⌥⌘B)"), in: compareMenu, enabled: model.enabled(.beforeGeometry), checked: s.splitComparison, symbol: "slider.horizontal.below.rectangle") { [weak self] in
            self?.model.perform(.beforeGeometry)
        }
        compareMenu.addItem(.separator())
        item(L10n.tr("高光/暗部溢出警示 (J)"), in: compareMenu, enabled: model.enabled(.clipping), checked: s.showClippingWarning, symbol: "sun.max.trianglebadge.exclamationmark") { [weak self] in
            self?.model.perform(.clipping)
        }
        item(L10n.tr("软打样 (⇧S)"), in: compareMenu, enabled: model.enabled(.softProof), checked: s.softProof.enabled, symbol: "printer") { [weak self] in
            self?.model.perform(.softProof)
        }
        item(L10n.tr("切换 EDR 动态范围"), in: compareMenu, enabled: true, checked: s.edrEnabled, symbol: "sparkles.tv") { [weak self] in
            self?.model.perform(.toggleEDR)
        }
    }
    private func populateExportMenu() {
        exportMenu.removeAllItems()
        let visSelCount = model.state.visibleSelectedPhotos.count
        let primaryTitle = model.state.shouldUseBatchForSmartExport
            ? "\(L10n.tr("导出所选")) \(visSelCount) \(L10n.tr("张"))… (⌘E)"
            : L10n.tr("导出当前照片… (⌘E)")
        addTitleItem(to: exportMenu, title: "导出与共享", symbol: "chevron.down", pointSize: 8.5, weight: .semibold)
        item(primaryTitle, in: exportMenu, enabled: model.enabled(.smartExport), symbol: "square.and.arrow.up") { [weak self] in
            self?.model.perform(.smartExport)
        }
        item(L10n.tr("按上次设置快速导出"), in: exportMenu, enabled: model.enabled(.exportLastSettings), symbol: "bolt.horizontal") { [weak self] in
            self?.model.perform(.exportLastSettings)
        }
        let extSub = NSMenu(title: L10n.tr("在外部编辑器中编辑"))
        let extApps = ExternalEditorStore.discoverInstalledApps()
        let preferredApp = ExternalEditorStore.preferredEditor()
        if let preferredApp {
            item(String(format: L10n.tr("在 %@ 中编辑…"), preferredApp.name) + " (⌥⌘E)", in: extSub, enabled: model.enabled(.editInExternalEditor), symbol: "arrow.up.forward.app") { [weak self] in
                self?.model.finishEditing()
                self?.model.state.editInExternalEditor(app: preferredApp)
            }
            extSub.addItem(.separator())
        }
        for app in extApps {
            item(app.name, in: extSub, enabled: model.enabled(.editInExternalEditor), checked: app.id == preferredApp?.id) { [weak self] in
                self?.model.finishEditing()
                self?.model.state.editInExternalEditor(app: app)
            }
        }
        if !extApps.isEmpty { extSub.addItem(.separator()) }
        item(L10n.tr("选择其他应用…"), in: extSub, enabled: model.enabled(.editInExternalEditor)) { [weak self] in
            self?.model.finishEditing()
            self?.model.state.promptAndChooseExternalEditor()
        }
        let extMenuItem = NSMenuItem(title: L10n.tr("在外部编辑器中编辑"), action: nil, keyEquivalent: "")
        extMenuItem.submenu = extSub
        extMenuItem.isEnabled = model.enabled(.editInExternalEditor)
        exportMenu.addItem(extMenuItem)
        // X04：菜单预测 —— 打开菜单时直接显示「按上次设置」将落盘的目录、格式、尺寸与隐私，和实际导出同源。
        if model.state.source != nil {
            exportMenu.items.last?.toolTip = model.state.lastExportDestinationSummary
        }
        // X01：最近任务入口 —— 直接给上次导出的真实文件名并可一步在访达定位；批量可重开报告。
        if let receipt = model.state.lastExportReceipt {
            item(L10n.tr("最近导出：") + receipt.title, in: exportMenu, enabled: !receipt.files.isEmpty, symbol: "clock.arrow.circlepath") { [weak self] in
                self?.model.state.revealLastExportReceipt()
            }
            exportMenu.items.last?.toolTip = receipt.files.map(\.path).joined(separator: "\n")
        }
        if !model.state.pendingBatchExports.isEmpty {
            let recovery = NSMenu(title: L10n.tr("恢复未完成导出"))
            for entry in model.state.pendingBatchExports {
                item(entry.title, in: recovery, enabled: !model.state.jobRunning && !model.state.metadataWriting
                     && model.state.cropSession == nil, symbol: "arrow.clockwise") { [weak self] in
                    Task { await self?.model.state.reviewBatchRecovery(entry.id) }
                }
            }
            let submenu = NSMenuItem(title: recovery.title, action: nil, keyEquivalent: "")
            submenu.submenu = recovery
            exportMenu.addItem(submenu)
        }
        if model.state.lastBatchExportReport != nil {
            item(L10n.tr("查看上次导出报告…"), in: exportMenu, enabled: true, symbol: "doc.text.magnifyingglass") { [weak self] in
                self?.model.state.showBatchExportReport = true
            }
        }
        exportMenu.addItem(.separator())
        item(L10n.tr("批量导出…"), in: exportMenu, enabled: model.enabled(.batch), symbol: "square.and.arrow.up.on.square") { [weak self] in
            self?.model.perform(.batch)
        }
        item(L10n.tr("导出选片网页…"), in: exportMenu, enabled: model.enabled(.exportProofingGallery), symbol: "globe") { [weak self] in
            self?.model.perform(.exportProofingGallery)
        }
        item(L10n.tr("导入客户选择…"), in: exportMenu, enabled: model.enabled(.importProofingSelection), symbol: "tray.and.arrow.down") { [weak self] in
            self?.model.perform(.importProofingSelection)
        }
        item(L10n.tr("客户回执与备注…"), in: exportMenu, enabled: model.enabled(.clientReceipts), symbol: "heart.text.square") { [weak self] in
            self?.model.perform(.clientReceipts)
        }
        item(L10n.tr("撤销上次客户标绿"), in: exportMenu, enabled: model.enabled(.undoClientMarks), symbol: "arrow.uturn.backward") { [weak self] in
            self?.model.perform(.undoClientMarks)
        }
        item(L10n.tr("导出联系表…"), in: exportMenu, enabled: model.enabled(.exportContactSheet), symbol: "square.grid.3x3") { [weak self] in
            self?.model.perform(.exportContactSheet)
        }
        item(L10n.tr("同步调整… (⇧⌘V)"), in: exportMenu, enabled: model.enabled(.sync), symbol: "arrow.triangle.2.circlepath") { [weak self] in
            self?.model.perform(.sync)
        }
        exportMenu.addItem(.separator())
        item(L10n.tr("导出当前 XMP 旁档"), in: exportMenu, enabled: model.enabled(.exportXMP), symbol: "doc.badge.arrow.up") { [weak self] in
            self?.model.perform(.exportXMP)
        }
        item(L10n.tr("从 XMP 旁档读取"), in: exportMenu, enabled: model.enabled(.importXMP), symbol: "doc.text") { [weak self] in
            self?.model.perform(.importXMP)
        }
    }
    private func populateMoreMenu() {
        moreMenu.removeAllItems()
        addTitleItem(to: moreMenu, title: "更多", symbol: "ellipsis")
        let s = model.state, ready = s.source != nil && !s.syncRunning
        if model.enabled(.cancelJob) {
            item(L10n.tr("取消当前处理"), in: moreMenu, enabled: true) { [weak self] in self?.model.perform(.cancelJob) }
            moreMenu.addItem(.separator())
        }
        // 组 1：批处理与合成
        item(L10n.tr("命名快照…"), in: moreMenu, enabled: model.enabled(.snapshots)) { [weak self] in self?.model.perform(.snapshots) }
        item(L10n.tr("同步调整…"), in: moreMenu, enabled: model.enabled(.sync)) { [weak self] in self?.model.perform(.sync) }
        item(L10n.tr("批量导出…"), in: moreMenu, enabled: model.enabled(.batch)) { [weak self] in self?.model.perform(.batch) }
        item(L10n.tr("多重曝光与全景合成…"), in: moreMenu, enabled: model.enabled(.merge)) { [weak self] in self?.model.perform(.merge) }
        moreMenu.addItem(.separator())
        // 组 2：参数与辅助工具
        item(s.shortcutStore.formattedMenuLabel("复制调整", actionID: "workflow.copyAdjustments", builtinAlias: "⌘C / ⇧⌘C"), in: moreMenu, enabled: model.enabled(.copy)) { [weak self] in self?.model.perform(.copy) }
        let morePasteCount = s.pasteTargetPhotos.count
        let morePasteLabel = s.shortcutStore.formattedMenuLabel("直接粘贴调整", actionID: "workflow.pasteAdjustments", builtinAlias: "⌘V")
        item(morePasteCount > 1 ? "\(morePasteLabel) (\(morePasteCount) \(L10n.tr("张")))" : morePasteLabel, in: moreMenu, enabled: model.enabled(.pasteAdjustments)) { [weak self] in self?.model.perform(.pasteAdjustments) }
        item(L10n.tr("重置全部参数"), in: moreMenu, enabled: model.enabled(.resetAllParams)) { [weak self] in self?.model.perform(.resetAllParams) }
        let presetsMenu = NSMenu(title: L10n.tr("预设"))
        item(L10n.tr("浏览预设…"), in: presetsMenu, enabled: ready) { [weak self] in
            guard let self else { return }
            s.parameterEdits.finishCurrent()
            if self.model.session.mode == .browse {
                self.model.perform(.workspaceEdit)
            }
            self.model.session.inspectorVisible = true
            s.inspectorUI.showPresets = true
        }
        let presetSections = WorkspacePresetPolicy.sections(
            for: s.loadPresets(),
            customGroups: WorkspacePresetGroupStore.load(),
            includeEmptyGroups: false
        )
        for section in presetSections {
            presetsMenu.addItem(.separator())
            if section.isCustomGroup {
                let grpMenu = NSMenu(title: section.title)
                for preset in section.presets {
                    item(preset.name, in: grpMenu, enabled: ready && !s.editingLocked && s.cropSession == nil) { s.applyAdjustmentPreset(preset) }
                }
                let grpItem = NSMenuItem(title: section.title, action: nil, keyEquivalent: "")
                grpItem.submenu = grpMenu
                presetsMenu.addItem(grpItem)
            } else {
                for preset in section.presets {
                    item(preset.builtin ? L10n.tr(preset.name) : preset.name, in: presetsMenu, enabled: ready && !s.editingLocked && s.cropSession == nil) { s.applyAdjustmentPreset(preset) }
                }
            }
        }
        presetsMenu.addItem(.separator())
        item(L10n.tr("保存当前调整为预设…"), in: presetsMenu, enabled: ready) { [weak self] in self?.model.savePreset() }
        let presetItem = NSMenuItem(title: L10n.tr("预设"), action: nil, keyEquivalent: ""); presetItem.submenu = presetsMenu; moreMenu.addItem(presetItem)
        item(L10n.tr("点颜色取样"), in: moreMenu, enabled: model.enabled(.pointColorTool), checked: s.pointColorPicker) { [weak self] in self?.model.perform(.pointColorTool) }
        item(L10n.tr("显示或隐藏当前蒙版"), in: moreMenu, enabled: model.enabled(.overlay), checked: s.showMaskOverlay) { [weak self] in self?.model.perform(.overlay) }
        item(L10n.tr("照片信息… (I)"), in: moreMenu, enabled: model.enabled(.photoInfo)) { [weak self] in
            self?.model.perform(.photoInfo)
        }
        moreMenu.addItem(.separator())
        // 组 3：副本与 XMP 旁档
        let xmpSubmenu = NSMenu(title: L10n.tr("副本与 XMP"))
        item(L10n.tr("创建虚拟副本"), in: xmpSubmenu, enabled: model.enabled(.createVirtualCopy)) { [weak self] in self?.model.perform(.createVirtualCopy) }
        item(L10n.tr("删除虚拟副本"), in: xmpSubmenu, enabled: model.enabled(.deleteVirtualCopy)) { [weak self] in self?.model.perform(.deleteVirtualCopy) }
        item(L10n.tr("恢复最近删除的虚拟副本"), in: xmpSubmenu, enabled: !s.deletedVirtualCopies.isEmpty && !s.editingLocked && !s.syncRunning) { [weak self] in
            self?.model.finishEditing()
            _ = self?.model.state.restoreLastDeletedVirtualCopy()
        }
        xmpSubmenu.addItem(.separator())
        item(L10n.tr("导出当前 XMP 旁档"), in: xmpSubmenu, enabled: model.enabled(.exportXMP)) { [weak self] in self?.model.perform(.exportXMP) }
        item(L10n.tr("从 XMP 旁档读取"), in: xmpSubmenu, enabled: model.enabled(.importXMP)) { [weak self] in self?.model.perform(.importXMP) }
        let xmpBatchMenu = NSMenu(title: L10n.tr("批量导出 XMP 旁档"))
        for scope in XMPBatchExportScope.allCases {
            let count = s.xmpBatchExportItems(for: scope).count
            let excluded = s.xmpVirtualCopyExcludedCount(for: scope)
            let scopeTitle = excluded > 0
                ? "\(L10n.tr(scope.title)) (\(count)) · \(L10n.tr("仅原片，已排除")) \(excluded) \(L10n.tr("个虚拟副本"))"
                : "\(L10n.tr(scope.title)) (\(count)) · \(L10n.tr("仅原片"))"
            item(scopeTitle, in: xmpBatchMenu, enabled: count > 0 && !s.syncRunning) { [weak self] in
                self?.model.finishEditing()
                self?.model.state.startExportFolderXMP(scope: scope)
            }
        }
        let xmpBatchItem = NSMenuItem(title: L10n.tr("批量导出 XMP 旁档"), action: nil, keyEquivalent: "")
        xmpBatchItem.submenu = xmpBatchMenu
        xmpBatchItem.isEnabled = model.enabled(.exportFolderXMP)
        xmpSubmenu.addItem(xmpBatchItem)
        item(L10n.tr("自动写入 XMP 旁档"), in: xmpSubmenu, enabled: model.enabled(.toggleAutoSyncXMP), checked: s.autoSyncXMP) { [weak self] in self?.model.perform(.toggleAutoSyncXMP) }
        let xmpItem = NSMenuItem(title: L10n.tr("副本与 XMP"), action: nil, keyEquivalent: ""); xmpItem.submenu = xmpSubmenu; moreMenu.addItem(xmpItem)
        // 组 4：端侧 AI
        let aiSubmenu = NSMenu(title: L10n.tr("端侧 AI"))
        item(L10n.tr("端侧原生 AI 工作台… (A / ⇧⌘A)"), in: aiSubmenu, enabled: model.enabled(.nativeAIWorkspace)) { [weak self] in self?.model.perform(.nativeAIWorkspace) }
        item(L10n.tr("我的 Agent…"), in: aiSubmenu, enabled: model.enabled(.agentWorkspace)) { [weak self] in self?.model.perform(.agentWorkspace) }
        item(L10n.tr("Qwen 视觉大模型修图…"), in: aiSubmenu, enabled: model.enabled(.qwenAIWorkspace)) { [weak self] in self?.model.perform(.qwenAIWorkspace) }
        item(L10n.tr("参考图智能对色…"), in: aiSubmenu, enabled: model.enabled(.colorMatchTool)) { [weak self] in self?.model.perform(.colorMatchTool) }
        item(L10n.tr(s.cullingRunning ? "取消智能挑片" : "智能挑片分析"), in: aiSubmenu, enabled: model.enabled(.smartCulling)) { [weak self] in self?.model.perform(.smartCulling) }
        item(L10n.tr("端侧 Core ML 模型中心…"), in: aiSubmenu, enabled: model.enabled(.modelHub)) { [weak self] in self?.model.perform(.modelHub) }
        let aiItem = NSMenuItem(title: L10n.tr("端侧 AI"), action: nil, keyEquivalent: ""); aiItem.submenu = aiSubmenu; moreMenu.addItem(aiItem)
        moreMenu.addItem(.separator())
        // 组 5：外设与交互式使用手册
        item(L10n.tr("快捷键与外设映射…"), in: moreMenu, enabled: true) { [weak self] in self?.model.perform(.shortcutCustomization) }
        let tbTitle = TourBoxController.shared.connectionState.isConnected
            ? L10n.tr("TourBox 外设连接与表格映射…") + " ●"
            : L10n.tr("TourBox 外设连接与表格映射…")
        item(tbTitle, in: moreMenu, enabled: true) { [weak self] in self?.model.perform(.tourBoxSettings) }
        item(L10n.tr("Phos 交互式使用手册…"), in: moreMenu, enabled: true) { [weak self] in self?.model.perform(.userManual) }
        moreMenu.addItem(.separator())
        // 组 6：外观与面板宽度
        let appearance = NSMenu(title: L10n.tr("外观"))
        for (name, value) in [("跟随系统", "system"), ("浅色", "light"), ("深色", "dark")] {
            item(L10n.tr(name), in: appearance, checked: (UserDefaults.standard.string(forKey: "rf.appearance") ?? "system") == value) {
                UserDefaults.standard.set(value, forKey: "rf.appearance")
            }
        }
        let appearanceItem = NSMenuItem(title: L10n.tr("外观"), action: nil, keyEquivalent: ""); appearanceItem.submenu = appearance; moreMenu.addItem(appearanceItem)
        item(L10n.tr("主题颜色与外观… (⌘,)"), in: moreMenu) { [weak self] in
            self?.model.perform(.themeCustomization)
        }
        let widths = NSMenu(title: L10n.tr("面板宽度"))
        for width: CGFloat in [196, 212, 240, 260] {
            item(L10n.tr("照片列表 \(Int(width))"), in: widths, checked: model.session.browserWidth == width) { [weak self] in self?.model.session.browserWidth = width }
        }
        widths.addItem(.separator())
        for width: CGFloat in [248, 264, 304] {
            item(L10n.tr("调整面板 \(Int(width))"), in: widths, checked: model.session.inspectorWidth == width) { [weak self] in self?.model.session.inspectorWidth = width }
        }
        let widthsItem = NSMenuItem(title: L10n.tr("面板宽度"), action: nil, keyEquivalent: ""); widthsItem.submenu = widths; moreMenu.addItem(widthsItem)
        #if PHOS_QA
        let qa = NSMenu(title: L10n.tr("QA辅助功能"))
        for (label, value) in [("系统", "system"), ("减少透明度", "reduceTransparency"), ("增强对比度", "increaseContrast"), ("减少动态效果", "reduceMotion")] {
            item(label, in: qa) { [weak self] in self?.model.environment.setQAAccessibilityMode(value) }
        }
        item(L10n.tr("R5性能检查"), in: moreMenu) { [weak self] in guard let self else { return }; Task { await WorkspaceReviewBench.run(root: self) } }
        let qaItem = NSMenuItem(title: L10n.tr("QA辅助功能"), action: nil, keyEquivalent: ""); qaItem.submenu = qa; moreMenu.addItem(qaItem)
        #endif
        item(L10n.tr("检查更新…"), in: moreMenu) { s.checkForUpdates(silent: false) }
        if let update = s.availableUpdate { item(L10n.tr("下载新版本 \(update.version)…"), in: moreMenu) { s.showUpdateResult = true } }
    }

    /// Real hierarchy diagnostics shared by lifecycle tests and the opt-in QA recorder.
    var shellDiagnostics: [String: Any] {
        let groups = [navigation, viewing, actions, rail]
        return ["entry": "WorkspaceWindow", "rootID": String(describing: ObjectIdentifier(self)),
                "appStateID": String(describing: ObjectIdentifier(model.state)),
                "contentHostIDs": contentHosts.mapValues { String(describing: ObjectIdentifier($0)) },
                "contentHostFrames": contentHosts.mapValues { NSStringFromRect($0.convert($0.bounds, to: self)) },
                "slotFrames": slots.mapValues { NSStringFromRect($0.frame) },
                "canvasHostCount": contentHosts.keys.filter { $0 == "canvas" }.count,
                "moreMenuItemCount": moreMenu.items.count,
                "railButtonCount": rail.buttons.count,
                "railMaxY": Double(rail.buttons.map(\.frame.maxY).max() ?? 0),
                "oneToOneMenuEnabled": zoom.item(at: 4)?.isEnabled ?? false,
                "workspaceMode": model.session.mode.rawValue,
                "dockPolicy": model.session.dockPolicy.rawValue,
                "resolvedDock": model.session.resolvedDock.rawValue,
                "viewingMode": model.session.viewingTitle,
                "workCounters": model.state.workMetrics.snapshot,
                "thumbnailCacheCount": model.state.thumbnailCacheCount,
                "thumbnailActiveCount": model.state.thumbnailActiveCount,
                "browserVisible": model.session.browserVisible, "inspectorVisible": model.session.inspectorVisible,
                "buttons": groups.flatMap { group in group.buttons.map { button in
                    ["title": button.toolTip ?? "", "frame": NSStringFromRect(button.convert(button.bounds, to: self)),
                     "localFrame": NSStringFromRect(button.frame), "enabled": button.isEnabled] as [String: Any]
                } }]
    }
}
