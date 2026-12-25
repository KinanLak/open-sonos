import SwiftUI

/// Top of the menu: artwork and track, progress, transport and group volume.
struct NowPlayingHeaderView: View {
    let store: SonosStore
    let group: SonosGroupModel

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                ArtworkView(url: group.track?.albumArtURL, size: 64)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(group.track?.title ?? group.playbackState.statusLabel)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)

                        if group.isPlaying {
                            AnimatedWaveformView.small(isAnimating: true, bpm: store.waveform.currentBPM)
                        }
                    }

                    if let subtitle = group.track?.subtitle.nilIfBlank, subtitle != "No metadata" {
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Label(group.name, systemImage: group.players.count > 1 ? "hifispeaker.2.fill" : "hifispeaker.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .padding(.top, 2)
                }

                Spacer(minLength: 0)
            }

            if let position = group.position, position.isSeekable {
                ProgressRow(store: store, group: group, position: position)
            }

            transportControls
            volumeRow
        }
    }

    private var transportControls: some View {
        HStack(spacing: 28) {
            Button(action: store.previousTrack) {
                Image(systemName: "backward.fill")
                    .font(.system(size: 15))
                    .frame(width: 32, height: 28)
                    .contentShape(Rectangle())
            }

            Button(action: store.togglePlayback) {
                Image(systemName: group.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 22))
                    .frame(width: 40, height: 32)
                    .contentShape(Rectangle())
            }
            .keyboardShortcut(.space, modifiers: [])

            Button(action: store.nextTrack) {
                Image(systemName: "forward.fill")
                    .font(.system(size: 15))
                    .frame(width: 32, height: 28)
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
    }

    private var volumeRow: some View {
        HStack(spacing: 8) {
            Button(action: store.toggleMute) {
                Image(systemName: group.isMuted ? "speaker.slash.fill" : "speaker.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(group.isMuted ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            SonosSlider(
                value: Binding(get: { Double(group.volume) }, set: store.setGroupVolume),
                disabled: group.volumeIsFixed
            )

            Text("\(group.volume)")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 24, alignment: .trailing)
        }
    }
}

/// Seekable progress bar; extrapolates the position locally between updates.
private struct ProgressRow: View {
    let store: SonosStore
    let group: SonosGroupModel
    let position: SonosPlaybackPosition

    @State private var dragValue: Double?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let elapsed = dragValue ?? position.elapsed(at: context.date, isPlaying: group.isPlaying)

            VStack(spacing: 3) {
                SonosSlider(
                    value: Binding(get: { elapsed }, set: { dragValue = $0 }),
                    range: 0 ... max(position.duration, 1),
                    height: 4,
                    onEditingChanged: { editing in
                        guard !editing, let target = dragValue else { return }
                        store.seek(to: target)
                        dragValue = nil
                    }
                )

                HStack {
                    Text(Self.format(elapsed))
                    Spacer()
                    Text("-" + Self.format(position.duration - elapsed))
                }
                .font(.system(size: 9).monospacedDigit())
                .foregroundStyle(.tertiary)
            }
        }
    }

    static func format(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// Album art with a placeholder; cached by the shared URL cache.
struct ArtworkView: View {
    let url: URL?
    var size: CGFloat
    var cornerRadius: CGFloat = 8

    var body: some View {
        Group {
            if let url {
                AsyncImage(url: url) { phase in
                    if case let .success(image) = phase {
                        image.resizable().aspectRatio(contentMode: .fill)
                    } else {
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    private var placeholder: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(.quaternary)
            .overlay {
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.35))
                    .foregroundStyle(.tertiary)
            }
    }
}
