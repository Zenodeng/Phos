import Foundation

/// Small, thread-safe LRU caches for expensive image resources.
final class BoundedCache<Key: Hashable, Value>: @unchecked Sendable {
    private let lock = NSLock()
    private let capacity: Int
    private var values: [Key: Value] = [:]
    private var order: [Key] = []

    init(capacity: Int) {
        precondition(capacity > 0)
        self.capacity = capacity
    }

    subscript(key: Key) -> Value? {
        get {
            lock.lock()
            defer { lock.unlock() }
            guard let value = values[key] else { return nil }
            order.removeAll { $0 == key }
            order.append(key)
            return value
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            order.removeAll { $0 == key }
            values[key] = newValue
            if newValue != nil { order.append(key) }
            while order.count > capacity {
                values.removeValue(forKey: order.removeFirst())
            }
        }
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return values.count
    }

    func removeAll(where shouldRemove: (Key) -> Bool = { _ in true }) {
        lock.lock()
        defer { lock.unlock() }
        let keys = order.filter(shouldRemove)
        for key in keys { values.removeValue(forKey: key) }
        order.removeAll(where: shouldRemove)
    }
}

/// 线程安全的协作取消令牌，供 LatestWorkQueue 打断在途同步重计算。
final class QueueCancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
}

/// A running operation is never duplicated; incoming work replaces the pending job.
/// Swift 6 严格并发要求 Output 跨 actor 边界传值，因此 Input/Output 都必须 Sendable。
@MainActor
final class LatestWorkQueue<Input: Sendable, Output: Sendable> {
    private let priority: TaskPriority
    private let operation: @Sendable (Input, @escaping @Sendable () -> Bool) -> Output
    private let shouldCancelActive: (Input, Input) -> Bool
    private let completion: (Input, Output) -> Void
    private let onIdle: (() -> Void)?
    private var pending: Input?
    private var worker: Task<Void, Never>?
    private var generation: UInt64 = 0
    private var activeToken: QueueCancelToken?
    private var activeInput: Input?

    convenience init(priority: TaskPriority = .userInitiated,
                     operation: @escaping @Sendable (Input) -> Output,
                     completion: @escaping (Input, Output) -> Void,
                     onIdle: (() -> Void)? = nil) {
        self.init(
            priority: priority,
            cancellableOperation: { input, _ in operation(input) },
            shouldCancelActive: { _, _ in false },
            completion: completion,
            onIdle: onIdle
        )
    }

    init(priority: TaskPriority = .userInitiated,
         cancellableOperation: @escaping @Sendable (Input, @escaping @Sendable () -> Bool) -> Output,
         shouldCancelActive: @escaping (Input, Input) -> Bool = { _, _ in true },
         completion: @escaping (Input, Output) -> Void,
         onIdle: (() -> Void)? = nil) {
        self.priority = priority
        self.operation = cancellableOperation
        self.shouldCancelActive = shouldCancelActive
        self.completion = completion
        self.onIdle = onIdle
    }

    var isRunning: Bool { worker != nil }
    var hasPendingWork: Bool { pending != nil }

    func submit(_ input: Input) {
        pending = input
        if worker != nil {
            if let running = activeInput, shouldCancelActive(running, input) {
                activeToken?.cancel()
            }
            return
        }
        worker = Task {
            while let input = pending {
                pending = nil
                let epoch = generation
                let token = QueueCancelToken()
                activeToken = token
                activeInput = input
                let operation = operation
                let output = await Task.detached(priority: priority) {
                    autoreleasepool { operation(input) { token.isCancelled } }
                }.value
                if activeToken === token {
                    activeToken = nil
                    activeInput = nil
                }
                // Invalidation prevents a previous photo/folder or cancelled task from being published.
                if epoch == generation && !token.isCancelled { completion(input, output) }
            }
            worker = nil
            if pending == nil { onIdle?() }
        }
    }

    func invalidate() {
        generation &+= 1
        pending = nil
        activeToken?.cancel()
    }
}
