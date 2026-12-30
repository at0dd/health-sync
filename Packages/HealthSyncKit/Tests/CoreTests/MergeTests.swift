import Core
import Foundation
import Testing

@Suite struct MergeTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let watch = SourceApp(bundleIdentifier: "com.apple.health.watch", name: "Apple Watch")
    let garminConnect = SourceApp(bundleIdentifier: "com.garmin.connect.mobile", name: "Garmin Connect")

    var ride: GarminActivity {
        GarminActivity(id: 7, name: "Ride", typeKey: "road_biking", start: start, duration: 3_600,
                       distanceMeters: 30_000, activeEnergyKilocalories: 800, averageHeartRate: 140, averagePowerWatts: 200, averageCadence: 85)
    }

    func workout(_ source: SourceApp, heartRate: Bool = true, offset: TimeInterval = 30, isMerge: Bool = false, sync: String? = nil) -> WorkoutSummary {
        WorkoutSummary(id: UUID(), kind: .cycling, typeName: "Cycling", start: start + offset, end: start + offset + 3_500,
                       source: source, distanceMeters: 29_500, averageHeartRate: heartRate ? 138 : nil,
                       syncIdentifier: sync, isMerge: isMerge)
    }

    func series(_ kind: MeasurementKind, from: Date, value: Double) -> MeasurementSeries {
        MeasurementSeries(kind: kind, samples: stride(from: -60.0, to: 3_700, by: 10).map { MeasurementSample(date: from + $0, value: value) })
    }

    func data(_ record: ActivityRecord, _ kinds: [MeasurementKind], value: Double, route: Bool = false) -> RecordData {
        let summary = record.summary
        return RecordData(
            summary: summary,
            measurements: kinds.map { series($0, from: summary.start, value: value) },
            route: route ? stride(from: 0.0, to: 3_600, by: 5).map { RoutePoint(date: summary.start + $0, latitude: 47, longitude: 8) } : []
        )
    }

    @Test func pausesFollowTheTimesAndClimbFollowsTheRoute() throws {
        var garmin = ride
        garmin.elevationGainMeters = 100
        var apple = workout(watch)
        apple.elevationGainMeters = 120
        let garminRecord = ActivityRecord.garmin(garmin), appleRecord = ActivityRecord.workout(apple)
        var totals = data(garminRecord, [.power], value: 1)
        totals.pauses = [DateInterval(start: start + 600, duration: 300)]
        let merged = try #require(MergePlanner.workout(for: MergeRequest(garmin: garmin, workouts: [apple]), data: [
            garminRecord.id: totals, appleRecord.id: data(appleRecord, [.heartRate], value: 2, route: true),
        ]))
        #expect(merged.pauses == totals.pauses)
        #expect(merged.elevationGainMeters == 120)
    }

    @Test func eachPartComesWholeFromTheBestRecordThatHasIt() throws {
        let apple = workout(watch)
        var request = MergeRequest(garmin: ride, workouts: [apple])
        let garminRecord = ActivityRecord.garmin(ride), appleRecord = ActivityRecord.workout(apple)
        let loaded = [
            garminRecord.id: data(garminRecord, [.power, .cadence, .speed], value: 1),  // no heart rate in this FIT file
            appleRecord.id: data(appleRecord, [.heartRate], value: 2, route: true),
        ]

        let merged = try #require(MergePlanner.workout(for: request, data: loaded, now: start + 86_400))
        #expect(merged.isMerge && merged.syncIdentifier == "merge:garmin:7")
        // Totals from Garmin (first by priority); heart rate and route from the only record with them.
        #expect(merged.start == ride.start && merged.distanceMeters == 30_000 && merged.activeEnergyKilocalories == 800)
        #expect(Set(merged.measurements.map(\.kind)) == [.heartRate, .power, .cadence, .speed])
        #expect(merged.measurements.first { $0.kind == .heartRate }?.average == 2)
        #expect(merged.measurements.first { $0.kind == .power }?.average == 1)
        // Samples outside the merged Workout's time are dropped.
        #expect(merged.measurements.allSatisfy { $0.samples.allSatisfy { $0.date >= merged.start && $0.date <= merged.end } })
        #expect(merged.route.count > 1 && !merged.isIndoor)

        // The user's choice wins when that record has the part.
        request.choices[.totals] = appleRecord.id
        request.choices[.power] = appleRecord.id  // Apple Watch has no power: falls back to Garmin
        let chosen = try #require(MergePlanner.workout(for: request, data: loaded))
        #expect(chosen.start == apple.start && chosen.distanceMeters == 29_500)
        #expect(chosen.measurements.first { $0.kind == .power }?.average == 1)
    }

    @Test func priorityOrdersSourceApps() {
        let apple = ActivityRecord.workout(workout(watch)), connect = ActivityRecord.workout(workout(garminConnect))
        let garmin = ActivityRecord.garmin(ride)
        #expect(MergePriority.default.sorted([connect, apple, garmin]).first == garmin)
        let watchFirst = MergePriority(order: [watch.bundleIdentifier, MergePriority.garmin])
        #expect(watchFirst.sorted([connect, garmin, apple]) == [apple, garmin, connect])
    }

    @Test func prefillsFromSummaries() {
        let apple = workout(watch)
        let request = MergeRequest(garmin: ride, workouts: [apple], priority: MergePriority(order: [watch.bundleIdentifier])).prefilled()
        #expect(request.choices[.heartRate] == ActivityRecord.workout(apple).id)
        #expect(request.choices[.power] == ActivityRecord.garmin(ride).id)  // only Garmin has power
        #expect(request.choices[.speed] == ActivityRecord.garmin(ride).id)
    }

    @Test func ownImportStandsInForGarminOnlyWhenGarminIsMissing() {
        let imported = workout(.healthSync, sync: "garmin:7")
        let connect = workout(garminConnect)
        let withGarmin = MergeRequest(garmin: ride, workouts: [imported, connect])
        #expect(withGarmin.candidates.count == 2)
        #expect(withGarmin.ownWorkoutsToDelete == [imported] && withGarmin.replacedWorkouts == [connect])
        let withoutGarmin = MergeRequest(garmin: nil, workouts: [imported, connect])
        #expect(withoutGarmin.candidates.count == 2)
        #expect(MergePriority.default.sorted(withoutGarmin.candidates).first == .workout(imported))
    }

    @Test func whenAnActivityNeedsMerging() {
        let connect = workout(garminConnect), apple = workout(watch)
        #expect(!Activity(records: [.garmin(ride)]).needsMerge)
        #expect(!Activity(records: [.garmin(ride), .workout(workout(.healthSync, sync: "garmin:7"))]).needsMerge)
        #expect(Activity(records: [.garmin(ride), .workout(connect)]).needsMerge)
        #expect(Activity(records: [.workout(apple), .workout(connect)]).needsMerge)
        let merged = Activity(records: [.garmin(ride), .workout(connect), .workout(workout(.healthSync, isMerge: true))])
        #expect(!merged.needsMerge && merged.awaitsCleanup)
    }

    @Test func previewPlansMergesAndSkipsMergedRides() {
        let connect = workout(garminConnect)
        let preview = ImportPreview(garmin: [ride], workouts: [connect])
        #expect(preview.duplicates.count == 1)
        #expect(preview.duplicates[0].merge.choices[.power] == ActivityRecord.garmin(ride).id)

        let merged = workout(.healthSync, isMerge: true, sync: "merge:garmin:7")
        #expect(ImportPreview(garmin: [ride], workouts: [connect, merged]).skipped.map(\.reason) == [.alreadyMerged])

        // Imported earlier, and Garmin Connect also has it: still worth merging.
        let imported = workout(.healthSync, sync: "garmin:7")
        let again = ImportPreview(garmin: [ride], workouts: [connect, imported])
        #expect(again.duplicates.first?.merge.ownWorkoutsToDelete == [imported])
    }
}
