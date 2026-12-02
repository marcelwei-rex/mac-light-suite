import AppKit
import ExplorerCore

enum SearchScopeMode: Sendable {
    case currentFolder
    case globalSpotlight
}

@MainActor
protocol NavigationToolbarDelegate: AnyObject {
    func toolbarDidClickBack()
    func toolbarDidClickForward()
    func toolbarDidClickUp()
    func toolbarDidClickRefresh()
    func toolbarDidNavigate(to url: URL)
    func toolbarDidToggleBookmark()
    func toolbarDidChangeSearch(query: String, scope: SearchScopeMode)
    func toolbarDidSubmitSearch(query: String, scope: SearchScopeMode)
    func toolbarDidToggleSplitPane()
    func toolbarDidToggleHiddenFiles()
    func toolbarDidFinishEditingAddress()
}

/// 顶部导航栏：后退/前进/上级/刷新 + Chrome 风格可点击/可编辑面包屑地址栏 + 收藏星标 + 即时快搜 + 双栏/隐藏切换
@MainActor
final class NavigationToolbarView: NSView, NSTextFieldDelegate, NSSearchFieldDelegate {
    weak var delegate: NavigationToolbarDelegate?

    private let backButton = NSButton()
    private let forwardButton = NSButton()
    private let upButton = NSButton()
    private let refreshButton = NSButton()

    private let addressContainer = NSView()
    private let breadcrumbStack = NSStackView()
    private let addressTextField = NSTextField()
    private let starButton = NSButton()

    private let searchContainer = NSView()
    private let searchField = NSSearchField()
    private let scopeButton = NSButton()

    private let splitButton = NSButton()
    private let hiddenButton = NSButton()

    private var currentURL: URL = AppState.defaultStartupDirectory()
    private var isEditingAddress: Bool = false
    private(set) var searchScope: SearchScopeMode = .currentFolder

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupViews()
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

        let borderColor: NSColor = isDark
            ? NSColor(calibratedWhite: 1.0, alpha: 0.08)
            : NSColor(calibratedWhite: 0.0, alpha: 0.08)
        borderColor.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }

    private func setupViews() {
        wantsLayer = true

        configureIconButton(backButton, symbol: "chevron.left", tooltip: "后退 (⌘[)", action: #selector(onBack))
        configureIconButton(forwardButton, symbol: "chevron.right", tooltip: "前进 (⌘])", action: #selector(onForward))
        configureIconButton(upButton, symbol: "arrow.up", tooltip: "上一级目录 (⌘↑ / ⌫)", action: #selector(onUp))
        configureIconButton(refreshButton, symbol: "arrow.clockwise", tooltip: "刷新 (⌘R)", action: #selector(onRefresh))

        // Chrome 风格地址栏胶囊
        addressContainer.wantsLayer = true
        addressContainer.layer?.cornerRadius = 14
        addressContainer.layer?.borderWidth = 1
        addressContainer.translatesAutoresizingMaskIntoConstraints = false
        let clickGesture = NSClickGestureRecognizer(target: self, action: #selector(onAddressCapsuleClicked(_:)))
        addressContainer.addGestureRecognizer(clickGesture)

        breadcrumbStack.orientation = .horizontal
        breadcrumbStack.alignment = .centerY
        breadcrumbStack.spacing = 2
        breadcrumbStack.translatesAutoresizingMaskIntoConstraints = false

        addressTextField.isBordered = false
        addressTextField.drawsBackground = false
        addressTextField.focusRingType = .none
        addressTextField.font = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
        addressTextField.lineBreakMode = .byTruncatingHead
        addressTextField.isHidden = true
        addressTextField.delegate = self
        addressTextField.translatesAutoresizingMaskIntoConstraints = false

        configureIconButton(starButton, symbol: "star", tooltip: "收藏/取消收藏当前目录", action: #selector(onToggleStar))
        starButton.translatesAutoresizingMaskIntoConstraints = false

        addressContainer.addSubview(breadcrumbStack)
        addressContainer.addSubview(addressTextField)
        addressContainer.addSubview(starButton)

        // 搜索胶囊
        searchContainer.wantsLayer = true
        searchContainer.layer?.cornerRadius = 14
        searchContainer.layer?.borderWidth = 1
        searchContainer.translatesAutoresizingMaskIntoConstraints = false

        searchField.placeholderString = "筛选当前目录 (⌘F)"
        searchField.isBordered = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.font = NSFont.systemFont(ofSize: 12.5)
        searchField.sendsWholeSearchString = false
        searchField.sendsSearchStringImmediately = true
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false

        scopeButton.bezelStyle = .inline
        scopeButton.isBordered = false
        scopeButton.wantsLayer = true
        scopeButton.layer?.cornerRadius = 8
        scopeButton.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        scopeButton.title = "当前"
        scopeButton.toolTip = "点击切换「当前目录即时过滤」与「全盘 Spotlight 快搜」"
        scopeButton.target = self
        scopeButton.action = #selector(onToggleScope)
        scopeButton.translatesAutoresizingMaskIntoConstraints = false

        searchContainer.addSubview(searchField)
        searchContainer.addSubview(scopeButton)

        // 右侧仅保留 2 个极简高频按钮：双栏切换 + 隐藏文件开关
        configureIconButton(splitButton, symbol: "rectangle.split.2x1", tooltip: "切换单栏 / 左右双栏 (⌘\\)", action: #selector(onToggleSplit))
        configureIconButton(hiddenButton, symbol: "eye.slash", tooltip: "显示/隐藏点文件 (⌘⇧.)", action: #selector(onToggleHidden))

        for v in [backButton, forwardButton, upButton, refreshButton, addressContainer, searchContainer, splitButton, hiddenButton] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }

        NSLayoutConstraint.activate([
            backButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            backButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            backButton.widthAnchor.constraint(equalToConstant: 26),
            backButton.heightAnchor.constraint(equalToConstant: 26),

            forwardButton.leadingAnchor.constraint(equalTo: backButton.trailingAnchor, constant: 2),
            forwardButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            forwardButton.widthAnchor.constraint(equalToConstant: 26),
            forwardButton.heightAnchor.constraint(equalToConstant: 26),

            upButton.leadingAnchor.constraint(equalTo: forwardButton.trailingAnchor, constant: 2),
            upButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            upButton.widthAnchor.constraint(equalToConstant: 26),
            upButton.heightAnchor.constraint(equalToConstant: 26),

            refreshButton.leadingAnchor.constraint(equalTo: upButton.trailingAnchor, constant: 2),
            refreshButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            refreshButton.widthAnchor.constraint(equalToConstant: 26),
            refreshButton.heightAnchor.constraint(equalToConstant: 26),

            addressContainer.leadingAnchor.constraint(equalTo: refreshButton.trailingAnchor, constant: 8),
            addressContainer.centerYAnchor.constraint(equalTo: centerYAnchor),
            addressContainer.heightAnchor.constraint(equalToConstant: 28),
            addressContainer.trailingAnchor.constraint(equalTo: searchContainer.leadingAnchor, constant: -8),

            breadcrumbStack.leadingAnchor.constraint(equalTo: addressContainer.leadingAnchor, constant: 10),
            breadcrumbStack.centerYAnchor.constraint(equalTo: addressContainer.centerYAnchor),
            breadcrumbStack.trailingAnchor.constraint(lessThanOrEqualTo: starButton.leadingAnchor, constant: -6),

            addressTextField.leadingAnchor.constraint(equalTo: addressContainer.leadingAnchor, constant: 12),
            addressTextField.centerYAnchor.constraint(equalTo: addressContainer.centerYAnchor),
            addressTextField.trailingAnchor.constraint(equalTo: starButton.leadingAnchor, constant: -6),

            starButton.trailingAnchor.constraint(equalTo: addressContainer.trailingAnchor, constant: -4),
            starButton.centerYAnchor.constraint(equalTo: addressContainer.centerYAnchor),
            starButton.widthAnchor.constraint(equalToConstant: 24),
            starButton.heightAnchor.constraint(equalToConstant: 24),

            searchContainer.widthAnchor.constraint(equalToConstant: 218),
            searchContainer.centerYAnchor.constraint(equalTo: centerYAnchor),
            searchContainer.heightAnchor.constraint(equalToConstant: 28),
            searchContainer.trailingAnchor.constraint(equalTo: splitButton.leadingAnchor, constant: -8),

            searchField.leadingAnchor.constraint(equalTo: searchContainer.leadingAnchor, constant: 8),
            searchField.centerYAnchor.constraint(equalTo: searchContainer.centerYAnchor),
            searchField.trailingAnchor.constraint(equalTo: scopeButton.leadingAnchor, constant: -4),

            scopeButton.trailingAnchor.constraint(equalTo: searchContainer.trailingAnchor, constant: -4),
            scopeButton.centerYAnchor.constraint(equalTo: searchContainer.centerYAnchor),
            scopeButton.widthAnchor.constraint(equalToConstant: 36),
            scopeButton.heightAnchor.constraint(equalToConstant: 20),

            splitButton.trailingAnchor.constraint(equalTo: hiddenButton.leadingAnchor, constant: -4),
            splitButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            splitButton.widthAnchor.constraint(equalToConstant: 28),
            splitButton.heightAnchor.constraint(equalToConstant: 26),

            hiddenButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            hiddenButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            hiddenButton.widthAnchor.constraint(equalToConstant: 28),
            hiddenButton.heightAnchor.constraint(equalToConstant: 26),
        ])

        refreshAppearanceColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearanceColors()
    }

    private func refreshAppearanceColors() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let capsuleBg = isDark
            ? NSColor(calibratedWhite: 0.14, alpha: 1.0).cgColor
            : NSColor(calibratedRed: 0.94, green: 0.95, blue: 0.97, alpha: 1.0).cgColor
        let capsuleBorder = isEditingAddress
            ? NSColor.controlAccentColor.cgColor
            : (isDark ? NSColor(calibratedWhite: 1.0, alpha: 0.10).cgColor : NSColor(calibratedWhite: 0.0, alpha: 0.08).cgColor)

        addressContainer.layer?.backgroundColor = capsuleBg
        addressContainer.layer?.borderColor = capsuleBorder
        addressContainer.layer?.borderWidth = isEditingAddress ? 1.5 : 1.0

        searchContainer.layer?.backgroundColor = capsuleBg
        searchContainer.layer?.borderColor = isDark
            ? NSColor(calibratedWhite: 1.0, alpha: 0.10).cgColor
            : NSColor(calibratedWhite: 0.0, alpha: 0.08).cgColor

        scopeButton.layer?.backgroundColor = (searchScope == .globalSpotlight)
            ? NSColor.controlAccentColor.withAlphaComponent(0.22).cgColor
            : (isDark ? NSColor(calibratedWhite: 1.0, alpha: 0.09).cgColor : NSColor(calibratedWhite: 0.0, alpha: 0.07).cgColor)
        scopeButton.contentTintColor = (searchScope == .globalSpotlight) ? .controlAccentColor : .secondaryLabelColor
    }

    private func configureIconButton(_ btn: NSButton, symbol: String, tooltip: String, action: Selector) {
        btn.bezelStyle = .texturedRounded
        btn.isBordered = false
        btn.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)
        btn.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        btn.contentTintColor = .secondaryLabelColor
        btn.toolTip = tooltip
        btn.target = self
        btn.action = action
    }

    // MARK: - Public Updates

    func update(
        url: URL,
        canGoBack: Bool,
        canGoForward: Bool,
        canGoUp: Bool,
        isBookmarked: Bool,
        isSplit: Bool,
        showHidden: Bool,
        searchQuery: String
    ) {
        currentURL = url.standardizedFileURL
        backButton.isEnabled = canGoBack
        forwardButton.isEnabled = canGoForward
        upButton.isEnabled = canGoUp

        starButton.image = NSImage(systemSymbolName: isBookmarked ? "star.fill" : "star", accessibilityDescription: "收藏")
        starButton.contentTintColor = isBookmarked ? NSColor.systemOrange : NSColor.secondaryLabelColor

        splitButton.contentTintColor = isSplit ? .controlAccentColor : .secondaryLabelColor
        hiddenButton.image = NSImage(systemSymbolName: showHidden ? "eye" : "eye.slash", accessibilityDescription: "隐藏文件")
        hiddenButton.contentTintColor = showHidden ? .controlAccentColor : .secondaryLabelColor

        if !isEditingAddress {
            rebuildBreadcrumbs(for: currentURL)
        }
        if searchField.stringValue != searchQuery {
            searchField.stringValue = searchQuery
        }
    }

    func focusAddressBar() {
        enterAddressEditMode()
    }

    func focusSearchBar(scope: SearchScopeMode? = nil) {
        if let scope, scope != searchScope {
            searchScope = scope
            updateScopeUI()
        }
        window?.makeFirstResponder(searchField)
        searchField.selectText(nil)
    }

    func clearSearchField() {
        searchField.stringValue = ""
    }

    // MARK: - Breadcrumbs & Edit Mode

    private func rebuildBreadcrumbs(for url: URL) {
        for view in breadcrumbStack.arrangedSubviews {
            breadcrumbStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        let segments = NavigationHistory.breadcrumbSegments(for: url)
        let displaySegments = segments.count > 6 ? Array(segments.suffix(6)) : segments
        if segments.count > 6 {
            let ellipsis = NSTextField(labelWithString: "…")
            ellipsis.font = NSFont.systemFont(ofSize: 12)
            ellipsis.textColor = .tertiaryLabelColor
            breadcrumbStack.addArrangedSubview(ellipsis)
        }

        for (offset, seg) in displaySegments.enumerated() {
            if offset > 0 {
                let sep = NSTextField(labelWithString: "›")
                sep.font = NSFont.systemFont(ofSize: 12, weight: .regular)
                sep.textColor = .tertiaryLabelColor
                breadcrumbStack.addArrangedSubview(sep)
            }
            let btn = BreadcrumbSegmentButton(title: seg.title, targetURL: seg.url, isLast: offset == displaySegments.count - 1)
            btn.target = self
            btn.action = #selector(onBreadcrumbClicked(_:))
            breadcrumbStack.addArrangedSubview(btn)
        }
    }

    private func enterAddressEditMode() {
        isEditingAddress = true
        breadcrumbStack.isHidden = true
        addressTextField.isHidden = false
        addressTextField.stringValue = currentURL.path
        refreshAppearanceColors()
        window?.makeFirstResponder(addressTextField)
        addressTextField.selectText(nil)
    }

    private func exitAddressEditMode(restoreFocus: Bool) {
        isEditingAddress = false
        addressTextField.isHidden = true
        breadcrumbStack.isHidden = false
        rebuildBreadcrumbs(for: currentURL)
        refreshAppearanceColors()
        if restoreFocus {
            delegate?.toolbarDidFinishEditingAddress()
        }
    }

    // MARK: - Actions

    @objc private func onBack() { delegate?.toolbarDidClickBack() }
    @objc private func onForward() { delegate?.toolbarDidClickForward() }
    @objc private func onUp() { delegate?.toolbarDidClickUp() }
    @objc private func onRefresh() { delegate?.toolbarDidClickRefresh() }
    @objc private func onToggleStar() { delegate?.toolbarDidToggleBookmark() }
    @objc private func onToggleSplit() { delegate?.toolbarDidToggleSplitPane() }
    @objc private func onToggleHidden() { delegate?.toolbarDidToggleHiddenFiles() }

    @objc private func onToggleScope() {
        searchScope = (searchScope == .currentFolder) ? .globalSpotlight : .currentFolder
        updateScopeUI()
        delegate?.toolbarDidChangeSearch(query: searchField.stringValue, scope: searchScope)
    }

    private func updateScopeUI() {
        scopeButton.title = (searchScope == .currentFolder) ? "当前" : "全盘"
        searchField.placeholderString = (searchScope == .currentFolder) ? "筛选当前目录 (⌘F)" : "全盘快搜 (Spotlight)"
        refreshAppearanceColors()
    }

    @objc private func onBreadcrumbClicked(_ sender: BreadcrumbSegmentButton) {
        delegate?.toolbarDidNavigate(to: sender.targetURL)
    }

    @objc private func onAddressCapsuleClicked(_ gesture: NSClickGestureRecognizer) {
        let pt = gesture.location(in: addressContainer)
        // 如果点在星标或某个面包屑按钮上，不切编辑态
        if starButton.frame.contains(pt) { return }
        if !isEditingAddress {
            for view in breadcrumbStack.arrangedSubviews {
                let frameInContainer = breadcrumbStack.convert(view.frame, to: addressContainer)
                if frameInContainer.contains(pt), view is BreadcrumbSegmentButton {
                    return
                }
            }
            enterAddressEditMode()
        }
    }

    // MARK: - NSTextFieldDelegate (Address Bar + Search Field)

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        if field === searchField {
            delegate?.toolbarDidChangeSearch(query: searchField.stringValue, scope: searchScope)
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        if field === addressTextField, isEditingAddress {
            exitAddressEditMode(restoreFocus: false)
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if control === addressTextField {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                let raw = addressTextField.stringValue
                if let resolved = NavigationHistory.resolveUserPath(raw, relativeTo: currentURL) {
                    var isDir: ObjCBool = false
                    if FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDir) {
                        if isDir.boolValue {
                            exitAddressEditMode(restoreFocus: true)
                            delegate?.toolbarDidNavigate(to: resolved)
                        } else {
                            exitAddressEditMode(restoreFocus: true)
                            delegate?.toolbarDidNavigate(to: resolved.deletingLastPathComponent())
                        }
                        return true
                    } else {
                        NSSound.beep()
                        return true
                    }
                }
                NSSound.beep()
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                exitAddressEditMode(restoreFocus: true)
                return true
            }
            if commandSelector == #selector(NSResponder.insertTab(_:)) {
                autocompleteAddressPath()
                return true
            }
        } else if control === searchField {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                delegate?.toolbarDidSubmitSearch(query: searchField.stringValue, scope: searchScope)
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                searchField.stringValue = ""
                delegate?.toolbarDidChangeSearch(query: "", scope: searchScope)
                delegate?.toolbarDidFinishEditingAddress()
                return true
            }
        }
        return false
    }

    private func autocompleteAddressPath() {
        let raw = addressTextField.stringValue
        let expanded = (raw as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else { return }
        let url = URL(fileURLWithPath: expanded)
        let parentDir: URL
        let prefix: String
        if expanded.hasSuffix("/") {
            parentDir = url
            prefix = ""
        } else {
            parentDir = url.deletingLastPathComponent()
            prefix = url.lastPathComponent.lowercased()
        }
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: parentDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let matchingDirs = children.filter { child in
            let isDir = (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard isDir else { return false }
            return prefix.isEmpty || child.lastPathComponent.lowercased().hasPrefix(prefix)
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

        if let first = matchingDirs.first {
            addressTextField.stringValue = first.path + "/"
            addressTextField.currentEditor()?.selectedRange = NSRange(location: addressTextField.stringValue.count, length: 0)
        }
    }
}

@MainActor
private final class BreadcrumbSegmentButton: NSButton {
    let targetURL: URL
    private let isLast: Bool
    private var isHovered = false
    private var trackingRef: NSTrackingArea?

    init(title: String, targetURL: URL, isLast: Bool) {
        self.targetURL = targetURL
        self.isLast = isLast
        super.init(frame: .zero)
        self.title = title
        self.isBordered = false
        self.wantsLayer = true
        self.layer?.cornerRadius = 5
        self.font = NSFont.systemFont(ofSize: 12.5, weight: isLast ? .medium : .regular)
        self.contentTintColor = isLast ? .labelColor : .secondaryLabelColor
        self.lineBreakMode = .byTruncatingMiddle
        self.setContentCompressionResistancePriority(isLast ? .defaultHigh : .defaultLow, for: .horizontal)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width: min(160, base.width + 8), height: 20)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let ref = trackingRef { removeTrackingArea(ref) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer?.backgroundColor = (isDark ? NSColor(calibratedWhite: 1, alpha: 0.10) : NSColor(calibratedWhite: 0, alpha: 0.07)).cgColor
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        layer?.backgroundColor = nil
    }
}
