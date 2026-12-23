import Core
import Foundation
import Testing

@Suite struct WorkoutFilterTests {
    let garmin = SourceApp(bundleIdentifier: "com.garmin.connect.mobile", name: "Garmin Connect")
    let watch = SourceApp(bundleIdentifier: "com.apple.health.watch", name: "Apple Watch")
    let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func workout(_ kind: ActivityKind, source: SourceApp, offsetDays: Double = 0) -> WorkoutSummary {
        let begin = start.addingTimeInterval(offsetDays * 86_400)
        return WorkoutSummary(id: UUID(), kind: kind, typeName: kind.displayName,
                              start: begin, end: begin.addingTimeInterval(3_600), source: source)
    }

    @Test func emptyFilterMatchesEverything() {
        #expect(!WorkoutFilter.all.isActive)
        #expect(WorkoutFilter.all.matches(workout(.cycling, source: garmin)))
        #expect(WorkoutFilter.all.matches(workout(.other, source: watch)))
    }

    @Test func sourceFilterKeepsWholeActivities() {
        let ride = GarminActivity(id: 1, name: "Ride", typeKey: "road_biking", start: start, duration: 3_600)
        let imported = WorkoutSummary(id: UUID(), kind: .cycling, typeName: "Cycling", start: start, end: start + 3_600,
                                      source: .healthSync, syncIdentifier: "garmin:1")
        let both = Activity(records: [.garmin(ride), .workout(imported)])
        let watchOnly = Activity(records: [.workout(workout(.cycling, source: watch, offsetDays: 2))])

        let toGarmin = WorkoutFilter(sourceBundleIdentifiers: [SourceApp.garmin.bundleIdentifier])
        #expect(toGarmin.matches(both))
        #expect(!toGarmin.matches(watchOnly))
    }

    @Test func missingFilterKeepsActivitiesWithoutACopy() {
        let ride = GarminActivity(id: 1, name: "Ride", typeKey: "road_biking", start: start, duration: 3_600)
        let zwift = StravaActivity(id: 2, name: "Zwift", sportType: "VirtualRide", start: start + 86_400, duration: 1_800)
        let garminOnly = Activity(records: [.garmin(ride)])
        let stravaOnly = Activity(records: [.strava(zwift)])
        let saved = Activity(records: [.workout(workout(.cycling, source: watch, offsetDays: 3))])

        let notInHealth = WorkoutFilter(missingFrom: [.appleHealth])
        #expect(notInHealth.isActive)
        #expect(notInHealth.matches(garminOnly) && notInHealth.matches(stravaOnly) && !notInHealth.matches(saved))
        let notOnStrava = WorkoutFilter(missingFrom: [.strava])
        #expect(notOnStrava.matches(garminOnly) && !notOnStrava.matches(stravaOnly) && notOnStrava.matches(saved))
        // Either one, like the other chips.
        let either = WorkoutFilter(missingFrom: [.appleHealth, .strava])
        #expect(either.matches(stravaOnly) && either.matches(saved))
    }

    @Test func filtersBySourceApp() {
        let filter = WorkoutFilter(sourceBundleIdentifiers: [garmin.bundleIdentifier])
        #expect(filter.matches(workout(.cycling, source: garmin)))
        #expect(!filter.matches(workout(.cycling, source: watch)))
    }

    @Test func filtersByKind() {
        let filter = WorkoutFilter(kinds: [.cycling, .running])
        #expect(filter.matches(workout(.cycling, source: garmin)))
        #expect(filter.matches(workout(.running, source: watch)))
        #expect(!filter.matches(workout(.strength, source: watch)))
    }

    @Test func dateRangeUsesStartDate() {
        let filter = WorkoutFilter(dateRange: DateInterval(start: start, duration: 86_400))
        #expect(filter.matches(workout(.cycling, source: garmin)))
        #expect(!filter.matches(workout(.cycling, source: garmin, offsetDays: 2)))
        #expect(!filter.matches(workout(.cycling, source: garmin, offsetDays: -1)))
    }

    @Test func allConditionsMustMatch() {
        let filter = WorkoutFilter(sourceBundleIdentifiers: [garmin.bundleIdentifier], kinds: [.running])
        #expect(!filter.matches(workout(.cycling, source: garmin)))
        #expect(!filter.matches(workout(.running, source: watch)))
        #expect(filter.matches(workout(.running, source: garmin)))
    }
}
