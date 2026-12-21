import Core
import SwiftUI

struct ActivitiesView: View {
    @Environment(ActivitiesModel.self) private var model
    @State private var path: [WorkoutSummary] = []

    var body: some View {
        NavigationStack(path: $path) {
            List {
                // The chips are the first row, not a fixed bar, so they scroll with the list
                // and pull-to-refresh shows its spinner in the same place wherever you pull from.
                FilterBar()
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                if model.hasLoaded {
                    let groups = model.workouts.groupedByMonth()
                    ForEach(groups) { group in
                        Section {
                            ForEach(group.workouts) { workout in
                                NavigationLink(value: workout) {
                                    WorkoutRow(workout: workout, units: model.units)
                                }
                                .onAppear {
                                    if workout.id == model.workouts.last?.id {
                                        Task { await model.loadMore() }
                                    }
                                }
                            }
                        } header: {
                            // The oldest loaded month may continue on the next page, so its count isn't known yet.
                            let isComplete = group.id != groups.last?.id || !model.hasMore
                            MonthHeader(month: group.month, count: isComplete ? group.workouts.count : nil)
                        }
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
            .navigationDestination(for: WorkoutSummary.self) { workout in
                WorkoutDetailView(workout: workout)
            }
            .refreshable { await model.reload() }
            .task { await model.start() }
            #if DEBUG
            // `-OpenFirstRide YES` opens the newest outdoor ride, for screenshots without tapping.
            .onChange(of: model.workouts.isEmpty) {
                if UserDefaults.standard.bool(forKey: "OpenFirstRide"), path.isEmpty,
                   let ride = model.workouts.first(where: { $0.kind == .cycling && !$0.isIndoor }) {
                    path = [ride]
                }
            }
            #endif
        }
    }

    @ViewBuilder private var emptyState: some View {
        if let message = model.errorMessage, model.workouts.isEmpty {
            ContentUnavailableView("Couldn't Load Workouts", systemImage: "exclamationmark.triangle", description: Text(message))
        } else if model.hasLoaded && model.workouts.isEmpty && !model.isLoading {
            if model.filter.isActive {
                ContentUnavailableView {
                    Label("No Matching Workouts", systemImage: "line.3.horizontal.decrease.circle")
                } actions: {
                    Button("Clear Filters") { model.filter = .all }
                }
            } else {
                ContentUnavailableView(
                    "No Workouts",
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
                Text("\(count) \(count == 1 ? "workout" : "workouts")")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// Grey stand-in rows shown until the first page of workouts arrives.
private struct PlaceholderRows: View {
    private static let sample = WorkoutSummary(
        id: UUID(), kind: .cycling, typeName: "Outdoor Cycling",
        start: .now, end: .now.addingTimeInterval(5_400),
        source: SourceApp(bundleIdentifier: "placeholder", name: "Garmin Connect"),
        distanceMeters: 42_000
    )

    var body: some View {
        ForEach(0..<8, id: \.self) { _ in
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 12).fill(.fill.tertiary).frame(width: 60, height: 60)
                VStack(alignment: .leading, spacing: 1) {
                    Text(Self.sample.typeName).font(.subheadline.weight(.semibold))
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
}
