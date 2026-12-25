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

    @Test func deviceDescriptionKeepsTheRootDevice() throws {
        let xml = """
        <root xmlns="urn:schemas-upnp-org:device-1-0"><device>\
        <friendlyName>192.168.1.10 - Sonos One</friendlyName>\
        <modelName>Sonos One</modelName>\
        <UDN>uuid:RINCON_A</UDN>\
        <roomName>Living Room</roomName>\
        <deviceList>\
        <device><friendlyName>Media Server</friendlyName><modelName>Sonos One MS</modelName><UDN>uuid:RINCON_A_MS</UDN></device>\
        <device><friendlyName>Media Renderer</friendlyName><modelName>Sonos One MR</modelName><UDN>uuid:RINCON_A_MR</UDN></device>\
        </deviceList></device></root>
        """
        let location = URL(string: "http://192.168.1.10:1400/xml/device_description.xml")!

        let device = try #require(SonosParsing.parseDeviceDescription(data: Data(xml.utf8), locationURL: location))

        #expect(device.uuid == "RINCON_A")
        #expect(device.roomName == "Living Room")
        #expect(device.modelName == "Sonos One")
        #expect(device.baseURL == baseURL)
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
