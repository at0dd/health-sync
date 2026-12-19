import SwiftUI

/// First-run setup. M1 only needs Apple Health; Garmin and Strava will be optional steps later.
struct SetupView: View {
    let onFinish: () -> Void
    @Environment(ActivitiesModel.self) private var model
    @State private var isRequesting = false

    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            Image(systemName: "heart.text.square.fill")
                .font(.system(size: 72))
                .foregroundStyle(.pink.gradient)
            VStack(spacing: 8) {
                Text("Welcome to HealthSync")
                    .font(.largeTitle.bold())
                Text("See every workout in Apple Health in one place, with maps and charts for heart rate, power, cadence, speed and elevation.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 12) {
                Label("HealthSync only reads from Apple Health for now.", systemImage: "eye")
                Label("Your health data stays on this iPhone.", systemImage: "lock")
            }
            .font(.subheadline)
            Spacer()
            Button {
                Task {
                    isRequesting = true
                    await model.requestAuthorization()
                    isRequesting = false
                    onFinish()
                }
            } label: {
                Text(isRequesting ? "Connecting…" : "Connect Apple Health")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .disabled(isRequesting)
        }
        .padding(32)
    }
}

#Preview {
    SetupView {}
        .environment(ActivitiesModel.preview)
}
