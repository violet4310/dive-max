#if DEBUG
import AppKit

/// The grader sends two recordings. Neither the text used for synthesis
/// nor the expected edits are available to the conversation or the actor.
@MainActor enum SpokenBoard {
    static func run(child: Process, target: NSRunningApplication, page: AXPage, front: pid_t?) async throws -> [String:
        Any]
    {
        let pid = child.processIdentifier
        func intact() throws {
            guard child.isRunning, target.processIdentifier == pid, !target.isActive,
                NSWorkspace.shared.frontmostApplication?.processIdentifier == front,
                let root = try? AXReader.root(pid), CFEqual(root.window, page.window), root.scope == page.scope,
                AXReader.text(root.window, kAXTitleAttribute) == TaskBoard.title
            else { throw DiveError("隔离窗口发生变化") }
        }
        let desk = Workbench(tab: .desktop)
        desk.testBoard = child
        desk.target = target
        let picture = LivePicture(application: target)
        try picture.bindTestProcess(child)
        return try await replay(desk: desk, scope: page.scope, picture: picture, intact: intact) {
            let current = try AXReader.scan(pid)
            guard !current.privateFields, !current.truncated, current.scope == page.scope else {
                throw AgentRecord.invalid
            }
            return current.nodes
        }
    }

    static func run(panel: PanelTrial) async throws -> [String: Any] {
        let desk = Workbench(tab: .desktop)
        desk.testPanel = panel
        let picture = LivePicture(panel: panel)
        // The isolated page lives in a separate process. Never select a
        // running application or permit this actor to fall back to AX.
        return try await replay(
            desk: desk, scope: panel.scope, picture: picture,
            intact: { [weak desk] in
                guard NSApp.activationPolicy() == .prohibited, !NSApp.isActive,
                    desk?.testPanel === panel, desk?.target == nil, panel.view.image != nil,
                    panel.view.scope == panel.scope
                else { throw AgentRecord.invalid }
            }, controls: { panel.view.nodes })
    }

    private static func replay(
        desk: Workbench, scope: String, picture: LivePicture,
        intact: @escaping () throws -> Void, controls: () throws -> [Node]
    ) async throws -> [String: Any] {
        guard let value = ProcessInfo.processInfo.environment["DIVE_EVAL_AUDIO"], let id = UUID(uuidString: value)
        else {
            throw DiveError("缺少本次语音回放")
        }
        let clips = try (0...1).map { try DuplexCheck.packets("board-\(id.uuidString)-\($0)") }
        try intact()
        let audit = CommandLine.arguments.contains("--audit-fixture")
        if audit {
            setbuf(stdout, nil)
            print("wire initialized")
        }
        let pilot = desk.pilot
        desk.mode = .cloud
        desk.pace = .fast
        desk.preview = false
        desk.askEvery = true
        desk.speak = false
        desk.cloud.shareWindow = true
        desk.cloud.shareAudio = true
        // Use the same restricted vocabulary of input operations for the
        // live observer and the executor. Otherwise exact equality correctly
        // discards *every* speculative request in this isolated environment.
        let session = try DuplexSession(
            options: desk.cloud.voiceOptions(studio: false), scope: scope,
            picture: picture, rememberPictures: true, checkTranscript: CommandLine.arguments.contains("--dual-asr"),
            validate: intact)
        desk.bind(session)
        defer { desk.stop() }
        let clock = Stopwatch()
        var paused = false
        var recoveries = [Int]()
        let warn = session.onUncertain
        session.onUncertain = { message in
            paused = true
            warn(message)
            if CommandLine.arguments.contains("--audit-fixture") {
                print("wire", clock.ms, "paused", message)
            }
        }
        if CommandLine.arguments.contains("--audit-fixture") {
            let listen = session.onPartial
            session.onPartial = { [weak session] value in
                print("interim", clock.ms, "chars", value.count, "quiet", session?.sinceVoice?.ms ?? -1)
                listen(value)
            }
            session.onTrace = { message in
                print("wire", message)
            }
        }
        if audit && CommandLine.arguments.contains("--cut-final") {
            // No reference commands or answers. Deliberately damage every
            // long final in this development-only fault injection.
            session.testFinal = { text in text.count > 10 ? String(text.suffix(2)) : text }
        }
        var spoken = [String](), finals = [Int](), starts = [Int](), ends = [Int]()
        var frames = [Int](), clicks = [String](), times = [Int](), borrowed = [Bool]()
        var sharedPage = [Bool](), forwarded = [Int]()
        // Keep legacy completion times for old receipts. WebKit may
        // acknowledge an input well after it has left the actor.
        desk.testPanel?.didDispatch = { forwarded.append(clock.ms) }
        defer { desk.testPanel?.didDispatch = nil }
        var interrupted = -1, turnOneCount = 0, interruptedActive = false
        // A capture veto can stop input before the main actor processes
        // the interrupt callback. Observe both without changing old grades.
        var captureVeto = -1, activeWhenCorrectionBegan = false
        pilot.onCaptureVeto = {
            if spoken.count == 1 && captureVeto < 0 { captureVeto = clock.ms }
        }
        defer { pilot.onCaptureVeto = nil }
        var firstLead = 0
        var reviewTimes = [Int](), reviewNames = [String]()
        var priorReplans = 0, priorApproval = 0, priorVerification = 0
        var firstAudio = -1, secondBytes = 0, completed = -1
        let onFinal = session.onFinal, onInterrupt = session.onInterrupt, onFrame = session.onFrame
        session.onFinal = { [weak session] text, token in
            if session?.recoveredTurn == token { recoveries.append(spoken.count + 1) }
            if audit { print("wire final", token, clock.ms) }
            spoken.append(text)
            finals.append(clock.ms)
            onFinal(text, token)
        }
        session.onInterrupt = {
            if spoken.count == 1 && interrupted < 0 {
                interrupted = clock.ms
                interruptedActive = pilot.active
                turnOneCount = clicks.count
                priorReplans = pilot.replans
                priorApproval = pilot.reviewMS
                priorVerification = pilot.verificationMS
                firstLead = pilot.preparationLeadMS
            }
            onInterrupt()
        }
        session.onFrame = { data, number in
            frames.append(clock.ms)
            onFrame(data, number)
        }
        session.onPCM = { data in
            if spoken.count == 2 {
                if firstAudio < 0 { firstAudio = clock.ms }
                secondBytes += data.count
            }
        }
        pilot.onApplied = { [weak desk, weak session] step, node in
            if audit { print("wire applied", clock.ms) }
            clicks.append(step.op == .click ? node?.label ?? "" : step.op.rawValue)
            times.append(clock.ms)
            if let panel = desk?.testPanel {
                sharedPage.append(picture.panel === panel)
            } else if let lease = session?.liveProducer, let executor = desk?.testExecutor {
                borrowed.append(executor.testIsBorrowing(lease))
            } else {
                borrowed.append(false)
            }
        }
        let queued = CommandLine.arguments.contains("--capture-queue")
        let feed = DuplexCheck.input(for: desk, session: session, queued: queued)
        session.start()
        if audit { print("wire session start") }
        while session.open && !session.connected && clock.ms < 10_000 { try await sleepMS(20) }
        guard session.connected else { throw DiveError("隔离语音会话未连接") }
        let silence = Data(count: 640)
        func send(_ pcm: Data) async throws {
            guard session.open else { throw DiveError("语音连接已结束") }
            try feed(pcm)
            if let prompt = pilot.approval {
                try intact()
                guard
                    let node = try controls().first(where: {
                        $0.hint == prompt.details || prompt.details.hasPrefix($0.hint + "  ·  ")
                    }),
                    !prompt.grouped, prompt.action.hasPrefix("点击 "), pilot.approval?.id == prompt.id,
                    node.kind == .toggle
                        || (node.kind == .button && ["All", "Active", "Completed"].contains(node.label))
                else { throw DiveError("隔离语音评测只接受清单和筛选控件") }
                reviewTimes.append(clock.ms)
                reviewNames.append(node.label)
                pilot.accept(prompt.id)
            }
            try await sleepMS(20)
        }
        func play(_ index: Int) async throws {
            if audit { print("wire playing", index, clock.ms) }
            if index == 1 { activeWhenCorrectionBegan = pilot.active }
            starts.append(clock.ms)
            for packet in clips[index] { try await send(packet) }
            ends.append(clock.ms)
            if audit { print("wire vocal end", index, clock.ms) }
        }

        for _ in 0..<25 { try await send(silence) }
        while frames.isEmpty && clock.ms < 14_000 { try await send(silence) }
        guard !frames.isEmpty else { throw DiveError("未传送首张窗口画面") }
        try await play(0)
        while session.open && !paused && clock.ms - ends[0] < 33_000 {
            if !finals.isEmpty && (!pilot.active || pilot.receipts.contains(where: { $0.level == .verified })) { break }
            try await send(silence)
        }
        // Begin on the packet after the first receipt. Do not withhold an
        // approval or inject a stop to make the cancellation look faster.
        if finals.count == 1 && !clicks.isEmpty && session.open {
            try await play(1)
            while session.open && !paused && clock.ms - ends[1] < 70_000 {
                if finals.count >= 2 && !pilot.active {
                    if completed < 0 { completed = clock.ms }
                    if (secondBytes > 0 && (frames.last ?? 0) >= (times.last ?? 0)) || clock.ms - completed > 7_000 {
                        break
                    }
                }
                try await send(silence)
            }
        }
        try intact()
        let correction = starts.count > 1 ? starts[1] : -1
        let next = (times.dropFirst(turnOneCount).first).flatMap { correction >= 0 ? $0 - correction : nil } ?? -1
        let live: [String: Any] = [
            "reviewTimes": reviewTimes, "reviewNames": reviewNames,
            "forwarded": forwarded, "sharedPage": sharedPage, "captureQueue": queued, "speechStart": starts,
            "clipEnd": ends, "final": finals,
            "transcripts": spoken,
            "interrupted": interrupted, "duringTask": interruptedActive, "atInterruption": turnOneCount,
            "activeAtCorrection": activeWhenCorrectionBegan, "captureVeto": captureVeto,
            "dispatch": times, "borrowed": borrowed, "frames": frames, "audioIn": session.audioBytes,
            "afterReplyBytes": secondBytes, "firstReply": firstAudio, "feedback": session.feedbackCount,
            "dualASR": CommandLine.arguments.contains("--dual-asr"), "injected": session.testFinal != nil,
            "asrRecovery": recoveries, "speechPaused": paused, "turns": session.turnCount, "completed": completed,
            "preparationLeadMS": [firstLead, pilot.preparationLeadMS],
        ]
        let result: [String: Any] = [
            "voice": live, "instruction": spoken.first ?? "", "pixels": true, "model": desk.cloud.model,
            "visualAreas": false,
            "verified": !pilot.active && spoken.count == 2 && pilot.goalVerified, "sequence": clicks,
            "steps": times.count,
            "approvals": reviewTimes.count, "replans": priorReplans + pilot.replans,
            "elapsedMS": completed < 0 ? clock.ms : completed,
            "firstActionMS": times.first ?? -1, "correctionMS": correction, "nextActionAfterCorrectionMS": next,
            "corrected": spoken.count == 2 && interruptedActive, "status": pilot.status,
            "receipts": pilot.receipts.map { $0.text },
            "approvalMS": priorApproval + pilot.reviewMS, "verificationMS": priorVerification + pilot.verificationMS,
        ]
        if audit { print("wire cleanup", clock.ms) }
        desk.stop()
        if audit { print("wire stopped", clock.ms) }
        await session.waitUntilClosed()
        if audit { print("wire done", clock.ms) }
        return result
    }
}
#endif
