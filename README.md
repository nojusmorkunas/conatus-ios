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

Conatus for iOS is the iPhone and iPad app for [Conatus](https://github.com/nojusmorkunas/conatus), the self-hosted task manager. It's a port of [Conatus for Android](https://github.com/nojusmorkunas/conatus-android) and works the same way. Your tasks live on your device and sync with your server in the background, so the app works offline and sends your changes once it has a connection. It also works without a server, as a task list that stays on the device. It's free software under the GPL.

- **Three layouts** to choose from in Settings. Comfortable has big rows, swipe actions and tabs at the bottom, for one hand. Compact fits a task on each line and puts every list in a tab. Web has a sidebar like the web app's, which becomes a real sidebar on iPad.
- **Views:** Today, Upcoming with a month calendar, projects with sections, sub-tasks and a board view, labels, search, Completed and Trash.
- **[Quick add](https://github.com/nojusmorkunas/conatus/blob/main/docs/natural-language.md)** reads dates, repeats, `p1`, `#project`, `@label`, deadlines, durations and "remind me" from the task name, the same way as the web, and works offline too. The phrases it recognises are highlighted as you type, and every field can also be set by tapping its chip.
- **Reminders** arrive as notifications with Complete and Snooze, scheduled on the phone, so they come on time without a connection.
- **Task details:** recurring tasks, deadlines, durations, priorities, labels, comments and reminders.
- **Multi-select:** a long press opens a menu that starts selecting, to complete, move, reschedule, reprioritise or delete several tasks at once. There's undo after every completion and delete.
- **Sync conflicts:** when a task changes on the phone and elsewhere at once, the app shows both versions and lets you keep either.
- **Beyond the app:** a Today widget with checkboxes, an "Add task" button for Control Center and the Action button, Home Screen quick actions, text and links shared from other apps as new tasks, and "Add a task in Conatus" for Siri and Shortcuts.
- **Sign-in** with a password or through the browser, which covers single sign-on.
- **Accessibility and theme:** light and dark themes, Dynamic Type and VoiceOver.

## Requirements

- iOS 18.0 or newer.
- To sync, a Conatus server running 1.3.2 or newer. 1.3.3 also revokes the iPhone's sign-in when you sign out of the app.
- The server needs HTTPS, unless it's on your own network. Plain http only works for a server on the local network, so a token never crosses the internet unencrypted.

## Install

Conatus for iOS is currently in a public beta on TestFlight (not on the App Store yet).

1. Install [TestFlight](https://apps.apple.com/app/testflight/id899247664) from the App Store.
2. Open the [Conatus TestFlight invite](https://testflight.apple.com/join/QKmVunAH) on your iPhone or iPad and tap **Accept**, then **Install**.

See [useconatus.com/ios-beta](https://useconatus.com/ios-beta/) for more details, and [useconatus.com/privacy/ios](https://useconatus.com/privacy/ios/) for the privacy policy. To build the app yourself, see [Build](#build).

## Build

You need Xcode 26 or newer and [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```bash
brew install xcodegen
xcodegen
open Conatus.xcodeproj
```

`xcodegen` writes `Conatus.xcodeproj` from [`project.yml`](./project.yml). The project file isn't checked in, so run `xcodegen` again after pulling changes to `project.yml`.

The simulator needs no signing. To run on an iPhone, set your team in Xcode (or `DEVELOPMENT_TEAM` in `project.yml`): the app, the widget and the share extension share their database through the App Group `group.com.useconatus.app`, which needs a team to provision.

## How it's put together

| Folder | What's in it |
|---|---|
| [`ConatusKit`](./ConatusKit) | A Swift package with everything below the screens: the server's quick-add parser, repeats and ordering ported to the phone, the SQLite database (GRDB), the API client, the sync engine and the session. No UIKit, so `swift test` runs it on the Mac. |
| [`Conatus`](./Conatus) | The app: the three layouts, task details, quick add, settings, sign-in, reminder notifications and background sync. |
| [`Shared`](./Shared) | The theme, the task row pieces, the quick-add field and the intents that the app, the widget and the share extension all use. |
| [`ConatusWidgets`](./ConatusWidgets) | The Today widget and the Control Center "Add task" button. |
| [`ConatusShare`](./ConatusShare) | The share extension. |

## Contributing

See [`CONTRIBUTING.md`](./CONTRIBUTING.md) for running the app against a local server and the checks a change needs to pass.

## License

GPL-3.0. See [`LICENSE`](./LICENSE). Hanken Grotesk is under the SIL Open Font License; see [`Conatus/Resources/Licenses`](./Conatus/Resources/Licenses). GRDB.swift is under the MIT License.
