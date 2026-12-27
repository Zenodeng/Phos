import Foundation

/// Indexes are scoped to the exact row layout. A single source may have several virtual copies.
struct PhotoLibraryLookup: Sendable {
    var byID: [UUID: Int] = [:]
    var byURL: [URL: [Int]] = [:]
    var attached = Set<UUID>()
    var byCanonicalPath: [String: [Int]]?

    init(_ rows: [PhotoItem]) {
        byID.reserveCapacity(rows.count)
        byURL.reserveCapacity(rows.count)
        for (index, item) in rows.enumerated() {
            byID[item.id] = index
            byURL[item.url, default: []].append(index)
            if item.thumb != nil { attached.insert(item.id) }
        }
    }

    static func order(_ indices: [Int], rows: [PhotoItem], sortKey: PhotoSortKey, sortAscending: Bool,
                      cullMetrics: [UUID: PhotoCullMetrics], cancellable: Bool = false) -> [Int] {
        guard indices.count > 1 else { return indices }
        let names = sortKey == .fileName ? rows.map { $0.url.lastPathComponent } : []
        let paths = sortKey == .fileName ? [] : rows.map { $0.url.path }
        var comparisons = 0
        return (try? indices.sorted { aIdx, bIdx in
            if cancellable {
                comparisons &+= 1
                if comparisons & 255 == 0 { try Task.checkCancellation() }
            }
            let a = rows[aIdx], b = rows[bIdx]
            let cmp: ComparisonResult
            switch sortKey {
            case .fileName:
                let leaf = names[aIdx].localizedStandardCompare(names[bIdx])
                cmp = leaf == .orderedSame ? a.url.path.localizedStandardCompare(b.url.path) : leaf
            case .captureDate:
                let da = a.captureDate ?? .distantPast
                let db = b.captureDate ?? .distantPast
                cmp = da == db ? paths[aIdx].localizedStandardCompare(paths[bIdx]) : (da < db ? .orderedAscending : .orderedDescending)
            case .rating:
                cmp = a.rating == b.rating ? paths[aIdx].localizedStandardCompare(paths[bIdx]) : (a.rating < b.rating ? .orderedAscending : .orderedDescending)
            case .cullScore:
                let sa = cullMetrics[a.id]?.overallScore ?? -1
                let sb = cullMetrics[b.id]?.overallScore ?? -1
                cmp = sa == sb ? paths[aIdx].localizedStandardCompare(paths[bIdx]) : (sa < sb ? .orderedAscending : .orderedDescending)
            case .fileSize:
                cmp = a.fileSize == b.fileSize ? paths[aIdx].localizedStandardCompare(paths[bIdx]) : (a.fileSize < b.fileSize ? .orderedAscending : .orderedDescending)
            case .colorLabel:
                let ca = ColorLabel.allCases.firstIndex(of: a.colorLabel) ?? 0
                let cb = ColorLabel.allCases.firstIndex(of: b.colorLabel) ?? 0
                cmp = ca == cb ? paths[aIdx].localizedStandardCompare(paths[bIdx]) : (ca < cb ? .orderedAscending : .orderedDescending)
            }
            if cmp == .orderedSame { return aIdx < bIdx }
            return sortAscending ? (cmp == .orderedAscending) : (cmp == .orderedDescending)
        }) ?? []
    }
}

extension PhotoItem {
    func matchesLibraryQuery(_ query: String, search: SemanticSearchEngine.Query, metrics: PhotoCullMetrics?) -> Bool {
        (virtualCopyName?.localizedStandardContains(query) ?? false)
            || cameraSerial.localizedStandardContains(query)
            || search.matches(metrics: metrics, fileName: url.lastPathComponent,
                              keywords: keywords, camera: cameraModel, lens: lensModel)
    }

    /// Read disk metadata without losing display-only paired RAW ratings.
    func adopting(_ record: Sidecar) -> PhotoItem {
        var row = self
        row.keywords = record.keywords
        if let copyID = virtualCopyID {
            guard let copy = record.virtualCopies.first(where: { $0.id == copyID }) else { return row }
            row.virtualCopyName = copy.name
            row.rating = copy.rating
            row.ratingIsDisplayFill = false
            row.picked = copy.picked
            row.rejected = copy.rejected
            row.colorLabel = copy.colorLabel
            row.hasEdits = copy.params != EditParams()
        } else {
            row.adoptPersistedRating(record.rating)
            row.picked = record.picked
            row.rejected = record.rejected
            row.colorLabel = record.colorLabel
            row.hasEdits = record.params != EditParams()
        }
        return row
    }
}
