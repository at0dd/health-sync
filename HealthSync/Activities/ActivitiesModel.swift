import Core
import Foundation
import HealthStore
import Observation

/// State for the Activities list: one page of Workouts at a time from Apple Health, newest first.
@Observable
final class ActivitiesModel {
    let store: any WorkoutStore
    private(set) var workouts: [WorkoutSummary] = []
    private(set) var sourceApps: [SourceApp] = []
    private(set) var units: UnitPreferences = .metric
    private(set) var isLoading = false
    private(set) var hasMore = true
    private(set) var errorMessage: String?
    /// False until the first load finishes, so the list shows placeholders instead of "No Workouts".
    private(set) var hasLoaded = false

    var filter = WorkoutFilter.all {
        didSet { if filter != oldValue { Task { await reload() } } }
    }

    /// The reload in progress, so overlapping requests (launch, Apple Health change
    /// notifications, filter changes) share one query instead of running several.
    private var reloadTask: Task<Void, Never>?
    private var reloadAgain = false

    private var nextCursor: Date?
    private var observing = false
    private static let pageSize = 50

    init(store: any WorkoutStore) {
        self.store = store
    }

    func requestAuthorization() async {
        do {
            try await store.requestReadAuthorization()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Loads the first page and starts listening for changes in Apple Health. Safe to call repeatedly.
    func start() async {
        await reload()
        guard !observing else { return }
        observing = true
        // The loop ends when the calling view's task is cancelled; the next `start()` resumes listening.
        defer { observing = false }
        for await _ in store.changes() {
            await reload()
        }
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
            let page = try await store.workouts(matching: filter, before: nil, limit: Self.pageSize)
            workouts = page.workouts
            nextCursor = page.nextCursor
            hasMore = page.nextCursor != nil
            self.units = try await units
            sourceApps = try await sources
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
        hasLoaded = true
    }

    /// Loads the next (older) page when the user scrolls near the end.
    func loadMore() async {
        guard hasMore, !isLoading, let cursor = nextCursor else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let page = try await store.workouts(matching: filter, before: cursor, limit: Self.pageSize)
            let known = Set(workouts.map(\.id))
            workouts += page.workouts.filter { !known.contains($0.id) }
            nextCursor = page.nextCursor
            hasMore = page.nextCursor != nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
