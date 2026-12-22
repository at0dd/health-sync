import APISupport
import Foundation

/// Client for the Garmin Connect Personal API.
///
/// The user's API key is exchanged for a bearer token (a JWT lasting about 24 hours, with no refresh
/// token). Tokens are kept in memory only and exchanged again an hour before they expire.
/// See docs/adr/0002-garmin-personal-api.md.
public actor GarminClient {
    public static let baseURL = URL(string: "https://personal.connectapi.garmin.com")!
    /// Where the user creates a key in Garmin Connect.
    public static let keySettingsURL = URL(string: "https://connect.garmin.com/app/settings/personalApiToken")!
    static let tokenPath = "/personalapitoken-service/personal-api/personal-api-key/token"
    /// Get a new token when the current one has less than this long left.
    static let refreshWindow: TimeInterval = 60 * 60

    /// Garmin allows roughly one request a second (docs/design.md › M2).
    public static let defaultMinimumInterval: TimeInterval = 1
    /// How many times a rate-limited request is retried before `GarminError.rateLimited` is thrown.
    static let maxRetries = 3

    private let apiKey: String
    private let transport: any HTTPTransport
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private let minimumInterval: TimeInterval
    private var token: (value: String, expiresAt: Date)?
    /// The earliest time the next request may be sent.
    private var nextSlot: Date?

    public init(
        apiKey: String,
        transport: any HTTPTransport = URLSession.shared,
        minimumInterval: TimeInterval = GarminClient.defaultMinimumInterval,
        now: @escaping @Sendable () -> Date = { .now },
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) {
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.transport = transport
        self.minimumInterval = minimumInterval
        self.now = now
        self.sleep = sleep
    }

    /// Checks the key by exchanging it for a token. Throws `GarminError.keyRejected` if Garmin refuses it.
    public func verifyKey() async throws {
        token = nil
        _ = try await bearerToken()
    }

    /// GETs a Personal API path, adding a valid bearer token. Waits and retries when Garmin rate-limits,
    /// using its `Retry-After` or else 5, 10 then 20 seconds, before giving up with `GarminError.rateLimited`.
    public func get(_ path: String, query: [URLQueryItem] = [], accept: String = "application/json") async throws -> Data {
        var components = URLComponents(url: Self.baseURL.appending(path: path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        var attempt = 0
        while true {
            request.setValue("Bearer \(try await bearerToken())", forHTTPHeaderField: "Authorization")
            do {
                return try await send(request)
            } catch GarminError.rateLimited(let retryAfter) where attempt < Self.maxRetries {
                try await sleep(retryAfter ?? 5 * pow(2, Double(attempt)))
                attempt += 1
            }
        }
    }

    private func bearerToken() async throws -> String {
        if let token, token.expiresAt.timeIntervalSince(now()) > Self.refreshWindow {
            return token.value
        }
        var request = URLRequest(url: Self.baseURL.appending(path: Self.tokenPath))
        request.httpMethod = "POST"
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue("ApiKey \(apiKey)", forHTTPHeaderField: "Authorization")
        let value = String(decoding: try await send(request), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let expiresAt = Self.expiry(ofJWT: value) else { throw GarminError.invalidToken }
        token = (value, expiresAt)
        return value
    }

    /// Sends one request, first waiting for its turn so requests go out at most once per `minimumInterval`.
    private func send(_ request: URLRequest) async throws -> Data {
        // Reserve the slot before waiting, so concurrent callers queue up instead of all firing together.
        let slot = max(now(), nextSlot ?? .distantPast)
        nextSlot = slot.addingTimeInterval(minimumInterval)
        let wait = slot.timeIntervalSince(now())
        if wait > 0 { try await sleep(wait) }
        let (data, response) = try await transport.send(request)
        switch response.statusCode {
        case 200..<300:
            return data
        case 401, 403:
            throw GarminError.keyRejected
        case 429:
            let retryAfter = response.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
            throw GarminError.rateLimited(retryAfter: retryAfter)
        default:
            throw GarminError.http(status: response.statusCode)
        }
    }

    /// The `exp` claim of a JWT, read without verifying its signature.
    static func expiry(ofJWT jwt: String) -> Date? {
        let parts = jwt.split(separator: ".")
        guard parts.count == 3 else { return nil }
        var base64 = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        guard let data = Data(base64Encoded: base64),
              let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let exp = claims["exp"] as? Double else { return nil }
        return Date(timeIntervalSince1970: exp)
    }
}
