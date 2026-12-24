import Foundation

// A port of Android's domain/ReminderTimes.kt, itself a port of the server's lib/reminder-times.ts,
// so a reminder set before its task's date rings here when the server says it does.

public let dayMinutes = 24 * 60

/// When a task without a time of its own counts from.
private let dayStart = "09:00"

/// A reminder can come at most four weeks before its task.
public let maxReminderOffset = 28 * dayMinutes

/// When a reminder set [offsetMinutes] before its task rings in [zone]. Whole days are calendar
/// days, so "1 day before" stays at the same time of day when the clocks change. Nil without a due date.
public func reminderTime(dueDate: String?, dueTime: String?, offsetMinutes: Int, zone: TimeZone) -> Date? {
    guard let date = dueDate.flatMap(LocalDate.init(iso:))?.minusDays(offsetMinutes / dayMinutes) else { return nil }
    let time = (dueTime ?? dayStart).split(separator: ":").compactMap { Int($0) }
    guard time.count >= 2 else { return nil }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    // A time the clocks skip in spring is an hour later on them, and one they repeat is the first of the two.
    let at = calendar.date(from: DateComponents(year: date.year, month: date.month, day: date.day, hour: time[0], minute: time[1]))
    return at?.addingTimeInterval(-Double(offsetMinutes % dayMinutes) * 60)
}

private func count(_ n: Int, _ unit: String) -> String { "\(n) \(unit)\(n == 1 ? "" : "s")" }

/// "10 minutes before", or what 0 means for a task with or without a time.
public func reminderOffsetLabel(_ offsetMinutes: Int, hasTime: Bool) -> String {
    if offsetMinutes == 0 { return hasTime ? "At the time" : "On the day at \(dayStart)" }
    let wholeDays = offsetMinutes % dayMinutes == 0
    let before = if wholeDays {
        count(offsetMinutes / dayMinutes, "day")
    } else if offsetMinutes % 60 == 0 {
        count(offsetMinutes / 60, "hour")
    } else {
        count(offsetMinutes, "minute")
    }
    return "\(before) before\(hasTime || !wholeDays ? "" : " at \(dayStart)")"
}

/// The choices offered for a task with or without a time.
public func reminderOffsets(hasTime: Bool) -> [Int] {
    hasTime ? [0, 10, 30, 60, dayMinutes] : [0, dayMinutes, 2 * dayMinutes, 7 * dayMinutes]
}
