import Foundation
import LoftCore
import UserNotifications

@MainActor
final class NotificationService {
    static let shared = NotificationService()

    private var authorized = false
    private let isPackagedBundle: Bool

    init() {
        self.isPackagedBundle = Bundle.main.bundleURL.pathExtension == "app"
    }

    func requestPermissionIfNeeded() {
        guard isPackagedBundle else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            Task { @MainActor in
                self.authorized = granted
            }
        }
    }

    func deliver(alert: AlertItem) {
        guard isPackagedBundle, authorized else { return }
        let content = UNMutableNotificationContent()
        content.title = "Loft · \(alert.title)"
        content.body = alert.message
        content.sound = .default
        let request = UNNotificationRequest(identifier: alert.id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
