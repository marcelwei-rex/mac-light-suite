import AppKit
import ExplorerCore
import Foundation
import UniformTypeIdentifiers

extension Notification.Name {
    static let tabExplorerClipboardDidChange = Notification.Name("TabExplorerClipboardDidChange")
    static let tabExplorerBookmarksDidChange = Notification.Name("TabExplorerBookmarksDidChange")
    static let tabExplorerBookmarkBarVisibilityDidChange = Notification.Name("TabExplorerBookmarkBarVisibilityDidChange")
}

enum ExternalAppLaunchMode: Sendable {
    /// 直接通过 NSWorkspace.open(urls, withApplicationAt:) 传入文件/目录
    case standardOpen
    /// ZCode 通过官方工作区深链 zcode://workspace/open?path=... 打开目录
    case zcodeWorkspace
    /// 拉起应用并附加目录作为启动参数（适用于暂未声明 open-file 的 AI Agent，如 DeepSeek Harness）
    case launchWithDirectoryArgument
    /// Kimi Work：选中文件时直接打开文件，打开纯目录时优先尝试传参、失败自动拉起应用
    case openFilesOrActivate
    /// CLI 型 AI Agent（如 Claude Code）：免自动化权限在终端中直接进入目标目录并启动 CLI
    case terminalCLI(executablePath: String)
}

struct ExternalAppEntry: Sendable {
    let name: String
    let appURL: URL
    let iconURL: URL
    let launchMode: ExternalAppLaunchMode

    init(
        name: String,
        appURL: URL,
        iconURL: URL? = nil,
        launchMode: ExternalAppLaunchMode = .standardOpen
    ) {
        self.name = name
        self.appURL = appURL
        self.iconURL = iconURL ?? appURL
        self.launchMode = launchMode
    }
}

@MainActor
final class AppState {
    static let shared = AppState()

    let bookmarks: BookmarkStore
    let iconCache = NSCache<NSString, NSImage>()
    let externalEditors: [ExternalAppEntry]
    let terminalApp: ExternalAppEntry?

    var showBookmarkBar: Bool {
        didSet {
            guard showBookmarkBar != oldValue else { return }
            NotificationCenter.default.post(name: .tabExplorerBookmarkBarVisibilityDidChange, object: nil)
        }
    }

    private var internalClipboardURLs: [URL] = []
    private var internalClipboardMode: ClipboardMode?
    private var lastPasteboardChangeCount: Int = -1

    private init() {
        self.bookmarks = BookmarkStore()
        self.iconCache.countLimit = 800
        self.showBookmarkBar = SessionStore.load()?.showBookmarkBar ?? true
        self.externalEditors = Self.discoverEditors()
        self.terminalApp = Self.discoverTerminal()
    }

    // MARK: - Clipboard (supports Windows-style Cmd+X Cut + system Cmd+C sync)

    func setClipboard(urls: [URL], mode: ClipboardMode) {
        let standardized = urls.map(\.standardizedFileURL)
        guard !standardized.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(standardized as [NSURL])
        lastPasteboardChangeCount = pb.changeCount
        internalClipboardURLs = standardized
        internalClipboardMode = mode
        NotificationCenter.default.post(name: .tabExplorerClipboardDidChange, object: nil)
    }

    func currentPastePayload() -> (urls: [URL], mode: ClipboardMode)? {
        let pb = NSPasteboard.general
        if pb.changeCount == lastPasteboardChangeCount,
           let mode = internalClipboardMode,
           !internalClipboardURLs.isEmpty {
            return (internalClipboardURLs, mode)
        }
        // 兼容从 Finder 或其他应用复制的文件
        let classes: [AnyClass] = [NSURL.self]
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        if let objects = pb.readObjects(forClasses: classes, options: options) as? [URL], !objects.isEmpty {
            return (objects.map(\.standardizedFileURL), .copy)
        }
        return nil
    }

    func clearCutIfConsumed() {
        if internalClipboardMode == .cut {
            internalClipboardURLs = []
            internalClipboardMode = nil
            NotificationCenter.default.post(name: .tabExplorerClipboardDidChange, object: nil)
        }
    }

    func isCutURL(_ url: URL) -> Bool {
        let pb = NSPasteboard.general
        guard pb.changeCount == lastPasteboardChangeCount,
              internalClipboardMode == .cut else { return false }
        let target = url.standardizedFileURL
        return internalClipboardURLs.contains(target)
    }

    var clipboardStatusSummary: String? {
        guard let payload = currentPastePayload() else { return nil }
        let action = payload.mode == .cut ? "已剪切" : "已复制"
        return "\(action) \(payload.urls.count) 项"
    }

    func notifyBookmarksChanged() {
        NotificationCenter.default.post(name: .tabExplorerBookmarksDidChange, object: nil)
    }

    func icon(for entry: FileEntry) -> NSImage {
        let key: String
        if entry.isNavigableFolder {
            key = "dir:\(entry.url.path)"
        } else if entry.isPackage {
            key = "pkg:\(entry.url.path)"
        } else {
            let ext = entry.url.pathExtension.lowercased()
            key = ext.isEmpty ? "file:none" : "ext:\(ext)"
        }
        if let cached = iconCache.object(forKey: key as NSString) {
            return cached
        }
        let img = NSWorkspace.shared.icon(forFile: entry.url.path)
        img.size = NSSize(width: 18, height: 18)
        iconCache.setObject(img, forKey: key as NSString)
        return img
    }

    func folderIcon(for url: URL, size: CGFloat = 15) -> NSImage {
        let key = "smalldir:\(Int(size)):\(url.path)" as NSString
        if let cached = iconCache.object(forKey: key) {
            return cached
        }
        let img = NSWorkspace.shared.icon(forFile: url.path)
        img.size = NSSize(width: size, height: size)
        iconCache.setObject(img, forKey: key)
        return img
    }

    // MARK: - External tools discovery

    private static func discoverEditors() -> [ExternalAppEntry] {
        let candidates: [(String, [String], ExternalAppLaunchMode)] = [
            ("Antigravity", ["/Applications/Antigravity.app"], .standardOpen),
            ("Codex", ["/Applications/ChatGPT.app"], .standardOpen),
            ("DeepSeek Harness", ["/Applications/DeepSeek Harness.app"], .launchWithDirectoryArgument),
            ("Kimi Work", ["/Applications/Kimi.app"], .openFilesOrActivate),
            ("ZCode", ["/Applications/ZCode.app"], .zcodeWorkspace),
            ("WorkBuddy", ["/Applications/WorkBuddy.app"], .standardOpen),
            ("Cursor", ["/Applications/Cursor.app"], .standardOpen),
            ("Zed", ["/Applications/Zed.app"], .standardOpen),
            ("Sublime Text", ["/Applications/Sublime Text.app"], .standardOpen),
            ("CotEditor", ["/Applications/CotEditor.app"], .standardOpen),
        ]
        var found: [ExternalAppEntry] = []
        for (name, paths, mode) in candidates {
            for p in paths where FileManager.default.fileExists(atPath: p) {
                found.append(ExternalAppEntry(name: name, appURL: URL(fileURLWithPath: p), launchMode: mode))
                break
            }
        }
        if let claude = discoverClaudeCode() {
            found.append(claude)
        }
        // 可选本地扩展：从 ~/Library/Application Support/TabExplorer/external-tools.json 读取本机私有工具
        let existingNames = Set(found.map(\.name))
        for custom in loadLocalExternalTools() where !existingNames.contains(custom.name) {
            found.append(custom)
        }
        return found
    }

    private struct LocalExternalToolConfig: Codable {
        let name: String
        let appPath: String?
        let cliPath: String?
        let iconPath: String?
    }

    private static func loadLocalExternalTools() -> [ExternalAppEntry] {
        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        let configURL = appSupport
            .appendingPathComponent("TabExplorer", isDirectory: true)
            .appendingPathComponent("external-tools.json")
        guard let data = try? Data(contentsOf: configURL),
              let configs = try? JSONDecoder().decode([LocalExternalToolConfig].self, from: data)
        else { return [] }

        let terminalURL = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        var entries: [ExternalAppEntry] = []
        for cfg in configs {
            let iconURL = cfg.iconPath
                .map { ($0 as NSString).expandingTildeInPath }
                .flatMap { fm.fileExists(atPath: $0) ? URL(fileURLWithPath: $0) : nil }
            if let cli = cfg.cliPath.map({ ($0 as NSString).expandingTildeInPath }),
               fm.isExecutableFile(atPath: cli)
            {
                entries.append(ExternalAppEntry(
                    name: cfg.name,
                    appURL: terminalURL,
                    iconURL: iconURL ?? terminalURL,
                    launchMode: .terminalCLI(executablePath: cli)
                ))
            } else if let app = cfg.appPath.map({ ($0 as NSString).expandingTildeInPath }),
                      fm.fileExists(atPath: app)
            {
                let appURL = URL(fileURLWithPath: app)
                entries.append(ExternalAppEntry(
                    name: cfg.name,
                    appURL: appURL,
                    iconURL: iconURL ?? appURL,
                    launchMode: .standardOpen
                ))
            }
        }
        return entries
    }

    private static func discoverClaudeCode() -> ExternalAppEntry? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let cliCandidates = [
            "\(home)/.local/bin/claude",
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude",
        ]
        let terminalURL = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        let iconURL = fm.fileExists(atPath: "/Applications/Claude.app")
            ? URL(fileURLWithPath: "/Applications/Claude.app")
            : terminalURL

        for cli in cliCandidates where fm.isExecutableFile(atPath: cli) {
            return ExternalAppEntry(
                name: "Claude Code",
                appURL: terminalURL,
                iconURL: iconURL,
                launchMode: .terminalCLI(executablePath: cli)
            )
        }
        if fm.fileExists(atPath: "/Applications/Claude.app") {
            return ExternalAppEntry(
                name: "Claude Code",
                appURL: URL(fileURLWithPath: "/Applications/Claude.app"),
                launchMode: .standardOpen
            )
        }
        return nil
    }

    private static func discoverTerminal() -> ExternalAppEntry? {
        let candidates: [(String, String)] = [
            ("Ghostty", "/Applications/Ghostty.app"),
            ("Warp", "/Applications/Warp.app"),
            ("iTerm", "/Applications/iTerm.app"),
            ("终端", "/System/Applications/Utilities/Terminal.app"),
        ]
        for (name, path) in candidates where FileManager.default.fileExists(atPath: path) {
            return ExternalAppEntry(name: name, appURL: URL(fileURLWithPath: path))
        }
        return nil
    }

    static let lueYingBundleID = "com.sheva.kuaitu"

    func lueYingAppURL() -> URL? {
        let preferred = URL(fileURLWithPath: "/Applications/掠影.app")
        if FileManager.default.fileExists(atPath: preferred.path) {
            return preferred
        }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.lueYingBundleID)
    }

    var isLueYingInstalled: Bool {
        lueYingAppURL() != nil
    }

    /// 优先用「掠影」打开图片；未安装或异步启动失败时，统一触发 onFallback（默认回退系统默认应用）
    @discardableResult
    func openImageInLueYing(
        _ url: URL,
        onFallback: (@MainActor @Sendable () -> Void)? = nil
    ) -> Bool {
        let runFallback: @Sendable () -> Void = {
            let invoke: @MainActor () -> Void = {
                if let onFallback {
                    onFallback()
                } else {
                    NSWorkspace.shared.open(url)
                }
            }
            if Thread.isMainThread {
                MainActor.assumeIsolated { invoke() }
            } else {
                DispatchQueue.main.async { invoke() }
            }
        }
        return ImagePreviewDispatcher.open(
            imageURL: url,
            resolveViewer: { lueYingAppURL() },
            launch: { imageURL, appURL, completion in
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                NSWorkspace.shared.open([imageURL], withApplicationAt: appURL, configuration: config) { _, error in
                    completion(error)
                }
            },
            onFallback: runFallback
        )
    }

    func openInTerminal(directory url: URL) {
        guard let term = terminalApp else { return }
        let config = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.open([url], withApplicationAt: term.appURL, configuration: config)
    }

    func openInEditor(_ editor: ExternalAppEntry, urls: [URL]) {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true

        func resolveDirectory(from targets: [URL]) -> URL? {
            guard let first = targets.first else { return nil }
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: first.path, isDirectory: &isDir),
               isDir.boolValue,
               !NSWorkspace.shared.isFilePackage(atPath: first.path)
            {
                return first.standardizedFileURL
            }
            return first.deletingLastPathComponent().standardizedFileURL
        }

        let appURL = editor.appURL

        switch editor.launchMode {
        case .standardOpen:
            NSWorkspace.shared.open(urls, withApplicationAt: appURL, configuration: config) { _, error in
                if error != nil {
                    DispatchQueue.main.async {
                        let fallback = NSWorkspace.OpenConfiguration()
                        fallback.activates = true
                        NSWorkspace.shared.openApplication(at: appURL, configuration: fallback)
                    }
                }
            }

        case .zcodeWorkspace:
            if let dir = resolveDirectory(from: urls) {
                var comps = URLComponents()
                comps.scheme = "zcode"
                comps.host = "workspace"
                comps.path = "/open"
                comps.queryItems = [URLQueryItem(name: "path", value: dir.path)]
                if let deepLink = comps.url {
                    NSWorkspace.shared.open([deepLink], withApplicationAt: appURL, configuration: config) { _, error in
                        if error != nil {
                            DispatchQueue.main.async {
                                let fallback = NSWorkspace.OpenConfiguration()
                                fallback.activates = true
                                NSWorkspace.shared.openApplication(at: appURL, configuration: fallback)
                            }
                        }
                    }
                    return
                }
            }
            NSWorkspace.shared.openApplication(at: appURL, configuration: config)

        case .launchWithDirectoryArgument:
            if let dir = resolveDirectory(from: urls) {
                config.arguments = [dir.path]
            }
            NSWorkspace.shared.openApplication(at: appURL, configuration: config)

        case .openFilesOrActivate:
            let nonFolderFiles = urls.filter { url in
                var isDir: ObjCBool = false
                return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && !isDir.boolValue
            }
            if !nonFolderFiles.isEmpty {
                NSWorkspace.shared.open(nonFolderFiles, withApplicationAt: appURL, configuration: config) { _, error in
                    if error != nil {
                        DispatchQueue.main.async {
                            let fallback = NSWorkspace.OpenConfiguration()
                            fallback.activates = true
                            NSWorkspace.shared.openApplication(at: appURL, configuration: fallback)
                        }
                    }
                }
            } else {
                NSWorkspace.shared.openApplication(at: appURL, configuration: config)
            }

        case .terminalCLI(let executablePath):
            let dir = resolveDirectory(from: urls) ?? FileManager.default.homeDirectoryForCurrentUser
            launchCLIInTerminal(executablePath: executablePath, workingDirectory: dir, terminalAppURL: appURL)
        }
    }

    /// 通过临时 .command 脚本在 Terminal 中直接进入目标目录启动 CLI，免系统自动化授权弹窗
    private func launchCLIInTerminal(executablePath: String, workingDirectory: URL, terminalAppURL: URL) {
        func shQuote(_ value: String) -> String {
            "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        let script = """
        #!/bin/zsh
        export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
        cd \(shQuote(workingDirectory.path))
        rm -f -- "$0"
        exec \(shQuote(executablePath))
        """
        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("tabexplorer-cli-\(UUID().uuidString).command")
        do {
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.open([scriptURL], withApplicationAt: terminalAppURL, configuration: config)
        } catch {
            openInTerminal(directory: workingDirectory)
        }
    }

    func appIcon(for appURL: URL, size: CGFloat = 16) -> NSImage {
        let key = "app:\(Int(size)):\(appURL.path)" as NSString
        if let cached = iconCache.object(forKey: key) {
            return cached
        }
        let img = NSWorkspace.shared.icon(forFile: appURL.path)
        img.size = NSSize(width: size, height: size)
        iconCache.setObject(img, forKey: key)
        return img
    }

    func templateIcon(for fileExtension: String, size: CGFloat = 16) -> NSImage {
        let key = "tmpl:\(Int(size)):\(fileExtension.lowercased())" as NSString
        if let cached = iconCache.object(forKey: key) {
            return cached
        }
        let img: NSImage
        if let type = UTType(filenameExtension: fileExtension) {
            img = NSWorkspace.shared.icon(for: type)
        } else {
            img = NSWorkspace.shared.icon(for: .data)
        }
        img.size = NSSize(width: size, height: size)
        iconCache.setObject(img, forKey: key)
        return img
    }

    static func defaultStartupDirectory() -> URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let desktop = home.appendingPathComponent("Desktop")
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: desktop.path, isDirectory: &isDir), isDir.boolValue {
            return desktop
        }
        return home
    }
}

/// Spotlight 全局/目录极速搜索封装（免全盘权限、秒出结果）
@MainActor
final class SpotlightSearchEngine: NSObject {
    private var query: NSMetadataQuery?
    private var onResults: (([FileEntry], Bool) -> Void)?
    private var maxResults: Int = 200

    func search(keyword: String, scopeURL: URL?, maxResults: Int = 200, onResults: @escaping ([FileEntry], Bool) -> Void) {
        stop()
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            onResults([], false)
            return
        }

        self.maxResults = maxResults
        self.onResults = onResults

        let q = NSMetadataQuery()
        if let scopeURL {
            q.searchScopes = [scopeURL]
        } else {
            q.searchScopes = [NSMetadataQueryLocalComputerScope]
        }

        let terms = trimmed.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let subpredicates = terms.map { term in
            NSPredicate(format: "(%K CONTAINS[cd] %@) OR (%K CONTAINS[cd] %@)",
                        NSMetadataItemFSNameKey, term,
                        NSMetadataItemDisplayNameKey, term)
        }
        q.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: subpredicates)
        q.sortDescriptors = [
            NSSortDescriptor(key: NSMetadataItemFSContentChangeDateKey, ascending: false)
        ]

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(handleUpdate(_:)), name: .NSMetadataQueryDidUpdate, object: q)
        center.addObserver(self, selector: #selector(handleFinish(_:)), name: .NSMetadataQueryDidFinishGathering, object: q)

        self.query = q
        q.start()
    }

    func stop() {
        if let q = query {
            NotificationCenter.default.removeObserver(self, name: .NSMetadataQueryDidUpdate, object: q)
            NotificationCenter.default.removeObserver(self, name: .NSMetadataQueryDidFinishGathering, object: q)
            q.stop()
        }
        query = nil
        onResults = nil
    }

    @objc private func handleUpdate(_ note: Notification) {
        publishResults(isGathering: true)
    }

    @objc private func handleFinish(_ note: Notification) {
        publishResults(isGathering: false)
    }

    private func publishResults(isGathering: Bool) {
        guard let q = query else { return }
        q.disableUpdates()
        defer { q.enableUpdates() }

        let count = min(q.resultCount, maxResults)
        var entries: [FileEntry] = []
        entries.reserveCapacity(count)

        for idx in 0..<count {
            guard let item = q.result(at: idx) as? NSMetadataItem,
                  let path = item.value(forAttribute: NSMetadataItemPathKey) as? String else { continue }
            let url = URL(fileURLWithPath: path)
            if let entry = DirectoryLoader.makeEntry(for: url) {
                entries.append(entry)
            }
        }
        onResults?(entries, isGathering)
    }
}
