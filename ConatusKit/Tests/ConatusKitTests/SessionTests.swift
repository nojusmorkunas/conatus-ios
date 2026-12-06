import Foundation
import Testing
@testable import ConatusKit

/// Answers each request with what [respond] says, or fails it as a dropped connection.
final class StubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var respond: (@Sendable (URLRequest) -> (Int, String)?)?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let (status, body) = Self.respond?(request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static var session: URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: configuration)
    }
}

private final class ScriptedSecret: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [SecretRead]
    private(set) var reads = 0

    init(_ answers: [SecretRead]) { self.answers = answers }

    func read() -> SecretRead {
        lock.withLock {
            reads += 1
            return answers.count > 1 ? answers.removeFirst() : answers[0]
        }
    }

    func set(_ value: String?) throws {}
}

private final class FailingSecret: SecretStore, @unchecked Sendable {
    func read() -> SecretRead { .missing }
    func set(_ value: String?) throws { throw KeychainError(status: -25308) }
}

private func freshDefaults() -> UserDefaults {
    UserDefaults(suiteName: "conatus-tests-\(UUID().uuidString)")!
}

@Suite struct TokenTests {
    private func signedIn(_ secret: any SecretStore) -> SettingsStore {
        let defaults = freshDefaults()
        defaults.set(true, forKey: "has_token")
        defaults.set("https://example.com/", forKey: "server_url")
        defaults.set("admin", forKey: "username")
        return SettingsStore(defaults: defaults, secret: secret)
    }

    @Test func aTokenThatsGoneIsLost() {
        let store = signedIn(ScriptedSecret([.missing]))
        #expect(store.token() == nil)
        #expect(store.tokenLost)
    }

    @Test func aTokenThatCantBeReadYetIsNotLostAndIsReadAgain() {
        let secret = ScriptedSecret([.unavailable, .unavailable, .found("abc")])
        let store = signedIn(secret)
        #expect(store.token() == nil)
        #expect(!store.tokenLost)
        // Before the first unlock nil isn't cached: this read gets the token.
        #expect(store.token() == "abc")
        #expect(!store.tokenLost)
    }

    @Test func signedOutIsNotLost() {
        let store = SettingsStore(defaults: freshDefaults(), secret: ScriptedSecret([.missing]))
        #expect(!store.tokenLost)
    }

    @Test func aLostTokenSignsOutWithoutCallingTheServer() async throws {
        let db = try ConatusDatabase.inMemory()
        let store = signedIn(ScriptedSecret([.missing]))
        let lost = Box(0)
        let sync = SyncRepository(db: db, outbox: Outbox(db: db), store: store, api: { nil }, onTokenLost: { lost.withLock { $0 += 1 } }, onRevoked: {})
        let problem = await sync.sync()
        #expect(lost.withLock { $0 } == 1)
        #expect(problem != nil)
    }
    @Test func aFailedKeychainWriteDoesNotMarkTheSessionSignedIn() {
        let store = SettingsStore(defaults: freshDefaults(), secret: FailingSecret())
        store.setServer("https://example.com/")
        #expect(throws: KeychainError.self) {
            try store.signIn(token: "tok", username: "admin", name: nil, timezone: "UTC")
        }
        #expect(!store.session.isSignedIn)
        #expect(store.token() == nil)
    }
}

@Suite struct SignedOutNoticeTests {
    @Test func saysHowManyChangesWereLost() {
        let reason = "This iPhone's sign-in was revoked on the server."
        #expect(signedOutNotice(reason, unsent: 0) == "This iPhone's sign-in was revoked on the server. Sign in again.")
        #expect(signedOutNotice(reason, unsent: 1) == "This iPhone's sign-in was revoked on the server. 1 change that hadn't been sent was lost. Sign in again.")
        #expect(signedOutNotice(reason, unsent: 3) == "This iPhone's sign-in was revoked on the server. 3 changes that hadn't been sent were lost. Sign in again.")
    }
}

@Suite struct SyncGateTests {
    @Test func workTakesTurnsInTheOrderItAsked() async {
        let gate = SyncGate()
        let log = Box<[String]>([])
        let (entered, enter) = AsyncStream<Void>.makeStream()
        let (release, letGo) = AsyncStream<Void>.makeStream()
        let first = Task {
            await gate.run {
                log.withLock { $0.append("sync starts") }
                enter.yield()
                for await _ in release { break }
                log.withLock { $0.append("sync ends") }
            }
        }
        for await _ in entered { break }
        let second = Task { await gate.run { log.withLock { $0.append("sign out") } } }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(log.withLock { $0 } == ["sync starts"])
        letGo.yield()
        await first.value
        await second.value
        #expect(log.withLock { $0 } == ["sync starts", "sync ends", "sign out"])
    }

    @Test func aRevokedSignInSignsOutFromInsideTheSyncWithoutDeadlocking() async throws {
        let db = try ConatusDatabase.inMemory()
        let defaults = freshDefaults()
        let store = SettingsStore(defaults: defaults, secret: MemorySecret("tok"))
        store.setServer("https://example.com/")
        try store.signIn(token: "tok", username: "admin", name: nil, timezone: "UTC")
        let gate = SyncGate()
        let session = SessionRepository(store: store, db: db, deviceName: "Test", apiFor: { ConatusAPI(baseURL: $0, session: StubProtocol.session, token: { "tok" }) }, gate: gate)
        await gate.run { await session.signOutDuringSync(notice: "Gone.") }
        #expect(store.session == .signedOut(serverURL: "https://example.com/", notice: "Gone."))
    }

    @Test func signingOutClearsTheAccountsRemindersEveryWay() async throws {
        let db = try ConatusDatabase.inMemory()
        let store = SettingsStore(defaults: freshDefaults(), secret: MemorySecret())
        store.setServer("https://example.com/")
        try store.signIn(token: "tok", username: "admin", name: nil, timezone: "UTC")
        let cleared = Box(0)
        let session = SessionRepository(
            store: store, db: db, deviceName: "Test", apiFor: { ConatusAPI(baseURL: $0, session: StubProtocol.session) },
            afterSignOut: { cleared.withLock { $0 += 1 } }
        )
        await session.signOutDuringSync(notice: "Gone.")
        #expect(cleared.withLock { $0 } == 1)
        try store.signIn(token: "tok", username: "admin", name: nil, timezone: "UTC")
        #expect(await session.signOut() == nil)
        #expect(cleared.withLock { $0 } == 2)
    }
}

@Suite(.serialized) struct ChooseServerTests {
    private func session(_ store: SettingsStore, db: ConatusDatabase) -> SessionRepository {
        SessionRepository(store: store, db: db, deviceName: "Test", apiFor: { ConatusAPI(baseURL: $0, session: StubProtocol.session) })
    }

    private let healthy = #"{"status":"ok","db":"up"}"#

    @Test func aLocalAddressWithoutASchemeFallsBackToHttp() async throws {
        let db = try ConatusDatabase.inMemory()
        let store = SettingsStore(defaults: freshDefaults(), secret: MemorySecret())
        let body = healthy
        StubProtocol.respond = { $0.url?.scheme == "http" ? (200, body) : nil }
        #expect(await session(store, db: db).chooseServer("192.168.1.20:3000") == nil)
        #expect(store.serverURL == "http://192.168.1.20:3000/")
    }

    @Test func anAddressGivenWithASchemeIsTakenAtItsWord() async throws {
        let db = try ConatusDatabase.inMemory()
        let store = SettingsStore(defaults: freshDefaults(), secret: MemorySecret())
        let body = healthy
        StubProtocol.respond = { $0.url?.scheme == "http" ? (200, body) : nil }
        #expect(await session(store, db: db).chooseServer("https://192.168.1.20:3000") != nil)
        #expect(store.serverURL == nil)
    }

    @Test func aPublicAddressNeverFallsBack() async throws {
        let db = try ConatusDatabase.inMemory()
        let store = SettingsStore(defaults: freshDefaults(), secret: MemorySecret())
        let asked = Box<[String]>([])
        StubProtocol.respond = { request in
            asked.withLock { $0.append(request.url?.scheme ?? "") }
            return nil
        }
        #expect(await session(store, db: db).chooseServer("8.8.8.8") != nil)
        #expect(asked.withLock { $0 } == ["https"])
    }

    @Test func anHttpsAnswerThatIsAnErrorDoesntFallBack() async throws {
        let db = try ConatusDatabase.inMemory()
        let store = SettingsStore(defaults: freshDefaults(), secret: MemorySecret())
        let asked = Box<[String]>([])
        StubProtocol.respond = { request in
            asked.withLock { $0.append(request.url?.scheme ?? "") }
            return (404, "{}")
        }
        #expect(await session(store, db: db).chooseServer("192.168.1.20") == "There's no Conatus server at that address.")
        #expect(asked.withLock { $0 } == ["https"])
    }

    @Test func aKeychainFailureDuringSignInReturnsAUserFacingMessage() async throws {
        let db = try ConatusDatabase.inMemory()
        let store = SettingsStore(defaults: freshDefaults(), secret: FailingSecret())
        store.setServer("https://example.com/")
        StubProtocol.respond = { request in
            if request.url?.path.hasSuffix("device-token") == true {
                return (200, #"{"id":"t1","token":"tok"}"#)
            }
            return (200, #"{"today":"2026-01-01","user":{"id":"u1","username":"admin","name":"Admin","timezone":"UTC"}}"#)
        }
        let problem = await session(store, db: db).signInWithPassword(username: "admin", password: "secret")
        #expect(problem == "Couldn't save your sign-in to the Keychain. Unlock this device and try again.")
        #expect(!store.session.isSignedIn)
    }
}

@Suite struct UploadOrderTests {
    private func task(_ id: String, parent: String? = nil, order: String = "a", done: Bool = true) -> TaskEntity {
        TaskEntity(id: id, projectId: "p", parentId: parent, content: id, isCompleted: done, order: order)
    }

    @Test func everyCreateGoesFirstParentsBeforeSubTasksThenCompletionsFromTheBottomUp() {
        let tasks = [task("grandchild", parent: "second", order: "a"), task("second", parent: "parent", order: "b"), task("first", parent: "parent", order: "a"), task("parent")]
        let (creates, completes) = uploadOrder(tasks)
        #expect(creates.map(\.id) == ["parent", "first", "second", "grandchild"])
        #expect(completes.map(\.id) == ["grandchild", "second", "first", "parent"])
    }

    @Test func openTasksArentCompletedAndAParentTheUploadDoesntIncludeDoesntCount() {
        let (creates, completes) = uploadOrder([task("child", parent: "on server", order: "b"), task("open", order: "a", done: false)])
        #expect(creates.map(\.id) == ["open", "child"])
        #expect(completes.map(\.id) == ["child"])
    }

    @Test func uploadingQueuesEveryCreateBeforeAnyCompletion() async throws {
        let db = try ConatusDatabase.inMemory()
        let writes = TaskWrites(db: db, connected: { true }, today: { LocalDate(iso: "2026-11-10")! }, requestSync: {})
        try await db.write { try $0.tasks.upsert([self.task("local:parent"), self.task("local:child", parent: "local:parent")]) }
        try await writes.upload()
        let kinds = try await db.read { try $0.changes.all() }.map { "\($0.kind) \($0.taskId)" }
        #expect(kinds == ["create local:parent", "create local:child", "complete local:child", "complete local:parent"])
    }

    @Test func restoringASubtreeMadeOnThePhoneUsesTheSameOrder() async throws {
        let db = try ConatusDatabase.inMemory()
        let writes = TaskWrites(db: db, connected: { true }, today: { LocalDate(iso: "2026-11-10")! }, requestSync: {})
        var parent = task("local:parent")
        var child = task("local:child", parent: "local:parent")
        parent.deletedAt = "2026-11-10T10:00:00.000Z"
        child.deletedAt = "2026-11-10T10:00:00.000Z"
        try await db.write { [parent, child] in try $0.tasks.upsert([parent, child]) }
        try await writes.restore(parent)
        let kinds = try await db.read { try $0.changes.all() }.map { "\($0.kind) \($0.taskId)" }
        #expect(kinds == ["create local:parent", "create local:child", "complete local:child", "complete local:parent"])
    }
}

@Suite struct LabelUploadTests {
    @Test func aLabelTheAccountHasIsReusedWhateverItsCapitalisation() async throws {
        let db = try ConatusDatabase.inMemory()
        let lists = ListWrites(db: db, connected: { true }, requestSync: {})
        try await db.write { db in
            try db.labels.upsert([
                LabelEntity(id: "server-urgent", name: "urgent", color: "red"),
                LabelEntity(id: "local:urgent", name: "URGENT", color: "blue"),
                LabelEntity(id: "local:new", name: "New", color: "blue"),
            ])
            try db.tasks.upsert([TaskEntity(id: "t", projectId: "p", content: "t", labelIds: ["local:urgent", "local:new"])])
        }
        try await lists.upload()
        let (labels, task, queued) = try await db.read { db in (try db.labels.all(), try db.tasks.get("t"), try db.changes.all()) }
        #expect(Set(labels.map(\.id)) == ["server-urgent", "local:new"])
        #expect(task?.labelIds == ["server-urgent", "local:new"])
        #expect(queued.map(\.taskId) == ["local:new"])
    }
}

@Suite struct ServerHostTests {
    @Test func showsThePortUnlessItsAStandardOne() {
        #expect(serverHost("http://localhost:3000/") == "localhost:3000")
        #expect(serverHost("https://conatus.example.com/") == "conatus.example.com")
        #expect(serverHost("https://conatus.example.com:443/") == "conatus.example.com")
        #expect(serverHost("http://nas.local:80/") == "nas.local")
    }
}
