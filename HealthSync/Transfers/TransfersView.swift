import SwiftUI

/// Imports and their progress, plus warnings about the Garmin key and Garmin Connect's own sync.
/// Uploads, Auto-Sync, duplicates to review and the Cleanup Checklist arrive in later milestones.
struct TransfersView: View {
    @Environment(GarminConnection.self) private var garmin
    @Environment(ImportModel.self) private var imports
    @Environment(AppRouter.self) private var router
    @State private var showingKeySheet = false
    @State private var showingImport = false

    var body: some View {
        NavigationStack {
            List {
                if garmin.status().needsAttention {
                    Section {
                        GarminKeyWarning { showingKeySheet = true }
                    }
                }
                if imports.garminConnectStillSyncing {
                    Section {
                        GarminConnectSyncWarning()
                    }
                }
                Section {
                    if garmin.hasKey {
                        if !imports.state.items.isEmpty {
                            ImportStatus()
                        }
                        Button("Import from Garmin", systemImage: "arrow.down.circle") { showingImport = true }
                            .disabled(imports.hasPending || garmin.activityService() == nil)
                    } else {
                        Text("Connect Garmin to import your rides into Apple Health with power and cadence.")
                            .foregroundStyle(.secondary)
                        Button("Connect Garmin", systemImage: "link") { router.openGarminSettings() }
                    }
                } header: {
                    Text("Garmin")
                } footer: {
                    if garmin.hasKey && !imports.hasPending {
                        Text("Choose a date range, check what will be imported, then save it to Apple Health. Imports run while HealthSync is open and continue next time if interrupted.")
                    }
                }
            }
            .navigationTitle("Transfers")
            .sheet(isPresented: $showingKeySheet) { GarminKeySheet() }
            .sheet(isPresented: $showingImport) { GarminImportSheet() }
            .task { await imports.checkGarminConnectSync() }
            // A finished Import's result stays until the user leaves this tab.
            .onDisappear { Task { await imports.clearFinished() } }
            #if DEBUG
            .onAppear { if UserDefaults.standard.bool(forKey: "ShowImportPreview") && imports.state.items.isEmpty { showingImport = true } }
            #endif
        }
    }
}

/// Progress of the current Import, why it paused, or how the last one went.
private struct ImportStatus: View {
    @Environment(ImportModel.self) private var imports
    @Environment(GarminConnection.self) private var garmin
    @State private var confirmingCancel = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if imports.hasPending {
                Text("Importing \(imports.finishedCount) of \(imports.total)")
                    .font(.headline)
                ProgressView(value: Double(imports.finishedCount), total: Double(max(imports.total, 1)))
                if let pause = imports.pause {
                    Label(pause.message, systemImage: "pause.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.orange)
                } else if let current = imports.current {
                    Text("\(current.name.isEmpty ? current.typeName : current.name) · \(current.start.formatted(date: .abbreviated, time: .omitted))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else if garmin.activityService() == nil {
                    Text("Paused until Garmin is connected again.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                HStack {
                    if imports.pause != nil, imports.pause != .keyRejected {
                        Button("Try Again") { imports.resume() }
                            .buttonStyle(.glass)
                    }
                    Button("Stop Import", role: .destructive) { confirmingCancel = true }
                        .buttonStyle(.glass)
                }
            } else {
                Label("Imported \(imports.state.importedCount) \(imports.state.importedCount == 1 ? "activity" : "activities") to Apple Health",
                      systemImage: "checkmark.circle.fill")
                    .font(.headline)
                    .foregroundStyle(.green)
                let failed = imports.state.failed
                if !failed.isEmpty {
                    DisclosureGroup("\(failed.count) couldn't be imported") {
                        ForEach(failed) { item in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.activity.name.isEmpty ? item.activity.typeName : item.activity.name)
                                if case .failed(let message) = item.status {
                                    Text(message).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .foregroundStyle(.orange)
                }
            }
        }
        .padding(.vertical, 4)
        .buttonBorderShape(.capsule)
        .confirmationDialog("Stop importing?", isPresented: $confirmingCancel, titleVisibility: .visible) {
            Button("Stop Import", role: .destructive) { Task { await imports.cancel() } }
        } message: {
            Text("Activities already imported stay in Apple Health. The rest won't be imported.")
        }
    }
}

/// Shown when Garmin Connect saved a Workout to Apple Health after HealthSync started importing.
struct GarminConnectSyncWarning: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Garmin Connect Is Still Saving Workouts", systemImage: "square.on.square.fill")
                .font(.headline)
                .foregroundStyle(.orange)
            Text("HealthSync now saves your Garmin rides with power and cadence, so Garmin Connect's copies become duplicates. In the Garmin Connect app, open **More › Settings › Connected Apps › Apple Health** and turn off sharing of **activities**. Steps, sleep and other data can stay on.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }
}

/// Shown when the Garmin key is expiring soon, has expired or was rejected.
struct GarminKeyWarning: View {
    @Environment(GarminConnection.self) private var garmin
    let replaceKey: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: "key.fill")
                .font(.headline)
                .foregroundStyle(isUrgent ? .red : .orange)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button("Replace Key", action: replaceKey)
                .buttonStyle(.glassProminent)
        }
        .padding(.vertical, 4)
    }

    private var isUrgent: Bool {
        switch garmin.status() {
        case .rejected, .expired: true
        default: false
        }
    }

    private var title: String {
        switch garmin.status() {
        case .rejected: "Garmin Key Rejected"
        case .expired: "Garmin Key Expired"
        case .expiringSoon(let days): days == 1 ? "Garmin Key Expires Tomorrow" : "Garmin Key Expires in \(days) Days"
        default: ""
        }
    }

    private var message: String {
        switch garmin.status() {
        case .rejected, .expired: "HealthSync can't reach Garmin until you add a new key. Create one in Garmin Connect › Settings › Personal API Token."
        default: "Create a new key in Garmin Connect › Settings › Personal API Token before this one runs out."
        }
    }
}
