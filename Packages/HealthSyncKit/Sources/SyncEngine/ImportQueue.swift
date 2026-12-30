import Core
import FITCodec
import Foundation
import GarminClient
import HealthStore
import StravaClient

/// Runs an approved Import: for each Garmin Activity, download its FIT file into Staging (for a
/// Strava Activity, its streams), read it, save the Workout to Apple Health, then delete the staged file. A Merge loads every
/// record of its Duplicate Group, saves the merged Workout, deletes HealthSync's earlier Workouts
/// and puts other apps' on the Cleanup Checklist. An Upload sends a FIT file to Strava (Garmin's original,
/// or one built from Apple Health) and waits for Strava to process it.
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
            case uploadStrava(UploadRequest)
        }

        public var action: Action
        public var status: Status
        /// Strava's upload, while Strava processes it, so an interrupted Upload checks it rather than sending again.
        public var uploadID: Int64?
        /// The Strava Activity an Upload made, or that Strava already had.
        public var stravaActivityID: Int64?
        /// Strava already had this Activity, so the Upload made none.
        public var wasOnStrava: Bool?

        public init(action: Action, status: Status = .pending) {
            self.action = action
            self.status = status
        }

        public var id: String {
            switch action {
            case .importGarmin(let activity): "import:" + activity.syncIdentifier
            case .importStrava(let activity): "import:" + activity.syncIdentifier
            case .merge(let request): request.id
            case .uploadStrava(let request): request.id
            }
        }

        /// Which Activity it's for: an Import and the Upload that follows it share one.
        public var activityID: String {
            switch action {
            case .importGarmin(let activity): activity.syncIdentifier
            case .importStrava(let activity): activity.syncIdentifier
            case .merge(let request): request.syncIdentifier
            case .uploadStrava(let request): request.syncIdentifier
            }
        }

        /// The Garmin Activity this item imports, merges or uploads the file of, if any.
        public var garminActivity: GarminActivity? {
            switch action {
            case .importGarmin(let activity): activity
            case .importStrava: nil
            case .merge(let request): request.garmin
            case .uploadStrava(let request): request.usesGarminFile ? request.garmin : nil
            }
        }

        /// The Strava Activity this item imports or merges, if any.
        public var stravaActivity: StravaActivity? {
            switch action {
            case .importGarmin: nil
            case .importStrava(let activity): activity
            case .merge(let request): request.strava
            case .uploadStrava: nil
            }
        }

        public var garminID: Int64? { garminActivity?.id }
        public var stravaID: Int64? { stravaActivity?.id }

        /// Where the data comes from: Garmin for its imports, the Merges it's part of and Uploads of its
        /// files, Strava for its imports and Merges without Garmin, and `nil` for Apple Health alone.
        public var service: Service? {
            switch action {
            case .importGarmin: .garmin
            case .importStrava: .strava
            case .merge(let request): request.garmin != nil ? .garmin : request.strava != nil ? .strava : nil
            case .uploadStrava(let request): request.usesGarminFile ? .garmin : nil
            }
        }
        public var isMerge: Bool { if case .merge = action { true } else { false } }
        public var isUpload: Bool { if case .uploadStrava = action { true } else { false } }
        /// The Upload this item makes, if it's one.
        public var upload: UploadRequest? { if case .uploadStrava(let request) = action { request } else { nil } }

        /// The Summary to show for it: the Garmin Activity's, or the best Workout's.
        public var summary: WorkoutSummary {
            switch action {
            case .importGarmin(let activity): activity.summary
            case .importStrava(let activity): activity.summary
            case .merge(let request): request.priority.sorted(request.records).first?.summary ?? request.workouts[0]
            case .uploadStrava(let request): request.summary
            }
        }

        /// The Garmin or Strava name when there is one, otherwise the type.
        public var title: String {
            let names = [garminActivity?.name, stravaActivity?.name].compactMap { $0 }
            return names.first { !$0.isEmpty } ?? upload?.name ?? garminActivity?.typeName ?? stravaActivity?.typeName ?? summary.typeName
        }
    }

    /// One approved Import: the Activities chosen in one Preview, kept as history after it finishes.
    public struct Transfer: Codable, Sendable, Hashable, Identifiable {
        public var id: UUID
        public var created: Date
        public var items: [Item]
        /// Queued by Auto-Sync rather than from a Preview; `nil` in Transfers saved before Auto-Sync.
        public var isAutoSync: Bool?

        public init(id: UUID = UUID(), created: Date, items: [Item], isAutoSync: Bool = false) {
            self.id = id
            self.created = created
            self.items = items
            self.isAutoSync = isAutoSync ? true : nil
        }

        public var pending: [Item] { items.filter { $0.status == .pending } }
        public var imported: [Item] { items.filter { $0.status == .imported } }
        public var failed: [Item] { items.filter { if case .failed = $0.status { true } else { false } } }
        public var uploads: [Item] { items.filter(\.isUpload) }
        /// Activities in it. One that's imported and uploaded is two items but counts once.
        public var activityCount: Int { Set(items.map(\.activityID)).count }
        /// Activities with nothing left to do.
        public var finishedActivityCount: Int { activityCount - Set(pending.map(\.activityID)).count }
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
        public var queuedIDs: Set<Int64> { Set(pending.filter { !$0.isUpload }.compactMap(\.garminID)) }
        /// Sync identifiers of Workouts waiting to upload to Strava.
        public var queuedUploads: Set<String> { Set(pending.compactMap(\.upload?.syncIdentifier)) }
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
        case stravaUploadNotAllowed
        case healthLocked
        case notAuthorized

        public var message: String {
            switch self {
            case .keyRejected: "Garmin didn't accept your key. Replace it in Settings › Garmin Connect to continue."
            case .rateLimited: "Garmin asked HealthSync to slow down. The Import will continue in a few minutes."
            case .stravaRevoked: "Strava no longer allows HealthSync access. Connect again in Settings › Strava to continue."
            case .stravaRateLimited: "HealthSync reached Strava's limit on requests. It will continue in a few minutes."
            case .stravaUploadNotAllowed: StravaError.uploadNotAllowed.localizedDescription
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
    private let uploadCheckInterval: Duration
    private var isRunning = false

    /// How many times to ask Strava whether it has processed an upload before giving up on it for now.
    public static let uploadChecks = 30

    /// - Parameter fileURL: where the queue is kept between launches, or `nil` to keep it in memory.
    /// - Parameter checklist: where Workouts replaced by a Merge are listed for the user to delete.
    /// - Parameter strava: where Strava Activities come from; `nil` while Strava isn't connected.
    /// - Parameter state: the state to start from when there's no file, e.g. an in-memory queue's when Services change.
    public init(service: any GarminActivityService, strava: (any StravaActivityService)? = nil,
                writer: any WorkoutStore & WorkoutWriter, staging: Staging, fileURL: URL?, checklist: CleanupChecklist? = nil,
                uploadCheckInterval: Duration = .seconds(2), state initial: State? = nil) {
        self.uploadCheckInterval = uploadCheckInterval
        self.service = service
        self.strava = strava
        self.store = writer
        self.checklist = checklist
        self.staging = staging
        self.fileURL = fileURL
        state = fileURL
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode(State.self, from: $0) } ?? initial ?? State()
    }

    public static var defaultFileURL: URL {
        URL.applicationSupportDirectory.appending(path: "ImportQueue.json")
    }

    /// Finished Transfers without failures are dropped from the history after this long.
    public static let historyLifetime: TimeInterval = 90 * 86_400

    /// Adds approved Imports and Merges as a new Transfer. An item that failed in an earlier
    /// Transfer is tried again here, so its old failure is dropped.
    /// - Parameter isAutoSync: Auto-Sync queued it, which the history shows.
    public func enqueue(_ actions: [Item.Action], now: Date = .now, isAutoSync: Bool = false) {
        let queued = Set(state.pending.map(\.id))
        let new = actions.map { Item(action: $0) }.filter { !queued.contains($0.id) }
        guard !new.isEmpty else { return }
        let ids = Set(new.map(\.id))
        for index in state.transfers.indices {
            state.transfers[index].items.removeAll { ids.contains($0.id) }
        }
        state.transfers.removeAll { $0.items.isEmpty }
        state.transfers.append(Transfer(created: now, items: new, isAutoSync: isAutoSync))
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
            let item = state.transfers[transfer].items[index]
            let position = ItemPosition(transfer: state.transfers[transfer].id, item: item.id)
            do {
                switch item.action {
                case .importGarmin(let activity): try await importActivity(activity)
                case .importStrava(let activity): try await importStrava(activity)
                case .merge(let request): try await merge(request)
                case .uploadStrava(let request): try await upload(request, at: position)
                }
                update(position) { $0.status = .imported }
            } catch is CancellationError {
                return .cancelled
            } catch let pause as PauseError {
                return .paused(pause.reason)
            } catch {
                update(position) { $0.status = .failed(error.localizedDescription) }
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

    /// Finds an item again after awaiting, as the Transfers around it may have changed.
    private struct ItemPosition {
        var transfer: UUID
        var item: String
    }

    private func update(_ position: ItemPosition, _ change: (inout Item) -> Void) {
        guard let transfer = state.transfers.firstIndex(where: { $0.id == position.transfer }),
              let item = state.transfers[transfer].items.firstIndex(where: { $0.id == position.item }) else { return }
        change(&state.transfers[transfer].items[item])
    }

    private func item(at position: ItemPosition) -> Item? {
        state.transfers.first { $0.id == position.transfer }?.items.first { $0.id == position.item }
    }

    private func importActivity(_ activity: GarminActivity) async throws {
        let recording = try await garminRecording(activity)
        try await saveWorkout(GarminImport.newWorkout(activity, recording: recording))
        // An Upload waiting in the queue sends the same file.
        if !state.pending.contains(where: { $0.isUpload && $0.garminID == activity.id }) {
            staging.removeGarminFIT(activity.id)
        }
    }

    private func importStrava(_ activity: StravaActivity) async throws {
        let recording = try await stravaRecording(activity)
        try await saveWorkout(StravaImport.newWorkout(activity, measurements: recording.measurements, route: recording.route,
                                                      activeEnergyKilocalories: recording.activeEnergyKilocalories, laps: recording.laps ?? []))
        staging.removeStravaStreams(activity.id)
    }

    private func merge(_ request: MergeRequest) async throws {
        var data: [String: RecordData] = [:]
        for record in request.candidates {
            switch record {
            case .garmin(let activity):
                let recording = try await garminRecording(activity)
                data[record.id] = RecordData(summary: activity.summary, measurements: recording.measurements, route: recording.route,
                                             pauses: GarminImport.pauses(activity, recording: recording), laps: recording.laps, swim: recording.swim)
            case .strava(let activity):
                let recording = try await stravaRecording(activity)
                var summary = activity.summary
                summary.activeEnergyKilocalories = recording.activeEnergyKilocalories
                data[record.id] = RecordData(summary: summary, measurements: recording.measurements, route: recording.route,
                                             laps: recording.laps ?? [])
            case .workout(let workout):
                do {
                    // A Workout deleted since the Preview has nothing to give; the rest are used instead.
                    guard try await store.workout(id: workout.id) != nil else { continue }
                    async let measurements = store.measurements(for: workout.id)
                    async let route = store.route(for: workout.id)
                    async let pauses = store.pauses(for: workout.id)
                    async let laps = store.laps(for: workout.id)
                    async let swim = store.swim(for: workout.id)
                    data[record.id] = RecordData(summary: workout, measurements: try await measurements, route: try await route,
                                                 pauses: try await pauses, laps: try await laps, swim: try await swim)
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
        try FITActivity(fitData: try await garminFIT(activity))
    }

    /// The Garmin Activity's FIT file, checked to be readable. Downloaded into Staging first unless it's already there.
    private func garminFIT(_ activity: GarminActivity) async throws -> Data {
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
        guard (try? FITActivity(fitData: data)) != nil else {
            // A file that can't be read won't get better by downloading it again later.
            staging.removeGarminFIT(activity.id)
            throw ImportError.unreadableFile
        }
        return data
    }

    // MARK: - Uploads

    /// Sends the Workout's file to Strava, unless an earlier run already did, then waits for Strava to
    /// process it. Strava finding a duplicate counts as done: the Activity is there.
    private func upload(_ request: UploadRequest, at position: ItemPosition) async throws {
        guard let strava else { throw PauseError(reason: .stravaRevoked) }
        var status: StravaUploadStatus
        if let id = item(at: position)?.uploadID {
            status = StravaUploadStatus(id: id, state: .processing)
        } else {
            let upload = StravaUpload(fitData: try await uploadFile(request), name: request.name,
                                      externalID: request.externalID, isTrainer: request.summary.isIndoor)
            status = try await stravaCall { try await strava.upload(upload) }
            update(position) { $0.uploadID = status.id }
            save()
        }
        var checks = 0
        while status.state == .processing {
            // Left to check again on the next try, rather than sending a second copy.
            guard checks < Self.uploadChecks else { throw UploadError.stillProcessing }
            checks += 1
            try await Task.sleep(for: uploadCheckInterval)
            let id = status.id
            status = try await stravaCall { try await strava.uploadStatus(id: id) }
        }
        switch status.state {
        case .ready(let activityID):
            update(position) { $0.stravaActivityID = activityID }
        case .duplicate(let activityID):
            update(position) {
                $0.stravaActivityID = activityID
                $0.wasOnStrava = true
            }
        case .failed(let message):
            update(position) { $0.uploadID = nil }
            throw UploadError.rejected(message)
        case .processing:
            break
        }
        if request.usesGarminFile, let garmin = request.garmin { staging.removeGarminFIT(garmin.id) }
    }

    /// Garmin's original file, or one built from the Workout in Apple Health.
    private func uploadFile(_ request: UploadRequest) async throws -> Data {
        if request.usesGarminFile, let garmin = request.garmin { return try await garminFIT(garmin) }
        guard let workout = request.workout else { throw UploadError.workoutMissing }
        do {
            guard let current = try await store.workout(id: workout.id) else { throw UploadError.workoutMissing }
            async let measurements = store.measurements(for: current.id)
            async let route = store.route(for: current.id)
            async let pauses = store.pauses(for: current.id)
            async let laps = store.laps(for: current.id)
            async let swim = store.swim(for: current.id)
            let recording = FITActivity(measurements: try await measurements, route: current.isIndoor ? [] : try await route,
                                        pauses: try await pauses, laps: try await laps, swim: try await swim)
            guard !recording.measurements.isEmpty || !recording.route.isEmpty else { throw UploadError.nothingRecorded }
            return try recording.fitData(sport: current.kind, isIndoor: current.isIndoor, distanceMeters: current.distanceMeters,
                                         activeEnergyKilocalories: current.activeEnergyKilocalories,
                                         elevationGainMeters: current.elevationGainMeters)
        } catch WorkoutWriteError.healthLocked {
            throw PauseError(reason: .healthLocked)
        }
    }

    private func stravaCall<T>(_ call: () async throws -> T) async throws -> T {
        do {
            return try await call()
        } catch StravaError.accessRevoked {
            throw PauseError(reason: .stravaRevoked)
        } catch StravaError.rateLimited {
            throw PauseError(reason: .stravaRateLimited)
        } catch StravaError.uploadNotAllowed {
            throw PauseError(reason: .stravaUploadNotAllowed)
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

public enum UploadError: Error, LocalizedError {
    case workoutMissing
    case nothingRecorded
    case stillProcessing
    case rejected(String)

    public var errorDescription: String? {
        switch self {
        case .workoutMissing: "This workout is no longer in Apple Health."
        case .nothingRecorded: "This workout has no heart rate, power, speed or route to upload."
        case .stillProcessing: "Strava is still processing this activity. Try again in a few minutes to check on it."
        case .rejected(let message): "Strava couldn't use the file: \(message)"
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
    /// The file's pauses, plus the time between stopping the timer and saving, when Garmin's elapsed time counts it.
    public static func pauses(_ activity: GarminActivity, recording: FITActivity) -> [DateInterval] {
        let known = recording.pauses.reduce(0) { $0 + $1.duration }
        guard let stopped = recording.stopped, let paused = activity.pausedDuration, paused - known >= 1,
              activity.end.timeIntervalSince(stopped) >= 1 else { return recording.pauses }
        let start = max(stopped, activity.end.addingTimeInterval(known - paused))
        return recording.pauses + [DateInterval(start: start, end: activity.end)]
    }

    public static func newWorkout(_ activity: GarminActivity, recording: FITActivity) -> NewWorkout {
        NewWorkout(
            kind: activity.kind,
            isIndoor: activity.isIndoor,
            start: activity.start,
            end: activity.end,
            distanceMeters: activity.distanceMeters,
            activeEnergyKilocalories: activity.activeEnergyKilocalories,
            elevationGainMeters: activity.elevationGainMeters,
            pauses: pauses(activity, recording: recording),
            laps: recording.laps,
            swim: recording.swim,
            // Apple Health keeps elevation in the route, not as its own Measurement.
            measurements: recording.measurements.filter { $0.kind != .altitude },
            route: activity.isIndoor ? [] : recording.route,
            syncIdentifier: activity.syncIdentifier
        )
    }
}
