import Foundation

public enum PaneSide: String, Codable, Sendable {
    case left
    case right

    public var opposite: PaneSide {
        self == .left ? .right : .left
    }
}

public struct PaneState: Identifiable, Sendable {
    public let id: UUID
    public var history: NavigationHistory
    public var sortKey: SortKey
    public var sortOrder: SortOrder
    public var showHidden: Bool
    public var filterQuery: String

    public var currentURL: URL { history.currentURL }

    public init(
        id: UUID = UUID(),
        url: URL,
        sortKey: SortKey = .name,
        sortOrder: SortOrder = .ascending,
        showHidden: Bool = false,
        filterQuery: String = ""
    ) {
        self.id = id
        self.history = NavigationHistory(initialURL: url)
        self.sortKey = sortKey
        self.sortOrder = sortOrder
        self.showHidden = showHidden
        self.filterQuery = filterQuery
    }
}

public struct TabItem: Identifiable, Sendable {
    public let id: UUID
    public var leftPane: PaneState
    public var rightPane: PaneState?
    public var activePaneSide: PaneSide

    public var isSplit: Bool { rightPane != nil }

    public var activePane: PaneState {
        get {
            if activePaneSide == .right, let right = rightPane {
                return right
            }
            return leftPane
        }
        set {
            if activePaneSide == .right, rightPane != nil {
                rightPane = newValue
            } else {
                leftPane = newValue
            }
        }
    }

    public var title: String {
        DirectoryLoader.displayName(for: activePane.currentURL)
    }

    public init(
        id: UUID = UUID(),
        leftURL: URL,
        rightURL: URL? = nil,
        activePaneSide: PaneSide = .left
    ) {
        self.id = id
        self.leftPane = PaneState(url: leftURL)
        self.rightPane = rightURL.map { PaneState(url: $0) }
        self.activePaneSide = (rightURL != nil) ? activePaneSide : .left
    }

    public mutating func toggleSplit() {
        if rightPane != nil {
            if activePaneSide == .right, let right = rightPane {
                leftPane = right
            }
            rightPane = nil
            activePaneSide = .left
        } else {
            rightPane = PaneState(
                url: leftPane.currentURL,
                sortKey: leftPane.sortKey,
                sortOrder: leftPane.sortOrder,
                showHidden: leftPane.showHidden
            )
            activePaneSide = .right
        }
    }

    public mutating func ensureSplit(rightURL: URL) {
        if rightPane == nil {
            rightPane = PaneState(
                url: rightURL,
                sortKey: leftPane.sortKey,
                sortOrder: leftPane.sortOrder,
                showHidden: leftPane.showHidden
            )
        } else {
            rightPane?.history.navigate(to: rightURL)
        }
    }
}

public struct ClosedTabRecord: Codable, Equatable, Sendable {
    public let leftPath: String
    public let rightPath: String?
    public let activePaneSide: PaneSide
    public let closedAt: Date

    public init(from tab: TabItem, closedAt: Date = Date()) {
        self.leftPath = tab.leftPane.currentURL.path
        self.rightPath = tab.rightPane?.currentURL.path
        self.activePaneSide = tab.activePaneSide
        self.closedAt = closedAt
    }

    public func toTabItem() -> TabItem {
        TabItem(
            leftURL: URL(fileURLWithPath: leftPath),
            rightURL: rightPath.map { URL(fileURLWithPath: $0) },
            activePaneSide: activePaneSide
        )
    }
}

public enum CloseTabOutcome: Equatable, Sendable {
    case remaining(selectedIndex: Int)
    case windowShouldClose
}

public struct TabStripModel: Sendable {
    public private(set) var tabs: [TabItem]
    public private(set) var selectedIndex: Int
    public private(set) var closedHistory: [ClosedTabRecord] = []
    private let maxClosedHistory: Int

    public init(initialTabs: [TabItem], selectedIndex: Int = 0, maxClosedHistory: Int = 30) {
        precondition(!initialTabs.isEmpty, "TabStripModel requires at least one tab")
        self.tabs = initialTabs
        self.selectedIndex = min(max(0, selectedIndex), initialTabs.count - 1)
        self.maxClosedHistory = maxClosedHistory
    }

    public var activeTab: TabItem {
        get { tabs[selectedIndex] }
        set { tabs[selectedIndex] = newValue }
    }

    public var canReopenClosedTab: Bool { !closedHistory.isEmpty }

    /// 在当前窗口的已有标签页中查找正停留在目标目录的标签与窗格（优先当前激活标签与激活窗格）
    public func findTabShowing(directory url: URL) -> (tabIndex: Int, paneSide: PaneSide)? {
        let targetPath = ExternalOpenRequest.canonicalDirectoryPath(url)

        func matchSide(in tab: TabItem) -> PaneSide? {
            if ExternalOpenRequest.canonicalDirectoryPath(tab.activePane.currentURL) == targetPath {
                return tab.activePaneSide
            }
            if tab.isSplit {
                let other = tab.activePaneSide.opposite
                let otherPane = (other == .right) ? tab.rightPane : tab.leftPane
                if let otherPane,
                   ExternalOpenRequest.canonicalDirectoryPath(otherPane.currentURL) == targetPath
                {
                    return other
                }
            }
            return nil
        }

        if tabs.indices.contains(selectedIndex), let side = matchSide(in: tabs[selectedIndex]) {
            return (selectedIndex, side)
        }
        for (idx, tab) in tabs.enumerated() where idx != selectedIndex {
            if let side = matchSide(in: tab) {
                return (idx, side)
            }
        }
        return nil
    }

    public mutating func selectTab(at index: Int) {
        guard tabs.indices.contains(index) else { return }
        selectedIndex = index
    }

    public mutating func selectNextTab() {
        guard tabs.count > 1 else { return }
        selectedIndex = (selectedIndex + 1) % tabs.count
    }

    public mutating func selectPreviousTab() {
        guard tabs.count > 1 else { return }
        selectedIndex = (selectedIndex - 1 + tabs.count) % tabs.count
    }

    /// Chrome 习惯：⌘1~⌘8 跳第 1~8 个标签，⌘9 跳最后一个标签
    public mutating func selectTabNumber(_ number: Int) {
        guard number >= 1, number <= 9, !tabs.isEmpty else { return }
        if number == 9 {
            selectedIndex = tabs.count - 1
        } else if number - 1 < tabs.count {
            selectedIndex = number - 1
        }
    }

    /// 点击最左侧「+」或 ⌘T：复制当前激活窗格的目录开新标签
    @discardableResult
    public mutating func newTabCloningActive() -> TabItem {
        let currentURL = activeTab.activePane.currentURL
        let item = TabItem(leftURL: currentURL)
        tabs.append(item)
        selectedIndex = tabs.count - 1
        return item
    }

    @discardableResult
    public mutating func openTab(url: URL, select: Bool = true) -> TabItem {
        let item = TabItem(leftURL: url)
        tabs.append(item)
        if select {
            selectedIndex = tabs.count - 1
        }
        return item
    }

    @discardableResult
    public mutating func closeTab(at index: Int) -> CloseTabOutcome {
        guard tabs.indices.contains(index) else {
            return .remaining(selectedIndex: selectedIndex)
        }
        let removed = tabs.remove(at: index)
        recordClosed(removed)

        if tabs.isEmpty {
            selectedIndex = 0
            return .windowShouldClose
        }
        if index < selectedIndex {
            selectedIndex -= 1
        } else if selectedIndex >= tabs.count {
            selectedIndex = tabs.count - 1
        }
        return .remaining(selectedIndex: selectedIndex)
    }

    @discardableResult
    public mutating func closeOtherTabs(except keepIndex: Int) -> Int {
        guard tabs.indices.contains(keepIndex), tabs.count > 1 else { return 0 }
        let kept = tabs[keepIndex]
        var closedCount = 0
        for (idx, tab) in tabs.enumerated() where idx != keepIndex {
            recordClosed(tab)
            closedCount += 1
        }
        tabs = [kept]
        selectedIndex = 0
        return closedCount
    }

    @discardableResult
    public mutating func closeTabsToRight(of index: Int) -> Int {
        guard tabs.indices.contains(index), index + 1 < tabs.count else { return 0 }
        let removed = Array(tabs[(index + 1)...])
        for tab in removed {
            recordClosed(tab)
        }
        tabs.removeSubrange((index + 1)...)
        if selectedIndex >= tabs.count {
            selectedIndex = tabs.count - 1
        }
        return removed.count
    }

    @discardableResult
    public mutating func reopenClosedTab() -> TabItem? {
        guard let record = closedHistory.popLast() else { return nil }
        let restored = record.toTabItem()
        tabs.append(restored)
        selectedIndex = tabs.count - 1
        return restored
    }

    public mutating func moveTab(from sourceIndex: Int, to destinationIndex: Int) {
        guard tabs.indices.contains(sourceIndex),
              destinationIndex >= 0,
              destinationIndex < tabs.count,
              sourceIndex != destinationIndex else { return }

        let activeID = tabs[selectedIndex].id
        let item = tabs.remove(at: sourceIndex)
        tabs.insert(item, at: destinationIndex)
        if let newSelected = tabs.firstIndex(where: { $0.id == activeID }) {
            selectedIndex = newSelected
        }
    }

    /// 拖出标签到独立窗口时移除（不记入 closedHistory）
    public mutating func detachTab(at index: Int) -> (tab: TabItem, windowShouldClose: Bool)? {
        guard tabs.indices.contains(index) else { return nil }
        let item = tabs.remove(at: index)
        if tabs.isEmpty {
            selectedIndex = 0
            return (item, true)
        }
        if index < selectedIndex {
            selectedIndex -= 1
        } else if selectedIndex >= tabs.count {
            selectedIndex = tabs.count - 1
        }
        return (item, false)
    }

    /// 接受从其他窗口拖入的标签
    public mutating func insertTab(_ tab: TabItem, at index: Int? = nil, select: Bool = true) {
        let clamped = min(max(0, index ?? tabs.count), tabs.count)
        tabs.insert(tab, at: clamped)
        if select {
            selectedIndex = clamped
        } else if clamped <= selectedIndex {
            selectedIndex += 1
        }
    }

    private mutating func recordClosed(_ tab: TabItem) {
        closedHistory.append(ClosedTabRecord(from: tab))
        if closedHistory.count > maxClosedHistory {
            closedHistory.removeFirst(closedHistory.count - maxClosedHistory)
        }
    }
}
