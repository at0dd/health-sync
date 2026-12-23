import Foundation

/// One of HealthSync's Workouts to Upload to Strava (GLOSSARY.md › Upload).
/// A Workout imported from Garmin alone is sent as Garmin's original FIT file, which has everything the
/// bike computer recorded. A merged Workout is sent as a FIT file built from Apple Health, so Strava
/// gets the merged data (docs/design.md › Strava › Uploads).
public struct UploadRequest: Codable, Sendable, Hashable, Identifiable {
    /// HealthSync's Workout in Apple Health; `nil` for a Garmin Activity imported in the same Transfer.
    public var workout: WorkoutSummary?
    /// The Garmin Activity it came from, when known: its file and name are used.
    public var garmin: GarminActivity?

    public init(workout: WorkoutSummary, garmin: GarminActivity? = nil) {
        self.workout = workout
        self.garmin = garmin
    }

    /// Uploads a Garmin Activity imported in the same Transfer, from its original file.
    public init(garmin: GarminActivity) {
        self.garmin = garmin
    }

    /// The Workout's sync identifier, e.g. "garmin:123" or "merge:garmin:123".
    public var syncIdentifier: String {
        workout?.syncIdentifier ?? garmin?.syncIdentifier ?? workout?.id.uuidString ?? ""
    }

    public var id: String { "upload:" + syncIdentifier }

    /// Garmin's original file is sent, rather than one built from Apple Health.
    public var usesGarminFile: Bool { garmin != nil && workout?.isMerge != true }

    public var summary: WorkoutSummary { workout ?? garmin?.summary ?? WorkoutSummary.placeholder }

    /// Garmin's name, which Strava shows; Strava names the rest from the time of day.
    public var name: String? { garmin.flatMap { $0.name.isEmpty ? nil : $0.name } }

    /// Shown on Strava's upload, and unique per Workout: "healthsync-garmin-123.fit".
    public var externalID: String {
        "healthsync-" + syncIdentifier.replacingOccurrences(of: ":", with: "-") + ".fit"
    }

    /// The Garmin activity ID in a sync identifier from a Garmin Import or a Merge that included Garmin.
    public static func garminID(in syncIdentifier: String?) -> Int64? {
        guard let syncIdentifier else { return nil }
        let id = syncIdentifier.hasPrefix("merge:") ? String(syncIdentifier.dropFirst("merge:".count)) : syncIdentifier
        guard id.hasPrefix("garmin:") else { return nil }
        return Int64(id.dropFirst("garmin:".count))
    }
}

extension WorkoutSummary {
    fileprivate static let placeholder = WorkoutSummary(id: UUID(), kind: .other, typeName: "Workout", start: .distantPast,
                                                        end: .distantPast, source: .healthSync)
}

/// What an Upload to Strava would do, for the user to approve (GLOSSARY.md › Preview). Only Workouts
/// HealthSync saved are uploaded, and never one Strava already has: Strava can't delete or merge, so a
/// second copy there would stay (docs/adr/0005). Each of HealthSync's Workouts in the range lands in exactly
/// one section, newest first.
public struct StravaUploadPreview: Sendable, Hashable {
    public enum SkipReason: Sendable, Hashable {
        /// It's waiting in the queue.
        case alreadyQueued
        /// HealthSync imported it from Strava.
        case fromStrava
        /// Strava already has an Activity at the same time.
        case onStrava(name: String)

        public var message: String {
            switch self {
            case .alreadyQueued: "Already waiting to upload"
            case .fromStrava: "Imported from Strava"
            case .onStrava(let name): name.isEmpty ? "Already on Strava" : "Already on Strava as “\(name)”"
            }
        }
    }

    public struct Skipped: Sendable, Hashable, Identifiable {
        public var workout: WorkoutSummary
        public var garmin: GarminActivity?
        public var reason: SkipReason
        public var id: UUID { workout.id }

        /// Garmin's name when known, otherwise the type.
        public var title: String { garmin.flatMap { $0.name.isEmpty ? nil : $0.name } ?? workout.typeName }
    }

    /// Missing on Strava: these are uploaded unless the user turns them off.
    public var new: [UploadRequest] = []
    public var skipped: [Skipped] = []

    public var isEmpty: Bool { new.isEmpty && skipped.isEmpty }

    /// Sorts HealthSync's Workouts against Strava's Activities over the same span. Other apps' Workouts are left out.
    /// - Parameter garmin: Garmin Activities over the span, to send their original files and names.
    /// - Parameter queued: sync identifiers of Workouts already waiting to upload.
    public init(workouts: [WorkoutSummary], strava: [StravaActivity], garmin: [GarminActivity] = [], queued: Set<String> = []) {
        let garminByID = Dictionary(garmin.map { ($0.id, $0) }) { first, _ in first }
        let own = workouts.filter { $0.source == .healthSync }
        for workout in own.sorted(by: { ($0.start, $0.id.uuidString) > ($1.start, $1.id.uuidString) }) {
            let garmin = UploadRequest.garminID(in: workout.syncIdentifier).flatMap { garminByID[$0] }
            let request = UploadRequest(workout: workout, garmin: garmin)
            let match = strava.first { DuplicateGroups.isSameActivity(workout, $0.summary) }
            let reason: SkipReason? =
                if queued.contains(request.syncIdentifier) { .alreadyQueued }
                else if workout.syncIdentifier?.hasPrefix("strava:") == true { .fromStrava }
                else if let match { .onStrava(name: match.name) }
                else { nil }
            if let reason {
                skipped.append(Skipped(workout: workout, garmin: garmin, reason: reason))
            } else {
                new.append(request)
            }
        }
    }
}

extension ImportPreview {
    /// Notes which New Garmin Activities Strava already has, for "Also upload to Strava".
    public mutating func checkStrava(_ strava: [StravaActivity]) {
        onStrava = Set(new.filter { activity in strava.contains { DuplicateGroups.isSameActivity(activity.summary, $0.summary) } }.map(\.id))
    }

    /// New Garmin Activities that would be uploaded to Strava too, out of those selected.
    public func toUpload(from selected: [GarminActivity]) -> [GarminActivity] {
        guard let onStrava else { return [] }
        return selected.filter { !onStrava.contains($0.id) }
    }
}
