import Foundation

public struct SavedTabSnapshot: Codable, Equatable, Sendable {
    public let leftPath: String
    public let rightPath: String?
    public let activePaneSide: PaneSide

    public init(from tab: TabItem) {
        self.leftPath = tab.leftPane.currentURL.path
        self.rightPath = tab.rightPane?.currentURL.path
        self.activePaneSide = tab.activePaneSide
    }

    public func toTabItem() -> TabItem? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: leftPath, isDirectory: &isDir), isDir.boolValue else {
            return nil
        }
        let validRight: URL? = rightPath.flatMap { path in
            var rDir: ObjCBool = false
            return (FileManager.default.fileExists(atPath: path, isDirectory: &rDir) && rDir.boolValue)
                ? URL(fileURLWithPath: path)
                : nil
        }
        return TabItem(
            leftURL: URL(fileURLWithPath: leftPath),
            rightURL: validRight,
            activePaneSide: validRight == nil ? .left : activePaneSide
        )
    }
}

public struct SavedWindowSnapshot: Codable, Equatable, Sendable {
    public let tabs: [SavedTabSnapshot]
    public let selectedIndex: Int

    public init(tabs: [SavedTabSnapshot], selectedIndex: Int) {
        self.tabs = tabs
        self.selectedIndex = selectedIndex
    }
}

public struct AppSessionSnapshot: Codable, Equatable, Sendable {
    public let windows: [SavedWindowSnapshot]
    public let showBookmarkBar: Bool

    public init(windows: [SavedWindowSnapshot], showBookmarkBar: Bool) {
        self.windows = windows
        self.showBookmarkBar = showBookmarkBar
    }
}

public enum SessionStore {
    public static func defaultURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport
            .appendingPathComponent("TabExplorer", isDirectory: true)
            .appendingPathComponent("session.json")
    }

    public static func save(_ snapshot: AppSessionSnapshot, to url: URL? = nil) {
        let target = url ?? defaultURL()
        try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        guard let data = try? encoder.encode(snapshot) else { return }
        try? data.write(to: target, options: .atomic)
    }

    public static func load(from url: URL? = nil) -> AppSessionSnapshot? {
        let target = url ?? defaultURL()
        guard let data = try? Data(contentsOf: target) else { return nil }
        return try? JSONDecoder().decode(AppSessionSnapshot.self, from: data)
    }
}
