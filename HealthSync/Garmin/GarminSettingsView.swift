import APISupport
import Core
import GarminClient
import SwiftUI

/// Settings › Garmin: key status and expiry, reminder timing, test, replace and disconnect.
struct GarminSettingsView: View {
    @Environment(GarminConnection.self) private var garmin
    @State private var showingKeySheet = false
    @State private var isTesting = false
    @State private var testResult: TestResult?
    @State private var confirmingDisconnect = false

    enum TestResult: Identifiable {
        case success
        case failure(String)
        var id: String { if case .failure(let m) = self { m } else { "ok" } }
    }

    var body: some View {
        Form {
            if garmin.hasKey {
                statusSection
                if let expiry = garmin.expiry {
                    Section {
                        Picker("Remind Me", selection: Binding(
                            get: { expiry.leadTime },
                            set: { lead in Task { await garmin.setLeadTime(lead) } }
                        )) {
                            ForEach(ReminderLeadTime.allCases, id: \.self) { Text($0.displayName).tag($0) }
                        }
                    } footer: {
                        Text("You'll also get a final reminder the day before. If notifications are off, the warning still shows here and on the Transfers tab.")
                    }
                }
                Section {
                    Button {
                        Task { await test() }
                    } label: {
                        HStack {
                            Text("Test Connection")
                            if isTesting { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(isTesting)
                    Button("Replace Key") { showingKeySheet = true }
                    Button("Disconnect Garmin", role: .destructive) { confirmingDisconnect = true }
                }
                GarminConnectSyncInstructions()
            } else {
                Section {
                    Text("Connect Garmin to see your Garmin activities in HealthSync and import them into Apple Health with power and cadence.")
                    Button("Add Personal API Key") { showingKeySheet = true }
                }
            }
        }
        .navigationTitle("Garmin Connect")
        .sheet(isPresented: $showingKeySheet) { GarminKeySheet() }
        .alert(item: $testResult) { result in
            switch result {
            case .success: Alert(title: Text("Connected"), message: Text("Garmin accepted your key."))
            case .failure(let message): Alert(title: Text("Connection Failed"), message: Text(message))
            }
        }
        .confirmationDialog("Disconnect Garmin?", isPresented: $confirmingDisconnect, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) { Task { await garmin.disconnect() } }
        } message: {
            Text("HealthSync deletes the key from this iPhone. Workouts already in Apple Health stay there.")
        }
    }

    @ViewBuilder private var statusSection: some View {
        Section {
            switch garmin.status() {
            case .rejected:
                Label("Garmin no longer accepts this key. Replace it to continue.", systemImage: "xmark.octagon.fill")
                    .foregroundStyle(.red)
            case .expired:
                Label("Key expired \(expiryText)", systemImage: "xmark.octagon.fill")
                    .foregroundStyle(.red)
            case .expiringSoon(let days):
                Label {
                    expiryLines(days: days)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
                .foregroundStyle(.orange)
            case .connected(let days):
                Label {
                    if let days { expiryLines(days: days) } else { Text("Connected") }
                } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
            case .notConnected:
                EmptyView()
            }
        } header: {
            Text("Status")
        }
    }

    private var expiryText: String {
        garmin.expiry?.expiresOn.formatted(date: .abbreviated, time: .omitted) ?? ""
    }

    /// Date on the first line, countdown on its own line, so the countdown never splits when it wraps.
    private func expiryLines(days: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Key expires \(expiryText)")
            Text(daysText(days))
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private func daysText(_ days: Int) -> String {
        days == 1 ? "In 1 day" : "In \(days) days"
    }

    private func test() async {
        isTesting = true
        defer { isTesting = false }
        do {
            try await garmin.testConnection()
            testResult = .success
        } catch {
            testResult = .failure(error.localizedDescription)
        }
    }
}

#Preview {
    NavigationStack {
        GarminSettingsView()
    }
    .environment(GarminConnection(secretStore: InMemorySecretStore()))
}
