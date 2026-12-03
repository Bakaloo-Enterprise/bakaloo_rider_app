# Bakaloo Rider App

Flutter delivery-partner app for the Bakaloo grocery platform.

## Backend

The app talks to the live Bakaloo backend over HTTPS:

- REST: `https://api.bakaloo.in/api/v1`
- Socket.IO: `https://api.bakaloo.in`

There is no localhost or staging environment for this build; all flavors
target the live host. Cleartext traffic is disallowed everywhere.

## Running the demo

```bash
# 1. Start the emulator
flutter emulators --launch Medium_Phone_API_36.1

# 2. Run the dev flavor
flutter run --flavor dev --dart-define=FLAVOR=dev

# 3. Seed rider: +919999999999 (OTP is shown on-screen in dev builds)
```

The seed rider is pre-created on the live backend. Approval must be granted by an admin before the home dashboard is accessible.

## Build flavors

Three Android product flavors are configured. They share the same backend
and only differ in app id suffix, app name, and dev affordances.

```bash
# Run against the dev flavor on a connected device or emulator
flutter run --flavor dev --dart-define=FLAVOR=dev

# Run against staging (same backend, dev affordances off, staging label)
flutter run --flavor staging --dart-define=FLAVOR=staging

# Production build
flutter build apk --flavor prod --dart-define=FLAVOR=prod --release
```

## Project layout

The `lib/` tree follows feature-first clean architecture:

```text
lib/
  app/                  # router, bootstrap, top-level shell
  core/                 # config, network, realtime, storage,
                        # location, notifications, theme, utils
  features/
    auth/               # phone OTP login, session restore
    onboarding/         # rider approval + document upload
    home/               # rider shell + dashboard
    delivery/           # offers, accept/reject, active delivery, map
    earnings/           # today/week/month earnings + payouts
    history/            # paginated delivery history
    profile/            # profile + settings + logout
  shared/widgets/       # design-system widgets
```

See `.kiro/specs/grolin-rider-app/design.md` for the full architecture.

## Running the demo

```bash
# 1. Start the emulator
flutter emulators --launch Medium_Phone_API_36.1

# 2. Run the dev flavor
flutter run --flavor dev --dart-define=FLAVOR=dev

# 3. Seed rider: +919999999999 (OTP is shown on-screen in dev builds)
```

The seed rider is pre-created on the live backend. Approval must be granted by an admin before the home dashboard is accessible.

See `tool/smoke_test_checklist.md` for the full manual verification flow.

## Tests

```bash
flutter analyze
flutter test
```

Property-based tests for the five correctness properties live under
`test/properties/` and use [`glados`](https://pub.dev/packages/glados).

## Ola Maps

The delivery map renders the Ola vector style in MapLibre, the same native
renderer used by the Bakaloo customer app. The authenticated production
API supplies the style URL, road geometry, driving distance and duration,
and reverse geocoding under `/api/v1/maps/ola`. The dashboard manages
the Ola integration and supplies the map configuration at runtime.

## Android release signing

Add the existing rider upload keystore through the ignored
`android/key.properties` file. Set `storeFile` (relative to `android/`
or absolute), `storePassword`, `keyAlias`, and `keyPassword`.

```bash
flutter build appbundle --flavor prod --dart-define=FLAVOR=prod --release
```

To build an installable APK for internal testing without the upload key,
prefix the production APK build command with `BAKALOO_RIDER_QA_APK=1`.
This uses Android debug signing when the upload key is absent.
