import AppKit
import CryptoKit
import CoreImage
@testable import InteractionKit

extension Phos524Test {
    static func group(_ n: Int, _ side: String, tag: String = "A", start: Int = 0) -> [URL] {
        (start..<(start + n)).map {
            fixtures.appendingPathComponent(String(format: "%@-learn-%03d-%@.jpg", tag, $0, side))
        }
    }

    static func clone(_ url: URL, _ folder: URL, _ name: String? = nil) throws -> URL {
        let dest = folder.appendingPathComponent(name ?? url.lastPathComponent)
        try fm.copyItem(at: url, to: dest)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dest.path)
        return dest
    }

    static func copies(_ urls: [URL], in dir: URL) throws -> [URL] {
        try urls.map { try clone($0, dir) }
    }

    static func fingerprint(_ dir: URL) throws -> [String: String] {
        var result = [String: String]()
        for url in try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            if let stamp = PhotoSourceStamp.capture(url) {
                result[url.lastPathComponent] = try sha(Data(contentsOf: url)) + "-" + sha(encoder.encode(stamp))
            }
        }
        return result
    }

    static func complete(_ s: AppState, _ stage: String) async throws -> StyleCollection {
        try await waitLearning(s)
        try await wait("preview " + stage) { s.collectionPreviewTask == nil }
        return try need(s.styleCollection, "missing set " + stage)
    }

    static func collection(_ phase: String) async throws {
        switch phase {
        case "multi-write", "multi-read": try await referenceWorkflow(phase == "multi-write")
        case "multi-guards": try await referenceGuards()
        case "multi-pairs": try await pairedLearning()
        case "multi-scale": try await scaleLearning()
        case "multi-limit": try await referenceScale()
        case "multi-race": try await multiRace()
        default: throw Failure(reason: "unknown collection phase")
        }
    }

    static func referenceWorkflow(_ writing: Bool) async throws {
        let folder = try dir("collection-current"), store = try dir("collection-archive")
        let originals = root.appendingPathComponent("just-prints")
        let target = names[0], key = "collection"
        let raw = folder.appendingPathComponent(target)
        if writing {
            try seed(folder, copies: 1, files: [target])
            let files = try copies(group(5, "b"), in: dir("just-prints"))
            _ = try clone(files[0], originals, "identical.jpg")
        }
        let s = try await open(folder, 2)
        defer { s.endStyleCollection(); s.suspendPreviewWork() }
        s.reloadStyleProfiles(in: store)
        let master = try need(s.items.firstIndex { $0.virtualCopyID == nil }, "master")
        try await focus(s, master)
        let base = s.params
        if writing {
            let prior = try fingerprint(folder), sources = try fingerprint(originals)
            s.nativeAITab = .styleProfile
            s.beginStyleCollection(exports: [originals], directory: store)
            var review = try await complete(s, "reference scan")
            try check(review.mode == .references && review.selectedCount >= 3 && review.rows.count == 5 &&
                      review.rejected.count == 1 && review.rejected.first?.issue == .duplicate &&
                      review.rows.allSatisfy { $0.original == nil && $0.file.sample != nil } && review.canPrepare,
                      "multi scan " + review.message)
            for row in review.rows {
                s.updateCollection { try $0.include(row.id, true) }
            }
            s.updateCollection { $0.input.name = "Five exports"; $0.input.autoFirst = false }
            s.runCollection(.learn)
            review = try await complete(s, "prepare")
            let draft = try need(review.draft, review.message)
            let profile = draft.prepared.profile
            let proposed = try need(s.collectionPreview?.params, "reference preview " + review.message)
            try check(s.collectionPreview?.choice == .new && s.presetPreviewParams == proposed &&
                      profile.isReference && profile.exemplars.isEmpty && profile.sampleCount == 5 &&
                      profile.neuralModel == nil && profile.confirmedPair == nil && draft.added == 5 &&
                      !String(decoding: draft.prepared.data, as: UTF8.self).contains(originals.path) &&
                      profile.name == "Five exports" && proposed != base && s.params == base,
                      "unpaired workflow, preview only")
            try check((try fingerprint(store)).isEmpty && (try fingerprint(folder)) == prior &&
                      (try fingerprint(originals)) == sources, "preview wrote files")
            let rgb = try export(s, proposed, "reference-preview")
            let clean = try export(s, base, "reference-base")
            try check(clean != rgb, "style must affect decoded pixels")
            s.previewCollection(.auto)
            _ = try await complete(s, "auto compare")
            try check(s.collectionPreview?.params != nil && s.params == base, "auto comparison altered base")
            s.previewCollection(.original)
            try check(s.presetPreviewParams == nil && s.params == base, "before")
            s.previewCollection(.new)
            s.updateCollection { try $0.include(review.rows[0].id, false) }
            try check(s.styleCollection?.draft == nil && s.collectionPreview == nil &&
                      s.presetPreviewParams == nil && s.params == base, "stale preview")
            s.publishCollection()
            try check((try fingerprint(store)).isEmpty, "late publish")
            s.updateCollection { try $0.include(review.rows[0].id, true) }
            s.runCollection(.learn)
            review = try await complete(s, "reprepare")
            let next = try need(review.draft?.prepared.profile, review.message)
            try check(s.collectionPreview?.params == proposed && s.params == base, "reprepare deterministic")
            s.publishCollection()
            let snapshot = try StyleProfileStore.snapshot(next.id, in: store)
            try check(s.activeStyleProfileID == next.id && snapshot.profile == next && s.styleCollection == nil &&
                      s.styleProfiles.count == 1 && (try fingerprint(originals)) == sources &&
                      (try fingerprint(folder)) == prior && s.params == base, "one-profile save altered photos")
            try encoder.encode(Saved(writer: getpid(), base: base, expected: proposed, baseRGB: clean,
                                     previewRGB: rgb, profile: next.id, copyID: nil, strength: 1)).write(to: saved(key))
            try fm.moveItem(at: originals, to: root.appendingPathComponent("offline-references"))
        } else {
            let saved = try read(key)
            let profile = try need(s.styleProfiles.first { $0.id == saved.profile }, "cold profile")
            try check(!fm.fileExists(atPath: originals.path) && profile.sampleCount == 5 && profile.isReference,
                      "must work without references")
            let result = try need(s.applyStyleProfileToCurrent(profile), "apply offline " + s.status)
            try check(result.params == saved.expected && result.params == s.params && result.proof?.estimate == nil &&
                      !result.reusesEstimate && !result.status(profile).contains("%") && s.currentEstimateReceipt == nil &&
                      AppState.referenceParameters(raw, copyID: nil) == saved.expected, "reference has no estimate receipt")
            let actual = try export(s, s.params, "reference-applied")
            try check(actual == saved.previewRGB, "unpaired preview/apply parity")
            s.undo()
            try check(s.params == saved.base && s.saveCurrent(), "undo")
            let undo = try export(s, s.params, "reference-undone")
            try check(undo == saved.baseRGB, "cold undo")
            let mirror = try clone(raw, dir("multi-batch"))
            let batch = AppState()
            defer { batch.suspendPreviewWork() }
            batch.reloadStyleProfiles(in: store)
            await batch.batchApplyStyleProfile(profile, targets: [SyncTarget(mirror)])
            try check(batch.jobFailures.isEmpty && AppState.referenceParameters(mirror, copyID: nil) == saved.expected,
                      "batch differs " + batch.status)
            try record("M10-offline", ["writer": saved.writer, "reader": getpid(), "count": 5,
                       "before": saved.baseRGB, "undo": undo, "preview": saved.previewRGB, "applied": actual,
                       "offline": true, "batchMatches": true, "sidecarWritesDuringLearning": 0])
        }
    }
}
