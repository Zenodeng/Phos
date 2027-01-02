import AppKit
import CryptoKit
import CoreImage
@testable import InteractionKit

extension Phos524Test {
    static func mustReject(_ label: String, _ block: () throws -> Void) throws {
        do { try block() } catch { return }
        throw Failure(reason: "unexpected success " + label)
    }

    static func referenceGuards() async throws {
        typealias C = StyleCollection
        let src = try dir("mixed-inputs"), store = try dir("mixed-archives")
        let colors = try copies(group(6, "b"), in: src)
        let mono = try dir("mono")
        for (i, file) in colors.prefix(3).enumerated() {
            let image = try need(Engine.decode(file), "decode").applyingFilter("CIColorControls", parameters: ["inputSaturation": 0.0])
            try Engine.ctx.writePNGRepresentation(of: image, to: mono.appendingPathComponent("BW\(i).png"),
                                                   format: .RGBA8, colorSpace: Engine.srgb)
        }
        let blank = CIImage(color: CIColor.black).cropped(to: CGRect(x: 0, y: 0, width: 128, height: 128))
        try Engine.ctx.writePNGRepresentation(of: blank, to: src.appendingPathComponent("flat.png"),
                                               format: .RGBA8, colorSpace: Engine.srgb)
        try Data("not a jpg".utf8).write(to: src.appendingPathComponent("broken.jpg"))
        _ = try clone(colors[0], src, "zCopy.jpg")
        let image = try need(Engine.decode(colors[1]), "recompress")
        try Engine.ctx.writeJPEGRepresentation(of: image, to: src.appendingPathComponent("zReencoded.jpg"),
                                                colorSpace: Engine.srgb, options: [:])
        let stamp = try fingerprint(src)
        var mixed = try C.scan(.init(exports: [src, mono, fixtures.appendingPathComponent(names[0])],
                                     directory: store, name: "mix"))
        for code in [C.Issue.flat, .unreadable, .duplicate, .raw] {
            try check(mixed.rejected.contains(where: { $0.issue == code }), "missing \(code) rejection")
        }
        try check(mixed.rows.filter(\.isMono).count == 3 && mixed.rows.contains(where: { $0.nearDuplicate && !$0.included })
                  && mixed.included.allSatisfy { !$0.isMono }, "mixed and recompression")
        let bw = try need(mixed.rows.first(where: \.isMono), "mono")
        try mustReject("mix color and mono") { try mixed.include(bw.id, true) }
        mixed.selectGroup(true)
        try check(mixed.selectedCount == 3 && mixed.included.allSatisfy { $0.isMono && !$0.nearDuplicate },
                  "select monochrome independently of color versions")
        let black = try await mixed.prepare()
        let candidate = try need(black.draft?.prepared.profile, "BW")
        let query = try need(Engine.decode(colors[4]), "held out")
        var base = EditParams()
        base.cropX = 0.1; base.cropW = 0.8; base.masks = [brush()]
        base.gradeHigh = ColorGrade(hue: 124, sat: 30)
        base.lumaCurve = ToneCurve(points: [[0,0],[0.5,0.41],[1,1]])
        let matched = PersonalStyleEngine.apply(profile: candidate, to: query, base: base)
        let zero = PersonalStyleEngine.apply(profile: candidate, to: query, base: base, strength: 0)
        let half = PersonalStyleEngine.apply(profile: candidate, to: query, base: base, strength: 0.5)
        try check(matched.params.mono && matched.params.saturation == -100 && zero.params == base &&
                  half.params.saturation == -50 && !half.params.mono && half.params.cropW == base.cropW &&
                  matched.params.masks == base.masks && matched.params.gradeHigh == base.gradeHigh &&
                  matched.params.lumaCurve == base.lumaCurve, "BW interpolation and local edits")
        var pair = try C.scan(.init(exports: Array(colors.prefix(2)), directory: store, name: "two"))
        let source = try need(pair.rows.first, "source")
        try pair.include(source.id, false)
        try check(!pair.canPrepare, "minimum two")
        try mustReject("one distinct photo") { try pair.validate() }
        try pair.include(source.id, true)
        let first = try await pair.prepare()
        let prof = try need(first.draft?.prepared.profile, "two photos")
        var reordered = prof
        reordered.finishedStyle = FinishedStyle(samples: Array(prof.finishedStyle!.samples.reversed()))
        let a = PersonalStyleEngine.apply(profile: prof, to: query, base: base)
        let b = PersonalStyleEngine.apply(profile: reordered, to: query, base: base)
        try check(a.params == b.params && a.params != base && a.params.masks == base.masks &&
                  a.params.lumaCurve == base.lumaCurve && a.params.gradeHigh == base.gradeHigh &&
                  a.params.cropW == base.cropW && a.params.cropX == base.cropX, "order and manual corrections")
        reordered.finishedStyle?.autoFirst = true
        let protected = PersonalStyleEngine.apply(profile: reordered, to: query, base: base)
        let automatic = PersonalStyleEngine.apply(profile: reordered, to: query, base: EditParams())
        try check(!protected.usedAutomaticBase && protected.params == a.params && automatic.usedAutomaticBase,
                  "auto must not override edits")
        var different = try C.scan(.init(exports: [colors[0], colors[2]], directory: store, name: "alternate"))
        different = try await different.prepare()
        let alt = try need(different.draft?.prepared.profile, "alternate")
        let c = PersonalStyleEngine.apply(profile: alt, to: query, base: base)
        try check(a.params != c.params, "second photo must affect profile")
        var corrupt = prof
        corrupt.finishedStyle = FinishedStyle(samples: [prof.finishedStyle!.samples[0], prof.finishedStyle!.samples[0]])
        try mustReject("duplicate archive") {
            _ = try StyleProfileStore.Prepared(StyleProfileStore.encode(corrupt), id: corrupt.id)
        }
        corrupt = prof
        corrupt.finishedStyle?.version = 999
        do {
            _ = try StyleProfileStore.Prepared(StyleProfileStore.encode(corrupt), id: corrupt.id)
            throw Failure(reason: "future reference schema")
        } catch StyleProfileStore.Failure.newer {}
        try check((try fingerprint(src)) == stamp && (try fingerprint(store)).isEmpty, "no writes during prep")
        let published = try first.publish()
        let old = try StyleProfileStore.snapshot(published.id, in: store)
        var append = try C.scan(.init(exports: Array(colors.prefix(4)), destination: published.id,
                                      directory: store, name: "append"))
        try check(append.rows.filter(\.oldSample).count == 2 && append.selectedCount == 2, "prior references")
        let prepared = try await append.prepare()
        let changed = try prepared.publish()
        let current = try StyleProfileStore.snapshot(changed.id, in: store)
        try check(changed.id == published.id && changed.sampleCount == 4 && changed.name == published.name &&
                  current.profile == changed && old.profile.sampleCount == 2, "safe append")
        let backup = try need(StyleProfileStore.lastReadable(changed.id, in: store), "backup")
        try check(backup.samples.count == 2 && backup.count == 2 && (try Data(contentsOf: backup.url)) == old.data,
                  "recoverable sample manifest")
        try mustReject("racing commit") { _ = try prepared.publish() }
        let duplicate = try C.scan(.init(exports: Array(colors.prefix(4)), destination: published.id,
                                         directory: store, name: "duplicate"))
        try check(!duplicate.canPrepare && duplicate.selectedCount == 0, "duplicate-only append")
        try mustReject("no-op") { try duplicate.validate() }
        try mustReject("mix photos with parameter samples") {
            _ = try C.scan(.init(exports: [], mode: .pairs, destination: published.id, directory: store, name: "wrong"))
        }
        try check(try StyleProfileStore.snapshot(changed.id, in: store).stamp == current.stamp, "timestamp changed")
        append = try C.scan(.init(destination: changed.id, directory: store, name: "manage"))
        append.removeSample(try need(changed.finishedStyle?.samples.first?.id, "sample id"))
        let removal = try await append.prepare()
        let shrunk = try removal.publish()
        try check(shrunk.sampleCount == 3 && shrunk.id == changed.id, "remove and recalculate")
        let second = AppState()
        defer { second.suspendPreviewWork() }
        second.reloadStyleProfiles(in: store)
        try check(second.restoreStyleProfile(shrunk.id, in: store) && second.styleProfiles.first == changed,
                  "undo removal after reload")
        let next = try C.scan(.init(exports: [colors[4]], destination: shrunk.id, directory: store, name: "stale"))
        let stale = try await next.prepare()
        let before = try StyleProfileStore.snapshot(shrunk.id, in: store)
        try Data(contentsOf: colors[5]).write(to: colors[4], options: .atomic)
        try mustReject("same-name replacement") { _ = try stale.publish() }
        try check(try StyleProfileStore.snapshot(shrunk.id, in: store).stamp == before.stamp, "stale write")
        try record("M05-archive", ["minimum":2, "published":2,"append":4,"remove":3,"undo":4,
            "secondPhotoMatters": true,"orderInvariant":true,"mono":3,"sameNameRefused":true,
            "failedReads":mixed.rejected.count,"priorDuplicates":duplicate.rows.count,"legacyUnmixed":true])
    }
}
