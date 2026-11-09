import Foundation

// A port of Android's ui/format/Format.kt: how dates, times and durations read in task rows.
// The colours that go with them live in the app's theme.

private func symbols(_ locale: Locale) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.locale = locale
    return calendar
}

/// "Today", "Tomorrow", "Yesterday", a weekday in the coming week, or "24 Oct" (with the year if it isn't this one).
public func dueLabel(_ date: LocalDate, today: LocalDate, locale: Locale = .current) -> String {
    if date == today { return "Today" }
    if date == today.plusDays(1) { return "Tomorrow" }
    if date == today.minusDays(1) { return "Yesterday" }
    let calendar = symbols(locale)
    if date > today && date < today.plusDays(7) { return calendar.weekdaySymbols[date.weekday] }
    let dayMonth = "\(date.day) \(calendar.shortMonthSymbols[date.month - 1])"
    return date.year == today.year ? dayMonth : "\(dayMonth) \(date.year)"
}

/// A shorter date for Compact's right-hand column: weekdays abbreviated, otherwise as [dueLabel].
public func shortDueLabel(_ date: LocalDate, today: LocalDate, locale: Locale = .current) -> String {
    if date > today.plusDays(1) && date < today.plusDays(7) { return symbols(locale).shortWeekdaySymbols[date.weekday] }
    return dueLabel(date, today: today, locale: locale)
}

/// "HH:mm" from the server, shown in the phone's 12 or 24-hour format. Anything else shows as it is.
public func timeLabel(_ value: String, use24Hour: Bool, locale: Locale = .current) -> String {
    let parts = value.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 2, parts[0].count == 2, parts[1].count == 2,
          let hour = Int(parts[0]), let minute = Int(parts[1]), (0...23).contains(hour), (0...59).contains(minute) else { return value }
    let minutes = minute < 10 ? "0\(minute)" : String(minute)
    if use24Hour { return (hour < 10 ? "0\(hour)" : String(hour)) + ":" + minutes }
    let calendar = symbols(locale)
    let twelve = hour % 12 == 0 ? 12 : hour % 12
    return "\(twelve):\(minutes) \(hour < 12 ? calendar.amSymbol : calendar.pmSymbol)"
}

/// Whether [locale] shows times on a 24-hour clock, as the phone's own clock does.
public func uses24HourClock(_ locale: Locale = .current) -> Bool {
    !(DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: locale) ?? "").contains("a")
}

public func durationLabel(_ minutes: Int) -> String {
    if minutes < 60 { return "\(minutes)m" }
    if minutes % 60 == 0 { return "\(minutes / 60)h" }
    return "\(minutes / 60)h \(minutes % 60)m"
}
