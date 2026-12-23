import APISupport
import Core
import Foundation
@testable import StravaClient
import Testing

/// Generated files and responses only.
@Suite struct StravaUploadsTests {
    let credentials = StravaCredentials(clientID: "12345", clientSecret: String(repeating: "a1", count: 20))
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let upload = StravaUpload(fitData: Data([0x0E, 0x10, 0xFF]), name: "Morning Ride", externalID: "healthsync-garmin-7.fit", isTrainer: true)

    func connectedClient(scope: String = "read,activity:read_all,activity:write",
                         _ responses: [(Int, String, [String: String])]) async throws -> (StravaClient, FakeTransport) {
        let token = #"{"access_token":"A1","refresh_token":"R1","expires_at":\#(Int(now.timeIntervalSince1970) + 21_600),"scope":"\#(scope)"}"#
        let transport = FakeTransport([(200, token, [:])] + responses)
        let client = StravaClient(credentials: credentials, tokenStore: InMemorySecretStore(), transport: transport, now: { now })
        try await client.exchange(code: "xyz", grantedScopes: [])
        return (client, transport)
    }

    @Test func sendsTheFileAsMultipartAndChecksOnIt() async throws {
        let (client, transport) = try await connectedClient([
            (201, #"{"id":555,"id_str":"555","external_id":"healthsync-garmin-7.fit","error":null,"status":"Your activity is still being processed.","activity_id":null}"#, [:]),
            (200, #"{"id":555,"error":null,"status":"Your activity is ready.","activity_id":9876543210}"#, [:]),
        ])
        let sent = try await client.upload(upload)
        #expect(sent == StravaUploadStatus(id: 555, state: .processing))
        let ready = try await client.uploadStatus(id: 555)
        #expect(ready.state == .ready(activityID: 9_876_543_210))

        let post = transport.sent[1]
        #expect(post.httpMethod == "POST" && post.url?.path == "/api/v3/uploads")
        #expect(post.value(forHTTPHeaderField: "Authorization") == "Bearer A1")
        let contentType = try #require(post.value(forHTTPHeaderField: "Content-Type"))
        #expect(contentType.hasPrefix("multipart/form-data; boundary="))
        let body = String(decoding: post.httpBody ?? Data(), as: UTF8.self)
        for (name, value) in [("data_type", "fit"), ("external_id", "healthsync-garmin-7.fit"), ("name", "Morning Ride"), ("trainer", "1")] {
            #expect(body.contains("name=\"\(name)\"\r\n\r\n\(value)\r\n"), "\(name)")
        }
        #expect(body.contains("name=\"file\"; filename=\"healthsync-garmin-7.fit\""))
        #expect(post.httpBody.map { $0.range(of: upload.fitData) != nil } == true)
        #expect(transport.sent[2].url?.path == "/api/v3/uploads/555")
    }

    @Test func recognisesDuplicatesAndOtherErrors() throws {
        let duplicate = try StravaClient.decodeUpload(Data(#"{"id":1,"error":"ride.fit duplicate of activity 21234316","status":"There was an error processing your activity.","activity_id":null}"#.utf8))
        #expect(duplicate.state == .duplicate(activityID: 21_234_316))
        let linked = try StravaClient.decodeUpload(Data(#"{"id":2,"error":"ride.fit duplicate of <a href='/activities/42' target='_blank'>activity 42</a>","status":"There was an error processing your activity.","activity_id":null}"#.utf8))
        #expect(linked.state == .duplicate(activityID: 42))
        let broken = try StravaClient.decodeUpload(Data(#"{"id":3,"error":"Time information is missing from file &amp; <b>can't</b> be read.","status":"There was an error processing your activity.","activity_id":null}"#.utf8))
        #expect(broken.state == .failed("Time information is missing from file & can't be read."))
        let deleted = try StravaClient.decodeUpload(Data(#"{"id":4,"error":null,"status":"The created activity has been deleted.","activity_id":null}"#.utf8))
        guard case .failed = deleted.state else { Issue.record("expected failure"); return }
    }

    @Test func readsTheErrorStravaSendsWithA400() async throws {
        let (client, _) = try await connectedClient([
            (400, #"{"id":8,"error":"healthsync-garmin-7.fit duplicate of activity 77","status":"There was an error processing your activity.","activity_id":null}"#, [:]),
        ])
        #expect(try await client.upload(upload).state == .duplicate(activityID: 77))
    }

    @Test func refusesWithoutWriteScopeAndReadsTheOverallLimit() async throws {
        let (readOnly, transport) = try await connectedClient(scope: "read,activity:read_all", [])
        await #expect(throws: StravaError.uploadNotAllowed) { try await readOnly.upload(upload) }
        #expect(transport.sent.count == 1)

        let (client, _) = try await connectedClient([
            (429, "", ["X-RateLimit-Usage": "200,900", "X-RateLimit-Limit": "200,2000", "X-ReadRateLimit-Usage": "5,5", "X-ReadRateLimit-Limit": "100,1000"]),
        ])
        do {
            _ = try await client.upload(upload)
            Issue.record("expected a rate limit")
        } catch StravaError.rateLimited(let resetsAt) {
            // The overall 15-minute window, not the read limit's daily one.
            #expect(resetsAt.map { $0.timeIntervalSince(now) <= 15 * 60 } == true)
        }
    }
}
