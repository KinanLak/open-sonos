import AppKit
import Foundation
import Network
import Observation
import OSLog

private let log = Logger(subsystem: "dev.kinan.opensonos", category: "store")

/// App state for the Sonos system: groups, the selection, refresh policy,
/// real-time events and commands.
///
/// The LAN is the source of truth. Sonos Cloud is only used, automatically,
/// when no speaker answers locally (away from home) and an account is connected.
@MainActor
@Observable
final class SonosStore {
    private(set) var localGroups: [SonosGroupModel] = []
    private(set) var cloudGroups: [SonosGroupModel] = []
    private(set) var cloudHouseholds: [SonosHouseholdModel] = []

    private(set) var selectedLocalGroupID: String?
    private(set) var selectedCloudGroupID: String?
    private(set) var selectedCloudHouseholdID: String?

    private(set) var isRefreshing = false
    private(set) var pendingCommands = 0
    var errorMessage: String?
    private(set) var lastUpdatedAt: Date?

    private(set) var favorites: [SonosFavorite] = []
    private(set) var isLoadingFavorites = false
    /// When the selected group's sleep timer ends; nil when none is set.
    private(set) var sleepTimerEndsAt: Date?

    let cloud: SonosCloudAuth
    let spotify: SpotifyConnectStore
    let waveform: WaveformStore

    @ObservationIgnored private let directory: SonosSpeakerDirectory
    @ObservationIgnored private let localSystem: SonosLocalSystem
    @ObservationIgnored private let localClient: SonosLocalClient
    @ObservationIgnored private let eventHub = SonosLocalEventHub()
    @ObservationIgnored private let cloudClient: SonosCloudClient
    @ObservationIgnored private let localController: LocalSonosGroupController
    @ObservationIgnored private let cloudController: CloudSonosGroupController
    @ObservationIgnored private let cloudRelayClient = SonosCloudRelayClient()
    @ObservationIgnored private let userDefaults: UserDefaults
    @ObservationIgnored private let sender = LatestValueSender()
    @ObservationIgnored private var commandChains: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var refreshLoop: Task<Void, Never>?
    @ObservationIgnored private var topologyReload: Task<Void, Never>?
    @ObservationIgnored private var pathMonitor: NWPathMonitor?
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?
    @ObservationIgnored private var hasStarted = false
    @ObservationIgnored private var refreshRequestedWhileBusy = false
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    @ObservationIgnored private var favoritesLoadedAt: Date?
    @ObservationIgnored private var favoritesSource: SonosConnectionSource?
    // Last local edit per volume control. Speaker echoes of older values that
    // arrive while the user is still dragging are ignored for a moment.
    @ObservationIgnored private var recentVolumeEdits: [String: Date] = [:]
    // Bumped on every optimistic UI mutation. A refresh that was already in
    // flight when the user acted must not overwrite the optimistic state with a
    // pre-action snapshot — it checks this epoch before applying.
    @ObservationIgnored private var actionEpoch = 0
    // After a play/pause toggle the speaker may report transient states while
    // buffering. The intended state is held against those until confirmed or expired.
    @ObservationIgnored private var pendingPlaybackIntent: PlaybackIntent?

    init(
        cloudClient: SonosCloudClient = SonosCloudClient(),
        spotifyDesktopClient: SpotifyDesktopClient = SpotifyDesktopClient(),
        userDefaults: UserDefaults = .standard,
        keychain: SonosKeychainStore = SonosKeychainStore()
    ) {
        let cloud = SonosCloudAuth(client: cloudClient, userDefaults: userDefaults, keychain: keychain)
        let localClient = SonosLocalClient()
        let directory = SonosSpeakerDirectory(userDefaults: userDefaults)

        self.cloud = cloud
        self.spotify = SpotifyConnectStore(client: spotifyDesktopClient, userDefaults: userDefaults)
        self.waveform = WaveformStore(userDefaults: userDefaults)
        self.directory = directory
        self.localClient = localClient
        self.localSystem = SonosLocalSystem(client: localClient, directory: directory)
        self.cloudClient = cloudClient
        self.localController = LocalSonosGroupController(client: localClient)
        self.cloudController = CloudSonosGroupController(client: cloudClient) {
            try await cloud.validAccessToken()
        }
        self.userDefaults = userDefaults

        selectedLocalGroupID = userDefaults.string(forKey: Keys.selectedLocalGroupID)
        selectedCloudGroupID = userDefaults.string(forKey: Keys.selectedCloudGroupID)
        selectedCloudHouseholdID = userDefaults.string(forKey: Keys.selectedCloudHouseholdID)

        cloud.onError = { [weak self] in self?.errorMessage = $0 }
        spotify.onError = { [weak self] in self?.errorMessage = $0 }
    }

    // MARK: - Derived state

    /// Local whenever a speaker answers on this network; cloud only as a fallback.
    var activeSource: SonosConnectionSource {
        if localGroups.isEmpty, cloud.isConnected, !cloudGroups.isEmpty {
            return .cloud
        }
        return .local
    }

    var activeGroups: [SonosGroupModel] {
        activeSource == .cloud ? cloudGroups : localGroups
    }

    var selectedGroup: SonosGroupModel? {
        switch activeSource {
        case .local:
            return localGroups.first(where: { $0.id == selectedLocalGroupID }) ?? localGroups.first
        case .cloud:
            return cloudGroups.first(where: { $0.id == selectedCloudGroupID }) ?? cloudGroups.first
        }
    }

    var isPerformingAction: Bool {
        pendingCommands > 0
    }

    /// Every room of the household, for the room list: in the selected group or not.
    var rooms: [SonosRoom] {
        guard let selectedGroup else { return [] }

        return activeGroups.flatMap { group in
            group.players.map { player in
                SonosRoom(
                    player: player,
                    groupID: group.id,
                    groupName: group.name,
                    isInSelectedGroup: group.id == selectedGroup.id,
                    isSelectedCoordinator: group.id == selectedGroup.id && player.isCoordinator,
                    isPlayingElsewhere: group.id != selectedGroup.id && group.isPlaying
                )
            }
        }
        .sorted {
            if $0.isInSelectedGroup != $1.isInSelectedGroup { return $0.isInSelectedGroup }
            if $0.isSelectedCoordinator != $1.isSelectedCoordinator { return $0.isSelectedCoordinator }
            return $0.player.name.localizedCaseInsensitiveCompare($1.player.name) == .orderedAscending
        }
    }

    #if DEBUG
    /// Fixed state for rendering the UI in tests, without a network.
    func loadPreviewState(groups: [SonosGroupModel], favorites: [SonosFavorite] = [], sleepTimerEndsAt: Date? = nil) {
        localGroups = groups
        selectedLocalGroupID = groups.first?.id
        self.favorites = favorites
        self.sleepTimerEndsAt = sleepTimerEndsAt
        lastUpdatedAt = Date()
    }
    #endif

    // MARK: - Lifecycle

    func startIfNeeded() async {
        guard !hasStarted else { return }
        hasStarted = true

        await eventHub.setEventHandler { [weak self] event in
            await self?.applyLocalEvent(event)
        }
        await cloudRelayClient.setEventHandler { [weak self] event in
            await self?.applyCloudEvent(event)
        }
        await directory.startBrowsing()

        observeWakeAndNetwork()
        await refresh()
        startRefreshLoop()
    }

    func handleIncomingURL(_ url: URL) async {
        guard url.scheme?.lowercased() == "opensonos" else { return }
        guard await cloud.handleCallback(url) else { return }
        await refresh()
    }

    /// The menu opened: real-time events keep state current, so only refresh
    /// when the last snapshot is getting old, and load what the menu shows.
    func menuDidOpen() {
        Task {
            if lastUpdatedAt.map({ Date().timeIntervalSince($0) > 15 }) ?? true {
                await refresh()
            }
            await loadFavoritesIfNeeded()
            await refreshSleepTimer()
        }
    }

    func refreshButtonTapped() {
        Task {
            await refresh()
            await loadFavoritesIfNeeded(force: true)
        }
    }

    // MARK: - Cloud account

    func beginCloudAuthentication() {
        errorMessage = nil
        cloud.beginAuthentication()
    }

    func disconnectCloud() {
        cloud.disconnect()
        cloudGroups = []
        cloudHouseholds = []
        selectedCloudGroupID = nil
        selectedCloudHouseholdID = nil
        Task { await cloudRelayClient.disconnect() }
    }

    // MARK: - Selection

    func selectGroup(_ group: SonosGroupModel) {
        switch group.source {
        case .local:
            selectedLocalGroupID = group.id
            userDefaults.set(group.id, forKey: Keys.selectedLocalGroupID)
        case .cloud:
            selectedCloudGroupID = group.id
            userDefaults.set(group.id, forKey: Keys.selectedCloudGroupID)
        }
        sleepTimerEndsAt = nil
        updateWaveform()
        Task { await refreshSleepTimer() }
    }

    func selectHousehold(_ household: SonosHouseholdModel) {
        selectedCloudHouseholdID = household.id
        userDefaults.set(household.id, forKey: Keys.selectedCloudHouseholdID)
        Task { await refresh() }
    }

    // MARK: - Playback commands

    func togglePlayback() {
        guard let group = selectedGroup else { return }
        setPlaying(!group.isPlaying, group: group)
    }

    func setPlaying(_ isPlaying: Bool, group: SonosGroupModel? = nil) {
        guard let group = group ?? selectedGroup else { return }
        let target: SonosPlaybackState = isPlaying ? .playing : .paused
        pendingPlaybackIntent = PlaybackIntent(groupID: group.id, coordinatorID: group.coordinatorID, state: target, expiresAt: Date().addingTimeInterval(8))
        updateGroup(group) { current in
            if let position = current.position {
                current.position = SonosPlaybackPosition(elapsed: position.elapsed(at: Date(), isPlaying: current.isPlaying), duration: position.duration, capturedAt: Date())
            }
            current.playbackState = target
        }

        let controller = controller(for: group.source)
        enqueue(group) { try await controller.setPlaying(isPlaying, group: group) }
    }

    func nextTrack() {
        guard let group = selectedGroup else { return }
        let controller = controller(for: group.source)
        enqueue(group) { try await controller.nextTrack(group: group) }
    }

    func previousTrack() {
        guard let group = selectedGroup else { return }
        let controller = controller(for: group.source)
        enqueue(group) { try await controller.previousTrack(group: group) }
    }

    func seek(to seconds: TimeInterval) {
        guard let group = selectedGroup, let position = group.position, position.isSeekable else { return }
        updateGroup(group) { $0.position = SonosPlaybackPosition(elapsed: seconds, duration: position.duration, capturedAt: Date()) }

        let controller = controller(for: group.source)
        sender.send(key: "seek:\(group.id)", onError: report) {
            try await controller.seek(to: seconds, group: group)
        }
    }

    func toggleMute() {
        guard let group = selectedGroup else { return }
        let muted = !group.isMuted
        updateGroup(group) { $0.isMuted = muted }
        let controller = controller(for: group.source)
        enqueue(group) { try await controller.setGroupMuted(muted, group: group) }
    }

    func setGroupVolume(_ value: Double) {
        guard let group = selectedGroup, !group.volumeIsFixed else { return }
        let volume = Int(value.rounded())
        recentVolumeEdits["group:\(group.id)"] = Date()
        updateGroup(group) { $0.volume = volume }

        let controller = controller(for: group.source)
        sender.send(key: "group:\(group.id)", onError: report) {
            try await controller.setGroupVolume(volume, group: group)
        }
    }

    func stepGroupVolume(_ delta: Int) {
        guard let group = selectedGroup else { return }
        setGroupVolume(Double(max(0, min(group.volume + delta, 100))))
    }

    func setPlayerVolume(_ value: Double, playerID: String) {
        guard let group = activeGroups.first(where: { $0.players.contains { $0.id == playerID } }),
              let player = group.players.first(where: { $0.id == playerID }),
              !player.volumeIsFixed else { return }

        let volume = Int(value.rounded())
        recentVolumeEdits["player:\(playerID)"] = Date()
        updateGroup(group) { current in
            guard let index = current.players.firstIndex(where: { $0.id == playerID }) else { return }
            current.players[index].volume = volume
            current.volume = current.averagePlayerVolume
        }

        let controller = controller(for: group.source)
        sender.send(key: "player:\(playerID)", onError: report) {
            try await controller.setPlayerVolume(volume, player: player)
        }
    }

    /// Adds a room to the selected group, or takes it out.
    func toggleRoom(_ room: SonosRoom) {
        guard let selectedGroup, !room.isSelectedCoordinator else { return }
        let controller = controller(for: selectedGroup.source)
        let player = room.player

        if room.isInSelectedGroup {
            modifyActiveGroups { groups in
                if let index = groups.firstIndex(where: { $0.id == selectedGroup.id }) {
                    groups[index].players.removeAll { $0.id == player.id }
                    groups[index].volume = groups[index].averagePlayerVolume
                    groups[index].name = Self.renamed(groups[index])
                }
                groups.append(SonosGroupModel(
                    id: "pending:\(player.id)",
                    source: selectedGroup.source,
                    householdID: selectedGroup.householdID,
                    name: player.name,
                    coordinatorID: player.id,
                    coordinatorBaseURL: player.baseURL,
                    players: [SonosPlayerModel(id: player.id, name: player.name, baseURL: player.baseURL, isCoordinator: true, webSocketURL: player.webSocketURL, capabilities: player.capabilities, volume: player.volume, isMuted: player.isMuted, volumeIsFixed: player.volumeIsFixed)],
                    playbackState: .stopped,
                    track: nil,
                    volume: player.volume,
                    isMuted: player.isMuted,
                    volumeIsFixed: player.volumeIsFixed
                ))
            }
            enqueue(selectedGroup) { try await controller.removePlayer(player, from: selectedGroup) }
        } else {
            modifyActiveGroups { groups in
                if let index = groups.firstIndex(where: { $0.id == room.groupID }) {
                    groups[index].players.removeAll { $0.id == player.id }
                    if groups[index].players.isEmpty {
                        groups.remove(at: index)
                    } else {
                        groups[index].name = Self.renamed(groups[index])
                    }
                }
                if let index = groups.firstIndex(where: { $0.id == selectedGroup.id }) {
                    var joined = player
                    joined.isCoordinator = false
                    groups[index].players.append(joined)
                    groups[index].volume = groups[index].averagePlayerVolume
                    groups[index].name = Self.renamed(groups[index])
                }
            }
            enqueue(selectedGroup) { try await controller.addPlayer(player, to: selectedGroup) }
        }
    }

    func playFavorite(_ favorite: SonosFavorite) {
        guard let group = selectedGroup else { return }
        let controller = controller(for: group.source)
        updateGroup(group) { current in
            current.playbackState = .transitioning
            current.track = SonosTrackModel(title: favorite.title, artist: nil, album: nil, albumArtURL: favorite.albumArtURL)
        }
        enqueue(group) { try await controller.playFavorite(favorite, group: group) }
    }

    /// Sets the selected group's sleep timer (LAN only); nil turns it off.
    func setSleepTimer(minutes: Int?) {
        guard let group = selectedGroup, group.source == .local, let url = group.coordinatorBaseURL else { return }
        let duration = minutes.map { TimeInterval($0 * 60) }
        sleepTimerEndsAt = duration.map { Date().addingTimeInterval($0) }
        enqueue(group) { [localClient] in try await localClient.setSleepTimer(duration, at: url) }
    }

    var supportsSleepTimer: Bool {
        selectedGroup?.source == .local
    }

    // MARK: - Refresh

    private func startRefreshLoop() {
        refreshLoop?.cancel()
        refreshLoop = Task { [weak self] in
            while !Task.isCancelled {
                // Safety net only: events drive updates. Away from home this is
                // also what notices the speakers again.
                try? await Task.sleep(for: .seconds(60))
                await self?.refresh()
            }
        }
    }

    /// A refresh asked for while one runs (e.g. after a regroup) runs right
    /// after it instead of being dropped.
    func refresh() async {
        guard !isRefreshing else {
            refreshRequestedWhileBusy = true
            return
        }
        // At most one rerun: a slider being dragged keeps invalidating snapshots.
        for _ in 0 ..< 2 {
            refreshRequestedWhileBusy = false
            await refreshOnce()
            guard refreshRequestedWhileBusy else { return }
        }
    }

    private func refreshOnce() async {
        isRefreshing = true
        defer {
            isRefreshing = false
            lastUpdatedAt = Date()
        }

        let epoch = actionEpoch
        let started = Date()
        do {
            let groups = try await localSystem.loadGroups()
            log.debug("Local: \(groups.count) groups, \(groups.reduce(0) { $0 + $1.players.count }) rooms in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
            guard epoch == actionEpoch else {
                refreshRequestedWhileBusy = true // stale: try again with the user's change applied
                return
            }
            let previousCoordinator = localGroups.first(where: { $0.id == selectedLocalGroupID })?.coordinatorID
            localGroups = groups
            errorMessage = nil
            reconcileSelection(of: localGroups, selectedID: &selectedLocalGroupID, previousCoordinatorID: previousCoordinator, key: Keys.selectedLocalGroupID)
            applyPendingPlaybackIntent()
            resolveMissingArtwork()
            await syncLocalSubscriptions()
            await cloudRelayClient.disconnect()
        } catch {
            log.debug("Local unavailable after \(Int(Date().timeIntervalSince(started) * 1000)) ms: \(error.localizedDescription)")
            localGroups = []
            if cloud.isConnected {
                let cloudError = await refreshCloudState(epoch: epoch)
                errorMessage = cloudGroups.isEmpty ? (cloudError ?? error).localizedDescription : nil
                await syncCloudRelay()
            } else {
                errorMessage = error.localizedDescription
            }
        }

        updateWaveform()
        if spotify.isEnabled {
            await spotify.refresh()
        }
    }

    private func refreshCloudState(epoch: Int) async -> Error? {
        do {
            let accessToken = try await cloud.validAccessToken()
            let client = cloudClient
            let rawHouseholds = try await client.getHouseholds(accessToken: accessToken)
            let envelopes = try await withThrowingTaskGroup(of: (String, SonosCloudGroupsEnvelope).self) { taskGroup in
                for household in rawHouseholds {
                    taskGroup.addTask { (household.id, try await client.getGroups(householdID: household.id, accessToken: accessToken)) }
                }
                var result: [String: SonosCloudGroupsEnvelope] = [:]
                for try await (id, envelope) in taskGroup {
                    result[id] = envelope
                }
                return result
            }

            guard epoch == actionEpoch else { return nil }
            cloudHouseholds = rawHouseholds.compactMap { household in
                guard let envelope = envelopes[household.id] else { return nil }
                let samplePlayers = Array(envelope.players.compactMap { $0.name?.nilIfBlank }.prefix(3))
                return SonosHouseholdModel(
                    id: household.id,
                    source: .cloud,
                    name: household.name?.nilIfBlank ?? samplePlayers.first ?? "Household \(household.id.prefix(6))",
                    samplePlayers: samplePlayers
                )
            }

            if selectedCloudHouseholdID.map({ id in !cloudHouseholds.contains { $0.id == id } }) ?? true,
               let first = cloudHouseholds.first {
                selectedCloudHouseholdID = first.id
                userDefaults.set(first.id, forKey: Keys.selectedCloudHouseholdID)
            }

            if let householdID = selectedCloudHouseholdID, let envelope = envelopes[householdID] {
                let groups = await Self.buildCloudGroups(client: client, householdID: householdID, envelope: envelope, accessToken: accessToken)
                guard epoch == actionEpoch else { return nil }
                cloudGroups = groups
            } else {
                cloudGroups = []
            }

            reconcileSelection(of: cloudGroups, selectedID: &selectedCloudGroupID, previousCoordinatorID: nil, key: Keys.selectedCloudGroupID)
            cloud.recordRefresh(succeeded: true)
            return nil
        } catch {
            cloudGroups = []
            cloud.recordRefresh(succeeded: false)
            return error
        }
    }

    /// Every group's playback, metadata and volumes, fetched in parallel.
    nonisolated private static func buildCloudGroups(client: SonosCloudClient, householdID: String, envelope: SonosCloudGroupsEnvelope, accessToken: String) async -> [SonosGroupModel] {
        let playersByID = Dictionary(envelope.players.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        let groups = await withTaskGroup(of: SonosGroupModel.self) { taskGroup in
            for cloudGroup in envelope.groups {
                let cloudPlayers = (cloudGroup.playerIds ?? []).compactMap { playersByID[$0] }
                taskGroup.addTask {
                    let capturedAt = Date()
                    async let playback = try? client.getPlayback(groupID: cloudGroup.id, accessToken: accessToken)
                    async let metadata = try? client.getMetadata(groupID: cloudGroup.id, accessToken: accessToken)
                    async let volume = try? client.getGroupVolume(groupID: cloudGroup.id, accessToken: accessToken)

                    let players = await withTaskGroup(of: (Int, SonosPlayerModel).self) { playerGroup in
                        for (index, cloudPlayer) in cloudPlayers.enumerated() {
                            playerGroup.addTask {
                                let playerVolume = try? await client.getPlayerVolume(playerID: cloudPlayer.id, accessToken: accessToken)
                                return (index, SonosPlayerModel(
                                    id: cloudPlayer.id,
                                    name: cloudPlayer.name?.nilIfBlank ?? cloudPlayer.id,
                                    baseURL: nil,
                                    isCoordinator: cloudPlayer.id == cloudGroup.coordinatorId,
                                    webSocketURL: URL(string: cloudPlayer.webSocketUrl ?? ""),
                                    capabilities: cloudPlayer.capabilities ?? [],
                                    volume: playerVolume?.volume ?? 0,
                                    isMuted: playerVolume?.muted ?? false,
                                    volumeIsFixed: playerVolume?.fixed ?? false
                                ))
                            }
                        }
                        var indexed: [(Int, SonosPlayerModel)] = []
                        for await item in playerGroup {
                            indexed.append(item)
                        }
                        return indexed.sorted { $0.0 < $1.0 }.map(\.1)
                    }

                    let playbackStatus = await playback
                    let metadataStatus = await metadata
                    let volumeStatus = await volume
                    let coordinatorName = players.first(where: \.isCoordinator)?.name ?? players.first?.name ?? "Sonos"
                    let position = playbackStatus?.positionMillis.map {
                        SonosPlaybackPosition(
                            elapsed: $0 / 1000,
                            duration: (metadataStatus?.currentItem?.track?.durationMillis ?? 0) / 1000,
                            capturedAt: capturedAt
                        )
                    }

                    return SonosGroupModel(
                        id: cloudGroup.id,
                        source: .cloud,
                        householdID: householdID,
                        name: SonosGroupModel.displayName(coordinatorName: coordinatorName, otherNames: players.filter { !$0.isCoordinator }.map(\.name)),
                        coordinatorID: cloudGroup.coordinatorId ?? players.first?.id ?? cloudGroup.id,
                        coordinatorBaseURL: nil,
                        players: players,
                        playbackState: SonosPlaybackState(transportState: playbackStatus?.playbackState ?? cloudGroup.playbackState ?? ""),
                        track: metadataStatus?.trackModel,
                        volume: volumeStatus?.volume ?? (players.isEmpty ? 0 : players.map(\.volume).reduce(0, +) / players.count),
                        isMuted: volumeStatus?.muted ?? false,
                        volumeIsFixed: volumeStatus?.fixed ?? false,
                        position: position
                    )
                }
            }

            var built: [SonosGroupModel] = []
            for await group in taskGroup {
                built.append(group)
            }
            return built
        }

        return groups.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func reconcileSelection(of groups: [SonosGroupModel], selectedID: inout String?, previousCoordinatorID: String?, key: String) {
        if let current = selectedID, groups.contains(where: { $0.id == current }) {
            return
        }

        // A regroup gives the group a new ID: follow its coordinator.
        if let previousCoordinatorID,
           let regrouped = groups.first(where: { $0.coordinatorID == previousCoordinatorID }) {
            selectedID = regrouped.id
        } else if let group = groups.first(where: \.isPlaying) ?? groups.first {
            selectedID = group.id
        } else {
            return
        }
        userDefaults.set(selectedID, forKey: key)
    }

    private func loadFavoritesIfNeeded(force: Bool = false) async {
        guard let group = selectedGroup else { return }
        let isFresh = favoritesLoadedAt.map { Date().timeIntervalSince($0) < 600 } ?? false
        guard force || !isFresh || favoritesSource != group.source else { return }

        isLoadingFavorites = true
        defer { isLoadingFavorites = false }
        if let loaded = try? await controller(for: group.source).favorites(for: group) {
            favorites = loaded
            log.debug("Favorites: \(loaded.count)")
            favoritesLoadedAt = Date()
            favoritesSource = group.source
        }
    }

    private func refreshSleepTimer() async {
        guard let group = selectedGroup, group.source == .local, let url = group.coordinatorBaseURL else {
            sleepTimerEndsAt = nil
            return
        }
        let remaining = try? await localClient.sleepTimerRemaining(at: url)
        guard selectedGroup?.id == group.id else { return }
        sleepTimerEndsAt = remaining.flatMap { $0 }.map { Date().addingTimeInterval($0) }
    }

    private func updateWaveform() {
        waveform.update(track: selectedGroup?.track, isPlaying: selectedGroup?.isPlaying == true)
    }

    /// Fills in album art from iTunes for tracks whose Sonos metadata has none,
    /// without holding up the refresh that found them.
    private func resolveMissingArtwork() {
        for group in localGroups {
            resolveArtworkIfNeeded(forCoordinatorID: group.coordinatorID)
        }
    }

    private func resolveArtworkIfNeeded(forCoordinatorID coordinatorID: String) {
        guard let track = localGroups.first(where: { $0.coordinatorID == coordinatorID })?.track,
              track.albumArtURL == nil else { return }

        Task {
            let url = await ArtworkFallbackClient.shared.artworkURL(artist: track.artist, album: track.album, title: track.title)
            guard let url,
                  let index = localGroups.firstIndex(where: { $0.coordinatorID == coordinatorID }),
                  localGroups[index].track?.title == track.title,
                  localGroups[index].track?.albumArtURL == nil else { return }
            localGroups[index].track?.albumArtURL = url
        }
    }

    // MARK: - Wake and network changes

    private func observeWakeAndNetwork() {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.reconnect() }
        }

        let monitor = NWPathMonitor()
        let tracker = InterfaceTracker()
        monitor.pathUpdateHandler = { [weak self] path in
            // The first callback describes the current network, not a change.
            guard tracker.changed(to: path.availableInterfaces.map(\.name)), path.status == .satisfied else { return }
            Task { @MainActor in await self?.reconnect() }
        }
        monitor.start(queue: DispatchQueue(label: "dev.kinan.opensonos.path"))
        pathMonitor = monitor
    }

    /// After sleep or a network switch: rediscover, resubscribe, refresh.
    /// Wake and network notifications often arrive together: run once.
    private func reconnect() async {
        if let reconnectTask {
            await reconnectTask.value
            return
        }
        let task = Task {
            await directory.restartBrowsing()
            await eventHub.resubscribeAll()
            await refresh()
        }
        reconnectTask = task
        await task.value
        reconnectTask = nil
    }

    // MARK: - Real-time events

    private func syncLocalSubscriptions() async {
        var targets = Set<SonosEventTarget>()
        for group in localGroups {
            guard let coordinatorURL = group.coordinatorBaseURL else { continue }
            targets.insert(SonosEventTarget(service: .avTransport, deviceID: group.coordinatorID, baseURL: coordinatorURL))
            targets.insert(SonosEventTarget(service: .groupRendering, deviceID: group.coordinatorID, baseURL: coordinatorURL))
            for player in group.players {
                guard let url = player.baseURL else { continue }
                targets.insert(SonosEventTarget(service: .rendering, deviceID: player.id, baseURL: url))
            }
        }
        // One topology subscription is enough for the whole household.
        if let first = localGroups.first, let url = first.coordinatorBaseURL {
            targets.insert(SonosEventTarget(service: .topology, deviceID: first.coordinatorID, baseURL: url))
        }
        await eventHub.sync(targets)
        let subscribed = await eventHub.subscriptionCount
        log.debug("Event sources: \(subscribed)/\(targets.count)")
    }

    private func applyLocalEvent(_ event: SonosLocalEvent) {
        lastUpdatedAt = Date()
        log.debug("Event: \(String(describing: event).prefix(120))")

        switch event {
        case let .transport(coordinatorID, state, trackChange):
            guard let index = localGroups.firstIndex(where: { $0.coordinatorID == coordinatorID }) else { return }
            if let state, shouldApplyPlaybackState(state, groupID: localGroups[index].id, coordinatorID: coordinatorID) {
                localGroups[index].playbackState = state
            }
            if case let .updated(track) = trackChange {
                localGroups[index].track = track
                resolveArtworkIfNeeded(forCoordinatorID: coordinatorID)
            }
            refreshPosition(coordinatorID: coordinatorID)
            updateWaveform()

        case let .groupVolume(coordinatorID, volume, muted):
            guard let index = localGroups.firstIndex(where: { $0.coordinatorID == coordinatorID }) else { return }
            if let volume, !isEditing("group:\(localGroups[index].id)") {
                localGroups[index].volume = volume
            }
            if let muted {
                localGroups[index].isMuted = muted
            }

        case let .playerVolume(playerID, volume, muted):
            guard !isEditing("player:\(playerID)") else { return }
            for groupIndex in localGroups.indices {
                guard let playerIndex = localGroups[groupIndex].players.firstIndex(where: { $0.id == playerID }) else { continue }
                if let volume { localGroups[groupIndex].players[playerIndex].volume = volume }
                if let muted { localGroups[groupIndex].players[playerIndex].isMuted = muted }
            }

        case .topologyChanged:
            // Topology events burst while regrouping: one reload once they settle.
            topologyReload?.cancel()
            topologyReload = Task {
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                await refresh()
            }
        }
    }

    /// Transport events carry no position; one read realigns the progress bar.
    private func refreshPosition(coordinatorID: String) {
        guard let url = localGroups.first(where: { $0.coordinatorID == coordinatorID })?.coordinatorBaseURL else { return }
        Task { [localClient] in
            guard let position = try? await localClient.nowPlaying(at: url).position,
                  let index = localGroups.firstIndex(where: { $0.coordinatorID == coordinatorID }) else { return }
            localGroups[index].position = position
        }
    }

    private func isEditing(_ key: String) -> Bool {
        recentVolumeEdits[key].map { Date().timeIntervalSince($0) < 1.5 } ?? false
    }

    private func syncCloudRelay() async {
        guard activeSource == .cloud,
              let configuration = cloud.configuration,
              let householdID = selectedCloudHouseholdID,
              let accessToken = try? await cloud.validAccessToken() else {
            await cloudRelayClient.disconnect()
            return
        }
        await cloudRelayClient.connect(
            brokerBaseURL: configuration.brokerBaseURL,
            householdID: householdID,
            groupIDs: cloudGroups.map(\.id),
            accessToken: accessToken
        )
    }

    private func applyCloudEvent(_ event: SonosCloudEvent) {
        lastUpdatedAt = Date()

        switch event {
        case let .playback(groupID, state):
            guard let index = cloudGroups.firstIndex(where: { $0.id == groupID }) else { return }
            if shouldApplyPlaybackState(state, groupID: groupID, coordinatorID: nil) {
                cloudGroups[index].playbackState = state
            }
            updateWaveform()

        case let .metadata(groupID, track):
            guard let index = cloudGroups.firstIndex(where: { $0.id == groupID }) else { return }
            cloudGroups[index].track = track
            updateWaveform()

        case let .groupVolume(groupID, volume, muted):
            guard let index = cloudGroups.firstIndex(where: { $0.id == groupID }) else { return }
            if let volume, !isEditing("group:\(groupID)") { cloudGroups[index].volume = volume }
            if let muted { cloudGroups[index].isMuted = muted }

        case .groupsChanged:
            Task { await refresh() }
        }
    }

    private func shouldApplyPlaybackState(_ state: SonosPlaybackState, groupID: String, coordinatorID: String?) -> Bool {
        guard let intent = pendingPlaybackIntent else { return true }

        if Date() >= intent.expiresAt {
            pendingPlaybackIntent = nil
            return true
        }

        let matchesTarget = intent.groupID == groupID || (coordinatorID != nil && intent.coordinatorID == coordinatorID)
        guard matchesTarget else { return true }

        if state == intent.state {
            pendingPlaybackIntent = nil // confirmed by the speaker
            return true
        }
        return false // transient state contradicting the intent
    }

    private func applyPendingPlaybackIntent() {
        guard let intent = pendingPlaybackIntent else { return }
        if Date() >= intent.expiresAt {
            pendingPlaybackIntent = nil
            return
        }
        if let index = localGroups.firstIndex(where: { $0.id == intent.groupID || $0.coordinatorID == intent.coordinatorID }) {
            localGroups[index].playbackState = intent.state
        }
        if let index = cloudGroups.firstIndex(where: { $0.id == intent.groupID }) {
            cloudGroups[index].playbackState = intent.state
        }
    }

    // MARK: - Helpers

    private func controller(for source: SonosConnectionSource) -> any SonosGroupController {
        switch source {
        case .local: return localController
        case .cloud: return cloudController
        }
    }

    /// Runs commands for one group in order, never dropping one: a second tap
    /// while the first is in flight is queued, not ignored.
    private func enqueue(_ group: SonosGroupModel, _ work: @escaping @Sendable () async throws -> Void) {
        let key = group.coordinatorID
        let previous = commandChains[key]
        pendingCommands += 1

        commandChains[key] = Task {
            await previous?.value
            do {
                try await work()
            } catch {
                report(error)
                pendingPlaybackIntent = nil
            }
            pendingCommands -= 1
        }
    }

    private func report(_ error: Error) {
        errorMessage = error.localizedDescription
    }

    private func updateGroup(_ group: SonosGroupModel, using transform: (inout SonosGroupModel) -> Void) {
        actionEpoch &+= 1
        switch group.source {
        case .local:
            guard let index = localGroups.firstIndex(where: { $0.id == group.id }) else { return }
            transform(&localGroups[index])
        case .cloud:
            guard let index = cloudGroups.firstIndex(where: { $0.id == group.id }) else { return }
            transform(&cloudGroups[index])
        }
        updateWaveform()
    }

    private func modifyActiveGroups(_ transform: (inout [SonosGroupModel]) -> Void) {
        actionEpoch &+= 1
        switch activeSource {
        case .local: transform(&localGroups)
        case .cloud: transform(&cloudGroups)
        }
    }

    private static func renamed(_ group: SonosGroupModel) -> String {
        let coordinator = group.players.first(where: \.isCoordinator) ?? group.players.first
        return SonosGroupModel.displayName(
            coordinatorName: coordinator?.name ?? group.name,
            otherNames: group.players.filter { $0.id != coordinator?.id }.map(\.name)
        )
    }
}

/// A room as listed in the menu, relative to the selected group.
struct SonosRoom: Identifiable, Hashable {
    var id: String { player.id }
    let player: SonosPlayerModel
    let groupID: String
    let groupName: String
    let isInSelectedGroup: Bool
    /// The selected group's coordinator can't leave its own group.
    let isSelectedCoordinator: Bool
    let isPlayingElsewhere: Bool
}

/// Sends only the latest value per key: while one request is in flight, newer
/// values replace each other and the last one goes out when it returns.
/// Sliders feel immediate without flooding the speaker.
@MainActor
final class LatestValueSender {
    private var inFlight: Set<String> = []
    private var pending: [String: (operation: () async throws -> Void, onError: (Error) -> Void)] = [:]

    func send(key: String, onError: @escaping (Error) -> Void, _ operation: @escaping () async throws -> Void) {
        pending[key] = (operation, onError)
        guard !inFlight.contains(key) else { return }
        drain(key)
    }

    private func drain(_ key: String) {
        guard let next = pending.removeValue(forKey: key) else {
            inFlight.remove(key)
            return
        }
        inFlight.insert(key)
        Task {
            do {
                try await next.operation()
            } catch {
                next.onError(error)
            }
            drain(key)
        }
    }
}

/// Remembers the interfaces seen by the path monitor (its queue is serial).
private final class InterfaceTracker: @unchecked Sendable {
    private var last: [String]?

    func changed(to interfaces: [String]) -> Bool {
        defer { last = interfaces }
        return last != nil && last != interfaces
    }
}

private struct PlaybackIntent {
    let groupID: String
    let coordinatorID: String
    let state: SonosPlaybackState
    let expiresAt: Date
}

private enum Keys {
    static let selectedLocalGroupID = "selectedLocalGroupID"
    static let selectedCloudGroupID = "selectedCloudGroupID"
    static let selectedCloudHouseholdID = "selectedCloudHouseholdID"
}
