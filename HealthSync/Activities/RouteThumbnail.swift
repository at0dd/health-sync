import Core
import MapKit
import SwiftUI
import UIKit

/// A small route map for a list row, or the activity type's symbol when there's no route.
struct RouteThumbnail: View {
    let workout: WorkoutSummary
    let size: CGFloat
    @Environment(ActivitiesModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?
    @State private var hasNoRoute = false

    /// Garmin Activities have no route until their FIT file is downloaded, which the list never does.
    /// Only Apple Health routes load for thumbnails: Garmin's and Strava's would need a download per row.
    private var canLoadRoute: Bool { !workout.isIndoor && workout.source != .garmin && workout.source != .strava }

    var body: some View {
        ZStack {
            Rectangle().fill(workout.kind.color.opacity(0.15))
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else if hasNoRoute || !canLoadRoute {
                Image(systemName: workout.kind.symbolName)
                    .font(.title2)
                    .foregroundStyle(workout.kind.color)
            }
        }
        .frame(width: size, height: size)
        .task(id: "\(workout.id)-\(colorScheme)") {
            guard canLoadRoute else { return }
            let key = RouteThumbnailCache.Key(
                workoutID: workout.id, kind: workout.kind, dark: colorScheme == .dark, scale: displayScale, size: size
            )
            let store = model.store
            let workoutID = workout.id
            let result = await RouteThumbnailCache.shared.image(for: key) {
                try await store.route(for: workoutID)
            }
            // The row may have scrolled away while the thumbnail was drawn.
            guard !Task.isCancelled else { return }
            image = result
            hasNoRoute = result == nil
        }
    }
}

/// Draws route thumbnails with MapKit and keeps them in the Caches directory, which iOS may clear at any time.
/// Runs off the main thread, and draws at most a few at once so fast scrolling doesn't queue up dozens of map snapshots.
actor RouteThumbnailCache {
    static let shared = RouteThumbnailCache()

    nonisolated struct Key: Hashable, Sendable {
        var workoutID: UUID
        /// The route is drawn in the activity type's colour.
        var kind: ActivityKind
        var dark: Bool
        var scale: CGFloat
        var size: CGFloat

        var fileName: String {
            "\(workoutID.uuidString)-\(kind.rawValue)-\(dark ? "dark" : "light")-\(Int(size))@\(Int(scale))x.png"
        }
    }

    private var memory: [Key: UIImage] = [:]
    /// Workouts known to have no route, so their route isn't queried again this session.
    private var routeless: Set<UUID> = []
    private var activeRenders = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private static let maxConcurrentRenders = 3
    /// Plenty for a 56-point square; full routes can have thousands of points.
    private static let maxThumbnailPoints = 150

    private let directory: URL = {
        let url = URL.cachesDirectory.appending(path: "RouteThumbnails", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    func image(for key: Key, loadRoute: @Sendable () async throws -> [RoutePoint]) async -> UIImage? {
        if let image = memory[key] { return image }
        if routeless.contains(key.workoutID) { return nil }

        let file = directory.appending(path: key.fileName)
        if let data = try? Data(contentsOf: file),
           let image = await UIImage(data: data, scale: key.scale)?.byPreparingForDisplay() {
            memory[key] = image
            return image
        }

        await acquireRenderSlot()
        defer { releaseRenderSlot() }
        // Skip the work if the row scrolled away while waiting for a slot.
        guard !Task.isCancelled else { return nil }

        guard let route = try? await loadRoute(), route.count > 1 else {
            routeless.insert(key.workoutID)
            return nil
        }
        let coordinates = route
            .downsampled(to: Self.maxThumbnailPoints)
            .map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
        let color = await MainActor.run { UIColor(key.kind.color) }
        guard let rendered = try? await Self.render(coordinates: coordinates, key: key, color: color),
              let image = await rendered.byPreparingForDisplay() else { return nil }
        memory[key] = image
        try? rendered.pngData()?.write(to: file, options: .atomic)
        return image
    }

    private func acquireRenderSlot() async {
        if activeRenders < Self.maxConcurrentRenders {
            activeRenders += 1
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func releaseRenderSlot() {
        if waiting.isEmpty {
            activeRenders -= 1
        } else {
            // Hand the slot straight to the next waiter.
            waiting.removeFirst().resume()
        }
    }

    private static func render(coordinates: [CLLocationCoordinate2D], key: Key, color: UIColor) async throws -> UIImage {
        let size = CGSize(width: key.size, height: key.size)
        let polyline = MKPolyline(coordinates: coordinates, count: coordinates.count)

        let options = MKMapSnapshotter.Options()
        options.mapRect = fitting(polyline.boundingMapRect, size: size, padding: 8)
        options.size = size
        options.scale = key.scale
        options.pointOfInterestFilter = .excludingAll
        options.traitCollection = UITraitCollection(userInterfaceStyle: key.dark ? .dark : .light)

        let snapshot = try await MKMapSnapshotter(options: options).start()
        let format = UIGraphicsImageRendererFormat()
        format.scale = key.scale
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            snapshot.image.draw(at: .zero)
            let path = UIBezierPath()
            for (index, coordinate) in coordinates.enumerated() {
                let point = snapshot.point(for: coordinate)
                index == 0 ? path.move(to: point) : path.addLine(to: point)
            }
            path.lineWidth = 2.5
            path.lineJoinStyle = .round
            path.lineCapStyle = .round
            color.setStroke()
            path.stroke()
        }
    }

    /// The map rect that shows `rect` in a square of `size` with `padding` on each side.
    private static func fitting(_ rect: MKMapRect, size: CGSize, padding: CGFloat) -> MKMapRect {
        let usableWidth = max(size.width - 2 * padding, 1)
        let usableHeight = max(size.height - 2 * padding, 1)
        let pointsPerMapPoint = min(usableWidth / max(rect.width, 1), usableHeight / max(rect.height, 1))
        let width = size.width / pointsPerMapPoint
        let height = size.height / pointsPerMapPoint
        return MKMapRect(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height)
    }
}
