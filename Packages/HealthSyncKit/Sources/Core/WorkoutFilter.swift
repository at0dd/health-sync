import Foundation

/// The user's filter on the Activities list. An empty set means "no restriction".
public struct WorkoutFilter: Codable, Sendable, Hashable {
    public var sourceBundleIdentifiers: Set<String>
    public var kinds: Set<ActivityKind>
    public var dateRange: DateInterval?
    /// Only Activities missing from any of these: Apple Health (no Workout) or Strava. Applied to whole
    /// Activities, after records are grouped.
    public var missingFrom: Set<Service>

    public init(
        sourceBundleIdentifiers: Set<String> = [],
        kinds: Set<ActivityKind> = [],
        dateRange: DateInterval? = nil,
        missingFrom: Set<Service> = []
    ) {
        self.sourceBundleIdentifiers = sourceBundleIdentifiers
        self.kinds = kinds
        self.dateRange = dateRange
        self.missingFrom = missingFrom
    }

    public static let all = WorkoutFilter()

    public var isActive: Bool {
        !sourceBundleIdentifiers.isEmpty || !kinds.isEmpty || dateRange != nil || !missingFrom.isEmpty
    }

    /// Whether a whole Activity passes the Source and missing-copy parts of the filter, which can't be
    /// checked one record at a time: a row filtered to Garmin still shows its other copies.
    public func matches(_ activity: Activity) -> Bool {
        if !sourceBundleIdentifiers.isEmpty,
           !activity.records.contains(where: { sourceBundleIdentifiers.contains($0.summary.source.bundleIdentifier) }) {
            return false
        }
        if !missingFrom.isEmpty, !missingFrom.contains(where: { !activity.has($0) }) {
            return false
        }
        return true
    }

    public func matches(_ workout: WorkoutSummary) -> Bool {
        if !sourceBundleIdentifiers.isEmpty,
           !sourceBundleIdentifiers.contains(workout.source.bundleIdentifier) {
            return false
        }
        if !kinds.isEmpty, !kinds.contains(workout.kind) {
            return false
        }
        if let dateRange, !dateRange.contains(workout.start) {
            return false
        }
        return true
    }
}
