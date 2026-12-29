import AppKit
import NestaCore
import SwiftUI

/// Profile editor (§4.1). Secrets are written to the Keychain only; never to profiles.json.
struct ProfileEditorView: View {
    let isNew: Bool
    let done: (Profile?) -> Void
    @State private var p: Profile
    @State private var password = ""
    @State private var passphrase = ""
    @State private var seed = ""
    @State private var seedRevealed = false
    @State private var hadPassword: Bool
    @State private var hadPassphrase: Bool
    @State private var hadSeed: Bool
    @State private var customColor: Color
    @State private var portText: String
    @Environment(\.colorScheme) private var scheme
    @AppStorage("colorIntensity") private var intensity: ColorIntensity = .medium

    init(profile: Profile, isNew: Bool, done: @escaping (Profile?) -> Void) {
        self.isNew = isNew
        self.done = done
        _p = State(initialValue: profile)
        _hadPassword = State(initialValue: !isNew && Keychain.get(.password, for: profile.id) != nil)
        _hadPassphrase = State(initialValue: !isNew && Keychain.get(.passphrase, for: profile.id) != nil)
        _hadSeed = State(initialValue: !isNew && Keychain.get(.totpSeed, for: profile.id) != nil)
        _customColor = State(initialValue: Color(nsColor: profile.color.nsColor))
        _portText = State(initialValue: String(profile.port))
    }

    private var isFTP: Bool { p.protocolKind != .sftp }

    var body: some View {
        VStack(spacing: 0) {
            preview
            Form {
                Section {
                    TextField("profile.name", text: $p.name)
                    Picker("profile.protocol", selection: $p.protocolKind) {
                        ForEach(ProtocolKind.allCases, id: \.self) { Text(verbatim: $0.displayName).tag($0) }
                    }
                    .onChange(of: p.protocolKind) { k in
                        if [21, 22, 990].contains(p.port) || portText.isEmpty { p.port = k.defaultPort; portText = String(k.defaultPort) }
                        if k != .sftp { p.authMethod = .password; p.twoFactor = .none }
                    }
                    TextField("profile.host", text: $p.host)
                    TextField("profile.port", text: $portText)
                        .onChange(of: portText) { t in if let v = Int(t.filter(\.isNumber)), (1...65535).contains(v) { p.port = v } }
                    if p.protocolKind == .ftp {
                        Label("profile.ftp.plainWarning", systemImage: "lock.open").font(.caption).foregroundStyle(.orange)
                    }
                }
                Section("profile.section.auth") {
                    if isFTP { Toggle("profile.anonymous", isOn: $p.anonymous) }
                    if !(isFTP && p.anonymous) {
                        TextField("profile.username", text: $p.username)
                    }
                    Picker("profile.authMethod", selection: $p.authMethod) {
                        Text("auth.method.password").tag(AuthMethod.password)
                        Text("auth.method.password2fa").tag(AuthMethod.passwordTwoFactor)
                        Text("auth.method.key").tag(AuthMethod.key)
                        Text("auth.method.key2fa").tag(AuthMethod.keyTwoFactor)
                    }
                    .disabled(isFTP)
                    if isFTP {
                        Text("profile.ftp.authNote").font(.caption).foregroundStyle(.secondary)
                    }
                    if !(isFTP && p.anonymous) && !p.authMethod.usesKey {
                        secretField("profile.password", text: $password, saved: hadPassword)
                    }
                    if p.authMethod.usesKey && !isFTP {
                        HStack {
                            TextField("profile.keyPath", text: $p.keyPath)
                            Button("profile.choose") { chooseKey() }
                        }
                        secretField("profile.passphrase", text: $passphrase, saved: hadPassphrase)
                        if p.authMethod == .keyTwoFactor || p.authMethod == .key {
                            Text("profile.key.note").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if p.authMethod.usesTwoFactor && !isFTP {
                    Section("profile.section.2fa") {
                        Picker("profile.2faType", selection: $p.twoFactor) {
                            Text("twofactor.none").tag(TwoFactorType.none)
                            Text("twofactor.totp").tag(TwoFactorType.totp)
                            Text("twofactor.menu").tag(TwoFactorType.interactiveMenu)
                        }
                        if p.twoFactor == .totp {
                            HStack {
                                Group {
                                    if seedRevealed { TextField("profile.totpSeed", text: $seed) }
                                    else { SecureField("profile.totpSeed", text: $seed, prompt: Text(hadSeed ? "profile.secret.saved" : "profile.totpSeed.prompt")) }
                                }
                                Button { seedRevealed.toggle() } label: { Image(systemName: seedRevealed ? "eye.slash" : "eye") }
                                    .buttonStyle(.borderless)
                                    .help(Text("profile.totpSeed.reveal"))
                                    .accessibilityLabel(Text("profile.totpSeed.reveal"))
                                if hadSeed {
                                    Button("profile.secret.remove") { hadSeed = false; seed = "" }.controlSize(.small)
                                }
                            }
                            TOTPTestRow(seed: seed.isEmpty && hadSeed ? (Keychain.get(.totpSeed, for: p.id)?.value ?? "") : seed)
                            Text("profile.totpSeed.note").font(.caption).foregroundStyle(.secondary)
                        }
                        if p.twoFactor == .interactiveMenu {
                            Picker("profile.duoAutoAnswer", selection: Binding(get: { p.duoAutoAnswer ?? "" }, set: { p.duoAutoAnswer = $0.isEmpty ? nil : $0 })) {
                                Text("profile.duoAutoAnswer.off").tag("")
                                Text(verbatim: "1").tag("1")
                                Text(verbatim: "2").tag("2")
                                Text(verbatim: "3").tag("3")
                            }
                            Text("profile.duoAutoAnswer.note").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Section("profile.section.paths") {
                    TextField("profile.remotePath", text: $p.defaultRemotePath, prompt: Text(verbatim: "~"))
                    HStack {
                        TextField("profile.localPath", text: $p.defaultLocalPath, prompt: Text(verbatim: Pref.string(Pref.downloadFolder)))
                        Button("profile.choose") { chooseLocal() }
                    }
                }
                Section("profile.section.color") {
                    HStack(spacing: 10) {
                        ForEach(PaletteColor.allCases) { c in
                            Button { p.color = ProfileColor(c); customColor = Color(nsColor: c.nsColor) } label: {
                                Circle().fill(Color(nsColor: c.nsColor)).frame(width: 20, height: 20)
                                    .overlay(Circle().strokeBorder(.primary, lineWidth: p.color.preset == c.rawValue ? 2 : 0))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text(c.titleKey))
                            .accessibilityAddTraits(p.color.preset == c.rawValue ? .isSelected : [])
                        }
                        ColorPicker("profile.customColor", selection: $customColor, supportsOpacity: false)
                            .onChange(of: customColor) { c in
                                let ns = NSColor(c)
                                if p.color.preset == nil || abs(ns.redComponent(sRGB: true) - p.color.red) > 0.01 {
                                    p.color = ProfileColor(nsColor: ns)
                                }
                            }
                    }
                }
                Section("profile.section.advanced") {
                    if p.protocolKind == .sftp {
                        Toggle("profile.compatibility", isOn: $p.compatibilityMode)
                        Text("profile.compatibility.note").font(.caption).foregroundStyle(.secondary)
                    }
                    if p.protocolKind == .ftps {
                        Toggle("profile.ftpsVerify", isOn: $p.ftpsVerifyCertificate)
                        if let pin = p.ftpsPinnedKey {
                            HStack {
                                Text("profile.ftpsPinned").font(.caption)
                                Text(verbatim: pin).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                                Button("profile.secret.remove") { p.ftpsPinnedKey = nil }.controlSize(.small)
                            }
                        }
                    }
                    Stepper(value: $p.connectTimeout, in: 5...120, step: 5) {
                        Text("profile.timeout \(p.connectTimeout)")
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                if !isValid { Text("profile.required").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("common.cancel", role: .cancel) { done(nil) }.keyboardShortcut(.cancelAction)
                Button(isNew ? "profile.saveConnect" : "common.save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isValid)
            }
            .padding(14)
        }
        .frame(width: 540, height: 640)
    }

    /// Live preview of the window colour (§4.3).
    private var preview: some View {
        let t = Theme.make(base: p.color.nsColor, intensity: intensity, scheme: scheme, isActive: true)
        return VStack(spacing: 0) {
            HStack {
                Image(systemName: "server.rack")
                Text(verbatim: p.name.isEmpty ? String(localized: "profile.preview") : p.name).font(.headline)
                Spacer()
                Text(verbatim: p.host).font(.caption)
            }
            .foregroundStyle(Color(nsColor: t.chromeText))
            .padding(10)
            .background(Color(nsColor: t.chrome))
            HStack {
                Image(systemName: "folder")
                Text(verbatim: "public_html").foregroundStyle(Color(nsColor: t.listText))
                Spacer()
                Text(verbatim: "—").foregroundStyle(Color(nsColor: t.listSecondaryText))
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Color(nsColor: t.listBackground))
        }
        .accessibilityHidden(true)
    }

    private var isValid: Bool {
        !p.host.trimmingCharacters(in: .whitespaces).isEmpty
            && (p.anonymous && isFTP || !p.username.trimmingCharacters(in: .whitespaces).isEmpty)
            && (!p.authMethod.usesKey || isFTP || !p.keyPath.isEmpty)
            && (p.twoFactor != .totp || seed.isEmpty || TOTPGenerator(seed: seed) != nil)
    }

    @ViewBuilder
    private func secretField(_ label: LocalizedStringKey, text: Binding<String>, saved: Bool) -> some View {
        SecureField(label, text: text, prompt: Text(saved ? "profile.secret.saved" : "profile.secret.optional"))
    }

    private func chooseKey() {
        let panel = NSOpenPanel()
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        if panel.runModal() == .OK, let u = panel.url { p.keyPath = u.path }
    }

    private func chooseLocal() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        if panel.runModal() == .OK, let u = panel.url { p.defaultLocalPath = u.path }
    }

    private func save() {
        p.name = p.name.trimmingCharacters(in: .whitespaces)
        p.host = p.host.trimmingCharacters(in: .whitespaces)
        p.username = p.username.trimmingCharacters(in: .whitespaces)
        if p.name.isEmpty { p.name = p.host }
        if isFTP { p.authMethod = .password; p.twoFactor = .none }
        if !p.authMethod.usesTwoFactor { p.twoFactor = .none }
        if !password.isEmpty { _ = Keychain.set(Secret(password), .password, for: p.id) }
        if !passphrase.isEmpty { _ = Keychain.set(Secret(passphrase), .passphrase, for: p.id) }
        if !seed.isEmpty { _ = Keychain.set(Secret(seed.trimmingCharacters(in: .whitespaces)), .totpSeed, for: p.id) }
        else if !hadSeed || p.twoFactor != .totp { _ = Keychain.set(nil, .totpSeed, for: p.id) }
        password = ""; passphrase = ""; seed = ""
        ProfileStore.shared.upsert(p)
        done(p)
    }
}

/// "Test": shows the current code and the seconds left, so clock or seed problems are visible (§3.4).
struct TOTPTestRow: View {
    let seed: String
    @State private var testing = false

    var body: some View {
        HStack {
            Button("profile.totpSeed.test") { testing.toggle() }
                .disabled(seed.isEmpty)
            if testing {
                if let g = TOTPGenerator(seed: seed) {
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        HStack(spacing: 6) {
                            Text(verbatim: g.code(at: ctx.date)).font(.system(.body, design: .monospaced).bold())
                                .textSelection(.enabled)
                            Text("profile.totpSeed.remaining \(g.secondsRemaining(at: ctx.date))").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Label("profile.totpSeed.invalid", systemImage: "xmark.octagon").foregroundStyle(.red).font(.caption)
                }
            }
        }
        .onChange(of: seed) { _ in testing = false }
    }
}

extension NSColor {
    func redComponent(sRGB: Bool) -> Double { Double((usingColorSpace(.sRGB) ?? self).redComponent) }
}

extension PaletteColor {
    var titleKey: LocalizedStringKey {
        switch self {
        case .red: return "color.red"
        case .orange: return "color.orange"
        case .yellow: return "color.yellow"
        case .green: return "color.green"
        case .blue: return "color.blue"
        case .purple: return "color.purple"
        case .gray: return "color.gray"
        }
    }
}
