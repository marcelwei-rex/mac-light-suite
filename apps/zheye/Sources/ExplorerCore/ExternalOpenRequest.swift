import Foundation

public struct ExternalOpenRequest: Equatable, Sendable {
    public let directoryURL: URL
    public let selectURL: URL?
    public let requiresShowHidden: Bool

    public init(directoryURL: URL, selectURL: URL? = nil, requiresShowHidden: Bool = false) {
        self.directoryURL = directoryURL.standardizedFileURL
        self.selectURL = selectURL?.standardizedFileURL
        self.requiresShowHidden = requiresShowHidden
    }

    public static let urlScheme = "tabexplorer"

    /// 构造自定义 URL Scheme（供外部工具或单元测试调用）
    public static func makeSchemeURL(action: String, path: String) -> URL? {
        var components = URLComponents()
        components.scheme = urlScheme
        components.host = action
        components.queryItems = [URLQueryItem(name: "path", value: path)]
        return components.url
    }

    /// 目录路径规范化：统一处理 /tmp 与 /private/tmp 等系统目录符号链接
    public static func canonicalDirectoryPath(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// 构造与 DirectoryLoader.load 返回值一致的子项路径（解析父目录符号链接但保留子项自身名称）
    public static func canonicalChildPath(_ itemURL: URL) -> String {
        let standardized = itemURL.standardizedFileURL
        if standardized.path == "/" {
            return "/"
        }
        let parent = standardized.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        return parent.appendingPathComponent(standardized.lastPathComponent).standardizedFileURL.path
    }

    /// 解析来自系统或外部应用（如寻光）的 URL：
    /// - `tabexplorer://open?path=...`：普通文件夹直接进入；文件或包进入父目录并高亮
    /// - `tabexplorer://reveal?path=...`：打开目标的父目录并高亮目标（文件、包或文件夹本身）
    /// - `file:///...`：普通文件夹直接进入；文件或包进入父目录并高亮
    public static func parse(url: URL, fileManager: FileManager = .default) -> ExternalOpenRequest? {
        if url.scheme?.lowercased() == urlScheme {
            guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
                return nil
            }
            let action = (components.host ?? "open").lowercased()
            let rawPath = components.queryItems?.first(where: { $0.name == "path" })?.value
                ?? (components.path.isEmpty ? nil : components.path)
            guard let rawPath, !rawPath.isEmpty else { return nil }
            let target = URL(fileURLWithPath: rawPath).standardizedFileURL
            switch action {
            case "reveal":
                return resolveReveal(target: target, fileManager: fileManager)
            case "open", "":
                return resolveOpen(target: target, fileManager: fileManager)
            default:
                return resolveOpen(target: target, fileManager: fileManager)
            }
        }

        if url.isFileURL {
            return resolveOpen(target: url.standardizedFileURL, fileManager: fileManager)
        }

        return nil
    }

    private static func resolveOpen(target: URL, fileManager: FileManager) -> ExternalOpenRequest? {
        guard let info = inspect(target: target, fileManager: fileManager) else {
            return fallbackParentIfExists(for: target, fileManager: fileManager)
        }
        if info.isNavigableFolder {
            return ExternalOpenRequest(directoryURL: target, selectURL: nil, requiresShowHidden: false)
        }
        return revealInParent(target: target, isHidden: info.isHidden)
    }

    private static func resolveReveal(target: URL, fileManager: FileManager) -> ExternalOpenRequest? {
        guard let info = inspect(target: target, fileManager: fileManager) else {
            return fallbackParentIfExists(for: target, fileManager: fileManager)
        }
        if target.path == "/" {
            return ExternalOpenRequest(directoryURL: target, selectURL: nil, requiresShowHidden: false)
        }
        return revealInParent(target: target, isHidden: info.isHidden)
    }

    private static func revealInParent(target: URL, isHidden: Bool) -> ExternalOpenRequest {
        let parent = target.deletingLastPathComponent().standardizedFileURL
        return ExternalOpenRequest(
            directoryURL: parent,
            selectURL: target,
            requiresShowHidden: isHidden
        )
    }

    private static func fallbackParentIfExists(for target: URL, fileManager: FileManager) -> ExternalOpenRequest? {
        let parent = target.deletingLastPathComponent().standardizedFileURL
        var isDir: ObjCBool = false
        if parent.path != target.path,
           fileManager.fileExists(atPath: parent.path, isDirectory: &isDir),
           isDir.boolValue
        {
            return ExternalOpenRequest(directoryURL: parent, selectURL: nil, requiresShowHidden: false)
        }
        return nil
    }

    private struct ItemInfo {
        let isNavigableFolder: Bool
        let isHidden: Bool
    }

    private static func inspect(target: URL, fileManager: FileManager) -> ItemInfo? {
        // 先检查路径本身是否存在（含悬空符号链接）
        let attrs = try? fileManager.attributesOfItem(atPath: target.path)
        var isDirObjC: ObjCBool = false
        let targetExists = fileManager.fileExists(atPath: target.path, isDirectory: &isDirObjC)
        guard attrs != nil || targetExists else { return nil }

        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .isHiddenKey, .isSymbolicLinkKey]
        let values = try? target.resourceValues(forKeys: keys)
        let isSymlink = values?.isSymbolicLink ?? ((attrs?[.type] as? FileAttributeType) == .typeSymbolicLink)
        var isDir = values?.isDirectory ?? isDirObjC.boolValue
        var isPkg = values?.isPackage ?? false

        // 符号链接指向可进入文件夹时，与 DirectoryLoader 保持一致
        if isSymlink && targetExists {
            let resolved = target.resolvingSymlinksInPath()
            let resolvedVals = try? resolved.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            isDir = resolvedVals?.isDirectory ?? isDirObjC.boolValue
            isPkg = resolvedVals?.isPackage ?? false
        }

        let name = target.lastPathComponent
        let isHidden = (values?.isHidden ?? false) || name.hasPrefix(".")
        return ItemInfo(isNavigableFolder: isDir && !isPkg, isHidden: isHidden)
    }
}
