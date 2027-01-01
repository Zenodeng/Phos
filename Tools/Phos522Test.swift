import AppKit
import CoreImage
import CryptoKit
import ImageIO
import UniformTypeIdentifiers
import WebKit
@testable import InteractionKit

/// Production AppState, on-disk receipts, real WebKit and actual image encoders.
/// "write" and "read" must run in different processes against one temporary home.
@main @MainActor
struct Phos522Test {
    // The runner supplies pwd -P, the same spelling as the folder scanner.
    static let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    static let fm = FileManager.default
    static let note = "领口, \"压暗\"\n第二行，留白"
    static var passed = 0
    static let header = "gallery_id,id,picked,stars,note,filename,round_id,rule,kind\r\n"

    struct Failure: Error { let reason: String }
    static func check(_ ok: Bool, _ description: String) throws {
        guard ok else { throw Failure(reason: description) }
        passed += 1
        print("PASS:", description)
        fflush(stdout)
    }
    nonisolated static func need<T>(_ value: T?, _ description: String) throws -> T {
        guard let value else { throw Failure(reason: description) }
        return value
    }
    static func dir(_ path: String) throws -> URL {
        let url = root.appendingPathComponent(path, isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    static func wait(_ what: String, _ ready: () -> Bool) async throws {
        for _ in 0..<2400 {
            if ready() { return }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        throw Failure(reason: "timeout " + what)
    }
    static func open(_ folder: URL, _ count: Int) async throws -> AppState {
        let s = AppState()
        s.batchRecoveryRoot = try dir("jobs/" + UUID().uuidString)
        guard s.openFolder(folder) else { throw Failure(reason: "Open " + folder.lastPathComponent) }
        try await wait("scan " + folder.lastPathComponent) {
            !s.folderLoading && !s.jobRunning && s.items.count == count && s.source != nil
        }
        return s
    }
    static func jpeg(_ file: URL, w: Int = 480, h: Int = 320, green: Bool = false, meta: Bool = true) throws {
        let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: rgb,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(red: 0.14, green: green ? 0.86 : 0.27, blue: green ? 0.17 : 0.73, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        c.setFillColor(red: 0.9, green: 0.8, blue: 0.51, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: w / 5, height: h / 4))
        let dest = CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        var props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.94]
        if meta {
            props[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFMake: "Phos", kCGImagePropertyTIFFModel: "C522"]
            props[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifLensModel: "Test Lens", kCGImagePropertyExifFNumber: 1.8]
            props[kCGImagePropertyGPSDictionary] = [kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLatitude: 0.25,
                                                     kCGImagePropertyGPSLongitudeRef: "E", kCGImagePropertyGPSLongitude: 0.75]
        }
        CGImageDestinationAddImage(dest, c.makeImage()!, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw Failure(reason: "fixture") }
    }

    struct Image {
        let width: Int
        let height: Int
        let hasGPS: Bool
        let depth: Int
        let blue: Int

        init(_ file: URL) throws {
            let src = try need(CGImageSourceCreateWithURL(file as CFURL, nil), "Open " + file.lastPathComponent)
            let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
            hasGPS = props?[kCGImagePropertyGPSDictionary] != nil
            let img = try need(CGImageSourceCreateImageAtIndex(src, 0, nil), "Decode " + file.lastPathComponent)
            width = img.width
            height = img.height
            depth = img.bitsPerComponent
            let c = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.draw(img, in: CGRect(x: 0, y: 0, width: 8, height: 8))
            blue = Int(c.data!.assumingMemoryBound(to: UInt8.self)[4 * 32 + 4 * 4 + 2])
        }
    }

    static func file(_ name: String, _ data: Data) throws -> URL {
        let out = try dir("csv").appendingPathComponent(name + ".csv")
        try data.write(to: out, options: .atomic)
        return out
    }

    static func csv(_ gallery: String, _ rows: [String], token: String = UUID().uuidString) -> Data {
        let key = token.replacingOccurrences(of: "-", with: "").lowercased()
        let lines = rows.isEmpty ? ["\(gallery),,0,0,,,\(key),heart-v2,empty"]
            : rows.map { gallery + "," + $0 + "," + key + ",heart-v2,photo" }
        return Data((header + lines.joined(separator: "\r\n") + "\r\n").utf8)
    }

    static func gallery(_ items: [PhotoItem], _ name: String) throws -> ProofingExportResult {
        try ProofingExporter.export(items: items, to: dir("web"), options: ProofingOptions(
            title: name, thumbLongEdge: 960, showFilename: false, includeWatermark: false))
    }

    static func web(_ result: ProofingExportResult, _ s: AppState, _ photos: [PhotoItem]) async throws {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let page = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 680), configuration: config)
        page.loadFileURL(result.indexHTMLURL, allowingReadAccessTo: result.galleryDirectory)
        try await wait("WebKit gallery") { !page.isLoading && page.url != nil }
        let html = try String(contentsOf: result.indexHTMLURL, encoding: .utf8)
        try check(!html.contains("sentEditDigest") && !html.contains("sourceSHA256") && !html.contains(root.path)
                  && !html.contains("Samples/") && !html.contains(photos[0].url.lastPathComponent),
                  "C07 no private source path, local sample or fingerprint on the public page")
        // Click real controls. Only intercept the final browser download, so
        // WebKit produces the very Blob a client would have sent.
        let js = #"""
        const $ = q => document.querySelector(q), count = () => document.querySelectorAll('.card').length;
        const tap = q => $(q).click(), summary = () => $('#summary').textContent;
        let blob;
        URL.createObjectURL = b => { blob = b; return 'blob:test'; };
        HTMLAnchorElement.prototype.click = function() {};
        async function csv() { tap('#btnCSV'); return await blob.text(); }
        let out = {};
        tap('.star');
        out.starSummary = summary(); out.starCSV = await csv();
        tap('#fPick'); out.picks = count();
        tap('#fStar'); out.stars = count();
        tap('.star'); tap('#fAll');
        tap('.heart'); tap('#fPick'); out.hearts = count(); out.pickSummary = summary();
        tap('#fAll');
        const notes = document.querySelectorAll('.note');
        notes[1].value = note; notes[1].dispatchEvent(new Event('input'));
        tap('#fNote'); out.notes = count(); out.noteSummary = summary();
        out.mixed = await csv(); tap('#fAll');
        tap('.heart'); out.onlyNote = await csv();
        const last = document.querySelectorAll('.note')[1];
        last.value = ''; last.dispatchEvent(new Event('input'));
        out.empty = await csv(); out.again = await csv();
        return out;
        """#
        let raw = try await page.callAsyncJavaScript(js, arguments: ["note": note], in: nil, contentWorld: .page)
        let values = try need(raw as? [String: Any], "browser result")
        func text(_ key: String) throws -> String { try need(values[key] as? String, key) }
        func data(_ key: String) throws -> Data { Data(try text(key).utf8) }
        try check(try values["picks"] as? Int == 0 && values["stars"] as? Int == 1 &&
            text("starSummary").contains("已选 0 / 3") && text("starSummary").contains("已打星 1"),
            "C01 one star appears only under stars and not in picked count")
        try check(try values["hearts"] as? Int == 1 && text("pickSummary").contains("已选 1 / 3") &&
            values["notes"] as? Int == 1 && text("noteSummary").contains("有备注 1"),
            "C01 heart, notes tab and footer counts agree")
        let star = await s.importProofingSelection(from: try file("star", data("starCSV")), confirmEmpty: true)
        try check(star?.matchedCount == 0 && s.pendingEmptyReceipt?.receipt?.rows.first?.rating == 1 &&
            s.clientDelivery == nil && s.items.allSatisfy({ $0.colorLabel == .none }), "C01 new star-only never selects or marks")
        s.pendingEmptyReceipt = nil
        let mixed = await s.importProofingSelection(from: try file("mixed", data("mixed")))
        try check(mixed?.matchedItemIDs == [photos[0].id] && mixed?.receipt?.isLegacy == false &&
            mixed?.feedback["002"]?.delivery.itemID == photos[1].id && mixed?.receipt?.rows.last?.note == note &&
            s.items.filter({ $0.colorLabel == .green }).count == 1, "C03 exact UTF-8 comma, quotes, newline and feedback-only photo")
        let empty = try data("empty")
        let key = try need(mixed?.receipt?.roundID, "key")
        let only = ProofingExporter.matchClientCSV(try data("onlyNote"), items: s.items)
        try check(only.matchedCount == 0 && only.feedback.count == 1 && only.receipt?.rows.first?.note == note,
                  "C03 only a note remains identifiable and cannot be delivered")
        s.setReceiptNote("002", handled: true)
        let before = s.clientHistory.activeID
        let pending = await s.importProofingSelection(from: try file("empty", empty), confirmEmpty: true)
        s.pendingEmptyReceipt = nil
        try check(try pending?.block == nil && pending?.receipt?.galleryID == result.galleryID &&
                  pending?.receipt?.roundID?.count == 32 && pending?.receipt?.roundID != key &&
                  empty != data("again") && s.clientHistory.activeID == before && s.clientSelectionIDs == [photos[0].id],
                  "C02 explicit zero and distinct round ID, cancel leaves old delivery active")
        _ = await s.importProofingSelection(from: try file("empty", empty), confirmEmpty: true)
        s.acceptEmptyReceipt()
        try check(s.clientSelectionIDs.isEmpty && s.clientHistory.rounds.count == 2 &&
                  s.clientDelivery?.block != nil && s.clientHistory.active?.receipt.rows.isEmpty == true &&
                  s.exportItems(for: .client).isEmpty, "C02 confirming zero blocks all old client deliveries")
        await s.activateClientRound(try need(before, "first round"))
        s.searchText = "no-match"
        s.filterRating = 5
        s.hideRejected = true
        s.showClientSelection()
        try check(s.visiblePhotos.map(\.id) == [photos[0].id] && s.filterClientSelection &&
                  s.clientHistory.active?.handled == ["002"], "C08 shared entry shows all and only this round regardless of prior filters")
        try check(try Image(ProofingExporter.sampleURL(gallery: result.galleryID, id: "001",
                    directory: ProofingExporter.defaultMappingDirectory)!).hasGPS == false,
                  "C07 local comparison JPEG excludes GPS")
    }

    static func malformed(_ result: ProofingExportResult, _ s: AppState, _ photos: [PhotoItem]) async throws {
        let gid = result.galleryID
        func match(_ data: Data) -> ProofingImportReport {
            ProofingExporter.matchClientCSV(data, items: Array(photos.reversed()))
        }
        let legacy = Data("gallery_id,id,picked,rating,note,filename\r\n\(gid),003,0,1,,\r\n".utf8)
        let old = match(legacy)
        try check(old.receipt?.isLegacy == true && old.matchedItemIDs == [photos[2].id] &&
            old.receipt?.rule != s.clientHistory.active?.receipt.rule, "C01 legacy rating still selects and labels its rule")
        let split = "gallery_id,id,picked,rating\n\(gid),003,1,0\n\(gid),003,0,4\n"
        for repeatRow in ["\(gid),003,1,0\n", "\(gid),003,0,4\n"] {
            let deduped = match(Data((split + repeatRow).utf8))
            try check(deduped.matchedItemIDs == [photos[2].id] &&
                deduped.receipt?.rows.count == 1 && deduped.receipt?.rows.first?.rating == 4 &&
                deduped.needsConfirmationRows.isEmpty, "C04 legacy split feedback survives exact duplicates")
        }
        let short = match(Data("gallery_id,id,picked,rating,note,filename\n\(gid),003,1,4,ok\n".utf8))
        try check(short.matchedCount == 0 && short.receipt?.rows.first?.issue == .incomplete &&
                  short.needsConfirmationRows.count == 1, "C04 truncated record never applies a mark")
        let ok = "003,1,2,print,"
        let exact = match(csv(gid, [ok, ok]))
        try check(exact.matchedItemIDs == [photos[2].id] && exact.receipt?.rows.count == 1 &&
                  exact.needsConfirmationRows.isEmpty, "C04 exact duplicate counted once")
        for bad in ["003,1,99,,", "003,1,-1,,", "003,1,five,,", "003,1,2.0,,", "003,maybe,3,,", "3,1,3,,", "03,1,2,,"] {
            let report = match(csv(gid, [bad]))
            try check(report.matchedCount == 0 && report.verified.isEmpty && report.needsConfirmationRows.count == 1,
                      "C04 pending " + bad)
        }
        for conflict in ["003,0,2,print,", "003,1,3,print,", "003,1,2,other,", "003,1,-1,print,"] {
            for pair in [[ok, conflict], [conflict, ok]] {
                let bad = match(csv(gid, pair))
                try check(bad.matchedCount == 0 && bad.needsConfirmationRows.count == 1 &&
                          bad.receipt?.rows.first?.issue == .conflicting, "C04 conflicting records cannot win by order")
            }
        }
        let a = csv(gid, [ok]), b = csv(gid, ["001,1,0,,"])
        let mixed = a + b.dropFirst(header.utf8.count)
        let invalid = [mixed, Data(header.utf8), Data(String(decoding: a, as: UTF8.self)
            .replacingOccurrences(of: "heart-v2", with: "future").utf8),
            Data(String(decoding: a, as: UTF8.self).replacingOccurrences(of: "photo", with: "empty").utf8),
            Data(String(decoding: a, as: UTF8.self).replacingOccurrences(of: ",rule,", with: ",x,").utf8)]
        try check(invalid.allSatisfy({ match($0).block == .invalidReceipt }), "C02 ambiguous empty, partial schema, mixed round and unknown rule rejected")
        let compromised = await s.importProofingSelection(from: try file("contradiction", csv(gid, [ok, "003,0,2,print,"])))
        try check(compromised?.markedCount == 0 && compromised?.matchedCount == 0 &&
            s.libraryItem(id: photos[2].id)?.colorLabel == ColorLabel.none &&
            !fm.fileExists(atPath: SidecarStore.url(for: photos[2].url).path),
            "C04 contradictory selection cannot create a sidecar")
        await s.activateClientRound(s.clientHistory.rounds[0].id)
        let token = try need(s.clientHistory.active?.receipt.roundID, "original token")
        let conflict = await s.importProofingSelection(from: try file("reuse-zero", csv(gid, [], token: token)),
                                                       confirmEmpty: true)
        try check(conflict?.block == .invalidReceipt && conflict?.warning?.contains("冲突") == true &&
            s.pendingEmptyReceipt == nil && s.clientHistory.rounds.count == 3 &&
            s.clientHistory.active?.receipt.roundID == token && s.clientDelivery?.rejected == true &&
            s.exportItems(for: .client).isEmpty, "C02 refusing conflicting zero precedes confirmation and preserves history")
        let forged = await s.importProofingSelection(from: try file("reuse", csv(gid, [ok], token: token)))
        try check(forged?.block == .invalidReceipt && s.clientDelivery?.rejected == true &&
            s.clientHistory.rounds.count == 3 && s.exportItems(for: .client).isEmpty,
            "C06 conflicting reuse of a round token cannot mutate existing history or deliver")
        let mixedURL = try dir("csv").appendingPathComponent("mixed.csv")
        let valid = await s.importProofingSelection(from: mixedURL)
        try check(valid?.matchedCount == 1 && valid?.markedCount == 0 && s.clientHistory.rounds.count == 3 &&
            s.clientHistory.active?.handled == ["002"], "C06 exact reimport retains notes and undo rights, no duplicate round")
    }

    static func scale() async throws {
        let folder = try dir("scale")
        let source = try dir("fixture").appendingPathComponent("sample.jpg")
        try jpeg(source, w: 240, h: 160)
        let data = try Data(contentsOf: source)
        for i in 0..<500 { try data.write(to: folder.appendingPathComponent(String(format: "P%03d.jpg", i))) }
        let state = try await open(folder, 500)
        defer { state.suspendPreviewWork() }
        let items = state.items.sorted { $0.url.path < $1.url.path }
        let sent = (0..<30).map { items[9 + $0 * 16] }
        let chosen = Array(sent.prefix(10))
        for (i, photo) in chosen.prefix(5).enumerated() {
            guard state.setColorLabelExact(i < 3 ? .red : .green, for: photo.id) else { throw Failure(reason: "seed colors") }
        }
        state.selectedPhotos = Set(sent.map(\.id))
        try check(Set(state.deliverableTargetItems.map(\.id)) == state.selectedPhotos, "C05 select 30 noncontiguous from 500")
        let result = try gallery(sent, "Scale")
        let rows = (1...10).map { String(format: "%03d,1,0,,", $0) }
        let url = try file("scale", csv(result.galleryID, rows))
        let report = await state.importProofingSelection(from: url)
        let expected = Set(chosen.map(\.id))
        try check(state.clientSelectionIDs == expected && report?.markedCount == 5 && report?.alreadyMarkedCount == 2 &&
            report?.preservedLabelCount == 3 && state.items.filter({ $0.colorLabel == .green }).count == 7 &&
            state.clientHistory.active?.marks.count == 5, "C05 10 verified independently of 3 red, 2 old and 5 new greens")
        try fm.removeItem(at: url)
        let flags = try chosen.map { try Data(contentsOf: SidecarStore.existingURL(for: $0.url)) }
        try PropertyListEncoder().encode(flags).write(to: root.appendingPathComponent("colors.plist"))
    }

    static func readScale() async throws {
        let folder = try dir("scale")
        let state = try await open(folder, 500)
        defer { state.suspendPreviewWork() }
        let items = state.items.sorted { $0.url.path < $1.url.path }
        let chosen = (0..<10).map { items[9 + $0 * 16] }
        let expected = Set(chosen.map(\.id))
        let flags = try PropertyListDecoder().decode([Data].self, from: Data(contentsOf: root.appendingPathComponent("colors.plist")))
        try check(try state.clientSelectionIDs == expected && state.clientDelivery?.proofs.count == 10 &&
            state.clientDelivery?.pending.isEmpty == true && Set(state.exportItems(for: .client).map(\.id)) == expected &&
            chosen.map { try Data(contentsOf: SidecarStore.existingURL(for: $0.url)) } == flags,
            "C05 new process restores all ten without the CSV, original sidecars are byte-identical")
        state.showClientSelection()
        try check(Set(state.visiblePhotos.map(\.id)) == expected, "C08 picks include red and preexisting green after reopening")
        state.exportSettings.maxLongEdge = 320
        let out = try dir("delivered")
        await state.batchExport(to: out, scope: .client)
        let names = try fm.contentsOfDirectory(atPath: out.path).filter { $0.hasSuffix(".jpg") }
        try check(Set(names) == Set(chosen.map { $0.url.lastPathComponent }), "C05 actual batch contains exactly 10 selected files")
        let replaced = chosen[6]
        try jpeg(replaced.url, w: 240, h: 160, green: true)
        let fresh = try await open(folder, 500)
        defer { fresh.suspendPreviewWork() }
        try check(fresh.clientSelectionIDs == expected.subtracting([replaced.id]) &&
            fresh.clientDelivery?.pending.count == 1 && fresh.clientDelivery?.proofs[replaced.id] == nil &&
            fresh.items.filter({ $0.colorLabel == .green }).count == 7,
            "C05 same path, different original becomes pending even when green")
        try check(try fresh.undoLastClientMarks() == 4 &&
            SidecarStore.read(for: replaced.url)?.colorLabel == .green &&
            SidecarStore.read(for: chosen[3].url)?.colorLabel == .green &&
            SidecarStore.read(for: chosen[1].url)?.colorLabel == .red, "C06 cold undo skips replaced original and photographer colors")
    }

    static func roundTrip() async throws {
        let folder = try dir("rounds")
        let state = try await open(folder, 3)
        defer { state.suspendPreviewWork() }
        let photos = state.items.sorted { $0.url.path < $1.url.path }
        let first = try need(state.clientHistory.active, "active round")
        let gid = first.receipt.galleryID
        try check(first.handled == ["002"] && first.receipt.rows.last?.note == note &&
            state.clientReport?.feedback["002"]?.delivery.itemID == photos[1].id &&
            state.clientSelectionIDs == [photos[0].id], "C03 exact multiline note and handled flag survive a process exit")
        let next = csv(gid, ["002,1,0,new,", "003,1,1,,"])
        let report = await state.importProofingSelection(from: try file("round2", next))
        let newer = try need(state.clientHistory.active, "new round")
        let delta = state.clientHistory.changes(newer)
        try check(report?.markedCount == 2 && delta.added == ["002", "003"] && newer.handled.isEmpty,
                  "C06 new round records its own notes, marks and additions")
        let final = csv(gid, ["001,1,0,,", "003,1,0,,"])
        _ = await state.importProofingSelection(from: try file("round3", final))
        let latest = try need(state.clientHistory.active, "third round")
        let diff = state.clientHistory.changes(latest)
        try check(diff.added == ["001"] && diff.removed == ["002"] && latest.marks.isEmpty, "C06 additions and withdrawals per gallery, old greens never become owned")
        await state.activateClientRound(newer.id)
        try check(state.setColorLabelExact(.blue, for: photos[2].id) && state.setColorLabelExact(.green, for: photos[2].id),
                  "C06 photographer changes a prior pick and chooses green again")
        let restarted = try await open(folder, 3)
        defer { restarted.suspendPreviewWork() }
        try check(try restarted.clientHistory.activeID == newer.id && restarted.undoLastClientMarks() == 1 &&
                  SidecarStore.read(for: photos[1].url)?.colorLabel == ColorLabel.none &&
                  SidecarStore.read(for: photos[0].url)?.colorLabel == .green &&
                  SidecarStore.read(for: photos[2].url)?.colorLabel == .green && !restarted.canUndoClientMarks,
                  "C06 undo belongs only to chosen round and respects later manual green after restart")
        await restarted.activateClientRound(first.id)
        try check(restarted.clientSelectionIDs == [photos[0].id] && restarted.clientHistory.active?.handled == ["002"] &&
            restarted.undoLastClientMarks() == 1 && restarted.undoLastClientMarks() == 0 &&
            restarted.clientSelectionIDs == [photos[0].id], "C06 return to first round, exact undo does not cancel the choice")
        state.setReceiptNote("002", handled: true)
        try check(state.clientDelivery?.rejected == true, "C06 stale window cannot overwrite a newer receipt revision")
        restarted.endClientDelivery()
        let ordinary = try await open(folder, 3)
        defer { ordinary.suspendPreviewWork() }
        try check(ordinary.clientDelivery == nil && ordinary.clientHistory.rounds.count == 5,
                  "C06 explicit regular export persists while histories remain accessible")
        await ordinary.activateClientRound(first.id)
        let map = ProofingExporter.defaultMappingDirectory.appendingPathComponent(gid + ".json")
        let bytes = try Data(contentsOf: map)
        try (bytes + Data([10])).write(to: map)
        let changed = try await open(folder, 3)
        changed.suspendPreviewWork()
        try check(changed.clientDelivery?.rejected == true && changed.exportItems(for: .client).isEmpty,
                  "C05 modified gallery mapping cannot silently rebind a saved round")
        try bytes.write(to: map)
        let other = try dir("different")
        try jpeg(other.appendingPathComponent("private-001.jpg"))
        guard ordinary.openFolder(other) else { throw Failure(reason: "folder change") }
        try await wait("different") { !ordinary.folderLoading }
        try check(ordinary.clientHistory.rounds.isEmpty && ordinary.clientDelivery == nil && !ordinary.canUndoClientMarks,
                  "C05 no cross-folder history even for identical bytes and basename")
        let store = ClientReceiptStore(folder: folder, mappingDirectory: ProofingExporter.defaultMappingDirectory)
        let saved = try Data(contentsOf: store.url)
        try Data("damaged".utf8).write(to: store.url)
        let damaged = try await open(folder, 3)
        damaged.suspendPreviewWork()
        try check(damaged.clientDelivery?.rejected == true && damaged.exportItems(for: .client).isEmpty &&
                  damaged.defaultBatchExportScope == .client, "C05 corrupt archive fails closed, never broadens to all photos")
        let valid = await damaged.importProofingSelection(from: try dir("csv").appendingPathComponent("mixed.csv"))
        let backups = try fm.contentsOfDirectory(at: store.url.deletingLastPathComponent(),
                                                includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix(store.url.lastPathComponent + ".damaged-") }
        try check(try valid?.matchedCount == 1 && backups.count == 1 && Data(contentsOf: backups[0]) == Data("damaged".utf8)
                  && store.read().active?.receipt.galleryID == gid, "C05 verified reimport recovers and preserves corrupt local evidence")
        let badCSV = try file("noid", Data("id,picked,rating\n001,1,5\n".utf8))
        _ = await damaged.importProofingSelection(from: badCSV)
        let blocked = try await open(folder, 3)
        defer { blocked.suspendPreviewWork() }
        try check(blocked.clientDelivery?.rejected == true && blocked.exportItems(for: .client).isEmpty &&
                  blocked.clientSelectionIDs == [photos[0].id], "C05 interrupted invalid import cannot silently reactivate previous picks")
        try saved.write(to: store.url)
    }

    static func ownership() async throws {
        let folder = try dir("ownership")
        let first = folder.appendingPathComponent("master.jpg")
        let second = folder.appendingPathComponent("B.jpg")
        try jpeg(first)
        try jpeg(second)
        let copy = VirtualCopy(name: "Second look")
        try SidecarStore.write(Sidecar(params: EditParams(), virtualCopies: [copy]), for: first)
        let initial = try await open(folder, 3)
        defer { initial.suspendPreviewWork() }
        let master = try need(initial.items.first { $0.url == first && !$0.isVirtualCopy }, "master")
        let sibling = try need(initial.items.first { $0.virtualCopyID == copy.id }, "sibling")
        let other = try need(initial.items.first { $0.url == second }, "other")
        let result = try gallery([master, sibling, other], "Ownership")
        let rows = ["001,1,0,,", "002,1,0,,", "003,1,0,,"]
        let report = await initial.importProofingSelection(from: try file("ownership", csv(result.galleryID, rows)))
        try check(report?.markedCount == 3 && initial.clientHistory.active?.marks.count == 3,
                  "C06 master and virtual copy have independent rights on a shared sidecar")
        guard initial.select(try need(initial.items.firstIndex { $0.id == sibling.id }, "index")) else {
            throw Failure(reason: "select sibling")
        }
        try await wait("sibling decode") { initial.loadedPhotoID == sibling.id && initial.source != nil }
        initial.params.exposure = 0.85
        try check(initial.saveCurrent() && initial.setRating(4, for: master.id),
                  "C06 local retouch and master rating saved after receipt")
        var external = try need(SidecarStore.read(for: second), "external")
        external.colorLabel = .red
        try SidecarStore.write(external, for: second)
        external.colorLabel = .green
        try SidecarStore.write(external, for: second)
        let fresh = try await open(folder, 3)
        defer { fresh.suspendPreviewWork() }
        let undone = fresh.undoLastClientMarks()
        let actual = try need(SidecarStore.read(for: first), "undo shared")
        try check(try undone == 2 && actual.colorLabel == .none && actual.rating == 4 &&
                  actual.virtualCopies[0].colorLabel == .none && actual.virtualCopies[0].params.exposure == 0.85 &&
                  SidecarStore.read(for: second)?.colorLabel == .green && fresh.clientSelectionIDs.count == 3,
                  "C06 cold undo retains newer adjustments, independent ratings and externally re-green labels")
        let nextGallery = try gallery([other], "Other gallery")
        _ = await fresh.importProofingSelection(from: try file("other", csv(nextGallery.galleryID, ["001,1,0,,"])))
        let round = try need(fresh.clientHistory.active, "isolated gallery")
        try check(fresh.clientHistory.previous(round) == nil && fresh.clientHistory.changes(round).removed.isEmpty &&
                  fresh.clientSelectionIDs == [other.id] && fresh.clientHistory.rounds.count == 2,
                  "C06 round differences never compare two galleries in the same folder")
    }

    static func editedCopy() async throws {
        let folder = try dir("retouch")
        let original = folder.appendingPathComponent("master.jpg")
        try jpeg(original)
        var copy = VirtualCopy(name: "Dark")
        copy.params.exposure = -2
        try SidecarStore.write(Sidecar(params: EditParams(), virtualCopies: [copy]), for: original)
        let s = try await open(folder, 2)
        defer { s.suspendPreviewWork() }
        let item = try need(s.items.first(where: { $0.virtualCopyID == copy.id }), "virtual copy")
        let result = try gallery([item], "Retouch")
        let fileURL = try file("edited", csv(result.galleryID, ["001,1,0,print,"]))
        _ = await s.importProofingSelection(from: fileURL)
        let sample = try need(ProofingExporter.sampleURL(gallery: result.galleryID, id: "001",
            directory: ProofingExporter.defaultMappingDirectory), "local proof")
        let sent = try Data(contentsOf: sample)
        let dark = try Image(sample)
        let round = try need(s.clientHistory.active, "retouch receipt")
        try check(s.clientSelectionIDs == [item.id] && !round.changed("001", report: s.clientReport)
                  && s.clientReport?.sentEdits["001"] != nil, "C07 identifying a selected -2 EV copy is independent of its label")
        guard s.select(try need(s.items.firstIndex(where: { $0.id == item.id }), "copy index"))
        else { throw Failure(reason: "select copy") }
        try await wait("load copy") { s.loadedPhotoID == item.id && s.source != nil }
        s.params.exposure = 0.75
        try check(s.saveCurrent(), "C07 change exposure to +0.75 EV")
        await s.refreshClientEdits()
        let digest = try need(s.clientReport?.currentEdits["001"], "latest edit fingerprint")
        try check(round.needsApproval("001", report: s.clientReport) &&
            digest != s.clientReport?.sentEdits["001"] && s.clientSelectionIDs == [item.id],
            "C07 changed edits are reviewable without treating the original as replaced")
        s.approveReceiptEdit("001", digest: digest)
        let cold = try await open(folder, 2)
        defer { cold.suspendPreviewWork() }
        try check(cold.clientHistory.active?.needsApproval("001", report: cold.clientReport) == false &&
                  cold.clientHistory.active?.changed("001", report: cold.clientReport) == true,
                  "C07 approval survives restart only for this recipe")
        cold.exportSettings.maxLongEdge = 480
        await cold.batchExport(to: try dir("approved"), scope: .client)
        let output = try Image(need(cold.lastExportReceipt?.files.first, "retouched output"))
        try check(try output.blue > dark.blue && Data(contentsOf: sample) == sent &&
            cold.lastBatchExportReport?.succeededItems.first?.virtualCopyID == copy.id,
            "C07 approved latest pixels delivered from same copy, original proof unchanged")
        var sidecar = try need(SidecarStore.read(for: original), "copy record")
        sidecar.virtualCopies[0].params.exposure = 1.1
        try SidecarStore.write(sidecar, for: original)
        let again = try await open(folder, 2)
        defer { again.suspendPreviewWork() }
        try check(again.clientHistory.active?.needsApproval("001", report: again.clientReport) == true,
                  "C07 later edit invalidates approval")
        try SidecarStore.write(Sidecar(params: EditParams()), for: original)
        let missing = try await open(folder, 1)
        missing.suspendPreviewWork()
        try check(missing.clientSelectionIDs.isEmpty && missing.clientDelivery?.pending.count == 1,
                  "C07 deleting the approved virtual copy never selects its master")
    }

    static func run() async throws {
        let home = fm.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
        guard home.lastPathComponent == "home", home.deletingLastPathComponent().lastPathComponent.hasPrefix("Phos522Test."),
              home.deletingLastPathComponent() == root.resolvingSymlinksInPath().deletingLastPathComponent()
        else { throw Failure(reason: "Isolated test folder required") }
        _ = NSApplication.shared
        UserDefaults.standard.set("zh-Hans", forKey: AppLanguage.defaultsKey)
        switch CommandLine.arguments[2] {
        case "write":
            let folder = try dir("rounds")
            for n in 1...3 { try jpeg(folder.appendingPathComponent(String(format: "private-%03d.jpg", n))) }
            let state = try await open(folder, 3)
            defer { state.suspendPreviewWork() }
            let photos = state.items.sorted { $0.url.path < $1.url.path }
            let result = try gallery(photos, "Feedback")
            try await web(result, state, photos)
            try await malformed(result, state, photos)
            try await scale()
        case "read":
            try await readScale()
            try await roundTrip()
            try await ownership()
            try await editedCopy()
        case "output":
            try await outputTests()
        default: throw Failure(reason: "test phase")
        }
    }

    static func main() async {
        do {
            try await run()
            print("Phos 5.2.2 \(CommandLine.arguments[2]) complete: \(passed) passed, 0 failed")
        } catch {
            print("FAIL:", error)
            exit(1)
        }
    }
}
