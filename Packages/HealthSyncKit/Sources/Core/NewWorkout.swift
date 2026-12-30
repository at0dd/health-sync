import Foundation

/// A Workout HealthSync is about to save to Apple Health.
public struct NewWorkout: Sendable, Hashable {
    public var kind: ActivityKind
    public var isIndoor: Bool
    public var start: Date
    public var end: Date
    public var distanceMeters: Double?
    public var activeEnergyKilocalories: Double?
    public var elevationGainMeters: Double?
    /// When the timer was stopped, oldest first. Apple Health leaves them out of the Workout's duration.
    public var pauses: [DateInterval]
    /// Oldest first; empty when there's only one.
    public var laps: [DateInterval]
    public var swim: SwimDetails?
    /// Heart rate, power, cadence and speed. Elevation goes in the route, as Apple Health keeps it there.
    public var measurements: [MeasurementSeries]
    public var route: [RoutePoint]
    /// `HKMetadataKeySyncIdentifier`, e.g. "garmin:123". Saving again with a higher `syncVersion` replaces the Workout.
    public var syncIdentifier: String
    public var syncVersion: Int
    /// Made by merging a Duplicate Group, rather than imported from one record.
    public var isMerge: Bool

    public init(
        kind: ActivityKind,
        isIndoor: Bool,
        start: Date,
        end: Date,
        distanceMeters: Double? = nil,
        activeEnergyKilocalories: Double? = nil,
        elevationGainMeters: Double? = nil,
        pauses: [DateInterval] = [],
        laps: [DateInterval] = [],
        swim: SwimDetails? = nil,
        measurements: [MeasurementSeries],
        route: [RoutePoint],
        syncIdentifier: String,
        syncVersion: Int = 1,
        isMerge: Bool = false
    ) {
        self.kind = kind
        self.isIndoor = isIndoor
        self.start = start
        self.end = end
        self.distanceMeters = distanceMeters
        self.activeEnergyKilocalories = activeEnergyKilocalories
        self.elevationGainMeters = elevationGainMeters
        self.pauses = Pauses.clipped(pauses, from: start, to: end)
        self.laps = Laps.clipped(laps, from: start, to: end)
        self.swim = kind == .swimming ? swim?.clipped(from: start, to: end) : nil
        self.measurements = measurements
        self.route = route
        self.syncIdentifier = syncIdentifier
        self.syncVersion = syncVersion
        self.isMerge = isMerge
    }
}
