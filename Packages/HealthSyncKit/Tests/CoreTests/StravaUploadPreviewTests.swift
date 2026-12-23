import Core
import Foundation
import Testing

/// Generated Workouts and Activities only.
@Suite struct StravaUploadPreviewTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    func own(_ day: Double, sync: String, merge: Bool = false) -> WorkoutSummary {
        WorkoutSummary(id: UUID(), kind: .cycling, typeName: "Cycling", start: start + day * 86_400, end: start + day * 86_400 + 3_600,
                       source: .healthSync, syncIdentifier: sync, isMerge: merge)
    }

    func garmin(_ id: Int64, day: Double) -> GarminActivity {
        GarminActivity(id: id, name: "Garmin \(id)", typeKey: "road_biking", start: start + day * 86_400, duration: 3_600)
    }

    @Test func uploadsOnlyHealthSyncsWorkoutsMissingOnStrava() {
        let imported = own(4, sync: "garmin:4")
        let merged = own(3, sync: "merge:garmin:3", merge: true)
        let fromStrava = own(2, sync: "strava:77")
        let onStrava = own(1, sync: "garmin:1")
        let queued = own(0, sync: "garmin:0")
        let watch = WorkoutSummary(id: UUID(), kind: .cycling, typeName: "Cycling", start: start + 5 * 86_400, end: start + 5 * 86_400 + 600,
                                   source: SourceApp(bundleIdentifier: "com.apple.health", name: "Apple Watch"))
        let stravaCopy = StravaActivity(id: 501, name: "Evening Spin", sportType: "Ride", start: onStrava.start + 30, duration: 3_500)

        let preview = StravaUploadPreview(
            workouts: [queued, onStrava, fromStrava, merged, imported, watch],
            strava: [stravaCopy],
            garmin: [garmin(4, day: 4), garmin(3, day: 3)],
            queued: ["garmin:0"]
        )

        #expect(preview.new.map(\.syncIdentifier) == ["garmin:4", "merge:garmin:3"])
        // Garmin's own file for its import; Apple Health's merged data for the Merge. Both keep Garmin's name.
        #expect(preview.new[0].usesGarminFile && preview.new[0].name == "Garmin 4")
        #expect(!preview.new[1].usesGarminFile && preview.new[1].name == "Garmin 3")
        #expect(preview.skipped.map(\.reason) == [.fromStrava, .onStrava(name: "Evening Spin"), .alreadyQueued])
        #expect(preview.skipped[1].reason.message == "Already on Strava as “Evening Spin”")
    }

    @Test func withoutGarminAnImportIsBuiltFromAppleHealth() {
        let preview = StravaUploadPreview(workouts: [own(0, sync: "garmin:8")], strava: [])
        #expect(preview.new.count == 1 && !preview.new[0].usesGarminFile && preview.new[0].name == nil)
    }

    @Test func findsTheGarminIDInSyncIdentifiers() {
        #expect(UploadRequest.garminID(in: "garmin:12") == 12)
        #expect(UploadRequest.garminID(in: "merge:garmin:12") == 12)
        #expect(UploadRequest.garminID(in: "strava:12") == nil)
        #expect(UploadRequest.garminID(in: "merge:\(UUID().uuidString)") == nil)
    }

    @Test func garminImportSkipsUploadsStravaAlreadyHas() {
        let onStrava = garmin(1, day: 1), missing = garmin(2, day: 2)
        var preview = ImportPreview(garmin: [onStrava, missing], workouts: [])
        #expect(preview.toUpload(from: preview.new).isEmpty)
        preview.checkStrava([StravaActivity(id: 9, name: "", sportType: "Ride", start: onStrava.start, duration: 3_600)])
        #expect(preview.onStrava == [1])
        #expect(preview.toUpload(from: preview.new).map(\.id) == [2])
    }
}
