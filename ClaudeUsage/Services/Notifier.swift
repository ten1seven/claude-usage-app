import Foundation
import UserNotifications

/// Posts usage alerts through Notification Center. Clicking one opens the menu's usage page.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    /// Called on the main actor when a notification is clicked.
    @MainActor var onOpen: (() -> Void)?

    private var center: UNUserNotificationCenter { .current() }

    override private init() {
        super.init()
        center.delegate = self
    }

    /// Asks once; later calls return the stored answer. Returns whether alerts may be shown.
    func requestAuthorization() async -> Bool {
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional: return true
        case .denied: return false
        default: return (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        }
    }

    func isDenied() async -> Bool {
        await center.notificationSettings().authorizationStatus == .denied
    }

    /// Reusing an id replaces an earlier alert (for example the 75% one once 90% fires) instead of stacking.
    func post(id: String, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        center.add(UNNotificationRequest(identifier: "usage.\(id)", content: content, trigger: nil))
    }

    // A menu bar app is always "frontmost" as far as alerts go, so ask for banners explicitly.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        Task { @MainActor in
            self.onOpen?()
            completionHandler()
        }
    }
}
