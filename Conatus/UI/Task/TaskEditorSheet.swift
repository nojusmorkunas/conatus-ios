import ConatusKit
import SwiftUI

/// The sheet one property chip opens, for any layout's details.
struct TaskEditorSheet: View {
    let editor: TaskEditor
    let detail: TaskDetail
    @Environment(AppModel.self) private var model

    private var id: String { detail.task.id }
    private func edit(_ edit: TaskEdit) { TaskActions(model).edit(id, edit) }

    var body: some View {
        let task = detail.task
        let today = model.today
        // A time or a repeat needs a date; when there's none, today is the natural one.
        let dateIfMissing: TaskEdit.Field<String>? = task.dueDate == nil ? .init(today.iso) : nil
        switch editor {
        case .date:
            DateEditor(title: "Date", initial: task.dueDate, clearTitle: "No date") { date in
                edit(date.map { TaskEdit(dueDate: .init($0.iso)) } ?? .noDate)
            }
        case .deadline:
            DateEditor(title: "Deadline", initial: task.deadlineDate, clearTitle: "No deadline") { date in
                edit(TaskEdit(deadlineDate: .init(date?.iso)))
            }
        case .time:
            TimeEditor(initial: task.dueTime) { time in
                edit(time == nil ? TaskEdit(dueTime: .init(nil)) : TaskEdit(dueDate: dateIfMissing, dueTime: .init(time)))
            }
        case .repeats:
            RepeatEditor(initial: task.recurrence, date: task.dueDate.flatMap(LocalDate.init(iso:)) ?? today) { rule in
                // Saved in the server's own wording; a repeat without a date starts on its first day.
                let start: TaskEdit.Field<String>? = rule != nil && task.dueDate == nil
                    ? .init((try? firstOccurrence(rule!, today: today.iso)) ?? today.iso) : nil
                edit(TaskEdit(dueDate: start, recurrence: .init(rule)))
            }
        case .end:
            DateEditor(title: "Ends", initial: task.recurrenceEndDate, clearTitle: "No end date") { date in
                edit(TaskEdit(recurrenceEndDate: .init(date?.iso)))
            }
        case .blockers:
            BlockersEditor(detail: detail)
        case .labels:
            LabelsEditor(labels: detail.labels, selected: Set(task.labelIds)) { ids in
                // In the account's order, then any label just made in the picker, which the details don't know yet.
                let known = detail.labels.map(\.id).filter(ids.contains)
                TaskActions(model).setLabels(id, known + ids.subtracting(known).sorted())
            }
        case .move:
            MoveSheet(ids: [id])
        case .reminders:
            RemindersEditor(task: task, reminders: detail.reminders)
        }
    }
}
