import Core
import SwiftUI

/// One workout in the Activities list, laid out like Apple's Fitness app:
/// type, a large figure in the activity's colour, then the details.
struct WorkoutRow: View {
    let workout: WorkoutSummary
    let units: UnitPreferences

    var body: some View {
        HStack(spacing: 12) {
            RouteThumbnail(workout: workout, size: 60)
                .clipShape(.rect(cornerRadius: 12))

            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline) {
                    Text(workout.typeName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text(Format.relativeDay(workout.start))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Text(headline)
                    .font(.title2.weight(.semibold))
                    .fontDesign(.rounded)
                    .monospacedDigit()
                    .foregroundStyle(workout.kind.color)
                    .lineLimit(1)
                Text(details)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var hasDistance: Bool { (workout.distanceMeters ?? 0) > 0 }

    /// Distance when there is one, otherwise duration.
    private var headline: String {
        if hasDistance, let meters = workout.distanceMeters {
            return Format.distance(meters: meters, units: units)
        }
        return Format.duration(workout.duration)
    }

    private var details: String {
        var parts: [String] = []
        if hasDistance { parts.append(Format.duration(workout.duration)) }
        if let watts = workout.averagePowerWatts { parts.append("\(Int(watts.rounded())) W") }
        parts.append(workout.start.formatted(date: .omitted, time: .shortened))
        parts.append(workout.source.name)
        return parts.joined(separator: " · ")
    }
}
