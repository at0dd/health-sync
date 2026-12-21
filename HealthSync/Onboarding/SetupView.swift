import SwiftUI

/// First-run setup. M1 only needs Apple Health; Garmin and Strava will be optional steps later.
/// Laid out like Apple's own welcome screens: title at the top, features beneath, privacy note by the button.
struct SetupView: View {
    let onFinish: () -> Void
    @Environment(ActivitiesModel.self) private var model
    @State private var isRequesting = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 40) {
                    VStack(spacing: 16) {
                        Image(systemName: "heart.text.square.fill")
                            .font(.system(size: 64))
                            .foregroundStyle(.pink.gradient)
                        Text("Welcome to HealthSync")
                            .font(.largeTitle.bold())
                            .multilineTextAlignment(.center)
                    }
                    .padding(.top, 48)

                    VStack(alignment: .leading, spacing: 28) {
                        feature(
                            "All Your Workouts",
                            detail: "Every workout in Apple Health, from every app and sport, in one list.",
                            systemImage: "list.bullet.rectangle.portrait"
                        )
                        feature(
                            "Maps and Charts",
                            detail: "See the route, heart rate, power, cadence, speed and elevation of each workout.",
                            systemImage: "chart.xyaxis.line"
                        )
                        feature(
                            "Read-Only for Now",
                            detail: "HealthSync doesn't change anything in Apple Health.",
                            systemImage: "eye"
                        )
                    }
                }
                .padding(.horizontal, 32)
            }
            .scrollBounceBehavior(.basedOnSize)

            VStack(spacing: 16) {
                Label("Your health data stays on this iPhone.", systemImage: "lock.fill")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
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
            .padding(.horizontal, 32)
            .padding(.bottom, 16)
        }
    }

    /// Icons get a fixed-width column so the text lines up whatever each symbol's width.
    private func feature(_ title: String, detail: String, systemImage: String) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: systemImage)
                .font(.title)
                .foregroundStyle(.tint)
                .frame(width: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

#Preview {
    SetupView {}
        .environment(ActivitiesModel.preview)
}
