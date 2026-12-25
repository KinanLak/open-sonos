import AppKit
import Observation

@MainActor
final class OpenSonosAppDelegate: NSObject, NSApplicationDelegate {
    let store = SonosStore()
    let integrations = IntegrationSettings()
    let hotkeyManager = HotkeyManager()
    let nowPlayingController = NowPlayingPanelController()

    private lazy var systemNowPlaying = SystemNowPlayingIntegration(store: store)
    private let menuBarInteractions = MenuBarInteractions()
    private let trackNotifier = TrackNotifier()

    func applicationDidFinishLaunching(_ notification: Notification) {
        nowPlayingController.store = store

        hotkeyManager.onAction = { [weak self] action in
            guard let self else { return }
            switch action {
            case .playPause: store.togglePlayback()
            case .nextTrack: store.nextTrack()
            case .previousTrack: store.previousTrack()
            case .volumeUp: store.stepGroupVolume(5)
            case .volumeDown: store.stepGroupVolume(-5)
            case .toggleMute: store.toggleMute()
            }
            if integrations.isEnabled(.nowPlayingPopup) {
                nowPlayingController.show()
            }
        }

        menuBarInteractions.onVolumeStep = { [weak self] step in self?.store.stepGroupVolume(step) }
        menuBarInteractions.onTogglePlayback = { [weak self] in self?.store.togglePlayback() }
        menuBarInteractions.start()

        observe { [weak self] in
            guard let self else { return }
            hotkeyManager.setEnabled(integrations.isEnabled(.globalShortcuts))
            menuBarInteractions.isScrollEnabled = integrations.isEnabled(.menuBarScrollVolume)
            menuBarInteractions.isOptionClickEnabled = integrations.isEnabled(.menuBarOptionClick)
            systemNowPlaying.setEnabled(integrations.isEnabled(.mediaKeys))
            trackNotifier.setEnabled(integrations.isEnabled(.trackNotifications))
        }

        observe { [weak self] in
            guard let self else { return }
            systemNowPlaying.update()
            trackNotifier.update(group: store.selectedGroup)
        }

        // Bootstrap at launch — not from the menu, which may never be opened.
        Task { await store.startIfNeeded() }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            Task { await store.handleIncomingURL(url) }
        }
    }

    /// Runs `body` now and again whenever an observable value it read changes.
    private func observe(_ body: @escaping @MainActor () -> Void) {
        withObservationTracking(body) { [weak self] in
            Task { @MainActor in self?.observe(body) }
        }
    }
}
