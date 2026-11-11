import Foundation
import Synchronization

/// Runs syncs and sign-outs one at a time, in the order they ask. A sign-out has to wait for a
/// sync, or the sync would put the old account's data back into the wiped database.
public final class SyncGate: Sendable {
    private struct State {
        var tail: Task<Void, Never>?
        /// Cancels each piece of work that hasn't finished.
        var cancels: [UUID: @Sendable () -> Void] = [:]
    }

    private let state = Mutex(State())

    public init() {}

    /// Runs [work] once everything that asked before it has finished. Work running inside the gate
    /// must not call this, as it would wait for itself.
    func run<T: Sendable>(_ work: @escaping @Sendable () async -> T) async -> T {
        let id = UUID()
        let task = state.withLock { state -> Task<T, Never> in
            let previous = state.tail
            let next = Task<T, Never> {
                await previous?.value
                let value = await work()
                self.state.withLock { _ = $0.cancels.removeValue(forKey: id) }
                return value
            }
            state.tail = Task { _ = await next.value }
            state.cancels[id] = { next.cancel() }
            return next
        }
        return await task.value
    }

    /// Stops what's running and what's waiting, as soon as each can stop.
    public func cancelAll() {
        for cancel in state.withLock({ Array($0.cancels.values) }) { cancel() }
    }
}
