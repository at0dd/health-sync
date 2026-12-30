import Core
import Foundation
import Testing

@Suite struct DuplicateGroupsTests {
    let base = Date(timeIntervalSince1970: 1_800_000_000)

    func workout(_ startMinutes: Double, _ minutes: Double, kind: ActivityKind = .cycling, source: SourceApp = .init(bundleIdentifier: "w", name: "Watch")) -> WorkoutSummary {
        WorkoutSummary(id: UUID(), kind: kind, typeName: kind.displayName,
                       start: base + startMinutes * 60, end: base + (startMinutes + minutes) * 60, source: source)
    }

    func garmin(_ id: Int64, _ startMinutes: Double, _ minutes: Double, type: String = "road_biking", name: String = "Ride") -> GarminActivity {
        GarminActivity(id: id, name: name, typeKey: type, start: base + startMinutes * 60, duration: minutes * 60)
    }

    @Test func startsWithinTwoMinutesMatch() {
        #expect(DuplicateGroups.isSameActivity(workout(0, 1), workout(2, 60)))
        #expect(!DuplicateGroups.isSameActivity(workout(0, 1), workout(2.5, 60)))
    }

    @Test func halfOfTheShorterMustOverlap() {
        // 60 min ride, 40 min ride starting 30 min in: 30 of 40 minutes overlap.
        #expect(DuplicateGroups.isSameActivity(workout(0, 60), workout(30, 40)))
        // Starting 45 min in: 15 of 40 minutes overlap.
        #expect(!DuplicateGroups.isSameActivity(workout(0, 60), workout(45, 40)))
    }

    @Test func differentKindsNeverMatch() {
        #expect(!DuplicateGroups.isSameActivity(workout(0, 60, kind: .cycling), workout(0, 60, kind: .running)))
    }

    @Test func otherMatchesAnyKindOnlyAsANearIdenticalCopy() {
        // Strava's "Workout" copy of a paddle from Apple Health: same times, no type.
        #expect(DuplicateGroups.isSameActivity(workout(0, 60, kind: .paddling), workout(0.5, 60, kind: .other)))
        // Overlapping, but not the same session.
        #expect(!DuplicateGroups.isSameActivity(workout(0, 60, kind: .cycling), workout(1, 20, kind: .other)))
        #expect(!DuplicateGroups.isSameActivity(workout(0, 60, kind: .cycling), workout(5, 60, kind: .other)))
    }

    @Test func groupsAcrossServicesNewestFirst() {
        let ride = workout(0, 60)
        let watchCopy = workout(1, 58)
        let run = workout(24 * 60, 30, kind: .running)
        let garminRide = garmin(1, 0, 60, name: "Morning Ride")
        let indoor = garmin(2, 48 * 60, 45, type: "indoor_cycling")

        let activities = DuplicateGroups.activities(from: [
            .workout(ride), .workout(watchCopy), .workout(run), .garmin(garminRide), .garmin(indoor),
        ])

        #expect(activities.map(\.records.count) == [1, 1, 3])
        #expect(activities[0].name == "Ride" && activities[0].services == [.garmin])
        #expect(activities[1].services == [.appleHealth])
        let group = activities[2]
        #expect(group.name == "Morning Ride")
        #expect(group.services == [.appleHealth, .garmin])
        #expect(group.primary == .garmin(garminRide))
        #expect(group.hasDuplicateWorkouts)
    }

    @Test func ownImportPlusItsGarminActivityIsNotADuplicate() {
        let activities = DuplicateGroups.activities(from: [.workout(workout(0, 60, source: .healthSync)), .garmin(garmin(1, 0, 60))])
        #expect(activities.count == 1)
        #expect(!activities[0].hasDuplicateWorkouts)
        // Another app's copy of the Garmin Activity is worth merging: it lacks the FIT file's data.
        let fromAnotherApp = DuplicateGroups.activities(from: [.workout(workout(0, 60)), .garmin(garmin(1, 0, 60))])
        #expect(fromAnotherApp[0].hasDuplicateWorkouts)
    }

    @Test func singleRecordKeepsItsID() {
        let ride = workout(0, 60)
        #expect(DuplicateGroups.activities(from: [.workout(ride)])[0].id == ActivityRecord.workout(ride).id)
    }

    @Test func searchMatchesNameTypeAndSource() {
        let activity = Activity(records: [.garmin(garmin(1, 0, 60, name: "Café Ride")), .workout(workout(0, 60, source: .init(bundleIdentifier: "z", name: "Zwift")))])
        #expect(activity.matches(search: "cafe"))
        #expect(activity.matches(search: "zwift"))
        #expect(activity.matches(search: "road cycling"))
        #expect(activity.matches(search: " "))
        #expect(!activity.matches(search: "swim"))
    }

    @Test func garminTypes() {
        #expect(ActivityKind(garminTypeKey: "gravel_cycling") == .cycling)
        #expect(ActivityKind(garminTypeKey: "virtual_ride") == .cycling)
        #expect(ActivityKind(garminTypeKey: "treadmill_running") == .running)
        #expect(ActivityKind(garminTypeKey: "strength_training") == .strength)
        #expect(ActivityKind(garminTypeKey: "ultra_run") == .running)
        #expect(ActivityKind(garminTypeKey: "yoga") == .yoga)
        #expect(ActivityKind(garminTypeKey: "hiit") == .hiit)
        #expect(ActivityKind(garminTypeKey: "snow_shoe_ws") == .other)
        #expect(ActivityKind(garminTypeKey: "stand_up_paddleboarding") == .paddling)
        #expect(ActivityKind(garminTypeKey: "kayaking_v2") == .paddling)
        #expect(ActivityKind(garminTypeKey: "indoor_rowing") == .rowing)
        // Strava's paddling types match Apple Health's Paddle Sports, so their copies group together.
        #expect(ActivityKind(stravaSportType: "StandUpPaddling") == .paddling)
        #expect(ActivityKind(stravaSportType: "Kayaking") == .paddling)
        #expect(ActivityKind(stravaSportType: "Yoga") == .yoga)
        #expect(ActivityKind(stravaSportType: "HighIntensityIntervalTraining") == .hiit)
        #expect(garmin(9, 0, 30, type: "hiit").typeName == "HIIT")
        let indoor = garmin(9, 0, 30, type: "indoor_cycling")
        #expect(indoor.isIndoor && indoor.isImportable && indoor.typeName == "Indoor Cycling")
        #expect(garmin(9, 0, 30, type: "road_biking").typeName == "Road Cycling")
        #expect(garmin(9, 0, 30, type: "trail_running").isImportable)
        // Saving a type HealthSync doesn't know would lose what it was.
        #expect(!garmin(9, 0, 30, type: "snow_shoe_ws").isImportable)
    }

    @Test func newerSportsMatchAcrossServices() {
        let expected: [(ActivityKind, garmin: [String], strava: [String])] = [
            (.elliptical, ["elliptical"], ["Elliptical"]),
            (.stairClimbing, ["stair_climbing", "floor_climbing"], ["StairStepper"]),
            (.pilates, ["pilates"], ["Pilates"]),
            (.crossCountrySkiing, ["cross_country_skiing_ws", "skate_skiing_ws"], ["NordicSki"]),
            (.downhillSkiing, ["resort_skiing", "backcountry_skiing"], ["AlpineSki", "BackcountrySki"]),
            (.snowboarding, ["resort_snowboarding", "backcountry_snowboarding"], ["Snowboard"]),
            (.tennis, ["tennis", "tennis_v2"], ["Tennis"]),
            (.pickleball, ["pickleball"], ["Pickleball"]),
            (.golf, ["golf"], ["Golf"]),
            (.climbing, ["rock_climbing", "indoor_climbing", "bouldering"], ["RockClimbing"]),
            (.soccer, ["soccer"], ["Soccer"]),
        ]
        for (kind, garmin, strava) in expected {
            for key in garmin { #expect(ActivityKind(garminTypeKey: key) == kind, "\(key)") }
            for type in strava { #expect(ActivityKind(stravaSportType: type) == kind, "\(type)") }
        }
        // Names that contain another sport's, and Garmin's combined type, which could be either.
        for key in ["table_tennis", "platform_tennis", "disc_golf", "waterskiing", "resort_skiing_snowboarding_ws", "backcountry_skiing_snowboarding_ws"] {
            #expect(ActivityKind(garminTypeKey: key) == .other, "\(key)")
        }
        #expect(garmin(9, 0, 30, type: "tennis_v2").typeName == "Tennis")
        #expect(garmin(9, 0, 30, type: "elliptical").isIndoor && !garmin(9, 0, 30, type: "rock_climbing").isIndoor)
        #expect(garmin(9, 0, 30, type: "indoor_climbing").isIndoor)
    }

    @Test func everyKindHasItsOwnIcon() {
        #expect(Set(ActivityKind.allCases.map(\.symbolName)).count == ActivityKind.allCases.count)
    }

    @Test func garminUUIDIsStable() {
        #expect(UUID(garminActivityID: 25_438_445_558) == UUID(garminActivityID: 25_438_445_558))
        #expect(UUID(garminActivityID: 1) != UUID(garminActivityID: 2))
    }
}

@Suite struct StravaGroupingTests {
    let base = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func stravaJoinsTheGroupWithoutMakingItADuplicate() {
        let workout = WorkoutSummary(id: UUID(), kind: .cycling, typeName: "Cycling", start: base, end: base + 3_600,
                                     source: .healthSync)
        let garmin = GarminActivity(id: 1, name: "", typeKey: "road_biking", start: base, duration: 3_600)
        let strava = StravaActivity(id: 2, name: "Morning Ride", sportType: "Ride", start: base + 30, duration: 3_500)
        let activities = DuplicateGroups.activities(from: [.workout(workout), .garmin(garmin), .strava(strava)])
        #expect(activities.count == 1)
        let group = activities[0]
        #expect(group.services == [.appleHealth, .garmin, .strava])
        // Garmin first, Strava last; Garmin has no name here, so Strava's is used.
        #expect(group.records.map(\.service) == [.garmin, .appleHealth, .strava])
        #expect(group.name == "Morning Ride")
        // Apple Health holds only HealthSync's import of the Garmin Activity: Strava's copy doesn't make it a duplicate.
        #expect(!group.needsMerge)
    }

    @Test func stravaOnlyActivityIsItsOwnRow() {
        let strava = StravaActivity(id: 3, name: "Zwift", sportType: "VirtualRide", start: base, duration: 1_800)
        let activities = DuplicateGroups.activities(from: [.strava(strava)])
        #expect(activities.count == 1 && activities[0].services == [.strava] && activities[0].summary.isIndoor)
        #expect(activities[0].id == "strava:3")
    }
}
