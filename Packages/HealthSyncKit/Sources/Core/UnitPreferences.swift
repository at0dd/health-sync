import Foundation

/// The user's preferred display units, read from Apple Health so HealthSync matches the Health app.
public struct UnitPreferences: Sendable, Hashable {
    public enum Distance: Sendable, Hashable { case kilometers, miles }
    public enum Energy: Sendable, Hashable { case kilocalories, kilojoules }
    public enum Altitude: Sendable, Hashable { case meters, feet }

    public var distance: Distance
    public var energy: Energy
    public var altitude: Altitude

    public init(distance: Distance, energy: Energy, altitude: Altitude) {
        self.distance = distance
        self.energy = energy
        self.altitude = altitude
    }

    public static let metric = UnitPreferences(distance: .kilometers, energy: .kilocalories, altitude: .meters)

    public func distance(meters: Double) -> Measurement<UnitLength> {
        let value = Measurement(value: meters, unit: UnitLength.meters)
        return value.converted(to: distance == .kilometers ? .kilometers : .miles)
    }

    public func energy(kilocalories: Double) -> Measurement<UnitEnergy> {
        let value = Measurement(value: kilocalories, unit: UnitEnergy.kilocalories)
        return value.converted(to: energy == .kilocalories ? .kilocalories : .kilojoules)
    }

    public func altitude(meters: Double) -> Measurement<UnitLength> {
        let value = Measurement(value: meters, unit: UnitLength.meters)
        return value.converted(to: altitude == .meters ? .meters : .feet)
    }

    /// Speed follows the distance preference: km/h or mph.
    public func speed(metersPerSecond: Double) -> Measurement<UnitSpeed> {
        let value = Measurement(value: metersPerSecond, unit: UnitSpeed.metersPerSecond)
        return value.converted(to: distance == .kilometers ? .kilometersPerHour : .milesPerHour)
    }

    /// Converts a stored Measurement value to the value shown on a chart.
    public func displayValue(_ value: Double, for kind: MeasurementKind) -> Double {
        switch kind {
        case .heartRate, .power, .cadence: value
        case .speed: speed(metersPerSecond: value).value
        case .altitude: altitude(meters: value).value
        }
    }

    public func displayUnitSymbol(for kind: MeasurementKind) -> String {
        switch kind {
        case .heartRate, .power, .cadence: kind.baseUnitSymbol
        case .speed: distance == .kilometers ? "km/h" : "mph"
        case .altitude: altitude == .meters ? "m" : "ft"
        }
    }
}
