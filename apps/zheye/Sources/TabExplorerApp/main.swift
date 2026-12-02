import AppKit
import ExplorerCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var didFinishLaunching = false
    private var pendingExternalURLs: [URL] = []
    private var newFileMenu: NSMenu?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        setupMainMenu()
        WindowManager.shared.restoreOrOpenInitialWindow()
        didFinishLaunching = true

        if !pendingExternalURLs.isEmpty {
            let urls = pendingExternalURLs
            pendingExternalURLs.removeAll()
            WindowManager.shared.openExternalURLs(urls)
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if didFinishLaunching {
            WindowManager.shared.openExternalURLs(urls)
        } else {
            pendingExternalURLs.append(contentsOf: urls)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            WindowManager.shared.restoreOrOpenInitialWindow()
        } else {
            WindowManager.shared.frontmostController()?.window?.makeKeyAndOrderFront(nil)
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        WindowManager.shared.saveSession()
    }

    // MARK: - Native Menu Bar & Keyboard Shortcuts

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        // 1. App Menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "关于 折页", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏 折页", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = NSMenuItem(title: "隐藏其他", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(hideOthers)
        appMenu.addItem(withTitle: "全部显示", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 折页", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // 2. 文件 (File)
        let fileMenuItem = NSMenuItem()
        let fileMenu = NSMenu(title: "文件")
        fileMenu.addItem(withTitle: "新建标签页（复制当前目录）", action: #selector(BrowserWindowController.newTab(_:)), keyEquivalent: "t")
        let newWin = NSMenuItem(title: "新建独立窗口", action: #selector(openNewWindowAction), keyEquivalent: "n")
        newWin.target = self
        fileMenu.addItem(newWin)
        fileMenu.addItem(.separator())

        let newFolder = NSMenuItem(title: "新建文件夹", action: #selector(BrowserWindowController.createNewFolderAction(_:)), keyEquivalent: "n")
        newFolder.keyEquivalentModifierMask = [.command, .shift]
        fileMenu.addItem(newFolder)

        let newFileSub = NSMenu(title: "新建文件")
        newFileSub.delegate = self
        self.newFileMenu = newFileSub
        populateNewFileMenu(newFileSub)
        let newFileRoot = NSMenuItem(title: "新建文件", action: nil, keyEquivalent: "")
        newFileRoot.submenu = newFileSub
        fileMenu.addItem(newFileRoot)
        fileMenu.addItem(.separator())

        fileMenu.addItem(withTitle: "重命名", action: #selector(BrowserWindowController.renameSelected(_:)), keyEquivalent: "")
        let trashItem = NSMenuItem(title: "移到废纸篓", action: #selector(BrowserWindowController.trashSelected(_:)), keyEquivalent: "\u{08}")
        trashItem.keyEquivalentModifierMask = [.command]
        fileMenu.addItem(trashItem)
        fileMenu.addItem(.separator())

        fileMenu.addItem(withTitle: "快速查看", action: #selector(BrowserWindowController.toggleQuickLook(_:)), keyEquivalent: "y")
        fileMenu.addItem(withTitle: "在终端中打开当前目录", action: #selector(BrowserWindowController.openTerminalHere(_:)), keyEquivalent: "")
        fileMenu.addItem(withTitle: "在访达中显示", action: #selector(BrowserWindowController.revealCurrentInFinder(_:)), keyEquivalent: "")
        fileMenu.addItem(.separator())

        fileMenu.addItem(withTitle: "关闭标签页", action: #selector(BrowserWindowController.closeCurrentTab(_:)), keyEquivalent: "w")
        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        // 3. 编辑 (Edit)
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "剪切", action: #selector(BrowserWindowController.cutFiles(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "复制", action: #selector(BrowserWindowController.copyFiles(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(BrowserWindowController.pasteFiles(_:)), keyEquivalent: "v")
        let copyPath = NSMenuItem(title: "复制完整路径", action: #selector(BrowserWindowController.copyFullPath(_:)), keyEquivalent: "c")
        copyPath.keyEquivalentModifierMask = [.command, .option]
        editMenu.addItem(copyPath)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "筛选当前目录", action: #selector(BrowserWindowController.focusSearchCurrent(_:)), keyEquivalent: "f")
        let globalFind = NSMenuItem(title: "全盘快搜 (Spotlight)", action: #selector(BrowserWindowController.focusSearchGlobal(_:)), keyEquivalent: "f")
        globalFind.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(globalFind)
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        // 4. 显示 (View)
        let viewMenuItem = NSMenuItem()
        let viewMenu = NSMenu(title: "显示")
        viewMenu.addItem(withTitle: "切换单栏 / 左右双栏", action: #selector(BrowserWindowController.toggleSplitPane(_:)), keyEquivalent: "\\")
        let altSplit = NSMenuItem(title: "双栏视图（备用快捷键）", action: #selector(BrowserWindowController.toggleSplitPane(_:)), keyEquivalent: "2")
        altSplit.keyEquivalentModifierMask = [.command, .option]
        viewMenu.addItem(altSplit)
        let bmToggle = NSMenuItem(title: "显示书签栏", action: #selector(BrowserWindowController.toggleBookmarkBar(_:)), keyEquivalent: "b")
        bmToggle.keyEquivalentModifierMask = [.command, .shift]
        viewMenu.addItem(bmToggle)
        let hiddenToggle = NSMenuItem(title: "显示隐藏文件", action: #selector(BrowserWindowController.toggleHiddenFiles(_:)), keyEquivalent: ".")
        hiddenToggle.keyEquivalentModifierMask = [.command, .shift]
        viewMenu.addItem(hiddenToggle)
        viewMenu.addItem(.separator())
        viewMenu.addItem(withTitle: "刷新当前目录", action: #selector(BrowserWindowController.refreshDirectory(_:)), keyEquivalent: "r")
        viewMenuItem.submenu = viewMenu
        mainMenu.addItem(viewMenuItem)

        // 5. 前往 (Go)
        let goMenuItem = NSMenuItem()
        let goMenu = NSMenu(title: "前往")
        goMenu.addItem(withTitle: "聚焦路径地址栏", action: #selector(BrowserWindowController.focusAddressBar(_:)), keyEquivalent: "l")
        goMenu.addItem(withTitle: "收藏/取消收藏当前目录", action: #selector(BrowserWindowController.bookmarkCurrentFolder(_:)), keyEquivalent: "d")
        goMenu.addItem(.separator())
        goMenu.addItem(withTitle: "后退", action: #selector(BrowserWindowController.navigateBack(_:)), keyEquivalent: "[")
        goMenu.addItem(withTitle: "前进", action: #selector(BrowserWindowController.navigateForward(_:)), keyEquivalent: "]")
        let upItem = NSMenuItem(title: "上一级目录", action: #selector(BrowserWindowController.navigateUp(_:)), keyEquivalent: String(UnicodeScalar(NSUpArrowFunctionKey)!))
        upItem.keyEquivalentModifierMask = [.command]
        goMenu.addItem(upItem)
        goMenuItem.submenu = goMenu
        mainMenu.addItem(goMenuItem)

        // 6. 标签页 (Tabs)
        let tabMenuItem = NSMenuItem()
        let tabMenu = NSMenu(title: "标签页")
        let reopen = NSMenuItem(title: "重新打开关闭的标签页", action: #selector(BrowserWindowController.reopenClosedTab(_:)), keyEquivalent: "t")
        reopen.keyEquivalentModifierMask = [.command, .shift]
        tabMenu.addItem(reopen)
        tabMenu.addItem(.separator())

        let nextTab = NSMenuItem(title: "下一个标签页", action: #selector(BrowserWindowController.selectNextTab(_:)), keyEquivalent: "\t")
        nextTab.keyEquivalentModifierMask = [.control]
        tabMenu.addItem(nextTab)

        let prevTab = NSMenuItem(title: "上一个标签页", action: #selector(BrowserWindowController.selectPreviousTab(_:)), keyEquivalent: "\t")
        prevTab.keyEquivalentModifierMask = [.control, .shift]
        tabMenu.addItem(prevTab)

        let nextTabAlt = NSMenuItem(title: "向右切换标签页", action: #selector(BrowserWindowController.selectNextTab(_:)), keyEquivalent: String(UnicodeScalar(NSRightArrowFunctionKey)!))
        nextTabAlt.keyEquivalentModifierMask = [.command, .option]
        tabMenu.addItem(nextTabAlt)

        let prevTabAlt = NSMenuItem(title: "向左切换标签页", action: #selector(BrowserWindowController.selectPreviousTab(_:)), keyEquivalent: String(UnicodeScalar(NSLeftArrowFunctionKey)!))
        prevTabAlt.keyEquivalentModifierMask = [.command, .option]
        tabMenu.addItem(prevTabAlt)

        tabMenu.addItem(.separator())
        for n in 1...9 {
            let label = (n == 9) ? "跳到最后一个标签页" : "跳到第 \(n) 个标签页"
            let item = NSMenuItem(title: label, action: #selector(BrowserWindowController.selectTabByNumber(_:)), keyEquivalent: "\(n)")
            item.keyEquivalentModifierMask = [.command]
            item.tag = n
            tabMenu.addItem(item)
        }
        tabMenuItem.submenu = tabMenu
        mainMenu.addItem(tabMenuItem)

        // 7. 窗口 (Window)
        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "缩放", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
    }

    @objc private func openNewWindowAction() {
        WindowManager.shared.openNewWindowCloningFrontmost()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === newFileMenu {
            populateNewFileMenu(menu)
        }
    }

    private func populateNewFileMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        var lastGroup: FileTemplateGroup?
        for (idx, tmpl) in FileTemplate.allCases.enumerated() {
            if let prev = lastGroup, prev != tmpl.group {
                menu.addItem(.separator())
            }
            lastGroup = tmpl.group
            let item = NSMenuItem(title: tmpl.menuTitle, action: #selector(BrowserWindowController.createNewTemplateFileAction(_:)), keyEquivalent: "")
            item.tag = idx
            item.image = AppState.shared.templateIcon(for: tmpl.fileExtension, size: 16)
            menu.addItem(item)
        }
        let dynamicTemplates = FileOperations.discoverDynamicTemplates()
        if !dynamicTemplates.isEmpty {
            menu.addItem(.separator())
            for tmpl in dynamicTemplates {
                let item = NSMenuItem(title: tmpl.menuTitle, action: #selector(BrowserWindowController.createNewDynamicTemplateFileAction(_:)), keyEquivalent: "")
                item.representedObject = tmpl
                item.image = AppState.shared.templateIcon(for: tmpl.fileExtension, size: 16)
                menu.addItem(item)
            }
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
