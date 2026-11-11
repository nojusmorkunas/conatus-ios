import ConatusKit
import SwiftUI

// The sheets task details open for one property. Every choice becomes a TaskEdit (or a labels
// change) that goes through the queue.

/// A date, or none. Today and Tomorrow are a tap away.
struct DateEditor: View {
    let title: String
    let initial: String?
    let clearTitle: String
    let onPick: (LocalDate?) -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var date = Date()

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    quick("Today", model.today)
                    quick("Tomorrow", model.today.plusDays(1))
                    quick("Next week", model.today.plusDays(7))
                }
                .padding(.horizontal)
                DatePicker(title, selection: $date, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .padding(.horizontal)
                Spacer(minLength: 0)
            }
            .background(Palette.sheet)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        onPick(LocalDate.today(in: .current, now: date))
                        dismiss()
                    }
                }
                ToolbarItem(placement: .bottomBar) {
                    if initial != nil {
                        Button(clearTitle, role: .destructive) {
                            onPick(nil)
                            dismiss()
                        }
                    }
                }
            }
        }
        .presentationDetents([.large])
        .tint(Palette.primary)
        .onAppear {
            if let initial, let local = LocalDate(iso: initial) { date = local.startOfDay(in: .current) }
        }
    }

    private func quick(_ label: String, _ day: LocalDate) -> some View {
        Button(label) {
            onPick(day)
            dismiss()
        }
        .buttonStyle(.conatusOutlined)
    }
}

/// A time of day, or none.
struct TimeEditor: View {
    let initial: String?
    let onPick: (String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var time = Date()

    var body: some View {
        NavigationStack {
            DatePicker("Time", selection: $time, displayedComponents: .hourAndMinute)
                .datePickerStyle(.wheel)
                .labelsHidden()
                .frame(maxWidth: .infinity)
                .background(Palette.sheet)
                .navigationTitle("Time")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") {
                            let parts = Calendar.current.dateComponents([.hour, .minute], from: time)
                            onPick(String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0))
                            dismiss()
                        }
                    }
                    ToolbarItem(placement: .bottomBar) {
                        if initial != nil {
                            Button("No time", role: .destructive) {
                                onPick(nil)
                                dismiss()
                            }
                        }
                    }
                }
        }
        .presentationDetents([.medium])
        .tint(Palette.primary)
        .onAppear {
            let parts = (initial ?? "09:00").split(separator: ":").compactMap { Int($0) }
            if parts.count == 2 { time = Calendar.current.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: Date()) ?? Date() }
        }
    }
}

/// A repeat in words, checked as it's typed, saved in the server's own wording.
struct RepeatEditor: View {
    let initial: String
    let onSave: (String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @FocusState private var focused: Bool

    private let suggestions = ["every day", "every weekday", "every week", "every 2 weeks", "every month", "every year", "every Monday", "every 15th", "every last day"]

    var body: some View {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let rule = parseRecurrence(trimmed)
        let problem = !trimmed.isEmpty && rule == nil
        NavigationStack {
            Form {
                Section {
                    TextField("For example every Monday", text: $text)
                        .focused($focused)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onSubmit { if !problem { save(rule) } }
                } footer: {
                    if problem {
                        Text("Conatus can't read that as a repeat.").foregroundStyle(Palette.error)
                    } else if let rule {
                        Text("Repeats \(rule).")
                    } else {
                        Text("For example every day, every Monday, every 2 weeks or every 15th. every! repeats from the day it's completed. Leave empty to stop repeating.")
                    }
                }
                Section("Suggestions") {
                    ForEach(suggestions, id: \.self) { suggestion in
                        Button(suggestion) { save(parseRecurrence(suggestion)) }.foregroundStyle(Palette.onSurface)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.sheet)
            .navigationTitle("Repeats")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save(rule) }.disabled(problem) }
            }
        }
        .tint(Palette.primary)
        .onAppear {
            text = initial
            focused = true
        }
    }

    private func save(_ rule: String?) {
        onSave(rule)
        dismiss()
    }
}

/// The task's labels, picked from all of them.
struct LabelsEditor: View {
    let labels: [LabelEntity]
    let onSave: (Set<String>) -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<String>
    @State private var newLabel = ""

    init(labels: [LabelEntity], selected: Set<String>, onSave: @escaping (Set<String>) -> Void) {
        self.labels = labels
        self.onSave = onSave
        _selected = State(initialValue: selected)
    }

    var body: some View {
        NavigationStack {
            List {
                if labels.isEmpty { Text("No labels yet. Add one below.").foregroundStyle(Palette.onSurfaceVariant) }
                ForEach(labels) { label in
                    Button {
                        if selected.contains(label.id) { selected.remove(label.id) } else { selected.insert(label.id) }
                    } label: {
                        HStack {
                            Image(systemName: "tag").foregroundStyle(Hue(name: label.color).dot)
                            Text(label.name).foregroundStyle(Palette.onSurface)
                            Spacer()
                            if selected.contains(label.id) { Image(systemName: "checkmark").foregroundStyle(Palette.onSurface) }
                        }
                    }
                    .accessibilityAddTraits(selected.contains(label.id) ? .isSelected : [])
                }
                Section {
                    HStack {
                        TextField("New label", text: $newLabel)
                            .textInputAutocapitalization(.never)
                            .submitLabel(.done)
                            .onSubmit(addLabel)
                        Button("Add", action: addLabel).disabled(!validName(newLabel))
                    }
                    LimitNotice(tooLong(newLabel, limit: MaxLength.name))
                }
            }
            .navigationTitle("Labels")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        onSave(selected)
                        dismiss()
                    }
                }
            }
        }
        .tint(Palette.primary)
    }

    private func addLabel() {
        let name = newLabel.trimmingCharacters(in: .whitespaces)
        guard validName(name) else { return }
        newLabel = ""
        Task {
            if let label = try? await model.container.lists.createLabel(name: name, color: "gray") {
                selected.insert(label.id)
                onSave(selected)
                dismiss()
            }
        }
    }
}

/// A task's reminders with Remove, quick ones, and a date and time; says when notifications can't come.
struct RemindersEditor: View {
    let task: TaskEntity
    let reminders: [ReminderEntity]

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var picking = false
    @State private var at = Date().addingTimeInterval(3600)
    @State private var denied = false

    var body: some View {
        // Reminders go by the phone's clock, the one the person setting them is looking at, whatever the account's time zone.
        let zone = TimeZone.current
        let today = LocalDate.today(in: zone, now: Date())
        let choices = reminderChoices(
            dueDate: task.dueDate, dueTime: task.dueTime, zone: zone, now: nowMillis(), existing: Set(reminders.map(\.remindAt))
        ) { timeLabel($0, use24Hour: DueText.use24Hour) }
        NavigationStack {
            List {
                if denied {
                    Section {
                        Text("Notifications are off for Conatus, so reminders won't show.")
                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
                        }
                    }
                } else if !model.notificationsOn {
                    Section { Text("Reminders are turned off in Conatus's settings.") }
                }
                if !reminders.isEmpty {
                    Section {
                        ForEach(reminders) { reminder in
                            HStack {
                                Image(systemName: "alarm").foregroundStyle(Palette.muted)
                                Text(momentLabel(reminder.remindAt, zone: zone, today: today))
                                Spacer()
                                Button { Task { try? await model.container.notes.deleteReminder(reminder); await model.container.reminders.reschedule() } } label: {
                                    Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.onSurfaceVariant)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Remove the reminder for \(momentLabel(reminder.remindAt, zone: zone, today: today))")
                            }
                        }
                    }
                }
                Section {
                    ForEach(choices, id: \.at) { choice in
                        Button { add(choice.at) } label: {
                            HStack {
                                Text(choice.label).foregroundStyle(Palette.onSurface)
                                Spacer()
                                Text(momentLabel(choice.at, zone: zone, today: today)).foregroundStyle(Palette.onSurfaceVariant)
                            }
                        }
                    }
                    if picking {
                        DatePicker("When", selection: $at, in: Date()..., displayedComponents: [.date, .hourAndMinute])
                        Button("Add this reminder") {
                            add(Int64(at.timeIntervalSince1970 * 1000))
                            picking = false
                        }
                    } else {
                        Button("Pick a date and time") { picking = true }.foregroundStyle(Palette.onSurface)
                    }
                }
            }
            .navigationTitle("Reminders")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .tint(Palette.primary)
        // Read again on coming back, from iOS Settings for instance.
        .task(id: scenePhase) {
            if scenePhase == .active { denied = await model.container.reminders.permissionStatus() == .denied }
        }
    }

    private func add(_ millis: Int64) {
        Task {
            denied = !(await model.container.reminders.requestPermission())
            try? await model.container.notes.addReminder(taskId: task.id, at: millis)
            await model.container.reminders.reschedule()
        }
    }
}

/// A task's or project's comments, oldest first, with the user's own editable, and a field to add one.
struct CommentList: View {
    let comments: [CommentEntity]
    let me: String?
    let zone: TimeZone
    let today: LocalDate
    let canComment: Bool
    let onAdd: (String) -> Void

    @Environment(AppModel.self) private var model
    @State private var text = ""
    @State private var editing: CommentEntity?
    @State private var deleting: CommentEntity?

    var body: some View {
        let problem = tooLong(text, limit: MaxLength.comment)
        VStack(alignment: .leading, spacing: 8) {
            SectionHeading(title: "Comments", count: comments.isEmpty ? nil : comments.count)
            ForEach(comments) { comment in
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(linkified(comment.content)).textStyle(.bodyMedium).foregroundStyle(Palette.onSurface).tint(Palette.primary)
                        Text(momentLabel(instantToMillis(comment.createdAt), zone: zone, today: today) + (comment.updatedAt != comment.createdAt ? ", edited" : ""))
                            .textStyle(.bodySmall).foregroundStyle(Palette.onSurfaceVariant)
                    }
                    Spacer()
                    // A comment is the user's own when it's theirs on the server, or written here before one.
                    if comment.userId == nil || comment.userId == me {
                        Menu {
                            Button("Edit") { editing = comment }
                            Button("Delete", role: .destructive) { deleting = comment }
                        } label: {
                            Image(systemName: "ellipsis").foregroundStyle(Palette.onSurfaceVariant).frame(width: 36, height: 30)
                        }
                        .accessibilityLabel("Comment options")
                    }
                }
            }
            if canComment {
                HStack(alignment: .bottom, spacing: 8) {
                    TextField("Write a comment", text: $text, axis: .vertical)
                        .textStyle(.bodyMedium)
                        .lineLimit(1...6)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .overlay(RoundedRectangle(cornerRadius: Radius.medium, style: .continuous).strokeBorder(Palette.outlineVariant))
                    Button {
                        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        onAdd(trimmed)
                        text = ""
                    } label: {
                        Image(systemName: "paperplane.fill").frame(width: 40, height: 40)
                    }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || problem != nil)
                    .accessibilityLabel("Send comment")
                }
                LimitNotice(problem)
            }
        }
        .sheet(item: $editing) { comment in
            CommentEditor(comment: comment) { text in
                Task { try? await model.container.notes.editComment(comment, content: text) }
            }
        }
        .confirmationDialog(
            "Delete this comment?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible, presenting: deleting
        ) { comment in
            Button("Delete", role: .destructive) { Task { try? await model.container.notes.deleteComment(comment) } }
        } message: { _ in
            Text("This can't be undone.")
        }
    }
}

/// Edits a comment, with room for more than a line.
private struct CommentEditor: View {
    let comment: CommentEntity
    let onSave: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @FocusState private var focused: Bool

    init(comment: CommentEntity, onSave: @escaping (String) -> Void) {
        self.comment = comment
        self.onSave = onSave
        _text = State(initialValue: comment.content)
    }

    var body: some View {
        let problem = tooLong(text, limit: MaxLength.comment)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        NavigationStack {
            Form {
                Section {
                    TextField("Comment", text: $text, axis: .vertical)
                        .lineLimit(4...12)
                        .focused($focused)
                    LimitNotice(problem)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.sheet)
            .navigationTitle("Edit comment")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(trimmed)
                        dismiss()
                    }
                    .disabled(trimmed.isEmpty || problem != nil)
                }
            }
        }
        .tint(Palette.primary)
        .presentationDetents([.medium, .large])
        .task {
            try? await Task.sleep(for: .milliseconds(150))
            focused = true
        }
    }
}

/// A project's comments, in a sheet of their own.
struct ProjectCommentsSheet: View {
    let projectId: String
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var comments: [CommentEntity] = []

    var body: some View {
        NavigationStack {
            ScrollView {
                CommentList(comments: comments, me: model.userId, zone: model.zone, today: model.today, canComment: true) { text in
                    Task { try? await model.container.notes.addComment(taskId: nil, projectId: projectId, content: text, userId: model.userId) }
                }
                .padding(16)
            }
            .background(Palette.sheet)
            .navigationTitle("Comments")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .tint(Palette.primary)
        .observing(model.db, id: projectId, { db in try db.comments.forProject(projectId) }) { comments = $0 }
        .task { await model.container.sync.refreshNotes(projectId: projectId) }
    }
}
