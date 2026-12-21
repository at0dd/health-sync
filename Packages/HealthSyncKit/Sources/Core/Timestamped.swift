import Foundation

/// Something recorded at a moment in an Activity: a Measurement sample or a route point.
public protocol Timestamped {
    var date: Date { get }
}

extension MeasurementSample: Timestamped {}
extension RoutePoint: Timestamped {}

extension Array where Element: Timestamped {
    /// The element nearest to `date`, found by binary search. The array must be sorted by date.
    public func nearest(to date: Date) -> Element? {
        guard !isEmpty else { return nil }
        var low = 0, high = count
        while low < high {
            let mid = (low + high) / 2
            if self[mid].date < date { low = mid + 1 } else { high = mid }
        }
        if low == 0 { return self[0] }
        if low == count { return self[count - 1] }
        let before = self[low - 1], after = self[low]
        return date.timeIntervalSince(before.date) <= after.date.timeIntervalSince(date) ? before : after
    }
}

extension Array {
    /// At most `maxCount` evenly spaced elements, always keeping the first and last.
    /// Used to draw long routes and charts cheaply without changing their shape much.
    public func downsampled(to maxCount: Int) -> [Element] {
        guard count > maxCount, maxCount >= 2 else { return self }
        let step = Double(count - 1) / Double(maxCount - 1)
        return (0..<maxCount).map { self[Int((Double($0) * step).rounded())] }
    }
}

extension MeasurementSeries {
    /// At most `maxCount` samples, each the average of a run of neighbouring samples, for charts.
    public func averaged(to maxCount: Int) -> [MeasurementSample] {
        guard samples.count > maxCount, maxCount > 0 else { return samples }
        let bucket = Int((Double(samples.count) / Double(maxCount)).rounded(.up))
        return stride(from: 0, to: samples.count, by: bucket).map { start in
            let slice = samples[start..<Swift.min(start + bucket, samples.count)]
            let average = slice.reduce(0) { $0 + $1.value } / Double(slice.count)
            return MeasurementSample(date: slice[slice.startIndex].date, value: average)
        }
    }
}

extension MeasurementSeries {
    /// Elevation taken from a route's altitudes, or `nil` when the route has none.
    public static func altitude(from route: [RoutePoint]) -> MeasurementSeries? {
        let samples = route.compactMap { point in
            point.altitudeMeters.map { MeasurementSample(date: point.date, value: $0) }
        }
        return samples.isEmpty ? nil : MeasurementSeries(kind: .altitude, samples: samples)
    }
}
