import Core
import Foundation
import Testing

/// Generated swims only.
@Suite struct SwimDetailsTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    func length(_ offset: Double, _ seconds: Double, strokes: Int?, _ stroke: SwimDetails.Stroke = .freestyle) -> SwimDetails.Length {
        .init(times: DateInterval(start: start + offset, duration: seconds), strokes: strokes, stroke: stroke)
    }

    @Test func addsUpItsLengths() throws {
        let swim = try #require(SwimDetails(poolLengthMeters: 25, lengths: [
            length(60, 40, strokes: nil, .drill), length(0, 30, strokes: 18), length(30, 30, strokes: 20),
        ], strokes: 99))
        #expect(swim.lengths.map(\.strokes) == [18, 20, nil])
        #expect(swim.strokes == 38)
        #expect(swim.mainStroke == .freestyle)
        // The drill's strokes weren't counted, so it's left out.
        #expect(swim.averageSWOLF == 49)
        #expect(swim.clipped(from: start, to: start + 45)?.lengths.count == 2)
    }

    @Test func openWaterHasOnlyStrokes() {
        #expect(SwimDetails(poolLengthMeters: nil, strokes: 900)?.strokes == 900)
        #expect(SwimDetails(poolLengthMeters: 0, strokes: 0) == nil)
    }

    @Test func poolSizeIsInTheUnitItWasBuiltIn() {
        #expect(SwimDetails.poolSize(meters: 25) == (25, false))
        #expect(SwimDetails.poolSize(meters: 22.86) == (25, true))
        #expect(SwimDetails.poolSize(meters: 45.72) == (50, true))
        #expect(SwimDetails.poolSize(meters: 33.33) == (33.33, false))
    }

    @Test func onlySwimsKeepThem() {
        let swim = SwimDetails(poolLengthMeters: 25, lengths: [length(0, 30, strokes: 18)])
        func workout(_ kind: ActivityKind) -> NewWorkout {
            NewWorkout(kind: kind, isIndoor: true, start: start, end: start + 60, swim: swim, measurements: [], route: [], syncIdentifier: "garmin:1")
        }
        #expect(workout(.swimming).swim == swim)
        #expect(workout(.cycling).swim == nil)
    }
}
