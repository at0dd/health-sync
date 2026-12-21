import SwiftUI

struct SettingsView: View {
    @Environment(\.openURL) private var openURL
    @Environment(AppRouter.self) private var router
    @Environment(GarminConnection.self) private var garmin
    @State private var path: [Destination] = []

    enum Destination: Hashable { case garmin }

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                Section {
                    LabeledContent("Apple Health", value: "Read access")
                    Button("Open Health App") {
                        openURL(URL(string: "x-apple-health://")!)
                    }
                } header: {
                    Text("Apple Health")
                } footer: {
                    Text("To change which data HealthSync can read, go to Settings › Health › Data Access & Devices › HealthSync.")
                }

                Section("Connections") {
                    NavigationLink(value: Destination.garmin) {
                        LabeledContent("Garmin Connect", value: garminSummary)
                    }
                    LabeledContent("Strava", value: "Coming soon")
                }

                Section("About") {
                    LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "–")
                }
            }
            .navigationTitle("Settings")
            .navigationDestination(for: Destination.self) { _ in GarminSettingsView() }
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
