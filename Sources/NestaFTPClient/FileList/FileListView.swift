import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Finder-style list view backed by NSOutlineView (virtualized: smooth with 10,000+ rows).
struct FileListView: NSViewRepresentable {
    let items: [RemoteItem]
    let theme: Theme
    let showHidden: Bool
    let childrenProvider: (String) -> [RemoteItem]
    let onOpen: (RemoteItem) -> Void
    let onSelectionCount: (Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let outline = NSOutlineView()
        outline.style = .inset
        outline.usesAlternatingRowBackgroundColors = false
        outline.allowsMultipleSelection = true
        outline.allowsEmptySelection = true
        outline.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outline.rowSizeStyle = .default
        outline.autosaveName = "NestaFileList"
        outline.autosaveTableColumns = true
        outline.setAccessibilityLabel(String(localized: "filelist.accessibility"))

        for col in Column.allCases {
            let c = NSTableColumn(identifier: col.identifier)
            c.title = col.title
            c.minWidth = col.minWidth
            c.width = col.width
            c.sortDescriptorPrototype = NSSortDescriptor(key: col.rawValue, ascending: true)
            c.headerCell.alignment = col == .size ? .right : .left
            outline.addTableColumn(c)
            if col == .name { outline.outlineTableColumn = c }
        }
        outline.sortDescriptors = [NSSortDescriptor(key: Column.name.rawValue, ascending: true)]

        outline.dataSource = context.coordinator
        outline.delegate = context.coordinator
        outline.target = context.coordinator
        outline.doubleAction = #selector(Coordinator.doubleClicked(_:))

        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        context.coordinator.outline = outline
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let c = context.coordinator
        c.parent = self
        guard let outline = c.outline else { return }
        outline.backgroundColor = theme.listBackground
        scroll.backgroundColor = theme.listBackground

        let themeChanged = c.lastTheme != theme
        let itemsChanged = c.lastItems != items || c.lastShowHidden != showHidden
        c.lastTheme = theme
        if itemsChanged {
            c.lastItems = items
            c.lastShowHidden = showHidden
            c.roots = items.map(Node.init)
            c.sortNodes(&c.roots, by: outline.sortDescriptors)
            outline.reloadData()
            onSelectionCount(outline.selectedRowIndexes.count)
        } else if themeChanged {
            outline.reloadData()
        }
    }

    // MARK: - Columns

    enum Column: String, CaseIterable {
        case name, size, kind, modified

        var identifier: NSUserInterfaceItemIdentifier { .init(rawValue) }
        var title: String {
            switch self {
            case .name: return String(localized: "filelist.column.name")
            case .size: return String(localized: "filelist.column.size")
            case .kind: return String(localized: "filelist.column.kind")
            case .modified: return String(localized: "filelist.column.modified")
            }
        }
        var width: CGFloat {
            switch self { case .name: return 320; case .size: return 90; case .kind: return 150; case .modified: return 170 }
        }
        var minWidth: CGFloat {
            switch self { case .name: return 140; case .size: return 60; case .kind: return 80; case .modified: return 100 }
        }
    }

    /// Reference wrapper required by NSOutlineView for stable item identity.
    final class Node {
        let item: RemoteItem
        var children: [Node]?   // nil = not loaded yet (loaded on expand)
        init(_ item: RemoteItem) { self.item = item }

        lazy var kind: String = {
            if item.isDirectory { return String(localized: "filelist.kind.folder") }
            let ext = (item.name as NSString).pathExtension
            return UTType(filenameExtension: ext)?.localizedDescription
                ?? String(localized: "filelist.kind.document")
        }()

        lazy var icon: NSImage = {
            if item.isDirectory { return NSWorkspace.shared.icon(for: .folder) }
            let ext = (item.name as NSString).pathExtension
            return NSWorkspace.shared.icon(for: UTType(filenameExtension: ext) ?? .data)
        }()
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
        var parent: FileListView?
        weak var outline: NSOutlineView?
        var roots: [Node] = []
        var lastItems: [RemoteItem] = []
        var lastShowHidden = false
        var lastTheme: Theme?

        private static let sizeFormatter: ByteCountFormatter = {
            let f = ByteCountFormatter()
            f.countStyle = .file
            return f
        }()

        private static let dateFormatter: DateFormatter = {
            let f = DateFormatter()
            f.dateStyle = .medium
            f.timeStyle = .short
            f.doesRelativeDateFormatting = true
            return f
        }()

        private func children(of item: Any?) -> [Node] {
            guard let node = item as? Node else { return roots }
            if node.children == nil, let parent {
                var kids = parent.childrenProvider(node.item.path).map(Node.init)
                sortNodes(&kids, by: outline?.sortDescriptors ?? [])
                node.children = kids
            }
            return node.children ?? []
        }

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            children(of: item).count
        }

        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            children(of: item)[index]
        }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            (item as? Node)?.item.isDirectory ?? false
        }

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let node = item as? Node, let tableColumn,
                  let col = Column(rawValue: tableColumn.identifier.rawValue) else { return nil }
            let theme = parent?.theme ?? .neutral
            let id = NSUserInterfaceItemIdentifier("cell.\(col.rawValue)")
            let cell = (outlineView.makeView(withIdentifier: id, owner: self) as? NSTableCellView) ?? makeCell(id: id, withImage: col == .name)

            switch col {
            case .name:
                cell.textField?.stringValue = node.item.name
                cell.imageView?.image = node.icon
                cell.textField?.textColor = theme.listText
            case .size:
                cell.textField?.stringValue = node.item.isDirectory ? "—"
                    : Self.sizeFormatter.string(fromByteCount: Int64(clamping: node.item.size ?? 0))
                cell.textField?.alignment = .right
                cell.textField?.textColor = theme.listSecondaryText
            case .kind:
                cell.textField?.stringValue = node.kind
                cell.textField?.textColor = theme.listSecondaryText
            case .modified:
                cell.textField?.stringValue = Self.dateFormatter.string(from: node.item.modified)
                cell.textField?.textColor = theme.listSecondaryText
            }
            return cell
        }

        private func makeCell(id: NSUserInterfaceItemIdentifier, withImage: Bool) -> NSTableCellView {
            let cell = NSTableCellView()
            cell.identifier = id
            let tf = NSTextField(labelWithString: "")
            tf.lineBreakMode = .byTruncatingMiddle
            tf.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(tf)
            cell.textField = tf
            if withImage {
                let iv = NSImageView()
                iv.translatesAutoresizingMaskIntoConstraints = false
                iv.imageScaling = .scaleProportionallyUpOrDown
                cell.addSubview(iv)
                cell.imageView = iv
                NSLayoutConstraint.activate([
                    iv.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                    iv.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    iv.widthAnchor.constraint(equalToConstant: 16),
                    iv.heightAnchor.constraint(equalToConstant: 16),
                    tf.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 6),
                ])
            } else {
                tf.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2).isActive = true
            }
            NSLayoutConstraint.activate([
                tf.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            return cell
        }

        func outlineView(_ outlineView: NSOutlineView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            sortNodes(&roots, by: outlineView.sortDescriptors)
            outlineView.reloadData()
        }

        func outlineViewSelectionDidChange(_ notification: Notification) {
            parent?.onSelectionCount(outline?.selectedRowIndexes.count ?? 0)
        }

        @objc func doubleClicked(_ sender: NSOutlineView) {
            guard sender.clickedRow >= 0, let node = sender.item(atRow: sender.clickedRow) as? Node else { return }
            parent?.onOpen(node.item)
        }

        func sortNodes(_ nodes: inout [Node], by descriptors: [NSSortDescriptor]) {
            guard let d = descriptors.first, let col = Column(rawValue: d.key ?? "") else { return }
            let asc = d.ascending
            nodes.sort { a, b in
                let ordered: Bool
                switch col {
                case .name:
                    ordered = a.item.name.localizedStandardCompare(b.item.name) == .orderedAscending
                case .size:
                    ordered = (a.item.size ?? 0) < (b.item.size ?? 0)
                case .kind:
                    ordered = a.kind.localizedStandardCompare(b.kind) == .orderedAscending
                case .modified:
                    ordered = a.item.modified < b.item.modified
                }
                return asc ? ordered : !ordered
            }
            for n in nodes where n.children != nil { sortNodes(&n.children!, by: descriptors) }
        }
    }
}
