import HealthStore

extension ActivitiesModel {
    /// Generated sample data for SwiftUI previews.
    static var preview: ActivitiesModel {
        ActivitiesModel(store: InMemoryWorkoutStore(sample: .generate(count: 40, endingAt: .now)))
    }
}
