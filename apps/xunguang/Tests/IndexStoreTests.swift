import Foundation
import ScannerKit
import IndexKit

func indexStoreTests() {
    func makeStore() throws -> (IndexStore, UInt64, TempDir) {
        let dir = try TempDir()
        let store = try IndexStore(path: dir.url.appendingPathComponent("i.sqlite").path)
        try store.migrate()
        let rootID = try store.upsertRoot(path: dir.url.path, volumeSeq: 0, priority: 0)
        return (store, rootID, dir)
    }

    func file(_ name: String, size: Int64 = 0) -> ScannedEntry {
        ScannedEntry(name: name, kind: .file, fileID: 0, size: size, mtimeNS: 1, ctimeNS: 1, flags: 0)
    }

    test("store: 写入/更新/代次删除") {
        let (store, rootID, dir) = try! makeStore()
        defer { _ = dir }
        let d = try! store.beginDirectory(
            parentID: rootID, name: "d", fileID: 555, volumeSeq: 0, path: "/d", generation: 1
        )
        try! store.addEntries([file("a.txt"), file("b.txt")], parentID: d, generation: 1)
        try! store.addEntries([file("c.txt")], parentID: rootID, generation: 1)
        expectEqual(try! store.count(), 5, "root + d + a + b + c")

        try! store.addEntries([file("a.txt", size: 9)], parentID: d, generation: 1)
        expectEqual(try! store.count(), 5, "同名 upsert 不新增")
        expectEqual(try! store.snapshotRows().first(where: { $0.key == "a.txt" })?.size, 9, "size 更新")

        try! store.endDirectory(d, generation: 2, complete: true)
        expectEqual(try! store.count(), 3, "root + d + c；a、b 被删")

        try! store.endDirectory(d, generation: 2, complete: false)
        expectEqual(try! store.count(), 3, "未完成不删")
    }

    test("store: 目录唯一性与硬链接") {
        let (store, rootID, dir) = try! makeStore()
        defer { _ = dir }
        let d1 = try! store.beginDirectory(parentID: rootID, name: "d1", fileID: 777, volumeSeq: 0, path: "/d1", generation: 1)
        let d2 = try! store.beginDirectory(parentID: rootID, name: "d1-again", fileID: 777, volumeSeq: 0, path: "/d1", generation: 1)
        expectEqual(d1, d2, "同一目录 fileID 复用同一条目")

        // 同一 fileID 的两个硬链接：不同父目录、不同名字，必须两条
        try! store.apply(
            .init(upserts: [
                Entry(parentID: rootID, nameRaw: "h1", kind: .file, fileID: 999, volumeSeq: 0),
                Entry(parentID: rootID, nameRaw: "h2", kind: .file, fileID: 999, volumeSeq: 0),
            ]),
            generation: 1
        )
        expectEqual(try! store.count(), 4, "d1 + h1 + h2 + 根?")
    }

    test("store: 子树删除与 meta") {
        let (store, rootID, dir) = try! makeStore()
        defer { _ = dir }
        let d = try! store.beginDirectory(parentID: rootID, name: "d", fileID: 1, volumeSeq: 0, path: "/d", generation: 1)
        let e = try! store.beginDirectory(parentID: d, name: "e", fileID: 2, volumeSeq: 0, path: "/d/e", generation: 1)
        try! store.addEntries([file("deep.txt")], parentID: e, generation: 1)

        try! store.deleteSubtree(d)
        expectEqual(try! store.count(), 1, "只剩根")

        let g1 = try! store.nextGeneration()
        let g2 = try! store.nextGeneration()
        expectTrue(g2 == g1 + 1, "generation 单调")
        expectEqual(try! store.meta("schema_version"), "1", "schema 版本")
    }

    test("store: deleteStale 只删旧代次且保留根") {
        let dir = try! TempDir()
        let store = try! IndexStore(path: dir.url.appendingPathComponent("i.sqlite").path)
        try! store.migrate()
        let root = try! store.upsertRoot(path: dir.url.path, volumeSeq: 0, priority: 0)
        let gen1 = try! store.nextGeneration()
        let child = try! store.beginDirectory(parentID: root, name: "old", fileID: 99, volumeSeq: 0, path: dir.url.path + "/old", generation: gen1)
        try! store.addEntries([ScannedEntry(name: "a.txt", kind: .file, fileID: 100, size: 1, mtimeNS: 1, ctimeNS: 1, flags: 0)], parentID: child, generation: gen1)
        let gen2 = try! store.nextGeneration()
        _ = try! store.beginDirectory(parentID: root, name: "new", fileID: 101, volumeSeq: 0, path: dir.url.path + "/new", generation: gen2)
        let removed = try! store.deleteStale(generation: gen2)
        expectTrue(removed >= 1, "删除了旧条目")
        expectTrue(try! store.childID(parentID: root, nameRaw: "old") == nil, "旧目录被删")
        expectTrue(try! store.childID(parentID: root, nameRaw: "new") != nil, "新目录保留")
        expectTrue(try! store.entry(root) != nil, "根保留")
    }
}
