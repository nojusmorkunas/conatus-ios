import Foundation

// The shapes the server sends, from its route handlers in app/api and the zod schemas in
// lib/validation.ts, as on Android. Unknown fields are ignored and missing ones take the server's
// defaults, so a newer server doesn't break an older app.

private extension KeyedDecodingContainer {
    func value<T: Decodable>(_ key: Key, default fallback: T) throws -> T {
        try decodeIfPresent(T.self, forKey: key) ?? fallback
    }
}

public struct HealthDTO: Decodable, Sendable {
    public var status: String
}

public struct DeviceTokenDTO: Decodable, Sendable {
    public var id: String
    public var token: String
}

public struct ContextDTO: Decodable, Sendable {
    public var today: String
    public var user: UserDTO
}

/// [weekStart] is 0 for Sunday to 6 for Saturday. [dateFormat] is yyyy-MM-dd, MM/dd/yyyy, dd/MM/yyyy, dd.MM.yyyy or dd MMM yyyy.
public struct UserDTO: Decodable, Sendable {
    public var id: String
    public var username: String
    public var name: String?
    public var timezone: String
    public var weekStart: Int?
    public var dateFormat: String?
    /// Whether the server emails reminders as well.
    public var emailReminders: Bool?
    /// False when the server can't email reminders: no SMTP, or no address. Older servers don't say.
    public var emailRemindersAvailable: Bool
    /// True when the server posts to a phone's push address when a reminder comes due. Older servers don't say.
    public var pushReminders: Bool

    enum CodingKeys: String, CodingKey { case id, username, name, timezone, weekStart, dateFormat, emailReminders, emailRemindersAvailable, pushReminders }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        username = try c.decode(String.self, forKey: .username)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        timezone = try c.decode(String.self, forKey: .timezone)
        weekStart = try c.decodeIfPresent(Int.self, forKey: .weekStart)
        dateFormat = try c.decodeIfPresent(String.self, forKey: .dateFormat)
        emailReminders = try c.decodeIfPresent(Bool.self, forKey: .emailReminders)
        emailRemindersAvailable = try c.value(.emailRemindersAvailable, default: true)
        pushReminders = try c.value(.pushReminders, default: false)
    }
}

public struct CommentDTO: Decodable, Sendable {
    public var id: String
    public var taskId: String?
    public var projectId: String?
    public var userId: String?
    public var content: String
    public var createdAt: String
    public var updatedAt: String

    public func toEntity() -> CommentEntity {
        CommentEntity(id: id, taskId: taskId, projectId: projectId, content: content, createdAt: createdAt, updatedAt: updatedAt, userId: userId)
    }
}

public struct ReminderDTO: Decodable, Sendable, Equatable {
    public var id: String
    public var taskId: String
    public var remindAt: String
    /// Set on one that keeps its distance to the task's date. Older servers don't have those.
    public var offsetMinutes: Int?

    public init(id: String, taskId: String, remindAt: String, offsetMinutes: Int? = nil) {
        self.id = id
        self.taskId = taskId
        self.remindAt = remindAt
        self.offsetMinutes = offsetMinutes
    }
}

/// A saved filter: a [query] in the language of Domain/Filter.swift.
public struct FilterDTO: Decodable, Sendable {
    public var id: String
    public var name: String
    public var query: String
    public var isFavorite: Bool?
    public var order: String?

    public func toEntity() -> FilterEntity {
        FilterEntity(id: id, name: name, query: query, isFavorite: isFavorite ?? false, order: order ?? "")
    }
}

/// A file on a task. [size] is in bytes, [userId] who added it.
public struct AttachmentDTO: Decodable, Hashable, Sendable, Identifiable {
    public var id: String
    public var filename: String
    public var contentType: String?
    public var size: Int64?
    public var userId: String?
}

public struct MembersDTO: Decodable, Sendable {
    public var owner: MemberDTO
    public var collaborators: [MemberDTO]
}

/// The owner comes without a [role].
public struct MemberDTO: Decodable, Sendable {
    public var userId: String
    public var username: String
    public var role: String?
}

public struct TaskPageDTO: Decodable, Sendable {
    public var items: [TaskDTO]
    public var nextCursor: String?
    public var serverTime: String

    public init(items: [TaskDTO], nextCursor: String?, serverTime: String) {
        self.items = items
        self.nextCursor = nextCursor
        self.serverTime = serverTime
    }
}

public struct LabelRefDTO: Decodable, Sendable, Equatable {
    public var id: String
}

public struct TaskDTO: Decodable, Sendable, Equatable {
    public var id: String
    public var projectId: String
    public var sectionId: String?
    public var parentId: String?
    public var content: String
    public var description: String?
    public var priority: Int
    public var dueDate: String?
    public var dueTime: String?
    public var deadlineDate: String?
    public var recurrence: String?
    public var durationMinutes: Int?
    public var isCompleted: Bool
    public var completedAt: String?
    public var deletedAt: String?
    public var recurrenceEndDate: String?
    public var order: String
    public var updatedAt: String
    public var labels: [LabelRefDTO]
    public var commentCount: Int
    public var recurrenceDay: Int?
    public var blockedBy: [String]
    public var assigneeId: String?

    enum CodingKeys: String, CodingKey {
        case recurrenceDay, blockedBy, assigneeId
        case id, projectId, sectionId, parentId, content, description, priority, dueDate, dueTime, deadlineDate, recurrence
        case durationMinutes, isCompleted, completedAt, deletedAt, recurrenceEndDate, order, updatedAt, labels, commentCount
    }

    public init(
        id: String, projectId: String, sectionId: String? = nil, parentId: String? = nil, content: String, description: String? = nil,
        priority: Int = 4, dueDate: String? = nil, dueTime: String? = nil, deadlineDate: String? = nil, recurrence: String? = nil,
        durationMinutes: Int? = nil, isCompleted: Bool = false, completedAt: String? = nil, deletedAt: String? = nil,
        recurrenceEndDate: String? = nil, order: String = "", updatedAt: String, labels: [LabelRefDTO] = [], commentCount: Int = 0,
        recurrenceDay: Int? = nil, blockedBy: [String] = [], assigneeId: String? = nil
    ) {
        self.id = id
        self.projectId = projectId
        self.sectionId = sectionId
        self.parentId = parentId
        self.content = content
        self.description = description
        self.priority = priority
        self.dueDate = dueDate
        self.dueTime = dueTime
        self.deadlineDate = deadlineDate
        self.recurrence = recurrence
        self.durationMinutes = durationMinutes
        self.isCompleted = isCompleted
        self.completedAt = completedAt
        self.deletedAt = deletedAt
        self.recurrenceEndDate = recurrenceEndDate
        self.order = order
        self.updatedAt = updatedAt
        self.labels = labels
        self.commentCount = commentCount
        self.recurrenceDay = recurrenceDay
        self.blockedBy = blockedBy
        self.assigneeId = assigneeId
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decode(String.self, forKey: .id),
            projectId: try c.decode(String.self, forKey: .projectId),
            sectionId: try c.decodeIfPresent(String.self, forKey: .sectionId),
            parentId: try c.decodeIfPresent(String.self, forKey: .parentId),
            content: try c.decode(String.self, forKey: .content),
            description: try c.decodeIfPresent(String.self, forKey: .description),
            priority: try c.value(.priority, default: 4),
            dueDate: try c.decodeIfPresent(String.self, forKey: .dueDate),
            dueTime: try c.decodeIfPresent(String.self, forKey: .dueTime),
            deadlineDate: try c.decodeIfPresent(String.self, forKey: .deadlineDate),
            recurrence: try c.decodeIfPresent(String.self, forKey: .recurrence),
            durationMinutes: try c.decodeIfPresent(Int.self, forKey: .durationMinutes),
            isCompleted: try c.value(.isCompleted, default: false),
            completedAt: try c.decodeIfPresent(String.self, forKey: .completedAt),
            deletedAt: try c.decodeIfPresent(String.self, forKey: .deletedAt),
            recurrenceEndDate: try c.decodeIfPresent(String.self, forKey: .recurrenceEndDate),
            order: try c.value(.order, default: ""),
            updatedAt: try c.decode(String.self, forKey: .updatedAt),
            labels: try c.value(.labels, default: []),
            commentCount: try c.value(.commentCount, default: 0),
            recurrenceDay: try c.decodeIfPresent(Int.self, forKey: .recurrenceDay),
            blockedBy: try c.value(.blockedBy, default: []),
            assigneeId: try c.decodeIfPresent(String.self, forKey: .assigneeId)
        )
    }

    public func toEntity() -> TaskEntity {
        TaskEntity(
            id: id, projectId: projectId, sectionId: sectionId, parentId: parentId, content: content, description: description ?? "",
            priority: priority, dueDate: dueDate, dueTime: dueTime, deadlineDate: deadlineDate, recurrence: recurrence,
            durationMinutes: durationMinutes, isCompleted: isCompleted, order: order, updatedAt: updatedAt,
            labelIds: labels.map(\.id), commentCount: commentCount, completedAt: completedAt, deletedAt: deletedAt,
            recurrenceEndDate: recurrenceEndDate, recurrenceDay: recurrenceDay, blockedBy: blockedBy, assigneeId: assigneeId
        )
    }

    public func with(_ change: (inout TaskDTO) -> Void) -> TaskDTO {
        var copy = self
        change(&copy)
        return copy
    }
}

public struct ProjectDTO: Decodable, Sendable {
    public var id: String
    public var parentId: String?
    public var name: String
    public var color: String
    public var isFavorite: Bool
    public var isInbox: Bool
    public var order: String
    public var shared: Bool
    public var isArchived: Bool
    public var icon: String?
    /// "owner", "editor", "commenter" or "viewer". Older servers don't say.
    public var role: String?

    enum CodingKeys: String, CodingKey { case id, parentId, name, color, isFavorite, isInbox, order, shared, isArchived, icon, role }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        parentId = try c.decodeIfPresent(String.self, forKey: .parentId)
        name = try c.decode(String.self, forKey: .name)
        color = try c.value(.color, default: "gray")
        isFavorite = try c.value(.isFavorite, default: false)
        isInbox = try c.value(.isInbox, default: false)
        order = try c.value(.order, default: "")
        shared = try c.value(.shared, default: false)
        isArchived = try c.value(.isArchived, default: false)
        icon = try c.decodeIfPresent(String.self, forKey: .icon)
        role = try c.decodeIfPresent(String.self, forKey: .role)
    }

    public func toEntity() -> ProjectEntity {
        ProjectEntity(id: id, parentId: parentId, name: name, color: color, isFavorite: isFavorite, isInbox: isInbox, order: order, shared: shared, isArchived: isArchived, icon: icon, role: role)
    }
}

public struct SectionDTO: Decodable, Sendable {
    public var id: String
    public var projectId: String
    public var name: String
    public var order: String
    public var isArchived: Bool

    enum CodingKeys: String, CodingKey { case id, projectId, name, order, isArchived }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        projectId = try c.decode(String.self, forKey: .projectId)
        name = try c.decode(String.self, forKey: .name)
        order = try c.value(.order, default: "")
        isArchived = try c.value(.isArchived, default: false)
    }

    public func toEntity() -> SectionEntity {
        SectionEntity(id: id, projectId: projectId, name: name, order: order, isArchived: isArchived)
    }
}

public struct LabelDTO: Decodable, Sendable {
    public var id: String
    public var name: String
    public var color: String
    public var isFavorite: Bool
    public var order: String

    enum CodingKeys: String, CodingKey { case id, name, color, isFavorite, order }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        color = try c.value(.color, default: "gray")
        isFavorite = try c.value(.isFavorite, default: false)
        order = try c.value(.order, default: "")
    }

    public func toEntity() -> LabelEntity {
        LabelEntity(id: id, name: name, color: color, isFavorite: isFavorite, order: order)
    }
}

/// Anything with an id, for the create calls whose response only needs its id.
public struct CreatedDTO: Decodable, Sendable {
    public var id: String
}
