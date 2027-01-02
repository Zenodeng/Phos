import AppKit
@testable import InteractionKit

extension Phos524Test {
    static func workflow() async throws {
        try await versions()
        try await provenance()
    }

    static func versions() async throws {
        let folder = try dir("versions"), profiles = try dir("versions-archives")
        let n = names[0]
        try seed(folder, files: [n])
        let raw = folder.appendingPathComponent(n)
        let ref = try dir("references").appendingPathComponent(n + ".jpg")
        let other = fixtures.appendingPathComponent(names[1] + "-finished.jpg")
        let refData = try Data(contentsOf: fixtures.appendingPathComponent(n + "-finished.jpg"))
        try refData.write(to: ref)
        let s = try await open(folder, 2)
        defer { s.suspendPreviewWork() }
        let master = try need(s.items.firstIndex { $0.virtualCopyID == nil }, "master")
        let copy = try need(s.items.firstIndex { $0.virtualCopyID != nil }, "copy")
        try await focus(s, master)
        var p = s.params
        p.exposure = 0.05
        s.commit(p)
        try check(s.saveCurrent(), "master edited")
        try await focus(s, copy)
        let copyID = try need(s.current?.virtualCopyID, "version")
        let base = s.params, sidecar = SidecarStore.existingURL(for: raw)
        let sidecarBefore = try Data(contentsOf: sidecar)
        _ = try await pair(s, ref)
        try check(s.confirmStylePair(true), "confirm copy")
        s.chooseStyleOriginal(raw)
        try check(s.current?.virtualCopyID == copyID && s.stylePair?.pendingMaster == raw &&
                  s.stagedStylePair == nil && !s.commitStylePair(), "switch was not explicit")
        s.resolveStyleMasterSwitch(false)
        try check(s.current?.virtualCopyID == copyID && !s.commitStylePair() &&
                  sidecarBefore == (try Data(contentsOf: sidecar)), "cancel switch")
        s.chooseStyleOriginal(raw)
        s.resolveStyleMasterSwitch(true)
        try await settled(s, master)
        try check(s.current?.virtualCopyID == nil && s.params == p && s.stylePair?.confirmed == false &&
                  !s.commitStylePair() && s.stagedStylePair == nil, "switch must drop old result")
        try await focus(s, copy)
        _ = try await pair(s, ref)
        try check(s.confirmStylePair(true), "confirm before adjustment")
        s.setStylePairStrength(0.78)
        try check(s.stylePair?.confirmed == false && !s.commitStylePair(), "changed strength")
        try check(s.confirmStylePair(true), "reconfirm")
        var changed = base
        changed.cropX = 0.1
        changed.cropW = 0.8
        s.params = changed
        s.params = base
        try check(s.stagedStylePair == nil && !s.commitStylePair(), "return to old value resurrected confirmation")
        _ = try await pair(s, ref)
        try check(s.confirmStylePair(true), "confirm before reference replacement")
        try Data(contentsOf: other).write(to: ref, options: .atomic)
        try check(!s.commitStylePair() && s.stagedStylePair == nil, "target replaced in place")
        try refData.write(to: ref, options: .atomic)
        _ = try await pair(s, ref)
        try check(s.confirmStylePair(true), "confirm before JSON change")
        try sidecarBefore.write(to: sidecar, options: .atomic)
        try check(!s.commitStylePair() && s.stagedStylePair == nil, "replaced sidecar")
        // Reopen after replacing the JSON, so the next preview starts from the current generation.
        s.endStylePair()
        s.suspendPreviewWork()
        let fresh = try await open(folder, 2)
        defer { fresh.suspendPreviewWork() }
        try await focus(fresh, try need(fresh.items.firstIndex { $0.virtualCopyID == copyID }, "fresh"))
        let estimate = try await pair(fresh, ref)
        try check(fresh.confirmStylePair(true), "archive")
        fresh.saveStylePairSample(name: "Explicit", in: profiles)
        try await waitLearning(fresh)
        let prof = try need(fresh.styleProfiles.first, "missing profile " + fresh.styleTrainingNote)
        func predict(_ edit: EditParams, _ version: UUID?, adapt: Bool = false) -> StyleApplyResult? {
            PersonalStyleEngine.apply(profile: prof, toFile: raw, base: edit, strength: 1,
                                      copyID: version, mode: adapt ? .adaptive : .automatic, directory: profiles)
        }
        let good = try need(predict(base, copyID), "same version")
        try check(good.params == estimate && good.reusesEstimate && predict(base, nil) == nil &&
                  predict(p, nil) == nil && predict(base, UUID()) == nil, "cross-version replay")
        var decoder = base, mask = base, lens = base, wb = base, tone = base
        decoder.rawDecoderMode = .appleRAW
        mask.masks = [brush()]
        lens.rawEmbeddedLensCorrection.toggle()
        wb.whiteBalanceGains = [1.3, 1, 1.8]
        tone.lrCompatibleTone.toggle()
        for edit in [changed, decoder, mask, lens, wb, tone, p] {
            try check(predict(edit, copyID) == nil, "stale edit accepted")
        }
        try check(predict(changed, copyID, adapt: true)?.reusesEstimate == false, "explicit adaptation")
        let mirror = try dir("batch-replay").appendingPathComponent(n)
        try fm.copyItem(at: raw, to: mirror)
        try sidecarBefore.write(to: SidecarStore.url(for: mirror))
        let batch = AppState()
        defer { batch.suspendPreviewWork() }
        batch.reloadStyleProfiles(in: profiles)
        await batch.batchApplyStyleProfile(prof, targets: [SyncTarget(mirror), SyncTarget(mirror, copyID: copyID)])
        let batchRead = try need(SidecarStore.read(for: mirror), "batch")
        try check(batch.jobFailures.count == 1 && batchRead.params == p && batchRead.snapshots.isEmpty &&
                  batchRead.virtualCopies.first?.params == estimate && batchRead.virtualCopies.first?.snapshots.count == 1 &&
                  batchRead.resume(for: copyID)?.history.estimate == good.proof?.estimate && batchRead.resume == nil,
                  "batch must apply to the correct copy only " + batch.status)
        let head = StyleProfileStore.file(prof.id, in: profiles)
        let originalProfile = try Data(contentsOf: head)
        try originalProfile.write(to: head, options: .atomic)
        try check(!fresh.commitStylePreview(good.params, proof: good.proof, message: "stale"), "archive changed")
        let afterReload = try need(predict(base, copyID), "reload")
        try Data(contentsOf: other).write(to: ref, options: .atomic)
        let batchURL = SidecarStore.existingURL(for: raw)
        let priorBatch = try Data(contentsOf: batchURL)
        try refused("changed target between batch analysis and locked write") {
            try AppState.commitBatchSidecarParams(estimate, for: SyncTarget(raw, copyID: copyID),
                                                  snapshotName: "Blocked", expectedParams: base,
                                                  styleProof: afterReload.proof)
        }
        try check(try Data(contentsOf: batchURL) == priorBatch, "stale batch wrote a snapshot")
        try check(!fresh.commitStylePreview(estimate, proof: afterReload.proof, message: "stale") &&
                  predict(base, copyID) == nil && fresh.params == base, "stale rendered file after archive")
        try refData.write(to: ref, options: .atomic)
        let expected = try need(predict(base, copyID), "new reference stamp")
        _ = try await pair(fresh, ref)
        try check(fresh.confirmStylePair(true), "before source replacement")
        let another = fixtures.appendingPathComponent(names[4])
        try Data(contentsOf: another).write(to: raw, options: .atomic)
        try check(!fresh.commitStylePair() && !fresh.commitStylePreview(estimate, proof: expected.proof, message: "stale") &&
                  predict(base, copyID) == nil && fresh.params == base, "same name replacement bypass")
        let after = try Data(contentsOf: sidecar)
        try check(sidecarBefore == after && originalProfile == (try Data(contentsOf: head)), "stale writes")
        try record("R02-version", ["before":sha(sidecarBefore), "after":sha(after), "editedMasterEV":p.exposure,
                                    "sourceReplacement":true, "referenceReplacement":true, "versionSwitch":true,
                                    "decoderCropMaskLensWBToneEV":7, "oldProfile":sha(originalProfile),
                                    "wrongVersionRefused":true, "explicitAdaptation":true, "batchVersion":true, "lateBatchRefused":true])
    }

    static func provenance() async throws {
        let folder = try dir("copies"), profiles = try dir("learned")
        let files = Array(names.prefix(3))
        try seed(folder, files: files)
        let s = try await open(folder, 6)
        defer { s.suspendPreviewWork() }
        var expected = [String: UUID](), digests = [String: String]()
        for (i, file) in files.enumerated() {
            let row = try need(s.items.firstIndex { $0.url.lastPathComponent == file && $0.virtualCopyID != nil }, "VC")
            try await focus(s, row)
            let item = s.items[row]
            let copy = try need(item.virtualCopyID, "copy ID")
            let ref = fixtures.appendingPathComponent(file + "-finished.jpg")
            let after = try await pair(s, ref)
            try check(!s.commitStylePair() && s.confirmStylePair(true), "explicit consent " + file)
            if i == 0 {
                let record = SidecarStore.existingURL(for: item.url)
                let bytes = try Data(contentsOf: record)
                let base = s.params
                try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
                let wrote = s.commitStylePair()
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
                try check(!wrote && s.params == base && s.stagedStylePair == after && s.currentEstimateReceipt == nil &&
                          (try Data(contentsOf: record)) == bytes, "write failure lost retry or granted provenance")
                s.workflowError = nil
            }
            try check(s.commitStylePair() && s.params == after, "commit to explicit copy " + file)
            if i == 1 {
                var manual = s.params
                manual.temperature += 2
                s.commit(manual)
            }
            try check(s.saveCurrent(), "save version")
            let sc = try need(SidecarStore.read(for: item.url), "written")
            let receipt = try need(sc.resume(for: copy)?.history.estimate, "receipt " + file)
            try check(sc.params == EditParams() && sc.resume == nil && sc.virtualCopies.first?.params == s.params &&
                      receipt.copyID == copy && receipt.referenceDigest == Data(try digest(ref)),
                      "source or version changed " + file)
            expected[file] = copy
            digests[file] = sha(try Data(contentsOf: SidecarStore.existingURL(for: item.url)))
        }
        s.reviewStyleFolder(folder, in: profiles)
        try await waitLearning(s)
        let review = try need(s.styleLearningReview, "missing review " + s.styleTrainingNote)
        try check(review.samples.count == 3 && review.awaitingSelection && review.selected.isEmpty, "copy review")
        for sample in review.samples {
            try check(sample.origin.copyID == expected[sample.url.lastPathComponent] &&
                      sample.origin.estimated == true && sample.origin.adjustedAfterEstimate ==
                      (sample.url.lastPathComponent == files[1]), "manual marker " + sample.url.lastPathComponent)
            s.selectStyleSample(sample)
        }
        s.learnSelectedStyleSamples()
        try await waitLearning(s)
        let profile = try need(PersonalStyleEngine.listProfiles(in: profiles).first, "learn " + s.styleTrainingNote)
        try check(profile.sampleCount == 3 && profile.confirmedPair == nil && profile.exemplars.allSatisfy {
            $0.origin?.copyID == expected[$0.fileName] && $0.origin?.estimated == true && $0.origin?.receipt != nil &&
                $0.origin?.adjustedAfterEstimate == ($0.fileName == files[1])
        }, "retained origins")
        let again = try StyleLearningScanner.scan(StyleLearningRequest(id: profile.id, appending: true,
                                               name: "again", folder: folder, directory: profiles, reviewAll: true))
        try check(again.samples.isEmpty && again.notices.filter { $0.reason == .duplicate }.count == 3, "reimport")
        let mixed = try dir("sidecars")
        var real = EditParams()
        real.exposure = 0.42
        for (i, name) in names.suffix(2).enumerated() {
            let source = mixed.appendingPathComponent(name)
            try fm.copyItem(at: fixtures.appendingPathComponent(name), to: source)
            if i == 0 { try SidecarStore.write(Sidecar(params: real), for: source) }
            else { try XMPSidecar.write(Sidecar(params: real), for: source) }
        }
        let existing = try StyleLearningScanner.scan(StyleLearningRequest(id: UUID(), appending: false,
                                              name: "mixed", folder: mixed, directory: profiles, reviewAll: true))
        try check(existing.samples.count == 2 && existing.samples.allSatisfy {
            $0.origin.estimated == nil && $0.origin.receipt == nil && $0.origin.adjustedAfterEstimate == nil
        }, "unknown must stay unknown")
        var old = profile
        old.id = UUID()
        old.exemplars[0].origin = nil
        var legacy = try need(JSONSerialization.jsonObject(with: StyleProfileStore.encode(old)) as? [String: Any], "legacy")
        legacy.removeValue(forKey: "formatVersion")
        try StyleProfileStore.commit(id: old.id, data: JSONSerialization.data(withJSONObject: legacy), replacing: nil, in: profiles)
        let loaded = try StyleProfileStore.snapshot(old.id, in: profiles)
        try check(loaded.profile.exemplars[0].origin == nil, "old sample relabelled")
        for file in files {
            let json = SidecarStore.existingURL(for: folder.appendingPathComponent(file))
            try check(sha(try Data(contentsOf: json)) == digests[file], "relearning wrote source")
        }
        try record("R03-origin", ["versions":expected.mapValues { $0.uuidString }, "unchangedSidecars":digests,
                                  "estimated":3, "manuallyAdjusted":1, "duplicatesSkipped":3, "legacyUnknown":true,
                                  "jsonAndXMPUnknown":2, "learnedArchive":sha(try StyleProfileStore.snapshot(profile.id, in: profiles).data)])
    }
    static func digest(_ url: URL) throws -> Data {
        var cache = PhotoDigestCache()
        return try cache.digest(for: url, stamp: need(PhotoSourceStamp.capture(url), "digest"), shouldCancel: nil)
    }
}
