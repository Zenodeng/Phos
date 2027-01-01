import AppKit
import CoreImage
import Foundation
import ImageIO
import Darwin
@testable import InteractionKit

/// Fixtures are written into a disposable folder. Tests never open the user's
/// library. A mounted test volume is optional and checked before it is filled.
@main @MainActor
struct ReleaseReliabilityTest {
    static let fm = FileManager.default
    static var passed = 0, failed = 0
    static let fixtures = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent("Tools/Fixtures/Phos510", isDirectory: true)

    static func check(_ condition: Bool, _ message: String) {
        if condition { passed += 1 } else { failed += 1 }
        print(condition ? "PASS:" : "FAIL:", message)
        fflush(stdout)
    }

    static func need<T>(_ value: T?, _ text: String) throws -> T {
        guard let value else { throw NSError(domain: "Phos511", code: 1, userInfo: [NSLocalizedDescriptionKey: text]) }
        return value
    }

    static func wait(_ title: String, _ done: @MainActor () -> Bool) async throws {
        for _ in 0..<1500 {
            if done() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        throw NSError(domain: "Phos511", code: 2, userInfo: [NSLocalizedDescriptionKey: title])
    }

    static func subdir(_ root: URL, _ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func jpeg(_ url: URL) throws {
        let chart = CIFilter(name: "CICheckerboardGenerator")!.outputImage!
            .cropped(to: CGRect(x: 0, y: 0, width: 720, height: 480))
        var settings = ExportSettings()
        settings.format = "jpg"
        try Engine.write(chart, to: url, settings: settings)
    }

    static func settings() -> ExportSettings {
        var settings = ExportSettings()
        settings.format = "tiff"
        settings.tiffBitDepth = 16
        settings.stripGPS = true
        settings.maxLongEdge = 720
        return settings
    }

    static func seed(_ root: URL, count: Int) throws -> [PhotoItem] {
        let source = try subdir(root, "input")
        return try (0..<count).map { i in
            let url = source.appendingPathComponent("photo-\(i).jpg")
            if !fm.fileExists(atPath: url.path) { try jpeg(url) }
            return PhotoItem(id: PhotoItem.stableID(for: url), url: url)
        }
    }

    static func state(_ directory: URL) -> AppState {
        let s = AppState()
        s.batchRecoveryRoot = directory
        return s
    }

    static func checkUpgrade(_ root: URL) async throws {
        let directory = try subdir(root, "upgrade")
        let photo = directory.appendingPathComponent("frame.jpg")
        try jpeg(photo)
        let bytes = try Data(contentsOf: photo)
        let path = photo.deletingPathExtension().appendingPathExtension("rawforge.json")
        let oldBytes = try Data(contentsOf: fixtures.appendingPathComponent("sidecar.json"))
        try oldBytes.write(to: path)
        let record = try need(SidecarStore.read(for: photo), "legacy sidecar missing")
        let copy = try need(record.virtualCopies.first, "virtual copy missing")
        check(record.rating == 5 && record.colorLabel == .yellow && record.picked && !record.rejected
              && record.keywords == ["人像", "studio"] && record.snapshots.count == 1
              && record.params.exposure == 0.75 && record.params.tint == -20,
              "U1 5.1.0 master, snapshots and flags decode from legacy filename")
        let copyRecipe = try SidecarStore.resolveExportParams(for: photo, virtualCopyID: copy.id, cameraModel: "")
        check(copy.name == "Cool copy" && copy.picked && copy.rating == 3 && copy.colorLabel == .purple
              && copy.snapshots.first?.params == record.params && copyRecipe.exposure == -0.5 && copyRecipe.tint == 14,
              "U2 5.1.0 virtual copy keeps independent edits, label, flags and snapshot")
        let presets = WorkspacePresetCatalog.load(fixtures.appendingPathComponent("preset.json"), fallback: [])
        let exportPresets = ExportPresetCatalog.load(fixtures.appendingPathComponent("export-presets.json"))
        let settings = try JSONDecoder().decode(ExportSettings.self, from: Data(contentsOf: fixtures.appendingPathComponent("settings.json")))
        check(presets.error == nil && presets.presets.first?.params == copyRecipe
              && presets.presets.first?.group == "Custom" && exportPresets.error == nil
              && exportPresets.presets.last?.name == "Client 510" && exportPresets.presets.last?.settings == settings,
              "U3 both edit and export catalogs from the published version survive upgrade")
        let suite = "test.phos.reliability." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(try Data(contentsOf: fixtures.appendingPathComponent("settings.json")), forKey: ExportSettingsStore.settingsKey)
        let loaded = ExportSettingsStore.loadRaw(from: defaults)
        check(loaded == settings && loaded.maxLongEdge == 1800 && loaded.quality == 0.83 && loaded.stripGPS,
              "U4 legacy export quality, dimensions and GPS preference retained")

        let oldItem = PhotoItem(id: UUID(uuidString: "00000000-0000-4000-8000-000000000005")!, url: photo)
        let csv = try Data(contentsOf: fixtures.appendingPathComponent("client.csv"))
        let legacy = ProofingExporter.matchClientCSV(csv, items: [oldItem], mappingDirectory: fixtures)
        check(legacy.block == nil && legacy.matchedCount == 0 && legacy.needsConfirmationRows.count == 1
              && legacy.warning != nil, "U5 real 5.1.0 gallery without digest opens for manual review only")
        let s = AppState()
        defer { s.suspendPreviewWork() }
        _ = s.openFolder(directory)
        try await wait("upgrade photo") { s.items.count == 2 && !s.folderLoading && s.source != nil }
        let baseIndex = try need(s.items.firstIndex { !$0.isVirtualCopy }, "no master")
        let copyIndex = try need(s.items.firstIndex { $0.virtualCopyID == copy.id }, "no copy")
        let untouched = try Data(contentsOf: path) == oldBytes
        check(s.items[baseIndex].rating == 5 && s.items[copyIndex].rating == 3 && untouched,
              "U6 actual AppState opens the legacy folder and preserves original sidecar bytes")
        // Import now persists a local history alongside a custom map directory.
        // Keep the historical fixture itself read-only across repeated test runs.
        let legacyMaps = try subdir(root, "legacy-maps")
        let map = fixtures.appendingPathComponent("123456abcdef.json")
        try fm.copyItem(at: map, to: legacyMaps.appendingPathComponent(map.lastPathComponent))
        let review = await s.importProofingSelection(from: fixtures.appendingPathComponent("client.csv"),
                                                     mappingDirectory: legacyMaps)
        let archived = try ClientReceiptStore(folder: directory, mappingDirectory: legacyMaps).read()
        let stillUntouched = try Data(contentsOf: path) == oldBytes
        check(review?.markedCount == 0 && review?.needsConfirmationRows.count == 1
              && archived.rounds.count == 1 && archived.active?.receipt.galleryID == "123456abcdef"
              && archived.active?.marks.isEmpty == true
              && stillUntouched && s.items[baseIndex].colorLabel == .yellow,
              "U7 old receipt cannot relabel a master or virtual copy")
        _ = s.select(copyIndex)
        try await wait("load virtual copy") { s.loadedPhotoID == s.items[copyIndex].id && s.source != nil }
        check(s.params == copy.params && s.snapshots == copy.snapshots,
              "U8 virtual copy opens with the exact 5.1.0 recipe")
        let saved = s.setRating(4, for: s.items[copyIndex].id)
        let migrated = try need(SidecarStore.read(for: photo), "migration record missing")
        let migratedCopy = try need(migrated.virtualCopies.first, "migration lost virtual copy")
        let originalFileUnchanged = try Data(contentsOf: photo) == bytes && Data(contentsOf: path) == oldBytes
        check(saved && originalFileUnchanged && migrated.params == record.params
              && migrated.rating == 5 && migrated.snapshots == record.snapshots && migrated.keywords == record.keywords
              && migratedCopy.rating == 4 && migratedCopy.id == copy.id && migratedCopy.params == copy.params
              && migratedCopy.snapshots == copy.snapshots && migratedCopy.colorLabel == .purple,
              "U9 first post-upgrade write affects only the requested copy rating")
        let second = AppState()
        defer { second.suspendPreviewWork() }
        _ = second.openFolder(directory)
        try await wait("reopen migrated folder") { second.items.count == 2 && !second.folderLoading && second.source != nil }
        check(second.items.first(where: { $0.virtualCopyID == copy.id })?.rating == 4
              && second.items.first(where: { !$0.isVirtualCopy })?.rating == 5,
              "U10 fresh app state sees the saved copy and unchanged master")
        let galleryRoot = try subdir(root, "copy-gallery")
        let maps = try subdir(root, "copy-maps")
        let vc = try need(second.items.first(where: { $0.virtualCopyID == copy.id }), "copy lost")
        let gallery = try ProofingExporter.export(items: [vc], to: galleryRoot, options: ProofingOptions(title: "VC"),
                                                  mappingDirectory: maps)
        let vcCSV = root.appendingPathComponent("copy.csv")
        try ProofingExporter.buildClientCSV(galleryID: gallery.galleryID, selections: [
            ProofingClientSelection(id: "001", picked: true, rating: 0, note: "", filename: "")
        ]).write(to: vcCSV)
        let selection = await second.importProofingSelection(from: vcCSV, mappingDirectory: maps)
        second.filterClientSelection = true
        let firstMatch = try need(SidecarStore.read(for: photo), "copy selection missing")
        check(selection?.preservedLabelCount == 1 && selection?.matchedItemIDs == [vc.id]
              && second.visiblePhotos.map(\.id) == [vc.id] && firstMatch.colorLabel == .yellow
              && firstMatch.virtualCopies.first?.colorLabel == .purple,
              "U12 independent client filter identifies only the chosen virtual copy and preserves both colors")
        second.clearAllPhotoFilters()
        let didClear = second.setColorLabelExact(.none, for: vc.id)
        let toUndo = await second.importProofingSelection(from: vcCSV, mappingDirectory: maps)
        let applied = try need(SidecarStore.read(for: photo), "copy mark missing")
        let undoCount = second.undoLastClientMarks()
        let afterUndo = try need(SidecarStore.read(for: photo), "copy undo missing")
        check(didClear && toUndo?.markedCount == 1 && applied.virtualCopies.first?.colorLabel == .green
              && applied.colorLabel == .yellow && undoCount == 1 && afterUndo.virtualCopies.first?.colorLabel == ColorLabel.none
              && afterUndo.virtualCopies.first?.params == copyRecipe && afterUndo.virtualCopies.first?.rating == 4
              && afterUndo.params == record.params && afterUndo.colorLabel == .yellow,
              "U13 virtual copy mark and undo preserve the original and both edit recipes")

        let bad = directory.appendingPathComponent("unreadable.jpg")
        try bytes.write(to: bad)
        let broken = Data("{\"params\":".utf8)
        try broken.write(to: SidecarStore.url(for: bad))
        var rejected = false
        do { try SidecarStore.write(record, for: bad) } catch { rejected = true }
        let badBefore = try Data(contentsOf: SidecarStore.url(for: bad))
        check(rejected && badBefore == broken, "U11 corrupt legacy data is never replaced with defaults")
    }

    static func abruptChild(_ root: URL) async throws {
        let photos = try seed(root, count: 10)
        let s = state(try subdir(root, "records"))
        let out = try subdir(root, "out")
        let job = Task { @MainActor in
            await s.batchExport(items: photos, to: out, settings: settings(), rememberSettings: false)
        }
        try await wait("at least one commit") { s.batchProgress > 0 || s.lastBatchExportReport != nil }
        // Simulate abrupt termination without defers, report finalization or
        // a clean app shutdown. Only the isolated fixture process is stopped.
        if s.batchProgress > 0 && s.batchProgress < 1 && s.lastBatchExportReport == nil { _exit(77) }
        await job.value
        _exit(78)
    }

    static func crashAndResume(_ root: URL) async throws {
        let crash = try subdir(root, "unexpected-exit")
        let storage = try subdir(crash, "records")
        let out = try subdir(crash, "out")
        let photos = try seed(crash, count: 10)
        let originalBytes = try photos.map { try Data(contentsOf: $0.url) }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        proc.arguments = ["--abrupt", crash.path]
        try proc.run()
        try await wait("worker termination") { !proc.isRunning }
        proc.waitUntilExit()
        let entries = BatchExportJournal.entries(in: storage)
        check(proc.terminationStatus == 77 && entries.count == 1, "R1 abrupt worker exit leaves one recoverable task")
        let entry = try need(entries.first, "missing interruption record")
        let s = state(storage)
        await s.reviewBatchRecovery(entry.id)
        let report = try need(s.lastBatchExportReport, s.workflowError ?? "no crash recovery")
        let written = report.succeededItems
        let done = try written.map { try Data(contentsOf: $0.destinationURL) }
        let previous = try written.map { try need(BatchFileIdentity.capture($0.destinationURL),"missing output") }
        print("ABRUPT", written.count, "committed,", report.incompleteItems.count, "pending")
        check(s.showBatchExportReport && !written.isEmpty && !report.incompleteItems.isEmpty
              && report.totalCount == photos.count && written.count + report.incompleteItems.count == photos.count,
              "R2 fresh process reconciles committed bytes without automatically exporting")
        let late = try need(report.incompleteItems.first, "no pending items").destinationURL
        let revision = try need(report.recoveryRevision, "missing job revision")
        let pendingID = try need(report.incompleteItems.last?.id, "missing pending photo")
        let partial = ExportStaging(parent: out, revision: revision, id: pendingID, fileExtension: "tiff")
        if !fm.fileExists(atPath: partial.directory.path) { try partial.create() }
        try Data("incomplete".utf8).write(to: partial.file)
        let marker = Data("late file".utf8)
        try marker.write(to: late, options: .withoutOverwriting)
        await s.retryBatchExport(report: report, mode: .allIncomplete, rememberSettings: false)
        let resumed = try need(s.lastBatchExportReport, "no resumed batch")
        print("RESUMED", resumed.succeededItems.count, resumed.failedItems.map { $0.status.reasonText }, s.workflowError ?? "")
        let regular = try fm.contentsOfDirectory(at: out, includingPropertiesForKeys: nil)
        let exact = try written.enumerated().allSatisfy { i, item in
            try Data(contentsOf: item.destinationURL) == done[i] && BatchFileIdentity.capture(item.destinationURL) == previous[i]
        }
        let lateOK = try Data(contentsOf: late) == marker
        check(resumed.rootID == report.rootID && resumed.isFullySucceeded && exact && lateOK
              && resumed.succeededItems.count == 10 && Set(resumed.succeededItems.map(\.destinationURL)).count == 10
              && regular.count == 11 && !fm.fileExists(atPath: partial.directory.path),
              "R3 resume exports only missing items and reserves a new name for late collisions")
        check(BatchExportJournal.entries(in: storage).isEmpty
              && resumed.succeededItems.allSatisfy { item in
                  guard let source = CGImageSourceCreateWithURL(item.destinationURL as CFURL, nil),
                        let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return false }
                  return image.width == 720 && image.height == 480 && image.bitsPerComponent == 16
              }, "R4 all resumed TIFFs decode at full resolution and the completed record is cleared")
        let originalsOK = try photos.enumerated().allSatisfy { try Data(contentsOf: $1.url) == originalBytes[$0] }
        check(originalsOK, "R5 inputs byte-identical across abnormal exit and restart")
        let lateWindow = state(storage)
        await lateWindow.retryBatchExport(report: report, mode: .allIncomplete, rememberSettings: false)
        let files = try fm.contentsOfDirectory(atPath: out.path)
        check(lateWindow.workflowError != nil && files.count == regular.count, "R6 stale window cannot replay an already completed job")
    }

    static func interruptedFixture(_ storage: URL, _ out: URL, _ photos: [PhotoItem], writeFirst: Bool) throws -> BatchExportReport {
        let settings = settings()
        let destinations = AppState.resolveBatchExportDestinations(for: photos, in: out, format: settings.format)
        let frozen = AppState.freezeBatchItems(photos, destinations: destinations, currentPhotoID: nil,
                                              currentParams: EditParams(), approvedOriginalIDs: [], cancellation: WorkspaceCancellation())
        let revision = UUID()
        let report = BatchExportReport(recoveryRevision: revision, rootID: UUID(), labelPrefix: "Batch QA", directory: out,
                                       settings: settings, wasCancelled: true, outcomes: frozen.map { $0.outcome(.cancelled) },
                                       totalCount: frozen.count)
        let journal = try BatchExportJournal.begin(in: storage, report: report, replacing: nil)
        if writeFirst {
            let staged = out.appendingPathComponent(".fixture.tiff")
            try Engine.write(CIImage(contentsOf: photos[0].url)!, to: staged, settings: settings)
            _ = try journal.prepareToCommit(staged, item: frozen[0], revision: revision, cancel: { false })
            try ExportCommit.create(staged, at: destinations[0])
        }
        var refused = false
        do { _ = try BatchExportJournal.recover(in: storage, id: report.rootID) } catch { refused = true }
        if writeFirst {
            check(BatchExportJournal.entries(in: storage).allSatisfy { $0.id != report.rootID },
                  "R16 read-only recovery list hides an actively locked job")
        }
        withExtendedLifetime(journal) {}
        check(refused, writeFirst ? "R7 active job is exclusive across windows" : "R15 exclusive lock also protects jobs with no committed files")
        return report
    }

    static func checkRecoveryListContention(_ storage: URL, _ report: BatchExportReport) async throws {
        let plan = storage.appendingPathComponent(report.rootID.uuidString).appendingPathComponent("plan.json")
        let original = try Data(contentsOf: plan)
        let visible = BatchExportJournal.entries(in: storage).map(\.id)
        let rounds = 128
        // Multiple windows refresh their menus as the user opens a recovery report.
        // A list may skip a busy job, but must never make the real recovery fail.
        let scans = (0..<3).map { _ in
            Task.detached {
                for _ in 0..<rounds { _ = BatchExportJournal.entries(in: storage) }
            }
        }
        var reviewed = 0
        for _ in 0..<rounds {
            if let latest = try? BatchExportJournal.recover(in: storage, id: report.rootID),
               latest.recoveryRevision == report.recoveryRevision,
               latest.cancelledItems.count == report.totalCount {
                reviewed += 1
            }
        }
        for scan in scans { await scan.value }
        check(reviewed == rounds, "R17 concurrent menu scans cannot block explicit recovery (\(reviewed)/\(rounds))")
        let unchanged = try Data(contentsOf: plan) == original
        check(visible == [report.rootID] && BatchExportJournal.entries(in: storage).map(\.id) == visible && unchanged,
              "R18 interrupted job remains visible and its plan is unchanged after read-only scans")
    }

    static func changeAndRetry(_ root: URL) async throws {
        let dir = try subdir(root, "changes")
        let photos = try seed(dir, count: 4)
        let storage = try subdir(dir, "records")
        let out = try subdir(dir, "out")
        let report = try interruptedFixture(storage, out, photos, writeFirst: true)
        let conflict = report.outcomes[0].destinationURL
        var badOutput = try Data(contentsOf: conflict)
        badOutput[0] ^= 1
        try badOutput.write(to: conflict, options: .atomic)
        let s = state(storage)
        await s.reviewBatchRecovery(report.rootID)
        let reviewed = try need(s.lastBatchExportReport, s.workflowError ?? "missing review")
        check(reviewed.succeededItems.isEmpty && reviewed.failedItems.first?.id == photos[0].id,
              "R8 same-size output corruption never counts as completed")
        var changed = try Data(contentsOf: photos[1].url)
        changed.append(0)
        try changed.write(to: photos[1].url, options: .atomic)
        var newRecipe = EditParams()
        newRecipe.exposure = 1.5
        try SidecarStore.write(Sidecar(params: newRecipe), for: photos[2].url)
        await s.retryBatchExport(report: reviewed, mode: .allIncomplete, rememberSettings: false)
        let retry = try need(s.lastBatchExportReport, "missing changed photo result")
        let omitted = retry.failedItems.allSatisfy { !fm.fileExists(atPath: $0.destinationURL.path) }
        let kept = try Data(contentsOf: conflict) == badOutput
        check(Set(retry.failedItems.map(\.id)) == [photos[1].id, photos[2].id] && omitted && kept
              && retry.succeededItems.count == 2,
              "R9 changed original and changed recipe require review, other files export without overwrite")
        await s.retryBatchExport(report: retry, mode: .failedOnly, rememberSettings: false)
        let repeatResult = try need(s.lastBatchExportReport, "missing retry")
        check(Set(repeatResult.failedItems.map(\.id)) == [photos[1].id, photos[2].id],
              "R10 repeated retry cannot recapture an unapproved replacement")
        let stale = state(storage)
        await stale.retryBatchExport(report: reviewed, mode: .allIncomplete, rememberSettings: false)
        check(stale.workflowError != nil, "R11 outdated recovery revision cannot replace the latest report")
        let revision = try need(repeatResult.recoveryRevision, "missing revision")
        let before = try fm.contentsOfDirectory(atPath: out.path).sorted()
        try BatchExportJournal.discard(in: storage, id: report.rootID, revision: revision)
        let after = try fm.contentsOfDirectory(atPath: out.path).sorted()
        check(before == after && BatchExportJournal.entries(in: storage).isEmpty,
              "R12 forgetting a job only removes its private progress record")

        let off = try interruptedFixture(storage, out, photos, writeFirst: false)
        try await checkRecoveryListContention(storage, off)
        let moved = dir.appendingPathComponent("other")
        try fm.moveItem(at: out, to: moved)
        _ = try subdir(dir, "out")
        var refused = false
        do { _ = try BatchExportJournal.recover(in: storage, id: off.rootID) } catch { refused = true }
        check(refused, "R13 replacement destination directory cannot silently receive recovered files")
        try fm.removeItem(at: out)
        try fm.moveItem(at: moved, to: out)
        let corrupt = storage.appendingPathComponent(off.rootID.uuidString).appendingPathComponent("plan.json")
        try Data("{".utf8).write(to: corrupt, options: .atomic)
        let bad = state(storage)
        await bad.reviewBatchRecovery(off.rootID)
        let intact = try fm.contentsOfDirectory(atPath: out.path).sorted() == before
        check(bad.workflowError != nil && bad.lastBatchExportReport == nil && intact,
              "R14 corrupt journal fails closed with no output changes")
    }

    static func diskPressure(_ root: URL, mount: URL) async throws {
        var destinationFS = statfs()
        guard mount.path.contains("/Phos511Disk."), mount.lastPathComponent == "mount",
              statfs(mount.path, &destinationFS) == 0, let mounted = BatchFileIdentity.capture(mount), let home = BatchFileIdentity.capture(root),
              mounted.device != home.device,
              destinationFS.f_blocks * UInt64(destinationFS.f_bsize) <= 40 * 1024 * 1024,
              fm.fileExists(atPath: mount.appendingPathComponent(".disposable-phos-test").path) else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let photos = try seed(try subdir(root, "disk-test"), count: 5)
        let hashes = try photos.map { try Data(contentsOf: $0.url) }
        let out = try subdir(mount, UUID().uuidString)
        defer { try? fm.removeItem(at: out) }
        let storage = try subdir(root, "disk-records")
        let existing = out.appendingPathComponent("photo-0.tiff")
        let marker = Data("do not overwrite".utf8)
        try marker.write(to: existing)
        let filler = out.appendingPathComponent("ballast")
        guard statfs(mount.path, &destinationFS) == 0 else { throw CocoaError(.fileWriteUnknown) }
        let free = Int(destinationFS.f_bavail) * Int(destinationFS.f_bsize)
        guard free > 8 * 1024 * 1024 && free <= 40 * 1024 * 1024 else { throw CocoaError(.fileWriteOutOfSpace) }
        try Data(repeating: 0x51, count: free - 64 * 1024).write(to: filler)
        let limited = state(storage)
        await limited.batchExport(items: photos, to: out, settings: settings(), rememberSettings: false)
        let report = try need(limited.lastBatchExportReport, limited.workflowError ?? "missing disk error")
        try await wait("recovery menu item") { limited.pendingBatchExports.contains { $0.id == report.rootID } }
        let files = try fm.contentsOfDirectory(atPath: out.path)
        print("FULL", report.failedItems.map { $0.status.reasonText }, report.cancelledItems.count,
              "not started. Directory entries:", files)
        let preserved = try Data(contentsOf: existing) == marker
        check(report.succeededItems.isEmpty && report.failedItems.count == 1
              && report.failedItems.first?.status.reasonText == BatchExportJournal.spaceMessage
              && report.cancelledItems.count == 4 && preserved && Set(files) == Set(["ballast","photo-0.tiff"]),
              "F1 real full filesystem stops the queue without orphaned output or overwrite")
        try fm.removeItem(at: filler)
        let fresh = state(storage)
        await fresh.reviewBatchRecovery(report.rootID)
        let recovered = try need(fresh.lastBatchExportReport, fresh.workflowError ?? "missing recovery")
        await fresh.retryBatchExport(report: recovered, mode: .allIncomplete, rememberSettings: false)
        let after = try need(fresh.lastBatchExportReport, "missing final result")
        let sameSources = try photos.enumerated().allSatisfy { try Data(contentsOf: $1.url) == hashes[$0] }
        let sameMarker = try Data(contentsOf: existing) == marker
        let completed = try fm.contentsOfDirectory(atPath: out.path)
        print("FREED", after.succeededItems.count, after.failedItems.map { $0.status.reasonText }, completed)
        check(after.isFullySucceeded && sameSources && completed.count == photos.count + 1 && sameMarker
              && BatchExportJournal.entries(in: storage).isEmpty,
              "F2 freeing space and resuming from a fresh state succeeds with all originals intact")
    }

    static func exercise() async throws {
        if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--abrupt" {
            try await abruptChild(URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true))
            return
        }
        let tmp = try subdir(fm.temporaryDirectory, "phos-reliability-" + UUID().uuidString)
        defer { try? fm.removeItem(at: tmp) }
        try await checkUpgrade(tmp)
        try await crashAndResume(tmp)
        try await changeAndRetry(tmp)
        let disk = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))
        let wrapper = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError,
                              userInfo: [NSUnderlyingErrorKey: disk])
        check(BatchExportJournal.noSpace(wrapper, at: tmp) && BatchExportJournal.noSpace(CocoaError(.fileWriteOutOfSpace), at: tmp)
              && !BatchExportJournal.noSpace(CocoaError(.fileWriteNoPermission), at: tmp),
              "F3 nested POSIX and Cocoa space errors distinguished from access denial")
        if let path = ProcessInfo.processInfo.environment["PHOS_TEST_VOLUME"] {
            try await diskPressure(tmp, mount: URL(fileURLWithPath: path, isDirectory: true))
        } else {
            print("SKIP: mounted-volume checks require the disk-image option")
        }
    }

    static func main() async {
        do { try await exercise() }
        catch {
            print("FAIL: unexpected", error, error.localizedDescription)
            failed += 1
        }
        print("Reliability complete: \(passed) passed, \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}
