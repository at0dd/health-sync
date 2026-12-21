# Apple Health is the only long-term store of workout data

Workout data lives long-term only in Apple Health. HealthSync's own data (links between services, settings, queues, summaries) is kept locally, and every copy of workout data it holds is temporary or can be rebuilt. Workouts carry only Apple's `HKMetadataKeySyncIdentifier` and `HKMetadataKeySyncVersion`, so HealthSync can replace its own Workouts without creating duplicates. They carry no custom metadata.

## Consequences

- Uploads to Strava are FIT files built from the Apple Health Workout, not Garmin's original file. Strava therefore matches Apple Health, including merged data.
- Apps can't edit or delete Workouts saved by other apps, so replaced Workouts go on a Cleanup Checklist for the user to delete by hand.
