import Foundation
import Observation

/// Spotify Connect transfer through Spotify Desktop's bundled helper.
@MainActor
@Observable
final class SpotifyConnectStore {
    private(set) var isEnabled: Bool {
        didSet { userDefaults.set(isEnabled, forKey: Keys.enabled) }
    }

    private(set) var status = SpotifyDesktopStatus(helperInstalled: false, appRunning: false, isLoggedIn: false)
    private(set) var devices: [SpotifyDesktopDevice] = []
    private(set) var activeDeviceID: String?
    private(set) var statusMessage: String
    private(set) var isRefreshing = false
    private(set) var isTransferring = false

    /// Receives user-facing errors (shown in the menu).
    @ObservationIgnored var onError: ((String) -> Void)?

    @ObservationIgnored private let client: SpotifyDesktopClient
    @ObservationIgnored private let userDefaults: UserDefaults

    init(client: SpotifyDesktopClient, userDefaults: UserDefaults) {
        self.client = client
        self.userDefaults = userDefaults
        let isEnabled = userDefaults.bool(forKey: Keys.enabled)
        self.isEnabled = isEnabled
        self.statusMessage = isEnabled ? "Checking Spotify..." : "Spotify disabled"
    }

    var isReady: Bool {
        status.isReady
    }

    /// Turning the menu on first checks that Spotify Desktop can actually transfer.
    func setEnabled(_ enabled: Bool) {
        guard enabled else {
            isEnabled = false
            devices = []
            activeDeviceID = nil
            statusMessage = "Spotify disabled"
            return
        }

        Task {
            await refresh()
            if isReady {
                isEnabled = true
            } else {
                onError?(statusMessage)
            }
        }
    }

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        do {
            status = try await client.status()

            guard status.isReady else {
                devices = []
                activeDeviceID = nil
                statusMessage = Self.message(for: status)
                return
            }

            let snapshot = try await client.listDevices()
            devices = snapshot.devices.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            activeDeviceID = snapshot.activeDeviceID
            statusMessage = devices.isEmpty ? "No Spotify Connect devices" : "Spotify Connect ready"
        } catch {
            devices = []
            activeDeviceID = nil
            statusMessage = error.localizedDescription
        }
    }

    func transfer(to device: SpotifyDesktopDevice) {
        guard !isTransferring else { return }
        isTransferring = true

        Task {
            defer { isTransferring = false }
            do {
                try await client.transferPlayback(to: device.deviceID)
                activeDeviceID = device.deviceID
                statusMessage = "Transferred to \(device.name)"
                await refresh()
            } catch {
                onError?(error.localizedDescription)
            }
        }
    }

    private static func message(for status: SpotifyDesktopStatus) -> String {
        if !status.helperInstalled { return "Install Spotify Desktop to enable Spotify Connect." }
        if !status.appRunning { return "Open Spotify Desktop to enable Spotify Connect." }
        if !status.isLoggedIn { return "Log in to Spotify Desktop to enable Spotify Connect." }
        return "Spotify Connect ready"
    }

    private enum Keys {
        static let enabled = "spotifyTransferEnabled"
    }
}
