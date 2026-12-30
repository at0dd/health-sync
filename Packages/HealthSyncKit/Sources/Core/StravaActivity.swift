import Foundation

/// A Strava Activity's Summary, as listed by Strava's API. Values are in the same base units as
/// `WorkoutSummary`. Strava data may only be shown to the athlete it belongs to.
public struct StravaActivity: Codable, Sendable, Hashable, Identifiable, IndexedActivity {
    public var id: Int64
    /// The name the athlete gave it, e.g. "Morning Ride". Kept on this device only.
    public var name: String
    /// Strava's sport type, e.g. "Ride", "GravelRide" or "VirtualRide".
    public var sportType: String
    public var start: Date
    /// Elapsed time, matching Apple Health's and Garmin's start-to-end durations.
    public var duration: TimeInterval
    /// Strava's indoor-trainer flag.
    public var isTrainer: Bool
    public var distanceMeters: Double?
    public var averageHeartRate: Double?
    public var maximumHeartRate: Double?
    public var averagePowerWatts: Double?
    public var maximumPowerWatts: Double?
    public var averageCadence: Double?
    /// Elapsed time minus Strava's moving time.
    public var pausedDuration: TimeInterval?
    public var elevationGainMeters: Double?

    public init(
        id: Int64,
        name: String,
        sportType: String,
        start: Date,
        duration: TimeInterval,
        isTrainer: Bool = false,
        distanceMeters: Double? = nil,
        averageHeartRate: Double? = nil,
        maximumHeartRate: Double? = nil,
        averagePowerWatts: Double? = nil,
        maximumPowerWatts: Double? = nil,
        averageCadence: Double? = nil,
        pausedDuration: TimeInterval? = nil,
        elevationGainMeters: Double? = nil
    ) {
        self.id = id
        self.name = name
        self.sportType = sportType
        self.start = start
        self.duration = duration
        self.isTrainer = isTrainer
        self.distanceMeters = distanceMeters
        self.averageHeartRate = averageHeartRate
        self.maximumHeartRate = maximumHeartRate
        self.averagePowerWatts = averagePowerWatts
        self.maximumPowerWatts = maximumPowerWatts
        self.averageCadence = averageCadence
        self.pausedDuration = pausedDuration
        self.elevationGainMeters = elevationGainMeters
    }

    public var end: Date { start.addingTimeInterval(duration) }
    /// The sync identifier of this Activity's Workout once imported: "strava:<activity ID>".
    public var syncIdentifier: String { "strava:\(id)" }
    public var kind: ActivityKind { ActivityKind(stravaSportType: sportType) }
    public var isIndoor: Bool {
        isTrainer || sportType.hasPrefix("Virtual") || kind.isUsuallyIndoor
    }
    /// Every named type can be imported (docs/design.md › Activity types).
    public var isImportable: Bool { kind.isImportable }

    /// "VirtualRide" → "Virtual Ride", "MountainBikeRide" → "Mountain Bike Ride".
    public var typeName: String {
        if kind == .hiit { return kind.displayName }
        var words: [String] = []
        for character in sportType {
            if character.isUppercase || words.isEmpty { words.append(String(character)) } else { words[words.count - 1].append(character) }
        }
        return words.joined(separator: " ")
    }

    /// The Summary in the same shape as a Workout's, for the list and detail screens.
    public var summary: WorkoutSummary {
        WorkoutSummary(
            id: UUID(stravaActivityID: id), kind: kind, typeName: typeName,
            start: start, end: end, isIndoor: isIndoor, source: .strava,
            distanceMeters: distanceMeters,
            averageHeartRate: averageHeartRate, maximumHeartRate: maximumHeartRate,
            averagePowerWatts: averagePowerWatts, maximumPowerWatts: maximumPowerWatts,
            averageCadence: averageCadence, pausedDuration: pausedDuration,
            elevationGainMeters: elevationGainMeters, syncIdentifier: syncIdentifier
        )
    }
}

extension SourceApp {
    /// Stands for Strava itself (the Service), so Strava Activities can share the list's Source filter.
    public static let strava = SourceApp(bundleIdentifier: "io.atodd.healthsync.service.strava", name: "Strava")
}

extension ActivityKind {
    public init(stravaSportType type: String) {
        switch type {
        case "Ride", "MountainBikeRide", "GravelRide", "EBikeRide", "EMountainBikeRide", "VirtualRide", "Velomobile", "Handcycle":
            self = .cycling
        case "Run", "TrailRun", "VirtualRun":
            self = .running
        case "Walk":
            self = .walking
        case "Hike":
            self = .hiking
        case "Swim":
            self = .swimming
        case "Rowing", "VirtualRow":
            self = .rowing
        case "StandUpPaddling", "Kayaking", "Canoeing":
            self = .paddling
        case "WeightTraining":
            self = .strength
        case "Yoga":
            self = .yoga
        case "HighIntensityIntervalTraining":
            self = .hiit
        case "Elliptical":
            self = .elliptical
        case "StairStepper":
            self = .stairClimbing
        case "Pilates":
            self = .pilates
        case "NordicSki":
            self = .crossCountrySkiing
        case "AlpineSki", "BackcountrySki":
            self = .downhillSkiing
        case "Snowboard":
            self = .snowboarding
        case "Tennis":
            self = .tennis
        case "Pickleball":
            self = .pickleball
        case "Golf":
            self = .golf
        case "RockClimbing":
            self = .climbing
        case "Soccer":
            self = .soccer
        default:
            self = .other
        }
    }
}

extension UUID {
    /// A stable UUID for a Strava activity ID, so a Strava Activity keeps its identity across Refreshes.
    public init(stravaActivityID id: Int64) {
        let b = withUnsafeBytes(of: id.bigEndian) { Array($0) }
        // A fixed prefix ("strava@") marks these as Strava-derived; the last 8 bytes are the activity ID.
        self = UUID(uuid: (0x73, 0x74, 0x72, 0x61, 0x76, 0x61, 0x40, 0x00, b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7]))
    }
}
