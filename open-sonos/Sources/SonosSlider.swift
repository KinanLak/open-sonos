import SwiftUI

struct SonosSlider: View {
    @Binding var value: Double
    var range: ClosedRange<Double> = 0 ... 100
    var disabled: Bool = false
    var height: CGFloat = 6
    var tint: Color = .accentColor
    /// true when a drag starts, false when it ends.
    var onEditingChanged: ((Bool) -> Void)? = nil

    @State private var isHovering = false
    @State private var isDragging = false

    var body: some View {
        GeometryReader { geo in
            let trackWidth = geo.size.width
            let span = range.upperBound - range.lowerBound
            let fraction = span > 0 ? CGFloat((value - range.lowerBound) / span) : 0
            let fillWidth = max(height, trackWidth * min(1, max(0, fraction)))

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.08))

                Capsule()
                    .fill(
                        disabled
                            ? Color.secondary.opacity(0.2)
                            : tint.opacity(isHovering || isDragging ? 0.9 : 0.65)
                    )
                    .frame(width: fillWidth)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        guard !disabled else { return }
                        if !isDragging {
                            isDragging = true
                            onEditingChanged?(true)
                        }
                        let pct = max(0, min(1, drag.location.x / max(trackWidth, 1)))
                        value = (range.lowerBound + pct * span).rounded()
                    }
                    .onEnded { _ in
                        guard isDragging else { return }
                        isDragging = false
                        onEditingChanged?(false)
                    }
            )
            .onHover { isHovering = $0 }
        }
        .frame(height: height)
        .opacity(disabled ? 0.5 : 1)
    }
}
