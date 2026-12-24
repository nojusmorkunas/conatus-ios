<h1 align="center">
  <img src="./docs/conatus-logo.svg#gh-light-mode-only" alt="Conatus" width="320">
  <img src="./docs/conatus-logo-dark.svg#gh-dark-mode-only" alt="Conatus" width="320">
</h1>

<p align="center"><em>Every goal starts with a next step.</em></p>

<p align="center">
  <img src="https://img.shields.io/badge/iOS-18.0%2B-000000" alt="iOS 18.0 or newer">
  <a href="https://github.com/nojusmorkunas/conatus"><img src="https://img.shields.io/badge/Conatus-1.3.2%2B-171717" alt="Works with Conatus 1.3.2 or newer"></a>
  <a href="./LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-blue" alt="License: GPL-3.0"></a>
</p>

Conatus for iOS is the iPhone and iPad app for [Conatus](https://github.com/nojusmorkunas/conatus), the self-hosted task manager. Tasks live on your device and sync with your server in the background, so everything works offline. It also works without a server as a standalone on-device task list. Free software under the GPL.

- **Three layouts:** Comfortable (roomy rows, swipe actions, bottom tabs), Compact (one line per task, every list as a tab), and Web (sidebar, becoming a split sidebar on iPad).
- **Views:** Today, Upcoming with a month calendar, projects with sections, sub-tasks and board view, labels, saved filters, search, Completed and Trash.
- **[Quick add](https://github.com/nojusmorkunas/conatus/blob/main/docs/natural-language.md):** Parses dates, repeats, `p1`–`p4`, `#project`, `@label`, deadlines, durations, and "remind me" offline, with live highlighting and tappable chips.
- **Reminders:** Local notifications at a time you pick or some minutes before the task, with Complete and Snooze actions, that fire on time offline.
- **Sharing:** Shared projects with an editor, commenter or viewer role for each person.
- **Task details:** Recurring tasks with an end date, tasks that wait for other tasks, deadlines, durations, priorities, labels, comments, attached files and photos, multi-select bulk actions with undo and three-way sync conflict resolution.
- **System integrations:** Interactive Today widget, Control Center / Action button "Add task" control, Home Screen quick actions, Share extension, and Siri / Shortcuts App Intents.
- **Sign-in & accessibility:** Password or browser sign-in (SSO), light and dark themes, Dynamic Type, and VoiceOver.

## Requirements

- iOS 18.0 or newer.
- Optional sync: a Conatus server running 1.3.2+ (1.3.3+ revokes the device token on sign-out). HTTPS is required outside your local network. Commenter and viewer roles, tasks that wait for others and reminders some minutes before a task need a server that has them too, and an older one refuses those changes.

## Install

Conatus for iOS is in public beta on TestFlight:

1. Install [TestFlight](https://apps.apple.com/app/testflight/id899247664) from the App Store.
2. Open the [Conatus TestFlight invite](https://testflight.apple.com/join/QKmVunAH) on your iPhone or iPad and tap **Accept**, then **Install**.

More info at [useconatus.com/ios-beta](https://useconatus.com/ios-beta/) · [Privacy policy](https://useconatus.com/privacy/ios/).

## Build

Requires Xcode 26+ and [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```bash
brew install xcodegen
xcodegen
open Conatus.xcodeproj
```

`Conatus.xcodeproj` is generated from [`project.yml`](./project.yml) and isn't checked in; re-run `xcodegen` after `project.yml` changes. Simulator builds need no signing. Running on a device requires your Apple Developer team in Xcode (or `DEVELOPMENT_TEAM`) to provision the shared App Group `group.com.useconatus.app`.

## Structure

| Folder | Contents |
|---|---|
| [`ConatusKit`](./ConatusKit) | Swift package for domain logic (quick-add parser, repeats, ordering), GRDB SQLite database, API client, sync engine, and session. Runs with `swift test` on macOS. |
| [`Conatus`](./Conatus) | Main app: layouts, task details, quick add, settings, sign-in, local reminders, and background sync. |
| [`Shared`](./Shared) | Shared theme, task row components, quick-add field, privacy manifest, and App Intents. |
| [`ConatusWidgets`](./ConatusWidgets) | Today widget and Control Center "Add task" control. |
| [`ConatusShare`](./ConatusShare) | Share extension. |

## Contributing

See [`CONTRIBUTING.md`](./CONTRIBUTING.md) for local server setup and required checks.

## License

GPL-3.0. See [`LICENSE`](./LICENSE). Hanken Grotesk is under the SIL Open Font License and GRDB.swift is under the MIT License; see [`Conatus/Resources/Licenses`](./Conatus/Resources/Licenses).
