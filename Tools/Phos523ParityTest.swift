import AppKit
import CoreImage
import Foundation
@testable import InteractionKit

extension Phos523Test {
    static func parity() async throws {
        let profiles = try await trainingProfiles()
        for profile in profiles {
            for strength in [0.45, 1.0] {
                try await parityRun(profile, strength: strength)
            }
        }
    }

    static func parityRun(_ profile: PersonalStyleProfile, strength: Double) async throws {
        let prefix = "\(profile.sampleCount)-\(strength)"
        let a = try dir(prefix + "/single")
        let b = try dir(prefix + "/batch")
        let output = try dir(prefix + "/export")
        let master = EditParams()
        var variant = edit(0.12)
        variant.temperature = 4
        variant.cropX = 0.05
        variant.cropW = 0.9
        var copyIDs = [String: UUID]()
        for file in names {
            let copy = VirtualCopy(name: "Warm", params: variant)
            copyIDs[file] = copy.id
            for folder in [a, b] {
                let url = try copyRaw(folder, file)
                try SidecarStore.write(Sidecar(params: master, virtualCopies: [copy]), for: url)
            }
        }
        func key(_ file: String, _ copy: UUID?) -> String { file + (copy == nil ? "-main" : "-copy") }
        func log(_ text: String) { print(prefix, text); fflush(stdout) }
        let single = try await open(a, count: names.count * 2)
        var applied = [String: EditParams]()
        var before = [String: EditParams]()
        defer { single.suspendPreviewWork() }
        for i in single.items.indices {
            try await focus(single, i)
            let item = single.items[i]
            let id = key(item.url.lastPathComponent, item.virtualCopyID)
            let original = single.params
            guard original == (item.virtualCopyID == nil ? master : variant) else {
                throw Failure(reason: "unexpected starting settings " + id)
            }
            before[id] = original
            let result = try need(single.applyStyleProfileToCurrent(profile, strength: strength), "single style " + id)
            let warm = try need(PersonalStyleEngine.apply(profile: profile, toFile: item.url, base: original,
                                                          strength: strength), "warm preview")
            guard result.params == single.params, single.saveCurrent(), result.params == warm.params,
                  AppState.referenceParameters(item.url, copyID: item.virtualCopyID) == result.params else {
                throw Failure(reason: "single, live preview, saved settings diverged " + id)
            }
            applied[id] = result.params
            log("single and warm preview \(id) EV \(result.params.exposure)")
        }
        single.suspendPreviewWork()
        let batch = try await open(b, count: names.count * 2)
        defer { batch.suspendPreviewWork() }
        // Browser has loaded the selected photo only. Other originals/copies
        // have cold editor state and may still be waiting for EXIF discovery.
        let targets = batch.aiBatchTargets()
        try check(applied.count == 12 && targets.count == 12, "F14 \(prefix) all master and copy targets")
        batch.startBatchApplyStyleProfile(profile, targets: targets, strength: strength)
        let task = try need(batch.batchTask, "batch \(prefix)")
        await task.value
        try check(idle(batch) && batch.jobFailures.isEmpty, "F14 \(prefix) complete batch without failures")
        batch.suspendPreviewWork()
        let reopened = try await open(b, count: names.count * 2)
        defer { reopened.suspendPreviewWork() }
        for i in reopened.items.indices {
            try await focus(reopened, i)
            let item = reopened.items[i]
            let file = item.url.lastPathComponent
            let id = key(file, item.virtualCopyID)
            let expected = try need(applied[id], "missing single \(id)")
            let record = try need(SidecarStore.read(for: item.url), "no record " + id)
            let params: EditParams
            let snapshots: [EditSnapshot]
            if let copy = item.virtualCopyID {
                guard copyIDs[file] == copy, let vc = record.virtualCopies.first(where: { $0.id == copy })
                else { throw Failure(reason: "wrong copy id " + id) }
                params = vc.params
                snapshots = vc.snapshots
            } else { params = record.params; snapshots = record.snapshots }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            for (kind, value) in [("single", expected), ("batch", params), ("reopen", reopened.params)] {
                try encoder.encode(value).write(to: output.appendingPathComponent(id + "-" + kind + ".json"))
            }
            try check(expected == params && params == reopened.params && snapshots.count == 1 &&
                      snapshots.first?.params == before[id], "F14 \(prefix) \(id) all parameters, readback and snapshot equal")
            let one = output.appendingPathComponent(id + "-single.jpg")
            let many = output.appendingPathComponent(id + "-batch.jpg")
            try export(a.appendingPathComponent(file), expected, to: one)
            try export(item.url, params, to: many)
            let difference = try error(one, many)
            try check(difference == 0, "F14 \(prefix) \(id) exported JPEG RGB pixels identical, MAE \(difference)")
        }
    }
}
