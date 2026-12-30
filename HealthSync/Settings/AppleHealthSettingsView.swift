import SwiftUI

/// Settings › Apple Health: what HealthSync can access, and where to change it.
/// There's no disconnect: Apple Health is where workouts live, and only iOS can change permissions.
struct AppleHealthSettingsView: View {
    @Environment(\.openURL) private var openURL
    @Environment(ImportModel.self) private var imports

    var body: some View {
        let access = imports.writeAccess
        Form {
            Section {
                LabeledContent("Workouts", value: Self.label(write: access.workouts))
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Measurements")
                        Text("Heart rate, power, cadence, speed")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(Self.label(write: access.measurements))
                        .foregroundStyle(.secondary)
                        .layoutPriority(1)
                }
                .accessibilityElement(children: .combine)
                LabeledContent("Routes", value: Self.label(write: access.routes))
                if !(access.workouts && access.measurements && access.routes) {
                    Button("Ask for Access Again") { Task { try? await imports.requestWriteAccess(.userAsked) } }
                }
            } header: {
                Text("Access")
            } footer: {
                if !access.workouts {
                    Text("HealthSync will ask to save workouts before your first import.")
                } else if !access.measurements || !access.routes {
                    Text("Imported workouts are saved without what HealthSync can't write. Allow it in Settings › Health › Data Access & Devices › HealthSync.")
                }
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
        .task { await imports.refreshWriteAccess() }
    }

    /// iOS reveals write access but never read access, so reading is assumed: HealthSync asks for it at setup.
    private static func label(write: Bool) -> String { write ? "Read & Write" : "Read" }
}
