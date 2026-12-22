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

    /// Writes a minimal FIT activity file: file ID, one record per moment, one session.
    /// Used for generated test and sample data.
    public func fitData(sport: ActivityKind, isIndoor: Bool) throws -> Data {
        var byDate: [Date: RecordMesg] = [:]
        func record(at date: Date) throws -> RecordMesg {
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
        let dates = byDate.keys.sorted()
        guard let first = dates.first, let last = dates.last else { throw ReadError.notFIT }

        let fileID = FileIdMesg()
        try fileID.setType(.activity)
        try fileID.setManufacturer(.development)
        try fileID.setTimeCreated(DateTime(date: first))

        let session = SessionMesg()
        try session.setTimestamp(DateTime(date: last))
        try session.setStartTime(DateTime(date: first))
        try session.setTotalElapsedTime(last.timeIntervalSince(first))
        try session.setTotalTimerTime(last.timeIntervalSince(first))
        try session.setSport(sport == .cycling ? .cycling : .generic)
        try session.setSubSport(sport == .cycling ? (isIndoor ? .indoorCycling : .road) : .generic)

        let encoder = Encoder()
        encoder.write(mesg: fileID)
        encoder.write(mesgs: dates.map { byDate[$0]! })
        encoder.write(mesg: session)
        return encoder.close()
    }
}
