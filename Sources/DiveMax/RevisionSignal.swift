import Foundation
import os

/// A producer advances the revision only after making new data visible.
/// Readers can await a change between two observations without polling,
/// retaining media, or missing a signal between their read and wait.
final class RevisionSignal: Sendable {
    private struct State: Sendable {
        var revision = 0
        var waiting = [UUID: AsyncStream<Void>.Continuation]()
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    var revision: Int { state.withLock { $0.revision } }

    func notify() {
        let pending = state.withLock { state in
            state.revision &+= 1
            let listeners = state.waiting
            state.waiting = [:]
            return listeners
        }
        for listener in pending.values { listener.finish() }
    }

    func wait(after seen: Int, until deadline: ContinuousClock.Instant) async throws {
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { return }
        let (stream, end) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        guard
            state.withLock({ state in
                guard state.revision == seen else { return false }
                state.waiting[id] = end
                return true
            })
        else { return }
        let expiry = Task {
            try await Task.sleep(until: deadline, clock: .continuous)
            end.finish()
        }
        defer {
            expiry.cancel()
            state.withLock { $0.waiting[id] = nil }
        }
        // Cancellation of the waiting task also ends this iteration.
        for await _ in stream {}
        try Task.checkCancellation()
    }
}
