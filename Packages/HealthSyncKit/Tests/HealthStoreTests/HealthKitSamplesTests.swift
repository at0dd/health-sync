#if canImport(HealthKit)
import Core
import Foundation
import HealthKit
@testable import HealthStore
import Testing

/// Which Apple Health types each activity type's data is saved as.
@Suite struct HealthKitSamplesTests {
    func sampleTypes(_ kind: ActivityKind) -> Set<HKSampleType> {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let workout = NewWorkout(
            kind: kind, isIndoor: false, start: start, end: start + 60, distanceMeters: 100, activeEnergyKilocalories: 10,
            measurements: MeasurementKind.allCases.map { MeasurementSeries(kind: $0, samples: [MeasurementSample(date: start, value: 3)]) },
            route: [], syncIdentifier: "garmin:1"
        )
        return Set(HealthKitWorkoutStore.samples(for: workout).map(\.sampleType))
    }

    @Test func eachSportUsesItsOwnTypes() {
        let shared: Set<HKSampleType> = [HKQuantityType(.heartRate), HKQuantityType(.activeEnergyBurned)]
        #expect(sampleTypes(.cycling) == shared.union([
            HKQuantityType(.cyclingPower), HKQuantityType(.cyclingCadence), HKQuantityType(.cyclingSpeed), HKQuantityType(.distanceCycling),
        ]))
        #expect(sampleTypes(.running) == shared.union([
            HKQuantityType(.runningPower), HKQuantityType(.runningSpeed), HKQuantityType(.distanceWalkingRunning),
        ]))
        #expect(sampleTypes(.hiking) == shared.union([HKQuantityType(.walkingSpeed), HKQuantityType(.distanceWalkingRunning)]))
        #expect(sampleTypes(.paddling) == shared.union([HKQuantityType(.paddleSportsSpeed), HKQuantityType(.distancePaddleSports)]))
        #expect(sampleTypes(.yoga) == shared)
        #expect(sampleTypes(.hiit) == shared)
        #expect(sampleTypes(.crossCountrySkiing) == shared.union([HKQuantityType(.crossCountrySkiingSpeed), HKQuantityType(.distanceCrossCountrySkiing)]))
        #expect(sampleTypes(.snowboarding) == shared.union([HKQuantityType(.distanceDownhillSnowSports)]))
        #expect(sampleTypes(.golf) == shared.union([HKQuantityType(.distanceWalkingRunning)]))
        #expect(sampleTypes(.climbing) == shared)
    }

    @Test func pausesRoundTripThroughEvents() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        // The second lasts to the end, so it has no resume; anything after the end is cut off.
        let workout = NewWorkout(kind: .running, isIndoor: false, start: start, end: start + 100,
                                 pauses: [DateInterval(start: start + 10, duration: 20), DateInterval(start: start + 90, duration: 60)],
                                 measurements: [], route: [], syncIdentifier: "garmin:1")
        let events = HealthKitWorkoutStore.events(for: workout)
        #expect(events.map(\.type) == [.pause, .resume, .pause])
        #expect(HealthKitWorkoutStore.pauses(events: events, end: workout.end) == workout.pauses)
    }

    @Test func lapsRoundTripThroughEvents() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func workout(_ laps: [DateInterval]) -> NewWorkout {
            NewWorkout(kind: .running, isIndoor: false, start: start, end: start + 100,
                       pauses: [DateInterval(start: start + 10, duration: 20)], laps: laps,
                       measurements: [], route: [], syncIdentifier: "garmin:1")
        }
        let laps = [DateInterval(start: start, duration: 50), DateInterval(start: start + 50, duration: 50)]
        let events = HealthKitWorkoutStore.events(for: workout(laps))
        #expect(events.map(\.type) == [.lap, .pause, .resume, .lap])
        #expect(HealthKitWorkoutStore.laps(events: events, from: start, to: start + 100) == laps)
        // A single lap is the whole Workout, so it says nothing.
        #expect(workout([DateInterval(start: start, duration: 100)]).laps.isEmpty)
    }

    @Test func poolSwimsRoundTrip() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let swim = SwimDetails(poolLengthMeters: 25, lengths: [
            .init(times: DateInterval(start: start, duration: 30), strokes: 18, stroke: .freestyle),
            .init(times: DateInterval(start: start + 30, duration: 30), strokes: 21, stroke: .backstroke),
            .init(times: DateInterval(start: start + 70, duration: 30)),
        ])
        let laps = [DateInterval(start: start, duration: 70), DateInterval(start: start + 70, duration: 30)]
        let workout = NewWorkout(kind: .swimming, isIndoor: true, start: start, end: start + 100, laps: laps, swim: swim,
                                 measurements: [], route: [], syncIdentifier: "garmin:1")
        let events = HealthKitWorkoutStore.events(for: workout)
        let strokes = HealthKitWorkoutStore.samples(for: workout).compactMap { $0 as? HKQuantitySample }
        #expect(strokes.count == 2)
        #expect(HealthKitWorkoutStore.swim(events: events, strokes: strokes, poolLengthMeters: 25) == swim)
        #expect(HealthKitWorkoutStore.laps(events: events, from: start, to: start + 100, isPoolSwim: true) == laps)
    }

    @Test func openWaterStrokesAreOneTotal() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let swim = SwimDetails(poolLengthMeters: nil, strokes: 640)
        let workout = NewWorkout(kind: .swimming, isIndoor: false, start: start, end: start + 100, swim: swim,
                                 measurements: [], route: [], syncIdentifier: "garmin:1")
        let strokes = HealthKitWorkoutStore.samples(for: workout).compactMap { $0 as? HKQuantitySample }
        #expect(strokes.count == 1)
        #expect(HealthKitWorkoutStore.swim(events: [], strokes: strokes, poolLengthMeters: nil) == swim)
        #expect(HealthKitWorkoutStore.writeTypes.contains(HKQuantityType(.swimmingStrokeCount)))
    }

    @Test func asksAgainOnlyForNewTypes() throws {
        let suite = "AskedHealthTypesTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let asked = AskedHealthTypes(defaults: defaults)
        let heartRate = HKQuantityType(.heartRate), power = HKQuantityType(.runningPower)
        #expect(!asked.includes(share: [heartRate], read: []))
        asked.record(share: [heartRate], read: [heartRate])
        #expect(asked.includes(share: [heartRate], read: [heartRate]))
        // Being asked to read something isn't being asked to save it.
        asked.record(share: [], read: [power])
        #expect(!asked.includes(share: [heartRate, power], read: []))
        #expect(asked.includes(share: [heartRate], read: [heartRate, power]))
        asked.forget(share: [], read: [power])
        #expect(asked.includes(share: [heartRate], read: [heartRate]) && !asked.includes(share: [], read: [power]))
    }

    @Test func everyImportableTypeCanBeSavedAndAskedFor() {
        for kind in ActivityKind.allCases where kind.isImportable {
            #expect(ActivityTypeMapping.activityTypes(for: kind).first.map(ActivityTypeMapping.kind(for:)) == kind)
            #expect(sampleTypes(kind).isSubset(of: HealthKitWorkoutStore.writeTypes))
        }
    }
}
#endif
