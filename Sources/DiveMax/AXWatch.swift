import Foundation

/// Planning and verification may be waiting on the same window at the same
/// instant. Only overlap their change probes. Never cache a completed sample
/// or let approval, dispatch, capture or result checks use this path.
@MainActor
final class AXWatch {
    private var flight: (pid: pid_t, id: UUID, worker: Task<Void, Never>)?
    private var waiting = [UUID: CheckedContinuation<AXPage, Error>]()
    private let scan: @Sendable (pid_t) async throws -> AXPage

    init(scan: @escaping @Sendable (pid_t) async throws -> AXPage = { try AXReader.scan($0) }) {
        self.scan = scan
    }

    func read(_ pid: pid_t) async throws -> AXPage {
        try Task.checkCancellation()
        let id = UUID()
        let page = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if let flight, flight.pid != pid { invalidate() }
                waiting[id] = continuation
                if flight == nil { begin(pid) }
            }
        } onCancel: {
            // Some AX providers can take hundreds of milliseconds to return.
            // User interruption and fast model replies need not wait for AX.
            Task { @MainActor [weak self] in self?.remove(id) }
        }
        try Task.checkCancellation()
        return page
    }

    private func begin(_ pid: pid_t) {
        let id = UUID()
        let worker = Task.detached(priority: .utility) { [weak self, scan] in
            let result: Result<AXPage, Error>
            do {
                try Task.checkCancellation()
                result = .success(try await scan(pid))
            } catch {
                result = .failure(error)
            }
            await self?.deliver(result, for: id)
        }
        flight = (pid, id, worker)
    }

    private func deliver(_ result: Result<AXPage, Error>, for id: UUID) {
        guard flight?.id == id else { return }
        let targets = waiting.values
        waiting.removeAll()
        flight = nil
        for target in targets { target.resume(with: result) }
    }

    private func remove(_ id: UUID) {
        guard let target = waiting.removeValue(forKey: id) else { return }
        target.resume(throwing: CancellationError())
        if waiting.isEmpty { invalidate() }
    }

    func invalidate() {
        guard let flight else { return }
        flight.worker.cancel()
        deliver(.failure(CancellationError()), for: flight.id)
    }

    #if DEBUG
    var pending: Int { waiting.count }
    #endif
}
