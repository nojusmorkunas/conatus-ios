import ConatusKit
import SwiftUI

// Project, label and filter pieces shared by the layouts: the directory, the page with its sections,
// drag and drop and the board, and the editors. Each layout brings its own frame.

/// Every project as a tree, then labels, filters, Completed, Trash and the archived projects.
struct ProjectDirectory: View {
    let onOpen: (Page) -> Void
    var selected: Page?
    /// Off when the screen's own title already says Projects.
    var showsProjectsHeading = true

    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @State private var lookups: RowLookups?

    var body: some View {
        ConatusList {
            if showsProjectsHeading { directoryHeading("Projects", add: "New project") { router.open(.newProject) } }
            if let lookups {
                ForEach(lookups.projects.inTreeOrder(), id: \.project.id) { project, depth in
                    DirectoryLine(
                        name: project.name, symbol: projectSymbol(project.icon, inbox: project.isInbox), tint: Hue(name: project.color).dot,
                        count: project.open, depth: depth, selected: selected == .project(project.id)
                    ) { onOpen(.project(project.id)) }
                }
                directoryHeading("Labels", add: "New label") { router.open(.newLabel) }
                if lookups.labels.isEmpty {
                    Text("No labels yet.").textStyle(.bodyMedium).foregroundStyle(Palette.onSurfaceVariant).plainRow(top: 4, bottom: 4)
                }
                ForEach(lookups.labels) { label in
                    DirectoryLine(name: label.name, symbol: "tag", tint: Hue(name: label.color).dot, count: nil, selected: selected == .label(label.id)) {
                        onOpen(.label(label.id))
                    }
                }
                directoryHeading("Filters", add: "New filter") { router.open(.newFilter) }
                if lookups.filters.isEmpty {
                    Text("No filters yet.").textStyle(.bodyMedium).foregroundStyle(Palette.onSurfaceVariant).plainRow(top: 4, bottom: 4)
                }
                ForEach(lookups.filters) { filter in
                    DirectoryLine(name: filter.name, symbol: filterSymbol, tint: Palette.onSurfaceVariant, count: nil, selected: selected == .filter(filter.id)) {
                        onOpen(.filter(filter.id))
                    }
                }
            }
            Rectangle().fill(Palette.outlineVariant).frame(height: 1).plainRow(top: 8, bottom: 4)
            DirectoryLine(name: "Completed", symbol: "checkmark.circle", tint: Palette.onSurfaceVariant, count: nil, selected: selected == .completed) { onOpen(.completed) }
            DirectoryLine(name: "Trash", symbol: "trash", tint: Palette.onSurfaceVariant, count: nil, selected: selected == .trash) { onOpen(.trash) }
            DirectoryLine(name: "Archived projects", symbol: "archivebox", tint: Palette.onSurfaceVariant, count: nil) { router.open(.archivedProjects) }
            Color.clear.frame(height: 16).plainRow()
        }
        .observing(model.db, id: 0, { db in try RowLookups.fetch(db) }) { lookups = $0 }
    }

    private func directoryHeading(_ title: String, add: String, action: @escaping () -> Void) -> some View {
        HStack {
            Text(title).textStyle(.titleSmall).accessibilityAddTraits(.isHeader)
            Spacer()
            Button(action: action) { Image(systemName: "plus").frame(width: 44, height: 44) }
                .buttonStyle(.plain)
                .accessibilityLabel(add)
        }
        .plainRow(top: 8)
    }
}

/// One entry of a project laid out flat: a section heading or a task, so tasks can be dragged between sections.
private enum ListEntry: Identifiable, Hashable {
    case heading(SectionEntity, count: Int)
    case task(TreeRow)

    var id: String {
        switch self {
        case let .heading(section, _): "s-" + section.id
        case let .task(row): row.task.id
        }
    }
}

/// A saved filter, wherever one is listed.
let filterSymbol = "line.3.horizontal.decrease"

/// A project, label or filter page: the list (or board) with its sections, and the options for it.
struct ListPage: View {
    let page: Page
    var showsAddButton = true
    /// Where to go when the list goes away, for a page at the root of its stack, which can't be dismissed.
    var onGone: (() -> Void)?

    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.dismiss) private var dismiss
    @State private var state: ListState?
    @State private var entries: [ListEntry] = []
    @State private var naming: SectionNaming?
    @State private var confirmingDelete = false
    @State private var deletingSection: SectionEntity?
    /// The id the server gave a list made on this phone, followed so the page stays open.
    @State private var serverId: String?

    private var projectId: String? { if case let .project(id) = page { currentId(id) } else { nil } }
    private var labelId: String? { if case let .label(id) = page { currentId(id) } else { nil } }
    private var filterId: String? { if case let .filter(id) = page { currentId(id) } else { nil } }
    private func currentId(_ id: String) -> String { serverId ?? model.container.outbox.renamedTo(id) ?? id }

    /// Everything the list is read with, so a change to any of it reads it again.
    private struct Query: Equatable {
        let projectId, labelId, filterId, me: String?
        let today: LocalDate
        let board: Set<String>
        let monthFirst: Bool
    }

    private var query: Query {
        Query(
            projectId: projectId, labelId: labelId, filterId: filterId, me: model.userId, today: model.today, board: model.boardProjects,
            monthFirst: model.datePrefs.format.hasPrefix("M")
        )
    }

    var body: some View {
        let today = model.today
        Group {
            if let state, state.board {
                BoardView(state: state) { section in
                    router.open(.quickAdd(QuickAddTarget(projectId: projectId, sectionId: section?.id)))
                }
            } else {
                ConatusList {
                    if let state { listContent(state, today: today) }
                    Color.clear.frame(height: 16).plainRow()
                }
                .refreshable { await model.refresh() }
            }
        }
        .navigationTitle(state?.title ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 8) {
                    if let project = state?.project {
                        Image(systemName: projectSymbol(project.icon, inbox: project.isInbox)).foregroundStyle(Hue(name: project.color).dot)
                    } else if let label = state?.label {
                        Image(systemName: "tag").foregroundStyle(Hue(name: label.color).dot)
                    } else if state?.filter != nil {
                        Image(systemName: filterSymbol).foregroundStyle(Palette.onSurfaceVariant)
                    }
                    Text(state?.title ?? "").textStyle(.titleMedium).lineLimit(1)
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
            }
            ToolbarItem(placement: .topBarTrailing) { menu }
        }
        .safeAreaInset(edge: .bottom, alignment: .trailing, spacing: 0) {
            if showsAddButton, projectId != nil, state?.canEdit != false, !model.selection.active {
                AddButton { router.open(.quickAdd(QuickAddTarget(projectId: projectId))) }
                    .padding(.trailing, 20)
                    .padding(.bottom, 12)
            }
        }
        .sheet(item: $naming) { naming in
            SectionNameSheet(naming: naming) { save(naming, name: $0) }
        }
        .confirmationDialog(
            "Delete section?", isPresented: Binding(get: { deletingSection != nil }, set: { if !$0 { deletingSection = nil } }),
            titleVisibility: .visible, presenting: deletingSection
        ) { section in
            Button("Cancel", role: .cancel) {}
            Button("Delete section", role: .destructive) { Task { try? await model.container.lists.deleteSection(section) } }
        } message: { section in
            Text("“\(section.name)” will be deleted and its tasks go to Trash.")
        }
        .confirmationDialog(deleteTitle, isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Cancel", role: .cancel) {}
            Button(deleteAction, role: .destructive) { deleteList() }
        } message: {
            Text(deleteMessage)
        }
        .observing(model.db, id: query, { [query] db in
            try ListState.fetch(
                db, projectId: query.projectId, labelId: query.labelId, filterId: query.filterId, today: query.today, board: query.board,
                me: query.me, monthFirst: query.monthFirst
            )
        }) { value in
            state = value
            entries = value.groups.flatMap { group in
                (group.section.map { [ListEntry.heading($0, count: group.rows.count)] } ?? []) + group.rows.map(ListEntry.task)
            }
            guard value.project == nil && value.label == nil && value.filter == nil else { return }
            // The server just created it under its own id: follow it. Otherwise the list was
            // archived, deleted, removed by a sync, or never existed here.
            if let id = page.listId, let renamed = model.container.outbox.renamedTo(id), renamed != serverId {
                serverId = renamed
            } else {
                leave()
            }
        }
    }

    private func leave() {
        if let onGone { onGone() } else { dismiss() }
    }

    @ViewBuilder private func listContent(_ state: ListState, today: LocalDate) -> some View {
        if entries.isEmpty {
            ListMessage(text: emptyMessage(state)).frame(minHeight: 240).plainRow()
        }
        ForEach(entries) { entry in
            entryRow(entry, state: state, today: today)
        }
        .onMove(perform: moveHandler)
    }

    private func emptyMessage(_ state: ListState) -> String {
        if let problem = state.filterProblem { return "This filter's query is no longer valid: \(problem)" }
        return state.filter != nil ? "No matching tasks." : state.label != nil ? "No open tasks have this label." : "No tasks here yet."
    }

    /// Only a project's tasks can be dragged; a label or filter gathers tasks from many projects.
    private var moveHandler: ((IndexSet, Int) -> Void)? {
        guard state?.canEdit == true else { return nil }
        return { source, destination in move(from: source, to: destination) }
    }

    @ViewBuilder private func entryRow(_ entry: ListEntry, state: ListState, today: LocalDate) -> some View {
        switch entry {
        case let .heading(section, count):
            sectionHeading(section, count: count, state: state)
                .moveDisabled(true)
        case let .task(tree):
            TaskListRow(row: tree.row, today: today, showProject: projectId == nil, depth: tree.depth, draggable: state.canEdit && tree.depth == 0)
                .moveDisabled(!state.canEdit || tree.depth > 0 || model.selection.active)
        }
    }

    /// The verb and noun of the delete dialog. Its title and button both repeat it.
    private var deleteAction: String {
        if state?.project != nil { return "Delete project" }
        if state?.label != nil { return "Delete label" }
        if state?.filter != nil { return "Delete filter" }
        return "Delete"
    }

    private var deleteTitle: String { deleteAction + "?" }

    private var deleteMessage: String {
        if let project = state?.project { return "“\(project.name)” goes to Trash with its sections, tasks and sub-projects. You can restore it from there." }
        if let label = state?.label { return "“\(label.name)” comes off every task that has it. The tasks stay." }
        if let filter = state?.filter { return "“\(filter.name)” will be deleted. The tasks it shows stay." }
        return ""
    }

    @ViewBuilder private var menu: some View {
        Menu {
            if let project = state?.project {
                let owner = project.access.isOwner
                if owner { Button { router.open(.editProject(project.id)) } label: { Label("Edit project", systemImage: "pencil") } }
                if model.session.isSignedIn, !project.id.isLocalId {
                    Button { router.open(.members(project.id)) } label: { Label(owner ? "Share" : "View members", systemImage: owner ? "person.badge.plus" : "person.2") }
                }
                Button { Task { try? await model.container.lists.favoriteProject(project, !project.isFavorite) } } label: {
                    Label(project.isFavorite ? "Remove from favourites" : "Add to favourites", systemImage: project.isFavorite ? "star.slash" : "star")
                }
                Button { model.setBoard(project.id, !(state?.board ?? false)) } label: {
                    Label(state?.board == true ? "Show as list" : "Show as board", systemImage: state?.board == true ? "list.bullet" : "rectangle.split.3x1")
                }
                if state?.canEdit == true {
                    Button { naming = SectionNaming(title: "New section", text: "", action: "Add", section: nil) } label: { Label("Add section", systemImage: "plus.rectangle") }
                }
                if state?.canEdit == true, let archived = state?.archivedSections, !archived.isEmpty {
                    Menu {
                        ForEach(archived) { section in
                            Button(section.name) { Task { try? await model.container.lists.archiveSection(section, false) } }
                        }
                    } label: { Label("Unarchive a section", systemImage: "archivebox") }
                }
                if model.session.isSignedIn {
                    Button { router.open(.projectComments(project.id)) } label: { Label("Comments", systemImage: "bubble.left") }
                }
                if owner && !project.isInbox {
                    Divider()
                    Button { Task { try? await model.container.lists.archiveProject(project, true); leave() } } label: { Label("Archive", systemImage: "archivebox") }
                    Button(role: .destructive) { confirmingDelete = true } label: { Label("Delete project", systemImage: "trash") }
                }
            } else if let label = state?.label {
                Button { router.open(.editLabel(label.id)) } label: { Label("Edit label", systemImage: "pencil") }
                Button(role: .destructive) { confirmingDelete = true } label: { Label("Delete label", systemImage: "trash") }
            } else if let filter = state?.filter {
                Button { router.open(.editFilter(filter.id)) } label: { Label("Edit filter", systemImage: "pencil") }
                Button(role: .destructive) { confirmingDelete = true } label: { Label("Delete filter", systemImage: "trash") }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("Options")
    }

    private func sectionHeading(_ section: SectionEntity, count: Int, state: ListState) -> some View {
        let sections = state.sections
        let index = sections.firstIndex(of: section) ?? 0
        return HStack {
            SectionHeading(title: section.name, count: count)
            if state.canEdit {
                Menu {
                    Button { router.open(.quickAdd(QuickAddTarget(projectId: projectId, sectionId: section.id))) } label: { Label("Add task", systemImage: "plus") }
                    Button { naming = SectionNaming(title: "Rename section", text: section.name, action: "Rename", section: section) } label: { Label("Rename", systemImage: "pencil") }
                    if index > 0 { Button { moveSection(section, up: true, sections: sections) } label: { Label("Move up", systemImage: "arrow.up") } }
                    if index < sections.count - 1 { Button { moveSection(section, up: false, sections: sections) } label: { Label("Move down", systemImage: "arrow.down") } }
                    Button { Task { try? await model.container.lists.archiveSection(section, true) } } label: { Label("Archive", systemImage: "archivebox") }
                    Button(role: .destructive) { deletingSection = section } label: { Label("Delete", systemImage: "trash") }
                } label: {
                    Image(systemName: "ellipsis").foregroundStyle(Palette.onSurfaceVariant).frame(width: 44, height: 36)
                }
                .accessibilityLabel("Options for \(section.name)")
            }
        }
        .padding(.top, 12)
        .plainRow()
    }

    /// Drag and drop: a top-level task moves within or between sections, its sub-tasks following.
    private func move(from source: IndexSet, to destination: Int) {
        guard let from = source.first, case let .task(moved) = entries[from], moved.depth == 0 else { return }
        var reordered = entries
        reordered.move(fromOffsets: source, toOffset: destination)
        entries = reordered
        // Regroup what's now drawn, then find where the task landed among its section's top-level tasks.
        var groups: [SectionGroup] = [SectionGroup(section: nil, rows: [])]
        for entry in reordered {
            switch entry {
            case let .heading(section, _): groups.append(SectionGroup(section: section, rows: []))
            case let .task(row): groups[groups.count - 1].rows.append(row)
            }
        }
        guard let at = placement(in: groups, taskId: moved.task.id) else { return }
        Task {
            let db = model.db
            guard let task = try? await db.read({ try $0.tasks.get(moved.task.id) }) else { return }
            let siblings = (try? await db.read { try $0.tasks.inProject(task.projectId) }) ?? []
            let before = siblings.filter { $0.parentId == nil && $0.sectionId == at.sectionId && $0.id != task.id && $0.order < task.order }.max { $0.order < $1.order }
            // Dropped back where it was: nothing to send.
            if task.sectionId == at.sectionId && task.parentId == nil && before?.id == at.after { return }
            try? await model.container.writes.place(task, sectionId: at.sectionId, parentId: nil, after: at.after, order: at.order)
        }
    }

    /// Swaps a section with the one above or below it.
    private func moveSection(_ section: SectionEntity, up: Bool, sections: [SectionEntity]) {
        guard let i = sections.firstIndex(of: section) else { return }
        let j = up ? i - 1 : i + 1
        guard sections.indices.contains(j) else { return }
        // Above the one before the target, or below the target.
        let after = up ? sections.at(j - 1) : sections[j]
        let next = up ? sections[j] : sections.at(j + 1)
        Task { try? await model.container.lists.placeSection(section, after: after?.id, order: keyBetween(after?.order, next?.order)) }
    }

    private func save(_ naming: SectionNaming, name: String) {
        Task {
            if let section = naming.section {
                try? await model.container.lists.renameSection(section, name: name)
            } else if let projectId {
                _ = try? await model.container.lists.createSection(projectId: projectId, name: name)
            }
        }
    }

    private func deleteList() {
        Task {
            if let project = state?.project { try? await model.container.lists.deleteProject(project) }
            if let label = state?.label { try? await model.container.lists.deleteLabel(label) }
            if let filter = state?.filter { try? await model.container.lists.deleteFilter(filter) }
            leave()
        }
    }
}

private struct SectionNaming: Identifiable {
    let id = UUID()
    var title: String
    var text: String
    var action: String
    var section: SectionEntity?
}

/// Names a new section or renames one.
private struct SectionNameSheet: View {
    let naming: SectionNaming
    let onSave: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String

    init(naming: SectionNaming, onSave: @escaping (String) -> Void) {
        self.naming = naming
        self.onSave = onSave
        _name = State(initialValue: naming.text)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section { NameField(name: $name, focusOnOpen: true, onDone: save) }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.sheet)
            .navigationTitle(naming.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(naming.action, action: save).disabled(!validName(name)) }
            }
        }
        .presentationDetents([.medium])
        .tint(Palette.primary)
    }

    private func save() {
        onSave(name.trimmingCharacters(in: .whitespaces))
        dismiss()
    }
}

extension Array {
    func at(_ index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

/// A project as a board: one column per section, a card per top-level task, and Add task at the
/// end of each column. Moving a task between columns is done from its details.
struct BoardView: View {
    let state: ListState
    let onAdd: (SectionEntity?) -> Void

    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router

    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(state.groups) { group in
                    if group.section != nil || !group.rows.isEmpty { column(group) }
                }
            }
            .padding(16)
        }
        .background(Palette.background)
    }

    private func column(_ group: SectionGroup) -> some View {
        let roots = group.rows.filter { $0.depth == 0 }
        return ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                SectionHeading(title: group.section?.name ?? "No section", count: roots.count)
                ForEach(roots) { tree in
                    HStack(alignment: .top, spacing: 0) {
                        TaskCheckbox(priority: tree.row.priority, checked: tree.row.done, title: tree.row.title, onToggle: state.canEdit ? { on in
                            if on { TaskActions(model).complete(tree.row.id) } else { TaskActions(model).reopen(tree.row.id) }
                        } : nil)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(tree.row.title).textStyle(.bodyMedium).foregroundStyle(Palette.onSurface).lineLimit(3)
                            TaskMeta(row: tree.row, today: state.today)
                        }
                        .padding(.vertical, 12)
                        .padding(.trailing, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .background(Palette.surfaceContainerLow, in: .conatusMedium)
                    .overlay(RoundedRectangle(cornerRadius: Radius.medium, style: .continuous).strokeBorder(Palette.outlineVariant))
                    .contentShape(.conatusMedium)
                    .onTapGesture { router.open(.task(tree.row.id)) }
                }
                if state.canEdit {
                    Button { onAdd(group.section) } label: {
                        Label("Add task", systemImage: "plus").textStyle(.bodyMedium).foregroundStyle(Palette.onSurfaceVariant)
                    }
                    .buttonStyle(.plain)
                    .frame(minHeight: 44)
                }
            }
            .frame(width: 280, alignment: .leading)
        }
        .refreshable { await model.refresh() }
    }
}

// MARK: Editors

/// The server's 13 colours as dots; the chosen one is ringed.
struct ColorPicker13: View {
    @Binding var selected: String

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 7), spacing: 10) {
            ForEach(Hue.allCases) { hue in
                Button { selected = hue.rawValue } label: {
                    Circle().fill(hue.dot).frame(width: 26, height: 26)
                        .padding(4)
                        .overlay(Circle().strokeBorder(Hue(name: selected) == hue ? Palette.onSurface : Color.clear, lineWidth: 2))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(hue.displayName)
                .accessibilityAddTraits(Hue(name: selected) == hue ? .isSelected : [])
            }
        }
    }
}

/// Creates or edits a project: name, colour, icon and the project it sits under.
struct ProjectEditor: View {
    let projectId: String?
    var onCreated: ((ProjectEntity) -> Void)?

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var color = "gray"
    @State private var icon: String?
    @State private var parentId: String?
    @State private var projects: [ProjectEntity] = []
    @State private var original: ProjectEntity?

    var body: some View {
        NavigationStack {
            Form {
                Section { NameField(name: $name, focusOnOpen: projectId == nil, onDone: save) }
                Section("Colour") { ColorPicker13(selected: $color).padding(.vertical, 4) }
                Section("Icon") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 12) {
                        iconButton(nil, "folder")
                        ForEach(projectIconPresets) { preset in iconButton(preset.value, preset.symbol) }
                    }
                    .padding(.vertical, 4)
                }
                Section("Parent project") {
                    Picker("Parent", selection: $parentId) {
                        Text("None").tag(String?.none)
                        ForEach(parents) { project in Text(project.name).tag(Optional(project.id)) }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.sheet)
            .navigationTitle(projectId == nil ? "New project" : "Edit project")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(projectId == nil ? "Add" : "Save") { save() }
                        .disabled(!validName(name))
                }
            }
        }
        .tint(Palette.primary)
        .task {
            let all = (try? await model.db.read { try $0.projects.all() }) ?? []
            projects = all
            if let projectId, let project = all.first(where: { $0.id == projectId }) {
                original = project
                name = project.name
                color = project.color
                icon = project.icon
                parentId = project.parentId
            }
        }
    }

    /// Projects it can sit under: not itself, its own sub-projects, the Inbox, someone else's or archived ones.
    private var parents: [ProjectEntity] {
        var excluded: Set<String> = []
        if let projectId {
            excluded.insert(projectId)
            var level = [projectId]
            while !level.isEmpty {
                let next = projects.filter { $0.parentId.map(level.contains) ?? false }.map(\.id)
                excluded.formUnion(next)
                level = next
            }
        }
        return projects.filter { !$0.isInbox && !$0.isArchived && $0.access.isOwner && $0.deletedAt == nil && !excluded.contains($0.id) }
    }

    private func iconButton(_ value: String?, _ symbol: String) -> some View {
        Button { icon = value } label: {
            Image(systemName: symbol)
                .font(.system(size: 18))
                .foregroundStyle(Hue(name: color).dot)
                .frame(width: 40, height: 40)
                .background(icon == value ? Palette.surfaceContainerHighest : Color.clear, in: .conatusSmall)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(projectIconPresets.first { $0.value == value }?.label ?? "Folder")
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        Task {
            if let original {
                try? await model.container.lists.editProject(original, name: trimmed, color: color, icon: icon, parentId: parentId)
            } else if let created = try? await model.container.lists.createProject(name: trimmed, color: color, icon: icon, parentId: parentId) {
                onCreated?(created)
            }
            dismiss()
        }
    }
}

/// Creates or edits a label: name and colour.
struct LabelEditor: View {
    let labelId: String?

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var color = "gray"
    @State private var original: LabelEntity?

    var body: some View {
        NavigationStack {
            Form {
                Section { NameField(name: $name, focusOnOpen: labelId == nil, capitalization: .never, onDone: save) }
                Section("Colour") { ColorPicker13(selected: $color).padding(.vertical, 4) }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.sheet)
            .navigationTitle(labelId == nil ? "New label" : "Edit label")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(labelId == nil ? "Add" : "Save", action: save)
                        .disabled(!validName(name))
                }
            }
        }
        .presentationDetents([.medium])
        .tint(Palette.primary)
        .task {
            if let labelId, let label = try? await model.db.read({ try $0.labels.get(labelId) }) {
                original = label
                name = label.name
                color = label.color
            }
        }
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        Task {
            if let original {
                try? await model.container.lists.editLabel(original, name: trimmed, color: color)
            } else {
                _ = try? await model.container.lists.createLabel(name: trimmed, color: color)
            }
            dismiss()
        }
    }
}

/// Creates or edits a saved filter: its name and its query, with what's wrong with the query while it doesn't read.
struct FilterEditor: View {
    let filterId: String?

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var query = ""
    @State private var original: FilterEntity?

    var body: some View {
        NavigationStack {
            Form {
                Section { NameField(name: $name, focusOnOpen: filterId == nil, onDone: save) }
                Section("Query") {
                    VStack(alignment: .leading, spacing: 4) {
                        TextField("p1 & (today | overdue)", text: $query)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                            .onSubmit(save)
                            .accessibilityLabel("Query")
                        LimitNotice(problem)
                    }
                }
            }
            .animation(.snappy, value: problem)
            .scrollContentBackground(.hidden)
            .background(Palette.sheet)
            .navigationTitle(filterId == nil ? "New filter" : "Edit filter")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(filterId == nil ? "Add" : "Save", action: save).disabled(!ready) }
            }
        }
        .presentationDetents([.medium])
        .tint(Palette.primary)
        .task {
            if let filterId, let filter = try? await model.db.read({ try $0.filters.get(filterId) }) {
                original = filter
                name = filter.name
                query = filter.query
            }
        }
    }

    private var ready: Bool { validName(name) && !query.trimmingCharacters(in: .whitespaces).isEmpty && problem == nil }

    /// Why the query doesn't read, or nil when it does or there's none yet.
    private var problem: String? {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        do { _ = try parseFilter(query) } catch { return error.message.prefix(1).uppercased() + error.message.dropFirst() }
        return tooLong(query, limit: MaxLength.filter)
    }

    private func save() {
        guard ready else { return }
        let name = name.trimmingCharacters(in: .whitespaces)
        let query = query.trimmingCharacters(in: .whitespaces)
        Task {
            if let original {
                try? await model.container.lists.editFilter(original, name: name, query: query)
            } else {
                try? await model.container.lists.createFilter(name: name, query: query)
            }
            dismiss()
        }
    }
}

/// Archived projects, each with Unarchive. With a server, only those archived on this phone show here.
struct ArchivedProjectsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var projects: [ProjectEntity] = []

    var body: some View {
        NavigationStack {
            List {
                if projects.isEmpty {
                    Text(model.session.isSignedIn ? "No projects archived on this device. Projects archived elsewhere are on the web." : "No archived projects.")
                        .textStyle(.bodyMedium).foregroundStyle(Palette.onSurfaceVariant)
                }
                ForEach(projects) { project in
                    HStack {
                        Image(systemName: projectSymbol(project.icon)).foregroundStyle(Hue(name: project.color).dot)
                        Text(project.name).textStyle(.bodyLarge)
                        Spacer()
                        Button("Unarchive") { Task { try? await model.container.lists.archiveProject(project, false) } }
                            .buttonStyle(.bordered)
                    }
                }
            }
            .navigationTitle("Archived projects")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .tint(Palette.primary)
        .observing(model.db, id: 0, { db in try db.projects.all().filter { $0.isArchived && $0.deletedAt == nil } }) { projects = $0 }
    }
}

/// Moves tasks to a project or one of its sections.
struct MoveSheet: View {
    let ids: Set<String>
    /// Quick add's own: where its task would go now, and what to do with a choice, since there's no task to move yet.
    var place: (projectId: String, sectionId: String?)?
    var onPick: ((String, String?) -> Void)?

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var lookups: RowLookups?
    @State private var sections: [SectionEntity] = []
    @State private var current: (projectId: String, sectionId: String?)?

    var body: some View {
        NavigationStack {
            List {
                if let lookups {
                    // Only where the user may add tasks.
                    ForEach(lookups.projects.filter(\.access.canEdit).inTreeOrder(), id: \.project.id) { project, depth in
                        option(project.name, symbol: projectSymbol(project.icon, inbox: project.isInbox), tint: Hue(name: project.color).dot, depth: depth,
                               selected: current?.projectId == project.id && current?.sectionId == nil) {
                            move(project.id, nil)
                        }
                        ForEach(sections.filter { $0.projectId == project.id }) { section in
                            option(section.name, symbol: "text.alignleft", tint: Palette.onSurfaceVariant, depth: depth + 1,
                                   selected: current?.projectId == project.id && current?.sectionId == section.id) {
                                move(project.id, section.id)
                            }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .navigationTitle(onPick != nil ? "Project" : ids.count > 1 ? "Move \(ids.count) tasks" : "Move to")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .tint(Palette.primary)
        .task {
            let ids = ids
            let read = try? await model.db.read { db -> (RowLookups, [SectionEntity], [TaskEntity]) in
                (try RowLookups.fetch(db), try db.sections.open(), try db.tasks.byIds(Array(ids)))
            }
            guard let read else { return }
            lookups = read.0
            sections = read.1
            if let place {
                current = place
                return
            }
            // Where they are now, if they're together.
            if let first = read.2.first, read.2.allSatisfy({ $0.projectId == first.projectId && $0.sectionId == first.sectionId }) {
                current = (first.projectId, first.sectionId)
            }
        }
    }

    private func option(_ name: String, symbol: String, tint: Color, depth: Int, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol).foregroundStyle(tint).frame(width: 22)
                Text(name).textStyle(.bodyLarge).foregroundStyle(Palette.onSurface)
                Spacer()
                if selected { Image(systemName: "checkmark").foregroundStyle(Palette.onSurface) }
            }
            .padding(.leading, CGFloat(depth) * 20)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func move(_ projectId: String, _ sectionId: String?) {
        if let onPick {
            onPick(projectId, sectionId)
            return dismiss()
        }
        TaskActions(model).move(ids, projectId: projectId, sectionId: sectionId)
        model.selection.clear()
        dismiss()
    }
}
