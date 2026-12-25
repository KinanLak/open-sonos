import Foundation

/// Sends commands to a Sonos group over one transport: the LAN (UPnP/SOAP) or
/// the Sonos cloud Control API. `SonosStore` picks the controller from the
/// group's source, so its playback logic never branches on local vs cloud.
protocol SonosGroupController: Sendable {
    func setPlaying(_ isPlaying: Bool, group: SonosGroupModel) async throws
    func nextTrack(group: SonosGroupModel) async throws
    func previousTrack(group: SonosGroupModel) async throws
    func setGroupVolume(_ volume: Int, group: SonosGroupModel) async throws
    func setGroupMuted(_ isMuted: Bool, group: SonosGroupModel) async throws
    func setPlayerVolume(_ volume: Int, player: SonosPlayerModel) async throws
    func addPlayer(_ player: SonosPlayerModel, to group: SonosGroupModel) async throws
    func removePlayer(_ player: SonosPlayerModel, from group: SonosGroupModel) async throws
}

struct LocalSonosGroupController: SonosGroupController {
    let client: SonosControlClient

    func setPlaying(_ isPlaying: Bool, group: SonosGroupModel) async throws {
        if isPlaying {
            try await client.play(group)
        } else {
            try await client.pause(group)
        }
    }

    func nextTrack(group: SonosGroupModel) async throws {
        try await client.nextTrack(group)
    }

    func previousTrack(group: SonosGroupModel) async throws {
        try await client.previousTrack(group)
    }

    func setGroupVolume(_ volume: Int, group: SonosGroupModel) async throws {
        try await client.setGroupVolume(volume, for: group)
    }

    func setGroupMuted(_ isMuted: Bool, group: SonosGroupModel) async throws {
        try await client.setGroupMuted(isMuted, for: group)
    }

    func setPlayerVolume(_ volume: Int, player: SonosPlayerModel) async throws {
        try await client.setPlayerVolume(volume, for: player)
    }

    func addPlayer(_ player: SonosPlayerModel, to group: SonosGroupModel) async throws {
        try await client.joinPlayer(player, to: group)
    }

    func removePlayer(_ player: SonosPlayerModel, from group: SonosGroupModel) async throws {
        try await client.ungroupPlayer(player)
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
}
