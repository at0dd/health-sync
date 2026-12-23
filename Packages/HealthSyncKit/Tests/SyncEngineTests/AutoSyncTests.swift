import Core
import Foundation
import SyncEngine
import Testing

/// Generated records only.
@Suite struct AutoSyncTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let day: TimeInterval = 86_400
    let connect = SourceApp(bundleIdentifier: "com.garmin.connect.mobile", name: "Garmin Connect")

    func ride(_ id: Int64, daysAgo: Double) -> GarminActivity {
        GarminActivity(id: id, name: "Ride \(id)", typeKey: "road_biking", start: now - daysAgo * day, duration: 3_600)
    }

    func stravaRide(_ id: Int64, daysAgo: Double) -> StravaActivity {
        StravaActivity(id: id, name: "Zwift \(id)", sportType: "VirtualRide", start: now - daysAgo * day + 1_800, duration: 1_200)
    }

    func copy(of activity: GarminActivity, from source: SourceApp) -> WorkoutSummary {
        WorkoutSummary(id: UUID(), kind: .cycling, typeName: "Cycling", start: activity.start, end: activity.end, source: source)
    }

    @Test func importsNewRidesFromTheStartDateOnAndUploadsThoseStravaLacks() {
        let old = ride(1, daysAgo: 10), onStrava = ride(2, daysAgo: 3), new = ride(3, daysAgo: 1)
        var preview = ImportPreview(garmin: [old, onStrava, new], workouts: [])
        preview.checkStrava([StravaActivity(id: 20, name: "Ride 2", sportType: "Ride", start: onStrava.start, duration: 3_600)])

        let plan = AutoSyncPlan(garmin: preview, strava: nil, options: .init(since: now - 5 * day))

        #expect(plan.imports == [new, onStrava])
        #expect(plan.uploads == [new])
        // Oldest first, each upload right after its import.
        #expect(plan.actions == [.importGarmin(onStrava), .importGarmin(new), .uploadStrava(UploadRequest(garmin: new))])
    }

    @Test func uploadsNothingWhenTurnedOffOrStravaWasntChecked() {
        let new = ride(3, daysAgo: 1)
        var checked = ImportPreview(garmin: [new], workouts: [])
        checked.checkStrava([])
        #expect(AutoSyncPlan(garmin: checked, strava: nil, options: .init(since: .distantPast, uploadToStrava: false)).uploads.isEmpty)
        // Without Strava's list it might already be there.
        let unchecked = ImportPreview(garmin: [new], workouts: [])
        #expect(AutoSyncPlan(garmin: unchecked, strava: nil, options: .init(since: .distantPast)).uploads.isEmpty)
        #expect(AutoSyncPlan(garmin: checked, strava: nil, options: .init(since: .distantPast)).uploads == [new])
    }

    @Test func leavesOtherAppsCopiesForReview() {
        let duplicate = ride(4, daysAgo: 1)
        let preview = ImportPreview(garmin: [duplicate], workouts: [copy(of: duplicate, from: connect)])

        let plan = AutoSyncPlan(garmin: preview, strava: nil, options: .init(since: now - 5 * day))

        #expect(plan.isEmpty)
        #expect(plan.needsReview.map(\.activity) == [duplicate])
    }

    @Test func importsStravaOnlyRidesOnlyWhenChosen() {
        let zwift = stravaRide(30, daysAgo: 2), older = stravaRide(31, daysAgo: 9)
        let preview = StravaImportPreview(strava: [zwift, older], workouts: [])

        #expect(AutoSyncPlan(garmin: nil, strava: preview, options: .init(since: now - 5 * day)).isEmpty)
        let plan = AutoSyncPlan(garmin: nil, strava: preview, options: .init(since: now - 5 * day, importStravaOnly: true))
        #expect(plan.stravaImports == [zwift])
        #expect(plan.actions == [.importStrava(zwift)])
    }

    @Test func doesntRetryRidesThatFailedBefore() {
        let broken = ride(5, daysAgo: 1)
        var preview = ImportPreview(garmin: [broken], workouts: [])
        preview.checkStrava([])
        let failed: Set<String> = [ImportQueue.Item(action: .importGarmin(broken)).id]

        #expect(AutoSyncPlan(garmin: preview, strava: nil, options: .init(since: .distantPast), failed: failed).isEmpty)
    }

    @Test func windowReachesBackPastTheLastCheckButNotBeforeTheStartDate() {
        // A month at least, so rides waiting for review stay listed.
        #expect(AutoSyncPlan.window(since: .distantPast, lastChecked: now - day, now: now).start == now - 30 * day)
        // A week before the last check when the app wasn't opened for longer.
        #expect(AutoSyncPlan.window(since: .distantPast, lastChecked: now - 60 * day, now: now).start == now - 67 * day)
        #expect(AutoSyncPlan.window(since: now - 2 * day, lastChecked: nil, now: now).start == now - 2 * day)
        // A start date in the future gives an empty window rather than a backwards one.
        #expect(AutoSyncPlan.window(since: now + day, lastChecked: nil, now: now).duration == 0)
    }
}
