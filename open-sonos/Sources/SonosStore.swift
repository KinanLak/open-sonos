import Foundation
import Observation

/// App state for the Sonos system: discovered groups, the selection, refresh
/// policy, real-time events and playback commands. Cloud sign-in, Spotify
/// Connect and the waveform settings live in their own stores below it.
@MainActor
@Observable
final class SonosStore {
    var localGroups: [SonosGroupModel] = []
    var cloudGroups: [SonosGroupModel] = []
    var cloudHouseholds: [SonosHouseholdModel] = []

    var selectedLocalGroupID: String?
    var selectedCloudGroupID: String?
    var selectedCloudHouseholdID: String?
    var preferredSource: SonosConnectionSource = .local {
        didSet {
            userDefaults.set(preferredSource.rawValue, forKey: Keys.preferredSource)
            updateStatusFromActiveSource()
        }
    }

    var isRefreshing = false
    var isPerformingAction = false
    var errorMessage: String?
    var statusMessage = "Ready to scan your Sonos system"
    var lastUpdatedAt: Date?

    let cloud: SonosCloudAuth
    let spotify: SpotifyConnectStore
    let waveform: WaveformStore

    @ObservationIgnored private let discoveryClient: SonosDiscoveryClient
    @ObservationIgnored private let cloudClient: SonosCloudClient
    @ObservationIgnored private let localController: LocalSonosGroupController
    @ObservationIgnored private let cloudController: CloudSonosGroupController
    @ObservationIgnored private let localEventClient = SonosLocalEventClient()
    @ObservationIgnored private let cloudRelayClient = SonosCloudRelayClient()
    @ObservationIgnored private let userDefaults: UserDefaults
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var topologyRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var volumeTask: Task<Void, Never>?
    @ObservationIgnored private var playerVolumeTask: Task<Void, Never>?
    @ObservationIgnored private var hasStarted = false
    // Bumped on every optimistic UI mutation. A full refresh that was already in
    // flight when the user acted must not overwrite the optimistic state with a
    // pre-action (stale) snapshot — it checks this epoch before applying.
    @ObservationIgnored private var actionEpoch = 0
    // After the user toggles play/pause, the speaker may take time to actually
    // start (buffering), reporting transient non-target states meanwhile. We hold
    // the intended state against those contradicting events until it's confirmed
    // or this lock expires.
    @ObservationIgnored private var pendingPlaybackIntent: PlaybackIntent?

    init(
        discoveryClient: SonosDiscoveryClient = SonosDiscoveryClient(),
        controlClient: SonosControlClient = SonosControlClient(),
        cloudClient: SonosCloudClient = SonosCloudClient(),
        spotifyDesktopClient: SpotifyDesktopClient = SpotifyDesktopClient(),
        userDefaults: UserDefaults = .standard,
        keychain: SonosKeychainStore = SonosKeychainStore()
    ) {
        let cloud = SonosCloudAuth(client: cloudClient, userDefaults: userDefaults, keychain: keychain)
        self.cloud = cloud
        self.spotify = SpotifyConnectStore(client: spotifyDesktopClient, userDefaults: userDefaults)
        self.waveform = WaveformStore(userDefaults: userDefaults)
        self.discoveryClient = discoveryClient
        self.cloudClient = cloudClient
        self.localController = LocalSonosGroupController(client: controlClient)
        self.cloudController = CloudSonosGroupController(client: cloudClient) {
            try await cloud.validAccessToken()
        }
        self.userDefaults = userDefaults

        self.selectedLocalGroupID = userDefaults.string(forKey: Keys.selectedLocalGroupID)
        self.selectedCloudGroupID = userDefaults.string(forKey: Keys.selectedCloudGroupID)
        self.selectedCloudHouseholdID = userDefaults.string(forKey: Keys.selectedCloudHouseholdID)
        self.preferredSource = SonosConnectionSource(rawValue: userDefaults.string(forKey: Keys.preferredSource) ?? "") ?? .local

        cloud.onError = { [weak self] in self?.errorMessage = $0 }
        spotify.onError = { [weak self] in self?.errorMessage = $0 }
    }

    deinit {
        refreshTask?.cancel()
        topologyRefreshTask?.cancel()
    }

    // MARK: - Derived state

    var activeSource: SonosConnectionSource {
        preferredSource == .cloud && cloud.isConnected ? .cloud : .local
    }

    var availableSources: [SonosConnectionSource] {
        cloud.isConnected ? [.local, .cloud] : [.local]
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

    var selectedGroupManagementOptions: [SonosGroupManagementOption] {
        guard let selectedGroup else { return [] }

        var seenPlayerIDs = Set<String>()
        let options = activeGroups.flatMap { group in
            group.players.compactMap { player -> SonosGroupManagementOption? in
                guard seenPlayerIDs.insert(player.id).inserted else { return nil }

                let isInSelectedGroup = group.id == selectedGroup.id
                let isCoordinator = selectedGroup.coordinatorID == player.id

                return SonosGroupManagementOption(
                    player: player,
                    currentGroupID: group.id,
                    currentGroupName: group.name,
                    isInSelectedGroup: isInSelectedGroup,
                    isCoordinator: isCoordinator,
                    canJoinSelectedGroup: !isInSelectedGroup,
                    canLeaveSelectedGroup: isInSelectedGroup && selectedGroup.players.count > 1 && !isCoordinator
                )
            }
        }

        return options.sorted {
            if $0.isInSelectedGroup != $1.isInSelectedGroup {
                return $0.isInSelectedGroup
            }

            if $0.isInSelectedGroup && $0.isCoordinator != $1.isCoordinator {
                return $0.isCoordinator
            }

            return $0.player.name.localizedCaseInsensitiveCompare($1.player.name) == .orderedAscending
        }
    }

    // MARK: - Lifecycle

    func startIfNeeded() async {
        guard !hasStarted else { return }
        hasStarted = true
        await localEventClient.setEventHandler { [weak self] event in
            await self?.applyLocalEvent(event)
        }
        await cloudRelayClient.setEventHandler { [weak self] event in
            await self?.applyCloudEvent(event)
        }
        await refreshAll()
        startRefreshLoop()
    }

    func handleIncomingURL(_ url: URL) async {
        guard url.scheme?.lowercased() == "opensonos" else { return }
        guard await cloud.handleCallback(url) else { return }
        preferredSource = .cloud
        await refreshAll()
    }

    /// Called when the menu bar popover is opened. Real-time events keep state
    /// fresh while subscriptions are healthy, but an immediate refresh on open
    /// guarantees a current snapshot even if events were missed or dropped.
    func menuDidOpen() {
        Task { await refreshAll() }
    }

    func refreshButtonTapped() {
        Task { await refreshAll() }
    }

    // MARK: - Cloud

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
        preferredSource = .local
        Task { await cloudRelayClient.disconnect() }
    }

    func setPreferredSource(_ source: SonosConnectionSource) {
        if source == .cloud, !cloud.isConnected {
            errorMessage = "Connect to Sonos Cloud first."
            return
        }

        preferredSource = source
        Task { await syncCloudRelay() }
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
        syncLocalSubscriptions()
        updateWaveform()
    }

    func selectHousehold(_ household: SonosHouseholdModel) {
        selectedCloudHouseholdID = household.id
        userDefaults.set(household.id, forKey: Keys.selectedCloudHouseholdID)
        Task { await refreshAll() }
    }

    // MARK: - Playback commands

    func togglePlaybackButtonTapped() {
        guard let group = selectedGroup else { return }
        let targetState: SonosPlaybackState = group.isPlaying ? .paused : .playing
        pendingPlaybackIntent = PlaybackIntent(
            groupID: group.id,
            coordinatorID: group.coordinatorID,
            state: targetState,
            expiresAt: Date().addingTimeInterval(8)
        )
        let controller = controller(for: group.source)
        performAction(optimisticUpdate: {
            self.updateGroup(group) { $0.playbackState = targetState }
        }) {
            try await controller.setPlaying(targetState == .playing, group: group)
        }
    }

    func nextTrackButtonTapped() {
        guard let group = selectedGroup else { return }
        let controller = controller(for: group.source)
        performAction { try await controller.nextTrack(group: group) }
    }

    func previousTrackButtonTapped() {
        guard let group = selectedGroup else { return }
        let controller = controller(for: group.source)
        performAction { try await controller.previousTrack(group: group) }
    }

    func toggleMuteButtonTapped() {
        guard let group = selectedGroup else { return }
        let targetMute = !group.isMuted
        let controller = controller(for: group.source)
        performAction(optimisticUpdate: {
            self.updateGroup(group) { $0.isMuted = targetMute }
        }) {
            try await controller.setGroupMuted(targetMute, group: group)
        }
    }

    func setSelectedVolumeFromUI(_ value: Double) {
        guard let group = selectedGroup, !group.volumeIsFixed else { return }
        let volume = Int(value.rounded())
        updateGroup(group) { $0.volume = volume }

        let controller = controller(for: group.source)
        volumeTask?.cancel()
        volumeTask = debounced { try await controller.setGroupVolume(volume, group: group) }
    }

    func stepSelectedVolume(_ delta: Int) {
        let nextValue = (selectedGroup?.volume ?? 0) + delta
        setSelectedVolumeFromUI(Double(max(0, min(nextValue, 100))))
    }

    func setSelectedPlayerVolumeFromUI(_ value: Double, playerID: String) {
        guard let group = selectedGroup,
              let player = group.players.first(where: { $0.id == playerID }),
              !player.volumeIsFixed else { return }

        let volume = Int(value.rounded())
        updateGroup(group) { currentGroup in
            guard let playerIndex = currentGroup.players.firstIndex(where: { $0.id == playerID }) else { return }
            currentGroup.players[playerIndex].volume = volume
            currentGroup.volume = currentGroup.averagePlayerVolume
        }

        let controller = controller(for: group.source)
        playerVolumeTask?.cancel()
        playerVolumeTask = debounced { try await controller.setPlayerVolume(volume, player: player) }
    }

    func groupManagementActionTapped(_ option: SonosGroupManagementOption) {
        if option.canJoinSelectedGroup {
            addPlayerToSelectedGroup(option)
        } else if option.canLeaveSelectedGroup {
            removePlayerFromSelectedGroup(option)
        }
    }

    // MARK: - Refresh

    private func startRefreshLoop() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                // Safety-net poll only — real-time GENA/WebSocket events drive most
                // updates, so this just reconciles anything events missed.
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { return }
                await self.refreshAll()
            }
        }
    }

    private func refreshAll() async {
        guard !isRefreshing else { return }

        isRefreshing = true
        errorMessage = nil

        let epoch = actionEpoch
        let localError = await refreshLocalState(epoch: epoch)
        let cloudError = await refreshCloudState(epoch: epoch)

        lastUpdatedAt = Date()
        isRefreshing = false

        switch activeSource {
        case .local:
            errorMessage = localError?.localizedDescription
        case .cloud:
            errorMessage = cloudError?.localizedDescription
        }

        applyPendingPlaybackIntent()
        updateStatusFromActiveSource()
        updateWaveform()
        syncLocalSubscriptions()
        await syncCloudRelay()
        if spotify.isEnabled {
            await spotify.refresh()
        }
    }

    private func refreshLocalState(epoch: Int) async -> Error? {
        do {
            let discoveredGroups = try await discoveryClient.discoverGroups()
            // A user acted while this refresh was in flight — its data predates the
            // optimistic change, so discard it rather than clobber the new state.
            guard epoch == actionEpoch else { return nil }
            localGroups = discoveredGroups.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            reconcileSelection(of: localGroups, selectedID: &selectedLocalGroupID, key: Keys.selectedLocalGroupID)
            return nil
        } catch {
            if activeSource == .local, epoch == actionEpoch {
                localGroups = []
            }
            return error
        }
    }

    private func refreshCloudState(epoch: Int) async -> Error? {
        guard cloud.isConnected else {
            cloudGroups = []
            cloudHouseholds = []
            return nil
        }

        do {
            let accessToken = try await cloud.validAccessToken()
            let rawHouseholds = try await cloudClient.getHouseholds(accessToken: accessToken)

            let client = cloudClient
            let envelopeByHouseholdID = try await withThrowingTaskGroup(of: (String, SonosCloudGroupsEnvelope).self) { taskGroup in
                for household in rawHouseholds {
                    taskGroup.addTask {
                        (household.id, try await client.getGroups(householdID: household.id, accessToken: accessToken))
                    }
                }
                var envelopes: [String: SonosCloudGroupsEnvelope] = [:]
                for try await (householdID, envelope) in taskGroup {
                    envelopes[householdID] = envelope
                }
                return envelopes
            }

            var households: [SonosHouseholdModel] = []
            for rawHousehold in rawHouseholds {
                guard let envelope = envelopeByHouseholdID[rawHousehold.id] else { continue }
                let samplePlayers = Array(envelope.players.compactMap { $0.name?.nilIfBlank }.prefix(3))
                households.append(
                    SonosHouseholdModel(
                        id: rawHousehold.id,
                        source: .cloud,
                        name: rawHousehold.name?.nilIfBlank ?? samplePlayers.first ?? "Household \(rawHousehold.id.prefix(6))",
                        samplePlayers: samplePlayers
                    )
                )
            }

            // A user acted while this refresh was in flight — discard the stale
            // snapshot rather than overwrite the optimistic state.
            guard epoch == actionEpoch else { return nil }
            cloudHouseholds = households
            reconcileHouseholdSelection()

            if let selectedCloudHouseholdID, let envelope = envelopeByHouseholdID[selectedCloudHouseholdID] {
                let builtGroups = await buildCloudGroups(householdID: selectedCloudHouseholdID, envelope: envelope, accessToken: accessToken)
                guard epoch == actionEpoch else { return nil }
                cloudGroups = builtGroups
            } else {
                cloudGroups = []
            }

            reconcileSelection(of: cloudGroups, selectedID: &selectedCloudGroupID, key: Keys.selectedCloudGroupID)
            cloud.recordRefresh(succeeded: true)
            return nil
        } catch {
            if epoch == actionEpoch {
                cloudGroups = []
            }
            cloud.recordRefresh(succeeded: false)
            return error
        }
    }

    /// Fetches every group's playback, metadata and volumes in parallel: one
    /// sequential request per group and per player made large homes slow.
    private func buildCloudGroups(householdID: String, envelope: SonosCloudGroupsEnvelope, accessToken: String) async -> [SonosGroupModel] {
        let client = cloudClient
        let playersByID = Dictionary(envelope.players.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        let groups = await withTaskGroup(of: SonosGroupModel.self) { taskGroup in
            for cloudGroup in envelope.groups {
                let cloudPlayers = (cloudGroup.playerIds ?? []).compactMap { playersByID[$0] }

                taskGroup.addTask {
                    async let playback = try? client.getPlayback(groupID: cloudGroup.id, accessToken: accessToken)
                    async let metadata = try? client.getMetadata(groupID: cloudGroup.id, accessToken: accessToken)
                    async let volume = try? client.getGroupVolume(groupID: cloudGroup.id, accessToken: accessToken)

                    let players = await withTaskGroup(of: (Int, SonosPlayerModel).self) { playerGroup in
                        for (index, cloudPlayer) in cloudPlayers.enumerated() {
                            playerGroup.addTask {
                                let playerVolume = try? await client.getPlayerVolume(playerID: cloudPlayer.id, accessToken: accessToken)
                                return (index, Self.player(from: cloudPlayer, coordinatorID: cloudGroup.coordinatorId, volume: playerVolume))
                            }
                        }
                        var indexed: [(Int, SonosPlayerModel)] = []
                        for await item in playerGroup {
                            indexed.append(item)
                        }
                        return indexed.sorted { $0.0 < $1.0 }.map(\.1)
                    }

                    return Self.group(
                        from: cloudGroup,
                        householdID: householdID,
                        players: players,
                        playback: await playback,
                        metadata: await metadata,
                        volume: await volume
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

    nonisolated private static func player(from cloudPlayer: SonosCloudPlayerResource, coordinatorID: String?, volume: SonosCloudPlayerVolumeResource?) -> SonosPlayerModel {
        SonosPlayerModel(
            id: cloudPlayer.id,
            name: cloudPlayer.name?.nilIfBlank ?? cloudPlayer.id,
            baseURL: nil,
            isCoordinator: cloudPlayer.id == coordinatorID,
            webSocketURL: URL(string: cloudPlayer.webSocketUrl ?? ""),
            capabilities: cloudPlayer.capabilities ?? [],
            volume: volume?.volume ?? 0,
            isMuted: volume?.muted ?? false,
            volumeIsFixed: volume?.fixed ?? false
        )
    }

    nonisolated private static func group(
        from cloudGroup: SonosCloudGroupResource,
        householdID: String,
        players: [SonosPlayerModel],
        playback: SonosCloudPlaybackStatusResource?,
        metadata: SonosCloudMetadataStatusResource?,
        volume: SonosCloudGroupVolumeResource?
    ) -> SonosGroupModel {
        let name = cloudGroup.name?.nilIfBlank
            ?? players.first(where: { $0.isCoordinator })?.name
            ?? players.first?.name
            ?? "Sonos Group"
        let averageVolume = players.isEmpty ? 0 : Int((Double(players.reduce(0) { $0 + $1.volume }) / Double(players.count)).rounded())

        return SonosGroupModel(
            id: cloudGroup.id,
            source: .cloud,
            householdID: householdID,
            name: name,
            coordinatorID: cloudGroup.coordinatorId ?? players.first?.id ?? cloudGroup.id,
            coordinatorBaseURL: nil,
            players: players,
            playbackState: SonosPlaybackState(transportState: playback?.playbackState ?? cloudGroup.playbackState ?? ""),
            track: metadata?.trackModel,
            volume: volume?.volume ?? averageVolume,
            isMuted: volume?.muted ?? (!players.isEmpty && players.allSatisfy(\.isMuted)),
            volumeIsFixed: volume?.fixed ?? false
        )
    }

    private func updateStatusFromActiveSource() {
        switch activeSource {
        case .local:
            if localGroups.isEmpty {
                statusMessage = isRefreshing ? "Scanning for Sonos speakers..." : "No local Sonos speakers found"
            } else {
                statusMessage = "Local network ready"
            }
        case .cloud:
            if cloudGroups.isEmpty {
                statusMessage = isRefreshing ? "Refreshing Sonos Cloud..." : "No groups in selected household"
            } else {
                statusMessage = "Cloud household ready"
            }
        }
    }

    /// Keeps the stored selection when the group still exists, otherwise picks
    /// the playing group, then the first one.
    private func reconcileSelection(of groups: [SonosGroupModel], selectedID: inout String?, key: String) {
        if let current = selectedID, groups.contains(where: { $0.id == current }) {
            return
        }

        guard let group = groups.first(where: \.isPlaying) ?? groups.first else { return }
        selectedID = group.id
        userDefaults.set(group.id, forKey: key)
    }

    private func reconcileHouseholdSelection() {
        if let selectedCloudHouseholdID, cloudHouseholds.contains(where: { $0.id == selectedCloudHouseholdID }) {
            return
        }

        guard let household = cloudHouseholds.first else { return }
        selectedCloudHouseholdID = household.id
        userDefaults.set(household.id, forKey: Keys.selectedCloudHouseholdID)
    }

    private func updateWaveform() {
        waveform.update(track: selectedGroup?.track, isPlaying: selectedGroup?.isPlaying == true)
    }

    // MARK: - Real-time events

    /// Points the local GENA subscriptions at the selected local group's coordinator.
    /// Cheap to call repeatedly — the event client ignores no-op retargets.
    private func syncLocalSubscriptions() {
        guard let group = localGroups.first(where: { $0.id == selectedLocalGroupID }) ?? localGroups.first,
              let baseURL = group.coordinatorBaseURL else { return }
        let coordinatorID = group.coordinatorID
        Task { await localEventClient.setTarget(coordinatorID: coordinatorID, baseURL: baseURL) }
    }

    /// Applies a real-time UPnP event to local state without a full rediscovery.
    private func applyLocalEvent(_ event: SonosLocalEvent) {
        switch event {
        case let .transport(coordinatorID, state, track):
            guard let index = localGroups.firstIndex(where: { $0.coordinatorID == coordinatorID }) else { return }
            if let state, shouldApplyPlaybackState(state, groupID: localGroups[index].id, coordinatorID: coordinatorID) {
                localGroups[index].playbackState = state
            }
            if case let .updated(newTrack) = track {
                localGroups[index].track = newTrack
                resolveArtworkIfNeeded(forCoordinatorID: coordinatorID)
            }
            lastUpdatedAt = Date()
            updateWaveform()

        case let .groupVolume(coordinatorID, volume, muted):
            guard let index = localGroups.firstIndex(where: { $0.coordinatorID == coordinatorID }) else { return }
            if let volume {
                localGroups[index].volume = volume
            }
            if let muted {
                localGroups[index].isMuted = muted
            }
            lastUpdatedAt = Date()

        case .topologyChanged:
            // Topology events can burst during regrouping — debounce a single rebuild.
            topologyRefreshTask?.cancel()
            topologyRefreshTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, !Task.isCancelled else { return }
                _ = await self.refreshLocalState(epoch: self.actionEpoch)
                self.updateStatusFromActiveSource()
                self.syncLocalSubscriptions()
                self.lastUpdatedAt = Date()
            }
        }
    }

    /// Connects (or reconfigures) the cloud relay for the active household's groups.
    /// Only runs when the cloud source is active; disconnects otherwise.
    private func syncCloudRelay() async {
        guard activeSource == .cloud,
              let configuration = cloud.configuration,
              let householdID = selectedCloudHouseholdID ?? cloudHouseholds.first?.id,
              !cloudGroups.isEmpty else {
            await cloudRelayClient.disconnect()
            return
        }

        guard let accessToken = try? await cloud.validAccessToken() else { return }
        await cloudRelayClient.connect(
            brokerBaseURL: configuration.brokerBaseURL,
            householdID: householdID,
            groupIDs: cloudGroups.map(\.id),
            accessToken: accessToken
        )
    }

    /// Applies a real-time cloud event (relayed from a Sonos webhook) to cloud state.
    private func applyCloudEvent(_ event: SonosCloudEvent) {
        switch event {
        case let .playback(groupID, state):
            guard let index = cloudGroups.firstIndex(where: { $0.id == groupID }) else { return }
            if shouldApplyPlaybackState(state, groupID: groupID, coordinatorID: nil) {
                cloudGroups[index].playbackState = state
            }
            lastUpdatedAt = Date()
            updateWaveform()

        case let .metadata(groupID, track):
            guard let index = cloudGroups.firstIndex(where: { $0.id == groupID }) else { return }
            cloudGroups[index].track = track
            lastUpdatedAt = Date()
            updateWaveform()

        case let .groupVolume(groupID, volume, muted):
            guard let index = cloudGroups.firstIndex(where: { $0.id == groupID }) else { return }
            if let volume {
                cloudGroups[index].volume = volume
            }
            if let muted {
                cloudGroups[index].isMuted = muted
            }
            lastUpdatedAt = Date()

        case .groupsChanged:
            Task { [weak self] in
                guard let self else { return }
                _ = await self.refreshCloudState(epoch: self.actionEpoch)
                self.updateStatusFromActiveSource()
                await self.syncCloudRelay()
                self.lastUpdatedAt = Date()
            }
        }
    }

    /// Whether an incoming playback state should be applied, given a pending toggle
    /// intent. Transient states that contradict the intent are held off until the
    /// intended state is confirmed or the lock expires.
    private func shouldApplyPlaybackState(_ state: SonosPlaybackState, groupID: String, coordinatorID: String?) -> Bool {
        guard let intent = pendingPlaybackIntent else { return true }

        if Date() >= intent.expiresAt {
            pendingPlaybackIntent = nil
            return true
        }

        let matchesTarget = intent.groupID == groupID || (coordinatorID != nil && intent.coordinatorID == coordinatorID)
        guard matchesTarget else { return true }

        if state == intent.state {
            pendingPlaybackIntent = nil // intent confirmed by the speaker
            return true
        }

        return false // contradicting transient state — keep showing the intended one
    }

    /// Re-asserts a pending toggle intent over freshly-fetched state so a full
    /// refresh landing mid-buffer can't momentarily paint the transient state.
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

    /// Fills in album art for an event-updated track when the DIDL metadata omitted it.
    private func resolveArtworkIfNeeded(forCoordinatorID coordinatorID: String) {
        guard let index = localGroups.firstIndex(where: { $0.coordinatorID == coordinatorID }),
              let track = localGroups[index].track,
              track.albumArtURL == nil else { return }

        let title = track.title
        let artist = track.artist
        let album = track.album

        Task { [weak self] in
            let url = await ArtworkFallbackClient.shared.artworkURL(artist: artist, album: album, title: title)
            guard let self, let url,
                  let index = self.localGroups.firstIndex(where: { $0.coordinatorID == coordinatorID }),
                  self.localGroups[index].track?.title == title,
                  self.localGroups[index].track?.albumArtURL == nil else { return }
            self.localGroups[index].track?.albumArtURL = url
        }
    }

    // MARK: - Group membership

    private func addPlayerToSelectedGroup(_ option: SonosGroupManagementOption) {
        guard let selectedGroup else { return }
        let player = option.player
        let controller = controller(for: selectedGroup.source)

        performAction(optimisticUpdate: {
            self.modifyActiveGroups { groups in
                if let sourceIndex = groups.firstIndex(where: { $0.id == option.currentGroupID }) {
                    groups[sourceIndex].players.removeAll { $0.id == player.id }
                    if groups[sourceIndex].players.isEmpty {
                        groups.remove(at: sourceIndex)
                    } else {
                        groups[sourceIndex].volume = groups[sourceIndex].averagePlayerVolume
                    }
                }
                if let targetIndex = groups.firstIndex(where: { $0.id == selectedGroup.id }) {
                    groups[targetIndex].players.append(player)
                    groups[targetIndex].volume = groups[targetIndex].averagePlayerVolume
                }
            }
        }) {
            try await controller.addPlayer(player, to: selectedGroup)
        }
    }

    private func removePlayerFromSelectedGroup(_ option: SonosGroupManagementOption) {
        guard let selectedGroup else { return }
        let player = option.player
        let controller = controller(for: selectedGroup.source)

        performAction(optimisticUpdate: {
            self.modifyActiveGroups { groups in
                if let index = groups.firstIndex(where: { $0.id == selectedGroup.id }) {
                    groups[index].players.removeAll { $0.id == player.id }
                    groups[index].volume = groups[index].averagePlayerVolume
                }
                groups.append(SonosGroupModel(
                    id: player.id,
                    source: selectedGroup.source,
                    householdID: selectedGroup.householdID,
                    name: player.name,
                    coordinatorID: player.id,
                    coordinatorBaseURL: player.baseURL,
                    players: [player],
                    playbackState: .paused,
                    track: nil,
                    volume: player.volume,
                    isMuted: player.isMuted,
                    volumeIsFixed: player.volumeIsFixed
                ))
            }
        }) {
            try await controller.removePlayer(player, from: selectedGroup)
        }
    }

    // MARK: - Helpers

    private func controller(for source: SonosConnectionSource) -> any SonosGroupController {
        switch source {
        case .local: return localController
        case .cloud: return cloudController
        }
    }

    private func performAction(
        optimisticUpdate: (() -> Void)? = nil,
        task: @escaping () async throws -> Void
    ) {
        guard !isPerformingAction else { return }

        optimisticUpdate?()
        isPerformingAction = true
        errorMessage = nil

        Task {
            do {
                // No post-action refresh: the optimistic update gives instant feedback
                // and real-time events reconcile the true state moments later. A full
                // refresh here would briefly paint a stale (pre-transition) snapshot.
                try await task()
            } catch {
                errorMessage = error.localizedDescription
                pendingPlaybackIntent = nil // failed — let the real state show
            }
            isPerformingAction = false
        }
    }

    /// Sends a slider change after it settles, so dragging doesn't flood the speaker.
    private func debounced(_ send: @escaping () async throws -> Void) -> Task<Void, Never> {
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            do {
                try await send()
            } catch {
                self?.errorMessage = error.localizedDescription
            }
        }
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
    }

    private func modifyActiveGroups(_ transform: (inout [SonosGroupModel]) -> Void) {
        actionEpoch &+= 1
        switch activeSource {
        case .local: transform(&localGroups)
        case .cloud: transform(&cloudGroups)
        }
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
    static let preferredSource = "preferredSonosSource"
}
