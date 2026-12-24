import Foundation
import GRDB
import Synchronization

// The queue of changes made on the phone, as Android's Outbox.kt: what goes out next, how the
// server's answers are handled, and how conflicts are settled. TaskWrites, the task half of every
// write, lives here too, as on Android.

/// What happened when a queued change went to the server.
public enum SendOutcome: Equatable, Sendable {
    /// Applied. For a create, [createdId] is the id the server gave it.
    case sent(createdId: String? = nil)
    /// The server won't apply it. It waits with [reason] until the user retries or discards it.
    case rejected(reason: String)
    /// Offline, or the server is struggling: stop and try the whole queue again later.
    case tryLater
    /// The device token no longer works.
    case signedOut
}

/// How the queue treats an HTTP error from the server.
public func outcomeFor(_ kind: ChangeKind, status: Int, serverMessage: String?, hasRetryAfter: Bool) -> SendOutcome {
    if status == 401 { return .signedOut }
    // A delete of something that's already gone did what it set out to do.
    if status == 404 && kind == .delete { return .sent() }
    // The same request is still running on the server.
    if status == 409 && hasRetryAfter { return .tryLater }
    if status == 408 || status == 429 || status >= 500 { return .tryLater }
    if status == 404 && kind == .create { return .rejected(reason: "The server couldn't find the project or task this goes in.") }
    if status == 404 { return .rejected(reason: "It no longer exists on the server. It may have been deleted on another device.") }
    if status == 403 { return .rejected(reason: serverMessage ?? "You no longer have access to its project.") }
    return .rejected(reason: serverMessage ?? "The server rejected this change (error \(status)).")
}

/// The fields of a queued body that name other things by id.
private let idFields = ["projectId", "sectionId", "parentId", "afterId", "taskId", "labelIds", "blockedBy"]

/// Whether [body] names something the server hasn't created yet. Only ids count: a task can be called "local:" too.
private func waitsForCreate(_ body: String) -> Bool {
    guard body.contains("\"\(localIdPrefix)") else { return false }
    let values = JSONObject.parse(body)
    return idFields.compactMap { values[$0] }.flatMap { $0.arrayValue ?? [$0] }.contains { $0.stringValue?.isLocalId == true }
}

/// The next change to send, in order. Anything with a rejected change or a conflict holds back its
/// changes. Changes to something the server hasn't created yet wait for its create, and so does a
/// change that names it, such as a task created in a project made on the phone.
public func nextToSend(_ changes: [PendingChange], conflicted: Set<String> = []) -> PendingChange? {
    var held = conflicted
    for change in changes.sorted(by: { $0.seq < $1.seq }) {
        if held.contains(change.taskId) { continue }
        if change.failure != nil {
            held.insert(change.taskId)
        } else if change.taskId.isLocalId && change.kind != .create {
            held.insert(change.taskId)
        } else if waitsForCreate(change.body) {
            held.insert(change.taskId)
        } else {
            return change
        }
    }
    return nil
}

public enum PushResult: Sendable { case done, tryLater, signedOut }

/// Field changes a user can make in task details. Only the fields that are set are sent.
public struct TaskEdit: Equatable, Sendable {
    /// A field being set to a value or cleared, as opposed to left alone (nil).
    public struct Field<T: Equatable & Sendable>: Equatable, Sendable {
        public var value: T?
        public init(_ value: T?) { self.value = value }
    }

    public var content: String?
    public var description: String?
    public var priority: Int?
    public var dueDate: Field<String>?
    public var dueTime: Field<String>?
    public var deadlineDate: Field<String>?
    public var durationMinutes: Field<Int>?
    public var recurrence: Field<String>?
    /// The last date a repeat runs on.
    public var recurrenceEndDate: Field<String>?
    /// The tasks to do first, all of them.
    public var blockedBy: [String]?

    public init(
        content: String? = nil, description: String? = nil, priority: Int? = nil, dueDate: Field<String>? = nil, dueTime: Field<String>? = nil,
        deadlineDate: Field<String>? = nil, durationMinutes: Field<Int>? = nil, recurrence: Field<String>? = nil,
        recurrenceEndDate: Field<String>? = nil, blockedBy: [String]? = nil
    ) {
        self.content = content
        self.description = description
        self.priority = priority
        self.dueDate = dueDate
        self.dueTime = dueTime
        self.deadlineDate = deadlineDate
        self.durationMinutes = durationMinutes
        self.recurrence = recurrence
        self.recurrenceEndDate = recurrenceEndDate
        self.blockedBy = blockedBy
    }

    public func toJSON() -> JSONObject {
        var body = JSONObject()
        if let content { body["content"] = .string(content) }
        if let description { body["description"] = .string(description) }
        if let priority { body["priority"] = .int(priority) }
        if let dueDate { body["dueDate"] = JSON(dueDate.value) }
        if let dueTime { body["dueTime"] = JSON(dueTime.value) }
        if let deadlineDate { body["deadlineDate"] = JSON(deadlineDate.value) }
        if let durationMinutes { body["durationMinutes"] = JSON(durationMinutes.value) }
        if let recurrence { body["recurrence"] = JSON(recurrence.value) }
        if let recurrenceEndDate { body["recurrenceEndDate"] = JSON(recurrenceEndDate.value) }
        if let blockedBy { body["blockedBy"] = .array(blockedBy.map(JSON.string)) }
        return body
    }

    /// [task] with this edit made, and what the server clears alongside it.
    public func applied(to task: TaskEntity) -> TaskEntity {
        let edited = task.withFields(toJSON())
        if dueDate != nil || recurrence != nil { return clearedWithSchedule(edited).with { $0.recurrenceDay = nil } }
        return dueTime != nil || recurrenceEndDate != nil ? clearedWithSchedule(edited) : edited
    }

    /// This edit with [next] made after it.
    public func then(_ next: TaskEdit) -> TaskEdit {
        TaskEdit(
            content: next.content ?? content, description: next.description ?? description, priority: next.priority ?? priority,
            dueDate: next.dueDate ?? dueDate, dueTime: next.dueTime ?? dueTime, deadlineDate: next.deadlineDate ?? deadlineDate,
            durationMinutes: next.durationMinutes ?? durationMinutes, recurrence: next.recurrence ?? recurrence,
            recurrenceEndDate: next.recurrenceEndDate ?? recurrenceEndDate, blockedBy: next.blockedBy ?? blockedBy
        )
    }

    /// Clearing the date also clears its time and repeat, which the server requires.
    public static let noDate = TaskEdit(dueDate: Field(nil), dueTime: Field(nil), recurrence: Field(nil))
}

/// A deleted task that can still be brought back, with its sub-tasks and the queued changes that
/// went with it (those of tasks the server never had).
public struct Deletion: Sendable {
    public var task: TaskEntity
    public var seq: Int64?
    public var dropped: [PendingChange]
    public var descendants: [TaskEntity]
}

/// A completed task that can still be undone. [seq] is its queued change. [cascaded] are the sub-tasks
/// it completed (or, for a repeating task moving on, reopened) as they were. [released] are the tasks
/// that waited for a repeating one, which stop waiting when it moves on. [movedOn] says it did, so it's still open.
public struct Completion: Sendable {
    public var taskId: String
    public var seq: Int64?
    public var before: TaskEntity
    public var cascaded: [TaskEntity]
    public var released: [String]
    public var movedOn: Bool
}

public extension Database {
    /// The Inbox, made on the phone when there's none yet (no server, or not synced yet).
    func inbox() throws -> ProjectEntity {
        if let inbox = try projects.inbox() { return inbox }
        let inbox = ProjectEntity(id: localIdPrefix + "inbox", name: "Inbox", isInbox: true)
        try projects.upsert([inbox])
        return inbox
    }

    /// The id [id] has now: the server's, for something made on the phone that has one.
    func currentId(_ id: String) throws -> String { id.isLocalId ? try renamedIds.serverId(id) ?? id : id }

    /// Every task under [id], however deep.
    func descendants(_ id: String) throws -> [TaskEntity] {
        var out: [TaskEntity] = []
        var level = try tasks.children(id)
        while !level.isEmpty {
            out += level
            level = try level.flatMap { try tasks.children($0.id) }
        }
        return out
    }

    /// The order key after the last task directly under [parentId], or at the end of [sectionId] in [projectId].
    func orderAtEnd(projectId: String, sectionId: String?, parentId: String?) throws -> String {
        keyAfter(try tasks.inProject(projectId).filter { $0.parentId == parentId && (parentId != nil || $0.sectionId == sectionId) }.map(\.order))
    }
}

/// The order tasks made on the phone go to the server: what to create, then what to complete. All
/// the creates go first, parents before their sub-tasks so a sub-task's create can name its parent's
/// server id, and each level in the phone's order, which the server's creates then keep. The server
/// won't add a sub-task under a completed parent, so completions wait, and go sub-tasks first.
public func uploadOrder(_ tasks: [TaskEntity]) -> (creates: [TaskEntity], completes: [TaskEntity]) {
    let byId = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    func depth(_ task: TaskEntity) -> Int {
        guard let parent = task.parentId.flatMap({ byId[$0] }) else { return 0 }
        return depth(parent) + 1
    }
    let creates = tasks.stableSorted { a, b in (depth(a), a.order) < (depth(b), b.order) }
    return (creates, creates.filter(\.isCompleted).reversed())
}

/// What quick add was told by tapping instead of typing. A typed phrase and a tapped choice for the same thing don't last together: the later one replaces the other.
public struct QuickAddPicks: Equatable, Sendable {
    public var edit: TaskEdit
    /// Where the task goes, when a place was picked.
    public var projectId: String?
    public var sectionId: String?
    /// Labels picked, besides any the text names.
    public var labelIds: [String]
    /// Reminders, besides any the text asks for.
    public var reminders: [ReminderPick]

    public init(edit: TaskEdit = TaskEdit(), projectId: String? = nil, sectionId: String? = nil, labelIds: [String] = [], reminders: [ReminderPick] = []) {
        self.edit = edit
        self.projectId = projectId
        self.sectionId = sectionId
        self.labelIds = labelIds
        self.reminders = reminders
    }
}

/// The task quick add makes of [parsed] with [picks] over it. A time or a repeat whose date went
/// with the text it came from gets the date the text would have given it.
public func quickAddTask(
    _ parsed: QuickAddParse, picks: QuickAddPicks, labels: [LabelEntity], today: String,
    id: String = "", projectId: String = "", sectionId: String? = nil, parentId: String? = nil, order: String = ""
) -> TaskEntity {
    let typedLabels = parsed.labelNames.compactMap { name in labels.first { $0.name.lowercased() == name.lowercased() }?.id }
    var labelIds: [String] = []
    for id in picks.labelIds + typedLabels where !labelIds.contains(id) { labelIds.append(id) }
    var task = TaskEntity(
        id: id, projectId: projectId, sectionId: sectionId, parentId: parentId,
        content: parsed.content, priority: parsed.priority, dueDate: parsed.dueDate, dueTime: parsed.dueTime,
        deadlineDate: parsed.deadlineDate, recurrence: parsed.recurrence, durationMinutes: parsed.durationMinutes,
        order: order, labelIds: labelIds
    ).withFields(picks.edit.toJSON())
    if task.dueDate == nil {
        if let rule = task.recurrence {
            task.dueDate = (try? firstOccurrence(rule, today: today)) ?? today
        } else if task.dueTime != nil {
            task.dueDate = today
        }
    }
    return task
}

/// Every task write: the database changes at once, so the app works the same with or without a
/// server. While a server is [connected], the change also goes into the queue, with the values it
/// replaced, and [requestSync] sends it as soon as there's a network.
public final class TaskWrites: Sendable {
    private let db: ConatusDatabase
    private let connected: @Sendable () -> Bool
    private let today: @Sendable () -> LocalDate
    private let requestSync: @Sendable () -> Void
    /// Clears the reminder notifications of these tasks, once the phone completes, reschedules or deletes them.
    private let dismissReminders: @Sendable ([String]) async -> Void
    /// The account's date format, which decides how quick add reads numeric dates.
    private let dateFormat: @Sendable () -> String?
    /// The zone quick add's "remind me …" is read in: the phone's clock, whatever the account's time zone.
    private let reminderZone: @Sendable () -> TimeZone
    /// The account's time zone, which reminders set before a task's date are counted in.
    private let zone: @Sendable () -> TimeZone
    /// Quick add's reminders.
    private let remind: @Sendable (TaskEntity, ReminderPick) async throws -> Void

    public init(
        db: ConatusDatabase, connected: @escaping @Sendable () -> Bool, today: @escaping @Sendable () -> LocalDate,
        requestSync: @escaping @Sendable () -> Void, dateFormat: @escaping @Sendable () -> String? = { nil },
        dismissReminders: @escaping @Sendable ([String]) async -> Void = { _ in },
        reminderZone: @escaping @Sendable () -> TimeZone = { .current }, zone: @escaping @Sendable () -> TimeZone = { .current },
        remind: @escaping @Sendable (TaskEntity, ReminderPick) async throws -> Void = { _, _ in }
    ) {
        self.db = db
        self.connected = connected
        self.today = today
        self.requestSync = requestSync
        self.dateFormat = dateFormat
        self.dismissReminders = dismissReminders
        self.reminderZone = reminderZone
        self.zone = zone
        self.remind = remind
    }

    /// Queues a change, and does nothing without a server.
    private typealias Queue = (PendingChange) throws -> Int64?

    /// Runs [block] in one transaction. What it passes on goes to the server, and nowhere without one.
    private func write<T: Sendable>(_ block: @Sendable (Database, Queue) throws -> T) async throws -> T {
        let sending = connected()
        let result = try await db.write { db in try block(db) { change in sending ? try db.changes.add(change) : nil } }
        if sending { requestSync() }
        return result
    }

    private static func change(_ task: TaskEntity, _ kind: ChangeKind, _ body: JSONObject, _ summary: String, base: JSONObject? = nil) -> PendingChange {
        PendingChange(taskId: task.id, kind: kind, body: body.text, summary: summary, base: base?.text)
    }

    @discardableResult
    private func write(
        _ task: TaskEntity, _ kind: ChangeKind, _ body: JSONObject, _ summary: String, base: JSONObject? = nil,
        local: @escaping @Sendable (Database) throws -> Void
    ) async throws -> Int64? {
        try await write { db, queue in
            try local(db)
            return try queue(Self.change(task, kind, body, summary, base: base))
        }
    }

    /// Completing a repeating task names the date it completes, so a retry can't complete the next one too.
    private static func completion(_ task: TaskEntity) -> PendingChange {
        let occurrence = task.recurrence != nil ? task.dueDate : nil
        var body: JSONObject = ["completed": .bool(true)]
        if let occurrence { body["occurrence"] = .string(occurrence) }
        return change(task, .complete, body, "Complete “\(task.content)”", base: task.baseFor(occurrence != nil ? ["completed", "dueDate"] : ["completed"]))
    }

    /// A repeating task moves on to its next date here, exactly as the server will move it.
    public func complete(_ task: TaskEntity) async throws -> Completion {
        let repeating = task.recurrence != nil && task.dueDate != nil
        // Past its end date a repeating task is done for good, as on the server.
        var following: NextDate?
        if let rule = task.recurrence, let due = task.dueDate {
            following = (try? nextDate(rule, from: due, today: today().iso, endDate: task.recurrenceEndDate, recurrenceDay: task.recurrenceDay)) ?? nil
        }
        let next = following
        let now = nowInstant()
        let zone = zone()
        let result = try await write { db, queue -> Completion in
            // A repeating task never closes, so what waited for it is let go when it moves on.
            let released = next != nil ? try db.tasks.waitingFor(task.id) : []
            try db.tasks.upsert(released.map { other in other.with { $0.blockedBy.removeAll { $0 == task.id } } })
            // Completing a task completes its open sub-tasks too; moving a repeating one on reopens them.
            let alongside = cascaded(try db.tasks.inProject(task.projectId), with: task, completing: next == nil, repeating: repeating)
            let done = task.with {
                if let next {
                    $0.dueDate = next.dueDate
                    $0.recurrenceDay = next.recurrenceDay
                } else {
                    $0.isCompleted = true
                    $0.completedAt = now
                }
            }
            try db.tasks.upsert([done] + alongside.map { sub in sub.with { $0.isCompleted = next == nil; $0.completedAt = next == nil ? now : nil } })
            try db.moveReminders(of: done, zone: zone)
            return Completion(taskId: task.id, seq: try queue(Self.completion(task)), before: task, cascaded: alongside, released: released.map(\.id), movedOn: next != nil)
        }
        await dismissReminders(result.cascaded.map(\.id) + [task.id])
        return result
    }

    public func undo(_ completion: Completion) async throws {
        let before = completion.before
        let zone = zone()
        let disconnected = !connected()
        let reopened = try await write { db, queue -> TaskEntity? in
            guard let task = try db.tasks.get(try db.currentId(completion.taskId)) else { return nil }
            let queued = try completion.seq.flatMap { seq in try db.changes.forTask(task.id).first { $0.seq == seq } }
            // The sub-tasks as they were, by the id they have now.
            let checklist = try completion.cascaded.map { (id: try db.currentId($0.id), before: $0) }
            func heldAgain() throws -> [TaskEntity] {
                try completion.released.compactMap { try db.tasks.get(try db.currentId($0)) }
                    .filter { !$0.blockedBy.contains(task.id) }.map { held in held.with { $0.blockedBy.append(task.id) } }
            }
            // Not sent, so it's as if it never happened. Without a server that's always so.
            let unsent = queued.map { !$0.attempted || $0.failure != nil } ?? (completion.seq == nil && disconnected)
            if unsent {
                if let queued { try db.changes.delete(queued.seq) }
                let back = task.with {
                    $0.isCompleted = before.isCompleted
                    $0.completedAt = before.completedAt
                    $0.dueDate = before.dueDate
                    $0.recurrenceDay = before.recurrenceDay
                }
                let subs = try checklist.compactMap { id, sub in
                    try db.tasks.get(id)?.with { $0.isCompleted = sub.isCompleted; $0.completedAt = sub.completedAt }
                }
                try db.tasks.upsert(subs + [back])
                try db.tasks.upsert(try heldAgain())
                try db.moveReminders(of: back, zone: zone)
                return nil
            }
            guard before.recurrence != nil && !task.isCompleted else { return task }
            // It moved on to its next date: move it back, with its checklist and what waited for it.
            let edit = TaskEdit(dueDate: .init(before.dueDate))
            let back = edit.applied(to: task)
            try db.tasks.upsert([back])
            try db.moveReminders(of: back, zone: zone)
            _ = try queue(Self.change(task, .update, edit.toJSON(), "Edit “\(task.content)”", base: task.baseFor(["dueDate"])))
            let completed = Dictionary(checklist.filter { $0.before.isCompleted }.map { ($0.id, $0.before.completedAt) }, uniquingKeysWith: { first, _ in first })
            let subs = try db.descendants(task.id)
            let done = subs.filter { completed.keys.contains($0.id) }
            for sub in roots(subs, done) { _ = try queue(Self.completion(sub.with { $0.isCompleted = false })) }
            try db.tasks.upsert(done.map { sub in sub.with { $0.isCompleted = true; $0.completedAt = completed[sub.id] ?? nil } })
            for held in try heldAgain() {
                let change = TaskEdit(blockedBy: held.blockedBy)
                let base = held.with { $0.blockedBy.removeAll { $0 == task.id } }.baseFor(["blockedBy"])
                _ = try queue(Self.change(held, .update, change.toJSON(), "Edit “\(held.content)”", base: base))
                try db.tasks.upsert([held])
            }
            return nil
        }
        if let reopened { try await reopen(reopened) }
    }

    public func reopen(_ task: TaskEntity) async throws {
        try await write { db, queue in
            // The server reopens the sub-tasks completed with it and any completed parents; so does the phone.
            let rows = try db.tasks.inProject(task.projectId)
            let alongside = (cascaded(rows, with: task, completing: false) + completedAncestors(rows, of: task))
                .map { item in item.with { $0.isCompleted = false; $0.completedAt = nil } }
            // A completion that hasn't gone out yet is simply taken back.
            if let queued = try db.changes.forTask(task.id).last(where: { $0.kind == .complete && $0.failure == nil && !$0.attempted }) {
                try db.changes.delete(queued.seq)
                try db.tasks.upsert([task.withFields(JSONObject.parse(queued.base))] + alongside)
                return
            }
            _ = try queue(Self.change(task, .reopen, ["completed": .bool(false)], "Reopen “\(task.content)”", base: task.baseFor(["completed"])))
            try db.tasks.upsert([task.with { $0.isCompleted = false; $0.completedAt = nil }] + alongside)
        }
    }

    /// Moves a task to another project or section, at the end. As on the server, a sub-task moved
    /// on its own becomes a top-level task there, and its own sub-tasks come along.
    public func move(_ task: TaskEntity, projectId: String, sectionId: String?) async throws {
        if projectId == task.projectId && sectionId == task.sectionId { return }
        let body: JSONObject = ["projectId": .string(projectId), "sectionId": JSON(sectionId)]
        try await write(task, .update, body, "Move “\(task.content)”", base: task.baseFor(["projectId", "sectionId", "parentId"])) { db in
            let descendants = try db.descendants(task.id)
            let order = try db.orderAtEnd(projectId: projectId, sectionId: sectionId, parentId: nil)
            try db.tasks.upsert(
                [task.with { $0.projectId = projectId; $0.sectionId = sectionId; $0.parentId = nil; $0.order = order }] +
                    descendants.map { child in child.with { $0.projectId = projectId; $0.sectionId = sectionId } }
            )
        }
    }

    /// Drag and drop: puts a task right after [after] (or first, when nil) among the tasks in
    /// [sectionId] under [parentId], with [order] the key it takes on the phone. Its sub-tasks follow it.
    public func place(_ task: TaskEntity, sectionId: String?, parentId: String?, after: String?, order: String) async throws {
        let body: JSONObject = ["sectionId": JSON(sectionId), "parentId": JSON(parentId), "afterId": JSON(after)]
        try await write(task, .place, body, "Move “\(task.content)”", base: task.baseFor(["sectionId", "parentId"])) { db in
            let descendants = try db.descendants(task.id)
            // A sub-task is in its parent's section.
            let parent = try parentId.flatMap { try db.tasks.get($0) }
            let section = parent != nil ? parent!.sectionId : sectionId
            try db.tasks.upsert(
                [task.with { $0.sectionId = section; $0.parentId = parentId; $0.order = order }] +
                    descendants.map { child in child.with { $0.sectionId = section } }
            )
        }
    }

    public func update(_ task: TaskEntity, _ edit: TaskEdit) async throws {
        let body = edit.toJSON()
        let zone = zone()
        try await write(task, .update, body, "Edit “\(task.content)”", base: task.baseFor(body.keys)) { db in
            let edited = edit.applied(to: task)
            try db.tasks.upsert([edited])
            if edit.dueDate != nil || edit.dueTime != nil { try db.moveReminders(of: edited, zone: zone) }
        }
        if edit.dueDate != nil || edit.dueTime != nil { await dismissReminders([task.id]) }
    }

    public func setLabels(_ task: TaskEntity, _ labelIds: [String]) async throws {
        let body: JSONObject = ["labelIds": .array(labelIds.map(JSON.string))]
        try await write(task, .setLabels, body, "Change the labels of “\(task.content)”", base: task.baseFor(["labelIds"])) { db in
            try db.tasks.upsert([task.with { $0.labelIds = labelIds }])
        }
    }

    /// Moves a task and its sub-tasks to Trash, as the server does.
    public func delete(_ task: TaskEntity) async throws -> Deletion {
        let result = Mutex<(dropped: [PendingChange], descendants: [TaskEntity])>(([], []))
        // Queued changes to tasks the server never had are dropped: nothing needs sending.
        let dropUnsent: @Sendable (Database) throws -> Void = { db in
            let descendants = try db.descendants(task.id)
            var dropped: [PendingChange] = []
            for unsent in ([task] + descendants).filter({ $0.id.isLocalId }) {
                dropped += try db.changes.forTask(unsent.id)
                try db.changes.deleteFrom(unsent.id, fromSeq: 0)
            }
            let now = deletionTime(subtree(try db.tasks.inProject(task.projectId), of: task.id))
            try db.tasks.upsert(([task] + descendants).map { item in item.with { $0.deletedAt = now } })
            result.withLock { $0 = (dropped, descendants) }
        }
        if task.id.isLocalId {
            try await db.write(dropUnsent)
            let (dropped, descendants) = result.withLock { $0 }
            await dismissReminders(descendants.map(\.id) + [task.id])
            return Deletion(task: task, seq: nil, dropped: dropped, descendants: descendants)
        }
        let seq = try await write(task, .delete, JSONObject(), "Delete “\(task.content)”", local: dropUnsent)
        let (dropped, descendants) = result.withLock { $0 }
        await dismissReminders(descendants.map(\.id) + [task.id])
        return Deletion(task: task, seq: seq, dropped: dropped, descendants: descendants)
    }

    /// Takes back a delete that's still queued, or restores the task from the server's Trash.
    public func undo(_ deletion: Deletion) async throws {
        let putBack: @Sendable (Database) throws -> Void = { db in
            try db.tasks.upsert([deletion.task] + deletion.descendants)
            for change in deletion.dropped { try db.changes.add(change) }
        }
        if let seq = deletion.seq {
            let stillQueued = try await db.write { db -> Bool in
                guard try db.changes.forTask(deletion.task.id).contains(where: { $0.seq == seq }) else { return false }
                try db.changes.delete(seq)
                try putBack(db)
                return true
            }
            if !stillQueued {
                try await write(deletion.task, .restore, JSONObject(), "Restore “\(deletion.task.content)”", local: putBack)
            }
        } else {
            try await db.write(putBack)
        }
        if !deletion.dropped.isEmpty { requestSync() }
    }

    /// Brings a task back from Trash with the sub-tasks that went with it. The ones the server never
    /// had are created again, since their creates were dropped when they were deleted.
    public func restore(_ task: TaskEntity) async throws {
        let sending = connected()
        try await write { db, queue in
            let rows = try db.tasks.inProject(task.projectId)
            // Its place, unless a sibling that stayed has it by now.
            let taken = rows.filter { $0.deletedAt == nil && $0.parentId == task.parentId && (task.parentId != nil || $0.sectionId == task.sectionId) }.map(\.order)
            let order = taken.contains(task.order) ? keyAfter(taken) : task.order
            let back = ([task.with { $0.order = order }] + deletedTogether(rows, with: task)).map { item in item.with { $0.deletedAt = nil } }
            try db.tasks.upsert(back)
            if !task.id.isLocalId { _ = try queue(Self.change(task, .restore, JSONObject(), "Restore “\(task.content)”")) }
            if sending { try Self.queueCreates(db, back.filter(\.id.isLocalId)) }
        }
    }

    /// Reads [text] as the server would and adds the task at the end of where it goes: the project
    /// it names, else [projectId] and [sectionId] (or under [parentId], for a sub-task), else the Inbox.
    /// [picks] are the choices made by tapping, which win over the text.
    @discardableResult
    public func quickAdd(
        _ text: String, projectId: String? = nil, sectionId: String? = nil, parentId: String? = nil, picks: QuickAddPicks = QuickAddPicks()
    ) async throws -> TaskEntity {
        let todayISO = today().iso
        let queue = connected()
        let format = dateFormat()
        let (task, parsed) = try await db.write { db -> (TaskEntity, QuickAddParse) in
            let projects = try db.projects.all().filter { $0.isOpen && $0.access.canEdit }
            let labels = try db.labels.all()
            // A sub-task always goes in its parent's project, so the text can't name another.
            let parsed = parseQuickAdd(text, today: todayISO, projectNames: parentId == nil ? projects.map(\.name) : [], labelNames: labels.map(\.name), dateFormat: format)
            let named = parsed.projectName.flatMap { name in projects.first { $0.name.lowercased() == name.lowercased() } }
            let picked = picks.projectId.flatMap { id in projects.first { $0.id == id } }
            let project = try picked ?? named ?? projects.first { $0.id == projectId } ?? db.inbox()
            // Naming or picking another place takes the task out of the section or parent it was added from.
            let here = project.id == projectId && (picked == nil || picks.sectionId == sectionId)
            let parent = try here ? parentId.flatMap { try db.tasks.get($0) } : nil
            let section = parent != nil ? parent!.sectionId : picked != nil ? picks.sectionId : here ? sectionId : nil
            let task = quickAddTask(
                parsed, picks: picks, labels: labels, today: todayISO,
                id: newLocalId(), projectId: project.id, sectionId: section, parentId: parent?.id,
                order: try db.orderAtEnd(projectId: project.id, sectionId: section, parentId: parent?.id)
            )
            try db.tasks.upsert([task])
            // In the same transaction, so nothing ever sees the new task without its queued create.
            if queue { try Self.queueCreates(db, [task]) }
            return (task, parsed)
        }
        if queue { requestSync() }
        let typed = [parsed.reminderAt.flatMap { localTimeToMillis($0, zone: reminderZone()) }.map(ReminderPick.at), parsed.reminderOffset.map(ReminderPick.before)].compactMap(\.self)
        var reminders: [ReminderPick] = []
        for pick in typed + picks.reminders where !reminders.contains(pick) { reminders.append(pick) }
        for pick in reminders { try await remind(task, pick) }
        return task
    }

    /// Sends the tasks made on this phone before it was connected to the server.
    public func upload() async throws {
        let queue = connected()
        try await db.write { db in
            if queue { try Self.queueCreates(db, try db.tasks.unsent()) }
        }
        if queue { requestSync() }
    }

    /// Or removes them from the phone, when they shouldn't go into the account.
    public func dropUnsent() async throws {
        try await db.write { db in try db.tasks.delete(try db.tasks.unsent().map(\.id)) }
    }

    /// Queues the server's creates for tasks made on the phone, with their labels, in [uploadOrder].
    private static func queueCreates(_ db: Database, _ tasks: [TaskEntity]) throws {
        let (creates, completes) = uploadOrder(tasks)
        for task in creates { try queueCreate(db, task) }
        // After every create, since a task can wait for one made after it.
        for task in creates where !task.blockedBy.isEmpty {
            let base = task.with { $0.blockedBy = [] }.baseFor(["blockedBy"])
            try db.changes.add(change(task, .update, TaskEdit(blockedBy: task.blockedBy).toJSON(), "Edit “\(task.content)”", base: base))
        }
        for task in completes { try db.changes.add(completion(task.with { $0.isCompleted = false })) }
    }

    private static func queueCreate(_ db: Database, _ task: TaskEntity) throws {
        var body = JSONObject()
        body["projectId"] = .string(task.projectId)
        if let parentId = task.parentId { body["parentId"] = .string(parentId) }
        // Under a parent the server puts a task in the parent's section.
        if let sectionId = task.sectionId, task.parentId == nil { body["sectionId"] = .string(sectionId) }
        body["content"] = .string(task.content)
        if !task.description.isEmpty { body["description"] = .string(task.description) }
        body["priority"] = .int(task.priority)
        if let dueDate = task.dueDate { body["dueDate"] = .string(dueDate) }
        if let dueTime = task.dueTime { body["dueTime"] = .string(dueTime) }
        if let recurrence = task.recurrence { body["recurrence"] = .string(recurrence) }
        if let end = task.recurrenceEndDate { body["recurrenceEndDate"] = .string(end) }
        if let deadline = task.deadlineDate { body["deadlineDate"] = .string(deadline) }
        if let duration = task.durationMinutes { body["durationMinutes"] = .int(duration) }
        try db.changes.add(PendingChange(taskId: task.id, kind: .create, body: body.text, summary: "Add “\(task.content)”", idempotencyKey: UUID().uuidString.lowercased()))
        // The server creates a task without labels and open, so those follow as changes of their own.
        if !task.labelIds.isEmpty {
            let labels: JSONObject = ["labelIds": .array(task.labelIds.map(JSON.string))]
            let base = task.with { $0.labelIds = [] }.baseFor(["labelIds"])
            try db.changes.add(PendingChange(taskId: task.id, kind: .setLabels, body: labels.text, summary: "Label “\(task.content)”", base: base.text))
        }
    }
}

/// Sends queued changes in order, handles the server's answers and settles conflicts.
public final class Outbox: Sendable {
    private let db: ConatusDatabase
    private let aliases = Mutex<[String: String]>([:])

    public init(db: ConatusDatabase) { self.db = db }

    /// The server id something made on this phone took, so an open screen can follow it.
    public func renamedTo(_ localId: String) -> String? { aliases.withLock { $0[localId] } }

    public func push(_ api: ConatusAPI) async throws -> PushResult {
        while true {
            let (changes, conflicted) = try await db.read { db in (try db.changes.all(), Set(try db.conflicts.all().map(\.taskId))) }
            guard let change = nextToSend(changes, conflicted: conflicted) else { return .done }
            switch await send(api, change) {
            case let .sent(createdId):
                try await db.write { db in
                    try db.changes.delete(change.seq)
                    if let createdId { try self.adopt(db, change.target, change.taskId, createdId) }
                }
            case let .rejected(reason):
                try await db.write { try $0.changes.setFailure(change.seq, reason) }
            case .tryLater:
                return .tryLater
            case .signedOut:
                return .signedOut
            }
        }
    }

    public func retry(_ change: PendingChange) async throws {
        try await db.write { try $0.changes.setFailure(change.seq, nil) }
    }

    /// Drops a rejected change and everything queued after it for that item, then puts the
    /// server's version of a task back (or removes it, if the server doesn't have it).
    public func discard(_ change: PendingChange, api: ConatusAPI) async throws {
        let local = change.taskId.isLocalId
        try await db.write { db in
            try db.changes.deleteFrom(change.taskId, fromSeq: change.seq)
            guard local else { return }
            switch change.target {
            case .task: try db.tasks.delete([change.taskId])
            // The next sync replaces the whole list, now that nothing queued holds this one back.
            case .project: try db.projects.delete(change.taskId)
            case .section: try db.sections.delete([change.taskId])
            case .label: try db.labels.delete(change.taskId)
            // Task details fetch a task's comments and reminders again when they open.
            case .comment: try db.comments.delete(change.taskId)
            case .reminder: try db.reminders.delete(change.taskId)
            case .filter: try db.filters.delete(change.taskId)
            }
        }
        guard change.target == .task, !local else { return }
        do {
            let task = try await api.task(change.taskId).toEntity()
            try await db.write { try $0.tasks.upsert([task]) }
        } catch let error as HTTPError where error.status == 404 || error.status == 403 {
            try await db.write { try $0.tasks.delete([change.taskId]) }
        }
    }

    /// Keeps this phone's version: its changes go out and replace the other device's.
    public func keepMine(_ conflict: Conflict) async throws {
        try await db.write { db in
            let mine = try db.changes.forTask(conflict.taskId)
            if conflict.deleted {
                // Bring the task back from Trash first, then send the phone's changes after it.
                for change in mine { try db.changes.delete(change.seq) }
                try db.changes.add(PendingChange(taskId: conflict.taskId, kind: .restore, body: "{}", summary: "Restore a task"))
                // A restore already queued from Trash is the one above; sending it twice fails the second.
                for change in mine where change.kind != .restore { try db.changes.add(change) }
            } else {
                // The other device's values become the base, so the next sync sees no conflict.
                let theirs = JSONObject.parse(conflict.theirs)
                for change in mine {
                    let base = JSONObject.parse(change.base)
                    if !base.keys.contains(where: theirs.contains) { continue }
                    // The server skips a completion of a date the task isn't on, so this one completes theirs.
                    var body = JSONObject.parse(change.body)
                    let moved = body.contains("occurrence") && theirs["dueDate"]?.stringValue != nil
                    if moved { body["occurrence"] = theirs["dueDate"] }
                    let kept = moved ? body.text : change.body
                    try db.changes.update(change.with { $0.body = kept; $0.base = base.merging(theirs.filterKeys(base.contains)).text })
                }
            }
            try db.conflicts.delete(conflict.taskId)
        }
    }

    /// Takes the other device's version of the fields both changed, and drops the phone's changes to them.
    public func keepTheirs(_ conflict: Conflict) async throws {
        try await db.write { db in
            let mine = try db.changes.forTask(conflict.taskId)
            if conflict.deleted {
                for change in mine { try db.changes.delete(change.seq) }
                try db.tasks.delete([conflict.taskId])
            } else {
                let theirs = JSONObject.parse(conflict.theirs)
                for change in mine {
                    let body = JSONObject.parse(change.body)
                    let base = JSONObject.parse(change.base)
                    if !(body.keys + base.keys).contains(where: theirs.contains) { continue }
                    let rest = body.removing(theirs.keys)
                    // A completion or a labels change is one act: it goes as a whole.
                    if change.kind == .update && !rest.isEmpty {
                        try db.changes.update(change.with { $0.body = rest.text; $0.base = base.removing(theirs.keys).text })
                    } else {
                        try db.changes.delete(change.seq)
                    }
                }
                if let task = try db.tasks.get(conflict.taskId) { try db.tasks.upsert([task.withFields(theirs)]) }
            }
            try db.conflicts.delete(conflict.taskId)
        }
    }

    /// The Inbox made on the phone before a server was connected becomes the account's Inbox.
    func adoptProject(_ db: Database, _ localId: String, _ serverId: String) throws {
        try db.tasks.moveProject(localId, serverId)
        try db.sections.moveProject(localId, serverId)
        try db.comments.renameProject(localId, serverId)
        try db.changes.replaceInBodies("\"\(localId)\"", "\"\(serverId)\"")
        try db.projects.delete(localId)
    }

    /// What the phone made now has the server's id: it's renamed everywhere it's named, keeping
    /// what the phone shows, and changes queued after the create follow it.
    private func adopt(_ db: Database, _ target: ChangeTarget, _ localId: String, _ serverId: String) throws {
        aliases.withLock { $0[localId] = serverId }
        switch target {
        case .task:
            try db.tasks.renameId(localId, serverId)
            try db.tasks.renameParent(localId, serverId)
            try db.tasks.renameBlocker(localId, serverId)
            try db.comments.renameTask(localId, serverId)
            try db.reminders.renameTask(localId, serverId)
            try db.renamedIds.add(localId, serverId)
        case .project:
            try db.projects.renameId(localId, serverId)
            try db.projects.renameParent(localId, serverId)
            try db.tasks.moveProject(localId, serverId)
            try db.sections.moveProject(localId, serverId)
            try db.comments.renameProject(localId, serverId)
        case .section:
            try db.sections.renameId(localId, serverId)
            try db.tasks.renameSection(localId, serverId)
        case .label:
            try db.labels.renameId(localId, serverId)
            try db.tasks.renameLabel(localId, serverId)
        case .comment:
            try db.comments.renameId(localId, serverId)
        case .reminder:
            try db.reminders.renameId(localId, serverId)
            try db.renamedIds.add(localId, serverId)
        case .filter:
            try db.filters.renameId(localId, serverId)
        }
        try db.changes.renameTask(localId, serverId)
        try db.changes.replaceInBodies("\"\(localId)\"", "\"\(serverId)\"")
    }

    private func send(_ api: ConatusAPI, _ change: PendingChange) async -> SendOutcome {
        let id = change.taskId
        let body = change.body
        do {
            switch (change.target, change.kind) {
            case (.task, .create): return .sent(createdId: try await api.createTask(idempotencyKey: change.idempotencyKey ?? UUID().uuidString, body: body).id)
            case (.task, .delete): try await api.deleteTask(id)
            case (.task, .restore): try await api.restoreTask(id)
            case (.task, _):
                if change.kind == .complete, !change.attempted, JSONObject.parse(body).contains("occurrence") {
                    try await db.write { try $0.changes.setAttempted(change.seq) }
                }
                try await api.updateTask(id, body: body)
            case (.project, .create): return .sent(createdId: try await api.createProject(idempotencyKey: change.idempotencyKey, body: body).id)
            case (.project, .delete): try await api.deleteProject(id)
            case (.project, .restore): try await api.restoreProject(id)
            case (.project, _): try await api.updateProject(id, body: body)
            case (.section, .create): return .sent(createdId: try await api.createSection(idempotencyKey: change.idempotencyKey, body: body).id)
            case (.section, .delete): try await api.deleteSection(id)
            case (.section, _): try await api.updateSection(id, body: body)
            case (.label, .create): return .sent(createdId: try await api.createLabel(idempotencyKey: change.idempotencyKey, body: body).id)
            case (.label, .delete): try await api.deleteLabel(id)
            case (.label, _): try await api.updateLabel(id, body: body)
            case (.comment, .create): return .sent(createdId: try await api.createComment(body: body).id)
            case (.comment, .delete): try await api.deleteComment(id)
            case (.comment, _): try await api.updateComment(id, body: body)
            case (.reminder, .create): return .sent(createdId: try await createReminder(api, change).id)
            case (.reminder, .delete): try await api.deleteReminder(id)
            case (.reminder, _):
                // Marking one seen that's gone from the server isn't worth asking about.
                do {
                    try await api.updateReminder(id, body: body)
                } catch let error as HTTPError where error.status == 404 {}
            case (.filter, .create): return .sent(createdId: try await api.createFilter(idempotencyKey: change.idempotencyKey, body: body).id)
            case (.filter, .delete): try await api.deleteFilter(id)
            case (.filter, _): try await api.updateFilter(id, body: body)
            }
            return .sent()
        } catch let error as HTTPError {
            return outcomeFor(change.kind, status: error.status, serverMessage: error.serverMessage, hasRetryAfter: error.retryAfter != nil)
        } catch {
            return .tryLater
        }
    }
    /// Servers before relative reminders only take a time, so there the reminder rings at the one the phone worked out and stays there.
    private func createReminder(_ api: ConatusAPI, _ change: PendingChange) async throws -> CreatedDTO {
        do {
            return try await api.createReminder(body: change.body)
        } catch let error as HTTPError where error.status == 400 {
            var body = JSONObject.parse(change.body)
            let reminder = try await db.read { db -> ReminderEntity? in
                guard let reminder = try db.reminders.get(change.taskId), try db.tasks.get(reminder.taskId)?.dueDate != nil else { return nil }
                return reminder
            }
            guard body.contains("offsetMinutes"), let reminder else { throw error }
            body["offsetMinutes"] = nil
            body["remindAt"] = .string(instantString(millis: reminder.remindAt))
            return try await api.createReminder(body: body.text)
        }
    }
}
