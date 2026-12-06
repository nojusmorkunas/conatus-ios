import Foundation
import Security

public enum AppLayout: String, Sendable, CaseIterable, Identifiable {
    /// "Comfortable" on screen: bottom tabs, big rows, swipe actions, details in a sheet.
    case thumb = "Thumb"
    /// "Compact": every list a tab, one line per task, details in place.
    case index = "Index"
    /// "Web": a sidebar like the web app's, details on a page of their own.
    case parity = "Parity"

    public var id: String { rawValue }
}

public enum ThemeChoice: String, Sendable, CaseIterable, Identifiable {
    case system = "System", light = "Light", dark = "Dark"
    public var id: String { rawValue }
}

/// Where the app opens when it starts fresh.
public enum StartScreen: String, Sendable, CaseIterable, Identifiable {
    case today = "Today", upcoming = "Upcoming", inbox = "Inbox"
    public var id: String { rawValue }
}

public struct Appearance: Equatable, Sendable {
    public var layout: AppLayout
    public var theme: ThemeChoice
    public var start: StartScreen

    public init(layout: AppLayout = .thumb, theme: ThemeChoice = .system, start: StartScreen = .today) {
        self.layout = layout
        self.theme = theme
        self.start = start
    }
}

/// Who is signed in where. The token itself never leaves [SettingsStore].
public enum Session: Equatable, Sendable {
    /// First launch: no choice made yet.
    case noServer
    /// Used on this phone only. A server can be connected later.
    case local
    case signedOut(serverURL: String, notice: String?)
    case signedIn(serverURL: String, username: String, name: String?, timezone: String?)

    public var isSignedIn: Bool { if case .signedIn = self { true } else { false } }
}

/// A Keychain operation failed with a non-success OSStatus.
public struct KeychainError: Error, Equatable, Sendable {
    public let status: OSStatus
    public init(status: OSStatus) { self.status = status }
}

/// Where a secret lives: the Keychain on the phone, memory in tests.
public protocol SecretStore: Sendable {
    func read() -> SecretRead
    func set(_ value: String?) throws
}

/// What reading a secret found.
public enum SecretRead: Equatable, Sendable {
    case found(String)
    /// It's not there.
    case missing
    /// It couldn't be read right now, as before the phone's first unlock. It may well be there.
    case unavailable
}

/// A generic password in the Keychain, readable after the first unlock so background sync works.
public struct KeychainSecret: SecretStore {
    let service: String
    let account: String

    public init(service: String = "com.useconatus.app", account: String = "device-token") {
        self.service = service
        self.account = account
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    public func read() -> SecretRead {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        switch SecItemCopyMatching(request as CFDictionary, &result) {
        case errSecSuccess:
            guard let data = result as? Data, let text = String(data: data, encoding: .utf8) else { return .unavailable }
            return .found(text)
        case errSecItemNotFound:
            return .missing
        default:
            // errSecInteractionNotAllowed before the first unlock, among others: not an answer about the item.
            return .unavailable
        }
    }

    public func set(_ value: String?) throws {
        guard let value else {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
            return
        }
        let data = Data(value.utf8)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var item = query
        for (key, val) in attributes { item[key] = val }
        let addStatus = SecItemAdd(item as CFDictionary, nil)
        if addStatus == errSecDuplicateItem {
            let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            guard updateStatus == errSecSuccess else { throw KeychainError(status: updateStatus) }
        } else if addStatus != errSecSuccess {
            throw KeychainError(status: addStatus)
        }
    }
}

public final class MemorySecret: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?

    public init(_ value: String? = nil) { self.value = value }

    public func read() -> SecretRead { lock.withLock { value.map(SecretRead.found) ?? .missing } }
    public func set(_ value: String?) throws { lock.withLock { self.value = value } }
}

/// Settings, the signed-in account and sync bookkeeping, as Android's SettingsStore. Everything but
/// the token is in UserDefaults (the App Group's suite, so the widget reads it too); the token is in
/// the Keychain and cached in memory once read. Thread-safe; posts [didChange] after every change.
public final class SettingsStore: @unchecked Sendable {
    public static let didChange = Notification.Name("ConatusSettingsDidChange")

    private enum Keys {
        static let serverURL = "server_url"
        static let hasToken = "has_token"
        static let username = "username"
        static let name = "name"
        static let timezone = "timezone"
        static let notice = "signed_out_notice"
        static let tasksUpdatedSince = "tasks_updated_since_v1"
        static let lastSyncAt = "last_sync_at"
        static let pkceVerifier = "pkce_verifier"
        static let layout = "layout"
        static let theme = "theme"
        static let start = "start_screen"
        static let local = "local_only"
        static let board = "board_projects"
        static let weekStart = "week_start"
        static let dateFormat = "date_format"
        static let userId = "user_id"
        static let emailReminders = "email_reminders"
        static let emailRemindersAvailable = "email_reminders_available"
        static let serverPushesReminders = "server_pushes_reminders"
        static let pushActive = "push_active"
        static let notifications = "notifications_on"
    }

    private let defaults: UserDefaults
    private let secret: any SecretStore
    private let lock = NSLock()
    private var cachedToken: String?
    private var tokenLoaded = false

    public init(defaults: UserDefaults, secret: any SecretStore) {
        self.defaults = defaults
        self.secret = secret
    }

    private func changed() {
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    private func edit(_ block: (UserDefaults) -> Void) {
        lock.withLock { block(defaults) }
        changed()
    }

    // MARK: Session

    public var session: Session {
        lock.withLock {
            guard let server = defaults.string(forKey: Keys.serverURL) else {
                return defaults.bool(forKey: Keys.local) ? .local : .noServer
            }
            guard defaults.bool(forKey: Keys.hasToken), let username = defaults.string(forKey: Keys.username) else {
                return .signedOut(serverURL: server, notice: defaults.string(forKey: Keys.notice))
            }
            return .signedIn(serverURL: server, username: username, name: defaults.string(forKey: Keys.name), timezone: defaults.string(forKey: Keys.timezone))
        }
    }

    /// Whether changes go into the queue for a server: signed in. Readable from the widget, which has no token.
    public var connected: Bool { lock.withLock { defaults.bool(forKey: Keys.hasToken) && defaults.string(forKey: Keys.serverURL) != nil } }

    public var serverURL: String? { lock.withLock { defaults.string(forKey: Keys.serverURL) } }

    /// The account's time zone, or nil without a server (the phone's zone applies).
    public var timezone: String? { lock.withLock { defaults.bool(forKey: Keys.hasToken) ? defaults.string(forKey: Keys.timezone) : nil } }

    /// The time zone dates are in: the account's, or the phone's.
    public var zone: TimeZone { timezone.flatMap(TimeZone.init(identifier:)) ?? .current }

    /// Today in the account's time zone.
    public func today(now: Date = Date()) -> LocalDate { todayIn(timezone, now: now) }

    /// The device token, or nil when signed out, when the Keychain has lost it, or when it can't be read yet.
    public func token() -> String? {
        lock.withLock {
            if tokenLoaded { return cachedToken }
            guard defaults.bool(forKey: Keys.hasToken) else {
                tokenLoaded = true
                return nil
            }
            switch secret.read() {
            case let .found(token):
                cachedToken = token
                tokenLoaded = true
            case .missing:
                cachedToken = nil
                tokenLoaded = true
            case .unavailable:
                // Nothing cached: it can be read once the phone has been unlocked.
                return nil
            }
            return cachedToken
        }
    }

    /// True when the account is signed in here but the Keychain doesn't have its token, so nothing
    /// can sync until it signs in again. Only the app may act on this: an extension can't see the
    /// app's Keychain, so to it the token always looks lost.
    public var tokenLost: Bool {
        lock.withLock {
            guard defaults.bool(forKey: Keys.hasToken), cachedToken == nil else { return false }
            return secret.read() == .missing
        }
    }

    public func useLocally() { edit { $0.set(true, forKey: Keys.local) } }

    public func setServer(_ url: String) {
        edit {
            $0.set(url, forKey: Keys.serverURL)
            $0.removeObject(forKey: Keys.notice)
        }
    }

    public func forgetServer() {
        edit {
            $0.removeObject(forKey: Keys.serverURL)
            $0.removeObject(forKey: Keys.notice)
        }
    }

    public func signIn(token: String, username: String, name: String?, timezone: String) throws {
        try secret.set(token)
        lock.withLock {
            cachedToken = token
            tokenLoaded = true
        }
        edit {
            $0.set(true, forKey: Keys.hasToken)
            $0.set(username, forKey: Keys.username)
            $0.set(name, forKey: Keys.name)
            $0.set(timezone, forKey: Keys.timezone)
            $0.removeObject(forKey: Keys.notice)
            $0.removeObject(forKey: Keys.pkceVerifier)
            $0.removeObject(forKey: Keys.local)
        }
    }

    public func updateUser(_ user: UserDTO) {
        edit {
            $0.set(user.id, forKey: Keys.userId)
            $0.set(user.username, forKey: Keys.username)
            $0.set(user.name, forKey: Keys.name)
            $0.set(user.timezone, forKey: Keys.timezone)
            if let weekStart = user.weekStart { $0.set(weekStart, forKey: Keys.weekStart) }
            if let dateFormat = user.dateFormat { $0.set(dateFormat, forKey: Keys.dateFormat) }
            if let email = user.emailReminders { $0.set(email, forKey: Keys.emailReminders) }
            $0.set(user.emailRemindersAvailable, forKey: Keys.emailRemindersAvailable)
            $0.set(user.pushReminders, forKey: Keys.serverPushesReminders)
        }
    }

    /// Forgets the account and its sync position. Layout, theme and the server address stay.
    public func signOut(notice: String? = nil) {
        try? secret.set(nil)
        lock.withLock {
            cachedToken = nil
            tokenLoaded = true
        }
        edit { defaults in
            for key in [
                Keys.hasToken, Keys.username, Keys.name, Keys.timezone, Keys.tasksUpdatedSince, Keys.lastSyncAt, Keys.pkceVerifier,
                Keys.userId, Keys.emailReminders, Keys.emailRemindersAvailable, Keys.serverPushesReminders, Keys.pushActive,
            ] {
                defaults.removeObject(forKey: key)
            }
            if let notice { defaults.set(notice, forKey: Keys.notice) }
        }
    }

    // MARK: Account facts

    /// The signed-in user's id, to tell their own comments from collaborators'.
    public var userId: String? { lock.withLock { defaults.bool(forKey: Keys.hasToken) ? defaults.string(forKey: Keys.userId) : nil } }

    /// Whether the server also emails reminders; nil without a server, or when it can't send email.
    public var emailReminders: Bool? {
        lock.withLock {
            guard defaults.bool(forKey: Keys.hasToken) else { return nil }
            if defaults.object(forKey: Keys.emailRemindersAvailable) as? Bool == false { return nil }
            return defaults.object(forKey: Keys.emailReminders) as? Bool ?? true
        }
    }

    public func setEmailReminders(_ on: Bool) { edit { $0.set(on, forKey: Keys.emailReminders) } }

    /// The account's first day of the week, 0 for Sunday; nil without a server (the phone's locale decides).
    public var weekStart: Int? {
        lock.withLock { defaults.bool(forKey: Keys.hasToken) ? defaults.object(forKey: Keys.weekStart) as? Int : nil }
    }

    /// The account's date format, such as "dd.MM.yyyy"; nil without a server (the phone's locale decides).
    public var dateFormat: String? {
        lock.withLock { defaults.bool(forKey: Keys.hasToken) ? defaults.string(forKey: Keys.dateFormat) : nil }
    }

    /// The account's date format and first day of the week, or the phone's own without a server.
    public var datePrefs: DatePrefs { DatePrefs(format: dateFormat, weekStart: weekStart) }

    /// Whether the server posts this phone's reminders by push, so it schedules none itself.
    public var pushCoversReminders: Bool {
        lock.withLock {
            defaults.bool(forKey: Keys.hasToken) && defaults.bool(forKey: Keys.pushActive) && defaults.bool(forKey: Keys.serverPushesReminders)
        }
    }

    public func setPushActive(_ on: Bool) { edit { $0.set(on, forKey: Keys.pushActive) } }

    // MARK: Sync bookkeeping

    public var tasksUpdatedSince: String? { lock.withLock { defaults.string(forKey: Keys.tasksUpdatedSince) } }

    public var lastSyncAt: Date? {
        lock.withLock { defaults.object(forKey: Keys.lastSyncAt) as? Double }.map { Date(timeIntervalSince1970: $0) }
    }

    public func recordSync(tasksUpdatedSince: String, at: Date) {
        edit {
            $0.set(tasksUpdatedSince, forKey: Keys.tasksUpdatedSince)
            $0.set(at.timeIntervalSince1970, forKey: Keys.lastSyncAt)
        }
    }

    public var pkceVerifier: String? { lock.withLock { defaults.string(forKey: Keys.pkceVerifier) } }

    public func setPkceVerifier(_ verifier: String?) { edit { $0.set(verifier, forKey: Keys.pkceVerifier) } }

    // MARK: Appearance

    public var appearance: Appearance {
        lock.withLock {
            Appearance(
                layout: defaults.string(forKey: Keys.layout).flatMap(AppLayout.init(rawValue:)) ?? .thumb,
                theme: defaults.string(forKey: Keys.theme).flatMap(ThemeChoice.init(rawValue:)) ?? .system,
                start: defaults.string(forKey: Keys.start).flatMap(StartScreen.init(rawValue:)) ?? .today
            )
        }
    }

    public func setLayout(_ layout: AppLayout) { edit { $0.set(layout.rawValue, forKey: Keys.layout) } }
    public func setTheme(_ theme: ThemeChoice) { edit { $0.set(theme.rawValue, forKey: Keys.theme) } }
    public func setStart(_ start: StartScreen) { edit { $0.set(start.rawValue, forKey: Keys.start) } }

    /// Whether the app shows reminders as notifications. On by default.
    public var notificationsOn: Bool { lock.withLock { defaults.object(forKey: Keys.notifications) as? Bool ?? true } }
    public func setNotificationsOn(_ on: Bool) { edit { $0.set(on, forKey: Keys.notifications) } }

    /// Projects shown as a board. The server has no field for it, so it stays on this phone, like the web's.
    public var boardProjects: Set<String> { lock.withLock { Set(defaults.stringArray(forKey: Keys.board) ?? []) } }

    public func setBoard(_ projectId: String, _ board: Bool) {
        edit {
            var current = Set($0.stringArray(forKey: Keys.board) ?? [])
            if board { current.insert(projectId) } else { current.remove(projectId) }
            $0.set(Array(current), forKey: Keys.board)
        }
    }
}
