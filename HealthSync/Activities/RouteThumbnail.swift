import Core
import MapKit
import SwiftUI
import UIKit

/// A small route map for a list row, or the activity type's symbol when there's no route.
struct RouteThumbnail: View {
    let workout: WorkoutSummary
    @Environment(ActivitiesModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?
    @State private var hasNoRoute = false

    var body: some View {
        ZStack {
            Rectangle().fill(.fill.tertiary)
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else if hasNoRoute || workout.isIndoor {
                Image(systemName: workout.kind.symbolName)
                    .font(.title)
                    .foregroundStyle(.tint)
            }
        }
        .task(id: "\(workout.id)-\(colorScheme)") {
            guard !workout.isIndoor else { return }
            let key = RouteThumbnailCache.Key(workoutID: workout.id, dark: colorScheme == .dark, scale: displayScale)
            image = await RouteThumbnailCache.shared.image(for: key, size: CGSize(width: 72, height: 72)) {
                try await model.store.route(for: workout.id)
            }
            hasNoRoute = image == nil
        }
    }
}

/// Draws route thumbnails with MapKit and keeps them in the Caches directory, which iOS may clear at any time.
@MainActor
final class RouteThumbnailCache {
    static let shared = RouteThumbnailCache()

    struct Key: Hashable {
        var workoutID: UUID
        var dark: Bool
        var scale: CGFloat

        var fileName: String { "\(workoutID.uuidString)-\(dark ? "dark" : "light")@\(Int(scale))x.png" }
    }

    private var memory: [Key: UIImage] = [:]
    /// Workouts known to have no route, so their route isn't queried again this session.
    private var routeless: Set<UUID> = []
    private let directory: URL = {
        let url = URL.cachesDirectory.appending(path: "RouteThumbnails", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    func image(for key: Key, size: CGSize, loadRoute: () async throws -> [RoutePoint]) async -> UIImage? {
        if let image = memory[key] { return image }
        if routeless.contains(key.workoutID) { return nil }

        let file = directory.appending(path: key.fileName)
        if let data = try? Data(contentsOf: file), let image = UIImage(data: data, scale: key.scale) {
            memory[key] = image
            return image
        }

        guard let route = try? await loadRoute(), route.count > 1 else {
            routeless.insert(key.workoutID)
            return nil
        }
        guard let image = try? await Self.render(route: route, size: size, key: key) else { return nil }
        memory[key] = image
        try? image.pngData()?.write(to: file, options: .atomic)
        return image
    }

    private static func render(route: [RoutePoint], size: CGSize, key: Key) async throws -> UIImage {
        let coordinates = route.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
        let polyline = MKPolyline(coordinates: coordinates, count: coordinates.count)

        let options = MKMapSnapshotter.Options()
        let padding = UIEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        options.mapRect = MKMapView.fitting(polyline.boundingMapRect, size: size, padding: padding)
        options.size = size
        options.scale = key.scale
        options.pointOfInterestFilter = .excludingAll
        options.traitCollection = UITraitCollection(userInterfaceStyle: key.dark ? .dark : .light)

        let snapshot = try await MKMapSnapshotter(options: options).start()
        let format = UIGraphicsImageRendererFormat()
        format.scale = key.scale
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            snapshot.image.draw(at: .zero)
            let path = UIBezierPath()
            for (index, coordinate) in coordinates.enumerated() {
                let point = snapshot.point(for: coordinate)
                index == 0 ? path.move(to: point) : path.addLine(to: point)
            }
            path.lineWidth = 2.5
            path.lineJoinStyle = .round
            path.lineCapStyle = .round
            UIColor.systemOrange.setStroke()
            path.stroke()
        }
    }
}

private extension MKMapView {
    /// The map rect that shows `rect` in a view of `size` with `padding`, without creating a map view.
    static func fitting(_ rect: MKMapRect, size: CGSize, padding: UIEdgeInsets) -> MKMapRect {
        let usableWidth = max(size.width - padding.left - padding.right, 1)
        let usableHeight = max(size.height - padding.top - padding.bottom, 1)
        let pointsPerMapPoint = min(usableWidth / max(rect.width, 1), usableHeight / max(rect.height, 1))
        let width = size.width / pointsPerMapPoint
        let height = size.height / pointsPerMapPoint
        return MKMapRect(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height)
    }
}
