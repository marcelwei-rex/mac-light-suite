import Foundation

public enum ClipboardMode: String, Sendable {
    case copy
    case cut
}

public enum FileTemplateGroup: String, Sendable {
    case office
    case diagram
    case textAndCode
}

public enum FileTemplate: CaseIterable, Sendable {
    // 办公与文档（纯开放标准 OOXML + 通用文本）
    case word
    case excel
    case powerpoint
    case markdown
    case plainText

    // 开源通用大纲与流程图
    case mermaid
    case opml

    // 数据与脚本
    case csv
    case html
    case json
    case yaml
    case python
    case shellScript

    public var group: FileTemplateGroup {
        switch self {
        case .word, .excel, .powerpoint, .markdown, .plainText:
            return .office
        case .mermaid, .opml:
            return .diagram
        case .csv, .html, .json, .yaml, .python, .shellScript:
            return .textAndCode
        }
    }

    public var menuTitle: String {
        switch self {
        case .word: return "Word 文稿 (.docx)"
        case .excel: return "Excel 表格 (.xlsx)"
        case .powerpoint: return "PPT 幻灯片 (.pptx)"
        case .markdown: return "Markdown 文档 (.md)"
        case .plainText: return "文本文档 (.txt)"
        case .mermaid: return "Mermaid 流程图 (.mmd)"
        case .opml: return "OPML 大纲 (.opml)"
        case .csv: return "CSV 表格 (.csv)"
        case .html: return "HTML 网页 (.html)"
        case .json: return "JSON 文件 (.json)"
        case .yaml: return "YAML 配置 (.yaml)"
        case .python: return "Python 脚本 (.py)"
        case .shellScript: return "Shell 脚本 (.sh)"
        }
    }

    public var fileExtension: String {
        switch self {
        case .word: return "docx"
        case .excel: return "xlsx"
        case .powerpoint: return "pptx"
        case .markdown: return "md"
        case .plainText: return "txt"
        case .mermaid: return "mmd"
        case .opml: return "opml"
        case .csv: return "csv"
        case .html: return "html"
        case .json: return "json"
        case .yaml: return "yaml"
        case .python: return "py"
        case .shellScript: return "sh"
        }
    }

    public var defaultFileName: String {
        switch self {
        case .word: return "新建文稿.docx"
        case .excel: return "新建表格.xlsx"
        case .powerpoint: return "新建幻灯片.pptx"
        case .markdown: return "新建文档.md"
        case .plainText: return "新建文本.txt"
        case .mermaid: return "新建流程图.mmd"
        case .opml: return "新建大纲.opml"
        case .csv: return "新建数据.csv"
        case .html: return "新建页面.html"
        case .json: return "data.json"
        case .yaml: return "config.yaml"
        case .python: return "script.py"
        case .shellScript: return "script.sh"
        }
    }

    public var initialContent: String {
        switch self {
        case .markdown: return "# 新建文档\n\n"
        case .plainText: return ""
        case .mermaid:
            return """
            flowchart LR
                A[开始] --> B[处理]
                B --> C[结束]
            """
        case .opml:
            return """
            <?xml version="1.0" encoding="UTF-8"?>
            <opml version="2.0">
              <head><title>新建大纲</title></head>
              <body>
                <outline text="主题">
                  <outline text="要点 1"/>
                  <outline text="要点 2"/>
                </outline>
              </body>
            </opml>
            """
        case .csv: return "\u{FEFF}列1,列2,列3\n"
        case .html:
            return """
            <!DOCTYPE html>
            <html lang="zh-CN">
            <head>
              <meta charset="UTF-8">
              <meta name="viewport" content="width=device-width, initial-scale=1.0">
              <title>新建页面</title>
            </head>
            <body>
              
            </body>
            </html>
            """
        case .json: return "{\n  \n}\n"
        case .yaml: return "# 配置文件\n\n"
        case .python: return "#!/usr/bin/env python3\n# -*- coding: utf-8 -*-\n\n"
        case .shellScript: return "#!/bin/bash\nset -euo pipefail\n\n"
        case .word, .excel, .powerpoint:
            return ""
        }
    }

    public var initialData: Data {
        switch self {
        case .word: return OpenOfficeTemplates.docx
        case .excel: return OpenOfficeTemplates.xlsx
        case .powerpoint: return OpenOfficeTemplates.pptx
        case .markdown, .plainText, .mermaid, .opml, .csv, .html, .json, .yaml, .python, .shellScript:
            return Data(initialContent.utf8)
        }
    }
}

/// 本机动态探测到的扩展模板（来自用户自定义模板目录或本机已装客户端，不打包进仓库）
public struct DynamicFileTemplate: Equatable, Sendable {
    public enum Source: Equatable, Sendable {
        case localFile(URL)
        case zipEntry(archivePath: String, entryName: String)
    }

    public let menuTitle: String
    public let defaultFileName: String
    public let fileExtension: String
    public let source: Source

    public init(menuTitle: String, defaultFileName: String, fileExtension: String, source: Source) {
        self.menuTitle = menuTitle
        self.defaultFileName = defaultFileName
        self.fileExtension = fileExtension
        self.source = source
    }
}

public enum FileOperationError: LocalizedError, Equatable, Sendable {
    case invalidName(String)
    case destinationExists(String)
    case cannotMoveIntoSelf(String)
    case sourceMissing(String)
    case underlying(String)

    public var errorDescription: String? {
        switch self {
        case .invalidName(let msg): return "名称无效：\(msg)"
        case .destinationExists(let name): return "目标位置已存在同名项目「\(name)」"
        case .cannotMoveIntoSelf(let name): return "不能把文件夹「\(name)」移动或复制到它自身内部"
        case .sourceMissing(let name): return "找不到源文件「\(name)」"
        case .underlying(let msg): return msg
        }
    }
}

public enum FileOperations {
    /// 生成不覆盖现有文件的唯一目标路径（保留扩展名，如 foo 2.md）
    public static func uniqueDestinationURL(in directory: URL, preferredName: String) -> URL {
        let fm = FileManager.default
        let candidate = directory.appendingPathComponent(preferredName)
        if !fm.fileExists(atPath: candidate.path) {
            return candidate
        }

        let nsName = preferredName as NSString
        let ext = nsName.pathExtension
        let stem = ext.isEmpty ? preferredName : nsName.deletingPathExtension

        var counter = 2
        while true {
            let nextName = ext.isEmpty ? "\(stem) \(counter)" : "\(stem) \(counter).\(ext)"
            let nextURL = directory.appendingPathComponent(nextName)
            if !fm.fileExists(atPath: nextURL.path) {
                return nextURL
            }
            counter += 1
        }
    }

    public static func paste(
        urls: [URL],
        mode: ClipboardMode,
        into destinationDirectory: URL
    ) throws -> [URL] {
        let fm = FileManager.default
        let destDir = destinationDirectory.standardizedFileURL
        var produced: [URL] = []

        for rawSource in urls {
            let source = rawSource.standardizedFileURL
            guard fm.fileExists(atPath: source.path) else {
                throw FileOperationError.sourceMissing(source.lastPathComponent)
            }

            // 防止把目录移入自身或其子目录
            if destDir.path == source.path || destDir.path.hasPrefix(source.path + "/") {
                throw FileOperationError.cannotMoveIntoSelf(source.lastPathComponent)
            }

            // 同目录剪切直接跳过，避免无意义重命名
            if mode == .cut && source.deletingLastPathComponent().standardizedFileURL == destDir {
                produced.append(source)
                continue
            }

            let target = uniqueDestinationURL(in: destDir, preferredName: source.lastPathComponent)
            do {
                switch mode {
                case .copy:
                    try fm.copyItem(at: source, to: target)
                case .cut:
                    if isSameVolume(source, destDir) {
                        try fm.moveItem(at: source, to: target)
                    } else {
                        try fm.copyItem(at: source, to: target)
                        try fm.removeItem(at: source)
                    }
                }
                produced.append(target)
            } catch {
                throw FileOperationError.underlying(error.localizedDescription)
            }
        }
        return produced
    }

    public static func createFolder(in directory: URL, baseName: String = "新建文件夹") throws -> URL {
        let target = uniqueDestinationURL(in: directory.standardizedFileURL, preferredName: baseName)
        do {
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
            return target
        } catch {
            throw FileOperationError.underlying(error.localizedDescription)
        }
    }

    public static func createFile(in directory: URL, template: FileTemplate) throws -> URL {
        try createCustomFile(
            in: directory,
            fileName: template.defaultFileName,
            initialData: template.initialData
        )
    }

    /// 用户自定义模板目录：~/Library/Application Support/TabExplorer/Templates/
    public static func userTemplatesDirectory() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport
            .appendingPathComponent("TabExplorer", isDirectory: true)
            .appendingPathComponent("Templates", isDirectory: true)
    }

    /// 动态探测本机扩展模板：
    /// 1. 若本机安装了坚果云客户端，自动启用大纲笔记 / 流程图 / 思维导图（按需从本地客户端提取，仓库不内嵌第三方资产）
    /// 2. 自动加载 ~/Library/Application Support/TabExplorer/Templates/ 下的用户自定义模板文件
    public static func discoverDynamicTemplates(
        userTemplatesDir: URL? = nil,
        nutstoreJavaDir: URL = URL(fileURLWithPath: "/Applications/Nutstore.app/Contents/Java")
    ) -> [DynamicFileTemplate] {
        let fm = FileManager.default
        var found: [DynamicFileTemplate] = []

        if let jars = try? fm.contentsOfDirectory(at: nutstoreJavaDir, includingPropertiesForKeys: nil),
           let jar = jars.first(where: { $0.lastPathComponent.hasPrefix("nutstore_client") && $0.pathExtension == "jar" })
        {
            found.append(contentsOf: [
                DynamicFileTemplate(
                    menuTitle: "大纲笔记 (.nol)",
                    defaultFileName: "新建大纲笔记.nol",
                    fileExtension: "nol",
                    source: .zipEntry(archivePath: jar.path, entryName: "nutstore/client/other/new_menu/template-blank.nol")
                ),
                DynamicFileTemplate(
                    menuTitle: "流程图 (.ngm)",
                    defaultFileName: "新建流程图.ngm",
                    fileExtension: "ngm",
                    source: .zipEntry(archivePath: jar.path, entryName: "nutstore/client/other/new_menu/template-blank.ngm")
                ),
                DynamicFileTemplate(
                    menuTitle: "思维导图 (.nbmx)",
                    defaultFileName: "新建思维导图.nbmx",
                    fileExtension: "nbmx",
                    source: .zipEntry(archivePath: jar.path, entryName: "nutstore/client/other/new_menu/template-blank.nbmx")
                ),
            ])
        }

        let customDir = userTemplatesDir ?? userTemplatesDirectory()
        if let files = try? fm.contentsOfDirectory(
            at: customDir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) {
            let sorted = files.sorted {
                $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
            }
            for file in sorted {
                let isRegular = (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
                guard isRegular else { continue }
                let ext = file.pathExtension
                let title = file.deletingPathExtension().lastPathComponent
                let label = ext.isEmpty ? title : "\(title) (.\(ext))"
                found.append(DynamicFileTemplate(
                    menuTitle: label,
                    defaultFileName: file.lastPathComponent,
                    fileExtension: ext,
                    source: .localFile(file.standardizedFileURL)
                ))
            }
        }

        return found
    }

    public static func createFile(in directory: URL, dynamicTemplate: DynamicFileTemplate) throws -> URL {
        let data: Data
        switch dynamicTemplate.source {
        case .localFile(let url):
            do {
                data = try Data(contentsOf: url)
            } catch {
                throw FileOperationError.underlying("无法读取自定义模板「\(url.lastPathComponent)」：\(error.localizedDescription)")
            }
        case .zipEntry(let archivePath, let entryName):
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            proc.arguments = ["-p", archivePath, entryName]
            let outPipe = Pipe()
            let errPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = errPipe
            do {
                try proc.run()
                let stdout = outPipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                guard proc.terminationStatus == 0, !stdout.isEmpty else {
                    throw FileOperationError.underlying("无法从本机应用读取模板「\(dynamicTemplate.defaultFileName)」")
                }
                data = stdout
            } catch let err as FileOperationError {
                throw err
            } catch {
                throw FileOperationError.underlying(error.localizedDescription)
            }
        }
        return try createCustomFile(in: directory, fileName: dynamicTemplate.defaultFileName, initialData: data)
    }

    public static func createCustomFile(
        in directory: URL,
        fileName: String,
        initialContent: String = ""
    ) throws -> URL {
        try createCustomFile(
            in: directory,
            fileName: fileName,
            initialData: Data(initialContent.utf8)
        )
    }

    public static func createCustomFile(
        in directory: URL,
        fileName: String,
        initialData: Data
    ) throws -> URL {
        let trimmed = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("/"), !trimmed.contains(":") else {
            throw FileOperationError.invalidName("文件名不能为空且不能包含 / 或 :")
        }
        let target = uniqueDestinationURL(in: directory.standardizedFileURL, preferredName: trimmed)
        do {
            try initialData.write(to: target, options: .withoutOverwriting)
            return target
        } catch {
            throw FileOperationError.underlying(error.localizedDescription)
        }
    }

    public static func rename(url: URL, to newName: String) throws -> URL {
        let source = url.standardizedFileURL
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != ".", trimmed != "..", !trimmed.contains("/"), !trimmed.contains(":") else {
            throw FileOperationError.invalidName("名称不能为空且不能包含 / 或 :")
        }
        let destination = source.deletingLastPathComponent().appendingPathComponent(trimmed)
        if destination.standardizedFileURL == source {
            return source
        }
        let fm = FileManager.default
        let isCaseOnlyChange = source.lastPathComponent.lowercased() == trimmed.lowercased()
        if !isCaseOnlyChange && fm.fileExists(atPath: destination.path) {
            throw FileOperationError.destinationExists(trimmed)
        }
        do {
            try fm.moveItem(at: source, to: destination)
            return destination.standardizedFileURL
        } catch {
            throw FileOperationError.underlying(error.localizedDescription)
        }
    }

    @discardableResult
    public static func moveToTrash(urls: [URL]) throws -> [URL] {
        let fm = FileManager.default
        var trashed: [URL] = []
        for url in urls {
            var resulting: NSURL?
            do {
                try fm.trashItem(at: url, resultingItemURL: &resulting)
                if let resultURL = resulting as URL? {
                    trashed.append(resultURL)
                }
            } catch {
                throw FileOperationError.underlying(error.localizedDescription)
            }
        }
        return trashed
    }

    public static func isSameVolume(_ a: URL, _ b: URL) -> Bool {
        let volA = try? a.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject
        let volB = try? b.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject
        guard let va = volA, let vb = volB else { return false }
        return va.isEqual(vb)
    }

    public static func formatByteCount(_ bytes: Int64?) -> String {
        guard let bytes else { return "--" }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB, .useTB]
        return formatter.string(fromByteCount: bytes)
    }
}
