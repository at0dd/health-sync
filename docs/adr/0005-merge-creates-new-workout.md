# A Merge creates a new Workout, with each Measurement taken whole from one record

Merging a Duplicate Group creates a new Workout in Apple Health instead of changing existing ones, because apps can't change Workouts other apps saved. Each Measurement (heart rate, power, cadence, route and so on) is taken whole from one record, chosen by a user-set Merge Priority (default Garmin FIT → other Apple Health Source Apps → Strava). It can be overridden per Merge. Blending data within one Measurement was rejected because data from different devices doesn't line up.

## Consequences

- Replaced Workouts from other apps go on the Cleanup Checklist.
- Strava has no delete or merge API, so a Strava Activity that already exists is never re-uploaded. Only its name and description can be updated.
