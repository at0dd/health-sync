import Foundation

/// What an Import from Garmin would do, for the user to approve (GLOSSARY.md › Preview).
/// Each Garmin Activity in the range lands in exactly one section, newest first.
public struct ImportPreview: Sendable, Hashable {
    public enum SkipReason: Sendable, Hashable {
        /// HealthSync already imported it.
        case alreadyImported
        /// It's waiting in the Import queue.
        case alreadyQueued
        /// HealthSync already merged it with the other copies in Apple Health.
        case alreadyMerged
        /// HealthSync has no matching type for it (`ActivityKind.other`).
        case typeNotSupported(typeName: String)

        public var message: String {
            switch self {
            case .alreadyImported: "Already imported"
            case .alreadyQueued: "Already waiting to import"
            case .alreadyMerged: "Already merged"
            case .typeNotSupported(let typeName): "\(typeName) can't be imported yet"
            }
        }
    }

    public struct Duplicate: Sendable, Hashable, Identifiable {
        public var activity: GarminActivity
        /// The Workouts already in Apple Health for the same Activity, from other Source Apps.
        public var workouts: [WorkoutSummary]
        /// The Merge planned for it, filled in from the Merge Priority.
        public var merge: MergeRequest
        public var id: Int64 { activity.id }

        public init(activity: GarminActivity, workouts: [WorkoutSummary], merge: MergeRequest) {
            self.activity = activity
            self.workouts = workouts
            self.merge = merge
        }
    }

    public struct Skipped: Sendable, Hashable, Identifiable {
        public var activity: GarminActivity
        public var reason: SkipReason
        public var id: Int64 { activity.id }
    }

    /// Not in Apple Health yet: these are imported unless the user turns them off.
    public var new: [GarminActivity] = []
    /// Already in Apple Health from another Source App: merged unless the user turns them off.
    public var duplicates: [Duplicate] = []
    public var skipped: [Skipped] = []
    /// Whether Apple Health returned any Workout saved by another app over the range. When it didn't,
    /// HealthSync may not be allowed to read them, and rides already in Apple Health would look new.
    public var seesOtherAppsWorkouts = false
    /// New Activities Strava already has, by Garmin activity ID; `nil` until Strava is checked.
    public var onStrava: Set<Int64>?

    public init(new: [GarminActivity] = [], duplicates: [Duplicate] = [], skipped: [Skipped] = []) {
        self.new = new
        self.duplicates = duplicates
        self.skipped = skipped
    }

    public var isEmpty: Bool { new.isEmpty && duplicates.isEmpty && skipped.isEmpty }

    /// Sorts Garmin Activities against the Workouts already in Apple Health over the same span.
    /// - Parameter queued: Garmin activity IDs already waiting in the Import queue.
    public init(garmin: [GarminActivity], workouts: [WorkoutSummary], queued: Set<Int64> = [], priority: MergePriority = .default) {
        seesOtherAppsWorkouts = workouts.contains { $0.source != .healthSync }
        for activity in garmin.sorted(by: { ($0.start, $0.id) > ($1.start, $1.id) }) {
            let summary = activity.summary
            // Matching by time, or by sync identifier for HealthSync's own import.
            let matches = workouts.filter { DuplicateGroups.isSameActivity(summary, $0) }
            let others = matches.filter { $0.source != .healthSync }
            if queued.contains(activity.id) {
                skipped.append(Skipped(activity: activity, reason: .alreadyQueued))
            } else if matches.contains(where: \.isMerge) {
                skipped.append(Skipped(activity: activity, reason: .alreadyMerged))
            } else if !activity.isImportable {
                skipped.append(Skipped(activity: activity, reason: .typeNotSupported(typeName: activity.typeName)))
            } else if !others.isEmpty {
                let merge = MergeRequest(garmin: activity, workouts: matches, priority: priority).prefilled()
                duplicates.append(Duplicate(activity: activity, workouts: others, merge: merge))
            } else if matches.contains(where: { $0.syncIdentifier == activity.syncIdentifier }) {
                skipped.append(Skipped(activity: activity, reason: .alreadyImported))
            } else {
                new.append(activity)
            }
        }
    }
}
