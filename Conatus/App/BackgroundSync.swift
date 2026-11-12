import BackgroundTasks
import ConatusKit
import Foundation
import Synchronization
import UIKit

/// The background sync, as Android's hourly WorkManager job: iOS wakes the app now and then (it
/// decides when, from how the app is used), and the app syncs and rebuilds its reminders, so
/// changes made elsewhere and reminders set on the web reach the phone while it's closed.
enum BackgroundSync {
    static let identifier = "com.useconatus.app.refresh"

    static func register() {
        // On the main queue, as this closure is isolated to the main actor like everything in the app target.
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            guard let refresh = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            handle(refresh)
        }
    }

    /// Asks for the next wake-up, about an hour away. Called each time the app goes to the background.
    static func schedule() {
        guard AppContainer.shared?.store.connected == true else { return }
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 60 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    private static func handle(_ task: BGAppRefreshTask) {
        // A database that won't open gets no background work; the app says why when it's opened.
        guard let container = AppContainer.shared else {
            task.setTaskCompleted(success: false)
            return
        }
        schedule()
        let hold = BackgroundWork.shared.begin()
        let report = TaskReport(task)
        let work = Task {
            defer { hold.end() }
            let problem = await container.scheduler.now()
            await container.reminders.reschedule()
            report.finish(success: problem == nil)
        }
        task.expirationHandler = {
            // The sync runs on its own, so stopping this task isn't enough to stop it.
            work.cancel()
            container.sync.cancel()
            report.finish(success: false)
        }
    }

    /// Tells iOS a background task is over, exactly once: whichever comes first of finishing and running out of time.
    private nonisolated final class TaskReport: @unchecked Sendable {
        private let task: BGTask
        private let finished = Mutex(false)

        init(_ task: BGTask) { self.task = task }

        func finish(success: Bool) {
            let first = finished.withLock { done -> Bool in
                defer { done = true }
                return !done
            }
            if first { task.setTaskCompleted(success: success) }
        }
    }
}

/// The Home Screen icon's long-press shortcuts: Add task, Today, Upcoming and Search.
enum QuickActions {
    static let didRequest = Notification.Name("ConatusQuickActionRequested")
    /// A shortcut that launched the app, until the window is up to follow it.
    nonisolated(unsafe) static var pending: AppLink?

    static func publish() {
        UIApplication.shared.shortcutItems = [
            UIApplicationShortcutItem(type: AppLink.quickAdd.url.absoluteString, localizedTitle: "Add task", localizedSubtitle: nil, icon: UIApplicationShortcutIcon(systemImageName: "plus")),
            UIApplicationShortcutItem(type: AppLink.today.url.absoluteString, localizedTitle: "Today", localizedSubtitle: nil, icon: UIApplicationShortcutIcon(systemImageName: "sun.max")),
            UIApplicationShortcutItem(type: AppLink.upcoming.url.absoluteString, localizedTitle: "Upcoming", localizedSubtitle: nil, icon: UIApplicationShortcutIcon(systemImageName: "calendar")),
            UIApplicationShortcutItem(type: AppLink.search.url.absoluteString, localizedTitle: "Search", localizedSubtitle: nil, icon: UIApplicationShortcutIcon(systemImageName: "magnifyingglass")),
        ]
    }

    static func link(for item: UIApplicationShortcutItem) -> AppLink? {
        URL(string: item.type).flatMap(AppLink.parse(url:))
    }
}
