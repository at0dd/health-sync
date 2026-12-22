import Foundation

/// The user's own Strava API app (Settings › Strava). The secret stays in the Keychain;
/// nothing is built into HealthSync (docs/design.md › Strava › Connection).
public struct StravaCredentials: Codable, Sendable, Hashable {
    public var clientID: String
    public var clientSecret: String

    public init(clientID: String, clientSecret: String) {
        self.clientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.clientSecret = clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A Client ID is a number and a Client Secret 40 hex characters; anything else is a paste mistake.
    public var looksValid: Bool { clientIDLooksValid && clientSecretLooksValid }

    /// Strava Client IDs are numbers.
    public var clientIDLooksValid: Bool {
        !clientID.isEmpty && clientID.allSatisfy(\.isASCII) && clientID.allSatisfy(\.isNumber)
    }

    /// Strava Client Secrets are 40 hexadecimal characters.
    public var clientSecretLooksValid: Bool {
        clientSecret.count == 40 && clientSecret.allSatisfy(\.isHexDigit)
    }
}

public struct StravaAthlete: Codable, Sendable, Hashable {
    public var id: Int64
    public var firstname: String?
    public var lastname: String?

    public init(id: Int64, firstname: String? = nil, lastname: String? = nil) {
        self.id = id
        self.firstname = firstname
        self.lastname = lastname
    }

    public var name: String {
        [firstname, lastname].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " ")
    }
}

/// Strava's tokens. The access token lasts six hours; the refresh token may change on every refresh.
public struct StravaToken: Codable, Sendable, Hashable {
    public var accessToken: String
    public var refreshToken: String
    public var expiresAt: Date
    /// What the athlete allowed, which may be less than HealthSync asked for.
    public var scopes: Set<String>
    public var athlete: StravaAthlete?

    public init(accessToken: String, refreshToken: String, expiresAt: Date, scopes: Set<String>, athlete: StravaAthlete?) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.scopes = scopes
        self.athlete = athlete
    }

    /// Requested scopes the athlete turned off.
    public var missingScopes: [StravaScope] {
        StravaScope.requested.filter { !scopes.contains($0.rawValue) }
    }
}

public enum StravaScope: String, CaseIterable, Sendable {
    case read
    /// Every activity, including private ones and privacy-zone data, for duplicate checks and Imports.
    case activityReadAll = "activity:read_all"
    /// Uploads (M4).
    case activityWrite = "activity:write"

    public static let requested: [StravaScope] = [.read, .activityReadAll, .activityWrite]

    public var explanation: String {
        switch self {
        case .read: "your public profile"
        case .activityReadAll: "all your activities, including private ones"
        case .activityWrite: "uploading activities"
        }
    }
}

/// Signing in with Strava: the page to open in a web authentication session, and reading its callback.
public enum StravaAuthorization {
    /// Strava allows any redirect on `localhost`, so the user's API app needs "localhost" as its
    /// Authorization Callback Domain.
    public static let callbackScheme = "healthsync"
    public static let redirectURI = "healthsync://localhost/strava"
    public static let callbackDomain = "localhost"

    /// Strava's sign-in page. With `inStravaApp`, the same request for the Strava app, which iOS hands
    /// over to when it's installed; it opens `redirectURI` itself when the user approves.
    public static func authorizeURL(clientID: String, state: String, inStravaApp: Bool = false) -> URL {
        var components = URLComponents(string: inStravaApp
            ? "strava://oauth/mobile/authorize"
            : "https://www.strava.com/oauth/mobile/authorize")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "approval_prompt", value: "auto"),
            URLQueryItem(name: "scope", value: StravaScope.requested.map(\.rawValue).joined(separator: ",")),
            URLQueryItem(name: "state", value: state),
        ]
        return components.url!
    }

    /// True for Strava's redirect back to HealthSync, `healthsync://localhost/strava?…`.
    public static func isCallback(_ url: URL) -> Bool {
        url.scheme == callbackScheme && url.host() == callbackDomain && url.path() == "/strava"
    }

    /// The one-time code and granted scopes from Strava's redirect.
    public static func code(fromCallback url: URL, expectedState: String) throws -> (code: String, scopes: Set<String>) {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        if value("error") == "access_denied" { throw StravaError.accessDenied }
        guard value("state") == expectedState else { throw StravaError.stateMismatch }
        guard let code = value("code"), !code.isEmpty else { throw StravaError.invalidResponse }
        let scopes = Set((value("scope") ?? "").split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init))
        return (code, scopes)
    }
}
