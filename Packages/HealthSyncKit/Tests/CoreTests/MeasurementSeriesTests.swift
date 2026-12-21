import Core
import Foundation
import Testing

@Suite struct MeasurementSeriesTests {
    let t0 = Date(timeIntervalSinceReferenceDate: 0)

    func series(_ values: [Double]) -> MeasurementSeries {
        MeasurementSeries(kind: .power, samples: values.enumerated().map {
            MeasurementSample(date: t0.addingTimeInterval(Double($0.offset) * 10), value: $0.element)
        })
    }

    @Test func averageAndMaximum() {
        let power = series([100, 200, 300])
        #expect(power.average == 200)
        #expect(power.maximum == 300)
        #expect(series([]).average == nil)
    }

    @Test func samplesAreSortedByDate() {
        let unsorted = MeasurementSeries(kind: .cadence, samples: [
            MeasurementSample(date: t0.addingTimeInterval(20), value: 3),
            MeasurementSample(date: t0, value: 1),
        ])
        #expect(unsorted.samples.map(\.value) == [1, 3])
    }

    @Test(arguments: [
        (seconds: -5.0, expected: 100.0),
        (seconds: 4.0, expected: 100.0),
        (seconds: 6.0, expected: 200.0),
        (seconds: 20.0, expected: 300.0),
        (seconds: 99.0, expected: 300.0),
    ])
    func nearestSample(seconds: Double, expected: Double) {
        #expect(series([100, 200, 300]).sample(nearest: t0.addingTimeInterval(seconds))?.value == expected)
    }

    @Test func nearestSampleOfEmptySeriesIsNil() {
        #expect(series([]).sample(nearest: t0) == nil)
    }
}
