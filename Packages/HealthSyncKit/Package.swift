// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "HealthSyncKit",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "Core", targets: ["Core"]),
        .library(name: "HealthStore", targets: ["HealthStore"]),
        .library(name: "APISupport", targets: ["APISupport"]),
        .library(name: "GarminClient", targets: ["GarminClient"]),
        .library(name: "StravaClient", targets: ["StravaClient"]),
        .library(name: "FITCodec", targets: ["FITCodec"]),
        .library(name: "SyncEngine", targets: ["SyncEngine"]),
    ],
    dependencies: [
        .package(url: "https://github.com/garmin/fit-swift-sdk.git", from: "21.223.0"),
    ],
    targets: [
        // Pure Swift domain model: no Apple Health or UI frameworks.
        .target(name: "Core"),
        // Apple Health behind the `WorkoutStore` interface, plus an in-memory fake.
        .target(name: "HealthStore", dependencies: ["Core"]),
        // What both service clients share: the HTTP transport and Keychain storage.
        .target(name: "APISupport"),
        // Garmin Connect Personal API: key exchange and requests.
        .target(name: "GarminClient", dependencies: ["Core", "APISupport"]),
        // Strava API: OAuth with the user's own API app, token refresh and requests.
        .target(name: "StravaClient", dependencies: ["Core", "APISupport"]),
        // Reading FIT activity files, and writing them for Uploads and generated data.
        .target(name: "FITCodec", dependencies: ["Core", .product(name: "FITSwiftSDK", package: "fit-swift-sdk")]),
        // Imports and Uploads: the queue, Staging, writing to Apple Health and uploading to Strava.
        .target(name: "SyncEngine", dependencies: ["Core", "FITCodec", "GarminClient", "HealthStore", "StravaClient"]),
        .testTarget(name: "CoreTests", dependencies: ["Core"]),
        .testTarget(name: "FITCodecTests", dependencies: ["FITCodec"]),
        .testTarget(name: "GarminClientTests", dependencies: ["GarminClient", "APISupport"]),
        .testTarget(name: "HealthStoreTests", dependencies: ["HealthStore"]),
        .testTarget(name: "StravaClientTests", dependencies: ["StravaClient", "APISupport"]),
        .testTarget(name: "SyncEngineTests", dependencies: ["SyncEngine", "StravaClient"]),
    ]
)
