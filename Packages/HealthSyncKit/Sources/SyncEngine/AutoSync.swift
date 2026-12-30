import Core
import Foundation

/// What one Auto-Sync run does, worked out from the same Previews the user approves by hand
/// (docs/design.md › Moving data › Auto-Sync). Only activities from the start date on are touched. New Garmin
/// activities are imported to Apple Health and, when chosen, uploaded to Strava where it doesn't have them;
/// Strava-only activities are imported when chosen. Activities another app already saved to Apple Health are left
/// for the user to review, because a Merge replaces that app's copy.
public struct AutoSyncPlan: Sendable, Hashable {
    public struct Options: Sendable, Hashable {
        /// Activities that started before this are left alone.
        public var since: Date
        /// Upload new Garmin activities to Strava when Strava doesn't have them yet.
        public var uploadToStrava: Bool
        /// Import activities that are only on Strava, such as from Zwift.
        public var importStravaOnly: Bool
        /// Activity types to leave alone. What's left out is kept, rather than what's chosen, so types HealthSync
        /// learns later are included.
        public var skippedSports: Set<ActivityKind>
        /// Activity types to save to Apple Health but not upload.
        public var skippedUploads: Set<ActivityKind>

        public init(since: Date, uploadToStrava: Bool = true, importStravaOnly: Bool = false,
                    skippedSports: Set<ActivityKind> = [], skippedUploads: Set<ActivityKind> = []) {
            self.since = since
            self.uploadToStrava = uploadToStrava
            self.importStravaOnly = importStravaOnly
            self.skippedSports = skippedSports
            self.skippedUploads = skippedUploads
        }
    }

    /// New Garmin activities to import, newest first.
    public var imports: [GarminActivity] = []
    /// Those of `imports` to upload to Strava too.
    public var uploads: [GarminActivity] = []
    /// Strava-only activities to import.
    public var stravaImports: [StravaActivity] = []
    /// Garmin activities already in Apple Health from another app, for the user to merge.
    public var needsReview: [ImportPreview.Duplicate] = []

    public var isEmpty: Bool { imports.isEmpty && stravaImports.isEmpty }

    /// - Parameter garmin: the Garmin Preview, with Strava checked when uploading (`ImportPreview.checkStrava`).
    ///   Without that check nothing is uploaded, since Strava might have the activity already.
    /// - Parameter strava: the Strava Preview, built with Garmin's list so activities on Garmin too are skipped.
    /// - Parameter failed: queue item IDs that failed earlier. They aren't tried again by themselves, so one
    ///   broken activity doesn't fail on every run; the user can retry it from the history.
    public init(garmin: ImportPreview?, strava: StravaImportPreview?, options: Options, failed: Set<String> = []) {
        func isNew(_ start: Date, _ kind: ActivityKind, _ id: String) -> Bool {
            start >= options.since && !options.skippedSports.contains(kind) && !failed.contains(id)
        }
        if let garmin {
            imports = garmin.new.filter { isNew($0.start, $0.kind, ImportQueue.Item(action: .importGarmin($0)).id) }
            if options.uploadToStrava {
                uploads = garmin.toUpload(from: imports).filter {
                    !options.skippedUploads.contains($0.kind)
                        && !failed.contains(ImportQueue.Item(action: .uploadStrava(UploadRequest(garmin: $0))).id)
                }
            }
            needsReview = garmin.duplicates.filter { $0.activity.start >= options.since && !options.skippedSports.contains($0.activity.kind) }
        }
        if let strava, options.importStravaOnly {
            stravaImports = strava.new.filter { isNew($0.start, $0.kind, ImportQueue.Item(action: .importStrava($0)).id) }
        }
    }

    /// The queue actions, oldest activity first, each upload right after its import.
    public var actions: [ImportQueue.Item.Action] {
        let uploading = Set(uploads.map(\.id))
        let garmin = imports.reversed().flatMap { activity -> [ImportQueue.Item.Action] in
            uploading.contains(activity.id) ? [.importGarmin(activity), .uploadStrava(UploadRequest(garmin: activity))] : [.importGarmin(activity)]
        }
        return garmin + stravaImports.reversed().map(ImportQueue.Item.Action.importStrava)
    }

    /// Where a run looks for activities: back to `lookBack` before the last successful check (activities can reach
    /// Garmin hours after they're recorded), at least `minimum` back so activities waiting for review stay
    /// listed, and never before the start date.
    public static func window(since: Date, lastChecked: Date?, now: Date = .now,
                              lookBack: TimeInterval = 7 * 86_400, minimum: TimeInterval = 30 * 86_400) -> DateInterval {
        let back = min(now.addingTimeInterval(-minimum), (lastChecked ?? now).addingTimeInterval(-lookBack))
        let start = min(max(since, back), now)
        return DateInterval(start: start, end: now)
    }
}
