import Foundation
import AppKit
import UniformTypeIdentifiers
import QueryKit
import FindFastCore

final class KeyTableView: NSTableView {
    var onEnter: (() -> Void)?
    var onCommandEnter: (() -> Void)?
    var onSpace: (() -> Void)?
    var onEscape: (() -> Void)?
    var onCopyPath: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76: // Return / Enter
            if event.modifierFlags.contains(.command) {
                onCommandEnter?()
            } else {
                onEnter?()
            }
        case 49: // Space
            onSpace?()
        case 53: // Esc
            onEscape?()
        default:
            if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "c" {
                onCopyPath?()
            } else {
                super.keyDown(with: event)
            }
        }
    }
}

public final class SearchWindowController: NSWindowController, NSSearchFieldDelegate {
    private let engine: Engine
    private let searchField = NSSearchField()
    private let table = KeyTableView()
    private let statusLabel = NSTextField(labelWithString: "")
    private var results: ResultsController!
    private var pending: DispatchWorkItem?
    private var lastQueryMS: Double = 0
    private var querySeq = 0
    private let fdaButton = NSButton(title: "未获得完全磁盘访问权限 · 点此授权", target: nil, action: nil)
    private var lastFDACheck = Date.distantPast

    public init(engine: Engine) {
        self.engine = engine
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "寻光"
        window.center()
        window.titlebarAppearsTransparent = false
        super.init(window: window)
        buildContent()
        window.makeFirstResponder(searchField)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func buildContent() {
        guard let content = window?.contentView else { return }

        searchField.placeholderString = "搜索文件名（空格分隔多个词，ext: size: dm: -排除）"
        searchField.font = .systemFont(ofSize: 16)
        searchField.delegate = self
        // 关键：NSSearchField 默认会在每次文本变化后发 action，
        // 之前 action 直接绑到"打开选中项"，于是边打字边弹 Finder。
        // sendsWholeSearchString = true 让它只在回车时发 action。
        searchField.sendsWholeSearchString = true
        searchField.sendsSearchStringImmediately = false
        // 不再绑 action：回车统一走 delegate 的 doCommandBy，避免一次回车触发两次
        searchField.target = nil
        searchField.action = nil
        searchField.frame = NSRect(x: 20, y: content.bounds.height - 52, width: content.bounds.width - 40, height: 32)
        searchField.autoresizingMask = [.width, .minYMargin]
        content.addSubview(searchField)

        let scroll = NSScrollView()
        scroll.frame = NSRect(x: 20, y: 56, width: content.bounds.width - 40, height: content.bounds.height - 118)
        scroll.autoresizingMask = [.width, .height]
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false

        table.frame = scroll.bounds
        table.usesAlternatingRowBackgroundColors = true
        table.style = .fullWidth
        table.rowSizeStyle = .custom
        table.rowHeight = 22
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle

        addColumn("name", title: "名称", width: 340)
        addColumn("path", title: "路径", width: 560)
        addColumn("size", title: "大小", width: 90)
        addColumn("date", title: "修改时间", width: 140)

        scroll.documentView = table
        content.addSubview(scroll)

        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.frame = NSRect(x: 22, y: 20, width: content.bounds.width - 44, height: 18)
        statusLabel.autoresizingMask = [.width, .maxYMargin]
        content.addSubview(statusLabel)

        fdaButton.bezelStyle = .inline
        fdaButton.isBordered = false
        fdaButton.font = .systemFont(ofSize: 11)
        fdaButton.contentTintColor = .systemOrange
        fdaButton.target = self
        fdaButton.action = #selector(openFDA)
        fdaButton.frame = NSRect(x: 22, y: 40, width: 260, height: 16)
        fdaButton.autoresizingMask = [.width, .maxYMargin]
        content.addSubview(fdaButton)

        results = ResultsController(table: table)
        results.onOpen = { [weak self] hit in self?.open(hit) }
        results.onReveal = { [weak self] hit in self?.reveal(hit) }
        results.onRevealInFinder = { [weak self] hit in self?.revealInFinder(hit) }

        table.onEnter = { [weak self] in self?.results.openSelected() }
        table.onCommandEnter = { [weak self] in self?.results.revealSelected() }
        table.onEscape = { [weak self] in self?.searchField.stringValue = ""; self?.search(nil) }
        table.onCopyPath = { [weak self] in
            guard let hit = self?.results.selectedHit else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(hit.path, forType: .string)
        }

        refreshStatus()
    }

    private func addColumn(_ id: String, title: String, width: CGFloat) {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
        column.title = title
        column.width = width
        column.minWidth = 60
        table.addTableColumn(column)
    }

    public func focusSearchField() {
        window?.makeFirstResponder(searchField)
    }

    // MARK: - 查询

    public func controlTextDidChange(_ obj: Notification) {
        scheduleSearch()
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        // 输入法正在组字时，回车先交给输入法，别急着打开文件
        if textView.hasMarkedText() { return false }
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)):
            if results.hits.isEmpty {
                search(nil)
            } else if NSApp.currentEvent?.modifierFlags.contains(.command) == true {
                results.revealSelected()
            } else {
                results.openSelected()
            }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            searchField.stringValue = ""
            search(nil)
            return true
        default:
            return false
        }
    }

    private func scheduleSearch() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.search(nil) }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: work)
    }

    @objc public func searchSubmitted() {
        if results.hits.isEmpty {
            search(nil)
        } else {
            results.openSelected()
        }
    }

    private func search(_ sender: Any?) {
        let raw = searchField.stringValue
        querySeq += 1
        let seq = querySeq
        let start = Date()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let hits = raw.isEmpty ? [] : self.engine.search(raw, limit: 500)
            let ms = Date().timeIntervalSince(start) * 1000
            DispatchQueue.main.async {
                guard seq == self.querySeq else { return }
                self.lastQueryMS = ms
                self.results.update(hits)
                self.refreshStatus()
            }
        }
    }

    @objc private func openFDA() {
        FDAStatus.openSettings()
    }

    public func refreshStatus() {
        if Date().timeIntervalSince(lastFDACheck) > 5 {
            lastFDACheck = Date()
            switch FDAStatus.check() {
            case .denied:
                fdaButton.isHidden = false
            case .granted, .unknown:
                fdaButton.isHidden = true
            }
        }
        let status: String
        switch engine.status {
        case .starting:
            status = "正在启动索引…"
        case .scanning:
            status = "索引中 · 已发现 \(Self.grouped(engine.indexedCount)) 条"
        case .ready:
            status = "就绪 · \(Self.grouped(engine.indexedCount)) 条"
        case let .failed(message):
            status = "索引失败：\(message)"
        }
        let hitCount = results?.hits.count ?? 0
        let suffix = lastQueryMS > 0 ? String(format: " · 本次查询 %.1f ms", lastQueryMS) : ""
        statusLabel.stringValue = "\(status) · 命中 \(hitCount)\(suffix)"
    }

    private static func grouped(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    // MARK: - 操作

    private func open(_ hit: Hit) {
        FileOpener.open(hit)
    }

    private func reveal(_ hit: Hit) {
        FileOpener.reveal(hit)
    }

    private func revealInFinder(_ hit: Hit) {
        FileOpener.revealInFinder(hit)
    }
}
