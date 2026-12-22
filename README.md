# GARAGE — Flutter MVP starter

This is the first runnable UI prototype for the GARAGE cargo marketplace.

## Included
- Flutter app entry point and Material 3 theme
- Kurdish Sorani / Arabic language switch
- Driver and cargo-owner role selection
- Manual city/location selection (does not force GPS/current location)
- Driver vehicle categories
- Clearly labeled demo cargo cards
- Cargo-owner sample cargo form
- Initial safety/verification messaging

## Not connected yet
- Authentication / phone OTP
- Live database and cloud storage
- GPS maps and live location
- Real cargo publishing and driver applications
- Chat/calls, push notifications
- Driver document review/admin dashboard
- Cash/electronic payment integration

Demo cargo is intentionally labeled as sample data and buttons do not submit real orders.

## Run
1. Install Flutter SDK.
2. Unzip this project.
3. From the project directory run:
   `flutter pub get`
   `flutter run`

## Next engineering step
Connect Firebase or Supabase, then implement authentication, persistent cargo/driver profiles,
document verification, real-time cargo queries and request status workflow. Do not expose private
driver location without explicit consent.
