import Charts
import Core
import HealthStore
import MapKit
import SwiftUI

/// An Activity's summary, route and charts. When the Activity has several records (a Duplicate Group,
/// or a Workout plus its Garmin Activity), a menu switches between them; the best record is shown first.
/// A Garmin Activity's FIT file is downloaded when it's shown and kept in memory only.
struct ActivityDetailView: View {
    let activity: Activity
    @Environment(ActivitiesModel.self) private var model
    @State private var selectedRecordID: ActivityRecord.ID?
    @State private var content: DetailContent?
    @State private var loadError: String?
    @State private var attempt = 0
    /// Shared across charts so dragging on one shows the same moment on all of them and on the map.
    @State private var selectedDate: Date?

    /// The Activity as it is now: a record may have joined its group since the screen opened,
    /// e.g. when Garmin's Refresh finishes.
    private var current: Activity { model.latest(activity) }

    private var record: ActivityRecord {
        current.records.first { $0.id == selectedRecordID } ?? current.primary
    }
    private var workout: WorkoutSummary { record.summary }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                if let content, content.mapCoordinates.count > 1 {
                    RouteMap(
                        coordinates: content.mapCoordinates,
                        bounds: content.mapBounds,
                        color: workout.kind.color,
                        highlighted: selectedDate.flatMap { content.route.nearest(to: $0) }
                    )
                    .frame(height: 260)
                    .clipShape(.rect(cornerRadius: 20))
                }
                SummaryGrid(workout: workout, units: model.units)
                if let content {
                    ForEach(content.charts) { chart in
                        MeasurementChart(chart: chart, start: workout.start, units: model.units, selectedDate: $selectedDate)
                    }
                } else if let loadError {
                    ContentUnavailableView {
                        Label("Couldn't Load Measurements", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(loadError)
                    } actions: {
                        Button("Try Again") { attempt += 1 }
                    }
                } else {
                    VStack(spacing: 8) {
                        ProgressView()
                        if record.service == .garmin {
                            Text("Downloading from Garmin…").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding()
        }
        .navigationTitle(current.name)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(record.id)-\(attempt)") {
            content = nil
            loadError = nil
            selectedDate = nil
            do {
                content = try await load(record)
            } catch is CancellationError {
            } catch {
                loadError = error.localizedDescription
            }
        }
    }

    private func load(_ record: ActivityRecord) async throws -> DetailContent {
        switch record {
        case .workout(let workout):
            return await DetailContent.load(workout.id, from: model.store)
        case .garmin(let garminActivity):
            let recording = try await model.garminRecording(for: garminActivity.id)
            return await DetailContent.make(series: recording.measurements, route: recording.route)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(current.start.formatted(.dateTime.weekday(.wide).day().month(.wide).year().hour().minute()))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if current.records.count > 1 {
                Picker("Showing", selection: Binding(get: { record.id }, set: { selectedRecordID = $0 })) {
                    ForEach(current.records) { record in
                        Label(recordTitle(record), systemImage: record.service.symbolName).tag(record.id)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .padding(.leading, -12)
                if current.hasDuplicateWorkouts {
                    Label("Apple Health has \(current.workouts.count) Workouts for this Activity.", systemImage: "square.on.square.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            } else {
                Label(recordTitle(record), systemImage: record.service.symbolName)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// "Garmin · Road Cycling" or "Apple Health · Garmin Connect".
    private func recordTitle(_ record: ActivityRecord) -> String {
        switch record {
        case .workout(let workout): "\(Service.appleHealth.displayName) · \(workout.source.name)"
        case .garmin(let garminActivity): "\(Service.garmin.displayName) · \(garminActivity.typeName)"
        }
    }
}

/// Everything the detail screen draws, prepared once off the main thread so that
/// scrolling and dragging across charts only redraw, never recompute.
nonisolated private struct DetailContent: Sendable {
    var route: [RoutePoint]
    var mapCoordinates: [CLLocationCoordinate2D]
    var mapBounds: MKMapRect
    var charts: [ChartData]

    /// Enough points for a smooth line on a phone-width chart or map.
    static let maxChartPoints = 250
    static let maxMapPoints = 1_000

    @concurrent
    static func load(_ workoutID: UUID, from store: any WorkoutStore) async -> DetailContent {
        async let measurements = store.measurements(for: workoutID)
        async let route = store.route(for: workoutID)
        return await make(series: (try? await measurements) ?? [], route: (try? await route) ?? [])
    }

    @concurrent
    static func make(series: [MeasurementSeries], route loadedRoute: [RoutePoint]) async -> DetailContent {
        var series = series
        if !series.contains(where: { $0.kind == .altitude }), let altitude = MeasurementSeries.altitude(from: loadedRoute) {
            series.append(altitude)
        }

        let coordinates = loadedRoute
            .downsampled(to: maxMapPoints)
            .map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
        let bounds = MKPolyline(coordinates: coordinates, count: coordinates.count).boundingMapRect
        let charts = series
            .filter { !$0.isEmpty }
            .sorted { $0.kind.sortOrder < $1.kind.sortOrder }
            .map { ChartData(series: $0, points: $0.averaged(to: maxChartPoints)) }

        return DetailContent(
            route: loadedRoute,
            mapCoordinates: coordinates,
            // Pad so the route isn't flush with the map's edges.
            mapBounds: bounds.insetBy(dx: -bounds.width * 0.15 - 200, dy: -bounds.height * 0.15 - 200),
            charts: charts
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

private struct SummaryGrid: View {
    let workout: WorkoutSummary
    let units: UnitPreferences

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 16) {
            stat("Duration", Format.duration(workout.duration))
            if let meters = workout.distanceMeters, meters > 0 {
                stat("Distance", Format.distance(meters: meters, units: units))
                stat("Avg Speed", Format.speed(metersPerSecond: meters / workout.duration, units: units))
            }
            if let energy = workout.activeEnergyKilocalories {
                stat("Active Energy", Format.energy(kilocalories: energy, units: units))
            }
            if let average = workout.averageHeartRate { stat("Avg Heart Rate", "\(Int(average.rounded())) bpm") }
            if let maximum = workout.maximumHeartRate { stat("Max Heart Rate", "\(Int(maximum.rounded())) bpm") }
            if let average = workout.averagePowerWatts { stat("Avg Power", "\(Int(average.rounded())) W") }
            if let maximum = workout.maximumPowerWatts { stat("Max Power", "\(Int(maximum.rounded())) W") }
            if let cadence = workout.averageCadence { stat("Avg Cadence", "\(Int(cadence.rounded())) rpm") }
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
    let units: UnitPreferences
    @Binding var selectedDate: Date?

    var body: some View {
        let kind = chart.series.kind
        let selected = selectedDate.flatMap { chart.series.sample(nearest: $0) }
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(kind.displayName).font(.headline)
                Spacer()
                if let selected {
                    Text("\(Format.value(selected.value, kind: kind, units: units)) · \(Format.duration(selected.date.timeIntervalSince(start)))")
                        .font(.subheadline.monospacedDigit())
                } else if let average = chart.series.average {
                    Text("Avg \(Format.value(average, kind: kind, units: units))")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            Chart {
                ForEach(chart.points, id: \.date) { sample in
                    let value = units.displayValue(sample.value, for: kind)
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
}
