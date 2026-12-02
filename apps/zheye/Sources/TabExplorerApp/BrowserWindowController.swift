import AppKit
import ExplorerCore
import Quartz

@MainActor
final class BrowserWindow: NSWindow {
    weak var browserController: BrowserWindowController?

    nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        true
    }

    nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = browserController
            panel.delegate = browserController
        }
    }

    nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = nil
            panel.delegate = nil
        }
    }
}

@MainActor
final class BrowserWindowController: NSWindowController,
    NSWindowDelegate,
    ChromeTabBarDelegate,
    NavigationToolbarDelegate,
    BookmarkBarDelegate,
    FilePaneDelegate,
    NSMenuItemValidation
{
    private(set) var tabModel: TabStripModel

    let tabBarView = ChromeTabBarView()
    private let toolbarView = NavigationToolbarView()
    private let bookmarkBarView = BookmarkBarView()
    private var bookmarkBarHeightConstraint: NSLayoutConstraint!

    private let splitView = NSSplitView()
    private var leftPaneVC: FilePaneViewController!
    private var rightPaneVC: FilePaneViewController?

    private let statusBarView = NSView()
    private let statusLeftLabel = NSTextField(labelWithString: "")
    private let statusRightLabel = NSTextField(labelWithString: "")

    init(initialTabs: [TabItem], selectedIndex: Int = 0, windowFrame: NSRect? = nil) {
        self.tabModel = TabStripModel(initialTabs: initialTabs, selectedIndex: selectedIndex)

        let defaultRect = windowFrame ?? NSRect(x: 160, y: 120, width: 1120, height: 740)
        let win = BrowserWindow(
            contentRect: defaultRect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = false
        win.minSize = NSSize(width: 680, height: 420)
        win.tabbingMode = .disallowed // 使用我们自己的 Chrome 顶部标签栏，绝不套原生 macOS 标签栏

        super.init(window: win)
        win.browserController = self
        win.delegate = self

        setupUI()
        setupNotifications()
        syncAllUI(focusActivePane: true)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - UI Assembly

    private func setupUI() {
        guard let contentView = window?.contentView else { return }

        tabBarView.delegate = self
        tabBarView.ownerWindowController = self
        tabBarView.translatesAutoresizingMaskIntoConstraints = false

        toolbarView.delegate = self
        toolbarView.translatesAutoresizingMaskIntoConstraints = false

        bookmarkBarView.delegate = self
        bookmarkBarView.translatesAutoresizingMaskIntoConstraints = false

        splitView.isVertical = true
        splitView.dividerStyle = .thin
        splitView.translatesAutoresizingMaskIntoConstraints = false

        statusBarView.wantsLayer = true
        statusBarView.translatesAutoresizingMaskIntoConstraints = false

        statusLeftLabel.font = NSFont.systemFont(ofSize: 11.5)
        statusLeftLabel.textColor = .secondaryLabelColor
        statusLeftLabel.translatesAutoresizingMaskIntoConstraints = false

        statusRightLabel.font = NSFont.systemFont(ofSize: 11.5)
        statusRightLabel.textColor = .secondaryLabelColor
        statusRightLabel.alignment = .right
        statusRightLabel.translatesAutoresizingMaskIntoConstraints = false

        statusBarView.addSubview(statusLeftLabel)
        statusBarView.addSubview(statusRightLabel)

        contentView.addSubview(tabBarView)
        contentView.addSubview(toolbarView)
        contentView.addSubview(bookmarkBarView)
        contentView.addSubview(splitView)
        contentView.addSubview(statusBarView)

        let showBookmarks = AppState.shared.showBookmarkBar
        bookmarkBarView.isHidden = !showBookmarks
        bookmarkBarHeightConstraint = bookmarkBarView.heightAnchor.constraint(equalToConstant: showBookmarks ? 30 : 0)

        NSLayoutConstraint.activate([
            tabBarView.topAnchor.constraint(equalTo: contentView.topAnchor),
            tabBarView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            tabBarView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            tabBarView.heightAnchor.constraint(equalToConstant: 40),

            toolbarView.topAnchor.constraint(equalTo: tabBarView.bottomAnchor),
            toolbarView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            toolbarView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            toolbarView.heightAnchor.constraint(equalToConstant: 40),

            bookmarkBarView.topAnchor.constraint(equalTo: toolbarView.bottomAnchor),
            bookmarkBarView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            bookmarkBarView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            bookmarkBarHeightConstraint,

            splitView.topAnchor.constraint(equalTo: bookmarkBarView.bottomAnchor),
            splitView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            splitView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            splitView.bottomAnchor.constraint(equalTo: statusBarView.topAnchor),

            statusBarView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            statusBarView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            statusBarView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            statusBarView.heightAnchor.constraint(equalToConstant: 24),

            statusLeftLabel.leadingAnchor.constraint(equalTo: statusBarView.leadingAnchor, constant: 12),
            statusLeftLabel.centerYAnchor.constraint(equalTo: statusBarView.centerYAnchor),

            statusRightLabel.trailingAnchor.constraint(equalTo: statusBarView.trailingAnchor, constant: -12),
            statusRightLabel.centerYAnchor.constraint(equalTo: statusBarView.centerYAnchor),
            statusRightLabel.leadingAnchor.constraint(greaterThanOrEqualTo: statusLeftLabel.trailingAnchor, constant: 12),
        ])

        leftPaneVC = FilePaneViewController(side: .left, state: tabModel.activeTab.leftPane)
        leftPaneVC.delegate = self
        splitView.addArrangedSubview(leftPaneVC.view)
    }

    private func setupNotifications() {
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(onBookmarksChanged), name: .tabExplorerBookmarksDidChange, object: nil)
        nc.addObserver(self, selector: #selector(onBookmarkBarVisibilityChanged), name: .tabExplorerBookmarkBarVisibilityDidChange, object: nil)
        nc.addObserver(self, selector: #selector(onClipboardChanged), name: .tabExplorerClipboardDidChange, object: nil)
    }

    @objc private func onBookmarksChanged() {
        bookmarkBarView.reloadBookmarks()
        syncToolbarAndStatus()
    }

    @objc private func onBookmarkBarVisibilityChanged() {
        let visible = AppState.shared.showBookmarkBar
        bookmarkBarView.isHidden = !visible
        bookmarkBarHeightConstraint.constant = visible ? 30 : 0
    }

    @objc private func onClipboardChanged() {
        syncToolbarAndStatus()
    }

    private var activePaneVC: FilePaneViewController {
        if tabModel.activeTab.activePaneSide == .right, let right = rightPaneVC {
            return right
        }
        return leftPaneVC
    }

    // MARK: - Sync UI

    func syncAllUI(focusActivePane: Bool, selecting: [URL]? = nil) {
        let activeTab = tabModel.activeTab
        window?.title = activeTab.title

        // 1. 顶部 Chrome 标签栏
        let displayItems = tabModel.tabs.map { tab in
            ChromeTabDisplayItem(
                id: tab.id,
                title: tab.title,
                folderURL: tab.activePane.currentURL,
                isSplit: tab.isSplit
            )
        }
        tabBarView.update(items: displayItems, selectedIndex: tabModel.selectedIndex)

        // 2. 同步单/双栏视图
        let leftSelecting = (activeTab.activePaneSide == .left) ? selecting : nil
        let rightSelecting = (activeTab.activePaneSide == .right) ? selecting : nil

        leftPaneVC.applyState(activeTab.leftPane, selectURLs: leftSelecting, forceReload: leftSelecting != nil)
        if let rightState = activeTab.rightPane {
            if rightPaneVC == nil {
                let rvc = FilePaneViewController(side: .right, state: rightState)
                rvc.delegate = self
                rightPaneVC = rvc
                splitView.addArrangedSubview(rvc.view)
                if let rightSelecting, !rightSelecting.isEmpty {
                    rvc.select(urls: Set(rightSelecting))
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.splitView.arrangedSubviews.count == 2 else { return }
                    self.splitView.setPosition(self.splitView.bounds.width / 2, ofDividerAt: 0)
                }
            } else {
                rightPaneVC?.applyState(rightState, selectURLs: rightSelecting, forceReload: rightSelecting != nil)
            }
            leftPaneVC.setSplitAppearance(isSplit: true, isActive: activeTab.activePaneSide == .left)
            rightPaneVC?.setSplitAppearance(isSplit: true, isActive: activeTab.activePaneSide == .right)
        } else {
            if let existingRight = rightPaneVC {
                splitView.removeArrangedSubview(existingRight.view)
                existingRight.view.removeFromSuperview()
                rightPaneVC = nil
            }
            leftPaneVC.setSplitAppearance(isSplit: false, isActive: true)
        }

        // 3. 工具栏与状态栏
        syncToolbarAndStatus()
        if focusActivePane {
            activePaneVC.focusTable()
        }
        updateQuickLookIfVisible()
    }

    private func syncToolbarAndStatus() {
        let tab = tabModel.activeTab
        let pane = tab.activePane
        toolbarView.update(
            url: pane.currentURL,
            canGoBack: pane.history.canGoBack,
            canGoForward: pane.history.canGoForward,
            canGoUp: pane.history.canGoUp,
            isBookmarked: AppState.shared.bookmarks.contains(url: pane.currentURL),
            isSplit: tab.isSplit,
            showHidden: pane.showHidden,
            searchQuery: pane.filterQuery
        )

        let entries = activePaneVC.displayedEntries
        let folderCount = entries.filter(\.isNavigableFolder).count
        let selected = activePaneVC.selectedEntries

        var leftText = activePaneVC.isSpotlightMode
            ? "全盘搜索结果：\(entries.count) 项"
            : "共 \(entries.count) 项（\(folderCount) 个文件夹）"
        if !selected.isEmpty {
            let selectedBytes = selected.compactMap(\.size).reduce(0, +)
            let sizeHint = selectedBytes > 0 ? "，\(FileOperations.formatByteCount(selectedBytes))" : ""
            leftText += "  ·  已选 \(selected.count) 项\(sizeHint)"
        }
        statusLeftLabel.stringValue = leftText

        var rightParts: [String] = []
        if let clip = AppState.shared.clipboardStatusSummary {
            rightParts.append(clip)
        }
        if let freeSpace = availableDiskSpace(for: pane.currentURL) {
            rightParts.append("可用 \(FileOperations.formatByteCount(freeSpace))")
        }
        statusRightLabel.stringValue = rightParts.joined(separator: "  ·  ")
    }

    private func availableDiskSpace(for url: URL) -> Int64? {
        let vals = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return vals?.volumeAvailableCapacityForImportantUsage
    }

    func reloadIfShowing(directories: Set<URL>) {
        if directories.contains(leftPaneVC.state.currentURL) {
            leftPaneVC.reloadDirectory(preserveSelection: true)
        }
        if let rvc = rightPaneVC, directories.contains(rvc.state.currentURL) {
            rvc.reloadDirectory(preserveSelection: true)
        }
    }

    // MARK: - Public Tab & Window Entrypoints

    func openFolderInNewTab(_ url: URL) {
        tabModel.openTab(url: url, select: true)
        syncAllUI(focusActivePane: true)
        WindowManager.shared.saveSession()
    }

    /// 外部跳转（寻光 / URL Scheme / 打开方式）：优先复用同目录标签页并高亮目标项
    func openExternalRequest(_ request: ExternalOpenRequest) {
        let reusedExistingTab: Bool
        if let existing = tabModel.findTabShowing(directory: request.directoryURL) {
            reusedExistingTab = true
            tabModel.selectTab(at: existing.tabIndex)
            tabModel.activeTab.activePaneSide = existing.paneSide
            tabModel.activeTab.activePane.filterQuery = ""
            if request.requiresShowHidden {
                tabModel.activeTab.activePane.showHidden = true
            }
        } else {
            reusedExistingTab = false
            tabModel.openTab(url: request.directoryURL, select: true)
            if request.requiresShowHidden {
                tabModel.activeTab.leftPane.showHidden = true
            }
        }

        let selecting = request.selectURL.map { [$0] }
        syncAllUI(focusActivePane: true, selecting: selecting)
        if reusedExistingTab && selecting == nil {
            activePaneVC.reloadDirectory(preserveSelection: false)
            activePaneVC.focusTable()
            syncToolbarAndStatus()
        }
        WindowManager.shared.saveSession()
    }

    func insertExternalTab(_ tab: TabItem, at index: Int) {
        tabModel.insertTab(tab, at: index, select: true)
        syncAllUI(focusActivePane: true)
        window?.makeKeyAndOrderFront(nil)
        WindowManager.shared.saveSession()
    }

    func detachTabForTransfer(at index: Int) -> TabItem? {
        guard let result = tabModel.detachTab(at: index) else { return nil }
        if result.windowShouldClose {
            close()
        } else {
            syncAllUI(focusActivePane: true)
        }
        WindowManager.shared.saveSession()
        return result.tab
    }

    // MARK: - ChromeTabBarDelegate

    func tabBarDidClickNewTab(_ tabBar: ChromeTabBarView) {
        tabModel.newTabCloningActive()
        syncAllUI(focusActivePane: true)
        WindowManager.shared.saveSession()
    }

    func tabBar(_ tabBar: ChromeTabBarView, didSelectTabAt index: Int) {
        guard index != tabModel.selectedIndex else { return }
        tabModel.selectTab(at: index)
        syncAllUI(focusActivePane: true)
        WindowManager.shared.saveSession()
    }

    func tabBar(_ tabBar: ChromeTabBarView, didCloseTabAt index: Int) {
        let outcome = tabModel.closeTab(at: index)
        switch outcome {
        case .remaining:
            syncAllUI(focusActivePane: true)
            WindowManager.shared.saveSession()
        case .windowShouldClose:
            close()
        }
    }

    func tabBar(_ tabBar: ChromeTabBarView, didDuplicateTabAt index: Int) {
        guard tabModel.tabs.indices.contains(index) else { return }
        let url = tabModel.tabs[index].activePane.currentURL
        tabModel.openTab(url: url, select: true)
        syncAllUI(focusActivePane: true)
        WindowManager.shared.saveSession()
    }

    func tabBar(_ tabBar: ChromeTabBarView, didCloseOtherTabsExcept index: Int) {
        _ = tabModel.closeOtherTabs(except: index)
        syncAllUI(focusActivePane: true)
        WindowManager.shared.saveSession()
    }

    func tabBar(_ tabBar: ChromeTabBarView, didCloseTabsToRightOf index: Int) {
        _ = tabModel.closeTabsToRight(of: index)
        syncAllUI(focusActivePane: true)
        WindowManager.shared.saveSession()
    }

    func tabBarDidRequestReopenClosedTab(_ tabBar: ChromeTabBarView) {
        reopenClosedTab(nil)
    }

    func tabBar(_ tabBar: ChromeTabBarView, didMoveTabFrom source: Int, to destination: Int) {
        tabModel.moveTab(from: source, to: destination)
        syncAllUI(focusActivePane: false)
        WindowManager.shared.saveSession()
    }

    func tabBar(_ tabBar: ChromeTabBarView, didDetachTabAt index: Int, screenPoint: NSPoint) {
        guard tabModel.tabs.count > 1,
              let detached = tabModel.detachTab(at: index) else { return }
        syncAllUI(focusActivePane: false)
        let currentSize = window?.frame.size ?? NSSize(width: 1080, height: 720)
        let newOrigin = NSPoint(x: screenPoint.x - 160, y: screenPoint.y - currentSize.height + 24)
        let frame = NSRect(origin: newOrigin, size: currentSize)
        WindowManager.shared.openNewWindow(with: [detached.tab], frame: frame)
    }

    func tabBar(_ tabBar: ChromeTabBarView, didMergeTabFrom sourceWindow: BrowserWindowController, sourceIndex: Int, into targetIndex: Int) {
        guard let movedTab = sourceWindow.detachTabForTransfer(at: sourceIndex) else { return }
        insertExternalTab(movedTab, at: targetIndex)
    }

    func tabBar(_ tabBar: ChromeTabBarView, didDropFileURLs urls: [URL], onTabAt index: Int?, optionHeld: Bool) {
        if let idx = index, tabModel.tabs.indices.contains(idx) {
            let targetDir = tabModel.tabs[idx].activePane.currentURL
            let mode: ClipboardMode = (optionHeld || !FileOperations.isSameVolume(urls[0], targetDir)) ? .copy : .cut
            let affectedParents = Set(urls.map { $0.deletingLastPathComponent().standardizedFileURL })
            do {
                _ = try FileOperations.paste(urls: urls, mode: mode, into: targetDir)
                WindowManager.shared.notifyDirectoriesChanged(Array(affectedParents) + [targetDir])
            } catch {
                presentErrorAlert(error)
            }
        } else {
            // 拖文件夹到标签栏空白处或「+」-> 直接开成新标签页
            for url in urls {
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                    tabModel.openTab(url: url, select: true)
                }
            }
            syncAllUI(focusActivePane: true)
            WindowManager.shared.saveSession()
        }
    }

    func tabBarCanReopenClosedTab(_ tabBar: ChromeTabBarView) -> Bool {
        tabModel.canReopenClosedTab
    }

    // MARK: - NavigationToolbarDelegate

    func toolbarDidClickBack() { activePaneVC.goBack() }
    func toolbarDidClickForward() { activePaneVC.goForward() }
    func toolbarDidClickUp() { activePaneVC.goUp() }
    func toolbarDidClickRefresh() { activePaneVC.reloadDirectory(preserveSelection: true) }
    func toolbarDidNavigate(to url: URL) { activePaneVC.navigate(to: url) }

    func toolbarDidToggleBookmark() {
        _ = AppState.shared.bookmarks.toggle(url: tabModel.activeTab.activePane.currentURL)
        AppState.shared.notifyBookmarksChanged()
    }

    func toolbarDidChangeSearch(query: String, scope: SearchScopeMode) {
        activePaneVC.applySearch(query: query, scope: scope)
        tabModel.activeTab.activePane.filterQuery = query
    }

    func toolbarDidSubmitSearch(query: String, scope: SearchScopeMode) {
        activePaneVC.focusTable()
    }

    func toolbarDidToggleSplitPane() {
        toggleSplitPane(nil)
    }

    func toolbarDidToggleHiddenFiles() {
        activePaneVC.toggleHiddenFiles()
    }

    func toolbarDidFinishEditingAddress() {
        activePaneVC.focusTable()
    }

    // MARK: - BookmarkBarDelegate

    func bookmarkBar(_ bar: BookmarkBarView, didSelectURL url: URL, openInNewTab: Bool) {
        if openInNewTab {
            openFolderInNewTab(url)
        } else {
            activePaneVC.navigate(to: url)
            activePaneVC.focusTable()
        }
    }

    func bookmarkBar(_ bar: BookmarkBarView, didOpenInOtherPane url: URL) {
        openInOtherPane(url)
    }

    func bookmarkBar(_ bar: BookmarkBarView, didDropFolderURLs urls: [URL]) {
        for url in urls {
            AppState.shared.bookmarks.add(url: url)
        }
        AppState.shared.notifyBookmarksChanged()
    }

    // MARK: - FilePaneDelegate

    func filePaneDidBecomeActive(_ pane: FilePaneViewController) {
        guard tabModel.activeTab.activePaneSide != pane.side else { return }
        tabModel.activeTab.activePaneSide = pane.side
        leftPaneVC.setSplitAppearance(isSplit: tabModel.activeTab.isSplit, isActive: pane.side == .left)
        rightPaneVC?.setSplitAppearance(isSplit: tabModel.activeTab.isSplit, isActive: pane.side == .right)
        syncToolbarAndStatus()
        updateQuickLookIfVisible()
    }

    func filePane(_ pane: FilePaneViewController, didChangeState state: PaneState) {
        if pane.side == .left {
            tabModel.activeTab.leftPane = state
        } else {
            tabModel.activeTab.rightPane = state
        }
        window?.title = tabModel.activeTab.title
        let displayItems = tabModel.tabs.map { tab in
            ChromeTabDisplayItem(id: tab.id, title: tab.title, folderURL: tab.activePane.currentURL, isSplit: tab.isSplit)
        }
        tabBarView.update(items: displayItems, selectedIndex: tabModel.selectedIndex)
        syncToolbarAndStatus()
        WindowManager.shared.saveSession()
    }

    func filePane(_ pane: FilePaneViewController, didRequestOpenInNewTab url: URL) {
        openFolderInNewTab(url)
    }

    func filePane(_ pane: FilePaneViewController, didRequestOpenInOtherPane url: URL) {
        openInOtherPane(url)
    }

    private func openInOtherPane(_ url: URL) {
        if !tabModel.activeTab.isSplit {
            tabModel.activeTab.ensureSplit(rightURL: url)
            tabModel.activeTab.activePaneSide = .right
        } else {
            let other = tabModel.activeTab.activePaneSide.opposite
            if other == .left {
                tabModel.activeTab.leftPane.history.navigate(to: url)
            } else {
                tabModel.activeTab.rightPane?.history.navigate(to: url)
            }
            tabModel.activeTab.activePaneSide = other
        }
        syncAllUI(focusActivePane: true)
        WindowManager.shared.saveSession()
    }

    func filePaneDidRequestSwitchPane(_ pane: FilePaneViewController) {
        guard tabModel.activeTab.isSplit else { return }
        tabModel.activeTab.activePaneSide = pane.side.opposite
        leftPaneVC.setSplitAppearance(isSplit: true, isActive: tabModel.activeTab.activePaneSide == .left)
        rightPaneVC?.setSplitAppearance(isSplit: true, isActive: tabModel.activeTab.activePaneSide == .right)
        activePaneVC.focusTable()
        syncToolbarAndStatus()
        updateQuickLookIfVisible()
    }

    func filePaneDidRequestToggleQuickLook(_ pane: FilePaneViewController) {
        toggleQuickLook(nil)
    }

    func filePaneDidRequestSystemQuickLook(_ pane: FilePaneViewController) {
        openSystemQuickLook()
    }

    func filePaneDidChangeSelection(_ pane: FilePaneViewController) {
        if pane === activePaneVC {
            syncToolbarAndStatus()
            updateQuickLookIfVisible()
        }
    }

    func filePaneDidRequestCloseSplit(_ pane: FilePaneViewController) {
        if tabModel.activeTab.isSplit {
            toggleSplitPane(nil)
        }
    }

    func filePane(_ pane: FilePaneViewController, didRequestReportError error: Error) {
        presentErrorAlert(error)
    }

    func filePaneDidFinishFileOperation(_ pane: FilePaneViewController, affectedDirectories: [URL]) {
        WindowManager.shared.notifyDirectoriesChanged(affectedDirectories)
    }

    private func presentErrorAlert(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "操作未完成"
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }

    // MARK: - QuickLook (QLPreviewPanel)

    @objc func toggleQuickLook(_ sender: Any?) {
        guard let panel = QLPreviewPanel.shared() else { return }
        if QLPreviewPanel.sharedPreviewPanelExists() && panel.isVisible {
            panel.orderOut(nil)
            return
        }
        guard let first = activePaneVC.selectedEntries.first else {
            NSSound.beep()
            return
        }
        // 图片文件按空格直接秒开「掠影」，方便左右键看完整个文件夹、Esc 秒关；
        // 若未安装掠影或异步启动失败，均自动回退到系统原生 QuickLook
        if first.isSupportedImage {
            AppState.shared.openImageInLueYing(first.url) { [weak self] in
                self?.openSystemQuickLook()
            }
            return
        }
        openSystemQuickLook()
    }

    private func openSystemQuickLook() {
        guard let panel = QLPreviewPanel.shared() else { return }
        guard !activePaneVC.selectedEntries.isEmpty else {
            NSSound.beep()
            return
        }
        panel.makeKeyAndOrderFront(nil)
        panel.reloadData()
    }

    private func updateQuickLookIfVisible() {
        if QLPreviewPanel.sharedPreviewPanelExists(),
           let panel = QLPreviewPanel.shared(),
           panel.isVisible {
            panel.reloadData()
        }
    }

    // MARK: - Menu & Keyboard Actions

    @objc func newTab(_ sender: Any?) {
        tabModel.newTabCloningActive()
        syncAllUI(focusActivePane: true)
        WindowManager.shared.saveSession()
    }

    @objc func closeCurrentTab(_ sender: Any?) {
        tabBar(tabBarView, didCloseTabAt: tabModel.selectedIndex)
    }

    @objc func reopenClosedTab(_ sender: Any?) {
        guard tabModel.reopenClosedTab() != nil else {
            NSSound.beep()
            return
        }
        syncAllUI(focusActivePane: true)
        WindowManager.shared.saveSession()
    }

    @objc func selectNextTab(_ sender: Any?) {
        tabModel.selectNextTab()
        syncAllUI(focusActivePane: true)
    }

    @objc func selectPreviousTab(_ sender: Any?) {
        tabModel.selectPreviousTab()
        syncAllUI(focusActivePane: true)
    }

    @objc func selectTabByNumber(_ sender: NSMenuItem) {
        tabModel.selectTabNumber(sender.tag)
        syncAllUI(focusActivePane: true)
    }

    @objc func focusAddressBar(_ sender: Any?) {
        toolbarView.focusAddressBar()
    }

    @objc func focusSearchCurrent(_ sender: Any?) {
        toolbarView.focusSearchBar(scope: .currentFolder)
    }

    @objc func focusSearchGlobal(_ sender: Any?) {
        toolbarView.focusSearchBar(scope: .globalSpotlight)
    }

    @objc func toggleSplitPane(_ sender: Any?) {
        tabModel.activeTab.toggleSplit()
        syncAllUI(focusActivePane: true)
        WindowManager.shared.saveSession()
    }

    @objc func toggleBookmarkBar(_ sender: Any?) {
        AppState.shared.showBookmarkBar.toggle()
        WindowManager.shared.saveSession()
    }

    @objc func toggleHiddenFiles(_ sender: Any?) {
        activePaneVC.toggleHiddenFiles()
    }

    @objc func navigateBack(_ sender: Any?) { activePaneVC.goBack() }
    @objc func navigateForward(_ sender: Any?) { activePaneVC.goForward() }
    @objc func navigateUp(_ sender: Any?) { activePaneVC.goUp() }
    @objc func refreshDirectory(_ sender: Any?) { activePaneVC.reloadDirectory(preserveSelection: true) }

    @objc func createNewFolderAction(_ sender: Any?) { activePaneVC.createNewFolder() }
    @objc func createNewTemplateFileAction(_ sender: NSMenuItem) {
        let all = FileTemplate.allCases
        guard all.indices.contains(sender.tag) else { return }
        activePaneVC.createNewFile(template: all[sender.tag])
    }
    @objc func createNewDynamicTemplateFileAction(_ sender: NSMenuItem) {
        guard let dynamic = sender.representedObject as? DynamicFileTemplate else { return }
        activePaneVC.createNewFile(dynamicTemplate: dynamic)
    }
    @objc func createNewMarkdownAction(_ sender: Any?) { activePaneVC.createNewFile(template: .markdown) }
    @objc func createNewTextAction(_ sender: Any?) { activePaneVC.createNewFile(template: .plainText) }

    @objc func cutFiles(_ sender: Any?) {
        if window?.firstResponder is NSTextView {
            NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: sender)
            return
        }
        activePaneVC.cutSelectedItems()
    }

    @objc func copyFiles(_ sender: Any?) {
        if window?.firstResponder is NSTextView {
            NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: sender)
            return
        }
        activePaneVC.copySelectedItems()
    }

    @objc func pasteFiles(_ sender: Any?) {
        if window?.firstResponder is NSTextView {
            NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: sender)
            return
        }
        activePaneVC.pasteIntoCurrentDirectory()
    }

    @objc func copyFullPath(_ sender: Any?) {
        activePaneVC.copySelectedPathsToPasteboard()
    }

    @objc func renameSelected(_ sender: Any?) {
        activePaneVC.beginInlineRename()
    }

    @objc func trashSelected(_ sender: Any?) {
        activePaneVC.trashSelectedItems()
    }

    @objc func openTerminalHere(_ sender: Any?) {
        AppState.shared.openInTerminal(directory: tabModel.activeTab.activePane.currentURL)
    }

    @objc func revealCurrentInFinder(_ sender: Any?) {
        let targets = activePaneVC.selectedEntries.isEmpty
            ? [tabModel.activeTab.activePane.currentURL]
            : activePaneVC.selectedEntries.map(\.url)
        NSWorkspace.shared.activateFileViewerSelecting(targets)
    }

    @objc func bookmarkCurrentFolder(_ sender: Any?) {
        toolbarDidToggleBookmark()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(reopenClosedTab(_:)):
            return tabModel.canReopenClosedTab
        case #selector(navigateBack(_:)):
            return tabModel.activeTab.activePane.history.canGoBack
        case #selector(navigateForward(_:)):
            return tabModel.activeTab.activePane.history.canGoForward
        case #selector(navigateUp(_:)):
            return tabModel.activeTab.activePane.history.canGoUp
        case #selector(toggleSplitPane(_:)):
            menuItem.state = tabModel.activeTab.isSplit ? .on : .off
            return true
        case #selector(toggleBookmarkBar(_:)):
            menuItem.state = AppState.shared.showBookmarkBar ? .on : .off
            return true
        case #selector(toggleHiddenFiles(_:)):
            menuItem.state = tabModel.activeTab.activePane.showHidden ? .on : .off
            return true
        default:
            return true
        }
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        WindowManager.shared.windowDidClose(self)
    }
}

extension BrowserWindowController: QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated {
            activePaneVC.selectedEntries.count
        }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        let url: URL? = MainActor.assumeIsolated {
            let items = activePaneVC.selectedEntries
            guard items.indices.contains(index) else { return nil }
            return items[index].url
        }
        return url as NSURL?
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        nonisolated(unsafe) let unsafeEvent = event
        return MainActor.assumeIsolated {
            guard let ev = unsafeEvent, let pnl = panel else { return false }
            if ev.type == .keyDown {
                activePaneVC.tableView.keyDown(with: ev)
                pnl.reloadData()
                return true
            }
            return false
        }
    }
}
