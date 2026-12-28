import AppKit
import Combine
import NestaCore
import SwiftUI

enum BottomPanelTab: String, CaseIterable, Identifiable {
    case queue, log
    var id: String { rawValue }
}

/// A prompt shown as a sheet in the window.
enum WindowSheet: Identifiable {
    case newFolder(local: Bool)
    case rename(RemoteItem, local: Bool)
    case info(RemoteItem)
    case conflict(ConflictQuestion)
    case profileEditor(Profile, isNew: Bool)
    case bookmarkEditor(Bookmark, isNew: Bool)
    case exportProfiles
    var id: String {
        switch self {
        case .newFolder: return "newFolder"
        case .rename(let i, _): return "rename-\(i.path)"
        case .info(let i): return "info-\(i.path)"
        case .conflict(let q): return "conflict-\(q.name)"
        case .profileEditor(let p, _): return "profile-\(p.id)"
        case .bookmarkEditor(let b, _): return "bookmark-\(b.id)"
        case .exportProfiles: return "export"
        }
    }
}

/// Per-window state (§8: own connection, auth state, path, history, queue and log).
@MainActor
final class WindowModel: ObservableObject {
    let windowID = UUID()
    let session = ConnectionSession()
    let remote = BrowserModel(isLocal: false)
    let local = BrowserModel(isLocal: true)
    let queue = TransferQueue()
    let logStore = LogStore()

    @Published var showBottomPanel = false
    @Published var bottomPanelTab: BottomPanelTab = .queue
    @Published var showServers = false
    @Published var showBookmarks = false
    @Published var showLocalPane = Pref.bool(Pref.showLocalPane) {
        didSet {
            Pref.defaults.set(showLocalPane, forKey: Pref.showLocalPane)
            if showLocalPane { attachLocalIfNeeded() }
        }
    }
    @Published var showSidebar = Pref.bool(Pref.showSidebar) { didSet { Pref.defaults.set(showSidebar, forKey: Pref.showSidebar) } }
    @Published var sheet: WindowSheet?
    @Published var deleteConfirmation: (items: [RemoteItem], local: Bool)?
    @Published var errorMessage: String?
    @Published var toast: String?
    @Published var listGeneration = 0
    @Published var localGeneration = 0
    /// Bound to the window's restorable value (§8: restore last windows and profiles).
    @Published var restorableProfileID: UUID?

    private var conflictContinuation: CheckedContinuation<ConflictAnswer, Never>?
    private var pendingBookmark: Bookmark?
    private var refreshTask: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []
    private var toastTask: Task<Void, Never>?

    init() {
        let addLog: (LogEntry) -> Void = { [weak self] e in self?.logStore.add(e) }
        session.log = addLog
        remote.log = addLog
        local.log = addLog
        queue.log = { [weak self] e in
            self?.logStore.add(e)
            if e.result == .failure { self?.flash(String(localized: "toast.transferFailed")) }
        }
        remote.onError = { [weak self] e in self?.handleBrowserError(e) }
        local.onError = { [weak self] e in self?.errorMessage = e.localizedDescription }
        session.onConnected = { [weak self] p in self?.didConnect(p) }
        session.onDisconnected = { [weak self] in self?.remote.detach() }
        queue.resolveConflict = { [weak self] q in await self?.askConflict(q) ?? ConflictAnswer(choice: .skip, applyToAll: true) }
        queue.onTaskCompleted = { [weak self] t in self?.taskCompleted(t) }
        applySettings()
        if showLocalPane { attachLocalIfNeeded() }

        // Re-publish nested objects' changes that drive window-level UI (theme, title, toolbar state).
        session.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &cancellables)
        remote.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &cancellables)
        queue.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &cancellables)
        WindowRegistry.shared.register(self)
    }

    func applySettings() {
        queue.maxConcurrent = max(1, Pref.int(Pref.maxConcurrent))
        queue.preserveModificationTime = Pref.bool(Pref.preserveMtime)
        queue.skipDSStore = Pref.bool(Pref.skipDSStore)
        LocalFileSystem.shared.followLinks = Pref.bool(Pref.followLinks)
        remote.showHidden = Pref.bool(Pref.showHidden)
        local.showHidden = Pref.bool(Pref.showHidden)
        LogFileWriter.shared.retentionDays = max(1, Pref.int(Pref.logRetention))
    }

    var profile: Profile? { session.profile }

    /// The local pane is loaded only when shown, so a hidden pane never triggers macOS folder-access prompts.
    private func attachLocalIfNeeded() {
        guard !local.isReady else { return }
        let start = session.profile.map(\.defaultLocalPath).flatMap(\.nonEmpty) ?? Pref.string(Pref.downloadFolder)
        Task { await local.attach(LocalFileSystem.shared, startPath: start) }
    }

    var windowTitle: String {
        guard let p = session.profile, session.state != .disconnected else { return "Nesta FTP Client" }
        return "\(p.name) — \(p.host)"
    }

    // MARK: - Connection

    func connect(_ p: Profile) {
        if queue.hasUnfinished && session.isConnected {
            let alert = NSAlert()
            alert.messageText = String(localized: "confirm.switchServer.title")
            alert.informativeText = String(localized: "confirm.switchServer.message")
            alert.addButton(withTitle: String(localized: "confirm.switchServer.ok"))
            alert.addButton(withTitle: String(localized: "common.cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            queue.cancelAll()
        }
        if p.protocolKind == .ftp && !Pref.bool(Pref.ftpWarningShown) {
            // §3.5: plain FTP warning, shown once.
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = String(localized: "ftp.plainWarning.title")
            alert.informativeText = String(localized: "ftp.plainWarning.message")
            alert.addButton(withTitle: String(localized: "common.continue"))
            alert.addButton(withTitle: String(localized: "common.cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            Pref.defaults.set(true, forKey: Pref.ftpWarningShown)
        }
        logStore.context = "\(p.name)@\(p.host)"
        session.connect(p)
    }

    private func didConnect(_ p: Profile) {
        restorableProfileID = p.id
        guard let fs = session.fs else { return }
        Task {
            await remote.attach(fs, startPath: p.defaultRemotePath)
            if !p.defaultLocalPath.isEmpty, local.isReady { _ = await local.navigate(to: p.defaultLocalPath) }
            if let b = pendingBookmark, b.profileID == p.id {
                pendingBookmark = nil
                await jump(to: b)
            }
        }
    }

    func disconnect() {
        if queue.hasUnfinished {
            let alert = NSAlert()
            alert.messageText = String(localized: "confirm.disconnect.title")
            alert.informativeText = String(localized: "confirm.disconnect.message")
            alert.addButton(withTitle: String(localized: "profiles.disconnect"))
            alert.addButton(withTitle: String(localized: "common.cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            queue.cancelAll()
        }
        session.disconnect()
        restorableProfileID = nil
    }

    /// `open -a "Nesta FTP Client" --args -connect "<profile name or ID>"` connects the first window.
    private static var launchConnectUsed = false

    /// Auto-connect at launch when restoring windows (§8). 2FA still runs; a seed auto-fills TOTP.
    func restore(profileID: UUID?) {
        if !Self.launchConnectUsed, let arg = Pref.defaults.string(forKey: "connect") {
            Self.launchConnectUsed = true
            if let p = ProfileStore.shared.profiles.first(where: { $0.name == arg || $0.id.uuidString == arg }) {
                connect(p)
                return
            }
        }
        guard Pref.bool(Pref.restoreWindows), let id = profileID, let p = ProfileStore.shared.profile(id),
              session.state == .disconnected else { return }
        connect(p)
    }

    private func handleBrowserError(_ e: NestaError) {
        if e.isConnectionLoss { session.reportConnectionLoss(e) } else { errorMessage = e.localizedDescription }
    }

    func flash(_ message: String) {
        toast = message
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if !Task.isCancelled { self?.toast = nil }
        }
    }

    // MARK: - Transfers

    private var remoteEndpoint: Endpoint? {
        guard let fs = session.fs, session.isConnected else { return nil }
        return Endpoint(fs: fs, label: session.profile?.name ?? "")
    }

    private var localEndpoint: Endpoint {
        Endpoint(fs: LocalFileSystem.shared, label: String(localized: "endpoint.thisMac"))
    }

    var canUpload: Bool { remoteEndpoint != nil }

    func refusedDrop() {
        flash(String(localized: "toast.notConnected"))
        logStore.add(LogEntry(action: .info("Drop refused: not connected"), result: .warning))
    }

    /// Finder / local pane → server (§7.4).
    func upload(_ urls: [URL], to remoteDir: String? = nil) {
        guard let dst = remoteEndpoint else { refusedDrop(); return }
        let dir = remoteDir ?? remote.currentPath
        Task {
            var items: [RemoteItem] = []
            for u in urls {
                do { items.append(try await LocalFileSystem.shared.stat(u.path)) }
                catch { logStore.add(LogEntry(action: .upload(u.lastPathComponent), result: .failure, detail: error.nesta.logDescription)) }
            }
            await queue.enqueue(items, from: localEndpoint, to: dst, destinationDirectory: dir)
            revealQueue()
        }
    }

    func download(_ items: [RemoteItem], to localDir: String? = nil) {
        guard let src = remoteEndpoint else { return }
        let dir = localDir ?? (showLocalPane ? local.currentPath : defaultDownloadFolder)
        Task {
            await queue.enqueue(items, from: src, to: localEndpoint, destinationDirectory: dir)
            revealQueue()
        }
    }

    var defaultDownloadFolder: String {
        if let p = session.profile, !p.defaultLocalPath.isEmpty { return p.defaultLocalPath }
        let d = Pref.string(Pref.downloadFolder)
        return d.isEmpty ? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].path : d
    }

    /// Server A (another window) → this window's server, streamed through memory (§8).
    func receiveRemote(_ payloads: [RemoteDragPayload], to remoteDir: String?) {
        guard let dst = remoteEndpoint else { refusedDrop(); return }
        let dir = remoteDir ?? remote.currentPath
        for p in payloads {
            guard p.windowID != windowID else { continue }
            guard let srcModel = WindowRegistry.shared.model(p.windowID), let srcFS = srcModel.session.fs,
                  srcModel.session.isConnected else {
                errorMessage = String(localized: "error.sourceWindowDisconnected \(p.profileName)")
                continue
            }
            Task {
                await queue.enqueue(p.remoteItems, from: Endpoint(fs: srcFS, label: p.profileName), to: dst, destinationDirectory: dir)
                revealQueue()
            }
        }
    }

    /// Server → local pane drop.
    func receiveRemoteIntoLocal(_ payloads: [RemoteDragPayload], to localDir: String?) {
        let dir = localDir ?? local.currentPath
        for p in payloads {
            guard let srcModel = WindowRegistry.shared.model(p.windowID), let srcFS = srcModel.session.fs, srcModel.session.isConnected else { continue }
            Task {
                await queue.enqueue(p.remoteItems, from: Endpoint(fs: srcFS, label: p.profileName), to: localEndpoint, destinationDirectory: dir)
                revealQueue()
            }
        }
    }

    /// Finder drop target: download into `url` and call `completion` when done (§7.4 NSFilePromiseProvider).
    func promiseDownload(_ item: RemoteItem, to url: URL, completion: @escaping (Error?) -> Void) {
        guard let src = remoteEndpoint else { completion(NestaError.notConnected); return }
        let named = RemoteItem(path: item.path, name: url.lastPathComponent, isDirectory: item.isDirectory,
                               isSymlink: item.isSymlink, size: item.size, modified: item.modified)
        Task {
            let tasks = await queue.enqueue([named], from: src, to: localEndpoint, destinationDirectory: url.deletingLastPathComponent().path)
            revealQueue()
            if item.isDirectory && tasks.isEmpty { completion(nil); return }
            while tasks.contains(where: { !$0.status.isFinished }) {
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            if let failed = tasks.first(where: { if case .failed = $0.status { return true }; return false }),
               case .failed(let reason) = failed.status {
                completion(NSError(domain: "NestaFTPClient", code: 1, userInfo: [NSLocalizedDescriptionKey: reason]))
            } else {
                completion(nil)
            }
        }
    }

    private func revealQueue() {
        if !showBottomPanel { flash(String(localized: "toast.queued")) }
    }

    private func taskCompleted(_ t: TransferTask) {
        // §7.2: refresh the destination listing after transfers complete (debounced).
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled, let self else { return }
            if t.destination.fs.isLocal { self.local.refresh() } else if t.destination.fs === self.session.fs { self.remote.refresh() }
        }
    }

    private func askConflict(_ q: ConflictQuestion) async -> ConflictAnswer {
        await withCheckedContinuation { cont in
            conflictContinuation = cont
            sheet = .conflict(q)
        }
    }

    func answerConflict(_ a: ConflictAnswer) {
        sheet = nil
        conflictContinuation?.resume(returning: a)
        conflictContinuation = nil
    }

    // MARK: - Context menu actions

    func remoteMenu(_ targets: [RemoteItem]) -> [ContextAction] {
        let connected = session.isConnected
        let one = targets.count == 1
        return [
            ContextAction(title: String(localized: "menu.download"), enabled: connected && !targets.isEmpty) { [weak self] in self?.download(targets) },
            ContextAction(title: String(localized: "menu.upload"), enabled: connected) { [weak self] in self?.chooseFilesToUpload(into: targets.first(where: \.isDirectory)?.path) },
            .separator,
            ContextAction(title: String(localized: "menu.rename"), enabled: connected && one) { [weak self] in self?.sheet = .rename(targets[0], local: false) },
            ContextAction(title: String(localized: "menu.delete"), enabled: connected && !targets.isEmpty) { [weak self] in self?.deleteConfirmation = (targets, false) },
            ContextAction(title: String(localized: "menu.newFolder"), enabled: connected) { [weak self] in self?.sheet = .newFolder(local: false) },
            .separator,
            ContextAction(title: String(localized: "menu.copyPath"), enabled: !targets.isEmpty || connected) { [weak self] in
                self?.copyPaths(targets.isEmpty ? [self?.remote.currentPath ?? "/"] : targets.map(\.path))
            },
            ContextAction(title: String(localized: "menu.refresh"), enabled: connected) { [weak self] in self?.remote.refresh() },
            ContextAction(title: String(localized: "menu.info"), enabled: one) { [weak self] in self?.sheet = .info(targets[0]) },
        ]
    }

    func localMenu(_ targets: [RemoteItem]) -> [ContextAction] {
        let one = targets.count == 1
        return [
            ContextAction(title: String(localized: "menu.upload"), enabled: session.isConnected && !targets.isEmpty) { [weak self] in
                self?.upload(targets.map { URL(fileURLWithPath: $0.path) })
            },
            .separator,
            ContextAction(title: String(localized: "menu.rename"), enabled: one) { [weak self] in self?.sheet = .rename(targets[0], local: true) },
            ContextAction(title: String(localized: "menu.moveToTrash"), enabled: !targets.isEmpty) { [weak self] in self?.deleteConfirmation = (targets, true) },
            ContextAction(title: String(localized: "menu.newFolder"), enabled: true) { [weak self] in self?.sheet = .newFolder(local: true) },
            .separator,
            ContextAction(title: String(localized: "menu.copyPath"), enabled: true) { [weak self] in
                self?.copyPaths(targets.isEmpty ? [self?.local.currentPath ?? "/"] : targets.map(\.path))
            },
            ContextAction(title: String(localized: "menu.showInFinder"), enabled: true) { [weak self] in
                let urls = targets.isEmpty ? [URL(fileURLWithPath: self?.local.currentPath ?? "/")] : targets.map { URL(fileURLWithPath: $0.path) }
                NSWorkspace.shared.activateFileViewerSelecting(urls)
            },
            ContextAction(title: String(localized: "menu.refresh"), enabled: true) { [weak self] in self?.local.refresh() },
            ContextAction(title: String(localized: "menu.info"), enabled: one) { [weak self] in self?.sheet = .info(targets[0]) },
        ]
    }

    func copyPaths(_ paths: [String]) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(paths.joined(separator: "\n"), forType: .string)
    }

    func chooseFilesToUpload(into dir: String? = nil) {
        guard session.isConnected else { refusedDrop(); return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "menu.upload")
        if panel.runModal() == .OK { upload(panel.urls, to: dir) }
    }

    func confirmDelete() {
        guard let (items, isLocal) = deleteConfirmation else { return }
        deleteConfirmation = nil
        if isLocal {
            NSWorkspace.shared.recycle(items.map { URL(fileURLWithPath: $0.path) }) { [weak self] _, error in
                Task { @MainActor in
                    if let error { self?.errorMessage = error.localizedDescription }
                    self?.local.refresh()
                }
            }
        } else {
            Task { await remote.delete(items) }
        }
    }

    /// Double-click (§5.2): folders open; files download (or transfer across when the local pane is shown).
    func openRemote(_ item: RemoteItem) {
        if item.isDirectory { remote.open(item) } else { download([item]) }
    }

    func openLocal(_ item: RemoteItem) {
        if item.isDirectory { local.open(item) }
        else if session.isConnected { upload([URL(fileURLWithPath: item.path)]) }
        else { NSWorkspace.shared.open(URL(fileURLWithPath: item.path)) }
    }

    // MARK: - Bookmarks (§6)

    func addBookmarkForCurrentPath() {
        let b = Bookmark(name: session.isConnected ? RemotePath.name(remote.currentPath).nonEmpty ?? "/" : RemotePath.name(local.currentPath),
                         localPath: showLocalPane || !session.isConnected ? local.currentPath : nil,
                         remotePath: session.isConnected ? remote.currentPath : nil,
                         profileID: session.isConnected ? session.profile?.id : nil)
        sheet = .bookmarkEditor(b, isNew: true)
    }

    func open(_ b: Bookmark) {
        showBookmarks = false
        if b.remotePath != nil, let pid = b.profileID, session.profile?.id != pid || !session.isConnected {
            guard let p = ProfileStore.shared.profile(pid) else { errorMessage = String(localized: "bookmark.profileMissing"); return }
            if !Pref.bool(Pref.bookmarkAutoConnectConfirmed) {
                let alert = NSAlert()
                alert.messageText = String(localized: "bookmark.autoConnect.title \(p.name)")
                alert.informativeText = String(localized: "bookmark.autoConnect.message")
                alert.showsSuppressionButton = true
                alert.addButton(withTitle: String(localized: "bookmark.autoConnect.ok"))
                alert.addButton(withTitle: String(localized: "common.cancel"))
                guard alert.runModal() == .alertFirstButtonReturn else { return }
                if alert.suppressionButton?.state == .on { Pref.defaults.set(true, forKey: Pref.bookmarkAutoConnectConfirmed) }
            }
            pendingBookmark = b
            connect(p)
            if let l = b.localPath { Task { await jumpLocal(l, name: b.name) } }
            return
        }
        Task { await jump(to: b) }
    }

    private func jump(to b: Bookmark) async {
        if let r = b.remotePath, session.isConnected {
            if !(await remote.navigate(to: r)) {
                logStore.add(LogEntry(action: .bookmark("\(b.name): \(r)"), result: .failure, detail: "Path not found or not permitted"))
            }
        }
        if let l = b.localPath { await jumpLocal(l, name: b.name) }
    }

    private func jumpLocal(_ path: String, name: String) async {
        if !FileManager.default.isReadableFile(atPath: path) {
            logStore.add(LogEntry(action: .bookmark("\(name): \(path)"), result: .failure, detail: "Local path not found or not permitted"))
            errorMessage = String(localized: "error.noSuchFile \(path)")
            return
        }
        if !showLocalPane { showLocalPane = true }
        _ = await local.navigate(to: path)
    }

    // MARK: - Lifecycle

    func windowWillClose() {
        queue.cancelAll()
        session.disconnect(silently: true)
        WindowRegistry.shared.unregister(self)
    }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
