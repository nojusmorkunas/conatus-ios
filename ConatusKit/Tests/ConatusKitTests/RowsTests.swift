import Foundation
import Testing
@testable import ConatusKit

// Android's ProjectTreeTest, ProjectListTest (tree, placement, dependencies) and ReminderChoicesTest.

private func project(_ id: String, parent: String? = nil, inbox: Bool = false) -> ProjectItem {
    ProjectItem(id: id, name: id, color: "gray", parentId: parent, isInbox: inbox, open: 0)
}

private func task(_ id: String, _ order: String, parent: String? = nil, section: String? = nil) -> TaskEntity {
    TaskEntity(id: id, projectId: "p", sectionId: section, parentId: parent, content: id, order: order)
}

private func tree(_ task: TaskEntity, depth: Int = 0) -> TreeRow {
    TreeRow(
        row: TaskRow(
            id: task.id, title: task.content, description: "", priority: 4, due: nil, time: nil, recurring: false, deadline: nil, minutes: nil,
            comments: 0, subtasksDone: 0, subtasksTotal: 0, labels: [], project: nil, done: false, sync: .synced, parentId: task.parentId
        ),
        task: task, depth: depth
    )
}

@Suite struct ProjectTreeTests {
    @Test func putsTheInboxFirstAndSubProjectsUnderTheirParentKeepingTheServersOrder() {
        let projects = [project("work"), project("site", parent: "work"), project("inbox", inbox: true), project("home"), project("plan", parent: "work"), project("deep", parent: "site")]
        let order = projects.inTreeOrder().map { "\($0.project.id):\($0.depth)" }
        #expect(order == ["inbox:0", "work:0", "site:1", "deep:2", "plan:1", "home:0"])
    }

    @Test func aProjectWhoseParentIsntVisibleShowsAtTheTopLevel() {
        #expect([project("orphan", parent: "archived")].inTreeOrder().map { "\($0.project.id):\($0.depth)" } == ["orphan:0"])
    }
}

@Suite struct TreeTests {
    @Test func subTasksFollowTheirParentInOrderOneLevelDeeper() {
        let tasks = [task("b", "a1"), task("a", "a0"), task("a2", "a1", parent: "a"), task("a1", "a0", parent: "a"), task("a1x", "a0", parent: "a1")]
        #expect(treeOf(tasks).map { "\($0.task.id):\($0.depth)" } == ["a:0", "a1:1", "a1x:2", "a2:1", "b:0"])
    }

    @Test func aSubTaskWhoseParentIsntListedShowsAtTheTopLevel() {
        #expect(treeOf([task("orphan", "a0", parent: "gone")]).map { "\($0.task.id):\($0.depth)" } == ["orphan:0"])
    }
}

@Suite struct PlacementTests {
    private let a = task("a", "a0")
    private let b = task("b", "a1")
    private let c = task("c", "a2", section: "s")
    private let s = SectionEntity(id: "s", projectId: "p", name: "s", order: "a0")

    @Test func droppedBetweenTwoTasksTakesAKeyBetweenThem() throws {
        let p = try #require(placement(in: [SectionGroup(section: nil, rows: [tree(a), tree(c), tree(b)])], taskId: "c"))
        #expect(p.sectionId == nil)
        #expect(p.after == "a")
        #expect(p.order == "a0V")
    }

    @Test func droppedUnderAHeadingJoinsThatSectionFirst() throws {
        let p = try #require(placement(in: [SectionGroup(section: nil, rows: [tree(a)]), SectionGroup(section: s, rows: [tree(b), tree(c)])], taskId: "b"))
        #expect(p.sectionId == "s")
        #expect(p.after == nil)
    }

    @Test func subTasksInBetweenDontCountAsNeighbours() throws {
        let child = task("x", "a0", parent: "a")
        let p = try #require(placement(in: [SectionGroup(section: nil, rows: [tree(a), tree(child, depth: 1), tree(b)])], taskId: "b"))
        #expect(p.after == "a")
        #expect(p.order == "a1")
    }
}

@Suite struct DependencyTests {
    @Test func aChangeNamingSomethingTheServerHasntCreatedYetWaits() {
        let createProject = PendingChange(seq: 1, taskId: "local:p", kind: .create, body: #"{"name":"Home"}"#, summary: "", failure: "Rejected")
        let createTask = PendingChange(seq: 2, taskId: "local:t", kind: .create, body: #"{"projectId":"local:p","content":"x"}"#, summary: "")
        let other = PendingChange(seq: 3, taskId: "t2", kind: .update, body: "{}", summary: "")
        #expect(nextToSend([createProject, createTask, other])?.seq == 3)
    }
}

@Suite struct ReminderChoicesTests {
    private let zone = TimeZone(identifier: "Europe/Amsterdam")!
    private func millis(_ value: String) -> Int64 { localTimeToMillis(value, zone: zone)! }

    @Test func aTimedTaskOffersItsTimeAndSomeBeforeIt() {
        let choices = reminderChoices(dueDate: "2026-10-28", dueTime: "14:00", zone: zone, now: millis("2026-10-26T06:00"), existing: [])
        #expect(choices.map(\.label) == ["At the time", "10 minutes before", "30 minutes before", "1 hour before", "1 day before"])
        #expect(choices[3].at == millis("2026-10-28T13:00"))
    }

    @Test func aTaskWithOnlyADateOffersMornings() {
        let choices = reminderChoices(dueDate: "2026-10-29", dueTime: nil, zone: zone, now: millis("2026-10-26T06:00"), existing: [])
        #expect(choices.map(\.label) == ["On the day at 09:00", "1 day before at 09:00", "2 days before at 09:00"])
        #expect(choices[0].at == millis("2026-10-29T09:00"))
    }

    @Test func pastAndExistingOnesAreLeftOutAndNoDateOffersNothing() {
        let now = millis("2026-10-28T13:20")
        let set = [ReminderEntity(id: "a", taskId: "t", remindAt: millis("2026-10-28T13:50")), ReminderEntity(id: "b", taskId: "t", remindAt: 0, offsetMinutes: 30)]
        #expect(reminderChoices(dueDate: "2026-10-28", dueTime: "14:00", zone: zone, now: now, existing: set).map(\.label) == ["At the time"])
        #expect(reminderChoices(dueDate: nil, dueTime: nil, zone: zone, now: now, existing: []).isEmpty)
    }

    @Test func quickAddsWallClockTimeIsReadInTheZoneGiven() {
        #expect(localTimeToMillis("2026-10-28T09:00", zone: zone) == instantToMillis("2026-10-28T08:00:00Z"))
        #expect(localTimeToMillis("tomorrow", zone: zone) == nil)
    }
}
