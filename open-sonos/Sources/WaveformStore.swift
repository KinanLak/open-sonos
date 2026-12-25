import Foundation
import Observation

/// Waveform animation settings, including the optional BPM sync that looks up
/// the playing track's tempo.
@MainActor
@Observable
final class WaveformStore {
    var isBPMSyncEnabled: Bool {
        didSet {
            userDefaults.set(isBPMSyncEnabled, forKey: Keys.bpmEnabled)
            lastTrackKey = nil
            if isBPMSyncEnabled {
                update(track: lastTrack, isPlaying: lastIsPlaying)
            } else {
                currentBPM = nil
                bpmStatusMessage = ""
            }
        }
    }

    /// Menu bar animation frame rate.
    var fps: Double {
        didSet { userDefaults.set(fps, forKey: Keys.fps) }
    }

    private(set) var currentBPM: Double?
    private(set) var bpmStatusMessage = ""

    @ObservationIgnored private let bpmClient: BPMClient
    @ObservationIgnored private let userDefaults: UserDefaults
    @ObservationIgnored private var lastTrackKey: String?
    @ObservationIgnored private var lastTrack: SonosTrackModel?
    @ObservationIgnored private var lastIsPlaying = false

    init(bpmClient: BPMClient = BPMClient(), userDefaults: UserDefaults) {
        self.bpmClient = bpmClient
        self.userDefaults = userDefaults
        self.isBPMSyncEnabled = userDefaults.bool(forKey: Keys.bpmEnabled)
        let savedFPS = userDefaults.double(forKey: Keys.fps)
        self.fps = savedFPS > 0 ? savedFPS : 10
    }

    /// Called whenever the selected group's track or playback state may have changed.
    /// Looks the tempo up once per track.
    func update(track: SonosTrackModel?, isPlaying: Bool) {
        lastTrack = track
        lastIsPlaying = isPlaying

        guard isBPMSyncEnabled, let track else {
            if !isPlaying { currentBPM = nil }
            return
        }

        let key = "\(track.title)|\(track.artist ?? "")"
        guard key != lastTrackKey else { return }
        lastTrackKey = key
        bpmStatusMessage = "Searching..."

        Task {
            let result: Result<Double?, Error>
            do {
                result = .success(try await bpmClient.searchBPM(title: track.title, artist: track.artist))
            } catch {
                result = .failure(error)
            }

            // The track changed while this lookup ran: a newer lookup owns the state.
            guard lastTrackKey == key else { return }

            switch result {
            case .success(let tempo?):
                currentBPM = tempo
                bpmStatusMessage = "\(Int(tempo)) BPM"
            case .success(nil):
                currentBPM = nil
                bpmStatusMessage = "Track not found"
            case .failure(let error):
                currentBPM = nil
                bpmStatusMessage = "Error: \(error.localizedDescription)"
            }
        }
    }

    private enum Keys {
        static let bpmEnabled = "bpmSyncEnabled"
        static let fps = "waveformFPS"
    }
}
