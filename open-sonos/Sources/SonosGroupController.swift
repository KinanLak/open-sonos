import Foundation

/// Sends commands to a Sonos group over one transport: the LAN (UPnP/SOAP) or
/// the Sonos cloud Control API (the fallback away from home). `SonosStore`
/// picks the controller from the group's source.
protocol SonosGroupController: Sendable {
    func setPlaying(_ isPlaying: Bool, group: SonosGroupModel) async throws
    func nextTrack(group: SonosGroupModel) async throws
    func previousTrack(group: SonosGroupModel) async throws
    func seek(to seconds: TimeInterval, group: SonosGroupModel) async throws
    func setGroupVolume(_ volume: Int, group: SonosGroupModel) async throws
    func setGroupMuted(_ isMuted: Bool, group: SonosGroupModel) async throws
    func setPlayerVolume(_ volume: Int, player: SonosPlayerModel) async throws
    func addPlayer(_ player: SonosPlayerModel, to group: SonosGroupModel) async throws
    func removePlayer(_ player: SonosPlayerModel, from group: SonosGroupModel) async throws
    func favorites(for group: SonosGroupModel) async throws -> [SonosFavorite]
    func playFavorite(_ favorite: SonosFavorite, group: SonosGroupModel) async throws
}

struct LocalSonosGroupController: SonosGroupController {
    let client: SonosLocalClient

    func setPlaying(_ isPlaying: Bool, group: SonosGroupModel) async throws {
        let url = try coordinatorURL(group)
        if isPlaying {
            try await client.play(at: url)
        } else {
            try await client.pause(at: url)
        }
    }

    func nextTrack(group: SonosGroupModel) async throws {
        try await client.next(at: coordinatorURL(group))
    }

    func previousTrack(group: SonosGroupModel) async throws {
        try await client.previous(at: coordinatorURL(group))
    }

    func seek(to seconds: TimeInterval, group: SonosGroupModel) async throws {
        try await client.seek(to: seconds, at: coordinatorURL(group))
    }

    func setGroupVolume(_ volume: Int, group: SonosGroupModel) async throws {
        try await client.setGroupVolume(volume, at: coordinatorURL(group))
    }

    func setGroupMuted(_ isMuted: Bool, group: SonosGroupModel) async throws {
        try await client.setGroupMute(isMuted, at: coordinatorURL(group))
    }

    func setPlayerVolume(_ volume: Int, player: SonosPlayerModel) async throws {
        guard let url = player.baseURL else { throw SonosNetworkError.invalidURL }
        try await client.setPlayerVolume(volume, at: url)
    }

    func addPlayer(_ player: SonosPlayerModel, to group: SonosGroupModel) async throws {
        guard let url = player.baseURL else { throw SonosNetworkError.invalidURL }
        try await client.join(playerAt: url, coordinatorID: group.coordinatorID)
    }

    func removePlayer(_ player: SonosPlayerModel, from group: SonosGroupModel) async throws {
        guard let url = player.baseURL else { throw SonosNetworkError.invalidURL }
        try await client.leaveGroup(playerAt: url)
    }

    /// Only favorites with a playable URI: "shortcut" favorites (e.g. Sonos
    /// Radio categories) are browse entry points the LAN API can't start.
    func favorites(for group: SonosGroupModel) async throws -> [SonosFavorite] {
        try await client.favorites(at: coordinatorURL(group)).filter { $0.uri != nil }
    }

    func playFavorite(_ favorite: SonosFavorite, group: SonosGroupModel) async throws {
        try await client.playFavorite(favorite, coordinatorID: group.coordinatorID, at: coordinatorURL(group))
    }

    private func coordinatorURL(_ group: SonosGroupModel) throws -> URL {
        guard let url = group.coordinatorBaseURL else { throw SonosNetworkError.invalidURL }
        return url
    }
}

struct CloudSonosGroupController: SonosGroupController {
    let client: SonosCloudClient
    let accessToken: @Sendable () async throws -> String

    func setPlaying(_ isPlaying: Bool, group: SonosGroupModel) async throws {
        let token = try await accessToken()
        if isPlaying {
            try await client.play(groupID: group.id, accessToken: token)
        } else {
            try await client.pause(groupID: group.id, accessToken: token)
        }
    }

    func nextTrack(group: SonosGroupModel) async throws {
        try await client.next(groupID: group.id, accessToken: try await accessToken())
    }

    func previousTrack(group: SonosGroupModel) async throws {
        try await client.previous(groupID: group.id, accessToken: try await accessToken())
    }

    func seek(to seconds: TimeInterval, group: SonosGroupModel) async throws {
        try await client.seek(groupID: group.id, positionMillis: Int(seconds * 1000), accessToken: try await accessToken())
    }

    func setGroupVolume(_ volume: Int, group: SonosGroupModel) async throws {
        try await client.setGroupVolume(groupID: group.id, volume: volume, accessToken: try await accessToken())
    }

    func setGroupMuted(_ isMuted: Bool, group: SonosGroupModel) async throws {
        try await client.setGroupMuted(groupID: group.id, muted: isMuted, accessToken: try await accessToken())
    }

    func setPlayerVolume(_ volume: Int, player: SonosPlayerModel) async throws {
        try await client.setPlayerVolume(playerID: player.id, volume: volume, accessToken: try await accessToken())
    }

    func addPlayer(_ player: SonosPlayerModel, to group: SonosGroupModel) async throws {
        let playerIDs = Array(Set(group.players.map(\.id) + [player.id])).sorted()
        try await client.setGroupMembers(groupID: group.id, playerIDs: playerIDs, accessToken: try await accessToken())
    }

    func removePlayer(_ player: SonosPlayerModel, from group: SonosGroupModel) async throws {
        let playerIDs = group.players.map(\.id).filter { $0 != player.id }
        guard !playerIDs.isEmpty else { return }
        try await client.setGroupMembers(groupID: group.id, playerIDs: playerIDs, accessToken: try await accessToken())
    }

    func favorites(for group: SonosGroupModel) async throws -> [SonosFavorite] {
        guard let householdID = group.householdID else { return [] }
        return try await client.getFavorites(householdID: householdID, accessToken: try await accessToken()).map {
            SonosFavorite(
                id: $0.id,
                title: $0.name ?? $0.id,
                subtitle: $0.description?.nilIfBlank,
                albumArtURL: $0.imageUrl.flatMap(URL.init(string:))
            )
        }
    }

    func playFavorite(_ favorite: SonosFavorite, group: SonosGroupModel) async throws {
        try await client.loadFavorite(groupID: group.id, favoriteID: favorite.id, accessToken: try await accessToken())
    }
}
