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
    var canPanByScroll: Bool = false
    let zoom: (CGFloat, CGPoint) -> Void
    var pan: (CGSize) -> Void = { _ in }
    func makeNSView(context: Context) -> CanvasInputView { CanvasInputView() }
    func updateNSView(_ v: CanvasInputView, context: Context) {
        v.state = state
        v.syncCurrentPhotoID(state.current?.id)
        v.safeRect = safeRect
        v.canPanByScroll = canPanByScroll
        v.zoom = zoom
        v.pan = pan
    }
}
@MainActor final class CanvasInputView: NSView {
    weak var state: AppState?
    var safeRect = CGRect.zero
    var canPanByScroll = false
    var zoom: ((CGFloat, CGPoint) -> Void)?
    var pan: ((CGSize) -> Void)?
    private var monitor: Any?
    private var suppressMomentumPan = false
    private var lastPhotoID: UUID?
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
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
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching:[.scrollWheel,.magnify,.keyDown,.keyUp]) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) ?? event }
        }
    }
    private func handle(_ event:NSEvent) -> NSEvent? {
        guard let window, event.window === window, window.isKeyWindow, window.attachedSheet == nil, let state else { return event }
        syncCurrentPhotoID(state.current?.id)
        if event.type == .keyUp, event.keyCode == 49, state.temporaryPan { state.temporaryPan = false; return nil }
        guard !(window.firstResponder is NSTextView), !(window.firstResponder is NSTextField),
              state.pendingPhotoEditID == nil, !state.syncRunning, !state.cropMode, state.source != nil else { return event }
        let p = convert(window.mouseLocationOutsideOfEventStream,from:nil)
        guard safeRect.contains(p) else { return event }
        if event.type == .keyDown, event.keyCode == 49,
           event.modifierFlags.intersection([.command,.control,.option]).isEmpty {
            state.temporaryPan = true; return nil
        }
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
        editedImageCenter = CGPoint(x:n.x+(viewport.midX-anchor.x)/w,y:n.y-(viewport.midY-anchor.y)/h)
    }

    mutating func pan(delta: CGSize, imageRect: CGRect, viewport: CGRect) {
        guard imageRect.width > 1, imageRect.height > 1 else { return }
        var nextX = editedImageCenter.x
        var nextY = editedImageCenter.y
        if imageRect.width > viewport.width + 1 {
            let candidate = editedImageCenter.x - delta.width / imageRect.width
            let halfSpan = viewport.width / (2 * imageRect.width)
            let lo = min(halfSpan, editedImageCenter.x)
            let hi = max(1 - halfSpan, editedImageCenter.x)
            nextX = min(max(candidate, lo), hi)
        }
        if imageRect.height > viewport.height + 1 {
            let candidate = editedImageCenter.y + delta.height / imageRect.height
            let halfSpan = viewport.height / (2 * imageRect.height)
            let lo = min(halfSpan, editedImageCenter.y)
            let hi = max(1 - halfSpan, editedImageCenter.y)
            nextY = min(max(candidate, lo), hi)
        }
        editedImageCenter = CGPoint(x: nextX, y: nextY)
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
