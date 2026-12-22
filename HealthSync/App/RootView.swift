import SwiftUI

struct RootView: View {
    @AppStorage("hasCompletedSetup") private var hasCompletedSetup = false
    @Environment(AppRouter.self) private var router
    @Environment(GarminConnection.self) private var garmin
    @Environment(ActivitiesModel.self) private var model
    @Environment(ImportModel.self) private var imports
    @Environment(\.scenePhase) private var scenePhase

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
                .badge(garmin.status().needsAttention || imports.garminConnectStillSyncing || imports.hasFailures ? Text("!") : nil)
                Tab("Settings", systemImage: "gearshape", value: .settings) {
                    SettingsView()
                }
            }
            .tabBarMinimizeBehavior(.onScrollDown)
            // Starts Garmin at launch, and reconnects when the key is added, replaced, rejected or removed.
            // Asks again for any read access iOS considers undecided, e.g. after access changed. Shows nothing otherwise.
            .task { await model.requestAuthorization() }
            .task(id: garmin.keyGeneration) {
                async let list: Void = model.garminConnectionChanged()
                async let importing: Void = imports.garminChanged()
                _ = await (list, importing)
            }
            // Imports run while the app is open; pick up where they stopped when it comes back.
            .task { await imports.observeHealthChanges() }
            .onChange(of: scenePhase) {
                if scenePhase == .active {
                    imports.resume()
                    Task { await imports.reconcileCleanup() }
                }
            }
        } else {
            SetupView { hasCompletedSetup = true }
        }
    }
}
