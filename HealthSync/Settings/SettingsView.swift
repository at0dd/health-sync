import SwiftUI

struct SettingsView: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Apple Health", value: "Read access")
                    Button("Open Health App") {
                        openURL(URL(string: "x-apple-health://")!)
                    }
                } header: {
                    Text("Connections")
                } footer: {
                    Text("To change which data HealthSync can read, go to Settings › Health › Data Access & Devices › HealthSync.")
                }

                Section {
                    LabeledContent("Garmin Connect", value: "Coming soon")
                    LabeledContent("Strava", value: "Coming soon")
                }

                Section("About") {
                    LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "–")
                }
            }
            .navigationTitle("Settings")
        }
    }
}

#Preview {
    SettingsView()
}
