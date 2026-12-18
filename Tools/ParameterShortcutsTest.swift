import AppKit
import CoreImage

@main
struct ParameterShortcutsTest {
    @MainActor
    static func main() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)

        var checks = 0
        func check(_ condition: @autoclosure () -> Bool, _ name: String) {
            guard condition() else {
                FileHandle.standardError.write(Data("FAIL: \(name)\n".utf8))
                exit(1)
            }
            checks += 1
            print("PASS: \(name)")
            fflush(stdout)
        }
        func wait(_ condition: @escaping @MainActor () -> Bool) async throws {
            for _ in 0..<2000 {
                if condition() { return }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            throw NSError(domain: "ParameterShortcutsTest", code: 1, userInfo: [NSLocalizedDescriptionKey: "async timeout"])
        }

        let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("phos-shortcuts-test-\(UUID().uuidString)", isDirectory: true)
        let photoDir = tmpRoot.appendingPathComponent("photos", isDirectory: true)
        let exportDir = tmpRoot.appendingPathComponent("exports", isDirectory: true)
        let keymapURL = tmpRoot.appendingPathComponent("settings/shortcuts.json")
        try FileManager.default.createDirectory(at: photoDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: exportDir, withIntermediateDirectories: true)
        let oldExportDir = UserDefaults.standard.string(forKey: ExportPaths.key)
        let oldLang = UserDefaults.standard.string(forKey: AppLanguage.defaultsKey)
        defer {
            if let oldExportDir { UserDefaults.standard.set(oldExportDir, forKey: ExportPaths.key) }
            else { UserDefaults.standard.removeObject(forKey: ExportPaths.key) }
            if let oldLang { AppLanguage.shared.select(oldLang) }
            else { AppLanguage.shared.select("system"); UserDefaults.standard.removeObject(forKey: AppLanguage.defaultsKey) }
            try? FileManager.default.removeItem(at: tmpRoot)
        }
        UserDefaults.standard.set(exportDir.path, forKey: ExportPaths.key)

        // 生成 2 张 16-bit PNG 测试图
        for i in 1...2 {
            let img = CIImage(color: CIColor(red: i == 1 ? 0.35 : 0.6, green: 0.45, blue: 0.55, alpha: 1))
                .cropped(to: CGRect(x: 0, y: 0, width: 240, height: 180))
            let cg = Engine.ctx.createCGImage(img, from: img.extent)!
            let url = photoDir.appendingPathComponent("sample_\(i).png")
            let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
            CGImageDestinationAddImage(dest, cg, nil)
            check(CGImageDestinationFinalize(dest), "fixture image \(i) written")
        }

        // 1. 键位模型与 F13-F20 / 预设 / JSON 往返测试
        let f13 = ShortcutKeyBinding(keyCode: ShortcutKeyBinding.ANSI.f13)
        let f20 = ShortcutKeyBinding(keyCode: ShortcutKeyBinding.ANSI.f20, modifiers: [.control, .option])
        check(f13.displayString == "F13" && f20.displayString == "⌃⌥F20", "F13-F20 formatting works without character lookup")

        let store = ShortcutKeymapStore(storageURL: keymapURL, loadSaved: false)
        check(store.binding(for: "cursor.prevParam")?.keyCode == ShortcutKeyBinding.ANSI.comma, "default preset binds comma")
        check(store.binding(for: "cursor.nextParam")?.keyCode == ShortcutKeyBinding.ANSI.period, "default preset binds period")
        check(store.binding(for: ShortcutActionCatalog.paramFocusID("exposure")) != nil &&
              store.binding(for: ShortcutActionCatalog.paramIncID("exposure")) != nil,
              "out-of-the-box default preset enables peripheral focus and direct adjust bindings without manual setup")
        let allDefaultKeys = Array(ShortcutKeymapStore.presetBindings(.peripheralDirect).values)
        check(Set(allDefaultKeys).count == allDefaultKeys.count, "default peripheral bindings have zero internal key collisions")

        // 模拟旧版 v1 仅 LR 极简文件：加载时自动升级为含外设直调的全功能配置
        let v1MinimalData = try JSONEncoder().encode(ShortcutKeymapPayload(version: 1, presetKind: nil, bindings: ShortcutKeymapStore.presetBindings(.lrCompatible)))
        let v1URL = tmpRoot.appendingPathComponent("settings/shortcuts-v1.json")
        try FileManager.default.createDirectory(at: v1URL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try v1MinimalData.write(to: v1URL)
        let upgradedV1 = ShortcutKeymapStore(storageURL: v1URL, loadSaved: true)
        check(upgradedV1.binding(for: ShortcutActionCatalog.paramIncID("exposure")) != nil, "untouched v1 default keymap upgrades automatically to peripheral-ready defaults")

        store.setBinding(f13, for: ShortcutActionCatalog.paramIncID("exposure"))
        store.setBinding(f13, for: ShortcutActionCatalog.paramIncID("contrast"), removeConflicts: true)
        check(store.binding(for: ShortcutActionCatalog.paramIncID("exposure")) == nil &&
              store.binding(for: ShortcutActionCatalog.paramIncID("contrast")) == f13,
              "conflict reassignment moves binding cleanly")
        store.applyPreset(.peripheralDirect)
        check(store.binding(for: ShortcutActionCatalog.paramFocusID("highlights")) != nil &&
              store.binding(for: ShortcutActionCatalog.paramIncID("exposure")) != nil,
              "peripheralDirect preset populates focus and direct adjust bindings")
        let exportedJSON = try store.exportJSONData()
        let reloaded = ShortcutKeymapStore(storageURL: keymapURL, loadSaved: true)
        check(reloaded.binding(for: ShortcutActionCatalog.paramIncID("exposure")) == store.binding(for: ShortcutActionCatalog.paramIncID("exposure")),
              "keymap persists to disk cleanly")
        try reloaded.importJSONData(exportedJSON)
        check(reloaded.bindings == store.bindings, "keymap JSON export/import round-trips identically")

        // 验证小键盘 + / - 与 Option / Shift 修饰倍率解析
        let eqEvent = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "=", charactersIgnoringModifiers: "=", isARepeat: false, keyCode: ShortcutKeyBinding.ANSI.equal)!
        let optEqEvent = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .option, timestamp: 0, windowNumber: 0, context: nil, characters: "=", charactersIgnoringModifiers: "=", isARepeat: false, keyCode: ShortcutKeyBinding.ANSI.equal)!
        let shiftNumPlusEvent = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.shift, .numericPad], timestamp: 0, windowNumber: 0, context: nil, characters: "+", charactersIgnoringModifiers: "+", isARepeat: false, keyCode: ShortcutKeyBinding.ANSI.numpadPlus)!
        let r1 = reloaded.resolve(event: eqEvent)
        let r2 = reloaded.resolve(event: optEqEvent)
        let r3 = reloaded.resolve(event: shiftNumPlusEvent)
        check(r1?.actionID == "activeParam.inc" && r1?.tier == .standard, "equals resolves to standard activeParam.inc")
        check(r2?.actionID == "activeParam.inc" && r2?.tier == .fine, "Option+equals resolves to fine activeParam.inc")
        check(r3?.actionID == "activeParam.inc" && r3?.tier == .coarse, "Shift+NumpadPlus resolves to coarse activeParam.inc")

        // 2. 初始化 AppState 与 WorkspaceWindowModel，测试三元参数动作与防抖合并
        let state = AppState()
        state.shortcutStore = store
        state.parameterNudge.commitDelayNanoseconds = 80_000_000 // 测试中加速至 80ms
        let session = WorkspaceSessionState(persist: false)
        let model = WorkspaceWindowModel(state: state, session: session)
        state.openFolder(photoDir)
        try await wait { state.source != nil && !state.previewing }

        let baseHistoryCount = state.history.stack.count
        let baseWrites = state.workMetrics.snapshot["sidecarWrite"] ?? 0

        // Focus 测试：切到高光，不应改变数值，只切焦点和展示 HUD
        check(model.dispatchShortcutAction(ShortcutActionCatalog.paramFocusID("highlights")), "focus highlights dispatches")
        check(state.activeParameterID == "highlights" && abs(state.params.highlights) < 1e-9 && state.parameterHUD?.parameterID == "highlights",
              "focus selects highlights without altering parameter value and opens HUD")

        // 连续 10 次触发 activeParam.inc（模拟外设旋钮快速旋转）
        for _ in 0..<10 {
            check(model.dispatchShortcutAction("activeParam.inc", tier: .standard), "activeParam.inc succeeds")
        }
        check(abs(state.params.highlights - 50.0) < 1e-6, "10 standard steps increase highlights to +50")
        check(state.parameterNudge.hasPendingCommit && model.enabled(.undo) && state.history.stack.count == baseHistoryCount,
              "burst nudges coalesce before timer commit and enable undo")

        // 等待防抖提交落盘
        try await wait { !state.parameterNudge.hasPendingCommit && !state.previewing }
        check(state.history.stack.count == baseHistoryCount + 1 && (state.workMetrics.snapshot["sidecarWrite"] ?? 0) == baseWrites + 1,
              "coalesced burst produces exactly 1 history entry and 1 sidecar write")

        // 一次撤销回到初始状态
        model.undo()
        check(abs(state.params.highlights) < 1e-6, "single undo reverts entire coalesced knob burst")

        // 三档步长测试：exposure 0.10 / 0.02 / 0.33
        check(model.dispatchShortcutAction(ShortcutActionCatalog.paramIncID("exposure"), tier: .standard), "exposure standard+")
        check(abs(state.params.exposure - 0.10) < 1e-6, "exposure standard step is +0.10 EV")
        check(model.dispatchShortcutAction(ShortcutActionCatalog.paramIncID("exposure"), tier: .fine), "exposure fine+")
        check(abs(state.params.exposure - 0.12) < 1e-6, "exposure fine step is +0.02 EV")
        check(model.dispatchShortcutAction(ShortcutActionCatalog.paramIncID("exposure"), tier: .coarse), "exposure coarse+")
        check(abs(state.params.exposure - 0.45) < 1e-6, "exposure coarse step is +0.33 EV")
        check(model.dispatchShortcutAction(ShortcutActionCatalog.paramResetID("exposure")), "exposure reset")
        check(abs(state.params.exposure) < 1e-9, "param reset restores exact default")
        state.parameterNudge.flushPendingCommit()

        // 游标循环测试（cursor.nextParam / prevParam）
        state.activeParameterID = "temperature"
        check(model.dispatchShortcutAction("cursor.nextParam") && state.activeParameterID == "tint", "nextParam advances temperature -> tint")
        check(model.dispatchShortcutAction("cursor.prevParam") && state.activeParameterID == "temperature", "prevParam goes back tint -> temperature")
        check(model.dispatchShortcutAction("cursor.prevParam") && state.activeParameterID == "saturation", "prevParam wraps to saturation")

        // 线性对比度步进测试（不受 response=1.8 压缩）
        check(model.dispatchShortcutAction(ShortcutActionCatalog.paramIncID("contrast"), tier: .standard), "contrast standard+")
        check(abs(state.params.contrast - 5.0) < 1e-6, "contrast keyboard step is linear +5")

        // 水平矫正角防黑角裁切联动测试
        check(model.dispatchShortcutAction(ShortcutActionCatalog.paramIncID("straighten"), tier: .coarse), "straighten coarse+")
        check(abs(state.params.straighten - 2.0) < 1e-6 && state.params.cropW < 0.99, "straighten nudge triggers inscribed crop auto-trim")
        check(model.dispatchShortcutAction("workflow.cropReset"), "crop reset")
        check(abs(state.params.straighten) < 1e-6 && abs(state.params.cropW - 1.0) < 1e-4, "workflow.cropReset restores geometry and full crop")

        // HSL 色相切换与调参
        let initialBand = state.inspectorUI.hslBand
        check(model.dispatchShortcutAction("hsl.nextBand") && state.inspectorUI.hslBand == (initialBand + 1) % 8, "hsl.nextBand advances HSL band")
        check(model.dispatchShortcutAction("hsl.cycleChannel") && state.activeParameterID == "hslActiveSat", "hsl.cycleChannel switches to Sat and focuses")
        check(model.dispatchShortcutAction("activeParam.inc", tier: .standard), "activeParam.inc adjusts active HSL Sat")
        check(abs(state.params.hsl[state.inspectorUI.hslBand].sat - 5.0) < 1e-6, "active HSL Sat updated to +5")

        // 画笔半径/软边（不污染照片历史栈）
        let preBrushHist = state.history.stack.count
        let oldRadius = state.brushRadius
        check(model.dispatchShortcutAction("brush.sizeInc", tier: .standard) && state.brushRadius > oldRadius, "brush.sizeInc enlarges brushRadius")
        check(state.history.stack.count == preBrushHist, "tool radius adjustment does not push photo history")

        // 批处理工作流：星级±1、标记、直接粘贴（保留目标裁切）、快速预设、一键导出、全复位
        check(model.dispatchShortcutAction("workflow.ratingInc") && state.current?.rating == 1, "ratingInc increments star rating")
        check(model.dispatchShortcutAction("workflow.ratingDec") && state.current?.rating == 0, "ratingDec decrements star rating")
        check(model.dispatchShortcutAction("workflow.pick") && state.current?.picked == true, "pick toggles flag")

        state.parameterNudge.flushPendingCommit()
        model.perform(.copy)
        state.select(1); try await wait { state.source != nil && !state.previewing }
        state.set(\.cropW, 0.75); state.endEdit()
        check(model.dispatchShortcutAction("workflow.pasteAdjustments"), "pasteAdjustments succeeds")
        check(abs(state.params.contrast - 5.0) < 1e-6 && abs(state.params.cropW - 0.75) < 1e-6, "pasteAdjustments applies tone/color while preserving target crop")

        check(model.dispatchShortcutAction("workflow.preset2"), "apply preset 2")
        check(state.params.mono == true, "preset 2 applies Black & White preset")

        check(model.dispatchShortcutAction("workflow.toggleSidebars") && !session.browserVisible && !session.inspectorVisible, "toggleSidebars hides both sidebars")
        check(model.dispatchShortcutAction("workflow.toggleSidebars") && session.browserVisible && session.inspectorVisible, "toggleSidebars restores both sidebars")

        check(model.dispatchShortcutAction("workflow.exportLastSettings"), "exportLastSettings starts export")
        try await wait { !state.exportRunning }
        let exportedFiles = try FileManager.default.contentsOfDirectory(at: exportDir, includingPropertiesForKeys: nil)
        check(!exportedFiles.isEmpty && state.jobFailures.isEmpty, "exportLastSettings writes output file cleanly")

        check(model.dispatchShortcutAction("workflow.resetAllParams") && state.params == EditParams(), "resetAllParams restores neutral EditParams")
        try await wait { !state.previewing }

        // 3. 本地化完整性校验（所有新增动作名称与分类均有英文翻译）
        AppLanguage.shared.select("en")
        let allActionTranslated = ShortcutActionCatalog.all.allSatisfy { action in
            !action.localizedTitle.unicodeScalars.contains { (0x4e00...0x9fff).contains($0.value) } &&
            !action.localizedSubtitle.unicodeScalars.contains { (0x4e00...0x9fff).contains($0.value) }
        }
        let allCatTranslated = ShortcutActionCategory.allCases.allSatisfy { L10n.tr($0.rawValue) != $0.rawValue }
        let allPresetTranslated = ShortcutPresetKind.allCases.allSatisfy { L10n.tr($0.title) != $0.title }
        check(allActionTranslated && allCatTranslated && allPresetTranslated, "all shortcut actions, categories and presets translate cleanly to English")
        AppLanguage.shared.select("zh-Hans")

        // 4. 真实窗口事件拦截验证：悬停 ↑ / ↓ 调参 vs 文本编辑放行
        let root = WorkspaceRootView(model: model)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1280, height: 820), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = root
        window.makeKeyAndOrderFront(nil)
        root.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 120_000_000)

        let beforePhotoIdx = state.currentIndex
        state.hoveredParameterID = "shadows"
        let hoverUp = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: ShortcutKeyBinding.ANSI.up)!
        check(root.handleKeyDown(hoverUp) && abs(state.params.shadows - 5.0) < 1e-6 && state.currentIndex == beforePhotoIdx,
              "hovered slider + Up arrow adjusts parameter instead of switching photo")
        state.hoveredParameterID = nil
        state.parameterNudge.flushPendingCommit()

        // 验证未悬停时，F13 绑定与 , / . 都能经由 WorkspaceRootView 路由触发
        store.setBinding(f13, for: ShortcutActionCatalog.paramIncID("exposure"))
        let f13Event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: ShortcutKeyBinding.ANSI.f13)!
        check(root.handleKeyDown(f13Event) && abs(state.params.exposure - 0.10) < 1e-6,
              "F13 custom peripheral binding routes through WorkspaceRootView")
        state.parameterNudge.flushPendingCommit()

        // 文本输入框聚焦时，普通按键（=/方向键）不被截走，但外设组合键（⌃⌥ / F13）依然生效
        let tf = NSTextField(frame: CGRect(x: 0, y: 0, width: 100, height: 22))
        root.addSubview(tf)
        window.makeFirstResponder(tf)
        let beforeExposure = state.params.exposure
        let textEq = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "=", charactersIgnoringModifiers: "=", isARepeat: false, keyCode: ShortcutKeyBinding.ANSI.equal)!
        check(!root.handleKeyDown(textEq) && abs(state.params.exposure - beforeExposure) < 1e-9,
              "active NSTextField receives typing keys without triggering parameter shortcuts")
        check(root.handleKeyDown(f13Event) && abs(state.params.exposure - (beforeExposure + 0.10)) < 1e-6,
              "peripheral F13 binding still adjusts exposure when search/text field kept focus")
        state.parameterNudge.flushPendingCommit()

        // 顶栏 A/B 切换按钮残留焦点时，普通参数快捷键与外设键均可正常使用
        let modeSeg = WorkspaceModeSegmentButton(frame: .zero)
        root.addSubview(modeSeg)
        window.makeFirstResponder(modeSeg)
        let beforeContrast = state.params.contrast
        let ctrlOptC = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.control, .option], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "c", charactersIgnoringModifiers: "c", isARepeat: false, keyCode: ShortcutKeyBinding.ANSI.c)!
        check(root.handleKeyDown(ctrlOptC) && abs(state.params.contrast - (beforeContrast + 5.0)) < 1e-6,
              "peripheral Ctrl+Opt+C adjusts contrast even when mode segment holds focus")
        state.parameterNudge.flushPendingCommit()

        // 验证单键 R(裁剪)、I(照片信息)、A(AI 修图) 与 ⌘C / ⌘V(拷贝/直接粘贴) 及输入框保护
        window.makeFirstResponder(nil)
        session.inspectorVisible = false
        state.inspectorUI.showInformation = false
        let keyR = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "r", charactersIgnoringModifiers: "r", isARepeat: false, keyCode: ShortcutKeyBinding.ANSI.r)!
        let keyI = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "i", charactersIgnoringModifiers: "i", isARepeat: false, keyCode: ShortcutKeyBinding.ANSI.i)!
        let keyA = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: ShortcutKeyBinding.ANSI.a)!
        let cmdC = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "c", charactersIgnoringModifiers: "c", isARepeat: false, keyCode: ShortcutKeyBinding.ANSI.c)!
        let cmdV = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "v", charactersIgnoringModifiers: "v", isARepeat: false, keyCode: ShortcutKeyBinding.ANSI.v)!

        check(root.handleKeyDown(keyR) && state.cropMode, "single key R enters crop mode")
        check(root.handleKeyDown(keyR) && !state.cropMode, "single key R exits crop mode cleanly")
        check(root.handleKeyDown(keyI) && state.inspectorUI.showInformation && session.inspectorVisible,
              "single key I reveals inspector and opens photo info popover")
        check(root.handleKeyDown(keyI) && !state.inspectorUI.showInformation,
              "single key I toggles photo info popover closed")

        // 先确保第 2 张照片处于默认零曝光状态，随后在第 1 张调整后按 ⌘C / ⌘V 跨图粘贴
        state.select(1); try await wait { state.source != nil && !state.previewing }
        state.commit(EditParams()); try await wait { !state.previewing }
        state.select(0); try await wait { state.source != nil && !state.previewing }
        state.set(\.exposure, 0.75); state.endEdit()
        state.copiedParams = nil
        check(root.handleKeyDown(cmdC) && abs((state.copiedParams?.exposure ?? 0) - 0.75) < 1e-6,
              "Cmd+C copies adjustments when no text field is active")
        state.select(1); try await wait { state.source != nil && !state.previewing }
        check(abs(state.params.exposure) < 1e-9, "second photo starts with neutral exposure")
        check(root.handleKeyDown(cmdV) && abs(state.params.exposure - 0.75) < 1e-6,
              "Cmd+V pastes adjustments directly onto selected photo")

        // 文本输入框聚焦时：单键 R/I/A 与 ⌘C/⌘V 必须全部放行，不截走文字输入与文本剪贴板操作
        window.makeFirstResponder(tf)
        state.set(\.exposure, 0.10); state.endEdit()
        check(!root.handleKeyDown(keyR) && !state.cropMode, "active NSTextField ignores single key R")
        check(!root.handleKeyDown(keyI) && !state.inspectorUI.showInformation, "active NSTextField ignores single key I")
        check(!root.handleKeyDown(keyA) && !state.showNativeAI, "active NSTextField ignores single key A")
        check(!root.handleKeyDown(cmdC) && abs((state.copiedParams?.exposure ?? 0) - 0.75) < 1e-6,
              "active NSTextField preserves native Cmd+C text copy without overwriting copiedParams")
        check(!root.handleKeyDown(cmdV) && abs(state.params.exposure - 0.10) < 1e-6,
              "active NSTextField preserves native Cmd+V text paste without applying photo edits")

        window.makeFirstResponder(nil)
        state.showNativeAI = false
        check(root.handleKeyDown(keyA) && state.showNativeAI && state.nativeAITab == .edit,
              "single key A opens on-device AI Edit studio when editing photos")
        let keyEsc = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: ShortcutKeyBinding.ANSI.escape)!
        check(root.handleKeyDown(keyEsc) && !state.showNativeAI,
              "Escape dismisses AI Edit popover cleanly")
        state.inspectorUI.showInformation = true
        check(root.handleKeyDown(keyEsc) && !state.inspectorUI.showInformation,
              "Escape dismisses photo info popover cleanly")

        // 验证 ⌘A 全选可见照片、⌘D 清除多选，以及输入框聚焦时保留文本全选
        let cmdA = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: ShortcutKeyBinding.ANSI.a)!
        let cmdD = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "d", charactersIgnoringModifiers: "d", isARepeat: false, keyCode: ShortcutKeyBinding.ANSI.d)!
        state.selectedPhotos = []
        check(root.handleKeyDown(cmdA) && !state.selectedPhotos.isEmpty && state.selectedPhotos.count == state.visiblePhotoIndices.count,
              "Cmd+A selects all visible photos when no text field is active")
        check(root.handleKeyDown(cmdD) && state.selectedPhotos.isEmpty,
              "Cmd+D clears selected photos")
        window.makeFirstResponder(tf)
        check(!root.handleKeyDown(cmdA) && state.selectedPhotos.isEmpty,
              "active NSTextField preserves native Cmd+A text select-all")

        window.makeFirstResponder(nil)
        state.finishWindowWork()
        window.orderOut(nil); window.contentView = nil; window.close()

        print("ALL PARAMETER SHORTCUT TESTS PASSED: \(checks) checks")
    }
}
