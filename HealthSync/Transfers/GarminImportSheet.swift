import Core
import SwiftUI

/// Transfers › Import from Garmin: choose a date range, then review the Preview and import.
struct GarminImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var range = ImportRange.last30Days
    @State private var customStart = Calendar.current.date(byAdding: .month, value: -1, to: .now)!
    @State private var customEnd = Date.now
    @State private var showingPreview = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Range", selection: $range) {
                        ForEach(ImportRange.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    if range == .custom {
                        DatePicker("From", selection: $customStart, in: ...customEnd, displayedComponents: .date)
                        DatePicker("To", selection: $customEnd, in: customStart...Date.now, displayedComponents: .date)
                    }
                } header: {
                    Text("Import Garmin Activities From")
                } footer: {
                    Text("Next, you'll see what will be imported before anything is saved to Apple Health.")
                }
            }
            .navigationTitle("Import from Garmin")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Next") { showingPreview = true }
                }
            }
            .navigationDestination(isPresented: $showingPreview) {
                ImportPreviewView(range: range.interval(customStart: customStart, customEnd: customEnd)) { dismiss() }
            }
            #if DEBUG
            .onAppear { if UserDefaults.standard.bool(forKey: "ShowImportPreview") { showingPreview = true } }
            #endif
        }
    }
}

enum ImportRange: String, CaseIterable, Identifiable {
    case last30Days, last90Days, thisYear, allTime, custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .last30Days: "Last 30 Days"
        case .last90Days: "Last 90 Days"
        case .thisYear: "This Year"
        case .allTime: "All Time"
        case .custom: "Custom Range"
        }
    }

    /// Garmin Connect launched in 2008, so nothing is older than this.
    static let earliest = Calendar.current.date(from: DateComponents(year: 2000, month: 1, day: 1))!

    func interval(customStart: Date, customEnd: Date, now: Date = .now, calendar: Calendar = .current) -> DateInterval {
        let today = calendar.startOfDay(for: now)
        let start: Date = switch self {
        case .last30Days: calendar.date(byAdding: .day, value: -30, to: today)!
        case .last90Days: calendar.date(byAdding: .day, value: -90, to: today)!
        case .thisYear: calendar.dateInterval(of: .year, for: now)!.start
        case .allTime: Self.earliest
        case .custom: calendar.startOfDay(for: customStart)
        }
        let end = self == .custom ? min(customEnd, now) : now
        return DateInterval(start: start, end: max(end, start))
    }
}

/// The Preview: New Activities (each can be turned off), Duplicates already in Apple Health, and Skipped ones with reasons.
struct ImportPreviewView: View {
    let range: DateInterval
    let onImported: () -> Void
    @Environment(ImportModel.self) private var imports
    @Environment(ActivitiesModel.self) private var activities
    @State private var preview: ImportPreview?
    @State private var loadError: String?
    @State private var selected: Set<Int64> = []
    @State private var isStarting = false
    @State private var startError: String?

    var body: some View {
        Group {
            if let preview {
                if preview.isEmpty {
                    ContentUnavailableView("No Garmin Activities", systemImage: "calendar",
                                           description: Text("Garmin has no activities in this range."))
                } else {
                    list(preview)
                }
            } else if let loadError {
                ContentUnavailableView {
                    Label("Couldn't Check Garmin", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(loadError)
                } actions: {
                    Button("Try Again") { Task { await load() } }
                }
            } else {
                ProgressView("Checking Garmin and Apple Health…")
            }
        }
        .navigationTitle("Preview")
        .navigationBarTitleDisplayMode(.inline)
        .task { if preview == nil { await load() } }
        .alert("Couldn't Start Import", isPresented: Binding(get: { startError != nil }, set: { if !$0 { startError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(startError ?? "")
        }
    }

    private func list(_ preview: ImportPreview) -> some View {
        List {
            if !preview.new.isEmpty && !preview.seesOtherAppsWorkouts {
                Section {
                    Label {
                        Text("HealthSync can't see any workouts from other apps in these dates. If Garmin Connect, RunGap or your Apple Watch saved these rides to Apple Health, they'll be imported twice. Check that HealthSync can read Workouts in **Settings › Privacy & Security › Health › HealthSync**.")
                            .font(.subheadline)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                }
            }
            if !preview.new.isEmpty {
                Section {
                    ForEach(preview.new) { activity in
                        Toggle(isOn: Binding(
                            get: { selected.contains(activity.id) },
                            set: { if $0 { selected.insert(activity.id) } else { selected.remove(activity.id) } }
                        )) {
                            GarminActivityRow(activity: activity, units: activities.units)
                        }
                    }
                } header: {
                    HStack {
                        Text("New · \(preview.new.count)")
                        Spacer()
                        Button(selected.count == preview.new.count ? "Select None" : "Select All") {
                            selected = selected.count == preview.new.count ? [] : Set(preview.new.map(\.id))
                        }
                        .font(.subheadline)
                        .textCase(nil)
                    }
                } footer: {
                    Text("Saved to Apple Health with heart rate, power, cadence, speed and route. Names stay in HealthSync.")
                }
            }
            if !preview.duplicates.isEmpty {
                Section {
                    ForEach(preview.duplicates) { duplicate in
                        VStack(alignment: .leading, spacing: 2) {
                            GarminActivityRow(activity: duplicate.activity, units: activities.units)
                            Text("In Apple Health from \(duplicate.workouts.map(\.source.name).uniqued().formatted(.list(type: .and)))")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                } header: {
                    Text("Already in Apple Health · \(preview.duplicates.count)")
                } footer: {
                    Text("Another app already saved these. They aren't imported, so nothing appears twice. Merging them, to add power and cadence, comes in a later update.")
                }
            }
            if !preview.skipped.isEmpty {
                Section("Skipped · \(preview.skipped.count)") {
                    ForEach(preview.skipped) { skipped in
                        VStack(alignment: .leading, spacing: 2) {
                            GarminActivityRow(activity: skipped.activity, units: activities.units)
                            Text(skipped.reason.message)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            Button {
                Task { await startImport(preview) }
            } label: {
                Group {
                    if isStarting {
                        ProgressView()
                    } else {
                        Text(selected.isEmpty ? "Nothing to Import" : "Import \(selected.count) to Apple Health")
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
            .buttonStyle(.glassProminent)
            .disabled(selected.isEmpty || isStarting)
            .padding()
        }
    }

    private func load() async {
        loadError = nil
        do {
            let result = try await imports.buildPreview(range: range)
            preview = result
            selected = Set(result.new.map(\.id))
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "AutoImport") { await startImport(result) }
            #endif
        } catch is CancellationError {
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func startImport(_ preview: ImportPreview) async {
        isStarting = true
        defer { isStarting = false }
        do {
            try await imports.start(preview.new.filter { selected.contains($0.id) })
            onImported()
        } catch {
            startError = error.localizedDescription
        }
    }
}

/// A Garmin Activity's name, date, distance and duration.
struct GarminActivityRow: View {
    let activity: GarminActivity
    let units: UnitPreferences

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: activity.kind.symbolName)
                .foregroundStyle(activity.kind.color)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(activity.name.isEmpty ? activity.typeName : activity.name)
                    .lineLimit(1)
                Text(details)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private var details: String {
        var parts = [activity.start.formatted(date: .abbreviated, time: .shortened)]
        if let meters = activity.distanceMeters, meters > 0 { parts.append(Format.distance(meters: meters, units: units)) }
        parts.append(Format.duration(activity.duration))
        return parts.joined(separator: " · ")
    }
}
