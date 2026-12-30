import Core
import Foundation

/// A `WorkoutStore` held in memory, for tests and SwiftUI previews.
public actor InMemoryWorkoutStore: WorkoutStore {
    public private(set) var workoutsByID: [UUID: WorkoutSummary]
    private var measurementsByID: [UUID: [MeasurementSeries]]
    private var routesByID: [UUID: [RoutePoint]]
    private var pausesByID: [UUID: [DateInterval]] = [:]
    private var lapsByID: [UUID: [DateInterval]] = [:]
    private var swimsByID: [UUID: SwimDetails] = [:]
    private let preferences: UnitPreferences
    private var continuations: [UUID: AsyncStream<Void>.Continuation] = [:]
    /// Whether saving is allowed; tests turn it off to check what happens when the user says no.
    public var allowsWriting = true
    /// Makes the next saves fail with this error, for tests.
    public var nextSaveErrors: [WorkoutWriteError] = []

    public init(
        workouts: [WorkoutSummary] = [],
        measurements: [UUID: [MeasurementSeries]] = [:],
        routes: [UUID: [RoutePoint]] = [:],
        unitPreferences: UnitPreferences = .metric
    ) {
        self.workoutsByID = Dictionary(uniqueKeysWithValues: workouts.map { ($0.id, $0) })
        self.measurementsByID = measurements
        self.routesByID = routes
        self.preferences = unitPreferences
    }

    /// A store filled with generated sample data.
    public init(sample: SampleWorkouts) {
        self.init(
            workouts: sample.workouts,
            measurements: sample.measurements,
            routes: sample.routes
        )
    }

    public func requestReadAuthorization() async throws {}

    public func sourceApps() async throws -> [SourceApp] {
        Set(workoutsByID.values.map(\.source)).sorted { $0.name < $1.name }
    }

    public func workouts(matching filter: WorkoutFilter, before: Date?, limit: Int) async throws -> WorkoutPage {
        let matching = workoutsByID.values
            .filter { workout in
                filter.matches(workout) && (before.map { workout.start < $0 } ?? true)
            }
            .sorted { $0.start > $1.start }
        let page = Array(matching.prefix(limit))
        let nextCursor = matching.count > limit ? page.last?.start : nil
        return WorkoutPage(workouts: page, nextCursor: nextCursor)
    }

    public func measurements(for workoutID: UUID) async throws -> [MeasurementSeries] {
        (measurementsByID[workoutID] ?? []).filter { !$0.isEmpty }
    }

    public func workout(id: UUID) async throws -> WorkoutSummary? {
        workoutsByID[id]
    }

    public func route(for workoutID: UUID) async throws -> [RoutePoint] {
        routesByID[workoutID] ?? []
    }

    public func pauses(for workoutID: UUID) async throws -> [DateInterval] {
        pausesByID[workoutID] ?? []
    }

    public func laps(for workoutID: UUID) async throws -> [DateInterval] {
        lapsByID[workoutID] ?? []
    }

    public func swim(for workoutID: UUID) async throws -> SwimDetails? {
        swimsByID[workoutID]
    }

    public func unitPreferences() async throws -> UnitPreferences { preferences }

    public nonisolated func changes() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        let id = UUID()
        Task { await self.register(continuation, id: id) }
        continuation.onTermination = { _ in Task { await self.unregister(id) } }
        return stream
    }

    /// Adds or replaces a Workout and notifies `changes()` listeners.
    public func save(_ workout: WorkoutSummary, measurements: [MeasurementSeries] = [], route: [RoutePoint] = [],
                     pauses: [DateInterval] = [], laps: [DateInterval] = [], swim: SwimDetails? = nil) {
        swimsByID[workout.id] = swim
        lapsByID[workout.id] = laps
        pausesByID[workout.id] = pauses
        workoutsByID[workout.id] = workout
        measurementsByID[workout.id] = measurements
        routesByID[workout.id] = route
        continuations.values.forEach { $0.yield() }
    }

    public func setAllowsWriting(_ allowed: Bool) { allowsWriting = allowed }
    public func failNextSaves(with errors: [WorkoutWriteError]) { nextSaveErrors = errors }

    public func delete(_ workoutID: UUID) {
        workoutsByID[workoutID] = nil
        measurementsByID[workoutID] = nil
        routesByID[workoutID] = nil
        pausesByID[workoutID] = nil
        lapsByID[workoutID] = nil
        swimsByID[workoutID] = nil
        continuations.values.forEach { $0.yield() }
    }

    private func register(_ continuation: AsyncStream<Void>.Continuation, id: UUID) {
        continuations[id] = continuation
    }

    private func unregister(_ id: UUID) {
        continuations[id] = nil
    }
}

extension InMemoryWorkoutStore: WorkoutWriter {
    public func requestWriteAuthorization(_ reason: WriteRequestReason) async throws {}

    public func canWriteWorkouts() async -> Bool { allowsWriting }

    public func writeAccess() async -> WriteAccess {
        WriteAccess(workouts: allowsWriting, measurements: allowsWriting, routes: allowsWriting)
    }

    public func save(_ workout: NewWorkout) async throws {
        guard allowsWriting else { throw WorkoutWriteError.notAuthorized }
        if !nextSaveErrors.isEmpty { throw nextSaveErrors.removeFirst() }
        let existing = workoutsByID.values.first { $0.syncIdentifier == workout.syncIdentifier }
        if let existing { delete(existing.id) }
        func series(_ kind: MeasurementKind) -> MeasurementSeries? { workout.measurements.first { $0.kind == kind } }
        let summary = WorkoutSummary(
            id: UUID(), kind: workout.kind,
            typeName: workout.isIndoor && [.cycling, .running, .walking, .rowing].contains(workout.kind) ? "Indoor \(workout.kind.displayName)" : workout.kind.displayName,
            start: workout.start, end: workout.end, isIndoor: workout.isIndoor, source: .healthSync,
            distanceMeters: workout.distanceMeters, activeEnergyKilocalories: workout.activeEnergyKilocalories,
            averageHeartRate: series(.heartRate)?.average, maximumHeartRate: series(.heartRate)?.maximum,
            averagePowerWatts: series(.power)?.average, maximumPowerWatts: series(.power)?.maximum,
            averageCadence: series(.cadence)?.average,
            pausedDuration: workout.pauses.isEmpty ? nil : workout.pauses.reduce(0) { $0 + $1.duration },
            elevationGainMeters: workout.elevationGainMeters, syncIdentifier: workout.syncIdentifier,
            isMerge: workout.isMerge
        )
        save(summary, measurements: workout.measurements, route: workout.route, pauses: workout.pauses, laps: workout.laps,
             swim: workout.swim)
    }

    public func deleteOwnWorkouts(_ ids: [UUID]) async throws {
        for id in ids where workoutsByID[id]?.source == .healthSync { delete(id) }
    }
}
