import Foundation
import ScannerKit

func directoryListerTests() {
    test("list: 名称/类型/大小/链接") {
        let dir = try! TempDir()
        try! "hello\n".write(
            to: dir.url.appendingPathComponent("a.txt"),
            atomically: true,
            encoding: .utf8
        )
        try! FileManager.default.createDirectory(
            at: dir.url.appendingPathComponent("sub"),
            withIntermediateDirectories: false
        )
        try! FileManager.default.createSymbolicLink(
            atPath: dir.url.appendingPathComponent("link").path,
            withDestinationPath: "a.txt"
        )

        let entries = try! DirectoryLister.list(path: dir.url.path)
        let byName = Dictionary(uniqueKeysWithValues: entries.map { ($0.name, $0) })

        expectEqual(entries.count, 3, "三个子项")
        expectEqual(byName["sub"]?.kind, EntryKind.directory, "VDIR=2")
        expectEqual(byName["a.txt"]?.kind, EntryKind.file, "VREG=1")
        expectEqual(byName["a.txt"]?.size, 6, "大小 6")
        expectEqual(byName["link"]?.kind, EntryKind.symlink, "VLNK=5")
        expectTrue((byName["a.txt"]?.mtimeNS ?? 0) > 0, "mtime 非零")
        expectTrue(Set(entries.map(\.fileID)).count == 3, "fileID 互异")
    }

    test("list: 隐藏文件带 hidden 标记") {
        let dir = try! TempDir()
        try! "x".write(to: dir.url.appendingPathComponent(".hidden"), atomically: true, encoding: .utf8)
        let entries = try! DirectoryLister.list(path: dir.url.path)
        expectEqual(entries.first(where: { $0.name == ".hidden" })?.flags, 1, "UF_HIDDEN")
    }

    test("list: 不存在的目录报 openFailed") {
        do {
            _ = try DirectoryLister.list(path: "/definitely/not/here")
            expectTrue(false, "应当抛错")
        } catch let e as ListError {
            expectTrue(e.description.contains("open"), "open 错误")
        }
    }
}
