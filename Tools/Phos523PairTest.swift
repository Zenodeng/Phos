import AppKit
import CoreImage
import Foundation
@testable import InteractionKit

extension Phos523Test {
    static func open(_ folder: URL, count: Int) async throws -> AppState {
        let s = AppState()
        s.batchRecoveryRoot = try dir("jobs/" + UUID().uuidString)
        guard s.openFolder(folder) else { throw Failure(reason: "cannot open " + folder.path) }
        try await wait("scan " + folder.lastPathComponent) {
            !s.folderLoading && s.items.count == count && !s.jobRunning && s.source != nil
        }
        try await focus(s, s.currentIndex)
        return s
    }

    static func focus(_ s: AppState, _ index: Int) async throws {
        guard s.select(index) else { throw Failure(reason: "cannot select \(index)") }
        try await wait("settled selection \(index)") {
            !s.previewing && !s.autoRunning && s.currentIndex == index && s.loadedPhotoID == s.current?.id &&
            s.previewFrame?.key.photoID == s.current?.id && s.previewFrame?.isInteractiveDraft == false && s.source != nil
        }
    }

    static func export(_ url: URL, _ params: EditParams, to destination: URL) throws {
        try autoreleasepool {
            let source = try need(Engine.decode(url), "decode for export " + url.lastPathComponent)
            var settings = ExportSettings()
            settings.maxLongEdge = 1400
            settings.stripGPS = true
            settings.quality = 0.95
            let output = Engine.renderForExport(source: source, params: params, settings: settings, exportContext: nil)
            try Engine.write(output.primary, to: destination, settings: settings, sourceURL: url, sdrBaseImage: output.sdrBase)
        }
    }

    /// Independent check on the encoded 1400px exports, not the fit grid.
    static func error(_ a: URL, _ b: URL) throws -> Double {
        func pixels(_ url: URL) throws -> [UInt8] {
            let image = try need(Engine.decode(url), "JPEG readback")
            let e = image.extent.integral
            let row = Int(e.width) * 4
            var buffer = [UInt8](repeating: 0, count: row * Int(e.height))
            Engine.ctx.render(image, toBitmap: &buffer, rowBytes: row, bounds: e, format: .RGBA8, colorSpace: Engine.srgb)
            return buffer
        }
        let x = try pixels(a), y = try pixels(b)
        guard x.count == y.count && !x.isEmpty else { throw Failure(reason: "dimensions differ") }
        var sum = 0
        for i in x.indices where i % 4 != 3 { sum += abs(Int(x[i]) - Int(y[i])) }
        return Double(sum) / Double(x.count / 4 * 3)
    }

    static func pairs() async throws {
        var target = edit(0.55)
        target.contrast = 13; target.vibrance = 20; target.temperature = 9
        target.shadows = 16; target.highlights = -24
        let folder = try dir("sources"), deliveries = try dir("deliveries"), exports = try dir("exports")
        let a = try copyRaw(folder, as: "Frame.ARW")
        let b = try copyRaw(folder, "6735.ARW", as: "Other.ARW")
        let first = folder.appendingPathComponent("Frame.jpg")
        let second = deliveries.appendingPathComponent("Renamed.jpg")
        try export(a, target, to: first)
        try export(b, target, to: second)
        let originalBytes = try Data(contentsOf: a)
        let s = try await open(deliveries, count: 1)
        defer { s.suspendPreviewWork() }
        let profiles = try dir("profiles")
        let r = try await reviewed(s, deliveries, profiles)
        s.beginStylePair(reference: r.references.first)
        try check(s.stylePair?.reference == second && s.stylePair?.original == nil && s.stagedStylePair == nil,
                  "F01 JPEG-only review preselects the exact rendered reference, never both ends")
        s.chooseStyleOriginal(b)
        try await wait("explicit cross-folder original") {
            !s.folderLoading && s.current?.url == b && s.loadedPhotoID == s.current?.id && s.source != nil && !s.previewing
        }
        try check(s.stylePair?.original == b && s.stylePair?.reference == second && s.stylePair?.photoID == s.current?.id,
                  "F02 different directories, renamed delivery, correct original selected")
        let originals = [b, a], refs = [second, first]
        let startProfiles = PersonalStyleEngine.listProfiles()
        for i in originals.indices {
            let rawURL = originals[i], ref = refs[i]
            if i == 1 {
                s.beginStylePair(reference: ref)
                s.chooseStyleOriginal(rawURL)
                try await focus(s, try need(s.items.firstIndex { $0.url == rawURL }, "select original"))
            }
            s.swapStylePair()
            try check(s.stylePair?.message == StylePairEstimator.Failure.reversed.localizedDescription &&
                      s.stylePair?.reference == ref && s.stylePair?.original == rawURL,
                      "F02 possible reverse RAW direction prompts without applying")
            let p = s.params
            s.previewStylePair()
            try await wait("estimate pair") { s.stylePairTask == nil }
            let candidate = try need(s.stagedStylePair, "no candidate " + (s.stylePair?.message ?? "nil"))
            try check(candidate != p && s.params == p && s.presetPreviewParams == candidate &&
                      !fm.fileExists(atPath: SidecarStore.url(for: rawURL).path), "F02 preview only " + rawURL.lastPathComponent)
            let old = exports.appendingPathComponent("\(i)-before.jpg")
            let new = exports.appendingPathComponent("\(i)-after.jpg")
            try export(rawURL, p, to: old)
            try export(rawURL, candidate, to: new)
            let initial = try error(old, ref), final = try error(new, ref)
            print("Export MAE", rawURL.lastPathComponent, initial, final, "EV", candidate.exposure)
            try check(final < 0.95 * initial, "F02 independent full JPEG export improves " + rawURL.lastPathComponent)
            s.setStylePairStrength(0)
            try check(s.stagedStylePair == nil && !s.commitStylePair() && s.presetPreviewParams == nil && s.params == p,
                      "F15 zero strength clears result, never writes")
            s.setStylePairStrength(1)
            s.previewStylePair()
            s.chooseStyleReference(rawURL)
            try check(s.stagedStylePair == nil && s.stylePair?.reference == nil && s.stylePairTask == nil &&
                      s.stylePair?.message == StylePairEstimator.Failure.reversed.localizedDescription,
                      "F15 swapping to an invalid reference cancels in-flight work")
            s.chooseStyleReference(ref)
            s.previewStylePair()
            try await wait("second preview") { s.stylePairTask == nil }
            try check(s.stagedStylePair == candidate, "F15 same pair produces identical parameters")
            s.endStylePair()
            try check(!s.commitStylePair() && s.presetPreviewParams == nil && s.params == p &&
                      !fm.fileExists(atPath: SidecarStore.url(for: rawURL).path) && startProfiles == PersonalStyleEngine.listProfiles(),
                      "F15 cancel leaves original, sidecars and style profiles untouched")
        }
        s.beginStylePair(reference: second)
        s.chooseStyleOriginal(root.appendingPathComponent("vanished.ARW"))
        try check(s.stylePair?.original == nil && s.stylePair?.photoID == nil && s.stylePair?.reference == second &&
                  s.stylePair?.canPreview == false && !s.commitStylePair(), "F02 failed new original cannot reuse the old source")
        s.beginStylePair(reference: second)
        s.previewStylePair()
        try await wait("mismatch") { s.stylePairTask == nil }
        try check(s.stagedStylePair == nil && s.stylePair?.message == StylePairEstimator.Failure.mismatch.localizedDescription,
                  "F15 unrelated target refused")
        s.chooseStyleReference(first)
        s.previewStylePair()
        try await wait("valid preview") { s.stagedStylePair != nil || s.stylePairTask == nil }
        let good = try need(s.stagedStylePair, "missing preview for stale reference check")
        s.chooseStyleReference(second)
        try check(s.stagedStylePair == nil && !s.commitStylePair(), "F15 changing reference invalidates the old preview")
        s.chooseStyleReference(first)
        s.previewStylePair()
        try await wait("pre-switch preview") { s.stylePairTask == nil }
        try await focus(s, try need(s.items.firstIndex { $0.url == b }, "switch to B"))
        try check(s.stylePair == nil && !s.commitStylePair() && s.presetPreviewParams == nil,
                  "F15 changing the selected photo invalidates a solved result")
        let replacement = deliveries.appendingPathComponent("replace.jpg")
        try fm.copyItem(at: second, to: replacement)
        s.beginStylePair(reference: replacement)
        s.previewStylePair()
        try await wait("replace on disk") { s.stylePairTask == nil }
        _ = try need(s.stagedStylePair, "missing before replace")
        try Data(contentsOf: first).write(to: replacement, options: .atomic)
        try check(!s.commitStylePair() && s.stagedStylePair == nil &&
                  !fm.fileExists(atPath: SidecarStore.url(for: b).path), "F15 replaced file at same URL cannot commit")
        s.endStylePair()
        try SidecarStore.write(Sidecar(params: edit(-3.0)), for: first)
        try await focus(s, try need(s.items.firstIndex { $0.url == a }, "select master"))
        s.beginStylePair(reference: first)
        s.previewStylePair()
        try await wait("reference sidecar") { s.stylePairTask == nil }
        try check(s.stagedStylePair == good, "F02 rendered JPEG pixels unaffected by adjacent editing records")
        let unchanged = s.params
        try check(s.confirmStylePair(true), "F02 verify original and reference before archiving")
        s.saveStylePairSample(name: "Estimated", in: profiles)
        try await settle(s)
        let learned = try need(PersonalStyleEngine.listProfiles(in: profiles).first, "explicit estimated sample")
        try check(learned.name == "Estimated" && learned.sampleCount == 1 &&
                  learned.exemplars.first?.origin?.estimated == true &&
                  learned.exemplars.first?.params == PersonalStyleEngine.styleParameters(good) &&
                  s.params == unchanged && !fm.fileExists(atPath: SidecarStore.url(for: a).path) &&
                  s.stylePair == nil, "F02 explicit isolated estimated profile leaves photo and sidecars untouched")
        s.endStylePair()
        s.createVirtualCopy()
        try await wait("virtual selection") { s.current?.virtualCopyID != nil && s.source != nil && !s.previewing }
        let copy = try need(s.current?.virtualCopyID, "copy")
        let before = s.params
        s.beginStylePair(reference: first)
        s.previewStylePair()
        try await wait("copy preview") { s.stylePairTask == nil }
        let expected = try need(s.stagedStylePair, "copy candidate")
        try check(s.confirmStylePair(true), "F15 verify virtual destination before applying")
        try check(s.commitStylePair() && s.params == expected, "F15 explicit apply to a single virtual copy")
        let actual = try need(SidecarStore.read(for: a), "read back virtual copy")
        try check(actual.params == before && actual.virtualCopies.first { $0.id == copy }?.params == expected
                  && PersonalStyleEngine.listProfiles() == startProfiles, "F15 master and profiles remain unchanged")
        s.undo()
        try check(s.params == before && s.saveCurrent(), "F15 one undo restores the previous version")
        try check(try Data(contentsOf: a) == originalBytes, "F15 original RAW byte-for-byte unchanged")
    }
}
