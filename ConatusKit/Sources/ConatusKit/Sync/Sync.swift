import Foundation
import GRDB
import Synchronization

// Pulling the server's changes and merging them with the phone's, as Android's Sync.kt.

/// Every task that changed since the last sync, and the server time to ask from next time.
public struct TaskChanges: Sendable {
    public var items: [TaskDTO]
    public var serverTime: String
}

/// Pages through GET /api/v1/tasks. The next sync starts from the first page's serverTime: the
/// server reads its clock before querying, so a task edited while we page is newer than that
/// and comes back next time, even if it moved past our cursor.
public func fetchTaskChanges(_ page: (String?) async throws -> TaskPageDTO) async throws -> TaskChanges {
    var items: [TaskDTO] = []
    var cursor: String?
    var firstServerTime: String?
    repeat {
        let result = try await page(cursor)
        if firstServerTime == nil { firstServerTime = result.serverTime }
        items += result.items
        cursor = result.nextCursor
    } while cursor != nil
    return TaskChanges(items: items, serverTime: firstServerTime!)
}

/// What to write locally: the newest version of each task, split into live ones and ones now in Trash.
public struct TaskPlan: Sendable {
    public var upserts: [TaskDTO]
    public var deleted: [TaskDTO]
    public var deletions: [String] { deleted.map(\.id) }
}

public func planTaskChanges(_ items: [TaskDTO]) -> TaskPlan {
    var order: [String] = []
    var newest: [String: TaskDTO] = [:]
    for item in items {
        if let current = newest[item.id] {
            if instantToMillis(item.updatedAt) > instantToMillis(current.updatedAt) { newest[item.id] = item }
        } else {
            order.append(item.id)
            newest[item.id] = item
        }
    }
    let latest = order.compactMap { newest[$0] }
    return TaskPlan(upserts: latest.filter { $0.deletedAt == nil }, deleted: latest.filter { $0.deletedAt != nil })
}

/// True when a task's reminder notification is out of date because the server's version of the
/// task is completed, deleted or due at another time than the phone's.
public func closedElsewhere(_ local: TaskEntity?, _ server: TaskDTO) -> Bool {
    guard let local, !local.isCompleted, local.deletedAt == nil else { return false }
    return server.isCompleted || server.deletedAt != nil || server.dueDate != local.dueDate || server.dueTime != local.dueTime
}

/// What a list of the server's unseen reminders changes on the phone.
public struct ReminderPlan: Equatable, Sendable {
    public var upserts: [ReminderEntity]
    public var seen: [String]
    public var deleted: [String]
}

/// Merges the server's unseen reminders into the phone's [known] ones. New ones are added and moved
/// ones take the new time, ringing again when it's still to come. When [everyUnseen] (the list has
/// them all, not only the due ones), a reminder the phone has from the server but the list leaves
/// out was seen on another device, or deleted there if its time hasn't come. Reminders with a change
/// still [queued] keep the phone's version, and so do those that move with a task that has one.
public func planReminders(known: [ReminderEntity], listed: [ReminderDTO], everyUnseen: Bool, queued: Set<String>, now: Int64) -> ReminderPlan {
    let mine = Dictionary(known.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    func held(_ id: String, _ taskId: String, _ offset: Int?) -> Bool { queued.contains(id) || (offset != nil && queued.contains(taskId)) }
    let upserts = listed.filter { !held($0.id, $0.taskId, $0.offsetMinutes) }.compactMap { dto -> ReminderEntity? in
        let at = instantToMillis(dto.remindAt)
        let local = mine[dto.id]
        if let local, local.remindAt == at, local.offsetMinutes == dto.offsetMinutes { return nil }
        return ReminderEntity(
            id: dto.id, taskId: dto.taskId, remindAt: at, notified: (local?.notified ?? false) && at <= now, scheduledFor: local?.scheduledFor,
            offsetMinutes: dto.offsetMinutes
        )
    }
    guard everyUnseen else { return ReminderPlan(upserts: upserts, seen: [], deleted: []) }
    let ids = Set(listed.map(\.id))
    let gone = known.filter { !$0.notified && !ids.contains($0.id) && !held($0.id, $0.taskId, $0.offsetMinutes) && !$0.id.isLocalId }
    return ReminderPlan(upserts: upserts, seen: gone.filter { $0.remindAt <= now }.map(\.id), deleted: gone.filter { $0.remindAt > now }.map(\.id))
}

/// The server stopped accepting the device token while the queue was going out.
struct SignedOutError: Error {}

/// Some changes couldn't be sent yet.
struct TryLaterError: Error {}

public enum SyncState: Equatable, Sendable {
    case idle
    case running
    case failed(String)
}

/// Whether [theirs] may be from before a queued change to another task. Such a change can complete,
/// reopen, delete, restore, move or unblock this one here too, and the server only does so once it has it.
public func behindQueue(_ local: TaskEntity, _ theirs: TaskEntity) -> Bool {
    local.isCompleted != theirs.isCompleted || (local.deletedAt == nil) != (theirs.deletedAt == nil) || local.projectId != theirs.projectId
        || local.sectionId != theirs.sectionId || Set(local.blockedBy) != Set(theirs.blockedBy)
}

/// Brings the database and the server together, silently. It pulls first and merges the server's
/// changes with the ones queued on the phone (see [merge]), then sends the queue. Tasks come as
/// deltas; projects and labels have no delta on purpose (losing access to a shared project wouldn't
/// show up in one), so they're fetched whole and replace the local copy. Syncs never overlap: a
/// call made while one runs waits for it, then runs its own.
public final class SyncRepository: Sendable {
    public static let stateDidChange = Notification.Name("ConatusSyncStateDidChange")

    private let db: ConatusDatabase
    private let outbox: Outbox
    private let store: SettingsStore
    private let api: @Sendable () -> ConatusAPI?
    /// Clears the reminder notifications of these tasks.
    private let dismissReminders: @Sendable ([String]) async -> Void
    /// Runs after each sync, failed or not, to show or reschedule reminders.
    private let afterSync: @Sendable () async -> Void
    private let onRevoked: @Sendable () async -> Void
    /// The Keychain has lost the sign-in. Runs inside the gate, like [onRevoked].
    private let onTokenLost: @Sendable () async -> Void
    private let gate: SyncGate
    private let current = Mutex<SyncState>(.idle)

    public init(
        db: ConatusDatabase, outbox: Outbox, store: SettingsStore, api: @escaping @Sendable () -> ConatusAPI?, gate: SyncGate = SyncGate(),
        dismissReminders: @escaping @Sendable ([String]) async -> Void = { _ in }, afterSync: @escaping @Sendable () async -> Void = {},
        onTokenLost: @escaping @Sendable () async -> Void = {},
        onRevoked: @escaping @Sendable () async -> Void
    ) {
        self.db = db
        self.outbox = outbox
        self.store = store
        self.api = api
        self.dismissReminders = dismissReminders
        self.afterSync = afterSync
        self.onTokenLost = onTokenLost
        self.onRevoked = onRevoked
        self.gate = gate
    }

    public var state: SyncState { current.withLock { $0 } }

    private func setState(_ state: SyncState) {
        current.withLock { $0 = state }
        NotificationCenter.default.post(name: Self.stateDidChange, object: self)
    }

    /// Nil when everything synced, otherwise what went wrong. Concurrent calls wait for each other.
    @discardableResult
    public func sync() async -> ApiProblem? {
        await gate.run { await self.syncOnce() }
    }

    /// Stops a sync that's running, when iOS wants the app stopped. What it already wrote stays.
    public func cancel() { gate.cancelAll() }

    private func syncOnce() async -> ApiProblem? {
        if Task.isCancelled { return nil }
        if store.tokenLost {
            await onTokenLost()
            return .unauthorized("This device's sign-in was lost.")
        }
        // Without a server the phone is the only copy and there's nothing to do.
        guard store.token() != nil, let api = api() else { return nil }
        setState(.running)
        var problem: ApiProblem?
        do {
            try await run(api)
        } catch is SignedOutError {
            problem = .unauthorized("The server didn't accept this sign-in.")
        } catch is TryLaterError {
            problem = .offline("Some changes couldn't be sent yet.")
        } catch {
            problem = apiProblem(from: error)
        }
        // Stopped on purpose: nothing went wrong, and there's no time to do more.
        if Task.isCancelled {
            setState(.idle)
            return problem
        }
        if case .unauthorized = problem {
            await onRevoked()
        } else {
            await afterSync()
        }
        setState(problem.map { .failed($0.message) } ?? .idle)
        return problem
    }

    /// Comments and reminders are only listed per task (or project), so details fetch them when
    /// they open. Offline, without a server or without access, the phone's copy stays as it is.
    public func refreshNotes(taskId: String? = nil, projectId: String? = nil) async {
        guard let scope = taskId ?? projectId, let token = store.token(), !scope.isLocalId, let api = api() else { return }
        let store = store
        do {
            let comments = taskId != nil ? try await api.comments(taskId: taskId) : try await api.comments(projectId: projectId)
            let reminders = taskId != nil ? try await api.reminders(taskId: taskId!) : nil
            try await db.write { db in
                // Signed out since asking: this belongs to the account that left.
                guard store.token() == token else { return }
                let queued = Set(try db.changes.all().map(\.taskId))
                try db.comments.upsert(comments.filter { !queued.contains($0.id) }.map { $0.toEntity() })
                try db.comments.deleteOthers(scope: scope, keep: comments.map(\.id))
                guard let taskId, let reminders else { return }
                try db.tasks.setCommentCount(taskId, try db.comments.countForTask(taskId))
                let known = Dictionary(try db.reminders.forTask(taskId).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                let now = nowMillis()
                try db.reminders.upsert(reminders.filter { !queued.contains($0.id) && ($0.offsetMinutes == nil || !queued.contains(taskId)) }.map { dto in
                    let at = instantToMillis(dto.remindAt)
                    // One whose time passed before the phone knew of it isn't shown late.
                    return ReminderEntity(id: dto.id, taskId: taskId, remindAt: at, notified: known[dto.id]?.notified ?? (at <= now), scheduledFor: known[dto.id]?.scheduledFor, offsetMinutes: dto.offsetMinutes)
                })
                try db.reminders.deleteOthers(taskId: taskId, keep: reminders.map(\.id))
            }
        } catch {}
    }

    private func run(_ api: ConatusAPI) async throws {
        let held = try await pull(api, holding: true)
        let result = try await outbox.push(api)
        if held, result != .signedOut { _ = try await pull(api, holding: false) }
        switch result {
        case .done: break
        case .signedOut: throw SignedOutError()
        case .tryLater: throw TryLaterError()
        }
    }

    /// Fetches the server's changes. While [holding], a copy that is behind the phone's (see
    /// [behindQueue]) is left for a second pull, after the queue. Returns whether any was.
    private func pull(_ api: ConatusAPI, holding: Bool) async throws -> Bool {
        let context = try await api.context()
        store.updateUser(context.user)
        let projects = try await api.projects()
        let sections = try await api.sections()
        let labels = try await api.labels()
        // A sign-in from before filters were synced may not be allowed to read them. The rest still syncs.
        var allowed: [FilterDTO]?
        do { allowed = try await api.filters() } catch let error as HTTPError where error.status == 403 || error.status == 404 {}
        let filters = allowed
        // A project the phone hasn't seen (shared with you, or unarchived elsewhere) brings tasks
        // that never showed up in a delta, so those syncs fetch every task again.
        let known = Set(try await db.read { try $0.projects.all() }.filter { !$0.isArchived && $0.deletedAt == nil }.map(\.id))
        let since = projects.allSatisfy({ known.contains($0.id) || $0.isInbox }) ? store.tasksUpdatedSince : nil
        let changes = try await fetchTaskChanges { cursor in try await api.tasks(updatedSince: since, cursor: cursor) }
        let plan = planTaskChanges(changes.items)
        let outbox = self.outbox
        let (closed, held) = try await db.write { db -> ([String], Bool) in
            var closed: [String] = []
            var held = false
            if let serverInbox = projects.first(where: \.isInbox), let localInbox = try db.projects.inbox(), localInbox.id.isLocalId {
                try outbox.adoptProject(db, localInbox.id, serverInbox.id)
            }
            // Read inside the transaction, so a write made meanwhile is merged, not overwritten.
            let queued = Dictionary(grouping: try db.changes.all(), by: \.taskId)
            let sending = holding && queued.values.joined().contains { $0.failure == nil }
            func hold(_ dto: TaskDTO) throws -> Bool {
                guard sending, let local = try db.tasks.get(dto.id), behindQueue(local, dto.toEntity()) else { return false }
                held = true
                return true
            }
            // Projects, sections, labels and filters with changes still queued keep the phone's version until they're through.
            try db.projects.upsert(projects.filter { queued[$0.id] == nil }.map { $0.toEntity() })
            try db.projects.deleteOthers(keep: projects.map(\.id))
            try db.sections.upsert(sections.filter { queued[$0.id] == nil }.map { $0.toEntity() })
            try db.sections.deleteOthers(keep: sections.map(\.id))
            try db.labels.upsert(labels.filter { queued[$0.id] == nil }.map { $0.toEntity() })
            try db.labels.deleteOthers(keep: labels.map(\.id))
            if let filters {
                try db.filters.upsert(filters.filter { queued[$0.id] == nil }.map { $0.toEntity() })
                try db.filters.deleteOthers(keep: filters.map(\.id))
            }
            for dto in plan.upserts {
                guard let mine = queued[dto.id] else {
                    if try hold(dto) { continue }
                    if closedElsewhere(try db.tasks.get(dto.id), dto) { closed.append(dto.id) }
                    try db.tasks.upsert([dto.toEntity()])
                    continue
                }
                // Deleted on the phone and not sent yet: the delete goes out below.
                guard let local = try db.tasks.get(dto.id), local.deletedAt == nil else { continue }
                let merged = merge(local: local, theirs: dto.toEntity(), queued: mine)
                try db.tasks.upsert([merged.task])
                if merged.conflicts.isEmpty {
                    try db.conflicts.delete(dto.id)
                } else {
                    try db.conflicts.upsert(Conflict(taskId: dto.id, theirs: merged.conflicts.text))
                }
            }
            // Deleted tasks stay on the phone, in Trash, as on the server.
            for dto in plan.deleted {
                let id = dto.id
                if let mine = queued[id] {
                    if mine.contains(where: { $0.kind == .restore }) {
                        // Restored here: the restore goes out below and brings it back there too.
                        try db.conflicts.delete(id)
                    } else if mine.contains(where: { $0.kind == .delete }) {
                        // Deleted on both sides: nothing left to send.
                        try db.changes.deleteFrom(id, fromSeq: 0)
                        try db.tasks.upsert([dto.toEntity()])
                    } else {
                        // Changed here, deleted there: the user decides.
                        try db.conflicts.upsert(Conflict(taskId: id, theirs: "{}", deleted: true))
                    }
                } else if try !hold(dto) {
                    if closedElsewhere(try db.tasks.get(id), dto) { closed.append(id) }
                    try db.tasks.upsert([dto.toEntity()])
                }
            }
            try db.tasks.deleteOrphans()
            return (closed, held)
        }
        await dismissReminders(closed)
        // Every unseen reminder, so one set on another device rings here at its time. A server
        // without that list only has the due ones, which arrive at the first sync after their time.
        var pending: [ReminderDTO]?
        do { pending = try await api.pendingReminders() } catch is HTTPError {}
        var listed = pending ?? []
        if pending == nil {
            do { listed = try await api.dueReminders() } catch is HTTPError {}
        }
        let everyUnseen = pending != nil
        let reminders = listed
        try await db.write { db in
            let queued = Set(try db.changes.all().map(\.taskId))
            let plan = planReminders(known: try db.reminders.all(), listed: reminders, everyUnseen: everyUnseen, queued: queued, now: nowMillis())
            try db.reminders.upsert(try plan.upserts.filter { try db.tasks.get($0.taskId) != nil })
            for id in plan.seen { try db.reminders.setNotified(id) }
            for id in plan.deleted { try db.reminders.delete(id) }
        }
        // Those left out have to come again.
        if !held { store.recordSync(tasksUpdatedSince: changes.serverTime, at: Date()) }
        return held
    }
}
