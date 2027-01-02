import Foundation

#if !PHOS_TESTING || PHOS_APP_TESTING
@MainActor
extension AppState {
    func clearStyleLearning() {
        clearCollectionPreview()
        styleCollection = nil
        if !styleTrainingNote.isEmpty && status == styleTrainingNote { status = "" }
        styleTrainingOwner = nil
        styleTrainingProfileID = nil
        styleTrainingTask?.cancel()
        styleTrainingTask = nil
        styleTrainingRunning = false
        styleTrainingProgress = 0
        styleLearningReview = nil
        styleTrainingNote = ""
    }

    func cancelStyleProfileTraining() {
        clearStyleLearning()
        styleTrainingNote = L10n.tr("已取消风格学习")
        status = styleTrainingNote
    }

    func trainStyleProfile(name: String, fromFolder url: URL,
                           in directory: URL = PersonalStyleEngine.profilesDirectory) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let request = StyleLearningRequest(id: UUID(), appending: false, name: trimmed.isEmpty ? url.lastPathComponent : trimmed,
                                           folder: url, directory: directory)
        learn(request)
    }

    func reviewStyleFolder(_ url: URL, in directory: URL = PersonalStyleEngine.profilesDirectory) {
        learn(StyleLearningRequest(id: UUID(), appending: false, name: url.lastPathComponent,
                                   folder: url, directory: directory, reviewAll: true))
    }

    func saveStylePairSample(name: String, in directory: URL = PersonalStyleEngine.profilesDirectory) {
        guard let input = stylePair?.estimate?.input, let version = stylePair?.version,
              let next = stagedStylePair, next != params, input.unchanged else {
            invalidateStylePairPreview()
            stylePair?.message = StylePairEstimator.Failure.changed.localizedDescription
            return
        }
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !styleTrainingRunning, validStylePair(), stylePair?.confirmed == true,
              let receipt = try? stylePair?.estimate?.receipt(for: next) else { return }
        let candidate = StyleEstimateSample(input: input, version: version, params: next, receipt: receipt)
        learn(StyleLearningRequest(id: UUID(), appending: false, name: title.isEmpty ? input.original.lastPathComponent : title,
                                   folder: input.original.deletingLastPathComponent(), directory: directory, estimate: candidate))
    }

    func appendToStyleProfile(_ id: UUID, fromFolder url: URL,
                              in directory: URL = PersonalStyleEngine.profilesDirectory) {
        guard let existing = styleProfiles.first(where: { $0.id == id }) else {
            styleTrainingNote = StyleProfileStore.Failure.changed.localizedDescription
            return
        }
        guard !existing.isReference else {
            styleTrainingNote = StyleCollection.Issue.incompatible.localizedDescription
            return
        }
        learn(StyleLearningRequest(id: id, appending: true, name: existing.name, folder: url, directory: directory))
    }

    func selectStyleSample(_ sample: StyleLearningReview.Sample) {
        guard !styleTrainingRunning else { return }
        styleLearningReview?.toggle(sample)
    }

    func learnSelectedStyleSamples() {
        guard var review = styleLearningReview, review.awaitingSelection, !review.selected.isEmpty else { return }
        review.request.name = review.request.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if review.request.name.isEmpty { review.request.name = review.request.folder.lastPathComponent }
        learn(review.request, reviewed: review)
    }

    private func saveBeforeStyleLearning() -> Bool {
        guard cropSession == nil else {
            styleTrainingNote = L10n.tr("请先完成裁剪，再学习风格。")
            return false
        }
        parameterNudge.flushPendingCommit()
        parameterEdits.finishCurrent()
        guard saveCurrent() else {
            styleTrainingNote = L10n.tr("当前编辑未能保存，风格学习已停止。请检查写入权限和可用空间。")
            status = styleTrainingNote
            return false
        }
        return true
    }

    private func finishLearning(_ owner: UUID, review: StyleLearningReview?, message: String) {
        guard styleTrainingOwner == owner else { return }
        styleTrainingOwner = nil
        styleTrainingProfileID = nil
        styleTrainingTask = nil
        styleTrainingProgress = 0
        styleTrainingRunning = false
        styleLearningReview = review
        styleTrainingNote = message
        status = message
    }

    private func learn(_ request: StyleLearningRequest, reviewed: StyleLearningReview? = nil) {
        guard !styleTrainingRunning else { return }
        clearStyleLearning()
        guard request.estimate != nil || saveBeforeStyleLearning() else { return }
        let owner = UUID()
        styleTrainingOwner = owner
        styleTrainingProfileID = request.id
        styleTrainingRunning = true
        styleTrainingNote = L10n.tr("正在检查照片和调色记录…")
        status = styleTrainingNote
        let observer = AppProgressOwner(self)
        styleTrainingTask = Task.detached(priority: .userInitiated) {
            do {
                let review = try reviewed ?? StyleLearningScanner.scan(request)
                try Task.checkCancellation()
                guard !review.selected.isEmpty, reviewed != nil || !review.awaitingSelection else {
                    await MainActor.run {
                        observer.value?.finishLearning(owner, review: review, message: review.summary)
                    }
                    return
                }
                try review.validateSelection()
                let chosen = review.chosen
                let values = await PersonalStyleEngine.extractExemplars(
                    from: chosen.map { ($0.url, $0.params, nil) }, origins: chosen.map(\.origin)
                ) { count, total in
                    Task { @MainActor in
                        guard let state = observer.value, state.styleTrainingOwner == owner else { return }
                        let progress = Double(count) / Double(max(1, total)) * 0.85
                        guard progress >= state.styleTrainingProgress else { return }
                        state.styleTrainingProgress = progress
                        state.styleTrainingNote = count == total ? L10n.tr("正在本地学习风格…")
                            : String(format: L10n.tr("正在提取样片特征 %d/%d…"), count, total)
                    }
                }
                try Task.checkCancellation()
                guard values.count == chosen.count else { throw StyleProfileStore.Failure.selection }
                let base = review.previous?.profile ?? PersonalStyleProfile(id: request.id, name: request.name)
                let updated = PersonalStyleEngine.merging(values, into: base,
                                                         sourceFolderName: request.folder.lastPathComponent,
                                                         reviewed: reviewed != nil)
                try Task.checkCancellation()
                guard updated.sampleCount == base.sampleCount + values.count else {
                    throw StyleProfileStore.Failure.selection
                }
                let prepared = try StyleProfileStore.Prepared(StyleProfileStore.encode(updated), id: updated.id)
                try review.validateSelection()
                // Check ownership and publish on the same actor turn as delete/cancel.
                // The store compares the exact on-disk predecessor under a file lock.
                try await MainActor.run {
                    guard let state = observer.value, state.styleTrainingOwner == owner, !Task.isCancelled else { return }
                    if let estimate = request.estimate {
                        guard state.stagedStylePair == estimate.params, state.stylePair?.confirmed == true,
                              state.stylePair?.estimate?.input.photoID == estimate.input.photoID,
                              state.stylePair?.reference == estimate.input.reference,
                              state.stylePair?.estimate?.referenceDigest == estimate.receipt.referenceDigest
                        else { throw StyleProfileStore.Failure.selection }
                    } else if !state.saveBeforeStyleLearning() {
                        state.finishLearning(owner, review: nil, message: state.styleTrainingNote)
                        return
                    }
                    try review.validateSelection()
                    try StyleProfileStore.publish(id: updated.id, prepared: prepared, replacing: review.previous,
                                                  in: request.directory, reference: request.estimate?.input.reference,
                                                  validate: {
                        try Task.checkCancellation()
                        if request.estimate != nil { try review.validateSelection() }
                    })
                    var completed = review
                    completed.awaitingSelection = false
                    completed.added = values.count
                    if request.estimate != nil { state.endStylePair() }
                    // Avoid reading every large profile again on the UI thread.
                    state.styleProfileDirectory = request.directory
                    state.styleProfiles = [prepared.profile] + state.styleProfiles.filter { $0.id != updated.id }
                    state.activeStyleProfileID = updated.id
                    state.finishLearning(owner, review: completed, message: completed.summary)
                }
            } catch {
                await MainActor.run {
                    guard let state = observer.value, state.styleTrainingOwner == owner else { return }
                    if case StyleProfileStore.Failure.changed = error {
                        state.reloadStyleProfiles(in: request.directory)
                    }
                    let message = L10n.tr("未更改风格档案") + " · " + StyleProfileStore.recoveryMessage(for: error)
                    if request.estimate != nil { state.stylePair?.message = message }
                    state.finishLearning(owner, review: nil, message: message)
                }
            }
        }
    }

    @discardableResult
    func deleteStyleProfile(_ id: UUID, in directory: URL = PersonalStyleEngine.profilesDirectory) -> Bool {
        if styleTrainingProfileID == id || styleLearningReview?.request.id == id || styleCollection?.input.destination == id { clearStyleLearning() }
        do {
            let original = try StyleProfileStore.snapshot(id, in: directory)
            guard styleProfiles.first(where: { $0.id == id }) == original.profile else {
                throw StyleProfileStore.Failure.changed
            }
            try StyleProfileStore.commit(id: id, data: nil, replacing: original, in: directory)
            lastDeletedStyleID = id
            if activeStyleProfileID == id { activeStyleProfileID = nil }
            reloadStyleProfiles(in: directory)
            status = L10n.tr("已删除个人风格档案")
            return true
        } catch {
            reloadStyleProfiles(in: directory)
            styleTrainingNote = L10n.tr("未能删除风格档案") + " · " + StyleProfileStore.recoveryMessage(for: error)
            status = styleTrainingNote
            return false
        }
    }

    @discardableResult
    func repairStyleProfile(_ problem: StyleProfileStore.Problem) -> Bool {
        guard !styleTrainingRunning, styleProfileProblems.contains(problem), let id = problem.profileID,
              let point = problem.backup else { return false }
        do {
            try StyleProfileStore.repair(problem, in: styleProfileDirectory)
            clearStyleLearning()
            reloadStyleProfiles(in: styleProfileDirectory)
            activeStyleProfileID = id
            styleTrainingNote = String(format: L10n.tr("已恢复 %d 个样片，损坏文件已另存。"), point.count)
            status = styleTrainingNote
            return true
        } catch {
            reloadStyleProfiles(in: styleProfileDirectory)
            styleTrainingNote = L10n.tr("未能恢复风格档案") + " · " + StyleProfileStore.recoveryMessage(for: error)
            status = styleTrainingNote
            return false
        }
    }

    @discardableResult
    func restoreStyleProfile(_ id: UUID, in directory: URL = PersonalStyleEngine.profilesDirectory) -> Bool {
        guard !styleTrainingRunning, let backup = StyleProfileStore.latestBackup(id, in: directory) else { return false }
        do {
            let current: StyleProfileStore.Snapshot?
            if let shown = styleProfiles.first(where: { $0.id == id }) {
                let value = try StyleProfileStore.snapshot(id, in: directory)
                guard shown == value.profile else { throw StyleProfileStore.Failure.changed }
                current = value
            } else {
                guard lastDeletedStyleID == id else { throw StyleProfileStore.Failure.changed }
                current = nil
            }
            try StyleProfileStore.restore(id, from: backup, replacing: current, in: directory)
            clearStyleLearning()
            reloadStyleProfiles(in: directory)
            activeStyleProfileID = id
            if lastDeletedStyleID == id { lastDeletedStyleID = nil }
            styleTrainingNote = L10n.tr("已恢复上一版风格档案")
            status = styleTrainingNote
            return true
        } catch {
            reloadStyleProfiles(in: directory)
            styleTrainingNote = L10n.tr("未能恢复风格档案") + " · " + StyleProfileStore.recoveryMessage(for: error)
            status = styleTrainingNote
            return false
        }
    }
}
#endif
