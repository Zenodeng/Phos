import Foundation

#if !PHOS_TESTING || PHOS_APP_TESTING
struct StylePairSession {
    var original: URL?
    var photoID: UUID?
    var reference: URL?
    var strength = 1.0
    var owner: UUID?
    var estimate: StylePairEstimator.Estimate?
    var version: StyleInputVersion?
    var message = ""

    var isRunning: Bool { owner != nil }
    var canPreview: Bool {
        original != nil && reference != nil && photoID != nil && strength.isFinite && strength > 0 && !isRunning
    }
}

@MainActor
extension AppState {
    @discardableResult
    func useStyleExportAsReference(_ url: URL) -> Bool {
        guard let review = styleLearningReview, review.references.contains(url) else { return false }
        do { try StylePairEstimator.validateReference(url) }
        catch {
            clearStyleLearning()
            styleTrainingNote = StylePairEstimator.Failure.changed.localizedDescription
            status = styleTrainingNote
            return false
        }
        endStylePair()
        previewParamsLive(nil)
        setNativeAIReferenceImage(url, copyID: nil, asExport: true)
        nativeAITab = .colorMatch
        return true
    }

    func beginStylePair(reference: URL? = nil) {
        endStylePair()
        nativeAIDraft.styleResult = nil
        previewParamsLive(nil)
        stylePair = StylePairSession(original: current?.url, photoID: current?.id)
        if let reference { chooseStyleReference(reference) }
    }

    func endStylePair() {
        guard stylePair != nil else { return }
        invalidateStylePairPreview()
        stylePair = nil
    }

    func invalidateStylePairPreview() {
        guard stylePair != nil else { return }
        stylePair?.owner = nil
        stylePairTask?.cancel()
        stylePairTask = nil
        stylePair?.estimate = nil
        stylePair?.version = nil
        stylePair?.message = ""
        previewParamsLive(nil)
    }

    func stylePairDidSelect(_ item: PhotoItem) {
        guard let pair = stylePair else { return }
        if pair.photoID == nil, let original = pair.original,
           StylePairEstimator.sameFile(original, item.url), item.virtualCopyID == nil {
            stylePair?.original = item.url
            stylePair?.photoID = item.id
        } else if pair.photoID != item.id {
            endStylePair()
        } else {
            invalidateStylePairPreview()
        }
    }

    func chooseStyleReference(_ url: URL) {
        guard stylePair != nil else { return }
        invalidateStylePairPreview()
        stylePair?.reference = nil
        do {
            try StylePairEstimator.validateReference(url)
            if let original = stylePair?.original, StylePairEstimator.sameFile(original, url) {
                stylePair?.original = nil
                stylePair?.photoID = nil
                stylePair?.message = L10n.tr("已把当前照片设为成片，请另选原图。")
            }
            stylePair?.reference = url
        } catch { stylePair?.message = error.localizedDescription }
    }

    /// Opening a chosen source is explicit. Preserve only the chosen reference
    /// across this one navigation, never a solved candidate or an old version.
    func chooseStyleOriginal(_ url: URL) {
        guard let pair = stylePair, !syncRunning, !folderLoading, cropSession == nil else { return }
        invalidateStylePairPreview()
        // A failed replacement must never re-enable Apply on the previous source.
        stylePair?.original = nil
        stylePair?.photoID = nil
        guard Engine.browseSet.contains(url.pathExtension.lowercased()), PhotoSourceStamp.capture(url) != nil else {
            stylePair?.message = StylePairEstimator.Failure.original.localizedDescription
            return
        }
        if let ref = pair.reference, StylePairEstimator.sameFile(ref, url) {
            stylePair?.message = StylePairEstimator.Failure.identical.localizedDescription
            return
        }
        let reset = StylePairSession(original: url, photoID: nil, reference: pair.reference, strength: pair.strength)
        if let match = items.firstIndex(where: {
            $0.virtualCopyID == nil && Self.canonicalPathKey($0.url) == Self.canonicalPathKey(url)
        }) {
            guard select(match) else { stylePair?.message = StylePairEstimator.Failure.original.localizedDescription; return }
            stylePair = reset
            stylePairDidSelect(items[match])
        } else {
            openFolderAndSelect(url)
            guard folderLoading else { stylePair?.message = StylePairEstimator.Failure.original.localizedDescription; return }
            stylePair = reset
        }
    }

    func swapStylePair() {
        guard let pair = stylePair, let original = pair.original, let reference = pair.reference else { return }
        invalidateStylePairPreview()
        do { try StylePairEstimator.validateReference(original) }
        catch { stylePair?.message = error.localizedDescription; return }
        stylePair?.reference = original
        chooseStyleOriginal(reference)
    }

    func setStylePairStrength(_ strength: Double) {
        guard stylePair != nil else { return }
        stylePair?.strength = strength.isFinite ? min(1, max(0, strength)) : 0
        if stylePair?.strength == 0 {
            invalidateStylePairPreview()
            stylePair?.message = L10n.tr("强度为 0，未更改任何照片")
        } else {
            stylePair?.message = ""
            previewParamsLive(stagedStylePair)
        }
    }

    var stagedStylePair: EditParams? {
        guard let pair = stylePair, pair.canPreview, let result = pair.estimate,
              let item = current, pair.photoID == item.id, loadedPhotoID == item.id, source != nil,
              result.input.photoID == item.id, result.input.copyID == item.virtualCopyID,
              result.input.original == item.url, result.input.reference == pair.reference,
              result.input.base == params, result.input.originalStamp == loadedSourceVersion else { return nil }
        return ColorMatchEngine.blend(from: params, to: result.params, strength: pair.strength)
    }

    func previewStylePair() {
        guard let pair = stylePair, pair.canPreview, let item = current, pair.photoID == item.id,
              loadedPhotoID == item.id, let url = pair.reference, pair.original == item.url, source != nil else { return }
        invalidateStylePairPreview()
        var index = XMPSidecar.SiblingIndex()
        guard let version = StyleInputVersion(item.url, index: &index), version.photo == loadedSourceVersion,
              let referenceStamp = PhotoSourceStamp.capture(url) else {
            stylePair?.message = StylePairEstimator.Failure.changed.localizedDescription
            return
        }
        let input = StylePairEstimator.Input(original: item.url, originalStamp: version.photo, reference: url,
                                              referenceStamp: referenceStamp, photoID: item.id,
                                              copyID: item.virtualCopyID, base: params)
        let owner = UUID()
        stylePair?.owner = owner
        let observer = AppProgressOwner(self)
        stylePairTask = Task.detached(priority: .userInitiated) {
            let result = Result { try StylePairEstimator.estimate(input) }
            await MainActor.run {
                guard let state = observer.value, state.stylePair?.owner == owner else { return }
                state.stylePairTask = nil
                state.stylePair?.owner = nil
                guard !Task.isCancelled, state.current?.id == input.photoID, state.params == input.base,
                      state.stylePair?.reference == input.reference, input.unchanged else {
                    state.stylePair?.message = StylePairEstimator.Failure.changed.localizedDescription
                    return
                }
                switch result {
                case .success(let estimate):
                    state.stylePair?.version = version
                    state.stylePair?.estimate = estimate
                    state.stylePair?.message = L10n.tr("正在预览估算效果。应用后仍可调整滑杆或撤销。")
                    state.previewParamsLive(state.stagedStylePair)
                case .failure(let error):
                    state.stylePair?.message = error.localizedDescription
                }
            }
        }
    }

    @discardableResult
    func commitStylePair() -> Bool {
        guard let next = stagedStylePair, next != params, let pair = stylePair, let input = pair.estimate?.input,
              !syncRunning, !editingLocked, cropSession == nil else { return false }
        var index = XMPSidecar.SiblingIndex()
        guard input.unchanged, let version = pair.version, version == StyleInputVersion(input.original, index: &index) else {
            invalidateStylePairPreview()
            stylePair?.message = StylePairEstimator.Failure.changed.localizedDescription
            return false
        }
        guard applyAICandidate(next, statusMessage: L10n.tr("已应用估算参数，可撤销。风格档案未更改。")) else {
            previewParamsLive(stagedStylePair)
            stylePair?.message = L10n.tr("未能保存，请检查写入权限和可用空间。")
            return false
        }
        endStylePair()
        return true
    }
}
#endif
