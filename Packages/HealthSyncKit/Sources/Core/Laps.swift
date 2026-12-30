import Foundation

/// An Activity's laps, from the lap button or the watch's automatic ones.
public enum Laps {
    /// One lap's figures, worked out from the Measurements during it.
    public struct Summary: Sendable, Hashable, Identifiable {
        /// Counted from 1.
        public var id: Int
        /// Without pauses.
        public var duration: TimeInterval
        public var averageSpeed: Double?
        public var averagePowerWatts: Double?
        public var averageHeartRate: Double?
    }

    /// `laps` within a Workout's times, oldest first. Empty unless there are at least two: files always have
    /// one lap, covering everything.
    public static func clipped(_ laps: [DateInterval], from start: Date, to end: Date) -> [DateInterval] {
        let kept = Pauses.clipped(laps, from: start, to: end).filter { $0.duration >= 1 }.sorted { $0.start < $1.start }
        return kept.count > 1 ? kept : []
    }

    public static func summaries(_ laps: [DateInterval], pauses: [DateInterval], measurements: [MeasurementSeries]) -> [Summary] {
        laps.enumerated().map { index, lap in
            func average(_ kind: MeasurementKind) -> Double? {
                guard let series = measurements.first(where: { $0.kind == kind }) else { return nil }
                // A reading at the moment one lap ends belongs to the next.
                return MeasurementSeries(kind: kind, samples: series.samples.filter { $0.date >= lap.start && $0.date < lap.end }).average
            }
            let paused = Pauses.clipped(pauses, from: lap.start, to: lap.end).reduce(0) { $0 + $1.duration }
            return Summary(id: index + 1, duration: lap.duration - paused, averageSpeed: average(.speed),
                           averagePowerWatts: average(.power), averageHeartRate: average(.heartRate))
        }
    }
}
