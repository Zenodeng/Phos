import Foundation

#if !PHOS_TESTING || PHOS_APP_TESTING
extension StyleCollection {
    /// Manual file selections and folder scans share the same classifier.
    /// Never walk packages, hidden entries or symbolic links in a directory.
    static func expand(_ paths: [URL], originals: Bool, issues: inout [Rejection]) throws -> [URL] {
        var files = [URL]()
        var stack = paths
        var seen = Set<URL>()
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]
        while let url = stack.popLast() {
            try Task.checkCancellation()
            guard seen.insert(url.standardizedFileURL).inserted else { continue }
            do {
                let info = try url.resourceValues(forKeys: Set(keys))
                if info.isSymbolicLink == true || info.isPackage == true { continue }
                if info.isDirectory == true {
                    let children = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys,
                                                                               options: [.skipsHiddenFiles])
                    stack.append(contentsOf: children)
                } else if info.isRegularFile == true && Engine.browseSet.contains(url.pathExtension.lowercased()) {
                    files.append(url)
                }
            } catch {
                issues.append(Rejection(url: url, issue: .inaccessible, isOriginal: originals))
            }
            if files.count > 1000 { throw Issue.tooMany }
        }
        return files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    static func scan(_ request: Input, progress: Progress? = nil) throws -> StyleCollection {
        let previous = try request.destination.map { try StyleProfileStore.snapshot($0, in: request.directory) }
        if let profile = previous?.profile {
            guard profile.isReference == (request.mode == .references), profile.confirmedPair == nil else {
                throw Issue.incompatible
            }
        }
        var review = Self(input: request, previous: previous)
        review.rejected = request.rejected
        var issues = [Rejection]()
        let exports = try expand(request.exports, originals: false, issues: &issues)
        let originals = request.mode == .pairs ? try expand(request.originals, originals: true, issues: &issues) : []
        let total = exports.count + originals.count
        review.rejected += issues
        let prior = previous?.profile.finishedStyle?.samples ?? []
        let priorSHA = Set(prior.map(\.digest)), priorImage = Set(prior.map(\.imageDigest))
        var hashes = Set<Data>(), seenImages = Set<Data>()
        for (i, url) in exports.enumerated() {
            try Task.checkCancellation()
            do {
                let asset = try autoreleasepool { try Asset.read(url, original: false) }
                guard let sample = asset.sample else { throw Issue.flat }
                guard hashes.insert(asset.digest).inserted, seenImages.insert(sample.imageDigest).inserted
                else { throw Issue.duplicate }
                var row = Row(file: asset)
                row.oldSample = priorSHA.contains(sample.digest) || priorImage.contains(sample.imageDigest)
                if request.mode == .references && !row.oldSample {
                    // Treat a near-identical recompression as a suggestion
                    // to exclude, not proof that two photographs are equal.
                    row.nearDuplicate = review.rows.contains { other in
                        guard other.isMono == row.isMono, let old = other.file.sample,
                              old.look.distance(sample.look) < 0.22 else { return false }
                        let left = asset.fingerprint, right = other.file.fingerprint
                        guard abs(left.aspect / right.aspect - 1) < 0.01 else { return false }
                        let similarity = left.compare(right)
                        return similarity.light > 0.998 && similarity.edges > 0.985
                    }
                }
                review.rows.append(row)
            } catch is CancellationError { throw CancellationError() }
            catch { review.rejected.append(Rejection(url: url, issue: error as? Issue ?? .unreadable, isOriginal: false)) }
            progress?(i + 1, total)
        }
        switch request.mode {
        case .references:
            let options = review.rows.filter { !$0.oldSample && !$0.nearDuplicate }
            let mono = options.filter(\.isMono).count
            let target = prior.first?.look.monochrome ?? (2 * mono > options.count)
            var outliers = Set<UUID>()
            for group in [true, false] {
                let all = prior.filter { $0.look.monochrome == group }
                    + options.filter { $0.isMono == group }.compactMap(\.file.sample)
                outliers.formUnion(FinishedStyle.summarize(all)?.outliers ?? [])
            }
            for i in review.rows.indices {
                if let sample = review.rows[i].file.sample, outliers.contains(sample.id) { review.rows[i].outlier = true }
            }
            review.selectGroup(target)
        case .pairs:
            var index = XMPSidecar.SiblingIndex()
            var seen = Set<Data>()
            for (i, url) in originals.enumerated() {
                try Task.checkCancellation()
                do {
                    let original = try autoreleasepool { try Original.read(url, index: &index) }
                    guard seen.insert(original.asset.digest).inserted else { throw Issue.duplicate }
                    review.sources.append(original)
                } catch is CancellationError { throw CancellationError() }
                catch { review.rejected.append(Rejection(url: url, issue: error as? Issue ?? .unreadable, isOriginal: true)) }
                progress?(exports.count + i + 1, total)
            }
            let suggestions = try Index.suggestions(originals: review.sources.map(\.asset), exports: review.rows.map(\.file))
            let table = Dictionary(uniqueKeysWithValues: review.sources.map { ($0.id, $0) })
            for i in review.rows.indices {
                guard let hit = suggestions[review.rows[i].id] else { continue }
                review.rows[i].suggested = hit
                review.rows[i].match(table[hit.original], manual: false)
            }
        }
        try Task.checkCancellation()
        if review.rows.isEmpty && review.rejected.isEmpty && !request.exports.isEmpty {
            review.message = Issue.empty.localizedDescription
        }
        return review
    }
}
#endif
