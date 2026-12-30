import Charts
import Core
import HealthStore
import MapKit
import SwiftUI
import SyncEngine

/// An Activity's summary, route and charts. When it has several records (a Duplicate Group, or a
/// Workout plus its Garmin Activity) they're compared side by side: a column each in the stats
/// table and a line each on the charts. Chips show or hide each record. A Garmin Activity's FIT file
/// is downloaded when the screen opens and kept in memory only.
struct ActivityDetailView: View {
    let activity: Activity
    @Environment(ActivitiesModel.self) private var model
    @Environment(ImportModel.self) private var imports
    @State private var loaded: [ActivityRecord.ID: DetailContent] = [:]
    @State private var failures: [ActivityRecord.ID: String] = [:]
    /// Records the user has hidden. Every record is shown at first.
    @State private var hidden: Set<ActivityRecord.ID> = []
    @State private var attempt = 0
    /// Shared across charts so dragging on one shows the same moment on all of them and on the map.
    @State private var selectedDate: Date?
    @State private var showingMerge = false
    @State private var transferError: String?

    /// The Activity as it is now: a record may have joined its group since the screen opened,
    /// e.g. when Garmin's Refresh finishes.
    private var current: Activity { model.latest(activity) }
    private var records: [ActivityRecord] { current.records }
    private var isComparing: Bool { records.count > 1 }

    private var shown: [ActivityRecord] { records.filter { !hidden.contains($0.id) } }

    private func color(_ record: ActivityRecord) -> Color { RecordStyle.color(record, among: records) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                if isComparing || !missingCopies.isEmpty { sourceChips }
                mergeStatus
                if let route = routeContent {
                    RouteMap(
                        coordinates: route.mapCoordinates,
                        bounds: route.mapBounds,
                        color: current.summary.kind.color,
                        highlighted: selectedDate.flatMap { route.route.nearest(to: $0) }
                    )
                    .frame(height: 260)
                    .clipShape(.rect(cornerRadius: 20))
                }
                if isComparing {
                    ComparisonTable(records: shown, summary: summary, swim: { loaded[$0.id]?.swim }, color: color, units: model.units)
                } else {
                    SummaryGrid(workout: records.first.map(summary) ?? current.summary, swim: records.first.flatMap { loaded[$0.id]?.swim }, units: model.units)
                }
                if let laps = lapsContent { LapsTable(laps: laps.laps, activity: current.summary.kind, units: model.units) }
                charts
                loadingState
            }
            .padding()
        }
        // Pull to refresh: this ride's day again from Garmin, Strava and Apple Health, then any record that's new or failed.
        .refreshable {
            await model.refresh(days: [current.summary.start])
            attempt += 1
        }
        .navigationTitle(current.name)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(records.map(\.id))-\(attempt)") { await loadRecords() }
        .sheet(isPresented: $showingMerge) {
            NavigationStack {
                MergeView(request: MergeRequest(activity: current, priority: imports.mergePriority), confirmTitle: "Merge") { request in
                    try await imports.start([], merges: [request])
                }
            }
        }
        .alert("Couldn't Start", isPresented: Binding(get: { transferError != nil }, set: { if !$0 { transferError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(transferError ?? "")
        }
        #if DEBUG
        .onAppear { if UserDefaults.standard.bool(forKey: "OpenMerge"), current.needsMerge { showingMerge = true } }
        #endif
    }

    /// A record's Summary, with what loading added (a Strava Activity's energy, from its own request).
    private func summary(_ record: ActivityRecord) -> WorkoutSummary {
        loaded[record.id]?.summary ?? record.summary
    }

    /// Loads every record not yet loaded, in parallel. Records keep their content when the group changes.
    private func loadRecords() async {
        failures = [:]
        let missing = records.filter { loaded[$0.id] == nil }
        await withTaskGroup(of: (ActivityRecord.ID, Result<DetailContent, Error>).self) { group in
            for record in missing {
                group.addTask {
                    do {
                        let data = try await model.recordData(record)
                        return (record.id, .success(await DetailContent.make(data)))
                    } catch {
                        return (record.id, .failure(error))
                    }
                }
            }
            for await (id, result) in group {
                switch result {
                case .success(let content): loaded[id] = content
                case .failure(let error) where !(error is CancellationError): failures[id] = error.localizedDescription
                case .failure: break
                }
            }
        }
    }

    /// The map comes from the best shown record with a route.
    private var routeContent: DetailContent? {
        imports.mergePriority.sorted(shown).lazy.compactMap { loaded[$0.id] }.first { $0.mapCoordinates.count > 1 }
    }

    /// The laps come from the best shown record that has any.
    private var lapsContent: DetailContent? {
        imports.mergePriority.sorted(shown).lazy.compactMap { loaded[$0.id] }.first { !$0.laps.isEmpty }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(current.start.formatted(.dateTime.weekday(.wide).day().month(.wide).year().hour().minute()))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if !isComparing, let record = records.first {
                Label(recordTitle(record), systemImage: record.service.symbolName)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// One chip per record: tap to show or hide it. At least one stays shown.
    private var sourceChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(isComparing ? records : []) { record in
                    let isShown = !hidden.contains(record.id)
                    Button {
                        var next = hidden
                        if isShown { next.insert(record.id) } else { next.remove(record.id) }
                        if next.count < records.count { hidden = next }
                    } label: {
                        // A legend for the charts and table: tinted with the record's colour while shown, outlined when hidden.
                        HStack(spacing: 6) {
                            if failures[record.id] != nil {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            } else if loaded[record.id] == nil {
                                ProgressView().controlSize(.mini)
                            } else if isShown {
                                Circle().fill(color(record)).frame(width: 8, height: 8)
                            } else {
                                Circle().strokeBorder(Color.secondary, lineWidth: 1).frame(width: 8, height: 8)
                            }
                            Text(RecordStyle.label(record))
                        }
                        .font(.subheadline)
                        .foregroundStyle(isShown ? Color.primary : Color.secondary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(isShown ? color(record).opacity(0.14) : Color.clear))
                        .overlay(Capsule().strokeBorder(isShown ? color(record).opacity(0.45) : Color.secondary.opacity(0.35), lineWidth: 1))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(isShown ? "Shown" : "Hidden")
                }
                ForEach(missingCopies, id: \.service) { missing in
                    // A Garmin-only ride's Strava chip saves to Apple Health first; it only shows "Uploading…"
                    // once the upload itself is waiting, not while a save the user asked for is.
                    let goal = missing.service == .strava ? missing.actions.filter { ImportQueue.Item(action: $0).isUpload } : missing.actions
                    MissingCopyChip(service: missing.service, isQueued: imports.isQueued(goal),
                                    message: confirmMessage(missing.service)) {
                        start(missing.actions)
                    }
                }
            }
        }
        .scrollClipDisabled()
    }

    @ViewBuilder private var mergeStatus: some View {
        if imports.isMerging(current) {
            Label("Merging into one workout…", systemImage: "arrow.triangle.merge")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        } else if current.needsMerge {
            VStack(alignment: .leading, spacing: 10) {
                Label("\(copyCount) Copies of This Activity", systemImage: "square.on.square.fill")
                    .font(.headline)
                    .foregroundStyle(.orange)
                Text("Merging saves one workout to Apple Health with the best of each. \(MergeDescription.text(MergeRequest(activity: current, priority: imports.mergePriority)))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("Merge into One Workout…") { showingMerge = true }
                    .buttonStyle(.glassProminent)
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.orange.opacity(0.08), in: .rect(cornerRadius: 20))
        } else if current.awaitsCleanup {
            Label("Merged. Delete \(copies(of: current.otherAppsWorkouts.map(\.source.name))) in the Health app: see the Cleanup Checklist in Transfers.",
                  systemImage: "checkmark.circle.fill")
                .font(.footnote)
                .foregroundStyle(.green)
        }
    }

    /// What the share button can do for this Activity: each action only when that place has no copy
    /// yet and its Service is connected.
    private var saveActions: [ImportQueue.Item.Action] {
        let save = ActivityTransfers.saveToAppleHealth(current).map { [$0] } ?? []
        return imports.canRun(save) ? save : []
    }

    private var uploadActions: [ImportQueue.Item.Action] {
        let upload = ActivityTransfers.uploadToStrava(current)
        return imports.canRun(upload) ? upload : []
    }

    /// Uploading a ride that's only on Garmin saves it to Apple Health first.
    private var uploadSavesFirst: Bool { uploadActions.count > 1 }

    /// Places without a copy that HealthSync can fill: Apple Health, then Strava.
    private var missingCopies: [(service: Service, actions: [ImportQueue.Item.Action])] {
        [(Service.appleHealth, saveActions), (.strava, uploadActions)].filter { !$0.1.isEmpty }
    }

    private func confirmMessage(_ service: Service) -> String {
        if service == .strava {
            return uploadSavesFirst ? "HealthSync saves it to Apple Health first, then sends Garmin's original file to Strava."
                : "HealthSync sends this ride to Strava, where it shows with your usual privacy settings."
        }
        return current.garminActivities.isEmpty ? "HealthSync rebuilds it from Strava's per-second data and saves it to Apple Health."
            : "HealthSync saves it to Apple Health from Garmin's file, with power, cadence and route."
    }

    private func start(_ actions: [ImportQueue.Item.Action]) {
        Task {
            do {
                try await imports.start(actions: actions)
            } catch {
                transferError = error.localizedDescription
            }
        }
    }

    private var copyCount: Int {
        let hasGarminCopy = !current.garminActivities.isEmpty || current.workouts.contains { $0.source == .healthSync }
        return current.otherAppsWorkouts.count + (hasGarminCopy ? 1 : 0)
    }

    @ViewBuilder private var charts: some View {
        let kinds = MeasurementKind.allCases.filter { kind in
            shown.contains { loaded[$0.id]?.charts.contains { $0.id == kind } ?? false }
        }
        let start = shown.map(\.summary.start).min() ?? current.start
        ForEach(kinds, id: \.self) { kind in
            let lines = shown.compactMap { record -> ComparisonChart.Line? in
                guard let chart = loaded[record.id]?.charts.first(where: { $0.id == kind }) else { return nil }
                return ComparisonChart.Line(id: record.id, label: RecordStyle.label(record), color: color(record), chart: chart)
            }
            if isComparing {
                ComparisonChart(kind: kind, lines: lines, start: start, activity: current.summary.kind, units: model.units, selectedDate: $selectedDate)
            } else if let line = lines.first {
                MeasurementChart(chart: line.chart, start: start, activity: current.summary.kind, units: model.units, selectedDate: $selectedDate)
            }
        }
    }

    @ViewBuilder private var loadingState: some View {
        if !failures.isEmpty {
            ContentUnavailableView {
                Label("Couldn't Load Measurements", systemImage: "exclamationmark.triangle")
            } description: {
                Text(failures.map { id, message in
                    let label = records.first { $0.id == id }.map(RecordStyle.label) ?? ""
                    return isComparing ? "\(label): \(message)" : message
                }.sorted().joined(separator: "\n"))
            } actions: {
                Button("Try Again") { attempt += 1 }
            }
        } else if shown.contains(where: { loaded[$0.id] == nil }) {
            VStack(spacing: 8) {
                ProgressView()
                let downloading = [Service.garmin, .strava].filter { service in
                    shown.contains { $0.service == service && loaded[$0.id] == nil }
                }
                if !downloading.isEmpty {
                    Text("Downloading from \(downloading.map(\.displayName).formatted(.list(type: .and)))…")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    /// "Garmin · Road Cycling", "Strava · Gravel Ride" or "Apple Health · Garmin Connect".
    private func recordTitle(_ record: ActivityRecord) -> String {
        switch record {
        case .workout(let workout): "\(Service.appleHealth.displayName) · \(workout.source.name)"
        case .garmin(let garminActivity): "\(Service.garmin.displayName) · \(garminActivity.typeName)"
        case .strava(let stravaActivity): "\(Service.strava.displayName) · \(stravaActivity.typeName)"
        }
    }
}

/// One line per record on the same chart. The header shows each record's value under the finger, or its average.
private struct ComparisonChart: View {
    struct Line: Identifiable {
        var id: ActivityRecord.ID
        var label: String
        var color: Color
        var chart: ChartData
    }

    let kind: MeasurementKind
    let lines: [Line]
    let start: Date
    let activity: ActivityKind
    let units: UnitPreferences
    @Binding var selectedDate: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(Format.title(kind, activity: activity)).font(.headline)
                Spacer()
                Text(selectedDate.map { Format.duration($0.timeIntervalSince(start)) } ?? "Avg")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 14) {
                ForEach(lines) { line in
                    HStack(spacing: 5) {
                        Circle().fill(line.color).frame(width: 8, height: 8)
                        Text(value(for: line).map { Format.value($0, kind: kind, activity: activity, units: units) } ?? "–")
                            .font(.subheadline.monospacedDigit())
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(line.label)
                }
            }
            Chart {
                ForEach(lines) { line in
                    ForEach(line.chart.points, id: \.date) { sample in
                        LineMark(
                            x: .value("Time", sample.date),
                            y: .value(kind.displayName, kind.plotted(sample.value, activity: activity, units: units)),
                            series: .value("Source", line.label)
                        )
                        .foregroundStyle(line.color)
                        .lineStyle(StrokeStyle(lineWidth: 1.5))
                    }
                }
                if let selectedDate {
                    RuleMark(x: .value("Selected", selectedDate))
                        .foregroundStyle(.secondary)
                }
            }
            .chartXSelection(value: $selectedDate)
            .paceAxis(kind == .speed && activity.showsPace, activity: activity, units: units)
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let date = value.as(Date.self) { Text(Format.duration(date.timeIntervalSince(start))) }
                    }
                }
            }
            .frame(height: 160)
        }
    }

    /// The value under the finger (when that record has a reading within 30 seconds), otherwise the average.
    private func value(for line: Line) -> Double? {
        guard let selectedDate else { return line.chart.series.average }
        guard let sample = line.chart.series.sample(nearest: selectedDate),
              abs(sample.date.timeIntervalSince(selectedDate)) <= 30 else { return nil }
        return sample.value
    }
}

/// The records' Summaries side by side: one column each, a row per figure any of them has.
private struct ComparisonTable: View {
    let records: [ActivityRecord]
    let summary: (ActivityRecord) -> WorkoutSummary
    let swim: (ActivityRecord) -> SwimDetails?
    let color: (ActivityRecord) -> Color
    let units: UnitPreferences

    private struct Row: Identifiable {
        var id: String { title }
        var title: String
        var value: (WorkoutSummary) -> String?
    }

    /// Swims' own figures, which come with the Measurements rather than the Summary.
    private var visibleSwimFigures: [(title: String, value: (SwimDetails) -> String?)] {
        Format.swimFigures.filter { figure in records.contains { swim($0).flatMap(figure.value) != nil } }
    }

    private var rows: [Row] {
        [
            Row(title: "Start") { $0.start.formatted(date: .omitted, time: .shortened) },
            Row(title: "Duration") { Format.duration($0.activeDuration) },
            Row(title: "Elapsed") { ($0.pausedDuration ?? 0) >= 1 ? Format.duration($0.duration) : nil },
            Row(title: "Distance") { s in s.distanceMeters.flatMap { $0 > 0 ? Format.distance(meters: $0, units: units) : nil } },
            Row(title: records.contains { summary($0).kind.showsPace } ? "Avg Pace" : "Avg Speed") { Format.averageSpeed($0, units: units) },
            Row(title: "Elevation Gain") { $0.elevationGainMeters.map { Format.value($0, kind: .altitude, activity: .other, units: units) } },
            Row(title: "Energy") { $0.activeEnergyKilocalories.map { Format.energy(kilocalories: $0, units: units) } },
            Row(title: "Avg Heart Rate") { $0.averageHeartRate.map { "\(Int($0.rounded())) bpm" } },
            Row(title: "Max Heart Rate") { $0.maximumHeartRate.map { "\(Int($0.rounded())) bpm" } },
            Row(title: "Avg Power") { $0.averagePowerWatts.map { "\(Int($0.rounded())) W" } },
            Row(title: "Max Power") { $0.maximumPowerWatts.map { "\(Int($0.rounded())) W" } },
            Row(title: "Avg Cadence") { s in s.averageCadence.map { Format.cadence($0, activity: s.kind) } },
        ]
    }

    var body: some View {
        let visible = rows.filter { row in records.contains { row.value(summary($0)) != nil } }
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                GridRow {
                    Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    ForEach(records) { record in
                        Text(RecordStyle.label(record))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(color(record))
                    }
                }
                Divider()
                ForEach(visible) { row in
                    GridRow {
                        cells(row.title) { row.value(summary($0)) }
                    }
                }
                ForEach(visibleSwimFigures, id: \.title) { figure in
                    GridRow {
                        cells(figure.title) { swim($0).flatMap(figure.value) }
                    }
                }
            }
        }
    }

    @ViewBuilder private func cells(_ title: String, value: @escaping (ActivityRecord) -> String?) -> some View {
        Text(title)
            .font(.caption)
            .foregroundStyle(.secondary)
        ForEach(records) { record in
            let value = value(record)
            Text(value ?? "—")
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(value == nil ? .tertiary : .primary)
        }
    }
}

/// Everything the detail screen draws, prepared once off the main thread so that
/// scrolling and dragging across charts only redraw, never recompute.
nonisolated private struct DetailContent: Sendable {
    var summary: WorkoutSummary
    var route: [RoutePoint]
    var mapCoordinates: [CLLocationCoordinate2D]
    var mapBounds: MKMapRect
    var charts: [ChartData]
    var laps: [Laps.Summary]
    var swim: SwimDetails?

    /// Enough points for a smooth line on a phone-width chart or map.
    static let maxChartPoints = 250
    static let maxMapPoints = 1_000

    @concurrent
    static func make(_ data: RecordData) async -> DetailContent {
        let loadedRoute = data.route
        var series = data.measurements
        if !series.contains(where: { $0.kind == .altitude }), let altitude = MeasurementSeries.altitude(from: loadedRoute) {
            series.append(altitude)
        }

        let coordinates = loadedRoute
            .downsampled(to: maxMapPoints)
            .map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
        let bounds = MKPolyline(coordinates: coordinates, count: coordinates.count).boundingMapRect
        let charts = series
            // A Measurement that's zero throughout, like the speed Strava sends for an activity without GPS, says nothing.
            .filter { series in series.samples.contains { $0.value != 0 } }
            .sorted { $0.kind.sortOrder < $1.kind.sortOrder }
            .map { ChartData(series: $0, points: $0.averaged(to: maxChartPoints)) }

        return DetailContent(
            summary: data.summary,
            route: loadedRoute,
            mapCoordinates: coordinates,
            // Pad so the route isn't flush with the map's edges.
            mapBounds: bounds.insetBy(dx: -bounds.width * 0.15 - 200, dy: -bounds.height * 0.15 - 200),
            charts: charts,
            laps: Laps.summaries(Laps.clipped(data.laps, from: data.summary.start, to: data.summary.end),
                                 pauses: data.pauses, measurements: data.measurements),
            swim: data.swim
        )
    }
}

nonisolated private struct ChartData: Identifiable, Sendable {
    /// The full-resolution series, for exact values under the user's finger.
    var series: MeasurementSeries
    /// The averaged points that are actually drawn.
    var points: [MeasurementSample]

    var id: MeasurementKind { series.kind }
}

nonisolated private extension MeasurementKind {
    var sortOrder: Int { MeasurementKind.allCases.firstIndex(of: self) ?? 0 }

    var color: Color {
        switch self {
        case .heartRate: .red
        case .power: .purple
        case .cadence: .teal
        case .speed: .blue
        case .altitude: .green
        }
    }
}

private extension MeasurementKind {
    /// The height drawn on a chart. Pace is drawn as speed, so faster is higher and standing still is zero;
    /// `paceAxis` labels it.
    func plotted(_ value: Double, activity: ActivityKind, units: UnitPreferences) -> Double {
        self == .speed && activity.showsPace ? value : units.displayValue(value, for: self)
    }
}

private extension View {
    /// Labels a chart of speeds in metres per second with paces.
    @ViewBuilder func paceAxis(_ shown: Bool, activity: ActivityKind, units: UnitPreferences) -> some View {
        if shown {
            chartYAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let speed = value.as(Double.self),
                           let pace = Format.paceTime(metersPerSecond: speed, activity: activity, units: units) { Text(pace) }
                    }
                }
            }
        } else {
            self
        }
    }
}

private struct SummaryGrid: View {
    let workout: WorkoutSummary
    let swim: SwimDetails?
    let units: UnitPreferences

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 16) {
            stat("Duration", Format.duration(workout.activeDuration))
            if (workout.pausedDuration ?? 0) >= 1 { stat("Elapsed", Format.duration(workout.duration)) }
            if let meters = workout.distanceMeters, meters > 0 {
                stat("Distance", Format.distance(meters: meters, units: units))
            }
            if let speed = Format.averageSpeed(workout, units: units) { stat(workout.kind.showsPace ? "Avg Pace" : "Avg Speed", speed) }
            if let climb = workout.elevationGainMeters {
                stat("Elevation Gain", Format.value(climb, kind: .altitude, activity: workout.kind, units: units))
            }
            if let energy = workout.activeEnergyKilocalories {
                stat("Active Energy", Format.energy(kilocalories: energy, units: units))
            }
            if let average = workout.averageHeartRate { stat("Avg Heart Rate", "\(Int(average.rounded())) bpm") }
            if let maximum = workout.maximumHeartRate { stat("Max Heart Rate", "\(Int(maximum.rounded())) bpm") }
            if let average = workout.averagePowerWatts { stat("Avg Power", "\(Int(average.rounded())) W") }
            if let maximum = workout.maximumPowerWatts { stat("Max Power", "\(Int(maximum.rounded())) W") }
            if let cadence = workout.averageCadence { stat("Avg Cadence", Format.cadence(cadence, activity: workout.kind)) }
            if let swim {
                ForEach(Format.swimFigures, id: \.title) { figure in
                    if let value = figure.value(swim) { stat(figure.title, value) }
                }
            }
        }
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold).monospacedDigit())
        }
        .accessibilityElement(children: .combine)
    }
}

/// One row per lap, with the figures any lap has.
private struct LapsTable: View {
    let laps: [Laps.Summary]
    let activity: ActivityKind
    let units: UnitPreferences

    private var columns: [(title: String, value: (Laps.Summary) -> String?)] {
        let all: [(title: String, value: (Laps.Summary) -> String?)] = [
            ("Time", { Format.duration($0.duration) }),
            (Format.title(.speed, activity: activity), { $0.averageSpeed.map { Format.value($0, kind: .speed, activity: activity, units: units) } }),
            ("Power", { $0.averagePowerWatts.map { Format.value($0, kind: .power, activity: activity, units: units) } }),
            ("Heart Rate", { $0.averageHeartRate.map { Format.value($0, kind: .heartRate, activity: activity, units: units) } }),
        ]
        return all.filter { column in laps.contains { column.value($0) != nil } }
    }

    var body: some View {
        let columns = columns
        VStack(alignment: .leading, spacing: 8) {
            Text("Laps").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Text("Lap")
                    ForEach(columns, id: \.title) { Text($0.title) }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                Divider()
                ForEach(laps) { lap in
                    GridRow {
                        Text("\(lap.id)").foregroundStyle(.secondary)
                        ForEach(columns, id: \.title) { column in
                            Text(column.value(lap) ?? "–").frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .font(.subheadline.monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

private struct RouteMap: View {
    let coordinates: [CLLocationCoordinate2D]
    let bounds: MKMapRect
    let color: Color
    let highlighted: RoutePoint?

    var body: some View {
        Map(initialPosition: .rect(bounds)) {
            MapPolyline(coordinates: coordinates)
                .stroke(color, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
            if let highlighted {
                Annotation("", coordinate: CLLocationCoordinate2D(latitude: highlighted.latitude, longitude: highlighted.longitude)) {
                    Circle().fill(.white).stroke(color, lineWidth: 3).frame(width: 14, height: 14)
                }
            }
        }
        .mapStyle(.standard(elevation: .flat, pointsOfInterest: .excludingAll))
    }
}

private struct MeasurementChart: View {
    let chart: ChartData
    let start: Date
    let activity: ActivityKind
    let units: UnitPreferences
    @Binding var selectedDate: Date?

    var body: some View {
        let kind = chart.series.kind
        let selected = selectedDate.flatMap { chart.series.sample(nearest: $0) }
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(Format.title(kind, activity: activity)).font(.headline)
                Spacer()
                if let selected {
                    Text("\(Format.value(selected.value, kind: kind, activity: activity, units: units)) · \(Format.duration(selected.date.timeIntervalSince(start)))")
                        .font(.subheadline.monospacedDigit())
                } else if let average = chart.series.average {
                    Text("Avg \(Format.value(average, kind: kind, activity: activity, units: units))")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            Chart {
                ForEach(chart.points, id: \.date) { sample in
                    let value = kind.plotted(sample.value, activity: activity, units: units)
                    AreaMark(x: .value("Time", sample.date), y: .value(kind.displayName, value))
                        .foregroundStyle(kind.color.opacity(0.15))
                    LineMark(x: .value("Time", sample.date), y: .value(kind.displayName, value))
                        .foregroundStyle(kind.color)
                        .lineStyle(StrokeStyle(lineWidth: 1.5))
                }
                if let selected {
                    RuleMark(x: .value("Selected", selected.date))
                        .foregroundStyle(.secondary)
                }
            }
            .chartXSelection(value: $selectedDate)
            .paceAxis(kind == .speed && activity.showsPace, activity: activity, units: units)
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let date = value.as(Date.self) { Text(Format.duration(date.timeIntervalSince(start))) }
                    }
                }
            }
            .frame(height: 140)
        }
    }
}

#Preview {
    let workout = SampleWorkouts.generate(count: 40, endingAt: .now).workouts.first { $0.kind == .cycling && !$0.isIndoor }!
    NavigationStack {
        ActivityDetailView(activity: Activity(records: [.workout(workout)]))
    }
    .environment(ActivitiesModel.preview)
    .environment(ImportModel.preview)
}

/// A dashed chip for a place that doesn't have this ride yet: "+ Apple Health", or "Uploading…" while it's queued.
/// Tapping it asks to confirm, in a popover pointing at the chip itself.
private struct MissingCopyChip: View {
    let service: Service
    let isQueued: Bool
    let message: String
    let action: () -> Void
    @State private var confirming = false

    var body: some View {
        Button { confirming = true } label: {
            HStack(spacing: 6) {
                if isQueued {
                    ProgressView().controlSize(.mini)
                    Text(service == .strava ? "Uploading…" : "Saving…")
                } else {
                    Image(systemName: "plus")
                    Text(service.displayName)
                }
            }
            .font(.subheadline)
            .foregroundStyle(isQueued ? Color.secondary : Color.accentColor)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .overlay(Capsule().strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3])).foregroundStyle(Color.secondary.opacity(0.6)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isQueued)
        .accessibilityLabel(service == .strava ? "Upload to Strava" : "Save to Apple Health")
        .confirmationDialog(service == .strava ? "Upload to Strava?" : "Save to Apple Health?", isPresented: $confirming,
                            titleVisibility: .visible) {
            Button(service == .strava ? "Upload" : "Save", action: action)
        } message: {
            Text(message)
        }
    }
}
