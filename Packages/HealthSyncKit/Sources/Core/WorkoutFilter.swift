import Foundation

/// The user's filter on the Activities list. An empty set means "no restriction".
public struct WorkoutFilter: Codable, Sendable, Hashable {
    public var sourceBundleIdentifiers: Set<String>
    public var kinds: Set<ActivityKind>
    public var dateRange: DateInterval?

    public init(
        sourceBundleIdentifiers: Set<String> = [],
        kinds: Set<ActivityKind> = [],
        dateRange: DateInterval? = nil
    ) {
        self.sourceBundleIdentifiers = sourceBundleIdentifiers
        self.kinds = kinds
        self.dateRange = dateRange
    }

    public static let all = WorkoutFilter()

    public var isActive: Bool {
        !sourceBundleIdentifiers.isEmpty || !kinds.isEmpty || dateRange != nil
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
