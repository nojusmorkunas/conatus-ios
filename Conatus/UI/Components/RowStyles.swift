import ConatusKit
import SwiftUI

/// How the layout on screen draws a task row and what tapping it does.
enum RowStyle {
    /// Comfortable: roomy rows, the project on the right, details in a sheet.
    case comfortable
    /// Compact: one line per task, the date down the right edge, details opening in place.
    case compact
    /// Web: rows like the web app's, the project in the details line, a menu button, details on a page.
    case web
}

extension EnvironmentValues {
    @Entry var rowStyle: RowStyle = .comfortable
}

/// The one task whose details are open in place, in Compact. Opening another closes it.
@MainActor @Observable
final class InlineDetails {
    var expanded: String?

    func toggle(_ id: String) {
        let next = expanded == id ? nil : id
        if UIAccessibility.isReduceMotionEnabled { expanded = next } else { withAnimation(.snappy) { expanded = next } }
    }
}

/// Compact's row: one line, the date and repeat down the right edge in tabular figures.
struct CompactRowView: View {
    let row: TaskRow
    let today: LocalDate
    var depth = 0
    var selected = false
    /// Nil for a task the user can only look at.
    var onToggle: ((Bool) -> Void)?

    @Environment(\.datePrefs) private var datePrefs

    var body: some View {
        HStack(spacing: 0) {
            TaskCheckbox(priority: row.priority, checked: row.done, title: row.title, onToggle: onToggle)
                .padding(.leading, CGFloat(depth) * 22)
            Text(row.title)
                .textStyle(.bodyMedium)
                .foregroundStyle(row.done ? Palette.muted : Palette.onSurface)
                .strikethrough(row.done, color: Palette.muted)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 6) {
                if row.sync != .synced { Image(systemName: "exclamationmark.circle").foregroundStyle(Palette.error) }
                if row.blocked != nil { Image(systemName: "hourglass").foregroundStyle(Palette.muted) }
                if row.subtasksTotal > 0 {
                    Label("\(row.subtasksDone)/\(row.subtasksTotal)", systemImage: "checklist")
                        .labelStyle(.titleAndIcon)
                        .foregroundStyle(Palette.muted)
                }
                if let due = row.due {
                    let color = DueText.color(due, today: today)
                    if row.recurring { Image(systemName: "repeat").foregroundStyle(color) }
                    Text(compactDue(due)).foregroundStyle(color)
                }
            }
            .font(.conatus(.labelSmall))
            .monospacedDigit()
            .padding(.leading, 8)
            if selected {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.primary).padding(.leading, 8)
            }
        }
        .padding(.trailing, 16)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(DueText.spoken(row, today: today, format: datePrefs.format))
    }

    /// Today's tasks show just their time; others their short date and time.
    private func compactDue(_ due: LocalDate) -> String {
        let time = row.time.map { timeLabel($0, use24Hour: DueText.use24Hour) }
        if due == today, let time { return time }
        return [shortDueLabel(due, today: today, format: datePrefs.format), time].compactMap { $0 }.joined(separator: " ")
    }
}

/// The Web row: the web app's row, with the project at the end of the details line and a menu.
struct WebRowView: View {
    let row: TaskRow
    let today: LocalDate
    var showProject = true
    var depth = 0
    var selected = false
    /// Nil for a task the user can only look at.
    var onToggle: ((Bool) -> Void)?
    var menu: () -> AnyView

    @Environment(\.datePrefs) private var datePrefs

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            TaskCheckbox(priority: row.priority, checked: row.done, title: row.title, onToggle: onToggle)
                .padding(.leading, CGFloat(depth) * 24)
            VStack(alignment: .leading, spacing: 0) {
                Text(row.title)
                    .textStyle(.bodyLarge)
                    .foregroundStyle(row.done ? Palette.muted : Palette.onSurface)
                    .strikethrough(row.done, color: Palette.muted)
                    .lineLimit(2)
                if !row.description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(row.description).textStyle(.bodySmall).foregroundStyle(Palette.muted).lineLimit(1).padding(.top, 1)
                }
                TaskMeta(row: row, today: today, showProject: showProject)
            }
            .padding(.top, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(DueText.spoken(row, today: today, format: datePrefs.format))
            if selected {
                Image(systemName: "checkmark.circle.fill").font(.icon(20)).foregroundStyle(Palette.primary).padding(.top, 12)
            } else {
                menu().padding(.top, 2)
            }
        }
        .padding(.trailing, 8)
        .padding(.bottom, 8)
        .frame(minHeight: 56, alignment: .top)
        .contentShape(Rectangle())
    }
}

/// Compact's details, opened in place under the row: the description, each property as a label
/// and value that opens its editor, sub-tasks, and the actions. For someone who can't edit the task,
/// what's set, to read.
struct InlineTaskDetails: View {
    let taskId: String
    var keepCompleted = false

    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(InlineDetails.self) private var inline
    @State private var detail: TaskDetail?
    @State private var editor: TaskEditor?
    @State private var addingSubtask = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let detail {
                let row = detail.row
                let task = detail.task
                let today = model.today
                let sections = detail.sections.filter { $0.projectId == task.projectId }
                if !row.description.isEmpty {
                    Text(linkified(row.description)).textStyle(.bodySmall).foregroundStyle(Palette.onSurfaceVariant).tint(Palette.primary)
                }
                VStack(alignment: .leading, spacing: 0) {
                    let format = model.datePrefs.format
                    let date = { (value: LocalDate?) in value.map { dueLabel($0, today: today, format: format) } }
                    field("Date", date(row.due), "No date", row, .date, color: row.due.map { DueText.color($0, today: today) })
                    field("Time", row.time.map { timeLabel($0, use24Hour: DueText.use24Hour) }, "No time", row, .time)
                    field("Repeats", task.recurrence.map(repeatLabel), "Doesn't repeat", row, .repeats)
                    // An end is only something a repeat has.
                    if task.recurrence != nil {
                        field("Ends", date(task.recurrenceEndDate.flatMap(LocalDate.init(iso:))), "No end date", row, .end)
                    }
                    field("Deadline", row.deadline.map { deadlineLabel($0, today: today, format: format) }, "No deadline", row, .deadline)
                    if row.canEdit {
                        Menu {
                            ForEach([15, 30, 45, 60, 90, 120, 180], id: \.self) { minutes in
                                Button(durationLabel(minutes)) { TaskActions(model).edit(taskId, TaskEdit(durationMinutes: .init(minutes))) }
                            }
                            Button("No duration") { TaskActions(model).edit(taskId, TaskEdit(durationMinutes: .init(nil))) }
                        } label: {
                            fieldRow("Duration", row.minutes.map(durationLabel) ?? "No duration")
                        }
                        .buttonStyle(.plain)
                    } else if let minutes = row.minutes {
                        fieldRow("Duration", durationLabel(minutes))
                    }
                    let priority = fieldRow("Priority", "Priority \(row.priority)", color: row.priority < 4 ? Palette.priority(row.priority) : nil)
                    if row.canEdit {
                        Menu {
                            Picker("Priority", selection: Binding(get: { row.priority }, set: { TaskActions(model).edit(taskId, TaskEdit(priority: $0)) })) {
                                ForEach(1...4, id: \.self) { PriorityLabel(priority: $0).tag($0) }
                            }
                        } label: { priority }
                        .buttonStyle(.plain)
                    } else {
                        priority
                    }
                    field("Labels", row.labels.isEmpty ? nil : row.labels.map(\.name).joined(separator: ", "), "No labels", row, .labels)
                    field("Project", row.project?.name ?? "", "", row, .move)
                    if !sections.isEmpty {
                        field("Section", sections.first { $0.id == task.sectionId }?.name, "No section", row, .move)
                    }
                    let blockers = detail.openBlockers
                    field("Blocked by", blockers.isEmpty ? nil : taskNames(blockers), "Nothing", row, .blockers)
                    if !detail.blocks.isEmpty { fieldRow("Blocks", taskNames(detail.blocks)) }
                    // Reminders are everyone's own, whatever they may do in the project.
                    Button { editor = .reminders } label: {
                        fieldRow("Reminders", remindersSummary(detail.reminders, format: format, hasTime: task.dueTime != nil) ?? "No reminders")
                    }
                    .buttonStyle(.plain)
                }
                ForEach(detail.subtasks) { sub in
                    HStack(spacing: 0) {
                        TaskCheckbox(priority: sub.priority, checked: sub.done, title: sub.title, onToggle: sub.canEdit ? { on in
                            if on { TaskActions(model).complete(sub.id) } else { TaskActions(model).reopen(sub.id) }
                        } : nil)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(sub.title).textStyle(.bodySmall).foregroundStyle(sub.done ? Palette.muted : Palette.onSurface)
                            TaskMeta(row: sub, today: today)
                        }
                    }
                }
                HStack(spacing: 8) {
                    if row.canEdit {
                        small(row.done ? "Reopen" : "Complete", symbol: row.done ? "arrow.uturn.backward" : "checkmark") {
                            if row.done { TaskActions(model).reopen(taskId) } else { TaskActions(model).complete(taskId, keep: keepCompleted); inline.expanded = nil }
                        }
                        small("Reschedule", symbol: "calendar") { router.open(.reschedule([taskId])) }
                        small("Move", symbol: "folder") { editor = .move }
                        if task.parentId == nil {
                            small("Add sub-task", symbol: "plus") { addingSubtask = true }
                        }
                    }
                    small("Details", symbol: "arrow.up.left.and.arrow.down.right") { router.open(.task(taskId)) }
                    if row.canEdit {
                        small("Delete", symbol: "trash", tint: Palette.error) {
                            TaskActions(model).delete(taskId)
                            inline.expanded = nil
                        }
                    }
                }
                .padding(.top, 4)
            }
        }
        .padding(.leading, 48)
        .padding(.trailing, 16)
        .padding(.bottom, 12)
        .observing(model.db, id: taskId, { [taskId] db in try TaskDetail.fetch(db, taskId: taskId) }) { detail = $0 }
        .sheet(item: $editor) { editor in
            if let detail { TaskEditorSheet(editor: editor, detail: detail) }
        }
        .sheet(isPresented: $addingSubtask) {
            if let task = detail?.task {
                QuickAddSheet(target: QuickAddTarget(projectId: task.projectId, sectionId: task.sectionId, parentId: task.id))
            }
        }
    }

    /// A property's [value], or what it says without one. Who can't edit the task only sees what's set.
    @ViewBuilder private func field(_ label: String, _ value: String?, _ none: String, _ row: TaskRow, _ editor: TaskEditor, color: Color? = nil) -> some View {
        if row.canEdit {
            Button { self.editor = editor } label: { fieldRow(label, value ?? none, color: color) }.buttonStyle(.plain)
        } else if let value {
            fieldRow(label, value, color: color)
        }
    }

    private func fieldRow(_ label: String, _ value: String, color: Color? = nil) -> some View {
        HStack {
            Text(label).textStyle(.labelMedium).foregroundStyle(Palette.onSurfaceVariant).frame(width: 84, alignment: .leading)
            Text(value).textStyle(.bodySmall).foregroundStyle(color ?? Palette.onSurface).lineLimit(1)
            Spacer()
        }
        .frame(minHeight: 30)
        .contentShape(Rectangle())
    }

    private func small(_ title: String, symbol: String, tint: Color = Palette.onSurface, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.icon(14))
                .foregroundStyle(tint)
                .frame(width: 44, height: 34)
                .overlay(RoundedRectangle(cornerRadius: Radius.small, style: .continuous).strokeBorder(Palette.outlineVariant))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}
