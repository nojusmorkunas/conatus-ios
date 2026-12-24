import Foundation

// The three-way merge behind silent sync, as Android's Merge.kt. Each queued change remembers the
// values it replaced (its base). When the server's version arrives, a field the server left at the
// base takes the phone's value; a field both sides changed to different values is a conflict for
// the user.

public enum TaskFieldError: Error { case unknown(String) }

public extension TaskEntity {
    /// A task field by its name in the API, as JSON. Labels and blockers compare as sets.
    func field(_ name: String) -> JSON {
        switch name {
        case "content": .string(content)
        case "description": .string(description)
        case "priority": .int(priority)
        case "dueDate": JSON(dueDate)
        case "dueTime": JSON(dueTime)
        case "deadlineDate": JSON(deadlineDate)
        case "durationMinutes": JSON(durationMinutes)
        case "recurrence": JSON(recurrence)
        case "recurrenceEndDate": JSON(recurrenceEndDate)
        case "blockedBy": .array(blockedBy.sorted().map(JSON.string))
        case "labelIds": .array(labelIds.sorted().map(JSON.string))
        case "completed": .bool(isCompleted)
        case "projectId": .string(projectId)
        case "sectionId": JSON(sectionId)
        case "parentId": JSON(parentId)
        default: preconditionFailure("Unknown task field \(name)")
        }
    }

    func withField(_ name: String, _ value: JSON) -> TaskEntity {
        let text = value.stringValue
        var task = self
        switch name {
        case "content": task.content = text ?? content
        case "description": task.description = text ?? ""
        case "priority": task.priority = value.intValue ?? priority
        case "dueDate": task.dueDate = text
        case "dueTime": task.dueTime = text
        case "deadlineDate": task.deadlineDate = text
        case "durationMinutes": task.durationMinutes = value.intValue
        case "recurrence": task.recurrence = text
        case "recurrenceEndDate": task.recurrenceEndDate = text
        case "blockedBy": task.blockedBy = value.arrayValue?.compactMap(\.stringValue) ?? blockedBy
        case "labelIds": task.labelIds = value.arrayValue?.compactMap(\.stringValue) ?? labelIds
        case "completed":
            let done = value.boolValue ?? isCompleted
            task.isCompleted = done
            task.completedAt = done ? (completedAt ?? nowInstant()) : nil
        case "projectId": task.projectId = text ?? projectId
        case "sectionId": task.sectionId = text
        case "parentId": task.parentId = text
        default: break
        }
        return task
    }

    /// The current values of [fields], as the base of a change about to be made.
    func baseFor<S: Sequence>(_ fields: S) -> JSONObject where S.Element == String {
        JSONObject(fields.map { ($0, field($0)) })
    }

    func withFields(_ values: JSONObject) -> TaskEntity {
        values.reduce(self) { task, entry in task.withField(entry.key, entry.value) }
    }
}

/// The server's version with the phone's queued changes on top, and what both sides changed differently.
public struct Merged: Equatable, Sendable {
    public var task: TaskEntity
    public var conflicts: JSONObject
}

public func merge(local: TaskEntity, theirs: TaskEntity, queued: [PendingChange]) -> Merged {
    // A field changed twice on the phone is compared against what it was before the first change.
    var bases = JSONObject()
    // The dates a repeating task passes through as its queued completions reach the server one by one.
    var occurrences: Set<String> = []
    for change in queued.sorted(by: { $0.seq < $1.seq }) {
        let base = JSONObject.parse(change.base)
        for entry in base where !bases.contains(entry.key) { bases[entry.key] = entry.value }
        if !occurrences.isEmpty, let date = base["dueDate"]?.stringValue { occurrences.insert(date) }
        if change.kind == .complete, let date = JSONObject.parse(change.body)["occurrence"]?.stringValue { occurrences.insert(date) }
    }
    var conflicts = JSONObject()
    var task = theirs
    for (name, base) in bases {
        let ours = local.field(name)
        let other = theirs.field(name)
        let passing = name == "dueDate" && other.stringValue.map(occurrences.contains) == true
        if other != base && other != ours && !passing { conflicts[name] = other }
        // The phone's value stays on screen, conflicting or not, until the user decides.
        task = task.withField(name, ours)
    }
    if bases.contains("dueDate") || bases.contains("recurrence") { task.recurrenceDay = local.recurrenceDay }
    // A task moved here keeps its new place among its siblings until the move has gone out.
    if bases.contains("sectionId") || bases.contains("parentId") || bases.contains("projectId") { task.order = local.order }
    return Merged(task: task, conflicts: conflicts)
}
