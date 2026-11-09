import ConatusKit
import Foundation
import Synchronization
import UserNotifications

/// Shows reminders as notifications, from the phone's own copy of the tasks, as Android's Reminders.
///
/// iOS keeps up to 64 scheduled notifications per app and delivers them itself, on time, with the app
/// stopped and the phone offline. So instead of Android's single alarm, the next ~60 reminders are
/// scheduled, and the schedule is rebuilt whenever reminders or their tasks change (after each sync
/// and each write that touches them). A notification carries the reminder's and task's ids; Complete
/// and Snooze act on them from the notification.
nonisolated final class ReminderNotifications: NSObject, Sendable, UNUserNotificationCenterDelegate {
    static let category = "reminder"
    static let completeAction = "complete"
    static let snoozeAction = "snooze"
    static let snoozeMinutes = 15
    private static let prefix = "reminder-"
    /// iOS keeps 64; a few stay free for snoozes and catch-ups.
    private static let limit = 60

    private let db: ConatusDatabase
    private let store: SettingsStore
    private let notes: NoteWrites
    private let writes: TaskWrites
    /// Where tapping a notification asks the app to go.
    let onOpen = MutexBox<(@MainActor @Sendable (AppLink) -> Void)?>(nil)

    init(db: ConatusDatabase, store: SettingsStore, notes: NoteWrites, writes: TaskWrites) {
        self.db = db
        self.store = store
        self.notes = notes
        self.writes = writes
    }

    private var center: UNUserNotificationCenter { .current() }

    /// The Complete and Snooze buttons, set once at launch.
    func registerCategories() {
        let complete = UNNotificationAction(identifier: Self.completeAction, title: "Complete", options: [])
        let snooze = UNNotificationAction(identifier: Self.snoozeAction, title: "Snooze \(Self.snoozeMinutes) min", options: [])
        center.setNotificationCategories([UNNotificationCategory(identifier: Self.category, actions: [complete, snooze], intentIdentifiers: [])])
        center.delegate = self
    }

    /// Asks for permission the first time a reminder is set. True when notifications may show.
    @discardableResult
    func requestPermission() async -> Bool {
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: return true
        case .denied: return false
        default: return (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        }
    }

    func permissionStatus() async -> UNAuthorizationStatus { await center.notificationSettings().authorizationStatus }

    /// Rebuilds the schedule from the database: the next reminders for open tasks, none when
    /// notifications are off in Settings. Also shows what came due unseen meanwhile.
    func reschedule() async {
        await catchUp()
        let now = nowMillis()
        let wanted: [(ReminderEntity, TaskEntity, String?)]
        if store.notificationsOn && !store.pushCoversReminders {
            wanted = (try? await db.read { db -> [(ReminderEntity, TaskEntity, String?)] in
                try db.reminders.upcoming(limit: Self.limit + 20).filter { $0.remindAt > now }.prefix(Self.limit).compactMap { reminder in
                    guard let task = try db.tasks.get(reminder.taskId) else { return nil }
                    return (reminder, task, try db.projects.get(task.projectId).flatMap { $0.isInbox ? nil : $0.name })
                }
            }) ?? []
        } else {
            wanted = []
        }
        // The first reminder to schedule asks for permission, as Android asks when one is set.
        if !wanted.isEmpty, await center.notificationSettings().authorizationStatus == .notDetermined {
            await requestPermission()
        }
        let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(Self.prefix) }
        let keep = Set(wanted.map { Self.prefix + $0.0.id + "@\($0.0.remindAt)" })
        center.removePendingNotificationRequests(withIdentifiers: pending.filter { !keep.contains($0) })
        let existing = Set(pending)
        for (reminder, task, project) in wanted {
            let id = Self.prefix + reminder.id + "@\(reminder.remindAt)"
            if existing.contains(id) { continue }
            let delay = max(1, TimeInterval(reminder.remindAt - now) / 1000)
            let request = UNNotificationRequest(identifier: id, content: content(reminder, task, project), trigger: UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false))
            try? await center.add(request)
        }
    }

    private func content(_ reminder: ReminderEntity, _ task: TaskEntity, _ project: String?) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = task.content
        if let project { content.body = project }
        content.sound = .default
        content.categoryIdentifier = Self.category
        // One thread per task, so a task's reminders stack and can be cleared together.
        content.threadIdentifier = task.id
        content.interruptionLevel = .timeSensitive
        content.userInfo = ["reminderId": reminder.id, "taskId": task.id]
        return content
    }

    /// Reminders whose time came while the app couldn't schedule them (set elsewhere, or arrived by
    /// sync after their time) show now; ones iOS already showed are marked seen, so the web's bell
    /// doesn't ring for them too.
    func catchUp() async {
        let now = nowMillis()
        let due = (try? await db.read { try $0.reminders.due(now: now) }) ?? []
        guard !due.isEmpty else { return }
        let delivered = Set(await center.deliveredNotifications().compactMap { $0.request.content.userInfo["reminderId"] as? String })
        for reminder in due {
            guard (try? await db.write({ try $0.reminders.claim(reminder.id) })) == true else { continue }
            try? await notes.shown(reminder)
            // Scheduled ones went off by themselves; the rest show now, unless it's long past.
            if delivered.contains(reminder.id) || !store.notificationsOn || store.pushCoversReminders { continue }
            if now - reminder.remindAt > 24 * 3_600_000 { continue }
            guard let (task, project) = try? await db.read({ db -> (TaskEntity, String?)? in
                guard let task = try db.tasks.get(reminder.taskId) else { return nil }
                return (task, try db.projects.get(task.projectId).flatMap { $0.isInbox ? nil : $0.name })
            }) else { continue }
            let request = UNNotificationRequest(identifier: "late-" + reminder.id, content: content(reminder, task, project), trigger: nil)
            try? await center.add(request)
        }
    }

    /// Clears these tasks' notifications, once they're completed, rescheduled or deleted elsewhere.
    func dismiss(taskIds: [String]) async {
        guard !taskIds.isEmpty else { return }
        let ids = Set(taskIds)
        let delivered = await center.deliveredNotifications().filter { ids.contains($0.request.content.threadIdentifier) }.map(\.request.identifier)
        center.removeDeliveredNotifications(withIdentifiers: delivered)
        await reschedule()
    }

    // MARK: UNUserNotificationCenterDelegate

    /// A reminder that comes due while the app is open shows as a banner too, and counts as shown.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        if let id = notification.request.content.userInfo["reminderId"] as? String { await markShown(id) }
        return [.banner, .list, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        guard let taskId = info["taskId"] as? String else { return }
        let reminderId = info["reminderId"] as? String
        if let reminderId { await markShown(reminderId) }
        switch response.actionIdentifier {
        case Self.completeAction:
            if let task = try? await db.read({ try $0.tasks.get(taskId) }), !task.isCompleted {
                _ = try? await writes.complete(task)
            }
            await reschedule()
        case Self.snoozeAction:
            let at = nowMillis() + Int64(Self.snoozeMinutes) * 60_000
            // A reminder's id changes when it reaches the server. Without it, a new one does the job.
            if let reminderId, let reminder = try? await db.read({ try $0.reminders.get(reminderId) }) {
                try? await notes.snooze(reminder, at: at)
            } else {
                try? await notes.addReminder(taskId: taskId, at: at)
            }
            await reschedule()
        default:
            if let open = onOpen.value { await open(.task(taskId)) }
        }
    }

    private func markShown(_ reminderId: String) async {
        guard let reminder = try? await db.read({ try $0.reminders.get(reminderId) }),
              (try? await db.write({ try $0.reminders.claim(reminderId) })) == true else { return }
        try? await notes.shown(reminder)
    }
}

/// A value shared across threads behind a lock.
nonisolated final class MutexBox<Value: Sendable>: Sendable {
    private let mutex: Mutex<Value>
    init(_ value: Value) { mutex = Mutex(value) }
    var value: Value {
        get { mutex.withLock { $0 } }
        set { mutex.withLock { $0 = newValue } }
    }
}
