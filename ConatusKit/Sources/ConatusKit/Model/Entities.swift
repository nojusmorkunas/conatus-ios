import Foundation

// The rest of what the phone stores, with the same fields as Android's Room entities.

public let localIdPrefix = "local:"

public extension String {
    /// Made on the phone; the server doesn't have it yet.
    var isLocalId: Bool { hasPrefix(localIdPrefix) }
}

public func newLocalId() -> String { localIdPrefix + UUID().uuidString.lowercased() }

public struct ProjectEntity: Hashable, Sendable, Identifiable {
    public var id: String
    public var parentId: String?
    public var name: String
    public var color: String
    public var isFavorite: Bool
    public var isInbox: Bool
    public var order: String
    public var shared: Bool
    /// Archived projects hide from every list; the server stops sending them and their tasks.
    public var isArchived: Bool
    /// An ISO instant. Set while the project is in Trash.
    public var deletedAt: String?
    /// One of the web's icon names ("home", "work"); none or one the phone doesn't know shows a folder.
    public var icon: String?
    /// What the user may do in it, as the server names it. Nil from servers before roles and on the phone's own projects.
    public var role: String?

    public var access: Role { Role(role, shared: shared) }

    /// Whether it's in the lists: not archived and not in Trash.
    public var isOpen: Bool { !isArchived && deletedAt == nil }

    public init(
        id: String, parentId: String? = nil, name: String, color: String = "gray", isFavorite: Bool = false, isInbox: Bool = false,
        order: String = "", shared: Bool = false, isArchived: Bool = false, deletedAt: String? = nil, icon: String? = nil, role: String? = nil
    ) {
        self.id = id
        self.parentId = parentId
        self.name = name
        self.color = color
        self.isFavorite = isFavorite
        self.isInbox = isInbox
        self.order = order
        self.shared = shared
        self.isArchived = isArchived
        self.deletedAt = deletedAt
        self.icon = icon
        self.role = role
    }

    public func with(_ change: (inout ProjectEntity) -> Void) -> ProjectEntity {
        var copy = self
        change(&copy)
        return copy
    }
}

public struct SectionEntity: Hashable, Sendable, Identifiable {
    public var id: String
    public var projectId: String
    public var name: String
    public var order: String
    public var isArchived: Bool

    public init(id: String, projectId: String, name: String, order: String = "", isArchived: Bool = false) {
        self.id = id
        self.projectId = projectId
        self.name = name
        self.order = order
        self.isArchived = isArchived
    }

    public func with(_ change: (inout SectionEntity) -> Void) -> SectionEntity {
        var copy = self
        change(&copy)
        return copy
    }
}

public struct LabelEntity: Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var color: String
    public var isFavorite: Bool
    public var order: String

    public init(id: String, name: String, color: String = "gray", isFavorite: Bool = false, order: String = "") {
        self.id = id
        self.name = name
        self.color = color
        self.isFavorite = isFavorite
        self.order = order
    }

    public func with(_ change: (inout LabelEntity) -> Void) -> LabelEntity {
        var copy = self
        change(&copy)
        return copy
    }
}

/// A saved filter: a [query] over the open tasks, in the language of Domain/Filter.swift.
public struct FilterEntity: Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var query: String
    public var isFavorite: Bool
    public var order: String

    public init(id: String, name: String, query: String, isFavorite: Bool = false, order: String = "") {
        self.id = id
        self.name = name
        self.query = query
        self.isFavorite = isFavorite
        self.order = order
    }

    public func with(_ change: (inout FilterEntity) -> Void) -> FilterEntity {
        var copy = self
        change(&copy)
        return copy
    }
}

/// What a queued change names: a task, or a project, section, label, comment, reminder or filter.
public enum ChangeTarget: String, Sendable, CaseIterable {
    case task = "Task", project = "Project", section = "Section", label = "Label", comment = "Comment", reminder = "Reminder", filter = "Filter"
}

/// [place] moves a task among its siblings: {sectionId, parentId, afterId}, as drag and drop does on the web.
public enum ChangeKind: String, Sendable, CaseIterable {
    case create = "Create", update = "Update", complete = "Complete", reopen = "Reopen", setLabels = "SetLabels"
    case delete = "Delete", restore = "Restore", place = "Place"
}

/// A change made on the phone that the server hasn't confirmed yet, queued only while a server is
/// connected. Changes go out in [seq] order. [body] is the exact JSON sent, so a retry is
/// byte-identical (the server's idempotency check compares bodies). [base] holds the values the
/// change replaced, for the three-way merge that spots conflicts. A change the server rejected
/// keeps its [failure] until the user retries or discards it; later changes to the same item wait.
public struct PendingChange: Hashable, Sendable, Identifiable {
    public var seq: Int64
    /// The id of what changed (see [target]): a server id, or a local id before the server has it.
    public var taskId: String
    public var kind: ChangeKind
    public var body: String
    /// What the change is, in words, for the list of changes that couldn't sync.
    public var summary: String
    public var idempotencyKey: String?
    public var failure: String?
    /// Epoch milliseconds.
    public var createdAt: Int64
    public var base: String?
    public var target: ChangeTarget
    /// A repeating task's completion that may have reached the server: taking it back now takes a change of its own.
    public var attempted: Bool

    public var id: Int64 { seq }

    public init(
        seq: Int64 = 0, taskId: String, kind: ChangeKind, body: String, summary: String, idempotencyKey: String? = nil,
        failure: String? = nil, createdAt: Int64 = Int64(Date().timeIntervalSince1970 * 1000), base: String? = nil, target: ChangeTarget = .task, attempted: Bool = false
    ) {
        self.seq = seq
        self.taskId = taskId
        self.kind = kind
        self.body = body
        self.summary = summary
        self.idempotencyKey = idempotencyKey
        self.failure = failure
        self.createdAt = createdAt
        self.base = base
        self.target = target
        self.attempted = attempted
    }

    public func with(_ change: (inout PendingChange) -> Void) -> PendingChange {
        var copy = self
        change(&copy)
        return copy
    }
}

/// A task changed on this phone and elsewhere since the last sync, in the same fields and to
/// different values. Its queued changes wait until the user keeps one side. [theirs] is the
/// server's values of those fields as JSON; [deleted] means the server deleted it instead.
public struct Conflict: Hashable, Sendable, Identifiable {
    public var taskId: String
    public var theirs: String
    public var deleted: Bool

    public var id: String { taskId }

    public init(taskId: String, theirs: String, deleted: Bool = false) {
        self.taskId = taskId
        self.theirs = theirs
        self.deleted = deleted
    }
}

/// A comment on a task or on a project; exactly one of [taskId] and [projectId] is set, as on the server.
public struct CommentEntity: Hashable, Sendable, Identifiable {
    public var id: String
    public var taskId: String?
    public var projectId: String?
    public var content: String
    /// ISO instants.
    public var createdAt: String
    public var updatedAt: String
    /// Who wrote it; nil for one written on this phone before it had a server.
    public var userId: String?

    public init(id: String, taskId: String?, projectId: String?, content: String, createdAt: String, updatedAt: String, userId: String?) {
        self.id = id
        self.taskId = taskId
        self.projectId = projectId
        self.content = content
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.userId = userId
    }
}

/// A reminder for a task at [remindAt], in epoch milliseconds. One with [offsetMinutes] keeps that
/// distance to the task's date and moves with it. [notified] is this phone's own: it has shown it.
public struct ReminderEntity: Hashable, Sendable, Identifiable {
    public var id: String
    public var taskId: String
    public var remindAt: Int64
    public var notified: Bool
    /// The time iOS was last asked to show this reminder at, or nil if it never was.
    public var scheduledFor: Int64?
    public var offsetMinutes: Int?

    public init(id: String, taskId: String, remindAt: Int64, notified: Bool = false, scheduledFor: Int64? = nil, offsetMinutes: Int? = nil) {
        self.id = id
        self.taskId = taskId
        self.remindAt = remindAt
        self.notified = notified
        self.scheduledFor = scheduledFor
        self.offsetMinutes = offsetMinutes
    }

    /// True when iOS was asked to show this reminder at its current time, so iOS rings it, with
    /// the app stopped or not. Gone from Notification Center doesn't mean it never rang.
    public var scheduledWithIOS: Bool { scheduledFor == remindAt }

    public var date: Date { Date(timeIntervalSince1970: TimeInterval(remindAt) / 1000) }
}

public struct SubtaskCount: Hashable, Sendable {
    public var parentId: String
    public var total: Int
    public var done: Int
}

public struct ProjectCount: Hashable, Sendable {
    public var projectId: String
    public var open: Int
}

// MARK: Time helpers shared by sync and the screens

// ISO8601DateFormatter is thread-safe once configured.
nonisolated(unsafe) private let isoFormatter: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
}()

nonisolated(unsafe) private let isoFormatterPlain: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter
}()

/// The current instant as the server writes them ("2026-10-26T10:00:00.000Z").
public func nowInstant() -> String { instantString(Date()) }

public func instantString(_ date: Date) -> String {
    isoFormatter.string(from: date)
}

public func instantString(millis: Int64) -> String { instantString(Date(timeIntervalSince1970: TimeInterval(millis) / 1000)) }

/// The server's ISO instant as a date, with or without fractional seconds.
public func parseInstant(_ value: String) -> Date? {
    isoFormatter.date(from: value) ?? isoFormatterPlain.date(from: value)
}

/// The server's ISO instant as epoch milliseconds (0 for something unreadable).
public func instantToMillis(_ value: String) -> Int64 {
    parseInstant(value).map { Int64(($0.timeIntervalSince1970 * 1000).rounded()) } ?? 0
}

/// A wall-clock time like "2026-10-28T09:00" (what quick add reads) in [zone], as epoch milliseconds.
public func localTimeToMillis(_ value: String, zone: TimeZone) -> Int64? {
    let parts = value.split(separator: "T")
    guard parts.count == 2, let date = LocalDate(iso: String(parts[0])) else { return nil }
    let clock = parts[1].split(separator: ":")
    guard clock.count >= 2, let hour = Int(clock[0]), let minute = Int(clock[1]), (0...23).contains(hour), (0...59).contains(minute) else { return nil }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    guard let instant = calendar.date(from: DateComponents(year: date.year, month: date.month, day: date.day, hour: hour, minute: minute)) else { return nil }
    return Int64(instant.timeIntervalSince1970 * 1000)
}

public func nowMillis() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
