import Core
import FITSwiftSDK
import Foundation

/// What a FIT activity file holds that HealthSync charts: Measurements over time and the route.
public struct FITActivity: Sendable, Hashable {
    public var measurements: [MeasurementSeries]
    public var route: [RoutePoint]

    public init(measurements: [MeasurementSeries], route: [RoutePoint]) {
        self.measurements = measurements
        self.route = route
    }

    public enum ReadError: Error, LocalizedError {
        case notFIT

        public var errorDescription: String? { "The file isn't a FIT activity file." }
    }

    /// FIT stores latitude and longitude in "semicircles": 2³¹ of them make 180 degrees.
    static let degreesPerSemicircle = 180.0 / 2_147_483_648.0

    /// Reads the record messages of a FIT activity file. Kinds with no data are left out.
    public init(fitData data: Data) throws {
        let stream = FITSwiftSDK.InputStream(data: data)
        guard (try? Decoder.isFIT(stream: stream)) == true else { throw ReadError.notFIT }
        let decoder = Decoder(stream: FITSwiftSDK.InputStream(data: data))
        let listener = FitListener()
        decoder.addMesgListener(listener)
        try decoder.read()

        var samples: [MeasurementKind: [MeasurementSample]] = [:]
        var route: [RoutePoint] = []
        for record in listener.fitMessages.recordMesgs {
            guard let date = record.getTimestamp()?.date else { continue }
            func add(_ kind: MeasurementKind, _ value: Double?) {
                if let value { samples[kind, default: []].append(MeasurementSample(date: date, value: value)) }
            }
            let altitude = record.getEnhancedAltitude() ?? record.getAltitude()
            add(.heartRate, record.getHeartRate().map(Double.init))
            add(.power, record.getPower().map(Double.init))
            add(.cadence, record.getCadence().map(Double.init))
            add(.speed, record.getEnhancedSpeed() ?? record.getSpeed())
            add(.altitude, altitude)
            if let lat = record.getPositionLat(), let long = record.getPositionLong() {
                route.append(RoutePoint(
                    date: date,
                    latitude: Double(lat) * Self.degreesPerSemicircle,
                    longitude: Double(long) * Self.degreesPerSemicircle,
                    altitudeMeters: altitude
                ))
            }
        }
        measurements = MeasurementKind.allCases.compactMap { kind in
            samples[kind].map { MeasurementSeries(kind: kind, samples: $0) }
        }
        self.route = route.sorted { $0.date < $1.date }
    }

    /// Writes a FIT activity file: file ID, a timer start event, one record per second with every
    /// Measurement, position and running distance, then a stop event, one lap, one session and the
    /// activity. Strava reads it like a bike computer's file (docs/design.md › Strava › Uploads); it's
    /// also how generated test and sample data are made.
    /// - Parameter distanceMeters: the total to scale the running distance to, e.g. Apple Health's.
    public func fitData(sport: ActivityKind, isIndoor: Bool, distanceMeters: Double? = nil,
                        activeEnergyKilocalories: Double? = nil) throws -> Data {
        // FIT keeps whole seconds, so samples within the same second share a record.
        func second(_ date: Date) -> Date { Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down)) }
        var byDate: [Date: RecordMesg] = [:]
        func record(at date: Date) throws -> RecordMesg {
            let date = second(date)
            if let existing = byDate[date] { return existing }
            let record = RecordMesg()
            try record.setTimestamp(DateTime(date: date))
            byDate[date] = record
            return record
        }
        for series in measurements {
            for sample in series.samples {
                let record = try record(at: sample.date)
                switch series.kind {
                case .heartRate: try record.setHeartRate(UInt8(clamping: Int(sample.value.rounded())))
                case .power: try record.setPower(UInt16(clamping: Int(sample.value.rounded())))
                case .cadence: try record.setCadence(UInt8(clamping: Int(sample.value.rounded())))
                case .speed: try record.setEnhancedSpeed(sample.value)
                case .altitude: try record.setEnhancedAltitude(sample.value)
                }
            }
        }
        for point in route {
            let record = try record(at: point.date)
            try record.setPositionLat(Int32(point.latitude / Self.degreesPerSemicircle))
            try record.setPositionLong(Int32(point.longitude / Self.degreesPerSemicircle))
            if let altitude = point.altitudeMeters { try record.setEnhancedAltitude(altitude) }
        }
        let distances = runningDistance(total: distanceMeters)
        for (date, meters) in distances {
            try record(at: date).setDistance(meters)
        }
        let dates = byDate.keys.sorted()
        guard let first = dates.first, let last = dates.last else { throw ReadError.notFIT }
        let elapsed = last.timeIntervalSince(first)
        let totalDistance = distanceMeters ?? distances.last?.meters
        let fitSport: Sport = sport == .cycling ? .cycling : .generic
        let subSport: SubSport = sport == .cycling ? (isIndoor ? .indoorCycling : .road) : .generic

        let fileID = FileIdMesg()
        try fileID.setType(.activity)
        try fileID.setManufacturer(.development)
        try fileID.setProduct(0)
        try fileID.setProductName("HealthSync")
        try fileID.setTimeCreated(DateTime(date: first))

        func event(_ type: EventType, at date: Date) throws -> EventMesg {
            let event = EventMesg()
            try event.setTimestamp(DateTime(date: date))
            try event.setEvent(.timer)
            try event.setEventType(type)
            return event
        }

        let lap = LapMesg()
        try lap.setMessageIndex(0)
        try lap.setTimestamp(DateTime(date: last))
        try lap.setStartTime(DateTime(date: first))
        try lap.setTotalElapsedTime(elapsed)
        try lap.setTotalTimerTime(elapsed)
        try lap.setSport(fitSport)
        try lap.setSubSport(subSport)
        if let totalDistance { try lap.setTotalDistance(totalDistance) }
        if let activeEnergyKilocalories { try lap.setTotalCalories(UInt16(clamping: Int(activeEnergyKilocalories.rounded()))) }

        let session = SessionMesg()
        try session.setMessageIndex(0)
        try session.setTimestamp(DateTime(date: last))
        try session.setStartTime(DateTime(date: first))
        try session.setTotalElapsedTime(elapsed)
        try session.setTotalTimerTime(elapsed)
        try session.setSport(fitSport)
        try session.setSubSport(subSport)
        try session.setFirstLapIndex(0)
        try session.setNumLaps(1)
        if let totalDistance { try session.setTotalDistance(totalDistance) }
        if let activeEnergyKilocalories { try session.setTotalCalories(UInt16(clamping: Int(activeEnergyKilocalories.rounded()))) }

        let activity = ActivityMesg()
        try activity.setTimestamp(DateTime(date: last))
        try activity.setTotalTimerTime(elapsed)
        try activity.setNumSessions(1)
        try activity.setType(.manual)
        try activity.setEvent(.activity)
        try activity.setEventType(.stop)

        let encoder = Encoder()
        encoder.write(mesg: fileID)
        encoder.write(mesg: try event(.start, at: first))
        encoder.write(mesgs: dates.map { byDate[$0]! })
        encoder.write(mesg: try event(.stopAll, at: last))
        encoder.write(mesg: lap)
        encoder.write(mesg: session)
        encoder.write(mesg: activity)
        return encoder.close()
    }

    /// Distance covered so far at each moment: from speed when there is any, else along the route,
    /// scaled to `total` when it's known. Empty when there's neither.
    func runningDistance(total: Double?) -> [(date: Date, meters: Double)] {
        var steps: [(date: Date, meters: Double)] = []
        if let speed = measurements.first(where: { $0.kind == .speed })?.samples.sorted(by: { $0.date < $1.date }), !speed.isEmpty {
            var covered = 0.0
            steps.append((speed[0].date, 0))
            for (previous, sample) in zip(speed, speed.dropFirst()) {
                // A long gap is a pause, not riding at the last speed.
                let seconds = min(sample.date.timeIntervalSince(previous.date), 10)
                covered += max(previous.value, 0) * max(seconds, 0)
                steps.append((sample.date, covered))
            }
        } else if route.count > 1 {
            let points = route.sorted { $0.date < $1.date }
            var covered = 0.0
            steps.append((points[0].date, 0))
            for (previous, point) in zip(points, points.dropFirst()) {
                covered += Self.meters(from: previous, to: point)
                steps.append((point.date, covered))
            }
        }
        guard let total, let measured = steps.last?.meters, measured > 0 else { return steps }
        return steps.map { ($0.date, $0.meters * total / measured) }
    }

    /// Great-circle distance between two route points.
    static func meters(from a: RoutePoint, to b: RoutePoint) -> Double {
        let radius = 6_371_000.0
        let lat1 = a.latitude * .pi / 180, lat2 = b.latitude * .pi / 180
        let dLat = lat2 - lat1, dLong = (b.longitude - a.longitude) * .pi / 180
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(lat1) * cos(lat2) * sin(dLong / 2) * sin(dLong / 2)
        return 2 * radius * asin(min(1, sqrt(h)))
    }

    /// The totals a FIT activity file's session gives, for checks.
    static func sessionTotals(fitData data: Data) throws -> (distance: Double?, calories: Int?, isIndoor: Bool, laps: Int, recordDistance: Double?) {
        let decoder = Decoder(stream: FITSwiftSDK.InputStream(data: data))
        let listener = FitListener()
        decoder.addMesgListener(listener)
        try decoder.read()
        let session = listener.fitMessages.sessionMesgs.first
        return (session?.getTotalDistance(), session?.getTotalCalories().map(Int.init), session?.getSubSport() == .indoorCycling,
                listener.fitMessages.lapMesgs.count, listener.fitMessages.recordMesgs.last?.getDistance())
    }
}
