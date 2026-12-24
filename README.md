# GARAGE — cargo marketplace MVP

GARAGE is a Flutter marketplace for cargo owners and truck drivers in Kurdistan and Iraq.

## Mobile app
- Kurdish Sorani-first interface
- Firebase phone sign-in and user profiles (Android configuration)
- Cargo feed and cargo publishing
- Owner/driver roles, cargo types, vehicle categories and optional phone visibility
- Driver GPS map and chat foundation
- Firestore and Storage security rules

## Private administrator website
A private administrator dashboard is published at `/admin/` on the GitHub Pages site. It supports phone sign-in, admin-only access, cargo moderation, user overview and chat-room overview.

### Configure the administrator website
1. In Firebase Console, add a **Web app** to project `garage-c1f24`.
2. Copy its Web configuration into `admin/firebase-config.js` (replace the placeholder values).
3. In Firebase Authentication, enable Phone sign-in.
4. Sign in to the app once using your own phone number, then obtain your Firebase Authentication UID from Authentication → Users.
5. In Firestore, create a document in the `admins` collection whose document ID is exactly your UID. It can contain `createdAt` and `note` fields. Do not create this document for anyone else.
6. Publish the repository's `firestore.rules` and `storage.rules` to Firebase. Admin privileges depend on the protected `admins/{uid}` document; clients cannot create or edit admin records.

**Important:** The website will not connect to live Firebase data until the Web app configuration is added and the Firestore rules are published. Never put service-account keys or private credentials in browser files.

## Firebase project
- Project ID: `garage-c1f24`
- Android application ID: `com.garage.app`
- Android Firebase config: `android/app/google-services.json`

## Build
```sh
flutter pub get
flutter build apk --release
flutter build web --release
```
