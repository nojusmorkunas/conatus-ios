import Foundation
import GRDB
import Synchronization

/// Writes to projects, sections, labels and filters, which work offline like task writes: the database
/// first, then (with a server) the queue. They have no conflict check: the last change to reach
/// the server wins, as renames and colours rarely clash. A port of Android's ListWrites.kt.
public final class ListWrites: Sendable {
    private let db: ConatusDatabase
    private let connected: @Sendable () -> Bool
    private let requestSync: @Sendable () -> Void

    public init(db: ConatusDatabase, connected: @escaping @Sendable () -> Bool, requestSync: @escaping @Sendable () -> Void) {
        self.db = db
        self.connected = connected
        self.requestSync = requestSync
    }

    private func write(
        _ target: ChangeTarget, _ id: String, _ kind: ChangeKind, _ body: JSONObject, _ summary: String,
        local: @escaping @Sendable (Database) throws -> Void
    ) async throws {
        let queue = connected()
        try await db.write { db in
            try local(db)
            if queue { try db.changes.add(Self.change(target, id, kind, body, summary)) }
        }
        if queue { requestSync() }
    }

    // A create carries a key, so a retry after a lost response can't make a second copy.
    private static func change(_ target: ChangeTarget, _ id: String, _ kind: ChangeKind, _ body: JSONObject, _ summary: String) -> PendingChange {
        PendingChange(
            taskId: id, kind: kind, body: body.text, summary: summary,
            idempotencyKey: kind == .create ? UUID().uuidString.lowercased() : nil, target: target
        )
    }

    private static func projectBody(_ name: String, _ color: String, _ icon: String?, _ parentId: String?) -> JSONObject {
        var body: JSONObject = ["name": .string(name), "color": .string(color)]
        if let icon { body["icon"] = .string(icon) }
        if let parentId { body["parentId"] = .string(parentId) }
        return body
    }

    private static func sectionBody(_ projectId: String, _ name: String) -> JSONObject {
        ["projectId": .string(projectId), "name": .string(name)]
    }

    private static func labelBody(_ name: String, _ color: String) -> JSONObject {
        ["name": .string(name), "color": .string(color)]
    }

    private static func filterBody(_ name: String, _ query: String) -> JSONObject {
        ["name": .string(name), "query": .string(query)]
    }

    /// Sends the projects, sections, labels and filters made on this phone before it was connected, ahead
    /// of the tasks in them. Parent projects go before their sub-projects.
    public func upload() async throws {
        try await db.write { db in
            let projects = try db.projects.unsent()
            let local = Set(projects.map(\.id))
            func depth(_ project: ProjectEntity) -> Int {
                guard let parent = project.parentId, local.contains(parent), let above = projects.first(where: { $0.id == parent }) else { return 0 }
                return 1 + depth(above)
            }
            for project in projects.stableSorted(by: { depth($0) < depth($1) }) {
                try db.changes.add(Self.change(.project, project.id, .create, Self.projectBody(project.name, project.color, project.icon, project.parentId), "Add the project “\(project.name)”"))
            }
            // A label the account already has is reused, instead of making a second with the same name.
            let existing = Dictionary(try db.labels.all().filter { !$0.id.isLocalId }.map { ($0.name.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
            for label in try db.labels.unsent() {
                if let same = existing[label.name.lowercased()] {
                    try db.tasks.renameLabel(label.id, same.id)
                    try db.labels.delete(label.id)
                } else {
                    try db.changes.add(Self.change(.label, label.id, .create, Self.labelBody(label.name, label.color), "Add the label “\(label.name)”"))
                }
            }
            for section in try db.sections.unsent().stableSorted(by: { $0.order < $1.order }) {
                try db.changes.add(Self.change(.section, section.id, .create, Self.sectionBody(section.projectId, section.name), "Add the section “\(section.name)”"))
            }
            for filter in try db.filters.unsent().stableSorted(by: { $0.order < $1.order }) {
                try db.changes.add(Self.change(.filter, filter.id, .create, Self.filterBody(filter.name, filter.query), "Add the filter “\(filter.name)”"))
            }
        }
        requestSync()
    }

    /// Or removes them from the phone, with the tasks in those projects.
    public func dropUnsent() async throws {
        try await db.write { db in
            for project in try db.projects.unsent() {
                try db.tasks.delete(try db.tasks.inProject(project.id).map(\.id))
                try db.sections.delete(try db.sections.inProject(project.id).map(\.id))
                try db.projects.delete(project.id)
            }
            try db.sections.delete(try db.sections.unsent().map(\.id))
            for label in try db.labels.unsent() { try db.labels.delete(label.id) }
            for filter in try db.filters.unsent() { try db.filters.delete(filter.id) }
        }
    }

    // MARK: Projects

    @discardableResult
    public func createProject(name: String, color: String, icon: String?, parentId: String?) async throws -> ProjectEntity {
        let id = newLocalId()
        let created = Mutex<ProjectEntity?>(nil)
        try await write(.project, id, .create, Self.projectBody(name, color, icon, parentId), "Add the project “\(name)”") { db in
            let project = ProjectEntity(id: id, parentId: parentId, name: name, color: color, order: keyAfter(try db.projects.all().map(\.order)), icon: icon)
            try db.projects.upsert([project])
            created.withLock { $0 = project }
        }
        return created.withLock { $0! }
    }

    public func editProject(_ project: ProjectEntity, name: String, color: String, icon: String?, parentId: String?) async throws {
        var body = JSONObject()
        if name != project.name { body["name"] = .string(name) }
        if color != project.color { body["color"] = .string(color) }
        if icon != project.icon { body["icon"] = JSON(icon) }
        if parentId != project.parentId { body["parentId"] = JSON(parentId) }
        if body.isEmpty { return }
        try await write(.project, project.id, .update, body, "Edit the project “\(project.name)”") { db in
            try db.projects.upsert([project.with { $0.name = name; $0.color = color; $0.icon = icon; $0.parentId = parentId }])
        }
    }

    public func favoriteProject(_ project: ProjectEntity, _ favorite: Bool) async throws {
        try await write(.project, project.id, .update, ["isFavorite": .bool(favorite)], "Favourite “\(project.name)”") { db in
            try db.projects.upsert([project.with { $0.isFavorite = favorite }])
        }
    }

    /// Archived projects and their tasks leave every list; the server stops sending them.
    public func archiveProject(_ project: ProjectEntity, _ archived: Bool) async throws {
        try await write(.project, project.id, .update, ["isArchived": .bool(archived)], "\(archived ? "Archive" : "Unarchive") “\(project.name)”") { db in
            try db.projects.upsert([project.with { $0.isArchived = archived }])
        }
    }

    /// A project with all its sub-projects.
    private static func subtree(_ db: Database, _ project: ProjectEntity) throws -> [ProjectEntity] {
        let all = try db.projects.all()
        var out = [project]
        var level = [project.id]
        while !level.isEmpty {
            let next = all.filter { $0.parentId.map(level.contains) ?? false }
            out += next
            level = next.map(\.id)
        }
        return out
    }

    /// Moves a project and its sub-projects to Trash, as the server does; their sections and tasks go with them.
    public func deleteProject(_ project: ProjectEntity) async throws {
        let now = nowInstant()
        try await write(.project, project.id, .delete, JSONObject(), "Delete the project “\(project.name)”") { db in
            let doomed = try Self.subtree(db, project).filter { $0.deletedAt == nil }
            try db.projects.upsert(doomed.map { item in item.with { $0.deletedAt = now } })
        }
    }

    /// Brings a project back from Trash, with the sub-projects that went with it.
    public func restoreProject(_ project: ProjectEntity) async throws {
        try await write(.project, project.id, .restore, JSONObject(), "Restore the project “\(project.name)”") { db in
            let back = try Self.subtree(db, project).filter { $0.deletedAt == project.deletedAt }.map { item in item.with { $0.deletedAt = nil } }
            try db.projects.upsert(back)
        }
    }

    // MARK: Sections

    @discardableResult
    public func createSection(projectId: String, name: String) async throws -> SectionEntity {
        let id = newLocalId()
        let created = Mutex<SectionEntity?>(nil)
        try await write(.section, id, .create, Self.sectionBody(projectId, name), "Add the section “\(name)”") { db in
            let section = SectionEntity(id: id, projectId: projectId, name: name, order: keyAfter(try db.sections.inProject(projectId).map(\.order)))
            try db.sections.upsert([section])
            created.withLock { $0 = section }
        }
        return created.withLock { $0! }
    }

    public func renameSection(_ section: SectionEntity, name: String) async throws {
        if name == section.name { return }
        try await write(.section, section.id, .update, ["name": .string(name)], "Rename the section “\(section.name)”") { db in
            try db.sections.upsert([section.with { $0.name = name }])
        }
    }

    public func archiveSection(_ section: SectionEntity, _ archived: Bool) async throws {
        try await write(.section, section.id, .update, ["isArchived": .bool(archived)], "\(archived ? "Archive" : "Unarchive") “\(section.name)”") { db in
            try db.sections.upsert([section.with { $0.isArchived = archived }])
        }
    }

    /// Puts a section right after [after] (first when nil), with [order] its key on the phone.
    public func placeSection(_ section: SectionEntity, after: String?, order: String) async throws {
        try await write(.section, section.id, .update, ["afterId": JSON(after)], "Move the section “\(section.name)”") { db in
            try db.sections.upsert([section.with { $0.order = order }])
        }
    }

    /// Deletes a section and moves its tasks to Trash, out of the section, as the server does.
    public func deleteSection(_ section: SectionEntity) async throws {
        let now = nowInstant()
        try await write(.section, section.id, .delete, JSONObject(), "Delete the section “\(section.name)”") { db in
            let tasks = try db.tasks.inProject(section.projectId).filter { $0.sectionId == section.id }
            try db.tasks.upsert(tasks.map { task in task.with { $0.sectionId = nil; $0.deletedAt = task.deletedAt ?? now } })
            try db.sections.delete([section.id])
        }
    }

    // MARK: Labels

    @discardableResult
    public func createLabel(name: String, color: String) async throws -> LabelEntity {
        let id = newLocalId()
        let created = Mutex<LabelEntity?>(nil)
        try await write(.label, id, .create, Self.labelBody(name, color), "Add the label “\(name)”") { db in
            let label = LabelEntity(id: id, name: name, color: color, order: keyAfter(try db.labels.all().map(\.order)))
            try db.labels.upsert([label])
            created.withLock { $0 = label }
        }
        return created.withLock { $0! }
    }

    public func editLabel(_ label: LabelEntity, name: String, color: String) async throws {
        var body = JSONObject()
        if name != label.name { body["name"] = .string(name) }
        if color != label.color { body["color"] = .string(color) }
        if body.isEmpty { return }
        try await write(.label, label.id, .update, body, "Edit the label “\(label.name)”") { db in
            try db.labels.upsert([label.with { $0.name = name; $0.color = color }])
        }
    }

    /// Deletes a label and takes it off every task that has it.
    public func deleteLabel(_ label: LabelEntity) async throws {
        try await write(.label, label.id, .delete, JSONObject(), "Delete the label “\(label.name)”") { db in
            let tasks = try db.tasks.withLabel(label.id)
            try db.tasks.upsert(tasks.map { task in task.with { $0.labelIds.removeAll { $0 == label.id } } })
            try db.labels.delete(label.id)
        }
    }

    // MARK: Filters

    public func createFilter(name: String, query: String) async throws {
        let id = newLocalId()
        try await write(.filter, id, .create, Self.filterBody(name, query), "Add the filter “\(name)”") { db in
            try db.filters.upsert([FilterEntity(id: id, name: name, query: query, order: keyAfter(try db.filters.all().map(\.order)))])
        }
    }

    public func editFilter(_ filter: FilterEntity, name: String, query: String) async throws {
        var body = JSONObject()
        if name != filter.name { body["name"] = .string(name) }
        if query != filter.query { body["query"] = .string(query) }
        if body.isEmpty { return }
        try await write(.filter, filter.id, .update, body, "Edit the filter “\(filter.name)”") { db in
            try db.filters.upsert([filter.with { $0.name = name; $0.query = query }])
        }
    }

    public func deleteFilter(_ filter: FilterEntity) async throws {
        try await write(.filter, filter.id, .delete, JSONObject(), "Delete the filter “\(filter.name)”") { try $0.filters.delete(filter.id) }
    }
}

/// When a reminder rings.
public enum ReminderPick: Hashable, Sendable {
    /// At a time, in epoch milliseconds.
    case at(Int64)
    /// So many minutes before the task's date and time. It moves with them.
    case before(Int)
}

extension Database {
    /// Moves the reminders that keep a distance to [task]'s date, after the date changed, as the
    /// server does. One whose time has passed stays quiet.
    func moveReminders(of task: TaskEntity, zone: TimeZone) throws {
        try reminders.upsert(try reminders.forTask(task.id).compactMap { reminder in
            guard let offset = reminder.offsetMinutes else { return nil }
            var moved = reminder
            let at = reminderTime(dueDate: task.dueDate, dueTime: task.dueTime, offsetMinutes: offset, zone: zone).map { Int64($0.timeIntervalSince1970 * 1000) }
            moved.remindAt = at ?? reminder.remindAt
            moved.notified = at == nil || at! <= nowMillis()
            return moved
        })
    }
}

/// Comments and reminders, written like everything else: the database first, then (with a
/// server) the queue. They have no conflict check; the server keeps the last edit. A port of
/// Android's NoteWrites.
public final class NoteWrites: Sendable {
    private let db: ConatusDatabase
    private let connected: @Sendable () -> Bool
    private let requestSync: @Sendable () -> Void
    /// The account's time zone, which reminders set before a task's date are counted in.
    private let zone: @Sendable () -> TimeZone

    public init(
        db: ConatusDatabase, connected: @escaping @Sendable () -> Bool, requestSync: @escaping @Sendable () -> Void,
        zone: @escaping @Sendable () -> TimeZone = { .current }
    ) {
        self.db = db
        self.connected = connected
        self.requestSync = requestSync
        self.zone = zone
    }

    private func write(
        _ target: ChangeTarget, _ id: String, _ kind: ChangeKind, _ body: JSONObject, summary: @escaping @Sendable (Database) throws -> String,
        local: @escaping @Sendable (Database) throws -> Void
    ) async throws {
        let queue = connected()
        try await db.write { db in
            let text = try summary(db)
            try local(db)
            if queue { try db.changes.add(PendingChange(taskId: id, kind: kind, body: body.text, summary: text, target: target)) }
        }
        if queue { requestSync() }
    }

    /// "on “Buy milk”", or the project's name, for the list of changes that couldn't sync.
    private static func whereText(_ db: Database, _ taskId: String?, _ projectId: String?) throws -> String {
        if let taskId, let task = try db.tasks.get(taskId) { return "on “\(task.content)”" }
        if let projectId, let project = try db.projects.get(projectId) { return "on “\(project.name)”" }
        return ""
    }

    private static func summary(_ verb: String, _ taskId: String?, _ projectId: String?) -> @Sendable (Database) throws -> String {
        { db in "\(verb) \(try whereText(db, taskId, projectId))".trimmingCharacters(in: .whitespaces) }
    }

    private static func commentBody(_ comment: CommentEntity) -> JSONObject {
        var body = JSONObject()
        if let taskId = comment.taskId { body["taskId"] = .string(taskId) }
        if let projectId = comment.projectId { body["projectId"] = .string(projectId) }
        body["content"] = .string(comment.content)
        return body
    }

    private static func reminderBody(_ reminder: ReminderEntity) -> JSONObject {
        // One or the other: the server works the time out itself for a reminder before the date.
        reminder.offsetMinutes.map { ["taskId": .string(reminder.taskId), "offsetMinutes": .int($0)] }
            ?? ["taskId": .string(reminder.taskId), "remindAt": .string(instantString(millis: reminder.remindAt))]
    }

    /// A comment on a task, or on a project when [taskId] is nil. [userId] marks it as the user's own.
    public func addComment(taskId: String?, projectId: String?, content: String, userId: String?) async throws {
        let now = nowInstant()
        let comment = CommentEntity(id: newLocalId(), taskId: taskId, projectId: projectId, content: content, createdAt: now, updatedAt: now, userId: userId)
        try await write(.comment, comment.id, .create, Self.commentBody(comment), summary: Self.summary("Comment", taskId, projectId)) { db in
            try db.comments.upsert([comment])
            if let taskId { try db.tasks.countComment(taskId, by: 1) }
        }
    }

    public func editComment(_ comment: CommentEntity, content: String) async throws {
        if content == comment.content { return }
        try await write(.comment, comment.id, .update, ["content": .string(content)], summary: Self.summary("Edit a comment", comment.taskId, comment.projectId)) { db in
            var edited = comment
            edited.content = content
            edited.updatedAt = nowInstant()
            try db.comments.upsert([edited])
        }
    }

    public func deleteComment(_ comment: CommentEntity) async throws {
        let local: @Sendable (Database) throws -> Void = { db in
            try db.comments.delete(comment.id)
            if let taskId = comment.taskId { try db.tasks.countComment(taskId, by: -1) }
        }
        // Never sent: dropping its queued changes is all it takes.
        if comment.id.isLocalId {
            try await db.write { db in
                try db.changes.deleteFrom(comment.id, fromSeq: 0)
                try local(db)
            }
            return
        }
        try await write(.comment, comment.id, .delete, JSONObject(), summary: Self.summary("Delete a comment", comment.taskId, comment.projectId), local: local)
    }

    /// One before the date needs a task that has a date.
    public func addReminder(taskId: String, _ pick: ReminderPick) async throws {
        let reminder: ReminderEntity
        switch pick {
        case let .at(time):
            reminder = ReminderEntity(id: newLocalId(), taskId: taskId, remindAt: time)
        case let .before(minutes):
            guard let task = try await db.read({ try $0.tasks.get(taskId) }),
                  let date = reminderTime(dueDate: task.dueDate, dueTime: task.dueTime, offsetMinutes: minutes, zone: zone()) else { return }
            let at = Int64(date.timeIntervalSince1970 * 1000)
            reminder = ReminderEntity(id: newLocalId(), taskId: taskId, remindAt: at, notified: at <= nowMillis(), offsetMinutes: minutes)
        }
        try await write(.reminder, reminder.id, .create, Self.reminderBody(reminder), summary: Self.summary("Add a reminder", taskId, nil)) { db in
            try db.reminders.upsert([reminder])
        }
    }

    public func deleteReminder(_ reminder: ReminderEntity) async throws {
        if reminder.id.isLocalId {
            try await db.write { db in
                try db.changes.deleteFrom(reminder.id, fromSeq: 0)
                try db.reminders.delete(reminder.id)
            }
            return
        }
        try await write(.reminder, reminder.id, .delete, JSONObject(), summary: Self.summary("Remove a reminder", reminder.taskId, nil)) { db in
            try db.reminders.delete(reminder.id)
        }
    }

    /// The phone showed it. The server marks it seen, so the web's reminder bell doesn't ring for it too.
    public func shown(_ reminder: ReminderEntity) async throws {
        if reminder.id.isLocalId {
            try await db.write { try $0.reminders.setNotified(reminder.id) }
            return
        }
        try await write(.reminder, reminder.id, .update, ["seen": .bool(true)], summary: { _ in "Mark a reminder seen" }) { db in
            try db.reminders.setNotified(reminder.id)
        }
    }

    /// Moves a reminder to [at], so it rings again then.
    public func snooze(_ reminder: ReminderEntity, at: Int64) async throws {
        // Never sent: send it with the new time instead.
        if reminder.id.isLocalId {
            try await deleteReminder(reminder)
            try await addReminder(taskId: reminder.taskId, .at(at))
            return
        }
        try await write(.reminder, reminder.id, .update, ["remindAt": .string(instantString(millis: at))], summary: Self.summary("Snooze a reminder", reminder.taskId, nil)) { db in
            var moved = reminder
            moved.remindAt = at
            moved.notified = false
            try db.reminders.upsert([moved])
        }
    }

    /// Sends the comments and reminders made before a server was connected, after the tasks they belong to.
    public func upload() async throws {
        try await db.write { db in
            for comment in try db.comments.unsent().stableSorted(by: { $0.createdAt < $1.createdAt }) {
                try db.changes.add(PendingChange(
                    taskId: comment.id, kind: .create, body: Self.commentBody(comment).text,
                    summary: try Self.summary("Comment", comment.taskId, comment.projectId)(db), target: .comment
                ))
            }
            for reminder in try db.reminders.unsent() {
                try db.changes.add(PendingChange(
                    taskId: reminder.id, kind: .create, body: Self.reminderBody(reminder).text,
                    summary: try Self.summary("Add a reminder", reminder.taskId, nil)(db), target: .reminder
                ))
            }
        }
        requestSync()
    }

    /// Or removes them from the phone.
    public func dropUnsent() async throws {
        try await db.write { db in
            for comment in try db.comments.unsent() { try db.comments.delete(comment.id) }
            for reminder in try db.reminders.unsent() { try db.reminders.delete(reminder.id) }
        }
    }
}
