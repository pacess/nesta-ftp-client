import AppKit
import SwiftUI

/// One remote directory entry, as shown in the file list.
struct RemoteItem: Identifiable, Hashable {
    let path: String
    let name: String
    let isDirectory: Bool
    let size: UInt64?
    let modified: Date
    var id: String { path }
    var isHidden: Bool { name.hasPrefix(".") }
}

enum ConnectionState: Equatable {
    case disconnected
    case connecting(DemoProfile)
    case connected(DemoProfile, since: Date)

    var profile: DemoProfile? {
        switch self {
        case .disconnected: return nil
        case .connecting(let p), .connected(let p, _): return p
        }
    }

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }
}

enum BottomPanelTab: String, CaseIterable, Identifiable {
    case queue, log
    var id: String { rawValue }
}

/// Per-window state: connection, path, browsing history, panels (§8: every window is independent).
@MainActor
final class WindowModel: ObservableObject {
    @Published private(set) var connection: ConnectionState = .disconnected
    @Published private(set) var currentPath = "/"
    @Published var pathFieldText = "/"
    @Published private(set) var pathHistory: [String] = []
    @Published private(set) var items: [RemoteItem] = []
    @Published var selectedCount = 0
    @Published var searchText = ""
    @Published var showHidden = false
    @Published var showBottomPanel = false
    @Published var bottomPanelTab: BottomPanelTab = .log
    @Published var showServers = false
    @Published var showBookmarks = false
    @Published var pathError: String?
    @Published var disconnectNotice: String?

    private var backStack: [String] = []
    private var forwardStack: [String] = []

    // Prototype C: activeTransfers is always 0 until the transfer engine exists.
    @Published private(set) var activeTransfers = 0
    @Published private(set) var queuedTransfers = 0

    var canGoBack: Bool { connection.isConnected && !backStack.isEmpty }
    var canGoForward: Bool { connection.isConnected && !forwardStack.isEmpty }
    var canGoUp: Bool { connection.isConnected && currentPath != "/" }

    var windowTitle: String {
        guard let p = connection.profile else { return "Nesta FTP Client" }
        return "\(p.name) — \(p.host)"
    }

    var visibleItems: [RemoteItem] {
        items.filter { item in
            (showHidden || !item.isHidden)
                && (searchText.isEmpty || item.name.localizedCaseInsensitiveContains(searchText))
        }
    }

    // MARK: Connection (simulated in Prototype C)

    func connect(_ profile: DemoProfile) {
        disconnectNotice = nil
        connection = .connecting(profile)
        Task {
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard case .connecting(let p) = connection, p == profile else { return }
            connection = .connected(profile, since: Date())
            backStack.removeAll(); forwardStack.removeAll()
            load(profile.defaultRemotePath)
        }
    }

    func disconnect() {
        guard let p = connection.profile else { return }
        connection = .disconnected
        items = []
        selectedCount = 0
        currentPath = "/"
        pathFieldText = "/"
        backStack.removeAll(); forwardStack.removeAll()
        disconnectNotice = String(localized: "notice.disconnected \(p.name)")
    }

    // MARK: Navigation

    func submitPathField() {
        let target = normalize(pathFieldText)
        guard navigate(to: target) else {
            pathError = String(localized: "error.pathNotFound \(target)")
            pathFieldText = currentPath   // restore last valid path
            return
        }
    }

    @discardableResult
    func navigate(to path: String) -> Bool {
        guard connection.isConnected, DemoData.listing(for: path) != nil else { return false }
        if path != currentPath {
            backStack.append(currentPath)
            forwardStack.removeAll()
        }
        load(path)
        return true
    }

    func open(_ item: RemoteItem) {
        if item.isDirectory { navigate(to: item.path) }
        // Files: download to the default local folder (Phase 3).
    }

    func goBack() {
        guard let prev = backStack.popLast() else { return }
        forwardStack.append(currentPath)
        load(prev)
    }

    func goForward() {
        guard let next = forwardStack.popLast() else { return }
        backStack.append(currentPath)
        load(next)
    }

    func goUp() {
        guard canGoUp else { return }
        navigate(to: (currentPath as NSString).deletingLastPathComponent)
    }

    func refresh() {
        guard connection.isConnected else { return }
        load(currentPath)
    }

    func children(of path: String) -> [RemoteItem] {
        (DemoData.listing(for: path) ?? []).filter { showHidden || !$0.isHidden }
    }

    private func load(_ path: String) {
        currentPath = path
        pathFieldText = path
        items = DemoData.listing(for: path) ?? []
        selectedCount = 0
        pathHistory.removeAll { $0 == path }
        pathHistory.insert(path, at: 0)
        if pathHistory.count > 20 { pathHistory.removeLast() }
    }

    private func normalize(_ raw: String) -> String {
        var p = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if p.isEmpty { return currentPath }
        if !p.hasPrefix("/") { p = (currentPath as NSString).appendingPathComponent(p) }
        p = (p as NSString).standardizingPath
        return p.isEmpty ? "/" : p
    }
}
