import Core
import FITCodec
import Foundation
import GarminClient
import HealthStore
import StravaClient

/// Generated Strava Activities for sample data mode (`-SampleData YES -SampleStrava connected`):
/// copies of most sample rides, as if Garmin Connect uploaded them to Strava, plus a Strava-only
/// virtual ride. Streams come from the same generated Measurements. No real data is involved.
struct SampleStravaService: StravaActivityService {
    let activities: [StravaActivity]
    let recordings: [Int64: StravaRecording]

    /// Copies every sample ride except the second newest (so one ride shows without Strava),
    /// and adds a Strava-only virtual ride the day before the newest workout.
    static func make(from sample: SampleWorkouts, garmin: SampleGarminService) -> SampleStravaService {
        var activities: [StravaActivity] = []
        var recordings: [Int64: StravaRecording] = [:]
        let garminRides = garmin.activities.filter { $0.kind == .cycling }
        for (index, ride) in garminRides.enumerated() where index != 1 {
            let id = Int64(30_000_000_000 + index)
            activities.append(StravaActivity(
                id: id, name: ride.name, sportType: "Ride", start: ride.start, duration: ride.duration,
                distanceMeters: ride.distanceMeters, averageHeartRate: ride.averageHeartRate,
                maximumHeartRate: ride.maximumHeartRate, averagePowerWatts: ride.averagePowerWatts,
                maximumPowerWatts: ride.maximumPowerWatts, averageCadence: ride.averageCadence
            ))
            if let (fit, _, _) = garmin.recordings[ride.id] {
                recordings[id] = StravaRecording(measurements: fit.measurements, route: fit.route,
                                                 activeEnergyKilocalories: ride.activeEnergyKilocalories)
            }
        }
        if let newest = sample.workouts.first {
            let start = Calendar.current.startOfDay(for: newest.start).addingTimeInterval(-86_400 + 18.5 * 3_600)
            let id = Int64(30_100_000_000)
            let duration: TimeInterval = 45 * 60
            activities.append(StravaActivity(
                id: id, name: "Zwift Race", sportType: "VirtualRide", start: start, duration: duration,
                distanceMeters: 27_300, averageHeartRate: 158, maximumHeartRate: 181,
                averagePowerWatts: 236, maximumPowerWatts: 702, averageCadence: 91
            ))
            let times = stride(from: 0.0, to: duration, by: 5).map { start.addingTimeInterval($0) }
            func series(_ kind: MeasurementKind, _ value: (Int) -> Double) -> MeasurementSeries {
                MeasurementSeries(kind: kind, samples: times.enumerated().map { MeasurementSample(date: $1, value: value($0)) })
            }
            recordings[id] = StravaRecording(measurements: [
                series(.heartRate) { 158 + sin(Double($0) / 40) * 14 },
                series(.power) { 236 + sin(Double($0) / 9) * 60 },
                series(.cadence) { 91 + sin(Double($0) / 15) * 5 },
                series(.speed) { 10.1 + sin(Double($0) / 25) * 1.5 },
            ], route: [], activeEnergyKilocalories: 612)
        }
        return SampleStravaService(activities: activities.sorted { $0.start > $1.start }, recordings: recordings)
    }

    func activities(after: Date, before: Date, page: Int, perPage: Int) async throws -> [StravaActivity] {
        try await Task.sleep(for: .milliseconds(300))
        return Array(activities.filter { $0.start > after && $0.start < before }.dropFirst((page - 1) * perPage).prefix(perPage))
    }

    func recording(of activity: StravaActivity) async throws -> StravaRecording {
        // Long enough to see the loading state, short enough not to annoy.
        try await Task.sleep(for: .milliseconds(500))
        guard let recording = recordings[activity.id] else { throw StravaError.http(status: 404) }
        return recording
    }
}
