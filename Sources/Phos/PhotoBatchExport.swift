import Foundation
import CryptoKit
import CoreImage

/// Private to a single serial job. Lazily create on the export worker, never on the UI thread.
/// The batch passes nil for parallel work, so different workers cannot clear one another's caches.
final class SequentialExportContext: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: CIContext?
    var context: CIContext {
        lock.lock(); defer { lock.unlock() }
        if let stored { return stored }
        let created = MetalEngine.shared.makeExportCIContext()
        stored = created
        return created
    }
    deinit { stored?.clearCaches() }
}

/// Directory snapshot for planning only. The final commit still rejects files
/// created during the export, even on case-insensitive volumes.
private struct ExportNames {
    let directory: URL
    private var used: Set<String>
    private var nextSuffix: [String: Int] = [:]

    init(in directory: URL) {
        self.directory = directory
        let existing = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        used = Set(existing.map { $0.lowercased() })
    }

    mutating func reserve(stem: String, suffix: String, unavailable: Bool = false) -> URL {
        let name = stem + suffix
        let key = name.lowercased()
        if used.insert(key).inserted && !unavailable { return directory.appendingPathComponent(name) }
        var n = nextSuffix[key] ?? 2
        while true {
            let alternate = "\(stem)-\(n)\(suffix)"
            if used.insert(alternate.lowercased()).inserted {
                nextSuffix[key] = n + 1
                return directory.appendingPathComponent(alternate)
            }
            n += 1
        }
    }
}

extension AppState {
    struct BatchExportFrozenItem: Sendable {
        let id: UUID
        let displayName: String
        let sourceURL: URL
        let sourceStamp: PhotoSourceStamp?
        let clientProof: ClientExportProof?
        nonisolated var verification: ExportSourceVerification {
            ExportSourceVerification(id: id, url: sourceURL, copy: virtualCopyID, stamp: sourceStamp, client: clientProof)
        }
        let editDigest: Data?
        let virtualCopyID: UUID?
        let cameraModel: String
        let destinationURL: URL
        let preResolvedParams: EditParams?
        let preFailure: String?

        nonisolated init(id: UUID, name: String, url: URL, copy: UUID?, camera: String, destination: URL,
                         current: EditParams?, allowOriginal: Bool, cancelled: Bool, previous: BatchExportItemOutcome? = nil,
                         loaded: ExportSourceVerification? = nil, proof: ClientExportProof? = nil) {
            self.id = id
            displayName = name
            sourceURL = url
            // Never rebase a retry, an open photo or a client row on the file
            // that happens to be at the path when the worker starts.
            clientProof = previous == nil ? proof : previous?.clientProof
            if let previous {
                sourceStamp = previous.sourceStamp
            } else if let proof {
                sourceStamp = proof.stamp
            } else if let loaded, loaded.url.standardizedFileURL == url.standardizedFileURL {
                sourceStamp = loaded.stamp
            } else {
                sourceStamp = PhotoSourceStamp.capture(url)
            }
            virtualCopyID = copy
            cameraModel = camera
            destinationURL = destination
            var parameters: EditParams?
            var failure: String?
            var recipe = previous?.editDigest
            let source = ExportSourceVerification(id: id, url: url, copy: copy, stamp: sourceStamp, client: clientProof)
            do {
                try source.validate()
                if let loaded, loaded.url.standardizedFileURL == url.standardizedFileURL,
                   loaded.stamp != sourceStamp { throw source.failure }
            } catch {
                failure = error.localizedDescription
            }
            if failure == nil && !cancelled {
                do {
                    // Validate the actual target even if the focused row already has an in-memory edit.
                    let disk = try SidecarStore.resolveExportParams(for: url, virtualCopyID: copy, cameraModel: camera)
                    parameters = current ?? disk
                } catch {
                    if copy == nil && allowOriginal { parameters = EditParams() }
                    else { failure = error.localizedDescription }
                }
            }
            if let parameters {
                // Re-read edits on resume, but never silently switch to another
                // recipe or to defaults if a sidecar disappeared.
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                if let encoded = try? encoder.encode(parameters) {
                    let digest = Data(SHA256.hash(data: encoded))
                    if let recipe, recipe != digest {
                        failure = L10n.tr("编辑已变化，请核对后重新发起导出。")
                    } else { recipe = digest }
                } else {
                    failure = L10n.tr("无法保存导出参数，请检查照片编辑。")
                }
            }
            editDigest = recipe
            preResolvedParams = parameters
            preFailure = failure
        }

        nonisolated func outcome(_ status: BatchExportItemOutcome.Status) -> BatchExportItemOutcome {
            // A rename can preserve the UI id. Validate the actual new URL in
            // init, but keep the approved path in the journal even on failure.
            // Otherwise a correctly rejected row looks like a corrupt plan.
            BatchExportItemOutcome(id: id, displayName: displayName, sourceURL: clientProof?.sourceURL ?? sourceURL,
                                   virtualCopyID: virtualCopyID, cameraModel: cameraModel,
                                   destinationURL: destinationURL, status: status,
                                   sourceStamp: sourceStamp, editDigest: editDigest, clientProof: clientProof)
        }
    }

    nonisolated static func freezeBatchItems(
        _ list: [PhotoItem], destinations: [URL], currentPhotoID: UUID?, currentParams: EditParams,
        approvedOriginalIDs: Set<UUID>, cancellation: WorkspaceCancellation,
        loaded: ExportSourceVerification? = nil, proofs: [UUID: ClientExportProof] = [:]
    ) -> [BatchExportFrozenItem] {
        zip(list, destinations).map { photo, destination in
            BatchExportFrozenItem(id: photo.id, name: photo.displayName, url: photo.url, copy: photo.virtualCopyID,
                                  camera: photo.cameraModel, destination: destination,
                                  current: photo.id == currentPhotoID ? currentParams : nil,
                                  allowOriginal: approvedOriginalIDs.contains(photo.id), cancelled: cancellation.cancelled,
                                  loaded: loaded, proof: proofs[photo.id])
        }
    }

    nonisolated static func freezeRetries(
        _ selected: [BatchExportItemOutcome], directory: URL, fileExtension: String, focused: SyncTarget.Identity?,
        currentParams: EditParams, cancellation: WorkspaceCancellation, loaded: ExportSourceVerification? = nil
    ) -> [BatchExportFrozenItem] {
        var names = ExportNames(in: directory)
        return selected.map { previous in
            let dest = previous.destinationURL
            let ext = dest.pathExtension.isEmpty ? fileExtension : dest.pathExtension
            let cancelled = cancellation.cancelled || Task.isCancelled
            let next = cancelled ? dest : names.reserve(stem: dest.deletingPathExtension().lastPathComponent,
                                                       suffix: ext.isEmpty ? "" : "." + ext,
                                                       unavailable: FileManager.default.fileExists(atPath: dest.path))
            let identity = SyncTarget.Identity(url: previous.sourceURL, copyID: previous.virtualCopyID)
            return BatchExportFrozenItem(id: previous.id, name: previous.displayName, url: previous.sourceURL,
                                         copy: previous.virtualCopyID, camera: previous.cameraModel, destination: next,
                                         current: focused == identity ? currentParams : nil,
                                         allowOriginal: false, cancelled: cancelled, previous: previous, loaded: loaded)
        }
    }

    nonisolated static func resolveBatchExportDestinations(for list: [PhotoItem], in dir: URL, format: String) -> [URL] {
        var groupCount: [String: Int] = [:]
        var distinctExts: [String: Set<String>] = [:]
        var parts: [(baseName: String, lowerKey: String, srcExt: String)] = []
        parts.reserveCapacity(list.count)

        for it in list {
            let baseName = suggestedExportBaseName(for: it)
            let lowerKey = baseName.lowercased()
            let srcExt = it.url.pathExtension.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            groupCount[lowerKey, default: 0] += 1
            if !srcExt.isEmpty {
                distinctExts[lowerKey, default: []].insert(srcExt)
            }
            parts.append((baseName: baseName, lowerKey: lowerKey, srcExt: srcExt))
        }

        var tmpSettings = ExportSettings(); tmpSettings.format = format
        let canonicalExt = tmpSettings.canonicalFileExtension
        let extPart = canonicalExt.isEmpty ? "" : ".\(canonicalExt)"
        var names = ExportNames(in: dir)
        var result: [URL] = []
        result.reserveCapacity(list.count)

        for entry in parts {
            let hasMultiExtConflict = (groupCount[entry.lowerKey, default: 0] >= 2)
                && ((distinctExts[entry.lowerKey]?.count ?? 0) >= 2)
                && !entry.srcExt.isEmpty
            let candidate = hasMultiExtConflict ? "\(entry.baseName)_\(entry.srcExt)" : entry.baseName

            result.append(names.reserve(stem: candidate, suffix: extPart))
        }
        return result
    }

    nonisolated static func batchExportConcurrency(
        for settings: ExportSettings,
        physicalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory
    ) -> Int {
        if settings.exportHDR || (settings.format.lowercased() == "tiff" && settings.tiffBitDepth >= 16) {
            return 1
        }
        if settings.maxLongEdge == 0 || settings.maxLongEdge > 2560 {
            return physicalMemoryBytes < 24 * 1024 * 1024 * 1024 ? 1 : 2
        }
        return 3
    }
}
