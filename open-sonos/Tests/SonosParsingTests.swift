import Foundation
import Testing
@testable import OpenSonos

struct SonosParsingTests {
    private let baseURL = URL(string: "http://192.168.1.10:1400")!

    @Test func parsesZoneGroupTopology() throws {
        let xml = """
        <ZoneGroupState><ZoneGroups>\
        <ZoneGroup Coordinator="RINCON_A" ID="RINCON_A:12">\
        <ZoneGroupMember UUID="RINCON_A" Location="http://192.168.1.10:1400/xml/device_description.xml" ZoneName="Living Room"/>\
        <ZoneGroupMember UUID="RINCON_B" Location="http://192.168.1.11:1400/xml/device_description.xml" ZoneName="Kitchen"/>\
        </ZoneGroup>\
        <ZoneGroup Coordinator="RINCON_C" ID="RINCON_C:3">\
        <ZoneGroupMember UUID="RINCON_C" Location="http://192.168.1.12:1400/xml/device_description.xml" ZoneName="Office"/>\
        </ZoneGroup>\
        </ZoneGroups></ZoneGroupState>
        """

        let groups = SonosParsing.parseZoneGroupState(xml: xml)

        #expect(groups.map(\.id) == ["RINCON_A:12", "RINCON_C:3"])
        let livingRoom = try #require(groups.first)
        #expect(livingRoom.coordinatorID == "RINCON_A")
        #expect(livingRoom.members.map(\.name) == ["Living Room", "Kitchen"])
        #expect(livingRoom.members[1].baseURL == URL(string: "http://192.168.1.11:1400"))
    }

    @Test func parsesTrackMetadata() throws {
        let didl = """
        <DIDL-Lite xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/" xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/">\
        <item id="-1" parentID="-1" restricted="true">\
        <upnp:albumArtURI>/getaa?s=1&amp;u=x-sonos-spotify</upnp:albumArtURI>\
        <dc:title>Song &amp; Dance</dc:title>\
        <dc:creator>The Band</dc:creator>\
        <upnp:album>The Album</upnp:album>\
        </item></DIDL-Lite>
        """

        let track = try #require(SonosParsing.parseTrackMetadata(xml: didl, baseURL: baseURL))

        #expect(track.title == "Song & Dance")
        #expect(track.artist == "The Band")
        #expect(track.album == "The Album")
        #expect(track.albumArtURL?.absoluteString == "http://192.168.1.10:1400/getaa?s=1&u=x-sonos-spotify")
    }

    @Test func fallsBackToStreamContentForRadio() throws {
        let didl = """
        <DIDL-Lite xmlns:r="urn:schemas-rinconnetworks-com:metadata-1-0/"><item>\
        <r:streamContent>Artist - Live Track</r:streamContent>\
        </item></DIDL-Lite>
        """

        let track = try #require(SonosParsing.parseTrackMetadata(xml: didl, baseURL: baseURL))
        #expect(track.title == "Artist - Live Track")
        #expect(track.albumArtURL == nil)
    }

    @Test func emptyMetadataHasNoTrack() {
        #expect(SonosParsing.parseTrackMetadata(xml: "  ", baseURL: baseURL) == nil)
    }

    @Test func hidesBondedSpeakers() throws {
        let xml = """
        <ZoneGroupState><ZoneGroups>\
        <ZoneGroup Coordinator="RINCON_SALON" ID="RINCON_SALON:5">\
        <ZoneGroupMember UUID="RINCON_SALON" Location="http://192.168.1.14:1400/xml/device_description.xml" ZoneName="Salon"/>\
        <ZoneGroupMember UUID="RINCON_SALON_R" Location="http://192.168.1.106:1400/xml/device_description.xml" ZoneName="Salon" Invisible="1"/>\
        <ZoneGroupMember UUID="RINCON_SUB" Location="http://192.168.1.70:1400/xml/device_description.xml" ZoneName="Sub" Invisible="1"/>\
        </ZoneGroup></ZoneGroups></ZoneGroupState>
        """

        let group = try #require(SonosParsing.parseZoneGroupState(xml: xml).first)
        #expect(group.members.filter(\.isVisible).map(\.uuid) == ["RINCON_SALON"])
        #expect(group.members.count == 3)
    }

    @Test func parsesFavorites() {
        let resMD = #"<DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/"><item id="R:0/0/0"><dc:title>FIP</dc:title></item></DIDL-Lite>"#
        let didl = """
        <DIDL-Lite xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/" xmlns:r="urn:schemas-rinconnetworks-com:metadata-1-0/" xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/">\
        <item id="FV:2/13" parentID="FV:2" restricted="false">\
        <dc:title>FIP</dc:title>\
        <res protocolInfo="x-rincon-mp3radio:*:*:*">x-sonosapi-stream:s15200?sid=254&amp;flags=8224</res>\
        <upnp:albumArtURI>https://cdn.example/fip.png</upnp:albumArtURI>\
        <r:description>TuneIn Station</r:description>\
        <r:resMD>\(SonosXML.escape(resMD))</r:resMD>\
        </item>\
        <item id="FV:2/14" parentID="FV:2"><dc:title>Daily Mix</dc:title>\
        <res>x-rincon-cpcontainer:1006206cspotify%3aplaylist%3a37i9</res></item>\
        </DIDL-Lite>
        """

        let favorites = SonosParsing.parseFavorites(didl: didl, baseURL: baseURL)

        #expect(favorites.map(\.title) == ["FIP", "Daily Mix"])
        #expect(favorites[0].uri == "x-sonosapi-stream:s15200?sid=254&flags=8224")
        #expect(favorites[0].subtitle == "TuneIn Station")
        #expect(favorites[0].metadata == resMD)
        #expect(favorites[0].albumArtURL == URL(string: "https://cdn.example/fip.png"))
        #expect(!SonosLocalClient.isQueueable(favorites[0].uri ?? ""))
        #expect(SonosLocalClient.isQueueable(favorites[1].uri ?? ""))
    }

    @Test func parsesUPnPDurations() {
        #expect(SonosPlaybackPosition.seconds(fromUPnP: "0:03:25") == 205)
        #expect(SonosPlaybackPosition.seconds(fromUPnP: "1:00:01") == 3601)
        #expect(SonosPlaybackPosition.seconds(fromUPnP: "NOT_IMPLEMENTED") == nil)
        #expect(SonosPlaybackPosition.upnpString(from: 205) == "0:03:25")

        let start = Date(timeIntervalSince1970: 0)
        let position = SonosPlaybackPosition(elapsed: 10, duration: 30, capturedAt: start)
        #expect(position.elapsed(at: start.addingTimeInterval(5), isPlaying: true) == 15)
        #expect(position.elapsed(at: start.addingTimeInterval(5), isPlaying: false) == 10)
        #expect(position.elapsed(at: start.addingTimeInterval(60), isPlaying: true) == 30)
    }

    @Test func parsesSSDPResponses() throws {
        let response = "HTTP/1.1 200 OK\r\nLOCATION: http://192.168.1.68:1400/xml/device_description.xml\r\nUSN: uuid:RINCON_542A1BF5F5E801400::urn:schemas-upnp-org:device:ZonePlayer:1\r\n\r\n"
        let speaker = try #require(SonosSpeakerDirectory.ssdpSpeaker(from: response))
        #expect(speaker.id == "RINCON_542A1BF5F5E801400")
        #expect(speaker.baseURL == URL(string: "http://192.168.1.68:1400"))
    }

    @Test func namesGroupsLikeSonos() {
        #expect(SonosGroupModel.displayName(coordinatorName: "Salon", otherNames: []) == "Salon")
        #expect(SonosGroupModel.displayName(coordinatorName: "Salon", otherNames: ["Cuisine"]) == "Salon + Cuisine")
        #expect(SonosGroupModel.displayName(coordinatorName: "Salon", otherNames: ["Cuisine", "Move 2"]) == "Salon + 2")
    }

    @Test func readsTagValuesAndAttributes() {
        let xml = #"<s:Body><u:GetVolumeResponse><CurrentVolume>42</CurrentVolume></u:GetVolumeResponse><TransportState val="PAUSED_PLAYBACK"/></s:Body>"#

        #expect(SonosXML.firstValue(for: "CurrentVolume", in: xml) == "42")
        #expect(SonosXML.firstAttributeValue(for: "TransportState", in: xml) == "PAUSED_PLAYBACK")
        #expect(SonosXML.firstValue(for: "Missing", in: xml) == nil)
    }

    @Test func decodesEntitiesOnce() {
        #expect(SonosXML.decodeEntities("&lt;a href=&quot;x&quot;&gt;&amp;lt;") == "<a href=\"x\">&lt;")
        #expect(SonosXML.sanitizeUUID(" uuid:RINCON_A ") == "RINCON_A")
    }
}
