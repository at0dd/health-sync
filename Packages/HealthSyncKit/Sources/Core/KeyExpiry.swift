import Foundation

/// How long before a Garmin key expires the user wants to be reminded.
public enum ReminderLeadTime: Int, CaseIterable, Codable, Sendable, Hashable {
    case oneDay = 1
    case threeDays = 3
    case oneWeek = 7
    case twoWeeks = 14

    public static let `default` = ReminderLeadTime.oneWeek

    public var days: Int { rawValue }

    public var displayName: String {
        switch self {
        case .oneDay: "1 day before"
        case .threeDays: "3 days before"
        case .oneWeek: "1 week before"
        case .twoWeeks: "2 weeks before"
        }
    }
}

/// The Garmin Personal API never reveals when a key expires, so the user enters the date.
/// This works out the key's state and when to remind the user.
public struct KeyExpiry: Codable, Sendable, Hashable {
    /// The day the key stops working, as entered by the user.
    public var expiresOn: Date
    public var leadTime: ReminderLeadTime

    public init(expiresOn: Date, leadTime: ReminderLeadTime = .default) {
        self.expiresOn = expiresOn
        self.leadTime = leadTime
    }

    public enum Status: Sendable, Hashable {
        case valid(daysLeft: Int)
        /// Inside the reminder window: the app warns in Settings and on the Transfers tab.
        case expiringSoon(daysLeft: Int)
        case expired
    }

    /// Whole calendar days from `now` until the expiry day.
    public func daysLeft(now: Date, calendar: Calendar = .current) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: expiresOn)).day ?? 0
    }

    public func status(now: Date, calendar: Calendar = .current) -> Status {
        let days = daysLeft(now: now, calendar: calendar)
        if days <= 0 { return .expired }
        if days <= leadTime.days { return .expiringSoon(daysLeft: days) }
        return .valid(daysLeft: days)
    }

    /// When to notify: `leadTime` before expiry, and the day before. Both at `hour` local time,
    /// skipping any already in the past and never notifying twice on the same day.
    public func reminderDates(now: Date, hour: Int = 9, calendar: Calendar = .current) -> [Date] {
        let expiryDay = calendar.startOfDay(for: expiresOn)
        let offsets = Set([leadTime.days, 1])
        return offsets
            .compactMap { calendar.date(byAdding: .day, value: -$0, to: expiryDay) }
            .compactMap { calendar.date(bySettingHour: hour, minute: 0, second: 0, of: $0) }
            .filter { $0 > now }
            .sorted()
    }

    /// The expiry date the key sheet suggests: a year from today, Garmin's longest option.
    public static func suggestedDate(now: Date, calendar: Calendar = .current) -> Date {
        calendar.date(byAdding: .year, value: 1, to: calendar.startOfDay(for: now)) ?? now
    }
}
