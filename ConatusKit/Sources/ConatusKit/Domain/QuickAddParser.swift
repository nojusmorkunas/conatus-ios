import Foundation

// A port of Android's domain/QuickAddParser.kt, itself a port of the server's lib/parser
// (date-phrases.ts, time-phrases.ts and quick-add.ts), so quick add reads the same text the same
// way with or without a server. Keep them in step: the tests mirror the server's own cases. Dates
// are ISO strings, as on the server.

public struct QuickAddParse: Equatable, Sendable {
    public var content: String
    public var projectName: String?
    public var labelNames: [String]
    public var priority: Int
    public var dueDate: String?
    public var dueTime: String?
    public var recurrence: String?
    public var deadlineDate: String?
    public var durationMinutes: Int?
    /// Wall-clock date and time ("2026-07-15T09:00") in the phone's time zone.
    public var reminderAt: String?
    /// Minutes before the due date and time, from "remind me 10 minutes before".
    public var reminderOffset: Int?

    public init(
        content: String, projectName: String? = nil, labelNames: [String] = [], priority: Int = 4,
        dueDate: String? = nil, dueTime: String? = nil, recurrence: String? = nil, deadlineDate: String? = nil,
        durationMinutes: Int? = nil, reminderAt: String? = nil, reminderOffset: Int? = nil
    ) {
        self.content = content
        self.projectName = projectName
        self.labelNames = labelNames
        self.priority = priority
        self.dueDate = dueDate
        self.dueTime = dueTime
        self.recurrence = recurrence
        self.deadlineDate = deadlineDate
        self.durationMinutes = durationMinutes
        self.reminderAt = reminderAt
        self.reminderOffset = reminderOffset
    }

    /// A copy with some fields changed (Kotlin's `copy`).
    public func with(_ change: (inout QuickAddParse) -> Void) -> QuickAddParse {
        var copy = self
        change(&copy)
        return copy
    }
}

public enum TokenKind: Sendable {
    case project, label, priority, date, time, recurrence, deadline, duration, reminder
}

/// A recognised phrase, from [start] to [end] in the input, for highlighting. The offsets count
/// UTF-16 code units, as NSRange and Android do.
public struct QuickAddToken: Equatable, Sendable {
    public var kind: TokenKind
    public var start: Int
    public var end: Int
    public var value: String

    /// The token's range in [text], the string it was parsed from.
    public func range(in text: String) -> Range<String.Index>? {
        Range(NSRange(location: start, length: end - start), in: text)
    }
}

public struct QuickAddResult: Equatable, Sendable {
    public var parsed: QuickAddParse
    public var tokens: [QuickAddToken]
}

public struct DateMatch: Equatable, Sendable {
    public var date: String
    public var length: Int
}

public struct TimeMatch: Equatable, Sendable {
    public var time: String?
    public var length: Int
}

public struct DurationMatch: Equatable, Sendable {
    public var minutes: Int?
    public var length: Int
}

// MARK: Dates

private let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]

private func iso(_ date: LocalDate?) -> String? {
    guard let date, (1...9999).contains(date.year) else { return nil }
    return date.iso
}

private func validDate(_ year: Int, _ month: Int, _ day: Int) -> String? {
    iso(LocalDate(year: year, month: month, day: day))
}

private func addDays(_ date: String, _ n: Int) -> String? {
    iso(LocalDate(iso: date)?.addingDays(n))
}

private func addMonths(_ date: String, _ n: Int) -> String? {
    iso(LocalDate(iso: date)?.addingMonths(n))
}

private func result(_ date: String?, _ length: Int) -> DateMatch? {
    date.map { DateMatch(date: $0, length: length) }
}

private func monthIndex(_ word: String) -> Int {
    word == "sept" ? 8 : months.firstIndex { $0 == word || (word.count == 3 && $0.hasPrefix(word)) } ?? -1
}

private func nextCalendarDate(_ today: String, month: Int, day: Int, year: Int? = nil) -> String? {
    if let year { return validDate(year, month, day) }
    let currentYear = Int(today.prefix(4))!
    if let current = validDate(currentYear, month, day), current >= today { return current }
    return validDate(currentYear + 1, month, day)
}

private extension Double {
    var isSafeInteger: Bool { truncatingRemainder(dividingBy: 1) == 0 && abs(self) <= 9_007_199_254_740_991 }
}

private let unitWord = Rx("^(day|week|month|year)s?$")

private func relative(_ words: [String], _ i: Int, _ today: String) -> DateMatch? {
    let prefixed = words.word(i) == "in"
    let start = i + (prefixed ? 1 : 0)
    for size in [2, 1] {
        let n = numberValue(words.phrase(from: start, count: size))
        let unit = unitWord.find(words.word(start + size))
        guard let n, n.isSafeInteger, n >= 0, let unit else { continue }
        var length = size + 1 + (prefixed ? 1 : 0)
        if words.word(i + length) == "from" && words.word(i + length + 1) == "now" {
            length += 2
        } else if !prefixed {
            continue
        }
        let count = Int(n)
        let date: String?
        switch unit.groupValues[1] {
        case "day": date = addDays(today, count)
        case "week": date = count.multipliedReportingOverflow(by: 7).overflow ? nil : addDays(today, count * 7)
        case "year": date = count.multipliedReportingOverflow(by: 12).overflow ? nil : addMonths(today, count * 12)
        default: date = addMonths(today, count)
        }
        return result(date, length)
    }
    return nil
}

private let isoDateWord = Rx("^(\\d{4})-(\\d{2})-(\\d{2})$")
private let numericDateWord = Rx("^(\\d{1,2})[/.](\\d{1,2})(?:[/.](\\d{4}))?$")
private let dayNumberWord = Rx("^\\d{1,2}$")
private let yearWord = Rx("^\\d{4}$")

/// Calendar dates only; a time such as {noon} must never turn into a date. [numericMonthFirst] reads
/// numeric dates as month/day, for accounts using the MM/dd/yyyy format.
public func matchDate(_ source: [String], _ i: Int, today: String, numericMonthFirst: Bool = false) -> DateMatch? {
    let words = source.map { cleanWord($0).lowercased() }
    let w = words.word(i)
    if w.isEmpty { return nil }
    if w == "on" {
        if words.word(i + 1) == "on" { return nil }
        return matchDate(words, i + 1, today: today, numericMonthFirst: numericMonthFirst).map { DateMatch(date: $0.date, length: $0.length + 1) }
    }
    if w == "the" {
        // "the 15th" and "on the first" mean the next such day of a month.
        for size in [2, 1] {
            if i + 1 + size > words.count { continue }
            guard let day = ordinalValue(words[(i + 1)..<(i + 1 + size)].joined(separator: " ")) else { continue }
            let year = Int(today.prefix(4))!
            let month = Int(today.dropFirst(5).prefix(2))!
            for offset in 0..<3 {
                let total = year * 12 + month - 1 + offset
                if let date = validDate(total / 12, total % 12 + 1, day), date >= today {
                    return DateMatch(date: date, length: size + 1)
                }
            }
        }
        return nil
    }
    if w == "today" || w == "tod" { return DateMatch(date: today, length: 1) }
    if w == "tomorrow" || w == "tmr" { return result(addDays(today, 1), 1) }
    if words.phrase(from: i, count: 3) == "day after tomorrow" { return result(addDays(today, 2), 3) }
    let weekday = LocalDate(iso: today)!.weekday
    let day = weekdayIndex(w)
    if day >= 0 {
        let diff = (day - weekday + 7) % 7
        return result(addDays(today, diff == 0 ? 7 : diff), 1)
    }
    if ["this", "coming", "upcoming"].contains(w) {
        let nextDay = weekdayIndex(words.word(i + 1))
        if nextDay >= 0 {
            let diff = (nextDay - weekday + 7) % 7
            return result(addDays(today, diff == 0 && w != "this" ? 7 : diff), 2)
        }
    }
    if w == "next" {
        let next = words.word(i + 1)
        if next == "month" || next == "year" { return result(addMonths(today, next == "year" ? 12 : 1), 2) }
        let diff = 7 - (weekday + 6) % 7
        if next == "week" { return result(addDays(today, diff), 2) }
        let nextDay = weekdayIndex(next)
        if nextDay >= 0 { return result(addDays(today, diff + (nextDay + 6) % 7), 2) }
    }
    if let match = relative(words, i, today) { return match }
    if let match = isoDateWord.find(w) {
        return result(validDate(Int(match.groupValues[1])!, Int(match.groupValues[2])!, Int(match.groupValues[3])!), 1)
    }
    // Numeric dates follow the account's day/month order, with an optional year.
    if let match = numericDateWord.find(w) {
        let first = Int(match.groupValues[1])!, second = Int(match.groupValues[2])!
        let year = Int(match.groupValues[3])
        return result(numericMonthFirst ? nextCalendarDate(today, month: first, day: second, year: year) : nextCalendarDate(today, month: second, day: first, year: year), 1)
    }
    let monthFirst = monthIndex(w)
    let dayWord = monthFirst >= 0 ? words.word(i + 1) : w
    let month = monthFirst >= 0 ? monthFirst : monthIndex(words.word(i + 1))
    let monthDay = dayNumberWord.matches(dayWord) ? Int(dayWord)! : ordinalValue(dayWord) ?? 0
    if month >= 0 && monthDay != 0 {
        let yearText = words.word(i + 2)
        let explicitYear = yearWord.matches(yearText) ? Int(yearText) : nil
        return result(nextCalendarDate(today, month: month + 1, day: monthDay, year: explicitYear), explicitYear == nil ? 2 : 3)
    }
    return nil
}

// MARK: Times and durations

private let meridiem = Rx("^[ap]\\.?m$")
private let halfMeridiem = Rx("^[ap]$")
private let bareClock = Rx("^\\d{1,2}(?::\\d{2})?$")
private let looksLikeTime = Rx("\\d(?::\\d{2}|[ap]\\.?m)$")
private let clockPattern = Rx("^(\\d{1,2})(?::(\\d{2}))?([ap]\\.?m)?$")

private func twoDigits(_ n: Int) -> String { n < 10 ? "0\(n)" : String(n) }

public func matchTime(_ words: [String], _ i: Int) -> TimeMatch? {
    let prefixed = words.word(i) == "at"
    let p = prefixed ? 1 : 0
    let word = words.word(i + p)
    if word == "noon" || word == "midnight" { return TimeMatch(time: word == "noon" ? "12:00" : "00:00", length: p + 1) }
    let after = words.word(i + p + 1)
    let suffix = meridiem.matches(after) ? after : ""
    if prefixed && suffix.isEmpty && halfMeridiem.matches(after) && bareClock.matches(word) { return TimeMatch(time: nil, length: 3) }
    if !prefixed && suffix.isEmpty && !looksLikeTime.containsMatch(in: word) { return nil }
    guard let match = clockPattern.find(word + suffix) else { return nil }
    let length = p + 1 + (suffix.isEmpty ? 0 : 1)
    var hour = Int(match.groupValues[1])!
    let minute = Int(match.groupValues[2].isEmpty ? "0" : match.groupValues[2])!
    let half = match.groupValues[3]
    if minute > 59 || (!half.isEmpty ? !(1...12).contains(hour) : hour > 23) { return TimeMatch(time: nil, length: length) }
    if !half.isEmpty { hour = hour % 12 + (half.first == "p" ? 12 : 0) }
    return TimeMatch(time: twoDigits(hour) + ":" + twoDigits(minute), length: length)
}

private let durationPart = Rx("^(.+?)\\s*(hours?|hrs?|h|minutes?|mins?|m)(?=$|[\\s\\d])")
private let hourAndAHalf = Rx("^(an?|one) hour and a half$")
private let leadingAnd = Rx("^and\\s+")
private let durationWord = Rx("^(?:\\d+(?:\\.\\d+)?)?(?:hours?|hrs?|h|minutes?|mins?|m)$")

private func durationValue(_ text: String) -> Double? {
    var rest = hourAndAHalf.replace(text, with: "1.5 hours")
    var minutes = 0.0
    var previousUnit = ""
    for _ in 0..<2 {
        guard let match = durationPart.find(rest), let amount = numberValue(match.groupValues[1]) else { return nil }
        let unit = match.groupValues[2].hasPrefix("h") ? "h" : "m"
        if !previousUnit.isEmpty && (previousUnit != "h" || unit != "m") { return nil }
        minutes += amount * (unit == "h" ? 60 : 1)
        previousUnit = unit
        rest = leadingAnd.replace(String(rest[match.range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines), with: "")
        if rest.isEmpty { return minutes }
    }
    return nil
}

public func matchDuration(_ words: [String], _ i: Int) -> DurationMatch? {
    if words.word(i) != "for" { return nil }
    var length = min(11, words.count - i)
    while length >= 2 {
        guard let minutes = durationValue(words[(i + 1)..<(i + length)].joined(separator: " ")) else {
            length -= 1
            continue
        }
        // While typing, "for 1h 30" is unfinished, not a one-hour duration.
        let next = words.word(i + length)
        let continues = !next.isEmpty && (
            numberValue(next) != nil ||
                durationWord.matches(next) ||
                (next == "and" && numberValue(words.word(i + length + 1)) != nil)
        )
        if continues {
            return DurationMatch(minutes: nil, length: length + 1 + (next == "and" && i + length + 1 < words.count ? 1 : 0))
        }
        let whole = minutes.truncatingRemainder(dividingBy: 1) == 0 && minutes > 0 && minutes <= 1440
        return DurationMatch(minutes: whole ? Int(minutes) : nil, length: length)
    }
    return nil
}

// MARK: Quick add

private let dayParts = ["morning": "09:00", "afternoon": "15:00", "evening": "18:00", "night": "18:00", "tonight": "18:00"]

private struct Span {
    var value: String?
    var length: Int
}

private struct DayPart {
    var time: String
    var length: Int
    var today: Bool
}

private let whitespaceRun = Rx("\\s+")

private func matchDeadline(_ words: [String], _ i: Int, _ today: String, _ monthFirst: Bool) -> Span? {
    if words[i].hasPrefix("{") {
        let end = (i..<words.count).first { words[$0].hasSuffix("}") } ?? -1
        let length = (end < 0 ? words.count : end + 1) - i
        let joined = words[i..<(i + length)].joined(separator: " ")
        let innerText = joined.count >= 2 ? String(joined.dropFirst().dropLast()) : ""
        let inner = whitespaceRun.split(innerText.trimmingCharacters(in: .whitespacesAndNewlines))
        let match = end >= 0 ? matchDate(inner, 0, today: today, numericMonthFirst: monthFirst) : nil
        return Span(value: match != nil && match!.length == inner.count ? match!.date : nil, length: length)
    }
    if words[i] != "deadline" { return nil }
    let skip = words.word(i + 1) == "on" || words.word(i + 1) == "by" ? 2 : 1
    guard let match = matchDate(words, i + skip, today: today, numericMonthFirst: monthFirst) else { return nil }
    return Span(value: match.date, length: skip + match.length)
}

private let everySource = Rx("^every![.,!?;:]*$", ignoreCase: true)
private let scheduleWord = Rx("^(every!?|other|the|last|of|and|day|days|week|weeks|weekday|weekdays|weekend|month|months|year|years)$")
private let everyHead = Rx("^every!?$")
private let aliasWord = Rx("^(daily|weekly|monthly|yearly|annually|fortnightly)$")
private let ofEveryMonth = Rx("\\bof every!? month\\b")
private let sentenceEnd = Rx("[.!?;:]+$")
private let trailingCommas = Rx(",+$")
private let stopWord = Rx("^(at|for|due|deadline|p[1-4]|#|@)")
private let numericOrdinalWord = Rx("^\\d+(st|nd|rd|th)$")

// Try the whole repeat before date matching sees a weekday inside it. Keep unfinished or
// unsupported schedules as text instead of saving a shorter, different one.
private func matchRecurrence(_ source: [String], _ words: [String], _ i: Int, _ today: String, _ monthFirst: Bool) -> Span? {
    let w = words[i]
    let head = everyHead.matches(w)
    let alias = aliasWord.matches(w)
    let inverted = (w == "the" || ordinalValue(w) != nil) && ofEveryMonth.containsMatch(in: words.phrase(from: i, count: 9))
    let monthlyStart = w == "the" && ordinalValue(words.word(i + 1)) != nil && weekdayIndex(words.word(i + 2)) >= 0
    if !head && !alias && !inverted && !monthlyStart { return nil }
    var length = min(24, words.count - i)
    while length >= 1 {
        let phrase = trailingCommas.replace(
            source[i..<(i + length)]
                .map { everySource.matches($0) ? "every!" : sentenceEnd.replace($0, with: "") }
                .joined(separator: " "),
            with: ""
        )
        guard let rule = parseRecurrence(phrase) else {
            length -= 1
            continue
        }
        let next = words.word(i + length)
        let continuation = next == "and" || next == "of" || weekdayIndex(next) >= 0 ||
            (source[i + length - 1].hasSuffix(",") && !next.isEmpty && !stopWord.containsMatch(in: next) && matchDate(words, i + length, today: today, numericMonthFirst: monthFirst) == nil)
        if !continuation { return Span(value: rule, length: length) }
        break
    }
    length = 1
    while i + length < words.count && length < 24 {
        let next = words[i + length]
        let afterConnector = words[i + length - 1] == "and" || words[i + length - 1] == "of"
        let isScheduleWord = scheduleWord.matches(next) || numberValue(next) != nil || ordinalValue(next) != nil ||
            numericOrdinalWord.matches(next) || next.components(separatedBy: ",").allSatisfy { weekdayIndex($0) >= 0 } ||
            weekdayNames.contains { next.count >= 2 && $0.hasPrefix(next) }
        if !afterConnector && !isScheduleWord { break }
        length += 1
    }
    return Span(value: nil, length: length)
}

private func dayPart(_ words: [String], _ i: Int, afterDate: Bool) -> DayPart? {
    if words.word(i) == "tonight" { return DayPart(time: dayParts["tonight"]!, length: 1, today: !afterDate) }
    if (words.word(i) == "this" || words.word(i) == "at"), let time = dayParts[words.word(i + 1)] {
        return DayPart(time: time, length: 2, today: words.word(i) == "this" || !afterDate)
    }
    if afterDate, let time = dayParts[words.word(i)] { return DayPart(time: time, length: 1, today: false) }
    return nil
}

private func matchReminder(_ words: [String], _ i: Int, _ today: String, _ monthFirst: Bool) -> Span? {
    if words.word(i) != "remind" || words.word(i + 1) != "me" { return nil }
    var cursor = i + 2
    var date: String?
    var time: String?
    var defaultTime = false
    for _ in 0..<3 {
        if date == nil, let dateMatch = matchDate(words, cursor, today: today, numericMonthFirst: monthFirst) {
            date = dateMatch.date
            cursor += dateMatch.length
            continue
        }
        let clock = time != nil && !defaultTime ? nil : matchTime(words, cursor)
        if let clockTime = clock?.time {
            time = clockTime
            defaultTime = false
            cursor += clock!.length
            continue
        }
        if time == nil, let period = dayPart(words, cursor, afterDate: date != nil) {
            time = period.time
            defaultTime = true
            date = date ?? today
            cursor += period.length
            continue
        }
        if clock != nil || words.word(cursor) == "at" || words.word(cursor) == "around" {
            return Span(value: nil, length: cursor - i + (clock?.length ?? min(2, words.count - cursor)))
        }
        break
    }
    if date == nil && time == nil { return nil }
    if words.word(cursor) == "to" { cursor += 1 }
    return Span(value: (date ?? today) + "T" + (time ?? "09:00"), length: cursor - i)
}

private let reminderBeforePhrase = Rx("^(\\S+) ?(minutes?|mins?|hours?|hrs?|days?|weeks?) (?:before|earlier|early)\\b")
private let startingWords: Set<String> = ["starting", "from"]

// "remind me 10 minutes before". It means something only next to a date.
private func matchReminderBefore(_ words: [String], _ i: Int) -> (minutes: Int, length: Int)? {
    guard words.word(i) == "remind", words.word(i + 1) == "me",
          let phrase = reminderBeforePhrase.find(words.phrase(from: i + 2, count: 4)),
          let amount = numberValue(phrase.groupValues[1]) else { return nil }
    let unit = switch phrase.groupValues[2].first {
    case "m": 1
    case "h": 60
    case "d": dayMinutes
    default: 7 * dayMinutes
    }
    let minutes = amount * Double(unit)
    guard minutes.truncatingRemainder(dividingBy: 1) == 0, minutes > 0, minutes <= Double(maxReminderOffset) else { return nil }
    return (Int(minutes), 2 + phrase.value.components(separatedBy: " ").count)
}

public func parseQuickAdd(_ input: String, today: String, projectNames: [String]? = nil, labelNames: [String]? = nil, dateFormat: String? = nil) -> QuickAddParse {
    parseQuickAddPreview(input, today: today, projectNames: projectNames, labelNames: labelNames, dateFormat: dateFormat).parsed
}

private let nonSpace = Rx("\\S+")
private let priorityWord = Rx("^p([1-4])$")

/// One pass gives both the fields to save and the exact ranges to highlight. Without
/// [projectNames] or [labelNames], any #word or @word counts, as on the server's API.
/// The account's [dateFormat] decides whether numeric dates are month-first (MM/dd/yyyy) or day-first.
public func parseQuickAddPreview(_ input: String, today: String, projectNames: [String]? = nil, labelNames: [String]? = nil, dateFormat: String? = nil) -> QuickAddResult {
    let matches = nonSpace.findAll(input)
    let source = matches.map(\.value)
    let words = source.map { cleanWord($0).lowercased() }
    let monthFirst = dateFormat == "MM/dd/yyyy"
    var consumed = Set<Int>()
    var tokens: [QuickAddToken] = []
    var parsed = QuickAddParse(content: "")

    func consume(_ index: Int, _ length: Int, _ kind: TokenKind, _ value: String) {
        for k in 0..<length { consumed.insert(index + k) }
        tokens.append(QuickAddToken(kind: kind, start: matches[index].utf16Range.lowerBound, end: matches[index + length - 1].utf16Range.upperBound, value: value))
    }

    func reference(_ index: Int, _ names: [String]?) -> (name: String, length: Int)? {
        guard let names else { return (String(cleanWord(source[index]).dropFirst()), 1) }
        for name in names.stableSorted(by: { $0.count > $1.count }) {
            let parts = whitespaceRun.split(name)
            let phrase = String(source.phrase(from: index, count: parts.count).dropFirst())
            // Exact matching first keeps punctuation that belongs to a name.
            let wanted = parts.joined(separator: " ").lowercased()
            if phrase.lowercased() == wanted || cleanWord(phrase).lowercased() == wanted { return (name, parts.count) }
        }
        return nil
    }

    var dateEnd = -1
    // The date as typed. Next to a repeat it says when the repeat starts.
    var startDate: String?
    var defaultTime = false
    // Where "remind me … before" is, and its minutes and length.
    var reminderBefore: (index: Int, minutes: Int, length: Int)?
    let leadingReminder = words.word(0) == "remind" && words.word(1) == "me" && words.word(2) == "to"
    var i = leadingReminder ? 3 : 0
    while i < words.count {
        let w = words[i]
        if let deadline = matchDeadline(words, i, today, monthFirst) {
            if parsed.deadlineDate == nil, let value = deadline.value {
                parsed.deadlineDate = value
                consume(i, deadline.length, .deadline, value)
            }
            i += deadline.length
            continue
        }
        if let before = matchReminderBefore(words, i) {
            reminderBefore = reminderBefore ?? (i, before.minutes, before.length)
            i += before.length
            continue
        }
        if let reminder = matchReminder(words, i, today, monthFirst) {
            if parsed.reminderAt == nil, let value = reminder.value {
                parsed.reminderAt = value
                consume(i, reminder.length, .reminder, value)
            }
            i += reminder.length
            continue
        }
        if w.count > 1 && (w.first == "#" || w.first == "@") {
            let project = w.first == "#"
            if let match = reference(i, project ? projectNames : labelNames), !match.name.isEmpty {
                if project {
                    parsed.projectName = match.name
                } else if !parsed.labelNames.contains(where: { $0.lowercased() == match.name.lowercased() }) {
                    parsed.labelNames.append(match.name)
                }
                consume(i, match.length, project ? .project : .label, match.name)
                i += match.length
                continue
            }
            i += 1
            continue
        }
        if let priority = priorityWord.find(w) {
            parsed.priority = Int(priority.groupValues[1])!
            consume(i, 1, .priority, priority.groupValues[1])
            i += 1
            continue
        }
        if let duration = matchDuration(words, i) {
            if parsed.durationMinutes == nil, let minutes = duration.minutes {
                parsed.durationMinutes = minutes
                consume(i, duration.length, .duration, String(minutes))
            }
            i += duration.length
            continue
        }
        // A half-typed decimal duration must not fall through as a day.month date.
        if w == "for" && numberValue(words.word(i + 1)) != nil {
            i += 2
            continue
        }
        if w == "around" {
            // Fuzzy times need an AM or PM decision; don't pull a bare time out of them.
            let clock = matchTime(words, i + 1)
            if clock != nil || numberValue(words.word(i + 1)) != nil { i += clock?.length ?? 1 }
            i += 1
            continue
        }
        if let repeating = matchRecurrence(source, words, i, today, monthFirst) {
            if parsed.recurrence == nil, let rule = repeating.value {
                parsed.recurrence = rule
                parsed.dueDate = parsed.dueDate ?? (try? firstOccurrence(rule, today: today)) ?? today
                consume(i, repeating.length, .recurrence, rule)
                dateEnd = i + repeating.length
            }
            i += repeating.length
            continue
        }
        if let clock = matchTime(words, i) {
            if parsed.dueTime == nil || defaultTime, let time = clock.time {
                parsed.dueTime = time
                defaultTime = false
                consume(i, clock.length, .time, time)
            }
            i += clock.length
            continue
        }
        if w == "at" && numberValue(words.word(i + 1)) != nil {
            i += 2
            continue
        }
        if let period = dayPart(words, i, afterDate: dateEnd == i),
           parsed.dueTime == nil || defaultTime, !period.today || parsed.dueDate == nil {
            parsed.dueTime = period.time
            if period.today {
                startDate = today
                parsed.dueDate = today
            }
            defaultTime = true
            consume(i, period.length, period.today ? .date : .time, period.today ? today : period.time)
            i += period.length
            continue
        }
        if startDate == nil {
            let skip = switch w {
            case _ where parsed.recurrence != nil && startingWords.contains(w): words.word(i + 1) == "on" || words.word(i + 1) == "from" ? 2 : 1
            case "due": words.word(i + 1) == "by" ? 2 : 1
            case "by": 1
            default: 0
            }
            if let match = matchDate(words, i + skip, today: today, numericMonthFirst: monthFirst) {
                startDate = match.date
                parsed.dueDate = match.date
                consume(i, skip + match.length, .date, match.date)
                dateEnd = i + skip + match.length
                i += skip + match.length
                continue
            }
        }
        i += 1
    }

    if let rule = parsed.recurrence, let startDate { parsed.dueDate = (try? firstOccurrenceFrom(rule, start: startDate)) ?? startDate }
    if leadingReminder && (parsed.dueDate != nil || parsed.dueTime != nil) && parsed.recurrence == nil {
        let at = (parsed.dueDate ?? today) + "T" + (parsed.dueTime ?? "09:00")
        tokens = tokens.map { token in
            guard token.kind == .date || token.kind == .time else { return token }
            var reminder = token
            reminder.kind = .reminder
            reminder.value = at
            return reminder
        }
        consume(0, 3, .reminder, at)
        parsed.reminderAt = at
        parsed.dueDate = nil
        parsed.dueTime = nil
    }
    if parsed.dueTime != nil && parsed.dueDate == nil { parsed.dueDate = today }
    if let reminderBefore, parsed.dueDate != nil {
        parsed.reminderOffset = reminderBefore.minutes
        consume(reminderBefore.index, reminderBefore.length, .reminder, String(reminderBefore.minutes))
    }
    let content = source.enumerated().filter { !consumed.contains($0.offset) }.map(\.element).joined(separator: " ")
    if content.isEmpty { return QuickAddResult(parsed: QuickAddParse(content: source.joined(separator: " ")), tokens: []) }
    parsed.content = content
    return QuickAddResult(parsed: parsed, tokens: tokens.stableSorted { $0.start < $1.start })
}
