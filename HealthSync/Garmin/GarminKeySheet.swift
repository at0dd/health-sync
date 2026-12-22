import APISupport
import Core
import GarminClient
import SwiftUI

/// Add or replace the Garmin Personal API key. The key is checked with Garmin before it's saved.
struct GarminKeySheet: View {
    @Environment(GarminConnection.self) private var garmin
    @Environment(\.dismiss) private var dismiss
    @State private var apiKey = ""
    @State private var expiresOn = KeyExpiry.suggestedDate(now: .now)
    @State private var isSaving = false
    @State private var errorMessage: String?

    private var tomorrow: Date {
        Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: .now))!
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Paste your key", text: $apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.password)
                    Link(destination: GarminClient.keySettingsURL) {
                        Label("Where do I get a key?", systemImage: "arrow.up.forward.square")
                    }
                } header: {
                    Text("Personal API Key")
                } footer: {
                    Text("In Garmin Connect, open Settings › Personal API Token and create a key. HealthSync keeps it in this iPhone's Keychain.")
                }

                Section {
                    DatePicker("Expires", selection: $expiresOn, in: tomorrow..., displayedComponents: .date)
                } footer: {
                    Text("Garmin doesn't tell apps when a key expires, so enter the date Garmin Connect showed when you created it. HealthSync reminds you before it runs out.")
                }

                GarminConnectSyncInstructions()

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(garmin.hasKey ? "Replace Garmin Key" : "Connect Garmin")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button("Test & Save", role: .confirm) { Task { await save() } }
                            .disabled(apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .interactiveDismissDisabled(isSaving)
        }
    }

    private func save() async {
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        do {
            try await garmin.connect(apiKey: apiKey, expiresOn: expiresOn)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// How to stop Garmin Connect writing workouts to Apple Health, which would duplicate HealthSync's.
struct GarminConnectSyncInstructions: View {
    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text("HealthSync now saves your Garmin activities to Apple Health, with power and cadence. Stop Garmin Connect saving them too, or every activity will appear twice.")
                Text("In the Garmin Connect app, open **More › Settings › Connected Apps › Apple Health** and turn off sharing of **activities** (workouts). You can leave other data, such as steps or sleep, on.")
                Text("Menu names can differ between Garmin Connect versions.")
                    .foregroundStyle(.secondary)
            }
            .font(.subheadline)
        } header: {
            Text("Turn Off Garmin Connect's Workout Sync")
        }
    }
}

#Preview {
    GarminKeySheet()
        .environment(GarminConnection(secretStore: InMemorySecretStore()))
}
