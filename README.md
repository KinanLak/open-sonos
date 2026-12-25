# OpenSonos

OpenSonos is a macOS menu bar app that controls Sonos speakers, either directly on the local network or through the Sonos cloud Control API.

The Sonos OAuth `client_secret` never ships in the app: cloud sign-in and real-time cloud events go through a small Cloudflare Worker in `oauth-broker/`.

## Features

- menu bar only app (`LSUIElement`) with a waveform icon that animates while music plays
- local discovery over SSDP, groups from `ZoneGroupTopology`
- play/pause, previous, next, group and per-room volume, mute
- add and remove rooms from the selected group
- real-time updates: UPnP event subscriptions on the LAN, Sonos webhooks relayed by the broker in cloud mode, plus a 30 s safety refresh
- Sonos cloud sign-in with multiple households (including separate S1/S2 households)
- global keyboard shortcuts with a brief Now Playing panel
- Spotify Connect transfer through Spotify Desktop's bundled helper
- optional waveform sync to the track's BPM
- launch at login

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

- `SonosStore.swift`: groups, selection, refresh policy, real-time events and commands
- `SonosCloudAuth.swift`: broker URL, OAuth round-trip and the keychain session
- `SpotifyConnectStore.swift`: Spotify Desktop status, devices and transfer
- `WaveformStore.swift`: BPM sync and animation frame rate
- `SonosModel.swift`, `SonosCloudModel.swift`: domain and cloud API models

Sonos transport

- `SonosGroupController.swift`: one command interface with a LAN and a cloud implementation
- `SonosDiscoveryClient.swift`, `SonosSOAPClient.swift`, `SonosXMLSupport.swift`: SSDP discovery, SOAP calls and XML parsing
- `SonosControlClient.swift`: LAN playback, volume and grouping commands
- `SonosLocalEventClient.swift`, `SonosEventServer.swift`: UPnP event subscriptions and the local `NOTIFY` listener
- `SonosCloudClient.swift`, `SonosCloudRelayClient.swift`: cloud Control API and the broker's event WebSocket
- `SonosKeychainStore.swift`: token storage

Other services

- `SpotifyDesktopClient.swift`: wraps Spotify Desktop's `spotify_cli`
- `BPMClient.swift`: track tempo from the Deezer API
- `ArtworkFallbackClient.swift`: album art from the iTunes Search API when Sonos has none
- `HotkeyManager.swift`, `HotkeyModel.swift`: global shortcuts

UI: `*View.swift`, `MenuBarWaveformLabel.swift` and `NowPlayingPanelController.swift` only render store state.

`oauth-broker/`: Cloudflare Worker for the OAuth exchange/refresh and the per-household event relay (Durable Object).

## Known limits

- cloud mode needs a deployed broker and your own Sonos developer integration
- no widgets, Shortcuts or AppleScript support

## Attributions

- BPM data: [Deezer API](https://developers.deezer.com)
- Fallback artwork: [iTunes Search API](https://performance-partners.apple.com/search-api)
