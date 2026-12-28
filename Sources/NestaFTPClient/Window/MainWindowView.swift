import AppKit
import SwiftUI

/// One window = toolbar + file list + status bar (§5). The bottom panel (queue / log) is optional.
struct MainWindowView: View {
    @StateObject private var model = WindowModel()
    @AppStorage("colorIntensity") private var intensity: ColorIntensity = .medium
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.controlActiveState) private var activeState

    private var theme: Theme {
        guard case .connected(let p, _) = model.connection else { return .neutral }
        return Theme.make(base: p.color.nsColor, intensity: intensity,
                          scheme: colorScheme, isActive: activeState != .inactive)
    }

    var body: some View {
        let theme = self.theme
        VStack(spacing: 0) {
            VSplitView {
                fileArea(theme)
                    .frame(minHeight: 160)
                if model.showBottomPanel {
                    BottomPanelView(model: model)
                        .frame(minHeight: 120, idealHeight: 200)
                }
            }
            StatusBarView(model: model)
        }
        .environment(\.theme, theme)
        .animation(.easeInOut(duration: 0.35), value: theme)
        .frame(minWidth: 560, minHeight: 360)
        .navigationTitle(model.windowTitle)
        .toolbar { MainToolbar(model: model, theme: theme) }
        .searchable(text: $model.searchText, placement: .toolbar, prompt: Text("toolbar.search.prompt"))
        .toolbarBackground(theme.isTinted ? .visible : .automatic, for: .windowToolbar)
        .toolbarBackground(Color(nsColor: theme.chrome), for: .windowToolbar)
        .toolbarColorScheme(theme.isTinted ? theme.chromeColorScheme : nil, for: .windowToolbar)
        .focusedSceneObject(model)
        .onAppear {
            // PROTOTYPE C: `-demoConnect <profileID>` connects to a demo profile for screenshots.
            if let id = UserDefaults.standard.string(forKey: "demoConnect"),
               let p = DemoData.profiles.first(where: { $0.id == id }) {
                model.connect(p)
                if UserDefaults.standard.bool(forKey: "demoPanel") { model.showBottomPanel = true }
            }
        }
        .alert(Text("error.title"), isPresented: Binding(
            get: { model.pathError != nil }, set: { if !$0 { model.pathError = nil } }
        )) {
            Button("common.ok") { model.pathError = nil }
        } message: {
            Text(model.pathError ?? "")
        }
    }

    @ViewBuilder
    private func fileArea(_ theme: Theme) -> some View {
        ZStack(alignment: .top) {
            FileListView(
                items: model.visibleItems,
                theme: theme,
                showHidden: model.showHidden,
                childrenProvider: { model.children(of: $0) },
                onOpen: { model.open($0) },
                onSelectionCount: { n in DispatchQueue.main.async { model.selectedCount = n } }
            )

            if !model.connection.isConnected {
                emptyState
            }
            if let notice = model.disconnectNotice {
                DisconnectBanner(text: notice) { model.disconnectNotice = nil }
                    .padding(.top, 34)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            if case .connecting(let p) = model.connection {
                ProgressView().controlSize(.small)
                Text("filelist.connecting \(p.host)")
                    .foregroundStyle(.secondary)
            } else {
                Image(systemName: "server.rack")
                    .font(.system(size: 36, weight: .light))
                    .foregroundStyle(.tertiary)
                Text("filelist.notConnected.title")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                Text("filelist.notConnected.hint")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }
}

/// Clear notice after a disconnect (§4.3); uses an icon + text, not colour alone.
private struct DisconnectBanner: View {
    let text: String
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "bolt.horizontal.circle")
                .accessibilityHidden(true)
            Text(text)
            Button(action: onClose) { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .help(Text("common.dismiss"))
                .accessibilityLabel(Text("common.dismiss"))
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: Capsule())
        .shadow(radius: 2, y: 1)
    }
}
