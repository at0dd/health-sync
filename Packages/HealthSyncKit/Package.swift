// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "HealthSyncKit",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "Core", targets: ["Core"]),
        .library(name: "HealthStore", targets: ["HealthStore"]),
        .library(name: "GarminClient", targets: ["GarminClient"]),
    ],
    targets: [
        // Pure Swift domain model: no Apple Health or UI frameworks.
        .target(name: "Core"),
        // Apple Health behind the `WorkoutStore` interface, plus an in-memory fake.
        .target(name: "HealthStore", dependencies: ["Core"]),
        // Garmin Connect Personal API: key exchange, requests, and Keychain storage for the key.
        .target(name: "GarminClient", dependencies: ["Core"]),
        .testTarget(name: "CoreTests", dependencies: ["Core"]),
        .testTarget(name: "GarminClientTests", dependencies: ["GarminClient"]),
        .testTarget(name: "HealthStoreTests", dependencies: ["HealthStore"]),
    ]
)
