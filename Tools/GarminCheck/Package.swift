// swift-tools-version: 6.2
import PackageDescription

/// Throwaway check (M1): does the Garmin Personal API return original FIT files with power and cadence?
/// Not part of the app. Run: swift run --package-path Tools/GarminCheck garmin-check --key-file <path>
let package = Package(
    name: "GarminCheck",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(url: "https://github.com/garmin/fit-swift-sdk.git", from: "21.223.0"),
    ],
    targets: [
        .executableTarget(
            name: "garmin-check",
            dependencies: [.product(name: "FITSwiftSDK", package: "fit-swift-sdk")],
            path: "Sources/GarminCheck"
        ),
    ]
)
