import Foundation
import ScannerKit

final class TestSink: ScanSink, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var names: [String] = []
    private(set) var dirs: [String] = []
    private(set) var ends: [(id: UInt64, complete: Bool)] = []
    private var nextID: UInt64 = 1000

    func beginDirectory(
        parentID: UInt64,
        name: String,
        fileID: UInt64,
        volumeSeq: UInt8,
        path: String
    ) -> UInt64 {
        lock.lock(); defer { lock.unlock() }
        nextID += 1
        names.append(name)
        dirs.append(path)
        return nextID
    }

    func addEntries(_ entries: [ScannedEntry], parentID: UInt64) {
        lock.lock(); defer { lock.unlock() }
        names.append(contentsOf: entries.map(\.name))
    }

    func endDirectory(_ id: UInt64, generation: UInt64, complete: Bool) {
        lock.lock(); defer { lock.unlock() }
        ends.append((id, complete))
    }
}

func treeScannerTests() {
    test("scan: 递归/排除/环/失败保留") {
        let dir = try! TempDir()
        let a = dir.url.appendingPathComponent("a")
        try! FileManager.default.createDirectory(at: a.appendingPathComponent("b"), withIntermediateDirectories: true)
        try! "x".write(to: a.appendingPathComponent("b/c.txt"), atomically: true, encoding: .utf8)
        try! FileManager.default.createDirectory(at: a.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try! "x".write(to: a.appendingPathComponent(".git/x"), atomically: true, encoding: .utf8)
        try! FileManager.default.createSymbolicLink(
            atPath: a.appendingPathComponent("loop").path,
            withDestinationPath: a.path
        )
        let locked = a.appendingPathComponent("locked")
        try! FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try! FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)

        let sink = TestSink()
        let scanner = TreeScanner(workers: 4)
        let root = ScanRoot(
            path: a.path,
            volumeSeq: 0,
            anchorID: 42,
            excludeNames: [".git"]
        )
        let stats = scanner.scan(root: root, generation: 1, sink: sink)

        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)

        expectEqual(stats.files, 1, "只有 c.txt")
        expectEqual(stats.dirs, 2, "b 与 locked")
        expectTrue(stats.errors >= 1, "locked 不可读应计入 errors")
        expectTrue(sink.names.contains("c.txt"), "深层文件被收集")
        expectTrue(!sink.names.contains("x"), ".git 被排除")
        expectTrue(!sink.dirs.contains { $0.hasSuffix("/loop/b") }, "符号链接不递归")
        expectTrue(sink.ends.contains { !$0.complete }, "locked 标记为未完成")
        expectTrue(sink.ends.contains { $0.complete }, "b 标记为完成")
    }

    test("scan: 并行与串行结果一致，且并发度 > 1") {
        let dir = try! TempDir()
        for i in 0..<20 {
            let sub = dir.url.appendingPathComponent("d\(i)/e\(i)")
            try! FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
            try! "x".write(to: sub.appendingPathComponent("f\(i).txt"), atomically: true, encoding: .utf8)
        }

        func run(workers: Int) -> (Set<String>, ScanStats) {
            let sink = TestSink()
            let scanner = TreeScanner(workers: workers)
            let root = ScanRoot(path: dir.url.path, volumeSeq: 0, anchorID: 1)
            let stats = scanner.scan(root: root, generation: 1, sink: sink)
            return (Set(sink.names), stats)
        }

        let (serial, _) = run(workers: 1)
        let (parallel, pstats) = run(workers: 8)
        expectEqual(parallel, serial, "集合一致")
        expectTrue(pstats.maxConcurrentDirs > 1, "8 线程确实并发")
    }
}
