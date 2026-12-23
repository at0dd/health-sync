import Foundation

public enum StravaError: Error, Sendable, Equatable, LocalizedError {
    /// The athlete pressed Cancel on Strava's page.
    case accessDenied
    /// Strava no longer accepts HealthSync's tokens: the athlete revoked access, or the API app changed.
    case accessRevoked
    /// Strava didn't accept the Client ID or Secret.
    case invalidCredentials
    /// Strava's rate limit was reached. It resets on the quarter hour, or at midnight UTC for the daily limit.
    case rateLimited(resetsAt: Date?)
    /// The redirect didn't come from the sign-in HealthSync started.
    case stateMismatch
    /// The athlete didn't allow HealthSync to upload (the `activity:write` scope).
    case uploadNotAllowed
    case invalidResponse
    case http(status: Int)

    public var errorDescription: String? {
        switch self {
        case .accessDenied: "Strava access wasn't allowed."
        case .accessRevoked: "Strava no longer allows HealthSync access. Connect again in Settings › Strava."
        case .invalidCredentials: "Strava didn't accept the Client ID or Client Secret. Check them in your Strava API settings."
        case .rateLimited: "Strava's request limit was reached. HealthSync will try again later."
        case .stateMismatch: "The Strava sign-in didn't match. Try connecting again."
        case .uploadNotAllowed: "Strava doesn't allow HealthSync to upload. Connect again in Settings › Strava and allow uploads."
        case .invalidResponse: "Strava sent an unexpected response."
        case .http(let status): "Strava returned an error (HTTP \(status))."
        }
    }
}
