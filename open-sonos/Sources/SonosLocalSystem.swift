import Foundation

enum SonosLocalError: LocalizedError {
    case noSpeakersFound

    var errorDescription: String? {
        switch self {
        case .noSpeakersFound:
            return "No Sonos speakers answered on this network."
        }
    }
}

/// The household as seen on the LAN: one topology read from any known speaker,
/// then every group's and room's state fetched in parallel.
struct SonosLocalSystem: Sendable {
    let client: SonosLocalClient
    let directory: SonosSpeakerDirectory

    func loadGroups() async throws -> [SonosGroupModel] {
        let topology = try await loadTopology()

        await directory.record(topology.flatMap(\.members).compactMap { member in
            member.baseURL.map { (member.uuid, $0) }
        })

        let groups = await withTaskGroup(of: SonosGroupModel?.self) { taskGroup in
            for topologyGroup in topology {
                taskGroup.addTask { await buildGroup(topologyGroup) }
            }
            var built: [SonosGroupModel] = []
            for await group in taskGroup {
                if let group { built.append(group) }
            }
            return built
        }

        return groups.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Asks every known speaker at once and keeps the first answer, so a stale
    /// cached address costs nothing. Rediscovers once when none answers.
    private func loadTopology() async throws -> [SonosTopologyGroup] {
        var candidates = await directory.speakerURLs
        if candidates.isEmpty {
            candidates = await directory.discover()
        }

        if let topology = await firstTopology(from: candidates) {
            return topology
        }

        let rediscovered = await directory.discover(force: true)
        if let topology = await firstTopology(from: rediscovered.filter { !candidates.contains($0) }) {
            return topology
        }

        throw SonosLocalError.noSpeakersFound
    }

    private func firstTopology(from candidates: [URL]) async -> [SonosTopologyGroup]? {
        guard !candidates.isEmpty else { return nil }

        return await withTaskGroup(of: [SonosTopologyGroup]?.self) { group in
            for url in candidates {
                group.addTask { try? await client.topology(at: url) }
            }
            for await result in group {
                if let result {
                    group.cancelAll()
                    return result
                }
            }
            return nil
        }
    }

    private func buildGroup(_ topologyGroup: SonosTopologyGroup) async -> SonosGroupModel? {
        let members = topologyGroup.members.filter(\.isVisible)
        guard let coordinator = members.first(where: { $0.uuid == topologyGroup.coordinatorID }) ?? members.first,
              let coordinatorURL = coordinator.baseURL else { return nil }

        async let state = try? client.transportState(at: coordinatorURL)
        async let nowPlaying = try? client.nowPlaying(at: coordinatorURL)
        async let groupVolume = try? client.groupVolume(at: coordinatorURL)

        let players = await withTaskGroup(of: SonosPlayerModel.self) { group in
            for member in members {
                group.addTask {
                    let volume = try? await member.baseURL.asyncMap { try await client.playerVolume(at: $0) }
                    return SonosPlayerModel(
                        id: member.uuid,
                        name: member.name,
                        baseURL: member.baseURL,
                        isCoordinator: member.uuid == coordinator.uuid,
                        webSocketURL: nil,
                        capabilities: [],
                        volume: volume?.volume ?? 0,
                        isMuted: volume?.isMuted ?? false,
                        volumeIsFixed: false
                    )
                }
            }
            var players: [SonosPlayerModel] = []
            for await player in group {
                players.append(player)
            }
            // Coordinator first, then by name — a stable order for the room list.
            return players.sorted {
                if $0.isCoordinator != $1.isCoordinator { return $0.isCoordinator }
                return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
        }

        let otherNames = players.filter { !$0.isCoordinator }.map(\.name)
        let current = await nowPlaying
        let volume = await groupVolume

        return SonosGroupModel(
            id: topologyGroup.id,
            source: .local,
            householdID: nil,
            name: SonosGroupModel.displayName(coordinatorName: coordinator.name, otherNames: otherNames),
            coordinatorID: coordinator.uuid,
            coordinatorBaseURL: coordinatorURL,
            players: players,
            playbackState: await state ?? .unknown,
            track: current?.track,
            volume: volume?.volume ?? (players.isEmpty ? 0 : players.map(\.volume).reduce(0, +) / players.count),
            isMuted: volume?.isMuted ?? false,
            volumeIsFixed: false,
            position: current?.position
        )
    }
}

private extension Optional {
    func asyncMap<T>(_ transform: (Wrapped) async throws -> T) async rethrows -> T? {
        guard let value = self else { return nil }
        return try await transform(value)
    }
}
