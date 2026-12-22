import Core
import Foundation
import Testing

@Suite struct KeyExpiryTests {
    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Chicago")!
        return calendar
    }

    func date(_ month: Int, _ day: Int, hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2027, month: month, day: day, hour: hour))!
    }

    @Test func statusMovesFromValidToExpiringToExpired() {
        let expiry = KeyExpiry(expiresOn: date(1, 31), leadTime: .oneWeek)
        #expect(expiry.status(now: date(1, 1), calendar: calendar) == .valid(daysLeft: 30))
        #expect(expiry.status(now: date(1, 24), calendar: calendar) == .expiringSoon(daysLeft: 7))
        #expect(expiry.status(now: date(1, 30), calendar: calendar) == .expiringSoon(daysLeft: 1))
        #expect(expiry.status(now: date(1, 31), calendar: calendar) == .expired)
        #expect(expiry.status(now: date(2, 5), calendar: calendar) == .expired)
    }

    @Test func remindsAtLeadTimeAndDayBeforeAtNine() {
        let expiry = KeyExpiry(expiresOn: date(1, 31), leadTime: .twoWeeks)
        let reminders = expiry.reminderDates(now: date(1, 1), calendar: calendar)
        #expect(reminders == [date(1, 17, hour: 9), date(1, 30, hour: 9)])
    }

    @Test func oneDayLeadTimeGivesOneReminder() {
        let expiry = KeyExpiry(expiresOn: date(1, 31), leadTime: .oneDay)
        #expect(expiry.reminderDates(now: date(1, 1), calendar: calendar) == [date(1, 30, hour: 9)])
    }

    @Test func pastRemindersAreDropped() {
        let expiry = KeyExpiry(expiresOn: date(1, 31), leadTime: .oneWeek)
        #expect(expiry.reminderDates(now: date(1, 25), calendar: calendar) == [date(1, 30, hour: 9)])
        #expect(expiry.reminderDates(now: date(1, 30, hour: 10), calendar: calendar).isEmpty)
    }

    @Test func suggestsOneYearAhead() {
        #expect(KeyExpiry.suggestedDate(now: date(3, 5), calendar: calendar)
                == calendar.date(from: DateComponents(year: 2028, month: 3, day: 5))!)
    }
}
