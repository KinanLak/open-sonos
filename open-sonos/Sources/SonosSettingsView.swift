import ServiceManagement
import SwiftUI

struct SonosSettingsView: View {
    let store: SonosStore
    let hotkeyManager: HotkeyManager
    let integrations: IntegrationSettings

    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var isEditingBrokerURL = false

    var body: some View {
        TabView {
            generalTab
                .tabItem { Label("General", systemImage: "gearshape") }

            shortcutsTab
                .tabItem { Label("Shortcuts", systemImage: "keyboard") }
        }
        .frame(width: 460, height: 520)
        .onAppear {
            NSApp.activate()
            Task { await store.spotify.refresh() }
        }
    }

    // MARK: - General Tab

    private var generalTab: some View {
        Form {
            Section("Application") {
                Toggle("Launch at Login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, newValue in
                        do {
                            if newValue {
                                try SMAppService.mainApp.register()
                            } else {
                                try SMAppService.mainApp.unregister()
                            }
                        } catch {
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
            }

            integrationsSection
            connectionSection
            waveformSection
            spotifySection
            cloudSection
        }
        .formStyle(.grouped)
    }

    // MARK: - Shortcuts Tab

    private var shortcutsTab: some View {
        Form {
            Section("Playback") {
                shortcutRow(.playPause)
                shortcutRow(.nextTrack)
                shortcutRow(.previousTrack)
            }

            Section("Volume") {
                shortcutRow(.volumeUp)
                shortcutRow(.volumeDown)
                shortcutRow(.toggleMute)
            }
        }
        .formStyle(.grouped)
    }

    private func shortcutRow(_ action: HotkeyAction) -> some View {
        LabeledContent {
            ShortcutRecorderView(
                keyCombo: Binding(
                    get: { hotkeyManager.bindings[action] },
                    set: { hotkeyManager.setBinding($0, for: action) }
                ),
                hotkeyManager: hotkeyManager
            )
        } label: {
            Label(action.displayName, systemImage: action.symbolName)
        }
    }

    // MARK: - Integrations

    private var integrationsSection: some View {
        Section("Integrations") {
            ForEach(MacIntegration.allCases) { integration in
                Toggle(isOn: Binding(
                    get: { integrations.isEnabled(integration) },
                    set: { integrations.set(integration, enabled: $0) }
                )) {
                    Label {
                        Text(integration.title)
                        if let detail = integration.detail {
                            Text(detail)
                        }
                    } icon: {
                        Image(systemName: integration.symbolName)
                    }
                }
            }
        }
    }

    // MARK: - Connection

    @ViewBuilder
    private var connectionSection: some View {
        Section("Sonos") {
            LabeledContent("Connection") {
                Label(
                    store.activeSource == .cloud ? "Sonos Cloud" : "Local network",
                    systemImage: store.activeSource == .cloud ? "cloud.fill" : "wifi"
                )
            }

            LabeledContent("Rooms", value: "\(store.activeGroups.reduce(0) { $0 + $1.players.count })")

            if store.activeSource == .cloud, store.cloudHouseholds.count > 1 {
                Picker("Household", selection: Binding<String?>(
                    get: { store.selectedCloudHouseholdID },
                    set: { id in
                        if let household = store.cloudHouseholds.first(where: { $0.id == id }) {
                            store.selectHousehold(household)
                        }
                    }
                )) {
                    ForEach(store.cloudHouseholds) { household in
                        Text(household.name).tag(Optional(household.id))
                    }
                }
            }

            TimelineView(.periodic(from: .now, by: 5)) { _ in
                if let updatedAt = store.lastUpdatedAt {
                    LabeledContent("Last refresh", value: relativeTimeString(from: updatedAt))
                }
            }
        }
    }

    // MARK: - Waveform

    private var waveformSection: some View {
        Section("Waveform") {
            Toggle("Sync waveform animation to BPM", isOn: Binding(
                get: { store.waveform.isBPMSyncEnabled },
                set: { store.waveform.isBPMSyncEnabled = $0 }
            ))

            if store.waveform.isBPMSyncEnabled, !store.waveform.bpmStatusMessage.isEmpty {
                Text(store.waveform.bpmStatusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            LabeledContent("Waveform FPS (menu bar)") {
                HStack(spacing: 8) {
                    let steps: [Double] = [5, 10, 15, 20, 24, 30, 60, 120]
                    let currentIndex = Double(steps.enumerated().min(by: {
                        abs($0.element - store.waveform.fps) < abs($1.element - store.waveform.fps)
                    })?.offset ?? 0)

                    Slider(
                        value: Binding(
                            get: { currentIndex },
                            set: { store.waveform.fps = steps[Int($0)] }
                        ),
                        in: 0...Double(steps.count - 1),
                        step: 1
                    )
                    .frame(width: 140)

                    Text("\(Int(store.waveform.fps))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 28, alignment: .trailing)
                }
            }
        }
    }

    // MARK: - Spotify Connect

    private var spotifySection: some View {
        Section("Spotify Connect") {
            Toggle("Show Spotify transfer menu", isOn: Binding(
                get: { store.spotify.isEnabled },
                set: { store.spotify.setEnabled($0) }
            ))
            .disabled(!store.spotify.isReady && !store.spotify.isEnabled)

            if store.spotify.isEnabled {
                LabeledContent("Status") {
                    HStack(spacing: 8) {
                        Label(spotifyStatusLabel, systemImage: store.spotify.isReady ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(store.spotify.isReady ? .green : .red)

                        Button {
                            Task { await store.spotify.refresh() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.borderless)
                        .disabled(store.spotify.isRefreshing)
                    }
                }
            }
        }
    }

    // MARK: - Cloud

    private var cloudSection: some View {
        Section {
            if isEditingBrokerURL {
                TextField("Broker URL", text: Binding(
                    get: { store.cloud.brokerURLDraft },
                    set: { store.cloud.brokerURLDraft = $0 }
                ))
                .textFieldStyle(.roundedBorder)
                .onSubmit { isEditingBrokerURL = false }
            }

            HStack {
                Button(store.cloud.isConnected ? "Disconnect" : "Connect", role: store.cloud.isConnected ? .destructive : nil) {
                    if store.cloud.isConnected {
                        store.disconnectCloud()
                    } else {
                        store.beginCloudAuthentication()
                    }
                }

                Spacer()

                Text(store.cloud.statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            HStack {
                Text("Away from home (Sonos Cloud)")
                Spacer()
                Button(isEditingBrokerURL ? "Done" : "Edit") {
                    isEditingBrokerURL.toggle()
                }
                .textCase(nil)
            }
        }
    }

    // MARK: - Helpers

    private func relativeTimeString(from date: Date) -> String {
        let seconds = Int(-date.timeIntervalSinceNow)
        if seconds < 5 { return "Just now" }
        if seconds < 60 { return "\(seconds)s ago" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m ago" }
        return date.formatted(date: .omitted, time: .shortened)
    }

    private var spotifyStatusLabel: String {
        let status = store.spotify.status
        if !status.helperInstalled { return "Helper missing" }
        if !status.appRunning { return "Spotify not running" }
        if !status.isLoggedIn { return "Not logged in" }
        return "Ready"
    }
}
