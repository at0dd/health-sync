import Foundation
import UserNotifications

/// Local notifications about the Garmin key. Local notifications need no paid developer account.
nonisolated struct KeyReminderScheduler: Sendable {
    /// Notifications carry this so tapping one opens Settings › Garmin.
    static let routeKey = "route"
    static let garminSettingsRoute = "garmin-settings"
    static let stravaSettingsRoute = "strava-settings"

    private static let expiryPrefix = "garmin-key-expiry-"
    private static let rejectedID = "garmin-key-rejected"
    private static let stravaRevokedID = "strava-revoked"

    private var center: UNUserNotificationCenter { .current() }

    /// Asks once; the system remembers the answer. Declining only loses the notifications:
    /// the warnings in Settings and on the Transfers tab still show.
    func requestPermission() async {
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
    }

    func scheduleExpiryReminders(at dates: [Date], expiresOn: Date) async {
        for (index, date) in dates.enumerated() {
            let content = UNMutableNotificationContent()
            content.title = "Garmin key expires soon"
            content.body = "Your Garmin key expires on \(expiresOn.formatted(date: .long, time: .omitted)). Create a new key in Garmin Connect and add it to HealthSync."
            content.sound = .default
            content.userInfo = [Self.routeKey: Self.garminSettingsRoute]
            let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            try? await center.add(UNNotificationRequest(identifier: "\(Self.expiryPrefix)\(index)", content: content, trigger: trigger))
        }
    }

    func cancelExpiryReminders() async {
        let pending = await center.pendingNotificationRequests()
        let ids = pending.map(\.identifier).filter { $0.hasPrefix(Self.expiryPrefix) }
        center.removePendingNotificationRequests(withIdentifiers: ids)
    }

    func notifyKeyRejected() async {
        let content = UNMutableNotificationContent()
        content.title = "Garmin key expired"
        content.body = "Garmin no longer accepts your key. Tap to replace it."
        content.sound = .default
        content.userInfo = [Self.routeKey: Self.garminSettingsRoute]
        try? await center.add(UNNotificationRequest(identifier: Self.rejectedID, content: content, trigger: nil))
    }

    func notifyStravaRevoked() async {
        let content = UNMutableNotificationContent()
        content.title = "Strava disconnected"
        content.body = "Strava no longer allows HealthSync access. Tap to connect again."
        content.sound = .default
        content.userInfo = [Self.routeKey: Self.stravaSettingsRoute]
        try? await center.add(UNNotificationRequest(identifier: Self.stravaRevokedID, content: content, trigger: nil))
    }

    func cancelStravaRevokedNotice() async {
        center.removePendingNotificationRequests(withIdentifiers: [Self.stravaRevokedID])
        center.removeDeliveredNotifications(withIdentifiers: [Self.stravaRevokedID])
    }

    func cancelRejectedNotice() async {
        center.removePendingNotificationRequests(withIdentifiers: [Self.rejectedID])
        center.removeDeliveredNotifications(withIdentifiers: [Self.rejectedID])
    }
}
