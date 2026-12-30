import Core
import Foundation
import Testing

@Suite struct LapsTests {
    @Test func figuresCoverEachLapWithoutItsPauses() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let heartRate = MeasurementSeries(kind: .heartRate, samples: [(0.0, 100.0), (30, 120), (60, 160), (90, 180)].map {
            MeasurementSample(date: start + $0.0, value: $0.1)
        })
        let laps = [DateInterval(start: start, duration: 60), DateInterval(start: start + 60, duration: 60)]
        let summaries = Laps.summaries(laps, pauses: [DateInterval(start: start + 50, duration: 20)], measurements: [heartRate])
        #expect(summaries.map(\.id) == [1, 2])
        // The pause spans both laps.
        #expect(summaries.map(\.duration) == [50, 50])
        // The reading at 60 seconds belongs to the second lap.
        #expect(summaries.map(\.averageHeartRate) == [110, 170])
        #expect(summaries.allSatisfy { $0.averageSpeed == nil })
    }
}
