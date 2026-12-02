import Foundation
import ScannerKit

/// 增量视图：查询时叠在快照之上，避免每次文件变化都重建 4M 条快照。
public final class DeltaOverlay: @unchecked Sendable {
    private let lock = NSLock()
    private var upserts: [UInt64: EntryLite] = [:]
    private var tombstones: Set<UInt64> = []

    public init() {}

    public func upsert(_ id: UInt64, _ lite: EntryLite) {
        lock.lock(); defer { lock.unlock() }
        upserts[id] = lite
        tombstones.remove(id)
    }

    public func remove(_ id: UInt64) {
        lock.lock(); defer { lock.unlock() }
        upserts.removeValue(forKey: id)
        tombstones.insert(id)
    }

    public var count: Int {
        lock.lock(); defer { lock.unlock() }
        return upserts.count + tombstones.count
    }

    public func isTombstoned(_ id: UInt64) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return tombstones.contains(id)
    }

    public func reset(keepingCapacity: Bool = true) {
        lock.lock(); defer { lock.unlock() }
        upserts.removeAll(keepingCapacity: keepingCapacity)
        tombstones.removeAll(keepingCapacity: keepingCapacity)
    }

    public func shouldCompact(_ threshold: Int = 20_000) -> Bool {
        count >= threshold
    }

    public func contents() -> (upserts: [UInt64: EntryLite], tombstones: Set<UInt64>) {
        lock.lock(); defer { lock.unlock() }
        return (upserts, tombstones)
    }
}
