import Foundation

/// A voice session or a single task owns each buffer. It contains at most
/// three compressed changes by default. An optional live index rotates
/// out old frames on the same 30 s clock. A task keeps at most three.
@MainActor final class PictureHistory {
    struct Snapshot: Equatable {
        let scope: String
        let changes: [Data]
        let selected: [[String]]
        let deadline: ContinuousClock.Instant
        let onset: Int?
        let includeOnset: Bool
        struct Timed: Equatable {
            let reference: FrameReference
            let sent: Int
            let beforeMS: Int
        }
        var timed: Timed?
        var selectedIndex: Int? { timed != nil ? 0 : includeOnset ? onset : nil }

        /// Packet order reflects what was sent, not a synchronized camera
        /// clock. Explicit onset requests also keep a static start frame:
        /// the window may change before the next network request.
        var referenceIndices: [Int] {
            if timed != nil { return [0] }
            if includeOnset, let onset, onset == changes.indices.last {
                return Array(changes.indices.suffix(2))
            }
            return Array(changes.indices.dropLast().suffix(2))
        }
        var speechStartFrame: Int? {
            guard let onset, let index = referenceIndices.firstIndex(of: onset) else { return nil }
            return index + 1
        }

        func past(in scene: Scene, allowImages: Bool) -> [Data] {
            guard allowImages, scope == scene.scope, !scene.truncated, !scene.captureResumed, let current = scene.image,
                !current.isEmpty, ContinuousClock.now < deadline, !changes.isEmpty
            else { return [] }
            // Freeze the reference sequence for the whole turn. Recomputing
            // the slice after an edit would change what "first" refers to.
            return referenceIndices.map { changes[$0] }
        }
    }

    typealias Instant = ContinuousClock.Instant
    private typealias Change = (serial: Int, sent: Instant, expires: Instant, jpeg: Data, selected: [String])
    private var changes = [Change]()
    private let indexed: Bool
    private var nextSerial = 0
    private var onset: (turn: Int, serial: Int?, time: Instant)?
    private let ttl: Duration
    private var expiry: Task<Void, Never>?
    private let scope: String
    init(scope: String, ttl: Duration = .seconds(30), indexed: Bool = false) {
        self.indexed = indexed
        self.ttl = min(ttl, .seconds(30))
        self.scope = scope
    }

    private func expire() {
        let now = ContinuousClock.now
        changes.removeAll { $0.expires <= now }
        expiry?.cancel()
        guard let first = changes.first else {
            expiry = nil
            return
        }
        expiry = Task { [weak self] in
            do { try await Task.sleep(until: first.expires, clock: .continuous) } catch { return }
            self?.expire()
        }
    }

    /// Pin within the existing buffer, not in an additional cache. A
    /// breathing pause in the same utterance must not move the anchor.
    func beganSpeaking(turn: Int, at now: Instant = .now) {
        guard onset?.turn != turn else { return }
        expire()
        onset = (turn, changes.last?.serial, now)
    }

    func releaseSpeech() {
        onset = nil
    }

    func append(_ image: Data, selected: [String] = [], number: Int? = nil, at now: Instant = .now) {
        guard (1...100_000).contains(image.count), changes.last?.jpeg != image else { return }
        let names = selected.prefix(12).filter { !$0.isEmpty && !Policy.sensitive($0) }
        let serial = number ?? nextSerial + 1
        guard serial > nextSerial, changes.last.map({ $0.sent <= now }) ?? true else { return }
        nextSerial = serial
        changes.append((serial, now, now.advanced(by: ttl), image, names.map { TaskMemory.safe($0) }))
        if changes.count > (indexed ? 60 : 3) { changes.remove(at: changes.first?.serial == onset?.serial ? 1 : 0) }
        expire()
    }

    // A task records a page only after actually leaving it. Unlike a live
    // camera sequence, this list does not already include the current frame.
    func earlierPages(in scene: Scene) -> [Data] {
        expire()
        guard scene.scope == scope, !scene.truncated, let current = scene.image, !current.isEmpty else { return [] }
        return changes.suffix(2).compactMap { $0.jpeg == current ? nil : $0.jpeg }
    }

    /// Only the most recent departures from this same window. Preserve
    /// each capture's original clock when deriving a contact sheet: looking
    /// at old evidence must never renew its lifetime.
    func departures(in scene: Scene) -> [(step: Int, sent: Instant, jpeg: Data)] {
        expire()
        guard !indexed, scope == scene.scope, !scene.truncated, !scene.captureResumed, scene.image != nil else {
            return []
        }
        return changes.suffix(3).map { ($0.serial, $0.sent, $0.jpeg) }
    }

    func snapshot(for goal: String) -> Snapshot? {
        guard ModelIntent.dependsOnContext(goal) else { return nil }
        expire()
        if let requested = FrameReference.parse(goal) {
            guard indexed else { return nil }
            let current = ContinuousClock.now
            let origin = onset?.time ?? current
            let item: Change?
            switch requested {
            case .sent(let number):
                item = changes.first { $0.serial == number }
            case .seconds(let seconds):
                guard seconds <= 30 else { return nil }
                let cutoff = origin.advanced(by: .seconds(-seconds))
                item = changes.last { $0.sent <= cutoff }
            case .ambiguous: return nil
            }
            guard let item, item.expires > current else { return nil }
            let elapsed = item.sent.duration(to: origin).components
            let ms = Int(elapsed.seconds) * 1000 + Int(elapsed.attoseconds / 1_000_000_000_000_000)
            return Snapshot(
                scope: scope, changes: [item.jpeg], selected: [item.selected], deadline: item.expires,
                onset: nil, includeOnset: false, timed: .init(reference: requested, sent: item.serial, beforeMS: ms))
        }
        // Choose the same three pictures even when a longer history is
        // available. Extra retention never expands ordinary API requests.
        var recent = Array(changes.suffix(3))
        if let pin = changes.first(where: { $0.serial == onset?.serial }),
            !recent.contains(where: { $0.serial == pin.serial })
        {
            recent[0] = pin
        }
        guard let deadline = recent.first?.expires else { return nil }
        let anchor = recent.firstIndex { $0.serial == onset?.serial }
        return Snapshot(
            scope: scope, changes: recent.map(\.jpeg), selected: recent.map(\.selected),
            deadline: deadline, onset: anchor, includeOnset: ModelIntent.refersToSpeechStart(goal))
    }

    /// Browsing never copies an entire filmstrip into SwiftUI state.
    /// Store only stream numbers in controls and check freshness on tap.
    var availableFrames: [Int] {
        guard indexed else { return [] }
        let now = Instant.now
        return changes.compactMap { $0.expires > now ? $0.serial : nil }
    }

    func picture(_ n: Int) -> (jpeg: Data, ageMS: Int)? {
        guard indexed else { return nil }
        let now = Instant.now
        guard let item = changes.first(where: { $0.serial == n && $0.expires > now }) else { return nil }
        let age = item.sent.duration(to: now).components
        return (item.jpeg, Int(age.seconds) * 1000 + Int(age.attoseconds / 1_000_000_000_000_000))
    }

    func clear() {
        expiry?.cancel()
        expiry = nil
        releaseSpeech()
        changes.removeAll()
    }
}
