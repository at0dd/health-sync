import Core
import SwiftUI

/// Filter chips above the Activities list: activity type, Source App and date range.
struct FilterBar: View {
    @Environment(ActivitiesModel.self) private var model

    var body: some View {
        @Bindable var model = model
        ScrollView(.horizontal) {
            GlassEffectContainer {
                HStack(spacing: 8) {
                    kindMenu
                    sourceMenu
                    DateRangeMenu(range: $model.filter.dateRange)
                    if model.filter.isActive {
                        Button("Clear", systemImage: "xmark") { model.filter = .all }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.glass)
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 6)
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
            chipLabel(title(for: model.filter.kinds.map(\.displayName), fallback: "Type"), active: !model.filter.kinds.isEmpty)
        }
        .menuActionDismissBehavior(.disabled)
        .buttonStyle(.glass)
    }

    private var sourceMenu: some View {
        Menu {
            ForEach(model.sourceApps) { source in
                Toggle(source.name, isOn: membership(of: source.bundleIdentifier, in: \.sourceBundleIdentifiers))
            }
        } label: {
            let names = model.sourceApps.filter { model.filter.sourceBundleIdentifiers.contains($0.bundleIdentifier) }.map(\.name)
            chipLabel(title(for: names, fallback: "Source"), active: !names.isEmpty)
        }
        .menuActionDismissBehavior(.disabled)
        .buttonStyle(.glass)
    }

    private func membership<Value: Hashable>(of value: Value, in keyPath: WritableKeyPath<WorkoutFilter, Set<Value>>) -> Binding<Bool> {
        Binding(
            get: { model.filter[keyPath: keyPath].contains(value) },
            set: { isOn in
                if isOn { model.filter[keyPath: keyPath].insert(value) } else { model.filter[keyPath: keyPath].remove(value) }
            }
        )
    }

    private func title(for names: [String], fallback: String) -> String {
        switch names.count {
        case 0: fallback
        case 1: names[0]
        default: "\(fallback) (\(names.count))"
        }
    }
}

func chipLabel(_ title: String, active: Bool) -> some View {
    HStack(spacing: 4) {
        Text(title)
        Image(systemName: "chevron.down").imageScale(.small)
    }
    .fontWeight(active ? .semibold : .regular)
    .foregroundStyle(active ? Color.accentColor : .primary)
}

private struct DateRangeMenu: View {
    @Binding var range: DateInterval?
    @State private var showingCustom = false

    var body: some View {
        Menu {
            Button("Any Time") { range = nil }
            Button("Last 7 Days") { range = lastDays(7) }
            Button("Last 30 Days") { range = lastDays(30) }
            Button("This Year") { range = Calendar.current.dateInterval(of: .year, for: .now) }
            Button("Custom…") { showingCustom = true }
        } label: {
            chipLabel(range.map { ($0.start..<$0.end).formatted(.interval.month(.abbreviated).day()) } ?? "Date", active: range != nil)
        }
        .buttonStyle(.glass)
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
