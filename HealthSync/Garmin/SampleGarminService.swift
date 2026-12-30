import Core
import FITCodec
import Foundation
import GarminClient
import HealthStore

/// Generated Garmin Activities for sample data mode (`-SampleData YES`), built from the sample Workouts
/// so the list shows every case: Activities in both Services, Garmin-only ones, a duplicate Workout,
/// and a type that can't be imported. Downloads return generated FIT files. No real data is involved.
struct SampleGarminService: GarminActivityService {
    let activities: [GarminActivity]
    let recordings: [Int64: (FITActivity, isIndoor: Bool, kind: ActivityKind)]

    private static let names = ["Morning Ride", "Lunch Ride", "Gravel Loop", "Hill Repeats", "Coffee Ride", "Evening Ride", "Lake Loop"]

    /// Derives Garmin Activities from `sample`'s Garmin Connect rides, then edits `sample` so that:
    /// the newest two rides are only on Garmin (as if Garmin Connect's Apple Health sync were off),
    /// the third has a second, overlapping Workout from Apple Watch, and there are other sports only on Garmin.
    static func make(from sample: inout SampleWorkouts) -> SampleGarminService {
        var activities: [GarminActivity] = []
        var recordings: [Int64: (FITActivity, isIndoor: Bool, kind: ActivityKind)] = [:]
        let rides = sample.workouts.filter { $0.source == SampleWorkouts.garminConnect }

        for (index, ride) in rides.enumerated() {
            let id = Int64(20_000_000_000 + index)
            activities.append(GarminActivity(
                id: id, name: names[index % names.count], typeKey: "road_biking",
                start: ride.start, duration: ride.duration,
                distanceMeters: ride.distanceMeters, activeEnergyKilocalories: ride.activeEnergyKilocalories,
                averageHeartRate: ride.averageHeartRate, maximumHeartRate: ride.maximumHeartRate,
                averagePowerWatts: ride.averagePowerWatts, maximumPowerWatts: ride.maximumPowerWatts,
                averageCadence: ride.averageCadence
            ))
            recordings[id] = (
                FITActivity(measurements: sample.measurements[ride.id] ?? [], route: sample.routes[ride.id] ?? []),
                false, .cycling
            )
        }

        // Garmin-only: remove the newest two rides from Apple Health.
        for ride in rides.prefix(2) {
            sample.workouts.removeAll { $0.id == ride.id }
            sample.measurements[ride.id] = nil
            sample.routes[ride.id] = nil
        }
        // A duplicate: Apple Watch recorded the third ride too, starting a minute later.
        if rides.count > 2 {
            let ride = rides[2]
            let copyID = UUID(uuidString: "00000000-0000-4000-8000-0000000000D1")!
            sample.workouts.append(WorkoutSummary(
                id: copyID, kind: .cycling, typeName: "Cycling",
                start: ride.start.addingTimeInterval(60), end: ride.end.addingTimeInterval(-120),
                source: SampleWorkouts.appleWatch, distanceMeters: (ride.distanceMeters ?? 0) * 0.97,
                activeEnergyKilocalories: ride.activeEnergyKilocalories,
                averageHeartRate: ride.averageHeartRate, maximumHeartRate: ride.maximumHeartRate
            ))
            sample.measurements[copyID] = sample.measurements[ride.id]?.filter { $0.kind == .heartRate }
            sample.workouts.sort { $0.start > $1.start }
        }
        // Other sports that are only on Garmin.
        if let newest = sample.workouts.first {
            let start = newest.start.addingTimeInterval(-86_400 * 2 - 7_200)
            let id = Int64(20_100_000_000)
            activities.append(GarminActivity(
                id: id, name: "Ridge Hike", typeKey: "hiking", start: start, duration: 3 * 3_600,
                distanceMeters: 11_400, activeEnergyKilocalories: 900, averageHeartRate: 118, maximumHeartRate: 151,
                averageCadence: 104, pausedDuration: 900, elevationGainMeters: 640
            ))
            let times = stride(from: 0.0, to: 3 * 3_600, by: 10).map { start.addingTimeInterval($0) }
            let heartRate = MeasurementSeries(kind: .heartRate, samples: times.enumerated().map {
                MeasurementSample(date: $1, value: 118 + sin(Double($0) / 30) * 20)
            })
            recordings[id] = (FITActivity(
                measurements: [heartRate, MeasurementSeries(kind: .speed, samples: times.enumerated().map {
                    MeasurementSample(date: $1, value: 1.15 + sin(Double($0) / 25) * 0.3)
                })],
                route: [], pauses: [DateInterval(start: start.addingTimeInterval(5_400), duration: 900)],
                laps: (0..<3).map { DateInterval(start: start.addingTimeInterval(Double($0) * 3_600), duration: 3_600) }
            ), false, .hiking)

            for (offset, (name, typeKey, kind)) in [("Morning Yoga", "yoga", ActivityKind.yoga), ("Intervals", "hiit", .hiit)].enumerated() {
                let id = id + Int64(offset) + 1
                let start = newest.start.addingTimeInterval(-86_400 * Double(offset + 1) - 10_800)
                activities.append(GarminActivity(
                    id: id, name: name, typeKey: typeKey, start: start, duration: 1_800,
                    activeEnergyKilocalories: 180, averageHeartRate: 118, maximumHeartRate: 138
                ))
                let samples = heartRate.samples.prefix(180).enumerated().map {
                    MeasurementSample(date: start.addingTimeInterval(Double($0) * 10), value: $1.value)
                }
                recordings[id] = (FITActivity(measurements: [MeasurementSeries(kind: .heartRate, samples: samples)], route: []), true, kind)
            }

            // Lengths of a 25 m pool, with a rest after every tenth.
            let swimID = id + 10
            let swimStart = newest.start.addingTimeInterval(-86_400 * 3 - 18_000)
            var lengths: [SwimDetails.Length] = [], sets: [DateInterval] = []
            var clock = swimStart
            for index in 0..<40 {
                let seconds = 31.0 + Double(index % 5)
                lengths.append(.init(times: DateInterval(start: clock, duration: seconds), strokes: 17 + index % 4,
                                     stroke: index < 30 ? .freestyle : .breaststroke))
                clock.addTimeInterval(seconds)
                guard index % 10 == 9 else { continue }
                let setStart = sets.last?.end ?? swimStart
                if index < 39 { clock.addTimeInterval(20) }
                sets.append(DateInterval(start: setStart, end: clock))
            }
            let swimDuration = clock.timeIntervalSince(swimStart)
            activities.append(GarminActivity(
                id: swimID, name: "Pool Swim", typeKey: "lap_swimming", start: swimStart, duration: swimDuration,
                distanceMeters: 1_000, activeEnergyKilocalories: 260, averageHeartRate: 128, maximumHeartRate: 149
            ))
            // Speed is zero while resting.
            let seconds = stride(from: 0.0, through: swimDuration, by: 5).map { swimStart.addingTimeInterval($0) }
            recordings[swimID] = (FITActivity(
                measurements: [
                    MeasurementSeries(kind: .heartRate, samples: seconds.enumerated().map {
                        MeasurementSample(date: $1, value: 128 + sin(Double($0) / 12) * 15)
                    }),
                    MeasurementSeries(kind: .speed, samples: seconds.map { date in
                        let length = lengths.first { $0.times.start <= date && date < $0.times.end }
                        return MeasurementSample(date: date, value: length.map { 25 / $0.times.duration } ?? 0)
                    }),
                ],
                route: [], laps: sets, swim: SwimDetails(poolLengthMeters: 25, lengths: lengths)
            ), true, .swimming)
        }
        return SampleGarminService(activities: activities.sorted { $0.start > $1.start }, recordings: recordings)
    }

    func activities(from: Date, to: Date, start: Int, limit: Int) async throws -> [GarminActivity] {
        let calendar = Calendar.current
        let lower = calendar.startOfDay(for: from)
        let upper = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: to))!
        try await Task.sleep(for: .milliseconds(300))
        return Array(activities.filter { $0.start >= lower && $0.start < upper }.dropFirst(start).prefix(limit))
    }

    func downloadFIT(activityID: Int64) async throws -> Data {
        guard let (recording, isIndoor, kind) = recordings[activityID] else { throw GarminError.http(status: 404) }
        // Long enough to see the loading state, short enough not to annoy.
        try await Task.sleep(for: .milliseconds(600))
        #if DEBUG
        // Shows a failed ride in the Transfers history.
        if UserDefaults.standard.bool(forKey: "SampleFailImport"), activityID == activities.first(where: \.isImportable)?.id {
            return Data("not a FIT file".utf8)
        }
        #endif
        return try recording.fitData(sport: kind, isIndoor: isIndoor)
    }
}
