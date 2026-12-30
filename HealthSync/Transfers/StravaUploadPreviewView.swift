import Core
import SwiftUI

/// The Upload Preview: HealthSync's Workouts missing on Strava (each can be turned off), and Skipped ones
/// with reasons. Strava can't delete or merge, so a Workout it already has is never sent again.
struct StravaUploadPreviewView: View {
    let range: DateInterval
    let onStarted: () -> Void
    @Environment(ImportModel.self) private var imports
    @Environment(ActivitiesModel.self) private var activities
    @State private var preview: StravaUploadPreview?
    @State private var loadError: String?
    @State private var selected: Set<String> = []
    @State private var isStarting = false

    var body: some View {
        Group {
            if let preview {
                if preview.isEmpty {
                    ContentUnavailableView("No Workouts to Upload", systemImage: "calendar",
                                           description: Text("HealthSync hasn't saved any workouts to Apple Health in this range. Import from Garmin first."))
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
                ProgressView("Checking Apple Health and Strava…")
            }
        }
        .navigationTitle("Preview")
        .navigationBarTitleDisplayMode(.inline)
        .task { if preview == nil { await load() } }
    }

    private func list(_ preview: StravaUploadPreview) -> some View {
        List {
            if !preview.new.isEmpty {
                Section {
                    ForEach(preview.new) { request in
                        Toggle(isOn: Binding(
                            get: { selected.contains(request.id) },
                            set: { if $0 { selected.insert(request.id) } else { selected.remove(request.id) } }
                        )) {
                            SummaryRow(title: request.name ?? request.summary.typeName, summary: request.summary, units: activities.units)
                        }
                    }
                } header: {
                    HStack {
                        Text("Not on Strava · \(preview.new.count)")
                        Spacer()
                        Button(selected.count == preview.new.count ? "Select None" : "Select All") {
                            selected = selected.count == preview.new.count ? [] : Set(preview.new.map(\.id))
                        }
                        .font(.subheadline)
                        .textCase(nil)
                    }
                } footer: {
                    Text("Activities imported from Garmin are sent as Garmin's original file. Merged activities are sent as they are in Apple Health. Strava shows them with your usual privacy settings.")
                }
            }
            if !preview.skipped.isEmpty {
                Section("Skipped · \(preview.skipped.count)") {
                    ForEach(preview.skipped) { skipped in
                        VStack(alignment: .leading, spacing: 2) {
                            SummaryRow(title: skipped.title, summary: skipped.workout, units: activities.units)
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
                Task { await startUpload(preview) }
            } label: {
                Group {
                    if isStarting {
                        ProgressView()
                    } else {
                        Text(selected.isEmpty ? "Nothing Selected" : "Upload \(selected.count) to Strava")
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
            let result = try await imports.buildUploadPreview(range: range)
            preview = result
            selected = Set(result.new.map(\.id))
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "AutoUpload") { await startUpload(result) }
            #endif
        } catch is CancellationError {
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func startUpload(_ preview: StravaUploadPreview) async {
        isStarting = true
        defer { isStarting = false }
        await imports.start(uploads: preview.new.filter { selected.contains($0.id) })
        onStarted()
    }
}
