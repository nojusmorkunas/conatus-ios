import Foundation

/// A calendar date with no time or zone, like java.time.LocalDate on Android. The server stores
/// due dates as "YYYY-MM-DD" in the user's time zone, and the ported logic does its arithmetic on
/// those, so this works on day numbers instead of Foundation dates, which carry a time and a zone.
public struct LocalDate: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let year: Int
    public let month: Int
    public let day: Int

    /// Java's range, so arithmetic that leaves it fails the same way.
    static let minYear = -999_999_999
    static let maxYear = 999_999_999

    /// Nil when there's no such date, like LocalDate.of throwing.
    public init?(year: Int, month: Int, day: Int) {
        guard (Self.minYear...Self.maxYear).contains(year), (1...12).contains(month),
              day >= 1, day <= Self.length(ofMonth: month, year: year) else { return nil }
        self.year = year
        self.month = month
        self.day = day
    }

    private init(unchecked year: Int, _ month: Int, _ day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    /// Parses "YYYY-MM-DD" strictly, as LocalDate.parse does.
    public init?(iso text: String) {
        let utf8 = Array(text.utf8)
        guard utf8.count == 10, utf8[4] == UInt8(ascii: "-"), utf8[7] == UInt8(ascii: "-") else { return nil }
        func number(_ range: Range<Int>) -> Int? {
            var value = 0
            for byte in utf8[range] {
                guard byte >= UInt8(ascii: "0"), byte <= UInt8(ascii: "9") else { return nil }
                value = value * 10 + Int(byte - UInt8(ascii: "0"))
            }
            return value
        }
        guard let year = number(0..<4), let month = number(5..<7), let day = number(8..<10) else { return nil }
        self.init(year: year, month: month, day: day)
    }

    /// "YYYY-MM-DD", as the server stores dates.
    public var iso: String {
        let y = year >= 0 ? String(year) : String(-year)
        let paddedYear = String(repeating: "0", count: max(0, 4 - y.count)) + y
        return (year < 0 ? "-" : "") + paddedYear + "-" + (month < 10 ? "0" : "") + String(month) + "-" + (day < 10 ? "0" : "") + String(day)
    }

    public var description: String { iso }

    public static func < (lhs: LocalDate, rhs: LocalDate) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }

    // MARK: Calendar facts

    public static func isLeap(_ year: Int) -> Bool {
        (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
    }

    public static func length(ofMonth month: Int, year: Int) -> Int {
        switch month {
        case 2: isLeap(year) ? 29 : 28
        case 4, 6, 9, 11: 30
        default: 31
        }
    }

    public var lengthOfMonth: Int { Self.length(ofMonth: month, year: year) }

    /// 1 for Monday to 7 for Sunday, as DayOfWeek.getValue.
    public var dayOfWeek: DayOfWeek {
        // 1970-01-01 was a Thursday.
        let index = ((epochDay + 3) % 7 + 7) % 7
        return DayOfWeek(rawValue: index + 1)!
    }

    /// 0 for Sunday to 6 for Saturday, like JavaScript's getUTCDay.
    public var weekday: Int { dayOfWeek.rawValue % 7 }

    public func withDayOfMonth(_ day: Int) -> LocalDate {
        precondition(day >= 1 && day <= lengthOfMonth, "invalid day \(day) for \(year)-\(month)")
        return LocalDate(unchecked: year, month, day)
    }

    // MARK: Arithmetic

    /// Days since 1970-01-01 (Howard Hinnant's days_from_civil).
    public var epochDay: Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yearOfEra = y - era * 400
        let shiftedMonth = month > 2 ? month - 3 : month + 9
        let dayOfYear = (153 * shiftedMonth + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }

    /// The date [epochDay] days after 1970-01-01, or nil outside Java's range.
    public init?(epochDay: Int) {
        let z = epochDay + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let dayOfEra = z - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let shiftedMonth = (5 * dayOfYear + 2) / 153
        let day = dayOfYear - (153 * shiftedMonth + 2) / 5 + 1
        let month = shiftedMonth < 10 ? shiftedMonth + 3 : shiftedMonth - 9
        let year = yearOfEra + era * 400 + (month <= 2 ? 1 : 0)
        guard (Self.minYear...Self.maxYear).contains(year) else { return nil }
        self.init(unchecked: year, month, day)
    }

    /// Nil when the result leaves the supported range, where Java would throw.
    public func addingDays(_ days: Int) -> LocalDate? {
        let (sum, overflow) = epochDay.addingReportingOverflow(days)
        return overflow ? nil : LocalDate(epochDay: sum)
    }

    /// Clamps the day to the new month's length, as plusMonths does: 31 January plus a month is 28 February.
    public func addingMonths(_ months: Int) -> LocalDate? {
        let (index, overflow1) = (year * 12 + month - 1).addingReportingOverflow(months)
        if overflow1 { return nil }
        let newYear = index >= 0 ? index / 12 : (index - 11) / 12
        let newMonth = index - newYear * 12 + 1
        guard (Self.minYear...Self.maxYear).contains(newYear) else { return nil }
        return LocalDate(unchecked: newYear, newMonth, min(day, Self.length(ofMonth: newMonth, year: newYear)))
    }

    /// For dates the logic knows stay in range; traps where Java would throw.
    public func plusDays(_ days: Int) -> LocalDate {
        guard let date = addingDays(days) else { preconditionFailure("date out of range: \(self) + \(days) days") }
        return date
    }

    public func minusDays(_ days: Int) -> LocalDate { plusDays(-days) }

    public func plusMonths(_ months: Int) -> LocalDate {
        guard let date = addingMonths(months) else { preconditionFailure("date out of range: \(self) + \(months) months") }
        return date
    }

    /// Whole days from [self] to [other], negative when [other] is earlier (ChronoUnit.DAYS.between).
    public func days(until other: LocalDate) -> Int { other.epochDay - epochDay }

    // MARK: Today

    /// Today in [timeZone].
    public static func today(in timeZone: TimeZone = .current, now: Date = Date()) -> LocalDate {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: now)
        return LocalDate(unchecked: parts.year!, parts.month!, parts.day!)
    }

    /// Midnight at the start of this date in [timeZone].
    public func startOfDay(in timeZone: TimeZone) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }
}

/// ISO days of the week, Monday first, as java.time.DayOfWeek.
public enum DayOfWeek: Int, CaseIterable, Sendable {
    case monday = 1, tuesday, wednesday, thursday, friday, saturday, sunday
}

/// A month of a year, for calendars.
public struct YearMonth: Hashable, Comparable, Sendable {
    public let year: Int
    public let month: Int

    public init(year: Int, month: Int) {
        precondition((1...12).contains(month), "invalid month \(month)")
        self.year = year
        self.month = month
    }

    public init(_ date: LocalDate) {
        self.init(year: date.year, month: date.month)
    }

    public func atDay(_ day: Int) -> LocalDate {
        guard let date = LocalDate(year: year, month: month, day: day) else { preconditionFailure("invalid day \(day) in \(year)-\(month)") }
        return date
    }

    public var lengthOfMonth: Int { LocalDate.length(ofMonth: month, year: year) }

    public func plusMonths(_ months: Int) -> YearMonth {
        YearMonth(atDay(1).plusMonths(months))
    }

    public static func < (lhs: YearMonth, rhs: YearMonth) -> Bool {
        (lhs.year, lhs.month) < (rhs.year, rhs.month)
    }
}
