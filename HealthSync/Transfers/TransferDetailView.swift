import Core
import SwiftUI
import SyncEngine

/// The rides in one Import: which were saved to Apple Health, and why any couldn't be.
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
                            Text("Couldn't Import")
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
                let merged = transfer.imported.filter(\.isMerge)
                if !merged.isEmpty {
                    Section("Merged in Apple Health") {
                        ForEach(merged) { item in
                            SummaryRow(title: item.title, summary: item.summary, units: activities.units)
                        }
                    }
                }
                let imported = transfer.imported.filter { !$0.isMerge }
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
                        Text("Workouts already imported stay in Apple Health.")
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
