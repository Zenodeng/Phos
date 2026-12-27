import AppKit
import Combine
import CoreImage
import Foundation
import ImageIO
import Metal
import Vision

/// Synthetic fixtures only. All writes, including the culling database, go to a fresh temporary tree.
@main @MainActor
struct MacCoreOptimizationTest {
    static func check(_ condition: Bool, _ message: String) {
        guard condition else { fatalError(message) }
        print("PASS", message)
        fflush(stdout)
    }

    static func wait(_ message: String, _ condition: () -> Bool) async throws {
        let start = Date()
        while !condition() {
            if Date().timeIntervalSince(start) > 45 { fatalError("Timeout \(message)") }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
    }

    static func red(_ image: CGImage?) -> Int {
        guard let image else { return -1 }
        let ci = CIImage(cgImage: image)
        var bytes = [UInt8](repeating: 0, count: 4)
        Engine.ctx.render(ci.applyingFilter("CIAreaAverage", parameters: ["inputExtent": CIVector(cgRect: ci.extent)]),
                          toBitmap: &bytes, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                          format: .RGBA8, colorSpace: Engine.srgb)
        return Int(bytes[0])
    }

    static func folders(_ root: URL, seed: URL) async throws {
        let fm = FileManager.default
        let old = root.appendingPathComponent("old"), new = root.appendingPathComponent("new")
        for dir in [old, new] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        let id = UUID()
        for n in 1...2 {
            let url = new.appendingPathComponent("\(n).jpg")
            try fm.copyItem(at: seed, to: url)
            var p = EditParams()
            p.exposure = n == 1 ? -1 : 1
            try SidecarStore.write(Sidecar(params: EditParams(), virtualCopies: [VirtualCopy(id: id, params: p)]), for: url)
        }
        for i in 0..<1200 { try fm.linkItem(at: seed, to: old.appendingPathComponent("\(i).jpg")) }
        let st = AppState()
        check(st.openFolder(old), "begin large scan")
        try await wait("old headers") { st.workMetrics.snapshot["scanHeader", default: 0] >= 20 }
        let before = st.workMetrics.snapshot["scanHeader", default: 0]
        check(st.openFolder(new), "replace scan")
        try await wait("new folder") {
            !st.folderLoading && st.items.count == 4 && st.workMetrics.snapshot["scanFinished"] == 2
        }
        let after = st.workMetrics.snapshot["scanHeader", default: 0] - 2
        print("CANCEL", before, after)
        check(before < 1200 && after < 1200 && after >= before, "old scan stops before completing")
        try await wait("four thumbnails") { st.items.allSatisfy { $0.thumb != nil } }
        let copies = st.items.filter(\.isVirtualCopy)
        let means = copies.map { red($0.thumb) }
        print("COPY", means)
        check(copies.count == 2 && copies[0].id != copies[1].id && copies.allSatisfy { $0.virtualCopyID == id && $0.hasEdits }
              && means[0] < means[1], "equal persisted copy UUIDs render independently")
        check(st.select(1) && st.params.exposure == -1, "first copy selection")
        st.params.exposure = -2
        check(st.saveCurrent(), "first copy save")
        try await wait("edited copy") { red(st.items[1].thumb) >= 0 && red(st.items[1].thumb) < means[0] }
        check(red(st.items[3].thumb) == means[1], "editing one copy keeps other preview")
        st.renameVirtualCopy(copies[0].id, name: "夜景")
        check(st.items[1].virtualCopyName == "夜景" && st.items[3].virtualCopyName != "夜景", "copy rename is source-specific")
        let master = st.items[0], moved = new.appendingPathComponent("renamed.jpg")
        let row = BatchRenamePreviewRow(id: master.id, sourceURL: master.url, destinationURL: moved,
                                        originalName: "1.jpg", newName: "renamed.jpg", conflictReason: nil)
        check(st.applyBatchRename(rows: [row]) && st.items[1].url == moved && st.items[1].hasEdits, "rename rekeys copy")
        check(st.undoLastBatchRename() && st.items[1].url == master.url, "rename undo restores copy")
        st.deleteVirtualCopy()
        check(st.items.count == 3 && st.items[2].id == copies[1].id, "delete one copy")
        check(st.restoreLastDeletedVirtualCopy() && st.items.count == 4, "restore one copy")
        check(st.openFolder(new), "reopen copies")
        try await wait("reopened thumbnails") {
            !st.folderLoading && st.items.count == 4 && st.items.allSatisfy { $0.thumb != nil }
        }
        check(red(st.items[1].thumb) < means[0] && red(st.items[3].thumb) == means[1], "copy previews survive reopen")
        let other = AppState()
        check(other.openFolder(new), "second window opens same folder")
        try await wait("other window") { !other.folderLoading && other.items.count == 4 && other.items.allSatisfy { $0.thumb != nil } }
        check(other.select(1) && other.params.exposure == -2, "read edited copy in second window")
        other.params.exposure = -1
        check(other.saveCurrent(), "cross-window save")
        try await wait("change notification") { red(st.items[1].thumb) == means[0] }
        check(red(st.items[3].thumb) == means[1], "cross-window isolation keeps other copy intact")
        other.params = EditParams()
        check(other.saveCurrent(), "reset copy")
        try await wait("reset thumbnail") { red(st.items[1].thumb) == red(st.items[0].thumb) }
        check(!st.items[1].hasEdits && st.items[3].hasEdits, "reset removes only its own edit badge")
        st.requestThumbnails([])
        st.setGridThumbnailDemand([])
        check(st.items.allSatisfy { $0.thumb == nil }, "clear detaches all visible thumbnails")
        other.suspendPreviewWork()
        st.suspendPreviewWork()
    }

    static func library(_ root: URL, seed: URL) async throws {
        let st = AppState()
        var list: [PhotoItem] = []
        for i in 0..<10000 {
            let index = (i * 7919) % 10000
            let leaf = index == 0 ? "中文_独一.jpg" : "DSC\(index).jpg"
            list.append(PhotoItem(url: root.appendingPathComponent(leaf), rating: index % 6))
        }
        st.items = list
        st.filterRating = 3
        let ordered = st.allPhotoIndicesInCurrentSortOrder
        check(st.visiblePhotoIndices == ordered.filter { list[$0].rating >= 3 }, "10k filtered order matches full natural sort")
        st.filterRating = 0
        st.librarySearchInput = "DSC9999"
        st.librarySearchInput = "独一"
        try await wait("latest query") { st.searchText == "独一" }
        check(st.visiblePhotoIndices == [0], "only latest background search is published")
        st.librarySearchInput = "DSC99"
        st.searchText = ""
        try await Task.sleep(nanoseconds: 180_000_000)
        check(st.visiblePhotoIndices.count == list.count && st.librarySearchInput.isEmpty, "explicit clear cancels in-flight query")
        st.items = [PhotoItem(url: seed, rating: 4, ratingIsDisplayFill: true), PhotoItem(url: root.appendingPathComponent("1.jpg"), rating: 2)]
        st.currentIndex = 0
        st.sortKey = .rating
        st.sortAscending = false
        check(st.visiblePhotoIndices == [0, 1], "display-only paired rating participates in sort")
        _ = st.facetSummary
        let builds = st.facetSummaryBuildCount
        var pubs = 0
        let sub = st.$items.dropFirst().sink { _ in pubs += 1 }
        defer { sub.cancel() }
        st.params.exposure = 0.4
        check(st.saveCurrent(), "save exposure")
        let persisted = try SidecarStore.read(for: seed)
        check(persisted?.rating == 0 && st.items[0].ratingIsDisplayFill && st.items[0].hasEdits && pubs == 1,
              "first save publishes one badge and persists zero stars")
        pubs = 0
        st.params.exposure = 0.5
        check(st.saveCurrent() && pubs == 0, "repeat tone save publishes no rows")
        _ = st.facetSummary
        check(builds == st.facetSummaryBuildCount, "edit badge and tone changes keep facets cached")
        var external = try SidecarStore.read(for: seed)!
        external.rating = 1
        external.picked = true
        external.keywords = ["湖边"]
        try SidecarStore.write(external, for: seed)
        st.params.exposure = 0.7
        check(st.saveCurrent() && pubs == 1 && st.items[0].picked && st.items[0].keywords == ["湖边"]
              && st.items[0].rating == 1 && !st.items[0].ratingIsDisplayFill && st.visiblePhotoIndices == [1, 0],
              "real metadata merge invalidates rating order exactly once")
        st.params = EditParams()
        check(st.saveCurrent() && !st.items[0].hasEdits, "reset persists badge removal")
    }

    static func batchEdits(_ root: URL, seed: URL) async throws {
        let fm = FileManager.default
        let folder = root.appendingPathComponent("sync")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let urls = (1...4).map { folder.appendingPathComponent("\($0).jpg") }
        for url in urls { try fm.copyItem(at: seed, to: url) }
        let copy = VirtualCopy(name: "copy", params: EditParams())
        try SidecarStore.write(Sidecar(params: EditParams(), virtualCopies: [copy]), for: urls[2])
        let first = AppState(), second = AppState()
        defer { first.suspendPreviewWork(); second.suspendPreviewWork() }
        check(first.openFolder(folder) && second.openFolder(folder), "batch windows open")
        try await wait("batch selection") {
            !first.folderLoading && !second.folderLoading && first.items.count == 5 && second.items.count == 5
                && first.preview != nil && second.preview != nil
        }
        let targets = [SyncTarget(urls[1]), SyncTarget(urls[2], copyID: copy.id)]
        check(second.select(1), "second window selects batch item")
        second.params.contrast = 12
        let draft = second.params
        var desired = EditParams()
        desired.exposure = 0.75
        await first.synchronize(desired, targets: targets, groups: [.tone])
        check(first.jobFailures.isEmpty && first.items.map(\.hasEdits) == [false, true, false, true, false],
              "only edited master and edited copy gain badges")
        let record = try SidecarStore.read(for: urls[2])
        check(record?.params == EditParams() && record?.virtualCopies.first?.params.exposure == 0.75
              && record?.virtualCopies.first?.snapshots.count == 1, "sync keeps master separate and creates one snapshot")
        check(second.params == draft && second.items[3].hasEdits, "other window keeps unsaved parameters while refreshing other rows")
        let stamp = OrganizeDirectoryIdentity.fileID(SidecarStore.url(for: urls[2]))
        await first.synchronize(desired, targets: targets, groups: [.tone])
        check(OrganizeDirectoryIdentity.fileID(SidecarStore.url(for: urls[2])) == stamp,
              "repeated sync does not touch the file or duplicate history")
        check(second.saveCurrent(), "save concurrent window draft")
        let merged = try SidecarStore.read(for: urls[1])
        check(merged?.params.exposure == 0.75 && merged?.params.contrast == 12, "concurrent draft and batch merge both changes")
        await first.synchronize(EditParams(), targets: targets, groups: [.tone])
        check(!first.items[1].hasEdits && !first.items[3].hasEdits && second.params == EditParams()
              && !second.items[3].hasEdits, "batch reset clears badges and refreshes clean window")
        second.params.exposure = -1
        await first.synchronize(desired, targets: [targets[0]], groups: [.tone])
        check(second.params.exposure == -1 && second.saveCurrent(), "same-slider conflict preserves local draft")
        let conflict = try SidecarStore.read(for: urls[1])
        check(conflict?.params.exposure == -1 && conflict?.snapshots.contains { $0.params.exposure == 0.75 } == true,
              "same-slider conflict preserves external version as a snapshot")
        let missing = SidecarStore.url(for: urls[3])
        let cancelled = WorkspaceCancellation()
        cancelled.cancel()
        let cancelledResult = BatchEditor.apply(desired, targets: [SyncTarget(urls[3])], groups: [.tone], cancellation: cancelled)
        check(cancelledResult.succeeded.isEmpty && !fm.fileExists(atPath: missing.path), "cancelled batch creates no file")
        let empty = BatchEditor.apply(EditParams(), to: [urls[3]], groups: [.tone])
        check(empty.unchanged.count == 1 && !fm.fileExists(atPath: missing.path), "no-op sync creates no file")
        let originalID = OrganizeDirectoryIdentity.fileID(urls[3])!
        try Data([99]).write(to: urls[3], options: .atomic)
        do {
            try AppState.commitBatchSidecarParams(desired, for: SyncTarget(urls[3]), snapshotName: "test", sourceIdentity: originalID)
            fatalError("stale source accepted")
        } catch {}
        check(!fm.fileExists(atPath: missing.path), "source changed since analysis blocks save")
        let corrupt = Data("invalid".utf8)
        try corrupt.write(to: missing)
        let rejected = BatchEditor.apply(desired, to: [urls[3]], groups: [.tone])
        check(try rejected.failures.count == 1 && Data(contentsOf: missing) == corrupt,
              "corrupt sidecar protected during batch")
    }

    static func synchronizedDrafts(_ root: URL, seed: URL) async throws {
        let folder = root.appendingPathComponent("same-window-batch")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let requested = folder.appendingPathComponent("photo.jpg")
        try FileManager.default.copyItem(at: seed, to: requested)
        let state = AppState()
        defer { state.suspendPreviewWork() }
        check(state.openFolder(folder), "open same-window batch target")
        try await wait("same-window batch preview") {
            !state.folderLoading && state.items.count == 1 && state.preview != nil
        }
        let url = state.current!.url
        check(url.resolvingSymlinksInPath().standardizedFileURL == requested.resolvingSymlinksInPath().standardizedFileURL,
              "batch target resolves to the original fixture")
        let changed = [SyncTarget.Identity(url: url, copyID: nil): true]
        var incoming = EditParams()
        incoming.exposure = 0.5
        var record = Sidecar(params: incoming, rating: 4, picked: true, keywords: ["color"])
        try SidecarStore.write(record, for: url)
        state.applyBatchEditBadges(changed)
        check(state.currentKeywords == record.keywords && state.current?.keywords == record.keywords
              && state.current?.picked == true && state.current?.rating == 4 && state.params == incoming,
              "batch completion adopts the current row and its keywords together")
        state.params.exposure = 0.25
        state.discardUnsavedCurrentChangesAndContinue()
        check(state.params == incoming && state.current?.rating == 4 && state.current?.picked == true
              && state.currentKeywords == record.keywords && state.current?.keywords == record.keywords,
              "discard restores the batch metadata and edit baseline")

        // The user moves a different slider between starting a batch and its completion.
        state.params.contrast = 11
        record.params.exposure = 0.75
        record.keywords = ["batch"]
        try SidecarStore.write(record, for: url)
        state.applyBatchEditBadges(changed)
        check(state.params.contrast == 11, "same-window batch return preserves a new slider draft")
        check(state.saveCurrent(), "same-window draft saved")
        let result = try SidecarStore.read(for: url)
        check(result?.params.exposure == 0.75 && result?.params.contrast == 11
              && result?.picked == true && result?.rating == 4 && result?.keywords == ["batch"],
              "same-window draft merges the batch without losing metadata")
        state.params.exposure = -0.5
        record.params.contrast = 11
        record.params.exposure = 1.25
        try SidecarStore.write(record, for: url)
        state.applyBatchEditBadges(changed)
        check(state.params.exposure == -0.5 && state.saveCurrent(), "local overlapping slider draft survives")
        let conflict = try SidecarStore.read(for: url)
        check(conflict?.params.exposure == -0.5 && conflict?.snapshots.contains { $0.params.exposure == 1.25 } == true,
              "same-window overlap stores the batch version in a conflict snapshot")
    }

    static func metadataDuringDeferredSave(_ root: URL, seed: URL) async throws {
        let folder = root.appendingPathComponent("metadata-during-save")
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for i in 1...6 { try fm.copyItem(at: seed, to: folder.appendingPathComponent("\(i).jpg")) }
        let st = AppState()
        defer { st.suspendPreviewWork() }
        check(st.openFolder(folder), "open batch and deferred edit fixture")
        try await wait("batch and deferred save ready") {
            !st.folderLoading && st.items.count == 6 && st.preview != nil
        }
        let url = st.current!.url
        check(st.submitMetadata(.rate(5, toggle: false), ids: st.items.map(\.id), title: "批量评分")
              && st.metadataWriting, "start rating six photos before a large edit")
        st.params.exposure = 1.25
        st.params.masks = (0..<250).map { _ in var mask = Mask(); mask.enabled = false; return mask }
        let expectedIDs = st.params.masks.map(\.id)
        st.endEdit()
        check(st.preparingSidecar, "large edit and rating overlap")
        try await wait("rating and deferred edit finished") { !st.metadataWriting && !st.preparingSidecar }
        var saved = try SidecarStore.read(for: url)!
        check(saved.rating == 5 && saved.params.exposure == 1.25 && saved.params.masks.map(\.id) == expectedIDs,
              "batch and background edit both persist without a second save")

        // Reproduce the metadata-first ordering independently of relative worker speed.
        // Publish a completed keyword write while the queued edit cannot yet run.
        st.params.exposure = -0.75
        st.endEdit()
        saved.keywords = ["keep"]
        try SidecarStore.write(saved, for: url)
        st.currentKeywords = saved.keywords
        st.syncCurrentSnapshotAfterBatchMetadata()
        try await wait("new baseline and prepared tone") { !st.preparingSidecar }
        saved = try SidecarStore.read(for: url)!
        check(saved.rating == 5 && saved.params.exposure == -0.75 && saved.keywords == ["keep"]
              && saved.params.masks.map(\.id) == expectedIDs, "metadata-first ordering preserves tone, mask IDs and keyword")

        // An intervening, unfinished gesture must not be included in that retry.
        st.params.exposure = 0.5
        st.endEdit()
        st.params.exposure = 0.8
        saved.keywords = ["keep", "review"]
        try SidecarStore.write(saved, for: url)
        st.currentKeywords = saved.keywords
        st.syncCurrentSnapshotAfterBatchMetadata()
        let prior = try Data(contentsOf: SidecarStore.url(for: url))
        try await wait("unconfirmed gesture") { !st.preparingSidecar }
        check(try st.params.exposure == 0.8 && Data(contentsOf: SidecarStore.url(for: url)) == prior,
              "metadata retry never writes a stale or in-progress gesture")
        st.endEdit()
        try await wait("finish later gesture") { !st.preparingSidecar }
        let latest = try SidecarStore.read(for: url)!
        check(latest.params.exposure == 0.8 && latest.keywords == saved.keywords && latest.rating == 5
              && latest.params.masks.map(\.id) == expectedIDs, "ending later gesture writes the latest tone and metadata")
    }

    static func ratingDuringEdit(_ root: URL, seed: URL) async throws {
        let folder = root.appendingPathComponent("rating-draft")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for number in 1...6 {
            try FileManager.default.copyItem(at: seed, to: folder.appendingPathComponent("\(number).jpg"))
        }
        let state = AppState()
        defer { state.suspendPreviewWork() }
        check(state.openFolder(folder), "open async rating targets")
        try await wait("rating draft preview") {
            !state.folderLoading && state.items.count == 6 && state.preview != nil
        }
        let url = state.current!.url
        check(state.submitMetadata(.rate(5, toggle: false), ids: state.items.map(\.id), title: "批量评分")
              && state.metadataWriting, "start async rating before adjusting exposure")
        // No await between submitting the batch and editing. This places the
        // draft before the completion handler regardless of worker timing.
        state.params.exposure = 1.25
        try await wait("rating finished") { !state.metadataWriting }
        check(state.params.exposure == 1.25 && state.current?.rating == 5 && state.saveCurrent(),
              "rating completion keeps new exposure pending")
        let first = try SidecarStore.read(for: url)
        check(first?.params.exposure == 1.25 && first?.rating == 5,
              "readback preserves both the rating and the new exposure")
        check(state.submitMetadata(.keyword("review", adding: true), ids: state.items.map(\.id), title: "批量关键词")
              && state.metadataWriting, "start async keyword before adjusting contrast")
        state.params.contrast = 9
        try await wait("keyword finished") { !state.metadataWriting }
        state.discardUnsavedCurrentChangesAndContinue()
        check(state.params.exposure == 1.25 && state.params.contrast == 0 && state.current?.rating == 5
              && state.currentKeywords == ["review"], "discard restores saved tone and new metadata")
        check(state.select(1) && state.select(0), "reopen rated photo")
        let disk = try SidecarStore.read(for: url)
        check(disk?.params == state.params && disk?.keywords == state.currentKeywords && disk?.rating == 5,
              "switched photo matches persisted tone, rating and keyword")
    }

    static func replacement(_ root: URL, seed: URL) async throws {
        let fm = FileManager.default
        let folder = root.appendingPathComponent("replace")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let a = folder.appendingPathComponent("a.jpg")
        try fm.copyItem(at: seed, to: a)
        try fm.copyItem(at: seed, to: folder.appendingPathComponent("b.jpg"))
        var adjusted = EditParams()
        adjusted.exposure = 0.6
        try SidecarStore.write(Sidecar(params: EditParams(), virtualCopies: [VirtualCopy(params: adjusted)]), for: a)
        let state = AppState()
        check(state.openFolder(folder), "open replacement fixtures")
        try await wait("first preview") {
            !state.folderLoading && state.items.count == 3 && state.preview != nil
                && state.items[0].thumb != nil && state.items[1].thumb != nil
        }
        let prior = red(state.preview)
        check(prior > 30 && state.items[1].isVirtualCopy && red(state.items[1].thumb) > 30 && state.select(2),
              "leave cached source and custom copy")
        try await wait("second preview") { state.preview != nil && state.currentIndex == 2 }
        var options = ExportSettings()
        options.format = "jpg"
        let other = root.appendingPathComponent("blue.jpg")
        try Engine.write(CIImage(color: .blue).cropped(to: CGRect(x: 0, y: 0, width: 480, height: 320)),
                         to: other, settings: options)
        try Data(contentsOf: other).write(to: a, options: .atomic)
        check(state.select(0) && state.preview == nil, "same pathname replacement cannot reuse prior frame")
        check(state.items[1].thumb == nil, "old custom thumbnail detached on replacement")
        try await wait("new file") { state.preview != nil && state.items[0].thumb != nil && state.items[1].thumb != nil }
        check((0..<20).contains(red(state.items[1].thumb)), "replacement refreshes custom thumbnail")
        check(red(state.preview) < 20 && red(state.items[0].thumb) < 20, "resolving a replacement refreshes preview and thumbnail")
        state.suspendPreviewWork()
        check(state.items.allSatisfy { $0.thumb == nil }, "suspend releases visible thumbnails")
    }

    static func indexedSidecars(_ root: URL) throws {
        let folder = root.appendingPathComponent("indexed-sidecars")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let image = folder.appendingPathComponent("夏日 #2.e\u{0301}.A.B.ARW")
        let stem = image.deletingPathExtension()
        let modern = image.appendingPathExtension("rawforge.json")
        let legacy = stem.appendingPathExtension("rawforge.json")
        let fullXMP = image.appendingPathExtension("XMP")
        let bareXMP = stem.appendingPathExtension("xmp")
        func record(_ rating: Int) -> Sidecar { Sidecar(params: EditParams(), rating: rating) }
        try JSONEncoder().encode(record(5)).write(to: modern)
        try JSONEncoder().encode(record(4)).write(to: legacy)
        try Data(XMPSidecar.serialize(record(3)).utf8).write(to: fullXMP)
        try Data(XMPSidecar.serialize(record(2)).utf8).write(to: bareXMP)
        func lookup(_ source: URL, _ files: [URL], sensitive: Bool) -> Int? {
            let index = Dictionary(uniqueKeysWithValues: files.map { (PhotoFileKey.path($0, sensitive: sensitive), $0) })
            return CardDirectoryScanner.loadSidecarIfIndexed(for: source, sidecarMap: index,
                                                              cameraModel: "", caseSensitive: sensitive)?.rating
        }
        let otherCase = folder.appendingPathComponent(image.lastPathComponent.lowercased())
        for sensitive in [true, false] {
            let input = sensitive ? image : otherCase
            check(lookup(input, [modern, legacy, fullXMP, bareXMP], sensitive: sensitive) == 5,
                  "indexed full JSON takes precedence on Unicode paths, sensitive=\(sensitive)")
            check(lookup(input, [legacy, fullXMP, bareXMP], sensitive: sensitive) == 4,
                  "legacy JSON remains readable on multi-dot paths, sensitive=\(sensitive)")
            check(lookup(input, [fullXMP, bareXMP], sensitive: sensitive) == 3,
                  "uppercase full-name XMP precedes legacy XMP, sensitive=\(sensitive)")
            check(lookup(input, [bareXMP], sensitive: sensitive) == 2,
                  "legacy XMP remains readable, sensitive=\(sensitive)")
        }
        check(lookup(otherCase, [modern, legacy, fullXMP, bareXMP], sensitive: true) == nil,
              "case-sensitive lookup never adopts another file's edit")
        let damaged = Data("{".utf8)
        try damaged.write(to: modern)
        check(lookup(image, [modern, legacy], sensitive: true) == nil,
              "damaged indexed record never falls through to a stale JSON")
        check(lookup(image, [modern, legacy, fullXMP], sensitive: true) == 3,
              "damaged indexed record retains existing XMP fallback")
        check(try Data(contentsOf: modern) == damaged, "index lookup leaves corrupt bytes intact")
    }

    static func sidecars(_ root: URL) throws {
        let source = root.appendingPathComponent("transaction.jpg")
        let path = SidecarStore.url(for: source)
        let legacy = source.deletingPathExtension().appendingPathExtension("rawforge.json")
        var record = Sidecar(params: EditParams())
        record.rating = 1
        let original = try JSONEncoder().encode(record)
        try original.write(to: legacy)
        var calls = 0
        let rating = try SidecarStore.updating(for: source) { old in
            var updated = old!
            calls += 1
            if calls == 1 {
                var external = updated
                external.rating = 5
                try JSONEncoder().encode(external).write(to: path, options: .atomic)
            }
            updated.picked = true
            return (updated, updated.rating)
        }
        check(calls == 2 && rating == 5 && SidecarStore.load(for: source)?.picked == true, "legacy to modern external change remerged")
        check(try Data(contentsOf: legacy) == original, "legacy preserved")
        let broken = Data("{".utf8)
        do {
            try SidecarStore.updating(for: source) { old -> (Sidecar, Void) in
                try broken.write(to: path, options: .atomic)
                return (old!, ())
            }
            fatalError("corrupt record was overwritten")
        } catch {}
        check(try Data(contentsOf: path) == broken, "corrupt replacement remains byte-identical")
        try original.write(to: path, options: .atomic)
        let plan = try SidecarStore.prepare(for: source) { saved -> (Sidecar?, Void) in
            var next = saved!
            next.picked = true
            return (next, ())
        }
        var external = record
        external.rating = 4
        let bytes = try JSONEncoder().encode(external)
        try bytes.write(to: path, options: .atomic)
        check(try !SidecarStore.commit(plan) && Data(contentsOf: path) == bytes, "prepared save rejects changed disk bytes")
        try original.write(to: path, options: .atomic)
        var attempts = 0
        do {
            try SidecarStore.updating(for: source) { old -> (Sidecar, Void) in
                attempts += 1
                var next = old!
                next.rating += 1
                try JSONEncoder().encode(next).write(to: path, options: .atomic)
                return (old!, ())
            }
            fatalError("repeated conflict overwritten")
        } catch {}
        check(attempts == 2 && SidecarStore.load(for: source)?.rating == 3, "repeated changes stop writes")
    }

    static func termination(_ root: URL, seed: URL) async throws {
        let folder = root.appendingPathComponent("immediate-quit")
        let a = folder.appendingPathComponent("a.jpg"), b = folder.appendingPathComponent("b.jpg")
        let clean = folder.appendingPathComponent("clean.jpg")
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for url in [a, b, clean] { try fm.copyItem(at: seed, to: url) }
        var params = EditParams()
        params.masks = (0..<12).map { _ in var mask = Mask(); mask.enabled = false; return mask }
        for url in [a, b] { try SidecarStore.write(Sidecar(params: params), for: url) }
        let first = AppState(), second = AppState(), untouched = AppState()
        let states = [first, second, untouched]
        defer { for st in states { st.suspendPreviewWork() } }
        for st in states {
            guard st.openFolder(folder) else { fatalError("open quit fixture") }
        }
        try await wait("load exit fixtures") { states.allSatisfy { !$0.folderLoading && $0.source != nil } }
        check(second.select(1) && untouched.select(2), "open independent windows before quit")
        try await wait("second and clean windows") { second.source != nil && untouched.source != nil }
        check(first.params.masks.count == 12 && second.params.masks.count == 12 && untouched.params.masks.isEmpty,
              "two large records and one untouched photo")
        let delegate: NSApplicationDelegate = PhosAppDelegate()
        func requestQuit() -> NSApplication.TerminateReply {
            delegate.applicationShouldTerminate?(NSApplication.shared) ?? .terminateNow
        }
        let path = SidecarStore.url(for: a)
        let old = try Data(contentsOf: path)
        first.params.exposure = 0.25
        first.endEdit()
        first.params.exposure = 1.25
        first.endEdit()
        second.params.exposure = -0.75
        second.endEdit()
        check(try first.preparingSidecar && second.preparingSidecar && Data(contentsOf: path) == old,
              "quit can arrive before asynchronous preparation starts")
        let broken = Data("{".utf8)
        try broken.write(to: path, options: .atomic)
        check(requestQuit() == .terminateCancel, "one failed window cancels app termination")
        check(try first.saveFailurePending != nil && first.params.exposure == 1.25 && Data(contentsOf: path) == broken,
              "canceled quit retains latest edit without replacing a damaged record")
        check(try SidecarStore.read(for: b)?.params.exposure == -0.75, "other window saves even when quit is canceled")
        try await wait("quit invalidated stale encodes") { !first.preparingSidecar && !second.preparingSidecar }
        check(try requestQuit() == .terminateCancel && Data(contentsOf: path) == broken,
              "quit remains blocked after failed preparation drains")
        try old.write(to: path, options: .atomic)
        check(try requestQuit() == .terminateNow && SidecarStore.read(for: a)?.params.exposure == 1.25
              && first.saveFailurePending == nil, "retry quit saves latest edit after repair")
        let saved = try Data(contentsOf: path)
        first.params.exposure = 0.75
        first.endEdit()
        first.discardUnsavedCurrentChangesAndContinue()
        check(try requestQuit() == .terminateNow && Data(contentsOf: path) == saved,
              "explicit discard is not resurrected at quit")
        first.params.exposure = -1.5
        first.endEdit()
        first.toggleCropMode()
        check(try first.cropSession != nil && SidecarStore.read(for: a)?.params.exposure == -1.5,
              "entering crop flushes the preceding interaction")
        let beforeCrop = try Data(contentsOf: path)
        first.params.exposure = 0.75
        check(try requestQuit() == .terminateNow && Data(contentsOf: path) == beforeCrop,
              "quit does not silently commit an unconfirmed crop draft")
        first.cancelCrop()
        first.params.exposure = 0.9
        first.endEdit()
        let window = NSWindow(contentRect: NSRect(x: -8000, y: -8000, width: 100, height: 100),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderBack(nil)
        defer { window.orderOut(nil); window.close() }
        check(try window.isVisible && first.confirmLeaveCurrentPhotoInUI(on: window)
              && SidecarStore.read(for: a)?.params.exposure == 0.9, "window close preflight saves before the window disappears")
        try await wait("close flush drains pending work") { !first.preparingSidecar }
        check(try requestQuit() == .terminateNow && !fm.fileExists(atPath: SidecarStore.url(for: clean).path)
              && SidecarStore.read(for: a)?.params.exposure == 0.9 && SidecarStore.read(for: b)?.params.exposure == -0.75,
              "no late overwrite after close and no record created for a clean photo")
    }

    static func largeSidecars(_ root: URL, seed: URL) async throws {
        let fm = FileManager.default
        let folder = root.appendingPathComponent("large-saves")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let a = folder.appendingPathComponent("a.jpg")
        let b = folder.appendingPathComponent("b.jpg")
        for file in [a, b] { try fm.copyItem(at: seed, to: file) }
        var params = EditParams()
        params.masks = (0..<50).map { _ in var mask = Mask(); mask.enabled = false; return mask }
        let copies = (0..<50).map { VirtualCopy(name: "Copy \($0)") }
        let path = SidecarStore.url(for: a)
        try SidecarStore.write(Sidecar(params: params, virtualCopies: copies), for: a)
        let initialBytes = try Data(contentsOf: path)
        let st = AppState()
        defer { st.suspendPreviewWork() }
        check(st.openFolder(folder), "open folder with a large record")
        try await wait("large record selected") {
            !st.folderLoading && st.items.count == 52 && st.source != nil && st.preview != nil
        }
        check(st.current?.url.lastPathComponent == "a.jpg" && st.params.masks.count == 50, "large record loaded")
        let before = st.workMetrics.snapshot["sidecarWrite", default: 0]
        let start = DispatchTime.now().uptimeNanoseconds
        for n in 1...12 {
            st.params.exposure = Double(n) / 10
            st.endEdit()
        }
        let submitted = DispatchTime.now().uptimeNanoseconds
        check(try st.preparingSidecar && Data(contentsOf: path) == initialBytes, "slider returns before large encoding and commit")
        try await wait("large record save") { !st.preparingSidecar }
        print("LARGE_SAVE_12", initialBytes.count, "submitMs", Double(submitted - start) / 1e6,
              "totalMs", Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
        let disk = try SidecarStore.read(for: a)
        check(st.workMetrics.snapshot["sidecarPreparedCommit"] == 1 && st.workMetrics.snapshot["sidecarWrite"] == before + 1
              && disk?.params.exposure == 1.2 && disk?.virtualCopies.map(\.id) == copies.map(\.id),
              "twelve edits coalesce to a single current save with all virtual copies")
        st.params.exposure = 1.3
        st.endEdit()
        st.undo()
        try await wait("undo invalidates queued save") { !st.preparingSidecar }
        check(try st.params.exposure == 1.2 && SidecarStore.read(for: a)?.params.exposure == 1.2, "undo cancels older preparation")
        st.params.exposure = -0.85
        st.endEdit()
        st.discardUnsavedCurrentChangesAndContinue()
        try await wait("discard cancels save") { !st.preparingSidecar }
        check(try st.params.exposure == 1.2 && SidecarStore.read(for: a)?.params.exposure == 1.2, "discard cancels pending edits")
        st.params.exposure = 1.4
        st.endEdit()
        var other = disk!
        other.params.contrast = 0.8
        try SidecarStore.write(other, for: a)
        let last = st.items.firstIndex { $0.url.lastPathComponent == "b.jpg" }!
        check(st.select(last), "switch flushes pending record")
        try await wait("leave large record") { !st.preparingSidecar && st.source != nil }
        let merged = try SidecarStore.read(for: a)!
        check(merged.params.exposure == 1.4 && merged.params.contrast == 0.8
              && !fm.fileExists(atPath: SidecarStore.url(for: b).path), "switch merges external edits without overwriting target")
        check(st.select(0), "return to large record")
        try await wait("reopen large record") { st.source != nil }
        st.params.exposure = -1.4
        st.endEdit()
        let broken = Data("{".utf8)
        try broken.write(to: path, options: .atomic)
        try await wait("damaged during preparation") { !st.preparingSidecar }
        check(try !st.select(last) && st.params.exposure == -1.4 && st.currentIndex == 0 && Data(contentsOf: path) == broken,
              "corrupt replacement blocks navigation and preserves draft plus disk bytes")
        try JSONEncoder().encode(merged).write(to: path, options: .atomic)
        check(try st.saveCurrent() && SidecarStore.read(for: a)?.params.exposure == -1.4, "retry recovers latest draft after repair")
        let repaired = try Data(contentsOf: path)
        st.params.exposure = 0.4
        st.endEdit()
        try Data(contentsOf: b).write(to: a, options: .atomic)
        try await wait("source replaced during preparation") { !st.preparingSidecar }
        check(try !st.select(last) && st.params.exposure == 0.4 && Data(contentsOf: path) == repaired,
              "a replacement original rejects both prepared and synchronous saves")
        st.discardUnsavedCurrentChangesAndContinue()
    }

    /// Preserve the scalar sliding sum in each direction, including clamped edges.
    static func fusionWeights() {
        func blurLine(_ input: [Float], radius: Int) -> [Float] {
            func sample(_ x: Int) -> Float { input[min(input.count - 1, max(0, x))] }
            var sum: Float = 0
            for x in -radius...radius { sum += sample(x) }
            var result: [Float] = []
            for x in input.indices {
                result.append(sum / Float(2 * radius + 1))
                sum += sample(x + radius + 1) - sample(x - radius)
            }
            return result
        }
        for (w, h, r) in [(1, 7, 3), (7, 1, 3), (4, 2, 0), (2, 3, 12), (13, 17, 6),
                          (31, 16, 8), (1024, 33, 12), (2047, 23, 8)] {
            var input = [Float]()
            for i in 0..<(w * h) { input.append(Float((i * 7919) % 65537 - 31337) / 33521) }
            var expected = input
            if w > 1 && h > 1 && r > 0 {
                let rows = (0..<h).map { y in
                    blurLine(Array(input[(y * w)..<((y + 1) * w)]), radius: r)
                }
                for x in 0..<w {
                    let column = blurLine(rows.map { $0[x] }, radius: r)
                    for y in 0..<h { expected[y * w + x] = column[y] }
                }
            }
            Engine.boxBlur(&input, w: w, h: h, radius: r)
            check(input.map(\.bitPattern) == expected.map(\.bitPattern),
                  "fusion weights match scalar reference \(w)x\(h) radius \(r)")
        }
    }

    static func texturePool() {
        let engine = MetalEngine.shared
        guard let queue = engine.commandQueue else {
            print("SKIP Metal unavailable")
            return
        }
        engine.clearTexturePool()
        let late = queue.makeCommandBuffer()!
        let a = engine.borrowPrivateTexture(width: 257, height: 263, commandBuffer: late)!
        engine.clearTexturePool()
        late.commit()
        late.waitUntilCompleted()
        check(late.status == .completed && engine.texturePoolStatistics.bytes == 0,
              "in-flight Metal work cannot refill a purged texture pool")
        let fresh = queue.makeCommandBuffer()!
        let b = engine.borrowPrivateTexture(width: a.width, height: a.height, commandBuffer: fresh)!
        fresh.commit()
        fresh.waitUntilCompleted()
        let bytes = max(b.allocatedSize, b.width * b.height * 8)
        check(engine.texturePoolStatistics.count == 1 && engine.texturePoolStatistics.bytes == bytes,
              "Metal bytes include actual alignment")
        let reuse = queue.makeCommandBuffer()!
        let c = engine.borrowPrivateTexture(width: b.width, height: b.height, commandBuffer: reuse)!
        check(c === b && engine.texturePoolStatistics.bytes == 0, "borrowing a recycled texture debits its actual cost")
        reuse.commit()
        reuse.waitUntilCompleted()
        engine.clearTexturePool()
    }

    static func cacheAndGeometry(_ chart: CIImage) async throws {
        let engine = MetalEngine.shared
        let prior = engine.ciContext
        for _ in 0..<24 { engine.purgeAfterPhotoSwitch() }
        try await wait("deferred switch cleanup") { !engine.hasPendingSwitchPurge }
        check(engine.ciContext !== prior, "periodic switch cleanup refreshes the interactive context")
        engine.purgeAfterPhotoSwitch()
        engine.purgeGPUCaches()
        let synchronous = engine.ciContext
        try await Task.sleep(nanoseconds: 80_000_000)
        check(engine.ciContext === synchronous && !engine.hasPendingSwitchPurge,
              "a late periodic purge cannot replace the memory-pressure context")
        let lru = BoundedCache<Int, Int>(capacity: 4, byteLimit: 10) { $0 }
        lru[1] = 3
        lru[2] = 4
        _ = lru[1]
        lru[3] = 6
        check(lru[2] == nil && lru[1] == 3 && lru.statistics.bytes == 9 && lru.statistics.evictions == 1,
              "weighted eviction uses recency")
        lru[3] = 99
        check(lru[3] == nil && lru[1] == 3 && lru.statistics.bytes == 3, "oversized replacement drops old value")
        check(lru.statistics.byteEvictions == 1 && lru.statistics.countEvictions == 0 && lru.statistics.oversized == 1,
              "weight limit and oversized insertions counted separately")
        for n in 2...5 { lru[n] = 1 }
        check(lru.statistics.countEvictions == 1 && lru.count == 4, "count limit independently enforced")
        func lens(_ k: Double) -> LensCorrection {
            let cal = LensCalibration(model: "poly5", focal: 35, crop: 1.5, coefficients: [0, k, 0, 0])
            return LensCorrection(name: "Correction", cameraCrop: 1.5, distortion: cal, tca: nil, vignetting: nil)
        }
        var a = EditParams()
        a.lensCorrection = lens(0.01)
        var b = a
        b.lensCorrection = lens(0.04)
        let id = UUID()
        let key = RenderGeometry(a).maskID(photoID: id, source: chart)
        let signatures = Set((0..<100).map { _ in RenderGeometry(a).maskID(photoID: id, source: chart) })
        check(signatures == [key] && key != RenderGeometry(b).maskID(photoID: id, source: chart), "stable full lens key")
        var tiny = a
        tiny.cropX += 0.00001
        check(RenderGeometry(a) != RenderGeometry(tiny) && key != RenderGeometry(tiny).maskID(photoID: id, source: chart),
              "sub-millipixel crop invalidates geometry")
        let newSource = chart.applyingFilter("CIExposureAdjust", parameters: ["inputEV": 0.01])
        check(key != RenderGeometry(a).maskID(photoID: id, source: newSource), "new decoded source never reuses mask")
        var spot = RetouchSpot(mode: .heal, pts: [[0.4, 0.4]])
        let prefix = RetouchEngine.prefixSignature([spot])
        spot.points[0][0] += 0.0000001
        check(prefix != RetouchEngine.prefixSignature([spot]), "exact stroke prefix")
        Engine.clearRenderCaches()
        let source = chart.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let start = Engine.cacheStats
        let images = await withTaskGroup(of: CIImage.self) { group in
            for _ in 0..<12 {
                group.addTask { Engine.materializedSource(source, longEdge: 2200, fullResolution: false).image }
            }
            var result: [CIImage] = []
            for await image in group { result.append(image) }
            return result
        }
        let stats = Engine.cacheStats
        check(images.count == 12 && images.allSatisfy { $0 === images.first! }
              && stats["sourceBakes"]! - start["sourceBakes"]! == 1, "12 simultaneous requests use one proxy bake")
        let base = images[0]
        _ = Engine.render(base, a)
        check(Engine.hasCachedStage(forSource: source, longEdge: 2200, fullResolution: false, params: a)
              && !Engine.hasCachedStage(forSource: source, longEdge: 2200, fullResolution: false, params: b), "stage lookup honors lens")
        var perspective = EditParams()
        perspective.perspectiveAuto = true
        _ = Engine.resolvedPerspective(chart, perspective)
        check(Engine.cachedResolvedPerspective(chart, perspective) != nil, "perspective cache hit")
        Engine.clearRenderCaches()
        check(Engine.cachedResolvedPerspective(chart, perspective) == nil
              && Engine.cacheStats["stageBytes"] == 0 && Engine.cacheStats["proxyBytes"] == 0,
              "pressure clears perspective and materializations")
    }

    static func culling(_ root: URL, chart: CIImage) throws {
        let image = Engine.ctx.createCGImage(chart, from: chart.extent)!
        let feature = SmartCullingEngine.featurePrint(for: image)!
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let ids = (0..<120).map { _ in UUID() }
        var inputs = ids.enumerated().map { (i, id) in
            (id: id, date: Optional(base.addingTimeInterval(Double(i))), feature: Optional(feature),
             metrics: PhotoCullMetrics(sharpnessScore: Double(50 + i % 25), overallScore: Double(60 + i % 35)))
        }
        let first = SmartCullingEngine.assignBurstGroups(entries: inputs)
        let second = SmartCullingEngine.assignBurstGroups(entries: inputs.reversed())
        check(first == second && first[ids[0]]?.burstKey != nil, "stable burst key and winner across reordered input")
        inputs[0].metrics.sourceIdentity = "replacement"
        let replaced = SmartCullingEngine.assignBurstGroups(entries: inputs)
        check(replaced[ids[0]]?.burstKey != first[ids[0]]?.burstKey, "source replacement changes burst key")
        let shorter = SmartCullingEngine.assignBurstGroups(entries: Array(inputs.dropFirst()))
        check(shorter[ids[1]]?.burstKey != first[ids[1]]?.burstKey, "changed membership changes key")
        let url = root.appendingPathComponent("indexed.jpg")
        try Data([4]).write(to: url)
        let legacy = root.appendingPathComponent("legacy.json")
        let database = root.appendingPathComponent("index.sqlite")
        let metric = first[ids[0]]!
        SmartCullingEngine.putCachedResult(metric, feature: feature, for: url, flushImmediately: true, indexURL: legacy)
        let bytes = try Data(contentsOf: legacy)
        let connection = SmartCullIndex(location: database, legacy: legacy, limit: 15_000)
        let path = url.standardizedFileURL.path
        let loaded = connection.records(for: [path], includeFeatures: false)
        check(loaded[path]?.metrics == metric && loaded[path]?.featurePrintData == nil,
              "legacy metric-only migration skips Vision payload")
        let reloaded = SmartCullingEngine.cachedResult(for: url, indexURL: database)
        var distance: Float = 1
        if let restored = reloaded?.feature { try restored.computeDistance(&distance, to: feature) }
        check(distance < 0.0001 && reloaded?.metrics == metric, "SQLite Vision payload readback")
        var changed = metric
        changed.overallScore += 2
        SmartCullingEngine.putCachedResult(changed, feature: nil, for: url, flushImmediately: true, indexURL: database)
        let disk = connection.records(for: [path], includeFeatures: true)
        check(disk[path]?.metrics == changed && disk[path]?.featurePrintData != nil, "update keeps feature for same file")
        let version = OrganizeDirectoryIdentity.fileID(database)
        changed.burstGroupID = 39
        SmartCullingEngine.putCachedResult(changed, feature: nil, for: url, flushImmediately: true, indexURL: database)
        check(OrganizeDirectoryIdentity.fileID(database) == version, "session-only group numbering does not dirty disk")
        try Data([5, 5]).write(to: url, options: .atomic)
        check(SmartCullingEngine.cachedResult(for: url, indexURL: database) == nil, "file replacement invalidates index")
        SmartCullingEngine.putCachedResult(changed, feature: nil, for: url, flushImmediately: true, indexURL: database)
        check(connection.records(for: [path], includeFeatures: true)[path]?.featurePrintData == nil,
              "source replacement cannot inherit old Vision features")
        check(try Data(contentsOf: legacy) == bytes, "migration leaves prior index untouched")
        let current = connection.records(for: [path], includeFeatures: true)[path]!
        var invalid = current.metrics
        invalid.sharpnessScore = .nan
        let bad = SmartCullIndex.Record(identity: current.identity, metrics: invalid, featurePrintData: nil, savedAt: 1)
        let good = SmartCullIndex.Record(identity: current.identity, metrics: metric, featurePrintData: nil, savedAt: 2)
        let newPath = root.appendingPathComponent("new.jpg").path
        let badPath = root.appendingPathComponent("bad.jpg").path
        check(!connection.commit([path: good, newPath: good, badPath: bad]), "invalid metric fails entire transaction")
        check(connection.records(for: [path, newPath, badPath], includeFeatures: true) == [path: current],
              "rollback retains previous values and no partial inserts")
        check(connection.commit([newPath: good]) && connection.records(for: [newPath], includeFeatures: true)[newPath] == good,
              "transaction recovers after rollback")
        let blocker = root.appendingPathComponent("blocked")
        try Data([1]).write(to: blocker)
        let retry = blocker.appendingPathComponent("retry.sqlite")
        SmartCullingEngine.putCachedResult(metric, feature: nil, for: url, flushImmediately: true, indexURL: retry)
        check(try Data(contentsOf: blocker) == Data([1]), "failed index creation leaves existing file intact")
        try FileManager.default.removeItem(at: blocker)
        SmartCullingEngine.flushDiskCache(indexURL: retry)
        let reader = SmartCullIndex(location: retry, legacy: nil, limit: 15_000)
        check(reader.records(for: [path], includeFeatures: false)[path]?.metrics == metric,
              "a failed flush keeps rows for the next attempt")
    }

    static func largeGrantsAndGrid(_ root: URL) async throws {
        let st = AppState()
        check(st.openFolder(root.appendingPathComponent("old")), "reopen grant fixtures")
        try await wait("grant fixtures") { !st.folderLoading && st.items.count == 1200 && st.source != nil }
        let chosen = Set(st.items.prefix(220).map(\.id))
        st.requestThumbnails([])
        st.setGridThumbnailDemand(chosen)
        try await wait("220 thumbnails") { st.items.filter { $0.thumb != nil }.count == 220 && st.thumbnailActiveCount == 0 }
        check(st.thumbnailCacheCount <= 192 && st.items.prefix(220).allSatisfy { $0.thumb != nil }, "220 visible images with bounded reuse cache")
        st.setGridThumbnailDemand(Set(st.items.suffix(4).map(\.id)))
        st.setGridThumbnailDemand([])
        try await Task.sleep(nanoseconds: 70_000_000)
        check(st.items.allSatisfy { $0.thumb == nil }, "late completions do not reattach offscreen images")
        let owner = st.photoAgent, batch = owner.batch
        batch.grant(st, agent: owner)
        check(batch.running && !batch.active, "large grant does not block and is not effective during validation")
        st.selectedPhotos = chosen
        try await wait("stale grant discarded") { !batch.running }
        check(!batch.active, "selection change discards pending grant")
        batch.grant(st, agent: owner)
        batch.revoke()
        try await wait("grant revoked") { !batch.running }
        check(!batch.active, "revoked grant cannot be republished")
        let started = Date()
        batch.grant(st, agent: owner)
        let elapsed = Date().timeIntervalSince(started) * 1000
        try await wait("successful grant") { !batch.running }
        print("GRANT", elapsed, Date().timeIntervalSince(started) * 1000)
        check(batch.count == 1200 && batch.selected.count == 1200, "all 1200 authorized original identities resolved")
        let reply = await batch.call("phos_batch_state", [:], from: .external)
        let json = try JSONSerialization.jsonObject(with: Data(reply.text.utf8)) as! [String: Any]
        let revision = json["batchRevision"] as! String
        let changed = st.items.last!.url
        try Data([0]).write(to: changed, options: .atomic)
        let invalid = await batch.call("phos_cull", ["batchRevision": revision, "limit": 2], from: .external)
        check(invalid.failed && !batch.running && st.selectedPhotos == chosen,
              "replaced file invalidates batch even after successful grant")
        batch.revoke()
        st.suspendPreviewWork()
    }

    static func exportPipeline(_ root: URL, seed: URL) async throws {
        let fm = FileManager.default
        let folder = root.appendingPathComponent("export-input")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let input = folder.appendingPathComponent("sample.jpg")
        let chart = CIFilter(name: "CICheckerboardGenerator")!.outputImage!.cropped(to: CGRect(x: 0, y: 0, width: 1536, height: 1024))
        var settings = ExportSettings()
        settings.format = "jpg"
        try Engine.write(chart, to: input, settings: settings)
        let original = try Data(contentsOf: input)
        let list = try (0..<18).map { i -> PhotoItem in
            let file = folder.appendingPathComponent("frame\(i).jpg")
            try fm.copyItem(at: input, to: file)
            return PhotoItem(url: file)
        }
        for serial in [true, false] {
            let destination = root.appendingPathComponent(serial ? "serial" : "parallel")
            try fm.createDirectory(at: destination, withIntermediateDirectories: true)
            settings.format = serial ? "tiff" : "jpg"
            settings.tiffBitDepth = 16
            settings.maxLongEdge = 960
            check(AppState.batchExportConcurrency(for: settings) == (serial ? 1 : 3), "expected export concurrency for \(settings.format)")
            let planned = AppState.resolveBatchExportDestinations(for: list, in: destination, format: settings.format)
            let existing = planned[0]
            let marker = Data("existing output".utf8)
            try marker.write(to: existing)
            let state = AppState()
            let flag = WorkspaceCancellation()
            let job = Task { @MainActor [settings] in
                await state.batchExport(items: list, to: destination, settings: settings, rememberSettings: false, agentCancellation: flag)
            }
            try await wait("first export") { state.batchProgress > 0 || state.lastBatchExportReport != nil }
            flag.cancel()
            await job.value
            guard let report = state.lastBatchExportReport else { fatalError("missing cancelled report") }
            let files = try fm.contentsOfDirectory(at: destination, includingPropertiesForKeys: nil)
            print("CANCEL-EXPORT", settings.format, report.succeededItems.count, report.cancelledItems.count, files.count)
            let outputs = Set(files.map(\.lastPathComponent)).subtracting([existing.lastPathComponent])
            check(report.wasCancelled && !report.cancelledItems.isEmpty && !report.succeededItems.isEmpty
                  && report.failedItems.isEmpty && report.totalCount == list.count, "cancellation accounts for every export")
            check(outputs == Set(report.succeededItems.map { $0.destinationURL.lastPathComponent })
                  && report.succeededItems.count + report.cancelledItems.count == list.count,
                  "committed outputs match receipt including simultaneous completions")
            let blocked = report.cancelledItems[0].destinationURL
            try marker.write(to: blocked)
            await state.retryBatchExport(report: report, mode: .remainingOnly, rememberSettings: false)
            let resumed = state.lastBatchExportReport!
            let all = try fm.contentsOfDirectory(at: destination, includingPropertiesForKeys: nil)
            check(resumed.rootID == report.rootID && resumed.isFullySucceeded && all.count == list.count + 2
                  && Set(resumed.succeededItems.map(\.destinationURL)).count == list.count, "resume only incomplete work and preserve files")
            check(try Data(contentsOf: existing) == marker && Data(contentsOf: blocked) == marker, "reserved and late files untouched")
            check(!all.contains { $0.lastPathComponent.hasPrefix(".phos") }, "no intermediate file left behind")
            check(resumed.succeededItems.allSatisfy { item in
                guard let src = CGImageSourceCreateWithURL(item.destinationURL as CFURL, nil),
                      let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return false }
                return image.width == 960 && image.height == 640 && image.bitsPerComponent == (serial ? 16 : 8)
            }, "every completed photo decodes at intended dimensions and bit depth")
        }

        let replacementDir = root.appendingPathComponent("export-replacement")
        let state = AppState()
        settings.format = "tiff"
        settings.tiffBitDepth = 16
        settings.maxLongEdge = 800
        let job = Task { @MainActor in
            await state.batchExport(items: list, to: replacementDir, settings: settings, rememberSettings: false)
        }
        try await wait("source snapshot") { state.batchProgress > 0 || state.lastBatchExportReport != nil }
        let last = list.last!.url
        let replacement = try Data(contentsOf: seed)
        try replacement.write(to: last, options: .atomic)
        await job.value
        let report = state.lastBatchExportReport!
        check(report.failedItems.map(\.sourceURL) == [last] && report.succeededItems.count == list.count - 1
              && !fm.fileExists(atPath: report.failedItems[0].destinationURL.path), "mid-batch source replacement blocks stale output")
        check(try list.dropLast().allSatisfy { try Data(contentsOf: $0.url) == original } && Data(contentsOf: last) == replacement,
              "batch never modifies inputs")
    }

    static func exportColor(_ root: URL) throws {
        // Read through an independent CPU context, with eager ImageIO decoding.
        // Compare actual files too, so decoder variation cannot mask an encoder regression.
        let reader = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false, .workingFormat: CIFormat.RGBAf])
        let session = SequentialExportContext()
        check(session.context === session.context, "serial context reuse")
        let width = 256, height = 192
        var pixels = [Float](repeating: 1, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let index = (y * width + x) * 4
                pixels[index] = 3.6 * Float(x) / Float(width - 1)
                pixels[index+1] = Float(y) / Float(height)
                pixels[index+2] = 0.32
            }
        }
        let source = CIImage(bitmapData: pixels.withUnsafeBytes { Data($0) }, bytesPerRow: width * 16,
                             size: CGSize(width: width, height: height), format: .RGBAf, colorSpace: Engine.workingColorSpace)
        let icc = root.appendingPathComponent("custom.icc")
        let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
        try (p3.copyICCData()! as Data).write(to: icc)
        for pair in [("heic", true), ("jpg", true), ("tiff", true), ("tiff", false), ("jpg", false), ("png", false)] {
            let (format, hdr) = pair
            var settings = ExportSettings()
            settings.format = format
            settings.exportHDR = hdr
            settings.tiffBitDepth = 16
            settings.copyrightText = "Phos regression"
            if !hdr { settings.customICCProfilePath = icc.path }
            var comparison = [Data](), encoded = [Data]()
            for shared in [false, true] {
                try autoreleasepool {
                    let output = root.appendingPathComponent("color-\(format)-\(hdr)-\(shared).\(format)")
                    try Engine.write(source, to: output, settings: settings, exportContext: shared ? session.context : nil)
                    let bytes = try Data(contentsOf: output)
                    encoded.append(bytes)
                    let src = CGImageSourceCreateWithData(bytes as CFData, nil)!
                    var config: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true]
                    if hdr && format != "tiff" { config[kCGImageSourceDecodeRequest] = kCGImageSourceDecodeToHDR }
                    let decoded = CGImageSourceCreateImageAtIndex(src, 0, config as CFDictionary)!
                    precondition(decoded.width == width && decoded.height == height)
                    if hdr && format != "tiff" {
                        precondition(CGImageSourceCopyAuxiliaryDataInfoAtIndex(src, 0, kCGImageAuxiliaryDataTypeISOGainMap) != nil)
                        precondition(decoded.contentHeadroom > 1.5)
                    }
                    if format == "tiff" { precondition(decoded.bitsPerComponent == 16) }
                    if !hdr {
                        precondition(decoded.colorSpace?.name == CGColorSpace.displayP3 || decoded.colorSpace?.copyICCData() == p3.copyICCData())
                    }
                    let ci = CIImage(cgImage: decoded)
                    var values = [Float](repeating: 0, count: 4 * width * height)
                    reader.render(ci, toBitmap: &values, rowBytes: width * 16, bounds: ci.extent, format: .RGBAf,
                                      colorSpace: Engine.workingColorSpace)
                    precondition(values.allSatisfy(\.isFinite) && values.max()! >= 1 && values.min()! < 0.15)
                    comparison.append(values.withUnsafeBytes { Data($0) })
                    print("COLOR", format, hdr, shared, decoded.bitsPerComponent, decoded.contentHeadroom,
                          decoded.colorSpace?.name as String? ?? "-")
                    fflush(stdout)
                }
            }
            check(encoded[0] == encoded[1], "\(format) \(hdr ? "HDR" : "custom ICC") files are byte-identical")
            check(comparison[0] == comparison[1], "\(format) \(hdr ? "HDR" : "custom ICC") output pixels match separate context")
        }
    }

    static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("PhosCore-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let seed = root.appendingPathComponent("seed.jpg")
        let chart = CIFilter(name: "CICheckerboardGenerator")!.outputImage!.cropped(to: CGRect(x: 0, y: 0, width: 480, height: 320))
        var options = ExportSettings()
        options.format = "jpg"
        try Engine.write(chart, to: seed, settings: options)
        let original = try Data(contentsOf: seed)
        texturePool()
        fusionWeights()
        try sidecars(root)
        try indexedSidecars(root)
        try await largeSidecars(root, seed: seed)
        try await termination(root, seed: seed)
        try await library(root, seed: seed)
        try await folders(root, seed: seed)
        try await batchEdits(root, seed: seed)
        try await synchronizedDrafts(root, seed: seed)
        try await ratingDuringEdit(root, seed: seed)
        try await metadataDuringDeferredSave(root, seed: seed)
        try await replacement(root, seed: seed)
        try await largeGrantsAndGrid(root)
        try await cacheAndGeometry(chart)
        try culling(root, chart: chart)
        try exportColor(root)
        try await exportPipeline(root, seed: seed)
        check(try Data(contentsOf: seed) == original, "source image unchanged")
        print("Mac core optimization regression complete")
    }
}
