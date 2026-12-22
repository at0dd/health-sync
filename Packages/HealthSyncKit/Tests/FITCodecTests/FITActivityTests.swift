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

    @Test func rejectsOtherFiles() {
        #expect(throws: FITActivity.ReadError.notFIT) { try FITActivity(fitData: Data("not a fit file".utf8)) }
    }
}
