import Foundation
import ScannerKit

public struct SnapshotRecord: Sendable, Equatable {
    public var id: UInt32
    public var parent: UInt32
    public var keyOff: UInt32
    public var keyLen: UInt16
    public var kind: UInt8
    public var flags: UInt8

    public init(id: UInt32, parent: UInt32, keyOff: UInt32, keyLen: UInt16, kind: UInt8, flags: UInt8) {
        self.id = id
        self.parent = parent
        self.keyOff = keyOff
        self.keyLen = keyLen
        self.kind = kind
        self.flags = flags
    }
}

/// 快照文件头（64 字节，小端）。
struct SnapshotHeader {
    static let magic: UInt32 = 0x4E53_4646 // "FFSN"
    static let version: UInt32 = 2
    static let size = 64

    var magicValue: UInt32
    var versionValue: UInt32
    var generation: UInt64
    var count: UInt32
    var keysLength: UInt32
    var keysOffset: UInt32
    var recordsOffset: UInt32
    var sizesOffset: UInt32
    var mtimesOffset: UInt32
    var orderOffset: UInt32
    var reserved: UInt32
    var padding: UInt64 = 0
    var padding2: UInt64 = 0
}

/// 不可变快照：检索键 blob + 16B 记录 + 列式 size/mtime。
/// 展示用的原始名字、纳秒时间、路径不驻留这里，命中后回查 SQLite。
///
/// 支持两种存法：内存数组（刚扫描完）与 mmap 文件（冷启动直接映射，
/// 不占私有内存、也省掉十几秒的重建）。
public final class Snapshot: @unchecked Sendable {
    public let generation: UInt64
    private let storage: Storage

    private enum Storage {
        case arrays(keys: [UInt8], records: [SnapshotRecord], sizes: [UInt64], mtimes: [UInt32], order: [UInt32])
        case mapped(Data, SnapshotHeader)
    }

    init(keys: [UInt8], records: [SnapshotRecord], sizes: [UInt64], mtimes: [UInt32], order: [UInt32]? = nil, generation: UInt64) {
        let sorted = order ?? Self.makeOrder(keys: keys, records: records)
        self.storage = .arrays(keys: keys, records: records, sizes: sizes, mtimes: mtimes, order: sorted)
        self.generation = generation
    }

    private init(mapped data: Data, header: SnapshotHeader) {
        self.storage = .mapped(data, header)
        self.generation = header.generation
    }

    public init(
        rows: [(id: UInt64, parent: UInt64, key: String, kind: EntryKind, size: Int64, mtimeSec: Int64, flags: UInt32)],
        generation: UInt64
    ) {
        self.generation = generation
        var keys: [UInt8] = []
        var records: [SnapshotRecord] = []
        var sizes: [UInt64] = []
        var mtimes: [UInt32] = []
        keys.reserveCapacity(rows.reduce(0) { $0 + $1.key.utf8.count + 1 })
        records.reserveCapacity(rows.count)
        sizes.reserveCapacity(rows.count)
        mtimes.reserveCapacity(rows.count)

        for row in rows {
            let utf8 = Array(row.key.utf8)
            let offset = keys.count
            keys.append(contentsOf: utf8)
            keys.append(0)
            records.append(
                SnapshotRecord(
                    id: UInt32(truncatingIfNeeded: row.id),
                    parent: UInt32(truncatingIfNeeded: row.parent),
                    keyOff: UInt32(offset),
                    keyLen: UInt16(clamping: utf8.count),
                    kind: row.kind.rawValue,
                    flags: UInt8(truncatingIfNeeded: row.flags)
                )
            )
            sizes.append(UInt64(max(0, row.size)))
            mtimes.append(UInt32(clamping: row.mtimeSec))
        }
        self.storage = .arrays(
            keys: keys, records: records, sizes: sizes, mtimes: mtimes,
            order: Self.makeOrder(keys: keys, records: records)
        )
    }

    public var count: Int {
        switch storage {
        case let .arrays(_, records, _, _, _): return records.count
        case let .mapped(_, header): return Int(header.count)
        }
    }

    public func record(at index: Int) -> SnapshotRecord {
        switch storage {
        case let .arrays(_, records, _, _, _): return records[index]
        case let .mapped(data, header):
            return data.withUnsafeBytes { raw in
                raw.baseAddress!.advanced(by: Int(header.recordsOffset))
                    .assumingMemoryBound(to: SnapshotRecord.self)[index]
            }
        }
    }

    public func size(at index: Int) -> UInt64 {
        switch storage {
        case let .arrays(_, _, sizes, _, _): return sizes[index]
        case let .mapped(data, header):
            return data.withUnsafeBytes { raw in
                raw.baseAddress!.advanced(by: Int(header.sizesOffset))
                    .assumingMemoryBound(to: UInt64.self)[index]
            }
        }
    }

    public func mtime(at index: Int) -> UInt32 {
        switch storage {
        case let .arrays(_, _, _, mtimes, _): return mtimes[index]
        case let .mapped(data, header):
            return data.withUnsafeBytes { raw in
                raw.baseAddress!.advanced(by: Int(header.mtimesOffset))
                    .assumingMemoryBound(to: UInt32.self)[index]
            }
        }
    }

    /// 按名字排序的记录下标（前缀查询用二分）。
    public func withOrder<R>(_ body: (UnsafeBufferPointer<UInt32>) -> R) -> R {
        switch storage {
        case let .arrays(_, _, _, _, order):
            return order.withUnsafeBufferPointer { body($0) }
        case let .mapped(data, header):
            return data.withUnsafeBytes { raw in
                let start = raw.baseAddress!.advanced(by: Int(header.orderOffset))
                    .assumingMemoryBound(to: UInt32.self)
                return body(UnsafeBufferPointer(start: start, count: Int(header.count)))
            }
        }
    }

    static func makeOrder(keys: [UInt8], records: [SnapshotRecord]) -> [UInt32] {
        var order = [UInt32](repeating: 0, count: records.count)
        for i in 0..<records.count { order[i] = UInt32(i) }
        keys.withUnsafeBufferPointer { kb in
            records.withUnsafeBufferPointer { rb in
                order.sort { a, b in
                    let ra = rb[Int(a)]
                    let rbb = rb[Int(b)]
                    let la = Int(ra.keyLen)
                    let lb = Int(rbb.keyLen)
                    let cmp = memcmp(kb.baseAddress! + Int(ra.keyOff), kb.baseAddress! + Int(rbb.keyOff), min(la, lb))
                    if cmp != 0 { return cmp < 0 }
                    if la != lb { return la < lb }
                    return ra.id < rbb.id
                }
            }
        }
        return order
    }

    /// 只读视图：keys / records / sizes / mtimes。
    public func withKeys<R>(
        _ body: (UnsafeBufferPointer<UInt8>, UnsafeBufferPointer<SnapshotRecord>, UnsafeBufferPointer<UInt64>, UnsafeBufferPointer<UInt32>) throws -> R
    ) rethrows -> R {
        switch storage {
        case let .arrays(keys, records, sizes, mtimes, _):
            return try keys.withUnsafeBufferPointer { k in
                try records.withUnsafeBufferPointer { r in
                    try sizes.withUnsafeBufferPointer { s in
                        try mtimes.withUnsafeBufferPointer { m in
                            try body(k, r, s, m)
                        }
                    }
                }
            }
        case let .mapped(data, header):
            return try data.withUnsafeBytes { raw -> R in
                let base = raw.baseAddress!
                let keys = UnsafeBufferPointer(
                    start: base.advanced(by: Int(header.keysOffset)).assumingMemoryBound(to: UInt8.self),
                    count: Int(header.keysLength)
                )
                let records = UnsafeBufferPointer(
                    start: base.advanced(by: Int(header.recordsOffset)).assumingMemoryBound(to: SnapshotRecord.self),
                    count: Int(header.count)
                )
                let sizes = UnsafeBufferPointer(
                    start: base.advanced(by: Int(header.sizesOffset)).assumingMemoryBound(to: UInt64.self),
                    count: Int(header.count)
                )
                let mtimes = UnsafeBufferPointer(
                    start: base.advanced(by: Int(header.mtimesOffset)).assumingMemoryBound(to: UInt32.self),
                    count: Int(header.count)
                )
                return try body(keys, records, sizes, mtimes)
            }
        }
    }

    // MARK: - 落盘 / 映射

    /// 把数组快照写成文件：头部 + keys + records + sizes + mtimes，各段 8 字节对齐。
    public func write(to url: URL) throws {
        guard case let .arrays(keys, records, sizes, mtimes, order) = storage else {
            throw NSError(domain: "findfast.snapshot", code: 1, userInfo: [NSLocalizedDescriptionKey: "只有内存快照可以落盘"])
        }
        let count = records.count
        var header = SnapshotHeader(
            magicValue: SnapshotHeader.magic,
            versionValue: SnapshotHeader.version,
            generation: generation,
            count: UInt32(count),
            keysLength: UInt32(keys.count),
            keysOffset: UInt32(Self.pad8(SnapshotHeader.size)),
            recordsOffset: 0,
            sizesOffset: 0,
            mtimesOffset: 0,
            orderOffset: 0,
            reserved: 0
        )
        header.recordsOffset = UInt32(Self.pad8(Int(header.keysOffset) + keys.count))
        header.sizesOffset = UInt32(Self.pad8(Int(header.recordsOffset) + records.count * MemoryLayout<SnapshotRecord>.stride))
        header.mtimesOffset = UInt32(Self.pad8(Int(header.sizesOffset) + sizes.count * MemoryLayout<UInt64>.stride))
        header.orderOffset = UInt32(Self.pad8(Int(header.mtimesOffset) + mtimes.count * MemoryLayout<UInt32>.stride))
        let total = Self.pad8(Int(header.orderOffset) + count * MemoryLayout<UInt32>.stride)

        let tmp = url.deletingLastPathComponent()
            .appendingPathComponent("snapshot-\(UUID().uuidString).tmp")
        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        guard fd >= 0 else {
            throw NSError(domain: "findfast.snapshot", code: 2, userInfo: [NSLocalizedDescriptionKey: "无法创建快照文件"])
        }
        defer { close(fd) }

        var written = 0
        func pad(to target: Int) throws {
            guard written < target else { return }
            var zeros = [UInt8](repeating: 0, count: 64 * 1024)
            var remaining = target - written
            try zeros.withUnsafeMutableBufferPointer { buffer in
                while remaining > 0 {
                    let chunk = min(remaining, buffer.count)
                    try Self.writeAll(fd, UnsafeRawBufferPointer(UnsafeBufferPointer(start: buffer.baseAddress, count: chunk)))
                    remaining -= chunk
                    written += chunk
                }
            }
        }

        try withUnsafeBytes(of: &header) { raw in
            try Self.writeAll(fd, raw)
        }
        written += MemoryLayout<SnapshotHeader>.size
        try pad(to: Int(header.keysOffset))
        try keys.withUnsafeBufferPointer { buffer in
            try Self.writeAll(fd, UnsafeRawBufferPointer(buffer))
        }
        written += keys.count
        try pad(to: Int(header.recordsOffset))
        try records.withUnsafeBufferPointer { buffer in
            try Self.writeAll(fd, UnsafeRawBufferPointer(buffer))
        }
        written += records.count * MemoryLayout<SnapshotRecord>.stride
        try pad(to: Int(header.sizesOffset))
        try sizes.withUnsafeBufferPointer { buffer in
            try Self.writeAll(fd, UnsafeRawBufferPointer(buffer))
        }
        written += sizes.count * MemoryLayout<UInt64>.stride
        try pad(to: Int(header.mtimesOffset))
        try mtimes.withUnsafeBufferPointer { buffer in
            try Self.writeAll(fd, UnsafeRawBufferPointer(buffer))
        }
        written += mtimes.count * MemoryLayout<UInt32>.stride
        try pad(to: Int(header.orderOffset))
        try order.withUnsafeBufferPointer { buffer in
            try Self.writeAll(fd, UnsafeRawBufferPointer(buffer))
        }
        written += order.count * MemoryLayout<UInt32>.stride
        try pad(to: total)

        guard fsync(fd) == 0 else {
            throw NSError(domain: "findfast.snapshot", code: 3, userInfo: [NSLocalizedDescriptionKey: "fsync 失败"])
        }
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
        } else {
            try FileManager.default.moveItem(at: tmp, to: url)
        }
    }

    /// 处理短写和 EINTR 的 write(2) 循环。
    private static func writeAll(_ fd: Int32, _ bytes: UnsafeRawBufferPointer) throws {
        guard var base = bytes.baseAddress else { return }
        var remaining = bytes.count
        while remaining > 0 {
            let n = Darwin.write(fd, base, remaining)
            if n < 0 {
                if errno == EINTR { continue }
                throw NSError(domain: "findfast.snapshot", code: 4, userInfo: [NSLocalizedDescriptionKey: "write 失败 errno=\(errno)"])
            }
            remaining -= n
            base = base.advanced(by: n)
        }
    }

    /// 冷启动直接映射；头不合法或长度对不上就返回 nil，调用方回退到重建。
    public static func loadMapped(from url: URL) -> Snapshot? {
        guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) else { return nil }
        guard data.count >= SnapshotHeader.size else { return nil }
        let header: SnapshotHeader = data.withUnsafeBytes { raw in
            raw.baseAddress!.assumingMemoryBound(to: SnapshotHeader.self).pointee
        }
        guard header.magicValue == SnapshotHeader.magic,
              header.versionValue == SnapshotHeader.version,
              header.count > 0 else { return nil }

        let count = Int(header.count)
        let size = data.count
        let keysEnd = Int(header.keysOffset) + Int(header.keysLength)
        let recordsEnd = Int(header.recordsOffset) + count * MemoryLayout<SnapshotRecord>.stride
        let sizesEnd = Int(header.sizesOffset) + count * MemoryLayout<UInt64>.stride
        let mtimesEnd = Int(header.mtimesOffset) + count * MemoryLayout<UInt32>.stride
        let orderEnd = Int(header.orderOffset) + count * MemoryLayout<UInt32>.stride

        // 各段必须落在文件内、互不重叠、按 4/8 字节对齐
        let offsets = [header.keysOffset, header.recordsOffset, header.sizesOffset, header.mtimesOffset, header.orderOffset].map(Int.init)
        let ends = [keysEnd, recordsEnd, sizesEnd, mtimesEnd, orderEnd]
        guard offsets.allSatisfy({ $0 >= SnapshotHeader.size && $0 % 8 == 0 }),
              ends.allSatisfy({ $0 <= size }) else { return nil }
        for i in 1..<offsets.count where offsets[i] < ends[i - 1] { return nil }

        // 内部索引：每条记录的 key 区间、order 里的下标都必须有效
        let ok = data.withUnsafeBytes { raw -> Bool in
            let base = raw.baseAddress!
            if Int(bitPattern: base) % 8 != 0 { return false }
            let records = base.advanced(by: Int(header.recordsOffset))
                .assumingMemoryBound(to: SnapshotRecord.self)
            for i in 0..<count {
                let record = records[i]
                if Int(record.keyOff) + Int(record.keyLen) > Int(header.keysLength) { return false }
            }
            let order = base.advanced(by: Int(header.orderOffset)).assumingMemoryBound(to: UInt32.self)
            for i in 0..<count where Int(order[i]) >= count { return false }
            return true
        }
        guard ok else { return nil }
        return Snapshot(mapped: data, header: header)
    }

    private static func pad8(_ value: Int) -> Int {
        (value + 7) & ~7
    }
}

/// 流式构建器：SQLite 游标逐行喂进来，避免 400 万行元组数组的峰值。
public final class SnapshotBuilder {
    private var keys: [UInt8] = []
    private var records: [SnapshotRecord] = []
    private var sizes: [UInt64] = []
    private var mtimes: [UInt32] = []

    public init(capacity: Int = 4_500_000) {
        keys.reserveCapacity(capacity * 30)
        records.reserveCapacity(capacity)
        sizes.reserveCapacity(capacity)
        mtimes.reserveCapacity(capacity)
    }

    public func add(id: UInt64, parent: UInt64, key: String, kind: EntryKind, size: Int64, mtimeSec: Int64, flags: UInt32) {
        let offset = keys.count
        keys.reserveCapacity(keys.count + key.utf8.count + 1)
        for byte in key.utf8 { keys.append(byte) }
        keys.append(0)
        let utf8Count = keys.count - offset - 1
        records.append(
            SnapshotRecord(
                id: UInt32(truncatingIfNeeded: id),
                parent: UInt32(truncatingIfNeeded: parent),
                keyOff: UInt32(offset),
                keyLen: UInt16(clamping: utf8Count),
                kind: kind.rawValue,
                flags: UInt8(truncatingIfNeeded: flags)
            )
        )
        sizes.append(UInt64(max(0, size)))
        mtimes.append(UInt32(clamping: mtimeSec))
    }

    public func finish(generation: UInt64) -> Snapshot {
        let snapshot = Snapshot(keys: keys, records: records, sizes: sizes, mtimes: mtimes, generation: generation)
        keys = []; records = []; sizes = []; mtimes = []
        return snapshot
    }
}
