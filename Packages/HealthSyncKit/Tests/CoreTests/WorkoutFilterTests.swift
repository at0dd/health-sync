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
