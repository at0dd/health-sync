import SwiftUI

struct SettingsView: View {
    @Environment(AppRouter.self) private var router
    @Environment(GarminConnection.self) private var garmin
    @Environment(StravaConnection.self) private var strava
    @Environment(ImportModel.self) private var imports
    @Environment(AutoSyncModel.self) private var autoSync
    @State private var path: [Destination] = []

    enum Destination: Hashable { case appleHealth, garmin, strava, autoSync, mergePriority }

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                Section("Connections") {
                    NavigationLink(value: Destination.appleHealth) {
                        LabeledContent("Apple Health", value: imports.writeAccess.workouts ? "Read & Write" : "Read")
                    }
                    NavigationLink(value: Destination.garmin) {
                        LabeledContent("Garmin Connect", value: garminSummary)
                    }
                    NavigationLink(value: Destination.strava) {
                        LabeledContent("Strava", value: stravaSummary)
                    }
                }

                Section {
                    NavigationLink(value: Destination.autoSync) {
                        LabeledContent("Auto-Sync", value: autoSync.isOn ? "On" : "Off")
                    }
                } header: {
                    Text("Syncing")
                } footer: {
                    Text("Brings new Garmin activities into Apple Health and Strava by themselves.")
                }

                Section {
                    NavigationLink("Merge Priority", value: Destination.mergePriority)
                } header: {
                    Text("Duplicates")
                } footer: {
                    Text("Which copy a merge takes heart rate, power and other data from.")
                }

                Section("About") {
                    LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "–")
                }
            }
            .navigationTitle("Settings")
            .navigationDestination(for: Destination.self) { destination in
                switch destination {
                case .appleHealth: AppleHealthSettingsView()
                case .garmin: GarminSettingsView()
                case .strava: StravaSettingsView()
                case .autoSync: AutoSyncSettingsView()
                case .mergePriority: MergePriorityView()
                }
            }
            .onChange(of: router.showStravaSettings, initial: true) {
                if router.showStravaSettings {
                    path = [.strava]
                    router.showStravaSettings = false
                }
            }
            .onChange(of: router.showAutoSyncSettings, initial: true) {
                if router.showAutoSyncSettings {
                    path = [.autoSync]
                    router.showAutoSyncSettings = false
                }
            }
            .onChange(of: router.showGarminSettings, initial: true) {
                if router.showGarminSettings {
                    path = [.garmin]
                    router.showGarminSettings = false
                }
            }
        }
    }

    private var stravaSummary: String {
        switch strava.status {
        case .notConfigured, .notConnected: "Not connected"
        case .revoked: "Disconnected"
        case .connected: "Connected"
        }
    }

    private var garminSummary: String {
        switch garmin.status() {
        case .notConnected: "Not connected"
        case .rejected: "Key rejected"
        case .expired: "Key expired"
        case .expiringSoon: "Expires soon"
        case .connected: "Connected"
        }
    }
}
