# HealthSync

HealthSync is an iPhone app that shows every workout in Apple Health and moves activity data between Garmin Connect, Apple Health and Strava.

## Language

### Places data lives

**Service**:
One of the three places HealthSync moves data between: Apple Health, Garmin Connect or Strava.
_Avoid_: Provider, platform, integration

**Source App**:
The app that saved a workout into Apple Health (Apple Watch Workout, Garmin Connect, Zwift, HealthSync itself).
_Avoid_: Source (on its own), origin, device

**Source of Truth**:
Apple Health. The only place where HealthSync keeps workout data long-term.

### Things being moved

**Activity**:
One real-world session of exercise, however many Services hold a copy of it.
_Avoid_: Session, entry

**Workout**:
An Activity's record in Apple Health.
_Avoid_: Using "Workout" for Garmin or Strava records

**Garmin Activity** / **Strava Activity**:
An Activity's record in Garmin Connect or Strava.

**Measurement**:
One type of recorded data over time within an Activity, such as heart rate, power, cadence, speed, altitude or route.
_Avoid_: Stream, channel, series, metric

**Summary**:
An Activity's headline figures (date, type, duration, distance, name) without its Measurements.

### Combining copies

**Duplicate Group**:
Records from one or more Services that are judged to be the same Activity: the same broad activity type, with at least 50% time overlap or starts within 2 minutes.
_Avoid_: Match, conflict

**Merge**:
Creating one new Workout from a Duplicate Group. Each Measurement is taken whole from a single record, chosen by the Merge Priority.
_Avoid_: Combine, blend, dedupe

**Merge Priority**:
The user's order of preference for which record supplies each Measurement in a Merge.

**Cleanup Checklist**:
The list of Workouts saved by other Source Apps that a Merge has replaced and that the user must delete by hand in the Health app.

**Link**:
HealthSync's record that a Workout, a Garmin Activity and a Strava Activity are the same Activity.
_Avoid_: Mapping, association

### Moving data

**Import**:
A one-off, user-approved transfer of Activities from one Service (Garmin or Strava) into Apple Health over a chosen date range.
_Avoid_: Backfill, history sync

**Upload**:
Sending a HealthSync-created Workout to Strava.
_Avoid_: Export, push

**Preview**:
The list of planned actions (create, merge, upload, skip) shown for approval before an Import or Upload runs.
_Avoid_: Dry run, plan

**Staging**:
Temporary, device-only storage that holds downloaded data between download and the write to Apple Health.

**Auto-Sync**:
Continuous Garmin → Apple Health → Strava transfer of new Activities, starting from the day it is switched on.
_Avoid_: Background sync, live sync
