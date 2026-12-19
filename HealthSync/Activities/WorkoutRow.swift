import Core
import SwiftUI

struct WorkoutRow: View {
    let workout: WorkoutSummary
    let units: UnitPreferences

    var body: some View {
        HStack(spacing: 12) {
            RouteThumbnail(workout: workout)
                .frame(width: 72, height: 72)
                .clipShape(.rect(cornerRadius: 12))

            VStack(alignment: .leading, spacing: 3) {
                Text(workout.typeName)
                    .font(.headline)
                Text(workout.start.formatted(date: .abbreviated, time: .shortened))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    Text(Format.duration(workout.duration))
                    if let meters = workout.distanceMeters, meters > 0 {
                        Text(Format.distance(meters: meters, units: units))
                    }
                    if let watts = workout.averagePowerWatts {
                        Text("\(Int(watts.rounded())) W")
                    }
                }
                .font(.subheadline.monospacedDigit())
                Text(workout.source.name)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}
