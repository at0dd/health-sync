import APISupport
import AuthenticationServices
import Foundation
import Observation
import StravaClient
import SwiftUI

/// The user's Strava connection: their own Strava API app's Client ID and Secret, and the tokens from
/// signing in, both in the Keychain (docs/design.md › Strava › Connection).
@Observable
final class StravaConnection {
    private(set) var credentials: StravaCredentials?
    /// What signing in returned: the athlete and the scopes they allowed.
    private(set) var token: StravaToken?
    /// Set when Strava refuses HealthSync's tokens. Strava features pause until the user connects again.
    private(set) var isRevoked: Bool
    /// Goes up whenever the connection changes, so lists know to reload.
    private(set) var generation = 0
    /// True while swapping the Strava app's sign-in code for tokens.
    private(set) var isFinishingSignIn = false
    /// Why signing in through the Strava app failed, for Settings › Strava to show.
    var signInError: String?
    /// The `state` sent to the Strava app, waiting for its redirect back.
    private var pendingAppState: String?

    private let credentialStore: any SecretStore
    private let tokenStore: any SecretStore
    private let defaults: UserDefaults
    private let notifier: KeyReminderScheduler
    private let isSample: Bool
    private let sampleService: (any StravaActivityService)?

    private static let revokedKey = "strava.revoked"

    init(
        credentialStore: any SecretStore = KeychainSecretStore.stravaCredentials,
        tokenStore: any SecretStore = KeychainSecretStore.stravaToken,
        defaults: UserDefaults = .standard,
        notifier: KeyReminderScheduler = KeyReminderScheduler(),
        isSample: Bool = false,
        sampleService: (any StravaActivityService)? = nil
    ) {
        self.sampleService = sampleService
        self.credentialStore = credentialStore
        self.tokenStore = tokenStore
        self.defaults = defaults
        self.notifier = notifier
        self.isSample = isSample
        credentials = Self.decode(StravaCredentials.self, from: credentialStore)
        token = Self.decode(StravaToken.self, from: tokenStore)
        isRevoked = defaults.bool(forKey: Self.revokedKey)
    }

    enum Status: Equatable {
        /// No Strava API app entered yet.
        case notConfigured
        case notConnected
        case revoked
        case connected(athlete: String, missingScopes: [StravaScope])

        /// True when Transfers should show a warning.
        var needsAttention: Bool { self == .revoked }
    }

    var status: Status {
        guard credentials != nil else { return .notConfigured }
        guard let token else { return .notConnected }
        if isRevoked { return .revoked }
        return .connected(athlete: token.athlete?.name ?? "", missingScopes: token.missingScopes)
    }

    func saveCredentials(_ credentials: StravaCredentials) throws {
        try credentialStore.write(String(decoding: try JSONEncoder().encode(credentials), as: UTF8.self))
        self.credentials = credentials
    }

    /// Signs in through the Strava app when it's installed, as Strava asks for on iOS: a web sign-in
    /// gets handed over to the app, which then can't return to the web session. The app opens
    /// `healthsync://localhost/strava` when done, which arrives at `finishAppSignIn(_:)`. Without the
    /// app, opens Strava's sign-in page and swaps the returned code for tokens here.
    func connect(using session: WebAuthenticationSession, openURL: OpenURLAction) async throws {
        guard let credentials else { return }
        if isSample { return await connectSample() }
        let state = UUID().uuidString
        signInError = nil
        pendingAppState = state
        let appURL = StravaAuthorization.authorizeURL(clientID: credentials.clientID, state: state, inStravaApp: true)
        if await withCheckedContinuation({ continuation in openURL(appURL) { continuation.resume(returning: $0) } }) {
            return
        }
        pendingAppState = nil
        let callback = try await session.authenticate(
            using: StravaAuthorization.authorizeURL(clientID: credentials.clientID, state: state),
            callback: .customScheme(StravaAuthorization.callbackScheme),
            preferredBrowserSession: nil,
            additionalHeaderFields: [:]
        )
        let (code, scopes) = try StravaAuthorization.code(fromCallback: callback, expectedState: state)
        let client = StravaClient(credentials: credentials, tokenStore: tokenStore)
        let token = try await client.exchange(code: code, grantedScopes: scopes)
        try saveToken(token)
    }

    /// Handles the Strava app's redirect back after the user approved or declined.
    func finishAppSignIn(_ url: URL) async {
        guard let state = pendingAppState, let credentials else { return }
        pendingAppState = nil
        isFinishingSignIn = true
        defer { isFinishingSignIn = false }
        do {
            let (code, scopes) = try StravaAuthorization.code(fromCallback: url, expectedState: state)
            let token = try await StravaClient(credentials: credentials, tokenStore: tokenStore)
                .exchange(code: code, grantedScopes: scopes)
            try saveToken(token)
        } catch StravaError.accessDenied {
        } catch {
            signInError = error.localizedDescription
        }
    }

    /// Pretends to sign in, for sample data mode.
    func connectSample() async {
        try? saveToken(StravaToken(accessToken: "sample", refreshToken: "sample", expiresAt: .distantFuture,
                                   scopes: Set(StravaScope.requested.map(\.rawValue)),
                                   athlete: StravaAthlete(id: 1, firstname: "Sample", lastname: "Rider")))
    }

    /// Checks the tokens with Strava, refreshing them if needed. A refusal marks access as revoked.
    func testConnection() async throws {
        guard let client = client(ignoringRevoked: true) else { return }
        do {
            _ = try await client.athlete()
            token = await client.savedToken()
            if isRevoked { setRevoked(false) }
        } catch StravaError.accessRevoked {
            await markRevoked()
            throw StravaError.accessRevoked
        }
    }

    /// Called by anything that gets `StravaError.accessRevoked` from Strava.
    func markRevoked() async {
        guard !isRevoked else { return }
        setRevoked(true)
        await notifier.notifyStravaRevoked()
    }

    /// Revokes HealthSync's access at Strava and forgets the tokens. The API app's credentials stay.
    func disconnect() async {
        if !isSample, let credentials { await StravaClient(credentials: credentials, tokenStore: tokenStore).revoke() }
        try? tokenStore.delete()
        token = nil
        setRevoked(false)
        await notifier.cancelStravaRevokedNotice()
    }

    /// Disconnects, then forgets the API app too, e.g. to switch to another one.
    func removeCredentials() async {
        await disconnect()
        try? credentialStore.delete()
        credentials = nil
    }

    /// A client for the connected athlete. `nil` until connected, and while access is revoked.
    func client(ignoringRevoked: Bool = false) -> StravaClient? {
        guard let credentials, token != nil, ignoringRevoked || !isRevoked, !isSample else { return nil }
        return StravaClient(credentials: credentials, tokenStore: tokenStore)
    }

    /// Where Strava Activities come from: the API, or generated data in sample data mode.
    /// `nil` until connected, and while access is revoked.
    func activityService() -> (any StravaActivityService)? {
        guard token != nil, !isRevoked else { return nil }
        return isSample ? sampleService : client()
    }

    private func saveToken(_ token: StravaToken) throws {
        try tokenStore.write(String(decoding: try JSONEncoder().encode(token), as: UTF8.self))
        self.token = token
        setRevoked(false)
        Task { await notifier.cancelStravaRevokedNotice() }
    }

    private func setRevoked(_ revoked: Bool) {
        isRevoked = revoked
        defaults.set(revoked, forKey: Self.revokedKey)
        generation += 1
    }

    private static func decode<T: Decodable>(_ type: T.Type, from store: any SecretStore) -> T? {
        (try? store.read()).flatMap { $0 }.flatMap { try? JSONDecoder().decode(type, from: Data($0.utf8)) }
    }
}
