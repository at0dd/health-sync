import GarminClient
import HealthStore
import SwiftUI
import UserNotifications

@main
struct HealthSyncApp: App {
    @State private var model = ActivitiesModel(store: HealthSyncApp.makeStore())
    @State private var router: AppRouter
    @State private var garmin = HealthSyncApp.makeGarminConnection()
    private let notificationRouter: NotificationRouter

    init() {
        let router = AppRouter()
        _router = State(initialValue: router)
        notificationRouter = NotificationRouter(router: router)
        UNUserNotificationCenter.current().delegate = notificationRouter
        #if DEBUG
        // `-OpenGarminSettings YES` opens Settings › Garmin, for screenshots without tapping.
        if UserDefaults.standard.bool(forKey: "OpenGarminSettings") { router.openGarminSettings() }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(router)
                .environment(garmin)
        }
    }

    /// With `-SampleData YES` the Garmin key is kept in memory, so screenshots never touch the real Keychain.
    private static func makeGarminConnection() -> GarminConnection {
        if UserDefaults.standard.bool(forKey: "SampleData") {
            let defaults = UserDefaults(suiteName: "SampleData")!
            var store = InMemorySecretStore()
            #if DEBUG
            // `-SampleGarminKeyDays N` fakes a connected key that expires in N days.
            if let days = UserDefaults.standard.string(forKey: "SampleGarminKeyDays").flatMap(Int.init) {
                store = InMemorySecretStore("sample-key")
                defaults.set(Calendar.current.date(byAdding: .day, value: days, to: .now), forKey: "garmin.key.expiresOn")
            } else {
                defaults.removeObject(forKey: "garmin.key.expiresOn")
            }
            #endif
            return GarminConnection(secretStore: store, defaults: defaults)
        }
        return GarminConnection()
    }

    /// Generated sample data replaces Apple Health when launched with `-SampleData YES`
    /// (handy in the Simulator, which has no workouts) or when Apple Health is unavailable.
    private static func makeStore() -> any WorkoutStore {
        if UserDefaults.standard.bool(forKey: "SampleData") || !HealthKitWorkoutStore.isAvailable {
            return InMemoryWorkoutStore(sample: .generate(count: 120, endingAt: .now))
        }
        return HealthKitWorkoutStore()
    }
}
