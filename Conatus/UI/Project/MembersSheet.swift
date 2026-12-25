import ConatusKit
import SwiftUI

/// Who a project is shared with. Its owner adds people, picks what each may do, removes them and can
/// hand the project over. Everyone else sees the list and can leave. Sharing needs a connection, so
/// nothing here is kept on the phone.
struct MembersSheet: View {
    let projectId: String

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var project: ProjectEntity?
    @State private var members: [Member]?
    @State private var busy = false
    @State private var problem: String?
    @State private var username = ""
    @State private var role = Role.editor
    @State private var handingOver: Member?
    @State private var removing: Member?

    private struct Member: Identifiable, Hashable {
        let id: String
        let username: String
        let role: Role
    }

    var body: some View {
        let owner = project?.access.isOwner == true
        NavigationStack {
            List {
                if let members {
                    Section {
                        ForEach(members) { member in memberRow(member, manage: owner && !member.role.isOwner) }
                    }
                    if owner { addMember }
                } else if busy {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 96).listRowBackground(Color.clear).accessibilityLabel("Loading members")
                }
                if let problem {
                    Section {
                        Text(problem).foregroundStyle(Palette.error)
                        if members == nil { Button("Try again") { change(sync: false) } }
                    }
                }
            }
            .animation(.snappy, value: members)
            .animation(.snappy, value: problem)
            .scrollContentBackground(.hidden)
            .background(Palette.sheet)
            .navigationTitle(project == nil ? "" : owner ? "Share project" : "Project members")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .tint(Palette.primary)
        .presentationDetents([.medium, .large])
        .observing(model.db, id: projectId, { [projectId] db in try db.projects.get(projectId) }) { value in
            // Left or removed: the sync took it off the phone.
            if value == nil { dismiss() } else { project = value }
        }
        .task { change(sync: false) }
        .confirmationDialog(
            "Make \(handingOver?.username ?? "") the owner?", isPresented: Binding(get: { handingOver != nil }, set: { if !$0 { handingOver = nil } }),
            titleVisibility: .visible, presenting: handingOver
        ) { member in
            Button("Cancel", role: .cancel) {}
            Button("Make owner") { change { try await $0.handOver(projectId: projectId, to: member.id) } }
        } message: { _ in
            Text("You stay on the project, but only they can share or delete it.")
        }
        .confirmationDialog(
            removalTitle, isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible, presenting: removing
        ) { member in
            let leaving = member.id == model.userId
            Button("Cancel", role: .cancel) {}
            Button(leaving ? "Leave project" : "Remove member", role: .destructive) {
                if leaving { leave(member) } else { change { try await $0.removeMember(projectId: projectId, userId: member.id) } }
            }
        } message: { member in
            Text(member.id == model.userId
                ? "You lose “\(project?.name ?? "")” and its tasks until someone adds you again."
                : "\(member.username) loses “\(project?.name ?? "")” and its tasks.")
        }
    }

    private var removalTitle: String {
        guard let removing else { return "" }
        return removing.id == model.userId ? "Leave project?" : "Remove member?"
    }

    private func memberRow(_ member: Member, manage: Bool) -> some View {
        HStack {
            Text(member.username).lineLimit(1)
            Spacer()
            if manage {
                Menu {
                    rolePicker(Binding(get: { member.role }, set: { role in
                        if role != member.role { change { try await $0.changeRole(projectId: projectId, userId: member.id, role: role) } }
                    }))
                    Divider()
                    if project?.isInbox == false { Button("Make owner") { handingOver = member } }
                    Button("Remove from project", role: .destructive) { removing = member }
                } label: { roleLabel(member.role) }
                .disabled(busy)
                .accessibilityLabel("Role of \(member.username): \(member.role.label)")
            } else {
                Text(member.role.label).foregroundStyle(Palette.onSurfaceVariant)
                if member.id == model.userId, !member.role.isOwner {
                    Button("Leave") { removing = member }.buttonStyle(.bordered).disabled(busy)
                }
            }
        }
    }

    private var addMember: some View {
        Section {
            HStack {
                TextField("Add by username", text: $username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit(add)
                Menu { rolePicker($role) } label: { roleLabel(role) }.accessibilityLabel("Role: \(role.label)")
                Button("Add", action: add)
                    .buttonStyle(.borderless)
                    .disabled(busy || username.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    /// The roles a project can be shared with, the one picked ticked.
    private func rolePicker(_ selection: Binding<Role>) -> some View {
        Picker("Role", selection: selection) {
            ForEach(Role.shared, id: \.self) { Text($0.label).tag($0) }
        }
    }

    private func roleLabel(_ role: Role) -> some View {
        HStack(spacing: 4) {
            Text(role.label)
            Image(systemName: "chevron.up.chevron.down").font(.icon(11))
        }
        .foregroundStyle(Palette.onSurfaceVariant)
    }

    private func add() {
        let name = username.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        change { [role] api in
            try await api.addMember(projectId: projectId, username: name, role: role)
            username = ""
        }
    }

    /// Asks the server, then reads the list again. A change syncs too, since it can change what the user may do here.
    private func change(sync: Bool = true, _ action: @escaping @MainActor (ConatusAPI) async throws -> Void = { _ in }) {
        work { api in
            try await action(api)
            let now = try await api.members(projectId: projectId)
            members = [Member(id: now.owner.userId, username: now.owner.username, role: .owner)]
                + now.collaborators.map { Member(id: $0.userId, username: $0.username, role: Role($0.role, shared: true)) }
            if sync { model.container.scheduler.request(after: 0) }
        }
    }

    /// Takes the user off the project. The sync then takes it off the phone, and this closes with it.
    private func leave(_ me: Member) {
        work { api in
            try await api.removeMember(projectId: projectId, userId: me.id)
            dismiss()
            model.container.scheduler.request(after: 0)
        }
    }

    private func work(_ action: @escaping @MainActor (ConatusAPI) async throws -> Void) {
        guard !busy, let api = model.container.api else { return }
        busy = true
        problem = nil
        Task {
            do { try await action(api) } catch { problem = apiProblem(from: error).message }
            busy = false
        }
    }
}
