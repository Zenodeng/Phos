import AppKit
import Combine

enum WorkspaceMode: String, Codable, CaseIterable {
    case browse, edit
    var title: String { self == .browse ? "选片" : "编辑" }
}

enum EditBrowserDockPolicy: String, Codable, CaseIterable {
    case auto, lockedLeft, lockedBottom

    var title: String {
        switch self {
        case .auto: return "横竖构图自动切换（竖左横底）"
        case .lockedLeft: return "固定在左侧列表"
        case .lockedBottom: return "固定在底部胶片条"
        }
    }

    var shortTitle: String {
        switch self {
        case .auto: return "自动"
        case .lockedLeft: return "固定左侧"
        case .lockedBottom: return "固定底部"
        }
    }

    var next: Self {
        switch self {
        case .auto: return .lockedLeft
        case .lockedLeft: return .lockedBottom
        case .lockedBottom: return .auto
        }
    }
}

enum ResolvedBrowserDock: String, Codable, CaseIterable {
    case left, bottom
}

enum BridgeSidebarTab: String, Codable, CaseIterable {
    case folders, filters
    var title: String { self == .folders ? "文件夹" : "筛选" }
}

enum BridgeStageMode: String, Codable, CaseIterable {
    case grid, compare, survey, filmstripReview
    var title: String {
        switch self {
        case .grid: return "网格"
        case .compare: return "双图"
        case .survey: return "多图"
        case .filmstripReview: return "审片"
        }
    }
}

enum CanvasViewMode: String, Codable { case automatic, fit, fill, manual }
struct CanvasViewport {
    var mode: CanvasViewMode = .automatic
    var editedImageCenter = CGPoint(x: 0.5, y: 0.5)
    var screenPixelsPerEditedPixel: CGFloat = 1
}

/// Only UI preferences live here. Layout changes never touch the photo model.
@MainActor
final class WorkspaceSessionState: ObservableObject {
    private let defaults: UserDefaults?
    private var preferredNonManualMode: [WorkspaceMode: CanvasViewMode] = [:]
    private var autoDockTask: Task<Void, Never>?
    private var lastKnownAspect: CGFloat?

    /// Keep the four hosts in place. Build the visible controls first, then
    /// prepare the other browser and inspector on separate idle turns.
    enum PanelStage { case current, browsers, all }
    @Published private(set) var panelStage: PanelStage = .current

    func needsPanels(for workspace: WorkspaceMode, inspector: Bool = false) -> Bool {
        mode == workspace || panelStage == .all || (!inspector && panelStage == .browsers)
    }

    func prepareNextPanel() {
        switch panelStage {
        case .current: panelStage = .browsers
        case .browsers: panelStage = .all
        case .all: break
        }
    }

    @Published var mode: WorkspaceMode = .edit {
        didSet {
            // A switch can precede the first idle update. Neither tree may
            // be removed once mounted, even when switching immediately.
            if mode != oldValue, panelStage != .all { panelStage = .all }
            defaults?.set(mode.rawValue, forKey: "phos.workspace.mode")
            if viewport.mode != .manual {
                viewport.mode = preferredMode(for: mode)
            }
            if mode != .browse, quickReviewActive {
                quickReviewActive = false
            }
        }
    }

    @Published var dockPolicy: EditBrowserDockPolicy = .lockedBottom {
        didSet {
            defaults?.set(dockPolicy.rawValue, forKey: "phos.workspace.editDockPolicy")
            autoDockTask?.cancel()
            autoDockTask = nil
            if dockPolicy != .auto {
                let target = Self.computeDock(policy: dockPolicy, aspect: lastKnownAspect, previous: resolvedDock)
                if resolvedDock != target { resolvedDock = target }
            } else if let aspect = lastKnownAspect {
                updateAutoDock(aspect: aspect, immediate: true)
            }
        }
    }

    @Published var resolvedDock: ResolvedBrowserDock = .bottom {
        didSet {
            defaults?.set(resolvedDock.rawValue, forKey: "phos.workspace.lastResolvedDock")
        }
    }

    @Published var bridgeSidebarTab: BridgeSidebarTab = .folders {
        didSet { defaults?.set(bridgeSidebarTab.rawValue, forKey: "phos.workspace.bridgeSidebarTab") }
    }

    @Published var bridgeStageMode: BridgeStageMode = .grid {
        didSet { defaults?.set(bridgeStageMode.rawValue, forKey: "phos.workspace.bridgeStageMode") }
    }

    @Published var quickReviewActive = false {
        didSet {
            if !quickReviewActive && quickReviewZoomed {
                quickReviewZoomed = false
            }
        }
    }
    @Published var quickReviewZoomed = false
    @Published var lockViewportOnSwitch = false {
        didSet {
            #if !PHOS_TESTING && !PHOS_APP_TESTING && !PHOS_QA
            defaults?.set(lockViewportOnSwitch, forKey: "phos.workspace.lockViewportOnSwitch")
            #else
            if let defaults, defaults !== UserDefaults.standard {
                defaults.set(lockViewportOnSwitch, forKey: "phos.workspace.lockViewportOnSwitch")
            }
            #endif
        }
    }

    @Published var browserVisible = true { didSet { defaults?.set(browserVisible, forKey: "phos.workspace.browser") } }
    @Published var inspectorVisible = true { didSet { defaults?.set(inspectorVisible, forKey: "phos.workspace.inspector") } }
    @Published var browserWidth: CGFloat = 212 { didSet { defaults?.set(Double(browserWidth), forKey: "phos.workspace.browserWidth") } }
    // Compact Inspector widths; complex charts can expand into their own popover.
    @Published var inspectorWidth: CGFloat = 264 { didSet { defaults?.set(Double(inspectorWidth), forKey: "phos.workspace.inspectorWidth") } }
    @Published var viewport = CanvasViewport() {
        didSet {
            if viewport.mode != .manual {
                preferredNonManualMode[mode] = viewport.mode
                defaults?.set(viewport.mode.rawValue, forKey: "phos.workspace.viewMode." + mode.rawValue)
            }
        }
    }
    @Published var backingScale: CGFloat = 2
    @Published var topInset: CGFloat = 0

    init(persist: Bool = true, defaults: UserDefaults = .standard) {
        self.defaults = persist ? defaults : nil
        guard persist else { return }
        let rawMode = defaults.string(forKey: "phos.workspace.mode") ?? ""
        if let restored = WorkspaceMode(rawValue: rawMode) {
            mode = restored
        } else if rawMode == "filmstrip" || rawMode == "immersive" {
            mode = .edit
            if rawMode == "filmstrip", defaults.string(forKey: "phos.workspace.lastResolvedDock") == nil {
                resolvedDock = .bottom
            } else if rawMode == "immersive", defaults.string(forKey: "phos.workspace.lastResolvedDock") == nil {
                resolvedDock = .left
            }
        } else {
            mode = .edit
        }
        // Restoring a saved mode is not a visit to the default editing workspace.
        panelStage = .current
        if let policyRaw = defaults.string(forKey: "phos.workspace.editDockPolicy"),
           let policy = EditBrowserDockPolicy(rawValue: policyRaw) {
            dockPolicy = policy
        } else if rawMode == "filmstrip" {
            dockPolicy = .lockedBottom
            resolvedDock = .bottom
        } else if rawMode == "immersive" {
            dockPolicy = .lockedLeft
            resolvedDock = .left
        }
        if let dockRaw = defaults.string(forKey: "phos.workspace.lastResolvedDock"),
           let dock = ResolvedBrowserDock(rawValue: dockRaw) {
            resolvedDock = dock
        }
        resolvedDock = Self.computeDock(policy: dockPolicy, aspect: nil, previous: resolvedDock)

        if let tabRaw = defaults.string(forKey: "phos.workspace.bridgeSidebarTab"),
           let tab = BridgeSidebarTab(rawValue: tabRaw) {
            bridgeSidebarTab = tab
        }
        if let stageRaw = defaults.string(forKey: "phos.workspace.bridgeStageMode"),
           let stage = BridgeStageMode(rawValue: stageRaw) {
            bridgeStageMode = stage
        }

        let restoredMode = CanvasViewMode(rawValue: defaults.string(forKey: "phos.workspace.viewMode." + mode.rawValue) ?? "") ?? .automatic
        viewport.mode = restoredMode
        if restoredMode != .manual {
            preferredNonManualMode[mode] = restoredMode
        }
        if defaults.object(forKey: "phos.workspace.browser") != nil { browserVisible = defaults.bool(forKey: "phos.workspace.browser") }
        if defaults.object(forKey: "phos.workspace.inspector") != nil { inspectorVisible = defaults.bool(forKey: "phos.workspace.inspector") }
        if defaults.object(forKey: "phos.workspace.browserWidth") != nil { browserWidth = CGFloat(defaults.double(forKey: "phos.workspace.browserWidth")) }
        if defaults.object(forKey: "phos.workspace.inspectorWidth") != nil { inspectorWidth = CGFloat(defaults.double(forKey: "phos.workspace.inspectorWidth")) }
        #if !PHOS_TESTING && !PHOS_APP_TESTING && !PHOS_QA
        if defaults.object(forKey: "phos.workspace.lockViewportOnSwitch") != nil { lockViewportOnSwitch = defaults.bool(forKey: "phos.workspace.lockViewportOnSwitch") }
        #else
        if defaults !== UserDefaults.standard, defaults.object(forKey: "phos.workspace.lockViewportOnSwitch") != nil {
            lockViewportOnSwitch = defaults.bool(forKey: "phos.workspace.lockViewportOnSwitch")
        }
        #endif
        if !defaults.bool(forKey: "phos.workspace.compactInspectorV3") {
            inspectorWidth = inspectorWidth == 330 ? 264 : min(max(inspectorWidth, 248), 304)
            defaults.set(true, forKey: "phos.workspace.compactInspectorV3")
        }
    }

    static func computeDock(policy: EditBrowserDockPolicy, aspect: CGFloat?, previous: ResolvedBrowserDock) -> ResolvedBrowserDock {
        switch policy {
        case .lockedLeft: return .left
        case .lockedBottom: return .bottom
        case .auto:
            guard let aspect, aspect.isFinite, aspect > 0 else { return previous }
            if aspect < 0.90 { return .left }
            if aspect > 1.12 { return .bottom }
            return previous
        }
    }

    func updateAutoDock(aspect: CGFloat?, immediate: Bool = false, cropActive: Bool = false) {
        if let aspect, aspect.isFinite, aspect > 0 {
            lastKnownAspect = aspect
        }
        autoDockTask?.cancel()
        autoDockTask = nil
        if dockPolicy != .auto {
            let locked = Self.computeDock(policy: dockPolicy, aspect: aspect ?? lastKnownAspect, previous: resolvedDock)
            if resolvedDock != locked { resolvedDock = locked }
            return
        }
        guard !cropActive else { return }
        let target = Self.computeDock(policy: .auto, aspect: aspect ?? lastKnownAspect, previous: resolvedDock)
        guard target != resolvedDock else { return }
        if immediate {
            resolvedDock = target
            return
        }
        autoDockTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 220_000_000)
            guard !Task.isCancelled, let self, self.dockPolicy == .auto else { return }
            let finalTarget = Self.computeDock(policy: .auto, aspect: self.lastKnownAspect, previous: self.resolvedDock)
            if self.resolvedDock != finalTarget { self.resolvedDock = finalTarget }
        }
    }

    var isAutoDockEnabled: Bool { dockPolicy == .auto }

    func toggleAutoDock() {
        if dockPolicy == .auto {
            dockPolicy = resolvedDock == .left ? .lockedLeft : .lockedBottom
        } else {
            dockPolicy = .auto
        }
    }

    var usesFill: Bool { viewport.mode == .fill }
    var viewingTitle: String { viewport.mode == .manual ? "自定" : usesFill ? "铺满" : "适合" }

    private func preferredMode(for workspaceMode: WorkspaceMode) -> CanvasViewMode {
        if let raw = defaults?.string(forKey: "phos.workspace.viewMode." + workspaceMode.rawValue),
           let saved = CanvasViewMode(rawValue: raw), saved != .manual {
            return saved
        }
        return preferredNonManualMode[workspaceMode] ?? .automatic
    }

    func resetManualViewport() {
        if viewport.mode == .manual {
            viewport.mode = preferredMode(for: mode)
        }
        viewport.editedImageCenter = CGPoint(x: 0.5, y: 0.5)
        viewport.screenPixelsPerEditedPixel = 1
    }

    func clampViewportCenterForSwitch() {
        guard viewport.mode == .manual else { return }
        viewport.editedImageCenter = CGPoint(
            x: min(max(viewport.editedImageCenter.x, 0.05), 0.95),
            y: min(max(viewport.editedImageCenter.y, 0.05), 0.95)
        )
    }
}

/// All frames, preferred width constraints and precision-safe bounds have one owner.
struct WorkspaceLayout {
    let canvas, safeCanvas, browser, inspector, rail, navigation, viewing, actions, title, drag, status: CGRect
    static let toolHeight: CGFloat = 36
    static let buttonSide: CGFloat = 28
    static let minimumSize = CGSize(width: 1200, height: 780)

    static func resolve(size: CGSize, topInset: CGFloat = 0, browserVisible: Bool = true,
                        inspectorVisible: Bool = true, mode: WorkspaceMode = .edit,
                        dock: ResolvedBrowserDock = .left,
                        browserWidth: CGFloat = 212, inspectorWidth: CGFloat = 264,
                        isFullScreen: Bool = false) -> Self {
        let w = max(size.width, minimumSize.width), h = max(size.height, minimumSize.height)
        let y = topInset + 12, bodyY = topInset + 64, bottom = h - 38
        let navX: CGFloat = isFullScreen ? 12 : 88
        let navigation = CGRect(x: navX, y: y, width: 100, height: toolHeight)
        let viewing = CGRect(x: navX + 112, y: y, width: 208, height: toolHeight)
        let actions = CGRect(x: w - 220, y: y, width: 208, height: toolHeight)

        if mode == .browse {
            let maxIW = min(312, w - (browserVisible ? 208 : 0) - 608)
            let iw = min(max(inspectorWidth, 248), max(248, maxIW))
            let maxBW = min(260, w - (inspectorVisible ? iw : 0) - 608)
            let bw = min(max(browserWidth, 208), max(208, maxBW))
            let inspector = CGRect(x: w - iw - 12, y: bodyY, width: iw, height: bottom - bodyY)
            let browser = CGRect(x: 12, y: bodyY, width: bw, height: bottom - bodyY)
            let left = browserVisible ? browser.maxX + 12 : 20
            let right = inspectorVisible ? inspector.minX - 12 : w - 16
            let safe = CGRect(x: left, y: bodyY, width: max(1, right - left), height: max(100, bottom - bodyY))
            return Self(canvas: CGRect(x: 0, y: 0, width: w, height: h), safeCanvas: safe,
                        browser: browser, inspector: inspector,
                        rail: .zero,
                        navigation: navigation, viewing: viewing, actions: actions,
                        title: CGRect(x: viewing.maxX + 20, y: y, width: max(0, actions.minX - viewing.maxX - 40), height: toolHeight),
                        drag: CGRect(x: isFullScreen ? 0 : 80, y: topInset, width: w - (isFullScreen ? 0 : 80), height: 60),
                        status: CGRect(x: 0, y: h - 29, width: w, height: 29))
        }

        let hasList = dock == .left && browserVisible
        let iw = min(max(inspectorWidth, 248), min(304, hasList ? w - 196 - 652 : w - 648))
        let bw = min(max(browserWidth, 196), hasList ? min(260, w - iw - 652) : 260)
        let inspector = CGRect(x: w - iw - 56, y: bodyY, width: iw, height: bottom - bodyY)
        let browser = dock == .left
            ? CGRect(x: 12, y: bodyY, width: bw, height: bottom - bodyY)
            : CGRect(x: 12, y: bottom - 122, width: (inspectorVisible ? inspector.minX - 12 : w - 56) - 12, height: 122)
        let left = (dock == .left && browserVisible) ? browser.maxX + 12 : 20
        let right = inspectorVisible ? inspector.minX - 12 : w - 56
        let safeBottom = (dock == .bottom && browserVisible) ? browser.minY - 12 : bottom
        let safe = CGRect(x: left, y: bodyY, width: max(1, right - left), height: max(100, safeBottom - bodyY))
        return Self(canvas: CGRect(x: 0, y: 0, width: w, height: h), safeCanvas: safe,
                    browser: browser, inspector: inspector,
                    rail: CGRect(x: w - 48, y: bodyY, width: 36, height: 196),
                    navigation: navigation, viewing: viewing, actions: actions,
                    title: CGRect(x: viewing.maxX + 20, y: y, width: max(0, actions.minX - viewing.maxX - 40), height: toolHeight),
                    drag: CGRect(x: isFullScreen ? 0 : 80, y: topInset, width: w - (isFullScreen ? 0 : 80), height: 60),
                    status: CGRect(x: 0, y: h - 29, width: w, height: 29))
    }

    static func buttonFrame(_ index: Int, vertical: Bool = false) -> CGRect {
        CGRect(x: vertical ? 4 : 4 + CGFloat(index) * 32,
               y: vertical ? 4 + CGFloat(index) * 32 : 4, width: buttonSide, height: buttonSide)
    }
}

enum WorkspacePresentation: String, Identifiable, CaseIterable {
    case export, batch, batchExportReport, proofingExport, clientReceipts, cloudGalleries, contactSheet, merge, sync, snapshots, batchRename, organizeFiles, cardImport, error, update, photoAI, nativeAI, modelHub
    case welcomeGuide, userManual, shortcuts, cameraSupport, themeCustomizer
    var id: String { rawValue }
}

/// The only workspace sheet presenter. Existing feature views can still raise AppState flags.
@MainActor
final class WorkspaceSheetRouter: ObservableObject {
    private final class Owner {
        weak var router: WorkspaceSheetRouter?
        init(_ router: WorkspaceSheetRouter) { self.router = router }
    }
    private static var legacyOwners: [ObjectIdentifier: Owner] = [:]
    private static var activeRouters: [ObjectIdentifier: Owner] = [:]
    @Published private(set) var presented: WorkspacePresentation?
    private(set) var pending: [WorkspacePresentation] = []
    private var dismissing: WorkspacePresentation?
    var nativePanelOpen = false
    private var pendingNativePanel: (@MainActor () -> Void)?
    private var observations: [AnyCancellable] = []
    let state: AppState
    weak var window: NSWindow?
    private(set) var errorMessage = ""

    init(state: AppState) {
        self.state = state
        Self.activeRouters = Self.activeRouters.filter { $0.value.router != nil }
        Self.activeRouters[ObjectIdentifier(self)] = Owner(self)
        func watch(_ publisher: Published<Bool>.Publisher, _ route: WorkspacePresentation) {
            publisher.removeDuplicates().receive(on: RunLoop.main)
                .sink { [weak self] isOn in
                    if isOn {
                        self?.requestLegacy(route)
                    } else {
                        self?.dismissLegacyIfNeeded(route)
                    }
                }.store(in: &observations)
        }
        watch(state.$showPhotoAI, .photoAI)
        watch(state.$showNativeAISheet, .nativeAI)
        watch(state.$showModelHub, .modelHub)
        watch(state.$showWelcomeGuide, .welcomeGuide)
        watch(state.$showThemeCustomizer, .themeCustomizer)
        watch(state.$showUserManual, .userManual)
        watch(state.$showShortcuts, .shortcuts)
        watch(state.$showCameraSupport, .cameraSupport)
        watch(state.$showExport, .export); watch(state.$showBatch, .batch)
        watch(state.$showBatchExportReport, .batchExportReport)
        watch(state.$showProofingExport, .proofingExport)
        watch(state.$showClientReceipts, .clientReceipts)
        watch(state.$showCloudGalleries, .cloudGalleries)
        watch(state.$showContactSheet, .contactSheet)
        watch(state.$showMerge, .merge); watch(state.$showSync, .sync)
        watch(state.$showSnapshots, .snapshots)
        watch(state.$showBatchRename, .batchRename)
        watch(state.$showOrganizeFiles, .organizeFiles)
        watch(state.$showCardImport, .cardImport)
        watch(state.$showUpdateResult, .update)
        state.$workflowError.removeDuplicates().receive(on: RunLoop.main)
            .sink { [weak self] message in
                if let message {
                    self?.errorMessage = message
                    self?.requestLegacy(.error)
                } else {
                    self?.dismissLegacyIfNeeded(.error)
                }
            }.store(in: &observations)
    }

    private func dismissLegacyIfNeeded(_ route: WorkspacePresentation) {
        pending.removeAll { $0 == route }
        if presented == route {
            beginDismissal()
            // SwiftUI 通过状态置 false 关闭时，若尚未挂载 NSWindow sheet 或回调被跳过，需兜底清理 dismissing 避免死锁后续弹窗
            if window == nil || window?.attachedSheet == nil {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.dismissing == route, self.presented == nil, self.window?.attachedSheet == nil else { return }
                    self.didDismiss()
                }
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                    guard let self, self.dismissing == route, self.presented == nil, self.window?.attachedSheet == nil else { return }
                    self.didDismiss()
                }
            }
        }
    }

    private func requestLegacy(_ route: WorkspacePresentation) {
        Self.activeRouters = Self.activeRouters.filter { $0.value.router != nil }
        let key = ObjectIdentifier(state)
        let sameStateRouters = Self.activeRouters.values.compactMap(\.router).filter { $0.state === state }
        if let owner = Self.legacyOwners[key]?.router, owner !== self {
            if sameStateRouters.contains(where: { $0 === owner }) { return }
            Self.legacyOwners.removeValue(forKey: key)
        }
        // Shared AppState flags must not open the same form in every WindowGroup window.
        if Self.legacyOwners[key]?.router == nil {
            let ownsKeyWindow: Bool = {
                guard let window else { return true }
                if window.isKeyWindow || window.attachedSheet?.isKeyWindow == true { return true }
                if let keyWin = NSApp.keyWindow, keyWin.parent === window { return true }
                if window.childWindows?.contains(where: { $0.isKeyWindow }) == true { return true }
                return NSApp.keyWindow == nil
            }()
            guard sameStateRouters.count <= 1 || ownsKeyWindow else { return }
            Self.legacyOwners[key] = Owner(self)
        }
        request(route)
    }

    func resumeLegacyRequests() {
        for (flag, route) in [(state.showExport, WorkspacePresentation.export), (state.showBatch, .batch),
                              (state.showBatchExportReport, .batchExportReport),
                              (state.showProofingExport, .proofingExport),
                              (state.showClientReceipts, .clientReceipts),
                              (state.showCloudGalleries, .cloudGalleries),
                              (state.showContactSheet, .contactSheet),
                              (state.showMerge, .merge), (state.showSync, .sync), (state.showSnapshots, .snapshots),
                              (state.showBatchRename, .batchRename), (state.showOrganizeFiles, .organizeFiles),
                              (state.showCardImport, .cardImport),
                              (state.showPhotoAI, .photoAI), (state.showNativeAISheet, .nativeAI), (state.showModelHub, .modelHub),
                              (state.showWelcomeGuide, .welcomeGuide), (state.showThemeCustomizer, .themeCustomizer), (state.showUserManual, .userManual),
                              (state.showShortcuts, .shortcuts),
                              (state.showCameraSupport, .cameraSupport),
                              (state.showUpdateResult, .update), (state.workflowError != nil, .error)] where flag {
            if route == .error { errorMessage = state.workflowError ?? "" }
            requestLegacy(route)
        }
    }

    func request(_ route: WorkspacePresentation) {
        guard route != presented, route != dismissing, !pending.contains(route) else { return }
        if presented == nil && dismissing == nil && window?.attachedSheet == nil
            && !nativePanelOpen && pendingNativePanel == nil {
            presented = route
        } else {
            pending.append(route)
        }
    }

    /// A SwiftUI dismiss request can precede AppKit's actual sheet detachment.
    /// Reserve the next turn for one application-modal panel on the owning window.
    @discardableResult
    func presentNativePanel(after origin: WorkspacePresentation? = nil,
                            _ run: @escaping @MainActor () -> Void) -> Bool {
        guard presented == origin, dismissing == nil, !nativePanelOpen, pendingNativePanel == nil,
              let host = window, host.isVisible, origin != nil || host.attachedSheet == nil else { return false }
        pendingNativePanel = { [weak self, weak host] in
            guard let self, let host, host === self.window, host.isVisible else { return }
            run()
        }
        if let origin {
            dismissLegacyIfNeeded(origin)
        } else {
            resumePending()
        }
        return true
    }

    func beginDismissal() {
        guard let presented else { return }
        dismissing = presented
        self.presented = nil
    }

    func didDismiss() {
        let route = dismissing ?? presented
        presented = nil
        switch route {
        case .photoAI: state.showPhotoAI = false
        case .nativeAI: state.showNativeAISheet = false
        case .modelHub: state.showModelHub = false
        case .welcomeGuide: state.showWelcomeGuide = false
        case .themeCustomizer: state.showThemeCustomizer = false
        case .userManual: state.showUserManual = false
        case .shortcuts: state.showShortcuts = false
        case .cameraSupport: state.showCameraSupport = false
        case .export: state.showExport = false
        case .batch: state.showBatch = false
        case .batchExportReport: state.showBatchExportReport = false
        case .proofingExport: state.showProofingExport = false
        case .clientReceipts:
            state.showClientReceipts = false
            state.pendingEmptyReceipt = nil
        case .cloudGalleries: state.showCloudGalleries = false
        case .contactSheet: state.showContactSheet = false
        case .merge: state.showMerge = false
        case .sync: state.showSync = false
        case .snapshots: state.showSnapshots = false
        case .batchRename: state.showBatchRename = false
        case .organizeFiles: state.showOrganizeFiles = false
        case .cardImport: state.showCardImport = false
        case .error: state.workflowError = nil
        case .update: state.showUpdateResult = false
        case nil: break
        }
        dismissing = nil
        if pending.isEmpty, Self.legacyOwners[ObjectIdentifier(state)]?.router === self {
            Self.legacyOwners.removeValue(forKey: ObjectIdentifier(state))
        }
        // SwiftUI must finish removing the old sheet before another one is attached.
        DispatchQueue.main.async { [weak self] in self?.resumePending() }
    }

    func resumePending() {
        guard presented == nil, dismissing == nil, window?.attachedSheet == nil, !nativePanelOpen else { return }
        if let run = pendingNativePanel {
            pendingNativePanel = nil
            nativePanelOpen = true
            defer {
                nativePanelOpen = false
                DispatchQueue.main.async { [weak self] in self?.resumePending() }
            }
            run()
        } else if !pending.isEmpty {
            presented = pending.removeFirst()
        }
    }

    func handleAttachedSheetEnded() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.dismissing != nil && self.presented == nil && self.window?.attachedSheet == nil {
                self.didDismiss()
            } else {
                self.resumePending()
            }
        }
    }

    static func panelOwner(for state: AppState) -> WorkspaceSheetRouter? {
        let available = activeRouters.values.compactMap(\.router).filter { $0.state === state }
        return available.first(where: { $0.window === state.hostWindow && $0.window != nil })
            ?? available.first(where: { $0.window?.isKeyWindow == true })
            ?? legacyOwners[ObjectIdentifier(state)]?.router ?? available.first
    }

    static func dismissAllForTermination() {
        activeRouters = activeRouters.filter { $0.value.router != nil }
        for owner in activeRouters.values {
            owner.router?.dismissForTermination()
        }
        legacyOwners.removeAll()
    }

    func dismissForTermination() {
        pendingNativePanel = nil
        pending.removeAll()
        if presented != nil {
            beginDismissal()
        }
    }
}
