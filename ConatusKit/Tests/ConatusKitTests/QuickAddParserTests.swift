import Testing
@testable import ConatusKit

// Android's QuickAddParserTest and NaturalLanguageTest, which port the server's lib/parser
// tests: all three parsers must read text the same way. 2026-07-14 is a Tuesday.
private let today = "2026-07-14"

private func p(_ content: String) -> QuickAddParse { QuickAddParse(content: content) }

/// The text a token covers, by its UTF-16 offsets.
private func text(_ token: QuickAddToken, in input: String) -> String {
    String(input[token.range(in: input)!])
}

@Suite struct QuickAddParserTests {
    static let cases: [(String, QuickAddParse)] = [
        ("Buy milk", p("Buy milk")),
        ("Buy milk #groceries", p("Buy milk").with { $0.projectName = "groceries" }),
        ("task #a #b", p("task").with { $0.projectName = "b" }),
        ("Buy milk @errand", p("Buy milk").with { $0.labelNames = ["errand"] }),
        ("x @a @b @a", p("x").with { $0.labelNames = ["a", "b"] }),
        ("Fix bug p1", p("Fix bug").with { $0.priority = 1 }),
        ("Fix bug P3", p("Fix bug").with { $0.priority = 3 }),
        ("p5 is not a priority", p("p5 is not a priority")),
        ("pay rent today", p("pay rent").with { $0.dueDate = "2026-07-14" }),
        ("pay rent tod", p("pay rent").with { $0.dueDate = "2026-07-14" }),
        ("pay rent Tomorrow", p("pay rent").with { $0.dueDate = "2026-07-15" }),
        ("pay rent tmr", p("pay rent").with { $0.dueDate = "2026-07-15" }),
        ("x in 3 days", p("x").with { $0.dueDate = "2026-07-17" }),
        ("x in 1 day", p("x").with { $0.dueDate = "2026-07-15" }),
        ("x wednesday", p("x").with { $0.dueDate = "2026-07-15" }),
        ("x wed", p("x").with { $0.dueDate = "2026-07-15" }),
        ("x tuesday", p("x").with { $0.dueDate = "2026-07-21" }),
        ("x monday", p("x").with { $0.dueDate = "2026-07-20" }),
        ("x next monday", p("x").with { $0.dueDate = "2026-07-20" }),
        ("x next fri", p("x").with { $0.dueDate = "2026-07-24" }),
        ("x next sunday", p("x").with { $0.dueDate = "2026-07-26" }),
        ("x next week", p("x").with { $0.dueDate = "2026-07-20" }),
        ("x 2026-12-31", p("x").with { $0.dueDate = "2026-12-31" }),
        ("x 2026-02-31", p("x 2026-02-31")),
        ("x 20/7", p("x").with { $0.dueDate = "2026-07-20" }),
        ("x 14/7", p("x").with { $0.dueDate = "2026-07-14" }),
        ("x 1/7", p("x").with { $0.dueDate = "2027-07-01" }),
        ("x 5.3", p("x").with { $0.dueDate = "2027-03-05" }),
        ("x 29/2", p("x 29/2")),
        ("x 32/1", p("x 32/1")),
        ("x 30.11.2026", p("x").with { $0.dueDate = "2026-11-30" }), // with a year
        ("x 1/7/2026", p("x").with { $0.dueDate = "2026-07-01" }), // a year keeps a past date
        ("water plants every day", p("water plants").with { $0.dueDate = "2026-07-14"; $0.recurrence = "every day" }),
        ("review every 2 weeks", p("review").with { $0.dueDate = "2026-07-14"; $0.recurrence = "every 2 weeks" }),
        ("standup every Monday", p("standup").with { $0.dueDate = "2026-07-20"; $0.recurrence = "every monday" }),
        ("retro every tue", p("retro").with { $0.dueDate = "2026-07-21"; $0.recurrence = "every tuesday" }),
        ("rent every month at 9am", p("rent").with { $0.dueDate = "2026-07-14"; $0.dueTime = "09:00"; $0.recurrence = "every month" }),
        ("gym every weekday", p("gym").with { $0.dueDate = "2026-07-15"; $0.recurrence = "every weekday" }),
        ("review every! 3 days", p("review").with { $0.dueDate = "2026-07-14"; $0.recurrence = "every! 3 days" }),
        ("sync every other monday", p("sync").with { $0.dueDate = "2026-07-20"; $0.recurrence = "every other monday" }),
        ("do it every so often", p("do it every so often")),
        // A date next to a repeat is when it starts, in either order.
        ("x every day tomorrow", p("x").with { $0.dueDate = "2026-07-15"; $0.recurrence = "every day" }),
        ("x tomorrow every day", p("x").with { $0.dueDate = "2026-07-15"; $0.recurrence = "every day" }),
        ("pay rent 1 Aug every month at 9am", p("pay rent").with { $0.dueDate = "2026-08-01"; $0.dueTime = "09:00"; $0.recurrence = "every month" }),
        ("water plants every 3 days starting Friday p2", p("water plants").with { $0.dueDate = "2026-07-17"; $0.recurrence = "every 3 days"; $0.priority = 2 }),
        ("x every day starting on 20 July", p("x").with { $0.dueDate = "2026-07-20"; $0.recurrence = "every day" }),
        ("x every week from tomorrow", p("x").with { $0.dueDate = "2026-07-15"; $0.recurrence = "every week" }),
        // The start moves to the first day the repeat falls on, which can be the start itself.
        ("standup every Monday starting Friday", p("standup").with { $0.dueDate = "2026-07-20"; $0.recurrence = "every monday" }),
        ("standup every Monday starting 20 July", p("standup").with { $0.dueDate = "2026-07-20"; $0.recurrence = "every monday" }),
        ("sync 20 July every other monday", p("sync").with { $0.dueDate = "2026-07-20"; $0.recurrence = "every other monday" }),
        // The first repeat and the first date win, and "starting" is only a date word next to a repeat.
        ("x every day every week", p("x every week").with { $0.dueDate = "2026-07-14"; $0.recurrence = "every day" }),
        ("x every day tomorrow Friday", p("x Friday").with { $0.dueDate = "2026-07-15"; $0.recurrence = "every day" }),
        ("project starting Friday", p("project starting").with { $0.dueDate = "2026-07-17" }),
        ("ship today tomorrow", p("ship tomorrow").with { $0.dueDate = "2026-07-14" }),
        ("call mom tomorrow at 17:30", p("call mom").with { $0.dueDate = "2026-07-15"; $0.dueTime = "17:30" }),
        ("call mom at 9 tomorrow", p("call mom").with { $0.dueDate = "2026-07-15"; $0.dueTime = "09:00" }),
        ("call mom at 5pm", p("call mom").with { $0.dueDate = "2026-07-14"; $0.dueTime = "17:00" }),
        ("call mom at 12am", p("call mom").with { $0.dueDate = "2026-07-14"; $0.dueTime = "00:00" }),
        ("call mom at 12pm", p("call mom").with { $0.dueDate = "2026-07-14"; $0.dueTime = "12:00" }),
        ("call mom at 9:15am", p("call mom").with { $0.dueDate = "2026-07-14"; $0.dueTime = "09:15" }),
        ("meet at noon", p("meet").with { $0.dueDate = today; $0.dueTime = "12:00" }),
        ("meet at 99", p("meet at 99")),
        ("meet at 13pm", p("meet at 13pm")),
        ("Buy milk #groceries @errand @home P2 tomorrow at 9am", p("Buy milk").with {
            $0.projectName = "groceries"; $0.labelNames = ["errand", "home"]; $0.priority = 2; $0.dueDate = "2026-07-15"; $0.dueTime = "09:00"
        }),
        ("ship report {friday}", p("ship report").with { $0.deadlineDate = "2026-07-17" }),
        ("ship report {next week}", p("ship report").with { $0.deadlineDate = "2026-07-20" }),
        ("ship report {2026-08-01}", p("ship report").with { $0.deadlineDate = "2026-08-01" }),
        ("ship report {nonsense}", p("ship report {nonsense}")),
        ("ship report {}", p("ship report {}")),
        ("ship report {friday} tomorrow p2", p("ship report").with { $0.deadlineDate = "2026-07-17"; $0.dueDate = "2026-07-15"; $0.priority = 2 }),
        ("ship report {friday} {monday}", p("ship report {monday}").with { $0.deadlineDate = "2026-07-17" }),
        ("deep work for 2h", p("deep work").with { $0.durationMinutes = 120 }),
        ("deep work for 90m", p("deep work").with { $0.durationMinutes = 90 }),
        ("deep work for 1h30m", p("deep work").with { $0.durationMinutes = 90 }),
        ("deep work for 45min", p("deep work").with { $0.durationMinutes = 45 }),
        ("deep work 2h", p("deep work 2h")),
        ("wait for the bus", p("wait for the bus")),
        ("deep work tomorrow at 9 for 2h", p("deep work").with { $0.dueDate = "2026-07-15"; $0.dueTime = "09:00"; $0.durationMinutes = 120 }),
        ("#work p1 tomorrow", p("#work p1 tomorrow")),
        ("@waiting", p("@waiting")),
        ("# @ alone", p("# @ alone")),
        ("", p("")),
        ("   ", p("")),
        ("!!! ??? %%", p("!!! ??? %%")),
    ]

    @Test func readsEveryCaseTheServerReads() {
        for (input, expected) in Self.cases {
            #expect(parseQuickAdd(input, today: today) == expected, "\(input)")
        }
    }

    @Test func numericDatesReadMonthFirstForTheMMddyyyyFormat() {
        #expect(parseQuickAdd("x 3/9", today: today, dateFormat: "MM/dd/yyyy").dueDate == "2027-03-09")
        #expect(parseQuickAdd("x 11/30/2026", today: today, dateFormat: "MM/dd/yyyy").dueDate == "2026-11-30")
        #expect(parseQuickAdd("x deadline 11/30", today: today, dateFormat: "MM/dd/yyyy").deadlineDate == "2026-11-30")
        #expect(parseQuickAdd("x 3/9", today: today, dateFormat: "dd.MM.yyyy").dueDate == "2026-09-03")
    }

    @Test func weekdaysRollOverFromAnotherDay() {
        // 2026-07-17 is a Friday.
        #expect(parseQuickAdd("x saturday", today: "2026-07-17").dueDate == "2026-07-18")
        #expect(parseQuickAdd("x friday", today: "2026-07-17").dueDate == "2026-07-24")
        #expect(parseQuickAdd("x next week", today: "2026-07-17").dueDate == "2026-07-20")
        #expect(parseQuickAdd("x next friday", today: "2026-07-17").dueDate == "2026-07-24")
        #expect(parseQuickAdd("x in 30 days", today: today).dueDate == "2026-08-13")
    }

    @Test func highlightsExactRangesWithoutChangingWhitespaceOrEmoji() {
        let input = "  📦 Ship tomorrow\n  at 9am p2 #Home office @deep work {in 3 days} for 45m"
        let result = parseQuickAddPreview(input, today: today, projectNames: ["Home", "Home office"], labelNames: ["deep work"])
        let expected: [(TokenKind, String)] = [
            (.date, "tomorrow"), (.time, "at 9am"), (.priority, "p2"), (.project, "#Home office"),
            (.label, "@deep work"), (.deadline, "{in 3 days}"), (.duration, "for 45m"),
        ]
        #expect(result.tokens.map(\.kind) == expected.map(\.0))
        #expect(result.tokens.map { text($0, in: input) } == expected.map(\.1))
        #expect(result.parsed.content == "📦 Ship")
        #expect(result.parsed.projectName == "Home office")
        #expect(result.parsed.deadlineDate == "2026-07-17")
    }

    @Test func followsAPhraseAsItIsTyped() {
        #expect(parseQuickAddPreview("Pay rent tomorro", today: today).tokens.isEmpty)
        #expect(parseQuickAddPreview("Pay rent tomorrow", today: today).parsed.dueDate == "2026-07-15")
        #expect(parseQuickAddPreview("Pay rent tomor", today: today).parsed.dueDate == nil)
    }

    @Test func onlyKnownProjectsAndLabelsCountWhenNamesAreGiven() {
        let result = parseQuickAddPreview("Read #Homeopathy @unknown #HOME @Errands", today: today, projectNames: ["Home"], labelNames: ["errands"])
        #expect(result.parsed.content == "Read #Homeopathy @unknown")
        #expect(result.parsed.projectName == "Home")
        #expect(result.parsed.labelNames == ["errands"])
        #expect(parseQuickAddPreview("Read #Home", today: today, projectNames: []).parsed.content == "Read #Home")
    }

    @Test func aTitleMadeOnlyOfDetailsKeepsThemAsText() {
        let result = parseQuickAddPreview("tomorrow p1", today: today)
        #expect(result.tokens.isEmpty)
        #expect(result.parsed.content == "tomorrow p1")
    }

    @Test func oversizedPhrasesStayLiteralInsteadOfThrowing() {
        #expect(parseQuickAddPreview("Plan in 99999999999999999999 days for 999h", today: today).tokens.isEmpty)
        #expect(parseQuickAddPreview("Plan for 24h", today: today).parsed.durationMinutes == 1440)
    }
}

@Suite struct NaturalLanguageTests {
    private func task(_ phrase: String) -> QuickAddParse { parseQuickAdd("Task \(phrase)", today: today) }
    private let empty = p("Task")

    @Test(arguments: [
        ("Call mom tomorrow at 5pm remind me 10 minutes before", p("Call mom").with { $0.dueDate = "2026-07-15"; $0.dueTime = "17:00"; $0.reminderOffset = 10 }),
        ("Call mom remind me an hour before, tomorrow at 5pm", p("Call mom").with { $0.dueDate = "2026-07-15"; $0.dueTime = "17:00"; $0.reminderOffset = 60 }),
        ("Call mom tomorrow remind me 2 days before", p("Call mom").with { $0.dueDate = "2026-07-15"; $0.reminderOffset = 2 * dayMinutes }),
        // Without a date there's nothing to be before.
        ("Task remind me 10 minutes before", p("Task remind me 10 minutes before")),
    ])
    func remindersBeforeTheDate(input: String, expected: QuickAddParse) {
        #expect(parseQuickAdd(input, today: today) == expected)
    }

    @Test(arguments: [
        ("at noon", "12:00"), ("at midnight", "00:00"), ("noon", "12:00"), ("at 5 pm", "17:00"), ("at 3:00 PM", "15:00"),
        ("at 5 a.m.", "05:00"), ("at 5 p.m.", "17:00"), ("at 05:00pm", "17:00"), ("5pm", "17:00"), ("5 pm", "17:00"),
        ("at 12 am", "00:00"), ("at 12 p.m.", "12:00"), ("17:30", "17:30"), ("at 5pm.", "17:00"),
    ])
    func clocks(phrase: String, time: String) {
        #expect(task(phrase) == empty.with { $0.dueDate = today; $0.dueTime = time })
    }

    @Test(arguments: [
        ("tomorrow morning", "2026-07-15", "09:00"), ("this morning", today, "09:00"),
        ("this afternoon", today, "15:00"), ("this evening", today, "18:00"), ("tonight", today, "18:00"),
        ("tomorrow evening", "2026-07-15", "18:00"), ("tomorrow morning at 10am", "2026-07-15", "10:00"),
    ])
    func partsOfTheDay(phrase: String, date: String, time: String) {
        #expect(task(phrase) == empty.with { $0.dueDate = date; $0.dueTime = time })
    }

    @Test(arguments: [
        ("in two days", "2026-07-16"), ("in 2 weeks", "2026-07-28"), ("next month", "2026-08-14"), ("next year", "2027-07-14"),
        ("in a week", "2026-07-21"), ("a week from now", "2026-07-21"), ("2 days from now", "2026-07-16"),
        ("in twenty-one days", "2026-08-04"), ("in twenty one days", "2026-08-04"), ("in two months", "2026-09-14"),
        ("September 15", "2026-09-15"), ("Sep 15", "2026-09-15"), ("15 Sep", "2026-09-15"), ("15th September", "2026-09-15"),
        ("September 15th", "2026-09-15"), ("Sep. 15, 2027", "2027-09-15"), ("on Friday", "2026-07-17"), ("this Friday", "2026-07-17"),
        ("coming Monday", "2026-07-20"), ("upcoming Monday", "2026-07-20"), ("on the 1st", "2026-08-01"), ("the 15th", "2026-07-15"),
        ("on the twenty-first", "2026-07-21"), ("due Friday", "2026-07-17"), ("due by Friday", "2026-07-17"), ("by Friday", "2026-07-17"),
        ("due on Friday", "2026-07-17"), ("3/9", "2026-09-03"), ("9/3", "2027-03-09"),
    ])
    func dates(phrase: String, date: String) {
        #expect(task(phrase) == empty.with { $0.dueDate = date })
    }

    @Test(arguments: [
        ("for 2 hours", 120), ("for 90 minutes", 90), ("for 2 hrs", 120), ("for 30 mins", 30), ("for an hour", 60),
        ("for half an hour", 30), ("for 1h 30m", 90), ("for 1.5 hours", 90), ("for two hours", 120),
        ("for one hour and thirty minutes", 90), ("for 1h30m", 90), ("for an hour and a half", 90), ("for a quarter of an hour", 15),
    ])
    func durations(phrase: String, minutes: Int) {
        #expect(task(phrase) == empty.with { $0.durationMinutes = minutes })
    }

    @Test(arguments: [
        ("daily", "every day", today), ("weekly", "every week", today), ("monthly", "every month", today),
        ("yearly", "every year", today), ("every fortnight", "every 2 weeks", today),
        ("every weekend", "every saturday, sunday", "2026-07-18"),
        ("every Monday and Wednesday", "every monday, wednesday", "2026-07-15"),
        ("every Mon, Wed, Fri", "every monday, wednesday, friday", "2026-07-15"),
        ("every Mon,Wed,Fri", "every monday, wednesday, friday", "2026-07-15"),
        ("the first Friday of every month", "every 1st friday", "2026-08-07"),
        ("every 2nd Friday", "every 2nd friday", "2026-08-14"), ("every last friday", "every last friday", "2026-07-31"),
        ("1st of every month", "every 1st", "2026-08-01"), ("every month on the first Friday", "every 1st friday", "2026-08-07"),
        ("every! second Friday", "every! 2nd friday", "2026-08-14"), ("every! Mon and Wed", "every! monday, wednesday", "2026-07-15"),
    ])
    func repeats(phrase: String, rule: String, date: String) {
        #expect(task(phrase) == empty.with { $0.recurrence = rule; $0.dueDate = date })
    }

    @Test(arguments: [
        ("deadline Friday", "2026-07-17"), ("deadline by September 15", "2026-09-15"), ("{in 2 weeks}", "2026-07-28"),
        ("{next month}", "2026-08-14"), ("{September 15th}", "2026-09-15"), ("{in twenty one days}", "2026-08-04"),
        ("{ next month }", "2026-08-14"),
    ])
    func deadlines(phrase: String, date: String) {
        #expect(task(phrase) == empty.with { $0.deadlineDate = date })
    }

    @Test(arguments: [
        ("Remind me tomorrow to call mom", "call mom", "2026-07-15T09:00"),
        ("Remind me tomorrow at noon to call mom", "call mom", "2026-07-15T12:00"),
        ("Call mom remind me at 5 pm", "Call mom", "2026-07-14T17:00"),
        ("Remind me this afternoon to call mom", "call mom", "2026-07-14T15:00"),
        ("Remind me tomorrow morning at 10am to call mom", "call mom", "2026-07-15T10:00"),
        ("Remind me to call mom tomorrow at 5pm", "call mom", "2026-07-15T17:00"),
    ])
    func reminders(input: String, content: String, at: String) {
        #expect(parseQuickAdd(input, today: today) == p(content).with { $0.reminderAt = at })
    }

    @Test(arguments: [
        "around 3", "around 3pm", "at 3ish", "biweekly", "twice a week", "at 13 pm", "at 25:30", "at 5 p", "at 1.5", "for 25.5 hours",
        "for 0.001 hours", "for 1h 30", "for 1.5 ho", "every second", "every 32nd Friday", "every 2th Friday", "every 6th Friday",
        "every 2nd Friday of", "every Monday and Wedn", "every Mon, Wed, F", "every Mon, Wed, nonsense", "{noon}", "{some Friday}",
        "{next month", "February 30", "Sep 31", "remind me tomorrow at 13 pm", "remind me tomorrow at 5 p", "remind me tomorrow around 3",
        "in 99999999999999999999 weeks", "every 9999999999999999999 days",
    ])
    func ambiguousInvalidOrUnfinishedPhrasesStayAsText(phrase: String) {
        #expect(task(phrase) == p("Task \(phrase)"))
    }

    @Test func punctuationCantDropTheDate() {
        let input = "Task tomorrow, at 5 pm. p1! #Home office, @deep work!"
        let result = parseQuickAddPreview(input, today: today, projectNames: ["Home office"], labelNames: ["deep work"])
        #expect(result.parsed == empty.with {
            $0.dueDate = "2026-07-15"; $0.dueTime = "17:00"; $0.priority = 1; $0.projectName = "Home office"; $0.labelNames = ["deep work"]
        })
        #expect(result.tokens.map { text($0, in: input) } == ["tomorrow,", "at 5 pm.", "p1!", "#Home office,", "@deep work!"])
    }

    @Test func keepsPunctuationThatBelongsToNames() {
        #expect(
            parseQuickAddPreview("Task! #Home! @later?", today: today, projectNames: ["Home", "Home!"], labelNames: ["later?"]).parsed ==
                p("Task!").with { $0.projectName = "Home!"; $0.labelNames = ["later?"] }
        )
    }

    @Test func monthAndYearOffsetsClampAtMonthEnds() {
        #expect(parseQuickAdd("Task next month", today: "2026-01-31").dueDate == "2026-02-28")
        #expect(parseQuickAdd("Task next year", today: "2028-02-29").dueDate == "2029-02-28")
        #expect(parseQuickAdd("Task September 15", today: "2026-10-01").dueDate == "2027-09-15")
        #expect(parseQuickAdd("Task the 31st", today: "2026-04-30").dueDate == "2026-05-31")
    }
}
