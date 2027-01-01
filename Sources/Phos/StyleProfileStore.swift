import Foundation
import Darwin

/// The filename is a display label only. Blank origin means a pre-5.2.3
/// sample. Never infer identity for a legacy sample from its name.
struct StyleSampleOrigin: Codable, Equatable, Sendable {
    var photoDigest: Data
    var copyID: UUID?
    var sharedRecord: Data? = nil
    var estimated: Bool? = nil

    func sameVersionSource(as other: Self) -> Bool {
        photoDigest == other.photoDigest && copyID == other.copyID
    }
}

enum StyleProfileStore {
    static let limit = 500

    enum Failure: LocalizedError {
        case changed, unreadable, full, selection, busy

        var errorDescription: String? {
            switch self {
            case .changed: return L10n.tr("档案已被更改或删除，已刷新列表。请重新选择。")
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
        guard let profile = try? decoder.decode(PersonalStyleProfile.self, from: data),
              profile.id == id, !profile.exemplars.isEmpty else { throw Failure.unreadable }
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

    static func publish(id: UUID, prepared: Prepared?, replacing previous: Snapshot?, in directory: URL,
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
                    if let data { try write(data, dst) }
                    else { try FileManager.default.removeItem(at: dst) }
                } catch {
                    try? FileManager.default.removeItem(at: recovery)
                    throw error
                }
            } else {
                guard let data, !FileManager.default.fileExists(atPath: dst.path) else { throw Failure.changed }
                try write(data, dst)
            }
        }
    }

    static func restore(_ id: UUID, from backup: URL, replacing current: Snapshot?, in directory: URL) throws {
        guard backup.deletingLastPathComponent().standardizedFileURL == history(id, in: directory).standardizedFileURL
        else { throw Failure.unreadable }
        try commit(id: id, data: Data(contentsOf: backup), replacing: current, in: directory)
    }
}
