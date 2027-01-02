@testable import InteractionKit
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import CoreImage
import Combine
import Foundation

final class MainThreadWatchdog: @unchecked Sendable {
    private let lock = NSLock()
    private var lastAck: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
    private var phase: String = "init"
    private var stopped = false
    private let threshold: CFAbsoluteTime

    init(threshold: CFAbsoluteTime = 1.5) {
        self.threshold = threshold
    }

    func start() {
        updatePhase("started")
        let queue = DispatchQueue(label: "phos.hang.watchdog", qos: .userInteractive)
        queue.async { [weak self] in
            while let self {
                self.lock.lock()
                let isStopped = self.stopped
                let elapsed = CFAbsoluteTimeGetCurrent() - self.lastAck
                let currentPhase = self.phase
                self.lock.unlock()
                if isStopped { break }
                if elapsed > self.threshold {
                    let msg = String(format: "FAIL: HANG_DETECTED (phase: %@, main thread blocked for %.2fs > %.2fs)\n", currentPhase, elapsed, self.threshold)
                    FileHandle.standardError.write(Data(msg.utf8))
                    _exit(2)
                }
                DispatchQueue.main.async { [weak self] in
                    self?.recordBeat()
                }
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
    }

    func updatePhase(_ newPhase: String) {
        lock.lock()
        phase = newPhase
        lastAck = CFAbsoluteTimeGetCurrent()
        lock.unlock()
    }

    func recordBeat() {
        lock.lock()
        lastAck = CFAbsoluteTimeGetCurrent()
        lock.unlock()
    }

    func stop() {
        lock.lock()
        stopped = true
        lock.unlock()
    }
}

final class OffscreenTestWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

@main
struct HangAndUsabilityRegressionTest {
    @MainActor
    private static func stepMainRunLoop() {
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.015))
    }

    @MainActor
    static func main() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)

        var checks = 0
        @MainActor func check(_ condition: @autoclosure () -> Bool, _ name: String) {
            guard condition() else {
                FileHandle.standardError.write(Data("FAIL: \(name)\n".utf8))
                exit(1)
            }
            checks += 1
            print("PASS: \(name)")
            fflush(stdout)
        }

        @MainActor func pump(_ seconds: TimeInterval) async throws {
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline {
                stepMainRunLoop()
                try await Task.sleep(nanoseconds: 10_000_000)
            }
        }

        @MainActor func wait(_ timeout: TimeInterval = 3.0, _ condition: @escaping @MainActor () -> Bool) async throws {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if condition() { return }
                stepMainRunLoop()
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            throw NSError(domain: "HangAndUsabilityRegressionTest", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "async wait timed out after \(timeout)s"])
        }

        @MainActor func findAllViews<T: NSView>(in root: NSView, as type: T.Type) -> [T] {
            var found: [T] = []
            if let match = root as? T { found.append(match) }
            for sub in root.subviews {
                found.append(contentsOf: findAllViews(in: sub, as: type))
            }
            return found
        }

        // 备份并还原用户默认设置，避免污染本机状态
        let workspaceDefaultsKeys = [
            ExportPaths.key, AppLanguage.defaultsKey,
            "phos.workspace.mode", "phos.workspace.editDockPolicy", "phos.workspace.lastResolvedDock",
            "phos.workspace.browser", "phos.workspace.inspector",
            "phos.workspace.browserWidth", "phos.workspace.inspectorWidth",
            "phos.workspace.viewMode.browse", "phos.workspace.viewMode.edit",
            "phos.onboarding.completed.v1", "updateCheckDisabled"
        ]
        var backupDefaults: [String: Any?] = [:]
        for k in workspaceDefaultsKeys {
            backupDefaults[k] = UserDefaults.standard.object(forKey: k)
        }

        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("phos-hang-usability-\(UUID().uuidString)", isDirectory: true)
        let photoDir = tmpRoot.appendingPathComponent("photos", isDirectory: true)
        let exportDir = tmpRoot.appendingPathComponent("exports", isDirectory: true)
        try FileManager.default.createDirectory(at: photoDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: exportDir, withIntermediateDirectories: true)

        UserDefaults.standard.set(exportDir.path, forKey: ExportPaths.key)
        UserDefaults.standard.set(true, forKey: "phos.onboarding.completed.v1")
        UserDefaults.standard.set(true, forKey: "updateCheckDisabled")
        UserDefaults.standard.set("edit", forKey: "phos.workspace.mode")
        UserDefaults.standard.set(true, forKey: "phos.workspace.browser")
        UserDefaults.standard.set(true, forKey: "phos.workspace.inspector")

        let watchdog = MainThreadWatchdog(threshold: 1.5)
        defer {
            watchdog.stop()
            WorkspaceSheetRouter.dismissAllForTermination()
            for (k, v) in backupDefaults {
                if let v { UserDefaults.standard.set(v, forKey: k) }
                else { UserDefaults.standard.removeObject(forKey: k) }
            }
            try? FileManager.default.removeItem(at: tmpRoot)
        }

        // 准备 3 张测试图（避免直接命中不存在资源的分支）
        var photoURLs: [URL] = []
        for idx in 1...3 {
            let color = CIColor(red: 0.25 * Double(idx), green: 0.45, blue: 0.65, alpha: 1.0)
            let img = CIImage(color: color).cropped(to: CGRect(x: 0, y: 0, width: 480, height: 320))
            let cg = Engine.ctx.createCGImage(img, from: img.extent)!
            let url = photoDir.appendingPathComponent("hang_test_\(idx).png")
            let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
            CGImageDestinationAddImage(dest, cg, nil)
            check(CGImageDestinationFinalize(dest), "fixture image \(idx) created")
            photoURLs.append(url)
        }

        watchdog.start()
        watchdog.updatePhase("mount_workspace_window")

        let state = AppState()
        state.openFolder(photoDir)
        try await wait(5.0) { !state.folderLoading && state.items.count == 3 && state.source != nil && !state.previewing }
        check(state.items.count == 3 && state.source != nil, "folder opened cleanly and first photo ready")

        let rootViewContent = WorkspaceWindow(state: state)
            .environmentObject(state)
            .frame(width: 1280, height: 820)
        let host = NSHostingView(rootView: rootViewContent)
        host.frame = NSRect(x: 0, y: 0, width: 1280, height: 820)

        let window = OffscreenTestWindow(
            contentRect: NSRect(x: -3200, y: -3200, width: 1280, height: 820),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        window.displayIfNeeded()
        let initialModel = findAllViews(in: host, as: WorkspaceRootView.self).first?.model
        check(initialModel?.session.panelStage == .current
              && initialModel?.session.needsPanels(for: .edit) == true
              && initialModel?.session.needsPanels(for: .browse) == false,
              "initial display mounts the active workspace before background panels")
        try await pump(0.45)

        guard let rootView = findAllViews(in: host, as: WorkspaceRootView.self).first else {
            check(false, "locate WorkspaceRootView in NSHostingView tree")
            return
        }
        let model = rootView.model
        let firstBrowsers = findAllViews(in: host, as: WorkspaceBrowserView.self)
        try await wait(3) { model.session.panelStage == .all }
        check(model.session.needsPanels(for: .edit) && model.session.needsPanels(for: .browse, inspector: true)
              && firstBrowsers.count == 1, "idle updates prepare the second workspace and retain one browser")
        model.window = window
        model.router.window = window
        model.session.mode = .edit
        model.session.browserVisible = true
        model.session.inspectorVisible = true
        try await pump(0.25)

        // MARK: - 1. WorkspaceCommandHub 菜单栏实时绑定与启用状态
        watchdog.updatePhase("menu_command_hub")
        WorkspaceCommandHub.shared.bind(model)
        var hubChangeCount = 0
        let hubSub = WorkspaceCommandHub.shared.objectWillChange.sink { _ in
            hubChangeCount += 1
        }
        defer { hubSub.cancel() }

        check(WorkspaceCommandHub.shared.activeModel === model,
              "WorkspaceCommandHub binds mounted WorkspaceRootView model")
        check(model.enabled(.photoInfo) && model.enabled(.selectAllPhotos) && model.enabled(.smartExport) && model.enabled(.batch) && model.enabled(.crop),
              "initial edit state enables photoInfo, selectAllPhotos, smartExport, batch and crop")

        state.selectedPhotos = []
        try await pump(0.05)
        check(!model.enabled(.sync) && !state.shouldUseBatchForSmartExport,
              "sync disabled and smartExport targets single export when nothing multi-selected")

        state.selectedPhotos = [state.items[0].id, state.items[1].id]
        try await pump(0.05)
        check(model.enabled(.sync) && state.shouldUseBatchForSmartExport && model.enabled(.smartExport),
              "selecting 2 photos enables sync and switches smartExport to batch")

        let beforeHubChanges = hubChangeCount
        var pUndo = state.params; pUndo.exposure = 0.85
        state.commit(pUndo)
        try await pump(0.05)
        check(model.enabled(.undo) && hubChangeCount > beforeHubChanges,
              "parameter edit enables .undo and notifies WorkspaceCommandHub observers")
        model.perform(.undo)
        try await pump(0.05)
        check(abs(state.params.exposure) < 1e-4, "performing .undo restores exposure")

        // MARK: - 2. 遍历全部 Sheet（watchdog < 1.5s）
        state.lastBatchExportReport = BatchExportReport(
            rootID: UUID(),
            labelPrefix: "批量导出",
            directory: exportDir,
            settings: ExportSettings(),
            wasCancelled: false,
            outcomes: [
                BatchExportItemOutcome(
                    id: state.items[0].id,
                    displayName: state.items[0].url.lastPathComponent,
                    sourceURL: state.items[0].url,
                    virtualCopyID: nil,
                    cameraModel: "TestCam",
                    destinationURL: exportDir.appendingPathComponent("out.jpg"),
                    status: .succeeded(bytes: 512_000)
                )
            ],
            totalCount: 1
        )

        let sheetOpenClose: [(WorkspacePresentation, @MainActor () -> Void, @MainActor () -> Void)] = [
            (.export, { state.showExport = true }, { state.showExport = false }),
            (.batch, { state.showBatch = true }, { state.showBatch = false }),
            (.batchExportReport, { state.showBatchExportReport = true }, { state.showBatchExportReport = false }),
            (.proofingExport, { state.showProofingExport = true }, { state.showProofingExport = false }),
            (.clientReceipts, { state.showClientReceipts = true }, { state.showClientReceipts = false }),
            (.cloudGalleries, { state.showCloudGalleries = true }, { state.showCloudGalleries = false }),
            (.contactSheet, { state.showContactSheet = true }, { state.showContactSheet = false }),
            (.merge, { state.showMerge = true }, { state.showMerge = false }),
            (.sync, { state.showSync = true }, { state.showSync = false }),
            (.snapshots, { state.showSnapshots = true }, { state.showSnapshots = false }),
            (.batchRename, { state.showBatchRename = true }, { state.showBatchRename = false }),
            (.organizeFiles, { state.showOrganizeFiles = true }, { state.showOrganizeFiles = false }),
            (.cardImport, { state.showCardImport = true }, { state.showCardImport = false }),
            (.photoAI, { state.showPhotoAI = true }, { state.showPhotoAI = false }),
            (.nativeAI, { state.showNativeAISheet = true }, { state.showNativeAISheet = false }),
            (.modelHub, { state.showModelHub = true }, { state.showModelHub = false }),
            (.welcomeGuide, { state.showWelcomeGuide = true }, { state.showWelcomeGuide = false }),
            (.userManual, { state.showUserManual = true }, { state.showUserManual = false }),
            (.shortcuts, { state.shortcutGuideTab = 0; state.showShortcuts = true }, { state.showShortcuts = false }),
            (.cameraSupport, { state.showCameraSupport = true }, { state.showCameraSupport = false }),
            (.themeCustomizer, { state.showThemeCustomizer = true }, { state.showThemeCustomizer = false }),
            (.update, { state.showUpdateResult = true }, { state.showUpdateResult = false }),
            (.error, { state.workflowError = "测试错误弹窗文本" }, { state.workflowError = nil })
        ]

        check(Set(sheetOpenClose.map(\.0)) == Set(WorkspacePresentation.allCases),
              "sheet test list covers all \(WorkspacePresentation.allCases.count) WorkspacePresentation cases")

        for (route, openSheet, closeSheet) in sheetOpenClose {
            watchdog.updatePhase("sheet_\(route.rawValue)_open")
            openSheet()
            try await wait(3.0) { model.router.presented == route }
            if route == .shortcuts {
                for tab in [0, 1, 2] {
                    watchdog.updatePhase("sheet_shortcuts_tab_\(tab)")
                    state.shortcutGuideTab = tab
                    try await pump(0.08)
                }
            } else {
                try await pump(0.12)
            }
            check(model.router.presented == route, "sheet .\(route.rawValue) opened without hang")

            watchdog.updatePhase("sheet_\(route.rawValue)_close")
            closeSheet()
            try await wait(3.0) { model.router.presented == nil }
            try await pump(0.05)
        }

        // Inspect the effective AppKit settings, including a return to the folder-only
        // chooser after model packages. No interactive panel or model weights required.
        watchdog.updatePhase("model_import_panels")
        for slot in AIModelSlot.allCases + [AIModelSlot.semanticSearch] {
            // Every chooser is opened by a separate user action. Let AppKit service
            // events between actions, and time each synchronous creation as well.
            let began = ProcessInfo.processInfo.systemUptime
            let panel = ModelHubSheet.makeImportPanel(for: slot)
            let filesAllowed = slot != .semanticSearch
            let valid = panel.canChooseDirectories && panel.canChooseFiles == filesAllowed &&
                !panel.allowsMultipleSelection && !panel.treatsFilePackagesAsDirectories &&
                panel.allowedContentTypes.isEmpty
            let elapsed = ProcessInfo.processInfo.systemUptime - began
            print("MODEL_PANEL_SECONDS", slot.rawValue, elapsed)
            check(valid && elapsed < 1.5,
                  "model import panel accepts one \(filesAllowed ? "package or directory" : "directory only") for \(slot.rawValue)")
            try await pump(0.05)
        }

        // Exercise the actual SwiftUI/AppKit hand-off without putting up an
        // interactive system picker in the unattended suite.
        watchdog.updatePhase("receipt_panel_handoff")
        try await wait { window.attachedSheet == nil && model.router.presented == nil }
        for origin in [WorkspacePresentation.clientReceipts, .batch, .export] {
            model.present(origin)
            try await wait { model.router.presented == origin && window.attachedSheet != nil }
            var calls = 0
            var valid = false
            state.promptAndImportProofingCSV(router: model.router, after: origin) { panel in
                calls += 1
                valid = window.attachedSheet == nil && model.router.presented == nil &&
                    model.router.nativePanelOpen && !model.enabled(.importProofingSelection) &&
                    panel.canChooseFiles && !panel.canChooseDirectories && !panel.allowsMultipleSelection &&
                    panel.allowedContentTypes == [.commaSeparatedText]
                model.router.request(.shortcuts)
                state.promptAndImportProofingCSV(router: model.router) { _ in calls += 1; return nil }
                return nil
            }
            state.promptAndImportProofingCSV(router: model.router, after: origin) { _ in calls += 1; return nil }
            check(calls == 0 && model.router.presented == nil,
                  "receipt panel waits for .\(origin.rawValue) dismissal, including a double click")
            try await wait { calls > 0 && model.router.presented == .shortcuts }
            check(calls == 1 && valid && !model.router.nativePanelOpen && model.router.pending.isEmpty,
                  "receipt panel opens once after .\(origin.rawValue) detaches and drains the next sheet on cancel")
            try await wait { window.attachedSheet != nil }
            model.router.beginDismissal()
            try await wait { window.attachedSheet == nil && model.router.presented == nil }
            try await pump(0.08)
        }
        check(state.clientHistory.rounds.isEmpty && state.clientDelivery == nil && state.workflowError == nil,
              "cancelling the receipt chooser leaves the folder and history unchanged")
        do {
            let trial = AppState()
            trial.openFolder(photoDir)
            try await wait { trial.canImportClientReceipt && trial.source != nil }
            let route = WorkspaceSheetRouter(state: trial)
            route.window = window
            var dialogs = 0
            route.request(.clientReceipts)
            trial.promptAndImportProofingCSV(router: route, after: .batch) { _ in dialogs += 1; return nil }
            check(route.presented == .clientReceipts && dialogs == 0, "a stale sheet cannot dismiss the receipt manager")
            trial.promptAndImportProofingCSV(router: route, after: .clientReceipts) { _ in dialogs += 1; return nil }
            trial.folder = exportDir
            route.didDismiss()
            try await pump(0.1)
            check(dialogs == 0 && !route.nativePanelOpen, "switching projects cancels a queued receipt panel")
            trial.folder = photoDir
            trial.promptAndImportProofingCSV(router: route) { _ in
                dialogs += 1
                trial.folder = exportDir
                return exportDir.appendingPathComponent("unrelated.csv")
            }
            try await pump(0.1)
            check(dialogs == 1 && trial.workflowError == nil && trial.clientDelivery == nil && !route.nativePanelOpen,
                  "switching projects in a receipt panel discards the old file selection")
            trial.folder = photoDir
            route.request(.batch)
            trial.promptAndImportProofingCSV(router: route, after: .batch) { _ in dialogs += 1; return nil }
            route.dismissForTermination()
            route.didDismiss()
            try await pump(0.1)
            check(dialogs == 1 && route.presented == nil && !route.nativePanelOpen,
                  "termination cancels the pending receipt panel")
        }

        // MARK: - 3. 遍历 3 个 Popover（含 Qwen Tab）、5 Inspector 分类与 Browse/Edit 模式
        watchdog.updatePhase("popovers_and_inspector_categories")
        state.inspectorUI.showPresets = true
        try await pump(0.15)
        state.inspectorUI.showPresets = false
        try await pump(0.06)

        state.inspectorUI.showInformation = true
        try await pump(0.15)
        state.inspectorUI.showInformation = false
        try await pump(0.06)

        state.showNativeAI = true
        for tab in NativeAITab.allCases {
            watchdog.updatePhase("nativeAI_popover_\(tab.rawValue)")
            state.nativeAITab = tab
            try await pump(0.08)
        }
        check(NativeAITab.allCases.contains(.qwen) && state.showNativeAI,
              "NativeAI popover cycles through all 4 tabs including .qwen without hang")
        state.showNativeAI = false
        try await pump(0.06)

        for cat in InspectorCategory.allCases {
            watchdog.updatePhase("inspector_category_\(cat.rawValue)")
            state.inspectorUI.category = cat
            try await pump(0.06)
        }
        check(InspectorCategory.allCases.count == 5, "all 5 InspectorCategory tabs switched smoothly")

        for modeAction: WorkspaceCommandID in [.gridView, .compareView, .surveyView, .workspaceEdit] {
            watchdog.updatePhase("view_mode_\(modeAction.rawValue)")
            model.perform(modeAction)
            try await pump(0.08)
        }

        // MARK: - 4. 选片模式防事件吞噬 + CanvasInputView.isActive
        watchdog.updatePhase("browse_canvas_input_isolation")
        model.perform(.workspaceEdit)
        state.canvasDisplayMode = .single
        try await pump(0.2)
        if let canvasInputInEdit = findAllViews(in: host, as: CanvasInputView.self).first {
            check(canvasInputInEdit.isActive, "CanvasInputView is active in .edit single view")
        }

        model.perform(.workspaceBrowse)
        try await pump(0.2)
        check(model.session.needsPanels(for: .browse) && model.session.needsPanels(for: .edit)
              && findAllViews(in: host, as: WorkspaceBrowserView.self).first === firstBrowsers.first,
              "first browse keeps the editing browser mounted")
        let canvasViewsInBrowse = findAllViews(in: host, as: CanvasInputView.self)
        check(canvasViewsInBrowse.allSatisfy { !$0.isActive } && !state.temporaryPan,
              "CanvasInputView is inactive and temporaryPan cleared in .browse mode")

        let spaceDown = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil,
            characters: " ", charactersIgnoringModifiers: " ",
            isARepeat: false, keyCode: 49
        )!
        let handled1 = rootView.handleKeyDown(spaceDown)
        check(handled1 && model.session.quickReviewActive,
              "first Space key in .browse activates quickReviewActive cleanly")
        let handled2 = rootView.handleKeyDown(spaceDown)
        check(handled2 && !model.session.quickReviewActive,
              "second Space key in .browse exits quickReviewActive cleanly")

        model.perform(.workspaceEdit)
        state.canvasDisplayMode = .single
        try await pump(0.2)
        check(model.session.needsPanels(for: .browse) && model.session.needsPanels(for: .edit)
              && findAllViews(in: host, as: WorkspaceBrowserView.self).first === firstBrowsers.first,
              "return to edit keeps both panel trees and the same browser")
        let canvasViewsBackToEdit = findAllViews(in: host, as: CanvasInputView.self)
        check(!canvasViewsBackToEdit.isEmpty && canvasViewsBackToEdit.allSatisfy { $0.isActive },
              "returning to .edit single view restores CanvasInputView.isActive == true")

        // MARK: - 5. WorkspaceSheetRouter 嵌套 Popover + 状态关闭防死锁
        watchdog.updatePhase("router_nested_state_dismissal")
        state.showNativeAI = true
        try await pump(0.15)
        state.showNativeAISheet = true
        try await wait(3.0) { model.router.presented == .nativeAI }
        check(model.router.presented == .nativeAI, "NativeAISheet opens while NativeAI popover was active")

        // 仅置 false（不手调 didDismiss），验证兜底机制不锁死后续弹窗
        state.showNativeAISheet = false
        try await wait(3.0) { model.router.presented == nil }
        state.showModelHub = true
        try await wait(3.0) { model.router.presented == .modelHub }
        check(model.router.presented == .modelHub,
              "setting showNativeAISheet=false unlocks router immediately for subsequent showModelHub=true")
        state.showModelHub = false
        try await wait(3.0) { model.router.presented == nil }
        state.showNativeAI = false
        try await pump(0.08)

        // MARK: - 6. .browse 模式下照片信息弹窗
        watchdog.updatePhase("browse_photo_info")
        model.perform(.workspaceBrowse)
        model.session.quickReviewActive = true
        model.session.inspectorVisible = false
        state.inspectorUI.showInformation = false
        try await pump(0.08)

        model.perform(.photoInfo)
        try await pump(0.1)
        check(!model.session.quickReviewActive && model.session.inspectorVisible && state.inspectorUI.showInformation,
              ".photoInfo in .browse exits quickReviewActive and reveals inspector + info popover")
        model.perform(.photoInfo)
        try await pump(0.08)
        check(!state.inspectorUI.showInformation, "second .photoInfo toggles info popover off")
        model.perform(.workspaceEdit)
        try await pump(0.1)

        // MARK: - 7. RetouchSpot / RetouchPane 越界防护
        watchdog.updatePhase("retouch_bounds_safety")
        let spot1 = RetouchSpot(mode: .heal, pts: [[0.2, 0.2]])
        let spot2 = RetouchSpot(mode: .clone, pts: [[0.5, 0.5]])
        let spot3 = RetouchSpot(mode: .remove, pts: [[0.8, 0.8]])
        var rp = state.params
        rp.retouchSpots = [spot1, spot2, spot3]
        state.params = rp
        state.selectedRetouchSpotID = spot2.id

        let retouchHost = NSHostingView(rootView: RetouchPane().environmentObject(state).frame(width: 260, height: 320))
        retouchHost.layoutSubtreeIfNeeded()
        state.removeRetouchSpot(spot2.id)
        retouchHost.layoutSubtreeIfNeeded()
        check(state.params.retouchSpots.count == 2 && state.selectedRetouchSpotID == nil,
              "deleting selected middle RetouchSpot updates count and clears selectedRetouchSpotID safely")
        state.removeRetouchSpot(spot1.id)
        state.removeRetouchSpot(spot3.id)
        retouchHost.layoutSubtreeIfNeeded()
        check(state.params.retouchSpots.isEmpty, "RetouchPane survives deleting all spots without out-of-bounds crash")

        // MARK: - 8. 核心引擎 / IO 非阻塞与数据独立性
        watchdog.updatePhase("engine_io_nonblocking")
        var perspParams = EditParams()
        perspParams.perspectiveAuto = true
        let sampleImg = CIImage(color: CIColor(red: 0.3, green: 0.4, blue: 0.5))
            .cropped(to: CGRect(x: 0, y: 0, width: 640, height: 480))
        let t0 = CFAbsoluteTimeGetCurrent()
        let fastSize = Engine.preStraightenSize(sampleImg, perspParams, allowBlockingPerspectiveSolve: false)
        let tPre = CFAbsoluteTimeGetCurrent() - t0
        check(tPre < 0.1 && fastSize.width > 0 && fastSize.height > 0,
              "Engine.preStraightenSize(..., allowBlockingPerspectiveSolve: false) returns non-blocking in \(String(format: "%.4fs", tPre))")

        let concImg = CIImage(color: CIColor(red: 0.42, green: 0.33, blue: 0.61))
            .cropped(to: CGRect(x: 0, y: 0, width: 320, height: 240))
        let resolvedResults = await withTaskGroup(of: Engine.ResolvedPerspective?.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    Engine.resolvedPerspective(concImg, perspParams)
                }
            }
            var arr: [Engine.ResolvedPerspective?] = []
            for await res in group { arr.append(res) }
            return arr
        }
        check(resolvedResults.count == 8 && resolvedResults.allSatisfy { $0 != nil },
              "concurrent Engine.resolvedPerspective calls succeed without lock contention or crash")

        let tBokehStart = CFAbsoluteTimeGetCurrent()
        state.sampleBokehFocus(at: CGPoint(x: 0.5, y: 0.5))
        let tBokeh = CFAbsoluteTimeGetCurrent() - tBokehStart
        check(tBokeh < 0.1,
              "sampleBokehFocus returns asynchronously on main thread in \(String(format: "%.4fs", tBokeh))")

        let tCardsStart = CFAbsoluteTimeGetCurrent()
        let detectedCards = CameraCardDetector.detectMountedCards()
        let tCards = CFAbsoluteTimeGetCurrent() - tCardsStart
        let noSystemRootCard = detectedCards.allSatisfy { $0.volumeURL.standardizedFileURL.path != "/" }
        check(tCards < 2.0 && noSystemRootCard,
              "CameraCardDetector.detectMountedCards finishes in \(String(format: "%.4fs", tCards)) and excludes '/'")

        // CIImage(data:) 独立像素语义验证：删除临时文件后仍能完整光栅化（对应 LibRawEngine.decodeViaCLI 修复）
        let tempImgPath = tmpRoot.appendingPathComponent("ephemeral_raw_out.png")
        let cgTest = Engine.ctx.createCGImage(sampleImg, from: sampleImg.extent)!
        let destTest = CGImageDestinationCreateWithURL(tempImgPath as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destTest, cgTest, nil)
        check(CGImageDestinationFinalize(destTest), "wrote temporary PNG for CIImage(data:) independence test")
        let imgData = try Data(contentsOf: tempImgPath)
        let dataCIImage = CIImage(data: imgData)
        try FileManager.default.removeItem(at: tempImgPath)
        let renderedAfterDelete = dataCIImage.flatMap { Engine.ctx.createCGImage($0, from: $0.extent) }
        check(renderedAfterDelete?.width == 640 && renderedAfterDelete?.height == 480,
              "CIImage(data:) renders full 640x480 bitmap after source file deletion")

        window.orderOut(nil)
        watchdog.stop()
        print("ALL HANG AND USABILITY REGRESSION CHECKS PASSED: \(checks) checks")
        fflush(stdout)
    }
}
