import Foundation
import AppKit
import QueryKit

/// 寻光结果打开与定位路由：
/// - 文件夹双击 / ↵：交给「折页」(TabExplorer) 打开，未安装时兜底回 Finder
/// - 普通文件（含 .app 等包）双击 / ↵：保持使用系统默认应用打开
/// - ⌘↵（显示/定位）：交给「折页」打开父目录并高亮该项，未安装时兜底回 Finder
enum FileOpener {
    static let tabExplorerBundleID = "com.sheva.tabexplorer"

    static var isTabExplorerInstalled: Bool {
        tabExplorerAppURL() != nil
    }

    static func tabExplorerAppURL() -> URL? {
        let preferred = URL(fileURLWithPath: "/Applications/折页.app")
        if FileManager.default.fileExists(atPath: preferred.path) {
            return preferred
        }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: tabExplorerBundleID)
    }

    static func isNavigableDirectory(_ hit: Hit) -> Bool {
        let url = URL(fileURLWithPath: hit.path)
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) {
            return isDir.boolValue && !NSWorkspace.shared.isFilePackage(atPath: url.path)
        }
        return hit.kind == .directory && !NSWorkspace.shared.isFilePackage(atPath: url.path)
    }

    static func makeTabExplorerURL(action: String, path: String) -> URL? {
        var components = URLComponents()
        components.scheme = "tabexplorer"
        components.host = action
        components.queryItems = [URLQueryItem(name: "path", value: path)]
        return components.url
    }

    static func open(_ hit: Hit) {
        let fileURL = URL(fileURLWithPath: hit.path)
        if isNavigableDirectory(hit) {
            openInTabExplorer(action: "open", path: hit.path) {
                NSWorkspace.shared.open(fileURL)
            }
        } else {
            NSWorkspace.shared.open(fileURL)
        }
    }

    static func reveal(_ hit: Hit) {
        let fileURL = URL(fileURLWithPath: hit.path)
        openInTabExplorer(action: "reveal", path: hit.path) {
            NSWorkspace.shared.activateFileViewerSelecting([fileURL])
        }
    }

    static func revealInFinder(_ hit: Hit) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: hit.path)])
    }

    private static func openInTabExplorer(
        action: String,
        path: String,
        fallback: @escaping @Sendable () -> Void
    ) {
        guard let appURL = tabExplorerAppURL(),
              let schemeURL = makeTabExplorerURL(action: action, path: path)
        else {
            fallback()
            return
        }

        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open([schemeURL], withApplicationAt: appURL, configuration: config) { _, error in
            if error != nil {
                DispatchQueue.main.async {
                    fallback()
                }
            }
        }
    }
}
