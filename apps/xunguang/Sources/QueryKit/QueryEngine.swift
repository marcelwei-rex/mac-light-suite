import Foundation
import Darwin
import ScannerKit
import IndexKit

public struct Hit: Sendable, Equatable {
    public var id: UInt64
    public var name: String
    public var path: String
    public var kind: EntryKind
    public var size: Int64
    public var mtimeSec: Int64
    public var score: Int
}

/// 查询引擎：快照上做子串扫描 + 过滤 + 有界 top-K，命中后回查 SQLite 拿展示字段。
public final class QueryEngine: @unchecked Sendable {
    private let store: IndexStore
    private let lock = NSLock()
    /// 快照和路径构造器必须成对发布，否则查询可能拿到"新快照 + 旧根路径"
    private struct View {
        let snapshot: Snapshot
        let builder: PathBuilder
    }
    private var view: View?
    public let delta = DeltaOverlay()

    public init(store: IndexStore, roots: [UInt64: String]) {
        self.store = store
        self.view = View(
            snapshot: Snapshot(rows: [], generation: 0),
            builder: PathBuilder(
            rootPaths: roots,
            parentOf: { [weak store] id in
                guard let store, let entry = try? store.entry(id) else { return nil }
                return entry.parentID
            },
            nameOf: { [weak store] id in
                guard let store, let entry = try? store.entry(id) else { return nil }
                return entry.nameRaw
            }
        ))
    }

    public var generation: UInt64 {
        lock.lock(); defer { lock.unlock() }
        return view?.snapshot.generation ?? 0
    }

    /// 装上现成快照（mmap 或内存），只重建路径构造器，不做 400 万行重扫。
    public func install(_ snap: Snapshot, roots: [UInt64: String]) {
        let b = PathBuilder(
            rootPaths: roots,
            parentOf: { [weak store] id in
                guard let store, let entry = try? store.entry(id) else { return nil }
                return entry.parentID
            },
            nameOf: { [weak store] id in
                guard let store, let entry = try? store.entry(id) else { return nil }
                return entry.nameRaw
            }
        )
        lock.lock()
        view = View(snapshot: snap, builder: b)
        lock.unlock()
    }

    /// 从 SQLite 重建快照，装进引擎并返回（供落盘用）。
    @discardableResult
    public func rebuild(roots explicitRoots: [UInt64: String]? = nil, generation explicit: UInt64? = nil) throws -> Snapshot {
        let roots: [UInt64: String]
        if let explicitRoots {
            roots = explicitRoots
        } else {
            roots = Dictionary(uniqueKeysWithValues: try store.roots().map { ($0.id, $0.path) })
        }
        let snap = try buildSnapshot(roots: roots, generation: explicit)
        install(snap, roots: roots)
        return snap
    }

    /// 只构建不发布：调用方写盘、映射、校验通过后再 install。
    public func buildSnapshot(roots explicitRoots: [UInt64: String]? = nil, generation explicit: UInt64? = nil) throws -> Snapshot {
        _ = explicitRoots
        let generation = explicit
            ?? (try? store.nextGeneration())
            ?? (UInt64((try? store.meta("generation")) ?? nil ?? "0") ?? 0)
        let snapBuilder = SnapshotBuilder()
        try store.forEachEntry { id, parent, key, kind, size, mtime, flags in
            snapBuilder.add(id: id, parent: parent, key: key, kind: kind, size: size, mtimeSec: mtime, flags: flags)
        }
        let snap = snapBuilder.finish(generation: generation)
        // 4.18M 行的字符串分配会留下大量空 arena，归还给系统。
        malloc_zone_pressure_relief(nil, 0)
        return snap
    }

    public func reload(generation explicit: UInt64? = nil) throws {
        _ = try rebuild(generation: explicit)
    }

    public func search(_ raw: String, limit: Int = 500) throws -> [Hit] {
        let query = QueryParser.parse(raw)
        return try search(parsed: query, limit: limit)
    }

    public func search(parsed: ParsedQuery, limit: Int = 500) throws -> [Hit] {
        guard !parsed.isEmpty else { return [] }
        lock.lock()
        let current = view
        lock.unlock()
        guard let snap = current?.snapshot else { return [] }

        let needleList: [[UInt8]] = (parsed.tokens + parsed.phrases).map { Array($0.utf8) }
        let excluded: [[UInt8]] = parsed.excluded.map { Array($0.utf8) }
        let extNeedles: [[UInt8]] = (parsed.extensions ?? []).map { Array(("." + $0).utf8) }
        let pathScope = parsed.pathScope.flatMap { $0.isEmpty ? nil : $0 }
        let excludedPaths = parsed.excludedPaths.filter { !$0.isEmpty }
        let hasPathFilter = pathScope != nil || !excludedPaths.isEmpty
        let builder = current?.builder

        // 预留少量余量，避免快照里个别已被删除的条目占掉 limit 名额
        let heapLimit = limit + 32
        var heap = CandidateHeap(limit: heapLimit, better: Self.better)

        func candidatePathMatches(
            id: UInt64,
            parentID: UInt64,
            keys: UnsafeBufferPointer<UInt8>,
            start: Int,
            length: Int
        ) -> Bool {
            guard hasPathFilter else { return true }
            guard let builder else { return false }
            let fullPath: String
            if parentID == 0 {
                guard let rootPath = builder.path(for: id) else { return false }
                fullPath = rootPath
            } else {
                guard let dirPath = builder.path(for: parentID) else { return false }
                let name = String(
                    decoding: UnsafeBufferPointer(start: keys.baseAddress!.advanced(by: start), count: length),
                    as: UTF8.self
                )
                fullPath = dirPath.hasSuffix("/") ? (dirPath + name) : (dirPath + "/" + name)
            }
            return Self.matchesPathFilter(fullPath, scope: pathScope, excludedPaths: excludedPaths)
        }

        func worseThanWorst(_ heap: CandidateHeap, score: Int, length: Int, mtime: UInt32) -> Bool {
            guard let worst = heap.worst, heap.isFull else { return false }
            return score < worst.score
                || (score == worst.score && (length > worst.keyLen
                    || (length == worst.keyLen && mtime < worst.mtime)))
        }

        snap.withKeys { keys, records, sizes, mtimes in
            // 先在整块 keys 上扫 needle（一次遍历），再用命中偏移二分反查记录。
            // 逐条 memmem 的调用开销太大：419 万条短名字时相差 20 倍以上。
            // 只有过滤条件（如 ext:pdf）时没有检索词，直接全量过一遍
            if needleList.isEmpty {
                for index in 0..<records.count {
                    let record = records[index]
                    if parsed.dirsOnly, record.kind != 1 { continue }
                    let start = Int(record.keyOff)
                    let length = Int(record.keyLen)
                    guard start + length <= keys.count else { continue }
                    var excludedHit = false
                    for ex in excluded where Self.contains(keys, start: start, length: length, needle: ex) {
                        excludedHit = true
                        break
                    }
                    if excludedHit { continue }
                    if !extNeedles.isEmpty {
                        var ok = false
                        for ex in extNeedles where Self.hasSuffix(keys, start: start, length: length, needle: ex) {
                            ok = true
                            break
                        }
                        if !ok { continue }
                    }
                    if let minSize = parsed.sizeMin, sizes[index] < UInt64(max(0, minSize)) { continue }
                    if let maxSize = parsed.sizeMax, sizes[index] > UInt64(max(0, maxSize)) { continue }
                    if let after = parsed.modifiedAfter, Int64(mtimes[index]) < after { continue }
                    if let before = parsed.modifiedBefore, Int64(mtimes[index]) > before { continue }
                    if worseThanWorst(heap, score: 1, length: length, mtime: mtimes[index]) { continue }
                    if !candidatePathMatches(id: UInt64(record.id), parentID: UInt64(record.parent), keys: keys, start: start, length: length) {
                        continue
                    }
                    heap.push(Candidate(id: record.id, score: 1, keyLen: length, mtime: mtimes[index]))
                }
                return
            }

            // 前缀索引：前缀命中足够多时只扫这一段，省掉 400 万条全量扫描。
            // 注意仍要走完全部过滤条件（含 path:/-path:），并且用同一套排序规则。
            if needleList.count == 1, let needle = needleList.first {
                var prefixHeap = CandidateHeap(limit: heapLimit, better: Self.better)
                snap.withOrder { order in
                    var lo = 0
                    var hi = order.count
                    while lo < hi {
                        let mid = (lo + hi) / 2
                        let record = records[Int(order[mid])]
                        if Self.comparePrefix(keys, record: record, needle: needle) < 0 {
                            lo = mid + 1
                        } else {
                            hi = mid
                        }
                    }
                    var i = lo
                    var visited = 0
                    while i < order.count, visited < 400_000 {
                        let record = records[Int(order[i])]
                        guard Self.hasPrefixBytes(keys, record: record, needle: needle) else { break }
                        let index = Int(order[i])
                        i += 1
                        visited += 1

                        if parsed.dirsOnly, record.kind != 1 { continue }
                        let start = Int(record.keyOff)
                        let length = Int(record.keyLen)
                        var excludedHit = false
                        for ex in excluded where Self.contains(keys, start: start, length: length, needle: ex) {
                            excludedHit = true
                            break
                        }
                        if excludedHit { continue }
                        if !extNeedles.isEmpty {
                            var ok = false
                            for ex in extNeedles where Self.hasSuffix(keys, start: start, length: length, needle: ex) {
                                ok = true
                                break
                            }
                            if !ok { continue }
                        }
                        if let minSize = parsed.sizeMin, sizes[index] < UInt64(max(0, minSize)) { continue }
                        if let maxSize = parsed.sizeMax, sizes[index] > UInt64(max(0, maxSize)) { continue }
                        if let after = parsed.modifiedAfter, Int64(mtimes[index]) < after { continue }
                        if let before = parsed.modifiedBefore, Int64(mtimes[index]) > before { continue }
                        let sc = length == needle.count ? 3 : 2
                        if worseThanWorst(prefixHeap, score: sc, length: length, mtime: mtimes[index]) { continue }
                        if !candidatePathMatches(id: UInt64(record.id), parentID: UInt64(record.parent), keys: keys, start: start, length: length) {
                            continue
                        }
                        prefixHeap.push(
                            Candidate(id: record.id, score: sc, keyLen: length, mtime: mtimes[index])
                        )
                    }
                }
                if prefixHeap.isFull {
                    heap = prefixHeap
                    return
                }
            }

            if needleList.count == 1, let needle = needleList.first {
                Self.scanBlob(keys, records, needle) { index, position in
                    let record = records[index]
                    if parsed.dirsOnly, record.kind != 1 { return }
                    let start = Int(record.keyOff)
                    let length = Int(record.keyLen)
                    guard start + length <= keys.count else { return }
                    var excludedHit = false
                    for ex in excluded where Self.contains(keys, start: start, length: length, needle: ex) {
                        excludedHit = true
                        break
                    }
                    if excludedHit { return }
                    if !extNeedles.isEmpty {
                        var ok = false
                        for ex in extNeedles where Self.hasSuffix(keys, start: start, length: length, needle: ex) {
                            ok = true
                            break
                        }
                        if !ok { return }
                    }
                    if let minSize = parsed.sizeMin, sizes[index] < UInt64(max(0, minSize)) { return }
                    if let maxSize = parsed.sizeMax, sizes[index] > UInt64(max(0, maxSize)) { return }
                    if let after = parsed.modifiedAfter, Int64(mtimes[index]) < after { return }
                    if let before = parsed.modifiedBefore, Int64(mtimes[index]) > before { return }
                    let score = position == 0 ? (length == needle.count ? 3 : 2) : 1
                    // 堆已满且必然不如堆顶时直接跳过，省掉路径解析与 Candidate 构造。
                    if worseThanWorst(heap, score: score, length: length, mtime: mtimes[index]) { return }
                    if !candidatePathMatches(id: UInt64(record.id), parentID: UInt64(record.parent), keys: keys, start: start, length: length) {
                        return
                    }
                    heap.push(Candidate(id: record.id, score: score, keyLen: length, mtime: mtimes[index]))
                }
                return
            }

            // 多词：逐条记录检查所有词，只维护一个有界堆，不建百万级中间数组
            for index in 0..<records.count {
                let record = records[index]
                if parsed.dirsOnly, record.kind != 1 { continue }
                let start = Int(record.keyOff)
                let length = Int(record.keyLen)
                guard start + length <= keys.count else { continue }

                var score = 3
                var allMatch = true
                for needle in needleList {
                    guard let position = Self.position(of: needle, keys: keys, start: start, length: length) else {
                        allMatch = false
                        break
                    }
                    let tokenScore = position == 0 ? (length == needle.count ? 3 : 2) : 1
                    score = min(score, tokenScore)
                }
                if !allMatch { continue }

                var excludedHit = false
                for need in excluded where Self.contains(keys, start: start, length: length, needle: need) {
                    excludedHit = true
                    break
                }
                if excludedHit { continue }

                if !extNeedles.isEmpty {
                    var ok = false
                    for need in extNeedles where Self.hasSuffix(keys, start: start, length: length, needle: need) {
                        ok = true
                        break
                    }
                    if !ok { continue }
                }
                if let minSize = parsed.sizeMin, sizes[index] < UInt64(max(0, minSize)) { continue }
                if let maxSize = parsed.sizeMax, sizes[index] > UInt64(max(0, maxSize)) { continue }
                if let after = parsed.modifiedAfter, Int64(mtimes[index]) < after { continue }
                if let before = parsed.modifiedBefore, Int64(mtimes[index]) > before { continue }
                if worseThanWorst(heap, score: score, length: length, mtime: mtimes[index]) { continue }
                if !candidatePathMatches(id: UInt64(record.id), parentID: UInt64(record.parent), keys: keys, start: start, length: length) {
                    continue
                }

                heap.push(Candidate(id: record.id, score: score, keyLen: length, mtime: mtimes[index]))
            }
        }

        // delta：新增/改名/改属性的条目（数量小，线性匹配即可）
        let deltaContents = delta.contents()
        for (id, lite) in deltaContents.upserts {
            let keyBytes = Array(lite.key.utf8)
            var matched = true
            for needle in needleList where !Self.containsBytes(keyBytes, needle) {
                matched = false
                break
            }
            if !matched { continue }
            var excludedHit = false
            for ex in excluded where Self.containsBytes(keyBytes, ex) {
                excludedHit = true
                break
            }
            if excludedHit { continue }
            if !extNeedles.isEmpty {
                var ok = false
                for ex in extNeedles where Self.hasSuffixBytes(keyBytes, ex) {
                    ok = true
                    break
                }
                if !ok { continue }
            }
            if parsed.dirsOnly, lite.kind != .directory { continue }
            if let minSize = parsed.sizeMin, lite.size < minSize { continue }
            if let maxSize = parsed.sizeMax, lite.size > maxSize { continue }
            if let after = parsed.modifiedAfter, lite.mtimeSec < after { continue }
            if let before = parsed.modifiedBefore, lite.mtimeSec > before { continue }
            let sc = Self.scoreBytes(keyBytes, needleList.first)
            let mtime = UInt32(clamping: lite.mtimeSec)
            if worseThanWorst(heap, score: sc, length: keyBytes.count, mtime: mtime) { continue }
            if hasPathFilter {
                guard let fullPath = builder?.path(for: id),
                      Self.matchesPathFilter(fullPath, scope: pathScope, excludedPaths: excludedPaths) else { continue }
            }
            heap.push(
                Candidate(
                    id: UInt32(truncatingIfNeeded: id),
                    score: sc,
                    keyLen: keyBytes.count,
                    mtime: mtime
                )
            )
        }

        var ordered = heap.sortedBestFirst()
        if !deltaContents.tombstones.isEmpty {
            ordered.removeAll { deltaContents.tombstones.contains(UInt64($0.id)) }
        }
        guard !ordered.isEmpty else { return [] }

        let ids = ordered.map { UInt64($0.id) }
        let entries = try store.entryView(ids: ids)
        var byID: [UInt64: Entry] = [:]
        for e in entries { byID[e.id] = e }

        var hits: [Hit] = []
        var seen: Set<UInt64> = []
        for candidate in ordered {
            let id = UInt64(candidate.id)
            guard seen.insert(id).inserted else { continue }
            guard let entry = byID[id] else { continue }
            guard let path = builder?.path(for: id) else { continue }
            if hasPathFilter, !Self.matchesPathFilter(path, scope: pathScope, excludedPaths: excludedPaths) { continue }
            hits.append(
                Hit(
                    id: id,
                    name: entry.nameRaw,
                    path: path,
                    kind: entry.kind,
                    size: entry.size,
                    mtimeSec: entry.mtimeNS / 1_000_000_000,
                    score: candidate.score
                )
            )
            if hits.count >= limit { break }
        }
        return hits
    }

    // MARK: - 匹配原语

    private static func contains(_ keys: UnsafeBufferPointer<UInt8>, start: Int, length: Int, needle: [UInt8]) -> Bool {
        guard !needle.isEmpty, length >= needle.count else { return false }
        let base = keys.baseAddress!.advanced(by: start)
        return needle.withUnsafeBufferPointer { n in
            memmem(base, length, n.baseAddress, n.count) != nil
        }
    }

    /// needle 在记录名字里的位置，没命中返回 nil。
    private static func position(
        of needle: [UInt8],
        keys: UnsafeBufferPointer<UInt8>,
        start: Int,
        length: Int
    ) -> Int? {
        guard needle.count <= length, let base = keys.baseAddress else { return nil }
        return needle.withUnsafeBufferPointer { nb -> Int? in
            guard let found = memmem(base + start, length, nb.baseAddress!, needle.count) else { return nil }
            return Int(bitPattern: found) - Int(bitPattern: base) - start
        }
    }

    /// 把记录的名字和 needle 做字典序比较（前缀二分用）。
    private static func comparePrefix(_ keys: UnsafeBufferPointer<UInt8>, record: SnapshotRecord, needle: [UInt8]) -> Int {
        let start = Int(record.keyOff)
        let length = Int(record.keyLen)
        let n = min(length, needle.count)
        guard let base = keys.baseAddress else { return 0 }
        let cmp = needle.withUnsafeBufferPointer { nb in
            Int(memcmp(base + start, nb.baseAddress!, n))
        }
        if cmp != 0 { return cmp }
        if length != needle.count { return length < needle.count ? -1 : 1 }
        return 0
    }

    private static func hasPrefixBytes(_ keys: UnsafeBufferPointer<UInt8>, record: SnapshotRecord, needle: [UInt8]) -> Bool {
        let start = Int(record.keyOff)
        let length = Int(record.keyLen)
        guard length >= needle.count, let base = keys.baseAddress else { return false }
        return needle.withUnsafeBufferPointer { nb in
            memcmp(base + start, nb.baseAddress!, needle.count) == 0
        }
    }

    /// 在整块 keys 上找 needle，回调 (记录下标, 命中位置)。命中不得跨记录边界。
    private static func scanBlob(
        _ keys: UnsafeBufferPointer<UInt8>,
        _ records: UnsafeBufferPointer<SnapshotRecord>,
        _ needle: [UInt8],
        _ onHit: (Int, Int) -> Void
    ) {
        guard !needle.isEmpty, let base = keys.baseAddress, !records.isEmpty else { return }
        var searchStart = 0
        var cursor = 0
        needle.withUnsafeBufferPointer { n in
            guard let nBase = n.baseAddress else { return }
            var processed = 0
            while searchStart < keys.count {
                guard let found = memmem(base + searchStart, keys.count - searchStart, nBase, n.count) else { break }
                let hit = Int(bitPattern: found) - Int(bitPattern: base)
                // 命中偏移单调递增，记录游标只前进不回退（比每条二分快一个量级）
                while cursor + 1 < records.count, Int(records[cursor + 1].keyOff) <= hit {
                    cursor += 1
                }
                let offset = Int(records[cursor].keyOff)
                if hit + n.count <= offset + Int(records[cursor].keyLen) {
                    onHit(cursor, hit - offset)
                    processed += 1
                    if processed >= 2_000_000 { return }
                    searchStart = hit + max(1, n.count)
                    continue
                }
                searchStart = hit + 1
            }
        }
    }

    private static func containsBytes(_ haystack: [UInt8], _ needle: [UInt8]) -> Bool {
        guard !needle.isEmpty, haystack.count >= needle.count else { return false }
        return haystack.withUnsafeBufferPointer { h in
            needle.withUnsafeBufferPointer { n in
                memmem(h.baseAddress, h.count, n.baseAddress, n.count) != nil
            }
        }
    }

    private static func hasSuffixBytes(_ haystack: [UInt8], _ needle: [UInt8]) -> Bool {
        guard haystack.count >= needle.count else { return false }
        let offset = haystack.count - needle.count
        for i in 0..<needle.count where haystack[offset + i] != needle[i] { return false }
        return true
    }

    private static func pathMatches(_ path: String, pattern: String) -> Bool {
        let trimmed = pattern.count > 1 && pattern.hasSuffix("/") ? String(pattern.dropLast()) : pattern
        if trimmed.hasPrefix("/") {
            if trimmed == "/" { return true }
            let lowerPath = path.lowercased()
            let lowerPat = trimmed.lowercased()
            return lowerPath == lowerPat || lowerPath.hasPrefix(lowerPat + "/")
        }
        return path.localizedCaseInsensitiveContains(trimmed)
    }

    private static func matchesPathFilter(_ path: String, scope: String?, excludedPaths: [String]) -> Bool {
        if let scope, !scope.isEmpty, !pathMatches(path, pattern: scope) {
            return false
        }
        for ex in excludedPaths where !ex.isEmpty {
            if pathMatches(path, pattern: ex) { return false }
        }
        return true
    }

    private static func scoreBytes(_ key: [UInt8], _ needle: [UInt8]?) -> Int {
        guard let needle, !needle.isEmpty else { return 1 }
        if key.count == needle.count, key == needle { return 3 }
        if key.count >= needle.count, Array(key.prefix(needle.count)) == needle { return 2 }
        return 1
    }

    private static func hasSuffix(_ keys: UnsafeBufferPointer<UInt8>, start: Int, length: Int, needle: [UInt8]) -> Bool {
        guard length >= needle.count else { return false }
        for (i, byte) in needle.enumerated() {
            if keys[start + length - needle.count + i] != byte { return false }
        }
        return true
    }

    private static func score(_ keys: UnsafeBufferPointer<UInt8>, start: Int, length: Int, needle: [UInt8]?) -> Int {
        guard let needle, !needle.isEmpty else { return 1 }
        if length == needle.count {
            var equal = true
            for i in 0..<length where keys[start + i] != needle[i] { equal = false; break }
            if equal { return 3 }
        }
        if length >= needle.count {
            var prefix = true
            for i in 0..<needle.count where keys[start + i] != needle[i] { prefix = false; break }
            if prefix { return 2 }
        }
        return 1
    }

    private static func better(_ a: Candidate, _ b: Candidate) -> Bool {
        if a.score != b.score { return a.score > b.score }
        if a.keyLen != b.keyLen { return a.keyLen < b.keyLen }
        if a.mtime != b.mtime { return a.mtime > b.mtime }
        return a.id < b.id
    }
}

struct Candidate: Equatable {
    var id: UInt32
    var score: Int
    var keyLen: Int
    var mtime: UInt32
}

/// 有界最小堆：堆顶是"最差"的候选，超过容量就替换堆顶。
struct CandidateHeap {
    private var items: [Candidate] = []
    private let limit: Int
    private let isBetter: (Candidate, Candidate) -> Bool

    init(limit: Int, better: @escaping (Candidate, Candidate) -> Bool) {
        self.limit = max(1, limit)
        self.isBetter = better
    }

    var count: Int { items.count }

    var worst: Candidate? { items.first }

    var isFull: Bool { items.count >= limit }

    mutating func push(_ value: Candidate) {
        if items.count < limit {
            items.append(value)
            siftUp(items.count - 1)
        } else if let worst = items.first, isBetter(value, worst) {
            items[0] = value
            siftDown(0)
        }
    }

    func sortedBestFirst() -> [Candidate] {
        items.sorted(by: isBetter)
    }

    private func worse(_ a: Candidate, _ b: Candidate) -> Bool { isBetter(b, a) }

    private mutating func siftUp(_ index: Int) {
        var child = index
        while child > 0 {
            let parent = (child - 1) / 2
            if worse(items[child], items[parent]) {
                items.swapAt(child, parent)
                child = parent
            } else {
                break
            }
        }
    }

    private mutating func siftDown(_ index: Int) {
        var parent = index
        while true {
            let left = parent * 2 + 1
            let right = left + 1
            var worst = parent
            if left < items.count, worse(items[left], items[worst]) { worst = left }
            if right < items.count, worse(items[right], items[worst]) { worst = right }
            if worst == parent { break }
            items.swapAt(parent, worst)
            parent = worst
        }
    }
}
