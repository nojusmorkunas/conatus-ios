import Foundation

/// A task as the phone stores it: the same fields as Android's TaskEntity and the server's API.
/// The database layer (phase 2) reads and writes this type directly.
public struct TaskEntity: Hashable, Sendable, Identifiable {
    public var id: String
    public var projectId: String
    public var sectionId: String?
    public var parentId: String?
    public var content: String
    public var description: String
    public var priority: Int
    /// "YYYY-MM-DD" in the user's time zone, as the server stores it.
    public var dueDate: String?
    /// "HH:mm".
    public var dueTime: String?
    public var deadlineDate: String?
    public var recurrence: String?
    public var durationMinutes: Int?
    public var isCompleted: Bool
    public var order: String
    public var updatedAt: String
    public var labelIds: [String]
    public var commentCount: Int
    /// An ISO instant. Set while the task is completed.
    public var completedAt: String?
    /// An ISO instant. Set while the task is in Trash.
    public var deletedAt: String?
    /// The last date a repeating task runs on, inclusive.
    public var recurrenceEndDate: String?
    /// The day of the month a repeat goes back to, set while a shorter month holds the task on an earlier one.
    public var recurrenceDay: Int?
    /// The tasks to do first.
    public var blockedBy: [String]
    /// Whose task it is, in a shared project.
    public var assigneeId: String?

    public init(
        id: String, projectId: String, sectionId: String? = nil, parentId: String? = nil,
        content: String, description: String = "", priority: Int = 4,
        dueDate: String? = nil, dueTime: String? = nil, deadlineDate: String? = nil, recurrence: String? = nil,
        durationMinutes: Int? = nil, isCompleted: Bool = false, order: String = "", updatedAt: String = "",
        labelIds: [String] = [], commentCount: Int = 0,
        completedAt: String? = nil, deletedAt: String? = nil, recurrenceEndDate: String? = nil,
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
        self.order = order
        self.updatedAt = updatedAt
        self.labelIds = labelIds
        self.commentCount = commentCount
        self.completedAt = completedAt
        self.deletedAt = deletedAt
        self.recurrenceEndDate = recurrenceEndDate
        self.recurrenceDay = recurrenceDay
        self.blockedBy = blockedBy
        self.assigneeId = assigneeId
    }

    /// A copy with some fields changed (Kotlin's `copy`).
    public func with(_ change: (inout TaskEntity) -> Void) -> TaskEntity {
        var copy = self
        change(&copy)
        return copy
    }
}
