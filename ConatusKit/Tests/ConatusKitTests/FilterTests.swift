import Testing
@testable import ConatusKit

// The server's lib/filter tests, ported: a filter shows the same tasks here as on the web.
// 2026-07-14 is a Tuesday.
@Suite struct FilterTests {
    private let today = FilterDay(today: "2026-07-14")

    @Test(arguments: [
        // date terms
        ("today", FilterableTask(dueDate: "2026-07-14"), true),
        ("today", FilterableTask(dueDate: "2026-07-15"), false),
        ("today", FilterableTask(dueDate: nil), false),
        ("TODAY", FilterableTask(dueDate: "2026-07-14"), true),
        ("tomorrow", FilterableTask(dueDate: "2026-07-15"), true),
        ("tomorrow", FilterableTask(dueDate: "2026-07-14"), false),
        // overdue: date-only, strictly before today
        ("overdue", FilterableTask(dueDate: "2026-07-13"), true),
        ("overdue", FilterableTask(dueDate: "2026-07-14"), false),
        ("overdue", FilterableTask(dueDate: nil), false),
        // no date
        ("no date", FilterableTask(dueDate: nil), true),
        ("no date", FilterableTask(dueDate: "2026-07-14"), false),
        ("No Date", FilterableTask(dueDate: nil), true),
        // due before: is exclusive
        ("due before: tomorrow", FilterableTask(dueDate: "2026-07-14"), true),
        ("due before: tomorrow", FilterableTask(dueDate: "2026-07-15"), false),
        ("due before: 2026-08-01", FilterableTask(dueDate: "2026-07-31"), true),
        ("due before: 2026-08-01", FilterableTask(dueDate: "2026-08-01"), false),
        ("due before: today", FilterableTask(dueDate: nil), false),
        // due after: is exclusive
        ("due after: today", FilterableTask(dueDate: "2026-07-15"), true),
        ("due after: today", FilterableTask(dueDate: "2026-07-14"), false),
        ("due after: next week", FilterableTask(dueDate: "2026-07-20"), false), // next Monday itself
        ("due after: next week", FilterableTask(dueDate: "2026-07-21"), true),
        ("due after: in 3 days", FilterableTask(dueDate: "2026-07-18"), true),
        ("due before: friday", FilterableTask(dueDate: "2026-07-16"), true),
        ("due before: 24.12", FilterableTask(dueDate: "2026-12-23"), true),
        ("due before:tomorrow", FilterableTask(dueDate: "2026-07-14"), true), // no space after colon
        // N days: today <= due <= today+N
        ("7 days", FilterableTask(dueDate: "2026-07-14"), true),
        ("7 days", FilterableTask(dueDate: "2026-07-21"), true),
        ("7 days", FilterableTask(dueDate: "2026-07-22"), false),
        ("7 days", FilterableTask(dueDate: "2026-07-13"), false), // overdue excluded
        ("7 days", FilterableTask(dueDate: nil), false),
        ("1 day", FilterableTask(dueDate: "2026-07-15"), true),
        // priority
        ("p1", FilterableTask(priority: 1), true),
        ("p1", FilterableTask(priority: 2), false),
        ("P2", FilterableTask(priority: 2), true),
        ("no priority", FilterableTask(priority: 4), true),
        ("no priority", FilterableTask(priority: 3), false),
        // project / label, case-insensitive
        ("#Work", FilterableTask(projectName: "work"), true),
        ("#work", FilterableTask(projectName: "Home"), false),
        ("@errand", FilterableTask(labelNames: ["Errand", "urgent"]), true),
        ("@errand", FilterableTask(labelNames: []), false),
        // no labels
        ("no labels", FilterableTask(labelNames: []), true),
        ("no labels", FilterableTask(labelNames: ["a"]), false),
        // dependencies
        ("blocked", FilterableTask(blocked: true), true),
        ("blocked", FilterableTask(), false),
        ("unblocked", FilterableTask(unblocked: true), true),
        ("!blocked & p1", FilterableTask(priority: 1), true),
        // assignees
        ("assigned to me", FilterableTask(assigned: "me"), true),
        ("assigned to me", FilterableTask(assigned: "others"), false),
        ("Assigned to others & p1", FilterableTask(priority: 1, assigned: "others"), true),
        ("assigned to others", FilterableTask(), false),
        ("unassigned", FilterableTask(), true),
        ("unassigned | today", FilterableTask(assigned: "me"), false),
        // negation
        ("!today", FilterableTask(dueDate: nil), true),
        ("!today", FilterableTask(dueDate: "2026-07-14"), false),
        ("!no labels", FilterableTask(labelNames: ["a"]), true),
        // and / or
        ("today & p1", FilterableTask(dueDate: "2026-07-14", priority: 1), true),
        ("today & p1", FilterableTask(dueDate: "2026-07-14", priority: 2), false),
        ("today | p1", FilterableTask(dueDate: nil, priority: 1), true),
        ("today | p1", FilterableTask(dueDate: nil, priority: 2), false),
        // precedence: & binds tighter than |
        ("p1 | p2 & @x", FilterableTask(priority: 1, labelNames: []), true),
        ("p1 | p2 & @x", FilterableTask(priority: 2, labelNames: []), false),
        ("p1 | p2 & @x", FilterableTask(priority: 2, labelNames: ["x"]), true),
        // parens override precedence
        ("(p1 | p2) & @x", FilterableTask(priority: 1, labelNames: []), false),
        ("(p1 | p2) & @x", FilterableTask(priority: 1, labelNames: ["x"]), true),
        ("!(p1 | p2)", FilterableTask(priority: 3), true),
        ("!(p1 | p2)", FilterableTask(priority: 2), false),
        // comma is |
        ("p1, p2", FilterableTask(priority: 2), true),
        ("p1, p2", FilterableTask(priority: 3), false),
        // no whitespace around operators
        ("p1&@x", FilterableTask(priority: 1, labelNames: ["x"]), true),
        ("(p1|p2)&!@x", FilterableTask(priority: 2, labelNames: []), true),
        // isCompleted is ignored by the evaluator
        ("p1", FilterableTask(priority: 1), true),
    ] as [(String, FilterableTask, Bool)])
    func matchesWhatTheServerMatches(query: String, task: FilterableTask, expected: Bool) throws {
        #expect(try parseFilter(query)(task, today) == expected)
    }

    @Test(arguments: [
        ("", #"empty query"#),
        ("   ", #"empty query"#),
        ("today &", #"unexpected end of query"#),
        ("& today", #"expected a filter term"#),
        ("(today | p1", #"unclosed parenthesis"#),
        ("today)", #"unexpected token .*\)"#),
        ("garbage", #"unknown token .*garbage"#),
        ("today p1", #"unexpected token"#),
        ("due before:", #"expected a date"#),
        ("due before: nonsense", #"expected a date"#),
        ("due before: 2026-13-01", #"expected a date"#),
        ("#", #"missing name"#),
        ("@", #"missing name"#),
        ("p5", #"unknown token"#),
        ("no", #"unknown token"#),
        ("5 weeks", #"unknown token"#),
    ])
    func saysWhatsWrongWithAQuery(query: String, message: String) throws {
        let error = #expect(throws: FilterError.self) { try parseFilter(query) }
        #expect(try Regex(message).firstMatch(in: error?.message ?? "") != nil, "\(error?.message ?? "")")
    }

    @Test func numericDatesFollowTheAccountsDayAndMonthOrder() throws {
        let task = FilterableTask(dueDate: "2026-11-29")
        let filter = try parseFilter("due before: 11/30")
        #expect(filter(task, FilterDay(today: "2026-07-14", monthFirst: true)))
        // Day-first, 11/30 isn't a date, so nothing matches.
        #expect(!filter(task, today))
    }
}
