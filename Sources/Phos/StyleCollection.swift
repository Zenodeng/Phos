import Foundation
import CoreImage

#if !PHOS_TESTING || PHOS_APP_TESTING
struct StyleCollection: Identifiable, Sendable {
    typealias Index = StyleCollectionIndex
    typealias Asset = Index.Asset
    typealias Issue = Index.Issue
    typealias Snapshot = StyleProfileStore.Snapshot
    typealias Progress = @Sendable (Int, Int) -> Void

    enum Mode: Hashable, Sendable { case references, pairs }
    enum Filter: Hashable { case all, included, review }

    struct Version: Identifiable, Sendable {
        let id = UUID()
        let name: String
        let copyID: UUID?
        let params: EditParams
    }

    struct Original: Identifiable, Sendable {
        let asset: Asset
        let version: StyleInputVersion
        let choices: [Version]
        var id: UUID { asset.id }

        static func read(_ url: URL, index: inout XMPSidecar.SiblingIndex) throws -> Original {
            guard let ver = StyleInputVersion(url, index: &index) else { throw Issue.unreadable }
            let asset = try Asset.read(url, original: true)
            var choices = [Version(name: L10n.tr("未调整原图"), copyID: nil, params: EditParams())]
            // Use only a distinct, on-disk Phos record the user selects.
            // Opening a file here must never switch versions or flush edits.
            if let json = ver.json, json.identity.size <= 32 * 1024 * 1024,
               (!ver.sibling || ver.jsonURL == SidecarStore.url(for: url)),
               let record = try? SidecarStore.read(for: url) {
                choices.append(Version(name: L10n.tr("主图 · 已保存"), copyID: nil, params: record.params))
                for copy in record.virtualCopies {
                    choices.append(Version(name: L10n.tr("副本") + " · " + copy.name, copyID: copy.id, params: copy.params))
                }
            }
            guard ver.photo == asset.stamp, StyleInputVersion(url, index: &index) == ver else { throw Issue.changed }
            return Original(asset: asset, version: ver, choices: choices)
        }
    }

    struct Row: Identifiable, Sendable {
        let file: Asset
        var id: UUID { file.id }
        var original: Original?
        var choice: Version?
        var suggested: Index.Suggestion?
        var handPicked = false
        var included = false
        var outlier = false
        var nearDuplicate = false
        var oldSample = false
        var failure: String?
        var solved: Solved?

        var ambiguous: Bool { !handPicked && suggested?.clear == false }
        var isMono: Bool { file.sample?.look.monochrome == true }

        mutating func match(_ src: Original?, manual: Bool) {
            original = src
            choice = src?.choices.first
            handPicked = manual
            included = false
            solved = nil
            failure = nil
        }
        var key: SourceKey? {
            guard let original, let choice else { return nil }
            return SourceKey(digest: original.asset.digest, copyID: choice.copyID)
        }
    }

    struct SourceKey: Hashable, Sendable {
        let digest: Data
        let copyID: UUID?
    }

    struct Rejection: Identifiable, Sendable {
        let id = UUID()
        let url: URL
        let issue: Issue
        let isOriginal: Bool
    }

    struct Input: Sendable {
        var exports: [URL] = []
        var originals: [URL] = []
        var mode: Mode = .references
        var destination: UUID?
        var directory: URL
        var name: String
        var autoFirst = false
        var rejected = [Rejection]()
    }

    struct Solved: Sendable {
        let source: Asset
        let reference: Asset
        let version: StyleInputVersion
        let exemplar: PersonalStyleExemplar
        let before: Double
        let after: Double
    }

    struct Draft: Sendable {
        let prepared: StyleProfileStore.Prepared
        let count: Int
        let added: Int
        let removed: Int
        let failures: Int
        let successful: Set<UUID>
        let revision: UUID
    }

    let id = UUID()
    var input: Input
    let previous: Snapshot?
    var rows = [Row]()
    var sources = [Original]()
    var rejected = [Rejection]()
    var revision = UUID()
    var draft: Draft?
    var removed = Set<UUID>()
    var message = ""
    var strength = 1.0
    var mode: Mode { input.mode }
    var name: String { previous?.profile.name ?? input.name }
    var kept: Int { (previous?.profile.sampleCount ?? 0) - removed.count }
    var included: [Row] { rows.filter(\.included) }
    var remaining: Int { max(0, StyleProfileStore.limit - kept) }
    var selectedCount: Int { rows.filter(\.included).count }
    var missing: Int { rows.filter { $0.original == nil }.count }
    var unclaimed: [Original] {
        let used = Set(rows.compactMap { $0.original?.id })
        return sources.filter { !used.contains($0.id) }
    }
    var currentReferences: [FinishedStyle.Sample] {
        let old = previous?.profile.finishedStyle?.samples.filter { !removed.contains($0.id) } ?? []
        return old + included.compactMap(\.file.sample)
    }
    var canPrepare: Bool {
        let count = selectedCount
        if count > remaining || (count == 0 && removed.isEmpty) { return false }
        if mode == .references {
            let colors = Set(currentReferences.map(\.look.monochrome))
            return kept + count >= 2 && colors.count == 1
        }
        return kept + count > 0
    }

    mutating func invalidate() {
        draft = nil
        message = ""
        revision = UUID()
    }

    mutating func invalidateChangedFiles() {
        draft = nil
        revision = UUID()
        var index = XMPSidecar.SiblingIndex()
        for i in rows.indices {
            let row = rows[i]
            let srcChanged = row.original.map { StyleInputVersion($0.asset.url, index: &index) != $0.version } ?? false
            if srcChanged || !row.file.unchanged {
                rows[i].included = false
                rows[i].solved = nil
                rows[i].failure = Issue.changed.localizedDescription
            }
        }
    }

    mutating func chooseSource(_ original: Original?, for id: UUID) {
        guard mode == .pairs, let i = rows.firstIndex(where: { $0.id == id }) else { return }
        invalidate()
        rows[i].match(original, manual: true)
    }

    mutating func chooseVersion(_ version: UUID, for id: UUID) {
        guard mode == .pairs, let i = rows.firstIndex(where: { $0.id == id }),
              let selected = rows[i].original?.choices.first(where: { $0.id == version }) else { return }
        invalidate()
        rows[i].included = false
        rows[i].solved = nil
        rows[i].failure = nil
        rows[i].choice = selected
    }

    func compatiblePrior(_ row: Row) -> [PersonalStyleExemplar] {
        guard let key = row.key else { return [] }
        return previous?.profile.exemplars.filter { value in
            guard !removed.contains(value.id) else { return false }
            if let origin = value.origin { return origin.photoDigest == key.digest && origin.copyID == key.copyID }
            return value.fileName.localizedCaseInsensitiveCompare(row.original?.asset.name ?? "") == .orderedSame
        } ?? []
    }

    func blockingIssue(_ row: Row) -> Issue? {
        if mode == .references {
            if row.oldSample { return .alreadySaved }
            if let old = previous?.profile.finishedStyle?.samples.first, old.look.monochrome != row.isMono { return .mixed }
        } else {
            guard let key = row.key, let original = row.original,
                  !row.ambiguous else { return .unconfirmed }
            if original.asset.digest == row.file.digest { return .duplicate }
            if rows.contains(where: { $0.id != row.id && $0.included && $0.key == key }) { return .sameSource }
            if compatiblePrior(row).contains(where: { $0.origin?.receipt?.referenceDigest == row.file.digest }) {
                return .alreadySaved
            }
        }
        return nil
    }

    mutating func include(_ id: UUID, _ selected: Bool) throws {
        guard let i = rows.firstIndex(where: { $0.id == id }) else { throw Issue.changed }
        let row = rows[i]
        if selected {
            if let issue = blockingIssue(row) { throw issue }
            guard row.file.unchanged, row.original?.asset.unchanged != false else { throw Issue.changed }
            var index = XMPSidecar.SiblingIndex()
            if let src = row.original, src.version != StyleInputVersion(src.asset.url, index: &index) { throw Issue.changed }
            if mode == .references, let other = included.first, other.isMono != row.isMono { throw Issue.mixed }
        }
        invalidate()
        rows[i].included = selected
        rows[i].failure = nil
    }

    mutating func selectGroup(_ mono: Bool?) {
        invalidate()
        for i in rows.indices {
            let row = rows[i]
            rows[i].included = mode == .references && !row.oldSample && !row.outlier && !row.nearDuplicate
                && row.isMono == mono && (previous?.profile.finishedStyle?.samples.first?.look.monochrome ?? mono) == mono
        }
    }

    mutating func removeSample(_ id: UUID) {
        let prior = previous?.profile
        guard prior?.exemplars.contains(where: { $0.id == id }) == true
                || prior?.finishedStyle?.samples.contains(where: { $0.id == id }) == true else { return }
        invalidate()
        if !removed.insert(id).inserted { removed.remove(id) }
    }
}
#endif
