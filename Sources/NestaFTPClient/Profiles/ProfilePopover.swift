import AppKit
import NestaCore
import SwiftUI
import UniformTypeIdentifiers

extension ProfileColor {
    var nsColor: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: 1) }
    init(_ palette: PaletteColor) {
        let c = palette.nsColor.usingColorSpace(.sRGB) ?? palette.nsColor
        self.init(preset: palette.rawValue, red: Double(c.redComponent), green: Double(c.greenComponent), blue: Double(c.blueComponent))
    }
    init(nsColor: NSColor) {
        let c = nsColor.usingColorSpace(.sRGB) ?? nsColor
        self.init(preset: nil, red: Double(c.redComponent), green: Double(c.greenComponent), blue: Double(c.blueComponent))
    }
}

/// Server popover (§5.1 item 1): colour marker + name; single click connects.
struct ProfilePopover: View {
    @ObservedObject var model: WindowModel
    @ObservedObject var store: ProfileStore
    @ObservedObject var session: ConnectionSession
    @Environment(\.theme) private var theme
    @State private var selected: UUID?
    @State private var confirmDelete: Profile?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("profiles.title")
                .font(.headline)
                .padding([.horizontal, .top], 12)
                .padding(.bottom, 6)

            if store.profiles.isEmpty {
                Text("profiles.empty").font(.callout).foregroundStyle(.secondary)
                    .padding(12).frame(maxWidth: .infinity)
            }
            List(selection: $selected) {
                ForEach(store.profiles) { p in
                    row(p).tag(p.id)
                        .contextMenu {
                            Button("profiles.connect") { connect(p) }
                            Button("profiles.edit") { edit(p) }
                            Button("profiles.duplicate") { _ = store.duplicate(p) }
                            Divider()
                            Button("profiles.delete", role: .destructive) { confirmDelete = p }
                        }
                }
                .onMove { store.move(from: $0, to: $1) }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .frame(height: min(320, max(60, CGFloat(store.profiles.count) * 40)))

            Divider().padding(.vertical, 6)

            HStack {
                Button { model.showServers = false; model.sheet = .profileEditor(Profile(), isNew: true) } label: {
                    Label("profiles.add", systemImage: "plus")
                }.help(Text("profiles.add"))
                Button { if let p = store.profile(selected) { edit(p) } } label: { Label("profiles.edit", systemImage: "pencil") }
                    .help(Text("profiles.edit")).disabled(selected == nil)
                Button { if let p = store.profile(selected) { _ = store.duplicate(p) } } label: { Label("profiles.duplicate", systemImage: "plus.square.on.square") }
                    .help(Text("profiles.duplicate")).disabled(selected == nil)
                Button { confirmDelete = store.profile(selected) } label: { Label("profiles.delete", systemImage: "minus") }
                    .help(Text("profiles.delete")).disabled(selected == nil)
                Menu {
                    Button("profiles.import") { importProfiles() }
                    Button("profiles.export") { model.showServers = false; model.sheet = .exportProfiles }
                        .disabled(store.profiles.isEmpty)
                } label: { Label("profiles.more", systemImage: "ellipsis.circle") }
                .menuIndicator(.hidden).fixedSize()
                Spacer()
                if session.isConnected || session.isBusy {
                    Button("profiles.disconnect") {
                        model.showServers = false
                        if session.isBusy { session.cancelConnect() } else { model.disconnect() }
                    }
                    .labelStyle(.titleOnly)
                }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .padding([.horizontal, .bottom], 12)
        }
        .frame(width: 320)
        .foregroundStyle(Color(nsColor: theme.panelText))
        .background(Color(nsColor: theme.panelBackground))
        .confirmationDialog(Text("profiles.delete.confirm \(confirmDelete?.name ?? String())"),
                            isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button("profiles.delete", role: .destructive) {
                if let p = confirmDelete { store.delete(p) }
                confirmDelete = nil
            }
        } message: { Text("profiles.delete.message") }
    }

    private func row(_ p: Profile) -> some View {
        HStack(spacing: 8) {
            Circle().fill(Color(nsColor: p.color.nsColor)).frame(width: 10, height: 10).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: p.name.isEmpty ? p.host : p.name)
                Text(verbatim: "\(p.protocolKind.displayName) · \(p.host)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if session.profile?.id == p.id && session.isConnected {
                Image(systemName: "checkmark").accessibilityLabel(Text("profiles.current"))
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 1) { connect(p) }
        .help(Text("profiles.clickToConnect"))
    }

    private func connect(_ p: Profile) {
        model.showServers = false
        model.connect(p)
    }

    private func edit(_ p: Profile) {
        model.showServers = false
        model.sheet = .profileEditor(p, isNew: false)
    }

    /// Imports a profiles JSON (§4.2). New IDs are assigned; secrets are imported only if present.
    private func importProfiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) else { return }
        guard let file = try? JSONDecoder().decode(ProfileExport.self, from: data) else {
            model.errorMessage = String(localized: "profiles.import.invalid")
            return
        }
        for var entry in file.profiles {
            let newID = UUID()
            let oldID = entry.profile.id
            entry.profile.id = newID
            store.upsert(entry.profile)
            if let s = entry.secrets {
                if let v = s.password { _ = Keychain.set(Secret(v), .password, for: newID) }
                if let v = s.passphrase { _ = Keychain.set(Secret(v), .passphrase, for: newID) }
                if let v = s.totpSeed { _ = Keychain.set(Secret(v), .totpSeed, for: newID) }
            }
            _ = oldID
        }
        model.flash(String(localized: "profiles.import.done \(file.profiles.count)"))
    }
}

/// Export file format. Secrets only when the user explicitly opted in.
struct ProfileExport: Codable {
    struct Secrets: Codable { var password: String?; var passphrase: String?; var totpSeed: String? }
    struct Entry: Codable { var profile: Profile; var secrets: Secrets? }
    var format = "nesta-profiles"
    var version = 1
    var profiles: [Entry]
}

/// §4.2: export excludes secrets by default; including them needs a checkbox + risk warning.
struct ExportProfilesSheet: View {
    let done: () -> Void
    @ObservedObject private var store = ProfileStore.shared
    @State private var selection: Set<UUID> = Set(ProfileStore.shared.profiles.map(\.id))
    @State private var includeSecrets = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("profiles.export.title").font(.headline)
            List(store.profiles) { p in
                Toggle(isOn: Binding(get: { selection.contains(p.id) },
                                     set: { if $0 { selection.insert(p.id) } else { selection.remove(p.id) } })) {
                    Text(verbatim: "\(p.name) — \(p.host)")
                }
            }
            .frame(height: 180)
            Toggle("profiles.export.includeSecrets", isOn: $includeSecrets)
            if includeSecrets {
                Label("profiles.export.risk", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("common.cancel", role: .cancel, action: done).keyboardShortcut(.cancelAction)
                Button("profiles.export.save") { save() }.keyboardShortcut(.defaultAction).disabled(selection.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Nesta Profiles.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let entries = store.profiles.filter { selection.contains($0.id) }.map { p -> ProfileExport.Entry in
            var copy = p
            copy.ftpsPinnedKey = p.ftpsPinnedKey
            let secrets = includeSecrets ? ProfileExport.Secrets(
                password: Keychain.get(.password, for: p.id)?.value,
                passphrase: Keychain.get(.passphrase, for: p.id)?.value,
                totpSeed: Keychain.get(.totpSeed, for: p.id)?.value) : nil
            return ProfileExport.Entry(profile: copy, secrets: secrets)
        }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(ProfileExport(profiles: entries)) {
            try? data.write(to: url, options: .atomic)
            if includeSecrets { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
        }
        done()
    }
}
