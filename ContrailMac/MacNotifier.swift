import Foundation
import UserNotifications

/// Posts gate, delay and boarding notifications to Notification Center, and shows them even while Contrail is in front.
final class MacNotifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = MacNotifier()

    func setUp(askPermission: Bool) {
        UNUserNotificationCenter.current().delegate = self
        if askPermission { requestPermission() }
    }

    func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func post(_ a: MacAlert) {
        let content = UNMutableNotificationContent()
        content.title = a.title
        content.body = a.body
        content.sound = .default
        content.threadIdentifier = a.flightID.uuidString
        content.userInfo = ["id": a.flightID.uuidString]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: a.key, content: content, trigger: nil))
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }
}
