import Observation
import SwiftUI

/// The symbol shown in the menu bar. Purely cosmetic, but people are picky
/// about their menu bar — and a speaker icon isn't obvious to everyone.
enum MenuBarIcon: String, CaseIterable, Identifiable {
    case speaker
    case headphones
    case waveform
    case equalizer

    var id: String { rawValue }

    /// SF Symbol name. All four are template symbols, so macOS tints them for
    /// light/dark menu bars automatically.
    var symbolName: String {
        switch self {
        case .speaker:    return "hifispeaker.2.fill"
        case .headphones: return "headphones"
        case .waveform:   return "waveform"
        case .equalizer:  return "slider.vertical.3"
        }
    }

    var displayName: String {
        switch self {
        case .speaker:    return "Altavoces"
        case .headphones: return "Auriculares"
        case .waveform:   return "Onda de sonido"
        case .equalizer:  return "Ecualizador"
        }
    }
}

/// Look-and-feel preferences, persisted to UserDefaults.
@MainActor
@Observable
final class AppearanceSettings {
    static let shared = AppearanceSettings()

    private let defaults = UserDefaults.standard
    private let iconKey = "appearance.menuBarIcon"

    var menuBarIcon: MenuBarIcon {
        didSet {
            guard menuBarIcon != oldValue else { return }
            defaults.set(menuBarIcon.rawValue, forKey: iconKey)
        }
    }

    private init() {
        let stored = defaults.string(forKey: iconKey) ?? ""
        menuBarIcon = MenuBarIcon(rawValue: stored) ?? .speaker
    }
}
