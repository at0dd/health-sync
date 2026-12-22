import Core
import SwiftUI

/// Settings › Merge Priority: which copy a Merge takes each part from, best first.
/// Every Source App that has saved a Workout is listed; drag to reorder.
struct MergePriorityView: View {
    @Environment(ImportModel.self) private var imports
    @Environment(ActivitiesModel.self) private var activities
    @State private var entries: [String] = []

    var body: some View {
        List {
            Section {
                ForEach(entries, id: \.self) { entry in
                    Label(name(entry), systemImage: symbol(entry))
                }
                .onMove { from, to in
                    entries.move(fromOffsets: from, toOffset: to)
                    imports.mergePriority = MergePriority(order: entries)
                }
            } footer: {
                Text("When copies of the same activity are merged, each part (heart rate, power, cadence, speed, route, and times and totals) comes from the first copy in this list that has it. You can still choose differently for each merge.")
            }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle("Merge Priority")
        .task { entries = Self.entries(priority: imports.mergePriority, sourceApps: activities.sourceApps) }
    }

    private func symbol(_ entry: String) -> String {
        switch entry {
        case MergePriority.garmin: Service.garmin.symbolName
        case MergePriority.strava: Service.strava.symbolName
        default: Service.appleHealth.symbolName
        }
    }

    private func name(_ entry: String) -> String {
        if entry == MergePriority.garmin { return Service.garmin.displayName }
        if entry == MergePriority.strava { return Service.strava.displayName }
        return activities.sourceApps.first { $0.bundleIdentifier == entry }?.name ?? entry
    }

    /// The saved order, then Source Apps not in it yet, then Strava unless the user placed it.
    /// HealthSync itself ranks as the Service it imported from, so it isn't listed.
    static func entries(priority: MergePriority, sourceApps: [SourceApp]) -> [String] {
        var entries = priority.order
        if !entries.contains(MergePriority.garmin) { entries.insert(MergePriority.garmin, at: 0) }
        for app in sourceApps where app != .healthSync && !entries.contains(app.bundleIdentifier) {
            entries.append(app.bundleIdentifier)
        }
        if !entries.contains(MergePriority.strava) { entries.append(MergePriority.strava) }
        return entries
    }
}
