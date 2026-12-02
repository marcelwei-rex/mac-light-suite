import Foundation
import ScannerKit
import IndexKit
import FindFastCore

func ffTests() {
    func makeIndex() throws -> (String, TempDir) {
        let dir = try TempDir()
        let indexPath = dir.url.appendingPathComponent("i.sqlite").path
        let store = try IndexStore(path: indexPath)
        try store.migrate()
        let rootID = try store.upsertRoot(path: dir.url.path, volumeSeq: 0, priority: 0)
        let sub = try store.beginDirectory(
            parentID: rootID, name: "a", fileID: 21, volumeSeq: 0, path: dir.url.path + "/a", generation: 1
        )
        try store.addEntries([
            ScannedEntry(name: "c.txt", kind: .file, fileID: 0, size: 1, mtimeNS: 1, ctimeNS: 1, flags: 0)
        ], parentID: sub, generation: 1)
        try store.addEntries([
            ScannedEntry(name: "100%.txt", kind: .file, fileID: 0, size: 1, mtimeNS: 1, ctimeNS: 1, flags: 0)
        ], parentID: rootID, generation: 1)
        store.close()
        return (indexPath, dir)
    }

    test("ff: 命中/退出码/路径") {
        let (idx, dir) = try! makeIndex()
        var lines: [String] = []
        let code = FFRunner.run(args: ["c.txt", "--index", idx], out: { lines.append($0) })
        expectEqual(code, 0, "命中退出 0")
        expectEqual(lines.first, dir.url.path + "/a/c.txt", "绝对路径")
    }

    test("ff: 无命中退出 1，索引缺失退出 2") {
        let (idx, dir) = try! makeIndex()
        defer { _ = dir }
        var lines: [String] = []
        expectEqual(FFRunner.run(args: ["nope-xyz", "--index", idx], out: { lines.append($0) }), 1, "无命中 1")
        expectEqual(FFRunner.run(args: ["x", "--index", idx + ".missing"], out: { _ in }), 2, "索引缺失 2")
    }

    test("ff: 百分号按字面匹配，--json 可解析") {
        let (idx, dir) = try! makeIndex()
        defer { _ = dir }
        var lines: [String] = []
        expectEqual(FFRunner.run(args: ["100%", "--index", idx], out: { lines.append($0) }), 0, "% 字面")
        expectTrue(lines.first?.hasSuffix("100%.txt") ?? false, "命中 100%.txt")

        lines.removeAll()
        expectEqual(FFRunner.run(args: ["c.txt", "--index", idx, "--json"], out: { lines.append($0) }), 0, "json 命中")
        let data = Data(lines[0].utf8)
        let obj = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
        expectEqual(obj["is_dir"] as? Bool, false, "is_dir")
    }
}
