import Foundation

/// Anything listed by when it started.
public protocol Dated {
    var start: Date { get }
}

extension WorkoutSummary: Dated {}
extension Activity: Dated {}

/// Items that started in the same calendar month, for the Activities list's sections.
public struct MonthGroup<Item: Dated & Hashable & Sendable>: Sendable, Hashable, Identifiable {
    /// The first moment of the month.
    public var month: Date
    public var items: [Item]

    public var id: Date { month }
}

extension Array where Element: Dated & Hashable & Sendable {
    /// Groups items by the month they started in, keeping the array's order
    /// (newest first in the Activities list). Assumes items of a month are adjacent.
    public func groupedByMonth(calendar: Calendar = .current) -> [MonthGroup<Element>] {
        var groups: [MonthGroup<Element>] = []
        for item in self {
            let month = calendar.dateInterval(of: .month, for: item.start)?.start ?? item.start
            if groups.last?.month == month {
                groups[groups.count - 1].items.append(item)
            } else {
                groups.append(MonthGroup(month: month, items: [item]))
            }
        }
        return groups
    }
}
