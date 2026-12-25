import Foundation

enum SonosConnectionSource: String, CaseIterable, Identifiable, Hashable {
    case local
    case cloud

    var id: String { rawValue }

    var label: String {
        switch self {
        case .local:
            return "Local"
        case .cloud:
            return "Cloud"
        }
    }
}

enum SonosPlaybackState: String, Hashable {
    case playing
    case paused
    case stopped
    case transitioning
    case unknown

    init(transportState: String) {
        switch transportState.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
        case "PLAYING", "PLAYBACK_STATE_PLAYING":
            self = .playing
        case "PAUSED_PLAYBACK", "PLAYBACK_STATE_PAUSED":
            self = .paused
        case "STOPPED", "PLAYBACK_STATE_IDLE":
            self = .stopped
        case "TRANSITIONING", "PLAYBACK_STATE_BUFFERING":
            self = .transitioning
        default:
            self = .unknown
        }
    }

    var symbolName: String {
        switch self {
        case .playing:
            return "pause.fill"
        case .paused, .stopped, .transitioning, .unknown:
            return "play.fill"
        }
    }

    var statusLabel: String {
        switch self {
        case .playing:
            return "Playing"
        case .paused:
            return "Paused"
        case .stopped:
            return "Stopped"
        case .transitioning:
            return "Loading"
        case .unknown:
            return "Unknown"
        }
    }
}

struct SonosTrackModel: Hashable {
    var title: String
    var artist: String?
    var album: String?
    var albumArtURL: URL?
    var containerName: String?
    var streamInfo: String?
    var trackURI: String?

    var subtitle: String {
        let components = [artist, album]
            .compactMap { $0?.nilIfBlank }

        if !components.isEmpty {
            return components.joined(separator: " — ")
        }

        if let containerName = containerName?.nilIfBlank {
            return containerName
        }

        return streamInfo?.nilIfBlank ?? "No metadata"
    }
}

struct SonosPlayerModel: Identifiable, Hashable {
    var id: String
    var name: String
    var baseURL: URL?
    var isCoordinator: Bool
    var webSocketURL: URL?
    var capabilities: [String]
    var volume: Int
    var isMuted: Bool
    var volumeIsFixed: Bool
}

struct SonosHouseholdModel: Identifiable, Hashable {
    var id: String
    var source: SonosConnectionSource
    var name: String
    var samplePlayers: [String]
}

struct SonosGroupModel: Identifiable, Hashable {
    var id: String
    var source: SonosConnectionSource
    var householdID: String?
    var name: String
    var coordinatorID: String
    var coordinatorBaseURL: URL?
    var players: [SonosPlayerModel]
    var playbackState: SonosPlaybackState
    var track: SonosTrackModel?
    var volume: Int
    var isMuted: Bool
    var volumeIsFixed: Bool
    var position: SonosPlaybackPosition? = nil

    var isPlaying: Bool {
        playbackState == .playing
    }

    var nowPlayingSummary: String {
        guard let track else {
            return playbackState.statusLabel
        }

        let subtitle = track.subtitle.nilIfBlank
        return subtitle ?? playbackState.statusLabel
    }

    /// Sonos-style group label: "Salon", "Salon + Cuisine", "Salon + 2".
    static func displayName(coordinatorName: String, otherNames: [String]) -> String {
        switch otherNames.count {
        case 0: return coordinatorName
        case 1: return "\(coordinatorName) + \(otherNames[0])"
        default: return "\(coordinatorName) + \(otherNames.count)"
        }
    }

    var averagePlayerVolume: Int {
        guard !players.isEmpty else { return volume }
        let total = players.reduce(0) { $0 + $1.volume }
        return Int((Double(total) / Double(players.count)).rounded())
    }
}

/// Where the current track was at `capturedAt`; the UI extrapolates while playing.
struct SonosPlaybackPosition: Hashable, Sendable {
    var elapsed: TimeInterval
    var duration: TimeInterval
    var capturedAt: Date

    /// Radio streams and line-in report no duration and can't be scrubbed.
    var isSeekable: Bool { duration > 0 }

    func elapsed(at date: Date, isPlaying: Bool) -> TimeInterval {
        let value = isPlaying ? elapsed + date.timeIntervalSince(capturedAt) : elapsed
        return duration > 0 ? min(max(value, 0), duration) : max(value, 0)
    }

    /// Parses UPnP `H:MM:SS` durations; nil for `NOT_IMPLEMENTED` and blanks.
    static func seconds(fromUPnP value: String?) -> TimeInterval? {
        guard let value = value?.nilIfBlank else { return nil }
        let parts = value.split(separator: ":").compactMap { Double($0) }
        guard parts.count == 3 else { return nil }
        return parts[0] * 3600 + parts[1] * 60 + parts[2]
    }

    static func upnpString(from seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }
}

/// A Sonos favorite (station, playlist, album…) as saved in the Sonos app.
struct SonosFavorite: Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var subtitle: String?
    var albumArtURL: URL?
    /// Local favorites: the item's `res` URI and its DIDL metadata.
    var uri: String?
    var metadata: String?
}

struct SonosGroupManagementOption: Identifiable, Hashable {
    var id: String { player.id }
    var player: SonosPlayerModel
    var currentGroupID: String
    var currentGroupName: String
    var isInSelectedGroup: Bool
    var isCoordinator: Bool
    var canJoinSelectedGroup: Bool
    var canLeaveSelectedGroup: Bool

    var statusLabel: String {
        if isCoordinator {
            return "Coordinator"
        }

        if isInSelectedGroup {
            return "In this group"
        }

        return currentGroupName
    }

    var actionLabel: String? {
        if canJoinSelectedGroup {
            return "Add"
        }

        if canLeaveSelectedGroup {
            return "Ungroup"
        }

        return nil
    }
}

extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
