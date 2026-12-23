import Observation
import UserNotifications

/// Which tab is showing, and requests to open a screen from outside the view tree (e.g. a notification tap).
@Observable
final class AppRouter {
    enum Tab: Hashable { case activities, transfers, settings }

    var selectedTab = Tab.activities
    /// Set to open Settings › Garmin; the Settings screen clears it once shown.
    var showGarminSettings = false
    /// Set to open Settings › Strava; the Settings screen clears it once shown.
    var showStravaSettings = false
    /// Set to open Settings › Auto-Sync; the Settings screen clears it once shown.
    var showAutoSyncSettings = false

    func openGarminSettings() {
        selectedTab = .settings
        showGarminSettings = true
    }

    func openStravaSettings() {
        selectedTab = .settings
        showStravaSettings = true
    }

    func openAutoSyncSettings() {
        selectedTab = .settings
        showAutoSyncSettings = true
    }
}

/// Routes notification taps into the app.
final class NotificationRouter: NSObject, UNUserNotificationCenterDelegate {
    private let router: AppRouter

    init(router: AppRouter) {
        self.router = router
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let route = response.notification.request.content.userInfo[KeyReminderScheduler.routeKey] as? String
        switch route {
        case KeyReminderScheduler.garminSettingsRoute: await MainActor.run { router.openGarminSettings() }
        case KeyReminderScheduler.stravaSettingsRoute: await MainActor.run { router.openStravaSettings() }
        default: break
        }
    }

    /// Show reminders even while the app is open.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
