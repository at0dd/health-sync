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
