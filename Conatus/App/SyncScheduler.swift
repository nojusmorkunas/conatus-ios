import ConatusKit
import Foundation
import Network
import Synchronization

/// When to sync, as WorkManager does on Android: soon after each write (a burst of writes makes
/// one sync), with exponential backoff after transient failures, when the network comes back, and
/// whenever the app asks. Background refresh calls [now] too. Syncs themselves never overlap;
/// SyncRepository queues them.
nonisolated final class SyncScheduler: Sendable {
    private static let retryDelays: [Double] = [30, 60, 120, 240, 480, 600]

    private struct State {
        var perform: (@Sendable () async -> ApiProblem?)?
        var pending: Task<Void, Never>?
        var online = true
        var retryAttempt = 0
    }

    private let store: SettingsStore
    private let state = Mutex(State())
    private let monitor = NWPathMonitor()

    init(store: SettingsStore) {
        self.store = store
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let online = path.status == .satisfied
            let cameBack = self.state.withLock { state -> Bool in
                defer { state.online = online }
                if online && !state.online { state.retryAttempt = 0 }
                return online && !state.online
            }
            // Changes made offline go out as soon as there's a network again.
            if cameBack { self.request(after: 1) }
        }
        monitor.start(queue: DispatchQueue(label: "com.useconatus.app.network"))
    }

    func attach(_ perform: @escaping @Sendable () async -> ApiProblem?) {
        state.withLock { $0.perform = perform }
    }

    /// A sync in [after] seconds; a request meanwhile moves it, so a burst of writes makes one sync.
    func request(after delay: Double = 0.8) {
        schedule(after: delay, isRetry: false)
    }

    private func schedule(after delay: Double, isRetry: Bool) {
        guard store.token() != nil else { return }
        // From now, so a change made just before the app goes away still gets sent.
        // Backoff retries wait for longer intervals and don't hold a background assertion open.
        let hold = isRetry ? nil : BackgroundWork.shared.begin()
        state.withLock { state in
            state.pending?.cancel()
            if !isRetry { state.retryAttempt = 0 }
            let perform = state.perform
            state.pending = Task { [weak self] in
                defer { hold?.end() }
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                guard !Task.isCancelled else { return }
                let problem = await perform?()
                guard !Task.isCancelled else { return }
                self?.handleOutcome(problem)
            }
        }
    }

    /// A sync right away, waiting for it. Nil when it worked or there's no server.
    @discardableResult
    func now() async -> ApiProblem? {
        let perform = state.withLock { state -> (@Sendable () async -> ApiProblem?)? in
            state.pending?.cancel()
            state.pending = nil
            state.retryAttempt = 0
            return state.perform
        }
        let hold = BackgroundWork.shared.begin()
        defer { hold.end() }
        let problem = await perform?()
        handleOutcome(problem)
        return problem
    }

    private func handleOutcome(_ problem: ApiProblem?) {
        guard let problem, Self.shouldRetry(problem) else {
            state.withLock { $0.retryAttempt = 0 }
            return
        }
        let delay: Double? = state.withLock { state in
            guard state.online, state.retryAttempt < Self.retryDelays.count else { return nil }
            let next = Self.retryDelays[state.retryAttempt]
            state.retryAttempt += 1
            return next
        }
        if let delay { schedule(after: delay, isRetry: true) }
    }

    private static func shouldRetry(_ problem: ApiProblem) -> Bool {
        switch problem {
        case .offline: true
        case let .server(status, _): status == 0 || status == 429 || status >= 500
        case .unauthorized: false
        }
    }
}
