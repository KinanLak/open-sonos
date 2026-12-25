import SwiftUI

/// Top of the menu: artwork and track, progress and transport.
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

                    transportControls
                        .padding(.top, 4)
                }

                Spacer(minLength: 0)
            }

            if let position = group.position, position.isSeekable {
                ProgressRow(store: store, group: group, position: position)
            }
        }
    }

    private var transportControls: some View {
        HStack(spacing: 2) {
            transportButton("backward.fill", size: 12, action: store.previousTrack)

            transportButton(group.isPlaying ? "pause.fill" : "play.fill", size: 16, action: store.togglePlayback)
                .keyboardShortcut(.space, modifiers: [])

            transportButton("forward.fill", size: 12, action: store.nextTrack)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .padding(.leading, -8)
    }

    private func transportButton(_ systemName: String, size: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: size))
                .frame(width: 30, height: 24)
                .contentShape(Rectangle())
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

            HStack(spacing: 8) {
                Text(Self.format(elapsed))
                    .frame(width: 34, alignment: .leading)

                SonosSlider(
                    value: Binding(get: { elapsed }, set: { dragValue = $0 }),
                    range: 0 ... max(position.duration, 1),
                    height: 3,
                    tint: .primary,
                    onEditingChanged: { editing in
                        guard !editing, let target = dragValue else { return }
                        store.seek(to: target)
                        dragValue = nil
                    }
                )

                Text("-" + Self.format(position.duration - elapsed))
                    .frame(width: 34, alignment: .trailing)
            }
            .font(.system(size: 9).monospacedDigit())
            .foregroundStyle(.tertiary)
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
