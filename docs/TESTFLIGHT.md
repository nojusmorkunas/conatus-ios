# TestFlight Release Guide (Private & Public)

This guide covers everything needed to ship **Conatus for iOS** to both **Private (Internal)** and **Public (External)** TestFlight groups.

## 1. One-time Apple Developer & App Store Connect setup

### Bundle IDs & App Group (Apple Developer Portal)

Register all three bundle identifiers under your Apple Developer Team (`WXF8A9Y8TS`) and enable the shared App Group on each:

| Target | Bundle ID | Capabilities |
|---|---|---|
| Main App (`Conatus`) | `com.useconatus.app` | App Groups (`group.com.useconatus.app`) |
| Widget & Control (`ConatusWidgets`) | `com.useconatus.app.widgets` | App Groups (`group.com.useconatus.app`) |
| Share Extension (`ConatusShare`) | `com.useconatus.app.share` | App Groups (`group.com.useconatus.app`) |

1. Create the App Group `group.com.useconatus.app` under **Certificates, Identifiers & Profiles → Identifiers → App Groups**.
2. Register the three App IDs above and check **App Groups → `group.com.useconatus.app`** on all three.
3. Ensure an **Apple Distribution** certificate exists on your team (or use Xcode's automatic cloud signing when distributing from Xcode Organizer).

### App Store Connect Record

1. In App Store Connect → **Apps → New App**, create an iOS app:
   - **Name:** `Conatus` (or `Conatus Tasks` if `Conatus` is already taken on the App Store)
   - **Primary Language:** English (U.S.)
   - **Bundle ID:** `com.useconatus.app`
   - **SKU:** `conatus-ios`
2. Under **App Information**:
   - **Category:** Productivity
   - **Privacy Policy URL:** `https://useconatus.com/privacy/ios/` (publish the draft in Section 6 below first!)
   - **Support URL:** `https://github.com/nojusmorkunas/conatus-ios/issues`

### Publish the iOS Privacy Policy (Required for Public TestFlight)

Both WelcomeView and Settings → About link to `https://useconatus.com/privacy/ios/`. Publish that page on `useconatus.com` (see the ready-to-publish Markdown in Section 6) before submitting the first External TestFlight build for Apple Beta App Review.

---

## 2. Archiving & Uploading a Build

> **macOS / Xcode beta note:** App Store Connect rejects uploads built with beta Xcode/macOS toolchains. Always archive final TestFlight uploads on a release version of macOS & Xcode (or on a release GitHub Actions macOS runner).

Run the archive script from a Mac signed into your Apple Developer account in Xcode:

```bash
CONATUS_TEAM_ID=WXF8A9Y8TS CONATUS_BUILD_NUMBER=1 ./scripts/archive-testflight.sh
```

Increment `CONATUS_BUILD_NUMBER` for every upload of the same marketing version (`0.1.0`).

To upload via Xcode Organizer:
1. Run `open build/Conatus.xcarchive`.
2. Click **Distribute App** → **TestFlight & App Store** (do **not** choose *TestFlight Internal Only* — that permanently blocks promoting the build to External/Public TestFlight).
3. Keep **Upload your app's symbols** enabled so TestFlight crash reports are symbolicated.

Or upload directly from the CLI (requires Xcode automatic signing / App Store Connect session):

```bash
CONATUS_TEAM_ID=WXF8A9Y8TS CONATUS_BUILD_NUMBER=1 ./scripts/archive-testflight.sh --upload
```

---

## 3. Private (Internal) TestFlight

Internal builds skip Apple Beta App Review and are available as soon as App Store Connect finishes processing (usually 5–15 minutes):

1. Open App Store Connect → **Conatus → TestFlight**.
2. Confirm the build's **Export Compliance** cleared automatically (`ITSAppUsesNonExemptEncryption` is already `false` in `Info.plist`).
3. Create an **Internal Group** (e.g. `Internal`) and add your App Store Connect team users.
4. Add the processed build to the group and enable **Automatic Distribution** if desired.

### Internal smoke-test checklist (iPhone & iPad)

- Fresh install → **Use on this device** → add, edit, complete, undo, and delete tasks offline.
- Quick add chips & natural-language parsing (`tomorrow 10am every weekday #Project @label p1 remind me 9am`).
- Settings → **Connect a server** → connect to `https://demo.useconatus.com` (and a LAN HTTP server) → verify password sign-in, browser SSO sign-in, and upload/remove prompt for local tasks.
- Trigger a reminder notification in the background → test **Complete** and **Snooze 15 min** actions.
- Home Screen **Today** widget (Small, Medium, Large) → check off a task from the widget and verify the main app updates immediately upon opening.
- Control Center / Action Button **Add task** control → opens Conatus straight into Quick Add (both cold and warm launch).
- Safari → Share Sheet → **Add to Conatus** → verify task appears in the app immediately.
- All three layouts (**Comfortable**, **Compact**, **Web**), Dark & Light modes, large Dynamic Type, and iPad split view.
- Sign out with pending changes → confirm the unsynced-change warning appears and signing back in with another account shows zero stale rows.

---

## 4. Public (External) TestFlight & Beta App Review

External TestFlight (both invite-by-email groups and Public Links) requires **Apple Beta App Review** for the first build of each marketing version (`0.1.0`).

### TestFlight → Test Information (Ready to Paste)

- **Beta App Description:**
  > Conatus is the iPhone and iPad app for Conatus, the open-source, self-hosted task manager. Your tasks live on your device and sync with your Conatus server in the background, so the app works fully offline and sends changes once you reconnect. You can also use Conatus completely on-device without a server.
  >
  > Features include three layouts (Comfortable, Compact, Web), Today and Upcoming views with a month calendar, projects with sections and board view, sub-tasks, labels, comments, natural-language quick add, local reminder notifications with Complete and Snooze actions, an interactive Today widget, a Control Center quick-add control, Siri/Shortcuts support, and a Share extension.

- **Feedback Email:** *(your monitored email address)*
- **Privacy Policy URL:** `https://useconatus.com/privacy/ios/`
- **What to Test (Build 1):**
  > Welcome to the Conatus for iOS beta!
  >
  > Please try:
  > • Using the app on-device ("Use on this device") or connecting your own Conatus server (1.3.2+) / the public demo at demo.useconatus.com
  > • Natural-language quick add and tapping chips for dates, repeats, priorities, projects, labels, and reminders
  > • Switching between Comfortable, Compact, and Web layouts in Settings
  > • The Today widget, Safari Share extension, Control Center "Add task" button, and reminder notifications (Complete / Snooze)
  > • Making edits offline and syncing once back online
  >
  > Please send screenshots or notes via TestFlight feedback or GitHub Issues if anything feels off.

### Beta App Review Information (Ready to Paste)

- **Sign-In Required:** Checked (so reviewers can test synced features in addition to on-device mode)
- **Demo Account:** Provide a working, non-admin account on `https://demo.useconatus.com` (verify it is reachable over HTTPS from outside your LAN before submitting and stays online throughout review).
- **Review Notes:**
  > Conatus is a client for the open-source, self-hosted Conatus task manager (https://useconatus.com) and also works fully offline with no server.
  >
  > Two ways to test:
  > 1. On-device mode (no account needed): Tap "Use on this device" on the welcome screen to create, organize, complete, and set reminders on tasks locally.
  > 2. Synced mode: Tap "Connect a server" (or Settings → Connect a server), enter `https://demo.useconatus.com`, and sign in using the demo username and password provided in App Store Connect (or via "Sign in with the browser"). The demo server resets periodically.
  >
  > Permissions:
  > • Notifications are requested only when the user adds a reminder or enables Notifications in Settings.
  > • Local Network access is only used if the user enters a server on their own local network (e.g., a home server). Remote servers require HTTPS.
  >
  > Extensions:
  > • Today Widget & Control Center "Add task" button can be added from the Home Screen / Control Center.
  > • Share Extension ("Add to Conatus") is available from Safari or any app sharing text or URLs.

### Creating Private & Public External Groups

1. Go to **TestFlight → External Testing → `+`** to create groups:
   - **Private external group** (e.g., `Private Beta`): invite specific testers by email only (leave Public Link disabled).
   - **Public external group** (e.g., `Public Beta`): after Beta App Review approves the build, enable **Public Link** and set a tester limit (e.g., `100` or `500` to start) so you can share the `https://testflight.apple.com/join/...` link publicly.
2. Add the same processed build to both groups and click **Submit for Review**.

---

## 5. App Store Connect App Privacy & Export Compliance

- **Export Compliance (`ITSAppUsesNonExemptEncryption = false`):** Uses only standard Apple OS HTTPS/TLS, Keychain, and CryptoKit SHA-256 (PKCE). Exempt under standard HTTPS/authentication rules.
- **App Privacy Nutrition Labels:**
  - **Data Not Collected** (consistent with `Shared/PrivacyInfo.xcprivacy`: `NSPrivacyTracking = false`, `NSPrivacyCollectedDataTypes = []`, and no third-party analytics/crash SDKs).
  - Note: Tasks sync only to the user-chosen server. If you later enable APNs push through a hosted relay (Phase 7), update both `PrivacyInfo.xcprivacy` and the App Privacy answers to reflect the relay device token/IP handling.

---

## 6. Ready-to-Publish iOS Privacy Policy (`useconatus.com/privacy/ios/`)

Add `src/content/docs/privacy/ios.md` to the `useconatus` website repository so `https://useconatus.com/privacy/ios/` is live before Public TestFlight review:

```markdown
---
title: iOS app privacy
description: What the Conatus iOS app keeps on your device, what it sends and who receives it.
tableOfContents: false
---

This page covers the Conatus app for iPhone and iPad distributed through TestFlight and the App Store. The website has its [own page](/privacy/). A Conatus server belongs to whoever runs it, so what it keeps is its operator's call.

The app has no analytics, crash reporting SDKs, tracking or ads.

## What stays on your device

Your tasks, projects, labels, comments, reminders and settings live in a local SQLite database inside the app's App Group container so the Today widget and Share extension can read and update them. Your sign-in token is stored in the iOS Keychain (`AfterFirstUnlockThisDeviceOnly`, not synced via iCloud Keychain) and is sent only to the server you signed in to.

Uninstalling the app removes its local database and settings from your device. Signing out removes local tasks and asks your server to revoke the device token.

## Your server

If you sign in, task data syncs directly with the server address you enter. The app connects over HTTPS, or over plain HTTP only for a server on your local network. The operator of that server can read your tasks, so only connect to an instance you trust.

You can also use the app without a server ("Use on this device"). In local mode, nothing is sent over the network.

The public demo server at demo.useconatus.com is operated by the Conatus maintainer for trying out the app. It uses a shared demo account and resets periodically — do not store real or private tasks there.

## Permissions

- **Local network:** Used only if you connect to a Conatus server hosted on your local network.
- **Notifications:** Used only for local task reminders you create. You can turn them off in the app's Settings or iOS Settings at any time.

The app does not request access to your location, contacts, photos, camera or microphone.

## Questions

Open an issue on [GitHub](https://github.com/nojusmorkunas/conatus-ios/issues).
```
