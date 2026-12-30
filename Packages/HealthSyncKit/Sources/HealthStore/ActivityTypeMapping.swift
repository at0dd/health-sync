#if canImport(HealthKit)
import Core
import HealthKit

/// Maps Apple Health activity types to HealthSync's broad `ActivityKind` and display names.
enum ActivityTypeMapping {
    private static let kinds: [ActivityKind: [HKWorkoutActivityType]] = [
        .cycling: [.cycling, .handCycling],
        .running: [.running],
        .walking: [.walking],
        .hiking: [.hiking],
        .swimming: [.swimming, .swimBikeRun],
        .rowing: [.rowing],
        .paddling: [.paddleSports],
        .strength: [.traditionalStrengthTraining, .functionalStrengthTraining, .coreTraining],
        .yoga: [.yoga],
        .hiit: [.highIntensityIntervalTraining],
    ]

    static let allMappedTypes: [HKWorkoutActivityType] = kinds.values.flatMap { $0 }

    static func activityTypes(for kind: ActivityKind) -> [HKWorkoutActivityType] {
        kinds[kind] ?? []
    }

    static func kind(for type: HKWorkoutActivityType) -> ActivityKind {
        kinds.first { $0.value.contains(type) }?.key ?? .other
    }

    static func name(for type: HKWorkoutActivityType, indoor: Bool) -> String {
        let base: String = switch type {
        case .cycling: "Cycling"
        case .handCycling: "Hand Cycling"
        case .running: "Running"
        case .walking: "Walking"
        case .hiking: "Hiking"
        case .swimming: "Swimming"
        case .swimBikeRun: "Multisport"
        case .rowing: "Rowing"
        case .paddleSports: "Paddling"
        case .traditionalStrengthTraining: "Strength Training"
        case .functionalStrengthTraining: "Functional Strength Training"
        case .coreTraining: "Core Training"
        case .yoga: "Yoga"
        case .elliptical: "Elliptical"
        case .highIntensityIntervalTraining: "HIIT"
        case .crossCountrySkiing: "Cross-Country Skiing"
        case .downhillSkiing: "Downhill Skiing"
        case .snowboarding: "Snowboarding"
        case .soccer: "Soccer"
        case .tennis: "Tennis"
        case .golf: "Golf"
        case .stairClimbing: "Stair Climbing"
        case .mixedCardio: "Mixed Cardio"
        default: "Workout"
        }
        let showsIndoor = indoor && [.cycling, .running, .walking, .rowing].contains(type)
        return showsIndoor ? "Indoor \(base)" : base
    }
}
#endif
