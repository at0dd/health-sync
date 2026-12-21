import Core
import Foundation

enum Format {
    static func duration(_ seconds: TimeInterval) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: seconds >= 3_600 ? .hourMinuteSecond : .minuteSecond))
    }

    static func distance(meters: Double, units: UnitPreferences) -> String {
        units.distance(meters: meters).formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(2))))
    }

    static func energy(kilocalories: Double, units: UnitPreferences) -> String {
        units.energy(kilocalories: kilocalories).formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0))))
    }

    static func speed(metersPerSecond: Double, units: UnitPreferences) -> String {
        units.speed(metersPerSecond: metersPerSecond).formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(1))))
    }

    static func value(_ value: Double, kind: MeasurementKind, units: UnitPreferences) -> String {
        let display = units.displayValue(value, for: kind)
        let digits = kind == .speed ? 1 : 0
        return "\(display.formatted(.number.precision(.fractionLength(digits)))) \(units.displayUnitSymbol(for: kind))"
    }
}

extension Format {
    /// "Today", "Yesterday" or the weekday for the past week; otherwise a short date,
    /// with the year only when it isn't this year.
    static func relativeDay(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        if calendar.isDateInToday(date) { return String(localized: "Today") }
        if calendar.isDateInYesterday(date) { return String(localized: "Yesterday") }
        let startOfToday = calendar.startOfDay(for: now)
        if let weekAgo = calendar.date(byAdding: .day, value: -6, to: startOfToday), date >= weekAgo, date < now {
            return date.formatted(.dateTime.weekday(.wide))
        }
        if calendar.isDate(date, equalTo: now, toGranularity: .year) {
            return date.formatted(.dateTime.month(.abbreviated).day())
        }
        return date.formatted(.dateTime.month(.abbreviated).day().year())
    }
}
