import ConatusKit
import Foundation
import Synchronization
import UIKit

/// Builds the app's dependencies once, as Android's AppContainer. No DI framework: this is the only
/// place objects get wired. The widget and extensions build their own, over the same files.
nonisolated final class AppContainer: Sendable {
    private static let opened = Mutex<AppContainer?>(nil)

    /// The app's dependencies, or nil while the database won't open. The app then shows why and
    /// runs nothing (no sync, reminders or background work) rather than carrying on with an empty
    /// database, which would lose what's added and leave the sync's place wrong for the real one.
    static var shared: AppContainer? { try? open() }

    /// Opens the database and builds the dependencies the first time it works. Until then, each
    /// call tries again, so "Try again" can work once whatever stopped it has cleared.
    static func open() throws -> AppContainer {
        try opened.withLock { opened in
            if let opened { return opened }
            let container = try AppContainer(db: SharedData.openDatabase())
            opened = container
            return container
        }
    }

    let store: SettingsStore
    let db: ConatusDatabase
    let scheduler: SyncScheduler
    let session: SessionRepository
    let outbox: Outbox
    let sync: SyncRepository
    let writes: TaskWrites
    let lists: ListWrites
    let notes: NoteWrites
    let reminders: ReminderNotifications
    let attachments: Attachments

    private init(db: ConatusDatabase) {
        let store = SettingsStore(defaults: SharedData.defaults, secret: KeychainSecret())
        let apiFor: @Sendable (URL) -> ConatusAPI = { url in ConatusAPI(baseURL: url, token: { store.token() }) }
        let api: @Sendable () -> ConatusAPI? = { store.serverURL.flatMap(URL.init(string:)).map(apiFor) }
        let scheduler = SyncScheduler(store: store)
        let connected: @Sendable () -> Bool = { store.connected }
        let requestSync: @Sendable () -> Void = { scheduler.request() }
        let zone: @Sendable () -> TimeZone = { zoneOf(store.timezone) }
        let notes = NoteWrites(db: db, connected: connected, requestSync: requestSync, zone: zone)
        // The notifications need the writes to complete tasks, and the writes need them to clear what a change made stale.
        let dismiss = MutexBox<(@Sendable ([String]) async -> Void)?>(nil)
        let writes = TaskWrites(
            db: db, connected: connected, today: { store.today() }, requestSync: requestSync, dateFormat: { store.datePrefs.format },
            dismissReminders: { ids in await dismiss.value?(ids) },
            // Reminders at a time go by the phone's clock, those before the date by the account's time zone.
            zone: zone, remind: { task, pick in try await notes.addReminder(taskId: task.id, pick) }
        )
        let outbox = Outbox(db: db)
        let reminders = ReminderNotifications(db: db, store: store, notes: notes, writes: writes)
        dismiss.value = { ids in await reminders.dismiss(taskIds: ids) }
        let gate = SyncGate()
        // Opened files are only copies of the server's, so they go where iOS may clear them.
        let attachments = Attachments(folder: URL.cachesDirectory.appending(path: "attachments"), api: api)
        let session = SessionRepository(
            store: store, db: db, deviceName: Self.currentDeviceName(), apiFor: apiFor, gate: gate,
            afterSignOut: {
                reminders.clearAll()
                attachments.clear()
            }
        )
        let endedHere: @Sendable (String) async -> Void = { reason in
            let unsent = (try? await db.read { try $0.changes.count() }) ?? 0
            await session.signOutDuringSync(notice: signedOutNotice(reason, unsent: unsent))
        }
        let sync = SyncRepository(
            db: db, outbox: outbox, store: store, api: api, gate: gate,
            dismissReminders: { ids in await reminders.dismiss(taskIds: ids) },
            afterSync: { await reminders.reschedule() },
            onTokenLost: { await endedHere("This device's sign-in was lost.") },
            onRevoked: { await endedHere("This device's sign-in was revoked on the server.") }
        )
        scheduler.attach { await sync.sync() }

        self.store = store
        self.db = db
        self.scheduler = scheduler
        self.notes = notes
        self.writes = writes
        self.outbox = outbox
        self.reminders = reminders
        self.attachments = attachments
        self.session = session
        self.sync = sync
        lists = ListWrites(db: db, connected: connected, requestSync: requestSync)
    }

    private static func currentDeviceName() -> String {
        if Thread.isMainThread {
            return MainActor.assumeIsolated { UIDevice.current.name }
        }
        return "iOS Device"
    }

    var api: ConatusAPI? {
        store.serverURL.flatMap(URL.init(string:)).map { [store] url in ConatusAPI(baseURL: url, token: { store.token() }) }
    }

    func discard(_ change: PendingChange) async throws {
        guard let api else { return }
        try await outbox.discard(change, api: api)
    }

    func keepMine(_ conflict: Conflict) async throws {
        try await outbox.keepMine(conflict)
        scheduler.request()
    }

    func keepTheirs(_ conflict: Conflict) async throws {
        try await outbox.keepTheirs(conflict)
        scheduler.request()
    }

    func retry(_ change: PendingChange) async throws {
        try await outbox.retry(change)
        scheduler.request(after: 0)
    }

    /// An account setting, so it goes to the server straight away rather than through the queue. Nil when it worked.
    func setEmailReminders(_ on: Bool) async -> String? {
        guard let api else { return "Not signed in." }
        do {
            let body: JSONObject = ["emailReminders": .bool(on)]
            try await api.updateSettings(body: body.text)
            store.setEmailReminders(on)
            return nil
        } catch {
            return apiProblem(from: error).message
        }
    }
}
