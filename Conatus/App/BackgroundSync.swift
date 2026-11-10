import BackgroundTasks
import ConatusKit
import Foundation
import UIKit

/// The background sync, as Android's hourly WorkManager job: iOS wakes the app now and then (it
/// decides when, from how the app is used), and the app syncs and rebuilds its reminders, so
/// changes made elsewhere and reminders set on the web reach the phone while it's closed.
enum BackgroundSync {
    static let identifier = "com.useconatus.app.refresh"

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
            guard let refresh = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            handle(refresh)
        }
    }

    /// Asks for the next wake-up, about an hour away. Called each time the app goes to the background.
    static func schedule() {
        guard AppContainer.shared.store.connected else { return }
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 60 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    private static func handle(_ task: BGAppRefreshTask) {
        schedule()
        let hold = BackgroundWork.shared.begin()
        let work = Task {
            defer { hold.end() }
            let container = AppContainer.shared
            let problem = await container.scheduler.now()
            await container.reminders.reschedule()
            task.setTaskCompleted(success: problem == nil)
        }
        task.expirationHandler = { work.cancel() }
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
