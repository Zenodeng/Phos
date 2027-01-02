import AppKit
@testable import InteractionKit

extension Phos524Test {
    static func auto(_ phase: String) async throws {
        let strength = phase.contains("45") ? 0.45 : 1.0
        let write = phase.hasSuffix("-write")
        let manual = phase.contains("manual")
        let rule = phase.contains("rule")
        let group = String(phase.split(separator: "-").dropLast().joined(separator: "-"))
        let folder = try dir(group)
        let files = manual || rule ? [names[0]] : names
        if write { try seed(folder, files: files, edited: manual) }
        let s = try await open(folder, files.count * 2)
        defer { s.suspendPreviewWork() }
        for i in s.items.indices {
            try await focus(s, i)
            let item = s.items[i], id = group + "-" + key(item)
            let initial = s.params
            let control = { s.neuralAutoTarget != nil || s.autoSolution != nil }
            if write {
                try check(!control(), "legacy record must not invent a baseline " + id)
                let neutral = try export(s, initial, id + "-base")
                for _ in 0..<2 {
                    s.runAutoTone(forcedScene: rule ? .other : nil)
                    try await settled(s, i)
                    try check(control() && (rule ? s.autoSolution != nil : s.neuralAutoTarget != nil),
                              "missing auto control " + id + " " + s.status)
                }
                if strength != 1 { s.setAutoStrength(strength, persist: true); try await settled(s, i) }
                if manual {
                    var changed = s.params
                    changed.exposure += 0.125
                    changed.masks.append(brush())
                    changed.cropX = 0.02
                    changed.cropW = 0.96
                    s.commit(changed)
                    try await settled(s, i)
                }
                let expected = s.params
                try check(expected != initial && s.autoStrength == strength && s.saveCurrent(), "persist " + id)
                let sc = try need(SidecarStore.read(for: item.url), "sidecar " + id)
                let state = try need(sc.resume(for: item.virtualCopyID), "missing state " + id)
                try check(state.restored(for: PhotoSourceStamp.capture(item.url), copy: item.virtualCopyID, params: expected) != nil,
                          "saved invalid state " + id)
                for step in [state.history.neuralAutoBaseline, state.history.neuralAutoTarget,
                             state.history.neuralAutoLastApplied].compactMap({ $0 }) {
                    try check(step.retouchSpots.isEmpty && step.masks.allSatisfy {
                        NeuralAestheticEngine.aiLocalMaskIDs.contains($0.id)
                    }, "manual strokes duplicated in saved baseline")
                }
                var changed = expected
                changed.contrast += 0.01
                try check(state.restored(for: state.source, copy: item.virtualCopyID, params: changed) == nil &&
                          state.restored(for: state.source, copy: UUID(), params: expected) == nil &&
                          state.restored(for: nil, copy: item.virtualCopyID, params: expected) == nil,
                          "stale/moved baseline " + id)
                let rgb = try export(s, expected, id + "-preview")
                let before = Saved(writer: getpid(), base: initial, expected: expected, baseRGB: neutral,
                                   previewRGB: rgb, profile: nil, copyID: item.virtualCopyID, strength: strength)
                try encoder.encode(before).write(to: saved(id), options: .atomic)
                print("SAVED", id, strength, rgb)
                fflush(stdout)
            } else {
                let before = try read(id)
                try check(control() && s.autoStrength == before.strength && initial == before.expected &&
                          before.copyID == item.virtualCopyID, "lost cold control or params " + id)
                let opened = try export(s, initial, id + "-open")
                try check(opened == before.previewRGB, "cold pixels " + id)
                s.setAutoStrength(0, persist: true)
                try await settled(s, i)
                let zero = s.params
                let zeroRGB = try export(s, zero, id + "-zero")
                try encoder.encode(zero).write(to: saved(id + "-zero"))
                try check(control() && s.autoStrength == 0, "control unavailable at zero " + id)
                if manual {
                    try check(abs(zero.exposure - before.base.exposure - 0.125) < 0.000001 &&
                              zero.cropX == 0.02 && zero.cropW == 0.96 &&
                              zero.masks.contains(before.expected.masks.last!) &&
                              before.base.masks.allSatisfy { zero.masks.contains($0) }, "manual changes lost " + id)
                } else {
                    try check(zero == before.base && zeroRGB == before.baseRGB, "zero does not restore base " + id)
                }
                s.setAutoStrength(strength, persist: true)
                try await settled(s, i)
                let reapplied = try export(s, s.params, id + "-restored")
                try encoder.encode(s.params).write(to: saved(id + "-restored"))
                try check(s.params == before.expected && reapplied == before.previewRGB &&
                          s.autoStrength == strength && s.saveCurrent(), "restore " + id)
                try record("R05-" + id, ["strength": strength, "writer": before.writer, "reader": getpid(),
                                         "control": true, "zero": zeroRGB, "baseline": before.baseRGB,
                                         "saved": before.previewRGB, "opened": opened, "restored": reapplied,
                                         "manual": manual, "masks": s.params.masks.count, "rule": rule])
            }
        }
    }
}
