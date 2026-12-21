# Garmin data comes from the official Personal API, with the user's own key

Garmin's Business API needs an approval meant for companies. The unofficial login that GarminDB and python-garminconnect use needs the user's password, pretends to be Garmin's iOS app, and broke for weeks in 2026. We chose Garmin's official Personal API: each user creates and pastes their own key, the same approach some existing App Store apps take.

## Considered options

- **Business API:** the only option with push notifications, but approval is uncertain and it needs a server.
- **Unofficial login (python-garminconnect):** returns the exact original files, but it's fragile and probably breaks Garmin's terms. Kept as a possible fallback behind the Garmin source interface.

## Consequences

- It's pull only, and the rate limits are unpublished.
- Keys expire after at most one year, so the app warns before expiry.
- Garmin says the Personal API is "not intended for commercial applications serving multiple end users". This needs revisiting before App Store release.
- Checked on 2026-12-21 with `Tools/GarminCheck` against two Edge 1050 rides, one outdoor and one indoor. `GET /download-service/files/activity/{id}` returns a ZIP containing the Edge's FIT file. Records are every second, with power, cadence, heart rate and temperature; the outdoor ride also has speed, GPS and altitude. Record averages match the activity list's `avgPower` to within 2 W.
- Tokens are JWTs that last about 24 hours (read from the `exp` claim); there's no refresh token, so the app exchanges the key again.
