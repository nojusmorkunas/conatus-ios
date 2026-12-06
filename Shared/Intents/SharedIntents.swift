import AppIntents
import ConatusKit
import Foundation
import WidgetKit

/// The widget's checkbox: completes the task as the app would (a repeating one moves on to its next
/// date), queues the change for the server, and redraws. The app sends it on its next sync.
struct CompleteTaskIntent: AppIntent {
    static let title: LocalizedStringResource = "Complete task"
    static let isDiscoverable = false

    @Parameter(title: "Task") var taskId: String

    init() {}

    init(taskId: String) {
        self.taskId = taskId
    }

    func perform() async throws -> some IntentResult {
        let db = try SharedData.openDatabase()
        let store = SharedData.store()
        if let task = try await db.read({ [taskId] in try $0.tasks.get(taskId) }), !task.isCompleted {
            _ = try await SharedData.writes(db: db, store: store).complete(task)
            SharedData.recordExternalWrite()
        }
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}

/// Opens the app at quick add: the Control Center button, the Action button and Shortcuts.
struct OpenQuickAddIntent: AppIntent {
    static let title: LocalizedStringResource = "Open quick add"
    static let description = IntentDescription("Opens Conatus ready to add a task.")
    static let openAppWhenRun = true

    init() {}

    func perform() async throws -> some IntentResult {
        SharedData.requestOpenLink(.quickAdd)
        return .result()
    }
}
