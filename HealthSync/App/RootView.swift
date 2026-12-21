import SwiftUI

struct RootView: View {
    @AppStorage("hasCompletedSetup") private var hasCompletedSetup = false

    var body: some View {
        if hasCompletedSetup {
            TabView {
                Tab("Activities", systemImage: "figure.outdoor.cycle") {
                    ActivitiesView()
                }
                Tab("Sync", systemImage: "arrow.triangle.2.circlepath") {
                    SyncView()
                }
                Tab("Settings", systemImage: "gearshape") {
                    SettingsView()
                }
            }
            .tabBarMinimizeBehavior(.onScrollDown)
        } else {
            SetupView { hasCompletedSetup = true }
        }
    }
}
