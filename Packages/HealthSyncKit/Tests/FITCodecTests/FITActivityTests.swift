import Core
@testable import FITCodec
import Foundation
import Testing

@Suite struct FITActivityTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    func generated(seconds: Int = 120) -> FITActivity {
        let times = (0..<seconds).map { start.addingTimeInterval(Double($0)) }
        func series(_ kind: MeasurementKind, _ value: (Int) -> Double) -> MeasurementSeries {
            MeasurementSeries(kind: kind, samples: times.enumerated().map { MeasurementSample(date: $1, value: value($0)) })
        }
        return FITActivity(
            measurements: [
                series(.heartRate) { 120 + Double($0 % 30) },
                series(.power) { 200 + Double($0 % 50) },
                series(.cadence) { 85 + Double($0 % 10) },
                series(.speed) { 8 + Double($0 % 3) * 0.5 },
            ],
            route: times.enumerated().map { index, date in
                RoutePoint(date: date, latitude: 47 + Double(index) * 0.0001, longitude: 8 - Double(index) * 0.0001, altitudeMeters: 400 + Double(index))
            }
        )
    }

    @Test func roundTripsMeasurementsAndRoute() throws {
        let original = generated()
        let data = try original.fitData(sport: .cycling, isIndoor: false)
        let read = try FITActivity(fitData: data)

        #expect(read.measurements.map(\.kind) == [.heartRate, .power, .cadence, .speed, .altitude])
        for kind in [MeasurementKind.heartRate, .power, .cadence] {
            let written = original.measurements.first { $0.kind == kind }!
            let decoded = read.measurements.first { $0.kind == kind }!
            #expect(decoded.samples == written.samples, "\(kind)")
        }
        let speed = read.measurements.first { $0.kind == .speed }!
        #expect(abs(speed.average! - original.measurements.first { $0.kind == .speed }!.average!) < 0.01)
        let altitude = read.measurements.first { $0.kind == .altitude }!
        #expect(abs(altitude.samples.last!.value - 519) < 0.5)

        #expect(read.route.count == original.route.count)
        let last = try #require(read.route.last)
        #expect(abs(last.latitude - original.route.last!.latitude) < 1e-6)
        #expect(abs(last.longitude - original.route.last!.longitude) < 1e-6)
    }

    @Test func indoorFileHasNoRoute() throws {
        var indoor = generated(seconds: 30)
        indoor.route = []
        let read = try FITActivity(fitData: try indoor.fitData(sport: .cycling, isIndoor: true))
        #expect(read.route.isEmpty)
        #expect(read.measurements.contains { $0.kind == .power })
        #expect(!read.measurements.contains { $0.kind == .altitude })
    }

    @Test func roundTripsPausesAndClimb() throws {
        var original = generated()
        original.pauses = [DateInterval(start: start + 20, duration: 10), DateInterval(start: start + 60, duration: 30)]
        let data = try original.fitData(sport: .cycling, isIndoor: false, elevationGainMeters: 250)
        let read = try FITActivity(fitData: data)
        #expect(read.pauses == original.pauses)
        #expect(read.stopped == start + 119)
        let totals = try FITActivity.sessionTotals(fitData: data)
        #expect(totals.timerTime == 79 && totals.ascent == 250)
    }

    @Test func roundTripsLaps() throws {
        var original = generated()
        let laps = [DateInterval(start: start, duration: 60), DateInterval(start: start + 60, duration: 59)]
        original.laps = laps
        #expect(try FITActivity(fitData: original.fitData(sport: .running, isIndoor: false)).laps == laps)
    }

    @Test func roundTripsAPoolSwim() throws {
        var original = generated()
        original.route = []
        let laps = [DateInterval(start: start, duration: 70), DateInterval(start: start + 70, duration: 49)]
        original.laps = laps
        // A rest between the second and third lengths.
        original.swim = SwimDetails(poolLengthMeters: 22.86, lengths: [
            .init(times: DateInterval(start: start, duration: 30), strokes: 18, stroke: .freestyle),
            .init(times: DateInterval(start: start + 30, duration: 31), strokes: 20, stroke: .butterfly),
            .init(times: DateInterval(start: start + 70, duration: 40), stroke: .drill),
        ])
        let data = try original.fitData(sport: .swimming, isIndoor: true)
        let read = try FITActivity(fitData: data)
        #expect(read.swim == original.swim)
        #expect(read.laps == laps)
        let totals = try FITActivity.sessionTotals(fitData: data)
        #expect(totals.sport == 5 && totals.subSport == 17)
    }

    @Test func roundTripsOpenWaterStrokes() throws {
        var original = generated()
        original.swim = SwimDetails(poolLengthMeters: nil, strokes: 640)
        #expect(try FITActivity(fitData: original.fitData(sport: .swimming, isIndoor: false)).swim == original.swim)
        // Other sports' cycles aren't strokes.
        #expect(try FITActivity(fitData: original.fitData(sport: .cycling, isIndoor: false)).swim == nil)
    }

    @Test func stepCadenceIsStoredPerFootAndReadForBoth() throws {
        let steps = MeasurementSeries(kind: .cadence, samples: [171, 172].enumerated().map {
            MeasurementSample(date: start + Double($0), value: $1)
        })
        let read = try FITActivity(fitData: FITActivity(measurements: [steps], route: []).fitData(sport: .running, isIndoor: false))
        #expect(read.measurements.first?.samples.map(\.value) == [171, 172])
    }

    @Test func fileNamesItsSport() throws {
        // FIT's own numbers for sport and sub-sport, which Strava reads the Activity's type from.
        let expected: [(ActivityKind, Bool, UInt8, UInt8)] = [
            (.cycling, false, 2, 7), (.running, false, 1, 0), (.running, true, 1, 1), (.hiking, false, 17, 0),
            (.strength, true, 10, 20), (.yoga, true, 10, 43), (.hiit, true, 62, 70),
            (.elliptical, true, 4, 15), (.stairClimbing, true, 4, 16), (.pilates, true, 10, 44), (.crossCountrySkiing, false, 12, 0),
            (.downhillSkiing, false, 13, 38), (.snowboarding, false, 14, 0), (.tennis, false, 8, 0), (.pickleball, false, 64, 84),
            (.golf, false, 25, 0), (.climbing, true, 31, 68), (.climbing, false, 31, 0), (.soccer, false, 7, 0), (.other, false, 0, 0),
        ]
        for (kind, isIndoor, sport, subSport) in expected {
            let totals = try FITActivity.sessionTotals(fitData: try generated(seconds: 5).fitData(sport: kind, isIndoor: isIndoor))
            #expect(totals.sport == sport && totals.subSport == subSport, "\(kind)")
        }
    }

    @Test func writesTotalsAndRunningDistanceForStrava() throws {
        let data = try generated().fitData(sport: .cycling, isIndoor: false, distanceMeters: 1_500, activeEnergyKilocalories: 42.4)
        let totals = try FITActivity.sessionTotals(fitData: data)
        #expect(totals.distance == 1_500)
        #expect(totals.calories == 42)
        #expect(totals.laps == 1)
        #expect(!totals.isIndoor)
        // The running distance is scaled to Apple Health's total.
        #expect(abs((totals.recordDistance ?? 0) - 1_500) < 1)
    }

    @Test func runningDistanceFollowsTheRouteWithoutSpeed() throws {
        var ride = generated(seconds: 11)
        ride.measurements.removeAll { $0.kind == .speed }
        let distances = ride.runningDistance(total: nil)
        // 10 steps of 0.0001° north and west at 47°N: about 13.5 m each.
        #expect(distances.count == 11)
        #expect(abs(distances.last!.meters - 135) < 5)
        let totals = try FITActivity.sessionTotals(fitData: try ride.fitData(sport: .cycling, isIndoor: false))
        #expect(abs((totals.distance ?? 0) - distances.last!.meters) < 0.1)
    }

    @Test func indoorFileIsMarkedIndoor() throws {
        var indoor = generated(seconds: 30)
        indoor.route = []
        let totals = try FITActivity.sessionTotals(fitData: try indoor.fitData(sport: .cycling, isIndoor: true, distanceMeters: 250))
        #expect(totals.isIndoor)
        #expect(totals.distance == 250)
    }

    @Test func rejectsOtherFiles() {
        #expect(throws: FITActivity.ReadError.notFIT) { try FITActivity(fitData: Data("not a fit file".utf8)) }
    }
}
