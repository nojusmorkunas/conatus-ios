import AppIntents
import ConatusKit
import SwiftUI
import WidgetKit

@main
struct ConatusWidgets: WidgetBundle {
    var body: some Widget {
        TodayWidget()
        AddTaskControl()
    }
}

// MARK: Today

/// What the widget shows: overdue tasks, then today's, as on Android's Glance widget.
struct TodayEntry: TimelineEntry {
    enum LoadState {
        case ready
        /// No choice made in the app yet (first launch): the widget says to open it.
        case notStarted
        /// The database couldn't be opened or read.
        case unavailable
    }

    let date: Date
    let today: LocalDate
    /// The account's date format, or the phone's own.
    var format = DatePrefs.standard.format
    let rows: [TaskRow]
    let open: Int
    let state: LoadState
}

struct TodayProvider: TimelineProvider {
    nonisolated private static let maxRows = 9

    func placeholder(in context: Context) -> TodayEntry {
        TodayEntry(date: Date(), today: LocalDate.today(), rows: [], open: 0, state: .ready)
    }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (TodayEntry) -> Void) {
        Task { completion(await entry()) }
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<TodayEntry>) -> Void) {
        Task {
            let entry = await entry()
            // Redrawn at midnight, when overdue and today change, and whenever the app asks.
            let tomorrow = entry.today.plusDays(1).startOfDay(in: SharedData.store().zone).addingTimeInterval(5)
            completion(Timeline(entries: [entry], policy: .after(tomorrow)))
        }
    }

    private func entry() async -> TodayEntry {
        let store = SharedData.store()
        let today = store.today()
        guard store.session != .noServer else {
            return TodayEntry(date: Date(), today: today, rows: [], open: 0, state: .notStarted)
        }
        // A database that won't open or read says so rather than showing "Nothing due today".
        guard let db = try? SharedData.openDatabase(),
              let snapshot = try? await db.read({ try WidgetTodayState.fetch($0, today: today, limit: Self.maxRows) }) else {
            return TodayEntry(date: Date(), today: today, rows: [], open: 0, state: .unavailable)
        }
        return TodayEntry(date: Date(), today: today, format: store.datePrefs.format, rows: snapshot.rows, open: snapshot.open, state: .ready)
    }
}

struct TodayWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "today", provider: TodayProvider()) { entry in
            TodayWidgetView(entry: entry)
                .containerBackground(Palette.background, for: .widget)
        }
        .configurationDisplayName("Today")
        .description("Overdue tasks and today's, with a checkbox to complete each.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct TodayWidgetView: View {
    let entry: TodayEntry
    @Environment(\.widgetFamily) private var family

    private var limit: Int {
        switch family {
        case .systemSmall: 3
        case .systemMedium: 3
        default: 9
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 6) {
                Text("Today").font(.conatus(.titleMedium)).foregroundStyle(Palette.onSurface)
                if entry.open > 0 { Text("\(entry.open)").font(.conatus(.bodyMedium)).foregroundStyle(Palette.onSurfaceVariant) }
                Spacer()
                Link(destination: AppLink.quickAdd.url) {
                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.onPrimary)
                        .frame(width: 24, height: 24)
                        .background(Palette.primary, in: Circle())
                }
                .accessibilityLabel("Add task")
            }
            .padding(.bottom, 6)
            switch entry.state {
            case .notStarted:
                Spacer()
                Text("Open Conatus to get started.").font(.conatus(.bodySmall)).foregroundStyle(Palette.onSurfaceVariant)
                Spacer()
            case .unavailable:
                Spacer()
                Text("Couldn't load tasks. Open Conatus to check.").font(.conatus(.bodySmall)).foregroundStyle(Palette.onSurfaceVariant)
                Spacer()
            case .ready:
                if entry.rows.isEmpty {
                    Spacer()
                    Text("Nothing due today.").font(.conatus(.bodySmall)).foregroundStyle(Palette.onSurfaceVariant)
                    Spacer()
                } else {
                    let visible = Array(entry.rows.prefix(limit))
                    VStack(alignment: .leading, spacing: family == .systemSmall ? 6 : 8) {
                        ForEach(visible) { row in
                            WidgetRow(row: row, today: entry.today, format: entry.format, compact: family == .systemSmall)
                        }
                    }
                    Spacer(minLength: 0)
                    if family != .systemSmall, entry.open > visible.count {
                        Text("\(entry.open - visible.count) more").font(.conatus(.labelSmall)).foregroundStyle(Palette.onSurfaceVariant)
                    }
                }
            }
        }
        .widgetURL(AppLink.today.url)
    }
}

/// A task in the widget, on one line: its checkbox completes it in place, the rest opens it in the app.
/// One the user can only look at has a checkbox that does nothing.
struct WidgetRow: View {
    let row: TaskRow
    let today: LocalDate
    let format: String
    let compact: Bool

    var body: some View {
        HStack(spacing: 8) {
            let box = RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(Palette.priority(row.priority), lineWidth: 1.8)
                .frame(width: 16, height: 16)
                .contentShape(Rectangle())
            if row.canEdit {
                Button(intent: CompleteTaskIntent(taskId: row.id)) { box }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Complete \(row.title)")
            } else {
                box.accessibilityHidden(true)
            }
            Link(destination: AppLink.task(row.id).url) {
                HStack(spacing: 6) {
                    Text(row.title)
                        .font(.conatus(compact ? .bodySmall : .bodyMedium))
                        .foregroundStyle(Palette.onSurface)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if !compact, let due = row.due {
                        Text(label(due))
                            .font(.conatus(.labelSmall))
                            .monospacedDigit()
                            .foregroundStyle(DueText.color(due, today: today))
                            .lineLimit(1)
                    }
                }
            }
        }
    }

    /// Today's tasks show just their time; overdue ones their short date.
    private func label(_ due: LocalDate) -> String {
        let time = row.time.map { timeLabel($0, use24Hour: DueText.use24Hour) }
        if due == today { return time ?? "" }
        return shortDueLabel(due, today: today, format: format)
    }
}

// MARK: Control Center

/// Add task in Control Center, on the Lock Screen and on the Action button: opens quick add.
struct AddTaskControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.useconatus.app.add-task") {
            ControlWidgetButton(action: OpenQuickAddIntent()) {
                Label("Add task", systemImage: "plus.circle")
            }
        }
        .displayName("Add task")
        .description("Opens Conatus ready to add a task.")
    }
}
