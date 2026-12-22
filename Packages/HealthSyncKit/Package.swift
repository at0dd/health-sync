// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "HealthSyncKit",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "Core", targets: ["Core"]),
        .library(name: "HealthStore", targets: ["HealthStore"]),
        .library(name: "GarminClient", targets: ["GarminClient"]),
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
        // Garmin Connect Personal API: key exchange, requests, and Keychain storage for the key.
        .target(name: "GarminClient", dependencies: ["Core"]),
        // Reading (and, for generated data, writing) FIT activity files.
        .target(name: "FITCodec", dependencies: ["Core", .product(name: "FITSwiftSDK", package: "fit-swift-sdk")]),
        // Imports: the queue, Staging and writing to Apple Health.
        .target(name: "SyncEngine", dependencies: ["Core", "FITCodec", "GarminClient", "HealthStore"]),
        .testTarget(name: "CoreTests", dependencies: ["Core"]),
        .testTarget(name: "FITCodecTests", dependencies: ["FITCodec"]),
        .testTarget(name: "GarminClientTests", dependencies: ["GarminClient"]),
        .testTarget(name: "HealthStoreTests", dependencies: ["HealthStore"]),
        .testTarget(name: "SyncEngineTests", dependencies: ["SyncEngine"]),
    ]
)
