import Core
import Foundation
import Testing

/// Strava in Merges and Strava's Import Preview. Generated data only.
@Suite struct StravaImportTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let watch = SourceApp(bundleIdentifier: "com.apple.health.watch", name: "Apple Watch")

    func strava(_ id: Int64, dayOffset: Double = 0, sport: String = "Ride") -> StravaActivity {
        StravaActivity(id: id, name: "Ride \(id)", sportType: sport, start: start + dayOffset * 86_400, duration: 3_600,
                       distanceMeters: 30_000, averageHeartRate: 140, averagePowerWatts: 210)
    }

    func workout(_ source: SourceApp, dayOffset: Double = 0, sync: String? = nil) -> WorkoutSummary {
        let begin = start + dayOffset * 86_400 + 30
        return WorkoutSummary(id: UUID(), kind: .cycling, typeName: "Cycling", start: begin, end: begin + 3_500,
                              source: source, averageHeartRate: 138, syncIdentifier: sync)
    }

    @Test func stravaRanksLastUnlessMoved() {
        let fromStrava = ActivityRecord.strava(strava(1))
        let fromWatch = ActivityRecord.workout(workout(watch))
        let importedFromStrava = ActivityRecord.workout(workout(.healthSync, sync: "strava:1"))
        // Apple Watch isn't listed, yet still comes before Strava.
        #expect(MergePriority.default.sorted([fromStrava, fromWatch]) == [fromWatch, fromStrava])
        #expect(MergePriority.key(for: importedFromStrava) == MergePriority.strava)
        let moved = MergePriority(order: [MergePriority.strava, MergePriority.garmin])
        #expect(moved.sorted([fromWatch, fromStrava]) == [fromStrava, fromWatch])
    }

    @Test func mergeIncludesStravaButNotHealthSyncsImportOfIt() {
        let activity = strava(1)
        let other = workout(watch)
        let ownImport = workout(.healthSync, sync: activity.syncIdentifier)
        let group = DuplicateGroups.activities(from: [.strava(activity), .workout(other), .workout(ownImport)])[0]
        let request = MergeRequest(activity: group)
        #expect(request.strava == activity)
        #expect(Set(request.candidates.map(\.id)) == [ActivityRecord.strava(activity).id, ActivityRecord.workout(other).id])
        #expect(request.ownWorkoutsToDelete == [ownImport])
        #expect(request.replacedWorkouts == [other])
    }

    @Test func previewImportsOnlyWhatsOnlyOnStrava() {
        let new = strava(1, dayOffset: 0)
        let inHealth = strava(2, dayOffset: 1)
        let imported = strava(3, dayOffset: 2)
        let onGarmin = strava(4, dayOffset: 3)
        let queued = strava(5, dayOffset: 4)
        let run = strava(6, dayOffset: 5, sport: "Run")
        let surfing = strava(7, dayOffset: 6, sport: "Surfing")
        let garmin = GarminActivity(id: 40, name: "", typeKey: "road_biking", start: onGarmin.start, duration: 3_600)
        let preview = StravaImportPreview(
            strava: [new, inHealth, imported, onGarmin, queued, run, surfing],
            workouts: [workout(watch, dayOffset: 1), workout(.healthSync, dayOffset: 2, sync: "strava:3")],
            garmin: [garmin],
            queued: [5]
        )
        #expect(preview.new == [run, new])
        let reasons = Dictionary(uniqueKeysWithValues: preview.skipped.map { ($0.id, $0.reason) })
        #expect(reasons == [
            2: .inAppleHealth(sourceName: "Apple Watch"),
            3: .alreadyImported,
            4: .onGarmin,
            5: .alreadyQueued,
            7: .typeNotSupported(typeName: "Surfing"),
        ])
        #expect(preview.seesOtherAppsWorkouts)
        // Newest first.
        #expect(preview.skipped.map(\.id) == [7, 5, 4, 3, 2])
    }

    @Test func importKeepsElevationInTheRouteAndDropsItIndoors() {
        let activity = strava(1)
        let altitude = MeasurementSeries(kind: .altitude, samples: [MeasurementSample(date: start, value: 400)])
        let power = MeasurementSeries(kind: .power, samples: [MeasurementSample(date: start, value: 200)])
        let route = [RoutePoint(date: start, latitude: 47, longitude: 8), RoutePoint(date: start + 1, latitude: 47.001, longitude: 8)]
        let outdoor = StravaImport.newWorkout(activity, measurements: [altitude, power], route: route, activeEnergyKilocalories: 700)
        #expect(outdoor.measurements.map(\.kind) == [.power] && outdoor.route.count == 2)
        #expect(outdoor.syncIdentifier == "strava:1" && outdoor.activeEnergyKilocalories == 700)
        let virtual = StravaImport.newWorkout(strava(2, sport: "VirtualRide"), measurements: [power], route: route, activeEnergyKilocalories: nil)
        #expect(virtual.isIndoor && virtual.route.isEmpty)
    }
}
