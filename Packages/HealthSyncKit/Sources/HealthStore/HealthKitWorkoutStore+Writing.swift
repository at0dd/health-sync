#if canImport(HealthKit)
import Core
import CoreLocation
import Foundation
import HealthKit

extension HealthKitWorkoutStore: WorkoutWriter {
    /// Marks Workouts HealthSync saved by merging a Duplicate Group. Imports leave it out.
    static let mergeMetadataKey = "HealthSyncMerge"

    /// Everything an imported Workout can contain, over all activity types.
    static let writeTypes: Set<HKSampleType> = measurementWriteTypes
        .union(ActivityKind.allCases.compactMap(distanceType(for:)))
        .union([HKObjectType.workoutType(), HKSeriesType.workoutRoute(), HKQuantityType(.activeEnergyBurned),
                HKQuantityType(.swimmingStrokeCount)])

    private static let measurementWriteTypes: Set<HKSampleType> = Set(ActivityKind.allCases.flatMap { kind in
        MeasurementKind.allCases.compactMap { quantityType(for: $0, in: kind) }
    })

    /// Where Apple Health keeps a Measurement for an activity type; `nil` when it has no place for it, such as
    /// running cadence. Elevation goes in the route.
    static func quantityType(for measurement: MeasurementKind, in kind: ActivityKind) -> HKQuantityType? {
        switch (measurement, kind) {
        case (.heartRate, _): HKQuantityType(.heartRate)
        case (.power, .cycling): HKQuantityType(.cyclingPower)
        case (.power, .running): HKQuantityType(.runningPower)
        case (.cadence, .cycling): HKQuantityType(.cyclingCadence)
        case (.speed, .cycling): HKQuantityType(.cyclingSpeed)
        case (.speed, .running): HKQuantityType(.runningSpeed)
        case (.speed, .walking), (.speed, .hiking): HKQuantityType(.walkingSpeed)
        case (.speed, .rowing): HKQuantityType(.rowingSpeed)
        case (.speed, .crossCountrySkiing): HKQuantityType(.crossCountrySkiingSpeed)
        case (.speed, .paddling): HKQuantityType(.paddleSportsSpeed)
        default: nil
        }
    }

    static func distanceType(for kind: ActivityKind) -> HKQuantityType? {
        switch kind {
        case .cycling: HKQuantityType(.distanceCycling)
        // Apple Health counts court and field sports as walking and running.
        case .running, .walking, .hiking, .tennis, .pickleball, .golf, .soccer: HKQuantityType(.distanceWalkingRunning)
        case .swimming: HKQuantityType(.distanceSwimming)
        case .rowing: HKQuantityType(.distanceRowing)
        case .paddling: HKQuantityType(.distancePaddleSports)
        case .crossCountrySkiing: HKQuantityType(.distanceCrossCountrySkiing)
        case .downhillSkiing, .snowboarding: HKQuantityType(.distanceDownhillSnowSports)
        case .strength, .yoga, .hiit, .elliptical, .stairClimbing, .pilates, .climbing, .other: nil
        }
    }

    /// Route points are added in batches; Apple's guidance is to keep each insert modest.
    static let routeBatchSize = 500

    public func requestWriteAuthorization(_ reason: WriteRequestReason) async throws {
        if AskedHealthTypes().includes(share: Self.writeTypes, read: Self.readTypes) {
            switch reason {
            case .newTypes: return
            case .saving: if await canWriteWorkouts() { return }
            case .userAsked: break
            }
        }
        // Ask to read the same types in the same request: asking only to share them can leave
        // HealthSync able to read just its own Workouts, not other apps' (seen on iOS 26).
        try await request(share: Self.writeTypes, read: Self.readTypes)
    }

    public func canWriteWorkouts() async -> Bool {
        store.authorizationStatus(for: .workoutType()) == .sharingAuthorized
    }

    public func writeAccess() async -> WriteAccess {
        func allowed(_ type: HKObjectType) -> Bool { store.authorizationStatus(for: type) == .sharingAuthorized }
        return WriteAccess(
            workouts: allowed(.workoutType()),
            measurements: Self.measurementWriteTypes.allSatisfy(allowed),
            routes: allowed(HKSeriesType.workoutRoute())
        )
    }

    public func save(_ workout: NewWorkout) async throws {
        do {
            try await write(workout)
        } catch let error as HKError where error.code == .errorDatabaseInaccessible {
            throw WorkoutWriteError.healthLocked
        } catch let error as HKError where error.code == .errorAuthorizationDenied || error.code == .errorAuthorizationNotDetermined {
            throw WorkoutWriteError.notAuthorized
        } catch let error as WorkoutWriteError {
            throw error
        } catch {
            throw WorkoutWriteError.failed(error.localizedDescription)
        }
    }

    private func write(_ workout: NewWorkout) async throws {
        guard await canWriteWorkouts() else { throw WorkoutWriteError.notAuthorized }
        guard let activityType = ActivityTypeMapping.activityTypes(for: workout.kind).first else {
            throw WorkoutWriteError.failed("HealthSync can't save \(workout.kind.displayName) workouts yet.")
        }
        var samples = Self.samples(for: workout)
        let statuses = Dictionary(Set(samples.map(\.sampleType)).map { ($0, store.authorizationStatus(for: $0)) }) { first, _ in first }
        // Types added since the user last gave permission: wait until they're asked, rather than leave data out.
        let undecided = Set(statuses.filter { $0.value == .notDetermined }.keys)
        guard AskedHealthTypes().includes(share: undecided, read: []) else { throw WorkoutWriteError.notAuthorized }
        // What the user chose not to share, or didn't answer, is left out; saving it would fail the whole Workout.
        samples.removeAll { statuses[$0.sampleType] != .sharingAuthorized }

        let configuration = HKWorkoutConfiguration()
        configuration.activityType = activityType
        configuration.locationType = workout.isIndoor ? .indoor : .outdoor
        let pool = workout.swim?.poolLengthMeters.map { HKQuantity(unit: .meter(), doubleValue: $0) }
        let swimLocation: HKWorkoutSwimmingLocationType = pool != nil ? .pool : workout.route.count > 1 ? .openWater : .unknown
        if workout.kind == .swimming {
            configuration.swimmingLocationType = swimLocation
            configuration.lapLength = pool
        }

        let builder = HKWorkoutBuilder(healthStore: store, configuration: configuration, device: nil)
        try await builder.beginCollection(at: workout.start)
        if !samples.isEmpty { try await builder.addSamples(samples) }
        let events = Self.events(for: workout)
        if !events.isEmpty { try await builder.addWorkoutEvents(events) }
        var metadata: [String: Any] = [
            HKMetadataKeySyncIdentifier: workout.syncIdentifier,
            HKMetadataKeySyncVersion: workout.syncVersion,
            HKMetadataKeyIndoorWorkout: workout.isIndoor,
        ]
        if let climb = workout.elevationGainMeters {
            metadata[HKMetadataKeyElevationAscended] = HKQuantity(unit: .meter(), doubleValue: climb)
        }
        if let pool { metadata[HKMetadataKeyLapLength] = pool }
        if workout.kind == .swimming, swimLocation != .unknown { metadata[HKMetadataKeySwimmingLocationType] = swimLocation.rawValue }
        // Only on merged Workouts: imports, the usual case, don't carry it. A missing key reads as false.
        if workout.isMerge { metadata[Self.mergeMetadataKey] = true }
        try await builder.addMetadata(metadata)
        try await builder.endCollection(at: workout.end)
        guard let saved = try await builder.finishWorkout() else {
            throw WorkoutWriteError.failed("Apple Health didn't save the workout.")
        }

        guard workout.route.count > 1, store.authorizationStatus(for: HKSeriesType.workoutRoute()) == .sharingAuthorized else { return }
        let routeBuilder = HKWorkoutRouteBuilder(healthStore: store, device: nil)
        let locations = workout.route.map { point in
            CLLocation(
                coordinate: CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude),
                altitude: point.altitudeMeters ?? 0,
                horizontalAccuracy: 5,
                verticalAccuracy: point.altitudeMeters == nil ? -1 : 5,
                timestamp: point.date
            )
        }
        for start in stride(from: 0, to: locations.count, by: Self.routeBatchSize) {
            try await routeBuilder.insertRouteData(Array(locations[start..<min(start + Self.routeBatchSize, locations.count)]))
        }
        try await routeBuilder.finishRoute(with: saved, metadata: nil)
    }

    public func deleteOwnWorkouts(_ ids: [UUID]) async throws {
        do {
            for id in ids {
                guard let workout = try await healthKitWorkout(id: id),
                      workout.sourceRevision.source.bundleIdentifier == HKSource.default().bundleIdentifier else { continue }
                let linked = HKQuery.predicateForObjects(from: workout)
                // A type HealthSync may not write has nothing it could delete, and trying would stop the rest.
                for type in Self.writeTypes
                where type != HKObjectType.workoutType() && store.authorizationStatus(for: type) == .sharingAuthorized {
                    _ = try await store.deleteObjects(of: type, predicate: linked)
                }
                try await store.delete(workout)
            }
        } catch let error as HKError where error.code == .errorDatabaseInaccessible {
            throw WorkoutWriteError.healthLocked
        } catch let error as HKError where error.code == .errorAuthorizationDenied || error.code == .errorAuthorizationNotDetermined {
            throw WorkoutWriteError.notAuthorized
        }
    }

    /// A pool swim's lengths, as Apple Watch saves them: Apple Health's "laps" are lengths there, and what
    /// Garmin calls laps are segments. Otherwise the laps, and a pause and a resume for each time the timer was stopped. One lasting to the end has no resume.
    static func events(for workout: NewWorkout) -> [HKWorkoutEvent] {
        func event(_ type: HKWorkoutEventType, _ date: Date) -> HKWorkoutEvent {
            HKWorkoutEvent(type: type, dateInterval: DateInterval(start: date, duration: 0), metadata: nil)
        }
        let isPoolSwim = workout.swim?.poolLengthMeters != nil
        let laps = workout.laps.map { HKWorkoutEvent(type: isPoolSwim ? .segment : .lap, dateInterval: $0, metadata: nil) }
        let lengths = (workout.swim?.lengths ?? []).map {
            HKWorkoutEvent(type: .lap, dateInterval: $0.times, metadata: strokeMetadata($0.stroke))
        }
        let pauses = workout.pauses.flatMap { pause in
            pause.end < workout.end ? [event(.pause, pause.start), event(.resume, pause.end)] : [event(.pause, pause.start)]
        }
        return (laps + lengths + pauses).sorted { $0.dateInterval.start < $1.dateInterval.start }
    }

    private static func strokeMetadata(_ stroke: SwimDetails.Stroke?) -> [String: Any]? {
        stroke.map { [HKMetadataKeySwimmingStrokeStyle: $0.healthKit.rawValue] }
    }

    /// Strokes for each length, or one total when that's all there is.
    private static func strokeSamples(for workout: NewWorkout) -> [HKSample] {
        guard let swim = workout.swim else { return [] }
        func sample(_ strokes: Int, _ times: DateInterval, _ stroke: SwimDetails.Stroke?) -> HKSample {
            HKQuantitySample(type: HKQuantityType(.swimmingStrokeCount), quantity: HKQuantity(unit: .count(), doubleValue: Double(strokes)),
                             start: times.start, end: times.end, metadata: strokeMetadata(stroke))
        }
        let counted = swim.lengths.compactMap { length in
            length.strokes.flatMap { $0 > 0 ? sample($0, length.times, length.stroke) : nil }
        }
        if counted.isEmpty, let total = swim.strokes {
            return [sample(total, DateInterval(start: workout.start, end: workout.end), nil)]
        }
        return counted
    }

    /// One sample per reading for each Measurement, plus the totals for distance and energy.
    /// Each reading lasts until the next one (at most 10 seconds), so Apple Health's charts have no gaps.
    static func samples(for workout: NewWorkout) -> [HKSample] {
        let bpm = HKUnit.count().unitDivided(by: .minute())
        var samples: [HKSample] = []
        for series in workout.measurements {
            guard let type = quantityType(for: series.kind, in: workout.kind) else { continue }
            let unit: HKUnit = switch series.kind {
            case .heartRate, .cadence: bpm
            case .power: .watt()
            case .speed: .meter().unitDivided(by: .second())
            case .altitude: .meter()
            }
            let readings = series.samples.filter { $0.date >= workout.start && $0.date <= workout.end }
            for (index, reading) in readings.enumerated() {
                let next = index + 1 < readings.count ? readings[index + 1].date : reading.date.addingTimeInterval(1)
                let end = min(next, reading.date.addingTimeInterval(10), workout.end)
                samples.append(HKQuantitySample(
                    type: type, quantity: HKQuantity(unit: unit, doubleValue: reading.value),
                    start: reading.date, end: max(end, reading.date)
                ))
            }
        }
        if let meters = workout.distanceMeters, meters > 0, let type = distanceType(for: workout.kind) {
            samples.append(HKQuantitySample(type: type, quantity: HKQuantity(unit: .meter(), doubleValue: meters),
                                            start: workout.start, end: workout.end))
        }
        if let kilocalories = workout.activeEnergyKilocalories, kilocalories > 0 {
            samples.append(HKQuantitySample(type: HKQuantityType(.activeEnergyBurned), quantity: HKQuantity(unit: .kilocalorie(), doubleValue: kilocalories),
                                            start: workout.start, end: workout.end))
        }
        return samples + strokeSamples(for: workout)
    }
}

extension SwimDetails.Stroke {
    var healthKit: HKSwimmingStrokeStyle {
        switch self {
        case .freestyle: .freestyle
        case .backstroke: .backstroke
        case .breaststroke: .breaststroke
        case .butterfly: .butterfly
        case .mixed: .mixed
        // Garmin doesn't say which drill it was, so it can't be called kickboard.
        case .drill: .unknown
        }
    }

    init?(healthKit style: HKSwimmingStrokeStyle) {
        switch style {
        case .freestyle: self = .freestyle
        case .backstroke: self = .backstroke
        case .breaststroke: self = .breaststroke
        case .butterfly: self = .butterfly
        case .mixed: self = .mixed
        case .kickboard: self = .drill
        default: return nil
        }
    }
}
#endif
