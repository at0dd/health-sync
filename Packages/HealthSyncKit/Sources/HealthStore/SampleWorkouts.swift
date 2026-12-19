import Core
import Foundation

/// Generated, deterministic sample Workouts for tests and SwiftUI previews.
/// No real activity data is ever committed to the repo; this is the only sample data.
public struct SampleWorkouts: Sendable {
    public var workouts: [WorkoutSummary]
    public var measurements: [UUID: [MeasurementSeries]]
    public var routes: [UUID: [RoutePoint]]

    public static let garminConnect = SourceApp(bundleIdentifier: "com.garmin.connect.mobile", name: "Garmin Connect")
    public static let appleWatch = SourceApp(bundleIdentifier: "com.apple.health.sample-watch", name: "Apple Watch")
    public static let zwift = SourceApp(bundleIdentifier: "com.zwift.sample", name: "Zwift")

    /// Generates `count` Workouts, one per day, all starting before `endingAt`. The same seed always gives the same data.
    public static func generate(
        count: Int = 30,
        endingAt: Date = Date(timeIntervalSinceReferenceDate: 820_000_000),
        seed: UInt64 = 1,
        sampleInterval: TimeInterval = 5
    ) -> SampleWorkouts {
        var rng = SplitMix64(seed: seed)
        var result = SampleWorkouts(workouts: [], measurements: [:], routes: [:])

        for index in 0..<count {
            // Each Workout starts 3–15 hours before the end of its day, so none is in the future.
            let dayEnd = endingAt.addingTimeInterval(-Double(index) * 86_400)
            let start = dayEnd.addingTimeInterval(-Double(rng.next(in: 3...15)) * 3_600)
            let template = Template.allCases[Int(rng.next(in: 0...UInt64(Template.allCases.count - 1)))]
            let duration = Double(rng.next(in: 30...150)) * 60
            let id = UUID(seed: &rng)
            let sample = template.make(id: id, start: start, duration: duration, interval: sampleInterval, rng: &rng)
            result.workouts.append(sample.summary)
            result.measurements[id] = sample.measurements
            if !sample.route.isEmpty { result.routes[id] = sample.route }
        }
        return result
    }

    private enum Template: CaseIterable {
        case outdoorRide, indoorRide, run, strength

        struct Output {
            var summary: WorkoutSummary
            var measurements: [MeasurementSeries]
            var route: [RoutePoint]
        }

        func make(id: UUID, start: Date, duration: TimeInterval, interval: TimeInterval, rng: inout SplitMix64) -> Output {
            let end = start.addingTimeInterval(duration)
            let times = stride(from: 0, to: duration, by: interval).map { start.addingTimeInterval($0) }
            let heartRate = series(.heartRate, times, base: 135, swing: 20, rng: &rng)

            switch self {
            case .outdoorRide, .indoorRide:
                let indoor = self == .indoorRide
                let power = series(.power, times, base: 210, swing: 60, rng: &rng)
                let cadence = series(.cadence, times, base: 88, swing: 8, rng: &rng)
                let speed = series(.speed, times, base: 8.5, swing: 2, rng: &rng)
                let distance = speed.samples.reduce(0) { $0 + $1.value * interval }
                let route = indoor ? [] : loop(times, radiusMeters: distance / (2 * .pi), rng: &rng)
                let altitude = indoor ? nil : MeasurementSeries(
                    kind: .altitude,
                    samples: route.compactMap { point in point.altitudeMeters.map { MeasurementSample(date: point.date, value: $0) } }
                )
                let summary = WorkoutSummary(
                    id: id, kind: .cycling, typeName: indoor ? "Indoor Cycling" : "Cycling",
                    start: start, end: end, isIndoor: indoor,
                    source: indoor ? SampleWorkouts.zwift : SampleWorkouts.garminConnect,
                    distanceMeters: distance, activeEnergyKilocalories: (power.average ?? 0) * duration / 1_000,
                    averageHeartRate: heartRate.average, maximumHeartRate: heartRate.maximum,
                    averagePowerWatts: power.average, maximumPowerWatts: power.maximum,
                    averageCadence: cadence.average
                )
                return Output(summary: summary, measurements: [heartRate, power, cadence, speed] + [altitude].compactMap { $0 }, route: route)

            case .run:
                let speed = series(.speed, times, base: 3.2, swing: 0.4, rng: &rng)
                let distance = speed.samples.reduce(0) { $0 + $1.value * interval }
                let route = loop(times, radiusMeters: distance / (2 * .pi), rng: &rng)
                let summary = WorkoutSummary(
                    id: id, kind: .running, typeName: "Running", start: start, end: end,
                    source: SampleWorkouts.appleWatch, distanceMeters: distance,
                    activeEnergyKilocalories: duration / 60 * 11,
                    averageHeartRate: heartRate.average, maximumHeartRate: heartRate.maximum
                )
                return Output(summary: summary, measurements: [heartRate, speed], route: route)

            case .strength:
                let summary = WorkoutSummary(
                    id: id, kind: .strength, typeName: "Traditional Strength Training", start: start, end: end,
                    isIndoor: true, source: SampleWorkouts.appleWatch,
                    activeEnergyKilocalories: duration / 60 * 6,
                    averageHeartRate: heartRate.average, maximumHeartRate: heartRate.maximum
                )
                return Output(summary: summary, measurements: [heartRate], route: [])
            }
        }

        /// A smooth wave plus noise, so charts look plausible.
        private func series(_ kind: MeasurementKind, _ times: [Date], base: Double, swing: Double, rng: inout SplitMix64) -> MeasurementSeries {
            let phase = rng.nextUnit() * 2 * .pi
            let samples = times.enumerated().map { index, date in
                let wave = sin(Double(index) / 40 + phase) * swing
                let noise = (rng.nextUnit() - 0.5) * swing * 0.3
                return MeasurementSample(date: date, value: max(0, base + wave + noise))
            }
            return MeasurementSeries(kind: kind, samples: samples)
        }

        /// A circular route around a fixed, made-up point.
        private func loop(_ times: [Date], radiusMeters: Double, rng: inout SplitMix64) -> [RoutePoint] {
            let center = (latitude: 47.0 + rng.nextUnit() * 0.1, longitude: 8.0 + rng.nextUnit() * 0.1)
            let metersPerDegree = 111_000.0
            return times.enumerated().map { index, date in
                let angle = Double(index) / Double(max(times.count - 1, 1)) * 2 * .pi
                return RoutePoint(
                    date: date,
                    latitude: center.latitude + sin(angle) * radiusMeters / metersPerDegree,
                    longitude: center.longitude + cos(angle) * radiusMeters / (metersPerDegree * cos(center.latitude * .pi / 180)),
                    altitudeMeters: 400 + sin(angle * 3) * 60
                )
            }
        }
    }
}

/// Small deterministic random number generator so sample data is identical on every run.
struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func next(in range: ClosedRange<UInt64>) -> UInt64 {
        range.lowerBound + next() % (range.upperBound - range.lowerBound + 1)
    }

    /// A value in 0..<1.
    mutating func nextUnit() -> Double {
        Double(next() >> 11) / Double(1 << 53)
    }
}

extension UUID {
    init(seed rng: inout SplitMix64) {
        let a = rng.next(), b = rng.next()
        let bytes = withUnsafeBytes(of: (a, b)) { Array($0) }
        self = UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }
}
