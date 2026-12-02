import Foundation

/// 沿 parent 链拼绝对路径。锚点（roots 表里的 id）直接返回其路径。
public final class PathBuilder: @unchecked Sendable {
    private let rootPaths: [UInt64: String]
    private let parentOf: (UInt64) -> UInt64?
    private let nameOf: (UInt64) -> String?
    private let capacity: Int
    private let lock = NSLock()
    private var cache: [UInt64: String] = [:]
    private var order: [UInt64] = []

    public init(
        rootPaths: [UInt64: String],
        parentOf: @escaping (UInt64) -> UInt64?,
        nameOf: @escaping (UInt64) -> String?,
        capacity: Int = 50_000
    ) {
        self.rootPaths = rootPaths
        self.parentOf = parentOf
        self.nameOf = nameOf
        self.capacity = capacity
    }

    public func invalidate() {
        lock.lock(); defer { lock.unlock() }
        cache.removeAll(keepingCapacity: true)
        order.removeAll(keepingCapacity: true)
    }

    public func path(for id: UInt64) -> String? {
        lock.lock()
        if let hit = cache[id] { lock.unlock(); return hit }
        lock.unlock()

        if let root = rootPaths[id] { return root }

        var chain: [(id: UInt64, name: String)] = []
        var current = id
        var steps = 0
        var basePath: String?
        while true {
            if let root = rootPaths[current] {
                basePath = root
                break
            }
            lock.lock()
            let cached = cache[current]
            lock.unlock()
            if let cached {
                basePath = cached
                break
            }
            guard steps < 128, let parent = parentOf(current) else { return nil }
            guard let name = nameOf(current) else { return nil }
            chain.append((current, name))
            current = parent
            steps += 1
        }

        guard var partial = basePath else { return nil }
        for item in chain.reversed() {
            partial = partial.hasSuffix("/") ? partial + item.name : partial + "/" + item.name
            remember(item.id, partial)
        }
        return partial
    }

    private func remember(_ id: UInt64, _ path: String) {
        lock.lock(); defer { lock.unlock() }
        cache[id] = path
        order.append(id)
        if order.count > capacity {
            let drop = order.removeFirst()
            cache.removeValue(forKey: drop)
        }
    }
}
