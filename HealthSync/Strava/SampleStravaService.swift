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
    let sampleActivities: [StravaActivity]
    let recordings: [Int64: StravaRecording]
    /// Rides "uploaded" this session, so they show as on Strava afterwards.
    private let uploads = Uploads()

    init(activities: [StravaActivity], recordings: [Int64: StravaRecording]) {
        sampleActivities = activities
        self.recordings = recordings
    }

    var activities: [StravaActivity] { (sampleActivities + uploads.activities).sorted { $0.start > $1.start } }

    private final class Uploads: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [StravaActivity] = []
        private var recordings: [Int64: StravaRecording] = [:]
        var activities: [StravaActivity] { lock.withLock { list } }
        func add(_ activity: StravaActivity, recording: StravaRecording) {
            lock.withLock {
                list.append(activity)
                recordings[activity.id] = recording
            }
        }
        func recording(_ id: Int64) -> StravaRecording? { lock.withLock { recordings[id] } }
    }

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

    /// Pretends Strava took the file; it's "processed" on the first check.
    func upload(_ upload: StravaUpload) async throws -> StravaUploadStatus {
        try await Task.sleep(for: .milliseconds(600))
        let id = Int64.random(in: 1...1_000_000)
        let fit = try? FITActivity(fitData: upload.fitData)
        let dates = fit?.measurements.flatMap { $0.samples.map(\.date) } ?? []
        if let fit, let start = dates.min(), let end = dates.max() {
            // Streams from the uploaded file, so the detail screen can show Strava's copy.
            uploads.add(StravaActivity(id: 31_000_000_000 + id, name: upload.name ?? "Afternoon Ride", sportType: upload.isTrainer ? "VirtualRide" : "Ride",
                                       start: start, duration: end.timeIntervalSince(start)),
                        recording: StravaRecording(measurements: fit.measurements, route: fit.route))
        }
        return StravaUploadStatus(id: id, state: .processing)
    }

    func uploadStatus(id: Int64) async throws -> StravaUploadStatus {
        StravaUploadStatus(id: id, state: .ready(activityID: 31_000_000_000 + id))
    }

    func recording(of activity: StravaActivity) async throws -> StravaRecording {
        // Long enough to see the loading state, short enough not to annoy.
        try await Task.sleep(for: .milliseconds(500))
        guard let recording = recordings[activity.id] ?? uploads.recording(activity.id) else { throw StravaError.http(status: 404) }
        return recording
    }
}
