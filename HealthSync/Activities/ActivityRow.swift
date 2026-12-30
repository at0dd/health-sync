import Core
import SwiftUI

/// One Activity in the list, laid out like Apple's Fitness app: name, a large figure in the
/// activity's colour, then the details, with an icon for each Service that has a copy.
struct ActivityRow: View {
    let activity: Activity
    let units: UnitPreferences

    private var summary: WorkoutSummary { activity.summary }

    var body: some View {
        HStack(spacing: 12) {
            RouteThumbnail(workout: activity.routeWorkout ?? summary, size: 60)
                .clipShape(.rect(cornerRadius: 12))

            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline) {
                    Text(activity.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text(Format.relativeDay(activity.start))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Text(headline)
                    .font(.title2.weight(.semibold))
                    .fontDesign(.rounded)
                    .monospacedDigit()
                    .foregroundStyle(summary.kind.color)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(details)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    ServiceIcons(activity: activity)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var hasDistance: Bool { (summary.distanceMeters ?? 0) > 0 }

    /// Distance when there is one, otherwise duration.
    private var headline: String {
        if hasDistance, let meters = summary.distanceMeters {
            return Format.distance(meters: meters, units: units)
        }
        return Format.duration(summary.activeDuration)
    }

    private var details: String {
        var parts: [String] = []
        if hasDistance { parts.append(Format.duration(summary.activeDuration)) }
        if let watts = summary.averagePowerWatts { parts.append("\(Int(watts.rounded())) W") }
        parts.append(activity.start.formatted(date: .omitted, time: .shortened))
        // Apple Health's Source Apps; an Activity not in Apple Health names its Services ("Garmin, Strava").
        let apps = activity.workouts.map(\.source.name).uniqued()
        let services = activity.services.filter { $0 != .appleHealth }.map(\.displayName)
        parts.append((apps.isEmpty ? services : apps).joined(separator: ", "))
        return parts.joined(separator: " · ")
    }
}

/// Small icons for the Services holding a copy, plus a warning when Apple Health has duplicates.
struct ServiceIcons: View {
    let activity: Activity

    var body: some View {
        HStack(spacing: 3) {
            if activity.hasDuplicateWorkouts {
                Image(systemName: "square.on.square.fill")
                    .foregroundStyle(.orange)
                    .accessibilityLabel("Possible duplicate in Apple Health")
            }
            ForEach(activity.services, id: \.self) { service in
                Image(systemName: service.symbolName)
                    .foregroundStyle(service.color)
                    .accessibilityLabel(service.displayName)
            }
        }
        .font(.caption2)
    }
}

extension Service {
    var symbolName: String {
        switch self {
        case .appleHealth: "heart.fill"
        case .garmin: "g.circle.fill"
        case .strava: "s.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .appleHealth: .pink
        case .garmin: .blue
        case .strava: StravaSettingsView.stravaOrange
        }
    }
}

extension Array where Element: Hashable {
    /// The elements in order, without repeats.
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
