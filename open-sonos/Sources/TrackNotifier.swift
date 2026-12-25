import Foundation
import UserNotifications

/// Posts one notification per new track on the selected group.
@MainActor
final class TrackNotifier: NSObject, UNUserNotificationCenterDelegate {
    private var isEnabled = false
    private var lastTrackKey: String?
    private var lastCoordinatorID: String?

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        lastTrackKey = nil
        guard enabled else { return }

        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert]) { _, _ in }
    }

    func update(group: SonosGroupModel?) {
        guard isEnabled, let group, group.isPlaying, let track = group.track else { return }

        let key = "\(track.title)|\(track.artist ?? "")"
        let coordinatorID = group.coordinatorID
        defer {
            lastTrackKey = key
            lastCoordinatorID = coordinatorID
        }
        // Not "new": the first track after launch or enabling, and the track of
        // a group that just got selected.
        guard let lastTrackKey, lastTrackKey != key, lastCoordinatorID == coordinatorID else { return }

        let content = UNMutableNotificationContent()
        content.title = track.title
        content.body = [track.artist, group.name].compactMap { $0?.nilIfBlank }.joined(separator: " — ")
        let request = UNNotificationRequest(identifier: "track-\(group.id)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    // Show banners even while the menu (our only UI) is open.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner])
    }
}
