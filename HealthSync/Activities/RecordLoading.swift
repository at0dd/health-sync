import Core
import SwiftUI

extension ActivitiesModel {
    /// A record's Measurements and route: a Garmin Activity's from its FIT file and a Strava Activity's
    /// from its streams (both downloaded and kept in memory only), a Workout's from Apple Health.
    func recordData(_ record: ActivityRecord) async throws -> RecordData {
        switch record {
        case .garmin(let activity):
            let recording = try await garminRecording(for: activity.id)
            return RecordData(summary: activity.summary, measurements: recording.measurements, route: recording.route,
                              pauses: recording.pauses, laps: recording.laps, swim: recording.swim)
        case .strava(let activity):
            let recording = try await stravaRecording(for: activity)
            var summary = activity.summary
            summary.activeEnergyKilocalories = recording.activeEnergyKilocalories
            return RecordData(summary: summary, measurements: recording.measurements, route: recording.route, laps: recording.laps ?? [])
        case .workout(let workout):
            async let measurements = store.measurements(for: workout.id)
            async let route = store.route(for: workout.id)
            async let pauses = store.pauses(for: workout.id)
            async let laps = store.laps(for: workout.id)
            async let swim = store.swim(for: workout.id)
            return RecordData(summary: workout, measurements: try await measurements, route: try await route,
                              pauses: try await pauses, laps: try await laps, swim: try await swim)
        }
    }
}

/// How a record is named and coloured wherever records are compared.
enum RecordStyle {
    /// "Garmin", "Strava", "Garmin Connect", "Apple Watch", "Merged" or "Apple Health" (HealthSync's own import).
    static func label(_ record: ActivityRecord) -> String {
        switch record {
        case .garmin: Service.garmin.displayName
        case .strava: Service.strava.displayName
        case .workout(let workout) where workout.isMerge: "Merged"
        case .workout(let workout) where workout.source == .healthSync: "Apple Health"
        case .workout(let workout): workout.source.name
        }
    }

    private static let palette: [Color] = [.pink, .green, .brown, .cyan, .indigo, .mint]

    /// Garmin is always blue, Strava its orange and HealthSync's merge purple; other Source Apps take
    /// the next free colour.
    static func color(_ record: ActivityRecord, among records: [ActivityRecord]) -> Color {
        switch record {
        case .garmin: return .blue
        case .strava: return StravaSettingsView.stravaOrange
        case .workout(let workout) where workout.source == .healthSync: return workout.isMerge ? .purple : .teal
        case .workout:
            let others = records.filter {
                if case .workout(let workout) = $0 { workout.source != .healthSync } else { false }
            }
            let index = others.firstIndex(of: record) ?? 0
            return palette[index % palette.count]
        }
    }

    static func symbol(_ record: ActivityRecord) -> String {
        record.service.symbolName
    }
}

/// "Replaces Garmin Connect's copy. Heart rate from Apple Watch; the rest from Garmin."
enum MergeDescription {
    static func text(_ request: MergeRequest, has: (ActivityRecord, MergePart) -> Bool = { $0.likelyHas($1) }) -> String {
        let replaced = request.replacedWorkouts.map(\.source.name).uniqued()
        var sentences: [String] = []
        if !replaced.isEmpty {
            sentences.append("Replaces \(copies(of: replaced)).")
        }
        var bySource: [String: [MergePart]] = [:]
        var order: [String] = []
        for part in MergePart.allCases {
            guard let record = request.source(for: part, has: has) else { continue }
            let label = RecordStyle.label(record)
            if bySource[label] == nil { order.append(label) }
            bySource[label, default: []].append(part)
        }
        if order.count == 1 {
            sentences.append("Everything from \(order[0]).")
        } else if let main = order.max(by: { bySource[$0]!.count < bySource[$1]!.count }) {
            let rest = order.filter { $0 != main }.map { label in
                "\(bySource[label]!.map(\.shortName).formatted(.list(type: .and)).capitalizedFirst) from \(label)"
            }
            sentences.append(rest.joined(separator: "; ") + "; the rest from \(main).")
        }
        return sentences.joined(separator: " ")
    }
}

/// "Garmin Connect's copy", or "the copies from Garmin Connect and Apple Watch".
func copies(of sourceNames: [String]) -> String {
    let names = sourceNames.uniqued()
    return names.count == 1 ? "\(names[0])'s copy" : "the copies from \(names.formatted(.list(type: .and)))"
}

extension MergePart {
    var shortName: String {
        switch self {
        case .totals: "times and totals"
        case .heartRate: "heart rate"
        case .power: "power"
        case .cadence: "cadence"
        case .speed: "speed"
        case .route: "route"
        }
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
