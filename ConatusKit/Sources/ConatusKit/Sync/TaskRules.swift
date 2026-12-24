import Foundation

// A port of Android's TaskRules.kt, itself a port of the server's lib/task-rules.ts and
// lib/dependencies.ts: what else changes when a task does, so the phone's copy ends up as the
// server leaves it. Nothing here touches the database.

private func time(_ instant: String?) -> Int64? { instant.map(instantToMillis) }

/// The tasks of [tasks] under [id], however deep.
public func subtree(_ tasks: [TaskEntity], of id: String) -> [TaskEntity] {
    let children = Dictionary(grouping: tasks.filter { $0.parentId != nil }, by: { $0.parentId! })
    var seen: Set<String> = [id]
    var out: [TaskEntity] = []
    var level = [id]
    while !level.isEmpty {
        let next = level.flatMap { children[$0] ?? [] }.filter { seen.insert($0.id).inserted }
        out += next
        level = next.map(\.id)
    }
    return out
}

/// The sub-tasks that change with [task]. Completing it completes the open ones. Reopening it
/// reopens those completed with it, at the same moment. A [repeating] task moving on to its next
/// date reopens every completed one, so its checklist starts over. Tasks in Trash stay as they are.
public func cascaded(_ tasks: [TaskEntity], with task: TaskEntity, completing: Bool, repeating: Bool = false) -> [TaskEntity] {
    subtree(tasks, of: task.id).filter {
        $0.deletedAt == nil && $0.isCompleted != completing &&
            (completing || repeating || (task.completedAt != nil && time($0.completedAt) == time(task.completedAt)))
    }
}

/// The completed parents above [task], which reopening it reopens too.
public func completedAncestors(_ tasks: [TaskEntity], of task: TaskEntity) -> [TaskEntity] {
    let byId = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    var seen: Set<String> = [task.id]
    var out: [TaskEntity] = []
    var next = task.parentId.flatMap { byId[$0] }
    while let parent = next, seen.insert(parent.id).inserted {
        if parent.isCompleted && parent.deletedAt == nil { out.append(parent) }
        next = parent.parentId.flatMap { byId[$0] }
    }
    return out
}

/// The top ones of [tasks]: those with none of the others above them in [all].
public func roots(_ all: [TaskEntity], _ tasks: [TaskEntity]) -> [TaskEntity] {
    let under = Set(tasks.flatMap { subtree(all, of: $0.id).map(\.id) })
    return tasks.filter { !under.contains($0.id) }
}

/// The moment a task and the sub-tasks in [tree] go to Trash, later than any that are there already, so they come back apart.
public func deletionTime(_ tree: [TaskEntity]) -> String {
    instantString(millis: max(nowMillis(), (tree.compactMap { time($0.deletedAt) }.max() ?? 0) + 1))
}

/// The sub-tasks that went to Trash with [task], which come back with it.
public func deletedTogether(_ tasks: [TaskEntity], with task: TaskEntity) -> [TaskEntity] {
    guard let deleted = time(task.deletedAt) else { return [] }
    return subtree(tasks.filter { time($0.deletedAt) == deleted }, of: task.id)
}

/// [edited] with what the server clears after a change of schedule: without a date there's no time or repeat, and without a repeat no end.
public func clearedWithSchedule(_ edited: TaskEntity) -> TaskEntity {
    edited.with {
        if $0.dueDate == nil {
            $0.dueTime = nil
            $0.recurrence = nil
        }
        if $0.recurrence == nil { $0.recurrenceEndDate = nil }
    }
}

// MARK: Waiting for other tasks

/// The open tasks [task] waits for. One this person can't see, or in Trash, holds nothing back.
public func openBlockers(of task: TaskEntity, in tasks: [String: TaskEntity]) -> [TaskEntity] {
    task.blockedBy.compactMap { tasks[$0] }.filter { !$0.isCompleted && $0.deletedAt == nil }
}

/// Whether everything [task] waited for is done, so it can start now.
public func isUnblocked(_ task: TaskEntity, in tasks: [String: TaskEntity]) -> Bool {
    task.blockedBy.contains { tasks[$0]?.isCompleted == true } && openBlockers(of: task, in: tasks).isEmpty
}

/// Every task that waits for [id], directly or through others, and [id] itself: none of them can hold it back.
public func dependents(of id: String, in tasks: [TaskEntity]) -> Set<String> {
    var waiting: [String: [String]] = [:]
    for task in tasks { for blocker in task.blockedBy { waiting[blocker, default: []].append(task.id) } }
    var found: Set<String> = [id]
    var level = [id]
    while !level.isEmpty { level = level.flatMap { waiting[$0] ?? [] }.filter { found.insert($0).inserted } }
    return found
}

/// How many tasks the "Blocked by" search shows at once.
private let shownBlockers = 8

/// The tasks [task] can wait for, out of the [open] ones: those matching [query], its own project's
/// first. Left out are the ones it waits for already and those that wait for it, among [all].
public func blockerOptions(for task: TaskEntity, open: [TaskEntity], all: [TaskEntity], query: String) -> [TaskEntity] {
    let unusable = dependents(of: task.id, in: all).union(task.blockedBy)
    let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
    let options = open.filter { other in !unusable.contains(other.id) && words.allSatisfy { other.content.localizedCaseInsensitiveContains($0) } }
    return Array((options.filter { $0.projectId == task.projectId } + options.filter { $0.projectId != task.projectId }).prefix(shownBlockers))
}
