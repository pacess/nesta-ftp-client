import AppKit
import NestaCore
import SwiftUI

/// Single text field prompt (new folder, rename).
struct TextPromptSheet: View {
    let title: String
    let initial: String
    let confirm: String
    let done: (String?) -> Void
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: title).font(.headline)
            TextField("", text: $text).textFieldStyle(.roundedBorder).frame(minWidth: 320).onSubmit(ok)
            HStack {
                Spacer()
                Button("common.cancel", role: .cancel) { done(nil) }.keyboardShortcut(.cancelAction)
                Button(confirm, action: ok).keyboardShortcut(.defaultAction).disabled(!valid)
            }
        }
        .padding(20)
        .onAppear { text = initial }
    }

    private var valid: Bool {
        let t = text.trimmingCharacters(in: .whitespaces)
        return !t.isEmpty && !t.contains("/") && t != "." && t != ".."
    }

    private func ok() { if valid { done(text.trimmingCharacters(in: .whitespaces)) } }
}

/// "Get Info" (§5.2 context menu).
struct InfoSheet: View {
    let item: RemoteItem
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label { Text(verbatim: item.name).font(.headline) } icon: {
                Image(systemName: item.isDirectory ? "folder" : "doc")
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                row("info.path", item.path)
                row("info.kind", item.isDirectory ? String(localized: "filelist.kind.folder") : String(localized: "info.file"))
                if let s = item.size {
                    row("info.size", "\(ByteCountFormatter.string(fromByteCount: Int64(clamping: s), countStyle: .file)) (\(s.formatted()) bytes)")
                }
                if let c = item.created { row("info.created", c.formatted(date: .long, time: .standard)) }
                if let m = item.modified { row("info.modified", m.formatted(date: .long, time: .standard)) }
                if let p = item.permissions { row("info.permissions", String(format: "%o", p)) }
                if item.isSymlink { row("info.symlink", String(localized: "common.yes")) }
            }
            HStack { Spacer(); Button("common.ok", action: done).keyboardShortcut(.defaultAction) }
        }
        .padding(20)
        .frame(minWidth: 420)
    }

    private func row(_ key: LocalizedStringKey, _ value: String) -> some View {
        GridRow {
            Text(key).foregroundStyle(.secondary)
            Text(verbatim: value).textSelection(.enabled)
        }
    }
}

/// Existing file at the destination (§7.2): overwrite / skip / rename, apply to all, overwrite if newer.
struct ConflictSheet: View {
    let question: ConflictQuestion
    let answer: (ConflictAnswer) -> Void
    @State private var applyToAll = false
    @State private var onlyIfNewer = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label { Text("conflict.title \(question.name)").font(.headline) } icon: { Image(systemName: "doc.on.doc") }
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                GridRow {
                    Text("")
                    Text("filelist.column.size").foregroundStyle(.secondary)
                    Text("filelist.column.modified").foregroundStyle(.secondary)
                }
                GridRow {
                    Text("conflict.source")
                    Text(verbatim: fmtSize(question.sourceSize))
                    Text(verbatim: fmtDate(question.sourceDate))
                }
                GridRow {
                    Text("conflict.destination \(question.destinationLabel)")
                    Text(verbatim: fmtSize(question.destinationSize))
                    Text(verbatim: fmtDate(question.destinationDate))
                }
            }
            Toggle("conflict.onlyIfNewer", isOn: $onlyIfNewer)
            Toggle("conflict.applyToAll", isOn: $applyToAll)
            HStack {
                Button("conflict.skip") { answer(ConflictAnswer(choice: .skip, applyToAll: applyToAll)) }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("conflict.rename") { answer(ConflictAnswer(choice: .rename, applyToAll: applyToAll)) }
                Button("conflict.overwrite") {
                    answer(ConflictAnswer(choice: onlyIfNewer ? .overwriteIfNewer : .overwrite, applyToAll: applyToAll))
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 500)
    }

    private func fmtSize(_ s: UInt64?) -> String { s.map { ByteCountFormatter.string(fromByteCount: Int64(clamping: $0), countStyle: .file) } ?? "—" }
    private func fmtDate(_ d: Date?) -> String { d.map { $0.formatted(date: .abbreviated, time: .standard) } ?? "—" }
}

/// Optional local pane (§5.2): path, list, search; double-click / drag transfers to the server.
struct LocalPaneView: View {
    @ObservedObject var model: WindowModel
    @ObservedObject var browser: BrowserModel
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button(action: browser.goBack) { Image(systemName: "chevron.left") }
                    .disabled(!browser.canGoBack).help(Text("toolbar.back"))
                    .accessibilityLabel(Text("toolbar.back"))
                Button(action: browser.goForward) { Image(systemName: "chevron.right") }
                    .disabled(!browser.canGoForward).help(Text("toolbar.forward"))
                    .accessibilityLabel(Text("toolbar.forward"))
                Button(action: browser.goUp) { Image(systemName: "arrow.up") }
                    .disabled(!browser.canGoUp).help(Text("toolbar.up"))
                    .accessibilityLabel(Text("toolbar.up"))
                TextField(text: $browser.pathFieldText, prompt: Text("localpane.path")) { Text("localpane.path") }
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { browser.submitPathField() }
                    .accessibilityLabel(Text("localpane.path"))
                TextField(text: $browser.searchText, prompt: Text("toolbar.search.prompt")) { Text("toolbar.search.prompt") }
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 120)
                Button(action: browser.refresh) { Image(systemName: "arrow.clockwise") }
                    .help(Text("toolbar.refresh")).accessibilityLabel(Text("toolbar.refresh"))
            }
            .buttonStyle(.borderless)
            .padding(6)
            .background(Color(nsColor: theme.panelBackground))
            Divider()
            FileListView(items: browser.visibleItems, theme: theme, isLocal: true, handlers: handlers, generation: model.localGeneration)
        }
    }

    private var handlers: FileListHandlers {
        var h = FileListHandlers()
        h.onOpen = { model.openLocal($0) }
        h.onSelection = { sel in DispatchQueue.main.async { browser.selection = sel } }
        h.loadChildren = { await browser.children(of: $0) }
        h.acceptsDrops = { true }
        h.onDropFiles = { _, _ in }   // local → local copies are left to Finder
        h.onDropRemote = { payloads, dir in model.receiveRemoteIntoLocal(payloads, to: dir) }
        h.contextMenu = { model.localMenu($0) }
        return h
    }
}

/// Optional sidebar directory tree (§5.2), loaded on demand.
struct DirectoryTreeView: View {
    @ObservedObject var browser: BrowserModel
    let connected: Bool

    var body: some View {
        Group {
            if connected {
                List {
                    TreeNode(browser: browser, path: "/", name: "/")
                }
                .listStyle(.sidebar)
            } else {
                Text("sidebar.notConnected").font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .accessibilityLabel(Text("sidebar.title"))
    }
}

private struct TreeNode: View {
    @ObservedObject var browser: BrowserModel
    let path: String
    let name: String
    @State private var expanded = false
    @State private var children: [RemoteItem]?

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            if let children {
                ForEach(children.filter { $0.isDirectory && (browser.showHidden || !$0.isHidden) }
                    .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) { c in
                    TreeNode(browser: browser, path: c.path, name: c.name)
                }
            } else {
                ProgressView().controlSize(.small)
            }
        } label: {
            Label { Text(verbatim: name) } icon: { Image(systemName: "folder") }
                .fontWeight(browser.currentPath == path ? .semibold : .regular)
                .contentShape(Rectangle())
                .onTapGesture { Task { await browser.navigate(to: path) } }
        }
        .onChange(of: expanded) { open in
            if open && children == nil { Task { children = await browser.children(of: path) } }
        }
    }
}
