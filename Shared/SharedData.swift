import ConatusKit
import Foundation
import UserNotifications

/// Where the app, the widget and the extensions keep their shared database and settings: the App
/// Group's container, or the app's own folders when the group isn't available (an unsigned build).
nonisolated enum SharedData {
    static let appGroup = "group.com.useconatus.app"

    static var folder: URL {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    static var defaults: UserDefaults { UserDefaults(suiteName: appGroup) ?? .standard }

    static var databaseURL: URL { folder.appendingPathComponent("conatus.sqlite") }

    static func openDatabase() -> ConatusDatabase {
        do {
            return try ConatusDatabase.open(at: databaseURL)
        } catch {
            // A database that can't open is a broken install; a fresh in-memory one keeps things usable.
            return try! ConatusDatabase.inMemory()
        }
    }

    /// Settings for an extension, which reads the account but never needs the token.
    static func store() -> SettingsStore { SettingsStore(defaults: defaults, secret: KeychainSecret()) }

    /// Task writes for an extension: the database and the queue, with the sync left to the app.
    static func writes(db: ConatusDatabase, store: SettingsStore) -> TaskWrites {
        TaskWrites(
            db: db, connected: { store.connected }, today: { store.today() }, requestSync: {},
            dismissReminders: { ids in await clearNotifications(taskIds: ids, db: db) },
            // Reminders go by the phone's clock, whatever the account's time zone.
            remind: { task, at in
                if let millis = localTimeToMillis(at, zone: .current) {
                    try await NoteWrites(db: db, connected: { store.connected }, requestSync: {}).addReminder(taskId: task.id, at: millis)
                }
            }
        )
    }

    /// Takes these tasks' notifications out of Notification Center. A notification names its task
    /// by the id it had when it was scheduled, so the ids a task had before reaching the server count too.
    static func clearDelivered(taskIds: [String], db: ConatusDatabase) async {
        let earlier = (try? await db.read { try $0.renamedIds.localIds(of: taskIds) }) ?? []
        let ids = Set(taskIds + earlier)
        let center = UNUserNotificationCenter.current()
        let delivered = await center.deliveredNotifications().filter { ids.contains($0.request.content.threadIdentifier) }.map(\.request.identifier)
        center.removeDeliveredNotifications(withIdentifiers: delivered)
    }

    /// For an extension, which can't rebuild the reminder schedule as the app does: also cancels
    /// what's waiting to ring for tasks that are now closed. A repeating task that moved on keeps its reminders.
    private static func clearNotifications(taskIds: [String], db: ConatusDatabase) async {
        await clearDelivered(taskIds: taskIds, db: db)
        let closed = Set((try? await db.read { db in
            try db.tasks.byIds(taskIds).filter { $0.isCompleted || $0.deletedAt != nil }.map(\.id)
        }) ?? [])
        let center = UNUserNotificationCenter.current()
        let waiting = await center.pendingNotificationRequests().filter { closed.contains($0.content.threadIdentifier) }.map(\.identifier)
        center.removePendingNotificationRequests(withIdentifiers: waiting)
    }
}
