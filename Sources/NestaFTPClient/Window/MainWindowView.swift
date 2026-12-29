import AppKit
import NestaCore
import SwiftUI

/// One window = toolbar + file list + status bar (§5). Optional: bottom panel, local pane, sidebar tree.
struct MainWindowView: View {
    @Binding var restoredProfileID: UUID?
    @StateObject private var model = WindowModel()
    @AppStorage("colorIntensity") private var intensity: ColorIntensity = .medium
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.controlActiveState) private var activeState

    private var theme: Theme {
        guard model.session.isConnected, let p = model.session.profile else { return .neutral }
        return Theme.make(base: p.color.nsColor, intensity: intensity, scheme: colorScheme, isActive: activeState != .inactive)
    }

    var body: some View {
        let theme = self.theme
        VStack(spacing: 0) {
            VSplitView {
                HSplitView {
                    if model.showSidebar {
                        DirectoryTreeView(browser: model.remote, connected: model.session.isConnected)
                            .frame(minWidth: 160, idealWidth: 220, maxWidth: 360)
                    }
                    if model.showLocalPane {
                        LocalPaneView(model: model, browser: model.local)
                            .frame(minWidth: 260, idealWidth: 420)
                    }
                    remoteArea(theme)
                        .frame(minWidth: 300)
                }
                .frame(minHeight: 160)
                if model.showBottomPanel {
                    BottomPanelView(model: model)
                        .frame(minHeight: 120, idealHeight: 220)
                }
            }
            StatusBarView(model: model, session: model.session, browser: model.remote, queue: model.queue, logStore: model.logStore)
        }
        .environment(\.theme, theme)
        .animation(.easeInOut(duration: 0.35), value: theme)
        .frame(minWidth: 560, minHeight: 360)
        .navigationTitle(model.windowTitle)
        .toolbar { MainToolbar(model: model, browser: model.remote, session: model.session, queue: model.queue, theme: theme) }
        .searchable(text: Binding(get: { model.remote.searchText }, set: { model.remote.searchText = $0 }), placement: .toolbar, prompt: Text("toolbar.search.prompt"))
        .toolbarBackground(theme.isTinted ? .visible : .automatic, for: .windowToolbar)
        .toolbarBackground(Color(nsColor: theme.chrome), for: .windowToolbar)
        .toolbarColorScheme(theme.isTinted ? theme.chromeColorScheme : nil, for: .windowToolbar)
        .focusedSceneObject(model)
        .background(WindowAccessor(model: model))
        .sheet(item: $model.sheet) { sheet in sheetView(sheet).environment(\.theme, theme) }
        .sheet(item: Binding(get: { model.session.authRequest.map(AuthRequestBox.init) },
                             set: { if $0 == nil && model.session.authRequest != nil { model.session.submitAuth(nil) } })) { box in
            AuthPromptSheet(request: box.request, session: model.session, profileName: model.session.profile?.name ?? "")
        }
        .sheet(item: Binding(get: { model.session.hostKeyQuestion.map(HostKeyBox.init) },
                             set: { if $0 == nil && model.session.hostKeyQuestion != nil { model.session.answerHostKey(false) } })) { box in
            HostKeySheet(status: box.status, session: model.session)
        }
        .alert(Text("error.title"), isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("common.ok") { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
        .alert(Text("error.connectTitle"), isPresented: Binding(get: { model.session.lastError != nil }, set: { if !$0 { model.session.lastError = nil } })) {
            Button("common.ok") { model.session.lastError = nil }
            if model.session.profile != nil { Button("common.retry") { model.session.lastError = nil; model.session.reconnect() } }
        } message: { Text(model.session.lastError ?? "") }
        .confirmationDialog(Text(deleteTitle), isPresented: Binding(get: { model.deleteConfirmation != nil }, set: { if !$0 { model.deleteConfirmation = nil } })) {
            Button(model.deleteConfirmation?.local == true ? "menu.moveToTrash" : "menu.delete", role: .destructive) { model.confirmDelete() }
            Button("common.cancel", role: .cancel) { model.deleteConfirmation = nil }
        } message: { Text(model.deleteConfirmation?.local == true ? "confirm.trash.message" : "confirm.delete.message") }
        .onAppear { model.restore(profileID: restoredProfileID) }
        .onChange(of: model.restorableProfileID) { restoredProfileID = $0 }
    }

    private var deleteTitle: String {
        let items = model.deleteConfirmation?.items ?? []
        if items.count == 1 { return String(localized: "confirm.delete.one \(items[0].name)") }
        return String(localized: "confirm.delete.many \(items.count)")
    }

    @ViewBuilder
    private func remoteArea(_ theme: Theme) -> some View {
        ZStack(alignment: .top) {
            FileListView(items: model.remote.visibleItems, theme: theme, isLocal: false, handlers: remoteHandlers,
                         generation: model.listGeneration)
            if !model.session.isConnected { emptyState }
            if model.session.waiting != nil { WaitingOverlay(session: model.session) }
            VStack(spacing: 6) {
                if let notice = model.session.disconnectNotice {
                    Banner(icon: "bolt.horizontal.circle", text: notice, actionTitle: String(localized: "common.reconnect"),
                           action: { model.session.reconnect() }, onClose: { model.session.disconnectNotice = nil })
                }
                if let toast = model.toast {
                    Banner(icon: "info.circle", text: toast, actionTitle: nil, action: nil, onClose: { model.toast = nil })
                }
                if model.remote.searching {
                    Banner(icon: "magnifyingglass", text: String(localized: "search.searching"), actionTitle: nil, action: nil, onClose: nil)
                }
            }
            .padding(.top, 34)
        }
    }

    private var remoteHandlers: FileListHandlers {
        var h = FileListHandlers()
        h.onOpen = { model.openRemote($0) }
        h.onSelection = { sel in DispatchQueue.main.async { model.remote.selection = sel } }
        h.loadChildren = { await model.remote.children(of: $0) }
        h.acceptsDrops = { model.canUpload }
        h.onRefusedDrop = { model.refusedDrop() }
        h.onDropFiles = { urls, dir in model.upload(urls, to: dir) }
        h.onDropRemote = { payloads, dir in model.receiveRemote(payloads, to: dir) }
        h.remoteSource = { (model.windowID, model.session.profile?.id, model.session.profile?.name ?? "") }
        h.promiseDownload = { item, url, done in model.promiseDownload(item, to: url, completion: done) }
        h.contextMenu = { model.remoteMenu($0) }
        return h
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            if model.session.isBusy {
                ProgressView().controlSize(.small)
                let host = model.session.profile?.host ?? ""
                Text(model.session.state == .authenticating ? "filelist.authenticating" : "filelist.connecting \(host)")
                    .foregroundStyle(.secondary)
                Button("common.cancel") { model.session.cancelConnect() }
            } else {
                Image(systemName: "server.rack")
                    .font(.system(size: 36, weight: .light))
                    .foregroundStyle(.tertiary)
                Text("filelist.notConnected.title").font(.headline).foregroundStyle(.secondary)
                Text("filelist.notConnected.hint").font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                if ProfileStore.shared.profiles.isEmpty {
                    Button("profiles.addFirst") {
                        model.sheet = .profileEditor(Profile(), isNew: true)
                    }
                    .padding(.top, 4)
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func sheetView(_ sheet: WindowSheet) -> some View {
        switch sheet {
        case .newFolder(let isLocal):
            TextPromptSheet(title: String(localized: "prompt.newFolder.title"), initial: String(localized: "prompt.newFolder.default"),
                            confirm: String(localized: "prompt.create")) { name in
                model.sheet = nil
                guard let name else { return }
                Task { _ = await (isLocal ? model.local : model.remote).makeFolder(named: name) }
            }
        case .rename(let item, let isLocal):
            TextPromptSheet(title: String(localized: "prompt.rename.title \(item.name)"), initial: item.name,
                            confirm: String(localized: "menu.rename")) { name in
                model.sheet = nil
                guard let name else { return }
                Task { await (isLocal ? model.local : model.remote).rename(item, to: name) }
            }
        case .info(let item):
            InfoSheet(item: item) { model.sheet = nil }
        case .conflict(let q):
            ConflictSheet(question: q) { model.answerConflict($0) }
        case .profileEditor(let p, let isNew):
            ProfileEditorView(profile: p, isNew: isNew) { saved in
                model.sheet = nil
                if let saved, isNew, !model.session.isConnected, !model.session.isBusy { model.connect(saved) }
            }
        case .bookmarkEditor(let b, let isNew):
            BookmarkEditorView(bookmark: b, isNew: isNew, currentProfile: model.session.profile) { model.sheet = nil }
        case .exportProfiles:
            ExportProfilesSheet { model.sheet = nil }
        }
    }
}

struct AuthRequestBox: Identifiable { let request: AuthUIRequest; var id: Int { request.round.index } }
struct HostKeyBox: Identifiable {
    let status: HostKeyStatus
    var id: String {
        switch status {
        case .known: return "known"
        case .new(let i): return "new-\(i.fingerprint)"
        case .changed(let i, _): return "changed-\(i.fingerprint)"
        }
    }
}

/// Notice with an icon and text (status never relies on colour alone, §4.3).
struct Banner: View {
    let icon: String
    let text: String
    let actionTitle: String?
    let action: (() -> Void)?
    let onClose: (() -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon).accessibilityHidden(true)
            Text(text)
            if let actionTitle, let action { Button(actionTitle, action: action).controlSize(.small) }
            if let onClose {
                Button(action: onClose) { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .help(Text("common.dismiss"))
                    .accessibilityLabel(Text("common.dismiss"))
            }
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: Capsule())
        .shadow(radius: 2, y: 1)
    }
}

/// Finds the NSWindow: close confirmation with running transfers (§8) and cleanup on close.
struct WindowAccessor: NSViewRepresentable {
    let model: WindowModel

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { context.coordinator.attach(to: v.window) }
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if context.coordinator.window == nil { DispatchQueue.main.async { context.coordinator.attach(to: nsView.window) } }
    }

    func makeCoordinator() -> CloseGuard { CloseGuard(model: model) }

    @MainActor
    final class CloseGuard: NSObject, NSWindowDelegate {
        let model: WindowModel
        weak var window: NSWindow?
        weak var original: NSWindowDelegate?
        init(model: WindowModel) { self.model = model }

        func attach(to w: NSWindow?) {
            guard let w, window == nil else { return }
            window = w
            if w.delegate !== self { original = w.delegate; w.delegate = self }
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.model.windowWillClose() }
            }
        }

        override func responds(to aSelector: Selector!) -> Bool {
            super.responds(to: aSelector) || (original?.responds(to: aSelector) ?? false)
        }

        override func forwardingTarget(for aSelector: Selector!) -> Any? {
            (original?.responds(to: aSelector) ?? false) ? original : super.forwardingTarget(for: aSelector)
        }

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            if model.queue.hasUnfinished {
                let alert = NSAlert()
                alert.messageText = String(localized: "confirm.close.title")
                alert.informativeText = String(localized: "confirm.close.message \(model.queue.activeCount + model.queue.queuedCount)")
                alert.addButton(withTitle: String(localized: "confirm.close.ok"))
                alert.addButton(withTitle: String(localized: "common.cancel"))
                guard alert.runModal() == .alertFirstButtonReturn else { return false }
            }
            return original?.windowShouldClose?(sender) ?? true
        }
    }
}
