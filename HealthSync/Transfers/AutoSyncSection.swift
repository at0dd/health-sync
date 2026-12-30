import Core
import SwiftUI

/// Transfers › Auto-Sync: whether it's on, its last run, Sync Now, and activities waiting to be merged.
struct AutoSyncSection: View {
    @Environment(AutoSyncModel.self) private var autoSync
    @Environment(AppRouter.self) private var router
    @State private var reviewing: ReviewRange?

    var body: some View {
        Section {
            if autoSync.isOn {
                status
                if !autoSync.needsReview.isEmpty {
                    needsReview
                }
                Button("Sync Now", systemImage: "arrow.triangle.2.circlepath") {
                    Task { await autoSync.syncNow() }
                }
                .disabled(autoSync.isChecking)
            } else {
                Text("Import new Garmin activities into Apple Health and upload them to Strava without opening a Preview each time.")
                    .foregroundStyle(.secondary)
                Button("Set Up Auto-Sync", systemImage: "arrow.triangle.2.circlepath") { router.openAutoSyncSettings() }
            }
        } header: {
            Text("Auto-Sync")
        } footer: {
            if autoSync.isOn {
                Text("Runs when HealthSync opens, for activities from \(autoSync.since.formatted(date: .abbreviated, time: .omitted)) on. Change this in Settings › Auto-Sync.")
            }
        }
        .sheet(item: $reviewing) { range in
            NavigationStack {
                ImportPreviewView(range: range.interval) {
                    reviewing = nil
                    Task { await autoSync.syncNow() }
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { reviewing = nil } }
                }
            }
        }
    }

    @ViewBuilder private var status: some View {
        if autoSync.isChecking {
            HStack(spacing: 10) {
                ProgressView()
                Text("Checking for new activities…")
                    .foregroundStyle(.secondary)
            }
        } else if let problem = autoSync.problem {
            Label(problem, systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline)
                .foregroundStyle(.orange)
        } else if let lastChecked = autoSync.lastChecked {
            VStack(alignment: .leading, spacing: 2) {
                Label(headline, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.primary, .green)
                Text("Checked \(lastChecked.formatted(.relative(presentation: .named)))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        } else {
            Text("Waiting to check for new activities.")
                .foregroundStyle(.secondary)
        }
    }

    /// "Up to date", or what the last run queued.
    private var headline: String {
        switch autoSync.lastQueued ?? 0 {
        case 0: "Up to date"
        case 1: "Found 1 new activity"
        case let count: "Found \(count) new activities"
        }
    }

    private var needsReview: some View {
        let rides = autoSync.needsReview
        let sources = Set(rides.flatMap { $0.workouts.map(\.source.name) }).sorted()
        return VStack(alignment: .leading, spacing: 8) {
            Label(rides.count == 1 ? "1 Activity to Review" : "\(rides.count) Activities to Review", systemImage: "square.on.square.fill")
                .font(.headline)
                .foregroundStyle(.orange)
            Text("Already in Apple Health from \(sources.formatted(.list(type: .and))). Merging replaces the other copies, so Auto-Sync leaves that to you.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button("Review") { reviewing = ReviewRange(rides.map(\.activity)) }
                .buttonStyle(.glass)
        }
        .padding(.vertical, 4)
    }
}

/// The span of the activities to review, for the Garmin Preview.
private struct ReviewRange: Identifiable {
    let interval: DateInterval
    var id: Date { interval.start }

    init(_ rides: [GarminActivity]) {
        let start = rides.map(\.start).min() ?? .now
        let end = rides.map(\.end).max() ?? .now
        interval = DateInterval(start: start.addingTimeInterval(-60), end: max(end, start).addingTimeInterval(60))
    }
}
