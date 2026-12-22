import Core
import Foundation

/// Saving Workouts to Apple Health. HealthSync only ever creates Workouts, and deletes only its own;
/// it never edits or deletes other apps' (docs/adr/0003, 0005).
public protocol WorkoutWriter: Sendable {
    /// Asks the user for permission to save Workouts and their Measurements and routes.
    func requestWriteAuthorization() async throws
    /// Whether the user has allowed HealthSync to save Workouts. Unlike read access, Apple Health reveals this.
    func canWriteWorkouts() async -> Bool
    /// Saves a Workout with its Measurements and route. Saving the same sync identifier with a
    /// higher version replaces HealthSync's earlier Workout.
    func save(_ workout: NewWorkout) async throws
    /// Deletes Workouts HealthSync saved, with their samples and routes. Other apps' are left alone.
    func deleteOwnWorkouts(_ ids: [UUID]) async throws
}

public enum WorkoutWriteError: Error, Sendable, Equatable, LocalizedError {
    /// The user hasn't allowed HealthSync to save Workouts.
    case notAuthorized
    /// Apple Health can't be written while the iPhone is locked.
    case healthLocked
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .notAuthorized: "HealthSync isn't allowed to save workouts. Turn it on in Settings › Health › Data Access & Devices › HealthSync."
        case .healthLocked: "Apple Health is unavailable while your iPhone is locked."
        case .failed(let message): message
        }
    }
}
