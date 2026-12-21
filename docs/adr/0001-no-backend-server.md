# Everything runs in the app, with no backend server

HealthSync calls Garmin's and Strava's APIs directly from the iPhone and writes to Apple Health on the phone, which is the only place that can write to it. We considered a server (it could check Garmin on a schedule, receive Strava webhooks and wake the phone with silent push). We chose not to: there's no hosting or user accounts to run, and health data never leaves the phone except to go to Strava.

## Consequences

- Sync timing depends on iOS background refresh and on the app being opened. No fixed timing is guaranteed.
- The Strava client secret ships inside the app. That's acceptable while it's a personal tool. The App Store version must switch to "each user brings their own API app" or add a small token-exchange server, behind the same credentials interface.
