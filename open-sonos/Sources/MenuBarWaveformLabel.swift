import AppKit
import SwiftUI

/// The menu bar icon: a template image of the waveform, animated while playing.
///
/// `TimelineView(.animation)` freezes in a menu bar label, so the frames come
/// from one sleep loop that only runs while something plays and restarts only
/// when the playback state or frame rate changes.
struct MenuBarWaveformLabel: View {
    let isPlaying: Bool
    let bpm: Double?
    let fps: Double

    @State private var time: Double = 0

    var body: some View {
        Image(nsImage: Self.image(levels: levels))
            .task(id: AnimationKey(isPlaying: isPlaying, fps: fps)) {
                guard isPlaying else { return }
                let frame = 1 / max(fps, 1)
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(frame))
                    time += frame
                }
            }
    }

    private var levels: [Double] {
        guard isPlaying else { return Self.idleLevels }
        return (0..<WaveformMotion.barCount).map { WaveformMotion.level(bar: $0, at: time, bpm: bpm) }
    }

    private static let idleLevels: [Double] = [0.14, 0.43, 0.86, 0.29, 0.57]

    private static func image(levels: [Double]) -> NSImage {
        let barWidth: CGFloat = 2.5
        let spacing: CGFloat = 1.5
        let maxHeight: CGFloat = 16
        let minHeight: CGFloat = 2
        let width = CGFloat(levels.count) * barWidth + CGFloat(levels.count - 1) * spacing

        let image = NSImage(size: NSSize(width: width, height: maxHeight), flipped: false) { _ in
            NSColor.black.setFill()
            for (index, level) in levels.enumerated() {
                let height = minHeight + (maxHeight - minHeight) * level
                let rect = NSRect(x: CGFloat(index) * (barWidth + spacing), y: (maxHeight - height) / 2, width: barWidth, height: height)
                NSBezierPath(roundedRect: rect, xRadius: barWidth / 2, yRadius: barWidth / 2).fill()
            }
            return true
        }
        image.isTemplate = true // adapts to menu bar light/dark automatically
        return image
    }

    private struct AnimationKey: Equatable {
        let isPlaying: Bool
        let fps: Double
    }
}
