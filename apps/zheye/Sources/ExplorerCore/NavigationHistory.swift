import Foundation

public struct NavigationHistory: Equatable, Sendable {
    public private(set) var backStack: [URL] = []
    public private(set) var currentURL: URL
    public private(set) var forwardStack: [URL] = []
    private let maxDepth: Int

    public init(initialURL: URL, maxDepth: Int = 100) {
        self.currentURL = initialURL.standardizedFileURL
        self.maxDepth = maxDepth
    }

    public var canGoBack: Bool { !backStack.isEmpty }
    public var canGoForward: Bool { !forwardStack.isEmpty }
    public var canGoUp: Bool { currentURL.standardizedFileURL.path != "/" }

    @discardableResult
    public mutating func navigate(to url: URL) -> Bool {
        let target = url.standardizedFileURL
        guard target != currentURL else { return false }
        backStack.append(currentURL)
        if backStack.count > maxDepth {
            backStack.removeFirst(backStack.count - maxDepth)
        }
        currentURL = target
        forwardStack.removeAll()
        return true
    }

    @discardableResult
    public mutating func goBack() -> URL? {
        guard let previous = backStack.popLast() else { return nil }
        forwardStack.append(currentURL)
        currentURL = previous
        return currentURL
    }

    @discardableResult
    public mutating func goForward() -> URL? {
        guard let next = forwardStack.popLast() else { return nil }
        backStack.append(currentURL)
        currentURL = next
        return currentURL
    }

    @discardableResult
    public mutating func goUp() -> URL? {
        guard canGoUp else { return nil }
        let parent = currentURL.deletingLastPathComponent().standardizedFileURL
        guard parent != currentURL else { return nil }
        navigate(to: parent)
        return currentURL
    }

    /// 解析用户在地址栏输入的路径（支持 ~、首尾引号、相对路径与空格）
    public static func resolveUserPath(_ raw: String, relativeTo baseURL: URL) -> URL? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        if (text.hasPrefix("\"") && text.hasSuffix("\"")) || (text.hasPrefix("'") && text.hasSuffix("'")) {
            if text.count >= 2 {
                text = String(text.dropFirst().dropLast())
            }
        }

        if text.hasPrefix("file://"), let parsed = URL(string: text) {
            return parsed.standardizedFileURL
        }

        let expanded = (text as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") {
            return URL(fileURLWithPath: expanded).standardizedFileURL
        }
        return baseURL.appendingPathComponent(expanded).standardizedFileURL
    }

    /// 供地址栏面包屑展示的各级路径段
    public static func breadcrumbSegments(for url: URL) -> [(title: String, url: URL)] {
        let standardized = url.standardizedFileURL
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        let homePath = home.path

        var segments: [(String, URL)] = []
        let path = standardized.path

        if path == homePath || path.hasPrefix(homePath + "/") {
            segments.append(("~", home))
            let remainder = String(path.dropFirst(homePath.count))
            let parts = remainder.split(separator: "/").map(String.init)
            var cursor = home
            for part in parts {
                cursor = cursor.appendingPathComponent(part)
                segments.append((part, cursor))
            }
            return segments
        }

        let rootURL = URL(fileURLWithPath: "/")
        let rootName = FileManager.default.displayName(atPath: "/")
        segments.append((rootName.isEmpty ? "/" : rootName, rootURL))
        let parts = path.split(separator: "/").map(String.init)
        var cursor = rootURL
        for part in parts {
            cursor = cursor.appendingPathComponent(part)
            segments.append((part, cursor))
        }
        return segments
    }
}
