import Foundation
import AppKit
import Darwin
import IndexKit
import QueryKit
import FindFastCore
import Carbon.HIToolbox

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    private var windowController: SearchWindowController?
    private var quickPanel: QuickPanelController?
    private var hotKey: GlobalHotKey?
    private var engine: Engine?
    private var statusTimer: Timer?
    private var indexingActivity: NSObjectProtocol?
    private var wasReady = false
    private var statusTick = 0

    public func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        // 阻止后台 App Nap 合并主 RunLoop 的 FSEvents 回调，保证新建/删除文件秒级入库
        indexingActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep],
            reason: "实时监听文件变更并维护本地索引"
        )

        let support = Self.supportDirectory()
        let store = (try? IndexStore(path: support.appendingPathComponent("index.sqlite").path)) ?? nil
        guard let store else {
            let alert = NSAlert()
            alert.messageText = "无法打开索引库"
            alert.informativeText = support.path
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        let engine = Engine(store: store, roots: DefaultRoots.make())
        self.engine = engine

        let controller = SearchWindowController(engine: engine)
        windowController = controller

        let quick = QuickPanelController(engine: engine)
        quickPanel = quick
        // ⌘⇧Space：Carbon 热键，不需要辅助功能授权
        hotKey = GlobalHotKey(keyCode: UInt32(kVK_Space), modifiers: UInt32(cmdKey | shiftKey)) { [weak quick] in
            quick?.toggle()
        }
        if !(hotKey?.registered ?? false) {
            FileHandle.standardError.write(Data("hotkey 注册失败（可能被别的应用占用）\n".utf8))
        }

        controller.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        engine.start()

        statusTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.statusTick += 1
                // 周期性把空闲页还给系统：watcher 的处理会留下大量空 arena
                if self.statusTick % 30 == 0 { malloc_zone_pressure_relief(nil, 0) }
                self.windowController?.refreshStatus()
                if self.quickPanel?.isVisible == true { self.quickPanel?.refresh() }
                let ready = self.engine?.status == .ready
                if ready, self.wasReady == false {
                    self.wasReady = true
                    self.quickPanel?.rerunIfNeeded()
                } else if !ready {
                    self.wasReady = false
                }
            }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            self?.promptForFullDiskAccessIfNeeded()
        }

        // 验证用：启动后直接把浮层叫出来
        if ProcessInfo.processInfo.environment["FINDFAST_SHOW_PANEL"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                self?.quickPanel?.show()
                if let query = ProcessInfo.processInfo.environment["FINDFAST_PANEL_QUERY"] {
                    self?.quickPanel?.setQuery(query)
                }
            }
        }
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard let controller = windowController else { return true }
        if !flag {
            controller.showWindow(nil)
        }
        controller.window?.makeKeyAndOrderFront(nil)
        controller.focusSearchField()
        return true
    }

    public func applicationWillTerminate(_ notification: Notification) {
        statusTimer?.invalidate()
        engine?.persistEventID()
        engine?.stop()
        if let indexingActivity {
            ProcessInfo.processInfo.endActivity(indexingActivity)
            self.indexingActivity = nil
        }
    }

    private func buildMenu() {
        let mainMenu = NSMenu()
        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "关于 寻光", action: nil, keyEquivalent: "")
        appMenu.addItem(.separator())
        let quickItem = NSMenuItem(title: "快速搜索", action: #selector(showQuickPanel), keyEquivalent: " ")
        quickItem.keyEquivalentModifierMask = [.command, .shift]
        quickItem.target = self
        appMenu.addItem(quickItem)
        let rebuildItem = NSMenuItem(title: "重建索引", action: #selector(rebuildIndex), keyEquivalent: "r")
        rebuildItem.keyEquivalentModifierMask = [.command, .shift]
        rebuildItem.target = self
        appMenu.addItem(rebuildItem)
        let fdaItem = NSMenuItem(title: "完全磁盘访问权限…", action: #selector(openFullDiskAccessSettings), keyEquivalent: "")
        fdaItem.target = self
        appMenu.addItem(fdaItem)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏 寻光", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "退出 寻光", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        NSApp.mainMenu = mainMenu
    }

    @objc private func showQuickPanel() {
        quickPanel?.show()
    }

    @objc private func rebuildIndex() {
        engine?.rebuildIndex()
    }

    @objc private func openFullDiskAccessSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
    }

    /// 只在"目录存在但读不了"时提示，避免没装 Mail 的用户被误报。
    private func promptForFullDiskAccessIfNeeded() {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let probes = ["Library/Mail", "Library/Messages", "Library/Safari"]
            .map { home.appendingPathComponent($0).path }
        var exists = false
        var denied = false
        for path in probes where fm.fileExists(atPath: path) {
            exists = true
            if (try? fm.contentsOfDirectory(atPath: path)) == nil { denied = true }
        }
        guard exists, denied else { return }
        guard !UserDefaults.standard.bool(forKey: "fdaPrompted") else { return }
        UserDefaults.standard.set(true, forKey: "fdaPrompted")

        let alert = NSAlert()
        alert.messageText = "让寻光看见更多文件"
        alert.informativeText = """
        邮件、信息、Safari 等目录受系统保护，需要「完全磁盘访问权限」才能索引。

        系统设置 → 隐私与安全性 → 完全磁盘访问权限，勾选「寻光」，然后重启应用。
        """
        alert.addButton(withTitle: "打开系统设置")
        alert.addButton(withTitle: "稍后")
        if alert.runModal() == .alertFirstButtonReturn {
            openFullDiskAccessSettings()
        }
    }

    static func supportDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("com.sheva.findfast", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
