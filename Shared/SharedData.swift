import ConatusKit
import Foundation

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
        TaskWrites(db: db, connected: { store.connected }, today: { store.today() }, requestSync: {}) { task, at in
            if let millis = localTimeToMillis(at, zone: store.zone) {
                try await NoteWrites(db: db, connected: { store.connected }, requestSync: {}).addReminder(taskId: task.id, at: millis)
            }
        }
    }
}
