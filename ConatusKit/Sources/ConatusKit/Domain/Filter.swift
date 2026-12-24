// A port of Android's domain/Filter.kt, itself a port of the server's lib/filter/index.ts, so a saved
// filter shows the same tasks here and works offline. Keep the three in step: the tests mirror the
// server's own cases. The grammar:
//
//   expr   := and (('|' | ',') and)*
//   and    := not ('&' not)*
//   not    := '!' not | '(' expr ')' | term
//   term   := today, tomorrow, overdue, no date, no labels, no priority, due before: <date>,
//             due after: <date>, <N> days, blocked, unblocked, assigned to me, assigned to others,
//             unassigned, p1 to p4, #Project, @label
//
// before: and after: leave out the date they name, and a task without a date matches no date term.

/// What a filter looks at. [assigned] is "me", "others" or nil for nobody.
public struct FilterableTask: Sendable {
    public var dueDate: String?
    public var priority: Int
    public var projectName: String
    public var labelNames: [String]
    public var blocked: Bool
    public var unblocked: Bool
    public var assigned: String?

    public init(
        dueDate: String? = nil, priority: Int = 4, projectName: String = "", labelNames: [String] = [],
        blocked: Bool = false, unblocked: Bool = false, assigned: String? = nil
    ) {
        self.dueDate = dueDate
        self.priority = priority
        self.projectName = projectName
        self.labelNames = labelNames
        self.blocked = blocked
        self.unblocked = unblocked
        self.assigned = assigned
    }
}

/// The day a filter is read on, and whether the account writes the month before the day.
public struct FilterDay: Sendable {
    public var today: String
    public var monthFirst: Bool

    public init(today: String, monthFirst: Bool = false) {
        self.today = today
        self.monthFirst = monthFirst
    }
}

/// A parsed query: whether a task matches it on a day.
public typealias TaskFilter = @Sendable (FilterableTask, FilterDay) -> Bool

public struct FilterError: Error, Equatable {
    public let message: String
}

private struct Token {
    let text: String
    let position: Int
}

private let bound = Rx("\\b(before|after):(?=\\S)", ignoreCase: true)
private let tokenPattern = Rx("[()!&|,]|[^\\s()!&|,]+")
private let priorityTerm = Rx("^p([1-4])$")
private let digits = Rx("^\\d+$")
private let daysWord = Rx("^days?$")

// Any leap year: this only checks that a date is well-formed, and the real one is worked out on the day.
private let referenceDay = "2024-01-01"

public func parseFilter(_ query: String) throws(FilterError) -> TaskFilter {
    // Rx.replace takes its replacement literally, so the space goes in after each match by hand.
    var spaced = ""
    var from = query.startIndex
    for match in bound.findAll(query) {
        spaced += query[from..<match.range.upperBound] + " "
        from = match.range.upperBound
    }
    spaced += query[from...]
    let tokens = tokenPattern.findAll(spaced).map { Token(text: $0.value == "," ? "|" : $0.value, position: $0.utf16Range.lowerBound) }
    if tokens.isEmpty { throw FilterError(message: "empty query") }
    var parser = FilterParser(tokens: tokens)
    return try parser.parse()
}

private struct FilterParser {
    let tokens: [Token]
    var i = 0

    private func peek(_ offset: Int = 0) -> String? { tokens.at(i + offset)?.text.lowercased() }

    private func failure(_ message: String, _ token: Token? = nil) -> FilterError {
        FilterError(message: token.map { "\(message) at \"\($0.text)\" (position \($0.position))" } ?? message)
    }

    mutating func parse() throws(FilterError) -> TaskFilter {
        let filter = try or()
        if let token = tokens.at(i) { throw failure("unexpected token", token) }
        return filter
    }

    private mutating func or() throws(FilterError) -> TaskFilter {
        var left = try and()
        while peek() == "|" {
            i += 1
            let a = left, b = try and()
            left = { task, day in a(task, day) || b(task, day) }
        }
        return left
    }

    private mutating func and() throws(FilterError) -> TaskFilter {
        var left = try not()
        while peek() == "&" {
            i += 1
            let a = left, b = try not()
            left = { task, day in a(task, day) && b(task, day) }
        }
        return left
    }

    private mutating func not() throws(FilterError) -> TaskFilter {
        switch peek() {
        case "!":
            i += 1
            let child = try not()
            return { task, day in !child(task, day) }
        case "(":
            let open = tokens[i]
            i += 1
            let child = try or()
            if peek() != ")" { throw failure("unclosed parenthesis", open) }
            i += 1
            return child
        default:
            return try term()
        }
    }

    private mutating func term() throws(FilterError) -> TaskFilter {
        guard let token = tokens.at(i) else { throw failure("unexpected end of query") }
        let word = token.text.lowercased()
        let next = peek(1)
        func took(_ count: Int, _ filter: @escaping TaskFilter) -> TaskFilter {
            i += count
            return filter
        }
        if ["(", ")", "!", "&", "|"].contains(word) { throw failure("expected a filter term", token) }
        if word.hasPrefix("#") || word.hasPrefix("@") {
            let name = String(word.dropFirst())
            if name.isEmpty { throw failure("missing name", token) }
            return word.hasPrefix("#")
                ? took(1) { task, _ in task.projectName.lowercased() == name }
                : took(1) { task, _ in task.labelNames.contains { $0.lowercased() == name } }
        }
        if let priority = priorityTerm.find(word).flatMap({ Int($0.groupValues[1]) }) { return took(1) { task, _ in task.priority == priority } }
        switch (word, next) {
        case ("today", _): return took(1) { task, day in task.dueDate == day.today }
        case ("tomorrow", _): return took(1) { task, day in task.dueDate != nil && task.dueDate == LocalDate(iso: day.today)?.plusDays(1).iso }
        case ("overdue", _): return took(1) { task, day in task.dueDate.map { $0 < day.today } ?? false }
        case ("blocked", _): return took(1) { task, _ in task.blocked }
        case ("unblocked", _): return took(1) { task, _ in task.unblocked }
        case ("unassigned", _): return took(1) { task, _ in task.assigned == nil }
        case ("assigned", _):
            guard next == "to", let to = peek(2), to == "me" || to == "others" else {
                throw failure("expected \"assigned to me\" or \"assigned to others\"", token)
            }
            return took(3) { task, _ in task.assigned == to }
        case ("no", "date"): return took(2) { task, _ in task.dueDate == nil }
        case ("no", "labels"): return took(2) { task, _ in task.labelNames.isEmpty }
        case ("no", "priority"): return took(2) { task, _ in task.priority == 4 }
        case ("due", "before:"), ("due", "after:"):
            i += 2
            let words = tokens.dropFirst(i).map(\.text)
            // Either order of day and month is fine here; the account's own decides on the day.
            guard let match = matchDate(words, 0, today: referenceDay) ?? matchDate(words, 0, today: referenceDay, numericMonthFirst: true) else {
                throw failure("expected a date after \"due \(next!)\"", token)
            }
            let phrase = Array(words.prefix(match.length))
            let before = next == "before:"
            return took(match.length) { task, day in
                guard let due = task.dueDate, let found = matchDate(phrase, 0, today: day.today, numericMonthFirst: day.monthFirst), found.length == phrase.count else { return false }
                return before ? due < found.date : due > found.date
            }
        default:
            guard digits.matches(word), let next, daysWord.matches(next) else { throw failure("unknown token", token) }
            // Far enough ahead for any number of digits, and still a date.
            let days = min(Int(word) ?? 1_000_000, 1_000_000)
            return took(2) { task, day in
                guard let due = task.dueDate.flatMap(LocalDate.init(iso:)), let today = LocalDate(iso: day.today) else { return false }
                return due >= today && due <= today.plusDays(days)
            }
        }
    }
}
