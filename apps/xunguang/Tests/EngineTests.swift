import Foundation
import ScannerKit
import IndexKit
import QueryKit
import FindFastCore

func engineTests() {
    test("engine: 扫描后可按名字搜到，路径正确") {
        let dir = try! TempDir()
        let sub = dir.url.appendingPathComponent("a/b")
        try! FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try! "x".write(to: sub.appendingPathComponent("c.txt"), atomically: true, encoding: .utf8)

        let store = try! IndexStore(path: dir.url.appendingPathComponent("i.sqlite").path)
        let engine = Engine(store: store, roots: [RootSpec(path: dir.url.path, priority: 0, volumeSeq: 0)])
        defer { engine.stop() }
        engine.start()
        waitUntil(timeout: 15) { engine.status == .ready }

        let hits = engine.search("c.txt", limit: 5)
        expectEqual(hits.count, 1, "唯一命中")
        expectEqual(hits.first?.path, dir.url.path + "/a/b/c.txt", "绝对路径")
        expectTrue(engine.search("b", limit: 5).count >= 1, "目录也能被搜到")
    }

    test("engine: 运行时新建/删除文件能被增量索引反映") {
        let dir = try! TempDir()
        try! FileManager.default.createDirectory(at: dir.url.appendingPathComponent("w"), withIntermediateDirectories: true)

        let store = try! IndexStore(path: dir.url.appendingPathComponent("i.sqlite").path)
        let engine = Engine(store: store, roots: [RootSpec(path: dir.url.path, priority: 0, volumeSeq: 0)])
        defer { engine.stop() }
        engine.start()
        waitUntil(timeout: 15) { engine.status == .ready }

        let file = dir.url.appendingPathComponent("w/live-new.txt")
        try! "x".write(to: file, atomically: true, encoding: .utf8)
        waitUntil(timeout: 8) { engine.search("live-new", limit: 5).count == 1 }
        expectEqual(engine.search("live-new", limit: 5).first?.path, dir.url.path + "/w/live-new.txt", "增量命中")

        try! FileManager.default.removeItem(at: file)
        waitUntil(timeout: 8) { engine.search("live-new", limit: 5).isEmpty }
        expectEqual(engine.search("live-new", limit: 5).count, 0, "删除后消失")
    }
}
