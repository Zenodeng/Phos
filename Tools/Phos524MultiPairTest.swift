import AppKit
import CoreImage
@testable import InteractionKit

extension Phos524Test {
    static func pairedLearning() async throws {
        typealias C = StyleCollection
        let store = try dir("many-profile"), left = try dir("before"), right = try dir("after")
        let originals = try copies(group(6,"a"), in: left)
        let prints = try copies(group(6,"b"), in: right)
        var version = EditParams()
        version.exposure = 0.07
        let copy = VirtualCopy(name:"Version B", params: version)
        try SidecarStore.write(Sidecar(params: EditParams(), virtualCopies: [copy]), for: originals[0])
        let leftBefore = try fingerprint(left), rightBefore = try fingerprint(right)
        let s = AppState()
        defer { s.endStyleCollection(); s.suspendPreviewWork() }
        s.reloadStyleProfiles(in: store)
        s.beginStyleCollection(exports: prints.reversed(), originals: originals, directory: store)
        var review = try await complete(s, "scan pairs")
        try check(review.previous == nil && review.rows.count == 6 && review.mode == .pairs &&
                  review.included.isEmpty && !review.canPrepare && !s.styleTrainingRunning,
                  "unconfirmed pairs protected")
        try mustReject("no confirmation") { try review.validate() }
        let ids = review.rows.map(\.id)
        let candidates = review.sources
        let first = try need(candidates.first, "first original")
        let selected = try need(first.choices.first(where: { $0.copyID == copy.id }), "virtual version")
        try check(first.choices.count == 3 && review.rows[0].choice?.copyID == nil &&
                  review.rows[0].original?.id == first.id, "default must not guess a virtual copy")
        try review.include(ids[0], true)
        review.chooseVersion(selected.id, for: ids[0])
        try check(review.selectedCount == 0 && review.rows[0].choice?.params == version, "reconfirm after version change")
        try review.include(ids[0], true)
        let swap = try await review.perform(.swap(ids[0])) { _,_ in }
        try check(swap.selectedCount == 0 && swap.rows[0].file.url == originals[0] &&
                  swap.rows[0].original?.asset.url == prints[0] && swap.rows[0].solved == nil, "swap requires confirmation")
        let rematch = try await review.perform(.rematch(ids[0], originals[2])) { _,_ in }
        try check(rematch.selectedCount == 0 && rematch.rows[0].original?.asset.url == originals[2],
                  "manual reassignment resets review")
        review.chooseSource(nil, for: ids[0])
        try check(review.missing >= 1 && review.selectedCount == 0, "unpair")
        review.chooseSource(first, for: ids[0])
        review.chooseVersion(selected.id, for: ids[0])
        try review.include(ids[0], true)
        for i in 1..<3 {
            review.chooseSource(candidates[i], for: ids[i])
            try review.include(ids[i], true)
        }
        review.chooseSource(candidates[1], for: ids[3])
        try mustReject("already paired") { try review.include(ids[3], true) }
        // User-selected wrong image must not pollute the trained set.
        review.chooseSource(candidates[4], for: ids[3])
        try review.include(ids[3], true)
        s.styleCollection = review
        s.runCollection(.learn)
        var stage = try await complete(s, "three + wrong")
        let draft = try need(stage.draft, "missing partial " + stage.message)
        try check(draft.added == 3 && draft.failures == 1 && draft.count == 3 &&
                  stage.rows[3].failure != nil && stage.rows[3].solved == nil &&
                  stage.rows[4].solved == nil && stage.rows[5].solved == nil, "partial batch excludes unhealthy rows")
        let firstIDs = stage.rows.prefix(3).compactMap { $0.solved?.exemplar.id }
        try check(firstIDs.count == 3 && (try fingerprint(store)).isEmpty, "preview only")
        s.runCollection(.learn)
        stage = try await complete(s, "retry failure")
        try check(stage.rows.prefix(3).compactMap { $0.solved?.exemplar.id } == firstIDs &&
                  stage.draft?.failures == 1, "retry shouldn't reestimate accepted photos")
        s.updateCollection { $0.chooseSource(candidates[3], for: ids[3]) }
        try check(s.styleCollection?.draft == nil && s.styleCollection?.rows[3].included == false, "retry reconfirm")
        s.updateCollection { try $0.include(ids[3], true) }
        s.runCollection(.learn)
        stage = try await complete(s, "retry new original")
        try check(stage.draft?.added == 4 && stage.draft?.failures == 0 &&
                  stage.rows.prefix(3).compactMap { $0.solved?.exemplar.id } == firstIDs, "retry selected pair only")
        s.publishCollection()
        let profile = try need(s.styleProfiles.first, s.styleCollection?.message ?? s.styleTrainingNote)
        let stored = try StyleProfileStore.snapshot(profile.id, in: store)
        try check(profile == stored.profile && !profile.isReference && profile.sampleCount == 4 &&
                  profile.confirmedPair == nil && profile.exemplars.first?.origin?.copyID == copy.id &&
                  profile.exemplars.allSatisfy { $0.origin?.estimated == true && $0.origin?.confirmedPair == false &&
                      $0.origin?.receipt != nil && $0.origin?.referenceName != nil && $0.origin?.versionName != nil } &&
                  !String(decoding: stored.data, as: UTF8.self).contains(root.path) &&
                  (try fingerprint(left)) == leftBefore && (try fingerprint(right)) == rightBefore, "pair history and read-only inputs")
        // Add two, leaving the original four as no-ops.
        s.beginStyleCollection(exports: prints, originals: originals, append: profile, directory: store)
        var second = try await complete(s, "append pairs")
        for i in second.rows.indices {
            let row = second.rows[i]
            second.chooseSource(second.sources[i], for: row.id)
            if i == 0 {
                let option = try need(second.sources[0].choices.first { $0.copyID == copy.id }, "appending version")
                second.chooseVersion(option.id, for: row.id)
            }
            if i < 4 { try mustReject("duplicate pair \(i)") { try second.include(row.id,true) } }
            else { try second.include(row.id, true) }
        }
        try check(second.selectedCount == 2, "two new pairs")
        s.styleCollection = second
        s.runCollection(.learn)
        stage = try await complete(s, "append draft")
        try check(stage.draft?.added == 2 && stage.draft?.count == 6, "append count")
        s.publishCollection()
        let larger = try StyleProfileStore.snapshot(profile.id, in: store)
        try check(larger.profile.sampleCount == 6 && larger.profile.id == profile.id &&
                  Array(larger.profile.exemplars.prefix(4)) == profile.exemplars, "original examples preserved")
        let history = StyleProfileStore.history(profile.id, in: store)
        let backups = try fm.contentsOfDirectory(at: history, includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }
        try check(backups.count == 1 && (try Data(contentsOf: backups[0])) == stored.data, "one append backup")
        var manage = try C.scan(.init(mode: .pairs, destination: profile.id, directory: store, name: "manage"))
        let removed = profile.exemplars[1]
        manage.removeSample(removed.id)
        let updated = try await manage.prepare()
        let smaller = try updated.publish()
        try check(smaller.sampleCount == 5 && !smaller.exemplars.contains(removed), "removed sample must not train")
        s.reloadStyleProfiles(in: store)
        try check(s.restoreStyleProfile(profile.id, in: store) && s.styleProfiles.first == larger.profile, "undo sample removal")
        try check((try fingerprint(left)) == leftBefore && (try fingerprint(right)) == rightBefore, "inputs modified")
        try record("M03-pairs", ["paired":4,"failedThenRepaired":1,"untouched":2,"retryKept":firstIDs.count,
            "appended":2,"total":6,"removed":1,"restored":6,"backups":backups.count,"rawWrites":0,"sidecarWrites":0,
            "copy":copy.id.uuidString,"preconfirmed":0])
    }
}
