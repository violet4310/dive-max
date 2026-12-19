import ApplicationServices
import Foundation
import Testing
@testable import DiveMax

/// Reproduce an AX provider that ignores task cancellation. Synthetic
/// application handles are opaque: these tests never read another app.
@MainActor private final class Provider {
    var calls = [(pid_t, CheckedContinuation<AXPage, Error>)]()
    func sample(_ pid: pid_t) async throws -> AXPage {
        try await withCheckedThrowingContinuation { calls.append((pid, $0)) }
    }
    func reply(_ index: Int, fail: Bool = false) {
        let (pid, target) = calls[index]
        if fail {
            target.resume(throwing: DiveError("offline"))
            return
        }
        target.resume(
            returning: AXPage(
                pid: pid, window: AXUIElementCreateApplication(getpid()),
                bounds: CGRect(x: index, y: 0, width: 91, height: 66), focused: nil))
    }
    func until(_ check: () -> Bool) async throws {
        let clock = Stopwatch()
        while !check(), clock.ms < 3000 { await Task.yield() }
        try #require(check())
    }
}

@Test @MainActor func simultaneousReadersShareOnlyAnInFlightWatch() async throws {
    let provider = Provider()
    let watch = AXWatch { pid in try await provider.sample(pid) }
    let a = Task { try await watch.read(11) }, b = Task { try await watch.read(11) }
    try await provider.until { watch.pending == 2 && provider.calls.count == 1 }
    a.cancel()
    try await provider.until { watch.pending == 1 }
    await #expect(throws: CancellationError.self) { try await a.value }
    provider.reply(0)
    let first = try await b.value
    #expect(first.pid == 11 && watch.pending == 0)
    let later = Task { try await watch.read(11) }
    try await provider.until { provider.calls.count == 2 }
    provider.reply(1, fail: true)
    await #expect(throws: DiveError("offline")) { try await later.value }
    #expect(watch.pending == 0)
}

@Test @MainActor func cancelledOrReboundScanCannotSatisfyNewReaders() async throws {
    let provider = Provider()
    let watch = AXWatch { pid in try await provider.sample(pid) }
    let old = Task { try await watch.read(1) }
    try await provider.until { provider.calls.count == 1 }
    let rebound = Task { try await watch.read(2) }
    try await provider.until { provider.calls.count == 2 }
    await #expect(throws: CancellationError.self) { try await old.value }
    rebound.cancel()
    try await provider.until { watch.pending == 0 }
    await #expect(throws: CancellationError.self) { try await rebound.value }
    let recent = Task { try await watch.read(2) }
    try await provider.until { provider.calls.count == 3 }
    provider.reply(1)
    provider.reply(0)
    provider.reply(2)
    let current = try await recent.value
    #expect(current.pid == 2 && current.bounds.minX == 2)
    let ending = Task { try await watch.read(2) }
    try await provider.until { provider.calls.count == 4 }
    watch.invalidate()
    #expect(watch.pending == 0)
    await #expect(throws: CancellationError.self) { try await ending.value }
    provider.reply(3)
}
