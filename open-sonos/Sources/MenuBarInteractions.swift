import AppKit

/// Scroll-for-volume and ⌥-click-to-play/pause on the menu bar icon.
///
/// `MenuBarExtra` offers neither, so a local event monitor watches events
/// addressed to the app's status bar window (the icon is our only one).
@MainActor
final class MenuBarInteractions {
    var isScrollEnabled = true
    var isOptionClickEnabled = true
    var onVolumeStep: ((Int) -> Void)?
    var onTogglePlayback: (() -> Void)?

    private var monitor: Any?
    private var accumulatedScroll: CGFloat = 0

    func start() {
        guard monitor == nil else { return }
        // Local monitors run on the main thread.
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .leftMouseDown]) { [weak self] event in
            let incoming = MainThreadEvent(event: event)
            return MainActor.assumeIsolated {
                // nil swallows the event (no menu, no scroll elsewhere).
                guard let self, let event = incoming.event else { return incoming }
                return MainThreadEvent(event: self.handle(event))
            }.event
        }
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        guard event.window?.className == "NSStatusBarWindow" else { return event }

        switch event.type {
        case .scrollWheel where isScrollEnabled:
            handleScroll(event)
            return nil
        case .leftMouseDown where isOptionClickEnabled && event.modifierFlags.contains(.option):
            onTogglePlayback?()
            return nil // keep the menu closed
        default:
            return event
        }
    }

    private func handleScroll(_ event: NSEvent) {
        // Physical direction: up (away from you) raises the volume, whatever
        // the natural-scrolling setting.
        let delta = event.isDirectionInvertedFromDevice ? -event.scrollingDeltaY : event.scrollingDeltaY
        let threshold: CGFloat = event.hasPreciseScrollingDeltas ? 8 : 1

        accumulatedScroll += delta
        let steps = Int(accumulatedScroll / threshold)
        guard steps != 0 else { return }
        accumulatedScroll -= CGFloat(steps) * threshold
        onVolumeStep?(steps * 2)
    }
}

/// Carries an `NSEvent` across the `assumeIsolated` boundary; it never leaves the main thread.
private struct MainThreadEvent: @unchecked Sendable {
    let event: NSEvent?
}
