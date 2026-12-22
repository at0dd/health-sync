import Core
import Foundation

/// The device-only list of Garmin Activity Summaries behind the Activities list, filled by Refresh.
/// It can always be rebuilt from Garmin, so it is excluded from backups (docs/design.md › Storage).
///
/// It covers a span of time ending now: the first Refresh fetches the last 90 days, each Refresh
/// after that fetches what's new, and `loadOlder()` extends the span backwards as the user scrolls.
public actor GarminSummaryIndex {
    public struct Snapshot: Codable, Sendable, Equatable {
        /// Newest first.
        public var activities: [GarminActivity] = []
        /// The start of the span fetched so far; `nil` before the first Refresh.
        public var coveredFrom: Date?
        /// True once there's nothing older left on Garmin.
        public var reachedEnd = false

        public init(activities: [GarminActivity] = [], coveredFrom: Date? = nil, reachedEnd: Bool = false) {
            self.activities = activities
            self.coveredFrom = coveredFrom
            self.reachedEnd = reachedEnd
        }
    }

    public static let initialDays = 90
    /// Each scroll back fetches this many days, or a year once a window comes back empty.
    public static let olderDays = 90
    public static let emptyGapDays = 365
    /// Two empty years in a row means there's nothing older.
    static let emptyWindowsBeforeEnd = 2
    static let pageSize = 100
    /// A new Refresh looks back this far past the newest Activity, to catch late uploads and edits.
    static let overlapDays = 2

    public private(set) var snapshot: Snapshot
    private let service: any GarminActivityService
    private let fileURL: URL?
    private let calendar: Calendar
    private let now: @Sendable () -> Date

    /// - Parameter fileURL: Where to keep the index between launches, or `nil` to keep it in memory only.
    public init(
        service: any GarminActivityService,
        fileURL: URL?,
        calendar: Calendar = .current,
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.service = service
        self.fileURL = fileURL
        self.calendar = calendar
        self.now = now
        snapshot = fileURL
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode(Snapshot.self, from: $0) } ?? Snapshot()
    }

    /// The index's file in Application Support, created on first save.
    public static var defaultFileURL: URL {
        URL.applicationSupportDirectory.appending(path: "GarminSummaryIndex.json")
    }

    /// Fetches Activities that are new since the last Refresh (or the last 90 days, the first time).
    /// Activities deleted on Garmin within that span disappear from the index too.
    @discardableResult
    public func refresh() async throws -> Snapshot {
        let today = calendar.startOfDay(for: now())
        let from: Date
        if let newest = snapshot.activities.first?.start {
            from = calendar.date(byAdding: .day, value: -Self.overlapDays, to: calendar.startOfDay(for: newest))!
        } else if let coveredFrom = snapshot.coveredFrom {
            from = coveredFrom
        } else {
            from = calendar.date(byAdding: .day, value: -Self.initialDays, to: today)!
        }
        let fetched = try await fetch(from: from, to: today)
        var updated = snapshot
        updated.activities = merge(fetched, replacing: from..<calendar.date(byAdding: .day, value: 1, to: today)!)
        updated.coveredFrom = min(updated.coveredFrom ?? from, from)
        try save(updated)
        return updated
    }

    /// Extends the index further into the past, until it finds at least one older Activity
    /// or decides there are none.
    @discardableResult
    public func loadOlder() async throws -> Snapshot {
        var updated = snapshot
        guard !updated.reachedEnd else { return updated }
        guard let coveredFrom = updated.coveredFrom else { return try await refresh() }

        var end = coveredFrom
        var emptyWindows = 0
        var days = Self.olderDays
        while true {
            let start = calendar.date(byAdding: .day, value: -days, to: end)!
            // The window's last day is the day before `end`, which is already covered.
            let lastDay = calendar.date(byAdding: .day, value: -1, to: end)!
            let fetched = try await fetch(from: start, to: lastDay)
            updated.activities = merge(fetched, into: updated.activities)
            updated.coveredFrom = start
            if !fetched.isEmpty { break }
            emptyWindows += days >= Self.emptyGapDays ? 1 : 0
            if emptyWindows >= Self.emptyWindowsBeforeEnd {
                updated.reachedEnd = true
                break
            }
            days = Self.emptyGapDays
            end = start
        }
        try save(updated)
        return updated
    }

    /// Forgets everything, e.g. when the user disconnects Garmin.
    public func clear() throws {
        snapshot = Snapshot()
        if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
    }

    /// Every page of Activities on the days `from` through `to`.
    private func fetch(from: Date, to: Date) async throws -> [GarminActivity] {
        var all: [GarminActivity] = []
        while true {
            let page = try await service.activities(from: from, to: to, start: all.count, limit: Self.pageSize)
            all += page
            if page.count < Self.pageSize { return all }
        }
    }

    /// Replaces everything that started in `span` with `fetched`, so deleted Activities go away.
    private func merge(_ fetched: [GarminActivity], replacing span: Range<Date>) -> [GarminActivity] {
        merge(fetched, into: snapshot.activities.filter { !span.contains($0.start) })
    }

    private func merge(_ fetched: [GarminActivity], into existing: [GarminActivity]) -> [GarminActivity] {
        var byID = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        for activity in fetched { byID[activity.id] = activity }
        return byID.values.sorted { ($0.start, $0.id) > ($1.start, $1.id) }
    }

    private func save(_ updated: Snapshot) throws {
        snapshot = updated
        guard var fileURL else { return }
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(updated).write(to: fileURL, options: .atomic)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? fileURL.setResourceValues(values)
    }
}
