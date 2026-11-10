import ConatusKit
import Foundation
import Network
import Synchronization

/// When to sync, as WorkManager does on Android: soon after each write (a burst of writes makes
/// one sync), when the network comes back, and whenever the app asks. Background refresh calls
/// [now] too. Syncs themselves never overlap; SyncRepository queues them.
nonisolated final class SyncScheduler: Sendable {
    private struct State {
        var perform: (@Sendable () async -> ApiProblem?)?
        var pending: Task<Void, Never>?
        var online = true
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
        guard store.token() != nil else { return }
        // From now, so a change made just before the app goes away still gets sent.
        let hold = BackgroundWork.shared.begin()
        state.withLock { state in
            state.pending?.cancel()
            let perform = state.perform
            state.pending = Task {
                defer { hold.end() }
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                guard !Task.isCancelled else { return }
                _ = await perform?()
            }
        }
    }

    /// A sync right away, waiting for it. Nil when it worked or there's no server.
    @discardableResult
    func now() async -> ApiProblem? {
        let perform = state.withLock { state -> (@Sendable () async -> ApiProblem?)? in
            state.pending?.cancel()
            state.pending = nil
            return state.perform
        }
        let hold = BackgroundWork.shared.begin()
        defer { hold.end() }
        return await perform?()
    }
}
