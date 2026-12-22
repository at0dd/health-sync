import Foundation
import GarminClient
import HealthStore

extension ActivitiesModel {
    /// Generated sample data for SwiftUI previews.
    static var preview: ActivitiesModel {
        ActivitiesModel(
            store: InMemoryWorkoutStore(sample: .generate(count: 40, endingAt: .now)),
            garmin: GarminConnection(secretStore: InMemorySecretStore(), defaults: UserDefaults(suiteName: "Preview")!),
            garminIndexURL: nil
        )
    }
}
