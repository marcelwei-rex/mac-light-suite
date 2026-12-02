import AppKit
import ExplorerCore

@MainActor
protocol BookmarkBarDelegate: AnyObject {
    func bookmarkBar(_ bar: BookmarkBarView, didSelectURL url: URL, openInNewTab: Bool)
    func bookmarkBar(_ bar: BookmarkBarView, didOpenInOtherPane url: URL)
    func bookmarkBar(_ bar: BookmarkBarView, didDropFolderURLs urls: [URL])
}

/// Chrome 式横排书签栏（常驻地址栏下方，支持 ⌘⇧B 切换、点击直达、⌘/中键新标签打开、拖入文件夹收藏）
@MainActor
final class BookmarkBarView: NSView {
    weak var delegate: BookmarkBarDelegate?

    private let scrollView = NSScrollView()
    private let stackView = NSStackView()
    private var isDragHighlighted = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupViews()
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let bg: NSColor = isDark
            ? NSColor(calibratedWhite: 0.21, alpha: 1.0)
            : NSColor(calibratedWhite: 0.99, alpha: 1.0)
        bg.setFill()
        bounds.fill()

        if isDragHighlighted {
            NSColor.controlAccentColor.withAlphaComponent(0.14).setFill()
            bounds.fill()
        }

        let borderColor: NSColor = isDark
            ? NSColor(calibratedWhite: 1.0, alpha: 0.08)
            : NSColor(calibratedWhite: 0.0, alpha: 0.08)
        borderColor.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }

    private func setupViews() {
        scrollView.drawsBackground = false
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        stackView.orientation = .horizontal
        stackView.alignment = .centerY
        stackView.spacing = 4
        stackView.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        stackView.translatesAutoresizingMaskIntoConstraints = false

        let docView = NSView()
        docView.translatesAutoresizingMaskIntoConstraints = false
        docView.addSubview(stackView)

        scrollView.documentView = docView
        addSubview(scrollView)

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            docView.heightAnchor.constraint(equalTo: scrollView.heightAnchor),
            stackView.leadingAnchor.constraint(equalTo: docView.leadingAnchor),
            stackView.trailingAnchor.constraint(equalTo: docView.trailingAnchor),
            stackView.topAnchor.constraint(equalTo: docView.topAnchor),
            stackView.bottomAnchor.constraint(equalTo: docView.bottomAnchor),
        ])

        reloadBookmarks()
    }

    func reloadBookmarks() {
        for view in stackView.arrangedSubviews {
            stackView.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        for item in AppState.shared.bookmarks.items {
            let pill = BookmarkPillButton(item: item)
            pill.onClick = { [weak self] openInNewTab in
                guard let self else { return }
                self.delegate?.bookmarkBar(self, didSelectURL: item.url, openInNewTab: openInNewTab)
            }
            pill.onOpenInOtherPane = { [weak self] in
                guard let self else { return }
                self.delegate?.bookmarkBar(self, didOpenInOtherPane: item.url)
            }
            pill.onRename = { [weak self] in
                self?.promptRename(item: item)
            }
            pill.onRemove = {
                AppState.shared.bookmarks.remove(id: item.id)
                AppState.shared.notifyBookmarksChanged()
            }
            stackView.addArrangedSubview(pill)
        }
    }

    private func promptRename(item: BookmarkItem) {
        let alert = NSAlert()
        alert.messageText = "重命名书签"
        alert.informativeText = item.path
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        input.stringValue = item.title
        alert.accessoryView = input
        alert.window.initialFirstResponder = input
        if alert.runModal() == .alertFirstButtonReturn {
            AppState.shared.bookmarks.rename(id: item.id, to: input.stringValue)
            AppState.shared.notifyBookmarksChanged()
        }
    }

    // MARK: - Drag & Drop folders onto Bookmark Bar

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        isDragHighlighted = true
        needsDisplay = true
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        isDragHighlighted = false
        needsDisplay = true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isDragHighlighted = false
        needsDisplay = true
        let pb = sender.draggingPasteboard
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        guard let urls = pb.readObjects(forClasses: [NSURL.self], options: options) as? [URL], !urls.isEmpty else {
            return false
        }
        let folders = urls.filter { url in
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
        }
        guard !folders.isEmpty else { return false }
        delegate?.bookmarkBar(self, didDropFolderURLs: folders)
        return true
    }
}

@MainActor
private final class BookmarkPillButton: NSButton {
    let item: BookmarkItem
    var onClick: ((Bool) -> Void)?
    var onOpenInOtherPane: (() -> Void)?
    var onRename: (() -> Void)?
    var onRemove: (() -> Void)?
    private var trackingRef: NSTrackingArea?

    init(item: BookmarkItem) {
        self.item = item
        super.init(frame: .zero)
        self.title = " " + item.title
        self.image = AppState.shared.folderIcon(for: item.url, size: 14)
        self.imagePosition = .imageLeading
        self.isBordered = false
        self.wantsLayer = true
        self.layer?.cornerRadius = 6
        self.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        self.contentTintColor = .labelColor
        self.toolTip = "\(item.path)\n点击打开 · ⌘点击或中键在新标签页打开"
        self.target = self
        self.action = #selector(handleClick)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width: min(170, base.width + 12), height: 22)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let ref = trackingRef { removeTrackingArea(ref) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer?.backgroundColor = (isDark ? NSColor(calibratedWhite: 1, alpha: 0.10) : NSColor(calibratedWhite: 0, alpha: 0.065)).cgColor
    }

    override func mouseExited(with event: NSEvent) {
        layer?.backgroundColor = nil
    }

    @objc private func handleClick() {
        let openInNewTab = NSEvent.modifierFlags.contains(.command)
        onClick?(openInNewTab)
    }

    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 {
            onClick?(true)
            return
        }
        super.otherMouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let openNew = NSMenuItem(title: "在新标签页中打开", action: #selector(ctxNewTab), keyEquivalent: "")
        openNew.target = self
        menu.addItem(openNew)

        let openOther = NSMenuItem(title: "在另一侧窗格中打开", action: #selector(ctxOtherPane), keyEquivalent: "")
        openOther.target = self
        menu.addItem(openOther)

        menu.addItem(.separator())

        let rename = NSMenuItem(title: "重命名书签…", action: #selector(ctxRename), keyEquivalent: "")
        rename.target = self
        menu.addItem(rename)

        let reveal = NSMenuItem(title: "在访达中显示", action: #selector(ctxRevealInFinder), keyEquivalent: "")
        reveal.target = self
        menu.addItem(reveal)

        menu.addItem(.separator())

        let remove = NSMenuItem(title: "移除书签", action: #selector(ctxRemove), keyEquivalent: "")
        remove.target = self
        menu.addItem(remove)
        return menu
    }

    @objc private func ctxNewTab() { onClick?(true) }
    @objc private func ctxOtherPane() { onOpenInOtherPane?() }
    @objc private func ctxRename() { onRename?() }
    @objc private func ctxRemove() { onRemove?() }
    @objc private func ctxRevealInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }
}
