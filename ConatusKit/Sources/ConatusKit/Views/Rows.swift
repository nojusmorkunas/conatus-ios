import Foundation
import GRDB

// What the lists show, already looked up: a port of the row-building half of Android's
// TodayViewModel and ProjectViewModel. Every layout and the widget build their rows from these.

/** A project as navigation shows it: tabs, the sidebar and the project in a task row. */
public struct ProjectItem: Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var color: String
    public var parentId: String?
    public var isInbox: Bool
    public var isFavorite: Bool
    public var open: Int
    public var icon: String?

    public init(id: String, name: String, color: String, parentId: String?, isInbox: Bool, isFavorite: Bool = false, open: Int, icon: String? = nil) {
        self.id = id
        self.name = name
        self.color = color
        self.parentId = parentId
        self.isInbox = isInbox
        self.isFavorite = isFavorite
        self.open = open
        self.icon = icon
    }
}

public struct LabelItem: Hashable, Sendable {
    public var id: String
    public var name: String
    public var color: String
}

/** Where a task stands with the server. Sync is silent: only a problem the user must settle shows. */
public enum SyncMark: Hashable, Sendable {
    case synced
    case failed(String)
    case conflict
}

/** Everything a task row in any layout needs. */
public struct TaskRow: Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var description: String
    public var priority: Int
    public var due: LocalDate?
    public var time: String?
    public var recurring: Bool
    public var deadline: LocalDate?
    public var minutes: Int?
    public var comments: Int
    public var subtasksDone: Int
    public var subtasksTotal: Int
    public var labels: [LabelItem]
    public var project: ProjectItem?
    public var done: Bool
    public var sync: SyncMark
    public var parentId: String?
}

/** A conflict with the task as the phone has it, for showing both versions. */
public struct ConflictItem: Hashable, Sendable, Identifiable {
    public var conflict: Conflict
    public var task: TaskEntity?
    public var id: String { conflict.taskId }
}

/** The problems queued for each task, as the rows show them. */
struct Queue {
    let failures: [String: String]
    let conflicted: Set<String>

    init(changes: [PendingChange], conflicts: [Conflict]) {
        var failures: [String: String] = [:]
        for change in changes { if let failure = change.failure { failures[change.taskId] = failure } }
        self.failures = failures
        conflicted = Set(conflicts.map(\.taskId))
    }

    func mark(_ taskId: String) -> SyncMark {
        if conflicted.contains(taskId) { return .conflict }
        return failures[taskId].map(SyncMark.failed) ?? .synced
    }
}

/** Everything a list needs to turn tasks into rows, read in one go. */
public struct RowLookups: Sendable {
    /** Projects not archived or in Trash, with their open counts, in order. */
    public let projects: [ProjectItem]
    public let labels: [LabelEntity]
    let subtasks: [String: SubtaskCount]
    let queue: Queue
    let projectsById: [String: ProjectItem]
    let labelsById: [String: LabelEntity]

    init(projects: [ProjectItem], labels: [LabelEntity], subtasks: [SubtaskCount], queue: Queue) {
        self.projects = projects
        self.labels = labels
        self.subtasks = Dictionary(subtasks.map { ($0.parentId, $0) }, uniquingKeysWith: { first, _ in first })
        self.queue = queue
        projectsById = Dictionary(projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        labelsById = Dictionary(labels.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    public func row(_ task: TaskEntity) -> TaskRow {
        let counts = subtasks[task.id]
        return TaskRow(
            id: task.id, title: task.content, description: task.description, priority: task.priority,
            due: task.dueDate.flatMap(LocalDate.init(iso:)), time: task.dueTime, recurring: task.recurrence != nil,
            deadline: task.deadlineDate.flatMap(LocalDate.init(iso:)), minutes: task.durationMinutes, comments: task.commentCount,
            subtasksDone: counts?.done ?? 0, subtasksTotal: counts?.total ?? 0,
            labels: task.labelIds.compactMap { labelsById[$0] }.map { LabelItem(id: $0.id, name: $0.name, color: $0.color) },
            project: projectsById[task.projectId], done: task.isCompleted, sync: queue.mark(task.id), parentId: task.parentId
        )
    }

    public func project(_ id: String) -> ProjectItem? { projectsById[id] }

    /// Reads them all in one transaction.
    public static func fetch(_ db: Database) throws -> RowLookups {
        let open = Dictionary(try db.tasks.openCounts().map { ($0.projectId, $0.open) }, uniquingKeysWith: { first, _ in first })
        let projects = try db.projects.all().filter { !$0.isArchived && $0.deletedAt == nil }.map { project in
            ProjectItem(
                id: project.id, name: project.name, color: project.color, parentId: project.parentId, isInbox: project.isInbox,
                isFavorite: project.isFavorite, open: open[project.id] ?? 0, icon: project.icon
            )
        }
        return RowLookups(
            projects: projects, labels: try db.labels.all(), subtasks: try db.tasks.subtaskCounts(),
            queue: Queue(changes: try db.changes.all(), conflicts: try db.conflicts.all())
        )
    }
}

public extension Array where Element == ProjectItem {
    /// Projects as a tree: the Inbox first, then each top-level project followed by its sub-projects, with their depth.
    func inTreeOrder() -> [(project: ProjectItem, depth: Int)] {
        let ids = Set(map(\.id))
        let children = Dictionary(grouping: self, by: { $0.parentId })
        var out: [(ProjectItem, Int)] = []
        func visit(_ project: ProjectItem, _ depth: Int) {
            out.append((project, depth))
            for child in children[project.id] ?? [] { visit(child, depth + 1) }
        }
        // A project whose parent isn't visible (archived, or shared without it) shows at the top level.
        let roots = filter { $0.parentId == nil || !ids.contains($0.parentId!) }
        for project in roots.stableSorted(by: { $0.isInbox && !$1.isInbox }) { visit(project, 0) }
        return out
    }
}

// MARK: Lists

/** A task in a list, at its depth under its parents. */
public struct TreeRow: Hashable, Sendable, Identifiable {
    public var row: TaskRow
    public var task: TaskEntity
    public var depth: Int
    public var id: String { task.id }

    public init(row: TaskRow, task: TaskEntity, depth: Int) {
        self.row = row
        self.task = task
        self.depth = depth
    }
}

/** One section (nil for the tasks above the first section) with its tasks as a tree. */
public struct SectionGroup: Hashable, Sendable, Identifiable {
    public var section: SectionEntity?
    public var rows: [TreeRow]
    public var id: String { section?.id ?? "" }

    public init(section: SectionEntity?, rows: [TreeRow]) {
        self.section = section
        self.rows = rows
    }
}

/** Tasks as a tree in project order. A sub-task whose parent isn't in [tasks] (completed, say) shows at the top level. */
public func treeOf(_ tasks: [TaskEntity]) -> [(task: TaskEntity, depth: Int)] {
    let ids = Set(tasks.map(\.id))
    let children = Dictionary(grouping: tasks, by: { task in task.parentId.flatMap { ids.contains($0) ? $0 : nil } ?? "" })
    var out: [(TaskEntity, Int)] = []
    func visit(_ task: TaskEntity, _ depth: Int) {
        out.append((task, depth))
        for child in (children[task.id] ?? []).stableSorted(by: { $0.order < $1.order }) { visit(child, depth + 1) }
    }
    for root in (children[""] ?? []).stableSorted(by: { $0.order < $1.order }) { visit(root, 0) }
    return out
}

/** What a project or label page shows. */
public struct ListState: Sendable {
    public var today: LocalDate
    public var project: ProjectEntity?
    public var label: LabelEntity?
    public var groups: [SectionGroup]
    public var archivedSections: [SectionEntity]
    public var board: Bool
    public var lookups: RowLookups
    public var allProjects: [ProjectEntity]

    public var title: String { project?.name ?? label?.name ?? "" }
    public var sections: [SectionEntity] { groups.compactMap(\.section) }

    /// Reads a project's page ([projectId]) or a label's ([labelId]).
    public static func fetch(_ db: Database, projectId: String?, labelId: String?, today: LocalDate, board: Set<String>) throws -> ListState {
        let lookups = try RowLookups.fetch(db)
        let allProjects = try db.projects.all()
        func tree(_ tasks: [TaskEntity]) -> [TreeRow] {
            treeOf(tasks).map { TreeRow(row: lookups.row($0.task), task: $0.task, depth: $0.depth) }
        }
        if let labelId {
            // A label gathers tasks from every project: by date, then as they come.
            let tasks = try db.tasks.openWithLabel(labelId).stableSorted { a, b in
                ((a.dueDate == nil ? 1 : 0), a.dueDate ?? "", a.order) < ((b.dueDate == nil ? 1 : 0), b.dueDate ?? "", b.order)
            }
            return ListState(
                today: today, project: nil, label: try db.labels.get(labelId),
                groups: [SectionGroup(section: nil, rows: tasks.map { TreeRow(row: lookups.row($0), task: $0, depth: 0) })],
                archivedSections: [], board: false, lookups: lookups, allProjects: allProjects
            )
        }
        let id = projectId ?? ""
        let tasks = try db.tasks.openInProject(id)
        let sections = try db.sections.inProject(id)
        let open = sections.filter { !$0.isArchived }
        let known = Set(open.map(\.id))
        let archived = Set(sections.filter(\.isArchived).map(\.id))
        // Tasks in an archived section hide with it; those in a section the phone doesn't know go to the top.
        let visibleTasks = tasks.filter { !archived.contains($0.sectionId ?? "") }
        let groups = [SectionGroup(section: nil, rows: tree(visibleTasks.filter { $0.sectionId == nil || !known.contains($0.sectionId!) }))] +
            open.map { section in SectionGroup(section: section, rows: tree(visibleTasks.filter { $0.sectionId == section.id })) }
        return ListState(
            today: today, project: try db.projects.get(id), label: nil, groups: groups,
            archivedSections: sections.filter(\.isArchived), board: board.contains(id), lookups: lookups, allProjects: allProjects
        )
    }
}

/** Where a dragged top-level task lands: its section, the top-level task just above it there, and its new order key. */
public struct Placement: Equatable, Sendable {
    public var sectionId: String?
    public var after: String?
    public var order: String
}

/// Where [taskId] lands among [groups] laid out in order, as it is now drawn.
public func placement(in groups: [SectionGroup], taskId: String) -> Placement? {
    for group in groups {
        let roots = group.rows.filter { $0.depth == 0 }
        guard let index = roots.firstIndex(where: { $0.task.id == taskId }) else { continue }
        let before = index > 0 ? roots[index - 1].task : nil
        let next = index + 1 < roots.count ? roots[index + 1].task : nil
        return Placement(sectionId: group.section?.id, after: before?.id, order: keyBetween(before?.order, next?.order))
    }
    return nil
}

// MARK: Today and the views

/// Lightweight project and label names for quick-add parsing in memory-constrained extensions.
public struct QuickAddLookups: Sendable {
    public var projectNames: [String]
    public var labelNames: [String]

    public static func fetch(_ db: Database) throws -> QuickAddLookups {
        let projects = try db.projects.all().filter { !$0.isArchived && $0.deletedAt == nil }.map(\.name)
        let labels = try db.labels.all().map(\.name)
        return QuickAddLookups(projectNames: projects, labelNames: labels)
    }
}

/// Bounded Today rows and total count for WidgetKit, avoiding queue/conflict/subtask/label queries.
public struct WidgetTodayState: Sendable {
    public var rows: [TaskRow]
    public var open: Int

    public static func fetch(_ db: Database, today: LocalDate, limit: Int) throws -> WidgetTodayState {
        let groups = groupToday(try db.tasks.dueBy(today.iso), today: today)
        let combined = groups.overdue + groups.today
        let slice = Array(combined.prefix(max(0, limit)))
        let empty = Queue(changes: [], conflicts: [])
        let lookups = RowLookups(projects: [], labels: [], subtasks: [], queue: empty)
        return WidgetTodayState(rows: slice.map(lookups.row), open: combined.count)
    }
}

public struct TodayState: Sendable {
    public var today: LocalDate
    public var overdue: [TaskRow]
    public var dueToday: [TaskRow]
    public var lookups: RowLookups
    /** Changes the server rejected, waiting for Retry or Discard. */
    public var failed: [PendingChange]
    /** Tasks changed here and elsewhere, waiting for the user to keep one side. */
    public var conflicts: [ConflictItem]

    /// [keep] holds tasks completed in this visit that stay in place, struck through (Compact).
    public static func fetch(_ db: Database, today: LocalDate, kept: [String: TaskEntity] = [:]) throws -> TodayState {
        let lookups = try RowLookups.fetch(db)
        let open = try db.tasks.dueBy(today.iso).filter { kept[$0.id] == nil }
        let rows = open + kept.values.map { task in task.with { $0.isCompleted = true } }
        let groups = groupToday(rows, today: today, keep: Set(kept.keys))
        let conflicts = try db.conflicts.all()
        let conflicted = try db.tasks.byIds(conflicts.map(\.taskId))
        return TodayState(
            today: today, overdue: groups.overdue.map(lookups.row), dueToday: groups.today.map(lookups.row), lookups: lookups,
            failed: try db.changes.all().filter { $0.failure != nil },
            conflicts: conflicts.map { conflict in ConflictItem(conflict: conflict, task: conflicted.first { $0.id == conflict.taskId }) }
        )
    }
}

public struct DayGroup: Hashable, Sendable, Identifiable {
    public var date: LocalDate
    public var rows: [TaskRow]
    public var id: LocalDate { date }
}

public struct UpcomingState: Sendable {
    public var today: LocalDate
    /** Open tasks from today on, by date, as on the web: each repeating task once, on its next date. */
    public var days: [DayGroup]
    /** Tasks on each date of the month grid, with repeats on every date they fall on. */
    public var counts: [LocalDate: Int]
    /** The selected date's tasks, repeats included. */
    public var selectedRows: [TaskRow]

    public static func fetch(_ db: Database, today: LocalDate, month: YearMonth, weekStart: DayOfWeek, selected: LocalDate) throws -> UpcomingState {
        let lookups = try RowLookups.fetch(db)
        let start = monthGridStart(month, weekStart: weekStart)
        let end = start.plusDays(41)
        let upcoming = try db.tasks.upcoming(from: today.iso)
        let occurrences = calendarOccurrences(try db.tasks.scheduledBy(end.iso), start: start.iso, end: end.iso)
        var days: [DayGroup] = []
        for task in upcoming {
            guard let date = task.dueDate.flatMap(LocalDate.init(iso:)) else { continue }
            if days.last?.date == date { days[days.count - 1].rows.append(lookups.row(task)) } else { days.append(DayGroup(date: date, rows: [lookups.row(task)])) }
        }
        var counts: [LocalDate: Int] = [:]
        for occurrence in occurrences { if let date = LocalDate(iso: occurrence.date) { counts[date, default: 0] += 1 } }
        return UpcomingState(
            today: today, days: days, counts: counts,
            // A repeat shows on the day picked, as a preview of the same task.
            selectedRows: occurrences.filter { $0.date == selected.iso }.map { occurrence in
                var row = lookups.row(occurrence.task)
                row.due = selected
                return row
            }
        )
    }
}

public struct SearchState: Sendable {
    public var projects: [ProjectItem]
    public var labels: [LabelEntity]
    public var open: [TaskRow]
    public var done: [TaskRow]

    public static let empty = SearchState(projects: [], labels: [], open: [], done: [])

    public static func fetch(_ db: Database, query: String) throws -> SearchState {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return .empty }
        let lookups = try RowLookups.fetch(db)
        let tasks = try db.tasks.search(q)
        return SearchState(
            projects: lookups.projects.filter { $0.name.localizedCaseInsensitiveContains(q) },
            labels: lookups.labels.filter { $0.name.localizedCaseInsensitiveContains(q) },
            open: tasks.filter { !$0.isCompleted }.map(lookups.row),
            done: tasks.filter(\.isCompleted).map(lookups.row)
        )
    }
}

/** The last completions, by the day they were completed in the account's time zone. */
public func fetchCompleted(_ db: Database, today: LocalDate, zone: TimeZone) throws -> [DayGroup] {
    let lookups = try RowLookups.fetch(db)
    var days: [DayGroup] = []
    for task in try db.tasks.completed() {
        let day = task.completedAt.flatMap(parseInstant).map { LocalDate.today(in: zone, now: $0) } ?? today
        if days.last?.date == day { days[days.count - 1].rows.append(lookups.row(task)) } else { days.append(DayGroup(date: day, rows: [lookups.row(task)])) }
    }
    return days
}

/** A task in Trash, with the name of its project. */
public struct TrashedTask: Hashable, Sendable, Identifiable {
    public var task: TaskEntity
    public var project: String?
    public var id: String { task.id }
}

public struct TrashState: Sendable {
    public var projects: [ProjectEntity]
    public var tasks: [TrashedTask]

    public static func fetch(_ db: Database) throws -> TrashState {
        let names = Dictionary(try db.projects.all().map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        return TrashState(projects: try db.projects.trash(), tasks: try db.tasks.trash().map { TrashedTask(task: $0, project: names[$0.projectId]) })
    }
}

/** One task, for whichever details presentation the layout uses. */
public struct TaskDetail: Sendable {
    public var task: TaskEntity
    public var row: TaskRow
    /** Every open section, for the task's own and for moving it. */
    public var sections: [SectionEntity]
    public var subtasks: [TaskRow]
    public var labels: [LabelEntity]
    /** The first change the server rejected, which the details lead with. */
    public var failure: PendingChange?
    /** Changed here and elsewhere: the details lead with both versions. */
    public var conflict: Conflict?
    public var projects: [ProjectItem]
    /** Oldest first, as on the web. */
    public var comments: [CommentEntity]
    public var reminders: [ReminderEntity]

    public static func fetch(_ db: Database, taskId: String) throws -> TaskDetail? {
        guard let task = try db.tasks.get(taskId) else { return nil }
        let lookups = try RowLookups.fetch(db)
        let changes = try db.changes.all()
        return TaskDetail(
            task: task, row: lookups.row(task), sections: try db.sections.open(),
            subtasks: try db.tasks.children(taskId).stableSorted(by: { $0.order < $1.order }).map(lookups.row),
            labels: lookups.labels, failure: changes.first { $0.taskId == taskId && $0.failure != nil },
            conflict: try db.conflicts.all().first { $0.taskId == taskId }, projects: lookups.projects,
            comments: try db.comments.forTask(taskId), reminders: try db.reminders.forTask(taskId)
        )
    }
}

// MARK: Reminders

public struct ReminderChoice: Equatable, Sendable {
    public var label: String
    public var at: Int64
}

/// The quick choices for a task's reminder: at its time or a little before when it has one, the
/// morning of its day when it has only a date. Times already past or already set are left out.
public func reminderChoices(dueDate: String?, dueTime: String?, zone: TimeZone, now: Int64, existing: Set<Int64>, timeText: (String) -> String) -> [ReminderChoice] {
    guard let date = dueDate, LocalDate(iso: date) != nil else { return [] }
    func at(_ time: String) -> Int64? { localTimeToMillis("\(date)T\(time)", zone: zone) }
    let choices: [ReminderChoice]
    if let time = dueTime, let due = at(time) {
        choices = [
            ReminderChoice(label: "At the time of the task", at: due),
            ReminderChoice(label: "10 minutes before", at: due - 10 * 60_000),
            ReminderChoice(label: "30 minutes before", at: due - 30 * 60_000),
            ReminderChoice(label: "1 hour before", at: due - 60 * 60_000),
        ]
    } else if let morning = at("09:00") {
        choices = [ReminderChoice(label: "On the day, at \(timeText("09:00"))", at: morning)]
    } else {
        choices = []
    }
    return choices.filter { $0.at > now && !existing.contains($0.at) }
}
