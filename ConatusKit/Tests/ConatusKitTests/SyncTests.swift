import Foundation
import Testing
@testable import ConatusKit

// Android's SyncTest, OutboxTest and NetAndAuthTest.

private func taskDTO(_ id: String, _ updatedAt: String, deletedAt: String? = nil, content: String? = nil) -> TaskDTO {
    TaskDTO(id: id, projectId: "p", content: content ?? id, deletedAt: deletedAt, updatedAt: updatedAt)
}

@Suite struct SyncTests {
    @Test func followsNextCursorThroughEveryPageAndKeepsTheFirstPagesServerTime() async throws {
        let pages: [String?: TaskPageDTO] = [
            nil: TaskPageDTO(items: [taskDTO("a", "2026-10-26T10:00:00.000Z")], nextCursor: "c1", serverTime: "2026-10-26T12:00:00.000Z"),
            "c1": TaskPageDTO(items: [taskDTO("b", "2026-10-26T09:00:00.000Z")], nextCursor: "c2", serverTime: "2026-10-26T12:00:05.000Z"),
            "c2": TaskPageDTO(items: [taskDTO("c", "2026-10-26T08:00:00.000Z")], nextCursor: nil, serverTime: "2026-10-26T12:00:09.000Z"),
        ]
        var asked: [String?] = []
        let changes = try await fetchTaskChanges { cursor in
            asked.append(cursor)
            return pages[cursor]!
        }
        #expect(asked == [nil, "c1", "c2"])
        #expect(changes.items.map(\.id) == ["a", "b", "c"])
        #expect(changes.serverTime == "2026-10-26T12:00:00.000Z")
    }

    @Test func anEmptyFirstPageStillGivesAServerTimeToSyncFrom() async throws {
        let changes = try await fetchTaskChanges { _ in TaskPageDTO(items: [], nextCursor: nil, serverTime: "2026-10-26T12:00:00.000Z") }
        #expect(changes.items.isEmpty)
        #expect(changes.serverTime == "2026-10-26T12:00:00.000Z")
    }

    @Test func deletedTasksBecomeDeletionsAndTheRestUpserts() {
        let plan = planTaskChanges([
            taskDTO("live", "2026-10-26T10:00:00.000Z"),
            taskDTO("gone", "2026-10-26T10:00:00.000Z", deletedAt: "2026-10-26T10:00:00.000Z"),
        ])
        #expect(plan.upserts.map(\.id) == ["live"])
        #expect(plan.deletions == ["gone"])
    }

    @Test func aTaskSeenTwiceWhilePagingKeepsItsNewestVersion() {
        let plan = planTaskChanges([
            taskDTO("a", "2026-10-26T10:00:00.000Z", content: "old"),
            taskDTO("a", "2026-10-26T10:00:01.500Z", content: "new"),
            taskDTO("a", "2026-10-26T09:59:59.000Z", content: "older"),
        ])
        #expect(plan.upserts.map(\.content) == ["new"])
    }

    @Test func aTaskDeletedAfterAnEditOnAnotherPageEndsUpDeleted() {
        let plan = planTaskChanges([
            taskDTO("a", "2026-10-26T10:00:05.000Z", deletedAt: "2026-10-26T10:00:05.000Z"),
            taskDTO("a", "2026-10-26T10:00:00.000Z"),
        ])
        #expect(plan.upserts.isEmpty)
        #expect(plan.deletions == ["a"])
    }

    @Test func aReminderNotificationGoesStaleWhenItsTaskIsCompletedDeletedOrRescheduledElsewhere() {
        let open = taskDTO("a", "2026-10-26T10:00:00.000Z").with { $0.dueDate = "2026-10-27"; $0.dueTime = "09:00" }
        let local = open.toEntity()
        #expect(!closedElsewhere(local, open.with { $0.content = "renamed" }))
        #expect(closedElsewhere(local, open.with { $0.isCompleted = true }))
        #expect(closedElsewhere(local, open.with { $0.deletedAt = "2026-10-26T11:00:00.000Z" }))
        #expect(closedElsewhere(local, open.with { $0.dueTime = "10:00" }))
        #expect(closedElsewhere(local, open.with { $0.dueDate = "2026-10-28" }))
        #expect(!closedElsewhere(nil, open.with { $0.isCompleted = true }))
        #expect(!closedElsewhere(local.with { $0.isCompleted = true }, open.with { $0.isCompleted = true }))
    }

    @Test func pendingRemindersAreAddedMovedAndDroppedWhenSeenOrDeletedElsewhere() {
        func at(_ time: String) -> Int64 { instantToMillis(time) }
        let now = at("2026-10-30T12:00:00Z")
        let known = [
            ReminderEntity(id: "same", taskId: "t", remindAt: at("2026-10-30T15:00:00Z")),
            ReminderEntity(id: "moved", taskId: "t", remindAt: at("2026-10-30T11:00:00Z"), notified: true),
            ReminderEntity(id: "seen-elsewhere", taskId: "t", remindAt: at("2026-10-30T11:30:00Z")),
            ReminderEntity(id: "deleted-elsewhere", taskId: "t", remindAt: at("2026-10-30T16:00:00Z")),
            ReminderEntity(id: "queued", taskId: "t", remindAt: at("2026-10-30T16:00:00Z")),
            ReminderEntity(id: "local:new", taskId: "t", remindAt: at("2026-10-30T16:00:00Z")),
            ReminderEntity(id: "shown-here", taskId: "t", remindAt: at("2026-10-30T10:00:00Z"), notified: true),
        ]
        let listed = [
            ReminderDTO(id: "same", taskId: "t", remindAt: "2026-10-30T15:00:00Z"),
            ReminderDTO(id: "moved", taskId: "t", remindAt: "2026-10-30T13:00:00Z"),
            ReminderDTO(id: "added", taskId: "t", remindAt: "2026-10-30T14:00:00Z"),
        ]
        let plan = planReminders(known: known, listed: listed, everyUnseen: true, queued: ["queued"], now: now)
        #expect(plan.upserts == [
            ReminderEntity(id: "moved", taskId: "t", remindAt: at("2026-10-30T13:00:00Z")),
            ReminderEntity(id: "added", taskId: "t", remindAt: at("2026-10-30T14:00:00Z")),
        ])
        #expect(plan.seen == ["seen-elsewhere"])
        #expect(plan.deleted == ["deleted-elsewhere"])

        // One that keeps its distance to a task's date stays with a task that has a change to send.
        var relative = known[0]
        relative.offsetMinutes = 10
        let moved = ReminderDTO(id: relative.id, taskId: relative.taskId, remindAt: "2026-10-30T18:00:00Z", offsetMinutes: 10)
        #expect(planReminders(known: [relative], listed: [moved], everyUnseen: true, queued: [relative.taskId], now: now) == ReminderPlan(upserts: [], seen: [], deleted: []))

        // Only the due ones: nothing can be told apart from a reminder that's still to come.
        #expect(planReminders(known: known, listed: [], everyUnseen: false, queued: [], now: now) == ReminderPlan(upserts: [], seen: [], deleted: []))
    }
}

@Suite struct BehindQueueTests {
    @Test func onlyWhatAChangeToAnotherTaskCanDoMakesTheServersCopyLookBehind() {
        let local = TaskEntity(id: "a", projectId: "p", content: "a", order: "a")
        #expect(!behindQueue(local, local.with { $0.content = "renamed"; $0.dueDate = "2026-10-27"; $0.updatedAt = "later" }))
        #expect(behindQueue(local.with { $0.isCompleted = true }, local))
        #expect(behindQueue(local.with { $0.deletedAt = "2026-10-26T11:00:00.000Z" }, local))
        #expect(behindQueue(local, local.with { $0.blockedBy = ["b"] }))
    }
}

private func change(_ seq: Int64, _ task: String, _ kind: ChangeKind = .update, failure: String? = nil) -> PendingChange {
    PendingChange(seq: seq, taskId: task, kind: kind, body: "{}", summary: "", failure: failure)
}

@Suite struct NextToSendTests {
    @Test func sendsInOrder() {
        #expect(nextToSend([change(2, "b"), change(1, "a"), change(3, "c")])?.seq == 1)
    }

    @Test func aRejectedChangeHoldsBackLaterChangesToTheSameTaskNotToOthers() {
        #expect(nextToSend([change(1, "a", failure: "Gone"), change(2, "a"), change(3, "b")])?.seq == 3)
    }

    @Test func aTaskInConflictSendsNothingUntilTheUserPicksASide() {
        #expect(nextToSend([change(1, "a"), change(2, "b")], conflicted: ["a"])?.seq == 2)
    }

    @Test func changesToATaskMadeOnThePhoneWaitForItsCreate() {
        #expect(nextToSend([change(1, "local:x", .create), change(2, "local:x", .complete)])?.seq == 1)
        // Once the add has failed, nothing for that task goes out.
        #expect(nextToSend([change(1, "local:x", .create, failure: "No project"), change(2, "local:x", .complete)]) == nil)
        // And a change can't overtake its add even if the add is still ahead of it.
        #expect(nextToSend([change(2, "local:x", .complete)]) == nil)
    }

    @Test func aChangeNamingSomethingNotCreatedYetWaits() {
        let task = PendingChange(seq: 1, taskId: "local:t", kind: .create, body: #"{"projectId":"local:p","content":"x"}"#, summary: "")
        #expect(nextToSend([task]) == nil)
    }

    @Test func onlyAnIdCanMakeAChangeWaitNotTextThatLooksLikeOne() {
        #expect(nextToSend([change(1, "a").with { $0.body = #"{"content":"local:x"}"# }])?.seq == 1)
        #expect(nextToSend([change(1, "a").with { $0.body = #"{"blockedBy":["local:x"]}"# }]) == nil)
    }

    @Test func nothingToSendWhenTheQueueIsEmptyOrEverythingFailed() {
        #expect(nextToSend([]) == nil)
        #expect(nextToSend([change(1, "a", failure: "No access")]) == nil)
    }
}

@Suite struct OutcomeTests {
    @Test func serverAndNetworkTroubleMeansTryAgainLater() {
        for status in [408, 429, 500, 502, 503] {
            #expect(outcomeFor(.update, status: status, serverMessage: nil, hasRetryAfter: false) == .tryLater)
        }
        #expect(outcomeFor(.create, status: 409, serverMessage: "still in progress", hasRetryAfter: true) == .tryLater)
    }

    @Test func aRevokedTokenSignsOut() {
        #expect(outcomeFor(.complete, status: 401, serverMessage: nil, hasRetryAfter: false) == .signedOut)
    }

    @Test func deletingATaskThatsAlreadyGoneCountsAsDone() {
        #expect(outcomeFor(.delete, status: 404, serverMessage: nil, hasRetryAfter: false) == .sent())
    }

    @Test func rejectionsKeepAReasonTheUserCanRead() {
        guard case let .rejected(gone) = outcomeFor(.complete, status: 404, serverMessage: nil, hasRetryAfter: false) else {
            Issue.record("not rejected")
            return
        }
        #expect(gone.contains("no longer exists"))
        #expect(outcomeFor(.create, status: 400, serverMessage: "Project “Nope” was not found", hasRetryAfter: false) == .rejected(reason: "Project “Nope” was not found"))
        guard case let .rejected(noAccess) = outcomeFor(.update, status: 403, serverMessage: nil, hasRetryAfter: false) else {
            Issue.record("not rejected")
            return
        }
        #expect(noAccess.contains("access"))
        // A 409 without Retry-After is a key reused for a different body: retrying won't help.
        guard case .rejected = outcomeFor(.create, status: 409, serverMessage: nil, hasRetryAfter: false) else {
            Issue.record("not rejected")
            return
        }
    }
}

@Suite struct TaskEditTests {
    private let task = TaskEntity(id: "t", projectId: "p", content: "Old", dueDate: "2026-10-26", dueTime: "09:00", recurrence: "every day", durationMinutes: 30, order: "a")

    @Test func onlySendsTheFieldsThatChanged() {
        #expect(TaskEdit(content: "New", priority: 1).toJSON().text == #"{"content":"New","priority":1}"#)
    }

    @Test func clearingAFieldSendsAnExplicitNull() {
        #expect(TaskEdit.noDate.toJSON().text == #"{"dueDate":null,"dueTime":null,"recurrence":null}"#)
    }

    @Test func appliesSetAndClearedFieldsAndLeavesTheRest() {
        let edited = TaskEdit(content: "New", deadlineDate: .init("2026-11-01"), durationMinutes: .init(nil)).applied(to: task)
        #expect(edited.content == "New")
        #expect(edited.durationMinutes == nil)
        #expect(edited.deadlineDate == "2026-11-01")
        #expect(edited.dueTime == "09:00")
        #expect(edited.recurrence == "every day")
        let undated = TaskEdit.noDate.applied(to: task)
        #expect(undated.dueDate == nil)
        #expect(undated.dueTime == nil)
        #expect(undated.recurrence == nil)
    }
}

@Suite struct MergeTests {
    private let base = TaskEntity(id: "t", projectId: "p", content: "Pay rent", dueDate: "2026-10-26", order: "a", updatedAt: "1", labelIds: ["x"])

    /// The phone changed [fields] of [base].
    private func queued(_ fields: String..., seq: Int64 = 1) -> PendingChange {
        PendingChange(seq: seq, taskId: "t", kind: .update, body: "{}", summary: "", base: base.baseFor(fields).text)
    }

    @Test func changesToDifferentFieldsBothSurvive() {
        let local = base.with { $0.content = "Pay the rent" }
        let theirs = base.with { $0.dueDate = "2026-10-30"; $0.updatedAt = "2" }
        let merged = merge(local: local, theirs: theirs, queued: [queued("content")])
        #expect(merged.task == base.with { $0.content = "Pay the rent"; $0.dueDate = "2026-10-30"; $0.updatedAt = "2" })
        #expect(merged.conflicts.isEmpty)
    }

    @Test func theSameChangeOnBothSidesIsNoConflict() {
        let local = base.with { $0.priority = 1 }
        #expect(merge(local: local, theirs: base.with { $0.priority = 1 }, queued: [queued("priority")]).conflicts.isEmpty)
    }

    @Test func differentChangesToTheSameFieldAreAConflictShowingThePhonesMeanwhile() {
        let local = base.with { $0.dueDate = "2026-10-27" }
        let merged = merge(local: local, theirs: base.with { $0.dueDate = "2026-11-02" }, queued: [queued("dueDate")])
        #expect(merged.task.dueDate == "2026-10-27")
        #expect(merged.conflicts.text == #"{"dueDate":"2026-11-02"}"#)
    }

    @Test func aFieldChangedTwiceOnThePhoneComparesAgainstWhatItWasFirst() {
        let local = base.with { $0.content = "Third" }
        let second = PendingChange(seq: 2, taskId: "t", kind: .update, body: "{}", summary: "", base: base.with { $0.content = "Second" }.baseFor(["content"]).text)
        // The server still has the original, so the phone's edits go through.
        #expect(merge(local: local, theirs: base, queued: [queued("content", seq: 1), second]).conflicts.isEmpty)
    }

    @Test func labelsAndBlockersCompareAsASet() {
        let local = base.with { $0.labelIds = ["x", "y"]; $0.blockedBy = ["b", "c"] }
        let theirs = base.with { $0.labelIds = ["y", "x"]; $0.blockedBy = ["c", "b"] }
        #expect(merge(local: local, theirs: theirs, queued: [queued("labelIds", "blockedBy")]).conflicts.isEmpty)
    }

    @Test func aRepeatOnItsWayThroughQueuedCompletionsIsNoConflict() {
        let daily = base.with { $0.recurrence = "every day" }
        func complete(_ seq: Int64, _ from: String) -> PendingChange {
            PendingChange(seq: seq, taskId: "t", kind: .complete, body: #"{"occurrence":"\#(from)"}"#, summary: "", base: daily.with { $0.dueDate = from }.baseFor(["dueDate"]).text)
        }
        let local = daily.with { $0.dueDate = "2026-10-28" }
        let changes = [complete(1, "2026-10-26"), complete(2, "2026-10-27")]
        // The server took the first and hasn't had the second.
        #expect(merge(local: local, theirs: daily.with { $0.dueDate = "2026-10-27" }, queued: changes).conflicts.isEmpty)
        // Another device moved it somewhere else.
        #expect(merge(local: local, theirs: daily.with { $0.dueDate = "2026-11-05" }, queued: changes).conflicts.keys == ["dueDate"])
    }

    @Test func aTaskMovedHereKeepsItsPlaceUntilTheMoveHasGoneOut() {
        let local = base.with { $0.sectionId = "s"; $0.order = "b" }
        #expect(merge(local: local, theirs: base.with { $0.order = "c" }, queued: [queued("sectionId")]).task.order == "b")
        #expect(merge(local: base, theirs: base.with { $0.order = "c" }, queued: [queued("content")]).task.order == "c")
    }
}

@Suite struct ServerURLTests {
    @Test func addsHttpsWhenNoSchemeIsGiven() {
        #expect(normalizeServerURL("conatus.example.com")?.absoluteString == "https://conatus.example.com/")
    }

    @Test func keepsAnExplicitHttpAddressForALocalServer() {
        #expect(normalizeServerURL("http://10.0.2.2:3000")?.absoluteString == "http://10.0.2.2:3000/")
    }

    @Test func trimsSpacesAndSlashesAndLowercasesTheHost() {
        #expect(normalizeServerURL("  https://Conatus.Example.com//  ")?.absoluteString == "https://conatus.example.com/")
    }

    @Test func keepsASubPathWithATrailingSlash() {
        #expect(normalizeServerURL("example.com/conatus")?.absoluteString == "https://example.com/conatus/")
    }

    @Test(arguments: ["", "   ", "ftp://example.com", "https://exa mple.com", "https://example.com/?a=1", "https://"])
    func rejectsThingsThatArentWebAddresses(input: String) {
        #expect(normalizeServerURL(input) == nil)
    }
}

@Suite struct PKCETests {
    @Test func challengeMatchesTheRFC7636Example() {
        #expect(PKCE.challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    @Test func verifierFitsTheServers43To128CharacterRule() throws {
        let verifier = PKCE.verifier()
        #expect(verifier.count == 43)
        #expect(verifier.range(of: "^[A-Za-z0-9._~-]{43,128}$", options: .regularExpression) != nil)
        // The server's challenge check is exactly 43 base64url characters.
        #expect(PKCE.challenge(verifier).range(of: "^[A-Za-z0-9_-]{43}$", options: .regularExpression) != nil)
    }

    @Test func verifiersAreRandom() {
        #expect(PKCE.verifier() != PKCE.verifier())
    }
}

@Suite struct ErrorMessageTests {
    @Test func readsAPlainError() {
        #expect(errorMessage(from: #"{"error":"Invalid credentials"}"#) == "Invalid credentials")
    }

    @Test func givesEachFieldOfAValidationErrorWithItsMessages() {
        #expect(errorMessage(from: #"{"error":{"username":["Required"],"password":["Required","Too short"]}}"#) == "username: Required; password: Required, Too short")
    }

    @Test func treatsAValidationErrorWithoutFieldsAsNoReason() {
        #expect(errorMessage(from: #"{"error":{}}"#) == nil)
    }

    @Test func ignoresBodiesThatArentTheServersErrorShape() {
        #expect(errorMessage(from: "<html>Bad gateway</html>") == nil)
        #expect(errorMessage(from: #"{"message":"nope"}"#) == nil)
    }
}

@Suite struct LocalNetworkTests {
    @Test(arguments: ["10.0.2.2", "172.16.0.1", "172.31.255.254", "192.168.0.12", "169.254.10.1", "fe80::1", "fd12:3456::1"])
    func privateLinkLocalAndUniqueLocalAddressesAreLocal(address: String) {
        #expect(isLocalNetwork(address: address))
    }

    @Test(arguments: ["8.8.8.8", "172.32.0.1", "100.64.0.1", "127.0.0.1", "2001:4860:4860::8888", "::1"])
    func publicAndLoopbackAddressesAreNot(address: String) {
        #expect(!isLocalNetwork(address: address))
    }

    @Test func plainHttpMayGoToThisPhoneAndTheLocalNetworkOnly() {
        for address in ["127.0.0.1", "::1", "192.168.0.12", "10.0.2.2", "fe80::1"] { #expect(allowsPlainHttp(address: address), "\(address)") }
        for address in ["8.8.8.8", "100.64.0.1", "2001:4860:4860::8888"] { #expect(!allowsPlainHttp(address: address), "\(address)") }
    }

    @Test func mDNSNamesAndLocalhostCountAsLocalWithoutALookup() async {
        #expect(await allowsPlainHttp(host: "conatus.local"))
        #expect(await allowsPlainHttp(host: "localhost"))
        #expect(await allowsPlainHttp(host: "10.0.2.2"))
        #expect(!(await allowsPlainHttp(host: "8.8.8.8")))
    }
}

@Suite struct JSONTests {
    @Test func printsCompactlyInInsertionOrder() {
        var object = JSONObject()
        object["b"] = .int(1)
        object["a"] = .string("x \"quoted\"\n")
        object["c"] = .null
        object["d"] = .array([.bool(true), .double(1.5)])
        #expect(object.text == #"{"b":1,"a":"x \"quoted\"\n","c":null,"d":[true,1.5]}"#)
    }

    @Test func parsesKeepingOrderAndTypes() throws {
        let text = #"{"z":1,"a":[null,false,"é😀",2.5],"m":{"k":"v"}}"#
        let value = try #require(JSON.parse(text))
        #expect(value.description == text)
        #expect(value.objectValue?.keys == ["z", "a", "m"])
        #expect(JSON.parse(#"{"s":"é😀"}"#)?.objectValue?["s"] == .string("é😀"))
        #expect(JSON.parse("{bad}") == nil)
        #expect(JSONObject.parse(nil).isEmpty)
    }
}
