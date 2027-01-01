import AppKit
import Combine
import Foundation
@testable import InteractionKit

extension Phos523Test {
    static func trainingProfiles() async throws -> [PersonalStyleProfile] {
        let training = try dir("training")
        var photos: [(url: URL, params: EditParams, exif: PhotoEXIFHints?)] = []
        for i in 0..<24 {
            let file = try jpg(training, "frame-\(i).jpg", 95 + i)
            var p = edit(0.35 + Double(i % 7) * 0.03)
            p.vibrance = 15; p.shadows = 16; p.temperature = Double(i % 9) + 2
            photos.append((url: file, params: p, exif: nil))
        }
        let one = await PersonalStyleEngine.trainProfile(name: "One", from: [photos[0]])
        let many = await PersonalStyleEngine.trainProfile(name: "Many", from: photos)
        try check(one.sampleCount == 1 && many.sampleCount == 24, "F14 trained one- and 24-example profiles")
        return [one, many]
    }

    static func idle(_ s: AppState) -> Bool {
        s.batchTask == nil && s.aiBatchOwner == nil && !s.syncRunning && s.jobCancellation == nil &&
        s.syncProgress == 0 && !s.jobRunning
    }

    /// Existing parent and missing leaf have different /private aliases on
    /// macOS. A cancelled export must resume without requiring a preexisting file.
    static func pendingExportPaths() throws {
        let physical = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent("Phos523-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: physical, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: physical) }
        let folder = physical.appendingPathComponent("未完成的交付 01", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        let jobs = try dir("export-jobs")
        let src = try jpg(dir("export-src"))
        let target = folder.appendingPathComponent("Frame-2.jpg", isDirectory: false)
        var settings = ExportSettings()
        settings.format = "jpg"
        let item = BatchExportItemOutcome(id: UUID(), displayName: "Frame", sourceURL: src, virtualCopyID: nil,
                                          cameraModel: "", destinationURL: target, status: .cancelled,
                                          sourceStamp: PhotoSourceStamp.capture(src))
        let report = BatchExportReport(recoveryRevision: UUID(), rootID: UUID(), labelPrefix: "Pending",
                                       directory: folder, settings: settings, wasCancelled: true,
                                       outcomes: [item], totalCount: 1)
        _ = try BatchExportJournal.begin(in: jobs, report: report, replacing: nil)
        let pending = try BatchExportJournal.recover(in: jobs, id: report.rootID)
        try check(pending.outcomes == [item] && pending.wasCancelled && !fm.fileExists(atPath: target.path),
                  "F17 missing destination in an existing /private/tmp directory resumes as pending")
        let plan = jobs.appendingPathComponent(report.rootID.uuidString).appendingPathComponent("plan.json")
        let saved = try Data(contentsOf: plan)
        for outside in [physical.appendingPathComponent("Frame-2.jpg"),
                        folder.appendingPathComponent("other/Frame-2.jpg"),
                        folder.appendingPathComponent("Frame-2.png")] {
            var packet = try need(JSONSerialization.jsonObject(with: saved) as? [String: Any], "journal")
            var payload = try need(packet["report"] as? [String: Any], "report")
            var rows = try need(payload["outcomes"] as? [[String: Any]], "outcomes")
            rows[0]["destinationURL"] = outside.absoluteString
            payload["outcomes"] = rows
            packet["report"] = payload
            try JSONSerialization.data(withJSONObject: packet).write(to: plan, options: .atomic)
            do {
                _ = try BatchExportJournal.recover(in: jobs, id: report.rootID)
                throw Failure(reason: "accepted a redirected export")
            } catch BatchExportJournal.Failure.corrupt {
                try check(!fm.fileExists(atPath: outside.path), "F17 rejected modified parent or extension " + outside.lastPathComponent)
            }
        }
        try saved.write(to: plan, options: .atomic)
        try fm.moveItem(at: folder, to: physical.appendingPathComponent("previous"))
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        do {
            _ = try BatchExportJournal.recover(in: jobs, id: report.rootID)
            throw Failure(reason: "accepted a substituted output folder")
        } catch BatchExportJournal.Failure.unavailable {
            try check(try fm.contentsOfDirectory(atPath: folder.path).isEmpty,
                      "F17 same name replacement directory cannot receive the pending file")
        }
    }

    static func batch() async throws {
        try pendingExportPaths()
        let profile = try await trainingProfiles()[0]
        let ref = try jpg(dir("ref"), "reference.jpg", 50)
        for mode in ["style", "match", "auto"] {
            let folder = try dir(mode)
            let a = try jpg(folder, "Frame.jpg", 3)
            let b = try jpg(folder, "Other.jpg", 7)
            let s = try await open(folder, count: 2)
            defer { s.suspendPreviewWork() }
            s.selectedPhotos = Set(s.items.map(\.id))
            let targets = s.aiBatchTargets()
            try check(targets.count == 2 && idle(s), "F13 two explicit targets, clean launcher " + mode)
            let label = L10n.tr(mode == "style" ? "AI 个人风格初修前" : mode == "match" ? "AI 统色前" : "AI 批量初修前")
            func start(_ strength: Double = 1, with list: [SyncTarget]? = nil) {
                let effective = list ?? targets
                switch mode {
                case "style": s.startBatchApplyStyleProfile(profile, targets: effective, strength: strength)
                case "match":
                    var options = ColorMatchOptions()
                    options.strength = strength
                    s.startBatchAIMatch(referenceURL: ref, targets: effective, options: options)
                default: s.startBatchAutoDevelop(targets: effective, adaptiveMasks: false, strength: strength)
                }
            }
            func finish(_ reason: String) async throws {
                await s.batchTask?.value
                try check(idle(s), "F13 " + mode + " frees task, owner and progress after " + reason)
            }
            func counts() throws -> [Int] {
                try [a, b].map { try SidecarStore.read(for: $0)?.snapshots.count ?? 0 }
            }
            // Match and Auto deliberately skip an unchanged result. Restore
            // identical input edits between trials, retaining every snapshot,
            // so success always requires two actual writes on the same state.
            func restoreInput() throws {
                for url in [a, b] {
                    guard var record = try SidecarStore.read(for: url) else { continue }
                    record.params = EditParams()
                    try SidecarStore.write(record, for: url)
                    if url == s.current?.url { s.refreshSynchronizedRecord(record, updateCurrent: true) }
                }
            }
            func retry(_ reason: String) async throws {
                try restoreInput()
                let before = try counts()
                start()
                guard let task = s.batchTask else { throw Failure(reason: "retry refused \(mode) \(reason)") }
                await task.value
                let after = try counts()
                try check(idle(s) && s.jobFailures.isEmpty && after == before.map { $0 + 1 },
                          "F13 " + mode + " successful immediate retry after " + reason)
            }
            for strength in [0.0, -0.1, .nan] {
                start(strength)
                try await finish("invalid strength")
            }
            try check(!fm.fileExists(atPath: SidecarStore.url(for: a).path) &&
                      !fm.fileExists(atPath: SidecarStore.url(for: b).path), "F12 " + mode + " zero produces no records")
            try await retry("0% to 100%")
            for target in targets {
                let saved = try need(SidecarStore.read(for: target.url), "saved \(mode) batch")
                try check(saved.snapshots.count == 1 && saved.snapshots[0].name == label &&
                          saved.snapshots[0].params == EditParams(), "F12 " + mode + " snapshot for " + target.url.lastPathComponent)
            }
            start()
            s.cancelJobs()
            try await finish("pre-start cancellation")
            try check(try counts() == [1, 1], "F13 " + mode + " cancellation before first write")
            try await retry("cancel")
            start(with: [])
            try await finish("empty target list")
            try await retry("empty")
            let card = CameraCardVolume(volumeURL: folder, scanRootURL: folder, name: "Read only",
                                        brandHint: nil, isRemovable: true, isReadOnly: true,
                                        totalBytes: 1000, availableBytes: 500, hasDCIM: true)
            s.detectedCameraCards = [card]
            start()
            try await finish("camera card protection")
            try check(try counts() == [3, 3], "F13 " + mode + " protected files unchanged")
            if mode == "style" {
                let prior = s.params
                try check(s.applyStyleProfileToCurrent(profile) == nil && s.params == prior,
                          "F10 single style operation reports a protected target as unsuccessful")
            }
            s.detectedCameraCards = []
            try await retry("read-only")
            let priorParams = s.params
            s.params.exposure += 0.2
            try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
            defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
            start()
            try await finish("failed current save")
            try check(try counts() == [4, 4] && s.workflowError != nil, "F13 " + mode + " failed save aborts batch")
            if mode == "style" {
                s.trainStyleProfile(name: "must not learn stale state", fromFolder: folder, in: try dir("no-stale"))
                try await settle(s)
                try check(s.styleLearningReview == nil && !s.styleTrainingNote.isEmpty &&
                          PersonalStyleEngine.listProfiles(in: try dir("no-stale")).isEmpty,
                          "F10 failed current sidecar save prevents training stale edits")
            }
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            s.params = priorParams
            s.workflowError = nil
            try await retry("save failure")
            let bad = try jpg(dir("bad-" + mode))
            try Data("{".utf8).write(to: SidecarStore.url(for: bad))
            start(with: [SyncTarget(bad)])
            try await finish("unreadable target record")
            try check(s.jobFailures.count == 1, "F13 " + mode + " reports a genuine failed target")
            try await retry("failed target")
            try restoreInput()
            start()
            let owner = s.aiBatchOwner
            start()
            try check(owner != nil && s.aiBatchOwner == owner, "F13 " + mode + " rejects a duplicate active start")
            try await finish("double click")
            try check(try counts() == [7, 7], "F13 " + mode + " one generation writes exactly once per photo")
            try restoreInput()
            // Emulate replacement before the old queued task gets the main actor.
            start()
            let superseded = try need(s.batchTask, "superseded")
            s.batchTask = nil
            start()
            let newOwner = try need(s.aiBatchOwner, "new owner")
            let current = try need(s.batchTask, "new task")
            await superseded.value
            try check(s.aiBatchOwner == newOwner || idle(s), "F13 " + mode + " old completion does not clear new owner")
            await current.value
            try check(try counts() == [8, 8] && idle(s), "F13 " + mode + " superseded task did not publish")
            if mode == "style" {
                try restoreInput()
                s.startBatchAutoDevelop(targets: targets, adaptiveMasks: false)
                try await finish("another operation on same state")
                try check(try counts() == [9, 9], "F12 style retry followed by auto without restarting")
            }
            let more = try dir("cancel-" + mode)
            let files = try (0..<11).map { try jpg(more, "\($0).jpg", 3 + $0) }
            var cancelled = false
            let observation = s.$syncProgress.sink { value in
                if value > 0 && !cancelled { cancelled = true; s.cancelJobs() }
            }
            start(with: files.prefix(9).map { SyncTarget($0) })
            await s.batchTask?.value
            observation.cancel()
            let completed = try files.compactMap { try SidecarStore.read(for: $0) }
            try check(cancelled && idle(s) && completed.count == 1 && completed[0].snapshots.count == 1
                      && completed[0].snapshots[0].params == EditParams()
                      && files.suffix(2).allSatisfy { !fm.fileExists(atPath: SidecarStore.url(for: $0).path) },
                      "F15 " + mode + " cancel after first publication leaves only one restorable target")
        }
    }
}
