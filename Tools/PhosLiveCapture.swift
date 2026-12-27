import Foundation
import AppKit
import SwiftUI
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import QuartzCore

// ON-SCREEN capture harness for Phos.
//
// Why this exists alongside Tools/PhosCapture.swift:
//
//   PhosCapture hosts the real view tree in an OFFSCREEN window and rasterises it
//   with NSView.cacheDisplay(in:to:). That path cannot represent two things the
//   shipping app really draws:
///
///     1. NSGlassEffectView / NSGlassEffectContainerView — the native "液态玻璃"
//        material. It is a Metal-backed surface; cacheDisplay only sees the flat
//        fallback the harness explicitly asks for (PhosCapture sets
//        "phos.ui.disableNativeGlass" = true).
///     2. The photo canvas, which is an MTKView — a GPU surface that is likewise
///        invisible to cacheDisplay.
///
///   Both were therefore missing from every capture made so far. Now that the
//   "Screen Recording" TCC permission is granted, we can host the SAME view tree
//   in a REAL on-screen window and capture the window surface with
//   `screencapture -l <windowID>`, which returns the fully composited pixels:
//   native glass, the Metal canvas, real shadows, real vibrancy.
//
//   The window must be on screen for the glass to have something to refract, and
//   it must be the frontmost window for the material to render in its active
//   state. We therefore drive the app to the foreground, position the window
//   deterministically, and capture through the window server.
//
// Usage:
//   phoslive shots <spec.json>
//
// Spec (JSON): identical to PhosCapture's, plus optional:
//   "title":       window title to match (default "Phos Live Capture")
//   "captureAll":  capture the whole screen instead of the window (default false)
//   "keepOpen":   leave the window open after the run (default false)

struct ShotSpec: Decodable {
    var name: String
    var action: String?
    var wait: Double?
}

struct Spec: Decodable {
    var width: Int
    var height: Int
    var appearance: String?
    var folder: String?
    var out: String
    var title: String?
    var captureAll: Bool?
    var keepOpen: Bool?
    var shots: [ShotSpec]
}

enum PhosLiveCapture {
    /// Every GroupBox title the inspector can render. An unlisted title defaults
    /// to expanded, so collapsing "all but one" needs the whole list.
    static let inspectorGroups = [
        "白平衡", "基本", "质感与饱和度", "曲线", "颜色分级", "HSL · 混色",
        "黑白", "校准", "胶片 CLUT", "细节", "效果", "焦外散景", "镜头校正",
        "变换与裁剪", "局部调整（蒙版）",
    ]

    /// Reset every `.rawforge.json` sidecar in `folder` to a neutral baseline.
    ///
    /// Phos persists each edit straight back into the photo's sidecar, so a
    /// fixture folder that is re-used between sweeps keeps the previous run's
    /// grade. Left alone, the "unedited" baseline shot renders identically to
    /// the "graded" shot and the two frames become indistinguishable. We write
    /// the app's own `EditParams()` defaults, so the file always decodes.
    static func neutralizeSidecars(in folder: String) {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: folder) else { return }
        for name in entries where name.hasSuffix(".rawforge.json") {
            let path = (folder as NSString).appendingPathComponent(name)
            guard let data = fm.contents(atPath: path) else { continue }
            // Keep whatever the user stored for this photo (rating, keywords,
            // virtual copies); only the edit parameters are reset.
            var side = (try? JSONDecoder().decode(Sidecar.self, from: data))
                ?? Sidecar(params: EditParams())
            side.params = EditParams()
            side.params.sharpen = 0
            side.params.hdrLimit = 50
            side.params.gradeBlend = 50
            side.params.drtPeakNits = 1000
            side.params.drtHighlightDesat = 50
            side.params.monoRed = 0.4; side.params.monoGreen = 0.4; side.params.monoBlue = 0.2
            side.params.grainSize = 0.6; side.params.grainRoughness = 0.5
            side.params.vignetteStart = 0.6; side.params.halationThreshold = 60
            side.params.halationRadius = 0.33
            side.params.bokehFocusDepth = 0.12; side.params.bokehFocusRange = 0.20
            side.params.bokehHighlightBoost = 35; side.params.bokehCatEye = 20
            side.params.cameraProfileAmount = 1.0
            side.params.clutStrength = 1.0
            side.params.filmPrintStrength = 1.0
            side.params.whiteBalanceGains = [1, 1, 1]
            side.params.aiDenoiseDetail = 50
            side.params.sharpenRadius = 1.0
            side.params.sharpenDetail = 0.5
            side.params.libRawHighlightMode = 5
            side.version = 2
            side.app = "Phos"
            let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let out = try? enc.encode(side) {
                try? out.write(to: URL(fileURLWithPath: path), options: .atomic)
            }
        }
    }

    /// Rebuild a multi-word inspector group title from the tokens that follow a
    /// verb. Titles like `胶片 CLUT`, `HSL · 混色` and `局部调整（蒙版）` contain
    /// spaces, so a plain `parts[1]` lookup would silently select nothing and
    /// leave the panel collapsed. Match the longest known title first.
    static func groupTitle<S: Sequence>(_ tokens: S) -> String where S.Element == String {
        let words = Array(tokens).filter { !$0.isEmpty }
        guard !words.isEmpty else { return "" }
        var best = ""
        for candidate in inspectorGroups {
            let cw = candidate.split(separator: " ").map(String.init)
            guard cw.count <= words.count else { continue }
            if Array(words.prefix(cw.count)) == cw, candidate.count > best.count { best = candidate }
        }
        if !best.isEmpty { return best }
        return words.joined(separator: " ")
    }
}

@main
enum PhosLive {
    static func main() {
    func fail(_ m: String) -> Never {
        FileHandle.standardError.write(Data("phoslive: \(m)\n".utf8))
        exit(1)
    }

    guard CommandLine.arguments.count == 3, CommandLine.arguments[1] == "shots" else {
        fail("usage: phoslive shots <spec.json>")
    }
    let specPath = CommandLine.arguments[2]
    guard let specData = FileManager.default.contents(atPath: specPath),
          let spec = try? JSONDecoder().decode(Spec.self, from: specData) else {
        fail("cannot read spec \(specPath)")
    }

    let app = NSApplication.shared
    app.setActivationPolicy(.regular)

    let appearance = spec.appearance ?? "dark"
    UserDefaults.standard.register(defaults: [
        "rf.appearance": appearance,
        "updateCheckDisabled": true,
        "phos.onboarding.completed.v1": true,
        "phos.workspace.mode": "edit",
        "phos.workspace.browser": true,
        "phos.workspace.inspector": true,
        "phos.workspace.compactInspectorV3": true,
    ])
    // NOTE: "phos.ui.disableNativeGlass" is deliberately NOT set here. This harness
    // exists precisely to capture the real native glass material.
    for key in ["phos.workspace.mode", "phos.workspace.editDockPolicy", "phos.workspace.lastResolvedDock",
                "phos.workspace.browser", "phos.workspace.inspector",
                "phos.workspace.browserWidth", "phos.workspace.inspectorWidth",
                "phos.workspace.viewMode.browse", "phos.workspace.viewMode.edit"] {
        UserDefaults.standard.removeObject(forKey: key)
    }

    let logicalW = CGFloat(spec.width)
    let logicalH = CGFloat(spec.height)

    let state = AppState()

    // A plain, freely-positionable window: the harness drives it, the user never
    // does. fullSizeContentView keeps the app's own hidden-titlebar chrome intact.
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: logicalW, height: logicalH),
        styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
        backing: .buffered, defer: false)
    window.title = spec.title ?? "Phos Live Capture"
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: appearance == "dark" ? .darkAqua : .aqua)
    WorkspaceWindowChrome.configure(window)
    window.contentMinSize = NSSize(width: 1200, height: 780)

    let root = WorkspaceWindow(state: state)
        .environmentObject(state)
        .frame(width: logicalW, height: logicalH)

    let host = NSHostingView(rootView: root)
    host.frame = NSRect(x: 0, y: 0, width: logicalW, height: logicalH)
    window.contentView = host

    NSApp.activate(ignoringOtherApps: true)
    // Place the window on the main screen with a deterministic origin so the
    // capture is reproducible: the title bar row is part of the product's look.
    if let screen = NSScreen.main {
        let visible = screen.visibleFrame
        window.setFrameOrigin(NSPoint(x: visible.minX + (visible.width - logicalW) / 2,
                                      y: visible.maxY - logicalH - 24))
    }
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
    model.router.window = window
    model.window = window

    print("phoslive: driving the live workspace model (session=\(model.session.mode.rawValue))")

    // ─── action executor ────────────────────────────────────────────────────────
    // Same verbs as PhosCapture so the shot spec stays portable between the two
    // harnesses. The only difference is that a few verbs that the offscreen path
    // could not resolve now resolve correctly, because the canvas is a real
    // MTKView drawing on screen and the workspace state is the live one.

    @MainActor func perform(_ action: String) {
        // One shot may need several verbs, e.g. "cat color; grouponly 曲线".
        // Semicolons separate them; each verb runs in order.
        for step in action.split(separator: ";") {
            performOne(step.trimmingCharacters(in: .whitespaces))
        }
    }

    @MainActor func performOne(_ action: String) {
        let parts = action.split(separator: " ").map(String.init)
        guard let verb = parts.first else { return }
        let arg = parts.count > 1 ? parts[1] : ""

        if verb != "dismiss" && (model.router.presented != nil || window.attachedSheet != nil) {
            dismissSheet()
        }

        switch verb {
        case "select":
            if let idx = Int(arg), idx < state.items.count { state.select(idx) }

        case "params":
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
            if parts.count >= 4, let h = Double(parts[1]), let s = Double(parts[2]), let l = Double(parts[3]) {
                var p = state.params
                p.gradeGlobal = ColorGrade(hue: h, sat: s)
                p.gradeGlobal.lum = l
                state.params = p
                state.render()
                state.endEdit()
            }

        case "gradeband":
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
            let preset = FilmPrintPreset(rawValue: arg) ?? .none
            state.applyFilmPrintPreset(preset)

        case "opendrt":
            var p = state.params
            p.colorScience = (arg == "on") ? .sceneOpenDRT : .legacyDisplay
            state.params = p
            state.render()
            state.endEdit()

        case "drtlook":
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
            switch arg {
            case "grid": state.canvasDisplayMode = .grid
            case "compare": state.compareSubMode = .sideBySide; state.canvasDisplayMode = .compare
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

        case "searchclear":
            state.searchText = ""

        case "resetparams":
            // Drop every accumulated edit (grade, masks, crop, straighten, …) so
            // the next shot starts from a known neutral baseline.
            var p = state.params
            p = EditParams()
            p.sharpen = 0
            p.hdrLimit = 50
            p.gradeBlend = 50
            p.drtPeakNits = 1000
            p.drtHighlightDesat = 50
            p.monoRed = 0.4; p.monoGreen = 0.4; p.monoBlue = 0.2
            p.grainSize = 0.6; p.grainRoughness = 0.5
            p.vignetteStart = 0.6; p.halationThreshold = 60; p.halationRadius = 0.33
            p.bokehFocusDepth = 0.12; p.bokehFocusRange = 0.20
            p.bokehHighlightBoost = 35; p.bokehCatEye = 20
            p.cameraProfileAmount = 1.0; p.clutStrength = 1.0; p.filmPrintStrength = 1.0
            p.whiteBalanceGains = [1, 1, 1]
            p.aiDenoiseDetail = 50
            p.sharpenRadius = 1.0; p.sharpenDetail = 0.5
            p.libRawHighlightMode = 5
            state.params = p
            state.render()
            state.endEdit()

        case "bokehfocus":
            state.bokehFocusPicker = (arg == "on")

        case "autotone":
            state.runAutoTone()

        case "rejected":
            state.hideRejected = (arg == "on")

        // ── inspector / shot-composition verbs ────────────────────────────────
        // The inspector shows one GroupBox per parameter group. Different shots
        // need different groups open, otherwise two shots can render the exact
        // same panel.

        case "group":
            // group 曲线 on|off  — expand or collapse one inspector group
            // by its Chinese title. Collapsing the previously open group makes
            // the next group's controls the visible ones.
            // The title may contain spaces ("胶片 CLUT"), so everything after the
            // verb is the title, minus a trailing on|off.
            let title = PhosLiveCapture.groupTitle(parts.dropFirst())
            let want = parts.count > 2 ? parts[parts.count - 1] : "on"
            state.inspectorUI.expanded[title] = (want == "on" || want == title)

        case "grouponly":
            // Collapse every inspector group except the one named. The full title
            // list is needed because an unlisted title defaults to expanded.
            // The title may contain spaces ("HSL · 混色", "胶片 CLUT").
            let keep = PhosLiveCapture.groupTitle(parts.dropFirst())
            for key in PhosLiveCapture.inspectorGroups { state.inspectorUI.expanded[key] = (key == keep) }
            state.inspectorUI.expanded[keep] = true

        case "expandall":
            // Expand every inspector group — the full, honest inspector.
            for key in PhosLiveCapture.inspectorGroups { state.inspectorUI.expanded[key] = true }

        case "curveband":
            if let ch = Int(arg) { state.inspectorUI.curveChannel = ch }

        case "gradebandsel":
            if let b = Int(arg) { state.inspectorUI.gradeBand = b }

        case "hslband":
            if let b = Int(arg) { state.inspectorUI.hslBand = b }

        case "photo":
            // Switch the current photo. Either an index into the loaded folder
            // ("photo 10") or a filename prefix ("photo 10-lake"), which is
            // stable regardless of folder ordering.
            if let idx = state.items.firstIndex(where: { $0.url.lastPathComponent.hasPrefix(arg) }) {
                state.select(idx)
            } else if let idx = Int(arg), state.items.indices.contains(idx) {
                state.select(idx)
            }

        case "comparebase":
            // Pin the left-hand pane of the dual-image comparison to a specific
            // photo, so the shot shows an intended before/after pair instead of
            // whatever happened to be selected before. Accepts the same filename
            // prefix form as the "photo" verb.
            if let idx = state.items.firstIndex(where: { $0.url.lastPathComponent.hasPrefix(arg) }) {
                state.comparePrimaryID = state.items[idx].id
            } else if let idx = Int(arg), state.items.indices.contains(idx) {
                state.comparePrimaryID = state.items[idx].id
            }

        // ── 4.9.x verbs ──────────────────────────────────────────────────────

        case "crop":
            // 4.9.0 reworked crop into an aspect-ratio grid + pixel readout.
            if arg == "on" { state.toggleCropMode() } else { state.finishCrop() }

        case "straighten":
            // 4.9.0 multi-signal auto level (Scharr/NMS/Radon/PCA + Vision).
            state.autoStraighten()

        case "straightenangle":
            // Force a straightening angle directly, so the shot is deterministic
            // even when the auto-level detector finds nothing in the fixture.
            let deg = Double(arg) ?? 0
            state.setStraighten(deg, constrain: true)

        case "wb":
            state.whiteBalancePicker = (arg == "on")

        case "pointcolor":
            state.pointColorPicker = (arg == "on")

        case "levelruler":
            // 4.9.0 precision angle ruler — the canvas shows a live angle grid.
            state.cropMode = (arg == "on")
            if state.cropSession == nil { state.toggleCropMode() }

        case "upright":
            // 4.8.0 guided upright — two-line perspective correction overlay.
            state.guidedUprightActive = (arg == "on")

        case "foreground":
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)

        default:
            FileHandle.standardError.write(Data("phoslive: unknown action \(action)\n".utf8))
        }
    }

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
        print("phoslive: dismiss [\(before)] -> [\(desc())]")
    }

    // ─── window-server capture ─────────────────────────────────────────────────

    /// Resolve the window server id of our window (or its attached sheet).
    func windowID(of target: NSWindow) -> Int? {
        let opts: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(opts, kCGNullWindowID) as? [[String: Any]] else { return nil }
        let pid = ProcessInfo.processInfo.processIdentifier
        // Prefer the sheet (its own window server entry) when one is attached.
        if let sheet = target.attachedSheet {
            let sheetNumber = sheet.windowNumber
            if let hit = list.first(where: { ($0[kCGWindowNumber as String] as? NSNumber)?.intValue == sheetNumber }) {
                return sheetNumber
            }
        }
        for w in list {
            guard let ownerPID = w[kCGWindowOwnerPID as String] as? NSNumber, ownerPID.intValue == pid else { continue }
            guard let number = w[kCGWindowNumber as String] as? NSNumber else { continue }
            if number.intValue == target.windowNumber { return number.intValue }
            let layer = (w[kCGWindowLayer as String] as? NSNumber)?.intValue ?? -1
            if layer == 0 { return number.intValue }
        }
        return target.windowNumber
    }

    func capture(_ path: String, sheet: Bool) {
        CATransaction.flush()
        RunLoop.current.run(until: Date().addingTimeInterval(0.12))
        let target = sheet ? (window.attachedSheet ?? window) : window
        guard let id = windowID(of: target) else {
            FileHandle.standardError.write(Data("phoslive: cannot resolve window id for \(path)\n".utf8))
            return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-l", String(id), "-x", "-o", path]
        try? p.run()
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            FileHandle.standardError.write(Data("phoslive: screencapture failed (\(p.terminationStatus))\n".utf8))
            return
        }
        if let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
           let w = props[kCGImagePropertyPixelWidth as String] as? NSNumber,
           let h = props[kCGImagePropertyPixelHeight as String] as? NSNumber {
            print("wrote \(path) \(w.intValue)x\(h.intValue)")
        } else {
            print("wrote \(path)")
        }
    }

    // ─── run ────────────────────────────────────────────────────────────────────

    let outDir = URL(fileURLWithPath: spec.out)
    try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

    if let folder = spec.folder {
        // Phos writes every edit back into the photo's `.rawforge.json` sidecar.
        // A fixture that already carries a grade would make the "unedited"
        // baseline shot identical to the "graded" shot, so reset every sidecar
        // in the folder to a neutral, decodable baseline before opening it.
        PhosLiveCapture.neutralizeSidecars(in: folder)
        state.openFolder(URL(fileURLWithPath: folder))
    }

    // Let the first preview decode + thumbnails land before we start.
    RunLoop.current.run(until: Date().addingTimeInterval(5.0))

    for shot in spec.shots {
        if let a = shot.action { perform(a) }
        let wait = shot.wait ?? 1.4
        RunLoop.current.run(until: Date().addingTimeInterval(wait))
        // Keep the window frontmost: the native glass material renders in its
        // active state only while the window is key, and the sheet may have
        // taken the key status.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        capture(outDir.appendingPathComponent("\(shot.name).png").path, sheet: false)
    }

    if spec.keepOpen != true { exit(0) }
    RunLoop.current.run(until: Date().addingTimeInterval(600))

    }
}
