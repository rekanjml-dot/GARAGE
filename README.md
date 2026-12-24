# GARAGE — cargo marketplace MVP

GARAGE is a Flutter marketplace starter for cargo owners and truck drivers in Kurdistan and Iraq.

## Implemented in the app
- Kurdish Sorani-first mobile interface
- Firebase Core initialization on Android using `android/app/google-services.json`
- Phone-number sign-in with SMS verification
- User profile creation with cargo-owner or driver role
- Live cargo feed from Cloud Firestore
- Cargo publishing with origin, destination, cargo type, weight, required vehicle, notes and optional phone visibility
- Search across published cargo
- Vehicle choices: pickup, flatbed, bulk-material trailer, refrigerated trailer, curtain-side trailer, 18t, 10t, 6t and 2t trucks
- Firestore and Storage security rules in `firestore.rules` and `storage.rules`

## Firebase project
- Project ID: `garage-c1f24`
- Android application ID: `com.garage.app`
- Android Firebase config: `android/app/google-services.json`

The Android app initializes Firebase using the native Google Services configuration. The web build is intentionally not connected to Firebase yet because the supplied configuration is Android-only; add Firebase Web app settings and generated FlutterFire web options before enabling web authentication/database.

## Required one-time Firebase Console setup
1. Open Firebase Console and select project `garage-c1f24`.
2. In Authentication → Sign-in method, enable Phone.
3. In Firestore Database, create the database.
4. In Storage, enable the default bucket.
5. Add the Android SHA-1 and SHA-256 signing fingerprints from the release/debug keystore to the Android app settings if phone verification requires them.
6. Publish the repository's `firestore.rules` and `storage.rules` to the matching Firebase services. These rules are not deployed automatically by GitHub Actions.

Phone OTP and live data require the above Firebase services to be enabled. SMS delivery may also depend on Firebase phone-auth country settings and quotas.

## Build
```sh
flutter pub get
flutter build apk --release
``

## Current limitations
- Driver GPS/map search, chat, license-document upload/review, notifications and payments are not yet implemented.
- Storage rules are prepared for private driver-document uploads, but the upload UI is not yet implemented.
- The web preview build is separate from Android Firebase configuration and needs Firebase Web configuration before live web sign-in/data can be enabled.
