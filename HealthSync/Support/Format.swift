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

    /// "5:32 /km", or "–" when it's too slow to have a pace.
    static func pace(metersPerSecond: Double, activity: ActivityKind, units: UnitPreferences) -> String {
        guard let pace = paceTime(metersPerSecond: metersPerSecond, activity: activity, units: units) else { return "–" }
        return "\(pace) \(units.paceUnitSymbol(for: activity))"
    }

    /// Pace without its unit, for chart axes.
    static func paceTime(metersPerSecond: Double, activity: ActivityKind, units: UnitPreferences) -> String? {
        units.paceSeconds(metersPerSecond: metersPerSecond, for: activity).map { duration($0.rounded()) }
    }

    /// Average speed over the time spent moving, as pace for the activity types that use it; `nil` without a distance.
    static func averageSpeed(_ summary: WorkoutSummary, units: UnitPreferences) -> String? {
        guard let meters = summary.distanceMeters, meters > 0, summary.activeDuration > 0 else { return nil }
        let speed = meters / summary.activeDuration
        return summary.kind.showsPace ? pace(metersPerSecond: speed, activity: summary.kind, units: units)
            : self.speed(metersPerSecond: speed, units: units)
    }

    static func cadence(_ value: Double, activity: ActivityKind) -> String { "\(Int(value.rounded())) \(activity.cadenceUnitSymbol)" }

    /// A swim's figures, each with its title. In open water there's only the stroke count.
    static let swimFigures: [(title: String, value: (SwimDetails) -> String?)] = [
        ("Pool Length", { $0.poolLengthMeters.map { poolLength(meters: $0) } }),
        ("Lengths", { $0.lengths.isEmpty ? nil : "\($0.lengths.count)" }),
        ("Strokes", { $0.strokes.map { $0.formatted() } }),
        ("Main Stroke", { $0.mainStroke?.displayName }),
        ("Avg SWOLF", { $0.averageSWOLF.map { "\(Int($0.rounded()))" } }),
    ]

    /// "25 m" or "25 yd", whichever the pool was built to.
    static func poolLength(meters: Double) -> String {
        let size = SwimDetails.poolSize(meters: meters)
        return "\(size.value.formatted(.number.precision(.fractionLength(0...2)))) \(size.isYards ? "yd" : "m")"
    }

    /// "Pace" for speed in the activity types that use it.
    static func title(_ kind: MeasurementKind, activity: ActivityKind) -> String {
        kind == .speed && activity.showsPace ? "Pace" : kind.displayName
    }

    static func value(_ value: Double, kind: MeasurementKind, activity: ActivityKind, units: UnitPreferences) -> String {
        if kind == .speed, activity.showsPace { return pace(metersPerSecond: value, activity: activity, units: units) }
        if kind == .cadence { return cadence(value, activity: activity) }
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
