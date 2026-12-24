import ConatusKit
import SwiftUI

/// The sheets every layout shows, from its router.
struct LayoutSheets: ViewModifier {
    @Environment(AppModel.self) private var model
    @Bindable var router: Router
    var onOpenPage: (Page) -> Void = { _ in }

    func body(content: Content) -> some View {
        content
            .onChange(of: model.session) { _, session in
                if !session.isSignedIn && session != .local {
                    router.next = nil
                    router.sheet = nil
                }
            }
            .onDisappear {
                router.next = nil
                router.sheet = nil
            }
            .sheet(item: $router.sheet, onDismiss: router.dismissed) { sheet in
            Group {
                switch sheet {
                case let .task(id):
                    TaskDetailView(taskId: id)
                        .presentationDetents([.medium, .large])
                        .presentationDragIndicator(.visible)
                        .presentationBackground(Palette.sheet)
                case let .reschedule(ids): RescheduleSheet(ids: ids)
                case let .pickDate(ids): PickDateSheet(ids: ids)
                case let .move(ids): MoveSheet(ids: ids)
                case let .quickAdd(target): QuickAddSheet(target: target)
                case .changes: ChangesSheet()
                case .newProject: ProjectEditor(projectId: nil) { onOpenPage(.project($0.id)) }
                case .newLabel: LabelEditor(labelId: nil)
                case .newFilter: FilterEditor(filterId: nil)
                case let .editProject(id): ProjectEditor(projectId: id)
                case let .editLabel(id): LabelEditor(labelId: id)
                case let .editFilter(id): FilterEditor(filterId: id)
                case let .members(id): MembersSheet(projectId: id)
                case .archivedProjects: ArchivedProjectsSheet()
                case let .projectComments(id): ProjectCommentsSheet(projectId: id)
                }
            }
            .environment(router)
        }
    }
}

/// What every layout's frame adds over its content: the undo toast and, while selecting, the selection bar.
struct LayoutChrome: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 8) {
                    UndoToastView()
                    SelectionBar()
                }
                .animation(reduceMotion ? nil : .snappy, value: model.undo.toast?.id)
                .animation(reduceMotion ? nil : .snappy, value: model.selection.active)
            }
    }
}
