import Foundation

/// The kinds of Measurement HealthSync can chart.
/// Named `MeasurementKind` to avoid clashing with Foundation's `Measurement`.
public enum MeasurementKind: String, CaseIterable, Codable, Sendable, Hashable {
    case heartRate
    case power
    case cadence
    case speed
    case altitude

    public var displayName: String {
        switch self {
        case .heartRate: "Heart Rate"
        case .power: "Power"
        case .cadence: "Cadence"
        case .speed: "Speed"
        case .altitude: "Elevation"
        }
    }

    /// Unit of the stored values: bpm, W, rpm, m/s or m.
    public var baseUnitSymbol: String {
        switch self {
        case .heartRate: "bpm"
        case .power: "W"
        case .cadence: "rpm"
        case .speed: "m/s"
        case .altitude: "m"
        }
    }
}

public struct MeasurementSample: Codable, Sendable, Hashable {
    public var date: Date
    public var value: Double

    public init(date: Date, value: Double) {
        self.date = date
        self.value = value
    }
}

/// One Measurement of an Activity: its values over time, in base units.
public struct MeasurementSeries: Codable, Sendable, Hashable {
    public var kind: MeasurementKind
    public var samples: [MeasurementSample]

    public init(kind: MeasurementKind, samples: [MeasurementSample]) {
        self.kind = kind
        self.samples = samples.sorted { $0.date < $1.date }
    }

    public var isEmpty: Bool { samples.isEmpty }
    public var average: Double? {
        samples.isEmpty ? nil : samples.reduce(0) { $0 + $1.value } / Double(samples.count)
    }
    public var maximum: Double? { samples.map(\.value).max() }

    /// The sample nearest to `date`, used when the user drags across a chart.
    public func sample(nearest date: Date) -> MeasurementSample? {
        guard !samples.isEmpty else { return nil }
        // Binary search for the first sample at or after `date`.
        var low = 0, high = samples.count
        while low < high {
            let mid = (low + high) / 2
            if samples[mid].date < date { low = mid + 1 } else { high = mid }
        }
        let candidates = [low - 1, low].filter { samples.indices.contains($0) }
        return candidates
            .map { samples[$0] }
            .min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
    }
}

public struct RoutePoint: Codable, Sendable, Hashable {
    public var date: Date
    public var latitude: Double
    public var longitude: Double
    public var altitudeMeters: Double?

    public init(date: Date, latitude: Double, longitude: Double, altitudeMeters: Double? = nil) {
        self.date = date
        self.latitude = latitude
        self.longitude = longitude
        self.altitudeMeters = altitudeMeters
    }
}
