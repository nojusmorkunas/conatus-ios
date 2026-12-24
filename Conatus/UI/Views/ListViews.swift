import ConatusKit
import SwiftUI

// The pieces of Today, Upcoming, the calendar, search, Completed and Trash that every layout shares.
// Each reads only the phone's database, so they work the same offline and without a server.

/// The one place sync speaks up in a list: tasks changed here and elsewhere, and changes the
/// server turned down. Nothing shows while changes are on their way or the phone is offline.
struct ChangesNotice: View {
    let conflicts: Int
    let failed: Int
    let onReview: () -> Void

    var body: some View {
        if conflicts + failed > 0 {
            let text = if failed == 0 {
                conflicts == 1 ? "1 task was changed on another device too" : "\(conflicts) tasks were changed on another device too"
            } else if conflicts == 0 {
                failed == 1 ? "1 change couldn't sync" : "\(failed) changes couldn't sync"
            } else {
                "\(conflicts + failed) changes need a decision"
            }
            Button(action: onReview) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle")
                    Text(text).textStyle(.bodyMedium).frame(maxWidth: .infinity, alignment: .leading)
                    Text("Review").textStyle(.labelLarge)
                }
                .foregroundStyle(Palette.error)
                .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows what needs a decision")
        }
    }
}

/// A date's heading: "Today", "Tomorrow", a weekday or a date, with the date beside it when that adds anything.
/// [past] days, such as completions, say "Yesterday" and name the weekdays before today.
struct DayHeading: View {
    let date: LocalDate
    let today: LocalDate
    var count: Int?
    var rule = false
    var past = false

    @Environment(\.datePrefs) private var datePrefs

    var body: some View {
        let label = past ? pastDateLabel(date, today: today, format: datePrefs.format) : dueLabel(date, today: today, format: datePrefs.format)
        let full = formatDate(date, format: datePrefs.format)
        HStack(spacing: 6) {
            SectionHeading(title: label, count: count, rule: rule)
            if !rule && full != label {
                Text(full).textStyle(.bodyMedium).foregroundStyle(Palette.onSurfaceVariant).lineLimit(1)
            }
        }
    }
}

/// "Thursday 29 October 2026" in the phone's language, for VoiceOver.
func spokenDate(_ date: LocalDate) -> String {
    let formatter = DateFormatter()
    formatter.setLocalizedDateFormatFromTemplate("EEEEdMMMMyyyy")
    formatter.timeZone = TimeZone(identifier: "UTC")
    return formatter.string(from: date.startOfDay(in: TimeZone(identifier: "UTC")!))
}

/// "Thursday 29.10.2026": the weekday in the phone's language, then the date in the account's format.
func weekdayAndDate(_ date: LocalDate, format: String) -> String {
    Calendar.current.weekdaySymbols[date.weekday] + " " + formatDate(date, format: format)
}

/// A plain list in the app's colours, as every layout's lists are.
struct ConatusList<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        List { content }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Palette.background)
            .environment(\.defaultMinListRowHeight, 1)
    }
}

extension View {
    /// A list row that isn't a task: a heading, a message, a notice.
    func plainRow(top: CGFloat = 0, bottom: CGFloat = 0) -> some View {
        listRowInsets(EdgeInsets(top: top, leading: 16, bottom: bottom, trailing: 16))
            .listRowSeparator(.hidden)
            .listRowBackground(Palette.background)
    }
}

// MARK: Today

struct TodayList: View {
    var showDate = true
    var rule = false

    private struct QueryKey: Equatable {
        let today: LocalDate
        let keptIds: [String]
    }

    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.rowStyle) private var style
    @State private var state: TodayState?

    var body: some View {
        let kept = style == .compact ? model.keptToday : [:]
        ConatusList {
            if showDate {
                Text(weekdayAndDate(model.today, format: model.datePrefs.format))
                    .textStyle(.bodyLarge)
                    .foregroundStyle(Palette.onSurfaceVariant)
                    .plainRow(bottom: 8)
            }
            if let state {
                ChangesNotice(conflicts: state.conflicts.count, failed: state.failed.count) { router.open(.changes) }.plainRow()
                if state.overdue.isEmpty && state.dueToday.isEmpty {
                    ListMessage(text: ready ? "Nothing due today." : "Getting your tasks from the server.")
                        .frame(minHeight: 320)
                        .plainRow()
                } else {
                    if !state.overdue.isEmpty {
                        Section {
                            ForEach(state.overdue) { TaskListRow(row: $0, today: state.today, keepCompleted: style == .compact) }
                        } header: {
                            SectionHeading(title: "Overdue", count: state.overdue.filter { !$0.done }.count, rule: rule).plainRow()
                        }
                    }
                    Section {
                        ForEach(state.dueToday) { TaskListRow(row: $0, today: state.today, keepCompleted: style == .compact) }
                    } header: {
                        SectionHeading(title: "Today", count: state.dueToday.filter { !$0.done }.count, rule: rule).plainRow()
                    }
                }
            }
            Color.clear.frame(height: 16).plainRow()
        }
        .refreshable { await model.refresh() }
        .observing(
            model.db,
            id: QueryKey(today: model.today, keptIds: Array(kept.keys).sorted()),
            { [today = model.today, kept] db in try TodayState.fetch(db, today: today, kept: kept) }
        ) { state = $0 }
    }

    /// False only while a newly connected phone waits for its first sync.
    private var ready: Bool { model.lastSyncAt != nil || !model.session.isSignedIn }
}

// MARK: Upcoming

struct UpcomingList: View {
    @Binding var calendar: Bool
    var rule = false

    @Environment(AppModel.self) private var model
    @State private var state: UpcomingState?
    @State private var month: YearMonth?
    @State private var selected: LocalDate?

    var body: some View {
        let today = model.today
        let shownMonth = month ?? YearMonth(today)
        let day = selected ?? today
        ConatusList {
            if let state {
                if calendar {
                    MonthGrid(month: shownMonth, today: today, selected: day, weekStart: model.datePrefs.weekStart, counts: state.counts) { date in
                        selected = date
                        month = YearMonth(date)
                    } onMonth: { month = $0 }
                    .plainRow(top: 4, bottom: 8)
                    Section {
                        if state.selectedRows.isEmpty {
                            ListMessage(text: "Nothing on this day.").plainRow()
                        }
                        ForEach(state.selectedRows) { TaskListRow(row: $0, today: today) }
                    } header: {
                        DayHeading(date: day, today: today, count: state.selectedRows.count, rule: rule).plainRow()
                    }
                } else if state.days.isEmpty {
                    ListMessage(text: "Nothing coming up.").frame(minHeight: 320).plainRow()
                } else {
                    ForEach(state.days) { group in
                        Section {
                            ForEach(group.rows) { TaskListRow(row: $0, today: today) }
                        } header: {
                            DayHeading(date: group.date, today: today, count: group.rows.count, rule: rule).plainRow()
                        }
                    }
                }
            }
            Color.clear.frame(height: 16).plainRow()
        }
        .refreshable { await model.refresh() }
        .observing(model.db, id: [today.iso, shownMonth.atDay(1).iso, day.iso, "\(model.datePrefs.weekStart.rawValue)"], { [weekStart = model.datePrefs.weekStart] db in
            try UpcomingState.fetch(db, today: today, month: shownMonth, weekStart: weekStart, selected: day)
        }) { state = $0 }
    }
}

/// A month as weeks, with a dot under each date that has tasks: one to three, by how many.
struct MonthGrid: View {
    let month: YearMonth
    let today: LocalDate
    let selected: LocalDate?
    let weekStart: DayOfWeek
    /// Tasks on each date, for Upcoming. Nil for a date picker, which shows none.
    var counts: [LocalDate: Int]?
    let onPick: (LocalDate) -> Void
    let onMonth: (YearMonth) -> Void

    var body: some View {
        let start = monthGridStart(month, weekStart: weekStart)
        let symbols = Calendar.current.veryShortStandaloneWeekdaySymbols
        VStack(spacing: 6) {
            HStack {
                Button { onMonth(month.plusMonths(-1)) } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                    .accessibilityLabel("Previous month")
                Spacer()
                Text(monthTitle).textStyle(.titleMedium)
                Spacer()
                Button { onMonth(month.plusMonths(1)) } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                    .accessibilityLabel("Next month")
            }
            .buttonStyle(.plain)
            HStack(spacing: 0) {
                ForEach(0..<7, id: \.self) { column in
                    Text(symbols[(weekStart.rawValue % 7 + column) % 7])
                        .textStyle(.labelMedium)
                        .foregroundStyle(Palette.onSurfaceVariant)
                        .frame(maxWidth: .infinity)
                }
            }
            ForEach(0..<6, id: \.self) { week in
                HStack(spacing: 0) {
                    ForEach(0..<7, id: \.self) { column in
                        cell(start.plusDays(week * 7 + column))
                    }
                }
            }
        }
        .gesture(DragGesture(minimumDistance: 30).onEnded { value in
            if value.translation.width < -40 { onMonth(month.plusMonths(1)) }
            if value.translation.width > 40 { onMonth(month.plusMonths(-1)) }
        })
    }

    private var monthTitle: String {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMMMyyyy")
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: month.atDay(1).startOfDay(in: TimeZone(identifier: "UTC")!))
    }

    private func cell(_ date: LocalDate) -> some View {
        let inMonth = date.month == month.month
        let isSelected = date == selected
        let count = counts?[date] ?? 0
        return Button { onPick(date) } label: {
            VStack(spacing: 3) {
                Text("\(date.day)")
                    .textStyle(.bodyLarge)
                    .foregroundStyle(isSelected ? Palette.onPrimary : inMonth ? Palette.onSurface : Palette.onSurfaceVariant)
                    .frame(width: 38, height: 38)
                    .background {
                        if isSelected {
                            Circle().fill(Palette.primary)
                        } else if date == today {
                            Circle().strokeBorder(Palette.outline, lineWidth: 1.5)
                        }
                    }
                HStack(spacing: 3) {
                    ForEach(0..<min(3, count), id: \.self) { _ in
                        Circle().fill(Palette.onSurfaceVariant).frame(width: 4, height: 4)
                    }
                }
                .frame(height: 4)
            }
            .frame(maxWidth: .infinity, minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(spokenDate(date) + (counts == nil ? "" : count == 0 ? ", no tasks" : count == 1 ? ", 1 task" : ", \(count) tasks"))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: Search

let searchPrompt = "Tasks, projects, labels and filters"

struct SearchResults: View {
    let query: String
    let onOpen: (Page) -> Void

    @Environment(AppModel.self) private var model
    @State private var state = SearchState.empty

    var body: some View {
        let today = model.today
        ConatusList {
            if query.trimmingCharacters(in: .whitespaces).isEmpty {
                ListMessage(text: "Search task names and descriptions, projects, labels and filters.").frame(minHeight: 240).plainRow()
            } else if state.isEmpty {
                ListMessage(text: "Nothing matches “\(query)”.").frame(minHeight: 240).plainRow()
            } else {
                ForEach(state.projects) { project in
                    DirectoryLine(name: project.name, symbol: projectSymbol(project.icon, inbox: project.isInbox), tint: Hue(name: project.color).dot, count: nil) { onOpen(.project(project.id)) }
                }
                ForEach(state.labels) { label in
                    DirectoryLine(name: label.name, symbol: "tag", tint: Hue(name: label.color).dot, count: nil) { onOpen(.label(label.id)) }
                }
                ForEach(state.filters) { filter in
                    DirectoryLine(name: filter.name, symbol: filterSymbol, tint: Palette.onSurfaceVariant, count: nil) { onOpen(.filter(filter.id)) }
                }
                if !state.open.isEmpty {
                    Section {
                        ForEach(state.open) { TaskListRow(row: $0, today: today) }
                    } header: { SectionHeading(title: "Tasks", count: state.open.count).plainRow() }
                }
                if !state.done.isEmpty {
                    Section {
                        ForEach(state.done) { TaskListRow(row: $0, today: today) }
                    } header: { SectionHeading(title: "Completed", count: state.done.count).plainRow() }
                }
            }
            Color.clear.frame(height: 16).plainRow()
        }
        .task(id: query) {
            // The results follow a moment after the typing.
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            for await value in model.db.values({ [query] db in try SearchState.fetch(db, query: query) }) { state = value }
        }
    }
}

/// A project, a label or a view in a directory: icon, name, open count.
struct DirectoryLine: View {
    let name: String
    let symbol: String
    let tint: Color
    let count: Int?
    var depth = 0
    var selected = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: symbol).font(.icon(16)).foregroundStyle(tint).frame(minWidth: 22)
                Text(name).textStyle(.bodyLarge).foregroundStyle(Palette.onSurface).lineLimit(1)
                Spacer(minLength: 8)
                if let count { Text("\(count)").textStyle(.bodyMedium).foregroundStyle(Palette.onSurfaceVariant) }
            }
            .padding(.leading, 16 + CGFloat(depth) * 20)
            .padding(.trailing, 16)
            .frame(minHeight: 48)
            .background(selected ? Palette.surfaceContainer : Color.clear, in: .conatusSmall)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(Palette.background)
    }
}

// MARK: Completed and Trash

struct CompletedList: View {
    var rule = false
    @Environment(AppModel.self) private var model
    @State private var days: [DayGroup]?

    var body: some View {
        let today = model.today
        ConatusList {
            if let days {
                if days.isEmpty { ListMessage(text: "Nothing completed yet.").frame(minHeight: 320).plainRow() }
                ForEach(days) { group in
                    Section {
                        ForEach(group.rows) { TaskListRow(row: $0, today: today) }
                    } header: { DayHeading(date: group.date, today: today, count: nil, rule: rule, past: true).plainRow() }
                }
            }
        }
        .refreshable { await model.refresh() }
        .navigationTitle("Completed")
        .observing(model.db, id: today, { [zone = model.zone] db in try fetchCompleted(db, today: today, zone: zone) }) { days = $0 }
    }
}

struct TrashList: View {
    @Environment(AppModel.self) private var model
    @State private var state: TrashState?

    var body: some View {
        ConatusList {
            if let state {
                if state.projects.isEmpty && state.tasks.isEmpty {
                    ListMessage(text: "Trash is empty. Deleted tasks and projects stay here until they're restored.").frame(minHeight: 320).plainRow()
                }
                ForEach(state.projects) { project in
                    trashLine(project.name, detail: "Project", symbol: projectSymbol(project.icon), tint: Hue(name: project.color).dot, canRestore: true) {
                        Task { try? await model.container.lists.restoreProject(project) }
                    }
                }
                ForEach(state.tasks) { trashed in
                    trashLine(trashed.task.content, detail: trashed.project, symbol: nil, tint: Palette.muted, canRestore: trashed.canRestore) {
                        Task { try? await model.container.writes.restore(trashed.task) }
                    }
                }
            }
        }
        .navigationTitle("Trash")
        .observing(model.db, id: 0, { db in try TrashState.fetch(db) }) { state = $0 }
    }

    private func trashLine(_ title: String, detail: String?, symbol: String?, tint: Color, canRestore: Bool, restore: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            if let symbol { Image(systemName: symbol).foregroundStyle(tint).frame(width: 22) }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).textStyle(.bodyLarge).foregroundStyle(Palette.onSurface).lineLimit(2)
                if let detail { Text(detail).textStyle(.bodySmall).foregroundStyle(Palette.onSurfaceVariant) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if canRestore {
                Button("Restore", action: restore)
                    .font(.conatus(.labelLarge))
                    .buttonStyle(.bordered)
                    .tint(Palette.onSurface)
            }
        }
        .padding(.vertical, 6)
        .plainRow()
    }
}
