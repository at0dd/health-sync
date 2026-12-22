import APISupport
import Foundation

/// Strava API client for one athlete. Keeps the tokens in a `SecretStore`, refreshing the access token
/// before it expires and saving the new refresh token every time, as Strava invalidates the old one.
public actor StravaClient {
    public static let baseURL = URL(string: "https://www.strava.com")!

    private let credentials: StravaCredentials
    private let tokenStore: any SecretStore
    private let transport: any HTTPTransport
    private let now: @Sendable () -> Date

    /// Refresh this long before the access token expires.
    static let refreshMargin: TimeInterval = 10 * 60

    public init(credentials: StravaCredentials, tokenStore: any SecretStore,
                transport: any HTTPTransport = URLSession.shared, now: @escaping @Sendable () -> Date = { .now }) {
        self.credentials = credentials
        self.tokenStore = tokenStore
        self.transport = transport
        self.now = now
    }

    // MARK: - Tokens

    /// Swaps the sign-in code for tokens and saves them.
    @discardableResult
    public func exchange(code: String, grantedScopes: Set<String>) async throws -> StravaToken {
        let response: TokenResponse
        do {
            response = try await tokenRequest(["code": code, "grant_type": "authorization_code"])
        } catch StravaError.http(let status) where status == 400 || status == 401 {
            throw StravaError.invalidCredentials
        }
        let scopes = response.scope.map { Set($0.split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init)) } ?? grantedScopes
        let token = response.token(scopes: scopes, athlete: response.athlete)
        try save(token)
        return token
    }

    /// The saved token, refreshed first when it's about to expire. Throws `accessRevoked` when Strava refuses the refresh.
    public func validToken() async throws -> StravaToken {
        guard var token = savedToken() else { throw StravaError.accessRevoked }
        guard token.expiresAt.timeIntervalSince(now()) < Self.refreshMargin else { return token }
        let response: TokenResponse
        do {
            response = try await tokenRequest(["refresh_token": token.refreshToken, "grant_type": "refresh_token"])
        } catch StravaError.http(let status) where status == 400 || status == 401 {
            throw StravaError.accessRevoked
        }
        token = response.token(scopes: token.scopes, athlete: response.athlete ?? token.athlete)
        try save(token)
        return token
    }

    public func savedToken() -> StravaToken? {
        (try? tokenStore.read())
            .flatMap { $0 }
            .flatMap { try? JSONDecoder().decode(StravaToken.self, from: Data($0.utf8)) }
    }

    /// Tells Strava to forget HealthSync's access, then deletes the tokens. Strava answers 200 even for
    /// unknown tokens; failures are ignored so the user can always disconnect.
    public func revoke() async {
        if let token = savedToken() {
            var request = URLRequest(url: Self.baseURL.appending(path: "/oauth/revoke"))
            request.httpMethod = "POST"
            let basic = Data("\(credentials.clientID):\(credentials.clientSecret)".utf8).base64EncodedString()
            request.setValue("Basic \(basic)", forHTTPHeaderField: "Authorization")
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Self.formBody(["token": token.refreshToken, "token_type_hint": "refresh_token"])
            _ = try? await transport.send(request)
        }
        try? tokenStore.delete()
    }

    // MARK: - API

    /// The connected athlete, which also confirms the tokens work.
    public func athlete() async throws -> StravaAthlete {
        try JSONDecoder().decode(StravaAthlete.self, from: try await get("/api/v3/athlete"))
    }

    /// An authorised GET against the API. 401 means access was revoked; 429 means rate-limited.
    func get(_ path: String, query: [URLQueryItem] = []) async throws -> Data {
        var components = URLComponents(url: Self.baseURL.appending(path: path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        return try await send(URLRequest(url: components.url!), isRead: true).data
    }

    /// Sends an authorised request. Reads count against the read limit too, so a 429 for one names
    /// its reset from the read headers.
    /// - Parameter accepting: statuses besides 2xx whose body the caller reads, e.g. an upload's 400.
    func send(_ request: URLRequest, isRead: Bool, accepting: Set<Int> = []) async throws -> (data: Data, status: Int) {
        let token = try await validToken()
        var request = request
        request.setValue("Bearer \(token.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await transport.send(request)
        let prefix = isRead ? "X-ReadRateLimit" : "X-RateLimit"
        switch response.statusCode {
        case 200..<300: return (data, response.statusCode)
        case let status where accepting.contains(status): return (data, status)
        case 401: throw StravaError.accessRevoked
        case 429: throw StravaError.rateLimited(resetsAt: Self.nextReset(after: now(), usage: response.value(forHTTPHeaderField: "\(prefix)-Usage"),
                                                                       limit: response.value(forHTTPHeaderField: "\(prefix)-Limit")))
        default: throw StravaError.http(status: response.statusCode)
        }
    }

    /// When a limit resets: the next quarter hour, or midnight UTC when the daily limit is used up.
    static func nextReset(after date: Date, usage: String?, limit: String?) -> Date {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        func pair(_ header: String?) -> [Int] { (header ?? "").split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) } }
        let used = pair(usage), allowed = pair(limit)
        if used.count == 2, allowed.count == 2, used[1] >= allowed[1] {
            return utc.nextDate(after: date, matching: DateComponents(hour: 0, minute: 0), matchingPolicy: .nextTime)!
        }
        let minute = utc.component(.minute, from: date)
        let start = utc.date(bySettingHour: utc.component(.hour, from: date), minute: minute - minute % 15, second: 0, of: date)!
        return start.addingTimeInterval(15 * 60)
    }

    // MARK: - Helpers

    private struct TokenResponse: Decodable {
        var access_token: String
        var refresh_token: String
        var expires_at: TimeInterval
        var scope: String?
        var athlete: StravaAthlete?

        func token(scopes: Set<String>, athlete: StravaAthlete?) -> StravaToken {
            StravaToken(accessToken: access_token, refreshToken: refresh_token,
                        expiresAt: Date(timeIntervalSince1970: expires_at), scopes: scopes, athlete: athlete)
        }
    }

    private func tokenRequest(_ fields: [String: String]) async throws -> TokenResponse {
        var request = URLRequest(url: Self.baseURL.appending(path: "/oauth/token"))
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formBody(fields.merging([
            "client_id": credentials.clientID, "client_secret": credentials.clientSecret,
        ]) { $1 })
        let (data, response) = try await transport.send(request)
        guard (200..<300).contains(response.statusCode) else {
            if response.statusCode == 429 { throw StravaError.rateLimited(resetsAt: nil) }
            throw StravaError.http(status: response.statusCode)
        }
        do {
            return try JSONDecoder().decode(TokenResponse.self, from: data)
        } catch {
            throw StravaError.invalidResponse
        }
    }

    private func save(_ token: StravaToken) throws {
        let json = String(decoding: try JSONEncoder().encode(token), as: UTF8.self)
        try tokenStore.write(json)
    }

    static func formBody(_ fields: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return Data(fields.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0.value)" }
            .joined(separator: "&").utf8)
    }
}
