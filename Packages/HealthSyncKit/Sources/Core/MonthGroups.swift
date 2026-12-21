import Foundation

/// Workouts that started in the same calendar month, for the Activities list's sections.
public struct MonthGroup: Sendable, Hashable, Identifiable {
    /// The first moment of the month.
    public var month: Date
    public var workouts: [WorkoutSummary]

    public var id: Date { month }
}

extension Array where Element == WorkoutSummary {
    /// Groups workouts by the month they started in, keeping the array's order
    /// (newest first in the Activities list). Assumes workouts of a month are adjacent.
    public func groupedByMonth(calendar: Calendar = .current) -> [MonthGroup] {
        var groups: [MonthGroup] = []
        for workout in self {
            let month = calendar.dateInterval(of: .month, for: workout.start)?.start ?? workout.start
            if groups.last?.month == month {
                groups[groups.count - 1].workouts.append(workout)
            } else {
                groups.append(MonthGroup(month: month, workouts: [workout]))
            }
        }
        return groups
    }
}
