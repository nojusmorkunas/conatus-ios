import ConatusKit
import SwiftUI
import UIKit

/// What any screen can do to tasks, with the undo toast and haptics, as Android's TodayViewModel
/// actions and UndoSnackbars. Every write goes through the container's writes.
@MainActor
struct TaskActions {
    let model: AppModel
    private var container: AppContainer { model.container }
    private var db: ConatusDatabase { container.db }

    init(_ model: AppModel) { self.model = model }

    private func task(_ id: String) async -> TaskEntity? { try? await db.read { try $0.tasks.get(id) } }

    func complete(_ id: String, keep: Bool = false) {
        Task {
            guard let task = await task(id), !task.isCompleted else { return }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            guard let completion = try? await container.writes.complete(task) else { return }
            let moved = completion.before.recurrence != nil && completion.cascaded.isEmpty && completion.before.dueDate != nil
            if keep && !moved { model.keptToday[task.id] = task }
            completed(completion)
        }
    }

    /// The toast after a completion made elsewhere (details, a sub-task).
    func completed(_ completion: Completion) {
        let title = completion.before.content
        let moved = completion.before.recurrence != nil && completion.cascaded.isEmpty && completion.before.dueDate != nil
        model.undo.show(moved ? "“\(title)” moved to its next date" : "Completed “\(title)”", actionTitle: "Undo") {
            model.keptToday.removeValue(forKey: completion.before.id)
            Task {
                try? await container.writes.undo(completion)
                await container.reminders.reschedule()
            }
        }
    }

    func reopen(_ id: String) {
        model.keptToday.removeValue(forKey: id)
        Task {
            guard let task = await task(id) else { return }
            try? await container.writes.reopen(task)
            await container.reminders.reschedule()
        }
    }

    func delete(_ id: String) {
        Task {
            guard let task = await task(id), let deletion = try? await container.writes.delete(task) else { return }
            model.undo.show("Moved to Trash", actionTitle: "Undo") {
                Task {
                    try? await container.writes.undo(deletion)
                    await container.reminders.reschedule()
                }
            }
        }
    }

    func reschedule(_ ids: Set<String>, to date: LocalDate?) {
        update(ids, date.map { TaskEdit(dueDate: .init($0.iso)) } ?? .noDate)
    }

    func prioritize(_ ids: Set<String>, _ priority: Int) { update(ids, TaskEdit(priority: priority)) }

    func update(_ ids: Set<String>, _ edit: TaskEdit) {
        Task {
            for id in ids {
                if let task = await task(id) { try? await container.writes.update(task, edit) }
            }
            await container.reminders.reschedule()
        }
    }

    func edit(_ id: String, _ edit: TaskEdit) { update([id], edit) }

    func setLabels(_ id: String, _ labelIds: [String]) {
        Task {
            if let task = await task(id) { try? await container.writes.setLabels(task, labelIds) }
        }
    }

    // A parent's completion, delete or move takes its sub-tasks along, so those act on the parents alone.

    func move(_ ids: Set<String>, projectId: String, sectionId: String?) {
        Task {
            for task in await roots(ids) { try? await container.writes.move(task, projectId: projectId, sectionId: sectionId) }
        }
    }

    func completeAll(_ ids: Set<String>) {
        Task {
            var completions: [Completion] = []
            for task in await roots(ids) where !task.isCompleted {
                if let completion = try? await container.writes.complete(task) { completions.append(completion) }
            }
            guard !completions.isEmpty else { return }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            model.undo.show(completions.count == 1 ? "Completed 1 task" : "Completed \(completions.count) tasks", actionTitle: "Undo") {
                Task {
                    for completion in completions.reversed() { try? await container.writes.undo(completion) }
                    await container.reminders.reschedule()
                }
            }
        }
    }

    func deleteAll(_ ids: Set<String>) {
        Task {
            var deletions: [Deletion] = []
            for task in await roots(ids) {
                if let deletion = try? await container.writes.delete(task) { deletions.append(deletion) }
            }
            guard !deletions.isEmpty else { return }
            model.undo.show(deletions.count == 1 ? "Moved to Trash" : "Moved \(deletions.count) tasks to Trash", actionTitle: "Undo") {
                Task {
                    for deletion in deletions.reversed() { try? await container.writes.undo(deletion) }
                    await container.reminders.reschedule()
                }
            }
        }
    }

    /// The tasks in [ids], less any with a parent, or a parent's parent, among them.
    private func roots(_ ids: Set<String>) async -> [TaskEntity] {
        (try? await db.read { db in
            try ids.compactMap { try db.tasks.get($0) }.filter { task in
                var parent = task.parentId
                while let id = parent, !ids.contains(id) { parent = try db.tasks.get(id)?.parentId }
                return parent == nil
            }
        }) ?? []
    }

    /// Adds a task from quick add's text and what was tapped for it, saying where it went when that isn't the list on screen.
    func quickAdd(
        _ text: String, projectId: String? = nil, sectionId: String? = nil, parentId: String? = nil,
        picks: QuickAddPicks = QuickAddPicks(), announce: Bool = true
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        Task {
            guard let task = try? await container.writes.quickAdd(trimmed, projectId: projectId, sectionId: sectionId, parentId: parentId, picks: picks) else { return }
            if announce, projectId == nil, task.dueDate.flatMap(LocalDate.init(iso:)).map({ $0 > model.today }) ?? true {
                let project = try? await db.read { try $0.projects.get(task.projectId) }
                let datePart = task.dueDate.flatMap(LocalDate.init(iso:)).map { "for \(dueLabel($0, today: model.today, format: model.datePrefs.format))" }
                let projectPart = project.flatMap { $0.isInbox ? nil : "to \($0.name)" }
                let place: String = switch (projectPart, datePart) {
                case let (p?, d?): "\(p) \(d)"
                case let (nil, d?): d
                case let (p?, nil): p
                case (nil, nil): "to \(project?.name ?? "the Inbox")"
                }
                model.undo.show("Added “\(task.content)” \(place)", actionTitle: "Show") { model.link = .task(task.id) }
            }
            await container.reminders.reschedule()
        }
    }

    func retry(_ change: PendingChange) { Task { try? await container.retry(change) } }
    func discard(_ change: PendingChange) { Task { try? await container.discard(change) } }
    func keepMine(_ conflict: Conflict) { Task { try? await container.keepMine(conflict) } }
    func keepTheirs(_ conflict: Conflict) { Task { try? await container.keepTheirs(conflict) } }
}

extension EnvironmentValues {
    @Entry var taskActions: TaskActions? = nil
}
