# OpenSonos

OpenSonos is a macOS menu bar app that controls Sonos speakers, either directly on the local network or through the Sonos cloud Control API.

The Sonos OAuth `client_secret` never ships in the app: cloud sign-in and real-time cloud events go through a small Cloudflare Worker in `oauth-broker/`.

## Features

- menu bar app with artwork, progress (seekable), transport, group volume and a waveform icon that animates while music plays
- every room of the household in the menu: tick to group or ungroup, per-room volume
- Sonos favorites (stations, playlists, albums) and a sleep timer
- local-first: Bonjour discovery with cached speaker addresses (state in ~100 ms), UPnP events from every group and room, no rescans
- Sonos Cloud as an automatic fallback when no speaker answers locally (away from home)
- macOS integrations, each switchable in Settings › Integrations:
  - media keys, Control Center and headphone buttons
  - global keyboard shortcuts and the Now Playing popup
  - scroll on the menu bar icon for volume, ⌥-click to play/pause
  - track change notifications
- Spotify Connect transfer through Spotify Desktop's bundled helper
- optional waveform sync to the track's BPM, launch at login

## Run locally

```bash
./run-menubar.sh    # build and relaunch the app
./stop-menubar.sh   # stop it
```

## Build and test

```bash
xcodebuild build -project OpenSonos.xcodeproj -scheme OpenSonos -configuration Debug -derivedDataPath .derivedData
xcodebuild test  -project OpenSonos.xcodeproj -scheme OpenSonos -derivedDataPath .derivedData
```

Or open `OpenSonos.xcodeproj` in Xcode. The project uses synchronized folders, so files added under `open-sonos/Sources`, `open-sonos/Resources` or `open-sonos/Tests` are picked up without editing the project.

## Sonos Cloud setup

1. Create a Sonos `Direct Control` integration in the Sonos developer portal.
2. Host `docs/sonos-oauth-callback.html` at `https://open-sonos.kinan.fr/sonos-oauth-callback.html` (GitHub Pages, see `docs/CNAME`) and register that exact URL as the redirect URL.
3. Deploy the broker (`oauth-broker/README.md`) and register `https://<worker>/api/sonos/webhook` as the integration's event callback URL.
4. In OpenSonos settings, check the broker URL under `Sonos Cloud` (it defaults to `https://open-sonos-oauth-broker.kinan-lakh.workers.dev`), then click `Connect`.

The callback page forwards the authorization code to `opensonos://oauth-callback`, and the app exchanges it through the broker.

## Architecture

State (`open-sonos/Sources`)

- `SonosStore.swift`: groups, selection, refresh policy, events, commands (queued per group, sliders send the latest value only)
- `SonosCloudAuth.swift`, `SpotifyConnectStore.swift`, `WaveformStore.swift`, `IntegrationSettings.swift`
- `SonosModel.swift`, `SonosCloudModel.swift`: domain and cloud API models

LAN engine

- `SonosSpeakerDirectory.swift`: Bonjour (`_sonos._tcp`) browser, SSDP fallback, cached addresses
- `SonosLocalSystem.swift`: one topology read, then every group's and room's state in parallel; bonded speakers (stereo pairs, Sub) are hidden
- `SonosLocalClient.swift`: every UPnP read and command (`SonosSOAPClient.swift` sends them)
- `SonosLocalEventHub.swift`, `SonosEventServer.swift`: UPnP subscriptions for all coordinators, rooms and the topology, and the `NOTIFY` listener
- `SonosGroupController.swift`: one command interface with a LAN and a cloud implementation

Cloud fallback: `SonosCloudClient.swift`, `SonosCloudRelayClient.swift`, `SonosKeychainStore.swift`, and the `oauth-broker/` Worker (OAuth exchange/refresh and the per-household event relay).

macOS integrations: `SystemNowPlayingIntegration.swift` (MediaPlayer), `MenuBarInteractions.swift`, `TrackNotifier.swift`, `HotkeyManager.swift`.

UI: `*View.swift`, `MenuBarWaveformLabel.swift` and `NowPlayingPanelController.swift` only render store state.

Other services: `SpotifyDesktopClient.swift`, `BPMClient.swift` (Deezer), `ArtworkFallbackClient.swift` (iTunes Search).

## Known limits

- cloud mode needs a deployed broker and your own Sonos developer integration
- Sonos "shortcut" favorites (e.g. Sonos Radio categories) can't be started over the LAN and are hidden
- the sleep timer is LAN-only
- no widgets, Shortcuts or AppleScript support

## Attributions

- BPM data: [Deezer API](https://developers.deezer.com)
- Fallback artwork: [iTunes Search API](https://performance-partners.apple.com/search-api)
