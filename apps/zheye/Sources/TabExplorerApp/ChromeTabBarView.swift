import AppKit
import ExplorerCore

@MainActor
protocol ChromeTabBarDelegate: AnyObject {
    func tabBarDidClickNewTab(_ tabBar: ChromeTabBarView)
    func tabBar(_ tabBar: ChromeTabBarView, didSelectTabAt index: Int)
    func tabBar(_ tabBar: ChromeTabBarView, didCloseTabAt index: Int)
    func tabBar(_ tabBar: ChromeTabBarView, didDuplicateTabAt index: Int)
    func tabBar(_ tabBar: ChromeTabBarView, didCloseOtherTabsExcept index: Int)
    func tabBar(_ tabBar: ChromeTabBarView, didCloseTabsToRightOf index: Int)
    func tabBarDidRequestReopenClosedTab(_ tabBar: ChromeTabBarView)
    func tabBar(_ tabBar: ChromeTabBarView, didMoveTabFrom source: Int, to destination: Int)
    func tabBar(_ tabBar: ChromeTabBarView, didDetachTabAt index: Int, screenPoint: NSPoint)
    func tabBar(_ tabBar: ChromeTabBarView, didMergeTabFrom sourceWindow: BrowserWindowController, sourceIndex: Int, into targetIndex: Int)
    func tabBar(_ tabBar: ChromeTabBarView, didDropFileURLs urls: [URL], onTabAt index: Int?, optionHeld: Bool)
    func tabBarCanReopenClosedTab(_ tabBar: ChromeTabBarView) -> Bool
}

struct ChromeTabDisplayItem {
    let id: UUID
    let title: String
    let folderURL: URL
    let isSplit: Bool
}

/// 顶部常显的 Chrome 风格标签栏：
/// - 单标签也始终显示
/// - 最左侧紧邻红绿灯处固定「+」按钮（点击复制当前目录开新标签）
/// - 支持水平拖动重排、垂直拖出成独立窗口、拖入另一窗口标签栏合并、中键关闭、文件拖放
@MainActor
final class ChromeTabBarView: NSView {
    weak var delegate: ChromeTabBarDelegate?
    weak var ownerWindowController: BrowserWindowController?

    private(set) var items: [ChromeTabDisplayItem] = []
    private(set) var selectedIndex: Int = 0

    // 布局常量
    private let trafficLightLeading: CGFloat = 76
    private let plusButtonSize: CGFloat = 26
    private let plusTrailingGap: CGFloat = 8
    private let tabTopInset: CGFloat = 6
    private let minTabWidth: CGFloat = 92
    private let maxTabWidth: CGFloat = 210
    private let tabSpacing: CGFloat = 2

    // 交互状态
    private var hoveredTabIndex: Int?
    private var hoveredCloseIndex: Int?
    private var hoveredPlusButton: Bool = false
    private var dropHighlightTabIndex: Int?
    private var dropHighlightOnPlus: Bool = false
    var externalInsertIndex: Int? {
        didSet {
            if externalInsertIndex != oldValue { needsDisplay = true }
        }
    }

    // 拖拽状态
    private var dragCandidateIndex: Int?
    private var dragStartWindowPoint: NSPoint = .zero
    private var draggingTabIndex: Int?
    private var dragCurrentWindowX: CGFloat = 0
    private var dragOffsetInTab: CGFloat = 0
    private var isTornOutPreview: Bool = false
    private weak var highlightedTargetTabBar: ChromeTabBarView?

    private var trackingAreaRef: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(items: [ChromeTabDisplayItem], selectedIndex: Int) {
        self.items = items
        self.selectedIndex = min(max(0, selectedIndex), max(0, items.count - 1))
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    // MARK: - Geometry

    private var tabsOriginX: CGFloat {
        trafficLightLeading
    }

    private var tabWidth: CGFloat {
        guard !items.isEmpty else { return maxTabWidth }
        let rightReserve = plusTrailingGap + plusButtonSize + 14
        let available = max(120, bounds.width - tabsOriginX - rightReserve)
        let totalSpacing = CGFloat(max(0, items.count - 1)) * tabSpacing
        let raw = floor((available - totalSpacing) / CGFloat(items.count))
        return min(maxTabWidth, max(minTabWidth, raw))
    }

    func tabRect(at index: Int) -> NSRect {
        let w = tabWidth
        let x = tabsOriginX + CGFloat(index) * (w + tabSpacing)
        return NSRect(x: x, y: tabTopInset, width: w, height: bounds.height - tabTopInset)
    }

    private var plusButtonRect: NSRect {
        let lastMaxX = items.isEmpty ? tabsOriginX : tabRect(at: items.count - 1).maxX
        let x = min(lastMaxX + plusTrailingGap, bounds.width - plusButtonSize - 10)
        let y = tabTopInset + floor((bounds.height - tabTopInset - plusButtonSize) / 2)
        return NSRect(x: x, y: y, width: plusButtonSize, height: plusButtonSize)
    }

    private func closeButtonRect(for tabRect: NSRect) -> NSRect {
        let size: CGFloat = 16
        return NSRect(
            x: tabRect.maxX - size - 8,
            y: tabRect.minY + floor((tabRect.height - size) / 2),
            width: size,
            height: size
        )
    }

    private func hitTestTab(at point: NSPoint) -> Int? {
        for idx in items.indices {
            if tabRect(at: idx).contains(point) {
                return idx
            }
        }
        return nil
    }

    func insertionIndex(forWindowPoint point: NSPoint) -> Int {
        guard !items.isEmpty else { return 0 }
        for idx in items.indices {
            let rect = tabRect(at: idx)
            if point.x < rect.midX {
                return idx
            }
        }
        return items.count
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua

        // Chrome 风格顶栏底色（比工具栏略深一层）
        let stripBg: NSColor = isDark
            ? NSColor(calibratedWhite: 0.13, alpha: 1.0)
            : NSColor(calibratedRed: 0.87, green: 0.89, blue: 0.92, alpha: 1.0)
        stripBg.setFill()
        bounds.fill()

        // 底部细分割线（激活标签下方会盖住它，形成 Chrome 无缝衔接）
        let borderColor: NSColor = isDark
            ? NSColor(calibratedWhite: 1.0, alpha: 0.08)
            : NSColor(calibratedWhite: 0.0, alpha: 0.10)
        borderColor.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()

        // 1. 先画所有非激活标签（拖拽中的跳过，最后画在最上层）
        for idx in items.indices {
            if idx == selectedIndex || idx == draggingTabIndex { continue }
            drawTab(at: idx, rect: tabRect(at: idx), isActive: false, isDark: isDark)
        }

        // 2. 画激活标签（如果未在拖拽）
        if items.indices.contains(selectedIndex), selectedIndex != draggingTabIndex {
            drawTab(at: selectedIndex, rect: tabRect(at: selectedIndex), isActive: true, isDark: isDark)
        }

        // 3. 紧跟在最后一个标签右侧的 Chrome 风格「+」按钮
        drawPlusButton(isDark: isDark)

        // 4. 如果正在本栏内水平拖拽某个标签，浮在最顶层绘制
        if let dragIdx = draggingTabIndex, items.indices.contains(dragIdx), !isTornOutPreview {
            var rect = tabRect(at: dragIdx)
            let minX = tabsOriginX
            let maxX = max(minX, bounds.width - plusButtonSize - 18 - rect.width)
            rect.origin.x = min(max(dragCurrentWindowX - dragOffsetInTab, minX), maxX)
            drawTab(at: dragIdx, rect: rect, isActive: dragIdx == selectedIndex, isDark: isDark, elevated: true)
        }

        // 5. 如果有其他窗口的标签正拖到本栏上方，画一条醒目的插入光标线
        if let insertIdx = externalInsertIndex {
            let lineX: CGFloat
            if insertIdx <= 0 || items.isEmpty {
                lineX = tabsOriginX - 2
            } else if insertIdx >= items.count {
                lineX = tabRect(at: items.count - 1).maxX + 2
            } else {
                lineX = tabRect(at: insertIdx).minX - 1
            }
            NSColor.controlAccentColor.setFill()
            NSBezierPath(roundedRect: NSRect(x: lineX - 1.5, y: tabTopInset + 2, width: 3, height: bounds.height - tabTopInset - 4), xRadius: 1.5, yRadius: 1.5).fill()
        }
    }

    private func drawPlusButton(isDark: Bool) {
        let rect = plusButtonRect
        if hoveredPlusButton || dropHighlightOnPlus {
            let bg = dropHighlightOnPlus
                ? NSColor.controlAccentColor.withAlphaComponent(0.28)
                : (isDark ? NSColor(calibratedWhite: 1.0, alpha: 0.14) : NSColor(calibratedWhite: 0.0, alpha: 0.09))
            bg.setFill()
            NSBezierPath(ovalIn: rect).fill()
        }

        let iconColor: NSColor = isDark
            ? NSColor(calibratedWhite: 0.88, alpha: 1.0)
            : NSColor(calibratedWhite: 0.25, alpha: 1.0)
        iconColor.setFill()
        let barLen: CGFloat = 11
        let barThick: CGFloat = 1.6
        NSBezierPath(
            roundedRect: NSRect(x: rect.midX - barLen / 2, y: rect.midY - barThick / 2, width: barLen, height: barThick),
            xRadius: 0.8, yRadius: 0.8
        ).fill()
        NSBezierPath(
            roundedRect: NSRect(x: rect.midX - barThick / 2, y: rect.midY - barLen / 2, width: barThick, height: barLen),
            xRadius: 0.8, yRadius: 0.8
        ).fill()
    }

    private func drawTab(at index: Int, rect: NSRect, isActive: Bool, isDark: Bool, elevated: Bool = false) {
        let item = items[index]
        let isHovered = (hoveredTabIndex == index)
        let isDropTarget = (dropHighlightTabIndex == index)

        if isActive {
            let activeBg: NSColor = isDark
                ? NSColor(calibratedWhite: 0.21, alpha: 1.0)
                : NSColor(calibratedWhite: 0.99, alpha: 1.0)
            let path = topRoundedPath(rect: rect, radius: 9)
            if elevated {
                NSGraphicsContext.saveGraphicsState()
                let shadow = NSShadow()
                shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
                shadow.shadowBlurRadius = 6
                shadow.shadowOffset = NSSize(width: 0, height: -2)
                shadow.set()
                activeBg.setFill()
                path.fill()
                NSGraphicsContext.restoreGraphicsState()
            } else {
                activeBg.setFill()
                path.fill()
            }
            // 激活标签顶部轻描边
            let strokeColor: NSColor = isDark
                ? NSColor(calibratedWhite: 1.0, alpha: 0.08)
                : NSColor(calibratedWhite: 0.0, alpha: 0.08)
            strokeColor.setStroke()
            path.lineWidth = 0.5
            path.stroke()
        } else if isDropTarget {
            let pill = NSRect(x: rect.minX + 2, y: rect.minY + 2, width: rect.width - 4, height: rect.height - 5)
            NSColor.controlAccentColor.withAlphaComponent(0.22).setFill()
            NSBezierPath(roundedRect: pill, xRadius: 7, yRadius: 7).fill()
        } else if isHovered {
            let pill = NSRect(x: rect.minX + 2, y: rect.minY + 2, width: rect.width - 4, height: rect.height - 5)
            let hoverBg: NSColor = isDark
                ? NSColor(calibratedWhite: 1.0, alpha: 0.08)
                : NSColor(calibratedWhite: 1.0, alpha: 0.52)
            hoverBg.setFill()
            NSBezierPath(roundedRect: pill, xRadius: 7, yRadius: 7).fill()
        }

        // 非激活标签之间的 Chrome 细竖线分隔符
        let nextIsSelected = (index + 1 == selectedIndex)
        let nextIsHovered = (hoveredTabIndex == index + 1)
        if !isActive && !isHovered && !nextIsSelected && !nextIsHovered && index + 1 < items.count {
            let sepColor: NSColor = isDark
                ? NSColor(calibratedWhite: 1.0, alpha: 0.14)
                : NSColor(calibratedWhite: 0.0, alpha: 0.15)
            sepColor.setFill()
            NSRect(x: rect.maxX + 0.5, y: rect.minY + 8, width: 1, height: rect.height - 16).fill()
        }

        // 文件夹图标
        let iconSize: CGFloat = 15
        let iconRect = NSRect(
            x: rect.minX + 10,
            y: rect.minY + floor((rect.height - iconSize) / 2),
            width: iconSize,
            height: iconSize
        )
        let folderIcon = AppState.shared.folderIcon(for: item.folderURL, size: iconSize)
        folderIcon.draw(in: iconRect)

        // 关闭按钮
        let showClose = isActive || isHovered
        let closeRect = closeButtonRect(for: rect)
        if showClose {
            if hoveredCloseIndex == index {
                let circleBg: NSColor = isDark
                    ? NSColor(calibratedWhite: 1.0, alpha: 0.18)
                    : NSColor(calibratedWhite: 0.0, alpha: 0.10)
                circleBg.setFill()
                NSBezierPath(ovalIn: closeRect).fill()
            }
            let xColor: NSColor = isDark
                ? NSColor(calibratedWhite: 0.80, alpha: 1.0)
                : NSColor(calibratedWhite: 0.35, alpha: 1.0)
            xColor.setStroke()
            let xPath = NSBezierPath()
            xPath.lineWidth = 1.35
            xPath.lineCapStyle = .round
            let pad: CGFloat = 4.5
            xPath.move(to: NSPoint(x: closeRect.minX + pad, y: closeRect.minY + pad))
            xPath.line(to: NSPoint(x: closeRect.maxX - pad, y: closeRect.maxY - pad))
            xPath.move(to: NSPoint(x: closeRect.maxX - pad, y: closeRect.minY + pad))
            xPath.line(to: NSPoint(x: closeRect.minX + pad, y: closeRect.maxY - pad))
            xPath.stroke()
        }

        // 标签标题（双栏时带小标识）
        let displayTitle = item.isSplit ? "\(item.title) ◫" : item.title
        let titleLeft = iconRect.maxX + 6
        let titleRight = showClose ? (closeRect.minX - 4) : (rect.maxX - 10)
        let titleWidth = max(16, titleRight - titleLeft)
        let titleColor: NSColor = isActive
            ? .labelColor
            : (isDark ? NSColor(calibratedWhite: 0.78, alpha: 1.0) : NSColor(calibratedWhite: 0.25, alpha: 1.0))

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12.5, weight: isActive ? .medium : .regular),
            .foregroundColor: titleColor,
            .paragraphStyle: paragraph,
        ]
        let attrTitle = NSAttributedString(string: displayTitle, attributes: attrs)
        let textHeight = attrTitle.size().height
        let textRect = NSRect(
            x: titleLeft,
            y: rect.minY + floor((rect.height - textHeight) / 2),
            width: titleWidth,
            height: textHeight
        )
        attrTitle.draw(in: textRect)
    }

    private func topRoundedPath(rect: NSRect, radius: CGFloat) -> NSBezierPath {
        // flipped coordinates: minY is top, maxY is bottom
        let path = NSBezierPath()
        let r = min(radius, rect.width / 2, rect.height / 2)
        path.move(to: NSPoint(x: rect.minX, y: rect.maxY))
        path.line(to: NSPoint(x: rect.minX, y: rect.minY + r))
        path.appendArc(from: NSPoint(x: rect.minX, y: rect.minY), to: NSPoint(x: rect.minX + r, y: rect.minY), radius: r)
        path.line(to: NSPoint(x: rect.maxX - r, y: rect.minY))
        path.appendArc(from: NSPoint(x: rect.maxX, y: rect.minY), to: NSPoint(x: rect.maxX, y: rect.minY + r), radius: r)
        path.line(to: NSPoint(x: rect.maxX, y: rect.maxY))
        path.close()
        return path
    }

    // MARK: - Mouse & Drag Handling

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let newPlus = plusButtonRect.contains(p)
        let newTab = hitTestTab(at: p)
        var newClose: Int?
        if let idx = newTab {
            let closeRect = closeButtonRect(for: tabRect(at: idx))
            if closeRect.contains(p) {
                newClose = idx
            }
        }
        if newPlus != hoveredPlusButton || newTab != hoveredTabIndex || newClose != hoveredCloseIndex {
            hoveredPlusButton = newPlus
            hoveredTabIndex = newTab
            hoveredCloseIndex = newClose
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        hoveredPlusButton = false
        hoveredTabIndex = nil
        hoveredCloseIndex = nil
        needsDisplay = true
    }

    override func otherMouseDown(with event: NSEvent) {
        // 中键点击关闭标签（Chrome 经典习惯）
        if event.buttonNumber == 2 {
            let p = convert(event.locationInWindow, from: nil)
            if let idx = hitTestTab(at: p) {
                delegate?.tabBar(self, didCloseTabAt: idx)
            }
            return
        }
        super.otherMouseDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)

        // 1. 点击最左侧「+」按钮 -> 复制当前目录开新标签
        if plusButtonRect.contains(p) {
            delegate?.tabBarDidClickNewTab(self)
            return
        }

        // 2. 点击标签或其关闭按钮
        if let idx = hitTestTab(at: p) {
            let rect = tabRect(at: idx)
            if (idx == selectedIndex || hoveredTabIndex == idx), closeButtonRect(for: rect).contains(p) {
                delegate?.tabBar(self, didCloseTabAt: idx)
                return
            }
            delegate?.tabBar(self, didSelectTabAt: idx)
            dragCandidateIndex = idx
            dragStartWindowPoint = p
            dragOffsetInTab = p.x - rect.minX
            dragCurrentWindowX = p.x
            return
        }

        // 3. 点击空白标题栏区域：双击最大化，拖动移动窗口
        if event.clickCount == 2 {
            window?.performZoom(nil)
        } else {
            window?.performDrag(with: event)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let candidate = dragCandidateIndex else { return }
        let p = convert(event.locationInWindow, from: nil)
        let dx = abs(p.x - dragStartWindowPoint.x)
        let dy = abs(p.y - dragStartWindowPoint.y)

        if draggingTabIndex == nil {
            guard dx > 5 || dy > 5 else { return }
            draggingTabIndex = candidate
        }

        guard let dragIdx = draggingTabIndex else { return }
        dragCurrentWindowX = p.x

        // 垂直拖离标签栏超过 36pt：进入「拖出成独立窗口 / 合并到其他窗口」模式
        let verticalDistance = (p.y < -28) ? (-p.y) : max(0, p.y - bounds.height)
        if verticalDistance > 36 {
            isTornOutPreview = true
            let screenPt = NSEvent.mouseLocation
            updateExternalDropTarget(at: screenPt)
            needsDisplay = true
            return
        } else {
            clearExternalDropTarget()
            isTornOutPreview = false
        }

        // 本栏内实时重排
        let targetIdx = min(max(0, Int(floor((p.x - tabsOriginX) / (tabWidth + tabSpacing)))), items.count - 1)
        if targetIdx != dragIdx {
            delegate?.tabBar(self, didMoveTabFrom: dragIdx, to: targetIdx)
            draggingTabIndex = targetIdx
            dragCandidateIndex = targetIdx
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            clearExternalDropTarget()
            dragCandidateIndex = nil
            draggingTabIndex = nil
            isTornOutPreview = false
            needsDisplay = true
        }

        guard let dragIdx = draggingTabIndex, isTornOutPreview else { return }
        let screenPt = NSEvent.mouseLocation

        // 检查是否落在了另一个 TabExplorer 窗口的标签栏上 -> 拖回合并！
        if let targetBar = highlightedTargetTabBar,
           let targetWindow = targetBar.window,
           let sourceWC = ownerWindowController,
           targetBar !== self {
            let winPt = targetWindow.convertPoint(fromScreen: screenPt)
            let barPt = targetBar.convert(winPt, from: nil)
            let insertIdx = targetBar.insertionIndex(forWindowPoint: barPt)
            targetBar.delegate?.tabBar(targetBar, didMergeTabFrom: sourceWC, sourceIndex: dragIdx, into: insertIdx)
            return
        }

        // 否则（且当前窗口有 ≥ 2 个标签），直接撕离成新的独立窗口
        if items.count > 1 {
            delegate?.tabBar(self, didDetachTabAt: dragIdx, screenPoint: screenPt)
        }
    }

    private func updateExternalDropTarget(at screenPoint: NSPoint) {
        let hitBar = WindowManager.shared.findTabBar(at: screenPoint, excluding: self)
        if hitBar !== highlightedTargetTabBar {
            highlightedTargetTabBar?.externalInsertIndex = nil
            highlightedTargetTabBar = hitBar
        }
        if let bar = hitBar, let win = bar.window {
            let winPt = win.convertPoint(fromScreen: screenPoint)
            let barPt = bar.convert(winPt, from: nil)
            bar.externalInsertIndex = bar.insertionIndex(forWindowPoint: barPt)
        }
    }

    private func clearExternalDropTarget() {
        highlightedTargetTabBar?.externalInsertIndex = nil
        highlightedTargetTabBar = nil
    }

    // MARK: - Context Menu

    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        let menu = NSMenu()
        if let idx = hitTestTab(at: p) {
            let dup = NSMenuItem(title: "复制标签页", action: #selector(ctxDuplicateTab(_:)), keyEquivalent: "")
            dup.target = self
            dup.tag = idx
            menu.addItem(dup)

            if items.count > 1 {
                let detach = NSMenuItem(title: "移至新窗口", action: #selector(ctxDetachTab(_:)), keyEquivalent: "")
                detach.target = self
                detach.tag = idx
                menu.addItem(detach)
            }

            menu.addItem(.separator())

            let close = NSMenuItem(title: "关闭标签页", action: #selector(ctxCloseTab(_:)), keyEquivalent: "")
            close.target = self
            close.tag = idx
            menu.addItem(close)

            if items.count > 1 {
                let closeOthers = NSMenuItem(title: "关闭其他标签页", action: #selector(ctxCloseOtherTabs(_:)), keyEquivalent: "")
                closeOthers.target = self
                closeOthers.tag = idx
                menu.addItem(closeOthers)
            }

            if idx + 1 < items.count {
                let closeRight = NSMenuItem(title: "关闭右侧标签页", action: #selector(ctxCloseRightTabs(_:)), keyEquivalent: "")
                closeRight.target = self
                closeRight.tag = idx
                menu.addItem(closeRight)
            }
            menu.addItem(.separator())
        }

        let reopen = NSMenuItem(title: "重新打开关闭的标签页", action: #selector(ctxReopenClosed(_:)), keyEquivalent: "")
        reopen.target = self
        reopen.isEnabled = delegate?.tabBarCanReopenClosedTab(self) ?? false
        menu.addItem(reopen)
        return menu
    }

    @objc private func ctxDuplicateTab(_ sender: NSMenuItem) {
        delegate?.tabBar(self, didDuplicateTabAt: sender.tag)
    }

    @objc private func ctxDetachTab(_ sender: NSMenuItem) {
        delegate?.tabBar(self, didDetachTabAt: sender.tag, screenPoint: NSEvent.mouseLocation)
    }

    @objc private func ctxCloseTab(_ sender: NSMenuItem) {
        delegate?.tabBar(self, didCloseTabAt: sender.tag)
    }

    @objc private func ctxCloseOtherTabs(_ sender: NSMenuItem) {
        delegate?.tabBar(self, didCloseOtherTabsExcept: sender.tag)
    }

    @objc private func ctxCloseRightTabs(_ sender: NSMenuItem) {
        delegate?.tabBar(self, didCloseTabsToRightOf: sender.tag)
    }

    @objc private func ctxReopenClosed(_ sender: NSMenuItem) {
        delegate?.tabBarDidRequestReopenClosedTab(self)
    }

    // MARK: - File Drag & Drop onto Tabs or '+'

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let p = convert(sender.draggingLocation, from: nil)
        let tabHit = hitTestTab(at: p)
        let plusHit = plusButtonRect.contains(p) || tabHit == nil
        dropHighlightTabIndex = tabHit
        dropHighlightOnPlus = (tabHit == nil) && plusHit
        needsDisplay = true

        if tabHit != nil {
            let optionHeld = NSEvent.modifierFlags.contains(.option)
            return optionHeld ? .copy : .move
        }
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        dropHighlightTabIndex = nil
        dropHighlightOnPlus = false
        needsDisplay = true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let p = convert(sender.draggingLocation, from: nil)
        let tabHit = hitTestTab(at: p)
        dropHighlightTabIndex = nil
        dropHighlightOnPlus = false
        needsDisplay = true

        let pb = sender.draggingPasteboard
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        guard let urls = pb.readObjects(forClasses: [NSURL.self], options: options) as? [URL], !urls.isEmpty else {
            return false
        }
        let optionHeld = NSEvent.modifierFlags.contains(.option)
        delegate?.tabBar(self, didDropFileURLs: urls, onTabAt: tabHit, optionHeld: optionHeld)
        return true
    }
}
