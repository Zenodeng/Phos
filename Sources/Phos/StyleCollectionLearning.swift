import Foundation

#if !PHOS_TESTING || PHOS_APP_TESTING
extension StyleCollection {
    func validate(_ selected: Set<UUID>? = nil) throws {
        let chosen = included.filter { selected?.contains($0.id) ?? true }
        guard chosen.count <= remaining else { throw StyleProfileStore.Failure.full }
        if let selected, chosen.count != selected.count { throw Issue.changed }
        guard !chosen.isEmpty || !removed.isEmpty else { throw Issue.noChange }
        if mode == .references {
            guard currentReferences.count >= 2 else { throw Issue.notEnough }
            guard Set(currentReferences.map(\.look.monochrome)).count == 1 else { throw Issue.mixed }
        }
        var used = Set<SourceKey>(), prints = Set<Data>()
        var index = XMPSidecar.SiblingIndex()
        for row in chosen {
            try Task.checkCancellation()
            guard prints.insert(row.file.digest).inserted else { throw Issue.duplicate }
            guard row.file.unchanged else { throw Issue.changed }
            if let issue = blockingIssue(row) { throw issue }
            if mode == .pairs {
                guard let src = row.original, let key = row.key,
                      src.choices.contains(where: { $0.id == row.choice?.id }),
                      src.version == StyleInputVersion(src.asset.url, index: &index) else { throw Issue.changed }
                guard used.insert(key).inserted else { throw Issue.sameSource }
            }
        }
    }

    private static func solve(_ row: Row) async throws -> Solved {
        guard row.included, !row.ambiguous, let src = row.original, let choice = row.choice,
              row.file.unchanged, src.asset.unchanged else { throw Issue.unconfirmed }
        if let cached = row.solved, cached.source.id == src.id, cached.reference.id == row.file.id,
           cached.version == src.version, let receipt = cached.exemplar.origin?.receipt,
           receipt.matches(src.asset.digest, copy: choice.copyID), receipt.referenceDigest == row.file.digest,
           receipt.baseDigest == (try StyleEstimateReceipt.fingerprint(choice.params)) { return cached }
        let input = StylePairEstimator.Input(original: src.asset.url, originalStamp: src.asset.stamp,
                                             reference: row.file.url, referenceStamp: row.file.stamp,
                                             photoID: src.id, copyID: choice.copyID, base: choice.params)
        let estimate = try autoreleasepool { try StylePairEstimator.estimate(input) }
        try Task.checkCancellation()
        guard estimate.sourceDigest == src.asset.digest, estimate.referenceDigest == row.file.digest,
              input.unchanged else { throw Issue.changed }
        let origin = StyleSampleOrigin(photoDigest: src.asset.digest, copyID: choice.copyID, estimated: true,
                                       receipt: try estimate.receipt(for: estimate.params),
                                       adjustedAfterEstimate: false, confirmedPair: false,
                                       referenceName: row.file.name, versionName: choice.name)
        let values = await PersonalStyleEngine.extractExemplars(from: [(input.original, estimate.params, nil)],
                                                              origins: [origin], progress: nil)
        try Task.checkCancellation()
        guard input.unchanged, let value = values.first else { throw Issue.unreadable }
        return Solved(source: src.asset, reference: row.file, version: src.version, exemplar: value,
                      before: estimate.before, after: estimate.after)
    }

    /// Returning this value has no side effects. Only a second, explicit
    /// user action can publish it. A failed row never becomes an exemplar.
    func prepare(progress: Progress? = nil) async throws -> Self {
        try validate()
        var result = self
        result.draft = nil
        var ok = Set<UUID>(), failures = 0
        let name = input.name.trimmingCharacters(in: .whitespacesAndNewlines)
        var profile = previous?.profile ?? PersonalStyleProfile(name: name.isEmpty ? L10n.tr("我的风格") : name)
        let count = selectedCount
        switch mode {
        case .references:
            let auto = previous?.profile.finishedStyle?.autoFirst ?? (input.autoFirst && currentReferences.first?.look.monochrome == false)
            let learned = FinishedStyle(samples: currentReferences, autoFirst: auto)
            guard learned.valid else { throw Issue.duplicate }
            profile.finishedStyle = learned
            ok = Set(included.map(\.id))
            progress?(count, count)
        case .pairs:
            var samples = profile.exemplars.filter { !removed.contains($0.id) }
            for i in rows.indices where rows[i].included {
                try Task.checkCancellation()
                let row = rows[i]
                do {
                    let pair = try await Self.solve(row)
                    if samples.contains(where: { old in
                        guard let src = pair.exemplar.origin, old.origin?.sameVersionSource(as: src) == true else { return false }
                        return old.params == pair.exemplar.params || old.origin?.receipt?.referenceDigest == row.file.digest
                    }) { throw Issue.alreadySaved }
                    samples.append(pair.exemplar)
                    result.rows[i].solved = pair
                    result.rows[i].failure = nil
                    ok.insert(row.id)
                } catch is CancellationError { throw CancellationError() }
                catch Issue.changed { throw Issue.changed }
                catch StylePairEstimator.Failure.changed { throw Issue.changed }
                catch {
                    result.rows[i].failure = error.localizedDescription
                    failures += 1
                }
                progress?(ok.count + failures, count)
            }
            guard !samples.isEmpty, !ok.isEmpty || (count == 0 && !removed.isEmpty) else {
                result.message = Issue.noMatches.localizedDescription
                return result
            }
            try Task.checkCancellation()
            let trained = PersonalStyleNeuralTrainer.train(exemplars: samples)
            profile.exemplars = samples
            profile.neuralModel = trained.model
            profile.trainingMetrics = trained.metrics
        }
        try Task.checkCancellation()
        guard profile.sampleCount == kept + ok.count else { throw Issue.changed }
        profile.updatedAt = Date()
        let data = try StyleProfileStore.encode(profile)
        let prepared = try StyleProfileStore.Prepared(data, id: profile.id)
        try result.validate(ok)
        result.draft = Draft(prepared: prepared, count: profile.sampleCount, added: ok.count,
                             removed: removed.count, failures: failures, successful: ok, revision: revision)
        result.message = ""
        return result
    }

    func publish() throws -> PersonalStyleProfile {
        guard let draft, draft.revision == revision else { throw Issue.changed }
        let prepared = draft.prepared
        guard previous?.profile.id == input.destination,
              draft.count == kept + draft.added,
              draft.added == draft.successful.count,
              draft.removed == removed.count,
              draft.count == prepared.profile.sampleCount else { throw Issue.changed }
        try validate(draft.successful)
        try StyleProfileStore.publish(id: prepared.profile.id, prepared: prepared, replacing: previous,
                                      in: input.directory, validate: {
            try validate(draft.successful)
        })
        return prepared.profile
    }
}
#endif
