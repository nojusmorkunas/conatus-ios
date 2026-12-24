import ConatusKit
import SwiftUI

/// The tasks to do before this one, each with a way to take it off, and a search to add another.
struct BlockersEditor: View {
    let detail: TaskDetail

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    /// The open tasks, and every task that waits for another, to keep circles out.
    @State private var candidates: (open: [TaskEntity], waiting: [TaskEntity])?

    var body: some View {
        let task = detail.task
        let options = candidates.map { blockerOptions(for: task, open: $0.open, all: $0.waiting, query: query) }
        NavigationStack {
            List {
                if !detail.blockers.isEmpty {
                    Section {
                        ForEach(detail.blockers) { blocker in
                            HStack {
                                Image(systemName: "hourglass").foregroundStyle(Palette.muted)
                                Text(blocker.content)
                                    .foregroundStyle(blocker.isCompleted ? Palette.muted : Palette.onSurface)
                                    .strikethrough(blocker.isCompleted, color: Palette.muted)
                                    .lineLimit(2)
                                Spacer()
                                Button { save(task.blockedBy.filter { $0 != blocker.id }) } label: {
                                    Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.onSurfaceVariant)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Stop waiting for \(blocker.content)")
                            }
                        }
                    }
                }
                if let options {
                    Section {
                        ForEach(options) { option in
                            Button {
                                save(task.blockedBy + [option.id])
                                query = ""
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(option.content).foregroundStyle(Palette.onSurface).lineLimit(1)
                                    if let project = detail.projects.first(where: { $0.id == option.projectId }) {
                                        Text(project.name).textStyle(.bodySmall).foregroundStyle(Palette.onSurfaceVariant).lineLimit(1)
                                    }
                                }
                            }
                        }
                        if options.isEmpty { Text("No open tasks found.").foregroundStyle(Palette.onSurfaceVariant) }
                    }
                }
            }
            .animation(.snappy, value: detail.blockers.map(\.id))
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Find a task")
            .navigationTitle("Blocked by")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .tint(Palette.primary)
        .observing(model.db, id: 0, { db in (open: try db.tasks.open(), waiting: try db.tasks.withBlockers()) }) { candidates = $0 }
    }

    private func save(_ blockedBy: [String]) { TaskActions(model).edit(detail.task.id, TaskEdit(blockedBy: blockedBy)) }
}
