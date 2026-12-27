import Foundation
import AppKit
import SwiftUI
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import QuartzCore

// Offscreen capture harness for Phos.
//
// Why this exists: ScreenCaptureKit / screencapture both require the "Screen Recording"
// TCC permission, which a headless CI box (and a locked-down desktop) does not have.
// This tool instead hosts the REAL production view tree in an offscreen NSWindow and
// rasterises the layer tree with bitmapImageRepForCachingDisplay — no TCC, no screen
// capture, and pixel-identical to what the shipping app draws.
//
// CRITICAL: the rendered view tree owns its own WorkspaceWindowModel (WorkspaceWindow
// builds one through @StateObject). A harness that creates a second model mutates an
// object nobody renders: AppState edits land (the state is shared) but the A/B layout
// switch, the sidebars and every sheet stay frozen. So the harness reaches into the
// mounted view tree and drives THAT model.
//
// Usage:
//   phoscap shots <spec.json>
//
// Spec (JSON):
//   {
//     "width": 1680, "height": 1050,
//     "appearance": "dark" | "light",
//     "folder": "/abs/path/to/photos",
//     "out": "/abs/outdir",
//     "shots": [ { "name": "workspace", "action": "select 0", "wait": 1.5 } ]
//   }

struct ShotSpec: Decodable {
    var name: String
    var action: String?
    var wait: Double?
}

struct Spec: Decodable {
    var width: Int
    var height: Int
    var scale: Int?
    var appearance: String?
    var folder: String?
    var out: String
    var shots: [ShotSpec]
}

@main
enum PhosCap {
    static func main() {
    func fail(_ m: String) -> Never {
        FileHandle.standardError.write(Data("phoscap: \(m)\n".utf8))
        exit(1)
    }

    guard CommandLine.arguments.count == 3, CommandLine.arguments[1] == "shots" else {
        fail("usage: phoscap shots <spec.json>")
    }
    let specPath = CommandLine.arguments[2]
    guard let specData = FileManager.default.contents(atPath: specPath),
          let spec = try? JSONDecoder().decode(Spec.self, from: specData) else {
        fail("cannot read spec \(specPath)")
    }

    // ─── app bootstrap ──────────────────────────────────────────────────────────

    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)

    let appearance = spec.appearance ?? "dark"
    UserDefaults.standard.register(defaults: [
        "rf.appearance": appearance,
        "updateCheckDisabled": true,
        "phos.onboarding.completed.v1": true,
        "phos.ui.disableNativeGlass": true,
        "phos.workspace.mode": "edit",
        "phos.workspace.browser": true,
        "phos.workspace.inspector": true,
        "phos.workspace.compactInspectorV3": true,
    ])
    // The session state persists to UserDefaults between runs; clear it so every
    // capture starts from the documented baseline.
    for key in ["phos.workspace.mode", "phos.workspace.editDockPolicy", "phos.workspace.lastResolvedDock",
                "phos.workspace.browser", "phos.workspace.inspector",
                "phos.workspace.browserWidth", "phos.workspace.inspectorWidth",
                "phos.workspace.viewMode.browse", "phos.workspace.viewMode.edit"] {
        UserDefaults.standard.removeObject(forKey: key)
    }

    let logicalW = CGFloat(spec.width)
    let logicalH = CGFloat(spec.height)

    let state = AppState()

    // ─── offscreen window ───────────────────────────────────────────────────────

    final class OffscreenWindow: NSWindow {
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    let window = OffscreenWindow(
        contentRect: NSRect(x: 0, y: 0, width: logicalW, height: logicalH),
        styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
        backing: .buffered, defer: false)
    window.title = "Phos Capture"
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: appearance == "dark" ? .darkAqua : .aqua)

    let root = WorkspaceWindow(state: state)
        .environmentObject(state)
        .frame(width: logicalW, height: logicalH)

    let host = NSHostingView(rootView: root)
    host.frame = NSRect(x: 0, y: 0, width: logicalW, height: logicalH)
    window.contentView = host
    // The window must be key: SwiftUI `.sheet` presentation attaches an AppKit
    // sheet to the key window, and several controls only lay out once the
    // window is key and the app is active.
    NSApp.activate(ignoringOtherApps: true)
    window.makeKeyAndOrderFront(nil)
    window.displayIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.8))
    window.makeFirstResponder(host)

    // ─── find the REAL model inside the rendered tree ───────────────────────────

    func findRootView(_ view: NSView) -> WorkspaceRootView? {
        if let root = view as? WorkspaceRootView { return root }
        for sub in view.subviews {
            if let found = findRootView(sub) { return found }
        }
        return nil
    }

    guard let rootView = findRootView(host) else {
        fail("could not locate WorkspaceRootView in the mounted tree")
    }
    let model = rootView.model
    // The router window is wired by WorkspaceRootView.viewDidMoveToWindow, but make
    // sure the sheet presenter can always reach the key window.
    model.router.window = window
    model.window = window

    print("phoscap: driving the live workspace model (session=\(model.session.mode.rawValue))")

    // ─── action executor ────────────────────────────────────────────────────────

    @MainActor func perform(_ action: String) {
        let parts = action.split(separator: " ").map(String.init)
        guard let verb = parts.first else { return }
        let arg = parts.count > 1 ? parts[1] : ""

        // A presented sheet blocks every other workspace interaction, so clear it
        // before doing anything else. The sheet verb itself also clears first, so
        // switching directly from one sheet to another works.
        if verb != "dismiss" && (model.router.presented != nil || window.attachedSheet != nil) {
            dismissSheet()
        }

        switch verb {
        case "select":
            if let idx = Int(arg), idx < state.items.count { state.select(idx) }

        case "params":
            // params <exposure=0.3> <contrast=12> …  — set and commit in one go
            var p = state.params
            for token in parts.dropFirst() {
                let kv = token.split(separator: "=")
                guard kv.count == 2, let v = Double(kv[1]) else { continue }
                switch kv[0] {
                case "exposure": p.exposure = v
                case "contrast": p.contrast = v
                case "highlights": p.highlights = v
                case "shadows": p.shadows = v
                case "whites": p.whites = v
                case "blacks": p.blacks = v
                case "clarity": p.clarity = v
                case "texture": p.texture = v
                case "dehaze": p.dehaze = v
                case "temperature": p.temperature = v
                case "tint": p.tint = v
                case "vibrance": p.vibrance = v
                case "saturation": p.saturation = v
                case "gradeBalance": p.gradeBalance = v
                case "denoise": p.denoise = v
                case "aiDenoise": p.aiDenoise = v
                case "sharpen": p.sharpen = v
                case "grain": p.grain = v
                case "vignette": p.vignette = v
                case "halation": p.halation = v
                case "bokehAmount": p.bokehAmount = v
                case "hdrLimit": p.hdrLimit = v
                case "filmPrintStrength": p.filmPrintStrength = v
                case "filmPrintLatitude": p.filmPrintLatitude = v
                case "filmPrintDIR": p.filmPrintDIR = v
                case "filmPrintWarmth": p.filmPrintWarmth = v
                case "drtContrast": p.drtContrast = v
                case "drtPeakNits": p.drtPeakNits = v
                default: break
                }
            }
            state.params = p
            state.render()
            state.endEdit()

        case "grade":
            // grade <hue> <sat> <lum> — global colour grade, a signature Phos capability
            if parts.count >= 4, let h = Double(parts[1]), let s = Double(parts[2]), let l = Double(parts[3]) {
                var p = state.params
                p.gradeGlobal = ColorGrade(hue: h, sat: s)
                p.gradeGlobal.lum = l
                state.params = p
                state.render()
                state.endEdit()
            }

        case "gradeband":
            // gradeband <shadow|mid|high|global> <hue> <sat> <lum>
            if parts.count >= 5 {
                var p = state.params
                var g: ColorGrade
                switch parts[1] {
                case "shadow": g = p.gradeShadow
                case "mid": g = p.gradeMid
                case "high": g = p.gradeHigh
                default: g = p.gradeGlobal
                }
                if let h = Double(parts[2]), let s = Double(parts[3]), let l = Double(parts[4]) {
                    g = ColorGrade(hue: h, sat: s)
                    g.lum = l
                }
                switch parts[1] {
                case "shadow": p.gradeShadow = g
                case "mid": p.gradeMid = g
                case "high": p.gradeHigh = g
                default: p.gradeGlobal = g
                }
                state.params = p
                state.render()
                state.endEdit()
            }

        case "curve":
            // curve <x1,y1> <x2,y2> … — rewrite the RGB tone curve control points
            if parts.count >= 3 {
                var p = state.params
                var pts: [[Double]] = [[0, 0], [0.25, 0.25], [0.5, 0.5], [0.75, 0.75], [1, 1]]
                for token in parts.dropFirst() {
                    let xy = token.split(separator: ",")
                    guard xy.count == 2, let x = Double(xy[0]), let y = Double(xy[1]) else { continue }
                    pts.append([x, y])
                }
                p.curve = ToneCurve(points: pts)
                state.params = p
                state.render()
                state.endEdit()
            }

        case "hsl":
            // hsl <band> <hue> <sat> <lum>   band: red orange yellow green aqua blue purple magenta
            if parts.count >= 5, let h = Double(parts[2]), let s = Double(parts[3]), let l = Double(parts[4]) {
                var p = state.params
                var band: HSLBand
                switch parts[1] {
                case "red": band = p.hsl.red
                case "orange": band = p.hsl.orange
                case "yellow": band = p.hsl.yellow
                case "green": band = p.hsl.green
                case "aqua": band = p.hsl.aqua
                case "blue": band = p.hsl.blue
                case "purple": band = p.hsl.purple
                default: band = p.hsl.magenta
                }
                band.hue = h; band.sat = s; band.lum = l
                switch parts[1] {
                case "red": p.hsl.red = band
                case "orange": p.hsl.orange = band
                case "yellow": p.hsl.yellow = band
                case "green": p.hsl.green = band
                case "aqua": p.hsl.aqua = band
                case "blue": p.hsl.blue = band
                case "purple": p.hsl.purple = band
                default: p.hsl.magenta = band
                }
                state.params = p
                state.render()
                state.endEdit()
            }

        case "cat":
            // cat <light|color|detail|geometry|masks> — inspector category tab
            switch arg {
            case "light": state.inspectorUI.category = .light
            case "color": state.inspectorUI.category = .color
            case "detail": state.inspectorUI.category = .detail
            case "geometry": state.inspectorUI.category = .geometry
            case "masks": state.inspectorUI.category = .masks
            default: break
            }
            model.session.inspectorVisible = true

        case "mode":
            if arg == "browse" {
                model.session.mode = .browse
            } else if arg == "filmstrip" {
                model.session.mode = .edit
                model.session.dockPolicy = .lockedBottom
            } else {
                model.session.mode = .edit
            }

        case "browser":
            model.session.browserVisible = (arg == "on")

        case "inspector":
            model.session.inspectorVisible = (arg == "on")

        case "sheet":
            // sheet <name> — present a workspace sheet (export / ai / shortcuts / …)
            switch arg {
            case "export": model.present(.export)
            case "batch": model.present(.batch)
            case "merge": model.present(.merge)
            case "sync": model.present(.sync)
            case "snapshots": model.present(.snapshots)
            case "photoAI": model.present(.photoAI)
            case "nativeAI": model.present(.nativeAI)
            case "shortcuts": model.present(.shortcuts)
            case "cameraSupport": model.present(.cameraSupport)
            case "welcomeGuide": model.present(.welcomeGuide)
            default: break
            }

        case "dismiss":
            dismissSheet()

        case "aitab":
            switch arg {
            case "edit": state.nativeAITab = .edit
            case "colorMatch": state.nativeAITab = .colorMatch
            case "models": state.nativeAITab = .models
            default: break
            }
            state.showNativeAI = true

        case "shortcuttab":
            if let t = Int(arg) { state.shortcutGuideTab = t }
            state.showShortcuts = true

        case "monochrome":
            var p = state.params
            p.mono = (arg == "on")
            state.params = p
            state.render()

        case "filmprint":
            // filmprint <none|naturalNegative|cinePrint|slideVivid|pastelAiry>
            let preset = FilmPrintPreset(rawValue: arg) ?? .none
            state.applyFilmPrintPreset(preset)

        case "opendrt":
            var p = state.params
            p.colorScience = (arg == "on") ? .sceneOpenDRT : .legacyDisplay
            state.params = p
            state.render()
            state.endEdit()

        case "drtlook":
            // drtlook <natural|filmic|vivid|neutral>
            var p = state.params
            switch arg {
            case "natural": p.drtLook = .natural
            case "filmic": p.drtLook = .filmic
            case "vivid": p.drtLook = .vivid
            case "neutral": p.drtLook = .neutral
            default: break
            }
            state.params = p
            state.render()
            state.endEdit()

        case "hdr":
            var p = state.params
            p.hdrMode = (arg == "on")
            state.params = p
            state.render()
            state.endEdit()

        case "superres":
            var p = state.params
            p.superResolution = (arg == "on")
            state.params = p
            state.render()
            state.endEdit()

        case "mask":
            // mask <linear|radial|brush|colorRange|luminanceRange|subject|person|sky|background|depth>
            let kind: MaskKind
            switch arg {
            case "linear": kind = .linear
            case "radial": kind = .radial
            case "brush": kind = .brush
            case "colorRange": kind = .colorRange
            case "luminanceRange": kind = .luminanceRange
            case "subject": kind = .subject
            case "person": kind = .person
            case "sky": kind = .sky
            case "background": kind = .background
            case "depth": kind = .depth
            default: kind = .radial
            }
            state.addMask(kind)
            state.showMaskOverlay = true

        case "maskadjust":
            // maskadjust <exposure=0.4> <saturation=20> …  — local adjustments on the selected mask
            guard let id = state.selectedMask,
                  var m = state.params.masks.first(where: { $0.id == id }) else { return }
            for token in parts.dropFirst() {
                let kv = token.split(separator: "=")
                guard kv.count == 2, let v = Double(kv[1]) else { continue }
                switch kv[0] {
                case "exposure": m.adjust.exposure = v
                case "contrast": m.adjust.contrast = v
                case "saturation": m.adjust.saturation = v
                case "temperature": m.adjust.temperature = v
                case "clarity": m.adjust.clarity = v
                case "sharpen": m.adjust.sharpen = v
                case "highlights": m.adjust.highlights = v
                case "shadows": m.adjust.shadows = v
                case "texture": m.adjust.texture = v
                default: break
                }
            }
            state.updateMask(m)

        case "maskoverlay":
            state.showMaskOverlay = (arg == "on")

        case "view":
            // view <single|grid|compare|reference|survey>
            switch arg {
            case "grid": state.canvasDisplayMode = .grid
            case "compare": state.canvasDisplayMode = .compare
            case "reference": state.canvasDisplayMode = .reference
            case "survey":
                state.compareSubMode = .survey
                state.canvasDisplayMode = .compare
            default: state.canvasDisplayMode = .single
            }

        case "before":
            state.showBefore = (arg == "on")

        case "softproof":
            state.softProof.enabled = (arg == "on")

        case "clipping":
            state.showClippingWarning = (arg == "on")

        case "depth":
            state.showDepthOverlay = (arg == "on")

        case "search":
            state.searchText = arg

        case "bokehfocus":
            state.bokehFocusPicker = (arg == "on")

        case "autotone":
            state.runAutoTone()

        case "rejected":
            state.hideRejected = (arg == "on")

        default:
            FileHandle.standardError.write(Data("phoscap: unknown action \(action)\n".utf8))
        }
    }

    // ─── capture ────────────────────────────────────────────────────────────────

    /// Tear down any presented sheet so the next action starts from a clean
    /// workspace. The router only unwinds when SwiftUI's sheet binding fires,
    /// so we walk the same path SwiftUI takes: clear `presented`, let SwiftUI
    /// tear the sheet down, then run `didDismiss`.
    @MainActor func dismissSheet() {
        guard model.router.presented != nil || window.attachedSheet != nil else { return }
        func desc() -> String {
            "attached=\(window.attachedSheet.map { "\($0.windowNumber)" } ?? "nil") presented=\(model.router.presented.map { $0.rawValue } ?? "nil")"
        }
        let before = desc()
        model.router.beginDismissal()
        let deadline = Date().addingTimeInterval(2.0)
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            if window.attachedSheet == nil { break }
        }
        model.router.didDismiss()
        model.router.resumePending()
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        print("phoscap: dismiss [\(before)] -> [\(desc())]")
    }

    func rasterize(_ view: NSView, scale: CGFloat) -> CGImage? {
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0,
              let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        rep.size = bounds.size
        view.cacheDisplay(in: bounds, to: rep)
        guard let cg = rep.cgImage else { return nil }
        guard scale != 1 else { return cg }
        let w = Int(bounds.width * scale), h = Int(bounds.height * scale)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    func write(_ cg: CGImage, to path: String) {
        let url = URL(fileURLWithPath: path)
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            fail("cannot create destination \(path)")
        }
        CGImageDestinationAddImage(dest, cg, nil)
        guard CGImageDestinationFinalize(dest) else { fail("cannot finalise \(path)") }
        print("wrote \(path) \(cg.width)x\(cg.height)")
    }

    func capture(_ path: String) {
        CATransaction.flush()
        guard let view = window.contentView else { fail("no content view") }
        let bounds = view.bounds
        guard let base = rasterize(view, scale: 1) else { fail("cannot rasterize content view") }

        // A SwiftUI sheet lives in its own NSWindow, so it is not part of the
        // parent's layer tree. Composite it over the workspace so the frame is
        // the product as a user actually sees it.
        var composed = base
        if let sheet = window.attachedSheet, let sheetView = sheet.contentView {
            sheetView.layoutSubtreeIfNeeded()
            sheetView.displayIfNeeded()
            if let plate = rasterize(sheetView, scale: 1) {
                // The sheet lives in its own NSWindow, so bridge through screen
                // space: NSView.convert(_:to:) yields the owning window's base
                // coordinates, and NSWindow can map base <-> screen for either
                // window. Screen space is the only shared frame of reference.
                let sheetBounds = sheetView.bounds
                let p0 = sheet.convertPoint(toScreen: sheetView.convert(sheetBounds.origin, to: nil))
                let p1 = sheet.convertPoint(toScreen: sheetView.convert(
                    NSPoint(x: sheetBounds.maxX, y: sheetBounds.maxY), to: nil))
                let w0 = window.convertPoint(fromScreen: p0)
                let w1 = window.convertPoint(fromScreen: p1)
                let content = window.contentView!
                let origin = content.frame.origin
                let r = CGRect(x: min(w0.x, w1.x) - origin.x,
                               y: min(w0.y, w1.y) - origin.y,
                               width: abs(w1.x - w0.x),
                               height: abs(w1.y - w0.y))
                let w = base.width, h = base.height
                // The base bitmap is Retina (2x the point size) but every rect
                // here is in points, so the sheet must be scaled up to match.
                let px = CGFloat(w) / max(bounds.width, 1)
                let py = CGFloat(h) / max(bounds.height, 1)
                // Rasterised bitmaps are always top-down while AppKit views
                // are bottom-left origin, so flip the rect's y.
                let y = content.isFlipped ? r.minY : CGFloat(h) - r.maxY
                if let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) {
                    ctx.draw(base, in: CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h)))
                    ctx.draw(plate, in: CGRect(x: r.minX * px, y: y * py,
                                               width: r.width * px, height: r.height * py))
                    if let merged = ctx.makeImage() { composed = merged }
                }
            }
        }
        write(composed, to: path)
    }

    /// A SwiftUI sheet is an AppKit sheet window attached to our window. It is NOT
    /// part of the parent's layer tree, so it is captured separately as a transparent
    /// plate that the film can composite over the workspace frame.
    func captureSheet(_ path: String) -> Bool {
        guard let sheet = window.attachedSheet, let content = sheet.contentView else { return false }
        CATransaction.flush()
        content.layoutSubtreeIfNeeded()
        content.displayIfNeeded()
        guard let cg = rasterize(content, scale: 1) else { return false }
        write(cg, to: path)
        return true
    }

    // ─── run ────────────────────────────────────────────────────────────────────

    let outDir = URL(fileURLWithPath: spec.out)
    try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

    if let folder = spec.folder {
        state.openFolder(URL(fileURLWithPath: folder))
    }

    // Let the first preview decode + thumbnails land before we start.
    RunLoop.current.run(until: Date().addingTimeInterval(4.0))

    for shot in spec.shots {
        if let a = shot.action { perform(a) }
        let wait = shot.wait ?? 1.4
        RunLoop.current.run(until: Date().addingTimeInterval(wait))
        capture(outDir.appendingPathComponent("\(shot.name).png").path)
        if window.attachedSheet != nil {
            _ = captureSheet(outDir.appendingPathComponent("\(shot.name)-sheet.png").path)
        }
    }

    exit(0)

    }
}
