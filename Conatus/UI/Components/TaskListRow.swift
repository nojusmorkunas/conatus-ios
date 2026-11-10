import ConatusKit
import SwiftUI

/// Where quick add puts a task: the project, section or parent it was opened from, or nowhere (Inbox, or what the text names).
struct QuickAddTarget: Hashable {
    var projectId: String?
    var sectionId: String?
    var parentId: String?
    /// "Inbox", a project's or a section's name, for the sheet's heading.
    var into: String?
}

/// The sheets a layout shows. One at a time; task details bring their own editors.
enum LayoutSheet: Identifiable, Hashable {
    case task(String)
    case reschedule(Set<String>)
    case pickDate(Set<String>)
    case move(Set<String>)
    case quickAdd(QuickAddTarget)
    case changes
    case newProject
    case newLabel
    case editProject(String)
    case editLabel(String)
    case archivedProjects
    case projectComments(String)

    var id: String {
        switch self {
        case let .task(id): "task-\(id)"
        case let .reschedule(ids): "reschedule-\(ids.sorted().joined(separator: ","))"
        case let .pickDate(ids): "pick-\(ids.sorted().joined(separator: ","))"
        case let .move(ids): "move-\(ids.sorted().joined(separator: ","))"
        case let .quickAdd(target): "add-\(target.projectId ?? "")-\(target.sectionId ?? "")-\(target.parentId ?? "")"
        case .changes: "changes"
        case .newProject: "new-project"
        case .newLabel: "new-label"
        case let .editProject(id): "edit-project-\(id)"
        case let .editLabel(id): "edit-label-\(id)"
        case .archivedProjects: "archived"
        case let .projectComments(id): "comments-\(id)"
        }
    }
}

/// A pushed page: a project, a label, Completed or Trash.
enum Page: Hashable {
    case project(String)
    case label(String)
    case completed
    case trash
}

/// The layout's sheet and navigation, shared by everything in it.
@MainActor @Observable
final class Router {
    var sheet: LayoutSheet?
    /// How the layout opens a task's details; nil shows them in a sheet.
    @ObservationIgnored var openTask: ((String) -> Void)?
    /// A sheet to show once the one on screen has gone, such as Pick a date after Reschedule.
    var next: LayoutSheet?

    func open(_ sheet: LayoutSheet) {
        if self.sheet == nil { self.sheet = sheet } else {
            next = sheet
            self.sheet = nil
        }
    }

    func show(task id: String) {
        if let openTask { openTask(id) } else { open(.task(id)) }
    }

    func dismissed() {
        if let next {
            self.next = nil
            Task {
                try? await Task.sleep(for: .milliseconds(350))
                sheet = next
            }
        }
    }
}

/// A task row in a List, with what every layout's Comfortable-style list does: tap to open,
/// swipe right to complete and left to reschedule, long press for a menu that starts selecting.
struct TaskListRow: View {
    let row: TaskRow
    let today: LocalDate
    var showProject = true
    var depth = 0
    /// In a project's list a top-level task can be dragged to another place.
    var draggable = false

    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.rowStyle) private var style
    @Environment(InlineDetails.self) private var inline: InlineDetails?

    var body: some View {
        let actions = TaskActions(model)
        let selecting = model.selection.active
        let canDrag = draggable && !selecting
        let toggle: (Bool) -> Void = { on in if on { actions.complete(row.id) } else { actions.reopen(row.id) } }
        content(toggle: toggle)
            .background(Palette.background)
            .onTapGesture {
                if selecting {
                    if !row.done { model.selection.toggle(row.id) }
                } else if style == .compact, let inline {
                    inline.toggle(row.id)
                } else {
                    router.show(task: row.id)
                }
            }
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                if !row.done && !selecting {
                    Button { actions.complete(row.id) } label: { Label("Complete", systemImage: "checkmark") }
                        .tint(Palette.today)
                }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                if !selecting && !row.done {
                    Button { router.open(.reschedule([row.id])) } label: { Label("Reschedule", systemImage: "calendar") }
                        .tint(Palette.tomorrow)
                }
            }
            // A context menu stops the list from starting a drag, so a row that can be dragged has
            // none. As on Android, its long press belongs to the drag, and selects when let go in place.
            .contextMenu { if !canDrag { menuItems } }
            .gesture(LetGoInPlace(enabled: canDrag) { if !row.done { model.selection.select(row.id) } })
            .accessibilityAction(named: "Select") { if !row.done { model.selection.select(row.id) } }
            .accessibilityAction(named: row.done ? "Reopen" : "Complete") {
                if row.done { actions.reopen(row.id) } else { actions.complete(row.id) }
            }
            .accessibilityAction(named: "Reschedule") { router.open(.reschedule([row.id])) }
            .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 0))
            .listRowSeparator(.hidden)
            .listRowBackground(Palette.background)
    }

    @ViewBuilder private func content(toggle: @escaping (Bool) -> Void) -> some View {
        let selected = model.selection.contains(row.id)
        switch style {
        case .comfortable:
            TaskRowView(row: row, today: today, showProject: showProject, depth: depth, selected: selected, onToggle: toggle)
        case .compact:
            VStack(alignment: .leading, spacing: 0) {
                CompactRowView(row: row, today: today, depth: depth, selected: selected, onToggle: toggle)
                if inline?.expanded == row.id {
                    InlineTaskDetails(taskId: row.id).transition(.opacity)
                }
            }
        case .web:
            WebRowView(row: row, today: today, showProject: showProject, depth: depth, selected: selected, onToggle: toggle) {
                AnyView(
                    Menu { menuItems } label: {
                        Image(systemName: "ellipsis").foregroundStyle(Palette.onSurfaceVariant).frame(width: 40, height: 40)
                    }
                    .accessibilityLabel("Options for \(row.title)")
                )
            }
        }
    }

    @ViewBuilder private var menuItems: some View {
        let actions = TaskActions(model)
        if !row.done {
            Button { model.selection.select(row.id) } label: { Label("Select", systemImage: "checkmark.circle") }
            Divider()
            Button { actions.complete(row.id) } label: { Label("Complete", systemImage: "checkmark") }
        } else {
            Button { actions.reopen(row.id) } label: { Label("Reopen", systemImage: "arrow.uturn.backward") }
        }
        Button { router.open(.reschedule([row.id])) } label: { Label("Reschedule", systemImage: "calendar") }
        Menu {
            ForEach(1...4, id: \.self) { priority in
                Button("Priority \(priority)") { actions.prioritize([row.id], priority) }
            }
        } label: { Label("Priority", systemImage: "flag") }
        Button { router.open(.move([row.id])) } label: { Label("Move to…", systemImage: "folder") }
        Divider()
        Button(role: .destructive) { actions.delete(row.id) } label: { Label("Delete", systemImage: "trash") }
    }
}

/// A long press that ends where it began, as opposed to one that went on to drag the row.
private struct LetGoInPlace: UIGestureRecognizerRepresentable {
    let enabled: Bool
    let action: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let recognizer = UILongPressGestureRecognizer()
        recognizer.minimumPressDuration = 0.5
        recognizer.allowableMovement = .greatestFiniteMagnitude
        recognizer.cancelsTouchesInView = false
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        recognizer.isEnabled = enabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        let at = recognizer.location(in: nil)
        switch recognizer.state {
        case .began:
            context.coordinator.start = at
        case .ended:
            if hypot(at.x - context.coordinator.start.x, at.y - context.coordinator.start.y) < 10 { action() }
        default:
            break
        }
    }

    /// Alongside the list's own gestures, so scrolling and dragging carry on as they would without it.
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var start = CGPoint.zero

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}

/// Below the layout while tasks are selected: how many, and what can be done to all of them.
struct SelectionBar: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if model.selection.active {
            let ids = model.selection.ids
            let actions = TaskActions(model)
            VStack(spacing: 0) {
                Rectangle().fill(Palette.outlineVariant).frame(height: 1)
                HStack(spacing: 4) {
                    Button { model.selection.clear() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Clear the selection")
                        .frame(width: 44, height: 44)
                    Text("\(ids.count) selected").textStyle(.labelLarge).frame(maxWidth: .infinity, alignment: .leading)
                    bar("checkmark", "Complete") { actions.completeAll(ids); model.selection.clear() }
                    bar("calendar", "Reschedule") { router.open(.reschedule(ids)) }
                    bar("folder", "Move") { router.open(.move(ids)) }
                    Menu {
                        ForEach(1...4, id: \.self) { priority in
                            Button("Priority \(priority)") { actions.prioritize(ids, priority); model.selection.clear() }
                        }
                    } label: { Image(systemName: "flag").frame(width: 44, height: 44) }
                    .accessibilityLabel("Priority")
                    bar("trash", "Delete") { actions.deleteAll(ids); model.selection.clear() }
                        .foregroundStyle(Palette.error)
                }
                .foregroundStyle(Palette.onSurface)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
            }
            .background(Palette.sheet)
            .transition(reduceMotion ? .opacity : .move(edge: .bottom))
        }
    }

    private func bar(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 44, height: 44) }
            .accessibilityLabel(label)
    }
}

/// Quick choices for moving tasks to another day: the left swipe and the Reschedule buttons.
struct RescheduleSheet: View {
    let ids: Set<String>
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let today = model.today
        // The coming Saturday, or the one after if today is the weekend.
        var weekend = today.plusDays(1)
        while weekend.dayOfWeek != .saturday { weekend = weekend.plusDays(1) }
        let options: [(String, LocalDate)] = [("Today", today), ("Tomorrow", today.plusDays(1)), ("This weekend", weekend), ("Next week", today.plusDays(7))]
        return VStack(alignment: .leading, spacing: 0) {
            Text(ids.count > 1 ? "Reschedule \(ids.count) tasks" : "Reschedule")
                .textStyle(.titleLarge)
                .padding(.horizontal, 20)
                .padding(.top, 24)
                .padding(.bottom, 8)
                .accessibilityAddTraits(.isHeader)
            ForEach(options, id: \.0) { label, date in
                option("calendar", label, dueLabel(date, today: today) == label ? nil : dueLabel(date, today: today)) { pick(date) }
            }
            option("calendar.badge.plus", "Pick a date", nil) {
                router.next = .pickDate(ids)
                dismiss()
            }
            option("text.alignleft", "No date", nil) { pick(nil) }
            Spacer(minLength: 0)
        }
        .presentationDetents([.medium])
        .presentationBackground(Palette.sheet)
    }

    private func pick(_ date: LocalDate?) {
        TaskActions(model).reschedule(ids, to: date)
        model.selection.clear()
        dismiss()
    }

    private func option(_ symbol: String, _ label: String, _ detail: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: symbol).foregroundStyle(Palette.onSurfaceVariant).frame(width: 22)
                Text(label).textStyle(.bodyLarge).foregroundStyle(Palette.onSurface)
                Spacer()
                if let detail { Text(detail).textStyle(.bodyMedium).foregroundStyle(Palette.onSurfaceVariant) }
            }
            .padding(.horizontal, 20)
            .frame(minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Just the date picker, for Pick a date from the reschedule sheet.
struct PickDateSheet: View {
    let ids: Set<String>
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var date = Date()

    var body: some View {
        NavigationStack {
            DatePicker("Date", selection: $date, displayedComponents: .date)
                .datePickerStyle(.graphical)
                .padding(.horizontal)
                .navigationTitle("Pick a date")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") {
                            TaskActions(model).reschedule(ids, to: LocalDate.today(in: .current, now: date))
                            model.selection.clear()
                            dismiss()
                        }
                    }
                }
        }
        .presentationDetents([.medium, .large])
        .tint(Palette.primary)
    }
}
