import Core
import Foundation
import Observation
import SyncEngine

/// Auto-Sync: Garmin → Apple Health → Strava for new activities from the day it's switched on, plus
/// Strava-only activities when chosen (docs/design.md › M4 › PR 2). It runs when the app opens, from Sync Now,
/// and on iOS background refresh once that's switched on (`BackgroundSync`). Each run that finds
/// something queues it as one Transfer, so it shows in the history like an Import.
@Observable
final class AutoSyncModel {
    var isOn: Bool { didSet { defaults.set(isOn, forKey: Keys.isOn) } }
    /// Activities that started before this are left alone.
    var since: Date { didSet { defaults.set(since, forKey: Keys.since) } }
    var uploadToStrava: Bool { didSet { defaults.set(uploadToStrava, forKey: Keys.uploadToStrava) } }
    var importStravaOnly: Bool { didSet { defaults.set(importStravaOnly, forKey: Keys.importStravaOnly) } }
    /// Activity types Auto-Sync leaves alone. Empty means all of them, including any added later.
    var skippedSports: Set<ActivityKind> {
        didSet {
            defaults.set(skippedSports.map(\.rawValue).sorted(), forKey: Keys.skippedSports)
            needsReview.removeAll { skippedSports.contains($0.activity.kind) }
        }
    }
    /// Activity types that are saved to Apple Health but not uploaded to Strava.
    var skippedUploads: Set<ActivityKind> {
        didSet { defaults.set(skippedUploads.map(\.rawValue).sorted(), forKey: Keys.skippedUploads) }
    }

    private(set) var isChecking = false
    /// When a run last finished checking without a problem.
    private(set) var lastChecked: Date? { didSet { defaults.set(lastChecked, forKey: Keys.lastChecked) } }
    /// Activities the last run queued, until the next run; `nil` before the first run since launch.
    private(set) var lastQueued: Int?
    /// Garmin activities already in Apple Health from another app, waiting for the user to merge them.
    private(set) var needsReview: [ImportPreview.Duplicate] = []
    /// Why the last run couldn't check, until one succeeds.
    private(set) var problem: String?

    private let imports: ImportModel
    private let defaults: UserDefaults
    private var lastAttempt: Date?

    /// Opening the app runs Auto-Sync at most this often; Sync Now always runs.
    static let minimumInterval: TimeInterval = 15 * 60

    private enum Keys {
        static let isOn = "autoSync.isOn"
        static let since = "autoSync.since"
        static let uploadToStrava = "autoSync.uploadToStrava"
        static let importStravaOnly = "autoSync.importStravaOnly"
        static let skippedSports = "autoSync.skippedSports"
        static let skippedUploads = "autoSync.skippedUploads"
        static let lastChecked = "autoSync.lastChecked"
    }

    init(imports: ImportModel, defaults: UserDefaults = .standard) {
        self.imports = imports
        self.defaults = defaults
        isOn = defaults.bool(forKey: Keys.isOn)
        since = defaults.object(forKey: Keys.since) as? Date ?? Calendar.current.startOfDay(for: .now)
        uploadToStrava = defaults.object(forKey: Keys.uploadToStrava) as? Bool ?? true
        importStravaOnly = defaults.bool(forKey: Keys.importStravaOnly)
        func sports(_ key: String) -> Set<ActivityKind> {
            Set((defaults.stringArray(forKey: key) ?? []).compactMap(ActivityKind.init(rawValue:)))
        }
        skippedSports = sports(Keys.skippedSports)
        skippedUploads = sports(Keys.skippedUploads)
        lastChecked = defaults.object(forKey: Keys.lastChecked) as? Date
    }

    /// Switches Auto-Sync on from today, after asking for permission to save Workouts, then runs it.
    func turnOn() async throws {
        try await imports.requestWriteAccess()
        // From the day it's switched on: activities from while it was off aren't picked up by surprise.
        if !isOn { since = Calendar.current.startOfDay(for: .now) }
        isOn = true
        await syncNow()
    }

    /// Runs unless it ran in the last `minimumInterval`, e.g. when the app opens.
    func syncIfDue(now: Date = .now) async {
        guard isOn else { return }
        // After a problem, e.g. a replaced Garmin key, it tries again straight away.
        if problem == nil, let lastAttempt, now.timeIntervalSince(lastAttempt) < Self.minimumInterval { return }
        await syncNow()
    }

    /// Checks for new activities and queues them.
    /// - Parameter inBackground: nobody is looking, so nothing asks for permission.
    func syncNow(inBackground: Bool = false) async {
        // Before the queue is ready at launch, `ImportModel.servicesGeneration` brings it back here.
        guard isOn, !isChecking, imports.isReady else { return }
        isChecking = true
        defer { isChecking = false }
        let now = Date.now
        lastAttempt = now
        let window = AutoSyncPlan.window(since: since, lastChecked: lastChecked, now: now)
        let options = AutoSyncPlan.Options(since: since, uploadToStrava: uploadToStrava, importStravaOnly: importStravaOnly,
                                           skippedSports: skippedSports, skippedUploads: skippedUploads)
        do {
            // An update can add activity types, and with them Apple Health data the user hasn't been asked about.
            if !inBackground { try await imports.requestWriteAccess(.newTypes) }
            let plan = try await imports.autoSyncPlan(window: window, options: options)
            try await imports.start(autoSync: plan)
            needsReview = plan.needsReview
            lastQueued = plan.imports.count + plan.stravaImports.count
            lastChecked = now
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }

    /// A background refresh: checks, then lets the queue run until it's done or iOS ends the refresh.
    func runInBackground() async {
        await syncNow(inBackground: true)
        await imports.waitUntilStopped()
    }

    /// iOS is ending the background refresh: stops the queue without dropping anything.
    func stopInBackground() async {
        await imports.suspend()
    }

    #if DEBUG
    /// `-AutoSync YES` turns Auto-Sync on for screenshots; `-AutoSyncDays N` starts it N days ago.
    func applyLaunchArguments() {
        let arguments = UserDefaults.standard
        if arguments.bool(forKey: "AutoSync") { isOn = true }
        if let days = arguments.string(forKey: "AutoSyncDays").flatMap(Int.init) {
            since = Calendar.current.date(byAdding: .day, value: -days, to: Calendar.current.startOfDay(for: .now))!
            lastChecked = nil
        }
    }
    #endif
}
