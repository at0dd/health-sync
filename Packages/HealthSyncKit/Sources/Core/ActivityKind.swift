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
    case yoga
    case hiit
    case elliptical
    case stairClimbing
    case pilates
    case crossCountrySkiing
    case downhillSkiing
    case snowboarding
    case tennis
    case pickleball
    case golf
    case climbing
    case soccer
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
        case .yoga: "Yoga"
        case .hiit: "HIIT"
        case .elliptical: "Elliptical"
        case .stairClimbing: "Stair Climbing"
        case .pilates: "Pilates"
        case .crossCountrySkiing: "Cross-Country Skiing"
        case .downhillSkiing: "Downhill Skiing"
        case .snowboarding: "Snowboarding"
        case .tennis: "Tennis"
        case .pickleball: "Pickleball"
        case .golf: "Golf"
        case .climbing: "Climbing"
        case .soccer: "Soccer"
        case .other: "Other"
        }
    }

    /// Whether HealthSync can save this type to Apple Health. Other can't be: the Workout would lose its
    /// real type (docs/design.md › Activity types).
    public var isImportable: Bool { self != .other }

    /// Done indoors unless a Service says otherwise.
    var isUsuallyIndoor: Bool {
        [.strength, .yoga, .hiit, .elliptical, .stairClimbing, .pilates].contains(self)
    }

    /// Speed is shown as pace: time per kilometre or mile, or per 100 m or yards for swimming.
    public var showsPace: Bool { countsSteps || self == .swimming }

    /// Cadence is steps a minute, counting both feet. Garmin's files and Strava count one foot, so it's
    /// doubled where they're read.
    public var countsSteps: Bool { [.running, .walking, .hiking].contains(self) }

    /// Steps or strokes a minute, otherwise revolutions.
    public var cadenceUnitSymbol: String {
        countsSteps || [.swimming, .rowing, .paddling].contains(self) ? "spm" : "rpm"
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
        case .yoga: "figure.yoga"
        case .hiit: "figure.highintensity.intervaltraining"
        case .elliptical: "figure.elliptical"
        case .stairClimbing: "figure.stairs"
        case .pilates: "figure.pilates"
        case .crossCountrySkiing: "figure.skiing.crosscountry"
        case .downhillSkiing: "figure.skiing.downhill"
        case .snowboarding: "figure.snowboarding"
        case .tennis: "figure.tennis"
        case .pickleball: "figure.pickleball"
        case .golf: "figure.golf"
        case .climbing: "figure.climbing"
        case .soccer: "figure.outdoor.soccer"
        case .other: "figure.mixed.cardio"
        }
    }
}
