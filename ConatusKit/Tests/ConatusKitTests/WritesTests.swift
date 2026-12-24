import Foundation
import Synchronization
import Testing
@testable import ConatusKit

/// The write paths against an in-memory database, as the app uses them offline and signed in.
/// A value closures can share and change.
final class Box<T: Sendable>: Sendable {
    private let value: Mutex<T>
    init(_ value: T) { self.value = Mutex(value) }
    func withLock<R: Sendable>(_ body: (inout sending T) -> sending R) -> R { value.withLock(body) }
}

@Suite final class WritesTests {
    let db: ConatusDatabase
    let connected: Box<Bool>
    let syncs: Box<Int>
    let writes: TaskWrites
    let lists: ListWrites
    let notes: NoteWrites
    private let today = LocalDate(iso: "2026-07-14")!

    init() throws {
        let db = try ConatusDatabase.inMemory()
        let connected = Box(false)
        let syncs = Box(0)
        self.db = db
        self.connected = connected
        self.syncs = syncs
        let isConnected: @Sendable () -> Bool = { connected.withLock { $0 } }
        let requestSync: @Sendable () -> Void = { syncs.withLock { $0 += 1 } }
        let today = self.today
        let zone: @Sendable () -> TimeZone = { TimeZone(identifier: "UTC")! }
        let notes = NoteWrites(db: db, connected: isConnected, requestSync: requestSync, zone: zone)
        self.notes = notes
        writes = TaskWrites(
            db: db, connected: isConnected, today: { today }, requestSync: requestSync, reminderZone: zone, zone: zone,
            remind: { task, pick in try await notes.addReminder(taskId: task.id, pick) }
        )
        lists = ListWrites(db: db, connected: isConnected, requestSync: requestSync)
    }

    private func queue() async throws -> [PendingChange] { try await db.read { try $0.changes.all() } }
    private func task(_ id: String) async throws -> TaskEntity? { try await db.read { try $0.tasks.get(id) } }

    @Test func withoutAServerWritesStayOnThePhoneAndNothingIsQueued() async throws {
        let task = try await writes.quickAdd("Buy milk tomorrow p1")
        #expect(task.id.isLocalId)
        #expect(task.content == "Buy milk")
        #expect(task.dueDate == "2026-07-15")
        #expect(task.priority == 1)
        let inbox = try #require(try await db.read { try $0.projects.inbox() })
        #expect(task.projectId == inbox.id)
        _ = try await writes.complete(task)
        #expect(try await self.task(task.id)?.isCompleted == true)
        #expect(try await queue().isEmpty)
        #expect(syncs.withLock { $0 } == 0)
    }

    @Test func signedInWritesQueueExactBodiesAndAskForASync() async throws {
        connected.withLock { $0 = true }
        _ = try await lists.createLabel(name: "errand", color: "blue")
        let task = try await writes.quickAdd("Call mom @errand at 5pm")
        let changes = try await queue().filter { $0.taskId == task.id }
        #expect(changes.map(\.kind) == [.create, .setLabels])
        #expect(changes[0].body == #"{"projectId":"local:inbox","content":"Call mom","priority":4,"dueDate":"2026-07-14","dueTime":"17:00"}"#)
        #expect(changes[0].idempotencyKey != nil)
        #expect(changes[1].base == #"{"labelIds":[]}"#)
        #expect(syncs.withLock { $0 } >= 2)
    }

    @Test func aRepeatingTaskMovesOnInsteadOfCompleting() async throws {
        connected.withLock { $0 = true }
        let task = try await writes.quickAdd("Water plants every day")
        let completion = try await writes.complete(task)
        let moved = try #require(try await self.task(task.id))
        #expect(!moved.isCompleted)
        #expect(moved.dueDate == "2026-07-15")
        let complete = try #require(try await queue().last)
        #expect(complete.kind == .complete)
        #expect(complete.body == #"{"completed":true,"occurrence":"2026-07-14"}"#)
        #expect(complete.base == #"{"completed":false,"dueDate":"2026-07-14"}"#)
        // Undo takes the queued completion back and restores the date.
        try await writes.undo(completion)
        #expect(try await self.task(task.id)?.dueDate == "2026-07-14")
        #expect(try await queue().contains { $0.kind == .complete } == false)
    }

    @Test func completingATaskCompletesItsSubTasksAndReopeningBringsThemBack() async throws {
        let parent = try await writes.quickAdd("Trip")
        let child = try await writes.quickAdd("Pack", projectId: parent.projectId, parentId: parent.id)
        #expect(child.parentId == parent.id)
        let completion = try await writes.complete(parent)
        #expect(completion.cascaded.map(\.id) == [child.id])
        #expect(try await task(child.id)?.isCompleted == true)
        try await writes.reopen(try #require(try await task(parent.id)))
        #expect(try await task(child.id)?.isCompleted == false)
    }

    @Test func deletingAndUndoingATaskMadeOfflineLeavesNoTrace() async throws {
        connected.withLock { $0 = true }
        let task = try await writes.quickAdd("Draft")
        let deletion = try await writes.delete(task)
        #expect(try await self.task(task.id)?.deletedAt != nil)
        // Never sent, so the delete needs no change of its own and its create is dropped.
        #expect(try await queue().filter { $0.taskId == task.id }.isEmpty)
        try await writes.undo(deletion)
        #expect(try await self.task(task.id)?.deletedAt == nil)
        #expect(try await queue().filter { $0.taskId == task.id }.map(\.kind) == [.create])
    }

    @Test func quickAddGoesToTheProjectItNames() async throws {
        let work = try await lists.createProject(name: "Work", color: "blue", icon: nil, parentId: nil)
        let task = try await writes.quickAdd("Ship it #work")
        #expect(task.projectId == work.id)
        #expect(task.content == "Ship it")
    }

    @Test func remindMeAddsAReminder() async throws {
        let task = try await writes.quickAdd("Remind me tomorrow at 9am to call mom")
        #expect(task.content == "call mom")
        let reminders = try await db.read { try $0.reminders.forTask(task.id) }
        #expect(reminders.map(\.remindAt) == [localTimeToMillis("2026-07-15T09:00", zone: TimeZone(identifier: "UTC")!)!])
    }

    @Test func tasksGoAtTheEndInOrder() async throws {
        let first = try await writes.quickAdd("One")
        let second = try await writes.quickAdd("Two")
        #expect(first.order == "a0")
        #expect(second.order == "a1")
    }

    @Test func deletingALabelTakesItOffItsTasks() async throws {
        let label = try await lists.createLabel(name: "later", color: "gray")
        let task = try await writes.quickAdd("Read @later")
        #expect(task.labelIds == [label.id])
        try await lists.deleteLabel(label)
        #expect(try await self.task(task.id)?.labelIds == [])
    }

    @Test func keepingTheirsDropsTheConflictingFieldsFromTheQueue() async throws {
        connected.withLock { $0 = true }
        let original = TaskEntity(id: "server-task", projectId: "p", content: "Pay rent", dueDate: "2026-10-26", order: "a0")
        try await db.write { try $0.tasks.upsert([original]) }
        try await writes.update(original, TaskEdit(content: "Pay the rent", dueDate: .init("2026-10-27")))
        try await db.write { try $0.conflicts.upsert(Conflict(taskId: "server-task", theirs: #"{"dueDate":"2026-11-02"}"#)) }
        try await Outbox(db: db).keepTheirs(Conflict(taskId: "server-task", theirs: #"{"dueDate":"2026-11-02"}"#))
        let change = try #require(try await queue().first)
        #expect(change.body == #"{"content":"Pay the rent"}"#)
        #expect(try await task("server-task")?.dueDate == "2026-11-02")
        #expect(try await db.read { try $0.conflicts.all() }.isEmpty)
    }

    @Test func claimingAReminderSucceedsOnce() async throws {
        let task = try await writes.quickAdd("x")
        try await notes.addReminder(taskId: task.id, .at(1000))
        let reminder = try #require(try await db.read { try $0.reminders.forTask(task.id) }.first)
        let first = try await db.write { try $0.reminders.claim(reminder.id) }
        let second = try await db.write { try $0.reminders.claim(reminder.id) }
        #expect(first)
        #expect(!second)
    }

    /// A repeating task with a done sub-task and a task waiting for it, as the server has them.
    private func routine() async throws -> TaskEntity {
        let routine = TaskEntity(id: "r", projectId: "p", content: "Clean", dueDate: "2026-07-14", recurrence: "every day", order: "a0")
        let done = TaskEntity(id: "sub", projectId: "p", parentId: "r", content: "Floor", order: "a0").with { $0.isCompleted = true; $0.completedAt = "2026-07-13T10:00:00.000Z" }
        let held = TaskEntity(id: "held", projectId: "p", content: "Party", order: "a1").with { $0.blockedBy = ["r"] }
        try await db.write { try $0.tasks.upsert([routine, done, held]) }
        return routine
    }

    @Test func movingOnReopensTheChecklistAndLetsGoOfWhatWaitedAndUndoPutsBothBack() async throws {
        connected.withLock { $0 = true }
        let completion = try await writes.complete(try await routine())
        #expect(try await task("r")?.dueDate == "2026-07-15")
        #expect(try await task("sub")?.isCompleted == false)
        #expect(try await task("held")?.blockedBy == [])
        try await writes.undo(completion)
        #expect(try await task("r")?.dueDate == "2026-07-14")
        #expect(try await task("sub")?.completedAt == "2026-07-13T10:00:00.000Z")
        #expect(try await task("held")?.blockedBy == ["r"])
        #expect(try await queue().isEmpty)
    }

    @Test func undoingACompletionThatMayHaveReachedTheServerSendsItsOpposite() async throws {
        connected.withLock { $0 = true }
        let completion = try await writes.complete(try await routine())
        let seq = try #require(completion.seq)
        try await db.write { try $0.changes.setAttempted(seq) }
        try await writes.undo(completion)
        #expect(try await task("r")?.dueDate == "2026-07-14")
        #expect(try await queue().map { "\($0.taskId) \($0.body)" } == [
            #"r {"completed":true,"occurrence":"2026-07-14"}"#, #"r {"dueDate":"2026-07-14"}"#, #"sub {"completed":true}"#, #"held {"blockedBy":["r"]}"#,
        ])
    }

    @Test func aRepeatPastItsEndIsDoneForGood() async throws {
        let task = try await routine()
        try await writes.update(task, TaskEdit(recurrenceEndDate: .init("2026-07-14")))
        try await writes.complete(try #require(try await self.task("r")))
        #expect(try await self.task("r")?.isCompleted == true)
        #expect(try await self.task("held")?.blockedBy == ["r"])
    }

    @Test func aReminderBeforeTheDateMovesWithIt() async throws {
        connected.withLock { $0 = true }
        let task = try await writes.quickAdd("Call mom 20.07.2030 at 5pm remind me 10 minutes before")
        func at() async throws -> [String] { try await db.read { try $0.reminders.forTask(task.id) }.map { instantString(millis: $0.remindAt) } }
        #expect(try await at() == ["2030-07-20T16:50:00.000Z"])
        #expect(try await queue().last?.body == #"{"taskId":"\#(task.id)","offsetMinutes":10}"#)
        try await writes.update(task, TaskEdit(dueDate: .init("2030-07-21")))
        #expect(try await at() == ["2030-07-21T16:50:00.000Z"])
    }

    @Test func aViewersProjectIsLeftOutOfQuickAdd() async throws {
        var shared = ProjectEntity(id: "team", name: "Team")
        shared.role = "viewer"
        let project = shared
        try await db.write { try $0.projects.upsert([project]) }
        let task = try await writes.quickAdd("Ship it #team")
        #expect(task.projectId != "team")
        #expect(task.content == "Ship it #team")
    }

    @Test func blockersMadeOnThePhoneTakeTheServersIdsAndGoOutAfterEveryCreate() async throws {
        let first = try await writes.quickAdd("One")
        let second = try await writes.quickAdd("Two")
        try await writes.update(first, TaskEdit(blockedBy: [second.id]))
        connected.withLock { $0 = true }
        try await writes.upload()
        #expect(try await queue().filter { !$0.taskId.contains("inbox") }.map(\.kind) == [.create, .create, .update])
    }

    @Test func filtersFollowTheListsRules() async throws {
        connected.withLock { $0 = true }
        try await lists.createFilter(name: "Quick", query: "p1")
        let filter = try #require(try await db.read { try $0.filters.all() }.first)
        try await lists.editFilter(filter, name: "Quick wins", query: "p1")
        #expect(try await queue().map(\.body) == [#"{"name":"Quick","query":"p1"}"#, #"{"name":"Quick wins"}"#])
        try await writes.quickAdd("Now p1")
        try await writes.quickAdd("Later")
        let state = try await db.read { try ListState.fetch($0, filterId: filter.id, today: LocalDate(iso: "2026-07-14")!) }
        #expect(state.title == "Quick wins")
        #expect(state.groups.flatMap(\.rows).map(\.row.title) == ["Now"])
    }
}
