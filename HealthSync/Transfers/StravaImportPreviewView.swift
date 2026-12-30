import Core
import SwiftUI

/// Strava's Preview: New Activities (each can be turned off), and Skipped ones with reasons.
/// Only Activities that are only on Strava are imported.
struct StravaImportPreviewView: View {
    let range: DateInterval
    let onImported: () -> Void
    @Environment(ImportModel.self) private var imports
    @Environment(ActivitiesModel.self) private var activities
    @State private var preview: StravaImportPreview?
    @State private var loadError: String?
    @State private var selected: Set<Int64> = []
    @State private var isStarting = false
    @State private var startError: String?

    var body: some View {
        Group {
            if let preview {
                if preview.isEmpty {
                    ContentUnavailableView("No Strava Activities", systemImage: "calendar",
                                           description: Text("Strava has no activities in this range."))
                } else {
                    list(preview)
                }
            } else if let loadError {
                ContentUnavailableView {
                    Label("Couldn't Check Strava", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(loadError)
                } actions: {
                    Button("Try Again") { Task { await load() } }
                }
            } else {
                ProgressView("Checking Strava and Apple Health…")
            }
        }
        .navigationTitle("Preview")
        .navigationBarTitleDisplayMode(.inline)
        .task { if preview == nil { await load() } }
        .alert("Couldn't Start Import", isPresented: Binding(get: { startError != nil }, set: { if !$0 { startError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(startError ?? "")
        }
    }

    private func list(_ preview: StravaImportPreview) -> some View {
        List {
            if !preview.new.isEmpty && !preview.seesOtherAppsWorkouts {
                Section {
                    Label {
                        Text("HealthSync can't see any workouts from other apps in these dates. If Garmin Connect, RunGap or your Apple Watch saved these activities to Apple Health, they'll be imported twice. Check that HealthSync can read Workouts in **Settings › Privacy & Security › Health › HealthSync**.")
                            .font(.subheadline)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                }
            }
            if !preview.new.isEmpty {
                Section {
                    ForEach(preview.new) { activity in
                        Toggle(isOn: Binding(
                            get: { selected.contains(activity.id) },
                            set: { if $0 { selected.insert(activity.id) } else { selected.remove(activity.id) } }
                        )) {
                            StravaActivityRow(activity: activity, units: activities.units)
                        }
                    }
                } header: {
                    HStack {
                        Text("Only on Strava · \(preview.new.count)")
                        Spacer()
                        Button(selected.count == preview.new.count ? "Select None" : "Select All") {
                            selected = selected.count == preview.new.count ? [] : Set(preview.new.map(\.id))
                        }
                        .font(.subheadline)
                        .textCase(nil)
                    }
                } footer: {
                    Text("Saved to Apple Health with whatever Strava recorded: heart rate, power, cadence, speed and route. Names stay in HealthSync.")
                }
            }
            if !preview.skipped.isEmpty {
                Section("Skipped · \(preview.skipped.count)") {
                    ForEach(preview.skipped) { skipped in
                        VStack(alignment: .leading, spacing: 2) {
                            StravaActivityRow(activity: skipped.activity, units: activities.units)
                            Text(skipped.reason.message)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            Button {
                Task { await startImport(preview) }
            } label: {
                Group {
                    if isStarting {
                        ProgressView()
                    } else {
                        Text(selected.isEmpty ? "Nothing Selected" : "Import \(selected.count) to Apple Health")
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
            .buttonStyle(.glassProminent)
            .disabled(selected.isEmpty || isStarting)
            .padding()
        }
    }

    private func load() async {
        loadError = nil
        do {
            let result = try await imports.buildStravaPreview(range: range)
            preview = result
            selected = Set(result.new.map(\.id))
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "AutoImport") { await startImport(result) }
            #endif
        } catch is CancellationError {
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func startImport(_ preview: StravaImportPreview) async {
        isStarting = true
        defer { isStarting = false }
        do {
            try await imports.start(strava: preview.new.filter { selected.contains($0.id) })
            onImported()
        } catch {
            startError = error.localizedDescription
        }
    }
}

/// A Strava Activity's name, date, distance and duration.
struct StravaActivityRow: View {
    let activity: StravaActivity
    let units: UnitPreferences

    var body: some View {
        SummaryRow(title: activity.name.isEmpty ? activity.typeName : activity.name, summary: activity.summary, units: units)
    }
}
