import Core
import Foundation
@testable import GarminClient
import Testing

/// Serves activities from a fixed list, filtering by day like Garmin does, and records each request.
final class FakeActivityService: GarminActivityService, @unchecked Sendable {
    private let lock = NSLock()
    var all: [GarminActivity]
    private(set) var requests: [(from: Date, to: Date, start: Int)] = []
    let calendar: Calendar

    init(_ all: [GarminActivity], calendar: Calendar) {
        self.all = all
        self.calendar = calendar
    }

    func activities(from: Date, to: Date, start: Int, limit: Int) async throws -> [GarminActivity] {
        lock.withLock {
            requests.append((from, to, start))
            let lower = calendar.startOfDay(for: from)
            let upper = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: to))!
            let matching = all.filter { $0.start >= lower && $0.start < upper }.sorted { $0.start > $1.start }
            return Array(matching.dropFirst(start).prefix(limit))
        }
    }

    func downloadFIT(activityID: Int64) async throws -> Data { Data() }
}

@Suite struct GarminSummaryIndexTests {
    var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Chicago")!
        return calendar
    }()
    var now: Date { calendar.date(from: DateComponents(year: 2027, month: 6, day: 15, hour: 12))! }

    func ride(_ id: Int64, daysAgo: Int) -> GarminActivity {
        GarminActivity(id: id, name: "Ride \(id)", typeKey: "road_biking", start: now.addingTimeInterval(-Double(daysAgo) * 86_400), duration: 3_600)
    }

    func makeIndex(_ service: FakeActivityService, file: URL? = nil, now: Date? = nil) -> GarminSummaryIndex {
        let fixed = now ?? self.now
        return GarminSummaryIndex(service: service, fileURL: file, calendar: calendar, now: { fixed })
    }

    @Test func refreshingDaysPicksUpChangesOlderThanTheNewest() async throws {
        let service = FakeActivityService([ride(1, daysAgo: 1), ride(2, daysAgo: 10)], calendar: calendar)
        let index = makeIndex(service)
        try await index.refresh()
        // Uploaded to a day a normal Refresh doesn't look at again; another ride that day was deleted.
        service.all = [ride(1, daysAgo: 1), ride(3, daysAgo: 10)]
        #expect(try await index.refresh().activities.map(\.id) == [1, 2])
        let refreshed = try await index.refresh(days: [ride(3, daysAgo: 10).start])
        #expect(refreshed.activities.map(\.id) == [1, 3])
    }

    @Test func firstRefreshCoversNinetyDays() async throws {
        let service = FakeActivityService([ride(1, daysAgo: 1), ride(2, daysAgo: 89), ride(3, daysAgo: 91)], calendar: calendar)
        let snapshot = try await makeIndex(service).refresh()
        #expect(snapshot.activities.map(\.id) == [1, 2])
        #expect(snapshot.coveredFrom == calendar.date(byAdding: .day, value: -90, to: calendar.startOfDay(for: now)))
    }

    @Test func pagesThroughLongLists() async throws {
        let rides = (0..<250).map { ride(Int64($0), daysAgo: $0 % 80) }
        let service = FakeActivityService(rides, calendar: calendar)
        let snapshot = try await makeIndex(service).refresh()
        #expect(snapshot.activities.count == 250)
        #expect(service.requests.map(\.start) == [0, 100, 200])
    }

    @Test func laterRefreshFetchesFromNewestAndDropsDeleted() async throws {
        let service = FakeActivityService([ride(1, daysAgo: 1), ride(2, daysAgo: 30)], calendar: calendar)
        let index = makeIndex(service)
        try await index.refresh()
        service.all = [ride(2, daysAgo: 30), ride(3, daysAgo: 0)]  // 1 deleted on Garmin, 3 is new
        let snapshot = try await index.refresh()
        #expect(snapshot.activities.map(\.id) == [3, 2])
        // Only the days since the newest known Activity (minus the overlap) were asked for.
        let last = try #require(service.requests.last)
        #expect(last.from == calendar.date(byAdding: .day, value: -2, to: calendar.startOfDay(for: ride(1, daysAgo: 1).start)))
    }

    @Test func loadOlderStopsAtFirstWindowWithActivities() async throws {
        let service = FakeActivityService([ride(1, daysAgo: 10), ride(2, daysAgo: 400)], calendar: calendar)
        let index = makeIndex(service)
        try await index.refresh()
        let snapshot = try await index.loadOlder()
        // 90 days back was empty, then a year found ride 2.
        #expect(snapshot.activities.map(\.id) == [1, 2])
        #expect(!snapshot.reachedEnd)
        #expect(service.requests.count == 3)
    }

    @Test func twoEmptyYearsMeanTheEnd() async throws {
        let service = FakeActivityService([ride(1, daysAgo: 10)], calendar: calendar)
        let index = makeIndex(service)
        try await index.refresh()
        let snapshot = try await index.loadOlder()
        #expect(snapshot.reachedEnd)
        try await index.loadOlder()
        #expect(service.requests.count == 4)  // refresh + 90 days + two years, then nothing more
    }

    @Test func persistsBetweenLaunchesAndClears() async throws {
        let file = URL.temporaryDirectory.appending(path: "index-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let service = FakeActivityService([ride(1, daysAgo: 1)], calendar: calendar)
        try await makeIndex(service, file: file).refresh()

        let reopened = makeIndex(service, file: file)
        #expect(await reopened.snapshot.activities.map(\.id) == [1])
        try await reopened.clear()
        #expect(await reopened.snapshot == .init())
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }
}
