import Foundation
import Testing
@testable import ConatusKit

// Android's OrderingTest: the fractional-indexing package's own test vectors.
@Suite struct OrderingTests {
    @Test(arguments: [
        (nil, nil, "a0"), (nil, "a0", "Zz"), (nil, "Zz", "Zy"), ("a0", nil, "a1"),
        ("a1", nil, "a2"), ("a0", "a1", "a0V"), ("a1", "a2", "a1V"), ("a0V", "a1", "a0l"),
        ("Zz", "a0", "ZzV"), ("Zz", "a1", "a0"), (nil, "Y00", "Xzzz"), ("bzz", nil, "c000"),
        ("a0", "a0V", "a0G"), ("a0", "a0G", "a08"), ("b125", "b129", "b127"), ("a0", "a1V", "a1"),
        ("Zz", "a01", "a0"), (nil, "a0V", "a0"), (nil, "b999", "b99"),
    ] as [(String?, String?, String)])
    func matchesTheLibrary(lower: String?, upper: String?, expected: String) throws {
        #expect(try generateKeyBetween(lower, upper) == expected)
    }

    @Test func neighboursInEitherOrder() throws {
        #expect(try generateKeyBetween("a1", "a0") == "a0V")
    }

    @Test func keysSortBetweenTheirNeighboursOverManyInserts() throws {
        var low = "a0"
        let high = "a1"
        for _ in 0..<50 {
            let key = try generateKeyBetween(low, high)
            #expect(key > low && key < high, "\(low) < \(key) < \(high)")
            low = key
        }
    }

    @Test func aBlankKeyFromBeforeOrderingCountsAsTheEnd() {
        #expect(keyBetween("", nil) == "a0")
        #expect(keyAfter(["a0", "", "a1"]) == "a2")
        #expect(keyAfter([String]()) == "a0")
    }

    @Test func rejectsInvalidKeys() {
        #expect(throws: OrderingError.self) { try generateKeyBetween("a00", nil) }
        #expect(throws: OrderingError.self) { try generateKeyBetween("", nil) }
    }
}

// Android's CalendarTest, which ports the server's lib/calendar tests.
@Suite struct CalendarTests {
    private let task = TaskEntity(id: "task-1", projectId: "p", content: "x", dueDate: "2026-01-31", dueTime: "09:30", recurrence: "every month", order: "a0")

    private func dates(_ t: TaskEntity, _ start: String, _ end: String) -> [String] {
        calendarOccurrences([t], start: start, end: end).map(\.date)
    }

    @Test func repeatsFromBeforeTheMonthKeepMonthEndAnchors() {
        let result = calendarOccurrences([task], start: "2026-02-01", end: "2026-04-30")
        #expect(result.map(\.date) == ["2026-02-28", "2026-03-31", "2026-04-30"])
        #expect(result.allSatisfy { $0.projected })
    }

    @Test func theDueDateShowsOnceAndPreviewsStopAtTheEndDate() {
        let daily = task.with { $0.recurrence = "every day"; $0.recurrenceEndDate = "2026-02-02" }
        let result = calendarOccurrences([daily], start: "2026-01-31", end: "2026-02-10")
        #expect(result.map(\.date) == ["2026-01-31", "2026-02-01", "2026-02-02"])
        #expect(result.map(\.projected) == [false, true, true])
    }

    @Test func weekdaysAndFortnights() {
        #expect(dates(task.with { $0.dueDate = "2026-09-04"; $0.recurrence = "every weekday" }, "2026-09-05", "2026-09-08") == ["2026-09-07", "2026-09-08"])
        #expect(dates(task.with { $0.dueDate = "2026-08-03"; $0.recurrence = "every other monday" }, "2026-09-01", "2026-09-30") == ["2026-09-14", "2026-09-28"])
    }

    @Test func completionRelativeRepeatsAssumeOnTimeCompletion() {
        #expect(dates(task.with { $0.recurrence = "every! 3 days" }, "2026-02-01", "2026-02-08") == ["2026-02-03", "2026-02-06"])
    }

    @Test func weekdayListsAndMonthlyWeekdays() {
        #expect(
            dates(task.with { $0.dueDate = "2026-07-13"; $0.recurrence = "every monday, wednesday, friday" }, "2026-07-14", "2026-07-24") ==
                ["2026-07-15", "2026-07-17", "2026-07-20", "2026-07-22", "2026-07-24"]
        )
        #expect(dates(task.with { $0.dueDate = "2026-06-12"; $0.recurrence = "every 2nd friday" }, "2026-07-01", "2026-09-30") == ["2026-07-10", "2026-08-14", "2026-09-11"])
        #expect(dates(task.with { $0.dueDate = "2026-06-29"; $0.recurrence = "every 5th monday" }, "2026-07-01", "2026-11-30") == ["2026-08-31", "2026-11-30"])
    }

    @Test func oneOffAndUnsupportedRulesShowOnlyTheirStoredDate() {
        for rule in [nil, "unsupported rule"] as [String?] {
            #expect(dates(task.with { $0.recurrence = rule }, "2026-01-01", "2026-02-28").count == 1)
            #expect(dates(task.with { $0.recurrence = rule }, "2026-02-01", "2026-02-28").isEmpty)
        }
        #expect(dates(task.with { $0.dueDate = nil }, "2026-01-01", "2026-02-28").isEmpty)
    }

    @Test func monthGridsStartOnTheWeeksFirstDay() {
        #expect(monthGridStart(YearMonth(year: 2027, month: 5), weekStart: .monday) == LocalDate(iso: "2027-04-26"))
        #expect(monthGridStart(YearMonth(year: 2027, month: 5), weekStart: weekStartOf(0)) == LocalDate(iso: "2027-04-25"))
    }
}

// Android's TodayTest.
@Suite struct TodayTests {
    private let today = LocalDate(year: 2026, month: 10, day: 26)!

    private func task(_ id: String, _ due: String?, time: String? = nil, priority: Int = 4, order: String = "a", done: Bool = false) -> TaskEntity {
        TaskEntity(
            id: id, projectId: "p", content: id, priority: priority, dueDate: due, dueTime: time, isCompleted: done,
            order: order, updatedAt: "2026-10-26T10:00:00.000Z"
        )
    }

    @Test func splitsOverdueFromTodayAndLeavesOutLaterUndatedAndCompletedTasks() {
        let groups = groupToday([
            task("late", "2026-10-24"), task("now", "2026-10-26"), task("later", "2026-10-27"),
            task("undated", nil), task("done", "2026-10-26", done: true), task("broken", "26/10/2026"),
        ], today: today)
        #expect(groups.overdue.map(\.id) == ["late"])
        #expect(groups.today.map(\.id) == ["now"])
    }

    @Test func overdueRunsOldestFirst() {
        let groups = groupToday([task("b", "2026-10-25"), task("a", "2026-10-20"), task("c", "2026-10-22")], today: today)
        #expect(groups.overdue.map(\.id) == ["a", "c", "b"])
    }

    @Test func timedTasksComeFirstInTimeOrderThenPriorityThenProjectOrder() {
        let groups = groupToday([
            task("p4", "2026-10-26", priority: 4, order: "a"), task("at10", "2026-10-26", time: "10:00"),
            task("p1", "2026-10-26", priority: 1), task("at0730", "2026-10-26", time: "07:30"),
            task("p4-second", "2026-10-26", priority: 4, order: "b"),
        ], today: today)
        #expect(groups.today.map(\.id) == ["at0730", "at10", "p1", "p4", "p4-second"])
    }

    @Test func todayFollowsTheAccountsTimeZoneNotThePhones() {
        // 23:30 UTC on 25 October is already 26 October in Auckland.
        let now = ISO8601DateFormatter().date(from: "2026-10-25T23:30:00Z")!
        #expect(todayIn("Pacific/Auckland", now: now) == LocalDate(iso: "2026-10-26"))
        #expect(todayIn("UTC", now: now) == LocalDate(iso: "2026-10-25"))
        #expect(todayIn("Not/AZone", now: now) == LocalDate.today(in: .current, now: now))
    }

    @Test func tasksCompletedInThisVisitStayInPlaceWhenKept() {
        let tasks = [
            task("a", "2026-10-26", time: "08:00", done: true),
            task("b", "2026-10-26", time: "09:00"),
        ]
        #expect(groupToday(tasks, today: today).today.map(\.id) == ["b"])
        #expect(groupToday(tasks, today: today, keep: ["a"]).today.map(\.id) == ["a", "b"])
    }
}

// Android's FormatTest.
@Suite struct FormatTests {
    private let today = LocalDate(year: 2026, month: 10, day: 26)! // a Monday
    private let en = Locale(identifier: "en_GB")

    private let dots = "dd.MM.yyyy"

    @Test func datesFollowEachOfTheAccountsFormats() {
        let date = LocalDate(year: 2026, month: 3, day: 9)!
        #expect(formatDate(date, format: "yyyy-MM-dd") == "2026-03-09")
        #expect(formatDate(date, format: "MM/dd/yyyy") == "03/09/2026")
        #expect(formatDate(date, format: "dd/MM/yyyy") == "09/03/2026")
        #expect(formatDate(date, format: "dd.MM.yyyy") == "09.03.2026")
        #expect(formatDate(date, format: dateFormatFor("dd MMM yyyy", locale: Locale(identifier: "de_DE"))) == "09 Mar 2026")
        #expect(formatDate(date, format: dateFormatFor("dd.MM.yyyy", locale: Locale(identifier: "en_US"))) == "09.03.2026")
    }

    @Test func withoutAKnownFormatThePhonesOwnOrderDecides() {
        #expect(dateFormatFor(nil, locale: Locale(identifier: "en_US")) == "MM/dd/yyyy")
        #expect(dateFormatFor(nil, locale: Locale(identifier: "en_GB")) == "dd/MM/yyyy")
        #expect(dateFormatFor(nil, locale: Locale(identifier: "de_DE")) == "dd.MM.yyyy")
        #expect(dateFormatFor("d MMM", locale: Locale(identifier: "sv_SE")) == "yyyy-MM-dd")
    }

    @Test func withoutAServerThePhonesFirstDayOfTheWeekApplies() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 1
        #expect(DatePrefs(format: nil, weekStart: nil, locale: en, calendar: calendar).weekStart == .sunday)
        calendar.firstWeekday = 2
        #expect(DatePrefs(format: nil, weekStart: nil, locale: en, calendar: calendar).weekStart == .monday)
        #expect(DatePrefs(format: "MM/dd/yyyy", weekStart: 6, locale: en, calendar: calendar) == DatePrefs(format: "MM/dd/yyyy", weekStart: .saturday))
    }

    @Test func namesTheComingDays() {
        #expect(dueLabel(today, today: today, format: dots, locale: en) == "Today")
        #expect(dueLabel(today.plusDays(1), today: today, format: dots, locale: en) == "Tomorrow")
        #expect(dueLabel(today.plusDays(2), today: today, format: dots, locale: en) == "Wednesday")
        #expect(dueLabel(today.plusDays(6), today: today, format: dots, locale: en) == "Sunday")
    }

    @Test func anyOtherDayIsTheDateInTheAccountsFormat() {
        #expect(dueLabel(today.plusDays(7), today: today, format: dots, locale: en) == "02.11.2026")
        #expect(dueLabel(today.minusDays(1), today: today, format: dots, locale: en) == "25.10.2026")
        #expect(dueLabel(LocalDate(year: 2027, month: 1, day: 5)!, today: today, format: "MM/dd/yyyy", locale: en) == "01/05/2027")
    }

    @Test func daysGoneByNameThePastWeek() {
        #expect(pastDateLabel(today, today: today, format: dots, locale: en) == "Today")
        #expect(pastDateLabel(today.minusDays(1), today: today, format: dots, locale: en) == "Yesterday")
        #expect(pastDateLabel(today.minusDays(6), today: today, format: dots, locale: en) == "Tuesday")
        #expect(pastDateLabel(today.minusDays(7), today: today, format: dots, locale: en) == "19.10.2026")
        #expect(pastDateLabel(today.plusDays(1), today: today, format: dots, locale: en) == "27.10.2026")
    }

    @Test func deadlinesReadBackOnceTheyveGoneBy() {
        #expect(deadlineLabel(today.minusDays(1), today: today, format: dots, locale: en) == "Yesterday")
        #expect(deadlineLabel(today.plusDays(1), today: today, format: dots, locale: en) == "Tomorrow")
        #expect(deadlineLabel(today.plusDays(21), today: today, format: dots, locale: en) == "16.11.2026")
    }

    @Test func theShortFormAbbreviatesWeekdaysButKeepsTomorrowWhole() {
        #expect(shortDueLabel(today.plusDays(1), today: today, format: dots, locale: en) == "Tomorrow")
        #expect(shortDueLabel(today.plusDays(2), today: today, format: dots, locale: en) == "Wed")
        #expect(shortDueLabel(today.plusDays(7), today: today, format: dots, locale: en) == "02.11.2026")
    }

    @Test func timesFollowThePhonesClockFormat() {
        let us = Locale(identifier: "en_US")
        #expect(timeLabel("19:00", use24Hour: true, locale: us) == "19:00")
        #expect(timeLabel("19:00", use24Hour: false, locale: us) == "7:00 PM")
        #expect(timeLabel("09:30:00", use24Hour: true, locale: us) == "09:30")
        #expect(timeLabel("19:05:45", use24Hour: false, locale: us) == "7:05 PM")
        #expect(timeLabel("19:05:99", use24Hour: true, locale: us) == "19:05:99")
        #expect(timeLabel("not a time", use24Hour: true, locale: us) == "not a time")
        #expect(uses24HourClock(Locale(identifier: "en_GB")))
        #expect(!uses24HourClock(us))
    }

    @Test func durationsReadLikeTheWeb() {
        #expect(durationLabel(20) == "20m")
        #expect(durationLabel(180) == "3h")
        #expect(durationLabel(90) == "1h 30m")
    }
}

@Suite struct LocalDateTests {
    @Test func parsesAndPrintsISODates() {
        #expect(LocalDate(iso: "2026-07-14")?.iso == "2026-07-14")
        #expect(LocalDate(iso: "2026-02-29") == nil)
        #expect(LocalDate(iso: "2028-02-29") != nil)
        #expect(LocalDate(iso: "26/10/2026") == nil)
        #expect(LocalDate(iso: "2026-7-14") == nil)
    }

    @Test func knowsTheDayOfTheWeek() {
        #expect(LocalDate(iso: "2026-07-14")!.dayOfWeek == .tuesday)
        #expect(LocalDate(iso: "2026-07-19")!.weekday == 0)
        #expect(LocalDate(iso: "1970-01-01")!.dayOfWeek == .thursday)
        #expect(LocalDate(iso: "1900-03-01")!.dayOfWeek == .thursday)
    }

    @Test func roundTripsEpochDays() {
        for iso in ["1970-01-01", "2000-02-29", "1600-03-01", "0001-01-01", "9999-12-31"] {
            let date = LocalDate(iso: iso)!
            #expect(LocalDate(epochDay: date.epochDay) == date, "\(iso)")
        }
        #expect(LocalDate(iso: "1970-01-02")!.epochDay == 1)
    }

    @Test func addsMonthsAndClampsLikeJava() {
        #expect(LocalDate(iso: "2026-01-31")!.plusMonths(1).iso == "2026-02-28")
        #expect(LocalDate(iso: "2028-02-29")!.plusMonths(12).iso == "2029-02-28")
        #expect(LocalDate(iso: "2026-03-31")!.plusMonths(-1).iso == "2026-02-28")
        #expect(LocalDate(iso: "2026-01-15")!.plusMonths(-13).iso == "2024-12-15")
    }

    @Test func refusesDatesOutsideJavasRange() {
        #expect(LocalDate(iso: "2026-07-14")!.addingDays(9_007_199_254_740_991) == nil)
        #expect(LocalDate(iso: "2026-07-14")!.addingMonths(Int.max) == nil)
    }
}

@Suite struct ExtensionQueryTests {
    @Test func widgetTodayStateBoundsRowsAndKeepsTotalCount() async throws {
        let db = try ConatusDatabase.inMemory()
        let today = LocalDate(iso: "2026-11-10")!
        try await db.write { db in
            try db.projects.upsert([ProjectEntity(id: "p1", name: "Inbox", isInbox: true, order: "a0")])
            try db.tasks.upsert([
                TaskEntity(id: "t1", projectId: "p1", content: "Overdue", dueDate: "2026-11-09", order: "a0"),
                TaskEntity(id: "t2", projectId: "p1", content: "Today 1", dueDate: "2026-11-10", order: "a1"),
                TaskEntity(id: "t3", projectId: "p1", content: "Today 2", dueDate: "2026-11-10", order: "a2"),
                TaskEntity(id: "t4", projectId: "p1", content: "Today 3", dueDate: "2026-11-10", order: "a3"),
                TaskEntity(id: "t5", projectId: "p1", content: "Tomorrow", dueDate: "2026-11-11", order: "a4"),
            ])
        }
        let state = try await db.read { try WidgetTodayState.fetch($0, today: today, limit: 2) }
        #expect(state.open == 4)
        #expect(state.rows.map(\.id) == ["t1", "t2"])
    }

    @Test func quickAddLookupsExcludesArchivedAndDeletedProjects() async throws {
        let db = try ConatusDatabase.inMemory()
        try await db.write { db in
            try db.projects.upsert([
                ProjectEntity(id: "p1", name: "Inbox", isInbox: true, order: "a0"),
                ProjectEntity(id: "p2", name: "Work", order: "a1"),
                ProjectEntity(id: "p3", name: "Old", order: "a2", isArchived: true),
                ProjectEntity(id: "p4", name: "Gone", order: "a3", deletedAt: "2026-11-01T00:00:00Z"),
            ])
            try db.labels.upsert([LabelEntity(id: "l1", name: "urgent", order: "a0")])
        }
        let lookups = try await db.read { try QuickAddLookups.fetch($0) }
        #expect(lookups.projectNames == ["Inbox", "Work"])
        #expect(lookups.labelNames == ["urgent"])
    }
}
