import Core
import FITSwiftSDK
import Foundation

/// What a FIT activity file holds that HealthSync charts: Measurements over time and the route.
public struct FITActivity: Sendable, Hashable {
    public var measurements: [MeasurementSeries]
    public var route: [RoutePoint]
    /// When the timer was stopped and started again, by hand or by auto-pause.
    public var pauses: [DateInterval]
    public var laps: [DateInterval]
    public var swim: SwimDetails?
    /// When the timer stopped for good.
    public var stopped: Date?

    public init(measurements: [MeasurementSeries], route: [RoutePoint], pauses: [DateInterval] = [],
                laps: [DateInterval] = [], swim: SwimDetails? = nil, stopped: Date? = nil) {
        self.measurements = measurements
        self.route = route
        self.pauses = pauses
        self.laps = laps
        self.swim = swim
        self.stopped = stopped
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

        // Foot sports count one foot's steps, with the odd half kept separately.
        let sport = listener.fitMessages.sessionMesgs.first?.getSport()
        let countsOneFoot = sport.map { [.running, .walking, .hiking].contains($0) } ?? false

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
            add(.cadence, record.getCadence().map {
                countsOneFoot ? (Double($0) + (record.getFractionalCadence() ?? 0)) * 2 : Double($0)
            })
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

        let timerEvents = listener.fitMessages.eventMesgs.compactMap { event -> (date: Date, isStop: Bool)? in
            guard event.getEvent() == .timer, let date = event.getTimestamp()?.date else { return nil }
            switch event.getEventType() {
            case .start: return (date, false)
            case .stop, .stopAll, .stopDisable, .stopDisableAll: return (date, true)
            default: return nil
            }
        }
        laps = listener.fitMessages.lapMesgs.compactMap { lap in
            guard let start = lap.getStartTime()?.date, let duration = lap.getTotalElapsedTime(), duration > 0 else { return nil }
            return DateInterval(start: start, duration: duration)
        }
        if sport == .swimming, let session = listener.fitMessages.sessionMesgs.first {
            let lengths = listener.fitMessages.lengthMesgs.compactMap { length -> SwimDetails.Length? in
                // Idle lengths are rests.
                guard length.getLengthType() == .active, let start = length.getStartTime()?.date,
                      let duration = length.getTotalElapsedTime() ?? length.getTotalTimerTime(), duration > 0 else { return nil }
                return SwimDetails.Length(times: DateInterval(start: start, duration: duration),
                                          strokes: length.getTotalStrokes().map(Int.init),
                                          stroke: length.getSwimStroke().flatMap(SwimDetails.Stroke.init(fit:)))
            }
            // For swimming, FIT's cycles are strokes.
            swim = SwimDetails(poolLengthMeters: session.getPoolLength(), lengths: lengths, strokes: session.getTotalCycles().map(Int.init))
        }
        (pauses, stopped) = Pauses.intervals(from: timerEvents)
    }

    /// Writes a FIT activity file: file ID, a timer start event, one record per second with every
    /// Measurement, position and running distance, then a stop event, a swim's lengths, the laps, one session and the
    /// activity. Strava reads it like a bike computer's file (docs/design.md › Strava › Uploads); it's
    /// also how generated test and sample data are made.
    /// - Parameter distanceMeters: the total to scale the running distance to, e.g. Apple Health's.
    public func fitData(sport: ActivityKind, isIndoor: Bool, distanceMeters: Double? = nil,
                        activeEnergyKilocalories: Double? = nil, elevationGainMeters: Double? = nil) throws -> Data {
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
                case .cadence:
                    let halves = sport.countsSteps ? sample.value / 2 : sample.value.rounded()
                    try record.setCadence(UInt8(clamping: Int(halves)))
                    if sport.countsSteps { try record.setFractionalCadence(halves - halves.rounded(.down)) }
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
        let pauses = Pauses.clipped(self.pauses, from: first, to: last)
        let timerTime = elapsed - pauses.reduce(0) { $0 + $1.duration }
        let totalDistance = distanceMeters ?? distances.last?.meters
        let (fitSport, subSport) = Self.fitSport(for: sport, isIndoor: isIndoor || self.swim?.poolLengthMeters != nil)
        let swim = sport == .swimming ? self.swim?.clipped(from: first, to: last) : nil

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

        // A file needs at least one lap.
        let known = Laps.clipped(self.laps, from: first, to: last)
        let laps = known.isEmpty ? [DateInterval(start: first, end: last)] : known
        func covered(by date: Date) -> Double { distances.last { $0.date <= date }?.meters ?? 0 }
        let lapMessages = try laps.enumerated().map { index, times in
            let lap = LapMesg()
            try lap.setMessageIndex(MessageIndex(index))
            try lap.setTimestamp(DateTime(date: times.end))
            try lap.setStartTime(DateTime(date: times.start))
            try lap.setTotalElapsedTime(times.duration)
            try lap.setTotalTimerTime(times.duration - Pauses.clipped(pauses, from: times.start, to: times.end).reduce(0) { $0 + $1.duration })
            try lap.setSport(fitSport)
            try lap.setSubSport(subSport)
            if known.isEmpty {
                if let totalDistance { try lap.setTotalDistance(totalDistance) }
                if let activeEnergyKilocalories { try lap.setTotalCalories(UInt16(clamping: Int(activeEnergyKilocalories.rounded()))) }
                if let elevationGainMeters { try lap.setTotalAscent(UInt16(clamping: Int(elevationGainMeters.rounded()))) }
            } else if !distances.isEmpty {
                try lap.setTotalDistance(covered(by: times.end) - covered(by: times.start))
            }
            if let swim, !swim.lengths.isEmpty {
                let during = swim.lengths.indices.filter { swim.lengths[$0].times.start >= times.start && swim.lengths[$0].times.start < times.end }
                if let firstLength = during.first { try lap.setFirstLengthIndex(UInt16(clamping: firstLength)) }
                try lap.setNumLengths(UInt16(clamping: during.count))
                try lap.setNumActiveLengths(UInt16(clamping: during.count))
            }
            return lap
        }

        let lengthMessages = try (swim?.lengths ?? []).enumerated().map { index, length in
            let message = LengthMesg()
            try message.setMessageIndex(MessageIndex(index))
            try message.setTimestamp(DateTime(date: length.times.end))
            try message.setStartTime(DateTime(date: length.times.start))
            try message.setTotalElapsedTime(length.times.duration)
            try message.setTotalTimerTime(length.times.duration)
            try message.setLengthType(.active)
            if let strokes = length.strokes { try message.setTotalStrokes(UInt16(clamping: strokes)) }
            if let stroke = length.stroke { try message.setSwimStroke(stroke.fit) }
            return message
        }

        let session = SessionMesg()
        try session.setMessageIndex(0)
        try session.setTimestamp(DateTime(date: last))
        try session.setStartTime(DateTime(date: first))
        try session.setTotalElapsedTime(elapsed)
        try session.setTotalTimerTime(timerTime)
        try session.setSport(fitSport)
        try session.setSubSport(subSport)
        try session.setFirstLapIndex(0)
        try session.setNumLaps(UInt16(clamping: laps.count))
        if let totalDistance { try session.setTotalDistance(totalDistance) }
        if let activeEnergyKilocalories { try session.setTotalCalories(UInt16(clamping: Int(activeEnergyKilocalories.rounded()))) }

        if let elevationGainMeters {
            try session.setTotalAscent(UInt16(clamping: Int(elevationGainMeters.rounded())))
        }

        if let swim {
            if let pool = swim.poolLengthMeters {
                try session.setPoolLength(pool)
                try session.setPoolLengthUnit(SwimDetails.poolSize(meters: pool).isYards ? .statute : .metric)
            }
            if !swim.lengths.isEmpty {
                try session.setNumLengths(UInt16(clamping: swim.lengths.count))
                try session.setNumActiveLengths(UInt16(clamping: swim.lengths.count))
            }
            if let strokes = swim.strokes { try session.setTotalCycles(UInt32(clamping: strokes)) }
        }

        let activity = ActivityMesg()
        try activity.setTimestamp(DateTime(date: last))
        try activity.setTotalTimerTime(timerTime)
        try activity.setNumSessions(1)
        try activity.setType(.manual)
        try activity.setEvent(.activity)
        try activity.setEventType(.stop)

        let encoder = Encoder()
        encoder.write(mesg: fileID)
        encoder.write(mesg: try event(.start, at: first))
        // Messages go in the order they happened, so each pause's events sit between the records around it.
        var timerEvents = try pauses.flatMap { [($0.start, try event(.stop, at: $0.start)), ($0.end, try event(.start, at: $0.end))] }[...]
        for date in dates {
            while let next = timerEvents.first, next.0 <= date {
                encoder.write(mesg: next.1)
                timerEvents.removeFirst()
            }
            encoder.write(mesg: byDate[date]!)
        }
        for (_, event) in timerEvents { encoder.write(mesg: event) }
        encoder.write(mesg: try event(.stopAll, at: last))
        encoder.write(mesgs: lengthMessages)
        encoder.write(mesgs: lapMessages)
        encoder.write(mesg: session)
        encoder.write(mesg: activity)
        return encoder.close()
    }

    /// FIT's sport and sub-sport for an activity type, which Strava names the uploaded Activity's type from.
    static func fitSport(for kind: ActivityKind, isIndoor: Bool) -> (Sport, SubSport) {
        switch kind {
        case .cycling: (.cycling, isIndoor ? .indoorCycling : .road)
        case .running: (.running, isIndoor ? .treadmill : .generic)
        case .walking: (.walking, isIndoor ? .indoorWalking : .generic)
        case .hiking: (.hiking, .generic)
        case .swimming: (.swimming, isIndoor ? .lapSwimming : .openWater)
        case .rowing: (.rowing, isIndoor ? .indoorRowing : .generic)
        case .paddling: (.paddling, .generic)
        case .strength: (.training, .strengthTraining)
        case .yoga: (.training, .yoga)
        case .hiit: (.hiit, .hiit)
        case .elliptical: (.fitnessEquipment, .elliptical)
        case .stairClimbing: (.fitnessEquipment, .stairClimbing)
        case .pilates: (.training, .pilates)
        case .crossCountrySkiing: (.crossCountrySkiing, .generic)
        case .downhillSkiing: (.alpineSkiing, .resort)
        case .snowboarding: (.snowboarding, .generic)
        case .tennis: (.tennis, .generic)
        case .pickleball: (.racket, .pickleball)
        case .golf: (.golf, .generic)
        case .climbing: (.rockClimbing, isIndoor ? .indoorClimbing : .generic)
        case .soccer: (.soccer, .generic)
        case .other: (.generic, .generic)
        }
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
    static func sessionTotals(fitData data: Data) throws -> (distance: Double?, calories: Int?, isIndoor: Bool, laps: Int, recordDistance: Double?, sport: UInt8?, subSport: UInt8?,
                                                             timerTime: Double?, ascent: Int?) {
        let decoder = Decoder(stream: FITSwiftSDK.InputStream(data: data))
        let listener = FitListener()
        decoder.addMesgListener(listener)
        try decoder.read()
        let session = listener.fitMessages.sessionMesgs.first
        return (session?.getTotalDistance(), session?.getTotalCalories().map(Int.init), session?.getSubSport() == .indoorCycling,
                listener.fitMessages.lapMesgs.count, listener.fitMessages.recordMesgs.last?.getDistance(),
                session?.getSport()?.rawValue, session?.getSubSport()?.rawValue,
                session?.getTotalTimerTime(), session?.getTotalAscent().map(Int.init))
    }
}

extension SwimDetails.Stroke {
    init?(fit stroke: SwimStroke) {
        switch stroke {
        case .freestyle: self = .freestyle
        case .backstroke: self = .backstroke
        case .breaststroke: self = .breaststroke
        case .butterfly: self = .butterfly
        case .drill: self = .drill
        case .mixed, .im, .imByRound, .rimo: self = .mixed
        default: return nil
        }
    }

    var fit: SwimStroke {
        switch self {
        case .freestyle: .freestyle
        case .backstroke: .backstroke
        case .breaststroke: .breaststroke
        case .butterfly: .butterfly
        case .drill: .drill
        case .mixed: .mixed
        }
    }
}
