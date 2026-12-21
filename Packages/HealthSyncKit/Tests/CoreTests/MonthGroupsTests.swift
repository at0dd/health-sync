import Core
import Foundation
import Testing

@Suite struct MonthGroupsTests {
    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    func workout(_ year: Int, _ month: Int, _ day: Int) -> WorkoutSummary {
        let start = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
        return WorkoutSummary(id: UUID(), kind: .cycling, typeName: "Cycling", start: start, end: start.addingTimeInterval(3_600),
                              source: SourceApp(bundleIdentifier: "a", name: "A"))
    }

    @Test func groupsNewestFirstByMonth() {
        let workouts = [workout(2026, 12, 20), workout(2026, 12, 1), workout(2026, 11, 30), workout(2025, 12, 31)]
        let groups = workouts.groupedByMonth(calendar: calendar)

        #expect(groups.map(\.workouts.count) == [2, 1, 1])
        #expect(groups.map { calendar.component(.month, from: $0.month) } == [12, 11, 12])
        #expect(groups.map { calendar.component(.year, from: $0.month) } == [2026, 2026, 2025])
        #expect(groups.flatMap(\.workouts) == workouts)
    }

    @Test func emptyInputGivesNoGroups() {
        #expect([WorkoutSummary]().groupedByMonth(calendar: calendar).isEmpty)
    }
}
