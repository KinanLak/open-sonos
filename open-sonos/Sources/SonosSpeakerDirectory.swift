import Darwin
import Foundation
import Network

/// Knows where the speakers are. Starts from the addresses cached at the last
/// run (instant topology at launch), keeps a Bonjour browser on `_sonos._tcp`
/// running, and falls back to an SSDP search when neither finds anything.
actor SonosSpeakerDirectory {
    private var baseURLsByID: [String: URL]
    private var browser: NWBrowser?
    private let userDefaults: UserDefaults

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        let cached = userDefaults.dictionary(forKey: Keys.speakers) as? [String: String] ?? [:]
        baseURLsByID = cached.compactMapValues(URL.init(string:))
    }

    /// Known speaker addresses; any of them can answer for the whole household.
    var speakerURLs: [URL] {
        Array(Set(baseURLsByID.values)).sorted { $0.absoluteString < $1.absoluteString }
    }

    func startBrowsing() {
        guard browser == nil else { return }

        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_sonos._tcp", domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let found = results.compactMap(Self.speaker(from:))
            Task { await self?.record(found) }
        }
        browser.start(queue: DispatchQueue(label: "dev.kinan.opensonos.bonjour"))
        self.browser = browser
    }

    /// Restarts Bonjour after a network change so stale results don't linger.
    func restartBrowsing() {
        browser?.cancel()
        browser = nil
        startBrowsing()
    }

    /// Records addresses learned from a topology (every member reports its Location).
    func record(_ speakers: [(id: String, baseURL: URL)]) {
        var changed = false
        for speaker in speakers where baseURLsByID[speaker.id] != speaker.baseURL {
            baseURLsByID[speaker.id] = speaker.baseURL
            changed = true
        }

        if changed {
            userDefaults.set(baseURLsByID.mapValues(\.absoluteString), forKey: Keys.speakers)
        }
    }

    /// Waits until at least one speaker is known, from Bonjour or an SSDP search
    /// running alongside it, and gives up at `timeout`.
    ///
    /// With `force`, the cached addresses are suspected stale (a topology read
    /// failed on all of them): Bonjour restarts and the wait ends on any change.
    func discover(timeout: TimeInterval = 3, force: Bool = false) async -> [URL] {
        let before = speakerURLs
        if !force, !before.isEmpty { return before }
        if force { restartBrowsing() } else { startBrowsing() }

        Task.detached { [weak self] in
            let found = Self.ssdpSearch(timeout: 1.5)
            await self?.record(found)
        }

        let deadline = Date().addingTimeInterval(timeout)
        while (force ? speakerURLs == before : baseURLsByID.isEmpty), Date() < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(100))
        }
        return speakerURLs
    }

    // MARK: - Bonjour

    private static func speaker(from result: NWBrowser.Result) -> (id: String, baseURL: URL)? {
        guard case let .bonjour(txt) = result.metadata,
              let id = txt["uuid"]?.nilIfBlank,
              let location = txt["location"].flatMap(URL.init(string:)),
              let baseURL = SonosXML.baseURL(from: location) else { return nil }
        return (id, baseURL)
    }

    // MARK: - SSDP

    /// Blocking multicast search; run it off the cooperative pool.
    nonisolated private static func ssdpSearch(timeout: TimeInterval) -> [(id: String, baseURL: URL)] {
        let socketFD = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard socketFD >= 0 else { return [] }
        defer { close(socketFD) }

        var receiveTimeout = timeval(tv_sec: 0, tv_usec: 250_000)
        setsockopt(socketFD, SOL_SOCKET, SO_RCVTIMEO, &receiveTimeout, socklen_t(MemoryLayout<timeval>.size))

        var destination = sockaddr_in()
        destination.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        destination.sin_family = sa_family_t(AF_INET)
        destination.sin_port = in_port_t(1900).bigEndian
        inet_pton(AF_INET, "239.255.255.250", &destination.sin_addr)

        let payload = "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 1\r\nST: urn:schemas-upnp-org:device:ZonePlayer:1\r\n\r\n"
        let sent = payload.withCString { pointer in
            withUnsafePointer(to: &destination) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(socketFD, pointer, strlen(pointer), 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        guard sent >= 0 else { return [] }

        var found: [String: URL] = [:]
        let deadline = Date().addingTimeInterval(timeout)
        var buffer = [UInt8](repeating: 0, count: 8192)

        while Date() < deadline {
            let received = buffer.withUnsafeMutableBytes { recvfrom(socketFD, $0.baseAddress, $0.count, 0, nil, nil) }
            guard received > 0 else { continue }

            let response = String(decoding: buffer.prefix(received), as: UTF8.self)
            if let speaker = ssdpSpeaker(from: response) {
                found[speaker.id] = speaker.baseURL
            }
        }

        return found.map { ($0.key, $0.value) }
    }

    nonisolated static func ssdpSpeaker(from response: String) -> (id: String, baseURL: URL)? {
        var headers: [String: String] = [:]
        for line in response.components(separatedBy: "\r\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            headers[parts[0].trimmingCharacters(in: .whitespaces).lowercased()] = parts[1].trimmingCharacters(in: .whitespaces)
        }

        guard let location = headers["location"].flatMap(URL.init(string:)),
              let baseURL = SonosXML.baseURL(from: location) else { return nil }

        // USN: uuid:RINCON_XXXX::urn:schemas-upnp-org:device:ZonePlayer:1
        let usn = headers["usn"] ?? ""
        let id = usn.components(separatedBy: "::").first.map(SonosXML.sanitizeUUID) ?? baseURL.absoluteString
        return (id.nilIfBlank ?? baseURL.absoluteString, baseURL)
    }

    private enum Keys {
        static let speakers = "knownSonosSpeakers"
    }
}
