import Foundation

// A port of Android's ui/format/Format.kt: how dates, times and durations read in task rows.
// The colours that go with them live in the app's theme.

private func symbols(_ locale: Locale) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.locale = locale
    return calendar
}

/// The date formats an account can pick on the server.
public let dateFormats = ["yyyy-MM-dd", "MM/dd/yyyy", "dd/MM/yyyy", "dd.MM.yyyy", "dd MMM yyyy"]

/// The account's date format, one of [dateFormats], and its first day of the week.
public struct DatePrefs: Equatable, Sendable {
    public var format: String
    public var weekStart: DayOfWeek

    public init(format: String, weekStart: DayOfWeek) {
        self.format = format
        self.weekStart = weekStart
    }

    /// The account's [format] and [weekStart] (0 for Sunday), or the phone's own without a server.
    public init(format: String?, weekStart: Int?, locale: Locale = .current, calendar: Calendar = .current) {
        self.format = dateFormatFor(format, locale: locale)
        if let weekStart {
            self.weekStart = weekStartOf(weekStart)
        } else {
            // Calendar's 1 is Sunday.
            let first = calendar.firstWeekday
            self.weekStart = first == 1 ? .sunday : DayOfWeek(rawValue: first - 1) ?? .monday
        }
    }

    public static let standard = DatePrefs(format: dateFormats[0], weekStart: .monday)
}

/// The account's [format] if this app knows it, else the one closest to the phone's own short date.
public func dateFormatFor(_ format: String?, locale: Locale = .current) -> String {
    if let format, dateFormats.contains(format) { return format }
    let formatter = DateFormatter()
    formatter.locale = locale
    formatter.dateStyle = .short
    let pattern = formatter.dateFormat ?? ""
    if pattern.hasPrefix("y") { return "yyyy-MM-dd" }
    if pattern.hasPrefix("M") { return "MM/dd/yyyy" }
    if pattern.contains(".") { return "dd.MM.yyyy" }
    return "dd/MM/yyyy"
}

private let shortMonths = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

/// [date] in the account's [format]: "30.11.2026". The one with a month's name has it in English, as the server does.
public func formatDate(_ date: LocalDate, format: String) -> String {
    func two(_ n: Int) -> String { n < 10 ? "0\(n)" : String(n) }
    let year = String(repeating: "0", count: max(0, 4 - String(date.year).count)) + String(date.year)
    return format
        .replacingOccurrences(of: "yyyy", with: year)
        .replacingOccurrences(of: "dd", with: two(date.day))
        .replacingOccurrences(of: "MMM", with: shortMonths[date.month - 1])
        .replacingOccurrences(of: "MM", with: two(date.month))
}

/// "Today", "Tomorrow", a weekday in the coming week, or the date in [format].
public func dueLabel(_ date: LocalDate, today: LocalDate, format: String, locale: Locale = .current) -> String {
    if date == today { return "Today" }
    if date == today.plusDays(1) { return "Tomorrow" }
    if date > today && date < today.plusDays(7) { return symbols(locale).weekdaySymbols[date.weekday] }
    return formatDate(date, format: format)
}

/// For days gone by, such as completions: "Today", "Yesterday", a weekday in the past week, or the date in [format].
public func pastDateLabel(_ date: LocalDate, today: LocalDate, format: String, locale: Locale = .current) -> String {
    if date == today { return "Today" }
    if date == today.minusDays(1) { return "Yesterday" }
    if date < today && date > today.minusDays(7) { return symbols(locale).weekdaySymbols[date.weekday] }
    return formatDate(date, format: format)
}

/// A deadline reads back from the past once it has gone by, and forward until then.
public func deadlineLabel(_ date: LocalDate, today: LocalDate, format: String, locale: Locale = .current) -> String {
    date < today ? pastDateLabel(date, today: today, format: format, locale: locale) : dueLabel(date, today: today, format: format, locale: locale)
}

/// A shorter date for Compact's right-hand column: weekdays abbreviated, otherwise as [dueLabel].
public func shortDueLabel(_ date: LocalDate, today: LocalDate, format: String, locale: Locale = .current) -> String {
    if date > today.plusDays(1) && date < today.plusDays(7) { return symbols(locale).shortWeekdaySymbols[date.weekday] }
    return dueLabel(date, today: today, format: format, locale: locale)
}

/// "HH:mm" (or "HH:mm:ss") from the server, shown in the phone's 12 or 24-hour format. Anything else shows as it is.
public func timeLabel(_ value: String, use24Hour: Bool, locale: Locale = .current) -> String {
    let parts = value.split(separator: ":", omittingEmptySubsequences: false)
    guard (parts.count == 2 || parts.count == 3),
          parts[0].count == 2, parts[1].count == 2,
          (parts.count == 2 || (parts[2].count == 2 && (0...59).contains(Int(parts[2]) ?? -1))),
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
