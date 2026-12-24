import Foundation
import Testing
@testable import ConatusKit

private func task(
    _ id: String, parent: String? = nil, completedAt: String? = nil, deletedAt: String? = nil, blockedBy: [String] = [], project: String = "p"
) -> TaskEntity {
    TaskEntity(id: id, projectId: project, parentId: parent, content: id, dueDate: "2026-10-26", dueTime: "09:00", recurrence: "every day", order: "a").with {
        $0.recurrenceEndDate = "2026-12-01"
        $0.isCompleted = completedAt != nil
        $0.completedAt = completedAt
        $0.deletedAt = deletedAt
        $0.blockedBy = blockedBy
    }
}

private func byId(_ tasks: [TaskEntity]) -> [String: TaskEntity] { Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0) }) }

// The server's lib/task-rules and lib/dependencies tests, ported.
@Suite struct TaskRulesTests {
    private static let at = "2026-10-20T10:00:00.000Z"
    private let tree = [
        task("a", completedAt: at), task("b", parent: "a", completedAt: at), task("c", parent: "b", completedAt: "2026-10-20T10:00:00Z"),
        task("old", parent: "a", completedAt: "2026-10-01T00:00:00.000Z"), task("open", parent: "a"), task("gone", parent: "a", deletedAt: at),
    ]

    @Test func reopeningTakesTheSubTasksCompletedAtTheSameMomentAlong() {
        #expect(cascaded(tree, with: tree[0], completing: false).map(\.id).sorted() == ["b", "c"])
    }

    @Test func completingTakesTheOpenOnesAlongButNoneFromTrash() {
        #expect(cascaded(tree, with: task("a"), completing: true).map(\.id) == ["open"])
    }

    @Test func aRepeatingTaskMovingOnReopensEveryCompletedOne() {
        #expect(cascaded(tree, with: task("a"), completing: false, repeating: true).map(\.id).sorted() == ["b", "c", "old"])
    }

    @Test func reopeningReopensEveryCompletedParentOnce() {
        let at = Self.at
        let tasks = [task("a", parent: "c", completedAt: at), task("b", parent: "a"), task("c", parent: "a", completedAt: at), task("d", parent: "c", completedAt: at, deletedAt: at), task("e", parent: "d")]
        #expect(completedAncestors(tasks, of: tasks[1]).map(\.id) == ["a", "c"])
        #expect(completedAncestors(tasks, of: tasks[4]).map(\.id) == ["c", "a"])
    }

    @Test func onlyTheTopOnesOfASelectionAct() {
        let tasks = [task("a"), task("b", parent: "a"), task("c", parent: "b"), task("d")]
        #expect(roots(tasks, [tasks[2], tasks[0], tasks[3]]).map(\.id) == ["a", "d"])
    }

    @Test func aTaskComesBackFromTrashWithWhatWentThereWithIt() {
        let tasks = [task("a", deletedAt: Self.at), task("b", parent: "a", deletedAt: Self.at), task("before", parent: "a", deletedAt: "2026-10-01T00:00:00.000Z")]
        #expect(deletedTogether(tasks, with: tasks[0]).map(\.id) == ["b"])
    }

    @Test func noDateMeansNoTimeRepeatOrEndAndNoRepeatMeansNoEnd() {
        let undated = clearedWithSchedule(task("a").with { $0.dueDate = nil })
        #expect(undated.dueTime == nil)
        #expect(undated.recurrence == nil)
        #expect(undated.recurrenceEndDate == nil)
        let once = clearedWithSchedule(task("a").with { $0.recurrence = nil })
        #expect(once.dueTime == "09:00")
        #expect(once.recurrenceEndDate == nil)
    }
}

@Suite struct BlockersTests {
    @Test func aTaskWaitsForItsOpenBlockersOnly() {
        let tasks = byId([
            task("a", blockedBy: ["b", "done", "trashed", "hidden"]), task("b"), task("done", completedAt: "2026-10-01T00:00:00Z"),
            task("trashed", deletedAt: "2026-10-01T00:00:00Z"),
        ])
        #expect(openBlockers(of: tasks["a"]!, in: tasks).map(\.id) == ["b"])
        #expect(!isUnblocked(tasks["a"]!, in: tasks))
    }

    @Test func aTaskIsUnblockedOnceSomethingItWaitedForIsDoneAndNothingIsLeft() {
        let all = [task("a", blockedBy: ["done"]), task("never"), task("gone", blockedBy: ["hidden"]), task("done", completedAt: "2026-10-01T00:00:00Z")]
        let tasks = byId(all)
        #expect(all.map { isUnblocked($0, in: tasks) } == [true, false, false, false])
    }

    @Test func offersTheOpenTasksThatDontWaitForThisOneItsOwnProjectsFirst() {
        let tasks = [task("a", blockedBy: ["e"]), task("b", blockedBy: ["a"]), task("c", blockedBy: ["b"]), task("far away", project: "q"), task("near"), task("e")]
        #expect(dependents(of: "a", in: tasks).sorted() == ["a", "b", "c"])
        #expect(blockerOptions(for: tasks[0], open: tasks, all: tasks, query: "").map(\.id) == ["near", "far away"])
        #expect(blockerOptions(for: tasks[0], open: tasks, all: tasks, query: "AWAY far").map(\.id) == ["far away"])
    }
}

@Suite struct AttachmentTests {
    @Test func aFilesNameCantLeaveItsFolder() {
        #expect(safeFileName("/etc/passwd") == "_etc_passwd")
        #expect(safeFileName("../../x") == "_.._x")
        #expect(safeFileName("notes v2.pdf") == "notes v2.pdf")
        #expect(safeFileName("..") == "attachment")
        #expect(safeFileName(String(repeating: "あ", count: 200) + ".pdf").utf8.count < 250)
    }

    @Test func aFileOverTheLimitIsntSent() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).bin")
        try Data(count: maxAttachment + 1).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let attachments = Attachments(folder: FileManager.default.temporaryDirectory) { nil }
        await #expect(throws: AttachmentError.tooBig) { try await attachments.add(taskId: "t", file: file) }
        #expect(try await attachments.add(taskId: "t", name: "x", contentType: "text/plain", data: Data(count: 10)) == nil)
    }

    @Test func sizesReadLikeTheWeb() {
        #expect([900, 1536, 10 * 1024 * 1024].map(sizeLabel) == ["900 B", "1.5 KB", "10.0 MB"])
    }
}

// The server's lib/reminder-times tests, ported.
@Suite struct ReminderTimesTests {
    private func at(_ dueDate: String?, _ dueTime: String?, _ offset: Int) -> String? {
        reminderTime(dueDate: dueDate, dueTime: dueTime, offsetMinutes: offset, zone: TimeZone(identifier: "Europe/Vilnius")!).map {
            instantString(millis: Int64($0.timeIntervalSince1970 * 1000))
        }
    }

    @Test func aReminderRingsBeforeTheTasksTimeOrFromNineInTheMorningWithoutOne() {
        #expect(at("2026-12-24", "14:00", 10) == "2026-12-24T11:50:00.000Z")
        #expect(at("2026-12-24", nil, 0) == "2026-12-24T07:00:00.000Z")
        #expect(at("2026-12-24", nil, 1440) == "2026-12-23T07:00:00.000Z")
        #expect(at("2026-12-24", "00:05", 10) == "2026-12-23T21:55:00.000Z")
        #expect(at(nil, nil, 10) == nil)
    }

    @Test func wholeDaysKeepTheTimeOfDayWhenTheClocksChange() {
        #expect(at("2026-03-29", "10:00", 1440) == "2026-03-28T08:00:00.000Z")
        #expect(at("2026-03-29", "03:30", 0) == "2026-03-29T01:30:00.000Z")
    }

    @Test func offsetsReadAsPeopleSayThem() {
        let labels = [(0, true), (0, false), (1, true), (60, true), (90, true), (1440, false), (2880, true)].map { reminderOffsetLabel($0.0, hasTime: $0.1) }
        #expect(labels == ["At the time", "On the day at 09:00", "1 minute before", "1 hour before", "90 minutes before", "1 day before at 09:00", "2 days before"])
    }
}

@Suite struct RolesTests {
    @Test func aRoleSaysWhatItsMemberMayDo() {
        #expect(Role.allCases.map(\.canComment) == [false, true, true, true])
        #expect(Role.allCases.map(\.canEdit) == [false, false, true, true])
    }

    @Test func serversBeforeRolesAndRolesThisVersionDoesntKnow() {
        #expect(Role(nil, shared: true) == .editor)
        #expect(Role(nil, shared: false) == .owner)
        #expect(Role("commenter", shared: true) == .commenter)
        #expect(Role("auditor", shared: true) == .viewer)
    }
}
