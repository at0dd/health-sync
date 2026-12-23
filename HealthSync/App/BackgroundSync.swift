import BackgroundTasks
import Foundation

/// Runs Auto-Sync on iOS background refresh. Built but switched off: it's turned on by setting
/// `HealthSyncBackgroundRefresh` to YES in Config/Info.plist once the app is installed with a paid developer
/// account (docs/design.md › M4 › PR 2). Until then Auto-Sync runs when the app opens and from Sync Now.
enum BackgroundSync {
    static let taskIdentifier = "io.atodd.healthsync.autosync"
    /// iOS decides when to run it; this only asks for no sooner.
    static let interval: TimeInterval = 60 * 60

    static var isEnabled: Bool {
        Bundle.main.object(forInfoDictionaryKey: "HealthSyncBackgroundRefresh") as? Bool == true
    }

    /// Call before the app finishes launching.
    /// - Parameter run: checks and imports; returns when done.
    /// - Parameter stop: called when iOS ends the refresh early; must leave the queue to resume later.
    static func register(run: @escaping @MainActor () async -> Void, stop: @escaping @MainActor () async -> Void) {
        guard isEnabled else { return }
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskIdentifier, using: .main) { task in
            MainActor.assumeIsolated {
                // Asks for the next one first, so a refresh that's ended early still leads to another.
                schedule()
                let work = Task {
                    await run()
                    task.setTaskCompleted(success: !Task.isCancelled)
                }
                task.expirationHandler = {
                    work.cancel()
                    Task { await stop() }
                }
            }
        }
    }

    /// Asks iOS for a background refresh, e.g. when the app goes to the background with Auto-Sync on.
    static func schedule() {
        guard isEnabled else { return }
        let request = BGAppRefreshTaskRequest(identifier: taskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: interval)
        try? BGTaskScheduler.shared.submit(request)
    }

    /// Withdraws the request, e.g. when Auto-Sync is turned off.
    static func cancel() {
        guard isEnabled else { return }
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: taskIdentifier)
    }
}
