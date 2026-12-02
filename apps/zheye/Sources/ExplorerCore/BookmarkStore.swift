import Foundation

public struct BookmarkItem: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var title: String
    public var path: String

    public var url: URL { URL(fileURLWithPath: path).standardizedFileURL }

    public init(id: UUID = UUID(), title: String, path: String) {
        self.id = id
        self.title = title
        self.path = URL(fileURLWithPath: path).standardizedFileURL.path
    }
}

public final class BookmarkStore {
    public private(set) var items: [BookmarkItem]
    private let storageURL: URL

    public init(storageURL: URL? = nil) {
        let resolvedURL = storageURL ?? Self.defaultStorageURL()
        self.storageURL = resolvedURL
        if let loaded = Self.loadFromDisk(at: resolvedURL) {
            self.items = loaded
        } else {
            self.items = Self.defaultBookmarks()
            save()
        }
    }

    public static func defaultStorageURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport
            .appendingPathComponent("TabExplorer", isDirectory: true)
            .appendingPathComponent("bookmarks.json")
    }

    public static func defaultBookmarks() -> [BookmarkItem] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates: [(String, URL)] = [
            ("桌面", home.appendingPathComponent("Desktop")),
            ("文稿", home.appendingPathComponent("Documents")),
            ("下载", home.appendingPathComponent("Downloads")),
            ("项目", home.appendingPathComponent("Projects")),
            ("主目录", home),
            ("应用程序", URL(fileURLWithPath: "/Applications")),
        ]
        var result: [BookmarkItem] = []
        for (title, url) in candidates {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                result.append(BookmarkItem(title: title, path: url.path))
            }
        }
        return result
    }

    public func contains(url: URL) -> Bool {
        let target = url.standardizedFileURL.path
        return items.contains { $0.path == target }
    }

    @discardableResult
    public func add(url: URL, title: String? = nil) -> BookmarkItem? {
        let standardized = url.standardizedFileURL
        guard !contains(url: standardized) else { return nil }
        let label = (title?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? DirectoryLoader.displayName(for: standardized)
        let item = BookmarkItem(title: label, path: standardized.path)
        items.append(item)
        save()
        return item
    }

    public func remove(id: UUID) {
        items.removeAll { $0.id == id }
        save()
    }

    public func remove(url: URL) {
        let target = url.standardizedFileURL.path
        items.removeAll { $0.path == target }
        save()
    }

    @discardableResult
    public func toggle(url: URL) -> Bool {
        if contains(url: url) {
            remove(url: url)
            return false
        } else {
            add(url: url)
            return true
        }
    }

    public func rename(id: UUID, to newTitle: String) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].title = trimmed
        save()
    }

    public func move(from sourceIndex: Int, to destinationIndex: Int) {
        guard items.indices.contains(sourceIndex),
              destinationIndex >= 0,
              destinationIndex < items.count,
              sourceIndex != destinationIndex else { return }
        let moved = items.remove(at: sourceIndex)
        items.insert(moved, at: destinationIndex)
        save()
    }

    private func save() {
        let dir = storageURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(items) else { return }
        try? data.write(to: storageURL, options: .atomic)
    }

    private static func loadFromDisk(at url: URL) -> [BookmarkItem]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode([BookmarkItem].self, from: data)
    }
}
