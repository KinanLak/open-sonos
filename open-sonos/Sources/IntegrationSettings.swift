import Foundation
import Observation

/// The macOS integrations, each one switchable from Settings › Integrations.
enum MacIntegration: String, CaseIterable, Identifiable {
    /// ⏯ ⏮ ⏭ keys, the Control Center "Now Playing" module and Bluetooth
    /// headphone controls drive the selected Sonos group.
    case mediaKeys
    /// The shortcuts recorded in Settings › Shortcuts work from any app.
    case globalShortcuts
    /// A small Now Playing panel appears briefly after a global shortcut.
    case nowPlayingPopup
    /// Scrolling over the menu bar icon changes the selected group's volume.
    case menuBarScrollVolume
    /// ⌥-clicking the menu bar icon plays or pauses instead of opening the menu.
    case menuBarOptionClick
    /// A notification shows each new track on the selected group.
    case trackNotifications

    var id: String { rawValue }

    var title: String {
        switch self {
        case .mediaKeys: return "Media keys & Control Center"
        case .globalShortcuts: return "Global keyboard shortcuts"
        case .nowPlayingPopup: return "Now Playing popup"
        case .menuBarScrollVolume: return "Scroll on icon for volume"
        case .menuBarOptionClick: return "⌥-click icon to play/pause"
        case .trackNotifications: return "Track change notifications"
        }
    }

    /// Only where turning it on has a side effect worth knowing.
    var detail: String? {
        switch self {
        case .mediaKeys: return "Takes the media keys from Music and Spotify."
        default: return nil
        }
    }

    var symbolName: String {
        switch self {
        case .mediaKeys: return "playpause"
        case .globalShortcuts: return "command"
        case .nowPlayingPopup: return "rectangle.inset.topright.filled"
        case .menuBarScrollVolume: return "computermouse"
        case .menuBarOptionClick: return "option"
        case .trackNotifications: return "bell.badge"
        }
    }

    fileprivate var isOnByDefault: Bool {
        switch self {
        case .globalShortcuts, .nowPlayingPopup, .menuBarScrollVolume, .menuBarOptionClick: return true
        case .mediaKeys, .trackNotifications: return false
        }
    }

    fileprivate var defaultsKey: String { "integration.\(rawValue)" }
}

@MainActor
@Observable
final class IntegrationSettings {
    private var enabled: Set<MacIntegration>
    @ObservationIgnored private let userDefaults: UserDefaults

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        enabled = Set(MacIntegration.allCases.filter { integration in
            userDefaults.object(forKey: integration.defaultsKey) as? Bool ?? integration.isOnByDefault
        })
    }

    func isEnabled(_ integration: MacIntegration) -> Bool {
        enabled.contains(integration)
    }

    func set(_ integration: MacIntegration, enabled isOn: Bool) {
        if isOn {
            enabled.insert(integration)
        } else {
            enabled.remove(integration)
        }
        userDefaults.set(isOn, forKey: integration.defaultsKey)
    }
}
