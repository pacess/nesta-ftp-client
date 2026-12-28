import NestaCore
import SwiftUI

/// Toolbar, left → right (§5.1): Servers, Bookmarks, path field, Back / Forward / Up,
/// then (trailing) search, Refresh, New Folder, Transfers, Log, Settings.
struct MainToolbar: ToolbarContent {
    @ObservedObject var model: WindowModel
    @ObservedObject var browser: BrowserModel
    @ObservedObject var session: ConnectionSession
    @ObservedObject var queue: TransferQueue
    let theme: Theme

    /// Toolbar items are recreated when the theme changes; otherwise SwiftUI keeps the old
    /// vibrancy for items whose own state did not change, and they look disabled on a tinted toolbar.
    private var themeID: String { theme.isTinted ? theme.chrome.description : "neutral" }
    private var active: Int { queue.activeCount + queue.queuedCount }

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button { model.showServers.toggle() } label: {
                Label("toolbar.servers", systemImage: "server.rack")
            }
            .help(Text("toolbar.servers.help"))
            .id(themeID)
            .accessibilityLabel(Text("toolbar.servers"))
            .popover(isPresented: $model.showServers, arrowEdge: .bottom) {
                ProfilePopover(model: model, store: ProfileStore.shared, session: session)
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
                BookmarkPopover(model: model, store: BookmarkStore.shared)
            }
        }

        ToolbarItem(placement: .navigation) {
            PathField(browser: browser, connected: session.isConnected)
                .frame(minWidth: 160, idealWidth: 360, maxWidth: 640)
        }

        ToolbarItemGroup(placement: .navigation) {
            Button(action: browser.goBack) { Label("toolbar.back", systemImage: "chevron.left") }
                .disabled(!browser.canGoBack || !session.isConnected)
                .keyboardShortcut("[", modifiers: .command)
                .help(Text("toolbar.back.help"))
                .id(themeID)
                .accessibilityLabel(Text("toolbar.back"))
            Button(action: browser.goForward) { Label("toolbar.forward", systemImage: "chevron.right") }
                .disabled(!browser.canGoForward || !session.isConnected)
                .keyboardShortcut("]", modifiers: .command)
                .help(Text("toolbar.forward.help"))
                .id(themeID)
                .accessibilityLabel(Text("toolbar.forward"))
            Button(action: browser.goUp) { Label("toolbar.up", systemImage: "arrow.up") }
                .disabled(!browser.canGoUp || !session.isConnected)
                .keyboardShortcut(.upArrow, modifiers: .command)
                .help(Text("toolbar.up.help"))
                .id(themeID)
                .accessibilityLabel(Text("toolbar.up"))
        }

        ToolbarItemGroup(placement: .primaryAction) {
            Toggle(isOn: $browser.recursiveSearch) {
                Label("toolbar.recursiveSearch", systemImage: "square.stack.3d.down.right")
            }
            .help(Text("toolbar.recursiveSearch.help"))
            .disabled(!session.isConnected)
            .id(themeID)
            .accessibilityLabel(Text("toolbar.recursiveSearch"))

            Button(action: browser.refresh) { Label("toolbar.refresh", systemImage: "arrow.clockwise") }
                .disabled(!session.isConnected)
                .keyboardShortcut("r", modifiers: .command)
                .help(Text("toolbar.refresh.help"))
                .id(themeID)
                .accessibilityLabel(Text("toolbar.refresh"))

            Button { model.sheet = .newFolder(local: false) } label: { Label("toolbar.newFolder", systemImage: "folder.badge.plus") }
                .disabled(!session.isConnected)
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
            .accessibilityValue(Text("toolbar.transfers.active \(active)"))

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
        if active > 0 {
            Text("\(active)")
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
    @ObservedObject var browser: BrowserModel
    let connected: Bool

    var body: some View {
        HStack(spacing: 2) {
            TextField(text: $browser.pathFieldText, prompt: Text("toolbar.path.prompt")) {
                Text("toolbar.path")
            }
            .textFieldStyle(.roundedBorder)
            .onSubmit { browser.submitPathField() }
            .disabled(!connected)
            .help(Text("toolbar.path.help"))
            .accessibilityLabel(Text("toolbar.path"))

            Menu {
                if browser.recentPaths.isEmpty {
                    Text("toolbar.path.noHistory")
                } else {
                    ForEach(browser.recentPaths, id: \.self) { p in
                        Button(p) { Task { await browser.navigate(to: p) } }
                    }
                }
            } label: {
                Image(systemName: "clock.arrow.circlepath")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(!connected)
            .help(Text("toolbar.path.history"))
            .accessibilityLabel(Text("toolbar.path.history"))
        }
    }
}
