import Core
import FITCodec
import Foundation
import GarminClient
import HealthStore

/// Runs an approved Import: for each Garmin Activity, download its FIT file into Staging,
/// read it, save the Workout to Apple Health, then delete the staged file.
///
/// The queue is saved after every step, so an Import interrupted by the app closing picks up
/// where it stopped on the next run. It pauses, rather than failing items, for problems that
/// affect every item: a rejected Garmin key, Garmin rate limits, a locked iPhone or missing permission.
public actor ImportQueue {
    public struct Item: Codable, Sendable, Hashable, Identifiable {
        public enum Status: Codable, Sendable, Hashable {
            case pending
            case imported
            case failed(String)
        }

        public var activity: GarminActivity
        public var status: Status
        public var id: Int64 { activity.id }
    }

    public struct State: Codable, Sendable, Hashable {
        public var items: [Item] = []

        public init(items: [Item] = []) {
            self.items = items
        }

        public var pending: [Item] { items.filter { $0.status == .pending } }
        public var importedCount: Int { items.filter { $0.status == .imported }.count }
        public var failed: [Item] { items.filter { if case .failed = $0.status { true } else { false } } }
        public var hasPending: Bool { items.contains { $0.status == .pending } }
        public var queuedIDs: Set<Int64> { Set(pending.map(\.id)) }
    }

    public enum Pause: Sendable, Hashable {
        case keyRejected
        case rateLimited
        case healthLocked
        case notAuthorized

        public var message: String {
            switch self {
            case .keyRejected: "Garmin didn't accept your key. Replace it in Settings › Garmin Connect to continue."
            case .rateLimited: "Garmin asked HealthSync to slow down. The Import will continue in a few minutes."
            case .healthLocked: "Apple Health is unavailable while your iPhone is locked. The Import will continue when you unlock it."
            case .notAuthorized: WorkoutWriteError.notAuthorized.localizedDescription
            }
        }
    }

    public enum Outcome: Sendable, Hashable {
        case finished
        case paused(Pause)
        case cancelled
    }

    public private(set) var state: State
    private let service: any GarminActivityService
    private let writer: any WorkoutWriter
    private let staging: Staging
    private let fileURL: URL?
    private var isRunning = false

    /// - Parameter fileURL: where the queue is kept between launches, or `nil` to keep it in memory.
    public init(service: any GarminActivityService, writer: any WorkoutWriter, staging: Staging, fileURL: URL?) {
        self.service = service
        self.writer = writer
        self.staging = staging
        self.fileURL = fileURL
        state = fileURL
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode(State.self, from: $0) } ?? State()
    }

    public static var defaultFileURL: URL {
        URL.applicationSupportDirectory.appending(path: "ImportQueue.json")
    }

    /// Adds approved Activities. Results of a finished earlier Import are cleared first.
    public func enqueue(_ activities: [GarminActivity]) {
        if !state.hasPending { state.items = [] }
        let known = Set(state.items.map(\.id))
        state.items += activities.filter { !known.contains($0.id) }.map { Item(activity: $0, status: .pending) }
        save()
    }

    /// Drops everything still waiting, and its staged files. Already imported Workouts stay in Apple Health.
    public func cancelPending() {
        for item in state.pending { staging.removeGarminFIT(item.id) }
        state.items.removeAll { $0.status == .pending }
        save()
    }

    /// Clears the finished Import's results from the Transfers tab.
    public func clearFinished() {
        state.items.removeAll { $0.status != .pending }
        save()
    }

    /// Imports every pending item in order, reporting the state after each one.
    /// Returns early, leaving the rest pending, when it must pause or is cancelled.
    public func run(progress: @escaping @Sendable (State) async -> Void = { _ in }) async -> Outcome {
        guard !isRunning else { return .finished }
        isRunning = true
        defer { isRunning = false }

        while let index = state.items.firstIndex(where: { $0.status == .pending }) {
            if Task.isCancelled { return .cancelled }
            let activity = state.items[index].activity
            do {
                try await importActivity(activity)
                state.items[index].status = .imported
            } catch is CancellationError {
                return .cancelled
            } catch let pause as PauseError {
                return .paused(pause.reason)
            } catch {
                state.items[index].status = .failed(error.localizedDescription)
            }
            save()
            await progress(state)
        }
        return .finished
    }

    private struct PauseError: Error {
        var reason: Pause
    }

    private func importActivity(_ activity: GarminActivity) async throws {
        let data: Data
        if let staged = staging.garminFIT(activity.id) {
            data = staged
        } else {
            do {
                data = try await service.downloadFIT(activityID: activity.id)
            } catch GarminError.keyRejected {
                throw PauseError(reason: .keyRejected)
            } catch GarminError.rateLimited {
                throw PauseError(reason: .rateLimited)
            }
            try staging.storeGarminFIT(data, id: activity.id)
        }

        let recording: FITActivity
        do {
            recording = try FITActivity(fitData: data)
        } catch {
            // A file that can't be read won't get better by downloading it again later.
            staging.removeGarminFIT(activity.id)
            throw ImportError.unreadableFile
        }

        do {
            try await writer.save(GarminImport.newWorkout(activity, recording: recording))
        } catch WorkoutWriteError.healthLocked {
            throw PauseError(reason: .healthLocked)
        } catch WorkoutWriteError.notAuthorized {
            throw PauseError(reason: .notAuthorized)
        }
        staging.removeGarminFIT(activity.id)
    }

    private func save() {
        guard let fileURL else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(state).write(to: fileURL, options: .atomic)
        } catch {
            // The queue is rebuilt by importing again; Workouts already saved are recognised and skipped.
        }
    }
}

public enum ImportError: Error, LocalizedError {
    case unreadableFile

    public var errorDescription: String? {
        switch self {
        case .unreadableFile: "Garmin's file for this activity couldn't be read."
        }
    }
}

/// Turns a Garmin Activity and its FIT file into the Workout HealthSync saves.
public enum GarminImport {
    public static func newWorkout(_ activity: GarminActivity, recording: FITActivity) -> NewWorkout {
        NewWorkout(
            kind: activity.kind,
            isIndoor: activity.isIndoor,
            start: activity.start,
            end: activity.end,
            distanceMeters: activity.distanceMeters,
            activeEnergyKilocalories: activity.activeEnergyKilocalories,
            // Apple Health keeps elevation in the route, not as its own Measurement.
            measurements: recording.measurements.filter { $0.kind != .altitude },
            route: activity.isIndoor ? [] : recording.route,
            syncIdentifier: activity.syncIdentifier
        )
    }
}
