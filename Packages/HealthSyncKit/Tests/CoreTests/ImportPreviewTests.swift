import Core
import Foundation
import Testing

@Suite struct ImportPreviewTests {
    let base = Date(timeIntervalSince1970: 1_800_000_000)

    func garmin(_ id: Int64, day: Int, type: String = "road_biking") -> GarminActivity {
        GarminActivity(id: id, name: "A\(id)", typeKey: type, start: base + Double(day) * 86_400, duration: 3_600)
    }

    func workout(day: Int, source: SourceApp, syncIdentifier: String? = nil, minutesLate: Double = 0) -> WorkoutSummary {
        let start = base + Double(day) * 86_400 + minutesLate * 60
        return WorkoutSummary(id: UUID(), kind: .cycling, typeName: "Cycling", start: start, end: start + 3_600,
                              source: source, syncIdentifier: syncIdentifier)
    }

    @Test func sortsEachActivityIntoOneSection() {
        let garminConnect = SourceApp(bundleIdentifier: "com.garmin.connect.mobile", name: "Garmin Connect")
        let activities = [
            garmin(1, day: 0),                      // new
            garmin(2, day: 1),                      // Garmin Connect already saved it
            garmin(3, day: 2),                      // HealthSync imported it before
            garmin(4, day: 3, type: "surfing"),
            garmin(6, day: 5, type: "trail_running"), // new
            garmin(5, day: 4),                      // queued
        ]
        let workouts = [
            workout(day: 1, source: garminConnect, minutesLate: 1),
            workout(day: 2, source: .healthSync, syncIdentifier: "garmin:3"),
        ]
        let preview = ImportPreview(garmin: activities, workouts: workouts, queued: [5])

        #expect(preview.new.map(\.id) == [6, 1])
        #expect(preview.duplicates.map(\.id) == [2])
        #expect(preview.duplicates[0].workouts.map(\.source) == [garminConnect])
        #expect(preview.skipped.map(\.id) == [5, 4, 3])
        #expect(preview.skipped.map(\.reason) == [.alreadyQueued, .typeNotSupported(typeName: "Surfing"), .alreadyImported])
    }

    @Test func importedWorkoutMatchesItsGarminActivityByID() {
        // Even with different times, the sync identifier links them.
        let activity = garmin(9, day: 0)
        let imported = workout(day: 5, source: .healthSync, syncIdentifier: "garmin:9")
        #expect(DuplicateGroups.isSameActivity(activity.summary, imported))
        #expect(DuplicateGroups.activities(from: [.garmin(activity), .workout(imported)]).count == 1)
    }
}

extension ImportPreviewTests {
    @Test func notesWhetherOtherAppsWorkoutsAreVisible() {
        let ride = GarminActivity(id: 1, name: "Ride", typeKey: "road_biking", start: Date(timeIntervalSince1970: 1_800_000_000), duration: 3_600)
        let own = WorkoutSummary(id: UUID(), kind: .cycling, typeName: "Cycling", start: ride.start.addingTimeInterval(-86_400), end: ride.start.addingTimeInterval(-82_800),
                                 isIndoor: false, source: .healthSync)
        #expect(!ImportPreview(garmin: [ride], workouts: [own]).seesOtherAppsWorkouts)
        var watch = own
        watch.source = SourceApp(bundleIdentifier: "com.apple.health", name: "Apple Watch")
        #expect(ImportPreview(garmin: [ride], workouts: [own, watch]).seesOtherAppsWorkouts)
    }
}
