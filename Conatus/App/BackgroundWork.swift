import GRDB
import Synchronization
import UIKit

/// Keeps the shared database usable while the app works in the background.
///
/// iOS kills a suspended app that holds a lock in a shared container (0xDEAD10CC), so the database
/// is suspended whenever the app leaves the foreground, and then every write fails. Work that has
/// to run anyway (a notification's buttons, background refresh, Siri, a sync still going as the
/// user leaves) takes a hold on it: the first hold resumes the database and starts a background
/// task, and when the last one ends with the app in the background, the database is suspended again.
nonisolated final class BackgroundWork: Sendable {
    static let shared = BackgroundWork()

    private struct State {
        var holds = 0
        var task = UIBackgroundTaskIdentifier.invalid
    }

    private let state = Mutex(State())

    /// Takes a hold. Call `end()` on the result when the work is done.
    func begin() -> Hold {
        let first = state.withLock { state -> Bool in
            state.holds += 1
            guard state.holds == 1 else { return false }
            // Inside the lock, so a resume and a suspend can't arrive in the wrong order.
            Self.post(Database.resumeNotification)
            return true
        }
        if first { DispatchQueue.main.async { MainActor.assumeIsolated { self.startBackgroundTask() } } }
        return Hold { [self] in release() }
    }

    private func release() {
        let last = state.withLock { state -> Bool in
            state.holds -= 1
            return state.holds == 0
        }
        guard last else { return }
        DispatchQueue.main.async {
            MainActor.assumeIsolated { self.settle(inBackground: UIApplication.shared.applicationState == .background) }
        }
    }

    @MainActor func appBecameActive() { Self.post(Database.resumeNotification) }

    @MainActor func appEnteredBackground() { settle(inBackground: true) }

    /// With no work left, ends the background task and, in the background, suspends the database.
    @MainActor private func settle(inBackground: Bool) {
        let finished = state.withLock { state -> UIBackgroundTaskIdentifier? in
            guard state.holds == 0 else { return nil }
            if inBackground { Self.post(Database.suspendNotification) }
            defer { state.task = .invalid }
            return state.task
        }
        if let finished, finished != .invalid { UIApplication.shared.endBackgroundTask(finished) }
    }

    @MainActor private func startBackgroundTask() {
        let needed = state.withLock { $0.holds > 0 && $0.task == .invalid }
        guard needed else { return }
        let task = UIApplication.shared.beginBackgroundTask(withName: "Conatus work") { [self] in
            MainActor.assumeIsolated { timeRanOut() }
        }
        state.withLock { $0.task = task }
        if task == .invalid, UIApplication.shared.applicationState == .background { Self.post(Database.suspendNotification) }
    }

    /// iOS wants the app stopped. Better that the unfinished work fails than that the app is killed holding a lock.
    @MainActor private func timeRanOut() {
        let task = state.withLock { state -> UIBackgroundTaskIdentifier in
            defer { state.task = .invalid }
            return state.task
        }
        if UIApplication.shared.applicationState == .background { Self.post(Database.suspendNotification) }
        if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
    }

    private static func post(_ name: Notification.Name) { NotificationCenter.default.post(name: name, object: nil) }

    /// A hold on the database, let go by `end()`.
    final class Hold: Sendable {
        private let release: Mutex<(@Sendable () -> Void)?>

        fileprivate init(_ release: @escaping @Sendable () -> Void) { self.release = Mutex(release) }

        func end() {
            release.withLock { release -> (@Sendable () -> Void)? in
                defer { release = nil }
                return release
            }?()
        }
    }
}
