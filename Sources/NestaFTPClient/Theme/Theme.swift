import AppKit
import NestaCore
import SwiftUI

/// Colour intensity chosen in Settings (§4.3).
enum ColorIntensity: String, CaseIterable, Identifiable, Codable {
    case low, medium, high
    var id: String { rawValue }

    /// How strongly the base colour is mixed into window chrome.
    var chromeAmount: CGFloat {
        switch self {
        case .low: return 0.35
        case .medium: return 0.6
        case .high: return 0.85
        }
    }

    var titleKey: LocalizedStringKey {
        switch self {
        case .low: return "settings.intensity.low"
        case .medium: return "settings.intensity.medium"
        case .high: return "settings.intensity.high"
        }
    }
}

/// Central theme: every view reads colours from here, nothing is hard-coded in views (§4.3).
struct Theme: Equatable {
    let isTinted: Bool
    /// Title bar, toolbar and status bar background.
    let chrome: NSColor
    let chromeText: NSColor
    let chromeSecondaryText: NSColor
    /// File list background (pale tint).
    let listBackground: NSColor
    let listText: NSColor
    let listSecondaryText: NSColor
    /// Popovers, queue panel, log panel.
    let panelBackground: NSColor
    let panelText: NSColor

    /// Toolbar symbol colour scheme follows chrome text (white text → dark scheme).
    var chromeColorScheme: ColorScheme {
        chromeText.relativeLuminance > 0.5 ? .dark : .light
    }

    static let neutral = Theme(
        isTinted: false,
        chrome: .windowBackgroundColor,
        chromeText: .labelColor,
        chromeSecondaryText: .secondaryLabelColor,
        listBackground: .controlBackgroundColor,
        listText: .labelColor,
        listSecondaryText: .secondaryLabelColor,
        panelBackground: .windowBackgroundColor,
        panelText: .labelColor
    )

    /// Derives every region's colours from a single base colour.
    static func make(base: NSColor, intensity: ColorIntensity, scheme: ColorScheme, isActive: Bool) -> Theme {
        let dark = scheme == .dark
        var b = RGB(base)

        if dark { b = b.adjustedHSB(saturation: 0.75, brightness: 0.62) }   // dim and desaturate in dark mode
        if !isActive { b = b.adjustedHSB(saturation: 0.75, brightness: 1.0) } // slightly muted when in background

        let windowBG = dark ? RGB(0.16, 0.16, 0.17) : RGB(0.96, 0.96, 0.96)
        let listBG = dark ? RGB(0.11, 0.11, 0.12) : RGB(1, 1, 1)

        let chrome = windowBG.mixed(with: b, amount: intensity.chromeAmount)
        let list = listBG.mixed(with: b, amount: intensity.chromeAmount * (dark ? 0.22 : 0.16))
        let panel = windowBG.mixed(with: b, amount: intensity.chromeAmount * 0.35)

        let chromeText = chrome.bestTextColor
        let listText = list.bestTextColor
        let panelText = panel.bestTextColor

        return Theme(
            isTinted: true,
            chrome: chrome.nsColor,
            chromeText: chromeText.nsColor,
            chromeSecondaryText: chromeText.secondary(on: chrome).nsColor,
            listBackground: list.nsColor,
            listText: listText.nsColor,
            listSecondaryText: listText.secondary(on: list).nsColor,
            panelBackground: panel.nsColor,
            panelText: panelText.nsColor
        )
    }
}

/// Preset palette (§4.3). Custom colours come from a ColorPicker.
enum PaletteColor: String, CaseIterable, Identifiable, Codable {
    case red, orange, yellow, green, blue, purple, gray
    var id: String { rawValue }

    var nsColor: NSColor {
        switch self {
        case .red: return NSColor(srgbRed: 0.90, green: 0.22, blue: 0.21, alpha: 1)
        case .orange: return NSColor(srgbRed: 0.96, green: 0.55, blue: 0.13, alpha: 1)
        case .yellow: return NSColor(srgbRed: 0.98, green: 0.80, blue: 0.18, alpha: 1)
        case .green: return NSColor(srgbRed: 0.20, green: 0.70, blue: 0.33, alpha: 1)
        case .blue: return NSColor(srgbRed: 0.16, green: 0.45, blue: 0.90, alpha: 1)
        case .purple: return NSColor(srgbRed: 0.58, green: 0.32, blue: 0.82, alpha: 1)
        case .gray: return NSColor(srgbRed: 0.50, green: 0.52, blue: 0.55, alpha: 1)
        }
    }
}

extension NSColor {
    var relativeLuminance: CGFloat { RGB(self).relativeLuminance }
}

// MARK: - Environment

private struct ThemeKey: EnvironmentKey {
    static let defaultValue = Theme.neutral
}

extension EnvironmentValues {
    var theme: Theme {
        get { self[ThemeKey.self] }
        set { self[ThemeKey.self] = newValue }
    }
}
