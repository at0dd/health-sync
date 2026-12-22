import APISupport
import Foundation
import GarminClient
import HealthStore
import SyncEngine

extension ActivitiesModel {
    /// Generated sample data for SwiftUI previews.
    static var preview: ActivitiesModel {
        ActivitiesModel(
            store: InMemoryWorkoutStore(sample: .generate(count: 40, endingAt: .now)),
            garmin: GarminConnection(secretStore: InMemorySecretStore(), defaults: UserDefaults(suiteName: "Preview")!),
            garminIndexURL: nil,
            strava: StravaConnection(credentialStore: InMemorySecretStore(), tokenStore: InMemorySecretStore(),
                                     defaults: UserDefaults(suiteName: "Preview")!, isSample: true),
            stravaIndexURL: nil
        )
    }
}

extension ImportModel {
    /// An Import model over sample data that keeps everything in memory, for SwiftUI previews.
    static var preview: ImportModel {
        ImportModel(
            store: InMemoryWorkoutStore(sample: .generate(count: 40, endingAt: .now)),
            garmin: GarminConnection(secretStore: InMemorySecretStore(), defaults: UserDefaults(suiteName: "Preview")!),
            strava: StravaConnection(credentialStore: InMemorySecretStore(), tokenStore: InMemorySecretStore(),
                                     defaults: UserDefaults(suiteName: "Preview")!, isSample: true),
            staging: Staging(directory: URL.temporaryDirectory.appending(path: "PreviewStaging")),
            queueURL: nil, checklistURL: nil, defaults: UserDefaults(suiteName: "Preview")!
        )
    }
}
