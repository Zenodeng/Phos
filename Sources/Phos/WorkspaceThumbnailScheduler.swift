import AppKit

/// Cap *reusable* images, not visible demand. Pin the current viewport separately
/// so a viewport larger than the LRU never causes eviction/decode loops.
@MainActor
final class WorkspaceThumbnailScheduler {
    private let cache = BoundedCache<URL, CGImage>(capacity: 192, byteLimit: 48 << 20) {
        $0.bytesPerRow * $0.height
    }
    private let metrics: WorkspaceWorkMetrics
    private let publish: (URL, CGImage?) -> Void
    private var visible: [URL: CGImage] = [:]
    private var wanted: Set<URL> = []
    private var pending: ArraySlice<URL> = []
    private var active: [UUID: URL] = [:]
    private var invalid = Set<UUID>()
    private var failed = Set<URL>()
    init(metrics: WorkspaceWorkMetrics, publish: @escaping (URL, CGImage?) -> Void) {
        self.metrics = metrics; self.publish = publish
    }
    var cachedCount: Int { cache.count }
    var statistics: CacheStatistics { cache.statistics }
    var activeCount: Int { active.count }
    func image(for url: URL) -> CGImage? { visible[url] ?? cache[url] }
    func request(_ urls: [URL]) {
        var demand = Set<URL>(), work = [URL]()
        let running = Set(active.compactMap { invalid.contains($0.key) ? nil : $0.value })
        for url in urls where demand.insert(url).inserted {
            if visible[url] != nil { continue }
            if let image = cache[url] { visible[url] = image }
            else if !failed.contains(url), !running.contains(url) { work.append(url) }
        }
        for url in wanted.subtracting(demand) { visible.removeValue(forKey: url) }
        wanted = demand
        failed.formIntersection(demand)
        pending = work[...]
        startNext()
    }
    func reset() {
        invalid.formUnion(active.keys)
        wanted.removeAll(); pending = []; failed.removeAll(); visible.removeAll(); cache.removeAll()
    }
    func trim() { cache.removeAll() }
    func invalidate(url: URL) {
        let std = url.standardizedFileURL
        for (ticket, path) in active where path.standardizedFileURL == std { invalid.insert(ticket) }
        for path in [url, std] {
            visible[path] = nil; cache[path] = nil; failed.remove(path)
        }
        pending = pending.filter { $0.standardizedFileURL != std }[...]
    }
    private func startNext() {
        while active.count < 2, let url = pending.popFirst() {
            let job = UUID()
            active[job] = url
            let metrics = metrics
            Task { [weak self] in
                let image = await Task.detached(priority: .utility) {
                    metrics.increment("thumbnail")
                    return autoreleasepool { AppState.thumb(for: url) }
                }.value
                guard let self else { return }
                active.removeValue(forKey: job)
                if invalid.remove(job) == nil {
                    if let image { cache[url] = image }
                    if wanted.contains(url) {
                        visible[url] = image
                        if image == nil { failed.insert(url) }
                        publish(url, image)
                    }
                }
                startNext()
            }
        }
    }
}

/// A persisted copy UUID is only unique inside its own sidecar.
struct VirtualCopyKey: Hashable, Sendable {
    let url: URL
    let id: UUID
    init(_ url: URL, _ id: UUID) { self.url = url; self.id = id }
}

/// Active jobs keep their slot until their decoder exits, even after cancellation.
@MainActor
final class CopyThumbnailQueue {
    enum Result: Sendable {
        case parameters(EditParams?)
        case rendered(CGImage?)
    }
    // Exact value comparison avoids serializing all masks and retouch strokes
    // on every scroll. EditParams shares array storage until it is mutated.
    struct Request: Equatable, Sendable {
        let source: VirtualCopyKey
        let params: EditParams?
        let cameraModel: String
    }
    struct Job: Sendable {
        let id: UUID
        let request: Request
        let work: @Sendable () -> Result
        let publish: @MainActor @Sendable (Result) -> Void
    }
    private var pending: [UUID: Job] = [:]
    private var order: ArraySlice<UUID> = []
    private var running: [UUID: (id: UUID, request: Request, task: Task<Void,Never>)] = [:]
    var activeCount: Int { running.count }
    func submit(_ job: Job) {
        if pending[job.id]?.request == job.request { return }
        for item in running.values where item.id == job.id && !item.task.isCancelled {
            if item.request == job.request { return }
            item.task.cancel()
        }
        if pending.updateValue(job, forKey: job.id) == nil { order.append(job.id) }
        drain()
    }
    func cancel(_ id: UUID) {
        pending[id] = nil
        for item in running.values where item.id == id { item.task.cancel() }
        compactIfNeeded()
    }
    func retain(_ ids: Set<UUID>) {
        if ids.isEmpty {
            pending.removeAll()
            order = []
        } else {
            for id in pending.keys where !ids.contains(id) { pending[id] = nil }
            compactIfNeeded()
        }
        for item in running.values where !ids.contains(item.id) { item.task.cancel() }
    }
    private func compactIfNeeded() {
        guard order.count > 2 * pending.count + 32 else { return }
        var seen = Set<UUID>()
        order = order.filter { pending[$0] != nil && seen.insert($0).inserted }[...]
    }
    private func drain() {
        while running.count < 2, let id = order.popFirst() {
            guard let job = pending.removeValue(forKey: id) else { continue }
            let token = UUID()
            let task = Task { [weak self] in
                let render = Task.detached(priority: .utility) { autoreleasepool { job.work() } }
                let result = await withTaskCancellationHandler { await render.value } onCancel: { render.cancel() }
                guard let self else { return }
                running[token] = nil
                if !Task.isCancelled { job.publish(result) }
                drain()
            }
            running[token] = (job.id, job.request, task)
        }
    }
}
