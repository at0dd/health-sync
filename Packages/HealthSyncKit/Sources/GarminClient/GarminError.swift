import Foundation

public enum GarminError: Error, Sendable, Equatable {
    /// Garmin refused the key: it has expired, been revoked or was mistyped.
    /// The app pauses Garmin features until the user enters a new key.
    case keyRejected
    /// Too many requests. Wait before trying again.
    case rateLimited(retryAfter: TimeInterval?)
    /// Any other HTTP failure.
    case http(status: Int)
    /// The token Garmin returned couldn't be read.
    case invalidToken
    /// A download had no FIT file in it.
    case noFITFile
}

extension GarminError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .keyRejected: "Garmin didn't accept this key. It may have expired, been revoked, or been copied incompletely."
        case .rateLimited: "Garmin is limiting requests. Try again in a few minutes."
        case .http(let status): "Garmin returned an error (HTTP \(status))."
        case .invalidToken: "Garmin returned a response HealthSync couldn't read."
        case .noFITFile: "Garmin's download didn't contain a FIT file."
        }
    }
}
