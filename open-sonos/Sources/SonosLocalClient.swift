import Foundation

/// UPnP services a Sonos speaker exposes on port 1400.
enum SonosUPnPService {
    case avTransport
    case renderingControl
    case groupRenderingControl
    case zoneGroupTopology
    case contentDirectory

    var controlPath: String {
        switch self {
        case .avTransport: return "/MediaRenderer/AVTransport/Control"
        case .renderingControl: return "/MediaRenderer/RenderingControl/Control"
        case .groupRenderingControl: return "/MediaRenderer/GroupRenderingControl/Control"
        case .zoneGroupTopology: return "/ZoneGroupTopology/Control"
        case .contentDirectory: return "/MediaServer/ContentDirectory/Control"
        }
    }

    var serviceType: String {
        switch self {
        case .avTransport: return "urn:schemas-upnp-org:service:AVTransport:1"
        case .renderingControl: return "urn:schemas-upnp-org:service:RenderingControl:1"
        case .groupRenderingControl: return "urn:schemas-upnp-org:service:GroupRenderingControl:1"
        case .zoneGroupTopology: return "urn:schemas-upnp-org:service:ZoneGroupTopology:1"
        case .contentDirectory: return "urn:schemas-upnp-org:service:ContentDirectory:1"
        }
    }
}

/// Every LAN read and command OpenSonos sends to a speaker. Stateless: callers
/// pass the base URL (`http://<ip>:1400`) of the speaker to talk to.
struct SonosLocalClient: Sendable {
    let soap: SonosSOAPClient

    init(soap: SonosSOAPClient = SonosSOAPClient()) {
        self.soap = soap
    }

    // MARK: - Reads

    func topology(at baseURL: URL) async throws -> [SonosTopologyGroup] {
        let response = try await call(.zoneGroupTopology, "GetZoneGroupState", at: baseURL, instanceID: false)
        let groups = SonosParsing.parseZoneGroupState(xml: SonosXML.firstValue(for: "ZoneGroupState", in: response) ?? "")
        guard !groups.isEmpty else { throw SonosNetworkError.invalidResponse }
        return groups
    }

    func transportState(at baseURL: URL) async throws -> SonosPlaybackState {
        let response = try await call(.avTransport, "GetTransportInfo", at: baseURL)
        return SonosPlaybackState(transportState: SonosXML.firstValue(for: "CurrentTransportState", in: response) ?? "")
    }

    /// Current track and position. Falls back to the media (station/container)
    /// metadata when the track itself has none, as with some radio streams.
    func nowPlaying(at baseURL: URL) async throws -> (track: SonosTrackModel?, position: SonosPlaybackPosition?) {
        let response = try await call(.avTransport, "GetPositionInfo", at: baseURL)
        let capturedAt = Date()

        var track = SonosParsing.parseTrackMetadata(xml: SonosXML.firstValue(for: "TrackMetaData", in: response) ?? "", baseURL: baseURL)
        let trackURI = SonosXML.firstValue(for: "TrackURI", in: response)
        track?.trackURI = trackURI

        if track == nil {
            let media = try? await call(.avTransport, "GetMediaInfo", at: baseURL)
            track = media.flatMap { SonosParsing.parseTrackMetadata(xml: SonosXML.firstValue(for: "CurrentURIMetaData", in: $0) ?? "", baseURL: baseURL) }
        }

        let elapsed = SonosPlaybackPosition.seconds(fromUPnP: SonosXML.firstValue(for: "RelTime", in: response))
        let duration = SonosPlaybackPosition.seconds(fromUPnP: SonosXML.firstValue(for: "TrackDuration", in: response)) ?? 0
        let position = elapsed.map { SonosPlaybackPosition(elapsed: $0, duration: duration, capturedAt: capturedAt) }
        return (track, position)
    }

    func groupVolume(at coordinatorURL: URL) async throws -> (volume: Int, isMuted: Bool) {
        async let volume = call(.groupRenderingControl, "GetGroupVolume", at: coordinatorURL)
        async let mute = call(.groupRenderingControl, "GetGroupMute", at: coordinatorURL)
        return (
            Int(SonosXML.firstValue(for: "CurrentVolume", in: try await volume) ?? "") ?? 0,
            SonosXML.firstValue(for: "CurrentMute", in: try await mute) == "1"
        )
    }

    func playerVolume(at baseURL: URL) async throws -> (volume: Int, isMuted: Bool) {
        async let volume = call(.renderingControl, "GetVolume", at: baseURL, ["Channel": "Master"])
        async let mute = call(.renderingControl, "GetMute", at: baseURL, ["Channel": "Master"])
        return (
            Int(SonosXML.firstValue(for: "CurrentVolume", in: try await volume) ?? "") ?? 0,
            SonosXML.firstValue(for: "CurrentMute", in: try await mute) == "1"
        )
    }

    func favorites(at baseURL: URL) async throws -> [SonosFavorite] {
        let response = try await call(.contentDirectory, "Browse", at: baseURL, instanceID: false, [
            "ObjectID": "FV:2",
            "BrowseFlag": "BrowseDirectChildren",
            "Filter": "dc:title,res,upnp:albumArtURI,r:description,r:resMD",
            "StartingIndex": "0",
            "RequestedCount": "200",
            "SortCriteria": "",
        ])
        return SonosParsing.parseFavorites(didl: SonosXML.firstValue(for: "Result", in: response) ?? "", baseURL: baseURL)
    }

    /// Remaining sleep timer, nil when none is set.
    func sleepTimerRemaining(at coordinatorURL: URL) async throws -> TimeInterval? {
        let response = try await call(.avTransport, "GetRemainingSleepTimerDuration", at: coordinatorURL)
        return SonosPlaybackPosition.seconds(fromUPnP: SonosXML.firstValue(for: "RemainingSleepTimerDuration", in: response))
    }

    // MARK: - Commands

    func play(at coordinatorURL: URL) async throws {
        _ = try await call(.avTransport, "Play", at: coordinatorURL, ["Speed": "1"])
    }

    func pause(at coordinatorURL: URL) async throws {
        _ = try await call(.avTransport, "Pause", at: coordinatorURL)
    }

    func next(at coordinatorURL: URL) async throws {
        _ = try await call(.avTransport, "Next", at: coordinatorURL)
    }

    func previous(at coordinatorURL: URL) async throws {
        _ = try await call(.avTransport, "Previous", at: coordinatorURL)
    }

    func seek(to seconds: TimeInterval, at coordinatorURL: URL) async throws {
        _ = try await call(.avTransport, "Seek", at: coordinatorURL, [
            "Unit": "REL_TIME",
            "Target": SonosPlaybackPosition.upnpString(from: seconds),
        ])
    }

    func setGroupVolume(_ volume: Int, at coordinatorURL: URL) async throws {
        _ = try await call(.groupRenderingControl, "SetGroupVolume", at: coordinatorURL, ["DesiredVolume": "\(clamp(volume))"])
    }

    func setGroupMute(_ isMuted: Bool, at coordinatorURL: URL) async throws {
        _ = try await call(.groupRenderingControl, "SetGroupMute", at: coordinatorURL, ["DesiredMute": isMuted ? "1" : "0"])
    }

    func setPlayerVolume(_ volume: Int, at baseURL: URL) async throws {
        _ = try await call(.renderingControl, "SetVolume", at: baseURL, ["Channel": "Master", "DesiredVolume": "\(clamp(volume))"])
    }

    /// Makes the speaker at `playerURL` follow the group led by `coordinatorID`.
    func join(playerAt playerURL: URL, coordinatorID: String) async throws {
        _ = try await call(.avTransport, "SetAVTransportURI", at: playerURL, [
            "CurrentURI": "x-rincon:\(coordinatorID)",
            "CurrentURIMetaData": "",
        ])
    }

    func leaveGroup(playerAt playerURL: URL) async throws {
        _ = try await call(.avTransport, "BecomeCoordinatorOfStandaloneGroup", at: playerURL)
    }

    /// Plays a favorite on a group. Playlists and albums go through the queue;
    /// stations and single tracks are set as the transport URI directly.
    func playFavorite(_ favorite: SonosFavorite, coordinatorID: String, at coordinatorURL: URL) async throws {
        guard let uri = favorite.uri else { throw SonosNetworkError.invalidURL }
        let metadata = favorite.metadata ?? ""

        if Self.isQueueable(uri) {
            _ = try await call(.avTransport, "RemoveAllTracksFromQueue", at: coordinatorURL)
            _ = try await call(.avTransport, "AddURIToQueue", at: coordinatorURL, [
                "EnqueuedURI": uri,
                "EnqueuedURIMetaData": metadata,
                "DesiredFirstTrackNumberEnqueued": "0",
                "EnqueueAsNext": "0",
            ])
            _ = try await call(.avTransport, "SetAVTransportURI", at: coordinatorURL, [
                "CurrentURI": "x-rincon-queue:\(coordinatorID)#0",
                "CurrentURIMetaData": "",
            ])
        } else {
            _ = try await call(.avTransport, "SetAVTransportURI", at: coordinatorURL, [
                "CurrentURI": uri,
                "CurrentURIMetaData": metadata,
            ])
        }

        try await play(at: coordinatorURL)
    }

    /// Sets (or clears, with nil) the group's sleep timer.
    func setSleepTimer(_ duration: TimeInterval?, at coordinatorURL: URL) async throws {
        _ = try await call(.avTransport, "ConfigureSleepTimer", at: coordinatorURL, [
            "NewSleepTimerDuration": duration.map { SonosPlaybackPosition.upnpString(from: $0) } ?? "",
        ])
    }

    static func isQueueable(_ uri: String) -> Bool {
        let prefixes = ["x-rincon-cpcontainer:", "x-rincon-playlist:", "file:///jffs/settings/savedqueues.rsq"]
        return prefixes.contains { uri.hasPrefix($0) }
    }

    // MARK: - SOAP

    /// Arguments keep their order; `InstanceID` 0 comes first when the service needs it.
    private func call(
        _ service: SonosUPnPService,
        _ action: String,
        at baseURL: URL,
        instanceID: Bool = true,
        _ arguments: KeyValuePairs<String, String> = [:]
    ) async throws -> String {
        var body = "<u:\(action) xmlns:u=\"\(service.serviceType)\">"
        if instanceID {
            body += "<InstanceID>0</InstanceID>"
        }
        for (name, value) in arguments {
            body += "<\(name)>\(SonosXML.escape(value))</\(name)>"
        }
        body += "</u:\(action)>"

        return try await soap.sendAction(
            baseURL: baseURL,
            path: service.controlPath,
            serviceType: service.serviceType,
            action: action,
            body: body
        )
    }

    private func clamp(_ volume: Int) -> Int {
        max(0, min(volume, 100))
    }
}
