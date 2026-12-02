import Foundation
import AppKit
import QueryKit
import FindFastCore

/// 无边框窗口默认不能成为 key window，必须显式声明，否则输入法/键盘事件进不来。
final class QuickPanelWindow: NSPanel {
    var onCancel: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "w" {
            onCancel?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Spotlight 式的快速搜索浮层 + 全局热键，输完回车就走。
public final class QuickPanelController: NSWindowController, NSSearchFieldDelegate, NSWindowDelegate {
    private let engine: Engine
    private let panel: QuickPanelWindow
    private let searchField = NSSearchField()
    private let closeButton = NSButton()
    private let table = KeyTableView()
    private let hint = NSTextField(labelWithString: "")
    private var results: ResultsController!
    private var pending: DispatchWorkItem?
    private var lastQueryMS: Double = 0
    private var querySeq = 0
    private var activatedByUs = false
    private var shownAt = Date.distantPast
    nonisolated(unsafe) private var appResignObserver: NSObjectProtocol?
    nonisolated(unsafe) private var workspaceActivateObserver: NSObjectProtocol?
    nonisolated(unsafe) private var globalClickMonitor: Any?

    public init(engine: Engine) {
        self.engine = engine
        panel = QuickPanelWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 440),
            styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        super.init(window: panel)

        panel.delegate = self
        panel.onCancel = { [weak self] in self?.hide() }
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = false
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false

        buildContent()
        installAutoHideObservers()
    }

    deinit {
        if let appResignObserver {
            NotificationCenter.default.removeObserver(appResignObserver)
        }
        if let workspaceActivateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceActivateObserver)
        }
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
        }
    }

    private func installAutoHideObservers() {
        appResignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.autoHideIfNeeded(hideApp: false)
            }
        }
        workspaceActivateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let bundleID = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            MainActor.assumeIsolated {
                if bundleID != Bundle.main.bundleIdentifier {
                    self?.autoHideIfNeeded(hideApp: false)
                }
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    public var isVisible: Bool { panel.isVisible }

    private func buildContent() {
        let backdrop = NSVisualEffectView()
        backdrop.material = .popover
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        backdrop.wantsLayer = true
        backdrop.layer?.cornerRadius = 16
        backdrop.layer?.masksToBounds = true
        backdrop.layer?.borderWidth = 1
        backdrop.layer?.borderColor = NSColor.white.withAlphaComponent(0.12).cgColor

        panel.contentView = backdrop

        searchField.placeholderString = "搜索文件名…"
        searchField.font = .systemFont(ofSize: 21, weight: .regular)
        searchField.delegate = self
        searchField.sendsWholeSearchString = true
        searchField.sendsSearchStringImmediately = false
        searchField.focusRingType = .none
        searchField.translatesAutoresizingMaskIntoConstraints = false

        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false

        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.borderType = .noBorder
        scroll.drawsBackground = false

        table.frame = scroll.bounds
        table.headerView = nil
        table.style = .fullWidth
        table.rowSizeStyle = .custom
        table.rowHeight = 28
        table.backgroundColor = .clear
        table.usesAlternatingRowBackgroundColors = false
        table.focusRingType = .none
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle

        addColumn("name", title: "名称", width: 300)
        addColumn("path", title: "路径", width: 340)
        addColumn("size", title: "大小", width: 70)

        scroll.documentView = table

        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        hint.translatesAutoresizingMaskIntoConstraints = false

        // 右上角独立关闭按钮，与搜索框内置清除按钮留出明确间距，避免误触
        closeButton.bezelStyle = .recessed
        closeButton.isBordered = false
        closeButton.wantsLayer = true
        closeButton.layer?.cornerRadius = 13
        closeButton.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "关闭")?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.toolTip = "关闭 (Esc / ⌘W)"
        closeButton.target = self
        closeButton.action = #selector(closeButtonClicked)
        closeButton.translatesAutoresizingMaskIntoConstraints = false

        backdrop.addSubview(searchField)
        backdrop.addSubview(closeButton)
        backdrop.addSubview(separator)
        backdrop.addSubview(scroll)
        backdrop.addSubview(hint)

        NSLayoutConstraint.activate([
            searchField.topAnchor.constraint(equalTo: backdrop.topAnchor, constant: 16),
            searchField.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor, constant: 18),
            searchField.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -10),
            searchField.heightAnchor.constraint(equalToConstant: 34),

            closeButton.centerYAnchor.constraint(equalTo: searchField.centerYAnchor),
            closeButton.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor, constant: -14),
            closeButton.widthAnchor.constraint(equalToConstant: 26),
            closeButton.heightAnchor.constraint(equalToConstant: 26),

            separator.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 12),
            separator.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor, constant: 14),
            separator.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor, constant: -14),

            scroll.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor, constant: 10),
            scroll.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor, constant: -10),
            scroll.bottomAnchor.constraint(equalTo: hint.topAnchor, constant: -8),

            hint.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor, constant: 18),
            hint.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor, constant: -18),
            hint.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor, constant: -10),
            hint.heightAnchor.constraint(equalToConstant: 16),
        ])

        results = ResultsController(table: table)
        results.onOpen = { [weak self] hit in self?.open(hit) }
        results.onReveal = { [weak self] hit in self?.reveal(hit) }
        results.onRevealInFinder = { [weak self] hit in self?.revealInFinder(hit) }

        table.onEnter = { [weak self] in self?.results.openSelected() }
        table.onCommandEnter = { [weak self] in self?.results.revealSelected() }
        table.onEscape = { [weak self] in self?.hide() }
        table.onCopyPath = { [weak self] in
            guard let hit = self?.results.selectedHit else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(hit.path, forType: .string)
        }

        refreshHint()
    }

    private func addColumn(_ id: String, title: String, width: CGFloat) {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
        column.title = title
        column.width = width
        column.minWidth = 50
        table.addTableColumn(column)
    }

    // MARK: - 显示

    public func toggle() {
        isVisible ? hide() : show()
    }

    public func show() {
        positionPanel()
        shownAt = Date()
        activatedByUs = !NSApp.isActive
        if activatedByUs { NSApp.activate(ignoringOtherApps: true) }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(searchField)

        if globalClickMonitor == nil {
            globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                self?.autoHideIfNeeded(hideApp: false)
            }
        }

        if let editor = searchField.currentEditor() {
            editor.selectedRange = NSRange(location: 0, length: searchField.stringValue.utf16.count)
        }
        if !searchField.stringValue.isEmpty { runSearch() }
        refreshHint()
    }

    public func hide(hideApp: Bool = true) {
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
        panel.orderOut(nil)
        // 只有是我们把应用叫到前台的，才需要藏回去；否则会把主窗口一起藏掉
        if hideApp, activatedByUs {
            NSApp.hide(nil)
        }
        activatedByUs = false
    }

    private func autoHideIfNeeded(hideApp: Bool) {
        // 避免刚呼出激活瞬间的短暂焦点切换误收起，0.25s 后点外部/切应用自动收起
        guard isVisible, Date().timeIntervalSince(shownAt) > 0.25 else { return }
        hide(hideApp: hideApp)
    }

    @objc private func closeButtonClicked() {
        hide()
    }

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        hide()
        return false
    }

    public func windowDidResignKey(_ notification: Notification) {
        autoHideIfNeeded(hideApp: false)
    }

    private func positionPanel() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        let size = panel.frame.size
        let x = visible.midX - size.width / 2
        let y = visible.maxY - size.height - 170
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    // MARK: - 输入

    public func controlTextDidChange(_ obj: Notification) {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.runSearch() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.moveDown(_:)):
            moveSelection(by: 1)
            return true
        case #selector(NSResponder.moveUp(_:)):
            moveSelection(by: -1)
            return true
        case #selector(NSResponder.insertNewline(_:)):
            if textView.hasMarkedText() { return false }
            if NSApp.currentEvent?.modifierFlags.contains(.command) == true {
                results.revealSelected()
            } else {
                results.openSelected()
            }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            hide()
            return true
        default:
            return false
        }
    }

    private func moveSelection(by delta: Int) {
        guard !results.hits.isEmpty else { return }
        let current = table.selectedRow >= 0 ? table.selectedRow : 0
        let next = max(0, min(results.hits.count - 1, current + delta))
        table.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
        table.scrollRowToVisible(next)
    }

    private func runSearch() {
        let raw = searchField.stringValue
        querySeq += 1
        let seq = querySeq
        let start = Date()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let hits = raw.isEmpty ? [] : self.engine.search(raw, limit: 200)
            let ms = Date().timeIntervalSince(start) * 1000
            DispatchQueue.main.async {
                // 旧查询晚到不能覆盖新结果
                guard seq == self.querySeq else { return }
                self.lastQueryMS = ms
                self.results.update(hits)
                self.refreshHint()
            }
        }
    }

    /// 索引刚就绪时补跑一次，避免扫描期间查询结果为空
    public func rerunIfNeeded() {
        if !searchField.stringValue.isEmpty { runSearch() }
    }

    /// 验证/脚本用：直接设定查询词
    public func setQuery(_ text: String) {
        searchField.stringValue = text
        // 字段编辑器已激活时，手工同步它的内容，否则屏幕上还是旧文字
        searchField.currentEditor()?.string = text
        runSearch()
    }

    /// 外部定时器用：刷新底部状态
    public func refresh() { refreshHint() }

    private func refreshHint() {
        let left: String
        switch engine.status {
        case .starting:
            left = "正在启动索引…"
        case .scanning:
            left = "索引中 · \(Self.grouped(engine.indexedCount)) 条"
        case .ready:
            left = "\(Self.grouped(engine.indexedCount)) 条"
        case let .failed(message):
            left = "索引失败：\(message)"
        }
        let query = lastQueryMS > 0 ? String(format: " · %.1f ms", lastQueryMS) : ""
        let revealHint = FileOpener.isTabExplorerInstalled ? "⌘↵ 折页定位" : "⌘↵ 显示"
        hint.stringValue = "\(left) · 命中 \(results.hits.count)\(query)　　↵ 打开　\(revealHint)　esc 收起"
    }

    private static func grouped(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    // MARK: - 操作

    private func open(_ hit: Hit) {
        hide(hideApp: false)
        FileOpener.open(hit)
    }

    private func reveal(_ hit: Hit) {
        hide(hideApp: false)
        FileOpener.reveal(hit)
    }

    private func revealInFinder(_ hit: Hit) {
        hide(hideApp: false)
        FileOpener.revealInFinder(hit)
    }
}
