import Core
import SwiftUI
import SyncEngine

/// Imports from Garmin and Strava, Uploads to Strava, their progress and history, the Cleanup Checklist,
/// Auto-Sync, plus warnings about the Garmin key, Strava access and Garmin Connect's own sync.
struct TransfersView: View {
    @Environment(GarminConnection.self) private var garmin
    @Environment(ImportModel.self) private var imports
    @Environment(StravaConnection.self) private var strava
    @Environment(AppRouter.self) private var router
    @State private var showingKeySheet = false
    @State private var importing: TransferAction?
    @State private var path: [UUID] = []
    #if DEBUG
    @State private var showedUploadPreview = false
    #endif

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if garmin.status().needsAttention {
                    Section {
                        GarminKeyWarning { showingKeySheet = true }
                    }
                }
                if strava.status.needsAttention {
                    Section {
                        VStack(alignment: .leading, spacing: 10) {
                            Label("Strava Disconnected", systemImage: "exclamationmark.triangle.fill")
                                .font(.headline)
                                .foregroundStyle(.red)
                            Text("Strava no longer allows HealthSync access, for example because it was removed in Strava's settings.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Button("Connect Again") { router.openStravaSettings() }
                                .buttonStyle(.glassProminent)
                        }
                        .padding(.vertical, 4)
                    }
                }
                if imports.garminConnectStillSyncing {
                    Section {
                        GarminConnectSyncWarning()
                    }
                }
                if imports.hasPending {
                    Section {
                        ImportProgress()
                    }
                }
                if garmin.hasKey || strava.token != nil {
                    AutoSyncSection()
                }
                Section {
                    if garmin.hasKey {
                        Button(TransferAction.importGarmin.title, systemImage: "arrow.down.circle") { importing = .importGarmin }
                            .disabled(imports.hasPending || garmin.activityService() == nil)
                    } else {
                        Text("Connect Garmin to import your activities into Apple Health with power and cadence.")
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
                Section {
                    if strava.token != nil {
                        Button(TransferAction.importStrava.title, systemImage: "arrow.down.circle") { importing = .importStrava }
                            .disabled(imports.hasPending || strava.activityService() == nil)
                        Button(TransferAction.uploadStrava.title, systemImage: "arrow.up.circle") { importing = .uploadStrava }
                            .disabled(imports.hasPending || strava.activityService() == nil)
                    } else {
                        Text("Connect Strava to upload your activities there, and to import activities that are only on Strava into Apple Health.")
                            .foregroundStyle(.secondary)
                        Button("Connect Strava", systemImage: "link") { router.openStravaSettings() }
                    }
                } header: {
                    Text("Strava")
                } footer: {
                    if strava.token != nil && !imports.hasPending {
                        Text("Import brings activities recorded only on Strava, such as on Zwift, into Apple Health. Upload sends HealthSync's activities that Strava doesn't have yet.")
                    }
                }

                if !imports.cleanup.isEmpty {
                    CleanupSection()
                }

                let history = imports.state.history
                if !history.isEmpty {
                    Section {
                        ForEach(history) { transfer in
                            NavigationLink(value: transfer.id) {
                                TransferRow(transfer: transfer)
                            }
                            .swipeActions {
                                Button("Clear", systemImage: "xmark", role: .destructive) {
                                    Task { await imports.remove(transfer) }
                                }
                            }
                        }
                    } header: {
                        HStack {
                            Text("History")
                            Spacer()
                            Button("Clear All") { Task { await imports.clearHistory() } }
                                .font(.subheadline)
                                .textCase(nil)
                        }
                    } footer: {
                        Text("Clearing removes a transfer from this list. Its workouts stay in Apple Health and on Strava. Transfers without problems are cleared after 90 days.")
                    }
                }
            }
            .navigationTitle("Transfers")
            .navigationDestination(for: UUID.self) { id in
                TransferDetailView(transferID: id)
            }
            .sheet(isPresented: $showingKeySheet) { GarminKeySheet() }
            .sheet(item: $importing) { ImportSheet(action: $0) }
            .task { await imports.checkGarminConnectSync() }
            #if DEBUG
            .onAppear {
                if UserDefaults.standard.bool(forKey: "ShowImportPreview") && imports.state.transfers.isEmpty { importing = .importGarmin }
                if UserDefaults.standard.bool(forKey: "ShowStravaImportPreview") && imports.state.transfers.isEmpty { importing = .importStrava }
                if UserDefaults.standard.bool(forKey: "ShowStravaUploadPreview") && !imports.hasPending && importing == nil { importing = .uploadStrava }
            }
            // With `-ShowImportPreview -AutoImport`, the Upload Preview opens once the Import has finished.
            .onChange(of: imports.hasPending) { _, pending in
                if !pending && !showedUploadPreview && UserDefaults.standard.bool(forKey: "ShowStravaUploadPreview") {
                    showedUploadPreview = true
                    importing = .uploadStrava
                }
            }
            .onChange(of: imports.state.history.first?.id) { _, id in
                if UserDefaults.standard.bool(forKey: "OpenLatestTransfer"), let id { path = [id] }
            }
            #endif
        }
    }
}

/// One finished Import in the history.
private struct TransferRow: View {
    let transfer: ImportQueue.Transfer

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: transfer.hasFailures ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                .font(.title2)
                .foregroundStyle(transfer.hasFailures ? .orange : .green)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                Text(summary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if transfer.hasFailures {
                    Text("\(Set(transfer.failed.map(\.activityID)).count) couldn't be \(transfer.failed.allSatisfy(\.isUpload) ? "uploaded" : transfer.failed.contains(where: \.isUpload) ? "finished" : "imported")")
                        .font(.subheadline)
                        .foregroundStyle(.orange)
                }
            }
        }
        .padding(.vertical, 2)
    }

    /// "Garmin → Apple Health", "Garmin and Strava → Apple Health", "Garmin → Apple Health and Strava",
    /// "Apple Health → Strava", or "Merged in Apple Health" when every item merged Apple Health's own copies.
    private var title: String {
        let intoHealth = transfer.items.filter { !$0.isUpload }
        guard !intoHealth.isEmpty else { return "Apple Health → Strava" }
        let services = Service.allCases.filter { service in intoHealth.contains { $0.service == service } }
        let destination = transfer.items.contains(where: \.isUpload) ? "Apple Health and Strava" : "Apple Health"
        guard !services.isEmpty else { return "Merged in \(destination)" }
        return "\(services.map(\.displayName).formatted(.list(type: .and))) → \(destination)"
    }

    /// "2 activities · Dec 22 at 11:18 AM" when each went everywhere the title says, otherwise
    /// "2 imported · 1 merged · 1 uploaded · Dec 22 at 11:18 AM"; starting with "Auto-Sync" when it queued them.
    private var summary: String {
        let merged = transfer.imported.filter(\.isMerge).count
        let uploaded = transfer.imported.filter(\.isUpload).count
        let imported = transfer.imported.count - merged - uploaded
        let onlyUploads = transfer.items.allSatisfy(\.isUpload)
        var parts: [String] = []
        let saved = Set(transfer.imported.filter { !$0.isUpload }.map(\.activityID))
        if !saved.isEmpty, saved == Set(transfer.imported.filter(\.isUpload).map(\.activityID)) {
            parts.append(saved.count == 1 ? "1 activity" : "\(saved.count) activities")
        } else {
            if imported > 0 || (merged == 0 && !onlyUploads) { parts.append("\(imported) imported") }
            if merged > 0 { parts.append("\(merged) merged") }
            if uploaded > 0 || onlyUploads { parts.append("\(uploaded) uploaded") }
        }
        parts.append(transfer.created.formatted(date: .abbreviated, time: .shortened))
        if transfer.isAutoSync == true { parts.insert("Auto-Sync", at: 0) }
        return parts.joined(separator: " · ")
    }
}

/// Other apps' Workouts replaced by a Merge, for the user to delete in the Health app.
/// Each disappears by itself once it's deleted there.
private struct CleanupSection: View {
    @Environment(ImportModel.self) private var imports
    @Environment(ActivitiesModel.self) private var activities
    @Environment(\.openURL) private var openURL

    var body: some View {
        Section {
            ForEach(imports.cleanup) { item in
                SummaryRow(title: item.workout.source.name, summary: item.workout, units: activities.units)
                    .swipeActions {
                        Button("Keep", systemImage: "xmark") { Task { await imports.dismissCleanup(item) } }
                    }
            }
            Button("Open Health App", systemImage: "heart.text.square") {
                if let url = URL(string: "x-apple-health://") { openURL(url) }
            }
        } header: {
            Text("Cleanup Checklist · \(imports.cleanup.count)")
        } footer: {
            Text("These were replaced by merged workouts. Apple doesn't let apps delete other apps' workouts, so delete them in the Health app: Browse › Activity › Workouts › Show All Data, then swipe left. Each disappears from this list once it's deleted. Swipe left here to keep one instead.")
        }
    }
}

/// Progress of the running Import, or why it paused.
private struct ImportProgress: View {
    @Environment(ImportModel.self) private var imports
    @State private var confirmingCancel = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(verb) \(imports.finishedCount) of \(imports.total)")
                .font(.headline)
            ProgressView(value: imports.progress)
            if let pause = imports.pause {
                Label(pause.message, systemImage: "pause.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.orange)
            } else if let current = imports.current {
                Text("\(current.title) · \(current.summary.start.formatted(date: .abbreviated, time: .omitted))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if let service = imports.waitingFor {
                Text("Paused until \(service.displayName) is connected again.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            HStack {
                if let pause = imports.pause, ![.keyRejected, .stravaRevoked, .stravaUploadNotAllowed].contains(pause) {
                    Button("Try Again") { imports.resume() }
                        .buttonStyle(.glass)
                }
                Button(stopTitle, role: .destructive) { confirmingCancel = true }
                    .buttonStyle(.glass)
            }
        }
        .padding(.vertical, 4)
        .buttonBorderShape(.capsule)
        .confirmationDialog("\(stopTitle)?", isPresented: $confirmingCancel, titleVisibility: .visible) {
            Button(stopTitle, role: .destructive) { Task { await imports.cancel() } }
        } message: {
            Text(onlyUploads ? "Activities already uploaded stay on Strava. The rest won't be uploaded."
                 : "Activities already imported stay in Apple Health, and uploaded ones on Strava. The rest won't be transferred.")
        }
    }

    private var running: [ImportQueue.Item] { imports.state.running.flatMap(\.items) }
    private var onlyUploads: Bool { running.allSatisfy(\.isUpload) }

    /// "Importing", "Merging" or "Uploading" when every item is one kind; "Importing" otherwise.
    private var verb: String {
        if onlyUploads { return "Uploading" }
        if running.allSatisfy(\.isMerge) { return "Merging" }
        return "Importing"
    }

    private var stopTitle: String { onlyUploads ? "Stop Upload" : "Stop Import" }
}

/// Shown when Garmin Connect saved a Workout to Apple Health after HealthSync started importing.
struct GarminConnectSyncWarning: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Garmin Connect Is Still Saving Workouts", systemImage: "square.on.square.fill")
                .font(.headline)
                .foregroundStyle(.orange)
            Text("HealthSync now saves your Garmin activities with power and cadence, so Garmin Connect's copies become duplicates. In the Garmin Connect app, open **More › Settings › Connected Apps › Apple Health** and turn off sharing of **activities**. Steps, sleep and other data can stay on.")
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
