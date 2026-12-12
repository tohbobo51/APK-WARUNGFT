# Push notifications and app controls: setup plan

## Current status

The Flutter client has Firebase Core/Messaging packages and token registration/foreground handling, while `.github/workflows/android-apk.yml` injects `GOOGLE_SERVICES_JSON` into the generated Android project. A server-side FCM sender and remote maintenance/announcement UI are **not enabled**. Firebase Crashlytics is configured for release builds; uncaught Flutter/Dart errors are recorded with generic error text so raw exception text is not forwarded. Verify a test release crash in Firebase Console before treating reporting as operational. The migration `202612130005_notifications_admin_platform.sql` is database groundwork only; it does not send push notifications or collect crash reports.

Group photo/file attachments are implemented by `202612130006_group_attachments.sql`: `group-attachments` is private, Storage access is limited to active group members, and upload size is checked against `group_app_settings.media_limit_bytes` both in Storage policy and `send_group_message`. Images are resized to at most 1080 px and JPEG-encoded at quality 78, matching the private chat flow. The authenticated cleanup Edge Function removes expired attachment objects before their message rows and drains the server-only deletion queue populated when a group is deleted. Apply the migration and deploy the updated cleanup function before enabling group attachments in a deployed backend.

## Database groundwork

The migration creates:

- `fcm_device_tokens`: per-user device token registry with platform, timestamps, and revocation; authenticated users can access only their own rows.
- `notification_outbox`: service-role-only delivery/audit groundwork. There is no client access, enqueue API, or sender yet.
- `app_runtime_settings`: one app-wide minimum supported version and maintenance mode/message. Authenticated users can read it; writes are restricted by RLS to server-verified `profiles.role` owner/admin accounts (or server-only service-role access).
- `app_announcements`: admin-managed announcements; authenticated users can read announcements only while published and within their start/end window. Writes are restricted by RLS to server-verified owner/admin accounts.

The application role comes from server-controlled `profiles.role`; never accept an admin role from client-controlled `user_metadata`. Keep the service-role key exclusively on the server. Review and apply the migration through the project's normal migration process before depending on these tables.

## Inputs required before FCM integration

Obtain and verify all of the following from the project owner:

1. The Firebase project and its **Project ID**, with Firebase Cloud Messaging enabled.
2. The Android application ID/package name registered in Firebase, and the intended signing fingerprints if needed by the selected Firebase services.
3. The matching `google-services.json` for that Android app. Keep it in the appropriate Android app module and out of public/client logs; confirm repository policy before adding it.
4. A server-side FCM credential: preferably a least-privilege service account/IAM configuration or workload identity for the chosen sender environment. Do not put service-account JSON, private keys, or the Supabase service-role key in the APK or source control.
5. The desired platforms, notification deep-link/data payload contract, token retention/revocation expectations, and who will administer app settings and announcements.

No Firebase dependency or project configuration should be added until these inputs are available and the actual Android project structure is confirmed. The present repository snapshot contains only Flutter sources and does not include a checked-in Android Gradle module.

## Recommended integration sequence

1. Apply and review the migration. Set up at least one trusted admin identity using server-controlled `app_metadata` and test RLS as both an ordinary authenticated user and admin.
2. Initialize Firebase in the Android app, add compatible FlutterFire messaging dependencies and Android configuration, and request notification permission where required.
3. Register the current FCM token only after authentication through an authenticated client operation. Upsert/refresh it on token rotation, bind it to the current account, and revoke/delete it on logout or account deletion. Never log raw tokens.
4. Implement a server-side sender (for example a Supabase Edge Function) that authenticates and authorizes the caller, reads active device registrations, sends through FCM using server-only credentials, handles invalid/rotated tokens, and records outcomes. Define idempotency, retry/backoff, rate limits, and payload size/PII controls before production use.
5. Add client handling for foreground, background, and notification-tap flows; validate deep links and avoid placing sensitive chat/message content in push payloads. Verify delivery on real Android devices and release-signing configuration.
6. Build app startup/update UX that fetches `app_runtime_settings`, compares versions using a well-defined versioning scheme, and handles maintenance mode gracefully. Add announcement presentation and read/dismissal behavior in the app; the database alone supplies no UI.
7. Treat crash reporting as a separate opt-in/configuration decision. Choose a crash-reporting product, configure its project and platform files, establish privacy disclosures/data retention/access controls, and test symbolication before claiming it is active.

## Validation checklist

- A user cannot read, alter, or remove another user's device registrations.
- An ordinary user cannot write app settings or announcements; a non-admin can read only currently visible published announcements.
- No anon/client role can read notification outbox rows.
- Server credentials and FCM tokens never appear in APK assets, logs, or committed configuration.
- Push delivery, maintenance enforcement, announcements, and crash reporting are described as enabled only after their respective server, client, and device tests pass.
