import Core
import APISupport
import GarminClient
import HealthStore
import StravaClient
import SyncEngine
import SwiftUI
import UserNotifications

@main
struct HealthSyncApp: App {
    @State private var model: ActivitiesModel
    @State private var router: AppRouter
    @State private var garmin: GarminConnection
    @State private var imports: ImportModel
    @State private var strava: StravaConnection
    @State private var autoSync: AutoSyncModel
    private let notificationRouter: NotificationRouter

    init() {
        let isSample = UserDefaults.standard.bool(forKey: "SampleData") || !HealthKitWorkoutStore.isAvailable
        let garmin: GarminConnection
        let strava: StravaConnection
        let store: any WorkoutStore & WorkoutWriter
        if isSample {
            // Generated sample data replaces Apple Health, Garmin and Strava, e.g. in the Simulator, which has no workouts.
            var sample = SampleWorkouts.generate(count: 120, endingAt: .now)
            let garminService = SampleGarminService.make(from: &sample)
            store = InMemoryWorkoutStore(sample: sample)
            garmin = Self.makeSampleGarminConnection(service: garminService)
            strava = Self.makeSampleStravaConnection(service: SampleStravaService.make(from: sample, garmin: garminService))
        } else {
            store = HealthKitWorkoutStore()
            garmin = GarminConnection()
            strava = StravaConnection()
        }
        _garmin = State(initialValue: garmin)
        _strava = State(initialValue: strava)
        let activities = ActivitiesModel(
            store: store, garmin: garmin, garminIndexURL: isSample ? nil : GarminSummaryIndex.defaultFileURL,
            strava: strava, stravaIndexURL: isSample ? nil : StravaSummaryIndex.defaultFileURL
        )
        _model = State(initialValue: activities)
        let imports = ImportModel(
            store: store, garmin: garmin, strava: strava,
            staging: isSample ? Staging(directory: URL.temporaryDirectory.appending(path: "SampleStaging")) : .default,
            queueURL: isSample ? nil : ImportQueue.defaultFileURL,
            checklistURL: isSample ? nil : CleanupChecklist.defaultFileURL,
            defaults: isSample ? UserDefaults(suiteName: "SampleData")! : .standard
        )
        _imports = State(initialValue: imports)
        let autoSync = AutoSyncModel(imports: imports, defaults: isSample ? UserDefaults(suiteName: "SampleData")! : .standard)
        _autoSync = State(initialValue: autoSync)
        BackgroundSync.register(run: { await autoSync.runInBackground() }, stop: { await autoSync.stopInBackground() })

        let router = AppRouter()
        _router = State(initialValue: router)
        notificationRouter = NotificationRouter(router: router)
        UNUserNotificationCenter.current().delegate = notificationRouter
        #if DEBUG
        // `-OpenGarminSettings YES` opens Settings › Garmin, for screenshots without tapping.
        if UserDefaults.standard.bool(forKey: "OpenGarminSettings") { router.openGarminSettings() }
        // `-OpenStravaSettings YES` opens Settings › Strava.
        if UserDefaults.standard.bool(forKey: "OpenStravaSettings") { router.openStravaSettings() }
        // `-OpenAutoSyncSettings YES` opens Settings › Auto-Sync.
        if UserDefaults.standard.bool(forKey: "OpenAutoSyncSettings") { router.openAutoSyncSettings() }
        autoSync.applyLaunchArguments()
        // `-FilterSource Garmin` (or Strava) starts the Activities list filtered to that Source.
        if let source = UserDefaults.standard.string(forKey: "FilterSource"),
           let app = [SourceApp.garmin, .strava].first(where: { $0.name == source }) {
            activities.filter.sourceBundleIdentifiers = [app.bundleIdentifier]
        }
        // `-FilterMissing Strava` (or "Apple Health") starts it filtered to Activities missing there.
        if let missing = UserDefaults.standard.string(forKey: "FilterMissing"),
           let service = Service.allCases.first(where: { $0.displayName == missing }) {
            activities.filter.missingFrom = [service]
        }
        // `-ShowImportPreview YES` opens Transfers › Import from Garmin › Preview (last 30 days);
        // add `-AutoImport YES` to start the Import too.
        if UserDefaults.standard.bool(forKey: "ShowImportPreview") || UserDefaults.standard.bool(forKey: "OpenTransfers") {
            router.selectedTab = .transfers
        }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(router)
                .environment(garmin)
                .environment(imports)
                .environment(strava)
                .environment(autoSync)
                .onOpenURL { url in
                    guard StravaAuthorization.isCallback(url) else { return }
                    Task { await strava.finishAppSignIn(url) }
                }
        }
    }

    /// In sample data mode Strava's credentials and tokens are kept in memory. `-SampleStrava configured`
    /// fakes an entered API app; `-SampleStrava connected` a connected athlete, whose Strava Activities
    /// come from `SampleStravaService`.
    private static func makeSampleStravaConnection(service: SampleStravaService) -> StravaConnection {
        let credentials = InMemorySecretStore(), tokens = InMemorySecretStore()
        let defaults = UserDefaults(suiteName: "SampleData")!
        defaults.removeObject(forKey: "strava.revoked")
        let connection = StravaConnection(credentialStore: credentials, tokenStore: tokens, defaults: defaults,
                                          isSample: true, sampleService: service)
        #if DEBUG
        let mode = UserDefaults.standard.string(forKey: "SampleStrava")
        if mode == "configured" || mode == "connected" {
            try? connection.saveCredentials(StravaCredentials(clientID: "12345", clientSecret: String(repeating: "0", count: 40)))
        }
        if mode == "connected" {
            connection.connectSample()
        }
        #endif
        return connection
    }

    /// In sample data mode the Garmin key is kept in memory, so screenshots never touch the real Keychain,
    /// and Garmin Activities come from `SampleGarminService`.
    private static func makeSampleGarminConnection(service: SampleGarminService) -> GarminConnection {
        let defaults = UserDefaults(suiteName: "SampleData")!
        var secrets = InMemorySecretStore()
        #if DEBUG
        // `-SampleGarminKeyDays N` fakes a connected key that expires in N days.
        if let days = UserDefaults.standard.string(forKey: "SampleGarminKeyDays").flatMap(Int.init) {
            secrets = InMemorySecretStore("sample-key")
            defaults.set(Calendar.current.date(byAdding: .day, value: days, to: .now), forKey: "garmin.key.expiresOn")
        } else {
            defaults.removeObject(forKey: "garmin.key.expiresOn")
        }
        #endif
        defaults.removeObject(forKey: "garmin.key.rejected")
        return GarminConnection(secretStore: secrets, defaults: defaults, sampleService: service)
    }
}
