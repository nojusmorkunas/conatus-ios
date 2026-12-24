import ConatusKit
import SwiftUI

extension EnvironmentValues {
    /// The account's date format and first day of the week, which every date on screen follows.
    @Entry var datePrefs: DatePrefs = .standard
}

/// How dates read in rows: "Today", "Tomorrow", a weekday or a date, coloured by how soon.
enum DueText {
    static var use24Hour: Bool { uses24HourClock() }

    static func label(_ row: TaskRow, today: LocalDate, format: String) -> String? {
        let date = row.due.map { dueLabel($0, today: today, format: format) }
        let time = row.time.map { timeLabel($0, use24Hour: use24Hour) }
        let parts = [date, time].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    static func color(_ date: LocalDate, today: LocalDate) -> Color {
        if date < today { return Palette.overdue }
        if date == today { return Palette.today }
        if date == today.plusDays(1) { return Palette.tomorrow }
        return Palette.muted
    }

    /// One sentence for VoiceOver, so a row is a single stop.
    static func spoken(_ row: TaskRow, today: LocalDate, format: String) -> String {
        var out = row.title
        if row.done { out += ", completed" }
        if row.priority < 4 { out += ", priority \(row.priority)" }
        if let due = row.due, due < today { out += ", overdue" }
        if let due = row.due { out += ", due \(dueLabel(due, today: today, format: format))" }
        if let time = row.time { out += " at \(timeLabel(time, use24Hour: use24Hour))" }
        if row.recurring { out += ", repeats" }
        if !row.blockedBy.isEmpty { out += ", blocked by \(row.blockedBy.joined(separator: ", "))" }
        if let project = row.project, !project.isInbox { out += ", in \(project.name)" }
        if !row.labels.isEmpty { out += ", labels \(row.labels.map(\.name).joined(separator: ", "))" }
        switch row.sync {
        case .failed: out += ", couldn't sync"
        case .conflict: out += ", changed on another device too"
        case .synced: break
        }
        return out
    }
}

/// The web's task details line: sub-tasks, date, what it waits for, deadline, duration, comments and labels, each a
/// small icon and text-xs, 8pt apart. [showProject] adds the project at the end.
struct TaskMeta: View {
    let row: TaskRow
    let today: LocalDate
    var showProject = false
    @Environment(\.datePrefs) private var datePrefs

    var body: some View {
        let project = row.project.flatMap { showProject && !$0.isInbox ? $0 : nil }
        let any = row.sync != .synced || row.subtasksTotal > 0 || row.due != nil || row.blocked != nil || row.deadline != nil || row.minutes != nil ||
            row.comments > 0 || !row.labels.isEmpty || project != nil
        if any {
            FlowLayout(spacing: 8, lineSpacing: 3) {
                switch row.sync {
                case .synced: EmptyView()
                case .failed: item("exclamationmark.circle", "Couldn't sync", Palette.error)
                case .conflict: item("exclamationmark.circle", "Changed in two places", Palette.error)
                }
                if row.subtasksTotal > 0 { item("checklist", "\(row.subtasksDone)/\(row.subtasksTotal)", Palette.muted) }
                if let due = row.due {
                    let color = DueText.color(due, today: today)
                    HStack(spacing: 3) {
                        if row.recurring { Image(systemName: "repeat").font(.icon(11)).foregroundStyle(color) }
                        item("calendar", DueText.label(row, today: today, format: datePrefs.format) ?? "", color)
                    }
                }
                if let blocked = row.blocked { item("hourglass", blocked, Palette.muted) }
                if let deadline = row.deadline { item("flag", deadlineLabel(deadline, today: today, format: datePrefs.format), Palette.muted) }
                if let minutes = row.minutes { item("timer", durationLabel(minutes), Palette.muted) }
                if row.comments > 0 { item("bubble.left", "\(row.comments)", Palette.muted) }
                ForEach(row.labels, id: \.id) { label in item("tag", label.name, Palette.muted, tint: Hue(name: label.color).dot) }
                if let project { item(projectSymbol(project.icon), project.name, Palette.muted, tint: Hue(name: project.color).dot) }
            }
            .padding(.top, 3)
        }
    }

    private func item(_ symbol: String, _ text: String, _ color: Color, tint: Color? = nil) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.icon(11)).foregroundStyle(tint ?? color)
            Text(text).font(.conatus(.labelSmall)).foregroundStyle(color).lineLimit(1)
        }
    }
}

/// The Comfortable row: checkbox, title, a line of description, the details line, and the
/// project on the right.
struct TaskRowView: View {
    let row: TaskRow
    let today: LocalDate
    var showProject = true
    var depth = 0
    var selected = false
    /// Nil for a task the user can only look at.
    var onToggle: ((Bool) -> Void)?

    @Environment(\.datePrefs) private var datePrefs
    @State private var checking = false

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            TaskCheckbox(priority: row.priority, checked: row.done || checking, title: row.title, onToggle: onToggle.map { toggle in { on in
                if on {
                    // The checkbox pops first and the row leaves a moment later.
                    checking = true
                    Task {
                        try? await Task.sleep(for: .milliseconds(380))
                        toggle(true)
                        checking = false
                    }
                } else {
                    toggle(false)
                }
            } })
            .padding(.leading, CGFloat(depth) * 24)
            VStack(alignment: .leading, spacing: 0) {
                Text(row.title)
                    .textStyle(.bodyLarge)
                    .foregroundStyle(row.done ? Palette.muted : Palette.onSurface)
                    .strikethrough(row.done, color: Palette.muted)
                    .lineLimit(2)
                if !row.description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(row.description)
                        .textStyle(.bodySmall)
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                        .padding(.top, 1)
                }
                TaskMeta(row: row, today: today)
            }
            .padding(.top, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(DueText.spoken(row, today: today, format: datePrefs.format))
            if showProject, let project = row.project, !project.isInbox {
                HStack(spacing: 5) {
                    Text(project.name)
                        .font(.conatus(.labelSmall))
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                    ProjectIcon(project: project, size: 12)
                }
                .frame(maxWidth: 104, alignment: .trailing)
                .padding(.top, 14)
                .padding(.leading, 8)
                .accessibilityHidden(true)
            }
            if selected {
                Image(systemName: "checkmark.circle.fill")
                    .font(.icon(20))
                    .foregroundStyle(Palette.primary)
                    .padding(.top, 12)
                    .padding(.leading, 8)
            }
        }
        .padding(.trailing, 16)
        .padding(.bottom, 8)
        .frame(minHeight: 56, alignment: .top)
        .contentShape(Rectangle())
    }
}
