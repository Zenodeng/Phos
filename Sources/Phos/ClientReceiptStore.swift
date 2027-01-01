import Foundation
import CryptoKit
import Darwin

/// Only a mark actually created by this round can be undone. A change to
/// either the original or the sidecar from elsewhere relinquishes ownership.
struct ReceiptMark: Codable, Sendable {
    let delivery: ClientExportProof
    var sidecar: PhotoSourceStamp

    var proof: ProofingVerifiedItem {
        ProofingVerifiedItem(url: delivery.sourceURL, virtualCopyID: delivery.virtualCopyID,
                             stamp: delivery.stamp, row: delivery.reference, expectedLabel: .green,
                             expectedSidecar: sidecar, delivery: delivery)
    }
}

struct ClientRound: Codable, Identifiable, Sendable {
    let id: UUID
    let date: Date
    let receipt: ClientReceipt
    var handled: Set<String> = []
    var approvedEdits: [String: Data] = [:]
    var marks: [UUID: ReceiptMark] = [:]

    func verify(items: [PhotoItem], directory: URL) -> ProofingImportReport {
        ProofingExporter.matchReceipt(galleryID: receipt.galleryID, roundID: receipt.roundID,
            rows: receipt.rows, items: items, mappingDirectory: directory, expectedMapDigest: receipt.mapDigest)
    }

    func changed(_ id: String, report: ProofingImportReport?) -> Bool {
        guard let original = report?.sentEdits[id], let current = report?.currentEdits[id] else { return false }
        return current != original
    }

    func needsApproval(_ id: String, report: ProofingImportReport?) -> Bool {
        changed(id, report: report) && approvedEdits[id] != report?.currentEdits[id]
    }
}

struct ClientReceiptHistory: Codable, Sendable {
    var revision: UUID?
    var rounds: [ClientRound] = []
    var activeID: UUID?
    var rejected = false

    var active: ClientRound? { rounds.first { $0.id == activeID } }
    var undoRound: ClientRound? {
        if let active { return active.marks.isEmpty ? nil : active }
        return rounds.last { !$0.marks.isEmpty }
    }

    func previous(_ round: ClientRound) -> ClientRound? {
        rounds.prefix { $0.id != round.id }.last { $0.receipt.galleryID == round.receipt.galleryID }
    }

    func changes(_ round: ClientRound) -> (added: Set<String>, removed: Set<String>) {
        let earlier = previous(round)?.receipt.choices ?? []
        let now = round.receipt.choices
        // An ambiguous row is not a client's cancellation.
        let uncertain = Set(round.receipt.rows.filter { $0.issue != nil }.map(\.id))
        // An ID damaged by a spreadsheet could be any one of the missing
        // picks. Do not claim a definite withdrawal or infer what it meant.
        let missingIdentity = round.receipt.rows.contains { $0.issue == .invalidID }
        return (now.subtracting(earlier), missingIdentity ? [] : earlier.subtracting(now).subtracting(uncertain))
    }

    mutating func accept(_ receipt: ClientReceipt) -> Bool {
        if let exact = rounds.first(where: { $0.receipt == receipt }) {
            activeID = exact.id
        } else {
            // Reusing an exported round token with different data cannot
            // rewrite notes, delivery permissions or undo rights.
            if rounds.contains(where: {
                $0.receipt.galleryID == receipt.galleryID &&
                    ($0.receipt.mapDigest != receipt.mapDigest ||
                     (receipt.roundID != nil && $0.receipt.roundID == receipt.roundID))
            }) { return false }
            let round = ClientRound(id: UUID(), date: Date(), receipt: receipt)
            rounds.append(round)
            activeID = round.id
        }
        rejected = false
        return true
    }

    mutating func editRound(_ id: UUID?, _ edit: (inout ClientRound) -> Void) {
        guard let index = rounds.firstIndex(where: { $0.id == id }) else { return }
        edit(&rounds[index])
    }

    mutating func disown(_ ids: Set<UUID>) {
        for i in rounds.indices where !rounds[i].marks.isEmpty {
            for id in ids { rounds[i].marks[id] = nil }
        }
    }
}

/// A folder-scoped snapshot. The archive never supplies the file path to
/// deliver. Opening a folder resolves the original map against a fresh scan.
struct ClientReceiptStore: Sendable {
    let directory: URL
    let url: URL
    private let scope: String

    init(folder: URL, mappingDirectory: URL) {
        directory = mappingDirectory
        let path = PhotoFileKey.canonical(folder).precomposedStringWithCanonicalMapping
        scope = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
        let root = mappingDirectory == ProofingExporter.defaultMappingDirectory
            ? mappingDirectory.deletingLastPathComponent() : mappingDirectory
        url = root.appendingPathComponent("ClientReceipts", isDirectory: true)
            .appendingPathComponent(scope + ".plist")
    }

    private struct Archive: Codable {
        let version: Int
        let scope: String
        let payload: Data
        let digest: Data
    }

    func read() throws -> ClientReceiptHistory {
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile { return ClientReceiptHistory() }
        let decoder = PropertyListDecoder()
        let file = try decoder.decode(Archive.self, from: data)
        guard file.version == 1 else { throw CocoaError(.fileReadUnknown) }
        guard file.scope == scope, Data(SHA256.hash(data: file.payload)) == file.digest
        else { throw CocoaError(.fileReadCorruptFile) }
        let history = try decoder.decode(ClientReceiptHistory.self, from: file.payload)
        guard history.revision != nil, history.activeID == nil || history.active != nil,
              Set(history.rounds.map(\.id)).count == history.rounds.count,
              history.rounds.allSatisfy({ round in
                  ProofingExporter.isValidGalleryID(round.receipt.galleryID) &&
                  round.receipt.mapDigest.count == SHA256.Digest.byteCount &&
                  Set(round.receipt.rows.map(\.id)).count == round.receipt.rows.count
              }) else { throw CocoaError(.fileReadCorruptFile) }
        return history
    }

    /// Lock a stable sibling rather than the file replaced by the atomic
    /// rename. A stale window may never overwrite a more recent import.
    func commit(_ changes: ClientReceiptHistory, recoveringFromCSV: Bool = false) throws -> ClientReceiptHistory {
        let parent = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let lock = open(url.appendingPathExtension("lock").path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw CocoaError(.fileWriteFileExists) }
        do {
            guard try read().revision == changes.revision else { throw CocoaError(.fileWriteFileExists) }
        } catch {
            // A verified reimport can recover a damaged archive, never a
            // newer schema, stale window, permission failure or missing volume.
            let corrupt = error is DecodingError || (error as? CocoaError)?.code == .fileReadCorruptFile
            guard corrupt, recoveringFromCSV, changes.revision == nil, changes.active != nil else { throw error }
            let backup = url.appendingPathExtension("damaged-" + UUID().uuidString)
            try FileManager.default.copyItem(at: url, to: backup)
        }
        var result = changes
        result.revision = UUID()
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(result)
        let archive = Archive(version: 1, scope: scope, payload: data, digest: Data(SHA256.hash(data: data)))
        try encoder.encode(archive).write(to: url, options: .atomic)
        return result
    }

    struct Restore: Sendable {
        let history: ClientReceiptHistory
        let report: ProofingImportReport?
        let failed: Bool
    }

    func restore(items: [PhotoItem]) -> Restore {
        do {
            let history = try read()
            let report = history.active?.verify(items: items, directory: directory)
            return Restore(history: history, report: report, failed: report?.block != nil)
        } catch {
            return Restore(history: ClientReceiptHistory(), report: nil, failed: true)
        }
    }
}
