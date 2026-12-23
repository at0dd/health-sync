# Apple Health is the only long-term store of workout data

Workout data lives long-term only in Apple Health. HealthSync's own data (links between services, settings, queues, summaries) is kept locally, and every copy of workout data it holds is temporary or can be rebuilt. Workouts carry only Apple's `HKMetadataKeySyncIdentifier` and `HKMetadataKeySyncVersion`, so HealthSync can replace its own Workouts without creating duplicates. They carry no custom metadata.

## Consequences

- A merged Workout is uploaded to Strava as a FIT file built from the Apple Health Workout, so Strava matches Apple Health's merged data. A Workout imported from Garmin alone is uploaded as Garmin's original FIT file instead (changed 2026-12-22): it holds the same data and more, so Strava still matches what Apple Health has.
- Apps can't edit or delete Workouts saved by other apps, so replaced Workouts go on a Cleanup Checklist for the user to delete by hand.
