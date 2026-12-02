import Foundation
import ScannerKit
import IndexKit
import QueryKit

func pathBuilderTests() {
    test("path: 拼接/锚点/断链/环") {
        let roots: [UInt64: String] = [10: "/Users/x"]
        let parents: [UInt64: UInt64] = [100: 10, 101: 100, 201: 202, 202: 201]
        let names: [UInt64: String] = [100: "Projects", 101: "a.txt", 201: "x", 202: "y"]
        let pb = PathBuilder(
            rootPaths: roots,
            parentOf: { parents[$0] },
            nameOf: { names[$0] }
        )
        expectEqual(pb.path(for: 101), "/Users/x/Projects/a.txt", "拼接")
        expectEqual(pb.path(for: 10), "/Users/x", "锚点")
        expectEqual(pb.path(for: 999), nil, "不存在")
        expectEqual(pb.path(for: 201), nil, "环在 128 步内返回 nil")
    }
}

func queryParserTests() {
    test("parser: 表驱动") {
        let today = Calendar.current.startOfDay(for: Date())

        let q1 = QueryParser.parse("foo bar")
        expectEqual(q1.tokens, ["foo", "bar"], "AND 分词")

        let q2 = QueryParser.parse("\"foo bar\"")
        expectEqual(q2.phrases, ["foo bar"], "短语")

        let q3 = QueryParser.parse("ext:pdf,png")
        expectEqual(q3.extensions, ["pdf", "png"], "扩展名")

        let q4 = QueryParser.parse("size:>10mb")
        expectEqual(q4.sizeMin, 10 * 1024 * 1024, "大于")

        let q5 = QueryParser.parse("size:1kb..4kb")
        expectEqual(q5.sizeMin, 1024, "区间下界")
        expectEqual(q5.sizeMax, 4096, "区间上界")

        let q6 = QueryParser.parse("dm:today")
        expectEqual(q6.modifiedAfter, Int64(today.timeIntervalSince1970), "今天")

        let q7 = QueryParser.parse("-tmp")
        expectEqual(q7.excluded, ["tmp"], "排除")

        let q8 = QueryParser.parse("foo/")
        expectEqual(q8.tokens, ["foo"], "目录词")
        expectTrue(q8.dirsOnly, "目录限定")

        let q9 = QueryParser.parse("É")
        expectEqual(q9.tokens, ["é"], "查询串也折叠")

        let q10 = QueryParser.parse("ext:pdf -path:node_modules")
        expectEqual(q10.extensions, ["pdf"], "扩展名")
        expectEqual(q10.pathScope, nil, "负向 path 不写入正向 pathScope")
        expectEqual(q10.excludedPaths, ["node_modules"], "负向路径排除")

        let q11 = QueryParser.parse("README path:Projects")
        expectEqual(q11.tokens, ["readme"], "词元折叠")
        expectEqual(q11.pathScope, "Projects", "相对路径作用域")
    }
}

func queryEngineTests() {
    func makeEngine() throws -> (QueryEngine, TempDir) {
        let dir = try TempDir()
        let store = try IndexStore(path: dir.url.appendingPathComponent("i.sqlite").path)
        try store.migrate()
        let rootID = try store.upsertRoot(path: dir.url.path, volumeSeq: 0, priority: 0)
        let a = try store.beginDirectory(
            parentID: rootID, name: "a", fileID: 11, volumeSeq: 0, path: dir.url.path + "/a", generation: 1
        )
        try store.addEntries([
            ScannedEntry(name: "c.txt", kind: .file, fileID: 0, size: 1, mtimeNS: 1, ctimeNS: 1, flags: 0)
        ], parentID: a, generation: 1)
        try store.addEntries([
            ScannedEntry(name: "report", kind: .file, fileID: 0, size: 10, mtimeNS: 1_700_000_000_000_000_000, ctimeNS: 1, flags: 0),
            ScannedEntry(name: "report2.pdf", kind: .file, fileID: 0, size: 2048, mtimeNS: 1_700_000_000_000_000_000, ctimeNS: 1, flags: 0),
            ScannedEntry(name: "myreport.docx", kind: .file, fileID: 0, size: 4096, mtimeNS: 1_700_000_000_000_000_000, ctimeNS: 1, flags: 0),
            ScannedEntry(name: "报告2026.pdf", kind: .file, fileID: 0, size: 100, mtimeNS: 1_700_000_000_000_000_000, ctimeNS: 1, flags: 0),
        ], parentID: rootID, generation: 1)

        let engine = QueryEngine(store: store, roots: [rootID: dir.url.path])
        try engine.reload()
        return (engine, dir)
    }

    test("engine: 排序 相等 > 前缀 > 子串") {
        let (engine, dir) = try! makeEngine()
        defer { _ = dir }
        let hits = try! engine.search("report", limit: 10)
        expectEqual(hits.map(\.name), ["report", "report2.pdf", "myreport.docx"], "排序")
        expectEqual(hits.first?.score, 3, "完全相等最高分")
    }

    test("engine: 子串命中与路径") {
        let (engine, dir) = try! makeEngine()
        let hits = try! engine.search("c.txt", limit: 10)
        expectEqual(hits.count, 1, "唯一命中")
        expectEqual(hits.first?.path, dir.url.path + "/a/c.txt", "绝对路径")
    }

    test("engine: 中文/扩展名/大小过滤") {
        let (engine, dir) = try! makeEngine()
        defer { _ = dir }
        expectEqual(try! engine.search("报告", limit: 10).count, 1, "中文子串")
        expectEqual(try! engine.search("ext:pdf", limit: 10).count, 2, "pdf 两个")
        expectEqual(try! engine.search("size:>2kb", limit: 10).count, 2, ">2KB 两个")
        expectEqual(try! engine.search("size:>2kb ext:docx", limit: 10).count, 1, "组合")
        expectEqual(try! engine.search("-report", limit: 10).count, 0, "排除后为空")
    }

    test("engine: 高命中 top-K 有界") {
        let (engine, dir) = try! makeEngine()
        defer { _ = dir }
        let hits = try! engine.search("e", limit: 2)
        expectEqual(hits.count, 2, "limit 生效")
    }

    test("engine: path 与 -path 过滤且不被 top-K 截断") {
        let dir = try! TempDir()
        let store = try! IndexStore(path: dir.url.appendingPathComponent("p.sqlite").path)
        try! store.migrate()
        let rootID = try! store.upsertRoot(path: dir.url.path, volumeSeq: 0, priority: 0)
        let nm = try! store.beginDirectory(parentID: rootID, name: "node_modules", fileID: 101, volumeSeq: 0, path: dir.url.path + "/node_modules", generation: 1)
        let proj = try! store.beginDirectory(parentID: rootID, name: "Projects", fileID: 102, volumeSeq: 0, path: dir.url.path + "/Projects", generation: 1)
        let other = try! store.beginDirectory(parentID: rootID, name: "Other", fileID: 103, volumeSeq: 0, path: dir.url.path + "/Other", generation: 1)
        try! store.addEntries([
            ScannedEntry(name: "doc.pdf", kind: .file, fileID: 0, size: 10, mtimeNS: 9_000_000_000, ctimeNS: 1, flags: 0),
            ScannedEntry(name: "README.md", kind: .file, fileID: 0, size: 10, mtimeNS: 9_000_000_000, ctimeNS: 1, flags: 0),
        ], parentID: nm, generation: 1)
        try! store.addEntries([
            ScannedEntry(name: "README.md", kind: .file, fileID: 0, size: 10, mtimeNS: 8_000_000_000, ctimeNS: 1, flags: 0),
        ], parentID: other, generation: 1)
        try! store.addEntries([
            ScannedEntry(name: "guide.pdf", kind: .file, fileID: 0, size: 10, mtimeNS: 1_000_000_000, ctimeNS: 1, flags: 0),
            ScannedEntry(name: "README.md", kind: .file, fileID: 0, size: 10, mtimeNS: 1_000_000_000, ctimeNS: 1, flags: 0),
        ], parentID: proj, generation: 1)
        let engine = QueryEngine(store: store, roots: [rootID: dir.url.path])
        try! engine.reload()

        let pdfHits = try! engine.search("ext:pdf -path:node_modules", limit: 10)
        expectEqual(pdfHits.map(\.name), ["guide.pdf"], "-path 排除 node_modules")

        // limit=1 仍应命中 Projects 里的 README（即使另外两个目录 mtime 更新）
        let readmeHits = try! engine.search("README path:Projects", limit: 1)
        expectEqual(readmeHits.count, 1, "path:Projects 命中")
        expectTrue(readmeHits.first?.path.hasSuffix("/Projects/README.md") ?? false, "命中正确路径")
    }
}
