import Foundation

/// The Source App that saved a Workout into Apple Health.
public struct SourceApp: Codable, Sendable, Hashable, Identifiable {
    public var bundleIdentifier: String
    public var name: String

    public var id: String { bundleIdentifier }

    public init(bundleIdentifier: String, name: String) {
        self.bundleIdentifier = bundleIdentifier
        self.name = name
    }
}

extension SourceApp {
    /// HealthSync itself, as the Source App of the Workouts it imports.
    public static let healthSync = SourceApp(bundleIdentifier: "io.atodd.healthsync", name: "HealthSync")
}

/// A Workout's Summary: headline figures without its Measurements.
/// Values are stored in SI-style base units (metres, seconds, kilocalories, bpm, watts, rpm);
/// conversion to the user's preferred units happens only for display.
public struct WorkoutSummary: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var kind: ActivityKind
    /// Human-readable name of the exact activity type, e.g. "Indoor Cycling".
    public var typeName: String
    public var start: Date
    public var end: Date
    public var isIndoor: Bool
    public var source: SourceApp
    public var distanceMeters: Double?
    public var activeEnergyKilocalories: Double?
    public var averageHeartRate: Double?
    public var maximumHeartRate: Double?
    public var averagePowerWatts: Double?
    public var maximumPowerWatts: Double?
    /// In the activity type's unit: steps, strokes or revolutions a minute (`ActivityKind.cadenceUnitSymbol`).
    public var averageCadence: Double?
    /// Time the timer was stopped between `start` and `end`, when known.
    public var pausedDuration: TimeInterval?
    /// Total climb.
    public var elevationGainMeters: Double?
    /// Apple Health's `HKMetadataKeySyncIdentifier`: "garmin:<activity ID>" on Workouts HealthSync imported,
    /// and on a Garmin Activity's own Summary, so the two are always recognised as the same Activity.
    public var syncIdentifier: String?
    /// A Workout HealthSync saved by merging a Duplicate Group.
    public var isMerge: Bool

    public init(
        id: UUID,
        kind: ActivityKind,
        typeName: String,
        start: Date,
        end: Date,
        isIndoor: Bool = false,
        source: SourceApp,
        distanceMeters: Double? = nil,
        activeEnergyKilocalories: Double? = nil,
        averageHeartRate: Double? = nil,
        maximumHeartRate: Double? = nil,
        averagePowerWatts: Double? = nil,
        maximumPowerWatts: Double? = nil,
        averageCadence: Double? = nil,
        pausedDuration: TimeInterval? = nil,
        elevationGainMeters: Double? = nil,
        syncIdentifier: String? = nil,
        isMerge: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.typeName = typeName
        self.start = start
        self.end = end
        self.isIndoor = isIndoor
        self.source = source
        self.distanceMeters = distanceMeters
        self.activeEnergyKilocalories = activeEnergyKilocalories
        self.averageHeartRate = averageHeartRate
        self.maximumHeartRate = maximumHeartRate
        self.averagePowerWatts = averagePowerWatts
        self.maximumPowerWatts = maximumPowerWatts
        self.averageCadence = averageCadence
        self.pausedDuration = pausedDuration
        self.elevationGainMeters = elevationGainMeters
        self.syncIdentifier = syncIdentifier
        self.isMerge = isMerge
    }

    /// Time spent moving or exercising: what's shown as the duration, and what average speed and pace use.
    public var activeDuration: TimeInterval { max(duration - (pausedDuration ?? 0), 0) }

    /// From start to end, pauses included. Duplicate Groups compare this.
    public var duration: TimeInterval { end.timeIntervalSince(start) }
}
