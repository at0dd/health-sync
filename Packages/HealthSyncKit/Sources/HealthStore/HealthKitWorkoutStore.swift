#if canImport(HealthKit)
import Core
import CoreLocation
import Foundation
import HealthKit
import Synchronization

/// `WorkoutStore` backed by Apple Health. Saving lives in HealthKitWorkoutStore+Writing.swift.
public final class HealthKitWorkoutStore: WorkoutStore {
    let store: HKHealthStore
    /// Apple Health filters by `HKSource` objects, so the ones seen in `sourceApps()` are kept by bundle ID.
    private let knownSources = Mutex<[String: HKSource]>([:])

    public init(store: HKHealthStore = HKHealthStore()) {
        self.store = store
    }

    public static var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    private static let measurementTypes: [MeasurementKind: [HKQuantityType]] = [
        .heartRate: [HKQuantityType(.heartRate)],
        .power: [HKQuantityType(.cyclingPower), HKQuantityType(.runningPower)],
        .cadence: [HKQuantityType(.cyclingCadence)],
        .speed: [
            HKQuantityType(.cyclingSpeed), HKQuantityType(.runningSpeed), HKQuantityType(.rowingSpeed),
            HKQuantityType(.paddleSportsSpeed), HKQuantityType(.walkingSpeed), HKQuantityType(.crossCountrySkiingSpeed),
        ],
    ]

    private static let distanceTypes: [HKQuantityType] = [
        HKQuantityType(.distanceCycling),
        HKQuantityType(.distanceWalkingRunning),
        HKQuantityType(.distanceSwimming),
        HKQuantityType(.distanceRowing),
        HKQuantityType(.distancePaddleSports),
        HKQuantityType(.distanceCrossCountrySkiing),
        HKQuantityType(.distanceDownhillSnowSports),
    ]

    static var readTypes: Set<HKObjectType> {
        var types: Set<HKObjectType> = [
            HKObjectType.workoutType(), HKSeriesType.workoutRoute(), HKQuantityType(.activeEnergyBurned), HKQuantityType(.swimmingStrokeCount),
        ]
        measurementTypes.values.flatMap { $0 }.forEach { types.insert($0) }
        distanceTypes.forEach { types.insert($0) }
        return types
    }

    public func requestReadAuthorization() async throws {
        guard !AskedHealthTypes().includes(share: [], read: Self.readTypes) else { return }
        try await request(share: [], read: Self.readTypes)
    }

    /// Shows iOS's permission sheet. What's asked is remembered before the sheet appears: the request can fail,
    /// or never finish when the app is closed with the sheet open, and it would then come back on every launch.
    func request(share: Set<HKSampleType>, read: Set<HKObjectType>) async throws {
        let asked = AskedHealthTypes()
        asked.record(share: share, read: read)
        do {
            try await store.requestAuthorization(toShare: share, read: read)
            asked.note(nil)
        } catch let error as HKError where error.code == .errorDatabaseInaccessible {
            // The iPhone is locked, so nothing was shown.
            asked.forget(share: share, read: read)
            throw WorkoutWriteError.healthLocked
        } catch {
            // Not an answer. What's missing shows in what HealthSync may save, which callers check next.
            asked.note(error)
        }
    }

    public func sourceApps() async throws -> [SourceApp] {
        let sources = try await HKSourceQueryDescriptor(predicate: .workout()).result(for: store)
        knownSources.withLock { known in
            for source in sources { known[source.bundleIdentifier] = source }
        }
        return sources
            .map { SourceApp(bundleIdentifier: $0.bundleIdentifier, name: $0.name) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public func workouts(matching filter: WorkoutFilter, before: Date?, limit: Int) async throws -> WorkoutPage {
        if !filter.sourceBundleIdentifiers.isEmpty, knownSources.withLock({ $0.isEmpty }) {
            _ = try await sourceApps()
        }
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.workout(predicate(for: filter, before: before))],
            sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)],
            // One extra tells us whether another page exists.
            limit: limit + 1
        )
        let results = try await descriptor.result(for: store)
        let page = results.prefix(limit).map(Self.summary(of:))
        return WorkoutPage(workouts: page, nextCursor: results.count > limit ? page.last?.start : nil)
    }

    public func measurements(for workoutID: UUID) async throws -> [MeasurementSeries] {
        guard let workout = try await healthKitWorkout(id: workoutID) else { return [] }
        // Each kind is a separate Apple Health query; run them in parallel.
        return try await withThrowingTaskGroup(of: MeasurementSeries?.self) { group in
            for (kind, types) in Self.measurementTypes {
                group.addTask {
                    // Use the first type with data, e.g. cycling power before running power.
                    for type in types {
                        let samples = try await self.samples(of: type, during: workout)
                        if !samples.isEmpty { return MeasurementSeries(kind: kind, samples: samples) }
                    }
                    return nil
                }
            }
            var series: [MeasurementSeries] = []
            for try await result in group {
                if let result { series.append(result) }
            }
            return series
        }
    }

    public func route(for workoutID: UUID) async throws -> [RoutePoint] {
        guard let workout = try await healthKitWorkout(id: workoutID) else { return [] }
        return try await route(of: workout)
    }

    public func pauses(for workoutID: UUID) async throws -> [DateInterval] {
        guard let workout = try await healthKitWorkout(id: workoutID) else { return [] }
        return Self.pauses(events: workout.workoutEvents ?? [], end: workout.endDate)
    }

    public func laps(for workoutID: UUID) async throws -> [DateInterval] {
        guard let workout = try await healthKitWorkout(id: workoutID) else { return [] }
        return Self.laps(events: workout.workoutEvents ?? [], from: workout.startDate, to: workout.endDate,
                         isPoolSwim: Self.poolLength(of: workout) != nil)
    }

    public func swim(for workoutID: UUID) async throws -> SwimDetails? {
        guard let workout = try await healthKitWorkout(id: workoutID), workout.workoutActivityType == .swimming else { return nil }
        let strokes = try await HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: HKQuantityType(.swimmingStrokeCount), predicate: HKQuery.predicateForObjects(from: workout))],
            sortDescriptors: [SortDescriptor(\.startDate)]
        ).result(for: store)
        return Self.swim(events: workout.workoutEvents ?? [], strokes: strokes, poolLengthMeters: Self.poolLength(of: workout))
    }

    private static func poolLength(of workout: HKWorkout) -> Double? {
        guard workout.workoutActivityType == .swimming else { return nil }
        return (workout.metadata?[HKMetadataKeyLapLength] as? HKQuantity)?.doubleValue(for: .meter())
    }

    static func swim(events: [HKWorkoutEvent], strokes: [HKQuantitySample], poolLengthMeters: Double?) -> SwimDetails? {
        func count(_ samples: [HKQuantitySample]) -> Int? {
            samples.isEmpty ? nil : Int(samples.reduce(0) { $0 + $1.quantity.doubleValue(for: .count()) }.rounded())
        }
        let lengths = events.filter { $0.type == .lap }.map { event in
            let during = strokes.filter {
                // By its middle, so a sample touching two lengths counts once.
                let middle = $0.startDate.addingTimeInterval($0.endDate.timeIntervalSince($0.startDate) / 2)
                return middle >= event.dateInterval.start && middle < event.dateInterval.end
            }
            let style = (event.metadata?[HKMetadataKeySwimmingStrokeStyle] as? Int).flatMap(HKSwimmingStrokeStyle.init(rawValue:))
            return SwimDetails.Length(times: event.dateInterval, strokes: count(during), stroke: style.flatMap(SwimDetails.Stroke.init(healthKit:)))
        }
        return SwimDetails(poolLengthMeters: poolLengthMeters, lengths: lengths, strokes: count(strokes))
    }

    /// - Parameter isPoolSwim: Apple Health's laps are then the pool's lengths, and its segments the laps.
    static func laps(events: [HKWorkoutEvent], from start: Date, to end: Date, isPoolSwim: Bool = false) -> [DateInterval] {
        Laps.clipped(events.filter { $0.type == (isPoolSwim ? .segment : .lap) }.map(\.dateInterval), from: start, to: end)
    }

    static func pauses(events: [HKWorkoutEvent], end: Date) -> [DateInterval] {
        let (pauses, stopped) = Pauses.intervals(from: events.compactMap { event in
            switch event.type {
            case .pause: (event.dateInterval.start, true)
            case .resume: (event.dateInterval.start, false)
            default: nil
            }
        })
        guard let stopped, stopped < end else { return pauses }
        return pauses + [DateInterval(start: stopped, end: end)]
    }

    public func unitPreferences() async throws -> UnitPreferences {
        let distanceType = HKQuantityType(.distanceWalkingRunning)
        let energyType = HKQuantityType(.activeEnergyBurned)
        let units = try await store.preferredUnits(for: [distanceType, energyType])
        let miles = units[distanceType] == .mile()
        let kilojoules = units[energyType] == .jouleUnit(with: .kilo)
        return UnitPreferences(
            distance: miles ? .miles : .kilometers,
            energy: kilojoules ? .kilojoules : .kilocalories,
            altitude: miles ? .feet : .meters
        )
    }

    public func changes() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let query = HKObserverQuery(sampleType: .workoutType(), predicate: nil) { _, completion, error in
            if error == nil { continuation.yield() }
            completion()
        }
        let store = store
        continuation.onTermination = { _ in store.stop(query) }
        store.execute(query)
        return stream
    }

    // MARK: - Queries

    private func predicate(for filter: WorkoutFilter, before: Date?) -> NSPredicate {
        var parts: [NSPredicate] = []
        if let before {
            parts.append(NSPredicate(format: "%K < %@", HKPredicateKeyPathStartDate, before as NSDate))
        }
        if let range = filter.dateRange {
            parts.append(HKQuery.predicateForSamples(withStart: range.start, end: range.end, options: .strictStartDate))
        }
        if !filter.kinds.isEmpty {
            let types = filter.kinds.flatMap(ActivityTypeMapping.activityTypes(for:))
            let kindPredicates = types.map { HKQuery.predicateForWorkouts(with: $0) }
            // `.other` covers every activity type not mapped to a named kind.
            let otherPredicate = filter.kinds.contains(.other)
                ? NSCompoundPredicate(notPredicateWithSubpredicate: NSCompoundPredicate(
                    orPredicateWithSubpredicates: ActivityTypeMapping.allMappedTypes.map { HKQuery.predicateForWorkouts(with: $0) }))
                : nil
            parts.append(NSCompoundPredicate(orPredicateWithSubpredicates: kindPredicates + [otherPredicate].compactMap { $0 }))
        }
        if !filter.sourceBundleIdentifiers.isEmpty {
            let sources = knownSources.withLock { known in Set(filter.sourceBundleIdentifiers.compactMap { known[$0] }) }
            parts.append(HKQuery.predicateForObjects(from: sources))
        }
        return NSCompoundPredicate(andPredicateWithSubpredicates: parts)
    }

    public func workout(id: UUID) async throws -> WorkoutSummary? {
        try await healthKitWorkout(id: id).map(Self.summary(of:))
    }

    func healthKitWorkout(id: UUID) async throws -> HKWorkout? {
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.workout(HKQuery.predicateForObject(with: id))],
            sortDescriptors: [],
            limit: 1
        )
        do {
            return try await descriptor.result(for: store).first
        } catch let error as HKError where error.code == .errorDatabaseInaccessible {
            throw WorkoutWriteError.healthLocked
        }
    }

    /// Samples linked to the workout; if the Source App didn't link any, samples from the same app during the workout.
    private func samples(of type: HKQuantityType, during workout: HKWorkout) async throws -> [MeasurementSample] {
        let linked = try await seriesSamples(of: type, predicate: HKQuery.predicateForObjects(from: workout))
        // Apple Watch records walking speed all day, so only a workout's own samples count.
        if !linked.isEmpty || type == HKQuantityType(.walkingSpeed) { return linked }
        let duringWorkout = NSCompoundPredicate(andPredicateWithSubpredicates: [
            HKQuery.predicateForSamples(withStart: workout.startDate, end: workout.endDate, options: .strictStartDate),
            HKQuery.predicateForObjects(from: [workout.sourceRevision.source]),
        ])
        return try await seriesSamples(of: type, predicate: duringWorkout)
    }

    private func seriesSamples(of type: HKQuantityType, predicate: NSPredicate) async throws -> [MeasurementSample] {
        let unit = Self.baseUnit(for: type)
        let descriptor = HKQuantitySeriesSampleQueryDescriptor(predicate: .quantitySample(type: type, predicate: predicate))
        var samples: [MeasurementSample] = []
        for try await result in descriptor.results(for: store) {
            samples.append(MeasurementSample(date: result.dateInterval.start, value: result.quantity.doubleValue(for: unit)))
        }
        return samples
    }

    private func route(of workout: HKWorkout) async throws -> [RoutePoint] {
        let routes = try await HKSampleQueryDescriptor(
            predicates: [.workoutRoute(HKQuery.predicateForObjects(from: workout))],
            sortDescriptors: [SortDescriptor(\.startDate)]
        ).result(for: store)

        var points: [RoutePoint] = []
        for route in routes {
            for try await location in HKWorkoutRouteQueryDescriptor(route).results(for: store) {
                points.append(RoutePoint(
                    date: location.timestamp,
                    latitude: location.coordinate.latitude,
                    longitude: location.coordinate.longitude,
                    altitudeMeters: location.verticalAccuracy >= 0 ? location.altitude : nil
                ))
            }
        }
        return points
    }

    // MARK: - Mapping

    private static func baseUnit(for type: HKQuantityType) -> HKUnit {
        switch type {
        case HKQuantityType(.heartRate), HKQuantityType(.cyclingCadence): .count().unitDivided(by: .minute())
        case HKQuantityType(.cyclingPower), HKQuantityType(.runningPower): .watt()
        default: .meter().unitDivided(by: .second())
        }
    }

    static func summary(of workout: HKWorkout) -> WorkoutSummary {
        let bpm = HKUnit.count().unitDivided(by: .minute())
        func statistics(_ identifier: HKQuantityTypeIdentifier) -> HKStatistics? {
            workout.statistics(for: HKQuantityType(identifier))
        }
        let power = statistics(.cyclingPower) ?? statistics(.runningPower)
        let distance = distanceTypes.lazy.compactMap { workout.statistics(for: $0)?.sumQuantity() }.first
        let isIndoor = (workout.metadata?[HKMetadataKeyIndoorWorkout] as? Bool) ?? false
        let source = workout.sourceRevision.source
        // Apple Health leaves pauses out of a Workout's duration.
        let paused = workout.endDate.timeIntervalSince(workout.startDate) - workout.duration
        let climb = workout.metadata?[HKMetadataKeyElevationAscended] as? HKQuantity

        return WorkoutSummary(
            id: workout.uuid,
            kind: ActivityTypeMapping.kind(for: workout.workoutActivityType),
            typeName: ActivityTypeMapping.name(for: workout.workoutActivityType, indoor: isIndoor),
            start: workout.startDate,
            end: workout.endDate,
            isIndoor: isIndoor,
            source: SourceApp(bundleIdentifier: source.bundleIdentifier, name: source.name),
            distanceMeters: distance?.doubleValue(for: .meter()),
            activeEnergyKilocalories: statistics(.activeEnergyBurned)?.sumQuantity()?.doubleValue(for: .kilocalorie()),
            averageHeartRate: statistics(.heartRate)?.averageQuantity()?.doubleValue(for: bpm),
            maximumHeartRate: statistics(.heartRate)?.maximumQuantity()?.doubleValue(for: bpm),
            averagePowerWatts: power?.averageQuantity()?.doubleValue(for: .watt()),
            maximumPowerWatts: power?.maximumQuantity()?.doubleValue(for: .watt()),
            averageCadence: statistics(.cyclingCadence)?.averageQuantity()?.doubleValue(for: bpm),
            pausedDuration: paused >= 1 ? paused : nil,
            elevationGainMeters: climb?.doubleValue(for: .meter()),
            syncIdentifier: workout.metadata?[HKMetadataKeySyncIdentifier] as? String,
            isMerge: (workout.metadata?[mergeMetadataKey] as? Bool) ?? false
        )
    }
}
#endif
