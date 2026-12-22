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
                    Label(name(entry), systemImage: entry == MergePriority.garmin ? Service.garmin.symbolName : Service.appleHealth.symbolName)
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

    private func name(_ entry: String) -> String {
        if entry == MergePriority.garmin { return "Garmin (FIT file)" }
        return activities.sourceApps.first { $0.bundleIdentifier == entry }?.name ?? entry
    }

    /// The saved order, then Source Apps not in it yet. HealthSync itself ranks as Garmin, so it isn't listed.
    static func entries(priority: MergePriority, sourceApps: [SourceApp]) -> [String] {
        var entries = priority.order
        if !entries.contains(MergePriority.garmin) { entries.insert(MergePriority.garmin, at: 0) }
        for app in sourceApps where app != .healthSync && !entries.contains(app.bundleIdentifier) {
            entries.append(app.bundleIdentifier)
        }
        return entries
    }
}
