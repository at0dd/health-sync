import Foundation

/// The parts of a Workout a Merge takes whole from one record each (docs/adr/0005).
public enum MergePart: String, CaseIterable, Codable, Sendable, Hashable {
    /// Start and end time, distance and active energy.
    case totals
    case heartRate
    case power
    case cadence
    case speed
    /// The route, with its elevation.
    case route

    public var displayName: String {
        switch self {
        case .totals: "Time, Distance & Energy"
        case .heartRate: "Heart Rate"
        case .power: "Power"
        case .cadence: "Cadence"
        case .speed: "Speed"
        case .route: "Route & Elevation"
        }
    }

    /// The Measurement this part carries, if it is one.
    public var measurementKind: MeasurementKind? {
        switch self {
        case .heartRate: .heartRate
        case .power: .power
        case .cadence: .cadence
        case .speed: .speed
        case .totals, .route: nil
        }
    }
}

/// The user's order of preference for which record supplies each part of a Merge.
/// Each entry is `MergePriority.garmin`, `MergePriority.strava` or a Source App's bundle identifier;
/// Source Apps not listed come after every listed one, in the order `Activity` prefers them, and
/// Strava, unless the user moved it, comes last of all.
public struct MergePriority: Codable, Sendable, Hashable {
    public var order: [String]

    public static let garmin = "garmin"
    /// Strava's streams: rebuilt per-second data rather than an original file, so last unless the user moves it.
    public static let strava = "strava"
    /// Garmin's FIT file first: it's the richest record (docs/design.md › Duplicates and merging).
    public static let `default` = MergePriority(order: [garmin])

    public init(order: [String]) {
        self.order = order
    }

    /// HealthSync's own imports rank as the Service they came from: Strava for "strava:<id>", otherwise Garmin.
    public static func key(for record: ActivityRecord) -> String {
        switch record {
        case .garmin: garmin
        case .strava: strava
        case .workout(let workout) where workout.source == .healthSync:
            workout.syncIdentifier?.hasPrefix("strava:") == true ? strava : garmin
        case .workout(let workout): workout.source.bundleIdentifier
        }
    }

    public func rank(of record: ActivityRecord) -> Int {
        let key = Self.key(for: record)
        if let index = order.firstIndex(of: key) { return index }
        return key == Self.strava ? order.count + 1 : order.count
    }

    /// Best first; ties keep the order `Activity` prefers.
    public func sorted(_ records: [ActivityRecord]) -> [ActivityRecord] {
        records.sorted { a, b in
            let (ra, rb) = (rank(of: a), rank(of: b))
            return ra != rb ? ra < rb : Activity.isPreferred(a, b)
        }
    }
}

/// An approved Merge of one Duplicate Group: its records and which record supplies each part.
public struct MergeRequest: Codable, Sendable, Hashable, Identifiable {
    public var garmin: GarminActivity?
    /// The group's Strava Activity, if any. Missing from Merges saved before Strava joined them.
    public var strava: StravaActivity?
    /// Every Apple Health Workout in the group, including any HealthSync saved earlier.
    public var workouts: [WorkoutSummary]
    /// Record ids chosen per part. A part not listed, or whose record turns out to lack it,
    /// comes from the best record by `priority` that has it.
    public var choices: [MergePart: String]
    public var priority: MergePriority

    public init(garmin: GarminActivity?, strava: StravaActivity? = nil, workouts: [WorkoutSummary],
                choices: [MergePart: String] = [:], priority: MergePriority = .default) {
        self.garmin = garmin
        self.strava = strava
        self.workouts = workouts
        self.choices = choices
        self.priority = priority
    }

    public init(activity: Activity, priority: MergePriority = .default) {
        self.init(garmin: activity.garminActivities.first, strava: activity.stravaActivities.first,
                  workouts: activity.workouts, priority: priority)
    }

    public var records: [ActivityRecord] {
        (garmin.map { [ActivityRecord.garmin($0)] } ?? []) + (strava.map { [ActivityRecord.strava($0)] } ?? [])
            + workouts.map(ActivityRecord.workout)
    }

    public var id: String { "merge:" + (records.map(\.id).min() ?? "") }

    /// Records that can supply data. HealthSync's earlier import of the Garmin Activity holds the same
    /// data as the FIT file, so it's only used when the Garmin Activity itself isn't part of the group;
    /// likewise its import of the Strava Activity when that's in the group.
    public var candidates: [ActivityRecord] {
        records.filter { record in
            guard case .workout(let workout) = record, workout.source == .healthSync else { return true }
            if workout.isMerge { return false }
            if let strava, workout.syncIdentifier == strava.syncIdentifier { return false }
            return garmin == nil
        }
    }

    /// Other apps' Workouts the Merge replaces. HealthSync can't delete them: they go on the Cleanup Checklist.
    public var replacedWorkouts: [WorkoutSummary] {
        workouts.filter { $0.source != .healthSync }
    }

    /// The merged Workout's sync identifier. It differs from an earlier import's ("garmin:<id>"):
    /// replacing that Workout by sync identifier would leave its samples behind, so HealthSync
    /// deletes its earlier Workouts, with their samples, instead.
    public var syncIdentifier: String {
        if let garmin { return "merge:" + garmin.syncIdentifier }
        return "merge:" + (workouts.map(\.id.uuidString).min() ?? UUID().uuidString)
    }

    /// HealthSync's own earlier Workouts in the group, deleted once the Merge is saved.
    public var ownWorkoutsToDelete: [WorkoutSummary] {
        workouts.filter { $0.source == .healthSync }
    }

    /// The best record for `part` among those for which `has` is true.
    public func source(for part: MergePart, has: (ActivityRecord, MergePart) -> Bool) -> ActivityRecord? {
        let ordered = priority.sorted(candidates)
        let chosen = choices[part].flatMap { id in ordered.first { $0.id == id } }
        return ([chosen].compactMap { $0 } + ordered).first { has($0, part) }
    }

    /// Fills `choices` for every part from the priority, using what each record's Summary suggests it has.
    public func prefilled() -> MergeRequest {
        var request = self
        for part in MergePart.allCases where request.choices[part] == nil {
            request.choices[part] = source(for: part, has: { $0.likelyHas($1) })?.id
        }
        return request
    }
}

extension ActivityRecord {
    /// A guess from the Summary alone, before any Measurements are loaded.
    public func likelyHas(_ part: MergePart) -> Bool {
        let summary = self.summary
        switch part {
        case .totals: return true
        case .heartRate: return summary.averageHeartRate != nil
        case .power: return summary.averagePowerWatts != nil
        case .cadence: return summary.averageCadence != nil
        case .speed:
            // Garmin's FIT file and Strava's streams record speed whenever the ride has distance;
            // Apple Health rarely does.
            switch self {
            case .garmin, .strava: return (summary.distanceMeters ?? 0) > 0
            case .workout: return false
            }
        case .route: return !summary.isIndoor
        }
    }
}

/// One record's loaded data: what a Merge actually takes.
public struct RecordData: Sendable, Hashable {
    public var summary: WorkoutSummary
    public var measurements: [MeasurementSeries]
    public var route: [RoutePoint]

    public var pauses: [DateInterval]
    public var laps: [DateInterval]
    public var swim: SwimDetails?

    public init(summary: WorkoutSummary, measurements: [MeasurementSeries], route: [RoutePoint],
                pauses: [DateInterval] = [], laps: [DateInterval] = [], swim: SwimDetails? = nil) {
        self.summary = summary
        self.measurements = measurements
        self.route = route
        self.pauses = pauses
        self.laps = laps
        self.swim = swim
    }

    public func has(_ part: MergePart) -> Bool {
        switch part {
        case .totals: true
        case .route: route.count > 1
        default: measurements.contains { $0.kind == part.measurementKind && !$0.isEmpty }
        }
    }
}

public enum MergePlanner {
    /// The Workout a Merge saves. `data` holds each candidate record's loaded data, by record id;
    /// a record missing from it is treated as having nothing.
    public static func workout(for request: MergeRequest, data: [String: RecordData], now: Date = .now) -> NewWorkout? {
        func has(_ record: ActivityRecord, _ part: MergePart) -> Bool { data[record.id]?.has(part) ?? false }
        guard let totalsRecord = request.source(for: .totals, has: has), let totals = data[totalsRecord.id]?.summary else { return nil }
        let start = totals.start, end = totals.end

        var measurements: [MeasurementSeries] = []
        for part in MergePart.allCases {
            guard let kind = part.measurementKind,
                  let record = request.source(for: part, has: has),
                  let series = data[record.id]?.measurements.first(where: { $0.kind == kind }) else { continue }
            let clipped = series.samples.filter { $0.date >= start && $0.date <= end }
            if !clipped.isEmpty { measurements.append(MeasurementSeries(kind: kind, samples: clipped)) }
        }
        let routeRecord = request.source(for: .route, has: has)
        let route = routeRecord
            .flatMap { data[$0.id]?.route }
            .map { $0.filter { $0.date >= start && $0.date <= end } } ?? []

        return NewWorkout(
            kind: totals.kind,
            isIndoor: route.count > 1 ? false : totals.isIndoor,
            start: start,
            end: end,
            distanceMeters: totals.distanceMeters,
            activeEnergyKilocalories: totals.activeEnergyKilocalories,
            // The climb belongs with the route it was measured on.
            elevationGainMeters: routeRecord.flatMap { data[$0.id]?.summary.elevationGainMeters } ?? totals.elevationGainMeters,
            // Pauses, laps and pool lengths are part of the times.
            pauses: data[totalsRecord.id]?.pauses ?? [],
            laps: data[totalsRecord.id]?.laps ?? [],
            swim: data[totalsRecord.id]?.swim,
            measurements: measurements,
            route: route.count > 1 ? route : [],
            syncIdentifier: request.syncIdentifier,
            // Higher than any earlier save of the same identifier, so merging again replaces it.
            syncVersion: Int(now.timeIntervalSince1970),
            isMerge: true
        )
    }
}
