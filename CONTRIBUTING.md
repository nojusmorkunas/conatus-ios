# Contributing to Conatus for iOS

This guide covers building the app, running it against a local Conatus server and the checks a change needs to pass. Keep `main` releasable: work on a short-lived branch and open a pull request.

## Setup

Install Xcode and XcodeGen, then generate the project:

```bash
brew install xcodegen
xcodegen
```

If `xcodebuild` says it needs Xcode while the command line tools are selected, point it at Xcode. You can do this once for the whole machine:

```bash
sudo xcode-select -s /Applications/Xcode.app
```

Or per command, with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` in front of it.

Build and run in a simulator from Xcode, or from the command line:

```bash
xcodebuild -project Conatus.xcodeproj -scheme Conatus -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath build build
```

## A server to sync with

The app works without a server: choose "Use on this iPhone" on the welcome screen. To work on syncing, run a Conatus server from [its repository](https://github.com/nojusmorkunas/conatus):

```bash
npm run dev:local
```

That starts the server on port 3000. `npm run db:seed` fills it with demo projects and tasks, with an `admin` account whose password is `admin12345`. The simulator reaches the server at `http://localhost:3000`. From a phone on the same Wi-Fi, use your computer's address on the network. Plain http works in both cases, because the server is on the local network. iOS asks for local network access the first time the app connects to it.

## Checks

```bash
(cd ConatusKit && swift test)
xcodebuild -project Conatus.xcodeproj -scheme Conatus -destination 'platform=iOS Simulator,name=iPhone 17' build
```

GitHub Actions runs both on every pull request and on every push to `main`, without a server.

`swift test` runs the ConatusKit tests on the Mac, without a simulator. With a seeded server running, the sync tests run against it too. They sign in as `admin`, round-trip changes and a conflict through the whole sync engine, and leave their tasks in Trash:

```bash
(cd ConatusKit && CONATUS_TEST_SERVER=http://localhost:3000 swift test)
```

`CONATUS_TEST_USERNAME` and `CONATUS_TEST_PASSWORD` point them at another account.

A debug build also takes two launch arguments, for checking screens from the command line:

- `-ThemeGallery` shows every colour, type style and button on one screen.
- `-Snapshot <name>` saves the window to `<name>.png` in the app's Documents folder after two seconds. This works even when the simulator isn't drawing to a display. Add `-SnapshotDelay <seconds>` to wait longer, for example to open a link with `xcrun simctl openurl booted com.useconatus.app:/project/<id>` first.

## Conventions

- The app follows [Conatus for Android](https://github.com/nojusmorkunas/conatus-android) closely. Its logic is ported file by file, so a fix in one app maps onto the other. When the two disagree, check which one matches the server.
- Changes are written to the database on the phone first and sent to the server from a queue. Screens never wait for the network, and sync stays silent unless a change needs a decision.
- The quick-add parser, repeats, ordering keys and calendar are ports of the server's TypeScript. Their tests mirror the server's own cases; keep them in step.
- The layouts share everything except navigation, the task row and how details and quick add open. A change to anything else should look and work the same in all of them. The row style comes from the `rowStyle` environment value, and each layout's `Router` decides how a task opens.
- The app, the widget and the share extension open the same database in the App Group's container. The widget and the extension only write; the app sends what they queued on its next sync.
- The app target runs on the main actor by default. Code that UIKit or SwiftUI may call from another thread, such as colour providers and shape paths, is marked `nonisolated`.
- Screens use the theme's tokens (`Palette`, `TypeStyle`, `Radius`) rather than literal colours and sizes.
- Look up the current version of a library before adding it.
