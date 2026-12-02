import Foundation
import UniformTypeIdentifiers

public struct FileEntry: Identifiable, Hashable, Sendable {
    public let url: URL
    public let name: String
    public let isDirectory: Bool
    public let isPackage: Bool
    public let isHidden: Bool
    public let isSymlink: Bool
    public let size: Int64?
    public let modifiedDate: Date?
    public let typeDescription: String

    public var id: String { url.standardizedFileURL.path }

    /// 像普通文件夹一样可双击/回车进入（排除 .app 等 bundle 包）
    public var isNavigableFolder: Bool {
        isDirectory && !isPackage
    }

    /// 掠影 (KuaiTu) 支持看图的文件后缀集合
    public static let supportedImageExtensions: Set<String> = [
        "jpg", "jpeg", "jpe", "jfif", "png",
        "heic", "heif", "webp", "gif", "bmp",
        "tif", "tiff", "avif",
        "svg", "ico", "icns",
        "dng", "cr2", "cr3", "nef", "arw", "orf", "rw2", "raf",
    ]

    /// 是否为可交给掠影直接打开/预览的图片文件
    public var isSupportedImage: Bool {
        !isDirectory && !isPackage && Self.supportedImageExtensions.contains(url.pathExtension.lowercased())
    }

    public init(
        url: URL,
        name: String,
        isDirectory: Bool,
        isPackage: Bool = false,
        isHidden: Bool = false,
        isSymlink: Bool = false,
        size: Int64? = nil,
        modifiedDate: Date? = nil,
        typeDescription: String = ""
    ) {
        self.url = url.standardizedFileURL
        self.name = name
        self.isDirectory = isDirectory
        self.isPackage = isPackage
        self.isHidden = isHidden
        self.isSymlink = isSymlink
        self.size = size
        self.modifiedDate = modifiedDate
        self.typeDescription = typeDescription
    }
}

public enum SortKey: String, Codable, CaseIterable, Sendable {
    case name
    case modifiedDate
    case size
    case kind
}

public enum SortOrder: String, Codable, Sendable {
    case ascending
    case descending

    public mutating func toggle() {
        self = (self == .ascending) ? .descending : .ascending
    }
}

public enum FileSorter {
    /// 始终保证文件夹排在文件前面（Windows 资源管理器习惯）
    public static func sort(
        _ entries: [FileEntry],
        by key: SortKey,
        order: SortOrder,
        foldersFirst: Bool = true
    ) -> [FileEntry] {
        entries.sorted { lhs, rhs in
            if foldersFirst && lhs.isNavigableFolder != rhs.isNavigableFolder {
                return lhs.isNavigableFolder
            }

            let cmp: ComparisonResult
            switch key {
            case .name:
                cmp = lhs.name.localizedStandardCompare(rhs.name)
            case .modifiedDate:
                let lDate = lhs.modifiedDate ?? .distantPast
                let rDate = rhs.modifiedDate ?? .distantPast
                if lDate == rDate {
                    cmp = lhs.name.localizedStandardCompare(rhs.name)
                } else {
                    cmp = lDate < rDate ? .orderedAscending : .orderedDescending
                }
            case .size:
                let lSize = lhs.isNavigableFolder ? -1 : (lhs.size ?? -1)
                let rSize = rhs.isNavigableFolder ? -1 : (rhs.size ?? -1)
                if lSize == rSize {
                    cmp = lhs.name.localizedStandardCompare(rhs.name)
                } else {
                    cmp = lSize < rSize ? .orderedAscending : .orderedDescending
                }
            case .kind:
                let kindCmp = lhs.typeDescription.localizedStandardCompare(rhs.typeDescription)
                cmp = (kindCmp == .orderedSame)
                    ? lhs.name.localizedStandardCompare(rhs.name)
                    : kindCmp
            }

            if cmp == .orderedSame {
                return lhs.url.path < rhs.url.path
            }
            return order == .ascending ? (cmp == .orderedAscending) : (cmp == .orderedDescending)
        }
    }
}

public enum DirectoryLoader {
    private static let resourceKeys: [URLResourceKey] = [
        .nameKey,
        .isDirectoryKey,
        .isPackageKey,
        .isHiddenKey,
        .isSymbolicLinkKey,
        .fileSizeKey,
        .contentModificationDateKey,
        .localizedTypeDescriptionKey,
    ]

    public static func load(directory url: URL, showHidden: Bool) throws -> [FileEntry] {
        let fm = FileManager.default
        let options: FileManager.DirectoryEnumerationOptions = showHidden ? [] : [.skipsHiddenFiles]
        let urls = try fm.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: resourceKeys,
            options: options
        )

        var entries: [FileEntry] = []
        entries.reserveCapacity(urls.count)

        for itemURL in urls {
            let values = try? itemURL.resourceValues(forKeys: Set(resourceKeys))
            let isSymlink = values?.isSymbolicLink ?? false
            var isDir = values?.isDirectory ?? false
            var isPkg = values?.isPackage ?? false

            // 符号链接指向目录时，按可进入文件夹处理
            if isSymlink && !isDir {
                let resolved = itemURL.resolvingSymlinksInPath()
                let resolvedVals = try? resolved.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                isDir = resolvedVals?.isDirectory ?? false
                isPkg = resolvedVals?.isPackage ?? false
            }

            let name = values?.name ?? itemURL.lastPathComponent
            let isHidden = values?.isHidden ?? name.hasPrefix(".")
            let size = (isDir && !isPkg) ? nil : values?.fileSize.map(Int64.init)
            let modified = values?.contentModificationDate
            let typeDesc = values?.localizedTypeDescription ?? (isDir ? "文件夹" : "文稿")

            entries.append(FileEntry(
                url: itemURL,
                name: name,
                isDirectory: isDir,
                isPackage: isPkg,
                isHidden: isHidden,
                isSymlink: isSymlink,
                size: size,
                modifiedDate: modified,
                typeDescription: typeDesc
            ))
        }

        return entries
    }

    public static func filter(_ entries: [FileEntry], query: String) -> [FileEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return entries }
        let terms = trimmed.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !terms.isEmpty else { return entries }

        return entries.filter { entry in
            let lowered = entry.name.lowercased()
            return terms.allSatisfy { term in
                if lowered.contains(term) { return true }
                // 纯 ASCII 短关键词支持子序列匹配（如 "rm" 匹配 "README.md"）
                guard term.allSatisfy({ $0.isASCII }) && term.count >= 2 else { return false }
                return isSubsequence(term, of: lowered)
            }
        }
    }

    private static func isSubsequence(_ needle: String, of haystack: String) -> Bool {
        var needleIdx = needle.startIndex
        for ch in haystack {
            if ch == needle[needleIdx] {
                needleIdx = needle.index(after: needleIdx)
                if needleIdx == needle.endIndex {
                    return true
                }
            }
        }
        return false
    }

    public static func makeEntry(for url: URL) -> FileEntry? {
        let standardized = url.standardizedFileURL
        guard FileManager.default.fileExists(atPath: standardized.path) else { return nil }
        let values = try? standardized.resourceValues(forKeys: Set(resourceKeys))
        let isSymlink = values?.isSymbolicLink ?? false
        let isDir = values?.isDirectory ?? false
        let isPkg = values?.isPackage ?? false
        let name = values?.name ?? standardized.lastPathComponent
        let isHidden = values?.isHidden ?? name.hasPrefix(".")
        let size = (isDir && !isPkg) ? nil : values?.fileSize.map(Int64.init)
        return FileEntry(
            url: standardized,
            name: name,
            isDirectory: isDir,
            isPackage: isPkg,
            isHidden: isHidden,
            isSymlink: isSymlink,
            size: size,
            modifiedDate: values?.contentModificationDate,
            typeDescription: values?.localizedTypeDescription ?? (isDir ? "文件夹" : "文稿")
        )
    }

    public static func displayName(for directoryURL: URL) -> String {
        let standardized = directoryURL.standardizedFileURL
        if standardized.path == "/" {
            return FileManager.default.displayName(atPath: "/")
        }
        let name = standardized.lastPathComponent
        return name.isEmpty ? standardized.path : name
    }
}
