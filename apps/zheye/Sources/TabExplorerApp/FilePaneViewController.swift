import AppKit
import ExplorerCore
import Quartz

@MainActor
protocol FilePaneDelegate: AnyObject {
    func filePaneDidBecomeActive(_ pane: FilePaneViewController)
    func filePane(_ pane: FilePaneViewController, didChangeState state: PaneState)
    func filePane(_ pane: FilePaneViewController, didRequestOpenInNewTab url: URL)
    func filePane(_ pane: FilePaneViewController, didRequestOpenInOtherPane url: URL)
    func filePaneDidRequestSwitchPane(_ pane: FilePaneViewController)
    func filePaneDidRequestToggleQuickLook(_ pane: FilePaneViewController)
    func filePaneDidRequestSystemQuickLook(_ pane: FilePaneViewController)
    func filePaneDidChangeSelection(_ pane: FilePaneViewController)
    func filePaneDidRequestCloseSplit(_ pane: FilePaneViewController)
    func filePane(_ pane: FilePaneViewController, didRequestReportError error: Error)
    func filePaneDidFinishFileOperation(_ pane: FilePaneViewController, affectedDirectories: [URL])
}

@MainActor
final class ExplorerTableView: NSTableView {
    var onReturnKey: (() -> Void)?
    var onF2Key: (() -> Void)?
    var onSpaceKey: (() -> Void)?
    var onBackspaceKey: ((Bool) -> Void)? // cmdHeld
    var onForwardDeleteKey: (() -> Void)?
    var onTabKey: (() -> Void)?
    var onMouseDownActivate: (() -> Void)?
    var onTypeAhead: ((String) -> Void)?

    private var typeAheadBuffer = ""
    private var lastTypeAheadTime: TimeInterval = 0

    override func mouseDown(with event: NSEvent) {
        onMouseDownActivate?()
        super.mouseDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        onMouseDownActivate?()
        let pt = convert(event.locationInWindow, from: nil)
        let row = self.row(at: pt)
        if row >= 0 && !selectedRowIndexes.contains(row) {
            selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        super.rightMouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        // 正在行内重命名时，不拦截键盘
        if currentEditor() != nil {
            super.keyDown(with: event)
            return
        }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let keyCode = event.keyCode

        // Return / Numpad Enter -> 打开文件夹/文件（Windows 习惯）
        if (keyCode == 36 || keyCode == 76) && (flags.isEmpty || flags == .numericPad) {
            onReturnKey?()
            return
        }

        // F2 -> 行内重命名
        if keyCode == 120 {
            onF2Key?()
            return
        }

        // Space -> QuickLook 秒预览
        if keyCode == 49 && flags.isEmpty {
            onSpaceKey?()
            return
        }

        // Backspace: 无修饰键返回上一级目录；⌘⌫ 移到废纸篓
        if keyCode == 51 {
            if flags == .command {
                onBackspaceKey?(true)
                return
            } else if flags.isEmpty {
                onBackspaceKey?(false)
                return
            }
        }

        // Forward Delete -> 移到废纸篓
        if keyCode == 117 && flags.isEmpty {
            onForwardDeleteKey?()
            return
        }

        // Tab -> 双栏下切换左右窗格焦点
        if keyCode == 48 && flags.isEmpty {
            onTabKey?()
            return
        }

        // 普通字符按键：快速首字母定位（Type-ahead）
        if flags.subtracting(.shift).isEmpty,
           let chars = event.charactersIgnoringModifiers,
           chars.count == 1,
           let scalar = chars.unicodeScalars.first,
           CharacterSet.alphanumerics.contains(scalar) || scalar.value >= 0x4E00 {
            let now = Date().timeIntervalSinceReferenceDate
            if now - lastTypeAheadTime > 0.75 {
                typeAheadBuffer = ""
            }
            lastTypeAheadTime = now
            typeAheadBuffer.append(chars)
            onTypeAhead?(typeAheadBuffer)
            return
        }

        super.keyDown(with: event)
    }
}

@MainActor
final class FilePaneViewController: NSViewController,
    NSTableViewDataSource,
    NSTableViewDelegate,
    NSTextFieldDelegate,
    NSMenuDelegate
{
    weak var delegate: FilePaneDelegate?
    let side: PaneSide

    private(set) var state: PaneState
    private(set) var rawEntries: [FileEntry] = []
    private(set) var displayedEntries: [FileEntry] = []
    private(set) var isSpotlightMode: Bool = false
    private(set) var isSpotlightGathering: Bool = false

    private var isSplitVisible: Bool = false
    private var isActivePane: Bool = true

    // Views
    private let headerBar = NSView()
    private let activeIndicatorLine = NSView()
    private let headerPathLabel = NSTextField(labelWithString: "")
    private let closeSplitButton = NSButton()
    private var headerHeightConstraint: NSLayoutConstraint!

    private let scrollView = NSScrollView()
    let tableView = ExplorerTableView()
    private let emptyOverlayLabel = NSTextField(labelWithString: "")

    private let watcher = DirectoryWatcher()
    private let spotlight = SpotlightSearchEngine()
    private var editingURL: URL?
    private var hasPendingInlineRename: Bool = false
    private var renameRequestToken: UInt64 = 0
    private var suppressRenameCommit: Bool = false
    private let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    private enum ColumnID {
        static let name = NSUserInterfaceItemIdentifier("name")
        static let modified = NSUserInterfaceItemIdentifier("modified")
        static let size = NSUserInterfaceItemIdentifier("size")
        static let kind = NSUserInterfaceItemIdentifier("kind")
    }

    init(side: PaneSide, state: PaneState) {
        self.side = side
        self.state = state
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        watcher.stop()
    }

    override func loadView() {
        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false
        self.view = root
        setupHeaderBar()
        setupTableView()
        setupObservers()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        reloadDirectory(preserveSelection: false)
    }

    private func setupObservers() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleClipboardChanged),
            name: .tabExplorerClipboardDidChange,
            object: nil
        )
    }

    @objc private func handleClipboardChanged() {
        guard editingURL == nil else { return }
        tableView.reloadData()
    }

    // MARK: - Layout

    private func setupHeaderBar() {
        headerBar.wantsLayer = true
        headerBar.translatesAutoresizingMaskIntoConstraints = false

        activeIndicatorLine.wantsLayer = true
        activeIndicatorLine.translatesAutoresizingMaskIntoConstraints = false

        headerPathLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        headerPathLabel.textColor = .secondaryLabelColor
        headerPathLabel.lineBreakMode = .byTruncatingHead
        headerPathLabel.translatesAutoresizingMaskIntoConstraints = false

        closeSplitButton.bezelStyle = .inline
        closeSplitButton.isBordered = false
        closeSplitButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "关闭分栏")
        closeSplitButton.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        closeSplitButton.contentTintColor = .tertiaryLabelColor
        closeSplitButton.toolTip = "关闭双栏 (⌘\\)"
        closeSplitButton.target = self
        closeSplitButton.action = #selector(onCloseSplitClicked)
        closeSplitButton.translatesAutoresizingMaskIntoConstraints = false

        let click = NSClickGestureRecognizer(target: self, action: #selector(onHeaderClicked))
        headerBar.addGestureRecognizer(click)

        headerBar.addSubview(activeIndicatorLine)
        headerBar.addSubview(headerPathLabel)
        headerBar.addSubview(closeSplitButton)
        view.addSubview(headerBar)

        headerHeightConstraint = headerBar.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            headerBar.topAnchor.constraint(equalTo: view.topAnchor),
            headerBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            headerBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            headerHeightConstraint,

            activeIndicatorLine.topAnchor.constraint(equalTo: headerBar.topAnchor),
            activeIndicatorLine.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor),
            activeIndicatorLine.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor),
            activeIndicatorLine.heightAnchor.constraint(equalToConstant: 2),

            headerPathLabel.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor, constant: 10),
            headerPathLabel.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor, constant: 1),
            headerPathLabel.trailingAnchor.constraint(lessThanOrEqualTo: closeSplitButton.leadingAnchor, constant: -6),

            closeSplitButton.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor, constant: -8),
            closeSplitButton.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor, constant: 1),
            closeSplitButton.widthAnchor.constraint(equalToConstant: 18),
            closeSplitButton.heightAnchor.constraint(equalToConstant: 18),
        ])
        headerBar.isHidden = true
    }

    private func setupTableView() {
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        tableView.style = .plain
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.rowHeight = 26
        tableView.intercellSpacing = NSSize(width: 8, height: 0)
        tableView.allowsMultipleSelection = true
        tableView.allowsEmptySelection = true
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        tableView.dataSource = self
        tableView.delegate = self
        tableView.doubleAction = #selector(onTableDoubleClick)
        tableView.target = self
        tableView.registerForDraggedTypes([.fileURL])
        tableView.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        tableView.setDraggingSourceOperationMask([.copy], forLocal: false)

        let nameCol = NSTableColumn(identifier: ColumnID.name)
        nameCol.title = "名称"
        nameCol.width = 360
        nameCol.minWidth = 180
        nameCol.resizingMask = [.autoresizingMask, .userResizingMask]
        nameCol.sortDescriptorPrototype = NSSortDescriptor(key: SortKey.name.rawValue, ascending: true)

        let dateCol = NSTableColumn(identifier: ColumnID.modified)
        dateCol.title = "修改日期"
        dateCol.width = 136
        dateCol.minWidth = 100
        dateCol.sortDescriptorPrototype = NSSortDescriptor(key: SortKey.modifiedDate.rawValue, ascending: false)

        let sizeCol = NSTableColumn(identifier: ColumnID.size)
        sizeCol.title = "大小"
        sizeCol.width = 86
        sizeCol.minWidth = 64
        sizeCol.headerCell.alignment = .right
        sizeCol.sortDescriptorPrototype = NSSortDescriptor(key: SortKey.size.rawValue, ascending: false)

        let kindCol = NSTableColumn(identifier: ColumnID.kind)
        kindCol.title = "类型"
        kindCol.width = 110
        kindCol.minWidth = 70
        kindCol.sortDescriptorPrototype = NSSortDescriptor(key: SortKey.kind.rawValue, ascending: true)

        tableView.addTableColumn(nameCol)
        tableView.addTableColumn(dateCol)
        tableView.addTableColumn(sizeCol)
        tableView.addTableColumn(kindCol)

        let ctxMenu = NSMenu()
        ctxMenu.delegate = self
        tableView.menu = ctxMenu

        // 绑定键盘事件
        tableView.onMouseDownActivate = { [weak self] in
            guard let self else { return }
            self.delegate?.filePaneDidBecomeActive(self)
        }
        tableView.onReturnKey = { [weak self] in
            self?.openSelectedItems()
        }
        tableView.onF2Key = { [weak self] in
            self?.beginInlineRename()
        }
        tableView.onSpaceKey = { [weak self] in
            guard let self else { return }
            self.delegate?.filePaneDidRequestToggleQuickLook(self)
        }
        tableView.onBackspaceKey = { [weak self] cmdHeld in
            guard let self else { return }
            if cmdHeld {
                self.trashSelectedItems()
            } else {
                self.goUp()
            }
        }
        tableView.onForwardDeleteKey = { [weak self] in
            self?.trashSelectedItems()
        }
        tableView.onTabKey = { [weak self] in
            guard let self else { return }
            self.delegate?.filePaneDidRequestSwitchPane(self)
        }
        tableView.onTypeAhead = { [weak self] prefix in
            self?.jumpToItem(matchingPrefix: prefix)
        }

        scrollView.documentView = tableView
        view.addSubview(scrollView)

        emptyOverlayLabel.font = NSFont.systemFont(ofSize: 13)
        emptyOverlayLabel.textColor = .tertiaryLabelColor
        emptyOverlayLabel.alignment = .center
        emptyOverlayLabel.isHidden = true
        emptyOverlayLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(emptyOverlayLabel)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: headerBar.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            emptyOverlayLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyOverlayLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
        ])
    }

    // MARK: - State & Appearance

    func setSplitAppearance(isSplit: Bool, isActive: Bool) {
        self.isSplitVisible = isSplit
        self.isActivePane = isActive
        headerBar.isHidden = !isSplit
        headerHeightConstraint.constant = isSplit ? 26 : 0
        closeSplitButton.isHidden = (side == .left)
        updateHeaderBarContent()
    }

    private func updateHeaderBarContent() {
        headerPathLabel.stringValue = state.currentURL.path.replacingOccurrences(
            of: FileManager.default.homeDirectoryForCurrentUser.path,
            with: "~"
        )
        let isDark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        headerBar.layer?.backgroundColor = (isDark
            ? NSColor(calibratedWhite: isActivePane ? 0.19 : 0.15, alpha: 1)
            : NSColor(calibratedWhite: isActivePane ? 0.96 : 0.92, alpha: 1)).cgColor
        activeIndicatorLine.layer?.backgroundColor = isActivePane
            ? NSColor.controlAccentColor.cgColor
            : NSColor.clear.cgColor
        headerPathLabel.textColor = isActivePane ? .labelColor : .secondaryLabelColor
    }

    func applyState(_ newState: PaneState, selectURLs: [URL]? = nil, forceReload: Bool = false) {
        let dirChanged = (newState.currentURL != state.currentURL) || rawEntries.isEmpty
        let hiddenChanged = (newState.showHidden != state.showHidden)
        self.state = newState
        isSpotlightMode = false
        spotlight.stop()
        updateHeaderBarContent()
        if dirChanged || hiddenChanged || forceReload {
            reloadDirectory(preserveSelection: false, selectURLs: selectURLs, centerSelection: selectURLs != nil)
        } else {
            applyFilterAndSort(preserveSelection: selectURLs == nil)
            if let selectURLs, !selectURLs.isEmpty {
                select(urls: Set(selectURLs), center: true)
            }
        }
    }

    func focusTable() {
        view.window?.makeFirstResponder(tableView)
        if tableView.selectedRowIndexes.isEmpty && !displayedEntries.isEmpty {
            tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
    }

    // MARK: - Navigation & Loading

    func navigate(to url: URL) {
        let target = url.standardizedFileURL
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: target.path, isDirectory: &isDir), isDir.boolValue else {
            NSSound.beep()
            return
        }
        isSpotlightMode = false
        spotlight.stop()
        state.filterQuery = ""
        if state.history.navigate(to: target) {
            delegate?.filePane(self, didChangeState: state)
            updateHeaderBarContent()
            reloadDirectory(preserveSelection: false)
        } else {
            reloadDirectory(preserveSelection: true)
        }
    }

    func goBack() {
        guard state.history.goBack() != nil else { return }
        isSpotlightMode = false
        spotlight.stop()
        state.filterQuery = ""
        delegate?.filePane(self, didChangeState: state)
        updateHeaderBarContent()
        reloadDirectory(preserveSelection: false)
    }

    func goForward() {
        guard state.history.goForward() != nil else { return }
        isSpotlightMode = false
        spotlight.stop()
        state.filterQuery = ""
        delegate?.filePane(self, didChangeState: state)
        updateHeaderBarContent()
        reloadDirectory(preserveSelection: false)
    }

    func goUp() {
        let previousChild = state.currentURL
        guard state.history.goUp() != nil else { return }
        isSpotlightMode = false
        spotlight.stop()
        state.filterQuery = ""
        delegate?.filePane(self, didChangeState: state)
        updateHeaderBarContent()
        reloadDirectory(preserveSelection: false, selectURLs: [previousChild])
    }

    func toggleHiddenFiles() {
        state.showHidden.toggle()
        delegate?.filePane(self, didChangeState: state)
        reloadDirectory(preserveSelection: true)
    }

    func applySearch(query: String, scope: SearchScopeMode) {
        state.filterQuery = query
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)

        if scope == .globalSpotlight && !trimmed.isEmpty {
            isSpotlightMode = true
            isSpotlightGathering = true
            emptyOverlayLabel.stringValue = "正在全盘搜索「\(trimmed)」…"
            emptyOverlayLabel.isHidden = false
            spotlight.search(keyword: trimmed, scopeURL: nil, maxResults: 200) { [weak self] results, gathering in
                guard let self, self.isSpotlightMode else { return }
                self.isSpotlightGathering = gathering
                self.displayedEntries = FileSorter.sort(results, by: self.state.sortKey, order: self.state.sortOrder)
                self.tableView.reloadData()
                self.updateEmptyOverlay()
                self.delegate?.filePaneDidChangeSelection(self)
            }
            return
        }

        if isSpotlightMode {
            isSpotlightMode = false
            spotlight.stop()
        }
        applyFilterAndSort(preserveSelection: true)
    }

    func reloadDirectory(preserveSelection: Bool, selectURLs: [URL]? = nil, centerSelection: Bool = false) {
        finishActiveInlineRenameIfNeeded(commit: false)
        let selectedBefore: Set<URL> = preserveSelection ? Set(selectedEntries.map(\.url)) : []
        let targetDir = state.currentURL

        do {
            rawEntries = try DirectoryLoader.load(directory: targetDir, showHidden: state.showHidden)
        } catch {
            rawEntries = []
            emptyOverlayLabel.stringValue = "无法读取此目录：\(error.localizedDescription)"
            emptyOverlayLabel.isHidden = false
        }

        watcher.watch(directory: targetDir) { [weak self] in
            guard let self, !self.isSpotlightMode, self.editingURL == nil, !self.hasPendingInlineRename else { return }
            self.reloadDirectory(preserveSelection: true)
        }

        applyFilterAndSort(preserveSelection: false)

        let toSelect = selectURLs.map(Set.init) ?? selectedBefore
        if !toSelect.isEmpty {
            select(urls: toSelect, center: centerSelection)
        } else if !preserveSelection && !displayedEntries.isEmpty {
            tableView.scrollRowToVisible(0)
        }
        delegate?.filePaneDidChangeSelection(self)
    }

    private func applyFilterAndSort(preserveSelection: Bool) {
        finishActiveInlineRenameIfNeeded(commit: false)
        let previousSelection = preserveSelection ? Set(selectedEntries.map(\.url)) : []
        let filtered = DirectoryLoader.filter(rawEntries, query: state.filterQuery)
        displayedEntries = FileSorter.sort(filtered, by: state.sortKey, order: state.sortOrder, foldersFirst: true)
        tableView.reloadData()
        if !previousSelection.isEmpty {
            select(urls: previousSelection, center: false)
        }
        updateEmptyOverlay()
        delegate?.filePaneDidChangeSelection(self)
    }

    private func updateEmptyOverlay() {
        if displayedEntries.isEmpty {
            if isSpotlightMode {
                emptyOverlayLabel.stringValue = isSpotlightGathering ? "正在全盘搜索…" : "未找到匹配的文件"
            } else if !state.filterQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                emptyOverlayLabel.stringValue = "当前目录没有匹配「\(state.filterQuery)」的项目"
            } else {
                emptyOverlayLabel.stringValue = "此文件夹为空"
            }
            emptyOverlayLabel.isHidden = false
        } else {
            emptyOverlayLabel.isHidden = true
        }
    }

    func select(urls: Set<URL>, center: Bool = true) {
        let targetPaths = Set(urls.flatMap { url in
            [url.standardizedFileURL.path, ExternalOpenRequest.canonicalChildPath(url)]
        })
        var indices = IndexSet()
        for (idx, entry) in displayedEntries.enumerated() {
            let entryPath = entry.url.standardizedFileURL.path
            if targetPaths.contains(entryPath) || targetPaths.contains(ExternalOpenRequest.canonicalChildPath(entry.url)) {
                indices.insert(idx)
            }
        }
        tableView.selectRowIndexes(indices, byExtendingSelection: false)
        if let first = indices.first {
            if center {
                scrollRowToCenter(first)
                DispatchQueue.main.async { [weak self] in
                    guard let self,
                          self.editingURL == nil,
                          !self.hasPendingInlineRename,
                          first < self.tableView.numberOfRows,
                          self.tableView.selectedRowIndexes.contains(first) else { return }
                    self.scrollRowToCenter(first)
                }
            } else {
                tableView.scrollRowToVisible(first)
            }
        }
    }

    private func scrollRowToCenter(_ row: Int) {
        guard row >= 0, row < tableView.numberOfRows else { return }
        let rowRect = tableView.rect(ofRow: row)
        let visibleHeight = scrollView.contentView.bounds.height
        if visibleHeight > rowRect.height {
            let centeredY = max(0, rowRect.midY - visibleHeight / 2)
            let centeredRect = NSRect(x: rowRect.origin.x, y: centeredY, width: max(1, rowRect.width), height: visibleHeight)
            tableView.scrollToVisible(centeredRect)
        } else {
            tableView.scrollRowToVisible(row)
        }
    }

    var selectedEntries: [FileEntry] {
        tableView.selectedRowIndexes.compactMap { idx in
            displayedEntries.indices.contains(idx) ? displayedEntries[idx] : nil
        }
    }

    private func jumpToItem(matchingPrefix prefix: String) {
        let lowered = prefix.lowercased()
        if let idx = displayedEntries.firstIndex(where: { $0.name.lowercased().hasPrefix(lowered) }) {
            tableView.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
            tableView.scrollRowToVisible(idx)
        }
    }

    // MARK: - Actions & File Operations

    @objc private func onHeaderClicked() {
        delegate?.filePaneDidBecomeActive(self)
        focusTable()
    }

    @objc private func onCloseSplitClicked() {
        delegate?.filePaneDidRequestCloseSplit(self)
    }

    @objc private func onTableDoubleClick() {
        let row = tableView.clickedRow
        guard row >= 0, displayedEntries.indices.contains(row) else { return }
        open(entry: displayedEntries[row])
    }

    func openSelectedItems() {
        let items = selectedEntries
        guard !items.isEmpty else { return }
        if items.count == 1 {
            open(entry: items[0])
            return
        }
        var openedLueYingImage = false
        for item in items {
            if item.isNavigableFolder {
                delegate?.filePane(self, didRequestOpenInNewTab: item.url)
            } else if item.isSupportedImage {
                if !openedLueYingImage {
                    AppState.shared.openImageInLueYing(item.url)
                    openedLueYingImage = true
                }
            } else {
                NSWorkspace.shared.open(item.url)
            }
        }
    }

    private func open(entry: FileEntry) {
        if entry.isNavigableFolder {
            navigate(to: entry.url)
        } else if entry.isSupportedImage {
            AppState.shared.openImageInLueYing(entry.url)
        } else {
            NSWorkspace.shared.open(entry.url)
        }
    }

    func copySelectedItems() {
        let urls = selectedEntries.map(\.url)
        guard !urls.isEmpty else { return }
        AppState.shared.setClipboard(urls: urls, mode: .copy)
        delegate?.filePaneDidChangeSelection(self)
    }

    func cutSelectedItems() {
        let urls = selectedEntries.map(\.url)
        guard !urls.isEmpty else { return }
        AppState.shared.setClipboard(urls: urls, mode: .cut)
        delegate?.filePaneDidChangeSelection(self)
    }

    func pasteIntoCurrentDirectory() {
        guard let payload = AppState.shared.currentPastePayload() else { return }
        let affectedParents = Set(payload.urls.map { $0.deletingLastPathComponent().standardizedFileURL })
        do {
            let created = try FileOperations.paste(urls: payload.urls, mode: payload.mode, into: state.currentURL)
            if payload.mode == .cut {
                AppState.shared.clearCutIfConsumed()
            }
            reloadDirectory(preserveSelection: false, selectURLs: created)
            delegate?.filePaneDidFinishFileOperation(self, affectedDirectories: Array(affectedParents) + [state.currentURL])
        } catch {
            delegate?.filePane(self, didRequestReportError: error)
        }
    }

    func copySelectedPathsToPasteboard() {
        let urls = selectedEntries.isEmpty ? [state.currentURL] : selectedEntries.map(\.url)
        let text = urls.map(\.path).joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func createNewFolder() {
        finishActiveInlineRenameIfNeeded(commit: true)
        do {
            let created = try FileOperations.createFolder(in: state.currentURL)
            reloadDirectory(preserveSelection: false, selectURLs: [created], centerSelection: false)
            scheduleInlineRename(for: created)
        } catch {
            delegate?.filePane(self, didRequestReportError: error)
        }
    }

    func createNewFile(template: FileTemplate) {
        finishActiveInlineRenameIfNeeded(commit: true)
        do {
            let created = try FileOperations.createFile(in: state.currentURL, template: template)
            reloadDirectory(preserveSelection: false, selectURLs: [created], centerSelection: false)
            scheduleInlineRename(for: created)
        } catch {
            delegate?.filePane(self, didRequestReportError: error)
        }
    }

    func createNewFile(dynamicTemplate: DynamicFileTemplate) {
        finishActiveInlineRenameIfNeeded(commit: true)
        do {
            let created = try FileOperations.createFile(in: state.currentURL, dynamicTemplate: dynamicTemplate)
            reloadDirectory(preserveSelection: false, selectURLs: [created], centerSelection: false)
            scheduleInlineRename(for: created)
        } catch {
            delegate?.filePane(self, didRequestReportError: error)
        }
    }

    func promptCustomNewFile() {
        let alert = NSAlert()
        alert.messageText = "新建自定义文件"
        alert.informativeText = "输入文件名（含后缀，例如 notes.md 或 config.yaml）："
        alert.addButton(withTitle: "创建")
        alert.addButton(withTitle: "取消")
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        input.stringValue = "untitled.txt"
        alert.accessoryView = input
        alert.window.initialFirstResponder = input
        if alert.runModal() == .alertFirstButtonReturn {
            do {
                let created = try FileOperations.createCustomFile(in: state.currentURL, fileName: input.stringValue)
                reloadDirectory(preserveSelection: false, selectURLs: [created])
            } catch {
                delegate?.filePane(self, didRequestReportError: error)
            }
        }
    }

    func trashSelectedItems() {
        let urls = selectedEntries.map(\.url)
        guard !urls.isEmpty else { return }
        do {
            try FileOperations.moveToTrash(urls: urls)
            reloadDirectory(preserveSelection: false)
            delegate?.filePaneDidFinishFileOperation(self, affectedDirectories: [state.currentURL])
        } catch {
            delegate?.filePane(self, didRequestReportError: error)
        }
    }

    /// 在任何 reloadData 之前安全收起正在进行的行内重命名，避免 AppKit 在 reloadData 期间销毁活跃 fieldEditor 引发 NSTableRowData 崩溃
    private func finishActiveInlineRenameIfNeeded(commit: Bool) {
        guard editingURL != nil || tableView.currentEditor() != nil else { return }
        let prevSuppress = suppressRenameCommit
        if !commit {
            suppressRenameCommit = true
            editingURL = nil
        }
        if let win = view.window,
           let fr = win.firstResponder as? NSView,
           fr.isDescendant(of: tableView)
        {
            win.makeFirstResponder(tableView)
        }
        suppressRenameCommit = prevSuppress
    }

    /// 延后到下一个 RunLoop tick（等 NSMenu 退出且 NSTableView 完成 updateVisibleRowViews 布局）再进入行内重命名
    private func scheduleInlineRename(for targetURL: URL) {
        renameRequestToken &+= 1
        let token = renameRequestToken
        hasPendingInlineRename = true
        let targetPath = ExternalOpenRequest.canonicalChildPath(targetURL)

        DispatchQueue.main.async { [weak self] in
            guard let self, self.renameRequestToken == token else { return }
            self.hasPendingInlineRename = false
            guard let row = self.displayedEntries.firstIndex(where: {
                $0.url.standardizedFileURL.path == targetURL.standardizedFileURL.path
                    || ExternalOpenRequest.canonicalChildPath($0.url) == targetPath
            }) else { return }
            self.tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            self.beginInlineRename(at: row)
        }
    }

    func beginInlineRename() {
        guard let row = tableView.selectedRowIndexes.first,
              displayedEntries.indices.contains(row) else { return }
        beginInlineRename(at: row)
    }

    private func beginInlineRename(at row: Int) {
        guard displayedEntries.indices.contains(row),
              row < tableView.numberOfRows,
              let window = view.window else { return }
        finishActiveInlineRenameIfNeeded(commit: true)
        guard displayedEntries.indices.contains(row), row < tableView.numberOfRows else { return }

        tableView.scrollRowToVisible(row)
        // 确保 NSTableView 已经完成可见行视图布局，仅使用 makeIfNecessary: false 取现成行视图，彻底避免在 reloadData 未 flush 时触发 NSTableRowData 内部断言崩溃
        window.layoutIfNeeded()
        var targetCell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? NSTableCellView
        if targetCell == nil {
            window.displayIfNeeded()
            targetCell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? NSTableCellView
        }
        guard let cell = targetCell,
              cell.superview != nil,
              let textField = cell.textField else { return }

        let entry = displayedEntries[row]
        editingURL = entry.url.standardizedFileURL
        textField.isEditable = true
        textField.delegate = self
        window.makeFirstResponder(textField)

        // Windows / Finder 习惯：只选中文件名主体（不选中后缀）
        let name = entry.name
        if !entry.isNavigableFolder {
            let ext = (name as NSString).pathExtension
            if !ext.isEmpty {
                let stemLength = (name as NSString).deletingPathExtension.utf16.count
                textField.currentEditor()?.selectedRange = NSRange(location: 0, length: stemLength)
            }
        }
    }

    // MARK: - NSTextFieldDelegate (Inline Rename)

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let textField = obj.object as? NSTextField else { return }
        textField.isEditable = false
        textField.delegate = nil

        let sourceURL = editingURL
        editingURL = nil
        guard !suppressRenameCommit, let sourceURL else { return }

        let proposed = textField.stringValue
        let originalName = sourceURL.lastPathComponent
        guard proposed != originalName else {
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.hasPendingInlineRename, self.editingURL == nil else { return }
                let fr = self.view.window?.firstResponder
                if fr == nil || fr === self.view.window {
                    self.focusTable()
                }
            }
            return
        }

        // 将文件重命名、reloadData 和可能的错误弹窗延后到下一个 RunLoop tick，绝不在结束编辑回调栈中重入 tableView.reloadData()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            do {
                let renamedURL = try FileOperations.rename(url: sourceURL, to: proposed)
                self.reloadDirectory(preserveSelection: false, selectURLs: [renamedURL], centerSelection: false)
                self.focusTable()
            } catch {
                self.reloadDirectory(preserveSelection: false, selectURLs: [sourceURL], centerSelection: false)
                self.delegate?.filePane(self, didRequestReportError: error)
                self.focusTable()
            }
        }
    }

    // MARK: - NSTableViewDataSource

    func numberOfRows(in tableView: NSTableView) -> Int {
        displayedEntries.count
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard let first = tableView.sortDescriptors.first,
              let keyStr = first.key,
              let sortKey = SortKey(rawValue: keyStr) else { return }
        state.sortKey = sortKey
        state.sortOrder = first.ascending ? .ascending : .descending
        delegate?.filePane(self, didChangeState: state)
        applyFilterAndSort(preserveSelection: true)
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard displayedEntries.indices.contains(row) else { return nil }
        return displayedEntries[row].url as NSURL
    }

    func tableView(
        _ tableView: NSTableView,
        validateDrop info: NSDraggingInfo,
        proposedRow row: Int,
        proposedDropOperation dropOperation: NSTableView.DropOperation
    ) -> NSDragOperation {
        guard !isSpotlightMode else { return [] }
        let pb = info.draggingPasteboard
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        guard let urls = pb.readObjects(forClasses: [NSURL.self], options: options) as? [URL], !urls.isEmpty else {
            return []
        }

        var targetDir = state.currentURL
        if dropOperation == .on, row >= 0, displayedEntries.indices.contains(row), displayedEntries[row].isNavigableFolder {
            targetDir = displayedEntries[row].url
        } else {
            tableView.setDropRow(-1, dropOperation: .on)
        }

        // 防止把目录拖进自身
        for src in urls {
            let s = src.standardizedFileURL.path
            if targetDir.path == s || targetDir.path.hasPrefix(s + "/") {
                return []
            }
        }

        let optionHeld = NSEvent.modifierFlags.contains(.option)
        if optionHeld || !FileOperations.isSameVolume(urls[0], targetDir) {
            return .copy
        }
        return .move
    }

    func tableView(
        _ tableView: NSTableView,
        acceptDrop info: NSDraggingInfo,
        row: Int,
        dropOperation: NSTableView.DropOperation
    ) -> Bool {
        guard !isSpotlightMode else { return false }
        let pb = info.draggingPasteboard
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        guard let urls = pb.readObjects(forClasses: [NSURL.self], options: options) as? [URL], !urls.isEmpty else {
            return false
        }

        let targetDir: URL
        if dropOperation == .on, row >= 0, displayedEntries.indices.contains(row), displayedEntries[row].isNavigableFolder {
            targetDir = displayedEntries[row].url
        } else {
            targetDir = state.currentURL
        }

        let optionHeld = NSEvent.modifierFlags.contains(.option)
        let mode: ClipboardMode = (optionHeld || !FileOperations.isSameVolume(urls[0], targetDir)) ? .copy : .cut
        let affectedParents = Set(urls.map { $0.deletingLastPathComponent().standardizedFileURL })

        do {
            let created = try FileOperations.paste(urls: urls, mode: mode, into: targetDir)
            if targetDir == state.currentURL {
                reloadDirectory(preserveSelection: false, selectURLs: created)
            } else {
                reloadDirectory(preserveSelection: true)
            }
            delegate?.filePaneDidFinishFileOperation(self, affectedDirectories: Array(affectedParents) + [targetDir, state.currentURL])
            return true
        } catch {
            delegate?.filePane(self, didRequestReportError: error)
            return false
        }
    }

    // MARK: - NSTableViewDelegate

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let colID = tableColumn?.identifier, displayedEntries.indices.contains(row) else { return nil }
        let entry = displayedEntries[row]
        let isCut = AppState.shared.isCutURL(entry.url)
        let dimAlpha: CGFloat = isCut ? 0.42 : (entry.isHidden ? 0.62 : 1.0)

        switch colID {
        case ColumnID.name:
            let cell = tableView.makeView(withIdentifier: colID, owner: self) as? NSTableCellView ?? makeNameCell(identifier: colID)
            if cell.textField?.currentEditor() == nil {
                cell.textField?.isEditable = false
                cell.textField?.delegate = nil
            }
            cell.imageView?.image = AppState.shared.icon(for: entry)
            cell.imageView?.alphaValue = dimAlpha
            if isSpotlightMode {
                let parent = entry.url.deletingLastPathComponent().path.replacingOccurrences(
                    of: FileManager.default.homeDirectoryForCurrentUser.path,
                    with: "~"
                )
                cell.textField?.stringValue = "\(entry.name)   —   \(parent)"
                cell.toolTip = entry.url.path
            } else {
                cell.textField?.stringValue = entry.name
                cell.toolTip = entry.url.path
            }
            cell.textField?.alphaValue = dimAlpha
            cell.textField?.font = NSFont.systemFont(ofSize: 13, weight: entry.isNavigableFolder ? .medium : .regular)
            cell.textField?.textColor = .labelColor
            return cell

        case ColumnID.modified:
            let cell = tableView.makeView(withIdentifier: colID, owner: self) as? NSTableCellView ?? makeTextCell(identifier: colID, alignment: .left)
            cell.textField?.stringValue = entry.modifiedDate.map { dateFormatter.string(from: $0) } ?? "--"
            cell.textField?.textColor = .secondaryLabelColor
            cell.textField?.alphaValue = dimAlpha
            return cell

        case ColumnID.size:
            let cell = tableView.makeView(withIdentifier: colID, owner: self) as? NSTableCellView ?? makeTextCell(identifier: colID, alignment: .right)
            cell.textField?.stringValue = entry.isNavigableFolder ? "--" : FileOperations.formatByteCount(entry.size)
            cell.textField?.textColor = .secondaryLabelColor
            cell.textField?.alphaValue = dimAlpha
            return cell

        case ColumnID.kind:
            let cell = tableView.makeView(withIdentifier: colID, owner: self) as? NSTableCellView ?? makeTextCell(identifier: colID, alignment: .left)
            cell.textField?.stringValue = entry.typeDescription
            cell.textField?.textColor = .secondaryLabelColor
            cell.textField?.alphaValue = dimAlpha
            return cell

        default:
            return nil
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        delegate?.filePaneDidChangeSelection(self)
    }

    private func makeNameCell(identifier: NSUserInterfaceItemIdentifier) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = identifier

        let icon = NSImageView()
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.imageScaling = .scaleProportionallyDown

        let field = NSTextField(labelWithString: "")
        field.translatesAutoresizingMaskIntoConstraints = false
        field.lineBreakMode = .byTruncatingMiddle
        field.isEditable = false
        field.isBordered = false
        field.drawsBackground = false

        cell.addSubview(icon)
        cell.addSubview(field)
        cell.imageView = icon
        cell.textField = field

        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
            icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 18),
            icon.heightAnchor.constraint(equalToConstant: 18),

            field.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 7),
            field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    private func makeTextCell(identifier: NSUserInterfaceItemIdentifier, alignment: NSTextAlignment) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = identifier

        let field = NSTextField(labelWithString: "")
        field.translatesAutoresizingMaskIntoConstraints = false
        field.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        field.alignment = alignment
        field.lineBreakMode = .byTruncatingTail

        cell.addSubview(field)
        cell.textField = field

        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    // MARK: - Context Menu (NSMenuDelegate)

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let selected = selectedEntries
        let firstFolder = selected.first(where: \.isNavigableFolder)

        if !selected.isEmpty {
            let openWithLueYing = (selected.first?.isSupportedImage == true) && AppState.shared.isLueYingInstalled
            addMenuItem(menu, openWithLueYing ? "用掠影打开" : "打开", action: #selector(ctxOpen))
            if firstFolder != nil {
                addMenuItem(menu, "在新标签页中打开", action: #selector(ctxOpenInNewTab))
                addMenuItem(menu, "在另一侧窗格中打开", action: #selector(ctxOpenInOtherPane))
            }
            if isSpotlightMode, let first = selected.first {
                let jump = NSMenuItem(title: "跳转到所在文件夹", action: #selector(ctxJumpToContainingFolder), keyEquivalent: "")
                jump.target = self
                jump.representedObject = first.url
                menu.addItem(jump)
            }
            if openWithLueYing {
                addMenuItem(menu, "系统快速查看", action: #selector(ctxSystemQuickLook))
            } else {
                addMenuItem(menu, "快速查看（空格）", action: #selector(ctxQuickLook))
            }
            menu.addItem(.separator())

            addMenuItem(menu, "剪切 (⌘X)", action: #selector(ctxCut))
            addMenuItem(menu, "复制 (⌘C)", action: #selector(ctxCopy))
            if AppState.shared.currentPastePayload() != nil && !isSpotlightMode {
                addMenuItem(menu, "粘贴到此目录 (⌘V)", action: #selector(ctxPaste))
            }
            addMenuItem(menu, "复制完整路径 (⌥⌘C)", action: #selector(ctxCopyPath))
            menu.addItem(.separator())

            if selected.count == 1 && !isSpotlightMode {
                addMenuItem(menu, "重命名 (F2)", action: #selector(ctxRename))
            }
            addMenuItem(menu, "移到废纸篓 (⌘⌫)", action: #selector(ctxTrash))
            menu.addItem(.separator())
        } else {
            if AppState.shared.currentPastePayload() != nil && !isSpotlightMode {
                addMenuItem(menu, "粘贴到此目录 (⌘V)", action: #selector(ctxPaste))
                menu.addItem(.separator())
            }
        }

        if !isSpotlightMode {
            addMenuItem(menu, "新建文件夹 (⌘⇧N)", action: #selector(ctxNewFolder))
            let newFileSub = NSMenu()
            var lastGroup: FileTemplateGroup?
            for (idx, tmpl) in FileTemplate.allCases.enumerated() {
                if let prev = lastGroup, prev != tmpl.group {
                    newFileSub.addItem(.separator())
                }
                lastGroup = tmpl.group
                let item = NSMenuItem(title: tmpl.menuTitle, action: #selector(ctxNewTemplateFile(_:)), keyEquivalent: "")
                item.target = self
                item.tag = idx
                item.image = AppState.shared.templateIcon(for: tmpl.fileExtension, size: 16)
                newFileSub.addItem(item)
            }
            let dynamicTemplates = FileOperations.discoverDynamicTemplates()
            if !dynamicTemplates.isEmpty {
                newFileSub.addItem(.separator())
                for dyn in dynamicTemplates {
                    let item = NSMenuItem(title: dyn.menuTitle, action: #selector(ctxNewDynamicTemplateFile(_:)), keyEquivalent: "")
                    item.target = self
                    item.representedObject = dyn
                    item.image = AppState.shared.templateIcon(for: dyn.fileExtension, size: 16)
                    newFileSub.addItem(item)
                }
            }
            newFileSub.addItem(.separator())
            let customItem = NSMenuItem(title: "自定义文件名…", action: #selector(ctxNewCustomFile), keyEquivalent: "")
            customItem.target = self
            newFileSub.addItem(customItem)

            let newFileRoot = NSMenuItem(title: "新建文件", action: nil, keyEquivalent: "")
            newFileRoot.submenu = newFileSub
            menu.addItem(newFileRoot)
            menu.addItem(.separator())
        }

        // 在此打开（终端 / AI Agent 与外部工具 / 访达）
        let openWithSub = NSMenu()
        if let term = AppState.shared.terminalApp {
            let termItem = NSMenuItem(title: "在「\(term.name)」中打开目录", action: #selector(ctxOpenInTerminal), keyEquivalent: "")
            termItem.target = self
            termItem.image = AppState.shared.appIcon(for: term.appURL, size: 16)
            openWithSub.addItem(termItem)
            if !AppState.shared.externalEditors.isEmpty {
                openWithSub.addItem(.separator())
            }
        }
        for (idx, editor) in AppState.shared.externalEditors.enumerated() {
            let item = NSMenuItem(title: "用「\(editor.name)」打开", action: #selector(ctxOpenInEditor(_:)), keyEquivalent: "")
            item.target = self
            item.tag = idx
            item.image = AppState.shared.appIcon(for: editor.iconURL, size: 16)
            openWithSub.addItem(item)
        }
        openWithSub.addItem(.separator())
        let finderItem = NSMenuItem(title: "在访达中显示", action: #selector(ctxRevealInFinder), keyEquivalent: "")
        finderItem.target = self
        finderItem.image = AppState.shared.appIcon(for: URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"), size: 16)
        openWithSub.addItem(finderItem)

        let openWithRoot = NSMenuItem(title: "外部工具打开", action: nil, keyEquivalent: "")
        openWithRoot.submenu = openWithSub
        menu.addItem(openWithRoot)

        if let folder = firstFolder {
            let bmItem = NSMenuItem(
                title: AppState.shared.bookmarks.contains(url: folder.url) ? "从书签栏移除此目录" : "收藏到书签栏",
                action: #selector(ctxToggleFolderBookmark(_:)),
                keyEquivalent: ""
            )
            bmItem.target = self
            bmItem.representedObject = folder.url
            menu.addItem(bmItem)
        }
    }

    private func addMenuItem(_ menu: NSMenu, _ title: String, action: Selector) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
    }

    @objc private func ctxOpen() { openSelectedItems() }
    @objc private func ctxOpenInNewTab() {
        for entry in selectedEntries where entry.isNavigableFolder {
            delegate?.filePane(self, didRequestOpenInNewTab: entry.url)
        }
    }
    @objc private func ctxOpenInOtherPane() {
        if let folder = selectedEntries.first(where: \.isNavigableFolder) {
            delegate?.filePane(self, didRequestOpenInOtherPane: folder.url)
        }
    }
    @objc private func ctxJumpToContainingFolder(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        let parent = url.deletingLastPathComponent()
        navigate(to: parent)
        select(urls: [url])
    }
    @objc private func ctxQuickLook() { delegate?.filePaneDidRequestToggleQuickLook(self) }
    @objc private func ctxSystemQuickLook() { delegate?.filePaneDidRequestSystemQuickLook(self) }
    @objc private func ctxCut() { cutSelectedItems() }
    @objc private func ctxCopy() { copySelectedItems() }
    @objc private func ctxPaste() { pasteIntoCurrentDirectory() }
    @objc private func ctxCopyPath() { copySelectedPathsToPasteboard() }
    @objc private func ctxRename() { beginInlineRename() }
    @objc private func ctxTrash() { trashSelectedItems() }
    @objc private func ctxNewFolder() { createNewFolder() }
    @objc private func ctxNewTemplateFile(_ sender: NSMenuItem) {
        let all = FileTemplate.allCases
        guard all.indices.contains(sender.tag) else { return }
        createNewFile(template: all[sender.tag])
    }
    @objc private func ctxNewDynamicTemplateFile(_ sender: NSMenuItem) {
        guard let dyn = sender.representedObject as? DynamicFileTemplate else { return }
        createNewFile(dynamicTemplate: dyn)
    }
    @objc private func ctxNewCustomFile() { promptCustomNewFile() }
    @objc private func ctxOpenInTerminal() {
        let targetDir: URL
        if let folder = selectedEntries.first(where: \.isNavigableFolder) {
            targetDir = folder.url
        } else {
            targetDir = state.currentURL
        }
        AppState.shared.openInTerminal(directory: targetDir)
    }
    @objc private func ctxOpenInEditor(_ sender: NSMenuItem) {
        let editors = AppState.shared.externalEditors
        guard editors.indices.contains(sender.tag) else { return }
        let targets = selectedEntries.isEmpty ? [state.currentURL] : selectedEntries.map(\.url)
        AppState.shared.openInEditor(editors[sender.tag], urls: targets)
    }
    @objc private func ctxRevealInFinder() {
        let targets = selectedEntries.isEmpty ? [state.currentURL] : selectedEntries.map(\.url)
        NSWorkspace.shared.activateFileViewerSelecting(targets)
    }
    @objc private func ctxToggleFolderBookmark(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        _ = AppState.shared.bookmarks.toggle(url: url)
        AppState.shared.notifyBookmarksChanged()
    }
}
