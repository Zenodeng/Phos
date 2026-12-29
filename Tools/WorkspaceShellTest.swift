import AppKit
import SwiftUI
import CoreImage

@MainActor
private final class DragProbeWindow: NSWindow {
    var requests = 0
    override func performDrag(with event: NSEvent) { requests += 1 }
}

@MainActor
private func checkNativeTitleDrag() -> Bool {
    let window = DragProbeWindow(contentRect: CGRect(x: 80, y: 90, width: 400, height: 160),
                                 styleMask: [.titled, .closable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    WorkspaceWindowChrome.configure(window)
    let strip = WorkspaceTitlebarDragView(frame: NSRect(x: 0, y: 110, width: 400, height: 50))
    window.contentView!.addSubview(strip)
    func event(_ type: NSEvent.EventType, _ x: CGFloat) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 130), modifierFlags: [],
                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                           context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    }
    strip.mouseDown(with: event(.leftMouseDown, 75))
    // Simulate AppKit having moved the window before delayed local drag events arrive.
    window.setFrameOrigin(NSPoint(x: 130, y: 100))
    let systemFrame = window.frame
    var stable = true
    for x: CGFloat in [100, 62, 80, 77, 75] {
        strip.mouseDragged(with: event(.leftMouseDragged, x))
        stable = stable && window.frame == systemFrame
    }
    strip.mouseUp(with: event(.leftMouseUp, 75))
    return stable && window.requests == 1 && strip.nativeDragRequestCount == 1
        && !window.isMovableByWindowBackground
}

@MainActor
private func tintTrackMatchesRender() -> Bool {
    let gray = CIImage(color: CIColor(red: 0.48, green: 0.48, blue: 0.48))
        .cropped(to: CGRect(x: 0, y: 0, width: 64, height: 64))
    // Negative = magenta, positive = green. Compare the actual pipeline to both
    // endpoint swatches rather than testing only their numeric order.
    for tint: Double in [-100, 100] {
        var params = EditParams()
        params.tint = tint
        let output = Engine.render(gray, params, useStageCache: false)
        var pixel = [UInt8](repeating: 0, count: 4)
        Engine.ctx.render(output, toBitmap: &pixel, rowBytes: 4,
                          bounds: CGRect(x: 32, y: 32, width: 1, height: 1),
                          format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        let green = 2 * Int(pixel[1]) - Int(pixel[0]) - Int(pixel[2])
        guard abs(green) > 10, (green > 0) == (tint > 0) else { return false }
        for dark in [false, true] {
            guard let colors = SliderRow.trackGradientColors(for: .tint, dark: dark), colors.count == 3,
                  let swatch = NSColor(colors[tint < 0 ? 0 : 2]).usingColorSpace(.sRGB) else { return false }
            let trackGreen = 2 * swatch.greenComponent - swatch.redComponent - swatch.blueComponent
            guard CGFloat(green) * trackGreen > 0 else { return false }
        }
    }
    return true
}

#if !PHOS_WORKSPACE_SUITE
@main
#endif
struct WorkspaceShellTest {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        var checks = 0
        func check(_ condition: @autoclosure () -> Bool, _ name: String) {
            guard condition() else { FileHandle.standardError.write(Data("FAIL: \(name)\n".utf8)); exit(1) }
            checks += 1
            print("PASS: \(name)")
            fflush(stdout)
        }
        check(checkNativeTitleDrag(), "title drag is owned by AppKit even when queued drag events arrive")
        check(tintTrackMatchesRender(), "light and dark tint tracks match rendered negative and positive gray patches")
        var layoutCases = 0
        for size in [CGSize(width: 1200, height: 780), CGSize(width: 1440, height: 900), CGSize(width: 1728, height: 1117)] {
            for inset: CGFloat in [0, 32] {
                for browser in [false, true] { for inspector in [false, true] {
                    let l = WorkspaceLayout.resolve(size: size, topInset: inset, browserVisible: browser, inspectorVisible: inspector)
                    precondition(l.safeCanvas.width >= 560 && l.safeCanvas.height > 0)
                    precondition(!l.navigation.intersects(l.viewing) && !l.viewing.intersects(l.title) && !l.title.intersects(l.actions))
                    precondition(l.navigation.minX >= 80 && abs(l.navigation.midY - (inset + 30)) < 0.5)
                    precondition(!l.inspector.intersects(l.rail) && !l.rail.intersects(l.actions))
                    if browser { precondition(!l.safeCanvas.intersects(l.browser)) }
                    if inspector { precondition(!l.safeCanvas.intersects(l.inspector)) }
                    precondition(l.status.maxY == size.height && l.browser.maxY < l.status.minY)
                    for i in 0..<5 {
                        let b = WorkspaceLayout.buttonFrame(i)
                        precondition(b.size == CGSize(width: 28, height: 28) && abs(b.midY - 18) <= 0.5)
                        let r = WorkspaceLayout.buttonFrame(i, vertical: true)
                        precondition(abs(r.midX - 18) <= 0.5 && r.maxY <= l.rail.height)
                    }
                    layoutCases += 1
                } }
            }
        }
        check(layoutCases == 24, "24 size / safe area / visibility layouts have safe canvas, disjoint chrome and centered buttons")

        let s = AppState()
        let firstRouter = WorkspaceSheetRouter(state: s)
        let otherWindowRouter = WorkspaceSheetRouter(state: s)
        s.showExport = true
        try await Task.sleep(nanoseconds: 100_000_000)
        let router = firstRouter.presented != nil ? firstRouter : otherWindowRouter
        let idleRouter = router === firstRouter ? otherWindowRouter : firstRouter
        s.showSync = true; s.workflowError = "Test error"
        try await Task.sleep(nanoseconds: 100_000_000)
        check(router.presented == .export && router.pending == [.sync, .error], "legacy requests serialize to one window presentation")
        check(idleRouter.presented == nil && idleRouter.pending.isEmpty, "shared AppState flags do not duplicate sheets across window routers")
        router.request(.export); router.request(.sync)
        check(router.pending == [.sync, .error], "duplicate active and queued requests are coalesced")
        router.beginDismissal(); router.didDismiss()
        try await Task.sleep(nanoseconds: 100_000_000)
        check(!s.showExport && router.presented == .sync, "dismiss resets the originating flag before presenting the next sheet")
        router.beginDismissal(); router.didDismiss()
        try await Task.sleep(nanoseconds: 100_000_000)
        check(router.presented == .error && router.errorMessage == "Test error", "errors raised under a sheet remain accessible")
        router.beginDismissal(); router.didDismiss()
        check(router.presented == nil && s.workflowError == nil && !s.showSync, "cancel drains the router without stale business flags")
        router.nativePanelOpen = true
        router.request(.export)
        router.resumePending()
        check(router.presented == nil && router.pending == [.export], "application-modal native panels queue workspace requests")
        router.nativePanelOpen = false
        router.resumePending()
        check(router.presented == .export && router.pending.isEmpty, "closing a native modal panel resumes the queued workspace presentation")
        router.beginDismissal(); router.didDismiss()
        s.showUserManual = true
        try await Task.sleep(nanoseconds: 100_000_000)
        let manualRouter = firstRouter.presented == .userManual ? firstRouter : otherWindowRouter
        let manualIdle = manualRouter === firstRouter ? otherWindowRouter : firstRouter
        check(manualRouter.presented == .userManual && manualIdle.presented == nil, "showUserManual presents the interactive manual sheet")
        manualRouter.beginDismissal(); manualRouter.didDismiss()
        check(!s.showUserManual && manualRouter.presented == nil, "dismissing userManual resets showUserManual flag")

        firstRouter.request(.update); firstRouter.request(.export)
        otherWindowRouter.request(.shortcuts)
        check(firstRouter.presented == .update && firstRouter.pending == [.export] && otherWindowRouter.presented == .shortcuts,
              "both routers hold presented and queued sheets before termination")
        WorkspaceSheetRouter.dismissAllForTermination()
        check(firstRouter.presented == nil && firstRouter.pending.isEmpty &&
              otherWindowRouter.presented == nil && otherWindowRouter.pending.isEmpty,
              "dismissAllForTermination clears presented and pending sheets across active routers")
        firstRouter.didDismiss(); otherWindowRouter.didDismiss()

        let model = WorkspaceWindowModel(state: s, session: WorkspaceSessionState(persist: false))
        let root = WorkspaceRootView(model: model)
        let window = NSWindow(contentRect: CGRect(x: 100, y: 100, width: 1440, height: 900),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.contentView = root
        root.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 150_000_000)
        let identities = root.contentHosts.mapValues(ObjectIdentifier.init)
        let originalParams = s.params, history = s.history.stack, index = s.history.index
        for i in 0..<20 {
            model.session.browserVisible = i % 2 == 0; model.session.inspectorVisible = i % 3 == 0
            root.frame.size = i % 2 == 0 ? CGSize(width: 1200, height: 780) : CGSize(width: 1440, height: 900)
            root.refresh(); root.layoutSubtreeIfNeeded()
        }
        check(model.state === s && root.model === model, "root and commands use the same injected AppState")
        let moreCount = root.shellDiagnostics["moreMenuItemCount"] as? Int ?? 0
        check(moreCount > 8 && moreCount < 32, "slimmed native command menu is populated into concise groups (\(moreCount) items)")
        let railCount = root.shellDiagnostics["railButtonCount"] as? Int ?? 0
        let railMaxY = root.shellDiagnostics["railMaxY"] as? Double ?? 999
        check(railCount == 6 && railMaxY <= 196, "vertical tool rail keeps all 6 canvas tools within 196pt height")
        check(root.contentHosts.mapValues(ObjectIdentifier.init) == identities && identities.count == 4,
              "20 visibility and resize cycles retain all four hosts including the sole CanvasPane")
        check(s.params == originalParams && s.history.stack == history && s.history.index == index && s.source == nil,
              "presentation-only changes preserve photo / parameters / history and do not manufacture a source")
        model.session.browserVisible = true; model.session.inspectorVisible = true
        root.refresh(); root.layoutSubtreeIfNeeded()
        check(root.hitTest(root.convert(NSPoint(x: 750, y: 30), to: root.superview)) is WorkspaceTitlebarDragView,
              "empty title region reaches native drag handler")
        check(root.hitTest(root.convert(NSPoint(x: 90, y: 14), to: root.superview)) is WorkspaceTitlebarDragView,
              "empty glass tool padding passes through to the title drag strip")
        check(root.hitTest(root.convert(NSPoint(x: 106, y: 30), to: root.superview)) is NSButton,
              "real tool buttons retain input while surrounding glass passes through")
        let lights = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { window.standardWindowButton($0) }
        check(lights.count == 3 && lights.allSatisfy { abs($0.convert($0.bounds, to: root).midY - 30) <= 0.5 }, "real standard window controls share the tool centerline")

        let field = NSTextField(string: "1.23456789")
        let slot = WorkspaceSurfaceSlot(content: field, tools: true)
        slot.frame = CGRect(x: 500, y: 200, width: 200, height: 36)
        root.addSubview(slot)
        let native = WorkspaceEnvironment(), solid = WorkspaceEnvironment(forcedAccessibility: "reduceTransparency")
        slot.refresh(environment: native); slot.layoutSubtreeIfNeeded()
        window.makeFirstResponder(field)
        let responder = window.firstResponder
        let editor = responder as? NSTextView
        editor?.string = "-2.75"; editor?.setSelectedRange(NSRange(location: 2, length: 2))
        slot.setDisplayed(false); slot.refresh(environment: solid); slot.layoutSubtreeIfNeeded()
        slot.setDisplayed(true); slot.refresh(environment: native); slot.layoutSubtreeIfNeeded()
        check(window.firstResponder === responder && field.superview === slot && slot.content === field,
              "material and visibility changes retain content parent and firstResponder")
        check(editor != nil && editor?.string == "-2.75" && editor?.selectedRange() == NSRange(location: 2, length: 2),
              "uncommitted field editor text and selection survive carrier replacement")
        slot.refresh(environment: solid); slot.layoutSubtreeIfNeeded()
        func effects(_ v: NSView) -> Int {
            let hit: Int
            if #available(macOS 26.0, *) {
                hit = (v is NSVisualEffectView || v is NSGlassEffectView) ? 1 : 0
            } else {
                hit = (v is NSVisualEffectView) ? 1 : 0
            }
            return hit + v.subviews.reduce(0) { $0 + effects($1) }
        }
        check(effects(slot) == 0, "solid carrier removes native effect objects without unmounting content")
        func glassViews(_ view: NSView) -> Int {
            let hit: Int
            if #available(macOS 26.0, *) {
                hit = view is NSGlassEffectView ? 1 : 0
            } else {
                hit = 0
            }
            return hit + view.subviews.reduce(0) { $0 + glassViews($1) }
        }
        let panelHosts = [root.contentHosts["browser"]!, root.contentHosts["inspector"]!]
        let panelParents = panelHosts.map { $0.superview! }
        model.session.mode = .edit; model.session.dockPolicy = .lockedLeft; root.refresh(); root.layoutSubtreeIfNeeded()
        let nativeExpected = WorkspaceMaterialPolicy(mode: .native, accessibility: model.environment.accessibility,
            disableNativeGlass: model.environment.disableNativeGlass).tools == .nativeGlass
        check(panelParents.allSatisfy { glassViews($0) == (nativeExpected ? 1 : 0) },
              "edit sidebars use native glass carriers when transparency is available")
        model.session.dockPolicy = .lockedBottom; root.refresh(); root.layoutSubtreeIfNeeded()
        check(panelParents.allSatisfy { glassViews($0) == (nativeExpected ? 1 : 0) }
              && zip(panelHosts, panelParents).allSatisfy { $0.superview === $1 },
              "bottom filmstrip shares glass sidebars without replacing or reparenting their contents")
        let slotFrames = root.shellDiagnostics["slotFrames"] as? [String: String] ?? [:]
        let modeRect = slotFrames["mode"].map(NSRectFromString) ?? .zero
        let modeSlot = root.subviews.first { $0 is WorkspaceSurfaceSlot && $0.frame == modeRect }
        check(modeSlot != nil && glassViews(modeSlot!) == (nativeExpected ? 1 : 0),
              "A/B mode switch sits inside a single-layer Liquid Glass toolbar slot")
        let panelField = NSTextField(string: "draft")
        let floating = WorkspaceSurfaceSlot(content: panelField, tools: false)
        floating.frame = CGRect(x: 500, y: 250, width: 200, height: 100); root.addSubview(floating)
        floating.refresh(environment: native, floating: true); window.makeFirstResponder(panelField)
        let panelEditor = window.firstResponder
        floating.refresh(environment: solid, floating: true)
        check(effects(floating) == 0 && panelField.superview === floating && window.firstResponder === panelEditor,
              "floating sidebar transparency fallback keeps the active native field editor")
        let feedback = WorkspaceToolButton("checkmark", "feedback-test", action: {})
        feedback.frame = CGRect(x: 400, y: 100, width: 28, height: 28); root.addSubview(feedback)
        let hitFrame = feedback.frame
        feedback.animateFeedback(1.06)
        check((feedback.layer?.animation(forKey: "glassFeedback") != nil) == !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
              && feedback.frame == hitFrame, "native glass button feedback preserves its exact hit frame")
        feedback.motionReduced = true
        check(feedback.layer?.animation(forKey: "glassFeedback") == nil,
              "Reduce Motion immediately cancels native tool button feedback")
        feedback.motionReduced = false; feedback.isEnabled = false; feedback.animateFeedback(1.06)
        check(feedback.layer?.animation(forKey: "glassFeedback") == nil,
              "disabled native action buttons never start interaction animations")
        let precision = -43.88451206140351
        check(!SliderRoundTripPolicy.isEdit(precision.nextDown, current: precision, range: -100...100)
              && SliderRoundTripPolicy.isEdit(precision + 0.0001, current: precision, range: -100...100),
              "native slider round-trip noise is ignored while real fine edits remain available")
        s.source = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 32, height: 32))
        var precise = s.params; precise.highlights = precision; precise.shadows = 27.60784313725491
        s.params = precise; root.refresh(); root.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 150_000_000)
        check(s.params == precise, "mounting the real Inspector preserves untouched high-precision parameters")
        s.cropMode = true; root.refresh()
        let cropDisabled = root.shellDiagnostics["oneToOneMenuEnabled"] as? Bool == false
        s.cropMode = false; root.refresh()
        check(cropDisabled && root.shellDiagnostics["oneToOneMenuEnabled"] as? Bool == true,
              "viewing menu preserves the existing 1:1 exclusion during crop and restores it afterward")
        let browserState = AppState()
        browserState.items = (0..<12).map { PhotoItem(url: URL(fileURLWithPath: "/tmp/phos-shrink-\($0).png")) }
        let browserModel = WorkspaceWindowModel(state: browserState, session: WorkspaceSessionState(persist: false))
        let browserView = WorkspaceBrowserView(model: browserModel)
        let browserWindow = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 600),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        browserWindow.contentView = browserView
        for dockPolicy in [EditBrowserDockPolicy.lockedLeft, .lockedBottom] {
            browserModel.session.mode = .edit
            browserModel.session.dockPolicy = dockPolicy
            browserState.items = (0..<12).map { PhotoItem(url: URL(fileURLWithPath: "/tmp/phos-shrink-\($0).png")) }
            browserView.refresh()
            browserView.frame = CGRect(x: 0, y: 0, width: 320, height: 600)
            browserView.layoutSubtreeIfNeeded()
            // 模拟切到更小目录时 indices 尚未过 1ms debounce 前同步重布局
            browserState.items = (0..<3).map { PhotoItem(url: URL(fileURLWithPath: "/tmp/phos-demo-\($0).png")) }
            browserView.needsLayout = true
            browserView.layoutSubtreeIfNeeded()
        }
        browserWindow.contentView = nil
        check(true, "shrinking AppState.items before 1ms browser debounce survives synchronous list and filmstrip layout")
        window.makeFirstResponder(nil); window.contentView = nil
        let report: [String: Any] = ["status": "passed", "checks": checks, "layoutCases": layoutCases,
                                    "retainedHosts": identities.count, "visibilityCycles": 20]
        if CommandLine.arguments.count > 1 {
            try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                .write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
        }
        print("PASS workspace shell: \(checks) checks, \(layoutCases) layouts")
    }
}
