import Foundation

/// What an Import from Strava would do, for the user to approve (GLOSSARY.md › Preview).
/// Only Strava-only Activities are imported: one already in Apple Health, or on Garmin with its
/// original file, is skipped. Each Strava Activity in the range lands in exactly one section, newest first.
public struct StravaImportPreview: Sendable, Hashable {
    public enum SkipReason: Sendable, Hashable {
        /// HealthSync already imported it.
        case alreadyImported
        /// It's waiting in the Import queue.
        case alreadyQueued
        /// Another app already saved it to Apple Health.
        case inAppleHealth(sourceName: String)
        /// It's on Garmin too, whose original file has more than Strava's streams.
        case onGarmin
        /// HealthSync has no matching type for it (`ActivityKind.other`).
        case typeNotSupported(typeName: String)

        public var message: String {
            switch self {
            case .alreadyImported: "Already imported"
            case .alreadyQueued: "Already waiting to import"
            case .inAppleHealth(let source): "Already in Apple Health from \(source)"
            case .onGarmin: "On Garmin too: import it from Garmin for the original recording"
            case .typeNotSupported(let typeName): "\(typeName) can't be imported yet"
            }
        }
    }

    public struct Skipped: Sendable, Hashable, Identifiable {
        public var activity: StravaActivity
        public var reason: SkipReason
        public var id: Int64 { activity.id }
    }

    /// Only on Strava: these are imported unless the user turns them off.
    public var new: [StravaActivity] = []
    public var skipped: [Skipped] = []
    /// Whether Apple Health returned any Workout saved by another app over the range. When it didn't,
    /// HealthSync may not be allowed to read them, and rides already in Apple Health would look new.
    public var seesOtherAppsWorkouts = false

    public var isEmpty: Bool { new.isEmpty && skipped.isEmpty }

    /// Sorts Strava Activities against the Workouts in Apple Health and the Garmin Activities over the same span.
    /// - Parameter queued: Strava activity IDs already waiting in the Import queue.
    public init(strava: [StravaActivity], workouts: [WorkoutSummary], garmin: [GarminActivity] = [], queued: Set<Int64> = []) {
        seesOtherAppsWorkouts = workouts.contains { $0.source != .healthSync }
        for activity in strava.sorted(by: { ($0.start, $0.id) > ($1.start, $1.id) }) {
            let summary = activity.summary
            let matches = workouts.filter { DuplicateGroups.isSameActivity(summary, $0) }
            let reason: SkipReason? =
                if queued.contains(activity.id) { .alreadyQueued }
                else if matches.contains(where: { $0.syncIdentifier == activity.syncIdentifier }) { .alreadyImported }
                // Another app's copy first, else HealthSync's own (an import from Garmin, or a Merge).
                else if let copy = matches.first(where: { $0.source != .healthSync }) ?? matches.first {
                    .inAppleHealth(sourceName: copy.source.name)
                }
                else if garmin.contains(where: { DuplicateGroups.isSameActivity(summary, $0.summary) }) { .onGarmin }
                else if !activity.isImportable { .typeNotSupported(typeName: activity.typeName) }
                else { nil }
            if let reason {
                skipped.append(Skipped(activity: activity, reason: reason))
            } else {
                new.append(activity)
            }
        }
    }
}

/// Turns a Strava Activity and its streams into the Workout HealthSync saves.
public enum StravaImport {
    public static func newWorkout(_ activity: StravaActivity, measurements: [MeasurementSeries], route: [RoutePoint],
                                  activeEnergyKilocalories: Double?, laps: [DateInterval] = []) -> NewWorkout {
        NewWorkout(
            kind: activity.kind,
            isIndoor: activity.isIndoor,
            start: activity.start,
            end: activity.end,
            distanceMeters: activity.distanceMeters,
            activeEnergyKilocalories: activeEnergyKilocalories,
            elevationGainMeters: activity.elevationGainMeters,
            laps: laps,
            // Apple Health keeps elevation in the route, not as its own Measurement.
            measurements: measurements.filter { $0.kind != .altitude },
            route: activity.isIndoor ? [] : route,
            syncIdentifier: activity.syncIdentifier
        )
    }
}
