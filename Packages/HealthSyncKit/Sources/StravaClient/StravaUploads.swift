import Core
import Foundation

/// A FIT file to upload to Strava (docs/design.md › Strava › Uploads).
public struct StravaUpload: Sendable, Hashable {
    public var fitData: Data
    /// The Activity's name on Strava; Strava names it from the time and place when `nil`.
    public var name: String?
    /// Tells Strava where the file came from, e.g. "healthsync-garmin-123.fit". Strava shows it on the upload.
    public var externalID: String
    /// Ridden on a trainer, so Strava doesn't expect a route.
    public var isTrainer: Bool

    public init(fitData: Data, name: String?, externalID: String, isTrainer: Bool) {
        self.fitData = fitData
        self.name = name
        self.externalID = externalID
        self.isTrainer = isTrainer
    }
}

/// Where an upload stands. Strava processes a file after accepting it, usually within a few seconds.
public struct StravaUploadStatus: Sendable, Hashable {
    public enum State: Sendable, Hashable {
        case processing
        /// The new Strava Activity.
        case ready(activityID: Int64)
        /// Strava already has this Activity, so it made no new one.
        case duplicate(activityID: Int64?)
        /// Strava couldn't use the file, with its reason.
        case failed(String)
    }

    public var id: Int64
    public var state: State

    public init(id: Int64, state: State) {
        self.id = id
        self.state = state
    }
}

extension StravaClient {
    static let uploadsPath = "/api/v3/uploads"

    /// Sends a FIT file. The answer is usually still processing: ask `uploadStatus(id:)` until it isn't.
    public func upload(_ upload: StravaUpload) async throws -> StravaUploadStatus {
        guard savedToken()?.scopes.contains("activity:write") != false else { throw StravaError.uploadNotAllowed }
        let boundary = "HealthSync-\(UUID().uuidString)"
        var request = URLRequest(url: Self.baseURL.appending(path: Self.uploadsPath))
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.multipartBody(upload, boundary: boundary)
        do {
            // Strava answers 400 with the upload's error, such as a duplicate.
            return try Self.decodeUpload(try await send(request, isRead: false, accepting: [400]).data)
        } catch StravaError.http(let status) where status == 403 {
            throw StravaError.uploadNotAllowed
        }
    }

    /// Where an upload stands now. Strava asks for no more than one check a second.
    public func uploadStatus(id: Int64) async throws -> StravaUploadStatus {
        try Self.decodeUpload(try await get("\(Self.uploadsPath)/\(id)"))
    }

    static func multipartBody(_ upload: StravaUpload, boundary: String) -> Data {
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        field("data_type", "fit")
        field("external_id", upload.externalID)
        if let name = upload.name, !name.isEmpty { field("name", name) }
        field("trainer", upload.isTrainer ? "1" : "0")
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(upload.externalID)\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8))
        body.append(upload.fitData)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return body
    }

    static func decodeUpload(_ data: Data) throws -> StravaUploadStatus {
        guard let upload = try? JSONDecoder().decode(UploadResponse.self, from: data) else { throw StravaError.invalidResponse }
        return upload.uploadStatus
    }
}

/// Strava's Upload object.
private struct UploadResponse: Decodable {
    var id: Int64
    var error: String?
    var status: String?
    var activity_id: Int64?

    var uploadStatus: StravaUploadStatus {
        let message = status ?? ""
        let state: StravaUploadStatus.State =
            if let error, !error.isEmpty {
                Self.duplicateID(in: error).map { .duplicate(activityID: $0) }
                    ?? (error.localizedCaseInsensitiveContains("duplicate") ? .duplicate(activityID: nil) : .failed(Self.plain(error)))
            }
            else if let activity_id { .ready(activityID: activity_id) }
            else if message.localizedCaseInsensitiveContains("deleted") { .failed("Strava deleted the new activity.") }
            else if message.localizedCaseInsensitiveContains("error") { .failed(message) }
            else { .processing }
        return StravaUploadStatus(id: id, state: state)
    }

    /// The existing activity in "ride.fit duplicate of activity 21234316".
    static func duplicateID(in error: String) -> Int64? {
        guard let match = error.firstMatch(of: /duplicate of (?:<a [^>]*>)?activity (\d+)/) else { return nil }
        return Int64(match.1)
    }

    /// Strava's errors can hold escaped HTML.
    static func plain(_ text: String) -> String {
        text.replacing(/<[^>]+>/, with: "")
            .replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
