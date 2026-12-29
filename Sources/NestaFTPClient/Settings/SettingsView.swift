import AppKit
import NestaCore
import SwiftUI

/// Settings (§5.1 item 11): General, Transfers, Connection, Appearance.
struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("settings.tab.general", systemImage: "gearshape") }
            TransferSettings().tabItem { Label("settings.tab.transfers", systemImage: "arrow.up.arrow.down") }
            ConnectionSettings().tabItem { Label("settings.tab.connection", systemImage: "network") }
            AppearanceSettings().tabItem { Label("settings.tab.appearance", systemImage: "paintpalette") }
        }
        .frame(width: 520)
        .onDisappear { WindowRegistry.shared.applySettingsToAll() }
    }
}

private struct GeneralSettings: View {
    @AppStorage("appLanguage") private var language: AppLanguage = .system
    @AppStorage(Pref.restoreWindows) private var restore = true
    @AppStorage(Pref.showHidden) private var showHidden = false
    @AppStorage(Pref.logRetention) private var retention = 30
    @State private var showRestartHint = false

    var body: some View {
        Form {
            Picker("settings.language", selection: $language) {
                ForEach(AppLanguage.allCases) { lang in
                    if lang == .system { Text("settings.language.system").tag(lang) }
                    else { Text(verbatim: lang.nativeName).tag(lang) }
                }
            }
            .onChange(of: language) { newValue in
                newValue.apply()
                showRestartHint = true
            }
            if showRestartHint {
                Label("settings.language.restart", systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
            }
            Toggle("settings.restoreWindows", isOn: $restore)
            Toggle("settings.showHidden", isOn: $showHidden)
            Stepper(value: $retention, in: 1...365) { Text("settings.logRetention \(retention)") }
            Button("settings.knownHosts.reveal") {
                NSWorkspace.shared.activateFileViewerSelecting([AppPaths.supportDirectory.appendingPathComponent("known_hosts")])
            }
        }
        .formStyle(.grouped)
    }
}

private struct TransferSettings: View {
    @AppStorage(Pref.maxConcurrent) private var maxConcurrent = 3
    @AppStorage(Pref.preserveMtime) private var preserve = true
    @AppStorage(Pref.followLinks) private var follow = true
    @AppStorage(Pref.skipDSStore) private var skipDS = true
    @AppStorage(Pref.downloadFolder) private var downloadFolder = ""

    var body: some View {
        Form {
            Stepper(value: $maxConcurrent, in: 1...8) { Text("settings.maxConcurrent \(maxConcurrent)") }
            Toggle("settings.preserveMtime", isOn: $preserve)
            Toggle("settings.followLinks", isOn: $follow)
            Toggle("settings.skipDSStore", isOn: $skipDS)
            HStack {
                Text("settings.downloadFolder")
                Spacer()
                Text(verbatim: (downloadFolder as NSString).abbreviatingWithTildeInPath).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                Button("profile.choose") {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = false
                    panel.canChooseDirectories = true
                    if panel.runModal() == .OK, let u = panel.url { downloadFolder = u.path }
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct ConnectionSettings: View {
    @AppStorage(Pref.connectTimeout) private var timeout = 20
    @AppStorage(Pref.duoTimeout) private var duoTimeout = 60

    var body: some View {
        Form {
            Stepper(value: $timeout, in: 5...120, step: 5) { Text("settings.connectTimeout \(timeout)") }
            Stepper(value: $duoTimeout, in: 15...300, step: 15) { Text("settings.duoTimeout \(duoTimeout)") }
            Button("settings.resetWarnings") {
                Pref.defaults.removeObject(forKey: Pref.ftpWarningShown)
                Pref.defaults.removeObject(forKey: Pref.bookmarkAutoConnectConfirmed)
            }
        }
        .formStyle(.grouped)
    }
}

private struct AppearanceSettings: View {
    @AppStorage("colorIntensity") private var intensity: ColorIntensity = .medium
    @AppStorage(Pref.showLocalPane) private var localPane = false
    @AppStorage(Pref.showSidebar) private var sidebar = false

    var body: some View {
        Form {
            Picker("settings.intensity", selection: $intensity) {
                ForEach(ColorIntensity.allCases) { Text($0.titleKey).tag($0) }
            }
            .pickerStyle(.segmented)
            Toggle("settings.localPane", isOn: $localPane)
            Toggle("settings.sidebar", isOn: $sidebar)
        }
        .formStyle(.grouped)
        .onChange(of: localPane) { v in WindowRegistry.shared.all.forEach { $0.showLocalPane = v } }
        .onChange(of: sidebar) { v in WindowRegistry.shared.all.forEach { $0.showSidebar = v } }
    }
}

/// Supported UI languages (§10). Names are shown in their own language and never translated.
enum AppLanguage: String, CaseIterable, Identifiable {
    case system, en, ja, zhHant = "zh-Hant", zhHans = "zh-Hans"
    var id: String { rawValue }

    var nativeName: String {
        switch self {
        case .system: return ""
        case .en: return "English"
        case .ja: return "日本語"
        case .zhHant: return "繁體中文"
        case .zhHans: return "简体中文"
        }
    }

    /// Takes effect on next launch.
    func apply() {
        if self == .system {
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        } else {
            UserDefaults.standard.set([rawValue], forKey: "AppleLanguages")
        }
    }
}
