import Foundation

#if !PHOS_TESTING || PHOS_APP_TESTING
struct StyleCollectionPreview: Identifiable, Sendable {
    enum Choice: Hashable, Sendable { case original, auto, previous, new }
    let id = UUID()
    let choice: Choice
    let photoID: UUID
    let base: EditParams
    var params: EditParams?
    var loading = true
}

extension StyleCollection {
    enum Action: Sendable {
        case scan(Input)
        case learn
        case rematch(UUID, URL?)
        case swap(UUID)
    }

    /// A rematch resets only that confirmation and invalidates any derived
    /// preview. Swapping a RAW into the export slot is never allowed.
    func perform(_ action: Action, progress: @escaping Progress) async throws -> Self {
        var result = self
        switch action {
        case .scan(let new):
            let refreshed = try Self.scan(new, progress: progress)
            if new.destination != nil, new.destination == previous?.profile.id,
               previous?.stamp != refreshed.previous?.stamp { throw StyleProfileStore.Failure.changed }
            return refreshed
        case .learn:
            return try await prepare(progress: progress)
        case .rematch(let id, let url):
            var index = XMPSidecar.SiblingIndex()
            let original = try url.map { try Original.read($0, index: &index) }
            if let original, !result.sources.contains(where: { $0.asset.url == original.asset.url }) {
                result.sources.append(original)
            }
            result.chooseSource(original, for: id)
        case .swap(let id):
            guard let i = rows.firstIndex(where: { $0.id == id }), let source = rows[i].original else {
                throw Issue.changed
            }
            guard !source.asset.isRaw else { throw Issue.raw }
            let ref = rows[i].file
            guard ref.unchanged, source.asset.unchanged else { throw Issue.changed }
            guard !rows.contains(where: { $0.id != id && $0.file.digest == source.asset.digest }) else {
                throw Issue.duplicate
            }
            var index = XMPSidecar.SiblingIndex()
            let reversed = try Original.read(ref.url, index: &index)
            let file = try Asset.read(source.asset.url, original: false)
            result.invalidate()
            result.rows[i] = Row(file: file)
            result.rows[i].match(reversed, manual: true)
            if !result.sources.contains(where: { $0.asset.url == reversed.asset.url }) { result.sources.append(reversed) }
        }
        return result
    }
}

@MainActor
extension AppState {
    /// Reading an export means reading the file itself. A virtual copy or a
    /// hidden selection must not silently become its underlying master image.
    var selectedStyleExports: [URL] {
        var seen = Set<URL>()
        return visibleSelectedPhotos.compactMap { item in
            let ext = item.url.pathExtension.lowercased()
            guard !item.isVirtualCopy, Engine.browseSet.contains(ext), !Engine.rawSet.contains(ext),
                  seen.insert(item.url.standardizedFileURL).inserted else { return nil }
            return item.url
        }
    }

    func beginStyleCollection(exports: [URL] = [], originals: [URL] = [], append: PersonalStyleProfile? = nil,
                              directory: URL? = nil) {
        guard !styleTrainingRunning else { return }
        endStylePair()
        clearStyleLearning()
        nativeAIDraft.styleResult = nil
        previewParamsLive(nil)
        let mode: StyleCollection.Mode = append.map { $0.isReference ? .references : .pairs }
            ?? (originals.isEmpty ? .references : .pairs)
        let input = StyleCollection.Input(exports: exports, originals: originals, mode: mode,
                                          destination: append?.id, directory: directory ?? styleProfileDirectory,
                                          name: append?.name ?? L10n.tr("我的风格"),
                                          autoFirst: append?.finishedStyle?.autoFirst ?? NeuralAestheticEngine.shared.isModelInstalled)
        styleCollection = StyleCollection(input: input, previous: nil)
        if !exports.isEmpty || !originals.isEmpty || append != nil { runCollection(.scan(input)) }
    }

    func endStyleCollection() {
        guard styleCollection != nil else { return }
        clearStyleLearning()
    }

    func clearCollectionPreview() {
        collectionPreviewTask?.cancel()
        collectionPreviewTask = nil
        guard collectionPreview != nil else { return }
        collectionPreview = nil
        previewParamsLive(nil)
    }

    func updateCollection(_ change: (inout StyleCollection) throws -> Void) {
        guard !styleTrainingRunning, var current = styleCollection else { return }
        clearCollectionPreview()
        do {
            current.invalidate()
            try change(&current)
        } catch { current.message = error.localizedDescription }
        styleCollection = current
    }

    func scanCollection(exports: [URL]? = nil, originals: [URL]? = nil, mode: StyleCollection.Mode? = nil,
                        add: Bool = false) {
        guard var input = styleCollection?.input else { return }
        if let exports { input.exports = (add ? input.exports : []) + exports }
        if let originals { input.originals = (add ? input.originals : []) + originals }
        if input.destination == nil, let mode { input.mode = mode }
        runCollection(.scan(input))
    }

    func cancelCollectionWork() {
        guard styleCollection != nil else { return }
        styleTrainingOwner = nil
        styleTrainingProfileID = nil
        styleTrainingTask?.cancel()
        styleTrainingTask = nil
        styleTrainingRunning = false
        styleTrainingProgress = 0
        styleTrainingNote = ""
        styleCollection?.message = L10n.tr("已取消，档案和照片均未更改。")
        clearCollectionPreview()
    }

    private func showCollectionError(_ error: Error) {
        if error is StyleCollection.Issue || error is StylePairEstimator.Failure {
            styleCollection?.message = error.localizedDescription
        } else {
            styleCollection?.message = StyleProfileStore.recoveryMessage(for: error)
        }
        if case StyleProfileStore.Failure.changed = error, let directory = styleCollection?.input.directory {
            reloadStyleProfiles(in: directory)
            styleCollection?.draft = nil
        }
        if case StyleCollection.Issue.changed = error { styleCollection?.invalidateChangedFiles() }
        clearCollectionPreview()
    }

    func runCollection(_ action: StyleCollection.Action) {
        guard !styleTrainingRunning, let current = styleCollection else { return }
        clearCollectionPreview()
        styleCollection?.draft = nil
        styleCollection?.message = ""
        let owner = UUID(), observer = AppProgressOwner(self)
        styleTrainingOwner = owner
        styleTrainingProfileID = current.input.destination
        styleTrainingProgress = 0
        styleTrainingRunning = true
        switch action {
        case .learn: styleTrainingNote = L10n.tr("正在本地学习风格…")
        default: styleTrainingNote = L10n.tr("正在检查照片…")
        }
        styleTrainingTask = Task.detached(priority: .userInitiated) {
            do {
                let result = try await current.perform(action) { count, total in
                    Task { @MainActor in
                        guard let state = observer.value, state.styleTrainingOwner == owner else { return }
                        let next = Double(count) / Double(max(1, total))
                        if next >= state.styleTrainingProgress {
                            state.styleTrainingProgress = next
                            state.styleTrainingNote = next == 1 ? L10n.tr("正在整理样片…")
                                : String(format: L10n.tr("正在处理 %d / %d"), count, total)
                        }
                    }
                }
                try Task.checkCancellation()
                await MainActor.run {
                    guard let state = observer.value, state.styleTrainingOwner == owner,
                          state.styleCollection?.id == current.id, !Task.isCancelled else { return }
                    state.finishCollectionWork()
                    if let old = result.previous?.profile, state.styleProfiles.first(where: { $0.id == old.id }) != old {
                        state.showCollectionError(StyleProfileStore.Failure.changed)
                        return
                    }
                    state.styleCollection = result
                    if result.draft != nil { state.previewCollection(.new) }
                }
            } catch {
                await MainActor.run {
                    guard let state = observer.value, state.styleTrainingOwner == owner else { return }
                    state.finishCollectionWork()
                    state.showCollectionError(error)
                }
            }
        }
    }

    private func finishCollectionWork() {
        styleTrainingOwner = nil
        styleTrainingProfileID = nil
        styleTrainingTask = nil
        styleTrainingProgress = 0
        styleTrainingRunning = false
        styleTrainingNote = ""
    }

    func previewCollection(_ choice: StyleCollectionPreview.Choice) {
        guard let collection = styleCollection, let draft = collection.draft,
              !styleTrainingRunning else { return }
        clearCollectionPreview()
        guard let item = current, loadedPhotoID == item.id, source != nil,
              let stamp = loadedSourceVersion, PhotoSourceStamp.capture(item.url) == stamp else { return }
        styleCollection?.message = ""
        let preview = StyleCollectionPreview(choice: choice, photoID: item.id, base: params)
        collectionPreview = preview
        guard choice != .original, choice == .auto || collection.strength > 0 else {
            collectionPreview?.loading = false
            return
        }
        let url = item.url, observer = AppProgressOwner(self)
        collectionPreviewTask = Task.detached(priority: .userInitiated) {
            let result: EditParams? = autoreleasepool {
                guard let source = PersonalStyleEngine.sourceForStyle(url, base: preview.base,
                                                                      shouldCancel: { Task.isCancelled }) else { return nil }
                let exif = PhotoEXIFHints.read(from: url)
                if choice == .auto {
                    return FinishedStyle.automatic(source, base: preview.base, exif: exif, strength: 1)
                }
                let selected = choice == .new ? draft.prepared.profile : collection.previous?.profile
                guard let selected else { return nil }
                let matched = PersonalStyleEngine.apply(profile: selected, to: source, base: preview.base,
                                                        exif: exif, strength: collection.strength)
                return matched.matchedExemplarNames.isEmpty ? nil : matched.params
            }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let state = observer.value, state.collectionPreview?.id == preview.id else { return }
                state.collectionPreviewTask = nil
                state.collectionPreview?.loading = false
                guard state.styleCollection?.draft?.revision == draft.revision, state.current?.id == preview.photoID,
                      state.params == preview.base, stamp == state.loadedSourceVersion,
                      stamp == PhotoSourceStamp.capture(url), !Task.isCancelled else {
                    state.clearCollectionPreview()
                    return
                }
                guard let result else {
                    state.styleCollection?.message = L10n.tr("这张照片暂时无法预览，请检查文件和本机模型。")
                    return
                }
                state.collectionPreview?.params = result
                state.previewParamsLive(result)
            }
        }
    }

    func publishCollection() {
        guard let review = styleCollection, let draft = review.draft, !styleTrainingRunning else { return }
        do {
            let profile = try review.publish()
            endStyleCollection()
            styleProfileDirectory = review.input.directory
            nativeAIDraft.styleStrength = review.strength
            nativeAIDraft.styleMode = .automatic
            styleProfiles = [profile] + styleProfiles.filter { $0.id != profile.id }
            activeStyleProfileID = profile.id
            styleTrainingNote = String(format: L10n.tr("已保存「%@」· 共 %d 张。照片未更改。"), profile.name, draft.count)
            if draft.failures > 0 { styleTrainingNote += String(format: L10n.tr(" 已跳过 %d 项。"), draft.failures) }
            status = styleTrainingNote
        } catch { showCollectionError(error) }
    }
}
#endif
