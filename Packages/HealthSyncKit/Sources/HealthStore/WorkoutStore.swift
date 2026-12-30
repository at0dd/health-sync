import Core
import Foundation

/// One page of the Activities list, newest first.
public struct WorkoutPage: Sendable {
    public var workouts: [WorkoutSummary]
    /// Pass back as `before` to load the next (older) page; `nil` when there are no more.
    public var nextCursor: Date?

    public init(workouts: [WorkoutSummary], nextCursor: Date?) {
        self.workouts = workouts
        self.nextCursor = nextCursor
    }
}

/// Read access to Workouts in Apple Health. The live implementation is `HealthKitWorkoutStore`;
/// tests and SwiftUI previews use `InMemoryWorkoutStore`.
public protocol WorkoutStore: Sendable {
    /// Asks the user for read access. Apple Health never reveals whether read access was granted,
    /// so a denial looks like an empty store.
    func requestReadAuthorization() async throws

    /// Every Source App that has saved at least one Workout.
    func sourceApps() async throws -> [SourceApp]

    /// Workouts that started strictly before `before` (or the newest, when `nil`), newest first.
    func workouts(matching filter: WorkoutFilter, before: Date?, limit: Int) async throws -> WorkoutPage

    /// The Measurements recorded for a Workout, in no particular order. Kinds with no data are left out.
    /// Apple Health stores elevation only in the route, so `.altitude` may be missing here even when
    /// `route(for:)` has altitudes: use `MeasurementSeries.altitude(from:)` for that.
    func measurements(for workoutID: UUID) async throws -> [MeasurementSeries]

    /// One Workout's Summary, or `nil` when Apple Health no longer has it (or HealthSync can't read it).
    func workout(id: UUID) async throws -> WorkoutSummary?

    /// The Workout's route, or an empty array for workouts without one.
    func route(for workoutID: UUID) async throws -> [RoutePoint]

    /// When the Workout was paused, oldest first.
    func pauses(for workoutID: UUID) async throws -> [DateInterval]

    /// The Workout's laps, oldest first.
    func laps(for workoutID: UUID) async throws -> [DateInterval]

    /// A swim's pool length, lengths and strokes, or `nil` when there's none or it isn't a swim.
    func swim(for workoutID: UUID) async throws -> SwimDetails?

    func unitPreferences() async throws -> UnitPreferences

    /// Yields whenever Workouts are added or deleted in Apple Health.
    func changes() -> AsyncStream<Void>
}
