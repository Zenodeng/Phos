import AppKit
import CoreImage
import Foundation
@testable import InteractionKit

/// Run only with a fresh local home and copies of the public RAW fixtures.
@main @MainActor
struct Phos523Test {
    static let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    static let raw = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
    static let fm = FileManager.default
    static var passed = 0
    static let names = ["2414.ARW", "2783.RAF", "3582.NEF", "4662.CR3", "6735.ARW", "6736.ARW"]
    struct Failure: Error { let reason: String }

    static func check(_ result: Bool, _ description: String) throws {
        guard result else { throw Failure(reason: description) }
        passed += 1
        print("PASS:", description)
        fflush(stdout)
    }
    static func need<T>(_ result: T?, _ description: String) throws -> T {
        guard let result else { throw Failure(reason: description) }
        return result
    }
    static func dir(_ relative: String) throws -> URL {
        let url = root.appendingPathComponent(relative, isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    static func edit(_ ev: Double) -> EditParams {
        var p = EditParams()
        p.exposure = ev
        return p
    }
    @discardableResult
    static func jpg(_ directory: URL, _ name: String = "Frame.jpg", _ index: Int = 0, ev: Double? = nil) throws -> URL {
        let url = directory.appendingPathComponent(name)
        let w = 176, h = 128
        var pixels = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let offset = (y * w + x) * 4
                pixels[offset] = UInt8((x + index * 13) % 232)
                pixels[offset + 1] = UInt8((y + x / 3 + index * 31) % 210)
                pixels[offset + 2] = UInt8((x + y + index * 5) % 243)
            }
        }
        let image = CIImage(bitmapData: Data(pixels), bytesPerRow: w * 4, size: CGSize(width: w, height: h),
                            format: .RGBA8, colorSpace: Engine.srgb)
        try Engine.ctx.writeJPEGRepresentation(of: image, to: url, colorSpace: Engine.srgb)
        if let ev { try SidecarStore.write(Sidecar(params: edit(ev)), for: url) }
        return url
    }
    static func copyRaw(_ directory: URL, _ filename: String = "2414.ARW", as name: String? = nil) throws -> URL {
        let to = directory.appendingPathComponent(name ?? filename)
        try fm.copyItem(at: raw.appendingPathComponent(filename), to: to)
        return to
    }
    static func wait(_ message: String, seconds: Double = 120, _ ready: () -> Bool) async throws {
        let until = Date().addingTimeInterval(seconds)
        while !ready() && Date() < until { try await Task.sleep(nanoseconds: 20_000_000) }
        if !ready() { throw Failure(reason: "timeout " + message) }
    }
    static func settle(_ s: AppState) async throws {
        try await wait("style operation", seconds: 900) { !s.styleTrainingRunning && s.styleTrainingTask == nil }
    }
    static func reviewed(_ s: AppState, _ from: URL, _ profiles: URL,
                         to id: UUID? = nil) async throws -> StyleLearningReview {
        if let id { s.appendToStyleProfile(id, fromFolder: from, in: profiles) }
        else { s.trainStyleProfile(name: from.lastPathComponent, fromFolder: from, in: profiles) }
        try await settle(s)
        return try need(s.styleLearningReview, from.lastPathComponent + " " + s.styleTrainingNote)
    }
    static func main() async {
        do {
            guard root.path.contains("Phos523"), fm.homeDirectoryForCurrentUser.path.contains("Phos523"),
                  !fm.fileExists(atPath: root.path) else { throw Failure(reason: "need an isolated fresh home and directory") }
            _ = NSApplication.shared
            let phase = CommandLine.arguments[3]
            switch phase {
            case "records": try await records()
            case "batch": try await batch()
            case "parity": try await parity()
            case "pairs": try await pairs()
            case "writes": try await writes()
            case "limits": try await limits()
            default: throw Failure(reason: phase)
            }
            print("Phos 5.2.3 \(phase) complete: \(passed) passed, 0 failed")
        } catch {
            print("FAIL:", error)
            Darwin.exit(1)
        }
    }
}

extension Phos523Test {
    static func records() async throws {
        let s = AppState(), p = try dir("profiles")
        defer { s.suspendPreviewWork() }
        for code in ["zh-Hans", "en"] {
            AppLanguage.shared.select(code)
            let help = [StylePicker.create.instructions, StylePicker.original.instructions,
                        StylePicker.reference.instructions, StylePicker.append(UUID()).instructions]
            try check(help[0].contains("XMP") && help[0].contains("Phos JSON") &&
                      help[0].contains(code == "en" ? "Match Export" : "成片反解") &&
                      help[1].contains(code == "en" ? "original" : "原图") && help[2].contains("JPG") &&
                      help[3].contains(code == "en" ? "Duplicates" : "重复"),
                      "F16 localized picker guidance " + code)
            let full = CocoaError(.fileWriteOutOfSpace, userInfo: [NSFilePathErrorKey: "/private/opaque-profile-id.json"])
            let wrapped = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError,
                                  userInfo: [NSUnderlyingErrorKey: POSIXError(.ENOSPC)])
            let disk = StyleProfileStore.recoveryMessage(for: full)
            try check(disk == (code == "en" ? "The disk is full. Free up space and try again." : "磁盘空间不足。请腾出空间后重试。")
                      && StyleProfileStore.recoveryMessage(for: wrapped) == disk
                      && StyleProfileStore.recoveryMessage(for: POSIXError(.EDQUOT)) == disk,
                      "F10 localized disk-full and quota guidance without internal filenames " + code)
            let permission = StyleProfileStore.recoveryMessage(for: CocoaError(.fileWriteNoPermission))
            try check(permission.contains(code == "en" ? "read-only" : "只读") &&
                      permission == StyleProfileStore.recoveryMessage(for: POSIXError(.EROFS)) &&
                      permission == StyleProfileStore.recoveryMessage(for: CocoaError(.fileReadNoPermission)) &&
                      permission == StyleProfileStore.recoveryMessage(for: POSIXError(.EACCES)),
                      "F16 localized profile permission and read-only volume guidance " + code)
            let fallback = StyleProfileStore.recoveryMessage(for: CocoaError(.fileWriteUnknown))
            let changed = StyleProfileStore.Failure.changed
            try check(fallback.contains(code == "en" ? "storage location" : "存储位置") &&
                      StyleProfileStore.recoveryMessage(for: changed) == changed.localizedDescription &&
                      fallback != changed.localizedDescription,
                      "F10 generic storage hint preserves specific stale-profile guidance " + code)
        }
        AppLanguage.shared.select("zh-Hans")
        let loose = try dir("photos")
        let first = try jpg(loose)
        var r = try await reviewed(s, loose, p)
        try check(r.photos == [first] && r.jpegCount == 1 && r.samples.isEmpty && r.references == [first]
                  && r.notices.first?.reason == .noRecord && s.styleTrainingNote.contains("JPG"),
                  "F01 one rendered JPEG, actionable real reference, no invented record")
        try jpg(loose, "Second.jpg", 1)
        let third = try jpg(loose, "Third.jpg", 2)
        r = try await reviewed(s, loose, p)
        try check(r.jpegCount == 3 && r.references.count == 3 && r.references[2] == third && r.samples.isEmpty,
                  "F01 three JPEGs keep distinct selectable URLs")
        s.useStyleExportAsReference(third)
        try check(s.nativeAITab == .colorMatch && s.nativeAIRefURL == third && s.nativeAIRefIsExport &&
                  s.nativeAIRefCopyID == nil && s.nativeAIDraft.matchResult == nil, "F01 selected export starts single-photo matching")
        s.setNativeAIReferenceImage(nil, copyID: nil)
        try check(!s.nativeAIRefIsExport && s.nativeAIRefURL == nil, "F15 clearing a reference also clears its input mode")
        try fm.moveItem(at: third, to: loose.appendingPathComponent("moved.jpg"))
        s.nativeAITab = .styleProfile
        try check(!s.useStyleExportAsReference(third) && s.nativeAITab == .styleProfile &&
                  s.nativeAIRefURL == nil && s.styleLearningReview == nil && !s.styleTrainingNote.isEmpty,
                  "F01 moved reference has a visible error and cannot open an earlier target")
        let unpaired = try dir("unpaired")
        _ = try copyRaw(unpaired, as: "Frame.ARW")
        let onlyRaw = try await reviewed(s, unpaired, p)
        try check(onlyRaw.samples.isEmpty && onlyRaw.summary.contains("XMP") &&
                  onlyRaw.summary.contains("成片反解"), "F04 RAW alone offers two next steps")
        let sameName = try jpg(unpaired)
        let mixedPair = try await reviewed(s, unpaired, p)
        try check(mixedPair.samples.isEmpty && mixedPair.photos.count == 2 && mixedPair.references == [sameName] &&
                  mixedPair.summary.contains("同一画面") && mixedPair.summary.contains("成片反解"),
                  "F02 adding a same-name RAW explains manual matching without inferring a pair")
        for mode in ["json", "xmp", "conflict"] {
            let folder = try dir(mode)
            let url = try jpg(folder)
            if mode != "xmp" { try SidecarStore.write(Sidecar(params: edit(0.55)), for: url) }
            if mode != "json" { try XMPSidecar.write(Sidecar(params: edit(-0.45)), for: url) }
            r = try await reviewed(s, folder, p)
            let saved = try StyleProfileStore.snapshot(r.request.id, in: p).profile
            try check(saved.sampleCount == 1 && saved.exemplars.first?.params.exposure == (mode == "xmp" ? -0.45 : 0.55)
                      && r.notices.filter { $0.reason == .conflict }.count == (mode == "conflict" ? 1 : 0),
                      "F03 JPEG as source, " + mode + ", one record, JSON wins explicitly")
        }
        s.reviewStyleFolder(try dir("json"), in: p)
        try await settle(s)
        let preview = try need(s.styleLearningReview, "manual review")
        try check(preview.awaitingSelection && preview.selected.count == 1 &&
                  !fm.fileExists(atPath: StyleProfileStore.file(preview.request.id, in: p).path),
                  "F03 interactive scan shows eligible versions before creating an archive")
        s.styleLearningReview?.request.name = "Reviewed"
        s.learnSelectedStyleSamples()
        try await settle(s)
        let confirmed = try StyleProfileStore.snapshot(preview.request.id, in: p)
        try check(confirmed.profile.name == "Reviewed" && confirmed.profile.sampleCount == 1,
                  "F03 selected name and version are committed together")
        let empty = try dir("empty")
        r = try await reviewed(s, empty, p)
        try check(r.photos.isEmpty && r.notices.first?.reason == .empty, "F04 empty folder")
        let blocked = try dir("blocked")
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: blocked.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: blocked.path) }
        r = try await reviewed(s, blocked, p)
        try check(r.notices.first?.reason == .inaccessible, "F04 no folder access distinguished from empty")
        let mixed = try dir("mixed")
        try jpg(mixed, "good.jpg", 2, ev: 0.55)
        try jpg(mixed, "none.jpg", 1)
        try SidecarStore.write(Sidecar(params: EditParams(), rating: 5), for: jpg(mixed, "star.jpg"))
        try SidecarStore.write(Sidecar(params: EditParams()), for: jpg(mixed, "default.jpg"))
        var crop = EditParams()
        crop.cropW = 0.75
        try SidecarStore.write(Sidecar(params: crop), for: jpg(mixed, "crop.jpg"))
        try Data("{".utf8).write(to: SidecarStore.url(for: jpg(mixed, "badJson.jpg")))
        try Data("<x>".utf8).write(to: XMPSidecar.url(for: jpg(mixed, "badXmp.jpg")))
        let broken = try jpg(mixed, "broken.jpg", 3, ev: -0.3)
        try Data("broken".utf8).write(to: broken)
        r = try await reviewed(s, mixed, p)
        let expected: Set<StyleLearningReview.Reason> = [.noRecord, .rating, .crop, .defaultValues, .invalidJSON,
                                                         .invalidXMP, .unreadablePhoto]
        try check(r.added == 1 && r.photos.count == 8 && Set(r.notices.map(\.reason)) == expected
                  && Set(r.notices.map(\.url)).count == 7 && !r.references.contains(broken),
                  "F04 mixed folder adds only valid JPEG and traces seven skipped/failed files")
        s.folder = loose
        try check(s.styleTrainingNote.isEmpty && s.styleLearningReview == nil, "F04 folder change invalidates the message and list")
        let copies = try dir("copies")
        let url = try jpg(copies)
        let a = VirtualCopy(name: "Warm", params: edit(0.4)), b = VirtualCopy(name: "Cool", params: edit(-0.4))
        try SidecarStore.write(Sidecar(params: EditParams(), virtualCopies: [a, b]), for: url)
        r = try await reviewed(s, copies, p)
        try check(r.awaitingSelection && r.selected.isEmpty && r.samples.map(\.origin.copyID) == [a.id, b.id],
                  "F05 two edited virtual copies without edited master require an explicit choice")
        s.selectStyleSample(r.samples[1])
        let recreated = VirtualCopy(name: b.name, params: b.params)
        try SidecarStore.write(Sidecar(params: EditParams(), virtualCopies: [a, recreated]), for: url)
        s.learnSelectedStyleSamples()
        try await settle(s)
        try check(!fm.fileExists(atPath: StyleProfileStore.file(r.request.id, in: p).path)
                  && s.styleLearningReview == nil && !s.styleTrainingNote.isEmpty,
                  "F05 same-name, same-settings recreated copy invalidates old selection")
        r = try await reviewed(s, copies, p)
        s.selectStyleSample(r.samples[1])
        s.learnSelectedStyleSamples()
        try await settle(s)
        let saved = try StyleProfileStore.snapshot(r.request.id, in: p).profile
        try check(saved.exemplars.map(\.origin?.copyID) == [recreated.id] && saved.exemplars[0].params.exposure == -0.4,
                  "F05 only the chosen copy was learned")
        let finished = try need(s.styleLearningReview, "completed copy review")
        try check(finished.omitted.map(\.origin.copyID) == [a.id] && finished.displayedNotices.isEmpty &&
                  finished.breakdown.contains("1 个版本未选"),
                  "F05 completed review distinguishes skipped versions from skipped physical photos")
        for mode in ["legacy", "sharedXMP", "qualified"] {
            let folder = try dir(mode)
            let jpgURL = try jpg(folder)
            let rawURL = try copyRaw(folder, as: "Frame.ARW")
            let sidecar = Sidecar(params: edit(0.55))
            if mode == "legacy" {
                try JSONEncoder().encode(sidecar).write(to: folder.appendingPathComponent("Frame.rawforge.json"))
            } else { try XMPSidecar.write(sidecar, for: rawURL, sharedStem: mode == "qualified") }
            r = try await reviewed(s, folder, p)
            if mode == "qualified" {
                try check(r.added == 1 && !r.awaitingSelection && r.chosen.map(\.url) == [rawURL],
                          "F06 extension-qualified XMP belongs only to the RAW")
            } else {
                try check(r.awaitingSelection && r.selected.isEmpty && r.samples.count == 2 &&
                          !fm.fileExists(atPath: StyleProfileStore.file(r.request.id, in: p).path),
                          "F06 " + mode + " shared packet never learns by guess")
                try check(r.eligibleVersionCount == 1 && r.summary.contains("可学习 1 个版本"),
                          "F06 shared alternatives count as one learnable version " + mode)
                s.selectStyleSample(try need(r.samples.first { $0.url == jpgURL }, "JPG owner"))
                s.selectStyleSample(try need(r.samples.first { $0.url == rawURL }, "RAW owner"))
                try check(s.styleLearningReview?.chosen.map(\.url) == [rawURL], "F06 exclusive owner " + mode)
                s.learnSelectedStyleSamples()
                try await settle(s)
                let result = try StyleProfileStore.snapshot(r.request.id, in: p)
                try check(result.profile.exemplars.map(\.fileName) == ["Frame.ARW"], "F06 learned once " + mode)
                let next = try await reviewed(s, folder, p, to: r.request.id)
                try check(next.samples.isEmpty && next.notices.contains { $0.reason == .otherOwner },
                          "F06 cross-session reassignment of a claimed shared record blocked " + mode)
                try fm.moveItem(at: rawURL, to: root.appendingPathComponent(mode + ".ARW"))
                let survivor = try await reviewed(s, folder, p, to: r.request.id)
                try check(survivor.samples.isEmpty && survivor.notices.contains { $0.reason == .otherOwner } &&
                          survivor.added == 0, "F06 removing an owner cannot transfer its packet " + mode)
            }
        }
    }
}
