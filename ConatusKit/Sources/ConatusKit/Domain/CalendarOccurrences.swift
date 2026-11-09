import Foundation

// A port of Android's domain/Calendar.kt, itself a port of the server's lib/calendar.ts: a
// repeating task shows on every date it falls on in the calendar, as a preview of the same task.
// Dates are ISO strings, as on the server.

/// One date a task shows on. [projected] is a future repeat rather than the stored due date.
public struct Occurrence: Hashable, Sendable {
    public var task: TaskEntity
    public var date: String
    public var projected: Bool

    public init(task: TaskEntity, date: String, projected: Bool) {
        self.task = task
        self.date = date
        self.projected = projected
    }
}

private let everyBangHead = Rx("^every!")

public func calendarOccurrences(_ tasks: [TaskEntity], start: String, end: String) -> [Occurrence] {
    tasks.flatMap { task -> [Occurrence] in
        guard let due = task.dueDate, due <= end else { return [] }
        var out: [Occurrence] = []
        if due >= start { out.append(Occurrence(task: task, date: due, projected: false)) }
        // Previews of completion-relative repeats assume each one is completed on its day.
        guard let parsed = task.recurrence.flatMap(parseRecurrence) else { return out }
        let rule = everyBangHead.replace(parsed, with: "every")
        let last = task.recurrenceEndDate.flatMap { $0 < end ? $0 : nil } ?? end
        guard var floor = due >= start ? due : LocalDate(iso: start)?.minusDays(1).iso else { return out }
        while floor < last {
            // Always from the original anchor, so 31 January doesn't drift to 28 March.
            guard let next = try? nextOccurrence(rule, from: due, today: floor), next > floor, next <= last else { break }
            out.append(Occurrence(task: task, date: next, projected: true))
            floor = next
        }
        return out
    }
}

/// The first cell of a month grid: the [weekStart] day on or before the 1st.
public func monthGridStart(_ month: YearMonth, weekStart: DayOfWeek) -> LocalDate {
    let first = month.atDay(1)
    return first.minusDays((first.dayOfWeek.rawValue - weekStart.rawValue + 7) % 7)
}

/// The server's weekStart, 0 for Sunday to 6 for Saturday, as a [DayOfWeek].
public func weekStartOf(_ value: Int) -> DayOfWeek {
    value == 0 ? .sunday : DayOfWeek(rawValue: min(max(value, 1), 6))!
}
