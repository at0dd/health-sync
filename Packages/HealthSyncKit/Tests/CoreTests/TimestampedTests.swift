import Core
import Foundation
import Testing

@Suite struct TimestampedTests {
    let t0 = Date(timeIntervalSinceReferenceDate: 0)

    func route(_ count: Int) -> [RoutePoint] {
        (0..<count).map { RoutePoint(date: t0.addingTimeInterval(Double($0)), latitude: Double($0), longitude: 0, altitudeMeters: Double($0) * 2) }
    }

    @Test func nearestRoutePoint() {
        let points = route(100)
        #expect(points.nearest(to: t0.addingTimeInterval(41.4))?.latitude == 41)
        #expect(points.nearest(to: t0.addingTimeInterval(-10))?.latitude == 0)
        #expect(points.nearest(to: t0.addingTimeInterval(500))?.latitude == 99)
        #expect([RoutePoint]().nearest(to: t0) == nil)
    }

    @Test func downsamplingKeepsEndsAndLimit() {
        let points = route(1_000).downsampled(to: 150)
        #expect(points.count == 150)
        #expect(points.first?.latitude == 0)
        #expect(points.last?.latitude == 999)
        #expect(route(10).downsampled(to: 150).count == 10)
    }

    @Test func averagingKeepsMeanAndLimit() {
        let series = MeasurementSeries(kind: .power, samples: (0..<1_000).map {
            MeasurementSample(date: t0.addingTimeInterval(Double($0)), value: 200)
        })
        let averaged = series.averaged(to: 250)
        #expect(averaged.count <= 250)
        #expect(averaged.allSatisfy { $0.value == 200 })
    }

    @Test func altitudeFromRoute() {
        let altitude = MeasurementSeries.altitude(from: route(5))
        #expect(altitude?.kind == .altitude)
        #expect(altitude?.samples.map(\.value) == [0, 2, 4, 6, 8])
        #expect(MeasurementSeries.altitude(from: [RoutePoint(date: t0, latitude: 0, longitude: 0)]) == nil)
    }
}
