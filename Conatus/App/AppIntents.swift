import AppIntents
import ConatusKit
import Foundation

/// "Add a task in Conatus": quick add from Siri, Shortcuts and Spotlight. The text is read as quick
/// add reads it, so dates, #project, @label and p1 to p4 work here too.
struct AddTaskIntent: AppIntent {
    static let title: LocalizedStringResource = "Add task"
    static let description = IntentDescription("Adds a task to Conatus. Dates, repeats, #project, @label and p1 to p4 are read from the text.")

    @Parameter(title: "Task", requestValueDialog: "What's the task?") var text: String

    static var parameterSummary: some ParameterSummary { Summary("Add \(\.$text) to Conatus") }

    init() {}

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let hold = BackgroundWork.shared.begin()
        defer { hold.end() }
        guard let container = AppContainer.shared else {
            return .result(dialog: "Conatus can't open your tasks. Open the app to see why.")
        }
        let spoken = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // An empty answer asks again, rather than adding a task the server would turn down.
        guard !spoken.isEmpty else { throw $text.needsValueError("What's the task?") }
        let today = container.store.today().iso
        let lookups = try await container.db.read { try RowLookups.fetch($0) }
        let format = container.store.datePrefs.format
        let title = parseQuickAddPreview(spoken, today: today, projectNames: lookups.projects.map(\.name), labelNames: lookups.labels.map(\.name), dateFormat: format).parsed.content
        if let problem = tooLong(title, limit: MaxLength.title) { return .result(dialog: "That's too long to add. \(problem)") }
        let task = try await container.writes.quickAdd(spoken)
        await container.reminders.reschedule()
        let place: String
        if let date = task.dueDate.flatMap(LocalDate.init(iso:)) {
            place = "for \(dueLabel(date, today: container.store.today(), format: format))"
        } else {
            let project = try? await container.db.read { try $0.projects.get(task.projectId) }
            place = "to \(project?.name ?? "the Inbox")"
        }
        return .result(dialog: "Added “\(task.content)” \(place).")
    }
}

/// The phrases Siri and Spotlight know without setup.
struct ConatusShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AddTaskIntent(),
            phrases: ["Add a task in \(.applicationName)", "Add a task to \(.applicationName)", "New \(.applicationName) task"],
            shortTitle: "Add task",
            systemImageName: "plus.circle"
        )
        AppShortcut(
            intent: OpenQuickAddIntent(),
            phrases: ["Open quick add in \(.applicationName)"],
            shortTitle: "Quick add",
            systemImageName: "square.and.pencil"
        )
    }
}
