import Core
import Foundation

extension GarminActivity: IndexedActivity {}

/// Garmin Activity Summaries behind the Activities list.
public typealias GarminSummaryIndex = SummaryIndex<GarminActivity>

extension SummaryIndex where Item == GarminActivity {
    static var pageSize: Int { 100 }

    public init(
        service: any GarminActivityService,
        fileURL: URL?,
        calendar: Calendar = .current,
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.init(fileURL: fileURL, calendar: calendar, now: now) { from, to in
            try await service.allActivities(from: from, to: to, pageSize: Self.pageSize)
        }
    }

    /// The index's file in Application Support, created on first save.
    public static var defaultFileURL: URL {
        URL.applicationSupportDirectory.appending(path: "GarminSummaryIndex.json")
    }
}
