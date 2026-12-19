import SwiftUI

/// Placeholder until Garmin import (M2), Strava import (M3) and Auto-Sync (M4) exist.
struct SyncView: View {
    var body: some View {
        NavigationStack {
            ContentUnavailableView(
                "Sync Is Coming",
                systemImage: "arrow.triangle.2.circlepath",
                description: Text("Garmin and Strava imports, Auto-Sync and duplicate review will live here.")
            )
            .navigationTitle("Sync")
        }
    }
}

#Preview {
    SyncView()
}
