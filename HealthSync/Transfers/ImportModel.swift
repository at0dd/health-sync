import Core
import Foundation
import GarminClient
import HealthStore
import Observation
import StravaClient
import SyncEngine

/// Imports from Garmin and Strava into Apple Health and Uploads to Strava: building the Preview, running
/// the approved Transfer while the app is open, and resuming it on the next launch
/// (docs/design.md › M2 › PR 3, M3 › PR 3, M4 › PR 1).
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
    /// Other apps' Workouts replaced by a Merge, for the user to delete in the Health app.
    private(set) var cleanup: [CleanupChecklist.Item] = []
    /// What HealthSync may save to Apple Health, for Settings.
    private(set) var writeAccess = WriteAccess.none
    /// Goes up each time an Upload reaches Strava, so the Activities list can refresh Strava.
    private(set) var uploadGeneration = 0
    /// When the rides behind `uploadGeneration`'s last change started, for refreshing those days.
    private(set) var lastUploadedDays: [Date] = []
    /// Goes up each time the queue is ready with the current Services, so Auto-Sync can run.
    private(set) var servicesGeneration = 0

    typealias Store = any WorkoutStore & WorkoutWriter
    private let store: Store
    private let garmin: GarminConnection
    private let strava: StravaConnection
    private let staging: Staging
    private let queueURL: URL?
    private let defaults: UserDefaults
    private let checklist: CleanupChecklist
    private var queue: ImportQueue?
    private var runTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?

    /// After Garmin or Strava rate-limits an Import, wait this long before trying again by itself.
    static let rateLimitPause: Duration = .seconds(5 * 60)
    static let garminConnectBundleID = "com.garmin.connect.mobile"
    private static let firstImportKey = "import.firstImportedAt"
    private static let mergePriorityKey = "merge.priority"

    init(store: Store, garmin: GarminConnection, strava: StravaConnection, staging: Staging, queueURL: URL?, checklistURL: URL?,
         defaults: UserDefaults = .standard) {
        self.store = store
        self.garmin = garmin
        self.strava = strava
        self.staging = staging
        self.queueURL = queueURL
        self.defaults = defaults
        checklist = CleanupChecklist(fileURL: checklistURL)
        mergePriority = (defaults.stringArray(forKey: Self.mergePriorityKey)).map(MergePriority.init(order:)) ?? .default
    }

    /// Which record supplies each part of a Merge, best first (Settings › Merge Priority).
    var mergePriority: MergePriority {
        didSet { defaults.set(mergePriority.order, forKey: Self.mergePriorityKey) }
    }

    var hasPending: Bool { state.hasPending }
    /// The queue has been set up with the Services, which happens shortly after launch.
    var isReady: Bool { queue != nil }
    /// A Transfer in the history has rides that couldn't be imported.
    var hasFailures: Bool { state.hasFailures }
    /// Activities in the running Transfers, however many steps each takes.
    var total: Int { state.running.reduce(0) { $0 + $1.activityCount } }
    var finishedCount: Int { state.running.reduce(0) { $0 + $1.finishedActivityCount } }
    /// Share of the steps done, so the bar also moves between importing an Activity and uploading it.
    var progress: Double {
        let steps = state.running.reduce(0) { $0 + $1.items.count }
        return steps == 0 ? 0 : Double(steps - state.pending.count) / Double(steps)
    }
    /// The item being imported or merged now.
    var current: ImportQueue.Item? { isRunning ? state.pending.first : nil }

    /// Call at launch and whenever the Garmin key or the Strava connection changes: picks up the saved
    /// queue with the current services and resumes it.
    func servicesChanged() async {
        runTask?.cancel()
        await runTask?.value
        let service: any GarminActivityService = garmin.activityService() ?? UnavailableGarmin()
        // An in-memory queue (sample data) has no file to reload, so it carries on from the old one.
        let carried = queueURL == nil ? await self.queue?.state : nil
        let queue = ImportQueue(service: service, strava: strava.activityService(), writer: store, staging: staging,
                                fileURL: queueURL, checklist: checklist, state: carried)
        self.queue = queue
        await queue.removeExpired()
        await reconcileCleanup()
        state = await queue.state
        pause = nil
        resume()
        servicesGeneration += 1
    }

    /// Continues a waiting Import, e.g. when the app comes back to the foreground. Waits instead while
    /// the next item's Service isn't connected.
    func resume() {
        guard let queue, let next = state.pending.first, runTask == nil, canRun(next) else { return }
        retryTask?.cancel()
        isRunning = true
        pause = nil
        // The model lives as long as the app, so the task can hold it.
        runTask = Task {
            let outcome = await queue.run { state in await self.update(state) }
            await finish(outcome, state: await queue.state)
        }
    }

    /// Whether the Services an item needs are connected and usable.
    func canRun(_ item: ImportQueue.Item) -> Bool {
        (item.garminActivity == nil || garmin.activityService() != nil)
            && ((item.stravaActivity == nil && !item.isUpload) || strava.activityService() != nil)
    }

    /// The Import is waiting because a Service it needs isn't connected: "Garmin" or "Strava".
    var waitingFor: Service? {
        guard pause == nil, !isRunning, let next = state.pending.first, !canRun(next) else { return nil }
        return next.garminActivity != nil && garmin.activityService() == nil ? .garmin : .strava
    }

    private func update(_ state: ImportQueue.State) async {
        let uploaded = Self.uploaded(state).subtracting(Self.uploaded(self.state))
        if !uploaded.isEmpty {
            lastUploadedDays = state.items.filter { uploaded.contains($0.id) }.map(\.summary.start)
            uploadGeneration += 1
        }
        self.state = state
        // A Merge may have added to the Cleanup Checklist.
        cleanup = await checklist.items
        if state.importedCount > 0, defaults.object(forKey: Self.firstImportKey) == nil {
            defaults.set(Date.now, forKey: Self.firstImportKey)
        }
    }

    private func finish(_ outcome: ImportQueue.Outcome, state: ImportQueue.State) async {
        await update(state)
        runTask = nil
        isRunning = false
        switch outcome {
        case .paused(let reason):
            pause = reason
            if reason == .keyRejected { await garmin.markKeyRejected() }
            if reason == .stravaRevoked, strava.token != nil { await strava.markRevoked() }
            if reason == .rateLimited || reason == .stravaRateLimited {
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

    private static func uploaded(_ state: ImportQueue.State) -> Set<String> {
        Set(state.items.filter { $0.isUpload && $0.status == .imported }.map(\.id))
    }

    /// Returns once nothing is running, e.g. before a background refresh ends.
    func waitUntilStopped() async {
        while let runTask { await runTask.value }
    }

    /// Stops running without dropping anything, e.g. when iOS ends a background refresh. It continues on `resume()`.
    func suspend() async {
        retryTask?.cancel()
        runTask?.cancel()
        await runTask?.value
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
    func retry(_ transfer: ImportQueue.Transfer, itemIDs: Set<String>? = nil) async {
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

    /// Lists Garmin Activities in `range` and checks each against Apple Health and, when connected, Strava,
    /// for the option to upload them there too.
    func buildPreview(range: DateInterval) async throws -> ImportPreview {
        guard let service = garmin.activityService() else { throw GarminError.keyRejected }
        async let garminActivities = service.allActivities(from: range.start, to: range.end)
        async let workouts = workouts(in: range)
        // Without Strava's list, nothing can be checked, so the option isn't offered.
        let stravaService = strava.activityService()
        async let stravaActivities = try? stravaService?.allActivities(from: range.start, to: range.end)
        var preview = ImportPreview(garmin: try await garminActivities, workouts: try await workouts, queued: state.queuedIDs, priority: mergePriority)
        if let stravaActivities = await stravaActivities { preview.checkStrava(stravaActivities) }
        return preview
    }

    /// Lists HealthSync's Workouts in `range` and checks each against Strava. Garmin's Activities, when
    /// connected, supply their original files and names.
    func buildUploadPreview(range: DateInterval) async throws -> StravaUploadPreview {
        guard let service = strava.activityService() else { throw StravaError.accessRevoked }
        async let stravaActivities = service.allActivities(from: range.start, to: range.end)
        async let workouts = workouts(in: range)
        let garminActivities = (try? await garmin.activityService()?.allActivities(from: range.start, to: range.end)) ?? []
        let inRange = try await workouts.filter { range.contains($0.start) }
        return StravaUploadPreview(workouts: inRange, strava: try await stravaActivities, garmin: garminActivities,
                                   queued: state.queuedUploads)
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

    /// Lists Strava Activities in `range` and checks each against Apple Health and, when connected, Garmin.
    func buildStravaPreview(range: DateInterval) async throws -> StravaImportPreview {
        guard let service = strava.activityService() else { throw StravaError.accessRevoked }
        async let stravaActivities = service.allActivities(from: range.start, to: range.end)
        async let workouts = workouts(in: range)
        // Without Garmin, Activities on Garmin too just can't be recognised as such.
        let garminActivities = (try? await garmin.activityService()?.allActivities(from: range.start, to: range.end)) ?? []
        return StravaImportPreview(strava: try await stravaActivities, workouts: try await workouts,
                                   garmin: garminActivities, queued: state.queuedStravaIDs)
    }

    /// Asks for permission to save Workouts (the first time), then queues the Imports and Merges and starts.
    /// - Parameter upload: those of `activities` to upload to Strava too, each right after its import.
    func start(_ activities: [GarminActivity], merges: [MergeRequest] = [], upload: [GarminActivity] = []) async throws {
        let uploading = Set(upload.map(\.id))
        let imports = activities.flatMap { activity -> [ImportQueue.Item.Action] in
            uploading.contains(activity.id) ? [.importGarmin(activity), .uploadStrava(UploadRequest(garmin: activity))] : [.importGarmin(activity)]
        }
        try await enqueue(imports + merges.map(ImportQueue.Item.Action.merge))
    }

    /// Queues Uploads to Strava and starts. Nothing is saved to Apple Health, so no permission is needed.
    func start(uploads: [UploadRequest]) async {
        guard let queue else { return }
        await queue.enqueue(uploads.map(ImportQueue.Item.Action.uploadStrava))
        state = await queue.state
        resume()
    }

    /// The same for Strava Activities.
    func start(strava activities: [StravaActivity]) async throws {
        try await enqueue(activities.map(ImportQueue.Item.Action.importStrava))
    }

    /// Queues one Activity's actions from its detail screen (`ActivityTransfers`). Asks for permission to
    /// save Workouts first when one is saved to Apple Health.
    func start(actions: [ImportQueue.Item.Action]) async throws {
        if actions.allSatisfy({ ImportQueue.Item(action: $0).isUpload }) {
            await start(uploads: actions.compactMap { ImportQueue.Item(action: $0).upload })
        } else {
            try await enqueue(actions)
        }
    }

    /// Whether these actions are waiting or running.
    func isQueued(_ actions: [ImportQueue.Item.Action]) -> Bool {
        let ids = Set(actions.map { ImportQueue.Item(action: $0).id })
        return !ids.isEmpty && state.pending.contains { ids.contains($0.id) }
    }

    /// Whether the Services these actions need are connected.
    func canRun(_ actions: [ImportQueue.Item.Action]) -> Bool {
        !actions.isEmpty && actions.allSatisfy { canRun(ImportQueue.Item(action: $0)) }
    }

    // MARK: - Auto-Sync

    enum AutoSyncProblem: LocalizedError {
        case garminUnavailable

        var errorDescription: String? {
            switch self {
            case .garminUnavailable: "Garmin isn't reachable until its key is replaced in Settings › Garmin Connect."
            }
        }
    }

    /// Lists what's new over `window` on Garmin and, when needed, Strava, and works out what Auto-Sync does.
    /// Strava-only rides are only looked for when Garmin's list is complete, or Garmin isn't used at all, so a
    /// Garmin ride is never imported from Strava's copy.
    func autoSyncPlan(window: DateInterval, options: AutoSyncPlan.Options) async throws -> AutoSyncPlan {
        let garminService = garmin.activityService()
        if garmin.hasKey && garminService == nil { throw AutoSyncProblem.garminUnavailable }
        let stravaService = options.uploadToStrava || options.importStravaOnly ? strava.activityService() : nil
        async let garminList = garminService?.allActivities(from: window.start, to: window.end)
        async let stravaList = try? stravaService?.allActivities(from: window.start, to: window.end)
        async let workouts = workouts(in: window)
        let garminActivities = try await garminList
        let stravaActivities = await stravaList
        let all = try await workouts

        var garminPreview = garminActivities.map {
            ImportPreview(garmin: $0, workouts: all, queued: state.queuedIDs, priority: mergePriority)
        }
        if let stravaActivities { garminPreview?.checkStrava(stravaActivities) }
        let stravaPreview = stravaActivities.map {
            StravaImportPreview(strava: $0, workouts: all, garmin: garminActivities ?? [], queued: state.queuedStravaIDs)
        }
        return AutoSyncPlan(garmin: garminPreview, strava: stravaPreview, options: options, failed: Set(state.failed.map(\.id)))
    }

    /// Queues an Auto-Sync run as its own Transfer and starts. Never asks for permission, since it may run
    /// with nobody looking; `AutoSyncModel` asks when the app is open.
    func start(autoSync plan: AutoSyncPlan) async throws {
        guard let queue, !plan.isEmpty else { return }
        guard await store.canWriteWorkouts() else { throw WorkoutWriteError.notAuthorized }
        await queue.enqueue(plan.actions, isAutoSync: true)
        state = await queue.state
        resume()
    }

    /// Asks for permission to save Workouts, e.g. when Auto-Sync is turned on.
    func requestWriteAccess(_ reason: WriteRequestReason = .saving) async throws {
        try await store.requestWriteAuthorization(reason)
        await refreshWriteAccess()
        if pause == .notAuthorized { resume() }
    }

    /// Checks again what HealthSync may save, e.g. after the user changed it in iOS Settings.
    func refreshWriteAccess() async {
        writeAccess = await store.writeAccess()
    }

    private func enqueue(_ actions: [ImportQueue.Item.Action]) async throws {
        guard let queue else { return }
        try await store.requestWriteAuthorization(.saving)
        await refreshWriteAccess()
        guard await store.canWriteWorkouts() else { throw WorkoutWriteError.notAuthorized }
        await queue.enqueue(actions)
        state = await queue.state
        resume()
    }

    /// Whether a Merge of this Activity is waiting or running.
    func isMerging(_ activity: Activity) -> Bool {
        let id = MergeRequest(activity: activity).id
        return state.pending.contains { $0.id == id }
    }

    // MARK: - Cleanup Checklist

    /// Ticks off Workouts the user has deleted in the Health app.
    func reconcileCleanup() async {
        cleanup = await checklist.reconcile(with: store)
    }

    /// Removes an item without it being deleted, e.g. when the user wants to keep that Workout.
    func dismissCleanup(_ item: CleanupChecklist.Item) async {
        await checklist.remove([item.id])
        cleanup = await checklist.items
    }

    /// Keeps the Cleanup Checklist current while the app is open.
    func observeHealthChanges() async {
        for await _ in store.changes() {
            await reconcileCleanup()
        }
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
