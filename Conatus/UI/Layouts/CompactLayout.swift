import ConatusKit
import SwiftUI

/// The Compact layout (Index on Android): every list is a tab along the bottom, every task one
/// line, a + button for adding, and details that open in place under the task.
struct CompactLayout: View {
    enum Tab: Hashable {
        case today, upcoming
        case project(String)
    }

    @Environment(AppModel.self) private var model
    @State private var router = Router()
    @State private var inline = InlineDetails()
    @State private var tab: Tab = .today
    @State private var path = NavigationPath()
    @State private var lookups: RowLookups?
    @State private var todayCount = 0
    @State private var calendar = false
    @State private var jumping = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NavigationStack(path: $path) {
            page
                .id(tab)
                .navigationBarTitleDisplayMode(.inline)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if !model.selection.active { tabStrip }
                }
                .modifier(LayoutChrome())
                .navigationDestination(for: Page.self) { page in
                    Group {
                        switch page {
                        case .project, .label, .filter: ListPage(page: page)
                        case .completed: CompletedList(rule: true)
                        case .trash: TrashList()
                        }
                    }
                    .modifier(LayoutChrome())
                }
                .navigationDestination(for: String.self) { _ in
                    SearchPage(onOpen: open)
                        .modifier(LayoutChrome())
                }
        }
        .environment(\.rowStyle, .compact)
        .environment(inline)
        .environment(router)
        .modifier(LayoutSheets(router: router) { open($0) })
        .sheet(isPresented: $jumping) { jumpSheet }
        .onChange(of: model.link, initial: true) { _, link in follow(link) }
        .onChange(of: tab) {
            model.selection.clear()
            model.keptToday = [:]
            inline.expanded = nil
        }
        .onChange(of: path) { model.selection.clear() }
        .observing(model.db, id: model.today, { [today = model.today] db in
            let lookups = try RowLookups.fetch(db)
            let open = try db.tasks.dueBy(today.iso).count
            return (lookups, open)
        }) { value in
            lookups = value.0
            todayCount = value.1
            // A project made here took the server's id: the tab goes with it.
            if case let .project(id) = tab, let renamed = model.container.outbox.renamedTo(id) { tab = .project(renamed) }
        }
        .task {
            switch await model.claimStart() {
            case .today: tab = .today
            case .upcoming: tab = .upcoming
            case let .inbox(id): tab = .project(id)
            case nil: break
            }
        }
    }

    // MARK: Pages

    @ViewBuilder private var page: some View {
        switch tab {
        case .today:
            TodayList(showDate: false, rule: true)
                .navigationTitle("Today")
                .toolbar { headerTools(count: todayCount) }
        case .upcoming:
            UpcomingList(calendar: $calendar, rule: true)
                .navigationTitle("Upcoming")
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { calendar.toggle() } label: { Image(systemName: calendar ? "list.bullet" : "calendar") }
                            .accessibilityLabel(calendar ? "Show as a list" : "Show the calendar")
                    }
                    headerTools(count: nil)
                }
        case let .project(id):
            ListPage(page: .project(id), showsAddButton: false, onGone: { tab = .today })
                .toolbar { headerTools(count: nil) }
        }
    }

    @ToolbarContentBuilder private func headerTools(count: Int?) -> some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button { path.append("search") } label: { Image(systemName: "magnifyingglass") }.accessibilityLabel("Search")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button { model.showingSettings = true } label: { Image(systemName: "gearshape") }.accessibilityLabel("Settings")
        }
    }

    /// In the tab strip, because floating over the list it covers the dates down the right edge.
    private var addButton: some View {
        Button { router.open(.quickAdd(addTarget)) } label: {
            Image(systemName: "plus")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(Palette.onPrimary)
                .frame(width: 40, height: 40)
                .background(Palette.primary, in: .conatusMedium)
        }
        .accessibilityLabel("Add task")
        .padding(.trailing, 8)
    }

    /// Off in a project the user can only look at.
    private var canAdd: Bool {
        if case let .project(id) = tab { return lookups?.project(id)?.access.canEdit != false }
        return true
    }

    /// The project on screen, else the Inbox (or what the task's text names).
    private var addTarget: QuickAddTarget {
        if case let .project(id) = tab, lookups?.project(id) != nil {
            return QuickAddTarget(projectId: id)
        }
        return QuickAddTarget()
    }

    // MARK: Tabs

    /// Today, Upcoming and every project, scrolling sideways, with All lists at the end.
    private var tabStrip: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Palette.outlineVariant).frame(height: 1)
            HStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            tabButton(.today, title: "Today", count: todayCount, project: nil)
                            tabButton(.upcoming, title: "Upcoming", count: nil, project: nil)
                            ForEach(lookups?.projects.inTreeOrder() ?? [], id: \.project.id) { project, _ in
                                tabButton(.project(project.id), title: project.name, count: project.open, project: project)
                            }
                        }
                        .padding(.horizontal, 8)
                    }
                    .onChange(of: tab) {
                        if reduceMotion { proxy.scrollTo(tab, anchor: .center) } else { withAnimation { proxy.scrollTo(tab, anchor: .center) } }
                    }
                    // A link can open a tab before the strip has its projects.
                    .onChange(of: lookups?.projects.count) { proxy.scrollTo(tab, anchor: .center) }
                    .onAppear { proxy.scrollTo(tab, anchor: .center) }
                }
                Button { jumping = true } label: { Image(systemName: "list.bullet").frame(width: 48, height: 48) }
                    .accessibilityLabel("All lists")
                if canAdd { addButton }
            }
            .foregroundStyle(Palette.onSurface)
        }
        .background(Palette.background)
    }

    private func tabButton(_ value: Tab, title: String, count: Int?, project: ProjectItem?) -> some View {
        let selected = tab == value
        return Button {
            tab = value
            path = NavigationPath()
        } label: {
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    if let project { ProjectIcon(project: project, size: 13) }
                    Text(title).textStyle(.labelLarge).lineLimit(1)
                    if let count, count > 0 { Text("\(count)").font(.conatus(.labelSmall)).monospacedDigit().foregroundStyle(Palette.onSurfaceVariant) }
                }
                .foregroundStyle(selected ? Palette.onSurface : Palette.onSurfaceVariant)
                Capsule().fill(selected ? Palette.onSurface : Color.clear).frame(height: 3)
            }
            .padding(.horizontal, 10)
            .padding(.top, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id(value)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// Every list at once: projects, labels, filters and the views, for lists that are far along the strip.
    private var jumpSheet: some View {
        NavigationStack {
            ProjectDirectory { page in
                jumping = false
                open(page)
            }
            .navigationTitle("All lists")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { jumping = false } } }
        }
        .environment(router)
        .presentationDetents([.medium, .large])
        .tint(Palette.primary)
    }

    // MARK: Navigation

    /// A project is a tab; a label, a filter, Completed and Trash are pages pushed over the tabs.
    private func open(_ page: Page) {
        switch page {
        case let .project(id):
            path = NavigationPath()
            tab = .project(model.container.outbox.renamedTo(id) ?? id)
        default:
            path.append(page)
        }
    }

    private func follow(_ link: AppLink?) {
        guard let link else { return }
        model.link = nil
        switch link {
        case let .task(id): router.open(.task(id))
        case let .project(id): open(.project(id))
        case .today: tab = .today; path = NavigationPath()
        case .upcoming: tab = .upcoming; path = NavigationPath()
        case .search: path.append("search")
        case .quickAdd: router.open(.quickAdd(QuickAddTarget()))
        }
    }
}

/// Search as a page of its own, for the layouts without a search tab.
struct SearchPage: View {
    let onOpen: (Page) -> Void
    @State private var query = ""

    var body: some View {
        SearchResults(query: query, onOpen: onOpen)
            .navigationTitle("Search")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: searchPrompt)
    }
}
