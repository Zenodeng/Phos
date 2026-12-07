import AppKit
import CoreImage
import ImageIO

@main struct WorkspaceR4Test {
    @MainActor static func main() async throws {
        try await WorkspaceR3Test.main()
        let reportURL = URL(fileURLWithPath:CommandLine.arguments[1]), out = reportURL.deletingLastPathComponent()
        let previous = try JSONSerialization.jsonObject(with:Data(contentsOf:reportURL)) as! [String:Any]
        var checks = 0
        func check(_ value:@autoclosure () -> Bool,_ name:String) {
            guard value() else { FileHandle.standardError.write(Data("FAIL R4: \(name)\n".utf8)); exit(1) }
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
              && abs(panVP.editedImageCenter.x - 0.75) < 1e-10
              && abs(panVP.editedImageCenter.y - 0.5) < 1e-10,
              "scroll pan preserves scale/mode, clamps overflowing axes and leaves non-overflowing axes untouched")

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
        resetSession.mode = .filmstrip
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
        s.createMask(.linear); let hc = s.history.stack.count, wc = s.workMetrics.snapshot["sidecarWrite"]!
        var draft = Mask(); draft.kind = .linear; s.updateMaskDraft(draft); s.cancelMaskDrawing()
        check(s.params.masks.isEmpty && s.history.stack.count == hc && s.workMetrics.snapshot["sidecarWrite"] == wc,"cancelled gradient draft creates no empty mask, history or sidecar")
        s.activateBrush(); let id = s.selectedMask!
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
        let languageModel = WorkspaceWindowModel(state:AppState(),session:WorkspaceSessionState(persist:false))
        let languageRoot = WorkspaceRootView(model:languageModel)
        let languageWindow = NSWindow(contentRect:CGRect(x:0,y:0,width:1200,height:820),styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
        languageWindow.isReleasedWhenClosed = false
        languageWindow.contentView = languageRoot; languageWindow.orderFront(nil)
        languageRoot.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds:150_000_000)
        let ids = languageRoot.shellDiagnostics["contentHostIDs"] as! [String:String]
        func descendants(_ view:NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        check(descendants(languageRoot).compactMap { $0 as? NSSearchField }.first?.placeholderString == "Search photos","AppKit search localizes on initial English launch")
        AppLanguage.shared.select("zh-Hans")
        try await Task.sleep(nanoseconds:30_000_000)
        check(descendants(languageRoot).compactMap { $0 as? NSSearchField }.first?.placeholderString == "搜索照片","AppKit search updates live when switching back to Chinese")
        check(languageRoot.shellDiagnostics["contentHostIDs"] as! [String:String] == ids,"language switch does not remount canvas or sidebars")
        check(L10n.tr("自动水平") == "自动水平" && s.params == langParams && s.history.stack == langHistory,"Chinese restoration preserves editing state")
        languageModel.state.finishWindowWork(); languageWindow.orderOut(nil); languageWindow.contentView = nil; languageWindow.close()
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
        s.resetCropAndGeometry()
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

        var result = previous;result["r4Checks"] = checks;result["checks"] = (previous["checks"] as! Int)+checks
        try JSONSerialization.data(withJSONObject:result,options:[.prettyPrinted,.sortedKeys]).write(to:reportURL)
        print("R4 complete: \(checks) checks")
    }
}
