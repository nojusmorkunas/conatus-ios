import ConatusKit
import Foundation
import UIKit

/// Builds the app's dependencies once, as Android's AppContainer. No DI framework: this is the only
/// place objects get wired. The widget and extensions build their own, over the same files.
nonisolated final class AppContainer: Sendable {
    static let shared = AppContainer()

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

    private init() {
        let store = SettingsStore(defaults: SharedData.defaults, secret: KeychainSecret())
        let db = SharedData.openDatabase()
        let apiFor: @Sendable (URL) -> ConatusAPI = { url in ConatusAPI(baseURL: url, token: { store.token() }) }
        let api: @Sendable () -> ConatusAPI? = { store.serverURL.flatMap(URL.init(string:)).map(apiFor) }
        let scheduler = SyncScheduler(store: store)
        let connected: @Sendable () -> Bool = { store.connected }
        let requestSync: @Sendable () -> Void = { scheduler.request() }
        let notes = NoteWrites(db: db, connected: connected, requestSync: requestSync)
        // The notifications need the writes to complete tasks, and the writes need them to clear what a change made stale.
        let dismiss = MutexBox<(@Sendable ([String]) async -> Void)?>(nil)
        let writes = TaskWrites(
            db: db, connected: connected, today: { store.today() }, requestSync: requestSync,
            dismissReminders: { ids in await dismiss.value?(ids) },
            // Reminders go by the phone's clock, whatever the account's time zone.
            remind: { task, at in
                if let millis = localTimeToMillis(at, zone: .current) { try await notes.addReminder(taskId: task.id, at: millis) }
            }
        )
        let outbox = Outbox(db: db)
        let reminders = ReminderNotifications(db: db, store: store, notes: notes, writes: writes)
        dismiss.value = { ids in await reminders.dismiss(taskIds: ids) }
        let gate = SyncGate()
        let session = SessionRepository(
            store: store, db: db, deviceName: UIDevice.current.name, apiFor: apiFor, gate: gate,
            afterSignIn: { scheduler.request(after: 0) },
            afterSignOut: { reminders.clearAll() }
        )
        let endedHere: @Sendable (String) async -> Void = { reason in
            let unsent = (try? await db.read { try $0.changes.count() }) ?? 0
            await session.signOutDuringSync(notice: signedOutNotice(reason, unsent: unsent))
        }
        let sync = SyncRepository(
            db: db, outbox: outbox, store: store, api: api, gate: gate,
            dismissReminders: { ids in await reminders.dismiss(taskIds: ids) },
            afterSync: { await reminders.reschedule() },
            onTokenLost: { await endedHere("This iPhone's sign-in was lost.") },
            onRevoked: { await endedHere("This iPhone's sign-in was revoked on the server.") }
        )
        scheduler.attach { await sync.sync() }

        self.store = store
        self.db = db
        self.scheduler = scheduler
        self.notes = notes
        self.writes = writes
        self.outbox = outbox
        self.reminders = reminders
        self.session = session
        self.sync = sync
        lists = ListWrites(db: db, connected: connected, requestSync: requestSync)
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
