import Charts
import Core
import HealthStore
import MapKit
import SwiftUI

struct WorkoutDetailView: View {
    let workout: WorkoutSummary
    @Environment(ActivitiesModel.self) private var model
    @State private var measurements: [MeasurementSeries] = []
    @State private var route: [RoutePoint] = []
    @State private var isLoading = true
    /// Shared across charts so dragging on one shows the same moment on all of them.
    @State private var selectedDate: Date?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                if route.count > 1 {
                    RouteMap(route: route, highlighted: selectedDate.flatMap(point(at:)))
                        .frame(height: 260)
                        .clipShape(.rect(cornerRadius: 20))
                }
                SummaryGrid(workout: workout, units: model.units)
                if isLoading {
                    ProgressView().frame(maxWidth: .infinity)
                }
                ForEach(measurements, id: \.kind) { series in
                    MeasurementChart(series: series, start: workout.start, units: model.units, selectedDate: $selectedDate)
                }
            }
            .padding()
        }
        .navigationTitle(workout.typeName)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: workout.id) { await load() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(workout.start.formatted(.dateTime.weekday(.wide).day().month(.wide).year().hour().minute()))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Label(workout.source.name, systemImage: "app.badge")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        async let measurements = model.store.measurements(for: workout.id)
        async let route = model.store.route(for: workout.id)
        self.measurements = (try? await measurements)?.sorted { $0.kind.sortOrder < $1.kind.sortOrder } ?? []
        self.route = (try? await route) ?? []
    }

    private func point(at date: Date) -> RoutePoint? {
        route.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
    }
}

private extension MeasurementKind {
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
    let route: [RoutePoint]
    let highlighted: RoutePoint?

    var body: some View {
        let coordinates = route.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
        Map(initialPosition: .rect(MKPolyline(coordinates: coordinates, count: coordinates.count).boundingMapRect.insetBy(dx: -500, dy: -500))) {
            MapPolyline(coordinates: coordinates)
                .stroke(.orange, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
            if let highlighted {
                Annotation("", coordinate: CLLocationCoordinate2D(latitude: highlighted.latitude, longitude: highlighted.longitude)) {
                    Circle().fill(.white).stroke(.orange, lineWidth: 3).frame(width: 14, height: 14)
                }
            }
        }
        .mapStyle(.standard(elevation: .flat, pointsOfInterest: .excludingAll))
    }
}

private struct MeasurementChart: View {
    let series: MeasurementSeries
    let start: Date
    let units: UnitPreferences
    @Binding var selectedDate: Date?

    /// Charts with thousands of points are slow; averaging into buckets keeps the shape.
    private var points: [MeasurementSample] {
        let maxPoints = 600
        guard series.samples.count > maxPoints else { return series.samples }
        let bucket = Int((Double(series.samples.count) / Double(maxPoints)).rounded(.up))
        return stride(from: 0, to: series.samples.count, by: bucket).map { index in
            let slice = series.samples[index..<min(index + bucket, series.samples.count)]
            return MeasurementSample(date: slice.first!.date, value: slice.reduce(0) { $0 + $1.value } / Double(slice.count))
        }
    }

    var body: some View {
        let selected = selectedDate.flatMap { series.sample(nearest: $0) }
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(series.kind.displayName).font(.headline)
                Spacer()
                if let selected {
                    Text("\(Format.value(selected.value, kind: series.kind, units: units)) · \(Format.duration(selected.date.timeIntervalSince(start)))")
                        .font(.subheadline.monospacedDigit())
                } else if let average = series.average {
                    Text("Avg \(Format.value(average, kind: series.kind, units: units))")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            Chart {
                ForEach(points, id: \.date) { sample in
                    AreaMark(x: .value("Time", sample.date), y: .value(series.kind.displayName, units.displayValue(sample.value, for: series.kind)))
                        .foregroundStyle(series.kind.color.opacity(0.15).gradient)
                    LineMark(x: .value("Time", sample.date), y: .value(series.kind.displayName, units.displayValue(sample.value, for: series.kind)))
                        .foregroundStyle(series.kind.color)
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
    let model = ActivitiesModel.preview
    NavigationStack {
        WorkoutDetailView(workout: SampleWorkoutsPreview.ride)
    }
    .environment(model)
}

private enum SampleWorkoutsPreview {
    static let ride = SampleWorkouts.generate(count: 40, endingAt: .now).workouts.first { $0.kind == .cycling && !$0.isIndoor }!
}
