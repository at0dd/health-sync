#if canImport(HealthKit)
import Core
import CoreLocation
import Foundation
import HealthKit

extension HealthKitWorkoutStore: WorkoutWriter {
    /// Everything an imported cycling Workout contains.
    /// Marks Workouts HealthSync saved by merging a Duplicate Group. Imports leave it out.
    static let mergeMetadataKey = "HealthSyncMerge"

    static let writeTypes: Set<HKSampleType> = [
        HKObjectType.workoutType(),
        HKSeriesType.workoutRoute(),
        HKQuantityType(.heartRate),
        HKQuantityType(.cyclingPower),
        HKQuantityType(.cyclingCadence),
        HKQuantityType(.cyclingSpeed),
        HKQuantityType(.distanceCycling),
        HKQuantityType(.activeEnergyBurned),
    ]

    /// Route points are added in batches; Apple's guidance is to keep each insert modest.
    static let routeBatchSize = 500

    public func requestWriteAuthorization() async throws {
        // Ask to read the same types in the same request: asking only to share them can leave
        // HealthSync able to read just its own Workouts, not other apps' (seen on iOS 26).
        try await store.requestAuthorization(toShare: Self.writeTypes, read: Self.readTypes)
    }

    public func canWriteWorkouts() async -> Bool {
        store.authorizationStatus(for: .workoutType()) == .sharingAuthorized
    }

    public func writeAccess() async -> WriteAccess {
        func allowed(_ type: HKObjectType) -> Bool { store.authorizationStatus(for: type) == .sharingAuthorized }
        let measurements: [HKQuantityTypeIdentifier] = [.heartRate, .cyclingPower, .cyclingCadence, .cyclingSpeed]
        return WriteAccess(
            workouts: allowed(.workoutType()),
            measurements: measurements.allSatisfy { allowed(HKQuantityType($0)) },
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
        let configuration = HKWorkoutConfiguration()
        configuration.activityType = activityType
        configuration.locationType = workout.isIndoor ? .indoor : .outdoor

        let builder = HKWorkoutBuilder(healthStore: store, configuration: configuration, device: nil)
        try await builder.beginCollection(at: workout.start)
        let samples = Self.samples(for: workout)
        if !samples.isEmpty { try await builder.addSamples(samples) }
        var metadata: [String: Any] = [
            HKMetadataKeySyncIdentifier: workout.syncIdentifier,
            HKMetadataKeySyncVersion: workout.syncVersion,
            HKMetadataKeyIndoorWorkout: workout.isIndoor,
        ]
        // Only on merged Workouts: imports, the usual case, don't carry it. A missing key reads as false.
        if workout.isMerge { metadata[Self.mergeMetadataKey] = true }
        try await builder.addMetadata(metadata)
        try await builder.endCollection(at: workout.end)
        guard let saved = try await builder.finishWorkout() else {
            throw WorkoutWriteError.failed("Apple Health didn't save the workout.")
        }

        guard workout.route.count > 1 else { return }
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
                for type in Self.writeTypes where type != HKObjectType.workoutType() {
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

    /// One sample per reading for each Measurement, plus the totals for distance and energy.
    /// Each reading lasts until the next one (at most 10 seconds), so Apple Health's charts have no gaps.
    static func samples(for workout: NewWorkout) -> [HKSample] {
        let bpm = HKUnit.count().unitDivided(by: .minute())
        var samples: [HKSample] = []
        for series in workout.measurements {
            let (type, unit): (HKQuantityType, HKUnit)
            switch series.kind {
            case .heartRate: (type, unit) = (HKQuantityType(.heartRate), bpm)
            case .power: (type, unit) = (HKQuantityType(.cyclingPower), .watt())
            case .cadence: (type, unit) = (HKQuantityType(.cyclingCadence), bpm)
            case .speed: (type, unit) = (HKQuantityType(.cyclingSpeed), .meter().unitDivided(by: .second()))
            case .altitude: continue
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
        if let meters = workout.distanceMeters, meters > 0 {
            samples.append(HKQuantitySample(type: HKQuantityType(.distanceCycling), quantity: HKQuantity(unit: .meter(), doubleValue: meters),
                                            start: workout.start, end: workout.end))
        }
        if let kilocalories = workout.activeEnergyKilocalories, kilocalories > 0 {
            samples.append(HKQuantitySample(type: HKQuantityType(.activeEnergyBurned), quantity: HKQuantity(unit: .kilocalorie(), doubleValue: kilocalories),
                                            start: workout.start, end: workout.end))
        }
        return samples
    }
}
#endif
