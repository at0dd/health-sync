import GarminClient
import HealthStore
import SyncEngine
import SwiftUI
import UserNotifications

@main
struct HealthSyncApp: App {
    @State private var model: ActivitiesModel
    @State private var router: AppRouter
    @State private var garmin: GarminConnection
    @State private var imports: ImportModel
    private let notificationRouter: NotificationRouter

    init() {
        let isSample = UserDefaults.standard.bool(forKey: "SampleData") || !HealthKitWorkoutStore.isAvailable
        let garmin: GarminConnection
        let store: any WorkoutStore & WorkoutWriter
        if isSample {
            // Generated sample data replaces Apple Health and Garmin, e.g. in the Simulator, which has no workouts.
            var sample = SampleWorkouts.generate(count: 120, endingAt: .now)
            let garminService = SampleGarminService.make(from: &sample)
            store = InMemoryWorkoutStore(sample: sample)
            garmin = Self.makeSampleGarminConnection(service: garminService)
        } else {
            store = HealthKitWorkoutStore()
            garmin = GarminConnection()
        }
        _garmin = State(initialValue: garmin)
        _model = State(initialValue: ActivitiesModel(
            store: store, garmin: garmin, garminIndexURL: isSample ? nil : GarminSummaryIndex.defaultFileURL
        ))
        _imports = State(initialValue: ImportModel(
            store: store, garmin: garmin,
            staging: isSample ? Staging(directory: URL.temporaryDirectory.appending(path: "SampleStaging")) : .default,
            queueURL: isSample ? nil : ImportQueue.defaultFileURL,
            checklistURL: isSample ? nil : CleanupChecklist.defaultFileURL,
            defaults: isSample ? UserDefaults(suiteName: "SampleData")! : .standard
        ))

        let router = AppRouter()
        _router = State(initialValue: router)
        notificationRouter = NotificationRouter(router: router)
        UNUserNotificationCenter.current().delegate = notificationRouter
        #if DEBUG
        // `-OpenGarminSettings YES` opens Settings › Garmin, for screenshots without tapping.
        if UserDefaults.standard.bool(forKey: "OpenGarminSettings") { router.openGarminSettings() }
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
        }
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
