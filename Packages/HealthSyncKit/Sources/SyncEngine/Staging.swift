import Foundation

/// Device-only storage for downloaded files between download and the write to Apple Health
/// (docs/adr/0004). Excluded from backups; each file is deleted once its Workout is saved.
public struct Staging: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public static var `default`: Staging {
        Staging(directory: URL.applicationSupportDirectory.appending(path: "Staging", directoryHint: .isDirectory))
    }

    private func url(forGarmin id: Int64) -> URL {
        directory.appending(path: "garmin-\(id).fit")
    }

    public func garminFIT(_ id: Int64) -> Data? {
        try? Data(contentsOf: url(forGarmin: id))
    }

    public func storeGarminFIT(_ data: Data, id: Int64) throws {
        try prepareDirectory()
        try data.write(to: url(forGarmin: id), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    public func removeGarminFIT(_ id: Int64) {
        try? FileManager.default.removeItem(at: url(forGarmin: id))
    }

    private func url(forStrava id: Int64) -> URL {
        directory.appending(path: "strava-\(id).json")
    }

    /// A Strava Activity's streams, as downloaded and read, kept until its Workout is saved.
    public func stravaStreams(_ id: Int64) -> Data? {
        try? Data(contentsOf: url(forStrava: id))
    }

    public func storeStravaStreams(_ data: Data, id: Int64) throws {
        try prepareDirectory()
        try data.write(to: url(forStrava: id), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    public func removeStravaStreams(_ id: Int64) {
        try? FileManager.default.removeItem(at: url(forStrava: id))
    }

    private func prepareDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var directory = directory
        try? directory.setResourceValues(values)
    }

    /// Everything staged, e.g. after the user cancels an Import.
    public func removeAll() {
        try? FileManager.default.removeItem(at: directory)
    }
}
