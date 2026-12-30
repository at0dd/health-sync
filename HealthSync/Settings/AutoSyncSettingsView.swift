import SwiftUI

/// Settings › Auto-Sync: the switch, the start date, and what else it does besides importing Garmin activities.
struct AutoSyncSettingsView: View {
    @Environment(AutoSyncModel.self) private var autoSync
    @Environment(GarminConnection.self) private var garmin
    @Environment(StravaConnection.self) private var strava
    @State private var turnOnError: String?

    var body: some View {
        @Bindable var autoSync = autoSync
        Form {
            Section {
                Toggle("Auto-Sync", isOn: Binding(get: { autoSync.isOn }, set: { setOn($0) }))
                    .disabled(!garmin.hasKey && strava.token == nil)
            } footer: {
                if !garmin.hasKey && strava.token == nil {
                    Text("Connect Garmin or Strava first.")
                } else {
                    Text("Imports new Garmin activities into Apple Health when HealthSync opens, and when you tap Sync Now in Transfers. Each run shows in Transfers › History.")
                }
            }

            if autoSync.isOn {
                Section {
                    DatePicker("Activities From", selection: $autoSync.since, in: ...Date.now, displayedComponents: .date)
                    NavigationLink {
                        AutoSyncSportsView(
                            title: "Sports", skipped: $autoSync.skippedSports,
                            footer: "Sports that are off are left alone; you can still import them from Transfers. Turning one back on also brings in its recent activities, back to the Activities From date."
                        )
                    } label: {
                        LabeledContent("Sports", value: AutoSyncSportsView.summary(skipped: autoSync.skippedSports))
                    }
                } footer: {
                    Text("Earlier activities are left alone. To bring them in, use Import from Garmin in Transfers.")
                }

                Section {
                    Toggle("Upload to Strava", isOn: $autoSync.uploadToStrava)
                    if autoSync.uploadToStrava {
                        NavigationLink {
                            AutoSyncSportsView(
                                title: "Sports to Upload", skipped: $autoSync.skippedUploads, unavailable: autoSync.skippedSports,
                                footer: "An upload follows the save to Apple Health, so a sport that's off under Sports isn't uploaded either. Turning one on applies to new activities; use Upload to Strava in Transfers for those already saved."
                            )
                        } label: {
                            LabeledContent("Sports to Upload",
                                           value: AutoSyncSportsView.summary(skipped: autoSync.skippedUploads, unavailable: autoSync.skippedSports))
                        }
                    }
                    Toggle("Import Strava-Only Activities", isOn: $autoSync.importStravaOnly)
                } header: {
                    Text("Strava")
                } footer: {
                    if strava.token == nil {
                        Text("Connect Strava in Settings to use these.")
                    } else {
                        Text("Uploads each new Garmin activity Strava doesn't have yet. Strava-only activities, such as from Zwift, are saved to Apple Health; activities that are on Garmin too always come from Garmin.")
                    }
                }
                .disabled(strava.token == nil)

                Section {
                    Text("Activities another app already saved to Apple Health, such as Garmin Connect, are left for you to merge from Transfers.")
                        .foregroundStyle(.secondary)
                    if !BackgroundSync.isEnabled {
                        Text("Auto-Sync runs while HealthSync is open. It doesn't run in the background yet.")
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.subheadline)
            }
        }
        .navigationTitle("Auto-Sync")
        .alert("Couldn't Turn On Auto-Sync", isPresented: Binding(get: { turnOnError != nil }, set: { if !$0 { turnOnError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(turnOnError ?? "")
        }
    }

    private func setOn(_ on: Bool) {
        if on {
            Task {
                do { try await autoSync.turnOn() } catch { turnOnError = error.localizedDescription }
            }
        } else {
            autoSync.isOn = false
            BackgroundSync.cancel()
        }
    }
}
