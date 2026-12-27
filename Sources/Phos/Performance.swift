import Foundation

struct CacheStatistics: Sendable {
    let bytes: Int
    let hits: Int
    let misses: Int
    let evictions: Int
    let byteEvictions: Int
    let oversized: Int
    var countEvictions: Int { evictions &- byteEvictions }
}

/// Cost is an estimate of resident bytes, independent of the entry limit.
/// A dictionary and an intrusive list keep hits, touches and eviction O(1).
final class BoundedCache<Key: Hashable, Value>: @unchecked Sendable {
    private final class Node {
        let key: Key
        let value: Value
        let cost: Int
        weak var previous: Node?
        var next: Node?
        init(_ key: Key, _ value: Value, _ cost: Int) {
            self.key = key; self.value = value; self.cost = cost
        }
    }
    private let lock = NSLock()
    private let capacity: Int
    private let byteLimit: Int
    private let estimate: (Value) -> Int
    private var values: [Key: Node] = [:]
    private var oldest: Node?
    private var newest: Node?
    private var bytes = 0
    private var hits = 0, misses = 0, evictions = 0
    private var byteEvictions = 0, oversized = 0

    init(capacity: Int, byteLimit: Int = .max, cost: @escaping (Value) -> Int = { _ in 0 }) {
        precondition(capacity > 0 && byteLimit > 0)
        self.capacity = capacity
        self.byteLimit = byteLimit
        self.estimate = cost
    }

    private func unlink(_ node: Node) {
        if let before = node.previous { before.next = node.next } else { oldest = node.next }
        if let after = node.next { after.previous = node.previous } else { newest = node.previous }
        node.previous = nil
        node.next = nil
    }
    private func append(_ node: Node) {
        node.previous = newest
        newest?.next = node
        newest = node
        if oldest == nil { oldest = node }
    }
    @discardableResult private func discard(_ key: Key) -> Value? {
        guard let node = values.removeValue(forKey: key) else { return nil }
        unlink(node)
        bytes -= node.cost
        return node.value
    }

    subscript(key: Key) -> Value? {
        get {
            lock.lock(); defer { lock.unlock() }
            guard let node = values[key] else { misses &+= 1; return nil }
            hits &+= 1
            if node !== newest { unlink(node); append(node) }
            return node.value
        }
        set {
            let cost = newValue.map { max(0, estimate($0)) } ?? 0
            lock.lock(); defer { lock.unlock() }
            discard(key)
            guard let newValue else { return }
            guard cost <= byteLimit else { oversized &+= 1; return }
            while values.count >= capacity || bytes > byteLimit - cost {
                guard let victim = oldest else { break }
                if bytes > byteLimit - cost { byteEvictions &+= 1 }
                discard(victim.key)
                evictions &+= 1
            }
            let node = Node(key, newValue, cost)
            values[key] = node
            append(node)
            bytes += cost
        }
    }
    var count: Int { lock.lock(); defer { lock.unlock() }; return values.count }
    var statistics: CacheStatistics {
        lock.lock(); defer { lock.unlock() }
        return CacheStatistics(bytes: bytes, hits: hits, misses: misses, evictions: evictions,
                               byteEvictions: byteEvictions, oversized: oversized)
    }
    @discardableResult func removeValue(forKey key: Key) -> Value? {
        lock.lock(); defer { lock.unlock() }
        return discard(key)
    }
    func removeAll(where shouldRemove: (Key) -> Bool = { _ in true }) {
        lock.lock(); defer { lock.unlock() }
        for key in values.keys.filter(shouldRemove) { discard(key) }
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
