import Foundation
import ScannerKit
import IndexKit
import QueryKit
import FindFastCore

func snapshotFileTests() {
    test("snapshot: 落盘后 mmap 读回，内容一致") {
        let dir = try! TempDir()
        let url = dir.url.appendingPathComponent("snap.bin")
        let rows: [(id: UInt64, parent: UInt64, key: String, kind: EntryKind, size: Int64, mtimeSec: Int64, flags: UInt32)] = [
            (1, 0, "abc", .file, 10, 100, 0),
            (2, 1, "目录", .directory, 0, 200, 0),
            (3, 1, "zzz", .file, 4_300_000_000, 300, 0),
        ]
        let snap = Snapshot(rows: rows, generation: 7)
        try! snap.write(to: url)

        guard let loaded = Snapshot.loadMapped(from: url) else {
            expectTrue(false, "loadMapped 返回 nil")
            return
        }
        expectEqual(loaded.count, 3, "条数")
        expectEqual(loaded.generation, 7, "代次")
        expectEqual(loaded.size(at: 2), 4_300_000_000, "大文件 size 不截断")
        expectEqual(loaded.mtime(at: 1), 200, "mtime")
        expectEqual(Int(loaded.record(at: 0).kind), Int(EntryKind.file.rawValue), "kind")

        loaded.withKeys { keys, records, sizes, mtimes in
            let record = records[0]
            let start = Int(record.keyOff)
            let bytes = Array(keys[start..<(start + Int(record.keyLen))])
            expectEqual(String(decoding: bytes, as: UTF8.self), "abc", "键内容")
            expectEqual(sizes.count, 3, "size 列")
            expectEqual(mtimes.count, 3, "mtime 列")
        }
    }

    test("snapshot: 头部偏移被破坏时拒绝加载") {
        let dir = try! TempDir()
        let url = dir.url.appendingPathComponent("bad.bin")
        let rows: [(id: UInt64, parent: UInt64, key: String, kind: EntryKind, size: Int64, mtimeSec: Int64, flags: UInt32)] = [
            (1, 0, "abc", .file, 1, 1, 0),
        ]
        try! Snapshot(rows: rows, generation: 1).write(to: url)
        var data = try! Data(contentsOf: url)
        // 把 recordsOffset 改到文件外
        data.replaceSubrange(20..<24, with: withUnsafeBytes(of: UInt32(0xFFFF_FFF0)) { Data($0) })
        try! data.write(to: url)
        expectTrue(Snapshot.loadMapped(from: url) == nil, "非法偏移应返回 nil")
    }

    test("engine: 第二次启动直接命中快照，不需要等扫描") {
        let dir = try! TempDir()
        try! FileManager.default.createDirectory(at: dir.url.appendingPathComponent("w"), withIntermediateDirectories: true)
        try! "x".write(to: dir.url.appendingPathComponent("w/c.txt"), atomically: true, encoding: .utf8)
        let dbPath = dir.url.appendingPathComponent("i.sqlite").path
        let roots = [RootSpec(path: dir.url.path, priority: 0, volumeSeq: 0)]

        var first: Engine? = Engine(store: try! IndexStore(path: dbPath), roots: roots)
        first?.start()
        waitUntil(timeout: 20) { first?.status == .ready }
        expectTrue(FileManager.default.fileExists(atPath: dir.url.appendingPathComponent("snapshot.bin").path), "快照文件已写出")
        first?.stop()
        first = nil

        let second = Engine(store: try! IndexStore(path: dbPath), roots: roots)
        defer { second.stop() }
        second.start()
        waitUntil(timeout: 3) { second.status == .ready }
        expectTrue(second.startedFromCache, "走了 mmap 快照")
        expectEqual(second.search("c.txt", limit: 5).count, 1, "缓存启动即可搜")
    }
}
