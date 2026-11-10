import ConatusKit
import SwiftUI

/// The quick-add sheet. It stays open after adding, so several tasks go in one after another.
/// [target] names where a task goes when its text names no project.
struct QuickAddSheet: View {
    let target: QuickAddTarget

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var context: QuickAddContext?
    @State private var added = 0
    /// A task with a reminder went in, so the sheet closing is the moment to ask about notifications.
    @State private var addedReminder = false

    /// Why the task can't be added yet. It's the title that's limited, so what quick add reads out of the text doesn't count.
    private var problem: String? {
        context.flatMap { tooLong($0.preview(text).parsed.content, limit: MaxLength.title) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let context {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        QuickAddField(text: $text, context: context, onSubmit: add)
                        Text(problem ?? "Dates, repeats, #project, @label and p1 to p4 are read from the text.")
                            .textStyle(.bodySmall)
                            .foregroundStyle(problem == nil ? Palette.onSurfaceVariant : Palette.error)
                    }
                    Button(action: add) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(Palette.onPrimary)
                            .frame(width: 44, height: 44)
                            .background(Palette.primary, in: .conatusMedium)
                    }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || problem != nil)
                    .accessibilityLabel("Add task")
                }
                QuickAddChips(text: text, context: context, into: target.into ?? "Inbox")
            }
            if added > 0 {
                Text(added == 1 ? "1 task added" : "\(added) tasks added")
                    .textStyle(.bodySmall)
                    .foregroundStyle(Palette.today)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 22)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Palette.sheet)
        .presentationDetents([.height(230)])
        .presentationDragIndicator(.visible)
        .presentationBackground(Palette.sheet)
        .task {
            let lookups = try? await model.db.read { try RowLookups.fetch($0) }
            context = QuickAddContext(projects: lookups?.projects.map(\.name) ?? [], labels: lookups?.labels.map(\.name) ?? [], today: model.today)
        }
        .onDisappear {
            if addedReminder { model.offerNotifications() }
        }
    }

    private func add() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, problem == nil else { return }
        if context?.preview(trimmed).parsed.reminderAt != nil { addedReminder = true }
        TaskActions(model).quickAdd(trimmed, projectId: target.projectId, sectionId: target.sectionId, parentId: target.parentId)
        text = ""
        added += 1
    }
}
