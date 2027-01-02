import AppKit
@testable import InteractionKit

extension Phos524Test {
    static func replay(_ write: Bool) async throws {
        let folder = try dir("replay"), profiles = try dir("profiles")
        if write { try seed(folder) }
        let s = try await open(folder, 12)
        defer { s.suspendPreviewWork() }
        s.reloadStyleProfiles(in: profiles)
        try check(s.styleProfileProblems.isEmpty && s.styleProfiles.count == (write ? 0 : 12), "archive count")
        for i in s.items.indices {
            try await focus(s, i)
            let item = s.items[i], id = key(item)
            let raw = item.url
            let base = s.params
            let json = SidecarStore.existingURL(for: raw)
            let photo = try need(PhotoSourceStamp.capture(raw), "source")
            let oldSidecar = try Data(contentsOf: json)
            if write {
                let ref = fixtures.appendingPathComponent(raw.lastPathComponent + "-finished.jpg")
                let estimated = try await pair(s, ref)
                try check(s.stylePair?.confirmed == false && !s.commitStylePair(), "implicit write")
                s.saveStylePairSample(name: "Cannot save", in: profiles)
                try check(!s.styleTrainingRunning && PersonalStyleEngine.listProfiles(in: profiles).count == i &&
                          s.params == base && oldSidecar == (try Data(contentsOf: json)), "unconfirmed archive")
                try check(s.confirmStylePair(true), "explicit confirmation " + id)
                let seen = try export(s, estimated, id + "-preview")
                let before = try export(s, base, id + "-base")
                s.saveStylePairSample(name: "Film", in: profiles)
                try await waitLearning(s)
                let archived = try need(s.activeStyleProfileID, "save " + s.styleTrainingNote)
                let snap = try StyleProfileStore.snapshot(archived, in: profiles)
                let profile = snap.profile
                try check(s.styleProfiles.count == i + 1 && profile.name == "Film" && profile.sampleCount == 1 &&
                          profile.confirmedPair?.params == PersonalStyleEngine.styleParameters(estimated) &&
                          profile.confirmedPair?.origin?.copyID == item.virtualCopyID, "archived version " + id)
                try check(s.params == base && oldSidecar == (try Data(contentsOf: json)) &&
                          !snap.data.contains(Data(root.path.utf8)) && !snap.data.contains(Data(fixtures.path.utf8)),
                          "save changed master, exposed local path " + id)
                let example = Saved(writer: getpid(), base: base, expected: estimated, baseRGB: before,
                                    previewRGB: seen, profile: archived, copyID: item.virtualCopyID, strength: 1)
                try encoder.encode(example).write(to: saved(id))
                print("SAVED", id, seen)
                fflush(stdout)
            } else {
                let before = try read(id)
                let profile = try need(s.styleProfiles.first { $0.id == before.profile }, "reopen " + id)
                try check(before.copyID == item.virtualCopyID && base == before.base, "cold version " + id)
                let adapted = try need(PersonalStyleEngine.apply(profile: profile, toFile: raw, base: base, strength: 1,
                                                               copyID: item.virtualCopyID, mode: .adaptive, directory: profiles),
                                       "adaptive " + id)
                try check(!adapted.reusesEstimate && adapted.status(profile).contains(L10n.tr("样片相似度 %.0f%% · %d ms")
                          .components(separatedBy: "%").first!.trimmingCharacters(in: .whitespaces)),
                          "adaptive label " + id)
                let result = try need(s.applyStyleProfileToCurrent(profile), "replay " + id + " " + s.status)
                let stored = try need(SidecarStore.read(for: raw), "readback " + id)
                let receipt = stored.resume(for: item.virtualCopyID)?.history.estimate
                try check(result.reusesEstimate && result.params == before.expected && s.params == before.expected &&
                          receipt == profile.confirmedPair?.origin?.receipt && receipt != nil &&
                          AppState.referenceParameters(raw, copyID: item.virtualCopyID) == before.expected,
                          "parameters or provenance diverge " + id)
                let reloaded = try export(s, s.params, id + "-applied")
                try check(reloaded == before.previewRGB, "decoded pixel mismatch " + id)
                s.undo()
                try check(s.params == base && s.saveCurrent() &&
                          AppState.referenceParameters(raw, copyID: item.virtualCopyID) == base &&
                          s.currentEstimateReceipt == nil, "undo " + id)
                let undo = try export(s, s.params, id + "-undo")
                try check(undo == before.baseRGB && PhotoSourceStamp.capture(raw) == photo, "undo pixels " + id)
                try record("R01-" + id, ["archive": profile.id.uuidString, "writer": before.writer, "reader": getpid(),
                                         "estimated": sha(try encoder.encode(before.expected)), "estimatedEV": before.expected.exposure,
                                         "reapplied": sha(try encoder.encode(result.params)), "reappliedEV": result.params.exposure,
                                         "preview": before.previewRGB, "applied": reloaded, "base": before.baseRGB,
                                         "undo": undo, "adaptiveEV": adapted.params.exposure, "unconfirmedWrites": 0])
            }
        }
    }
}
