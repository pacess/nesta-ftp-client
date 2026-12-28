import AppKit
import NestaCore
import SwiftUI

/// Bookmark popover (§5.1 item 2, §6): open, add current (Cmd+D), rename / edit, delete, reorder.
struct BookmarkPopover: View {
    @ObservedObject var model: WindowModel
    @ObservedObject var store: BookmarkStore
    @Environment(\.theme) private var theme
    @State private var confirmDelete: Bookmark?

    private var profileID: UUID? { model.session.profile?.id }

    var body: some View {
        let list = store.visible(for: profileID)
        VStack(alignment: .leading, spacing: 8) {
            Text("bookmarks.title").font(.headline)
            if list.isEmpty {
                Text("bookmarks.empty").font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 60)
            } else {
                List {
                    ForEach(list) { b in
                        row(b)
                            .contextMenu {
                                Button("bookmarks.open") { model.open(b) }
                                Button("bookmarks.edit") { model.showBookmarks = false; model.sheet = .bookmarkEditor(b, isNew: false) }
                                Divider()
                                Button("bookmarks.delete", role: .destructive) { confirmDelete = b }
                            }
                    }
                    .onMove { store.move(visibleFor: profileID, from: $0, to: $1) }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .frame(height: min(300, CGFloat(list.count) * 40 + 8))
            }
            Divider()
            HStack {
                Button { model.showBookmarks = false; model.addBookmarkForCurrentPath() } label: {
                    Label("bookmarks.addCurrent", systemImage: "plus")
                }
                .keyboardShortcut("d", modifiers: .command)
                Spacer()
            }
            .buttonStyle(.borderless)
        }
        .padding(12)
        .frame(width: 320)
        .foregroundStyle(Color(nsColor: theme.panelText))
        .background(Color(nsColor: theme.panelBackground))
        .confirmationDialog(Text("bookmarks.delete.confirm \(confirmDelete?.name ?? String())"),
                            isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button("bookmarks.delete", role: .destructive) {
                if let b = confirmDelete { store.delete(b) }
                confirmDelete = nil
            }
        }
    }

    private func row(_ b: Bookmark) -> some View {
        HStack(spacing: 8) {
            Image(systemName: b.remotePath != nil ? "bookmark.fill" : "folder").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: b.name)
                Text(verbatim: [b.remotePath, b.localPath.map { "💻 " + ($0 as NSString).abbreviatingWithTildeInPath }]
                    .compactMap { $0 }.joined(separator: "  ·  "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if let pid = b.profileID, pid != profileID, let p = ProfileStore.shared.profile(pid) {
                Text(verbatim: p.name).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { model.open(b) }
    }
}

/// Add / edit bookmark: name, remote path, local path, profile binding (§6).
struct BookmarkEditorView: View {
    @State var bookmark: Bookmark
    let isNew: Bool
    let currentProfile: Profile?
    let done: () -> Void
    @ObservedObject private var profiles = ProfileStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                TextField("bookmark.name", text: $bookmark.name)
                TextField("bookmark.remotePath", text: Binding(get: { bookmark.remotePath ?? "" }, set: { bookmark.remotePath = $0 }))
                HStack {
                    TextField("bookmark.localPath", text: Binding(get: { bookmark.localPath ?? "" }, set: { bookmark.localPath = $0 }))
                    Button("profile.choose") {
                        let panel = NSOpenPanel()
                        panel.canChooseFiles = false
                        panel.canChooseDirectories = true
                        if panel.runModal() == .OK, let u = panel.url { bookmark.localPath = u.path }
                    }
                }
                Picker("bookmark.profile", selection: $bookmark.profileID) {
                    Text("bookmark.profile.none").tag(UUID?.none)
                    ForEach(profiles.profiles) { Text(verbatim: $0.name).tag(Optional($0.id)) }
                }
                Text("bookmark.profile.note").font(.caption).foregroundStyle(.secondary)
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("common.cancel", role: .cancel, action: done).keyboardShortcut(.cancelAction)
                Button(isNew ? "bookmarks.add" : "common.save") {
                    BookmarkStore.shared.upsert(bookmark)
                    done()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(bookmark.name.trimmingCharacters(in: .whitespaces).isEmpty
                          || ((bookmark.remotePath ?? "").isEmpty && (bookmark.localPath ?? "").isEmpty)
                          || (!(bookmark.remotePath ?? "").isEmpty && bookmark.profileID == nil))
            }
            .padding(14)
        }
        .frame(width: 480)
    }
}
