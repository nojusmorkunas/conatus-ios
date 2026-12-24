import Foundation

// A port of Android's domain/Recurrence.kt, itself a port of the server's lib/parser/english.ts
// and lib/recurrence/index.ts, so the phone reads repeats and moves tasks on exactly as the server
// does. Keep the three in step: the tests mirror the server's own cases. Dates are ISO strings
// ("2026-07-14"), as on the server.

public let weekdayNames = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]

public enum RecurrenceError: Error, Equatable {
    case unsupported(String)
    case cannotAdvance(String)
}

private let everyBang = Rx("^every![.,!?;:]*$", ignoreCase: true)
private let trailingPunctuation = Rx("[.,!?;:]+$")

/// Punctuation stays in source ranges and is removed only from matching copies. The ! in every! is syntax.
public func cleanWord(_ word: String) -> String {
    everyBang.matches(word) ? "every!" : trailingPunctuation.replace(word, with: "")
}

/// 0 for Sunday to 6 for Saturday, or -1.
public func weekdayIndex(_ word: String) -> Int {
    let normalized = cleanWord(word).lowercased()
    return weekdayNames.firstIndex { $0 == normalized || (normalized.count == 3 && $0.hasPrefix(normalized)) } ?? -1
}

private let small = [
    "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
    "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen",
]
private let tens = ["", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]

private let decimalNumber = Rx("^\\d+(?:\\.\\d+)?$")
private let halfPattern = Rx("^half(?: an?)?$")
private let quarterPattern = Rx("^(?:a )?quarter(?: of an?)?$")

public func numberValue(_ text: String) -> Double? {
    let value = text.lowercased().trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "-", with: " ")
    if decimalNumber.matches(value) {
        guard let number = Double(value), number.isFinite else { return nil }
        return number
    }
    if value == "a" || value == "an" { return 1 }
    if halfPattern.matches(value) { return 0.5 }
    if quarterPattern.matches(value) { return 0.25 }
    if let index = small.firstIndex(of: value) { return Double(index) }
    let parts = value.components(separatedBy: " ")
    let ten = tens.firstIndex(of: parts[0]) ?? -1
    let ones = parts.at(1)
    let one = ones.flatMap { small.firstIndex(of: $0) } ?? -1
    let onesEmpty = ones?.isEmpty ?? true
    let thirdEmpty = parts.at(2)?.isEmpty ?? true
    if ten >= 2 && thirdEmpty && (onesEmpty || (1...9).contains(one)) {
        return Double(ten * 10 + (onesEmpty ? 0 : one))
    }
    return nil
}

public func ordinal(_ n: Int) -> String {
    let suffix: String
    if (11...13).contains(n % 100) {
        suffix = "th"
    } else {
        switch n % 10 {
        case 1: suffix = "st"
        case 2: suffix = "nd"
        case 3: suffix = "rd"
        default: suffix = "th"
        }
    }
    return "\(n)\(suffix)"
}

private let ordinals = [
    "", "first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth", "eleventh",
    "twelfth", "thirteenth", "fourteenth", "fifteenth", "sixteenth", "seventeenth", "eighteenth", "nineteenth", "twentieth",
]
private let numericOrdinal = Rx("^(\\d+)(st|nd|rd|th)$")

public func ordinalValue(_ text: String) -> Int? {
    let value = text.lowercased().replacingOccurrences(of: "-", with: " ")
    if let numeric = numericOrdinal.find(value) {
        guard let n = Int(numeric.groupValues[1]) else { return nil }
        return (1...31).contains(n) && ordinal(n) == value ? n : nil
    }
    if let direct = ordinals.firstIndex(of: value), direct > 0 { return direct }
    if value == "thirtieth" { return 30 }
    let parts = value.components(separatedBy: " ")
    guard parts.count == 2 else { return nil }
    let one = ordinals.firstIndex(of: parts[1]) ?? -1
    if parts[0] == "twenty" && (1...9).contains(one) { return 20 + one }
    return parts[0] == "thirty" && one == 1 ? 31 : nil
}

private let aliases = [
    "daily": "day", "weekly": "week", "monthly": "month", "yearly": "year", "annually": "year", "fortnightly": "2 weeks",
]

private let leadingThe = Rx("^the ")
private let lastDays = Rx("^last days?$")

private func monthlyAnchor(_ text: String) -> String? {
    let words = leadingThe.replace(text, with: "").components(separatedBy: " ")
    let day = weekdayIndex(words.last!)
    if day >= 0 {
        let position = words.dropLast().joined(separator: " ")
        if position == "last" { return "last \(weekdayNames[day])" }
        if let nth = ordinalValue(position), nth <= 5 { return "\(ordinal(nth)) \(weekdayNames[day])" }
        return nil
    }
    if lastDays.matches(text) { return "last day" }
    return ordinalValue(leadingThe.replace(text, with: "")).map(ordinal)
}

private let unitPattern = Rx("^(day|week|month|year)s?$")
private let ofTheMonth = Rx(" of (?:the )?month$")
private let andWord = Rx("\\band\\b")
private let listSeparator = Rx("\\s*,\\s*(?:and\\s+)?|\\s+and\\s+")
private let weekdaysWord = Rx("^weekdays?$")
private let weekendsWord = Rx("^weekends?$")

private func parseRuleBody(_ words: [String]) -> String? {
    let text = ofTheMonth.replace(leadingThe.replace(words.joined(separator: " "), with: ""), with: "")
    // A bare "second" can be a time unit; it isn't enough to infer the 2nd of a month.
    if text != "second", let anchored = monthlyAnchor(text) { return anchored }

    // A list is one rule, unique and Monday-first, never just its first weekday.
    if text.contains(",") || andWord.containsMatch(in: text) {
        let days = listSeparator.split(text).map(weekdayIndex)
        if days.count < 2 || days.contains(where: { $0 < 0 }) { return nil }
        var unique: [Int] = []
        for day in days where !unique.contains(day) { unique.append(day) }
        return unique.stableSorted { ($0 + 6) % 7 < ($1 + 6) % 7 }.map { weekdayNames[$0] }.joined(separator: ", ")
    }
    if words.count == 1 {
        let word = words[0]
        let day = weekdayIndex(word)
        if day >= 0 { return weekdayNames[day] }
        if weekdaysWord.matches(word) { return "weekday" }
        if weekendsWord.matches(word) { return "saturday, sunday" }
        if word == "fortnight" { return "2 weeks" }
        return unitPattern.find(word)?.groupValues[1]
    }
    if words.count == 2 && words[0] == "other" {
        let day = weekdayIndex(words[1])
        if day >= 0 { return "other \(weekdayNames[day])" }
        return unitPattern.find(words[1]).map { "2 \($0.groupValues[1])s" }
    }
    guard let unit = unitPattern.find(words.last!) else { return nil }
    guard let n = numberValue(words.dropLast().joined(separator: " ")) else { return nil }
    if n.truncatingRemainder(dividingBy: 1) != 0 || n < 1 || n > 999 { return nil }
    return n == 1 ? unit.groupValues[1] : "\(Int(n)) \(unit.groupValues[1])s"
}

private let trailingSentencePunctuation = Rx("[.!?;:]+$")
private let whitespaceRun = Rx("\\s+")
private let invertedMonthly = Rx("^(?:the )?(.+?) of (every!?) month$")
private let monthOn = Rx("^(every!?) month on (?:the )?(.+)$")

/// "every <body>" or "every! <body>" as the canonical rule, or nil. "every!" restarts the
/// schedule from the day the task is completed. Canonical rules parse to themselves.
public func parseRecurrence(_ text: String) -> String? {
    let normalized = whitespaceRun.replace(
        trailingSentencePunctuation.replace(text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), with: ""),
        with: " "
    )
    if let alias = aliases[normalized] { return "every \(alias)" }
    if let inverted = invertedMonthly.find(normalized) {
        return monthlyAnchor(inverted.groupValues[1]).map { "\(inverted.groupValues[2]) \($0)" }
    }
    if let onMonth = monthOn.find(normalized) {
        return monthlyAnchor(onMonth.groupValues[2]).map { "\(onMonth.groupValues[1]) \($0)" }
    }
    let parts = normalized.components(separatedBy: " ")
    let head = parts[0]
    if (head != "every" && head != "every!") || parts.count == 1 { return nil }
    return parseRuleBody(Array(parts.dropFirst())).map { "\(head) \($0)" }
}

private func date(_ text: String) throws -> LocalDate {
    guard let date = LocalDate(iso: text) else { throw RecurrenceError.unsupported("invalid date \(text)") }
    return date
}

private let monthlyWeekdayRule = Rx("^(last|[1-5](?:st|nd|rd|th)) (\\w+)$")
private let everyPrefix = Rx("^every!? ")
private let nthRule = Rx("^(\\d+)(?:st|nd|rd|th)$")

/// Floor division, as Math.floorDiv.
private func floorDiv(_ a: Int, _ b: Int) -> Int {
    let quotient = a / b
    return (a % b != 0 && (a < 0) != (b < 0)) ? quotient - 1 : quotient
}

/// The next due date: after [from] and never in the past, so an overdue task catches up instead
/// of replaying old dates. Month and year steps count from [from], so a clamped 28 February
/// doesn't move a 31st anchor for good. [recurrenceDay] is that anchor when [from] itself was clamped.
/// "every!" rules count from [today], the completion day.
public func nextOccurrence(_ rule: String, from: String, today: String, recurrenceDay: Int? = nil) throws -> String {
    guard let canonical = parseRecurrence(rule) else { throw RecurrenceError.unsupported(rule) }
    let words = canonical.components(separatedBy: " ")
    let start = try date(words[0] == "every!" ? today : from)
    let anchor = words[0] == "every!" ? start.day : recurrenceDay ?? start.day
    let now = try date(today)
    let floor = max(start, now)

    if let monthlyWeekday = monthlyWeekdayRule.find(words.dropFirst().joined(separator: " ")) {
        let monthlyDay = weekdayIndex(monthlyWeekday.groupValues[2])
        if monthlyDay >= 0 {
            for offset in 0..<24 {
                let month = floor.withDayOfMonth(1).plusMonths(offset)
                let last = month.withDayOfMonth(month.lengthOfMonth)
                let wanted: Int
                if monthlyWeekday.groupValues[1] == "last" {
                    wanted = last.day - (last.weekday - monthlyDay + 7) % 7
                } else {
                    let nth = Int(String(monthlyWeekday.groupValues[1].prefix(1)))!
                    wanted = 1 + (monthlyDay - month.weekday + 7) % 7 + (nth - 1) * 7
                }
                // A fifth weekday skips months that don't have one.
                if wanted > last.day { continue }
                let candidate = month.withDayOfMonth(wanted)
                if candidate > floor { return candidate.iso }
            }
            throw RecurrenceError.cannotAdvance("Could not advance monthly weekday: \(rule)")
        }
    }

    if canonical.contains(",") {
        let days = everyPrefix.replace(canonical, with: "").components(separatedBy: ", ").map(weekdayIndex)
        let ahead = days.map { day -> Int in
            let diff = (day - floor.weekday + 7) % 7
            return diff != 0 ? diff : 7
        }
        return floor.plusDays(ahead.min()!).iso
    }

    // "other <weekday>": a fortnight from an anchor on that weekday, keeping its parity when overdue.
    if words[1] == "other" {
        let day = weekdayIndex(words[2])
        let diff = (day - start.weekday + 7) % 7
        let first = start.plusDays(diff == 0 ? 14 : diff)
        let elapsed = first.days(until: now)
        return first.plusDays(max(0, floorDiv(elapsed, 14) + 1) * 14).iso
    }

    if words[1] == "weekday" {
        var next = floor.plusDays(1)
        while next.weekday == 0 || next.weekday == 6 { next = next.plusDays(1) }
        return next.iso
    }

    // "last day" and "<Nth>": that day each month, clamped to the month's length.
    let nth = nthRule.find(words[1])
    if words[1] == "last" || nth != nil {
        let wanted = nth.flatMap { Int($0.groupValues[1]) } ?? 31
        var month = floor.withDayOfMonth(1)
        for _ in 0..<5000 {
            let candidate = month.withDayOfMonth(min(wanted, month.lengthOfMonth))
            if candidate > floor { return candidate.iso }
            month = month.plusMonths(1)
        }
        throw RecurrenceError.cannotAdvance("recurrence walk exceeded 5000 months: \(rule)")
    }

    let day = weekdayIndex(words[1])
    if day >= 0 {
        let diff = (day - floor.weekday + 7) % 7
        return floor.plusDays(diff == 0 ? 7 : diff).iso
    }

    let n = words.count == 3 ? Int(words[1])! : 1
    let unit = words.last!.hasSuffix("s") ? String(words.last!.dropLast()) : words.last!
    let months = unit == "month" ? n : unit == "year" ? n * 12 : 0
    let days = unit == "day" ? n : unit == "week" ? n * 7 : 0
    // Jump close to the floor first, so a long-overdue daily task doesn't walk through old dates.
    let first: Int
    if months > 0 {
        let elapsedMonths = (floor.year - start.year) * 12 + floor.month - start.month
        first = max(1, elapsedMonths / months)
    } else {
        first = max(1, start.days(until: floor) / days + 1)
    }
    var step = first
    while true {
        var candidate = months > 0 ? start.plusMonths(step * months) : start.plusDays(step * days)
        if months > 0 { candidate = candidate.withDayOfMonth(min(anchor, candidate.lengthOfMonth)) }
        if candidate > floor { return candidate.iso }
        step += 1
    }
}

/// End dates are inclusive. Nil means the repeating task has had its last run.
public func nextOccurrenceWithinEnd(_ rule: String, from: String, today: String, endDate: String?, recurrenceDay: Int? = nil) throws -> String? {
    let next = try nextOccurrence(rule, from: from, today: today, recurrenceDay: recurrenceDay)
    if let endDate, next > endDate { return nil }
    return next
}

/// A repeating task's next date, and the day of the month it goes back to when that one was too short for it.
public struct NextDate: Equatable, Sendable {
    public var dueDate: String
    public var recurrenceDay: Int?
}

private let monthsOrYears = Rx("^every (\\d+ )?(month|year)s?$")

public func nextDate(_ rule: String, from: String, today: String, endDate: String?, recurrenceDay: Int?) throws -> NextDate? {
    guard let dueDate = try nextOccurrenceWithinEnd(rule, from: from, today: today, endDate: endDate, recurrenceDay: recurrenceDay) else { return nil }
    let wanted = try recurrenceDay ?? date(from).day
    let clamped = try monthsOrYears.matches(parseRecurrence(rule) ?? "") && date(dueDate).day < wanted
    return NextDate(dueDate: dueDate, recurrenceDay: clamped ? wanted : nil)
}

private let intervalRule = Rx("^every!? (\\d+ )?(day|week|month|year)s?$")

/// The date a rule starts on when no date was given: today for intervals, else the next matching day.
public func firstOccurrence(_ rule: String, today: String) throws -> String {
    guard let canonical = parseRecurrence(rule) else { throw RecurrenceError.unsupported(rule) }
    return intervalRule.matches(canonical) ? today : try nextOccurrence(canonical, from: today, today: today)
}

/// The date a rule starts on when a start date was given with it: that date when it fits the rule, else the next one that does.
public func firstOccurrenceFrom(_ rule: String, start: String) throws -> String {
    max(start, try firstOccurrence(rule, today: date(start).minusDays(1).iso))
}

// MARK: The repeat picker

/// A rule as the repeat picker's choices, so repeats can be set without typing them.
public struct RepeatParts: Equatable, Sendable {
    /// "day", "week", "month" or "year".
    public var unit: String
    public var every: Int
    /// Weekly: 0 for Sunday to 6 for Saturday. Empty follows the task's own date.
    public var days: Set<Int>
    /// Monthly: "15th", "last day", "2nd tuesday" or "last friday". Nil follows the task's own date.
    public var anchor: String?
    /// "every!": the schedule restarts from the day the task is completed.
    public var fromCompletion: Bool

    public init(unit: String = "day", every: Int = 1, days: Set<Int> = [], anchor: String? = nil, fromCompletion: Bool = false) {
        self.unit = unit
        self.every = every
        self.days = days
        self.anchor = anchor
        self.fromCompletion = fromCompletion
    }

    /// The canonical rule, or nil when [every] is out of range. Days and anchors only apply where the rules can say them.
    public func rule() -> String? {
        let body: String
        if unit == "month" && every == 1, let anchor {
            body = anchor
        } else if unit == "week" && every == 1 && days == [1, 2, 3, 4, 5] {
            body = "weekday"
        } else if unit == "week" && every == 1 && !days.isEmpty {
            body = days.sorted().map { weekdayNames[$0] }.joined(separator: ", ")
        } else if unit == "week" && every == 2 && days.count == 1 {
            body = "other \(weekdayNames[days.first!])"
        } else {
            body = "\(every) \(unit)s"
        }
        return parseRecurrence("\(fromCompletion ? "every!" : "every") \(body)")
    }
}

private let intervalBody = Rx("^(?:(\\d+) )?(day|week|month|year)s?$")

/// The part of a canonical rule after "every" or "every!".
private func ruleBody(_ canonical: String) -> String {
    canonical.firstIndex(of: " ").map { String(canonical[canonical.index(after: $0)...]) } ?? ""
}

/// [rule] taken apart for the picker, or nil when it isn't a repeat.
public func repeatParts(_ rule: String) -> RepeatParts? {
    guard let canonical = parseRecurrence(rule) else { return nil }
    let fromCompletion = canonical.hasPrefix("every! ")
    let body = ruleBody(canonical)
    let days = (body.hasPrefix("other ") ? String(body.dropFirst(6)) : body).components(separatedBy: ", ").map(weekdayIndex)
    if let interval = intervalBody.find(body) {
        return RepeatParts(unit: interval.groupValues[2], every: Int(interval.groupValues[1]) ?? 1, fromCompletion: fromCompletion)
    }
    if body == "weekday" { return RepeatParts(unit: "week", days: [1, 2, 3, 4, 5], fromCompletion: fromCompletion) }
    if days.allSatisfy({ $0 >= 0 }) {
        return RepeatParts(unit: "week", every: body.hasPrefix("other ") ? 2 : 1, days: Set(days), fromCompletion: fromCompletion)
    }
    return RepeatParts(unit: "month", anchor: body, fromCompletion: fromCompletion)
}

/// [rule] in words for the screen: "Every Monday and Friday", "Every month on the 15th", "Every 2 weeks after completion".
public func repeatLabel(_ rule: String) -> String {
    guard let canonical = parseRecurrence(rule) else { return rule.prefix(1).uppercased() + rule.dropFirst() }
    let body = ruleBody(canonical)
    func named(_ words: String) -> String {
        words.components(separatedBy: " ").map { weekdayIndex($0) >= 0 ? $0.prefix(1).uppercased() + $0.dropFirst() : $0 }.joined(separator: " ")
    }
    let days = body.components(separatedBy: ", ").map(named)
    let words: String
    if intervalBody.matches(body) || body == "weekday" || body.hasPrefix("other ") {
        words = named(body)
    } else if days.allSatisfy({ weekdayIndex($0) >= 0 }) {
        words = days.count == 1 ? days[0] : days.dropLast().joined(separator: ", ") + " and " + days.last!
    } else {
        words = "month on the \(named(body))"
    }
    return "Every \(words)" + (canonical.hasPrefix("every! ") ? " after completion" : "")
}
