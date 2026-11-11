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
        let notes = NoteWrites(db: db, connected: isConnected, requestSync: requestSync)
        self.notes = notes
        writes = TaskWrites(db: db, connected: isConnected, today: { today }, requestSync: requestSync, remind: { task, at in
            if let millis = localTimeToMillis(at, zone: TimeZone(identifier: "UTC")!) { try await notes.addReminder(taskId: task.id, at: millis) }
        })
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
        #expect(completion.cascaded == [child.id])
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
        try await notes.addReminder(taskId: task.id, at: 1000)
        let reminder = try #require(try await db.read { try $0.reminders.forTask(task.id) }.first)
        let first = try await db.write { try $0.reminders.claim(reminder.id) }
        let second = try await db.write { try $0.reminders.claim(reminder.id) }
        #expect(first)
        #expect(!second)
    }
}
