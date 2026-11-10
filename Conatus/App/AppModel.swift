import ConatusKit
import GRDB
import Observation
import SwiftUI
import WidgetKit

/// What the whole app shows, kept current from the settings, sync and the database. Screens read
/// it from the environment; their own lists come from database observations.
@MainActor @Observable
final class AppModel {
    let container: AppContainer
    var db: ConatusDatabase { container.db }

    private(set) var session: Session
    private(set) var appearance: Appearance
    private(set) var lastSyncAt: Date?
    private(set) var syncState: SyncState = .idle
    /// The account's date (the phone's without a server), moving on at midnight.
    private(set) var today: LocalDate
    private(set) var weekStart: DayOfWeek
    private(set) var notificationsOn: Bool
    private(set) var emailReminders: Bool?
    private(set) var userId: String?
    private(set) var zone: TimeZone
    private(set) var boardProjects: Set<String>
    /// Changes waiting to go to the server.
    private(set) var pendingChanges = 0
    /// Things made on this phone before a server was connected, which the user decides about.
    private(set) var unsentCount = 0
    /// A sync the user pulled for is running.
    private(set) var refreshing = false
    /// Choosing a server, from the welcome screen or later from Settings.
    var connecting = false
    /// Settings, over whichever layout shows; it stays open while the layout changes under it.
    var showingSettings = false
    /// A reminder was just added in quick add, and iOS hasn't asked about notifications yet.
    var askingForNotifications = false
    /// Where a notification, shortcut, the widget or a link asked to go, until the layout opens it.
    var link: AppLink? {
        didSet { if link != nil { linkArrived = true } }
    }
    @ObservationIgnored private var linkArrived = false
    @ObservationIgnored private var startClaimed = false
    @ObservationIgnored private var activatedBefore = false

    let undo = UndoCenter()
    let selection = TaskSelection()

    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []

    init(container: AppContainer = .shared) {
        self.container = container
        let store = container.store
        session = store.session
        appearance = store.appearance
        lastSyncAt = store.lastSyncAt
        today = store.today()
        weekStart = Self.weekStart(store.weekStart)
        notificationsOn = store.notificationsOn
        emailReminders = store.emailReminders
        userId = store.userId
        zone = store.zone
        boardProjects = store.boardProjects
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: SettingsStore.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.readSettings() }
        })
        observers.append(center.addObserver(forName: SyncRepository.stateDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncState = container.sync.state }
        })
        observers.append(center.addObserver(forName: UIApplication.significantTimeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.today = container.store.today() }
        })
        tasks.append(Task { [weak self] in
            for await counts in container.db.values({ db in (try db.changes.count(), try db.tasks.unsentCount()) }) {
                self?.pendingChanges = counts.0
                self?.unsentCount = counts.1
            }
        })
        // The widget shows today's tasks, so it's redrawn when tasks change, a moment after the last change.
        tasks.append(Task {
            var pending: Task<Void, Never>?
            for await _ in container.db.values({ db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tasks") ?? 0 }) {
                pending?.cancel()
                pending = Task {
                    try? await Task.sleep(for: .seconds(1))
                    if !Task.isCancelled { WidgetCenter.shared.reloadAllTimelines() }
                }
            }
        })
        container.reminders.onOpen.value = { [weak self] link in self?.link = link }
    }

    private static func weekStart(_ value: Int?) -> DayOfWeek {
        if let value { return weekStartOf(value) }
        // The phone's locale decides without a server: Calendar's 1 is Sunday.
        let first = Calendar.current.firstWeekday
        return first == 1 ? .sunday : DayOfWeek(rawValue: first - 1) ?? .monday
    }

    private func readSettings() {
        let store = container.store
        session = store.session
        appearance = store.appearance
        lastSyncAt = store.lastSyncAt
        today = store.today()
        weekStart = Self.weekStart(store.weekStart)
        notificationsOn = store.notificationsOn
        emailReminders = store.emailReminders
        userId = store.userId
        zone = store.zone
        boardProjects = store.boardProjects
        if session.isSignedIn || {
            if case .signedOut = session { return true } else { return false }
        }() {
            connecting = false
        }
    }

    /// The app came to the front: the date may have moved on, and the server may have news.
    func becameActive() {
        today = container.store.today()
        // At launch the layout's first sync is already on its way.
        if activatedBefore { container.scheduler.request(after: 0) }
        activatedBefore = true
        Task { await container.reminders.reschedule() }
    }

    /// Where to open, once per launch and never over a link that got there first. Nil from then on,
    /// so switching layouts doesn't send the user back to the start screen.
    func claimStart() async -> StartPlace? {
        guard !startClaimed else { return nil }
        startClaimed = true
        guard !linkArrived else { return nil }
        switch appearance.start {
        case .today: return .today
        case .upcoming: return .upcoming
        case .inbox:
            let inbox = try? await db.read { try $0.projects.inbox() }
            // Reading it left time for a link to come in.
            return linkArrived ? nil : inbox.map { .inbox($0.id) }
        }
    }

    /// A sync the user asked for, with the spinner. Says what went wrong, if anything did.
    @discardableResult
    func refresh() async -> String? {
        refreshing = true
        let problem = await container.scheduler.now()
        refreshing = false
        return problem?.message
    }

    func setLayout(_ layout: AppLayout) {
        selection.clear()
        container.store.setLayout(layout)
    }

    func setTheme(_ theme: ThemeChoice) { container.store.setTheme(theme) }
    func setStart(_ start: StartScreen) { container.store.setStart(start) }
    func setBoard(_ projectId: String, _ on: Bool) { container.store.setBoard(projectId, on) }

    func setNotificationsOn(_ on: Bool) {
        container.store.setNotificationsOn(on)
        Task {
            if on { await container.reminders.requestPermission() }
            await container.reminders.reschedule()
        }
    }

    func signOut() {
        selection.clear()
        let hold = BackgroundWork.shared.begin()
        Task {
            await container.session.signOut()
            hold.end()
        }
    }

    /// Quick add closed with a reminder in it: says why, then lets iOS ask.
    func offerNotifications() {
        Task {
            if await container.reminders.permissionStatus() == .notDetermined { askingForNotifications = true }
        }
    }

    func allowNotifications() async {
        await container.reminders.requestPermission()
        await container.reminders.reschedule()
    }
}

extension ConatusDatabase {
    /// Values of [fetch], now and whenever the tables it read change, on the main actor. Errors end the stream quietly.
    func values<T: Sendable>(_ fetch: @escaping @Sendable (Database) throws -> T) -> AsyncStream<T> {
        let observation = observe(fetch)
        return AsyncStream { continuation in
            let task = Task {
                do {
                    for try await value in observation { continuation.yield(value) }
                } catch {}
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

extension View {
    /// Keeps [value] equal to [fetch] from the database while the view is on screen, refetching when [id] changes.
    func observing<T: Sendable, ID: Equatable>(
        _ db: ConatusDatabase, id: ID, _ fetch: @escaping @Sendable (Database) throws -> T, into update: @escaping @MainActor (T) -> Void
    ) -> some View {
        task(id: id) {
            for await value in db.values(fetch) { update(value) }
        }
    }
}

/// Where the app opens, with the Inbox's id once it's known.
enum StartPlace { case today, upcoming, inbox(String) }

/// Tasks picked with a long press, to act on together, as on the web. Empty when nothing is picked.
@MainActor @Observable
final class TaskSelection {
    private(set) var ids: Set<String> = []
    var active: Bool { !ids.isEmpty }

    func toggle(_ id: String) {
        if ids.contains(id) { ids.remove(id) } else { ids.insert(id) }
    }

    func select(_ id: String) { ids.insert(id) }
    func clear() { ids = [] }
    func contains(_ id: String) -> Bool { ids.contains(id) }
}

/// The snackbar with Undo after every completion and delete. iOS has none, so it's a toast above the tabs.
@MainActor @Observable
final class UndoCenter {
    struct Toast: Identifiable {
        let id = UUID()
        let message: String
        let actionTitle: String?
        let action: (@MainActor () -> Void)?
    }

    private(set) var toast: Toast?
    @ObservationIgnored private var dismissTask: Task<Void, Never>?

    func show(_ message: String, actionTitle: String? = nil, action: (@MainActor () -> Void)? = nil) {
        toast = Toast(message: message, actionTitle: actionTitle, action: action)
        UIAccessibility.post(notification: .announcement, argument: message)
        dismissTask?.cancel()
        let id = toast?.id
        dismissTask = Task {
            try? await Task.sleep(for: .seconds(action == nil ? 3 : 5))
            if !Task.isCancelled, toast?.id == id { toast = nil }
        }
    }

    func perform() {
        let action = toast?.action
        toast = nil
        action?()
    }

    func dismiss() { toast = nil }
}
