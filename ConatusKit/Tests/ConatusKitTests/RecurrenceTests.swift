import Testing
@testable import ConatusKit

// Android's RecurrenceTest, which ports the server's lib/recurrence tests: all three must move
// repeating tasks on alike. 2026-07-14 is a Tuesday.
@Suite struct RecurrenceTests {
    static let cases: [(String, String?)] = [
        ("every day", "every day"), ("Every Day", "every day"), ("every week", "every week"), ("every month", "every month"),
        ("every year", "every year"), ("every days", "every day"), ("every 1 day", "every day"), ("every 2 weeks", "every 2 weeks"),
        ("every 3 day", "every 3 days"), ("every 30 days", "every 30 days"), ("every monday", "every monday"), ("every Mon", "every monday"),
        ("every sun", "every sunday"), ("every 2 years", "every 2 years"), ("every 10 Years", "every 10 years"), ("every 0 days", nil),
        ("every", nil), ("daily", "every day"), ("everyday", nil), ("every! day", "every! day"), ("Every! 3 Weeks", "every! 3 weeks"),
        ("every! monday", "every! monday"), ("every! weekday", "every! weekday"), ("every! last day", "every! last day"),
        ("every! 15th", "every! 15th"), ("every! other tue", "every! other tuesday"), ("every!", nil), ("every! garbage", nil),
        ("every! 0 days", nil), ("every other day", "every 2 days"), ("every Other Week", "every 2 weeks"),
        ("every other months", "every 2 months"), ("every other monday", "every other monday"), ("every other Mon", "every other monday"),
        ("every other year", "every 2 years"), ("every other", nil), ("every weekday", "every weekday"), ("every weekdays", "every weekday"),
        ("every last day", "every last day"), ("every last days", "every last day"), ("every last", nil), ("every 1st", "every 1st"),
        ("every 2nd", "every 2nd"), ("every 3rd", "every 3rd"), ("every 15th", "every 15th"), ("every 21st", "every 21st"),
        ("every 22nd", "every 22nd"), ("every 31st", "every 31st"), ("every 0th", nil), ("every 32nd", nil), ("every 31th", nil),
        ("every 3st", nil), ("every 15", nil), ("weekly", "every week"), ("monthly", "every month"), ("yearly", "every year"),
        ("fortnightly", "every 2 weeks"), ("biweekly", nil), ("twice a week", nil), ("every fortnight", "every 2 weeks"),
        ("every two weeks", "every 2 weeks"), ("every twenty-one days", "every 21 days"), ("every weekend", "every saturday, sunday"),
        ("every Monday and Wednesday", "every monday, wednesday"), ("every Mon,Wed,Fri", "every monday, wednesday, friday"),
        ("every Fri, Mon, and Wed", "every monday, wednesday, friday"), ("every monday, monday", "every monday"),
        ("every! Sun and Sat", "every! saturday, sunday"), ("every Mon and", nil), ("every Mon and someday", nil),
        ("every 2nd Friday", "every 2nd friday"), ("every fifth Monday", "every 5th monday"), ("every last Fri", "every last friday"),
        ("the first Friday of every month", "every 1st friday"), ("the first Friday of every! month", "every! 1st friday"),
        ("1st of every month", "every 1st"), ("every month on the twenty-first", "every 21st"), ("every 6th Friday", nil),
        ("every 2th Friday", nil), ("every twenty first nonsense", nil), ("every 999999999999999 days", nil),
    ]

    @Test func parsesRulesLikeTheServer() {
        for (input, expected) in Self.cases {
            #expect(parseRecurrence(input) == expected, "\(input)")
        }
    }

    @Test func canonicalRulesParseToThemselves() {
        for canonical in Self.cases.compactMap(\.1) {
            #expect(parseRecurrence(canonical) == canonical, "\(canonical)")
        }
    }

    private func next(_ rule: String, _ from: String, _ today: String) throws -> String {
        try nextOccurrence(rule, from: from, today: today)
    }

    @Test func stepsAndCatchesUp() throws {
        let today = "2026-07-14"
        #expect(try next("every day", today, today) == "2026-07-15")
        #expect(try next("every day", "2026-07-07", today) == "2026-07-15")
        #expect(try next("every 3 days", "2026-07-07", today) == "2026-07-16")
        #expect(try next("every week", today, today) == "2026-07-21")
        #expect(try next("every monday", "2026-07-06", today) == "2026-07-20")
        #expect(try next("every tuesday", today, today) == "2026-07-21")
        #expect(try next("every wednesday", "2026-07-22", today) == "2026-07-29")
        #expect(try next("every month", "2026-01-31", "2026-01-31") == "2026-02-28")
        #expect(try next("every month", "2026-01-31", "2026-03-01") == "2026-03-31")
        #expect(try next("every year", "2024-02-29", "2024-02-29") == "2025-02-28")
    }

    @Test func everyBangCountsFromTheCompletionDay() throws {
        let today = "2026-07-14"
        #expect(try next("every! 3 days", "2026-07-07", today) == "2026-07-17")
        #expect(try next("every! day", today, today) == "2026-07-15")
        #expect(try next("every! 2 weeks", "2026-06-01", today) == "2026-07-28")
        #expect(try next("every! monday", "2026-07-27", today) == "2026-07-20")
        #expect(try next("every monday", "2026-07-27", today) == "2026-08-03")
        #expect(try next("every! monday", "2026-01-01", "2026-07-13") == "2026-07-20")
    }

    @Test func weekdays() throws {
        let today = "2026-07-14"
        #expect(try next("every weekday", today, today) == "2026-07-15")
        #expect(try next("every weekday", "2026-07-17", "2026-07-17") == "2026-07-20")
        #expect(try next("every weekday", "2026-07-18", "2026-07-18") == "2026-07-20")
        #expect(try next("every weekday", "2026-07-01", "2026-07-17") == "2026-07-20")
        #expect(try next("every weekday", "2026-07-24", today) == "2026-07-27")
        #expect(try next("every! weekday", "2026-07-24", today) == "2026-07-15")
    }

    @Test func everyOtherWeekdayKeepsItsFortnight() throws {
        #expect(try next("every other monday", "2026-07-06", "2026-07-06") == "2026-07-20")
        #expect(try next("every other monday", "2026-07-13", "2026-07-14") == "2026-07-27")
        #expect(try next("every other monday", "2026-07-06", "2026-08-04") == "2026-08-17")
        #expect(try next("every monday", "2026-07-06", "2026-08-04") == "2026-08-10")
        #expect(try next("every other monday", "2026-07-08", "2026-07-08") == "2026-07-13")
        #expect(try next("every other monday", "2026-07-27", "2026-07-14") == "2026-08-10")
        #expect(try next("every! other monday", "2026-01-05", "2026-07-14") == "2026-07-20")
    }

    @Test func monthEndsAndMonthDays() throws {
        #expect(try next("every last day", "2026-01-31", "2026-01-31") == "2026-02-28")
        #expect(try next("every last day", "2028-01-31", "2028-02-01") == "2028-02-29")
        #expect(try next("every last day", "2026-06-30", "2026-06-30") == "2026-07-31")
        #expect(try next("every last day", "2026-12-31", "2026-12-31") == "2027-01-31")
        #expect(try next("every last day", "2026-07-10", "2026-07-10") == "2026-07-31")
        #expect(try next("every last day", "2026-01-31", "2026-07-14") == "2026-07-31")
        #expect(try next("every 15th", "2026-07-15", "2026-07-15") == "2026-08-15")
        #expect(try next("every 15th", "2026-05-15", "2026-07-14") == "2026-07-15")
        #expect(try next("every 1st", "2026-07-01", "2026-07-01") == "2026-08-01")
        #expect(try next("every 31st", "2026-01-31", "2026-01-31") == "2026-02-28")
        #expect(try next("every 31st", "2026-01-31", "2026-02-28") == "2026-03-31")
        #expect(try next("every 31st", "2026-01-31", "2026-03-01") == "2026-03-31")
        #expect(try next("every 15th", "2026-07-20", "2026-07-20") == "2026-08-15")
        #expect(try next("every 15th", "2026-12-15", "2026-12-15") == "2027-01-15")
        #expect(try next("every! 15th", "2025-01-15", "2026-07-14") == "2026-07-15")
    }

    @Test func multiYearIntervals() throws {
        #expect(try next("every 2 years", "2026-07-14", "2026-07-14") == "2028-07-14")
        #expect(try next("every 2 years", "2020-02-29", "2026-07-14") == "2028-02-29")
    }

    @Test func endDatesAreInclusive() throws {
        #expect(try nextOccurrenceWithinEnd("every week", from: "2026-07-14", today: "2026-07-14", endDate: "2026-07-21") == "2026-07-21")
        #expect(try nextOccurrenceWithinEnd("every week", from: "2026-07-21", today: "2026-07-21", endDate: "2026-07-21") == nil)
        #expect(try nextOccurrenceWithinEnd("every 2nd friday", from: "2026-08-14", today: "2026-08-14", endDate: "2026-09-11") == "2026-09-11")
        #expect(try nextOccurrenceWithinEnd("every 2nd friday", from: "2026-09-11", today: "2026-09-11", endDate: "2026-09-11") == nil)
    }

    @Test func firstOccurrences() throws {
        let today = "2026-07-14"
        #expect(try firstOccurrence("every day", today: today) == today)
        #expect(try firstOccurrence("every 3 weeks", today: today) == today)
        #expect(try firstOccurrence("every! month", today: today) == today)
        #expect(try firstOccurrence("every friday", today: today) == "2026-07-17")
        #expect(try firstOccurrence("every tuesday", today: today) == "2026-07-21")
        #expect(try firstOccurrence("every 20th", today: today) == "2026-07-20")
        #expect(try firstOccurrence("every weekday", today: today) == "2026-07-15")
    }

    @Test(arguments: [
        ("every monday, wednesday, friday", "2026-07-13", "2026-07-14", "2026-07-15"),
        ("every monday, wednesday, friday", "2026-07-17", "2026-07-17", "2026-07-20"),
        ("every saturday, sunday", "2026-07-18", "2026-07-18", "2026-07-19"),
        ("every saturday, sunday", "2026-07-19", "2026-07-19", "2026-07-25"),
        ("every 2nd friday", "2026-07-10", "2026-07-14", "2026-08-14"),
        ("every 2nd friday", "2026-08-14", "2026-08-14", "2026-09-11"),
        ("every 1st friday", "2026-07-03", "2026-08-07", "2026-09-04"),
        ("every last friday", "2026-01-30", "2026-01-30", "2026-02-27"),
        ("every last friday", "2028-01-28", "2028-01-28", "2028-02-25"),
        ("every 5th monday", "2026-06-29", "2026-06-29", "2026-08-31"),
        ("every 5th monday", "2026-08-31", "2026-08-31", "2026-11-30"),
        ("every 1st friday", "2020-01-03", "2026-07-14", "2026-08-07"),
        ("every! 2nd friday", "2026-12-11", "2026-07-14", "2026-08-14"),
        ("every! monday, wednesday", "2026-12-14", "2026-07-14", "2026-07-15"),
    ])
    func weekdayListsAndMonthlyWeekdays(rule: String, from: String, today: String, expected: String) throws {
        #expect(try next(rule, from, today) == expected)
    }

    @Test func rejectsUnsupportedRules() {
        #expect(throws: RecurrenceError.unsupported("every garbage")) {
            try nextOccurrence("every garbage", from: "2026-07-14", today: "2026-07-14")
        }
    }

    @Test func aMonthTooShortForTheDayIsCaughtUpOn() throws {
        #expect(try nextDate("every year", from: "2028-02-29", today: "2028-02-29", endDate: nil, recurrenceDay: nil) == NextDate(dueDate: "2029-02-28", recurrenceDay: 29))
        #expect(try nextDate("every year", from: "2029-02-28", today: "2031-12-01", endDate: nil, recurrenceDay: 29) == NextDate(dueDate: "2032-02-29", recurrenceDay: nil))
        // Counted from the completion, so the earlier day doesn't matter.
        #expect(try nextDate("every! month", from: "2027-01-31", today: "2027-02-19", endDate: nil, recurrenceDay: 31) == NextDate(dueDate: "2027-03-19", recurrenceDay: nil))
    }

    @Test func aRepeatStartsOnTheDateGivenOrTheFirstAfterItThatFits() throws {
        #expect(try firstOccurrenceFrom("every monday", start: "2026-07-17") == "2026-07-20")
        #expect(try firstOccurrenceFrom("every monday", start: "2026-07-20") == "2026-07-20")
        #expect(try firstOccurrenceFrom("every 3 days", start: "2026-07-17") == "2026-07-17")
    }

    @Test func thePickersPartsAndTheRulesTurnIntoEachOther() {
        let rules = [
            "every day", "every 3 days", "every week", "every! 2 weeks", "every month", "every 6 months", "every year",
            "every monday", "every monday, wednesday, friday", "every weekday", "every saturday, sunday", "every other tuesday",
            "every 15th", "every! 1st", "every last day", "every 2nd tuesday", "every last friday",
        ]
        for rule in rules { #expect(repeatParts(rule)?.rule() == rule, "\(rule)") }
        #expect(repeatParts("tomorrow") == nil)
        #expect(RepeatParts(every: 0).rule() == nil)
        // Days only say something for every week, or one day every second week.
        #expect(RepeatParts(unit: "week", every: 3, days: [1]).rule() == "every 3 weeks")
        #expect(RepeatParts(unit: "week", every: 2, days: [1, 3]).rule() == "every 2 weeks")
    }

    @Test func rulesReadAsWords() {
        let labels = [
            "every day": "Every day", "every 3 weeks": "Every 3 weeks", "every weekday": "Every weekday",
            "every monday": "Every Monday", "every saturday, sunday": "Every Saturday and Sunday",
            "every monday, wednesday, friday": "Every Monday, Wednesday and Friday", "every other tuesday": "Every other Tuesday",
            "every 15th": "Every month on the 15th", "every last day": "Every month on the last day", "every 2nd tuesday": "Every month on the 2nd Tuesday",
            "every! 2 weeks": "Every 2 weeks after completion", "something else": "Something else",
        ]
        for (rule, label) in labels { #expect(repeatLabel(rule) == label, "\(rule)") }
    }
}
