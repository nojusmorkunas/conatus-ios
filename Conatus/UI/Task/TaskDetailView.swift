import ConatusKit
import SwiftUI

/// The editors a property chip opens.
enum TaskEditor: String, Identifiable {
    case date, time, deadline, repeats, labels, move, reminders
    var id: String { rawValue }
}

/// Task details: the title and description edited in place, a chip for every property, sub-tasks,
/// comments, and Delete, Reschedule and Complete at the bottom. Comfortable shows it in a sheet that
/// opens half-height; Web pushes it as a page.
struct TaskDetailView: View {
    let taskId: String
    var inSheet = true

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var id: String
    @State private var detail: TaskDetail?
    @State private var loaded = false
    @State private var title = ""
    @State private var description = ""
    @State private var editor: TaskEditor?
    @State private var newSubtask = ""
    @State private var confirmingDelete = false
    /// Tasks left by opening a sub-task, most recent last, to go back to.
    @State private var trail: [Visit] = []
    @State private var keyboardUp = false
    @FocusState private var focus: Field?

    private enum Field { case title, description, subtask }
    private struct Visit { let id: String; let title: String }

    init(taskId: String, inSheet: Bool = true) {
        self.taskId = taskId
        self.inSheet = inSheet
        _id = State(initialValue: taskId)
    }

    var body: some View {
        ScrollView {
            if let detail {
                content(detail)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .background(inSheet ? Palette.sheet : Palette.background)
        // A sheet opens half-height, so the actions stay in reach below the scrolling part, except when typing needs the room.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if inSheet, !keyboardUp, let detail { actions(detail.row).background(Palette.sheet) }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardUp = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardUp = false }
        .observing(model.db, id: id, { [id] db in try TaskDetail.fetch(db, taskId: id) }) { value in
            guard let value else {
                // The server just created it under its own id: follow it. Otherwise it's gone.
                if let renamed = model.container.outbox.renamedTo(id) {
                    id = renamed
                } else if loaded {
                    leave()
                } else {
                    // A link to something this iPhone doesn't have.
                    model.undo.show("This task isn't on this iPhone any more.")
                    dismiss()
                }
                return
            }
            // Text too long to save stays where it was typed, so it isn't lost.
            if focus != .title, tooLong(title, limit: MaxLength.title) == nil { title = value.task.content }
            if focus != .description, tooLong(description, limit: MaxLength.description) == nil { description = value.task.description }
            detail = value
            loaded = true
        }
        .task(id: id) { await model.container.sync.refreshNotes(taskId: id) }
        .sheet(item: $editor) { editor in
            if let detail { TaskEditorSheet(editor: editor, detail: detail) }
        }
        .confirmationDialog("Delete this task?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                TaskActions(model).delete(id)
                leave()
            }
        } message: {
            Text("It goes to Trash with its sub-tasks, where it can be restored.")
        }
        .onChange(of: focus) { old, _ in
            if old == .title { saveTitle() }
            if old == .description { saveDescription() }
        }
        .navigationTitle(inSheet ? "" : "Task")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private func content(_ detail: TaskDetail) -> some View {
        let row = detail.row
        let today = model.today
        VStack(alignment: .leading, spacing: 0) {
            if let change = detail.failure {
                FailureNotice(change: change).padding(16)
            }
            if let conflict = detail.conflict {
                ConflictNotice(conflict: conflict, task: detail.task, labels: detail.labels, today: today).padding(16)
            }
            VStack(alignment: .leading, spacing: 4) {
                if let previous = trail.last {
                    Button {
                        trail.removeLast()
                        id = previous.id
                    } label: {
                        Label(previous.title, systemImage: "chevron.backward")
                            .textStyle(.bodyMedium)
                            .foregroundStyle(Palette.onSurfaceVariant)
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Back to \(previous.title)")
                }
                HStack(alignment: .top, spacing: 0) {
                    TaskCheckbox(priority: row.priority, checked: row.done, title: row.title) { on in
                        if on { complete() } else { TaskActions(model).reopen(id) }
                    }
                    .padding(.leading, -12)
                    TextField("Task name", text: $title, axis: .vertical)
                        .textStyle(.titleLarge)
                        .foregroundStyle(Palette.onSurface)
                        .focused($focus, equals: .title)
                        .submitLabel(.done)
                        .onSubmit { focus = nil }
                        .onChange(of: title) { old, new in keepOnOneLine(old, new) }
                        .modifier(LinksOverField(text: title, editing: focus == .title, style: .titleLarge, color: Palette.onSurface) { focus = .title })
                        .padding(.top, 8)
                }
                LimitNotice(tooLong(title, limit: MaxLength.title))
                TextField("Add a description", text: $description, axis: .vertical)
                    .textStyle(.bodyMedium)
                    .foregroundStyle(Palette.muted)
                    .focused($focus, equals: .description)
                    .lineLimit(1...12)
                    .modifier(LinksOverField(text: description, editing: focus == .description, style: .bodyMedium, color: Palette.muted) { focus = .description })
                    .frame(minHeight: 36)
                LimitNotice(tooLong(description, limit: MaxLength.description))
            }
            .padding(.top, inSheet ? 20 : 8)
            .padding(.horizontal, 20)

            FlowLayout(spacing: 8, lineSpacing: 8) { chips(detail) }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)

            subtasks(detail)
                .padding(.horizontal, 16)

            CommentList(comments: detail.comments, me: model.userId, zone: model.zone, today: today, canComment: true) { text in
                Task { try? await model.container.notes.addComment(taskId: id, projectId: nil, content: text, userId: model.userId) }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)

            if !inSheet { actions(row) }
        }
    }

    private func actions(_ row: TaskRow) -> some View {
        HStack(spacing: 10) {
            Button("Delete") { confirmingDelete = true }
                .buttonStyle(.conatusOutlined(tint: Palette.error))
                .fixedSize()
            Button("Reschedule") { editor = .date }
                .buttonStyle(.conatusOutlined)
            Button {
                if row.done { TaskActions(model).reopen(id) } else { complete() }
            } label: {
                Label(row.done ? "Reopen" : "Complete", systemImage: row.done ? "arrow.uturn.backward" : "checkmark")
            }
            .buttonStyle(.conatusPrimary)
        }
        .padding(16)
    }

    // MARK: Properties

    @ViewBuilder private func chips(_ detail: TaskDetail) -> some View {
        let row = detail.row
        let task = detail.task
        let today = model.today
        let use24 = DueText.use24Hour
        DetailChip(symbol: "calendar", text: row.due.map { dueLabel($0, today: today) } ?? "Date", color: row.due.map { DueText.color($0, today: today) }) { editor = .date }
        DetailChip(symbol: "clock", text: row.time.map { timeLabel($0, use24Hour: use24) } ?? "Time") { editor = .time }
        DetailChip(symbol: "repeat", text: task.recurrence.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? "Repeats") { editor = .repeats }
        DetailChip(symbol: "flag", text: row.deadline.map { dueLabel($0, today: today) } ?? "Deadline") { editor = .deadline }
        Menu {
            ForEach([15, 30, 45, 60, 90, 120, 180], id: \.self) { minutes in
                Button(durationLabel(minutes)) { edit(TaskEdit(durationMinutes: .init(minutes))) }
            }
            Button("No duration") { edit(TaskEdit(durationMinutes: .init(nil))) }
        } label: {
            DetailChip(symbol: "timer", text: row.minutes.map(durationLabel) ?? "Duration")
        }
        Menu {
            ForEach(1...4, id: \.self) { priority in
                Button {
                    edit(TaskEdit(priority: priority))
                } label: {
                    if priority == row.priority { Label("Priority \(priority)", systemImage: "checkmark") } else { Text("Priority \(priority)") }
                }
            }
        } label: {
            DetailChip(symbol: "flag.fill", text: "Priority \(row.priority)", color: row.priority < 4 ? Palette.priority(row.priority) : nil)
        }
        DetailChip(symbol: "tag", text: row.labels.isEmpty ? "Labels" : row.labels.map(\.name).joined(separator: ", ")) { editor = .labels }
        if let project = row.project {
            DetailChip(symbol: projectSymbol(project.icon, inbox: project.isInbox), text: project.name) { editor = .move }
        }
        // Only worth a chip when the project has sections to choose from.
        let sections = detail.sections.filter { $0.projectId == task.projectId }
        if !sections.isEmpty {
            DetailChip(symbol: "text.alignleft", text: sections.first { $0.id == task.sectionId }?.name ?? "No section") { editor = .move }
        }
        DetailChip(symbol: "alarm", text: remindersText(detail.reminders)) { editor = .reminders }
    }

    private func remindersText(_ reminders: [ReminderEntity]) -> String {
        guard let first = reminders.min(by: { $0.remindAt < $1.remindAt }) else { return "Reminders" }
        // Reminders go by the phone's clock, whatever the account's time zone.
        let zone = TimeZone.current
        let label = momentLabel(first.remindAt, zone: zone, today: LocalDate.today(in: zone, now: Date()))
        return reminders.count == 1 ? label : "\(label) and \(reminders.count - 1) more"
    }

    // MARK: Sub-tasks

    @ViewBuilder private func subtasks(_ detail: TaskDetail) -> some View {
        let row = detail.row
        VStack(alignment: .leading, spacing: 0) {
            SectionHeading(title: "Sub-tasks", count: detail.subtasks.isEmpty ? nil : detail.subtasks.count)
            ForEach(detail.subtasks) { sub in
                HStack(spacing: 0) {
                    TaskCheckbox(priority: sub.priority, checked: sub.done, title: sub.title) { on in
                        if on { TaskActions(model).complete(sub.id) } else { TaskActions(model).reopen(sub.id) }
                    }
                    .padding(.leading, -12)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(sub.title).textStyle(.bodyLarge).foregroundStyle(sub.done ? Palette.muted : Palette.onSurface)
                        TaskMeta(row: sub, today: model.today)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    trail.append(Visit(id: id, title: row.title))
                    id = sub.id
                }
            }
            HStack(spacing: 10) {
                Image(systemName: "plus").foregroundStyle(Palette.onSurfaceVariant).frame(width: 20)
                TextField("Add sub-task", text: $newSubtask)
                    .textStyle(.bodyLarge)
                    .focused($focus, equals: .subtask)
                    .submitLabel(.done)
                    .onSubmit(addSubtask)
            }
            .frame(minHeight: 44)
            LimitNotice(subtaskProblem(detail))
        }
    }

    /// The title it would get: what quick add reads out of the text doesn't count.
    private func subtaskProblem(_ detail: TaskDetail) -> String? {
        let title = parseQuickAddPreview(newSubtask, today: model.today.iso, projectNames: detail.projects.map(\.name), labelNames: detail.labels.map(\.name)).parsed.content
        return tooLong(title, limit: MaxLength.title)
    }

    // MARK: Actions

    private func edit(_ edit: TaskEdit) { TaskActions(model).edit(id, edit) }

    /// A title is one line, even though the field wraps. Return ends the editing, and a pasted line break becomes a space.
    private func keepOnOneLine(_ old: String, _ new: String) {
        guard new.contains(where: \.isNewline) else { return }
        if new.count == old.count + 1 {
            title = old
            focus = nil
        } else {
            title = new.components(separatedBy: .newlines).joined(separator: " ")
        }
    }

    private func saveTitle() {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let task = detail?.task else { return }
        if trimmed.isEmpty { title = task.content; return }
        if tooLong(trimmed, limit: MaxLength.title) != nil { return }
        if trimmed != task.content { edit(TaskEdit(content: trimmed)) }
    }

    private func saveDescription() {
        guard let task = detail?.task else { return }
        let trimmed = description.trimmingCharacters(in: .whitespacesAndNewlines)
        if tooLong(trimmed, limit: MaxLength.description) != nil { return }
        if trimmed != task.description { edit(TaskEdit(description: trimmed)) }
    }

    private func addSubtask() {
        guard let detail, subtaskProblem(detail) == nil else { return }
        let task = detail.task
        let text = newSubtask
        newSubtask = ""
        TaskActions(model).quickAdd(text, projectId: task.projectId, sectionId: task.sectionId, parentId: task.id, announce: false)
        focus = .subtask
    }

    private func complete() {
        Task {
            guard let task = try? await model.db.read({ [id] in try $0.tasks.get(id) }), !task.isCompleted,
                  let completion = try? await model.container.writes.complete(task) else { return }
            TaskActions(model).completed(completion)
            if task.recurrence == nil || task.dueDate == nil { leave() }
        }
    }

    /// Back to the task this one was opened from, or out of the details.
    private func leave() {
        if let previous = trail.popLast() { id = previous.id } else { dismiss() }
    }
}

/// "Today 9:00 AM", "Tomorrow 14:30" or "24 Oct 9:00 AM" for an instant, in [zone].
func momentLabel(_ millis: Int64, zone: TimeZone, today: LocalDate) -> String {
    let date = Date(timeIntervalSince1970: TimeInterval(millis) / 1000)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let parts = calendar.dateComponents([.hour, .minute], from: date)
    let time = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    return dueLabel(LocalDate.today(in: zone, now: date), today: today) + " " + timeLabel(time, use24Hour: DueText.use24Hour)
}

// MARK: Sync notices

/// Details lead with a rejected change: what the server said, and the two ways out.
struct FailureNotice: View {
    let change: PendingChange
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Couldn't sync", systemImage: "exclamationmark.circle").textStyle(.titleSmall).foregroundStyle(Palette.error)
            Text(change.summary).textStyle(.bodyMedium)
            Text(change.failure ?? "").textStyle(.bodyMedium).foregroundStyle(Palette.onSurfaceVariant)
            HStack(spacing: 8) {
                Button("Discard") { TaskActions(model).discard(change) }.buttonStyle(.bordered)
                Button("Retry") { TaskActions(model).retry(change) }.buttonStyle(.bordered)
            }
            .tint(Palette.onSurface)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: Radius.medium, style: .continuous).strokeBorder(Palette.error))
    }
}

/// Both versions of a task changed here and on another device, and the two ways out. Nothing is
/// sent for the task until one is picked; the phone's version shows meanwhile.
struct ConflictNotice: View {
    let conflict: Conflict
    let task: TaskEntity?
    let labels: [LabelEntity]
    let today: LocalDate
    @Environment(AppModel.self) private var model

    private static let fieldNames = [
        "content": "Name", "description": "Description", "priority": "Priority", "dueDate": "Date", "dueTime": "Time",
        "deadlineDate": "Deadline", "durationMinutes": "Duration", "recurrence": "Repeats", "labelIds": "Labels", "completed": "Done",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(conflict.deleted ? "Deleted on another device" : "Changed on another device too", systemImage: "exclamationmark.circle")
                .textStyle(.titleSmall).foregroundStyle(Palette.error)
            if let task { Text(task.content).textStyle(.bodyLarge) }
            if conflict.deleted {
                Text("You changed this task here after it was deleted elsewhere.").textStyle(.bodyMedium).foregroundStyle(Palette.onSurfaceVariant)
            } else if let task {
                let theirs = JSONObject.parse(conflict.theirs)
                let other = task.withFields(theirs)
                ForEach(theirs.keys, id: \.self) { field in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Self.fieldNames[field] ?? field).textStyle(.labelMedium).foregroundStyle(Palette.onSurfaceVariant)
                        Text("This iPhone: \(fieldText(task, field))").textStyle(.bodyMedium)
                        Text("Other device: \(fieldText(other, field))").textStyle(.bodyMedium)
                    }
                }
            }
            HStack(spacing: 8) {
                Button(conflict.deleted ? "Keep it" : "Keep this iPhone's") { TaskActions(model).keepMine(conflict) }.buttonStyle(.bordered)
                Button(conflict.deleted ? "Delete it here too" : "Keep the other") { TaskActions(model).keepTheirs(conflict) }.buttonStyle(.bordered)
            }
            .tint(Palette.onSurface)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: Radius.medium, style: .continuous).strokeBorder(Palette.error))
    }

    /// A field of [task] in words, the way task details show it.
    private func fieldText(_ task: TaskEntity, _ field: String) -> String {
        func date(_ value: String?, _ none: String) -> String { value.map { LocalDate(iso: $0).map { dueLabel($0, today: today) } ?? $0 } ?? none }
        switch field {
        case "content": return task.content
        case "description": return task.description.isEmpty ? "No description" : task.description
        case "priority": return "Priority \(task.priority)"
        case "dueDate": return date(task.dueDate, "No date")
        case "dueTime": return task.dueTime.map { timeLabel($0, use24Hour: DueText.use24Hour) } ?? "No time"
        case "deadlineDate": return date(task.deadlineDate, "No deadline")
        case "durationMinutes": return task.durationMinutes.map(durationLabel) ?? "No duration"
        case "recurrence": return task.recurrence.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? "Doesn't repeat"
        case "labelIds":
            let names = task.labelIds.compactMap { id in labels.first { $0.id == id }?.name }
            return names.isEmpty ? "No labels" : names.joined(separator: ", ")
        case "completed": return task.isCompleted ? "Completed" : "Open"
        default: return ""
        }
    }
}

/// Everything sync needs the user for: conflicts first, then changes the server turned down.
struct ChangesSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var state: TodayState?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    if let state {
                        ForEach(state.conflicts) { item in
                            ConflictNotice(conflict: item.conflict, task: item.task, labels: state.lookups.labels, today: state.today)
                        }
                        ForEach(state.failed) { FailureNotice(change: $0) }
                    }
                }
                .padding(16)
            }
            .background(Palette.sheet)
            .navigationTitle("Needs a decision")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .tint(Palette.primary)
        .observing(model.db, id: model.today, { [today = model.today] db in try TodayState.fetch(db, today: today) }) { value in
            state = value
            // Once the last one is settled there's nothing left to show.
            if value.conflicts.isEmpty && value.failed.isEmpty { dismiss() }
        }
    }
}
