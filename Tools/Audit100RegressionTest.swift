import AppKit
import CoreImage
import Foundation
import ImageIO
@testable import InteractionKit

@main
struct Audit100RegressionTest {
    @MainActor
    static func main() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)

        var checks = 0
        func check(_ ok: @autoclosure () -> Bool, _ name: String) {
            guard ok() else {
                FileHandle.standardError.write(Data("FAIL AUDIT100: \(name)\n".utf8))
                exit(1)
            }
            checks += 1
            print("PASS AUDIT100: \(name)")
            fflush(stdout)
        }

        func wait(_ condition: @escaping @MainActor () -> Bool) async throws {
            for _ in 0..<800 {
                if condition() { return }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            throw NSError(domain: "Audit100", code: 1, userInfo: [NSLocalizedDescriptionKey: "async condition timeout"])
        }

        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("phos-audit100-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        func makeSolidPNG(at url: URL, r: CGFloat = 0.35, g: CGFloat = 0.45, b: CGFloat = 0.55, width: Int = 160, height: Int = 120) throws {
            let img = CIImage(color: CIColor(red: r, green: g, blue: b))
                .cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
            guard let cg = Engine.ctx.createCGImage(img, from: img.extent, format: .RGBA8, colorSpace: Engine.srgb) else {
                throw NSError(domain: "Audit100", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to create CGImage"])
            }
            guard let dst = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
                throw NSError(domain: "Audit100", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to create CGImageDestination"])
            }
            CGImageDestinationAddImage(dst, cg, nil)
            guard CGImageDestinationFinalize(dst) else {
                throw NSError(domain: "Audit100", code: 4, userInfo: [NSLocalizedDescriptionKey: "Failed to finalize PNG"])
            }
        }

        func makeSampleCG() -> CGImage {
            let img = CIImage(color: CIColor(red: 0.4, green: 0.5, blue: 0.6))
                .cropped(to: CGRect(x: 0, y: 0, width: 64, height: 48))
            return Engine.ctx.createCGImage(img, from: img.extent, format: .RGBA8, colorSpace: Engine.srgb)!
        }

        // MARK: - 1. 多帧合成（G01 / G03）
        do {
            let gDir = root.appendingPathComponent("merge", isDirectory: true)
            try fm.createDirectory(at: gDir, withIntermediateDirectories: true)
            let p1 = gDir.appendingPathComponent("frame1.png")
            let p2 = gDir.appendingPathComponent("frame2.png")
            try makeSolidPNG(at: p1, r: 0.2, g: 0.3, b: 0.4)
            try makeSolidPNG(at: p2, r: 0.4, g: 0.5, b: 0.6)

            let cg = makeSampleCG()
            let out1 = try Engine.write16Atomic(cg, firstInputURL: p1, mode: .fusion, inputURLs: [p1, p2])
            var dirtySidecar = Sidecar(params: EditParams())
            dirtySidecar.params.exposure = 2.5
            try SidecarStore.write(dirtySidecar, for: out1)

            let out2 = try Engine.write16Atomic(cg, firstInputURL: p1, mode: .fusion, inputURLs: [p1, p2])
            check(out1 != out2 && fm.fileExists(atPath: out1.path) && fm.fileExists(atPath: out2.path)
                  && SidecarStore.load(for: out2) == nil,
                  "G01: Repeated merge creates unique output URL and never inherits previous output sidecar")

            let mergeState = AppState()
            mergeState.folder = gDir
            let master = PhotoItem(id: UUID(), url: p1, fileFormat: "PNG")
            let vc = PhotoItem(id: UUID(), url: p1, virtualCopyID: UUID(), virtualCopyName: "VC1", fileFormat: "PNG")
            mergeState.items = [master, vc]
            await mergeState.mergeExposures([master.url, vc.url])
            check(mergeState.lastMergeReport?.failureStage == .duplicate
                  && (mergeState.lastMergeReport?.duplicateSkipped.count ?? 0) == 1,
                  "G03: Master and virtual copy sharing same original URL deduplicate in mergeExposures")
        }

        // MARK: - 2. 选片与范围（A01–A09）
        do {
            let aDir = root.appendingPathComponent("targets", isDirectory: true)
            try fm.createDirectory(at: aDir, withIntermediateDirectories: true)
            let u0 = aDir.appendingPathComponent("A0.png")
            let u1 = aDir.appendingPathComponent("A1.png")
            let u2 = aDir.appendingPathComponent("A2.png")
            try makeSolidPNG(at: u0, r: 0.1)
            try makeSolidPNG(at: u1, r: 0.5)
            try makeSolidPNG(at: u2, r: 0.8)

            let st = AppState()
            let vcID = UUID()
            let it0 = PhotoItem(id: UUID(), url: u0, rating: 5, fileFormat: "PNG")
            let it1 = PhotoItem(id: UUID(), url: u1, rating: 1, rejected: true, fileFormat: "PNG")
            let it2 = PhotoItem(id: UUID(), url: u2, rating: 5, fileFormat: "PNG")
            let vc0 = PhotoItem(id: UUID(), url: u0, virtualCopyID: vcID, virtualCopyName: "副本1", fileFormat: "PNG")
            st.items = [it0, it1, it2, vc0]
            st.currentIndex = 0
            st.selectedPhotos = [it1.id]

            check(st.activeTargetPhotos.map(\.id) == [it1.id] && st.shouldUseBatchForSmartExport,
                  "A01/A06: Selecting B switches activeTargetPhotos to [B] and unifies smart export to batch")
            check(st.targetPhotoIDs(forAnchor: it2.id) == [it2.id]
                  && st.targetPhotoIDs(forAnchor: it1.id) == [it1.id],
                  "A03: Right-click outside selected photos targets anchor; inside targets selection")

            st.filterRating = 5
            check(st.visibleSelectedPhotos.isEmpty && st.activeTargetPhotos.map(\.id) == [it0.id],
                  "A04: Filter-hidden selection does not remain active batch target")

            st.searchText = "NO_SUCH_FILE_NAME_999"
            check(st.visiblePhotoIndices.isEmpty && st.activeTargetPhotos.isEmpty,
                  "A05: Zero search matches result in empty activeTargetPhotos")

            st.searchText = ""; st.filterRating = 0
            st.selectedPhotos = [it0.id, it2.id]
            let fileSummary = st.fileOperationSummary(for: [it0.id, it2.id])
            check(fileSummary.originalItems.count == 2 && fileSummary.cascadedVirtualCopyIDs == [vc0.id],
                  "A08: fileOperationSummary separates originals from cascaded virtual copies")

            st.filterRating = 5
            st.selectedPhotos = [it2.id]
            check(st.xmpBatchExportItems(for: .selected).map(\.id) == [it2.id]
                  && Set(st.xmpBatchExportItems(for: .filtered).map(\.id)) == Set([it0.id, it2.id])
                  && st.xmpBatchExportItems(for: .all).count == 3,
                  "A09: XMP batch export strictly honors selected/filtered/all scopes")
        }

        // MARK: - 3. 保存与恢复（E01–E07）
        do {
            let eDir = root.appendingPathComponent("save", isDirectory: true)
            try fm.createDirectory(at: eDir, withIntermediateDirectories: true)
            let pRead = eDir.appendingPathComponent("corrupt_xmp.png")
            let pEdit = eDir.appendingPathComponent("editable.png")
            try makeSolidPNG(at: pRead, r: 0.25)
            try makeSolidPNG(at: pEdit, r: 0.65)
            try Data("<not-valid-xml".utf8).write(to: XMPSidecar.url(for: pRead))

            let st = AppState()
            st.openFolder(eDir)
            try await wait { !st.folderLoading && st.items.count == 2 }
            let corruptIdx = st.items.firstIndex { $0.url.lastPathComponent == "corrupt_xmp.png" }!
            let editIdx = st.items.firstIndex { $0.url.lastPathComponent == "editable.png" }!
            let corruptID = st.items[corruptIdx].id
            let editID = st.items[editIdx].id

            st.select(corruptIdx)
            try await wait { st.currentIndex == corruptIdx && !st.previewing }
            check(st.sidecarReadFailed, "E01: Corrupt XMP activates read-only protection mode")

            st.select(editIdx)
            try await wait { st.source != nil && st.currentIndex == editIdx && !st.previewing }
            var changed = st.params; changed.exposure = 1.1
            st.commit(changed)
            st.select(corruptIdx)
            try await wait { st.currentIndex == corruptIdx && !st.previewing }
            st.select(editIdx)
            try await wait { st.source != nil && st.currentIndex == editIdx && !st.previewing }
            let canUndoAfterSwitch = st.history.canUndo
            st.undo()
            check(canUndoAfterSwitch && abs(st.params.exposure) < 1e-4,
                  "E06: History stack preserved across photo switch and undoes cleanly")

            st.createVirtualCopy()
            let vc1Name = st.current?.virtualCopyName ?? ""
            st.createVirtualCopy()
            let vc2Name = st.current?.virtualCopyName ?? ""
            let firstVCIdx = st.items.firstIndex { $0.virtualCopyName == vc1Name }!
            st.select(firstVCIdx)
            try await wait { st.currentIndex == firstVCIdx && !st.previewing }
            let countBeforeDeleteVC = st.items.count
            st.deleteVirtualCopy()
            let deletedOK = (st.items.count == countBeforeDeleteVC - 1)
            let midEditIdx = st.items.firstIndex { $0.id == editID }!
            st.select(midEditIdx)
            try await wait { st.source != nil && st.currentIndex == midEditIdx && !st.previewing }
            st.createVirtualCopy()
            let vc3Name = st.current?.virtualCopyName ?? ""
            let restoredOK = st.restoreLastDeletedVirtualCopy()
            check(deletedOK && restoredOK && !vc2Name.isEmpty && vc3Name != vc2Name,
                  "E04/E05: Virtual copy deletion can be restored and new copy name avoids collision")

            let curEditIdx = st.items.firstIndex { $0.id == editID }!
            st.select(curEditIdx)
            try await wait { st.source != nil && st.currentIndex == curEditIdx && !st.previewing }
            st.toggleCropMode()
            st.set(\.cropW, 0.55)
            let curCorruptIdx = st.items.firstIndex { $0.id == corruptID }!
            st.select(curCorruptIdx)
            try await wait { st.currentIndex == curCorruptIdx && !st.previewing }
            check(!st.cropMode && st.suspendedCropDrafts[editID] != nil,
                  "E07: Switching photo during crop preserves non-destructive suspended draft")
        }

        // MARK: - 4. 导入与文件（I01 / I06 / I07 / I12）
        do {
            let srcDir = root.appendingPathComponent("card_src", isDirectory: true)
            let dstDir = root.appendingPathComponent("card_dst", isDirectory: true)
            try fm.createDirectory(at: srcDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: dstDir, withIntermediateDirectories: true)

            // 同名同大小不同内容的照片，验证 I01 SHA-256 区分且不漏导
            let sameBytesA = Data(repeating: 0x41, count: 512)
            let sameBytesB = Data(repeating: 0x42, count: 512)
            let srcSub1 = srcDir.appendingPathComponent("D1", isDirectory: true)
            let srcSub2 = srcDir.appendingPathComponent("D2", isDirectory: true)
            try fm.createDirectory(at: srcSub1, withIntermediateDirectories: true)
            try fm.createDirectory(at: srcSub2, withIntermediateDirectories: true)
            let fA = srcSub1.appendingPathComponent("IMG_0001.JPG")
            let fB = srcSub2.appendingPathComponent("IMG_0001.JPG")
            try sameBytesA.write(to: fA)
            try sameBytesB.write(to: fB)

            let cA = CardImportCandidate(url: fA, fileName: "IMG_0001.JPG", fileSize: Int64(sameBytesA.count),
                                         fileFormat: "JPEG", captureDate: nil, captureDay: "2026-12-15",
                                         cameraModel: "Test", rating: 0, rejected: true, colorLabel: .none, isCameraProtected: true)
            let cB = CardImportCandidate(url: fB, fileName: "IMG_0001.JPG", fileSize: Int64(sameBytesB.count),
                                         fileFormat: "JPEG", captureDate: nil, captureDay: "2026-12-15",
                                         cameraModel: "Test", rating: 0, rejected: false, colorLabel: .none, isCameraProtected: false)
            var opts = CardImportOptions(destinationRoot: dstDir)
            opts.subfolderPolicy = .flat
            opts.markProtectedAsPicked = true
            let importRes = try CardImportEngine.execute(candidates: [cA, cB], options: opts)
            let firstDest = dstDir.appendingPathComponent("IMG_0001.JPG")
            let firstSC = SidecarStore.load(for: firstDest)
            check(importRes.importedURLs.count == 2 && !(firstSC?.rejected == true && firstSC?.picked == true),
                  "I01/I06: Same name/size different content imports both and prevents rejected+picked conflict")

            // I12: toggle includeSubfolders preserves selection & filters
            let subRoot = root.appendingPathComponent("subfolders", isDirectory: true)
            let nested = subRoot.appendingPathComponent("nested", isDirectory: true)
            try fm.createDirectory(at: nested, withIntermediateDirectories: true)
            let topImg = subRoot.appendingPathComponent("top.png")
            let nestedImg = nested.appendingPathComponent("deep.png")
            try makeSolidPNG(at: topImg, r: 0.3)
            try makeSolidPNG(at: nestedImg, r: 0.7)

            let subState = AppState()
            subState.openFolder(subRoot)
            try await wait { !subState.folderLoading && subState.items.count == 1 }
            subState.filterPicked = false
            subState.filterColorLabel = .red
            subState.selectedPhotos = [subState.items[0].id]
            subState.includeSubfolders = true
            try await wait { !subState.folderLoading && subState.items.count == 2 }
            check(subState.filterColorLabel == .red
                  && subState.selectedPhotos.count == 1
                  && subState.items.first(where: { $0.id == subState.selectedPhotos.first })?.url.lastPathComponent == "top.png",
                  "I12: Toggling includeSubfolders retains active filters and selected photo identity")
        }

        // MARK: - 5. 导出、同步与自动调整（X01 / X06 / X08 / X10 / F01–F06 / T01–T05 / T12）
        do {
            let over = MetadataIO.encodeWithinFileSizeLimitDetailed(maxBytes: 100, initialQuality: 0.9) { _ in
                Data(repeating: 0x55, count: 800)
            }
            check(over?.exceeded == true,
                  "X01: File size limiter flags exceeded result instead of silently reporting success")

            var settings = ExportSettings()
            settings.format = "png"
            check(settings.canonicalFileExtension == "png" && settings.outputUTType == .png,
                  "X08: Canonical file extension aligns strictly with selected export format")

            let badPresetsURL = root.appendingPathComponent("broken-export-presets.json")
            try Data("{invalid-json".utf8).write(to: badPresetsURL)
            let catalog = ExportPresetCatalog.load(badPresetsURL)
            check(catalog.error != nil && !catalog.presets.isEmpty,
                  "F05: Corrupt export preset library surfaces error and protects existing file")

            if let builtin = ExportPreset.builtins.first {
                var cur = ExportSettings()
                cur.stripGPS = true
                let merged = builtin.resolvedSettings(inheritingFrom: cur)
                check(merged.stripGPS == true,
                      "X10: Applying builtin export preset preserves stripGPS privacy preference")
            } else {
                check(false, "X10: ExportPreset.builtins unexpectedly empty")
            }

            // F01-F04 / F06
            var srcP = EditParams()
            srcP.exposure = 1.35
            srcP.aiDenoise = 42
            srcP.superResolution = true
            srcP.bokehAmount = 38
            srcP.bokehFocusDepth = 0.68
            srcP.bokehFocusRange = 0.45
            srcP.colorScience = .sceneOpenDRT
            let dstDetail = EditGroup.applying(srcP, to: EditParams(), groups: [.detail])
            let dstMasks = EditGroup.applying(srcP, to: EditParams(), groups: [.masks])
            let dstAll = EditGroup.applying(srcP, to: EditParams(), groups: Set(EditGroup.allCases))
            check(dstDetail.aiDenoise == 42 && dstDetail.superResolution
                  && abs(dstMasks.bokehFocusDepth - 0.68) < 1e-4
                  && abs(dstMasks.bokehFocusRange - 0.45) < 1e-4
                  && dstAll.colorScience == .sceneOpenDRT
                  && abs(dstAll.exposure - 1.35) < 1e-4,
                  "F01/F02/F03: EditGroup detail, masks/bokeh focus, and all-groups sync copy complete parameters")

            let presetZero = Preset(name: "ZeroAmount", params: srcP)
            var baseP = EditParams()
            baseP.exposure = 0.6
            baseP.adobeLook = AdobeLookSpec(name: "Custom", uuid: "ABC", amount: 1.0, supportsAmount: true)
            let fDir = root.appendingPathComponent("preset_zero", isDirectory: true)
            try fm.createDirectory(at: fDir, withIntermediateDirectories: true)
            try makeSolidPNG(at: fDir.appendingPathComponent("p.png"))
            let fState = AppState()
            fState.openFolder(fDir)
            try await wait { fState.source != nil && !fState.previewing }
            fState.commit(baseP)
            let appliedZero = fState.resolvedPresetParams(presetZero, amount: 0.0)
            check(appliedZero == baseP, "F06: Zero preset amount leaves parameters and look untouched")

            fState.copiedParams = srcP
            fState.syncGroups = [.tone]
            fState.pasteAllAdjustments()
            check(abs(fState.params.bokehFocusDepth - 0.68) < 1e-4 && fState.params.superResolution,
                  "F04: pasteAllAdjustments copies all parameter groups regardless of partial syncGroups")

            // T04 / T05 / T12
            var autoInit = EditParams()
            autoInit.temperature = 14
            autoInit.tint = -6
            autoInit.exposure = 0.4
            fState.commit(autoInit)
            fState.runAutoTone()
            try await wait { !fState.autoRunning }
            fState.revertAutoTone()
            check(fState.autoSolution == nil && fState.autoAppliedWBGains == nil
                  && abs(fState.params.temperature - 14) < 1e-4,
                  "T04/T05: Reverting auto tone resets auto solution/WB tracking and preserves manual WB")

            let refURL = fDir.appendingPathComponent("ref.png")
            try makeSolidPNG(at: refURL, r: 0.7)
            var refSidecar = Sidecar(params: EditParams())
            refSidecar.params.exposure = 0.9
            try SidecarStore.write(refSidecar, for: refURL)
            fState.setReferencePhoto(refURL, copyID: nil)
            try await wait { fState.referenceFrame != nil }
            var laterRefEdit = Sidecar(params: EditParams())
            laterRefEdit.params.exposure = -1.5
            try SidecarStore.write(laterRefEdit, for: refURL)
            check(abs((fState.lockedReferenceParams?.exposure ?? 0) - 0.9) < 1e-4,
                  "T12: Reference photo locks sidecar params snapshot against later edits")
        }

        // MARK: - 6. 智能挑片（C01–C03）
        do {
            let mBorder = PhotoCullMetrics(sharpnessScore: 40, overallScore: 63, eyeSharpnessScore: 40)
            let mBadBlur = PhotoCullMetrics(sharpnessScore: 40, isBlurry: true, overallScore: 80)
            check(mBorder.isBestShotCandidate == mBorder.isAutoPickCandidate
                  && mBadBlur.isBestShotCandidate == mBadBlur.isAutoPickCandidate,
                  "C01: isBestShotCandidate and isAutoPickCandidate stay strictly aligned")

            let cDir = root.appendingPathComponent("cull", isDirectory: true)
            try fm.createDirectory(at: cDir, withIntermediateDirectories: true)
            let c1 = cDir.appendingPathComponent("C1.png")
            let c2 = cDir.appendingPathComponent("C2.png")
            let c3 = cDir.appendingPathComponent("C3.png")
            try makeSolidPNG(at: c1, r: 0.2)
            try makeSolidPNG(at: c2, r: 0.5)
            try makeSolidPNG(at: c3, r: 0.8)

            let st = AppState()
            st.folder = cDir
            let id1 = UUID(); let id2 = UUID(); let id3 = UUID()
            let i1 = PhotoItem(id: id1, url: c1, rating: 5, picked: false, rejected: true, fileFormat: "PNG") // 人工淘汰，默认应尊重
            let i2 = PhotoItem(id: id2, url: c2, rating: 5, picked: false, rejected: false, fileFormat: "PNG") // 应精选
            let i3 = PhotoItem(id: id3, url: c3, rating: 1, picked: false, rejected: false, fileFormat: "PNG") // 被筛选隐藏，不应被改
            st.items = [i1, i2, i3]
            st.cullMetrics = [
                id1: PhotoCullMetrics(sharpnessScore: 70, overallScore: 85),
                id2: PhotoCullMetrics(sharpnessScore: 70, overallScore: 85),
                id3: PhotoCullMetrics(sharpnessScore: 70, overallScore: 85)
            ]
            st.filterRating = 5

            st.applyCullBestPicks()
            check(!st.items[0].picked && st.items[0].rejected
                  && st.items[1].picked
                  && !st.items[2].picked
                  && st.canUndoLastCullBatch,
                  "C02: applyCullBestPicks scopes to visible originals, respects manual opposite flags, and enables undo")

            let undoOK = st.undoLastCullBatch()
            check(undoOK && !st.items[1].picked && !st.canUndoLastCullBatch,
                  "C02: undoLastCullBatch restores batch auto-cull changes")

            // C03: 写盘失败真实报告失败数与 workflowError
            let missing = cDir.appendingPathComponent("missing_on_disk.png")
            let vcMissing = PhotoItem(id: UUID(), url: missing, virtualCopyID: UUID(), virtualCopyName: "Ghost", fileFormat: "PNG")
            // 造只读/无父目录的不可写原片触发 SidecarStore 写失败
            let badDir = cDir.appendingPathComponent("locked_dir", isDirectory: true)
            try fm.createDirectory(at: badDir, withIntermediateDirectories: true)
            let lockedURL = badDir.appendingPathComponent("locked.png")
            try makeSolidPNG(at: lockedURL, r: 0.9)
            try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: badDir.path)
            defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: badDir.path) }

            let errState = AppState()
            errState.folder = cDir
            let failItem = PhotoItem(id: UUID(), url: lockedURL, rating: 5, fileFormat: "PNG")
            errState.items = [failItem]
            errState.cullMetrics = [failItem.id: PhotoCullMetrics(sharpnessScore: 80, overallScore: 90)]
            errState.workflowError = nil
            errState.applyCullBestPicks()
            _ = vcMissing
            check(errState.workflowError != nil && errState.status.contains("写入失败"),
                  "C03: Sidecar write failure during auto-cull sets workflowError and reports failure count")
        }

        // MARK: - 7. 筛选与排序（B01–B05）
        do {
            let bDir = root.appendingPathComponent("filter", isDirectory: true)
            try fm.createDirectory(at: bDir, withIntermediateDirectories: true)
            let f1 = bDir.appendingPathComponent("01.png")
            let f2 = bDir.appendingPathComponent("02.png")
            let f3 = bDir.appendingPathComponent("03.png")
            try makeSolidPNG(at: f1, r: 0.2)
            try makeSolidPNG(at: f2, r: 0.5)
            try makeSolidPNG(at: f3, r: 0.8)

            let st = AppState()
            st.openFolder(bDir)
            try await wait { !st.folderLoading && st.items.count == 3 }

            st.filterExactRatings = [2]
            st.filterRating = 5
            check(st.filterExactRatings.isEmpty && st.filterRating == 5,
                  "B01: Changing filterRating clears conflicting filterExactRatings")
            st.filterRating = 0

            st.hideRejected = true
            st.filterFlag = .rejected
            check(!st.hideRejected && st.filterFlag == .rejected,
                  "B02: Switching to rejected-only clears hideRejected automatically")
            st.hideRejected = true
            check(st.filterFlag == .all && st.hideRejected,
                  "B02: Enabling hideRejected clears rejected-only flag")
            st.filterFlag = .all
            st.hideRejected = true

            // B03: 倒序（03, 02, 01）下淘汰中间照片 02，previousVisiblePhotoIndex 指向前一张 03 (index 2)，而不是跳到列表末尾 01
            st.sortKey = .fileName
            st.sortAscending = false
            st.select(1)
            try await wait { st.currentIndex == 1 && !st.previewing }
            st.toggleReject(for: st.items[1].id)
            check(st.previousVisiblePhotoIndex == 2 && st.nextVisiblePhotoIndex == 0,
                  "B03: Rejecting photo under descending sort preserves exact previous/next visible neighbors")

            // B04/B05: 重命名后保留 cameraSerial 且按文件名升序重排
            st.clearAllPhotoFilters()
            st.items = st.items.enumerated().map { idx, it in
                PhotoItem(
                    id: it.id, url: it.url, rating: it.rating, picked: it.picked,
                    colorLabel: it.colorLabel, rejected: it.rejected,
                    cameraSerial: idx == 2 ? "SN-ABC-999" : "",
                    fileFormat: it.fileFormat
                )
            }
            let rows = [
                BatchRenamePreviewRow(
                    id: st.items[2].id,
                    sourceURL: st.items[2].url,
                    destinationURL: bDir.appendingPathComponent("A_00.png"),
                    originalName: st.items[2].url.lastPathComponent,
                    newName: "A_00.png",
                    conflictReason: nil
                ),
                BatchRenamePreviewRow(
                    id: st.items[0].id,
                    sourceURL: st.items[0].url,
                    destinationURL: bDir.appendingPathComponent("B_01.png"),
                    originalName: st.items[0].url.lastPathComponent,
                    newName: "B_01.png",
                    conflictReason: nil
                ),
                BatchRenamePreviewRow(
                    id: st.items[1].id,
                    sourceURL: st.items[1].url,
                    destinationURL: bDir.appendingPathComponent("C_02.png"),
                    originalName: st.items[1].url.lastPathComponent,
                    newName: "C_02.png",
                    conflictReason: nil
                )
            ]
            st.filterCameraSerials = ["SN-ABC-999"]
            let renameOK = st.applyBatchRename(rows: rows)
            check(renameOK
                  && st.items[2].cameraSerial == "SN-ABC-999"
                  && st.visiblePhotoIndices.count == 1
                  && st.items[st.visiblePhotoIndices[0]].url.lastPathComponent == "A_00.png",
                  "B04/B05: Batch rename preserves cameraSerial for filtering and sorts items cleanly")
            st.clearAllPhotoFilters()
            st.sortAscending = true
            check(st.visiblePhotoIndices.map { st.items[$0].url.lastPathComponent } == ["A_00.png", "B_01.png", "C_02.png"],
                  "B05: Ascending fileName sort re-orders newly renamed files immediately")
        }

        // MARK: - 8. 预览视口、多窗口独立性与本地化（V01 / M01–M03 / M05–M07）
        do {
            let vDir = root.appendingPathComponent("viewport", isDirectory: true)
            try fm.createDirectory(at: vDir, withIntermediateDirectories: true)
            let pA = vDir.appendingPathComponent("A.png")
            let pB = vDir.appendingPathComponent("B.png")
            try makeSolidPNG(at: pA, r: 0.3)
            try makeSolidPNG(at: pB, r: 0.6)

            let s = AppState()
            let session = WorkspaceSessionState(persist: false)
            let _ = WorkspaceWindowModel(state: s, session: session)
            s.openFolder(vDir)
            try await wait { s.source != nil && !s.previewing }

            session.lockViewportOnSwitch = true
            s.oneToOne = true
            session.viewport.mode = .manual
            session.viewport.editedImageCenter = CGPoint(x: 0.28, y: 0.64)
            session.viewport.screenPixelsPerEditedPixel = 2.0
            s.select(1)
            try await wait { s.source != nil && s.currentIndex == 1 && !s.previewing }
            check(s.oneToOne && session.viewport.mode == .manual
                  && abs(session.viewport.editedImageCenter.x - 0.28) < 1e-4,
                  "V01: lockViewportOnSwitch preserves 1:1 and manual pan center across photo switches")

            session.lockViewportOnSwitch = false
            s.select(0)
            try await wait { s.source != nil && s.currentIndex == 0 && !s.previewing }
            check(!s.oneToOne && session.viewport.mode != .manual,
                  "V01: Default lockViewportOnSwitch = false resets zoom on photo switch")

            // M01/M02/M03
            let _ = WorkspaceWindow()
            let _ = WorkspaceWindow()
            let s1 = AppState(); let sess1 = WorkspaceSessionState(persist: false)
            let s2 = AppState(); let sess2 = WorkspaceSessionState(persist: false)
            let _ = WorkspaceWindowModel(state: s1, session: sess1)
            let _ = WorkspaceWindowModel(state: s2, session: sess2)
            let w1Token = UUID(); let w2Token = UUID()
            s1.openFolder(vDir)
            try await wait { s1.source != nil && !s1.previewing }
            s1.attachWindow(w1Token)
            s1.attachWindow(w2Token)
            s1.toggleCropMode()
            s1.detachWindow(w2Token)
            let cropKeptWhenOtherWindowClosed = s1.cropMode
            s1.detachWindow(w1Token)
            check(s1 !== s2 && cropKeptWhenOtherWindowClosed && !s1.cropMode,
                  "M01/M02: Window states stay independent and closing a secondary window preserves active crop until last window detaches")

            // M05/M07
            let pComma = ParameterInputPolicy.parse("1,5", in: -5...5)
            let pClamped = ParameterInputPolicy.parse("99", in: -5...5)
            let pInvalid = ParameterInputPolicy.parse("abc", in: -5...5)
            check(pComma?.value == 1.5 && pComma?.clamped == false
                  && pClamped?.value == 5.0 && pClamped?.clamped == true
                  && pInvalid == nil,
                  "M05/M07: ParameterInputPolicy parses comma decimals and reports clamped bounds")

            // M06
            check(L10n.translate("无色标", english: true) == "No Color Label"
                  && L10n.translate("1 星", english: true) == "1 Star"
                  && L10n.translate("2 星", english: true) == "2 Stars",
                  "M06: English localization translates '无色标' and singular/plural star counts accurately")
        }

        // MARK: - 9. AI 修图 Qwen 选项与小窗展开/收起路由
        do {
            let aiState = AppState()
            let aiSession = WorkspaceSessionState(persist: false)
            let aiModel = WorkspaceWindowModel(state: aiState, session: aiSession)
            let router = aiModel.router

            aiModel.perform(.qwenAIWorkspace)
            check(aiState.nativeAITab == .qwen
                  && aiState.showNativeAI
                  && !aiState.showNativeAISheet
                  && aiSession.mode == .edit
                  && aiSession.inspectorVisible,
                  "AI: qwenAIWorkspace opens AI popover cleanly on .qwen tab")

            aiState.nativeAIDraft.qwenInstruction = "电影胶片柔和高光"
            aiState.nativeAIDraft.qwenAutoCrop = false
            aiState.showNativeAI = false
            aiState.showNativeAISheet = true
            try await wait { router.presented == .nativeAI }
            check(router.presented == .nativeAI
                  && aiState.nativeAIDraft.qwenInstruction == "电影胶片柔和高光"
                  && !aiState.nativeAIDraft.qwenAutoCrop,
                  "AI: Expanding to sheet routes .nativeAI via WorkspaceSheetRouter while preserving Qwen draft")

            aiState.showNativeAI = true
            router.beginDismissal()
            router.didDismiss()
            check(!aiState.showNativeAISheet && aiState.showNativeAI,
                  "AI: Dismissing expanded AI sheet resets showNativeAISheet without clearing showNativeAI popover return state")

            let _ = NativeAIPopover()
            let _ = NativeAISheet()
            let _ = NativeAIWorkspaceView(expanded: true)
            let _ = NativeAIWorkspaceView(expanded: false)
        }

        // MARK: - 10. 裁剪秒进/退回复用、AI 统色探针与取消、并发 CoreText 水印及蒙版缓存隔离
        do {
            // 10a. 未裁剪图 toggleCropMode 同步复用 .edited -> .cropReference，cancelCrop 同步恢复缓存 .edited
            let cropDir = root.appendingPathComponent("crop_instant", isDirectory: true)
            try fm.createDirectory(at: cropDir, withIntermediateDirectories: true)
            let cURL = cropDir.appendingPathComponent("stage.png")
            try makeSolidPNG(at: cURL, r: 0.42, g: 0.38, b: 0.48, width: 240, height: 160)
            let cropState = AppState()
            cropState.openFolder(cropDir)
            try await wait { cropState.source != nil && !cropState.previewing && cropState.previewFrame?.key.purpose == .edited }
            let origFrameImg = cropState.previewFrame?.image
            cropState.toggleCropMode()
            let promotedInstantly = cropState.cropMode
                && !cropState.previewing
                && cropState.previewFrame?.key.purpose == .cropReference
                && cropState.previewFrame?.image === origFrameImg
            cropState.cancelCrop()
            let restoredInstantly = !cropState.cropMode
                && !cropState.previewing
                && cropState.previewFrame?.key.purpose == .edited
            check(promotedInstantly && restoredInstantly,
                  "PERF: Uncropped toggleCropMode promotes .edited synchronously and cancelCrop restores cached .edited (promoted=\(promotedInstantly), restored=\(restoredInstantly), cropMode=\(cropState.cropMode), previewing=\(cropState.previewing), purpose=\(String(describing: cropState.previewFrame?.key.purpose)))")

            // 10b. ColorMatchEngine.solve 剥离重算子/几何后快速收敛并响应 shouldCancel
            let srcCM = CIImage(color: CIColor(red: 0.18, green: 0.22, blue: 0.28))
                .cropped(to: CGRect(x: 0, y: 0, width: 320, height: 240))
            let refCM = CIImage(color: CIColor(red: 0.65, green: 0.50, blue: 0.34))
                .cropped(to: CGRect(x: 0, y: 0, width: 320, height: 240))
            var heavyBase = EditParams()
            heavyBase.aiDenoise = 50
            heavyBase.rotation = 90
            heavyBase.cropW = 0.8
            heavyBase.cropH = 0.8
            var subjMask = Mask()
            subjMask.id = NeuralAestheticEngine.aiSubjectMaskID
            subjMask.kind = .subject
            subjMask.enabled = true
            subjMask.adjust.exposure = 0.3
            var skyMask = Mask()
            skyMask.id = NeuralAestheticEngine.aiSkyMaskID
            skyMask.kind = .sky
            skyMask.enabled = true
            skyMask.adjust.exposure = -0.3
            heavyBase.masks = [subjMask, skyMask]

            let t0 = CFAbsoluteTimeGetCurrent()
            let cmRes = ColorMatchEngine.solve(source: srcCM, reference: refCM, base: heavyBase, options: ColorMatchOptions())
            let cmElapsed = CFAbsoluteTimeGetCurrent() - t0
            let cmCancelled = ColorMatchEngine.solve(source: srcCM, reference: refCM, base: heavyBase,
                                                     options: ColorMatchOptions(), shouldCancel: { true })
            check(cmElapsed < 2.0
                  && cmRes.finalDeltaE < cmRes.initialDeltaE
                  && cmCancelled.params == heavyBase
                  && cmCancelled.changedGroups.isEmpty,
                  String(format: "PERF: ColorMatchEngine.solve strips heavy ops/geometry (%.3fs, ΔE %.1f→%.1f) and honors shouldCancel",
                         cmElapsed, cmRes.initialDeltaE, cmRes.finalDeltaE))

            // 10c. Engine.applyWatermark 使用 CoreText 在后台并发渲染安全无死锁
            var wmSettings = ExportSettings()
            wmSettings.watermarkEnabled = true
            wmSettings.watermarkKind = "text"
            wmSettings.watermarkText = "Phos © 2026"
            wmSettings.watermarkScale = 0.08
            wmSettings.watermarkOpacity = 0.8
            let wmResults = try await withThrowingTaskGroup(of: (Int, Int).self) { group in
                for _ in 0..<4 {
                    group.addTask {
                        let baseCI = CIImage(color: CIColor(red: 0.2, green: 0.2, blue: 0.2))
                            .cropped(to: CGRect(x: 0, y: 0, width: 300, height: 200))
                        let out = try Engine.applyWatermark(baseCI, wmSettings)
                        let ctx = CIContext()
                        guard let cg = ctx.createCGImage(out, from: out.extent, format: .RGBA8, colorSpace: Engine.srgb) else {
                            throw NSError(domain: "Audit100", code: 1001, userInfo: [NSLocalizedDescriptionKey: "CoreText watermark CGImage failed"])
                        }
                        return (cg.width, cg.height)
                    }
                }
                var sizes: [(Int, Int)] = []
                for try await sz in group { sizes.append(sz) }
                return sizes
            }
            check(wmResults.count == 4 && wmResults.allSatisfy { $0.0 == 300 && $0.1 == 200 },
                  "THREAD: Concurrent background Engine.applyWatermark text rendering succeeds with CoreText")

            // 10d. Engine.aiMask 在 photoCacheID == nil 时不跨图串缓存，且 deferColdVisionMasks 立即跳过
            let ext = CGRect(x: 0, y: 0, width: 512, height: 384)
            let bg = CIImage(color: CIColor(red: 0.12, green: 0.25, blue: 0.35)).cropped(to: ext)
            let spotLeft = CIFilter(name: "CIRadialGradient", parameters: [
                "inputCenter": CIVector(x: 120, y: 192),
                "inputRadius0": 50, "inputRadius1": 90,
                "inputColor0": CIColor(red: 0.95, green: 0.25, blue: 0.18),
                "inputColor1": CIColor(red: 0.12, green: 0.25, blue: 0.35, alpha: 0)
            ])!.outputImage!.cropped(to: ext).composited(over: bg)
            let spotRight = CIFilter(name: "CIRadialGradient", parameters: [
                "inputCenter": CIVector(x: 392, y: 192),
                "inputRadius0": 50, "inputRadius1": 90,
                "inputColor0": CIColor(red: 0.95, green: 0.25, blue: 0.18),
                "inputColor1": CIColor(red: 0.12, green: 0.25, blue: 0.35, alpha: 0)
            ])!.outputImage!.cropped(to: ext).composited(over: bg)
            var sharedSubj = Mask()
            sharedSubj.id = NeuralAestheticEngine.aiSubjectMaskID
            sharedSubj.kind = .foreground
            let deferredNil = Engine.aiMask(for: sharedSubj, extent: ext, analyzed: spotLeft,
                                            photoCacheID: nil, deferColdVisionMasks: true)
            let maskA = Engine.aiMask(for: sharedSubj, extent: ext, analyzed: spotLeft, photoCacheID: nil)
            let maskB = Engine.aiMask(for: sharedSubj, extent: ext, analyzed: spotRight, photoCacheID: nil)
            var maskDiff = 0.0
            if let maskA, let maskB {
                let w = 512, h = 384
                var bufA = [UInt8](repeating: 0, count: w * h * 4)
                var bufB = [UInt8](repeating: 0, count: w * h * 4)
                Engine.ctx.render(maskA, toBitmap: &bufA, rowBytes: w * 4, bounds: ext, format: .RGBA8, colorSpace: Engine.srgb)
                Engine.ctx.render(maskB, toBitmap: &bufB, rowBytes: w * 4, bounds: ext, format: .RGBA8, colorSpace: Engine.srgb)
                var sum = 0.0
                for i in 0..<(w * h) {
                    sum += abs(Double(bufA[i * 4]) - Double(bufB[i * 4])) / 255.0
                }
                maskDiff = sum / Double(w * h)
            }
            check(deferredNil == nil && maskA != nil && maskB != nil && maskDiff > 0.05,
                  String(format: "CACHE: Engine.aiMask skips cold deferred masks and avoids cross-photo bleed when photoCacheID is nil (diff=%.3f)", maskDiff))

            // 10e. 多选直接粘贴 / 粘贴全部 / 筛选隐藏全部勾选项 / Browse 无 source 复制粘贴
            let pDir = root.appendingPathComponent("paste_multi", isDirectory: true)
            try fm.createDirectory(at: pDir, withIntermediateDirectories: true)
            try makeSolidPNG(at: pDir.appendingPathComponent("p1.png"), r: 0.4)
            try makeSolidPNG(at: pDir.appendingPathComponent("p2.png"), r: 0.5)
            try makeSolidPNG(at: pDir.appendingPathComponent("p3.png"), r: 0.6)
            let mState = AppState()
            mState.openFolder(pDir)
            try await wait { !mState.folderLoading && mState.items.count == 3 && mState.source != nil && !mState.previewing }
            let idx1 = mState.items.firstIndex { $0.url.lastPathComponent == "p1.png" }!
            let idx2 = mState.items.firstIndex { $0.url.lastPathComponent == "p2.png" }!
            let idx3 = mState.items.firstIndex { $0.url.lastPathComponent == "p3.png" }!
            let p1 = mState.items[idx1], p2 = mState.items[idx2], p3 = mState.items[idx3]

            mState.select(idx1)
            try await wait { mState.source != nil && !mState.previewing }
            var copiedSrc = EditParams()
            copiedSrc.exposure = 0.85
            copiedSrc.contrast = 12
            copiedSrc.cropW = 0.6
            mState.commit(copiedSrc)
            check(mState.saveCurrent(), "MULTI-PASTE: save source edits on p1")
            mState.copyAdjustments()

            mState.select(idx2)
            try await wait { mState.source != nil && !mState.previewing }
            var p2Base = EditParams()
            p2Base.cropW = 0.72
            mState.commit(p2Base)
            check(mState.saveCurrent(), "MULTI-PASTE: save custom crop on p2")

            mState.select(idx3)
            try await wait { mState.source != nil && !mState.previewing }
            mState.selectedPhotos = [p1.id, p2.id, p3.id]
            mState.pasteAdjustments()
            await mState.batchTask?.value
            try await wait { !mState.syncRunning }

            let s2After = SidecarStore.load(for: p2.url)
            let s3After = SidecarStore.load(for: p3.url)
            check(abs((s2After?.params.exposure ?? 0) - 0.85) < 1e-4 &&
                  abs((s2After?.params.contrast ?? 0) - 12) < 1e-4 &&
                  abs((s2After?.params.cropW ?? 0) - 0.72) < 1e-4 &&
                  (s2After?.snapshots.contains { $0.name.contains("粘贴调整前") } == true),
                  "MULTI-PASTE: pasteAdjustments updates p2 tone while preserving crop and saving snapshot")
            check(abs((s3After?.params.exposure ?? 0) - 0.85) < 1e-4 &&
                  abs((s3After?.params.contrast ?? 0) - 12) < 1e-4 &&
                  abs(mState.params.exposure - 0.85) < 1e-4 &&
                  abs(mState.params.contrast - 12) < 1e-4 &&
                  (s3After?.snapshots.contains { $0.name.contains("粘贴调整前") } == true),
                  "MULTI-PASTE: pasteAdjustments updates current photo p3 disk + memory and saves snapshot")

            mState.pasteAllAdjustments()
            await mState.batchTask?.value
            try await wait { !mState.syncRunning }
            let s2All = SidecarStore.load(for: p2.url)
            let s3All = SidecarStore.load(for: p3.url)
            check(abs((s2All?.params.cropW ?? 0) - 0.6) < 1e-4 &&
                  abs((s3All?.params.cropW ?? 0) - 0.6) < 1e-4,
                  "MULTI-PASTE: pasteAllAdjustments applies all groups including crop to p2 and p3")

            mState.filterRating = 5
            check(mState.visibleSelectedPhotos.isEmpty &&
                  mState.hiddenSelectedPhotoCount == 3 &&
                  !mState.canPasteAdjustments,
                  "MULTI-PASTE: all checked photos hidden by filter disables canPasteAdjustments")
            mState.copiedParams?.exposure = -0.9
            mState.pasteAdjustments()
            await mState.batchTask?.value
            try await wait { !mState.syncRunning }
            check(abs((SidecarStore.load(for: p1.url)?.params.exposure ?? 0) - 0.85) < 1e-4 &&
                  abs((SidecarStore.load(for: p2.url)?.params.exposure ?? 0) - 0.85) < 1e-4 &&
                  abs((SidecarStore.load(for: p3.url)?.params.exposure ?? 0) - 0.85) < 1e-4,
                  "MULTI-PASTE: pasteAdjustments refuses to touch hidden checked photos or fall back to current")

            mState.filterRating = 0
            mState.selectedPhotos = []
            mState.select(idx1)
            try await wait { mState.source != nil && !mState.previewing }
            mState.source = nil
            mState.copiedParams = nil
            mState.copyAdjustments()
            check(mState.copiedParams != nil && abs((mState.copiedParams?.exposure ?? 0) - 0.85) < 1e-4,
                  "MULTI-PASTE: copyAdjustments works in Browse state when source is nil")
            mState.copiedParams?.exposure = 0.42
            mState.selectedPhotos = [p2.id, p3.id]
            mState.pasteAdjustments()
            await mState.batchTask?.value
            try await wait { !mState.syncRunning }
            check(abs((SidecarStore.load(for: p2.url)?.params.exposure ?? 0) - 0.42) < 1e-4 &&
                  abs((SidecarStore.load(for: p3.url)?.params.exposure ?? 0) - 0.42) < 1e-4,
                  "MULTI-PASTE: multi-select pasteAdjustments works in Browse state when source is nil")

            // 10f. v5.0.5 专项回归：旋转/翻转/消除点位、contrastPivot、toggleCropMode 预设悬停、refreshSynchronizedRecord、ColorMatch、suggestCrops
            // 1) rotateBy90(clockwise: true/false) + flipped + crop + retouchSpots
            let rotState = AppState()
            rotState.params = EditParams()
            rotState.params.cropX = 0.1; rotState.params.cropY = 0.2; rotState.params.cropW = 0.3; rotState.params.cropH = 0.4
            var healSpot = RetouchSpot(mode: .heal, pts: [[0.2, 0.75]], radius: 0.03, feather: 0.5, preGeometrySpace: true)
            healSpot.sourceX = 0.3
            healSpot.sourceY = 0.6
            rotState.params.retouchSpots = [healSpot]
            rotState.rotateBy90(clockwise: true)
            check(rotState.params.rotation == 270
                  && abs(rotState.params.cropX - 0.2) < 1e-6
                  && abs(rotState.params.cropY - 0.6) < 1e-6
                  && abs(rotState.params.cropW - 0.4) < 1e-6
                  && abs(rotState.params.cropH - 0.3) < 1e-6
                  && abs((rotState.params.retouchSpots[0].points[0][0]) - 0.75) < 1e-6
                  && abs((rotState.params.retouchSpots[0].points[0][1]) - 0.80) < 1e-6
                  && abs((rotState.params.retouchSpots[0].sourceX ?? -1) - 0.60) < 1e-6
                  && abs((rotState.params.retouchSpots[0].sourceY ?? -1) - 0.70) < 1e-6,
                  "V505: rotateBy90(clockwise: true) matches Engine.oriented CW and transforms crop + retouchSpots")
            rotState.rotateBy90(clockwise: false)
            check(rotState.params.rotation == 0
                  && abs(rotState.params.cropX - 0.1) < 1e-6
                  && abs(rotState.params.cropY - 0.2) < 1e-6
                  && abs((rotState.params.retouchSpots[0].points[0][0]) - 0.2) < 1e-6
                  && abs((rotState.params.retouchSpots[0].points[0][1]) - 0.75) < 1e-6,
                  "V505: rotateBy90(clockwise: false) round-trips crop + retouchSpots")
            rotState.flipHorizontal()
            check(rotState.params.flipped
                  && abs((rotState.params.retouchSpots[0].points[0][0]) - 0.8) < 1e-6
                  && abs((rotState.params.retouchSpots[0].sourceX ?? -1) - 0.7) < 1e-6,
                  "V505: flipHorizontal transforms retouchSpots points and sourceX")
            rotState.rotateBy90(clockwise: true)
            check(rotState.params.rotation == 90,
                  "V505: rotateBy90(clockwise: true) accounts for flipped (F o R(-90) == R(+90) o F)")

            // 2) contrastPivot range -50...50 across scaled / blended / AdjustableParameterSpec
            var pivotTarget = EditParams(); pivotTarget.contrastPivot = 30
            let pivotScaled = pivotTarget.scaled(by: 0.5)
            let pivotBlended = EditParams.blended(from: EditParams(), to: pivotTarget, amount: 1.0)
            let pivotSpec = AdjustableParameterSpec.all.first { $0.id == "contrastPivot" }
            check(abs(pivotScaled.contrastPivot - 15) < 1e-6
                  && abs(pivotBlended.contrastPivot - 30) < 1e-6
                  && pivotSpec?.range == (-50...50),
                  "V505: contrastPivot range -50...50 consistent across scaled, blended and shortcut spec")

            // 3) toggleCropMode must NOT reuse stale preview frame after presetPreviewParams hover
            mState.select(idx1)
            try await wait { mState.source != nil && !mState.previewing }
            let origRev = mState.previewFrame?.key.revision
            mState.presetPreviewParams = copiedSrc
            mState.toggleCropMode()
            try await wait { !mState.previewing }
            check(mState.cropMode && mState.previewFrame?.key.revision != origRev,
                  "V505: toggleCropMode invalidates stale frame when entering crop from preset hover preview")
            mState.cancelCrop()
            try await wait { !mState.previewing }

            // 4) refreshSynchronizedRecord clears AutoTone history state so Undo cannot resurrect it
            var autoHist = AutoToneHistoryState()
            autoHist.autoScene = SceneGuess(scene: .portrait, confidence: 0.9)
            mState.history.push(mState.params, metadata: nil, autoTone: autoHist)
            var syncedRecord = SidecarStore.load(for: p1.url)!
            syncedRecord.params.exposure = 0.33
            mState.refreshSynchronizedRecord(syncedRecord, updateCurrent: true)
            check(mState.history.currentAutoTone == nil,
                  "V505: refreshSynchronizedRecord pushes nil autoTone history state")

            // 5) ColorMatchEngine Stage 3 distribution metric & matchHSL == false preservation
            let wCM5 = 128, hCM5 = 64
            let srcCM5 = CIImage(color: CIColor(red: 0.15, green: 0.25, blue: 0.55, alpha: 1))
                .cropped(to: CGRect(x: 0, y: 0, width: wCM5, height: hCM5))
            let leftBright = CIImage(color: CIColor(red: 0.85, green: 0.55, blue: 0.30, alpha: 1))
                .cropped(to: CGRect(x: 0, y: 0, width: wCM5 / 2, height: hCM5))
            let rightDark = CIImage(color: CIColor(red: 0.20, green: 0.12, blue: 0.08, alpha: 1))
                .cropped(to: CGRect(x: wCM5 / 2, y: 0, width: wCM5 / 2, height: hCM5))
            let refCM5 = leftBright.composited(over: rightDark).cropped(to: CGRect(x: 0, y: 0, width: wCM5, height: hCM5))
            var baseCM5 = EditParams()
            baseCM5.hsl.red.sat = 22
            var cmOpts5 = ColorMatchOptions()
            cmOpts5.matchHSL = false
            cmOpts5.matchColorGrade = true
            let cmRes5 = ColorMatchEngine.solve(source: srcCM5, reference: refCM5, base: baseCM5, options: cmOpts5)
            check(abs(cmRes5.params.hsl.red.sat - 22) < 1e-6 && cmRes5.finalDeltaE <= cmRes5.initialDeltaE + 1e-3,
                  String(format: "V505: ColorMatch preserves user HSL when matchHSL=false and improves distribution ΔE (%.1f->%.1f)", cmRes5.initialDeltaE, cmRes5.finalDeltaE))

            // 6) RetouchEngine manual source point long stroke ROI covers full shifted stroke
            let longBase = CIImage(color: CIColor(red: 0.4, green: 0.4, blue: 0.4, alpha: 1))
                .cropped(to: CGRect(x: 0, y: 0, width: 200, height: 200))
            var longSpot = RetouchSpot(mode: .clone,
                                       pts: [[0.2, 0.2], [0.45, 0.2], [0.7, 0.2]],
                                       radius: 0.04, feather: 0.5, preGeometrySpace: true)
            longSpot.sourceX = 0.2
            longSpot.sourceY = 0.8
            let longOut = RetouchEngine.apply(longBase, spots: [longSpot], workingSpace: Engine.workingColorSpace)
            check(longOut.extent.width == 200 && longOut.extent.height == 200,
                  "V505: RetouchEngine.apply handles long manual-source clone stroke cleanly")
        }

        print("ALL AUDIT100 REGRESSION CHECKS PASSED: \(checks) checks")
        fflush(stdout)
    }
}
