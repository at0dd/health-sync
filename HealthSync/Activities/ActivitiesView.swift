import Core
import SwiftUI

struct ActivitiesView: View {
    @Environment(ActivitiesModel.self) private var model
    @State private var path: [WorkoutSummary] = []

    var body: some View {
        NavigationStack(path: $path) {
            List {
                ForEach(model.workouts) { workout in
                    NavigationLink(value: workout) {
                        WorkoutRow(workout: workout, units: model.units)
                    }
                    .onAppear {
                        if workout.id == model.workouts.last?.id {
                            Task { await model.loadMore() }
                        }
                    }
                }
                if model.isLoading {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            .listStyle(.plain)
            .overlay { emptyState }
            .safeAreaInset(edge: .top) { FilterBar() }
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
        } else if model.workouts.isEmpty && !model.isLoading {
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

#Preview {
    ActivitiesView()
        .environment(ActivitiesModel.preview)
}
