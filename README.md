# my_workout_app

A new Flutter project.

## Getting Started

This project is a starting point for a Flutter application.

A few resources to get you started if this is your first Flutter project:

- [Lab: Write your first Flutter app](https://docs.flutter.dev/get-started/codelab)
- [Cookbook: Useful Flutter samples](https://docs.flutter.dev/cookbook)

For help getting started with Flutter development, view the
[online documentation](https://docs.flutter.dev/), which offers tutorials,
samples, guidance on mobile development, and a full API reference.

## iOS Production AdMob Defines

1. Copy `dart_defines/prod.example.json` to `dart_defines/prod.json`.
2. Replace the placeholder values with your production AdMob unit IDs.
3. Use one of the commands below for production builds.

`flutter build ios --flavor prod --release --dart-define=ENV=prod --dart-define=USE_EMULATOR=false --dart-define-from-file=dart_defines/prod.json`

`flutter build ipa --flavor prod --release --dart-define=ENV=prod --dart-define=USE_EMULATOR=false --dart-define-from-file=dart_defines/prod.json`

Xcode Release / Archive / TestFlight builds now also load `dart_defines/prod.json` automatically from the iOS Flutter build phase. If `dart_defines/prod.json` is missing or `ADMOB_BANNER_IOS` is empty, the release build fails before packaging.


## Public Snapshot Configuration

This repository is a public snapshot. Firebase, AdMob, and emulator runtime values are intentionally not included. Do not commit real Firebase configuration files, AdMob IDs, dart define JSON files, emulator exports, keystores, or local environment files.

### Android Firebase

Create Firebase Android apps and place the downloaded files at:

- `android/app/src/dev/google-services.json` for dev builds
- `android/app/src/prod/google-services.json` for prod builds

The Android package names must match the Gradle flavors:

- dev: `com.ito.myworkoutapp.dev`
- prod: `com.ito.myworkoutapp`

If `google-services.json` does not contain a `package_name` matching the selected flavor's `applicationId`, Android builds fail during the Google Services processing task.

### iOS Firebase

Create Firebase iOS apps for bundle id `com.itotaiki.myWorkoutApp` and place the downloaded files at:

- `ios/Runner/GoogleService-Info-dev.plist`
- `ios/Runner/GoogleService-Info.plist`

The Xcode project copies the dev or prod plist into the app bundle during the build.

### FlutterFire Options

Generate environment-specific FlutterFire options and place them at:

- `lib/firebase/firebase_options_dev.dart`
- `lib/firebase/firebase_options_prod.dart`

For example, use `flutterfire configure` with your own Firebase project and apps, then adapt the generated output to the paths above. The `.example` files are placeholders only and are not usable as real configuration.

### AdMob And Dart Defines

Copy the example files and fill in your own values locally:

- `dart_defines/dev.example.json` -> `dart_defines/dev.json`
- `dart_defines/prod.example.json` -> `dart_defines/prod.json`

Do not commit real `dart_defines/*.json` files.

### Emulator Data

`emulator-data/` is not included in this snapshot. Generate local emulator exports yourself if needed, and do not commit them.
