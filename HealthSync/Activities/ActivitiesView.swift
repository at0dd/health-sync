import Core
import SwiftUI

struct ActivitiesView: View {
    @Environment(ActivitiesModel.self) private var model
    @State private var path: [Activity] = []

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $path) {
            List {
                // The chips are the first row, not a fixed bar, so they scroll with the list
                // and pull-to-refresh shows its spinner in the same place wherever you pull from.
                FilterBar()
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                ForEach([model.garminError, model.stravaError].compactMap { $0 }, id: \.self) { message in
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .listRowSeparator(.hidden)
                }
                if model.hasLoaded {
                    let groups = model.activities.groupedByMonth()
                    ForEach(groups) { group in
                        Section {
                            ForEach(group.items) { activity in
                                NavigationLink(value: activity) {
                                    ActivityRow(activity: activity, units: model.units)
                                }
                                .onAppear {
                                    if activity.id == model.activities.last?.id {
                                        Task { await model.loadMore() }
                                    }
                                }
                            }
                        } header: {
                            // The oldest loaded month may continue once more is loaded, so its count isn't known yet.
                            let isComplete = group.id != groups.last?.id || !model.hasMore
                            MonthHeader(month: group.month, count: isComplete ? group.items.count : nil)
                        }
                    }
                    if model.activities.isEmpty, model.hasMore, !model.searchText.isEmpty || model.isFilteringActivities {
                        // A search or Source filter only covers what's loaded; offer to look further back.
                        Button(model.searchText.isEmpty ? "Show Older Activities" : "Search Older Activities") { Task { await model.loadMore() } }
                    }
                } else {
                    PlaceholderRows()
                }
                if model.isLoading {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            .listStyle(.plain)
            .overlay { emptyState }
            .navigationTitle("Activities")
            .searchable(text: $model.searchText, prompt: "Name, type or app")
            .navigationDestination(for: Activity.self) { activity in
                ActivityDetailView(activity: activity)
            }
            .refreshable { await model.refreshAll() }
            #if DEBUG
            // `-OpenFirstRide YES` opens the newest outdoor ride, for screenshots without tapping.
            // With Garmin connected it waits for Garmin's Refresh and opens a ride shown from Garmin.
            .onChange(of: model.activities.map(\.id)) {
                guard path.isEmpty else { return }
                // `-OpenFirstDuplicate YES` opens the newest Activity that needs merging.
                if UserDefaults.standard.bool(forKey: "OpenFirstDuplicate"), model.showsGarmin,
                   let duplicate = model.activities.first(where: { $0.needsMerge && !$0.garminActivities.isEmpty }) {
                    path = [duplicate]
                    return
                }
                // `-OpenActivityNamed "Zwift Race"` opens the newest Activity with that name.
                if let name = UserDefaults.standard.string(forKey: "OpenActivityNamed"),
                   let activity = model.activities.first(where: { $0.name == name }) {
                    path = [activity]
                    return
                }
                guard UserDefaults.standard.bool(forKey: "OpenFirstRide") else { return }
                let rides = model.activities.filter { $0.summary.kind == .cycling && !$0.summary.isIndoor }
                if let ride = model.showsGarmin ? rides.first(where: { $0.primary.service == .garmin }) : rides.first {
                    path = [ride]
                }
            }
            #endif
        }
    }

    @ViewBuilder private var emptyState: some View {
        if let message = model.errorMessage, model.activities.isEmpty {
            ContentUnavailableView("Couldn't Load Workouts", systemImage: "exclamationmark.triangle", description: Text(message))
        } else if model.hasLoaded && model.activities.isEmpty && !model.isLoading && !(model.hasMore && (!model.searchText.isEmpty || model.isFilteringActivities)) {
            if !model.searchText.isEmpty {
                ContentUnavailableView.search(text: model.searchText)
            } else if model.filter.isActive {
                ContentUnavailableView {
                    Label("No Matching Activities", systemImage: "line.3.horizontal.decrease.circle")
                } actions: {
                    Button("Clear Filters") { model.filter = .all }
                }
            } else {
                ContentUnavailableView(
                    "No Activities",
                    systemImage: "heart.text.square",
                    description: Text("Workouts in Apple Health appear here. If you have workouts, check that HealthSync can read them in Settings › Health › Data Access & Devices.")
                )
            }
        }
    }
}

private struct MonthHeader: View {
    let month: Date
    let count: Int?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(month.formatted(.dateTime.month(.wide).year()))
                .font(.headline)
                .foregroundStyle(.primary)
            Spacer()
            if let count {
                Text("\(count) \(count == 1 ? "activity" : "activities")")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// Grey stand-in rows shown until the first page of workouts arrives.
private struct PlaceholderRows: View {
    var body: some View {
        ForEach(0..<8, id: \.self) { _ in
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 12).fill(.fill.tertiary).frame(width: 60, height: 60)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Outdoor Cycling").font(.subheadline.weight(.semibold))
                    Text("42.00 km").font(.title2.weight(.semibold)).fontDesign(.rounded)
                    Text("1:30:00 · 8:00 AM · Garmin Connect").font(.caption)
                }
            }
            .redacted(reason: .placeholder)
            .accessibilityHidden(true)
        }
    }
}

#Preview {
    ActivitiesView()
        .environment(ActivitiesModel.preview)
        .environment(ImportModel.preview)
}
