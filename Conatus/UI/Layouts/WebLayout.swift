import ConatusKit
import SwiftUI

/// The Web layout (Parity on Android): the web app on a phone, with a sidebar like its own (a
/// real sidebar on iPad, a list to go back to on iPhone), a + button for quick add, and each task's
/// details on a page of their own.
struct WebLayout: View {
    enum Place: Hashable {
        case today, upcoming, search, completed, trash
        case project(String)
        case label(String)
        case filter(String)
    }

    /// A task's details pushed as a page.
    struct TaskPage: Hashable { let id: String }

    @Environment(AppModel.self) private var model
    @State private var router = Router()
    @State private var place: Place? = .today
    @State private var path = NavigationPath()
    @State private var column = NavigationSplitViewColumn.detail
    @State private var lookups: RowLookups?
    @State private var todayCount = 0
    @State private var calendar = false

    var body: some View {
        NavigationSplitView(preferredCompactColumn: $column) {
            sidebar
                .navigationTitle("Conatus")
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { model.showingSettings = true } label: { Image(systemName: "gearshape") }.accessibilityLabel("Settings")
                    }
                }
        } detail: {
            NavigationStack(path: $path) {
                detail
                    .navigationDestination(for: TaskPage.self) { page in
                        TaskDetailView(taskId: page.id, inSheet: false).modifier(LayoutChrome())
                    }
                    .navigationDestination(for: Page.self) { page in
                        Group {
                            switch page {
                            case .project, .label, .filter: ListPage(page: page, showsAddButton: false)
                            case .completed: CompletedList()
                            case .trash: TrashList()
                            }
                        }
                        .modifier(LayoutChrome())
                    }
                    .safeAreaInset(edge: .bottom, alignment: .trailing, spacing: 0) {
                        if !model.selection.active, canAdd {
                            AddButton { router.open(.quickAdd(addTarget)) }.padding(.trailing, 20).padding(.bottom, 12)
                        }
                    }
                    .modifier(LayoutChrome())
            }
        }
        .tint(Palette.primary)
        .environment(\.rowStyle, .web)
        .environment(router)
        .modifier(LayoutSheets(router: router) { go(to: place(for: $0)) })
        .onAppear {
            router.openTask = { id in path.append(TaskPage(id: id)) }
        }
        .task {
            switch await model.claimStart() {
            case .today: place = .today
            case .upcoming: place = .upcoming
            case let .inbox(id): place = .project(id)
            case nil: break
            }
        }
        .onChange(of: place) {
            path = NavigationPath()
            model.selection.clear()
        }
        .onChange(of: path) { model.selection.clear() }
        .onChange(of: model.link, initial: true) { _, link in follow(link) }
        .observing(model.db, id: model.today, { [today = model.today] db in
            (try RowLookups.fetch(db), try db.tasks.dueBy(today.iso).count)
        }) { value in
            lookups = value.0
            todayCount = value.1
            // A list made here took the server's id: the sidebar's selection goes with it.
            let renamed = model.container.outbox.renamedTo
            switch place {
            case let .project(id): if let id = renamed(id) { place = .project(id) }
            case let .label(id): if let id = renamed(id) { place = .label(id) }
            case let .filter(id): if let id = renamed(id) { place = .filter(id) }
            default: break
            }
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        List(selection: $place) {
            Section {
                item(.today, "Today", symbol: "sun.max", count: todayCount)
                item(.upcoming, "Upcoming", symbol: "calendar")
                item(.search, "Search", symbol: "magnifyingglass")
                item(.completed, "Completed", symbol: "checkmark.circle")
                item(.trash, "Trash", symbol: "trash")
            }
            if let lookups {
                let favourites = lookups.projects.filter { $0.isFavorite }
                if !favourites.isEmpty {
                    Section("Favourites") {
                        ForEach(favourites) { project in projectItem(project, depth: 0) }
                    }
                }
                Section {
                    ForEach(lookups.projects.inTreeOrder(), id: \.project.id) { project, depth in projectItem(project, depth: depth) }
                } header: {
                    heading("Projects", add: "New project") { router.open(.newProject) }
                }
                Section {
                    ForEach(lookups.labels) { label in
                        Label {
                            Text(label.name).textStyle(.bodyMedium)
                        } icon: {
                            Image(systemName: "tag").foregroundStyle(Hue(name: label.color).dot)
                        }
                        .tag(Place.label(label.id))
                    }
                } header: {
                    heading("Labels", add: "New label") { router.open(.newLabel) }
                }
                Section {
                    ForEach(lookups.filters) { filter in
                        Label {
                            Text(filter.name).textStyle(.bodyMedium)
                        } icon: {
                            Image(systemName: filterSymbol).foregroundStyle(Palette.onSurfaceVariant)
                        }
                        .tag(Place.filter(filter.id))
                    }
                } header: {
                    heading("Filters", add: "New filter") { router.open(.newFilter) }
                }
                Section {
                    Button { router.open(.archivedProjects) } label: {
                        Label("Archived projects", systemImage: "archivebox").textStyle(.bodyMedium).foregroundStyle(Palette.onSurface)
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func item(_ value: Place, _ title: String, symbol: String, count: Int? = nil) -> some View {
        HStack {
            Label(title, systemImage: symbol).textStyle(.bodyMedium)
            Spacer()
            if let count, count > 0 { Text("\(count)").font(.conatus(.labelMedium)).foregroundStyle(Palette.onSurfaceVariant) }
        }
        .tag(value)
    }

    private func projectItem(_ project: ProjectItem, depth: Int) -> some View {
        HStack(spacing: 10) {
            ProjectIcon(project: project, size: 15)
            Text(project.name).textStyle(.bodyMedium).lineLimit(1)
            Spacer()
            if project.open > 0 { Text("\(project.open)").font(.conatus(.labelMedium)).foregroundStyle(Palette.onSurfaceVariant) }
        }
        .padding(.leading, CGFloat(depth) * 16)
        .tag(Place.project(project.id))
    }

    private func heading(_ title: String, add: String, action: @escaping () -> Void) -> some View {
        HStack {
            Text(title)
            Spacer()
            Button(action: action) { Image(systemName: "plus") }.accessibilityLabel(add)
        }
    }

    // MARK: Main area

    @ViewBuilder private var detail: some View {
        switch place ?? .today {
        case .today:
            TodayList().navigationTitle("Today").navigationBarTitleDisplayMode(.large)
        case .upcoming:
            UpcomingList(calendar: $calendar)
                .navigationTitle("Upcoming")
                .navigationBarTitleDisplayMode(.large)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { calendar.toggle() } label: { Image(systemName: calendar ? "list.bullet" : "calendar") }
                            .accessibilityLabel(calendar ? "Show as a list" : "Show the calendar")
                    }
                }
        case .search:
            SearchPage { go(to: place(for: $0)) }
        case .completed:
            CompletedList().navigationBarTitleDisplayMode(.large)
        case .trash:
            TrashList().navigationBarTitleDisplayMode(.large)
        case let .project(id):
            ListPage(page: .project(id), showsAddButton: false, onGone: { go(to: .today) }).id(id)
        case let .label(id):
            ListPage(page: .label(id), showsAddButton: false, onGone: { go(to: .today) }).id(id)
        case let .filter(id):
            ListPage(page: .filter(id), showsAddButton: false, onGone: { go(to: .today) }).id(id)
        }
    }

    /// Quick add puts a task in the project on screen, else the Inbox (or what its text names).
    private var addTarget: QuickAddTarget {
        if case let .project(id) = place, lookups?.project(id) != nil {
            return QuickAddTarget(projectId: id)
        }
        return QuickAddTarget()
    }

    /// Off in a project the user can only look at.
    private var canAdd: Bool {
        if case let .project(id) = place { return lookups?.project(id)?.access.canEdit != false }
        return true
    }

    private func place(for page: Page) -> Place {
        switch page {
        case let .project(id): .project(id)
        case let .label(id): .label(id)
        case let .filter(id): .filter(id)
        case .completed: .completed
        case .trash: .trash
        }
    }

    private func go(to place: Place) {
        self.place = place
        column = .detail
    }

    private func follow(_ link: AppLink?) {
        guard let link else { return }
        model.link = nil
        switch link {
        case let .task(id):
            column = .detail
            path.append(TaskPage(id: id))
        case let .project(id): go(to: .project(id))
        case .today: go(to: .today)
        case .upcoming: go(to: .upcoming)
        case .search: go(to: .search)
        case .quickAdd: router.open(.quickAdd(QuickAddTarget()))
        }
    }
}
