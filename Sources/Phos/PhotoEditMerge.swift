import Foundation

extension EditParams {
    /// Only combine independently adjusted tone and color controls. Overlapping
    /// changes, or different configurations of coupled controls (white balance,
    /// crop, lens, masks, etc.) retain the normal conflict snapshot behavior.
    func mergingIndependentSliders(from disk: EditParams, relativeTo base: EditParams) -> EditParams? {
        let independent: [WritableKeyPath<EditParams, Double>] = [
            \.exposure, \.contrast, \.highlights, \.shadows, \.whites, \.blacks,
            \.clarity, \.texture, \.dehaze, \.vibrance, \.saturation
        ]
        var result = self
        var other = disk
        for key in independent {
            let local = self[keyPath: key], remote = disk[keyPath: key]
            guard local != remote else { continue }
            let initial = base[keyPath: key]
            if local == initial {
                result[keyPath: key] = remote
            } else if remote == initial {
                other[keyPath: key] = local
            } else {
                return nil
            }
        }
        return result == other ? result : nil
    }
}

/// Immutable input for a three-way merge. It never contains an AppState or
/// sends updates to a window. The main actor alone decides whether to commit.
struct PhotoEditCapture: Sendable {
    let it: PhotoItem
    let edit: AppState.PersistedPhotoSnapshot
    let base: AppState.PersistedPhotoSnapshot?
    let currentVirtualCopies: [VirtualCopy]

    struct ThreeWayMergeResult: Sendable {
        var sidecar: Sidecar
        let mergedParams: EditParams
        let mergedRating: Int
        let mergedPicked: Bool
        let mergedRejected: Bool
        let mergedLabel: ColorLabel
        let mergedKeywords: [String]
        let mergedSnapshots: [EditSnapshot]
        let conflicts: [String]
    }

    typealias Saved = (existing: Sidecar?, merged: ThreeWayMergeResult)
    typealias Plan = SidecarStore.Prepared<Saved>

    func changes(_ existing: Sidecar?) throws -> (Sidecar, Saved) {
        if let id = it.virtualCopyID, existing?.virtualCopies.contains(where: { $0.id == id }) != true {
            throw CocoaError(.fileReadNoSuchFile)
        }
        var merged = merge(existing)
        let copy = it.virtualCopyID
        let disk = existing?.resume(for: copy)
        let unchangedLocally = base?.params == edit.params && base?.continuity == edit.continuity
        let diskParams: EditParams?
        if let copy {
            diskParams = existing?.virtualCopies.first(where: { $0.id == copy })?.params
        } else {
            diskParams = existing?.params
        }
        // A metadata-only change must not reattach obsolete AI state to a
        // different window's edit. A slider merge keeps independent offsets.
        if unchangedLocally && diskParams == merged.mergedParams {
            merged.sidecar.setResume(disk, for: copy)
        } else if let state = edit.continuity, !state.isEmpty,
                  let stamp = PhotoSourceStamp.capture(it.url) {
            let value = try PhotoEditResume(photo: stamp, copy: copy, params: merged.mergedParams, state: state)
            merged.sidecar.setResume(value, for: copy)
        } else {
            merged.sidecar.setResume(nil, for: copy)
        }
        return (merged.sidecar, (existing, merged))
    }

    private func merge(_ existing: Sidecar?) -> ThreeWayMergeResult {
        let params = edit.params
        let currentKeywords = edit.keywords
        let snapshots = edit.snapshots

        func mergeKeywords(disk: [String]) -> [String] {
            guard let base else {
                var out = currentKeywords
                for kw in disk where !out.contains(kw) { out.append(kw) }
                return out
            }
            let localChanged = currentKeywords != base.keywords
            let diskChanged = disk != base.keywords
            if !localChanged && diskChanged { return disk }
            if localChanged && diskChanged && currentKeywords != disk {
                let removed = Set(base.keywords).subtracting(currentKeywords)
                var merged = currentKeywords
                for kw in disk where !removed.contains(kw) && !merged.contains(kw) {
                    merged.append(kw)
                }
                return merged
            }
            return currentKeywords
        }

        func mergeSnapshots(disk: [EditSnapshot]) -> [EditSnapshot] {
            guard let base else {
                var merged = snapshots
                let existingIDs = Set(merged.map(\.id))
                for s in disk where !existingIDs.contains(s.id) { merged.append(s) }
                return merged
            }
            let localChanged = snapshots != base.snapshots
            let diskChanged = disk != base.snapshots
            if !localChanged && diskChanged { return disk }
            if localChanged && diskChanged && snapshots != disk {
                let removedIDs = Set(base.snapshots.map(\.id)).subtracting(snapshots.map(\.id))
                var merged = snapshots
                let seenIDs = Set(merged.map(\.id))
                for s in disk where !removedIDs.contains(s.id) && !seenIDs.contains(s.id) {
                    merged.append(s)
                }
                return merged
            }
            return snapshots
        }

        func resolveFields(
            diskParams: EditParams,
            diskRating: Int,
            diskPicked: Bool,
            diskRejected: Bool,
            diskLabel: ColorLabel,
            diskKeywords: [String],
            diskSnapshots: [EditSnapshot]
        ) -> (params: EditParams, rating: Int, picked: Bool, rejected: Bool, label: ColorLabel, keywords: [String], snapshots: [EditSnapshot], conflicts: [String]) {
            var conflicts: [String] = []
            var outSnapshots = mergeSnapshots(disk: diskSnapshots)
            let outKeywords = mergeKeywords(disk: diskKeywords)

            let baseParams = base?.params ?? EditParams()
            let localParamsChanged = (base == nil) ? (params != diskParams) : (params != baseParams)
            let diskParamsChanged = (diskParams != baseParams)
            let outParams: EditParams
            if let base, !(params != base.params) && diskParamsChanged {
                outParams = diskParams
            } else if base != nil && localParamsChanged && diskParamsChanged && params != diskParams,
                      let combined = params.mergingIndependentSliders(from: diskParams, relativeTo: baseParams) {
                outParams = combined
            } else if base != nil && localParamsChanged && diskParamsChanged && params != diskParams {
                outParams = params
                if !outSnapshots.contains(where: { $0.params == diskParams }) {
                    let df = DateFormatter()
                    df.dateFormat = "HH:mm:ss"
                    let backupName = "并发冲突备份 (\(df.string(from: Date())))"
                    outSnapshots.append(EditSnapshot(name: backupName, params: diskParams))
                }
                conflicts.append(L10n.tr("参数调整（已将另一版本存为快照）"))
            } else {
                outParams = params
            }

            func resolveScalar<T: Equatable>(local: T, baseVal: T?, diskVal: T, name: String) -> T {
                guard let baseVal else { return local }
                let localChanged = local != baseVal
                let diskChanged = diskVal != baseVal
                if !localChanged && diskChanged { return diskVal }
                if localChanged && diskChanged && local != diskVal {
                    conflicts.append(name)
                    return local
                }
                return local
            }

            // 本地「持久」星级：展示补星不参与三方合并，也不得落盘。
            let outRating = resolveScalar(local: it.persistedRating, baseVal: base?.rating, diskVal: diskRating, name: L10n.tr("星级"))
            var outPicked = resolveScalar(local: it.picked, baseVal: base?.picked, diskVal: diskPicked, name: L10n.tr("精选旗标"))
            var outRejected = resolveScalar(local: it.rejected, baseVal: base?.rejected, diskVal: diskRejected, name: L10n.tr("淘汰状态"))
            if outPicked && outRejected {
                if let base, it.rejected != base.rejected && it.rejected {
                    outPicked = false
                } else {
                    outRejected = false
                }
            }
            let outLabel = resolveScalar(local: it.colorLabel, baseVal: base?.colorLabel, diskVal: diskLabel, name: L10n.tr("色标"))
            return (outParams, outRating, outPicked, outRejected, outLabel, outKeywords, outSnapshots, conflicts)
        }

        if let vcID = it.virtualCopyID {
            var disk = existing ?? Sidecar(params: EditParams())
            var copies = disk.virtualCopies
            if let idx = copies.firstIndex(where: { $0.id == vcID }) {
                let dvc = copies[idx]
                let resolved = resolveFields(
                    diskParams: dvc.params, diskRating: dvc.rating, diskPicked: dvc.picked,
                    diskRejected: dvc.rejected, diskLabel: dvc.colorLabel,
                    diskKeywords: disk.keywords, diskSnapshots: dvc.snapshots
                )
                copies[idx].params = resolved.params
                copies[idx].snapshots = resolved.snapshots
                copies[idx].rating = resolved.rating
                copies[idx].picked = resolved.picked
                copies[idx].colorLabel = resolved.label
                copies[idx].rejected = resolved.rejected
                disk.virtualCopies = copies
                disk.keywords = resolved.keywords
                return ThreeWayMergeResult(
                    sidecar: disk, mergedParams: resolved.params, mergedRating: resolved.rating,
                    mergedPicked: resolved.picked, mergedRejected: resolved.rejected, mergedLabel: resolved.label,
                    mergedKeywords: resolved.keywords, mergedSnapshots: resolved.snapshots, conflicts: resolved.conflicts
                )
            } else {
                copies.append(VirtualCopy(
                    id: vcID, name: it.virtualCopyName ?? "副本",
                    params: params, rating: it.persistedRating, picked: it.picked,
                    colorLabel: it.colorLabel, rejected: it.rejected, snapshots: snapshots
                ))
                disk.virtualCopies = copies
                disk.keywords = currentKeywords
                return ThreeWayMergeResult(
                    sidecar: disk, mergedParams: params, mergedRating: it.persistedRating,
                    mergedPicked: it.picked, mergedRejected: it.rejected, mergedLabel: it.colorLabel,
                    mergedKeywords: currentKeywords, mergedSnapshots: snapshots, conflicts: []
                )
            }
        } else if let disk = existing {
            let resolved = resolveFields(
                diskParams: disk.params, diskRating: disk.rating, diskPicked: disk.picked,
                diskRejected: disk.rejected, diskLabel: disk.colorLabel,
                diskKeywords: disk.keywords, diskSnapshots: disk.snapshots
            )
            let sc = Sidecar(
                params: resolved.params, rating: resolved.rating, picked: resolved.picked,
                snapshots: resolved.snapshots, colorLabel: resolved.label, rejected: resolved.rejected,
                keywords: resolved.keywords, virtualCopies: disk.virtualCopies
            )
            return ThreeWayMergeResult(
                sidecar: sc, mergedParams: resolved.params, mergedRating: resolved.rating,
                mergedPicked: resolved.picked, mergedRejected: resolved.rejected, mergedLabel: resolved.label,
                mergedKeywords: resolved.keywords, mergedSnapshots: resolved.snapshots, conflicts: resolved.conflicts
            )
        } else {
            let sc = Sidecar(
                params: params, rating: it.persistedRating, picked: it.picked, snapshots: snapshots,
                colorLabel: it.colorLabel, rejected: it.rejected,
                keywords: currentKeywords, virtualCopies: currentVirtualCopies
            )
            return ThreeWayMergeResult(
                sidecar: sc, mergedParams: params, mergedRating: it.persistedRating,
                mergedPicked: it.picked, mergedRejected: it.rejected, mergedLabel: it.colorLabel,
                mergedKeywords: currentKeywords, mergedSnapshots: snapshots, conflicts: []
            )
        }
    }
}
