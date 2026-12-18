import AppKit
import CoreImage
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

@main struct WorkspaceR4Test {
    @MainActor static func main() async throws {
        try await WorkspaceR3Test.main()
        let reportURL = URL(fileURLWithPath:CommandLine.arguments[1]), out = reportURL.deletingLastPathComponent()
        let previous = try JSONSerialization.jsonObject(with:Data(contentsOf:reportURL)) as! [String:Any]
        var checks = 0
        // PHOS_R4_COLLECT=1 is a diagnostic-only mode: record a failed check and keep running so
        // one run can enumerate every remaining failure. Default (no env) still exits at the first
        // failure; the final acceptance run must be without this env and reach R4 complete / exit 0.
        let r4CollectMode = ProcessInfo.processInfo.environment["PHOS_R4_COLLECT"] == "1"
        var r4CollectedFailures: [String] = []
        func check(_ value:@autoclosure () -> Bool,_ name:String) {
            guard value() else {
                FileHandle.standardError.write(Data("FAIL R4: \(name)\n".utf8))
                if r4CollectMode { r4CollectedFailures.append(name); return }
                exit(1)
            }
            checks += 1; print("PASS R4: \(name)"); fflush(stdout)
        }
        func wait(_ condition:@escaping @MainActor () -> Bool) async throws {
            for _ in 0..<2000 { if condition() { return }; try await Task.sleep(nanoseconds:10_000_000) }
            throw NSError(domain:"R4",code:1,userInfo:[NSLocalizedDescriptionKey:"async work timeout"])
        }
        let s = AppState(), session = WorkspaceSessionState(persist:false)
        let model = WorkspaceWindowModel(state:s,session:session)
        s.openFolder(out.appendingPathComponent("photo-fixtures")); try await wait { s.preview != nil && !s.previewing }
        s.commit(EditParams())
        var p = s.params; p.rotation = 90; p.flipped = true; p.straighten = 3; p.cropX = 0.17; p.cropY = 0.13; p.cropW = 0.65; p.cropH = 0.7; p.exposure = 1.2
        s.commit(p); try await wait { !s.previewing }
        session.viewport.mode = .manual; session.viewport.editedImageCenter = CGPoint(x:0.3,y:0.7)
        let original = s.params, history = s.history.stack, writes = s.workMetrics.snapshot["sidecarWrite"]!, center = session.viewport.editedImageCenter
        s.toggleCropMode(); s.set(\.cropW,0.5); s.endEdit(); s.set(\.rotation,180); s.endEdit()
        check(s.cropSession != nil && s.history.stack == history && s.workMetrics.snapshot["sidecarWrite"] == writes,"crop previews never write history or sidecars")
        s.cancelCrop(); check(s.params == original && s.history.stack == history && session.viewport.editedImageCenter == center,"crop cancel restores exact entering parameters and viewport")
        check(s.workMetrics.snapshot["sidecarWrite"] == writes,"crop cancel leaves no sidecar residue")
        s.toggleCropMode(); s.set(\.cropW,0.5); s.endEdit(); s.set(\.cropH,0.6); s.endEdit(); s.finishCrop(); s.finishCrop()
        check(s.history.stack.count == history.count+1 && s.workMetrics.snapshot["sidecarWrite"] == writes+1,"crop confirm commits exactly once after multiple operations")
        s.undo(); check(s.params == original,"one undo restores complete pre-crop state")
        s.toggleCropMode(); s.set(\.cropW,0.4); s.select(1); try await wait { !s.previewing }
        check(!s.cropMode && s.cropSession == nil,"switching photos cancels an open crop transaction")
        s.select(0); try await wait { !s.previewing }; check(s.params == original,"switching away from crop never saves its draft")
        s.splitComparison = true; try await wait { !s.previewing && s.geometryBeforeFrame != nil }
        let edited = s.previewFrame!, before = s.geometryBeforeFrame!
        check(before.key.purpose == .beforeGeometry && before.key.revision == edited.key.revision && before.key.photoID == edited.key.photoID,"split before and edited publish atomically at one photo and revision")
        check(before.bitmapSize == edited.bitmapSize && before.renderExtent == edited.renderExtent,"split halves have identical actual raster dimensions and geometry")
        s.showBefore = true; try await wait { s.beforeFrame != nil }
        check(!s.splitComparison && s.beforeFrame!.editedExtent == s.source!.extent,"original command retains the unedited source domain")
        s.splitComparison = true; s.select(2); s.select(3); try await wait { !s.previewing && s.geometryBeforeFrame?.key.photoID == s.current?.id }
        check(s.geometryBeforeFrame?.key.photoID == s.previewFrame?.key.photoID,"old split requests cannot replace a newly selected photo")
        s.splitComparison = false
        let extent = CGRect(x:37,y:-22,width:713,height:419), viewport = CGRect(x:50,y:70,width:730,height:480)
        for backing:CGFloat in [1,2] {
            let rect = CGRect(x:80,y:90,width:713/backing,height:419/backing)
            let t = DisplayTransform(outputExtent:extent,bitmapSize:extent.size,imageRect:rect,backingScale:backing)
            check(abs(t.screenPixelsPerEditedPixel-1)<1e-10,"pixel100 maps exactly one screen pixel at backing \(backing)")
            let anchor = CGPoint(x:rect.minX+rect.width*0.31,y:rect.minY+rect.height*0.67)
            let n = t.normalizedPoint(anchor)!
            var v = CanvasViewport(); v.zoom(factor:1.73,anchor:anchor,transform:t,viewport:viewport,backingScale:backing)
            let w = extent.width*v.screenPixelsPerEditedPixel/backing, h = extent.height*v.screenPixelsPerEditedPixel/backing
            let after = DisplayTransform(outputExtent:extent,bitmapSize:extent.size,imageRect:CGRect(x:viewport.midX-v.editedImageCenter.x*w,y:viewport.midY-(1-v.editedImageCenter.y)*h,width:w,height:h),backingScale:backing)
            let n2 = after.normalizedPoint(anchor)!
            check(hypot(n.x-n2.x,n.y-n2.y)<1e-10,"pointer zoom preserves the edited pixel anchor at backing \(backing)")
        }
        check(CanvasScrollPolicy.resolveScrollWheel(deltaX: 3, deltaY: -12, hasPreciseDeltas: true, modifiers: [], canPan: false) == .none,
              "unmodified trackpad scroll never zooms when image fits viewport")
        check(CanvasScrollPolicy.resolveScrollWheel(deltaX: 0, deltaY: 2, hasPreciseDeltas: false, modifiers: [], canPan: false) == .none,
              "unmodified mouse wheel never zooms when image fits viewport")
        check(CanvasScrollPolicy.resolveScrollWheel(deltaX: 6, deltaY: -10, hasPreciseDeltas: true, modifiers: [], canPan: true)
              == .pan(delta: CGSize(width: 6, height: -10)),
              "unmodified trackpad scroll pans enlarged canvas with exact 1x delta")
        check(CanvasScrollPolicy.resolveScrollWheel(deltaX: 0, deltaY: 2, hasPreciseDeltas: false, modifiers: [], canPan: true)
              == .pan(delta: CGSize(width: 0, height: 36)),
              "unmodified non-precise scroll pans enlarged canvas with 18x delta")
        let shiftVertical = CanvasScrollPolicy.resolveScrollWheel(deltaX: 0, deltaY: 20, hasPreciseDeltas: true, modifiers: [.shift], canPan: false)
        let shiftConvertedX = CanvasScrollPolicy.resolveScrollWheel(deltaX: 20, deltaY: 0, hasPreciseDeltas: true, modifiers: [.shift], canPan: false)
        if case .zoom(let fy) = shiftVertical, case .zoom(let fx) = shiftConvertedX {
            check(fy > 1 && abs(fy - fx) < 1e-10,
                  "shift scroll wheel zooms with both vertical deltaY and macOS-converted deltaX")
        } else {
            check(false, "shift scroll wheel triggers zoom")
        }
        if case .zoom(let fo) = CanvasScrollPolicy.resolveScrollWheel(deltaX: 0, deltaY: 1, hasPreciseDeltas: false, modifiers: [.option], canPan: false),
           case .zoom(let fc) = CanvasScrollPolicy.resolveScrollWheel(deltaX: 0, deltaY: -1, hasPreciseDeltas: false, modifiers: [.command], canPan: false) {
            check(fo > 1 && fc < 1, "option and command scroll wheel modifiers trigger directional zoom")
        } else {
            check(false, "option and command scroll modifiers trigger zoom")
        }
        check(CanvasScrollPolicy.resolveScrollWheel(deltaX: 0, deltaY: 0, hasPreciseDeltas: true, modifiers: [.shift], canPan: true) == .none,
              "zero-delta scroll wheel produces no zoom or pan")
        check(CanvasScrollPolicy.resolveMagnify(magnification: 0) == .none
              && CanvasScrollPolicy.resolveMagnify(magnification: 0.25) == .zoom(factor: 1.25),
              "magnify gesture handles zero and positive pinch scales")

        var panVP = CanvasViewport()
        panVP.mode = .manual
        panVP.screenPixelsPerEditedPixel = 2.0
        panVP.editedImageCenter = CGPoint(x: 0.5, y: 0.5)
        let overflowRect = CGRect(x: 0, y: 0, width: 1200, height: 400)
        let safeViewport = CGRect(x: 0, y: 0, width: 600, height: 500)
        panVP.pan(delta: CGSize(width: -9999, height: 120), imageRect: overflowRect, viewport: safeViewport)
        check(panVP.mode == .manual && panVP.screenPixelsPerEditedPixel == 2.0
              && abs(panVP.editedImageCenter.x - 1.17) < 1e-10
              && abs(panVP.editedImageCenter.y - 0.675) < 1e-10,
              "free pan preserves scale and leaves a visible edge on extreme input")
        let area = CGRect(x: 20, y: 64, width: 1088, height: 664)
        let fillRect = CGRect(x: 0, y: -30, width: 1440, height: 960)
        panVP.pan(delta: CGSize(width: 0, height: 10), imageRect: fillRect, viewport: area)
        let firstX = area.midX - panVP.editedImageCenter.x * fillRect.width
        let firstY = area.midY - (1 - panVP.editedImageCenter.y) * fillRect.height
        check(abs(firstX) < 0.001 && abs(firstY + 20) < 0.001, "first fill scroll moves only by the requested delta")
        let small = CGRect(x: 66, y: 64, width: 996, height: 664)
        panVP.pan(delta: CGSize(width: -600, height: 0), imageRect: small.offsetBy(dx:600,dy:0), viewport: area)
        check(panVP.editedImageCenter == CGPoint(x: 0.5, y: 0.5), "displaced fit image scrolls back to center")
        for x in [-20000.0, 20000.0] {
            let visible = area.intersection(CanvasViewport.bounded(small.offsetBy(dx:x,dy:-x), in:area))
            check(visible.width >= 96 && visible.height >= 96, "extreme pan keeps photo reachable")
        }

        let toneOnly = EditParams()
        let fullExtent = CGRect(x: 0, y: 0, width: 1000, height: 800)
        check(CanvasViewport.sharesOriginalViewport(params: toneOnly, editedExtent: fullExtent, sourceExtent: fullExtent),
              "tone-only edits share viewport scale with before-original comparison")
        var croppedParams = EditParams(); croppedParams.cropW = 0.7
        var rotatedParams = EditParams(); rotatedParams.rotation = 90
        var straightenedParams = EditParams(); straightenedParams.straighten = 2.5
        check(!CanvasViewport.sharesOriginalViewport(params: croppedParams, editedExtent: CGRect(x: 0, y: 0, width: 700, height: 800), sourceExtent: fullExtent)
              && !CanvasViewport.sharesOriginalViewport(params: rotatedParams, editedExtent: CGRect(x: 0, y: 0, width: 800, height: 1000), sourceExtent: fullExtent)
              && !CanvasViewport.sharesOriginalViewport(params: straightenedParams, editedExtent: fullExtent, sourceExtent: fullExtent),
              "crop, rotation and straighten isolate original comparison viewport")

        let resetSession = WorkspaceSessionState(persist: false)
        resetSession.mode = .browse
        resetSession.viewport.mode = .fit
        resetSession.viewport.mode = .manual
        resetSession.viewport.editedImageCenter = CGPoint(x: 0.25, y: 0.75)
        resetSession.viewport.screenPixelsPerEditedPixel = 0.45
        resetSession.resetManualViewport()
        check(resetSession.viewport.mode == .fit
              && resetSession.viewport.editedImageCenter == CGPoint(x: 0.5, y: 0.5)
              && resetSession.viewport.screenPixelsPerEditedPixel == 1,
              "resetManualViewport restores previous non-manual viewing preference and resets center/scale")
        // Non-square, offset rendered markers with the exact same derived quad at two resolutions.
        let source = CIImage(color:CIColor(red:0.2,green:0.3,blue:0.4)).cropped(to:extent)
        let marker = CIImage(color:.red).cropped(to:CGRect(x:190,y:115,width:24,height:24)).composited(over:source)
        var geo = EditParams(); geo.perspectiveAuto = true; geo.rotation = 90; geo.flipped = true
        let resolved = Engine.ResolvedPerspective(normalized:(CGPoint(x:0.08,y:0.92),CGPoint(x:0.94,y:0.95),CGPoint(x:0.90,y:0.04),CGPoint(x:0.03,y:0.08)))
        let full = Engine.geometry(marker,geo,resolvedAuto:resolved)
        let proxy = Engine.geometry(marker.transformed(by:CGAffineTransform(scaleX:0.5,y:0.5)),geo,resolvedAuto:resolved)
        check(abs(full.extent.width-proxy.extent.width*2)<=2 && abs(full.extent.height-proxy.extent.height*2)<=2,"one normalized auto quad differs only by at most two raster-rounding pixels across 2x resolution")
        func markerCentroid(_ image:CIImage) -> CGPoint {
            let e = image.extent.integral, w = Int(e.width), h = Int(e.height)
            var bytes = [UInt8](repeating:0,count:w*h*4)
            Engine.ctx.render(image,toBitmap:&bytes,rowBytes:w*4,bounds:e,format:.RGBA8,colorSpace:Engine.srgb)
            var x = 0.0,y = 0.0,n = 0.0
            for j in 0..<h { for i in 0..<w { let k = (j*w+i)*4; if bytes[k]>200 && bytes[k+1]<40 { x+=Double(i);y+=Double(j);n+=1 } } }
            return CGPoint(x:x/max(n,1)/Double(w),y:y/max(n,1)/Double(h))
        }
        let f = markerCentroid(full), r = markerCentroid(proxy)
        check(hypot(f.x-r.x,f.y-r.y)<0.01,"rendered marker correspondence survives perspective, rotation, flip and nonzero origin within raster tolerance")
        check(Engine.ctx.createCGImage(full,from:full.extent) != nil,"perspective marker graph actually rasterizes")
        var auto = EditParams(); auto.perspectiveAuto = true
        let first = Engine.resolvedPerspective(marker,auto), second = Engine.resolvedPerspective(marker,auto)
        check(first != nil && second != nil,"even no-detection is a resolved session result, reused across preview and WB")
        let exifURL = out.appendingPathComponent("oriented-marker.jpg")
        let exifBitmap = Engine.ctx.createCGImage(marker,from:extent)!
        let exifDestination = CGImageDestinationCreateWithURL(exifURL as CFURL,"public.jpeg" as CFString,1,nil)!
        CGImageDestinationAddImage(exifDestination,exifBitmap,[kCGImagePropertyOrientation:6] as CFDictionary)
        check(CGImageDestinationFinalize(exifDestination),"EXIF marker fixture is written by ImageIO")
        let oriented = Engine.decode(exifURL)!
        check(oriented.extent.width == extent.height && oriented.extent.height == extent.width,"EXIF orientation is decoded before the editing transform")
        let wb1 = Engine.sampledWhiteBalance(marker,params:auto,point:CGPoint(x:0.8,y:0.8))
        let wb2 = Engine.sampledWhiteBalance(marker,params:auto,point:CGPoint(x:0.8,y:0.8))
        check(wb1 != nil && wb1 == wb2,"WB repeatedly samples the same derived automatic geometry before toning")
        s.setReferencePhoto(s.current!.url)
        try await wait { s.referenceFrame != nil || s.referenceLoadFailed }
        check(s.referenceFrame != nil, "valid reference is ready")
        s.setReferencePhoto(out.appendingPathComponent("nonexistent-reference.jpg"))
        check(s.referenceFrame == nil, "old frame disappears before replacement is decoded")
        try await wait { s.referenceLoadFailed }
        check(s.referenceFrame == nil, "failed replacement never shows a previous reference")
        s.setReferencePhoto(nil)
        s.retouchActive = true
        s.createMask(.linear)
        check(s.maskDrawingKind == .linear && !s.retouchActive, "gradient takes ownership from retouch")
        s.whiteBalancePicker = true
        check(s.maskDrawingKind == nil && !s.retouchActive && s.whiteBalancePicker, "white balance cancels pending gradient")
        s.createMask(.linear); let hc = s.history.stack.count, wc = s.workMetrics.snapshot["sidecarWrite"]!
        var draft = Mask(); draft.kind = .linear; s.updateMaskDraft(draft); s.cancelMaskDrawing()
        check(s.params.masks.isEmpty && s.history.stack.count == hc && s.workMetrics.snapshot["sidecarWrite"] == wc,"cancelled gradient draft creates no empty mask, history or sidecar")
        s.retouchActive = true
        s.activateBrush(); let id = s.selectedMask!
        check(!s.retouchActive && !s.whiteBalancePicker, "mask brush takes ownership from retouch")
        check(s.params.masks.count == 1 && s.params.masks[0].kind == .brush && s.maskTool == .paint,"brush without a target creates and selects a valid brush mask")
        s.renameMask(id,name:"  天空细节  "); check(s.params.masks[0].name == "天空细节","mask rename trims and persists the real mask")
        let start = s.params, h = s.history.stack.count
        let token = s.parameterEdits.begin(); var brush = s.params.masks[0]
        brush.strokes = [Stroke(pts:[[0.2,0.7],[0.4,0.7]],radius:0.04,feather:0.5,erasing:false)]
        s.updateMaskLive(brush); s.parameterEdits.invalidate()
        check(s.params == start && s.history.stack.count == h && !s.parameterEdits.valid(token),"cancelling an actual stroke restores the complete mask without history")
        let done = s.parameterEdits.begin(); s.updateMaskLive(brush); _ = s.parameterEdits.complete(done); s.endEdit(); s.endEdit()
        check(s.history.stack.count == h+1 && s.params.masks[0].strokes.count == 1,"one completed stroke produces one undo entry")
        s.undo(); check(s.params == start,"stroke undo restores the prior mask")
        check(model.enabled(.masks) && model.enabled(.brush) && !model.enabled(.cancelJob),"command registry exposes real idle tool and cancel states")
        s.selectedPhotos = []; check(!model.enabled(.sync),"sync command disabled without targets")
        s.selectedPhotos = [s.items[1].id]; check(model.enabled(.sync),"sync command enabled for real targets")
        model.perform(.copy); check(s.copiedParams == s.params,"copy command shares the actual adjustment model")
        var sync = s.params; sync.exposure = 0.44
        await s.synchronize(sync,to:[s.items[1].url],groups:[.tone])
        check(!s.syncRunning && s.syncProgress == 1 && SidecarStore.load(for:s.items[1].url)?.params.exposure == 0.44,"sync progress reaches completion only after the target sidecar is written")
        s.createSnapshot(name:"R4验收"); s.setRating(4); let saved = s.params, name = s.current!.url
        s.select(4); try await wait { !s.previewing }; s.select(s.items.firstIndex(where:{$0.url == name})!); try await wait { !s.previewing }
        check(s.params == saved && s.current?.rating == 4 && s.snapshots.last?.name == "R4验收","switch and reopen restore exact parameters, rating and snapshot")
        let exported = out.appendingPathComponent("r4-batch"); try FileManager.default.createDirectory(at:exported,withIntermediateDirectories:true)
        s.exportSettings.format = "tiff"; s.exportSettings.tiffBitDepth = 16
        s.items[s.currentIndex].picked = true; _ = s.saveCurrent()
        await s.batchExport(to:exported,onlyPicked:true)
        check(!s.batchRunning && s.batchProgress == 1 && s.jobFailures.isEmpty,"real batch export completes, clears busy state and reports no failures")
        let file = exported.appendingPathComponent(name.deletingPathExtension().lastPathComponent+".tiff")
        let decoded = CGImageSourceCreateWithURL(file as CFURL,nil)!, image = CGImageSourceCreateImageAtIndex(decoded,0,nil)!
        check(image.bitsPerComponent == 16,"R4 workflow produces actual 16-bit TIFF")
        let bad = s.items[4].url, badPath = SidecarStore.url(for:bad), damaged = Data("{broken".utf8)
        try damaged.write(to:badPath)
        s.items = s.items.map { var i = $0;i.picked = i.url == bad;return i }
        await s.batchExport(to:exported,onlyPicked:true)
        check(!s.jobFailures.isEmpty && (try? Data(contentsOf:badPath)) == damaged,"batch fails safely on damaged sidecars and preserves their bytes")
        s.workflowError = nil
        s.startBatchExport(to:exported,onlyPicked:false)
        try await wait { s.batchRunning }; s.cancelJobs(); try await wait { !s.jobRunning }
        check(s.status.contains("取消") && s.batchProgress<1 && s.jobCancellation == nil,"cancelled batch cannot report completion and releases the command state")
        check(model.enabled(.batch) && model.enabled(.export),"output commands re-enable after cancellation")
        s.toggleCropMode(); s.set(\.cropW,0.3); s.finishWindowWork()
        check(!s.cropMode && s.params == saved && s.pendingPhotoEditID == nil && !s.temporaryPan,"window close cancels transient crop and releases editing context")
        // UI language is independent of persisted edits and processing work.
        let oldLanguage = UserDefaults.standard.string(forKey: AppLanguage.defaultsKey)
        defer {
            if let oldLanguage { AppLanguage.shared.select(oldLanguage) }
            else { AppLanguage.shared.select("system"); UserDefaults.standard.removeObject(forKey: AppLanguage.defaultsKey) }
        }
        check(AppLanguage.resolved("system",preferred:["zh-Hans-CN"]) == "zh-Hans" && AppLanguage.resolved("system",preferred:["en-US"]) == "en","language follows Chinese and English system preferences")
        check(AppLanguage.resolved("system",preferred:["fr-FR"]) == "en" && AppLanguage.valid("invalid") == "system","unsupported system languages fall back to English; invalid preference follows system")
        let langParams = s.params, langHistory = s.history.stack, langPhoto = s.current?.id
        let langMetrics = s.workMetrics.snapshot
        AppLanguage.shared.select("en")
        let localizedBuiltin = Preset(name:"通透",params:EditParams(),builtin:true)
        let opaqueUserPreset = Preset(name:"通透",params:EditParams())
        check(WorkspacePresetPolicy.filtered([localizedBuiltin,opaqueUserPreset],query:"Clear",collection:.all).map(\.id) == [localizedBuiltin.id],"English preset search translates only built-in names")
        check(opaqueUserPreset.name == "通透" && localizedBuiltin.name == "通透","localization does not rewrite persisted preset names")
        check(L10n.tr("导出失败：无法创建输出文件") == "Export failed: Could not create the output file","nested application error details translate")
        check(InspectorCategory.allCases.allSatisfy { ($0.localizedTitle as NSString).size(withAttributes:[.font:NSFont.systemFont(ofSize:10,weight:.medium)]).width <= 248.0/5 },"all English category labels fit the narrowest inspector without truncation")
        check(L10n.tr("自动水平") == "Auto Level" && L10n.tr("明暗") == "Light","English action and category labels")
        check(ParameterDescriptor.all.allSatisfy { L10n.tr($0.label) != $0.label },"all 45 parameter labels have English translations")
        check(ParameterGroupSchema.titles.allSatisfy { L10n.tr($0) != $0 },"all 15 parameter groups have English translations")
        check(L10n.tr("曝光数值") == "Exposure value" && L10n.tr("复位白平衡") == "Reset White Balance","composite accessibility labels translate")
        check(L10n.tr("导出 12 张") == "Export 12 Photos","dynamic plural-count UI uses translated template")
        let privateName = "原图-{0}-旅行.HIF"
        check(L10n.tr("已导出 " + privateName) == "Exported " + privateName,"interpolated filenames and literal braces are preserved")
        check(L10n.tr("无法读取 " + privateName + " 的编辑记录，原文件未修改。\nIO error") == "Could not read edits for " + privateName + ". The original file was preserved.\nIO error","multiline errors translate without changing filenames or diagnostics")
        check(L10n.tr("地平线校直 1.3°，已按最大内接矩形裁切") == "Leveled by 1.3° and trimmed to remove empty edges","cached formatted status text translates")
        check(L10n.tr("已按「人像」自动调整，可拖动强度滑杆微调").contains("Portrait"),"scene names in generated UI messages translate")
        check(s.params == langParams && s.history.stack == langHistory && s.current?.id == langPhoto && s.workMetrics.snapshot == langMetrics,"live language change preserves photo, parameters, history and all processing counters")
        // NEW-02: live interface-language refresh is asynchronous main-thread work: select()
        // writes the preference and posts didChange, then SwiftUI re-renders the whole tree and
        // WorkspaceBrowser.refresh() rewrites placeholders on a 1 ms RunLoop debounce. That can
        // take 0.1–0.5 s. The old fixed 30 ms Task.sleep was a race (Task.sleep only resumes when
        // the main actor is free). Poll a *bounded* condition instead and record observed latency.
        _ = NSApplication.shared
        let languageState = AppState()
        languageState.openFolder(out.appendingPathComponent("photo-fixtures"))
        try await wait { languageState.preview != nil && !languageState.previewing && languageState.items.count >= 3 }
        languageState.commit(EditParams())
        try await wait { !languageState.previewing }
        var languageEdit = languageState.params
        languageEdit.exposure = 0.77
        languageEdit.rotation = 2
        languageState.commit(languageEdit)
        try await wait { !languageState.previewing }
        let languageModel = WorkspaceWindowModel(state:languageState,session:WorkspaceSessionState(persist:false))
        let languageRoot = WorkspaceRootView(model:languageModel)
        let languageWindow = NSWindow(contentRect:CGRect(x:0,y:0,width:1200,height:820),styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
        languageWindow.title = "R4-Lang-W1-edit"
        languageWindow.isReleasedWhenClosed = false
        languageWindow.contentView = languageRoot; languageWindow.orderFront(nil)
        languageRoot.layoutSubtreeIfNeeded()
        struct LanguageWindowProbe {
            let name:String; let root:NSView; let window:NSWindow; let browse:Bool
            var chinese:String { browse ? "搜索名称/相机/关键词" : "搜索照片" }
            var english:String { browse ? "Search name / camera / keyword" : "Search photos" }
        }
        func languageDescendants(_ view:NSView) -> [NSView] { [view] + view.subviews.flatMap(languageDescendants) }
        func languageAlpha(_ view:NSView) -> Double {
            var a = 1.0, x: NSView? = view
            while let c = x { a *= Double(c.alphaValue); x = c.superview }
            return a
        }
        func languageVisiblePlaceholders(_ root:NSView,browse:Bool) -> [String] {
            let all = languageDescendants(root)
            if browse {
                return all.compactMap { $0 as? NSTextField }
                    .filter { !($0 is NSSearchField) && !$0.isHiddenOrHasHiddenAncestor && $0.window != nil && languageAlpha($0) > 0.5 }
                    .compactMap { $0.placeholderString }
                    .filter { $0.contains("搜索") || $0.contains("Search ") }
            }
            return all.compactMap { $0 as? NSSearchField }
                .filter { !$0.isHiddenOrHasHiddenAncestor && $0.window != nil && languageAlpha($0) > 0.5 }
                .map { $0.placeholderString ?? "<nil>" }
        }
        func languageDescribe(_ probe:LanguageWindowProbe) -> String {
            let actual = languageVisiblePlaceholders(probe.root,browse:probe.browse)
            let nsSearch = languageDescendants(probe.root).compactMap { $0 as? NSSearchField }
                .map { "\($0.placeholderString ?? "<nil>")(hidden=\($0.isHiddenOrHasHiddenAncestor),alpha=\(String(format:"%.2f",languageAlpha($0))))" }
            return "\(probe.name)[window=\"\(probe.window.title.isEmpty ? "?" : probe.window.title)\",visible=\(probe.window.isVisible),key=\(probe.window.isKeyWindow),actual=\(actual),NSSearchField=\(nsSearch)]"
        }
        var languageTimings: [[String:Any]] = []
        @discardableResult
        func languageSwitch(_ phase:String, to choice:String, windows:[LanguageWindowProbe], timeoutMs:Double = 5000, selecting:Bool = true, afterSelect:(() -> Void)? = nil) async -> Bool {
            let english = choice == "en"
            let started = Date()
            if selecting { AppLanguage.shared.select(choice) }
            let selectMs = Date().timeIntervalSince(started) * 1000
            afterSelect?()
            let pollStart = Date()
            var ok = false
            while true {
                ok = windows.allSatisfy { w in
                    languageVisiblePlaceholders(w.root,browse:w.browse) == [english ? w.english : w.chinese]
                }
                if ok || Date().timeIntervalSince(pollStart) * 1000 >= timeoutMs { break }
                try? await Task.sleep(nanoseconds:4_000_000)
            }
            let totalMs = Date().timeIntervalSince(started) * 1000
            let snapshot = windows.map { w in "\(w.name)=\(languageVisiblePlaceholders(w.root,browse:w.browse).joined(separator:","))" }.joined(separator:"; ")
            if !ok {
                print(String(format:"R4 LANG TIMEOUT %@ after %.1fms (select %.1fms, timeout %.0fms): expected=%@ actual: %@",
                             phase,totalMs,selectMs,timeoutMs,english ? "English" : "Chinese",
                             windows.map(languageDescribe).joined(separator:" | ")))
                fflush(stdout)
            }
            languageTimings.append(["phase":phase,"to":choice,"windowCount":windows.count,
                                    "selectMs":(selectMs * 10).rounded() / 10,"latencyMs":(totalMs * 10).rounded() / 10,
                                    "timeoutMs":timeoutMs,"ok":ok,"placeholders":snapshot])
            print(String(format:"R4 LANG timing %@ -> %@: %.1fms total (select %.1fms, %d window(s), timeout %.0fms, ok=%@) %@",
                         phase,choice,totalMs,selectMs,windows.count,timeoutMs,ok ? "true" : "false",snapshot))
            fflush(stdout)
            return ok
        }
        let languageW1 = LanguageWindowProbe(name:"W1-edit",root:languageRoot,window:languageWindow,browse:false)
        let languageInitial = await languageSwitch("01 initial English launch",to:"en",windows:[languageW1],timeoutMs:3000,selecting:false)
        let languageHostIDs = languageRoot.shellDiagnostics["contentHostIDs"] as! [String:String]
        let languagePhoto = languageState.current?.url
        let languageParams = languageState.params
        let languageHistory = languageState.history.stack
        let languageHistoryIndex = languageState.history.index
        let languageItems = languageState.items.map(\.id)
        let languageWrites = languageState.workMetrics.snapshot["sidecarWrite"] ?? 0
        func languageStateIntact() -> Bool {
            languageState.params == languageParams && languageState.history.stack == languageHistory
                && languageState.history.index == languageHistoryIndex && languageState.current?.url == languagePhoto
                && languageState.items.map(\.id) == languageItems
                && languageState.workMetrics.snapshot["sidecarWrite"] == languageWrites
        }
        check(languageInitial,"AppKit search localizes on initial English launch")
        let languageToChinese = await languageSwitch("02 single window en→zh",to:"zh-Hans",windows:[languageW1],timeoutMs:5000)
        check(languageToChinese,"AppKit search updates live when switching back to Chinese")
        check(languageRoot.shellDiagnostics["contentHostIDs"] as! [String:String] == languageHostIDs,"language switch does not remount canvas or sidebars")
        check(L10n.tr("自动水平") == "自动水平" && languageStateIntact(),"Chinese restoration preserves editing state")
        let languageBackToEnglish = await languageSwitch("03 single window zh→en",to:"en",windows:[languageW1],timeoutMs:5000)
        check(languageBackToEnglish && languageStateIntact() && L10n.tr("自动水平") == "Auto Level"
              && languageRoot.shellDiagnostics["contentHostIDs"] as! [String:String] == languageHostIDs,
              "English round trip preserves photo, parameters, history and host identity")
        let languageReactivated = await languageSwitch("04 single window en→zh then reactivate",to:"zh-Hans",windows:[languageW1],timeoutMs:5000) {
            languageWindow.makeKeyAndOrderFront(nil)
            languageWindow.orderFrontRegardless()
            NSApplication.shared.activate(ignoringOtherApps:true)
        }
        check(languageReactivated && languageStateIntact()
              && languageRoot.shellDiagnostics["contentHostIDs"] as! [String:String] == languageHostIDs,
              "reactivating a window after a language switch keeps localized search and editing state")
        // Three independent windows: edit(W1) + browse(W2) + edit(W3), each with its own AppState.
        let languageBrowseState = AppState()
        languageBrowseState.openFolder(out.appendingPathComponent("photo-fixtures"))
        try await wait { !languageBrowseState.folderLoading && languageBrowseState.items.count >= 3 && languageBrowseState.preview != nil && !languageBrowseState.previewing }
        languageBrowseState.selectedPhotos = [languageBrowseState.items[1].id]
        let languageBrowseSelection = languageBrowseState.selectedPhotos
        let languageBrowseItems = languageBrowseState.items.map(\.id)
        let languageBrowseSession = WorkspaceSessionState(persist:false); languageBrowseSession.mode = .browse
        let languageBrowseModel = WorkspaceWindowModel(state:languageBrowseState,session:languageBrowseSession)
        let languageBrowseRoot = WorkspaceRootView(model:languageBrowseModel)
        let languageBrowseWindow = NSWindow(contentRect:CGRect(x:40,y:40,width:1200,height:820),styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
        languageBrowseWindow.title = "R4-Lang-W2-browse"
        languageBrowseWindow.isReleasedWhenClosed = false
        languageBrowseWindow.contentView = languageBrowseRoot; languageBrowseWindow.orderFront(nil)
        languageBrowseRoot.layoutSubtreeIfNeeded()
        let languageThirdState = AppState()
        let languageThirdModel = WorkspaceWindowModel(state:languageThirdState,session:WorkspaceSessionState(persist:false))
        let languageThirdRoot = WorkspaceRootView(model:languageThirdModel)
        let languageThirdWindow = NSWindow(contentRect:CGRect(x:80,y:80,width:1200,height:820),styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
        languageThirdWindow.title = "R4-Lang-W3-edit"
        languageThirdWindow.isReleasedWhenClosed = false
        languageThirdWindow.contentView = languageThirdRoot; languageThirdWindow.orderFront(nil)
        languageThirdRoot.layoutSubtreeIfNeeded()
        let languageW2 = LanguageWindowProbe(name:"W2-browse",root:languageBrowseRoot,window:languageBrowseWindow,browse:true)
        let languageW3 = LanguageWindowProbe(name:"W3-edit",root:languageThirdRoot,window:languageThirdWindow,browse:false)
        let languageThreeInitial = await languageSwitch("05 three windows launch in the current Chinese language",to:"zh-Hans",windows:[languageW1,languageW2,languageW3],timeoutMs:5000,selecting:false)
        let languageW2HostIDs = languageBrowseRoot.shellDiagnostics["contentHostIDs"] as! [String:String]
        let languageW3HostIDs = languageThirdRoot.shellDiagnostics["contentHostIDs"] as! [String:String]
        check(languageThreeInitial && languageBrowseState.selectedPhotos == languageBrowseSelection
              && languageBrowseState.items.map(\.id) == languageBrowseItems,
              "browse and edit windows launch in the current Chinese language without changing the browse selection")
        let languageThreeEnglish = await languageSwitch("06 three windows zh→en",to:"en",windows:[languageW1,languageW2,languageW3],timeoutMs:7000)
        check(languageThreeEnglish && languageStateIntact()
              && languageBrowseState.selectedPhotos == languageBrowseSelection
              && languageBrowseState.items.map(\.id) == languageBrowseItems
              && languageRoot.shellDiagnostics["contentHostIDs"] as! [String:String] == languageHostIDs
              && languageBrowseRoot.shellDiagnostics["contentHostIDs"] as! [String:String] == languageW2HostIDs
              && languageThirdRoot.shellDiagnostics["contentHostIDs"] as! [String:String] == languageW3HostIDs,
              "one language change updates edit, browse and edit windows together without remounting or losing state")
        let languageThreeChinese = await languageSwitch("07 three windows en→zh",to:"zh-Hans",windows:[languageW1,languageW2,languageW3],timeoutMs:7000)
        check(languageThreeChinese && languageStateIntact()
              && languageBrowseState.selectedPhotos == languageBrowseSelection
              && languageBrowseState.items.map(\.id) == languageBrowseItems
              && languageRoot.shellDiagnostics["contentHostIDs"] as! [String:String] == languageHostIDs
              && languageBrowseRoot.shellDiagnostics["contentHostIDs"] as! [String:String] == languageW2HostIDs
              && languageThirdRoot.shellDiagnostics["contentHostIDs"] as! [String:String] == languageW3HostIDs,
              "three-window round trip back to Chinese keeps edit state, browse selection and all host identities")
        let languageReport: [String:Any] = ["timer":"wall clock from before AppLanguage.shared.select() to the first bounded 4 ms poll that observed every expected placeholder",
                                             "recordedAt":ISO8601DateFormatter().string(from:Date()),"switches":languageTimings]
        try JSONSerialization.data(withJSONObject:languageReport,options:[.prettyPrinted,.sortedKeys]).write(to:out.appendingPathComponent("workspace-r4-language-timings.json"))
        let languageLatencies = languageTimings.compactMap { $0["latencyMs"] as? Double }
        print(String(format:"R4 LANG summary: switches=%d max=%.1fms min=%.1fms allOK=%@",languageTimings.count,languageLatencies.max() ?? 0,languageLatencies.min() ?? 0,languageTimings.allSatisfy { ($0["ok"] as? Bool) == true } ? "true" : "false"))
        fflush(stdout)
        languageBrowseWindow.orderOut(nil); languageBrowseWindow.contentView = nil; languageBrowseWindow.close()
        languageThirdWindow.orderOut(nil); languageThirdWindow.contentView = nil; languageThirdWindow.close()
        languageWindow.orderOut(nil); languageWindow.contentView = nil; languageWindow.close()
        languageBrowseState.finishWindowWork(); languageThirdState.finishWindowWork(); languageState.finishWindowWork()
        let lensSample=LensCalibration(model:"ptlens",focal:50,crop:1,coefficients:[0,0.02,0,0.98])
        let lensValue=LensCorrection(name:"Test EF",cameraCrop:1,distortion:lensSample)
        var lensParams=EditParams(); lensParams.lensCorrection=lensValue
        let lensRoundTrip=try JSONDecoder().decode(EditParams.self,from:JSONEncoder().encode(lensParams))
        check(lensRoundTrip == lensParams,"lens coefficients survive sidecar parameter round trip")
        let oldParams=try JSONDecoder().decode(EditParams.self,from:Data("{}".utf8))
        check(oldParams.lensCorrection == nil,"older sidecars keep lens correction off")
        check(ParameterGroupSchema.modified("镜头校正",in:lensParams),"lens profile marks correction group modified")
        check(ParameterGroupSchema.reset("镜头校正",in:lensParams).lensCorrection == nil,"group reset removes lens profile")
        let prior=s.params
        var applied=prior; applied.lensCorrection=lensValue; s.commit(applied)
        check(s.params.lensCorrection==lensValue,"lens profile uses normal commit pipeline")
        let previewParams=s.params, previewHistory=s.history.stack, previewWrites=s.workMetrics.snapshot["sidecarWrite"]
        s.lensCompare=true; s.lensGrid=true
        try await wait { !s.previewing }
        var withoutLens=previewParams; withoutLens.lensCorrection=nil
        check(s.previewFrame?.key.paramsFingerprint == PreviewFrame.fingerprint(withoutLens),"lens comparison bypasses only the lens profile in preview")
        check(s.params==previewParams && s.history.stack==previewHistory && s.workMetrics.snapshot["sidecarWrite"]==previewWrites,"lens comparison and grid never write edits or history")
        s.lensCompare=false; try await wait { !s.previewing }
        check(s.previewFrame?.key.paramsFingerprint == PreviewFrame.fingerprint(previewParams),"leaving lens comparison restores corrected preview")
        s.lensCompare=true; s.showBefore=true
        check(!s.lensCompare,"original comparison exits lens-only comparison")
        s.showBefore=false; s.lensGrid=false
        var method=lensValue; method.selectionMethod="manual"
        let persistedMethod=try JSONDecoder().decode(LensCorrection.self,from:JSONEncoder().encode(method))
        check(persistedMethod.selectionMethod=="manual","profile selection provenance persists")
        check(lensValue.selectionMethod==nil,"legacy profiles have unknown selection provenance")
        let lutRoot=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:lutRoot,withIntermediateDirectories:true)
        let oldLUT=UserDefaults.standard.string(forKey:"clutDirectory")
        let library=CLUTLibrary()
        defer { if let oldLUT { UserDefaults.standard.set(oldLUT,forKey:"clutDirectory") } else { UserDefaults.standard.removeObject(forKey:"clutDirectory") }; try? FileManager.default.removeItem(at:lutRoot) }
        UserDefaults.standard.set(lutRoot.path,forKey:"clutDirectory")
        try Data("LUT_3D_SIZE 2\n".utf8).write(to:lutRoot.appendingPathComponent("a.cube"))
        let initial=await Task.detached { library.list() }.value
        check(initial==["a.cube"],"background LUT scan reads 3D cube headers")
        try Data("LUT_1D_SIZE 2\n".utf8).write(to:lutRoot.appendingPathComponent("one.cube"))
        try Data().write(to:lutRoot.appendingPathComponent("b.png"))
        library.invalidate()
        let refreshed=await Task.detached { library.list() }.value
        check(refreshed==["a.cube","b.png"],"refresh invalidates LUT listing and excludes 1D LUTs")
        UserDefaults.standard.set(lutRoot.appendingPathComponent("missing").path,forKey:"clutDirectory")
        let changed=await Task.detached { library.list() }.value
        check(changed.isEmpty,"LUT cache cannot leak results across configured directories")
        s.undo(); check(s.params==prior,"lens correction is undoable")
        s.set(\.clutStrength, 0); s.endEdit()
        s.showBefore=true; s.splitComparison=true
        s.applyCLUT("a.cube")
        check(s.params.clutName=="a.cube" && abs(s.params.clutStrength-1.0)<1e-6,"applyCLUT restores full strength when strength was zero")
        check(!s.showBefore && !s.splitComparison && !s.lensCompare,"applyCLUT exits before and comparison modes")
        s.toggleCropMode()
        check(s.cropSession != nil,"entering crop mode opens cropSession")
        s.showBefore=true; s.splitComparison=true
        let preAICanvasID=s.canvasResetID
        var aiCandidate=s.params; aiCandidate.exposure=0.45; aiCandidate.cropW=0.82; aiCandidate.cropH=0.85
        let preAIHist=s.history.stack.count
        s.applyAICandidate(aiCandidate, statusMessage: "AI Applied Test")
        try await wait { !s.previewing }
        check(s.cropSession == nil && !s.cropMode,"applyAICandidate closes active cropSession instead of blocking commit")
        check(!s.showBefore && !s.splitComparison && !s.lensCompare,"applyAICandidate clears conflicting comparison overlays")
        check(s.params == aiCandidate && s.history.stack.count > preAIHist,"applyAICandidate commits params and records undo history")
        check(s.canvasResetID != preAICanvasID,"applyAICandidate resets viewport when crop changes")
        check(s.previewFrame != nil,"applyAICandidate produces valid preview frame")
        let fullDisp=CIImage(color:CIColor(red:0.7,green:0.7,blue:0.7,alpha:1)).cropped(to:CGRect(x:0,y:0,width:400,height:300))
        let smallImg=CIImage(color:CIColor(red:0.2,green:0.3,blue:0.4,alpha:1)).cropped(to:CGRect(x:0,y:0,width:100,height:75))
        let resolvedDisp=Engine.resolveBokehDepth(smallImg,EditParams(),disparityMask:fullDisp)
        check(resolvedDisp?.extent == smallImg.extent,"resolveBokehDepth scales disparity mask to match target render extent")

        // 自动水平与防黑角/比例锁定裁剪工作流测试
        let oldCustomW = UserDefaults.standard.object(forKey: "phos.crop.customW")
        let oldCustomH = UserDefaults.standard.object(forKey: "phos.crop.customH")
        defer {
            if let oldCustomW { UserDefaults.standard.set(oldCustomW, forKey: "phos.crop.customW") }
            else { UserDefaults.standard.removeObject(forKey: "phos.crop.customW") }
            if let oldCustomH { UserDefaults.standard.set(oldCustomH, forKey: "phos.crop.customH") }
            else { UserDefaults.standard.removeObject(forKey: "phos.crop.customH") }
        }
        s.resetCropAndGeometry()
        let histBeforeCropEnter = s.history.stack.count
        s.toggleCropMode()
        check(s.cropPreset == .original && s.cropAspectLocked && s.cropLockedRatio != nil && s.history.stack.count == histBeforeCropEnter,
              "entering crop mode on uncropped photo defaults to locked original aspect without adding history")
        s.cancelCrop()
        check(s.applyCustomCropAspect(width: 21, height: 9), "applyCustomCropAspect accepts 21:9 aspect ratio")
        let cropSize219 = s.currentCroppedPixelSize()
        check(s.cropPreset == .custom && s.cropAspectLocked && s.cropCustomRatioLabel == "21:9"
              && abs(cropSize219.width / max(1, cropSize219.height) - 21.0 / 9.0) < 0.08,
              "custom 21:9 crop aspect locks and crops accurately on canvas")
        s.flipCropAspect()
        let cropSize921 = s.currentCroppedPixelSize()
        check(s.cropCustomRatioLabel == "9:21" && abs(cropSize921.width / max(1, cropSize921.height) - 9.0 / 21.0) < 0.08,
              "flipCropAspect swaps custom 21:9 to 9:21 cleanly")
        check(!s.applyCustomCropAspect(width: 0, height: 9)
              && !s.applyCustomCropAspect(width: -21, height: 9)
              && !s.applyCustomCropAspect(width: 100, height: 1),
              "invalid or out-of-range custom crop aspect ratios are rejected")
        s.resetCropAndGeometry()
        check(s.cropPreset == .original && s.cropAspectLocked,
              "resetCropAndGeometry restores full frame locked to original aspect")
        s.selectCropPreset(.sixteenNine)
        let cropSize169 = s.currentCroppedPixelSize()
        check(s.cropAspectLocked && abs(cropSize169.width / max(1, cropSize169.height) - 16.0 / 9.0) < 0.05,"selectCropPreset(.sixteenNine) locks 16:9 ratio accurately on rotated canvas")
        s.setStraighten(4.5, constrain: true)
        check(abs(s.params.straighten - 4.5) < 1e-6 && s.params.cropW < 0.99 && s.params.cropH < 0.99,"setStraighten trims black corners automatically when tilted")
        let cropSizeAfterTilt = s.currentCroppedPixelSize()
        check(abs(cropSizeAfterTilt.width / max(1, cropSizeAfterTilt.height) - 16.0 / 9.0) < 0.08,"setStraighten preserves locked 16:9 ratio during auto-trim")
        s.resetCropAndGeometry()
        s.setStraighten(5.0, constrain: true)
        check(s.params.cropW < 0.98 && s.params.cropH < 0.98,"tilting full-frame photo trims corners")
        s.setStraighten(0.0, constrain: true)
        check(abs(s.params.cropX) < 1e-3 && abs(s.params.cropY) < 1e-3 && abs(s.params.cropW - 1.0) < 1e-3 && abs(s.params.cropH - 1.0) < 1e-3,"returning straighten to zero restores full uncropped frame")
        s.applyStraightenLine(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 300, y: 100 + 200 * tan(3.0 * Double.pi / 180.0)))
        check(abs(s.params.straighten - 3.0) < 0.1,"applyStraightenLine snaps drawn horizon delta accurately")
        s.resetCropAndGeometry()

        // 8 项用户反馈回归验收：新建文件夹面板、选定/筛选批量导出、导出预设、名称排序、切图缓存命中
        let openPanelDefault = WorkspaceWindowModel.makeFolderPanel(directory: out)
        let exportPanelCreatable = WorkspaceWindowModel.makeFolderPanel(directory: out, canCreateDirectories: true)
        check(!openPanelDefault.canCreateDirectories && exportPanelCreatable.canCreateDirectories,
              "folder panel keeps source open read-only while enabling New Folder button in export")

        let sortedNames = WorkspacePresetPolicy.filtered([
            Preset(name: "Film 10", params: EditParams()),
            Preset(name: "Film 2", params: EditParams()),
            Preset(name: "Film 1", params: EditParams())
        ], query: "", collection: .personal).map(\.name)
        check(sortedNames == ["Film 1", "Film 2", "Film 10"],
              "WorkspacePresetPolicy.filtered applies localized natural sort to imported presets")

        var capCheck = ExportSettings(); capCheck.format = "jpg"; capCheck.limitFileSize = true
        check(WorkspaceExportValidation.error(capCheck, edge: "0", sizeLimitMB: "0.05") != nil
              && WorkspaceExportValidation.error(capCheck, edge: "0", sizeLimitMB: "4.0") == nil
              && ExportPreset.builtins.count >= 4,
              "ExportPreset builtins and file size limit validation behave cleanly")

        // 批量导出范围：已选 > 筛选 > 全部，筛选5星不误导全部
        s.filterRating = 0; s.filterPicked = false; s.filterColorLabel = nil
        s.select(0); try await wait { !s.previewing }
        s.setRating(5, for: s.items[0].id)
        s.setRating(3, for: s.items[1].id)
        s.setRating(5, for: s.items[2].id)
        s.selectedPhotos = [s.items[1].id]
        check(s.defaultBatchExportScope == .selected && s.exportItems(for: .selected).map(\.id) == [s.items[1].id],
              "default batch scope picks selected photos when selection is non-empty")
        s.selectedPhotos = []
        s.filterRating = 5
        check(s.defaultBatchExportScope == .filtered && Set(s.exportItems(for: .filtered).map(\.id)) == Set([s.items[0].id, s.items[2].id]),
              "filtered 5-star photos are targeted accurately by defaultBatchExportScope")
        let filteredDir = out.appendingPathComponent("r4-filtered-export")
        try FileManager.default.createDirectory(at: filteredDir, withIntermediateDirectories: true)
        s.exportSettings = ExportSettings(); s.exportSettings.format = "jpg"
        await s.batchExport(to: filteredDir, scope: .filtered)
        let exportedNames = Set((try FileManager.default.contentsOfDirectory(atPath: filteredDir.path)).filter { $0.hasSuffix(".jpg") })
        let expectedNames = Set([s.items[0].url.deletingPathExtension().lastPathComponent + ".jpg",
                                 s.items[2].url.deletingPathExtension().lastPathComponent + ".jpg"])
        check(exportedNames == expectedNames,
              "batchExport(scope: .filtered) writes only the filtered 5-star files")
        s.filterRating = 0

        // 切图缓存命中：切到另一张再切回，不重复触发 decode 与 render 且参数完整一致
        s.select(0); try await wait { !s.previewing }
        s.select(1); try await wait { !s.previewing }
        let beforeSwitchMetrics = s.workMetrics.snapshot
        s.select(0)
        let afterSwitchMetrics = s.workMetrics.snapshot
        check(!s.previewing && s.previewFrame != nil
              && afterSwitchMetrics["decode"] == beforeSwitchMetrics["decode"]
              && afterSwitchMetrics["render"] == beforeSwitchMetrics["render"],
              "switching back to a recently viewed photo hits previewFrameCache without re-decoding or re-rendering (previewing=\(s.previewing), frameNil=\(s.previewFrame == nil), decode=\(beforeSwitchMetrics["decode"] ?? -1)->\(afterSwitchMetrics["decode"] ?? -1), render=\(beforeSwitchMetrics["render"] ?? -1)->\(afterSwitchMetrics["render"] ?? -1))")

        // 实时预览预设：不改历史栈、取消后恢复真实渲染
        let histBeforeHover = s.history.stack.count
        let savedExposure = s.params.exposure
        var hoverPresetParams = EditParams(); hoverPresetParams.exposure = savedExposure + 0.9
        let hoverPreset = Preset(name: "HoverTest", params: hoverPresetParams)
        s.previewPresetLive(hoverPreset)
        try await wait { !s.previewing }
        check(s.history.stack.count == histBeforeHover && s.params.exposure == savedExposure && s.presetPreviewParams != nil,
              "live preset preview updates canvas without mutating params or undo history")
        s.previewPresetLive(nil)
        try await wait { !s.previewing }
        check(s.presetPreviewParams == nil && s.params.exposure == savedExposure,
              "clearing live preset preview restores photo rendering")

        // 分作用域缩略图调度：网格多卡片逐格上报与侧栏共存，离开网格后自动释放离屏需求
        s.requestThumbnails(Set([s.items[0].id]))
        var gridDemand: Set<UUID> = []
        for idx in 1...3 {
            gridDemand.insert(s.items[idx].id)
            s.setGridThumbnailDemand(gridDemand)
        }
        try await wait { s.thumbnailActiveCount == 0 && s.items[0...3].allSatisfy { $0.thumb != nil } }
        check(s.items[0...3].allSatisfy { $0.thumb != nil },
              "scoped grid and browser thumbnail demands coexist across incremental cell appearances")
        s.setGridThumbnailDemand([])
        check(s.items[0].thumb != nil && s.items[1...3].allSatisfy { $0.thumb == nil },
              "clearing grid thumbnail demand retains browser demand and drops off-demand grid thumbnails")

        // 5 项用户体验改进回归验收：HSL 色票、预设分组存储、切图及返回自动恢复合适比例
        check(HSLMix.swatchRGBs.count == HSLMix.names.count && HSLMix.swatchRGBs.count == 8,
              "HSLMix provides 8 color swatches matching its 8 hue band names")

        let groupSuite = "phos.r4.presetGroups.\(UUID().uuidString)"
        let groupDefaults = UserDefaults(suiteName: groupSuite)!
        defer { groupDefaults.removePersistentDomain(forName: groupSuite) }
        _ = WorkspacePresetGroupStore.add("人像精修", defaults: groupDefaults)
        _ = WorkspacePresetGroupStore.add("胶片模拟", defaults: groupDefaults)
        _ = WorkspacePresetGroupStore.add("人像精修", defaults: groupDefaults)
        check(WorkspacePresetGroupStore.load(defaults: groupDefaults) == ["胶片模拟", "人像精修"],
              "WorkspacePresetGroupStore persists sorted deduplicated custom preset groups")
        _ = WorkspacePresetGroupStore.rename(from: "人像精修", to: "人像", defaults: groupDefaults)
        _ = WorkspacePresetGroupStore.remove("胶片模拟", defaults: groupDefaults)
        let mergedSections = WorkspacePresetPolicy.sections(
            for: s.loadPresets().filter(\.builtin) + [Preset(name: "Test", params: EditParams(), group: "")],
            customGroups: WorkspacePresetGroupStore.load(defaults: groupDefaults),
            includeEmptyGroups: true
        )
        check(mergedSections.contains(where: { $0.title == "人像" && $0.isCustomGroup && $0.presets.isEmpty })
              && mergedSections.contains(where: { $0.key == "__ungrouped__" }),
              "WorkspacePresetPolicy.sections displays empty custom groups alongside builtins and ungrouped presets")

        // 双指放大/1:1 后切换下一张与返回原图，均自动复位回合适比例
        s.select(0); try await wait { s.source != nil && !s.previewing }
        session.viewport.mode = .manual
        session.viewport.editedImageCenter = CGPoint(x: 0.2, y: 0.8)
        session.viewport.screenPixelsPerEditedPixel = 3.5
        s.oneToOne = true
        s.select(1); try await wait { s.source != nil && !s.previewing }
        check(!s.oneToOne && session.viewport.mode != .manual
              && session.viewport.editedImageCenter == CGPoint(x: 0.5, y: 0.5)
              && session.viewport.screenPixelsPerEditedPixel == 1,
              "switching to next photo resets manual zoom and 1:1 back to fit view")
        session.viewport.mode = .manual
        session.viewport.editedImageCenter = CGPoint(x: 0.75, y: 0.25)
        session.viewport.screenPixelsPerEditedPixel = 2.4
        s.oneToOne = true
        s.select(0); try await wait { s.source != nil && !s.previewing }
        check(!s.oneToOne && session.viewport.mode != .manual
              && session.viewport.editedImageCenter == CGPoint(x: 0.5, y: 0.5)
              && session.viewport.screenPixelsPerEditedPixel == 1,
              "returning to previously zoomed photo also resets back to fit view")

        // 编辑模式默认固定停靠 + 自动开关切换 + 滞回 + 裁剪冻结 + 防抖 + 手动锁定 + 旧偏好迁移
        let defaultDockSession = WorkspaceSessionState(persist: false)
        defaultDockSession.updateAutoDock(aspect: 0.67, immediate: true, cropActive: false)
        check(defaultDockSession.dockPolicy == .lockedBottom
              && !defaultDockSession.isAutoDockEnabled
              && defaultDockSession.resolvedDock == .bottom,
              "edit browser defaults to locked bottom even when loading portrait photo")
        defaultDockSession.toggleAutoDock()
        defaultDockSession.updateAutoDock(aspect: 0.67, immediate: true, cropActive: false)
        let becameLeftWhenAuto = defaultDockSession.dockPolicy == .auto
            && defaultDockSession.isAutoDockEnabled
            && defaultDockSession.resolvedDock == .left
        defaultDockSession.toggleAutoDock()
        defaultDockSession.updateAutoDock(aspect: 1.50, immediate: true, cropActive: false)
        check(becameLeftWhenAuto
              && defaultDockSession.dockPolicy == .lockedLeft
              && !defaultDockSession.isAutoDockEnabled
              && defaultDockSession.resolvedDock == .left,
              "toggleAutoDock enables portrait/landscape switching and locks current dock when turned off")

        check(WorkspaceSessionState.computeDock(policy: .auto, aspect: 0.66, previous: .bottom) == .left
              && WorkspaceSessionState.computeDock(policy: .auto, aspect: 1.50, previous: .left) == .bottom
              && WorkspaceSessionState.computeDock(policy: .auto, aspect: 1.00, previous: .left) == .left
              && WorkspaceSessionState.computeDock(policy: .auto, aspect: 1.00, previous: .bottom) == .bottom
              && WorkspaceSessionState.computeDock(policy: .lockedLeft, aspect: 1.50, previous: .bottom) == .left
              && WorkspaceSessionState.computeDock(policy: .lockedBottom, aspect: 0.66, previous: .left) == .bottom,
              "auto dock computes portrait-left, landscape-bottom, square hysteresis and manual overrides")

        let dockSession = WorkspaceSessionState(persist: false)
        dockSession.dockPolicy = .auto
        dockSession.updateAutoDock(aspect: 0.67, immediate: true, cropActive: false)
        check(dockSession.resolvedDock == .left, "immediate portrait photo docks browser on left")
        dockSession.updateAutoDock(aspect: 1.50, immediate: false, cropActive: true)
        try await Task.sleep(nanoseconds: 280_000_000)
        check(dockSession.resolvedDock == .left, "auto dock freezes while crop session is active")
        dockSession.updateAutoDock(aspect: 1.50, immediate: false, cropActive: false)
        try await Task.sleep(nanoseconds: 320_000_000)
        check(dockSession.resolvedDock == .bottom, "debounced landscape update docks browser at bottom")
        dockSession.dockPolicy = .lockedLeft
        check(dockSession.resolvedDock == .left, "manual lock immediately overrides resolved dock")

        let migSuite = "phos.r4.dockMig.\(UUID().uuidString)"
        let migDefaults = UserDefaults(suiteName: migSuite)!
        defer { migDefaults.removePersistentDomain(forName: migSuite) }
        migDefaults.set("filmstrip", forKey: "phos.workspace.mode")
        let migrated = WorkspaceSessionState(defaults: migDefaults)
        check(migrated.mode == .edit && migrated.dockPolicy == .lockedBottom && migrated.resolvedDock == .bottom,
              "legacy filmstrip preference migrates to edit mode locked bottom")
        let immSuite = "phos.r4.dockImm.\(UUID().uuidString)"
        let immDefaults = UserDefaults(suiteName: immSuite)!
        defer { immDefaults.removePersistentDomain(forName: immSuite) }
        immDefaults.set("immersive", forKey: "phos.workspace.mode")
        let migratedImm = WorkspaceSessionState(defaults: immDefaults)
        check(migratedImm.mode == .edit && migratedImm.dockPolicy == .lockedLeft && migratedImm.resolvedDock == .left,
              "legacy immersive preference migrates to edit mode locked left")

        // Bridge 分面汇总与连拍堆叠辅助验证
        let sampleItems = [
            PhotoItem(url: URL(fileURLWithPath: "/tmp/p1.arw"), rating: 5, picked: true, colorLabel: .green,
                      keywords: ["人像", "精选"], pixelSize: CGSize(width: 4000, height: 6000),
                      captureDay: "2026-10-01", fileSize: 24_000_000, fileFormat: "RAW"),
            PhotoItem(url: URL(fileURLWithPath: "/tmp/p2.jpg"), rating: 3, colorLabel: .red, rejected: true,
                      keywords: ["风景"], pixelSize: CGSize(width: 6000, height: 4000),
                      captureDay: "2026-10-01", fileSize: 5_000_000, fileFormat: "JPEG"),
            PhotoItem(url: URL(fileURLWithPath: "/tmp/p3.heic"), rating: 0,
                      pixelSize: CGSize(width: 3000, height: 3000),
                      captureDay: "2026-10-02", fileSize: 3_000_000, fileFormat: "HEIF")
        ]
        let sampleMetrics: [UUID: PhotoCullMetrics] = [
            sampleItems[0].id: PhotoCullMetrics(sharpnessScore: 0.9, exposureScore: 0.8, eyesClosed: false, isBlurry: false, burstGroupID: 1, isBurstBest: true, overallScore: 92),
            sampleItems[1].id: PhotoCullMetrics(sharpnessScore: 0.5, exposureScore: 0.7, eyesClosed: false, isBlurry: false, burstGroupID: 1, isBurstBest: false, overallScore: 55)
        ]
        let summary = PhotoFacetSummary.build(items: sampleItems, metrics: sampleMetrics)
        check(summary.totalCount == 3 && summary.orientationCounts[.portrait] == 1 && summary.orientationCounts[.landscape] == 1
              && summary.orientationCounts[.square] == 1 && summary.flagCounts[.picked] == 1 && summary.flagCounts[.rejected] == 1
              && summary.keywordCounts.first(where: { $0.tag == "人像" })?.count == 1,
              "PhotoFacetSummary tallies orientation, flags, formats and keywords")
        let collapsed = BurstStackHelper.entries(visibleIndices: [0, 1, 2], items: sampleItems, metrics: sampleMetrics, stackBursts: true, expandedGroups: [])
        let expanded = BurstStackHelper.entries(visibleIndices: [0, 1, 2], items: sampleItems, metrics: sampleMetrics, stackBursts: true, expandedGroups: [1])
        check(collapsed.count == 2 && collapsed[0].stackBadgeCount == 2 && collapsed[0].itemIndex == 0 && expanded.count == 3,
              "BurstStackHelper collapses bursts onto picked/best cover and expands cleanly")

        // BatchRenameEngine（循环重命名 + 旁档随动 + 撤销 + 冲突拦截）& OrganizeFilesEngine 测试
        let opsRoot = FileManager.default.temporaryDirectory.appendingPathComponent("phos-bridge-ops-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: opsRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: opsRoot) }
        let fileA = opsRoot.appendingPathComponent("shotA.jpg")
        let sideA = SidecarStore.url(for: fileA)
        let fileB = opsRoot.appendingPathComponent("shotB.jpg")
        try Data("A".utf8).write(to: fileA); try Data("SA".utf8).write(to: sideA)
        try Data("B".utf8).write(to: fileB)
        let opItems = [
            PhotoItem(url: fileA, captureDate: Date(timeIntervalSince1970: 1_700_000_000)),
            PhotoItem(url: fileB, captureDate: Date(timeIntervalSince1970: 1_700_000_000))
        ]
        var dupCfg = BatchRenameConfig(); dupCfg.template = "same"
        let dupRows = BatchRenameEngine.preview(items: opItems, config: dupCfg)
        check(dupRows.allSatisfy(\.hasConflict), "BatchRenameEngine flags in-batch filename collisions")

        let swapRows = [
            BatchRenamePreviewRow(id: opItems[0].id, sourceURL: fileA, destinationURL: fileB, originalName: "shotA.jpg", newName: "shotB.jpg"),
            BatchRenamePreviewRow(id: opItems[1].id, sourceURL: fileB, destinationURL: fileA, originalName: "shotB.jpg", newName: "shotA.jpg")
        ]
        let receipt = try BatchRenameEngine.execute(rows: swapRows)
        let swappedSideB = SidecarStore.url(for: fileB)
        check((try? Data(contentsOf: fileB)) == Data("A".utf8)
              && (try? Data(contentsOf: fileA)) == Data("B".utf8)
              && FileManager.default.fileExists(atPath: swappedSideB.path),
              "BatchRenameEngine handles cyclic two-phase renames and moves sidecar files")
        try BatchRenameEngine.undo(receipt: receipt)
        check((try? Data(contentsOf: fileA)) == Data("A".utf8) && FileManager.default.fileExists(atPath: sideA.path),
              "BatchRenameEngine undo restores original image and sidecar names")

        let destDir = opsRoot.appendingPathComponent("Organized", isDirectory: true)
        let res1 = try OrganizeFilesEngine.execute(urls: [fileA], to: destDir, operation: .copy, conflictPolicy: .autoNumber, includeSidecars: true)
        let res2 = try OrganizeFilesEngine.execute(urls: [fileA], to: destDir, operation: .copy, conflictPolicy: .autoNumber, includeSidecars: true)
        let copiedA = destDir.appendingPathComponent("shotA.jpg")
        let copiedA1 = destDir.appendingPathComponent("shotA-1.jpg")
        check(res1.succeeded == 1 && res2.succeeded == 1
              && FileManager.default.fileExists(atPath: copiedA.path)
              && FileManager.default.fileExists(atPath: copiedA1.path)
              && FileManager.default.fileExists(atPath: SidecarStore.url(for: copiedA).path),
              "OrganizeFilesEngine copies photos with sidecars and auto-numbers conflicts")

        check(res1.succeeded == 1 && res2.succeeded == 1
              && FileManager.default.fileExists(atPath: copiedA.path)
              && FileManager.default.fileExists(atPath: copiedA1.path)
              && FileManager.default.fileExists(atPath: SidecarStore.url(for: copiedA).path),
              "OrganizeFilesEngine copies photos with sidecars and auto-numbers conflicts")

        // Sony 优先读卡、机内标星（ARW TIFF / JPEG APP1 / HIF ISOBMFF）与保护锁导入端到端验证
        func buildMinimalTIFF(littleEndian: Bool, entries: [(tag: UInt16, type: UInt16, count: UInt32, valueOrOffset: UInt32, extraData: Data?)]) -> Data {
            var out = Data()
            func appendU16(_ v: UInt16) {
                if littleEndian {
                    out.append(UInt8(v & 0xFF)); out.append(UInt8((v >> 8) & 0xFF))
                } else {
                    out.append(UInt8((v >> 8) & 0xFF)); out.append(UInt8(v & 0xFF))
                }
            }
            func appendU32(_ v: UInt32) {
                if littleEndian {
                    out.append(UInt8(v & 0xFF)); out.append(UInt8((v >> 8) & 0xFF))
                    out.append(UInt8((v >> 16) & 0xFF)); out.append(UInt8((v >> 24) & 0xFF))
                } else {
                    out.append(UInt8((v >> 24) & 0xFF)); out.append(UInt8((v >> 16) & 0xFF))
                    out.append(UInt8((v >> 8) & 0xFF)); out.append(UInt8(v & 0xFF))
                }
            }
            if littleEndian { out.append(contentsOf: [0x49, 0x49]) } else { out.append(contentsOf: [0x4D, 0x4D]) }
            appendU16(0x002A)
            appendU32(8)
            appendU16(UInt16(entries.count))
            var extraCursor = UInt32(8 + 2 + entries.count * 12 + 4)
            var extraBlobs = Data()
            for e in entries {
                appendU16(e.tag)
                appendU16(e.type)
                appendU32(e.count)
                if let blob = e.extraData {
                    appendU32(extraCursor)
                    extraBlobs.append(blob)
                    extraCursor += UInt32(blob.count)
                } else {
                    // SHORT 单值左对齐存于 4 字节字段前 2 字节（兼容 II/MM 规范）
                    if e.type == 3 || e.type == 8 {
                        appendU16(UInt16(e.valueOrOffset & 0xFFFF))
                        appendU16(0)
                    } else {
                        appendU32(e.valueOrOffset)
                    }
                }
            }
            appendU32(0) // next IFD
            out.append(extraBlobs)
            return out
        }

        func buildJPEGWithAPP1(_ payload: Data) -> Data {
            var d = Data([0xFF, 0xD8, 0xFF, 0xE1])
            let segLen = UInt16(payload.count + 2)
            d.append(UInt8((segLen >> 8) & 0xFF)); d.append(UInt8(segLen & 0xFF))
            d.append(payload)
            d.append(contentsOf: [0xFF, 0xDA, 0x00, 0x08, 0x01, 0x01, 0x00, 0x00, 0x3F, 0x00, 0xFF, 0xD9])
            return d
        }

        let cardSandbox = FileManager.default.temporaryDirectory.appendingPathComponent("phos-card-\(UUID().uuidString)", isDirectory: true)
        let cardVol = cardSandbox.appendingPathComponent("SONY_CARD", isDirectory: true)
        let cardDCIM = cardVol.appendingPathComponent("DCIM", isDirectory: true)
        let cardSonyDir = cardDCIM.appendingPathComponent("100MSDCF", isDirectory: true)
        try FileManager.default.createDirectory(at: cardSonyDir, withIntermediateDirectories: true)

        var immutableURLs: [URL] = []
        defer {
            for var u in immutableURLs {
                var rv = URLResourceValues(); rv.isUserImmutable = false
                try? u.setResourceValues(rv)
            }
            try? FileManager.default.removeItem(at: cardSandbox)
        }

        // 1) Sony ARW (II little-endian: 0x4746 Rating = 4, 0x4749 RatingPercent = 75) + 机内保护锁
        var sonyARW = cardSonyDir.appendingPathComponent("DSC0001.ARW")
        let arwTIFF = buildMinimalTIFF(littleEndian: true, entries: [
            (tag: 0x4746, type: 3, count: 1, valueOrOffset: 4, extraData: nil),
            (tag: 0x4749, type: 3, count: 1, valueOrOffset: 75, extraData: nil)
        ])
        try arwTIFF.write(to: sonyARW)
        var lockRV = URLResourceValues(); lockRV.isUserImmutable = true
        try sonyARW.setResourceValues(lockRV)
        immutableURLs.append(sonyARW)

        // 同名配对未标星 JPG（测试 RAW+JPG 星标 & 保护锁联动）
        let pairedJPG = cardSonyDir.appendingPathComponent("DSC0001.JPG")
        try buildJPEGWithAPP1(Data([0x45, 0x78, 0x69, 0x66, 0x00, 0x00]) + buildMinimalTIFF(littleEndian: true, entries: [])).write(to: pairedJPG)

        // 2) 大端 TIFF 仅写 RatingPercent = 99 -> 映射 5★ + 内嵌 XMP 测试
        let bePercentFile = cardSonyDir.appendingPathComponent("DSC0002.NEF")
        try buildMinimalTIFF(littleEndian: false, entries: [
            (tag: 0x4749, type: 3, count: 1, valueOrOffset: 99, extraData: nil)
        ]).write(to: bePercentFile)

        // 3) JPEG APP1 Exif (Rating=3) 与 JPEG APP1 XMP (xmp:Rating="5")
        let jpgExif = cardSonyDir.appendingPathComponent("DSC0003.JPG")
        let jpgExifTIFF = buildMinimalTIFF(littleEndian: true, entries: [(tag: 0x4746, type: 3, count: 1, valueOrOffset: 3, extraData: nil)])
        try buildJPEGWithAPP1(Data([0x45, 0x78, 0x69, 0x66, 0x00, 0x00]) + jpgExifTIFF).write(to: jpgExif)

        let jpgXMP = cardSonyDir.appendingPathComponent("DSC0004.JPG")
        let xmpBody = Data("http://ns.adobe.com/xap/1.0/\0<x:xmpmeta><rdf:RDF><rdf:Description xmp:Rating=\"5\" xmp:Label=\"Green\"/></rdf:RDF></x:xmpmeta>".utf8)
        try buildJPEGWithAPP1(xmpBody).write(to: jpgXMP)

        // 4) Sony 10-bit HIF ISOBMFF 内嵌 Exif (Rating = 2)
        let sonyHIF = cardSonyDir.appendingPathComponent("DSC0005.HIF")
        var hifBytes = Data([0x00, 0x00, 0x00, 0x18]) + Data("ftypheic".utf8) + Data(repeating: 0, count: 12)
        hifBytes.append(Data([0x45, 0x78, 0x69, 0x66, 0x00, 0x00]))
        hifBytes.append(buildMinimalTIFF(littleEndian: true, entries: [(tag: 0x4746, type: 3, count: 1, valueOrOffset: 2, extraData: nil)]))
        try hifBytes.write(to: sonyHIF)

        let arwMeta = CameraRatingReader.read(url: sonyARW)
        let beMeta = CameraRatingReader.read(url: bePercentFile)
        let jpgExifMeta = CameraRatingReader.read(url: jpgExif)
        let jpgXMPMeta = CameraRatingReader.read(url: jpgXMP)
        let hifMeta = CameraRatingReader.read(url: sonyHIF)
        check(arwMeta.rating == 4 && arwMeta.isCameraProtected
              && beMeta.rating == 5 && jpgExifMeta.rating == 3
              && jpgXMPMeta.rating == 5 && jpgXMPMeta.colorLabel == .green
              && hifMeta.rating == 2,
              "CameraRatingReader reads Sony ARW TIFF, big-endian RatingPercent, JPEG Exif/XMP, HIF ISOBMFF and lock protection")

        let detectedCard = CameraCardDetector.detectCard(at: cardVol)
        check(detectedCard != nil && detectedCard?.brandHint == "Sony" && detectedCard?.hasDCIM == true
              && detectedCard?.scanRootURL.standardizedFileURL == cardDCIM.standardizedFileURL,
              "CameraCardDetector recognizes Sony DCIM 100MSDCF storage cards")

        // I10: default pairing only fills an *empty* star value from its RAW/JPG sibling.
        // Protection and colour labels are independent opt-ins and must not diffuse by default
        // (the old assertion expected the JPG to inherit the RAW's protection lock; that was
        // exactly the premature diffusion §2 asks us to remove, not the product semantics).
        let scanned = CardImportEngine.scan(rootURL: cardDCIM, syncPairedRatings: true)
        let scannedARW = scanned.first { $0.fileName == "DSC0001.ARW" }
        let scannedPairedJPG = scanned.first { $0.fileName == "DSC0001.JPG" }
        check(scanned.count == 6
              && scannedARW?.rating == 4 && scannedARW?.isCameraProtected == true
              && scannedPairedJPG?.rating == 4 && scannedPairedJPG?.isCameraProtected == false
              && scannedPairedJPG?.colorLabel == ColorLabel.none,
              "CardImportEngine default pairing fills only the empty paired rating (JPG 4★, protection off)")

        // Explicit protection linkage is the only way the RAW lock reaches the paired JPG.
        let protectionSynced = CardImportEngine.scan(rootURL: cardDCIM, syncPairedRatings: true, syncProtection: true)
        let protectionSyncedARW = protectionSynced.first { $0.fileName == "DSC0001.ARW" }
        let protectionSyncedJPG = protectionSynced.first { $0.fileName == "DSC0001.JPG" }
        check(protectionSynced.count == 6
              && protectionSyncedARW?.rating == 4 && protectionSyncedARW?.isCameraProtected == true
              && protectionSyncedJPG?.rating == 4 && protectionSyncedJPG?.isCameraProtected == true
              && protectionSyncedJPG?.colorLabel == ColorLabel.none,
              "CardImportEngine explicit syncProtection propagates the RAW lock to its paired JPG")

        // Colour label and protection switches are independent. PAIR0001.ARW carries a 3★ rating
        // and a camera lock; PAIR0001.JPG carries only a green label.
        let labelPairDir = cardSandbox.appendingPathComponent("LabelPair", isDirectory: true)
        try FileManager.default.createDirectory(at: labelPairDir, withIntermediateDirectories: true)
        var labelPairARW = labelPairDir.appendingPathComponent("PAIR0001.ARW")
        let labelPairJPG = labelPairDir.appendingPathComponent("PAIR0001.JPG")
        try buildMinimalTIFF(littleEndian: true, entries: [
            (tag: 0x4746, type: 3, count: 1, valueOrOffset: 3, extraData: nil)
        ]).write(to: labelPairARW)
        var labelLockRV = URLResourceValues(); labelLockRV.isUserImmutable = true
        try labelPairARW.setResourceValues(labelLockRV)
        immutableURLs.append(labelPairARW)
        let labelXMP = Data("http://ns.adobe.com/xap/1.0/\0<x:xmpmeta><rdf:RDF><rdf:Description xmp:Rating=\"0\" xmp:Label=\"Green\"/></rdf:RDF></x:xmpmeta>".utf8)
        try buildJPEGWithAPP1(labelXMP).write(to: labelPairJPG)
        let labelDefault = CardImportEngine.scan(rootURL: labelPairDir, syncPairedRatings: true)
        let labelDefaultARW = labelDefault.first { $0.fileName == "PAIR0001.ARW" }
        let labelDefaultJPG = labelDefault.first { $0.fileName == "PAIR0001.JPG" }
        check(labelDefault.count == 2
              && labelDefaultARW?.rating == 3 && labelDefaultJPG?.rating == 3
              && labelDefaultARW?.colorLabel == ColorLabel.none && labelDefaultJPG?.colorLabel == .green
              && labelDefaultARW?.isCameraProtected == true && labelDefaultJPG?.isCameraProtected == false,
              "default pairing keeps the colour label only on the file that carries it and does not diffuse protection")
        let colorSynced = CardImportEngine.scan(rootURL: labelPairDir, syncPairedRatings: true, syncColorLabels: true)
        let colorSyncedARW = colorSynced.first { $0.fileName == "PAIR0001.ARW" }
        let colorSyncedJPG = colorSynced.first { $0.fileName == "PAIR0001.JPG" }
        check(colorSynced.count == 2
              && colorSyncedARW?.colorLabel == .green && colorSyncedJPG?.colorLabel == .green
              && colorSyncedARW?.isCameraProtected == true && colorSyncedJPG?.isCameraProtected == false,
              "explicit syncColorLabels propagates only the colour label and leaves protection per file")
        let protectionOnly = CardImportEngine.scan(rootURL: labelPairDir, syncPairedRatings: true, syncProtection: true)
        let protectionOnlyARW = protectionOnly.first { $0.fileName == "PAIR0001.ARW" }
        let protectionOnlyJPG = protectionOnly.first { $0.fileName == "PAIR0001.JPG" }
        check(protectionOnly.count == 2
              && protectionOnlyARW?.isCameraProtected == true && protectionOnlyJPG?.isCameraProtected == true
              && protectionOnlyARW?.colorLabel == ColorLabel.none && protectionOnlyJPG?.colorLabel == .green,
              "explicit syncProtection propagates only protection and leaves the colour label per file")
        let bothSynced = CardImportEngine.scan(rootURL: labelPairDir, syncPairedRatings: true, syncColorLabels: true, syncProtection: true)
        let bothSyncedARW = bothSynced.first { $0.fileName == "PAIR0001.ARW" }
        let bothSyncedJPG = bothSynced.first { $0.fileName == "PAIR0001.JPG" }
        check(bothSynced.count == 2
              && bothSyncedARW?.colorLabel == .green && bothSyncedJPG?.colorLabel == .green
              && bothSyncedARW?.isCameraProtected == true && bothSyncedJPG?.isCameraProtected == true
              && bothSyncedARW?.rating == 3 && bothSyncedJPG?.rating == 3,
              "explicit syncProtection and syncColorLabels combine without changing rating semantics")

        let importDest = cardSandbox.appendingPathComponent("MacImportDest", isDirectory: true)
        let importOpts = CardImportOptions(
            destinationRoot: importDest,
            subfolderPolicy: .byCaptureDate,
            skipExistingDuplicates: true,
            unlockProtectedCopies: true,
            writePhosSidecarForRatings: true,
            markProtectedAsPicked: true,
            syncPairedRawJpgRatings: true,
            openFolderAfterImport: false,
            ejectCardAfterImport: false
        )
        let starredPair = scanned.filter { $0.fileName.hasPrefix("DSC0001.") }
        let imp1 = try CardImportEngine.execute(candidates: starredPair, options: importOpts)
        let imp2 = try CardImportEngine.execute(candidates: starredPair, options: importOpts)
        let importedARW = imp1.importedURLs.first { $0.lastPathComponent == "DSC0001.ARW" }
        let importedLocked = (try? importedARW?.resourceValues(forKeys: [.isUserImmutableKey]).isUserImmutable) ?? true
        let importedSidecar = importedARW.flatMap { SidecarStore.load(for: $0) }
        let originalCardSidecarExists = FileManager.default.fileExists(atPath: SidecarStore.url(for: sonyARW).path)
        let originalCardStillLocked = (try? sonyARW.resourceValues(forKeys: [.isUserImmutableKey]).isUserImmutable) ?? false
        check(imp1.importedURLs.count == 2 && imp1.failed.isEmpty
              && imp2.skippedDuplicates == 2 && imp2.importedURLs.isEmpty
              && !importedLocked && importedSidecar?.rating == 4 && importedSidecar?.picked == true
              && !originalCardSidecarExists && originalCardStillLocked,
              "CardImportEngine imports starred files, unlocks Mac copies, writes Phos sidecars, skips duplicates, and leaves card untouched")

        let cardState = AppState()
        cardState.includeSubfolders = true
        let writesBeforeCardOpen = cardState.workMetrics.snapshot["sidecarWrite"] ?? 0
        cardState.openFolder(cardDCIM)
        try await wait { !cardState.folderLoading && cardState.items.count == 6 }
        let writesAfterCardOpen = cardState.workMetrics.snapshot["sidecarWrite"] ?? 0
        let arwItem = cardState.items.first { $0.url.lastPathComponent == "DSC0001.ARW" }
        let jpgPairedItem = cardState.items.first { $0.url.lastPathComponent == "DSC0001.JPG" }
        cardState.filterProtectedOnly = true
        let protectedVisibleNames = Set(cardState.visiblePhotoIndices.map { cardState.items[$0].url.lastPathComponent })
        let protectedVisibleCount = cardState.visiblePhotoIndices.count
        cardState.filterProtectedOnly = false
        // §2/I10: the folder-scan entry keeps per-file protection; the RAW's camera lock must not
        // spread to the paired JPG. The old `protectedVisibleCount == 2` was the premature
        // diffusion itself, so the real semantics after the fix is: only DSC0001.ARW is protected.
        // Star display still fills the empty paired value (JPG 4★), which is not a protection flag.
        check(arwItem?.rating == 4 && arwItem?.cameraProtected == true
              && jpgPairedItem?.rating == 4 && jpgPairedItem?.cameraProtected == false
              && protectedVisibleCount == 1 && protectedVisibleNames == ["DSC0001.ARW"]
              && writesAfterCardOpen == writesBeforeCardOpen
              && !FileManager.default.fileExists(atPath: SidecarStore.url(for: sonyARW).path),
              "AppState folder scan keeps the camera lock per file: only the protected ARW passes the protection filter with zero card sidecar writes")

        // §2: folder scan must not diffuse a paired colour label or protection either. PAIR0001.ARW
        // is 3★ + locked, PAIR0001.JPG is 0★ + green label. By default the JPG keeps its label only,
        // the ARW keeps its lock only, and only the locked ARW passes the protection filter.
        let labelState = AppState()
        labelState.includeSubfolders = true
        let labelWritesBefore = labelState.workMetrics.snapshot["sidecarWrite"] ?? 0
        labelState.openFolder(labelPairDir)
        try await wait { !labelState.folderLoading && labelState.items.count == 2 }
        let labelStateARW = labelState.items.first { $0.url.lastPathComponent == "PAIR0001.ARW" }
        let labelStateJPG = labelState.items.first { $0.url.lastPathComponent == "PAIR0001.JPG" }
        labelState.filterProtectedOnly = true
        let labelProtectedNames = Set(labelState.visiblePhotoIndices.map { labelState.items[$0].url.lastPathComponent })
        labelState.filterProtectedOnly = false
        check(labelStateARW?.rating == 3 && labelStateJPG?.rating == 3
              && labelStateARW?.colorLabel == ColorLabel.none && labelStateJPG?.colorLabel == .green
              && labelStateARW?.cameraProtected == true && labelStateJPG?.cameraProtected == false
              && labelStateJPG?.picked == false && labelProtectedNames == ["PAIR0001.ARW"]
              && labelState.workMetrics.snapshot["sidecarWrite"] == labelWritesBefore,
              "AppState folder scan does not diffuse paired colour labels or protection; only the locked RAW is filtered")

        // 5) 结构化 ISOBMFF（Sony HIF 布局与 iinf 假 Exif\0\0 陷阱）、TIFF 快速 EXIF 提取、旁档索引与流式并发扫描验证
        let fastSandbox = FileManager.default.temporaryDirectory.appendingPathComponent("phos-fast-scan-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: fastSandbox, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fastSandbox) }

        func box4CC(_ type: String, payload: Data) -> Data {
            var d = Data()
            let total = UInt32(8 + payload.count)
            d.append(UInt8((total >> 24) & 0xFF)); d.append(UInt8((total >> 16) & 0xFF))
            d.append(UInt8((total >> 8) & 0xFF)); d.append(UInt8(total & 0xFF))
            d.append(Data(type.utf8))
            d.append(payload)
            return d
        }
        func fullBox(_ type: String, version: UInt8, flags: UInt32 = 0, body: Data) -> Data {
            var p = Data([version, UInt8((flags >> 16) & 0xFF), UInt8((flags >> 8) & 0xFF), UInt8(flags & 0xFF)])
            p.append(body)
            return box4CC(type, payload: p)
        }
        func u16BE(_ v: UInt16) -> Data { Data([UInt8(v >> 8), UInt8(v & 0xFF)]) }
        func u32BE(_ v: UInt32) -> Data { Data([UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]) }

        // 5a) 构造完整 TIFF + ExifIFD（测试 Model/Lens/Date/Orientation/FNumber/FocalLength/ISO/ExifPixelX/Y）
        func buildFullExifTIFF() -> Data {
            var buf = Data([0x49, 0x49, 0x2A, 0x00, 0x08, 0x00, 0x00, 0x00])
            func app16(_ v: UInt16) { buf.append(UInt8(v & 0xFF)); buf.append(UInt8(v >> 8)) }
            func app32(_ v: UInt32) {
                buf.append(UInt8(v & 0xFF)); buf.append(UInt8((v >> 8) & 0xFF))
                buf.append(UInt8((v >> 16) & 0xFF)); buf.append(UInt8((v >> 24) & 0xFF))
            }
            func writeEntry(tag: UInt16, type: UInt16, count: UInt32, val: UInt32) {
                app16(tag); app16(type); app32(count)
                if type == 3 && count == 1 { app16(UInt16(val & 0xFFFF)); app16(0) } else { app32(val) }
            }

            let ifd0Entries = 4 // Model, Orientation, Rating, ExifIFD
            let ifd0Offset = 8
            let ifd0End = ifd0Offset + 2 + ifd0Entries * 12 + 4
            let modelData = Data("ILCE-7M3\0".utf8) // 9 bytes
            let modelOff = UInt32(ifd0End)
            let exifIFDOff = modelOff + UInt32(modelData.count)

            let exifEntries = 7 // FNumber, ISO, DateTimeOriginal, FocalLength, ExifPixelX, ExifPixelY, LensModel
            let exifEnd = Int(exifIFDOff) + 2 + exifEntries * 12 + 4
            let fnumOff = UInt32(exifEnd)
            let fnumData = Data([14, 0, 0, 0, 10, 0, 0, 0]) // 14/10 = 1.4
            let dtData = Data("2026:11:05 14:22:08\0".utf8)
            let dtOff = fnumOff + UInt32(fnumData.count)
            let flData = Data([35, 0, 0, 0, 1, 0, 0, 0]) // 35/1 = 35
            let flOff = dtOff + UInt32(dtData.count)
            let lensData = Data("FE 35mm F1.4 GM\0".utf8)
            let lensOff = flOff + UInt32(flData.count)

            // Write IFD0
            app16(UInt16(ifd0Entries))
            writeEntry(tag: 0x0110, type: 2, count: UInt32(modelData.count), val: modelOff)
            writeEntry(tag: 0x0112, type: 3, count: 1, val: 6)
            writeEntry(tag: 0x4746, type: 3, count: 1, val: 3)
            writeEntry(tag: 0x8769, type: 4, count: 1, val: exifIFDOff)
            app32(0)
            buf.append(modelData)

            // Write ExifIFD
            app16(UInt16(exifEntries))
            writeEntry(tag: 0x829D, type: 5, count: 1, val: fnumOff)
            writeEntry(tag: 0x8827, type: 3, count: 1, val: 800)
            writeEntry(tag: 0x9003, type: 2, count: UInt32(dtData.count), val: dtOff)
            writeEntry(tag: 0x920A, type: 5, count: 1, val: flOff)
            writeEntry(tag: 0xA002, type: 4, count: 1, val: 7008)
            writeEntry(tag: 0xA003, type: 4, count: 1, val: 4672)
            writeEntry(tag: 0xA434, type: 2, count: UInt32(lensData.count), val: lensOff)
            app32(0)
            buf.append(fnumData)
            buf.append(dtData)
            buf.append(flData)
            buf.append(lensData)
            return buf
        }

        let fullARWURL = fastSandbox.appendingPathComponent("TEST0001.ARW")
        try buildFullExifTIFF().write(to: fullARWURL)
        let fullARWMeta = CameraRatingReader.readFastMetadata(url: fullARWURL, needDimensions: true)
        check(fullARWMeta.binaryFormatSupported
              && fullARWMeta.cameraModel == "ILCE-7M3"
              && fullARWMeta.lensModel == "FE 35mm F1.4 GM"
              && fullARWMeta.dateTimeOriginal == "2026:11:05 14:22:08"
              && fullARWMeta.orientation == 6
              && fullARWMeta.pixelWidth == 7008 && fullARWMeta.pixelHeight == 4672
              && fullARWMeta.orientedPixelSize == CGSize(width: 4672, height: 7008)
              && abs((fullARWMeta.aperture ?? 0) - 1.4) < 0.01
              && abs((fullARWMeta.focalLength ?? 0) - 35.0) < 0.01
              && fullARWMeta.iso == 800
              && fullARWMeta.embedded.rating == 3,
              "CameraRatingReader.readFastMetadata parses full TIFF/ExifIFD tags and orientedPixelSize without ImageIO")

        // 5b) 结构化 Sony HIF（含 iinf 中的假 Exif\0\0 陷阱、iprp 的 irot=1 / ispe=6192x4128、iloc 指向 mdat）
        let ftypBox = box4CC("ftyp", payload: Data("heic\0\0\0\0heic".utf8))
        let hdlrBox = fullBox("hdlr", version: 0, body: Data(repeating: 0, count: 4) + Data("pict".utf8) + Data(repeating: 0, count: 13))
        let pitmBox = fullBox("pitm", version: 0, body: u16BE(1))
        let infe1 = fullBox("infe", version: 2, body: u16BE(1) + u16BE(0) + Data("grid".utf8) + Data([0]))
        // 在 Exif item name 中故意放入一个干扰字符串 "Exif\0\0II*\0"，验证解析器不被伪信号欺骗
        let infe2 = fullBox("infe", version: 2, body: u16BE(2) + u16BE(0) + Data("Exif".utf8) + Data("Exif\0\0II*\0".utf8))
        let infe3 = fullBox("infe", version: 2, body: u16BE(3) + u16BE(0) + Data("mime".utf8) + Data("\0application/rdf+xml\0".utf8))
        let iinfBox = fullBox("iinf", version: 0, body: u16BE(3) + infe1 + infe2 + infe3)

        let irotProp = box4CC("irot", payload: Data([1])) // angle=1 (90 CCW -> EXIF 8)
        let ispeProp = fullBox("ispe", version: 0, body: u32BE(6192) + u32BE(4128))
        let ipcoBox = box4CC("ipco", payload: irotProp + ispeProp)
        let ipmaBody = u32BE(1) + u16BE(1) + Data([2, 0x81, 0x82]) // item 1 -> prop 1, prop 2
        let ipmaBox = fullBox("ipma", version: 0, body: ipmaBody)
        let iprpBox = box4CC("iprp", payload: ipcoBox + ipmaBox)

        let hifExifPayload = u32BE(6) + Data([0x45, 0x78, 0x69, 0x66, 0x00, 0x00]) + buildMinimalTIFF(
            littleEndian: true,
            entries: [
                (tag: 0x4746, type: 3, count: 1, valueOrOffset: 5, extraData: nil),
                (tag: 0x0110, type: 2, count: 10, valueOrOffset: 0, extraData: Data("ILCE-6700\0".utf8)),
                (tag: 0x9003, type: 2, count: 20, valueOrOffset: 0, extraData: Data("2026:10:10 06:46:09\0".utf8))
            ]
        )
        let hifXmpPayload = Data("<x:xmpmeta><rdf:RDF><rdf:Description xmp:Label=\"Blue\"/></rdf:RDF></x:xmpmeta>".utf8)

        // 先计算 iloc placeholder 长度来确定 mdat 载荷的精确文件偏移
        func buildIlocBox(exifOff: UInt32, xmpOff: UInt32) -> Data {
            var b = Data([0x44, 0x00]) // offsetSize=4, lengthSize=4, baseOffsetSize=0, indexSize=0
            b.append(u16BE(2)) // itemCount = 2
            // item 2: Exif
            b.append(u16BE(2)); b.append(u16BE(0)); b.append(u16BE(0)); b.append(u16BE(1))
            b.append(u32BE(exifOff)); b.append(u32BE(UInt32(hifExifPayload.count)))
            // item 3: XMP
            b.append(u16BE(3)); b.append(u16BE(0)); b.append(u16BE(0)); b.append(u16BE(1))
            b.append(u32BE(xmpOff)); b.append(u32BE(UInt32(hifXmpPayload.count)))
            return fullBox("iloc", version: 1, body: b)
        }
        let dummyIloc = buildIlocBox(exifOff: 0, xmpOff: 0)
        let metaPreBytes = ftypBox.count + fullBox("meta", version: 0, body: hdlrBox + pitmBox + iinfBox + iprpBox + dummyIloc).count
        let mdatHeaderLen = 8
        let exifAbsOffset = UInt32(metaPreBytes + mdatHeaderLen)
        let xmpAbsOffset = exifAbsOffset + UInt32(hifExifPayload.count)
        let realMetaBox = fullBox("meta", version: 0, body: hdlrBox + pitmBox + iinfBox + iprpBox + buildIlocBox(exifOff: exifAbsOffset, xmpOff: xmpAbsOffset))
        let mdatBox = box4CC("mdat", payload: hifExifPayload + hifXmpPayload)

        let structuredHIFURL = fastSandbox.appendingPathComponent("TEST0002.HIF")
        try (ftypBox + realMetaBox + mdatBox).write(to: structuredHIFURL)
        let structuredHIFMeta = CameraRatingReader.readFastMetadata(url: structuredHIFURL, needDimensions: true)
        check(structuredHIFMeta.binaryFormatSupported
              && structuredHIFMeta.cameraModel == "ILCE-6700"
              && structuredHIFMeta.dateTimeOriginal == "2026:10:10 06:46:09"
              && structuredHIFMeta.pixelWidth == 6192 && structuredHIFMeta.pixelHeight == 4128
              && structuredHIFMeta.orientation == 8
              && structuredHIFMeta.orientedPixelSize == CGSize(width: 4128, height: 6192)
              && structuredHIFMeta.embedded.rating == 5
              && structuredHIFMeta.embedded.colorLabel == .blue,
              "Structured ISOBMFF HIF parser reads iloc Exif/XMP, iprp ispe/irot and ignores iinf false Exif markers")

        // 5c) CardDirectoryScanner 旁档索引 + CardImportEngine.scanStreaming 阶段回调与取消验证
        let streamDir = fastSandbox.appendingPathComponent("stream-card", isDirectory: true)
        try FileManager.default.createDirectory(at: streamDir, withIntermediateDirectories: true)
        let arwDataSample = try Data(contentsOf: fullARWURL)
        for idx in 1...12 {
            let name = String(format: "SHOT_%02d.ARW", idx)
            try arwDataSample.write(to: streamDir.appendingPathComponent(name))
        }
        // SHOT_01 使用新版 .rawforge.json，SHOT_02 使用旧版 stem.rawforge.json，SHOT_03 使用 .xmp
        try SidecarStore.write(Sidecar(params: EditParams(), rating: 5, picked: true, colorLabel: .red),
                               for: streamDir.appendingPathComponent("SHOT_01.ARW"))
        let legacyStemURL = streamDir.appendingPathComponent("SHOT_02.rawforge.json")
        try JSONEncoder().encode(Sidecar(params: EditParams(), rating: 4, picked: false, colorLabel: .yellow)).write(to: legacyStemURL)
        try XMPSidecar.write(Sidecar(params: EditParams(), rating: 2, picked: false, colorLabel: .purple),
                             for: streamDir.appendingPathComponent("SHOT_03.ARW"))

        let dirScan = CardDirectoryScanner.scan(rootURL: streamDir, recursive: true)
        let s1 = dirScan.flatMap { CardDirectoryScanner.loadSidecarIfIndexed(for: streamDir.appendingPathComponent("SHOT_01.ARW"), sidecarMap: $0.sidecarMap, cameraModel: "ILCE-7M3") }
        let s2 = dirScan.flatMap { CardDirectoryScanner.loadSidecarIfIndexed(for: streamDir.appendingPathComponent("SHOT_02.ARW"), sidecarMap: $0.sidecarMap, cameraModel: "ILCE-7M3") }
        let s3 = dirScan.flatMap { CardDirectoryScanner.loadSidecarIfIndexed(for: streamDir.appendingPathComponent("SHOT_03.ARW"), sidecarMap: $0.sidecarMap, cameraModel: "ILCE-7M3") }
        check(dirScan?.photos.count == 12 && dirScan?.sidecarMap.count == 3
              && s1?.rating == 5 && s1?.colorLabel == .red
              && s2?.rating == 4 && s2?.colorLabel == .yellow
              && s3?.rating == 2 && s3?.colorLabel == .purple,
              "CardDirectoryScanner indexes modern/legacy rawforge.json and XMP sidecars with zero per-file stats")

        let syncScanRes = CardImportEngine.scan(rootURL: streamDir, syncPairedRatings: true)
        final class ProgressBox: @unchecked Sendable {
            private let lock = NSLock()
            var phases: [(completed: Int, total: Int, finished: Bool)] = []
            func append(_ p: CardScanProgress) {
                lock.lock(); phases.append((p.completed, p.total, p.isFinished)); lock.unlock()
            }
        }
        let pbox = ProgressBox()
        let streamScanRes = await CardImportEngine.scanStreaming(rootURL: streamDir, syncPairedRatings: true, concurrency: 4) { progress in
            pbox.append(progress)
        }
        check(streamScanRes.count == 12
              && streamScanRes.map(\.rating) == syncScanRes.map(\.rating)
              && streamScanRes.map(\.colorLabel) == syncScanRes.map(\.colorLabel)
              && pbox.phases.first?.completed == 0 && pbox.phases.first?.finished == false
              && pbox.phases.last?.completed == 12 && pbox.phases.last?.finished == true,
              "CardImportEngine.scanStreaming emits immediate stage-1 list and matches synchronous scan results")

        let cancelTask = Task {
            await CardImportEngine.scanStreaming(rootURL: streamDir, syncPairedRatings: false, concurrency: 4) { _ in }
        }
        cancelTask.cancel()
        let cancelledOut = await cancelTask.value
        check(cancelledOut.count <= 12, "CardImportEngine.scanStreaming safely exits on task cancellation")

        // 5d) CardDirectoryScanner.scanDateIndex 多日期虚拟文件夹、跨午夜配对、单日流式扫描与 AppState 按日期开卡切换验证
        let multiDayVol = fastSandbox.appendingPathComponent("MULTI_DAY_CARD", isDirectory: true)
        let multiDayDCIM = multiDayVol.appendingPathComponent("DCIM", isDirectory: true)
        let multiDaySub = multiDayDCIM.appendingPathComponent("100MSDCF", isDirectory: true)
        try FileManager.default.createDirectory(at: multiDaySub, withIntermediateDirectories: true)

        var multiImmutableURLs: [URL] = []
        defer {
            for var u in multiImmutableURLs {
                var rv = URLResourceValues(); rv.isUserImmutable = false
                try? u.setResourceValues(rv)
            }
        }

        var localCal = Calendar(identifier: .gregorian)
        localCal.timeZone = TimeZone.current
        func makeLocalDate(_ y: Int, _ m: Int, _ d: Int, _ hh: Int, _ mm: Int, _ ss: Int) -> Date {
            localCal.date(from: DateComponents(year: y, month: m, day: d, hour: hh, minute: mm, second: ss))!
        }

        let arwStar5TIFF = buildMinimalTIFF(littleEndian: true, entries: [
            (tag: 0x4746, type: 3, count: 1, valueOrOffset: 5, extraData: nil)
        ])
        let jpgPlainData = buildJPEGWithAPP1(Data([0x45, 0x78, 0x69, 0x66, 0x00, 0x00]) + buildMinimalTIFF(littleEndian: true, entries: []))

        let d09A = multiDaySub.appendingPathComponent("DAY09_A.ARW")
        let d09B = multiDaySub.appendingPathComponent("DAY09_B.JPG")
        let midnightARW = multiDaySub.appendingPathComponent("MIDNIGHT.ARW")
        let midnightJPG = multiDaySub.appendingPathComponent("MIDNIGHT.JPG")
        let d06C = multiDaySub.appendingPathComponent("DAY06_C.ARW")
        let d01A = multiDaySub.appendingPathComponent("DAY01_A.ARW")

        try arwStar5TIFF.write(to: d09A)
        try jpgPlainData.write(to: d09B)
        try arwDataSample.write(to: midnightARW)
        try jpgPlainData.write(to: midnightJPG)
        try arwDataSample.write(to: d06C)
        try arwDataSample.write(to: d01A)

        let datePairs: [(URL, Date)] = [
            (d09A, makeLocalDate(2026, 12, 9, 10, 0, 0)),
            (d09B, makeLocalDate(2026, 12, 9, 10, 5, 0)),
            (midnightARW, makeLocalDate(2026, 12, 6, 23, 59, 59)),
            (midnightJPG, makeLocalDate(2026, 12, 7, 0, 0, 1)),
            (d06C, makeLocalDate(2026, 12, 6, 15, 0, 0)),
            (d01A, makeLocalDate(2026, 12, 1, 9, 30, 0))
        ]
        for (u, dt) in datePairs {
            try FileManager.default.setAttributes([.creationDate: dt, .modificationDate: dt], ofItemAtPath: u.path)
        }
        var d09ALock = URLResourceValues(); d09ALock.isUserImmutable = true
        var d09AMutable = d09A
        try d09AMutable.setResourceValues(d09ALock)
        multiImmutableURLs.append(d09A)

        let multiDateIdx = CardDirectoryScanner.scanDateIndex(rootURL: multiDayDCIM, recursive: true)
        check(multiDateIdx != nil
              && multiDateIdx?.dateFolders.map(\.day) == ["2026-12-09", "2026-12-06", "2026-12-01"]
              && multiDateIdx?.dateFolders[0].photoCount == 2
              && multiDateIdx?.dateFolders[0].protectedCount == 1
              && multiDateIdx?.dateFolders[1].photoCount == 3
              && multiDateIdx?.dateFolders[2].photoCount == 1
              && multiDateIdx?.totalPhotoCount == 6,
              "CardDirectoryScanner.scanDateIndex groups card by descending date and keeps midnight RAW+JPG pairs together")

        if let multiDateIdx {
            let day09Scanned = await CardImportEngine.scanEntriesStreaming(
                entries: multiDateIdx.dateFolders[0].files,
                sidecarMap: multiDateIdx.sidecarMap,
                volumeReadOnly: multiDateIdx.volumeReadOnly,
                syncPairedRatings: true,
                concurrency: 4
            ) { _ in }
            let day09ARW = day09Scanned.first { $0.fileName == "DAY09_A.ARW" }
            check(day09Scanned.count == 2 && day09ARW?.rating == 5 && day09ARW?.isCameraProtected == true,
                  "CardImportEngine.scanEntriesStreaming scans only selected date folder entries")

            let multiCardVol = CameraCardVolume(
                volumeURL: multiDayVol,
                scanRootURL: multiDayDCIM,
                name: "MULTI_DAY_CARD",
                brandHint: "Sony",
                isRemovable: true,
                isReadOnly: false,
                totalBytes: 1_000_000,
                availableBytes: 500_000,
                hasDCIM: true
            )
            let dateState = AppState()
            dateState.openCameraCardDate(multiCardVol, day: "2026-12-09")
            try await wait { !dateState.folderLoading && dateState.items.count == 2 }
            let day09NamesOK = dateState.items.allSatisfy { $0.url.lastPathComponent.hasPrefix("DAY09_") }

            dateState.cardDateIndices[multiCardVol.id] = multiDateIdx
            dateState.openCameraCardDate(multiCardVol, day: "2026-12-01")
            try await wait { !dateState.folderLoading && dateState.items.count == 1 }
            let day01OK = dateState.activeCardDateDay == "2026-12-01"
                && dateState.items.first?.url.lastPathComponent == "DAY01_A.ARW"

            dateState.openCameraCard(multiCardVol, preferLatestDate: true)
            try await wait { !dateState.folderLoading && dateState.items.count == 2 }
            let preferLatestOK = dateState.activeCardDateDay == "2026-12-09"

            dateState.openCameraCard(multiCardVol, preferLatestDate: false)
            try await wait { !dateState.folderLoading && dateState.items.count == 6 }
            let allCardOK = dateState.activeCardDateDay == nil && dateState.items.count == 6

            check(day09NamesOK && day01OK && preferLatestOK && allCardOK,
                  "AppState.openCameraCardDate scans only selected date folder and switches cleanly between dates and full card")
        } else {
            check(false, "AppState.openCameraCardDate test requires non-nil CardDateIndex")
        }

        // 方案 A 横竖停靠切换（左下角虚化收圆 → 液态展开）双向数学与越界验证
        let sampleSize = CGSize(width: 1440, height: 900)
        let leftLayout = WorkspaceLayout.resolve(size: sampleSize, topInset: 0, browserVisible: true, inspectorVisible: true, mode: .edit, dock: .left, browserWidth: 212, inspectorWidth: 264).browser
        let bottomLayout = WorkspaceLayout.resolve(size: sampleSize, topInset: 0, browserVisible: true, inspectorVisible: true, mode: .edit, dock: .bottom, browserWidth: 212, inspectorWidth: 264).browser
        func rectsClose(_ a: CGRect, _ b: CGRect) -> Bool {
            abs(a.minX - b.minX) < 0.01 && abs(a.minY - b.minY) < 0.01
                && abs(a.width - b.width) < 0.01 && abs(a.height - b.height) < 0.01
        }
        let expectedOrbRect = CGRect(x: leftLayout.minX, y: leftLayout.maxY - 72, width: 72, height: 72)

        let b2lStart = DockTransitionMath.sample(progress: 0, from: bottomLayout, to: leftLayout)
        let b2lBlurMid = DockTransitionMath.sample(progress: 0.16, from: bottomLayout, to: leftLayout)
        let b2lOrb = DockTransitionMath.sample(progress: DockTransitionMath.collapseEnd, from: bottomLayout, to: leftLayout)
        let b2lPulse = DockTransitionMath.sample(progress: 0.48, from: bottomLayout, to: leftLayout)
        let b2lFinish = DockTransitionMath.sample(progress: 1, from: bottomLayout, to: leftLayout)
        let b2lStaysInLBounds = [CGFloat(0.1), 0.25, 0.44, 0.48, 0.65, 0.85].allSatisfy { p in
            let frame = DockTransitionMath.sample(progress: p, from: bottomLayout, to: leftLayout).frame
            if p <= DockTransitionMath.collapseEnd {
                return bottomLayout.insetBy(dx: -0.05, dy: -0.05).contains(frame)
            } else if p < DockTransitionMath.holdEnd {
                return expectedOrbRect.insetBy(dx: -0.05, dy: -0.05).contains(frame)
            } else {
                return leftLayout.insetBy(dx: -0.05, dy: -0.05).contains(frame)
            }
        }
        check(DockTransitionMath.duration == 0.34
              && rectsClose(b2lStart.frame, bottomLayout)
              && abs(b2lStart.cornerRadius - 13) < 0.01
              && b2lStart.sharpSnapshotAlpha == 1 && b2lStart.blurredSnapshotAlpha == 0
              && b2lStart.morphAlpha == 1 && b2lStart.realSlotAlpha == 0
              && b2lBlurMid.blurredSnapshotAlpha > 0.5 && b2lBlurMid.sharpSnapshotAlpha < 0.5
              && rectsClose(b2lOrb.frame, expectedOrbRect)
              && abs(b2lOrb.cornerRadius - 36) < 0.01
              && b2lOrb.sharpSnapshotAlpha == 0 && b2lOrb.blurredSnapshotAlpha == 0
              && abs(b2lPulse.frame.width - b2lPulse.frame.height) < 0.01
              && b2lPulse.frame.width < 72
              && abs(b2lPulse.cornerRadius - b2lPulse.frame.width * 0.5) < 0.01
              && abs(b2lPulse.hubIconAlpha - 0.80) < 0.01
              && rectsClose(b2lFinish.frame, leftLayout)
              && abs(b2lFinish.cornerRadius - 13) < 0.01
              && b2lFinish.realSlotAlpha == 1 && b2lFinish.morphAlpha == 0
              && b2lStaysInLBounds,
              "DockTransitionMath bottom-to-left blurs into bottom-left 72pt orb, pulses, expands flush to left dock without crossing canvas")

        let l2bStart = DockTransitionMath.sample(progress: 0, from: leftLayout, to: bottomLayout)
        let l2bBlurMid = DockTransitionMath.sample(progress: 0.16, from: leftLayout, to: bottomLayout)
        let l2bOrb = DockTransitionMath.sample(progress: DockTransitionMath.collapseEnd, from: leftLayout, to: bottomLayout)
        let l2bPulse = DockTransitionMath.sample(progress: 0.48, from: leftLayout, to: bottomLayout)
        let l2bFinish = DockTransitionMath.sample(progress: 1, from: leftLayout, to: bottomLayout)
        let l2bStaysInLBounds = [CGFloat(0.1), 0.25, 0.44, 0.48, 0.65, 0.85].allSatisfy { p in
            let frame = DockTransitionMath.sample(progress: p, from: leftLayout, to: bottomLayout).frame
            if p <= DockTransitionMath.collapseEnd {
                return leftLayout.insetBy(dx: -0.05, dy: -0.05).contains(frame)
            } else if p < DockTransitionMath.holdEnd {
                return expectedOrbRect.insetBy(dx: -0.05, dy: -0.05).contains(frame)
            } else {
                return bottomLayout.insetBy(dx: -0.05, dy: -0.05).contains(frame)
            }
        }
        check(rectsClose(l2bStart.frame, leftLayout)
              && abs(l2bStart.cornerRadius - 13) < 0.01
              && l2bStart.sharpSnapshotAlpha == 1 && l2bStart.blurredSnapshotAlpha == 0
              && l2bBlurMid.blurredSnapshotAlpha > 0.5 && l2bBlurMid.sharpSnapshotAlpha < 0.5
              && rectsClose(l2bOrb.frame, expectedOrbRect)
              && abs(l2bOrb.cornerRadius - 36) < 0.01
              && l2bOrb.sharpSnapshotAlpha == 0 && l2bOrb.blurredSnapshotAlpha == 0
              && abs(l2bPulse.frame.width - l2bPulse.frame.height) < 0.01
              && l2bPulse.frame.width < 72
              && abs(l2bPulse.cornerRadius - l2bPulse.frame.width * 0.5) < 0.01
              && abs(l2bPulse.hubIconAlpha - 0.80) < 0.01
              && rectsClose(l2bFinish.frame, bottomLayout)
              && abs(l2bFinish.cornerRadius - 13) < 0.01
              && l2bFinish.realSlotAlpha == 1 && l2bFinish.morphAlpha == 0
              && l2bStaysInLBounds,
              "DockTransitionMath left-to-bottom blurs into bottom-left 72pt orb, pulses, expands flush to bottom dock without crossing canvas")

        // Bridge 工作流闭环验证：精确多选星级、焦段分组与具体焦距筛选、按星级/焦段整理分目录、预设快捷导出与极速内嵌 JPEG 提取
        let wfRoot = FileManager.default.temporaryDirectory.appendingPathComponent("phos-bridge-wf-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: wfRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: wfRoot) }

        func makeNoiseJPEGData(width: Int, height: Int) -> Data? {
            let bpr = width * 4
            var bytes = [UInt8](repeating: 0, count: bpr * height)
            var seed: UInt32 = 0x1357_9BDF
            for y in 0..<height {
                for x in 0..<width {
                    seed = seed &* 1664525 &+ 1013904223
                    let off = y * bpr + x * 4
                    bytes[off] = UInt8((seed >> 24) & 0xFF)
                    bytes[off + 1] = UInt8(((x * 7 + y * 11) ^ Int(seed >> 16)) & 0xFF)
                    bytes[off + 2] = UInt8(((y * 13) ^ Int(seed >> 8)) & 0xFF)
                    bytes[off + 3] = 255
                }
            }
            let cs = CGColorSpaceCreateDeviceRGB()
            let cg = bytes.withUnsafeMutableBytes { ptr -> CGImage? in
                guard let ctx = CGContext(data: ptr.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: bpr, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
                return ctx.makeImage()
            }
            guard let cg else { return nil }
            let out = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { return nil }
            return out as Data
        }

        let shot1URL = wfRoot.appendingPathComponent("shot1.jpg")
        let shot2URL = wfRoot.appendingPathComponent("shot2.jpg")
        let shot3URL = wfRoot.appendingPathComponent("shot3.jpg")
        let shot4URL = wfRoot.appendingPathComponent("shot4.jpg")
        let org1URL = wfRoot.appendingPathComponent("org1.jpg")
        let org2URL = wfRoot.appendingPathComponent("org2.jpg")
        let sampleJPEG = makeNoiseJPEGData(width: 480, height: 320)!
        try sampleJPEG.write(to: shot1URL)
        try sampleJPEG.write(to: shot2URL)
        try sampleJPEG.write(to: shot3URL)
        try sampleJPEG.write(to: shot4URL)
        try sampleJPEG.write(to: org1URL)
        try sampleJPEG.write(to: org2URL)
        try Data("{\"rating\":1}".utf8).write(to: SidecarStore.url(for: org1URL))

        let filterItems = [
            PhotoItem(url: shot1URL, rating: 1, lensModel: "FE 24-70mm F2.8 GM II", focalLength: 24),
            PhotoItem(url: shot2URL, rating: 3, lensModel: "FE 50mm F1.2 GM", focalLength: 50),
            PhotoItem(url: shot3URL, rating: 3, lensModel: "FE 70-200mm F2.8 GM II", focalLength: 135),
            PhotoItem(url: shot4URL, rating: 0, lensModel: "FE 70-200mm F2.8 GM II", focalLength: 200)
        ]
        let wfSummary = PhotoFacetSummary.build(items: filterItems, metrics: [:])
        check(PhotoFocalRange.from(focalLength: 16) == .ultraWide
              && PhotoFocalRange.from(focalLength: 24) == .wide
              && PhotoFocalRange.from(focalLength: 50) == .standard
              && PhotoFocalRange.from(focalLength: 135) == .shortTele
              && PhotoFocalRange.from(focalLength: 200) == .telephoto
              && wfSummary.ratingExactCounts[3] == 2
              && wfSummary.ratingExactCounts[1] == 1
              && wfSummary.ratingExactCounts[0] == 1
              && wfSummary.focalRangeCounts[.wide] == 1
              && wfSummary.focalRangeCounts[.telephoto] == 1
              && wfSummary.focalLengthCounts.map { $0.mm } == [24, 50, 135, 200],
              "PhotoFocalRange and PhotoFacetSummary tally exact ratings and focal ranges/lengths accurately")

        let wfState = AppState()
        wfState.items = filterItems
        wfState.filterExactRatings = [1]
        let exact1OK = wfState.visiblePhotoIndices == [0]
        wfState.filterExactRatings = [1, 3]
        let exact13OK = wfState.visiblePhotoIndices == [0, 1, 2]
        wfState.filterExactRatings.removeAll()
        wfState.filterFocalRanges = [.wide, .telephoto]
        let rangeOK = wfState.visiblePhotoIndices == [0, 3]
        wfState.filterFocalRanges.removeAll()
        wfState.filterFocalLengths = [50, 135]
        let flOK = wfState.visiblePhotoIndices == [1, 2]
        wfState.filterFocalLengths.removeAll()
        wfState.filterLenses = ["FE 24-70mm F2.8 GM II", "FE 70-200mm F2.8 GM II"]
        let lensMultiOK = wfState.visiblePhotoIndices == [0, 2, 3]
        wfState.clearAllPhotoFilters()
        let clearAllOK = wfState.visiblePhotoIndices == [0, 1, 2, 3] && !wfState.hasActivePhotoFilter
        check(exact1OK && exact13OK && rangeOK && flOK && lensMultiOK && clearAllOK,
              "AppState multi-select exact rating, focal range, focal length and lens filters work cleanly")

        // 选片筛选栏顺序、相机序列号读取（TIFF ExifIFD 0xA431 + XMP）与序列号筛选
        func appendLE16(_ buf: inout Data, _ v: UInt16) {
            buf.append(UInt8(v & 0xFF)); buf.append(UInt8((v >> 8) & 0xFF))
        }
        func appendLE32(_ buf: inout Data, _ v: UInt32) {
            buf.append(UInt8(v & 0xFF)); buf.append(UInt8((v >> 8) & 0xFF))
            buf.append(UInt8((v >> 16) & 0xFF)); buf.append(UInt8((v >> 24) & 0xFF))
        }
        var synthSerialTIFF = Data([0x49, 0x49, 0x2A, 0x00, 0x08, 0x00, 0x00, 0x00])
        appendLE16(&synthSerialTIFF, 1) // IFD0: ExifIFD pointer @ 26
        appendLE16(&synthSerialTIFF, 0x8769); appendLE16(&synthSerialTIFF, 4); appendLE32(&synthSerialTIFF, 1); appendLE32(&synthSerialTIFF, 26)
        appendLE32(&synthSerialTIFF, 0)
        let serialPayload = Data("SN-A7M5-00123\0".utf8)
        appendLE16(&synthSerialTIFF, 1) // ExifIFD @ 26: 0xA431 BodySerialNumber @ 44
        appendLE16(&synthSerialTIFF, 0xA431); appendLE16(&synthSerialTIFF, 2); appendLE32(&synthSerialTIFF, UInt32(serialPayload.count)); appendLE32(&synthSerialTIFF, 44)
        appendLE32(&synthSerialTIFF, 0)
        synthSerialTIFF.append(serialPayload)
        let serialDNGURL = wfRoot.appendingPathComponent("serial-test.dng")
        try synthSerialTIFF.write(to: serialDNGURL)
        let parsedSerialMeta = CameraRatingReader.readFastMetadata(url: serialDNGURL)
        let xmpSerial = CameraRatingReader.extractCameraSerialFromXMP(from: Data("<x:xmpmeta><aux:SerialNumber>CR3-998877</aux:SerialNumber></x:xmpmeta>".utf8))
        check(CameraRatingReader.normalizeCameraSerial("00000000").isEmpty
              && CameraRatingReader.normalizeCameraSerial(" N/A ").isEmpty
              && parsedSerialMeta.cameraSerial == "SN-A7M5-00123"
              && xmpSerial == "CR3-998877",
              "CameraRatingReader extracts and normalizes camera body serials from EXIF 0xA431 and XMP")

        let serialItems = [
            PhotoItem(url: shot1URL, cameraModel: "ILCE-7M5", cameraSerial: "SN-A7M5-00123", lensModel: "FE 24-70mm F2.8 GM II"),
            PhotoItem(url: shot2URL, cameraModel: "ILCE-7M5", cameraSerial: "SN-A7M5-00999", lensModel: "FE 50mm F1.2 GM"),
            PhotoItem(url: shot3URL, cameraModel: "Canon EOS R5", cameraSerial: "", lensModel: "RF 50mm F1.2L")
        ]
        let serialSummary = PhotoFacetSummary.build(items: serialItems, metrics: [:])
        wfState.items = serialItems
        wfState.filterCameraSerials = ["SN-A7M5-00123"]
        let serialFilterOK = wfState.hasActivePhotoFilter && wfState.visiblePhotoIndices == [0]
        wfState.clearAllPhotoFilters()
        wfState.searchText = "00999"
        let serialSearchOK = wfState.visiblePhotoIndices == [1]
        wfState.clearAllPhotoFilters()
        let order = BridgeNavigationSidebar.browseFilterSectionOrder
        let ratingIdx = order.firstIndex(of: "rating")
        let colorIdx = order.firstIndex(of: "color")
        let camIdx = order.firstIndex(of: "camera")
        let serIdx = order.firstIndex(of: "cameraSerial")
        let lensIdx = order.firstIndex(of: "lens")
        let focalIdx = order.firstIndex(of: "focal")
        let oriIdx = order.firstIndex(of: "orientation")
        check(serialSummary.cameraSerialCounts.count == 2
              && serialFilterOK
              && serialSearchOK
              && colorIdx == ratingIdx.map { $0 + 1 }
              && camIdx != nil && serIdx == camIdx! + 1 && lensIdx == serIdx! + 1 && focalIdx == lensIdx! + 1 && oriIdx == focalIdx! + 1,
              "Browse filter order (rating -> color, camera -> serial -> lens -> focal -> orientation) and camera serial filtering work cleanly")

        // 分目录整理与按星级导入（含自动解锁只读副本）
        var lockOrg1 = URLResourceValues(); lockOrg1.isUserImmutable = true
        var mutableOrg1 = org1URL
        try mutableOrg1.setResourceValues(lockOrg1)
        defer {
            var unlock = URLResourceValues(); unlock.isUserImmutable = false
            var m = org1URL
            try? m.setResourceValues(unlock)
        }
        let organizeByRatingDest = wfRoot.appendingPathComponent("ByRating", isDirectory: true)
        let organizeByFocalDest = wfRoot.appendingPathComponent("ByFocal", isDirectory: true)
        let grpEntries = [
            OrganizeFileEntry(url: org1URL, rating: 1, focalLength: 24, lensModel: "FE 24-70mm F2.8 GM II"),
            OrganizeFileEntry(url: org2URL, rating: 3, focalLength: 200, lensModel: "FE 70-200mm F2.8 GM II")
        ]
        let rRating = try OrganizeFilesEngine.executeGrouped(
            entries: grpEntries,
            to: organizeByRatingDest,
            grouping: .byRating,
            operation: .copy,
            conflictPolicy: .autoNumber,
            includeSidecars: true,
            unlockReadOnlyCopies: true
        )
        let rFocal = try OrganizeFilesEngine.executeGrouped(
            entries: grpEntries,
            to: organizeByFocalDest,
            grouping: .byFocalRange,
            operation: .copy,
            conflictPolicy: .autoNumber,
            includeSidecars: true,
            unlockReadOnlyCopies: true
        )
        let copiedStar1 = organizeByRatingDest.appendingPathComponent("1星/org1.jpg")
        let copiedStar3 = organizeByRatingDest.appendingPathComponent("3星/org2.jpg")
        let copyUnlocked = (try? copiedStar1.resourceValues(forKeys: [.isUserImmutableKey]).isUserImmutable) == false
        let srcStillLocked = (try? org1URL.resourceValues(forKeys: [.isUserImmutableKey]).isUserImmutable) == true
        check(rRating.succeeded == 2 && rFocal.succeeded == 2
              && FileManager.default.fileExists(atPath: copiedStar1.path)
              && FileManager.default.fileExists(atPath: copiedStar3.path)
              && FileManager.default.fileExists(atPath: SidecarStore.url(for: copiedStar1).path)
              && FileManager.default.fileExists(atPath: organizeByFocalDest.appendingPathComponent("广角/org1.jpg").path)
              && FileManager.default.fileExists(atPath: organizeByFocalDest.appendingPathComponent("长焦/org2.jpg").path)
              && copyUnlocked && srcStillLocked,
              "OrganizeFilesEngine.executeGrouped sorts into rating/focal subfolders, preserves sidecars, and unlocks copies only")

        // I06: a card-import destination may not live inside the source directory (the old
        // wfRoot/CardRatingImport fixture made destinationOverlapReason block the whole batch,
        // which is the correct protection). Put the destination in its own temp root.
        let cardImportDest = FileManager.default.temporaryDirectory.appendingPathComponent("phos-card-rating-import-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: cardImportDest) }
        let cardCands = [
            CardImportCandidate(url: shot1URL, fileName: "shot1.jpg", fileSize: 100, fileFormat: "JPEG", captureDate: nil, captureDay: "2026-12-09", cameraModel: "ILCE-7M4", rating: 2, rejected: false, colorLabel: .none, isCameraProtected: false),
            CardImportCandidate(url: shot2URL, fileName: "shot2.jpg", fileSize: 100, fileFormat: "JPEG", captureDate: nil, captureDay: "2026-12-09", cameraModel: "ILCE-7M4", rating: 4, rejected: false, colorLabel: .none, isCameraProtected: false)
        ]
        var optByRating = CardImportOptions(destinationRoot: cardImportDest)
        optByRating.subfolderPolicy = .byRating
        optByRating.skipExistingDuplicates = false
        let byRatingImport = try CardImportEngine.execute(candidates: cardCands, options: optByRating, autoSyncXMP: false)
        var optByDateRating = CardImportOptions(destinationRoot: cardImportDest.appendingPathComponent("Nested", isDirectory: true))
        optByDateRating.subfolderPolicy = .byDateAndRating
        optByDateRating.skipExistingDuplicates = false
        let byDateRatingImport = try CardImportEngine.execute(candidates: cardCands, options: optByDateRating, autoSyncXMP: false)
        if byRatingImport.importedURLs.count != 2 || byDateRatingImport.importedURLs.count != 2 {
            print("R4 diagnostic: rating subfolder imports imported=\(byRatingImport.importedURLs.count) failed=\(byRatingImport.failed.map(\.reason)) blocking=\(byRatingImport.blockingReason ?? "nil") | date+rating imported=\(byDateRatingImport.importedURLs.count) failed=\(byDateRatingImport.failed.map(\.reason)) blocking=\(byDateRatingImport.blockingReason ?? "nil")")
        }
        check(byRatingImport.importedURLs.count == 2 && byRatingImport.failed.isEmpty
              && byDateRatingImport.importedURLs.count == 2 && byDateRatingImport.failed.isEmpty
              && FileManager.default.fileExists(atPath: cardImportDest.appendingPathComponent("2星/shot1.jpg").path)
              && FileManager.default.fileExists(atPath: cardImportDest.appendingPathComponent("4星/shot2.jpg").path)
              && FileManager.default.fileExists(atPath: cardImportDest.appendingPathComponent("Nested/2026-12-09/2星/shot1.jpg").path)
              && FileManager.default.fileExists(atPath: cardImportDest.appendingPathComponent("Nested/2026-12-09/4星/shot2.jpg").path),
              "CardImportSubfolderPolicy supports grouping card imports by rating and date+rating")

        // 右键预设快速导出验证（不篡改默认 exportSettings）
        let quickOutDir = wfRoot.appendingPathComponent("QuickPresetOut", isDirectory: true)
        try FileManager.default.createDirectory(at: quickOutDir, withIntermediateDirectories: true)
        wfState.select(1)
        try await wait { !wfState.previewing }
        wfState.exportSettings.format = "jpg"
        var pngPresetSettings = ExportSettings()
        pngPresetSettings.format = "png"
        pngPresetSettings.maxLongEdge = 160
        let customPNGPreset = ExportPreset(name: "测试小图PNG", settings: pngPresetSettings, builtin: false)
        await wfState.batchExport(items: [filterItems[1]], to: quickOutDir, settings: customPNGPreset.settings, labelPrefix: "快速导出")
        let exportedPNG = quickOutDir.appendingPathComponent("shot2.png")
        let untouchedOther = quickOutDir.appendingPathComponent("shot1.png")
        // X04 (accepted first-round fix): the last *successful* export (including a quick preset)
        // is remembered for 「按上次设置」 and menu predictions, so this custom PNG preset becomes
        // the remembered last-export settings. The old "must stay jpg" expectation predates X04.
        check(FileManager.default.fileExists(atPath: exportedPNG.path)
              && !FileManager.default.fileExists(atPath: untouchedOther.path)
              && wfState.exportSettings == customPNGPreset.settings
              && wfState.exportSettings.format == "png" && wfState.exportSettings.maxLongEdge == 160,
              "AppState.batchExport exports with the preset settings and records that last successful export (X04: png, maxLongEdge 160)")

        // 极速看片引擎验证：合成 Sony ARW (IFD0 Orientation=6) 与 Fuji RAF 内嵌 JPEG 零全解码提取
        func buildSyntheticARWWithJPEG(_ jpeg: Data, orientation: UInt16) -> Data {
            var buf = Data([0x49, 0x49, 0x2A, 0x00, 0x08, 0x00, 0x00, 0x00])
            func app16(_ v: UInt16) { buf.append(UInt8(v & 0xFF)); buf.append(UInt8(v >> 8)) }
            func app32(_ v: UInt32) {
                buf.append(UInt8(v & 0xFF)); buf.append(UInt8((v >> 8) & 0xFF))
                buf.append(UInt8((v >> 16) & 0xFF)); buf.append(UInt8((v >> 24) & 0xFF))
            }
            let jpegOffset: UInt32 = 8 + 2 + 3 * 12 + 4 // 50
            app16(3)
            // Orientation (0x0112)
            app16(0x0112); app16(3); app32(1); app16(orientation); app16(0)
            // JPEGInterchangeFormat (0x0201)
            app16(0x0201); app16(4); app32(1); app32(jpegOffset)
            // JPEGInterchangeFormatLength (0x0202)
            app16(0x0202); app16(4); app32(1); app32(UInt32(jpeg.count))
            app32(0)
            buf.append(jpeg)
            return buf
        }
        func buildSyntheticRAFWithJPEG(_ jpeg: Data) -> Data {
            var buf = Data("FUJIFILMCCD-RAW ".utf8)
            buf.append(Data(repeating: 0, count: 160 - buf.count))
            let off = UInt32(160)
            let len = UInt32(jpeg.count)
            buf[84] = UInt8((off >> 24) & 0xFF); buf[85] = UInt8((off >> 16) & 0xFF)
            buf[86] = UInt8((off >> 8) & 0xFF); buf[87] = UInt8(off & 0xFF)
            buf[88] = UInt8((len >> 24) & 0xFF); buf[89] = UInt8((len >> 16) & 0xFF)
            buf[90] = UInt8((len >> 8) & 0xFF); buf[91] = UInt8(len & 0xFF)
            buf.append(jpeg)
            return buf
        }
        let synthARW = wfRoot.appendingPathComponent("SYNTH_PORTRAIT.ARW")
        let synthRAF = wfRoot.appendingPathComponent("SYNTH_FUJI.RAF")
        try buildSyntheticARWWithJPEG(sampleJPEG, orientation: 6).write(to: synthARW)
        try buildSyntheticRAFWithJPEG(sampleJPEG).write(to: synthRAF)
        let extractedARW = FastCullPreviewEngine.extractEmbeddedRawJPEG(for: synthARW)
        let previewARW = FastCullPreviewEngine.extractFastPreview(for: synthARW, maxPixelSize: 1024)
        let extractedRAF = FastCullPreviewEngine.extractEmbeddedRawJPEG(for: synthRAF)
        let previewRAF = FastCullPreviewEngine.extractFastPreview(for: synthRAF, maxPixelSize: 1024)
        check(sampleJPEG.count >= 16_384
              && extractedARW?.tiffOrientation == 6
              && extractedARW?.data == sampleJPEG
              && (previewARW?.height ?? 0) > (previewARW?.width ?? 0)
              && extractedRAF?.data == sampleJPEG
              && previewRAF != nil,
              "FastCullPreviewEngine extracts embedded JPEG previews from Sony ARW (with TIFF orientation) and Fuji RAF cleanly")

        // 应用内更新引擎与无损性能优化验证
        let updateJSON = Data("""
        {"version":"5.1.0","released":"2026-12-10","page":"https://zenodeng.com/help","url":"https://zenodeng.com/download/Phos.dmg","urls":["https://zenodeng.com/download/Phos.dmg","https://zenophos.dpdns.org/download/Phos.dmg","https://zenodeng.github.io/Phos/download/Phos.dmg"],"minOS":"26.0","sha256":"abc123"}
        """.utf8)
        let decodedUpdate = try? JSONDecoder().decode(UpdateInfo.self, from: updateJSON)
        check(decodedUpdate?.minOS == "26.0"
              && decodedUpdate?.sha256 == "abc123"
              && decodedUpdate?.downloadURLs.map(\.absoluteString) == [
                  "https://zenodeng.com/download/Phos.dmg",
                  "https://zenophos.dpdns.org/download/Phos.dmg",
                  "https://zenodeng.github.io/Phos/download/Phos.dmg"
              ]
              && UpdateChecker.looksLikeHTMLPayload(Data("<!DOCTYPE html><html>Just a moment...</html>".utf8))
              && UpdateChecker.meetsMinOS("15.0")
              && UpdateChecker.meetsMinOS("15.0", currentOS: OperatingSystemVersion(majorVersion: 15, minorVersion: 0, patchVersion: 0))
              && !UpdateChecker.meetsMinOS("15.0", currentOS: OperatingSystemVersion(majorVersion: 14, minorVersion: 7, patchVersion: 0))
              && UpdateChecker.meetsMinOS("26.0", currentOS: OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0))
              && !UpdateChecker.meetsMinOS("26.0", currentOS: OperatingSystemVersion(majorVersion: 15, minorVersion: 4, patchVersion: 0))
              && !UpdateChecker.meetsMinOS("99.0")
              && UpdateChecker.meetsMinOS(nil),
              "UpdateInfo decodes urls/minOS/sha256 with deduplication and UpdateChecker detects HTML challenges")

        let updSandbox = wfRoot.appendingPathComponent("UpdateSandbox", isDirectory: true)
        let updSrcDir = updSandbox.appendingPathComponent("src", isDirectory: true)
        let updDestApp = updSandbox.appendingPathComponent("Phos.app", isDirectory: true)
        let updBackupRoot = updSandbox.appendingPathComponent("Backups", isDirectory: true)
        let updCandSrc = updSrcDir.appendingPathComponent("Phos.app", isDirectory: true)
        let updZip = updSandbox.appendingPathComponent("Phos-2.0.0.zip")
        let updExtractDir = updSandbox.appendingPathComponent("extracted", isDirectory: true)
        try FileManager.default.createDirectory(at: updSrcDir, withIntermediateDirectories: true)

        func makeMinimalSignedBundle(at bundleURL: URL, version: String) throws {
            let macOS = bundleURL.appendingPathComponent("Contents/MacOS", isDirectory: true)
            let contents = bundleURL.appendingPathComponent("Contents", isDirectory: true)
            try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
            let exec = macOS.appendingPathComponent("Phos")
            try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: exec)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exec.path)
            let plist: [String: Any] = [
                "CFBundleIdentifier": "com.zeno.phos",
                "CFBundleExecutable": "Phos",
                "CFBundleName": "Phos",
                "CFBundlePackageType": "APPL",
                "CFBundleShortVersionString": version,
                "CFBundleVersion": version,
                "LSMinimumSystemVersion": "26.0"
            ]
            let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try plistData.write(to: contents.appendingPathComponent("Info.plist"))
            let signProc = Process()
            signProc.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
            signProc.arguments = ["--force", "--deep", "--sign", "-", bundleURL.path]
            signProc.standardOutput = FileHandle.nullDevice
            signProc.standardError = FileHandle.nullDevice
            try signProc.run()
            signProc.waitUntilExit()
            guard signProc.terminationStatus == 0 else {
                throw NSError(domain: "UpdateTest", code: 1, userInfo: [NSLocalizedDescriptionKey: "codesign failed"])
            }
        }

        try makeMinimalSignedBundle(at: updDestApp, version: "1.0.0")
        try makeMinimalSignedBundle(at: updCandSrc, version: "2.0.0")
        let zipProc = Process()
        zipProc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        zipProc.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", updCandSrc.path, updZip.path]
        try zipProc.run()
        zipProc.waitUntilExit()
        let zipBytes = try Data(contentsOf: updZip)
        let realSHA = CryptoKit.SHA256.hash(data: zipBytes).map { String(format: "%02x", $0) }.joined()

        var shaOK = false
        do {
            try AppUpdateInstaller.verifySHA256(of: updZip, expectedHex: realSHA)
            shaOK = true
        } catch { shaOK = false }
        var badSHARejected = false
        do {
            try AppUpdateInstaller.verifySHA256(of: updZip, expectedHex: String(repeating: "0", count: 64))
        } catch { badSHARejected = true }

        let extractedApp = try AppUpdateInstaller.extractAppBundle(from: updZip, into: updExtractDir)
        try AppUpdateInstaller.verifyCandidateBundle(at: extractedApp, minOS: "26.0")
        let rollbackArchive = try AppUpdateInstaller.replaceInstalledBundle(
            candidate: extractedApp,
            destination: updDestApp,
            backupRoot: updBackupRoot
        )
        let installedPlistData = try Data(contentsOf: updDestApp.appendingPathComponent("Contents/Info.plist"))
        let installedPlist = try PropertyListSerialization.propertyList(from: installedPlistData, options: [], format: nil) as? [String: Any]

        // 篡改候选包应拦截且不破坏已安装版本
        let tamperedApp = updSandbox.appendingPathComponent("Tampered.app", isDirectory: true)
        try makeMinimalSignedBundle(at: tamperedApp, version: "3.0.0")
        let tamperedExec = tamperedApp.appendingPathComponent("Contents/MacOS/Phos")
        var tamperedData = try Data(contentsOf: tamperedExec)
        tamperedData.append(contentsOf: [0xDE, 0xAD, 0xBE, 0xEF])
        try tamperedData.write(to: tamperedExec)
        var tamperedRejected = false
        do {
            try AppUpdateInstaller.verifyCandidateBundle(at: tamperedApp, minOS: "26.0")
        } catch { tamperedRejected = true }

        check(shaOK && badSHARejected
              && (installedPlist?["CFBundleShortVersionString"] as? String) == "2.0.0"
              && rollbackArchive.map { FileManager.default.fileExists(atPath: $0.path) } == true
              && tamperedRejected,
              "AppUpdateInstaller verifies SHA-256 and codesign, atomically replaces app bundle with backup, and rejects tampered candidates")

        // 无损性能优化：RAW 零视差快判与缩略图刷新零 facetSummary 重建
        let disparityFastSkip = !Engine.hasDisparity(synthARW) && !Engine.hasDisparity(synthRAF)
        let perfState = AppState()
        perfState.items = filterItems
        _ = perfState.facetSummary
        let buildsAfterInit = perfState.facetSummaryBuildCount
        _ = perfState.facetSummary
        let buildsAfterHit = perfState.facetSummaryBuildCount
        perfState.applyThumbnailUpdatesImmediately([shot1URL: previewARW])
        _ = perfState.facetSummary
        let buildsAfterThumbUpdate = perfState.facetSummaryBuildCount
        perfState.setRating(5, for: filterItems[0].id)
        let summaryAfterRating = perfState.facetSummary
        let buildsAfterRating = perfState.facetSummaryBuildCount
        check(disparityFastSkip
              && buildsAfterInit == 1
              && buildsAfterHit == 1
              && perfState.items[0].thumb != nil
              && buildsAfterThumbUpdate == 1
              && buildsAfterRating == 2
              && summaryAfterRating.ratingExactCounts[5] == 1,
              "Lossless optimizations: Engine.hasDisparity fast-skips RAW and AppState.facetSummary caches across thumbnail updates")

        // JPEG SOF 物理像素宽高应覆盖 EXIF 子段中因脚本或工具旋转后残留的旧 PixelXDimension/PixelYDimension
        func renderSolidJPEG(width: Int, height: Int) throws -> Data {
            let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let cg = ctx.makeImage() else {
                throw NSError(domain: "R4Test", code: 2, userInfo: nil)
            }
            ctx.setFillColor(red: 0.4, green: 0.6, blue: 0.8, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            let cgFilled = ctx.makeImage() ?? cg
            let out = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else {
                throw NSError(domain: "R4Test", code: 3, userInfo: nil)
            }
            CGImageDestinationAddImage(dest, cgFilled, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
            guard CGImageDestinationFinalize(dest) else {
                throw NSError(domain: "R4Test", code: 4, userInfo: nil)
            }
            return out as Data
        }

        func injectAPP1Exif(into jpeg: Data, orientation: UInt16, exifPixelW: UInt32, exifPixelH: UInt32) -> Data {
            // Strip existing APP1 segments cleanly and prepend a synthetic little-endian TIFF APP1 right after SOI
            var tiff = Data([0x49, 0x49, 0x2A, 0x00, 0x08, 0x00, 0x00, 0x00])
            func app16(_ v: UInt16) { tiff.append(UInt8(v & 0xFF)); tiff.append(UInt8(v >> 8)) }
            func app32(_ v: UInt32) {
                tiff.append(UInt8(v & 0xFF)); tiff.append(UInt8((v >> 8) & 0xFF))
                tiff.append(UInt8((v >> 16) & 0xFF)); tiff.append(UInt8((v >> 24) & 0xFF))
            }
            let exifIFDOffset: UInt32 = 8 + 2 + 2 * 12 + 4 // 38
            app16(2)
            // Orientation (0x0112)
            app16(0x0112); app16(3); app32(1); app16(orientation); app16(0)
            // ExifIFDPointer (0x8769)
            app16(0x8769); app16(4); app32(1); app32(exifIFDOffset)
            app32(0)
            // ExifIFD: PixelXDimension (0xA002) & PixelYDimension (0xA003)
            app16(2)
            app16(0xA002); app16(4); app32(1); app32(exifPixelW)
            app16(0xA003); app16(4); app32(1); app32(exifPixelH)
            app32(0)

            var app1Body = Data([0x45, 0x78, 0x69, 0x66, 0x00, 0x00])
            app1Body.append(tiff)
            let app1Len = UInt16(app1Body.count + 2)
            var out = Data([0xFF, 0xD8, 0xFF, 0xE1, UInt8(app1Len >> 8), UInt8(app1Len & 0xFF)])
            out.append(app1Body)

            // Append original markers after SOI, skipping any original APP1
            var pos = 2
            while pos + 2 <= jpeg.count {
                if jpeg[pos] != 0xFF { out.append(jpeg[pos...]); break }
                let marker = jpeg[pos + 1]
                if marker == 0xDA || marker == 0xD9 {
                    out.append(jpeg[pos...]); break
                }
                if (0xD0...0xD8).contains(marker) || marker == 0x01 || pos + 4 > jpeg.count {
                    out.append(jpeg[pos..<(pos + 2)])
                    pos += 2
                    continue
                }
                let segLen = (Int(jpeg[pos + 2]) << 8) | Int(jpeg[pos + 3])
                guard segLen >= 2, pos + 2 + segLen <= jpeg.count else { out.append(jpeg[pos...]); break }
                if marker != 0xE1 {
                    out.append(jpeg[pos..<(pos + 2 + segLen)])
                }
                pos += 2 + segLen
            }
            return out
        }

        let stalePortraitJPG = wfRoot.appendingPathComponent("stale_exif_portrait.jpg")
        let rotatedRawJPG = wfRoot.appendingPathComponent("unbaked_orientation6.jpg")
        try injectAPP1Exif(into: try renderSolidJPEG(width: 48, height: 96), orientation: 1, exifPixelW: 96, exifPixelH: 48)
            .write(to: stalePortraitJPG)
        try injectAPP1Exif(into: try renderSolidJPEG(width: 96, height: 48), orientation: 6, exifPixelW: 96, exifPixelH: 48)
            .write(to: rotatedRawJPG)
        let metaStale = CameraRatingReader.readFastMetadata(url: stalePortraitJPG, needDimensions: true)
        let metaRotated = CameraRatingReader.readFastMetadata(url: rotatedRawJPG, needDimensions: true)
        check(metaStale.pixelWidth == 48 && metaStale.pixelHeight == 96
              && metaStale.orientation == 1
              && metaStale.orientedPixelSize == CGSize(width: 48, height: 96)
              && metaRotated.pixelWidth == 96 && metaRotated.pixelHeight == 48
              && metaRotated.orientation == 6
              && metaRotated.orientedPixelSize == CGSize(width: 48, height: 96),
              "JPEG SOF dimensions override stale ExifIFD dimensions while keeping EXIF orientation transforms intact")

        // batchExport 同 stem 去重命名解析与端到端导出验证
        let tmpDupRoot = wfRoot.appendingPathComponent("DupResolve", isDirectory: true)
        let subA = tmpDupRoot.appendingPathComponent("a", isDirectory: true)
        let subB = tmpDupRoot.appendingPathComponent("b", isDirectory: true)
        try FileManager.default.createDirectory(at: subA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: subB, withIntermediateDirectories: true)

        let resNoConflict = AppState.resolveBatchExportDestinations(
            for: [
                PhotoItem(url: subA.appendingPathComponent("Solo.ARW")),
                PhotoItem(url: subA.appendingPathComponent("Solo.ARW"), virtualCopyID: UUID(), virtualCopyName: "黑白/副本")
            ],
            in: tmpDupRoot, format: "jpg"
        )
        let resMixedExt = AppState.resolveBatchExportDestinations(
            for: [
                PhotoItem(url: subA.appendingPathComponent("DDS07011.HIF")),
                PhotoItem(url: subA.appendingPathComponent("DDS07011.jpg"))
            ],
            in: tmpDupRoot, format: "jpg"
        )
        let resSameExt = AppState.resolveBatchExportDestinations(
            for: [
                PhotoItem(url: subA.appendingPathComponent("IMG_01.ARW")),
                PhotoItem(url: subB.appendingPathComponent("IMG_01.ARW"))
            ],
            in: tmpDupRoot, format: "jpg"
        )
        let resCaseConflict = AppState.resolveBatchExportDestinations(
            for: [
                PhotoItem(url: subA.appendingPathComponent("Shot.ARW")),
                PhotoItem(url: subB.appendingPathComponent("shot.JPG"))
            ],
            in: tmpDupRoot, format: "jpg"
        )
        check(resNoConflict.map(\.lastPathComponent) == ["Solo.jpg", "Solo_黑白-副本.jpg"]
              && resMixedExt.map(\.lastPathComponent) == ["DDS07011_HIF.jpg", "DDS07011_JPG.jpg"]
              && resSameExt.map(\.lastPathComponent) == ["IMG_01.jpg", "IMG_01-2.jpg"]
              && resCaseConflict.map(\.lastPathComponent) == ["Shot_ARW.jpg", "shot_JPG.jpg"],
              "AppState.resolveBatchExportDestinations preserves non-conflicting names and disambiguates multi-ext, recursive same-ext, and case-insensitive collisions")

        let dupExportIn = wfRoot.appendingPathComponent("DupExportIn", isDirectory: true)
        let dupExportOut = wfRoot.appendingPathComponent("DupExportOut", isDirectory: true)
        try FileManager.default.createDirectory(at: dupExportIn, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dupExportOut, withIntermediateDirectories: true)
        let sameStemJPG = dupExportIn.appendingPathComponent("same_stem.jpg")
        let sameStemPNG = dupExportIn.appendingPathComponent("same_stem.png")
        try renderSolidJPEG(width: 80, height: 40).write(to: sameStemJPG)
        do {
            let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(data: nil, width: 40, height: 80, bitsPerComponent: 8, bytesPerRow: 40 * 4,
                                      space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let cg = ctx.makeImage(),
                  let dest = CGImageDestinationCreateWithURL(sameStemPNG as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                throw NSError(domain: "R4Test", code: 5, userInfo: nil)
            }
            CGImageDestinationAddImage(dest, cg, nil)
            guard CGImageDestinationFinalize(dest) else {
                throw NSError(domain: "R4Test", code: 6, userInfo: nil)
            }
        }
        let dupState = AppState()
        dupState.openFolder(dupExportIn)
        try await wait { !dupState.folderLoading && dupState.items.count == 2 }
        var dupJpgSettings = ExportSettings()
        dupJpgSettings.format = "jpg"
        dupJpgSettings.quality = 0.90
        await dupState.batchExport(items: dupState.items, to: dupExportOut, settings: dupJpgSettings, labelPrefix: "同Stem测试")
        let outJpgFromJpg = dupExportOut.appendingPathComponent("same_stem_JPG.jpg")
        let outJpgFromPng = dupExportOut.appendingPathComponent("same_stem_PNG.jpg")
        func pixelDims(of url: URL) -> (Int, Int)? {
            guard let s = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any],
                  let w = (p[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
                  let h = (p[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue else { return nil }
            return (w, h)
        }
        let dimsA = pixelDims(of: outJpgFromJpg)
        let dimsB = pixelDims(of: outJpgFromPng)
        check(dimsA?.0 == 80 && dimsA?.1 == 40 && dimsB?.0 == 40 && dimsB?.1 == 80 && dupState.jobFailures.isEmpty,
              "Concurrent batchExport writes distinct non-overwriting outputs for same-stem mixed-format inputs")

        // 阶段一 + 二新增回归：AI 蒙版放行画布平移、Fill/1:1/临时抓手条件、导出显存并发上限与 GPU 缓存清理
        var skyMask = Mask(); skyMask.kind = .sky
        var subjectMask = Mask(); subjectMask.kind = .subject
        var brushMask = Mask(); brushMask.kind = .brush
        var linearMask = Mask(); linearMask.kind = .linear
        let aiSubComp = MaskComponent(op: .add, kind: .faceSkin)
        let brushSubComp = MaskComponent(op: .add, kind: .brush)
        var compositeMask = Mask(); compositeMask.kind = .sky; compositeMask.components = [aiSubComp, brushSubComp]
        check(!CanvasPane.maskConsumesCanvasDrag(mask: skyMask, componentID: nil, tool: .position)
              && !CanvasPane.maskConsumesCanvasDrag(mask: subjectMask, componentID: nil, tool: .position)
              && !CanvasPane.maskConsumesCanvasDrag(mask: compositeMask, componentID: aiSubComp.id, tool: .position)
              && CanvasPane.maskConsumesCanvasDrag(mask: skyMask, componentID: nil, tool: .paint)
              && CanvasPane.maskConsumesCanvasDrag(mask: compositeMask, componentID: aiSubComp.id, tool: .erase)
              && CanvasPane.maskConsumesCanvasDrag(mask: brushMask, componentID: nil, tool: .position)
              && CanvasPane.maskConsumesCanvasDrag(mask: linearMask, componentID: nil, tool: .position)
              && CanvasPane.maskConsumesCanvasDrag(mask: compositeMask, componentID: brushSubComp.id, tool: .position),
              "CanvasPane.maskConsumesCanvasDrag lets canvas pan past AI masks in position tool while preserving interactive/brush tools")

        let safeBox = CGRect(x: 0, y: 0, width: 800, height: 600)
        let oversized = CGRect(x: -50, y: 0, width: 900, height: 600)
        let fitted = CGRect(x: 0, y: 0, width: 800, height: 533)
        check(CanvasPane.canPanCanvas(temporaryPan: true, oneToOne: false, viewportMode: .fit, imageRect: fitted, safeCanvas: safeBox)
              && CanvasPane.canPanCanvas(temporaryPan: false, oneToOne: true, viewportMode: .fit, imageRect: fitted, safeCanvas: safeBox)
              && CanvasPane.canPanCanvas(temporaryPan: false, oneToOne: false, viewportMode: .fill, imageRect: oversized, safeCanvas: safeBox)
              && CanvasPane.canPanCanvas(temporaryPan: false, oneToOne: false, viewportMode: .manual, imageRect: oversized, safeCanvas: safeBox)
              && CanvasPane.canPanCanvas(temporaryPan: false, oneToOne: false, viewportMode: .fit, imageRect: fitted, safeCanvas: safeBox)
              && !CanvasPane.canPanCanvas(temporaryPan: false, oneToOne: false, viewportMode: .fit, imageRect: .zero, safeCanvas: safeBox),
              "CanvasPane.canPanCanvas permits fill/manual oversized drags, 1:1, and temporaryPan as well as fit, excluding empty frames")

        var fullResJpg = ExportSettings(); fullResJpg.format = "jpg"; fullResJpg.maxLongEdge = 0
        var webJpg = ExportSettings(); webJpg.format = "jpg"; webJpg.maxLongEdge = 1920
        var hdrHeic = ExportSettings(); hdrHeic.format = "heic"; hdrHeic.exportHDR = true; hdrHeic.maxLongEdge = 1920
        var tiff16 = ExportSettings(); tiff16.format = "tiff"; tiff16.tiffBitDepth = 16; tiff16.maxLongEdge = 0
        let mem16GB: UInt64 = 16 * 1024 * 1024 * 1024
        let mem32GB: UInt64 = 32 * 1024 * 1024 * 1024
        check(AppState.batchExportConcurrency(for: fullResJpg, physicalMemoryBytes: mem16GB) == 1
              && AppState.batchExportConcurrency(for: fullResJpg, physicalMemoryBytes: mem32GB) == 2
              && AppState.batchExportConcurrency(for: hdrHeic, physicalMemoryBytes: mem32GB) == 1
              && AppState.batchExportConcurrency(for: tiff16, physicalMemoryBytes: mem32GB) == 1
              && AppState.batchExportConcurrency(for: webJpg, physicalMemoryBytes: mem16GB) == 3,
              "AppState.batchExportConcurrency caps high-memory/HDR/16-bit exports cleanly by system memory")

        let ctxBeforePurge = MetalEngine.shared.ciContext
        let exportCtxSample = MetalEngine.shared.makeExportCIContext()
        check(exportCtxSample !== ctxBeforePurge,
              "MetalEngine.makeExportCIContext returns a dedicated short-lived context")
        MetalEngine.shared.purgeGPUCaches()
        let ctxAfterPurge = MetalEngine.shared.ciContext
        check(ctxAfterPurge !== ctxBeforePurge && MetalEngine.shared.isAvailable && MetalEngine.shared.selfTestAllPipelines(),
              "MetalEngine.purgeGPUCaches rotates interactive CIContext cleanly while keeping Metal pipelines ready")
        Engine.clearRenderCaches(keepProxySources: false)
        MetalEngine.shared.purgeGPUCaches()
        check(true, "MetalEngine.purgeGPUCaches and Engine.clearRenderCaches remain reentrant and safe")

        let redCI = CIImage(color: CIColor(red: 0.95, green: 0.15, blue: 0.08, alpha: 1)).cropped(to: CGRect(x: 0, y: 0, width: 16, height: 16))
        if let redCG = Engine.ctx.createCGImage(redCI, from: redCI.extent, format: .RGBA8, colorSpace: Engine.srgb) {
            let colorCI = MetalCanvasMTKView.makeFallbackCIImage(from: redCG, monochrome: false)
            let monoCI = MetalCanvasMTKView.makeFallbackCIImage(from: redCG, monochrome: true)
            var colorPx = [UInt8](repeating: 0, count: 4)
            var monoPx = [UInt8](repeating: 0, count: 4)
            Engine.ctx.render(colorCI, toBitmap: &colorPx, rowBytes: 4, bounds: CGRect(x: 8, y: 8, width: 1, height: 1), format: .RGBA8, colorSpace: Engine.srgb)
            Engine.ctx.render(monoCI, toBitmap: &monoPx, rowBytes: 4, bounds: CGRect(x: 8, y: 8, width: 1, height: 1), format: .RGBA8, colorSpace: Engine.srgb)
            check(colorPx[0] > colorPx[1] + 50 && abs(Int(monoPx[0]) - Int(monoPx[1])) <= 2 && abs(Int(monoPx[1]) - Int(monoPx[2])) <= 2,
                  "MetalCanvasMTKView.makeFallbackCIImage renders neutral gray for monochrome placeholders")
        } else {
            check(false, "MetalCanvasMTKView.makeFallbackCIImage renders neutral gray for monochrome placeholders")
        }

        // 重图卡顿与画笔/擦除修复回归验证（A-D 组）
        // Test A: faceSkin 不再触发多余高精度人像分割请求
        check(!MaskEngine.requiresPersonSegmentation(for: .faceSkin)
              && !MaskEngine.requiresPersonSegmentation(for: .eyes)
              && MaskEngine.requiresPersonSegmentation(for: .hair)
              && MaskEngine.requiresPersonSegmentation(for: .bodySkin)
              && MaskEngine.requiresPersonSegmentation(for: .clothes),
              "MaskEngine skips redundant VNGeneratePersonSegmentationRequest for faceSkin while keeping it for hair/bodySkin/clothes")

        // Test B: 3:2 画布下画笔与擦除正圆比例、Y 轴朝向、涂->擦->再涂顺序、AutoMask 不爆白、.brush 快速路径擦除
        let canvas32 = CGRect(x: 0, y: 0, width: 600, height: 400)
        func sampleGrayPixel(_ img: CIImage, x: Int, yFromBottom: Int) -> UInt8 {
            var px = [UInt8](repeating: 0, count: 4)
            Engine.ctx.render(img, toBitmap: &px, rowBytes: 4,
                              bounds: CGRect(x: x, y: yFromBottom, width: 1, height: 1),
                              format: .RGBA8, colorSpace: Engine.srgb)
            return px[0]
        }
        func sampleRGBAPixel(_ img: CIImage, x: Int, yFromBottom: Int) -> (r: UInt8, a: UInt8) {
            var px = [UInt8](repeating: 0, count: 4)
            Engine.ctx.render(img, toBitmap: &px, rowBytes: 4,
                              bounds: CGRect(x: x, y: yFromBottom, width: 1, height: 1),
                              format: .RGBA8, colorSpace: Engine.srgb)
            return (px[0], px[3])
        }

        let centerPaint = Stroke(pts: [[0.5, 0.5]], radius: 0.2, feather: 0.1, erasing: false)
        if let refCircle = Engine.refinementImage([centerPaint], extent: canvas32, analyzed: nil) {
            // 3:2 短边=400, 期望半径 = 0.2 * 400 = 80px => x 方向 ~300±80, y 方向 ~200±80
            var hMin = 600, hMax = -1, vMin = 400, vMax = -1
            var rowBuf = [UInt8](repeating: 0, count: 600 * 4)
            Engine.ctx.render(refCircle, toBitmap: &rowBuf, rowBytes: 600 * 4,
                              bounds: CGRect(x: 0, y: 200, width: 600, height: 1),
                              format: .RGBA8, colorSpace: Engine.srgb)
            for x in 0..<600 where rowBuf[x * 4 + 3] > 128 {
                if x < hMin { hMin = x }; if x > hMax { hMax = x }
            }
            var colBuf = [UInt8](repeating: 0, count: 400 * 4)
            Engine.ctx.render(refCircle, toBitmap: &colBuf, rowBytes: 4,
                              bounds: CGRect(x: 300, y: 0, width: 1, height: 400),
                              format: .RGBA8, colorSpace: Engine.srgb)
            for y in 0..<400 where colBuf[y * 4 + 3] > 128 {
                if y < vMin { vMin = y }; if y > vMax { vMax = y }
            }
            let hDiam = hMax - hMin + 1
            let vDiam = vMax - vMin + 1
            check(abs(hDiam - vDiam) <= 3 && abs(hDiam - 156) <= 12,
                  "Engine.refinementImage draws circular (not 1.5x squashed) strokes on 3:2 canvas (h=\(hDiam), v=\(vDiam))")
        } else {
            check(false, "Engine.refinementImage draws circular (not 1.5x squashed) strokes on 3:2 canvas")
        }

        // Y 轴方向（0.8 应该在图顶部即 yFromBottom ≈ 320）
        let topPaint = Stroke(pts: [[0.2, 0.8]], radius: 0.08, feather: 0.1, erasing: false)
        if let refTop = Engine.refinementImage([topPaint], extent: canvas32, analyzed: nil) {
            let topSample = sampleRGBAPixel(refTop, x: 120, yFromBottom: 320)
            let botSample = sampleRGBAPixel(refTop, x: 120, yFromBottom: 80)
            check(topSample.r > 230 && topSample.a > 230 && botSample.a == 0,
                  "Engine.refinementImage maps normalized y-up coordinates accurately without vertical flip")
        } else {
            check(false, "Engine.refinementImage maps normalized y-up coordinates accurately without vertical flip")
        }

        // 涂 -> 擦 -> 再涂顺序与 Auto Mask 笔触外透明保持
        let seqStrokes = [
            Stroke(pts: [[0.5, 0.5]], radius: 0.2, feather: 0.1, erasing: false),
            Stroke(pts: [[0.5, 0.5]], radius: 0.12, feather: 0.05, erasing: true),
            Stroke(pts: [[0.5, 0.5]], radius: 0.04, feather: 0.05, erasing: false)
        ]
        if let seqRef = Engine.refinementImage(seqStrokes, extent: canvas32, analyzed: nil) {
            let flattenedSeq = seqRef.composited(over: CIImage(color: .black).cropped(to: canvas32)).cropped(to: canvas32)
            let inner = sampleGrayPixel(flattenedSeq, x: 300, yFromBottom: 200)
            let erasedRing = sampleGrayPixel(flattenedSeq, x: 326, yFromBottom: 200)
            let outerPaint = sampleGrayPixel(flattenedSeq, x: 358, yFromBottom: 200)
            let outsideAlpha = sampleRGBAPixel(seqRef, x: 20, yFromBottom: 20).a
            check(inner > 220 && erasedRing < 20 && outerPaint > 220 && outsideAlpha == 0,
                  "Engine.refinementImage applies paint->erase->repaints in chronological order cleanly")
        } else {
            check(false, "Engine.refinementImage applies paint->erase->repaints in chronological order cleanly")
        }

        let flatGuide = CIImage(color: CIColor(red: 0.25, green: 0.45, blue: 0.65, alpha: 1)).cropped(to: canvas32)
        let autoStroke = Stroke(pts: [[0.5, 0.5]], radius: 0.12, feather: 0.2, erasing: false,
                                autoMask: true, autoMaskTolerance: 0.25, sampleRGB: [0.55, 0.70, 0.82])
        if let autoRef = Engine.refinementImage([autoStroke], extent: canvas32, analyzed: flatGuide) {
            let outsideAuto = sampleRGBAPixel(autoRef, x: 25, yFromBottom: 25)
            check(outsideAuto.a == 0 && outsideAuto.r == 0,
                  "Engine.refinementImage keeps pixels outside auto-mask stroke transparent without blowing out white")
        } else {
            check(false, "Engine.refinementImage keeps pixels outside auto-mask stroke transparent without blowing out white")
        }

        var brushEraseMask = Mask()
        brushEraseMask.kind = .brush
        brushEraseMask.feather = 0
        brushEraseMask.strokes = [
            Stroke(pts: [[0.5, 0.5]], radius: 0.2, feather: 0, erasing: false),
            Stroke(pts: [[0.5, 0.5]], radius: 0.08, feather: 0, erasing: true)
        ]
        if let fastBrushImg = Engine.maskImage(for: brushEraseMask, extent: canvas32, analyzed: nil) {
            let holeCenter = sampleGrayPixel(fastBrushImg, x: 300, yFromBottom: 200)
            let ringRight = sampleGrayPixel(fastBrushImg, x: 355, yFromBottom: 200)
            let ringTop = sampleGrayPixel(fastBrushImg, x: 300, yFromBottom: 255)
            let outsideRight = sampleGrayPixel(fastBrushImg, x: 395, yFromBottom: 200)
            check(holeCenter < 15 && ringRight > 235 && ringTop > 235 && outsideRight < 15,
                  "Engine.brushImage fast path honors erasing strokes and aspect-correct circles on 3:2 canvas")
        } else {
            check(false, "Engine.brushImage fast path honors erasing strokes and aspect-correct circles on 3:2 canvas")
        }

        // Test C: RetouchEngine 1200x800 大半径 clone/heal 零方形模糊光晕 & 300 点折线快掩膜耗时 < 50ms
        let hfW = 1200, hfH = 800
        var hfBytes = [UInt8](repeating: 255, count: hfW * hfH * 4)
        for y in 0..<hfH {
            for x in 0..<hfW {
                let idx = (y * hfW + x) * 4
                let chk: UInt8 = ((x + y) % 2 == 0) ? 235 : 25
                hfBytes[idx] = chk; hfBytes[idx + 1] = chk; hfBytes[idx + 2] = chk; hfBytes[idx + 3] = 255
            }
        }
        let hfImage = CIImage(bitmapData: Data(hfBytes), bytesPerRow: hfW * 4,
                              size: CGSize(width: hfW, height: hfH), format: .RGBA8, colorSpace: Engine.srgb)
        // r = 0.08 => rPx = 64px => roi 超过 640px，专门触发 rawScale < 0.999 降采样分支
        var bigClone = RetouchSpot(mode: .clone, pts: [[0.5, 0.5]],
                                   radius: 0.08, feather: 0.3, preGeometrySpace: true)
        bigClone.sourceX = 0.72; bigClone.sourceY = 0.5
        bigClone.opacity = 1.0
        var bigHeal = RetouchSpot(mode: .heal, pts: [[0.5, 0.5]],
                                  radius: 0.08, feather: 0.3, preGeometrySpace: true)
        bigHeal.sourceX = 0.72; bigHeal.sourceY = 0.5
        bigHeal.opacity = 1.0

        func compareRectPatch(_ a: CIImage, _ b: CIImage, rect r: CGRect) -> Int {
            let w = Int(r.width), h = Int(r.height)
            var ba = [UInt8](repeating: 0, count: w * h * 4)
            var bb = [UInt8](repeating: 0, count: w * h * 4)
            Engine.ctx.render(a, toBitmap: &ba, rowBytes: w * 4, bounds: r, format: .RGBA8, colorSpace: Engine.srgb)
            Engine.ctx.render(b, toBitmap: &bb, rowBytes: w * 4, bounds: r, format: .RGBA8, colorSpace: Engine.srgb)
            var maxDiff = 0
            for i in 0..<(w * h * 4) {
                let d = abs(Int(ba[i]) - Int(bb[i]))
                if d > maxDiff { maxDiff = d }
            }
            return maxDiff
        }

        let cloneOut = RetouchEngine.apply(hfImage, spots: [bigClone], workingSpace: Engine.workingColorSpace)
        let healOut = RetouchEngine.apply(hfImage, spots: [bigHeal], workingSpace: Engine.workingColorSpace)
        // 位于 roi 内（距中心 ~150px，远在 64px 半径外）的区域，必须 100% 保持原高频锐度（旧实现会被 640px 放大模糊破坏）
        let roiOutsidePatch = CGRect(x: 420, y: 240, width: 40, height: 40)
        let cloneOutsideDiff = compareRectPatch(hfImage, cloneOut, rect: roiOutsidePatch)
        let healOutsideDiff = compareRectPatch(hfImage, healOut, rect: roiOutsidePatch)
        // 检查 clone 中心内部保留棋盘格高频对比
        let centerPatch = CGRect(x: 590, y: 390, width: 20, height: 20)
        var centerRGBA = [UInt8](repeating: 0, count: 20 * 20 * 4)
        Engine.ctx.render(cloneOut, toBitmap: &centerRGBA, rowBytes: 20 * 4, bounds: centerPatch, format: .RGBA8, colorSpace: Engine.srgb)
        var minL = 255, maxL = 0
        for i in 0..<(20 * 20) {
            let v = Int(centerRGBA[i * 4])
            if v < minL { minL = v }; if v > maxL { maxL = v }
        }
        check(cloneOutsideDiff <= 1 && healOutsideDiff <= 1 && (maxL - minL) > 150,
              "RetouchEngine preserves crisp pixels outside stroke ROI (no 640px halo) and full-res detail inside clone")

        let stroke300: [(x: Float, y: Float)] = (0..<300).map { k in
            let t = Float(k) / 299.0
            return (80.0 + t * 440.0, 200.0 + sinf(t * 6.0) * 60.0)
        }
        let tMaskStart = CFAbsoluteTimeGetCurrent()
        let fastMask300 = RetouchEngine.buildStrokeMask(pts: stroke300, w: 640, h: 480, rWork: 16.0, feather: 0.45, binaryOnly: false)
        let maskElapsedMs = (CFAbsoluteTimeGetCurrent() - tMaskStart) * 1000.0
        check(fastMask300.count == 640 * 480 && maskElapsedMs < 50.0 && fastMask300[200 * 640 + 80] > 0.9,
              "RetouchEngine.buildStrokeMask handles 300-point polyline quickly (\(String(format: "%.1f", maskElapsedMs))ms)")

        // Test D: LatestWorkQueue 协作取消中断在途长任务并丢弃过时输出
        final class CancelBox: @unchecked Sendable {
            private let lock = NSLock()
            private var _started1 = false
            private var _cancelledSeen = false
            private var _publishedValues: [Int] = []
            func markStarted1() {
                lock.lock(); _started1 = true; lock.unlock()
            }
            func markCancelled() {
                lock.lock(); _cancelledSeen = true; lock.unlock()
            }
            func appendPublished(_ value: Int) {
                lock.lock(); _publishedValues.append(value); lock.unlock()
            }
            var started1: Bool {
                lock.lock(); defer { lock.unlock() }
                return _started1
            }
            var cancelledSeen: Bool {
                lock.lock(); defer { lock.unlock() }
                return _cancelledSeen
            }
            var publishedValues: [Int] {
                lock.lock(); defer { lock.unlock() }
                return _publishedValues
            }
        }
        let cancelBox = CancelBox()
        let cancelQueue = LatestWorkQueue<Int, Int>(
            cancellableOperation: { val, shouldCancel in
                if val == 1 {
                    cancelBox.markStarted1()
                    for _ in 0..<250 {
                        if shouldCancel() {
                            cancelBox.markCancelled()
                            return -1
                        }
                        Thread.sleep(forTimeInterval: 0.002)
                    }
                }
                return val * 10
            },
            completion: { _, out in
                cancelBox.appendPublished(out)
            }
        )
        cancelQueue.submit(1)
        try await wait { cancelBox.started1 }
        cancelQueue.submit(2)
        try await wait { cancelBox.publishedValues.contains(20) }
        let published = cancelBox.publishedValues
        check(cancelBox.cancelledSeen && !published.contains(-1) && !published.contains(10) && published == [20],
              "LatestWorkQueue cooperates on cancellation and suppresses superseded job output")

        // Phase 1 AI 深度融合回归验证（E-H 组）
        // Test E: Smart Culling 2.0（向后兼容解码、眼部裁剪坐标变换、VNFeaturePrint 缓存往返、EXIF 时间连拍聚类）
        let legacyCullJSON = #"{"sharpnessScore":64,"exposureScore":80,"eyesClosed":false,"isBlurry":false,"faceCount":1,"overallScore":70,"semanticTags":["portrait"],"ocrText":""}"#
        let decodedLegacyCull = try JSONDecoder().decode(PhotoCullMetrics.self, from: Data(legacyCullJSON.utf8))
        check(decodedLegacyCull.sharpnessScore == 64 && decodedLegacyCull.eyeBoxes.isEmpty && decodedLegacyCull.eyeSharpnessScore == nil,
              "PhotoCullMetrics decodes legacy SmartIndex JSON safely without crashing")

        if let cropRect = SmartCullingEngine.eyeFocusCropRect(normalizedBox: [0.25, 0.60, 0.50, 0.20], imageWidth: 1000, imageHeight: 800) {
            check(Int(cropRect.minX) == 250 && Int(cropRect.minY) == 160 && Int(cropRect.width) == 500 && Int(cropRect.height) == 160,
                  "SmartCullingEngine.eyeFocusCropRect maps Vision bottom-left box to CGImage top-left pixels accurately")
        } else {
            check(false, "SmartCullingEngine.eyeFocusCropRect maps Vision bottom-left box to CGImage top-left pixels accurately")
        }

        let p1Root = out.appendingPathComponent("phase1-ai-fixtures", isDirectory: true)
        try FileManager.default.createDirectory(at: p1Root, withIntermediateDirectories: true)
        var p1Png = ExportSettings(); p1Png.format = "png"; p1Png.maxLongEdge = 0
        let sampleSharpCI = CIImage(color: CIColor(red: 0.45, green: 0.52, blue: 0.60)).cropped(to: CGRect(x: 0, y: 0, width: 256, height: 192))
        let sampleSharpURL = p1Root.appendingPathComponent("cull_cache_sample.png")
        try Engine.write(sampleSharpCI, to: sampleSharpURL, settings: p1Png)
        let sampleCG = Engine.ctx.createCGImage(sampleSharpCI, from: sampleSharpCI.extent, format: .RGBA8, colorSpace: Engine.srgb)!
        let analyzedSample = SmartCullingEngine.analyzeImage(sampleCG, captureDate: Date(timeIntervalSince1970: 1_700_000_000))
        let isolatedIdxURL = p1Root.appendingPathComponent("SmartIndexV2-test.json")
        SmartCullingEngine.putCachedResult(analyzedSample.metrics, feature: analyzedSample.feature, for: sampleSharpURL, flushImmediately: false, indexURL: isolatedIdxURL)
        check(!FileManager.default.fileExists(atPath: isolatedIdxURL.path),
              "SmartCullingEngine.putCachedResult batches writes in memory until flushDiskCache")
        SmartCullingEngine.flushDiskCache(indexURL: isolatedIdxURL)
        if let reloaded = SmartCullingEngine.cachedResult(for: sampleSharpURL, indexURL: isolatedIdxURL),
           let f0 = analyzedSample.feature, let f1 = reloaded.feature {
            var dist: Float = 99
            try? f0.computeDistance(&dist, to: f1)
            check(reloaded.metrics == analyzedSample.metrics && dist < 1e-4,
                  "SmartCullingEngine persists metrics and VNFeaturePrintObservation with exact roundtrip")
        } else {
            check(false, "SmartCullingEngine persists metrics and VNFeaturePrintObservation with exact roundtrip")
        }

        let idBurstA = UUID(), idBurstB = UUID(), idLaterC = UUID()
        let tBase = Date(timeIntervalSince1970: 1_700_001_000)
        var mA = PhotoCullMetrics(sharpnessScore: 50, exposureScore: 80, overallScore: 62)
        mA.captureTimestamp = tBase.timeIntervalSince1970
        var mB = PhotoCullMetrics(sharpnessScore: 90, exposureScore: 85, overallScore: 88)
        mB.captureTimestamp = tBase.addingTimeInterval(1.2).timeIntervalSince1970
        var mC = PhotoCullMetrics(sharpnessScore: 82, exposureScore: 82, overallScore: 82)
        mC.captureTimestamp = tBase.addingTimeInterval(120.0).timeIntervalSince1970
        // 故意乱序输入，验证 assignBurstGroups 按真实拍摄时间排序后正确聚类
        let burstGrouped = SmartCullingEngine.assignBurstGroups(entries: [
            (id: idLaterC, date: tBase.addingTimeInterval(120.0), feature: analyzedSample.feature, metrics: mC),
            (id: idBurstB, date: tBase.addingTimeInterval(1.2), feature: analyzedSample.feature, metrics: mB),
            (id: idBurstA, date: tBase, feature: analyzedSample.feature, metrics: mA)
        ])
        check(burstGrouped[idBurstA]?.burstGroupID != nil
              && burstGrouped[idBurstA]?.burstGroupID == burstGrouped[idBurstB]?.burstGroupID
              && burstGrouped[idBurstB]?.isBurstBest == true
              && burstGrouped[idBurstA]?.isBurstBest == false
              && burstGrouped[idLaterC]?.burstGroupID == nil,
              "SmartCullingEngine.assignBurstGroups clusters out-of-order EXIF bursts accurately and picks highest-rank frame")

        // E.1) 旋转不变像素坐标 EAR 与防误报闭眼决策
        let horizEyePts = [CGPoint(x: 0, y: 0), CGPoint(x: 15, y: 6), CGPoint(x: 30, y: 0), CGPoint(x: 15, y: -6)]
        let theta = Double.pi / 3.0
        let rotEyePts = horizEyePts.map { pt in
            CGPoint(
                x: CGFloat(Double(pt.x) * cos(theta) - Double(pt.y) * sin(theta) + 120.0),
                y: CGFloat(Double(pt.x) * sin(theta) + Double(pt.y) * cos(theta) + 80.0)
            )
        }
        let earHoriz = SmartCullingEngine.rotatedEyeAspectRatio(horizEyePts)
        let earRot = SmartCullingEngine.rotatedEyeAspectRatio(rotEyePts)
        let closedBoth = SmartCullingEngine.shouldFlagEyesClosed(
            leftEAR: 0.10, rightEAR: 0.10, leftWidthPx: 26, rightWidthPx: 26,
            yawAbs: 0.0, faceHeightPx: 180, imageLongEdgePx: 1600, faceAreaRatioToPrimary: 1.0, avgLandmarkPrecision: 0.008
        )
        let openOneWide = SmartCullingEngine.shouldFlagEyesClosed(
            leftEAR: 0.12, rightEAR: 0.24, leftWidthPx: 26, rightWidthPx: 26,
            yawAbs: 0.0, faceHeightPx: 180, imageLongEdgePx: 1600, faceAreaRatioToPrimary: 1.0, avgLandmarkPrecision: 0.008
        )
        let smallBgFace = SmartCullingEngine.shouldFlagEyesClosed(
            leftEAR: 0.09, rightEAR: 0.09, leftWidthPx: 18, rightWidthPx: 18,
            yawAbs: 0.0, faceHeightPx: 50, imageLongEdgePx: 1600, faceAreaRatioToPrimary: 0.20, avgLandmarkPrecision: 0.008
        )
        let largeProfileYaw = SmartCullingEngine.shouldFlagEyesClosed(
            leftEAR: 0.09, rightEAR: 0.09, leftWidthPx: 26, rightWidthPx: 26,
            yawAbs: 1.5, faceHeightPx: 180, imageLongEdgePx: 1600, faceAreaRatioToPrimary: 1.0, avgLandmarkPrecision: 0.008
        )
        let lowPrecOccluded = SmartCullingEngine.shouldFlagEyesClosed(
            leftEAR: 0.09, rightEAR: 0.09, leftWidthPx: 26, rightWidthPx: 26,
            yawAbs: 0.0, faceHeightPx: 180, imageLongEdgePx: 1600, faceAreaRatioToPrimary: 1.0, avgLandmarkPrecision: 0.050
        )
        check(abs(earHoriz.ear - earRot.ear) < 0.02
              && abs(earHoriz.widthPx - earRot.widthPx) < 0.5
              && closedBoth && !openOneWide && !smallBgFace && !largeProfileYaw && !lowPrecOccluded,
              "SmartCullingEngine rotatedEyeAspectRatio is rotation-invariant and suppresses single-eye/small-face/profile/low-precision false eye-closures")

        // E.2) 重模糊衰减清晰度（锐利图高分、高斯模糊与高反差模糊大边界被严格拦下）
        func makeSharpGridCG(size: Int) -> CGImage {
            let cs = CGColorSpaceCreateDeviceRGB()
            let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                bytesPerRow: size * 4, space: cs,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.setFillColor(red: 0.14, green: 0.22, blue: 0.48, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
            ctx.setFillColor(red: 0.92, green: 0.89, blue: 0.78, alpha: 1)
            for y in stride(from: 12, to: size - 12, by: 4) {
                for x in stride(from: 12, to: size - 12, by: 4) {
                    ctx.fill(CGRect(x: x, y: y, width: 2, height: 2))
                }
            }
            return ctx.makeImage()!
        }
        let synthSharpCG = makeSharpGridCG(size: 160)
        let synthBlurCI = CIImage(cgImage: synthSharpCG)
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 5.0])
            .cropped(to: CGRect(x: 0, y: 0, width: 160, height: 160))
        let synthBlurCG = Engine.ctx.createCGImage(synthBlurCI, from: CGRect(x: 0, y: 0, width: 160, height: 160))!

        let edgeDarkCI = CIImage(color: CIColor(red: 0.08, green: 0.08, blue: 0.08)).cropped(to: CGRect(x: 0, y: 0, width: 160, height: 160))
        let edgeLightCI = CIImage(color: CIColor(red: 0.92, green: 0.92, blue: 0.92)).cropped(to: CGRect(x: 0, y: 80, width: 160, height: 80))
        let highContrastBlurredCI = edgeLightCI.composited(over: edgeDarkCI)
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 6.0])
            .cropped(to: CGRect(x: 0, y: 0, width: 160, height: 160))
        let highContrastBlurredCG = Engine.ctx.createCGImage(highContrastBlurredCI, from: CGRect(x: 0, y: 0, width: 160, height: 160))!

        var noiseSeed: UInt64 = 123456789
        func nextNoiseU() -> Double {
            noiseSeed = noiseSeed &* 6364136223846793005 &+ 1
            return Double(noiseSeed >> 33) / Double(1 << 31)
        }
        var noiseRGBA = [UInt8](repeating: 255, count: 160 * 160 * 4)
        for i in 0..<(160 * 160) {
            let z = sqrt(-2.0 * log(max(nextNoiseU(), 1e-6))) * cos(2.0 * Double.pi * nextNoiseU())
            let v = UInt8(min(255, max(0, Int((128.0 + z * 13.0).rounded()))))
            noiseRGBA[i * 4] = v
            noiseRGBA[i * 4 + 1] = v
            noiseRGBA[i * 4 + 2] = v
        }
        let noiseCS = CGColorSpaceCreateDeviceRGB()
        let noiseCG = noiseRGBA.withUnsafeMutableBytes { ptr in
            CGContext(data: ptr.baseAddress, width: 160, height: 160, bitsPerComponent: 8, bytesPerRow: 160 * 4,
                      space: noiseCS, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
        }

        let sharpSynthRes = SmartCullingEngine.analyzeImage(synthSharpCG, captureDate: tBase)
        let blurSynthRes = SmartCullingEngine.analyzeImage(synthBlurCG, captureDate: tBase.addingTimeInterval(0.3))
        let edgeBlurRes = SmartCullingEngine.analyzeImage(highContrastBlurredCG, captureDate: tBase.addingTimeInterval(0.6))
        let noiseSynthRes = SmartCullingEngine.analyzeImage(noiseCG, captureDate: tBase.addingTimeInterval(0.9))
        check(sharpSynthRes.metrics.sharpnessScore >= 60.0
              && !sharpSynthRes.metrics.isBlurry
              && blurSynthRes.metrics.isBlurry
              && blurSynthRes.metrics.overallScore <= 48.0
              && !blurSynthRes.metrics.isBestShotCandidate
              && edgeBlurRes.metrics.isBlurry
              && edgeBlurRes.metrics.overallScore <= 48.0
              && !edgeBlurRes.metrics.isBestShotCandidate
              && noiseSynthRes.metrics.isBlurry
              && !noiseSynthRes.metrics.isBestShotCandidate,
              "SmartCullingEngine separates sharp high-frequency texture from gaussian-blurred, out-of-focus edges, and pure high-ISO noise")

        // E.2b) 低反差稀疏锐利纹理不被误杀 + 极高 ISO 纯高斯噪点（σ=25/255）仍被严格拦下
        var lowContrastPixels = [UInt8](repeating: 255, count: 160 * 160 * 4)
        for y in 0..<160 {
            for x in 0..<160 {
                let isLine = (x >= 16 && x < 144 && (x % 18) < 2) || (y >= 16 && y < 144 && (y % 18) < 2)
                let v: UInt8 = isLine ? 107 : 66
                let off = (y * 160 + x) * 4
                lowContrastPixels[off] = v
                lowContrastPixels[off + 1] = v
                lowContrastPixels[off + 2] = v
            }
        }
        let lowContrastSparseCG = lowContrastPixels.withUnsafeMutableBytes { ptr in
            CGContext(data: ptr.baseAddress, width: 160, height: 160, bitsPerComponent: 8, bytesPerRow: 160 * 4,
                      space: noiseCS, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
        }
        var hiNoiseRGBA = [UInt8](repeating: 255, count: 160 * 160 * 4)
        for i in 0..<(160 * 160) {
            let z = sqrt(-2.0 * log(max(nextNoiseU(), 1e-6))) * cos(2.0 * Double.pi * nextNoiseU())
            let v = UInt8(min(255, max(0, Int((128.0 + z * 25.0).rounded()))))
            hiNoiseRGBA[i * 4] = v
            hiNoiseRGBA[i * 4 + 1] = v
            hiNoiseRGBA[i * 4 + 2] = v
        }
        let hiNoiseCG = hiNoiseRGBA.withUnsafeMutableBytes { ptr in
            CGContext(data: ptr.baseAddress, width: 160, height: 160, bitsPerComponent: 8, bytesPerRow: 160 * 4,
                      space: noiseCS, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
        }
        let lowContrastRes = SmartCullingEngine.analyzeImage(lowContrastSparseCG, captureDate: tBase.addingTimeInterval(1.2))
        let hiNoiseRes = SmartCullingEngine.analyzeImage(hiNoiseCG, captureDate: tBase.addingTimeInterval(1.5))
        check(!lowContrastRes.metrics.isBlurry
              && lowContrastRes.metrics.sharpnessScore >= 30.0
              && hiNoiseRes.metrics.isBlurry
              && !hiNoiseRes.metrics.isBestShotCandidate,
              "SmartCullingEngine preserves low-contrast sparse sharp edges while suppressing high-ISO sigma-25 Gaussian noise")

        // E.3) 全模糊/全闭眼连拍组绝不强行标最佳，混合组严格以清晰帧胜出
        let b1ID = UUID(), b2ID = UUID(), c1ID = UUID(), c2ID = UUID(), mixSharpID = UUID(), mixSoftID = UUID()
        var mBlur1 = PhotoCullMetrics(sharpnessScore: 22, exposureScore: 95, eyesClosed: false, isBlurry: true, overallScore: 45)
        mBlur1.captureTimestamp = tBase.addingTimeInterval(10).timeIntervalSince1970
        var mBlur2 = PhotoCullMetrics(sharpnessScore: 24, exposureScore: 92, eyesClosed: false, isBlurry: true, overallScore: 46)
        mBlur2.captureTimestamp = tBase.addingTimeInterval(10.5).timeIntervalSince1970

        var mClosed1 = PhotoCullMetrics(sharpnessScore: 80, exposureScore: 95, eyesClosed: true, isBlurry: false, overallScore: 42)
        mClosed1.captureTimestamp = tBase.addingTimeInterval(50).timeIntervalSince1970
        var mClosed2 = PhotoCullMetrics(sharpnessScore: 82, exposureScore: 94, eyesClosed: true, isBlurry: false, overallScore: 42)
        mClosed2.captureTimestamp = tBase.addingTimeInterval(50.5).timeIntervalSince1970

        var mMixSharp = PhotoCullMetrics(sharpnessScore: 76, exposureScore: 75, eyesClosed: false, isBlurry: false, overallScore: 75.7)
        mMixSharp.captureTimestamp = tBase.addingTimeInterval(100).timeIntervalSince1970
        var mMixSoft = PhotoCullMetrics(sharpnessScore: 38, exposureScore: 98, eyesClosed: false, isBlurry: false, overallScore: 54.8)
        mMixSoft.captureTimestamp = tBase.addingTimeInterval(100.5).timeIntervalSince1970

        let strictBursts = SmartCullingEngine.assignBurstGroups(entries: [
            (id: b1ID, date: tBase.addingTimeInterval(10), feature: analyzedSample.feature, metrics: mBlur1),
            (id: b2ID, date: tBase.addingTimeInterval(10.5), feature: analyzedSample.feature, metrics: mBlur2),
            (id: c1ID, date: tBase.addingTimeInterval(50), feature: analyzedSample.feature, metrics: mClosed1),
            (id: c2ID, date: tBase.addingTimeInterval(50.5), feature: analyzedSample.feature, metrics: mClosed2),
            (id: mixSharpID, date: tBase.addingTimeInterval(100), feature: analyzedSample.feature, metrics: mMixSharp),
            (id: mixSoftID, date: tBase.addingTimeInterval(100.5), feature: analyzedSample.feature, metrics: mMixSoft),
        ])
        check(strictBursts[b1ID]?.burstGroupID != nil
              && strictBursts[b1ID]?.burstGroupID == strictBursts[b2ID]?.burstGroupID
              && strictBursts[b1ID]?.isBurstBest == false
              && strictBursts[b2ID]?.isBurstBest == false
              && strictBursts[c1ID]?.burstGroupID != nil
              && strictBursts[c1ID]?.burstGroupID == strictBursts[c2ID]?.burstGroupID
              && strictBursts[c1ID]?.isBurstBest == false
              && strictBursts[c2ID]?.isBurstBest == false
              && strictBursts[mixSharpID]?.isBurstBest == true
              && strictBursts[mixSoftID]?.isBurstBest == false,
              "SmartCullingEngine never marks all-blurry/all-closed burst groups as best and prioritizes sharp frame over overexposed soft frame")

        // Test F: EXIF 感知 AutoTone 与 AI 批量智能初修
        let darkNeutralCI = CIImage(color: CIColor(red: 0.14, green: 0.15, blue: 0.17)).cropped(to: CGRect(x: 0, y: 0, width: 320, height: 240))
        let solNoExif = AutoTone.analyze(darkNeutralCI, params: EditParams(), scene: nil)
        let solLowISO = AutoTone.analyze(darkNeutralCI, params: EditParams(), scene: nil, exif: PhotoEXIFHints(iso: 100))
        let solHighISO = AutoTone.analyze(darkNeutralCI, params: EditParams(), scene: nil, exif: PhotoEXIFHints(iso: 6400))
        check(solNoExif.aiDenoise == 0 && solLowISO.aiDenoise == 0 && solHighISO.aiDenoise > 30 && solHighISO.denoise == 0,
              "AutoTone.analyze applies EXIF high-ISO linear aiDenoise while leaving low-ISO and nil-EXIF untouched")

        let batchAutoDir = p1Root.appendingPathComponent("batch-auto", isDirectory: true)
        try FileManager.default.createDirectory(at: batchAutoDir, withIntermediateDirectories: true)
        let dark1URL = batchAutoDir.appendingPathComponent("dark_01.png")
        let dark2URL = batchAutoDir.appendingPathComponent("dark_02.png")
        try Engine.write(darkNeutralCI, to: dark1URL, settings: p1Png)
        try Engine.write(darkNeutralCI, to: dark2URL, settings: p1Png)
        let aiBatchState = AppState()
        aiBatchState.openFolder(batchAutoDir)
        try await wait { aiBatchState.items.count == 2 && !aiBatchState.folderLoading && !aiBatchState.previewing }
        let autoTargets = aiBatchState.items.map { SyncTarget($0.url, copyID: $0.virtualCopyID, cameraModel: $0.cameraModel) }
        await aiBatchState.batchAutoDevelop(targets: autoTargets, adaptiveMasks: false, strength: 1.0)
        let scAuto1 = SidecarStore.load(for: dark1URL)
        let scAuto2 = SidecarStore.load(for: dark2URL)
        check(scAuto1 != nil && scAuto2 != nil
              && (scAuto1?.params.exposure ?? 0) > 0.1
              && (scAuto2?.params.exposure ?? 0) > 0.1
              && scAuto1?.snapshots.last?.name == "AI 批量初修前"
              && scAuto2?.snapshots.last?.name == "AI 批量初修前",
              "AppState.batchAutoDevelop develops photos concurrently and writes recovery snapshots")

        // Test G: 以基准参考图 AI 批量统色
        let batchMatchDir = p1Root.appendingPathComponent("batch-match", isDirectory: true)
        try FileManager.default.createDirectory(at: batchMatchDir, withIntermediateDirectories: true)
        let warmRefCI = CIImage(color: CIColor(red: 0.72, green: 0.56, blue: 0.36)).cropped(to: CGRect(x: 0, y: 0, width: 320, height: 240))
        let coolTargetCI = CIImage(color: CIColor(red: 0.22, green: 0.30, blue: 0.44)).cropped(to: CGRect(x: 0, y: 0, width: 320, height: 240))
        let refMatchURL = batchMatchDir.appendingPathComponent("01_ref_warm.png")
        let tgtMatch1URL = batchMatchDir.appendingPathComponent("02_cool_a.png")
        let tgtMatch2URL = batchMatchDir.appendingPathComponent("03_cool_b.png")
        try Engine.write(warmRefCI, to: refMatchURL, settings: p1Png)
        try Engine.write(coolTargetCI, to: tgtMatch1URL, settings: p1Png)
        try Engine.write(coolTargetCI, to: tgtMatch2URL, settings: p1Png)
        let matchState = AppState()
        matchState.openFolder(batchMatchDir)
        try await wait { matchState.items.count == 3 && !matchState.folderLoading && !matchState.previewing }
        let matchTargets = [SyncTarget(tgtMatch1URL), SyncTarget(tgtMatch2URL)]
        await matchState.batchAIMatch(referenceURL: refMatchURL, targets: matchTargets, options: ColorMatchOptions())
        let scMatch1 = SidecarStore.load(for: tgtMatch1URL)
        let scMatch2 = SidecarStore.load(for: tgtMatch2URL)
        check(scMatch1 != nil && scMatch2 != nil
              && (scMatch1?.params.exposure ?? 0) > 0.1
              && (scMatch1?.params.temperature ?? 0) > 5.0
              && scMatch1?.snapshots.last?.name == "AI 统色前"
              && scMatch2?.snapshots.last?.name == "AI 统色前",
              "AppState.batchAIMatch aligns multiple target photos toward reference tone/color with recovery snapshots")

        // Test H: Local AI Style Profile（本地学习个人风格档案、特征匹配、曝光自适应迁移与批量初修）
        let styleTrainDir = p1Root.appendingPathComponent("style-train", isDirectory: true)
        let styleProfileDir = p1Root.appendingPathComponent("style-profiles", isDirectory: true)
        try FileManager.default.createDirectory(at: styleTrainDir, withIntermediateDirectories: true)
        let exWarm1URL = styleTrainDir.appendingPathComponent("ex_warm_1.png")
        let exWarm2URL = styleTrainDir.appendingPathComponent("ex_warm_2.png")
        let exCool1URL = styleTrainDir.appendingPathComponent("ex_cool_1.png")
        try Engine.write(CIImage(color: CIColor(red: 0.42, green: 0.36, blue: 0.30)).cropped(to: CGRect(x: 0, y: 0, width: 256, height: 192)), to: exWarm1URL, settings: p1Png)
        try Engine.write(CIImage(color: CIColor(red: 0.46, green: 0.38, blue: 0.32)).cropped(to: CGRect(x: 0, y: 0, width: 256, height: 192)), to: exWarm2URL, settings: p1Png)
        try Engine.write(CIImage(color: CIColor(red: 0.18, green: 0.32, blue: 0.56)).cropped(to: CGRect(x: 0, y: 0, width: 256, height: 192)), to: exCool1URL, settings: p1Png)

        var warmLook = EditParams()
        warmLook.exposure = 0.25; warmLook.contrast = 26; warmLook.temperature = 18; warmLook.grain = 24
        warmLook.gradeHigh = ColorGrade(hue: 40, sat: 18)
        warmLook.lumaCurve = ToneCurve(points: [[0, 0.03], [0.25, 0.27], [0.5, 0.56], [0.75, 0.80], [1, 0.98]])
        var coolLook = EditParams()
        coolLook.exposure = -0.20; coolLook.contrast = -10; coolLook.temperature = -22; coolLook.grain = 4

        let trainedProfile = await PersonalStyleEngine.trainProfile(
            name: "测试电影暖调",
            from: [
                (url: exWarm1URL, params: warmLook, exif: PhotoEXIFHints(iso: 200)),
                (url: exWarm2URL, params: warmLook, exif: PhotoEXIFHints(iso: 400)),
                (url: exCool1URL, params: coolLook, exif: PhotoEXIFHints(iso: 100))
            ],
            sourceFolderName: "style-train"
        )
        try PersonalStyleEngine.saveProfile(trainedProfile, in: styleProfileDir)
        let listedProfiles = PersonalStyleEngine.listProfiles(in: styleProfileDir)
        check(listedProfiles.count == 1 && listedProfiles[0].sampleCount == 3 && listedProfiles[0].name == "测试电影暖调",
              "PersonalStyleEngine trains, saves and reloads local style profiles cleanly")

        let darkWarmTestCI = CIImage(color: CIColor(red: 0.16, green: 0.13, blue: 0.11)).cropped(to: CGRect(x: 0, y: 0, width: 256, height: 192))
        let styleZero = PersonalStyleEngine.apply(profile: trainedProfile, to: darkWarmTestCI, base: EditParams(), strength: 0.0)
        let styleFull = PersonalStyleEngine.apply(profile: trainedProfile, to: darkWarmTestCI, base: EditParams(), exif: PhotoEXIFHints(iso: 3200), strength: 1.0)
        check(styleZero.params == EditParams()
              && styleFull.params.exposure > 0.35
              && styleFull.params.contrast > 10
              && styleFull.params.grain > 10
              && styleFull.params.aiDenoise >= 25
              && styleFull.matchedExemplarNames.first?.hasPrefix("ex_warm") == true,
              "PersonalStyleEngine ranks matching exemplars, adapts dark input exposure toward target, honors EXIF high-ISO denoise, and keeps strength=0 identity")

        let styleBatchDir = p1Root.appendingPathComponent("style-batch", isDirectory: true)
        try FileManager.default.createDirectory(at: styleBatchDir, withIntermediateDirectories: true)
        let sbURL = styleBatchDir.appendingPathComponent("new_shot.png")
        try Engine.write(darkWarmTestCI, to: sbURL, settings: p1Png)
        let styleState = AppState()
        styleState.openFolder(styleBatchDir)
        try await wait { styleState.items.count == 1 && !styleState.folderLoading && !styleState.previewing }
        await styleState.batchApplyStyleProfile(trainedProfile, targets: [SyncTarget(sbURL)], strength: 1.0)
        let scStyle = SidecarStore.load(for: sbURL)
        check(scStyle != nil && (scStyle?.params.exposure ?? 0) > 0.35 && scStyle?.snapshots.last?.name == "AI 个人风格初修前",
              "AppState.batchApplyStyleProfile applies personal style profile and records recovery snapshot")

        // Test I: 预览状态机收敛 (LatestWorkQueue.onIdle)、colorMatchSource 应用主图调色与尺寸上限、source==nil 同步恢复预览
        final class IdleCounter: @unchecked Sendable {
            private let lock = NSLock()
            private var _count = 0
            func inc() { lock.lock(); _count += 1; lock.unlock() }
            var count: Int { lock.lock(); defer { lock.unlock() }; return _count }
        }
        let normalIdle = IdleCounter()
        let qNormal = LatestWorkQueue<Int, Int>(
            operation: { $0 + 1 },
            completion: { _, _ in },
            onIdle: { normalIdle.inc() }
        )
        qNormal.submit(5)
        try await wait { normalIdle.count == 1 && !qNormal.isRunning }

        let cancelIdle = IdleCounter()
        let cancelStarted = IdleCounter()
        let qInvalidate = LatestWorkQueue<Int, Int>(
            cancellableOperation: { _, shouldCancel in
                cancelStarted.inc()
                for _ in 0..<250 {
                    if shouldCancel() { return -1 }
                    Thread.sleep(forTimeInterval: 0.002)
                }
                return 1
            },
            completion: { _, _ in },
            onIdle: { cancelIdle.inc() }
        )
        qInvalidate.submit(1)
        try await wait { cancelStarted.count == 1 }
        qInvalidate.invalidate()
        try await wait { cancelIdle.count == 1 && !qInvalidate.isRunning }
        check(normalIdle.count == 1 && cancelIdle.count == 1,
              "LatestWorkQueue invokes onIdle reliably after completion and invalidate cancellation")

        let matchHiResURL = p1Root.appendingPathComponent("master_colormatch_1600.png")
        let matchHiResCI = CIImage(color: CIColor(red: 0.30, green: 0.30, blue: 0.30)).cropped(to: CGRect(x: 0, y: 0, width: 1600, height: 1200))
        try Engine.write(matchHiResCI, to: matchHiResURL, settings: p1Png)
        let neutralMatchCI = AppState.colorMatchSource(matchHiResURL, copyID: nil)

        var masterEditedParams = EditParams()
        masterEditedParams.exposure = 1.8
        masterEditedParams.temperature = 40
        try SidecarStore.write(Sidecar(params: masterEditedParams), for: matchHiResURL)
        let editedMatchCI = AppState.colorMatchSource(matchHiResURL, copyID: nil)

        func meanRedPixel(_ ci: CIImage?) -> Double {
            guard let ci else { return -1 }
            var px = [UInt8](repeating: 0, count: 4)
            let samplePt = CGRect(x: max(ci.extent.minX, ci.extent.midX), y: max(ci.extent.minY, ci.extent.midY), width: 1, height: 1)
            Engine.ctx.render(ci, toBitmap: &px, rowBytes: 4, bounds: samplePt, format: .RGBA8, colorSpace: Engine.srgb)
            return Double(px[0]) / 255.0
        }
        let neutralMaxEdge = max(neutralMatchCI?.extent.width ?? 9999, neutralMatchCI?.extent.height ?? 9999)
        let editedMaxEdge = max(editedMatchCI?.extent.width ?? 9999, editedMatchCI?.extent.height ?? 9999)
        let neutralR = meanRedPixel(neutralMatchCI)
        let editedR = meanRedPixel(editedMatchCI)
        check(neutralMatchCI != nil && editedMatchCI != nil
              && neutralMaxEdge <= 1200.5 && editedMaxEdge <= 1200.5
              && editedR > neutralR + 0.15,
              "AppState.colorMatchSource applies master EditParams at capped 1200px resolution instead of ignoring edits or decoding full-res")

        let deferredDir = p1Root.appendingPathComponent("deferred-refresh", isDirectory: true)
        try FileManager.default.createDirectory(at: deferredDir, withIntermediateDirectories: true)
        let deferredPhotoURL = deferredDir.appendingPathComponent("shot.png")
        try Engine.write(darkWarmTestCI, to: deferredPhotoURL, settings: p1Png)
        let refreshState = AppState()
        refreshState.openFolder(deferredDir)
        try await wait { refreshState.items.count == 1 && !refreshState.folderLoading && refreshState.source != nil && !refreshState.previewing }

        let oldRev = refreshState.previewFrame?.key.revision ?? 0
        refreshState.source = nil
        var syncedParams = EditParams(); syncedParams.exposure = 0.8
        let syncedSidecar = Sidecar(params: syncedParams)
        try SidecarStore.write(syncedSidecar, for: deferredPhotoURL)
        refreshState.refreshSynchronizedRecord(syncedSidecar, updateCurrent: true)
        try await wait {
            refreshState.source != nil
                && (refreshState.previewFrame?.key.revision ?? 0) > oldRev
                && !refreshState.previewing
        }
        check(abs(refreshState.params.exposure - 0.8) < 1e-6
              && refreshState.source != nil
              && (refreshState.previewFrame?.key.revision ?? 0) > oldRev
              && !refreshState.previewing,
              "AppState.refreshSynchronizedRecord triggers source reload when source is nil and settles previewing back to false")

        // Test J: 异步批量 SmartIndex 指标匹配、浏览模式跳过冷重型 Pass 2 以及串行 MultiView 队列与切换目录清理
        let batchCacheHits = SmartCullingEngine.cachedMetricsBatch(for: [(id: idBurstA, url: sampleSharpURL)], indexURL: isolatedIdxURL)
        var expectedBatchMetrics = analyzedSample.metrics
        expectedBatchMetrics.sourceIdentity = OrganizeDirectoryIdentity.fileID(sampleSharpURL)
        check(batchCacheHits[idBurstA] == expectedBatchMetrics && expectedBatchMetrics.sourceIdentity != nil,
              "SmartCullingEngine.cachedMetricsBatch reads SmartIndex metrics without main-thread VNFeaturePrint unarchiving")

        let browseNeuralDir = p1Root.appendingPathComponent("browse-defer-heavy", isDirectory: true)
        let otherEmptyDir = p1Root.appendingPathComponent("browse-other-empty", isDirectory: true)
        try FileManager.default.createDirectory(at: browseNeuralDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: otherEmptyDir, withIntermediateDirectories: true)
        let bnURL0 = browseNeuralDir.appendingPathComponent("shot0.png")
        let bnURL1 = browseNeuralDir.appendingPathComponent("shot1.png")
        let bnURL2 = browseNeuralDir.appendingPathComponent("shot2.png")
        try Engine.write(darkWarmTestCI, to: bnURL0, settings: p1Png)
        try Engine.write(darkWarmTestCI, to: bnURL1, settings: p1Png)
        try Engine.write(darkWarmTestCI, to: bnURL2, settings: p1Png)

        var heavyParams = EditParams()
        heavyParams.aiDenoise = 35
        for k in 0..<3 {
            var sp = RetouchSpot()
            sp.mode = .heal
            sp.points = [[0.25 + Double(k) * 0.15, 0.45]]
            sp.sourceX = 0.70; sp.sourceY = 0.70
            heavyParams.retouchSpots.append(sp)
        }
        try SidecarStore.write(Sidecar(params: heavyParams), for: bnURL0)
        try SidecarStore.write(Sidecar(params: heavyParams), for: bnURL1)
        try SidecarStore.write(Sidecar(params: heavyParams), for: bnURL2)

        let browseSession = WorkspaceSessionState(persist: false)
        browseSession.mode = .browse
        let browseState = AppState()
        browseState.workspaceSession = browseSession
        let rendersBeforeBrowse = browseState.workMetrics.snapshot["render"] ?? 0
        browseState.openFolder(browseNeuralDir)
        try await wait { browseState.items.count == 3 && !browseState.folderLoading && browseState.preview != nil && !browseState.previewing }
        try await Task.sleep(nanoseconds: 80_000_000)
        let rendersAfterBrowse = browseState.workMetrics.snapshot["render"] ?? 0
        check((rendersAfterBrowse - rendersBeforeBrowse) == 1 && !browseState.previewing,
              "Browse mode renders heavy-op photo once via fast pass and suppresses background Pass 2 stall")

        browseSession.mode = .edit
        browseState.upgradeDeferredNeuralPreviewIfNeeded()
        try await wait { !browseState.previewing && (browseState.workMetrics.snapshot["render"] ?? 0) > rendersAfterBrowse }
        check((browseState.workMetrics.snapshot["render"] ?? 0) == rendersAfterBrowse + 1,
              "Switching from Browse to Edit upgrades deferred neural preview on demand")

        let item1 = browseState.items[1]
        let item2 = browseState.items[2]
        browseState.ensureMultiViewFrame(for: item1)
        browseState.ensureMultiViewFrame(for: item2)
        try await wait {
            browseState.multiViewFrames[item1.id] != nil && browseState.multiViewFrames[item2.id] != nil
        }
        let multiViewRenderedOK = browseState.multiViewFrames[item1.id] != nil && browseState.multiViewFrames[item2.id] != nil

        browseState.openFolder(otherEmptyDir)
        try await wait { !browseState.folderLoading && browseState.items.isEmpty }
        check(multiViewRenderedOK && browseState.multiViewFrames.isEmpty && browseState.multiViewFailedIDs.isEmpty,
              "AppState serial MultiView queue renders queued neighbors and resets cleanly on folder switch")

        // Test K: batchAutoDevelop 幂等不叠加、非 RAW 高 ISO 不强加 aiDenoise、外部同步后滑杆编辑状态机保持可用
        let solNonRawISO = AutoTone.analyze(darkNeutralCI, params: EditParams(), scene: nil, exif: PhotoEXIFHints(iso: 3200, isRAW: false))
        let solRawISO6400 = AutoTone.analyze(darkNeutralCI, params: EditParams(), scene: nil, exif: PhotoEXIFHints(iso: 6400, isRAW: true))
        check(solNonRawISO.aiDenoise == 0 && solRawISO6400.aiDenoise > 30,
              "AutoTone restricts automatic high-ISO aiDenoise to RAW files rather than camera-denoised HEIF/JPEG")

        let staleToken = aiBatchState.parameterEdits.begin()
        await aiBatchState.batchAutoDevelop(targets: autoTargets, adaptiveMasks: false, strength: 1.0)
        try await wait { !aiBatchState.previewing && !aiBatchState.syncRunning }
        let afterSecondRun1 = SidecarStore.load(for: dark1URL)?.params
        let afterSecondRun2 = SidecarStore.load(for: dark2URL)?.params
        let tokenInvalidated = !aiBatchState.parameterEdits.valid(staleToken)
        let idempotentOK = afterSecondRun1 == scAuto1?.params
            && afterSecondRun2 == scAuto2?.params

        let beforeDragExposure = aiBatchState.params.exposure
        let syncStaleToken = aiBatchState.parameterEdits.begin()
        var extSynced = Sidecar(params: aiBatchState.params)
        extSynced.params.exposure = beforeDragExposure + 0.15
        aiBatchState.refreshSynchronizedRecord(extSynced, updateCurrent: true)
        let syncInvalidated = !aiBatchState.parameterEdits.valid(syncStaleToken)
        let syncedExposure = aiBatchState.params.exposure

        aiBatchState.beginInteractiveEdit()
        let newTok = aiBatchState.parameterEdits.begin()
        aiBatchState.set(\.exposure, syncedExposure + 0.35)
        let commitNewOK = aiBatchState.parameterEdits.complete(newTok)
        aiBatchState.endInteractiveEdit()
        aiBatchState.endEdit()
        try await wait { !aiBatchState.previewing }
        check(tokenInvalidated && idempotentOK && syncInvalidated && commitNewOK
              && abs(aiBatchState.params.exposure - (syncedExposure + 0.35)) < 1e-6
              && !aiBatchState.previewing,
              "AppState.batchAutoDevelop is idempotent on repeat runs and leaves ParameterEditCoordinator ready for slider edits")

        // Test L: Phase 2A 纯 Swift 神经个人风格引擎（v2 空间特征、Ridge/MLP 训练、持久化一致、增量追加与 v1 JSON 兼容）
        // 1) v2 空间网格与中心/四周逆光光比特征提取
        let brightBorder = CIImage(color: CIColor(red: 0.90, green: 0.90, blue: 0.88)).cropped(to: CGRect(x: 0, y: 0, width: 256, height: 192))
        let darkSubject = CIImage(color: CIColor(red: 0.12, green: 0.10, blue: 0.09)).cropped(to: CGRect(x: 64, y: 48, width: 128, height: 96))
        let backlitSynthCI = darkSubject.composited(over: brightBorder).cropped(to: CGRect(x: 0, y: 0, width: 256, height: 192))
        let backlitFeat = PersonalStyleEngine.extractFeature(from: backlitSynthCI, exif: PhotoEXIFHints(iso: 200, focalLength: 50, isRAW: true))
        check(backlitFeat.spatialGridLab.count == 27
              && backlitFeat.centerBorderLumaDiff < -0.15
              && backlitFeat.denseEmbedding.count == 128,
              "PhotoStyleFeature v2 captures 3x3 spatial OKLab grid, negative centerBorderLumaDiff on backlit scene, and 128-D dense embedding")

        // 2) 生成 60 张多样亮度/色温样片与非线性风格规则（测试 Ridge/MLP 分档、增量追加、序列化往返与 OOD 门控）
        let neuralStyleDir = p1Root.appendingPathComponent("style-neural-samples", isDirectory: true)
        let neuralProfileDir = p1Root.appendingPathComponent("style-neural-profiles", isDirectory: true)
        try FileManager.default.createDirectory(at: neuralStyleDir, withIntermediateDirectories: true)
        var synthSamples: [(url: URL, params: EditParams, exif: PhotoEXIFHints?)] = []
        for idx in 0..<60 {
            let t = Double(idx) / 59.0
            let lumaBase = 0.14 + 0.64 * ((Double((idx * 17) % 60)) / 59.0)
            let warmShift = (((idx * 23) % 41) - 20)
            let r = min(max(lumaBase + Double(warmShift) * 0.004, 0.05), 0.95)
            let g = min(max(lumaBase, 0.05), 0.95)
            let b = min(max(lumaBase - Double(warmShift) * 0.004, 0.05), 0.95)
            let bgCI = CIImage(color: CIColor(red: r, green: g, blue: b)).cropped(to: CGRect(x: 0, y: 0, width: 256, height: 192))
            let patchColor = CIColor(red: min(r + 0.12, 0.98), green: max(g - 0.05, 0.04), blue: min(b + 0.08, 0.96))
            let patchW = 48.0 + 36.0 * t
            let patchCI = CIImage(color: patchColor).cropped(to: CGRect(x: 40, y: 36, width: patchW, height: 84))
            let sampleCI = patchCI.composited(over: bgCI).cropped(to: CGRect(x: 0, y: 0, width: 256, height: 192))
            let sampleURL = neuralStyleDir.appendingPathComponent(String(format: "s_%02d.png", idx))
            try Engine.write(sampleCI, to: sampleURL, settings: p1Png)

            var sp = EditParams()
            sp.exposure = (0.42 - lumaBase) * 2.1
            sp.temperature = Double(-warmShift) * 0.75 + 8.0
            sp.contrast = lumaBase < 0.35 ? 24.0 : 12.0
            sp.shadows = lumaBase < 0.35 ? 36.0 : 8.0
            sp.highlights = lumaBase > 0.55 ? -38.0 : -12.0
            sp.vibrance = 16.0
            sp.gradeHigh = ColorGrade(hue: 42, sat: 14)
            sp.lumaCurve = ToneCurve(points: [[0, 0.02], [0.25, 0.27], [0.5, 0.54], [0.75, 0.78], [1, 0.99]])
            synthSamples.append((url: sampleURL, params: sp, exif: PhotoEXIFHints(iso: 400, isRAW: true)))
        }

        // 2a) 5 张起步 -> .knnAnchored，再追加 15 张 -> 20 张升级 .ridgeResidual
        let prof5 = await PersonalStyleEngine.trainProfile(name: "渐进测试", from: Array(synthSamples.prefix(5)))
        let prof20 = await PersonalStyleEngine.appendSamples(to: prof5, adding: Array(synthSamples[5..<20]))
        check(prof5.effectiveModelKind == .knnAnchored
              && prof20.id == prof5.id
              && prof20.sampleCount == 20
              && prof20.effectiveModelKind == .ridgeResidual,
              "PersonalStyleEngine transitions cleanly from k-NN (5 samples) to Ridge (20 samples) via appendSamples")

        // 2b) 60 张全量训练 + 验证集精度对比 + 序列化往返 + 强度=0 恒等 + OOD 门控
        let prof60 = await PersonalStyleEngine.trainProfile(name: "神经网络60", from: synthSamples)
        try PersonalStyleEngine.saveProfile(prof60, in: neuralProfileDir)
        let reloaded60 = PersonalStyleEngine.listProfiles(in: neuralProfileDir).first { $0.id == prof60.id }
        let m60 = prof60.trainingMetrics
        check(reloaded60 != nil
              && reloaded60?.neuralModel != nil
              && m60 != nil
              && (m60?.valCount ?? 0) >= 10
              && (m60?.valWeightedLoss ?? 99) <= (m60?.knnBaselineLoss ?? 0) + 0.02
              && (prof60.effectiveModelKind == .mlpResidual || prof60.effectiveModelKind == .ridgeResidual),
              "PersonalStyleEngine trains 60-sample neural residual model with held-out validation gate and roundtrips F16 weights")

        let darkProbeCI = CIImage(color: CIColor(red: 0.14, green: 0.14, blue: 0.14)).cropped(to: CGRect(x: 0, y: 0, width: 256, height: 192))
        let resOrig60 = PersonalStyleEngine.apply(profile: prof60, to: darkProbeCI, base: EditParams(), strength: 1.0)
        let resReload60 = PersonalStyleEngine.apply(profile: reloaded60!, to: darkProbeCI, base: EditParams(), strength: 1.0)
        let resZero60 = PersonalStyleEngine.apply(profile: prof60, to: darkProbeCI, base: EditParams(), strength: 0.0)
        let oodNeonCI = CIImage(color: CIColor(red: 0.02, green: 0.99, blue: 0.95)).cropped(to: CGRect(x: 0, y: 0, width: 256, height: 192))
        let resOOD = PersonalStyleEngine.apply(profile: prof60, to: oodNeonCI, base: EditParams(), exif: PhotoEXIFHints(iso: 25600, focalLength: 600, isRAW: false), strength: 1.0)
        check(abs(resOrig60.params.exposure - resReload60.params.exposure) < 1e-3
              && resZero60.params == EditParams()
              && resOrig60.params.exposure > 0.25
              && resOrig60.engineKind != .knnAnchored
              && resOOD.confidenceGate < 0.95,
              "PersonalStyleNeuralTrainer predicts accurately after reload, respects strength=0 identity, and attenuates confidence gate on OOD input")

        // 2c) 256-D AestheticBase 语义嵌入投影、331 维融合训练与旧版 203 维档案推理隔离、k-NN 语义相似度
        let synthAesEmb: [Float] = (0..<256).map { i in
            sin(Float(i + 1) * 0.17) + 0.4 * cos(Float(i + 1) * 0.09)
        }
        let invertedAesEmb = synthAesEmb.map { -$0 }
        var featNoAes = backlitFeat
        featNoAes.baseAestheticEmbedding = nil
        var featWithAes = backlitFeat
        featWithAes.baseAestheticEmbedding = synthAesEmb
        var featOppositeAes = backlitFeat
        featOppositeAes.baseAestheticEmbedding = invertedAesEmb

        let vec203 = PersonalStyleFeatureVectorizer.vectorize(featWithAes, targetDim: 203)
        let vec331WithAes = PersonalStyleFeatureVectorizer.vectorize(featWithAes, targetDim: 331)
        let vec331NoAes = PersonalStyleFeatureVectorizer.vectorize(featNoAes, targetDim: 331)
        let tailWithAesNorm = sqrt(vec331WithAes.suffix(128).reduce(Float(0)) { $0 + $1 * $1 })
        let tailNoAesMax = vec331NoAes.suffix(128).map { abs($0) }.max() ?? 1
        check(vec203.count == 203
              && vec331WithAes.count == 331
              && vec331NoAes.count == 331
              && abs(tailWithAesNorm - 1.0) < 1e-4
              && tailNoAesMax < 1e-6,
              "PersonalStyleFeatureVectorizer preserves 203-D legacy layout and L2-normalized 128-D Rademacher aesthetic tail for 331-D")

        let simSameAes = PersonalStyleEngine.similarity(featWithAes, featWithAes)
        let simOppAes = PersonalStyleEngine.similarity(featWithAes, featOppositeAes)
        check(simSameAes > simOppAes + 0.15,
              "PersonalStyleEngine.similarity scores matching baseAestheticEmbedding strictly above inverted embedding")

        let aesExemplars: [PersonalStyleExemplar] = (0..<16).map { idx in
            var f = featNoAes
            let phase = Float(idx + 1) * 0.21
            f.baseAestheticEmbedding = (0..<256).map { k in sin(Float(k + 1) * 0.13 + phase) }
            f.baseAestheticParams = Array(repeating: Float(0), count: 52)
            var p = EditParams()
            p.exposure = Double(idx % 5) * 0.12 - 0.24
            p.temperature = Double(idx % 3 - 1) * 6.0
            p.contrast = 10.0 + Double(idx) * 0.5
            return PersonalStyleExemplar(
                fileName: "aes_\(idx).png",
                sceneRaw: "portrait",
                feature: f,
                targetSummary: StyleTargetSummary(targetMedianLuma: 0.48, targetMeanA: 0.0, targetMeanB: 0.01, targetSkinLuma: nil),
                params: p
            )
        }
        let trained331 = PersonalStyleNeuralTrainer.train(exemplars: aesExemplars)
        var legacyCompatibleOK = true
        if let legacyModel = prof60.neuralModel, legacyModel.featureDim == 203 {
            let pWithout = PersonalStyleNeuralTrainer.predict(model: legacyModel, feature: featNoAes, base: EditParams())
            let pWith = PersonalStyleNeuralTrainer.predict(model: legacyModel, feature: featWithAes, base: EditParams())
            legacyCompatibleOK = abs(pWithout.params.exposure - pWith.params.exposure) < 1e-5
                && abs(pWithout.params.temperature - pWith.params.temperature) < 1e-5
        }
        check(trained331.model?.featureDim == 331
              && trained331.model?.basePredictorID == "coreml-aesthetic-base-v1"
              && legacyCompatibleOK,
              "PersonalStyleNeuralTrainer trains 331-D fusion model when aesthetic embeddings exist and keeps 203-D legacy inference isolated")

        // 3) 旧版 v1 个人风格 JSON 向后兼容性
        let v1JSON = """
        {
          "id": "11111111-2222-3333-4444-555555555555",
          "name": "LegacyV1",
          "createdAt": "2026-10-01T00:00:00Z",
          "updatedAt": "2026-10-01T00:00:00Z",
          "sourceFolderName": "old-folder",
          "exemplars": [
            {
              "id": "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
              "fileName": "old.png",
              "sceneRaw": "portrait",
              "feature": {
                "lumaBins": [0.1,0.1,0.1,0.1,0.1,0.1,0.1,0.1,0.05,0.05,0.05,0.05],
                "quantiles": [0.05,0.20,0.40,0.65,0.90],
                "meanLab": [0.45,0.01,0.02],
                "shadowLab": [0.25,0.0,0.0],
                "highLab": [0.80,0.0,0.0],
                "meanChroma": 0.04,
                "skinShare": 0.12,
                "skinLab": [0.62,0.05,0.06],
                "sceneRaw": "portrait",
                "faceCount": 1,
                "logISO": 1.0,
                "visualEmbedding": [10, -20, 30, 40]
              },
              "targetSummary": {
                "targetMedianLuma": 0.50,
                "targetMeanA": 0.0,
                "targetMeanB": 0.02
              },
              "params": {}
            }
          ]
        }
        """.data(using: .utf8)!
        let decoderV1 = JSONDecoder()
        decoderV1.dateDecodingStrategy = .iso8601
        let decodedV1 = try? decoderV1.decode(PersonalStyleProfile.self, from: v1JSON)
        let appliedV1 = decodedV1.map { PersonalStyleEngine.apply(profile: $0, to: darkProbeCI, base: EditParams(), strength: 1.0) }
        check(decodedV1 != nil
              && decodedV1?.effectiveModelKind == .knnAnchored
              && appliedV1 != nil
              && (appliedV1?.params.exposure ?? 0) > 0.1,
              "Legacy v1 PersonalStyleProfile JSON decodes seamlessly and applies anchored k-NN without crashing")

        // Test M: Phase 2B 通用审美底座张量提取、52 维参数解码、AIModelHub 槽位与优雅回退
        let aesInputs = NeuralAestheticEngine.extractInputs(from: backlitSynthCI, exif: PhotoEXIFHints(iso: 400, isRAW: true))
        let histSum = aesInputs.aux48.prefix(12).reduce(0, +)
        check(aesInputs.rgbPlanar256.count == 3 * 256 * 256
              && aesInputs.aux48.count == 48
              && aesInputs.aux48.allSatisfy(\.isFinite)
              && abs(histSum - 1.0) < 1e-3
              && aesInputs.aux48[40] < -0.15
              && aesInputs.aux48[47] == 1.0,
              "NeuralAestheticEngine extracts exact 256x256 RGB and 48-D auxiliary tensor aligned with PyTorch pipeline")

        var mockP52 = [Float](repeating: 0, count: 52)
        mockP52[0] = 0.65          // exposure
        mockP52[1] = -14.0         // temperature
        mockP52[3] = 22.0          // contrast
        mockP52[7] = 30.0          // shadows
        mockP52[12] = 0.04; mockP52[13] = 0.28; mockP52[14] = 0.55; mockP52[15] = 0.50; mockP52[16] = 0.96 // 故意让第4点倒挂检验单调夹紧
        mockP52[23] = 0.0; mockP52[24] = 20.0; mockP52[25] = 5.0 // high grade 90 deg sat=20 lum=5
        mockP52[26] = 62.0         // gradeBlend
        mockP52[28] = 12.0; mockP52[29] = -18.0; mockP52[30] = 9.0 // red HSL
        let decoded52 = NeuralAestheticEngine.decodeParams52(mockP52, onto: EditParams())
        check(abs(decoded52.exposure - 0.65) < 1e-4
              && abs(decoded52.temperature + 14.0) < 1e-4
              && abs(decoded52.contrast - 22.0) < 1e-4
              && decoded52.lumaCurve.value(at: 0.75) >= decoded52.lumaCurve.value(at: 0.5)
              && abs(decoded52.gradeHigh.hue - 90.0) < 0.5
              && abs(decoded52.gradeHigh.sat - 20.0) < 0.5
              && abs(decoded52.hsl[0].sat + 18.0) < 1e-4,
              "NeuralAestheticEngine.decodeParams52 restores sliders, monotonic curve, Cartesian color grading, and HSL")

        let aesSlot = AIModelHub.shared.slots.first { $0.slot == .aestheticBase }
        var cachedFeat = backlitFeat
        cachedFeat.baseAestheticParams = mockP52
        let corePredictor = CoreMLAestheticBasePredictor()
        let predWithCache = corePredictor.predictBase(feature: cachedFeat, anchor: PhotometricAnchor.build(from: []))
        let predWithoutCache = corePredictor.predictBase(feature: backlitFeat, anchor: PhotometricAnchor(targetMedianLuma: 0.50, targetMeanA: 0, targetMeanB: 0, targetSkinLuma: nil))
        let unbundledResult = NeuralAestheticEngine.shared.isModelInstalled
            ? true
            : (NeuralAestheticEngine.shared.predict(for: darkProbeCI, base: EditParams()) == nil)
        check(aesSlot != nil
              && AIModelSlot.aestheticBase.supportsRemoteDownload == false
              && AIModelSlot.aestheticBase.installScriptCommand == nil
              && abs(predWithCache.exposure - 0.65) < 1e-4
              && abs(predWithoutCache.exposure) > 0.05
              && unbundledResult,
              "AIModelSlot.aestheticBase registers cleanly, CoreMLAestheticBasePredictor caches/falls back, and NeuralAestheticEngine gracefully reports nil when uninstalled")

        var dirtyParams = EditParams()
        dirtyParams.temperature = 18
        dirtyParams.contrast = -25
        dirtyParams.saturation = -20
        var dirtyShadowGrade = ColorGrade(hue: 12, sat: 28)
        dirtyShadowGrade.lum = 9
        dirtyParams.gradeShadow = dirtyShadowGrade
        dirtyParams.blacks = 12
        dirtyParams.lumaCurve = ToneCurve(points: [[0, 0.08], [0.25, 0.25], [0.5, 0.5], [0.75, 0.75], [1, 1]])
        dirtyParams.sharpen = 35
        dirtyParams.grain = 14
        let resetClean = NeuralAestheticEngine.resetNeuralManagedFields(in: dirtyParams)
        let guardedNight = NeuralAestheticEngine.applyLowLightGuardrail(to: dirtyParams, isLowLight: true, requestedStyle: .auto)
        let encoded52 = NeuralAestheticEngine.encodeParams52(decoded52)
        let decodedRoundtrip52 = NeuralAestheticEngine.decodeParams52(encoded52, onto: EditParams())
        let guardedEncoded52 = NeuralAestheticEngine.encodeParams52(guardedNight)
        var guardedCachedFeat = backlitFeat
        guardedCachedFeat.baseAestheticParams = guardedEncoded52
        let guardedRestoredBase = corePredictor.predictBase(feature: guardedCachedFeat, anchor: PhotometricAnchor.build(from: []))
        check(abs(resetClean.temperature) < 1e-6
              && abs(resetClean.contrast) < 1e-6
              && abs(resetClean.gradeShadow.sat) < 1e-6
              && abs(resetClean.sharpen - 35) < 1e-6
              && abs(resetClean.grain - 14) < 1e-6
              && guardedNight.contrast >= -6.0
              && guardedNight.blacks <= 2.0
              && guardedNight.saturation >= -10.0
              && guardedNight.gradeShadow.sat <= 6.0
              && guardedNight.gradeShadow.lum <= 2.0
              && guardedNight.lumaCurve.value(at: 0) <= 0.015
              && encoded52.count == 52
              && abs(decodedRoundtrip52.exposure - decoded52.exposure) < 1e-4
              && abs(decodedRoundtrip52.gradeHigh.hue - decoded52.gradeHigh.hue) < 0.2
              && abs(decodedRoundtrip52.hsl[0].sat - decoded52.hsl[0].sat) < 1e-4
              && guardedRestoredBase.contrast >= -6.0
              && guardedRestoredBase.blacks <= 2.0
              && guardedRestoredBase.gradeShadow.sat <= 6.0
              && guardedRestoredBase.lumaCurve.value(at: 0) <= 0.015,
              "NeuralAestheticEngine.resetNeuralManagedFields, encodeParams52 roundtrip, and applyLowLightGuardrail preserve night shadows cleanly")

        // 1) 镜头配置 ROI 紧凑性与仅暗角快路径
        let e6k = CGRect(x: 0, y: 0, width: 6000, height: 4000)
        let cornerTile = CGRect(x: 0, y: 0, width: 512, height: 512)
        let roiLens = LensCorrection(
            name: "R4-Wide-Test",
            cameraCrop: 1.0,
            distortion: LensCalibration(model: "ptlens", focal: 16, crop: 1.0, aspect: 1.5, coefficients: [0.01, -0.05, 0.02, 1.02]),
            tca: nil,
            vignetting: LensCalibration(model: "pa", focal: 16, crop: 1.0, aspect: 1.5, coefficients: [-0.6, 0.1, 0, 1]),
            correctDistortion: true,
            correctTCA: false,
            correctVignetting: true,
            autoCrop: true,
            enabled: true
        )
        let roiZoom = LensProfileEngine.cropScale(aspect: 1.5, correction: roiLens)
        let cornerROI = LensProfileEngine.roiRect(for: cornerTile, extent: e6k, aspect: 1.5, correction: roiLens, zoom: roiZoom)
        var vigOnlyLens = roiLens
        vigOnlyLens.correctDistortion = false
        let vigZoom = LensProfileEngine.cropScale(aspect: 1.5, correction: vigOnlyLens)
        let vigROI = LensProfileEngine.roiRect(for: cornerTile, extent: e6k, aspect: 1.5, correction: vigOnlyLens, zoom: vigZoom)
        let infROI = LensProfileEngine.roiRect(for: .infinite, extent: e6k, aspect: 1.5, correction: roiLens, zoom: roiZoom)
        let offROI = LensProfileEngine.roiRect(for: CGRect(x: 7000, y: 5000, width: 256, height: 256), extent: e6k, aspect: 1.5, correction: roiLens, zoom: roiZoom)
        check(roiLens.valid
              && !cornerROI.isNull && !cornerROI.isEmpty
              && (cornerROI.width * cornerROI.height) < (e6k.width * e6k.height * 0.15)
              && !vigROI.isNull && vigROI.width < 600 && vigROI.height < 600
              && infROI == e6k
              && offROI.isNull,
              "LensProfileEngine.roiRect returns compact corner ROIs (<15% area), vignetting fast path, and safe boundary clamps")

        // 2) 分档物理内存 GPU 上下文目标
        let mem8GB: UInt64 = 8 * 1024 * 1024 * 1024
        check(MetalEngine.recommendedExportMemoryTargetMB(physicalMemoryBytes: mem8GB) == 384
              && MetalEngine.recommendedExportMemoryTargetMB(physicalMemoryBytes: mem16GB) == 512
              && MetalEngine.recommendedExportMemoryTargetMB(physicalMemoryBytes: mem32GB) == 768
              && MetalEngine.recommendedInteractiveMemoryTargetMB(physicalMemoryBytes: mem8GB) == 256
              && MetalEngine.recommendedInteractiveMemoryTargetMB(physicalMemoryBytes: mem16GB) == 384,
              "MetalEngine scales export and interactive CIContext memory targets cleanly across 8GB/16GB/32GB hosts")

        // 3) 透视退化四边形安全边界
        let perspRect = CGRect(x: 0, y: 0, width: 64, height: 48)
        let perspSrc = CIImage(color: .gray).cropped(to: perspRect)
        let collapsedPersp = Engine.applyPerspective(perspSrc, (tl: CGPoint(x: 10, y: 10), tr: CGPoint(x: 10, y: 10), br: CGPoint(x: 10, y: 10), bl: CGPoint(x: 10, y: 10)))
        let collinearPersp = Engine.applyPerspective(perspSrc, (tl: .zero, tr: CGPoint(x: 64, y: 0), br: CGPoint(x: 32, y: 0), bl: CGPoint(x: 16, y: 0)))
        check(!collapsedPersp.extent.isInfinite && !collinearPersp.extent.isInfinite
              && collapsedPersp.extent.size == perspRect.size
              && collinearPersp.extent.size == perspRect.size,
              "Engine.applyPerspective falls back safely on degenerate or collinear perspective quads")

        // 4) Retouch / 文件大小限制编码 / Engine.write 协同取消测试
        var removeSpot = RetouchSpot()
        removeSpot.mode = .remove
        removeSpot.points = [[0.5, 0.5]]
        let cancelledRetouchOut = RetouchEngine.apply(perspSrc, spots: [removeSpot], workingSpace: Engine.workingColorSpace, shouldCancel: { true })
        var limitEncodeCalls = 0
        let cancelledLimitData = MetadataIO.encodeWithinFileSizeLimit(maxBytes: 1024, initialQuality: 0.9, shouldCancel: { true }) { _ in
            limitEncodeCalls += 1
            return Data(repeating: 0, count: 2048)
        }
        let cancelledExportURL = out.appendingPathComponent("cancelled-write-test.jpg")
        try? FileManager.default.removeItem(at: cancelledExportURL)
        var writeThrewCancellation = false
        do {
            try Engine.write(perspSrc, to: cancelledExportURL, settings: ExportSettings(), shouldCancel: { true })
        } catch is CancellationError {
            writeThrewCancellation = true
        }
        check(cancelledRetouchOut === perspSrc
              && cancelledLimitData == nil && limitEncodeCalls == 0
              && writeThrewCancellation
              && !FileManager.default.fileExists(atPath: cancelledExportURL.path),
              "RetouchEngine.apply, MetadataIO.encodeWithinFileSizeLimit, and Engine.write abort immediately upon cancellation")

        // 5) 多选智能导出路由（右上按钮 / ⌘E 统一走批量导出；右键遵循 PhotoTargetResolution 语义：组内作用于多选，组外仅作用于锚点）
        if s.items.count >= 2 {
            let prevSelection = s.selectedPhotos
            defer { s.selectedPhotos = prevSelection }
            s.selectedPhotos = [s.items[0].id, s.items[1].id]
            let insideResolvedIDs = s.targetPhotoIDs(forAnchor: s.items[0].id)
            let outsideAnchorOK: Bool
            if s.items.count >= 3 {
                let outsideAnchor = s.items[2].id
                outsideAnchorOK = s.targetPhotoIDs(forAnchor: outsideAnchor) == [outsideAnchor]
            } else {
                outsideAnchorOK = true
            }
            let browseState = AppState()
            browseState.items = Array(s.items.prefix(2))
            browseState.selectedPhotos = [s.items[0].id, s.items[1].id]
            let browseModel = WorkspaceWindowModel(state: browseState)
            check(s.shouldUseBatchForSmartExport
                  && insideResolvedIDs == [s.items[0].id, s.items[1].id]
                  && outsideAnchorOK
                  && browseModel.enabled(.batch)
                  && browseModel.enabled(.smartExport),
                  "Multi-selection unifies smartExport to batch mode even with nil source in Browse mode and resolves context targetPhotoIDs inside/outside selection")
        } else {
            check(false, "Multi-selection smartExport test requires >= 2 items")
        }

        // 6) AI 修图结果 + 预设「叠加风格」保留基础影调/AI 降噪并混合
        var aiBase = EditParams()
        aiBase.exposure = 0.85
        aiBase.temperature = -12
        aiBase.tint = 5
        aiBase.highlights = -40
        aiBase.shadows = 35
        aiBase.aiDenoise = 40
        var aiSky = Mask()
        aiSky.kind = .sky
        aiBase.masks = [aiSky]
        var lookTarget = EditParams()
        lookTarget.exposure = -1.2
        lookTarget.temperature = 30
        lookTarget.highlights = 25
        lookTarget.aiDenoise = 0
        lookTarget.contrast = 28
        lookTarget.saturation = -10
        lookTarget.grain = 18
        lookTarget.filmPrintPreset = .cinePrint
        lookTarget.filmPrintStrength = 0.8
        let lookPreset = Preset(name: "CineOverlay", params: lookTarget, builtin: false)
        let stackedLook = lookPreset.applied(to: aiBase, amount: 1.0, preserveWBAndExposure: false, styleOverlay: true)
        let blendedHalf = EditParams.blended(from: aiBase, to: lookTarget, amount: 0.5)
        check(abs(stackedLook.exposure - 0.85) < 1e-6
              && abs(stackedLook.temperature + 12) < 1e-6
              && abs(stackedLook.highlights + 40) < 1e-6
              && abs(stackedLook.shadows - 35) < 1e-6
              && abs(stackedLook.aiDenoise - 40) < 1e-6
              && stackedLook.masks == aiBase.masks
              && abs(stackedLook.contrast - 28) < 1e-6
              && abs(stackedLook.saturation + 10) < 1e-6
              && abs(stackedLook.grain - 18) < 1e-6
              && stackedLook.filmPrintPreset == .cinePrint
              && abs(blendedHalf.contrast - 14) < 1e-6
              && abs(blendedHalf.exposure - ((0.85 - 1.2) * 0.5)) < 1e-6,
              "Preset styleOverlay preserves AI tone/denoise/masks while stacking look, and EditParams.blended interpolates cleanly")

        // 7) 蒙版线性渐变支持画面外起手坐标
        var outerLinearMask = Mask()
        outerLinearMask.kind = .linear
        let drawnOuter = MaskGeometry.drawing(outerLinearMask,
                                              from: CGPoint(x: -40, y: -20),
                                              to: CGPoint(x: 200, y: 150),
                                              size: CGSize(width: 400, height: 300),
                                              constrained: false)
        check(drawnOuter.x0 < 0 && drawnOuter.y0 > 1.0
              && drawnOuter.x1 > 0 && drawnOuter.y1 < 1.0
              && drawnOuter.x0.isFinite && drawnOuter.y0.isFinite,
              "MaskGeometry.drawing supports out-of-frame gradient start points without clamping")

        // 8) SD 卡选片区浏览状态与星标/旗标筛选带入导入确认
        let browseCardRoot = out.appendingPathComponent("browse-card", isDirectory: true)
        try FileManager.default.createDirectory(at: browseCardRoot, withIntermediateDirectories: true)
        let browseCardImg = browseCardRoot.appendingPathComponent("CARD_IMG_001.JPG")
        try Data("jpg".utf8).write(to: browseCardImg)
        let browseCardVol = CameraCardVolume(
            volumeURL: browseCardRoot,
            scanRootURL: browseCardRoot,
            name: "EOS_DIGITAL",
            brandHint: "Canon",
            isRemovable: true,
            isReadOnly: false,
            totalBytes: 1_000_000,
            availableBytes: 500_000,
            hasDCIM: true
        )
        let cardBrowseState = AppState()
        cardBrowseState.detectedCameraCards = [browseCardVol]
        cardBrowseState.folder = browseCardRoot
        // §2/I10: Browse-stage star/pick/colour edits are real sidecar writes in the app
        // (setRating → mutateItemMetadata → SidecarStore.write). openCardImportForCurrentBrowse
        // rebuilds candidates from disk raw metadata + sidecar instead of trusting
        // display-filled PhotoItem values, so the user's explicit edit must exist on disk here.
        try SidecarStore.write(Sidecar(params: EditParams(), rating: 4, picked: true, colorLabel: .red), for: browseCardImg)
        let cbID1 = UUID()
        let cbID2 = UUID()
        cardBrowseState.items = [
            PhotoItem(id: cbID1, url: browseCardImg, rating: 4, picked: true, colorLabel: .red, cameraModel: "EOS R5", captureDay: "2026-12-14", fileSize: 123, fileFormat: "JPEG"),
            PhotoItem(id: cbID2, url: browseCardRoot.appendingPathComponent("CARD_IMG_002.JPG"), rating: 1, picked: false, colorLabel: .none, cameraModel: "EOS R5", captureDay: "2026-12-14", fileSize: 456, fileFormat: "JPEG")
        ]
        cardBrowseState.selectedPhotos = [cbID1]
        cardBrowseState.openCardImportForCurrentBrowse(card: browseCardVol)
        let pre = cardBrowseState.activeCardImportPreselectedCandidates
        check(cardBrowseState.activeBrowsingCameraCard?.id == browseCardVol.id
              && cardBrowseState.showCardImport
              && pre?.count == 1
              && pre?.first?.url == browseCardImg
              && pre?.first?.rating == 4
              && pre?.first?.picked == true
              && pre?.first?.isCameraProtected == false
              && pre?.first?.colorLabel == .red,
              "AppState.openCardImportForCurrentBrowse rebuilds from raw metadata + sidecar: selection, rating, pick and color label survive while manual pick stays distinct from camera protection")

        var result = previous;result["r4Checks"] = checks;result["checks"] = (previous["checks"] as! Int)+checks
        try JSONSerialization.data(withJSONObject:result,options:[.prettyPrinted,.sortedKeys]).write(to:reportURL)
        if r4CollectMode && !r4CollectedFailures.isEmpty {
            print("R4 COLLECT: \(checks) passed, \(r4CollectedFailures.count) failed")
            for name in r4CollectedFailures { print("R4 COLLECT FAIL: \(name)") }
            fflush(stdout)
            exit(2)
        }
        print("R4 complete: \(checks) checks")
    }
}
