import AppKit
import NestaCore
import SwiftUI
import UniformTypeIdentifiers

extension NSPasteboard.PasteboardType {
    /// Window-to-window drag (§8): source window, profile and paths. Different from Finder's file promise type.
    static let nestaRemoteItems = NSPasteboard.PasteboardType("com.nesta.ftpclient.remote-items")
}

/// Payload of a window-to-window drag.
struct RemoteDragPayload: Codable {
    struct Item: Codable {
        let path: String
        let name: String
        let isDirectory: Bool
        let size: UInt64?
        let modified: Date?
        var created: Date? = nil
    }
    let windowID: UUID
    let profileID: UUID?
    let profileName: String
    let items: [Item]

    var remoteItems: [RemoteItem] {
        items.map { RemoteItem(path: $0.path, name: $0.name, isDirectory: $0.isDirectory, size: $0.size,
                               modified: $0.modified, created: $0.created) }
    }
}

struct ContextAction {
    let title: String
    let enabled: Bool
    let action: () -> Void
    static let separator = ContextAction(title: "-", enabled: false, action: {})
}

/// Everything the list needs from its owner.
struct FileListHandlers {
    var onOpen: (RemoteItem) -> Void = { _ in }
    var onSelection: ([RemoteItem]) -> Void = { _ in }
    var loadChildren: (String) async -> [RemoteItem] = { _ in [] }
    /// nil = drops refused (e.g. not connected); otherwise the reason is shown when refused.
    var acceptsDrops: () -> Bool = { false }
    var onRefusedDrop: () -> Void = {}
    /// Files from Finder or the local pane. Target folder path, or nil for the current folder.
    var onDropFiles: ([URL], String?) -> Void = { _, _ in }
    /// Items dragged from another window's server list.
    var onDropRemote: ([RemoteDragPayload], String?) -> Void = { _, _ in }
    /// Drag source: remote list → file promises + payload; local pane → file URLs.
    var remoteSource: (() -> (windowID: UUID, profileID: UUID?, profileName: String))?
    /// Called by Finder after a drop with the final URL; complete when the download finishes.
    var promiseDownload: (RemoteItem, URL, @escaping (Error?) -> Void) -> Void = { _, _, c in c(nil) }
    var contextMenu: ([RemoteItem]) -> [ContextAction] = { _ in [] }
}

/// Finder-style list backed by NSOutlineView (virtualized: smooth with 10,000+ rows, §5.2).
struct FileListView: NSViewRepresentable {
    let items: [RemoteItem]
    let theme: Theme
    let isLocal: Bool
    let handlers: FileListHandlers
    /// Changes whenever the listing should be rebuilt even if `items` is equal (refresh).
    let generation: Int

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let outline = FileOutlineView()
        outline.style = .inset
        outline.usesAlternatingRowBackgroundColors = false
        outline.allowsMultipleSelection = true
        outline.allowsEmptySelection = true
        outline.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outline.autosaveName = isLocal ? "NestaLocalList" : "NestaFileList"
        outline.autosaveTableColumns = true
        outline.setAccessibilityLabel(String(localized: isLocal ? "filelist.accessibility.local" : "filelist.accessibility"))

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
        outline.registerForDraggedTypes([.fileURL, .nestaRemoteItems])
        outline.setDraggingSourceOperationMask(.copy, forLocal: false)
        outline.setDraggingSourceOperationMask(.copy, forLocal: true)
        outline.draggingDestinationFeedbackStyle = .regular
        let menu = NSMenu()
        menu.delegate = context.coordinator
        outline.menu = menu

        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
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
        c.lastTheme = theme
        if c.lastItems != items || c.lastGeneration != generation {
            c.lastItems = items
            c.lastGeneration = generation
            c.roots = items.map(Node.init)
            c.sortNodes(&c.roots, by: outline.sortDescriptors)
            outline.reloadData()
            c.reportSelection()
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
        var children: [Node]?   // nil = not loaded yet
        var loading = false
        init(_ item: RemoteItem) { self.item = item }

        lazy var kind: String = {
            if item.isDirectory { return String(localized: "filelist.kind.folder") }
            let ext = (item.name as NSString).pathExtension
            return UTType(filenameExtension: ext)?.localizedDescription ?? String(localized: "filelist.kind.document")
        }()

        lazy var icon: NSImage = {
            if item.isDirectory { return NSWorkspace.shared.icon(for: .folder) }
            let ext = (item.name as NSString).pathExtension
            return NSWorkspace.shared.icon(for: UTType(filenameExtension: ext) ?? .data)
        }()

        var utType: UTType {
            item.isDirectory ? .folder : (UTType(filenameExtension: (item.name as NSString).pathExtension) ?? .data)
        }
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate, NSFilePromiseProviderDelegate {
        var parent: FileListView?
        weak var outline: NSOutlineView?
        var roots: [Node] = []
        var lastItems: [RemoteItem] = []
        var lastGeneration = -1
        var lastTheme: Theme?
        private let promiseQueue: OperationQueue = {
            let q = OperationQueue()
            q.name = "nesta.filepromise"
            q.qualityOfService = .userInitiated
            return q
        }()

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
            if node.children == nil { loadChildren(node) }
            return node.children ?? []
        }

        /// Loads a folder's children on demand (§5.2 lazy loading), then expands it.
        private func loadChildren(_ node: Node) {
            guard !node.loading, let parent else { return }
            node.loading = true
            Task { @MainActor in
                var kids = await parent.handlers.loadChildren(node.item.path).map(Node.init)
                sortNodes(&kids, by: outline?.sortDescriptors ?? [])
                node.children = kids
                node.loading = false
                outline?.reloadItem(node, reloadChildren: true)
                outline?.expandItem(node)
            }
        }

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { children(of: item).count }
        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { children(of: item)[index] }
        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { (item as? Node)?.item.isDirectory ?? false }

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let node = item as? Node, let tableColumn, let col = Column(rawValue: tableColumn.identifier.rawValue) else { return nil }
            let theme = parent?.theme ?? .neutral
            let id = NSUserInterfaceItemIdentifier("cell.\(col.rawValue)")
            let cell = (outlineView.makeView(withIdentifier: id, owner: self) as? NSTableCellView) ?? makeCell(id: id, withImage: col == .name)
            switch col {
            case .name:
                cell.textField?.stringValue = node.item.name
                cell.textField?.toolTip = node.item.path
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
                cell.textField?.stringValue = node.item.modified.map { Self.dateFormatter.string(from: $0) } ?? "—"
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

        func outlineViewSelectionDidChange(_ notification: Notification) { reportSelection() }

        func reportSelection() {
            guard let outline else { return }
            let sel = outline.selectedRowIndexes.compactMap { (outline.item(atRow: $0) as? Node)?.item }
            parent?.handlers.onSelection(sel)
        }

        @objc func doubleClicked(_ sender: NSOutlineView) {
            guard sender.clickedRow >= 0, let node = sender.item(atRow: sender.clickedRow) as? Node else { return }
            parent?.handlers.onOpen(node.item)
        }

        func sortNodes(_ nodes: inout [Node], by descriptors: [NSSortDescriptor]) {
            guard let d = descriptors.first, let col = Column(rawValue: d.key ?? "") else { return }
            let asc = d.ascending
            nodes.sort { a, b in
                let ordered: Bool
                switch col {
                case .name: ordered = a.item.name.localizedStandardCompare(b.item.name) == .orderedAscending
                case .size: ordered = (a.item.size ?? 0) < (b.item.size ?? 0)
                case .kind: ordered = a.kind.localizedStandardCompare(b.kind) == .orderedAscending
                case .modified: ordered = (a.item.modified ?? .distantPast) < (b.item.modified ?? .distantPast)
                }
                return asc ? ordered : !ordered
            }
            for n in nodes where n.children != nil { sortNodes(&n.children!, by: descriptors) }
        }

        // MARK: Context menu

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let outline, let parent else { return }
            var targets: [RemoteItem] = []
            let clicked = outline.clickedRow
            if clicked >= 0 {
                if !outline.selectedRowIndexes.contains(clicked) {
                    outline.selectRowIndexes(IndexSet(integer: clicked), byExtendingSelection: false)
                }
                targets = outline.selectedRowIndexes.compactMap { (outline.item(atRow: $0) as? Node)?.item }
            }
            for a in parent.handlers.contextMenu(targets) {
                if a.title == "-" { menu.addItem(.separator()); continue }
                let item = NSMenuItem(title: a.title, action: a.enabled ? #selector(menuAction(_:)) : nil, keyEquivalent: "")
                item.target = self
                item.representedObject = ActionBox(a.action)
                item.isEnabled = a.enabled
                menu.addItem(item)
            }
        }

        final class ActionBox { let run: () -> Void; init(_ r: @escaping () -> Void) { run = r } }
        @objc func menuAction(_ sender: NSMenuItem) { (sender.representedObject as? ActionBox)?.run() }

        // MARK: Drag source

        func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
            guard let node = item as? Node, let parent else { return nil }
            if parent.isLocal {
                return NSURL(fileURLWithPath: node.item.path)
            }
            guard let src = parent.handlers.remoteSource?() else { return nil }
            let provider = RemoteFilePromiseProvider(fileType: node.utType.identifier, delegate: self)
            provider.item = node.item
            let payload = RemoteDragPayload(windowID: src.windowID, profileID: src.profileID, profileName: src.profileName,
                                            items: [.init(path: node.item.path, name: RemotePath.name(node.item.path),
                                                          isDirectory: node.item.isDirectory, size: node.item.size,
                                                          modified: node.item.modified, created: node.item.created)])
            provider.payloadData = try? JSONEncoder().encode(payload)
            return provider
        }

        nonisolated func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
            let p = provider as? RemoteFilePromiseProvider
            return p?.item.map { RemotePath.name($0.path) } ?? "download"
        }

        nonisolated func operationQueue(for provider: NSFilePromiseProvider) -> OperationQueue { promiseQueue }

        /// Finder tells us where the file goes only after the drop; the download starts then (§7.4).
        /// Returns immediately; `completion` is called when the transfer finishes, so neither app blocks.
        nonisolated func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL,
                                             completionHandler: @escaping (Error?) -> Void) {
            guard let item = (provider as? RemoteFilePromiseProvider)?.item else { completionHandler(nil); return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.parent?.handlers.promiseDownload(item, url, completionHandler)
                }
            }
        }

        // MARK: Drop target

        private func targetFolder(_ item: Any?) -> String? {
            guard let node = item as? Node, node.item.isDirectory else { return nil }
            return node.item.path
        }

        func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?,
                         proposedChildIndex index: Int) -> NSDragOperation {
            guard let parent else { return [] }
            if info.draggingSource as? NSOutlineView === outlineView { return [] }   // no drops onto itself
            let pb = info.draggingPasteboard
            let hasRemote = pb.availableType(from: [.nestaRemoteItems]) != nil
            let hasFiles = pb.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            guard hasRemote || hasFiles else { return [] }
            if !parent.handlers.acceptsDrops() { return [] }
            if let node = item as? Node, node.item.isDirectory, index == NSOutlineViewDropOnItemIndex {
                return .copy   // highlight the folder under the cursor
            }
            outlineView.setDropItem(nil, dropChildIndex: NSOutlineViewDropOnItemIndex)
            return .copy
        }

        func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
            guard let parent else { return false }
            guard parent.handlers.acceptsDrops() else { parent.handlers.onRefusedDrop(); return false }
            let target = targetFolder(item)
            let pb = info.draggingPasteboard
            // Prefer the window-to-window type: a remote drag also carries file promises for Finder.
            let payloads = (pb.pasteboardItems ?? []).compactMap { pi -> RemoteDragPayload? in
                guard let d = pi.data(forType: .nestaRemoteItems) else { return nil }
                return try? JSONDecoder().decode(RemoteDragPayload.self, from: d)
            }
            if !payloads.isEmpty {
                parent.handlers.onDropRemote(payloads, target)
                return true
            }
            if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
                parent.handlers.onDropFiles(urls, target)
                return true
            }
            return false
        }

        func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession,
                         endedAt screenPoint: NSPoint, operation: NSDragOperation) {}
    }
}

/// File promise for Finder plus the window-to-window payload on the same pasteboard item.
final class RemoteFilePromiseProvider: NSFilePromiseProvider {
    var item: RemoteItem?
    var payloadData: Data?

    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        var types = super.writableTypes(for: pasteboard)
        if payloadData != nil { types.append(.nestaRemoteItems) }
        return types
    }

    override func writingOptions(forType type: NSPasteboard.PasteboardType, pasteboard: NSPasteboard) -> NSPasteboard.WritingOptions {
        type == .nestaRemoteItems ? [] : super.writingOptions(forType: type, pasteboard: pasteboard)
    }

    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        type == .nestaRemoteItems ? payloadData : super.pasteboardPropertyList(forType: type)
    }
}

/// Cmd+A selects all; Delete key asks to delete (handled through the context menu actions).
final class FileOutlineView: NSOutlineView {
    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point)
        if row < 0 { deselectAll(nil) }
        return super.menu(for: event)
    }
}
