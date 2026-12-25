import Foundation
import Testing
@testable import OpenSonos

struct SonosLocalEventParsingTests {
    private let baseURL = URL(string: "http://192.168.1.10:1400")!

    @Test func parsesTransportStateAndTrack() {
        let didl = """
        <DIDL-Lite xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/"><item id="-1">\
        <dc:title>Song</dc:title><dc:creator>Artist</dc:creator><upnp:album>Album</upnp:album>\
        <upnp:albumArtURI>/getaa?u=1</upnp:albumArtURI></item></DIDL-Lite>
        """
        let lastChange = """
        <Event xmlns="urn:schemas-upnp-org:metadata-1-0/AVT/"><InstanceID val="0">\
        <TransportState val="PLAYING"/><CurrentTrackMetaData val="\(xmlEscaped(didl))"/>\
        </InstanceID></Event>
        """

        let event = SonosLocalEventHub.parse(
            service: .avTransport,
            deviceID: "RINCON_A",
            baseURL: baseURL,
            body: propertySet("<LastChange>\(xmlEscaped(lastChange))</LastChange>")
        )

        let track = SonosTrackModel(title: "Song", artist: "Artist", album: "Album", albumArtURL: URL(string: "http://192.168.1.10:1400/getaa?u=1"))
        #expect(event == .transport(coordinatorID: "RINCON_A", state: .playing, track: .updated(track)))
    }

    @Test func transportStateAloneLeavesTrackUnchanged() {
        let lastChange = #"<Event><InstanceID val="0"><TransportState val="PAUSED_PLAYBACK"/></InstanceID></Event>"#

        let event = SonosLocalEventHub.parse(
            service: .avTransport,
            deviceID: "RINCON_A",
            baseURL: baseURL,
            body: propertySet("<LastChange>\(xmlEscaped(lastChange))</LastChange>")
        )

        #expect(event == .transport(coordinatorID: "RINCON_A", state: .paused, track: .unchanged))
    }

    @Test func ignoresTransportEventsWithoutTrackedFields() {
        let lastChange = #"<Event><InstanceID val="0"><CurrentPlayMode val="NORMAL"/></InstanceID></Event>"#

        let event = SonosLocalEventHub.parse(
            service: .avTransport,
            deviceID: "RINCON_A",
            baseURL: baseURL,
            body: propertySet("<LastChange>\(xmlEscaped(lastChange))</LastChange>")
        )

        #expect(event == nil)
    }

    @Test func parsesGroupVolumeProperties() {
        let body = propertySet("<GroupMute>1</GroupMute>", "<GroupVolume>23</GroupVolume>", "<GroupVolumeChangeable>1</GroupVolumeChangeable>")

        let event = SonosLocalEventHub.parse(service: .groupRendering, deviceID: "RINCON_A", baseURL: baseURL, body: body)

        #expect(event == .groupVolume(coordinatorID: "RINCON_A", volume: 23, muted: true))
    }

    @Test func parsesMasterChannelPlayerVolume() {
        let lastChange = #"<Event xmlns="urn:schemas-upnp-org:metadata-1-0/RCS/"><InstanceID val="0"><Volume channel="LF" val="100"/><Volume channel="Master" val="27"/><Mute channel="Master" val="0"/></InstanceID></Event>"#

        let event = SonosLocalEventHub.parse(
            service: .rendering,
            deviceID: "RINCON_B",
            baseURL: baseURL,
            body: propertySet("<LastChange>\(xmlEscaped(lastChange))</LastChange>")
        )

        #expect(event == .playerVolume(playerID: "RINCON_B", volume: 27, muted: false))
    }

    @Test func topologyEventsTriggerARebuild() {
        let event = SonosLocalEventHub.parse(service: .topology, deviceID: "RINCON_A", baseURL: baseURL, body: propertySet())
        #expect(event == .topologyChanged)
    }

    private func propertySet(_ properties: String...) -> String {
        let body = properties.map { "<e:property>\($0)</e:property>" }.joined()
        return #"<e:propertyset xmlns:e="urn:schemas-upnp-org:event-1-0">"# + body + "</e:propertyset>"
    }

    private func xmlEscaped(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}

struct SonosCloudEventParsingTests {
    @Test func parsesPlayback() {
        let event = SonosCloudRelayClient.parseEvent(message(namespace: "playback", body: #"{"playbackState":"PLAYBACK_STATE_PLAYING","isDucking":false}"#))
        #expect(event == .playback(groupID: "group-1", state: .playing))
    }

    @Test func parsesMetadata() {
        let body = #"{"container":{"name":"Daily Mix","type":"playlist"},"currentItem":{"track":{"name":"Song","imageUrl":"https://img.example/1.jpg","artist":{"name":"Artist"},"album":{"name":"Album"}}}}"#

        let event = SonosCloudRelayClient.parseEvent(message(namespace: "playbackMetadata", body: body))

        let track = SonosTrackModel(
            title: "Song",
            artist: "Artist",
            album: "Album",
            albumArtURL: URL(string: "https://img.example/1.jpg"),
            containerName: "Daily Mix",
            streamInfo: nil
        )
        #expect(event == .metadata(groupID: "group-1", track: track))
    }

    @Test func parsesGroupVolume() {
        let event = SonosCloudRelayClient.parseEvent(message(namespace: "groupVolume", body: #"{"volume":31,"muted":false,"fixed":false}"#))
        #expect(event == .groupVolume(groupID: "group-1", volume: 31, muted: false))
    }

    @Test func parsesGroupChanges() {
        let event = SonosCloudRelayClient.parseEvent(message(namespace: "groups", body: "{}"))
        #expect(event == .groupsChanged(householdID: "household-1"))
    }

    @Test func ignoresOtherMessages() {
        #expect(SonosCloudRelayClient.parseEvent(#"{"type":"pong"}"#) == nil)
        #expect(SonosCloudRelayClient.parseEvent("not json") == nil)
        #expect(SonosCloudRelayClient.parseEvent(message(namespace: "favorites", body: "{}")) == nil)
    }

    private func message(namespace: String, body: String) -> String {
        let object: [String: Any] = [
            "type": "event",
            "namespace": namespace,
            "targetValue": "group-1",
            "householdId": "household-1",
            "body": body,
        ]
        let data = try! JSONSerialization.data(withJSONObject: object)
        return String(decoding: data, as: UTF8.self)
    }
}
