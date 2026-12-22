import Core
import Foundation

/// Strava Activity Summaries behind the Activities list.
public typealias StravaSummaryIndex = SummaryIndex<StravaActivity>

extension SummaryIndex where Item == StravaActivity {
    public init(
        service: any StravaActivityService,
        fileURL: URL?,
        calendar: Calendar = .current,
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.init(fileURL: fileURL, calendar: calendar, now: now) { from, to in
            try await service.allActivities(from: from, to: to, calendar: calendar)
        }
    }

    /// The index's file in Application Support, created on first save.
    public static var defaultFileURL: URL {
        URL.applicationSupportDirectory.appending(path: "StravaSummaryIndex.json")
    }
}
