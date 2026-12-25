import SwiftUI

struct SonosMenuView: View {
    let store: SonosStore
    @Environment(\.openWindow) private var openWindow
    @AppStorage("menu.showsRooms") private var showsRooms = true
    @AppStorage("menu.showsFavorites") private var showsFavorites = false

    var body: some View {
        VStack(spacing: 0) {
            if let group = store.selectedGroup {
                NowPlayingHeaderView(store: store, group: group)
                    .padding(14)
            } else {
                emptyState
            }

            if store.activeGroups.count > 1 {
                Divider()
                groupList
            }

            if let group = store.selectedGroup {
                Divider()
                volumeSection(group)
            }

            if store.selectedGroup != nil, !store.favorites.isEmpty {
                Divider()
                section("Favorites", isExpanded: $showsFavorites) {
                    favoritesList
                }
            }

            if let error = store.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
            }

            Divider()
            footer
        }
        .frame(width: 320)
        .fixedSize(horizontal: false, vertical: true)
        .background(PanelConfigurator())
    }

    // MARK: - Empty state

    private var emptyState: some View {
        VStack(spacing: 8) {
            if store.isRefreshing {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "hifispeaker.slash")
                    .font(.title2)
                    .foregroundStyle(.tertiary)
                Button("Search again", action: store.refreshButtonTapped)
                    .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
    }

    // MARK: - Groups

    private var groupList: some View {
        VStack(spacing: 1) {
            ForEach(store.activeGroups) { group in
                SonosGroupRowView(
                    group: group,
                    isSelected: group.id == store.selectedGroup?.id,
                    bpm: group.id == store.selectedGroup?.id ? store.waveform.currentBPM : nil,
                    onSelect: { store.selectGroup(group) }
                )
            }
        }
        .padding(6)
    }

    // MARK: - Volume

    /// Group volume, then the rooms: members first, each with its own volume, then the others.
    private func volumeSection(_ group: SonosGroupModel) -> some View {
        let rooms = store.rooms
        let members = rooms.filter(\.isInSelectedGroup)
        let others = rooms.filter { !$0.isInSelectedGroup }

        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Button(action: store.toggleMute) {
                    Image(systemName: group.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(group.isMuted ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .help(group.isMuted ? "Unmute" : "Mute")

                if rooms.count > 1 {
                    Button {
                        var transaction = Transaction()
                        transaction.disablesAnimations = true
                        withTransaction(transaction) { showsRooms.toggle() }
                    } label: {
                        HStack(spacing: 5) {
                            groupTitle(group)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(.tertiary)
                                .rotationEffect(.degrees(showsRooms ? 90 : 0))
                        }
                        .contentShape(Rectangle())
                    }
                } else {
                    groupTitle(group)
                }

                Spacer(minLength: 6)

                VolumeControl(volume: group.volume, isFixed: group.volumeIsFixed, height: 8, set: store.setGroupVolume)
            }
            .buttonStyle(.plain)
            .frame(height: 28)

            if showsRooms, rooms.count > 1 {
                ForEach(members) { room in
                    RoomRow(store: store, room: room, showsVolume: members.count > 1)
                }

                if !others.isEmpty {
                    ForEach(others) { room in
                        RoomRow(store: store, room: room, showsVolume: false)
                    }
                    .padding(.top, members.isEmpty ? 0 : 4)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func groupTitle(_ group: SonosGroupModel) -> some View {
        Text(group.name)
            .font(.system(size: 12, weight: .semibold))
            .lineLimit(1)
    }

    // MARK: - Favorites

    private var favoritesList: some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                ForEach(store.favorites) { favorite in
                    Button {
                        store.playFavorite(favorite)
                    } label: {
                        HStack(spacing: 8) {
                            ArtworkView(url: favorite.albumArtURL, size: 28, cornerRadius: 5)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(favorite.title)
                                    .font(.system(size: 12))
                                    .lineLimit(1)
                                if let subtitle = favorite.subtitle {
                                    Text(subtitle)
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 3)
                        .padding(.horizontal, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(MenuRowButtonStyle())
                }
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 6)
        }
        .frame(height: min(CGFloat(store.favorites.count) * 36 + 6, 222))
    }

    // MARK: - Section header

    private func section<Content: View>(_ title: String, isExpanded: Binding<Bool>, @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            Button {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { isExpanded.wrappedValue.toggle() }
            } label: {
                HStack(spacing: 5) {
                    Text(title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isExpanded.wrappedValue ? 90 : 0))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded.wrappedValue {
                content()
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 2) {
            footerIconButton(systemName: "gearshape", help: "Settings") {
                openWindow(id: "settings")
                NSApp.activate()
            }

            if store.supportsSleepTimer {
                sleepTimerMenu
            }

            if store.spotify.isEnabled {
                spotifyMenu
            }

            if store.activeSource == .cloud {
                Image(systemName: "cloud.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(width: footerIconWidth, height: footerIconHeight)
                    .help("Sonos Cloud")
            }

            Spacer()

            if store.isRefreshing || store.isPerformingAction || store.spotify.isTransferring {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.8)
                    .frame(width: 14, height: 14)
            }

            footerIconButton(systemName: "arrow.clockwise", help: "Refresh", action: store.refreshButtonTapped)
                .keyboardShortcut("r", modifiers: [.command])

            Button("Quit") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q", modifiers: [.command])
            .padding(.leading, 6)
        }
        .buttonStyle(.plain)
        .font(.caption)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var sleepTimerMenu: some View {
        Menu {
            Picker(selection: Binding<Int?>(
                get: { nil },
                set: { store.setSleepTimer(minutes: $0 == 0 ? nil : $0) }
            )) {
                ForEach([15, 30, 45, 60, 90], id: \.self) { minutes in
                    Text("\(minutes) min").tag(Optional(minutes))
                }
                if store.sleepTimerEndsAt != nil {
                    Divider()
                    Text("Turn Off").tag(Optional(0))
                }
            } label: {
                EmptyView()
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 3) {
                Image(systemName: store.sleepTimerEndsAt == nil ? "moon.zzz" : "moon.zzz.fill")
                    .font(.system(size: 12))
                if let endsAt = store.sleepTimerEndsAt {
                    Text(endsAt, style: .timer)
                        .font(.system(size: 10).monospacedDigit())
                }
            }
            .frame(minWidth: footerIconWidth, minHeight: footerIconHeight)
            .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Sleep timer")
    }

    private var spotifyMenu: some View {
        Menu {
            if store.spotify.devices.isEmpty {
                Text(store.spotify.statusMessage)
            } else {
                Picker(
                    selection: Binding<String?>(
                        get: { store.spotify.activeDeviceID },
                        set: { newID in
                            guard let newID, newID != store.spotify.activeDeviceID,
                                  let device = store.spotify.devices.first(where: { $0.deviceID == newID })
                            else { return }
                            store.spotify.transfer(to: device)
                        }
                    )
                ) {
                    ForEach(store.spotify.devices, id: \.deviceID) { device in
                        Label(spotifyDeviceMenuTitle(device), systemImage: spotifyDeviceSymbol(device))
                            .tag(Optional(device.deviceID))
                    }
                } label: {
                    EmptyView()
                }
                .pickerStyle(.inline)
                .disabled(store.spotify.isTransferring)

                Divider()
            }

            Button {
                Task { await store.spotify.refresh() }
            } label: {
                Label("Refresh Devices", systemImage: "arrow.clockwise")
            }
        } label: {
            SpotifyMarkView()
                .frame(width: 16, height: 16)
                .frame(width: footerIconWidth, height: footerIconHeight)
                .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(!store.spotify.isReady && store.spotify.devices.isEmpty)
        .help(store.spotify.statusMessage)
        .task {
            await store.spotify.refresh()
        }
    }

    private var footerIconWidth: CGFloat { 28 }
    private var footerIconHeight: CGFloat { 24 }

    private func footerIconButton(systemName: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13))
                .frame(width: footerIconWidth, height: footerIconHeight)
                .contentShape(Rectangle())
        }
        .help(help)
    }

    private func spotifyDeviceSymbol(_ device: SpotifyDesktopDevice) -> String {
        switch device.deviceType.lowercased() {
        case "computer": return "desktopcomputer"
        case "smartphone": return "iphone"
        case "tablet": return "ipad"
        case "speaker": return "speaker.wave.2.fill"
        default: return "hifispeaker.fill"
        }
    }

    private func spotifyDeviceMenuTitle(_ device: SpotifyDesktopDevice) -> String {
        let duplicateNames = Dictionary(grouping: store.spotify.devices, by: \.name)
        guard (duplicateNames[device.name]?.count ?? 0) > 1 else { return device.name }
        return "\(device.name) • \(spotifyDeviceQualifier(device))"
    }

    /// Short disambiguator for devices that share a name: a Cast/Chromecast
    /// endpoint vs. the device's own native Spotify app.
    private func spotifyDeviceQualifier(_ device: SpotifyDesktopDevice) -> String {
        device.deviceType.localizedCaseInsensitiveContains("cast") ? "Cast" : "Spotify App"
    }

}

/// A room under the group volume: checkbox to group it, and its own volume,
/// tinted only while the row is hovered.
private struct RoomRow: View {
    let store: SonosStore
    let room: SonosRoom
    let showsVolume: Bool

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 6) {
            Toggle("", isOn: Binding(get: { room.isInSelectedGroup }, set: { _ in store.toggleRoom(room) }))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(room.isSelectedCoordinator)

            Text(room.player.name)
                .font(.system(size: 12))
                .foregroundStyle(room.isInSelectedGroup ? .primary : .secondary)
                .lineLimit(1)

            Spacer(minLength: 6)

            if showsVolume {
                VolumeControl(
                    volume: room.player.volume,
                    isFixed: room.player.volumeIsFixed,
                    height: 4,
                    tint: isHovering ? .accentColor : .secondary
                ) {
                    store.setPlayerVolume($0, playerID: room.player.id)
                }
            } else if room.isPlayingElsewhere {
                Image(systemName: "speaker.wave.2.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
                    .help(room.groupName)
            }
        }
        .padding(.leading, 24)
        .frame(height: 22)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
    }
}

private struct VolumeControl: View {
    let volume: Int
    let isFixed: Bool
    let height: CGFloat
    var tint: Color = .accentColor
    let set: (Double) -> Void

    var body: some View {
        HStack(spacing: 8) {
            SonosSlider(value: Binding(get: { Double(volume) }, set: set), disabled: isFixed, height: height, tint: tint)
                .frame(width: 120)

            Text("\(volume)")
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.tertiary)
                .frame(width: 20, alignment: .trailing)
        }
    }
}

private struct MenuRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.12 : 0))
            )
    }
}

// MARK: - Spotify mark

private struct SpotifyMarkView: View {
    var body: some View {
        GeometryReader { proxy in
            let size = min(proxy.size.width, proxy.size.height)
            let rect = CGRect(
                x: (proxy.size.width - size) / 2,
                y: (proxy.size.height - size) / 2,
                width: size,
                height: size
            )

            ZStack {
                Circle()
                    .stroke(.primary, lineWidth: max(1.2, size * 0.08))
                    .frame(width: size * 0.86, height: size * 0.86)

                spotifyWave(in: rect, y: 0.40, width: 0.50)
                    .stroke(.primary, style: StrokeStyle(lineWidth: max(1.2, size * 0.075), lineCap: .round))

                spotifyWave(in: rect, y: 0.54, width: 0.42)
                    .stroke(.primary, style: StrokeStyle(lineWidth: max(1.1, size * 0.065), lineCap: .round))

                spotifyWave(in: rect, y: 0.67, width: 0.33)
                    .stroke(.primary, style: StrokeStyle(lineWidth: max(1.0, size * 0.055), lineCap: .round))
            }
        }
        .padding(1)
    }

    private func spotifyWave(in rect: CGRect, y: CGFloat, width: CGFloat) -> Path {
        var path = Path()
        let start = CGPoint(x: rect.midX - rect.width * width / 2, y: rect.minY + rect.height * y)
        let end = CGPoint(x: rect.midX + rect.width * width / 2, y: rect.minY + rect.height * (y + 0.05))
        path.move(to: start)
        path.addCurve(
            to: end,
            control1: CGPoint(x: rect.midX - rect.width * width * 0.15, y: rect.minY + rect.height * (y - 0.06)),
            control2: CGPoint(x: rect.midX + rect.width * width * 0.20, y: rect.minY + rect.height * (y - 0.02))
        )
        return path
    }
}

// MARK: - Panel configurator (prevents auto-hide)

private struct PanelConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> PanelConfigView {
        PanelConfigView()
    }

    func updateNSView(_: PanelConfigView, context: Context) {}

    class PanelConfigView: NSView {
        private var lastSyncedBounds: CGSize = .zero

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let panel = window as? NSPanel else { return }
            panel.hidesOnDeactivate = false
            panel.animationBehavior = .none
            syncPanelHeightIfNeeded()
        }

        override func layout() {
            super.layout()
            syncPanelHeightIfNeeded()
        }

        private func syncPanelHeightIfNeeded() {
            guard let currentPanel = self.window as? NSPanel, bounds.height > 0 else { return }

            let desiredBounds = bounds.size
            guard abs(desiredBounds.height - lastSyncedBounds.height) > 0.5 else { return }

            let currentContentHeight = currentPanel.contentView?.bounds.height ?? 0
            let delta = desiredBounds.height - currentContentHeight
            lastSyncedBounds = desiredBounds

            guard abs(delta) > 0.5 else { return }

            var frame = currentPanel.frame
            frame.size.height += delta
            frame.origin.y = currentPanel.frame.maxY - frame.size.height
            currentPanel.setFrame(frame, display: false)

            #if DEBUG
            print("[PanelConfigurator] content=\(desiredBounds.height) panel=\(frame.height) delta=\(delta)")
            #endif
        }
    }
}

// MARK: - Sorting helper

extension Sequence {
    func sorted(by keyPath: KeyPath<Element, String>) -> [Element] {
        sorted { $0[keyPath: keyPath].localizedCaseInsensitiveCompare($1[keyPath: keyPath]) == .orderedAscending }
    }
}
