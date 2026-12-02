import Foundation
import AppKit
import UniformTypeIdentifiers
import QueryKit
import FindFastCore

@MainActor
public final class ResultsController: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    public private(set) var hits: [Hit] = []
    public var onOpen: ((Hit) -> Void)?
    public var onReveal: ((Hit) -> Void)?
    public var onRevealInFinder: ((Hit) -> Void)?
    public var onCopyPath: ((Hit) -> Void)?

    private let table: NSTableView
    private let iconCache = NSCache<NSString, NSImage>()

    public init(table: NSTableView) {
        self.table = table
        super.init()
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClick)
        table.rowHeight = 22
        table.allowsMultipleSelection = true

        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu
    }

    public func update(_ hits: [Hit]) {
        self.hits = hits
        table.reloadData()
        if !hits.isEmpty {
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
    }

    public func numberOfRows(in tableView: NSTableView) -> Int { hits.count }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < hits.count, let column = tableColumn else { return nil }
        let hit = hits[row]
        let identifier = column.identifier
        let cell: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView {
            cell = reused
        } else {
            cell = NSTableCellView()
            cell.identifier = identifier
            let field = NSTextField(labelWithString: "")
            field.lineBreakMode = .byTruncatingMiddle
            field.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(field)
            cell.textField = field

            if identifier.rawValue == "name" {
                let icon = NSImageView()
                icon.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(icon)
                cell.imageView = icon
                NSLayoutConstraint.activate([
                    icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                    icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    icon.widthAnchor.constraint(equalToConstant: 16),
                    icon.heightAnchor.constraint(equalToConstant: 16),
                    field.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
                ])
            } else {
                field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2).isActive = true
            }
            NSLayoutConstraint.activate([
                field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }

        switch identifier.rawValue {
        case "name":
            cell.textField?.stringValue = hit.name
            cell.textField?.font = .systemFont(ofSize: 13)
            cell.imageView?.image = icon(for: hit)
        case "path":
            cell.textField?.stringValue = hit.path
            cell.textField?.textColor = .secondaryLabelColor
            cell.textField?.font = .systemFont(ofSize: 12)
        case "size":
            cell.textField?.stringValue = Self.formatSize(hit.size)
            cell.textField?.alignment = .right
            cell.textField?.textColor = .secondaryLabelColor
            cell.textField?.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        case "date":
            cell.textField?.stringValue = Self.formatDate(hit.mtimeSec)
            cell.textField?.textColor = .secondaryLabelColor
            cell.textField?.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        default:
            break
        }
        return cell
    }

    @objc private func doubleClick() {
        let row = table.clickedRow
        guard row >= 0, row < hits.count else { return }
        onOpen?(hits[row])
    }

    public func openSelected() {
        let row = table.selectedRow >= 0 ? table.selectedRow : 0
        guard row < hits.count else { return }
        onOpen?(hits[row])
    }

    public func revealSelected() {
        let row = table.selectedRow >= 0 ? table.selectedRow : 0
        guard row < hits.count else { return }
        onReveal?(hits[row])
    }

    public var selectedHit: Hit? {
        let row = table.selectedRow
        return row >= 0 && row < hits.count ? hits[row] : hits.first
    }

    // MARK: - 右键菜单

    private var contextHit: Hit? {
        let clicked = table.clickedRow
        if clicked >= 0 && clicked < hits.count {
            return hits[clicked]
        }
        return selectedHit
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let clicked = table.clickedRow
        if clicked >= 0 && clicked < hits.count && !table.selectedRowIndexes.contains(clicked) {
            table.selectRowIndexes(IndexSet(integer: clicked), byExtendingSelection: false)
        }
        guard let hit = contextHit else { return }

        let hasTabExplorer = FileOpener.isTabExplorerInstalled
        let openTitle = (FileOpener.isNavigableDirectory(hit) && hasTabExplorer) ? "在折页中打开" : "打开"
        let openItem = NSMenuItem(title: openTitle, action: #selector(contextOpen), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        let revealTitle = hasTabExplorer ? "在折页中显示" : "在访达中显示"
        let revealItem = NSMenuItem(title: revealTitle, action: #selector(contextReveal), keyEquivalent: "")
        revealItem.target = self
        menu.addItem(revealItem)

        if hasTabExplorer {
            let finderItem = NSMenuItem(title: "在访达中显示", action: #selector(contextRevealInFinder), keyEquivalent: "")
            finderItem.target = self
            menu.addItem(finderItem)
        }

        menu.addItem(.separator())
        let copyItem = NSMenuItem(title: "复制路径", action: #selector(contextCopyPath), keyEquivalent: "")
        copyItem.target = self
        menu.addItem(copyItem)
    }

    @objc private func contextOpen() {
        guard let hit = contextHit else { return }
        onOpen?(hit)
    }

    @objc private func contextReveal() {
        guard let hit = contextHit else { return }
        onReveal?(hit)
    }

    @objc private func contextRevealInFinder() {
        guard let hit = contextHit else { return }
        onRevealInFinder?(hit)
    }

    @objc private func contextCopyPath() {
        guard let hit = contextHit else { return }
        if let onCopyPath {
            onCopyPath(hit)
        } else {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(hit.path, forType: .string)
        }
    }

    private func icon(for hit: Hit) -> NSImage {
        let key = (hit.name as NSString).pathExtension.lowercased() as NSString
        if let cached = iconCache.object(forKey: key) { return cached }
        let image: NSImage
        if hit.kind == .directory {
            image = NSWorkspace.shared.icon(for: .folder)
        } else if let type = UTType(filenameExtension: key as String) {
            image = NSWorkspace.shared.icon(for: type)
        } else {
            image = NSWorkspace.shared.icon(for: .data)
        }
        image.size = NSSize(width: 16, height: 16)
        iconCache.setObject(image, forKey: key)
        return image
    }

    public static func formatSize(_ bytes: Int64) -> String {
        if bytes <= 0 { return "0 B" }
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = Double(bytes)
        var unit = 0
        while value >= 1024, unit < units.count - 1 {
            value /= 1024
            unit += 1
        }
        if unit == 0 { return "\(bytes) B" }
        return String(format: "%.1f %@", value, units[unit])
    }

    public static func formatDate(_ seconds: Int64) -> String {
        guard seconds > 0 else { return "—" }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(seconds)))
    }
}
