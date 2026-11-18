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
        } else if change.body.contains("\"\(localIdPrefix)") {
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

    public init(
        content: String? = nil, description: String? = nil, priority: Int? = nil, dueDate: Field<String>? = nil, dueTime: Field<String>? = nil,
        deadlineDate: Field<String>? = nil, durationMinutes: Field<Int>? = nil, recurrence: Field<String>? = nil
    ) {
        self.content = content
        self.description = description
        self.priority = priority
        self.dueDate = dueDate
        self.dueTime = dueTime
        self.deadlineDate = deadlineDate
        self.durationMinutes = durationMinutes
        self.recurrence = recurrence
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
        return body
    }

    public func applied(to task: TaskEntity) -> TaskEntity { task.withFields(toJSON()) }

    /// This edit with [next] made after it.
    public func then(_ next: TaskEdit) -> TaskEdit {
        TaskEdit(
            content: next.content ?? content, description: next.description ?? description, priority: next.priority ?? priority,
            dueDate: next.dueDate ?? dueDate, dueTime: next.dueTime ?? dueTime, deadlineDate: next.deadlineDate ?? deadlineDate,
            durationMinutes: next.durationMinutes ?? durationMinutes, recurrence: next.recurrence ?? recurrence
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

/// A completed task that can still be undone. [seq] is its queued change; [cascaded] the sub-tasks it completed.
public struct Completion: Sendable {
    public var taskId: String
    public var seq: Int64?
    public var before: TaskEntity
    public var cascaded: [String]
}

public extension Database {
    /// The Inbox, made on the phone when there's none yet (no server, or not synced yet).
    func inbox() throws -> ProjectEntity {
        if let inbox = try projects.inbox() { return inbox }
        let inbox = ProjectEntity(id: localIdPrefix + "inbox", name: "Inbox", isInbox: true)
        try projects.upsert([inbox])
        return inbox
    }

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
    /// Reminders in epoch milliseconds, besides any the text asks for.
    public var reminders: [Int64]

    public init(edit: TaskEdit = TaskEdit(), projectId: String? = nil, sectionId: String? = nil, labelIds: [String] = [], reminders: [Int64] = []) {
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
    var task = picks.edit.applied(to: TaskEntity(
        id: id, projectId: projectId, sectionId: sectionId, parentId: parentId,
        content: parsed.content, priority: parsed.priority, dueDate: parsed.dueDate, dueTime: parsed.dueTime,
        deadlineDate: parsed.deadlineDate, recurrence: parsed.recurrence, durationMinutes: parsed.durationMinutes,
        order: order, labelIds: labelIds
    ))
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
    /// Quick add's reminders: the new task and when, in epoch milliseconds.
    private let remind: @Sendable (TaskEntity, Int64) async throws -> Void

    public init(
        db: ConatusDatabase, connected: @escaping @Sendable () -> Bool, today: @escaping @Sendable () -> LocalDate,
        requestSync: @escaping @Sendable () -> Void, dateFormat: @escaping @Sendable () -> String? = { nil },
        dismissReminders: @escaping @Sendable ([String]) async -> Void = { _ in },
        reminderZone: @escaping @Sendable () -> TimeZone = { .current },
        remind: @escaping @Sendable (TaskEntity, Int64) async throws -> Void = { _, _ in }
    ) {
        self.db = db
        self.connected = connected
        self.today = today
        self.requestSync = requestSync
        self.dateFormat = dateFormat
        self.dismissReminders = dismissReminders
        self.reminderZone = reminderZone
        self.remind = remind
    }

    @discardableResult
    private func write(
        _ task: TaskEntity, _ kind: ChangeKind, _ body: JSONObject, _ summary: String, base: JSONObject? = nil,
        local: @escaping @Sendable (Database) throws -> Void
    ) async throws -> Int64? {
        let queue = connected()
        let seq = try await db.write { db -> Int64? in
            try local(db)
            guard queue else { return nil }
            return try db.changes.add(PendingChange(taskId: task.id, kind: kind, body: body.text, summary: summary, base: base?.text))
        }
        if queue { requestSync() }
        return seq
    }

    /// A repeating task moves on to its next date here, exactly as the server will move it.
    public func complete(_ task: TaskEntity) async throws -> Completion {
        // Past its end date a repeating task is done for good, as on the server.
        var next: String?
        if let rule = task.recurrence, let due = task.dueDate {
            next = (try? nextOccurrenceWithinEnd(rule, from: due, today: today().iso, endDate: task.recurrenceEndDate)) ?? nil
        }
        let now = nowInstant()
        let base = task.baseFor(next != nil ? ["completed", "dueDate"] : ["completed"])
        let moved = next
        let cascaded = Mutex<[String]>([])
        let seq = try await write(task, .complete, ["completed": .bool(true)], "Complete “\(task.content)”", base: base) { db in
            let done = moved.map { date in task.with { $0.dueDate = date } } ?? task.with { $0.isCompleted = true; $0.completedAt = now }
            // Completing a task completes its open sub-tasks too, as on the server.
            let open = moved == nil ? try db.descendants(task.id).filter { !$0.isCompleted } : []
            try db.tasks.upsert([done] + open.map { child in child.with { $0.isCompleted = true; $0.completedAt = now } })
            cascaded.withLock { $0 = open.map(\.id) }
        }
        let alongside = cascaded.withLock { $0 }
        await dismissReminders(alongside + [task.id])
        return Completion(taskId: task.id, seq: seq, before: task, cascaded: alongside)
    }

    public func undo(_ completion: Completion) async throws {
        guard let task = try await db.read({ try $0.tasks.get(completion.taskId) }) else { return }
        let before = completion.before
        if let seq = completion.seq, try await db.read({ try $0.changes.forTask(task.id).contains { $0.seq == seq } }) {
            try await db.write { db in
                try db.changes.delete(seq)
                try db.tasks.upsert([task.with { $0.isCompleted = before.isCompleted; $0.completedAt = before.completedAt; $0.dueDate = before.dueDate }])
                try Self.reopenLocally(db, completion.cascaded)
            }
        } else if before.recurrence != nil && !task.isCompleted {
            // It moved on to its next date: move it back.
            try await update(task, TaskEdit(dueDate: .init(before.dueDate)))
        } else {
            try await reopen(task)
        }
    }

    private static func reopenLocally(_ db: Database, _ ids: [String]) throws {
        try db.tasks.upsert(try ids.compactMap { try db.tasks.get($0) }.map { task in task.with { $0.isCompleted = false; $0.completedAt = nil } })
    }

    private static func completedAncestors(_ db: Database, _ task: TaskEntity) throws -> [String] {
        var out: [String] = []
        var parentId = task.parentId
        while let id = parentId, !out.contains(id) {
            guard let parent = try db.tasks.get(id) else { break }
            if parent.isCompleted { out.append(parent.id) }
            parentId = parent.parentId
        }
        return out
    }

    public func reopen(_ task: TaskEntity) async throws {
        // The server reopens the sub-tasks completed with it and any completed parents; so does the phone.
        let taken = try await db.write { db -> Bool in
            let alongside = try db.descendants(task.id).filter(\.isCompleted).map(\.id) + Self.completedAncestors(db, task)
            // A completion that hasn't gone out yet is simply taken back.
            guard let queued = try db.changes.forTask(task.id).last(where: { $0.kind == .complete && $0.failure == nil }) else { return false }
            try db.changes.delete(queued.seq)
            try db.tasks.upsert([task.withFields(JSONObject.parse(queued.base))])
            try Self.reopenLocally(db, alongside)
            return true
        }
        if taken { return }
        try await write(task, .reopen, ["completed": .bool(false)], "Reopen “\(task.content)”", base: task.baseFor(["completed"])) { db in
            let alongside = try db.descendants(task.id).filter(\.isCompleted).map(\.id) + Self.completedAncestors(db, task)
            try db.tasks.upsert([task.with { $0.isCompleted = false; $0.completedAt = nil }])
            try Self.reopenLocally(db, alongside)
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
            try db.tasks.upsert(
                [task.with { $0.sectionId = sectionId; $0.parentId = parentId; $0.order = order }] +
                    descendants.map { child in child.with { $0.sectionId = sectionId } }
            )
        }
    }

    public func update(_ task: TaskEntity, _ edit: TaskEdit) async throws {
        let body = edit.toJSON()
        try await write(task, .update, body, "Edit “\(task.content)”", base: task.baseFor(body.keys)) { db in
            try db.tasks.upsert([edit.applied(to: task)])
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
        let now = nowInstant()
        let result = Mutex<(dropped: [PendingChange], descendants: [TaskEntity])>(([], []))
        // Queued changes to tasks the server never had are dropped: nothing needs sending.
        let dropUnsent: @Sendable (Database) throws -> Void = { db in
            let descendants = try db.descendants(task.id)
            var dropped: [PendingChange] = []
            for unsent in ([task] + descendants).filter({ $0.id.isLocalId }) {
                dropped += try db.changes.forTask(unsent.id)
                try db.changes.deleteFrom(unsent.id, fromSeq: 0)
            }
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

    /// Brings a task back from Trash with the sub-tasks that went with it. One the server never had
    /// is created again, since its create was dropped when it was deleted.
    public func restore(_ task: TaskEntity) async throws {
        let back = try await db.read { db -> [TaskEntity] in
            var subtree: [TaskEntity] = []
            var level = try db.tasks.deletedChildren(task.id)
            while !level.isEmpty {
                subtree += level
                level = try level.flatMap { try db.tasks.deletedChildren($0.id) }
            }
            return ([task] + subtree).map { item in item.with { $0.deletedAt = nil } }
        }
        if task.id.isLocalId {
            let queue = connected()
            try await db.write { db in
                try db.tasks.upsert(back)
                if queue { try Self.queueCreates(db, back) }
            }
            if queue { requestSync() }
            return
        }
        try await write(task, .restore, JSONObject(), "Restore “\(task.content)”") { try $0.tasks.upsert(back) }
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
        let (task, reminderAt) = try await db.write { db -> (TaskEntity, String?) in
            let projects = try db.projects.all()
            let labels = try db.labels.all()
            let parsed = parseQuickAdd(text, today: todayISO, projectNames: projects.map(\.name), labelNames: labels.map(\.name), dateFormat: format)
            let named = parsed.projectName.flatMap { name in projects.first { $0.name.lowercased() == name.lowercased() } }
            let picked = picks.projectId.flatMap { id in projects.first { $0.id == id } }
            let project = try picked ?? named ?? projects.first { $0.id == projectId } ?? db.inbox()
            // Naming or picking another place takes the task out of the section or parent it was added from.
            let here = project.id == projectId && (picked == nil || picks.sectionId == sectionId)
            let section = picked != nil ? picks.sectionId : here ? sectionId : nil
            let parent = here ? parentId : nil
            let task = quickAddTask(
                parsed, picks: picks, labels: labels, today: todayISO,
                id: newLocalId(), projectId: project.id, sectionId: section, parentId: parent,
                order: try db.orderAtEnd(projectId: project.id, sectionId: section, parentId: parent)
            )
            try db.tasks.upsert([task])
            // In the same transaction, so nothing ever sees the new task without its queued create.
            if queue { try Self.queueCreates(db, [task]) }
            return (task, parsed.reminderAt)
        }
        if queue { requestSync() }
        var reminders: [Int64] = []
        for at in [reminderAt.flatMap { localTimeToMillis($0, zone: reminderZone()) }].compactMap({ $0 }) + picks.reminders where !reminders.contains(at) {
            reminders.append(at)
        }
        for at in reminders { try await remind(task, at) }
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
        for task in completes {
            try db.changes.add(PendingChange(taskId: task.id, kind: .complete, body: #"{"completed":true}"#, summary: "Complete “\(task.content)”", base: #"{"completed":false}"#))
        }
    }

    private static func queueCreate(_ db: Database, _ task: TaskEntity) throws {
        var body = JSONObject()
        body["projectId"] = .string(task.projectId)
        if let parentId = task.parentId { body["parentId"] = .string(parentId) }
        if let sectionId = task.sectionId { body["sectionId"] = .string(sectionId) }
        body["content"] = .string(task.content)
        if !task.description.isEmpty { body["description"] = .string(task.description) }
        body["priority"] = .int(task.priority)
        if let dueDate = task.dueDate { body["dueDate"] = .string(dueDate) }
        if let dueTime = task.dueTime { body["dueTime"] = .string(dueTime) }
        if let recurrence = task.recurrence { body["recurrence"] = .string(recurrence) }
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
                    try db.changes.update(change.with { $0.base = base.merging(theirs.filterKeys(base.contains)).text })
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
            case (.task, _): try await api.updateTask(id, body: body)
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
            case (.reminder, .create): return .sent(createdId: try await api.createReminder(body: body).id)
            case (.reminder, .delete): try await api.deleteReminder(id)
            case (.reminder, _):
                // Marking one seen that's gone from the server isn't worth asking about.
                do {
                    try await api.updateReminder(id, body: body)
                } catch let error as HTTPError where error.status == 404 {}
            }
            return .sent()
        } catch let error as HTTPError {
            return outcomeFor(change.kind, status: error.status, serverMessage: error.serverMessage, hasRetryAfter: error.retryAfter != nil)
        } catch {
            return .tryLater
        }
    }
}
