import SwiftUI

struct SettingsView: View {
    @Environment(AppRouter.self) private var router
    @Environment(GarminConnection.self) private var garmin
    @State private var path: [Destination] = []

    enum Destination: Hashable { case appleHealth, garmin, mergePriority }

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                Section("Connections") {
                    NavigationLink(value: Destination.appleHealth) {
                        LabeledContent("Apple Health", value: "Read")
                    }
                    NavigationLink(value: Destination.garmin) {
                        LabeledContent("Garmin Connect", value: garminSummary)
                    }
                    LabeledContent("Strava", value: "Coming soon")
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
                case .mergePriority: MergePriorityView()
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
