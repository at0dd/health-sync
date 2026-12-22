import Foundation

/// One record of an Activity in one Service: a Workout in Apple Health or a Garmin Activity.
public enum ActivityRecord: Sendable, Hashable, Identifiable {
    case workout(WorkoutSummary)
    case garmin(GarminActivity)

    public var id: String {
        switch self {
        case .workout(let workout): "health:\(workout.id.uuidString)"
        case .garmin(let activity): "garmin:\(activity.id)"
        }
    }

    public var summary: WorkoutSummary {
        switch self {
        case .workout(let workout): workout
        case .garmin(let activity): activity.summary
        }
    }

    public var service: Service {
        switch self {
        case .workout: .appleHealth
        case .garmin: .garmin
        }
    }
}

/// Where a record lives. Strava joins in M3.
public enum Service: String, CaseIterable, Codable, Sendable, Hashable {
    case appleHealth
    case garmin

    public var displayName: String {
        switch self {
        case .appleHealth: "Apple Health"
        case .garmin: "Garmin"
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
    public var start: Date { records.map(\.summary.start).min()! }

    /// The Garmin name when there is one ("Morning Ride"), otherwise the type ("Indoor Cycling").
    public var name: String {
        garminActivities.first.map(\.name).flatMap { $0.isEmpty ? nil : $0 } ?? summary.typeName
    }

    public var workouts: [WorkoutSummary] {
        records.compactMap { if case .workout(let workout) = $0 { workout } else { nil } }
    }

    public var garminActivities: [GarminActivity] {
        records.compactMap { if case .garmin(let activity) = $0 { activity } else { nil } }
    }

    /// Each Service holding a copy, in a fixed order.
    public var services: [Service] {
        let present = Set(records.map(\.service))
        return Service.allCases.filter(present.contains)
    }

    /// More than one Workout in Apple Health for the same Activity: one should be merged or deleted.
    /// (One Workout plus the Garmin Activity it came from is normal, not a duplicate.)
    public var hasDuplicateWorkouts: Bool { workouts.count > 1 }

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
    /// then Workouts with power, then heart rate, then the longest.
    static func isPreferred(_ a: ActivityRecord, _ b: ActivityRecord) -> Bool {
        func rank(_ record: ActivityRecord) -> (Int, Int, Int, TimeInterval, String) {
            let summary = record.summary
            return (
                record.service == .garmin ? 0 : 1,
                summary.averagePowerWatts == nil ? 1 : 0,
                summary.averageHeartRate == nil ? 1 : 0,
                -summary.duration,
                record.id
            )
        }
        return rank(a) < rank(b)
    }
}
