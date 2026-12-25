import ConatusKit
import SwiftUI

// The sheets task details open for one property. Every choice becomes a TaskEdit (or a labels
// change) that goes through the queue.

/// A date, or none. Today and Tomorrow are a tap away, and a tap in the month picks any other.
struct DateEditor: View {
    let title: String
    let initial: String?
    let clearTitle: String
    let onPick: (LocalDate?) -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    quick("Today", model.today)
                    quick("Tomorrow", model.today.plusDays(1))
                    quick("Next week", model.today.plusDays(7))
                }
                .padding(.horizontal)
                DayPicker(initial: initial.flatMap(LocalDate.init(iso:))) { day in
                    onPick(day)
                    dismiss()
                }
                .padding(.horizontal)
                Spacer(minLength: 0)
            }
            .padding(.top, 8)
            .background(Palette.sheet)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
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
    }

    private func quick(_ label: String, _ day: LocalDate) -> some View {
        Button(label) {
            onPick(day)
            dismiss()
        }
        .buttonStyle(.conatusOutlined)
    }
}

/// A month to pick a date from, a tap picking it. Weeks start on the account's first day, which
/// iOS's own date picker can't do: it only follows the phone's region.
struct DayPicker: View {
    let initial: LocalDate?
    let onPick: (LocalDate) -> Void

    @Environment(\.datePrefs) private var datePrefs
    @State private var month: YearMonth?

    var body: some View {
        // The phone's own day, as iOS's picker marked it.
        let today = LocalDate.today(in: .current, now: Date())
        MonthGrid(month: month ?? YearMonth(initial ?? today), today: today, selected: initial, weekStart: datePrefs.weekStart, onPick: onPick) {
            month = $0
        }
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

/// How a task repeats: the usual ways for its [date] in one tap, or any other built from parts.
/// [date] is the task's date, or today when it has none.
struct RepeatEditor: View {
    let initial: String?
    let date: LocalDate
    let onSave: (String?) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let current = initial.flatMap(parseRecurrence)
        let presets = ["every day", "every weekday", "every \(weekdayNames[date.weekday])", "every \(ordinal(date.day))", "every year"]
        // A repeat made another way leads, picked.
        let shown = (current.map { presets.contains($0) ? [] : [$0] } ?? []) + presets
        NavigationStack {
            List {
                Section {
                    ForEach(shown, id: \.self) { rule in
                        Button { save(rule) } label: {
                            HStack {
                                Text(repeatLabel(rule)).foregroundStyle(Palette.onSurface)
                                Spacer()
                                if rule == current { Image(systemName: "checkmark").foregroundStyle(Palette.onSurface) }
                            }
                        }
                        .accessibilityAddTraits(rule == current ? .isSelected : [])
                    }
                    NavigationLink("Custom") { RepeatBuilder(initial: initial, date: date) { save($0) } }
                        .foregroundStyle(Palette.onSurface)
                }
                if initial != nil {
                    Section {
                        Button("Doesn't repeat", role: .destructive) { save(nil) }
                    }
                }
            }
            .navigationTitle("Repeats")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .tint(Palette.primary)
    }

    private func save(_ rule: String?) {
        onSave(rule)
        dismiss()
    }
}

/// A repeat built from parts: how often, and on which days. The day choices start from [date].
private struct RepeatBuilder: View {
    let date: LocalDate
    let onSave: (String) -> Void

    @Environment(\.datePrefs) private var datePrefs
    @State private var unit: String
    @State private var everyText: String
    @State private var days: Set<Int>
    @State private var fromCompletion: Bool
    @State private var monthMode: MonthMode
    @State private var dayText: String
    /// 1 to 5 for the first to the fifth, 0 for the last.
    @State private var nth: Int
    @State private var nthDay: Int

    /// Monthly: a day of the month, a weekday of the month, or the last day.
    private enum MonthMode: Hashable { case day, weekday, last }

    init(initial: String?, date: LocalDate, onSave: @escaping (String) -> Void) {
        self.date = date
        self.onSave = onSave
        let start = initial.flatMap(repeatParts) ?? RepeatParts()
        // "2nd tuesday" or "last friday", as opposed to "15th" and "last day".
        let weekday = start.anchor
            .flatMap { try? /^(last|\d)\w* (\w+)$/.wholeMatch(in: $0) }
            .map { (position: String($0.output.1), day: weekdayIndex(String($0.output.2))) }
            .flatMap { $0.day >= 0 ? $0 : nil }
        let mode: MonthMode = start.anchor == "last day" ? .last : weekday != nil ? .weekday : .day
        _unit = State(initialValue: start.unit)
        _everyText = State(initialValue: String(start.every))
        // A weekly repeat with no days of its own starts on the date's weekday, so the row shows which.
        _days = State(initialValue: start.days.isEmpty ? [date.weekday] : start.days)
        _fromCompletion = State(initialValue: start.fromCompletion)
        _monthMode = State(initialValue: mode)
        _dayText = State(initialValue: mode == .day ? start.anchor.map { String($0.prefix { $0.isNumber }) } ?? String(date.day) : String(date.day))
        _nth = State(initialValue: weekday.map { Int($0.position) ?? 0 } ?? ((date.day - 1) / 7 + 1))
        _nthDay = State(initialValue: weekday?.day ?? date.weekday)
    }

    var body: some View {
        let every = Int(everyText).flatMap { (1...999).contains($0) ? $0 : nil }
        let day = Int(dayText).flatMap { (1...31).contains($0) ? $0 : nil }
        // Every second week takes one day: the first picked, in the order the row shows them.
        let first = datePrefs.weekStart.rawValue % 7
        let shownDays = every == 2 && days.count > 1 ? [days.min { ($0 - first + 7) % 7 < ($1 - first + 7) % 7 }!] : days
        let anchor: String? = switch monthMode {
        case .day: day.map(ordinal)
        case .weekday: "\(nth == 0 ? "last" : ordinal(nth)) \(weekdayNames[nthDay])"
        case .last: "last day"
        }
        let monthly = unit == "month" && every == 1
        let weekdays = unit == "week" && (every == 1 || every == 2)
        let problem: String? = every == nil ? "Enter a number from 1 to 999." : monthly && monthMode == .day && day == nil ? "Enter a day from 1 to 31." : nil
        let rule = problem == nil ? every.flatMap { RepeatParts(unit: unit, every: $0, days: shownDays, anchor: anchor, fromCompletion: fromCompletion).rule() } : nil
        Form {
            Section {
                HStack {
                    Text("Every")
                    TextField("How many", text: $everyText)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .onChange(of: everyText) { _, new in everyText = String(new.filter(\.isNumber).prefix(3)) }
                }
                Picker("Unit", selection: $unit) {
                    ForEach(["day", "week", "month", "year"], id: \.self) { name in
                        Text((every == 1 ? name : name + "s").capitalized).tag(name)
                    }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            if weekdays {
                Section {
                    WeekdayToggles(picked: shownDays) { picked in
                        if shownDays.contains(picked) {
                            days = shownDays.subtracting([picked])
                        } else {
                            days = every == 2 ? [picked] : shownDays.union([picked])
                        }
                    }
                } footer: {
                    if every == 2 { Text("Every 2 weeks repeats on one day.") }
                }
            }
            if monthly {
                Section {
                    Picker("Repeats", selection: $monthMode) {
                        Text("On a day of the month").tag(MonthMode.day)
                        Text("On a weekday").tag(MonthMode.weekday)
                        Text("On the last day of the month").tag(MonthMode.last)
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    if monthMode == .day {
                        HStack {
                            Text("Day of the month")
                            TextField("Day", text: $dayText)
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing)
                                .onChange(of: dayText) { _, new in dayText = String(new.filter(\.isNumber).prefix(2)) }
                        }
                    }
                    if monthMode == .weekday {
                        Picker("Which", selection: $nth) {
                            ForEach(1...5, id: \.self) { Text(ordinal($0)).tag($0) }
                            Text("Last").tag(0)
                        }
                        .pickerStyle(.segmented)
                        WeekdayToggles(picked: [nthDay]) { nthDay = $0 }
                    }
                }
            }
            Section {
                Toggle("Count from the day it's completed", isOn: $fromCompletion)
            } footer: {
                Text(problem ?? rule.map(repeatLabel) ?? "")
                    .foregroundStyle(problem == nil ? Palette.onSurfaceVariant : Palette.error)
            }
        }
        .navigationTitle("Custom")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { if let rule { onSave(rule) } }.disabled(rule == nil)
            }
        }
    }
}

/// The seven days from the account's first day of the week; 0 is Sunday, as the rules count.
private struct WeekdayToggles: View {
    let picked: Set<Int>
    let onPick: (Int) -> Void

    @Environment(\.datePrefs) private var datePrefs

    var body: some View {
        let calendar = Calendar.current
        HStack(spacing: 4) {
            ForEach(0..<7, id: \.self) { offset in
                let index = (datePrefs.weekStart.rawValue % 7 + offset) % 7
                let on = picked.contains(index)
                Button { onPick(index) } label: {
                    Text(calendar.shortWeekdaySymbols[index])
                        .textStyle(.labelMedium)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .foregroundStyle(on ? Palette.onPrimary : Palette.onSurface)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(on ? Palette.primary : Color.clear, in: .conatusSmall)
                        .overlay {
                            if !on { RoundedRectangle(cornerRadius: Radius.small, style: .continuous).strokeBorder(Palette.outlineVariant) }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(calendar.weekdaySymbols[index])
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}

/// A task's description, with room for more than a line, for quick add's Description chip.
struct DescriptionEditor: View {
    let onSave: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @FocusState private var focused: Bool

    init(initial: String, onSave: @escaping (String) -> Void) {
        self.onSave = onSave
        _text = State(initialValue: initial)
    }

    var body: some View {
        let problem = tooLong(text, limit: MaxLength.description)
        NavigationStack {
            Form {
                Section {
                    TextField("Description", text: $text, axis: .vertical)
                        .lineLimit(4...12)
                        .focused($focused)
                    LimitNotice(problem)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.sheet)
            .navigationTitle("Description")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        onSave(text.trimmingCharacters(in: .whitespacesAndNewlines))
                        dismiss()
                    }
                    .disabled(problem != nil)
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

/// "Priority 2" with its flag in the priority's colour. Priority 4 is the plain one, so its flag stays the colour of the text.
struct PriorityLabel: View {
    let priority: Int

    var body: some View {
        Label {
            Text("Priority \(priority)")
        } icon: {
            // A menu draws its images as templates unless they carry their own colour.
            let colour = priority < 4 ? UIColor(Palette.priority(priority)) : UIColor.secondaryLabel
            Image(uiImage: UIImage(systemName: "flag.fill")?.withTintColor(colour, renderingMode: .alwaysOriginal) ?? UIImage())
        }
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
/// Quick add passes [onAdd] and [onRemove], since its task isn't saved yet: the reminders go with it.
struct RemindersEditor: View {
    let task: TaskEntity
    let reminders: [ReminderEntity]
    var onAdd: ((ReminderPick) -> Void)?
    var onRemove: ((ReminderEntity) -> Void)?

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var picking = false
    @State private var pickedDate = LocalDate.today(in: .current, now: Date())
    @State private var pickedTime = Date().addingTimeInterval(3600)
    @State private var denied = false

    var body: some View {
        // A reminder at a time goes by the phone's clock, the one the person setting it is looking at. One set
        // before the task's date follows it, in the account's time zone, as the server counts it.
        let zone = TimeZone.current
        let format = model.datePrefs.format
        let choices = reminderChoices(dueDate: task.dueDate, dueTime: task.dueTime, zone: model.zone, now: nowMillis(), existing: reminders)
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
                            let label = reminderLabel(reminder, format: format, hasTime: task.dueTime != nil)
                            HStack {
                                Image(systemName: "alarm").foregroundStyle(Palette.muted)
                                Text(label)
                                Spacer()
                                Button { remove(reminder) } label: {
                                    Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.onSurfaceVariant)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Remove the reminder: \(label)")
                            }
                        }
                    }
                }
                Section {
                    ForEach(choices, id: \.minutes) { choice in
                        Button { add(.before(choice.minutes)) } label: {
                            HStack {
                                Text(choice.label).foregroundStyle(Palette.onSurface)
                                Spacer()
                                Text(momentLabel(choice.at, zone: zone, format: format)).foregroundStyle(Palette.onSurfaceVariant)
                            }
                        }
                    }
                    if picking {
                        // Uses DayPicker so the calendar starts on the account's first day of the week, matching Android.
                        DayPicker(initial: pickedDate) { pickedDate = $0 }
                            .padding(.vertical, 4)
                        DatePicker("Time", selection: $pickedTime, displayedComponents: .hourAndMinute)
                        let combined = combinedReminderDate(zone: zone)
                        Button("Add this reminder") {
                            add(.at(Int64(combined.timeIntervalSince1970 * 1000)))
                            picking = false
                        }
                        .disabled(combined <= Date())
                    } else {
                        Button("Pick a date and time") {
                            let initial = Date().addingTimeInterval(3600)
                            pickedDate = LocalDate.today(in: zone, now: initial)
                            pickedTime = initial
                            picking = true
                        }
                        .foregroundStyle(Palette.onSurface)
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

    private func combinedReminderDate(zone: TimeZone) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let hm = calendar.dateComponents([.hour, .minute], from: pickedTime)
        var components = DateComponents()
        components.year = pickedDate.year
        components.month = pickedDate.month
        components.day = pickedDate.day
        components.hour = hm.hour
        components.minute = hm.minute
        components.second = 0
        return calendar.date(from: components) ?? pickedTime
    }

    private func add(_ pick: ReminderPick) {
        Task {
            denied = !(await model.container.reminders.requestPermission())
            if let onAdd { return onAdd(pick) }
            try? await model.container.notes.addReminder(taskId: task.id, pick)
            await model.container.reminders.reschedule()
        }
    }

    private func remove(_ reminder: ReminderEntity) {
        if let onRemove { return onRemove(reminder) }
        Task {
            try? await model.container.notes.deleteReminder(reminder)
            await model.container.reminders.reschedule()
        }
    }
}

/// A task's or project's comments, oldest first, with the user's own editable, and a field to add one.
struct CommentList: View {
    let comments: [CommentEntity]
    let me: String?
    let zone: TimeZone
    let canComment: Bool
    let onAdd: (String) -> Void

    @Environment(AppModel.self) private var model
    @State private var text = ""
    @State private var editing: CommentEntity?
    @State private var deleting: CommentEntity?

    var body: some View {
        let problem = tooLong(text, limit: MaxLength.comment)
        VStack(alignment: .leading, spacing: 8) {
            // Someone who can only read has no use for the heading of an empty list.
            if canComment || !comments.isEmpty { SectionHeading(title: "Comments", count: comments.isEmpty ? nil : comments.count) }
            ForEach(comments) { comment in
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(linkified(comment.content)).textStyle(.bodyMedium).foregroundStyle(Palette.onSurface).tint(Palette.primary)
                        Text(momentLabel(instantToMillis(comment.createdAt), zone: zone, format: model.datePrefs.format) + (comment.updatedAt != comment.createdAt ? ", edited" : ""))
                            .textStyle(.bodySmall).foregroundStyle(Palette.onSurfaceVariant)
                    }
                    Spacer()
                    // A comment is the user's own when it's theirs on the server, or written here before one.
                    if canComment && (comment.userId == nil || comment.userId == me) {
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
            "Delete comment?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible, presenting: deleting
        ) { comment in
            Button("Cancel", role: .cancel) {}
            Button("Delete comment", role: .destructive) { Task { try? await model.container.notes.deleteComment(comment) } }
        } message: { comment in
            Text("“\(commentStart(comment.content))” will be deleted. This can't be undone.")
        }
    }
}

/// The first words of a comment, for a dialog that has no other name to show.
private func commentStart(_ text: String) -> String {
    let words = text.split(whereSeparator: \.isWhitespace)
    let start = words.prefix(6).joined(separator: " ")
    return words.count > 6 ? start + "…" : start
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
    @State private var canComment = false

    var body: some View {
        NavigationStack {
            ScrollView {
                CommentList(comments: comments, me: model.userId, zone: model.zone, canComment: canComment) { text in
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
        .observing(model.db, id: projectId, { db in (try db.comments.forProject(projectId), try db.projects.get(projectId)?.access.canComment ?? false) }) {
            comments = $0.0
            canComment = $0.1
        }
        .task { await model.container.sync.refreshNotes(projectId: projectId) }
    }
}
