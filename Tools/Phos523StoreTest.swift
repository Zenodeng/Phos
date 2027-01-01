import AppKit
import Foundation
@testable import InteractionKit

extension Phos523Test {
    static func writes() async throws {
        let s = AppState(), stale = AppState()
        defer { s.suspendPreviewWork(); stale.suspendPreviewWork() }
        let p = try dir("profiles")
        let a = try dir("projectA"), b = try dir("projectB"), c = try dir("projectC")
        let frame = try jpg(a, "Frame.jpg", 3, ev: 0.55)
        try jpg(b, "Frame.jpg", 4, ev: -0.45)
        try jpg(c, "Another.jpg", 5, ev: 0.35)
        let first = try await reviewed(s, a, p)
        let id = first.request.id
        let snap = try StyleProfileStore.snapshot(id, in: p)
        stale.reloadStyleProfiles(in: p)
        let r = try await reviewed(s, b, p, to: id)
        let two = try StyleProfileStore.snapshot(id, in: p)
        try check(r.added == 1 && two.profile.exemplars.map(\.params.exposure) == [0.55, -0.45]
                  && two.profile.exemplars.map(\.fileName) == ["Frame.jpg", "Frame.jpg"],
                  "F07 same basename across projects retains both exposures and photos")
        let backup = try need(StyleProfileStore.latestBackup(id, in: p), "backup")
        try check(try Data(contentsOf: backup) == snap.data, "F09 original profile backed up byte for byte")
        let duplicate = try await reviewed(s, b, p, to: id)
        let afterDuplicate = try StyleProfileStore.snapshot(id, in: p)
        try check(duplicate.notices.first?.reason == .duplicate && duplicate.added == 0 &&
                  two.stamp == afterDuplicate.stamp && two.data == afterDuplicate.data,
                  "F07 F10 reimport does not rewrite data or mtime")
        let renamed = try dir("renamed")
        let alias = renamed.appendingPathComponent("newName.jpg")
        try fm.copyItem(at: frame, to: alias)
        try SidecarStore.write(Sidecar(params: edit(0.55)), for: alias)
        let again = try await reviewed(s, renamed, p, to: id)
        try check(again.notices.first?.reason == .renamed && again.added == 0 &&
                  again.notices.first?.detail == "Frame.jpg", "F07 rename detected by content, old name shown, no duplicate")
        let three = try await reviewed(stale, c, p, to: id)
        let latest = try StyleProfileStore.snapshot(id, in: p)
        try check(three.added == 1 && latest.profile.exemplars.map(\.params.exposure) == [0.55, -0.45, 0.35],
                  "F08 stale second window starts from disk and preserves both independent appends")
        var rejected = false
        do { try StyleProfileStore.commit(id: id, data: snap.data, replacing: two, in: p) }
        catch StyleProfileStore.Failure.changed { rejected = true }
        let afterConflict = try StyleProfileStore.snapshot(id, in: p)
        try check(rejected && afterConflict.stamp == latest.stamp && latest.data == afterConflict.data,
                  "F08 concurrent stale compare-and-swap rejected, latest bytes intact")
        try SidecarStore.write(Sidecar(params: edit(-0.7)), for: frame)
        let changed = try await reviewed(s, a, p, to: id)
        try check(changed.awaitingSelection && changed.selected.isEmpty && changed.notices.first?.reason == .revision,
                  "F07 changed grade requires review")
        s.selectStyleSample(changed.samples[0])
        s.learnSelectedStyleSamples()
        try await settle(s)
        let four = try StyleProfileStore.snapshot(id, in: p)
        try check(four.profile.exemplars.map(\.params.exposure) == [0.55, -0.45, 0.35, -0.7],
                  "F07 explicit new version preserves all previous versions")
        let bad = try dir("corrupt")
        let broken = try jpg(bad, "broken.jpg", 3, ev: 0.6)
        try Data("bad".utf8).write(to: broken)
        let badReport = try await reviewed(s, bad, p, to: id)
        let afterBad = try StyleProfileStore.snapshot(id, in: p)
        try check(badReport.added == 0 && badReport.notices.first?.reason == .unreadablePhoto &&
                  four.stamp == afterBad.stamp && four.data == afterBad.data && !s.styleTrainingNote.contains("已更新"),
                  "F10 unreadable image with edits cannot report a fake update")
        let backupBefore = StyleProfileStore.latestBackup(id, in: p)
        var noSpace = false
        do {
            try StyleProfileStore.commit(id: id, data: latest.data, replacing: four, in: p) { _, _ in
                throw CocoaError(.fileWriteOutOfSpace)
            }
        } catch let error as CocoaError { noSpace = error.code == .fileWriteOutOfSpace }
        let afterFull = try StyleProfileStore.snapshot(id, in: p)
        try check(noSpace && afterFull.data == four.data && afterFull.stamp == four.stamp &&
                  StyleProfileStore.latestBackup(id, in: p) == backupBefore,
                  "F10 injected disk-full failure at atomic publication preserves head, timestamps and previous recovery point")
        let blocked = root.appendingPathComponent("not-a-directory")
        try Data("occupied".utf8).write(to: blocked)
        s.trainStyleProfile(name: "Unwritable", fromFolder: a, in: blocked)
        try await settle(s)
        try check(s.styleLearningReview == nil && !s.styleTrainingNote.isEmpty &&
                  !s.styleTrainingNote.contains("已加入") && !s.styleTrainingNote.contains("已更新"),
                  "F10 actual filesystem failure reports failure and no learned profile")
        let loops = try dir("races")
        for i in 1...30 {
            let location = loops.appendingPathComponent(String(i), isDirectory: true)
            try PersonalStyleEngine.saveProfile(snap.profile, in: location)
            stale.reloadStyleProfiles(in: location)
            s.reloadStyleProfiles(in: location)
            let predecessor = try StyleProfileStore.snapshot(id, in: location)
            s.appendToStyleProfile(id, fromFolder: b, in: location)
            guard s.styleTrainingRunning, s.deleteStyleProfile(id, in: location) else {
                throw Failure(reason: "delete during append \(i) " + s.styleTrainingNote)
            }
            // Model a second process finishing after the deletion.
            var refused = false
            do { try StyleProfileStore.commit(id: id, data: two.data, replacing: predecessor, in: location) }
            catch StyleProfileStore.Failure.changed { refused = true }
            guard refused && !fm.fileExists(atPath: StyleProfileStore.file(id, in: location).path),
                  let restore = StyleProfileStore.latestBackup(id, in: location),
                  try Data(contentsOf: restore) == snap.data else { throw Failure(reason: "resurrected \(i)") }
            s.trainStyleProfile(name: "cancel", fromFolder: b, in: location)
            s.cancelStyleProfileTraining()
            s.trainStyleProfile(name: "kept", fromFolder: c, in: location)
            try await settle(s)
            let next = try need(s.activeStyleProfileID, "new archive \(i)")
            s.appendToStyleProfile(next, fromFolder: a, in: location)
            s.cancelStyleProfileTraining()
            s.appendToStyleProfile(next, fromFolder: b, in: location)
            try await settle(s)
            let note = s.styleTrainingNote
            try await Task.sleep(nanoseconds: 40_000_000)
            let profiles = PersonalStyleEngine.listProfiles(in: location)
            guard profiles.count == 1, profiles.first?.name == "kept", profiles.first?.id == next,
                  profiles.first?.exemplars.map(\.params.exposure) == [0.35, -0.45],
                  s.styleTrainingNote == note, s.styleTrainingOwner == nil, s.styleTrainingProgress == 0 else {
                throw Failure(reason: "stale callback or write \(i)")
            }
        }
        try check(true, "F09 30 rounds delete during append, cancel/rebuild and cancel/retry, no stale writes or callbacks")
        s.reloadStyleProfiles(in: p)
        try check(s.deleteStyleProfile(id, in: p) && s.restoreStyleProfile(id, in: p), "F09 delete has an accessible undo")
        let restored = try StyleProfileStore.snapshot(id, in: p)
        try check(restored.data == four.data, "F09 deleted archive restored byte for byte")
    }

    static func limits() async throws {
        let s = AppState(), p = try dir("limits")
        defer { s.suspendPreviewWork() }
        let files = try dir("sources")
        let single = try dir("incoming")
        try jpg(single, "Frame.jpg", 8, ev: 0.55)
        let first = try await reviewed(s, single, p)
        var legacy = try StyleProfileStore.snapshot(first.request.id, in: p).profile
        legacy.id = UUID()
        legacy.exemplars[0].origin = nil
        try PersonalStyleEngine.saveProfile(legacy, in: p)
        let original = try StyleProfileStore.snapshot(legacy.id, in: p)
        s.reloadStyleProfiles(in: p)
        let migration = try await reviewed(s, single, p, to: legacy.id)
        try check(migration.awaitingSelection && migration.notices.first?.reason == .legacy && migration.selected.isEmpty,
                  "F11 legacy missing source identity cannot be matched by name")
        s.selectStyleSample(migration.samples[0])
        s.learnSelectedStyleSamples()
        try await settle(s)
        let migrated = try StyleProfileStore.snapshot(legacy.id, in: p)
        try check(migrated.profile.sampleCount == 2 && migrated.profile.exemplars[0].origin == nil &&
                  migrated.profile.exemplars[1].origin != nil && s.restoreStyleProfile(legacy.id, in: p),
                  "F11 legacy review adds alongside existing sample and exposes rollback")
        let restored = try StyleProfileStore.snapshot(legacy.id, in: p)
        try check(restored.data == original.data, "F11 original legacy bytes restored")
        for index in 1...499 {
            _ = try autoreleasepool {
                try jpg(files, String(format: "frame%03d.jpg", index), index, ev: 0.55)
            }
        }
        let base = try await reviewed(s, files, p)
        let id = base.request.id
        try check(base.added == 499 && !base.awaitingSelection, "F11 real 499-image training")
        try jpg(files, "frame500.jpg", 500, ev: -0.22)
        let request = StyleLearningRequest(id: UUID(), appending: false, name: "limit", folder: files, directory: p)
        let exact = try StyleLearningScanner.scan(request)
        try check(exact.selected.count == 500 && !exact.awaitingSelection, "F11 exactly 500 are selectable")
        let overflow = try jpg(files, "frame501.jpg", 501, ev: 0.7)
        let tooMany = try StyleLearningScanner.scan(request)
        try check(tooMany.selected.count == 500 && tooMany.samples.count == 501 && tooMany.awaitingSelection &&
                  tooMany.notices.last?.url == overflow && tooMany.notices.last?.reason == .capacity,
                  "F11 501st input listed by name, no silent cutoff")
        let append = try await reviewed(s, files, p, to: id)
        let before = try StyleProfileStore.snapshot(id, in: p)
        try check(before.profile.sampleCount == 499 && append.awaitingSelection && append.chosen.count == 1
                  && append.samples.count == 2 && append.notices.last?.url == overflow,
                  "F11 499+2 leaves previous archive intact until review")
        s.learnSelectedStyleSamples()
        try await settle(s)
        let full = try StyleProfileStore.snapshot(id, in: p)
        try check(full.profile.sampleCount == 500 && Array(full.profile.exemplars.prefix(499)) == before.profile.exemplars
                  && full.profile.exemplars.last?.fileName == "frame500.jpg", "F11 500th real example saved with no evictions")
        let blocked = try await reviewed(s, files, p, to: id)
        let unchanged = try StyleProfileStore.snapshot(id, in: p)
        try check(blocked.capacity == 0 && blocked.selected.isEmpty && blocked.samples.map(\.url) == [overflow]
                  && unchanged.data == full.data && unchanged.stamp == full.stamp, "F11 no-op at capacity preserves 500")
        try check(s.restoreStyleProfile(id, in: p), "F11 restore operation succeeds")
        let rolledBack = try StyleProfileStore.snapshot(id, in: p)
        try check(rolledBack.data == before.data, "F11 rollback to all 499 original samples, byte for byte")
    }
}
