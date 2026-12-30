import Core
import SwiftUI
import SyncEngine

/// The activities in one Transfer: which were saved to Apple Health or uploaded to Strava, and why any couldn't be.
struct TransferDetailView: View {
    let transferID: UUID
    @Environment(ImportModel.self) private var imports
    @Environment(ActivitiesModel.self) private var activities
    @Environment(\.dismiss) private var dismiss

    private var transfer: ImportQueue.Transfer? {
        imports.state.transfers.first { $0.id == transferID }
    }

    var body: some View {
        List {
            if let transfer {
                if transfer.hasPending {
                    Section {
                        Label("Trying again…", systemImage: "arrow.clockwise")
                            .foregroundStyle(.secondary)
                    }
                }
                let failed = transfer.failed
                if !failed.isEmpty {
                    Section {
                        ForEach(failed) { item in
                            VStack(alignment: .leading, spacing: 6) {
                                SummaryRow(title: item.title, summary: item.summary, units: activities.units)
                                if case .failed(let message) = item.status {
                                    Text(message)
                                        .font(.subheadline)
                                        .foregroundStyle(.orange)
                                }
                                Button("Try Again") { Task { await imports.retry(transfer, itemIDs: [item.id]) } }
                                    .buttonStyle(.glass)
                                    .buttonBorderShape(.capsule)
                                    .disabled(imports.hasPending)
                            }
                            .padding(.vertical, 2)
                        }
                    } header: {
                        HStack {
                            Text(failed.allSatisfy(\.isUpload) ? "Couldn't Upload" : failed.contains(where: \.isUpload) ? "Couldn't Finish" : "Couldn't Import")
                            Spacer()
                            if failed.count > 1 {
                                Button("Try All Again") { Task { await imports.retry(transfer) } }
                                    .font(.subheadline)
                                    .textCase(nil)
                                    .disabled(imports.hasPending)
                            }
                        }
                    }
                }
                let uploaded = transfer.imported.filter(\.isUpload)
                if !uploaded.isEmpty {
                    Section {
                        ForEach(uploaded) { item in
                            UploadedRow(item: item, units: activities.units)
                        }
                    } header: {
                        Text("Uploaded to Strava")
                    }
                }
                let merged = transfer.imported.filter(\.isMerge)
                if !merged.isEmpty {
                    Section("Merged in Apple Health") {
                        ForEach(merged) { item in
                            SummaryRow(title: item.title, summary: item.summary, units: activities.units)
                        }
                    }
                }
                let imported = transfer.imported.filter { !$0.isMerge && !$0.isUpload }
                if !imported.isEmpty {
                    Section("Imported to Apple Health") {
                        ForEach(imported) { item in
                            SummaryRow(title: item.title, summary: item.summary, units: activities.units)
                        }
                    }
                }
                if !transfer.hasPending {
                    Section {
                        Button("Clear from History", role: .destructive) {
                            Task {
                                await imports.remove(transfer)
                                dismiss()
                            }
                        }
                    } footer: {
                        Text("Workouts already imported stay in Apple Health, and uploaded ones on Strava.")
                    }
                }
            } else {
                ContentUnavailableView("Import Cleared", systemImage: "tray")
            }
        }
        .navigationTitle(transfer.map { $0.created.formatted(date: .abbreviated, time: .shortened) } ?? "Import")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// An uploaded activity, opening its Strava Activity.
private struct UploadedRow: View {
    let item: ImportQueue.Item
    let units: UnitPreferences
    @Environment(\.openURL) private var openURL

    var body: some View {
        if let id = item.stravaActivityID, let url = URL(string: "https://www.strava.com/activities/\(id)") {
            Button { openURL(url) } label: {
                HStack {
                    content
                    Spacer()
                    Image(systemName: "arrow.up.forward.square")
                        .foregroundStyle(.secondary)
                }
            }
            .tint(.primary)
            .accessibilityHint("Opens it on Strava")
        } else {
            content
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 2) {
            SummaryRow(title: item.title, summary: item.summary, units: units)
            if item.wasOnStrava == true {
                Text("Strava already had this activity, so no copy was made")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
