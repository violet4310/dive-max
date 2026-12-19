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
        var second: Timed?
        var request: FrameReference? {
            guard let timed else { return nil }
            if let second { return .comparison(timed.reference, second.reference) }
            return timed.reference
        }
        var selectedIndex: Int? {
            guard second == nil else { return nil }
            return timed != nil ? 0 : includeOnset ? onset : nil
        }

        /// Packet order reflects what was sent, not a synchronized camera
        /// clock. Explicit onset requests also keep a static start frame:
        /// the window may change before the next network request.
        var referenceIndices: [Int] {
            // A comparison is a separate, read-only request. Put each
            // image in the same position as its reference in the question.
            // Action planning below still gets chronological history.
            if timed != nil, second != nil { return [0, 1] }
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
                !current.isEmpty, ContinuousClock.now < deadline, !changes.isEmpty,
                changes.count == selected.count, second == nil || (timed != nil && changes.count == 2)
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
    // A bookmark is only a serial. It never copies a JPEG, extends
    // retention, or exempts the selected frame from capacity eviction.
    private var markedSerial: Int?
    var mark: Int? {
        guard let markedSerial, availableFrames.contains(markedSerial) else { return nil }
        return markedSerial
    }

    @discardableResult
    func setMark(_ serial: Int?) -> Bool {
        markedSerial = nil
        guard indexed else { return false }
        if let serial, !availableFrames.contains(serial) { return false }
        markedSerial = serial
        return true
    }

    private func received(at turn: Int?) -> Int? {
        if let turn {
            // Do not silently substitute a later frame if the microphone
            // did not witness the start of this particular utterance.
            return onset?.turn == turn ? onset?.serial : nil
        }
        return changes.last?.serial
    }

    func markCurrent(turn: Int?) -> Int? {
        let serial = received(at: turn)
        return setMark(serial) ? serial : nil
    }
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
        // Audio can reach this actor after a newer image. A post-onset
        // frame cannot stand in for the one the speaker was referring to.
        onset = (turn, changes.last { $0.sent <= now }?.serial, now)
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

    func snapshot(for goal: String, spokenTurn: Int? = nil) -> Snapshot? {
        guard ModelIntent.dependsOnContext(goal) else { return nil }
        expire()
        if let requested = FrameReference.parse(goal) {
            guard indexed else { return nil }
            let current = ContinuousClock.now
            let origin = onset?.time ?? current
            func locate(_ reference: FrameReference) -> Change? {
                switch reference {
                case .sent(let number):
                    return changes.first { $0.serial == number }
                case .seconds(let seconds):
                    guard (1...30).contains(seconds) else { return nil }
                    let cutoff = origin.advanced(by: .seconds(-seconds))
                    return changes.last { $0.sent <= cutoff }
                case .marked: return changes.first { $0.serial == mark }
                case .atRequest:
                    let serial = received(at: spokenTurn)
                    return changes.first { $0.serial == serial }
                case .ambiguous, .comparison: return nil
                }
            }
            let points = requested.points
            let items = points.compactMap(locate)
            // A change-only stream can point both times to the same sent
            // picture. That is insufficient evidence of what happened between.
            guard items.count == points.count, Set(items.map(\.serial)).count == items.count,
                let deadline = items.map(\.expires).min(), deadline > current
            else { return nil }
            let marks = zip(points, items).map { ref, item in
                let elapsed = item.sent.duration(to: origin).components
                let ms = Int(elapsed.seconds) * 1000 + Int(elapsed.attoseconds / 1_000_000_000_000_000)
                return Snapshot.Timed(reference: ref, sent: item.serial, beforeMS: ms)
            }
            return Snapshot(
                scope: scope, changes: items.map(\.jpeg), selected: items.map(\.selected), deadline: deadline,
                onset: nil, includeOnset: false, timed: marks.first, second: marks.dropFirst().first)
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
        markedSerial = nil
        changes.removeAll()
    }
}
