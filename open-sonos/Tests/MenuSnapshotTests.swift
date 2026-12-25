import AppKit
import SwiftUI
import Testing
@testable import OpenSonos

/// Renders the menu and settings with demo data to PNGs when
/// OPEN_SONOS_SNAPSHOT_DIR is set, so the UI can be reviewed without a speaker.
@MainActor
struct MenuSnapshotTests {
    @Test func rendersMenuAndSettings() throws {
        let store = SonosStore(userDefaults: UserDefaults(suiteName: "snapshot-\(UUID())")!)
        store.loadPreviewState(groups: Self.demoGroups, favorites: Self.demoFavorites, sleepTimerEndsAt: Date().addingTimeInterval(1800))

        let menu = try render(SonosMenuView(store: store), width: 320)
        #expect(menu.size.height > 200)

        let settings = try render(
            SonosSettingsView(store: store, hotkeyManager: HotkeyManager(userDefaults: UserDefaults(suiteName: "snapshot-hk")!), integrations: IntegrationSettings(userDefaults: UserDefaults(suiteName: "snapshot-int-\(UUID())")!)),
            width: 460
        )
        #expect(settings.size.width > 0)
    }

    private func render<V: View>(_ view: V, width: CGFloat) throws -> NSImage {
        let hosting = NSHostingView(rootView: view.frame(width: width).background(Color(nsColor: .windowBackgroundColor)))
        hosting.appearance = NSAppearance(named: .aqua)
        let size = hosting.fittingSize
        hosting.frame = NSRect(origin: .zero, size: size)

        let window = NSWindow(contentRect: hosting.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        hosting.display()

        let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        let image = NSImage(size: size)
        image.addRepresentation(bitmap)

        if let directory = ProcessInfo.processInfo.environment["OPEN_SONOS_SNAPSHOT_DIR"],
           let data = bitmap.representation(using: .png, properties: [:]) {
            try data.write(to: URL(fileURLWithPath: directory).appendingPathComponent(String("\(V.self)".prefix(40)) + ".png"))
        }
        return image
    }

    static let demoGroups: [SonosGroupModel] = [
        SonosGroupModel(
            id: "RINCON_SALON:1",
            source: .local,
            householdID: nil,
            name: "Salon + 2",
            coordinatorID: "RINCON_SALON",
            coordinatorBaseURL: URL(string: "http://127.0.0.1:1400"),
            players: [
                SonosPlayerModel(id: "RINCON_SALON", name: "Salon", baseURL: nil, isCoordinator: true, webSocketURL: nil, capabilities: [], volume: 32, isMuted: false, volumeIsFixed: false),
                SonosPlayerModel(id: "RINCON_CUISINE", name: "Cuisine", baseURL: nil, isCoordinator: false, webSocketURL: nil, capabilities: [], volume: 18, isMuted: false, volumeIsFixed: false),
                SonosPlayerModel(id: "RINCON_MOVE", name: "Move 2", baseURL: nil, isCoordinator: false, webSocketURL: nil, capabilities: [], volume: 25, isMuted: false, volumeIsFixed: false),
            ],
            playbackState: .playing,
            track: SonosTrackModel(title: "Midnight City", artist: "M83", album: "Hurry Up, We're Dreaming", albumArtURL: nil),
            volume: 25,
            isMuted: false,
            volumeIsFixed: false,
            position: SonosPlaybackPosition(elapsed: 83, duration: 243, capturedAt: Date())
        ),
        SonosGroupModel(
            id: "RINCON_TV:2",
            source: .local,
            householdID: nil,
            name: "TV Room",
            coordinatorID: "RINCON_TV",
            coordinatorBaseURL: URL(string: "http://127.0.0.1:1400"),
            players: [
                SonosPlayerModel(id: "RINCON_TV", name: "TV Room", baseURL: nil, isCoordinator: true, webSocketURL: nil, capabilities: [], volume: 12, isMuted: false, volumeIsFixed: false),
            ],
            playbackState: .paused,
            track: SonosTrackModel(title: "TV", artist: nil, album: nil, albumArtURL: nil),
            volume: 12,
            isMuted: false,
            volumeIsFixed: false
        ),
    ]

    static let demoFavorites: [SonosFavorite] = [
        SonosFavorite(id: "1", title: "FIP", subtitle: "TuneIn Station", uri: "x-sonosapi-stream:s15200"),
        SonosFavorite(id: "2", title: "Daily Mix 1", subtitle: "Spotify Playlist", uri: "x-rincon-cpcontainer:1"),
    ]
}
