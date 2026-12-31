import AppKit
import CryptoKit
import ImageIO
import UniformTypeIdentifiers
import Darwin
@testable import InteractionKit

/// Real AppState, ImageIO, renderer, journal and sidecars. No customer data.
/// The release run also uses two separately supplied CC0 Sony files whose
/// bytes must match the published raw.pixls.us sample digests.
@main @MainActor
struct Phos521Test {
    static let fm = FileManager.default
    static let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    static let sentinel = Data("existing approved delivery".utf8)
    static var passed = 0
    static var failed = 0
    static let header = "gallery_id,id,picked,rating,note,filename\r\n"

    struct Failure: Error { let reason: String }
    static func need<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(reason: message) }
        return value
    }
    static func check(_ condition: Bool, _ message: String) {
        if condition { passed += 1 } else { failed += 1 }
        print(condition ? "PASS:" : "FAIL:", message)
        fflush(stdout)
    }
    static func dir(_ name: String) throws -> URL {
        let u = root.appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    static func names(_ dir: URL) throws -> [String] {
        try fm.contentsOfDirectory(atPath: dir.path).sorted()
    }
    static func wait(_ name: String, _ ready: () -> Bool) async throws {
        for _ in 0..<2000 {
            if ready() { return }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        throw Failure(reason: "Timed out waiting for " + name)
    }
    static func settings() -> ExportSettings {
        var settings = ExportSettings()
        settings.format = "jpg"
        settings.quality = 0.95
        settings.maxLongEdge = 1260
        settings.photoFrame.enabled = false
        settings.watermarkEnabled = false
        settings.preserveMetadata = true
        settings.stripGPS = false
        return settings
    }
    static func jpeg(_ target: URL, green: Bool = false) throws {
        let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
        let c = CGContext(data: nil, width: 480, height: 320, bitsPerComponent: 8, bytesPerRow: 1920,
                          space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(red: 0.1, green: green ? 0.8 : 0.2, blue: green ? 0.1 : 0.85, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: 480, height: 320))
        let out = CGImageDestinationCreateWithURL(target as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        let props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.95,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Phos", kCGImagePropertyTIFFModel: green ? "Fixture Y" : "Fixture X"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifLensModel: "Test", kCGImagePropertyExifFNumber: 2.0],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLatitude: green ? 0.75 : 0.25,
                                           kCGImagePropertyGPSLongitudeRef: "E", kCGImagePropertyGPSLongitude: green ? 0.75 : 0.25]
        ]
        CGImageDestinationAddImage(out, c.makeImage()!, props as CFDictionary)
        guard CGImageDestinationFinalize(out) else { throw Failure(reason: "JPEG fixture") }
    }
    struct Readback {
        let model: String
        let latitude: Double?
        let blue: Int
        let green: Int
        let width: Int
        let digest: Data
        init(_ url: URL) throws {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let im = CGImageSourceCreateImageAtIndex(src, 0, nil) else { throw Failure(reason: "Undecodable " + url.lastPathComponent) }
            let meta = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
            model = (meta?[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] as? String ?? ""
            latitude = (meta?[kCGImagePropertyGPSDictionary] as? [CFString: Any])?[kCGImagePropertyGPSLatitude] as? Double
            width = im.width
            let c = CGContext(data: nil, width: im.width, height: im.height, bitsPerComponent: 8, bytesPerRow: im.width * 4,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.draw(im, in: CGRect(x: 0, y: 0, width: im.width, height: im.height))
            let pixels = Data(bytes: c.data!, count: im.width * im.height * 4)
            let offset = (im.width * (im.height / 2) + im.width / 2) * 4
            blue = Int(pixels[offset + 2])
            green = Int(pixels[offset + 1])
            digest = Data(SHA256.hash(data: pixels))
        }
    }
    static func open(_ folder: URL, _ count: Int) async throws -> AppState {
        let state = AppState()
        state.batchRecoveryRoot = try dir("jobs/" + UUID().uuidString)
        state.exportSettings = settings()
        guard state.openFolder(folder) else { throw Failure(reason: "open " + folder.lastPathComponent) }
        try await wait("scan " + folder.lastPathComponent) {
            state.items.count == count && !state.folderLoading && state.source != nil && !state.jobRunning
        }
        return state
    }
    static func single(_ s: AppState, _ url: URL) async throws {
        s.workflowError = nil
        s.exportCurrent(to: url)
        try await wait("single export") { !s.jobRunning }
    }
    static func batch(_ s: AppState, _ out: URL, _ scope: BatchExportScope = .filtered) async {
        s.workflowError = nil
        await s.batchExport(to: out, scope: scope)
    }
    static func refused(_ s: AppState) -> Bool {
        !s.showExportReceipt && s.lastExportReceipt == nil && s.workflowError != nil && !s.jobFailures.isEmpty
    }
    struct Receipt {
        let directory: URL
        let csv: URL
        let gallery: String
    }
    static func receipt(_ s: AppState, items: [PhotoItem], expected: Int? = nil) async throws -> Receipt {
        let directory = try dir("proof/" + UUID().uuidString)
        let csv = directory.appendingPathComponent("client.csv")
        let gallery = try ProofingExporter.export(items: items, to: directory.appendingPathComponent("web"),
            options: ProofingOptions(title: "Phos", thumbLongEdge: 1000, showFilename: false, includeWatermark: false),
            mappingDirectory: directory)
        let lines = items.indices.map { gallery.galleryID + "," + String(format: "%03d", $0 + 1) + ",1,0,print,\r\n" }
        try Data((header + lines.joined()).utf8).write(to: csv)
        let report = await s.importProofingSelection(from: csv, mappingDirectory: directory)
        guard report?.matchedCount == (expected ?? items.count), report?.block == nil else { throw Failure(reason: "Receipt " + s.status) }
        s.filterClientSelection = true
        return Receipt(directory: directory, csv: csv, gallery: gallery.galleryID)
    }
    static func file(_ label: String) async throws -> (AppState, URL) {
        let input = try dir(label + "/in")
        let a = input.appendingPathComponent("A.jpg")
        try jpeg(a)
        return (try await open(input, 1), a)
    }
    static func greenBytes() throws -> Data {
        let green = root.appendingPathComponent("replacement.jpg")
        if !fm.fileExists(atPath: green.path) { try jpeg(green, green: true) }
        return try Data(contentsOf: green)
    }

    static func ordinary() async throws {
        let (s, a) = try await file("ordinary")
        defer { s.suspendPreviewWork() }
        let out = try dir("ordinary/out")
        let before = out.appendingPathComponent("control.jpg")
        try await single(s, before)
        let control = try Readback(before)
        check(control.blue > 180 && control.green < 100 && control.model == "Fixture X" && control.latitude == 0.25
            && s.lastExportReceipt?.files == [before], "S01 original pixels, camera and test GPS agree")
        let protected = out.appendingPathComponent("protected.jpg")
        try sentinel.write(to: protected)
        let original = try Data(contentsOf: a)
        try greenBytes().write(to: a, options: .atomic)
        let swapped = try Readback(a)
        check(swapped.model == "Fixture Y" && swapped.green > 160 && swapped.latitude == 0.75,
              "S01 verified replacement has different pixels and EXIF")
        var params = s.params
        params.exposure = 1.25
        s.params = params
        try await single(s, protected)
        check(try Data(contentsOf: protected) == sentinel && refused(s) && s.params == params,
              "S01 stop before overwrite, preserve unsaved edit, no previous success receipt")
        for mode in 0...3 {
            var e = settings()
            if mode == 1 { e.stripGPS = true }
            if mode == 2 { e.preserveMetadata = false }
            if mode == 3 { e.photoFrame.enabled = true }
            s.exportSettings = e
            try await single(s, out.appendingPathComponent("blocked-\(mode).jpg"))
            check(try names(out) == ["control.jpg", "protected.jpg"] && refused(s) && s.params == params,
                  "S01 changed source rejected with metadata option \(mode)")
        }
        s.params = EditParams()
        let replaced = try dir("ordinary/batch")
        await batch(s, replaced, .all)
        check(try names(replaced).isEmpty && s.lastBatchExportReport?.failedItems.count == 1 && !s.showExportReceipt,
              "S01 ordinary batch does not silently adopt current replacement")
        try fm.removeItem(at: a)
        try await single(s, protected)
        check(try Data(contentsOf: protected) == sentinel && refused(s) && s.status.contains("A.jpg"),
              "S05 missing original cannot be exported from cache")
        let missing = try dir("ordinary/missing")
        await batch(s, missing, .all)
        check(try names(missing).isEmpty && s.lastBatchExportReport?.succeededItems.isEmpty == true
              && s.lastBatchExportReport?.failedItems.count == 1 && !s.showExportReceipt, "S05 missing batch produces no files")
        try original.write(to: a, options: .atomic)
        guard s.openFolder(a.deletingLastPathComponent()) else { throw Failure(reason: "reopen original") }
        try await wait("reopen restored photo") { s.source != nil && !s.folderLoading }
        s.exportSettings = settings()
        let restored = out.appendingPathComponent("restored.jpg")
        try await single(s, restored)
        check(try Readback(restored).digest == control.digest && s.lastExportReceipt?.files == [restored],
              "S05 explicit reopen after restoration works")
    }

    static func clients() async throws {
        let input = try dir("clients/in")
        let urls = ["A.jpg", "B.jpg", "C.jpg"].map { input.appendingPathComponent($0) }
        for u in urls { try jpeg(u) }
        let s = try await open(input, 3)
        defer { s.suspendPreviewWork() }
        let b = try need(s.items.first { $0.url.lastPathComponent == "B.jpg" }, "B")
        let proof = try await receipt(s, items: [b])
        let binding = try need(s.clientDelivery?.proofs[b.id], "binding")
        check(try binding.sequence == "001" && binding.recordNumber == 2 && binding.galleryID == proof.gallery
              && binding.relativePath == "B.jpg" && binding.sourceSHA256 == Data(SHA256.hash(data: try Data(contentsOf: b.url))),
              "S02 retain original row, digest, gallery and relative location")
        let old = try Data(contentsOf: b.url)
        try greenBytes().write(to: b.url, options: .atomic)
        let dst = try dir("clients/out")
        await batch(s, dst)
        let failed = try need(s.lastBatchExportReport?.failedItems.first, "S02 failed row")
        check(try names(dst).isEmpty && !s.showExportReceipt && failed.clientProof == binding
              && failed.status.reasonText.contains("第 2 行") && failed.status.reasonText.contains("B.jpg"),
              "S02 stale client filter identifies the row and source with zero deliveries")
        guard s.openFolder(input) else { throw Failure(reason: "rescan") }
        try await wait("rescan") { !s.folderLoading && s.items.count == 3 && s.source != nil }
        check(s.clientSelectionIDs.isEmpty && s.clientDelivery?.pending == [binding.reference]
              && s.defaultBatchExportScope == .client, "S04 same-folder scan revalidates old receipt and removes replaced B")
        s.filterClientSelection = true
        await batch(s, dst)
        check(try names(dst).isEmpty && s.exportItems(for: .filtered).isEmpty && refused(s), "S04 toggling old filter cannot revive B")
        let pending = await s.importProofingSelection(from: proof.csv, mappingDirectory: proof.directory)
        check(pending?.matchedCount == 0 && pending?.needsConfirmationRows.count == 1
            && s.defaultBatchExportScope == .client && !s.filterClientSelection
            && s.exportItems(for: s.defaultBatchExportScope).isEmpty, "S12 all pending cannot default to all photos")
        await batch(s, dst, .client)
        check(try names(dst).isEmpty && refused(s), "S12 client scope blocked when no photo was verified")
        let all = try dir("clients/all")
        await batch(s, all, .all)
        check(try names(all) == ["A.jpg", "B.jpg", "C.jpg"] && s.lastExportReceipt?.files.count == 3
              && (try Readback(all.appendingPathComponent("B.jpg"))).green > 160,
              "S12 deliberate ordinary all exports the three current photos")
        try old.write(to: b.url, options: .atomic)
        let good = await s.importProofingSelection(from: proof.csv, mappingDirectory: proof.directory)
        check(good?.matchedItemIDs == [b.id] && s.clientDelivery?.block == nil, "S12 explicit valid reimport restores B only")
    }

    static func labels() async throws {
        let input = try dir("labels/in")
        let urls = ["A.jpg", "B.jpg", "C.jpg"].map { input.appendingPathComponent($0) }
        for (index, u) in urls.enumerated() {
            try jpeg(u)
            if index != 2 {
                var sidecar = Sidecar(params: EditParams())
                sidecar.colorLabel = index == 0 ? .red : .green
                try SidecarStore.write(sidecar, for: u)
            }
        }
        let s = try await open(input, 3)
        defer { s.suspendPreviewWork() }
        let ordered = s.items.sorted { $0.displayName < $1.displayName }
        _ = try await receipt(s, items: ordered)
        let before = try urls.map { try Data(contentsOf: SidecarStore.url(for: $0)) }
        check(s.clientSelectionIDs == Set(ordered.map(\.id)) && s.clientDelivery?.proofs.count == 3
              && s.items.sorted { $0.displayName < $1.displayName }.map(\.colorLabel) == [.red, .green, .green],
              "S06 a pre-existing red, a green and a new mark each retain a proof")
        let out = try dir("labels/out")
        for url in urls { try greenBytes().write(to: url, options: .atomic) }
        await batch(s, out)
        let report = try need(s.lastBatchExportReport, "labels report")
        let errors = report.failedItems.map { $0.status.reasonText }
        check(try names(out).isEmpty && report.failedItems.count == 3 && report.succeededItems.isEmpty
              && Set(report.failedItems.compactMap { $0.clientProof?.recordNumber }) == Set([2, 3, 4])
              && urls.allSatisfy { url in errors.contains { $0.contains(url.lastPathComponent) } },
              "S06 all changed rows blocked separately with photo names")
        check(try urls.map { try Data(contentsOf: SidecarStore.url(for: $0)) } == before && s.undoLastClientMarks() == 0,
              "S06 changed files retain every original sidecar and cannot inherit an undo")
    }

    static func copyIdentity() async throws {
        let input = try dir("copy/in")
        let u = input.appendingPathComponent("A.jpg")
        try jpeg(u)
        var copy = VirtualCopy(name: "Portrait")
        copy.params.exposure = -1.8
        let old = Sidecar(params: EditParams(), virtualCopies: [copy])
        try SidecarStore.write(old, for: u)
        let s = try await open(input, 2)
        defer { s.suspendPreviewWork() }
        let target = try need(s.items.first { $0.virtualCopyID == copy.id }, "selected copy")
        let receipt = try await receipt(s, items: [target])
        let approved = try dir("copy/approved")
        await batch(s, approved, .client)
        let original = try need(s.lastExportReceipt?.files.first, "copy export")
        let dark = try Readback(original)
        let index = try need(s.items.firstIndex { $0.id == target.id }, "index")
        guard s.select(index) else { throw Failure(reason: "select copy") }
        try await wait("selected copy") { s.current?.id == target.id && s.source != nil }
        s.params.exposure = 0.55
        check(s.saveCurrent(), "S11 normal retouch preserves the selected copy identity")
        let edited = try dir("copy/edited")
        await batch(s, edited, .client)
        let bright = try Readback(try need(s.lastExportReceipt?.files.first, "edited copy"))
        check(dark.digest != bright.digest && bright.blue > dark.blue && s.lastBatchExportReport?.succeededItems.first?.virtualCopyID == copy.id,
              "S11 changed recipe is delivered from the same approved source and copy")
        let missing = try dir("copy/missing")
        try SidecarStore.write(Sidecar(params: EditParams()), for: u)
        await batch(s, missing)
        check(try names(missing).isEmpty && s.lastBatchExportReport?.failedItems.first?.virtualCopyID == copy.id,
              "S07 deleted copy cannot fall back to master")
        let other = VirtualCopy(name: copy.name)
        try SidecarStore.write(Sidecar(params: EditParams(), virtualCopies: [other]), for: u)
        let out = try dir("copy/rebuilt")
        try await single(s, out.appendingPathComponent("wrong-copy.jpg"))
        check(try names(out).isEmpty && refused(s), "S07 single cannot export cached pixels of deleted copy")
        await batch(s, out, .client)
        check(try names(out).isEmpty && s.lastBatchExportReport?.failedItems.first?.id == target.id
              && s.lastBatchExportReport?.succeededItems.isEmpty == true && other.id != copy.id,
              "S07 recreated same-name copy does not inherit a receipt")
        guard s.openFolder(input) else { throw Failure(reason: "rescan copy") }
        try await wait("rescan copy") { !s.folderLoading && s.items.count == 2 && s.source != nil }
        let report = await s.importProofingSelection(from: receipt.csv, mappingDirectory: receipt.directory)
        check(report?.matchedCount == 0 && report?.needsConfirmationRows.count == 1 && s.clientSelectionIDs.isEmpty
            && s.items.contains { $0.virtualCopyID == other.id }, "S07 receipt stays pending across rescan and reimport")
    }

    static func shortcuts() async throws {
        let (s, u) = try await file("shortcuts")
        defer { s.suspendPreviewWork() }
        let photoID = try need(s.current?.id, "shortcut source")
        let out = try dir("shortcuts/out")
        ExportPaths.setDefaultDir(out)
        guard ExportPaths.defaultDir.standardizedFileURL.path == out.standardizedFileURL.path else {
            throw Failure(reason: "unsafe quick export directory")
        }
        try greenBytes().write(to: u, options: .atomic)
        s.exportCurrentWithLastSettings()
        try await wait("quick last settings") { !s.jobRunning }
        check(try names(out).isEmpty && refused(s), "S08 last settings refuses stale source")
        let preset = ExportPreset(name: "JPEG", settings: settings(), builtin: false)
        s.workflowError = nil
        s.startQuickExport(preset: preset, photoIDs: [photoID], to: out)
        await s.batchTask?.value
        check(try names(out).isEmpty && s.lastBatchExportReport?.failedItems.first?.id == photoID
              && !s.showExportReceipt && s.batchTask == nil, "S08 right-click preset refuses stale source")
        var mask = Mask()
        mask.kind = .foreground
        s.params.masks = [mask]
        s.exportSettings.format = "png"
        s.workflowError = nil
        s.exportCutout(to: out.appendingPathComponent("cut.png"), selection: .single(mask.id))
        try await wait("foreground cutout") { !s.jobRunning }
        check(try names(out).isEmpty && refused(s) && s.status.contains("A.jpg"),
              "S08 cutout checks the loaded version before generating a mask")
        s.exportSettings = settings()
        try await single(s, out.appendingPathComponent("single.jpg"))
        check(try names(out).isEmpty && refused(s), "S08 regular export refuses stale source")
        s.workflowError = nil
        s.exportCurrentIgnoringUnreadableSidecar(to: out.appendingPathComponent("original.jpg"))
        try await wait("unadjusted") { !s.jobRunning }
        check(try names(out).isEmpty && refused(s), "S08 sidecar override never overrides the source guard")
    }

    static func boundaries() async throws {
        let bytes = try greenBytes()
        for stage in [ExportSourceVerification.Stage.planned, .beforeMetadata, .staged, .commit] {
            for isBatch in [false, true] {
                let name = "boundaries/\(stage)-\(isBatch ? "batch" : "single")"
                let (s, a) = try await file(name)
                defer {
                    ExportSourceVerification.testHook = nil
                    s.suspendPreviewWork()
                }
                let item = try need(s.current, "boundary target")
                _ = try await receipt(s, items: [item])
                let proof = try need(s.clientDelivery?.proofs[item.id], "boundary proof")
                let out = try dir(name + "/out")
                let existing = out.appendingPathComponent("A.jpg")
                try sentinel.write(to: existing)
                var e = settings()
                e.photoFrame.enabled = true
                s.exportSettings = e
                ExportSourceVerification.testHook = { reached, url in
                    guard reached == stage, url.standardizedFileURL == item.url.standardizedFileURL else { return }
                    try? bytes.write(to: url, options: .atomic)
                }
                if isBatch { await batch(s, out) }
                else { try await single(s, existing) }
                ExportSourceVerification.testHook = nil
                check(try Data(contentsOf: a) == bytes && names(out) == ["A.jpg"] && Data(contentsOf: existing) == sentinel
                      && !s.showExportReceipt && s.lastExportReceipt == nil, "S09 \(name) swap occurred, target untouched, no staging debris or success")
                if !isBatch {
                    check(refused(s) && s.status.contains("A.jpg"), "S09 \(name) reports source mismatch")
                    continue
                }
                let report = try need(s.lastBatchExportReport, "stored batch")
                check(report.failedItems.count == 1 && report.failedItems.first?.clientProof == proof
                      && report.failedItems.first?.status.reasonText.contains("第 2 行") == true, "S09 \(name) original receipt retained on failure")
                let recovered = try BatchExportJournal.recover(in: s.batchRecoveryRoot, id: report.rootID)
                let next = AppState()
                defer { next.suspendPreviewWork() }
                next.batchRecoveryRoot = s.batchRecoveryRoot
                await next.retryBatchExport(report: recovered, mode: .allIncomplete, rememberSettings: false)
                let retry = try need(next.lastBatchExportReport, "retry report")
                check(try names(out) == ["A.jpg"] && Data(contentsOf: existing) == sentinel
                      && retry.failedItems.first?.clientProof == proof && retry.failedItems.first?.sourceStamp == proof.stamp
                      && retry.succeededItems.isEmpty && !next.showExportReceipt && retry.recoveryRevision != recovered.recoveryRevision,
                      "S09 \(name) fresh-session recovery never rebases the source")
            }
        }
    }

    static func unchangedStats() async throws {
        let input = try dir("stat/in")
        let a = input.appendingPathComponent("A.jpg")
        try jpeg(a)
        var original = try Data(contentsOf: a)
        var replacement = try greenBytes()
        let length = max(original.count, replacement.count)
        original.append(Data(repeating: 0, count: length - original.count))
        replacement.append(Data(repeating: 0, count: length - replacement.count))
        try original.write(to: a)
        func restoreTimes() throws {
            let t = timeval(tv_sec: 1_700_000_000, tv_usec: 0)
            guard utimes(a.path, [t, t]) == 0 else { throw Failure(reason: "restore mtime") }
        }
        try restoreTimes()
        let s = try await open(input, 1)
        defer { s.suspendPreviewWork() }
        let photo = try need(s.current, "stat source")
        let archive = try await receipt(s, items: [photo])
        let proof = try need(s.clientDelivery?.proofs[photo.id], "digest proof")
        let handle = try FileHandle(forWritingTo: a)
        try handle.write(contentsOf: replacement)
        try handle.close()
        try restoreTimes()
        let current = try need(PhotoSourceStamp.capture(a), "changed stat")
        check(try proof.stamp.identity == current.identity && proof.sourceSHA256 != Data(SHA256.hash(data: Data(contentsOf: a)))
              && Readback(a).green > 160, "S10 valid image changed in place with identical path, inode, size and mtime")
        let out = try dir("stat/out")
        try await single(s, out.appendingPathComponent("single.jpg"))
        check(try names(out).isEmpty && refused(s), "S10 in-place change refused by loaded source guard")
        await batch(s, out)
        check(try names(out).isEmpty && s.lastBatchExportReport?.failedItems.first?.clientProof == proof,
              "S10 in-place change refused by client batch")
        // Simulate a filesystem on which even the change timestamp collides.
        // The complete SHA-256 from the original gallery must still win.
        let collision = ClientExportProof(galleryID: proof.galleryID, sequence: proof.sequence, recordNumber: proof.recordNumber,
            itemID: photo.id, sourceURL: photo.url, virtualCopyID: nil, stamp: current,
            sourceSHA256: proof.sourceSHA256, relativePath: proof.relativePath)
        let verification = ExportSourceVerification(id: photo.id, url: photo.url, copy: nil, stamp: current, client: collision)
        try verification.validate()
        var cache = ProofingDigestCache()
        do {
            try verification.verifyContent(using: &cache, cancelled: nil)
            check(false, "S10 matching stat cannot substitute for content")
        } catch is ExportSourceError {
            check(true, "S10 independent SHA-256 comparison rejects a simulated full-stat collision")
        }
        let roundTrip = try JSONDecoder().decode(BatchExportReport.self,
            from: JSONEncoder().encode(try need(s.lastBatchExportReport, "persisted proof")))
        check(roundTrip.failedItems.first?.clientProof == proof, "S10 journal encoding retains the original digest")
        let alternate = a.deletingLastPathComponent().appendingPathComponent("renamed.jpg")
        let rename = BatchRenamePreviewRow(id: photo.id, sourceURL: photo.url, destinationURL: alternate,
                                          originalName: "A.jpg", newName: "renamed.jpg", conflictReason: nil)
        check(!s.applyBatchRename(rows: [rename]) && !fm.fileExists(atPath: alternate.path),
              "S10 same-size in-place replacement cannot be adopted via a rename")
        // A failed export must not permanently lock a restored photo. Do not
        // adopt a new stamp over a live edit, even for a digest match.
        let beforeSidecar = try Data(contentsOf: SidecarStore.existingURL(for: a))
        let restored = try FileHandle(forWritingTo: a)
        try restored.write(contentsOf: original)
        try restored.close()
        try restoreTimes()
        let saved = s.params
        s.params.exposure = 0.85
        let pending = await s.importProofingSelection(from: archive.csv, mappingDirectory: archive.directory)
        check(try pending?.matchedCount == 0 && pending?.needsConfirmationRows.count == 1
              && s.params.exposure == 0.85 && s.clientSelectionIDs.isEmpty
              && Data(contentsOf: SidecarStore.existingURL(for: a)) == beforeSidecar,
              "S10 reimport cannot transfer a pending edit or rewrite its sidecar")
        s.params = saved
        let ok = await s.importProofingSelection(from: archive.csv, mappingDirectory: archive.directory)
        check(ok?.matchedCount == 1 && ok?.alreadyMarkedCount == 1
              && s.clientDelivery?.proofs[photo.id]?.stamp == PhotoSourceStamp.capture(a),
              "S10 digest-verified original restores the selection on a clean edit")
        try await wait("reload verified original") { s.source != nil }
        let target = out.appendingPathComponent("verified.jpg")
        try await single(s, target)
        check(try s.lastExportReceipt?.files == [target] && Readback(target).blue > 160
              && Data(contentsOf: SidecarStore.existingURL(for: a)) == beforeSidecar,
              "S10 fresh decode of restored bytes exports blue pixels with no new label write")
        s.endClientDelivery()
        guard s.applyBatchRename(rows: [rename]) else { throw Failure(reason: "rename restored stat") }
        try await wait("rename restored stat") { s.source != nil }
        let stampB = try need(PhotoSourceStamp.capture(alternate), "renamed stat")
        let changed = try FileHandle(forWritingTo: alternate)
        try changed.write(contentsOf: replacement)
        try changed.close()
        let time = timeval(tv_sec: 1_700_000_000, tv_usec: 0)
        guard utimes(alternate.path, [time, time]) == 0 else { throw Failure(reason: "mtime after rename") }
        check(try stampB.identity == PhotoSourceStamp.capture(alternate)?.identity
              && !s.undoLastBatchRename() && !fm.fileExists(atPath: a.path)
              && Readback(alternate).green > 160
              && Data(contentsOf: SidecarStore.existingURL(for: alternate)) == beforeSidecar,
              "S10 a second same-stat change after rename cannot be adopted by undo")
    }

    static func controlledRename() async throws {
        let (s, _) = try await file("rename")
        defer { s.suspendPreviewWork() }
        let photo = try need(s.current, "rename source")
        let a = photo.url
        let b = a.deletingLastPathComponent().appendingPathComponent("B.jpg")
        let out = try dir("rename/out")
        let row = BatchRenamePreviewRow(id: photo.id, sourceURL: a, destinationURL: b,
                                       originalName: "A.jpg", newName: "B.jpg", conflictReason: nil)
        let bytes = try Data(contentsOf: a)
        check(try s.applyBatchRename(rows: [row]) && s.current?.url == b && Data(contentsOf: b) == bytes,
              "S11 controlled rename preserves the open original")
        // A commit immediately after rename can precede the new decode.
        var edit = s.params
        edit.exposure = 0.65
        s.commit(edit)
        check(s.saveCurrent() && SidecarStore.load(for: b)?.params.exposure == 0.65,
              "S11 edit after rename reaches the new sidecar before undo")
        try await wait("controlled rename reload") { s.source != nil }
        let dst = out.appendingPathComponent("new.jpg")
        try await single(s, dst)
        check(try s.lastExportReceipt?.files == [dst] && Readback(dst).model == "Fixture X",
              "S11 renamed photo exports from the new path")
        check(try s.undoLastBatchRename() && s.current?.url == a && Data(contentsOf: a) == bytes
              && SidecarStore.load(for: a)?.params.exposure == 0.65 && SidecarStore.load(for: b) == nil,
              "S11 rename undo restores the original and moves its edits back")
        try await wait("rename undo reload") { s.source != nil }
        let undone = out.appendingPathComponent("undone.jpg")
        try await single(s, undone)
        check(try s.lastExportReceipt?.files == [undone] && Readback(undone).digest == Readback(dst).digest,
              "S11 undo reload produces the same pixels under the original name")
        let r = try await receipt(s, items: [try need(s.current, "renamed item")])
        let proof = try need(s.clientDelivery?.proofs[photo.id], "pre-rename binding")
        check(s.applyBatchRename(rows: [row]), "S11 a client match does not forbid a deliberate rename")
        try await wait("renamed client decode") { s.source != nil }
        let client = try dir("rename/client")
        await batch(s, client, .client)
        check(try names(client).isEmpty && s.lastBatchExportReport?.failedItems.first?.clientProof == proof,
              "S04 moving a selected photo cannot silently rewrite the original receipt path")
        let failedReport = try need(s.lastBatchExportReport, "renamed failure report")
        check(failedReport.failedItems.first?.sourceURL == a
              && failedReport.failedItems.first?.status.reasonText.contains(proof.reference) == true
              && !s.showExportReceipt && s.lastExportReceipt == nil,
              "S04 renamed failure reports the receipt row and keeps the approved source URL")
        await s.retryBatchExport(report: failedReport, mode: .failedOnly)
        check(try names(client).isEmpty && s.lastBatchExportReport?.failedItems.first?.clientProof == proof,
              "S09 renaming a selected file never redirects a retry to its new location")
        guard s.undoLastBatchRename() else { throw Failure(reason: "undo matched photo rename") }
        try await wait("client undo reload") { s.source != nil }
        let fresh = await s.importProofingSelection(from: r.csv, mappingDirectory: r.directory)
        await batch(s, client, .client)
        check(try fresh?.matchedCount == 1 && names(client) == ["A.jpg"] && s.lastExportReceipt?.files.count == 1,
              "S11 undo followed by a verified receipt restores client delivery")
        try greenBytes().write(to: a, options: .atomic)
        check(try !s.applyBatchRename(rows: [row]) && !fm.fileExists(atPath: b.path) && Readback(a).green > 160,
              "S01 an external replacement cannot be adopted through batch rename")
    }

    static func external() async throws {
        let (s, u) = try await file("external")
        defer { s.suspendPreviewWork() }
        let before = try Data(contentsOf: u)
        let path = await s.performEditInExternalEditor(anchorPhotoID: s.current?.id, launchApp: false)
        let tif = try need(path, "round trip TIFF")
        try await wait("ready TIFF") { !s.previewing && s.source != nil && s.current?.url == tif }
        let out = try dir("external/out")
        for (i, w) in [412, 384].enumerated() {
            var settings = ExportSettings()
            settings.format = "tiff"
            settings.tiffBitDepth = 16
            let scratch = root.appendingPathComponent("tiff-\(w).tif")
            let color = i == 0 ? CIColor(red: 0, green: 0, blue: 1) : CIColor(red: 0, green: 1, blue: 0)
            let pixels = CIImage(color: color).cropped(to: CGRect(x: 0, y: 0, width: w, height: 240))
            try Engine.write(pixels, to: scratch, settings: settings)
            try Data(contentsOf: scratch).write(to: tif, options: .atomic)
            check(s.refreshTrackedExternalEdits() == [tif.standardizedFileURL], "S11 accepted tracked TIFF save \(i + 1)")
            try await wait("fresh pixels") { !s.previewing && s.source != nil && Int(s.sourceSize.width) == w }
            let dst = out.appendingPathComponent("\(w).jpg")
            try await single(s, dst)
            let edited = try Readback(dst)
            check(edited.width == w && (i == 0 ? edited.blue > 180 : edited.green > 180)
                  && s.lastExportReceipt?.files == [dst], "S11 TIFF save \(i + 1) exports newest dimensions and pixels")
        }
        let target = try need(s.current, "external row")
        let final = try dir("external/final")
        await s.batchExport(items: [target], to: final, settings: settings(), rememberSettings: false)
        let last = try Readback(try need(s.lastExportReceipt?.files.first, "TIFF batch export"))
        check(try Data(contentsOf: u) == before && last.green > 180 && last.width == 384 && s.items.count == 2,
              "S11 external batch uses latest TIFF, source untouched")
    }

    static func invalidReceipts() async throws {
        let (s, u) = try await file("invalid")
        defer { s.suspendPreviewWork() }
        let photo = try need(s.current, "client")
        let r = try await receipt(s, items: [photo])
        let valid = try Data(contentsOf: r.csv)
        let original = try Data(contentsOf: SidecarStore.url(for: u))
        let protected = try dir("invalid/out")
        let cases: [(String, String?)] = [
            ("missing-id", header + ",001,1,0,print,\r\n"),
            ("mixed", header + r.gallery + ",001,1,0,print,\r\nabcdefff11223344,002,0,0,,\r\n"),
            ("header-only", header),
            ("unknown-map", header + "abcdefabcdef1234,001,1,0,print,\r\n"),
            ("missing-file", nil)
        ]
        for (label, text) in cases {
            if let text { try Data(text.utf8).write(to: r.csv) }
            else { try fm.removeItem(at: r.csv) }
            s.filterClientSelection = true
            let report = await s.importProofingSelection(from: r.csv, mappingDirectory: r.directory)
            check(try (report?.block != nil || (text == nil && report == nil)) && s.status.contains("旧轮次")
                  && s.clientSelectionIDs == [photo.id] && s.clientDelivery?.rejected == true
                  && Data(contentsOf: SidecarStore.url(for: u)) == original && s.canUndoClientMarks,
                  "S14 \(label) rejects latest receipt, flags previous round without changing labels")
            await batch(s, protected)
            check(try names(protected).isEmpty && refused(s) && s.status.contains("旧轮次")
                  && s.defaultBatchExportScope == .client && s.exportItems(for: .client).isEmpty,
                  "S14 \(label) old selection cannot be submitted")
            try await single(s, protected.appendingPathComponent("old.jpg"))
            check(try names(protected).isEmpty && refused(s), "S14 \(label) no single bypass")
            try valid.write(to: r.csv)
            let retry = await s.importProofingSelection(from: r.csv, mappingDirectory: r.directory)
            check(retry?.matchedItemIDs == [photo.id] && s.clientDelivery?.block == nil
                  && s.exportItems(for: .filtered).count == 1, "S14 \(label) valid reimport restores exact scope")
        }
        let empty = header + r.gallery + ",001,0,0,,\r\n"
        try Data(empty.utf8).write(to: r.csv)
        let zero = await s.importProofingSelection(from: r.csv, mappingDirectory: r.directory)
        check(try zero?.block == nil && zero?.matchedCount == 0 && s.clientSelectionIDs.isEmpty && !s.filterClientSelection
              && s.defaultBatchExportScope == .client && Data(contentsOf: SidecarStore.url(for: u)) == original,
              "S14 explicit zero-choice receipt is valid, separate from malformed input")
        s.endClientDelivery()
        check(s.defaultBatchExportScope == .all && s.clientDelivery == nil && s.canUndoClientMarks,
              "S14 explicit regular mode leaves undo history intact")
    }

    static func raw(_ samples: URL) async throws {
        let input = try dir("raw/in")
        let u = input.appendingPathComponent("Subject.ARW")
        func sample(_ name: String, _ digest: String) throws -> Data {
            let data = try Data(contentsOf: samples.appendingPathComponent(name))
            let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard actual == digest else { throw Failure(reason: "Wrong RAW fixture " + name) }
            return data
        }
        let first = try sample("2414.ARW", "250784580ea527442c09004417bb0eead484f2bf3ee8f9121a776ac65bb50d0f")
        let next = try sample("6735.ARW", "501666fd94cbc28176e9c03a40c1d8121319df6542bfcbef0ffcfebeb04a32bf")
        try first.write(to: u)
        let s = try await open(input, 1)
        defer { s.suspendPreviewWork() }
        func preview(_ state: AppState) async throws -> Data {
            try await wait("Sony preview") {
                !state.previewing && state.previewFrame?.key.photoID == state.current?.id && state.previewFrame != nil
            }
            let cg = try need(state.previewFrame?.image, "preview pixel buffer")
            let bytes = try need(cg.dataProvider?.data, "preview data")
            return Data(SHA256.hash(data: bytes as Data))
        }
        let before = try await preview(s)
        _ = try await receipt(s, items: s.items)
        let control = try dir("raw/control")
        let singleURL = control.appendingPathComponent("single.jpg")
        try await single(s, singleURL)
        let one = try Readback(singleURL)
        await batch(s, control)
        let two = try Readback(try need(s.lastExportReceipt?.files.first, "Sony batch"))
        check(one.model == "ILCE-7M3" && two.model == one.model && one.digest == two.digest,
              "S03 Sony 2414 control full decoded single and batch pixels and model agree")
        try next.write(to: u, options: .atomic)
        let cached = try await preview(s)
        check(cached == before && !cached.isEmpty, "S03 captured unchanged open preview while on-disk file became 6735")
        let out = try dir("raw/out")
        try await single(s, out.appendingPathComponent("stale.jpg"))
        check(try names(out).isEmpty && refused(s) && s.status.contains("Subject.ARW"), "S03 no cached Sony pixels with new camera EXIF")
        await batch(s, out)
        check(try names(out).isEmpty && s.lastBatchExportReport?.failedItems.count == 1 && !s.showExportReceipt,
              "S03 no silent delivery of replacement RAW")
        let fresh = try await open(input, 1)
        defer { fresh.suspendPreviewWork() }
        let freshPreview = try await preview(fresh)
        let newURL = out.appendingPathComponent("new-session.jpg")
        try await single(fresh, newURL)
        let newer = try Readback(newURL)
        check(freshPreview != before && newer.model == "ILCE-6700" && newer.digest != one.digest,
              "S03 new session preview and decoded 6735 output are genuinely different")
    }

    static func interrupted() async throws {
        let input = try dir("recovery/in")
        let a = input.appendingPathComponent("A.jpg")
        let b = input.appendingPathComponent("B.jpg")
        try jpeg(a)
        try jpeg(b)
        let s = try await open(input, 2)
        defer { s.suspendPreviewWork() }
        _ = try await receipt(s, items: s.items)
        let out = try dir("recovery/out")
        let destinations = AppState.resolveBatchExportDestinations(for: s.items, in: out, format: "jpg")
        let frozen = AppState.freezeBatchItems(s.items, destinations: destinations, currentPhotoID: nil,
            currentParams: EditParams(), approvedOriginalIDs: [], cancellation: WorkspaceCancellation(),
            proofs: try need(s.clientDelivery?.proofs, "recovery proofs"))
        let report = BatchExportReport(recoveryRevision: UUID(), rootID: UUID(), labelPrefix: "Recovery", directory: out,
            settings: settings(), wasCancelled: true, outcomes: frozen.map { $0.outcome(.cancelled) }, totalCount: 2)
        _ = try BatchExportJournal.begin(in: s.batchRecoveryRoot, report: report, replacing: nil)
        try greenBytes().write(to: b, options: .atomic)
        let recovered = try BatchExportJournal.recover(in: s.batchRecoveryRoot, id: report.rootID)
        let next = AppState()
        defer { next.suspendPreviewWork() }
        next.batchRecoveryRoot = s.batchRecoveryRoot
        await next.retryBatchExport(report: recovered, mode: .remainingOnly)
        let final = try need(next.lastBatchExportReport, "recovered report")
        check(try names(out) == ["A.jpg"] && final.succeededItems.count == 1 && final.failedItems.count == 1
              && final.failedItems.first?.sourceURL.lastPathComponent == "B.jpg"
              && final.failedItems.first?.clientProof != nil && next.lastExportReceipt?.files.count == 1,
              "S09 interrupted plan resumes only verified items and reports the changed source")
        let bytes = try Data(contentsOf: out.appendingPathComponent("A.jpg"))
        await next.retryBatchExport(report: final, mode: .failedOnly)
        check(try names(out) == ["A.jpg"] && Data(contentsOf: out.appendingPathComponent("A.jpg")) == bytes
              && next.lastBatchExportReport?.failedItems.count == 1,
              "S09 second retry preserves prior success and continues to reject replacement")
    }

    static func recoveryScope() async throws {
        let input = try dir("scope/in")
        let a = input.appendingPathComponent("A.jpg")
        let b = input.appendingPathComponent("B.jpg")
        try jpeg(a)
        try jpeg(b)
        let s = try await open(input, 2)
        defer { s.suspendPreviewWork() }
        let rows = s.items.sorted { $0.displayName < $1.displayName }
        let r = try await receipt(s, items: rows)
        let valid = try Data(contentsOf: r.csv)
        let out = try dir("scope/out")
        let frozen = AppState.freezeBatchItems(rows, destinations: [out.appendingPathComponent("A.jpg"), out.appendingPathComponent("B.jpg")],
            currentPhotoID: nil, currentParams: EditParams(), approvedOriginalIDs: [], cancellation: WorkspaceCancellation(),
            proofs: try need(s.clientDelivery?.proofs, "proofs"))
        let report = BatchExportReport(recoveryRevision: UUID(), rootID: UUID(), labelPrefix: "Client", directory: out,
            settings: settings(), wasCancelled: true, outcomes: frozen.map { $0.outcome(.cancelled) }, totalCount: 2)
        _ = try BatchExportJournal.begin(in: s.batchRecoveryRoot, report: report, replacing: nil)
        let path = s.batchRecoveryRoot.appendingPathComponent(report.rootID.uuidString).appendingPathComponent("plan.json")
        let bytes = try Data(contentsOf: path)
        var json = try need(try JSONSerialization.jsonObject(with: bytes) as? [String: Any], "plan")
        var stored = try need(json["report"] as? [String: Any], "report")
        var outcomes = try need(stored["outcomes"] as? [[String: Any]], "outcomes")
        outcomes[0].removeValue(forKey: "clientProof")
        stored["outcomes"] = outcomes
        json["report"] = stored
        try JSONSerialization.data(withJSONObject: json).write(to: path, options: .atomic)
        do {
            _ = try BatchExportJournal.recover(in: s.batchRecoveryRoot, id: report.rootID)
            check(false, "S09 missing proof must fail closed")
        } catch BatchExportJournal.Failure.corrupt {
            check(try names(out).isEmpty, "S09 missing client proof is not downgraded to ordinary recovery")
        }
        try bytes.write(to: path, options: .atomic)
        try Data(header.utf8).write(to: r.csv)
        _ = await s.importProofingSelection(from: r.csv, mappingDirectory: r.directory)
        await s.retryBatchExport(report: report, mode: .allIncomplete)
        check(try names(out).isEmpty && refused(s) && s.status.contains("旧轮次"),
              "S14 rejected receipt cannot resume a prior job as current")
        let onlyA = header + r.gallery + ",001,1,0,print,\r\n" + r.gallery + ",002,0,0,,\r\n"
        try Data(onlyA.utf8).write(to: r.csv)
        _ = await s.importProofingSelection(from: r.csv, mappingDirectory: r.directory)
        await s.retryBatchExport(report: report, mode: .remainingOnly)
        check(try names(out).isEmpty && refused(s) && s.status.contains("当前回执不同"),
              "S14 new receipt deselecting B blocks older plan even in same gallery")
        try valid.write(to: r.csv)
        _ = await s.importProofingSelection(from: r.csv, mappingDirectory: r.directory)
        await s.retryBatchExport(report: report, mode: .remainingOnly)
        check(try names(out) == ["A.jpg", "B.jpg"] && s.lastBatchExportReport?.isFullySucceeded == true,
              "S09 valid matching receipt can resume the original job")
    }

    static func partial() async throws {
        let input = try dir("partial/in")
        let a = input.appendingPathComponent("A.jpg")
        let b = input.appendingPathComponent("B.jpg")
        try jpeg(a)
        try jpeg(b)
        let s = try await open(input, 2)
        defer { s.suspendPreviewWork() }
        let rows = s.items.sorted { $0.displayName < $1.displayName }
        let r = try await receipt(s, items: rows)
        try greenBytes().write(to: b, options: .atomic)
        await s.reviewClientDelivery()
        check(s.clientSelectionIDs == [rows[0].id] && s.clientDelivery?.pending.count == 1 &&
              s.clientDelivery?.summary == "已核对 1 张，需确认 1 张，已跳过 0 张" &&
              s.exportItems(for: .filtered).map(\.id) == [rows[0].id], "S04 preflight excludes only changed client rows")
        let mixed = header + r.gallery + ",001,1,0,\"first line\nsecond line\",\r\n" +
            r.gallery + ",002,1,0,,\r\n" + r.gallery + ",999,1,0,,\r\n"
        try Data(mixed.utf8).write(to: r.csv)
        let review = await s.importProofingSelection(from: r.csv, mappingDirectory: r.directory)
        let out = try dir("partial/out")
        await batch(s, out, .client)
        check(try review?.matchedCount == 1 && review?.needsConfirmationRows.count == 1 && review?.unmatchedRows.count == 1 &&
              s.clientDelivery?.summary == "已核对 1 张，需确认 1 张，已跳过 1 张" &&
              names(out) == ["A.jpg"], "S02 partial verification counts agree with actual customer delivery")
        AppLanguage.shared.select("en")
        check(s.clientDelivery?.summary == "Verified 1, review 1, skipped 1",
              "S02 verification counts are localized in English")
        AppLanguage.shared.select("zh-Hans")
    }

    static func compositeDeliverables() async throws {
        let (s, a) = try await file("composite")
        defer { s.suspendPreviewWork() }
        let item = try need(s.current, "composite source")
        _ = try await receipt(s, items: [item])
        let out = try dir("composite/out")
        let preview = out.appendingPathComponent("preview.jpg")
        let pdf = out.appendingPathComponent("contact.pdf")
        let proof = try need(s.clientDelivery?.proofs[item.id], "composite proof")
        let checks = [ExportSourceVerification(id: item.id, url: item.url, copy: nil, stamp: proof.stamp, client: proof)]
        _ = try ContactSheetRenderer.renderPDF(items: [item], to: pdf, options: ContactSheetOptions(), sourceChecks: checks)
        _ = try ContactSheetRenderer.renderFirstPagePreviewJPEG(items: [item], to: preview, options: ContactSheetOptions(), sourceChecks: checks)
        let existing = try Data(contentsOf: pdf)
        let previous = try Data(contentsOf: preview)
        check(try existing.starts(with: Data("%PDF".utf8)) && Readback(preview).width > 200,
              "S08 verified contact PDF and preview JPEG can be produced")
        let next = try greenBytes()
        do {
            _ = try ContactSheetRenderer.renderPDF(items: [item], to: pdf, options: ContactSheetOptions(),
                sourceChecks: checks, onProgress: { _ in try? next.write(to: a, options: .atomic) })
            check(false, "S08 PDF commit should have failed")
        } catch is ExportSourceError {
            check(try Data(contentsOf: a) == next && Data(contentsOf: pdf) == existing,
                  "S08 PDF source changed during rendering, existing document preserved")
        }
        for jpeg in [true, false] {
            s.workflowError = nil
            s.startContactSheetExport(to: jpeg ? preview : pdf, options: ContactSheetOptions(), jpegPreviewOnly: jpeg)
            await s.batchTask?.value
            check(try Data(contentsOf: preview) == previous && Data(contentsOf: pdf) == existing
                  && s.workflowError?.contains("第 2 行") == true && !s.jobRunning,
                  "S08 client \(jpeg ? "preview" : "PDF") refuses changed source")
        }
        s.workflowError = nil
        s.startProofingExport(to: out, options: ProofingOptions(title: "Proof", includeWatermark: false))
        await s.batchTask?.value
        check(try names(out) == ["contact.pdf", "preview.jpg"] && s.workflowError?.contains("第 2 行") == true && !s.jobRunning,
              "S08 rejected client row leaves no partial web gallery")
    }

    static func run() async throws {
        let home = fm.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
        guard home.lastPathComponent == "home", home.deletingLastPathComponent().lastPathComponent.hasPrefix("Phos521Test."),
              home.deletingLastPathComponent() == root.resolvingSymlinksInPath().deletingLastPathComponent(),
              try names(root).isEmpty else { throw Failure(reason: "isolated 5.2.1 profile required") }
        _ = NSApplication.shared
        UserDefaults.standard.set("zh-Hans", forKey: AppLanguage.defaultsKey)
        try await ordinary()
        try await clients()
        try await labels()
        try await copyIdentity()
        try await shortcuts()
        try await compositeDeliverables()
        try await boundaries()
        try await interrupted()
        try await recoveryScope()
        try await partial()
        try await unchangedStats()
        try await controlledRename()
        try await external()
        try await invalidReceipts()
        if CommandLine.arguments.count > 2 {
            try await raw(URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true))
        } else {
            print("SKIP: S03 supply the CC0 samples directory for a release run")
        }
    }

    static func main() async {
        do { try await run() }
        catch { failed += 1; print("ERROR:", error) }
        print("Phos 5.2.1 complete: \(passed) passed, \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}
