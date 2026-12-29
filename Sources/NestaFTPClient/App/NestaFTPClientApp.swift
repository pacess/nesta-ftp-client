import AppKit
import NestaCore
import SwiftUI

@main
struct NestaFTPClientApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        Pref.register()
        LogFileWriter.shared.retentionDays = max(1, Pref.int(Pref.logRetention))
        LogFileWriter.shared.prune()
    }

    var body: some Scene {
        // The window's value is the connected profile's ID, so macOS state restoration
        // reopens windows and reconnects them (§8). nil = not connected.
        WindowGroup(for: UUID.self) { $profileID in
            MainWindowView(restoredProfileID: $profileID)
        }
        .defaultSize(width: 980, height: 640)
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands { AppCommands() }

        Settings {
            SettingsView()
        }
    }
}

struct AppCommands: Commands {
    @FocusedObject private var model: WindowModel?

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("menu.about") { showAboutPanel() }
        }
        CommandMenu("menu.server") {
            Button("menu.servers") { model?.showServers = true }
            Button("menu.newProfile") { model?.sheet = .profileEditor(Profile(), isNew: true) }
            Divider()
            Button("menu.reconnect") { model?.session.reconnect() }
                .disabled(model?.session.profile == nil || model?.session.isConnected == true)
            Button("profiles.disconnect") { model?.disconnect() }
                .disabled(model?.session.isConnected != true)
        }
        CommandMenu("menu.go") {
            Button("toolbar.back") { model?.remote.goBack() }.keyboardShortcut("[", modifiers: .command)
            Button("toolbar.forward") { model?.remote.goForward() }.keyboardShortcut("]", modifiers: .command)
            Button("toolbar.up") { model?.remote.goUp() }.keyboardShortcut(.upArrow, modifiers: .command)
            Divider()
            Button("bookmarks.addCurrent") { model?.addBookmarkForCurrentPath() }.keyboardShortcut("d", modifiers: .command)
            Button("toolbar.bookmarks") { model?.showBookmarks = true }.keyboardShortcut("b", modifiers: [.command, .shift])
        }
        CommandGroup(after: .toolbar) {
            Button("menu.toggleLocalPane") { model?.showLocalPane.toggle() }.keyboardShortcut("1", modifiers: [.command, .option])
            Button("menu.toggleSidebar") { model?.showSidebar.toggle() }.keyboardShortcut("s", modifiers: [.command, .control])
            Button("menu.toggleHidden") {
                guard let m = model else { return }
                m.remote.showHidden.toggle()
                m.local.showHidden = m.remote.showHidden
            }
            .keyboardShortcut(".", modifiers: [.command, .shift])
            Divider()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // When launched as a bare SwiftPM binary (not from the .app), make it a regular foreground app.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if !Pref.bool(Pref.restoreWindows) {
            UserDefaults.standard.set(false, forKey: "NSQuitAlwaysKeepsWindows")
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let busy = MainActor.assumeIsolated { WindowRegistry.shared.all.contains { $0.queue.hasUnfinished } }
        guard busy else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = String(localized: "confirm.quit.title")
        alert.informativeText = String(localized: "confirm.quit.message")
        alert.addButton(withTitle: String(localized: "confirm.quit.ok"))
        alert.addButton(withTitle: String(localized: "common.cancel"))
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

/// Standard About panel with the dedication shown under the version.
@MainActor func showAboutPanel() {
    let style = NSMutableParagraphStyle()
    style.alignment = .center
    let text = String(localized: "about.dedication") + "\n\n" + String(localized: "about.authors")
    let credits = NSAttributedString(string: text, attributes: [
        .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
        .foregroundColor: NSColor.labelColor,
        .paragraphStyle: style,
    ])
    // The build count is already the third part of the version, so don't repeat it in parentheses.
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    NSApp.orderFrontStandardAboutPanel(options: [.credits: credits, .applicationVersion: version, .version: ""])
    NSApp.activate(ignoringOtherApps: true)
}
