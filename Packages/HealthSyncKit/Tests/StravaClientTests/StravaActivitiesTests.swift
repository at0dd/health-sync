import APISupport
import Core
import Foundation
@testable import StravaClient
import Testing

/// Generated responses only: no real athlete's data.
@Suite struct StravaActivitiesTests {
    let credentials = StravaCredentials(clientID: "12345", clientSecret: String(repeating: "a1", count: 20))
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func connectedClient(_ responses: [(Int, String, [String: String])]) async throws -> (StravaClient, FakeTransport) {
        let token = #"{"access_token":"A1","refresh_token":"R1","expires_at":\#(Int(now.timeIntervalSince1970) + 21_600)}"#
        let transport = FakeTransport([(200, token, [:])] + responses)
        let client = StravaClient(credentials: credentials, tokenStore: InMemorySecretStore(), transport: transport, now: { now })
        try await client.exchange(code: "xyz", grantedScopes: [])
        return (client, transport)
    }

    @Test func decodesTheListKeepingOnlyMeasuredPower() throws {
        let json = #"""
        [{"id":11,"name":"Lunch Ride","sport_type":"GravelRide","type":"Ride","start_date":"2026-12-01T12:00:00Z",
          "elapsed_time":3700,"moving_time":3600,"trainer":false,"distance":30500.5,"average_heartrate":141.2,
          "max_heartrate":171,"average_watts":201.5,"max_watts":640,"device_watts":true,"average_cadence":88,
          "map":{"summary_polyline":"ignored"}},
         {"id":12,"name":"","sport_type":"Ride","start_date":"2026-12-02T08:00:00Z","elapsed_time":1800,
          "trainer":true,"distance":0,"average_watts":150,"device_watts":false},
         {"id":13,"type":"Run","start_date":"2026-12-03T08:00:00Z","elapsed_time":1200,"average_cadence":86.5,"total_elevation_gain":55}]
        """#
        let activities = try StravaClient.decodeActivities(Data(json.utf8))
        #expect(activities.map(\.id) == [11, 12, 13])
        let gravel = activities[0]
        #expect(gravel.kind == .cycling && gravel.typeName == "Gravel Ride" && !gravel.isIndoor)
        #expect(gravel.duration == 3700 && gravel.distanceMeters == 30500.5 && gravel.averagePowerWatts == 201.5)
        #expect(gravel.summary.source == .strava && gravel.summary.syncIdentifier == "strava:11")
        // Estimated power is left out; no distance is nil; the trainer flag means indoors.
        #expect(activities[1].averagePowerWatts == nil && activities[1].distanceMeters == nil && activities[1].isIndoor)
        // Older activities without sport_type fall back to type.
        #expect(activities[2].kind == .running && activities[2].name.isEmpty)
        #expect(gravel.pausedDuration == 100 && gravel.averageCadence == 88)
        // Strava counts one foot's steps.
        #expect(activities[2].averageCadence == 173 && activities[2].elevationGainMeters == 55)
    }

    @Test func runningCadenceCountsBothFeet() throws {
        let json = Data(#"{"time":{"data":[0,1]},"cadence":{"data":[85,86]}}"#.utf8)
        func cadence(_ kind: ActivityKind) throws -> [Double]? {
            try StravaClient.decodeRecording(json, start: .now, kind: kind).measurements.first?.samples.map(\.value)
        }
        #expect(try cadence(.running) == [170, 172])
        #expect(try cadence(.cycling) == [85, 86])
    }

    @Test func listsByDayPageAfterPage() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let day = calendar.startOfDay(for: now)
        func entry(_ id: Int, _ offset: TimeInterval) -> String {
            #"{"id":\#(id),"sport_type":"Ride","start_date":"\#(Date(timeIntervalSince1970: day.timeIntervalSince1970 + offset).formatted(.iso8601))","elapsed_time":60}"#
        }
        let (client, transport) = try await connectedClient([
            (200, "[\(entry(1, 100)),\(entry(2, 200))]", [:]),
            (200, "[\(entry(3, 86_400 * 2))]", [:]),
        ])
        let activities = try await client.allActivities(from: day, to: day.addingTimeInterval(86_400), calendar: calendar, perPage: 2)
        // The third starts the day after `to`, so it's left out even though Strava returned it.
        #expect(activities.map(\.id) == [1, 2])

        let requests = transport.sent.dropFirst()
        #expect(requests.count == 2)
        let query = Dictionary(uniqueKeysWithValues: URLComponents(url: requests.first!.url!, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value!) })
        #expect(requests.first!.url!.path == "/api/v3/athlete/activities")
        #expect(query == ["after": String(Int(day.timeIntervalSince1970) - 1),
                          "before": String(Int(day.timeIntervalSince1970) + 2 * 86_400),
                          "page": "1", "per_page": "2"])
        #expect(requests.first!.value(forHTTPHeaderField: "Authorization") == "Bearer A1")
        #expect(requests.last!.url!.query()!.contains("page=2"))
    }

    @Test func rebuildsMeasurementsAndRouteFromStreams() async throws {
        let json = #"""
        {"time":{"data":[0,1,2],"series_type":"time","original_size":3,"resolution":"high"},
         "latlng":{"data":[[10.0,20.0],[10.001,20.001],null]},
         "altitude":{"data":[100,101,102]},
         "heartrate":{"data":[120,125,130]},
         "watts":{"data":[200,null,220]},
         "cadence":{"data":[0,0,0]},
         "velocity_smooth":{"data":[8.0,8.5,9.0]}}
        """#
        let activity = StravaActivity(id: 7, name: "Ride", sportType: "Ride", start: now, duration: 2)
        let (client, transport) = try await connectedClient([(200, json, [:]), (200, #"{"id":7,"calories":812.4,"laps":[{"start_date":"2026-12-01T12:00:00Z","elapsed_time":60},{"elapsed_time":5}]}"#, [:])])
        let recording = try await client.recording(of: activity)

        let byKind = Dictionary(uniqueKeysWithValues: recording.measurements.map { ($0.kind, $0) })
        // Cadence is zero throughout, as Strava sends for streams a device didn't record: it's left out.
        #expect(Set(byKind.keys) == [.heartRate, .power, .speed, .altitude])
        #expect(recording.activeEnergyKilocalories == 812.4)
        #expect(recording.laps == [DateInterval(start: try Date("2026-12-01T12:00:00Z", strategy: .iso8601), duration: 60)])
        #expect(byKind[.heartRate]!.samples.map(\.value) == [120, 125, 130])
        #expect(byKind[.heartRate]!.samples.map(\.date) == [now, now + 1, now + 2])
        // A gap in the power stream is skipped, not read as zero.
        #expect(byKind[.power]!.samples.map(\.date) == [now, now + 2])
        #expect(recording.route.count == 2)
        #expect(recording.route[1].date == now + 1 && recording.route[1].altitudeMeters == 101)

        let streams = transport.sent[transport.sent.count - 2]
        #expect(streams.url!.path == "/api/v3/activities/7/streams")
        #expect(streams.url!.query()!.contains("key_by_type=true"))
        #expect(transport.sent.last!.url!.path == "/api/v3/activities/7")
    }
}
