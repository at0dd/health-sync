import SwiftUI

struct SettingsView: View {
    @Environment(AppRouter.self) private var router
    @Environment(GarminConnection.self) private var garmin
    @State private var path: [Destination] = []

    enum Destination: Hashable { case appleHealth, garmin }

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                Section("Connections") {
                    NavigationLink(value: Destination.appleHealth) {
                        LabeledContent("Apple Health", value: "Read only")
                    }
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
            .navigationDestination(for: Destination.self) { destination in
                switch destination {
                case .appleHealth: AppleHealthSettingsView()
                case .garmin: GarminSettingsView()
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
