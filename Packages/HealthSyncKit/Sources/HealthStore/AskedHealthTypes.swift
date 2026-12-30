#if canImport(HealthKit)
import Foundation
import HealthKit

/// The Apple Health data the user has already been asked about. iOS is meant to show its permission sheet only
/// for types without an answer, but it can show it again on every request, so HealthSync asks once per type.
struct AskedHealthTypes {
    static let key = "health.askedTypes"
    var defaults = UserDefaults.standard

    func includes(share: Set<HKSampleType>, read: Set<HKObjectType>) -> Bool {
        Self.names(share: share, read: read).isSubset(of: Set(defaults.stringArray(forKey: Self.key) ?? []))
    }

    func record(share: Set<HKSampleType>, read: Set<HKObjectType>) {
        let asked = Self.names(share: share, read: read).union(defaults.stringArray(forKey: Self.key) ?? [])
        defaults.set(asked.sorted(), forKey: Self.key)
    }

    /// Undoes `record`, when iOS couldn't show the sheet at all.
    func forget(share: Set<HKSampleType>, read: Set<HKObjectType>) {
        let asked = Set(defaults.stringArray(forKey: Self.key) ?? []).subtracting(Self.names(share: share, read: read))
        defaults.set(asked.sorted(), forKey: Self.key)
    }

    /// Why iOS last failed a request, to look up when the sheet misbehaves on a real iPhone.
    func note(_ error: (any Error)?) {
        defaults.set(error.map { "\(Date.now.formatted(.iso8601)) \(($0 as NSError).domain) \(($0 as NSError).code): \($0.localizedDescription)" },
                     forKey: "health.lastRequestError")
    }

    private static func names(share: Set<HKSampleType>, read: Set<HKObjectType>) -> Set<String> {
        Set(share.map { "share:\($0.identifier)" }).union(read.map { "read:\($0.identifier)" })
    }
}
#endif
