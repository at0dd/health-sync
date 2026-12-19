import Core
import Testing

@Suite struct UnitPreferencesTests {
    let imperial = UnitPreferences(distance: .miles, energy: .kilojoules, altitude: .feet)

    @Test func convertsDistanceAndSpeed() {
        #expect(abs(imperial.distance(meters: 1_609.344).value - 1) < 0.0001)
        #expect(abs(UnitPreferences.metric.speed(metersPerSecond: 10).value - 36) < 0.0001)
        #expect(imperial.displayUnitSymbol(for: .speed) == "mph")
    }

    @Test func convertsEnergyAndAltitude() {
        #expect(abs(imperial.energy(kilocalories: 1).value - 4.184) < 0.001)
        #expect(abs(imperial.displayValue(100, for: .altitude) - 328.084) < 0.001)
    }

    @Test func heartRatePowerAndCadenceAreUnchanged() {
        for kind in [MeasurementKind.heartRate, .power, .cadence] {
            #expect(imperial.displayValue(123, for: kind) == 123)
        }
    }
}
