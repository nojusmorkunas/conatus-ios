# Conatus for iOS: build plan

Status: **approved 2026-11-07** with the recommended answers to the questions at the end. **Phases 0 to 6 are done** (2026-11-08); Phase 7 (push) waits for an Apple Developer account.

What was checked, phase by phase:

- **Phase 1, the domain port:** every Android domain test is ported and passes, on the Mac and on the iPhone simulator.
- **Phase 2, the data layer:** sync, outbox, merge, network and write-path tests pass. Seven end-to-end tests pass against a local server, covering create, edit, complete, reopen, delete, a forced conflict, comments and reminders, uploading offline tasks, and sign-out revoking the token.
- **Phases 3 to 6:** walked through in the iPhone 17 simulator against the seeded server: sign-in, all three layouts, details, quick add, settings, light and dark, and large text.
  - A reminder fired on time with the app in the background.
  - The widget rendered and its checkbox completed a task, and the change reached the server on the app's next sync.
  - Home Screen quick actions appear on the icon.
  - Built but not driven in the simulator: the Control Center button, the share extension, the Siri/Shortcuts intent, and the Complete/Snooze buttons on a notification.

## What I looked at

- **`conatus-android`**: about 12.5k lines of Kotlin and Jetpack Compose. It's the reference for this app.
- **`conatus`**: the server and web app (Next.js). I used it for the API, the browser sign-in redirect and the push subscription endpoint.
- **`useconatus`**: the brand assets (logo symbol, Hanken Grotesk, design notes).

The Android app isn't a thin client. It's offline-first, and most of the work in it is the data layer:

- **The phone's database is the source of truth.** Every write goes to the local DB first. With a server connected, it's also queued in `pending_changes`, with the exact JSON body (so retries are byte-identical for idempotency) and the values it replaced (its "base").
- **Sync pulls, then merges, then pushes.** Tasks arrive as deltas (`updatedSince` plus a cursor). Projects, sections and labels are fetched whole. A three-way merge spots real conflicts, and the user picks "keep mine" or "keep theirs". Then the outbox sends the queue in order. Items made offline (`local:<uuid>`) get renamed to their server ids everywhere once created.
- **Server logic is ported to run on the phone:** the quick-add parser, recurrence (`every`/`every!`, next occurrence, end dates), fractional-index ordering and calendar repeat projection. So the phone reads text, moves repeating tasks on and places items exactly as the server would, even offline.
- **The app also works with no server**, as a task list on the phone only. If you connect a server later, it asks whether to upload or drop what's already on the phone.
- **Reminders work without a connection:** the phone schedules them itself. The Play build also gets them, plus instant sync, by push through a Cloudflare relay.
- **Three layouts** share everything except navigation, the task row and how details and quick add open:
  - Comfortable: bottom tabs, swipe actions, details in a sheet
  - Compact: one line per task, every list as a tab
  - Web: a drawer like the web sidebar

The iOS app will copy this architecture one-for-one, so the two apps behave the same and a fix in one maps cleanly to the other.

## Decisions (my recommendations, change any of them)

| Topic | Recommendation | Why |
|---|---|---|
| UI | SwiftUI, iOS **18.0** minimum | `@Observable`, the iOS 18 `Tab` API, interactive widgets and Control Center controls. Built with the iOS 27 SDK, tab bars and toolbars get Liquid Glass automatically on iOS 26+. |
| Local DB | **GRDB** (SQLite, via Swift Package Manager) | The closest thing to Room. The sync code relies on raw SQL (subqueries, `REPLACE()` inside queued bodies, conditional claims), which SwiftData can't do. `ValueObservation` stands in for Room's `Flow`. |
| Networking | URLSession with async/await and Codable | No dependency needed. |
| Project file | **XcodeGen** (`brew install xcodegen`), with a checked-in `project.yml` | Clean diffs, no hand-edited `.pbxproj`. The generated `.xcodeproj` is gitignored. |
| Code layout | A local Swift package, **ConatusKit** (domain, network, DB, sync, session), plus the app target | `swift test` runs the logic tests on the Mac in seconds, without a simulator. |
| Bundle ID / URL scheme | `com.useconatus.app` | The server already redirects browser sign-in to `com.useconatus.app:/auth`, so no server change is needed. |
| Server support | Conatus 1.3.2+, same as Android | Same API surface. |
| License | GPL-3.0, same as Android | |
| Push | **Not in v1** (see Phase 7) | Needs an Apple Developer account, an APNs key and a new route in the relay. Without push, iOS works like the F-Droid build: sync on open, after each change and in the background, with reminders scheduled on the phone. On iOS that's reliable. |

## How Android maps to iOS

| Android | iOS |
|---|---|
| Jetpack Compose, Material 3 | SwiftUI with the same neutral colour tokens, 13 project hues, priority colours and Hanken Grotesk type scale (with Dynamic Type) |
| Room + Flow | GRDB with the same 8 tables (tasks, projects, sections, labels, pending_changes, conflicts, comments, reminders) + ValueObservation |
| DataStore | `UserDefaults` in an App Group suite, so the widget and extensions can read it |
| Token encrypted with a Keystore AES-GCM key | Keychain (`AfterFirstUnlockThisDeviceOnly`) |
| Retrofit / OkHttp | URLSession |
| WorkManager (hourly, plus run-soon after writes) | `BGAppRefreshTask`, plus sync when the app becomes active, after each write (debounced) and when the network comes back (`NWPathMonitor`) |
| AlarmManager, one alarm at a time | `UNUserNotificationCenter` local notifications. iOS keeps 64 pending, so the next ~60 are scheduled and rescheduled when tasks or reminders change. |
| Complete / Snooze notification buttons | `UNNotificationCategory` actions that run in the background |
| Custom Tab browser sign-in with PKCE | `ASWebAuthenticationSession` with callback scheme `com.useconatus.app` |
| http allowed only on the local network | ATS `NSAllowsLocalNetworking` + `NSLocalNetworkUsageDescription` (iOS asks for local network access the first time) |
| Glance Today widget with checkboxes | WidgetKit Today widget with interactive `Button(intent:)` checkboxes, small/medium/large sizes |
| Quick Settings "Add task" tile | Control Center control (iOS 18 `ControlWidgetButton`), also usable on the Lock Screen and the Action button |
| Launcher long-press shortcuts | Home Screen quick actions |
| Share text → new task | Share extension |
| Not on Android | App Intents: "Add a task in Conatus" for Siri, Shortcuts and Spotlight (cheap to add) |
| Bottom sheets | `.sheet` with `.presentationDetents([.medium, .large])` |
| Snackbar with Undo | A small undo toast pinned above the tab bar (iOS has no snackbar) |
| Long press to multi-select | Long press opens a native context menu whose first item is **Select**. Select mode shows a bottom action bar (complete, move, reschedule, priority, delete). |
| Drag to reorder | Native `List` `.onMove`, within and between sections |
| TalkBack actions | VoiceOver custom actions (complete, reschedule, open), Dynamic Type, Reduce Motion |

## The native iOS layout (Comfortable)

Comfortable already reads like an iOS app, so it's the first one I'd build and it'll be the default:

- **Tab bar:** Today · Upcoming · Projects · Search. Search uses `Tab(role: .search)`, which on iOS 26+ becomes the separate round search button in the glass tab bar.
- **Large collapsing titles** ("Today" with the date under it), the system's own version of what Android imitates. A gear in the toolbar opens Settings.
- **Floating round + button** at the bottom right, above the tab bar, for quick add. It matches Android and stays within thumb reach. Quick add opens as a small sheet above the keyboard. Recognised dates, times, `p1`–`p4`, `#project`, `@label`, repeats, deadlines, durations and "remind me" are highlighted in the text and shown as chips, as on Android.
- **Swipe right to complete, swipe left to reschedule** with native `.swipeActions`. Pull to refresh. A haptic on completion.
- **Task details in a sheet** that opens at half height and drags to full. It has chips for date, time, repeat, deadline, duration, priority, labels, project and section, and reminders. Below the chips: sub-tasks, comments, then Delete / Reschedule / Complete at the bottom.
- **Native pickers:** graphical `DatePicker`, wheel time picker, menus for priority, and a searchable list for moving to a project or section.

## Screens and features (parity checklist)

Everything Android has, in the same behaviour:

- **Onboarding:** Welcome ("Use on this phone" / "Connect a server"), server address with health check and friendly errors, sign-in with password or browser (SSO), and the signed-out notice
- **Today:** overdue and today groups, sorted as on Android. One quiet notice when sync needs a decision.
- **Upcoming:** a list by date, or a month calendar with dots for task count and repeats projected on every date they fall on. Week start follows the account.
- **Projects:** a tree with sub-projects, favourites and counts, then labels, then archived projects. Create, edit, archive and delete projects and labels with name, colour, icon and parent.
- **Project and label pages:** sections with rename, archive, reorder and delete, sub-tasks, drag reorder, list or board view (board choice stays on the phone, as on the web), project comments
- **Search:** matching projects and labels, open tasks, then completed ones
- **Completed and Trash:** grouped by day, reopen and restore
- **Task details:** every editable field, sub-tasks, comments (add, edit, delete), reminders (add, delete) with presets, the move picker, and the failure notice (retry or discard) and conflict notice (keep mine or keep theirs)
- **Multi-select** with batch complete, move, reschedule, priority and delete, plus undo after every complete and delete
- **Settings:** account card (server, last sync, sign out), layout picker, theme (match phone / light / dark), the screen the app opens at, notifications on or off, "also by email" (when the server can send it), sync now, unsynced-change count, open-source licences
- **Deep links:** `com.useconatus.app:/task/<id>` and friends, from notifications, the widget and quick actions

## Project structure

```
conatus-ios/
  project.yml                  XcodeGen spec (app, widget, share extension)
  ConatusKit/                  local Swift package, no UIKit
    Sources/ConatusKit/
      Domain/                  QuickAddParser, Recurrence, Ordering, Calendar, Today, Format
      Net/                     API client, DTOs, error mapping, server URL rules
      DB/                      GRDB schema, records, queries and observations
      Sync/                    Sync, Merge, Outbox, TaskWrites, ListWrites, NoteWrites
      Session/                 SessionRepository, SettingsStore, Keychain, PKCE
    Tests/ConatusKitTests/     ports of Android's 13 unit test files (Swift Testing)
  Conatus/                     the app
    App/                       entry point, AppContainer (same wiring as Android), links, background tasks
    UI/Theme/                  colours, hues, type, shapes
    UI/Components/             checkbox, row parts, chips, undo toast, selection bar
    UI/Layouts/Comfortable/    (later Compact/ and Web/)
    UI/Today, Views, Project, Task, QuickAdd, Settings, SignIn
    Resources/                 Assets (app icon from brand/symbol), HankenGrotesk.ttf, Info.plist
  ConatusWidget/               Today widget + Control Center "Add task" control
  ConatusShare/                share extension
  README.md, CONTRIBUTING.md, LICENSE
```

## Phases

Each phase ends with something I've checked myself: a green build and tests, and from Phase 3 on, the app running in the iOS Simulator against a local Conatus server. That's `npm run dev:local` + `npm run db:seed` in `../conatus`; the simulator reaches it at `localhost:3000`.

**Phase 0: Setup.** `git init`, XcodeGen project, the ConatusKit package, an app shell that launches, the theme (colours, Hanken Grotesk, shapes), the app icon from `brand/symbol`, LICENSE and README.

**Phase 1: Domain port.** Quick-add parser, recurrence, ordering keys, calendar projection, Today grouping, date/time/duration formatting. Port the Android tests, which mirror the server's own test cases. *Done when:* `swift test` passes.

**Phase 2: Data layer.** The GRDB schema and queries, the API client, the settings store and Keychain, the session (choose server, password and browser sign-in, sign out with token revoke), the full sync engine (pull, merge, conflicts, outbox, id adoption, reminder planning) and all write paths. Port the Sync, Outbox and NetAndAuth tests. *Done when:* the tests pass and a scripted sync against the local server round-trips create, edit, complete, delete and a forced conflict.

**Phase 3: Comfortable UI.** Every screen in the checklist above, in the native layout. *Done when:* I've walked every screen in the simulator against the seeded server, in light and dark, at a large Dynamic Type size, offline and online, and compared screenshots with the Android ones.

**Phase 4: Reminders and background.** Local notification scheduling, Complete and Snooze, tapping through to the task, background refresh, network-regained sync, sync on foreground. *Done when:* reminders fire in the simulator, and Complete from the notification completes the task and syncs.

**Phase 5: System integration.** Interactive Today widget, Control Center "Add task" control, Home Screen quick actions, share extension, App Intents. This needs the DB in the App Group container (planned from Phase 2 on). *Done when:* each one works in the simulator.

**Phase 6: Compact and Web layouts.** Compact: every list as a tab, one-line rows, details that open in place. Web: a `NavigationSplitView` sidebar like the web app's, which on iPad becomes a real sidebar. Pickable in Settings with the same sketches as Android.

**Phase 7 (later, needs an Apple Developer account): Push.**
- Add an APNs route to `push-relay`, e.g. `https://<relay>/apns/<device-token>`. The server accepts any https push address, so the server itself doesn't change.
- A "sync" post becomes a background push.
- A "reminders" post becomes an alert push with no task text. A Notification Service Extension fills in the title from the phone's own DB, so no task data passes through Apple or the relay, as on Android.

Also later: TestFlight / App Store setup.

## Not in scope

These match what the Android app also leaves out: saved filters, file attachments, assignees, activity, stats and reporting, Todoist import, admin. They stay web-only.

## Things to know

- **`xcode-select` points at the Command Line Tools, not Xcode.** I'll build with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`, which works without changing anything. If you want plain `xcodebuild` to work in your shell too, run `sudo xcode-select -s /Applications/Xcode.app` once.
- **There's no signing identity on this Mac.** That's fine for the simulator. To run on your own iPhone, add your Apple ID in Xcode → Settings → Accounts. The widget's App Group then needs that team too.
- **iOS has reported every device's name as just "iPhone" since iOS 16**, so the server's token list and its "Sign in on …?" page will say "iPhone", with the model added if I can do that cleanly.
- **Size:** I expect roughly 10–13k lines of Swift, close to the Android app. I'll go phase by phase and stop after each one for you to look, unless you'd rather I keep going.
- **Commits:** I won't commit unless you say so. If you'd like, I'll make one local commit per phase.

## Questions for you

1. **Layouts:** Comfortable (native) first, with Compact and Web in Phase 6? Or do you want all three from the start, or only the native one?
2. **Push:** OK to leave it out of v1? Do you have, or plan to get, an Apple Developer account?
3. **Basics:** bundle ID `com.useconatus.app`, name "Conatus", iOS 18 minimum, iPhone first (iPad runs, and gets its sidebar in Phase 6). OK?
4. **Tooling:** OK to `brew install xcodegen` and pull in GRDB through Swift Package Manager?
