import AppKit
@testable import InteractionKit

extension Phos524Test {
    typealias Archive = StyleProfileStore

    static func refused(_ label: String, _ body: () throws -> Void) throws {
        do { try body() } catch { return }
        throw Failure(reason: "unexpected success " + label)
    }

    static func store() async throws {
        var edit = EditParams()
        edit.exposure = 0.45
        let file = fixtures.appendingPathComponent(names[0] + "-finished.jpg")
        let first = await PersonalStyleEngine.trainProfile(name: "A", from: [(url:file, params:edit, exif:nil)])
        try check(first.sampleCount == 1, "valid profile")
        try archiveRecovery(first)
        try await races(first)
        if let location = ProcessInfo.processInfo.environment["PHOS_SCRATCH_MOUNT"] {
            try fullVolume(first, URL(fileURLWithPath: location, isDirectory: true))
        }
    }

    static func adding(_ name: String, to value: PersonalStyleProfile) -> PersonalStyleProfile {
        var result = value
        var extra = result.exemplars[0]
        extra.id = UUID()
        extra.fileName = name
        result.exemplars.append(extra)
        return result
    }

    static func archiveRecovery(_ first: PersonalStyleProfile) throws {
        let directory = try dir("repair")
        let a = AppState(), b = AppState()
        defer { a.suspendPreviewWork(); b.suspendPreviewWork() }
        let id = first.id
        var separate = first
        separate.id = UUID()
        separate.name = "Other"
        try PersonalStyleEngine.saveProfile(first, in: directory)
        try PersonalStyleEngine.saveProfile(separate, in: directory)
        let other = try Archive.snapshot(separate.id, in: directory)
        let base = try Archive.snapshot(id, in: directory)
        let two = adding("Two.jpg", to: base.profile)
        try Archive.commit(id: id, data: Archive.encode(two), replacing: base, in: directory)
        let second = try Archive.snapshot(id, in: directory)
        let three = adding("Three.jpg", to: second.profile)
        try Archive.commit(id: id, data: Archive.encode(three), replacing: second, in: directory)
        let full = try Archive.snapshot(id, in: directory)
        a.reloadStyleProfiles(in: directory)
        a.activeStyleProfileID = id
        let head = Archive.file(id, in: directory)
        let last = try need(Archive.latestBackup(id, in: directory), "history")
        let broken = Data(full.data.prefix(87))
        try broken.write(to: head, options: .atomic)
        try Data([0x7b, 0x5b]).write(to: last, options: .atomic)
        a.reloadStyleProfiles(in: directory)
        b.reloadStyleProfiles(in: directory)
        try check(a.activeStyleProfileID == id && a.styleProfiles.allSatisfy { $0.id != id } &&
                  b.activeStyleProfileID == nil && b.styleProfiles.map(\.id) == [separate.id],
                  "silent substitution in existing or new window")
        let observation = try need(a.styleProfileProblems.first, "damaged head not listed")
        let fallback = try need(observation.backup, "older backup")
        try check(observation.profileID == id && fallback.count == 1 && fallback.url != last &&
                  fallback.name == first.name && fallback.samples.count == 1 &&
                  observation.missingNames == ["Two.jpg", "Three.jpg"] &&
                  (try Data(contentsOf: fallback.url)) == base.data && (try Data(contentsOf: head)) == broken,
                  "recovery preview or loss list incomplete")
        let corruptHash = sha(broken)
        try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: head.path)
        a.reloadStyleProfiles(in: directory)
        try check(!a.repairStyleProfile(try need(a.styleProfileProblems.first, "read only")) &&
                  (try Data(contentsOf: head)) == broken, "read-only repair")
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: head.path)
        var future = try need(JSONSerialization.jsonObject(with: full.data) as? [String: Any], "profile JSON")
        for field in ["formatVersion", "version", "schema", "schemaVersion"] {
            var json = future
            json[field] = 999
            let bytes = try JSONSerialization.data(withJSONObject: json)
            try bytes.write(to: head, options: .atomic)
            a.reloadStyleProfiles(in: directory)
            let issue = try need(a.styleProfileProblems.first, "newer " + field)
            try check(issue.message == Archive.Failure.newer.localizedDescription && issue.backup == nil &&
                      !a.repairStyleProfile(issue) && (try Data(contentsOf: head)) == bytes,
                      "do not downgrade unknown " + field)
        }
        future.removeValue(forKey: "exemplars")
        let empty = try JSONSerialization.data(withJSONObject: future)
        try empty.write(to: head, options: .atomic)
        a.reloadStyleProfiles(in: directory)
        try check(a.styleProfileProblems.count == 1, "empty current skipped")
        try broken.write(to: head, options: .atomic)
        a.reloadStyleProfiles(in: directory)
        let stale = try need(a.styleProfileProblems.first, "stale")
        try base.data.write(to: fallback.url, options: .atomic)
        try check(!a.repairStyleProfile(stale) && (try Data(contentsOf: head)) == broken, "backup replaced")
        a.reloadStyleProfiles(in: directory)
        let approved = try need(a.styleProfileProblems.first, "approved")
        try check(a.repairStyleProfile(approved) && a.styleProfileProblems.isEmpty &&
                  a.activeStyleProfileID == id && (try Archive.snapshot(id, in: directory).data) == base.data &&
                  (try Archive.snapshot(separate.id, in: directory).data) == other.data, "verified repair")
        let damaged = try fm.contentsOfDirectory(at: directory.appendingPathComponent("Damaged"), includingPropertiesForKeys: nil)
        try check(damaged.count == 1 && (try Data(contentsOf: damaged[0])) == broken, "quarantine")
        let secondHead = Archive.file(separate.id, in: directory)
        try broken.write(to: secondHead, options: .atomic)
        a.reloadStyleProfiles(in: directory)
        let noBackup = try need(a.styleProfileProblems.first, "unrecoverable issue")
        try check(noBackup.profileID == separate.id && noBackup.backup == nil && !a.repairStyleProfile(noBackup) &&
                  (try Data(contentsOf: secondHead)) == broken, "damaged without backup")
        try record("R04-repair", ["previousSamples":3, "recovered":fallback.count, "missing":observation.missingNames ?? [],
                                   "before":corruptHash, "preserved":sha(try Data(contentsOf: damaged[0])),
                                   "after":sha(try Data(contentsOf: head)), "expected":sha(base.data),
                                   "readOnly":true, "futureVersions":4, "staleBackup":true, "noBackup":true,
                                   "noAutomaticFallback":true])
    }

    static func races(_ first: PersonalStyleProfile) async throws {
        let sources = try dir("learn-cancel")
        for (i, n) in names.prefix(3).enumerated() {
            let url = sources.appendingPathComponent(n + ".jpg")
            try fm.copyItem(at: fixtures.appendingPathComponent(n + "-finished.jpg"), to: url)
            var edits = EditParams()
            edits.exposure = Double(i + 1) * 0.1
            try SidecarStore.write(Sidecar(params: edits), for: url)
        }
        let a = AppState(), b = AppState()
        defer { a.suspendPreviewWork(); b.suspendPreviewWork() }
        let id = first.id
        let firstBytes = try Archive.encode(first)
        for round in 0..<30 {
            let directory = try dir("race-\(round)")
            let head = Archive.file(id, in: directory)
            try Archive.commit(id: id, data: firstBytes, replacing: nil, in: directory)
            let initial = try Archive.snapshot(id, in: directory)
            a.reloadStyleProfiles(in: directory)
            b.reloadStyleProfiles(in: directory)
            a.appendToStyleProfile(id, fromFolder: sources, in: directory)
            let pending = try need(a.styleTrainingTask, "cancel should have a live task")
            if round % 3 == 1 { await Task.yield() }
            if round % 3 == 2 { try await Task.sleep(nanoseconds: 1_000_000) }
            try check(a.styleTrainingRunning, "unexpected immediate publish")
            a.cancelStyleProfileTraining()
            await pending.value
            try check(!a.styleTrainingRunning && a.styleTrainingTask == nil &&
                      (try Archive.snapshot(id, in: directory).data) == firstBytes &&
                      Archive.latestBackup(id, in: directory) == nil, "late cancelled write \(round)")
            let proposal = adding("Added-\(round).jpg", to: initial.profile)
            let proposed = try Archive.encode(proposal)
            let stale = try Archive.snapshot(id, in: directory)
            do {
                try Archive.commit(id: id, data: proposed, replacing: initial, in: directory) { _, _ in
                    throw CocoaError(.fileWriteOutOfSpace)
                }
                throw Failure(reason: "out-of-space reported success")
            } catch let error as CocoaError {
                try check(error.code == .fileWriteOutOfSpace &&
                          Archive.recoveryMessage(for: error) == L10n.tr("磁盘空间不足。请腾出空间后重试。"),
                          "error diagnosis")
            }
            try check((try Data(contentsOf: head)) == firstBytes && Archive.latestBackup(id, in: directory) == nil,
                      "failed publish changed generation \(round)")
            try Archive.commit(id: id, data: proposed, replacing: initial, in: directory)
            try refused("late writer") {
                try Archive.commit(id: id, data: firstBytes, replacing: stale, in: directory)
            }
            try check(!b.deleteStyleProfile(id, in: directory) && (try Data(contentsOf: head)) == proposed,
                      "stale window deleted new samples")
            a.reloadStyleProfiles(in: directory)
            a.appendToStyleProfile(id, fromFolder: sources, in: directory)
            let cancelledByDelete = try need(a.styleTrainingTask, "pending before delete")
            try check(a.deleteStyleProfile(id, in: directory), "delete \(round)")
            await cancelledByDelete.value
            try check(!fm.fileExists(atPath: head.path) && !a.styleTrainingRunning && a.lastDeletedStyleID == id,
                      "cancelled training resurrected deleted archive")
            try check(a.restoreStyleProfile(id, in: directory) && (try Data(contentsOf: head)) == proposed &&
                      a.styleProfiles.first?.sampleCount == 2, "undo lost samples \(round)")
            let bad = Data(proposed.prefix(75))
            try bad.write(to: head, options: .atomic)
            a.reloadStyleProfiles(in: directory)
            b.reloadStyleProfiles(in: directory)
            let aPoint = try need(a.styleProfileProblems.first, "a issue")
            let bPoint = try need(b.styleProfileProblems.first, "b issue")
            try refused("repair full") {
                try Archive.repair(aPoint, in: directory) { _, _ in throw POSIXError(.ENOSPC) }
            }
            try check((try Data(contentsOf: head)) == bad && b.repairStyleProfile(bPoint),
                      "repair retry \(round)")
            let repaired = try Archive.snapshot(id, in: directory)
            try check(repaired.data == proposed, "recovered incorrect backup")
            let winner = try Archive.encode(adding("Concurrent-\(round).jpg", to: repaired.profile))
            try Archive.commit(id: id, data: winner, replacing: repaired, in: directory)
            try check(!a.repairStyleProfile(aPoint) && (try Data(contentsOf: head)) == winner &&
                      a.styleProfiles.first?.sampleCount == 3 && a.styleProfileProblems.isEmpty,
                      "stale approval replaced newer generation")
            try record("R07-window-\(round)", ["round":round, "initial":sha(firstBytes), "retry":sha(proposed),
                                                "undo":sha(repaired.data), "winningSave":sha(winner),
                                                "final":sha(try Data(contentsOf: head)), "staleRefused":true,
                                                "cancel":true, "delete":true, "noSpace":true, "lateWrites":0])
        }
    }

    /// A separately mounted, tiny, disposable disk image only. Never fill a
    /// directory on the startup volume, even if the caller supplies a bad path.
    static func fullVolume(_ first: PersonalStyleProfile, _ mount: URL) throws {
        var disk = statfs(), parent = statfs()
        let resolved = mount.resolvingSymlinksInPath().path
        guard resolved == root.resolvingSymlinksInPath().appendingPathComponent("mount").path,
              fm.fileExists(atPath: mount.appendingPathComponent(".isolated-style-store").path),
              statfs(mount.path, &disk) == 0, statfs(root.path, &parent) == 0,
              disk.f_fsid.val.0 != parent.f_fsid.val.0 || disk.f_fsid.val.1 != parent.f_fsid.val.1,
              disk.f_blocks * UInt64(disk.f_bsize) <= 40 * 1024 * 1024 else { throw Failure(reason: "unsafe test disk") }
        let directory = mount.appendingPathComponent("Profiles", isDirectory: true)
        let ballast = mount.appendingPathComponent("ballast")
        let id = first.id
        try PersonalStyleEngine.saveProfile(first, in: directory)
        let original = try Archive.snapshot(id, in: directory)
        var big = first
        for n in 0..<16 { big = adding("Sample-\(n).jpg", to: big) }
        let bulk = try Archive.encode(big)
        for round in 0..<30 {
            try check(statfs(mount.path, &disk) == 0, "space")
            let available = Int(disk.f_bavail) * Int(disk.f_bsize)
            try check(available > 8 * 1024 * 1024 && available <= 40 * 1024 * 1024, "scratch limits")
            let reserve = 96 * 1024
            try Data(repeating: 0x73, count: available - reserve).write(to: ballast)
            try check(statfs(mount.path, &disk) == 0, "scratch volume")
            let free = Int(disk.f_bavail) * Int(disk.f_bsize)
            let prior = try Archive.snapshot(id, in: directory)
            let history = Archive.latestBackup(id, in: directory)
            try check(free >= prior.data.count && free < bulk.count && prior.data == original.data, "volume precondition")
            var failure = 0
            do { try Archive.commit(id: id, data: bulk, replacing: prior, in: directory) }
            catch {
                try check(BatchExportJournal.noSpace(error, at: directory), "real out of space")
                failure = (error as NSError).code
            }
            try check(failure != 0 && (try Archive.snapshot(id, in: directory).data) == original.data &&
                      Archive.latestBackup(id, in: directory) == history, "failure preserved head and backup")
            try fm.removeItem(at: ballast)
            try Archive.commit(id: id, data: bulk, replacing: prior, in: directory)
            let updated = try Archive.snapshot(id, in: directory)
            let undo = try need(Archive.latestBackup(id, in: directory), "backup after retry")
            try check(updated.profile.sampleCount == 17 && updated.data == bulk &&
                      (try Data(contentsOf: undo)) == prior.data, "missing retry")
            try Archive.restore(id, from: undo, replacing: updated, in: directory)
            let restored = try Archive.snapshot(id, in: directory)
            try check(restored.data == original.data, "exact undo after full volume")
            try record("R07-volume-\(round)", ["round":round, "free":free, "write":bulk.count, "error":failure,
                                                "before":sha(prior.data), "retry":sha(updated.data), "after":sha(restored.data)])
        }
    }
}
