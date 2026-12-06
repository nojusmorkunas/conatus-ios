import Foundation

/// Choosing a server, signing in and out, as Android's SessionRepository. Methods return an error
/// message for the screen, or nil on success.
public final class SessionRepository: Sendable {
    private let store: SettingsStore
    private let db: ConatusDatabase
    private let apiFor: @Sendable (URL) -> ConatusAPI
    /// What the server shows on its "Sign in on …?" page and in its list of API tokens.
    private let deviceName: String
    /// Runs before the token is revoked at sign-out, to stop the server waking this phone.
    private let beforeSignOut: @Sendable (ConatusAPI) async -> Void
    /// Runs once a sign-in is stored, to schedule background sync and the first sync.
    private let afterSignIn: @Sendable () async -> Void
    /// Runs on every sign-out, once the account's data is gone, to take its reminders off the phone.
    private let afterSignOut: @Sendable () async -> Void
    /// Taken turn about with sync, so a sync can't put the old account's data back.
    private let gate: SyncGate

    public init(
        store: SettingsStore, db: ConatusDatabase, deviceName: String, apiFor: @escaping @Sendable (URL) -> ConatusAPI, gate: SyncGate = SyncGate(),
        beforeSignOut: @escaping @Sendable (ConatusAPI) async -> Void = { _ in }, afterSignIn: @escaping @Sendable () async -> Void = {},
        afterSignOut: @escaping @Sendable () async -> Void = {}
    ) {
        self.store = store
        self.db = db
        self.deviceName = deviceName
        self.apiFor = apiFor
        self.beforeSignOut = beforeSignOut
        self.afterSignIn = afterSignIn
        self.afterSignOut = afterSignOut
        self.gate = gate
    }

    public func forgetServer() { store.forgetServer() }

    /// Starts using the app without a server, with an Inbox of its own.
    public func useLocally() async throws {
        try await db.write { _ = try $0.inbox() }
        store.useLocally()
    }

    public func chooseServer(_ input: String) async -> String? {
        guard let url = normalizeServerURL(input) else { return "That isn't a web address. Try something like conatus.example.com." }
        // A server on the local network often has no certificate, so an address without a scheme also gets a try over http.
        var plain = URLComponents(url: url, resolvingAgainstBaseURL: false)
        plain?.scheme = "http"
        return await connect(url, fallback: input.contains("://") ? nil : plain?.url)
    }

    private func connect(_ url: URL, fallback: URL?) async -> String? {
        do {
            let health = try await apiFor(url).health()
            guard health.status == "ok" else { return "The server answered, but says it isn't ready. Try again in a moment." }
            store.setServer(url.absoluteString)
            return nil
        } catch let error as HTTPError {
            switch error.status {
            case 404: return "There's no Conatus server at that address."
            case 503: return "The server is running, but can't reach its database. Try again in a moment."
            default: return apiProblem(from: error).message
            }
        } catch is DecodingError {
            return "There's no Conatus server at that address."
        } catch let error as URLError {
            if let fallback, let host = url.host, await allowsPlainHttp(host: host) { return await connect(fallback, fallback: nil) }
            let message = apiProblem(from: error).message
            if let host = url.host, await allowsPlainHttp(host: host) {
                return "\(message) If this server is on your local network, check that Local Network access is enabled for Conatus in Settings → Privacy & Security."
            }
            return message
        } catch {
            return apiProblem(from: error).message
        }
    }

    public func signInWithPassword(username: String, password: String) async -> String? {
        await attempt {
            let token = try await self.api().deviceToken(username: username.trimmingCharacters(in: .whitespaces), password: password, deviceName: self.deviceName).token
            try await self.finishSignIn(token)
        }
    }

    /// The page to open in the browser sheet. The verifier waits in the settings in case the app is stopped meanwhile.
    public func browserSignInURL() -> URL? {
        guard let server = store.serverURL, var components = URLComponents(string: server + "device-login") else { return nil }
        let verifier = PKCE.verifier()
        store.setPkceVerifier(verifier)
        components.queryItems = [URLQueryItem(name: "device", value: deviceName), URLQueryItem(name: "challenge", value: PKCE.challenge(verifier))]
        return components.url
    }

    /// Handles com.useconatus.app:/auth?code=… (or ?error=…) coming back from the browser.
    public func finishBrowserSignIn(_ redirect: URL) async -> String? {
        let query = URLComponents(url: redirect, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if query.contains(where: { $0.name == "error" }) {
            store.setPkceVerifier(nil)
            return "Sign-in was cancelled in the browser."
        }
        guard let code = query.first(where: { $0.name == "code" })?.value else { return "The browser didn't send a sign-in code. Try again." }
        guard let verifier = store.pkceVerifier else { return "That sign-in link has already been used. Start again from the app." }
        return await attempt {
            let token = try await self.api().deviceToken(code: code, codeVerifier: verifier).token
            try await self.finishSignIn(token)
        }
    }

    /// Signing out yourself also revokes the token on the server. Waits for a sync that's running, after telling it to stop.
    /// Returns an error message if local data could not be cleared, leaving the session intact so another account can't see it.
    @discardableResult
    public func signOut() async -> String? {
        gate.cancelAll()
        return await gate.run { await self.finishSignOut(notice: nil) }
    }

    /// The server ended the sign-in, or the phone lost it, which a sync finds out. [notice] says why.
    /// Only for code already inside the sync gate: waiting there would never end.
    public func signOutDuringSync(notice: String) async {
        _ = await finishSignOut(notice: notice)
    }

    private func finishSignOut(notice: String?) async -> String? {
        let token = store.token()
        let currentApi = try? api()
        // Clear local tables before revoking the server token, so if local cleanup fails the
        // session remains intact and valid rather than leaving a dead token behind.
        do {
            try await db.clearAllTables()
        } catch {
            return "Couldn't clear this device's tasks while signing out. Try again."
        }
        var revoked = notice != nil
        if notice == nil, let token, let currentApi {
            // Before the revoke, so the server stops waking this device even if the revoke doesn't get through.
            await beforeSignOut(currentApi)
            // Offline, or on a server before 1.3.3, this fails and the token stays valid.
            revoked = (try? await withTimeout(seconds: 5) { try await currentApi.revokeDeviceToken(token) }) != nil
        } else if token == nil {
            revoked = true
        }
        await afterSignOut()
        store.signOut(notice: notice ?? (revoked ? nil : "The server didn't confirm the sign-out, so this device stays listed under API tokens on the web until you revoke it there."))
        return nil
    }

    private func finishSignIn(_ token: String) async throws {
        let me = try await api().context(token: token).user
        try store.signIn(token: token, username: me.username, name: me.name, timezone: me.timezone)
        store.updateUser(me)
        await afterSignIn()
    }

    private func api() throws -> ConatusAPI {
        guard let server = store.serverURL, let url = URL(string: server) else { throw ApiProblem.offline("No server is chosen.") }
        return apiFor(url)
    }

    private func attempt(_ block: @escaping @Sendable () async throws -> Void) async -> String? {
        do {
            try await block()
            return nil
        } catch is KeychainError {
            return "Couldn't save your sign-in to the Keychain. Unlock this device and try again."
        } catch {
            let problem = apiProblem(from: error)
            if case let .unauthorized(message) = problem {
                switch message {
                case "Invalid credentials": return "That username and password don't match."
                case "Invalid or expired code": return "That sign-in link expired. Start again from the app."
                default: return message
                }
            }
            return problem.message
        }
    }
}

/// Why the phone signed out by itself, with how many changes went with it. [reason] is a sentence.
public func signedOutNotice(_ reason: String, unsent: Int) -> String {
    let lost = switch unsent {
    case 0: ""
    case 1: " 1 change that hadn't been sent was lost."
    default: " \(unsent) changes that hadn't been sent were lost."
    }
    return "\(reason)\(lost) Sign in again."
}

struct TimeoutError: Error {}

/// Runs [operation], giving up after [seconds].
func withTimeout<T: Sendable>(seconds: Double, _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(for: .seconds(seconds))
            throw TimeoutError()
        }
        let result = try await group.next()!
        group.cancelAll()
        return result
    }
}
