import AppKit
import SwiftUI

enum CanvasScrollAction: Equatable {
    case none
    case zoom(factor: CGFloat)
    case pan(delta: CGSize)
}

enum CanvasScrollPolicy {
    static func resolveScrollWheel(
        deltaX: CGFloat,
        deltaY: CGFloat,
        hasPreciseDeltas: Bool,
        modifiers: NSEvent.ModifierFlags,
        canPan: Bool
    ) -> CanvasScrollAction {
        let zoomModifiers = modifiers.intersection([.shift, .option, .command])
        if !zoomModifiers.isEmpty {
            // macOS 在按住 Shift 滚动鼠标滚轮（及部分触控板手势）时会将纵向滚轮转换为 scrollingDeltaX
            let rawDelta = abs(deltaY) >= abs(deltaX) ? deltaY : deltaX
            guard abs(rawDelta) > 1e-6 else { return .none }
            let sensitivity: CGFloat = hasPreciseDeltas ? 0.005 : 0.06
            let factor = exp(rawDelta * sensitivity)
            guard factor.isFinite, factor > 0 else { return .none }
            return .zoom(factor: factor)
        }
        if canPan, (abs(deltaX) > 1e-6 || abs(deltaY) > 1e-6) {
            let scale: CGFloat = hasPreciseDeltas ? 1.0 : 18.0
            return .pan(delta: CGSize(width: deltaX * scale, height: deltaY * scale))
        }
        return .none
    }

    static func resolveMagnify(magnification: CGFloat) -> CanvasScrollAction {
        guard magnification.isFinite, abs(magnification) > 1e-6 else { return .none }
        return .zoom(factor: max(0.1, 1 + magnification))
    }
}

/// Input is scoped to the visible canvas. Text editors and sheets keep their own keys.
struct WorkspaceCanvasInput: NSViewRepresentable {
    let state: AppState
    let safeRect: CGRect
    var isActive: Bool = true
    var canPanByScroll: Bool = false
    var panCursorActive: Bool = false
    var panCursorDragging: Bool = false
    var crosshairCursorActive: Bool = false
    let zoom: (CGFloat, CGPoint) -> Void
    var pan: (CGSize) -> Void = { _ in }
    func makeNSView(context: Context) -> CanvasInputView { CanvasInputView() }
    func updateNSView(_ v: CanvasInputView, context: Context) {
        v.state = state
        v.setActive(isActive)
        v.syncCurrentPhotoID(state.current?.id)
        v.safeRect = safeRect
        v.canPanByScroll = canPanByScroll
        v.panCursorActive = panCursorActive
        v.panCursorDragging = panCursorDragging
        v.crosshairCursorActive = crosshairCursorActive
        v.zoom = zoom
        v.pan = pan
        v.syncHandCursorFromCurrentMouse()
    }
}
@MainActor final class CanvasInputView: NSView {
    weak var state: AppState?
    private(set) var isActive = true
    var safeRect = CGRect.zero
    var canPanByScroll = false
    var panCursorActive = false
    var panCursorDragging = false
    var crosshairCursorActive = false
    var zoom: ((CGFloat, CGPoint) -> Void)?
    var pan: ((CGSize) -> Void)?
    private var monitor: Any?
    private var suppressMomentumPan = false
    private var lastPhotoID: UUID?
    private var lastCursorKind = 0 // 0 = arrow/none, 1 = openHand, 2 = closedHand, 3 = crosshair
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    func setActive(_ active: Bool) {
        guard isActive != active else { return }
        isActive = active
        if !active {
            if state?.temporaryPan == true {
                state?.temporaryPan = false
            }
            resetHandCursorIfNeeded()
        }
    }
    func syncCurrentPhotoID(_ id: UUID?) {
        if lastPhotoID != id {
            lastPhotoID = id
            suppressMomentumPan = true
        }
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        state?.temporaryPan = false
        suppressMomentumPan = false
        lastPhotoID = state?.current?.id
        resetHandCursorIfNeeded()
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .mouseMoved, .leftMouseDragged, .leftMouseUp, .scrollWheel, .magnify, .keyDown, .keyUp]
        ) { [weak self] event in
            let consumed = MainActor.assumeIsolated {
                guard let self else { return false }
                return self.handle(event) == nil
            }
            return consumed ? nil : event
        }
    }
    private func resetHandCursorIfNeeded() {
        if lastCursorKind != 0 {
            lastCursorKind = 0
            NSCursor.arrow.set()
        }
    }
    func syncHandCursorFromCurrentMouse() {
        guard let window else { resetHandCursorIfNeeded(); return }
        let p = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        syncHandCursor(forLocalPoint: p)
    }
    private func syncHandCursor(forLocalPoint p: NSPoint) {
        guard isActive else {
            resetHandCursorIfNeeded()
            return
        }
        guard let window, window.isVisible, window.isKeyWindow, window.attachedSheet == nil, let state,
              !(window.firstResponder is NSTextView), !(window.firstResponder is NSTextField),
              state.current != nil, (panCursorActive || panCursorDragging || crosshairCursorActive) else {
            resetHandCursorIfNeeded()
            return
        }
        guard panCursorDragging || safeRect.contains(p) else {
            resetHandCursorIfNeeded()
            return
        }
        if panCursorDragging {
            NSCursor.closedHand.set()
            lastCursorKind = 2
        } else if panCursorActive {
            if lastCursorKind != 1 { NSCursor.openHand.set() }
            lastCursorKind = 1
        } else if crosshairCursorActive {
            if lastCursorKind != 3 { NSCursor.crosshair.set() }
            lastCursorKind = 3
        } else {
            resetHandCursorIfNeeded()
        }
    }
    private func handle(_ event:NSEvent) -> NSEvent? {
        guard isActive else {
            resetHandCursorIfNeeded()
            return event
        }
        guard let window, event.window === window, window.isKeyWindow, window.attachedSheet == nil, let state else {
            resetHandCursorIfNeeded()
            return event
        }
        syncCurrentPhotoID(state.current?.id)
        if event.type == .keyUp, event.keyCode == 49, state.temporaryPan {
            state.temporaryPan = false
            syncHandCursorFromCurrentMouse()
            return nil
        }
        let isMouseEvent = [.leftMouseDown, .mouseMoved, .leftMouseDragged, .leftMouseUp].contains(event.type)
        let p = isMouseEvent
            ? convert(event.locationInWindow, from: nil)
            : convert(window.mouseLocationOutsideOfEventStream, from: nil)

        if event.type == .leftMouseDown {
            if safeRect.contains(p),
               (window.firstResponder is NSTextView || window.firstResponder is NSTextField) {
                window.makeFirstResponder(nil)
            }
            syncHandCursor(forLocalPoint: p)
            return event
        }
        if event.type == .mouseMoved || event.type == .leftMouseDragged || event.type == .leftMouseUp {
            // AppKit can drop keyUp during mouse tracking. Never carry a released Space
            // into the next gesture. Keep the hand while Space is physically held.
            if event.type == .leftMouseUp, state.temporaryPan,
               !CGEventSource.keyState(.combinedSessionState, key: 49) {
                state.temporaryPan = false
            }
            syncHandCursor(forLocalPoint: p)
            return event
        }

        guard !(window.firstResponder is NSTextView), !(window.firstResponder is NSTextField),
              state.pendingPhotoEditID == nil, !state.syncRunning, !state.cropMode, state.current != nil else { return event }
        if event.type == .keyDown, event.keyCode == 49,
           event.modifierFlags.intersection([.command,.control,.option]).isEmpty {
            state.temporaryPan = true
            syncHandCursor(forLocalPoint: p)
            return nil
        }
        guard safeRect.contains(p) else { return event }
        if event.type == .scrollWheel {
            if !event.momentumPhase.isEmpty {
                if suppressMomentumPan {
                    if event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled) {
                        suppressMomentumPan = false
                    }
                    return nil
                }
            } else {
                suppressMomentumPan = false
            }
            switch CanvasScrollPolicy.resolveScrollWheel(
                deltaX: event.scrollingDeltaX,
                deltaY: event.scrollingDeltaY,
                hasPreciseDeltas: event.hasPreciseScrollingDeltas,
                modifiers: event.modifierFlags,
                canPan: canPanByScroll
            ) {
            case .zoom(let factor):
                suppressMomentumPan = true
                zoom?(factor, p)
            case .pan(let delta):
                pan?(delta)
            case .none:
                break
            }
            return nil
        }
        if event.type == .magnify {
            if case .zoom(let factor) = CanvasScrollPolicy.resolveMagnify(magnification: event.magnification) {
                zoom?(factor, p)
            }
            return nil
        }
        return event
    }
    deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
}

extension CanvasViewport {
    /// Solve a new center so the same edited pixel remains under the pointer.
    mutating func zoom(factor:CGFloat,anchor:CGPoint,transform:DisplayTransform,viewport:CGRect,backingScale:CGFloat) {
        guard let n = transform.normalizedPoint(anchor,requireInside:false), factor.isFinite else { return }
        let pixels = min(max(transform.screenPixelsPerEditedPixel*factor,0.02),16)
        let w = transform.outputExtent.width*pixels/max(backingScale,1)
        let h = transform.outputExtent.height*pixels/max(backingScale,1)
        guard w > 0,h > 0 else { return }
        mode = .manual; screenPixelsPerEditedPixel = pixels
        let rect = CGRect(x: anchor.x - n.x*w, y: anchor.y - (1-n.y)*h, width: w, height: h)
        pan(delta: .zero, imageRect: rect, viewport: viewport)
    }

    mutating func pan(delta: CGSize, imageRect: CGRect, viewport: CGRect) {
        guard imageRect.width > 1, imageRect.height > 1 else { return }
        // Start with the actual on-screen rect, even when Fill used the entire window.
        let moved = Self.bounded(imageRect.offsetBy(dx: delta.width, dy: delta.height), in: viewport)
        editedImageCenter = CGPoint(x: (viewport.midX - moved.minX) / moved.width,
                                    y: (moved.maxY - viewport.midY) / moved.height)
    }

    static func bounded(_ rect: CGRect, in area: CGRect) -> CGRect {
        guard !area.isEmpty, !rect.isEmpty else { return rect }
        func origin(_ value: CGFloat, _ length: CGFloat, _ minEdge: CGFloat, _ span: CGFloat) -> CGFloat {
            let grip = min(96, length / 2, span / 2)
            return min(max(value, minEdge + grip - length), minEdge + span - grip)
        }
        return CGRect(x: origin(rect.minX, rect.width, area.minX, area.width),
                      y: origin(rect.minY, rect.height, area.minY, area.height),
                      width: rect.width, height: rect.height)
    }

    static func sharesOriginalViewport(params: EditParams, editedExtent: CGRect?, sourceExtent: CGRect?) -> Bool {
        guard let sourceExtent else { return false }
        let isNeutralGeometry = params.rotation == 0
            && !params.flipped
            && abs(params.straighten) < 0.0001
            && abs(params.cropX) < 0.0001
            && abs(params.cropY) < 0.0001
            && abs(params.cropW - 1) < 0.0001
            && abs(params.cropH - 1) < 0.0001
            && !params.perspectiveAuto
            && abs(params.perspectiveV) < 0.0001
            && abs(params.perspectiveH) < 0.0001
            && params.uprightGuides.count < 2
        guard isNeutralGeometry else { return false }
        if let editedExtent {
            return abs(editedExtent.width - sourceExtent.width) <= 2
                && abs(editedExtent.height - sourceExtent.height) <= 2
        }
        return true
    }
}
