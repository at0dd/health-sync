import Core
import FITCodec
import Foundation
import GarminClient
import HealthStore
import SyncEngine
import Testing

/// Serves generated FIT files and can be told to fail.
final class FakeGarmin: GarminActivityService, @unchecked Sendable {
    private let lock = NSLock()
    var files: [Int64: Data] = [:]
    var errors: [Int64: Error] = [:]
    private(set) var downloads: [Int64] = []

    func activities(from: Date, to: Date, start: Int, limit: Int) async throws -> [GarminActivity] { [] }

    func downloadFIT(activityID: Int64) async throws -> Data {
        try lock.withLock {
            downloads.append(activityID)
            if let error = errors.removeValue(forKey: activityID) { throw error }
            guard let data = files[activityID] else { throw GarminError.http(status: 404) }
            return data
        }
    }

    var downloadCount: Int { lock.withLock { downloads.count } }
}

@Suite struct ImportQueueTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let staging = Staging(directory: URL.temporaryDirectory.appending(path: "staging-\(UUID().uuidString)"))

    func ride(_ id: Int64, indoor: Bool = false) -> GarminActivity {
        GarminActivity(id: id, name: "Ride \(id)", typeKey: indoor ? "indoor_cycling" : "road_biking",
                       start: start + Double(id) * 86_400, duration: 600, distanceMeters: 5_000, activeEnergyKilocalories: 150)
    }

    func fit(for activity: GarminActivity) throws -> Data {
        let times = stride(from: 0.0, to: 600, by: 1).map { activity.start.addingTimeInterval($0) }
        let power = MeasurementSeries(kind: .power, samples: times.map { MeasurementSample(date: $0, value: 200) })
        let heartRate = MeasurementSeries(kind: .heartRate, samples: times.map { MeasurementSample(date: $0, value: 140) })
        let route = times.enumerated().map { RoutePoint(date: $1, latitude: 47 + Double($0) * 1e-5, longitude: 8, altitudeMeters: 400) }
        return try FITActivity(measurements: [power, heartRate], route: route).fitData(sport: .cycling, isIndoor: activity.isIndoor)
    }

    func makeQueue(_ garmin: FakeGarmin, _ store: InMemoryWorkoutStore, file: URL? = nil) -> ImportQueue {
        ImportQueue(service: garmin, writer: store, staging: staging, fileURL: file)
    }

    @Test func importsIntoAppleHealthAndCleansUpStaging() async throws {
        let garmin = FakeGarmin()
        let outdoor = ride(1), indoor = ride(2, indoor: true)
        garmin.files = [1: try fit(for: outdoor), 2: try fit(for: indoor)]
        let store = InMemoryWorkoutStore()
        let queue = makeQueue(garmin, store)

        await queue.enqueue([outdoor, indoor])
        #expect(await queue.run() == .finished)

        let saved = try await store.workouts(matching: .all, before: nil, limit: 10).workouts
        #expect(saved.count == 2)
        let savedOutdoor = try #require(saved.first { $0.syncIdentifier == "garmin:1" })
        #expect(savedOutdoor.source == .healthSync && savedOutdoor.start == outdoor.start && savedOutdoor.end == outdoor.end)
        #expect(savedOutdoor.averagePowerWatts == 200 && savedOutdoor.distanceMeters == 5_000)
        let route = try await store.route(for: savedOutdoor.id)
        #expect(route.count == 600)
        let savedIndoor = try #require(saved.first { $0.syncIdentifier == "garmin:2" })
        let indoorRoute = try await store.route(for: savedIndoor.id)
        #expect(savedIndoor.isIndoor && indoorRoute.isEmpty)
        // Elevation stays in the route, not saved as a Measurement.
        let measurements = try await store.measurements(for: savedOutdoor.id)
        #expect(!measurements.contains { $0.kind == .altitude })

        #expect(await queue.state.importedCount == 2)
        #expect(staging.garminFIT(1) == nil && staging.garminFIT(2) == nil)
    }

    @Test func pausesWhenHealthIsLockedAndResumesWithoutDownloadingAgain() async throws {
        let garmin = FakeGarmin()
        garmin.files = [1: try fit(for: ride(1))]
        let store = InMemoryWorkoutStore()
        await store.failNextSaves(with: [.healthLocked])
        let queue = makeQueue(garmin, store)
        await queue.enqueue([ride(1)])

        #expect(await queue.run() == .paused(.healthLocked))
        #expect(staging.garminFIT(1) != nil)
        #expect(await queue.state.hasPending)

        #expect(await queue.run() == .finished)
        #expect(garmin.downloadCount == 1)
        #expect(await queue.state.importedCount == 1)
    }

    @Test func pausesOnRejectedKeyOrRateLimit() async throws {
        let garmin = FakeGarmin()
        garmin.errors = [1: GarminError.keyRejected]
        let queue = makeQueue(garmin, InMemoryWorkoutStore())
        await queue.enqueue([ride(1)])
        #expect(await queue.run() == .paused(.keyRejected))

        garmin.errors = [1: GarminError.rateLimited(retryAfter: nil)]
        #expect(await queue.run() == .paused(.rateLimited))
        #expect(await queue.state.hasPending)
    }

    @Test func pausesWithoutPermission() async throws {
        let garmin = FakeGarmin()
        garmin.files = [1: try fit(for: ride(1))]
        let store = InMemoryWorkoutStore()
        await store.setAllowsWriting(false)
        let queue = makeQueue(garmin, store)
        await queue.enqueue([ride(1)])
        #expect(await queue.run() == .paused(.notAuthorized))
    }

    @Test func oneBadActivityDoesNotStopTheRest() async throws {
        let garmin = FakeGarmin()
        garmin.files = [1: Data("not a fit file".utf8), 2: try fit(for: ride(2))]
        let queue = makeQueue(garmin, InMemoryWorkoutStore())
        await queue.enqueue([ride(1), ride(2)])
        #expect(await queue.run() == .finished)
        let state = await queue.state
        #expect(state.failed.map(\.id) == [1])
        #expect(state.importedCount == 1)
        #expect(staging.garminFIT(1) == nil)
    }

    @Test func resumesAfterRelaunch() async throws {
        let file = URL.temporaryDirectory.appending(path: "queue-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let garmin = FakeGarmin()
        garmin.files = [1: try fit(for: ride(1)), 2: try fit(for: ride(2))]
        garmin.errors = [2: GarminError.rateLimited(retryAfter: nil)]
        let store = InMemoryWorkoutStore()
        #expect(await makeQueue(garmin, store, file: file).run() == .finished)  // empty queue

        let first = makeQueue(garmin, store, file: file)
        await first.enqueue([ride(1), ride(2)])
        #expect(await first.run() == .paused(.rateLimited))

        let relaunched = makeQueue(garmin, store, file: file)
        #expect(await relaunched.state.pending.map(\.id) == [2])
        #expect(await relaunched.run() == .finished)
        #expect(await relaunched.state.importedCount == 2)
    }

    @Test func cancelDropsPendingAndTheirFiles() async throws {
        let garmin = FakeGarmin()
        let queue = makeQueue(garmin, InMemoryWorkoutStore())
        try staging.storeGarminFIT(Data([1]), id: 1)
        await queue.enqueue([ride(1), ride(2)])
        await queue.cancelPending()
        #expect(await queue.state.items.isEmpty)
        #expect(staging.garminFIT(1) == nil)
    }
}
