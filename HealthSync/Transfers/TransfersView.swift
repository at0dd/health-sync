import SwiftUI

/// Imports, Uploads, Auto-Sync, duplicates to review and the Cleanup Checklist live here as M2–M4 arrive.
struct TransfersView: View {
    @Environment(GarminConnection.self) private var garmin
    @State private var showingKeySheet = false

    var body: some View {
        NavigationStack {
            List {
                if garmin.status().needsAttention {
                    Section {
                        GarminKeyWarning { showingKeySheet = true }
                    }
                }
            }
            .overlay {
                ContentUnavailableView(
                    "Imports Are Coming",
                    systemImage: "arrow.down.circle",
                    description: Text("Importing from Garmin into Apple Health, Auto-Sync and duplicate review will live here.")
                )
                .allowsHitTesting(false)
            }
            .navigationTitle("Transfers")
            .sheet(isPresented: $showingKeySheet) { GarminKeySheet() }
        }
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
