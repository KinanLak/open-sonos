import AppKit
import MediaPlayer

/// Publishes the selected group to macOS "Now Playing" and takes the remote
/// commands that come with it: ⏯ ⏮ ⏭ keys, the Control Center module and
/// headphone buttons all end up controlling Sonos.
@MainActor
final class SystemNowPlayingIntegration {
    private weak var store: SonosStore?
    private var isEnabled = false
    private var artworkURL: URL?
    private var artwork: MPMediaItemArtwork?
    private var artworkTask: Task<Void, Never>?

    init(store: SonosStore) {
        self.store = store
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        if enabled {
            registerCommands()
            update()
        } else {
            unregisterCommands()
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            MPNowPlayingInfoCenter.default().playbackState = .stopped
        }
    }

    /// Mirrors the selected group; call it whenever the store changes.
    func update() {
        guard isEnabled else { return }
        let center = MPNowPlayingInfoCenter.default()

        guard let group = store?.selectedGroup, let track = group.track else {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            return
        }

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist ?? group.name,
            MPNowPlayingInfoPropertyPlaybackRate: group.isPlaying ? 1.0 : 0.0,
        ]
        if let album = track.album {
            info[MPMediaItemPropertyAlbumTitle] = album
        }
        if let position = group.position {
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = position.elapsed(at: Date(), isPlaying: group.isPlaying)
            if position.duration > 0 {
                info[MPMediaItemPropertyPlaybackDuration] = position.duration
            }
        }
        if let artwork, artworkURL == track.albumArtURL {
            info[MPMediaItemPropertyArtwork] = artwork
        } else {
            loadArtwork(track.albumArtURL)
        }

        center.nowPlayingInfo = info
        center.playbackState = group.isPlaying ? .playing : .paused
    }

    private func loadArtwork(_ url: URL?) {
        guard url != artworkURL else { return }
        artworkURL = url
        artwork = nil
        artworkTask?.cancel()
        guard let url else { return }

        artworkTask = Task {
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  let image = NSImage(data: data),
                  !Task.isCancelled, artworkURL == url else { return }
            artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            update()
        }
    }

    // MARK: - Remote commands

    private func registerCommands() {
        let center = MPRemoteCommandCenter.shared()

        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            self?.perform { $0.togglePlayback() } ?? .noActionableNowPlayingItem
        }
        center.playCommand.addTarget { [weak self] _ in
            self?.perform { $0.setPlaying(true) } ?? .noActionableNowPlayingItem
        }
        center.pauseCommand.addTarget { [weak self] _ in
            self?.perform { $0.setPlaying(false) } ?? .noActionableNowPlayingItem
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            self?.perform { $0.nextTrack() } ?? .noActionableNowPlayingItem
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            self?.perform { $0.previousTrack() } ?? .noActionableNowPlayingItem
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let position = event.positionTime
            return self?.perform { $0.seek(to: position) } ?? .noActionableNowPlayingItem
        }
    }

    private func unregisterCommands() {
        let center = MPRemoteCommandCenter.shared()
        for command in [
            center.togglePlayPauseCommand, center.playCommand, center.pauseCommand,
            center.nextTrackCommand, center.previousTrackCommand, center.changePlaybackPositionCommand,
        ] {
            command.removeTarget(nil)
        }
    }

    // Remote command handlers are called on the main thread.
    nonisolated private func perform(_ action: @escaping @MainActor (SonosStore) -> Void) -> MPRemoteCommandHandlerStatus {
        MainActor.assumeIsolated {
            guard let store = self.store, store.selectedGroup != nil else { return .noActionableNowPlayingItem }
            action(store)
            return .success
        }
    }
}
