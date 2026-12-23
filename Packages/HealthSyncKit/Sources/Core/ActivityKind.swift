/// The broad kind of an Activity. Duplicate Groups only form between Activities of the same kind,
/// so every kind of cycling (road, indoor, virtual) is just `.cycling`.
public enum ActivityKind: String, CaseIterable, Codable, Sendable, Hashable {
    case cycling
    case running
    case walking
    case hiking
    case swimming
    case rowing
    /// Stand-up paddleboarding, kayaking and canoeing: Apple Health's Paddle Sports.
    case paddling
    case strength
    case other

    public var displayName: String {
        switch self {
        case .cycling: "Cycling"
        case .running: "Running"
        case .walking: "Walking"
        case .hiking: "Hiking"
        case .swimming: "Swimming"
        case .rowing: "Rowing"
        case .paddling: "Paddling"
        case .strength: "Strength"
        case .other: "Other"
        }
    }

    /// SF Symbol name used when an Activity has no route to draw.
    public var symbolName: String {
        switch self {
        case .cycling: "figure.outdoor.cycle"
        case .running: "figure.run"
        case .walking: "figure.walk"
        case .hiking: "figure.hiking"
        case .swimming: "figure.pool.swim"
        case .rowing: "figure.rower"
        case .paddling: "oar.2.crossed"
        case .strength: "figure.strengthtraining.traditional"
        case .other: "figure.mixed.cardio"
        }
    }
}
