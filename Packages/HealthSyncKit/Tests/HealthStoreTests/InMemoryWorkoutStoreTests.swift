import Core
import Foundation
import HealthStore
import Testing

@Suite struct InMemoryWorkoutStoreTests {
    @Test func sampleDataIsDeterministic() {
        let first = SampleWorkouts.generate(count: 10, seed: 42)
        let second = SampleWorkouts.generate(count: 10, seed: 42)
        #expect(first.workouts == second.workouts)
        #expect(first.workouts.map(\.id) != SampleWorkouts.generate(count: 10, seed: 7).workouts.map(\.id))
    }

    @Test func pagesNewestFirstWithoutGapsOrRepeats() async throws {
        let sample = SampleWorkouts.generate(count: 25)
        let store = InMemoryWorkoutStore(sample: sample)

        var seen: [WorkoutSummary] = []
        var cursor: Date?
        repeat {
            let page = try await store.workouts(matching: .all, before: cursor, limit: 10)
            seen += page.workouts
            cursor = page.nextCursor
        } while cursor != nil

        #expect(seen.count == 25)
        #expect(Set(seen.map(\.id)).count == 25)
        #expect(seen.map(\.start) == seen.map(\.start).sorted(by: >))
    }

    @Test func appliesFilter() async throws {
        let store = InMemoryWorkoutStore(sample: .generate(count: 40))
        let page = try await store.workouts(matching: WorkoutFilter(kinds: [.cycling]), before: nil, limit: 100)
        #expect(!page.workouts.isEmpty)
        #expect(page.workouts.allSatisfy { $0.kind == .cycling })
    }

    @Test func outdoorRidesHaveRoutesAndPower() async throws {
        let sample = SampleWorkouts.generate(count: 40)
        let store = InMemoryWorkoutStore(sample: sample)
        let ride = try #require(sample.workouts.first { $0.kind == .cycling && !$0.isIndoor })

        let measurements = try await store.measurements(for: ride.id)
        #expect(Set(measurements.map(\.kind)).isSuperset(of: [.heartRate, .power, .cadence, .speed]))
        let route = try await store.route(for: ride.id)
        #expect(!route.isEmpty)
        #expect(MeasurementSeries.altitude(from: route) != nil)
    }

    @Test func notifiesOnChange() async throws {
        let store = InMemoryWorkoutStore()
        let changes = store.changes()
        // Let the listener register before saving.
        try await Task.sleep(for: .milliseconds(50))
        await store.save(SampleWorkouts.generate(count: 1).workouts[0])

        var iterator = changes.makeAsyncIterator()
        #expect(await iterator.next() != nil)
    }
}
