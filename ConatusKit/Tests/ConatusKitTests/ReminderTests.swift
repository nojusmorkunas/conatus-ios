import Foundation
import Testing
@testable import ConatusKit

@Suite struct ReminderScheduleTests {
    @Test func aReminderCountsAsScheduledOnlyAtTheTimeIOSWasAskedFor() {
        #expect(ReminderEntity(id: "r", taskId: "t", remindAt: 100, scheduledFor: 100).scheduledWithIOS)
        // Moved since: iOS has nothing for the new time.
        #expect(!ReminderEntity(id: "r", taskId: "t", remindAt: 200, scheduledFor: 100).scheduledWithIOS)
        #expect(!ReminderEntity(id: "r", taskId: "t", remindAt: 100).scheduledWithIOS)
    }

    @Test func theMarkSurvivesARoundTripAndTheMigration() async throws {
        let db = try ConatusDatabase.inMemory()
        try await db.write { db in
            try db.reminders.upsert([ReminderEntity(id: "r", taskId: "t", remindAt: 100)])
            try db.reminders.setScheduled("r", at: 100)
        }
        let stored = try await db.read { try $0.reminders.get("r") }
        #expect(stored?.scheduledFor == 100)
        #expect(stored?.scheduledWithIOS == true)
    }

    @Test func clearingForgetsOnlyRemindersStillToComeThatIOSNoLongerHas() async throws {
        let db = try ConatusDatabase.inMemory()
        try await db.write { db in
            try db.reminders.upsert([
                ReminderEntity(id: "rang", taskId: "t", remindAt: 50, scheduledFor: 50),
                ReminderEntity(id: "kept", taskId: "t", remindAt: 200, scheduledFor: 200),
                ReminderEntity(id: "dropped", taskId: "t", remindAt: 300, scheduledFor: 300),
            ])
            try db.reminders.clearScheduled(except: ["kept"], after: 100)
        }
        let (rang, kept, dropped) = try await db.read { db in
            (try db.reminders.get("rang"), try db.reminders.get("kept"), try db.reminders.get("dropped"))
        }
        #expect(rang?.scheduledFor == 50)
        #expect(kept?.scheduledFor == 200)
        #expect(dropped?.scheduledFor == nil)
    }

    @Test func aSyncedReminderKeepsItsMark() {
        let known = [ReminderEntity(id: "r", taskId: "t", remindAt: 1_000, scheduledFor: 1_000)]
        let moved = ReminderDTO(id: "r", taskId: "t", remindAt: instantString(millis: 2_000))
        let plan = planReminders(known: known, listed: [moved], everyUnseen: false, queued: [], now: 0)
        #expect(plan.upserts.first?.scheduledFor == 1_000)
        // The time moved, so it needs asking for again.
        #expect(plan.upserts.first?.scheduledWithIOS == false)
    }
}

@Suite struct ReminderDismissalTests {
    private func writes(_ db: ConatusDatabase, into log: Box<[String]>, connected: Bool = false) -> TaskWrites {
        TaskWrites(db: db, connected: { connected }, today: { LocalDate(iso: "2026-11-10")! }, requestSync: {}, dismissReminders: { ids in
            log.withLock { $0 += ids }
        })
    }

    private func task(_ id: String, parent: String? = nil, due: String? = nil) -> TaskEntity {
        TaskEntity(id: id, projectId: "p", parentId: parent, content: id, dueDate: due)
    }

    @Test func completingClearsTheTaskAndTheSubTasksItCompletes() async throws {
        let db = try ConatusDatabase.inMemory()
        let log = Box<[String]>([])
        let parent = task("parent")
        try await db.write { try $0.tasks.upsert([parent, task("child", parent: "parent")]) }
        _ = try await writes(db, into: log).complete(parent)
        #expect(Set(log.withLock { $0 }) == ["parent", "child"])
    }

    @Test func deletingClearsTheTaskAndItsSubTasks() async throws {
        let db = try ConatusDatabase.inMemory()
        let log = Box<[String]>([])
        let parent = task("parent")
        try await db.write { try $0.tasks.upsert([parent, task("child", parent: "parent")]) }
        _ = try await writes(db, into: log).delete(parent)
        #expect(Set(log.withLock { $0 }) == ["parent", "child"])
    }

    @Test func rescheduleClearsButOtherEditsDont() async throws {
        let db = try ConatusDatabase.inMemory()
        let log = Box<[String]>([])
        let item = task("t")
        try await db.write { try $0.tasks.upsert([item]) }
        let writes = writes(db, into: log)
        try await writes.update(item, TaskEdit(content: "New name"))
        #expect(log.withLock { $0 }.isEmpty)
        try await writes.update(item, TaskEdit(dueDate: .init("2026-11-11")))
        #expect(log.withLock { $0 } == ["t"])
    }

    @Test func aLocalIdIsRememberedForNotificationsMadeBeforeTheServerGaveOne() async throws {
        let db = try ConatusDatabase.inMemory()
        try await db.write { db in
            try db.renamedIds.add("local:a", "server-a")
            try db.renamedIds.add("local:b", "server-b")
        }
        let (found, none, earlier) = try await db.read { db in
            (try db.renamedIds.serverId("local:a"), try db.renamedIds.serverId("local:c"), try db.renamedIds.localIds(of: ["server-b", "other"]))
        }
        #expect(found == "server-a")
        #expect(none == nil)
        #expect(earlier == ["local:b"])
    }
}
