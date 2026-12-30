import Core
import Foundation
import SyncEngine
import Testing

/// Generated records only.
@Suite struct ActivityTransfersTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    var garmin: GarminActivity { GarminActivity(id: 7, name: "Hill Repeats", typeKey: "road_biking", start: start, duration: 3_600) }
    var strava: StravaActivity { StravaActivity(id: 70, name: "Hill Repeats", sportType: "Ride", start: start, duration: 3_600) }

    func workout(_ source: SourceApp, sync: String? = nil, merge: Bool = false) -> WorkoutSummary {
        WorkoutSummary(id: UUID(), kind: .cycling, typeName: "Cycling", start: start, end: start + 3_600, source: source,
                       syncIdentifier: sync, isMerge: merge)
    }

    let watch = SourceApp(bundleIdentifier: "com.apple.health", name: "Apple Watch")

    @Test func garminOnlyRideCanBeSavedAndUploaded() {
        let activity = Activity(records: [.garmin(garmin)])
        #expect(ActivityTransfers.saveToAppleHealth(activity) == .importGarmin(garmin))
        // Saved first, then uploaded from Garmin's file.
        #expect(ActivityTransfers.uploadToStrava(activity) == [.importGarmin(garmin), .uploadStrava(UploadRequest(garmin: garmin))])
    }

    @Test func stravaOnlyRideCanOnlyBeSaved() {
        let activity = Activity(records: [.strava(strava)])
        #expect(ActivityTransfers.saveToAppleHealth(activity) == .importStrava(strava))
        #expect(ActivityTransfers.uploadToStrava(activity).isEmpty)
    }

    @Test func importedRideUploadsHealthSyncsWorkout() {
        let imported = workout(.healthSync, sync: "garmin:7")
        let activity = Activity(records: [.garmin(garmin), .workout(imported)])
        #expect(ActivityTransfers.saveToAppleHealth(activity) == nil)
        #expect(ActivityTransfers.uploadToStrava(activity) == [.uploadStrava(UploadRequest(workout: imported, garmin: garmin))])
        // Nothing to do once Strava has it.
        #expect(ActivityTransfers.uploadToStrava(Activity(records: [.garmin(garmin), .workout(imported), .strava(strava)])).isEmpty)
    }

    @Test func mergedWorkoutIsTheOneUploaded() {
        let imported = workout(.healthSync, sync: "garmin:7")
        let merged = workout(.healthSync, sync: "merge:garmin:7", merge: true)
        let activity = Activity(records: [.garmin(garmin), .workout(imported), .workout(merged), .workout(workout(watch))])
        #expect(ActivityTransfers.uploadToStrava(activity) == [.uploadStrava(UploadRequest(workout: merged, garmin: garmin))])
    }

    @Test func otherAppsWorkoutsAreNotUploaded() {
        let activity = Activity(records: [.workout(workout(watch))])
        #expect(ActivityTransfers.saveToAppleHealth(activity) == nil)
        #expect(ActivityTransfers.uploadToStrava(activity).isEmpty)
        // HealthSync's import from Strava, with the Strava record not loaded, isn't sent back.
        #expect(ActivityTransfers.uploadToStrava(Activity(records: [.workout(workout(.healthSync, sync: "strava:70"))])).isEmpty)
    }

    @Test func otherSportsCanBeSaved() {
        let hike = GarminActivity(id: 8, name: "Hike", typeKey: "hiking", start: start, duration: 3_600)
        #expect(ActivityTransfers.saveToAppleHealth(Activity(records: [.garmin(hike)])) == .importGarmin(hike))
    }

    @Test func unknownTypesCantBeSaved() {
        let surfing = GarminActivity(id: 8, name: "Surfing", typeKey: "surfing", start: start, duration: 3_600)
        #expect(ActivityTransfers.saveToAppleHealth(Activity(records: [.garmin(surfing)])) == nil)
        #expect(ActivityTransfers.uploadToStrava(Activity(records: [.garmin(surfing)])).isEmpty)
    }
}
