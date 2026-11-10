import ConatusKit
import SwiftUI

/// The Comfortable layout (Thumb on Android): tabs at the bottom, a + button above them, large
/// titles, roomy rows, swipe right to complete and left to reschedule, details in a sheet.
struct ComfortableLayout: View {
    enum Tab: Hashable { case today, upcoming, projects, search }

    @Environment(AppModel.self) private var model
    @State private var router = Router()
    @State private var tab: Tab = .today
    @State private var paths: [Tab: NavigationPath] = [:]
    @State private var calendar = false
    @State private var query = ""

    var body: some View {
        TabView(selection: $tab) {
            SwiftUI.Tab("Today", systemImage: "sun.max", value: Tab.today) {
                stack(.today) {
                    TodayList()
                        .navigationTitle("Today")
                        .toolbar { settingsButton }
                }
            }
            SwiftUI.Tab("Upcoming", systemImage: "calendar", value: Tab.upcoming) {
                stack(.upcoming) {
                    UpcomingList(calendar: $calendar)
                        .navigationTitle("Upcoming")
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button { calendar.toggle() } label: { Image(systemName: calendar ? "list.bullet" : "calendar") }
                                    .accessibilityLabel(calendar ? "Show as a list" : "Show the calendar")
                            }
                            settingsButton
                        }
                }
            }
            SwiftUI.Tab("Projects", systemImage: "folder", value: Tab.projects) {
                stack(.projects) {
                    // The page's title already says Projects, so New project moves up beside it.
                    ProjectDirectory(onOpen: { open($0, in: .projects) }, showsProjectsHeading: false)
                        .navigationTitle("Projects")
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button { router.open(.newProject) } label: { Image(systemName: "folder.badge.plus") }
                                    .accessibilityLabel("New project")
                            }
                            settingsButton
                        }
                }
            }
            SwiftUI.Tab(value: Tab.search, role: .search) {
                NavigationStack(path: path(.search)) {
                    SearchResults(query: query, onProject: { open(.project($0), in: .search) }, onLabel: { open(.label($0), in: .search) })
                        .navigationTitle("Search")
                        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Tasks, projects and labels")
                        .toolbar { settingsButton }
                        .navigationDestination(for: Page.self) { page($0).modifier(LayoutChrome()) }
                        .safeAreaInset(edge: .bottom, alignment: .trailing, spacing: 0) { addButton }
                        .modifier(LayoutChrome())
                }
            }
        }
        .tint(Palette.primary)
        .environment(router)
        .modifier(LayoutSheets(router: router) { open($0, in: tab) })
        .onChange(of: model.link, initial: true) { _, link in follow(link) }
        .onChange(of: tab) { model.selection.clear() }
        .onChange(of: paths) { model.selection.clear() }
        .task {
            switch await model.claimStart() {
            case .today: tab = .today
            case .upcoming: tab = .upcoming
            case let .inbox(id): open(.project(id), in: .projects)
            case nil: break
            }
        }
    }

    private var settingsButton: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button { model.showingSettings = true } label: { Image(systemName: "gearshape") }
                .accessibilityLabel("Settings")
        }
    }

    private func path(_ tab: Tab) -> Binding<NavigationPath> {
        Binding(get: { paths[tab] ?? NavigationPath() }, set: { paths[tab] = $0 })
    }

    /// A tab's navigation, with the + button and the toast over it.
    private func stack<Content: View>(_ tab: Tab, @ViewBuilder content: () -> Content) -> some View {
        NavigationStack(path: path(tab)) {
            content()
                .navigationBarTitleDisplayMode(.large)
                .navigationDestination(for: Page.self) { page($0).modifier(LayoutChrome()) }
                .safeAreaInset(edge: .bottom, alignment: .trailing, spacing: 0) { addButton }
                .modifier(LayoutChrome())
        }
    }

    @ViewBuilder private var addButton: some View {
        if !model.selection.active {
            AddButton { router.open(.quickAdd(QuickAddTarget(into: "Inbox"))) }
                .padding(.trailing, 20)
                .padding(.bottom, 12)
        }
    }

    @ViewBuilder private func page(_ page: Page) -> some View {
        switch page {
        case .project, .label: ListPage(page: page)
        case .completed: CompletedList()
        case .trash: TrashList()
        }
    }

    private func open(_ page: Page, in tab: Tab) {
        var path = paths[tab] ?? NavigationPath()
        path.append(page)
        paths[tab] = path
        self.tab = tab
    }

    /// Opens where a notification, shortcut, the widget or a link asked to go.
    private func follow(_ link: AppLink?) {
        guard let link else { return }
        model.link = nil
        switch link {
        case let .task(id): router.open(.task(id))
        case let .project(id): open(.project(id), in: .projects)
        case .today: tab = .today
        case .upcoming: tab = .upcoming
        case .search: tab = .search
        case .quickAdd: router.open(.quickAdd(QuickAddTarget(into: "Inbox")))
        }
    }
}
