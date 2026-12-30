import Foundation

/// Times during an Activity when its timer was stopped.
public enum Pauses {
    /// Pairs up timer events. A stop that's never followed by a start is returned separately: it's usually just
    /// the end of the recording.
    public static func intervals(from events: [(date: Date, isStop: Bool)]) -> (pauses: [DateInterval], stopped: Date?) {
        var pauses: [DateInterval] = []
        var stopped: Date?
        for event in events.sorted(by: { $0.date < $1.date }) {
            if event.isStop {
                stopped = stopped ?? event.date
            } else if let start = stopped {
                if event.date > start { pauses.append(DateInterval(start: start, end: event.date)) }
                stopped = nil
            }
        }
        return (pauses, stopped)
    }

    /// The parts of `pauses` within a Workout's times.
    public static func clipped(_ pauses: [DateInterval], from start: Date, to end: Date) -> [DateInterval] {
        guard start < end else { return [] }
        return pauses.compactMap { $0.intersection(with: DateInterval(start: start, end: end)) }.filter { $0.duration > 0 }
    }
}
