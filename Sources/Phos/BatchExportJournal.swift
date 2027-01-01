import CryptoKit
import Darwin
import Foundation
import ImageIO

/// A job lives in Application Support, not on the source or delivery volume.
/// Save the plan before rendering and a small receipt BEFORE publishing each
/// output. After a crash the file's digest resolves the rename/receipt window.
final class BatchExportJournal: Sendable {
    struct Entry: Identifiable, Sendable {
        let id: UUID
        let date: Date
        let folder: String
        var title: String {
            folder + " · " + date.formatted(date: .abbreviated, time: .standard)
        }
    }

    enum Failure: LocalizedError {
        case stale, unavailable, incomplete, corrupt
        var errorDescription: String? {
            switch self {
            case .stale: return L10n.tr("此导出已在其他窗口处理，请重新打开导出报告。")
            case .unavailable: return L10n.tr("原输出目录已改变或离线，请重新连接原磁盘。")
            case .incomplete: return L10n.tr("导出文件未完整写入，未发布成片。")
            case .corrupt: return L10n.tr("无法核对导出记录，已停止续传。原片和成片未修改。")
            }
        }
    }

    private struct Plan: Codable {
        let schema: Int
        let device: UInt64
        let inode: UInt64
        let running: Bool
        var report: BatchExportReport
        // v1 jobs have no receipt. A v2 client job must not silently become
        // a regular job if a proof is missing, or be resumed by an older app.
        var clientIDs: Set<UUID>? = nil

        func validatesClientProofs() -> Bool {
            let bound = report.outcomes.filter { $0.clientProof != nil }
            if schema == 1 { return clientIDs == nil && bound.isEmpty }
            guard schema == 2, !bound.isEmpty, clientIDs == Set(bound.map(\.id)) else { return false }
            return bound.allSatisfy { item in
                item.clientProof?.matches(id: item.id, url: item.sourceURL, copy: item.virtualCopyID,
                                          version: item.sourceStamp) == true
            }
        }

        func cleanInterruptedWrites() {
            guard running, let revision = report.recoveryRevision,
                  let names = try? FileManager.default.contentsOfDirectory(atPath: report.directory.path) else { return }
            let prefix = ".phos-batch-\(revision.uuidString)-"
            let ids = Set(report.outcomes.map(\.id))
            for name in names where name.hasPrefix(prefix) {
                guard let id = UUID(uuidString: String(name.dropFirst(prefix.count))), ids.contains(id) else { continue }
                ExportStaging(parent: report.directory, revision: revision, id: id,
                              fileExtension: report.settings.canonicalFileExtension).clean()
            }
        }

        func validateDirectory() throws {
            guard let current = BatchFileIdentity.capture(report.directory),
                  current.device == device, current.inode == inode else { throw Failure.unavailable }
        }
    }

    private struct Receipt: Codable {
        let destination: URL
        let bytes: Int
        let digest: Data
        let revision: UUID
    }

    static var defaultRoot: URL {
        #if PHOS_TESTING || PHOS_APP_TESTING || PHOS_QA
        FileManager.default.temporaryDirectory.appendingPathComponent("phos-test-recovery-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        #else
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Phos/BatchExports", isDirectory: true)
        #endif
    }

    static var spaceMessage: String { BatchExportReport.spaceMessage }

    static func noSpace(_ error: Error, at directory: URL) -> Bool {
        var current: NSError? = error as NSError
        for _ in 0..<5 {
            guard let value = current else { break }
            if value.domain == NSPOSIXErrorDomain && (value.code == Int(ENOSPC) || value.code == Int(EDQUOT)) { return true }
            if value.domain == NSCocoaErrorDomain && value.code == NSFileWriteOutOfSpaceError { return true }
            current = value.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        // ImageIO may only report a generic finalization error on a full volume.
        var fs = statfs()
        return statfs(directory.path, &fs) == 0 && fs.f_bavail == 0
    }

    private let folder: URL
    private let fd: Int32
    private var planURL: URL { folder.appendingPathComponent("plan.json") }
    private func receiptURL(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString + ".json") }

    private init(root: URL, id: UUID, create: Bool) throws {
        folder = root.appendingPathComponent(id.uuidString, isDirectory: true)
        if create {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        let handle = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard handle >= 0 else { throw Failure.stale }
        guard flock(handle, LOCK_EX | LOCK_NB) == 0 else {
            close(handle)
            throw Failure.stale
        }
        fd = handle
    }

    deinit { close(fd) }

    // The recovery menu is advisory. On Darwin F_GETLK reports a conflicting
    // flock without taking a lock of its own, even for another descriptor in
    // this process. A menu scan must never make an explicit retry look stale.
    // All actual operations still acquire LOCK_EX and validate the revision.
    private static func availableForListing(_ folder: URL) -> Bool {
        let handle = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard handle >= 0 else { return false }
        defer { close(handle) }
        var query = Darwin.flock()
        query.l_type = Int16(F_WRLCK)
        query.l_whence = Int16(SEEK_SET)
        return fcntl(handle, F_GETLK, &query) == 0 && query.l_type == F_UNLCK
    }

    static func entries(in root: URL) -> [Entry] {
        let fm = FileManager.default
        let folders = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { folder -> Entry? in
            guard let id = UUID(uuidString: folder.lastPathComponent), availableForListing(folder),
                  let date = try? folder.appendingPathComponent("plan.json")
                    .resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return nil }
            let name = (try? String(contentsOf: folder.appendingPathComponent("name.txt"), encoding: .utf8))
                ?? String(id.uuidString.prefix(8))
            return Entry(id: id, date: date, folder: name)
        }.sorted { $0.date > $1.date }
    }

    private func readPlan() throws -> Plan {
        let plan = try JSONDecoder().decode(Plan.self, from: Data(contentsOf: planURL))
        let report = plan.report
        // Compare the parents, never a not-yet-created output with a real
        // directory. Foundation can fold /private/tmp to /tmp only for the
        // existing path. validateDirectory also verifies the device and inode.
        let directory = report.directory.standardizedFileURL.path
        guard plan.validatesClientProofs(), report.rootID.uuidString == folder.lastPathComponent,
              report.recoveryRevision != nil, report.directory.isFileURL, report.totalCount > 0,
              report.totalCount == report.outcomes.count,
              Set(report.outcomes.map(\.id)).count == report.totalCount,
              Set(report.outcomes.map(\.destinationURL)).count == report.totalCount,
              report.outcomes.allSatisfy({ item in
                  item.sourceURL.isFileURL && item.destinationURL.isFileURL
                      && !item.destinationURL.hasDirectoryPath
                      && !item.destinationURL.pathComponents.contains("..")
                      && item.destinationURL.deletingLastPathComponent().standardizedFileURL.path == directory
                      && item.destinationURL.pathExtension == report.settings.canonicalFileExtension
              }) else { throw Failure.corrupt }
        return plan
    }

    static func begin(in root: URL, report: BatchExportReport, replacing revision: UUID?) throws -> BatchExportJournal {
        guard report.recoveryRevision != nil, report.totalCount == report.outcomes.count,
              Set(report.outcomes.map(\.id)).count == report.totalCount else { throw Failure.corrupt }
        let job = try BatchExportJournal(root: root, id: report.rootID, create: revision == nil)
        if let revision {
            let previous = try job.readPlan()
            guard previous.report.recoveryRevision == revision else { throw Failure.stale }
            try previous.validateDirectory()
            previous.cleanInterruptedWrites()
        } else if FileManager.default.fileExists(atPath: job.planURL.path) {
            throw Failure.stale
        }
        guard let identity = BatchFileIdentity.capture(report.directory) else { throw Failure.unavailable }
        let clients = Set(report.outcomes.filter { $0.clientProof != nil }.map(\.id))
        let plan = Plan(schema: clients.isEmpty ? 1 : 2, device: identity.device, inode: identity.inode,
                        running: true, report: report, clientIDs: clients.isEmpty ? nil : clients)
        guard plan.validatesClientProofs() else { throw Failure.corrupt }
        try JSONEncoder().encode(plan).write(to: job.planURL, options: .atomic)
        try? report.directory.lastPathComponent.write(to: job.folder.appendingPathComponent("name.txt"),
                                                      atomically: true, encoding: .utf8)
        return job
    }

    private static func digest(_ url: URL, cancel: () -> Bool) throws -> (bytes: Int, hash: Data) {
        let source = try FileHandle(forReadingFrom: url)
        defer { try? source.close() }
        var hash = SHA256()
        var size = 0
        while true {
            if cancel() || Task.isCancelled { throw CancellationError() }
            guard let block = try autoreleasepool(invoking: { try source.read(upToCount: 1024 * 1024) }),
                  !block.isEmpty else { break }
            hash.update(data: block)
            size += block.count
        }
        guard size > 0 else { throw Failure.incomplete }
        return (size, Data(hash.finalize()))
    }

    /// Distinct item IDs use separate files. Concurrent renderer tasks never
    /// rewrite the whole batch or share a mutable encoder.
    func prepareToCommit(_ staging: URL, item: AppState.BatchExportFrozenItem, revision: UUID,
                         cancel: () -> Bool) throws -> Int {
        guard let image = CGImageSourceCreateWithURL(staging as CFURL, nil),
              CGImageSourceGetCount(image) > 0, CGImageSourceGetStatus(image) == .statusComplete,
              CGImageSourceCopyPropertiesAtIndex(image, 0, nil) != nil else { throw Failure.incomplete }
        let (size, hash) = try Self.digest(staging, cancel: cancel)
        let entry = Receipt(destination: item.destinationURL, bytes: size, digest: hash, revision: revision)
        try JSONEncoder().encode(entry).write(to: receiptURL(item.id), options: .atomic)
        return size
    }

    func finish(_ report: BatchExportReport) throws {
        var plan = try readPlan()
        guard plan.report.recoveryRevision == report.recoveryRevision else { throw Failure.stale }
        if report.isFullySucceeded {
            try FileManager.default.removeItem(at: folder)
        } else {
            plan.report = report
            let saved = Plan(schema: plan.schema, device: plan.device, inode: plan.inode, running: false,
                             report: plan.report, clientIDs: plan.clientIDs)
            guard saved.validatesClientProofs() else { throw Failure.corrupt }
            try JSONEncoder().encode(saved).write(to: planURL, options: .atomic)
        }
    }

    /// Explicit review only. This never renders, launches an editor or rewrites
    /// a customer's files when the application starts.
    static func recover(in root: URL, id: UUID) throws -> BatchExportReport {
        let journal = try BatchExportJournal(root: root, id: id, create: false)
        let plan = try journal.readPlan()
        try plan.validateDirectory()
        let report = plan.report
        let checked = try report.outcomes.map { item -> BatchExportItemOutcome in
            try Task.checkCancellation()
            let wasComplete = item.status.isSucceeded
            guard wasComplete || plan.running else { return item }
            let marker = journal.receiptURL(item.id)
            var status = item.status
            if FileManager.default.fileExists(atPath: marker.path) {
                let receipt = try JSONDecoder().decode(Receipt.self, from: Data(contentsOf: marker))
                if receipt.destination == item.destinationURL, wasComplete || receipt.revision == report.recoveryRevision {
                    var info = stat()
                    let exists = lstat(item.destinationURL.path, &info) == 0
                    if exists, info.st_mode & S_IFMT == S_IFREG, info.st_size == receipt.bytes,
                       let actual = try? digest(item.destinationURL, cancel: { false }),
                       actual.bytes == receipt.bytes, actual.hash == receipt.digest {
                        status = .succeeded(bytes: actual.bytes)
                    } else if exists || wasComplete {
                        status = .failed(reason: L10n.tr("成片已变化或缺失，继续时将避免覆盖已有文件。"))
                    }
                } else if wasComplete { throw Failure.corrupt }
            } else if wasComplete { throw Failure.corrupt }
            return BatchExportItemOutcome(id: item.id, displayName: item.displayName, sourceURL: item.sourceURL,
                                          virtualCopyID: item.virtualCopyID, cameraModel: item.cameraModel,
                                          destinationURL: item.destinationURL, status: status,
                                          sourceStamp: item.sourceStamp, editDigest: item.editDigest,
                                          clientProof: item.clientProof)
        }
        try Task.checkCancellation()
        return BatchExportReport(recoveryRevision: report.recoveryRevision, rootID: report.rootID,
                                 labelPrefix: report.labelPrefix, directory: report.directory, settings: report.settings,
                                 wasCancelled: checked.contains { $0.status.isCancelled },
                                 outcomes: checked, totalCount: report.totalCount)
    }

    static func discard(in root: URL, id: UUID, revision: UUID) throws {
        let journal = try BatchExportJournal(root: root, id: id, create: false)
        let plan = try journal.readPlan()
        guard plan.report.recoveryRevision == revision else { throw Failure.stale }
        if (try? plan.validateDirectory()) != nil { plan.cleanInterruptedWrites() }
        try FileManager.default.removeItem(at: journal.folder)
    }
}
