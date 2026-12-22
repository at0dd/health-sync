import Foundation
import Security

/// Somewhere to keep a secret such as the Garmin API key or Strava tokens.
public protocol SecretStore: Sendable {
    func read() throws -> String?
    func write(_ secret: String) throws
    func delete() throws
}

/// Keeps one secret in the Keychain. It stays readable after the first unlock following
/// a restart, so background work (M4) can use it while the phone is locked.
public struct KeychainSecretStore: SecretStore {
    public let service: String
    public let account: String

    public static let garminAPIKey = KeychainSecretStore(service: "io.atodd.healthsync.garmin", account: "personal-api-key")
    public static let stravaCredentials = KeychainSecretStore(service: "io.atodd.healthsync.strava", account: "api-app")
    public static let stravaToken = KeychainSecretStore(service: "io.atodd.healthsync.strava", account: "token")

    public init(service: String, account: String) {
        self.service = service
        self.account = account
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    public func read() throws -> String? {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw KeychainError(status: status) }
        return String(decoding: data, as: UTF8.self)
    }

    public func write(_ secret: String) throws {
        let data = Data(secret.utf8)
        let update: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        var status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(update) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    public func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }
}

public struct KeychainError: Error, Sendable, CustomStringConvertible {
    public var status: OSStatus
    public var description: String {
        (SecCopyErrorMessageString(status, nil) as String?) ?? "Keychain error \(status)"
    }
}

/// A `SecretStore` in memory, for tests and previews.
public final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var secret: String?

    public init(_ secret: String? = nil) { self.secret = secret }

    public func read() throws -> String? { lock.withLock { secret } }
    public func write(_ secret: String) throws { lock.withLock { self.secret = secret } }
    public func delete() throws { lock.withLock { secret = nil } }
}
