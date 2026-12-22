import Core
import FITCodec
import Foundation
import GarminClient
import HealthStore
import StravaClient

/// Runs an approved Import: for each Garmin Activity, download its FIT file into Staging (for a
/// Strava Activity, its streams), read it, save the Workout to Apple Health, then delete the staged file. A Merge loads every
/// record of its Duplicate Group, saves the merged Workout, deletes HealthSync's earlier Workouts
/// and puts other apps' on the Cleanup Checklist.
///
/// Each approved Import is a Transfer; finished Transfers stay as history until removed.
/// The queue is saved after every step, so an Import interrupted by the app closing picks up
/// where it stopped on the next run. It pauses, rather than failing items, for problems that
/// affect every item: a rejected Garmin key, revoked Strava access, rate limits, a locked iPhone or
/// missing permission.
public actor ImportQueue {
    public struct Item: Codable, Sendable, Hashable, Identifiable {
        public enum Status: Codable, Sendable, Hashable {
            case pending
            case imported
            case failed(String)
        }

        public enum Action: Codable, Sendable, Hashable {
            case importGarmin(GarminActivity)
            case importStrava(StravaActivity)
            case merge(MergeRequest)
        }

        public var action: Action
        public var status: Status

        public init(action: Action, status: Status = .pending) {
            self.action = action
            self.status = status
        }

        public var id: String {
            switch action {
            case .importGarmin(let activity): "import:" + activity.syncIdentifier
            case .importStrava(let activity): "import:" + activity.syncIdentifier
            case .merge(let request): request.id
            }
        }

        /// The Garmin Activity this item imports or merges, if any.
        public var garminActivity: GarminActivity? {
            switch action {
            case .importGarmin(let activity): activity
            case .importStrava: nil
            case .merge(let request): request.garmin
            }
        }

        /// The Strava Activity this item imports or merges, if any.
        public var stravaActivity: StravaActivity? {
            switch action {
            case .importGarmin: nil
            case .importStrava(let activity): activity
            case .merge(let request): request.strava
            }
        }

        public var garminID: Int64? { garminActivity?.id }
        public var stravaID: Int64? { stravaActivity?.id }

        /// Where the data comes from: Garmin for its imports and the Merges it's part of, Strava for its
        /// imports and Merges without Garmin, and `nil` for Merges of Apple Health Workouts alone.
        public var service: Service? {
            switch action {
            case .importGarmin: .garmin
            case .importStrava: .strava
            case .merge(let request): request.garmin != nil ? .garmin : request.strava != nil ? .strava : nil
            }
        }
        public var isMerge: Bool { if case .merge = action { true } else { false } }

        /// The Summary to show for it: the Garmin Activity's, or the best Workout's.
        public var summary: WorkoutSummary {
            switch action {
            case .importGarmin(let activity): activity.summary
            case .importStrava(let activity): activity.summary
            case .merge(let request): request.priority.sorted(request.records).first?.summary ?? request.workouts[0]
            }
        }

        /// The Garmin or Strava name when there is one, otherwise the type.
        public var title: String {
            let names = [garminActivity?.name, stravaActivity?.name].compactMap { $0 }
            return names.first { !$0.isEmpty } ?? garminActivity?.typeName ?? stravaActivity?.typeName ?? summary.typeName
        }
    }

    /// One approved Import: the Activities chosen in one Preview, kept as history after it finishes.
    public struct Transfer: Codable, Sendable, Hashable, Identifiable {
        public var id: UUID
        public var created: Date
        public var items: [Item]

        public init(id: UUID = UUID(), created: Date, items: [Item]) {
            self.id = id
            self.created = created
            self.items = items
        }

        public var pending: [Item] { items.filter { $0.status == .pending } }
        public var imported: [Item] { items.filter { $0.status == .imported } }
        public var failed: [Item] { items.filter { if case .failed = $0.status { true } else { false } } }
        public var hasPending: Bool { items.contains { $0.status == .pending } }
        public var hasFailures: Bool { !failed.isEmpty }
    }

    public struct State: Codable, Sendable, Hashable {
        /// Oldest first; Transfers run in this order.
        public var transfers: [Transfer] = []

        public init(transfers: [Transfer] = []) {
            self.transfers = transfers
        }

        public var items: [Item] { transfers.flatMap(\.items) }
        public var pending: [Item] { items.filter { $0.status == .pending } }
        public var importedCount: Int { items.filter { $0.status == .imported }.count }
        public var failed: [Item] { transfers.flatMap(\.failed) }
        public var hasPending: Bool { transfers.contains(where: \.hasPending) }
        public var hasFailures: Bool { transfers.contains(where: \.hasFailures) }
        /// Garmin activity IDs waiting to be imported or merged.
        public var queuedIDs: Set<Int64> { Set(pending.compactMap(\.garminID)) }
        /// Strava activity IDs waiting to be imported or merged.
        public var queuedStravaIDs: Set<Int64> { Set(pending.compactMap(\.stravaID)) }
        /// Transfers still importing.
        public var running: [Transfer] { transfers.filter(\.hasPending) }
        /// Finished Transfers, newest first.
        public var history: [Transfer] { transfers.filter { !$0.hasPending }.reversed() }
    }

    public enum Pause: Sendable, Hashable {
        case keyRejected
        case rateLimited
        case stravaRevoked
        case stravaRateLimited
        case healthLocked
        case notAuthorized

        public var message: String {
            switch self {
            case .keyRejected: "Garmin didn't accept your key. Replace it in Settings › Garmin Connect to continue."
            case .rateLimited: "Garmin asked HealthSync to slow down. The Import will continue in a few minutes."
            case .stravaRevoked: "Strava no longer allows HealthSync access. Connect again in Settings › Strava to continue."
            case .stravaRateLimited: "HealthSync reached Strava's limit on requests. The Import will continue in a few minutes."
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
    private let strava: (any StravaActivityService)?
    private let store: any WorkoutStore & WorkoutWriter
    private let checklist: CleanupChecklist?
    private let staging: Staging
    private let fileURL: URL?
    private var isRunning = false

    /// - Parameter fileURL: where the queue is kept between launches, or `nil` to keep it in memory.
    /// - Parameter checklist: where Workouts replaced by a Merge are listed for the user to delete.
    /// - Parameter strava: where Strava Activities come from; `nil` while Strava isn't connected.
    public init(service: any GarminActivityService, strava: (any StravaActivityService)? = nil,
                writer: any WorkoutStore & WorkoutWriter, staging: Staging, fileURL: URL?, checklist: CleanupChecklist? = nil) {
        self.service = service
        self.strava = strava
        self.store = writer
        self.checklist = checklist
        self.staging = staging
        self.fileURL = fileURL
        state = fileURL
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode(State.self, from: $0) } ?? State()
    }

    public static var defaultFileURL: URL {
        URL.applicationSupportDirectory.appending(path: "ImportQueue.json")
    }

    /// Finished Transfers without failures are dropped from the history after this long.
    public static let historyLifetime: TimeInterval = 90 * 86_400

    /// Adds approved Imports and Merges as a new Transfer. An item that failed in an earlier
    /// Transfer is tried again here, so its old failure is dropped.
    public func enqueue(_ actions: [Item.Action], now: Date = .now) {
        let queued = Set(state.pending.map(\.id))
        let new = actions.map { Item(action: $0) }.filter { !queued.contains($0.id) }
        guard !new.isEmpty else { return }
        let ids = Set(new.map(\.id))
        for index in state.transfers.indices {
            state.transfers[index].items.removeAll { ids.contains($0.id) }
        }
        state.transfers.removeAll { $0.items.isEmpty }
        state.transfers.append(Transfer(created: now, items: new))
        removeExpired(now: now)
    }

    /// Adds Garmin Activities to import as a new Transfer.
    public func enqueue(_ activities: [GarminActivity], now: Date = .now) {
        enqueue(activities.map(Item.Action.importGarmin), now: now)
    }

    /// Drops everything still waiting, and its staged files. Already imported Workouts stay in Apple Health.
    public func cancelPending() {
        for item in state.pending {
            if let id = item.garminID { staging.removeGarminFIT(id) }
            if let id = item.stravaID { staging.removeStravaStreams(id) }
        }
        for index in state.transfers.indices {
            state.transfers[index].items.removeAll { $0.status == .pending }
        }
        state.transfers.removeAll { $0.items.isEmpty }
        save()
    }

    /// Tries failed Activities of a Transfer again: those in `itemIDs`, or all of them.
    public func retry(_ transferID: UUID, itemIDs: Set<String>? = nil) {
        guard let index = state.transfers.firstIndex(where: { $0.id == transferID }) else { return }
        for item in state.transfers[index].items.indices {
            guard case .failed = state.transfers[index].items[item].status else { continue }
            if let itemIDs, !itemIDs.contains(state.transfers[index].items[item].id) { continue }
            state.transfers[index].items[item].status = .pending
        }
        save()
    }

    /// Removes a finished Transfer from the history. Its Workouts stay in Apple Health.
    public func remove(_ transferID: UUID) {
        state.transfers.removeAll { $0.id == transferID && !$0.hasPending }
        save()
    }

    /// Removes every finished Transfer from the history.
    public func removeHistory() {
        state.transfers.removeAll { !$0.hasPending }
        save()
    }

    /// Drops finished Transfers without failures older than `historyLifetime`.
    public func removeExpired(now: Date = .now) {
        state.transfers.removeAll {
            !$0.hasPending && !$0.hasFailures && now.timeIntervalSince($0.created) > Self.historyLifetime
        }
        save()
    }

    /// Imports every pending item in order, reporting the state after each one.
    /// Returns early, leaving the rest pending, when it must pause or is cancelled.
    public func run(progress: @escaping @Sendable (State) async -> Void = { _ in }) async -> Outcome {
        guard !isRunning else { return .finished }
        isRunning = true
        defer { isRunning = false }

        while let (transfer, index) = nextPending() {
            if Task.isCancelled { return .cancelled }
            let action = state.transfers[transfer].items[index].action
            do {
                switch action {
                case .importGarmin(let activity): try await importActivity(activity)
                case .importStrava(let activity): try await importStrava(activity)
                case .merge(let request): try await merge(request)
                }
                state.transfers[transfer].items[index].status = .imported
            } catch is CancellationError {
                return .cancelled
            } catch let pause as PauseError {
                return .paused(pause.reason)
            } catch {
                state.transfers[transfer].items[index].status = .failed(error.localizedDescription)
            }
            save()
            await progress(state)
        }
        return .finished
    }

    private func nextPending() -> (Int, Int)? {
        for (transfer, value) in state.transfers.enumerated() {
            if let index = value.items.firstIndex(where: { $0.status == .pending }) { return (transfer, index) }
        }
        return nil
    }

    private struct PauseError: Error {
        var reason: Pause
    }

    private func importActivity(_ activity: GarminActivity) async throws {
        let recording = try await garminRecording(activity)
        try await saveWorkout(GarminImport.newWorkout(activity, recording: recording))
        staging.removeGarminFIT(activity.id)
    }

    private func importStrava(_ activity: StravaActivity) async throws {
        let recording = try await stravaRecording(activity)
        try await saveWorkout(StravaImport.newWorkout(activity, measurements: recording.measurements, route: recording.route,
                                                      activeEnergyKilocalories: recording.activeEnergyKilocalories))
        staging.removeStravaStreams(activity.id)
    }

    private func merge(_ request: MergeRequest) async throws {
        var data: [String: RecordData] = [:]
        for record in request.candidates {
            switch record {
            case .garmin(let activity):
                let recording = try await garminRecording(activity)
                data[record.id] = RecordData(summary: activity.summary, measurements: recording.measurements, route: recording.route)
            case .strava(let activity):
                let recording = try await stravaRecording(activity)
                var summary = activity.summary
                summary.activeEnergyKilocalories = recording.activeEnergyKilocalories
                data[record.id] = RecordData(summary: summary, measurements: recording.measurements, route: recording.route)
            case .workout(let workout):
                do {
                    // A Workout deleted since the Preview has nothing to give; the rest are used instead.
                    guard try await store.workout(id: workout.id) != nil else { continue }
                    async let measurements = store.measurements(for: workout.id)
                    async let route = store.route(for: workout.id)
                    data[record.id] = RecordData(summary: workout, measurements: try await measurements, route: try await route)
                } catch WorkoutWriteError.healthLocked {
                    throw PauseError(reason: .healthLocked)
                }
            }
        }
        guard let workout = MergePlanner.workout(for: request, data: data) else { throw ImportError.nothingToMerge }
        try await saveWorkout(workout)
        do {
            try await store.deleteOwnWorkouts(request.ownWorkoutsToDelete.map(\.id))
        } catch WorkoutWriteError.healthLocked {
            throw PauseError(reason: .healthLocked)
        }
        await checklist?.add(request.replacedWorkouts)
        if let garmin = request.garmin { staging.removeGarminFIT(garmin.id) }
        if let strava = request.strava { staging.removeStravaStreams(strava.id) }
    }

    /// The Strava Activity's streams, read. Downloaded into Staging first unless they're already there.
    private func stravaRecording(_ activity: StravaActivity) async throws -> StravaRecording {
        if let staged = staging.stravaStreams(activity.id),
           let recording = try? JSONDecoder().decode(StravaRecording.self, from: staged) {
            return recording
        }
        guard let strava else { throw PauseError(reason: .stravaRevoked) }
        let recording: StravaRecording
        do {
            recording = try await strava.recording(of: activity)
        } catch StravaError.accessRevoked {
            throw PauseError(reason: .stravaRevoked)
        } catch StravaError.rateLimited {
            throw PauseError(reason: .stravaRateLimited)
        }
        try staging.storeStravaStreams(JSONEncoder().encode(recording), id: activity.id)
        return recording
    }

    /// The Garmin Activity's FIT file, read. Downloaded into Staging first unless it's already there.
    private func garminRecording(_ activity: GarminActivity) async throws -> FITActivity {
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
        do {
            return try FITActivity(fitData: data)
        } catch {
            // A file that can't be read won't get better by downloading it again later.
            staging.removeGarminFIT(activity.id)
            throw ImportError.unreadableFile
        }
    }

    private func saveWorkout(_ workout: NewWorkout) async throws {
        do {
            try await store.save(workout)
        } catch WorkoutWriteError.healthLocked {
            throw PauseError(reason: .healthLocked)
        } catch WorkoutWriteError.notAuthorized {
            throw PauseError(reason: .notAuthorized)
        }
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
    case nothingToMerge

    public var errorDescription: String? {
        switch self {
        case .unreadableFile: "Garmin's file for this activity couldn't be read."
        case .nothingToMerge: "None of this activity's copies could be read, so there was nothing to merge."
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
