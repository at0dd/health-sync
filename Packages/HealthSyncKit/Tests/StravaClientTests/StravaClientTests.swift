import APISupport
import Foundation
@testable import StravaClient
import Testing

/// Answers requests in order and records them.
final class FakeTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    var responses: [(Int, String, [String: String])]
    private(set) var requests: [URLRequest] = []

    init(_ responses: [(Int, String, [String: String])]) { self.responses = responses }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try lock.withLock {
            requests.append(request)
            guard !responses.isEmpty else { throw URLError(.badServerResponse) }
            let (status, body, headers) = responses.removeFirst()
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!)
        }
    }

    var sent: [URLRequest] { lock.withLock { requests } }
}

extension URLRequest {
    var form: [String: String] {
        let pairs = String(decoding: httpBody ?? Data(), as: UTF8.self).split(separator: "&").map { $0.split(separator: "=", maxSplits: 1) }
        return Dictionary(uniqueKeysWithValues: pairs.map { (String($0[0]), String($0.count > 1 ? $0[1] : "").removingPercentEncoding ?? "") })
    }
}

@Suite struct StravaClientTests {
    let credentials = StravaCredentials(clientID: " 12345 ", clientSecret: String(repeating: "a1", count: 20))
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func tokenJSON(access: String, refresh: String, expiresIn: TimeInterval, scope: String? = nil, athlete: Bool = true) -> String {
        var json = #"{"token_type":"Bearer","access_token":"\#(access)","refresh_token":"\#(refresh)","expires_at":\#(Int(now.timeIntervalSince1970 + expiresIn)),"expires_in":\#(Int(expiresIn))"#
        if let scope { json += #","scope":"\#(scope)""# }
        if athlete { json += #","athlete":{"id":42,"firstname":"Sam","lastname":"Rider"}"# }
        return json + "}"
    }

    @Test func authorizeURLAsksForEverythingNeeded() throws {
        let url = StravaAuthorization.authorizeURL(clientID: "12345", state: "abc")
        let items = Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value ?? "") })
        #expect(url.host == "www.strava.com" && url.path == "/oauth/mobile/authorize")
        #expect(items["client_id"] == "12345" && items["response_type"] == "code" && items["state"] == "abc")
        #expect(items["redirect_uri"] == "healthsync://localhost/strava")
        #expect(items["scope"] == "read,activity:read_all,activity:write")

        let app = StravaAuthorization.authorizeURL(clientID: "12345", state: "abc", inStravaApp: true)
        #expect(app.scheme == "strava" && app.host == "oauth" && app.path == "/mobile/authorize")
        #expect(URLComponents(url: app, resolvingAgainstBaseURL: false)!.queryItems == URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems)
    }

    @Test func recognisesOnlyStravasCallback() {
        #expect(StravaAuthorization.isCallback(URL(string: "healthsync://localhost/strava?state=abc&code=xyz")!))
        #expect(!StravaAuthorization.isCallback(URL(string: "healthsync://localhost/garmin")!))
        #expect(!StravaAuthorization.isCallback(URL(string: "https://localhost/strava")!))
    }

    @Test func readsTheCallback() throws {
        let ok = try StravaAuthorization.code(fromCallback: URL(string: "healthsync://localhost/strava?state=abc&code=xyz&scope=read,activity:read_all")!, expectedState: "abc")
        #expect(ok.code == "xyz" && ok.scopes == ["read", "activity:read_all"])
        #expect(throws: StravaError.accessDenied) {
            try StravaAuthorization.code(fromCallback: URL(string: "healthsync://localhost/strava?state=abc&error=access_denied")!, expectedState: "abc")
        }
        #expect(throws: StravaError.stateMismatch) {
            try StravaAuthorization.code(fromCallback: URL(string: "healthsync://localhost/strava?state=evil&code=xyz")!, expectedState: "abc")
        }
    }

    @Test func credentialsAreTrimmedAndChecked() {
        #expect(credentials.clientID == "12345" && credentials.looksValid)
        #expect(!StravaCredentials(clientID: "abc", clientSecret: "short").looksValid)
        let badID = StravaCredentials(clientID: "12a45", clientSecret: credentials.clientSecret)
        #expect(!badID.clientIDLooksValid && badID.clientSecretLooksValid)
        let shortSecret = StravaCredentials(clientID: "12345", clientSecret: String(credentials.clientSecret.dropLast()))
        #expect(shortSecret.clientIDLooksValid && !shortSecret.clientSecretLooksValid)
        #expect(!StravaCredentials(clientID: "12345", clientSecret: String(repeating: "g", count: 40)).clientSecretLooksValid)
    }

    @Test func exchangeSavesTokensAndNotesMissingScopes() async throws {
        let transport = FakeTransport([(200, tokenJSON(access: "A1", refresh: "R1", expiresIn: 21_600), [:])])
        let store = InMemorySecretStore()
        let client = StravaClient(credentials: credentials, tokenStore: store, transport: transport, now: { now })

        let token = try await client.exchange(code: "xyz", grantedScopes: ["read", "activity:read_all"])
        #expect(token.accessToken == "A1" && token.athlete?.name == "Sam Rider")
        #expect(token.missingScopes == [.activityWrite])
        #expect(await client.savedToken() == token)

        let request = try #require(transport.sent.first)
        #expect(request.httpMethod == "POST" && request.url?.path == "/oauth/token")
        #expect(request.form == ["client_id": "12345", "client_secret": credentials.clientSecret, "code": "xyz", "grant_type": "authorization_code"])
    }

    @Test func badCredentialsAreReported() async {
        let client = StravaClient(credentials: credentials, tokenStore: InMemorySecretStore(),
                                  transport: FakeTransport([(400, #"{"message":"Bad Request"}"#, [:])]), now: { now })
        await #expect(throws: StravaError.invalidCredentials) { try await client.exchange(code: "xyz", grantedScopes: []) }
    }

    @Test func refreshesBeforeExpiryAndKeepsTheNewRefreshToken() async throws {
        let transport = FakeTransport([
            (200, tokenJSON(access: "A1", refresh: "R1", expiresIn: 300), [:]),   // expires in 5 minutes
            (200, tokenJSON(access: "A2", refresh: "R2", expiresIn: 21_600, athlete: false), [:]),
            (200, #"{"id":42,"firstname":"Sam","lastname":"Rider"}"#, [:]),
        ])
        let client = StravaClient(credentials: credentials, tokenStore: InMemorySecretStore(), transport: transport, now: { now })
        try await client.exchange(code: "xyz", grantedScopes: ["read"])

        let athlete = try await client.athlete()
        #expect(athlete.id == 42)
        let refresh = transport.sent[1]
        #expect(refresh.form["grant_type"] == "refresh_token" && refresh.form["refresh_token"] == "R1")
        #expect(transport.sent[2].value(forHTTPHeaderField: "Authorization") == "Bearer A2")
        let saved = await client.savedToken()
        #expect(saved?.refreshToken == "R2" && saved?.athlete?.id == 42 && saved?.scopes == ["read"])
    }

    @Test func refusedRefreshOrUnauthorisedRequestMeansRevoked() async throws {
        let transport = FakeTransport([
            (200, tokenJSON(access: "A1", refresh: "R1", expiresIn: 60), [:]),
            (400, #"{"message":"Bad Request","errors":[{"resource":"RefreshToken","code":"invalid"}]}"#, [:]),
        ])
        let client = StravaClient(credentials: credentials, tokenStore: InMemorySecretStore(), transport: transport, now: { now })
        try await client.exchange(code: "xyz", grantedScopes: [])
        await #expect(throws: StravaError.accessRevoked) { try await client.athlete() }

        let fresh = FakeTransport([(200, tokenJSON(access: "A1", refresh: "R1", expiresIn: 21_600), [:]), (401, "{}", [:])])
        let other = StravaClient(credentials: credentials, tokenStore: InMemorySecretStore(), transport: fresh, now: { now })
        try await other.exchange(code: "xyz", grantedScopes: [])
        await #expect(throws: StravaError.accessRevoked) { try await other.athlete() }
    }

    @Test func rateLimitSaysWhenItResets() async throws {
        let quarterPast = Date(timeIntervalSince1970: 1_800_000_000)  // 08:00 UTC
        #expect(StravaClient.nextReset(after: quarterPast + 7 * 60, usage: "100,500", limit: "100,1000") == quarterPast + 15 * 60)
        let midnight = Date(timeIntervalSince1970: 1_800_057_600)
        #expect(StravaClient.nextReset(after: quarterPast, usage: "20,1000", limit: "100,1000") == midnight)

        let transport = FakeTransport([
            (200, tokenJSON(access: "A1", refresh: "R1", expiresIn: 21_600), [:]),
            (429, #"{"message":"Rate Limit Exceeded"}"#, ["X-ReadRateLimit-Usage": "101,300", "X-ReadRateLimit-Limit": "100,1000"]),
        ])
        let client = StravaClient(credentials: credentials, tokenStore: InMemorySecretStore(), transport: transport, now: { now })
        try await client.exchange(code: "xyz", grantedScopes: [])
        await #expect(throws: StravaError.rateLimited(resetsAt: quarterPast + 15 * 60)) { try await client.athlete() }
    }

    @Test func revokeUsesBasicAuthAndForgetsTokens() async throws {
        let transport = FakeTransport([(200, tokenJSON(access: "A1", refresh: "R1", expiresIn: 21_600), [:]), (200, "", [:])])
        let store = InMemorySecretStore()
        let client = StravaClient(credentials: credentials, tokenStore: store, transport: transport, now: { now })
        try await client.exchange(code: "xyz", grantedScopes: [])
        await client.revoke()

        let revoke = transport.sent[1]
        #expect(revoke.url?.path == "/oauth/revoke")
        let expected = "Basic " + Data("12345:\(credentials.clientSecret)".utf8).base64EncodedString()
        #expect(revoke.value(forHTTPHeaderField: "Authorization") == expected)
        #expect(revoke.form == ["token": "R1", "token_type_hint": "refresh_token"])
        #expect(try store.read() == nil)
    }
}
