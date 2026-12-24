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
    /// For a task the user can only look at: a reminder of their own, without Complete.
    private static let readOnlyCategory = "reminder-read-only"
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
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.category, actions: [complete, snooze], intentIdentifiers: []),
            UNNotificationCategory(identifier: Self.readOnlyCategory, actions: [snooze], intentIdentifiers: []),
        ])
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

    private func notificationsAllowed() async -> Bool {
        switch await permissionStatus() {
        case .authorized, .provisional, .ephemeral: true
        default: false
        }
    }

    /// Takes every reminder off the phone, when the account they belong to signs out.
    func clearAll() {
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
    }

    /// Rebuilds the schedule from the database: the next reminders for open tasks, none when
    /// notifications are off in Settings. Also shows what came due unseen meanwhile. Never asks for
    /// permission: that happens when the user sets a reminder.
    func reschedule() async {
        let hold = BackgroundWork.shared.begin()
        defer { hold.end() }
        await catchUp()
        let now = nowMillis()
        let wanted: [(ReminderEntity, TaskEntity, ProjectEntity?)]
        if await notificationsAllowed(), store.notificationsOn, !store.pushCoversReminders {
            do {
                wanted = try await db.read { db -> [(ReminderEntity, TaskEntity, ProjectEntity?)] in
                    try db.reminders.upcoming(limit: Self.limit + 20).filter { $0.remindAt > now }.prefix(Self.limit).compactMap { reminder in
                        guard let task = try db.tasks.get(reminder.taskId) else { return nil }
                        return (reminder, task, try db.projects.get(task.projectId))
                    }
                }
            } catch {
                // Keep the existing pending notifications intact if reading the database fails.
                return
            }
        } else {
            wanted = []
        }
        let pending = await center.pendingNotificationRequests().filter { $0.identifier.hasPrefix(Self.prefix) }
        let desired = wanted.map { reminder, task, project in
            (reminder: reminder, id: Self.prefix + reminder.id + "@\(reminder.remindAt)", content: content(reminder, task, project))
        }
        let contents = Dictionary(desired.map { ($0.id, $0.content) }, uniquingKeysWith: { first, _ in first })
        // A waiting notification keeps what it was made with, so one for a task that has changed is made again.
        let current = pending.filter { request in contents[request.identifier].map { Self.same($0, request.content) } ?? false }
        let stale = Set(pending.map(\.identifier)).subtracting(current.map(\.identifier))
        center.removePendingNotificationRequests(withIdentifiers: Array(stale))
        let waiting = Set(current.map(\.identifier))
        var scheduled: [(id: String, at: Int64)] = []
        for item in desired {
            if !waiting.contains(item.id) {
                let delay = max(1, TimeInterval(item.reminder.remindAt - now) / 1000)
                let request = UNNotificationRequest(identifier: item.id, content: item.content, trigger: UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false))
                guard (try? await center.add(request)) != nil else { continue }
            }
            scheduled.append((item.reminder.id, item.reminder.remindAt))
        }
        // What iOS has been asked to show, so that catching up doesn't show it a second time.
        let marks = scheduled
        try? await db.write { db in
            try db.reminders.clearScheduled(except: marks.map(\.id), after: now)
            for mark in marks { try db.reminders.setScheduled(mark.id, at: mark.at) }
        }
    }

    private static func same(_ a: UNNotificationContent, _ b: UNNotificationContent) -> Bool {
        a.title == b.title && a.body == b.body && a.threadIdentifier == b.threadIdentifier && a.categoryIdentifier == b.categoryIdentifier
            && a.userInfo["dueDate"] as? String == b.userInfo["dueDate"] as? String
    }

    private func content(_ reminder: ReminderEntity, _ task: TaskEntity, _ project: ProjectEntity?) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = task.content
        if let project, !project.isInbox { content.body = project.name }
        content.sound = .default
        content.categoryIdentifier = project?.access.canEdit == false ? Self.readOnlyCategory : Self.category
        // One thread per task, so a task's reminders stack and can be cleared together.
        content.threadIdentifier = task.id
        var info = ["reminderId": reminder.id, "taskId": task.id]
        // The date the task was due, so a Complete button left on an old notification can tell it has moved on.
        if let due = task.dueDate { info["dueDate"] = due }
        content.userInfo = info
        return content
    }

    /// Reminders whose time came before iOS was ever asked to show them (set elsewhere, or arrived
    /// by sync after their time) show now; ones iOS already showed are marked seen, so the web's
    /// bell doesn't ring for them too.
    func catchUp() async {
        let now = nowMillis()
        let due = (try? await db.read { try $0.reminders.due(now: now) }) ?? []
        // Nothing can show yet. They stay unseen, so the web's bell still rings for them.
        guard !due.isEmpty, await notificationsAllowed() else { return }
        let delivered = Set(await center.deliveredNotifications().compactMap { $0.request.content.userInfo["reminderId"] as? String })
        let canDeliverLocally = store.notificationsOn && !store.pushCoversReminders
        for reminder in due {
            let alreadyShown = reminder.scheduledWithIOS || delivered.contains(reminder.id)
            // When notifications are off (or handled by push), don't claim unscheduled reminders or mark them seen on the server.
            guard alreadyShown || canDeliverLocally else { continue }
            guard (try? await db.write({ try $0.reminders.claim(reminder.id) })) == true else { continue }
            try? await notes.shown(reminder)
            // Scheduled ones went off by themselves, even if they've since left Notification Center;
            // the rest show now, unless it's long past.
            if alreadyShown { continue }
            if now - reminder.remindAt > 24 * 3_600_000 { continue }
            guard let (task, project) = try? await db.read({ db -> (TaskEntity, ProjectEntity?)? in
                guard let task = try db.tasks.get(reminder.taskId) else { return nil }
                return (task, try db.projects.get(task.projectId))
            }) else { continue }
            let request = UNNotificationRequest(identifier: "late-" + reminder.id, content: content(reminder, task, project), trigger: nil)
            try? await center.add(request)
        }
    }

    /// Clears these tasks' notifications, once they're completed, rescheduled or deleted elsewhere.
    func dismiss(taskIds: [String]) async {
        guard !taskIds.isEmpty else { return }
        await SharedData.clearDelivered(taskIds: taskIds, db: db)
        await reschedule()
    }

    // MARK: UNUserNotificationCenterDelegate

    // The completion-handler forms, not the async ones: this class isn't on the main actor, so the
    // async forms would hand iOS its completion on another thread, which kills the app in the background.

    /// A reminder that comes due while the app is open shows as a banner too, and counts as shown.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let reminderId = notification.request.content.userInfo["reminderId"] as? String
        let done = OnMain(completionHandler)
        Task {
            if let reminderId { await markShown(reminderId) }
            done.call([.banner, .list, .sound])
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let info = response.notification.request.content.userInfo
        let tapped = Tapped(
            action: response.actionIdentifier, taskId: info["taskId"] as? String,
            reminderId: info["reminderId"] as? String, dueDate: info["dueDate"] as? String
        )
        let done = OnMain<Void> { _ in completionHandler() }
        let hold = BackgroundWork.shared.begin()
        Task {
            await respond(to: tapped)
            hold.end()
            done.call(())
        }
    }

    /// What a notification's tap or button said, read out before the work goes to another thread.
    private struct Tapped: Sendable {
        let action: String
        let taskId: String?
        let reminderId: String?
        let dueDate: String?
    }

    private func respond(to tapped: Tapped) async {
        guard let sentTaskId = tapped.taskId else { return }
        // Scheduled before the server gave them their ids, a notification still has the phone's.
        let taskId = await currentId(sentTaskId)
        var reminderId = tapped.reminderId
        if let sent = reminderId { reminderId = await currentId(sent) }
        if let reminderId { await markShown(reminderId) }
        switch tapped.action {
        case Self.completeAction:
            // A notification left up after the task moved on must not complete its next date.
            if let task = try? await db.read({ try $0.tasks.get(taskId) }), !task.isCompleted, task.deletedAt == nil, task.dueDate == tapped.dueDate {
                _ = try? await writes.complete(task)
            }
            await dismiss(taskIds: [taskId])
        case Self.snoozeAction:
            let at = nowMillis() + Int64(Self.snoozeMinutes) * 60_000
            // A reminder's id changes when it reaches the server. Without it, a new one does the job.
            if let reminderId, let reminder = try? await db.read({ try $0.reminders.get(reminderId) }) {
                try? await notes.snooze(reminder, at: at)
            } else {
                try? await notes.addReminder(taskId: taskId, .at(at))
            }
            await reschedule()
        default:
            if let open = onOpen.value { await open(.task(taskId)) }
        }
    }

    private func currentId(_ id: String) async -> String {
        guard id.isLocalId else { return id }
        return (try? await db.read { try $0.renamedIds.serverId(id) }) ?? id
    }

    private func markShown(_ reminderId: String) async {
        guard let reminder = try? await db.read({ try $0.reminders.get(reminderId) }),
              (try? await db.write({ try $0.reminders.claim(reminderId) })) == true else { return }
        try? await notes.shown(reminder)
    }
}

/// A completion handler from iOS, called back on the main thread whichever thread the work ended on.
nonisolated final class OnMain<Value>: @unchecked Sendable {
    private let body: (Value) -> Void
    init(_ body: @escaping (Value) -> Void) { self.body = body }
    func call(_ value: Value) {
        nonisolated(unsafe) let value = value
        DispatchQueue.main.async { self.body(value) }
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
