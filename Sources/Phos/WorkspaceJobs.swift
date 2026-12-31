import Foundation

/// Rendering may finish its current frame; cancellation prevents publishing its file.
final class WorkspaceCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    private var callbacks = [UUID: @Sendable () -> Void]()

    func cancel() {
        lock.lock()
        value = true
        let pending = callbacks
        callbacks.removeAll()
        lock.unlock()
        for callback in pending.values { callback() }
    }

    func onCancel(_ id: UUID, perform callback: @escaping @Sendable () -> Void) {
        lock.lock()
        let alreadyCancelled = value
        if !alreadyCancelled { callbacks[id] = callback }
        lock.unlock()
        if alreadyCancelled { callback() }
    }

    func removeCallback(_ id: UUID) {
        lock.lock(); callbacks[id] = nil; lock.unlock()
    }
    var cancelled:Bool { lock.lock(); defer { lock.unlock() }; return value }
}

#if !PHOS_TESTING || PHOS_APP_TESTING
@MainActor extension AppState {
    var jobRunning:Bool { exportRunning || batchRunning || syncRunning || mergeRunning || backgroundBatchRunning || photoDropInFlight }
    func cancelJobs() {
        jobCancellation?.cancel()
        batchTask?.cancel()
        batchMetadataCancellation?.cancel()
        batchMetadataTask?.cancel()
        if mergeRunning {
            mergeCancellation?.cancel()
            mergeTask?.cancel()
            mergeCancelling = true
        }
        status = "正在取消，等待当前照片处理结束…"
    }
    func startBatchExport(to directory:URL,onlyPicked:Bool) {
        startBatchExport(to: directory, scope: onlyPicked ? .picked : .all)
    }
    func startBatchExport(to directory: URL, scope: BatchExportScope, approvedOriginalIDs: Set<UUID> = []) {
        guard !jobRunning else { return }
        let targets = exportItems(for: scope), settings = exportSettings
        batchTask = Task { [weak self] in
            await self?.batchExport(items: targets, to: directory, settings: settings, approvedOriginalIDs: approvedOriginalIDs, scope: scope)
        }
    }
    func attachWindow(_ token: UUID) {
        activeWindowTokens.insert(token)
    }
    func detachWindow(_ token: UUID) {
        activeWindowTokens.remove(token)
        if activeWindowTokens.isEmpty {
            finishWindowWork()
        }
    }
    func finishWindowWork() {
        photoAgent.reset()
        temporaryPan = false
        if cropSession != nil {
            suspendActiveCropDraftIfDirty()
            cancelCrop()
        }
        parameterNudge.flushPendingCommit()
        parameterEdits.finishCurrent()
        cancelMaskDrawing()
        if jobRunning { cancelJobs() }
        _ = saveCurrent()
        suspendPreviewWork()
    }
}

#endif
