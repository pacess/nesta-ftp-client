import SwiftUI

/// Toolbar, left → right (§5.1): Servers, Bookmarks, path field, Back / Forward / Up,
/// then (trailing) search, Refresh, New Folder, Transfers, Log, Settings.
struct MainToolbar: ToolbarContent {
    @ObservedObject var model: WindowModel
    let theme: Theme

    /// Toolbar items are recreated when the theme changes; otherwise SwiftUI keeps the old
    /// vibrancy for items whose own state did not change, and they look disabled on a tinted toolbar.
    private var themeID: String { theme.isTinted ? theme.chrome.description : "neutral" }

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button { model.showServers.toggle() } label: {
                Label("toolbar.servers", systemImage: "server.rack")
            }
            .help(Text("toolbar.servers.help"))
            .id(themeID)
            .accessibilityLabel(Text("toolbar.servers"))
            .popover(isPresented: $model.showServers, arrowEdge: .bottom) {
                ProfilePopover(model: model)
            }
        }

        ToolbarItem(placement: .navigation) {
            Button { model.showBookmarks.toggle() } label: {
                Label("toolbar.bookmarks", systemImage: "bookmark")
            }
            .keyboardShortcut("b", modifiers: [.command, .shift])
            .help(Text("toolbar.bookmarks.help"))
            .id(themeID)
            .accessibilityLabel(Text("toolbar.bookmarks"))
            .popover(isPresented: $model.showBookmarks, arrowEdge: .bottom) {
                BookmarkPopover(model: model)
            }
        }

        ToolbarItem(placement: .navigation) {
            PathField(model: model)
                .frame(minWidth: 160, idealWidth: 360, maxWidth: 640)
        }

        ToolbarItemGroup(placement: .navigation) {
            Button(action: model.goBack) { Label("toolbar.back", systemImage: "chevron.left") }
                .disabled(!model.canGoBack)
                .keyboardShortcut("[", modifiers: .command)
                .help(Text("toolbar.back.help"))
                .id(themeID)
                .accessibilityLabel(Text("toolbar.back"))
            Button(action: model.goForward) { Label("toolbar.forward", systemImage: "chevron.right") }
                .disabled(!model.canGoForward)
                .keyboardShortcut("]", modifiers: .command)
                .help(Text("toolbar.forward.help"))
                .id(themeID)
                .accessibilityLabel(Text("toolbar.forward"))
            Button(action: model.goUp) { Label("toolbar.up", systemImage: "arrow.up") }
                .disabled(!model.canGoUp)
                .keyboardShortcut(.upArrow, modifiers: .command)
                .help(Text("toolbar.up.help"))
                .id(themeID)
                .accessibilityLabel(Text("toolbar.up"))
        }

        ToolbarItemGroup(placement: .primaryAction) {
            Button(action: model.refresh) { Label("toolbar.refresh", systemImage: "arrow.clockwise") }
                .disabled(!model.connection.isConnected)
                .keyboardShortcut("r", modifiers: .command)
                .help(Text("toolbar.refresh.help"))
                .id(themeID)
                .accessibilityLabel(Text("toolbar.refresh"))

            Button {} label: { Label("toolbar.newFolder", systemImage: "folder.badge.plus") }
                .disabled(!model.connection.isConnected)
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .help(Text("toolbar.newFolder.help"))
                .id(themeID)
                .accessibilityLabel(Text("toolbar.newFolder"))

            Button { togglePanel(.queue) } label: {
                Label("toolbar.transfers", systemImage: "arrow.up.arrow.down.circle")
                    .overlay(alignment: .topTrailing) { badge }
            }
            .help(Text("toolbar.transfers.help"))
            .id(themeID)
            .accessibilityLabel(Text("toolbar.transfers"))
            .accessibilityValue(Text("toolbar.transfers.active \(model.activeTransfers)"))

            Button { togglePanel(.log) } label: { Label("toolbar.log", systemImage: "list.bullet.rectangle") }
                .keyboardShortcut("l", modifiers: [.command, .option])
                .help(Text("toolbar.log.help"))
                .id(themeID)
                .accessibilityLabel(Text("toolbar.log"))

            Button { openSettings() } label: { Label("toolbar.settings", systemImage: "gearshape") }
                .help(Text("toolbar.settings.help"))
                .id(themeID)
                .accessibilityLabel(Text("toolbar.settings"))
        }
    }

    @ViewBuilder private var badge: some View {
        if model.activeTransfers > 0 {
            Text("\(model.activeTransfers)")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 4)
                .background(Capsule().fill(.red))
                .offset(x: 6, y: -4)
        }
    }

    private func togglePanel(_ tab: BottomPanelTab) {
        withAnimation(.easeInOut(duration: 0.2)) {
            if model.showBottomPanel && model.bottomPanelTab == tab {
                model.showBottomPanel = false
            } else {
                model.bottomPanelTab = tab
                model.showBottomPanel = true
            }
        }
    }
}

/// Opens the Settings scene on macOS 13+ (SettingsLink is macOS 14+).
@MainActor func openSettings() {
    NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
}

/// Editable current path with a history menu. Enter = go; invalid paths restore the last valid one.
struct PathField: View {
    @ObservedObject var model: WindowModel

    var body: some View {
        HStack(spacing: 2) {
            TextField(text: $model.pathFieldText, prompt: Text("toolbar.path.prompt")) {
                Text("toolbar.path")
            }
            .textFieldStyle(.roundedBorder)
            .onSubmit { model.submitPathField() }
            .disabled(!model.connection.isConnected)
            .help(Text("toolbar.path.help"))
            .accessibilityLabel(Text("toolbar.path"))

            Menu {
                if model.pathHistory.isEmpty {
                    Text("toolbar.path.noHistory")
                } else {
                    ForEach(model.pathHistory, id: \.self) { p in
                        Button(p) { model.navigate(to: p) }
                    }
                }
            } label: {
                Image(systemName: "clock.arrow.circlepath")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(!model.connection.isConnected)
            .help(Text("toolbar.path.history"))
            .accessibilityLabel(Text("toolbar.path.history"))
        }
    }
}
