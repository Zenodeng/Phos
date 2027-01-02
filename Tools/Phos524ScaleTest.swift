import AppKit
import CoreImage
@testable import InteractionKit

extension Phos524Test {
    static func scaleLearning() async throws {
        typealias C = StyleCollection
        let profiles = try dir("scale-profiles")
        let started = Date()
        var results = [[String:Any]]()
        for count in [3,24,72,6] {
            let raw = count == 6
            let before = raw ? names.map { fixtures.appendingPathComponent($0) } : group(count, "a")
            let after = raw ? names.map { fixtures.appendingPathComponent($0 + "-finished.jpg") } : group(count, "b")
            let t0 = Date()
            let request = C.Input(exports: after, originals: before, mode: .pairs, directory: profiles,
                                  name: raw ? "RAW" : "\(count) pairs")
            var batch = try await Task.detached { try C.scan(request) }.value
            let scan = Date().timeIntervalSince(t0)
            try check(batch.selectedCount == 0 && batch.rows.count == count && batch.sources.count == count,
                      "index \(count) \(batch.rejected.map { $0.url.lastPathComponent })")
            let proposed = batch.rows.filter { $0.suggested?.clear == true }.count
            // Test fixture labels stand in for the photographer's confirmation.
            // Never use suggestions to synthesize user intent in production.
            for k in before.indices {
                let source = try need(batch.sources.first { $0.asset.url == before[k] }, "original")
                let row = try need(batch.rows.first { $0.file.url == after[k] }, "print")
                batch.chooseSource(source, for: row.id)
                try batch.include(row.id, true)
            }
            let staged = try await batch.prepare()
            let draft = try need(staged.draft, staged.message)
            try check(draft.added == count && draft.failures == 0 && draft.count == count &&
                      staged.rows.allSatisfy { row in
                          guard let solved = row.solved else { return false }
                          return solved.after < solved.before && solved.source.unchanged && solved.reference.unchanged
                      }, "training \(count) \(staged.rows.compactMap(\.failure))")
            let p = try staged.publish()
            let query = fixtures.appendingPathComponent("A-test-000-a.jpg")
            let predicted = try need(PersonalStyleEngine.apply(profile: p, toFile: query, base: EditParams(),
                                     strength: 1, directory: profiles, requireArchive: true), "held-out prediction")
            try check(!predicted.reusesEstimate && predicted.proof?.estimate == nil && predicted.params != EditParams(),
                      "no exactness for new photos")
            let elapsed = Date().timeIntervalSince(t0)
            print("PASS collection", count, "pairs", "raw", raw, "suggestions", proposed, "scan", scan, "seconds", elapsed)
            fflush(stdout)
            results.append(["count": count, "raw": raw, "suggestions": proposed, "solved": draft.added,
                            "scan": scan, "seconds": elapsed, "saved": p.sampleCount])
        }
        try check(StyleProfileStore.inventory(in: profiles).profiles.count == 4, "one profile per set")
        try record("M04-series", ["elapsed": Date().timeIntervalSince(started), "runs":results, "saves":4])
    }

    static func referenceScale() async throws {
        typealias C = StyleCollection
        let store = try dir("scale-ref")
        let sorted = try fm.contentsOfDirectory(at: fixtures, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasSuffix("-b.jpg") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let input = sorted + group(72,"a")
        let start = Date()
        let request = C.Input(exports: input, directory: store, name: "full capacity")
        var review = try await Task.detached { try C.scan(request) }.value
        let scanned = Date().timeIntervalSince(start)
        let chosen = Array(review.rows.filter { !$0.isMono && !$0.nearDuplicate }.prefix(501))
        try check(chosen.count == 501 && input.count == 528, "need 501 distinct color inputs \(review.rows.count)")
        review.selectGroup(nil)
        for row in chosen { try review.include(row.id, true) }
        try check(!review.canPrepare && review.selectedCount == 501 && review.remaining == 500, "501 cannot be saved")
        try mustReject("501") { try review.validate() }
        try review.include(chosen[500].id, false)
        try review.include(chosen[499].id, false)
        let saved = try await review.prepare()
        let p = try saved.publish()
        let startAppend = Date()
        try check(p.sampleCount == 499, "499 not retained")
        var next = try C.scan(.init(exports: [chosen[499].file.url, chosen[500].file.url], destination: p.id,
                                    directory: store, name: "overflow"))
        try check(next.remaining == 1 && next.selectedCount == 2 && !next.canPrepare, "full append guard")
        try mustReject("append beyond capacity") { try next.validate() }
        try next.include(next.rows[1].id, false)
        let ready = try await next.prepare()
        let full = try ready.publish()
        try check(full.id == p.id && full.sampleCount == 500 &&
                  Array(full.finishedStyle!.samples.prefix(499)) == p.finishedStyle!.samples, "old samples retained")
        let head = try StyleProfileStore.snapshot(p.id, in: store)
        let more = try C.scan(.init(exports: [next.rows[1].file.url], destination: p.id, directory: store, name: "full"))
        try check(!more.canPrepare && more.remaining == 0 && head.profile == full, "no eviction")
        let size = head.data.count
        let elapsed = Date().timeIntervalSince(start)
        try record("M08-capacity", ["inputs":input.count,"scanSeconds":scanned,"totalSeconds":elapsed,
                    "appendSeconds":Date().timeIntervalSince(startAppend), "samples":500, "originalKept":499,
                    "overLimitRefused":true, "archiveBytes":size])
    }
}
