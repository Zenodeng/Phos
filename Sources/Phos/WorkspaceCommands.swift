import SwiftUI
import AppKit

enum WorkspaceCommandID: String, CaseIterable {
    case undo, redo, openFolder, export, exportLastSettings, batch, merge, crop, beforeOriginal, beforeGeometry
    case copy, pasteAdjustments, sync, snapshots, fit, pixel100, fullResPreview, masks, brush, overlay, whiteBalance, autoWhiteBalance, autoTone, resetAllParams, cancelJob
    case clipping, reject, gridView, compareView, surveyView, referenceView, toggleEDR
    case createVirtualCopy, deleteVirtualCopy, exportXMP, importXMP, exportFolderXMP, toggleAutoSyncXMP
    case retouchTool, pointColorTool
    case nativeAIWorkspace, colorMatchTool, smartCulling, modelHub
    case softProof, guidedUpright
    case welcomeGuide, startTutorial, loadDemoPhotos, shortcuts, shortcutCustomization, tourBoxSettings, cameraSupport
}
@MainActor extension WorkspaceWindowModel {
    func enabled(_ command:WorkspaceCommandID) -> Bool {
        let s = state, ready = s.source != nil && !s.syncRunning
        switch command {
        case .cancelJob: return s.jobRunning && s.jobCancellation?.cancelled != true
        case .openFolder: return !s.syncRunning && folderPanel == nil && router.presented == nil
        case .undo: return ready && (s.history.canUndo || s.pendingPhotoEditID != nil || s.cropSession != nil || s.parameterNudge.hasPendingCommit)
        case .redo: return ready && s.history.canRedo && s.cropSession == nil
        case .export,.exportLastSettings,.batch: return ready && !s.jobRunning && s.cropSession == nil
        case .pasteAdjustments: return ready && s.copiedParams != nil && s.cropSession == nil
        case .sync: return ready && !s.jobRunning && !s.selectedPhotos.isEmpty && s.cropSession == nil
        case .merge: return ready && !s.mergeRunning && s.cropSession == nil
        case .pixel100,.beforeOriginal,.beforeGeometry,.clipping,.compareView,.referenceView,.retouchTool,.pointColorTool,.softProof,.guidedUpright,.resetAllParams:
            return ready && !s.cropMode
        case .reject,.createVirtualCopy,.exportXMP,.importXMP:
            return s.current != nil && !s.syncRunning
        case .deleteVirtualCopy:
            return s.current?.isVirtualCopy == true && !s.syncRunning
        case .gridView,.surveyView,.exportFolderXMP,.smartCulling:
            return !s.items.isEmpty && !s.syncRunning
        case .toggleEDR,.toggleAutoSyncXMP,.nativeAIWorkspace,.colorMatchTool,.modelHub,
             .welcomeGuide,.startTutorial,.loadDemoPhotos,.shortcuts,.shortcutCustomization,.tourBoxSettings,.cameraSupport:
            return true
        case .whiteBalance,.autoWhiteBalance: return ready && !s.cropMode && !s.previewing && !s.whiteBalanceRunning
        case .autoTone: return ready && !s.autoRunning && !s.previewing && !s.cropMode
        case .overlay: return ready && s.selectedMask != nil && !s.cropMode
        default: return ready
        }
    }
    func perform(_ command:WorkspaceCommandID, bypassTextInputGuard: Bool = false) {
        guard enabled(command) else { return }
        if !bypassTextInputGuard,
           let currentEvent = NSApp.currentEvent, currentEvent.type == .keyDown,
           window?.firstResponder is NSTextView || window?.firstResponder is NSTextField {
            let mods = currentEvent.modifierFlags.intersection([.command, .control, .option])
            let isPeripheralSignal = !mods.isEmpty || ShortcutKeyBinding.isExtendedFunctionKey(currentEvent.keyCode)
            if !isPeripheralSignal,
               [.crop,.brush,.masks,.pixel100,.beforeOriginal,.beforeGeometry,.whiteBalance,.autoWhiteBalance,.autoTone,.resetAllParams,.pasteAdjustments,.exportLastSettings,.clipping,.reject,.gridView,.compareView,.surveyView,.referenceView,.retouchTool,.pointColorTool].contains(command) {
                return
            }
        }
        switch command {
        case .undo: undo()
        case .redo: redo()
        case .openFolder: openFolder()
        case .export: present(.export)
        case .exportLastSettings: finishEditing(); state.exportCurrentWithLastSettings()
        case .batch: present(.batch)
        case .merge: present(.merge)
        case .sync: present(.sync)
        case .snapshots: present(.snapshots)
        case .copy: finishEditing(); state.copyAdjustments()
        case .pasteAdjustments: finishEditing(); state.pasteAdjustments()
        case .crop: finishEditing(); state.toggleCropMode()
        case .beforeOriginal: finishEditing(); state.showBefore.toggle()
        case .beforeGeometry: finishEditing(); state.splitComparison.toggle()
        case .fit: fit()
        case .pixel100: finishEditing(); state.oneToOne.toggle()
        case .fullResPreview: finishEditing(); state.fullResPreview.toggle()
        case .masks:
            finishEditing(); if state.cropSession != nil { state.finishCrop() }; session.inspectorVisible = true; state.inspectorUI.category = .masks
            state.whiteBalancePicker = false; state.pointColorPicker = false; state.retouchActive = false; state.showBefore = false; state.splitComparison = false
        case .brush: finishEditing(); state.activateBrush()
        case .overlay: state.showMaskOverlay.toggle()
        case .whiteBalance: finishEditing(); state.showBefore = false; state.splitComparison = false; state.bokehFocusPicker = false; state.whiteBalancePicker.toggle()
        case .autoWhiteBalance: finishEditing(); state.runAutoWhiteBalance()
        case .autoTone: finishEditing(); state.runAutoTone()
        case .resetAllParams: finishEditing(); state.resetAllParameters()
        case .cancelJob: state.cancelJobs()
        case .clipping: state.showClippingWarning.toggle()
        case .reject: finishEditing(); state.toggleReject()
        case .gridView: finishEditing(); state.canvasDisplayMode = state.canvasDisplayMode == .grid ? .single : .grid
        case .compareView: finishEditing(); state.canvasDisplayMode = state.canvasDisplayMode == .compare ? .single : .compare
        case .surveyView:
            finishEditing()
            if state.canvasDisplayMode == .compare && state.compareSubMode == .survey {
                state.canvasDisplayMode = .single
            } else {
                state.compareSubMode = .survey
                state.canvasDisplayMode = .compare
            }
        case .referenceView: finishEditing(); state.canvasDisplayMode = state.canvasDisplayMode == .reference ? .single : .reference
        case .toggleEDR: state.edrEnabled.toggle()
        case .createVirtualCopy: finishEditing(); state.createVirtualCopy()
        case .deleteVirtualCopy: finishEditing(); state.deleteVirtualCopy()
        case .exportXMP: finishEditing(); state.exportCurrentXMP()
        case .importXMP: finishEditing(); state.importXMP()
        case .exportFolderXMP: finishEditing(); state.exportFolderXMP()
        case .toggleAutoSyncXMP: state.autoSyncXMP.toggle()
        case .retouchTool:
            finishEditing(); session.inspectorVisible = true; state.inspectorUI.category = .detail
            state.retouchActive.toggle()
        case .pointColorTool:
            finishEditing(); session.inspectorVisible = true; state.inspectorUI.category = .color
            state.localPointColorMaskID = nil
            state.pointColorPicker.toggle()
        case .nativeAIWorkspace:
            finishEditing(); state.nativeAITab = .edit; state.showNativeAI = true
        case .colorMatchTool:
            finishEditing(); state.nativeAITab = .colorMatch; state.showNativeAI = true
        case .smartCulling:
            finishEditing()
            if state.cullingRunning { state.cancelSmartCulling() }
            else { state.runSmartCulling() }
        case .modelHub:
            finishEditing(); state.nativeAITab = .models; state.showNativeAI = true
        case .softProof:
            state.softProof.enabled.toggle()
        case .guidedUpright:
            finishEditing(); session.inspectorVisible = true; state.inspectorUI.category = .geometry
            state.guidedUprightActive.toggle()
        case .welcomeGuide:
            finishEditing(); state.showWelcomeGuide = true
        case .startTutorial:
            finishEditing(); state.loadDemoPhotos(startTutorial: true)
        case .loadDemoPhotos:
            finishEditing(); state.loadDemoPhotos(startTutorial: false)
        case .shortcuts:
            finishEditing(); state.shortcutGuideTab = 0; state.showShortcuts = true
        case .shortcutCustomization:
            finishEditing(); state.shortcutGuideTab = 1; state.showShortcuts = true
        case .tourBoxSettings:
            finishEditing(); state.shortcutGuideTab = 2; state.showShortcuts = true
        case .cameraSupport:
            finishEditing(); state.showCameraSupport = true
        }
    }

    @discardableResult
    func dispatchShortcutAction(_ actionID: String, tier: ParameterStepTier = .standard, bypassTextInputGuard: Bool = false) -> Bool {
        let s = state
        guard !s.syncRunning else { return false }

        if actionID.hasPrefix("param.") {
            let parts = actionID.split(separator: ".", maxSplits: 2)
            if parts.count == 3 {
                let paramID = String(parts[1])
                switch parts[2] {
                case "focus":
                    s.parameterNudge.focusParameter(paramID, revealInInspector: session.inspectorVisible)
                    return true
                case "inc":
                    return s.parameterNudge.adjust(paramID, direction: .increment, tier: tier)
                case "dec":
                    return s.parameterNudge.adjust(paramID, direction: .decrement, tier: tier)
                case "reset":
                    return s.parameterNudge.adjust(paramID, direction: .reset, tier: tier)
                default: break
                }
            }
        }

        switch actionID {
        case "cursor.prevParam":
            s.parameterNudge.stepCursor(delta: -1); return true
        case "cursor.nextParam":
            s.parameterNudge.stepCursor(delta: 1); return true
        case "activeParam.inc":
            return s.parameterNudge.adjust(s.activeParameterID, direction: .increment, tier: tier)
        case "activeParam.dec":
            return s.parameterNudge.adjust(s.activeParameterID, direction: .decrement, tier: tier)
        case "activeParam.fineInc":
            return s.parameterNudge.adjust(s.activeParameterID, direction: .increment, tier: .fine)
        case "activeParam.fineDec":
            return s.parameterNudge.adjust(s.activeParameterID, direction: .decrement, tier: .fine)
        case "hoveredParam.inc":
            if let hovered = s.hoveredParameterID, AdjustableParameterSpec.named(hovered) != nil {
                return s.parameterNudge.adjust(hovered, direction: .increment, tier: tier)
            }
            return s.parameterNudge.adjust(s.activeParameterID, direction: .increment, tier: .fine)
        case "hoveredParam.dec":
            if let hovered = s.hoveredParameterID, AdjustableParameterSpec.named(hovered) != nil {
                return s.parameterNudge.adjust(hovered, direction: .decrement, tier: tier)
            }
            return s.parameterNudge.adjust(s.activeParameterID, direction: .decrement, tier: .fine)
        case "activeParam.reset":
            return s.parameterNudge.adjust(s.activeParameterID, direction: .reset, tier: tier)
        case "hsl.prevBand":
            s.parameterNudge.cycleHSLBand(delta: -1); return true
        case "hsl.nextBand":
            s.parameterNudge.cycleHSLBand(delta: 1); return true
        case "hsl.cycleChannel":
            s.parameterNudge.cycleHSLChannel(); return true
        case "hsl.activeAdjustInc":
            return s.parameterNudge.adjustActiveHSL(direction: .increment, tier: tier)
        case "hsl.activeAdjustDec":
            return s.parameterNudge.adjustActiveHSL(direction: .decrement, tier: tier)
        case "brush.sizeDec":
            let id = (s.retouchActive && !s.cropMode) ? "retouchRadius" : "brushRadius"
            return s.parameterNudge.adjust(id, direction: .decrement, tier: tier)
        case "brush.sizeInc":
            let id = (s.retouchActive && !s.cropMode) ? "retouchRadius" : "brushRadius"
            return s.parameterNudge.adjust(id, direction: .increment, tier: tier)
        case "brush.featherDec":
            let id = (s.retouchActive && !s.cropMode) ? "retouchFeather" : "brushFeather"
            return s.parameterNudge.adjust(id, direction: .decrement, tier: tier)
        case "brush.featherInc":
            let id = (s.retouchActive && !s.cropMode) ? "retouchFeather" : "brushFeather"
            return s.parameterNudge.adjust(id, direction: .increment, tier: tier)
        case "mask.selectSubject":
            guard s.source != nil else { return false }
            finishEditing(); s.createMask(.subject)
            s.parameterNudge.showBriefMessage(title: L10n.tr("蒙版"), detail: L10n.tr("主体"))
            return true
        case "mask.selectSky":
            guard s.source != nil else { return false }
            finishEditing(); s.createMask(.sky)
            s.parameterNudge.showBriefMessage(title: L10n.tr("蒙版"), detail: L10n.tr("天空"))
            return true
        case "mask.addLinearGradient":
            guard s.source != nil else { return false }
            finishEditing(); s.createMask(.linear)
            s.parameterNudge.showBriefMessage(title: L10n.tr("蒙版"), detail: L10n.tr("线性渐变"))
            return true
        case "mask.addRadialGradient":
            guard s.source != nil else { return false }
            finishEditing(); s.createMask(.radial)
            s.parameterNudge.showBriefMessage(title: L10n.tr("蒙版"), detail: L10n.tr("径向渐变"))
            return true
        case "mask.addBrush":
            guard enabled(.brush) else { return false }
            perform(.brush, bypassTextInputGuard: bypassTextInputGuard)
            s.parameterNudge.showBriefMessage(title: L10n.tr("蒙版"), detail: L10n.tr("画笔"))
            return true
        case "mask.toggleInvert":
            guard s.source != nil, let selID = s.selectedMask, var m = s.params.masks.first(where: { $0.id == selID }) else { return false }
            finishEditing(); m.inverted.toggle(); s.updateMask(m)
            s.parameterNudge.showBriefMessage(title: L10n.tr("蒙版"), detail: L10n.tr(m.inverted ? "已反转选区" : "已取消反转"))
            return true
        case "mask.toggleOverlay":
            guard enabled(.overlay) else { return false }
            perform(.overlay, bypassTextInputGuard: bypassTextInputGuard)
            return true
        case "workflow.prevPhoto":
            selection.navigate(-1); return true
        case "workflow.nextPhoto":
            selection.navigate(1); return true
        case "workflow.ratingInc":
            s.stepRating(delta: 1); return true
        case "workflow.ratingDec":
            s.stepRating(delta: -1); return true
        case "workflow.pick":
            guard s.current != nil else { return false }
            finishEditing(); s.togglePick(); return true
        case "workflow.beforeOriginal":
            guard enabled(.beforeOriginal) else { return false }
            perform(.beforeOriginal, bypassTextInputGuard: bypassTextInputGuard); return true
        case "workflow.undo":
            guard enabled(.undo) else { return false }
            undo()
            s.parameterNudge.showBriefMessage(title: L10n.tr("撤销"), detail: L10n.tr("已撤销上一步"))
            return true
        case "workflow.redo":
            guard enabled(.redo) else { return false }
            redo()
            s.parameterNudge.showBriefMessage(title: L10n.tr("重做"), detail: L10n.tr("已重做上一步"))
            return true
        case "workflow.cropToggle":
            guard enabled(.crop) else { return false }
            perform(.crop, bypassTextInputGuard: bypassTextInputGuard); return true
        case "workflow.copyAdjustments":
            guard enabled(.copy) else { return false }
            perform(.copy, bypassTextInputGuard: bypassTextInputGuard)
            s.parameterNudge.showBriefMessage(title: L10n.tr("复制调整"), detail: L10n.tr("已复制当前参数"))
            return true
        case "workflow.pasteAdjustments":
            guard s.source != nil else { return false }
            perform(.pasteAdjustments, bypassTextInputGuard: bypassTextInputGuard); return true
        case "workflow.exportDialog":
            guard enabled(.export) else { return false }
            perform(.export, bypassTextInputGuard: bypassTextInputGuard); return true
        case "workflow.exportLastSettings":
            guard enabled(.exportLastSettings) else { return false }
            perform(.exportLastSettings, bypassTextInputGuard: bypassTextInputGuard); return true
        case "workflow.colorLabelRed":
            guard s.current != nil else { return false }
            finishEditing(); s.setColorLabel(.red)
            s.parameterNudge.showBriefMessage(title: L10n.tr("颜色标签"), detail: L10n.tr("红 (6)"))
            return true
        case "workflow.colorLabelYellow":
            guard s.current != nil else { return false }
            finishEditing(); s.setColorLabel(.yellow)
            s.parameterNudge.showBriefMessage(title: L10n.tr("颜色标签"), detail: L10n.tr("黄 (7)"))
            return true
        case "workflow.colorLabelGreen":
            guard s.current != nil else { return false }
            finishEditing(); s.setColorLabel(.green)
            s.parameterNudge.showBriefMessage(title: L10n.tr("颜色标签"), detail: L10n.tr("绿 (8)"))
            return true
        case "workflow.colorLabelBlue":
            guard s.current != nil else { return false }
            finishEditing(); s.setColorLabel(.blue)
            s.parameterNudge.showBriefMessage(title: L10n.tr("颜色标签"), detail: L10n.tr("蓝 (9)"))
            return true
        case "workflow.autoTone":
            guard enabled(.autoTone) else { return false }
            perform(.autoTone, bypassTextInputGuard: bypassTextInputGuard); return true
        case "workflow.autoWhiteBalance":
            guard enabled(.autoWhiteBalance) else { return false }
            perform(.autoWhiteBalance, bypassTextInputGuard: bypassTextInputGuard); return true
        case "workflow.resetAllParams":
            guard enabled(.resetAllParams) else { return false }
            perform(.resetAllParams, bypassTextInputGuard: bypassTextInputGuard); return true
        case "workflow.cropFlipAspect":
            guard s.source != nil else { return false }
            finishEditing(); s.flipCropAspect(); return true
        case "workflow.cropReset":
            guard s.source != nil else { return false }
            finishEditing(); s.resetCropOnly(); return true
        case "workflow.rotateLeft90":
            guard s.source != nil else { return false }
            finishEditing(); s.rotateBy90(clockwise: false); return true
        case "workflow.rotateRight90":
            guard s.source != nil else { return false }
            finishEditing(); s.rotateBy90(clockwise: true); return true
        case "workflow.whiteBalancePicker":
            guard enabled(.whiteBalance) else { return false }
            perform(.whiteBalance, bypassTextInputGuard: bypassTextInputGuard); return true
        case "workflow.retouchTool":
            guard enabled(.retouchTool) else { return false }
            perform(.retouchTool, bypassTextInputGuard: bypassTextInputGuard); return true
        case "workflow.pixel100":
            guard enabled(.pixel100) else { return false }
            perform(.pixel100, bypassTextInputGuard: bypassTextInputGuard); return true
        case "workflow.toggleSidebars":
            toggleSidebars(); return true
        case "workflow.toggleFullscreen":
            toggleFullscreen(); return true
        case "workflow.preset1":
            guard s.source != nil else { return false }
            finishEditing(); s.applyQuickPreset(index: 0); return true
        case "workflow.preset2":
            guard s.source != nil else { return false }
            finishEditing(); s.applyQuickPreset(index: 1); return true
        case "workflow.preset3":
            guard s.source != nil else { return false }
            finishEditing(); s.applyQuickPreset(index: 2); return true
        case "workflow.preset4":
            guard s.source != nil else { return false }
            finishEditing(); s.applyQuickPreset(index: 3); return true
        default:
            return false
        }
    }
}


struct WorkspaceMenuCommands: Commands {
    @ObservedObject private var language = AppLanguage.shared
    @ObservedObject var state: AppState
    @ObservedObject var history: History
    @FocusedValue(\.workspaceCommands) private var model
    private func available(_ id:WorkspaceCommandID) -> Bool { model?.enabled(id) == true }
    private func run(_ id:WorkspaceCommandID) { model?.perform(id) }
    var body: some Commands {
        CommandGroup(after: .appSettings) {
            Menu(L10n.tr("界面语言")) {
                ForEach(["system","zh-Hans","en"],id: \.self) { value in
                    Button { model?.finishEditing(); language.select(value) } label: {
                        if language.choice == value { Label(L10n.tr(value == "system" ? "跟随系统" : value == "en" ? "English" : "简体中文"),systemImage:"checkmark") }
                        else { Text(L10n.tr(value == "system" ? "跟随系统" : value == "en" ? "English" : "简体中文")) }
                    }
                }
            }
        }
        CommandGroup(replacing: .undoRedo) {
            Button(L10n.tr("撤销")) { run(.undo) }.keyboardShortcut("z").disabled(!available(.undo))
            Button(L10n.tr("重做")) { run(.redo) }.keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!available(.redo))
        }
        CommandGroup(after: .newItem) {
            Button(L10n.tr("打开文件夹…")) { run(.openFolder) }.keyboardShortcut("o").disabled(!available(.openFolder))
            Button(L10n.tr("导出当前照片…")) { run(.export) }.keyboardShortcut("e").disabled(!available(.export))
            Button(L10n.tr("按上次设置快速导出")) { run(.exportLastSettings) }.disabled(!available(.exportLastSettings))
            Button(L10n.tr("裁剪")) { run(.crop) }.keyboardShortcut("r").disabled(!available(.crop))
            Button(L10n.tr("批量导出…")) { run(.batch) }.disabled(!available(.batch))
            Button(L10n.tr("取消当前处理")) { run(.cancelJob) }.disabled(!available(.cancelJob))
            Button(L10n.tr("多重曝光合成…")) { run(.merge) }.keyboardShortcut("m", modifiers: [.command, .shift]).disabled(!available(.merge))
            Button(L10n.tr("前后对比")) { run(.beforeOriginal) }.keyboardShortcut("b").disabled(!available(.beforeOriginal))
            Button(L10n.tr("同几何分割对比")) { run(.beforeGeometry) }.keyboardShortcut("b",modifiers:[.command,.option]).disabled(!available(.beforeGeometry))
            Button(L10n.tr("复制调整")) { run(.copy) }.keyboardShortcut("c", modifiers: [.command, .shift]).disabled(!available(.copy))
            Button(L10n.tr("直接粘贴调整")) { run(.pasteAdjustments) }.disabled(!available(.pasteAdjustments))
            Button(L10n.tr("同步调整…")) { run(.sync) }.keyboardShortcut("v", modifiers: [.command, .shift]).disabled(!available(.sync))
            Button(L10n.tr("自动影调 (⌘U)")) { run(.autoTone) }.disabled(!available(.autoTone))
            Button(L10n.tr("自动白平衡 (⇧⌘U)")) { run(.autoWhiteBalance) }.disabled(!available(.autoWhiteBalance))
            Button(L10n.tr("重置全部参数 (⇧⌘R)")) { run(.resetAllParams) }.disabled(!available(.resetAllParams))
            Button(L10n.tr("命名快照…")) { run(.snapshots) }.keyboardShortcut("s", modifiers: [.command, .shift]).disabled(!available(.snapshots))
            Divider()
            Button(L10n.tr("创建虚拟副本")) { run(.createVirtualCopy) }.keyboardShortcut("'", modifiers: [.command]).disabled(!available(.createVirtualCopy))
            Button(L10n.tr("删除虚拟副本")) { run(.deleteVirtualCopy) }.disabled(!available(.deleteVirtualCopy))
            Button(L10n.tr("导出当前 XMP 旁档")) { run(.exportXMP) }.disabled(!available(.exportXMP))
            Button(L10n.tr("从 XMP 旁档读取")) { run(.importXMP) }.disabled(!available(.importXMP))
            Button(L10n.tr("批量导出 XMP 旁档")) { run(.exportFolderXMP) }.disabled(!available(.exportFolderXMP))
            Toggle(L10n.tr("自动写入 XMP 旁档"), isOn: $state.autoSyncXMP)
        }
        CommandGroup(after: .toolbar) {
            Button(L10n.tr("A · 沉浸编辑")) { model?.session.mode = .immersive }
                .keyboardShortcut("a", modifiers: [.command, .control]).disabled(model == nil)
            Button(L10n.tr("B · 连续选片")) { model?.session.mode = .filmstrip }
                .keyboardShortcut("b", modifiers: [.command, .control]).disabled(model == nil)
            Button(L10n.tr("显示或隐藏照片浏览器")) { model?.session.browserVisible.toggle() }
                .keyboardShortcut("1", modifiers: [.command, .option]).disabled(model == nil)
            Button(L10n.tr("显示或隐藏调整面板")) { model?.session.inspectorVisible.toggle() }
                .keyboardShortcut("2", modifiers: [.command, .option]).disabled(model == nil)
            Button(L10n.tr("适合窗口")) { run(.fit) }.keyboardShortcut("0").disabled(!available(.fit))
            Button(L10n.tr("1:1 检查")) { run(.pixel100) }.keyboardShortcut("1").disabled(!available(.pixel100))
            Toggle(L10n.tr("全像素预览"), isOn: $state.fullResPreview)
                .keyboardShortcut("1", modifiers: [.command, .shift])
                .disabled(!available(.fullResPreview))
            Divider()
            Button(L10n.tr("单张视图")) { model?.state.canvasDisplayMode = .single }.disabled(model == nil)
            Button(L10n.tr("网格看片视图 (G)")) { run(.gridView) }.disabled(!available(.gridView))
            Button(L10n.tr("双图同步对比 (C)")) { run(.compareView) }.disabled(!available(.compareView))
            Button(L10n.tr("多图同屏选片 (N)")) { run(.surveyView) }.disabled(!available(.surveyView))
            Button(L10n.tr("参考锁定视图 (⇧R)")) { run(.referenceView) }.disabled(!available(.referenceView))
            Button(L10n.tr("高光/暗部溢出警示 (J)")) { run(.clipping) }.disabled(!available(.clipping))
            Button(L10n.tr("软打样 (⇧S)")) { run(.softProof) }.disabled(!available(.softProof))
            Button(L10n.tr("参考线透视校正")) { run(.guidedUpright) }.disabled(!available(.guidedUpright))
            Button(L10n.tr("切换 EDR 动态范围")) { run(.toggleEDR) }.disabled(!available(.toggleEDR))
            Button(L10n.tr("污点修复画笔")) { run(.retouchTool) }.disabled(!available(.retouchTool))
            Button(L10n.tr("点颜色取样")) { run(.pointColorTool) }.disabled(!available(.pointColorTool))
            Button(L10n.tr("淘汰 / 取消淘汰 (X)")) { run(.reject) }.disabled(!available(.reject))
            Divider()
            Button(L10n.tr("端侧原生 AI 工作台…")) { run(.nativeAIWorkspace) }.disabled(!available(.nativeAIWorkspace))
            Button(L10n.tr("参考图智能对色…")) { run(.colorMatchTool) }.disabled(!available(.colorMatchTool))
            Button(L10n.tr("智能挑片分析")) { run(.smartCulling) }.disabled(!available(.smartCulling))
            Button(L10n.tr("端侧 Core ML 模型中心…")) { run(.modelHub) }.disabled(!available(.modelHub))
        }
        CommandGroup(replacing: .help) {
            Button(L10n.tr("新手入门向导…")) { run(.welcomeGuide) }.disabled(!available(.welcomeGuide))
            Button(L10n.tr("开始 4 步交互演练")) { run(.startTutorial) }.disabled(!available(.startTutorial))
            Button(L10n.tr("载入内置练习样张")) { run(.loadDemoPhotos) }.disabled(!available(.loadDemoPhotos))
            Divider()
            Button(L10n.tr("快捷键速查…")) { run(.shortcuts) }
                .keyboardShortcut("/", modifiers: [.command])
                .disabled(!available(.shortcuts))
            Button(L10n.tr("快捷键与外设映射…")) { run(.shortcutCustomization) }
                .disabled(!available(.shortcutCustomization))
            Button(L10n.tr("TourBox 外设连接与表格映射…")) { run(.tourBoxSettings) }
                .disabled(!available(.tourBoxSettings))
            Button(L10n.tr("扩展与模型中心…")) { run(.modelHub) }.disabled(!available(.modelHub))
            Button(L10n.tr("查看支持的相机清单…")) { run(.cameraSupport) }.disabled(!available(.cameraSupport))
        }
    }
}
