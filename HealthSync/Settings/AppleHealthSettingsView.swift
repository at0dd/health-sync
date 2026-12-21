import SwiftUI

/// Settings › Apple Health: what HealthSync can access, and where to change it.
/// There's no disconnect: Apple Health is where workouts live, and only iOS can change permissions.
struct AppleHealthSettingsView: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        Form {
            Section {
                LabeledContent("Workouts", value: "Read")
                LabeledContent("Heart Rate, Power, Cadence, Speed", value: "Read")
                LabeledContent("Routes", value: "Read")
            } header: {
                Text("Access")
            } footer: {
                Text("HealthSync will ask to save workouts before your first import.")
            }

            Section {
                Button("Open Health App") {
                    openURL(URL(string: "x-apple-health://")!)
                }
            } footer: {
                Text("Apple Health is where your workouts live. To change what HealthSync can access, go to Settings › Health › Data Access & Devices › HealthSync.")
            }
        }
        .navigationTitle("Apple Health")
    }
}
