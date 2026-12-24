import Foundation
import Testing
@testable import ConatusKit

/// Signs in to a real Conatus server and round-trips changes through the whole sync engine. Runs
/// only when CONATUS_TEST_SERVER is set, against a server seeded with `npm run db:seed`:
///
///     CONATUS_TEST_SERVER=http://localhost:3000 swift test --filter ServerIntegration
///
/// It creates tasks in the seeded account's Inbox and leaves them in Trash.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["CONATUS_TEST_SERVER"] != nil))
final class ServerIntegrationTests {
    let server = ProcessInfo.processInfo.environment["CONATUS_TEST_SERVER"] ?? ""
    let username = ProcessInfo.processInfo.environment["CONATUS_TEST_USERNAME"] ?? "admin"
    let password = ProcessInfo.processInfo.environment["CONATUS_TEST_PASSWORD"] ?? "admin12345"

    let db: ConatusDatabase
    let store: SettingsStore
    let session: SessionRepository
    let outbox: Outbox
    let sync: SyncRepository
    let writes: TaskWrites
    let notes: NoteWrites
    let lists: ListWrites

    init() throws {
        let db = try ConatusDatabase.inMemory()
        let store = SettingsStore(defaults: UserDefaults(suiteName: "conatus-tests-\(UUID().uuidString)")!, secret: MemorySecret())
        let apiFor: @Sendable (URL) -> ConatusAPI = { url in ConatusAPI(baseURL: url, token: { store.token() }) }
        let api: @Sendable () -> ConatusAPI? = { store.serverURL.flatMap(URL.init(string:)).map(apiFor) }
        self.db = db
        self.store = store
        session = SessionRepository(store: store, db: db, deviceName: "Conatus iOS tests", apiFor: apiFor)
        outbox = Outbox(db: db)
        sync = SyncRepository(db: db, outbox: outbox, store: store, api: api, onRevoked: {})
        let connected: @Sendable () -> Bool = { store.connected }
        let zone: @Sendable () -> TimeZone = { store.zone }
        writes = TaskWrites(db: db, connected: connected, today: { store.today() }, requestSync: {}, zone: zone)
        notes = NoteWrites(db: db, connected: connected, requestSync: {}, zone: zone)
        lists = ListWrites(db: db, connected: connected, requestSync: {})
    }

    private var api: ConatusAPI { ConatusAPI(baseURL: URL(string: store.serverURL!)!, token: { [store] in store.token() }) }

    private func signIn() async throws {
        #expect(await session.chooseServer(server) == nil)
        #expect(await session.signInWithPassword(username: username, password: password) == nil)
        #expect(store.session.isSignedIn)
        #expect(await sync.sync() == nil)
    }

    private func local(_ id: String) async throws -> TaskEntity? { try await db.read { try $0.tasks.get(id) } }

    /// The task's server id once its create went through.
    private func serverId(_ task: TaskEntity) -> String { outbox.renamedTo(task.id) ?? task.id }

    @Test func rejectsAWrongPasswordInWords() async throws {
        #expect(await session.chooseServer(server) == nil)
        #expect(await session.signInWithPassword(username: username, password: "wrong-password") == "That username and password don't match.")
    }

    @Test func firstSyncBringsTheAccountsData() async throws {
        try await signIn()
        let (projects, tasks) = try await db.read { (try $0.projects.all(), try $0.tasks.all()) }
        #expect(projects.contains { $0.isInbox })
        #expect(!tasks.isEmpty)
        #expect(store.lastSyncAt != nil)
        #expect(store.tasksUpdatedSince != nil)
    }

    @Test func createEditCompleteAndDeleteRoundTrip() async throws {
        try await signIn()
        let added = try await writes.quickAdd("iOS round trip \(UUID().uuidString.prefix(6)) tomorrow p2")
        #expect(await sync.sync() == nil)
        let id = serverId(added)
        #expect(!id.isLocalId)
        var remote = try await api.task(id)
        #expect(remote.content == added.content)
        #expect(remote.priority == 2)
        #expect(remote.dueDate == added.dueDate)

        let current = try #require(try await local(id))
        try await writes.update(current, TaskEdit(content: current.content + " (edited)", priority: 1))
        #expect(await sync.sync() == nil)
        remote = try await api.task(id)
        #expect(remote.content.hasSuffix("(edited)"))
        #expect(remote.priority == 1)

        _ = try await writes.complete(try #require(try await local(id)))
        #expect(await sync.sync() == nil)
        #expect(try await api.task(id).isCompleted)

        try await writes.reopen(try #require(try await local(id)))
        #expect(await sync.sync() == nil)
        #expect(try await api.task(id).isCompleted == false)

        _ = try await writes.delete(try #require(try await local(id)))
        #expect(await sync.sync() == nil)
        #expect(try await db.read { try $0.changes.count() } == 0)
        #expect(try await local(id)?.deletedAt != nil)
    }

    @Test func aConflictWaitsForTheUserAndKeepMineWins() async throws {
        try await signIn()
        let added = try await writes.quickAdd("iOS conflict \(UUID().uuidString.prefix(6)) today")
        #expect(await sync.sync() == nil)
        let id = serverId(added)

        // The phone moves it to one date while the web moves it to another.
        try await writes.update(try #require(try await local(id)), TaskEdit(dueDate: .init("2030-01-02")))
        try await api.updateTask(id, body: #"{"dueDate":"2030-03-04"}"#)

        #expect(await sync.sync() == nil)
        let conflict = try #require(try await db.read { try $0.conflicts.all() }.first { $0.taskId == id })
        #expect(conflict.theirs == #"{"dueDate":"2030-03-04"}"#)
        // The phone's version shows meanwhile, and nothing for the task goes out.
        #expect(try await local(id)?.dueDate == "2030-01-02")
        #expect(try await api.task(id).dueDate == "2030-03-04")

        try await outbox.keepMine(conflict)
        #expect(await sync.sync() == nil)
        #expect(try await api.task(id).dueDate == "2030-01-02")
        #expect(try await db.read { try $0.conflicts.all() }.isEmpty)

        _ = try await writes.delete(try #require(try await local(id)))
        _ = await sync.sync()
    }

    @Test func commentsAndRemindersGoToTheServer() async throws {
        try await signIn()
        let added = try await writes.quickAdd("iOS notes \(UUID().uuidString.prefix(6))")
        #expect(await sync.sync() == nil)
        let id = serverId(added)
        try await notes.addComment(taskId: id, projectId: nil, content: "From the iPhone", userId: store.userId)
        let at = nowMillis() + 86_400_000
        try await notes.addReminder(taskId: id, .at(at))
        #expect(await sync.sync() == nil)
        #expect(try await api.comments(taskId: id).map(\.content) == ["From the iPhone"])
        #expect(try await api.reminders(taskId: id).count == 1)

        // Fetching the task's notes again keeps them, with the server's ids.
        await sync.refreshNotes(taskId: id)
        let comments = try await db.read { try $0.comments.forTask(id) }
        #expect(comments.count == 1)
        #expect(comments.allSatisfy { !$0.id.isLocalId })

        _ = try await writes.delete(try #require(try await local(id)))
        _ = await sync.sync()
    }

    @Test func blockersRepeatsAndRemindersBeforeTheDateMatchTheServer() async throws {
        try await signIn()
        let name = "iOS repeat \(UUID().uuidString.prefix(6))"
        let repeating = try await writes.quickAdd("\(name) every day at 23:00")
        let held = try await writes.quickAdd("\(name) waits")
        try await writes.update(held, TaskEdit(blockedBy: [repeating.id]))
        try await writes.update(repeating, TaskEdit(recurrenceEndDate: .init("2035-01-01")))
        try await notes.addReminder(taskId: repeating.id, .before(10))
        #expect(await sync.sync() == nil)
        let id = serverId(repeating), heldId = serverId(held)
        #expect(try await api.task(heldId).blockedBy == [id])
        #expect(try await api.task(id).recurrenceEndDate == "2035-01-01")
        #expect(try await local(heldId)?.blockedBy == [id])

        // It moves on in both places alike, lets go of what waited, and its reminder follows.
        let task = try #require(try await local(id))
        let completion = try await writes.complete(task)
        let moved = try #require(try await local(id))
        #expect(await sync.sync() == nil)
        #expect(try await api.task(id).dueDate == moved.dueDate)
        #expect(moved.dueDate != task.dueDate)
        #expect(try await api.task(heldId).blockedBy == [])
        // The server's copy from before the completion didn't come over the phone's.
        #expect(try await local(heldId)?.blockedBy == [])
        let reminder = try #require(try await db.read { try $0.reminders.forTask(id) }.first)
        let remote = try #require(try await api.reminders(taskId: id).first)
        #expect(remote.offsetMinutes == 10)
        #expect(instantToMillis(remote.remindAt) == reminder.remindAt)

        // Undone after it went out, both are back.
        try await writes.undo(completion)
        #expect(await sync.sync() == nil)
        #expect(try await api.task(id).dueDate == task.dueDate)
        #expect(try await api.task(heldId).blockedBy == [id])
        #expect(try await db.read { try $0.changes.count() } == 0)
        for task in [id, heldId] { _ = try await writes.delete(try #require(try await local(task))) }
        #expect(await sync.sync() == nil)
    }

    @Test func filtersAndFilesRoundTrip() async throws {
        try await signIn()
        let name = "iOS filter \(UUID().uuidString.prefix(6))"
        try await lists.createFilter(name: name, query: "p1 & today")
        #expect(await sync.sync() == nil)
        let filter = try #require(try await db.read { try $0.filters.all() }.first { $0.name == name })
        #expect(!filter.id.isLocalId)
        try await lists.editFilter(filter, name: name, query: "p1")
        #expect(await sync.sync() == nil)
        #expect(try await api.filters().first { $0.id == filter.id }?.query == "p1")
        try await lists.deleteFilter(filter)
        #expect(await sync.sync() == nil)
        #expect(try await api.filters().contains { $0.id == filter.id } == false)

        let added = try await writes.quickAdd(name)
        #expect(await sync.sync() == nil)
        let api = self.api
        let attachments = Attachments(folder: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)) { api }
        let file = try #require(try await attachments.add(taskId: serverId(added), name: "Plan “ä”.txt", contentType: "text/plain", data: Data("Buy paint".utf8)))
        #expect(try await attachments.list(taskId: serverId(added)) == [file])
        #expect(file.filename == "Plan “ä”.txt")
        #expect(try String(contentsOf: try #require(try await attachments.open(file)), encoding: .utf8) == "Buy paint")
        try await attachments.delete(file)
        #expect(try await attachments.list(taskId: serverId(added)) == [])
        attachments.clear()
        _ = try await writes.delete(try #require(try await local(serverId(added))))
        #expect(await sync.sync() == nil)
    }

    @Test func tasksMadeBeforeSigningInCanJoinTheAccount() async throws {
        try await session.useLocally()
        let offline = try await writes.quickAdd("iOS offline \(UUID().uuidString.prefix(6))")
        #expect(offline.projectId == "local:inbox")
        try await signIn()
        // The phone's Inbox became the account's, so the task now sits in it, still unsent.
        let unsent = try await db.read { try $0.tasks.unsent() }
        #expect(unsent.map(\.id) == [offline.id])
        try await writes.upload()
        #expect(await sync.sync() == nil)
        let id = serverId(offline)
        #expect(!id.isLocalId)
        #expect(try await api.task(id).content == offline.content)
        _ = try await writes.delete(try #require(try await local(id)))
        _ = await sync.sync()
    }

    @Test func signingOutRevokesTheToken() async throws {
        try await signIn()
        let token = try #require(store.token())
        let url = URL(string: store.serverURL!)!
        await session.signOut()
        #expect(store.token() == nil)
        guard case let .signedOut(_, notice) = store.session else {
            Issue.record("not signed out")
            return
        }
        #expect(notice == nil)
        #expect(try await db.read { try $0.tasks.all() }.isEmpty)
        // The old token no longer works.
        await #expect(throws: HTTPError.self) { try await ConatusAPI(baseURL: url, token: { token }).context() }
    }
}
