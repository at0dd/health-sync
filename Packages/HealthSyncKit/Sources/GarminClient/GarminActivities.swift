import Core
import Foundation

/// What the app needs from Garmin to show Garmin Activities. `GarminClient` is the live one;
/// sample data mode supplies generated activities instead.
public protocol GarminActivityService: Sendable {
    /// Activities that started on the local calendar days `from` through `to` (inclusive),
    /// newest first, `limit` at a time from offset `start`.
    func activities(from: Date, to: Date, start: Int, limit: Int) async throws -> [GarminActivity]
    /// The activity's original FIT file.
    func downloadFIT(activityID: Int64) async throws -> Data
}

extension GarminActivityService {
    /// Every Activity on the days `from` through `to`, fetching page after page.
    public func allActivities(from: Date, to: Date, pageSize: Int = 100) async throws -> [GarminActivity] {
        var all: [GarminActivity] = []
        while true {
            let page = try await activities(from: from, to: to, start: all.count, limit: pageSize)
            all += page
            if page.count < pageSize { return all }
        }
    }
}

extension GarminClient: GarminActivityService {
    static let activitiesPath = "/activitylist-service/activities/search/activities"
    static func downloadPath(_ id: Int64) -> String { "/download-service/files/activity/\(id)" }
    /// Garmin answers 406 unless the Accept header allows the type it sends (`application/x-zip-compressed`).
    /// The download is checked as a ZIP afterwards, so anything is accepted.
    static let downloadAccept = "application/zip, application/x-zip-compressed, application/octet-stream, */*"

    public func activities(from: Date, to: Date, start: Int, limit: Int) async throws -> [GarminActivity] {
        let day = Date.ISO8601FormatStyle(timeZone: .current).year().month().day()
        let data = try await get(Self.activitiesPath, query: [
            URLQueryItem(name: "start", value: String(start)),
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "startDate", value: from.formatted(day)),
            URLQueryItem(name: "endDate", value: to.formatted(day)),
        ])
        return try Self.decodeActivities(data)
    }

    /// Garmin sends the original upload as a ZIP holding one FIT file.
    public func downloadFIT(activityID: Int64) async throws -> Data {
        let zip = try await get(Self.downloadPath(activityID), accept: Self.downloadAccept)
        guard let fit = try ZipArchive.entries(in: zip).first(where: { $0.name.lowercased().hasSuffix(".fit") }) else {
            throw GarminError.noFITFile
        }
        return fit.data
    }

    static func decodeActivities(_ data: Data) throws -> [GarminActivity] {
        try JSONDecoder().decode([ListedActivity].self, from: data).compactMap(\.activity)
    }
}

/// One entry of Garmin's activity list. Only the fields HealthSync uses are decoded;
/// location fields are deliberately left out.
private struct ListedActivity: Decodable {
    struct ActivityType: Decodable { var typeKey: String? }

    var activityId: Int64
    var activityName: String?
    var activityType: ActivityType?
    /// Start time in milliseconds since 1970.
    var beginTimestamp: Double?
    var startTimeGMT: String?
    var elapsedDuration: Double?
    var duration: Double?
    var distance: Double?
    var calories: Double?
    var averageHR: Double?
    var maxHR: Double?
    var avgPower: Double?
    var maxPower: Double?
    var averageBikingCadenceInRevPerMinute: Double?
    /// Both feet, unlike the files.
    var averageRunningCadenceInStepsPerMinute: Double?
    var elevationGain: Double?

    var activity: GarminActivity? {
        guard let start = beginTimestamp.map({ Date(timeIntervalSince1970: $0 / 1_000) }) ?? startTimeGMT.flatMap(Self.parseGMT)
        else { return nil }
        return GarminActivity(
            id: activityId,
            name: activityName ?? "",
            typeKey: activityType?.typeKey ?? "other",
            start: start,
            duration: elapsedDuration ?? duration ?? 0,
            distanceMeters: distance.flatMap { $0 > 0 ? $0 : nil },
            activeEnergyKilocalories: calories,
            averageHeartRate: averageHR,
            maximumHeartRate: maxHR,
            averagePowerWatts: avgPower,
            maximumPowerWatts: maxPower,
            averageCadence: averageBikingCadenceInRevPerMinute ?? averageRunningCadenceInStepsPerMinute,
            // `duration` is the timer's, so it stops during pauses.
            pausedDuration: elapsedDuration.flatMap { elapsed in duration.map { max(elapsed - $0, 0) } },
            elevationGainMeters: elevationGain.flatMap { $0 > 0 ? $0 : nil }
        )
    }

    /// "2026-12-18 22:34:20", in UTC.
    static func parseGMT(_ text: String) -> Date? {
        try? Date("\(text.replacingOccurrences(of: " ", with: "T"))Z", strategy: .iso8601)
    }
}
