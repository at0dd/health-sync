import SwiftUI

struct RootView: View {
    @AppStorage("hasCompletedSetup") private var hasCompletedSetup = false
    @Environment(AppRouter.self) private var router
    @Environment(GarminConnection.self) private var garmin
    @Environment(ActivitiesModel.self) private var model
    @Environment(ImportModel.self) private var imports
    @Environment(StravaConnection.self) private var strava
    @Environment(AutoSyncModel.self) private var autoSync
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
                .badge(garmin.status().needsAttention || imports.garminConnectStillSyncing || imports.hasFailures
                        || strava.status.needsAttention ? Text("!") : nil)
                Tab("Settings", systemImage: "gearshape", value: .settings) {
                    SettingsView()
                }
            }
            .tabBarMinimizeBehavior(.onScrollDown)
            // Starts Garmin at launch, and reconnects when the key is added, replaced, rejected or removed.
            // Asks again for any read access iOS considers undecided, e.g. after access changed. Shows nothing otherwise.
            .task { await model.requestAuthorization() }
            // Loads the Activities list and keeps it current for as long as the app runs. Observing from the list
            // itself would stop while a detail screen covers it, leaving that screen out of date after a save.
            .task { await model.observeHealth() }
            .task { await imports.refreshWriteAccess() }
            .task(id: garmin.keyGeneration) {
                async let list: Void = model.garminConnectionChanged()
                async let importing: Void = imports.servicesChanged()
                _ = await (list, importing)
            }
            // Starts Strava at launch, and reconnects when it's connected, disconnected, revoked or restored.
            .task(id: strava.generation) {
                async let list: Void = model.stravaConnectionChanged()
                async let importing: Void = imports.servicesChanged()
                _ = await (list, importing)
            }
            // Auto-Sync runs once the queue is ready at launch, and again after the key or Strava changes.
            .onChange(of: imports.servicesGeneration) { Task { await autoSync.syncIfDue() } }
            // Shows the Strava copies of uploaded rides: their days, which a Refresh skips when they're older
            // than Strava's newest Activity.
            .onChange(of: imports.uploadGeneration) { Task { await model.refreshStrava(days: imports.lastUploadedDays) } }
            // Imports run while the app is open; pick up where they stopped when it comes back.
            .task { await imports.observeHealthChanges() }
            // Notices at launch if the athlete revoked HealthSync's access on Strava's website.
            .task { if case .connected = strava.status { try? await strava.testConnection() } }
            .onChange(of: scenePhase) {
                if scenePhase == .background, autoSync.isOn { BackgroundSync.schedule() }
                if scenePhase == .active {
                    imports.resume()
                    Task { await autoSync.syncIfDue() }
                    Task { await imports.refreshWriteAccess() }
                    Task { await imports.reconcileCleanup() }
                }
            }
        } else {
            SetupView { hasCompletedSetup = true }
        }
    }
}
