import Foundation
import ExplorerCore

private var passed = 0
private var failed = 0

@MainActor
private func test(_ name: String, _ body: () throws -> Void) {
    let filter = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : nil
    if let filter, !name.localizedCaseInsensitiveContains(filter) {
        return
    }
    do {
        try body()
        passed += 1
        print("  PASS  \(name)")
    } catch {
        failed += 1
        print("  FAIL  \(name): \(error)")
    }
}

private struct AssertionFailure: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}

private func expect(_ condition: Bool, _ message: String = "assertion failed") throws {
    if !condition {
        throw AssertionFailure(message: message)
    }
}

private func expectEqual<T: Equatable>(_ a: T, _ b: T, _ message: String = "") throws {
    if a != b {
        throw AssertionFailure(message: "\(message.isEmpty ? "" : message + ": ")expected \(b), got \(a)")
    }
}

private func withTempDir(_ body: (URL) throws -> Void) throws {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("tabexplorer-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    try body(dir)
}

print("Running TabExplorerTests...")

// MARK: - FileSorter
test("FileSorter keeps folders first across ascending and descending sorts") {
    let base = URL(fileURLWithPath: "/tmp")
    let entries = [
        FileEntry(url: base.appendingPathComponent("z_file.txt"), name: "z_file.txt", isDirectory: false, size: 500),
        FileEntry(url: base.appendingPathComponent("b_dir"), name: "b_dir", isDirectory: true),
        FileEntry(url: base.appendingPathComponent("a_file.txt"), name: "a_file.txt", isDirectory: false, size: 100),
        FileEntry(url: base.appendingPathComponent("a_dir"), name: "a_dir", isDirectory: true),
        FileEntry(url: base.appendingPathComponent("App.app"), name: "App.app", isDirectory: true, isPackage: true, size: 900),
    ]

    let asc = FileSorter.sort(entries, by: .name, order: .ascending)
    try expectEqual(asc.map(\.name), ["a_dir", "b_dir", "a_file.txt", "App.app", "z_file.txt"])

    let desc = FileSorter.sort(entries, by: .name, order: .descending)
    try expectEqual(desc.map(\.name), ["b_dir", "a_dir", "z_file.txt", "App.app", "a_file.txt"])

    let bySizeDesc = FileSorter.sort(entries, by: .size, order: .descending)
    try expectEqual(bySizeDesc.prefix(2).map(\.name), ["b_dir", "a_dir"])
    try expectEqual(bySizeDesc.dropFirst(2).map(\.name), ["App.app", "z_file.txt", "a_file.txt"])
}

test("FileSorter uses natural numeric ordering") {
    let base = URL(fileURLWithPath: "/tmp")
    let entries = ["ch10.md", "ch2.md", "ch1.md"].map {
        FileEntry(url: base.appendingPathComponent($0), name: $0, isDirectory: false)
    }
    let sorted = FileSorter.sort(entries, by: .name, order: .ascending)
    try expectEqual(sorted.map(\.name), ["ch1.md", "ch2.md", "ch10.md"])
}

// MARK: - NavigationHistory
test("NavigationHistory back, forward, goUp, and branch truncation") {
    let root = URL(fileURLWithPath: "/")
    let users = URL(fileURLWithPath: "/Users")
    let tmp = URL(fileURLWithPath: "/tmp")
    let apps = URL(fileURLWithPath: "/Applications")

    var history = NavigationHistory(initialURL: users)
    try expect(!history.canGoBack)
    try expect(!history.canGoForward)
    try expect(history.canGoUp)

    try expect(history.navigate(to: tmp))
    try expect(!history.navigate(to: tmp), "duplicate navigate should be ignored")
    try expect(history.canGoBack)

    try expectEqual(history.goBack(), users)
    try expect(history.canGoForward)
    try expectEqual(history.goForward(), tmp)

    // Back then navigate to a new branch clears forward stack
    _ = history.goBack()
    _ = history.navigate(to: apps)
    try expect(!history.canGoForward)

    try expectEqual(history.goUp(), root)
    try expect(!history.canGoUp)
}

test("NavigationHistory.resolveUserPath handles quotes, tilde, and relative paths") {
    let base = URL(fileURLWithPath: "/tmp")
    let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL

    try expectEqual(NavigationHistory.resolveUserPath("~", relativeTo: base), home)
    try expectEqual(NavigationHistory.resolveUserPath("  \"/Applications\"  ", relativeTo: base), URL(fileURLWithPath: "/Applications"))
    try expectEqual(NavigationHistory.resolveUserPath("sub/folder", relativeTo: base), URL(fileURLWithPath: "/tmp/sub/folder"))
    try expectEqual(NavigationHistory.resolveUserPath("   ", relativeTo: base), nil)
}

// MARK: - TabStripModel
test("TabStripModel clones active folder, closes, and reopens with Cmd+Shift+T") {
    let a = URL(fileURLWithPath: "/tmp/a")
    let b = URL(fileURLWithPath: "/tmp/b")
    var model = TabStripModel(initialTabs: [TabItem(leftURL: a)])

    // 点最左 + 复制当前目录
    let cloned = model.newTabCloningActive()
    try expectEqual(model.tabs.count, 2)
    try expectEqual(model.selectedIndex, 1)
    try expectEqual(cloned.activePane.currentURL, a)

    // 修改第 2 个标签并开启双栏，然后关闭并用 ⌘⇧T 恢复
    model.activeTab.activePane.history.navigate(to: b)
    model.activeTab.toggleSplit()
    try expect(model.activeTab.isSplit)

    let outcome = model.closeTab(at: 1)
    try expectEqual(outcome, .remaining(selectedIndex: 0))
    try expectEqual(model.tabs.count, 1)
    try expect(model.canReopenClosedTab)

    let restored = model.reopenClosedTab()
    try expect(restored != nil)
    try expectEqual(model.tabs.count, 2)
    try expectEqual(model.selectedIndex, 1)
    try expect(model.activeTab.isSplit)
    try expectEqual(model.activeTab.leftPane.currentURL, b)
}

test("TabStripModel Cmd+1..9, reorder, detach, insert, and closing last tab") {
    let urls = (1...5).map { URL(fileURLWithPath: "/tmp/d\($0)") }
    var model = TabStripModel(initialTabs: urls.map { TabItem(leftURL: $0) })

    model.selectTabNumber(3)
    try expectEqual(model.selectedIndex, 2)
    model.selectTabNumber(9) // Chrome: ⌘9 jumps to last tab
    try expectEqual(model.selectedIndex, 4)

    model.moveTab(from: 4, to: 1)
    try expectEqual(model.selectedIndex, 1)
    try expectEqual(model.tabs[1].leftPane.currentURL, urls[4])

    // 拖出标签不记入 closedHistory
    let detached = model.detachTab(at: 1)
    try expect(detached != nil)
    try expectEqual(detached?.windowShouldClose, false)
    try expectEqual(model.tabs.count, 4)
    try expect(!model.canReopenClosedTab)

    // 拖回另一位置
    model.insertTab(detached!.tab, at: 0, select: true)
    try expectEqual(model.selectedIndex, 0)
    try expectEqual(model.tabs.count, 5)

    // 关闭到只剩 1 个再关 -> windowShouldClose
    _ = model.closeOtherTabs(except: 0)
    try expectEqual(model.tabs.count, 1)
    try expectEqual(model.closeTab(at: 0), .windowShouldClose)
}

// MARK: - BookmarkStore
test("BookmarkStore persists add, toggle, rename, reorder, and remove") {
    try withTempDir { dir in
        let file = dir.appendingPathComponent("bookmarks.json")
        let store = BookmarkStore(storageURL: file)
        let target = dir.appendingPathComponent("MyProject")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)

        try expect(!store.contains(url: target))
        try expect(store.toggle(url: target))
        try expect(store.contains(url: target))

        let added = store.items.last!
        store.rename(id: added.id, to: "核心项目")
        try expectEqual(store.items.last?.title, "核心项目")

        // 重新从磁盘读取验证持久化
        let reloaded = BookmarkStore(storageURL: file)
        try expect(reloaded.contains(url: target))
        try expectEqual(reloaded.items.last?.title, "核心项目")

        try expect(!reloaded.toggle(url: target))
        try expect(!reloaded.contains(url: target))
    }
}

// MARK: - FileOperations & DirectoryLoader
test("FileOperations creates folders/templates, avoids overwrite, copies, moves, and renames") {
    try withTempDir { dir in
        let srcDir = dir.appendingPathComponent("src")
        let dstDir = dir.appendingPathComponent("dst")
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dstDir, withIntermediateDirectories: true)

        // 新建模板文件 + 防重名递增
        let md1 = try FileOperations.createFile(in: srcDir, template: .markdown)
        let md2 = try FileOperations.createFile(in: srcDir, template: .markdown)
        try expectEqual(md1.lastPathComponent, "新建文档.md")
        try expectEqual(md2.lastPathComponent, "新建文档 2.md")

        // 重命名
        let renamed = try FileOperations.rename(url: md2, to: "notes.md")
        try expectEqual(renamed.lastPathComponent, "notes.md")

        // 复制粘贴
        let copied = try FileOperations.paste(urls: [md1], mode: .copy, into: dstDir)
        try expectEqual(copied.count, 1)
        try expect(FileManager.default.fileExists(atPath: md1.path))
        try expect(FileManager.default.fileExists(atPath: copied[0].path))

        // 剪切移动
        let moved = try FileOperations.paste(urls: [renamed], mode: .cut, into: dstDir)
        try expectEqual(moved.count, 1)
        try expect(!FileManager.default.fileExists(atPath: renamed.path))
        try expect(FileManager.default.fileExists(atPath: moved[0].path))

        // 禁止把文件夹移入自身
        var threwSelf = false
        do {
            _ = try FileOperations.paste(urls: [srcDir], mode: .cut, into: srcDir)
        } catch let err as FileOperationError {
            if case .cannotMoveIntoSelf = err { threwSelf = true }
        }
        try expect(threwSelf, "expected cannotMoveIntoSelf error")

        // 加载与即时过滤
        let loaded = try DirectoryLoader.load(directory: dstDir, showHidden: false)
        try expectEqual(loaded.count, 2)
        let filtered = DirectoryLoader.filter(loaded, query: "nt")
        try expectEqual(filtered.map(\.name), ["notes.md"])
    }
}

// MARK: - ExternalOpenRequest & Tab Reuse
test("ExternalOpenRequest parses tabexplorer:// open, reveal, hidden files, packages, and file URLs") {
    try withTempDir { dir in
        let subDir = dir.appendingPathComponent("中文 目录 #1 & +2", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)

        let docFile = subDir.appendingPathComponent("测试文档 #2 & +3.md")
        try Data("hello".utf8).write(to: docFile)

        let hiddenFile = subDir.appendingPathComponent(".secret-config")
        try Data("x=1".utf8).write(to: hiddenFile)

        // 1. open 文件夹 -> 直接进入该文件夹，不选中子项
        let openDirURL = ExternalOpenRequest.makeSchemeURL(action: "open", path: subDir.path)!
        let openDirReq = ExternalOpenRequest.parse(url: openDirURL)
        try expectEqual(openDirReq, ExternalOpenRequest(directoryURL: subDir, selectURL: nil, requiresShowHidden: false))

        // 2. reveal 文件夹 -> 打开父目录并高亮该文件夹本身
        let revealDirURL = ExternalOpenRequest.makeSchemeURL(action: "reveal", path: subDir.path)!
        let revealDirReq = ExternalOpenRequest.parse(url: revealDirURL)
        try expectEqual(revealDirReq, ExternalOpenRequest(directoryURL: dir, selectURL: subDir, requiresShowHidden: false))

        // 3. reveal 普通文件（含中文、空格、#、&、+）-> 打开所在目录并高亮文件
        let revealFileURL = ExternalOpenRequest.makeSchemeURL(action: "reveal", path: docFile.path)!
        let revealFileReq = ExternalOpenRequest.parse(url: revealFileURL)
        try expectEqual(revealFileReq, ExternalOpenRequest(directoryURL: subDir, selectURL: docFile, requiresShowHidden: false))

        // 4. reveal 隐藏文件 -> requiresShowHidden = true
        let revealHiddenURL = ExternalOpenRequest.makeSchemeURL(action: "reveal", path: hiddenFile.path)!
        let revealHiddenReq = ExternalOpenRequest.parse(url: revealHiddenURL)
        try expectEqual(revealHiddenReq, ExternalOpenRequest(directoryURL: subDir, selectURL: hiddenFile, requiresShowHidden: true))

        // 5. 原生 file:// URL 传入文件 -> 打开父目录并高亮文件
        let fileURLReq = ExternalOpenRequest.parse(url: docFile)
        try expectEqual(fileURLReq, ExternalOpenRequest(directoryURL: subDir, selectURL: docFile, requiresShowHidden: false))

        // 6. 原生 file:// URL 传入文件夹 -> 直接进入
        let folderURLReq = ExternalOpenRequest.parse(url: subDir)
        try expectEqual(folderURLReq, ExternalOpenRequest(directoryURL: subDir, selectURL: nil, requiresShowHidden: false))

        // 7. 根目录 reveal 不崩溃
        let rootURL = ExternalOpenRequest.makeSchemeURL(action: "reveal", path: "/")!
        let rootReq = ExternalOpenRequest.parse(url: rootURL)
        try expectEqual(rootReq, ExternalOpenRequest(directoryURL: URL(fileURLWithPath: "/"), selectURL: nil, requiresShowHidden: false))
    }
}

test("TabStripModel.findTabShowing prefers active tab/pane and matches split panes") {
    try withTempDir { dir in
        let dirA = dir.appendingPathComponent("a", isDirectory: true)
        let dirB = dir.appendingPathComponent("b", isDirectory: true)
        let dirC = dir.appendingPathComponent("c", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirC, withIntermediateDirectories: true)

        let tab0 = TabItem(leftURL: dirA, rightURL: dirB, activePaneSide: .left)
        let tab1 = TabItem(leftURL: dirC)
        var model = TabStripModel(initialTabs: [tab0, tab1], selectedIndex: 0)

        let matchA = model.findTabShowing(directory: dirA)
        try expectEqual(matchA?.tabIndex, 0)
        try expectEqual(matchA?.paneSide, .left)

        let matchB = model.findTabShowing(directory: dirB)
        try expectEqual(matchB?.tabIndex, 0)
        try expectEqual(matchB?.paneSide, .right)

        let matchC = model.findTabShowing(directory: dirC)
        try expectEqual(matchC?.tabIndex, 1)
        try expectEqual(matchC?.paneSide, .left)

        // 切换到 tab1 后，匹配 tab1 仍返回 (1, .left)
        model.selectTab(at: 1)
        let matchCAgain = model.findTabShowing(directory: dirC)
        try expectEqual(matchCAgain?.tabIndex, 1)
        try expectEqual(matchCAgain?.paneSide, .left)

        let missing = model.findTabShowing(directory: dir.appendingPathComponent("nonexistent"))
        try expect(missing == nil)
    }
}

test("FileEntry.isSupportedImage recognizes KuaiTu image formats and excludes folders/packages/non-images") {
    let base = URL(fileURLWithPath: "/tmp")
    let png = FileEntry(url: base.appendingPathComponent("01.PNG"), name: "01.PNG", isDirectory: false)
    let webp = FileEntry(url: base.appendingPathComponent("a.webp"), name: "a.webp", isDirectory: false)
    let raw = FileEntry(url: base.appendingPathComponent("shot.CR3"), name: "shot.CR3", isDirectory: false)
    let pdf = FileEntry(url: base.appendingPathComponent("doc.pdf"), name: "doc.pdf", isDirectory: false)
    let dirNamedPng = FileEntry(url: base.appendingPathComponent("fake.png"), name: "fake.png", isDirectory: true)
    let pkg = FileEntry(url: base.appendingPathComponent("bundle.png"), name: "bundle.png", isDirectory: true, isPackage: true)

    try expect(png.isSupportedImage)
    try expect(webp.isSupportedImage)
    try expect(raw.isSupportedImage)
    try expect(!pdf.isSupportedImage)
    try expect(!dirNamedPng.isSupportedImage)
    try expect(!pkg.isSupportedImage)
}

test("FileOperations creates valid pure OOXML Office templates, text templates, and user dynamic templates") {
    try withTempDir { dir in
        let zipMagic = Data([0x50, 0x4B, 0x03, 0x04]) // PK\x03\x04
        for tmpl in FileTemplate.allCases {
            let created = try FileOperations.createFile(in: dir, template: tmpl)
            try expect(FileManager.default.fileExists(atPath: created.path), "missing \(tmpl.defaultFileName)")
            let data = try Data(contentsOf: created)
            switch tmpl {
            case .word, .excel, .powerpoint:
                try expect(data.count > 1000, "OOXML template \(tmpl.fileExtension) too small")
                try expectEqual(data.prefix(4), zipMagic, "OOXML template \(tmpl.fileExtension) must be valid ZIP")
            case .csv:
                try expectEqual(data.prefix(3), Data([0xEF, 0xBB, 0xBF]), "CSV should include UTF-8 BOM for Excel/WPS")
            case .mermaid, .opml, .html, .markdown, .json, .yaml, .python, .shellScript:
                try expect(!data.isEmpty, "text template \(tmpl.fileExtension) should have initial content")
            case .plainText:
                break
            }
        }

        // 测试用户自定义模板目录动态加载
        let customDir = dir.appendingPathComponent("custom-templates", isDirectory: true)
        try FileManager.default.createDirectory(at: customDir, withIntermediateDirectories: true)
        let tplFile = customDir.appendingPathComponent("周报模板.md")
        try Data("# 本周总结\n".utf8).write(to: tplFile)

        let discovered = FileOperations.discoverDynamicTemplates(
            userTemplatesDir: customDir,
            nutstoreJavaDir: dir.appendingPathComponent("nonexistent-nutstore")
        )
        try expectEqual(discovered.count, 1)
        try expectEqual(discovered[0].menuTitle, "周报模板 (.md)")

        let outDir = dir.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let createdCustom = try FileOperations.createFile(in: outDir, dynamicTemplate: discovered[0])
        try expectEqual(try String(contentsOf: createdCustom, encoding: .utf8), "# 本周总结\n")
    }
}

test("ImagePreviewDispatcher falls back on missing viewer and on async launch failure") {
    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func inc() { lock.lock(); value += 1; lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return value }
    }

    let img = URL(fileURLWithPath: "/tmp/sample.png")
    let viewer = URL(fileURLWithPath: "/Applications/掠影.app")

    // 1. 未安装看图器 -> 立即回退
    let missingFallback = Counter()
    let missingLaunched = Counter()
    let r1 = ImagePreviewDispatcher.open(
        imageURL: img,
        resolveViewer: { nil },
        launch: { _, _, completion in
            missingLaunched.inc()
            completion(nil)
        },
        onFallback: { missingFallback.inc() }
    )
    try expectEqual(r1, false)
    try expectEqual(missingLaunched.count, 0)
    try expectEqual(missingFallback.count, 1)

    // 2. 已安装且启动成功 -> 不回退
    let okFallback = Counter()
    let okSem = DispatchSemaphore(value: 0)
    let r2 = ImagePreviewDispatcher.open(
        imageURL: img,
        resolveViewer: { viewer },
        launch: { _, _, completion in
            DispatchQueue.global().async {
                completion(nil)
                okSem.signal()
            }
        },
        onFallback: { okFallback.inc() }
    )
    try expectEqual(r2, true)
    try expect(okSem.wait(timeout: .now() + 2) == .success)
    try expectEqual(okFallback.count, 0)

    // 3. 能探测到但异步启动失败 -> 触发回退（覆盖 Space 回退 QuickLook 路径）
    let failFallback = Counter()
    let failSem = DispatchSemaphore(value: 0)
    let r3 = ImagePreviewDispatcher.open(
        imageURL: img,
        resolveViewer: { viewer },
        launch: { _, _, completion in
            DispatchQueue.global().async {
                completion(NSError(domain: NSCocoaErrorDomain, code: -1))
            }
        },
        onFallback: {
            failFallback.inc()
            failSem.signal()
        }
    )
    try expectEqual(r3, true)
    try expect(failSem.wait(timeout: .now() + 2) == .success)
    try expectEqual(failFallback.count, 1)
}

print("Result: \(passed) passed, \(failed) failed")
if failed > 0 {
    exit(1)
}
