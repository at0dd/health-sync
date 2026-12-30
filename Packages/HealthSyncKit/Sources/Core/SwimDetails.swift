import Foundation

/// What a swim has beyond its Measurements: the pool's length, each length swum, and strokes.
public struct SwimDetails: Sendable, Hashable {
    public enum Stroke: String, CaseIterable, Sendable, Hashable {
        case freestyle, backstroke, breaststroke, butterfly, mixed
        /// Garmin's drill log: kicking or another exercise, so strokes aren't counted.
        case drill

        public var displayName: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
    }

    /// One length of the pool. Rests between them aren't lengths.
    public struct Length: Sendable, Hashable {
        public var times: DateInterval
        public var strokes: Int?
        public var stroke: Stroke?

        public init(times: DateInterval, strokes: Int? = nil, stroke: Stroke? = nil) {
            self.times = times
            self.strokes = strokes
            self.stroke = stroke
        }
    }

    /// `nil` in open water.
    public var poolLengthMeters: Double?
    /// Oldest first; always empty in open water.
    public var lengths: [Length]
    /// Over the whole swim.
    public var strokes: Int?

    /// `nil` when there's nothing to tell.
    /// - Parameter strokes: the total when it isn't known for each length, as in open water.
    public init?(poolLengthMeters: Double?, lengths: [Length] = [], strokes: Int? = nil) {
        let pool = poolLengthMeters.flatMap { $0 > 0 ? $0 : nil }
        self.poolLengthMeters = pool
        self.lengths = pool == nil ? [] : lengths.filter { $0.times.duration > 0 }.sorted { $0.times.start < $1.times.start }
        let counted = lengths.reduce(0) { $0 + ($1.strokes ?? 0) }
        self.strokes = counted > 0 ? counted : strokes.flatMap { $0 > 0 ? $0 : nil }
        if pool == nil, self.strokes == nil { return nil }
    }

    /// The lengths within a Workout's times.
    public func clipped(from start: Date, to end: Date) -> SwimDetails? {
        guard start < end else { return nil }
        let window = DateInterval(start: start, end: end)
        return SwimDetails(poolLengthMeters: poolLengthMeters, lengths: lengths.compactMap { length in
            length.times.intersection(with: window).map { Length(times: $0, strokes: length.strokes, stroke: length.stroke) }
        }, strokes: strokes)
    }

    /// The stroke most lengths were swum in.
    public var mainStroke: Stroke? {
        let counts = Dictionary(grouping: lengths.compactMap(\.stroke), by: { $0 }).mapValues(\.count)
        return Stroke.allCases.filter { counts[$0] != nil }.max { counts[$0]! < counts[$1]! }
    }

    /// Seconds plus strokes for a length, averaged over those with strokes counted. Lower is more efficient.
    public var averageSWOLF: Double? {
        let counted = lengths.filter { ($0.strokes ?? 0) > 0 }
        guard !counted.isEmpty else { return nil }
        return counted.reduce(0) { $0 + $1.times.duration + Double($1.strokes ?? 0) } / Double(counted.count)
    }

    /// The pool's length in the unit it was built in: 22.86 m is a 25-yard pool.
    public static func poolSize(meters: Double) -> (value: Double, isYards: Bool) {
        let yards = meters / 0.9144
        func isWhole(_ value: Double) -> Bool { abs(value - value.rounded()) < 0.02 }
        return !isWhole(meters) && isWhole(yards) ? (yards.rounded(), true) : (isWhole(meters) ? meters.rounded() : meters, false)
    }
}
