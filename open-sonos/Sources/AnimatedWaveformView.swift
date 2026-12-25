import SwiftUI

/// Bar motion shared by every waveform: a free-running sine wave, or a beat
/// pulse when the track's BPM is known.
enum WaveformMotion {
    static let barCount = 5

    // Default frequencies for generic (non-BPM) animation.
    private static let sineConfigs: [(freq1: Double, freq2: Double, phase1: Double, phase2: Double)] = [
        (1.20, 1.56, 0.00, 2.10),
        (1.80, 2.34, 0.80, 0.60),
        (1.50, 1.95, 1.60, 1.30),
        (2.00, 2.60, 0.40, 2.80),
        (1.35, 1.76, 1.20, 0.90),
    ]

    // Per-bar phase offsets for BPM mode — creates a "wave" across the bars.
    private static let beatOffsets: [Double] = [0.0, 0.08, 0.16, 0.06, 0.12]

    // Per-bar amplitude variation so bars don't all hit the same max.
    private static let beatAmplitudes: [Double] = [0.75, 1.0, 0.85, 0.95, 0.70]

    /// Height of one bar at `time`, from 0 (lowest) to 1 (highest).
    static func level(bar index: Int, at time: Double, bpm: Double?) -> Double {
        if let bpm {
            let offset = beatOffsets[index % beatOffsets.count]
            let amplitude = beatAmplitudes[index % beatAmplitudes.count]
            // Phase within the current beat (0 → 1)
            let beatPhase = (time * bpm / 60 + offset).truncatingRemainder(dividingBy: 1)
            // Sharp attack, smooth decay — like a real beat pulse
            let pulse = pow(max(0, 1 - beatPhase * 2), 2.5)
            // Subtle secondary motion so it's not perfectly mechanical
            let organic = sin(time * 1.7 + Double(index) * 1.3) * 0.1
            return min(max(pulse * amplitude + organic, 0), 1)
        }

        let config = sineConfigs[index % sineConfigs.count]
        let wave1 = sin(time * config.freq1 * .pi * 2 + config.phase1)
        let wave2 = sin(time * config.freq2 * .pi * 2 + config.phase2) * 0.35
        return (wave1 + wave2 + 1.35) / 2.7
    }
}

struct AnimatedWaveformView: View {
    var isAnimating: Bool
    var color: Color = .accentColor
    var barWidth: CGFloat = 2
    var spacing: CGFloat = 1.5
    var maxHeight: CGFloat = 12
    var bpm: Double?
    var fps: Double?

    var body: some View {
        let minHeight = barWidth

        TimelineView(.animation(minimumInterval: fps.map { 1.0 / $0 }, paused: !isAnimating)) { timeline in
            HStack(alignment: .center, spacing: spacing) {
                let time = timeline.date.timeIntervalSinceReferenceDate

                ForEach(0..<WaveformMotion.barCount, id: \.self) { index in
                    let level = isAnimating ? WaveformMotion.level(bar: index, at: time, bpm: bpm) : 0
                    RoundedRectangle(cornerRadius: barWidth / 2, style: .continuous)
                        .fill(color)
                        .frame(width: barWidth, height: minHeight + (maxHeight - minHeight) * level)
                }
            }
            .frame(height: maxHeight)
            .animation(.easeInOut(duration: 0.45), value: isAnimating)
        }
    }

    static func small(isAnimating: Bool, color: Color = .accentColor, bpm: Double? = nil) -> AnimatedWaveformView {
        AnimatedWaveformView(isAnimating: isAnimating, color: color, barWidth: 1.5, spacing: 1, maxHeight: 10, bpm: bpm)
    }
}
