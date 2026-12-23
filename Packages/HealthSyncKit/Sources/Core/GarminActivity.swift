import Foundation

/// A Garmin Activity's Summary, as listed by the Garmin Personal API.
/// Values are in the same base units as `WorkoutSummary`.
public struct GarminActivity: Codable, Sendable, Hashable, Identifiable {
    public var id: Int64
    /// The name the user (or Garmin) gave it, e.g. "Morning Ride". Kept on this device only.
    public var name: String
    /// Garmin's activity type, e.g. "road_biking" or "indoor_cycling".
    public var typeKey: String
    public var start: Date
    public var duration: TimeInterval
    public var distanceMeters: Double?
    public var activeEnergyKilocalories: Double?
    public var averageHeartRate: Double?
    public var maximumHeartRate: Double?
    public var averagePowerWatts: Double?
    public var maximumPowerWatts: Double?
    public var averageCadence: Double?

    public init(
        id: Int64,
        name: String,
        typeKey: String,
        start: Date,
        duration: TimeInterval,
        distanceMeters: Double? = nil,
        activeEnergyKilocalories: Double? = nil,
        averageHeartRate: Double? = nil,
        maximumHeartRate: Double? = nil,
        averagePowerWatts: Double? = nil,
        maximumPowerWatts: Double? = nil,
        averageCadence: Double? = nil
    ) {
        self.id = id
        self.name = name
        self.typeKey = typeKey
        self.start = start
        self.duration = duration
        self.distanceMeters = distanceMeters
        self.activeEnergyKilocalories = activeEnergyKilocalories
        self.averageHeartRate = averageHeartRate
        self.maximumHeartRate = maximumHeartRate
        self.averagePowerWatts = averagePowerWatts
        self.maximumPowerWatts = maximumPowerWatts
        self.averageCadence = averageCadence
    }

    public var end: Date { start.addingTimeInterval(duration) }
    /// The sync identifier of this Activity's Workout once imported: "garmin:<activity ID>".
    public var syncIdentifier: String { "garmin:\(id)" }
    public var kind: ActivityKind { ActivityKind(garminTypeKey: typeKey) }
    public var isIndoor: Bool {
        ["indoor", "virtual", "treadmill", "lap_swimming", "strength", "elliptical", "stair"].contains { typeKey.contains($0) }
    }
    /// Only cycling can be imported for now (docs/design.md › Activity types).
    public var isImportable: Bool { kind == .cycling }

    /// "indoor_cycling" → "Indoor Cycling", "road_biking" → "Road Cycling".
    public var typeName: String {
        typeKey
            .replacingOccurrences(of: "biking", with: "cycling")
            .split(separator: "_")
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
    }

    /// The Summary in the same shape as a Workout's, for the list and detail screens.
    public var summary: WorkoutSummary {
        WorkoutSummary(
            id: UUID(garminActivityID: id), kind: kind, typeName: typeName,
            start: start, end: end, isIndoor: isIndoor, source: .garmin,
            distanceMeters: distanceMeters, activeEnergyKilocalories: activeEnergyKilocalories,
            averageHeartRate: averageHeartRate, maximumHeartRate: maximumHeartRate,
            averagePowerWatts: averagePowerWatts, maximumPowerWatts: maximumPowerWatts,
            averageCadence: averageCadence, syncIdentifier: syncIdentifier
        )
    }
}

extension SourceApp {
    /// Stands for Garmin Connect itself (the Service) rather than an app writing to Apple Health,
    /// so Garmin Activities can share the list's Source filter.
    public static let garmin = SourceApp(bundleIdentifier: "io.atodd.healthsync.service.garmin", name: "Garmin")
}

extension ActivityKind {
    public init(garminTypeKey key: String) {
        let key = key.lowercased()
        if ["cycling", "biking", "bike", "virtual_ride", "cyclocross"].contains(where: key.contains) {
            self = .cycling
        } else if key.contains("running") {
            self = .running
        } else if key.contains("walking") {
            self = .walking
        } else if key.contains("hiking") {
            self = .hiking
        } else if key.contains("swimming") {
            self = .swimming
        } else if key.contains("rowing") {
            self = .rowing
        } else if ["paddl", "kayak", "canoe"].contains(where: key.contains) {
            self = .paddling
        } else if key.contains("strength") {
            self = .strength
        } else {
            self = .other
        }
    }
}

extension UUID {
    /// A stable UUID for a Garmin activity ID, so a Garmin Activity keeps its identity across Refreshes.
    public init(garminActivityID id: Int64) {
        let b = withUnsafeBytes(of: id.bigEndian) { Array($0) }
        // A fixed prefix marks these as Garmin-derived; the last 8 bytes are the activity ID.
        self = UUID(uuid: (0x67, 0x61, 0x72, 0x6D, 0x69, 0x6E, 0x40, 0x00, b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7]))
    }
}
