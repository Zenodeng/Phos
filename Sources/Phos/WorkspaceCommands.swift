import SwiftUI
import AppKit
import Combine

enum WorkspaceCommandID: String, CaseIterable {
    case undo, redo, openFolder, export, exportLastSettings, batch, smartExport, exportProofingGallery, importProofingSelection, clientReceipts, undoClientMarks, exportContactSheet, merge, crop, beforeOriginal, beforeGeometry
    case copy, pasteAdjustments, pasteAllAdjustments, sync, snapshots, selectAllPhotos, deselectAllPhotos, fit, pixel100, fullResPreview, masks, brush, overlay, whiteBalance, autoWhiteBalance, autoTone, resetAllParams, cancelJob
    case clipping, reject, gridView, compareView, surveyView, referenceView, toggleEDR
    case createVirtualCopy, deleteVirtualCopy, exportXMP, importXMP, exportFolderXMP, toggleAutoSyncXMP
    case retouchTool, pointColorTool, photoInfo
    case nativeAIWorkspace, agentWorkspace, qwenAIWorkspace, colorMatchTool, smartCulling, modelHub
    case softProof, guidedUpright
    case welcomeGuide, userManual, startTutorial, loadDemoPhotos, shortcuts, shortcutCustomization, tourBoxSettings, cameraSupport, themeCustomization
    case workspaceBrowse, workspaceEdit, toggleDockPolicy, batchRename, organizeFiles, importFromCard, trashRejected, editInExternalEditor
}
@MainActor extension WorkspaceWindowModel {
    func enabled(_ command:WorkspaceCommandID) -> Bool {
        let s = state, ready = s.source != nil && s.visibleCurrentPhoto != nil && !s.syncRunning, writable = ready && !s.editingLocked
        if s.cropMode && [.gridView, .surveyView, .workspaceBrowse, .batchRename, .organizeFiles, .deleteVirtualCopy, .createVirtualCopy].contains(command) { return false }
        switch command {
        case .cancelJob: return s.jobRunning && s.jobCancellation?.cancelled != true && !s.mergeCancelling
        case .openFolder: return !s.syncRunning && !s.metadataWriting && folderPanel == nil && router.presented == nil
        case .undo: return writable && (s.history.canUndo || s.pendingPhotoEditID != nil || s.cropSession != nil || s.parameterNudge.hasPendingCommit)
        case .redo: return writable && s.history.canRedo && s.cropSession == nil
        case .export: return ready && !s.jobRunning && s.cropSession == nil
        case .exportLastSettings: return ready && !s.sidecarReadFailed && !s.jobRunning && s.cropSession == nil
        case .editInExternalEditor: return ready && !s.sidecarReadFailed && !s.jobRunning && s.cropSession == nil
        case .batch: return !s.visiblePhotoIndices.isEmpty && !s.syncRunning && !s.jobRunning && s.cropSession == nil
        case .exportProofingGallery, .exportContactSheet: return !s.visiblePhotoIndices.isEmpty && !s.syncRunning && !s.jobRunning && s.cropSession == nil
        case .clientReceipts: return !s.folderLoading && !s.metadataWriting && !s.jobRunning && !s.syncRunning && s.cropSession == nil && s.folder != nil
        case .undoClientMarks: return s.canUndoClientMarks && !s.folderLoading && !s.metadataWriting && enabled(.importProofingSelection)
        case .importProofingSelection: return s.canImportClientReceipt && !router.nativePanelOpen
        case .smartExport: return s.shouldUseBatchForSmartExport ? enabled(.batch) : enabled(.export)
        case .selectAllPhotos: return !s.visiblePhotoIndices.isEmpty && !s.syncRunning && s.cropSession == nil
        case .deselectAllPhotos: return !s.selectedPhotos.isEmpty && !s.syncRunning
        case .pasteAdjustments,.pasteAllAdjustments: return s.canPasteAdjustments
        case .sync: return s.canOfferSync
        case .copy: return s.visibleCurrentPhoto != nil && s.loadedPhotoID == s.visibleCurrentPhoto?.id && !s.syncRunning && !s.sidecarReadFailed && !s.cropMode
        case .merge: return !s.isSourceProtected && !s.visiblePhotoIndices.isEmpty && !s.jobRunning && s.cropSession == nil
        case .crop,.masks,.snapshots,.guidedUpright:
            return writable && (command == .crop ? true : !s.cropMode)
        case .pixel100,.beforeOriginal,.beforeGeometry,.clipping,.compareView,.referenceView,.softProof:
            return ready && !s.cropMode
        case .retouchTool,.pointColorTool,.resetAllParams:
            return writable && !s.cropMode
        case .exportXMP: return s.canExportCurrentXMP
        case .reject:
            return s.canMutateActiveTargets
        case .createVirtualCopy:
            return s.current != nil && !s.editingLocked && !s.syncRunning
        case .importXMP:
            return s.current != nil && !s.editingLocked && !s.syncRunning && !s.cropMode
        case .photoInfo:
            return s.current != nil && !s.syncRunning
        case .deleteVirtualCopy:
            return s.current?.isVirtualCopy == true && !s.editingLocked && !s.syncRunning
        case .gridView,.surveyView:
            return !s.items.isEmpty && !s.syncRunning
        case .exportFolderXMP:
            return !s.isSourceProtected && !s.visiblePhotoIndices.isEmpty && !s.jobRunning
        case .smartCulling:
            return s.cullingRunning || (!s.items.isEmpty && !s.folderLoading && !s.jobRunning)
        case .workspaceEdit:
            return !s.cropMode && !s.syncRunning && (s.items.isEmpty || !s.visiblePhotoIndices.isEmpty)
        case .startTutorial,.loadDemoPhotos:
            return !s.syncRunning && !s.jobRunning
        case .toggleEDR,.toggleAutoSyncXMP,.nativeAIWorkspace,.agentWorkspace,.qwenAIWorkspace,.colorMatchTool,.modelHub,
             .welcomeGuide,.userManual,.shortcuts,.shortcutCustomization,.tourBoxSettings,.cameraSupport,.themeCustomization,
             .workspaceBrowse,.toggleDockPolicy:
            return true
        case .importFromCard: return s.canUseCardImport && folderPanel == nil && router.presented == nil
        case .trashRejected:
            return !s.isSourceProtected && !s.jobRunning && !s.cropMode && !s.visibleRejectedIDs.isEmpty
        case .batchRename:
            return !s.isSourceProtected && !s.visiblePhotoIndices.isEmpty && !s.syncRunning && !s.jobRunning
        case .organizeFiles:
            return !s.visiblePhotoIndices.isEmpty && !s.syncRunning && !s.jobRunning
        case .whiteBalance,.autoWhiteBalance: return writable && !s.cropMode && !s.previewing && !s.whiteBalanceRunning
        case .autoTone: return writable && !s.autoRunning && !s.previewing && !s.cropMode
        case .overlay: return ready && !s.cropMode && s.selectedMask.map { id in s.params.masks.contains { $0.id == id } } == true
        case .brush: return writable && !s.cropMode
        default: return ready
        }
    }
    /// E01：进入 AI 工作台前先明确收尾裁剪草稿 —— 有改动则先提交裁剪（独立一步撤销），再让 AI 只作用于当前参数。
    private func finishCropBeforeAIToolIfNeeded() {
        guard state.cropSession != nil else { return }
        let dirty = state.hasDirtyCropDraft
        state.finishCrop()
        if dirty { state.status = L10n.tr("已先完成裁剪（可单独撤销），再进入 AI 工具") }
    }

    func perform(_ command:WorkspaceCommandID, bypassTextInputGuard: Bool = false) {
        guard enabled(command) else { return }
        if !bypassTextInputGuard,
           let currentEvent = NSApp.currentEvent, currentEvent.type == .keyDown,
           window?.firstResponder is NSTextView || window?.firstResponder is NSTextField {
            let mods = currentEvent.modifierFlags.intersection([.command, .control, .option])
            let isPeripheralSignal = !mods.isEmpty || ShortcutKeyBinding.isExtendedFunctionKey(currentEvent.keyCode)
            if !isPeripheralSignal,
               [.crop,.brush,.masks,.pixel100,.beforeOriginal,.beforeGeometry,.whiteBalance,.autoWhiteBalance,.autoTone,.resetAllParams,.pasteAdjustments,.exportLastSettings,.clipping,.reject,.gridView,.compareView,.surveyView,.referenceView,.retouchTool,.pointColorTool,.photoInfo,.nativeAIWorkspace].contains(command) {
                return
            }
        }
        if [.beforeOriginal, .beforeGeometry, .brush, .masks, .whiteBalance, .retouchTool, .pointColorTool, .guidedUpright].contains(command) {
            state.enterEditView()
        }
        switch command {
        case .undo: undo()
        case .redo: redo()
        case .openFolder: openFolder()
        case .export: present(.export)
        case .exportLastSettings: finishEditing(); state.exportCurrentWithLastSettings()
        case .editInExternalEditor: finishEditing(); state.editInExternalEditor()
        case .batch: present(.batch)
        case .exportProofingGallery: present(.proofingExport)
        case .clientReceipts: present(.clientReceipts)
        case .undoClientMarks: finishEditing(); state.undoLastClientMarks()
        case .importProofingSelection: finishEditing(); state.promptAndImportProofingCSV(router: router)
        case .exportContactSheet: present(.contactSheet)
        case .smartExport:
            if state.shouldUseBatchForSmartExport { present(.batch) }
            else { present(.export) }
        case .selectAllPhotos:
            selection.selectAllVisible()
            state.status = "已全选 \(state.selectedPhotos.count) 张照片"
        case .deselectAllPhotos:
            state.selectedPhotos = []
            state.status = "已清除多选"
        case .merge: present(.merge)
        case .sync: present(.sync)
        case .snapshots: present(.snapshots)
        case .copy: finishEditing(); state.copyAdjustments()
        case .pasteAdjustments: finishEditing(); state.pasteAdjustments()
        case .pasteAllAdjustments: finishEditing(); state.pasteAllAdjustments()
        case .crop: finishEditing(); state.toggleCropMode()
        case .beforeOriginal: finishEditing(); state.showBefore.toggle()
        case .beforeGeometry: finishEditing(); state.splitComparison.toggle()
        case .fit: fit()
        case .pixel100: finishEditing(); state.oneToOne.toggle()
        case .fullResPreview: finishEditing(); state.fullResPreview.toggle()
        case .masks:
            finishEditing(); if state.cropSession != nil { state.finishCrop() }; session.inspectorVisible = true; state.inspectorUI.category = .masks
            state.resetCanvasTools()
        case .brush: finishEditing(); state.enterBrushTool()
        case .overlay: state.showMaskOverlay.toggle()
        case .whiteBalance: finishEditing(); state.showBefore = false; state.splitComparison = false; state.bokehFocusPicker = false; state.whiteBalancePicker.toggle()
        case .autoWhiteBalance: finishEditing(); state.runAutoWhiteBalance()
        case .autoTone: finishEditing(); state.runAutoTone()
        case .resetAllParams: finishEditing(); state.resetAllParameters()
        case .cancelJob: state.cancelJobs()
        case .clipping: state.showClippingWarning.toggle()
        case .reject: finishEditing(); state.toggleRejectForActiveTargets()
        case .gridView:
            finishEditing()
            if session.mode == .browse && session.bridgeStageMode == .grid {
                session.mode = .edit; state.canvasDisplayMode = .single
            } else {
                session.mode = .browse; session.bridgeStageMode = .grid; state.canvasDisplayMode = .grid
            }
        case .compareView:
            finishEditing()
            if session.mode == .browse && session.bridgeStageMode == .compare {
                session.mode = .edit; state.canvasDisplayMode = .single
            } else {
                session.mode = .browse; session.bridgeStageMode = .compare; state.compareSubMode = .sideBySide; state.canvasDisplayMode = .compare
            }
        case .surveyView:
            finishEditing()
            if session.mode == .browse && session.bridgeStageMode == .survey {
                session.mode = .edit; state.canvasDisplayMode = .single
            } else {
                session.mode = .browse; session.bridgeStageMode = .survey; state.compareSubMode = .survey; state.canvasDisplayMode = .compare
            }
        case .referenceView: finishEditing(); state.enterEditView(session.mode == .edit && state.canvasDisplayMode == .reference ? .single : .reference)
        case .toggleEDR: state.edrEnabled.toggle()
        case .createVirtualCopy: finishEditing(); state.createVirtualCopy()
        case .deleteVirtualCopy: finishEditing(); state.confirmAndDeleteCurrentVirtualCopy(on: window)
        case .exportXMP: finishEditing(); state.exportCurrentXMP()
        case .importXMP: finishEditing(); state.importXMP()
        case .exportFolderXMP: finishEditing(); state.startExportFolderXMP(scope: state.defaultXMPBatchExportScope)
        case .toggleAutoSyncXMP: state.autoSyncXMP.toggle()
        case .retouchTool:
            finishEditing(); session.inspectorVisible = true; state.inspectorUI.category = .detail
            state.retouchActive.toggle()
        case .pointColorTool:
            finishEditing(); session.inspectorVisible = true; state.inspectorUI.category = .color
            state.localPointColorMaskID = nil
            state.pointColorPicker.toggle()
        case .photoInfo:
            finishEditing()
            if state.inspectorUI.showInformation {
                state.inspectorUI.showInformation = false
            } else {
                if session.mode == .browse && session.quickReviewActive {
                    session.quickReviewActive = false
                }
                session.inspectorVisible = true
                state.inspectorUI.showInformation = true
            }
        case .nativeAIWorkspace:
            finishCropBeforeAIToolIfNeeded()
            finishEditing()
            if session.mode == .browse {
                session.quickReviewActive = false
                session.mode = .edit
                state.canvasDisplayMode = .single
                state.workspaceSession = session
            }
            session.inspectorVisible = true
            state.nativeAITab = .edit
            if state.showNativeAI || state.showNativeAISheet {
                state.previewParamsLive(nil)
                state.showNativeAI = false
                state.showNativeAISheet = false
            } else {
                state.showNativeAI = true
            }
        case .agentWorkspace, .qwenAIWorkspace:
            // An empty workspace has no enabled inspector popover anchor.
            // Open the chat directly without changing the browser or editor layout.
            if command == .agentWorkspace && state.current == nil {
                state.nativeAITab = .agent
                state.showNativeAI = false
                state.showNativeAISheet = true
                return
            }
            finishCropBeforeAIToolIfNeeded()
            finishEditing()
            if session.mode == .browse {
                session.quickReviewActive = false
                session.mode = .edit
                state.canvasDisplayMode = .single
                state.workspaceSession = session
            }
            session.inspectorVisible = true
            state.nativeAITab = command == .agentWorkspace ? .agent : .qwen
            if !state.showNativeAISheet {
                state.showNativeAI = true
            }
        case .colorMatchTool:
            finishCropBeforeAIToolIfNeeded()
            finishEditing()
            session.quickReviewActive = false
            session.mode = .edit
            state.canvasDisplayMode = .single
            state.workspaceSession = session
            session.inspectorVisible = true
            state.nativeAITab = .colorMatch
            state.showNativeAI = true
        case .smartCulling:
            finishEditing()
            if state.cullingRunning { state.cancelSmartCulling() }
            else { state.runSmartCulling() }
        case .modelHub:
            finishEditing(); state.showModelHub = true
        case .softProof:
            state.softProof.enabled.toggle()
        case .guidedUpright:
            finishEditing(); session.inspectorVisible = true; state.inspectorUI.category = .geometry
            state.guidedUprightActive.toggle()
        case .welcomeGuide:
            finishEditing(); state.showWelcomeGuide = true
        case .themeCustomization:
            finishEditing(); state.showThemeCustomizer = true
        case .userManual:
            finishEditing(); state.showUserManual = true
        case .startTutorial:
            finishEditing()
            guard state.confirmLeaveCurrentPhotoInUI(on: window) else { return }
            var resetToFresh = true
            if let window, window.isVisible, DemoPhotoFactory.hasSavedEdits(in: DemoPhotoFactory.demoDirectory) {
                let alert = NSAlert()
                alert.messageText = L10n.tr("检测到已有演练编辑记录")
                alert.informativeText = L10n.tr("请选择「用全新副本重来」（旧练习旁档会自动备份保留）或继续上次进度。")
                alert.addButton(withTitle: L10n.tr("用全新副本重来"))
                alert.addButton(withTitle: L10n.tr("继续上次练习"))
                alert.addButton(withTitle: L10n.tr("取消"))
                switch alert.runModal() {
                case .alertFirstButtonReturn:
                    resetToFresh = true
                case .alertSecondButtonReturn:
                    resetToFresh = false
                default:
                    return
                }
            }
            state.loadDemoPhotos(startTutorial: true, resetToFreshCopy: resetToFresh)
        case .loadDemoPhotos:
            finishEditing()
            guard state.confirmLeaveCurrentPhotoInUI(on: window) else { return }
            state.loadDemoPhotos(startTutorial: false)
        case .shortcuts:
            finishEditing(); state.shortcutGuideTab = 0; state.showShortcuts = true
        case .shortcutCustomization:
            finishEditing(); state.shortcutGuideTab = 1; state.showShortcuts = true
        case .tourBoxSettings:
            finishEditing(); state.shortcutGuideTab = 2; state.showShortcuts = true
        case .cameraSupport:
            finishEditing(); state.showCameraSupport = true
        case .workspaceBrowse:
            finishEditing(); session.mode = .browse
        case .workspaceEdit:
            finishEditing()
            state.editSelection(in: session)
        case .toggleDockPolicy:
            finishEditing(); session.toggleAutoDock()
        case .batchRename:
            present(.batchRename)
        case .organizeFiles:
            present(.organizeFiles)
        case .importFromCard:
            finishEditing()
            state.requestCardImport()
        case .trashRejected:
            finishEditing()
            let rejectedIDs = state.visibleRejectedIDs
            guard !rejectedIDs.isEmpty else { return }
            let alert = NSAlert()
            alert.messageText = L10n.tr("确认移入废纸篓")
            alert.informativeText = L10n.tr("当前筛选范围内的淘汰原片及其旁档") + " (\(rejectedIDs.count))"
            alert.addButton(withTitle: L10n.tr("取消"))
            alert.addButton(withTitle: L10n.tr("移入废纸篓")).hasDestructiveAction = true
            guard alert.runModal() == .alertSecondButtonReturn else { return }
            state.trashPhotos(ids: rejectedIDs)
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
            guard enabled(.masks) else { return false }
            finishEditing(); s.createMask(.subject)
            s.parameterNudge.showBriefMessage(title: L10n.tr("蒙版"), detail: L10n.tr("主体"))
            return true
        case "mask.selectSky":
            guard enabled(.masks) else { return false }
            finishEditing(); s.createMask(.sky)
            s.parameterNudge.showBriefMessage(title: L10n.tr("蒙版"), detail: L10n.tr("天空"))
            return true
        case "mask.addLinearGradient":
            guard enabled(.masks) else { return false }
            finishEditing(); s.createMask(.linear)
            s.parameterNudge.showBriefMessage(title: L10n.tr("蒙版"), detail: L10n.tr("线性渐变"))
            return true
        case "mask.addRadialGradient":
            guard enabled(.masks) else { return false }
            finishEditing(); s.createMask(.radial)
            s.parameterNudge.showBriefMessage(title: L10n.tr("蒙版"), detail: L10n.tr("径向渐变"))
            return true
        case "mask.addBrush":
            guard enabled(.brush) else { return false }
            perform(.brush, bypassTextInputGuard: bypassTextInputGuard)
            s.parameterNudge.showBriefMessage(title: L10n.tr("蒙版"), detail: L10n.tr("画笔"))
            return true
        case "mask.toggleInvert":
            guard enabled(.masks), let selID = s.selectedMask, var m = s.params.masks.first(where: { $0.id == selID }) else { return false }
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
            guard s.canMutateActiveTargets else { return false }
            finishEditing()
            s.stepRatingForActiveTargets(delta: 1)
            let count = s.activeTargetPhotos.count
            let detail = count > 1 ? "\(count) \(L10n.tr("张"))" : "\(s.activeTargetPhotos.first?.rating ?? 0) ★"
            s.parameterNudge.showBriefMessage(title: L10n.tr("星级评定"), detail: detail)
            return true
        case "workflow.ratingDec":
            guard s.canMutateActiveTargets else { return false }
            finishEditing()
            s.stepRatingForActiveTargets(delta: -1)
            let count = s.activeTargetPhotos.count
            let detail = count > 1 ? "\(count) \(L10n.tr("张"))" : "\(s.activeTargetPhotos.first?.rating ?? 0) ★"
            s.parameterNudge.showBriefMessage(title: L10n.tr("星级评定"), detail: detail)
            return true
        case "workflow.pick":
            guard s.canMutateActiveTargets else { return false }
            finishEditing(); s.togglePickForActiveTargets(); return true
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
            guard s.canMutateActiveTargets else { return false }
            finishEditing(); s.applyColorLabelToActiveTargets(.red)
            s.parameterNudge.showBriefMessage(title: L10n.tr("颜色标签"), detail: L10n.tr("红 (6)"))
            return true
        case "workflow.colorLabelYellow":
            guard s.canMutateActiveTargets else { return false }
            finishEditing(); s.applyColorLabelToActiveTargets(.yellow)
            s.parameterNudge.showBriefMessage(title: L10n.tr("颜色标签"), detail: L10n.tr("黄 (7)"))
            return true
        case "workflow.colorLabelGreen":
            guard s.canMutateActiveTargets else { return false }
            finishEditing(); s.applyColorLabelToActiveTargets(.green)
            s.parameterNudge.showBriefMessage(title: L10n.tr("颜色标签"), detail: L10n.tr("绿 (8)"))
            return true
        case "workflow.colorLabelBlue":
            guard s.canMutateActiveTargets else { return false }
            finishEditing(); s.applyColorLabelToActiveTargets(.blue)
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
        case "workflow.photoInfo":
            guard enabled(.photoInfo) else { return false }
            perform(.photoInfo, bypassTextInputGuard: bypassTextInputGuard); return true
        case "workflow.aiEdit":
            guard enabled(.nativeAIWorkspace) else { return false }
            perform(.nativeAIWorkspace, bypassTextInputGuard: bypassTextInputGuard); return true
        default:
            return false
        }
    }
}


/// 同步当前活动窗口模型状态至顶栏 SwiftUI Commands，确保多窗口切换与单窗口编辑时菜单项实时可用。
@MainActor
final class WorkspaceCommandHub: ObservableObject {
    static let shared = WorkspaceCommandHub()
    private struct WeakModel { weak var value: WorkspaceWindowModel? }
    private(set) weak var activeModel: WorkspaceWindowModel?
    private var registeredModels: [WeakModel] = []
    private var cancellables: Set<AnyCancellable> = []

    private init() {}

    func bind(_ model: WorkspaceWindowModel) {
        registeredModels.removeAll { $0.value == nil || $0.value === model }
        registeredModels.append(WeakModel(value: model))
        if activeModel === model { return }
        cancellables.removeAll()
        activeModel = model
        Publishers.MergeMany([
            model.objectWillChange.eraseToAnyPublisher(),
            model.state.objectWillChange.eraseToAnyPublisher(),
            model.state.history.objectWillChange.eraseToAnyPublisher(),
            model.state.shortcutStore.objectWillChange.eraseToAnyPublisher(),
            model.session.objectWillChange.eraseToAnyPublisher(),
            model.router.objectWillChange.eraseToAnyPublisher()
        ])
        .throttle(for: .milliseconds(16), scheduler: RunLoop.main, latest: true)
        .sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        .store(in: &cancellables)
        objectWillChange.send()
    }

    func unbind(_ model: WorkspaceWindowModel) {
        registeredModels.removeAll { $0.value == nil || $0.value === model }
        guard activeModel === model else { return }
        let alive = registeredModels.compactMap(\.value)
        if let replacement = alive.first(where: { $0.window?.isKeyWindow == true })
            ?? alive.first(where: { $0.window?.isMainWindow == true })
            ?? alive.first(where: { $0.window?.isVisible == true })
            ?? alive.last {
            bind(replacement)
            return
        }
        cancellables.removeAll()
        activeModel = nil
        objectWillChange.send()
    }
}

struct WorkspaceMenuCommands: Commands {
    @ObservedObject private var language = AppLanguage.shared
    @ObservedObject private var commandHub = WorkspaceCommandHub.shared
    @ObservedObject var state: AppState
    @ObservedObject var history: History
    @FocusedValue(\.workspaceCommands) private var model
    private var resolvedModel: WorkspaceWindowModel? { model ?? commandHub.activeModel }
    private var activeState: AppState { resolvedModel?.state ?? state }
    private func available(_ id:WorkspaceCommandID) -> Bool { resolvedModel?.enabled(id) == true }
    private func run(_ id:WorkspaceCommandID) { resolvedModel?.perform(id) }
    /// 第三轮：文本焦点（AppKit field editor）时，编辑菜单的撤销 / 重做交给文字自己的撤销管理器，
    /// 不落到照片编辑历史（也覆盖附着 sheet 中的文本框）。
    private func textEditingUndoManager() -> UndoManager? {
        var windows: [NSWindow] = []
        if let w = resolvedModel?.window { windows.append(w); if let sheet = w.attachedSheet { windows.append(sheet) } }
        if let key = NSApp.keyWindow, !windows.contains(where: { $0 === key }) { windows.append(key) }
        for w in windows {
            if let editor = w.firstResponder as? NSTextView { return editor.undoManager }
            if let field = w.firstResponder as? NSTextField,
               let editor = field.currentEditor() as? NSTextView { return editor.undoManager }
        }
        return nil
    }
    var body: some Commands {
        CommandGroup(after: .appSettings) {
            Button(L10n.tr("主题颜色与外观…")) { run(.themeCustomization) }
                .keyboardShortcut(",", modifiers: .command)
                .disabled(!available(.themeCustomization))
            Menu(L10n.tr("界面语言")) {
                ForEach(["system","zh-Hans","en"],id: \.self) { value in
                    Button { resolvedModel?.finishEditing(); language.select(value) } label: {
                        if language.choice == value { Label(L10n.tr(value == "system" ? "跟随系统" : value == "en" ? "English" : "简体中文"),systemImage:"checkmark") }
                        else { Text(L10n.tr(value == "system" ? "跟随系统" : value == "en" ? "English" : "简体中文")) }
                    }
                }
            }
        }
        CommandGroup(replacing: .undoRedo) {
            let undoLabel = activeState.history.undoActionTitle
            let redoLabel = activeState.history.redoActionTitle
            // N14：撤销 / 重做的菜单键位与可改键动作 workflow.undo / workflow.redo 现用键位同源。
            // 未改绑→默认 ⌘Z / ⇧⌘Z；改绑→新键（菜单右侧随之更新）；清除→不显示键位。
            let keys = activeState.shortcutStore
            let undoHint = keys.mergedShortcutHint(for: "workflow.undo")
            let redoHint = keys.mergedShortcutHint(for: "workflow.redo")
            let undoShortcut = keys.menuShortcut(for: "workflow.undo", default: KeyboardShortcut("z", modifiers: .command))
            let redoShortcut = keys.menuShortcut(for: "workflow.redo", default: KeyboardShortcut("z", modifiers: [.command, .shift]))
            // 改绑成 SwiftUI KeyEquivalent 表达不了的键（如 F5）时，菜单右侧没有键位可画，改在标题里标明现用键。
            let undoTitle = (undoLabel.isEmpty ? L10n.tr("撤销") : "\(L10n.tr("撤销")) \(undoLabel)")
                + (undoShortcut == nil && undoHint != nil ? " (\(undoHint!))" : "")
            let redoTitle = (redoLabel.isEmpty ? L10n.tr("重做") : "\(L10n.tr("重做")) \(redoLabel)")
                + (redoShortcut == nil && redoHint != nil ? " (\(redoHint!))" : "")
            Button(undoTitle) {
                if let manager = textEditingUndoManager() { if manager.canUndo { manager.undo() }; return }
                run(.undo)
            }
                .keyboardShortcut(undoShortcut).disabled(!available(.undo))
            Button(redoTitle) {
                if let manager = textEditingUndoManager() { if manager.canRedo { manager.redo() }; return }
                run(.redo)
            }
                .keyboardShortcut(redoShortcut).disabled(!available(.redo))
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            let keys = activeState.shortcutStore
            let menuCopyKey = keys.ownsCopyMenuShortcut
            Button(keys.copyMenuLabel) { run(.copy) }
                .keyboardShortcut(menuCopyKey ? KeyboardShortcut("c", modifiers: [.command, .shift]) : nil)
                .disabled(!available(.copy))
            let pasteCount = activeState.pasteTargetPhotos.count
            let pasteLabel = activeState.shortcutStore.formattedMenuLabel("直接粘贴调整", actionID: "workflow.pasteAdjustments", builtinAlias: "⌘V")
            Button(pasteCount > 1 ? "\(pasteLabel) (\(pasteCount) \(L10n.tr("张")))" : pasteLabel) { run(.pasteAdjustments) }.disabled(!available(.pasteAdjustments))
            Button(pasteCount > 1 ? "\(L10n.tr("粘贴全部调整")) (\(pasteCount) \(L10n.tr("张")))" : L10n.tr("粘贴全部调整")) { run(.pasteAllAdjustments) }.disabled(!available(.pasteAllAdjustments))
            Button(L10n.tr("同步调整…")) { run(.sync) }.keyboardShortcut("v", modifiers: [.command, .shift]).disabled(!available(.sync))
            Divider()
            Button(L10n.tr("全选照片 (⌘A)")) { run(.selectAllPhotos) }.disabled(!available(.selectAllPhotos))
            Button(L10n.tr("取消全选 (⌘D)")) { run(.deselectAllPhotos) }.disabled(!available(.deselectAllPhotos))
            Divider()
            Button(L10n.tr("命名快照…")) { run(.snapshots) }.keyboardShortcut("s", modifiers: [.command, .shift]).disabled(!available(.snapshots))
        }
        CommandGroup(after: .newItem) {
            Button(L10n.tr("打开文件夹…")) { run(.openFolder) }.keyboardShortcut("o").disabled(!available(.openFolder))
            Button(activeState.cardImportMenuTitle) { run(.importFromCard) }
                .keyboardShortcut("i", modifiers: [.command, .shift]).disabled(!available(.importFromCard))
            Divider()
            let smartCount = activeState.visibleSelectedPhotos.count
            let smartTitle = activeState.shouldUseBatchForSmartExport
                ? "\(L10n.tr("导出所选")) \(smartCount) \(L10n.tr("张"))…"
                : L10n.tr("导出当前照片…")
            Button(smartTitle) { run(.smartExport) }
                .keyboardShortcut("e").disabled(!available(.smartExport))
            Button(L10n.tr("按上次设置快速导出")) { run(.exportLastSettings) }.disabled(!available(.exportLastSettings))
            Button(L10n.tr("批量导出…")) { run(.batch) }.disabled(!available(.batch))
            if !activeState.pendingBatchExports.isEmpty {
                Menu(L10n.tr("恢复未完成导出")) {
                    ForEach(activeState.pendingBatchExports) { entry in
                        Button(entry.title) {
                            let target = activeState
                            Task { await target.reviewBatchRecovery(entry.id) }
                        }
                    }
                }
                .disabled(activeState.jobRunning || activeState.metadataWriting || activeState.cropSession != nil)
            }
            Button(L10n.tr("导出选片网页…")) { run(.exportProofingGallery) }.disabled(!available(.exportProofingGallery))
            Button(L10n.tr("导入客户选择…")) { run(.importProofingSelection) }.disabled(!available(.importProofingSelection))
            Button(L10n.tr("客户回执与备注…")) { run(.clientReceipts) }.disabled(!available(.clientReceipts))
            Button(L10n.tr("撤销上次客户标绿")) { run(.undoClientMarks) }.disabled(!available(.undoClientMarks))
            Button(L10n.tr("导出联系表…")) { run(.exportContactSheet) }.disabled(!available(.exportContactSheet))
            Button(L10n.tr("批量重命名…")) { run(.batchRename) }.disabled(!available(.batchRename))
            Button(L10n.tr("整理移动或复制…")) { run(.organizeFiles) }.disabled(!available(.organizeFiles))
            Button(L10n.tr("将已淘汰照片移入废纸篓")) { run(.trashRejected) }.disabled(!available(.trashRejected))
            Button(L10n.tr("取消当前处理")) { run(.cancelJob) }.disabled(!available(.cancelJob))
            Divider()
            Button(L10n.tr("多重曝光合成…")) { run(.merge) }.keyboardShortcut("m", modifiers: [.command, .shift]).disabled(!available(.merge))
            Divider()
            Button(L10n.tr("导出当前 XMP 旁档")) { run(.exportXMP) }.disabled(!available(.exportXMP))
            Button(L10n.tr("从 XMP 旁档读取")) { run(.importXMP) }.disabled(!available(.importXMP))
            Menu(L10n.tr("批量导出 XMP 旁档")) {
                ForEach(XMPBatchExportScope.allCases, id: \.self) { scope in
                    let count = activeState.xmpBatchExportItems(for: scope).count
                    let excluded = activeState.xmpVirtualCopyExcludedCount(for: scope)
                    Button(excluded > 0
                        ? "\(L10n.tr(scope.title)) (\(count)) · \(L10n.tr("仅原片，已排除")) \(excluded) \(L10n.tr("个虚拟副本"))"
                        : "\(L10n.tr(scope.title)) (\(count)) · \(L10n.tr("仅原片"))") {
                        resolvedModel?.finishEditing()
                        activeState.startExportFolderXMP(scope: scope)
                    }
                    .disabled(count == 0 || activeState.syncRunning)
                }
            }
            .disabled(!available(.exportFolderXMP))
            Toggle(L10n.tr("自动写入 XMP 旁档"), isOn: Binding(
                get: { activeState.autoSyncXMP },
                set: { activeState.autoSyncXMP = $0 }
            ))
        }
        CommandMenu(L10n.tr("照片")) {
            Button(L10n.tr("上一张照片")) { resolvedModel?.selection.navigate(-1) }
                .disabled(resolvedModel?.state.previousVisiblePhotoIndex == nil || resolvedModel?.state.syncRunning == true)
            Button(L10n.tr("下一张照片")) { resolvedModel?.selection.navigate(1) }
                .disabled(resolvedModel?.state.nextVisiblePhotoIndex == nil || resolvedModel?.state.syncRunning == true)
            Divider()
            let targets = activeState.activeTargetPhotos
            let scope = activeState.markingMenuScope
            let pick = !targets.isEmpty && targets.allSatisfy(\.picked) ? "取消精选" : "标为精选"
            let reject = !targets.isEmpty && targets.allSatisfy(\.rejected) ? "取消淘汰" : "标为淘汰"
            let canTag = resolvedModel?.state.canMutateActiveTargets == true
            Button(activeState.shortcutStore.formattedMenuLabel(pick, actionID: "workflow.pick") + scope) {
                resolvedModel?.finishEditing()
                resolvedModel?.state.togglePickForActiveTargets()
            }
            .disabled(!canTag)
            Button(L10n.tr(reject) + " (X)" + scope) { run(.reject) }.disabled(!canTag)
            Menu(L10n.tr("评分") + scope) {
                Button(L10n.tr("清除评分")) {
                    resolvedModel?.finishEditing(); resolvedModel?.state.applyRatingToActiveTargets(0)
                }
                ForEach(1...5, id: \.self) { star in
                    Button(L10n.starLabel(star)) {
                        resolvedModel?.finishEditing(); resolvedModel?.state.applyRatingToActiveTargets(star, allowToggleOffSingle: false)
                    }
                }
            }
            .disabled(!canTag)
            Menu(L10n.tr("色标") + scope) {
                ForEach(ColorLabel.allCases, id: \.self) { label in
                    Button(L10n.tr(label.label)) {
                        resolvedModel?.finishEditing(); resolvedModel?.state.applyColorLabelToActiveTargets(label)
                    }
                }
            }
            .disabled(!canTag)
            Divider()
            Button(L10n.tr("创建虚拟副本")) { run(.createVirtualCopy) }
                .keyboardShortcut("'", modifiers: [.command])
                .disabled(!available(.createVirtualCopy))
            Button(L10n.tr("删除虚拟副本")) { run(.deleteVirtualCopy) }.disabled(!available(.deleteVirtualCopy))
            Button(L10n.tr("恢复最近删除的虚拟副本")) {
                resolvedModel?.finishEditing()
                _ = resolvedModel?.state.restoreLastDeletedVirtualCopy()
            }
            .disabled(resolvedModel?.state.deletedVirtualCopies.isEmpty != false || resolvedModel?.state.editingLocked == true || resolvedModel?.state.syncRunning == true)
            Divider()
            Menu(L10n.tr("在外部编辑器中编辑")) {
                let apps = ExternalEditorStore.discoverInstalledApps()
                let preferred = ExternalEditorStore.preferredEditor()
                if let preferred {
                    Button(String(format: L10n.tr("在 %@ 中编辑…"), preferred.name)) {
                        resolvedModel?.finishEditing()
                        resolvedModel?.state.editInExternalEditor(app: preferred)
                    }
                    .keyboardShortcut("e", modifiers: [.command, .option])
                    .disabled(!available(.editInExternalEditor))
                    Divider()
                }
                ForEach(apps) { app in
                    Button(app.name) {
                        resolvedModel?.finishEditing()
                        resolvedModel?.state.editInExternalEditor(app: app)
                    }
                    .disabled(!available(.editInExternalEditor))
                }
                if !apps.isEmpty { Divider() }
                Button(L10n.tr("选择其他应用…")) {
                    resolvedModel?.finishEditing()
                    resolvedModel?.state.promptAndChooseExternalEditor()
                }
                if preferred != nil {
                    Button(L10n.tr("清除默认外部编辑器")) {
                        ExternalEditorStore.clearPreferredEditor()
                        resolvedModel?.state.externalEditorVersion &+= 1
                    }
                }
            }
            .disabled(!available(.editInExternalEditor))
            Divider()
            Button(L10n.tr("照片信息… (I)")) { run(.photoInfo) }
                .keyboardShortcut("i", modifiers: [.command])
                .disabled(!available(.photoInfo))
        }
        CommandMenu(L10n.tr("调整")) {
            Button(L10n.tr("自动影调 (⌘U)")) { run(.autoTone) }.disabled(!available(.autoTone))
            Button(L10n.tr("自动白平衡 (⇧⌘U)")) { run(.autoWhiteBalance) }.disabled(!available(.autoWhiteBalance))
            Button(L10n.tr("重置全部参数 (⇧⌘R)")) { run(.resetAllParams) }.disabled(!available(.resetAllParams))
            Divider()
            Button(L10n.tr("裁剪 (R)")) { run(.crop) }.keyboardShortcut("r").disabled(!available(.crop))
            Button(L10n.tr("参考线透视校正")) { run(.guidedUpright) }.disabled(!available(.guidedUpright))
            Button(L10n.tr("白平衡灰点取样")) { run(.whiteBalance) }.disabled(!available(.whiteBalance))
            Button(L10n.tr("污点修复与消除")) { run(.retouchTool) }.disabled(!available(.retouchTool))
            Button(L10n.tr("点颜色取样")) { run(.pointColorTool) }.disabled(!available(.pointColorTool))
            Divider()
            Button(L10n.tr("局部蒙版") + " (M)") { run(.masks) }.disabled(!available(.masks))
            Button(activeState.shortcutStore.formattedMenuLabel("局部画笔", actionID: "mask.addBrush")) { run(.brush) }.disabled(!available(.brush))
            Button(activeState.shortcutStore.formattedMenuLabel("显示或隐藏当前蒙版", actionID: "mask.toggleOverlay")) { run(.overlay) }.disabled(!available(.overlay))
        }
        CommandMenu(L10n.tr("AI")) {
            Button(L10n.tr("端侧原生 AI 工作台… (A)")) { run(.nativeAIWorkspace) }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(!available(.nativeAIWorkspace))
            Button(L10n.tr("我的 Agent…")) { run(.agentWorkspace) }
                .disabled(!available(.agentWorkspace))
            Button(L10n.tr("Qwen 视觉大模型修图…")) { run(.qwenAIWorkspace) }
                .disabled(!available(.qwenAIWorkspace))
            Button(L10n.tr("参考图智能对色…")) { run(.colorMatchTool) }.disabled(!available(.colorMatchTool))
            Button(L10n.tr(activeState.cullingRunning ? "取消智能挑片" : "智能挑片分析")) { run(.smartCulling) }.disabled(!available(.smartCulling))
            Divider()
            Button(L10n.tr("端侧 Core ML 模型中心…")) { run(.modelHub) }.disabled(!available(.modelHub))
        }
        CommandGroup(after: .toolbar) {
            Button(L10n.tr("选片工作区")) { run(.workspaceBrowse) }
                .keyboardShortcut("1", modifiers: [.command, .control]).disabled(!available(.workspaceBrowse))
            Button(L10n.tr("编辑工作区")) { run(.workspaceEdit) }
                .keyboardShortcut("2", modifiers: [.command, .control]).disabled(!available(.workspaceEdit))
            Menu(L10n.tr("照片列表停靠")) {
                ForEach([EditBrowserDockPolicy.lockedBottom, .lockedLeft], id: \.self) { policy in
                    Button {
                        resolvedModel?.session.dockPolicy = policy
                    } label: {
                        if resolvedModel?.session.dockPolicy == policy {
                            Label(L10n.tr(policy.title), systemImage: "checkmark")
                        } else {
                            Text(L10n.tr(policy.title))
                        }
                    }
                }
                Divider()
                Toggle(L10n.tr(EditBrowserDockPolicy.auto.title), isOn: Binding(
                    get: { resolvedModel?.session.isAutoDockEnabled ?? false },
                    set: { enabled in
                        guard let session = resolvedModel?.session else { return }
                        if enabled {
                            session.dockPolicy = .auto
                        } else {
                            session.dockPolicy = session.resolvedDock == .left ? .lockedLeft : .lockedBottom
                        }
                    }
                ))
            }.disabled(resolvedModel == nil)
            Button(L10n.tr("开关横竖构图自动切换")) { run(.toggleDockPolicy) }
                .keyboardShortcut("l", modifiers: [.command, .option]).disabled(!available(.toggleDockPolicy))
            Button(L10n.tr("显示或隐藏照片浏览器")) { resolvedModel?.session.browserVisible.toggle() }
                .keyboardShortcut("1", modifiers: [.command, .option]).disabled(resolvedModel == nil)
            Button(L10n.tr("显示或隐藏调整面板")) { resolvedModel?.session.inspectorVisible.toggle() }
                .keyboardShortcut("2", modifiers: [.command, .option]).disabled(resolvedModel == nil)
            Divider()
            Button(L10n.tr("单张视图")) { resolvedModel?.perform(.workspaceEdit) }.disabled(resolvedModel == nil)
            Button(L10n.tr("网格看片视图 (G)")) { run(.gridView) }.disabled(!available(.gridView))
            Button(L10n.tr("双图同步对比 (C)")) { run(.compareView) }.disabled(!available(.compareView))
            Button(L10n.tr("多图同屏选片 (N)")) { run(.surveyView) }.disabled(!available(.surveyView))
            Button(L10n.tr("参考锁定视图 (⇧R)")) { run(.referenceView) }.disabled(!available(.referenceView))
            Divider()
            Button(L10n.tr("适合窗口")) { run(.fit) }.keyboardShortcut("0").disabled(!available(.fit))
            Button(L10n.tr("1:1 检查")) { run(.pixel100) }.keyboardShortcut("1").disabled(!available(.pixel100))
            Toggle(L10n.tr("切换照片保持倍率与位置"), isOn: Binding(
                get: { resolvedModel?.session.lockViewportOnSwitch ?? false },
                set: { resolvedModel?.session.lockViewportOnSwitch = $0 }
            ))
            .disabled(resolvedModel == nil)
            Toggle(L10n.tr("全像素预览"), isOn: Binding(
                get: { activeState.fullResPreview },
                set: { activeState.fullResPreview = $0 }
            ))
                .keyboardShortcut("1", modifiers: [.command, .shift])
                .disabled(!available(.fullResPreview))
            Divider()
            // 第三轮：⌘B 走内置描述符 builtin.beforeMenu 的实际归属——被别的动作占用时菜单摘掉键位，
            // 不再固定 .keyboardShortcut("b") 与新动作同时声称 ⌘B（B / \ / ⌥⌘B 的归属见 builtin.beforeCmd / beforeSplit）。
            Button(activeState.shortcutStore.formattedMenuLabel("前后对比", actionID: "workflow.beforeOriginal")) { run(.beforeOriginal) }
                .keyboardShortcut(activeState.shortcutStore.reservedMenuShortcut(for: "builtin.beforeMenu"))
                .disabled(!available(.beforeOriginal))
            // N14：⌥⌘B 被其它改键动作（如「显示修改前对比」改到 ⌥⌘B）占用时，这里不再同时声称拥有它。
            Button(L10n.tr("同几何分割对比")) { run(.beforeGeometry) }
                .keyboardShortcut(activeState.shortcutStore.reservedMenuShortcut(for: "builtin.beforeSplit"))
                .disabled(!available(.beforeGeometry))
            Button(L10n.tr("高光/暗部溢出警示 (J)")) { run(.clipping) }.disabled(!available(.clipping))
            Button(L10n.tr("软打样 (⇧S)")) { run(.softProof) }.disabled(!available(.softProof))
            Button(L10n.tr("切换 EDR 动态范围")) { run(.toggleEDR) }.disabled(!available(.toggleEDR))
        }
        CommandGroup(replacing: .help) {
            Button(L10n.tr("Phos 交互式使用手册…")) { run(.userManual) }.disabled(!available(.userManual))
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
            Divider()
            Button(L10n.tr("扩展与模型中心…")) { run(.modelHub) }.disabled(!available(.modelHub))
            Button(L10n.tr("查看支持的相机清单…")) { run(.cameraSupport) }.disabled(!available(.cameraSupport))
        }
    }
}
