import ConatusKit
import SwiftUI

/// The editors a property chip opens.
enum TaskEditor: String, Identifiable {
    case date, time, deadline, repeats, end, labels, move, reminders, blockers
    var id: String { rawValue }
}

/// Task details: the title and description edited in place, a chip for every property, sub-tasks,
/// files, comments, and Delete, Reschedule and Complete at the bottom. Comfortable shows it in a sheet
/// that opens half-height; Web pushes it as a page. Someone who can only read or comment on the task's
/// project sees what's set, without what would change it.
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
    @State private var addingSubtask = false
    @State private var confirmingDelete = false
    /// Tasks left by opening a sub-task, most recent last, to go back to.
    @State private var trail: [Visit] = []
    @State private var keyboardUp = false
    @FocusState private var focus: Field?

    private enum Field { case title, description }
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
            if inSheet, !keyboardUp, let detail, detail.row.canEdit { actions(detail.row).background(Palette.sheet) }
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
                    // A link to something this device doesn't have.
                    model.undo.show("This task isn't on this device any more.")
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
        // Sub-tasks get the same fields as quick add, one after another. They stay in their parent's project.
        .sheet(isPresented: $addingSubtask) {
            if let task = detail?.task {
                QuickAddSheet(target: QuickAddTarget(projectId: task.projectId, sectionId: task.sectionId, parentId: task.id))
            }
        }
        .confirmationDialog("Delete task?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Cancel", role: .cancel) {}
            Button("Delete task", role: .destructive) {
                TaskActions(model).delete(id)
                leave()
            }
        } message: {
            Text("“\(detail?.task.content ?? "")” goes to Trash with its sub-tasks. You can restore it from there.")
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
                    TaskCheckbox(priority: row.priority, checked: row.done, title: row.title, onToggle: row.canEdit ? { on in
                        if on { complete() } else { TaskActions(model).reopen(id) }
                    } : nil)
                    .padding(.leading, -12)
                    if row.canEdit {
                        TextField("Task name", text: $title, axis: .vertical)
                            .textStyle(.titleLarge)
                            .foregroundStyle(Palette.onSurface)
                            .focused($focus, equals: .title)
                            .submitLabel(.done)
                            .onSubmit { focus = nil }
                            .onChange(of: title) { old, new in keepOnOneLine(old, new) }
                            .modifier(LinksOverField(text: title, editing: focus == .title, style: .titleLarge, color: Palette.onSurface) { focus = .title })
                            .padding(.top, 8)
                    } else {
                        readOnly(row.title, .titleLarge, Palette.onSurface).padding(.top, 8).accessibilityAddTraits(.isHeader)
                    }
                }
                if row.canEdit {
                    LimitNotice(tooLong(title, limit: MaxLength.title))
                    TextField("Add a description", text: $description, axis: .vertical)
                        .textStyle(.bodyMedium)
                        .foregroundStyle(Palette.muted)
                        .focused($focus, equals: .description)
                        .lineLimit(1...12)
                        .modifier(LinksOverField(text: description, editing: focus == .description, style: .bodyMedium, color: Palette.muted) { focus = .description })
                        .frame(minHeight: 36)
                    LimitNotice(tooLong(description, limit: MaxLength.description))
                } else if !row.description.isEmpty {
                    readOnly(row.description, .bodyMedium, Palette.muted)
                }
            }
            .padding(.top, inSheet ? 20 : 8)
            .padding(.horizontal, 20)

            FlowLayout(spacing: 8, lineSpacing: 8) { chips(detail) }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)

            subtasks(detail)
                .padding(.horizontal, 16)

            AttachmentList(taskId: detail.task.id, row: row)
                .id(detail.task.id)
                .padding(.horizontal, 16)
                .padding(.top, 8)

            CommentList(comments: detail.comments, me: model.userId, zone: model.zone, canComment: row.canComment) { text in
                Task { try? await model.container.notes.addComment(taskId: id, projectId: nil, content: text, userId: model.userId) }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)

            if !inSheet, row.canEdit { actions(row) }
        }
    }

    private func readOnly(_ text: String, _ style: TypeStyle, _ color: Color) -> some View {
        Text(linkified(text)).textStyle(style).foregroundStyle(color).tint(Palette.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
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
        let format = model.datePrefs.format
        let date = { (value: LocalDate?) in value.map { dueLabel($0, today: today, format: format) } }
        chip("calendar", date(row.due), "Date", row, .date, color: row.due.map { DueText.color($0, today: today) })
        chip("clock", row.time.map { timeLabel($0, use24Hour: DueText.use24Hour) }, "Time", row, .time)
        chip("repeat", task.recurrence.map(repeatLabel), "Repeats", row, .repeats)
        // An end is only something a repeat has.
        if task.recurrence != nil {
            chip("calendar.badge.checkmark", date(task.recurrenceEndDate.flatMap(LocalDate.init(iso:))).map { "Ends \($0)" }, "Ends", row, .end)
        }
        chip("flag", row.deadline.map { deadlineLabel($0, today: today, format: format) }, "Deadline", row, .deadline)
        let duration = DetailChip(symbol: "timer", text: row.minutes.map(durationLabel) ?? "Duration")
        if row.canEdit {
            Menu {
                ForEach([15, 30, 45, 60, 90, 120, 180], id: \.self) { minutes in
                    Button(durationLabel(minutes)) { edit(TaskEdit(durationMinutes: .init(minutes))) }
                }
                Button("No duration") { edit(TaskEdit(durationMinutes: .init(nil))) }
            } label: { duration }
        } else if row.minutes != nil {
            duration
        }
        let priority = DetailChip(symbol: "flag.fill", text: "Priority \(row.priority)", color: row.priority < 4 ? Palette.priority(row.priority) : nil)
        if row.canEdit {
            Menu {
                Picker("Priority", selection: Binding(get: { row.priority }, set: { edit(TaskEdit(priority: $0)) })) {
                    ForEach(1...4, id: \.self) { PriorityLabel(priority: $0).tag($0) }
                }
            } label: { priority }
        } else {
            priority
        }
        chip("tag", row.labels.isEmpty ? nil : row.labels.map(\.name).joined(separator: ", "), "Labels", row, .labels)
        if let project = row.project {
            chip(projectSymbol(project.icon, inbox: project.isInbox), project.name, "Project", row, .move)
        }
        // Only worth a chip when the project has sections to choose from.
        let sections = detail.sections.filter { $0.projectId == task.projectId }
        if !sections.isEmpty {
            chip("text.alignleft", sections.first { $0.id == task.sectionId }?.name, "No section", row, .move)
        }
        let blockers = detail.openBlockers
        chip("hourglass", blockers.isEmpty ? nil : "Blocked by \(taskNames(blockers))", "Blocked by", row, .blockers)
        if !detail.blocks.isEmpty { DetailChip(symbol: "hourglass", text: "Blocks \(taskNames(detail.blocks))") }
        // Reminders are everyone's own, whatever they may do in the project.
        DetailChip(symbol: "alarm", text: remindersSummary(detail.reminders, format: format, hasTime: task.dueTime != nil) ?? "Reminders") { editor = .reminders }
    }

    /// A property's [value], or its [name] while it has none. Who can't edit the task only sees what's set.
    @ViewBuilder private func chip(_ symbol: String, _ value: String?, _ name: String, _ row: TaskRow, _ editor: TaskEditor, color: Color? = nil) -> some View {
        if row.canEdit {
            DetailChip(symbol: symbol, text: value ?? name, color: color) { self.editor = editor }
        } else if let value {
            DetailChip(symbol: symbol, text: value, color: color)
        }
    }

    // MARK: Sub-tasks

    @ViewBuilder private func subtasks(_ detail: TaskDetail) -> some View {
        let row = detail.row
        VStack(alignment: .leading, spacing: 0) {
            if row.canEdit || !detail.subtasks.isEmpty {
                SectionHeading(title: "Sub-tasks", count: detail.subtasks.isEmpty ? nil : detail.subtasks.count)
            }
            ForEach(detail.subtasks) { sub in
                HStack(spacing: 0) {
                    TaskCheckbox(priority: sub.priority, checked: sub.done, title: sub.title, onToggle: sub.canEdit ? { on in
                        if on { TaskActions(model).complete(sub.id) } else { TaskActions(model).reopen(sub.id) }
                    } : nil)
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
            if row.canEdit {
                Button { addingSubtask = true } label: { AddLine(title: "Add sub-task", symbol: "plus") }
                    .buttonStyle(.plain)
            }
        }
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

    private func complete() {
        Task {
            guard let task = try? await model.db.read({ [id] in try $0.tasks.get(id) }), !task.isCompleted,
                  let completion = try? await model.container.writes.complete(task) else { return }
            TaskActions(model).completed(completion)
            if !completion.movedOn { leave() }
        }
    }

    /// Back to the task this one was opened from, or out of the details.
    private func leave() {
        if let previous = trail.popLast() { id = previous.id } else { dismiss() }
    }
}

/// "30.11.2026 14:30" or "30.11.2026 2:30 PM" for an instant, in [zone], as the web shows reminders and comments.
func momentLabel(_ millis: Int64, zone: TimeZone, format: String) -> String {
    let date = Date(timeIntervalSince1970: TimeInterval(millis) / 1000)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let parts = calendar.dateComponents([.hour, .minute], from: date)
    let time = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    return formatDate(LocalDate.today(in: zone, now: date), format: format) + " " + timeLabel(time, use24Hour: DueText.use24Hour)
}

/// When a reminder rings: how long before the task when it keeps to its date, otherwise the time by the phone's clock,
/// whatever the account's time zone. [hasTime] is whether the task has a time.
func reminderLabel(_ reminder: ReminderEntity, format: String, hasTime: Bool) -> String {
    reminder.offsetMinutes.map { reminderOffsetLabel($0, hasTime: hasTime) } ?? momentLabel(reminder.remindAt, zone: .current, format: format)
}

/// What a reminders chip says: the next one, and how many more. Nil when there are none.
func remindersSummary(_ reminders: [ReminderEntity], format: String, hasTime: Bool) -> String? {
    guard let first = reminders.min(by: { $0.remindAt < $1.remindAt }) else { return nil }
    let label = reminderLabel(first, format: format, hasTime: hasTime)
    return reminders.count == 1 ? label : "\(label) and \(reminders.count - 1) more"
}

func taskNames(_ tasks: [TaskEntity]) -> String { tasks.map(\.content).joined(separator: ", ") }

extension TaskDetail {
    var openBlockers: [TaskEntity] { blockers.filter { !$0.isCompleted } }
}

/// The last line of a list in task details, which adds to it.
struct AddLine: View {
    let title: String
    let symbol: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).frame(width: 20)
            Text(title).textStyle(.bodyLarge)
            Spacer()
        }
        .foregroundStyle(Palette.onSurfaceVariant)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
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
    @Environment(\.datePrefs) private var datePrefs
    /// The tasks either version waits for, to name them.
    @State private var blockers: [String: String] = [:]

    private static let fieldNames = [
        "content": "Name", "description": "Description", "priority": "Priority", "dueDate": "Date", "dueTime": "Time",
        "deadlineDate": "Deadline", "durationMinutes": "Duration", "recurrence": "Repeats", "recurrenceEndDate": "Ends",
        "labelIds": "Labels", "blockedBy": "Blocked by", "completed": "Done",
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
                        Text("This device: \(fieldText(task, field))").textStyle(.bodyMedium)
                        Text("Other device: \(fieldText(other, field))").textStyle(.bodyMedium)
                    }
                }
            }
            HStack(spacing: 8) {
                Button(conflict.deleted ? "Keep it" : "Keep this device's") { TaskActions(model).keepMine(conflict) }.buttonStyle(.bordered)
                Button(conflict.deleted ? "Delete it here too" : "Keep the other") { TaskActions(model).keepTheirs(conflict) }.buttonStyle(.bordered)
            }
            .tint(Palette.onSurface)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: Radius.medium, style: .continuous).strokeBorder(Palette.error))
        .task(id: conflict) {
            guard let task else { return }
            let ids = Array(Set(task.blockedBy + task.withFields(JSONObject.parse(conflict.theirs)).blockedBy))
            let tasks = (try? await model.db.read { try $0.tasks.byIds(ids) }) ?? []
            blockers = Dictionary(tasks.map { ($0.id, $0.content) }, uniquingKeysWith: { first, _ in first })
        }
    }

    /// A field of [task] in words, the way task details show it.
    private func fieldText(_ task: TaskEntity, _ field: String) -> String {
        func date(_ value: String?, _ none: String) -> String { value.map { LocalDate(iso: $0).map { dueLabel($0, today: today, format: datePrefs.format) } ?? $0 } ?? none }
        switch field {
        case "content": return task.content
        case "description": return task.description.isEmpty ? "No description" : task.description
        case "priority": return "Priority \(task.priority)"
        case "dueDate": return date(task.dueDate, "No date")
        case "dueTime": return task.dueTime.map { timeLabel($0, use24Hour: DueText.use24Hour) } ?? "No time"
        case "deadlineDate": return date(task.deadlineDate, "No deadline")
        case "durationMinutes": return task.durationMinutes.map(durationLabel) ?? "No duration"
        case "recurrence": return task.recurrence.map(repeatLabel) ?? "Doesn't repeat"
        case "recurrenceEndDate": return date(task.recurrenceEndDate, "No end date")
        case "blockedBy":
            let names = task.blockedBy.compactMap { blockers[$0] }
            return names.isEmpty ? "Nothing" : names.joined(separator: ", ")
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
