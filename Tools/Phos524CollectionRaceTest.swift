import AppKit
@testable import InteractionKit

extension Phos524Test {
    static func multiRace() async throws {
        typealias C = StyleCollection
        let profiles = try dir("concurrent-multi")
        let s = AppState()
        defer { s.endStyleCollection(); s.suspendPreviewWork() }
        s.reloadStyleProfiles(in: profiles)
        for code in ["zh-Hans", "en"] {
            AppLanguage.shared.select(code)
            try check(StylePicker.prints(add: false).multiple && StylePicker.sources(add: true).multiple &&
                      !StylePicker.rematch(UUID()).multiple && !StylePicker.original.multiple &&
                      !StylePicker.reference.multiple && StylePicker.prints(add: true).instructions.contains("JPG"),
                      "panel file scope " + code)
        }
        AppLanguage.shared.select("zh-Hans")
        let folder = try dir("checked-exports")
        let exports = try copies(group(5, "b"), in: folder)
        let raw = try clone(fixtures.appendingPathComponent(names[0]), folder)
        let vc = VirtualCopy(name: "Not an export")
        try SidecarStore.write(Sidecar(params: EditParams(), virtualCopies: [vc]), for: exports[0])
        let editor = try await open(folder, 7)
        defer { editor.endStyleCollection(); editor.suspendPreviewWork() }
        editor.selectedPhotos = Set(editor.items.map(\.id))
        try check(Set(editor.selectedStyleExports) == Set(exports) && !editor.selectedStyleExports.contains(raw),
                  "exclude RAW and virtual copies")
        editor.filterRating = 5
        try check(editor.selectedStyleExports.isEmpty, "hidden checked photos can't become inputs")
        editor.filterRating = 0
        editor.selectedPhotos.removeAll()
        try check(editor.selectedStyleExports.isEmpty, "no implicit selection")
        let refInputs = try fingerprint(folder)
        // The change in a queued scan or preview must not consume a newer job.
        for _ in 0..<30 {
            s.beginStyleCollection(exports: exports, directory: profiles)
            let task = try need(s.styleTrainingTask, "scan owner")
            s.cancelCollectionWork()
            try check(!s.styleTrainingRunning && s.styleTrainingOwner == nil && s.styleCollection?.draft == nil,
                      "immediate cancellation")
            s.endStyleCollection()
            await task.value
            try check(s.styleCollection == nil && s.styleTrainingTask == nil, "late scan completion")
        }
        let sources = try copies(group(5,"a"), in: dir("cancel-inputs"))
        s.beginStyleCollection(exports: exports, originals: sources, directory: profiles)
        let initial = try await complete(s, "paired cancel scan")
        for row in initial.rows {
            let i = try need(exports.firstIndex(of: row.file.url), "original index")
            let src = try need(initial.sources.first { $0.asset.url == sources[i] }, "manual")
            s.updateCollection { $0.chooseSource(src, for: row.id); try $0.include(row.id, true) }
        }
        s.runCollection(.learn)
        let worker = try need(s.styleTrainingTask, "train owner")
        try await wait("first estimate") { s.styleTrainingProgress > 0 || !s.styleTrainingRunning }
        try check(s.styleTrainingRunning, "cancel mid-job")
        let stop = Date()
        s.cancelCollectionWork()
        let response = Date().timeIntervalSince(stop)
        s.endStyleCollection()
        s.beginStyleCollection(exports: exports, directory: profiles)
        let next = try await complete(s, "after cancel")
        await worker.value
        try check(response < 1 && next.id == s.styleCollection?.id && s.styleCollection?.mode == .references &&
                  s.styleCollection?.draft == nil && (try fingerprint(profiles)).isEmpty, "old task overwrote retry")
        s.runCollection(.learn)
        _ = try await complete(s, "pre-commit cancel")
        try check(s.styleCollection?.draft != nil, "ready")
        s.folder = folder
        s.publishCollection()
        try check(s.styleCollection == nil && (try fingerprint(profiles)).isEmpty, "directory switch during preview")
        editor.reloadStyleProfiles(in: profiles)
        editor.beginStyleCollection(exports: exports, directory: profiles)
        _ = try await complete(editor, "switch preview")
        editor.runCollection(.learn)
        try await waitLearning(editor)
        let preview = editor.collectionPreviewTask
        try await focus(editor, editor.currentIndex == 0 ? 1 : 0)
        await preview?.value
        try check(editor.collectionPreview == nil && editor.presetPreviewParams == nil &&
                  editor.styleCollection?.draft != nil, "old preview on another photo")
        editor.previewCollection(.new)
        _ = try await complete(editor, "preview second photo")
        try check(editor.collectionPreview?.photoID == editor.current?.id && editor.collectionPreview?.params != nil,
                  "new target preview")
        editor.endStyleCollection()
        let set = try C.scan(.init(exports: Array(exports.prefix(3)), directory: profiles, name: "creator"))
        let first = try await set.prepare()
        let profile = try first.publish()
        s.reloadStyleProfiles(in: profiles)
        s.beginStyleCollection(exports: [exports[3]], append: profile, directory: profiles)
        _ = try await complete(s, "race")
        s.runCollection(.learn)
        _ = try await complete(s, "race draft")
        let rival = try C.scan(.init(exports: [exports[4]], destination: profile.id, directory: profiles, name: "rival"))
        let winning = try await rival.prepare()
        let p = try winning.publish()
        let winner = try StyleProfileStore.snapshot(profile.id, in: profiles)
        s.publishCollection()
        try check(s.styleCollection?.draft == nil && s.styleProfiles.first == p &&
                  (try StyleProfileStore.snapshot(profile.id, in: profiles)).stamp == winner.stamp &&
                  (try fingerprint(folder)) == refInputs, "stale concurrent save replaced winner")
        s.endStyleCollection()
        s.beginStyleCollection(exports: [exports[3]], append: p, directory: profiles)
        _ = try await complete(s, "changed photo")
        s.runCollection(.learn)
        _ = try await complete(s, "pending replacement")
        try Data(contentsOf: exports[1]).write(to: exports[3], options: .atomic)
        s.publishCollection()
        try check(s.styleCollection?.draft == nil && s.styleCollection?.selectedCount == 0 &&
                  s.styleCollection?.rows.first?.failure != nil &&
                  (try StyleProfileStore.snapshot(profile.id, in: profiles)).stamp == winner.stamp,
                  "same-name replacement cleared confirmation")
        s.endStyleCollection()
        s.beginStyleCollection(exports: [exports[0]], originals: [sources[0]], directory: profiles)
        let one = try await complete(s, "version mismatch")
        let row = try need(one.rows.first, "candidate")
        s.updateCollection { try $0.include(row.id, true) }
        s.runCollection(.learn)
        _ = try await complete(s, "change current sidecar")
        try check(s.styleCollection?.draft?.count == 1, "one additional pair")
        var adjusted = EditParams()
        adjusted.exposure = 0.4
        try SidecarStore.write(Sidecar(params: adjusted), for: sources[0])
        s.publishCollection()
        try check(s.styleCollection?.draft == nil && s.styleCollection?.selectedCount == 0 &&
                  s.styleProfiles.count == 1 && StyleProfileStore.inventory(in: profiles).profiles == [p],
                  "version changed before publication")
        try record("M07-cancel", ["instant":30,"cancelSeconds":response,"pendingRefused":true,
            "rivalWins":true,"replacedPhoto":true,"staleVersion":true,"targetPreviewIsolated":true,
            "visibleCheckedOnly":true,"lateWrites":0])
    }
}
