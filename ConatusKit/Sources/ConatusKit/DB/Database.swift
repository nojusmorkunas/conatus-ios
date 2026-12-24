import Foundation
import GRDB

// The phone's database is the single source of truth, as Room is on Android: screens read only
// from here, and sync writes the server's data here. The schema and queries match Android's
// Database.kt; `db.tasks.upsert(…)` reads like Room's `db.tasks().upsert(…)` on purpose.

/// Where everything lives. Opens in the App Group container so the widget and extensions read the same data.
public final class ConatusDatabase: Sendable {
    /// Posted inside the app when another process (widget or share extension) wrote to the database,
    /// so active ValueObservations refresh immediately.
    public static let didChangeExternally = Notification.Name("ConatusDatabaseDidChangeExternally")

    public let writer: any DatabaseWriter

    private init(writer: any DatabaseWriter) throws {
        self.writer = writer
        try Self.migrator.migrate(writer)
    }

    /// The database file at [url], shared between the app and its extensions.
    public static func open(at url: URL) throws -> ConatusDatabase {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var configuration = baseConfiguration
        configuration.busyMode = .timeout(5)
        // The app posts Database.suspendNotification when it goes to the background, so a lock
        // held in the shared container doesn't get it killed.
        configuration.observesSuspensionNotifications = true
        return try ConatusDatabase(writer: DatabasePool(path: url.path, configuration: configuration))
    }

    /// An empty database in memory, for tests and previews.
    public static func inMemory() throws -> ConatusDatabase {
        try ConatusDatabase(writer: DatabaseQueue(configuration: baseConfiguration))
    }

    /// Every connection needs search's function.
    private static var baseConfiguration: Configuration {
        var configuration = Configuration()
        configuration.prepareDatabase { db in db.add(function: searchFold) }
        return configuration
    }

    private static let searchFold = DatabaseFunction("conatus_fold", argumentCount: 1, pure: true) { arguments in
        String.fromDatabaseValue(arguments[0]).map(foldForSearch)
    }

    public func read<T: Sendable>(_ block: @Sendable (Database) throws -> T) async throws -> T {
        try await writer.read(block)
    }

    /// Runs [block] in one transaction, like Room's withTransaction.
    public func write<T: Sendable>(_ block: @Sendable (Database) throws -> T) async throws -> T {
        try await writer.write(block)
    }

    /// Values of [fetch], now and whenever the tables it read change.
    public func observe<T: Sendable>(_ fetch: @escaping @Sendable (Database) throws -> T) -> AsyncValueObservation<T> {
        ValueObservation.tracking(fetch).values(in: writer, scheduling: .async(onQueue: .main))
    }

    /// Forgets everything, at sign-out.
    public func clearAllTables() async throws {
        try await write { db in
            for table in ["tasks", "projects", "sections", "labels", "pending_changes", "conflicts", "comments", "reminders", "filters", "renamed_ids"] {
                try db.execute(sql: "DELETE FROM \(table)")
            }
        }
    }

    private static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.execute(sql: """
                CREATE TABLE tasks (
                    id TEXT PRIMARY KEY NOT NULL, projectId TEXT NOT NULL, sectionId TEXT, parentId TEXT,
                    content TEXT NOT NULL, description TEXT NOT NULL, priority INTEGER NOT NULL,
                    dueDate TEXT, dueTime TEXT, deadlineDate TEXT, recurrence TEXT, durationMinutes INTEGER,
                    isCompleted INTEGER NOT NULL, "order" TEXT NOT NULL, updatedAt TEXT NOT NULL,
                    labelIds TEXT NOT NULL, commentCount INTEGER NOT NULL,
                    completedAt TEXT, deletedAt TEXT, recurrenceEndDate TEXT
                );
                CREATE INDEX index_tasks_projectId ON tasks(projectId);
                CREATE INDEX index_tasks_dueDate ON tasks(dueDate);
                CREATE INDEX index_tasks_parentId ON tasks(parentId);
                CREATE TABLE projects (
                    id TEXT PRIMARY KEY NOT NULL, parentId TEXT, name TEXT NOT NULL, color TEXT NOT NULL,
                    isFavorite INTEGER NOT NULL, isInbox INTEGER NOT NULL, "order" TEXT NOT NULL, shared INTEGER NOT NULL,
                    isArchived INTEGER NOT NULL DEFAULT 0, deletedAt TEXT, icon TEXT
                );
                CREATE TABLE sections (
                    id TEXT PRIMARY KEY NOT NULL, projectId TEXT NOT NULL, name TEXT NOT NULL, "order" TEXT NOT NULL,
                    isArchived INTEGER NOT NULL DEFAULT 0
                );
                CREATE INDEX index_sections_projectId ON sections(projectId);
                CREATE TABLE labels (
                    id TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL, color TEXT NOT NULL, isFavorite INTEGER NOT NULL,
                    "order" TEXT NOT NULL
                );
                CREATE TABLE pending_changes (
                    seq INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, taskId TEXT NOT NULL, kind TEXT NOT NULL,
                    body TEXT NOT NULL, summary TEXT NOT NULL, idempotencyKey TEXT, failure TEXT,
                    createdAt INTEGER NOT NULL, base TEXT, target TEXT NOT NULL DEFAULT 'Task'
                );
                CREATE INDEX index_pending_changes_taskId ON pending_changes(taskId);
                CREATE TABLE conflicts (taskId TEXT PRIMARY KEY NOT NULL, theirs TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0);
                CREATE TABLE comments (
                    id TEXT PRIMARY KEY NOT NULL, taskId TEXT, projectId TEXT, content TEXT NOT NULL,
                    createdAt TEXT NOT NULL, updatedAt TEXT NOT NULL, userId TEXT
                );
                CREATE INDEX index_comments_taskId ON comments(taskId);
                CREATE INDEX index_comments_projectId ON comments(projectId);
                CREATE TABLE reminders (
                    id TEXT PRIMARY KEY NOT NULL, taskId TEXT NOT NULL, remindAt INTEGER NOT NULL, notified INTEGER NOT NULL DEFAULT 0
                );
                CREATE INDEX index_reminders_taskId ON reminders(taskId);
                """)
        }
        // scheduledFor: the time iOS was last asked to show a reminder at. renamed_ids: what a task or
        // reminder made on the phone was called before the server gave it an id, because a
        // notification keeps the id it was scheduled with.
        migrator.registerMigration("v2") { db in
            try db.execute(sql: """
                ALTER TABLE reminders ADD COLUMN scheduledFor INTEGER;
                CREATE TABLE renamed_ids (localId TEXT PRIMARY KEY NOT NULL, serverId TEXT NOT NULL);
                CREATE INDEX index_renamed_ids_serverId ON renamed_ids(serverId);
                """)
        }
        migrator.registerMigration("v3") { db in
            try db.execute(sql: """
                ALTER TABLE tasks ADD COLUMN recurrenceDay INTEGER;
                ALTER TABLE tasks ADD COLUMN blockedBy TEXT NOT NULL DEFAULT '';
                ALTER TABLE tasks ADD COLUMN assigneeId TEXT;
                ALTER TABLE projects ADD COLUMN role TEXT;
                ALTER TABLE pending_changes ADD COLUMN attempted INTEGER NOT NULL DEFAULT 0;
                ALTER TABLE reminders ADD COLUMN offsetMinutes INTEGER;
                CREATE TABLE filters (
                    id TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL, query TEXT NOT NULL, isFavorite INTEGER NOT NULL,
                    "order" TEXT NOT NULL
                );
                """)
        }
        return migrator
    }
}

// MARK: Records

/// Server ids are UUIDs, so a comma can't appear inside one.
private func ids(_ text: String) -> [String] { text.isEmpty ? [] : text.components(separatedBy: ",") }

extension TaskEntity: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "tasks"

    public init(row: Row) {
        self.init(
            id: row["id"], projectId: row["projectId"], sectionId: row["sectionId"], parentId: row["parentId"],
            content: row["content"], description: row["description"], priority: row["priority"],
            dueDate: row["dueDate"], dueTime: row["dueTime"], deadlineDate: row["deadlineDate"], recurrence: row["recurrence"],
            durationMinutes: row["durationMinutes"], isCompleted: row["isCompleted"], order: row["order"], updatedAt: row["updatedAt"],
            labelIds: ids(row["labelIds"]), commentCount: row["commentCount"],
            completedAt: row["completedAt"], deletedAt: row["deletedAt"], recurrenceEndDate: row["recurrenceEndDate"],
            recurrenceDay: row["recurrenceDay"], blockedBy: ids(row["blockedBy"]), assigneeId: row["assigneeId"]
        )
    }

    public func encode(to container: inout PersistenceContainer) {
        container["id"] = id
        container["projectId"] = projectId
        container["sectionId"] = sectionId
        container["parentId"] = parentId
        container["content"] = content
        container["description"] = description
        container["priority"] = priority
        container["dueDate"] = dueDate
        container["dueTime"] = dueTime
        container["deadlineDate"] = deadlineDate
        container["recurrence"] = recurrence
        container["durationMinutes"] = durationMinutes
        container["isCompleted"] = isCompleted
        container["order"] = order
        container["updatedAt"] = updatedAt
        container["labelIds"] = labelIds.joined(separator: ",")
        container["commentCount"] = commentCount
        container["completedAt"] = completedAt
        container["deletedAt"] = deletedAt
        container["recurrenceEndDate"] = recurrenceEndDate
        container["recurrenceDay"] = recurrenceDay
        container["blockedBy"] = blockedBy.joined(separator: ",")
        container["assigneeId"] = assigneeId
    }
}

extension ProjectEntity: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "projects"

    public init(row: Row) {
        self.init(
            id: row["id"], parentId: row["parentId"], name: row["name"], color: row["color"], isFavorite: row["isFavorite"],
            isInbox: row["isInbox"], order: row["order"], shared: row["shared"], isArchived: row["isArchived"],
            deletedAt: row["deletedAt"], icon: row["icon"], role: row["role"]
        )
    }

    public func encode(to container: inout PersistenceContainer) {
        container["id"] = id
        container["parentId"] = parentId
        container["name"] = name
        container["color"] = color
        container["isFavorite"] = isFavorite
        container["isInbox"] = isInbox
        container["order"] = order
        container["shared"] = shared
        container["isArchived"] = isArchived
        container["deletedAt"] = deletedAt
        container["icon"] = icon
        container["role"] = role
    }
}

extension SectionEntity: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "sections"

    public init(row: Row) {
        self.init(id: row["id"], projectId: row["projectId"], name: row["name"], order: row["order"], isArchived: row["isArchived"])
    }

    public func encode(to container: inout PersistenceContainer) {
        container["id"] = id
        container["projectId"] = projectId
        container["name"] = name
        container["order"] = order
        container["isArchived"] = isArchived
    }
}

extension LabelEntity: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "labels"

    public init(row: Row) {
        self.init(id: row["id"], name: row["name"], color: row["color"], isFavorite: row["isFavorite"], order: row["order"])
    }

    public func encode(to container: inout PersistenceContainer) {
        container["id"] = id
        container["name"] = name
        container["color"] = color
        container["isFavorite"] = isFavorite
        container["order"] = order
    }
}

extension FilterEntity: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "filters"

    public init(row: Row) {
        self.init(id: row["id"], name: row["name"], query: row["query"], isFavorite: row["isFavorite"], order: row["order"])
    }

    public func encode(to container: inout PersistenceContainer) {
        container["id"] = id
        container["name"] = name
        container["query"] = query
        container["isFavorite"] = isFavorite
        container["order"] = order
    }
}

extension PendingChange: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "pending_changes"

    public init(row: Row) {
        self.init(
            seq: row["seq"], taskId: row["taskId"], kind: ChangeKind(rawValue: row["kind"]) ?? .update, body: row["body"],
            summary: row["summary"], idempotencyKey: row["idempotencyKey"], failure: row["failure"], createdAt: row["createdAt"],
            base: row["base"], target: ChangeTarget(rawValue: row["target"]) ?? .task, attempted: row["attempted"]
        )
    }

    public func encode(to container: inout PersistenceContainer) {
        // A new change takes the next sequence number from SQLite.
        if seq != 0 { container["seq"] = seq }
        container["taskId"] = taskId
        container["kind"] = kind.rawValue
        container["body"] = body
        container["summary"] = summary
        container["idempotencyKey"] = idempotencyKey
        container["failure"] = failure
        container["createdAt"] = createdAt
        container["base"] = base
        container["target"] = target.rawValue
        container["attempted"] = attempted
    }
}

extension Conflict: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "conflicts"

    public init(row: Row) {
        self.init(taskId: row["taskId"], theirs: row["theirs"], deleted: row["deleted"])
    }

    public func encode(to container: inout PersistenceContainer) {
        container["taskId"] = taskId
        container["theirs"] = theirs
        container["deleted"] = deleted
    }
}

extension CommentEntity: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "comments"

    public init(row: Row) {
        self.init(
            id: row["id"], taskId: row["taskId"], projectId: row["projectId"], content: row["content"],
            createdAt: row["createdAt"], updatedAt: row["updatedAt"], userId: row["userId"]
        )
    }

    public func encode(to container: inout PersistenceContainer) {
        container["id"] = id
        container["taskId"] = taskId
        container["projectId"] = projectId
        container["content"] = content
        container["createdAt"] = createdAt
        container["updatedAt"] = updatedAt
        container["userId"] = userId
    }
}

extension ReminderEntity: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "reminders"

    public init(row: Row) {
        self.init(
            id: row["id"], taskId: row["taskId"], remindAt: row["remindAt"], notified: row["notified"], scheduledFor: row["scheduledFor"],
            offsetMinutes: row["offsetMinutes"]
        )
    }

    public func encode(to container: inout PersistenceContainer) {
        container["id"] = id
        container["taskId"] = taskId
        container["remindAt"] = remindAt
        container["notified"] = notified
        container["scheduledFor"] = scheduledFor
        container["offsetMinutes"] = offsetMinutes
    }
}

// MARK: Queries

/// Tasks the lists show: not in Trash, and not in an archived or deleted project.
let visible = "deletedAt IS NULL AND projectId NOT IN (SELECT id FROM projects WHERE isArchived = 1 OR deletedAt IS NOT NULL)"

/// [text] with LIKE's wildcards escaped, so a search for _ or % finds those characters.
public func escapeLike(_ text: String) -> String {
    text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_")
}

/// [text] with case folded for every language. SQLite's LIKE only ignores case for plain English letters.
func foldForSearch(_ text: String) -> String { text.folding(options: .caseInsensitive, locale: nil) }

/// "?, ?, ?" for [count] arguments.
private func placeholders(_ count: Int) -> String { Array(repeating: "?", count: count).joined(separator: ", ") }

public extension Database {
    var tasks: TaskDao { TaskDao(db: self) }
    var projects: ProjectDao { ProjectDao(db: self) }
    var sections: SectionDao { SectionDao(db: self) }
    var labels: LabelDao { LabelDao(db: self) }
    var changes: PendingChangeDao { PendingChangeDao(db: self) }
    var conflicts: ConflictDao { ConflictDao(db: self) }
    var comments: CommentDao { CommentDao(db: self) }
    var reminders: ReminderDao { ReminderDao(db: self) }
    var filters: FilterDao { FilterDao(db: self) }
    var renamedIds: RenamedIdDao { RenamedIdDao(db: self) }
}

public struct TaskDao {
    let db: Database

    public func upsert(_ tasks: [TaskEntity]) throws {
        for task in tasks { try task.insert(db, onConflict: .replace) }
    }

    public func delete(_ ids: [String]) throws {
        guard !ids.isEmpty else { return }
        try db.execute(sql: "DELETE FROM tasks WHERE id IN (\(placeholders(ids.count)))", arguments: StatementArguments(ids))
    }

    /// Drops tasks whose project has left the phone, because the user can no longer reach it, which
    /// delta sync can't report. Archived and trashed projects keep theirs: the server doesn't send
    /// them again when the project comes back.
    public func deleteOrphans() throws {
        try db.execute(sql: "DELETE FROM tasks WHERE projectId NOT IN (SELECT id FROM projects) AND id NOT LIKE 'local:%'")
    }

    public func dueBy(_ today: String) throws -> [TaskEntity] {
        try TaskEntity.fetchAll(db, sql: "SELECT * FROM tasks WHERE isCompleted = 0 AND dueDate IS NOT NULL AND dueDate <= ? AND \(visible)", arguments: [today])
    }

    public func upcoming(from: String) throws -> [TaskEntity] {
        try TaskEntity.fetchAll(db, sql: "SELECT * FROM tasks WHERE isCompleted = 0 AND dueDate >= ? AND \(visible) ORDER BY dueDate, dueTime IS NULL, dueTime, \"order\"", arguments: [from])
    }

    /// Everything open that's due by [until], which takes in repeating tasks that started before a calendar's range.
    public func scheduledBy(_ until: String) throws -> [TaskEntity] {
        try TaskEntity.fetchAll(db, sql: "SELECT * FROM tasks WHERE isCompleted = 0 AND dueDate IS NOT NULL AND dueDate <= ? AND \(visible) ORDER BY dueDate, dueTime IS NULL, dueTime, \"order\"", arguments: [until])
    }

    public func search(_ query: String) throws -> [TaskEntity] {
        let pattern = escapeLike(foldForSearch(query))
        return try TaskEntity.fetchAll(
            db,
            sql: "SELECT * FROM tasks WHERE (conatus_fold(content) LIKE '%' || ? || '%' ESCAPE '\\' OR conatus_fold(description) LIKE '%' || ? || '%' ESCAPE '\\') AND \(visible) ORDER BY isCompleted, dueDate IS NULL, dueDate, \"order\" LIMIT 100",
            arguments: [pattern, pattern]
        )
    }

    /// As on the web: the last 200 completions, without sub-tasks whose parent is completed too.
    public func completed() throws -> [TaskEntity] {
        try TaskEntity.fetchAll(
            db,
            sql: "SELECT * FROM tasks WHERE isCompleted = 1 AND \(visible) AND (parentId IS NULL OR parentId NOT IN (SELECT id FROM tasks WHERE isCompleted = 1)) ORDER BY completedAt IS NULL, completedAt DESC LIMIT 200"
        )
    }

    /// Tasks in Trash, without those whose parent or project is in Trash too (they come back with it).
    public func trash() throws -> [TaskEntity] {
        try TaskEntity.fetchAll(
            db,
            sql: "SELECT * FROM tasks WHERE deletedAt IS NOT NULL AND projectId NOT IN (SELECT id FROM projects WHERE deletedAt IS NOT NULL) AND (parentId IS NULL OR parentId NOT IN (SELECT id FROM tasks WHERE deletedAt IS NOT NULL)) ORDER BY deletedAt DESC"
        )
    }

    /// Tasks made on this phone before a server was connected: the server doesn't have them and nothing is queued.
    public func unsent() throws -> [TaskEntity] {
        try TaskEntity.fetchAll(db, sql: "SELECT * FROM tasks WHERE id LIKE 'local:%' AND deletedAt IS NULL AND id NOT IN (SELECT taskId FROM pending_changes)")
    }

    /// Everything made on this phone before a server was connected: tasks, projects (but the Inbox), sections, labels and filters.
    public func unsentCount() throws -> Int {
        try Int.fetchOne(
            db,
            sql: """
                SELECT (SELECT COUNT(*) FROM tasks WHERE deletedAt IS NULL AND id LIKE 'local:%' AND id NOT IN (SELECT taskId FROM pending_changes))
                + (SELECT COUNT(*) FROM projects WHERE isInbox = 0 AND id LIKE 'local:%' AND id NOT IN (SELECT taskId FROM pending_changes))
                + (SELECT COUNT(*) FROM sections WHERE id LIKE 'local:%' AND id NOT IN (SELECT taskId FROM pending_changes))
                + (SELECT COUNT(*) FROM labels WHERE id LIKE 'local:%' AND id NOT IN (SELECT taskId FROM pending_changes))
                + (SELECT COUNT(*) FROM filters WHERE id LIKE 'local:%' AND id NOT IN (SELECT taskId FROM pending_changes))
                """
        ) ?? 0
    }

    public func moveProject(_ oldId: String, _ newId: String) throws {
        try db.execute(sql: "UPDATE tasks SET projectId = ? WHERE projectId = ?", arguments: [newId, oldId])
    }

    public func byIds(_ ids: [String]) throws -> [TaskEntity] {
        guard !ids.isEmpty else { return [] }
        return try TaskEntity.fetchAll(db, sql: "SELECT * FROM tasks WHERE id IN (\(placeholders(ids.count)))", arguments: StatementArguments(ids))
    }

    public func get(_ id: String) throws -> TaskEntity? {
        try TaskEntity.fetchOne(db, key: id)
    }

    public func all() throws -> [TaskEntity] {
        try TaskEntity.fetchAll(db)
    }

    public func inProject(_ projectId: String) throws -> [TaskEntity] {
        try TaskEntity.fetchAll(db, sql: "SELECT * FROM tasks WHERE projectId = ?", arguments: [projectId])
    }

    public func openInProject(_ projectId: String) throws -> [TaskEntity] {
        try TaskEntity.fetchAll(db, sql: "SELECT * FROM tasks WHERE projectId = ? AND isCompleted = 0 AND deletedAt IS NULL", arguments: [projectId])
    }

    /// Labels are stored comma-separated, and ids are UUIDs, so a substring match is exact enough.
    public func openWithLabel(_ labelId: String) throws -> [TaskEntity] {
        try TaskEntity.fetchAll(db, sql: "SELECT * FROM tasks WHERE isCompleted = 0 AND labelIds LIKE '%' || ? || '%' AND \(visible)", arguments: [labelId])
    }

    public func children(_ parentId: String) throws -> [TaskEntity] {
        try TaskEntity.fetchAll(db, sql: "SELECT * FROM tasks WHERE parentId = ? AND deletedAt IS NULL", arguments: [parentId])
    }

    /// Sub-tasks in Trash, which come back with their parent.
    public func deletedChildren(_ parentId: String) throws -> [TaskEntity] {
        try TaskEntity.fetchAll(db, sql: "SELECT * FROM tasks WHERE parentId = ? AND deletedAt IS NOT NULL", arguments: [parentId])
    }

    public func withLabel(_ labelId: String) throws -> [TaskEntity] {
        try TaskEntity.fetchAll(db, sql: "SELECT * FROM tasks WHERE labelIds LIKE '%' || ? || '%'", arguments: [labelId])
    }

    /// Ids are UUIDs, so a substring match is exact enough here too.
    public func waitingFor(_ id: String) throws -> [TaskEntity] {
        try TaskEntity.fetchAll(db, sql: "SELECT * FROM tasks WHERE blockedBy LIKE '%' || ? || '%'", arguments: [id])
    }

    /// What a filter looks at: every open task a list can show.
    public func open() throws -> [TaskEntity] {
        try TaskEntity.fetchAll(db, sql: "SELECT * FROM tasks WHERE isCompleted = 0 AND \(visible)")
    }

    /// Every task that waits for others, done or not.
    public func withBlockers() throws -> [TaskEntity] {
        try TaskEntity.fetchAll(db, sql: "SELECT * FROM tasks WHERE blockedBy != ''")
    }

    public func renameBlocker(_ old: String, _ new: String) throws {
        try db.execute(sql: "UPDATE tasks SET blockedBy = REPLACE(blockedBy, ?, ?) WHERE blockedBy != ''", arguments: [old, new])
    }

    // Renaming an id everywhere, when the server creates something the phone made.
    public func renameId(_ old: String, _ new: String) throws {
        try db.execute(sql: "UPDATE tasks SET id = ? WHERE id = ?", arguments: [new, old])
    }

    public func renameSection(_ old: String, _ new: String) throws {
        try db.execute(sql: "UPDATE tasks SET sectionId = ? WHERE sectionId = ?", arguments: [new, old])
    }

    public func renameLabel(_ old: String, _ new: String) throws {
        try db.execute(sql: "UPDATE tasks SET labelIds = REPLACE(labelIds, ?, ?)", arguments: [old, new])
    }

    public func renameParent(_ localId: String, _ serverId: String) throws {
        try db.execute(sql: "UPDATE tasks SET parentId = ? WHERE parentId = ?", arguments: [serverId, localId])
    }

    public func subtaskCounts() throws -> [SubtaskCount] {
        try Row.fetchAll(db, sql: "SELECT parentId, COUNT(*) AS total, SUM(isCompleted) AS done FROM tasks WHERE parentId IS NOT NULL AND deletedAt IS NULL GROUP BY parentId")
            .map { SubtaskCount(parentId: $0["parentId"], total: $0["total"], done: $0["done"] ?? 0) }
    }

    public func openCounts() throws -> [ProjectCount] {
        try Row.fetchAll(db, sql: "SELECT projectId, COUNT(*) AS open FROM tasks WHERE isCompleted = 0 AND deletedAt IS NULL GROUP BY projectId")
            .map { ProjectCount(projectId: $0["projectId"], open: $0["open"]) }
    }

    public func countComment(_ id: String, by: Int) throws {
        try db.execute(sql: "UPDATE tasks SET commentCount = MAX(0, commentCount + ?) WHERE id = ?", arguments: [by, id])
    }

    public func setCommentCount(_ id: String, _ count: Int) throws {
        try db.execute(sql: "UPDATE tasks SET commentCount = ? WHERE id = ?", arguments: [count, id])
    }
}

public struct CommentDao {
    let db: Database

    public func upsert(_ comments: [CommentEntity]) throws {
        for comment in comments { try comment.insert(db, onConflict: .replace) }
    }

    public func get(_ id: String) throws -> CommentEntity? { try CommentEntity.fetchOne(db, key: id) }

    public func forTask(_ taskId: String) throws -> [CommentEntity] {
        try CommentEntity.fetchAll(db, sql: "SELECT * FROM comments WHERE taskId = ? ORDER BY createdAt", arguments: [taskId])
    }

    public func forProject(_ projectId: String) throws -> [CommentEntity] {
        try CommentEntity.fetchAll(db, sql: "SELECT * FROM comments WHERE projectId = ? ORDER BY createdAt", arguments: [projectId])
    }

    public func countForTask(_ taskId: String) throws -> Int {
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM comments WHERE taskId = ?", arguments: [taskId]) ?? 0
    }

    public func delete(_ id: String) throws {
        try db.execute(sql: "DELETE FROM comments WHERE id = ?", arguments: [id])
    }

    /// Drops what the server no longer has for a task or project, keeping comments with changes still to send.
    public func deleteOthers(scope: String, keep: [String]) throws {
        try db.execute(
            sql: "DELETE FROM comments WHERE (taskId = ? OR projectId = ?) AND id NOT IN (\(placeholders(keep.count))) AND id NOT LIKE 'local:%' AND id NOT IN (SELECT taskId FROM pending_changes)",
            arguments: StatementArguments([scope, scope] + keep)
        )
    }

    public func renameId(_ old: String, _ new: String) throws {
        try db.execute(sql: "UPDATE comments SET id = ? WHERE id = ?", arguments: [new, old])
    }

    public func renameTask(_ old: String, _ new: String) throws {
        try db.execute(sql: "UPDATE comments SET taskId = ? WHERE taskId = ?", arguments: [new, old])
    }

    public func renameProject(_ old: String, _ new: String) throws {
        try db.execute(sql: "UPDATE comments SET projectId = ? WHERE projectId = ?", arguments: [new, old])
    }

    public func unsent() throws -> [CommentEntity] {
        try CommentEntity.fetchAll(db, sql: "SELECT * FROM comments WHERE id LIKE 'local:%' AND id NOT IN (SELECT taskId FROM pending_changes)")
    }
}

public struct ReminderDao {
    let db: Database

    public func upsert(_ reminders: [ReminderEntity]) throws {
        for reminder in reminders { try reminder.insert(db, onConflict: .replace) }
    }

    public func get(_ id: String) throws -> ReminderEntity? { try ReminderEntity.fetchOne(db, key: id) }

    public func forTask(_ taskId: String) throws -> [ReminderEntity] {
        try ReminderEntity.fetchAll(db, sql: "SELECT * FROM reminders WHERE taskId = ? ORDER BY remindAt", arguments: [taskId])
    }

    public func delete(_ id: String) throws {
        try db.execute(sql: "DELETE FROM reminders WHERE id = ?", arguments: [id])
    }

    public func deleteOthers(taskId: String, keep: [String]) throws {
        try db.execute(
            sql: "DELETE FROM reminders WHERE taskId = ? AND id NOT IN (\(placeholders(keep.count))) AND id NOT LIKE 'local:%' AND id NOT IN (SELECT taskId FROM pending_changes)",
            arguments: StatementArguments([taskId] + keep)
        )
    }

    public func all() throws -> [ReminderEntity] { try ReminderEntity.fetchAll(db) }

    /// Reminders still to show, soonest first: not shown yet, for a task that's still open and not in Trash.
    public func upcoming(limit: Int) throws -> [ReminderEntity] {
        try ReminderEntity.fetchAll(
            db,
            sql: "SELECT reminders.* FROM reminders JOIN tasks ON tasks.id = reminders.taskId WHERE notified = 0 AND tasks.isCompleted = 0 AND tasks.deletedAt IS NULL ORDER BY remindAt LIMIT ?",
            arguments: [limit]
        )
    }

    public func due(now: Int64) throws -> [ReminderEntity] {
        try ReminderEntity.fetchAll(
            db,
            sql: "SELECT reminders.* FROM reminders JOIN tasks ON tasks.id = reminders.taskId WHERE notified = 0 AND tasks.isCompleted = 0 AND tasks.deletedAt IS NULL AND remindAt <= ? ORDER BY remindAt",
            arguments: [now]
        )
    }

    public func setNotified(_ id: String) throws {
        try db.execute(sql: "UPDATE reminders SET notified = 1 WHERE id = ?", arguments: [id])
    }

    /// iOS has a notification waiting for this reminder at [at].
    public func setScheduled(_ id: String, at: Int64) throws {
        try db.execute(sql: "UPDATE reminders SET scheduledFor = ? WHERE id = ? AND scheduledFor IS NOT ?", arguments: [at, id, at])
    }

    /// Forgets that iOS was asked to show the reminders still to come that it no longer has.
    /// Reminders whose time has passed keep the mark: iOS showed those.
    public func clearScheduled(except keep: [String], after now: Int64) throws {
        try db.execute(
            sql: "UPDATE reminders SET scheduledFor = NULL WHERE scheduledFor IS NOT NULL AND remindAt > ? AND id NOT IN (\(placeholders(keep.count)))",
            arguments: StatementArguments([now as (any DatabaseValueConvertible)] + keep.map { $0 as (any DatabaseValueConvertible) })
        )
    }

    /// Takes the right to show a reminder: true for the one caller that gets it and false for the
    /// rest, so a notification and a catch-up that meet can't both show the same reminder.
    public func claim(_ id: String) throws -> Bool {
        try db.execute(sql: "UPDATE reminders SET notified = 1 WHERE id = ? AND notified = 0", arguments: [id])
        return db.changesCount > 0
    }

    public func renameId(_ old: String, _ new: String) throws {
        try db.execute(sql: "UPDATE reminders SET id = ? WHERE id = ?", arguments: [new, old])
    }

    public func renameTask(_ old: String, _ new: String) throws {
        try db.execute(sql: "UPDATE reminders SET taskId = ? WHERE taskId = ?", arguments: [new, old])
    }

    public func unsent() throws -> [ReminderEntity] {
        try ReminderEntity.fetchAll(db, sql: "SELECT * FROM reminders WHERE id LIKE 'local:%' AND id NOT IN (SELECT taskId FROM pending_changes)")
    }
}

/// What tasks and reminders made on the phone were called before the server gave them their ids.
public struct RenamedIdDao {
    let db: Database

    public func add(_ localId: String, _ serverId: String) throws {
        try db.execute(sql: "INSERT OR REPLACE INTO renamed_ids (localId, serverId) VALUES (?, ?)", arguments: [localId, serverId])
    }

    public func serverId(_ localId: String) throws -> String? {
        try String.fetchOne(db, sql: "SELECT serverId FROM renamed_ids WHERE localId = ?", arguments: [localId])
    }

    public func localIds(of serverIds: [String]) throws -> [String] {
        guard !serverIds.isEmpty else { return [] }
        return try String.fetchAll(db, sql: "SELECT localId FROM renamed_ids WHERE serverId IN (\(placeholders(serverIds.count)))", arguments: StatementArguments(serverIds))
    }
}

public struct PendingChangeDao {
    let db: Database

    @discardableResult
    public func add(_ change: PendingChange) throws -> Int64 {
        var change = change
        change.seq = 0
        try change.insert(db)
        return db.lastInsertedRowID
    }

    public func all() throws -> [PendingChange] {
        try PendingChange.fetchAll(db, sql: "SELECT * FROM pending_changes ORDER BY seq")
    }

    public func forTask(_ taskId: String) throws -> [PendingChange] {
        try PendingChange.fetchAll(db, sql: "SELECT * FROM pending_changes WHERE taskId = ? ORDER BY seq", arguments: [taskId])
    }

    public func count() throws -> Int {
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM pending_changes") ?? 0
    }

    public func update(_ change: PendingChange) throws {
        try change.update(db)
    }

    /// Swaps an id inside every queued body, when the server gives a project or task its real id.
    public func replaceInBodies(_ old: String, _ new: String) throws {
        try db.execute(sql: "UPDATE pending_changes SET body = REPLACE(body, ?, ?)", arguments: [old, new])
    }

    public func delete(_ seq: Int64) throws {
        try db.execute(sql: "DELETE FROM pending_changes WHERE seq = ?", arguments: [seq])
    }

    public func deleteFrom(_ taskId: String, fromSeq: Int64) throws {
        try db.execute(sql: "DELETE FROM pending_changes WHERE taskId = ? AND seq >= ?", arguments: [taskId, fromSeq])
    }

    public func setAttempted(_ seq: Int64) throws {
        try db.execute(sql: "UPDATE pending_changes SET attempted = 1 WHERE seq = ?", arguments: [seq])
    }

    public func setFailure(_ seq: Int64, _ failure: String?) throws {
        try db.execute(sql: "UPDATE pending_changes SET failure = ? WHERE seq = ?", arguments: [failure, seq])
    }

    public func renameTask(_ localId: String, _ serverId: String) throws {
        try db.execute(sql: "UPDATE pending_changes SET taskId = ? WHERE taskId = ?", arguments: [serverId, localId])
    }
}

public struct SectionDao {
    let db: Database

    public func upsert(_ sections: [SectionEntity]) throws {
        for section in sections { try section.insert(db, onConflict: .replace) }
    }

    public func get(_ id: String) throws -> SectionEntity? { try SectionEntity.fetchOne(db, key: id) }

    public func inProject(_ projectId: String) throws -> [SectionEntity] {
        try SectionEntity.fetchAll(db, sql: "SELECT * FROM sections WHERE projectId = ? ORDER BY \"order\"", arguments: [projectId])
    }

    public func open() throws -> [SectionEntity] {
        try SectionEntity.fetchAll(db, sql: "SELECT * FROM sections WHERE isArchived = 0 ORDER BY \"order\"")
    }

    public func all() throws -> [SectionEntity] {
        try SectionEntity.fetchAll(db, sql: "SELECT * FROM sections ORDER BY \"order\"")
    }

    public func delete(_ ids: [String]) throws {
        guard !ids.isEmpty else { return }
        try db.execute(sql: "DELETE FROM sections WHERE id IN (\(placeholders(ids.count)))", arguments: StatementArguments(ids))
    }

    /// Sections made or changed on the phone stay until the server has them.
    public func deleteOthers(keep: [String]) throws {
        try db.execute(
            sql: "DELETE FROM sections WHERE id NOT IN (\(placeholders(keep.count))) AND id NOT LIKE 'local:%' AND id NOT IN (SELECT taskId FROM pending_changes)",
            arguments: StatementArguments(keep)
        )
    }

    public func renameId(_ old: String, _ new: String) throws {
        try db.execute(sql: "UPDATE sections SET id = ? WHERE id = ?", arguments: [new, old])
    }

    public func unsent() throws -> [SectionEntity] {
        try SectionEntity.fetchAll(db, sql: "SELECT * FROM sections WHERE id LIKE 'local:%' AND id NOT IN (SELECT taskId FROM pending_changes)")
    }

    public func moveProject(_ old: String, _ new: String) throws {
        try db.execute(sql: "UPDATE sections SET projectId = ? WHERE projectId = ?", arguments: [new, old])
    }
}

public struct ConflictDao {
    let db: Database

    public func upsert(_ conflict: Conflict) throws { try conflict.insert(db, onConflict: .replace) }

    public func delete(_ taskId: String) throws {
        try db.execute(sql: "DELETE FROM conflicts WHERE taskId = ?", arguments: [taskId])
    }

    public func all() throws -> [Conflict] { try Conflict.fetchAll(db) }
}

public struct ProjectDao {
    let db: Database

    public func inbox() throws -> ProjectEntity? {
        try ProjectEntity.fetchOne(db, sql: "SELECT * FROM projects WHERE isInbox = 1 LIMIT 1")
    }

    public func all() throws -> [ProjectEntity] {
        try ProjectEntity.fetchAll(db, sql: "SELECT * FROM projects ORDER BY \"order\"")
    }

    public func get(_ id: String) throws -> ProjectEntity? { try ProjectEntity.fetchOne(db, key: id) }

    public func renameId(_ old: String, _ new: String) throws {
        try db.execute(sql: "UPDATE projects SET id = ? WHERE id = ?", arguments: [new, old])
    }

    public func unsent() throws -> [ProjectEntity] {
        try ProjectEntity.fetchAll(db, sql: "SELECT * FROM projects WHERE isInbox = 0 AND id LIKE 'local:%' AND id NOT IN (SELECT taskId FROM pending_changes)")
    }

    public func renameParent(_ old: String, _ new: String) throws {
        try db.execute(sql: "UPDATE projects SET parentId = ? WHERE parentId = ?", arguments: [new, old])
    }

    public func upsert(_ projects: [ProjectEntity]) throws {
        for project in projects { try project.insert(db, onConflict: .replace) }
    }

    public func delete(_ id: String) throws {
        try db.execute(sql: "DELETE FROM projects WHERE id = ?", arguments: [id])
    }

    /// Projects made or changed on the phone stay until the server has them, and so do projects
    /// archived here: the server stops listing them, and they're what Archived shows.
    public func deleteOthers(keep: [String]) throws {
        try db.execute(
            sql: "DELETE FROM projects WHERE id NOT IN (\(placeholders(keep.count))) AND id NOT LIKE 'local:%' AND isArchived = 0 AND deletedAt IS NULL AND id NOT IN (SELECT taskId FROM pending_changes)",
            arguments: StatementArguments(keep)
        )
    }

    /// Projects in Trash, without sub-projects of one that's in Trash too.
    public func trash() throws -> [ProjectEntity] {
        try ProjectEntity.fetchAll(
            db,
            sql: "SELECT * FROM projects WHERE deletedAt IS NOT NULL AND (parentId IS NULL OR parentId NOT IN (SELECT id FROM projects WHERE deletedAt IS NOT NULL)) ORDER BY deletedAt DESC"
        )
    }
}

public struct LabelDao {
    let db: Database

    public func upsert(_ labels: [LabelEntity]) throws {
        for label in labels { try label.insert(db, onConflict: .replace) }
    }

    public func all() throws -> [LabelEntity] {
        try LabelEntity.fetchAll(db, sql: "SELECT * FROM labels ORDER BY \"order\"")
    }

    public func get(_ id: String) throws -> LabelEntity? { try LabelEntity.fetchOne(db, key: id) }

    public func delete(_ id: String) throws {
        try db.execute(sql: "DELETE FROM labels WHERE id = ?", arguments: [id])
    }

    public func deleteOthers(keep: [String]) throws {
        try db.execute(
            sql: "DELETE FROM labels WHERE id NOT IN (\(placeholders(keep.count))) AND id NOT LIKE 'local:%' AND id NOT IN (SELECT taskId FROM pending_changes)",
            arguments: StatementArguments(keep)
        )
    }

    public func renameId(_ old: String, _ new: String) throws {
        try db.execute(sql: "UPDATE labels SET id = ? WHERE id = ?", arguments: [new, old])
    }

    public func unsent() throws -> [LabelEntity] {
        try LabelEntity.fetchAll(db, sql: "SELECT * FROM labels WHERE id LIKE 'local:%' AND id NOT IN (SELECT taskId FROM pending_changes)")
    }
}

public struct FilterDao {
    let db: Database

    public func upsert(_ filters: [FilterEntity]) throws {
        for filter in filters { try filter.insert(db, onConflict: .replace) }
    }

    public func all() throws -> [FilterEntity] {
        try FilterEntity.fetchAll(db, sql: "SELECT * FROM filters ORDER BY \"order\"")
    }

    public func get(_ id: String) throws -> FilterEntity? { try FilterEntity.fetchOne(db, key: id) }

    public func delete(_ id: String) throws {
        try db.execute(sql: "DELETE FROM filters WHERE id = ?", arguments: [id])
    }

    public func deleteOthers(keep: [String]) throws {
        try db.execute(
            sql: "DELETE FROM filters WHERE id NOT IN (\(placeholders(keep.count))) AND id NOT LIKE 'local:%' AND id NOT IN (SELECT taskId FROM pending_changes)",
            arguments: StatementArguments(keep)
        )
    }

    public func renameId(_ old: String, _ new: String) throws {
        try db.execute(sql: "UPDATE filters SET id = ? WHERE id = ?", arguments: [new, old])
    }

    public func unsent() throws -> [FilterEntity] {
        try FilterEntity.fetchAll(db, sql: "SELECT * FROM filters WHERE id LIKE 'local:%' AND id NOT IN (SELECT taskId FROM pending_changes)")
    }
}
