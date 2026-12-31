import Foundation
import CryptoKit

extension ClientExportProof {
    var reference: String {
        String(format: L10n.tr("回执第 %d 行"), recordNumber) + " · " + sequence + " · " + relativePath
    }

    func matches(id: UUID, url: URL, copy: UUID?, version: PhotoSourceStamp?) -> Bool {
        !galleryID.isEmpty && !sequence.isEmpty && recordNumber > 0 &&
            sourceSHA256.count == SHA256.Digest.byteCount && id == itemID &&
            url.standardizedFileURL == sourceURL.standardizedFileURL && copy == virtualCopyID && version == stamp
    }
}

/// A rejected receipt leaves the old selection available for review only.
/// The session lives in memory. Only a pending job carries its own row proofs
/// across a restart. No customer state belongs in a photo's sidecar.
struct ClientDeliverySession: Sendable {
    let id = UUID()
    private(set) var proofs: [UUID: ClientExportProof] = [:]
    private(set) var ids: Set<UUID> = []
    private(set) var pending: [String] = []
    private(set) var skipped = 0
    var rejected = false

    init(report: ProofingImportReport, folder: URL?) {
        pending = report.needsConfirmationRows
        skipped = report.unmatchedRows.count
        let base = folder?.standardizedFileURL.path
        for id in report.matchedItemIDs {
            guard var proof = report.verified[id]?.delivery, proof.itemID == id else {
                pending.append(id.uuidString)
                continue
            }
            let path = proof.sourceURL.standardizedFileURL.path
            if let base, path.hasPrefix(base + "/") {
                proof.relativePath = String(path.dropFirst(base.count + 1))
            }
            proofs[id] = proof
            ids.insert(id)
        }
    }

    var summary: String {
        String(format: L10n.tr("已核对 %d 张，需确认 %d 张，已跳过 %d 张"), ids.count, pending.count, skipped)
    }

    var block: String? {
        if rejected {
            return ids.isEmpty
                ? L10n.tr("回执无效。请重新导入有效回执，或明确选择普通导出。")
                : L10n.tr("这是旧轮次的客户选择，仅供核对。请重新导入有效回执后再交付。")
        }
        guard ids.isEmpty else { return nil }
        if let row = pending.first {
            return L10n.tr("没有可交付的客户选择。请核对原片或副本后重新导入回执。") + "\n" + row
        }
        return L10n.tr("本次回执没有已核对的照片。普通导出请另选范围。")
    }

    mutating func invalidate(_ id: UUID) {
        guard ids.remove(id) != nil, let proof = proofs[id] else { return }
        pending.append(proof.reference)
    }

    /// Only recheck the selected files, on the scanner's worker. Never rebuild
    /// the proof from the newly discovered file, even if its UI ID is identical.
    func rechecked(against items: [PhotoItem]) -> Self {
        var next = self
        let rows = Dictionary(grouping: items.filter { ids.contains($0.id) }, by: \.id)
        var cache = ProofingDigestCache()
        for id in ids {
            if Task.isCancelled { break }
            guard let proof = proofs[id], let matches = rows[id], matches.count == 1, let row = matches.first else {
                next.invalidate(id)
                continue
            }
            let source = ExportSourceVerification(id: row.id, url: row.url, copy: row.virtualCopyID,
                                                  stamp: proof.stamp, client: proof)
            do { try source.verifyContent(using: &cache, cancelled: { Task.isCancelled }) }
            catch { next.invalidate(id) }
        }
        return next
    }
}

struct ExportSourceError: LocalizedError {
    let detail: String
    var errorDescription: String? { detail }
}

/// Captured before work starts. The cheap file identity includes change time,
/// so restoring mtime alone cannot revive cached pixels. Client jobs also hash
/// the bytes against the gallery, independently of the label and recipe.
struct ExportSourceVerification: Sendable {
    let id: UUID
    let url: URL
    let copy: UUID?
    let stamp: PhotoSourceStamp?
    let client: ClientExportProof?

    var failure: ExportSourceError {
        let action = client == nil
            ? L10n.tr("原片或副本已变化或无法读取。请找回原片，核对编辑后重新打开文件夹。")
            : L10n.tr("原片或副本需确认。请找回原片或副本，再重新导入客户回执。")
        return ExportSourceError(detail: (client?.reference ?? url.lastPathComponent) + " · " + action)
    }

    func validate() throws {
        guard let stamp, stamp == PhotoSourceStamp.capture(url),
              client?.matches(id: id, url: url, copy: copy, version: stamp) != false else { throw failure }
        if let copy {
            guard let sidecar = try? SidecarStore.read(for: url),
                  sidecar.virtualCopies.filter({ $0.id == copy }).count == 1 else { throw failure }
        }
    }

    func verifyContent(using cache: inout ProofingDigestCache, cancelled: (@Sendable () -> Bool)?) throws {
        try validate()
        guard let client else { return }
        do {
            let actual = try cache.digest(for: url, stamp: client.stamp, shouldCancel: cancelled)
            guard actual == client.sourceSHA256 else { throw failure }
        } catch is CancellationError { throw CancellationError() }
        catch { throw failure }
        try validate()
    }

    /// Composite outputs such as a PDF have one commit for multiple rows.
    /// Validate all bound rows together, reusing one hash for sibling copies.
    static func verify(_ checks: [Self], cancelled: (@Sendable () -> Bool)?) throws {
        var cache = ProofingDigestCache()
        for source in checks {
            if cancelled?() == true || Task.isCancelled { throw CancellationError() }
            try source.verifyContent(using: &cache, cancelled: cancelled)
        }
    }

    enum Stage { case planned, beforeMetadata, staged, commit }
    func check(_ stage: Stage, cancelled: @escaping @Sendable () -> Bool) throws {
        #if PHOS_521_TEST
        Self.testHook?(stage, url)
        #endif
        if cancelled() { throw CancellationError() }
        if client != nil && (stage == .planned || stage == .staged) {
            var cache = ProofingDigestCache()
            try verifyContent(using: &cache, cancelled: cancelled)
        } else {
            try validate()
        }
        if cancelled() { throw CancellationError() }
    }

    #if PHOS_521_TEST
    // The isolated test runner installs this before submitting a job and
    // removes it only after every worker has returned.
    nonisolated(unsafe) static var testHook: (@Sendable (Stage, URL) -> Void)?
    #endif
}
