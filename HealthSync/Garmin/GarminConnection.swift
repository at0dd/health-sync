import APISupport
import Core
import Foundation
import GarminClient
import Observation

/// The user's Garmin connection: the API key (in the Keychain), its expiry date and reminder
/// settings, and whether Garmin has rejected the key. See docs/design.md › Garmin › Key expiry.
@Observable
final class GarminConnection {
    private(set) var hasKey: Bool
    private(set) var expiry: KeyExpiry?
    /// Set when Garmin refuses the key. Garmin features pause until a new key is entered.
    private(set) var isKeyRejected: Bool
    /// Goes up whenever the key is added, replaced, rejected, accepted again or removed,
    /// so the Activities list knows to reconnect.
    private(set) var keyGeneration = 0

    private let secretStore: any SecretStore
    private let defaults: UserDefaults
    private let reminders: KeyReminderScheduler
    private let makeClient: @Sendable (String) -> GarminClient
    /// Generated Garmin data used instead of the real API in sample data mode.
    private let sampleService: (any GarminActivityService)?

    private enum Keys {
        static let expiresOn = "garmin.key.expiresOn"
        static let leadTime = "garmin.key.reminderLeadTime"
        static let rejected = "garmin.key.rejected"
    }

    init(
        secretStore: any SecretStore = KeychainSecretStore.garminAPIKey,
        defaults: UserDefaults = .standard,
        reminders: KeyReminderScheduler = KeyReminderScheduler(),
        makeClient: @escaping @Sendable (String) -> GarminClient = { GarminClient(apiKey: $0) },
        sampleService: (any GarminActivityService)? = nil
    ) {
        self.sampleService = sampleService
        self.secretStore = secretStore
        self.defaults = defaults
        self.reminders = reminders
        self.makeClient = makeClient
        hasKey = ((try? secretStore.read()) ?? nil) != nil
        isKeyRejected = defaults.bool(forKey: Keys.rejected)
        if let date = defaults.object(forKey: Keys.expiresOn) as? Date {
            let lead = ReminderLeadTime(rawValue: defaults.integer(forKey: Keys.leadTime)) ?? .default
            expiry = KeyExpiry(expiresOn: date, leadTime: lead)
        }
    }

    /// What the app shows about the key: rejected, expired, expiring soon, fine, or no key.
    enum Status: Equatable {
        case notConnected
        case rejected
        case expired
        case expiringSoon(daysLeft: Int)
        case connected(daysLeft: Int?)

        /// True when the Transfers tab should show a warning.
        var needsAttention: Bool {
            switch self {
            case .rejected, .expired, .expiringSoon: true
            case .notConnected, .connected: false
            }
        }
    }

    func status(now: Date = .now) -> Status {
        guard hasKey else { return .notConnected }
        if isKeyRejected { return .rejected }
        switch expiry?.status(now: now) {
        case .expired: return .expired
        case .expiringSoon(let days): return .expiringSoon(daysLeft: days)
        case .valid(let days): return .connected(daysLeft: days)
        case nil: return .connected(daysLeft: nil)
        }
    }

    /// Checks the key with Garmin, then saves it and schedules expiry reminders.
    /// Throws `GarminError.keyRejected` (or another error) without saving anything if the check fails.
    func connect(apiKey: String, expiresOn: Date) async throws {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if sampleService == nil { try await makeClient(key).verifyKey() }
        try secretStore.write(key)
        hasKey = true
        isKeyRejected = false
        keyGeneration += 1
        defaults.set(false, forKey: Keys.rejected)
        let lead = expiry?.leadTime ?? .default
        setExpiry(KeyExpiry(expiresOn: expiresOn, leadTime: lead))
        await reminders.requestPermission()
        await reminders.cancelRejectedNotice()
        await rescheduleReminders()
    }

    /// Checks the saved key with Garmin. A rejection marks the key as rejected and notifies once.
    func testConnection() async throws {
        guard let key = try secretStore.read() else { return }
        do {
            if sampleService == nil { try await makeClient(key).verifyKey() }
            if isKeyRejected {
                isKeyRejected = false
                keyGeneration += 1
                defaults.set(false, forKey: Keys.rejected)
                await rescheduleReminders()
            }
        } catch GarminError.keyRejected {
            await markKeyRejected()
            throw GarminError.keyRejected
        }
    }

    /// Called by anything that gets `GarminError.keyRejected` from Garmin.
    func markKeyRejected() async {
        guard !isKeyRejected else { return }
        isKeyRejected = true
        keyGeneration += 1
        defaults.set(true, forKey: Keys.rejected)
        await reminders.cancelExpiryReminders()
        await reminders.notifyKeyRejected()
    }

    func setLeadTime(_ leadTime: ReminderLeadTime) async {
        guard var expiry else { return }
        expiry.leadTime = leadTime
        setExpiry(expiry)
        await rescheduleReminders()
    }

    func disconnect() async {
        try? secretStore.delete()
        hasKey = false
        isKeyRejected = false
        keyGeneration += 1
        expiry = nil
        defaults.removeObject(forKey: Keys.expiresOn)
        defaults.removeObject(forKey: Keys.rejected)
        await reminders.cancelExpiryReminders()
        await reminders.cancelRejectedNotice()
    }

    /// A client for the saved key, for Refresh and Import. `nil` without a key or while it's rejected.
    func client() -> GarminClient? {
        guard !isKeyRejected, let key = (try? secretStore.read()) ?? nil else { return nil }
        return makeClient(key)
    }

    /// Where Garmin Activities come from: the API, or generated data in sample data mode.
    func activityService() -> (any GarminActivityService)? {
        guard hasKey, !isKeyRejected else { return nil }
        return sampleService ?? client()
    }

    private func setExpiry(_ expiry: KeyExpiry) {
        self.expiry = expiry
        defaults.set(expiry.expiresOn, forKey: Keys.expiresOn)
        defaults.set(expiry.leadTime.rawValue, forKey: Keys.leadTime)
    }

    private func rescheduleReminders() async {
        await reminders.cancelExpiryReminders()
        guard let expiry, !isKeyRejected else { return }
        await reminders.scheduleExpiryReminders(at: expiry.reminderDates(now: .now), expiresOn: expiry.expiresOn)
    }
}
