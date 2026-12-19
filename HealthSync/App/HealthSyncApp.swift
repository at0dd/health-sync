import HealthStore
import SwiftUI

@main
struct HealthSyncApp: App {
    @State private var model = ActivitiesModel(store: HealthSyncApp.makeStore())

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
        }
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
