import Core
import SwiftUI

/// A switch for each activity type Auto-Sync can handle. All are on until the user turns some off.
struct AutoSyncSportsView: View {
    let title: String
    @Binding var skipped: Set<ActivityKind>
    /// Shown off, and can't be turned on here.
    var unavailable: Set<ActivityKind> = []
    let footer: String

    private static let sports = ActivityKind.allCases.filter(\.isImportable)
        .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }

    /// "All", "None" or "18 of 21".
    static func summary(skipped: Set<ActivityKind>, unavailable: Set<ActivityKind> = []) -> String {
        let on = sports.filter { !skipped.contains($0) && !unavailable.contains($0) }.count
        return on == sports.count ? "All" : on == 0 ? "None" : "\(on) of \(sports.count)"
    }

    var body: some View {
        Form {
            Section {
                ForEach(Self.sports, id: \.self) { sport in
                    Toggle(isOn: isOn(sport)) {
                        Label { Text(sport.displayName) } icon: { Image(systemName: sport.symbolName).foregroundStyle(sport.color) }
                    }
                    .disabled(unavailable.contains(sport))
                }
            } footer: {
                Text(footer)
            }
        }
        .navigationTitle(title)
        .toolbar {
            Button(skipped.isEmpty ? "Turn All Off" : "Turn All On") {
                skipped = skipped.isEmpty ? Set(Self.sports) : []
            }
        }
    }

    private func isOn(_ sport: ActivityKind) -> Binding<Bool> {
        Binding(
            get: { !skipped.contains(sport) && !unavailable.contains(sport) },
            set: { if $0 { skipped.remove(sport) } else { skipped.insert(sport) } }
        )
    }
}
