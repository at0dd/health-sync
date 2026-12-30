import Core
import FITCodec
import Foundation
import GarminClient
import HealthStore
import StravaClient
import SyncEngine
import Testing

/// Serves generated Strava streams, takes uploads, and can say access was revoked.
final class FakeStrava: StravaActivityService, @unchecked Sendable {
    private let lock = NSLock()
    var recordings: [Int64: StravaRecording] = [:]
    var revoked = false
    private(set) var downloads = 0
    /// What Strava says about each upload in turn after accepting it: processing until these run out, then ready.
    var uploadStates: [StravaUploadStatus.State] = [.processing]
    var uploadError: StravaError?
    private(set) var uploaded: [StravaUpload] = []
    private(set) var statusChecks = 0

    func upload(_ upload: StravaUpload) async throws -> StravaUploadStatus {
        try lock.withLock {
            if let uploadError { throw uploadError }
            uploaded.append(upload)
            return StravaUploadStatus(id: Int64(uploaded.count), state: uploadStates.isEmpty ? .processing : uploadStates.removeFirst())
        }
    }

    func uploadStatus(id: Int64) async throws -> StravaUploadStatus {
        lock.withLock {
            statusChecks += 1
            return StravaUploadStatus(id: id, state: uploadStates.isEmpty ? .ready(activityID: 1_000 + id) : uploadStates.removeFirst())
        }
    }

    var uploads: [StravaUpload] { lock.withLock { uploaded } }
    var checks: Int { lock.withLock { statusChecks } }

    func activities(after: Date, before: Date, page: Int, perPage: Int) async throws -> [StravaActivity] { [] }

    func recording(of activity: StravaActivity) async throws -> StravaRecording {
        try lock.withLock {
            downloads += 1
            if revoked { throw StravaError.accessRevoked }
            guard let recording = recordings[activity.id] else { throw StravaError.http(status: 404) }
            return recording
        }
    }

    var downloadCount: Int { lock.withLock { downloads } }
}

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

    @Test func timeBetweenStoppingAndSavingCountsAsPaused() {
        var activity = ride(1)
        activity.duration = 1_000
        activity.pausedDuration = 150
        let pause = DateInterval(start: activity.start + 100, duration: 50)
        let recording = FITActivity(measurements: [], route: [], pauses: [pause], stopped: activity.start + 900)
        #expect(GarminImport.pauses(activity, recording: recording) == [pause, DateInterval(start: activity.start + 900, duration: 100)])
        // Garmin's own totals agree with the file: nothing to add.
        activity.pausedDuration = 50
        #expect(GarminImport.pauses(activity, recording: recording) == [pause])
    }

    @Test func importingAndUploadingOneActivityCountsOnce() {
        var transfer = ImportQueue.Transfer(created: .now, items: [
            .init(action: .importGarmin(ride(1)), status: .imported), .init(action: .uploadStrava(UploadRequest(garmin: ride(1)))),
            .init(action: .importGarmin(ride(2)), status: .imported),
        ])
        #expect(transfer.activityCount == 2)
        // The first still has to upload.
        #expect(transfer.finishedActivityCount == 1)
        transfer.items[1].status = .imported
        #expect(transfer.finishedActivityCount == 2)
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
        #expect(state.failed.map(\.garminID) == [1])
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
        #expect(await relaunched.state.pending.map(\.garminID) == [2])
        #expect(await relaunched.run() == .finished)
        #expect(await relaunched.state.importedCount == 2)
    }

    @Test func autoSyncTransfersAreMarkedAndKeptAcrossLaunches() async throws {
        let file = URL.temporaryDirectory.appending(path: "queue-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let first = makeQueue(FakeGarmin(), InMemoryWorkoutStore(), file: file)
        await first.enqueue([.importGarmin(ride(1))], isAutoSync: true)
        await first.enqueue([.importGarmin(ride(2))])

        let relaunched = makeQueue(FakeGarmin(), InMemoryWorkoutStore(), file: file)
        #expect(await relaunched.state.transfers.map { $0.isAutoSync == true } == [true, false])
    }

    @Test func inMemoryQueueCanStartFromAnEarlierState() async {
        let first = makeQueue(FakeGarmin(), InMemoryWorkoutStore())
        await first.enqueue([ride(1)])
        let next = ImportQueue(service: FakeGarmin(), writer: InMemoryWorkoutStore(), staging: staging, fileURL: nil,
                               state: await first.state)
        #expect(await next.state.pending.map(\.garminID) == [1])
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

    @Test func eachImportIsKeptAsATransfer() async throws {
        let garmin = FakeGarmin()
        garmin.files = [1: try fit(for: ride(1)), 2: try fit(for: ride(2))]
        let queue = makeQueue(garmin, InMemoryWorkoutStore())
        await queue.enqueue([ride(1)], now: start)
        _ = await queue.run()
        await queue.enqueue([ride(2)], now: start + 60)
        #expect(await queue.state.running.map { $0.items.map(\.garminID) } == [[2]])
        _ = await queue.run()

        let history = await queue.state.history
        #expect(history.map { $0.items.map(\.garminID) } == [[2], [1]])  // newest first
        #expect(history.allSatisfy { $0.imported.count == 1 })
    }

    @Test func retriesFailedRidesInTheirTransfer() async throws {
        let garmin = FakeGarmin()
        garmin.files = [2: try fit(for: ride(2))]
        garmin.errors = [1: GarminError.http(status: 500)]
        let queue = makeQueue(garmin, InMemoryWorkoutStore())
        await queue.enqueue([ride(1), ride(2)])
        _ = await queue.run()
        let transfer = try #require(await queue.state.history.first)
        #expect(transfer.failed.map(\.garminID) == [1] && transfer.hasFailures)

        garmin.files[1] = try fit(for: ride(1))
        await queue.retry(transfer.id)
        #expect(await queue.state.queuedIDs == [1])
        #expect(await queue.run() == .finished)
        let retried = try #require(await queue.state.history.first)
        #expect(retried.id == transfer.id && retried.imported.count == 2 && !retried.hasFailures)
    }

    @Test func importingAFailedRideAgainDropsTheOldFailure() async throws {
        let garmin = FakeGarmin()
        garmin.errors = [1: GarminError.http(status: 500)]
        let queue = makeQueue(garmin, InMemoryWorkoutStore())
        await queue.enqueue([ride(1)])
        _ = await queue.run()
        #expect(await queue.state.hasFailures)

        garmin.files[1] = try fit(for: ride(1))
        await queue.enqueue([ride(1)])
        _ = await queue.run()
        let transfers = await queue.state.transfers
        #expect(transfers.count == 1 && transfers[0].imported.map(\.garminID) == [1])
    }

    @Test func removesHistoryButNotRunningTransfers() async throws {
        let garmin = FakeGarmin()
        garmin.files = [1: try fit(for: ride(1)), 2: try fit(for: ride(2))]
        let queue = makeQueue(garmin, InMemoryWorkoutStore())
        await queue.enqueue([ride(1)])
        _ = await queue.run()
        let finished = try #require(await queue.state.history.first)
        await queue.enqueue([ride(2)])
        let running = try #require(await queue.state.running.first)

        await queue.remove(running.id)
        await queue.removeHistory()
        #expect(await queue.state.transfers.map(\.id) == [running.id])
        #expect(finished.id != running.id)
    }

    @Test func oldHistoryExpiresUnlessSomethingFailed() async throws {
        let garmin = FakeGarmin()
        garmin.files = [1: try fit(for: ride(1))]
        garmin.errors = [2: GarminError.http(status: 500)]
        let queue = makeQueue(garmin, InMemoryWorkoutStore())
        await queue.enqueue([ride(1)], now: start)
        await queue.enqueue([ride(2)], now: start)
        _ = await queue.run()

        await queue.removeExpired(now: start + ImportQueue.historyLifetime + 1)
        let left = await queue.state.history
        #expect(left.count == 1 && left[0].failed.map(\.garminID) == [2])
    }

    @Test func mergeReplacesCopiesAndListsOtherAppsForCleanup() async throws {
        let garmin = FakeGarmin()
        let activity = ride(1)
        garmin.files = [1: try fit(for: activity)]
        let connectApp = SourceApp(bundleIdentifier: "com.garmin.connect.mobile", name: "Garmin Connect")
        let connect = WorkoutSummary(id: UUID(), kind: .cycling, typeName: "Cycling", start: activity.start, end: activity.end,
                                     source: connectApp, averageHeartRate: 139)
        let store = InMemoryWorkoutStore(workouts: [connect], measurements: [
            connect.id: [MeasurementSeries(kind: .heartRate, samples: [MeasurementSample(date: activity.start + 5, value: 139)])],
        ])
        // HealthSync imported it earlier too.
        try await store.save(GarminImport.newWorkout(activity, recording: FITActivity(fitData: fit(for: activity))))
        let ownImport = try #require(await store.workoutsByID.values.first { $0.source == .healthSync })

        let checklist = CleanupChecklist(fileURL: nil)
        let queue = ImportQueue(service: garmin, writer: store, staging: staging, fileURL: nil, checklist: checklist)
        let request = MergeRequest(garmin: activity, workouts: [connect, ownImport]).prefilled()
        await queue.enqueue([.merge(request)])
        #expect(await queue.state.queuedIDs == [1])
        #expect(await queue.run() == .finished)

        let all = await store.workoutsByID.values
        let merged = try #require(all.first { $0.isMerge })
        #expect(merged.syncIdentifier == "merge:garmin:1" && merged.averagePowerWatts == 200)
        #expect(all.count == 2 && all.contains { $0.id == connect.id } && !all.contains { $0.id == ownImport.id })
        #expect(await checklist.items.map(\.id) == [connect.id])
        #expect(await queue.state.history.first?.imported.first?.isMerge == true)
        #expect(staging.garminFIT(1) == nil)

        // Ticked off once the user deletes it in the Health app.
        await store.delete(connect.id)
        let otherApp = WorkoutSummary(id: UUID(), kind: .running, typeName: "Running", start: activity.start - 86_400,
                                      end: activity.start - 82_800, source: connectApp)
        await store.save(otherApp)
        #expect(await checklist.reconcile(with: store).isEmpty)
    }

    @Test func checklistKeepsItemsWhenNoOtherAppIsVisible() async {
        let gone = WorkoutSummary(id: UUID(), kind: .cycling, typeName: "Cycling", start: start, end: start + 60,
                                  source: SourceApp(bundleIdentifier: "x", name: "X"))
        let checklist = CleanupChecklist(fileURL: nil)
        await checklist.add([gone])
        // Without read access Apple Health returns only HealthSync's own Workouts.
        #expect(await checklist.reconcile(with: InMemoryWorkoutStore()).map(\.id) == [gone.id])
    }

    func stravaRide(_ id: Int64) -> (StravaActivity, StravaRecording) {
        let activity = StravaActivity(id: id, name: "Strava \(id)", sportType: "Ride", start: start + Double(id) * 86_400,
                                      duration: 600, distanceMeters: 5_000, averagePowerWatts: 190)
        let times = stride(from: 0.0, to: 600, by: 1).map { activity.start.addingTimeInterval($0) }
        let recording = StravaRecording(
            measurements: [MeasurementSeries(kind: .power, samples: times.map { MeasurementSample(date: $0, value: 190) }),
                           MeasurementSeries(kind: .altitude, samples: times.map { MeasurementSample(date: $0, value: 300) })],
            route: times.enumerated().map { RoutePoint(date: $1, latitude: 46 + Double($0) * 1e-5, longitude: 7, altitudeMeters: 300) },
            activeEnergyKilocalories: 160
        )
        return (activity, recording)
    }

    @Test func importsFromStravaAndPausesWhenAccessIsRevoked() async throws {
        let strava = FakeStrava()
        let (first, firstRecording) = stravaRide(1)
        let (second, secondRecording) = stravaRide(2)
        strava.recordings = [1: firstRecording, 2: secondRecording]
        strava.revoked = true
        let store = InMemoryWorkoutStore()
        let queue = ImportQueue(service: FakeGarmin(), strava: strava, writer: store, staging: staging, fileURL: nil)

        await queue.enqueue([.importStrava(first), .importStrava(second)])
        #expect(await queue.state.queuedStravaIDs == [1, 2])
        #expect(await queue.run() == .paused(.stravaRevoked))
        #expect(await queue.state.pending.count == 2)

        strava.revoked = false
        #expect(await queue.run() == .finished)
        let saved = try #require(await store.workoutsByID.values.first { $0.syncIdentifier == "strava:1" })
        #expect(saved.source == .healthSync && saved.averagePowerWatts == 190 && saved.activeEnergyKilocalories == 160)
        #expect(try await store.route(for: saved.id).count == 600)
        #expect(!(try await store.measurements(for: saved.id)).contains { $0.kind == .altitude })
        #expect(staging.stravaStreams(1) == nil && staging.stravaStreams(2) == nil)
        #expect(await queue.state.history.first?.imported.first?.service == .strava)
    }

    @Test func mergeCanTakePartsFromStrava() async throws {
        let strava = FakeStrava()
        let (activity, recording) = stravaRide(1)
        strava.recordings = [1: recording]
        let watch = SourceApp(bundleIdentifier: "com.apple.health.watch", name: "Apple Watch")
        let watchCopy = WorkoutSummary(id: UUID(), kind: .cycling, typeName: "Cycling", start: activity.start, end: activity.end,
                                       source: watch, averageHeartRate: 141)
        let store = InMemoryWorkoutStore(workouts: [watchCopy], measurements: [
            watchCopy.id: [MeasurementSeries(kind: .heartRate, samples: [MeasurementSample(date: activity.start + 5, value: 141)])],
        ])
        let queue = ImportQueue(service: FakeGarmin(), strava: strava, writer: store, staging: staging, fileURL: nil)
        await queue.enqueue([.merge(MergeRequest(garmin: nil, strava: activity, workouts: [watchCopy]).prefilled())])
        #expect(await queue.run() == .finished)

        let merged = try #require(await store.workoutsByID.values.first { $0.isMerge })
        // Heart rate from Apple Watch (Strava ranks last); power and the route only Strava has.
        let measurements = try await store.measurements(for: merged.id)
        #expect(measurements.first { $0.kind == .heartRate }?.samples.first?.value == 141)
        #expect(measurements.first { $0.kind == .power }?.samples.first?.value == 190)
        #expect(try await store.route(for: merged.id).count == 600)
        #expect(staging.stravaStreams(1) == nil)
    }

    // MARK: - Uploads

    func uploadQueue(_ garmin: FakeGarmin, _ strava: FakeStrava, _ store: InMemoryWorkoutStore, file: URL? = nil) -> ImportQueue {
        ImportQueue(service: garmin, strava: strava, writer: store, staging: staging, fileURL: file, uploadCheckInterval: .zero)
    }

    @Test func importsAndUploadsGarminsOriginalFile() async throws {
        let garmin = FakeGarmin()
        let activity = ride(1)
        let original = try fit(for: activity)
        garmin.files = [1: original]
        let strava = FakeStrava()
        strava.uploadStates = [.processing, .processing]
        let store = InMemoryWorkoutStore()
        let queue = uploadQueue(garmin, strava, store)

        await queue.enqueue([.importGarmin(activity), .uploadStrava(UploadRequest(garmin: activity))])
        // The Upload doesn't count as waiting to import from Garmin.
        #expect(await queue.state.queuedIDs == [1])
        #expect(await queue.state.queuedUploads == ["garmin:1"])
        #expect(await queue.run() == .finished)

        // Downloaded once, sent unchanged, with Garmin's name.
        #expect(garmin.downloadCount == 1)
        let sent = try #require(strava.uploads.first)
        #expect(strava.uploads.count == 1 && sent.fitData == original)
        #expect(sent.name == "Ride 1" && sent.externalID == "healthsync-garmin-1.fit" && !sent.isTrainer)
        #expect(strava.checks == 2)
        let item = try #require(await queue.state.history.first?.uploads.first)
        #expect(item.status == .imported && item.stravaActivityID == 1_001 && item.wasOnStrava == nil)
        #expect(staging.garminFIT(1) == nil)
    }

    @Test func uploadsAMergedWorkoutBuiltFromAppleHealth() async throws {
        let merged = WorkoutSummary(id: UUID(), kind: .cycling, typeName: "Indoor Cycling", start: start, end: start + 600, isIndoor: true,
                                    source: .healthSync, distanceMeters: 4_000, activeEnergyKilocalories: 120,
                                    syncIdentifier: "merge:garmin:5", isMerge: true)
        let times = stride(from: 0.0, to: 600, by: 1).map { start.addingTimeInterval($0) }
        let store = InMemoryWorkoutStore(workouts: [merged], measurements: [
            merged.id: [MeasurementSeries(kind: .power, samples: times.map { MeasurementSample(date: $0, value: 210) }),
                        MeasurementSeries(kind: .speed, samples: times.map { MeasurementSample(date: $0, value: 7) })],
        ])
        let garmin = FakeGarmin()
        let strava = FakeStrava()
        let queue = uploadQueue(garmin, strava, store)

        let request = UploadRequest(workout: merged, garmin: ride(5))
        #expect(!request.usesGarminFile)
        await queue.enqueue([.uploadStrava(request)])
        #expect(await queue.run() == .finished)

        #expect(garmin.downloadCount == 0)
        let sent = try #require(strava.uploads.first)
        #expect(sent.isTrainer && sent.name == "Ride 5" && sent.externalID == "healthsync-merge-garmin-5.fit")
        let file = try FITActivity(fitData: sent.fitData)
        #expect(file.measurements.first { $0.kind == .power }?.samples.count == 600)
        #expect(file.route.isEmpty)
    }

    @Test func countsAStravaDuplicateAsDoneAndReportsRejections() async throws {
        let workout = WorkoutSummary(id: UUID(), kind: .cycling, typeName: "Cycling", start: start, end: start + 60,
                                     source: .healthSync, syncIdentifier: "garmin:9")
        let other = WorkoutSummary(id: UUID(), kind: .cycling, typeName: "Cycling", start: start + 86_400, end: start + 86_460,
                                   source: .healthSync, syncIdentifier: "garmin:10")
        let samples = [MeasurementSample(date: start, value: 120), MeasurementSample(date: start + 60, value: 130)]
        let store = InMemoryWorkoutStore(workouts: [workout, other], measurements: [
            workout.id: [MeasurementSeries(kind: .heartRate, samples: samples)],
            other.id: [MeasurementSeries(kind: .heartRate, samples: samples.map { MeasurementSample(date: $0.date + 86_400, value: $0.value) })],
        ])
        let strava = FakeStrava()
        strava.uploadStates = [.duplicate(activityID: 321), .failed("The file is empty.")]
        let queue = uploadQueue(FakeGarmin(), strava, store)

        await queue.enqueue([.uploadStrava(UploadRequest(workout: workout)), .uploadStrava(UploadRequest(workout: other))])
        #expect(await queue.run() == .finished)
        let items = try #require(await queue.state.history.first?.items)
        #expect(items[0].status == .imported && items[0].wasOnStrava == true && items[0].stravaActivityID == 321)
        #expect(items[1].status == .failed(UploadError.rejected("The file is empty.").localizedDescription))
        #expect(items[1].uploadID == nil)
    }

    @Test func checksOnAnInterruptedUploadInsteadOfSendingAgain() async throws {
        let workout = WorkoutSummary(id: UUID(), kind: .cycling, typeName: "Cycling", start: start, end: start + 60,
                                     source: .healthSync, syncIdentifier: "garmin:9")
        let store = InMemoryWorkoutStore(workouts: [workout], measurements: [
            workout.id: [MeasurementSeries(kind: .heartRate, samples: [MeasurementSample(date: start, value: 120), MeasurementSample(date: start + 60, value: 130)])],
        ])
        let strava = FakeStrava()
        // Still processing after every check this run allows.
        strava.uploadStates = Array(repeating: .processing, count: ImportQueue.uploadChecks + 1)
        let file = URL.temporaryDirectory.appending(path: "queue-\(UUID().uuidString).json")
        let queue = uploadQueue(FakeGarmin(), strava, store, file: file)
        await queue.enqueue([.uploadStrava(UploadRequest(workout: workout))])
        #expect(await queue.run() == .finished)
        let failed = try #require(await queue.state.failed.first)
        #expect(failed.uploadID == 1)

        // Trying again, even after a relaunch, checks the same upload.
        let relaunched = uploadQueue(FakeGarmin(), strava, store, file: file)
        await relaunched.retry(try #require(await relaunched.state.transfers.first?.id))
        #expect(await relaunched.run() == .finished)
        #expect(strava.uploads.count == 1)
        #expect(await relaunched.state.history.first?.items.first?.stravaActivityID == 1_001)
    }

    @Test func pausesWhenStravaRefusesUploads() async throws {
        let workout = WorkoutSummary(id: UUID(), kind: .cycling, typeName: "Cycling", start: start, end: start + 60,
                                     source: .healthSync, syncIdentifier: "garmin:9")
        let store = InMemoryWorkoutStore(workouts: [workout], measurements: [
            workout.id: [MeasurementSeries(kind: .heartRate, samples: [MeasurementSample(date: start, value: 120)])],
        ])
        let strava = FakeStrava()
        strava.uploadError = .uploadNotAllowed
        let queue = uploadQueue(FakeGarmin(), strava, store)
        await queue.enqueue([.uploadStrava(UploadRequest(workout: workout))])
        #expect(await queue.run() == .paused(.stravaUploadNotAllowed))
        strava.uploadError = .rateLimited(resetsAt: nil)
        #expect(await queue.run() == .paused(.stravaRateLimited))
        #expect(await queue.state.hasPending)
    }
}
