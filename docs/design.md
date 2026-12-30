# HealthSync design

Status: agreed 2026-12-18. Terms in **bold** are defined in [GLOSSARY.md](../GLOSSARY.md). Key decisions are recorded in [docs/adr](adr/).

## What it is

HealthSync is an iPhone app that:

1. Shows every **Workout** in Apple Health from every **Source App**, together with **Garmin Activities** and **Strava Activities**, in one combined list.
2. Moves activity data between Garmin Connect, Apple Health and Strava. Apple Health is the **Source of Truth**.

The trigger: Garmin Connect's own Apple Health sync leaves out cycling power and cadence. Existing apps that fill the gap (such as RunGap) cost a subscription and look dated.

**Out of scope:** fitness tracking or analysis (training load, power curves, FTP estimates, segments) and anything social. HealthSync only shows data and moves it.

It starts as a personal tool. The same app is meant for the App Store later.

## Platform

- Swift and SwiftUI with Liquid Glass. Minimum iOS 26, built with the iOS 27 SDK.
- iPhone only for now, with adaptive layouts so an iPad version is cheap later. No Apple Watch or Mac app.
- Bundle ID `io.atodd.healthsync`.
- Works on a free Apple developer account, which means reinstalling every 7 days. CloudKit and background syncing are switched on whenever there's a paid account, and nothing depends on one.

## Architecture

### Everything runs in the app ([ADR 0001](adr/0001-no-backend-server.md))

There is no server. The app calls the Garmin and Strava APIs directly, and only the iPhone can write to Apple Health.

### Garmin ([ADR 0002](adr/0002-garmin-personal-api.md))

- **Connection:** the official Garmin Connect **Personal API**. The user creates a key in Garmin Connect (valid for 30 days to 1 year) and pastes it into the app. The app exchanges it for an access token lasting 24 hours.
  - Activities are listed with `GET /activitylist-service/activities/search/activities` and downloaded with `GET /download-service/files/activity/{id}`, which returns a ZIP containing the FIT file.
  - The API is pull only (no webhooks) and its rate limits are unpublished.
- The connection sits behind a Garmin source interface, so the unofficial login or the Business API can be added later.
- **Checked:** the Personal API returns the Edge 1050's FIT file with power, cadence, heart rate, speed, GPS and altitude recorded every second (see ADR 0002).
- The user turns off Garmin Connect's own sync to Apple Health workouts and to Strava. HealthSync takes over both.
- An optional setting, off by default, treats new data saved by Garmin Connect in Apple Health as a "Garmin just synced" signal. It's useful for watch users, not for Edge users.
- **Key expiry** (decided 2026-12-21):
  - Garmin doesn't reveal a key's expiry date: neither the key nor the access token includes it. So when pasting a key, the user picks its expiry date with a date picker. It starts at one year from today and only accepts future dates.
  - **Reminders** are local notifications, which work without a paid developer account. The user chooses the lead time in Settings: 1 day, 3 days, 1 week (default) or 2 weeks before. A final reminder comes the day before. Notification permission is requested when a key is added, not at first launch. If it's declined, the in-app warning still shows.
  - **Where it shows:** Settings › Garmin shows "Key expires 14 Jan 2027 (in 24 days)". Inside the reminder window, the Sync tab shows a warning with "Replace Key". Replacing a key reschedules the reminders.
  - **If Garmin rejects the key** (an authorisation error), the app marks it expired or revoked and pauses everything that needs Garmin. It sends one notification, "Garmin key expired — tap to replace", and doesn't retry until a new key is entered.

### Strava

- **Connection:** each user brings their own Strava API app (decided 2026-12-22, because the repository is public and a built-in secret would be exposed). Settings › Strava walks through creating it at strava.com/settings/api with Authorization Callback Domain `localhost`, then takes the Client ID and Client Secret and keeps them in the Keychain. Sign-in opens the Strava app's authorize screen (`strava://oauth/mobile/authorize`) when it's installed, as Strava asks for on iOS: its web page hands over to the app, which can't return to a web authentication session. Without the app, it uses Strava's mobile authorize page in a web authentication session. Both redirect to `healthsync://localhost/strava`, a URL scheme the app registers. Scopes are `read,activity:read_all,activity:write`; if the user grants fewer, Settings says what's missing and offers to connect again. Access tokens last six hours and are refreshed ten minutes before they expire; Strava can hand back a new refresh token, which replaces the old one at once. Disconnecting calls `/oauth/revoke`, then deletes the tokens and the API app's Client ID and Secret, returning to the setup steps. A refused refresh or a 401 marks Strava as disconnected, with one notification and a warning on Transfers.
- **Uploads:** through `POST /uploads` (multipart, `data_type=fit`), then checking `GET /uploads/{id}` every two seconds until Strava has processed the file. A Workout imported from Garmin alone is sent as **Garmin's original FIT file**, which has everything the bike computer recorded (decided 2026-12-22). A merged Workout is sent as a FIT file **built from the Apple Health Workout** (records every second with heart rate, power, cadence, speed, position, altitude and running distance, plus a lap, session and activity), so Strava gets the merged data; so is an import from Garmin when Garmin isn't connected. Strava's own Apple Health import only takes workouts recorded in Apple's Workout app, so it can't be relied on. The Garmin name goes along as the Strava name, and `trainer` is set for indoor rides. An interrupted upload keeps Strava's upload ID and is checked again rather than sent twice; Strava answering "duplicate of activity …" counts as done.
- **Reads:** for duplicate checks, and for user-started **Imports** of Strava-only Activities. These are rebuilt from Strava's per-second data, because the API doesn't return original files.
- **Limits:**
  - There's no API to delete or merge activities.
  - Strava rejects duplicate uploads.
  - Rate limits are 200 requests per 15 minutes and 2,000 per day overall, and 100 per 15 minutes and 1,000 per day for reads. Windows reset on the quarter hour and at midnight UTC. A new API app allows one athlete, which is enough for its owner.
  - Strava data may only be shown to the user it belongs to.

### Apple Health as source of truth ([ADR 0003](adr/0003-apple-health-source-of-truth.md))

- Workout data lives long-term only in Apple Health.
- Workouts carry only Apple's `HKMetadataKeySyncIdentifier` and `HKMetadataKeySyncVersion`. Saving again with a higher version replaces HealthSync's own Workout.
- Apps can't edit or delete Workouts saved by other apps. Replaced ones go on the **Cleanup Checklist**.
- The app handles iOS 27's permission step that allows "limited history" access.

### Local storage

| What | Where | Synced? |
|---|---|---|
| **Links**, settings, Import queue, Merge Priority | SwiftData. The model follows CloudKit's rules: all properties optional, no unique constraints. | iCloud private database once there's a paid account |
| **Summary** index of every Activity across Services (from M2) | Device-only store that can be rebuilt | No |
| **Staging** ([ADR 0004](adr/0004-stage-before-writing.md)) | Device-only, excluded from backup. Each item is deleted once written | No |
| Route map thumbnails | Caches directory | No |
| Garmin key, Strava tokens | Keychain | iCloud Keychain |

### Duplicates and merging ([ADR 0005](adr/0005-merge-creates-new-workout.md))

- **Duplicate Group:** the same broad activity type (all cycling counts as cycling), with at least 50% time overlap or starts within 2 minutes. The user always confirms. Nothing is merged silently.
- **Merge:** creates a **new** Workout in Apple Health. Each **Measurement** comes whole from one record, chosen by the **Merge Priority**. The default is Garmin FIT → other Apple Health Source Apps → Strava. The user can reorder it in Settings and override it per Merge.
- Strava is never re-uploaded when a matching Strava Activity already exists. Only its name and description can be updated.

### Moving data

- **Imports**, each run per service, with a date range or all-time:
  - Garmin → Apple Health, with an option to also Upload to Strava where it's missing.
  - Strava → Apple Health.
  - Each one produces a **Preview** of planned actions (create, merge, upload, skip) for the user to approve. It then runs as a background queue that can resume after interruption and stays within rate limits, even if that takes days.
- **Upload:** Apple Health → Strava, for Workouts HealthSync created.
- **Auto-Sync** (M4): Garmin → Apple Health → Strava for new Activities from the day it's switched on, and optionally Strava-only Activities (such as Zwift) into Apple Health. It runs when the app opens, from "Sync Now", and on iOS background refresh once that's switched on. Workouts arrive later while the phone stays locked, because Apple Health is unreadable when locked.
- **Pauses:** a Workout keeps when the timer was stopped, from the FIT file's timer events, so Apple Health's duration leaves it out. Durations, average speed and pace use the time without pauses; the detail screen adds Elapsed when they differ. Imports from Strava can't have pauses, because its API gives only a total moving time. Duplicate Groups still compare start to end.
- **Laps:** kept as Apple Health lap events when there are at least two, and listed on the detail screen with average pace or speed, power and heart rate. They come from the FIT file or Strava's activity details, and a Merge takes them with the times.
- **Swimming:** a pool swim keeps the pool's length and, for each length, its time, strokes and stroke style; an open-water swim keeps the total strokes. They come from the FIT file or Apple Health (Strava's API has none), go into files built for Uploads, and a Merge takes them with the times. In Apple Health a pool swim is saved the way Apple Watch does it: its lengths are the lap events and its laps are segments. The detail screen shows pool length, lengths, strokes, main stroke and SWOLF. Built with generated data only; no real swim has been checked.
- **Pace and cadence:** running, walking and hiking show pace per kilometre or mile, and swimming per 100 m or 100 yd. Step cadence counts both feet: FIT files and Strava count one, so it's doubled where they're read and halved where files are written.
- **Elevation gain:** Garmin's or Strava's own total, saved as `HKMetadataKeyElevationAscended`. A Merge takes it from the record that supplies the route.
- **Activity types:** cycling, running, walking, hiking, swimming, rowing, paddling, strength, yoga, HIIT, elliptical, stair climbing, Pilates, cross-country skiing, downhill skiing, snowboarding, tennis, pickleball, golf, climbing and soccer are imported, uploaded and auto-synced (extended from cycling only on 2026-12-29). Garmin's combined skiing and snowboarding type is Other, because it doesn't say which it was. Everything else is Other too: shown, but not imported, because the Workout would lose its real type. Each type is saved with what Apple Health has a place for:
  - Every type: heart rate, energy, and a route when it's outdoors.
  - Cycling: power, cadence, speed and distance. Running: power, speed and distance. Walking, hiking, rowing, paddling and cross-country skiing: speed and distance. Swimming: distance and strokes. Downhill skiing, snowboarding, tennis, pickleball, golf and soccer: distance.
  - Not saved: cadence outside cycling, and speed for swimming, downhill and court sports. They stay on Garmin or Strava.
  - Data the user chose not to share is left out. When an update adds data the user hasn't been asked about, Auto-Sync asks the next time the app is open. HealthSync remembers which types it has asked about, before the sheet appears, so it never comes back by itself (`AskedHealthTypes`). Settings › Apple Health has a button to be asked again.

## User interface

Three tabs in a Liquid Glass tab bar:

- **Activities:**
  - A combined list with one row per Activity. Each row shows a route thumbnail (or a type icon for indoor activities) and an icon for each Service.
  - Filter chips for Service, Source App, activity type, sync status (missing from Health or Strava, possible duplicate, merged) and date range. Name search arrives in M2. The Source filter picks whole Activities: one that has a record from a chosen Source shows with all its records, so filtering to Garmin still shows which rides are in Apple Health and on Strava. A **Missing** chip keeps Activities **Not in Apple Health** or **Not on Strava**.
  - **Detail screen:** summary, route map, and charts you can drag across for each Measurement present.
- **Transfers:** Auto-Sync status and last run, the three Import and Upload actions, the queue, Duplicate Groups waiting for review, and the Cleanup Checklist. Buttons say what they do, e.g. **Import to Apple Health**, never just "Sync".
- **Settings:** connections (Apple Health; Garmin key and its expiry date; Strava), Auto-Sync options, the Garmin-signal setting and Merge Priority.

Units follow Apple Health's preferred units.

**Setup flow:** Apple Health permission comes first. Garmin and Strava are both optional, so the app works as an Apple Health-only viewer.

**Errors:** shown on the Sync tab. Local notifications only for problems the user must act on: Garmin key expiring or expired, Strava access revoked, a Duplicate Group waiting for review, or Apple Health permission missing. Temporary failures retry quietly, waiting longer after each attempt.

## Code structure

A normal Xcode project whose file list mirrors the folders on disk, plus local Swift packages:

| Module | Responsibility |
|---|---|
| `Core` | Shared Activity format, Duplicate Group detection, Merge planning, Previews. Pure Swift with no iOS framework dependencies. |
| `FITCodec` | Reading FIT files into Measurements and a route, and writing activity files for Uploads and generated data, with [garmin/fit-swift-sdk](https://github.com/garmin/fit-swift-sdk). |
| `HealthStore` | Apple Health behind an interface, with an in-memory fake. |
| `APISupport` | HTTP transport and Keychain storage shared by the API clients. |
| `GarminClient` | Personal API client. |
| `StravaClient` | Strava API client. |
| `SyncEngine` | Queue, Staging, background tasks and rate limits. |
| App target | SwiftUI screens. |

**Testing:**

- Swift Testing throughout.
- All sample data is **generated**: synthetic FIT files, API responses and Workouts. No real ride data is committed.
- A short checklist for checking on a real device.

**Signing:** the team is personal, so it lives in `Config/Local.xcconfig`, which Git ignores (see `Config/Signing.xcconfig`).

**CI:** GitHub Actions runs `swift test` on the packages and builds the app for the iOS Simulator on every pull request.

## Milestones

1. **M1: Apple Health viewer.**
   - Activities list (paged, live updates), filters, detail screen, route thumbnails and setup flow.
   - Alongside it, a throwaway Mac command-line check (`Tools/GarminCheck`) that Garmin Personal API FIT files contain the Edge 1050's power and cadence. Done: they do.
2. **M2: Garmin Import and viewing**, as four pull requests (agreed 2026-12-21):
   1. **Garmin connection:** Settings › Garmin key sheet (hidden key field, expiry date, link to Garmin's token page, Test & Save to the Keychain, instructions for turning off Garmin Connect's Apple Health workout sync), expiry reminders, and handling a rejected key.
   2. **Garmin in the list:** Refresh into a device-only Summary index (90 days at first, older as you scroll, new on launch and pull-to-refresh). Duplicate Groups shown as one row, matched by time for now (Garmin activity ID matching waits on checking whether Garmin Connect's workouts carry it). Name search. A Garmin-only Activity's detail screen downloads its FIT file into memory. Every type is shown; only cycling can be imported. The warning that Garmin Connect still writes workouts to Apple Health moves to PR 3: until Imports exist, turning that sync off would leave Apple Health without those workouts.
   3. **Import without duplicates:** Transfers › Import from Garmin › range (30 days, 90 days, this year, all time, custom) › Preview (New with toggles, Duplicates, Skipped with reasons) › Import. FIT → Workout with heart rate, power, cadence, speed, distance and active energy (each a total for the ride), route with altitude, indoor flag and sync identifier `garmin:<id>`; the Garmin name stays local. Duplicates are left alone until PR 4. Runs while the app is open and resumes on the next launch; it pauses for a rejected key, rate limits, a locked iPhone or missing permission. At most one Garmin request per second, with backoff when rate-limited. Write permission is asked before the first Import. Transfers warns when Garmin Connect saves a Workout after the first Import. The Import queue is a device-only file for now; it moves to SwiftData with Links when CloudKit sync arrives.
   4. **Duplicates and Merge:** the detail screen compares every record of a Duplicate Group side by side (a stats column and a chart line per record, with chips to show or hide each). Merges are pre-filled from the Merge Priority, so the Preview is the confirmation. The merge screen has one row per part (times and totals, heart rate, power, cadence, speed, route) with a source menu listing only copies that have it. A merged Workout gets its own sync identifier (`merge:garmin:<id>`) and `HealthSyncMerge` metadata (set only on merged Workouts; imports leave it out); HealthSync then deletes its own earlier copies with their samples, since replacing by sync identifier would leave the samples behind. Other apps' copies go on the Cleanup Checklist, which ticks items off when they're deleted in Health (only while other apps' Workouts are readable, so missing read access can't clear it). Merge Priority lives in UserDefaults and the Checklist in a device-only file until SwiftData and CloudKit arrive.
3. **M3: Strava Import and viewing**, as three pull requests (agreed 2026-12-22):
   1. **Strava connection:** Settings › Strava setup steps, Client ID and Secret saved to the Keychain, Connect with Strava, Test Connection, missing-scope warning, Disconnect (revokes the token), and handling revoked access (notification, Transfers warning, badge). `HTTPTransport` and `SecretStore` move into a shared `APISupport` package used by both clients.
   2. **Strava in the list:** a device-only Summary index of Strava Activities, refreshed like Garmin's (90 days at first, older as you scroll) through the same generic index. Strava Activities join Duplicate Groups by time; they never make a group need merging, because Merges are about copies in Apple Health. Strava's name is used when Garmin has none. A Source filter for Strava. The detail screen downloads streams (time, position, altitude, heart rate, power, cadence, speed) into memory for charts, the route and the side-by-side comparison. Power is only shown when a power meter recorded it, not Strava's estimate; Strava's list has no calories, so opening an Activity also requests its details for Energy (one extra read). A stream that's zero throughout, like the speed Strava sends for an activity without GPS, is dropped. Merges keep using only Garmin and Apple Health records until PR 3.
   3. **Import from Strava:** Transfers › Import from Strava › range › Preview (Only on Strava with toggles; Skipped with reasons: already imported or queued, already in Apple Health from another app, on Garmin too, or a type that can't be imported yet). Only cycling, as for Garmin. Each Activity is rebuilt from its streams and details into a Workout with heart rate, power, cadence, speed, energy, route with altitude and sync identifier `strava:<id>`; the streams are staged first, like FIT files. It runs through the same queue and history as Garmin Imports, and pauses when Strava access is revoked or rate-limited. Merges can include the group's Strava Activity, and Strava joins the Merge Priority, last unless the user moves it; HealthSync's own Strava imports rank as Strava.
4. **M4: Syncing**, as two pull requests (agreed 2026-12-22):
   1. **Upload to Strava:** Transfers › Upload to Strava › range › Preview (Not on Strava with toggles; Skipped with reasons: already on Strava, imported from Strava, or already waiting). Only Workouts HealthSync saved are uploaded, and never one Strava already has at the same time. Garmin's original file for Garmin imports, a FIT file built from Apple Health for Merges (see Strava › Uploads). Garmin's Import Preview offers **Also Upload to Strava**, off by default, for the selected New rides Strava doesn't have; each upload follows its import and reuses the staged file. Uploads run through the same queue and history (shown as "Apple Health → Strava" or "Garmin → Apple Health and Strava", with links to the new Strava Activities), and pause when Strava access is revoked, uploads aren't allowed (missing `activity:write`) or the rate limit is reached. An Activity's detail screen offers the same for one ride, as dashed "+ Apple Health" and "+ Strava" chips beside the record chips (each asks to confirm): **Save to Apple Health** when Apple Health has no copy (from Garmin, else Strava), and **Upload to Strava** when Strava has none (HealthSync's Workout, the merged one if there is one; a Garmin-only ride is saved to Apple Health first).
   2. **Auto-Sync:** Settings › Auto-Sync has the switch (turning it on asks to save Workouts and starts from today), a "Activities From" date, **Upload to Strava** (on by default) and **Import Strava-Only Activities** (off by default; agreed 2026-12-22). **Sports** and **Sports to Upload** choose activity types for Apple Health and for Strava. All are on by default, and only the ones turned off are remembered, so types added later are included. A sport that's off for Apple Health isn't uploaded or listed for review either. Each run works from the same Previews as a manual Import over a window reaching at least 30 days back (and a week before the last check), never before the start date, and queues what it finds as one Transfer marked "Auto-Sync" in the history. New Garmin rides are imported, then uploaded where Strava's list shows no copy; Strava-only rides are only looked for when Garmin's list came back, so a Garmin ride is never imported from Strava's copy. Rides another app already saved to Apple Health are not merged automatically: Transfers lists them as "Activities to Review" with a Review button opening the Garmin Preview over their dates. Rides that failed before aren't retried automatically. It runs when the app opens (at most every 15 minutes, straight away after a problem) and from Sync Now, with status and the last check on Transfers. iOS background refresh (`BGTaskScheduler`, `BackgroundSync`) is built behind `HealthSyncBackgroundRefresh` in Config/Info.plist, off until the app is installed with a paid developer account.
