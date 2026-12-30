import APISupport
import Foundation
@testable import GarminClient
import Testing

/// Answers requests from a list of canned responses and records what was sent.
final class FakeTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var responses: [(status: Int, body: String, headers: [String: String])]
    private(set) var requests: [URLRequest] = []
    /// Binary bodies by response index, used instead of the response's text body.
    var bodies: [Int: Data] = [:]

    init(_ responses: [(status: Int, body: String, headers: [String: String])]) {
        self.responses = responses
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (next, body) = lock.withLock {
            let index = requests.count
            requests.append(request)
            let next = responses.removeFirst()
            return (next, bodies[index] ?? Data(next.body.utf8))
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: next.status, httpVersion: nil, headerFields: next.headers)!
        return (body, response)
    }

    var sentRequests: [URLRequest] { lock.withLock { requests } }
}

/// A JWT with only an `exp` claim; the signature is never checked.
func makeJWT(expiresAt: Date) -> String {
    func encode(_ json: String) -> String {
        Data(json.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
    return "\(encode(#"{"alg":"none"}"#)).\(encode(#"{"exp":\#(Int(expiresAt.timeIntervalSince1970))}"#)).signature"
}

@Suite struct GarminClientTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func readsTokenExpiry() {
        #expect(GarminClient.expiry(ofJWT: makeJWT(expiresAt: now)) == now)
        #expect(GarminClient.expiry(ofJWT: "not-a-jwt") == nil)
    }

    @Test func verifySendsKeyAsApiKeyHeader() async throws {
        let transport = FakeTransport([(200, makeJWT(expiresAt: now + 86_400), [:])])
        let client = GarminClient(apiKey: "  secret-key\n", transport: transport, now: { [now] in now })
        try await client.verifyKey()

        let request = try #require(transport.sentRequests.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path == GarminClient.tokenPath)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "ApiKey secret-key")
    }

    @Test(arguments: [401, 403])
    func rejectedKey(status: Int) async {
        let client = GarminClient(apiKey: "bad", transport: FakeTransport([(status, "", [:])]))
        await #expect(throws: GarminError.keyRejected) { try await client.verifyKey() }
    }

    @Test func rateLimitCarriesRetryAfter() async {
        let client = GarminClient(apiKey: "k", transport: FakeTransport([(429, "", ["Retry-After": "30"])]))
        await #expect(throws: GarminError.rateLimited(retryAfter: 30)) { try await client.verifyKey() }
    }

    @Test func unreadableTokenIsAnError() async {
        let client = GarminClient(apiKey: "k", transport: FakeTransport([(200, "garbage", [:])]))
        await #expect(throws: GarminError.invalidToken) { try await client.verifyKey() }
    }

    @Test func reusesTokenUntilRefreshWindow() async throws {
        let clock = TestClock(now)
        let transport = FakeTransport([
            (200, makeJWT(expiresAt: now + 86_400), [:]),
            (200, "[]", [:]),
            (200, "[]", [:]),
            (200, makeJWT(expiresAt: now + 2 * 86_400), [:]),
            (200, "[]", [:]),
        ])
        let client = GarminClient(apiKey: "k", transport: transport, now: { clock.now }, sleep: { _ in })

        _ = try await client.get("/a")
        _ = try await client.get("/b")
        // 23.5 hours later the token has under an hour left, so it is exchanged again.
        clock.now = now + 23.5 * 3_600
        _ = try await client.get("/c")

        let paths = transport.sentRequests.compactMap(\.url?.path)
        #expect(paths == [GarminClient.tokenPath, "/a", "/b", GarminClient.tokenPath, "/c"])
        #expect(transport.sentRequests[1].value(forHTTPHeaderField: "Authorization")?.hasPrefix("Bearer ") == true)
    }

    @Test func spacesRequestsOneSecondApart() async throws {
        let clock = TestClock(now)
        let waits = Recorder<TimeInterval>()
        let transport = FakeTransport([(200, makeJWT(expiresAt: now + 86_400), [:]), (200, "[]", [:]), (200, "[]", [:])])
        let client = GarminClient(apiKey: "k", transport: transport, now: { clock.now }, sleep: { seconds in
            waits.append(seconds)
            clock.now += seconds
        })
        _ = try await client.get("/a")
        _ = try await client.get("/b")
        // Token, then /a one second later, then /b one second after that.
        #expect(waits.values == [1, 1])
    }

    @Test func retriesWhenRateLimited() async throws {
        let waits = Recorder<TimeInterval>()
        let transport = FakeTransport([
            (200, makeJWT(expiresAt: now + 86_400), [:]),
            (429, "", ["Retry-After": "30"]),
            (429, "", [:]),
            (200, "[]", [:]),
        ])
        let client = GarminClient(apiKey: "k", transport: transport, minimumInterval: 0, now: { [now] in now }, sleep: { waits.append($0) })
        let data = try await client.get("/a")
        #expect(String(decoding: data, as: UTF8.self) == "[]")
        #expect(waits.values == [30, 10])
    }

    @Test func givesUpAfterThreeRetries() async {
        let transport = FakeTransport([(200, makeJWT(expiresAt: now + 86_400), [:])] + Array(repeating: (429, "", [:]), count: 4))
        let client = GarminClient(apiKey: "k", transport: transport, minimumInterval: 0, now: { [now] in now }, sleep: { _ in })
        await #expect(throws: GarminError.rateLimited(retryAfter: nil)) { try await client.get("/a") }
    }

    @Test func decodesActivityList() throws {
        let json = """
        [{"activityId": 101, "activityName": "Morning Ride", "activityType": {"typeKey": "road_biking"},
          "beginTimestamp": 1800000000000, "elapsedDuration": 3600.5, "duration": 3500, "distance": 30000.0,
          "calories": 800, "averageHR": 140, "maxHR": 170, "avgPower": 210, "maxPower": 600,
          "averageBikingCadenceInRevPerMinute": 88, "elevationGain": 412.0, "startLatitude": 1.0},
         {"activityId": 102, "activityType": {"typeKey": "indoor_cycling"}, "startTimeGMT": "2027-01-15 08:00:00",
          "duration": 1800, "distance": 0.0},
         {"activityId": 103, "activityType": {"typeKey": "running"}, "startTimeGMT": "2027-01-16 08:00:00",
          "duration": 1800, "averageRunningCadenceInStepsPerMinute": 172.0}]
        """
        let activities = try GarminClient.decodeActivities(Data(json.utf8))
        #expect(activities.count == 3)
        #expect(activities[2].averageCadence == 172 && activities[2].pausedDuration == nil)
        let ride = activities[0]
        #expect(ride.id == 101 && ride.name == "Morning Ride" && ride.kind == .cycling)
        #expect(ride.start == Date(timeIntervalSince1970: 1_800_000_000) && ride.duration == 3600.5)
        #expect(ride.pausedDuration == 100.5 && ride.summary.activeDuration == 3500 && ride.elevationGainMeters == 412)
        #expect(ride.averagePowerWatts == 210 && ride.averageCadence == 88 && ride.distanceMeters == 30_000)
        let indoor = activities[1]
        #expect(indoor.start == (try Date("2027-01-15T08:00:00Z", strategy: .iso8601)))
        #expect(indoor.distanceMeters == nil && indoor.isIndoor && indoor.name.isEmpty)
    }

    @Test func listRequestSendsLocalDays() async throws {
        let transport = FakeTransport([(200, makeJWT(expiresAt: now + 86_400), [:]), (200, "[]", [:])])
        let client = GarminClient(apiKey: "k", transport: transport, now: { [now] in now }, sleep: { _ in })
        let from = try Date("2027-01-01T12:00:00Z", strategy: .iso8601)
        _ = try await client.activities(from: from, to: from.addingTimeInterval(86_400 * 9), start: 100, limit: 50)
        let url = try #require(transport.sentRequests.last?.url)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(url.path == GarminClient.activitiesPath)
        #expect(query.first { $0.name == "start" }?.value == "100")
        #expect(query.first { $0.name == "limit" }?.value == "50")
        #expect(query.first { $0.name == "startDate" }?.value == from.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day()))
    }

    @Test func downloadUnzipsTheFITFile() async throws {
        let fit = Data((0..<5_000).map { UInt8($0 % 7) })
        let zip = makeZip([("notes.txt", Data("hi".utf8), false), ("12345_ACTIVITY.fit", fit, true)])
        let transport = FakeTransport([(200, makeJWT(expiresAt: now + 86_400), [:]), (200, "", [:])])
        transport.bodies[1] = zip
        let client = GarminClient(apiKey: "k", transport: transport, now: { [now] in now }, sleep: { _ in })
        #expect(try await client.downloadFIT(activityID: 12345) == fit)
        #expect(transport.sentRequests.last?.url?.path == GarminClient.downloadPath(12345))
        // Without x-zip-compressed (or */*) Garmin answers 406 Not Acceptable.
        let accept = transport.sentRequests.last?.value(forHTTPHeaderField: "Accept") ?? ""
        #expect(accept.contains("application/x-zip-compressed") && accept.contains("*/*"))
    }

    @Test func zipWithoutFITIsAnError() async throws {
        let transport = FakeTransport([(200, makeJWT(expiresAt: now + 86_400), [:]), (200, "", [:])])
        transport.bodies[1] = makeZip([("a.txt", Data("x".utf8), false)])
        let client = GarminClient(apiKey: "k", transport: transport, now: { [now] in now }, sleep: { _ in })
        await #expect(throws: GarminError.noFITFile) { try await client.downloadFIT(activityID: 1) }
    }

    @Test func inMemorySecretStoreRoundTrips() throws {
        let store = InMemorySecretStore()
        #expect(try store.read() == nil)
        try store.write("abc")
        #expect(try store.read() == "abc")
        try store.delete()
        #expect(try store.read() == nil)
    }
}

final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date
    init(_ value: Date) { self.value = value }
    var now: Date {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

final class Recorder<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Value] = []
    func append(_ value: Value) { lock.withLock { stored.append(value) } }
    var values: [Value] { lock.withLock { stored } }
}

/// Builds a ZIP archive; `deflate` entries are compressed with raw DEFLATE like real ZIPs.
func makeZip(_ files: [(name: String, data: Data, deflate: Bool)]) -> Data {
    func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF)] }
    func le32(_ v: Int) -> [UInt8] { le16(v & 0xFFFF) + le16(v >> 16 & 0xFFFF) }
    var archive: [UInt8] = []
    var central: [UInt8] = []
    for file in files {
        let stored = file.deflate ? try! (file.data as NSData).compressed(using: .zlib) as Data : file.data
        let name = Array(file.name.utf8)
        let method = file.deflate ? 8 : 0
        let offset = archive.count
        // CRC is left as zero: HealthSync's reader doesn't check it.
        archive += le32(0x0403_4B50) + le16(20) + le16(0) + le16(method) + le32(0) + le32(0)
            + le32(stored.count) + le32(file.data.count) + le16(name.count) + le16(0) + name + Array(stored)
        central += le32(0x0201_4B50) + le16(20) + le16(20) + le16(0) + le16(method) + le32(0) + le32(0)
            + le32(stored.count) + le32(file.data.count) + le16(name.count) + le16(0) + le16(0)
            + le16(0) + le16(0) + le32(0) + le32(offset) + name
    }
    let centralOffset = archive.count
    archive += central
    archive += le32(0x0605_4B50) + le16(0) + le16(0) + le16(files.count) + le16(files.count)
        + le32(central.count) + le32(centralOffset) + le16(0)
    return Data(archive)
}
