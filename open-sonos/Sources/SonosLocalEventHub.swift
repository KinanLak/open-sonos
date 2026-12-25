import Foundation

enum SonosLocalTrackChange: Sendable, Equatable {
    case unchanged
    case updated(SonosTrackModel)
}

/// A real-time state change pushed by a speaker over UPnP eventing (GENA).
enum SonosLocalEvent: Sendable, Equatable {
    case transport(coordinatorID: String, state: SonosPlaybackState?, track: SonosLocalTrackChange)
    case groupVolume(coordinatorID: String, volume: Int?, muted: Bool?)
    case playerVolume(playerID: String, volume: Int?, muted: Bool?)
    case topologyChanged
}

/// One UPnP event source: a service on a given speaker.
struct SonosEventTarget: Hashable, Sendable {
    enum Service: CaseIterable, Sendable {
        case avTransport
        case groupRendering
        case rendering
        case topology

        var eventPath: String {
            switch self {
            case .avTransport: return "/MediaRenderer/AVTransport/Event"
            case .groupRendering: return "/MediaRenderer/GroupRenderingControl/Event"
            case .rendering: return "/MediaRenderer/RenderingControl/Event"
            case .topology: return "/ZoneGroupTopology/Event"
            }
        }
    }

    let service: Service
    /// Coordinator for transport/group volume, player for rendering.
    let deviceID: String
    let baseURL: URL
}

/// Keeps UPnP subscriptions in line with the wanted set of targets — every
/// group coordinator, every visible room and the topology — renews them, and
/// turns incoming `NOTIFY` bodies into `SonosLocalEvent`s.
actor SonosLocalEventHub {
    private let server = SonosEventServer()
    private let session: URLSession
    private var callbackURL: URL?
    // Bumped by resubscribeAll: answers to requests sent before it refer to the
    // old callback address and are dropped.
    private var generation = 0
    private var sidsByTarget: [SonosEventTarget: String] = [:]
    private var targetsBySID: [String: SonosEventTarget] = [:]
    private var wanted: Set<SonosEventTarget> = []
    private var renewalTask: Task<Void, Never>?
    private var onEvent: (@Sendable (SonosLocalEvent) async -> Void)?

    private static let subscriptionSeconds = 1800
    private static let renewalInterval: Duration = .seconds(1500)

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 4
        configuration.timeoutIntervalForResource = 6
        session = URLSession(configuration: configuration)
    }

    func setEventHandler(_ handler: @escaping @Sendable (SonosLocalEvent) async -> Void) {
        onEvent = handler
    }

    /// Subscribes to new targets and drops the ones no longer wanted.
    func sync(_ targets: Set<SonosEventTarget>) async {
        wanted = targets
        guard await ensureServerStarted() else { return }

        let removed = Set(sidsByTarget.keys).subtracting(targets)
        let added = targets.subtracting(sidsByTarget.keys)

        await withTaskGroup(of: Void.self) { group in
            for target in removed {
                group.addTask { await self.unsubscribe(target) }
            }
            for target in added {
                group.addTask { await self.subscribe(target) }
            }
        }

        startRenewalLoopIfNeeded()
    }

    /// After sleep or a network change the speakers have usually dropped our
    /// subscriptions, and the callback address may have changed: start over.
    func resubscribeAll() async {
        let targets = wanted
        generation += 1
        sidsByTarget.removeAll()
        targetsBySID.removeAll()
        server.stop()
        callbackURL = nil
        await sync(targets)
    }

    var subscriptionCount: Int {
        sidsByTarget.count
    }

    // MARK: - Server

    private func ensureServerStarted() async -> Bool {
        if callbackURL != nil { return true }

        do {
            let port = try await server.start()
            guard let ip = LocalNetworkInterface.primaryIPv4Address() else { return false }
            callbackURL = URL(string: "http://\(ip):\(port)/notify")
            server.onNotify = { [weak self] sid, body in
                guard let self else { return }
                Task { await self.handleNotify(sid: sid, body: body) }
            }
            return true
        } catch {
            return false
        }
    }

    // MARK: - Subscriptions

    private func subscribe(_ target: SonosEventTarget) async {
        guard let callbackURL, let url = URL(string: target.service.eventPath, relativeTo: target.baseURL)?.absoluteURL else { return }
        let sentGeneration = generation

        var request = URLRequest(url: url)
        request.httpMethod = "SUBSCRIBE"
        request.setValue("<\(callbackURL.absoluteString)>", forHTTPHeaderField: "CALLBACK")
        request.setValue("upnp:event", forHTTPHeaderField: "NT")
        request.setValue("Second-\(Self.subscriptionSeconds)", forHTTPHeaderField: "TIMEOUT")

        guard let sid = await send(request, expectingSID: true),
              sentGeneration == generation, wanted.contains(target), sidsByTarget[target] == nil else { return }
        sidsByTarget[target] = sid
        targetsBySID[sid] = target
    }

    private func renew(_ target: SonosEventTarget, sid: String) async -> Bool {
        guard let url = URL(string: target.service.eventPath, relativeTo: target.baseURL)?.absoluteURL else { return false }

        var request = URLRequest(url: url)
        request.httpMethod = "SUBSCRIBE"
        request.setValue(sid, forHTTPHeaderField: "SID")
        request.setValue("Second-\(Self.subscriptionSeconds)", forHTTPHeaderField: "TIMEOUT")
        return await send(request, expectingSID: false) != nil
    }

    private func unsubscribe(_ target: SonosEventTarget) async {
        guard let sid = sidsByTarget.removeValue(forKey: target) else { return }
        targetsBySID[sid] = nil

        guard let url = URL(string: target.service.eventPath, relativeTo: target.baseURL)?.absoluteURL else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "UNSUBSCRIBE"
        request.setValue(sid, forHTTPHeaderField: "SID")
        _ = await send(request, expectingSID: false)
    }

    /// Returns the SID header (or "" when not expected) on a 2xx answer.
    private func send(_ request: URLRequest, expectingSID: Bool) async -> String? {
        guard let (_, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200 ..< 300).contains(http.statusCode) else { return nil }
        guard expectingSID else { return "" }
        return http.value(forHTTPHeaderField: "SID")?.nilIfBlank
    }

    private func startRenewalLoopIfNeeded() {
        guard renewalTask == nil else { return }
        renewalTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.renewalInterval)
                await self?.renewAll()
            }
        }
    }

    private func renewAll() async {
        let renewingGeneration = generation
        for (target, sid) in Array(sidsByTarget) {
            guard renewingGeneration == generation else { return }
            if await renew(target, sid: sid) { continue }
            sidsByTarget[target] = nil
            targetsBySID[sid] = nil
            await subscribe(target)
        }
    }

    // MARK: - Notifications

    private func handleNotify(sid: String, body: String) async {
        guard let target = targetsBySID[sid], let onEvent,
              let event = Self.parse(service: target.service, deviceID: target.deviceID, baseURL: target.baseURL, body: body) else { return }
        await onEvent(event)
    }

    /// Turns a GENA `NOTIFY` body into an event; nil when it carries nothing we track.
    static func parse(service: SonosEventTarget.Service, deviceID: String, baseURL: URL, body: String) -> SonosLocalEvent? {
        switch service {
        case .topology:
            return .topologyChanged

        case .avTransport:
            guard let lastChange = SonosXML.firstValue(for: "LastChange", in: body) else { return nil }

            let state = SonosXML.firstAttributeValue(for: "TransportState", in: lastChange)
                .map { SonosPlaybackState(transportState: $0) }

            var track: SonosLocalTrackChange = .unchanged
            if let metadata = SonosXML.firstAttributeValue(for: "CurrentTrackMetaData", in: lastChange),
               let parsed = SonosParsing.parseTrackMetadata(xml: metadata, baseURL: baseURL) {
                track = .updated(parsed)
            }

            if state == nil, case .unchanged = track { return nil }
            return .transport(coordinatorID: deviceID, state: state, track: track)

        case .groupRendering:
            // GroupRenderingControl sends plain properties (`<GroupVolume>23</GroupVolume>`),
            // not a LastChange document; accept both shapes.
            let lastChange = SonosXML.firstValue(for: "LastChange", in: body)
            func value(_ name: String) -> String? {
                lastChange.flatMap { SonosXML.firstAttributeValue(for: name, in: $0) } ?? SonosXML.firstValue(for: name, in: body)
            }

            let volume = value("GroupVolume").flatMap { Int($0) }
            let muted = value("GroupMute").map { $0 == "1" }
            if volume == nil, muted == nil { return nil }
            return .groupVolume(coordinatorID: deviceID, volume: volume, muted: muted)

        case .rendering:
            guard let lastChange = SonosXML.firstValue(for: "LastChange", in: body) else { return nil }

            let volume = SonosXML.masterChannelValue(for: "Volume", in: lastChange).flatMap { Int($0) }
            let muted = SonosXML.masterChannelValue(for: "Mute", in: lastChange).map { $0 == "1" }
            if volume == nil, muted == nil { return nil }
            return .playerVolume(playerID: deviceID, volume: volume, muted: muted)
        }
    }
}
