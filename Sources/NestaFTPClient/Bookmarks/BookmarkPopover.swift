import SwiftUI

/// Bookmark popover (§5.1 item 2, §6). Empty in Prototype C; implemented in Phase 6.
struct BookmarkPopover: View {
    @ObservedObject var model: WindowModel
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("bookmarks.title").font(.headline)
            Text("bookmarks.empty")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 60)
            Divider()
            HStack {
                Button { } label: { Label("bookmarks.addCurrent", systemImage: "plus") }
                    .keyboardShortcut("d", modifiers: .command)
                    .disabled(!model.connection.isConnected)
                Spacer()
            }
            .buttonStyle(.borderless)
        }
        .padding(12)
        .frame(width: 280)
        .foregroundStyle(Color(nsColor: theme.panelText))
        .background(Color(nsColor: theme.panelBackground))
    }
}
