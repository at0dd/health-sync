import Foundation

/// What an Import from Garmin would do, for the user to approve (GLOSSARY.md › Preview).
/// Each Garmin Activity in the range lands in exactly one section, newest first.
public struct ImportPreview: Sendable, Hashable {
    public enum SkipReason: Sendable, Hashable {
        /// HealthSync already imported it.
        case alreadyImported
        /// It's waiting in the Import queue.
        case alreadyQueued
        /// Only cycling can be imported for now.
        case typeNotSupported(typeName: String)

        public var message: String {
            switch self {
            case .alreadyImported: "Already imported"
            case .alreadyQueued: "Already waiting to import"
            case .typeNotSupported(let typeName): "\(typeName) can't be imported yet"
            }
        }
    }

    public struct Duplicate: Sendable, Hashable, Identifiable {
        public var activity: GarminActivity
        /// The Workouts already in Apple Health for the same Activity, from other Source Apps.
        public var workouts: [WorkoutSummary]
        public var id: Int64 { activity.id }
    }

    public struct Skipped: Sendable, Hashable, Identifiable {
        public var activity: GarminActivity
        public var reason: SkipReason
        public var id: Int64 { activity.id }
    }

    /// Not in Apple Health yet: these are imported unless the user turns them off.
    public var new: [GarminActivity] = []
    /// Already in Apple Health from another Source App. Merging them arrives in a later update.
    public var duplicates: [Duplicate] = []
    public var skipped: [Skipped] = []
    /// Whether Apple Health returned any Workout saved by another app over the range. When it didn't,
    /// HealthSync may not be allowed to read them, and rides already in Apple Health would look new.
    public var seesOtherAppsWorkouts = false

    public init(new: [GarminActivity] = [], duplicates: [Duplicate] = [], skipped: [Skipped] = []) {
        self.new = new
        self.duplicates = duplicates
        self.skipped = skipped
    }

    public var isEmpty: Bool { new.isEmpty && duplicates.isEmpty && skipped.isEmpty }

    /// Sorts Garmin Activities against the Workouts already in Apple Health over the same span.
    /// - Parameter queued: Garmin activity IDs already waiting in the Import queue.
    public init(garmin: [GarminActivity], workouts: [WorkoutSummary], queued: Set<Int64> = []) {
        let imported = Set(workouts.compactMap(\.syncIdentifier))
        seesOtherAppsWorkouts = workouts.contains { $0.source.bundleIdentifier != SourceApp.healthSync.bundleIdentifier }
        for activity in garmin.sorted(by: { ($0.start, $0.id) > ($1.start, $1.id) }) {
            if imported.contains(activity.syncIdentifier) {
                skipped.append(Skipped(activity: activity, reason: .alreadyImported))
            } else if queued.contains(activity.id) {
                skipped.append(Skipped(activity: activity, reason: .alreadyQueued))
            } else if !activity.isImportable {
                skipped.append(Skipped(activity: activity, reason: .typeNotSupported(typeName: activity.typeName)))
            } else {
                let summary = activity.summary
                let matches = workouts.filter { DuplicateGroups.isSameActivity(summary, $0) }
                if matches.isEmpty {
                    new.append(activity)
                } else {
                    duplicates.append(Duplicate(activity: activity, workouts: matches))
                }
            }
        }
    }
}
