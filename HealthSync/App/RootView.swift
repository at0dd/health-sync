import SwiftUI

struct RootView: View {
    @AppStorage("hasCompletedSetup") private var hasCompletedSetup = false
    @Environment(AppRouter.self) private var router
    @Environment(GarminConnection.self) private var garmin
    @Environment(ActivitiesModel.self) private var model

    var body: some View {
        @Bindable var router = router
        if hasCompletedSetup {
            TabView(selection: $router.selectedTab) {
                Tab("Activities", systemImage: "figure.outdoor.cycle", value: .activities) {
                    ActivitiesView()
                }
                Tab("Transfers", systemImage: "arrow.left.arrow.right", value: AppRouter.Tab.transfers) {
                    TransfersView()
                }
                .badge(garmin.status().needsAttention ? Text("!") : nil)
                Tab("Settings", systemImage: "gearshape", value: .settings) {
                    SettingsView()
                }
            }
            .tabBarMinimizeBehavior(.onScrollDown)
            // Starts Garmin at launch, and reconnects when the key is added, replaced, rejected or removed.
            .task(id: garmin.keyGeneration) { await model.garminConnectionChanged() }
        } else {
            SetupView { hasCompletedSetup = true }
        }
    }
}
