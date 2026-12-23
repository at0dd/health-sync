import Core
import FITCodec
import Foundation
import GarminClient
import HealthStore
import Observation
import StravaClient

/// State for the Activities list: Workouts from Apple Health, a page at a time, combined with
/// Garmin and Strava Activities from their Summary indexes into one row per Activity, newest first.
@Observable
final class ActivitiesModel {
    let store: any WorkoutStore
    /// The rows of the list, after filtering, grouping and search.
    private(set) var activities: [Activity] = []
    private(set) var sourceApps: [SourceApp] = []
    private(set) var units: UnitPreferences = .metric
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    /// False until the first load finishes, so the list shows placeholders instead of "No Workouts".
    private(set) var hasLoaded = false

    // Garmin
    private(set) var isRefreshingGarmin = false
    private(set) var garminError: String?
    /// True while Garmin is connected (even if its key was rejected and Refresh is paused).
    var showsGarmin: Bool { garminIndex != nil }

    // Strava
    private(set) var isRefreshingStrava = false
    private(set) var stravaError: String?
    /// True while Strava is connected (even if access was revoked and Refresh is paused).
    var showsStrava: Bool { stravaIndex != nil }

    var filter = WorkoutFilter.all {
        didSet { if filter != oldValue { Task { await reload() } } }
    }
    var searchText = "" {
        didSet { if searchText != oldValue { rebuild() } }
    }

    /// Workouts loaded from Apple Health so far, newest first.
    private var workouts: [WorkoutSummary] = []
    private var healthHasMore = true
    private var nextCursor: Date?
    private var garminSnapshot = GarminSummaryIndex.Snapshot()
    private var garminIndex: GarminSummaryIndex?
    private var garminService: (any GarminActivityService)?
    private let garminIndexURL: URL?
    private let garmin: GarminConnection
    /// Recently opened Garmin FIT files, so going back and forth doesn't download them again.
    private var recordings: [Int64: FITActivity] = [:]
    private var recordingOrder: [Int64] = []
    private var stravaSnapshot = StravaSummaryIndex.Snapshot()
    private var stravaIndex: StravaSummaryIndex?
    private var stravaService: (any StravaActivityService)?
    private let stravaIndexURL: URL?
    private let strava: StravaConnection
    /// Recently opened Strava streams, kept in memory only.
    private var stravaRecordings: [Int64: StravaRecording] = [:]
    private var stravaRecordingOrder: [Int64] = []

    /// The reload in progress, so overlapping requests (launch, Apple Health change
    /// notifications, filter changes) share one query instead of running several.
    private var reloadTask: Task<Void, Never>?
    private var reloadAgain = false
    private var observing = false
    private static let pageSize = 50
    private static let recordingCacheSize = 5

    /// - Parameters:
    ///   - garminIndexURL: where to keep Garmin Summaries between launches; `nil` keeps them in memory.
    ///   - stravaIndexURL: the same for Strava Summaries.
    init(store: any WorkoutStore, garmin: GarminConnection, garminIndexURL: URL?, strava: StravaConnection, stravaIndexURL: URL?) {
        self.store = store
        self.garmin = garmin
        self.garminIndexURL = garminIndexURL
        self.strava = strava
        self.stravaIndexURL = stravaIndexURL
    }

    /// Whether more (older) rows can be loaded by scrolling.
    var hasMore: Bool { healthHasMore || garminCanLoadOlder || stravaCanLoadOlder }

    func requestAuthorization() async {
        do {
            try await store.requestReadAuthorization()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Loads the first page and keeps the list current with Apple Health for as long as the calling task
    /// runs. Called once from the root view, so a detail screen covering the list still sees saves.
    /// Garmin is started separately by `garminConnectionChanged()`.
    func observeHealth() async {
        await reload()
        guard !observing else { return }
        observing = true
        defer { observing = false }
        for await _ in store.changes() {
            await reload()
        }
    }

    /// Pull to refresh: Apple Health, Garmin and Strava together.
    func refreshAll() async {
        async let health: Void = reload()
        async let garmin: Void = refreshGarmin()
        async let strava: Void = refreshStrava()
        _ = await (health, garmin, strava)
    }

    func reload() async {
        if let reloadTask {
            // Something changed mid-reload: run once more afterwards to pick it up.
            reloadAgain = true
            await reloadTask.value
            return
        }
        let task = Task { await performReload() }
        reloadTask = task
        await task.value
        reloadTask = nil
        if reloadAgain {
            reloadAgain = false
            await reload()
        }
    }

    private func performReload() async {
        do {
            async let units = store.unitPreferences()
            async let sources = store.sourceApps()
            if let healthFilter {
                let page = try await store.workouts(matching: healthFilter, before: nil, limit: Self.pageSize)
                workouts = page.workouts
                nextCursor = page.nextCursor
                healthHasMore = page.nextCursor != nil
            } else {
                workouts = []
                nextCursor = nil
                healthHasMore = false
            }
            self.units = try await units
            sourceApps = try await sources
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
        hasLoaded = true
        rebuild()
    }

    /// Loads older rows when the user scrolls near the end, from whichever Service is holding the list back.
    func loadMore() async {
        guard hasMore, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        // The Service whose loaded span ends latest is the one hiding older rows.
        let health = healthBoundary ?? .distantPast
        let garmin = garminBoundary ?? .distantPast
        let strava = stravaBoundary ?? .distantPast
        if stravaBoundary != nil, strava >= garmin, strava >= health {
            await loadOlderStrava()
        } else if garminBoundary != nil, garmin >= health {
            await loadOlderGarmin()
        } else {
            await loadMoreHealth()
        }
        rebuild()
    }

    private func loadMoreHealth() async {
        guard let healthFilter, let cursor = nextCursor else { return }
        do {
            let page = try await store.workouts(matching: healthFilter, before: cursor, limit: Self.pageSize)
            let known = Set(workouts.map(\.id))
            workouts += page.workouts.filter { !known.contains($0.id) }
            nextCursor = page.nextCursor
            healthHasMore = page.nextCursor != nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Garmin

    /// Call when the Garmin key is added, replaced, rejected or removed.
    /// Removing Garmin deletes the Summary index; a rejected key keeps it but pauses Refresh.
    func garminConnectionChanged() async {
        let service = garmin.activityService()
        if !garmin.hasKey {
            try? await garminIndex?.clear()
            garminIndex = nil
            garminService = nil
            garminSnapshot = .init()
            garminError = nil
            recordings = [:]
            recordingOrder = []
            rebuild()
            return
        }
        garminService = service
        if garminIndex == nil {
            let index = GarminSummaryIndex(service: service ?? PausedGarminService(), fileURL: garminIndexURL)
            garminIndex = index
            garminSnapshot = await index.snapshot
            rebuild()
        }
        if service != nil { await refreshGarmin() }
    }

    /// Fetches new Garmin Activities into the Summary index (the last 90 days, the first time).
    func refreshGarmin() async {
        guard let garminIndex, garminService != nil, !isRefreshingGarmin else { return }
        isRefreshingGarmin = true
        defer { isRefreshingGarmin = false }
        await runGarmin { try await garminIndex.refresh() }
    }

    /// Fetches the days of `dates` again from Garmin and Strava and reloads Apple Health: pull to refresh on a
    /// detail screen, and after an Upload, whose Strava copy a Refresh misses when it's older than Strava's newest.
    func refresh(days dates: [Date]) async {
        async let health: Void = reload()
        async let garmin: Void = refreshGarmin(days: dates)
        async let strava: Void = refreshStrava(days: dates)
        _ = await (health, garmin, strava)
    }

    private func refreshGarmin(days dates: [Date]) async {
        guard let garminIndex, garminService != nil else { return }
        await runGarmin { try await garminIndex.refresh(days: dates) }
    }

    func refreshStrava(days dates: [Date]) async {
        guard let stravaIndex, stravaService != nil else { return }
        await runStrava { try await stravaIndex.refresh(days: dates) }
    }

    private func loadOlderGarmin() async {
        guard let garminIndex, garminService != nil else { return }
        await runGarmin { try await garminIndex.loadOlder() }
    }

    private func runGarmin(_ operation: () async throws -> GarminSummaryIndex.Snapshot) async {
        do {
            garminSnapshot = try await operation()
            garminError = nil
        } catch GarminError.keyRejected {
            garminError = GarminError.keyRejected.localizedDescription
            garminService = nil
            await garmin.markKeyRejected()
        } catch is CancellationError {
            return
        } catch {
            garminError = error.localizedDescription
        }
        rebuild()
    }

    /// Downloads a Garmin Activity's FIT file and reads it, keeping the last few in memory only.
    func garminRecording(for activityID: Int64) async throws -> FITActivity {
        if let cached = recordings[activityID] { return cached }
        guard let garminService else { throw GarminError.keyRejected }
        let data = try await garminService.downloadFIT(activityID: activityID)
        let recording = try await Self.read(data)
        recordings[activityID] = recording
        recordingOrder.append(activityID)
        if recordingOrder.count > Self.recordingCacheSize {
            recordings[recordingOrder.removeFirst()] = nil
        }
        return recording
    }

    @concurrent private static func read(_ data: Data) async throws -> FITActivity {
        try FITActivity(fitData: data)
    }

    // MARK: - Strava

    /// Call when Strava is connected, disconnected, or its access is revoked or restored.
    /// Disconnecting deletes the Summary index; revoked access keeps it but pauses Refresh.
    func stravaConnectionChanged() async {
        guard strava.token != nil else {
            try? await stravaIndex?.clear()
            stravaIndex = nil
            stravaService = nil
            stravaSnapshot = .init()
            stravaError = nil
            stravaRecordings = [:]
            stravaRecordingOrder = []
            rebuild()
            return
        }
        let service = strava.activityService()
        stravaService = service
        // A new index each time, so it fetches through the current service; it reloads the saved Summaries.
        let index = StravaSummaryIndex(service: service ?? PausedStravaService(), fileURL: stravaIndexURL)
        stravaIndex = index
        if stravaIndexURL != nil || stravaSnapshot.coveredFrom == nil { stravaSnapshot = await index.snapshot }
        if service == nil { stravaError = StravaError.accessRevoked.localizedDescription }
        rebuild()
        if service != nil { await refreshStrava() }
    }

    /// Fetches new Strava Activities into the Summary index (the last 90 days, the first time).
    func refreshStrava() async {
        guard let stravaIndex, stravaService != nil, !isRefreshingStrava else { return }
        isRefreshingStrava = true
        defer { isRefreshingStrava = false }
        await runStrava { try await stravaIndex.refresh() }
    }

    private func loadOlderStrava() async {
        guard let stravaIndex, stravaService != nil else { return }
        await runStrava { try await stravaIndex.loadOlder() }
    }

    private func runStrava(_ operation: () async throws -> StravaSummaryIndex.Snapshot) async {
        do {
            stravaSnapshot = try await operation()
            stravaError = nil
        } catch StravaError.accessRevoked {
            stravaError = StravaError.accessRevoked.localizedDescription
            stravaService = nil
            await strava.markRevoked()
        } catch is CancellationError {
            return
        } catch {
            stravaError = error.localizedDescription
        }
        rebuild()
    }

    /// Downloads a Strava Activity's streams, keeping the last few in memory only.
    func stravaRecording(for activity: StravaActivity) async throws -> StravaRecording {
        if let cached = stravaRecordings[activity.id] { return cached }
        guard let stravaService else { throw StravaError.accessRevoked }
        let recording: StravaRecording
        do {
            recording = try await stravaService.recording(of: activity)
        } catch StravaError.accessRevoked {
            self.stravaService = nil
            await strava.markRevoked()
            throw StravaError.accessRevoked
        }
        stravaRecordings[activity.id] = recording
        stravaRecordingOrder.append(activity.id)
        if stravaRecordingOrder.count > Self.recordingCacheSize {
            stravaRecordings[stravaRecordingOrder.removeFirst()] = nil
        }
        return recording
    }

    // MARK: - Combining

    /// The current row holding any of `activity`'s records, or `activity` itself if it's no longer listed.
    func latest(_ activity: Activity) -> Activity {
        let ids = Set(activity.records.map(\.id))
        return activities.first { $0.records.contains { ids.contains($0.id) } } ?? activity
    }

    /// The Source filter can include Garmin and Strava themselves alongside Apple Health's Source Apps.
    private func includes(_ service: SourceApp) -> Bool {
        filter.sourceBundleIdentifiers.isEmpty || filter.sourceBundleIdentifiers.contains(service.bundleIdentifier)
    }

    private var includesGarmin: Bool { includes(.garmin) }
    private var includesStrava: Bool { includes(.strava) }

    /// The filter to send to Apple Health, or `nil` when only Garmin or Strava is selected.
    private var healthFilter: WorkoutFilter? {
        var healthFilter = filter
        healthFilter.sourceBundleIdentifiers.subtract([SourceApp.garmin.bundleIdentifier, SourceApp.strava.bundleIdentifier])
        if !filter.sourceBundleIdentifiers.isEmpty && healthFilter.sourceBundleIdentifiers.isEmpty { return nil }
        return healthFilter
    }

    private var garminCanLoadOlder: Bool {
        includesGarmin && garminService != nil && garminSnapshot.coveredFrom != nil && !garminSnapshot.reachedEnd
    }

    private var stravaCanLoadOlder: Bool {
        includesStrava && stravaService != nil && stravaSnapshot.coveredFrom != nil && !stravaSnapshot.reachedEnd
    }

    /// Rows older than this aren't shown yet, because older Workouts haven't been loaded.
    private var healthBoundary: Date? { healthHasMore ? workouts.last?.start : nil }
    /// Rows older than this aren't shown yet, because older Garmin Activities haven't been fetched.
    private var garminBoundary: Date? { garminCanLoadOlder ? garminSnapshot.coveredFrom : nil }
    /// Rows older than this aren't shown yet, because older Strava Activities haven't been fetched.
    private var stravaBoundary: Date? { stravaCanLoadOlder ? stravaSnapshot.coveredFrom : nil }

    /// Combines every Service into rows. Only the span all have loaded is shown, so a Garmin or Strava
    /// Activity never appears as a lone row just because its Workout in Apple Health is on a page not yet loaded.
    private func rebuild() {
        let boundary = [healthBoundary, garminBoundary, stravaBoundary].compactMap { $0 }.max() ?? .distantPast
        let garminActivities = includesGarmin ? garminSnapshot.activities.filter { filter.matches($0.summary) } : []
        let stravaActivities = includesStrava ? stravaSnapshot.activities.filter { filter.matches($0.summary) } : []
        let records = workouts.filter { $0.start >= boundary }.map(ActivityRecord.workout)
            + garminActivities.filter { $0.start >= boundary }.map(ActivityRecord.garmin)
            + stravaActivities.filter { $0.start >= boundary }.map(ActivityRecord.strava)
        activities = DuplicateGroups.activities(from: records).filter { $0.matches(search: searchText) }
    }
}

/// Stands in for Garmin while the key is rejected, so the saved Summaries still show.
private struct PausedGarminService: GarminActivityService {
    func activities(from: Date, to: Date, start: Int, limit: Int) async throws -> [GarminActivity] { throw GarminError.keyRejected }
    func downloadFIT(activityID: Int64) async throws -> Data { throw GarminError.keyRejected }
}

/// Stands in for Strava while access is revoked, so the saved Summaries still show.
private struct PausedStravaService: StravaActivityService {
    func activities(after: Date, before: Date, page: Int, perPage: Int) async throws -> [StravaActivity] { throw StravaError.accessRevoked }
    func recording(of activity: StravaActivity) async throws -> StravaRecording { throw StravaError.accessRevoked }
    func upload(_ upload: StravaUpload) async throws -> StravaUploadStatus { throw StravaError.accessRevoked }
    func uploadStatus(id: Int64) async throws -> StravaUploadStatus { throw StravaError.accessRevoked }
}
