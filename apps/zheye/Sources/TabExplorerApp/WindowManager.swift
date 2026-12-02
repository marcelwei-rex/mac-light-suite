import AppKit
import ExplorerCore

@MainActor
final class WindowManager {
    static let shared = WindowManager()

    private(set) var controllers: [BrowserWindowController] = []

    private init() {}

    func restoreOrOpenInitialWindow() {
        if let saved = SessionStore.load(), !saved.windows.isEmpty {
            var restoredAny = false
            for winSnap in saved.windows {
                let tabs = winSnap.tabs.compactMap { $0.toTabItem() }
                guard !tabs.isEmpty else { continue }
                openNewWindow(with: tabs, selectedIndex: winSnap.selectedIndex)
                restoredAny = true
            }
            if restoredAny { return }
        }
        openNewWindow(with: [TabItem(leftURL: AppState.defaultStartupDirectory())])
    }

    @discardableResult
    func openNewWindow(with tabs: [TabItem], selectedIndex: Int = 0, frame: NSRect? = nil) -> BrowserWindowController {
        var resolvedFrame = frame
        if resolvedFrame == nil, let frontFrame = frontmostController()?.window?.frame {
            resolvedFrame = frontFrame.offsetBy(dx: 28, dy: -28)
        }
        let wc = BrowserWindowController(initialTabs: tabs, selectedIndex: selectedIndex, windowFrame: resolvedFrame)
        controllers.append(wc)
        wc.showWindow(nil)
        wc.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        saveSession()
        return wc
    }

    func openNewWindowCloningFrontmost() {
        let url = frontmostController()?.tabModel.activeTab.activePane.currentURL ?? AppState.defaultStartupDirectory()
        openNewWindow(with: [TabItem(leftURL: url)])
    }

    /// 外部打开文件夹或定位文件：优先复用前台窗口中停在目标目录的标签页，否则开新标签页并高亮目标项
    func openExternalURLs(_ urls: [URL]) {
        let requests = urls.compactMap { ExternalOpenRequest.parse(url: $0) }
        guard !requests.isEmpty else { return }

        let targetController: BrowserWindowController
        if let front = frontmostController() {
            targetController = front
        } else {
            var initialTab = TabItem(leftURL: requests[0].directoryURL)
            if requests[0].requiresShowHidden {
                initialTab.leftPane.showHidden = true
            }
            targetController = openNewWindow(with: [initialTab])
        }

        for request in requests {
            targetController.openExternalRequest(request)
        }

        if let win = targetController.window {
            if win.isMiniaturized {
                win.deminiaturize(nil)
            }
            win.makeKeyAndOrderFront(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func frontmostController() -> BrowserWindowController? {
        if let keyWin = NSApp.keyWindow,
           let match = controllers.first(where: { $0.window === keyWin }) {
            return match
        }
        if let mainWin = NSApp.mainWindow,
           let match = controllers.first(where: { $0.window === mainWin }) {
            return match
        }
        return controllers.last
    }

    func findTabBar(at screenPoint: NSPoint, excluding source: ChromeTabBarView) -> ChromeTabBarView? {
        // 按屏幕层级从前到后遍历窗口
        for win in NSApp.orderedWindows {
            guard let wc = controllers.first(where: { $0.window === win }),
                  wc.tabBarView !== source else { continue }
            let winPt = win.convertPoint(fromScreen: screenPoint)
            let barPt = wc.tabBarView.convert(winPt, from: nil)
            if wc.tabBarView.bounds.insetBy(dx: 0, dy: -12).contains(barPt) {
                return wc.tabBarView
            }
        }
        return nil
    }

    func notifyDirectoriesChanged(_ directories: [URL]) {
        let set = Set(directories.map(\.standardizedFileURL))
        for wc in controllers {
            wc.reloadIfShowing(directories: set)
        }
    }

    func windowDidClose(_ controller: BrowserWindowController) {
        controllers.removeAll { $0 === controller }
        if !controllers.isEmpty {
            saveSession()
        }
    }

    func saveSession() {
        guard !controllers.isEmpty else { return }
        let wins = controllers.map { wc in
            SavedWindowSnapshot(
                tabs: wc.tabModel.tabs.map(SavedTabSnapshot.init(from:)),
                selectedIndex: wc.tabModel.selectedIndex
            )
        }
        SessionStore.save(AppSessionSnapshot(windows: wins, showBookmarkBar: AppState.shared.showBookmarkBar))
    }
}
