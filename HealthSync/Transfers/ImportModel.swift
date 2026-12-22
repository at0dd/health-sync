import Core
import Foundation
import GarminClient
import HealthStore
import Observation
import SyncEngine

/// Imports from Garmin into Apple Health: building the Preview, running the approved Import
/// while the app is open, and resuming it on the next launch (docs/design.md › M2 › PR 3).
@Observable
final class ImportModel {
    /// The Import queue's items: what's waiting, what's done, what failed.
    private(set) var state = ImportQueue.State()
    private(set) var isRunning = false
    /// Why the Import stopped before finishing, until it runs again.
    private(set) var pause: ImportQueue.Pause?
    /// Garmin Connect saved a Workout to Apple Health after HealthSync started importing:
    /// its own sync is probably still on, which will create duplicates.
    private(set) var garminConnectStillSyncing = false

    typealias Store = any WorkoutStore & WorkoutWriter
    private let store: Store
    private let garmin: GarminConnection
    private let staging: Staging
    private let queueURL: URL?
    private let defaults: UserDefaults
    private var queue: ImportQueue?
    private var runTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?

    /// After Garmin rate-limits an Import, wait this long before trying again by itself.
    static let rateLimitPause: Duration = .seconds(5 * 60)
    static let garminConnectBundleID = "com.garmin.connect.mobile"
    private static let firstImportKey = "import.firstImportedAt"

    init(store: Store, garmin: GarminConnection, staging: Staging, queueURL: URL?, defaults: UserDefaults = .standard) {
        self.store = store
        self.garmin = garmin
        self.staging = staging
        self.queueURL = queueURL
        self.defaults = defaults
    }

    var hasPending: Bool { state.hasPending }
    /// A Transfer in the history has rides that couldn't be imported.
    var hasFailures: Bool { state.hasFailures }
    var total: Int { state.running.reduce(0) { $0 + $1.items.count } }
    var finishedCount: Int { total - state.pending.count }
    /// The Activity being imported now.
    var current: GarminActivity? { isRunning ? state.pending.first?.activity : nil }

    /// Call at launch and whenever the Garmin key changes: picks up the saved queue and resumes it.
    func garminChanged() async {
        runTask?.cancel()
        await runTask?.value
        let service: any GarminActivityService = garmin.activityService() ?? UnavailableGarmin()
        let queue = ImportQueue(service: service, writer: store, staging: staging, fileURL: queueURL)
        self.queue = queue
        await queue.removeExpired()
        state = await queue.state
        pause = nil
        resume()
    }

    /// Continues a waiting Import, e.g. when the app comes back to the foreground.
    func resume() {
        guard let queue, state.hasPending, runTask == nil, garmin.activityService() != nil else { return }
        retryTask?.cancel()
        isRunning = true
        pause = nil
        // The model lives as long as the app, so the task can hold it.
        runTask = Task {
            let outcome = await queue.run { [weak self] state in await self?.update(state) }
            await finish(outcome, state: await queue.state)
        }
    }

    private func update(_ state: ImportQueue.State) {
        self.state = state
        if state.importedCount > 0, defaults.object(forKey: Self.firstImportKey) == nil {
            defaults.set(Date.now, forKey: Self.firstImportKey)
        }
    }

    private func finish(_ outcome: ImportQueue.Outcome, state: ImportQueue.State) async {
        update(state)
        runTask = nil
        isRunning = false
        switch outcome {
        case .paused(let reason):
            pause = reason
            if reason == .keyRejected { await garmin.markKeyRejected() }
            if reason == .rateLimited {
                retryTask = Task { [weak self] in
                    try? await Task.sleep(for: Self.rateLimitPause)
                    guard !Task.isCancelled else { return }
                    self?.resume()
                }
            }
        case .finished, .cancelled:
            break
        }
        await checkGarminConnectSync()
    }

    /// Stops the Import and drops what hasn't been imported yet.
    func cancel() async {
        runTask?.cancel()
        await runTask?.value
        await queue?.cancelPending()
        if let queue { state = await queue.state }
        pause = nil
    }

    /// Tries a Transfer's failed rides again: those in `itemIDs`, or all of them.
    func retry(_ transfer: ImportQueue.Transfer, itemIDs: Set<Int64>? = nil) async {
        guard let queue else { return }
        await queue.retry(transfer.id, itemIDs: itemIDs)
        state = await queue.state
        resume()
    }

    /// Removes a finished Transfer from the history.
    func remove(_ transfer: ImportQueue.Transfer) async {
        guard let queue else { return }
        await queue.remove(transfer.id)
        state = await queue.state
    }

    /// Removes every finished Transfer from the history.
    func clearHistory() async {
        guard let queue else { return }
        await queue.removeHistory()
        state = await queue.state
    }

    // MARK: - Preview

    /// Lists Garmin Activities in `range` and checks each against Apple Health.
    func buildPreview(range: DateInterval) async throws -> ImportPreview {
        guard let service = garmin.activityService() else { throw GarminError.keyRejected }
        async let garminActivities = service.allActivities(from: range.start, to: range.end)
        async let workouts = workouts(in: range)
        return ImportPreview(garmin: try await garminActivities, workouts: try await workouts, queued: state.queuedIDs)
    }

    /// Every Workout in Apple Health over `range`, widened by a day so Activities near the edges still match.
    private func workouts(in range: DateInterval) async throws -> [WorkoutSummary] {
        let filter = WorkoutFilter(dateRange: DateInterval(start: range.start.addingTimeInterval(-86_400), end: range.end.addingTimeInterval(86_400)))
        var all: [WorkoutSummary] = []
        var cursor: Date?
        repeat {
            let page = try await store.workouts(matching: filter, before: cursor, limit: 500)
            all += page.workouts
            cursor = page.nextCursor
        } while cursor != nil
        return all
    }

    /// Asks for permission to save Workouts (the first time), then queues `activities` and starts importing.
    func start(_ activities: [GarminActivity]) async throws {
        guard let queue else { return }
        try await store.requestWriteAuthorization()
        guard await store.canWriteWorkouts() else { throw WorkoutWriteError.notAuthorized }
        await queue.enqueue(activities)
        state = await queue.state
        resume()
    }

    // MARK: - Garmin Connect's own sync

    /// Checks whether Garmin Connect has saved a Workout since HealthSync's first Import.
    func checkGarminConnectSync() async {
        guard let since = defaults.object(forKey: Self.firstImportKey) as? Date else {
            garminConnectStillSyncing = false
            return
        }
        let filter = WorkoutFilter(sourceBundleIdentifiers: [Self.garminConnectBundleID])
        let newest = try? await store.workouts(matching: filter, before: nil, limit: 1).workouts.first
        garminConnectStillSyncing = (newest?.start ?? .distantPast) > since
    }
}

/// Stands in for Garmin while there's no usable key; the queue waits instead of running.
private struct UnavailableGarmin: GarminActivityService {
    func activities(from: Date, to: Date, start: Int, limit: Int) async throws -> [GarminActivity] { throw GarminError.keyRejected }
    func downloadFIT(activityID: Int64) async throws -> Data { throw GarminError.keyRejected }
}
