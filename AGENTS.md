# AGENTS

Guidance for AI agents working in this repo. See `README.md` for the user-facing overview and architecture.

## Build & run

Compile and launch the app with the project script:

```bash
./run-menubar.sh      # build + relaunch the menubar app
./stop-menubar.sh     # stop the running app
```

`run-menubar.sh` builds `OpenSonos.xcodeproj` into `./.derivedData` and `open`s the app.

Manual build / tests (same toolchain as the script):

```bash
xcodebuild build -project OpenSonos.xcodeproj -scheme OpenSonos -configuration Debug -derivedDataPath .derivedData
xcodebuild test  -project OpenSonos.xcodeproj -scheme OpenSonos -derivedDataPath .derivedData
```

`OpenSonos.xcodeproj` is a plain, committed Xcode project. Its targets use synchronized folders (`open-sonos/Sources`, `open-sonos/Resources`, `open-sonos/Tests`): adding, renaming or deleting a file there needs no project edit. Build settings and the Info.plist (`open-sonos/Info.plist`) are edited directly.

## Verifying changes

- **Single-file SourceKit diagnostics are noise.** Editing a `*View.swift` often reports `Cannot find type 'SonosStore'` etc. — those types live in sibling files in the same module and only resolve in a full build. Trust the build, not the per-file diagnostics.
- A compile is clean only after a real build. To surface compile warnings reliably, remove build intermediates first (`rm -rf .derivedData/Build/Intermediates.noindex/OpenSonos.build`) so unchanged files get recompiled.
- SwiftUI **runtime** warnings (e.g. *"Picker: the selection is invalid and does not have an associated tag"*) won't show in the build log — they appear when the view renders. A `Picker` whose selection can be absent should use an **optional** selection (`String?`, tags wrapped with `Optional(...)`) so "nothing selected" is a valid, warning-free state.

## Sonos engine

- Local first: `SonosLocalSystem` loads everything from the LAN; `SonosStore.activeSource` switches to the cloud only when no speaker answers and an account is connected.
- Commands go through `SonosStore.enqueue` (ordered per group, never dropped). Sliders go through `LatestValueSender` (one request in flight, latest value wins).
- Real speakers can be inspected with `dns-sd -B _sonos._tcp` and SOAP calls on `http://<ip>:1400`. The local WebSocket API on port 1443 rejects the publicly known API keys (firmware 27.x), so it isn't used.
- Live diagnostics: `log stream --level debug --predicate 'subsystem == "dev.kinan.opensonos"'`.

## UI snapshots

`MenuSnapshotTests` renders the menu and settings with demo data. To look at them:

```bash
TEST_RUNNER_OPEN_SONOS_SNAPSHOT_DIR=/tmp/snap xcodebuild test -project OpenSonos.xcodeproj -scheme OpenSonos -derivedDataPath .derivedData -only-testing:OpenSonosTests/MenuSnapshotTests
```

## Spotify Connect

- Transfer uses Spotify Desktop's bundled `spotify_cli` helper (no API token / Client ID). Lookup order is in `SpotifyDesktopClient.spotifyCLIURL()`.
- Inspect real device payloads with:
  ```bash
  ./Spotify.app/Contents/MacOS/spotify_cli devices list --format json
  ```
  The same physical device can appear twice — e.g. `device_type: "tv"` (native Spotify app) and `device_type: "cast_video"` (Google Cast). The menu disambiguates duplicate names as `Name • Spotify App` vs `Name • Cast`.

## Conventions

- `*View.swift` files are render-only. Sonos state and refresh policy live in `SonosStore.swift`; cloud sign-in, Spotify Connect and waveform settings live in `SonosCloudAuth`, `SpotifyConnectStore` and `WaveformStore` (`store.cloud`, `store.spotify`, `store.waveform`). macOS integrations are toggled through `IntegrationSettings` and wired in `OpenSonosAppDelegate`.
- Sonos commands go through `SonosGroupController` (LAN and cloud implementations), never a `switch` on the group source.
- Prefer native macOS affordances (e.g. inline `Picker` checkmarks over manually greyed/disabled rows).
