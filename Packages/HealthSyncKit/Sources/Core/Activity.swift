import Foundation

/// One record of an Activity in one Service: a Workout in Apple Health, a Garmin Activity or a Strava Activity.
public enum ActivityRecord: Sendable, Hashable, Identifiable {
    case workout(WorkoutSummary)
    case garmin(GarminActivity)
    case strava(StravaActivity)

    public var id: String {
        switch self {
        case .workout(let workout): "health:\(workout.id.uuidString)"
        case .garmin(let activity): "garmin:\(activity.id)"
        case .strava(let activity): "strava:\(activity.id)"
        }
    }

    public var summary: WorkoutSummary {
        switch self {
        case .workout(let workout): workout
        case .garmin(let activity): activity.summary
        case .strava(let activity): activity.summary
        }
    }

    public var service: Service {
        switch self {
        case .workout: .appleHealth
        case .garmin: .garmin
        case .strava: .strava
        }
    }
}

/// Where a record lives.
public enum Service: String, CaseIterable, Codable, Sendable, Hashable, Identifiable {
    case appleHealth
    case garmin
    case strava

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .appleHealth: "Apple Health"
        case .garmin: "Garmin"
        case .strava: "Strava"
        }
    }
}

/// One row of the Activities list: every record judged to be the same Activity (a Duplicate Group),
/// or a single record. Records are ordered best first, so the first one is shown.
public struct Activity: Sendable, Hashable, Identifiable {
    public var records: [ActivityRecord]

    public init(records: [ActivityRecord]) {
        precondition(!records.isEmpty, "An Activity has at least one record")
        self.records = records.sorted(by: Self.isPreferred)
    }

    /// The smallest record id: the same on every grouping of the same records.
    public var id: String { records.map(\.id).min()! }
    public var primary: ActivityRecord { records[0] }
    public var summary: WorkoutSummary { primary.summary }

    /// Whether a Service has a copy: a Workout for Apple Health, an Activity for Garmin or Strava.
    public func has(_ service: Service) -> Bool {
        switch service {
        case .appleHealth: !workouts.isEmpty
        case .garmin: !garminActivities.isEmpty
        case .strava: !stravaActivities.isEmpty
        }
    }
    public var start: Date { records.map(\.summary.start).min()! }

    /// The Garmin or Strava name when there is one ("Morning Ride"), otherwise the type ("Indoor Cycling").
    public var name: String {
        let names = garminActivities.map(\.name) + stravaActivities.map(\.name)
        return names.first { !$0.isEmpty } ?? summary.typeName
    }

    public var workouts: [WorkoutSummary] {
        records.compactMap { if case .workout(let workout) = $0 { workout } else { nil } }
    }

    public var garminActivities: [GarminActivity] {
        records.compactMap { if case .garmin(let activity) = $0 { activity } else { nil } }
    }

    public var stravaActivities: [StravaActivity] {
        records.compactMap { if case .strava(let activity) = $0 { activity } else { nil } }
    }

    /// Each Service holding a copy, in a fixed order.
    public var services: [Service] {
        let present = Set(records.map(\.service))
        return Service.allCases.filter(present.contains)
    }

    /// Workouts other apps saved. HealthSync can't change or delete these.
    public var otherAppsWorkouts: [WorkoutSummary] { workouts.filter { $0.source != .healthSync } }

    /// The Workout HealthSync saved by merging this group, if it has been merged.
    public var mergedWorkout: WorkoutSummary? { workouts.first(where: \.isMerge) }

    /// Apple Health holds more than one copy of this Activity and it hasn't been merged yet.
    /// One Workout plus the Garmin Activity it came from is normal, not a duplicate; the Garmin
    /// Activity and HealthSync's import of it count as one copy.
    public var needsMerge: Bool {
        guard mergedWorkout == nil else { return false }
        let hasGarminCopy = !garminActivities.isEmpty || workouts.contains { $0.source == .healthSync }
        return otherAppsWorkouts.count + (hasGarminCopy ? 1 : 0) >= 2
    }

    /// Merged, but other apps' Workouts it replaced are still in Apple Health, waiting to be deleted by hand.
    public var awaitsCleanup: Bool { mergedWorkout != nil && !otherAppsWorkouts.isEmpty }

    /// Kept for the list badge: the Activity needs merging.
    public var hasDuplicateWorkouts: Bool { needsMerge }

    /// A Workout that can draw a route without downloading anything, if there is one.
    public var routeWorkout: WorkoutSummary? {
        workouts.first { !$0.isIndoor }
    }

    /// Case- and accent-insensitive match on the name, type and Source Apps.
    public func matches(search: String) -> Bool {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return true }
        let fields = [name, summary.typeName] + records.map(\.summary.source.name)
        return fields.contains { $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    /// Garmin Activities first (the FIT file is the richest record, and Merge Priority puts it first),
    /// then Workouts, then Strava (rebuilt from streams, and last in Merge Priority); within each,
    /// those with power, then heart rate, then the longest.
    static func isPreferred(_ a: ActivityRecord, _ b: ActivityRecord) -> Bool {
        func rank(_ record: ActivityRecord) -> (Int, Int, Int, TimeInterval, String) {
            let summary = record.summary
            return (
                serviceRank(record.service),
                summary.averagePowerWatts == nil ? 1 : 0,
                summary.averageHeartRate == nil ? 1 : 0,
                -summary.duration,
                record.id
            )
        }
        return rank(a) < rank(b)
    }

    private static func serviceRank(_ service: Service) -> Int {
        switch service {
        case .garmin: 0
        case .appleHealth: 1
        case .strava: 2
        }
    }
}
