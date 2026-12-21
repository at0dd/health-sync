import Foundation
@testable import GarminClient
import Testing

/// Answers requests from a list of canned responses and records what was sent.
final class FakeTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var responses: [(status: Int, body: String, headers: [String: String])]
    private(set) var requests: [URLRequest] = []

    init(_ responses: [(status: Int, body: String, headers: [String: String])]) {
        self.responses = responses
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let next = lock.withLock {
            requests.append(request)
            return responses.removeFirst()
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: next.status, httpVersion: nil, headerFields: next.headers)!
        return (Data(next.body.utf8), response)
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
        let client = GarminClient(apiKey: "k", transport: transport, now: { clock.now })

        _ = try await client.get("/a")
        _ = try await client.get("/b")
        // 23.5 hours later the token has under an hour left, so it is exchanged again.
        clock.now = now + 23.5 * 3_600
        _ = try await client.get("/c")

        let paths = transport.sentRequests.compactMap(\.url?.path)
        #expect(paths == [GarminClient.tokenPath, "/a", "/b", GarminClient.tokenPath, "/c"])
        #expect(transport.sentRequests[1].value(forHTTPHeaderField: "Authorization")?.hasPrefix("Bearer ") == true)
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
