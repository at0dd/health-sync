import Core

/// What the detail screen can do for one Activity: save it to Apple Health when Apple Health has no
/// copy, and upload it to Strava when Strava has none. Both run through the import queue.
public enum ActivityTransfers {
    /// Imports the Activity from Garmin (preferred, for the original file) or Strava when Apple Health has
    /// no copy of it. `nil` when it's already there or its type can't be imported.
    public static func saveToAppleHealth(_ activity: Activity) -> ImportQueue.Item.Action? {
        guard activity.workouts.isEmpty else { return nil }
        if let garmin = activity.garminActivities.first(where: \.isImportable) { return .importGarmin(garmin) }
        if let strava = activity.stravaActivities.first(where: \.isImportable) { return .importStrava(strava) }
        return nil
    }

    /// Uploads HealthSync's Workout (the merged one when there is one) when Strava has no copy. A Garmin
    /// Activity not yet in Apple Health is imported first, then uploaded from the same file. Empty when
    /// Strava has it, or there's nothing of HealthSync's to send: other apps' Workouts aren't uploaded.
    public static func uploadToStrava(_ activity: Activity) -> [ImportQueue.Item.Action] {
        guard activity.stravaActivities.isEmpty else { return [] }
        let own = activity.workouts.filter { $0.source == .healthSync && $0.syncIdentifier?.hasPrefix("strava:") != true }
        if let workout = own.first(where: \.isMerge) ?? own.first {
            let garminID = UploadRequest.garminID(in: workout.syncIdentifier)
            let garmin = activity.garminActivities.first { $0.id == garminID }
            return [.uploadStrava(UploadRequest(workout: workout, garmin: garmin))]
        }
        if let save = saveToAppleHealth(activity), case .importGarmin(let garmin) = save {
            return [save, .uploadStrava(UploadRequest(garmin: garmin))]
        }
        return []
    }
}
