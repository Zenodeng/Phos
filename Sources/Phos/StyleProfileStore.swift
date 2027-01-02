import Foundation
import Darwin
import CryptoKit

/// The filename is a display label only. Blank origin means a pre-5.2.3
/// sample. Never infer identity for a legacy sample from its name.
struct StyleSampleOrigin: Codable, Equatable, Sendable {
    var photoDigest: Data
    var copyID: UUID?
    var sharedRecord: Data? = nil
    var estimated: Bool? = nil
    var receipt: StyleEstimateReceipt?
    var adjustedAfterEstimate: Bool?
    /// Only an explicitly confirmed, separately saved pair can be replayed.
    /// Folder learning may carry an estimate's provenance without this grant.
    var confirmedPair: Bool?
    // Display labels only. Identity is verified by the receipt, never a name.
    var referenceName: String?
    var versionName: String?

    func sameVersionSource(as other: Self) -> Bool {
        photoDigest == other.photoDigest && copyID == other.copyID
    }
}

enum StyleProfileStore {
    static let limit = 500

    enum Failure: LocalizedError {
        case changed, unreadable, full, selection, busy, newer

        var errorDescription: String? {
            switch self {
            case .changed: return L10n.tr("档案已被更改或删除，已刷新列表。请重新选择。")
            case .newer: return L10n.tr("此档案由更高版本创建，请升级 Phos 后再打开。原文件已保留。")
            case .unreadable: return L10n.tr("无法读取风格档案，原文件已保留。")
            case .full: return L10n.tr("每份档案最多 500 张。请减少选择或新建档案。")
            case .selection: return L10n.tr("照片、版本或调色记录已改变，请重新扫描。")
            case .busy: return L10n.tr("另一个窗口正在保存档案，请稍后重试。")
            }
        }
    }

    /// System messages may use a different language and name the internal
    /// UUID file. Surface the cause and next step in the selected app language.
    static func recoveryMessage(for error: Error) -> String {
        if let known = error as? Failure { return known.localizedDescription }
        var current: NSError? = error as NSError
        var permissionDenied = false
        for _ in 0..<5 {
            guard let issue = current else { break }
            switch (issue.domain, issue.code) {
            case (NSCocoaErrorDomain, NSFileWriteOutOfSpaceError),
                 (NSPOSIXErrorDomain, Int(ENOSPC)), (NSPOSIXErrorDomain, Int(EDQUOT)):
                return L10n.tr("磁盘空间不足。请腾出空间后重试。")
            case (NSCocoaErrorDomain, NSFileReadNoPermissionError),
                 (NSCocoaErrorDomain, NSFileWriteNoPermissionError),
                 (NSCocoaErrorDomain, NSFileWriteVolumeReadOnlyError),
                 (NSPOSIXErrorDomain, Int(EROFS)), (NSPOSIXErrorDomain, Int(EACCES)),
                 (NSPOSIXErrorDomain, Int(EPERM)):
                permissionDenied = true
            default: break
            }
            current = issue.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        if permissionDenied { return L10n.tr("无法访问风格档案。请检查文件夹权限或磁盘是否只读。") }
        return L10n.tr("档案读写失败。请检查存储位置和访问权限后重试。")
    }

    struct Snapshot: Sendable {
        let stamp: PhotoSourceStamp
        let data: Data
        let profile: PersonalStyleProfile
    }

    /// Decode the encoded profile off the main actor. The decoded dates are
    /// exactly what a future snapshot will read, including ISO-8601 precision.
    struct Prepared: Sendable {
        let data: Data
        let profile: PersonalStyleProfile

        init(_ data: Data, id: UUID) throws {
            let profile = try StyleProfileStore.decode(data, id: id)
            guard profile.sampleCount <= StyleProfileStore.limit else { throw Failure.full }
            self.data = data
            self.profile = profile
        }
    }

    static func file(_ id: UUID, in directory: URL) -> URL {
        directory.appendingPathComponent(id.uuidString + ".json")
    }

    static func history(_ id: UUID, in directory: URL) -> URL {
        directory.appendingPathComponent("History", isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true)
    }

    static func latestBackup(_ id: UUID, in directory: URL) -> URL? {
        let files = try? FileManager.default.contentsOfDirectory(at: history(id, in: directory),
                                                                  includingPropertiesForKeys: nil)
        return files?.filter { $0.pathExtension == "json" }.max { $0.lastPathComponent < $1.lastPathComponent }
    }

    static func encode(_ profile: PersonalStyleProfile) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(profile)
    }

    private static func decode(_ data: Data, id: UUID) throws -> PersonalStyleProfile {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let profile: PersonalStyleProfile
        do { profile = try decoder.decode(PersonalStyleProfile.self, from: data) }
        catch Failure.newer { throw Failure.newer }
        catch { throw Failure.unreadable }
        guard profile.id == id else { throw Failure.unreadable }
        if let finished = profile.finishedStyle {
            guard finished.version <= 1 else { throw Failure.newer }
            guard profile.exemplars.isEmpty, profile.neuralModel == nil, profile.trainingMetrics == nil,
                  finished.valid else { throw Failure.unreadable }
        } else if profile.exemplars.isEmpty { throw Failure.unreadable }
        if let model = profile.neuralModel {
            guard model.version <= 2 else { throw Failure.newer }
            if model.kind != .knnAnchored {
                let f = model.featureDim, t = model.targetDim, h = model.hiddenDim
                guard (1...4096).contains(f), (1...1024).contains(t),
                      model.featureMean.count == f, model.featureStd.count == f,
                      model.targetMean.count == t, model.wSkipF16.count == 2 * f * t else { throw Failure.unreadable }
                if model.kind == .mlpResidual {
                    guard (1...2048).contains(h),
                          model.w1F16?.count == 2 * f * h, model.w2F16?.count == 2 * t * h,
                          model.b1F16?.count == 2 * h, model.b2F16?.count == 2 * t else { throw Failure.unreadable }
                }
            }
        }
        return profile
    }

    static func snapshot(_ id: UUID, in directory: URL) throws -> Snapshot {
        let url = file(id, in: directory)
        guard let stamp = PhotoSourceStamp.capture(url) else { throw Failure.changed }
        let data = try Data(contentsOf: url)
        let profile = try decode(data, id: id)
        guard stamp == PhotoSourceStamp.capture(url) else { throw Failure.changed }
        return Snapshot(stamp: stamp, data: data, profile: profile)
    }

    /// Shared across app windows and processes. No image analysis, suspension
    /// or model training inside the lock. Only the current generation may commit.
    private static func locked(in directory: URL, _ work: () throws -> Void) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(".write-lock")
        let fd = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw Failure.busy }
        defer { flock(fd, LOCK_UN) }
        try work()
    }

    /// A nil predecessor means create only, never replace. Write a complete
    /// restore point first. A failed backup or publication keeps the old head.
    static func commit(id: UUID, data: Data?, replacing previous: Snapshot?, in directory: URL,
                       write: (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }) throws {
        let prepared = try data.map { try Prepared($0, id: id) }
        try publish(id: id, prepared: prepared, replacing: previous, in: directory, write: write)
    }

    /// The rendered file's absolute path stays on this Mac. It is never a
    /// field of a portable profile, sidecar, snapshot or exported XMP.
    private static func locator(_ id: UUID, in directory: URL) -> URL {
        directory.appendingPathComponent(".LocalReferences", isDirectory: true)
            .appendingPathComponent(id.uuidString + ".plist")
    }

    static func localReference(_ id: UUID, in directory: URL) -> URL? {
        let file = locator(id, in: directory)
        guard isRegular(file), let data = try? Data(contentsOf: file),
              let entry = try? PropertyListDecoder().decode([String: String].self, from: data),
              let path = entry["path"], path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path)
    }

    static func publish(id: UUID, prepared: Prepared?, replacing previous: Snapshot?, in directory: URL,
                        reference: URL? = nil,
                        validate: () throws -> Void = {},
                        write: (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }) throws {
        guard prepared == nil || prepared?.profile.id == id else { throw Failure.unreadable }
        let data = prepared?.data
        let dst = file(id, in: directory)
        try locked(in: directory) {
            try Task.checkCancellation()
            if let previous {
                guard previous.profile.id == id, previous.stamp == PhotoSourceStamp.capture(dst),
                      try Data(contentsOf: dst) == previous.data else { throw Failure.changed }
                guard data != previous.data else { return }
                let folder = history(id, in: directory)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let name = String(Int64(Date().timeIntervalSince1970 * 1_000_000)) + "-" + UUID().uuidString + ".json"
                let recovery = folder.appendingPathComponent(name)
                try previous.data.write(to: recovery, options: .atomic)
                do {
                    try Task.checkCancellation()
                    guard PhotoSourceStamp.capture(dst) == previous.stamp else { throw Failure.changed }
                    try validate()
                    if let data, let prepared {
                        try write(data, dst)
                        rememberSamples(prepared.profile, in: directory)
                    } else { try FileManager.default.removeItem(at: dst) }
                } catch {
                    try? FileManager.default.removeItem(at: recovery)
                    throw error
                }
            } else {
                guard let data, !FileManager.default.fileExists(atPath: dst.path) else { throw Failure.changed }
                guard let reference else { try validate(); try write(data, dst); return }
                guard reference.isFileURL, prepared?.profile.exemplars.first?.origin?.confirmedPair == true
                else { throw Failure.selection }
                let index = locator(id, in: directory)
                try FileManager.default.createDirectory(at: index.deletingLastPathComponent(),
                                                       withIntermediateDirectories: true,
                                                       attributes: [.posixPermissions: 0o700])
                let location = try PropertyListEncoder().encode(["path": reference.path])
                try location.write(to: index, options: .withoutOverwriting)
                do {
                    try Task.checkCancellation()
                    try validate()
                    try write(data, dst)
                } catch {
                    try? FileManager.default.removeItem(at: index)
                    throw error
                }
            }
        }
    }

    static func restore(_ id: UUID, from backup: URL, replacing current: Snapshot?, in directory: URL) throws {
        guard backup.deletingLastPathComponent().standardizedFileURL == history(id, in: directory).standardizedFileURL
        else { throw Failure.unreadable }
        try commit(id: id, data: Data(contentsOf: backup), replacing: current, in: directory)
    }
}

extension StyleProfileStore {
    /// Best-effort names for the confirmation panel only. The index is
    /// neither a restore point nor a source of parameters or file paths.
    struct SampleLabel: Equatable, Codable, Sendable {
        let id: UUID
        let name: String
        init(_ sample: PersonalStyleExemplar) {
            id = sample.id
            name = String(sample.fileName.prefix(512))
        }
        init(_ sample: FinishedStyle.Sample) {
            id = sample.id
            name = String(sample.name.prefix(512))
        }
    }

    private static func labels(_ profile: PersonalStyleProfile) -> [SampleLabel] {
        profile.finishedStyle?.samples.map(SampleLabel.init) ?? profile.exemplars.map(SampleLabel.init)
    }

    private static func rememberSamples(_ profile: PersonalStyleProfile, in directory: URL) {
        let url = history(profile.id, in: directory).appendingPathComponent(".last-saved.plist")
        do {
            let data = try PropertyListEncoder().encode(labels(profile))
            try data.write(to: url, options: .atomic)
        } catch {
            // Do not show an earlier list as if it described this save.
            try? FileManager.default.removeItem(at: url)
        }
    }

    struct RecoveryPoint: Equatable, Sendable {
        let url: URL
        let stamp: PhotoSourceStamp
        let digest: Data
        let name: String
        let date: Date
        let count: Int
        let samples: [SampleLabel]
    }

    struct Problem: Equatable, Identifiable, Sendable {
        let fileURL: URL
        let profileID: UUID?
        let stamp: PhotoSourceStamp?
        let digest: Data?
        let message: String
        let backup: RecoveryPoint?
        var missingNames: [String]?
        var id: URL { fileURL }
    }

    struct Inventory {
        var profiles: [PersonalStyleProfile] = []
        var problems: [Problem] = []
    }

    private static func isRegular(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
    }

    /// Do not pick the newest filename blindly. A failed write, truncated
    /// history file or a backup belonging to another archive is not a restore point.
    static func lastReadable(_ id: UUID, in directory: URL) -> RecoveryPoint? {
        let folder = history(id, in: directory)
        guard let urls = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                                       options: .skipsHiddenFiles) else { return nil }
        for url in urls.sorted(by: { $0.lastPathComponent > $1.lastPathComponent }) where url.pathExtension == "json" {
            guard isRegular(url), let stamp = PhotoSourceStamp.capture(url),
                  let data = try? Data(contentsOf: url), let p = try? decode(data, id: id),
                  PhotoSourceStamp.capture(url) == stamp else { continue }
            return RecoveryPoint(url: url, stamp: stamp, digest: Data(SHA256.hash(data: data)), name: p.name,
                                 date: Date(timeIntervalSince1970: stamp.identity.modifiedAt), count: p.sampleCount,
                                 samples: labels(p))
        }
        return nil
    }

    static func inventory(in directory: URL) -> Inventory {
        var inventory = Inventory()
        let urls: [URL]
        do {
            urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                               options: .skipsHiddenFiles)
        } catch CocoaError.fileReadNoSuchFile { return inventory }
        catch {
            inventory.problems.append(Problem(fileURL: directory, profileID: nil, stamp: nil, digest: nil,
                                              message: recoveryMessage(for: error), backup: nil))
            return inventory
        }
        for url in urls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where url.pathExtension.lowercased() == "json" {
            let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent)
            var stamp: PhotoSourceStamp?
            var bytes: Data?
            do {
                guard let id, isRegular(url), url.lastPathComponent == file(id, in: directory).lastPathComponent,
                      let observed = PhotoSourceStamp.capture(url) else { throw Failure.unreadable }
                stamp = observed
                let data = try Data(contentsOf: url)
                bytes = data
                let profile = try decode(data, id: id)
                guard observed == PhotoSourceStamp.capture(url) else { throw Failure.changed }
                inventory.profiles.append(profile)
            } catch {
                var point: RecoveryPoint?
                if case Failure.unreadable = error, let id, bytes != nil, stamp == PhotoSourceStamp.capture(url) {
                    point = lastReadable(id, in: directory)
                }
                var missing: [String]?
                if let point, let id {
                    let labelFile = history(id, in: directory).appendingPathComponent(".last-saved.plist")
                    if isRegular(labelFile), let info = PhotoSourceStamp.capture(labelFile),
                       info.identity.size <= 2 * 1024 * 1024, let data = try? Data(contentsOf: labelFile),
                       let previous = try? PropertyListDecoder().decode([SampleLabel].self, from: data) {
                        let known = Set(point.samples.map(\.id))
                        missing = previous.filter { !known.contains($0.id) }.map(\.name)
                    }
                }
                inventory.problems.append(Problem(fileURL: url, profileID: id, stamp: stamp,
                                                  digest: bytes.map { Data(SHA256.hash(data: $0)) },
                                                  message: recoveryMessage(for: error), backup: point, missingNames: missing))
            }
        }
        inventory.profiles.sort { $0.updatedAt > $1.updatedAt }
        return inventory
    }

    /// A confirmed repair must still own *both* generations. Preserve the bad
    /// head outside normal history before publishing the exact inspected bytes.
    @discardableResult
    static func repair(_ observed: Problem, in directory: URL,
                       write: (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }) throws -> URL {
        guard let id = observed.profileID, let backup = observed.backup,
              let headStamp = observed.stamp, let headHash = observed.digest,
              observed.fileURL.standardizedFileURL == file(id, in: directory).standardizedFileURL else {
            throw Failure.unreadable
        }
        let head = observed.fileURL, fm = FileManager.default
        let quarantine = directory.appendingPathComponent("Damaged", isDirectory: true)
        let preserved = quarantine.appendingPathComponent(id.uuidString + "-" + UUID().uuidString + ".damaged")
        try locked(in: directory) {
            try Task.checkCancellation()
            guard isRegular(head), PhotoSourceStamp.capture(head) == headStamp,
                  lastReadable(id, in: directory) == backup else { throw Failure.changed }
            guard fm.isWritableFile(atPath: head.path), fm.isWritableFile(atPath: directory.path) else {
                throw CocoaError(.fileWriteNoPermission)
            }
            let bad = try Data(contentsOf: head)
            guard Data(SHA256.hash(data: bad)) == headHash else { throw Failure.changed }
            do {
                _ = try decode(bad, id: id)
                throw Failure.changed
            } catch Failure.unreadable { /* only a known corrupt format can be repaired */ }
            let restored = try Data(contentsOf: backup.url)
            guard Data(SHA256.hash(data: restored)) == backup.digest else { throw Failure.changed }
            let readable = try decode(restored, id: id)
            try fm.createDirectory(at: quarantine, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            try bad.write(to: preserved, options: .withoutOverwriting)
            do {
                try Task.checkCancellation()
                guard isRegular(head), PhotoSourceStamp.capture(head) == headStamp,
                      PhotoSourceStamp.capture(backup.url) == backup.stamp,
                      try Data(contentsOf: preserved) == bad else { throw Failure.changed }
                try write(restored, head)
                rememberSamples(readable, in: directory)
            } catch {
                if PhotoSourceStamp.capture(head) == headStamp { try? fm.removeItem(at: preserved) }
                throw error
            }
        }
        return preserved
    }
}
