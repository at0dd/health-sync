import Core
import Foundation

/// What the app needs from Strava: its Activities, and uploads to it. `StravaClient` is the live one;
/// sample data mode supplies generated activities instead.
public protocol StravaActivityService: Sendable {
    /// Activities that started between `after` and `before`, `perPage` at a time.
    func activities(after: Date, before: Date, page: Int, perPage: Int) async throws -> [StravaActivity]
    /// The Activity's per-second data, rebuilt into Measurements and a route, plus its energy, which
    /// only Strava's single-activity request includes. Strava's API doesn't return original files.
    func recording(of activity: StravaActivity) async throws -> StravaRecording
    /// Sends a FIT file to become a new Strava Activity.
    func upload(_ upload: StravaUpload) async throws -> StravaUploadStatus
    /// Where an upload stands.
    func uploadStatus(id: Int64) async throws -> StravaUploadStatus
}

/// A Strava Activity's Measurements and route, from its streams, and its energy.
public struct StravaRecording: Codable, Sendable, Hashable {
    public var measurements: [MeasurementSeries]
    public var route: [RoutePoint]
    public var activeEnergyKilocalories: Double?
    /// `nil` in recordings staged before laps were read.
    public var laps: [DateInterval]?

    public init(measurements: [MeasurementSeries], route: [RoutePoint], activeEnergyKilocalories: Double? = nil,
                laps: [DateInterval]? = nil) {
        self.measurements = measurements
        self.route = route
        self.activeEnergyKilocalories = activeEnergyKilocalories
        self.laps = laps
    }
}

extension StravaActivityService {
    /// Every Activity that started on the local calendar days `from` through `to` (inclusive), page after page.
    public func allActivities(from: Date, to: Date, calendar: Calendar = .current, perPage: Int = 200) async throws -> [StravaActivity] {
        let lower = calendar.startOfDay(for: from)
        let upper = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: to))!
        var all: [StravaActivity] = []
        var page = 1
        while true {
            // Strava's `after` and `before` are exclusive, so widen by a second and filter exactly.
            let batch = try await activities(after: lower.addingTimeInterval(-1), before: upper, page: page, perPage: perPage)
            all += batch.filter { $0.start >= lower && $0.start < upper }
            if batch.count < perPage { return all }
            page += 1
        }
    }
}

extension StravaClient: StravaActivityService {
    static let activitiesPath = "/api/v3/athlete/activities"
    static func activityPath(_ id: Int64) -> String { "/api/v3/activities/\(id)" }
    static func streamsPath(_ id: Int64) -> String { "/api/v3/activities/\(id)/streams" }
    static let streamKeys = "time,latlng,altitude,heartrate,watts,cadence,velocity_smooth"

    public func activities(after: Date, before: Date, page: Int, perPage: Int) async throws -> [StravaActivity] {
        let data = try await get(Self.activitiesPath, query: [
            URLQueryItem(name: "after", value: String(Int(after.timeIntervalSince1970))),
            URLQueryItem(name: "before", value: String(Int(before.timeIntervalSince1970))),
            URLQueryItem(name: "page", value: String(page)),
            URLQueryItem(name: "per_page", value: String(perPage)),
        ])
        return try Self.decodeActivities(data)
    }

    public func recording(of activity: StravaActivity) async throws -> StravaRecording {
        let data = try await get(Self.streamsPath(activity.id), query: [
            URLQueryItem(name: "keys", value: Self.streamKeys),
            URLQueryItem(name: "key_by_type", value: "true"),
        ])
        var recording = try Self.decodeRecording(data, start: activity.start, kind: activity.kind)
        // The list leaves energy and laps out; the Activity's own details have them.
        let details = try JSONDecoder().decode(ActivityDetails.self, from: try await get(Self.activityPath(activity.id)))
        recording.activeEnergyKilocalories = details.energy
        recording.laps = details.lapTimes
        return recording
    }

    static func decodeActivities(_ data: Data) throws -> [StravaActivity] {
        try JSONDecoder().decode([ListedActivity].self, from: data).compactMap(\.activity)
    }

    static func decodeRecording(_ data: Data, start: Date, kind: ActivityKind) throws -> StravaRecording {
        try JSONDecoder().decode(Streams.self, from: data).recording(start: start, kind: kind)
    }
}

/// One entry of Strava's activity list. Only the fields HealthSync uses are decoded;
/// the map and location fields are deliberately left out.
private struct ListedActivity: Decodable {
    var id: Int64
    var name: String?
    var sport_type: String?
    var type: String?
    var start_date: String?
    var elapsed_time: Double?
    var moving_time: Double?
    var total_elevation_gain: Double?
    var trainer: Bool?
    var distance: Double?
    var average_heartrate: Double?
    var max_heartrate: Double?
    var average_watts: Double?
    var max_watts: Double?
    /// False when Strava estimated the power rather than a power meter recording it.
    var device_watts: Bool?
    var average_cadence: Double?

    var activity: StravaActivity? {
        guard let start = start_date.flatMap({ try? Date($0, strategy: .iso8601) }) else { return nil }
        let measuredPower = device_watts == true
        let sportType = sport_type ?? type ?? "Workout"
        let countsSteps = ActivityKind(stravaSportType: sportType).countsSteps
        return StravaActivity(
            id: id,
            name: name ?? "",
            sportType: sportType,
            start: start,
            duration: elapsed_time ?? 0,
            isTrainer: trainer ?? false,
            distanceMeters: distance.flatMap { $0 > 0 ? $0 : nil },
            averageHeartRate: average_heartrate,
            maximumHeartRate: max_heartrate,
            averagePowerWatts: measuredPower ? average_watts : nil,
            maximumPowerWatts: measuredPower ? max_watts : nil,
            averageCadence: average_cadence.map { countsSteps ? $0 * 2 : $0 },
            pausedDuration: elapsed_time.flatMap { elapsed in moving_time.map { max(elapsed - $0, 0) } },
            elevationGainMeters: total_elevation_gain.flatMap { $0 > 0 ? $0 : nil }
        )
    }
}

/// What HealthSync reads from an Activity's own details.
private struct ActivityDetails: Decodable {
    struct Lap: Decodable {
        var start_date: String?
        var elapsed_time: Double?
    }

    var calories: Double?
    var laps: [Lap]?

    var lapTimes: [DateInterval] {
        (laps ?? []).compactMap { lap in
            guard let start = lap.start_date.flatMap({ try? Date($0, strategy: .iso8601) }),
                  let duration = lap.elapsed_time, duration > 0 else { return nil }
            return DateInterval(start: start, duration: duration)
        }
    }

    /// Strava reports 0 when it has no figure.
    var energy: Double? { calories.flatMap { $0 > 0 ? $0 : nil } }
}

/// Strava's streams, keyed by type. Each holds one value per `time` entry (seconds from the start);
/// values can be missing where the device recorded nothing.
private struct Streams: Decodable {
    struct Stream<Value: Decodable>: Decodable { var data: [Value?] }

    var time: Stream<Double>?
    var latlng: Stream<[Double]>?
    var altitude: Stream<Double>?
    var heartrate: Stream<Double>?
    var watts: Stream<Double>?
    var cadence: Stream<Double>?
    var velocity_smooth: Stream<Double>?

    func recording(start: Date, kind activityKind: ActivityKind) -> StravaRecording {
        let offsets = time?.data ?? []
        func date(_ index: Int) -> Date? { offsets.indices.contains(index) ? offsets[index].map { start.addingTimeInterval($0) } : nil }
        func series(_ kind: MeasurementKind, _ stream: Stream<Double>?) -> MeasurementSeries? {
            let samples = (stream?.data ?? []).enumerated().compactMap { index, value in
                value.flatMap { value in date(index).map { MeasurementSample(date: $0, value: value) } }
            }
            // Strava counts one foot's steps.
            .map { kind == .cadence && activityKind.countsSteps ? MeasurementSample(date: $0.date, value: $0.value * 2) : $0 }
            // Strava sends speed as zeros throughout for an activity without GPS: that's no Measurement.
            guard samples.contains(where: { $0.value != 0 }) else { return nil }
            return MeasurementSeries(kind: kind, samples: samples)
        }
        let measurements = [
            series(.heartRate, heartrate), series(.power, watts), series(.cadence, cadence),
            series(.speed, velocity_smooth), series(.altitude, altitude),
        ].compactMap { $0 }
        let altitudes = altitude?.data ?? []
        let route = (latlng?.data ?? []).enumerated().compactMap { index, point -> RoutePoint? in
            guard let point, point.count == 2, let date = date(index) else { return nil }
            return RoutePoint(date: date, latitude: point[0], longitude: point[1],
                              altitudeMeters: altitudes.indices.contains(index) ? altitudes[index] : nil)
        }
        return StravaRecording(measurements: measurements, route: route)
    }
}
