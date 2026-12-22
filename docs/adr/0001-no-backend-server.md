# Everything runs in the app, with no backend server

HealthSync calls Garmin's and Strava's APIs directly from the iPhone and writes to Apple Health on the phone, which is the only place that can write to it. We considered a server (it could check Garmin on a schedule, receive Strava webhooks and wake the phone with silent push). We chose not to: there's no hosting or user accounts to run, and health data never leaves the phone except to go to Strava.

## Consequences

- Sync timing depends on iOS background refresh and on the app being opened. No fixed timing is guaranteed.
- With no server to hold a Strava client secret, each user brings their own Strava API app and enters its Client ID and Secret in Settings (decided 2026-12-22; the repository is public, so a built-in secret isn't an option). A small token-exchange server remains the alternative if that setup proves too much for App Store users.
