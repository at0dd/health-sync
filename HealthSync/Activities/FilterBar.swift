import Core
import SwiftUI

/// Filter chips above the Activities list: activity type, source (Garmin or an Apple Health Source App),
/// missing copies and date range.
struct FilterBar: View {
    @Environment(ActivitiesModel.self) private var model

    var body: some View {
        @Bindable var model = model
        ScrollView(.horizontal) {
            GlassEffectContainer {
                HStack(spacing: 8) {
                    kindMenu
                    sourceMenu
                    missingMenu
                    DateRangeMenu(range: $model.filter.dateRange)
                    if model.filter.isActive {
                        Button("Clear", systemImage: "xmark") { model.filter = .all }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.glass)
                            .transition(.opacity.combined(with: .scale))
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 6)
                .animation(.snappy, value: model.filter.isActive)
            }
        }
        .scrollIndicators(.hidden)
    }

    private var kindMenu: some View {
        Menu {
            ForEach(ActivityKind.allCases, id: \.self) { kind in
                Toggle(kind.displayName, systemImage: kind.symbolName, isOn: membership(of: kind, in: \.kinds))
            }
        } label: {
            chipLabel("Type")
        }
        .menuActionDismissBehavior(.disabled)
        .chipStyle(active: !model.filter.kinds.isEmpty)
    }

    private var sourceMenu: some View {
        Menu {
            if model.showsGarmin {
                Section(Service.garmin.displayName) {
                    Toggle("Garmin Activities", systemImage: Service.garmin.symbolName,
                           isOn: membership(of: SourceApp.garmin.bundleIdentifier, in: \.sourceBundleIdentifiers))
                }
            }
            if model.showsStrava {
                Section(Service.strava.displayName) {
                    Toggle("Strava Activities", systemImage: Service.strava.symbolName,
                           isOn: membership(of: SourceApp.strava.bundleIdentifier, in: \.sourceBundleIdentifiers))
                }
            }
            Section(Service.appleHealth.displayName) {
                ForEach(model.sourceApps) { source in
                    Toggle(source.name, isOn: membership(of: source.bundleIdentifier, in: \.sourceBundleIdentifiers))
                }
            }
        } label: {
            chipLabel("Source")
        }
        .menuActionDismissBehavior(.disabled)
        .chipStyle(active: !model.filter.sourceBundleIdentifiers.isEmpty)
    }

    /// Activities not yet in Apple Health or on Strava, e.g. to save or upload them.
    private var missingMenu: some View {
        Menu {
            Toggle("Not in Apple Health", systemImage: "heart.slash", isOn: membership(of: Service.appleHealth, in: \.missingFrom))
            if model.showsStrava {
                Toggle("Not on Strava", systemImage: "arrow.up.circle", isOn: membership(of: Service.strava, in: \.missingFrom))
            }
        } label: {
            chipLabel("Missing")
        }
        .menuActionDismissBehavior(.disabled)
        .chipStyle(active: !model.filter.missingFrom.isEmpty)
    }

    private func membership<Value: Hashable>(of value: Value, in keyPath: WritableKeyPath<WorkoutFilter, Set<Value>>) -> Binding<Bool> {
        Binding(
            get: { model.filter[keyPath: keyPath].contains(value) },
            set: { isOn in
                if isOn { model.filter[keyPath: keyPath].insert(value) } else { model.filter[keyPath: keyPath].remove(value) }
            }
        )
    }
}

/// Chip labels never change, so selecting a filter doesn't resize the chips and shift their neighbours.
/// An active filter is shown by filling the chip instead.
func chipLabel(_ title: String) -> some View {
    HStack(spacing: 4) {
        Text(title)
        Image(systemName: "chevron.down").imageScale(.small)
    }
}

private struct ChipStyle: ViewModifier {
    let active: Bool

    func body(content: Content) -> some View {
        if active {
            content.buttonStyle(.glassProminent)
        } else {
            content.buttonStyle(.glass)
        }
    }
}

extension View {
    func chipStyle(active: Bool) -> some View {
        modifier(ChipStyle(active: active))
    }
}

private struct DateRangeMenu: View {
    @Binding var range: DateInterval?
    @State private var showingCustom = false

    var body: some View {
        Menu {
            // The chip's label stays "Date", so the menu's header says which range is selected.
            Section(range.map { ($0.start..<$0.end).formatted(.interval.month(.abbreviated).day().year()) } ?? "") {
                Button("Any Time") { range = nil }
                Button("Last 7 Days") { range = lastDays(7) }
                Button("Last 30 Days") { range = lastDays(30) }
                Button("This Year") { range = Calendar.current.dateInterval(of: .year, for: .now) }
                Button("Custom…") { showingCustom = true }
            }
        } label: {
            chipLabel("Date")
        }
        .chipStyle(active: range != nil)
        .sheet(isPresented: $showingCustom) {
            CustomDateRangeSheet(range: $range)
        }
    }

    private func lastDays(_ days: Int) -> DateInterval {
        let start = Calendar.current.date(byAdding: .day, value: -days, to: Calendar.current.startOfDay(for: .now))!
        return DateInterval(start: start, end: .now)
    }
}

private struct CustomDateRangeSheet: View {
    @Binding var range: DateInterval?
    @Environment(\.dismiss) private var dismiss
    @State private var start = Calendar.current.date(byAdding: .month, value: -1, to: .now)!
    @State private var end = Date.now

    var body: some View {
        NavigationStack {
            Form {
                DatePicker("From", selection: $start, in: ...end, displayedComponents: .date)
                DatePicker("To", selection: $end, in: start..., displayedComponents: .date)
            }
            .navigationTitle("Date Range")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply", role: .confirm) {
                        let calendar = Calendar.current
                        let endOfDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: end))!
                        range = DateInterval(start: calendar.startOfDay(for: start), end: endOfDay)
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }
}
