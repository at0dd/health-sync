import Core
import Foundation

/// What one Auto-Sync run does, worked out from the same Previews the user approves by hand
/// (docs/design.md › Moving data › Auto-Sync). Only rides from the start date on are touched. New Garmin
/// rides are imported to Apple Health and, when chosen, uploaded to Strava where it doesn't have them;
/// Strava-only rides are imported when chosen. Rides another app already saved to Apple Health are left
/// for the user to review, because a Merge replaces that app's copy.
public struct AutoSyncPlan: Sendable, Hashable {
    public struct Options: Sendable, Hashable {
        /// Rides that started before this are left alone.
        public var since: Date
        /// Upload new Garmin rides to Strava when Strava doesn't have them yet.
        public var uploadToStrava: Bool
        /// Import rides that are only on Strava, such as from Zwift.
        public var importStravaOnly: Bool

        public init(since: Date, uploadToStrava: Bool = true, importStravaOnly: Bool = false) {
            self.since = since
            self.uploadToStrava = uploadToStrava
            self.importStravaOnly = importStravaOnly
        }
    }

    /// New Garmin rides to import, newest first.
    public var imports: [GarminActivity] = []
    /// Those of `imports` to upload to Strava too.
    public var uploads: [GarminActivity] = []
    /// Strava-only rides to import.
    public var stravaImports: [StravaActivity] = []
    /// Garmin rides already in Apple Health from another app, for the user to merge.
    public var needsReview: [ImportPreview.Duplicate] = []

    public var isEmpty: Bool { imports.isEmpty && stravaImports.isEmpty }

    /// - Parameter garmin: the Garmin Preview, with Strava checked when uploading (`ImportPreview.checkStrava`).
    ///   Without that check nothing is uploaded, since Strava might have the ride already.
    /// - Parameter strava: the Strava Preview, built with Garmin's list so rides on Garmin too are skipped.
    /// - Parameter failed: queue item IDs that failed earlier. They aren't tried again by themselves, so one
    ///   broken ride doesn't fail on every run; the user can retry it from the history.
    public init(garmin: ImportPreview?, strava: StravaImportPreview?, options: Options, failed: Set<String> = []) {
        func isNew(_ start: Date, _ id: String) -> Bool { start >= options.since && !failed.contains(id) }
        if let garmin {
            imports = garmin.new.filter { isNew($0.start, ImportQueue.Item(action: .importGarmin($0)).id) }
            if options.uploadToStrava {
                uploads = garmin.toUpload(from: imports).filter {
                    !failed.contains(ImportQueue.Item(action: .uploadStrava(UploadRequest(garmin: $0))).id)
                }
            }
            needsReview = garmin.duplicates.filter { $0.activity.start >= options.since }
        }
        if let strava, options.importStravaOnly {
            stravaImports = strava.new.filter { isNew($0.start, ImportQueue.Item(action: .importStrava($0)).id) }
        }
    }

    /// The queue actions, oldest ride first, each upload right after its import.
    public var actions: [ImportQueue.Item.Action] {
        let uploading = Set(uploads.map(\.id))
        let garmin = imports.reversed().flatMap { activity -> [ImportQueue.Item.Action] in
            uploading.contains(activity.id) ? [.importGarmin(activity), .uploadStrava(UploadRequest(garmin: activity))] : [.importGarmin(activity)]
        }
        return garmin + stravaImports.reversed().map(ImportQueue.Item.Action.importStrava)
    }

    /// Where a run looks for rides: back to `lookBack` before the last successful check (rides can reach
    /// Garmin hours after they're recorded), at least `minimum` back so rides waiting for review stay
    /// listed, and never before the start date.
    public static func window(since: Date, lastChecked: Date?, now: Date = .now,
                              lookBack: TimeInterval = 7 * 86_400, minimum: TimeInterval = 30 * 86_400) -> DateInterval {
        let back = min(now.addingTimeInterval(-minimum), (lastChecked ?? now).addingTimeInterval(-lookBack))
        let start = min(max(since, back), now)
        return DateInterval(start: start, end: now)
    }
}
