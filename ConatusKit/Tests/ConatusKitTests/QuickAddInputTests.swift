import Testing
@testable import ConatusKit

// Android's QuickAddInputTest.

@Suite struct QuickAddInputTests {
    private let labels = [LabelEntity(id: "l1", name: "urgent", color: "", isFavorite: false, order: "a"), LabelEntity(id: "l2", name: "home", color: "", isFavorite: false, order: "b")]
    private var context: QuickAddContext {
        QuickAddContext(projects: ["Inbox", "Work"], labels: labels.map(\.name), today: LocalDate(iso: "2026-11-16")!, dateFormat: "dd/MM/yyyy")
    }

    private func task(_ input: QuickAddInput) -> TaskEntity {
        quickAddTask(context.preview(input.text).parsed, picks: input.picks, labels: labels, today: "2026-11-16")
    }

    private func edit(_ input: inout QuickAddInput, _ edit: TaskEdit) {
        input.pick(context, edit.kinds) { $0.edit = $0.edit.then(edit) }
    }

    @Test func aPickedChoiceTakesItsTypedPhraseOutKeepingTheCursor() {
        let text = "Pay rent tomorrow p1"
        let removed = removing(context.preview(text).tokens.filter { $0.kind == .date }, from: text, cursor: 20)
        #expect(removed.text == "Pay rent p1")
        #expect(removed.cursor == 11)
        let leading = "tomorrow pay rent"
        #expect(removing(context.preview(leading).tokens, from: leading, cursor: 17).text == "pay rent")
    }

    @Test func onlyPhrasesTypedJustNowCountAsTyped() {
        let before = context.preview("Pay rent").tokens
        #expect(typedKinds(before: before, after: context.preview("Pay rent tomorrow").tokens) == [.date])
        #expect(typedKinds(before: context.preview("Pay rent tomorrow").tokens, after: context.preview("Pay rent tomorrow please").tokens).isEmpty)
    }

    @Test func pickingADateReplacesTheTypedOne() {
        var input = QuickAddInput(text: "Call mom tomorrow")
        edit(&input, TaskEdit(dueDate: .init("2026-11-20")))
        #expect(input.text == "Call mom")
        #expect(task(input).dueDate == "2026-11-20")
    }

    @Test func aDateTypedAfterATimeWasPickedWinsOverTheDateTheTimeBrought() {
        var input = QuickAddInput(text: "Call mom")
        edit(&input, TaskEdit(dueDate: .init("2026-11-16"), dueTime: .init("17:00")))
        input.type(context, "Call mom tomorrow")
        let added = task(input)
        #expect(added.dueDate == "2026-11-17")
        #expect(added.dueTime == "17:00")
    }

    @Test func pickedAndTypedLabelsAddUp() {
        var input = QuickAddInput(text: "Call mom @urgent")
        input.pick(context, [.label]) { $0.labelIds = ["l2"] }
        #expect(input.text == "Call mom")
        input.type(context, "Call mom @urgent")
        #expect(task(input).labelIds == ["l2", "l1"])
    }

    @Test func aRepeatPickedOverATypedOneStillGetsADate() {
        var input = QuickAddInput(text: "Water plants every monday")
        edit(&input, TaskEdit(recurrence: .init("every day")))
        #expect(input.text == "Water plants")
        let added = task(input)
        #expect(added.recurrence == "every day")
        #expect(added.dueDate == "2026-11-16")
    }

    @Test func addingKeepsThePickedPlaceForTheNextTask() {
        var input = QuickAddInput(text: "Call mom p1")
        input.pick(context, [.project]) { $0.projectId = "work"; $0.sectionId = "s1" }
        edit(&input, TaskEdit(priority: 2))
        #expect(input.submit(context)?.text == "Call mom")
        #expect(input.text == "")
        #expect(input.picks.projectId == "work")
        #expect(input.picks.sectionId == "s1")
        #expect(input.picks.edit.priority == nil)
    }

    @Test func aTypedPhraseReplacesThePickedChoiceButLabelsAndRemindersStay() {
        var input = QuickAddInput(text: "Call mom")
        input.pick(context, []) { $0.reminders = [.at(1_000)]; $0.labelIds = ["l1"] }
        edit(&input, TaskEdit(priority: 2))
        input.type(context, "Call mom p3")
        #expect(input.picks.edit.priority == nil)
        #expect(input.picks.reminders == [.at(1_000)])
        #expect(task(input).priority == 3)
    }
}
