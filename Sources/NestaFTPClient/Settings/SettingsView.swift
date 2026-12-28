import SwiftUI

/// Settings scene. Prototype C: appearance + language only.
struct SettingsView: View {
    @AppStorage("colorIntensity") private var intensity: ColorIntensity = .medium
    @AppStorage("appLanguage") private var language: AppLanguage = .system
    @State private var showRestartHint = false

    var body: some View {
        Form {
            Picker("settings.intensity", selection: $intensity) {
                ForEach(ColorIntensity.allCases) { Text($0.titleKey).tag($0) }
            }
            .pickerStyle(.segmented)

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
                Label("settings.language.restart", systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .padding(.vertical, 8)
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
