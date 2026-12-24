import ConatusKit
import GRDB
import SwiftUI

/// The editors a quick add chip opens: the ones task details use, set on the task before it's added.
private enum QuickAddEditor: String, Identifiable {
    case move, date, time, labels, reminders, repeats, deadline, description
    var id: String { rawValue }
}

/// The quick-add sheet. It stays open after adding, so several tasks go in one after another.
/// Everything a task can have is read from the text or set with a chip under it: a chip shows what
/// the task will get and opens the editor task details use, so nothing has to be typed. A task goes
/// in [target]'s project and section, else the Inbox, unless a place is typed or picked. A sub-task
/// stays with its parent, so it has no place to pick.
struct QuickAddSheet: View {
    let target: QuickAddTarget

    @Environment(AppModel.self) private var model
    @State private var input = QuickAddInput()
    @State private var lookups: (projects: [ProjectItem], labels: [LabelEntity], sections: [SectionEntity])?
    @State private var editor: QuickAddEditor?
    @State private var focusRequest = 0
    @State private var added = 0
    /// A task with a reminder went in, so the sheet closing is the moment to ask about notifications.
    @State private var addedReminder = false
    @State private var fieldHeight: CGFloat = 28
    @State private var problemHeight: CGFloat = 0
    @State private var chipsHeight: CGFloat = 36

    private var context: QuickAddContext? {
        // A sub-task stays in its parent's project, so a #name in it is only text.
        lookups.map { QuickAddContext(projects: target.parentId == nil ? $0.projects.map(\.name) : [], labels: $0.labels.map(\.name), today: model.today, dateFormat: model.datePrefs.format) }
    }

    /// As tall as what's in it, with room for the bottom edge. iOS keeps it within the screen.
    private var sheetHeight: CGFloat {
        let problem = context.flatMap(input.problem) == nil ? 0 : 6 + problemHeight
        return max(150, (22 + fieldHeight + problem + 12 + chipsHeight + (added > 0 ? 28 : 0) + 12 + 40).rounded())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let context, let lookups {
                form(context, lookups)
            }
            if added > 0 {
                Text(added == 1 ? "1 task added" : "\(added) tasks added")
                    .textStyle(.bodySmall)
                    .foregroundStyle(Palette.today)
                    .padding(.top, 10)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 22)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Palette.sheet)
        .presentationDetents([.height(sheetHeight)])
        .presentationDragIndicator(.visible)
        .presentationBackground(Palette.sheet)
        .observing(model.db, id: 0, { db in
            // A task can only go where the user may add one.
            (projects: try RowLookups.fetch(db).projects.filter(\.access.canEdit), labels: try db.labels.all(), sections: try db.sections.open())
        }) { lookups = $0 }
        .onDisappear {
            if addedReminder { model.offerNotifications() }
        }
    }

    @ViewBuilder private func form(_ context: QuickAddContext, _ lookups: (projects: [ProjectItem], labels: [LabelEntity], sections: [SectionEntity])) -> some View {
        let parsed = context.preview(input.text).parsed
        let picks = input.picks
        // The task as it would be added now, which the chips show and the editors start from. Its place follows quick add's own rules.
        let home = target.projectId ?? lookups.projects.first { $0.isInbox }?.id ?? ""
        let named = parsed.projectName.flatMap { name in lookups.projects.first { $0.name.lowercased() == name.lowercased() } }
        let place = picks.projectId ?? named?.id ?? home
        let section = picks.projectId != nil ? picks.sectionId : place == home ? target.sectionId : nil
        let draft = quickAddTask(parsed, picks: picks, labels: lookups.labels, today: context.today.iso, projectId: place, sectionId: section)
        let typedReminders = [parsed.reminderAt.flatMap { localTimeToMillis($0, zone: .current) }.map(ReminderPick.at), parsed.reminderOffset.map(ReminderPick.before)].compactMap { $0 }
        // The typed ones and the picked ones, once each, as the details list shows them.
        let reminders = (typedReminders + picks.reminders.filter { !typedReminders.contains($0) }).compactMap { $0.reminder(of: draft, zone: model.zone) }
        let problem = input.problem(context)
        let format = context.dateFormat
        let date = { (value: String?) in value.flatMap(LocalDate.init(iso:)).map { dueLabel($0, today: context.today, format: format) } }

        HStack(alignment: .top, spacing: 12) {
            QuickAddField(
                text: Binding(get: { input.text }, set: { input.type(context, $0, cursor: input.cursor) }),
                context: context,
                placeholder: "Task name, e.g. Pay rent tomorrow",
                cursor: Binding(get: { input.cursor }, set: { input.moveCursor(to: $0) }),
                focusRequest: focusRequest,
                onSubmit: { add(reminders: reminders) },
                onFittedHeight: { fieldHeight = $0 }
            )
            .layoutPriority(-1)
            Button { add(reminders: reminders) } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Palette.onPrimary)
                    .frame(width: 44, height: 44)
                    .background(Palette.primary, in: .conatusMedium)
            }
            .disabled(!input.ready(context))
            .accessibilityLabel("Add task")
        }
        if let problem {
            Text(problem)
                .textStyle(.bodySmall)
                .foregroundStyle(Palette.error)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { problemHeight = $0 }
                .padding(.top, 6)
        }
        // One line that scrolls sideways, so the chips cost the height of one. The ones used most come first.
        ScrollViewReader { scroller in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if target.parentId == nil {
                        let name = lookups.sections.first { $0.id == draft.sectionId }?.name ?? lookups.projects.first { $0.id == draft.projectId }?.name ?? "Inbox"
                        QuickAddChip(symbol: "folder", value: name, name: "Project") { editor = .move }
                            .id("first")
                    }
                    QuickAddChip(symbol: "calendar", value: date(draft.dueDate), name: "Date") { editor = .date }
                        .id(target.parentId == nil ? "date" : "first")
                    QuickAddChip(symbol: "clock", value: draft.dueTime.map { timeLabel($0, use24Hour: DueText.use24Hour) }, name: "Time") { editor = .time }
                    Menu {
                        Picker("Priority", selection: Binding(get: { draft.priority }, set: { pick(TaskEdit(priority: $0), context) })) {
                            ForEach(1...4, id: \.self) { PriorityLabel(priority: $0).tag($0) }
                        }
                    } label: {
                        QuickAddChip(
                            symbol: "flag.fill", value: draft.priority < 4 ? "P\(draft.priority)" : nil, name: "Priority",
                            tint: draft.priority < 4 ? Palette.priority(draft.priority) : nil
                        )
                    }
                    let labelNames = lookups.labels.filter { draft.labelIds.contains($0.id) }.map(\.name).joined(separator: ", ")
                    QuickAddChip(symbol: "tag", value: labelNames.isEmpty ? nil : labelNames, name: "Labels") { editor = .labels }
                    QuickAddChip(symbol: "alarm", value: remindersSummary(reminders, format: format, hasTime: draft.dueTime != nil), name: "Reminders") { editor = .reminders }
                    QuickAddChip(symbol: "repeat", value: draft.recurrence.map(repeatLabel), name: "Repeats") { editor = .repeats }
                    QuickAddChip(symbol: "flag", value: date(draft.deadlineDate), name: "Deadline") { editor = .deadline }
                    Menu {
                        ForEach([15, 30, 45, 60, 90, 120, 180], id: \.self) { minutes in
                            Button(durationLabel(minutes)) { pick(TaskEdit(durationMinutes: .init(minutes)), context) }
                        }
                        if draft.durationMinutes != nil {
                            Button("No duration") { pick(TaskEdit(durationMinutes: .init(nil)), context) }
                        }
                    } label: {
                        QuickAddChip(symbol: "timer", value: draft.durationMinutes.map(durationLabel), name: "Duration")
                    }
                    let firstLine = draft.description.components(separatedBy: .newlines).first ?? ""
                    QuickAddChip(symbol: "text.alignleft", value: firstLine.isEmpty ? nil : firstLine, name: "Description") { editor = .description }
                }
            }
            .scrollClipDisabled()
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { chipsHeight = $0 }
            // Each new task starts from the first chips.
            .onChange(of: input.text.isEmpty) { _, empty in
                if empty { withAnimation { scroller.scrollTo("first", anchor: .leading) } }
            }
        }
        .padding(.top, 12)
        .sheet(item: $editor, onDismiss: { focusRequest += 1 }) { editor in
            sheet(editor, draft: draft, reminders: reminders, typedReminders: typedReminders, context: context, labels: lookups.labels)
        }
    }

    @ViewBuilder private func sheet(
        _ editor: QuickAddEditor, draft: TaskEntity, reminders: [ReminderEntity], typedReminders: [ReminderPick], context: QuickAddContext, labels: [LabelEntity]
    ) -> some View {
        let today = context.today
        switch editor {
        case .move:
            MoveSheet(ids: [], place: (draft.projectId, draft.sectionId)) { project, section in
                input.pick(context, [.project]) {
                    $0.projectId = project
                    $0.sectionId = section
                }
            }
        case .date:
            DateEditor(title: "Date", initial: draft.dueDate, clearTitle: "No date") { date in
                pick(date.map { TaskEdit(dueDate: .init($0.iso)) } ?? .noDate, context)
            }
        case .time:
            TimeEditor(initial: draft.dueTime) { time in
                // A time needs a date; when there's none, today is the natural one.
                let dateIfMissing: TaskEdit.Field<String>? = draft.dueDate == nil ? .init(today.iso) : nil
                pick(time == nil ? TaskEdit(dueTime: .init(nil)) : TaskEdit(dueDate: dateIfMissing, dueTime: .init(time)), context)
            }
        case .repeats:
            RepeatEditor(initial: draft.recurrence, date: draft.dueDate.flatMap(LocalDate.init(iso:)) ?? today) { rule in
                // A repeat without a date starts on its first day.
                let start: TaskEdit.Field<String>? = rule != nil && draft.dueDate == nil
                    ? .init((try? firstOccurrence(rule!, today: today.iso)) ?? today.iso) : nil
                pick(TaskEdit(dueDate: start, recurrence: .init(rule)), context)
            }
        case .deadline:
            DateEditor(title: "Deadline", initial: draft.deadlineDate, clearTitle: "No deadline") { date in
                pick(TaskEdit(deadlineDate: .init(date?.iso)), context)
            }
        case .labels:
            LabelsEditor(labels: labels, selected: Set(draft.labelIds)) { ids in
                // In the account's order, then any label just made in the picker.
                let known = labels.map(\.id).filter(ids.contains)
                input.pick(context, [.label]) { $0.labelIds = known + ids.subtracting(known).sorted() }
            }
        case .reminders:
            RemindersEditor(
                task: draft, reminders: reminders,
                onAdd: { pick in input.pick(context, []) { if !$0.reminders.contains(pick) { $0.reminders.append(pick) } } },
                // The one the text asks for goes with its phrase.
                onRemove: { reminder in
                    let pick = reminder.offsetMinutes.map(ReminderPick.before) ?? .at(reminder.remindAt)
                    input.pick(context, typedReminders.contains(pick) ? [.reminder] : []) { $0.reminders.removeAll { $0 == pick } }
                }
            )
        case .description:
            DescriptionEditor(initial: draft.description) { text in pick(TaskEdit(description: text), context) }
        }
    }

    /// A choice from an editor: it takes the phrases that typed the same thing out of the text.
    private func pick(_ edit: TaskEdit, _ context: QuickAddContext) {
        input.pick(context, edit.kinds) { $0.edit = $0.edit.then(edit) }
    }

    private func add(reminders: [ReminderEntity]) {
        guard let context, let next = input.submit(context) else { return }
        if !reminders.isEmpty { addedReminder = true }
        TaskActions(model).quickAdd(
            next.text, projectId: target.projectId, sectionId: target.sectionId, parentId: target.parentId,
            picks: next.picks, announce: target.parentId == nil
        )
        added += 1
    }
}

/// One of quick add's chips. [value] is what the task will get, and fills the chip; without one the
/// chip says what it's for, more quietly.
private struct QuickAddChip: View {
    let symbol: String
    let value: String?
    let name: String
    var tint: Color?
    var action: (() -> Void)?

    var body: some View {
        let color = value == nil ? Palette.onSurfaceVariant : tint ?? Palette.onSurface
        let content = HStack(spacing: 6) {
            Image(systemName: symbol).font(.icon(13))
            Text(value ?? name).textStyle(.bodyMedium).lineLimit(1).frame(maxWidth: 160, alignment: .leading)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 10)
        .frame(minHeight: 36)
        // The same soft fill as a recognised phrase in the text.
        .background(value == nil ? Color.clear : Palette.onSurface.opacity(0.08), in: .conatusSmall)
        .overlay {
            if value == nil { RoundedRectangle(cornerRadius: Radius.small, style: .continuous).strokeBorder(Palette.outlineVariant) }
        }
        .contentShape(.conatusSmall)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(value.map { "\(name), \($0)" } ?? name)
        if let action {
            Button(action: action) { content }.buttonStyle(.plain)
        } else {
            content
        }
    }
}
