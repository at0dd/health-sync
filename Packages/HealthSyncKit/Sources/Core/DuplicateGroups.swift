import Foundation

public enum DuplicateGroups {
    /// Most a duplicate's start can differ from the other record's and still count, however short both are.
    public static let startTolerance: TimeInterval = 120
    /// Share of the shorter record's time that must overlap the other.
    public static let minimumOverlap = 0.5
    /// Share of the longer record's time that must overlap when one record's type is unknown (Other).
    public static let genericOverlap = 0.9

    /// Whether two records are the same Activity: the same broad type, with at least 50% time overlap
    /// (of the shorter one) or starts within 2 minutes. See GLOSSARY.md › Duplicate Group.
    /// Records with the same sync identifier (a Garmin Activity and the Workout imported from it) always match.
    /// A record of type Other, such as Strava's "Workout" for an activity it copied from Apple Health without
    /// its type, matches any type, but only as a near-identical copy: starts within 2 minutes and 90% of
    /// the longer one's time overlapping.
    public static func isSameActivity(_ a: WorkoutSummary, _ b: WorkoutSummary) -> Bool {
        if let id = a.syncIdentifier, id == b.syncIdentifier { return true }
        if a.kind != b.kind {
            guard a.kind == .other || b.kind == .other else { return false }
            let overlap = min(a.end, b.end).timeIntervalSince(max(a.start, b.start))
            let longer = max(a.duration, b.duration)
            return abs(a.start.timeIntervalSince(b.start)) <= startTolerance && longer > 0 && overlap >= longer * genericOverlap
        }
        if abs(a.start.timeIntervalSince(b.start)) <= startTolerance { return true }
        let overlap = min(a.end, b.end).timeIntervalSince(max(a.start, b.start))
        let shorter = min(a.duration, b.duration)
        return shorter > 0 && overlap >= shorter * minimumOverlap
    }

    /// Combines records from every Service into Activities, newest first.
    /// Matching is transitive: if A matches B and B matches C, all three are one Activity.
    public static func activities(from records: [ActivityRecord]) -> [Activity] {
        let sorted = records.sorted { $0.summary.start < $1.summary.start }
        let summaries = sorted.map(\.summary)
        var parent = Array(sorted.indices)
        func root(_ i: Int) -> Int {
            var i = i
            while parent[i] != i {
                parent[i] = parent[parent[i]]
                i = parent[i]
            }
            return i
        }

        // Records sharing a sync identifier are joined whatever their times.
        var firstWithIdentifier: [String: Int] = [:]
        for i in sorted.indices {
            guard let id = summaries[i].syncIdentifier else { continue }
            if let first = firstWithIdentifier[id] {
                parent[root(i)] = root(first)
            } else {
                firstWithIdentifier[id] = i
            }
        }

        for i in sorted.indices {
            // Sorted by start, so only records starting before this one ends (plus the tolerance) can match.
            let latestStart = max(summaries[i].end, summaries[i].start.addingTimeInterval(startTolerance))
            var j = i + 1
            while j < sorted.count, summaries[j].start <= latestStart {
                if isSameActivity(summaries[i], summaries[j]) {
                    parent[root(j)] = root(i)
                }
                j += 1
            }
        }

        let groups = Dictionary(grouping: sorted.indices, by: root)
        return groups.values
            .map { Activity(records: $0.map { sorted[$0] }) }
            .sorted { ($0.start, $0.id) > ($1.start, $1.id) }
    }
}
