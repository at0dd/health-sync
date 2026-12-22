import Core
import Foundation
import HealthStore

/// Workouts saved by other apps that a Merge replaced. Apps can't delete other apps' Workouts,
/// so the user deletes them in the Health app; each is ticked off once it's gone (GLOSSARY.md › Cleanup Checklist).
public actor CleanupChecklist {
    public struct Item: Codable, Sendable, Hashable, Identifiable {
        public var workout: WorkoutSummary
        public var mergedAt: Date
        public var id: UUID { workout.id }

        public init(workout: WorkoutSummary, mergedAt: Date) {
            self.workout = workout
            self.mergedAt = mergedAt
        }
    }

    /// Oldest Merge first, then by the Workout's start.
    public private(set) var items: [Item]
    private let fileURL: URL?

    /// - Parameter fileURL: where the list is kept between launches, or `nil` to keep it in memory.
    public init(fileURL: URL?) {
        self.fileURL = fileURL
        items = fileURL
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode([Item].self, from: $0) } ?? []
    }

    public static var defaultFileURL: URL {
        URL.applicationSupportDirectory.appending(path: "CleanupChecklist.json")
    }

    public func add(_ workouts: [WorkoutSummary], mergedAt: Date = .now) {
        let known = Set(items.map(\.id))
        items += workouts.filter { !known.contains($0.id) }.sorted { $0.start < $1.start }.map { Item(workout: $0, mergedAt: mergedAt) }
        save()
    }

    public func remove(_ ids: Set<UUID>) {
        items.removeAll { ids.contains($0.id) }
        save()
    }

    /// Ticks off Workouts no longer in Apple Health. Does nothing unless some other app's Workout is
    /// visible: without read access every Workout would look deleted.
    @discardableResult
    public func reconcile(with store: any WorkoutStore) async -> [Item] {
        guard !items.isEmpty,
              let recent = try? await store.workouts(matching: .all, before: nil, limit: 100).workouts,
              recent.contains(where: { $0.source != .healthSync }) else { return items }
        var gone: Set<UUID> = []
        for item in items {
            do {
                if try await store.workout(id: item.id) == nil { gone.insert(item.id) }
            } catch {
                // Apple Health is locked or failed: try again later.
                return items
            }
        }
        if !gone.isEmpty { remove(gone) }
        return items
    }

    private func save() {
        guard let fileURL else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(items).write(to: fileURL, options: .atomic)
        } catch {
            // Losing the list only loses the reminder; the Workouts stay in Apple Health.
        }
    }
}
